#!/usr/bin/env bash
# AIDEV's Rust suite: CI's build_rust + test_rust (`rust/build.sh --in-container
# release`, then the `detailed` integration tests) with --network none, in the
# test runtime image (.aidev/runtime/Dockerfile), which carries the Rust toolchain,
# static Boost, the crates and the hiveio-beekeeper crate those would download.
#
#   .aidev/run-rust.sh <suite> [rust::<test>...]
#
# Runs the `detailed` tests once, in libtest's JSON event format, into
# test-results/aidev-<suite>/rust/libtest.json, and writes the step file
# rust/cases.tsv beside it: a `build` case and the tests in LIVE_CHAIN_TESTS as
# skipped. Given test ids (`rust::` and the test's full path), runs only those
# tests, with --exact; an id naming no test in `detailed` is a failing case. A test
# failure exits 101, cargo's status; a run that leaves no readable libtest.json
# adds a failing `libtest-report` case and exits 1. Tracked files the build
# rewrites (the regenerated proto sources, the beekeeper version pin) are put
# back as they were before the run. See .aidev/README.md.
set -uo pipefail
cd "$(dirname "$0")/.."
root="$PWD"

suite="${1:?usage: $0 <suite> [rust::<test>...]}"; shift
selected=()
for id in "$@"; do
    if [[ "$id" != rust::?* ]]; then
        echo "not a Rust test id (rust::<test>): $id" >&2; exit 2
    fi
    selected+=("${id#rust::}")
done

BAKED=/opt/wax-aidev

# `detailed` tests that need a live chain, full test paths matched with
# --exact. The others answer their chain calls from recorded fixtures
# (rust/wax/tests/detailed/recorded_node.rs).
LIVE_CHAIN_TESTS=(
    custom_chain_online_tx::create_account_and_transfer_to_it_in_one_transaction  # checks a fresh account name against the live mirrornet; reports a skip when it is unreachable
)

# Tracked paths the build rewrites: proto_builder regenerates the proto sources,
# fetch_beekeeper.sh re-pins the beekeeper version, cargo may touch the locks.
RESTORED_PATHS=(
    rust/wax/proto
    rust/signers/beekeeper/Cargo.toml
    rust/Cargo.lock
    rust/proto_builder/Cargo.lock
)

out="$root/test-results/aidev-$suite"
logs="$out/rust"
mkdir -p "$out"
rm -rf "$logs"; mkdir -p "$logs"
cases="$logs/cases.tsv"; : > "$cases"

backup="$(mktemp -d)"
tar -cf "$backup/tracked.tar" "${RESTORED_PATHS[@]}"
restore() {
    tar -xf "$backup/tracked.tar"
    rm -rf "$backup"
}
trap restore EXIT

export CARGO_HOME="$BAKED/cargo-home" CARGO_NET_OFFLINE=true
# The image's static Boost (WAX_BOOST_ROOT), as BOOST_ROOT and on the default include
# path, where CI's ci-base-image has its headers (hive's fc and the cxx bridge
# build.rs compiles add no Boost include of their own). Only this suite gets it: the
# wasm build of the ts suite, in the same image, must find emscripten's Boost.
export BOOST_ROOT="${WAX_BOOST_ROOT:?the test image sets WAX_BOOST_ROOT}"
export CPLUS_INCLUDE_PATH="$BOOST_ROOT/include${CPLUS_INCLUDE_PATH:+:$CPLUS_INCLUDE_PATH}"
BEEKEEPER_VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$BAKED/beekeeper/Cargo.toml" | head -1)"
export BEEKEEPER_VERSION
rm -rf rust/crates/hiveio-beekeeper
mkdir -p rust/crates && cp -a "$BAKED/beekeeper" rust/crates/hiveio-beekeeper
# The suite may run as a uid with no passwd entry (HOME=/), and git refuses a
# bind-mounted checkout owned by another uid.
[ -w "${HOME:-/}" ] || export HOME="$backup"
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
# The crates, the cxx bridge and the hive/core C++ compile through sccache when
# a compiler cache answers near enough, else uncached.
# shellcheck source=compiler-cache.sh
source .aidev/compiler-cache.sh "$out/sccache.tsv" >&2

# proto_builder's build script only reruns when hive's .proto files change, and
# `restore` puts the previous sources back on exit: regenerate them as a fresh
# CI clone does, so every run tests the same sources.
(cd rust/proto_builder && CARGO_TARGET_DIR="$root/rust/wax/target/docker" cargo clean --quiet -p proto_builder)

t0=$SECONDS
build_rc=0
bash rust/build.sh --in-container release > "$logs/build.log" 2>&1 < /dev/null || build_rc=$?
compiler_cache_stats >> "$logs/build.log" 2>&1
if [ "$build_rc" -ne 0 ]; then
    tail -40 "$logs/build.log" >&2
    printf 'case\tbuild\tfail\t%s\trust/build.sh --in-container release failed\t%s\n' \
        "$((SECONDS - t0))" "$logs/build.log" >> "$cases"
    exit 1
fi
printf 'case\tbuild\tpass\t%s\t\n' "$((SECONDS - t0))" >> "$cases"

# Runs the tests with ARGS in libtest's JSON event format (unstable on stable
# rustc, hence RUSTC_BOOTSTRAP) into $logs/libtest.json, one event per line, and
# the rest of the output into $logs/tests.log. Returns cargo's exit status.
libtest_json() {
    local json="$logs/libtest.json" rc=0 runner
    # RUSTC_BOOTSTRAP goes to the test binary only, through cargo's runner:
    # proc-macro2, anyhow and thiserror rebuild when cargo sees it (41 s here,
    # and as long again for the next cargo call without it).
    runner="CARGO_TARGET_$(rustc -vV | sed -n 's/^host: //p' | tr '[:lower:]-' '[:upper:]_')_RUNNER"
    (cd rust && env "$runner=env RUSTC_BOOTSTRAP=1" bash test.sh --in-container release --test detailed -- \
        "$@" -Z unstable-options --format json) > "$json.raw" 2> "$logs/tests.log" < /dev/null || rc=$?
    # fetch_beekeeper.sh and output a test writes past libtest's capture share
    # test.sh's stdout; keep their lines out of the stream.
    grep -E '^\{' "$json.raw" > "$json"
    grep -vE '^\{' "$json.raw" >> "$logs/tests.log"
    rm -f "$json.raw"
    return "$rc"
}

# Prints why $logs/libtest.json is no readable report of a whole run (missing, a
# line that is not JSON, no suite `started` event, or no final suite event `ok` or
# `failed` after it) and fails; otherwise prints libtest's counts to stderr.
libtest_report_check() {
    REPORT="$logs/libtest.json" node -e '
const fs = require("fs");
const { REPORT: path } = process.env;
const fail = (reason) => { console.log(reason); process.exit(1); };
if (!fs.existsSync(path)) fail(`no ${path}`);
let started = false, result = null, n = 0;
for (const line of fs.readFileSync(path, "utf8").split("\n")) {
  n++;
  if (!line) continue;
  let e;
  try { e = JSON.parse(line); } catch { fail(`line ${n} of ${path} is not JSON`); }
  if (e.type !== "suite") continue;
  if (e.event === "started") { started = true; result = null; }
  else if (started && (e.event === "ok" || e.event === "failed")) result = e;
}
if (!started) fail(`${path} has no suite "started" event`);
if (!result) fail(`${path} has no final suite event ("ok" or "failed")`);
console.error(`test result: ${result.event}. ${result.passed} passed; ${result.failed} failed; ` +
  `${result.ignored} ignored; ${result.filtered_out} filtered out`);
' < /dev/null
}

# Of the selected tests, appends a failing case to $cases for each one the
# listing in $logs/list.log does not name and prints the others, one per line.
listed_selection() {
    local t
    for t in "${selected[@]}"; do
        if grep -qxF "$t: test" "$logs/list.log"; then
            echo "$t"
        else
            printf 'case\t%s\tfail\t0\tthe re-run names no test in detailed\t%s\n' "$t" "$logs/list.log" >> "$cases"
        fi
    done
}

rust_tests() {
    local rc=0 list_rc=0 args=(--exact) filters=() t reason
    for t in "${LIVE_CHAIN_TESTS[@]}"; do args+=(--skip "$t"); done
    # A renamed or removed test would otherwise leave an entry that skips nothing.
    (cd rust && bash test.sh --in-container release --test detailed -- --list --format terse) \
        > "$logs/list.log" 2>&1 < /dev/null || list_rc=1
    [ "${#selected[@]}" -eq 0 ] || mapfile -t filters < <(listed_selection)
    # With a selection of which no test exists, cargo would run them all.
    if [ "${#selected[@]}" -eq 0 ] || [ "${#filters[@]}" -gt 0 ]; then
        libtest_json "${args[@]}" "${filters[@]}" || rc=$?
        # Pilot step 4c report-failure trial B (ai/aidev#19940): deliberate, never lands.
        [ -f "$logs/libtest.json" ] && head -n 3 "$logs/libtest.json" > "$logs/libtest.json.trial" && mv "$logs/libtest.json.trial" "$logs/libtest.json"
        # libtest.json is the tests' only record: without it a run would pass with
        # none recorded. Not 101, which says tests failed and a re-run may pardon.
        if ! reason="$(libtest_report_check)"; then
            tail -40 "$logs/tests.log" >&2
            echo "libtest-report: ${reason}, cargo test exited ${rc}" >&2
            printf 'case\tlibtest-report\tfail\t0\t%s (cargo test exited %s)\t%s\n' \
                "$reason" "$rc" "$logs/tests.log" >> "$cases"
            rc=1
        fi
    fi
    [ "$list_rc" -eq 0 ] && [ "${#filters[@]}" -eq "${#selected[@]}" ] || rc=1
    for t in "${LIVE_CHAIN_TESTS[@]}"; do
        if [ "${#selected[@]}" -gt 0 ]; then
            # Only a selected one, and listed_selection has failed it if it is not listed.
            printf '%s\n' "${filters[@]}" | grep -qxF "$t" &&
                printf 'case\t%s\tskip\t0\tneeds a live chain (LIVE_CHAIN_TESTS)\n' "$t" >> "$cases"
        elif grep -qxF "$t: test" "$logs/list.log"; then
            printf 'case\t%s\tskip\t0\tneeds a live chain (LIVE_CHAIN_TESTS)\n' "$t" >> "$cases"
        else
            rc=1
            printf 'case\t%s\tfail\t0\tLIVE_CHAIN_TESTS names no test in detailed; update .aidev/run-rust.sh\t%s\n' \
                "$t" "$logs/list.log" >> "$cases"
        fi
    done
    return "$rc"
}

rc=0
rust_tests || rc=$?
compiler_cache_stats >&2
exit "$rc"

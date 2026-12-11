#!/usr/bin/env bash
# AIDEV's Rust suite: CI's build_rust + test_rust (`rust/build.sh --in-container
# release`, then the `detailed` integration tests) with --network none, in the
# test runtime image (.aidev/runtime/Dockerfile), which carries the Rust toolchain,
# static Boost, the crates and the hiveio-beekeeper crate those would download.
#
#   .aidev/run-rust.sh <suite> [rust::<test>...]
#
# Writes test-results/aidev-<suite>/rust-junit.xml: a `build` case, one case per
# test, and the tests in LIVE_CHAIN_TESTS as skipped. Given test ids (`rust::`
# and the test's full path, as its case is named), runs only those tests, with
# --exact; an id naming no test in `detailed` is a failing case. Tracked files the build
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
junit="$out/rust-junit.xml"
logs="$out/rust"
mkdir -p "$out"
rm -rf "$junit" "$logs"; mkdir -p "$logs"
cases="$logs/cases.tsv"; : > "$cases"

source .aidev/junit-helpers.sh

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
    junit_write_cases "$junit" rust "$cases"
    exit 1
fi
printf 'case\tbuild\tpass\t%s\t\n' "$((SECONDS - t0))" >> "$cases"

# Appends a case per test in libtest's output LOG to CASES, the failing ones
# with their captured output under DIR as the failure body.
libtest_cases() {
    LOG="$1" CASES="$2" DIR="$3" node -e '
const fs = require("fs");
const path = require("path");
const { LOG, CASES, DIR } = process.env;
const lines = fs.readFileSync(LOG, "utf8").replace(/\x1b\[[0-9;]*[A-Za-z]/g, "").split("\n");
const outputs = {};
let current = null;
for (const line of lines) {
  const header = line.match(/^---- (\S+) stdout ----$/);
  if (header) { current = header[1]; outputs[current] = []; continue; }
  if (current && /^(failures:|successes:)$/.test(line)) { current = null; continue; }
  if (current) outputs[current].push(line);
}
const rows = [];
for (const line of lines) {
  const m = line.match(/^test (\S+) \.\.\. (ok|FAILED|ignored)\b/);
  if (!m) continue;
  const [, name, result] = m;
  if (result === "ok") rows.push(["case", name, "pass", 0, ""]);
  else if (result === "ignored") rows.push(["case", name, "skip", 0, "#[ignore]"]);
  else {
    const log = path.join(DIR, `${rows.length}.log`);
    fs.writeFileSync(log, (outputs[name] || ["(no captured output)"]).join("\n"));
    rows.push(["case", name, "fail", 0, "test failed", log]);
  }
}
fs.appendFileSync(CASES, rows.map((r) => r.join("\t") + "\n").join(""));
' < /dev/null
}

# Reruns the tests with ARGS in libtest's JSON event format (unstable on stable
# rustc, hence RUSTC_BOOTSTRAP) into $logs/libtest.json, one event per line, for
# comparison with the text run. Never fails: a run libtest refused or that could
# not start leaves no libtest.json and one line on stderr saying why.
libtest_json() {
    local json="$logs/libtest.json" err="$logs/libtest.stderr.log" rc=0 runner
    # RUSTC_BOOTSTRAP goes to the test binary only, through cargo's runner:
    # proc-macro2, anyhow and thiserror rebuild when cargo sees it (41 s here,
    # and as long again for the next cargo call without it).
    runner="CARGO_TARGET_$(rustc -vV | sed -n 's/^host: //p' | tr '[:lower:]-' '[:upper:]_')_RUNNER"
    (cd rust && env "$runner=env RUSTC_BOOTSTRAP=1" bash test.sh --in-container release --test detailed -- \
        "$@" -Z unstable-options --format json) > "$json.raw" 2> "$err" < /dev/null || rc=$?
    # fetch_beekeeper.sh shares test.sh's stdout; keep its lines out of the stream.
    grep -E '^\{' "$json.raw" > "$json"
    grep -vE '^\{' "$json.raw" >> "$err"
    rm -f "$json.raw"
    if ! grep -qE '^\{ *"type": *"suite", *"event": *"started"' "$json"; then
        local reason
        reason="$(grep -m1 -E '^error' "$err")"
        rm -f "$json"
        echo "libtest-json: no report, cargo test exited ${rc}: ${reason:-see $err}" >&2
        return 0
    fi
    JSON="$json" LOG="$logs/tests.log" node -e '
const fs = require("fs");
const json = { ok: 0, failed: 0, ignored: 0 };
for (const line of fs.readFileSync(process.env.JSON, "utf8").split("\n")) {
  if (!line) continue;
  const e = JSON.parse(line);
  if (e.type === "test" && e.event in json) json[e.event]++;
}
const text = { passed: 0, failed: 0, ignored: 0 };
const log = fs.readFileSync(process.env.LOG, "utf8").replace(/\x1b\[[0-9;]*[A-Za-z]/g, "");
for (const m of log.matchAll(/^test result: \S+\. (\d+) passed; (\d+) failed; (\d+) ignored;/gm)) {
  text.passed += +m[1]; text.failed += +m[2]; text.ignored += +m[3];
}
console.error(`libtest-json: ${json.ok} ok, ${json.failed} failed, ${json.ignored} ignored, ` +
  `text run: ${text.passed} passed, ${text.failed} failed, ${text.ignored} ignored`);
' < /dev/null || echo "libtest-json: could not count $json" >&2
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
    local rc=0 list_rc=0 args=(--exact) filters=() t
    for t in "${LIVE_CHAIN_TESTS[@]}"; do args+=(--skip "$t"); done
    # A renamed or removed test would otherwise leave an entry that skips nothing.
    (cd rust && bash test.sh --in-container release --test detailed -- --list --format terse) \
        > "$logs/list.log" 2>&1 < /dev/null || list_rc=1
    [ "${#selected[@]}" -eq 0 ] || mapfile -t filters < <(listed_selection)
    # With a selection of which no test exists, cargo would run them all.
    if [ "${#selected[@]}" -eq 0 ] || [ "${#filters[@]}" -gt 0 ]; then
        (cd rust && bash test.sh --in-container release --test detailed -- "${args[@]}" "${filters[@]}") \
            > "$logs/tests.log" 2>&1 < /dev/null || rc=$?
        mkdir -p "$logs/failures"
        libtest_cases "$logs/tests.log" "$cases" "$logs/failures" || return 1
        libtest_json "${args[@]}" "${filters[@]}"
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
    junit_write_cases "$junit" rust "$cases"
    [ "$rc" -ne 0 ] && junit_add_unreported_failure "$junit" rust "cargo test" "$logs/tests.log" "$rc"
    [ -f "$logs/tests.log" ] && grep -E '^test result:' "$logs/tests.log" >&2
    return "$rc"
}

rc=0
run_with_junit_fallback "$junit" rust rust_tests || rc=$?
compiler_cache_stats >&2
# Pilot step 4b report-failure trial (ai/aidev#19940): deliberate, never lands.
printf '{"type": "suite", "event": ' > "$logs/libtest.json"
exit "$rc"

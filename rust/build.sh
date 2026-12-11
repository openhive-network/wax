#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WAX_DIR="$(dirname "$SCRIPT_DIR")"

WAX_PROFILE=${WAX_PROFILE:-debug}
DIRECT_EXECUTION=0

for arg in "$@"; do
  case "$arg" in
    release|debug) WAX_PROFILE="$arg" ;;
    --in-container) DIRECT_EXECUTION=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

CARGO_FLAGS=""
if [ "${WAX_PROFILE}" = "release" ]; then
  CARGO_FLAGS="--release"
fi

if [ "${DIRECT_EXECUTION}" -eq 0 ]; then
  COMMIT_HASH=$(git -C "${SCRIPT_DIR}" rev-parse --short HEAD)
  IMAGE_BASE_NAME="wax-rust-builder"
  IMAGE_NAME="${IMAGE_BASE_NAME}:${COMMIT_HASH}"

  USER_NAME=user
  USER_ID=$(id -u)
  GROUP_ID=$(id -g)

  echo "Building ${IMAGE_NAME} image..."
  docker build \
       -f "${SCRIPT_DIR}/docker/wax-rust-builder.dockerfile" \
       --build-arg USER_NAME=${USER_NAME} \
       --build-arg USER_ID=${USER_ID} \
       --build-arg GROUP_ID=${GROUP_ID} \
     -t "${IMAGE_NAME}" \
     -t "${IMAGE_BASE_NAME}:devcontainer" \
     "${SCRIPT_DIR}/docker"

  echo "Running ${WAX_PROFILE} build inside ${IMAGE_NAME}..."
  # `exec bash` after the build keeps an interactive shell as PID 1, so the
  # container stays open (even if the build fails) instead of exiting. `-it`
  # gives it a TTY; `--rm` cleans it up once you exit the shell.
  docker run --rm -it \
    -v "${WAX_DIR}":"${WAX_DIR}" \
    -w "${SCRIPT_DIR}" \
    "${IMAGE_NAME}" \
    bash -c "bash '${SCRIPT_DIR}/build.sh' --in-container ${WAX_PROFILE}; exec bash"
else
  cd "${SCRIPT_DIR}"

  # Keep container-built artifacts in a separate target dir so they don't
  # share cmake caches (with absolute paths baked in) with host builds.
  export CARGO_TARGET_DIR="${SCRIPT_DIR}/wax/target/docker"

  # Every cargo below, the source build of prelink_bundle.sh among them, runs at
  # most CARGO_BUILD_JOBS jobs; its jobserver also bounds the make that cmake-rs
  # runs for hive's fc and protocol, whose compile jobs each need about 1 GiB.
  # Within a memory-limited cgroup, run no more jobs than GiBs of its limit (the
  # same rule as python/wax/build_jobs.py). WAX_BUILD_JOBS overrides it.
  if [ -n "${WAX_BUILD_JOBS:-}" ]; then
    BUILD_JOBS="${WAX_BUILD_JOBS}"
    BUILD_JOBS_REASON="set by WAX_BUILD_JOBS"
  else
    BUILD_JOBS=$(nproc)
    BUILD_JOBS_REASON="cpu bound: ${BUILD_JOBS} CPUs"
    MEMORY_MAX=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
    if [ "${MEMORY_MAX}" != "max" ]; then
      MEMORY_JOBS=$(( MEMORY_MAX / (1 << 30) ))
      [ "${MEMORY_JOBS}" -ge 1 ] || MEMORY_JOBS=1
      if [ "${MEMORY_JOBS}" -lt "${BUILD_JOBS}" ]; then
        BUILD_JOBS="${MEMORY_JOBS}"
        BUILD_JOBS_REASON="memory bound: cgroup memory limit ${MEMORY_MAX} bytes at 1 GiB per job"
      fi
    fi
  fi
  echo "Building with ${BUILD_JOBS} parallel jobs (${BUILD_JOBS_REASON})"
  export CARGO_BUILD_JOBS="${BUILD_JOBS}"

  # Cargo resolves wax's hiveio-beekeeper path dev-dependency on every
  # invocation (even plain builds that never link it), so the crate must be
  # fetched before the first cargo command in the workspace. Idempotent.
  "${SCRIPT_DIR}/fetch_beekeeper.sh"

  cd proto_builder

  cargo build

  cd ..

  cd wax

  ./prelink_bundle.sh "${WAX_PROFILE}"

  cargo build ${CARGO_FLAGS}

  echo "Built artifacts under ${CARGO_TARGET_DIR}/${WAX_PROFILE}/"
fi

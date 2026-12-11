#!/bin/bash
# Installs the browser extensions the tests load into <target directory>, at the
# versions ccc's docker-bake.hcl declares (the ones emsdk preinstalls):
#
#   install_browser_extensions.sh <target directory>
set -euo pipefail

TARGET_DIR=${1:?"Missing arg #1 to specify target directory to install extensions into"}

CCC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../ts/npm-common-config" && pwd)"
BAKE_FILE="${CCC_DIR}/docker-bake.hcl"

bake_default() {
  local value
  value=$(awk -v name="$1" '
    $1 == "variable" && $2 == "\"" name "\"" { found = 1; next }
    found && $1 == "default" { gsub(/"/, "", $3); print $3; exit }
    found && $1 == "}" { exit }
  ' "${BAKE_FILE}")
  echo "${value:?"No default for $1 in ${BAKE_FILE}"}"
}

HIVE_KEYCHAIN_EXTENSION_VERSION=$(bake_default HIVE_KEYCHAIN_EXTENSION_VERSION)
METAMASK_EXTENSION_VERSION=$(bake_default METAMASK_EXTENSION_VERSION)
export HIVE_KEYCHAIN_EXTENSION_VERSION METAMASK_EXTENSION_VERSION

exec "${CCC_DIR}/scripts/bash/npm-helpers/npm_download_browser_extensions.sh" "${TARGET_DIR}"

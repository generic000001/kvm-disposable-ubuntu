#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/common.sh"

umask 022
missing_dir="${TEST_ROOT}/state/missing"
ensure_private_dir "${missing_dir}"
missing_mode="$(stat -c '%a' "${missing_dir}")"
[[ "${missing_mode: -2}" == "00" && "${missing_mode:0:1}" == "7" ]] || {
  printf 'Expected private permissions on a newly created directory, got %s.\n' "${missing_mode}" >&2
  exit 1
}

existing_dir="${TEST_ROOT}/existing"
mkdir -- "${existing_dir}"
chmod 777 -- "${existing_dir}"
ensure_private_dir "${existing_dir}"
existing_mode="$(stat -c '%a' "${existing_dir}")"
[[ "${existing_mode: -2}" == "00" && "${existing_mode:0:1}" == "7" ]] || {
  printf 'Expected private permissions on an existing directory, got %s.\n' "${existing_mode}" >&2
  exit 1
}

symlink_target="${TEST_ROOT}/symlink-target"
symlink_path="${TEST_ROOT}/state-link"
mkdir -- "${symlink_target}"
chmod 755 -- "${symlink_target}"
ln -s -- "${symlink_target}" "${symlink_path}"

if output="$(ensure_private_dir "${symlink_path}" 2>&1)"; then
  printf 'Expected ensure_private_dir to reject a symlinked directory.\n' >&2
  exit 1
fi
[[ "${output}" == *"Refusing to secure symlinked directory path"* ]] || {
  printf 'Expected a clear symlink rejection, got: %s\n' "${output}" >&2
  exit 1
}
target_mode="$(stat -c '%a' "${symlink_target}")"
[[ "${target_mode}" == "755" ]] || {
  printf 'Symlink target permissions changed from 755 to %s.\n' "${target_mode}" >&2
  exit 1
}

printf 'private state directory regression passed\n'

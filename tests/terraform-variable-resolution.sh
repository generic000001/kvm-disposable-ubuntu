#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

if ! command -v terraform >/dev/null 2>&1; then
  printf '[WARN] terraform is not installed; skipping Terraform variable resolution tests.\n'
  exit 0
fi

FIXTURE_ROOT="${TEST_ROOT}/repo"
mkdir -p \
  "${FIXTURE_ROOT}/scripts" \
  "${FIXTURE_ROOT}/terraform" \
  "${FIXTURE_ROOT}/images" \
  "${FIXTURE_ROOT}/.cache/terraform/provider-mirror"
cp -- "${REPO_ROOT}/scripts/common.sh" \
  "${REPO_ROOT}/scripts/offline-check.sh" \
  "${REPO_ROOT}/scripts/preflight-image-cache.sh" \
  "${FIXTURE_ROOT}/scripts/"
cp -- "${REPO_ROOT}/terraform/variables.tf" "${FIXTURE_ROOT}/terraform/"
: >"${FIXTURE_ROOT}/terraform/.terraform.lock.hcl"

# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/common.sh"
TERRAFORM_DIR="${FIXTURE_ROOT}/terraform"

assert_equal() {
  local expected="${1:?expected value required}"
  local actual="${2:?actual value required}"
  local description="${3:?description required}"
  if [[ "${actual}" != "${expected}" ]]; then
    printf 'Expected %s to be %q, got %q.\n' "${description}" "${expected}" "${actual}" >&2
    exit 1
  fi
}

assert_equal "../images/ubuntu-26.04-server-cloudimg-amd64.img" \
  "$(terraform_variable_value ubuntu_image_path)" "default image path"
assert_equal "kvm-disposable-ubuntu-pool" \
  "$(terraform_variable_value libvirt_pool_name)" "default libvirt pool name"
assert_equal true "$(terraform_variable_value install_docker)" "default install_docker value"
assert_equal true "$(terraform_variable_value install_qemu_guest_agent)" "default install_qemu_guest_agent value"

cat >"${FIXTURE_ROOT}/terraform/terraform.tfvars" <<'EOF'
# Whole-line comments are ignored by Terraform.
ubuntu_image_path = "../images/golden image #1.qcow2" # A hash in quotes is part of the value.
install_docker = false // A trailing line comment.
install_qemu_guest_agent = false /* A trailing block comment. */
EOF
touch "${FIXTURE_ROOT}/images/golden image #1.qcow2"

offline_output="$(
  cd -- "${FIXTURE_ROOT}"
  ./scripts/offline-check.sh fully-prepared
)"
[[ "${offline_output}" == *"${FIXTURE_ROOT}/images/golden image #1.qcow2"* ]] || {
  printf 'offline-check did not resolve the configured image path correctly.\n' >&2
  exit 1
}
[[ "${offline_output}" == *"Configured mode:         fully-prepared-candidate"* ]] || {
  printf 'offline-check did not resolve the configured boolean values correctly.\n' >&2
  exit 1
}

(
  cd -- "${FIXTURE_ROOT}"
  ./scripts/preflight-image-cache.sh
)

if failure_output="$(terraform_variable_value missing_variable 2>&1)"; then
  printf 'Expected an undeclared Terraform variable lookup to fail.\n' >&2
  exit 1
fi
[[ "${failure_output}" == *"Could not resolve var.missing_variable"* ]] || {
  printf 'Expected a clear Terraform variable lookup error, got: %s\n' "${failure_output}" >&2
  exit 1
}

printf 'Terraform variable resolution regression tests passed\n'

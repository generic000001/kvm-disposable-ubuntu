#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/common.sh"

[[ "${KVM_RUNTIME_TEST:-}" == "1" ]] || die "Run this destructive integration test explicitly with make runtime-test."

umask 077

TEMP_ROOT=""
APPLY_STARTED=0
DESTROY_SUCCEEDED=0
VM_NAME=""
POOL_NAME=""
POOL_PATH=""
LIBVIRT_URI="qemu:///system"
TERRAFORM_TEST_DIR=""
SSH_PRIVATE_KEY_PATH=""
SSH_PUBLIC_KEY_PATH=""

cleanup() {
  local exit_status=$?
  trap - EXIT INT TERM

  if [[ "${APPLY_STARTED}" -eq 1 && "${DESTROY_SUCCEEDED}" -eq 0 ]]; then
    printf '[INFO] Attempting Terraform cleanup for test VM %s.\n' "${VM_NAME}" >&2
    if ! destroy_test_deployment; then
      printf '[ERROR] Automatic cleanup failed. Isolated Terraform state is preserved at %s.\n' "${TERRAFORM_TEST_DIR}" >&2
      exit_status=1
    fi
  fi

  if [[ -n "${TEMP_ROOT}" ]]; then
    if [[ "${APPLY_STARTED}" -eq 0 || "${DESTROY_SUCCEEDED}" -eq 1 ]]; then
      rm -rf -- "${TEMP_ROOT}"
    else
      printf '[ERROR] Preserve the isolated test directory for manual cleanup: %s\n' "${TEMP_ROOT}" >&2
    fi
  fi

  exit "${exit_status}"
}

destroy_test_deployment() {
  timeout --signal=TERM --kill-after=30s 1200s \
    terraform -chdir="${TERRAFORM_TEST_DIR}" destroy -auto-approve -input=false -no-color \
    || return 1

  virsh -c "${LIBVIRT_URI}" uri >/dev/null 2>&1 || {
    printf '[ERROR] Cannot verify test resource cleanup because libvirt is unavailable.\n' >&2
    return 1
  }
  if virsh -c "${LIBVIRT_URI}" dominfo "${VM_NAME}" >/dev/null 2>&1; then
    printf '[ERROR] Terraform destroy returned success but test domain %s still exists.\n' "${VM_NAME}" >&2
    return 1
  fi
  if virsh -c "${LIBVIRT_URI}" pool-info "${POOL_NAME}" >/dev/null 2>&1; then
    printf '[ERROR] Terraform destroy returned success but test pool %s still exists.\n' "${POOL_NAME}" >&2
    return 1
  fi
  if [[ -d "${POOL_PATH}" ]] && ! rmdir -- "${POOL_PATH}"; then
    printf '[ERROR] Test pool path is not empty or cannot be removed: %s\n' "${POOL_PATH}" >&2
    return 1
  fi

  DESTROY_SUCCEEDED=1
  log "Terraform destroy removed the test domain and pool."
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

preflight_host() {
  load_os_release
  [[ "${ID}" == "ubuntu" && "${VERSION_CODENAME:-}" == "resolute" ]] \
    || die "Runtime validation requires the documented Ubuntu 26.04 (resolute) host."
  [[ "$(host_architecture)" == "x86_64" ]] \
    || die "Runtime validation requires an x86_64 host."
  [[ -e /dev/kvm ]] || die "KVM device /dev/kvm is unavailable."

  local required_command
  for required_command in terraform virsh qemu-system-x86_64 ssh ssh-keygen timeout python3; do
    ensure_command "${required_command}"
  done
  [[ -r "${MANIFEST_PATH}" ]] \
    || die "Libvirt runtime identity is missing; run bootstrap.sh or scripts/record-libvirt-runtime-identity.sh first."
  python3 - "${MANIFEST_PATH}" <<'PY' || die "Libvirt runtime UID/GID are missing from ${MANIFEST_PATH}."
import json
import sys

with open(sys.argv[1], encoding="utf-8") as manifest_file:
    manifest = json.load(manifest_file)
if not manifest.get("detected_libvirt_qemu_uid") or not manifest.get("detected_kvm_gid"):
    raise SystemExit(1)
PY

  [[ "$(virsh -c "${LIBVIRT_URI}" uri)" == "${LIBVIRT_URI}" ]] \
    || die "Could not connect to libvirt at ${LIBVIRT_URI}."
  virsh -c "${LIBVIRT_URI}" net-info default | grep -E '^Active:[[:space:]]+yes$' >/dev/null \
    || die "The libvirt default network must already be active; runtime validation will not change host networking."
}

assert_no_resource_collision() {
  [[ ! -e "${POOL_PATH}" && ! -L "${POOL_PATH}" ]] || die "Refusing to use existing test pool path: ${POOL_PATH}"
  if virsh -c "${LIBVIRT_URI}" pool-info "${POOL_NAME}" >/dev/null 2>&1; then
    die "Refusing to use existing libvirt pool: ${POOL_NAME}"
  fi
  if virsh -c "${LIBVIRT_URI}" dominfo "${VM_NAME}" >/dev/null 2>&1; then
    die "Refusing to use existing libvirt domain: ${VM_NAME}"
  fi
}

prepare_isolated_terraform_root() {
  mkdir -p -- "${TERRAFORM_TEST_DIR}/cloud-init"
  cp -- "${TERRAFORM_DIR}"/*.tf "${TERRAFORM_TEST_DIR}/"
  cp -- "${TERRAFORM_DIR}/.terraform.lock.hcl" "${TERRAFORM_TEST_DIR}/"
  cp -- "${TERRAFORM_DIR}/cloud-init/"*.tftpl "${TERRAFORM_TEST_DIR}/cloud-init/"
}

discover_vm_ip() {
  local output address
  output="$(virsh -c "${LIBVIRT_URI}" domifaddr "${VM_NAME}" --source lease 2>/dev/null || true)"
  address="$(awk '/ipv4/ {print $4; exit}' <<<"${output}")"
  if [[ -z "${address}" ]]; then
    output="$(virsh -c "${LIBVIRT_URI}" net-dhcp-leases default 2>/dev/null || true)"
    address="$(awk -v vm_name="${VM_NAME}" '$6 == vm_name {print $5; exit}' <<<"${output}")"
  fi

  address="${address%%/*}"
  if [[ "${address}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    printf '%s\n' "${address}"
    return 0
  fi
  return 1
}

wait_for_ssh() {
  local attempt ip_address
  for ((attempt = 1; attempt <= 30; attempt += 1)); do
    if ip_address="$(discover_vm_ip)" &&
      timeout --signal=TERM --kill-after=5s 5s \
        ssh -i "${SSH_PRIVATE_KEY_PATH}" \
          -o IdentityAgent=none \
          -o IdentitiesOnly=yes \
          -o BatchMode=yes \
          -o ConnectTimeout=3 \
          -o StrictHostKeyChecking=accept-new \
          -o "UserKnownHostsFile=${TEMP_ROOT}/known_hosts" \
          "ubuntu@${ip_address}" true; then
      printf '%s\n' "${ip_address}"
      return 0
    fi

    if [[ "${attempt}" -lt 30 ]]; then
      printf '[INFO] Waiting for VM SSH readiness (attempt %s/30).\n' "${attempt}" >&2
      sleep 5
    fi
  done
  return 1
}

main() {
  preflight_host
  ensure_command curl
  ensure_command gpg
  ensure_command sha256sum
  ensure_command awk
  ensure_command grep

  local suffix image_path ip_address domain_state cloud_init_status
  suffix="$(date +%s)-$$"
  VM_NAME="kvm-runtime-${suffix}"
  POOL_NAME="kvm-runtime-${suffix}-pool"
  POOL_PATH="/var/lib/libvirt/images/kvm-disposable-ubuntu-runtime-${suffix}"
  assert_no_resource_collision

  TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kvm-runtime-validation.XXXXXXXX")"
  TERRAFORM_TEST_DIR="${TEMP_ROOT}/terraform"
  SSH_PRIVATE_KEY_PATH="${TEMP_ROOT}/id_ed25519"
  SSH_PUBLIC_KEY_PATH="${SSH_PRIVATE_KEY_PATH}.pub"
  ssh-keygen -q -t ed25519 -N '' -f "${SSH_PRIVATE_KEY_PATH}" -C "${VM_NAME}"
  prepare_isolated_terraform_root

  timeout --signal=TERM --kill-after=30s 1800s "${REPO_ROOT}/scripts/download-image.sh"
  "${REPO_ROOT}/scripts/verify-image.sh" >/dev/null
  image_path="${REPO_ROOT}/images/ubuntu-26.04-server-cloudimg-amd64.img"
  [[ -r "${image_path}" ]] || die "Verified Ubuntu cloud image is not readable: ${image_path}"

  export TF_VAR_vm_name="${VM_NAME}"
  export TF_VAR_libvirt_pool_name="${POOL_NAME}"
  export TF_VAR_libvirt_pool_path="${POOL_PATH}"
  export TF_VAR_ubuntu_image_path="${image_path}"
  export TF_VAR_ssh_public_key_path="${SSH_PUBLIC_KEY_PATH}"
  export TF_VAR_vm_vcpus=2
  export TF_VAR_vm_memory_mb=4096
  export TF_VAR_vm_disk_size_gb=32
  export TF_VAR_install_docker=true
  export TF_VAR_install_qemu_guest_agent=true
  export TF_VAR_start_vm=true

  log "Using isolated Terraform state at ${TERRAFORM_TEST_DIR}."
  log "Using unique libvirt pool ${POOL_NAME} and VM ${VM_NAME}."
  terraform -chdir="${TERRAFORM_TEST_DIR}" fmt -check -recursive
  timeout --signal=TERM --kill-after=30s 600s \
    terraform -chdir="${TERRAFORM_TEST_DIR}" init -backend=false -input=false -lockfile=readonly -no-color
  terraform -chdir="${TERRAFORM_TEST_DIR}" validate -no-color

  APPLY_STARTED=1
  timeout --signal=TERM --kill-after=30s 1200s \
    terraform -chdir="${TERRAFORM_TEST_DIR}" apply -auto-approve -input=false -no-color

  domain_state="$(virsh -c "${LIBVIRT_URI}" domstate "${VM_NAME}")"
  [[ "${domain_state}" == "running" ]] || die "Expected test VM ${VM_NAME} to be running; state is ${domain_state}."
  ip_address="$(wait_for_ssh)" || die "VM ${VM_NAME} did not become reachable over SSH within the bounded retry window."
  log "VM SSH is ready at ${ip_address}."

  timeout --signal=TERM --kill-after=30s 1800s \
    ssh -i "${SSH_PRIVATE_KEY_PATH}" \
      -o IdentityAgent=none \
      -o IdentitiesOnly=yes \
      -o BatchMode=yes \
      -o ConnectTimeout=5 \
      -o StrictHostKeyChecking=accept-new \
      -o "UserKnownHostsFile=${TEMP_ROOT}/known_hosts" \
      "ubuntu@${ip_address}" \
      'cloud-init status --wait || sudo -n cloud-init status --wait'
  cloud_init_status="$(
    ssh -i "${SSH_PRIVATE_KEY_PATH}" \
      -o IdentityAgent=none \
      -o IdentitiesOnly=yes \
      -o BatchMode=yes \
      -o ConnectTimeout=5 \
      -o StrictHostKeyChecking=accept-new \
      -o "UserKnownHostsFile=${TEMP_ROOT}/known_hosts" \
      "ubuntu@${ip_address}" \
      'cloud-init status --long || sudo -n cloud-init status --long'
  )"
  grep -Eq '^status: done$' <<<"${cloud_init_status}" \
    || die "Cloud-init did not report successful completion:\n${cloud_init_status}"
  log "Guest cloud-init completed successfully."

  destroy_test_deployment || die "Test deployment cleanup did not complete successfully."
  log "Runtime validation passed on the supported KVM/libvirt host."
}

main "$@"

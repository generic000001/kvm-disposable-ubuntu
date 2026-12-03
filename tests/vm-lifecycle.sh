#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

FAKE_BIN="${TEST_ROOT}/bin"
mkdir -p -- "${FAKE_BIN}"

cat >"${FAKE_BIN}/terraform" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ " $* " == *" console "* ]]; then
  IFS= read -r expression
  case "${expression}" in
    local.pool_name) printf '"%s"\n' kvm-disposable-ubuntu-pool ;;
    local.pool_path) printf '"%s"\n' /var/lib/libvirt/images/kvm-disposable-ubuntu ;;
    var.vm_name) printf '"%s"\n' disposable-ubuntu ;;
    local.managed_volume_permissions_revision) printf '"%s"\n' test-revision ;;
    local.base_volume_name) printf '"%s"\n' disposable-ubuntu-base.qcow2 ;;
    local.guest_volume_name) printf '"%s"\n' disposable-ubuntu-overlay.qcow2 ;;
    local.seed_volume_name) printf '"%s"\n' disposable-ubuntu-cloudinit.iso ;;
    *) exit 1 ;;
  esac
  exit 0
fi
if [[ " $* " == *" state list "* ]]; then
  exit 0
fi
if [[ "${EMPTY_OUTPUTS:-0}" == 1 ]]; then
  exit 0
fi
case "${*: -1}" in
  vm_name) printf '%s\n' disposable-ubuntu ;;
  libvirt_connection_uri) printf '%s\n' qemu:///system ;;
  *) exit 1 ;;
esac
EOF
chmod +x "${FAKE_BIN}/terraform"

cat >"${FAKE_BIN}/virsh" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >>"${VIRSH_CALLS}"
case " $* " in
  *" dominfo disposable-ubuntu "*) printf 'Name: disposable-ubuntu\n' ;;
  *" domstate disposable-ubuntu "*) printf '%s\n' "${VM_STATE:-running}" ;;
  *" shutdown disposable-ubuntu "*) ;;
  *" start disposable-ubuntu "*) ;;
  *" domifaddr disposable-ubuntu "*) ;;
  *" net-dhcp-leases default "*) ;;
  *) exit 1 ;;
esac
EOF
chmod +x "${FAKE_BIN}/virsh"

(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/virsh-calls" make stop >"${TEST_ROOT}/running-output" 2>&1
)
grep -Fq "shutdown disposable-ubuntu" "${TEST_ROOT}/virsh-calls" || {
  cat "${TEST_ROOT}/running-output" >&2
  printf 'Expected make stop to request graceful shutdown of a running VM.\n' >&2
  exit 1
}

(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/virsh-calls" VM_STATE="shut off" make stop >"${TEST_ROOT}/stopped-output" 2>&1
)
[[ "$(grep -c " shutdown disposable-ubuntu$" "${TEST_ROOT}/virsh-calls")" -eq 1 ]] || {
  printf 'Expected make stop not to send another shutdown request for a stopped VM.\n' >&2
  exit 1
}
grep -Fq "already stopped" "${TEST_ROOT}/stopped-output" || {
  cat "${TEST_ROOT}/stopped-output" >&2
  printf 'Expected make stop to report that the VM is already stopped.\n' >&2
  exit 1
}

(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/virsh-calls" EMPTY_OUTPUTS=1 make stop >"${TEST_ROOT}/empty-output" 2>&1
)
grep -Fq -- "-c qemu:///system dominfo disposable-ubuntu" "${TEST_ROOT}/virsh-calls" || {
  cat "${TEST_ROOT}/empty-output" >&2
  printf 'Expected empty Terraform outputs to fall back to the configured defaults.\n' >&2
  exit 1
}

(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/virsh-calls" VM_STATE="shut off" make start >"${TEST_ROOT}/start-output" 2>&1
)
grep -Fq " start disposable-ubuntu" "${TEST_ROOT}/virsh-calls" || {
  cat "${TEST_ROOT}/start-output" >&2
  printf 'Expected make start to start a stopped VM.\n' >&2
  exit 1
}

start_count="$(grep -c " start disposable-ubuntu$" "${TEST_ROOT}/virsh-calls")"
(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/virsh-calls" VM_STATE="running" make start >"${TEST_ROOT}/already-running-output" 2>&1
)
[[ "$(grep -c " start disposable-ubuntu$" "${TEST_ROOT}/virsh-calls")" -eq "${start_count}" ]] || {
  printf 'Expected make start not to send another start request for a running VM.\n' >&2
  exit 1
}
grep -Fq "already running" "${TEST_ROOT}/already-running-output" || {
  cat "${TEST_ROOT}/already-running-output" >&2
  printf 'Expected make start to report that the VM is already running.\n' >&2
  exit 1
}

(
  cd -- "${REPO_ROOT}"
  PATH="${FAKE_BIN}:${PATH}" VIRSH_CALLS="${TEST_ROOT}/status-virsh-calls" VM_STATE="shut off" MAX_ATTEMPTS=1 SLEEP_SECONDS=0 make status >"${TEST_ROOT}/status-output" 2>&1
)
grep -Fq "VM IPv4                      not queried (VM state: shut off)" "${TEST_ROOT}/status-output" || {
  cat "${TEST_ROOT}/status-output" >&2
  printf 'Expected make status to skip IP discovery for a stopped VM.\n' >&2
  exit 1
}
if grep -Eq "domifaddr disposable-ubuntu|net-dhcp-leases default" "${TEST_ROOT}/status-virsh-calls"; then
  printf 'Expected make status not to query IP leases for a stopped VM.\n' >&2
  exit 1
fi

printf 'VM lifecycle regression passed\n'

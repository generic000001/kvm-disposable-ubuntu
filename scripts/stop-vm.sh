#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

main() {
  local vm_name uri state
  ensure_command virsh

  vm_name="$(terraform_output_raw vm_name 2>/dev/null || true)"
  vm_name="${vm_name:-$(default_vm_name)}"
  uri="$(terraform_output_raw libvirt_connection_uri 2>/dev/null || true)"
  uri="${uri:-qemu:///system}"
  virsh -c "${uri}" dominfo "${vm_name}" >/dev/null ||
    die "VM ${vm_name} was not found on ${uri}."

  state="$(virsh -c "${uri}" domstate "${vm_name}" | tr -d '\r')"
  case "${state}" in
    "shut off")
      log "VM ${vm_name} is already stopped."
      ;;
    "in shutdown")
      log "VM ${vm_name} is already shutting down."
      ;;
    *)
      virsh -c "${uri}" shutdown "${vm_name}"
      log "Requested graceful shutdown of VM ${vm_name}; its resources are preserved."
      ;;
  esac
}

main "$@"

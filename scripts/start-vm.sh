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
    running|idle|blocked)
      log "VM ${vm_name} is already running."
      ;;
    "in shutdown")
      die "VM ${vm_name} is still shutting down; wait for it to stop before starting it."
      ;;
    *)
      virsh -c "${uri}" start "${vm_name}"
      log "Started VM ${vm_name}; its existing resources are preserved."
      ;;
  esac
}

main "$@"

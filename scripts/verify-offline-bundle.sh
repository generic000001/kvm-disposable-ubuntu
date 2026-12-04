#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

main() {
  ensure_command sha256sum
  ensure_command gpg
  local bundle_path hash_path signature_path trusted_fingerprint signature_status signer_fingerprint

  bundle_path="${1:-}"
  if [[ -z "${bundle_path}" ]]; then
    bundle_path="$(find "${DIST_DIR}" -maxdepth 1 -type f -name "${PROJECT_SLUG}-*.tar.gz" | sort | tail -n 1)"
  fi
  [[ -n "${bundle_path}" ]] || die "No bundle path supplied and no bundle found in ${DIST_DIR}"

  hash_path="${bundle_path}.sha256"
  signature_path="${hash_path}.asc"
  trusted_fingerprint="${OFFLINE_BUNDLE_TRUSTED_FINGERPRINT:-}"
  [[ "${trusted_fingerprint}" =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]] \
    || die "Set OFFLINE_BUNDLE_TRUSTED_FINGERPRINT to the independently trusted full public-key fingerprint."

  [[ -f "${bundle_path}" ]] || die "Bundle not found: ${bundle_path}"
  [[ -f "${hash_path}" ]] || die "Bundle checksum file not found: ${hash_path}"
  [[ -f "${signature_path}" ]] || die "Bundle checksum signature not found: ${signature_path}"

  if ! signature_status="$(gpg --batch --status-fd 1 --verify "${signature_path}" "${hash_path}" 2>/dev/null)"; then
    die "Offline bundle checksum signature verification failed."
  fi
  if ! signer_fingerprint="$(awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" { print $NF; count++ } END { if (count != 1) exit 1 }' <<<"${signature_status}")"; then
    die "Could not determine the offline bundle signature identity."
  fi
  [[ "${signer_fingerprint}" == "${trusted_fingerprint^^}" ]] \
    || die "Offline bundle was signed by ${signer_fingerprint}, not the trusted fingerprint ${trusted_fingerprint^^}."

  (
    cd -- "$(dirname -- "${bundle_path}")"
    sha256sum --check "$(basename -- "${hash_path}")"
  )
}

main "$@"

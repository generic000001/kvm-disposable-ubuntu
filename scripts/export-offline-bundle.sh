#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

main() {
  ensure_command tar
  ensure_command sha256sum
  ensure_command gpg

  local signing_fingerprint="${OFFLINE_BUNDLE_SIGNING_FINGERPRINT:-}"
  [[ "${signing_fingerprint}" =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]] \
    || die "Set OFFLINE_BUNDLE_SIGNING_FINGERPRINT to the full fingerprint of the bundle-signing key."
  gpg --batch --list-secret-keys "${signing_fingerprint}" >/dev/null 2>&1 \
    || die "Bundle-signing private key not found for fingerprint ${signing_fingerprint}."

  create_local_dirs

  local timestamp bundle_name bundle_path hash_path signature_path
  timestamp="$(date +%Y%m%dT%H%M%S)"
  bundle_name="${PROJECT_SLUG}-${timestamp}.tar.gz"
  bundle_path="${DIST_DIR}/${bundle_name}"
  hash_path="${bundle_path}.sha256"
  signature_path="${hash_path}.asc"

  [[ -f "${IMAGES_DIR}/${DEFAULT_IMAGE_FILENAME}" ]] || die "Image cache missing; run make prepare-offline first."
  [[ -d "${CACHE_DIR}/terraform/provider-mirror" ]] || die "Provider mirror missing; run make prepare-offline first."

  tar -C "${REPO_ROOT}" -czf "${bundle_path}" \
    --exclude='.git' \
    --exclude='.terraform' \
    --exclude='terraform/.terraform' \
    --exclude='dist' \
    --exclude='*.tfstate*' \
    --exclude='*.tfplan' \
    README.md LICENSE Makefile .editorconfig .gitignore bootstrap.sh remove-host-tools.sh scripts terraform images examples packer .cache/terraform/provider-mirror

  (
    cd -- "$(dirname -- "${bundle_path}")"
    sha256sum -- "$(basename -- "${bundle_path}")" >"$(basename -- "${hash_path}")"
  )
  gpg --batch --armor --detach-sign --local-user "${signing_fingerprint}" \
    --output "${signature_path}" "${hash_path}" \
    || die "Failed to sign offline bundle checksum with ${signing_fingerprint}."
  log "Offline bundle written to ${bundle_path}"
  log "Bundle checksum written to ${hash_path}"
  log "Bundle checksum signature written to ${signature_path}"
}

main "$@"

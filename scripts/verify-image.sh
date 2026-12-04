#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

main() {
  ensure_repo_layout
  create_local_dirs
  ensure_command sha256sum
  ensure_command awk

  local image_path sums_path signature_path expected_sum actual_sum
  local -a manifest_entry=()
  image_path="${IMAGES_DIR}/${DEFAULT_IMAGE_FILENAME}"
  sums_path="${image_path}.SHA256SUMS"
  signature_path="${image_path}.SHA256SUMS.gpg"

  [[ -f "${image_path}" ]] || die "Cached image missing: ${image_path}"
  verify_ubuntu_cloud_image_signature "${sums_path}" "${signature_path}"

  mapfile -t manifest_entry < <(find_sha256_manifest_entry "${sums_path}" "${DEFAULT_IMAGE_FILENAME}") \
    || die "Checksum manifest does not contain a valid entry for ${DEFAULT_IMAGE_FILENAME}"
  [[ ${#manifest_entry[@]} -eq 2 ]] || die "Invalid checksum parser result for ${DEFAULT_IMAGE_FILENAME}"
  log "Matched checksum manifest entry: ${manifest_entry[0]}"
  expected_sum="${manifest_entry[1]}"
  log "Extracted checksum: ${expected_sum}"

  actual_sum="$(sha256sum "${image_path}" | awk '{print $1}')"
  [[ "${expected_sum}" == "${actual_sum}" ]] || die "Cached image checksum verification failed."

  log "Image verification succeeded for ${image_path}"
  printf '%s\n' "${actual_sum}"
}

main "$@"

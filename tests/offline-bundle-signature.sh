#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

command -v gpg >/dev/null 2>&1 || {
  printf '[ERROR] gpg is required for offline bundle signature tests.\n' >&2
  exit 1
}

TEST_REPO="${TEST_ROOT}/repo"
SIGNER_HOME="${TEST_ROOT}/signer"
VERIFIER_HOME="${TEST_ROOT}/verifier"
UNTRUSTED_HOME="${TEST_ROOT}/untrusted"
mkdir -p -- "${TEST_REPO}" "${SIGNER_HOME}" "${VERIFIER_HOME}" "${UNTRUSTED_HOME}"
chmod 700 "${SIGNER_HOME}" "${VERIFIER_HOME}" "${UNTRUSTED_HOME}"

for path in README.md LICENSE Makefile .editorconfig .gitignore bootstrap.sh remove-host-tools.sh; do
  printf 'offline bundle test fixture\n' >"${TEST_REPO}/${path}"
done
mkdir -p \
  "${TEST_REPO}/scripts" \
  "${TEST_REPO}/terraform" \
  "${TEST_REPO}/terraform/modules/test-module" \
  "${TEST_REPO}/images" \
  "${TEST_REPO}/examples" \
  "${TEST_REPO}/packer" \
  "${TEST_REPO}/.cache/terraform/provider-mirror"
cp -- "${REPO_ROOT}/scripts/common.sh" \
  "${REPO_ROOT}/scripts/export-offline-bundle.sh" \
  "${REPO_ROOT}/scripts/verify-offline-bundle.sh" \
  "${TEST_REPO}/scripts/"
printf 'image fixture\n' >"${TEST_REPO}/images/ubuntu-26.04-server-cloudimg-amd64.img"
printf 'required Terraform source\n' >"${TEST_REPO}/terraform/main.tf"
printf 'module fixture\n' >"${TEST_REPO}/terraform/modules/test-module/main.tf"
printf 'documented example\n' >"${TEST_REPO}/terraform/terraform.tfvars.example"
printf 'required provider fixture\n' >"${TEST_REPO}/.cache/terraform/provider-mirror/provider.fixture"
printf 'required example fixture\n' >"${TEST_REPO}/examples/compose.yaml"
printf 'required Packer fixture\n' >"${TEST_REPO}/packer/template.pkr.hcl"
printf 'local secret\n' >"${TEST_REPO}/terraform/terraform.tfvars"
printf 'local secret\n' >"${TEST_REPO}/terraform/test.auto.tfvars"
printf 'local secret\n' >"${TEST_REPO}/terraform/test.auto.tfvars.json"
printf 'local state\n' >"${TEST_REPO}/terraform/terraform.tfstate"
printf 'local plan\n' >"${TEST_REPO}/terraform/tfplan"
printf 'local plan\n' >"${TEST_REPO}/terraform/test.tfplan"
printf 'local override\n' >"${TEST_REPO}/terraform/local_override.tf"
printf 'local credentials\n' >"${TEST_REPO}/terraform/.terraformrc.local"
printf 'local secret\n' >"${TEST_REPO}/terraform/.env"
printf 'local secret\n' >"${TEST_REPO}/terraform/.env.local"
printf 'local secret\n' >"${TEST_REPO}/terraform/private.pem"
printf 'local secret\n' >"${TEST_REPO}/packer/id_test_key"

gpg --homedir "${SIGNER_HOME}" --batch --passphrase '' \
  --quick-generate-key "Offline Bundle Test <offline-bundle-test@example.invalid>" ed25519 sign 0 \
  >/dev/null 2>&1
signing_fingerprint="$(gpg --homedir "${SIGNER_HOME}" --with-colons --list-secret-keys \
  | awk -F: '$1 == "fpr" { print $10; exit }')"
[[ -n "${signing_fingerprint}" ]]
gpg --homedir "${SIGNER_HOME}" --batch --export "${signing_fingerprint}" >"${TEST_ROOT}/signer-public-key.gpg"
gpg --homedir "${VERIFIER_HOME}" --batch --import "${TEST_ROOT}/signer-public-key.gpg" >/dev/null 2>&1

(
  cd -- "${TEST_REPO}"
  GNUPGHOME="${SIGNER_HOME}" \
    XDG_STATE_HOME="${TEST_ROOT}/export-state" \
    OFFLINE_BUNDLE_SIGNING_FINGERPRINT="${signing_fingerprint}" \
    ./scripts/export-offline-bundle.sh
)

bundle_path="$(find "${TEST_REPO}/dist" -maxdepth 1 -type f -name '*.tar.gz' -print -quit)"
[[ -n "${bundle_path}" ]]
hash_path="${bundle_path}.sha256"
signature_path="${hash_path}.asc"
[[ -f "${hash_path}" && -f "${signature_path}" ]]

archive_contents="$(tar -tzf "${bundle_path}")"
LC_ALL=C sort -c <<<"${archive_contents}"
archive_contains() {
  local member="${1:?archive member required}"
  grep -Fxq -- "${member}" <<<"${archive_contents}" || {
    printf 'Expected offline bundle member: %s\n' "${member}" >&2
    exit 1
  }
}
archive_omits() {
  local member="${1:?archive member required}"
  if grep -Fxq -- "${member}" <<<"${archive_contents}"; then
    printf 'Unexpected offline bundle member: %s\n' "${member}" >&2
    exit 1
  fi
}

for member in \
  terraform/main.tf \
  terraform/modules/test-module/main.tf \
  terraform/terraform.tfvars.example \
  .cache/terraform/provider-mirror/provider.fixture \
  images/ubuntu-26.04-server-cloudimg-amd64.img \
  examples/compose.yaml \
  packer/template.pkr.hcl; do
  archive_contains "${member}"
done

for member in \
  terraform/terraform.tfvars \
  terraform/test.auto.tfvars \
  terraform/test.auto.tfvars.json \
  terraform/terraform.tfstate \
  terraform/tfplan \
  terraform/test.tfplan \
  terraform/local_override.tf \
  terraform/.terraformrc.local \
  terraform/.env \
  terraform/.env.local \
  terraform/private.pem \
  packer/id_test_key; do
  archive_omits "${member}"
done

verify_bundle() {
  local path="${1:?bundle path required}"
  local gnupg_home="${2:-${VERIFIER_HOME}}"
  local fingerprint="${3:-${signing_fingerprint}}"
  (
    cd -- "${TEST_REPO}"
    GNUPGHOME="${gnupg_home}" \
      OFFLINE_BUNDLE_TRUSTED_FINGERPRINT="${fingerprint}" \
      ./scripts/verify-offline-bundle.sh "${path}"
  ) >/dev/null
}

expect_failure() {
  local description="${1:?failure description required}"
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'Expected verification failure: %s\n' "${description}" >&2
    exit 1
  fi
}

verify_bundle "${bundle_path}"

make_bundle_copy() {
  local name="${1:?copy name required}"
  local destination="${TEST_ROOT}/${name}"
  mkdir -p -- "${destination}"
  cp -- "${bundle_path}" "${hash_path}" "${signature_path}" "${destination}/"
  printf '%s/%s\n' "${destination}" "$(basename -- "${bundle_path}")"
}

modified_archive="$(make_bundle_copy modified-archive)"
printf 'tampered\n' >>"${modified_archive}"
expect_failure "modified archive" verify_bundle "${modified_archive}"

modified_checksum="$(make_bundle_copy modified-checksum)"
printf '\n' >>"${modified_checksum}.sha256"
expect_failure "modified checksum manifest" verify_bundle "${modified_checksum}"

missing_signature="$(make_bundle_copy missing-signature)"
rm -- "${missing_signature}.sha256.asc"
expect_failure "missing signature" verify_bundle "${missing_signature}"

expect_failure "untrusted signer fingerprint" verify_bundle "${bundle_path}" "${VERIFIER_HOME}" "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
expect_failure "signer public key not provisioned" verify_bundle "${bundle_path}" "${UNTRUSTED_HOME}"

printf 'offline bundle signature regression tests passed\n'

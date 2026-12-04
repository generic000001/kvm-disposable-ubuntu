#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

FIXTURE_DIR="${TEST_ROOT}/fixtures"
FAKE_BIN="${TEST_ROOT}/bin"
mkdir -p -- "${FIXTURE_DIR}" "${FAKE_BIN}"

printf 'controlled Ubuntu image fixture\n' >"${FIXTURE_DIR}/image.img"
printf 'different image fixture\n' >"${FIXTURE_DIR}/wrong-image.img"
printf 'controlled detached signature\n' >"${FIXTURE_DIR}/signature.gpg"
image_sum="$(sha256sum "${FIXTURE_DIR}/image.img" | awk '{print $1}')"
printf '%s  ubuntu-26.04-server-cloudimg-amd64.img\n' "${image_sum}" >"${FIXTURE_DIR}/SHA256SUMS"

cat >"${FAKE_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

output=""
head_request=0
url=""
while (($#)); do
  case "$1" in
    -o)
      shift
      output="${1:?missing output path}"
      ;;
    --head)
      head_request=1
      ;;
    http*)
      url="$1"
      ;;
  esac
  shift
done

if [[ "${head_request}" -eq 1 ]]; then
  printf 'ETag: "test-etag"\nLast-Modified: Thu, 04 Dec 2026 10:00:00 GMT\n' >"${output}"
elif [[ "${url}" == */SHA256SUMS.gpg ]]; then
  cp -- "${FIXTURE_DIR}/signature.gpg" "${output}"
elif [[ "${url}" == */SHA256SUMS ]]; then
  cp -- "${FIXTURE_DIR}/SHA256SUMS" "${output}"
elif [[ "${url}" == *.img ]]; then
  cp -- "${IMAGE_FIXTURE}" "${output}"
elif [[ -z "${output}" ]]; then
  printf 'release [20261204]\n'
else
  printf 'Unexpected URL: %s\n' "${url}" >&2
  exit 1
fi
EOF
chmod +x "${FAKE_BIN}/curl"

cat >"${FAKE_BIN}/gpg" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

case " $* " in
  *" --list-keys "*|*" --recv-keys "*)
    exit 0
    ;;
  *" --with-colons --fingerprint "*)
    if [[ "${GPG_FINGERPRINT_MODE}" == "unexpected" ]]; then
      printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n'
    else
      printf 'fpr:::::::::D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81:\n'
    fi
    ;;
  *" --verify "*)
    [[ "${GPG_VERIFY_MODE}" == "valid" ]]
    ;;
  *)
    printf 'Unexpected gpg invocation: %s\n' "$*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "${FAKE_BIN}/gpg"

setup_repo() {
  local test_repo="${1:?test repo path required}"
  mkdir -p -- "${test_repo}/scripts" "${test_repo}/images" "${test_repo}/terraform"
  cp -- "${REPO_ROOT}/Makefile" "${test_repo}/Makefile"
  cp -- "${REPO_ROOT}/scripts/common.sh" "${REPO_ROOT}/scripts/download-image.sh" \
    "${REPO_ROOT}/scripts/verify-image.sh" "${test_repo}/scripts/"
}

run_case() {
  local name="${1:?case name required}"
  local expected_status="${2:?expected status required}"
  local fingerprint_mode="${3:?fingerprint mode required}"
  local signature_mode="${4:?signature mode required}"
  local image_fixture="${5:?image fixture required}"
  local test_repo="${TEST_ROOT}/${name}"
  local output="${TEST_ROOT}/${name}.output"
  local status

  setup_repo "${test_repo}"
  if (
    cd -- "${test_repo}"
    PATH="${FAKE_BIN}:${PATH}" \
      XDG_STATE_HOME="${TEST_ROOT}/${name}-state" \
      FIXTURE_DIR="${FIXTURE_DIR}" \
      IMAGE_FIXTURE="${image_fixture}" \
      GPG_FINGERPRINT_MODE="${fingerprint_mode}" \
      GPG_VERIFY_MODE="${signature_mode}" \
      make download-image
  ) >"${output}" 2>&1; then
    status=0
  else
    status=$?
  fi

  [[ "${status}" -eq "${expected_status}" ]] || {
    cat "${output}" >&2
    printf 'Case %s returned %s; expected %s.\n' "${name}" "${status}" "${expected_status}" >&2
    exit 1
  }

  local image_path="${test_repo}/images/ubuntu-26.04-server-cloudimg-amd64.img"
  if [[ "${expected_status}" -eq 0 ]]; then
    [[ -f "${image_path}" ]]
    [[ -f "${image_path}.SHA256SUMS" ]]
    [[ -f "${image_path}.SHA256SUMS.gpg" ]]
    [[ -f "${image_path}.metadata.json" ]]
    (
      cd -- "${test_repo}"
      PATH="${FAKE_BIN}:${PATH}" XDG_STATE_HOME="${TEST_ROOT}/${name}-state" \
        GPG_FINGERPRINT_MODE="${fingerprint_mode}" GPG_VERIFY_MODE="${signature_mode}" \
        ./scripts/verify-image.sh >/dev/null
    )
  else
    [[ ! -e "${image_path}" ]]
    [[ ! -e "${image_path}.SHA256SUMS" ]]
    [[ ! -e "${image_path}.SHA256SUMS.gpg" ]]
    [[ ! -e "${image_path}.metadata.json" ]]
    if [[ "${name}" != "checksum-mismatch" ]] \
      && grep -Fq 'Downloading official Ubuntu cloud image' "${output}"; then
      printf 'Case %s downloaded the image before accepting the manifest signature.\n' "${name}" >&2
      exit 1
    fi
  fi

  if find "${test_repo}/images" -maxdepth 1 -name '*.partial' -print -quit | grep -q .; then
    printf 'Case %s left partial files in the image cache.\n' "${name}" >&2
    exit 1
  fi
}

run_case valid 0 expected valid "${FIXTURE_DIR}/image.img"
run_case invalid-signature 2 expected invalid "${FIXTURE_DIR}/image.img"
run_case unexpected-fingerprint 2 unexpected valid "${FIXTURE_DIR}/image.img"
run_case checksum-mismatch 2 expected valid "${FIXTURE_DIR}/wrong-image.img"

printf 'download image signature regression tests passed\n'

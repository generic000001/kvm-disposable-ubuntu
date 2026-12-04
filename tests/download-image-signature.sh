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

if [[ -n "${TEMP_PATH_LOG:-}" && -n "${output}" ]]; then
  printf '%s\n' "${output}" >>"${TEMP_PATH_LOG}"
fi
if [[ -n "${CURL_DELAY:-}" ]]; then
  sleep "${CURL_DELAY}"
fi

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

create_predictable_partial_symlinks() {
  local image_path="${1:?image path required}"
  local sentinel_file="${2:?sentinel file required}"
  local path
  for path in \
    "${image_path}.partial" \
    "${image_path}.SHA256SUMS.partial" \
    "${image_path}.SHA256SUMS.gpg.partial" \
    "${image_path}.metadata.json.partial"; do
    ln -s -- "${sentinel_file}" "${path}"
  done
}

assert_predictable_partial_symlinks_preserved() {
  local image_path="${1:?image path required}"
  local sentinel_file="${2:?sentinel file required}"
  local path
  for path in \
    "${image_path}.partial" \
    "${image_path}.SHA256SUMS.partial" \
    "${image_path}.SHA256SUMS.gpg.partial" \
    "${image_path}.metadata.json.partial"; do
    [[ -L "${path}" ]]
    [[ "$(readlink -- "${path}")" == "${sentinel_file}" ]]
  done
  [[ "$(cat -- "${sentinel_file}")" == "pre-existing sentinel" ]]
}

assert_temp_paths_cleaned() {
  local test_repo="${1:?test repo required}"
  local path_log="${2:?temporary path log required}"
  local temp_path

  [[ -f "${path_log}" ]] || {
    printf 'Temporary path log missing: %s\n' "${path_log}" >&2
    exit 1
  }
  if [[ -n "$(sort "${path_log}" | uniq -d)" ]]; then
    printf 'A downloader invocation reused a temporary output path.\n' >&2
    exit 1
  fi
  while IFS= read -r temp_path; do
    [[ "${temp_path}" == "${test_repo}/images/.download-image."* ]] || {
      printf 'Temporary output was not staged in images/: %s\n' "${temp_path}" >&2
      exit 1
    }
    [[ ! -e "${temp_path}" && ! -L "${temp_path}" ]] || {
      printf 'Temporary output was not cleaned up: %s\n' "${temp_path}" >&2
      exit 1
    }
  done <"${path_log}"
}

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
  local path_log="${TEST_ROOT}/${name}.temp-paths"
  local status

  setup_repo "${test_repo}"
  local image_path="${test_repo}/images/ubuntu-26.04-server-cloudimg-amd64.img"
  local sentinel_file="${TEST_ROOT}/${name}.sentinel"
  printf 'pre-existing sentinel\n' >"${sentinel_file}"
  create_predictable_partial_symlinks "${image_path}" "${sentinel_file}"
  if (
    cd -- "${test_repo}"
    PATH="${FAKE_BIN}:${PATH}" \
      XDG_STATE_HOME="${TEST_ROOT}/${name}-state" \
      FIXTURE_DIR="${FIXTURE_DIR}" \
      IMAGE_FIXTURE="${image_fixture}" \
      GPG_FINGERPRINT_MODE="${fingerprint_mode}" \
      GPG_VERIFY_MODE="${signature_mode}" \
      TEMP_PATH_LOG="${path_log}" \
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

  if find "${test_repo}/images" -maxdepth 1 -name '.download-image.*' -print -quit | grep -q .; then
    printf 'Case %s left temporary files in the image cache.\n' "${name}" >&2
    exit 1
  fi
  assert_temp_paths_cleaned "${test_repo}" "${path_log}"
  assert_predictable_partial_symlinks_preserved "${image_path}" "${sentinel_file}"
}

run_concurrent_case() {
  local name="concurrent-runs"
  local test_repo="${TEST_ROOT}/${name}"
  local image_path="${test_repo}/images/ubuntu-26.04-server-cloudimg-amd64.img"
  local sentinel_file="${TEST_ROOT}/${name}.sentinel"
  local valid_log="${TEST_ROOT}/${name}.valid.temp-paths"
  local invalid_log="${TEST_ROOT}/${name}.invalid.temp-paths"
  local valid_output="${TEST_ROOT}/${name}.valid.output"
  local invalid_output="${TEST_ROOT}/${name}.invalid.output"
  local valid_status=0 invalid_status=0
  local valid_pid invalid_pid

  setup_repo "${test_repo}"
  printf 'pre-existing sentinel\n' >"${sentinel_file}"
  create_predictable_partial_symlinks "${image_path}" "${sentinel_file}"

  (
    cd -- "${test_repo}"
    PATH="${FAKE_BIN}:${PATH}" \
      XDG_STATE_HOME="${TEST_ROOT}/${name}-valid-state" \
      FIXTURE_DIR="${FIXTURE_DIR}" \
      IMAGE_FIXTURE="${FIXTURE_DIR}/image.img" \
      GPG_FINGERPRINT_MODE="expected" \
      GPG_VERIFY_MODE="valid" \
      TEMP_PATH_LOG="${valid_log}" \
      CURL_DELAY="0.05" \
      make download-image
  ) >"${valid_output}" 2>&1 &
  valid_pid=$!
  (
    cd -- "${test_repo}"
    PATH="${FAKE_BIN}:${PATH}" \
      XDG_STATE_HOME="${TEST_ROOT}/${name}-invalid-state" \
      FIXTURE_DIR="${FIXTURE_DIR}" \
      IMAGE_FIXTURE="${FIXTURE_DIR}/wrong-image.img" \
      GPG_FINGERPRINT_MODE="expected" \
      GPG_VERIFY_MODE="valid" \
      TEMP_PATH_LOG="${invalid_log}" \
      CURL_DELAY="0.05" \
      make download-image
  ) >"${invalid_output}" 2>&1 &
  invalid_pid=$!

  wait "${valid_pid}" || valid_status=$?
  wait "${invalid_pid}" || invalid_status=$?
  [[ "${valid_status}" -eq 0 ]] || {
    cat "${valid_output}" >&2
    printf 'Concurrent valid download returned %s; expected 0.\n' "${valid_status}" >&2
    exit 1
  }
  [[ "${invalid_status}" -eq 2 ]] || {
    cat "${invalid_output}" >&2
    printf 'Concurrent invalid download returned %s; expected 2.\n' "${invalid_status}" >&2
    exit 1
  }

  [[ -f "${image_path}" ]]
  [[ -f "${image_path}.SHA256SUMS" ]]
  [[ -f "${image_path}.SHA256SUMS.gpg" ]]
  [[ -f "${image_path}.metadata.json" ]]
  (
    cd -- "${test_repo}"
    PATH="${FAKE_BIN}:${PATH}" \
      XDG_STATE_HOME="${TEST_ROOT}/${name}-valid-state" \
      GPG_FINGERPRINT_MODE="expected" \
      GPG_VERIFY_MODE="valid" \
      ./scripts/verify-image.sh >/dev/null
  )

  cat "${valid_log}" "${invalid_log}" >"${TEST_ROOT}/${name}.all.temp-paths"
  assert_temp_paths_cleaned "${test_repo}" "${TEST_ROOT}/${name}.all.temp-paths"
  assert_predictable_partial_symlinks_preserved "${image_path}" "${sentinel_file}"
  if find "${test_repo}/images" -maxdepth 1 -name '.download-image.*' -print -quit | grep -q .; then
    printf 'Concurrent downloads left temporary files in the image cache.\n' >&2
    exit 1
  fi
}

run_case valid 0 expected valid "${FIXTURE_DIR}/image.img"
run_case invalid-signature 2 expected invalid "${FIXTURE_DIR}/image.img"
run_case unexpected-fingerprint 2 unexpected valid "${FIXTURE_DIR}/image.img"
run_case checksum-mismatch 2 expected valid "${FIXTURE_DIR}/wrong-image.img"
run_concurrent_case

printf 'download image signature regression tests passed\n'

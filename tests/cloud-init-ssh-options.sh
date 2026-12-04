#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

TEST_REPO="${TEST_ROOT}/repo with * characters"
FAKE_BIN="${TEST_ROOT}/bin"
SSH_CALLS="${TEST_ROOT}/ssh-calls"
mkdir -p -- "${TEST_REPO}/scripts" "${TEST_REPO}/terraform" "${FAKE_BIN}"
cp -- "${REPO_ROOT}/scripts/common.sh" \
  "${REPO_ROOT}/scripts/discover-vm-ip.sh" \
  "${REPO_ROOT}/scripts/wait-for-cloud-init.sh" \
  "${TEST_REPO}/scripts/"

cat >"${FAKE_BIN}/terraform" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' ubuntu
EOF
chmod +x "${FAKE_BIN}/terraform"

cat >"${FAKE_BIN}/virsh" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf 'vnet0 network default 192.0.2.10/24 ipv4\n'
EOF
chmod +x "${FAKE_BIN}/virsh"

cat >"${FAKE_BIN}/ssh" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' CALL >>"${SSH_CALLS}"
printf '<%s>\n' "$@" >>"${SSH_CALLS}"
EOF
chmod +x "${FAKE_BIN}/ssh"

expected_calls="${TEST_ROOT}/expected-calls"
known_hosts="${TEST_REPO}/.cache/known_hosts"
{
  printf '%s\n' CALL
  printf '<%s>\n' \
    -o BatchMode=yes \
    -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=accept-new \
    -o "UserKnownHostsFile=${known_hosts}" \
    ubuntu@192.0.2.10 \
    'cloud-init status --long || sudo cloud-init status --long'
  printf '%s\n' CALL
  printf '<%s>\n' \
    -o BatchMode=yes \
    -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=accept-new \
    -o "UserKnownHostsFile=${known_hosts}" \
    ubuntu@192.0.2.10 \
    'cloud-init status --wait >/tmp/cloud-init-wait.log 2>&1 || sudo cloud-init status --wait >/tmp/cloud-init-wait.log 2>&1'
} >"${expected_calls}"

PATH="${FAKE_BIN}:${PATH}" SSH_CALLS="${SSH_CALLS}" \
  "${TEST_REPO}/scripts/wait-for-cloud-init.sh" --status-only
PATH="${FAKE_BIN}:${PATH}" SSH_CALLS="${SSH_CALLS}" \
  "${TEST_REPO}/scripts/wait-for-cloud-init.sh"

diff -u -- "${expected_calls}" "${SSH_CALLS}" || {
  printf 'SSH did not receive the expected cloud-init arguments.\n' >&2
  exit 1
}

printf 'Cloud-init SSH options regression passed\n'

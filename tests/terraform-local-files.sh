#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

for path in terraform/terraform.tfvars terraform/tfplan; do
  if git -C "${REPO_ROOT}" ls-files --error-unmatch -- "${path}" >/dev/null 2>&1; then
    printf 'Local Terraform file is still tracked: %s\n' "${path}" >&2
    exit 1
  fi
done

TEST_REPO="${TEST_ROOT}/repo"
mkdir -p "${TEST_REPO}/terraform"
cp -- "${REPO_ROOT}/.gitignore" "${TEST_REPO}/.gitignore"
touch \
  "${TEST_REPO}/terraform/terraform.tfvars" \
  "${TEST_REPO}/terraform/tfplan" \
  "${TEST_REPO}/terraform/terraform.tfvars.example"
git -C "${TEST_REPO}" init --quiet

for path in terraform/terraform.tfvars terraform/tfplan; do
  if ! git -C "${TEST_REPO}" check-ignore --quiet --no-index -- "${path}"; then
    printf 'Local Terraform file is not ignored: %s\n' "${path}" >&2
    exit 1
  fi
done

if git -C "${TEST_REPO}" check-ignore --quiet --no-index -- terraform/terraform.tfvars.example; then
  printf 'Terraform example template must remain trackable.\n' >&2
  exit 1
fi

printf 'Terraform local-file ignore regression tests passed\n'

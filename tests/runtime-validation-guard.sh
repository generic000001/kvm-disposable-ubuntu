#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

if KVM_RUNTIME_TEST='' "${SCRIPT_DIR}/runtime-validation.sh" >"${TEST_ROOT}/output" 2>&1; then
  cat "${TEST_ROOT}/output" >&2
  printf 'Expected runtime validation to refuse execution without explicit opt-in.\n' >&2
  exit 1
fi

grep -Fq 'Run this destructive integration test explicitly with make runtime-test.' "${TEST_ROOT}/output" || {
  cat "${TEST_ROOT}/output" >&2
  printf 'Expected a clear opt-in refusal before host or VM operations.\n' >&2
  exit 1
}

printf 'runtime validation opt-in guard passed\n'

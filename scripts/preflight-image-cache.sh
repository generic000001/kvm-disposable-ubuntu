#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

main() {
  ensure_repo_layout
  ensure_command python3
  local configured_image_path
  configured_image_path="$(terraform_variable_value "ubuntu_image_path")"
  python3 - "${TERRAFORM_DIR}" "${configured_image_path}" <<'PY'
import os
import pathlib
import sys

terraform_dir, configured = sys.argv[1:]
resolved = os.path.expanduser(configured)
if not os.path.isabs(resolved):
    resolved = os.path.join(terraform_dir, resolved)
resolved = pathlib.Path(os.path.realpath(resolved))
if resolved.is_file():
    sys.exit(0)

message = (f"Ubuntu image cache not found:\n\n{resolved}\n\n"
      "Git worktrees do not share downloaded image caches.\n"
      "This worktree does not currently contain the required Ubuntu image.\n\n")

worktree_root = pathlib.Path(terraform_dir).parent
sibling_root = worktree_root.parent
has_sibling_cache = any(
    candidate.is_dir()
    and candidate != worktree_root
    and (candidate / "images" / resolved.name).is_file()
    for candidate in sibling_root.iterdir()
)
if has_sibling_cache:
    message += ("A cached image was found in another worktree.\n"
                "Consider copying it instead of downloading again.\n\n")

message += ("To restore the image cache run:\n\n"
            "make download-image\n"
            "make verify-image\n\n"
            "Or:\n\n"
            "make prepare-offline")
print(message, file=sys.stderr)
sys.exit(1)
PY
}

main "$@"

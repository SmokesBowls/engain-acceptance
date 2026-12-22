#!/bin/bash
# Launch a manifest installation of the existing Dragon (Mode A, VERIFY_ONLY):
#   <project>/dragon/launch_dragon_installation.sh
# runs <project> in Godot with Dragon's persistent worker, attached to Dragon's
# existing native Hermes session (the project's .godot/dragon_session_binding.json,
# written by dragon_provision.py).
#
# Presence: this launcher never starts a presence authority. The shared EngAIn
# coordinator named in dragon.project.json (presence.url) must already be running;
# without it the worker refuses to dispatch (fail closed). Unprotected and editing
# modes are removed from the environment and refused by the adapter if set later.
set -euo pipefail
DRAGON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$DRAGON_DIR")"
MANIFEST="$PROJECT_DIR/dragon.project.json"
if [[ ! -f "$MANIFEST" ]]; then
    echo "launch_dragon_installation.sh: no dragon.project.json in $PROJECT_DIR" >&2
    exit 2
fi
unset ENGAIN_PRESENCE_AUTHORITY_FAIL_OPEN_COMPAT ENGAIN_EDIT_APPROVAL_CONFIG ENGAIN_CONTINUITY_DISPATCH
export PYTHONDONTWRITEBYTECODE=1
exec "${PYTHON_COMMAND:-python3}" "$DRAGON_DIR/runtime_composition.py" \
    --godot-command "${GODOT_COMMAND:-godot}" \
    --project-dir "$PROJECT_DIR" \
    --installation "$MANIFEST"

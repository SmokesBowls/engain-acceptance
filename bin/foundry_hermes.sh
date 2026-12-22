#!/bin/bash
# Run Hermes as Foundry with Dragon's Hermes home hidden: only hermes-agent (read-only) and
# the foundry profile (writable) exist under ~/.hermes, so Hermes's profile-mode read-only
# fallback to the root auth.json (Dragon's login) has nothing to find.
#   foundry_hermes.sh auth add openai-codex --type oauth --no-browser   (Foundry's own login)
#   foundry_hermes.sh auth status openai-codex                          (independence check)
set -euo pipefail
H="$HOME/.hermes"
[[ -d "$H/profiles/foundry" ]] || { echo "no foundry profile" >&2; exit 2; }
exec bwrap --dev-bind / / --tmpfs "$H" \
    --ro-bind "$H/hermes-agent" "$H/hermes-agent" \
    --bind "$H/profiles/foundry" "$H/profiles/foundry" \
    --die-with-parent -- "$HOME/.local/bin/hermes" -p foundry "$@"

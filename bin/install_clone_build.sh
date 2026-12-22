#!/bin/bash
# Install the tested clone's Dragon + Foundry build into the disposable acceptance copy only,
# with the same file lists and res:// rewrite the semantic import tests check
# (tests/test_semantic_mode_a_import.py VENDORED/SCRIPTS, tests/test_foundry_semantic_import.py FOUNDRY_RUNTIME).
set -euo pipefail
CLONE=/mnt/data-drive/godot_engain_3d_avatar_configurable
COPY=/mnt/data-drive/engain_acceptance/semantic_copy
[[ "$(realpath "$COPY")" == /mnt/data-drive/engain_acceptance/* ]] || { echo "refusing: not the acceptance copy" >&2; exit 2; }
for f in hermes_session_adapter.py dragon_identity.py dragon_identity.json dragon_installation.py dragon_provision.py \
         dragon_audit.py dragon_session_binding.py dragon_edit_acceptance.py engain_continuity_client.py engain_scene_context.py \
         presence_authority_client.py runtime_composition.py runtime_launcher.py launch_dragon_installation.sh; do
    install -m "$(stat -c %a "$CLONE/$f")" "$CLONE/$f" "$COPY/dragon/$f"
done
for f in EngAInBridge3D.gd PerceptionCapture3D.gd DragonAudit.gd DragonInstallation.gd ControlHUD.gd DragonAvatar3D.gd; do
    install -m 644 "$CLONE/scripts/$f" "$COPY/dragon/scripts/$f"
done
for rel in scenes/DragonAvatar3D.tscn scenes/ControlHUD.tscn assets/dragon_3d_frames.tres; do
    sed -e 's|"res://scripts/|"res://dragon/scripts/|g' -e 's|"res://assets/|"res://dragon/assets/|g' "$CLONE/$rel" > "$COPY/dragon/$rel"
done
for f in plugin.cfg plugin.gd hermes_dock.gd hermes_bridge.gd edit_authority_client.gd edit_receipt_store.gd edit_stage.gd \
         coordination_report_validator.gd _lifecycle_probe.gd README.md foundry_egress_proxy.py foundry_workspace.gd \
         foundry_test_runner.gd foundry_observer.gd; do
    install -m 644 "$CLONE/addons/hermes_editor/$f" "$COPY/addons/hermes_editor/$f"
    [[ -f "$CLONE/addons/hermes_editor/$f.uid" ]] && install -m 644 "$CLONE/addons/hermes_editor/$f.uid" "$COPY/addons/hermes_editor/$f.uid"
done
echo "installed clone build into $COPY"

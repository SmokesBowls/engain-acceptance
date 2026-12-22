"""Per-project installation of the one existing Dragon (engain.dragon_installation.v1).

Dragon is one actor with one native Hermes session (dragon_identity.json). An
installation is a Godot project Dragon is present in. It owns only its own
project-local facts: project id, scene and node paths, mailbox, audit
directory, and how it reaches the shared presence coordinator. It never owns
Dragon's identity, profile or session: those stay in dragon_identity.json and
the project's session binding (dragon_session_binding.py).

No manifest (`<project>/dragon.project.json`) means the original source
installation (godot_engain_3d_avatar), with exactly the values that were
hard-coded before (LEGACY_SOURCE). A manifest that exists but does not
validate stops everything (fail closed); nothing falls back to the source's
mailbox, project root or audit directory.

Supported:
  continuity_mode CONTINUE_DRAGON     (Mode A: attach to the existing native session, genesis)
                  CLEAN_CONTINUATION  (Mode B: the installation's own native session, opened once
                                       at provisioning; never genesis)
  permissions     ["VERIFY_ONLY"]     (observation and conversation; no edit authority;
                                       foundry must be {enabled: false})
                  ["PROPOSE_EDITS"]   (VERIFY_ONLY plus: Dragon's [EDITOR_REQUEST]s are registered
                                       as EngAIn proposals and published to this installation's
                                       Foundry. It grants Dragon no edit or approval authority:
                                       EngAIn's own policy decides, a human approves, and Foundry
                                       executes only an EngAIn grant. foundry must be FOUNDRY_KEYS,
                                       naming Foundry's actor, its own Hermes profile, and the
                                       proposer credential config Dragon's adapter uses.)
  presence.mode   "attach"            (use the shared coordinator; never spawn one)
Anything else is refused rather than half-supported.

Capabilities (continuity_mode, permissions, foundry) are recorded at provisioning in
<project>/.godot/dragon_installation_record.json (RECORD_SCHEMA) and every launch requires the
manifest to match that record, so editing the manifest alone changes nothing: a change takes
`dragon_provision.py --installation M --change-capabilities` (the operator's explicit step), and
editing still needs EngAIn's policy to name this installation. An installation provisioned before
records existed has none; it may run only as VERIFY_ONLY + CONTINUE_DRAGON (never silently upgraded).
"""

from __future__ import annotations

import json
import re
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import dragon_paths

SCHEMA = "engain.dragon_installation.v1"
MANIFEST_FILENAME = "dragon.project.json"
# Dragon's actor id (decision H1, 2026-11-06): uuid5(NAMESPACE_DNS, "engain.actor.dragon").
# Identity only: it grants no permission.
DRAGON_ACTOR_ID = "18db34cf-09e9-5cbf-af02-82c6a44b7e5d"
# Foundry's actor id: uuid5(NAMESPACE_DNS, "engain.actor.foundry"). Identity only.
FOUNDRY_ACTOR_ID = "e7feb354-9f35-52de-a4e6-b394ee54e426"
CONTINUITY_MODES = ("CONTINUE_DRAGON", "CLEAN_CONTINUATION")
PERMISSION_SETS = (("VERIFY_ONLY",), ("PROPOSE_EDITS",))
FOUNDRY_KEYS = frozenset({"enabled", "actor_id", "hermes_profile", "proposer_config"})
RECORD_SCHEMA = "engain.dragon_installation_record.v1"
RECORD_FILENAME = "dragon_installation_record.json"
# Mailbox callers already owned by other installations of the same Dragon.
RESERVED_CALLER_IDS = frozenset({"dragon3d", "dragon2d"})
_KEYS = frozenset({
    "schema", "actor_id", "project_id", "installation_id", "project_root", "scene_path",
    "dragon_scene_path", "dragon_node_path", "transcript_node_path", "conversation_input_node_path",
    "bridge_script_path", "capture_root_res", "caller_id", "mailbox_root", "audit_dir",
    "continuity_mode", "permissions", "presence", "foundry",
})
_TOKEN = re.compile(r"^[a-z0-9][a-z0-9_]{2,63}$")
_RES_PATH = re.compile(r"^res://[A-Za-z0-9_./-]+$")
_NODE_PATH = re.compile(r"^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)*$")
_LOOPBACK_URL = re.compile(r"^http://127\.0\.0\.1:[0-9]{1,5}$")
_PROFILE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")   # edit_authority_client.gd's hermes_profile rule


class DragonInstallationError(RuntimeError):
    """The installation manifest is missing a required fact or names an unsupported mode."""


@dataclass(frozen=True)
class Installation:
    legacy: bool
    manifest_path: Path | None
    actor_id: str
    project_id: str
    installation_id: str
    project_root: Path
    scene_path: str
    dragon_scene_path: str
    dragon_node_path: str
    transcript_node_path: str
    conversation_input_node_path: str
    bridge_script_path: str
    capture_root_res: str
    caller_id: str
    mailbox_root: Path
    audit_dir: Path | None       # None: dragon_audit.py's own default (legacy)
    continuity_mode: str
    permissions: tuple[str, ...]
    presence_url: str | None     # None: presence_authority_client's own default (legacy)
    foundry: dict[str, Any] | None = None   # the manifest's foundry block (None: legacy)

    @property
    def verify_only(self) -> bool:
        return self.permissions == ("VERIFY_ONLY",)

    @property
    def propose_edits(self) -> bool:
        return self.permissions == ("PROPOSE_EDITS",)

    def capabilities(self) -> dict[str, Any]:
        """What the installation record pins (see the module doc)."""
        return {"continuity_mode": self.continuity_mode, "permissions": list(self.permissions),
                "foundry": dict(self.foundry or {})}


LEGACY_SOURCE = Installation(
    legacy=True, manifest_path=None, actor_id=DRAGON_ACTOR_ID, project_id="godot_3d_avatar",
    installation_id=str(uuid.uuid5(uuid.UUID(DRAGON_ACTOR_ID), "godot_3d_avatar")),
    project_root=Path("/mnt/data-drive/godot_engain_3d_avatar"), scene_path="res://scenes/Main.tscn",
    dragon_scene_path="res://scenes/DragonAvatar3D.tscn", dragon_node_path="World/DragonAvatar3D",
    transcript_node_path="UI/ControlHUD/Output", conversation_input_node_path="UI/ControlHUD/CollaborationInput",
    bridge_script_path="res://scripts/EngAInBridge3D.gd", capture_root_res="res://snapshots",
    caller_id="dragon3d", mailbox_root=Path("/mnt/data-drive/engain-runtime-mailboxes"), audit_dir=None,
    continuity_mode="CONTINUE_DRAGON", permissions=(), presence_url=None,
)


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise DragonInstallationError(message)


def _reject_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key, value in pairs:
        _require(key not in out, f"duplicate key {key!r}")
        out[key] = value
    return out


def load(manifest_path: Path) -> Installation:
    """Validate one manifest. Every refusal names the field."""
    manifest_path = Path(manifest_path).resolve()
    try:
        raw = json.loads(manifest_path.read_text(encoding="utf-8"), object_pairs_hook=_reject_duplicates)
    except (OSError, ValueError) as exc:
        raise DragonInstallationError(f"installation manifest unreadable: {manifest_path}: {exc}") from exc
    _require(isinstance(raw, dict) and set(raw) == _KEYS, f"manifest must contain exactly {sorted(_KEYS)}")
    _require(raw["schema"] == SCHEMA, f"schema must be {SCHEMA}")
    _require(raw["actor_id"] == DRAGON_ACTOR_ID, "actor_id must be Dragon's actor id")
    project_id = raw["project_id"]
    _require(isinstance(project_id, str) and bool(_TOKEN.fullmatch(project_id)) and project_id != LEGACY_SOURCE.project_id,
             "project_id must be a new lowercase token (not the source installation's)")
    _require(raw["installation_id"] == str(uuid.uuid5(uuid.UUID(DRAGON_ACTOR_ID), project_id)),
             "installation_id must be uuid5(actor_id, project_id)")
    project_root = Path(raw["project_root"]) if isinstance(raw["project_root"], str) else None
    _require(project_root is not None and project_root.is_absolute() and project_root.resolve() == manifest_path.parent,
             "project_root must be the absolute directory that contains the manifest")
    _require(project_root.resolve() != LEGACY_SOURCE.project_root, "a manifest cannot claim the source project")
    _require(raw["capture_root_res"] == "res://snapshots", "capture_root_res must be res://snapshots (the adapter's capture root)")
    for key in ("scene_path", "dragon_scene_path", "bridge_script_path", "capture_root_res"):
        _require(isinstance(raw[key], str) and bool(_RES_PATH.fullmatch(raw[key])) and ".." not in raw[key], f"{key} must be a res:// path")
    for key in ("dragon_node_path", "transcript_node_path", "conversation_input_node_path"):
        _require(isinstance(raw[key], str) and bool(_NODE_PATH.fullmatch(raw[key])), f"{key} must be a relative node path")
    caller_id = raw["caller_id"]
    _require(isinstance(caller_id, str) and bool(_TOKEN.fullmatch(caller_id)) and caller_id not in RESERVED_CALLER_IDS,
             f"caller_id must be a new token, not one of {sorted(RESERVED_CALLER_IDS)}")
    mailbox_root = Path(raw["mailbox_root"]) if isinstance(raw["mailbox_root"], str) else None
    _require(mailbox_root is not None and mailbox_root.is_absolute(), "mailbox_root must be absolute")
    audit_dir = Path(raw["audit_dir"]) if isinstance(raw["audit_dir"], str) else None
    _require(audit_dir is not None and audit_dir.is_absolute() and "dragon3d" not in audit_dir.parts,
             "audit_dir must be absolute and not the source installation's audit directory")
    _require(raw["continuity_mode"] in CONTINUITY_MODES, f"continuity_mode must be one of {list(CONTINUITY_MODES)}")
    _require(isinstance(raw["permissions"], list) and tuple(raw["permissions"]) in PERMISSION_SETS,
             f"permissions must be exactly one of {[list(p) for p in PERMISSION_SETS]}")
    presence = raw["presence"]
    _require(isinstance(presence, dict) and set(presence) == {"url", "mode"} and presence["mode"] == "attach"
             and isinstance(presence["url"], str) and bool(_LOOPBACK_URL.fullmatch(presence["url"])),
             "presence must be {url: http://127.0.0.1:<port>, mode: attach}")
    foundry = raw["foundry"]
    if raw["permissions"] == ["VERIFY_ONLY"]:
        _require(foundry == {"enabled": False}, "foundry must be {enabled: false} for VERIFY_ONLY")
    else:
        _require(isinstance(foundry, dict) and set(foundry) == FOUNDRY_KEYS and foundry["enabled"] is True,
                 f"foundry must be exactly {sorted(FOUNDRY_KEYS)} with enabled true for PROPOSE_EDITS")
        _require(foundry["actor_id"] == FOUNDRY_ACTOR_ID, "foundry.actor_id must be Foundry's actor id")
        _require(isinstance(foundry["hermes_profile"], str) and bool(_PROFILE.fullmatch(foundry["hermes_profile"]))
                 and foundry["hermes_profile"] != "default", "foundry.hermes_profile must name Foundry's own profile (not default)")
        config = foundry["proposer_config"]
        _require(isinstance(config, str) and Path(config).is_absolute() and ".." not in Path(config).parts,
                 "foundry.proposer_config must be an absolute path")
    return Installation(
        legacy=False, manifest_path=manifest_path, actor_id=raw["actor_id"], project_id=project_id,
        installation_id=raw["installation_id"], project_root=project_root.resolve(), scene_path=raw["scene_path"],
        dragon_scene_path=raw["dragon_scene_path"], dragon_node_path=raw["dragon_node_path"],
        transcript_node_path=raw["transcript_node_path"],
        conversation_input_node_path=raw["conversation_input_node_path"],
        bridge_script_path=raw["bridge_script_path"], capture_root_res=raw["capture_root_res"],
        caller_id=caller_id, mailbox_root=mailbox_root, audit_dir=audit_dir,
        continuity_mode=raw["continuity_mode"], permissions=tuple(raw["permissions"]), presence_url=presence["url"],
        foundry=dict(foundry),
    )


def record_path(project_root: Path) -> Path:
    """The record under the layout in force (dragon_paths.py): .engain/dragon/ for new installations."""
    return dragon_paths.record_path(Path(project_root), "installation_record")


def read_record(installation: Installation) -> dict[str, Any] | None:
    """The recorded capabilities, or None when the installation predates records. Malformed refuses."""
    path = record_path(installation.project_root)
    if not path.exists() and not path.is_symlink():
        return None
    _require(path.is_file() and not path.is_symlink(), f"installation record {path} is not a regular file")
    try:
        raw = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_reject_duplicates)
    except (OSError, ValueError) as exc:
        raise DragonInstallationError(f"installation record unreadable: {path}: {exc}") from exc
    _require(isinstance(raw, dict) and set(raw) == {"schema", "installation_id", "project_id", "capabilities", "recorded_at"}
             and raw["schema"] == RECORD_SCHEMA, f"installation record {path} is malformed")
    _require(raw["installation_id"] == installation.installation_id and raw["project_id"] == installation.project_id,
             "installation record belongs to another installation")
    return raw


def check_capabilities(installation: Installation) -> None:
    """Launch-time gate: the manifest's capabilities are the ones recorded at provisioning."""
    if installation.legacy:
        return
    record = read_record(installation)
    if record is None:
        _require(installation.verify_only and installation.continuity_mode == "CONTINUE_DRAGON",
                 "this installation has no capability record, so it may run only as VERIFY_ONLY CONTINUE_DRAGON; "
                 "record new capabilities with dragon_provision.py --change-capabilities")
        return
    _require(record["capabilities"] == installation.capabilities(),
             f"manifest capabilities {installation.capabilities()} differ from the recorded {record['capabilities']}; "
             "a change takes dragon_provision.py --change-capabilities")


def for_project(project_dir: Path) -> Installation:
    """The installation that owns project_dir: its manifest, or LEGACY_SOURCE when it has none."""
    manifest = Path(project_dir) / MANIFEST_FILENAME
    return load(manifest) if manifest.exists() else LEGACY_SOURCE

"""dragon_memory.py - an installation's Dragon memory: status, layout migration, optional full import.

    python3 dragon_memory.py status         --installation <project>/dragon.project.json
    python3 dragon_memory.py migrate-layout --installation <project>/dragon.project.json
    python3 dragon_memory.py import --from <source dragon.project.json> --to <destination dragon.project.json>
                                    [--replace-existing] [--dry-run] [--hermes-state-db PATH]

Owner decisions (2026-12-01):
  * The project owns its memory; Hermes and the model do not.
  * Importing another installation's memory is OPTIONAL and SEPARATE from installing (dragon_provision.py
    never transfers memory). It is for promoting Dragon from a testing installation to production, or a
    deliberate migration, and works without reinstalling.
  * Never overwrite destination memory without explicit approval (--replace-existing, which archives the
    destination's memory first; nothing is deleted). Never merge histories: an import replaces, whole.
  * Credentials are never memory: Hermes keeps its own authentication; files that look like credentials
    are refused, and the destination's own provider/model selection (inference.json) is never replaced.
  * Dragon only. Foundry's memory is transferred independently (not by this tool). Ob-Dragon is unrelated.

Dragon memory of an installation:
  session association   session_binding.json   which native Hermes session continues the conversation
  Hermes session state  hermes_session.json    the adapter's per-session state (processed requests, ...)
  conversation history  <audit_dir>/*          the installation's own transcript (dragon_audit.py)
  project memory        .engain/dragon/project_memory/  (when present)
  continuity journal    .engain/dragon/journal/         (when present; EngAIn session_journal files)
The Hermes conversation itself stays in Hermes; the binding is what carries it across installations.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sqlite3
import sys
import time
from pathlib import Path

import dragon_identity
import dragon_inference
import dragon_installation
import dragon_paths
import dragon_session_binding

DEFAULT_HERMES_STATE_DB = Path.home() / ".hermes" / "state.db"
MEMORY_DIRS = ("project_memory", "journal")          # under .engain/dragon/, copied whole when present
CREDENTIAL_NAME = re.compile(r"(?i)(secret|token|credential|password|api[_-]?key|private[_-]?key|auth\.json|\.pem$|\.key$)")
PID_FILE = ".godot/engain_hermes_adapter.pid"


class DragonMemoryError(RuntimeError):
    pass


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _stamp() -> str:
    return time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _running(project: Path) -> int:
    pid_file = project / PID_FILE
    try:
        pid = int(pid_file.read_text().strip())
        os.kill(pid, 0)
        return pid
    except (OSError, ValueError):
        return 0


def _regular_files(root: Path) -> list[Path]:
    out = []
    for p in sorted(root.rglob("*")):
        if p.is_symlink():
            raise DragonMemoryError(f"symlink in memory is refused: {p}")
        if p.is_file():
            out.append(p)
    return out


def _append_provenance(project: Path, entry: dict) -> None:
    path = dragon_paths.record_path(project, "memory_provenance")
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, (json.dumps(entry, sort_keys=True) + "\n").encode("utf-8"))
        os.fsync(fd)
    finally:
        os.close(fd)


# ------------------------------------------------------------------ inventory
def memory_items(inst: dragon_installation.Installation) -> list[dict]:
    """Every memory file of an installation: {kind, path, rel} (rel = path relative to its memory root)."""
    project = inst.project_root
    items = []
    for kind in ("session_binding", "hermes_session"):
        p = dragon_paths.record_path(project, kind)
        if p.exists():
            items.append({"kind": kind, "path": p, "rel": p.name})
    for d in MEMORY_DIRS:
        root = dragon_paths.engain_dir(project) / d
        if root.is_dir():
            items += [{"kind": d, "path": p, "rel": str(p.relative_to(root))} for p in _regular_files(root)]
    if inst.audit_dir is not None and inst.audit_dir.is_dir():
        items += [{"kind": "conversation_history", "path": p, "rel": str(p.relative_to(inst.audit_dir))}
                  for p in _regular_files(inst.audit_dir) if "archive" not in p.relative_to(inst.audit_dir).parts]
    for it in items:
        if CREDENTIAL_NAME.search(it["rel"]):
            raise DragonMemoryError(f"{it['path']} looks like a credential; credentials are never Dragon memory")
    return items


def status(inst: dragon_installation.Installation) -> dict:
    project = inst.project_root
    inference = dragon_inference.load(project)
    prov = dragon_paths.record_path(project, "memory_provenance")
    return {"project_id": inst.project_id, "installation_id": inst.installation_id,
            "continuity_mode": inst.continuity_mode, "layout": dragon_paths.layout(project),
            "inference": None if inference is None else f"{inference.provider}/{inference.model}",
            "running_pid": _running(project),
            "memory": [{"kind": i["kind"], "path": str(i["path"]), "bytes": i["path"].stat().st_size} for i in memory_items(inst)],
            "provenance_entries": sum(1 for _ in open(prov)) if prov.exists() else 0}


# ------------------------------------------------------------------ migrate-layout
def migrate_layout(inst: dragon_installation.Installation) -> dict:
    """Move legacy .godot/ records into .engain/dragon/: copy, verify, then rename the legacy file (kept)."""
    project = inst.project_root
    if dragon_paths.layout(project) != "legacy":
        return {"migrated": [], "note": "already in the .engain layout"}
    if _running(project):
        raise DragonMemoryError("Dragon is running in this project; stop it before migrating")
    stamp, moved = _stamp(), []
    target_dir = dragon_paths.engain_dir(project)
    target_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    for kind, (old, new) in dragon_paths.RECORDS.items():
        src = dragon_paths.legacy_dir(project) / old
        if not src.exists():
            continue
        if src.is_symlink() or not src.is_file():
            raise DragonMemoryError(f"{src} is not a regular file")
        dst = target_dir / new
        data = src.read_bytes()
        fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        try:
            os.write(fd, data)
            os.fsync(fd)
        finally:
            os.close(fd)
        if dst.read_bytes() != data:
            raise DragonMemoryError(f"verification failed for {dst}")
        moved.append({"kind": kind, "from": str(src), "to": str(dst), "sha256": hashlib.sha256(data).hexdigest()})
    for m in moved:  # only after every copy verified: retire the legacy files (renamed, never deleted)
        os.rename(m["from"], f"{m['from']}.migrated-{stamp}")
    _append_provenance(project, {"op": "migrate_layout", "at": _now(), "items": moved})
    return {"migrated": moved, "layout": dragon_paths.layout(project)}


# ------------------------------------------------------------------ import
def _session_exists(state_db: Path, session_id: str) -> bool:
    if not state_db.exists():
        return False
    con = sqlite3.connect(f"file:{state_db}?mode=ro", uri=True)
    try:
        return con.execute("select 1 from sessions where id = ?", (session_id,)).fetchone() is not None
    finally:
        con.close()


def plan_import(src: dragon_installation.Installation, dst: dragon_installation.Installation,
                state_db: Path = DEFAULT_HERMES_STATE_DB, replace_existing: bool = False) -> dict:
    identity = dragon_identity.load_dragon_identity()
    if src.legacy or dst.legacy:
        raise DragonMemoryError("both installations need a manifest (the legacy source installation is not importable here)")
    if src.installation_id == dst.installation_id or src.project_root == dst.project_root:
        raise DragonMemoryError("source and destination are the same installation")
    if src.continuity_mode != dst.continuity_mode:
        raise DragonMemoryError(f"continuity modes differ ({src.continuity_mode} -> {dst.continuity_mode}); "
                                "a session association only transfers between installations of the same mode")
    if dragon_paths.layout(dst.project_root) == "legacy":
        raise DragonMemoryError("the destination uses the legacy .godot layout; run migrate-layout on it first")
    for inst, role in ((src, "source"), (dst, "destination")):
        if _running(inst.project_root):
            raise DragonMemoryError(f"Dragon is running in the {role} project; stop it first")
    try:
        binding = dragon_session_binding.load_active_session(identity, src.project_root, require_binding=True)
    except dragon_session_binding.DragonSessionBindingError as exc:
        raise DragonMemoryError(f"the source has no usable session association: {exc}") from exc
    genesis = identity.persisted_session_id
    if dst.continuity_mode == "CLEAN_CONTINUATION" and genesis in (binding.provider_session_id, binding.previous_provider_session_id):
        raise DragonMemoryError("a CLEAN_CONTINUATION destination must not take Dragon's genesis session")
    if not _session_exists(state_db, binding.provider_session_id):
        raise DragonMemoryError(f"the source's Hermes session {binding.provider_session_id} is not in {state_db}")
    src_items = memory_items(src)
    dst_items = memory_items(dst)
    if dst_items and not replace_existing:
        raise DragonMemoryError(
            f"the destination already has Dragon memory ({sorted({i['kind'] for i in dst_items})}); "
            "nothing was changed. Rerun with --replace-existing to archive it and import (no merge)")
    if dst.audit_dir is None:
        raise DragonMemoryError("the destination has no audit_dir for conversation history")
    return {"source": src, "destination": dst, "session_id": binding.provider_session_id,
            "src_items": src_items, "dst_items": dst_items}


def _target(dst: dragon_installation.Installation, item: dict) -> Path:
    if item["kind"] in ("session_binding", "hermes_session"):
        return dragon_paths.engain_dir(dst.project_root) / dragon_paths.RECORDS[item["kind"]][1]
    if item["kind"] in MEMORY_DIRS:
        return dragon_paths.engain_dir(dst.project_root) / item["kind"] / item["rel"]
    return dst.audit_dir / item["rel"]


def run_import(plan: dict) -> dict:
    src, dst = plan["source"], plan["destination"]
    stamp, archived = _stamp(), []
    # 1. archive (move) the destination's existing memory; never delete it
    for item in plan["dst_items"]:
        root = dst.audit_dir if item["kind"] == "conversation_history" else dragon_paths.engain_dir(dst.project_root)
        target = root / "archive" / stamp / (item["kind"] + "__" + item["rel"].replace("/", "__"))
        target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.rename(item["path"], target)
        archived.append({"kind": item["kind"], "from": str(item["path"]), "to": str(target)})
    # 2. copy the source's memory (O_EXCL: never overwrite), verifying every byte
    copied = []
    for item in plan["src_items"]:
        target = _target(dst, item)
        target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        data = item["path"].read_bytes()
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        try:
            os.write(fd, data)
            os.fsync(fd)
        finally:
            os.close(fd)
        if target.read_bytes() != data:
            raise DragonMemoryError(f"verification failed for {target}")
        copied.append({"kind": item["kind"], "from": str(item["path"]), "to": str(target),
                       "sha256": hashlib.sha256(data).hexdigest()})
    # 3. the destination keeps ITS OWN provider/model: the copied session state follows its selection
    inference = dragon_inference.load(dst.project_root)
    state = dragon_inference.sync_session_state(dst.project_root, inference.provider, inference.model) if inference else "no selection yet"
    entry = {"op": "import", "at": _now(), "session_id": plan["session_id"],
             "source": {"installation_id": src.installation_id, "project_id": src.project_id, "project_root": str(src.project_root)},
             "copied": copied, "archived": archived, "session_state_inference": state}
    _append_provenance(dst.project_root, entry)
    return {"copied": len(copied), "archived": len(archived), "session_id": plan["session_id"],
            "session_state_inference": state,
            "note": "the source still names the same Hermes session; retire it or give it a fresh session "
                    "(dragon_session_binding.py fresh) before both run"}


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("status", "migrate-layout"):
        p = sub.add_parser(name)
        p.add_argument("--installation", type=Path, required=True)
    p = sub.add_parser("import")
    p.add_argument("--from", dest="source", type=Path, required=True)
    p.add_argument("--to", dest="destination", type=Path, required=True)
    p.add_argument("--replace-existing", action="store_true", help="archive the destination's memory, then import (no merge)")
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--hermes-state-db", type=Path, default=DEFAULT_HERMES_STATE_DB)
    a = ap.parse_args(argv)
    try:
        if a.cmd == "status":
            print(json.dumps(status(dragon_installation.load(a.installation)), indent=1))
        elif a.cmd == "migrate-layout":
            print(json.dumps(migrate_layout(dragon_installation.load(a.installation)), indent=1))
        else:
            plan = plan_import(dragon_installation.load(a.source), dragon_installation.load(a.destination),
                               a.hermes_state_db, a.replace_existing)
            if a.dry_run:
                print(json.dumps({"would_copy": [str(i["path"]) for i in plan["src_items"]],
                                  "would_archive": [str(i["path"]) for i in plan["dst_items"]],
                                  "session_id": plan["session_id"]}, indent=1))
            else:
                print(json.dumps(run_import(plan), indent=1))
    except (DragonMemoryError, dragon_installation.DragonInstallationError, dragon_paths.DragonLayoutError,
            dragon_inference.DragonInferenceError, dragon_identity.DragonIdentityError, OSError) as exc:
        print(f"MEMORY_REFUSED: {exc}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

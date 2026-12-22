"""Provision one manifest installation of the existing Dragon (the importer).

    python3 dragon_provision.py --installation <project>/dragon.project.json
                                [--provider P --model M [--allow-unlisted-model]]
                                [--hermes-state-db PATH] [--change-capabilities]

Provider and model are asked for on EVERY run (owner decision 2026-12-01), through Hermes: the choices
are Hermes's own authenticated inventory (dragon_inference.py). Without --provider/--model the importer
asks interactively; it never handles credentials (authenticate providers with `hermes model`).

Workflows (reported as `workflow=`):
  fresh    the project has no Dragon records yet: records, selection and session are created.
  restore  the project already has Dragon records (its own continuity): they are validated and kept;
           only the provider/model selection is asked for again (a model change keeps the session).
Importing ANOTHER installation's memory is a separate, optional operation: dragon_memory.py import.

New installations keep their persistent records in <project>/.engain/dragon/ (dragon_paths.py);
installations made before that keep the legacy .godot/ layout until `dragon_memory.py migrate-layout`.

Continuity (dragon_installation.CONTINUITY_MODES):
  CONTINUE_DRAGON (Mode A)     attach to Dragon's existing native Hermes session, the genesis
                               session named in dragon_identity.json. Hermes is not invoked; the
                               genesis row is checked read-only (sqlite `mode=ro`).
  CLEAN_CONTINUATION (Mode B)  open this installation's own native session: exactly one Hermes
                               bootstrap turn without --resume, on Dragon's profile. The new id
                               must differ from genesis; genesis is never resumed or written.
An existing binding is validated and never rotated (`dragon_session_binding.py fresh` rotates).

Capabilities (continuity_mode, permissions, foundry) are written to the installation record
(dragon_installation.RECORD_SCHEMA), which every launch checks. Provisioning refuses when the
manifest's capabilities differ from the recorded ones (an installation provisioned before records
existed counts as VERIFY_ONLY CONTINUE_DRAGON) unless --change-capabilities is given; the
continuity mode never changes (that is a new installation). PROPOSE_EDITS also requires the
manifest's proposer config to load and to name this installation, before any Hermes call.

Writes, all inside the installation:
  <project>/.godot/dragon_session_binding.json    create-only (Mode A -> genesis, Mode B -> new id)
  <project>/.godot/dragon_installation_record.json the recorded capabilities
  <project>/.godot/engain_hermes_session.json     via the adapter's initialize_session_state()
  <mailbox_root>/<caller_id>/, <audit_dir>/       this installation's mailbox and audit log
Nothing in the source installation, its mailbox or audit directory is touched.
"""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
import time
from pathlib import Path
from typing import Callable

import dragon_edit_acceptance
import dragon_identity
import dragon_inference
import dragon_installation
import dragon_paths
import dragon_session_binding

DEFAULT_HERMES_STATE_DB = Path.home() / ".hermes" / "state.db"  # the `default` profile's HERMES_HOME
# What a record-less installation (provisioned before records existed) is allowed to be.
IMPLICIT_CAPABILITIES = {"continuity_mode": "CONTINUE_DRAGON", "permissions": ["VERIFY_ONLY"], "foundry": {"enabled": False}}
INSTALLATION_BOOTSTRAP_MESSAGE = (
    "Session bootstrap for the EngAIn 3D Dragon in a new project installation. This native session "
    "belongs to that installation alone. Nothing has happened in the world. Respond per your contract "
    "with an observation whose narrative_response is: Fresh session ready."
)


class ProvisionError(RuntimeError):
    pass


def genesis_exists(state_db: Path, session_id: str) -> bool:
    """Read-only lookup of the native session row; never opens Hermes's database for writing."""
    connection = sqlite3.connect(f"file:{state_db}?mode=ro", uri=True)
    try:
        return connection.execute("select 1 from sessions where id = ?", (session_id,)).fetchone() is not None
    finally:
        connection.close()


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _write_record(installation: dragon_installation.Installation) -> None:
    path = dragon_installation.record_path(installation.project_root)
    path.parent.mkdir(parents=True, exist_ok=True)
    staging = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(staging, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, (json.dumps({"schema": dragon_installation.RECORD_SCHEMA,
                                  "installation_id": installation.installation_id,
                                  "project_id": installation.project_id,
                                  "capabilities": installation.capabilities(), "recorded_at": _now()},
                                 indent=2, sort_keys=True) + "\n").encode("utf-8"))
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(staging, path)


def _bind_session(identity, installation, state_db: Path, create_session: Callable[[], str]) -> str:
    project, genesis = installation.project_root, identity.persisted_session_id
    try:
        existing = dragon_session_binding.load_active_session(identity, project, require_binding=True)
    except dragon_session_binding.DragonSessionBindingError:
        if dragon_session_binding.binding_path(project).exists():
            raise  # unreadable or foreign binding: never overwrite it
        existing = None
    if installation.continuity_mode == "CONTINUE_DRAGON":
        if not state_db.exists() or not genesis_exists(state_db, genesis):
            raise ProvisionError(f"Dragon's native session {genesis} was not found in {state_db}; nothing was written")
        if existing is None:
            dragon_session_binding.write_binding(identity, project, genesis, None, _now())
            return "created"
        if existing.provider_session_id != genesis:
            raise ProvisionError(
                f"existing binding names {existing.provider_session_id}, not Dragon's native session; refusing to change it")
        return "already bound to genesis"
    if existing is not None:
        if genesis in (existing.provider_session_id, existing.previous_provider_session_id):
            raise ProvisionError("a CLEAN_CONTINUATION binding must not name Dragon's genesis session; refusing to use it")
        return f"already bound to {existing.provider_session_id}"
    session = create_session()
    if session == genesis:
        raise ProvisionError("Hermes returned Dragon's genesis session instead of a new one; nothing was written")
    dragon_session_binding.write_binding(identity, project, session, None, _now())
    return f"created {session}"


def provision(manifest: Path, state_db: Path = DEFAULT_HERMES_STATE_DB, *, change_capabilities: bool = False,
              create_session: Callable[[], str] | None = None,
              choose_inference: Callable[[str], dragon_inference.Inference] | None = None) -> dict:
    """choose_inference(profile) returns the selection; the CLI passes Hermes's inventory + prompt or flags."""
    installation = dragon_installation.load(manifest)
    identity = dragon_identity.load_dragon_identity()
    if identity.hermes_profile != "default":
        raise ProvisionError("Dragon's identity is expected on Hermes's default profile")
    project = installation.project_root
    layout = dragon_paths.layout(project)          # refuses a project with records in both layouts
    workflow = "restore" if any(dragon_paths.record_path(project, k).exists()
                                for k in ("session_binding", "installation_record", "hermes_session")) else "fresh"
    if choose_inference is None:
        raise ProvisionError("no provider/model selection was supplied")

    record = dragon_installation.read_record(installation)
    bound = dragon_session_binding.binding_path(project).exists()
    current = record["capabilities"] if record is not None else (IMPLICIT_CAPABILITIES if bound else None)
    wanted = installation.capabilities()
    if current is not None and current != wanted:
        if not change_capabilities:
            raise ProvisionError(f"the manifest's capabilities {wanted} differ from the recorded {current}; "
                                 "rerun with --change-capabilities to change them")
        if current["continuity_mode"] != installation.continuity_mode:
            raise ProvisionError("continuity_mode cannot change; that is a new installation")
    if installation.propose_edits:
        config_path = str(installation.foundry["proposer_config"])
        try:
            approval = dragon_edit_acceptance.load_config({dragon_edit_acceptance.CONFIG_ENV: config_path})
        except (OSError, ValueError) as exc:
            raise ProvisionError(f"PROPOSE_EDITS: proposer config {config_path} is unusable: {exc}") from exc
        if (approval.installation_id, approval.project_id) != (installation.installation_id, installation.project_id):
            raise ProvisionError("PROPOSE_EDITS: the proposer config names another installation")

    # Asked before anything is written, so a declined or failed selection leaves the project untouched.
    selection = choose_inference(identity.hermes_profile)
    report = {"installation_id": installation.installation_id, "project_id": installation.project_id,
              "workflow": workflow, "layout": layout,
              "continuity_mode": installation.continuity_mode, "permissions": ",".join(installation.permissions),
              "inference": "", "binding": "", "session_state": "", "capabilities": "", "mailbox": "", "audit_dir": ""}
    # Recorded before the session is bound, so a failure in between is resumed by rerunning, never stuck.
    if record is None or current != wanted:
        _write_record(installation)
    report["capabilities"] = ("unchanged" if record is not None and current == wanted else "recorded"
                              if current in (None, wanted) else f"changed from {json.dumps(current, sort_keys=True)}")
    change = dragon_inference.save(project, selection)
    report["inference"] = f"{selection.provider}/{selection.model} ({change})"

    import hermes_session_adapter  # imported after the manifest validated; binds module constants below
    # Binds the installation and its selected provider/model BEFORE any Hermes call, so a fresh
    # installation's bootstrap turn already runs on the selected model.
    hermes_session_adapter.apply_installation(installation)
    report["binding"] = _bind_session(identity, installation, state_db, create_session or (
        lambda: dragon_session_binding.create_hermes_session(identity, project, INSTALLATION_BOOTSTRAP_MESSAGE)))
    report["session_id"] = dragon_session_binding.load_active_session(identity, project, require_binding=True).provider_session_id
    # restore with another model: the session state's provider/model echo follows the selection;
    # the session itself and every processed request are kept.
    report["session_state_inference"] = dragon_inference.sync_session_state(project, selection.provider, selection.model)
    created = hermes_session_adapter.initialize_session_state()
    report["session_state"] = "created" if created else "already valid"

    mailbox = installation.mailbox_root / installation.caller_id
    mailbox.mkdir(mode=0o700, parents=True, exist_ok=True)
    report["mailbox"] = str(mailbox)
    installation.audit_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    report["audit_dir"] = str(installation.audit_dir)
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--installation", type=Path, required=True)
    parser.add_argument("--hermes-state-db", type=Path, default=DEFAULT_HERMES_STATE_DB)
    parser.add_argument("--change-capabilities", action="store_true",
                        help="the operator's explicit step to record capabilities that differ from the recorded ones")
    parser.add_argument("--provider", help="Hermes provider slug (with --model; otherwise asked interactively)")
    parser.add_argument("--model", help="model id offered by Hermes for --provider")
    parser.add_argument("--allow-unlisted-model", action="store_true",
                        help="accept a model a user-defined endpoint (e.g. local Ollama) serves but Hermes does not list")
    parser.add_argument("--inventory-from", type=Path,
                        help="use a Hermes inventory saved earlier with `python3 dragon_inference.py <profile> > FILE` "
                             "instead of asking Hermes now (offline use)")
    args = parser.parse_args(argv)

    def choose(profile: str) -> dragon_inference.Inference:
        inventory = (dragon_inference.inventory_from_file(args.inventory_from) if args.inventory_from
                     else dragon_inference.hermes_inventory(profile))
        if not (args.provider and args.model) and not sys.stdin.isatty():
            raise ProvisionError("no terminal to ask for the provider/model: pass --provider and --model")
        return dragon_inference.select(inventory, profile=profile, provider=args.provider, model=args.model,
                                       allow_unlisted=args.allow_unlisted_model)
    try:
        report = provision(args.installation, args.hermes_state_db, change_capabilities=args.change_capabilities,
                           choose_inference=choose)
    except (ProvisionError, dragon_installation.DragonInstallationError, dragon_inference.DragonInferenceError,
            dragon_paths.DragonLayoutError,
            dragon_session_binding.DragonSessionBindingError, dragon_identity.DragonIdentityError, OSError,
            RuntimeError) as exc:  # RuntimeError: the adapter's HermesAdapterError (apply_installation, a failed bootstrap)
        print(f"PROVISION_REFUSED: {exc}", file=sys.stderr, flush=True)
        return 1
    for key, value in report.items():
        print(f"{key}={value}", flush=True)
    print("ENGAIN_DRAGON_PROVISIONED=1", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

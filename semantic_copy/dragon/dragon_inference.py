"""dragon_inference.py - which provider and model an installation's Dragon uses (engain.dragon_inference.v1).

Owner decisions (2026-12-01):
  * Provider and model are NOT part of Dragon's identity. Each installation selects them, and the
    importer asks every time it installs (or restores) an installation.
  * Selection goes THROUGH Hermes. The choices offered are Hermes's own picker inventory
    (hermes_cli.inventory.build_models_payload, run by Hermes's own interpreter), i.e. only providers
    Hermes is already authenticated for, plus user-defined endpoints such as local Ollama. This module
    never reads, stores or asks for credentials; authenticating a provider is done with Hermes itself
    (`hermes model`, `hermes auth add <provider>`).
  * A model change is like changing a tool: the session binding, conversation history and project memory
    are untouched. Only inference.json (and the provider/model echo inside the Hermes session state, which
    the adapter checks on every load) change, and every change is appended to inference_history.jsonl.

Stored in <project>/.engain/dragon/inference.json (see dragon_paths.py).
Resolution for the adapter (resolve()):
  inference.json present                        -> it (source "installation")
  legacy installation or legacy .godot layout   -> dragon_identity.json's provider/model (source "identity_legacy")
  otherwise                                     -> refused: run the importer to select a provider and model
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

import dragon_paths

SCHEMA = "engain.dragon_inference.v1"
_KEYS = frozenset({"schema", "seat", "provider", "model", "hermes_profile", "selected_at", "selected_via", "hermes_version"})
SELECTED_VIA = ("hermes_inventory_interactive", "hermes_inventory_flags")
_TOKEN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:/@+-]{0,127}$")
HERMES_AGENT_DIR = Path(os.environ.get("ENGAIN_HERMES_AGENT_DIR", str(Path.home() / ".hermes" / "hermes-agent")))
INVENTORY_TIMEOUT_SECONDS = 180
# Runs inside Hermes's own interpreter. Prints one JSON document; credentials never leave Hermes.
_INVENTORY_SNIPPET = r"""
import json, sys
sys.dont_write_bytecode = True
from hermes_cli.inventory import build_models_payload, load_picker_context
payload = build_models_payload(load_picker_context(), for_picker=True)
rows = []
for r in payload.get("providers", []):
    rows.append({"slug": r.get("slug"), "name": r.get("name"), "authenticated": bool(r.get("authenticated", True)),
                 "is_user_defined": bool(r.get("is_user_defined")), "is_current": bool(r.get("is_current")),
                 "models": [m for m in (r.get("models") or []) if isinstance(m, str)]})
try:
    from importlib.metadata import version
    hv = version("hermes-agent")
except Exception:
    hv = "unknown"
print(json.dumps({"hermes_version": hv, "current": {"provider": payload.get("provider"), "model": payload.get("model")},
                  "providers": rows}))
"""


class DragonInferenceError(RuntimeError):
    pass


@dataclass(frozen=True)
class Inference:
    provider: str
    model: str
    hermes_profile: str
    selected_at: str
    selected_via: str
    hermes_version: str
    seat: str = "dragon"

    def as_json(self) -> dict:
        return {"schema": SCHEMA, "seat": self.seat, "provider": self.provider, "model": self.model,
                "hermes_profile": self.hermes_profile, "selected_at": self.selected_at,
                "selected_via": self.selected_via, "hermes_version": self.hermes_version}


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


# ---------------------------------------------------------------- Hermes inventory (read-only)
def hermes_home_for(profile: str) -> Path:
    base = Path.home() / ".hermes"
    return base if profile == "default" else base / "profiles" / profile


def hermes_inventory(profile: str, runner: Callable[[list[str], dict, str], str] | None = None) -> dict:
    """Hermes's own picker inventory for `profile`: authenticated providers and their callable models."""
    python = HERMES_AGENT_DIR / "venv" / "bin" / "python"
    if runner is None and not python.is_file():
        raise DragonInferenceError(f"Hermes's interpreter was not found at {python}")
    env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "PYTHONHOME")}
    env["HERMES_HOME"] = str(hermes_home_for(profile))

    def default_runner(argv: list[str], env: dict, cwd: str) -> str:
        done = subprocess.run(argv, env=env, cwd=cwd, capture_output=True, text=True, timeout=INVENTORY_TIMEOUT_SECONDS)
        if done.returncode != 0:
            raise DragonInferenceError(f"Hermes inventory failed: {done.stderr.strip()[-400:]}")
        return done.stdout

    out = (runner or default_runner)([str(python), "-c", _INVENTORY_SNIPPET], env, str(HERMES_AGENT_DIR))
    try:
        data = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError) as exc:
        raise DragonInferenceError(f"Hermes inventory output was not JSON: {out[-300:]!r}") from exc
    providers = [p for p in data.get("providers", []) if isinstance(p, dict) and p.get("slug") and p.get("authenticated")]
    if not providers:
        raise DragonInferenceError("Hermes reports no authenticated provider; authenticate one with `hermes model` first")
    data["providers"] = providers
    return data


def inventory_from_file(path: Path) -> dict:
    """A Hermes inventory saved earlier (`python3 dragon_inference.py <profile> > FILE`), for offline use."""
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise DragonInferenceError(f"saved Hermes inventory {path} is unreadable: {exc}") from exc
    providers = [p for p in data.get("providers", []) if isinstance(p, dict) and p.get("slug") and p.get("authenticated")]
    if not providers:
        raise DragonInferenceError(f"saved Hermes inventory {path} lists no authenticated provider")
    data["providers"] = providers
    return data


# ---------------------------------------------------------------- selection
def _validate_choice(inventory: dict, provider: str, model: str, allow_unlisted: bool) -> None:
    row = next((p for p in inventory["providers"] if p["slug"] == provider), None)
    if row is None:
        raise DragonInferenceError(
            f"provider {provider!r} is not authenticated in Hermes (available: {[p['slug'] for p in inventory['providers']]}); "
            "authenticate it with Hermes (`hermes model` or `hermes auth add <provider>`), then rerun")
    if not _TOKEN.fullmatch(model):
        raise DragonInferenceError(f"model {model!r} is not a safe identifier")
    if model not in row["models"] and not (allow_unlisted and row.get("is_user_defined")):
        raise DragonInferenceError(
            f"model {model!r} is not offered by Hermes for {provider} ({row['models'][:12]}); "
            + ("pass --allow-unlisted-model for a user-defined endpoint" if row.get("is_user_defined") else ""))


def select(inventory: dict, *, profile: str, provider: str | None = None, model: str | None = None,
           allow_unlisted: bool = False, ask: Callable[[str], str] = input, say: Callable[[str], None] = print) -> Inference:
    """Flags when both are given; otherwise ask, offering only what Hermes reports as usable."""
    if provider and model:
        _validate_choice(inventory, provider, model, allow_unlisted)
        return Inference(provider, model, profile, _now(), "hermes_inventory_flags", str(inventory.get("hermes_version")))
    if provider or model:
        raise DragonInferenceError("give both --provider and --model, or neither (to choose interactively)")
    rows = inventory["providers"]
    cur = inventory.get("current") or {}
    say(f"Select the provider and model for Dragon (Hermes {inventory.get('hermes_version')}, profile {profile}).")
    say("Only providers Hermes is authenticated for are listed; add others with `hermes model`.")
    for i, r in enumerate(rows, 1):
        tag = " (local/user-defined)" if r.get("is_user_defined") else ""
        say(f"  {i}. {r['slug']}{tag} - {len(r['models'])} model(s){'  [Hermes default]' if r['slug'] == cur.get('provider') else ''}")
    row = rows[_pick(ask, "Provider number: ", len(rows)) - 1]
    for i, m in enumerate(row["models"], 1):
        say(f"  {i}. {m}{'  [Hermes default]' if m == cur.get('model') and row['slug'] == cur.get('provider') else ''}")
    if row.get("is_user_defined"):
        say("  (or type a model name served by this endpoint)")
    answer = ask("Model number" + (" or name" if row.get("is_user_defined") else "") + ": ").strip()
    if answer.isdigit() and 1 <= int(answer) <= len(row["models"]):
        model = row["models"][int(answer) - 1]
    elif row.get("is_user_defined") and answer:
        model = answer
    else:
        raise DragonInferenceError(f"no such model choice: {answer!r}")
    _validate_choice(inventory, row["slug"], model, allow_unlisted=bool(row.get("is_user_defined")))
    if ask(f"Use {row['slug']} / {model} for this installation? [y/N]: ").strip().lower() not in ("y", "yes"):
        raise DragonInferenceError("selection not confirmed; nothing was written")
    return Inference(row["slug"], model, profile, _now(), "hermes_inventory_interactive", str(inventory.get("hermes_version")))


def _pick(ask: Callable[[str], str], prompt: str, n: int) -> int:
    answer = ask(prompt).strip()
    if not answer.isdigit() or not 1 <= int(answer) <= n:
        raise DragonInferenceError(f"no such choice: {answer!r}")
    return int(answer)


# ---------------------------------------------------------------- storage
def _atomic_write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    staging = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(staging, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(staging, path)
    dfd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def load(project: Path) -> Inference | None:
    path = dragon_paths.record_path(project, "inference")
    if not path.exists() and not path.is_symlink():
        return None
    if path.is_symlink() or not path.is_file():
        raise DragonInferenceError(f"{path} is not a regular file")
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise DragonInferenceError(f"{path} is unreadable: {exc}") from exc
    if not isinstance(raw, dict) or set(raw) != _KEYS or raw["schema"] != SCHEMA or raw["seat"] != "dragon":
        raise DragonInferenceError(f"{path} is malformed (expected keys {sorted(_KEYS)})")
    for key in ("provider", "model", "hermes_profile"):
        if not isinstance(raw[key], str) or not _TOKEN.fullmatch(raw[key]):
            raise DragonInferenceError(f"{path}: {key} is not a safe identifier")
    if raw["selected_via"] not in SELECTED_VIA:
        raise DragonInferenceError(f"{path}: selected_via must be one of {SELECTED_VIA}")
    return Inference(raw["provider"], raw["model"], raw["hermes_profile"], raw["selected_at"], raw["selected_via"],
                     raw["hermes_version"], raw["seat"])


def save(project: Path, inference: Inference) -> str:
    """Write inference.json and append the change to inference_history.jsonl. Returns what changed."""
    previous = load(project)
    _atomic_write(dragon_paths.record_path(project, "inference"),
                  (json.dumps(inference.as_json(), indent=2, sort_keys=True) + "\n").encode("utf-8"))
    history = dragon_paths.engain_dir(project) / "inference_history.jsonl"
    entry = {"at": inference.selected_at, "provider": inference.provider, "model": inference.model,
             "previous": None if previous is None else {"provider": previous.provider, "model": previous.model},
             "selected_via": inference.selected_via}
    fd = os.open(history, os.O_WRONLY | os.O_APPEND | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, (json.dumps(entry, sort_keys=True) + "\n").encode("utf-8"))
        os.fsync(fd)
    finally:
        os.close(fd)
    if previous is None:
        return "selected"
    return "unchanged" if (previous.provider, previous.model) == (inference.provider, inference.model) \
        else f"changed from {previous.provider}/{previous.model}"


def resolve(project: Path, identity, legacy_installation: bool) -> tuple[str, str, str]:
    """(provider, model, source) for the adapter. See the module doc."""
    found = load(project)
    if found is not None:
        if found.hermes_profile != identity.hermes_profile:
            raise DragonInferenceError("inference.json names another Hermes profile than Dragon's identity")
        return found.provider, found.model, "installation"
    if legacy_installation or dragon_paths.layout(project) == "legacy":
        return identity.provider, identity.model, "identity_legacy"
    raise DragonInferenceError(
        f"this installation was not provisioned: no provider/model selected for {project}; "
        "run dragon_provision.py (the importer asks for one)")


def sync_session_state(project: Path, provider: str, model: str) -> str:
    """Keep the provider/model echo in the Hermes session state equal to the selection.
    Every other field (session_id, processed_request_ids, ...) is preserved byte-for-byte in meaning."""
    path = dragon_paths.record_path(project, "hermes_session")
    if not path.exists():
        return "absent"
    if path.is_symlink() or not path.is_file():
        raise DragonInferenceError(f"{path} is not a regular file")
    state = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(state, dict) or "provider" not in state or "model" not in state:
        raise DragonInferenceError(f"{path} is not a Hermes session state")
    if (state["provider"], state["model"]) == (provider, model):
        return "unchanged"
    state["provider"], state["model"] = provider, model
    _atomic_write(path, (json.dumps(state, indent=2, ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8"))
    return "updated"


if __name__ == "__main__":  # diagnostic: print Hermes's usable inventory for a profile
    print(json.dumps(hermes_inventory(sys.argv[1] if len(sys.argv) > 1 else "default"), indent=1))

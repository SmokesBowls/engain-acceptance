"""dragon_paths.py - where an installation's persistent Dragon records live (engain.dragon_paths.v1).

Owner decision (2026-12-01): the project owns its memory. Persistent records live in the project's
own `.engain/dragon/` directory, not in `.godot/` (Godot's cache, safe to delete and regenerate).

Persistent records (moved):
    session binding     .godot/dragon_session_binding.json     -> .engain/dragon/session_binding.json
    installation record .godot/dragon_installation_record.json -> .engain/dragon/installation_record.json
    Hermes session state .godot/engain_hermes_session.json      -> .engain/dragon/hermes_session.json
New, .engain only:
    inference selection .engain/dragon/inference.json           (dragon_inference.py)
    memory provenance   .engain/dragon/memory_provenance.jsonl  (dragon_memory.py)
Runtime-only files (pid, listener lease, replay cache) stay in .godot/: they are not memory.

Layout rule (the GDScript reader in scripts/DragonInstallation.gd applies the same rule):
    no dragon.project.json in the project                -> "legacy" (the original source installation,
                                                            dragon_installation.LEGACY_SOURCE, stays frozen)
    legacy records present and .engain records present -> refused (run `dragon_memory.py migrate-layout`)
    only legacy records present                          -> "legacy" (installations made before this change)
    otherwise                                            -> "engain" (every new manifest installation)
There is no silent fallback between layouts: one layout is in force, and which one is reported.
"""
from __future__ import annotations

from pathlib import Path

ENGAIN_DIR = (".engain", "dragon")
LEGACY_DIR = (".godot",)
# record kind -> (legacy file name in .godot, file name in .engain/dragon)
RECORDS = {
    "session_binding": ("dragon_session_binding.json", "session_binding.json"),
    "installation_record": ("dragon_installation_record.json", "installation_record.json"),
    "hermes_session": ("engain_hermes_session.json", "hermes_session.json"),
}
ENGAIN_ONLY = {"inference": "inference.json", "memory_provenance": "memory_provenance.jsonl"}


class DragonLayoutError(RuntimeError):
    pass


def engain_dir(project: Path) -> Path:
    return Path(project).joinpath(*ENGAIN_DIR)


def legacy_dir(project: Path) -> Path:
    return Path(project).joinpath(*LEGACY_DIR)


def _present(path: Path) -> bool:
    return path.exists() or path.is_symlink()


MANIFEST_FILENAME = "dragon.project.json"   # == dragon_installation.MANIFEST_FILENAME


def layout(project: Path) -> str:
    project = Path(project)
    if not (project / MANIFEST_FILENAME).exists():
        return "legacy"
    legacy = [n for n, (old, _) in RECORDS.items() if _present(legacy_dir(project) / old)]
    new = [n for n, (_, cur) in RECORDS.items() if _present(engain_dir(project) / cur)]
    if legacy and new:
        raise DragonLayoutError(
            f"{project} has Dragon records in both .godot/ ({legacy}) and .engain/dragon/ ({new}); "
            "run dragon_memory.py migrate-layout to settle one layout")
    return "legacy" if legacy else "engain"


def record_path(project: Path, kind: str) -> Path:
    """Path of a persistent record under the layout in force."""
    if kind in ENGAIN_ONLY:
        return engain_dir(project) / ENGAIN_ONLY[kind]
    old, cur = RECORDS[kind]
    return legacy_dir(project) / old if layout(project) == "legacy" else engain_dir(project) / cur


def record_dir_relative(project: Path) -> str:
    """The record directory relative to the project (for descriptor-relative opens)."""
    return "/".join(LEGACY_DIR if layout(project) == "legacy" else ENGAIN_DIR)

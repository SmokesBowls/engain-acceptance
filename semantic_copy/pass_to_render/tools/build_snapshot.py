#!/usr/bin/env python3
"""
build_snapshot.py — pass_to_render thin pipeline

Contract:
    scene.min.json + world_rules.min.json → snapshot.json

Rules:
    - Only declared scene entities become bridge_entities
    - entity.id must exist in world_rules.entities to pass spawn
    - No prose-token inference
    - No segment scanning
    - No display name as id
    - Missing position gets deterministic grid assignment
    - Empty entities → empty bridge_entities (never None)

Usage:
    python3 build_snapshot.py <scene.min.json> <world_rules.min.json> [--out <snapshot.json>]

    If --out is omitted, writes to snapshots/<scene_id>.snapshot.json
    relative to the scene file's parent directory.
"""

import json
import sys
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# I/O helpers (only I/O allowed is at main() boundary)
# ---------------------------------------------------------------------------

def load_json(path: Path) -> dict[str, Any]:
    """Load and parse JSON. Raises on missing file or bad JSON."""
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def write_json(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)


# ---------------------------------------------------------------------------
# Pure functions — no I/O, no mutations
# ---------------------------------------------------------------------------

def canonical_scene_id(raw: str) -> str:
    """Normalise scene_id: strip, lowercase, ensure 'scene.' prefix."""
    s = raw.strip().lower()
    if not s.startswith("scene."):
        s = "scene." + s
    return s


def load_world_rules(rules: dict[str, Any]) -> dict[str, Any]:
    """Return the entities sub-dict from world_rules (may be empty)."""
    entities = rules.get("entities", {})
    if not isinstance(entities, dict):
        return {}
    return entities


def entity_is_spawnable(entity_id: str, rules_entities: dict[str, Any]) -> bool:
    """Return True iff entity_id (case-insensitive) has an entry in world_rules.entities."""
    return entity_id.strip().lower() in {k.lower() for k in rules_entities}


def normalize_position(value: Any, grid_index: int) -> list[float]:
    """
    Coerce position to [x, y, z] floats.
    If value is missing or invalid, assign deterministic grid slot.
    Grid layout: row of 5, 3-unit spacing, y=0.
    """
    if isinstance(value, (list, tuple)) and len(value) >= 2:
        try:
            coords = [float(v) for v in value]
            while len(coords) < 3:
                coords.append(0.0)
            return coords[:3]
        except (TypeError, ValueError):
            pass

    col = grid_index % 5
    row = grid_index // 5
    return [float(col * 3 - 6), 0.0, float(row * 3)]


def build_bridge_entity(
    entity: dict[str, Any],
    grid_index: int,
    rules_entities: dict[str, Any],
) -> dict[str, Any] | None:
    """
    Build one bridge entity from a declared scene entity.

    Returns None if:
    - entity has no id
    - entity id is not in world_rules

    Never reads from segments or prose.
    """
    raw_id = (
        entity.get("id")
        or entity.get("entity_id")
        or entity.get("@id")
    )

    if not raw_id or not isinstance(raw_id, str):
        return None

    entity_id = raw_id.strip().lower()

    if not entity_is_spawnable(entity_id, rules_entities):
        return None

    rule = rules_entities[entity_id]
    position = normalize_position(entity.get("position"), grid_index)

    return {
        "id": entity_id,
        "entity_id": entity_id,
        "name": entity_id,
        "type": entity.get("type") or rule.get("type", "character"),
        "render_mode": rule.get("render_mode", "capsule"),
        "color": rule.get("color", "#aaaaaa"),
        "position": position,
    }


def build_snapshot(
    scene: dict[str, Any],
    rules: dict[str, Any],
) -> tuple[dict[str, Any], list[str], list[str]]:
    """
    Pure functional scene → snapshot.

    Returns:
        (snapshot, accepted_ids, dropped_ids)

    snapshot shape matches what Godot/Main expects from /snapshot endpoint:
        payload.scene_id
        payload.bridge_entities
        payload.bridge_entities_scene_id
        payload.world
        payload.events
    """
    # Validate required fields
    raw_scene_id = scene.get("scene_id")
    if not raw_scene_id or not isinstance(raw_scene_id, str):
        raise ValueError("scene.scene_id is required and must be a non-empty string")

    scene_id = canonical_scene_id(raw_scene_id)
    rules_entities = load_world_rules(rules)

    # Collect declared entities only
    declared: list[dict[str, Any]] = []
    for key in ("entities", "@entities"):
        raw = scene.get(key, [])
        if isinstance(raw, list):
            declared.extend(raw)
            break  # prefer "entities"; only use "@entities" if "entities" absent

    # Build bridge entities with allowlist filter
    bridge_entities: list[dict[str, Any]] = []
    accepted_ids: list[str] = []
    dropped_ids: list[str] = []

    grid_index = 0
    for entity in declared:
        if not isinstance(entity, dict):
            continue

        result = build_bridge_entity(entity, grid_index, rules_entities)

        raw_id = (
            entity.get("id")
            or entity.get("entity_id")
            or entity.get("@id")
            or "<no_id>"
        )

        if result is None:
            dropped_ids.append(str(raw_id))
        else:
            bridge_entities.append(result)
            accepted_ids.append(result["entity_id"])
            grid_index += 1

    # World / terrain metadata
    terrain_meta = scene.get("terrain_metadata", {})
    environment = scene.get("environment", "unknown")

    world = {
        "environment": environment,
        "terrain_family": terrain_meta.get("terrain_family", environment),
    }

    snapshot = {
        "payload": {
            "scene_id": scene_id,
            "bridge_entities_scene_id": scene_id,
            "bridge_entities": bridge_entities,
            "world": world,
            "events": [],
            "_meta": {
                "declared_count": len(declared),
                "accepted_count": len(accepted_ids),
                "dropped_count": len(dropped_ids),
                "dropped_ids": dropped_ids,
            },
        }
    }

    return snapshot, accepted_ids, dropped_ids


# ---------------------------------------------------------------------------
# CLI entry point — all I/O lives here
# ---------------------------------------------------------------------------

def main() -> int:
    args = sys.argv[1:]

    if len(args) < 2:
        print(
            "Usage: build_snapshot.py <scene.min.json> <world_rules.min.json> [--out <snapshot.json>]",
            file=sys.stderr,
        )
        return 1

    scene_path = Path(args[0])
    rules_path = Path(args[1])

    out_path: Path | None = None
    if "--out" in args:
        idx = args.index("--out")
        if idx + 1 < len(args):
            out_path = Path(args[idx + 1])

    # Load
    try:
        scene = load_json(scene_path)
    except (FileNotFoundError, json.JSONDecodeError) as e:
        print(f"[ERROR] Cannot load scene: {e}", file=sys.stderr)
        return 1

    try:
        rules = load_json(rules_path)
    except (FileNotFoundError, json.JSONDecodeError) as e:
        print(f"[ERROR] Cannot load world_rules: {e}", file=sys.stderr)
        return 1

    # Build
    try:
        snapshot, accepted, dropped = build_snapshot(scene, rules)
    except ValueError as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1

    scene_id = snapshot["payload"]["scene_id"]

    # Determine output path
    if out_path is None:
        out_path = scene_path.parent.parent / "snapshots" / f"{scene_id}.snapshot.json"

    write_json(out_path, snapshot)

    # Report
    print(f"[BUILD_SNAPSHOT] scene_id       = {scene_id}")
    print(f"[BUILD_SNAPSHOT] declared        = {len(accepted) + len(dropped)}")
    print(f"[BUILD_SNAPSHOT] accepted        = {len(accepted)}  → {accepted}")
    print(f"[BUILD_SNAPSHOT] dropped         = {len(dropped)}  → {dropped}")
    print(f"[BUILD_SNAPSHOT] output          = {out_path}")

    if dropped:
        print(f"[BUILD_SNAPSHOT] WARN: {len(dropped)} entities dropped — not in world_rules: {dropped}")

    return 0


# ---------------------------------------------------------------------------
# Self-test (run directly with no args)
# ---------------------------------------------------------------------------

if __name__ == "__main__" and len(sys.argv) == 1:
    print("=== build_snapshot.py self-test ===")

    # --- Pure function tests (no I/O) ---

    # canonical_scene_id
    assert canonical_scene_id("030_ummade_army") == "scene.030_ummade_army"
    assert canonical_scene_id("scene.030_ummade_army") == "scene.030_ummade_army"
    assert canonical_scene_id("  SCENE.001  ") == "scene.001"
    print("✅ canonical_scene_id")

    # normalize_position
    assert normalize_position([1, 2, 3], 0) == [1.0, 2.0, 3.0]
    assert normalize_position([1, 2], 0) == [1.0, 2.0, 0.0]
    assert normalize_position(None, 0) == [-6.0, 0.0, 0.0]
    assert normalize_position(None, 5) == [-6.0, 0.0, 3.0]
    assert normalize_position("bad", 2) == [0.0, 0.0, 0.0]
    print("✅ normalize_position")

    # entity_is_spawnable
    test_rules = {"geralt": {"type": "character"}, "mika": {"type": "character"}}
    assert entity_is_spawnable("geralt", test_rules) is True
    assert entity_is_spawnable("GERALT", test_rules) is True   # case-insensitive match
    assert entity_is_spawnable("prose_token", test_rules) is False
    assert entity_is_spawnable("", test_rules) is False
    print("✅ entity_is_spawnable")

    # build_bridge_entity
    e1 = build_bridge_entity({"id": "geralt", "position": [0, 0, 0]}, 0, test_rules)
    assert e1 is not None
    assert e1["entity_id"] == "geralt"
    assert e1["position"] == [0.0, 0.0, 0.0]

    e_no_id = build_bridge_entity({"position": [0, 0, 0]}, 0, test_rules)
    assert e_no_id is None

    e_unknown = build_bridge_entity({"id": "prose_token"}, 0, test_rules)
    assert e_unknown is None
    print("✅ build_bridge_entity")

    # build_snapshot — minimal scene
    test_scene = {
        "scene_id": "scene.030_ummade_army",
        "environment": "cosmic",
        "entities": [
            {"id": "geralt", "position": [0, 0, 0]},
            {"id": "mika", "position": [3, 0, 0]},
            {"id": "prose_token"},         # should be dropped — not in rules
            {"id": "you"},                 # should be dropped
        ],
    }
    test_rules_full = {
        "entities": {
            "geralt": {"type": "character", "render_mode": "capsule"},
            "mika":   {"type": "character", "render_mode": "capsule"},
        }
    }
    snap, accepted, dropped = build_snapshot(test_scene, test_rules_full)
    assert snap["payload"]["scene_id"] == "scene.030_ummade_army"
    assert len(snap["payload"]["bridge_entities"]) == 2
    assert accepted == ["geralt", "mika"]
    assert set(dropped) == {"prose_token", "you"}
    print("✅ build_snapshot — filter correct")

    # build_snapshot — no entities
    test_scene_empty = {"scene_id": "scene.empty", "entities": []}
    snap2, accepted2, dropped2 = build_snapshot(test_scene_empty, test_rules_full)
    assert snap2["payload"]["bridge_entities"] == []
    assert accepted2 == []
    print("✅ build_snapshot — empty entities")

    # build_snapshot — missing scene_id
    try:
        build_snapshot({"entities": []}, test_rules_full)
        assert False, "Should have raised"
    except ValueError:
        pass
    print("✅ build_snapshot — missing scene_id raises")

    print()
    print("All self-tests passed.")
    print("Run with args to build a real snapshot:")
    print("  python3 build_snapshot.py scenes/scene.030_ummade_army.min.json rules/world_rules.min.json")

else:
    sys.exit(main())

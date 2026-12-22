"""In-process: 8785 packet -> scene/load's own normalization -> SceneManager -> snapshot (no governance call)."""
import json, sys, urllib.request
from tier2.godotsim.runtime_core import EngAInRuntime
from tier2.godotsim.vault_manager import normalize_scene_doc
from tier2.godotsim.scene_manager import canonical_scene_id
SID = "scene.book001.003_first_contact.scene001"
pkt = json.load(urllib.request.urlopen(f"http://127.0.0.1:8785/load_scene?scene_id={SID}"))
scene = pkt["data"]
print("8785 keys:", sorted(k for k in scene if not k.startswith("=")))
doc = normalize_scene_doc(dict(scene))
target = canonical_scene_id(SID)
doc.setdefault("source_scene_id", SID); doc["@id"] = doc["scene_id"] = target   # as http_handlers does
rt = EngAInRuntime()
rt.scene_manager.load_scene(doc, activate=True, override_id=target)
snap = rt.snapshot
sc = snap["scene"]
out = {k: sc.get(k) for k in ("scene_id", "source_scene_id", "where", "when", "anchor_provenance", "terrain", "environment")}
out["scene_activation"] = snap.get("scene_activation")
out["bridge"] = [(e.get("name"), e.get("placement_source"), e.get("pos")) for e in snap.get("bridge_entities") or []]
import inspect; out["look_methods"] = [m for m in dir(rt.scene_manager) if "look" in m or "command" in m]
print(json.dumps(out, indent=1, default=str)[:4000])
rt.shutdown()

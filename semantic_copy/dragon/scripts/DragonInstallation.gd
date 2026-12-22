extends RefCounted

## DragonInstallation.gd — GDScript side of dragon_installation.py.
##
## Which installation of the one existing Dragon this Godot project is.
## res://dragon.project.json absent  -> the original source installation, with
##                                       exactly the values that were hard-coded
##                                       before (legacy()).
## res://dragon.project.json present -> that manifest, validated with the same
##                                       rules as the Python loader. Invalid means
##                                       {"error": ...}: callers must refuse to run,
##                                       never fall back to the source's paths.
## Code locations (adapter, audit helper, identity) are derived from where
## the bridge script lives, so the same files work in any project directory.

const MANIFEST_PATH := "res://dragon.project.json"
const SCHEMA := "engain.dragon_installation.v1"
const DRAGON_ACTOR_ID := "18db34cf-09e9-5cbf-af02-82c6a44b7e5d"
const RESERVED_CALLER_IDS := ["dragon3d", "dragon2d"]
const FOUNDRY_ACTOR_ID := "e7feb354-9f35-52de-a4e6-b394ee54e426"
const CONTINUITY_MODES := ["CONTINUE_DRAGON", "CLEAN_CONTINUATION"]
const FOUNDRY_KEYS := ["enabled", "actor_id", "hermes_profile", "proposer_config"]
const KEYS := ["schema", "actor_id", "project_id", "installation_id", "project_root", "scene_path",
	"dragon_scene_path", "dragon_node_path", "transcript_node_path", "conversation_input_node_path",
	"bridge_script_path", "capture_root_res", "caller_id", "mailbox_root", "audit_dir",
	"continuity_mode", "permissions", "presence", "foundry"]

static var _cached: Dictionary = {}

## Persistent Dragon records (same rule as dragon_paths.py): <project>/.engain/dragon/ for new
## installations, .godot/ for installations made before 2026-12-01 (legacy). Records present in
## both layouts are refused: record_res() returns "" and callers fail closed.
const RECORDS := {
	"session_binding": ["dragon_session_binding.json", "session_binding.json"],
	"installation_record": ["dragon_installation_record.json", "installation_record.json"],
	"hermes_session": ["engain_hermes_session.json", "hermes_session.json"],
}
const LEGACY_RECORD_DIR := ".godot"
const ENGAIN_RECORD_DIR := ".engain/dragon"


static func record_layout(root_res: String = "res://") -> String:
	if not FileAccess.file_exists(root_res.path_join("dragon.project.json")):
		return "legacy"  # the original source installation stays frozen in .godot/
	var legacy := false
	var engain := false
	for kind in RECORDS:
		if FileAccess.file_exists(root_res.path_join(LEGACY_RECORD_DIR).path_join(RECORDS[kind][0])):
			legacy = true
		if FileAccess.file_exists(root_res.path_join(ENGAIN_RECORD_DIR).path_join(RECORDS[kind][1])):
			engain = true
	if legacy and engain:
		return "conflict"
	return "legacy" if legacy else "engain"


static func record_res(kind: String, root_res: String = "res://") -> String:
	var layout := record_layout(root_res)
	if layout == "conflict" or not RECORDS.has(kind):
		push_error("Dragon records exist in both .godot/ and .engain/dragon/; run dragon_memory.py migrate-layout")
		return ""
	if layout == "legacy":
		return root_res.path_join(LEGACY_RECORD_DIR).path_join(RECORDS[kind][0])
	return root_res.path_join(ENGAIN_RECORD_DIR).path_join(RECORDS[kind][1])


const INFERENCE_SCHEMA := "engain.dragon_inference.v1"
const INFERENCE_KEYS := ["hermes_profile", "hermes_version", "model", "provider", "schema", "seat", "selected_at", "selected_via"]
const INFERENCE_SELECTED_VIA := ["hermes_inventory_interactive", "hermes_inventory_flags"]
const INFERENCE_TOKEN := "^[A-Za-z0-9][A-Za-z0-9_.:/@+-]{0,127}$"


## Same rule as dragon_inference.resolve(): the installation's own .engain/dragon/inference.json wins;
## without it only a legacy installation uses the identity's provider/model. Returns
## {provider, model, source, error}; error non-empty means refuse (never fall back to the identity).
static func inference(identity: Dictionary, legacy_installation: bool, root_res: String = "res://") -> Dictionary:
	var path := root_res.path_join(ENGAIN_RECORD_DIR).path_join("inference.json")
	if not FileAccess.file_exists(path):
		if legacy_installation or record_layout(root_res) == "legacy":
			return {"provider": String(identity["provider"]), "model": String(identity["model"]), "source": "identity_legacy", "error": ""}
		return {"provider": "", "model": "", "source": "", "error": "this installation was not provisioned: no provider/model selected; run dragon_provision.py"}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"provider": "", "model": "", "source": "", "error": "%s is unreadable" % path}
	var raw: Dictionary = parsed
	var keys: Array = raw.keys()
	keys.sort()
	if keys != INFERENCE_KEYS or raw["schema"] != INFERENCE_SCHEMA or raw["seat"] != "dragon":
		return {"provider": "", "model": "", "source": "", "error": "%s is malformed" % path}
	var token := RegEx.create_from_string(INFERENCE_TOKEN)
	for key in ["provider", "model", "hermes_profile"]:
		if typeof(raw[key]) != TYPE_STRING or token.search(raw[key]) == null:
			return {"provider": "", "model": "", "source": "", "error": "%s: %s is not a safe identifier" % [path, key]}
	if raw["selected_via"] not in INFERENCE_SELECTED_VIA:
		return {"provider": "", "model": "", "source": "", "error": "%s: selected_via is invalid" % path}
	if raw["hermes_profile"] != identity["hermes_profile"]:
		return {"provider": "", "model": "", "source": "", "error": "inference.json names another Hermes profile than Dragon's identity"}
	return {"provider": String(raw["provider"]), "model": String(raw["model"]), "source": "installation", "error": ""}


static func current() -> Dictionary:
	if _cached.is_empty():
		_cached = load_from(MANIFEST_PATH)
	return _cached


static func legacy() -> Dictionary:
	return {
		"legacy": true, "error": "", "manifest_path": "", "verify_only": false,
		"project_id": "godot_3d_avatar", "scene_path": "res://scenes/Main.tscn",
		"dragon_scene_path": "res://scenes/DragonAvatar3D.tscn", "dragon_node_path": "World/DragonAvatar3D",
		"transcript_node_path": "UI/ControlHUD/Output",
		"conversation_input_node_path": "UI/ControlHUD/CollaborationInput",
		"bridge_script_path": "res://scripts/EngAInBridge3D.gd",
		"capture_root_res": "res://snapshots",
		"capture_root_absolute": "/mnt/data-drive/godot_engain_3d_avatar/snapshots",
		"project_root": "/mnt/data-drive/godot_engain_3d_avatar",
		"mailbox_dir": "/mnt/data-drive/engain-runtime-mailboxes/dragon3d",
		"adapter_path": "/mnt/data-drive/godot_engain_3d_avatar/hermes_session_adapter.py",
		"audit_helper_path": ProjectSettings.globalize_path("res://dragon_audit.py"),
		"identity_path": "res://dragon_identity.json",
	}


static func _refused(message: String) -> Dictionary:
	# Every path empty: nothing can match a real file, mailbox or scene.
	var refused := {"legacy": false, "error": "dragon installation manifest rejected: " + message, "manifest_path": "", "verify_only": true}
	for key in legacy().keys():
		if not refused.has(key):
			refused[key] = ""
	return refused


static func _is_res_path(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and String(value).begins_with("res://") and not String(value).contains("..")


static func load_from(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return legacy()
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return _refused("not a JSON object")
	var m: Dictionary = parsed
	if m.size() != KEYS.size() or not m.keys().all(func(k): return KEYS.has(k)):
		return _refused("keys must be exactly %s" % [KEYS])
	if m["schema"] != SCHEMA or m["actor_id"] != DRAGON_ACTOR_ID:
		return _refused("schema or actor_id")
	if typeof(m["project_id"]) != TYPE_STRING or m["project_id"] == "godot_3d_avatar":
		return _refused("project_id")
	if typeof(m["caller_id"]) != TYPE_STRING or RESERVED_CALLER_IDS.has(m["caller_id"]) or String(m["caller_id"]).is_empty():
		return _refused("caller_id")
	var project_root := ProjectSettings.globalize_path("res://").trim_suffix("/")
	if String(m["project_root"]).trim_suffix("/") != project_root or project_root == legacy()["project_root"]:
		return _refused("project_root must be this project's directory")
	for key in ["scene_path", "dragon_scene_path", "bridge_script_path", "capture_root_res"]:
		if not _is_res_path(m[key]):
			return _refused(key)
	if m["capture_root_res"] != "res://snapshots":
		return _refused("capture_root_res must be res://snapshots")
	if not CONTINUITY_MODES.has(m["continuity_mode"]):
		return _refused("continuity_mode must be one of %s" % [CONTINUITY_MODES])
	if m["permissions"] != ["VERIFY_ONLY"] and m["permissions"] != ["PROPOSE_EDITS"]:
		return _refused("permissions must be [\"VERIFY_ONLY\"] or [\"PROPOSE_EDITS\"]")
	var verify_only: bool = m["permissions"] == ["VERIFY_ONLY"]
	if typeof(m["presence"]) != TYPE_DICTIONARY or (m["presence"] as Dictionary).get("mode") != "attach":
		return _refused("presence.mode must be attach")
	if verify_only and m["foundry"] != {"enabled": false}:
		return _refused("foundry must be disabled for VERIFY_ONLY")
	if not verify_only:
		var f: Variant = m["foundry"]
		if typeof(f) != TYPE_DICTIONARY or (f as Dictionary).size() != FOUNDRY_KEYS.size() \
				or not (f as Dictionary).keys().all(func(k): return FOUNDRY_KEYS.has(k)) or f["enabled"] != true \
				or f["actor_id"] != FOUNDRY_ACTOR_ID or typeof(f["hermes_profile"]) != TYPE_STRING \
				or f["hermes_profile"] == "default" or not String(f["proposer_config"]).begins_with("/"):
			return _refused("foundry must be {enabled: true, actor_id: Foundry's, hermes_profile: not default, proposer_config: absolute} for PROPOSE_EDITS")
	if not String(m["mailbox_root"]).begins_with("/") or not String(m["audit_dir"]).begins_with("/"):
		return _refused("mailbox_root and audit_dir must be absolute")
	var code_root := String(m["bridge_script_path"]).get_base_dir().get_base_dir()  # res://<dir>/scripts/X.gd -> res://<dir>
	return {
		"legacy": false, "error": "", "manifest_path": ProjectSettings.globalize_path(path), "verify_only": verify_only,
		"installation_id": m["installation_id"], "continuity_mode": m["continuity_mode"],
		"permissions": m["permissions"], "foundry": m["foundry"],
		"project_id": m["project_id"], "scene_path": m["scene_path"], "dragon_scene_path": m["dragon_scene_path"],
		"dragon_node_path": m["dragon_node_path"], "transcript_node_path": m["transcript_node_path"],
		"conversation_input_node_path": m["conversation_input_node_path"],
		"bridge_script_path": m["bridge_script_path"], "capture_root_res": m["capture_root_res"],
		"capture_root_absolute": ProjectSettings.globalize_path(m["capture_root_res"]).trim_suffix("/"),
		"project_root": project_root,
		"mailbox_dir": String(m["mailbox_root"]).path_join(m["caller_id"]),
		"adapter_path": ProjectSettings.globalize_path(code_root.path_join("hermes_session_adapter.py")),
		"audit_helper_path": ProjectSettings.globalize_path(code_root.path_join("dragon_audit.py")),
		"identity_path": code_root.path_join("dragon_identity.json"),
	}


## Interpreter arguments for one adapter command: the manifest is always passed
## explicitly, so the adapter never guesses which installation it serves.
static func adapter_arguments(installation: Dictionary, command: PackedStringArray) -> PackedStringArray:
	var args := PackedStringArray([installation["adapter_path"]])
	if not installation["legacy"]:
		args.append_array(["--installation", installation["manifest_path"]])
	args.append_array(command)
	return args

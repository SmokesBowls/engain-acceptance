@tool
extends RefCounted

## foundry_installation.gd — GDScript side of foundry_installation.py (engain.foundry_installation.v1).
##
## res://foundry.project.json absent  -> no Foundry installation record: the dock behaves exactly as before
##                                       (legacy; profile/model from the EngAIn approval config and the boxes).
## res://foundry.project.json present -> Foundry's own installation: its isolated Hermes profile, its provider/
##                                       model selection (res://.engain/foundry/inference.json, written by
##                                       foundry_provision.py) and its session association
##                                       (res://.engain/foundry/session.json, written here after each reply).
## Every refusal is {"error": ...}; callers must not run a Foundry turn then. Nothing here reads or writes
## Dragon's memory (res://.engain/dragon/).

const MANIFEST_PATH := "res://foundry.project.json"
const DRAGON_MANIFEST_PATH := "res://dragon.project.json"
const DIR := "res://.engain/foundry"
const SCHEMA := "engain.foundry_installation.v1"
const RECORD_SCHEMA := "engain.foundry_installation_record.v1"
const INFERENCE_SCHEMA := "engain.dragon_inference.v1"   # the shared selection schema; seat says whose
const SESSION_SCHEMA := "engain.foundry_session.v1"
const FOUNDRY_ACTOR_ID := "e7feb354-9f35-52de-a4e6-b394ee54e426"
const KEYS := ["schema", "actor_id", "project_id", "installation_id", "project_root", "hermes_profile", "dragon_cooperation"]
const COOPERATION := ["none", "dragon_manifest"]


static func present(root_res: String = "res://") -> bool:
	return FileAccess.file_exists(root_res.path_join("foundry.project.json"))


static func _json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))


## The installation as the dock needs it: {"error": "", "hermes_profile", "dragon_cooperation", "project_id",
## "installation_id", "provider", "model", "session_id"}. Requires foundry_provision.py to have run.
static func current(root_res: String = "res://") -> Dictionary:
	var out := {"error": "", "hermes_profile": "", "dragon_cooperation": "", "project_id": "", "installation_id": "",
		"provider": "", "model": "", "session_id": ""}
	var m: Variant = _json(root_res.path_join("foundry.project.json"))
	if typeof(m) != TYPE_DICTIONARY or m.keys().size() != KEYS.size() or not KEYS.all(func(k): return m.has(k)):
		out["error"] = "foundry.project.json is unreadable or malformed"
		return out
	if m["schema"] != SCHEMA or m["actor_id"] != FOUNDRY_ACTOR_ID or not COOPERATION.has(m["dragon_cooperation"]) \
			or typeof(m["hermes_profile"]) != TYPE_STRING or m["hermes_profile"] in ["", "default"]:
		out["error"] = "foundry.project.json is not a valid Foundry manifest (schema, actor, profile, cooperation)"
		return out
	for key in ["hermes_profile", "dragon_cooperation", "project_id", "installation_id"]:
		out[key] = String(m[key])
	var dir := root_res.path_join(".engain/foundry")
	var record: Variant = _json(dir.path_join("installation_record.json"))
	if typeof(record) != TYPE_DICTIONARY or record.get("schema") != RECORD_SCHEMA \
			or record.get("installation_id") != out["installation_id"] or record.get("project_id") != out["project_id"]:
		out["error"] = "Foundry is not provisioned in this project: run foundry_provision.py"
		return out
	var inf: Variant = _json(dir.path_join("inference.json"))
	if typeof(inf) != TYPE_DICTIONARY or inf.get("schema") != INFERENCE_SCHEMA or inf.get("seat") != "foundry" \
			or inf.get("hermes_profile") != out["hermes_profile"] or typeof(inf.get("provider")) != TYPE_STRING \
			or typeof(inf.get("model")) != TYPE_STRING:
		out["error"] = "Foundry has no provider/model selection: run foundry_provision.py"
		return out
	out["provider"] = String(inf["provider"])
	out["model"] = String(inf["model"])
	out["session_id"] = load_session(out["hermes_profile"], root_res)
	return out


static func _safe_id(value: String) -> bool:
	return RegEx.create_from_string("^[A-Za-z0-9_.:-]{1,128}$").search(value) != null


## The saved session association, or "" (none yet / names another profile / malformed).
static func load_session(profile: String, root_res: String = "res://") -> String:
	var s: Variant = _json(root_res.path_join(".engain/foundry/session.json"))
	if typeof(s) != TYPE_DICTIONARY or s.get("schema") != SESSION_SCHEMA or s.get("hermes_profile") != profile:
		return ""
	var sid := String(s.get("provider_session_id", ""))
	return sid if _safe_id(sid) else ""


## Records the session Hermes reported for a real reply. Atomic (temp file + rename). Returns "" or an error.
static func save_session(session_id: String, profile: String, root_res: String = "res://") -> String:
	if not _safe_id(session_id) or profile in ["", "default"]:
		return "refusing to record session %s for profile %s" % [session_id, profile]
	var dir := ProjectSettings.globalize_path(root_res.path_join(".engain/foundry"))
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		return "cannot create %s" % dir
	var tmp := dir.path_join(".session.json.%d.tmp" % Time.get_ticks_usec())
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return "cannot write %s" % tmp
	f.store_string(JSON.stringify({"schema": SESSION_SCHEMA, "hermes_profile": profile, "provider_session_id": session_id,
		"bound_at": Time.get_datetime_string_from_system(true) + "Z"}, "  ", true) + "\n")
	f.close()
	if DirAccess.rename_absolute(tmp, dir.path_join("session.json")) != OK:
		DirAccess.remove_absolute(tmp)
		return "cannot publish session.json"
	return ""


## After a turn: record the session Hermes reported for a real reply (the dock's only session write). Updates
## installation["session_id"]; returns "" or the reason it was not saved.
static func record_turn(installation: Dictionary, result: Dictionary, root_res: String = "res://") -> String:
	if installation.is_empty() or String(installation.get("error", "")) != "":
		return ""
	var sid := String(result.get("session_id", ""))
	if sid.is_empty() or sid == String(installation["session_id"]):
		return ""
	var err := save_session(sid, String(installation["hermes_profile"]), root_res)
	if err.is_empty():
		installation["session_id"] = sid
	return err


## Standalone Foundry (dragon_cooperation "none"): there is no Dragon coordination lane to use or to mask.
static func standalone(root_res: String = "res://") -> bool:
	if not present(root_res):
		return false
	var m: Variant = _json(root_res.path_join("foundry.project.json"))
	return typeof(m) == TYPE_DICTIONARY and m.get("dragon_cooperation") == "none"


## The EngAIn edit-approval config of a standalone Foundry must name Foundry's own installation and profile
## (with Dragon, edit_authority_client.manifest_foundry_error checks it against dragon.project.json instead).
static func approval_error(config: Dictionary, installation: Dictionary) -> String:
	if config.is_empty() or config.has("error") or installation.get("error", "") != "":
		return ""
	if String(config.get("hermes_profile", "")) != String(installation["hermes_profile"]):
		return "the EngAIn approval config names Hermes profile %s, foundry.project.json names %s" % [config.get("hermes_profile"), installation["hermes_profile"]]
	if installation["dragon_cooperation"] == "none" and (String(config.get("installation_id", "")) != installation["installation_id"]
			or String(config.get("project_id", "")) != installation["project_id"]):
		return "a standalone Foundry's EngAIn approval config must name foundry.project.json's installation and project"
	return ""

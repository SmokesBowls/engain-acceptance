@tool
extends RefCounted

## foundry_workspace.gd — ENTIRE_GAME build workspaces and their promotion boundary.
##
## A workspace is <workspace_root>/<workspace_id>/ (workspace_root from the approval config:
## outside this project and every development root). The game itself is the Godot project
## <workspace>/game/, which the open (privileged) editor never loads: Foundry's turns edit it
## through the same staged, sandboxed path as any grant (scope "game/"), and every iteration is
## tested and observed by foundry_test_runner.gd inside the sandbox. Generated scripts, plugins
## and @tool code may therefore exist there freely.
##
## A workspace starts empty (a minimal project.godot) or as a copy of an existing project
## (this one, or another directory). The copy skips .git/.godot/.hermes_scratch, Dragon's
## session state, symlinks and special files, and records a seed manifest {path: sha256}.
##
## Promotion into THIS project is the only way back, and only after the mandate has ended:
## promotion_manifest() lists the workspace files that differ from the seed and fit this
## installation's writable prefixes, flags editor-executable ones (edit_stage.editor_code_reason),
## and refuses files this project changed since the seed (that human work would be lost). The
## human approves that exact manifest in EngAIn (create_promotion; editor code needs its own
## explicit checkbox), and install_promotion() copies exactly those bytes with a receipt, so
## Revert Last Edit can undo the promotion. A game built from an empty or foreign seed is its
## own project: nothing is ever written back to a foreign source directory.

const EditStage := preload("res://addons/hermes_editor/edit_stage.gd")
const EditAuthority := preload("res://addons/hermes_editor/edit_authority_client.gd")
const EditReceiptStore := preload("res://addons/hermes_editor/edit_receipt_store.gd")
const GAME_DIR := "game"
const SEED_FILE := "seed_manifest.json"
const EXCLUDED_DIRS := [".git", ".godot", ".hermes_scratch"]


static func valid_id(workspace_id: String) -> bool:
	return RegEx.create_from_string("^ws_[0-9a-z_-]{1,60}$").search(workspace_id) != null


static func container(workspace_root: String, workspace_id: String) -> String:
	return workspace_root.trim_suffix("/").path_join(workspace_id)


static func game_root(container_dir: String) -> String:
	return container_dir.path_join(GAME_DIR)


## source "" = a new empty game; otherwise an existing Godot project directory to copy.
static func create(workspace_root: String, workspace_id: String, source: String, project_name: String) -> Dictionary:
	var out := {"ok": false, "reason": "", "container": "", "copied": 0, "skipped": []}
	if not valid_id(workspace_id) or workspace_root.is_empty() or EditAuthority.link_in_path(workspace_root.trim_suffix("/")):
		out["reason"] = "invalid workspace id or workspace root"
		return out
	var dir := container(workspace_root, workspace_id)
	if DirAccess.dir_exists_absolute(dir) or FileAccess.file_exists(dir):
		out["reason"] = "workspace %s already exists" % workspace_id
		return out
	source = source.trim_suffix("/")
	if not source.is_empty() and (not FileAccess.file_exists(source.path_join("project.godot")) or EditAuthority.link_in_path(source)):
		out["reason"] = "%s is not a Godot project reached without symlinks" % source
		return out
	if DirAccess.make_dir_recursive_absolute(game_root(dir)) != OK or DirAccess.make_dir_recursive_absolute(dir.path_join(".hermes_scratch")) != OK:
		out["reason"] = "could not create the workspace"
		return out
	EditStage._write_bytes(dir.path_join(".hermes_scratch/.gdignore"), PackedByteArray())
	var files := {}
	if source.is_empty():
		var text := "config_version=5\n\n[application]\n\nconfig/name=%s\n" % JSON.stringify(project_name if not project_name.is_empty() else workspace_id)
		if not EditStage._write_bytes(game_root(dir).path_join("project.godot"), text.to_utf8_buffer()):
			out["reason"] = "could not write project.godot"
			return out
		files["project.godot"] = EditStage._sha256(text.to_utf8_buffer())
	else:
		var irregular := {}
		for entry in EditStage.irregular_entries(source):
			irregular[entry] = true
		if not _copy_dir(source, "", game_root(dir), files, out["skipped"], irregular):
			out["reason"] = "could not copy %s" % source
			return out
	var seed := {"source": source, "workspace_id": workspace_id, "created_unix": int(Time.get_unix_time_from_system()), "files": files}
	if not EditStage._write_bytes(dir.path_join(SEED_FILE), JSON.stringify(seed, " ").to_utf8_buffer()):
		out["reason"] = "could not write the seed manifest"
		return out
	out.merge({"ok": true, "container": dir, "copied": files.size()}, true)
	return out


static func load_seed(container_dir: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(container_dir.path_join(SEED_FILE)))
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


## Regular single-link files only; links and special files are skipped and listed. Dragon's
## session state lives in .godot/, which is never copied.
static func _copy_dir(src_root: String, rel: String, dst_root: String, files: Dictionary, skipped: Array, irregular: Dictionary) -> bool:
	var dir := DirAccess.open(src_root.path_join(rel) if not rel.is_empty() else src_root)
	if dir == null:
		return false
	dir.include_hidden = true
	dir.list_dir_begin()
	var name := dir.get_next()
	var ok := true
	while name != "" and ok:
		var child := rel.path_join(name) if not rel.is_empty() else name
		if name == "." or name == ".." or EXCLUDED_DIRS.has(name):
			pass
		elif dir.is_link(name) or irregular.has(child):
			skipped.append(child)
		elif dir.current_is_dir():
			ok = DirAccess.make_dir_recursive_absolute(dst_root.path_join(child)) == OK \
				and _copy_dir(src_root, child, dst_root, files, skipped, irregular)
		else:
			var bytes := FileAccess.get_file_as_bytes(src_root.path_join(child))
			ok = EditStage._write_bytes(dst_root.path_join(child), bytes)
			files[child] = EditStage._sha256(bytes)
		name = dir.get_next()
	dir.list_dir_end()
	return ok


## What a promotion of this workspace into target_root would copy. Paths are project-relative.
## Returns {"entries": [{path, sha256, editor_code, reason}], "outside_scope": [...],
##          "conflicts": [...], "deleted_in_workspace": [...], "promotable": bool}.
static func promotion_manifest(container_dir: String, target_root: String, prefixes: Array, protected: Array) -> Dictionary:
	target_root = target_root.trim_suffix("/")
	var seed := load_seed(container_dir)
	var seed_files: Dictionary = seed.get("files", {})
	var from_target := String(seed.get("source", "")) == target_root
	var irregular := {}
	for entry in EditStage.irregular_entries(game_root(container_dir)):
		if not EXCLUDED_DIRS.has(String(entry).get_slice("/", 0)):
			irregular[entry] = true
	var current := {}
	var dir := DirAccess.open(game_root(container_dir))
	if dir != null:
		dir.include_hidden = true
		for name in dir.get_directories():
			if not EXCLUDED_DIRS.has(name) and not dir.is_link(name):
				EditStage._read_tree(game_root(container_dir).path_join(name), name, current, irregular)
		for name in dir.get_files():
			if not dir.is_link(name) and not irregular.has(name):
				var bytes := FileAccess.get_file_as_bytes(game_root(container_dir).path_join(name))
				current[name] = {"sha256": EditStage._sha256(bytes), "bytes": bytes}
	var out := {"entries": [], "outside_scope": [], "conflicts": [], "deleted_in_workspace": [], "irregular": irregular.keys(),
		"promotable": false}
	var incoming := {}
	for r in current.keys():
		if not (from_target and String(seed_files.get(r, "")) == String(current[r]["sha256"])):
			incoming[r] = true
	for rel in seed_files.keys():
		if from_target and not current.has(rel):
			out["deleted_in_workspace"].append(rel)   # never promoted: promotion creates and modifies only
	var keys := incoming.keys()
	keys.sort()
	for r in keys:
		var record: Dictionary = current[r]
		var fields := {"writable_path_prefixes": prefixes, "protected_paths": protected}
		if not EditAuthority.scope_violations([{"kind": "modified", "path": r}], fields).is_empty():
			out["outside_scope"].append(r)
			continue
		var live := target_root.path_join(r)
		var live_sha := FileAccess.get_sha256(live) if FileAccess.file_exists(live) else ""
		var base := String(seed_files.get(r, "")) if from_target else live_sha
		if live_sha != base or EditStage.has_link(target_root, r):
			out["conflicts"].append(r)                # this project changed since the seed: never overwrite it
			continue
		var why := EditStage.editor_code_reason(r, record["bytes"], target_root, incoming)
		out["entries"].append({"path": r, "sha256": String(record["sha256"]), "editor_code": not why.is_empty(), "reason": why})
	out["promotable"] = not (out["entries"] as Array).is_empty() and (out["conflicts"] as Array).is_empty() \
		and (out["irregular"] as Array).is_empty()
	return out


## The EngAIn manifest: {path, sha256, editor_code} only.
static func engain_manifest(entries: Array) -> Array:
	var manifest: Array = []
	for e in entries:
		manifest.append({"path": e["path"], "sha256": e["sha256"], "editor_code": e["editor_code"]})
	return manifest


## Copies exactly the approved bytes into target_root (same-directory renames, rollback) and
## writes a receipt. Returns {status, reason, installed: {rel: sha}, edit_id, receipt_state, receipt_paths}.
static func install_promotion(container_dir: String, target_root: String, entries: Array) -> Dictionary:
	target_root = target_root.trim_suffix("/")
	var out := {"status": "refused", "reason": "", "installed": {}, "edit_id": "", "receipt_state": "", "receipt_paths": []}
	var staged := {}
	var snapshot := {}
	var changes: PackedStringArray = []
	for e in entries:
		var rel := String(e["path"])
		var src := game_root(container_dir).path_join(rel)
		if EditStage.has_link(game_root(container_dir), rel) or EditStage.has_link(target_root, rel) or not EditStage.safe_relative(rel):
			out["reason"] = "%s is reached through a symlink or unsafe" % rel
			return out
		var bytes := FileAccess.get_file_as_bytes(src)
		if EditStage._sha256(bytes) != String(e["sha256"]):
			out["reason"] = "%s changed in the workspace after the promotion was approved" % rel
			return out
		staged[rel] = {"sha256": String(e["sha256"]), "bytes": bytes}
		var live := target_root.path_join(rel)
		if FileAccess.file_exists(live):
			var before := FileAccess.get_file_as_bytes(live)
			snapshot[rel] = {"sha256": EditStage._sha256(before), "bytes": before}
			changes.append("modified: " + rel)
		else:
			changes.append("created: " + rel)
	var install := EditStage._install(target_root, changes, staged, snapshot)
	out["status"] = install["status"]
	out["reason"] = install["reason"]
	out["installed"] = install["installed"]
	if not (install["installed"] as Dictionary).is_empty():
		var after := {}
		for rel in snapshot.keys():
			after[rel] = snapshot[rel]["sha256"]
		for rel in install["installed"].keys():
			after[rel] = install["installed"][rel]
		var edit_id := EditReceiptStore.generate_edit_id()
		var receipt := EditReceiptStore.create_receipt(edit_id, snapshot, after)
		out["edit_id"] = edit_id
		out["receipt_state"] = receipt.get("state", "AVAILABLE")
		out["receipt_paths"] = receipt.get("paths", [])
	return out

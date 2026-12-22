@tool
extends RefCounted

## edit_stage.gd — Foundry's staged execution of one EngAIn-authorized edit.
##
## An authorized turn never writes the live project. Each existing writable prefix
## of the grant is copied into a private stage (<project>/.godot/foundry_stage/<edit_id>/:
## same filesystem, inside the excluded .godot/, so no project walk sees it) and
## bind-mounted over the live prefix inside the sandbox. After the turn, finish():
##   1. the stage must hold only directories and single-link regular files: a symlink,
##      FIFO, socket, device or hard link refuses the whole edit (nothing is read through it);
##   2. Foundry's changes = the stage against the pre-turn snapshot of the same scope,
##      so a human edit to the live project during the turn is never attributed to Foundry;
##   3. any scope violation (delete, protected path, outside the prefixes) refuses the edit;
##   4. a failed turn applies nothing;
##   5. every changed live path must still hold its pre-turn bytes (absent for a created
##      file) with no symlink anywhere in its path, or nothing is applied: human work made
##      during the turn is never overwritten;
##   6. the changes are installed by same-directory rename with rollback, and the caller's
##      receipt covers exactly the installed paths.
##   7. in the open project (scope without allow_editor_code), a change Godot could execute
##      inside the editor (editor_code_reason()) refuses the edit: generated scripts, plugins,
##      native code, binary resources, project settings, and scenes or resources that embed a
##      script or reference one not already in the project. Such work is built and tested in an
##      ENTIRE_GAME workspace and reaches the project only through an approved promotion.
## Nothing in this file follows a symlink. The stage is always removed afterwards.

const EditAuthority := preload("res://addons/hermes_editor/edit_authority_client.gd")
const STAGE_PARENT := ".godot/foundry_stage"
const _TMP_SUFFIX := ".foundry_apply_tmp"
const _ROLLBACK_SUFFIX := ".foundry_apply_rollback"
## Same lists as EngAIn editor_edit_authority.EDITOR_CODE_SUFFIXES / EDITOR_CODE_NAMES.
const EDITOR_CODE_SUFFIXES := [".gd", ".gdc", ".cs", ".gdextension", ".so", ".dll", ".dylib", ".scn", ".res", ".pck"]
const EDITOR_CODE_NAMES := ["project.godot", "override.cfg", "plugin.cfg"]


## "" when nothing in this file can run inside an editor that opens the project, else why.
## `root` is the project the file would land in; `incoming` the other paths arriving with it
## (a new script referenced by a new scene is still new code).
static func editor_code_reason(rel: String, bytes: PackedByteArray, root: String, incoming: Dictionary) -> String:
	var lower := rel.to_lower()
	if lower.begins_with("addons/"):
		return "editor plugin directory"
	if EDITOR_CODE_NAMES.has(lower.get_file()):
		return "project or editor settings"
	for suffix in EDITOR_CODE_SUFFIXES:
		if lower.ends_with(suffix):
			return "script, native code or binary resource"
	if not (lower.ends_with(".tscn") or lower.ends_with(".tres")):
		return ""
	var text := bytes.get_string_from_utf8()
	if text.contains("type=\"GDScript\"") or text.contains("type=\"CSharpScript\"") or text.contains("script/source"):
		return "embeds a script"
	var path_re := RegEx.create_from_string("path=\"([^\"]*)\"")
	for tag in RegEx.create_from_string("\\[ext_resource[^\\]]*\\]").search_all(text):
		var tag_text := tag.get_string()
		var found := path_re.search(tag_text)
		var path := found.get_string(1) if found != null else ""
		if tag_text.contains("type=\"Script\"") or path.ends_with(".gd") or path.ends_with(".cs"):
			var target := path.trim_prefix("res://")
			if not path.begins_with("res://") or target.begins_with(".hermes_scratch/") or incoming.has(target) \
					or not FileAccess.file_exists(root.path_join(target)) or has_link(root, target):
				return "references a script that is not already in the project (%s)" % path
	return ""


static func safe_relative(path: String) -> bool:
	return EditAuthority.safe_relative(path)


## True when root itself or any existing component of root/rel is a symlink.
static func has_link(root: String, rel: String) -> bool:
	if is_link(root):
		return true
	var current := root
	for segment in rel.trim_suffix("/").split("/"):
		current = current.path_join(segment)
		if is_link(current):
			return true
	return false


static func is_link(path: String) -> bool:
	var parent := DirAccess.open(path.get_base_dir())
	return parent != null and parent.is_link(path)


## Every entry under `dir` (relative) that is not a directory or a single-link regular
## file. find never follows links (-P); an error listing it counts as irregular (fail closed).
static func irregular_entries(dir: String) -> PackedStringArray:
	var output: Array = []
	var code := OS.execute("/usr/bin/find", ["-P", dir, "-mindepth", "1", "(", "-type", "l", "-o", "!", "-type", "f",
		"!", "-type", "d", "-o", "-type", "f", "-links", "+1", ")", "-printf", "%P\\n"], output, true)
	var lines := "\n".join(output).strip_edges()
	var entries: PackedStringArray = [] if lines.is_empty() else lines.split("\n")
	if code != 0 and entries.is_empty():
		entries.append("<unreadable: find exited %d>" % code)
	return entries


## Copies every existing writable prefix into a new stage. Returns {"ok", "reason",
## "stage_root", "binds": {live_dir: staged_dir}, "snapshot": {rel: {sha256, bytes}}}.
## A prefix that does not exist yet is not staged and stays read-only (fail closed).
static func prepare(project_root: String, edit_id: String, prefixes: Array) -> Dictionary:
	project_root = project_root.trim_suffix("/")  # project_root() ends with "/"; every rel path below is computed against this
	var out := {"ok": false, "reason": "", "stage_root": "", "binds": {}, "snapshot": {}}
	if not safe_relative(edit_id) or edit_id.contains("/") or has_link(project_root, STAGE_PARENT):
		out["reason"] = "the stage location is unsafe"
		return out
	var stage_root := project_root.path_join(STAGE_PARENT).path_join(edit_id)
	if DirAccess.dir_exists_absolute(stage_root) or FileAccess.file_exists(stage_root):
		out["reason"] = "stage %s already exists" % stage_root
		return out
	out["stage_root"] = stage_root
	var rels: Array = []
	for p in prefixes:
		var rel := String(p).trim_suffix("/")
		if not safe_relative(String(p)):
			out["reason"] = "grant prefix %s is not a safe project-relative path" % p
			return out
		if has_link(project_root, rel):
			out["reason"] = "grant prefix %s goes through a symlink" % p
			return out
		rels.append(rel)
	for rel in rels:
		var live := project_root.path_join(rel)
		if not DirAccess.dir_exists_absolute(live) or rels.any(func(o): return o != rel and String(rel).begins_with(String(o) + "/")):
			continue  # missing (stays read-only) or already staged inside an enclosing prefix
		var irregular := irregular_entries(live)
		if not irregular.is_empty():
			discard(stage_root)
			out["reason"] = "writable scope %s/ holds symlinks, special files or hard links: %s" % [rel, ", ".join(irregular)]
			return out
		var staged := stage_root.path_join(rel)
		if not _copy_tree(project_root, live, staged, out["snapshot"]):
			discard(stage_root)
			out["reason"] = "could not stage %s/" % rel
			return out
		out["binds"][live] = staged
	out["ok"] = true
	return out


static func _copy_tree(project_root: String, live_dir: String, staged_dir: String, snapshot: Dictionary) -> bool:
	if DirAccess.make_dir_recursive_absolute(staged_dir) != OK:
		return false
	var dir := DirAccess.open(live_dir)
	if dir == null:
		return false
	dir.include_hidden = true
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name != "." and name != "..":
			var live := live_dir.path_join(name)
			if dir.is_link(name):
				return false  # checked by irregular_entries(); a link appearing now still never gets followed
			if dir.current_is_dir():
				if not _copy_tree(project_root, live, staged_dir.path_join(name), snapshot):
					return false
			else:
				var bytes := FileAccess.get_file_as_bytes(live)
				if not _write_bytes(staged_dir.path_join(name), bytes):
					return false
				snapshot[live.trim_prefix(project_root + "/")] = {"sha256": _sha256(bytes), "bytes": bytes}
		name = dir.get_next()
	dir.list_dir_end()
	return true


## Judges the stage and, when everything holds, installs Foundry's changes. Returns
## {"status": "applied" | "no_changes" | "refused_scope" | "not_applied_turn_failed" |
##  "refused_concurrent" | "failed_recovered" | "failed_unrecoverable",
##  "reason", "staged_changes" (Foundry's own diff lines), "violations", "conflicts",
##  "installed" ({rel: sha256} actually written to the live project)}.
static func finish(project_root: String, stage: Dictionary, scope: Dictionary, turn_ok: bool) -> Dictionary:
	project_root = project_root.trim_suffix("/")  # project_root() ends with "/"; every rel path below is computed against this
	var out := {"status": "no_changes", "reason": "", "staged_changes": PackedStringArray(), "violations": PackedStringArray(),
		"conflicts": PackedStringArray(), "installed": {}}
	var snapshot: Dictionary = stage.get("snapshot", {})
	var staged := {}
	var irregular: PackedStringArray = []
	for live in stage.get("binds", {}).keys():
		var staged_dir := String(stage["binds"][live])
		var rel_prefix := String(live).trim_prefix(project_root + "/")
		var skip := {}
		for entry in irregular_entries(staged_dir):
			skip[rel_prefix.path_join(entry)] = true
			irregular.append("symlink, special file or hard link (refused): %s" % rel_prefix.path_join(entry))
		_read_tree(staged_dir, rel_prefix, staged, skip)  # never opens a link, FIFO, socket or hard link
	var changes: PackedStringArray = []
	for rel in snapshot.keys():
		if not staged.has(rel):
			changes.append("deleted: %s" % rel)
		elif String(staged[rel]["sha256"]) != String(snapshot[rel]["sha256"]):
			changes.append("modified: %s" % rel)
	for rel in staged.keys():
		if not snapshot.has(rel):
			changes.append("created: %s" % rel)
	changes.sort()
	out["staged_changes"] = changes
	out["violations"] = irregular + EditAuthority.scope_violations(EditAuthority.parse_changes(changes), scope)
	if not bool(scope.get("allow_editor_code", false)):
		var incoming := {}
		for line in changes:
			incoming[String(line).get_slice(": ", 1)] = true
		for line in changes:
			var rel := String(line).get_slice(": ", 1)
			if staged.has(rel):
				var why := editor_code_reason(rel, staged[rel]["bytes"], project_root, incoming)
				if not why.is_empty():
					out["violations"].append("editor-executable code is never applied to the open project (%s): %s" % [why, rel])
	if changes.is_empty() and irregular.is_empty():
		pass
	elif not out["violations"].is_empty():
		out["status"] = "refused_scope"
		out["reason"] = "the edit went outside its authorized scope"
	elif not turn_ok:
		out["status"] = "not_applied_turn_failed"
		out["reason"] = "the turn failed, so its staged changes were discarded"
	else:
		for line in changes:
			var rel := String(line).get_slice(": ", 1)
			var full := project_root.path_join(rel)
			var expected := String((snapshot.get(rel, {}) as Dictionary).get("sha256", ""))
			var current := "" if not FileAccess.file_exists(full) else FileAccess.get_sha256(full)
			if has_link(project_root, rel) or current != expected or (expected.is_empty() and DirAccess.dir_exists_absolute(full)):
				out["conflicts"].append(rel)
		if not out["conflicts"].is_empty():
			out["status"] = "refused_concurrent"
			out["reason"] = "these live files changed during the turn (human work is never overwritten)"
		else:
			var install := _install(project_root, changes, staged, snapshot)
			out["status"] = install["status"]
			out["reason"] = install["reason"]
			out["installed"] = install["installed"]
			out["conflicts"] = install["unreconciled"]
	discard(String(stage.get("stage_root", "")))
	return out


static func _read_tree(dir_path: String, rel_prefix: String, out: Dictionary, skip: Dictionary) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.include_hidden = true
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name != "." and name != ".." and not dir.is_link(name) and not skip.has(rel_prefix.path_join(name)):
			if dir.current_is_dir():
				_read_tree(dir_path.path_join(name), rel_prefix.path_join(name), out, skip)
			else:
				var bytes := FileAccess.get_file_as_bytes(dir_path.path_join(name))
				out[rel_prefix.path_join(name)] = {"sha256": _sha256(bytes), "bytes": bytes}
		name = dir.get_next()
	dir.list_dir_end()


## Created and modified paths only (scope_violations() already refused deletes).
## shortcut: a human write landing between the conflict check and the rename is not detected; needs O_EXCL/renameat2 if that window ever matters.
static func _install(project_root: String, changes: PackedStringArray, staged: Dictionary, snapshot: Dictionary) -> Dictionary:
	var out := {"status": "applied", "reason": "", "installed": {}, "unreconciled": PackedStringArray()}
	var items: Array = []
	for line in changes:
		var rel := String(line).get_slice(": ", 1)
		var full := project_root.path_join(rel)
		DirAccess.make_dir_recursive_absolute(full.get_base_dir())
		var tmp := full + _TMP_SUFFIX
		var bytes: PackedByteArray = staged[rel]["bytes"]
		if is_link(tmp) or not _write_bytes(tmp, bytes) or FileAccess.get_sha256(tmp) != String(staged[rel]["sha256"]):
			for item in items:
				DirAccess.remove_absolute(String(item["tmp"]))
			DirAccess.remove_absolute(tmp)
			return {"status": "refused_concurrent", "reason": "could not stage %s for installation; nothing was applied" % rel,
				"installed": {}, "unreconciled": PackedStringArray()}
		var modified := String(line).begins_with("modified: ")
		if modified:
			FileAccess.set_unix_permissions(tmp, FileAccess.get_unix_permissions(full))
		items.append({"rel": rel, "full": full, "tmp": tmp, "modified": modified})
	var committed: Array = []
	var error := ""
	for item in items:
		if item["modified"]:
			if DirAccess.rename_absolute(item["full"], item["full"] + _ROLLBACK_SUFFIX) != OK:
				error = "could not set %s aside" % item["rel"]
				break
			if DirAccess.rename_absolute(item["tmp"], item["full"]) != OK:
				DirAccess.rename_absolute(item["full"] + _ROLLBACK_SUFFIX, item["full"])
				error = "could not install %s" % item["rel"]
				break
		elif FileAccess.file_exists(item["full"]) or is_link(item["full"]) or DirAccess.rename_absolute(item["tmp"], item["full"]) != OK:
			error = "could not create %s (something appeared there)" % item["rel"]
			break
		committed.append(item)
	if error.is_empty():
		for item in items:
			if item["modified"]:
				DirAccess.remove_absolute(item["full"] + _ROLLBACK_SUFFIX)
			out["installed"][item["rel"]] = String(staged[item["rel"]]["sha256"])
		return out
	for item in committed:
		if item["modified"]:
			DirAccess.rename_absolute(item["full"] + _ROLLBACK_SUFFIX, item["full"])
		else:
			DirAccess.remove_absolute(item["full"])
	for item in items:
		if FileAccess.file_exists(item["tmp"]):
			DirAccess.remove_absolute(item["tmp"])
	for item in committed:
		var before := String((snapshot.get(item["rel"], {}) as Dictionary).get("sha256", ""))
		var now := FileAccess.get_sha256(item["full"]) if FileAccess.file_exists(item["full"]) else ""
		if now != before:
			out["unreconciled"].append(item["rel"])
	out["status"] = "failed_recovered" if out["unreconciled"].is_empty() else "failed_unrecoverable"
	out["reason"] = "installation failed (%s); %s" % [error,
		"the live project was returned to its pre-edit state" if out["unreconciled"].is_empty() else "inspect these paths manually"]
	return out


## Refuses a revert whose receipt names an unsafe path or a path reached through a
## symlink (the receipt store's own walk would follow it). "" when the revert may proceed.
static func revert_guard(project_root: String, receipt_paths: Array) -> String:
	for entry in receipt_paths:
		var rel := String((entry as Dictionary).get("path", "")) if typeof(entry) == TYPE_DICTIONARY else String(entry)
		if not safe_relative(rel) or has_link(project_root, rel):
			return rel
	return ""


static func discard(stage_root: String) -> void:
	if stage_root.is_empty() or not stage_root.contains("/" + STAGE_PARENT + "/"):
		return
	OS.execute("/usr/bin/rm", ["-rf", "--one-file-system", "--", stage_root])  # rm never follows symlinks inside the tree


static func _write_bytes(path: String, bytes: PackedByteArray) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true


static func _sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():  # HashingContext refuses an empty update; the digest is then sha256("")
		ctx.update(bytes)
	return ctx.finish().hex_encode()

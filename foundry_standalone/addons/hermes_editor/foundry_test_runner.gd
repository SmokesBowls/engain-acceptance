@tool
extends RefCounted

## foundry_test_runner.gd — the sandboxed test and fresh observation after every Foundry
## iteration. Nothing Foundry wrote ever runs in the editor process (which holds the dock's
## keys): a separate headless Godot runs inside the same allowlist sandbox as a Foundry turn
## (edit_authority_client.sandbox_argv: no network, no $HOME, no keys, no Dragon state), over a
## throwaway overlay of the tree (bwrap --tmp-overlay: imports and anything the game writes
## vanish afterwards; the host tree is never written). Three steps, each time-limited:
##   1. --import (new assets),
##   2. coordination_report_validator.gd on the changed .gd/.tscn files (load/parse/instantiate),
##   3. foundry_observer.gd: run the scene for a few frames and record its node tree,
##   4. only when a private X server is available (sandbox.observation_display): the same observer
##      rendered for real (software GL, no GPU device in the sandbox) to capture one PNG.
## The X server (Xvfb, or opt-in Xephyr) runs outside the sandbox and only its socket is bound in;
## the sandbox has no network namespace in common with the host, so it reaches nothing else.
## Returns {"validation_result": {status, checks}, "observation": {...}}. Nothing is invented:
## a step that could not run is reported as not_checked / not_observed / no screenshot, with the
## reason. Every observation carries observation_id, observed_at and world_sha256 (a digest of the
## structural tree) so a report can tell Dragon which world state it shows.

const EditAuthority := preload("res://addons/hermes_editor/edit_authority_client.gd")
const VALIDATOR := "res://addons/hermes_editor/coordination_report_validator.gd"
const OBSERVER := "res://addons/hermes_editor/foundry_observer.gd"
const OBSERVE_FRAMES := 30
const MAX_ERRORS := 20
const SCREENSHOT_NOTE := "no screenshot: the sandboxed run has no display server (structural observation only)"
const CAPTURE_SIZE := Vector2i(1152, 648)
const MAX_KEPT_SCREENSHOTS := 50
const MESA_EGL_VENDOR := "/usr/share/glvnd/egl_vendor.d/50_mesa.json"


static func not_run(reason: String) -> Dictionary:
	return {"validation_result": {"status": "not_checked", "checks": [], "reason": reason},
		"observation": _stamp({"status": "not_observed", "summary": reason, "lines": [], "errors": [], "screenshot": {},
			"screenshot_note": SCREENSHOT_NOTE}, "")}


## root: the Godot project to run (the open project, or <workspace>/game). scene: res:// path
## to observe, or "" for the project's main scene. sandbox: the turn's sandbox (masks, mailbox,
## observation_display, and observation_store: where a captured PNG is kept for Dragon).
static func run(root: String, changed_paths: Array, scene: String, sandbox: Dictionary) -> Dictionary:
	root = root.trim_suffix("/")
	var bwrap := EditAuthority.find_bwrap()
	var godot := OS.get_executable_path()
	if bwrap.is_empty() or not FileAccess.file_exists(godot):
		return not_run("bubblewrap or the Godot executable is unavailable")
	if not FileAccess.file_exists(root.path_join("project.godot")):
		return not_run("%s is not a Godot project" % root)
	var out := OS.get_temp_dir().path_join("foundry_test_%d_%d" % [Time.get_ticks_usec(), randi()])
	if DirAccess.make_dir_recursive_absolute(out) != OK:
		return not_run("could not create the test output directory")
	var checkable: Array = []
	for p in changed_paths:
		if String(p).ends_with(".gd") or String(p).ends_with(".tscn"):
			checkable.append("res://" + String(p))
	var ok := _write(out.path_join("paths.json"), JSON.stringify(checkable)) \
		and _write(out.path_join("observe.json"), JSON.stringify({"scene": scene, "frames": OBSERVE_FRAMES})) \
		and _write(out.path_join("validator.gd"), FileAccess.get_file_as_string(VALIDATOR)) \
		and _write(out.path_join("observer.gd"), FileAccess.get_file_as_string(OBSERVER))
	var display := _start_display(String(sandbox.get("observation_display", "auto"))) if ok else {}
	if not display.is_empty():
		ok = _write(out.path_join("capture.json"), JSON.stringify({"scene": scene, "frames": OBSERVE_FRAMES,
			"capture": out.path_join("view.png")}))
	var argv := argv_for(bwrap, godot, root, out, sandbox, display) if ok else PackedStringArray()
	if argv.is_empty():
		_stop_display(display)
		_remove(out)
		return not_run("the test sandbox cannot be built safely")
	var script := PackedStringArray(["#!/bin/bash"])
	var quoted: PackedStringArray = []
	for a in argv:
		quoted.append(_q(a))
	var steps := ("G=\"$1\"; R=\"$2\"; O=\"$3\"; "
		+ "timeout 180 \"$G\" --headless --path \"$R\" --import >\"$O/import.log\" 2>&1; "
		+ "timeout 60 \"$G\" --headless --path \"$R\" -s \"$O/validator.gd\" -- \"$O/paths.json\" \"$O/validation.json\" >\"$O/validate.log\" 2>&1; "
		+ "timeout 60 \"$G\" --headless --path \"$R\" -s \"$O/observer.gd\" -- \"$O/observe.json\" \"$O/observation.json\" >\"$O/observe.log\" 2>&1; "
		+ ("timeout 90 \"$G\" --path \"$R\" --rendering-driver opengl3 --display-driver x11 --audio-driver Dummy "
			+ "--resolution %dx%d -s \"$O/observer.gd\" -- \"$O/capture.json\" \"$O/capture_out.json\" >\"$O/capture.log\" 2>&1; "
			% [CAPTURE_SIZE.x, CAPTURE_SIZE.y] if not display.is_empty() else "")
		+ "exit 0")
	script.append(" ".join(quoted) + " /bin/bash -c " + _q(steps) + " _ " + _q(godot) + " " + _q(root) + " " + _q(out))
	var runner := out + ".sh"
	if not _write(runner, "\n".join(script) + "\n"):
		_stop_display(display)
		_remove(out)
		return not_run("could not write the test runner")
	var ignored: Array = []
	OS.execute("/bin/bash", [runner], ignored, true)
	_stop_display(display)
	DirAccess.remove_absolute(runner)
	var result := _collect(out, scene, checkable, root)
	if not display.is_empty():
		_keep_screenshot(out, result["observation"], display, String(sandbox.get("observation_store", "")))
	_remove(out)
	return result


## The Foundry-turn allowlist (no development roots, no profile, no network) with the tree as a
## throwaway overlay, the Godot binary read-only and only the output directory writable.
static func argv_for(bwrap: String, godot: String, root: String, out: String, sandbox: Dictionary,
		display: Dictionary = {}) -> PackedStringArray:
	var test_sandbox := {"development_roots": {}, "ro_paths": [godot], "extra_rw_paths": [out], "hermes_profile": "",
		"mask_paths": sandbox.get("mask_paths", []), "mailbox_root": sandbox.get("mailbox_root", ""), "protected_paths": []}
	var argv := EditAuthority.sandbox_argv(bwrap, test_sandbox, root)
	if argv.size() < 3:
		return PackedStringArray()
	argv.resize(argv.size() - 3)  # --chdir <root> --
	argv.append_array(["--overlay-src", root, "--tmp-overlay", root])
	var masks := EditAuthority.required_masks(OS.get_environment("HOME"), "", "")
	for rel in masks["project_files"]:  # the overlay shows the host tree again: re-hide Dragon's session state
		if FileAccess.file_exists(root.path_join(rel)):
			argv.append_array(["--ro-bind", "/dev/null", root.path_join(rel)])
	for rel in masks["project_dirs"]:
		if DirAccess.dir_exists_absolute(root.path_join(rel)):
			argv.append_array(["--tmpfs", root.path_join(rel)])
	if not display.is_empty():  # only the private X server's socket; never the host's
		argv.append_array(["--ro-bind", display["socket"], display["socket"], "--setenv", "DISPLAY", display["display"]])
	argv.append_array(["--setenv", "HOME", "/tmp/home", "--chdir", root, "--"])
	return argv


## Starts a private X server for one capture: Xvfb (mode "auto", when installed) or a nested
## Xephyr window (mode "xephyr", needs this desktop's $DISPLAY). TCP and the abstract socket are
## off; the sandbox gets only the filesystem socket. Returns {} when none can be started.
static func _start_display(mode: String) -> Dictionary:
	var kind := "Xephyr" if mode == "xephyr" else ("Xvfb" if mode == "auto" else "")
	var bin := _which(kind) if not kind.is_empty() else ""
	if bin.is_empty() or (kind == "Xephyr" and OS.get_environment("DISPLAY").is_empty()) or not DirAccess.dir_exists_absolute("/tmp/.X11-unix"):
		return {}
	for n in range(90, 130):
		if FileAccess.file_exists("/tmp/.X%d-lock" % n) or _is_socket("/tmp/.X11-unix/X%d" % n):
			continue
		var size := "%dx%d" % [CAPTURE_SIZE.x, CAPTURE_SIZE.y]
		var args := [":%d" % n, "-nolisten", "tcp", "-nolisten", "local", "-noreset"]
		args.append_array(["-screen", size] if kind == "Xephyr" else ["-screen", "0", size + "x24"])
		# Mesa's EGL only: the private server never needs the GPU (and the NVIDIA EGL vendor
		# crashes Xephyr where no GPU device is visible).
		var pid := OS.create_process("/usr/bin/env", ["__EGL_VENDOR_LIBRARY_FILENAMES=" + MESA_EGL_VENDOR, bin] + args) \
			if FileAccess.file_exists(MESA_EGL_VENDOR) else OS.create_process(bin, args)
		if pid <= 0:
			return {}
		for i in 50:
			if _is_socket("/tmp/.X11-unix/X%d" % n):
				return {"pid": pid, "display": ":%d" % n, "socket": "/tmp/.X11-unix/X%d" % n, "kind": kind.to_lower()}
			OS.delay_msec(100)
		OS.kill(pid)
		return {}
	return {}


static func _stop_display(display: Dictionary) -> void:
	if not display.is_empty():
		OS.kill(int(display["pid"]))


static func _which(name: String) -> String:
	for dir in ["/usr/bin", "/usr/local/bin"]:
		if FileAccess.file_exists(dir.path_join(name)):
			return dir.path_join(name)
	return ""


static func _is_socket(path: String) -> bool:
	return OS.execute("/usr/bin/test", ["-S", path]) == 0


## Moves the captured PNG out of the throwaway output into observation_store/<observation_id>.png
## (Dragon's coordination lane), recording its sha256 so Dragon's adapter can verify the bytes.
static func _keep_screenshot(out: String, observation: Dictionary, display: Dictionary, store: String) -> void:
	var captured: Variant = JSON.parse_string(FileAccess.get_file_as_string(out.path_join("capture_out.json")))
	var capture: Dictionary = captured.get("capture", {}) if typeof(captured) == TYPE_DICTIONARY else {}
	var png := FileAccess.get_file_as_bytes(out.path_join("view.png"))
	if capture.is_empty() or png.size() < 8 or png.slice(0, 8) != PackedByteArray([137, 80, 78, 71, 13, 10, 26, 10]):
		observation["screenshot_note"] = "no screenshot: the %s render run produced no image" % display["kind"]
		return
	if store.is_empty() or (not DirAccess.dir_exists_absolute(store) and DirAccess.make_dir_recursive_absolute(store) != OK):
		observation["screenshot_note"] = "no screenshot kept: no observation store is configured"
		return
	var path := store.path_join(String(observation["observation_id"]) + ".png")
	if not _write_bytes(path, png):
		observation["screenshot_note"] = "no screenshot kept: could not write " + path
		return
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(png)
	observation["screenshot"] = {"observation_id": observation["observation_id"], "path": path,
		"sha256": ctx.finish().hex_encode(), "media_type": "image/png", "width": int(capture.get("width", 0)),
		"height": int(capture.get("height", 0)), "renderer": String(capture.get("renderer", "")), "display": display["kind"]}
	observation["screenshot_note"] = "rendered in the sandbox (%s, software GL)" % display["kind"]
	var kept := Array(DirAccess.get_files_at(store)).filter(func(f): return String(f).ends_with(".png"))
	kept.sort_custom(func(a, b): return FileAccess.get_modified_time(store.path_join(a)) > FileAccess.get_modified_time(store.path_join(b)))
	for old in kept.slice(MAX_KEPT_SCREENSHOTS):  # shortcut: count-based pruning; an unread report's image could be pruned only after 50 newer ones
		DirAccess.remove_absolute(store.path_join(old))


## Freshness identity of one observation: a new id, the time it was taken, the tree it ran
## in, and a digest of what it saw (equal digests = the same structural world).
static func _stamp(observation: Dictionary, root: String) -> Dictionary:
	observation["observation_id"] = "obs_%d_%08x" % [int(Time.get_unix_time_from_system() * 1000.0), randi()]
	observation["observed_at"] = Time.get_unix_time_from_system()
	observation["root"] = root
	observation["world_sha256"] = JSON.stringify([observation.get("scene", ""), observation.get("lines", [])]).sha256_text()
	return observation


static func _collect(out: String, scene: String, checkable: Array, root: String = "") -> Dictionary:
	var errors: Array = []
	for log_name in ["import.log", "validate.log", "observe.log"]:
		for line in FileAccess.get_file_as_string(out.path_join(log_name)).split("\n"):
			if (line.contains("SCRIPT ERROR") or line.begins_with("ERROR:") or line.contains("Parse Error")) and errors.size() < MAX_ERRORS:
				errors.append(line.strip_edges().left(300))
	var validation: Variant = JSON.parse_string(FileAccess.get_file_as_string(out.path_join("validation.json")))
	var checks: Array = (validation.get("checks", []) as Array) if typeof(validation) == TYPE_DICTIONARY else []
	var observation: Variant = JSON.parse_string(FileAccess.get_file_as_string(out.path_join("observation.json")))
	if typeof(observation) != TYPE_DICTIONARY:
		observation = {"status": "not_observed", "summary": "the observation run produced no result (crash or timeout)", "lines": []}
	observation["errors"] = errors
	observation["screenshot"] = {}
	observation["screenshot_note"] = SCREENSHOT_NOTE
	_stamp(observation, root)
	var observed := String(observation.get("status", "")) == "observed"
	var no_scene := String(observation.get("summary", "")).begins_with("no runnable scene")  # nothing to run is not a failure
	checks.append({"path": String(observation.get("scene", scene)), "check": "scene_runs_headless",
		"status": "passed" if observed else ("skipped" if no_scene else "failed"),
		"error": "" if observed else String(observation.get("summary", ""))})
	for e in errors:
		checks.append({"path": "(run)", "check": "engine_error", "status": "failed", "error": e})
	var status := "passed"
	for check in checks:
		if String(check.get("status", "")) == "failed":
			status = "failed"
	return {"validation_result": {"status": status, "checks": checks}, "observation": observation}


static func _write(path: String, text: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


static func _write_bytes(path: String, data: PackedByteArray) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(data)
	f.close()
	return true


static func _remove(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for name in d.get_files():
		d.remove(name)
	DirAccess.remove_absolute(dir)


static func _q(s: String) -> String:
	return "'" + s.replace("'", "'\\''") + "'"

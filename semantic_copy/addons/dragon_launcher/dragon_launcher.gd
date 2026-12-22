@tool
extends RefCounted

## dragon_launcher.gd — the decisions behind the editor's "Launch Dragon" button.
##
## Read-only: it inspects this project's Dragon installation and starts the project's
## own launcher, nothing else. It never edits a file, scene or setting, never talks to
## Dragon's Hermes session, and shares nothing with the Hermes Editor (Foundry) plugin.
## The launcher itself (and the adapter it starts) still performs every real check:
## manifest validation, the session binding, and the shared presence claim. The checks
## here only give a clear message instead of a launch that would fail closed anyway.

const MANIFEST_RES := "res://dragon.project.json"
const LAUNCHER_RES := "res://dragon/launch_dragon_installation.sh"
## Session binding, either layout (same rule as dragon_paths.py; this add-on stays independent of scripts/).
const BINDING_RES_LEGACY := "res://.godot/dragon_session_binding.json"
const BINDING_RES_ENGAIN := "res://.engain/dragon/session_binding.json"
const PID_FILE_RES := "res://.godot/engain_hermes_adapter.pid"
const PRESENCE_TIMEOUT_MSEC := 1000
## Dragon's console: kitty runs the launcher as its direct child (editor environment inherited) and exits
## with it, so the pid the button tracks is still the launcher's lifetime. Without kitty: no console, as before.
## shortcut: fixed path; make it configurable if kitty lives elsewhere.
const CONSOLE_TERMINAL := "/usr/bin/kitty"
const PRESENCE_START_HINT := "Start it first: cd EngAIn && PYTHONPATH=. python3 tier1/engainos/server/presence_authority_server.py"


## {ok, message, launcher_path, presence_url, mailbox_dir, running_pid}. ok=false means "do not launch".
static func inspect() -> Dictionary:
	var info := {"ok": false, "message": "", "launcher_path": "", "presence_url": "", "mailbox_dir": "", "running_pid": 0}
	if not FileAccess.file_exists(MANIFEST_RES):
		info["message"] = "No Dragon installation in this project (dragon.project.json missing)."
		return info
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST_RES))
	if typeof(manifest) != TYPE_DICTIONARY or typeof(manifest.get("presence")) != TYPE_DICTIONARY \
			or typeof(manifest.get("mailbox_root")) != TYPE_STRING or typeof(manifest.get("caller_id")) != TYPE_STRING:
		info["message"] = "dragon.project.json is unreadable; Dragon was not launched."
		return info
	var project_root := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var launcher := ProjectSettings.globalize_path(LAUNCHER_RES)
	if not FileAccess.file_exists(LAUNCHER_RES) or not launcher.begins_with(project_root + "/"):
		info["message"] = "Dragon's launcher is missing at %s." % LAUNCHER_RES
		return info
	var legacy_binding := FileAccess.file_exists(BINDING_RES_LEGACY)
	var engain_binding := FileAccess.file_exists(BINDING_RES_ENGAIN)
	if legacy_binding and engain_binding:
		info["message"] = "Dragon's records exist in both .godot/ and .engain/dragon/. Run dragon_memory.py migrate-layout."
		return info
	if not legacy_binding and not engain_binding:
		info["message"] = "Dragon is not provisioned here (no session binding). Run dragon/dragon_provision.py first."
		return info
	info["launcher_path"] = launcher
	info["presence_url"] = String(manifest["presence"].get("url", ""))
	info["mailbox_dir"] = String(manifest["mailbox_root"]).path_join(manifest["caller_id"])
	info["running_pid"] = running_pid(info["mailbox_dir"])
	if int(info["running_pid"]) > 0:
		info["message"] = "Dragon is already running (pid %d)." % int(info["running_pid"])
		return info
	info["ok"] = true
	info["message"] = "Ready to launch Dragon."
	return info


## A live Dragon worker for this installation: its pid lock, or a fresh mailbox listener lease.
static func running_pid(mailbox_dir: String) -> int:
	if FileAccess.file_exists(PID_FILE_RES):
		var pid := FileAccess.get_file_as_string(PID_FILE_RES).strip_edges().to_int()
		if _alive(pid):
			return pid
	var listener := mailbox_dir.path_join("listener.json")
	if FileAccess.file_exists(listener):
		var lease: Variant = JSON.parse_string(FileAccess.get_file_as_string(listener))
		if typeof(lease) == TYPE_DICTIONARY and float(lease.get("expires_at", 0)) > Time.get_unix_time_from_system():
			var pid := int(lease.get("pid", 0))
			if _alive(pid):
				return pid
	return 0


## Any process on this machine (OS.is_process_running only knows this editor's own children).
static func _alive(pid: int) -> bool:
	return pid > 0 and DirAccess.dir_exists_absolute("/proc/%d" % pid)


## GET <presence_url>/health with a short timeout; true only for HTTP 200. Never blocks the editor longer.
static func presence_reachable(url: String) -> bool:
	if not url.begins_with("http://127.0.0.1:") or not url.trim_prefix("http://127.0.0.1:").is_valid_int():
		return false
	var client := HTTPClient.new()
	if client.connect_to_host("127.0.0.1", url.trim_prefix("http://127.0.0.1:").to_int()) != OK:
		return false
	var deadline := Time.get_ticks_msec() + PRESENCE_TIMEOUT_MSEC
	while client.get_status() in [HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_RESOLVING]:
		client.poll()
		if Time.get_ticks_msec() > deadline:
			return false
		OS.delay_msec(5)
	if client.get_status() != HTTPClient.STATUS_CONNECTED or client.request(HTTPClient.METHOD_GET, "/health", PackedStringArray()) != OK:
		return false
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		if Time.get_ticks_msec() > deadline:
			return false
		OS.delay_msec(5)
	var code := client.get_response_code()
	client.close()
	return code == 200


## Everything the button does. Returns {launched: bool, pid: int, message: String}.
## `already_started_pid`: a launcher this editor session started that may still be alive.
static func launch(already_started_pid: int = 0) -> Dictionary:
	if already_started_pid > 0 and OS.is_process_running(already_started_pid):
		return {"launched": false, "pid": already_started_pid, "message": "Dragon's launcher is already running (pid %d)." % already_started_pid}
	var info := inspect()
	if not info["ok"]:
		return {"launched": false, "pid": int(info["running_pid"]), "message": info["message"]}
	if not presence_reachable(info["presence_url"]):
		return {"launched": false, "pid": 0, "message": "Shared presence coordinator unreachable at %s. Dragon was not launched (fail-open is never used). %s" % [info["presence_url"], PRESENCE_START_HINT]}
	var console := FileAccess.file_exists(CONSOLE_TERMINAL)
	var pid := -1
	if console:
		pid = OS.create_process(CONSOLE_TERMINAL, PackedStringArray(["--title", "Dragon", "--", "/bin/bash", info["launcher_path"]]), false)
	else:
		pid = OS.create_process("/bin/bash", PackedStringArray([info["launcher_path"]]), false)
	if pid <= 0:
		return {"launched": false, "pid": 0, "message": "Dragon's launcher could not be started."}
	var where := " Its console is the 'Dragon' kitty window." if console else ""
	return {"launched": true, "pid": pid, "message": "Dragon launching (pid %d). The game window opens with Dragon's HUD.%s" % [pid, where]}

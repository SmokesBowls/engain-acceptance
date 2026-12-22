@tool
extends RefCounted

## edit_authority_client.gd — Foundry's side of EngAInOS editor-edit
## authorization (EngAIn tier1/engainos/authority/editor_edit_authority.py).
##
## Foundry never decides whether an edit may run. It may only execute a
## grant that (1) verifies under the authority's public key, (2) names this
## installation, project, executor actor and client, (3) has not expired,
## (4) covers the exact bytes of the outbox request it will run, (5) was
## never used here before (burned list, persisted BEFORE consume), and
## (6) the authority accepts to consume exactly once. The grant's path scope
## is then enforced by a bubblewrap sandbox around the Hermes turn and
## re-checked against the observed changes afterwards.
##
## Configuration: ENGAIN_EDIT_APPROVAL_CONFIG names a JSON file with exactly
## CONFIG_KEYS. No file -> no authorization -> the dock cannot execute, and no
## Foundry Hermes turn runs at all (every turn needs this file's profile and sandbox).
## Two separate transport secrets (hex, 32 bytes each), never an actor identity or tier:
##   key_file           the executor binding: pickup, consume, outcome. EngAIn refuses
##                      it for any acceptance, rejection or approval-mode change.
##   approver_key_file  the human's approver binding, used only by the dock's Accept,
##                      Reject and approval-mode controls (button clicks).
## Neither key is ever visible inside a Foundry Hermes turn (both directories are masked).
## network_allow: "host:port" entries a turn may reach through foundry_egress_proxy.py;
## empty means no network at all. Loopback services (EngAIn 8080/8765/8767/8090) never.
## development_roots: Foundry's READ workspace beyond this Godot project (semantic):
##   {"engain": <EngAIn checkout>, "trixel3.2d": <the Trixel3.2D checkout EngAIn's bridge
##   uses, <engain>/../trixel3.2d>}, each verified by a marker file. Foundry reads them (and
##   proposes changes to them under .hermes_scratch/) without any grant; it can WRITE only
##   inside this project's grant prefixes. EngAIn's runtime/ (transport secrets, ledgers,
##   session journals, mailboxes) is always masked.
## Filesystem view of a turn (allowlist, nothing else of the host exists inside it):
##   SYSTEM_RO_PATHS, the project and development roots (read-only), sandbox_ro_paths
##   (Hermes's launcher, code and Python runtime, read-only), .hermes_scratch/ and the
##   grant's staged prefixes (writable), sandbox_rw_paths (Foundry's own Hermes profile).
##   No exposed path may be $HOME or above it, or touch DENIED_HOME_PATHS (except
##   ~/.hermes/hermes-agent read-only and ~/.hermes/profiles/<hermes_profile> writable).

const CONFIG_ENV := "ENGAIN_EDIT_APPROVAL_CONFIG"
const CONFIG_KEYS := ["authority_url", "client_id", "key_file", "approver_client_id", "approver_key_file",
	"installation_id", "project_id", "executor_actor_id", "hermes_profile", "network_allow",
	"development_roots", "sandbox_mask_paths", "sandbox_ro_paths", "sandbox_rw_paths"]
## Optional: workspace_root (where ENTIRE_GAME workspaces live; absent -> no ENTIRE_GAME) and
## mandate_idle_wakeup_s (how long a standing mandate's loop must be settled before Dragon is
## woken with a fresh observation; default MANDATE_IDLE_WAKEUP_S) and observation_display (the
## private X server the sandboxed observer may render into for a screenshot: "auto" = Xvfb when
## installed, "xephyr" = a nested Xephyr window on this desktop (needs $DISPLAY; opt-in because it
## is visible), "off" = structural observation only; default "auto") and local_inference
## ({"<Hermes provider slug>": "127.0.0.1:<port>"}: a local model server a turn whose provider is that
## slug may reach, through a fixed forward the turn cannot redirect; never an EngAIn port).
const OPTIONAL_CONFIG_KEYS := ["workspace_root", "mandate_idle_wakeup_s", "observation_display", "local_inference"]
const OBSERVATION_DISPLAYS := ["auto", "xephyr", "off"]
const MANDATE_IDLE_WAKEUP_S := 300
const PROMOTION_GRANT_CONTRACT := "engainos.editor_promotion_grant.v1"
## Read-only view of the host every turn gets: programs, libraries, CA certificates and
## the few /etc files a process needs (host symlinks such as /bin -> usr/bin are recreated).
const SYSTEM_RO_PATHS := ["/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc/ld.so.cache", "/etc/ld.so.conf",
	"/etc/ld.so.conf.d", "/etc/ssl", "/etc/ca-certificates", "/etc/pki", "/etc/passwd", "/etc/group",
	"/etc/nsswitch.conf", "/etc/hosts", "/etc/localtime", "/etc/os-release"]
## Under $HOME, never exposed to a turn: credentials, Dragon's Hermes home, agent and app state.
const DENIED_HOME_PATHS := [".ssh", ".gnupg", ".config", ".claude", ".hermes", ".local/state", ".local/share/keyrings",
	".password-store", ".aws", ".docker", ".kube", ".netrc", ".git-credentials", ".mozilla", ".pki"]
## development_roots names and the file that identifies each checkout.
const ROOT_MARKERS := {"engain": "tier1/engainos/bridgeroom/editor_edit_route.py",
	"trixel3.2d": "tools/consume_trixel32d_request_drop.py"}
const ENGAIN_PORTS := [8080, 8090, 8765, 8767]
## Foundry's own code: no grant may make it writable (a turn could otherwise rewrite the
## dock or the egress proxy that runs outside the sandbox).
const FOUNDRY_CODE_PREFIX := "addons/hermes_editor/"
const GRANT_CONTRACT := "engainos.editor_edit_grant.v1"
const OPERATION_CLASS := "project_file_edit.v1"
const APPROVAL_MODES := ["MANUAL_ACCEPT", "CONVERSATIONAL_ACCEPT"]
const BURNED_PATH := "user://edit_grants_burned.json"
const REVERT_SLOT_PATH := "user://edit_revert_slot.json"
const HTTP_TIMEOUT_MSEC := 5000
const SCRATCH_DIR_NAME := ".hermes_scratch"
const MANIFEST_PATH := "res://dragon.project.json"


## Returns the validated config, or {"error": "..."} when the file exists but is
## unusable, or {} when no config is named (authorization not configured).
static func load_config() -> Dictionary:
	var path := OS.get_environment(CONFIG_ENV).strip_edges()
	if path.is_empty():
		return {}
	if not FileAccess.file_exists(path):
		return {"error": "edit approval config %s does not exist" % path}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"error": "edit approval config is not a JSON object"}
	var config: Dictionary = parsed
	if not CONFIG_KEYS.all(func(k): return config.has(k)) \
			or not config.keys().all(func(k): return CONFIG_KEYS.has(k) or OPTIONAL_CONFIG_KEYS.has(k)):
		return {"error": "edit approval config must contain exactly %s (optionally %s)" % [CONFIG_KEYS, OPTIONAL_CONFIG_KEYS]}
	var url := String(config["authority_url"])
	if not url.begins_with("http://127.0.0.1:") or not url.trim_prefix("http://127.0.0.1:").is_valid_int():
		return {"error": "authority_url must be http://127.0.0.1:<port> (loopback only)"}
	for key in ["sandbox_mask_paths", "sandbox_ro_paths", "sandbox_rw_paths"]:
		if typeof(config[key]) != TYPE_ARRAY:
			return {"error": "%s must be an array of absolute paths" % key}
		for p in config[key]:
			if typeof(p) != TYPE_STRING or not String(p).begins_with("/") or String(p).contains(".."):
				return {"error": "%s must be an array of absolute paths" % key}
	# Foundry runs only under its own Hermes profile: never Dragon's default profile,
	# its session database or its memory. See docs in FOUNDRY_PROFILE_PROVISIONING.
	var profile := String(config["hermes_profile"])
	var profile_re := RegEx.create_from_string("^[a-z0-9][a-z0-9_-]{0,63}$")
	if profile == "default" or profile_re.search(profile) == null:
		return {"error": "hermes_profile must name Foundry's own Hermes profile (not 'default')"}
	var secret := _read_key(String(config["key_file"]))
	var approver_secret := _read_key(String(config["approver_key_file"]))
	if secret.size() != 32 or approver_secret.size() != 32:
		return {"error": "transport key files are missing or not 32 hex-encoded bytes"}
	var client_re := RegEx.create_from_string("^[a-z0-9][a-z0-9-]{2,63}$")
	if client_re.search(String(config["client_id"])) == null or client_re.search(String(config["approver_client_id"])) == null:
		return {"error": "client_id and approver_client_id must be transport client ids"}
	if String(config["client_id"]) == String(config["approver_client_id"]) or secret == approver_secret \
			or String(config["key_file"]) == String(config["approver_key_file"]):
		return {"error": "the executor and approver credentials must be different keys"}
	if typeof(config["network_allow"]) != TYPE_ARRAY:
		return {"error": "network_allow must be an array of \"host:port\" strings"}
	var allow_re := RegEx.create_from_string("^([a-z0-9]([a-z0-9-]*[a-z0-9])?)(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+:([0-9]{1,5})$")
	for entry in config["network_allow"]:
		var m := allow_re.search(String(entry)) if typeof(entry) == TYPE_STRING else null
		var port := int(m.get_string(5)) if m != null else 0
		if m == null or port < 1 or port > 65535 or ENGAIN_PORTS.has(port) or String(entry).ends_with(".localhost:%d" % port) \
				or String(entry).get_slice(":", 0).is_valid_ip_address():
			return {"error": "network_allow entry %s is not an allowed host:port (named hosts only, never EngAIn's ports)" % [entry]}
	var local: Variant = config.get("local_inference", {})
	if typeof(local) != TYPE_DICTIONARY:
		return {"error": "local_inference must map Hermes provider slugs to \"127.0.0.1:<port>\""}
	var slug_re := RegEx.create_from_string("^[a-z0-9][a-z0-9_-]{0,63}$")
	var local_re := RegEx.create_from_string("^127\\.0\\.0\\.1:([0-9]{1,5})$")
	for slug in local:
		var target := String(local[slug]) if typeof(local[slug]) == TYPE_STRING else ""
		var lm := local_re.search(target)
		var lport := int(lm.get_string(1)) if lm != null else 0
		if typeof(slug) != TYPE_STRING or slug_re.search(String(slug)) == null or lport < 1 or lport > 65535 \
				or ENGAIN_PORTS.has(lport) or url.ends_with(":%d" % lport) or lport == 18443:  # 18443: the egress relay's port (hermes_bridge.gd)
			return {"error": "local_inference entry %s: %s is not an allowed local endpoint (127.0.0.1:<port>, never EngAIn's or the authority's port)" % [slug, target]}
	var roots: Variant = config["development_roots"]
	if typeof(roots) != TYPE_DICTIONARY or roots.size() != ROOT_MARKERS.size() or not roots.keys().all(func(k): return ROOT_MARKERS.has(k)):
		return {"error": "development_roots must name exactly %s" % [ROOT_MARKERS.keys()]}
	for name in ROOT_MARKERS:
		var root := String(roots[name]) if typeof(roots[name]) == TYPE_STRING else ""
		if not root.begins_with("/") or root.contains("..") or root.ends_with("/") or not DirAccess.dir_exists_absolute(root) \
				or link_in_path(root) or not FileAccess.file_exists(root.path_join(ROOT_MARKERS[name])):
			return {"error": "development root %s (%s) must be an existing %s checkout reached without symlinks" % [name, root, name]}
	if String(roots["trixel3.2d"]) != String(roots["engain"]).get_base_dir().path_join("trixel3.2d"):
		return {"error": "development root trixel3.2d must be the checkout EngAIn's bridge uses (<engain>/../trixel3.2d)"}
	var home := OS.get_environment("HOME")
	var project := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var exposed: Array = [project] + roots.values() + config["sandbox_ro_paths"]
	for exposed_path in exposed + config["sandbox_rw_paths"]:
		var why := exposure_error(String(exposed_path), home, profile, (config["sandbox_rw_paths"] as Array).has(exposed_path))
		if not why.is_empty():
			return {"error": "sandbox path refused: " + why}
	for rw in config["sandbox_rw_paths"]:
		for root in [project] + roots.values():
			if _under(String(rw), String(root)) or _under(String(root), String(rw)):
				return {"error": "sandbox_rw_paths %s overlaps development root %s (writes need an EngAIn grant)" % [rw, root]}
	var wakeup: Variant = config.get("mandate_idle_wakeup_s", MANDATE_IDLE_WAKEUP_S)
	if not (typeof(wakeup) in [TYPE_INT, TYPE_FLOAT]) or int(wakeup) != wakeup or int(wakeup) < 1 or int(wakeup) > 3600:
		return {"error": "mandate_idle_wakeup_s must be a whole number of seconds 1..3600"}
	config["mandate_idle_wakeup_s"] = int(wakeup)
	var display: Variant = config.get("observation_display", "auto")
	if typeof(display) != TYPE_STRING or not OBSERVATION_DISPLAYS.has(display):
		return {"error": "observation_display must be one of %s" % [OBSERVATION_DISPLAYS]}
	config["observation_display"] = display
	var workspace_root := String(config.get("workspace_root", ""))
	if config.has("workspace_root"):
		var why := exposure_error(workspace_root, home, profile, false)
		if not workspace_root.begins_with("/") or workspace_root.ends_with("/") or workspace_root.contains("..") \
				or not DirAccess.dir_exists_absolute(workspace_root) or link_in_path(workspace_root) or not why.is_empty():
			return {"error": "workspace_root must be an existing absolute directory reached without symlinks (%s)" % why}
		for root in [project] + roots.values():
			if _under(workspace_root, String(root)) or _under(String(root), workspace_root):
				return {"error": "workspace_root %s overlaps %s: workspaces live outside every project and root" % [workspace_root, root]}
	config["workspace_root"] = workspace_root
	var installation_error := manifest_foundry_error(config, MANIFEST_PATH)
	if not installation_error.is_empty():
		return {"error": installation_error}
	config["secret"] = secret
	config["port"] = int(url.trim_prefix("http://127.0.0.1:"))
	config["approver"] = {"client_id": String(config["approver_client_id"]), "secret": approver_secret, "port": config["port"]}
	return config


## A manifest installation (dragon_installation.py) runs Foundry only when its capability is
## PROPOSE_EDITS and its foundry block names this config's executor actor, Hermes profile,
## installation and project. No manifest: the source installation, unchanged.
static func manifest_foundry_error(config: Dictionary, manifest_path: String) -> String:
	if not FileAccess.file_exists(manifest_path):
		return ""
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	if typeof(manifest) != TYPE_DICTIONARY or manifest.get("permissions") != ["PROPOSE_EDITS"] \
			or typeof(manifest.get("foundry")) != TYPE_DICTIONARY or manifest["foundry"].get("enabled") != true:
		return "this installation's dragon.project.json does not grant PROPOSE_EDITS with Foundry enabled"
	var foundry: Dictionary = manifest["foundry"]
	if foundry.get("actor_id") != String(config["executor_actor_id"]) or foundry.get("hermes_profile") != String(config["hermes_profile"]) \
			or manifest.get("installation_id") != String(config["installation_id"]) or manifest.get("project_id") != String(config["project_id"]):
		return "the Foundry config does not match dragon.project.json (executor actor, Hermes profile, installation, project)"
	return ""


## "" when `path` may be exposed inside a Foundry turn, else the reason it may not: never
## "/", $HOME or any ancestor of it, nor a path at, above or inside a DENIED_HOME_PATHS
## entry, except ~/.hermes/hermes-agent (read-only) and ~/.hermes/profiles/<profile> (writable).
static func exposure_error(path: String, home: String, profile: String, writable: bool) -> String:
	var p := path.trim_suffix("/")
	if home.is_empty() or not home.begins_with("/") or p.is_empty() or not p.begins_with("/") or p.contains(".."):
		return "%s is not an absolute path (or HOME is unset)" % path
	if _under(home, p):
		return "%s is / or contains $HOME" % path
	var allowed := home.path_join(".hermes/profiles").path_join(profile) if writable else home.path_join(".hermes/hermes-agent")
	for entry in DENIED_HOME_PATHS:
		var denied := home.path_join(entry)
		if _under(denied, p):
			return "%s contains %s" % [path, denied]
		if _under(p, denied) and not (profile != "" and _under(p, allowed)):
			return "%s is inside %s" % [path, denied]
	return ""


## True when any component of an absolute path is a symlink.
static func link_in_path(path: String) -> bool:
	var current := ""
	for segment in path.trim_prefix("/").split("/"):
		current += "/" + segment
		var parent := DirAccess.open(current.get_base_dir())
		if parent != null and parent.is_link(current):
			return true
	return false


## A project-relative path or prefix: no traversal, no absolute path, no empty or "." segment.
static func safe_relative(path: String) -> bool:
	if path.is_empty() or path.begins_with("/") or path.contains("\\") or path.contains(String.chr(0)):
		return false
	for segment in path.trim_suffix("/").split("/"):
		if segment in ["", ".", ".."]:
			return false
	return true


static func _read_key(path: String) -> PackedByteArray:
	return FileAccess.get_file_as_string(path).strip_edges().hex_decode() if FileAccess.file_exists(path) else PackedByteArray()


static func sha256_text(text: String) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(text.to_utf8_buffer())
	return ctx.finish().hex_encode()


## Same signature as local_signed_transport.py and semantic's EngAInSignedRequest.gd.
static func signed_headers(config: Dictionary, path: String, body: String) -> PackedStringArray:
	var crypto := Crypto.new()
	var timestamp := str(int(Time.get_unix_time_from_system()))
	var nonce := crypto.generate_random_bytes(16).hex_encode()
	var message := "POST\n%s\n%s\n%s\n%s" % [path, timestamp, nonce, sha256_text(body)]
	var signature := crypto.hmac_digest(HashingContext.HASH_SHA256, config["secret"], message.to_utf8_buffer()).hex_encode()
	return PackedStringArray([
		"Content-Type: application/json",
		"X-EngAIn-Client: %s" % config["client_id"],
		"X-EngAIn-Timestamp: %s" % timestamp,
		"X-EngAIn-Nonce: %s" % nonce,
		"X-EngAIn-Signature: %s" % signature,
	])


## Blocking loopback POST. Returns {"status": int, "body": Dictionary}; status 0 = unreachable.
## shortcut: synchronous on the caller's thread (loopback, 5 s cap); move to HTTPRequest if a remote authority is ever allowed.
static func post(config: Dictionary, path: String, payload: Dictionary) -> Dictionary:
	var body := JSON.stringify(payload)
	var client := HTTPClient.new()
	if client.connect_to_host("127.0.0.1", int(config["port"])) != OK:
		return {"status": 0, "body": {"error": "connect failed"}}
	var deadline := Time.get_ticks_msec() + HTTP_TIMEOUT_MSEC
	while client.get_status() in [HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_RESOLVING]:
		client.poll()
		if Time.get_ticks_msec() > deadline:
			return {"status": 0, "body": {"error": "connect timed out"}}
		OS.delay_msec(1)
	if client.get_status() != HTTPClient.STATUS_CONNECTED:
		return {"status": 0, "body": {"error": "authority unreachable"}}
	if client.request(HTTPClient.METHOD_POST, path, signed_headers(config, path, body), body) != OK:
		return {"status": 0, "body": {"error": "request failed"}}
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		if Time.get_ticks_msec() > deadline:
			return {"status": 0, "body": {"error": "request timed out"}}
		OS.delay_msec(1)
	var raw := PackedByteArray()
	while client.get_status() == HTTPClient.STATUS_BODY:
		client.poll()
		raw.append_array(client.read_response_body_chunk())
		if Time.get_ticks_msec() > deadline:
			return {"status": 0, "body": {"error": "response timed out"}}
		OS.delay_msec(1)
	var code := client.get_response_code()
	client.close()
	var parsed: Variant = JSON.parse_string(raw.get_string_from_utf8())
	return {"status": code, "body": parsed if typeof(parsed) == TYPE_DICTIONARY else {}}


static func load_public_key(pem: String) -> CryptoKey:
	var key := CryptoKey.new()
	return key if not pem.is_empty() and key.load_from_string(pem, true) == OK else null


## Checks (1)-(4) of this file's header. Returns {"ok": bool, "reason": String, "fields": Dictionary}.
static func verify_grant(public_key: CryptoKey, signed: Dictionary, config: Dictionary, request_body: String) -> Dictionary:
	if public_key == null:
		return _no("authority public key unavailable")
	var grant_json := String(signed.get("grant_json", ""))
	var signature := Marshalls.base64_to_raw(String(signed.get("grant_signature_b64", "")))
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(grant_json.to_utf8_buffer())
	if grant_json.is_empty() or signature.is_empty() or not Crypto.new().verify(HashingContext.HASH_SHA256, ctx.finish(), signature, public_key):
		return _no("grant signature does not verify under the authority key")
	var parsed: Variant = JSON.parse_string(grant_json)
	if typeof(parsed) != TYPE_DICTIONARY:
		return _no("grant is not a JSON object")
	var fields: Dictionary = parsed
	if fields.get("contract") != GRANT_CONTRACT or fields.get("operation_class") != OPERATION_CLASS:
		return _no("grant contract or operation class is not supported")
	for key in ["installation_id", "project_id", "executor_actor_id"]:
		if String(fields.get(key, "")) != String(config[key]):
			return _no("grant %s does not match this installation" % key)
	if String(fields.get("executor_client_id", "")) != String(config["client_id"]):
		return _no("grant names a different executor client")
	if float(fields.get("expires_at", 0)) <= Time.get_unix_time_from_system():
		return _no("grant expired")
	for path in (fields.get("writable_path_prefixes", []) as Array) + (fields.get("protected_paths", []) as Array):
		if typeof(path) != TYPE_STRING or not safe_relative(path):
			return _no("grant path %s is not a safe project-relative path" % [path])
	for prefix in fields.get("writable_path_prefixes", []):
		if FOUNDRY_CODE_PREFIX.begins_with(String(prefix)) or String(prefix).begins_with(FOUNDRY_CODE_PREFIX):
			return _no("grant would make Foundry's own code (%s) writable" % FOUNDRY_CODE_PREFIX)
	if String(fields.get("body_sha256", "")) != sha256_text(request_body):
		return _no("request bytes differ from the approved proposal")
	if not String(fields.get("workspace_id", "")).is_empty() and String(config.get("workspace_root", "")).is_empty():
		return _no("grant targets a workspace but this dock has no workspace_root")
	return {"ok": true, "reason": "", "fields": fields}


## A promotion grant: signed by EngAIn, for this installation and executor, unexpired, and for
## exactly the manifest digest EngAIn returned when the human approved it in this dock.
static func verify_promotion_grant(public_key: CryptoKey, signed: Dictionary, config: Dictionary, manifest_sha256: String) -> Dictionary:
	if public_key == null:
		return _no("authority public key unavailable")
	var grant_json := String(signed.get("grant_json", ""))
	var signature := Marshalls.base64_to_raw(String(signed.get("grant_signature_b64", "")))
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(grant_json.to_utf8_buffer())
	if grant_json.is_empty() or signature.is_empty() or not Crypto.new().verify(HashingContext.HASH_SHA256, ctx.finish(), signature, public_key):
		return _no("promotion grant signature does not verify under the authority key")
	var parsed: Variant = JSON.parse_string(grant_json)
	if typeof(parsed) != TYPE_DICTIONARY or parsed.get("contract") != PROMOTION_GRANT_CONTRACT:
		return _no("not a promotion grant")
	var fields: Dictionary = parsed
	for key in ["installation_id", "project_id", "executor_actor_id"]:
		if String(fields.get(key, "")) != String(config[key]):
			return _no("promotion grant %s does not match this installation" % key)
	if String(fields.get("executor_client_id", "")) != String(config["client_id"]):
		return _no("promotion grant names a different executor client")
	if float(fields.get("expires_at", 0)) <= Time.get_unix_time_from_system():
		return _no("promotion grant expired")
	if manifest_sha256.is_empty() or String(fields.get("manifest_sha256", "")) != manifest_sha256:
		return _no("promotion grant is not for the manifest approved in this dock")
	return {"ok": true, "reason": "", "fields": fields}


static func _no(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason, "fields": {}}


static func _read_json_dict(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {"_corrupt": true}


static func _write_json_atomic(path: String, data: Dictionary) -> bool:
	var tmp := path + ".writing"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(data))
	f.close()
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path)) == OK


## A corrupt or unreadable burned list is treated as "everything burned" (fail closed).
static func is_burned(grant_id: String) -> bool:
	var data := _read_json_dict(BURNED_PATH)
	if data.has("_corrupt"):
		return true
	return (data.get("burned", []) as Array).has(grant_id)


static func burn(grant_id: String) -> bool:
	var data := _read_json_dict(BURNED_PATH)
	if data.has("_corrupt"):
		return false
	var burned: Array = data.get("burned", [])
	if burned.has(grant_id):
		return false
	burned.append(grant_id)
	return _write_json_atomic(BURNED_PATH, {"burned": burned})


## Optimistic-concurrency digest of every file in a grant's scope (writable prefixes and
## protected paths), from a _capture_tree_fingerprint() result. Identical to EngAIn's
## editor_edit_authority.scope_digest() and dragon_edit_acceptance.scope_digest():
## sha256 of the sorted lines "<sha256>  <path>\n".
static func scope_digest(fingerprint: Dictionary, writable_prefixes: Array, protected_paths: Array) -> String:
	var scope: Array = writable_prefixes + protected_paths
	var paths: Array = []
	for k in fingerprint.keys():
		var path := String(k)
		if scope.any(func(e): return _under(path, String(e))):
			paths.append(path)
	paths.sort()
	var text := ""
	for path in paths:
		text += "%s  %s\n" % [fingerprint[path], path]
	return sha256_text(text)


## sha256 of the JSON array of [path, sha256] pairs sorted by path (whole tree; audit only).
static func tree_digest(fingerprint: Dictionary) -> String:
	var keys := fingerprint.keys()
	keys.sort()
	var pairs: Array = []
	for k in keys:
		pairs.append([String(k), String(fingerprint[k])])
	return sha256_text(JSON.stringify(pairs))


## diff_tree_fingerprints() lines ("created: p" / "modified: p" / "deleted: p") -> [{kind, path}].
static func parse_changes(lines: PackedStringArray) -> Array:
	var out: Array = []
	for line in lines:
		var parts := String(line).split(": ", true, 1)
		if parts.size() == 2:
			out.append({"kind": parts[0], "path": parts[1]})
	return out


static func _under(path: String, entry: String) -> bool:
	return path == entry or path.begins_with(entry if entry.ends_with("/") else entry + "/")


## Every observed change outside project_file_edit.v1 for this grant.
static func scope_violations(changes: Array, fields: Dictionary) -> PackedStringArray:
	var violations: PackedStringArray = []
	for change in changes:
		var path := String(change["path"])
		if change["kind"] == "deleted":
			violations.append("deleted (operation class forbids deletes): " + path)
		elif (fields.get("protected_paths", []) as Array).any(func(p): return _under(path, String(p))):
			violations.append("protected path changed: " + path)
		elif not (fields.get("writable_path_prefixes", []) as Array).any(func(p): return _under(path, String(p))):
			violations.append("outside writable prefixes: " + path)
	return violations


## Sandbox description handed to hermes_bridge.gd for one authorized turn. Both
## transport keys' directories are always masked, so the turn can never sign requests
## (approve, execute or report anything) with the dock's credentials.
static func sandbox_for(fields: Dictionary, config: Dictionary) -> Dictionary:
	var sandbox := _base_sandbox(config)
	sandbox["kind"] = "authorized_edit"
	sandbox["operation_class"] = fields["operation_class"]
	sandbox["writable_path_prefixes"] = fields["writable_path_prefixes"]
	sandbox["protected_paths"] = fields["protected_paths"]
	# Only an isolated workspace may receive editor-executable code (edit_stage.editor_code_reason).
	sandbox["allow_editor_code"] = not String(fields.get("workspace_id", "")).is_empty()
	return sandbox


## Sandbox for a typed SAFE/REVIEW conversation turn: the same masks, profile and network
## rule as an authorized edit, but nothing in the project is writable except .hermes_scratch/.
static func conversation_sandbox(config: Dictionary) -> Dictionary:
	var sandbox := _base_sandbox(config)
	sandbox["kind"] = "conversation"
	sandbox["operation_class"] = "conversation.v1"
	sandbox["writable_path_prefixes"] = []
	sandbox["protected_paths"] = []
	return sandbox


static func _base_sandbox(config: Dictionary) -> Dictionary:
	var masks: Array = (config.get("sandbox_mask_paths", []) as Array).duplicate()
	for key in ["key_file", "approver_key_file"]:
		var key_dir := String(config.get(key, "")).get_base_dir()
		if not key_dir.is_empty() and not masks.has(key_dir):
			masks.append(key_dir)
	return {
		"mask_paths": masks,
		"ro_paths": config.get("sandbox_ro_paths", []),
		"extra_rw_paths": config.get("sandbox_rw_paths", []),
		"hermes_profile": String(config.get("hermes_profile", "")),
		"network_allow": (config.get("network_allow", []) as Array).duplicate(),
		"local_inference": (config.get("local_inference", {}) as Dictionary).duplicate(),
		"development_roots": (config.get("development_roots", {}) as Dictionary).duplicate(),
		"observation_display": String(config.get("observation_display", "auto")),
	}


## Paths hidden from every Foundry turn whatever the config lists, wherever an exposed
## path would otherwise show them: Dragon's Hermes home, the Dragon audit logs, the whole
## Dragon mailbox root, EngAIn's runtime/ (transport secrets, ledgers, session journals,
## mailboxes), and Dragon's session state inside the project.
## Returned as {"dirs": [...], "project_files": [...], "project_dirs": [...]}.
static func required_masks(home: String, mailbox_root: String, engain_root: String = "") -> Dictionary:
	var dirs: Array = [home.path_join(".hermes"), home.path_join(".local/state/engain")]
	for extra in [mailbox_root, engain_root.path_join("runtime") if not engain_root.is_empty() else ""]:
		if not extra.is_empty():
			dirs.append(extra)
	return {"dirs": dirs,
		"project_files": [".godot/dragon_session_binding.json", ".godot/engain_hermes_session.json"],
		"project_dirs": [".godot/engain_hermes_replay", ".engain/dragon"]}


## bwrap argv (without the Hermes command). The turn's root is empty; mounted in order:
##   SYSTEM_RO_PATHS read-only; private /dev, /proc and empty /tmp (the query file is read
##   by the outer shell before bwrap starts); the project and development roots read-only;
##   ro_paths read-only (Hermes); masks (required + mask_paths + both key directories) over
##   anything exposed; .hermes_scratch/ writable; each staged grant prefix (stage_binds,
##   edit_stage.gd) writable over its live location; protected paths read-only on top;
##   extra_rw_paths writable (Foundry's own Hermes profile). Nothing else of the host is
##   visible: no $HOME beyond those paths, no other /mnt or /home content.
## Every turn also runs with no network namespace of its own (--unshare-net: only an empty
## loopback; the egress proxy is the sole way out), its own PID namespace (it cannot see or
## signal Dragon's processes), a new session, and a cleared environment (no inherited
## secrets); HOME and PATH are set explicitly. Returns [] when HOME is unset or any exposed
## path fails exposure_error(): the caller refuses the turn.
static func sandbox_argv(bwrap_path: String, sandbox: Dictionary, project_root: String) -> PackedStringArray:
	var home := OS.get_environment("HOME")
	var profile := String(sandbox.get("hermes_profile", ""))
	var roots: Array = [project_root.trim_suffix("/")] + (sandbox.get("development_roots", {}) as Dictionary).values()
	var ro: Array = sandbox.get("ro_paths", [])
	var rw: Array = sandbox.get("extra_rw_paths", [])
	for path in roots + ro + rw:
		if not exposure_error(String(path), home, profile, rw.has(path)).is_empty():
			return PackedStringArray()
	var argv := PackedStringArray([bwrap_path, "--die-with-parent", "--new-session", "--unshare-net", "--unshare-pid",
		"--unshare-ipc"])
	for system_path in SYSTEM_RO_PATHS:
		var parent := DirAccess.open(String(system_path).get_base_dir())
		if parent != null and parent.is_link(system_path):
			argv.append_array(["--symlink", parent.read_link(system_path), system_path])
		elif FileAccess.file_exists(system_path) or DirAccess.dir_exists_absolute(system_path):
			argv.append_array(["--ro-bind", system_path, system_path])
	argv.append_array(["--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp",
		"--clearenv", "--setenv", "HOME", home, "--setenv", "PATH", "/usr/local/bin:/usr/bin:/bin:" + home.path_join(".local/bin"),
		"--setenv", "LANG", "C.UTF-8", "--setenv", "XDG_CACHE_HOME", "/tmp/xdg-cache", "--setenv", "XDG_STATE_HOME", "/tmp/xdg-state",
		"--setenv", "PYTHONDONTWRITEBYTECODE", "1"])
	var exposed: Array = []
	for path in roots + ro:
		if FileAccess.file_exists(String(path)) or DirAccess.dir_exists_absolute(String(path)):
			argv.append_array(["--ro-bind", String(path), String(path)])
			exposed.append(String(path))
	var required := required_masks(home, String(sandbox.get("mailbox_root", "")),
		String((sandbox.get("development_roots", {}) as Dictionary).get("engain", "")))
	for masked in (required["dirs"] as Array) + (sandbox.get("mask_paths", []) as Array):
		if DirAccess.dir_exists_absolute(String(masked)) and exposed.any(func(e): return _under(String(masked), String(e))):
			argv.append_array(["--tmpfs", String(masked)])
	for rel in required["project_files"]:
		if FileAccess.file_exists(project_root.path_join(rel)):
			argv.append_array(["--ro-bind", "/dev/null", project_root.path_join(rel)])
	for rel in required["project_dirs"]:
		if DirAccess.dir_exists_absolute(project_root.path_join(rel)):
			argv.append_array(["--tmpfs", project_root.path_join(rel)])
	var scratch := project_root.path_join(SCRATCH_DIR_NAME)
	if DirAccess.dir_exists_absolute(scratch):
		argv.append_array(["--bind", scratch, scratch])
	var stage_binds: Dictionary = sandbox.get("stage_binds", {})
	for live in stage_binds.keys():
		argv.append_array(["--bind", String(stage_binds[live]), String(live)])
	for protected in sandbox.get("protected_paths", []):
		var p := project_root.path_join(String(protected).trim_suffix("/"))
		if FileAccess.file_exists(p) or DirAccess.dir_exists_absolute(p):
			argv.append_array(["--ro-bind", p, p])
	for extra in rw:
		if DirAccess.dir_exists_absolute(String(extra)):
			argv.append_array(["--bind", String(extra), String(extra)])
	argv.append_array(["--chdir", project_root, "--"])
	return argv


## Told to Foundry on every turn: what it may read, where proposals go, what only a grant writes.
static func workspace_note(sandbox: Dictionary, project_root: String) -> String:
	var roots := [String(sandbox.get("target_label", "semantic (this Godot project)")) + "=" + project_root]
	var dev: Dictionary = sandbox.get("development_roots", {})
	for name in dev.keys():
		roots.append("%s=%s" % [name, dev[name]])
	return ("[Development workspace — read-only] %s. You may read any of these roots (EngAIn's runtime/ state is hidden). "
		+ "To propose a change to any root, write it under %s/ naming the root, the exact files, the scope and the intended "
		+ "effect. Only an EngAIn-authorized edit can write, and only inside its granted project paths.") % ["; ".join(roots),
		SCRATCH_DIR_NAME]


static func find_bwrap() -> String:
	for candidate in ["/usr/bin/bwrap", "/usr/local/bin/bwrap", "/bin/bwrap"]:
		if FileAccess.file_exists(candidate):
			return candidate
	return ""


static func scope_note(sandbox: Dictionary) -> String:
	return ("[EngAIn authorization scope — enforced by the filesystem sandbox] operation_class=%s. "
		+ "You may create or modify files only under: %s. Read-only (protected): %s. Deleting files is not permitted. "
		+ "Writes anywhere else fail.") % [sandbox["operation_class"], ", ".join(sandbox["writable_path_prefixes"]),
		", ".join(sandbox["protected_paths"]) if not (sandbox["protected_paths"] as Array).is_empty() else "(none)"]


## The single "Revert Last Edit" opportunity, persisted so it survives an editor restart.
static func load_revert_slot() -> Dictionary:
	var data := _read_json_dict(REVERT_SLOT_PATH)
	return {} if data.has("_corrupt") else data


static func save_revert_slot(slot: Dictionary) -> bool:
	return _write_json_atomic(REVERT_SLOT_PATH, slot)

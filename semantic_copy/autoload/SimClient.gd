extends Node

signal sim_response(kind: String, payload: Dictionary)
signal sim_failed(kind: String, detail: String, status_code: int)
signal scene_load_response(request_token: int, payload: Dictionary)
signal scene_load_failed(request_token: int, detail: String, status_code: int)
signal presentation_observation_reported(status_code: int, response: Dictionary)

const SignedRequest = preload("res://scripts/EngAInSignedRequest.gd")
const OBSERVATION_PATH := "/presentation/observation"

enum SceneLoadDispatch { DISPATCHED, LOCALLY_REJECTED, HTTP_SLOT_OCCUPIED }

@export var sim_base: String = "http://127.0.0.1:8790"  # default: isolated acceptance runtime; ENGAIN_RUNTIME_BASE overrides (real engine 8080)
const ACTIVATE_PATH := "/scene/activate"

var _http: HTTPRequest
var _kind: String = ""
var _in_flight: bool = false
var _scene_load_request_token: int = -1
var _scene_load_cancelled: bool = false
# One scene load waiting behind a background request (snapshot / embodiment poll) on the single HTTP slot.
# Sent as soon as that request completes; background polls are skipped while it waits.
var _queued_scene_load: Dictionary = {}

# Signed presentation testimony to the runtime (EngAIn `observe` role). Its own
# HTTPRequest, so it never competes with scene loads or snapshot polls; reports
# are coalesced to the latest and sent in order with an increasing report_seq.
var _observer_credential: Dictionary = {}
var _observation_http: HTTPRequest
var _observation_in_flight: bool = false
var _pending_observation: Dictionary = {}
var _report_seq: int = 0
var _loader_credential: Dictionary = {}
# Real engine (repo 8080): signed /scene/activate with an `activate` binding. When this credential is
# present it replaces the D18 /scene/load loader. _scene_stamp is the last activation stamp observed.
var _activator_credential: Dictionary = {}
var _scene_stamp: Variant = null
var _pending_activation: Dictionary = {}

func _ready() -> void:
	# Optional launch-process configuration; never persisted as project identity.
	# D18: scene loads are signed with a launch-provided loader credential; EngAIn's
	# client policy, not this process, decides the actor and tier.
	_loader_credential = SignedRequest.load_credential("ENGAIN_SCENE_LOADER_CLIENT_ID", "ENGAIN_SCENE_LOADER_KEY_FILE")
	_activator_credential = SignedRequest.load_credential("ENGAIN_ACTIVATOR_CLIENT_ID", "ENGAIN_ACTIVATOR_KEY_FILE")
	var base_override := OS.get_environment("ENGAIN_RUNTIME_BASE").strip_edges()
	if not base_override.is_empty():
		sim_base = base_override.rstrip("/")
	_http = HTTPRequest.new()
	add_child(_http)
	_http.request_completed.connect(_on_done)
	# Launch-process configuration only; without it no report is sent and EngAIn
	# refuses live application for lack of testimony.
	_observer_credential = SignedRequest.load_credential("ENGAIN_OBSERVER_CLIENT_ID", "ENGAIN_OBSERVER_KEY_FILE")
	_observation_http = HTTPRequest.new()
	add_child(_observation_http)
	_observation_http.request_completed.connect(_on_observation_done)


## Loader credentials rotate whenever the runtime restarts, like the observer's.
func reload_loader_credential() -> void:
	_loader_credential = SignedRequest.load_credential("ENGAIN_SCENE_LOADER_CLIENT_ID", "ENGAIN_SCENE_LOADER_KEY_FILE")
	_activator_credential = SignedRequest.load_credential("ENGAIN_ACTIVATOR_CLIENT_ID", "ENGAIN_ACTIVATOR_KEY_FILE")
	_scene_stamp = null  # a restarted runtime issues new stamps


## EngAIn stamp {runtime_instance_id, load_seq, scene_id}; Godot parses load_seq as float, EngAIn wants an int.
static func _normalize_stamp(stamp: Variant) -> Variant:
	if not stamp is Dictionary:
		return null
	var seq: Variant = stamp.get("load_seq")
	if not (seq is int or (seq is float and seq == floorf(seq))):
		return stamp  # malformed: pass through so EngAIn refuses it visibly
	return {"runtime_instance_id": str(stamp.get("runtime_instance_id")), "load_seq": int(seq),
		"scene_id": str(stamp.get("scene_id"))}


## Credentials rotate whenever the runtime restarts; reload after the launch channel delivers new ones.
func reload_observer_credential() -> void:
	_observer_credential = SignedRequest.load_credential("ENGAIN_OBSERVER_CLIENT_ID", "ENGAIN_OBSERVER_KEY_FILE")


## Report what this Godot process is presenting. Testimony only: it authorizes nothing.
## Returns false when no observer credential is configured or no load was received.
func report_presentation_observation(observed_load: Dictionary, main_instance_id: int, local_generation: int, presentation_active: bool) -> bool:
	if _observer_credential.is_empty() or observed_load.is_empty():
		return false
	_pending_observation = {
		"observed_load": observed_load.duplicate(true),
		"main_instance_id": main_instance_id,
		"local_generation": local_generation,
		"presentation_active": presentation_active,
	}
	if not _observation_in_flight:
		_send_pending_observation()
	return true


## True while a report is queued or in flight (EngAIn may not have the latest testimony yet).
func has_unsettled_observation_report() -> bool:
	return _observation_in_flight or not _pending_observation.is_empty()


func _send_pending_observation() -> void:
	var report := _pending_observation
	_pending_observation = {}
	_report_seq += 1
	report["report_seq"] = _report_seq
	var body := JSON.stringify(report)
	var headers := SignedRequest.headers(_observer_credential, "POST", OBSERVATION_PATH, body)
	var err := _observation_http.request(sim_base + OBSERVATION_PATH, headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		presentation_observation_reported.emit(-1, {"errors": ["HTTPRequest start failed: %s" % err]})
		return
	_observation_in_flight = true


func _on_observation_done(_result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_observation_in_flight = false
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if response_code != 200:
		print("[SimClient][OBSERVATION] runtime refused testimony code=", response_code, " body=", body.get_string_from_utf8().left(400))
	if not _pending_observation.is_empty():
		_send_pending_observation()
	presentation_observation_reported.emit(response_code, parsed if parsed is Dictionary else {})

func load_scene_doc(scene_doc: Dictionary, request_token: int = -1) -> SceneLoadDispatch:
	if not _activator_credential.is_empty():
		var activation := {"scene": scene_doc.duplicate(true), "expected_scene_activation": _scene_stamp}
		_pending_activation = {"request": activation, "retried": _scene_stamp != null}
		print("[SimClient] scene/activate scene_id=", scene_doc.get("scene_id", "<missing>"), " expected=", _scene_stamp)
		return _post_json("scene/load", ACTIVATE_PATH, activation, request_token)
	if _loader_credential.is_empty():
		_emit_failure("scene/load", "Scene load blocked: no scene-loader credential (ENGAIN_SCENE_LOADER_CLIENT_ID / ENGAIN_SCENE_LOADER_KEY_FILE).", -1, request_token)
		return SceneLoadDispatch.LOCALLY_REJECTED

	var payload := scene_doc.duplicate(true)
	var request: Dictionary = {
		"scene": payload,
		"reality_mode": "DRAFT",
		"source_system": "godot_semantic_runtime"
	}

	var entities_v: Variant = payload.get("entities", [])
	var segments_v: Variant = payload.get("segments", [])
	var entities_count: int = 0
	var segments_count: int = 0
	if typeof(entities_v) == TYPE_ARRAY:
		entities_count = (entities_v as Array).size()
	elif typeof(entities_v) == TYPE_DICTIONARY:
		entities_count = (entities_v as Dictionary).size()
	if typeof(segments_v) == TYPE_ARRAY:
		segments_count = (segments_v as Array).size()
	elif typeof(segments_v) == TYPE_DICTIONARY:
		segments_count = (segments_v as Dictionary).size()
	print("[TRACE_SCENE030][SIMCLIENT_REQUEST] kind=scene/load payload.scene_id=", payload.get("scene_id", "<missing>"), " payload.@id=", payload.get("@id", "<missing>"), " source_path=", payload.get("source_path", "<missing>"), " entities=", entities_count, " segments=", segments_count)

	return _post_json("scene/load", "/scene/load", request, request_token)

func cancel_scene_load(request_token: int) -> void:
	# Keep the occupied transport until completion; discard its cancelled receipt.
	if _in_flight and _kind == "scene/load" and request_token == _scene_load_request_token:
		_scene_load_cancelled = true
	if _queued_scene_load.get("token", -2) == request_token:
		_queued_scene_load = {}


func command(text: String) -> void:
	_post_json("command", "/command", {"text": text})

func snapshot() -> void:
	_do_http_get("snapshot", "/snapshot")

func fetch_pending_embodiment_contract() -> void:
	## Fetch pending embodiment contract from runtime.
	_do_http_get("embodiment_contract", "/embodiment/pending")

func _post_json(kind: String, path: String, payload: Dictionary, request_token: int = -1) -> SceneLoadDispatch:
	if _in_flight and kind == "scene/load" and _kind != "scene/load" and _queued_scene_load.is_empty():
		# A scene load never loses to a background poll: wait for the slot instead of dropping the transition.
		_queued_scene_load = {"path": path, "payload": payload, "token": request_token}
		print("[SimClient] scene load queued behind in_flight=", _kind)
		return SceneLoadDispatch.DISPATCHED
	if _in_flight:
		push_warning("[SimClient][COLLISION] in_flight=%s blocked=%s path=%s" % [_kind, kind, path])
		return SceneLoadDispatch.HTTP_SLOT_OCCUPIED

	_in_flight = true
	_kind = kind
	_scene_load_request_token = request_token
	_scene_load_cancelled = false

	var url: String = "%s%s" % [sim_base, path]
	var body: String = JSON.stringify(payload)
	var headers: PackedStringArray = PackedStringArray(["Content-Type: application/json"])
	if kind == "scene/load":
		var credential := _activator_credential if path == ACTIVATE_PATH else _loader_credential
		headers = SignedRequest.headers(credential, "POST", path, body)
	var err: int = _http.request(url, headers, HTTPClient.METHOD_POST, body)

	if err != OK:
		_in_flight = false
		_kind = ""
		_scene_load_request_token = -1
		_emit_failure(kind, "HTTPRequest start failed: %s" % str(err), -1, request_token)
		return SceneLoadDispatch.LOCALLY_REJECTED
	return SceneLoadDispatch.DISPATCHED

func _emit_failure(kind: String, detail: String, status_code: int, request_token: int = -1) -> void:
	if kind == "scene/load":
		scene_load_failed.emit(request_token, detail, status_code)
	sim_failed.emit(kind, detail, status_code)

func _do_http_get(kind: String, path: String) -> void:
	if not _queued_scene_load.is_empty():
		return  # the waiting scene load goes first; polls repeat on their own
	if _in_flight:
		push_warning("[SimClient][COLLISION] in_flight=%s blocked=%s path=%s" % [_kind, kind, path])
		return

	_in_flight = true
	_kind = kind

	var url: String = "%s%s" % [sim_base, path]
	var err: int = _http.request(url)

	if err != OK:
		_in_flight = false
		_kind = ""
		sim_failed.emit(kind, "HTTPRequest start failed: %s" % str(err), -1)

func _on_done(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	var kind: String = _kind
	var request_token: int = _scene_load_request_token
	var was_cancelled: bool = _scene_load_cancelled
	_kind = ""
	_in_flight = false
	_scene_load_request_token = -1
	_scene_load_cancelled = false
	if not _queued_scene_load.is_empty():
		_send_queued_scene_load.call_deferred()
	if was_cancelled:
		return

	var raw: String = body.get_string_from_utf8()
	if result != HTTPRequest.RESULT_SUCCESS:
		_emit_failure(kind, "HTTP transport failed: %s" % str(result), response_code, request_token)
		return

	if kind == "scene/load" and response_code == 409 and _retry_stale_activation(raw, request_token):
		return
	if kind == "scene/load":
		_pending_activation = {}
	if response_code < 200 or response_code >= 300:
		_emit_failure(kind, raw.left(4000), response_code, request_token)
		return

	var parsed: Variant = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		_emit_failure(kind, "Invalid JSON response", response_code, request_token)
		return

	var data: Dictionary = parsed as Dictionary
	if kind == "snapshot":
		var snap_v: Variant = data.get("payload", data)
		if snap_v is Dictionary and (snap_v as Dictionary).has("scene_activation"):
			_scene_stamp = _normalize_stamp((snap_v as Dictionary).get("scene_activation"))
	if kind == "scene/load":
		if data.has("scene_activation"):
			_scene_stamp = _normalize_stamp(data.get("scene_activation"))
		var inner_v: Variant = data.get("payload", data)
		var inner: Dictionary = data
		if typeof(inner_v) == TYPE_DICTIONARY:
			inner = inner_v as Dictionary
		if typeof(inner.get("scene_id")) != TYPE_STRING or inner.get("status") != "loaded":
			_emit_failure(kind, "Invalid scene-load acknowledgement", response_code, request_token)
			return
		print("[TRACE_SCENE030][SIMCLIENT_RESPONSE] kind=", kind, " http_code=", response_code, " response.scene_id=", inner.get("scene_id", data.get("scene_id", "<missing>")), " status=", inner.get("status", data.get("status", "<missing>")), " action=", inner.get("action", data.get("action", "<missing>")))
		scene_load_response.emit(request_token, data)
	sim_response.emit(kind, data)


## A client that has not yet observed any stamp (fresh boot against a runtime that already holds a scene)
## adopts the active stamp from the 409 and retries once: the same as peeking /snapshot first.
## A client that did observe a stamp and is stale gets the conflict, so a newer load is never overwritten blindly.
func _retry_stale_activation(raw: String, request_token: int) -> bool:
	if _pending_activation.is_empty() or _pending_activation.get("retried", true):
		return false
	var parsed: Variant = JSON.parse_string(raw)
	if not parsed is Dictionary or (parsed as Dictionary).get("error") != "scene_activation_conflict":
		return false
	var request: Dictionary = _pending_activation["request"]
	request["expected_scene_activation"] = _normalize_stamp((parsed as Dictionary).get("active_scene_activation"))
	_pending_activation["retried"] = true
	print("[SimClient] scene/activate first-observation retry expected=", request["expected_scene_activation"])
	_post_json("scene/load", ACTIVATE_PATH, request, request_token)  # reports its own start failure
	return true


func _send_queued_scene_load() -> void:
	if _queued_scene_load.is_empty() or _in_flight:
		return  # cancelled, or something took the slot first: _on_done will try again
	var q := _queued_scene_load
	_queued_scene_load = {}
	_post_json("scene/load", q["path"], q["payload"], q["token"])  # reports its own start failure

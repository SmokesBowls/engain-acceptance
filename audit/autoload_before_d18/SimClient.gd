extends Node

signal sim_response(kind: String, payload: Dictionary)
signal sim_failed(kind: String, detail: String, status_code: int)
signal scene_load_response(request_token: int, payload: Dictionary)
signal scene_load_failed(request_token: int, detail: String, status_code: int)
signal presentation_observation_reported(status_code: int, response: Dictionary)

const SignedRequest = preload("res://scripts/EngAInSignedRequest.gd")
const OBSERVATION_PATH := "/presentation/observation"

enum SceneLoadDispatch { DISPATCHED, LOCALLY_REJECTED, HTTP_SLOT_OCCUPIED }

@export var sim_base: String = "http://127.0.0.1:8790"  # acceptance copy: isolated runtime, never production 8080
@export var scene_load_operator_id: String = ""

var _http: HTTPRequest
var _kind: String = ""
var _in_flight: bool = false
var _scene_load_request_token: int = -1
var _scene_load_cancelled: bool = false

# Signed presentation testimony to the runtime (EngAIn `observe` role). Its own
# HTTPRequest, so it never competes with scene loads or snapshot polls; reports
# are coalesced to the latest and sent in order with an increasing report_seq.
var _observer_credential: Dictionary = {}
var _observation_http: HTTPRequest
var _observation_in_flight: bool = false
var _pending_observation: Dictionary = {}
var _report_seq: int = 0

func _ready() -> void:
	# Optional launch-process configuration; never persisted as project identity.
	if scene_load_operator_id.strip_edges().is_empty():
		scene_load_operator_id = OS.get_environment("ENGAIN_OPERATOR_ID").strip_edges()
	_http = HTTPRequest.new()
	add_child(_http)
	_http.request_completed.connect(_on_done)
	# Launch-process configuration only; without it no report is sent and EngAIn
	# refuses live application for lack of testimony.
	_observer_credential = SignedRequest.load_credential("ENGAIN_OBSERVER_CLIENT_ID", "ENGAIN_OBSERVER_KEY_FILE")
	_observation_http = HTTPRequest.new()
	add_child(_observation_http)
	_observation_http.request_completed.connect(_on_observation_done)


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
	var operator_id := scene_load_operator_id.strip_edges()
	if operator_id.is_empty():
		_emit_failure("scene/load", "Scene load blocked: an explicitly approved operator identifier is required.", -1, request_token)
		return SceneLoadDispatch.LOCALLY_REJECTED

	var payload := scene_doc.duplicate(true)
	var request: Dictionary = {
		"scene": payload,
		"reality_mode": "DRAFT",
		"actor_authority_tier": 2,
		"actor_id": operator_id,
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


func command(text: String) -> void:
	_post_json("command", "/command", {"text": text})

func snapshot() -> void:
	_do_http_get("snapshot", "/snapshot")

func fetch_pending_embodiment_contract() -> void:
	## Fetch pending embodiment contract from runtime.
	_do_http_get("embodiment_contract", "/embodiment/pending")

func _post_json(kind: String, path: String, payload: Dictionary, request_token: int = -1) -> SceneLoadDispatch:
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
	if was_cancelled:
		return

	var raw: String = body.get_string_from_utf8()
	if result != HTTPRequest.RESULT_SUCCESS:
		_emit_failure(kind, "HTTP transport failed: %s" % str(result), response_code, request_token)
		return

	if response_code < 200 or response_code >= 300:
		_emit_failure(kind, raw.left(4000), response_code, request_token)
		return

	var parsed: Variant = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		_emit_failure(kind, "Invalid JSON response", response_code, request_token)
		return

	var data: Dictionary = parsed as Dictionary
	if kind == "scene/load":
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

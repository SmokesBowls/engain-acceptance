extends Node

## Real-project integration test for the live Trixel application path.
##
## Driven by EngAIn tier1/engainos/tests/test_trixel32d_semantic_integration.py,
## which runs an isolated real 8080 runtime handler (with the signed
## presentation-observation intake), a real 8765 scene server with a composed
## live authority, and a small control server for builds and restarts, all on
## OS-chosen ports with disposable data.
##
## The real Mainline.tscn is instantiated, and scenes are selected through
## Main._on_scene_selected. Only the registry entry pointing at a disposable
## scene file is injected. SimClient reports signed observations and
## SceneClient consumes; Main applies only through apply_live.

const SignedRequest = preload("res://scripts/EngAInSignedRequest.gd")
const PARENT_KIND := "RUNTIME_CONTAINER"
const PARENT_ID := "container-terrain-live"
const SCENE_A := "scene.901_trixel_live_primary"
const SCENE_B := "scene.902_trixel_live_other"

var _failures := 0
var _tests := 0
var _control := ""
var _main: Node = null
var _container: Node3D = null
var _topology := 0
var _applied_decisions: Array = []


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var url_8080 := OS.get_environment("TRIXEL32D_IT_8080")
	var url_8765 := OS.get_environment("TRIXEL32D_IT_8765")
	_control = OS.get_environment("TRIXEL32D_IT_CONTROL")
	if url_8080.is_empty() or url_8765.is_empty() or _control.is_empty():
		print("TRIXEL32D_SEMANTIC_INTEGRATION requires the EngAIn harness; not run")
		get_tree().quit(2)
		return
	SimClient.sim_base = url_8080
	SceneClient.api_base = url_8765
	VaultClient.runtime_base = url_8080

	_main = load("res://Mainline.tscn").instantiate()
	add_child(_main)
	await get_tree().process_frame
	_mount_container()

	await _test_valid_authorization_applies_to_its_scene_load()
	await _test_same_scene_reload_releases_nodes_and_refuses_old_authorizations()
	await _test_grant_presented_after_a_load_change_is_refused()
	await _test_different_scene_refuses_the_authorization()
	await _test_second_use_and_request_replay_are_refused()
	await _test_delayed_and_stale_observations_are_refused()
	await _test_8765_restart_invalidates_pending_authorizations()
	await _test_8080_restart_invalidates_the_old_load()
	await _test_scene_unload_frees_presentation_nodes()

	for decision in _applied_decisions:
		print("TRIXEL32D_SEMANTIC_APPLIED_DECISION=%s" % decision)
	print("TRIXEL32D_SEMANTIC_INTEGRATION_TEST_COUNT=%d" % _tests)
	print("TRIXEL32D_SEMANTIC_INTEGRATION_FAILURE_COUNT=%d" % _failures)
	print("TRIXEL32D_SEMANTIC_INTEGRATION_ALL_TESTS=%s" % ("true" if _failures == 0 else "false"))
	get_tree().quit(0 if _failures == 0 else 1)


# ── Scenarios ────────────────────────────────────────────────────────

func _test_valid_authorization_applies_to_its_scene_load() -> void:
	var load := await _select(SCENE_A)
	_check("01a_SCENE_ACTIVE_AND_REPORTED", not load.is_empty(), _main.read_presentation_observation())
	var report := await _apply(await _build("slot-a1"))
	_check("01b_VALID_AUTHORIZATION_APPLIES", report.get("result") == "APPLIED", report)
	var nodes := _container.get_children()
	_check("01c_ONE_NODE_UNDER_DECLARED_PARENT", nodes.size() == 1 and nodes[0] is MeshInstance3D, nodes)
	_check("01d_NODE_BOUND_TO_ACCEPTED_LOAD", nodes.size() == 1
		and int(nodes[0].get_meta("trixel32d_scene_bound_load")["load_seq"]) == int(load["load_seq"]), load)


func _test_same_scene_reload_releases_nodes_and_refuses_old_authorizations() -> void:
	var pending := await _build("slot-a2")
	var before := _container.get_child_count()
	await _select(SCENE_A)
	await get_tree().process_frame
	_check("02a_RELOAD_RELEASES_SCENE_BOUND_NODES", before == 1 and _container.get_child_count() == 0,
		{"before": before, "after": _container.get_child_count()})
	var report := await _apply(pending)
	_check("02b_PRE_RELOAD_AUTHORIZATION_REFUSED", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("different scene activation"), report)


func _test_grant_presented_after_a_load_change_is_refused() -> void:
	var built := await _build("slot-a3")
	var testimony := _testimony()
	for key in ["decision_id", "apply_id", "artifact_sha256"]:
		testimony[key] = built[key]
	var consumed: Dictionary = await SceneClient.consume_trixel32d_authorization(testimony)
	_check("03a_GRANT_OBTAINED", consumed.get("code") == 200, consumed)
	await _select(SCENE_A)                                    # the load changes before the grant is used
	var observation: Dictionary = _main.read_presentation_observation()
	var report: Dictionary = _main._trixel32d_executor_or_null().apply_live(
		built["authorization_path"], consumed["body"].get("grant_json", ""), consumed["body"].get("grant_signature_b64", ""),
		built["payload_path"], _main._trixel32d_parent_nodes, _main._accepted_scene_load,
		{"main_instance_id": _main.get_instance_id(), "local_generation": observation["local_generation"]})["report"]
	_check("03b_STALE_GRANT_REFUSED_AT_APPLY", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("not the load this grant"), report)
	_check("03c_NOTHING_ATTACHED", _container.get_child_count() == 0, _container.get_children())


func _test_different_scene_refuses_the_authorization() -> void:
	var built := await _build("slot-a4")
	await _select(SCENE_B)
	var report := await _apply(built)
	_check("04_OTHER_SCENE_REFUSES_AUTHORIZATION", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("different scene activation"), report)


func _test_second_use_and_request_replay_are_refused() -> void:
	var built := await _build("slot-a1")
	var first := await _apply(built)
	_check("05a_FIRST_USE_APPLIES", first.get("result") == "APPLIED", first)
	var again := await _apply(built)
	_check("05b_SECOND_USE_REFUSED", again.get("result") == "REJECTED"
		and String(again.get("first_blocking_error")).contains("already consumed"), again)
	# A byte-identical signed consume request replayed: refused by the transport.
	var body := _testimony()
	for key in ["decision_id", "apply_id", "artifact_sha256"]:
		body[key] = built[key]
	var raw := JSON.stringify(body)
	var credential := SignedRequest.load_credential("ENGAIN_EXECUTOR_CLIENT_ID", "ENGAIN_EXECUTOR_KEY_FILE")
	var headers := SignedRequest.headers(credential, "POST", "/trixel32d/consume", raw)
	var once := await _raw_post(SceneClient.api_base + "/trixel32d/consume", raw, headers)
	var twice := await _raw_post(SceneClient.api_base + "/trixel32d/consume", raw, headers)
	_check("05c_REPLAYED_REQUEST_REFUSED", once["code"] == 403 and twice["code"] == 401
		and _error(twice).contains("already used"), {"once": once, "twice": twice})


func _test_delayed_and_stale_observations_are_refused() -> void:
	var load: Dictionary = _main._accepted_scene_load
	var credential := SignedRequest.load_credential("ENGAIN_OBSERVER_CLIENT_ID", "ENGAIN_OBSERVER_KEY_FILE")
	var delayed := JSON.stringify({"observed_load": load, "main_instance_id": _main.get_instance_id(),
		"local_generation": _main._presentation_local_generation, "presentation_active": true, "report_seq": 1})
	var late := await _raw_post(SimClient.sim_base + "/presentation/observation", delayed,
		SignedRequest.headers(credential, "POST", "/presentation/observation", delayed))
	_check("06a_DELAYED_REPORT_REFUSED", late["code"] == 409 and _error(late).contains("out of order"), late)
	var old_load := load.duplicate(true)
	old_load["load_seq"] = int(old_load["load_seq"]) - 1
	var stale := JSON.stringify({"observed_load": old_load, "main_instance_id": _main.get_instance_id(),
		"local_generation": _main._presentation_local_generation, "presentation_active": true, "report_seq": 100000})
	var refused := await _raw_post(SimClient.sim_base + "/presentation/observation", stale,
		SignedRequest.headers(credential, "POST", "/presentation/observation", stale))
	_check("06b_SUPERSEDED_LOAD_REPORT_REFUSED", refused["code"] == 409, refused)

	# The presentation changes after issuance: the authorization no longer matches Godot's testimony.
	var built := await _build("slot-a2")
	_main._presentation_local_generation += 1
	_main._emit_presentation_observation_changed()
	var report := await _apply(built)
	_check("06c_STALE_OBSERVATION_AUTHORIZATION_REFUSED", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("different Semantic observation"), report)


func _test_8765_restart_invalidates_pending_authorizations() -> void:
	var pending := await _build("slot-a3")
	await _control_post("/test/restart_8765", {})
	_main.reload_trixel32d_credentials()
	var report := await _apply(pending)
	_check("07a_PRE_RESTART_AUTHORIZATION_REFUSED", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("different runtime session"), report)
	await _control_post("/test/declare", {})
	var fresh := await _apply(await _build("slot-a5"))
	_check("07b_POST_RESTART_AUTHORIZATION_APPLIES", fresh.get("result") == "APPLIED", fresh)


func _test_8080_restart_invalidates_the_old_load() -> void:
	var pending := await _build("slot-a6")
	var old_load: Dictionary = _main._accepted_scene_load.duplicate(true)
	await _control_post("/test/restart_8080", {})
	SimClient.reload_observer_credential()
	var credential := SignedRequest.load_credential("ENGAIN_OBSERVER_CLIENT_ID", "ENGAIN_OBSERVER_KEY_FILE")
	var raw := JSON.stringify({"observed_load": old_load, "main_instance_id": _main.get_instance_id(),
		"local_generation": _main._presentation_local_generation, "presentation_active": true, "report_seq": 1})
	var refused := await _raw_post(SimClient.sim_base + "/presentation/observation", raw,
		SignedRequest.headers(credential, "POST", "/presentation/observation", raw))
	_check("08a_REPORT_FOR_PREVIOUS_RUNTIME_REFUSED", refused["code"] == 409, refused)
	var load := await _select(SCENE_A)
	_check("08b_NEW_RUNTIME_INSTANCE_ACCEPTED", not load.is_empty()
		and load["runtime_instance_id"] != old_load["runtime_instance_id"], {"old": old_load, "new": load})
	var report := await _apply(pending)
	_check("08c_PRE_RESTART_AUTHORIZATION_REFUSED", report.get("result") == "REJECTED"
		and String(report.get("first_blocking_error")).contains("different scene activation"), report)
	var fresh := await _apply(await _build("slot-a1"))
	_check("08d_POST_RESTART_AUTHORIZATION_APPLIES", fresh.get("result") == "APPLIED", fresh)


func _test_scene_unload_frees_presentation_nodes() -> void:
	var applied := _container.get_children()
	_check("09a_PRESENTATION_NODE_PRESENT", applied.size() == 1, applied)
	_main.queue_free()                                        # scene unload
	await get_tree().process_frame
	await get_tree().process_frame
	_check("09b_UNLOAD_FREES_SCENE_BOUND_NODES", applied.size() == 1 and not is_instance_valid(applied[0]), applied)


# ── Helpers ──────────────────────────────────────────────────────────

func _mount_container() -> void:
	_container = Node3D.new()
	_container.name = PARENT_ID
	_main.get_node("World").add_child(_container)
	_main.register_trixel32d_parent(PARENT_KIND, PARENT_ID, _container)


## Select through Main's real entrypoint; wait for active presentation and a retained report.
func _select(scene_id: String) -> Dictionary:
	var path := "user://trixel32d_it_%s.json" % scene_id
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify({"scene_id": scene_id, "@id": scene_id, "entities": [],
		"segments": [{"text": "Trixel live integration."}]}))
	file.close()
	_main._scene_registry[scene_id] = {"cache_file_path": path}
	var previous_seq := int(_main._accepted_scene_load.get("load_seq", 0))
	var previous_runtime := String(_main._accepted_scene_load.get("runtime_instance_id", ""))
	_main._on_scene_selected(scene_id)
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		var observation: Dictionary = _main.read_presentation_observation()
		var load: Dictionary = observation.get("observed_load", {})
		var advanced := not load.is_empty() and (int(load["load_seq"]) != previous_seq
			or String(load["runtime_instance_id"]) != previous_runtime)
		if observation.get("locally_active") == true and advanced and load["scene_id"] == scene_id \
				and not SimClient.has_unsettled_observation_report():
			await _control_post("/test/declare", {})
			return load
	_check("SELECT_%s_REACHED_ACTIVE_PRESENTATION" % scene_id, false, _main.read_presentation_observation())
	return {}


func _testimony() -> Dictionary:
	return {
		"observed_load": _main._accepted_scene_load.duplicate(true),
		"main_instance_id": _main.get_instance_id(),
		"local_generation": _main._presentation_local_generation,
		"presentation_active": true,
	}


func _build(slot_id: String) -> Dictionary:
	_topology += 1
	var response := await _control_post("/test/build", {"application_slot_id": slot_id,
		"topology_artifact_id": "topology.semantic.%03d" % _topology})
	var built: Dictionary = response["body"]
	if built.get("code") != 200:
		_check("BUILD_%s" % slot_id, false, built)
	return built


func _apply(built: Dictionary) -> Dictionary:
	if built.get("code") != 200:
		return {"result": "NO_AUTHORIZATION"}
	var report: Dictionary = await _main.apply_trixel32d_authorization(built)
	if report.get("result") == "APPLIED":
		_applied_decisions.append(built["decision_id"])
	return report


func _control_post(path: String, payload: Dictionary) -> Dictionary:
	return await _raw_post(_control + path, JSON.stringify(payload), PackedStringArray(["Content-Type: application/json"]))


func _raw_post(url: String, body: String, headers: PackedStringArray) -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	http.request(url, headers, HTTPClient.METHOD_POST, body)
	var result: Array = await http.request_completed
	http.queue_free()
	var parsed: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	return {"code": result[1], "body": parsed if parsed is Dictionary else {}}


func _error(response: Dictionary) -> String:
	var errors: Variant = response["body"].get("errors")
	return String(errors[0]) if errors is Array and not errors.is_empty() else ""


func _check(name: String, passed: bool, detail: Variant) -> void:
	_tests += 1
	if passed:
		print("[TRIXEL32D_SEMANTIC_INTEGRATION][%s] TRUE" % name)
	else:
		_failures += 1
		print("[TRIXEL32D_SEMANTIC_INTEGRATION][%s] FALSE %s" % [name, JSON.stringify(detail)])

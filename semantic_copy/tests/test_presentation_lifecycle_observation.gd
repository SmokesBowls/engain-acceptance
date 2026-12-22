extends Node

const MainScript := preload("res://Main.gd")
const BouncerScript := preload("res://scripts/SceneTransitionBouncer.gd")

var failures: Array[String] = []

func _ready() -> void:
	_test_fail_closed_observation_contract()
	_test_accepted_transition_observation()
	_test_activation_requires_complete_local_observation()
	_test_bouncer_failure_invalidates_without_geometry()
	_test_disk_replacement_invalidates_before_actor_mutation()
	_test_empty_disk_hydration_does_not_replace_context()
	_test_teardown_invalidates()
	_test_accepted_transition_hook_order()
	_test_legacy_boot_hook_precedes_layout_mutation()

	if failures.is_empty():
		print("PRESENTATION_LIFECYCLE_OBSERVATION_TEST: PASS")
		get_tree().quit(0)
		return
	for failure in failures:
		push_error(failure)
	print("PRESENTATION_LIFECYCLE_OBSERVATION_TEST: FAIL count=", failures.size())
	get_tree().quit(1)

func _assert_true(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)

func _new_main() -> Node:
	var main := MainScript.new()
	main.bouncer = BouncerScript.new()
	main.add_child(main.bouncer)
	return main

func _test_fail_closed_observation_contract() -> void:
	var main := _new_main()
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation.get("geometry_application_permitted", true) == false, "lifecycle stage must reject geometry application")
	_assert_true(observation.get("application_rejection_reason", "") == "LIVE_APPLICATION_AUTHORIZATION_UNAVAILABLE", "rejection must name the missing live authorization")
	_assert_true(not observation.has("authority_revision"), "local observation must not fabricate authority revision")
	_assert_true(not observation.has("runtime_session_id"), "local observation must not fabricate runtime session")
	main.free()

func _test_accepted_transition_observation() -> void:
	var main := _new_main()
	main._selected_scene_id = "scene.001_old"
	main._expected_snapshot_scene_id_canonical = "scene.001_old"
	main._presentation_context_invalidated = false
	var events: Array = []
	main.presentation_context_invalidated.connect(func(reason: String, previous: Dictionary, proposed: Dictionary) -> void:
		events.append({"reason": reason, "previous": previous, "proposed": proposed})
	)
	main._begin_presentation_transition_observation("scene.002_new", 7)
	_assert_true(events.size() == 1, "accepted transition must emit one synchronous invalidation")
	if events.size() == 1:
		_assert_true(events[0]["reason"] == "accepted_transition", "accepted transition reason must be explicit")
		_assert_true(events[0]["previous"].get("expected_scene_id", "") == "scene.001_old", "invalidation must expose previous scene")
		_assert_true(events[0]["proposed"].get("expected_scene_id", "") == "scene.002_new", "invalidation must expose proposed scene")
		_assert_true(events[0]["proposed"].get("transition_token", -1) == 7, "invalidation must expose reserved local token")
	_assert_true(main.get_node_or_null("World/TrixelPresentation") == null, "observation stage must not attach geometry or create a presentation root")
	main.free()

func _test_activation_requires_complete_local_observation() -> void:
	var main := _new_main()
	main._begin_presentation_transition_observation("scene.003_ready", 1)
	main.scene_chosen = true
	main._expected_snapshot_scene_id_canonical = "scene.003_ready"
	main._active_snapshot_payload = {
		"scene_id": "scene.003_ready",
		"bridge_entities_scene_id": "scene.003_ready",
		"bridge_entities": [],
	}
	main.bouncer.request_load("scene.003_ready")
	main.bouncer.current_state = BouncerScript.State.SCENE_READY
	main._reconcile_presentation_activation_observation()
	_assert_true(main.read_presentation_observation().get("locally_active", true) == false, "ready snapshot without resolved POST must remain inactive")
	main._mark_presentation_receipt_resolved()
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation.get("locally_active", false) == true, "ready, owned snapshot and resolved POST must expose local activation")
	_assert_true(observation.get("geometry_application_permitted", true) == false, "local activation must still reject geometry without EngAInOS grant")
	main.free()

func _test_bouncer_failure_invalidates_without_geometry() -> void:
	var main := _new_main()
	main._bind_presentation_lifecycle_observers()
	main._begin_presentation_transition_observation("scene.004_failure", 1)
	main._presentation_context_invalidated = false
	main.bouncer.request_load("scene.004_failure")
	main.bouncer.scene_ready("scene.004_failure", main.bouncer.active_transition_token)
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation.get("invalidated", false) == true, "bouncer failure must invalidate even when token does not advance")
	_assert_true(observation.get("last_invalidation_reason", "") == "transition_failed", "bouncer failure reason must be observable")
	_assert_true(main.get_node_or_null("World/TrixelPresentation") == null, "failure handling must not create geometry")
	main.free()

func _test_disk_replacement_invalidates_before_actor_mutation() -> void:
	var main := _new_main()
	main.actors = Node3D.new()
	main.add_child(main.actors)
	var old_actor := Node3D.new()
	old_actor.name = "OldActor"
	main.actors.add_child(old_actor)
	main._presentation_context_invalidated = false
	var actor_presence_at_signal: Array[bool] = []
	main.presentation_context_invalidated.connect(func(reason: String, _previous: Dictionary, _proposed: Dictionary) -> void:
		if reason == "disk_hydration_replacement":
			actor_presence_at_signal.append(main.actors.get_node_or_null("OldActor") != null)
	)
	main.hydrate_from_snapshot_payload({
		"scene_id": "scene.005_disk",
		"bridge_entities_scene_id": "scene.005_disk",
		"bridge_entities": [{"entity_id": "DiskActor", "position": {"x": 0.0, "y": 0.0, "z": 0.0}}],
	})
	_assert_true(actor_presence_at_signal == [true], "disk invalidation must be emitted before actor replacement")
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation.get("active_route", "") == "disk_hydration_ineligible", "disk route must remain ineligible for live geometry")
	_assert_true(observation.get("locally_active", true) == false, "disk hydration must not become a live activation")
	main.free()

func _test_empty_disk_hydration_does_not_replace_context() -> void:
	var main := _new_main()
	var generation_before: int = main.read_presentation_observation()["local_generation"]
	main.hydrate_from_snapshot_payload({
		"scene_id": "scene.006_empty",
		"bridge_entities_scene_id": "scene.006_empty",
		"bridge_entities": [],
	})
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation["local_generation"] == generation_before, "non-mutating empty disk hydration must not fabricate replacement")
	main.free()

func _test_teardown_invalidates() -> void:
	var main := _new_main()
	main._presentation_context_invalidated = false
	main._exit_tree()
	var observation: Dictionary = main.read_presentation_observation()
	_assert_true(observation.get("invalidated", false) == true, "Main teardown must invalidate presentation context")
	_assert_true(observation.get("last_invalidation_reason", "") == "main_tree_exit", "teardown reason must be observable")
	main.free()

func _test_accepted_transition_hook_order() -> void:
	var file := FileAccess.open("res://Main.gd", FileAccess.READ)
	_assert_true(file != null, "Main.gd must be readable")
	if file == null:
		return
	var source := file.get_as_text()
	var handler_start := source.find("func _on_scene_selected")
	var dispatch_success_pos := source.find("if dispatch != SimClient.SceneLoadDispatch.DISPATCHED", handler_start)
	var hook_pos := source.find("_begin_presentation_transition_observation", dispatch_success_pos)
	var state_mutation_pos := source.find("_pending_scene_load_token = requested_token", dispatch_success_pos)
	_assert_true(dispatch_success_pos >= 0, "scene selection dispatch fence must exist")
	_assert_true(hook_pos > dispatch_success_pos, "accepted-transition observation must follow successful dispatch fence")
	_assert_true(state_mutation_pos > hook_pos, "accepted-transition observation must precede Main transition mutation")

func _test_legacy_boot_hook_precedes_layout_mutation() -> void:
	var file := FileAccess.open("res://scripts/Boot.gd", FileAccess.READ)
	_assert_true(file != null, "Boot.gd must be readable")
	if file == null:
		return
	var source := file.get_as_text()
	var handler_start := source.find("func _on_scene_loaded")
	var guard_pos := source.find("if not _accept_scene_from_signal", handler_start)
	var hook_pos := source.find("presentation_context_invalidated.emit", guard_pos)
	var mutation_pos := source.find("_prepare_scene_layout_doc", guard_pos)
	_assert_true(handler_start >= 0 and guard_pos >= 0, "legacy Boot handler and acceptance guard must exist")
	_assert_true(hook_pos > guard_pos, "legacy invalidation hook must be after its acceptance guard")
	_assert_true(mutation_pos > hook_pos, "legacy invalidation hook must precede layout mutation")

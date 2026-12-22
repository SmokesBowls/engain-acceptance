extends Node3D

# Local, data-only lifecycle observations for a future presentation adapter.
# These signals do not carry or imply EngAInOS application authority.
signal presentation_context_invalidated(reason: String, previous_local_context: Dictionary, proposed_local_context: Dictionary)
signal presentation_observation_changed(observation: Dictionary)
signal trixel32d_terrain_applied(application_slot_id: String, report: Dictionary)
signal trixel32d_placements_applied(application_slot_id: String, report: Dictionary)
signal trixel32d_architecture_applied(application_slot_id: String, report: Dictionary)

@onready var world: Node3D = $World
@onready var camera_rig: Node3D = $World/CameraRig
@onready var camera_3d: Camera3D = $World/CameraRig/Camera3D
@onready var semantic_renderer: Node3D = $World/SemanticRenderer
@onready var actors: Node3D = $World/Actors
@onready var ui: Node = $UI

const DEBUG_SPAWN_ALL_BRIDGE_ENTITIES := true

var scene_chosen := false
var dragon_spawned := false
var world_ready := false
var chooser_ui: CanvasLayer
var active_asset_manifest: Dictionary = {}

# Populated by _build_scene_chooser(); keyed by scene_id from scene_index.json.
# Each value is the full registry entry dict (scene_id, display_title, cache_file_path, …).
var _scene_registry: Dictionary = {}

# Snapshot/scene synchronization gate (Main-local only)
var _selected_scene_id: String = ""
var _expected_snapshot_scene_id: String = ""
var _expected_snapshot_scene_id_canonical: String = ""
var _awaiting_scene_snapshot_sync: bool = false
var _active_snapshot_payload: Dictionary = {}
var bouncer: SceneTransitionBouncer
var _scene_id_pattern: RegEx = RegEx.new()
var _scene_id_pattern_compiled: bool = false
var _load_timing_start_ms: int = 0
var _load_timing_last_ms: int = 0
var _server_commit_fallback_token: int = 0
var _snapshot_ownership_type_reported: bool = false
var _pending_scene_load_token: int = -1
var _presentation_local_generation: int = 0
# Live Trixel application (EngAIn grant path). The load stamp is exactly what the
# runtime published in the snapshot this Main accepted; it is the only load Godot
# testifies to and the only load a grant may be applied under.
const Trixel32DLiveExecutor = preload("res://trixel_proof/trixel32d_apply_executor/godot/trixel32d_live_apply_executor.gd")
const Trixel32DPlacedObject = preload("res://trixel_proof/trixel32d_placement/godot/trixel32d_placed_object.gd")
const Trixel32DBuiltPart = preload("res://trixel_proof/trixel32d_architecture/godot/trixel32d_built_part.gd")
var _accepted_scene_load: Dictionary = {}
var _trixel32d_executor = null
var _trixel32d_parent_nodes: Dictionary = {}
var _trixel32d_terrain_load: Dictionary = {}  # the load whose declared terrain was last requested
var _presentation_context_invalidated: bool = true
var _presentation_last_invalidation_reason: String = "startup"
var _presentation_active_route: String = "none"
var _presentation_proposed_scene_id: String = ""
var _presentation_proposed_transition_token: int = -1
var _presentation_receipt_resolved: bool = false
var _presentation_lifecycle_observers_bound: bool = false

func _reset_load_timing(label: String, scene_id: String = "") -> void:
	_load_timing_start_ms = Time.get_ticks_msec()
	_load_timing_last_ms = _load_timing_start_ms
	print("[Main][LOAD_TIMING] ", label, " elapsed_ms=0 delta_ms=0 scene=", scene_id)

func _mark_load_timing(label: String, scene_id: String = "") -> void:
	var now_ms: int = Time.get_ticks_msec()
	if _load_timing_start_ms == 0:
		_load_timing_start_ms = now_ms
		_load_timing_last_ms = now_ms
	var elapsed_ms: int = now_ms - _load_timing_start_ms
	var delta_ms: int = now_ms - _load_timing_last_ms
	_load_timing_last_ms = now_ms
	print("[Main][LOAD_TIMING] ", label, " elapsed_ms=", elapsed_ms, " delta_ms=", delta_ms, " scene=", scene_id)

func main_owns_snapshot_hydration() -> bool:
	# Public contract used by Boot.gd.
	# In the Main scene, command/look is observational only. Entity spawning must
	# wait for the scene-specific snapshot ownership gate, then hydrate from
	# payload.bridge_entities.
	return true

func read_presentation_observation() -> Dictionary:
	var snapshot_scene_id := ""
	var snapshot_bridge_scene_id := ""
	if typeof(_active_snapshot_payload.get("scene_id")) == TYPE_STRING:
		snapshot_scene_id = _canonicalize_scene_id(String(_active_snapshot_payload.get("scene_id")))
	if typeof(_active_snapshot_payload.get("bridge_entities_scene_id")) == TYPE_STRING:
		snapshot_bridge_scene_id = _canonicalize_scene_id(String(_active_snapshot_payload.get("bridge_entities_scene_id")))

	var bouncer_state := -1
	var bouncer_token := -1
	var bouncer_expected_scene_id := ""
	if bouncer != null:
		bouncer_state = int(bouncer.current_state)
		bouncer_token = bouncer.active_transition_token
		bouncer_expected_scene_id = bouncer.expected_scene_id

	return {
		"main_instance_id": get_instance_id(),
		"local_generation": _presentation_local_generation,
		"active_route": _presentation_active_route,
		"invalidated": _presentation_context_invalidated,
		"last_invalidation_reason": _presentation_last_invalidation_reason,
		"selected_scene_id": _selected_scene_id,
		"expected_scene_id": _expected_snapshot_scene_id_canonical,
		"proposed_scene_id": _presentation_proposed_scene_id,
		"proposed_transition_token": _presentation_proposed_transition_token,
		"bouncer_state": bouncer_state,
		"bouncer_transition_token": bouncer_token,
		"bouncer_expected_scene_id": bouncer_expected_scene_id,
		"snapshot_scene_id": snapshot_scene_id,
		"snapshot_bridge_entities_scene_id": snapshot_bridge_scene_id,
		"scene_load_receipt_resolved": _presentation_receipt_resolved,
		"locally_active": not _presentation_context_invalidated,
		"observed_load": _accepted_scene_load.duplicate(true),
		"geometry_application_permitted": false,
		"application_rejection_reason": "LIVE_APPLICATION_AUTHORIZATION_UNAVAILABLE",
	}

func _emit_presentation_observation_changed() -> void:
	presentation_observation_changed.emit(read_presentation_observation().duplicate(true))
	_report_presentation_observation()

func _invalidate_presentation_context(reason: String, proposed_local_context: Dictionary = {}) -> void:
	var previous := read_presentation_observation()
	_presentation_local_generation += 1
	_presentation_context_invalidated = true
	_presentation_last_invalidation_reason = reason
	_presentation_receipt_resolved = false
	_presentation_active_route = String(proposed_local_context.get("active_route", "none"))
	_presentation_proposed_scene_id = String(proposed_local_context.get("expected_scene_id", ""))
	_presentation_proposed_transition_token = int(proposed_local_context.get("transition_token", -1))
	var proposed := proposed_local_context.duplicate(true)
	proposed["main_instance_id"] = get_instance_id()
	proposed["local_generation"] = _presentation_local_generation
	proposed["geometry_application_permitted"] = false
	proposed["application_rejection_reason"] = "LIVE_APPLICATION_AUTHORIZATION_UNAVAILABLE"
	presentation_context_invalidated.emit(reason, previous.duplicate(true), proposed)
	_emit_presentation_observation_changed()

func _begin_presentation_transition_observation(expected_scene_id: String, transition_token: int) -> void:
	_invalidate_presentation_context("accepted_transition", {
		"active_route": "main_transition",
		"expected_scene_id": expected_scene_id,
		"transition_token": transition_token,
	})

func _mark_presentation_receipt_resolved() -> void:
	_presentation_receipt_resolved = true
	_reconcile_presentation_activation_observation()

func _reconcile_presentation_activation_observation() -> void:
	if _presentation_active_route != "main_transition" and _presentation_active_route != "main_active":
		_emit_presentation_observation_changed()
		return
	var expected := _expected_snapshot_scene_id_canonical
	var ownership_matches := (
		not expected.is_empty()
		and typeof(_active_snapshot_payload.get("scene_id")) == TYPE_STRING
		and typeof(_active_snapshot_payload.get("bridge_entities_scene_id")) == TYPE_STRING
		and _canonicalize_scene_id(String(_active_snapshot_payload.get("scene_id"))) == expected
		and _canonicalize_scene_id(String(_active_snapshot_payload.get("bridge_entities_scene_id"))) == expected
	)
	var ready := (
		bouncer != null
		and bouncer.current_state == SceneTransitionBouncer.State.SCENE_READY
		and bouncer.expected_scene_id == expected
	)
	if scene_chosen and _presentation_receipt_resolved and ownership_matches and ready:
		_presentation_context_invalidated = false
		_presentation_active_route = "main_active"
		_presentation_last_invalidation_reason = ""
	_emit_presentation_observation_changed()
	if not _presentation_context_invalidated:
		_request_scene_terrain()

func _on_presentation_transition_failed() -> void:
	_invalidate_presentation_context("transition_failed")

func _on_legacy_boot_presentation_invalidation(reason: String, previous_scene_id: String, proposed_scene_id: String) -> void:
	_invalidate_presentation_context(reason, {
		"active_route": "legacy_boot_ineligible",
		"previous_scene_id": previous_scene_id,
		"expected_scene_id": proposed_scene_id,
		"transition_token": -1,
	})

func _bind_presentation_lifecycle_observers() -> void:
	if _presentation_lifecycle_observers_bound or bouncer == null:
		return
	if not bouncer.transition_failed.is_connected(_on_presentation_transition_failed):
		bouncer.transition_failed.connect(_on_presentation_transition_failed)
	if is_inside_tree():
		var boot := _get_boot_node()
		if boot != null and boot.has_signal("presentation_context_invalidated"):
			var callback := Callable(self, "_on_legacy_boot_presentation_invalidation")
			if not boot.is_connected("presentation_context_invalidated", callback):
				boot.connect("presentation_context_invalidated", callback)
	_presentation_lifecycle_observers_bound = true

func _get_boot_node() -> Node:
	var tree := get_tree()
	if tree == null:
		print("[Main][LOAD_GUARD] tree is null")
		return null

	var boot_nodes := tree.get_nodes_in_group("engain_boot")
	print("[Main][LOAD_GUARD] nodes in engain_boot group: ", boot_nodes.size())

	for node in boot_nodes:
		print(
			"[Main][LOAD_GUARD] group candidate path=",
			node.get_path(),
			" instance=",
			node.get_instance_id()
		)

	if boot_nodes.size() > 0:
		return boot_nodes[0]

	var root := tree.root
	if root == null:
		print("[Main][LOAD_GUARD] root is null")
		return null

	var found := root.find_child("Boot", true, false)
	if found != null:
		print(
			"[Main][LOAD_GUARD] find_child Boot path=",
			found.get_path(),
			" instance=",
			found.get_instance_id()
		)
	else:
		print("[Main][LOAD_GUARD] find_child Boot returned null")

	return found

func _set_boot_load_guards(enabled: bool) -> void:
	var boot := _get_boot_node()
	if boot == null:
		push_warning("[Main][LOAD_GUARD] Boot node NOT FOUND — guard not applied")
		return

	print(
		"[Main][LOAD_GUARD] applying guards enabled=",
		enabled,
		" boot_path=",
		boot.get_path(),
		" instance=",
		boot.get_instance_id()
	)

	if boot.has_method("set_accept_scene_from_signal"):
		boot.call("set_accept_scene_from_signal", not enabled)
	else:
		push_warning("[Main][LOAD_GUARD] Boot missing set_accept_scene_from_signal")

	if boot.has_method("set_hydration_suppression"):
		boot.call("set_hydration_suppression", enabled)
	else:
		push_warning("[Main][LOAD_GUARD] Boot missing set_hydration_suppression")

# === SPATIAL CONTRACT ===
var playable_bounds: AABB = AABB()
var camera_bounds: AABB = AABB()
var _bounds_initialized: bool = false

func _clamp_to_aabb(pos: Vector3, bounds: AABB) -> Vector3:
	return Vector3(
		clamp(pos.x, bounds.position.x, bounds.position.x + bounds.size.x),
		clamp(pos.y, bounds.position.y, bounds.position.y + bounds.size.y),
		clamp(pos.z, bounds.position.z, bounds.position.z + bounds.size.z)
	)

func _generate_fallback_bounds_from_renderer() -> void:
	if semantic_renderer == null:
		push_warning("[Main] SemanticRenderer missing for bounds generation")
		return

	var grid: Array = semantic_renderer.terrain_grid
	if grid.is_empty():
		push_warning("[Main] terrain_grid empty")
		return

	var rows: int = grid.size()
	var cols: int = (grid[0] as Array).size()
	var tile_size: float = semantic_renderer.CELL_SIZE

	var width: float = float(cols) * tile_size
	var depth: float = float(rows) * tile_size

	playable_bounds = AABB(
		Vector3(-width * 0.5, -1.0, -depth * 0.5),
		Vector3(width, 8.0, depth)
	)

	camera_bounds = AABB(
		Vector3((-width * 0.5) - tile_size, -6.0, (-depth * 0.5) - tile_size),
		Vector3(width + tile_size * 2.0, 24.0, depth + tile_size * 2.0)
	)

	_bounds_initialized = true
	print("[Main] Renderer-derived centered bounds initialized")
	print("[Main] Playable bounds: ", playable_bounds)

var move_speed := 10.0
var vertical_speed := 8.0
var mouse_sensitivity := 0.0025
var yaw := 0.0
var pitch := 0.0

const WORLD_RULES_PATH := "/home/mytruelove/Desktop/burdens_of_a_forgotten_past/EngAIn/tier1/engainos/assets/world_rules.json"

var _world_rules_entities: Dictionary = {}


func _load_world_rules() -> void:
	_world_rules_entities.clear()

	var file := FileAccess.open(WORLD_RULES_PATH, FileAccess.READ)
	if file == null:
		push_error("[world_rules] missing file: %s" % WORLD_RULES_PATH)
		return

	var json := JSON.new()
	var err := json.parse(file.get_as_text())
	if err != OK:
		push_error("[world_rules] parse failed")
		return

	var data = json.data
	if typeof(data) != TYPE_DICTIONARY:
		push_error("[world_rules] invalid root")
		return

	_world_rules_entities = data.get("entities", {})


func _is_spawnable_by_world_rules(entity_id: String) -> bool:
	if _world_rules_entities.has(entity_id):
		var entry = _world_rules_entities[entity_id]

		if not bool(entry.get("spawnable", false)):
			return false

		if String(entry.get("render_as", "none")) == "none":
			return false

		return true

	var lower_id := entity_id.to_lower()

	for key in _world_rules_entities.keys():
		if String(key).to_lower() == lower_id:
			var entry = _world_rules_entities[key]

			if not bool(entry.get("spawnable", false)):
				return false

			if String(entry.get("render_as", "none")) == "none":
				return false

			return true

	print("[world_rules] UNKNOWN blocked from spawn: ", entity_id)
	return false

func _ready() -> void:
	_load_world_rules()
	print("[Main] Loaded")
	print("[Main] World ok: ", world != null)
	print("[Main] Camera ok: ", camera_3d != null)
	print("[Main] SemanticRenderer ok: ", semantic_renderer != null)
	print("[Main] Actors ok: ", actors != null)
	print("[Main] UI ok: ", ui != null)
	if camera_3d != null:
		camera_3d.current = true
	
	# Instantiate and register SceneTransitionBouncer
	bouncer = SceneTransitionBouncer.new()
	add_child(bouncer)
	_bind_presentation_lifecycle_observers()
	bouncer.retry_requested.connect(func() -> void:
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(bouncer.active_transition_token))
	)
	
	if semantic_renderer != null:
		if semantic_renderer.has_signal("layout_loaded"):
			semantic_renderer.layout_loaded.connect(_on_renderer_layout_loaded)
	SimClient.scene_load_response.connect(_on_scene_load_response)
	SimClient.scene_load_failed.connect(_on_scene_load_failed)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build_scene_chooser()

func _on_renderer_layout_loaded() -> void:
	print("[Main] Renderer Layout loaded signal received.")
	if not _transition_is_current(bouncer.active_transition_token):
		return
	# Acknowledge layout load to the bouncer
	bouncer.layout_ready(bouncer.expected_scene_id, bouncer.active_transition_token)

func _transition_is_current(token: int) -> bool:
	if bouncer == null or token != bouncer.active_transition_token or not scene_chosen:
		return false
	return bouncer.current_state != SceneTransitionBouncer.State.IDLE and bouncer.current_state != SceneTransitionBouncer.State.FAILED and bouncer.current_state != SceneTransitionBouncer.State.SCENE_READY

func _scene_load_receipt_is_current(token: int) -> bool:
	# A POST receipt can arrive after ownership-proven fallback hydration.
	if bouncer == null or token != _pending_scene_load_token or token != bouncer.active_transition_token or not scene_chosen:
		return false
	return bouncer.current_state != SceneTransitionBouncer.State.IDLE and bouncer.current_state != SceneTransitionBouncer.State.FAILED

func _on_scene_load_response(token: int, payload: Dictionary) -> void:
	if not _scene_load_receipt_is_current(token):
		return
	var inner: Dictionary = payload
	if payload.has("payload") and typeof(payload.get("payload")) == TYPE_DICTIONARY:
		inner = payload.get("payload") as Dictionary
	var raw_id: Variant = inner.get("scene_id")
	if typeof(raw_id) != TYPE_STRING or inner.get("status") != "loaded":
		_cancel_pending_scene_load(token, "Invalid scene-load acknowledgement")
		return
	var sid_canonical := _canonicalize_scene_id(raw_id)
	if sid_canonical != _expected_snapshot_scene_id_canonical:
		_cancel_pending_scene_load(token, "Scene-load acknowledgement belongs to another scene")
		return
	_pending_scene_load_token = -1
	_mark_presentation_receipt_resolved()
	print("[TRACE_SCENE030][MAIN_SIM_RESPONSE] kind=scene/load canonical=", sid_canonical, " expected=", _expected_snapshot_scene_id_canonical, " token=", token, " bouncer_state=", bouncer.current_state)
	# Ownership-proven fallback may have already advanced this same transition.
	if bouncer.current_state == SceneTransitionBouncer.State.SCENE_REQUESTED:
		bouncer.commit_server(sid_canonical, token)

func _on_scene_load_failed(token: int, detail: String, status_code: int) -> void:
	if not _scene_load_receipt_is_current(token):
		return
	_cancel_pending_scene_load(token, "Scene-load failed (%s): %s" % [status_code, detail])

func _cancel_pending_scene_load(token: int, reason: String) -> void:
	if not bouncer.cancel_transition(token):
		return
	SimClient.cancel_scene_load(token)
	_pending_scene_load_token = -1
	_server_commit_fallback_token = -1
	_awaiting_scene_snapshot_sync = false
	_expected_snapshot_scene_id = ""
	_expected_snapshot_scene_id_canonical = ""
	_active_snapshot_payload.clear()
	_accept_scene_load_stamp({})
	scene_chosen = false
	if is_instance_valid(chooser_ui):
		chooser_ui.visible = true
	_set_boot_load_guards(false)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	push_warning("[Main][SCENE_LOAD_CANCELLED] %s" % reason)

func _start_server_commit_fallback_watchdog(token: int) -> void:
	if not _transition_is_current(token):
		return
	_server_commit_fallback_token = token
	get_tree().create_timer(1.0).timeout.connect(_fetch_server_commit_fallback_snapshot.bind(token))

func _bouncer_waiting_for_commit_or_layout() -> bool:
	return bouncer.current_state == SceneTransitionBouncer.State.SCENE_REQUESTED or bouncer.current_state == SceneTransitionBouncer.State.SERVER_COMMITTED

func _fetch_server_commit_fallback_snapshot(token: int) -> void:
	if not _transition_is_current(token):
		return
	if token != _server_commit_fallback_token:
		return
	if not _bouncer_waiting_for_commit_or_layout():
		return

	var http := HTTPRequest.new()
	add_child(http)
	http.request_completed.connect(_on_server_commit_fallback_snapshot_received.bind(token, http))
	var error := http.request(SimClient.sim_base + "/snapshot")
	if error != OK:
		print("[Main][SERVER_COMMIT_FALLBACK] snapshot request failed: ", error)
		http.queue_free()
		get_tree().create_timer(0.2).timeout.connect(_fetch_server_commit_fallback_snapshot.bind(token))

func _on_server_commit_fallback_snapshot_received(result: int, code: int, headers: PackedStringArray, body: PackedByteArray, token: int, http: HTTPRequest) -> void:
	if is_instance_valid(http):
		http.queue_free()
	if not _transition_is_current(token):
		return
	if token != _server_commit_fallback_token:
		return
	if not _bouncer_waiting_for_commit_or_layout():
		return

	if code != 200:
		get_tree().create_timer(0.2).timeout.connect(_fetch_server_commit_fallback_snapshot.bind(token))
		return

	var data = JSON.parse_string(body.get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		get_tree().create_timer(0.2).timeout.connect(_fetch_server_commit_fallback_snapshot.bind(token))
		return

	var payload := _extract_snapshot_payload(data as Dictionary)
	if payload.is_empty() or not _snapshot_payload_matches_expected_scene(payload):
		get_tree().create_timer(0.2).timeout.connect(_fetch_server_commit_fallback_snapshot.bind(token))
		return

	var expected := _expected_snapshot_scene_id_canonical
	# If normal commit already succeeded, do not treat this as a server-commit fallback.
	# But while Boot layout-only path is not wired yet, allow fallback to advance layout readiness.
	if int(bouncer.current_state) >= 2:
		push_warning("[Main][FALLBACK_LAYOUT_RECOVERY] Bouncer already at state %s — temporary layout recovery active; Boot layout-only path did not advance readiness first" % bouncer.current_state)
		# return intentionally disabled until Boot layout-only path is wired

	print("[Main][SERVER_COMMIT_FALLBACK] snapshot ownership proves commit for ", expected)

	if bouncer.current_state == SceneTransitionBouncer.State.SCENE_REQUESTED:
		if not bouncer.commit_server(expected, token):
			return

	if bouncer.current_state == SceneTransitionBouncer.State.SERVER_COMMITTED:
		bouncer.layout_ready(expected, token)

func _build_scene_chooser() -> void:
	chooser_ui = CanvasLayer.new()
	chooser_ui.name = "SceneChooserUI"
	add_child(chooser_ui)

	var panel := Panel.new()
	panel.position = Vector2(40, 80)
	panel.size = Vector2(420, 520)
	chooser_ui.add_child(panel)

	var scroll := ScrollContainer.new()
	scroll.set_anchors_preset(Control.PRESET_FULL_RECT)
	scroll.offset_left = 10
	scroll.offset_top = 10
	scroll.offset_right = -10
	scroll.offset_bottom = -10
	panel.add_child(scroll)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(vbox)

	var scene_chooser_label := Label.new()
	scene_chooser_label.text = "EngAIn: Select a Scene"
	scene_chooser_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(scene_chooser_label)

	var manifest_path := "/home/mytruelove/Desktop/burdens_of_a_forgotten_past/EngAIn/tier1/engainos/assets/engain_manifest.json"
	# A Codex emit (python3 -m codex scenes) writes its own engain.manifest.v1 selecting its scene library and asset pack.
	if not OS.get_environment("ENGAIN_MANIFEST_PATH").is_empty():
		manifest_path = OS.get_environment("ENGAIN_MANIFEST_PATH")
	var mfile := FileAccess.open(manifest_path, FileAccess.READ)
	if not mfile:
		print("[Main] Failed to open engain_manifest.json")
		return

	var mjson := JSON.new()
	if mjson.parse(mfile.get_as_text()) != OK:
		print("[Main] Failed to parse engain_manifest.json")
		return
		
	var manifest = mjson.data
	
	# Load asset manifest
	var active_asset_pack = manifest.get("active", {}).get("asset_pack", "")
	var asset_manifest_path = manifest.get("asset_packs", {}).get(active_asset_pack, {}).get("manifest", "")
	if asset_manifest_path != "":
		var afile = FileAccess.open(asset_manifest_path, FileAccess.READ)
		if afile:
			var ajson = JSON.new()
			if ajson.parse(afile.get_as_text()) == OK:
				active_asset_manifest = ajson.data
				print("[Main] Loaded active asset manifest for: ", active_asset_pack)

	var active_lib = manifest.get("active", {}).get("scene_library", "")
	var index_path = manifest.get("scene_libraries", {}).get(active_lib, {}).get("index", "")
	
	var file := FileAccess.open(index_path, FileAccess.READ)
	if not file:
		print("[Main] Failed to open scene_index.json")
		return

	var json := JSON.new()
	var err := json.parse(file.get_as_text())
	if err != OK:
		print("[Main] Failed to parse scene_index.json")
		return

	var data = json.data

	if typeof(data) == TYPE_DICTIONARY and (data.has("scenes") or data.has("active_scenes")):
		_scene_registry.clear()
		var loaded_count := 0
		var scene_list: Array = data.get("scenes", data.get("active_scenes", []))
		for entry in scene_list:
			# Support both index schemas: new (id/file/name) and legacy (scene_id/cache_file_path/display_title)
			var sid  := String(entry.get("scene_id", entry.get("id", "")))
			var path := String(entry.get("cache_file_path", entry.get("file", "")))
			var display_title := String(entry.get("display_title", entry.get("name", sid)))
			if sid.is_empty() or path.is_empty():
				continue
			# Normalize to canonical field names so _on_scene_selected always finds them
			var normalized: Dictionary = entry.duplicate()
			normalized["scene_id"] = sid
			normalized["cache_file_path"] = path
			normalized["display_title"] = display_title
			_scene_registry[sid] = normalized
			var btn := Button.new()
			btn.text = display_title
			btn.pressed.connect(_on_scene_selected.bind(sid))
			vbox.add_child(btn)
			loaded_count += 1
		print("[Main] Scene registry loaded: %d scenes" % loaded_count)

func _on_scene_selected(scene_id: String) -> void:
	# --- Registry lookup: no filename guessing allowed ---
	if not _scene_registry.has(scene_id):
		push_error("[Main] FATAL: scene_id not found in registry: ", scene_id)
		return

	var entry: Dictionary = _scene_registry[scene_id]
	var scene_file := String(entry.get("cache_file_path", ""))

	print("[CHOOSER] clicked file=", scene_file)
	_reset_load_timing("scene selected", scene_id)

	# --- Hard file-existence check: halt on missing, no silent fallback ---
	if not FileAccess.file_exists(scene_file):
		push_error("[Main] FATAL: Selected scene file missing: ", scene_file)
		return

	var file := FileAccess.open(scene_file, FileAccess.READ)
	if file == null:
		push_error("[Main] FATAL: Could not open scene file: ", scene_file)
		return

	var txt := file.get_as_text()
	var json := JSON.new()
	if json.parse(txt) != OK:
		push_error("[Main] FATAL: JSON parse failed for: ", scene_file)
		return

	var scene_data: Dictionary = json.data
	var raw_entities_v: Variant = scene_data.get("entities", [])
	var raw_segments_v: Variant = scene_data.get("segments", scene_data.get("events", []))
	var raw_entities_count: int = 0
	var raw_segments_count: int = 0
	if typeof(raw_entities_v) == TYPE_ARRAY:
		raw_entities_count = (raw_entities_v as Array).size()
	elif typeof(raw_entities_v) == TYPE_DICTIONARY:
		raw_entities_count = (raw_entities_v as Dictionary).size()
	if typeof(raw_segments_v) == TYPE_ARRAY:
		raw_segments_count = (raw_segments_v as Array).size()
	elif typeof(raw_segments_v) == TYPE_DICTIONARY:
		raw_segments_count = (raw_segments_v as Dictionary).size()
	print("[TRACE_SCENE030][MAIN_SOURCE_FILE] selected_scene=", scene_id, " file=", scene_file, " raw.scene_id=", scene_data.get("scene_id", "<missing>"), " raw.@id=", scene_data.get("@id", "<missing>"), " raw.id=", scene_data.get("id", "<missing>"), " raw.entities=", raw_entities_count, " raw.segments=", raw_segments_count)

	var payload := normalize_scene_payload(scene_data, scene_id)
	# Codex scenes (python3 -m codex scenes) bring their own ground as kit pieces, and terrain-field
	# scenes get theirs from EngAInOS (trixel32d_terrain); the host's default Blender terrain would
	# cover either, so it shows only for scenes that bring no ground of their own.
	for mount in find_children("*", "Node3D", true, false):
		if mount.has_method("get_terrain_mesh"):
			mount.visible = not (scene_data.has("codex") or scene_data.has("trixel32d_terrain"))
	_attach_scene_source_path(payload, scene_file)
	print("[WORLD_SOURCE] selected_file=%s" % scene_file)

	var scene_id_canonical := _canonicalize_scene_id(String(payload.get("scene_id", scene_id)))
	var payload_entities_v: Variant = payload.get("entities", [])
	var payload_segments_v: Variant = payload.get("segments", [])
	var payload_entities_count: int = 0
	var payload_segments_count: int = 0
	if typeof(payload_entities_v) == TYPE_ARRAY:
		payload_entities_count = (payload_entities_v as Array).size()
	elif typeof(payload_entities_v) == TYPE_DICTIONARY:
		payload_entities_count = (payload_entities_v as Dictionary).size()
	if typeof(payload_segments_v) == TYPE_ARRAY:
		payload_segments_count = (payload_segments_v as Array).size()
	elif typeof(payload_segments_v) == TYPE_DICTIONARY:
		payload_segments_count = (payload_segments_v as Dictionary).size()
	print("[TRACE_SCENE030][MAIN_PAYLOAD_READY] selected_scene=", scene_id, " canonical=", scene_id_canonical, " payload.scene_id=", payload.get("scene_id", "<missing>"), " payload.@id=", payload.get("@id", "<missing>"), " source_path=", payload.get("source_path", "<missing>"), " payload.entities=", payload_entities_count, " payload.segments=", payload_segments_count)
	_mark_load_timing("normalized scene ready", scene_id_canonical)

	# Do not start a transition or alter the displayed world until dispatch succeeds.
	var requested_token: int = bouncer.active_transition_token + 1
	var dispatch := SimClient.load_scene_doc(payload, requested_token)
	if dispatch != SimClient.SceneLoadDispatch.DISPATCHED:
		push_warning("[Main] Scene-load not dispatched; transition unchanged. outcome=%s" % dispatch)
		return
	# Accepted dispatch is the pre-mutation retirement boundary. This observation
	# remains local and cannot authorize geometry application.
	_begin_presentation_transition_observation(scene_id_canonical, requested_token)
	_pending_scene_load_token = requested_token
	scene_chosen = true
	chooser_ui.visible = false

	# Main-local snapshot gate setup for scene switch
	_selected_scene_id = scene_id
	_expected_snapshot_scene_id = String(payload.get("scene_id", scene_id))
	_expected_snapshot_scene_id_canonical = scene_id_canonical
	_awaiting_scene_snapshot_sync = true
	_active_snapshot_payload.clear()
	_accept_scene_load_stamp({})
	_snapshot_ownership_type_reported = false

	# Bouncer load request
	var token: int = bouncer.request_load(scene_id_canonical)

	print("[Main] Scene-load request dispatched to 8080 — id=", payload.get("scene_id", scene_id))
	# Route through SimClient.load_scene_doc so required governance identity fields are always attached.
	_set_boot_load_guards(true)
	var boot := _get_boot_node()
	if boot != null and boot.has_method("accept_main_owned_scene_for_layout"):
		boot.call("accept_main_owned_scene_for_layout", scene_id_canonical, payload)
	else:
		push_warning("[Main][LOAD_GUARD] Boot layout-only entrypoint missing; temporary fallback layout recovery may be used")
	# Diagnostic/subscriber signal remains enabled. Boot guard should receive and ignore it.
	SceneClient.scene_loaded.emit(payload.get("scene_id", scene_id), payload)
	_start_server_commit_fallback_watchdog(token)
	_mark_load_timing("sim scene/load dispatched", scene_id_canonical)

	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	
	# Execute transition steps asynchronously based on gate approval
	_execute_transition_sequence(scene_id_canonical, token)

func normalize_scene_payload(raw: Dictionary, fallback_id: String) -> Dictionary:
	var scene := raw.duplicate(true)

	if not scene.has("scene_id"):
		if scene.has("id"):
			scene["scene_id"] = str(scene["id"])
		elif scene.has("@id"):
			scene["scene_id"] = str(scene["@id"])
		else:
			scene["scene_id"] = fallback_id

	if not scene.has("title"):
		scene["title"] = str(scene["scene_id"]).replace("_", " ")

	if not scene.has("segments"):
		if scene.has("events"):
			scene["segments"] = scene["events"]
		else:
			scene["segments"] = []

	if not scene.has("entities"):
		scene["entities"] = []

	if not scene.has("events"):
		scene["events"] = scene["segments"]

	return scene

func _attach_scene_source_path(scene: Dictionary, file_path: String) -> void:
	if file_path.is_empty():
		return

	if not scene.has("source_path") or String(scene.get("source_path", "")).is_empty():
		scene["source_path"] = file_path

	var file_meta: Dictionary = {}
	if scene.has("file") and typeof(scene["file"]) == TYPE_DICTIONARY:
		file_meta = (scene["file"] as Dictionary).duplicate(true)

	if not file_meta.has("source_path") or String(file_meta.get("source_path", "")).is_empty():
		file_meta["source_path"] = file_path

	var path_meta: Dictionary = {}
	if file_meta.has("path") and typeof(file_meta["path"]) == TYPE_DICTIONARY:
		path_meta = (file_meta["path"] as Dictionary).duplicate(true)
	if not path_meta.has("source_path") or String(path_meta.get("source_path", "")).is_empty():
		path_meta["source_path"] = file_path
	file_meta["path"] = path_meta

	scene["file"] = file_meta

func _get_scene_id_pattern() -> RegEx:
	if not _scene_id_pattern_compiled:
		var err := _scene_id_pattern.compile("^scene[._-]?([0-9]{1,3})[._-]?(.*)$")
		if err != OK:
			push_warning("[Main] Failed to compile scene id regex: %s" % err)
		else:
			_scene_id_pattern_compiled = true
	return _scene_id_pattern

func _canonicalize_scene_id(raw_id: String) -> String:
	var s := String(raw_id).strip_edges().to_lower()
	if s.is_empty():
		return ""

	# Normalize separators and collapse repeats
	s = s.replace("-", "_").replace(" ", "_").replace("__", "_")
	while s.find("__") != -1:
		s = s.replace("__", "_")

	# Parse common forms:
	# scene.2_name, scene_2_name, scene-2-name, scene.002_name
	var pattern := _get_scene_id_pattern()
	var m: RegExMatch = pattern.search(s)
	if m != null:
		var n := int(m.get_string(1))
		var slug := String(m.get_string(2)).strip_edges()
		while slug.begins_with("_"):
			slug = slug.substr(1)
		while slug.ends_with("_"):
			slug = slug.substr(0, slug.length() - 1)
		if slug.is_empty():
			slug = "untitled"
		return "scene.%03d_%s" % [n, slug]

	# If already dotted but not matched above, keep as-is normalized separators
	return s

func _clear_injected_actor_entity_state() -> void:
	# IMPORTANT: Do NOT clear terrain/layout children under SemanticRenderer.
	# Only clear actor/entity injection containers.
	if actors != null:
		for child in actors.get_children():
			child.queue_free()

	var rt := semantic_renderer.get_node_or_null("RuntimeEntities")
	if rt != null:
		for child in rt.get_children():
			if not child.has_meta("tile_id"):
				child.queue_free()

func _execute_transition_sequence(scene_id_canonical: String, token: int) -> void:
	if not _transition_is_current(token):
		return
	# Await TERRAIN_LAYOUT_READY. Multiple older coroutines can resume from this
	# same signal, so every continuation must re-check ownership before doing work.
	await bouncer.gate_passed("TERRAIN_LAYOUT_READY")
	if not _transition_is_current(token):
		print("[Main] Ignoring stale TERRAIN_LAYOUT_READY continuation. expected_token=", bouncer.active_transition_token, " got=", token)
		return
	if scene_id_canonical != bouncer.expected_scene_id:
		print("[Main] Ignoring TERRAIN_LAYOUT_READY for non-current scene. expected=", bouncer.expected_scene_id, " got=", scene_id_canonical)
		return

	print("[Main] Bouncer TERRAIN_LAYOUT_READY passed. Locking terrain visible.")
	_mark_load_timing("terrain layout ready", scene_id_canonical)
	bouncer.terrain_locked_visible(scene_id_canonical, token)
	_clear_injected_actor_entity_state()

	# Start Snapshot Sync
	print("[Main] Triggering Snapshot Sync handshake...")
	_fetch_snapshot_with_token(token)

	# Await SNAPSHOT_SYNCED. Stale coroutines can resume here too.
	await bouncer.gate_passed("SNAPSHOT_SYNCED")
	if not _transition_is_current(token):
		print("[Main] Ignoring stale SNAPSHOT_SYNCED continuation. expected_token=", bouncer.active_transition_token, " got=", token)
		return
	if scene_id_canonical != bouncer.expected_scene_id:
		print("[Main] Ignoring SNAPSHOT_SYNCED for non-current scene. expected=", bouncer.expected_scene_id, " got=", scene_id_canonical)
		return
	if _active_snapshot_payload.is_empty() or not _snapshot_payload_matches_expected_scene(_active_snapshot_payload):
		push_warning("[Main] SNAPSHOT_SYNCED continuation refused: active payload does not belong to current scene")
		_set_boot_load_guards(false)
		return

	print("[Main] Bouncer SNAPSHOT_SYNCED passed. Hydrating entities...")
	_inject_synced_entities(token)
	_set_boot_load_guards(false)

func _fetch_snapshot_with_token(token: int) -> void:
	if not _transition_is_current(token):
		return
	var http := HTTPRequest.new()
	add_child(http)
	http.request_completed.connect(_on_snapshot_received_with_token.bind(token, http))
	var error := http.request(SimClient.sim_base + "/snapshot")
	if error != OK:
		print("[Main] HTTP request failed: ", error)
		http.queue_free()
	else:
		_mark_load_timing("snapshot request sent", _expected_snapshot_scene_id_canonical)

func _on_snapshot_received_with_token(result: int, code: int, headers: PackedStringArray, body: PackedByteArray, token: int, http: HTTPRequest) -> void:
	if is_instance_valid(http):
		http.queue_free()
	if not _transition_is_current(token):
		print("[Main] Rejecting stale snapshot callback. expected_token=", bouncer.active_transition_token, " got=", token)
		return

	if code != 200:
		print("[Main] Snapshot fetch failed, code: ", code)
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(token))
		return
	
	if not scene_chosen:
		return
	
	var txt = body.get_string_from_utf8()
	var data = JSON.parse_string(txt)
	if typeof(data) != TYPE_DICTIONARY:
		print("[Main] Snapshot parse failed")
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(token))
		return
	
	var payload := _extract_snapshot_payload(data)
	if payload.is_empty():
		print("[Main][SNAPSHOT_HANDSHAKE] payload empty; waiting for runtime publish. expected=", _expected_snapshot_scene_id_canonical)
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(token))
		return

	var ownership_ids := _snapshot_ownership_ids(payload)
	if ownership_ids.is_empty():
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(token))
		return
	var raw_bridge_entities: Variant = payload.get("bridge_entities", [])
	var payload_bridge_entities_size: int = 0
	if typeof(raw_bridge_entities) == TYPE_ARRAY:
		payload_bridge_entities_size = (raw_bridge_entities as Array).size()
	var payload_scene_id_canonical: String = ownership_ids["scene_id"]
	var bridge_scene_id_canonical: String = ownership_ids["bridge_entities_scene_id"]

	print("[Main][SNAPSHOT_HANDSHAKE] payload.keys: ", payload.keys())
	print("[Main][SNAPSHOT_HANDSHAKE] payload.scene_id: ", payload_scene_id_canonical)
	print("[Main][SNAPSHOT_HANDSHAKE] payload.bridge_entities.size: ", payload_bridge_entities_size)
	print("[Main][SNAPSHOT_HANDSHAKE] payload.bridge_entities_scene_id: ", bridge_scene_id_canonical)
	print("[Main][SNAPSHOT_HANDSHAKE] expected: ", _expected_snapshot_scene_id_canonical)
	print("[TRACE_SCENE030][MAIN_SNAPSHOT_HANDSHAKE] payload.scene_id=", payload_scene_id_canonical, " bridge_entities_scene_id=", bridge_scene_id_canonical, " bridge_entities=", payload_bridge_entities_size, " expected=", _expected_snapshot_scene_id_canonical, " token=", token, " bouncer_state=", bouncer.current_state)

	if not _snapshot_payload_matches_expected_scene(payload):
		print("[Main][SNAPSHOT_HANDSHAKE] stale/unowned snapshot rejected; polling again")
		get_tree().create_timer(0.2).timeout.connect(_fetch_snapshot_with_token.bind(token))
		return
	_mark_load_timing("snapshot ownership matched", payload_scene_id_canonical)

	# Store the owned snapshot before emitting SNAPSHOT_SYNCED.
	# This prevents a resumed await from hydrating against the previous payload.
	_active_snapshot_payload = payload.duplicate(true)
	_accept_scene_load_stamp(payload)
	_awaiting_scene_snapshot_sync = false

	# Validate snapshot sync via Bouncer!
	var success = bouncer.snapshot_synced(payload_scene_id_canonical, token)
	if not success:
		return


func _extract_snapshot_payload(snapshot_data: Dictionary) -> Dictionary:
	var payload_v: Variant = snapshot_data.get("payload", {})
	if typeof(payload_v) == TYPE_DICTIONARY:
		return payload_v as Dictionary
	return {}


func _snapshot_ownership_ids(payload: Dictionary) -> Dictionary:
	var raw_scene_id: Variant = payload.get("scene_id")
	var raw_bridge_id: Variant = payload.get("bridge_entities_scene_id")
	if typeof(raw_scene_id) != TYPE_STRING or typeof(raw_bridge_id) != TYPE_STRING:
		if not _snapshot_ownership_type_reported:
			_snapshot_ownership_type_reported = true
			print("[Main][SNAPSHOT_OWNERSHIP] rejected field types: scene_id=", type_string(typeof(raw_scene_id)), " bridge_entities_scene_id=", type_string(typeof(raw_bridge_id)))
		return {}
	var scene_id := _canonicalize_scene_id(raw_scene_id)
	var bridge_id := _canonicalize_scene_id(raw_bridge_id)
	if scene_id.is_empty() or bridge_id.is_empty():
		return {}
	return {"scene_id": scene_id, "bridge_entities_scene_id": bridge_id}

func _snapshot_payload_matches_expected_scene(payload: Dictionary) -> bool:
	var expected := _expected_snapshot_scene_id_canonical
	if expected.is_empty():
		return false

	var ownership_ids := _snapshot_ownership_ids(payload)
	if ownership_ids.is_empty():
		return false

	# Ownership remains mandatory even for a scene with zero bridge entities.
	return ownership_ids["scene_id"] == expected and ownership_ids["bridge_entities_scene_id"] == expected

func _inject_synced_entities(token: int) -> void:
	if not _transition_is_current(token):
		return

	# Perform the actual actor and entity spawn
	var payload = _active_snapshot_payload
	if payload.is_empty() or not _snapshot_payload_matches_expected_scene(payload):
		push_warning("[Main] Refusing entity hydration: active snapshot does not belong to expected scene")
		return

	var entities_present = payload.get("entities_present", [])
	var bridge_entities: Array = []

	if typeof(entities_present) == TYPE_ARRAY and not entities_present.is_empty():
		print("[Main] Using authoritative entities_present: ", entities_present.size())
		var idx := 0
		for raw_id in entities_present:
			var eid := String(raw_id)
			if not _is_spawnable_by_world_rules(eid):
				print("[Main] Skipping non-spawnable:", eid)
				continue
			bridge_entities.append({
				"entity_id": eid,
				"type": "character",
				"position": {
					"x": float((idx % 4) * 3),
					"y": 0.0,
					"z": float(idx / 4) * 3
				},
				"transform": {
					"scale": {
						"x": 0.5,
						"y": 1.8,
						"z": 0.5
					}
				},
				"color": {
					"r": 0.2,
					"g": 0.6,
					"b": 1.0
				}
			})
			idx += 1
	else:
		var raw_bridge_entities = payload.get("bridge_entities", [])
		if typeof(raw_bridge_entities) == TYPE_ARRAY:
			bridge_entities = raw_bridge_entities as Array
		var payload_bridge_entities_size: int = 0
		if typeof(raw_bridge_entities) == TYPE_ARRAY:
			payload_bridge_entities_size = (raw_bridge_entities as Array).size()
		print("[Main][SNAPSHOT_HANDSHAKE] payload.keys: ", payload.keys())
		print("[Main][SNAPSHOT_HANDSHAKE] payload.scene_id: ", payload.get("scene_id", "<missing>"))
		print("[Main][SNAPSHOT_HANDSHAKE] payload.bridge_entities.size: ", payload_bridge_entities_size)
		print("[Main][SNAPSHOT_HANDSHAKE] payload.bridge_entities_scene_id: ", payload.get("bridge_entities_scene_id", "<missing>"))
		print("[Main][SNAPSHOT_HANDSHAKE] _expected_snapshot_scene_id: ", _expected_snapshot_scene_id)
		print("[Main][SNAPSHOT_HANDSHAKE] _expected_snapshot_scene_id_canonical: ", _expected_snapshot_scene_id_canonical)
		print("[Main] Fallback bridge entities count: ", bridge_entities.size())

	# Decoupled entity hydration pass
	print("[TRACE_SCENE030][MAIN_HYDRATION_INPUT] expected=", _expected_snapshot_scene_id_canonical, " payload.scene_id=", payload.get("scene_id", "<missing>"), " bridge_entities=", bridge_entities.size(), " token=", token)
	if bridge_entities.is_empty():
		print("[Main] WARNING: 0 entities loaded; terrain-only scene active")
	else:
		# Clear existing actors
		for child in actors.get_children():
			child.queue_free()
		
		# Spawn each bridge entity with its ACTUAL position
		var spawn_attempted := 0
		var spawned := 0
		var skipped_empty_id := 0
		var skipped_duplicate := 0
		var skipped_non_spawnable := 0
		var skipped_missing_position := 0

		for entity_data in bridge_entities:
			if typeof(entity_data) != TYPE_DICTIONARY:
				skipped_empty_id += 1
				continue

			var entity_dict: Dictionary = entity_data as Dictionary
			var eid: String = String(entity_dict.get("entity_id", entity_dict.get("id", "")))
			if eid.is_empty():
				skipped_empty_id += 1
				continue
			if entity_dict.has("placement") or entity_dict.has("construction_solids"):
				continue  # Trixel construction is presented by _present_scene_placements/_architecture, never as actors
			if not DEBUG_SPAWN_ALL_BRIDGE_ENTITIES and not _is_spawnable_by_world_rules(eid):
				skipped_non_spawnable += 1
				continue
			if actors.get_node_or_null(eid) != null:
				skipped_duplicate += 1
				continue

			var pos_data := _entity_position_dict(entity_dict)
			if pos_data.is_empty():
				skipped_missing_position += 1
				continue

			spawn_attempted += 1
			_spawn_bridge_entity(entity_dict)
			if actors.get_node_or_null(eid) != null:
				spawned += 1

		print("[Main][BRIDGE_SPAWN_SUMMARY] bridge_entities total: ", bridge_entities.size())
		print("[Main][BRIDGE_SPAWN_SUMMARY] spawn attempted: ", spawn_attempted)
		print("[Main][BRIDGE_SPAWN_SUMMARY] spawned: ", spawned)
		print("[TRACE_SCENE030][MAIN_ACTOR_HYDRATION_RESULT] expected=", _expected_snapshot_scene_id_canonical, " bridge_entities=", bridge_entities.size(), " spawn_attempted=", spawn_attempted, " spawned=", spawned, " skipped_empty_id=", skipped_empty_id, " skipped_duplicate=", skipped_duplicate, " skipped_non_spawnable=", skipped_non_spawnable, " skipped_missing_position=", skipped_missing_position)
		print("[Main][BRIDGE_SPAWN_SUMMARY] skipped_empty_id: ", skipped_empty_id)
		print("[Main][BRIDGE_SPAWN_SUMMARY] skipped_duplicate: ", skipped_duplicate)
		print("[Main][BRIDGE_SPAWN_SUMMARY] skipped_non_spawnable: ", skipped_non_spawnable)
		print("[Main][BRIDGE_SPAWN_SUMMARY] skipped_missing_position: ", skipped_missing_position)
		
		if not _bounds_initialized:
			_generate_fallback_bounds_from_renderer()

		_inject_entities_into_renderer(bridge_entities)
	
	# Transition bouncer and finalize transition flow in BOTH cases
	_mark_load_timing("actors hydrated", bouncer.expected_scene_id)
	bouncer.entity_pass_attempted(bouncer.expected_scene_id, token)
	bouncer.scene_ready(bouncer.expected_scene_id, token)
	_mark_load_timing("scene ready", bouncer.expected_scene_id)
	_on_world_built()

func _on_world_built():
	world_ready = true
	_reconcile_presentation_activation_observation()

func _entity_position_dict(entity_data: Dictionary) -> Dictionary:
	var position_v: Variant = entity_data.get("position")
	if typeof(position_v) == TYPE_DICTIONARY:
		return position_v as Dictionary

	var transform_v: Variant = entity_data.get("transform")
	if typeof(transform_v) == TYPE_DICTIONARY:
		var transform: Dictionary = transform_v as Dictionary
		var transform_position_v: Variant = transform.get("position")
		if typeof(transform_position_v) == TYPE_DICTIONARY:
			return transform_position_v as Dictionary

	return {}

func _inject_entities_into_renderer(entities: Array) -> void:
	var rt := semantic_renderer.get_node_or_null("RuntimeEntities")
	if rt == null:
		push_warning("[Main] SemanticRenderer/RuntimeEntities not found — skipping entity injection")
		return

	for entity_data in entities:
		var eid: String = String(entity_data.get("entity_id", ""))
		if entity_data.has("placement") or entity_data.has("construction_solids"):
			continue  # presented by _present_scene_placements / _present_scene_architecture
		if not _is_spawnable_by_world_rules(eid):
			continue

		# Skip if the asset-manifest path already placed this entity in actors
		if actors.get_node_or_null(eid) != null:
			continue

		# Skip if already injected (e.g. snapshot polled twice)
		if rt.get_node_or_null(eid) != null:
			continue

		var pd = _entity_position_dict(entity_data)
		var pos := Vector3(float(pd.get("x", 0.0)), float(pd.get("y", 0.0)), float(pd.get("z", 0.0)))

		var sd = entity_data.get("transform", {}).get("scale", {"x": 0.25, "y": 0.9, "z": 0.25})
		var scale := Vector3(float(sd.get("x", 0.25)), float(sd.get("y", 0.9)), float(sd.get("z", 0.25)))

		var cd = entity_data.get("color", {"r": 0.2, "g": 0.6, "b": 1.0})
		var color := Color(float(cd.get("r", 0.2)), float(cd.get("g", 0.6)), float(cd.get("b", 1.0)))

		var marker := MeshInstance3D.new()
		marker.name = eid
		var cap := CapsuleMesh.new()
		cap.radius = scale.x
		cap.height = scale.y * 2.0
		marker.mesh = cap
		var mat := StandardMaterial3D.new()
		mat.albedo_color = color
		marker.material_override = mat

		var original_pos: Vector3 = pos

		if _bounds_initialized:
			pos = _clamp_to_aabb(pos, playable_bounds)
			if pos != original_pos:
				print("[Main] Clamped actor ", eid, " from ", original_pos, " to ", pos)

		marker.position = pos
		rt.add_child(marker)
		print("[Main] Injected into renderer: ", eid, " at ", pos)

func _spawn_bridge_entity(data: Dictionary) -> void:
	var entity_id := String(data.get("entity_id", data.get("id", "")))
	if entity_id.is_empty():
		return
	if actors.get_node_or_null(entity_id) != null:
		print("[Main] Actor already exists, skipping duplicate: ", entity_id)
		return

	var entity_type := String(data.get("type", data.get("entity_type", "unknown")))
	var pos_data := _entity_position_dict(data)
	var pos := Vector3(
		float(pos_data.get("x", 0.0)),
		float(pos_data.get("y", 0.0)),
		float(pos_data.get("z", 0.0))
	)
	var color_data: Dictionary = data.get("color", {"r": 0.2, "g": 0.6, "b": 1.0})
	var scale_data: Dictionary = data.get("transform", {}).get("scale", {"x": 0.5, "y": 1.8, "z": 0.5})
	
	var mode = "procedural_capsule"
	var scene_path = ""
	var active_cfg = {}
	
	# Check asset manifest for resolution
	if not active_asset_manifest.is_empty():
		var entity_cfg = active_asset_manifest.get("entities", {}).get(entity_id, {})
		var type_cfg = active_asset_manifest.get("types", {}).get(entity_type, {})
		var fallback_cfg = active_asset_manifest.get("fallback", {}).get("entity", {})
		
		if not entity_cfg.is_empty():
			active_cfg = entity_cfg
		elif not type_cfg.is_empty():
			active_cfg = type_cfg
		elif not fallback_cfg.is_empty():
			active_cfg = fallback_cfg
			
		if not active_cfg.is_empty():
			mode = active_cfg.get("mode", mode)
			scene_path = active_cfg.get("path", "")
			if active_cfg.has("color"):
				var c = active_cfg["color"]
				color_data = {"r": c[0], "g": c[1], "b": c[2]}
			if active_cfg.has("scale"):
				var s = active_cfg["scale"]
				scale_data = {"x": s[0], "y": s[1], "z": s[2]}
			
	if mode == "scene" and scene_path != "":
		var packed_scene = load(scene_path)
		if packed_scene:
			var instance = packed_scene.instantiate()
			instance.name = entity_id
			instance.position = pos
			# Mapped scenes that build themselves from their manifest entry (e.g. Codex kit pieces) get it here.
			if instance.has_method("apply_asset"):
				instance.apply_asset(active_cfg, data)
			actors.add_child(instance)
			print("[Main] Spawned mapped scene: ", entity_id, " from ", scene_path)
			return
		else:
			print("[Main] Failed to load mapped scene: ", scene_path, " falling back to capsule.")
	
	# FALLBACK: Create simple interactive placeholder actor.
	# This lives under $World/Actors, separate from the renderer marker lane.
	var actor := Node3D.new()
	actor.name = entity_id
	actor.position = pos

	var capsule := MeshInstance3D.new()
	capsule.name = "Capsule"

	var mesh := CapsuleMesh.new()
	mesh.radius = float(scale_data.get("x", 0.5))
	mesh.height = float(scale_data.get("y", 1.8))
	capsule.mesh = mesh

	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(
		float(color_data.get("r", 0.2)),
		float(color_data.get("g", 0.6)),
		float(color_data.get("b", 1.0)),
		1.0
	)
	capsule.material_override = mat

	actor.add_child(capsule)

	# Optional collision body for later interaction tests.
	# This does not move yet; it only gives the actor a physical body shape.
	var body := StaticBody3D.new()
	body.name = "Body"

	var collision := CollisionShape3D.new()
	collision.name = "Collision"

	var shape := CapsuleShape3D.new()
	shape.radius = mesh.radius
	shape.height = mesh.height
	collision.shape = shape

	body.add_child(collision)
	actor.add_child(body)

	actor.set_meta("entity_id", entity_id)
	actor.set_meta("entity_type", entity_type)
	actor.set_meta("source", "snapshot.bridge_entities")

	actors.add_child(actor)

	print("[Main] Spawned capsule actor: ", entity_id, " at ", pos)

func _disk_position_dict(entity_data: Dictionary) -> Dictionary:
	var position_v: Variant = entity_data.get("position")
	if typeof(position_v) == TYPE_DICTIONARY:
		return position_v as Dictionary
	if typeof(position_v) == TYPE_ARRAY:
		var position_a: Array = position_v as Array
		if position_a.size() >= 3:
			return {"x": float(position_a[0]), "y": float(position_a[1]), "z": float(position_a[2])}

	var transform_v: Variant = entity_data.get("transform")
	if typeof(transform_v) == TYPE_DICTIONARY:
		var transform: Dictionary = transform_v as Dictionary
		var transform_position_v: Variant = transform.get("position")
		if typeof(transform_position_v) == TYPE_DICTIONARY:
			return transform_position_v as Dictionary
		if typeof(transform_position_v) == TYPE_ARRAY:
			var transform_position_a: Array = transform_position_v as Array
			if transform_position_a.size() >= 3:
				return {"x": float(transform_position_a[0]), "y": float(transform_position_a[1]), "z": float(transform_position_a[2])}

	return {}

func _disk_color_dict(entity_data: Dictionary) -> Dictionary:
	var color_v: Variant = entity_data.get("color", {})
	if typeof(color_v) == TYPE_DICTIONARY:
		return color_v as Dictionary
	if typeof(color_v) == TYPE_STRING:
		var color := Color(String(color_v))
		return {"r": color.r, "g": color.g, "b": color.b}
	return {"r": 0.2, "g": 0.6, "b": 1.0}

func _disk_normalize_bridge_entity(entity_data: Dictionary) -> Dictionary:
	var normalized := entity_data.duplicate(true)
	var pos := _disk_position_dict(entity_data)
	if not pos.is_empty():
		normalized["position"] = pos
	var transform_v: Variant = normalized.get("transform", {})
	var transform: Dictionary = {}
	if typeof(transform_v) == TYPE_DICTIONARY:
		transform = transform_v as Dictionary
	if not transform.has("scale"):
		transform["scale"] = {"x": 0.5, "y": 1.8, "z": 0.5}
	if not pos.is_empty() and not transform.has("position"):
		transform["position"] = pos
	normalized["transform"] = transform
	normalized["color"] = _disk_color_dict(entity_data)
	return normalized

func hydrate_from_snapshot_payload(payload: Dictionary) -> void:
	if payload.is_empty():
		push_warning("[Main][DISK_HYDRATE] empty snapshot payload; nothing to hydrate")
		return

	var scene_id := _canonicalize_scene_id(String(payload.get("scene_id", "")))
	var bridge_scene_id := _canonicalize_scene_id(String(payload.get("bridge_entities_scene_id", "")))
	var bridge_entities_v: Variant = payload.get("bridge_entities", [])
	var bridge_entities: Array = []
	if typeof(bridge_entities_v) == TYPE_ARRAY:
		bridge_entities = bridge_entities_v as Array

	print("[Main][DISK_HYDRATE] scene_id=", scene_id, " bridge_entities_scene_id=", bridge_scene_id)
	print("[Main][DISK_HYDRATE] bridge_entities=", bridge_entities.size())

	# First disk-path proof intentionally hydrates capsules only: no Boot, no SimClient,
	# no Bouncer. Next gap after capsule proof: call Boot's layout-only entrypoint with
	# a minimal scene doc built from payload.world so WorldField terrain renders too.
	var world_v: Variant = payload.get("world", {})
	if typeof(world_v) == TYPE_DICTIONARY:
		var world: Dictionary = world_v as Dictionary
		var terrain_family := String(world.get("terrain_family", "cosmic"))
		print("[Main][DISK_HYDRATE] terrain layout deferred; payload.world terrain_family=", terrain_family)

	if bridge_entities.is_empty():
		return

	# Disk hydration bypasses the live transition/receipt gates. Invalidate before
	# its first actor mutation and keep this route ineligible for live geometry.
	_accept_scene_load_stamp({})
	_invalidate_presentation_context("disk_hydration_replacement", {
		"active_route": "disk_hydration_ineligible",
		"expected_scene_id": scene_id,
		"bridge_entities_scene_id": bridge_scene_id,
		"transition_token": -1,
	})

	for child in actors.get_children():
		child.queue_free()

	var spawn_attempted := 0
	var spawned := 0
	var skipped_empty_id := 0
	var skipped_duplicate := 0
	var skipped_missing_position := 0

	for entity_data in bridge_entities:
		if typeof(entity_data) != TYPE_DICTIONARY:
			skipped_empty_id += 1
			continue

		var entity_dict: Dictionary = _disk_normalize_bridge_entity(entity_data as Dictionary)
		var eid := String(entity_dict.get("entity_id", entity_dict.get("id", "")))
		if eid.is_empty():
			skipped_empty_id += 1
			continue
		if actors.get_node_or_null(eid) != null:
			skipped_duplicate += 1
			continue
		if _entity_position_dict(entity_dict).is_empty():
			skipped_missing_position += 1
			continue

		spawn_attempted += 1
		_spawn_bridge_entity(entity_dict)
		if actors.get_node_or_null(eid) != null:
			spawned += 1

	print("[Main][DISK_HYDRATE] spawn_attempted=", spawn_attempted, " spawned=", spawned, " skipped_empty_id=", skipped_empty_id, " skipped_duplicate=", skipped_duplicate, " skipped_missing_position=", skipped_missing_position)

func _load_snapshot_from_disk(path: String) -> Dictionary:
	var open_path := path
	var file := FileAccess.open(open_path, FileAccess.READ)
	if file == null and not path.begins_with("res://"):
		open_path = "res://" + path
		file = FileAccess.open(open_path, FileAccess.READ)
	if file == null:
		push_error("[Main] Cannot open snapshot: " + path)
		return {}

	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("[Main][DISK_HYDRATE] snapshot root is not a dictionary: " + open_path)
		return {}

	var root: Dictionary = parsed as Dictionary
	var payload_v: Variant = root.get("payload", root)
	if typeof(payload_v) != TYPE_DICTIONARY:
		push_warning("[Main][DISK_HYDRATE] snapshot payload is not a dictionary: " + open_path)
		return {}
	return payload_v as Dictionary

func _input(event):
	if event is InputEventMouseMotion:
		handle_mouse_look(event)
	if event is InputEventKey and event.pressed and not event.echo:
		print("KEY:", event.keycode)
		if event.keycode == KEY_F9:
			var path := "pass_to_render/snapshots/scene.030_ummade_army.snapshot.json"
			hydrate_from_snapshot_payload(_load_snapshot_from_disk(path))
			return
		if event.keycode == KEY_TAB:
			return_to_scene_chooser()
			return
	if event is InputEventKey and event.pressed:
		if event.keycode == KEY_ESCAPE:
			Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		elif event.keycode == KEY_ENTER:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func return_to_scene_chooser():
	print("[Main] Showing Scene Chooser.")

	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

	if chooser_ui:
		chooser_ui.visible = true

	print("[Main] Scene chooser active; current scene/render state preserved.")

func _exit_tree() -> void:
	_invalidate_presentation_context("main_tree_exit")

func _process(delta: float) -> void:
	if world_ready and not dragon_spawned:
		spawn_dragon()

	handle_movement(delta)

func handle_movement(delta):
	if chooser_ui != null and chooser_ui.visible:
		return

	var camera := get_viewport().get_camera_3d()
	if not camera:
		return

	# Vertical movement: Ctrl + Up / Ctrl + Down
	if Input.is_key_pressed(KEY_CTRL) and Input.is_action_pressed("ui_up"):
		var new_pos: Vector3 = camera.global_position
		new_pos.y += vertical_speed * delta
		if _bounds_initialized:
			new_pos = _clamp_to_aabb(new_pos, camera_bounds)
		camera.global_position = new_pos
		return

	if Input.is_key_pressed(KEY_CTRL) and Input.is_action_pressed("ui_down"):
		var new_pos: Vector3 = camera.global_position
		new_pos.y -= vertical_speed * delta
		if _bounds_initialized:
			new_pos = _clamp_to_aabb(new_pos, camera_bounds)
		camera.global_position = new_pos
		return

	var dir := Vector3.ZERO

	if Input.is_action_pressed("ui_up"):
		dir -= camera.global_transform.basis.z
	if Input.is_action_pressed("ui_down"):
		dir += camera.global_transform.basis.z
	if Input.is_action_pressed("ui_left"):
		dir -= camera.global_transform.basis.x
	if Input.is_action_pressed("ui_right"):
		dir += camera.global_transform.basis.x

	dir.y = 0

	if dir.length() > 0:
		dir = dir.normalized()
		var new_pos: Vector3 = camera.global_position + dir * move_speed * delta

		if _bounds_initialized:
			new_pos = _clamp_to_aabb(new_pos, camera_bounds)

		camera.global_position = new_pos

func handle_mouse_look(event):
	var camera := get_viewport().get_camera_3d()
	if not camera:
		return

	yaw -= event.relative.x * mouse_sensitivity
	pitch -= event.relative.y * mouse_sensitivity

	# Clamp vertical rotation so you don't flip
	pitch = clamp(pitch, -1.5, 1.5)

	var basis := Basis()
	basis = Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch)

	camera.global_transform.basis = basis

func spawn_dragon():
	dragon_spawned = true

	var dragon := Node3D.new()
	dragon.name = "EngAIn_Dragon_Placeholder"

	var dragon_mat := StandardMaterial3D.new()
	dragon_mat.albedo_color = Color(0.8, 0.1, 0.1)

	var body := MeshInstance3D.new()
	var mesh := SphereMesh.new()
	mesh.radius = 0.8
	mesh.height = 1.6
	body.mesh = mesh
	body.material_override = dragon_mat
	dragon.add_child(body)

	var wing_l := MeshInstance3D.new()
	var wing_l_mesh := BoxMesh.new()
	wing_l_mesh.size = Vector3(1.8, 0.12, 0.6)
	wing_l.mesh = wing_l_mesh
	wing_l.position = Vector3(-1.2, 0.15, 0)
	wing_l.material_override = dragon_mat
	dragon.add_child(wing_l)

	var wing_r := MeshInstance3D.new()
	var wing_r_mesh := BoxMesh.new()
	wing_r_mesh.size = Vector3(1.8, 0.12, 0.6)
	wing_r.mesh = wing_r_mesh
	wing_r.position = Vector3(1.2, 0.15, 0)
	wing_r.material_override = dragon_mat
	dragon.add_child(wing_r)

	add_child(dragon)

	var camera := get_viewport().get_camera_3d()
	if camera:
		var forward := -camera.global_transform.basis.z
		dragon.global_position = camera.global_position + forward * 6.0 + Vector3(0, 2, 0)
		dragon.look_at(camera.global_position, Vector3.UP)
	else:
		dragon.global_position = Vector3(0, 2, -6)
	show_dragon_prompt(dragon)

func show_dragon_prompt(dragon):
	print("\n=== EngAIn Assistant ===")
	print("Let's build this damn world together.\n")
	print("1. Use my own assets")
	print("2. Generate assets")
	print("3. Use Trixel system")
	print("4. Let the world run\n")


# ===============================================================
# LIVE TRIXEL APPLICATION (EngAIn one-time grants)
# ===============================================================
# Godot testifies and executes; EngAInOS authorizes. Nothing here decides authority.

## Adopt the runtime load stamp of an accepted snapshot ({} when none). Any change
## releases every scene-bound Trixel node applied under another load, and first
## tells the runtime that the previous load is no longer being presented.
func _accept_scene_load_stamp(payload: Dictionary) -> void:
	var stamp: Variant = payload.get("scene_activation")
	var load := {}
	if stamp is Dictionary and stamp.get("runtime_instance_id") is String \
			and (typeof(stamp.get("load_seq")) == TYPE_INT or typeof(stamp.get("load_seq")) == TYPE_FLOAT) \
			and stamp.get("scene_id") is String:
		load = {"runtime_instance_id": stamp["runtime_instance_id"], "load_seq": int(stamp["load_seq"]), "scene_id": stamp["scene_id"]}
	if load == _accepted_scene_load:
		return
	if not _accepted_scene_load.is_empty():
		SimClient.report_presentation_observation(_accepted_scene_load, get_instance_id(), _presentation_local_generation, false)
	_accepted_scene_load = load
	var executor = _trixel32d_executor_or_null()
	if executor != null:
		executor.release_for_load(load)
	if world != null:  # placements are scene-bound like the terrain: a new load presents its own set
		for child in world.get_children():
			if String(child.name).begins_with("Trixel32DPlacements_") or String(child.name).begins_with("Trixel32DArchitecture_"):
				child.queue_free()


func _report_presentation_observation() -> void:
	if _accepted_scene_load.is_empty():
		return
	SimClient.report_presentation_observation(_accepted_scene_load, get_instance_id(),
		_presentation_local_generation, not _presentation_context_invalidated)


func _trixel32d_executor_or_null():
	if _trixel32d_executor == null:
		var key_file := OS.get_environment("ENGAIN_TRIXEL32D_GRANT_PUBLIC_KEY_FILE").strip_edges()
		var executor_id := SceneClient.executor_client_id()
		if key_file.is_empty() or executor_id.is_empty() or not FileAccess.file_exists(key_file):
			return null
		_trixel32d_executor = Trixel32DLiveExecutor.new(FileAccess.get_file_as_string(key_file), executor_id)
	return _trixel32d_executor


## After an EngAInOS (8765) restart: reload the rotated executor credential and grant key.
## Grants from the previous process stop verifying; applied nodes stay tracked.
func reload_trixel32d_credentials() -> void:
	SceneClient.reload_executor_credential()
	var executor = _trixel32d_executor_or_null()
	var key_file := OS.get_environment("ENGAIN_TRIXEL32D_GRANT_PUBLIC_KEY_FILE").strip_edges()
	if executor != null and FileAccess.file_exists(key_file):
		executor.set_grant_public_key(FileAccess.get_file_as_string(key_file))


## Declare which presentation node stands for an authority-declared Trixel parent.
func register_trixel32d_parent(parent_kind: String, parent_id: String, node: Node3D) -> void:
	_trixel32d_parent_nodes["%s|%s" % [parent_kind, parent_id]] = node


## Apply one EngAInOS authorization:
##   {decision_id, apply_id, artifact_sha256, authorization_path, payload_path}
## Consumes it at 8765 for a one-time grant, then applies through apply_live against
## the load and observation current *after* the await. Returns the executor report.
func apply_trixel32d_authorization(authorization: Dictionary) -> Dictionary:
	var executor = _trixel32d_executor_or_null()
	if executor == null:
		return _trixel32d_refusal("live executor is not configured (grant key or executor credential missing)")
	if _accepted_scene_load.is_empty() or _presentation_context_invalidated:
		return _trixel32d_refusal("no runtime load is being actively presented")
	# EngAIn compares this request's testimony with the latest report it holds.
	while SimClient.has_unsettled_observation_report():
		await SimClient.presentation_observation_reported
	var testimony := {
		"observed_load": _accepted_scene_load.duplicate(true),
		"main_instance_id": get_instance_id(),
		"local_generation": _presentation_local_generation,
		"presentation_active": true,
		"decision_id": authorization.get("decision_id"),
		"apply_id": authorization.get("apply_id"),
		"artifact_sha256": authorization.get("artifact_sha256"),
	}
	var consumed: Dictionary = await SceneClient.consume_trixel32d_authorization(testimony)
	if consumed.get("code") != 200:
		var errors: Variant = consumed.get("body", {}).get("errors")
		return _trixel32d_refusal("EngAInOS refused consumption (%s): %s" % [consumed.get("code"), errors])
	var grant: Dictionary = consumed["body"]
	# Anything may have changed during the await: present the *current* state.
	var current_load: Dictionary = {} if _presentation_context_invalidated else _accepted_scene_load
	var result: Dictionary = executor.apply_live(
		String(authorization.get("authorization_path", "")), String(grant.get("grant_json", "")),
		String(grant.get("grant_signature_b64", "")), String(authorization.get("payload_path", "")),
		_trixel32d_parent_nodes, current_load,
		{"main_instance_id": get_instance_id(), "local_generation": _presentation_local_generation})
	return result["report"]


## Terrain fields the active scene declares (scene doc "trixel32d_terrain":
## [{parent_kind, parent_id, application_slot_id}, ...]) are requested once per load:
## EngAInOS builds and authorizes each from its own WorldField data and scene truth;
## Godot only names the slot, then applies through the same grant path as any surface.
func _request_scene_terrain() -> void:
	var scene: Variant = _active_snapshot_payload.get("scene")
	var declared: Variant = scene.get("trixel32d_terrain") if scene is Dictionary else null
	if not declared is Array:
		declared = []
	# Scenes without terrain still request their construction (architecture, then the objects that stand on it).
	var constructs: bool = scene is Dictionary and (scene.get("architecture") is Dictionary or scene.get("placements") is Dictionary)
	if (declared.is_empty() and not constructs) or _accepted_scene_load.is_empty() \
			or _accepted_scene_load == _trixel32d_terrain_load:
		return
	_trixel32d_terrain_load = _accepted_scene_load.duplicate(true)
	var load := _trixel32d_terrain_load.duplicate(true)
	# 8765 checks this load against the observation Godot last reported to 8080.
	while SimClient.has_unsettled_observation_report():
		await SimClient.presentation_observation_reported
	for entry in declared:
		if not entry is Dictionary or not entry.get("parent_kind") is String or not entry.get("parent_id") is String \
				or not entry.get("application_slot_id") is String:
			push_error("[TRIXEL32D_TERRAIN] malformed trixel32d_terrain entry: %s" % JSON.stringify(entry))
			continue
		if _accepted_scene_load != load:
			return  # the scene changed while waiting; the new load requests its own terrain
		var key := "%s|%s" % [entry["parent_kind"], entry["parent_id"]]
		if not (_trixel32d_parent_nodes.get(key) is Node3D and is_instance_valid(_trixel32d_parent_nodes[key])):
			var mount := Node3D.new()
			mount.name = "Trixel32DTerrain_%s" % String(entry["parent_id"]).validate_node_name()
			world.add_child(mount)
			register_trixel32d_parent(entry["parent_kind"], entry["parent_id"], mount)
		var built: Dictionary = await SceneClient.request_trixel32d_field_build(entry["application_slot_id"])
		if built.get("code") != 200:
			print("[TRIXEL32D_TERRAIN] slot=%s build REFUSED (%s): %s" % [entry["application_slot_id"], built.get("code"),
				JSON.stringify(built.get("body", {}).get("errors"))])
			continue
		var body: Dictionary = built["body"]
		var entry_ledger: Dictionary = body.get("ledger_entry", {})
		var report: Dictionary = await apply_trixel32d_authorization({
			"decision_id": entry_ledger.get("decision_id"), "apply_id": entry_ledger.get("apply_id"),
			"artifact_sha256": entry_ledger.get("artifact_sha256"),
			"authorization_path": body["authorization_path"], "payload_path": body["payload_path"]})
		print("[TRIXEL32D_TERRAIN] slot=%s result=%s collision=%s error=%s" % [entry["application_slot_id"],
			report.get("result"), report.get("collision_applied"), report.get("first_blocking_error")])
		trixel32d_terrain_applied.emit(entry["application_slot_id"], report)
	if _accepted_scene_load == load:
		await request_scene_architecture()
	if _accepted_scene_load == load:
		await request_scene_placements()


## Ask EngAInOS to apply the placement set the active scene declares, then present what 8080 holds.
## Also the rebuild entry: applying again replaces the set in GodotSim and here, never duplicating it.
func request_scene_placements() -> Dictionary:
	var scene: Variant = _active_snapshot_payload.get("scene")
	var block: Variant = scene.get("placements") if scene is Dictionary else null
	if not block is Dictionary or not block.get("application_slot_id") is String:
		return {}
	var slot := String(block["application_slot_id"])
	var load := _accepted_scene_load.duplicate(true)
	var applied: Dictionary = await SceneClient.request_trixel32d_placement_apply(slot)
	var report := {"result": "REFUSED", "code": applied.get("code"), "errors": applied.get("body", {}).get("errors")}
	if applied.get("code") == 200 and _accepted_scene_load == load:
		report = await _present_scene_placements(slot, load)
	print("[TRIXEL32D_PLACEMENTS] slot=%s result=%s count=%s errors=%s" % [slot, report.get("result"),
		report.get("count"), JSON.stringify(report.get("errors"))])
	trixel32d_placements_applied.emit(slot, report)
	return report


## Ask EngAInOS to build the architecture the active scene declares, then present what 8080 holds.
## Placements on built surfaces are requested after this: EngAInOS places them on the solids GodotSim holds.
func request_scene_architecture() -> Dictionary:
	var scene: Variant = _active_snapshot_payload.get("scene")
	var block: Variant = scene.get("architecture") if scene is Dictionary else null
	if not block is Dictionary or not block.get("application_slot_id") is String:
		return {}
	var slot := String(block["application_slot_id"])
	var load := _accepted_scene_load.duplicate(true)
	var applied: Dictionary = await SceneClient.request_trixel32d_architecture_apply(slot)
	var report := {"result": "REFUSED", "code": applied.get("code"), "errors": applied.get("body", {}).get("errors")}
	if applied.get("code") == 200 and _accepted_scene_load == load:
		var payload: Variant = await _runtime_snapshot_for(load)
		report = payload if payload is Dictionary and payload.has("result") else _present_scene_architecture(slot, payload)
	print("[TRIXEL32D_ARCHITECTURE] slot=%s result=%s count=%s errors=%s" % [slot, report.get("result"),
		report.get("count"), JSON.stringify(report.get("errors"))])
	trixel32d_architecture_applied.emit(slot, report)
	return report


## Present the slot's built parts exactly as the runtime holds them: Trixel's solids drawn, GodotSim's records solid.
func _present_scene_architecture(slot: String, payload: Dictionary) -> Dictionary:
	var mount_name := "Trixel32DArchitecture_%s" % slot.validate_node_name()
	var mount: Node3D = world.get_node_or_null(mount_name)
	if mount == null:
		mount = Node3D.new()
		mount.name = mount_name
		world.add_child(mount)
	for child in mount.get_children():  # the runtime's parts replace the presented ones
		mount.remove_child(child)
		child.queue_free()
	var held: Dictionary = _runtime_spatial_entities(payload)
	var ids: Array = []
	for entity in payload.get("bridge_entities", []):
		if not entity is Dictionary or not entity.get("construction_solids") is Array \
				or String((entity.get("construction", {}) as Dictionary).get("application_slot_id", "")) != slot:
			continue
		var eid := String(entity["entity_id"])
		var spatial: Variant = held.get(eid)
		if not spatial is Dictionary or not spatial.get("collision") is Array:
			return {"result": "REFUSED", "errors": ["runtime holds no collision record for %s" % eid]}
		var node: Node3D = Trixel32DBuiltPart.new()
		mount.add_child(node)
		if not node.present(entity, spatial["collision"]):
			return {"result": "REFUSED", "errors": ["%s: runtime solids are not known shapes" % eid]}
		ids.append(eid)
	return {"result": "APPLIED", "count": ids.size(), "entity_ids": ids}


## The runtime's snapshot payload for `load`, or {"result": "REFUSED", ...} when unavailable or for another load.
func _runtime_snapshot_for(load: Dictionary) -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	var err := http.request(SimClient.sim_base.rstrip("/") + "/snapshot")
	if err != OK:
		http.queue_free()
		return {"result": "REFUSED", "errors": ["snapshot request failed to start: %s" % err]}
	var result: Array = await http.request_completed
	http.queue_free()
	var envelope: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	var payload: Variant = envelope.get("payload", envelope) if envelope is Dictionary else null
	if result[1] != 200 or not payload is Dictionary:
		return {"result": "REFUSED", "errors": ["runtime snapshot unavailable (%s)" % result[1]]}
	var stamp: Variant = payload.get("scene_activation")
	if not stamp is Dictionary or String(stamp.get("scene_id", "")) != String(load.get("scene_id", "")) \
			or String(stamp.get("runtime_instance_id", "")) != String(load.get("runtime_instance_id", "")) \
			or int(stamp.get("load_seq", -1)) != int(load.get("load_seq", -2)) or _accepted_scene_load != load:
		return {"result": "REFUSED", "errors": ["runtime snapshot belongs to another scene load"]}
	return payload


## Present the slot's placed entities exactly as the runtime holds them (GodotSim is the authority).
func _present_scene_placements(slot: String, load: Dictionary) -> Dictionary:
	var payload: Dictionary = await _runtime_snapshot_for(load)
	if payload.has("result"):
		return payload
	var mount_name := "Trixel32DPlacements_%s" % slot.validate_node_name()
	var mount: Node3D = world.get_node_or_null(mount_name)
	if mount == null:
		mount = Node3D.new()
		mount.name = mount_name
		world.add_child(mount)
	for child in mount.get_children():  # the runtime's set replaces the presented one
		mount.remove_child(child)
		child.queue_free()
	var registry: Dictionary = active_asset_manifest.get("entities", {}) if active_asset_manifest is Dictionary else {}
	var held: Dictionary = _runtime_spatial_entities(payload)
	var ids: Array = []
	for entity in payload.get("bridge_entities", []):
		if not entity is Dictionary or not entity.get("placement") is Dictionary \
				or String((entity.get("construction", {}) as Dictionary).get("application_slot_id", "")) != slot:
			continue
		var eid := String(entity["entity_id"])
		var spatial: Variant = held.get(eid)
		if not spatial is Dictionary or not spatial.get("collision", []) is Array:
			return {"result": "REFUSED", "errors": ["runtime holds no collision record for %s" % eid]}
		var ref: Variant = entity.get("asset_ref")
		var asset: Dictionary = registry.get(ref, {}) if ref is String else {}
		var node: Node3D = Trixel32DPlacedObject.new()
		mount.add_child(node)
		if not node.present(entity, asset, spatial.get("collision", [])):
			return {"result": "REFUSED", "errors": ["%s: runtime collision record is not a known shape" % eid]}
		ids.append(eid)
	return {"result": "APPLIED", "count": ids.size(), "entity_ids": ids}


## GodotSim's own spatial entries (snapshot.spatial.entities): the collision records Godot presents unchanged.
func _runtime_spatial_entities(payload: Dictionary) -> Dictionary:
	var spatial: Variant = payload.get("spatial")
	var entities: Variant = spatial.get("entities") if spatial is Dictionary else null
	return entities if entities is Dictionary else {}


func _trixel32d_refusal(reason: String) -> Dictionary:
	return {"result": "REJECTED", "first_blocking_error": reason, "runtime_application_completed": false}

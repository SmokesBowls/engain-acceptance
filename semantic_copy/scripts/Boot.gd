extends Node

# Legacy-route lifecycle observation only. This does not grant application authority.
signal presentation_context_invalidated(reason: String, previous_scene_id: String, proposed_scene_id: String)

@export var headless_timeout_sec: float = 8.0
@export var preferred_scene_id: String = ""
@export var auto_load_on_ready: bool = false
@export var auto_issue_look: bool = true
@export var auto_request_snapshot: bool = true
@export var render_policy_path: String = "res://render_policy.json"
@export_enum("from_file", "atlas_2d", "recipe_3d", "composer_2_3d", "custom_upload") var render_policy_default_override: String = "from_file"

var _render_policy: RenderPolicy = null
@onready var chapter_output: RichTextLabel = get_tree().current_scene.get_node_or_null("UI/ChapterOutput")

var _entity_nodes: Dictionary = {}
var _current_scene_id: String = ""
var _runtime_scene_ready: bool = false
var _current_scene_doc: Dictionary = {}
var _last_embodiment_poll_msec: int = 0
var _accept_scene_from_signal: bool = true
var suppress_look_during_hydration: bool = false
var suppress_embodiment_poll_during_hydration: bool = false

const SemanticActorScene := preload("res://entities/SemanticActor.tscn")
const TrixelEnvironmentPlanner := preload("res://trixel/TrixelEnvironmentPlanner.gd")
const DEFAULT_RENDER_PLAN := {
	"render_mode": "planar_sprite",
	"plane_mode": "vertical",
	"size_world": [1.0, 1.8],
	"depth_bias": 0.0,
	"shadow_mode": "projected",
	"collision_profile": "character_medium",
	"interaction_radius": 1.5,
	"flip_x": false,
}

const TYPE_RENDER_PROFILES := {
	"character": {
		"size_world": [1.0, 1.8],
		"collision_profile": "character_medium",
		"shadow_mode": "projected",
	},
	"npc": {
		"size_world": [1.0, 1.8],
		"collision_profile": "character_medium",
		"shadow_mode": "projected",
	},
	"enemy": {
		"size_world": [1.2, 2.0],
		"collision_profile": "character_large",
		"shadow_mode": "projected",
	},
	"item": {
		"size_world": [0.5, 0.5],
		"collision_profile": "item_small",
		"shadow_mode": "off",
		"plane_mode": "ground",
	},
	"building": {
		"size_world": [4.0, 3.0],
		"collision_profile": "building_medium",
		"shadow_mode": "full",
	},
	"trigger": {
		"size_world": [1.0, 1.0],
		"collision_profile": "trigger",
		"shadow_mode": "off",
	},
}


const WORLD_RULES_PATH := "/home/mytruelove/Desktop/burdens_of_a_forgotten_past/EngAIn/tier1/engainos/assets/world_rules.json"
const SEM_ENV_EXTRACTOR_SCRIPT := "/home/mytruelove/Desktop/burdens_of_a_forgotten_past/EngAIn/tier3/mettaext/semantic_environment_extractor.py"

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
		push_error("[world_rules] JSON parse failed at line %d: %s" % [json.get_error_line(), json.get_error_message()])
		return

	var data = json.data
	if typeof(data) != TYPE_DICTIONARY:
		push_error("[world_rules] root is not a Dictionary")
		return

	var entities = data.get("entities", {})
	if typeof(entities) != TYPE_DICTIONARY:
		push_error("[world_rules] missing entities dictionary")
		return

	_world_rules_entities = entities
	print("[world_rules] Godot loaded entities: ", _world_rules_entities.size())


func _world_rule_entry(entity_id: String) -> Dictionary:
	if _world_rules_entities.has(entity_id):
		return _world_rules_entities[entity_id]

	var lower_id := entity_id.to_lower()
	for key in _world_rules_entities.keys():
		if String(key).to_lower() == lower_id:
			return _world_rules_entities[key]

	return {}


func _is_spawnable_by_world_rules(entity_id: String) -> bool:
	var entry := _world_rule_entry(entity_id)
	if entry.is_empty():
		print("[world_rules] UNKNOWN blocked from spawn: ", entity_id)
		return false

	if not bool(entry.get("spawnable", false)):
		print("[world_rules] non-spawnable blocked: ", entity_id)
		return false

	if String(entry.get("render_as", "none")) == "none":
		print("[world_rules] render_as=none blocked: ", entity_id)
		return false

	return true



func _ready() -> void:
	if Engine.is_editor_hint():
		return
	add_to_group("engain_boot")
	print("[boot][LOAD_GUARD] ready path=", get_path(), " instance=", get_instance_id(), " in_group=", is_in_group("engain_boot"))
	_load_world_rules()

	# 🛡️ Hydrate centralized semantic ABI cache before any terrain planning/rendering
	var bindings_path := "res://primitive_vocabulary_bindings.json"
	TrixelEnvironmentPlanner.initialize_vocabulary_bindings(bindings_path)

	_render_policy = RenderPolicy.from_json_file(render_policy_path)
	if render_policy_default_override != "from_file":
		_render_policy.default_render_mode = render_policy_default_override
		print("[boot] RenderPolicy default override (Inspector): %s" % render_policy_default_override)

	await get_tree().process_frame
	if chapter_output:
		chapter_output.text = "UI OUTPUT READY\n"
	
	SceneClient.request_failed.connect(_on_api_fail)
	SceneClient.scenes_listed.connect(_on_scenes_listed)
	SceneClient.scene_loaded.connect(_on_scene_loaded)

	SimClient.sim_failed.connect(_on_sim_fail)
	SimClient.sim_response.connect(_on_sim_response)

	var query_node: LineEdit = get_node_or_null("UI/Control/SearchRow/Query")
	var go_node: Button = get_node_or_null("UI/Control/SearchRow/Go")
	if query_node != null:
		query_node.text_submitted.connect(_on_query_submitted)
		query_node.text = preferred_scene_id
	if go_node != null:
		go_node.pressed.connect(_on_go_pressed)

	if auto_load_on_ready:
		if preferred_scene_id != "":
			print("[boot] Loading preferred scene: %s" % preferred_scene_id)
			SceneClient.load_scene(preferred_scene_id)
		else:
			print("[boot] Listing available scenes...")
			SceneClient.list_scenes()

	if DisplayServer.get_name() == "headless" and headless_timeout_sec > 0.0:
		get_tree().create_timer(headless_timeout_sec).timeout.connect(func() -> void:
			push_warning("Headless safety timeout reached; quitting.")
			get_tree().quit()
		)

func _process(_delta: float) -> void:
	if suppress_embodiment_poll_during_hydration:
		return

	# Check for pending embodiment contracts every 2 seconds.
	var now_msec: int = Time.get_ticks_msec()
	if now_msec - _last_embodiment_poll_msec >= 2000:
		_last_embodiment_poll_msec = now_msec
		SimClient.fetch_pending_embodiment_contract()

func _on_query_submitted(text: String) -> void:
	var scene_id: String = text.strip_edges()
	if scene_id == "":
		SceneClient.list_scenes()
		return

	preferred_scene_id = scene_id
	print("[boot] Manual load requested: %s" % scene_id)
	SceneClient.load_scene(scene_id)

func _on_go_pressed() -> void:
	var query_node: LineEdit = get_node_or_null("UI/Control/SearchRow/Query")
	if query_node == null:
		return
	_on_query_submitted(query_node.text)

func _on_scenes_listed(scenes: Array) -> void:
	print("[boot] list_scenes → %d scenes" % scenes.size())
	if scenes.is_empty():
		push_warning("No scenes available from SceneClient.")
		return

	print("[boot] Scene library available. Waiting for Scene Chooser UI to trigger load.")
	# DISABLED: We no longer auto-load the first scene.
	# var chosen_scene_id: String = preferred_scene_id
	# if chosen_scene_id == "" or not scenes.has(chosen_scene_id):
	# 	chosen_scene_id = String(scenes[0])
	# print("[boot] Fetching scene: %s" % chosen_scene_id)
	# SceneClient.load_scene(chosen_scene_id)

func _prepare_scene_layout_doc(scene_id: String, scene: Dictionary) -> Dictionary:
	var canonical_id := canonical_scene_id(scene_id)
	_runtime_scene_ready = false
	_current_scene_id = canonical_id
	print("[boot] Scene payload received from scene server: %s" % scene_id)
	print("[Boot] received payload scene_id: ", scene.get("scene_id", "NO_SCENE_ID"))
	print("[Boot] received payload title: ", scene.get("title", "NO_TITLE"))

	var runtime_scene_doc: Dictionary = _adapt_scene_server_payload_to_runtime_doc(canonical_id, scene)
	_apply_semantic_environment_inference(runtime_scene_doc)
	_current_scene_doc = runtime_scene_doc

	var trixel_plan: Dictionary = TrixelEnvironmentPlanner.plan(runtime_scene_doc)
	if trixel_plan.has("terrain_grid"):
		runtime_scene_doc["terrain_grid"] = trixel_plan["terrain_grid"]
	if trixel_plan.has("prop_placements"):
		runtime_scene_doc["prop_placements"] = trixel_plan["prop_placements"]
	if trixel_plan.has("landmark_nodes"):
		runtime_scene_doc["landmark_nodes"] = trixel_plan["landmark_nodes"]

	# --- OVERRIDE: INJECT STATeless TREATY TERRAIN IF AVAILABLE ---
	var current_scene_id: String = String(runtime_scene_doc.get("scene_id", ""))

	if current_scene_id == "scene.proof.001":
		print("[boot] Scene matched treaty proof. Overriding terrain_grid with strictly structured treaty data.")
		var proof_plan_path := "/home/mytruelove/Desktop/burdens_of_a_forgotten_past/EngAIn/.engain_cache/terrain_plans/scene.proof.001_worldfield_plan.json"
		var treaty_bundle: Dictionary = TrixelEnvironmentPlanner.load_treaty_terrain_plan(proof_plan_path)

		if not treaty_bundle.is_empty() and treaty_bundle.has("terrain_grid"):
			runtime_scene_doc["terrain_grid"] = treaty_bundle["terrain_grid"]

	var segs_v: Variant = runtime_scene_doc.get("segments", [])
	var seg_count: int = 0
	if typeof(segs_v) == TYPE_ARRAY:
		seg_count = (segs_v as Array).size()

	print("[boot] Adapted runtime scene doc: %s (%d segments)" % [canonical_id, seg_count])

	_apply_environment_from_scene_doc(runtime_scene_doc)
	return runtime_scene_doc

func accept_main_owned_scene_for_layout(scene_id: String, scene: Dictionary) -> void:
	var canonical_id := canonical_scene_id(scene_id)
	print("[boot][LOAD_GUARD] accepting Main-owned scene for layout only: ", canonical_id)
	_prepare_scene_layout_doc(canonical_id, scene)
	print("[boot][LOAD_GUARD] Main-owned layout applied without runtime repost: ", canonical_id)

func _on_scene_loaded(scene_id: String, scene: Dictionary) -> void:
	print(
		"[boot][LOAD_GUARD] _on_scene_loaded entered path=",
		get_path(),
		" instance=",
		get_instance_id(),
		" accept=",
		_accept_scene_from_signal,
		" scene=",
		scene_id
	)

	if not _accept_scene_from_signal:
		print("[boot][LOAD_GUARD] ignored SceneClient.scene_loaded for Main-owned load: ", scene_id)
		return

	# Emit synchronously after route acceptance and before layout mutation.
	presentation_context_invalidated.emit("legacy_boot_replacement", _current_scene_id, canonical_scene_id(scene_id))
	var runtime_scene_doc: Dictionary = _prepare_scene_layout_doc(scene_id, scene)
	SimClient.load_scene_doc(runtime_scene_doc)

func _on_sim_response(kind: String, payload: Dictionary) -> void:
	var inner: Dictionary = payload

	if payload.has("payload"):
		var payload_v: Variant = payload.get("payload")
		if typeof(payload_v) == TYPE_DICTIONARY:
			inner = payload_v as Dictionary

	match kind:
		"embodiment_contract":
			var contract_v: Variant = inner.get("contract")

			if typeof(contract_v) == TYPE_DICTIONARY:
				var contract: Dictionary = contract_v

				if not contract.is_empty():
					var renderer := _get_semantic_renderer()

					if renderer != null and renderer.has_method("apply_embodiment_contract"):
						renderer.apply_embodiment_contract(contract)

		"scene/load":
			var sid: String = String(inner.get("scene_id", "?"))
			sid = canonical_scene_id(sid)
			if sid == _current_scene_id:
				_runtime_scene_ready = true
				print("[boot] runtime scene commit confirmed: %s" % sid)
			print("[boot] sim scene/load → %s" % sid)

			if suppress_look_during_hydration or _main_owns_snapshot_hydration():
				print("[boot][LOAD_GUARD] look suppressed during Main-owned snapshot hydration: %s" % sid)
				return

			print("[boot] forcing look command now...")
			SimClient.command("look")

		"snapshot":
			if not _runtime_scene_ready:
				return
			print("[boot] snapshot received (ignored for actor spawn in this branch)")
		
		"command":
			if not _runtime_scene_ready:
				return
			var cmd_type: String = String(inner.get("type", ""))

			if cmd_type == "result":
				_print_command_result(inner)

				if chapter_output:
					chapter_output.text += String(inner.get("text", "")) + "\n\n"

				# Main owns the authoritative render hydration path now:
				# scene/load commit -> snapshot ownership gate -> bridge_entities -> actors.
				# A command/look response may arrive before the snapshot has published for the
				# selected scene, so Boot must not clear actors, spawn fallbacks, or print
				# "no renderable entities" while Main is handling the scene transition.
				if _main_owns_snapshot_hydration():
					print("[boot] look response observed; Main owns snapshot hydration, so Boot will not spawn or warn from look.")
					return

				_clear_spawned_actors()
				print("[boot] inner keys: ", inner.keys())

				var spawned_any := false

				# Step 1: Check active live simulation entities dictionary
				if inner.has("entities") and typeof(inner["entities"]) == TYPE_DICTIONARY:
					var entities_dict: Dictionary = inner["entities"] as Dictionary
					if not entities_dict.is_empty():
						print("[boot] Spawning from active simulation server snapshot (%d entities)" % entities_dict.size())
						_spawn_from_entity_dict(entities_dict)
						spawned_any = true

				# Step 2: Legacy fallback array structures
				if not spawned_any and inner.has("bridge_entities") and typeof(inner["bridge_entities"]) == TYPE_ARRAY:
					var bridge_arr := inner["bridge_entities"] as Array
					if not bridge_arr.is_empty():
						_spawn_from_bridge_entities(bridge_arr)
						spawned_any = true

				# Step 3: Render-only fallback from runtime-reported visible entity names
				if not spawned_any and inner.has("entities_present") and typeof(inner["entities_present"]) == TYPE_ARRAY:
					var present_entities := _build_entities_present_placeholders(inner["entities_present"] as Array)
					if not present_entities.is_empty():
						print("[boot] Spawning render-only placeholders from entities_present (%d entities)" % present_entities.size())
						_spawn_from_bridge_entities(present_entities)
						spawned_any = true

				# Step 4: Authoritative Local Story Metadata Fallback 🌟
				# If the simulation server snapshot has zero live tracked entities, 
				# reach into your compiled local chapter file array to populate the world canvas!
				if not spawned_any and _current_scene_doc.has("entities") and typeof(_current_scene_doc["entities"]) == TYPE_ARRAY:
					var local_entities := _current_scene_doc["entities"] as Array
					if not local_entities.is_empty():
						print("[boot] Server state empty. Seeding map using authoritative chapter metadata (%d characters)" % local_entities.size())
						for entity_data in local_entities:
							if typeof(entity_data) == TYPE_DICTIONARY:
								var data_dict := entity_data as Dictionary
								var eid := String(data_dict.get("id", "unknown"))
								
								# Convert local pass5 schema to uniform render plan layout parameters
								var pos_dict = data_dict.get("position", {"x": 0.0, "y": 0.0, "z": 0.0})
								var pos = Vector3(float(pos_dict.get("x", 0.0)), float(pos_dict.get("y", 0.0)), float(pos_dict.get("z", 0.0)))
								
								var plan := _build_render_plan(
									eid,
									String(data_dict.get("type", "character")),
									String(data_dict.get("name", eid)),
									pos,
									0.0,
									""
								)
								_spawn_entity(eid, plan)
						spawned_any = true

				if not spawned_any:
					print("[boot] look response had no Boot-renderable entities. This is not final snapshot hydration.")

func set_accept_scene_from_signal(value: bool) -> void:
	_accept_scene_from_signal = value
	print(
		"[boot][LOAD_GUARD] accept_scene_from_signal=",
		_accept_scene_from_signal,
		" path=",
		get_path(),
		" instance=",
		get_instance_id()
	)


func set_hydration_suppression(value: bool) -> void:
	suppress_look_during_hydration = value
	suppress_embodiment_poll_during_hydration = value
	print(
		"[boot][LOAD_GUARD] hydration_suppression=",
		value,
		" path=",
		get_path(),
		" instance=",
		get_instance_id()
	)

func _main_owns_snapshot_hydration() -> bool:
	var scene := get_tree().current_scene
	if scene == null:
		return false

	if scene.has_method("main_owns_snapshot_hydration"):
		return bool(scene.call("main_owns_snapshot_hydration"))

	return false

func _get_semantic_renderer() -> Node:
	var scene := get_tree().current_scene
	if scene != null:
		var renderer := scene.get_node_or_null("World/SemanticRenderer")
		if renderer != null:
			return renderer
	return get_node_or_null("/root/Main/World/SemanticRenderer")
			
func _runtime_position_dict_from_variant(pos_v: Variant) -> Dictionary:
	var pos_x: float = 0.0
	var pos_y: float = 0.0
	var pos_z: float = 0.0

	if typeof(pos_v) == TYPE_ARRAY:
		var pos_a: Array = pos_v as Array
		if pos_a.size() >= 3:
			pos_x = float(pos_a[0])
			pos_y = float(pos_a[1])
			pos_z = float(pos_a[2])
	elif typeof(pos_v) == TYPE_DICTIONARY:
		var pos_d: Dictionary = pos_v as Dictionary
		pos_x = float(pos_d.get("x", 0.0))
		pos_y = float(pos_d.get("y", 0.0))
		pos_z = float(pos_d.get("z", 0.0))

	return {
		"x": pos_x,
		"y": pos_y,
		"z": pos_z,
	}

func _normalize_runtime_entity_from_payload(item: Dictionary) -> Dictionary:
	var entity_id: String = String(item.get("id", item.get("entity_id", "unknown")))
	var entity_name: String = String(item.get("name", entity_id))
	var entity_type: String = String(item.get("type", item.get("entity_type", "character")))

	var entity_doc: Dictionary = {
		"id": entity_id,
		"entity_id": String(item.get("entity_id", entity_id)),
		"name": entity_name,
		"type": entity_type,
		"entity_type": String(item.get("entity_type", entity_type)),
		"position": _runtime_position_dict_from_variant(item.get("position", [0.0, 0.0, 0.0])),
		"presence": item.get("presence", {"visible": true}),
	}

	if item.has("health"):
		entity_doc["health"] = float(item.get("health", 0.0))
	if item.has("max_health"):
		entity_doc["max_health"] = float(item.get("max_health", 0.0))

	return entity_doc

func _adapt_scene_server_payload_to_runtime_doc(scene_id: String, scene: Dictionary) -> Dictionary:
	var payload = scene
	print("[BOOT_PAYLOAD_KEYS] ", payload.keys())
	print("[BOOT_PAYLOAD_segments] segments=", payload.get("segments", []).size(), " =segments=", payload.get("=segments", []).size())
	print("[BOOT_PAYLOAD_scene_id] ", payload.get("scene_id", payload.get("@id", "NO_ID")))
	print("[BOOT_PAYLOAD_terrain] ", _resolve_terrain_family(payload))
	
	var metadata: Dictionary = scene.get("metadata", {})
	var spawn_commands_v: Variant = scene.get("spawn_commands", [])
	var events_v: Variant = scene.get("events", [])
	var initial_state: Dictionary = scene.get("initial_state", {})

	var entities: Array = []
	var spawn_commands_empty: bool = true
	if typeof(spawn_commands_v) == TYPE_ARRAY:
		var spawn_commands: Array = spawn_commands_v as Array
		spawn_commands_empty = spawn_commands.is_empty()
		for item_v in spawn_commands:
			if typeof(item_v) != TYPE_DICTIONARY:
				continue

			var item: Dictionary = item_v as Dictionary
			entities.append(_normalize_runtime_entity_from_payload(item))

	if spawn_commands_empty and scene.has("entities") and typeof(scene["entities"]) == TYPE_ARRAY:
		for item_v in scene["entities"]:
			if typeof(item_v) != TYPE_DICTIONARY:
				continue

			var item: Dictionary = item_v as Dictionary
			entities.append(_normalize_runtime_entity_from_payload(item))

	var normalized_segments := []

	if payload.has("segments") and typeof(payload["segments"]) == TYPE_ARRAY:
		normalized_segments = payload["segments"]

	if normalized_segments.is_empty() \
	and payload.has("=segments") \
	and typeof(payload["=segments"]) == TYPE_ARRAY:
		normalized_segments = payload["=segments"]

	var segments: Array = normalized_segments.duplicate(true)
	if segments.is_empty() and typeof(events_v) == TYPE_ARRAY:
		for ev_v in events_v:
			if typeof(ev_v) != TYPE_DICTIONARY:
				continue

			var ev: Dictionary = ev_v as Dictionary
			var data_v: Variant = ev.get("data", {})
			var text: String = ""
			if typeof(data_v) == TYPE_DICTIONARY:
				var data_d: Dictionary = data_v as Dictionary
				text = String(data_d.get("text", ""))

			if text == "":
				continue

			segments.append({
				"type": String(ev.get("type", "narration")),
				"actor": String(ev.get("actor", "")),
				"timestamp": int(ev.get("timestamp", 0)),
				"text": text,
			})

	var when_value: String = String(
		scene.get("when",
		metadata.get("when",
		metadata.get("era", "unknown")))
	)

	var where_value: String = String(
		scene.get("where",
		metadata.get("where",
		metadata.get("location", "Realm/Unknown")))
	)

	# Pull region metadata from top-level fields first, then fall back to metadata dict
	var meta_dict: Dictionary = scene.get("metadata", {})
	var region_val:      String = String(scene.get("region",      meta_dict.get("region",      "")))
	var environment_val: String = String(scene.get("environment", meta_dict.get("environment", "")))
	var terrain_fam_val: String = _resolve_terrain_family(scene)
	var scale_hint_val:  String = String(scene.get("spatial_scale_hint", meta_dict.get("spatial_scale_hint", "")))

	# Extract level_design — top-level field first, metadata fallback
	var level_design_v: Variant = scene.get("level_design", null)
	if typeof(level_design_v) != TYPE_DICTIONARY:
		var meta_v: Variant = scene.get("metadata", null)
		if typeof(meta_v) == TYPE_DICTIONARY:
			level_design_v = (meta_v as Dictionary).get("level_design", null)
	var level_design: Dictionary = {}
	if typeof(level_design_v) == TYPE_DICTIONARY:
		level_design = level_design_v as Dictionary

	print("[BOOT_LEVEL_DESIGN] entry=%s | nav=%s | landmarks=%s" % [
		level_design.get("entry_point", "unknown"),
		level_design.get("navigation_style", "default"),
		level_design.get("landmarks", [])
	])

	return {
		"scene_id": scene_id,
		"@id": scene_id,
		"where": where_value,
		"when": when_value,
		"segments": segments,
		"entities": entities,
		"initial_state": initial_state,
		"region": region_val,
		"environment": environment_val,
		"terrain_family": terrain_fam_val,
		"spatial_scale_hint": scale_hint_val,
		"terrain_metadata": scene.get("terrain_metadata", {}),
		"level_design": level_design,
		"file": scene.get("file", {}),
		"source_path": scene.get("source_path", ""),
		"locations": scene.get("locations", []),
		"landmarks": scene.get("landmarks", level_design.get("landmarks", [])),
		"spatial_hints": scene.get("spatial_hints", scene.get("spatialHints", [])),
		"zon_blocks": scene.get("zon_blocks", []),
		"events": scene.get("events", []),
	}

func _apply_semantic_environment_inference(runtime_scene_doc: Dictionary) -> void:
	var explicit_profile := _pick_first_nonempty([
		String(runtime_scene_doc.get("terrain_family", "")),
		String(runtime_scene_doc.get("environment", "")),
	])
	if not explicit_profile.is_empty():
		runtime_scene_doc["environment_inference"] = {
			"source": "explicit",
			"profile": explicit_profile.to_lower().strip_edges(),
			"confidence": 1.0,
			"evidence": [],
		}
		print("[SEM_ENV] source=explicit profile=%s confidence=1.00" % explicit_profile.to_lower().strip_edges())
		return

	var source_path := TrixelEnvironmentPlanner._extract_source_path(runtime_scene_doc)
	if source_path.is_empty():
		runtime_scene_doc["environment_inference"] = {
			"source": "default",
			"profile": "default",
			"confidence": 0.0,
			"evidence": [],
		}
		print("[SEM_ENV] source=default profile=default confidence=0.00")
		return

	if not FileAccess.file_exists(SEM_ENV_EXTRACTOR_SCRIPT):
		runtime_scene_doc["environment_inference"] = {
			"source": "default",
			"profile": "default",
			"confidence": 0.0,
			"evidence": [],
		}
		print("[SEM_ENV] source=default profile=default confidence=0.00")
		return

	var out: Array = []
	var args := PackedStringArray([SEM_ENV_EXTRACTOR_SCRIPT, "--scene-json", source_path])
	var code := OS.execute("python3", args, out, false, false)
	if code != 0 or out.is_empty():
		runtime_scene_doc["environment_inference"] = {
			"source": "default",
			"profile": "default",
			"confidence": 0.0,
			"evidence": [],
		}
		print("[SEM_ENV] source=default profile=default confidence=0.00")
		return

	var parsed: Variant = JSON.parse_string(String(out[0]).strip_edges())
	if typeof(parsed) != TYPE_DICTIONARY:
		runtime_scene_doc["environment_inference"] = {
			"source": "default",
			"profile": "default",
			"confidence": 0.0,
			"evidence": [],
		}
		print("[SEM_ENV] source=default profile=default confidence=0.00")
		return

	var inferred: Dictionary = parsed as Dictionary
	_merge_if_missing(runtime_scene_doc, "terrain_family", inferred.get("terrain_family", ""))
	_merge_if_missing(runtime_scene_doc, "environment", inferred.get("environment", ""))
	_merge_if_missing(runtime_scene_doc, "spatial_scale_hint", inferred.get("spatial_scale_hint", ""))
	_merge_if_missing(runtime_scene_doc, "locations", inferred.get("locations", []))
	_merge_if_missing(runtime_scene_doc, "landmarks", inferred.get("landmarks", []))
	_merge_if_missing(runtime_scene_doc, "spatial_hints", inferred.get("spatial_hints", []))
	if inferred.has("environment_inference") and typeof(inferred["environment_inference"]) == TYPE_DICTIONARY:
		runtime_scene_doc["environment_inference"] = inferred["environment_inference"]
	else:
		runtime_scene_doc["environment_inference"] = {
			"source": "default",
			"profile": "default",
			"confidence": 0.0,
			"evidence": [],
		}

	var inf: Dictionary = runtime_scene_doc.get("environment_inference", {})
	print("[SEM_ENV] source=%s profile=%s confidence=%.2f" % [
		String(inf.get("source", "default")),
		String(inf.get("profile", "default")),
		float(inf.get("confidence", 0.0))
	])

func _pick_first_nonempty(values: Array) -> String:
	for v in values:
		var s := String(v).strip_edges()
		if not s.is_empty():
			return s
	return ""

func _merge_if_missing(target: Dictionary, key: String, incoming: Variant) -> void:
	if target.has(key):
		var existing: Variant = target[key]
		if typeof(existing) == TYPE_STRING and not String(existing).strip_edges().is_empty():
			return
		if typeof(existing) == TYPE_ARRAY and (existing as Array).size() > 0:
			return
		if typeof(existing) == TYPE_DICTIONARY and (existing as Dictionary).size() > 0:
			return

	if typeof(incoming) == TYPE_STRING and String(incoming).strip_edges().is_empty():
		return
	if typeof(incoming) == TYPE_ARRAY and (incoming as Array).is_empty():
		return
	if typeof(incoming) == TYPE_DICTIONARY and (incoming as Dictionary).is_empty():
		return

	target[key] = incoming

func _clear_spawned_actors() -> void:
	var actors_root: Node3D = get_tree().current_scene.get_node_or_null("Actors")
	if actors_root == null:
		return

	for child in actors_root.get_children():
		child.queue_free()


func _spawn_from_entity_dict(entities: Dictionary) -> void:
	for eid_v in entities.keys():
		var eid: String = String(eid_v)
		var data_v: Variant = entities.get(eid, {})
		if typeof(data_v) == TYPE_DICTIONARY:
			var data: Dictionary = data_v as Dictionary
			_spawn_entity(eid, data)

func _build_entities_present_placeholders(id_list: Array) -> Array:
	var placeholders: Array = []

	for raw_id in id_list:
		var eid: String = String(raw_id)
		if eid.strip_edges() == "":
			continue
		if not _is_spawnable_by_world_rules(eid):
			print("[boot] Skipping non-spawnable: ", eid)
			continue

		var idx: int = placeholders.size()
		var x_pos: float = float(idx) * 2.0
		placeholders.append({
			"entity_id": eid,
			"name": eid,
			"type": "character",
			"position": {"x": x_pos, "y": 0.0, "z": 0.0},
			"transform": {
				"position": {"x": x_pos, "y": 0.0, "z": 0.0},
				"scale": {"x": 0.5, "y": 1.8, "z": 0.5}
			},
			"color": {"r": 0.2, "g": 0.6, "b": 1.0},
			"is_placeholder": true,
			"source": "entities_present"
		})

	return placeholders

func _spawn_from_bridge_entities(items: Array) -> void:
	for item_v in items:
		if typeof(item_v) != TYPE_DICTIONARY:
			continue

		var item: Dictionary = item_v as Dictionary
		var eid: String = String(item.get("entity_id", item.get("name", "unknown")))
		_spawn_entity(eid, item)

func _extract_snapshot_payload(payload: Dictionary) -> Dictionary:
	var snapshot_v: Variant = payload.get("snapshot", null)
	if typeof(snapshot_v) == TYPE_DICTIONARY:
		return snapshot_v as Dictionary

	if payload.has("entities") or payload.has("scene") or payload.has("world"):
		return payload

	return {}

func _spawn_from_id_list(id_list: Array) -> void:
	var filtered: Array = []

	for raw_id in id_list:
		var eid: String = String(raw_id)
		if not _is_spawnable_by_world_rules(eid):
			print("[boot] Skipping non-spawnable: ", eid)
			continue

		filtered.append(eid)

	print("[boot] spawning filtered: ", filtered)

	for eid in filtered:
		if _entity_nodes.has(eid):
			continue

		var idx: int = _entity_nodes.size()
		var pos: Vector3 = Vector3(float(idx) * 2.0, 0.0, 0.0)

		var plan: Dictionary = _build_render_plan(
			eid,
			"character",
			eid,
			pos,
			0.0,
			""
		)
		_spawn_entity(eid, plan)

func _apply_environment_from_scene_doc(scene_doc: Dictionary) -> void:
	var scene_id := String(scene_doc.get("scene_id", scene_doc.get("id", scene_doc.get("@id", "unknown"))))
	var terrain := _resolve_terrain_family(scene_doc).to_lower().strip_edges()
	var environment := String(scene_doc.get("environment", "")).to_lower().strip_edges()
	var level_design: Dictionary = scene_doc.get("level_design", {})
	var locations_v: Variant = scene_doc.get("locations", level_design.get("locations", []))
	var landmarks_v: Variant = scene_doc.get("landmarks", level_design.get("landmarks", []))
	var spatial_hints_v: Variant = scene_doc.get("spatial_hints", scene_doc.get("spatialHints", []))
	print("[WORLD_INPUT] scene_id=%s" % scene_id)
	print("[WORLD_INPUT] terrain=%s" % terrain)
	print("[WORLD_INPUT] environment=%s" % environment)
	print("[WORLD_INPUT] locations_count=%d" % _variant_count(locations_v))
	print("[WORLD_INPUT] landmarks_count=%d" % _variant_count(landmarks_v))
	print("[WORLD_INPUT] spatial_hints_count=%d" % _variant_count(spatial_hints_v))

	var renderer: Node = get_tree().current_scene.get_node_or_null("World/SemanticRenderer")
	if renderer == null:
		push_warning("[boot] SemanticRenderer not found; cannot apply environment")
		return

	if not renderer.has_method("set_environment_layout"):
		print("[boot] pushing env layout...")
		return

	if renderer.has_method("set_render_policy") and _render_policy != null:
		renderer.call("set_render_policy", _render_policy)

	var layout: Dictionary = {}
	if scene_doc.has("terrain_grid"):
		layout = {
			"terrain_grid": scene_doc["terrain_grid"],
		}
	else:
		layout = _build_environment_layout(scene_doc)
	renderer.call("set_environment_layout", layout)
	print("[boot] Environment layout pushed to SemanticRenderer")


# === PROOF-SCALE REGION CONFIG (Valid tile strings only + generator keys) ===
const REGION_CONFIG = {
	"beach":     {"size": Vector2i(48, 48), "terrain": "beach"},      # Generator key
	"coastal":   {"size": Vector2i(48, 48), "terrain": "beach"},      # Generator key
	"mars":      {"size": Vector2i(64, 64), "terrain": "sand"},       # Valid renderer tile
	"forest":    {"size": Vector2i(64, 64), "terrain": "grass"},      # Valid renderer tile
	"valley":    {"size": Vector2i(64, 64), "terrain": "grass"},      # Valid renderer tile
	"default":   {"size": Vector2i(32, 32), "terrain": "grass"}       # Valid renderer tile
}

# === CANONICAL HELPER: Resolve terrain family ===
func _resolve_terrain_family(payload: Dictionary) -> String:
	if payload.has("terrain_family") and String(payload.get("terrain_family")) != "":
		return String(payload.get("terrain_family"))
	if payload.has("@terrain_family") and String(payload.get("@terrain_family")) != "":
		return String(payload.get("@terrain_family"))
		
	var metadata = payload.get("metadata", {})
	if typeof(metadata) == TYPE_DICTIONARY and metadata.has("terrain_family") and String(metadata.get("terrain_family")) != "":
		return String(metadata.get("terrain_family"))
		
	var terrain_metadata = payload.get("terrain_metadata", {})
	if typeof(terrain_metadata) == TYPE_DICTIONARY and terrain_metadata.has("terrain_family") and String(terrain_metadata.get("terrain_family")) != "":
		return String(terrain_metadata.get("terrain_family"))
		
	return "default"

# === HELPER: Resolve region config from metadata/text ===
func _resolve_region_config(scene: Dictionary) -> Dictionary:
	# Priority 1: explicit terrain_family from game scene JSON (written by pass5)
	var explicit_tf: String = _resolve_terrain_family(scene).to_lower().strip_edges()
	var has_explicit := false
	if scene.has("terrain_family") or scene.has("@terrain_family"):
		has_explicit = true
	var metadata = scene.get("metadata", {})
	if typeof(metadata) == TYPE_DICTIONARY and metadata.has("terrain_family"):
		has_explicit = true
	var terrain_metadata = scene.get("terrain_metadata", {})
	if typeof(terrain_metadata) == TYPE_DICTIONARY and terrain_metadata.has("terrain_family"):
		has_explicit = true

	if has_explicit and REGION_CONFIG.has(explicit_tf):
		print("[Boot] terrain_family resolved explicitly: ", explicit_tf)
		return REGION_CONFIG[explicit_tf]

	# Priority 2: explicit environment field mapped to terrain
	var env_to_terrain := {
		"coastal": "beach", "beach": "beach",
		"arid": "mars", "sand": "mars",
		"temperate": "forest", "grass": "forest",
	}
	var explicit_env: String = String(scene.get("environment", "")).to_lower().strip_edges()
	if explicit_env != "" and env_to_terrain.has(explicit_env):
		var tc: String = env_to_terrain[explicit_env]
		print("[Boot] terrain_family resolved from environment '", explicit_env, "': ", tc)
		return REGION_CONFIG.get(tc, REGION_CONFIG["default"])

	# Priority 3: keyword scan of free-text fields (legacy fallback)
	var search_text: String = ""
	for field in ["where", "region", "environment", "biome", "terrain", "location"]:
		var val = scene.get(field, "")
		if val != "": search_text += " " + str(val)

	var look_text = scene.get("text", "")
	if look_text != "":
		search_text += " " + str(look_text)

	var segments = scene.get("segments", scene.get("=segments", []))
	if typeof(segments) == TYPE_ARRAY:
		for seg in segments:
			for seg_field in ["text", "narrative", "content", "look_text", "where", "region"]:
				var seg_val = seg.get(seg_field, "")
				if seg_val != "": search_text += " " + str(seg_val)

	search_text = search_text.to_lower()
	print("[Boot] terrain fallback scan (first 300 chars): ", search_text.substr(0, 300))

	var keyword_map := {
		"coastal": "beach", "beach": "beach", "shore": "beach", "shoreline": "beach",
		"ocean": "beach", "water": "beach", "island": "beach",
		"mars": "mars", "red_dust": "mars", "battlefield": "mars",
		"forest": "forest", "woods": "forest", "valley": "valley",
		"jungle": "forest", "mountain": "forest", "alpine": "forest",
	}

	var matched_key: String = "default"
	for keyword in keyword_map:
		if search_text.contains(keyword):
			matched_key = keyword_map[keyword]
			break

	return REGION_CONFIG.get(matched_key, REGION_CONFIG["default"])

# === HELPER: Build uniform grid (sand, grass, etc.) ===
func _build_region_grid(terrain: String, width: int, height: int) -> Array:
	var grid: Array = []
	for y in range(height):
		var row: Array = []
		for x in range(width):
			row.append(terrain)
		grid.append(row)
	return grid

# === HELPER: Build beach band grid (deep_water → grass) ===
func _build_beach_grid(width: int, height: int) -> Array:
	var grid: Array = []
	for y in range(height):
		var row: Array = []
		for x in range(width):
			var t := "sand"
			var ratio := float(y) / float(max(height - 1, 1))

			if ratio < 0.22:
				t = "deep_water"
			elif ratio < 0.34:
				t = "shallow_water"
			elif ratio < 0.40:
				t = "shoreline"
			elif ratio < 0.72:
				t = "sand"
			else:
				t = "grass"

			row.append(t)
		grid.append(row)
	return grid

# === REPLACEMENT: Routes to correct generator based on terrain type ===
func _build_environment_layout(scene: Dictionary) -> Dictionary:
	var config: Dictionary = _resolve_region_config(scene)
	var dims: Vector2i = config["size"]
	var terrain_type: String = config["terrain"]

	var grid: Array = []
	if terrain_type == "beach":
		grid = _build_beach_grid(dims.x, dims.y)
	else:
		grid = _build_region_grid(terrain_type, dims.x, dims.y)

	print("[Boot] Terrain region resolved: %dx%d (%s) → %d tiles" % [dims.x, dims.y, terrain_type, dims.x * dims.y])
	return {"terrain_grid": grid}

func _variant_count(v: Variant) -> int:
	if typeof(v) == TYPE_ARRAY:
		return (v as Array).size()
	if typeof(v) == TYPE_DICTIONARY:
		return (v as Dictionary).size()
	return 0

func _spawn_from_snapshot(snapshot: Dictionary) -> void:
	var ents_v: Variant = snapshot.get("entities", {})
	if typeof(ents_v) != TYPE_DICTIONARY:
		return

	var ents: Dictionary = ents_v as Dictionary
	var behavior_snapshot: Dictionary = {}
	var beh_v: Variant = snapshot.get("behavior", {})
	if typeof(beh_v) == TYPE_DICTIONARY:
		behavior_snapshot = beh_v as Dictionary

	for eid_raw in ents.keys():
		var eid: String = String(eid_raw)
		var edata_v: Variant = ents[eid_raw]
		if typeof(edata_v) != TYPE_DICTIONARY:
			continue

		var edata: Dictionary = edata_v as Dictionary
		var pos: Vector3 = _extract_pos3(edata)
		var etype: String = String(edata.get("type", "character"))
		var ename: String = String(edata.get("name", eid))
		var yaw: float = _extract_yaw(eid, edata, behavior_snapshot)
		var asset_ref: String = String(edata.get("asset_ref", ""))

		var plan: Dictionary = _build_render_plan(eid, etype, ename, pos, yaw, asset_ref)

		if _entity_nodes.has(eid):
			var node_existing: Node = _entity_nodes[eid] as Node
			if node_existing != null and node_existing.has_method("apply_render_plan"):
				node_existing.call("apply_render_plan", plan)
		else:
			_spawn_entity(eid, plan)

func _build_render_plan(
	eid: String,
	etype: String,
	ename: String,
	pos: Vector3,
	yaw: float,
	asset_ref: String
) -> Dictionary:
	var plan: Dictionary = DEFAULT_RENDER_PLAN.duplicate(true)

	var profile: Dictionary = TYPE_RENDER_PROFILES.get(etype, {})
	for key in profile.keys():
		plan[key] = profile[key]

	plan["id"] = eid
	plan["display_name"] = ename
	plan["pos_3d"] = [pos.x, pos.y, pos.z]
	plan["yaw"] = yaw

	if asset_ref != "":
		plan["asset_ref"] = asset_ref

	return plan

func _spawn_entity(eid: String, data: Dictionary) -> void:
	var actors_root: Node3D = get_tree().current_scene.get_node_or_null("World/Actors")
	if actors_root == null:
		push_error("Actors node not found")
		return

	var actor: Node = SemanticActorScene.instantiate()
	actors_root.add_child(actor)

	if actor.has_method("apply_render_plan"):
		actor.call("apply_render_plan", data)
	else:
		push_warning("[boot] SemanticActor missing apply_render_plan for %s" % eid)

	print("[boot] Spawned clean actor: %s data=%s" % [eid, JSON.stringify(data)])

func _on_entity_selected(entity_id: String, button_index: int) -> void:
	print("[boot] Entity selected: %s (button %d)" % [entity_id, button_index])

func _on_asset_edit_requested(entity_id: String) -> void:
	print("[boot] Asset edit requested: %s" % entity_id)

func _extract_pos3(edata: Dictionary) -> Vector3:
	var pos_v: Variant = edata.get("position", edata.get("pos", [0.0, 0.0, 0.0]))

	if typeof(pos_v) == TYPE_DICTIONARY:
		var pd: Dictionary = pos_v as Dictionary
		return Vector3(
			float(pd.get("x", 0.0)),
			float(pd.get("y", 0.0)),
			float(pd.get("z", 0.0))
		)

	if typeof(pos_v) == TYPE_ARRAY:
		var pa: Array = pos_v as Array
		if pa.size() >= 3:
			return Vector3(
				float(pa[0]),
				float(pa[1]),
				float(pa[2])
			)

	return Vector3.ZERO

func _extract_yaw(eid: String, edata: Dictionary, behavior_snapshot: Dictionary) -> float:
	if edata.has("yaw"):
		return float(edata["yaw"])

	if behavior_snapshot.has(eid):
		var beh_v: Variant = behavior_snapshot[eid]
		if typeof(beh_v) == TYPE_DICTIONARY:
			var beh: Dictionary = beh_v as Dictionary
			if beh.has("facing_yaw"):
				return float(beh["facing_yaw"])

	var vel_v: Variant = edata.get("velocity", edata.get("vel", [0.0, 0.0, 0.0]))
	if typeof(vel_v) == TYPE_DICTIONARY:
		var vd: Dictionary = vel_v as Dictionary
		var vx: float = float(vd.get("x", 0.0))
		var vz: float = float(vd.get("z", 0.0))
		if abs(vx) + abs(vz) > 0.05:
			return atan2(-vx, -vz)

	if typeof(vel_v) == TYPE_ARRAY:
		var va: Array = vel_v as Array
		if va.size() >= 3:
			var vx2: float = float(va[0])
			var vz2: float = float(va[2])
			if abs(vx2) + abs(vz2) > 0.05:
				return atan2(-vx2, -vz2)

	return 0.0

func _print_command_result(payload: Dictionary) -> void:
	var cmd: String = String(payload.get("command", ""))
	var text: String = String(payload.get("text", ""))
	var scene_id: String = String(payload.get("scene_id", ""))
	var where: String = String(payload.get("where", ""))
	var when_str: String = String(payload.get("when", ""))

	print("")
	print("═══════════════════════════════════════════")
	print("  Command: %s" % cmd)
	if scene_id != "":
		print("  Scene:   %s" % scene_id)
	if where != "":
		print("  Where:   %s" % where)
	if when_str != "":
		print("  When:    %s" % when_str)
	print("───────────────────────────────────────────")
	print("  %s" % text)
	print("═══════════════════════════════════════════")
	print("")

	var output_node: RichTextLabel = get_node_or_null("UI/Control/Body/Output")
	if output_node != null:
		output_node.text = (
			"Command: %s\nScene: %s\nWhere: %s\nWhen: %s\n\n%s"
			% [cmd, scene_id, where, when_str, text]
		)

func _on_api_fail(kind: String, detail: String, status_code: int) -> void:
	push_error("scene_api fail [%s] (%d): %s" % [kind, status_code, detail])

func _on_sim_fail(kind: String, detail: String, status_code: int) -> void:
	push_error("sim_runtime fail [%s] (%d): %s" % [kind, status_code, detail])

func canonical_scene_id(raw: String) -> String:
	return SceneClient.canonical_scene_id(raw)

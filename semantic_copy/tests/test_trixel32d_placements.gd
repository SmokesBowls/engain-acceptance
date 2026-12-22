extends Node

## Trixel placements (lane C) through the real acceptance project.
##
## Driven by EngAIn tier1/engainos/tests/test_trixel32d_placement_apply.py, which runs isolated real
## 8080 (signed activation, observation and construction intakes, GodotSim ground) and 8765 (live
## authority from the real policy, scene truth copied from the repo) on OS-chosen ports.
##
## The real Mainline.tscn selects the Codex-constructed compound_1 scene. Main requests its terrain and
## then its placement set; EngAInOS has Trixel place the objects, validates them against GodotSim's ground
## and applies them to 8080; Main presents what 8080 then holds. Checked here: one node per placed entity
## at the runtime's transform, billboards turning only about Y while colliders keep the object's rotation,
## colliders where the runtime says, registry assets on the declared sizes, and a rebuild that replaces
## without duplicating and keeps a changed asset assignment. TRIXEL32D_PLACEMENTS_SHOT=<png> saves a view.

const SCENE_ID := "scene.codex_compound_1_constructed"
const SLOT := "slot-codex_compound_1_constructed-placements"
const TERRAIN_SLOT := "slot-codex_compound_1_constructed-terrain"
const MOUNT := "Trixel32DPlacements_slot-codex_compound_1_constructed-placements"
const CodexTexture = preload("res://acceptance_game/kit/codex_texture.gd")

var _failures := 0
var _tests := 0
var _main: Node = null


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var url_8080 := OS.get_environment("TRIXEL32D_IT_8080")
	var url_8765 := OS.get_environment("TRIXEL32D_IT_8765")
	var scene_file := OS.get_environment("TRIXEL32D_IT_SCENE_FILE")
	if url_8080.is_empty() or url_8765.is_empty() or scene_file.is_empty():
		print("TRIXEL32D_PLACEMENTS requires the EngAIn harness; not run")
		get_tree().quit(2)
		return
	SimClient.sim_base = url_8080
	SceneClient.api_base = url_8765
	VaultClient.runtime_base = url_8080

	_main = load("res://Mainline.tscn").instantiate()
	for node in _main.find_children("*", "", true, false):
		if "headless_timeout_sec" in node:
			node.headless_timeout_sec = 0.0
	add_child(_main)
	await get_tree().process_frame
	var placed_box := {"report": {}}
	var terrain_box := {"report": {}}
	_main.trixel32d_placements_applied.connect(func(slot, r): if slot == SLOT: placed_box["report"] = r)
	_main.trixel32d_terrain_applied.connect(func(slot, r): if slot == TERRAIN_SLOT: terrain_box["report"] = r)
	_main._scene_registry[SCENE_ID] = {"cache_file_path": scene_file}
	_main._on_scene_selected(SCENE_ID)

	var report: Dictionary = await _await_box(placed_box, 180000)
	_check("01_TERRAIN_APPLIED", terrain_box["report"].get("result") == "APPLIED", terrain_box["report"])
	_check("02_PLACEMENTS_APPLIED", report.get("result") == "APPLIED" and report.get("count") == 8, report)
	var entities := await _runtime_entities(url_8080)
	_check("03_RUNTIME_HOLDS_EIGHT", entities.size() == 8, entities.keys())
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check_presented(entities, "first")

	# Asset assignments change in the registry: the chest takes the weapons' 16 px sprite (same metrics), and the
	# obelisk takes the brazier's sprite (other pixels than the ones Trixel measured for it).
	var registry: Dictionary = _main.active_asset_manifest.get("entities", {})
	var replaced := registry.has("compound_1__supply_chest") and registry.has("compound_1__weapons") \
		and registry.has("compound_1__obelisk") and registry.has("compound_1__brazier")
	if replaced:
		registry["compound_1__supply_chest"] = registry["compound_1__weapons"].duplicate(true)
		registry["compound_1__obelisk"] = registry["compound_1__brazier"].duplicate(true)
	placed_box["report"] = {}
	var again: Dictionary = await _main.request_scene_placements()
	await get_tree().process_frame
	await get_tree().physics_frame
	_check("10_REBUILD_APPLIED", again.get("result") == "APPLIED" and again.get("count") == 8, again)
	entities = await _runtime_entities(url_8080)
	_check_presented(entities, "rebuild")
	if replaced:
		var chest: Node3D = _mount().get_node_or_null("compound_1__supply_chest")
		var sprite: Variant = chest.get_node_or_null("Visual") if chest != null else null
		var weapons: Texture2D = CodexTexture.load_region(String(registry["compound_1__weapons"]["codex"]["texture"]),
			registry["compound_1__weapons"]["codex"].get("region", null))
		_check("11_REBUILD_KEEPS_THE_ASSET_ASSIGNMENT", sprite is Sprite3D and (sprite as Sprite3D).texture == weapons,
			[sprite, weapons])
		var obelisk: Node3D = _mount().get_node_or_null("compound_1__obelisk")
		var visual: Variant = obelisk.get_node_or_null("Visual") if obelisk != null else null
		_check("12_MISMEASURED_ASSET_IS_NEVER_DRAWN_AT_THE_WRONG_SIZE", visual is MeshInstance3D
			and obelisk.get_meta("asset_mismatch", false) == true, [visual])
	else:
		_check("11_ASSET_REGISTRY_LOADED", false, "no Codex asset pack in the active manifest")

	var shot := OS.get_environment("TRIXEL32D_PLACEMENTS_SHOT")
	if not shot.is_empty():
		await _screenshot(shot)
	print("TRIXEL32D_PLACEMENTS_TEST_COUNT=%d" % _tests)
	print("TRIXEL32D_PLACEMENTS_FAILURE_COUNT=%d" % _failures)
	print("TRIXEL32D_PLACEMENTS_ALL_TESTS=%s" % ("true" if _failures == 0 else "false"))
	get_tree().quit(0 if _failures == 0 else 1)


func _mount() -> Node3D:
	return (_main.world as Node3D).get_node_or_null(MOUNT)


func _await_box(box: Dictionary, timeout_ms: int) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while box["report"].is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	return box["report"] if not box["report"].is_empty() else {"result": "TIMEOUT"}


## The runtime's own placed entities for the slot (GodotSim is the authority being presented).
func _runtime_entities(url_8080: String) -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	http.request(url_8080 + "/snapshot")
	var result: Array = await http.request_completed
	http.queue_free()
	var envelope: Variant = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
	var payload: Dictionary = envelope.get("payload", envelope) if envelope is Dictionary else {}
	var out := {}
	for e in payload.get("bridge_entities", []):
		if e is Dictionary and String((e.get("construction", {}) as Dictionary).get("application_slot_id", "")) == SLOT:
			out[String(e["entity_id"])] = e
	return out


func _rows_basis(rows: Array) -> Basis:
	return Basis(Vector3(rows[0][0], rows[1][0], rows[2][0]), Vector3(rows[0][1], rows[1][1], rows[2][1]),
		Vector3(rows[0][2], rows[1][2], rows[2][2]))


func _check_presented(entities: Dictionary, label: String) -> void:
	var mount := _mount()
	var nodes: Array = mount.get_children().filter(func(n): return not n.is_queued_for_deletion()) if mount != null else []
	var names := {}
	for n in nodes:
		names[String(n.name)] = true
	_check("04_%s_ONE_NODE_PER_RUNTIME_ENTITY" % label, entities.size() == 8 and nodes.size() == entities.size() and names.size() == entities.size()
		and entities.keys().all(func(k): return names.has(k)), [names.keys(), entities.keys()])
	var bad_transform := []
	var bad_billboard := []
	var bad_collider := []
	var bad_rays := []
	var space := (_main.world as Node3D).get_world_3d().direct_space_state
	for eid in entities:
		var e: Dictionary = entities[eid]
		var p: Dictionary = e["placement"]
		var node: Node3D = mount.get_node_or_null(eid) if mount != null else null
		if node == null:
			bad_transform.append(eid)
			continue
		var anchor := Vector3(p["anchor_position"][0], p["anchor_position"][1], p["anchor_position"][2])
		if node.global_position.distance_to(anchor) > 1e-4 or not node.global_basis.is_equal_approx(_rows_basis(p["basis_rows"])):
			bad_transform.append(eid)
		if label == "first":
			print("TRIXEL32D_PLACED %s %.6f %.6f %.6f" % [eid, node.global_position.x, node.global_position.y, node.global_position.z])
		var visual: Node = node.get_node_or_null("Visual")
		if p["visual"]["type"] == "billboard" and visual is Sprite3D:
			var spr := visual as Sprite3D
			var drawn := Vector2(spr.texture.get_width() * spr.pixel_size * spr.scale.x, spr.texture.get_height() * spr.pixel_size)
			# Drawn at Trixel's visual size (uniform by default: the art's proportions), not the collider's.
			var want: Array = p.get("visual_size_m", p["dimensions_m"])
			if spr.billboard != BaseMaterial3D.BILLBOARD_FIXED_Y \
					or drawn.distance_to(Vector2(want[0], want[1])) > 0.02:
				bad_billboard.append([eid, drawn])
		elif p["visual"]["type"] == "billboard" and not visual is MeshInstance3D:
			bad_billboard.append(eid)
		var body: StaticBody3D = node.get_node_or_null("Collision")
		var shape: String = p["collision"]["shape"]
		if shape == "none":
			if body != null:
				bad_collider.append(eid)
			continue
		# One shape, exactly Trixel's collider as GodotSim holds it (engain.collision_shapes.v1).
		var c: Dictionary = p["collision"]
		var centre := Vector3(c["center"][0], c["center"][1], c["center"][2])
		var shapes: Array = body.get_children() if body != null else []
		var cs: CollisionShape3D = shapes[0] if shapes.size() == 1 else null
		var size_ok := cs != null and ((cs.shape is BoxShape3D and (cs.shape as BoxShape3D).size.is_equal_approx(
				Vector3(c["size_m"][0], c["size_m"][1], c["size_m"][2]))) or (cs.shape is CylinderShape3D
				and is_equal_approx((cs.shape as CylinderShape3D).height, float(c["size_m"][1]))))
		if cs == null or not size_ok or cs.global_position.distance_to(centre) > 1e-4 \
				or not cs.global_basis.is_equal_approx(_rows_basis(c["basis_rows"])):
			bad_collider.append(eid)
			continue
		# A ray straight down onto the collider meets its top: the runtime's anchor height plus the height.
		var top := anchor.y + float(p["dimensions_m"][1])
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			Vector3(anchor.x, top + 20.0, anchor.z), Vector3(anchor.x, anchor.y - 5.0, anchor.z), 1))
		if hit.is_empty() or abs(hit["position"].y - top) > 1e-3:
			bad_rays.append([eid, hit.get("position"), top])
	_check("05_%s_NODES_AT_THE_RUNTIME_TRANSFORM" % label, bad_transform.is_empty(), bad_transform)
	_check("06_%s_BILLBOARDS_TURN_ONLY_ABOUT_Y_AT_VISUAL_SIZE" % label, bad_billboard.is_empty(), bad_billboard)
	_check("07_%s_COLLIDERS_IN_THE_OBJECTS_FRAME" % label, bad_collider.is_empty(), bad_collider)
	_check("08_%s_RAYS_MEET_COLLIDER_TOPS" % label, bad_rays.is_empty(), bad_rays)


func _screenshot(path: String) -> void:
	var camera := Camera3D.new()
	(_main.world as Node3D).add_child(camera)
	camera.global_position = Vector3(-26.0, 16.0, 34.0)
	camera.look_at(Vector3(2.0, 1.0, -6.0))
	camera.far = 600.0
	camera.make_current()
	for i in range(8):
		await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("TRIXEL32D_PLACEMENTS_SHOT=%s" % path)


func _check(name: String, passed: bool, detail: Variant) -> void:
	_tests += 1
	if passed:
		print("[TRIXEL32D_PLACEMENTS][%s] TRUE" % name)
	else:
		_failures += 1
		print("[TRIXEL32D_PLACEMENTS][%s] FALSE %s" % [name, JSON.stringify(detail)])

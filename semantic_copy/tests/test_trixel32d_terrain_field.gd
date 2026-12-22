extends Node

## Terrain field (Trixel lane B) through the real acceptance project.
##
## Driven by EngAIn tier1/engainos/tests/test_trixel32d_desert_scene.py, which
## runs isolated real 8080 (signed activation + observation intake) and 8765
## (live authority from the real policy, scene truth copied from the repo) on
## OS-chosen ports with disposable data.
##
## The real Mainline.tscn selects the real terrain scene doc (the desert unless the harness names another). Main requests the
## declared terrain field itself and applies it through the grant path. Then:
## the collider is the drawn triangles; downward rays report heights (EngAIn
## compares them with GodotSim's ground query); a capsule walks across it.
## TRIXEL32D_TERRAIN_SHOT=<png path> also saves a view (needs a display).

# The harness names the terrain scene (TRIXEL32D_IT_SCENE_ID / _PARENT_ID / _SLOT); the desert is the default.
var SCENE_ID := OS.get_environment("TRIXEL32D_IT_SCENE_ID") if OS.has_environment("TRIXEL32D_IT_SCENE_ID") else "scene.desert_milestone"
var PARENT_ID := OS.get_environment("TRIXEL32D_IT_PARENT_ID") if OS.has_environment("TRIXEL32D_IT_PARENT_ID") else "desert-ground"
var SLOT := OS.get_environment("TRIXEL32D_IT_SLOT") if OS.has_environment("TRIXEL32D_IT_SLOT") else "slot-desert-terrain"
const FIELD_MIN := -64.0
const FIELD_SIZE := 128.0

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
		print("TRIXEL32D_TERRAIN requires the EngAIn harness; not run")
		get_tree().quit(2)
		return
	SimClient.sim_base = url_8080
	SceneClient.api_base = url_8765
	VaultClient.runtime_base = url_8080

	_main = load("res://Mainline.tscn").instantiate()
	# Boot quits headless runs after 8 s; this test outlives that (field build + walk).
	for node in _main.find_children("*", "", true, false):
		if "headless_timeout_sec" in node:
			node.headless_timeout_sec = 0.0
	add_child(_main)
	await get_tree().process_frame
	_main._scene_registry[SCENE_ID] = {"cache_file_path": scene_file}
	_main._on_scene_selected(SCENE_ID)

	var report: Dictionary = await _await_terrain(120000)
	_check("01_TERRAIN_APPLIED", report.get("result") == "APPLIED", report)
	_check("02_COLLISION_GRANTED_EXACT", report.get("collision_applied") == "GRANTED_CANONICAL_MESH_EXACT", report)
	var parent: Node3D = _main._trixel32d_parent_nodes.get("SCENE_ROOT|%s" % PARENT_ID)
	var applied: Array = parent.get_children() if parent != null else []
	_check("03_ONE_NODE_UNDER_DECLARED_PARENT", applied.size() == 1, applied)
	if applied.size() == 1:
		_check_geometry(applied[0])
		await get_tree().physics_frame
		await get_tree().physics_frame
		_probe_heights()
		await _walk()
		var shot := OS.get_environment("TRIXEL32D_TERRAIN_SHOT")
		if not shot.is_empty():
			await _screenshot(shot)

	print("TRIXEL32D_TERRAIN_TEST_COUNT=%d" % _tests)
	print("TRIXEL32D_TERRAIN_FAILURE_COUNT=%d" % _failures)
	print("TRIXEL32D_TERRAIN_ALL_TESTS=%s" % ("true" if _failures == 0 else "false"))
	get_tree().quit(0 if _failures == 0 else 1)


func _await_terrain(timeout_ms: int) -> Dictionary:
	var box := {"report": {}}
	_main.trixel32d_terrain_applied.connect(func(slot, r): if slot == SLOT: box["report"] = r)
	var deadline := Time.get_ticks_msec() + timeout_ms
	while box["report"].is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	if box["report"].is_empty():
		return {"result": "TIMEOUT", "observation": _main.read_presentation_observation()}
	return box["report"]


func _check_geometry(node: Node3D) -> void:
	var ground: MeshInstance3D = node.get_node_or_null("Ground")
	var body: StaticBody3D = node.get_node_or_null("Collision")
	var collider: CollisionShape3D = body.get_node_or_null("Triangles") if body != null else null
	_check("04_GROUND_MESH_AND_STATIC_BODY", ground != null and collider != null and collider.shape is ConcavePolygonShape3D,
		node.get_children())
	if ground == null or collider == null:
		return
	_check("05_LAYER_MASK_AS_GRANTED", body.collision_layer == 1 and body.collision_mask == 0,
		[body.collision_layer, body.collision_mask])
	var drawn: PackedVector3Array = ground.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var colliding: PackedVector3Array = (collider.shape as ConcavePolygonShape3D).get_faces()
	_check("06_COLLIDER_IS_THE_DRAWN_TRIANGLES", drawn == colliding and drawn.size() == 128 * 128 * 6,
		[drawn.size(), colliding.size()])
	_check("07_NO_NODE_SCALE", node.global_transform == Transform3D.IDENTITY and body.global_transform == Transform3D.IDENTITY,
		node.global_transform)


func _probe_heights() -> void:
	var space := (_main.world as Node3D).get_world_3d().direct_space_state
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261220
	var hits := 0
	for i in range(400):
		var x := FIELD_MIN + rng.randf() * FIELD_SIZE
		var z := FIELD_MIN + rng.randf() * FIELD_SIZE
		var query := PhysicsRayQueryParameters3D.create(Vector3(x, 100.0, z), Vector3(x, -100.0, z), 1)
		var hit := space.intersect_ray(query)
		if not hit.is_empty():
			hits += 1
			print("TRIXEL32D_TERRAIN_PROBE %.6f %.6f %.6f" % [x, z, hit["position"].y])
	_check("08_EVERY_PROBE_HITS_THE_GROUND", hits == 400, hits)


func _walk() -> void:
	var walker := CharacterBody3D.new()
	walker.collision_layer = 0
	walker.collision_mask = 1
	walker.floor_max_angle = deg_to_rad(60.0)
	walker.floor_snap_length = 0.5
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.4
	capsule.height = 1.8
	shape.shape = capsule
	walker.add_child(shape)
	(_main.world as Node3D).add_child(walker)
	# Across the sand toward the rocky rise in the north-east, starting in open flats.
	var start := Vector3(-40.0, 30.0, 10.0)
	var direction := Vector3(1.0, 0.0, -0.6).normalized()
	walker.global_position = start
	var floors := 0
	for frame in range(60 * 14):
		walker.velocity.x = direction.x * 4.0
		walker.velocity.z = direction.z * 4.0
		walker.velocity.y = 0.0 if walker.is_on_floor() else walker.velocity.y - 9.8 / 60.0
		walker.move_and_slide()
		await get_tree().physics_frame
		if frame % 10 == 0 and walker.is_on_floor():
			floors += 1
			var p := walker.global_position
			print("TRIXEL32D_TERRAIN_WALK %.6f %.6f %.6f" % [p.x, p.y - 0.9, p.z])
	var travelled := Vector2(walker.global_position.x - start.x, walker.global_position.z - start.z).length()
	_check("09_WALKER_STANDS_AND_MOVES", floors > 40 and travelled > 10.0, {"floors": floors, "travelled": travelled})
	walker.queue_free()


func _screenshot(path: String) -> void:
	var camera := Camera3D.new()
	(_main.world as Node3D).add_child(camera)
	camera.global_position = Vector3(-70.0, 55.0, 70.0)
	camera.look_at(Vector3(5.0, 0.0, -5.0))
	camera.far = 600.0
	camera.make_current()
	for i in range(6):
		await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("TRIXEL32D_TERRAIN_SHOT=%s" % path)


func _check(name: String, passed: bool, detail: Variant) -> void:
	_tests += 1
	if passed:
		print("[TRIXEL32D_TERRAIN][%s] TRUE" % name)
	else:
		_failures += 1
		print("[TRIXEL32D_TERRAIN][%s] FALSE %s" % [name, JSON.stringify(detail)])

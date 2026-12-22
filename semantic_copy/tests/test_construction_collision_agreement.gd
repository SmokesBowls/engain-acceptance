extends Node

## Constructed collision agreement: Godot's physics against GodotSim's, on the same solids.
##
## Driven by EngAIn tier1/engainos/tests/test_construction_collision_agreement.py, which runs isolated real
## 8080 and 8765 for one Codex-constructed scene, derives walker probes from the scene's own architecture
## (doorways that fit, walkers wider than the opening, jambs, lintels, stair and causeway traversal both ways)
## and runs the same probes in GodotSim's spatial kernel.
##
## Here the real Mainline.tscn loads the scene; Main requests its terrain, architecture and placements, and
## presents what 8080 holds. Each probe is then a CharacterBody3D sphere moved with move_and_collide against only
## the EngAIn-constructed bodies (the terrain, architecture and placement mounts): Godot's physics finds every
## contact against Godot's colliders, and the response is GodotSim's (see _move), so any disagreement is one of
## geometry. End positions are written to TRIXEL32D_IT_PROBE_RESULTS; the harness compares both engines.

const MOUNTS := ["Trixel32DArchitecture_", "Trixel32DPlacements_", "Trixel32DTerrain_"]
const DAMPING := 0.98
const ARRIVE_M := 0.001
const PROBE_LAYER := 1 << 19
const MAX_SLIDES := 8

var _main: Node = null


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var url_8080 := OS.get_environment("TRIXEL32D_IT_8080")
	var url_8765 := OS.get_environment("TRIXEL32D_IT_8765")
	var scene_file := OS.get_environment("TRIXEL32D_IT_SCENE_FILE")
	var scene_id := OS.get_environment("TRIXEL32D_IT_SCENE_ID")
	var probes_file := OS.get_environment("TRIXEL32D_IT_PROBES")
	var results_file := OS.get_environment("TRIXEL32D_IT_PROBE_RESULTS")
	if url_8080.is_empty() or url_8765.is_empty() or scene_file.is_empty() or probes_file.is_empty() \
			or results_file.is_empty():
		print("COLLISION_AGREEMENT requires the EngAIn harness; not run")
		get_tree().quit(2)
		return
	SimClient.sim_base = url_8080
	SceneClient.api_base = url_8765
	VaultClient.runtime_base = url_8080
	var probes: Variant = JSON.parse_string(FileAccess.get_file_as_string(probes_file))
	if not probes is Dictionary:
		print("COLLISION_AGREEMENT probes file is not a JSON object")
		get_tree().quit(1)
		return

	_main = load("res://Mainline.tscn").instantiate()
	for node in _main.find_children("*", "", true, false):
		if "headless_timeout_sec" in node:
			node.headless_timeout_sec = 0.0
	add_child(_main)
	await get_tree().process_frame
	var box := {"architecture": {}, "placements": {}}
	_main.trixel32d_architecture_applied.connect(func(_slot, r): box["architecture"] = r)
	_main.trixel32d_placements_applied.connect(func(_slot, r): box["placements"] = r)
	_main._scene_registry[scene_id] = {"cache_file_path": scene_file}
	_main._on_scene_selected(scene_id)

	var deadline := Time.get_ticks_msec() + 240000
	while (box["architecture"].is_empty() or box["placements"].is_empty()) and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	print("COLLISION_AGREEMENT architecture=%s placements=%s" % [JSON.stringify(box["architecture"]),
		JSON.stringify(box["placements"])])
	if box["architecture"].get("result") != "APPLIED" or box["placements"].get("result") != "APPLIED":
		get_tree().quit(1)
		return
	for i in range(3):
		await get_tree().physics_frame  # the presented static bodies are in the physics space

	_mark_constructed_bodies()
	var results := {}
	for probe in probes["probes"]:
		results[probe["id"]] = _run_probe(probe, float(probes["dt"]))
	var out := FileAccess.open(results_file, FileAccess.WRITE)
	out.store_string(JSON.stringify({"results": results, "shapes": _presented_shapes()}))
	out.close()
	print("COLLISION_AGREEMENT_PROBES=%d" % results.size())
	get_tree().quit(0)


## Put every body EngAIn constructed (terrain, architecture, placements) on a probe-only layer as well: the probes
## collide with exactly those, as GodotSim's probe world holds only the constructed solids and ground. Anything
## else in the scene (player, kit props, CSG) is never on that layer.
func _mark_constructed_bodies() -> void:
	for mount in (_main.world as Node3D).get_children():
		var constructed := false
		for prefix in MOUNTS:
			constructed = constructed or String(mount.name).begins_with(prefix)
		if not constructed:
			continue
		for body in mount.find_children("*", "CollisionObject3D", true, false):
			(body as CollisionObject3D).collision_layer |= PROBE_LAYER


func _run_probe(probe: Dictionary, dt: float) -> Array:
	var body := CharacterBody3D.new()
	var shape := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = float(probe["radius"])
	shape.shape = sphere
	body.add_child(shape)
	body.collision_layer = 0
	body.collision_mask = PROBE_LAYER
	(_main.world as Node3D).add_child(body)
	var start: Array = probe["start"]
	body.global_position = Vector3(start[0], start[1], start[2])
	var target := Vector2(float(probe["target"][0]), float(probe["target"][1]))
	var g := float(probe["gravity"])
	var vel := Vector3.ZERO
	for t in range(int(probe["ticks"])):
		# The harness's controller, identical in GodotSim: steer at the target, arrive without overshooting.
		var to := target - Vector2(body.global_position.x, body.global_position.z)
		var dist := to.length()
		var step := Vector2.ZERO if dist < ARRIVE_M else to / dist * minf(float(probe["speed"]), dist / dt)
		# GodotSim's motion law (spatial3d_mr._integrate_physics): v = (v + g dt) * 0.98, then move by v dt.
		vel = Vector3(step.x, vel.y - g * dt, step.y) * DAMPING
		vel = _move(body, vel, vel * dt)
	var p := body.global_position
	body.queue_free()
	return [p.x, p.y, p.z]


## Move by `motion` with Godot's own contacts (a sphere swept against Godot's colliders) and GodotSim's response
## (collision_shapes._resolve_pass, spatial3d_mr._enforce_ground): on a walkable top face, or on the terrain, the
## walker keeps its horizontal motion and rides the surface, and stops falling; on any other contact it slides,
## losing only the velocity into the surface. Returns the velocity after the contacts.
func _move(body: CharacterBody3D, vel: Vector3, motion: Vector3) -> Vector3:
	for i in range(MAX_SLIDES):
		var c := body.move_and_collide(motion)
		if c == null:
			break
		var n := c.get_normal()
		var rem := c.get_remainder()
		var hit: Node = c.get_collider_shape() as Node
		var record: Variant = hit.get_meta("record", null) if hit != null else null
		var stands := false
		if record is Dictionary:  # an EngAIn solid: its walkable top face only
			var up := (hit as Node3D).global_transform.basis.y.normalized()
			stands = record.get("walkable") == true and n.dot(up) > 1.0 - 1e-4 and up.y > 0.0
		else:  # the terrain field (GodotSim's ground): any contact from above
			stands = n.y > 0.0
		if stands:
			if vel.y < 0.0:
				vel.y = 0.0
			rem.y = -(n.x * rem.x + n.z * rem.z) / n.y  # keep the horizontal motion, ride the surface
		else:
			var into := vel.dot(n)
			if into < 0.0:
				vel -= into * n
			rem -= rem.dot(n) * n
		motion = rem
		if motion.length() < 1e-9:
			break
	return vel


## The collision shapes Godot built, per entity: [size, centre, basis rows] in world space.
func _presented_shapes() -> Dictionary:
	var out := {}
	for mount in (_main.world as Node3D).get_children():
		var n := String(mount.name)
		if not (n.begins_with("Trixel32DArchitecture_") or n.begins_with("Trixel32DPlacements_")):
			continue
		for part in mount.get_children():
			var shapes: Array = []
			for cs in part.find_children("*", "CollisionShape3D", true, false):
				var t: Transform3D = (cs as Node3D).global_transform
				var size: Vector3 = (cs.shape as BoxShape3D).size if cs.shape is BoxShape3D \
					else Vector3((cs.shape as CylinderShape3D).radius * 2.0, (cs.shape as CylinderShape3D).height,
						(cs.shape as CylinderShape3D).radius * 2.0)
				var b := t.basis
				shapes.append({"size": [size.x, size.y, size.z], "center": [t.origin.x, t.origin.y, t.origin.z],
					"rows": [[b.x.x, b.y.x, b.z.x], [b.x.y, b.y.y, b.z.y], [b.x.z, b.y.z, b.z.z]]})
			out[String(part.get_meta("entity_id", part.name))] = shapes
	return out

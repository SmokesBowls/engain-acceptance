extends Node

## View one constructed scene through the real engine (no preview renderer): the real Mainline.tscn loads the
## scene against the EngAIn harness's isolated real 8080 + 8765 (tier1/engainos/tests/trixel32d_live_engine_support),
## Main requests its architecture and placements, EngAInOS has Trixel build and place them and applies them to
## 8080, and Main presents what 8080 holds. Then it saves views from the cameras in VIEW_CAMERAS:
## a JSON list of {"name", "at": [x, y, z], "look": [x, y, z]} into VIEW_SHOT_DIR/<name>.png.

var _main: Node = null


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	var url_8080 := OS.get_environment("TRIXEL32D_IT_8080")
	var url_8765 := OS.get_environment("TRIXEL32D_IT_8765")
	var scene_file := OS.get_environment("TRIXEL32D_IT_SCENE_FILE")
	var scene_id := OS.get_environment("TRIXEL32D_IT_SCENE_ID")
	var shot_dir := OS.get_environment("VIEW_SHOT_DIR")
	var cameras: Variant = JSON.parse_string(OS.get_environment("VIEW_CAMERAS"))
	if url_8080.is_empty() or url_8765.is_empty() or scene_file.is_empty() or shot_dir.is_empty() \
			or not cameras is Array:
		print("VIEW_CONSTRUCTED requires the EngAIn harness; not run")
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
	var box := {"architecture": {}, "placements": {}}
	_main.trixel32d_architecture_applied.connect(func(_slot, r): box["architecture"] = r)
	_main.trixel32d_placements_applied.connect(func(_slot, r): box["placements"] = r)
	_main._scene_registry[scene_id] = {"cache_file_path": scene_file}
	_main._on_scene_selected(scene_id)
	var deadline := Time.get_ticks_msec() + 240000
	while (box["architecture"].is_empty() or box["placements"].is_empty()) and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	print("VIEW_CONSTRUCTED architecture=%s" % JSON.stringify(box["architecture"]))
	print("VIEW_CONSTRUCTED placements=%s" % JSON.stringify(box["placements"]))
	for i in range(3):
		await get_tree().physics_frame
	var camera := Camera3D.new()
	(_main.world as Node3D).add_child(camera)
	camera.far = 600.0
	camera.make_current()
	for view in cameras:
		var at: Array = view["at"]
		var look: Array = view["look"]
		camera.global_position = Vector3(at[0], at[1], at[2])
		camera.look_at(Vector3(look[0], look[1], look[2]))
		for i in range(8):
			await RenderingServer.frame_post_draw
		var path := shot_dir.path_join(String(view["name"]) + ".png")
		get_viewport().get_texture().get_image().save_png(path)
		print("VIEW_CONSTRUCTED_SHOT=%s" % path)
	var report_file := OS.get_environment("VIEW_REPORT")
	if not report_file.is_empty():
		var out := FileAccess.open(report_file, FileAccess.WRITE)
		out.store_string(JSON.stringify({"architecture": box["architecture"], "placements": box["placements"],
			"presented": _presented()}))
		out.close()
	var ok: bool = box["architecture"].get("result") == "APPLIED" and box["placements"].get("result") == "APPLIED"
	get_tree().quit(0 if ok else 1)


## What Godot presents for each placed object: identity, asset, visual, frame and colliders (read back, not derived).
## The drawn size of a mesh visual in metres (its AABB times its scale), or [] for anything else.
func _drawn_size(visual: Node) -> Array:
	if not visual is MeshInstance3D or (visual as MeshInstance3D).mesh == null:
		return []
	var size: Vector3 = (visual as MeshInstance3D).mesh.get_aabb().size * (visual as Node3D).transform.basis.get_scale()
	return [snappedf(size.x, 0.0001), snappedf(size.y, 0.0001), snappedf(size.z, 0.0001)]


func _presented() -> Dictionary:
	var out := {}
	for mount in (_main.world as Node3D).get_children():
		if not String(mount.name).begins_with("Trixel32DPlacements_"):
			continue
		for node in mount.get_children():
			if not node.has_meta("entity_id"):
				continue
			var visual: Node = node.get_node_or_null("Visual")
			var shapes := []
			for cs in node.find_children("*", "CollisionShape3D", true, false):
				shapes.append((cs as CollisionShape3D).shape.get_class())
			var t: Transform3D = (node as Node3D).global_transform
			out[String(node.get_meta("entity_id"))] = {"asset_ref": node.get_meta("asset_ref"),
				"visual": visual.get_class() if visual != null else "",
				"asset_mismatch": node.get_meta("asset_mismatch", false),
				"mesh_closure_sha256": node.get_meta("mesh_closure_sha256", ""),
				"visual_aabb_m": _drawn_size(visual),
				"origin": [t.origin.x, t.origin.y, t.origin.z],
				"yaw_deg": rad_to_deg(t.basis.get_euler().y), "collision": shapes}
	return out

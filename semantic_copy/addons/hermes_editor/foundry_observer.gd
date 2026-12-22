extends SceneTree
## Fresh observation of what Foundry built, for Dragon. Runs only inside foundry_test_runner.gd's
## sandbox (no network, throwaway overlay over the tree, no keys or home visible), never in
## the editor: it instantiates the scene, runs it for a few frames and records the node tree.
## Args: <request_json> <output_json>; request = {"scene": "res://...", "frames": int, "capture": path?}.
## Headless Godot has no renderer, so that run is a structural observation, not a screenshot. Only
## when started with a real display and renderer (foundry_test_runner's private X server) and a
## "capture" path does it also save the last rendered frame as a PNG.

const MAX_NODES := 200


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		printerr("foundry_observer: expected <request_json> <output_json>")
		quit(2)
		return
	var request: Variant = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	request = request if typeof(request) == TYPE_DICTIONARY else {}
	var scene_path := String(request.get("scene", ""))
	if scene_path.is_empty():
		scene_path = String(ProjectSettings.get_setting("application/run/main_scene", ""))
	var frames := clampi(int(request.get("frames", 30)), 1, 600)
	var result := {"status": "not_observed", "scene": scene_path, "frames": 0, "node_count": 0, "lines": [], "summary": ""}
	var packed: Variant = load(scene_path) if not scene_path.is_empty() and ResourceLoader.exists(scene_path) else null
	if not (packed is PackedScene):
		result["summary"] = "no runnable scene (%s)" % (scene_path if not scene_path.is_empty() else "no main scene set")
		_write(args[1], result)
		quit(0)
		return
	var instance: Node = (packed as PackedScene).instantiate()
	if instance == null:
		result["summary"] = "%s could not be instantiated" % scene_path
		_write(args[1], result)
		quit(0)
		return
	root.add_child(instance)
	for i in frames:
		await process_frame
	var lines: Array = []
	var count := _walk(instance, instance, lines)
	result["status"] = "observed"
	result["frames"] = frames
	result["node_count"] = count
	result["lines"] = lines
	result["summary"] = "%s ran %d frames: %d nodes%s" % [scene_path, frames, count,
		"" if count <= MAX_NODES else " (first %d listed)" % MAX_NODES]
	var capture := String(request.get("capture", ""))
	if not capture.is_empty() and DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		if image != null and not image.is_empty() and image.save_png(capture) == OK:
			result["capture"] = {"path": capture, "width": image.get_width(), "height": image.get_height(),
				"renderer": "%s (%s)" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_current_rendering_driver_name()]}
	_write(args[1], result)
	quit(0)


func _walk(node: Node, top: Node, lines: Array) -> int:
	if lines.size() < MAX_NODES:
		var line := "%s (%s)" % [String(top.get_path_to(node)) if node != top else String(node.name), node.get_class()]
		if node is Node3D:
			var p: Vector3 = (node as Node3D).global_position
			line += " at (%.2f, %.2f, %.2f)" % [p.x, p.y, p.z]
		elif node is Node2D:
			var q: Vector2 = (node as Node2D).global_position
			line += " at (%.1f, %.1f)" % [q.x, q.y]
		elif node is Control:
			var r: Rect2 = (node as Control).get_rect()
			line += " rect (%.0f, %.0f, %.0f x %.0f)" % [r.position.x, r.position.y, r.size.x, r.size.y]
		if (node is CanvasItem and not (node as CanvasItem).visible) or (node is Node3D and not (node as Node3D).visible):
			line += " hidden"
		for prop in ["text"]:
			if prop in node and typeof(node.get(prop)) == TYPE_STRING and not String(node.get(prop)).is_empty():
				line += " text=%s" % JSON.stringify(String(node.get(prop)).left(80))
		var script: Variant = node.get_script()
		if script is Script and not String((script as Script).resource_path).is_empty():
			line += " script=" + String((script as Script).resource_path)
		lines.append(line)
	var count := 1
	for child in node.get_children():
		count += _walk(child, top, lines)
	return count


func _write(path: String, data: Dictionary) -> void:
	var writer := FileAccess.open(path, FileAccess.WRITE)
	if writer != null:
		writer.store_string(JSON.stringify(data))
		writer.close()

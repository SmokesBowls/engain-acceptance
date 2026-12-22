extends SceneTree
## Plays the two Codex scenes through the real host: Mainline.tscn, its signed /scene/load to the
## isolated EngAIn world, snapshot hydration, manifest-mapped kit pieces. Walks the player through
## both exits and saves a screenshot per step. Needs the isolated world (8785/8790), Xvfb and
## ENGAIN_MANIFEST_PATH + ENGAIN_SCENE_LOADER_* set.
##   godot --path . -s res://acceptance_game/kit/tests/drive_two_scenes.gd -- <screenshot dir>

var out_dir := ""
var failures: Array = []


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	out_dir = args[0] if args.size() > 0 else OS.get_user_data_dir()
	change_scene_to_file("res://Mainline.tscn")
	_run.call_deferred()


func _wait(sec: float) -> void:
	await create_timer(sec).timeout


func _player() -> Node:
	var main := current_scene
	var actors: Node = main.get("actors") if main else null
	if actors == null:
		return null
	for c in actors.get_children():
		if c.has_method("is_codex_player"):
			return c
	return null


func _shot(label: String) -> void:
	await _wait(0.5)
	var img := root.get_viewport().get_texture().get_image()
	var path := "%s/%s.png" % [out_dir, label]
	img.save_png(path)
	print("[drive] screenshot ", path)


func _walk(key: Key, sec: float) -> void:
	var ev := InputEventKey.new()
	ev.physical_keycode = key
	ev.pressed = true
	Input.parse_input_event(ev)
	await _wait(sec)
	ev = ev.duplicate()
	ev.pressed = false
	Input.parse_input_event(ev)


## Hold a key in short steps until a new player instance (a completed transition) appears.
func _walk_until_transition(key: Key, limit: float) -> void:
	var start_id := _player().get_instance_id()
	var t := 0.0
	while t < limit:
		await _walk(key, 0.1)
		t += 0.1
		var p := _player()
		if p == null or p.get_instance_id() != start_id:
			return


func _scene_id() -> String:
	return String(current_scene.get("_expected_snapshot_scene_id"))


func _count(kind: String) -> int:
	var n := 0
	for c in current_scene.get("actors").get_children():
		if String(c.get_meta("codex", {}).get("kind", "")) == kind:
			n += 1
	return n


func _check(cond: bool, what: String) -> void:
	print("[drive] %s %s" % ["PASS" if cond else "FAIL", what])
	if not cond:
		failures.append(what)


func _await_scene(sid: String, timeout: float, previous_id: int = 0) -> bool:
	var t := 0.0
	while t < timeout:
		var p := _player()
		if _scene_id() == sid and p != null and p.get_instance_id() != previous_id and p.is_inside_tree():
			return true
		await _wait(0.25)
		t += 0.25
	return false


func _run() -> void:
	await _wait(3.0)
	current_scene.call("_on_scene_selected", "scene.codex_compound_1")
	_check(await _await_scene("scene.codex_compound_1", 20.0), "compound_1 loaded through EngAIn with a player")
	await _wait(1.0)
	_check(_count("ground") == 1 and _count("prop") >= 5 and _count("exit") == 1, "compound_1 pieces from the Codex manifest")
	await _shot("01_compound_1")
	if "--dump" in OS.get_cmdline_user_args():
		for n in current_scene.find_children("*", "GeometryInstance3D", true, false):
			if not current_scene.get("actors").is_ancestor_of(n) and n.is_visible_in_tree():
				print("[dump] ", current_scene.get_path_to(n), " ", n.get_class(), " ", n.global_position, " ", (n as MeshInstance3D).mesh if n is MeshInstance3D else "")
	var p := _player()
	var start: Vector3 = p.global_position
	await _walk(KEY_D, 0.8)
	_check(p.global_position.x > start.x + 1.0, "player moves (D)")
	await _shot("02_compound_1_moved")
	# collision: walk into the east wall line for 4 s; must stop before z = -9
	await _walk(KEY_W, 4.0)
	_check(_player() == p and p.global_position.z > -9.0, "wall stops the player (z=%.2f)" % p.global_position.z)
	# back off the wall, line up with the door at x = 0, then walk north into it
	await _walk(KEY_S, 0.6)
	await _walk(KEY_A, 0.8)
	var t := 0.0
	while absf(p.global_position.x) > 0.2 and t < 4.0:
		await _walk(KEY_A if p.global_position.x > 0.0 else KEY_D, 0.1)
		t += 0.1
	var before := p.get_instance_id()
	await _walk_until_transition(KEY_W, 3.0)
	_check(await _await_scene("scene.codex_compound_1_command_center", 20.0, before), "exit -> command center through EngAIn")
	await _wait(1.0)
	p = _player()
	_check(p != null and absf(p.global_position.z - 2.8) < 0.6, "arrived at the command-center door (%s)" % (p.global_position if p else null))
	await _shot("03_command_center")
	before = p.get_instance_id()
	await _walk_until_transition(KEY_S, 4.0)
	_check(await _await_scene("scene.codex_compound_1", 20.0, before), "exit -> back to compound_1")
	await _wait(1.0)
	p = _player()
	_check(p != null and absf(p.global_position.z + 5.5) < 0.8, "arrived at the compound door (%s)" % (p.global_position if p else null))
	await _shot("04_back_in_compound_1")
	print("[drive] RESULT ", "PASS" if failures.is_empty() else "FAIL %s" % [failures])
	quit(0 if failures.is_empty() else 1)

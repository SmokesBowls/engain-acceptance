extends SceneTree
## Plays the ch036 Codex scenes through the real host, as drive_two_scenes.gd does for ch030: Mainline.tscn,
## signed /scene/load to the isolated EngAIn world, snapshot hydration, manifest-mapped kit pieces.
## Jorik (player) starts in Env · Heartpeak, walks through the spire's fold to Env · obsidian stairwell and back.
## Needs the world (8785/8790), Xvfb, ENGAIN_MANIFEST_PATH (out/engain_ch036) + ENGAIN_SCENE_LOADER_* set.
##   godot --path . -s res://acceptance_game/kit/tests/drive_ch036.gd -- <screenshot dir>

const HEARTPEAK := "scene.codex_heartpeak"
const STAIRWELL := "scene.codex_obsidian_stairwell"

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
	var actors: Node = current_scene.get("actors") if current_scene else null
	if actors == null:
		return null
	for c in actors.get_children():
		if c.has_method("is_codex_player"):
			return c
	return null


func _shot(label: String) -> void:
	# Without Dragon's presence service the host floats a red placeholder sphere near the camera (it is
	# re-created on every scene load); hide it so the picture shows the scene. Test-only: the host is unchanged.
	for n in root.find_children("EngAIn_Dragon_Placeholder*", "", true, false):
		n.visible = false
	await _wait(0.5)
	var path := "%s/%s.png" % [out_dir, label]
	root.get_viewport().get_texture().get_image().save_png(path)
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


func _has(entity_id: String) -> bool:
	return current_scene.get("actors").get_node_or_null(entity_id) != null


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


func _line_up_x(p: Node, x: float) -> void:
	var t := 0.0
	while absf(p.global_position.x - x) > 0.2 and t < 4.0:
		await _walk(KEY_A if p.global_position.x > x else KEY_D, 0.1)
		t += 0.1


func _run() -> void:
	await _wait(3.0)
	# The host refuses a scene load while its boot-time embodiment request is in flight
	# ("in_flight=embodiment_contract blocked=scene/load"), so retry the first selection a few times.
	var loaded := false
	for attempt in 5:
		current_scene.call("_on_scene_selected", HEARTPEAK)
		if await _await_scene(HEARTPEAK, 6.0):
			loaded = true
			break
	_check(loaded, "Heartpeak loaded through EngAIn with a player")
	if not loaded:
		print("[drive] RESULT FAIL %s" % [failures])
		quit(1)
		return
	await _wait(1.0)
	var p := _player()
	var meta: Dictionary = p.get_meta("codex", {}) if p else {}
	_check(String(meta.get("record_ref", "")) == "proposed.char.jorik", "the player is Jorik (%s)" % meta.get("record_ref", "?"))
	_check(_count("ground") == 1 and _count("wall") == 1 and _count("prop") == 2 and _count("exit") == 1,
		"Heartpeak pieces from the Codex manifest (ground, wall, spire + arch, fold)")
	_check(_has("heartpeak__heartpeak_spire"), "the Heartpeak spire is in the scene")
	_check(p != null and absf(p.global_position.z - 2.0) < 0.6, "Jorik starts south of the spire (%s)" % (p.global_position if p else null))
	await _shot("01_heartpeak")
	if "--dump" in OS.get_cmdline_user_args():
		for n in current_scene.find_children("*", "GeometryInstance3D", true, false):
			if n.is_visible_in_tree():
				print("[dump] ", current_scene.get_path_to(n), " ", n.get_class(), " ", n.global_position, " ", (n as MeshInstance3D).mesh if n is MeshInstance3D else "")
	var start: Vector3 = p.global_position
	await _walk(KEY_D, 0.8)
	_check(p.global_position.x > start.x + 1.0, "Jorik moves (D)")
	await _shot("02_heartpeak_moved")
	await _line_up_x(p, 0.0)
	var before := p.get_instance_id()
	await _walk_until_transition(KEY_W, 4.0)
	_check(await _await_scene(STAIRWELL, 20.0, before), "spire fold -> obsidian stairwell through EngAIn")
	await _wait(1.0)
	p = _player()
	_check(p != null and absf(p.global_position.z - 7.0) < 0.8, "arrived at the stairwell's foot (%s)" % (p.global_position if p else null))
	_check(_count("ground") == 1 and _count("prop") == 2 and _count("exit") == 1, "stairwell pieces from the Codex manifest")
	await _shot("03_obsidian_stairwell")
	before = p.get_instance_id()
	await _walk_until_transition(KEY_S, 4.0)
	_check(await _await_scene(HEARTPEAK, 20.0, before), "fold -> back to Heartpeak")
	await _wait(1.0)
	p = _player()
	_check(p != null and absf(p.global_position.z - 2.0) < 0.8, "arrived back by the spire (%s)" % (p.global_position if p else null))
	await _shot("04_back_in_heartpeak")
	print("[drive] RESULT ", "PASS" if failures.is_empty() else "FAIL %s" % [failures])
	quit(0 if failures.is_empty() else 1)

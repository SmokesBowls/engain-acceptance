extends SceneTree
## Loads a chapter cast scene (codex scenes --cast) through the real host: signed /scene/load, snapshot hydration.
## Checks every cast character stands as a capsule actor and the player is there; saves one screenshot.
## Same environment as drive_ch036.gd (world 8785/8790, Xvfb, ENGAIN_MANIFEST_PATH, ENGAIN_SCENE_LOADER_*).
##   godot --path . -s res://acceptance_game/kit/tests/drive_cast.gd -- <screenshot dir> <scene id> <expected count>

var failures: Array = []


func _initialize() -> void:
	change_scene_to_file("res://Mainline.tscn")
	_run.call_deferred()


func _wait(sec: float) -> void:
	await create_timer(sec).timeout


func _check(cond: bool, what: String) -> void:
	print("[drive] %s %s" % ["PASS" if cond else "FAIL", what])
	if not cond:
		failures.append(what)


func _capsules(prefix: String) -> Array:
	var out := []
	for c in current_scene.get("actors").get_children():
		if String(c.name).begins_with(prefix) and c.get_node_or_null("Capsule") is MeshInstance3D:
			out.append(String(c.name))
	return out


func _has_player() -> bool:
	for c in current_scene.get("actors").get_children():
		if c.has_method("is_codex_player"):
			return true
	return false


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var out_dir: String = args[0]
	var sid: String = args[1]
	var expected := int(args[2])
	var prefix := sid.trim_prefix("scene.codex_") + "__"
	await _wait(3.0)
	var loaded := false
	for attempt in 5:  # the boot-time embodiment request blocks the first scene load (see drive_ch036.gd)
		current_scene.call("_on_scene_selected", sid)
		for i in 24:
			await _wait(0.25)
			if String(current_scene.get("_expected_snapshot_scene_id")) == sid and _has_player():
				loaded = true
				break
		if loaded:
			break
	_check(loaded, "%s loaded through EngAIn with a player" % sid)
	await _wait(1.0)
	var caps := _capsules(prefix)
	caps.sort()
	print("[drive] capsules ", caps)
	_check(caps.size() == expected, "%d capsule actors (expected %d)" % [caps.size(), expected])
	for n in root.find_children("EngAIn_Dragon_Placeholder*", "", true, false):
		n.visible = false
	await _wait(0.5)
	var path := "%s/%s.png" % [out_dir, sid]
	root.get_viewport().get_texture().get_image().save_png(path)
	print("[drive] screenshot ", path)
	print("[drive] DONE failures=", failures.size())
	quit(1 if failures.size() else 0)

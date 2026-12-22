extends SceneTree
## Forces the collision drive_ch036 hit by chance: a background poll holds SimClient's single HTTP slot when a
## scene load arrives. The load must queue and complete (not be dropped); a cancelled queued load must stay silent.
## Needs a runtime (ENGAIN_RUNTIME_BASE) and scene-load credentials, as drive_ch036.gd.
##   godot --headless --path . -s res://acceptance_game/kit/tests/simclient_queue_check.gd

const DOC := "/mnt/data-drive/Ob-Scene-EngAIn/unified-codex-prototype/out/engain_ch036/scenes/scene.codex_heartpeak.json"
var failures: Array = []
var responses: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, label: String) -> void:
	print("[queue] %s %s" % ["PASS" if ok else "FAIL", label])
	if not ok:
		failures.append(label)


func _run() -> void:
	var sim: Node = root.get_node("SimClient")
	sim.scene_load_response.connect(func(t: int, _p: Dictionary) -> void: responses[t] = "ok")
	sim.scene_load_failed.connect(func(t: int, d: String, c: int) -> void: responses[t] = "failed %s %s" % [c, d.left(200)])
	await create_timer(0.5).timeout
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DOC))

	sim.fetch_pending_embodiment_contract()
	var d: int = sim.load_scene_doc(doc, 101)
	_check(d == sim.SceneLoadDispatch.DISPATCHED, "load during a poll is accepted (outcome %s)" % d)
	for i in 100:
		if responses.has(101):
			break
		await create_timer(0.1).timeout
	_check(responses.get(101) == "ok", "queued load reached EngAIn and loaded (%s)" % responses.get(101))

	sim.fetch_pending_embodiment_contract()
	sim.load_scene_doc(doc, 102)
	sim.cancel_scene_load(102)
	await create_timer(2.0).timeout
	_check(not responses.has(102), "cancelled queued load sends nothing")

	sim.fetch_pending_embodiment_contract()
	await create_timer(1.0).timeout
	_check(not sim._in_flight and sim._queued_scene_load.is_empty(), "slot free afterwards")
	print("[queue] RESULT %s" % ("PASS" if failures.is_empty() else "FAIL %s" % [failures]))
	quit(0 if failures.is_empty() else 1)

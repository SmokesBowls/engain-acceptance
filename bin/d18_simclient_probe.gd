extends SceneTree
## D18 acceptance probe: the copy's real SimClient signs one /scene/load to the isolated
## runtime (8790) with the launch-provided ENGAIN_SCENE_LOADER_* credential.
## D18_SCENE_DOC names a JSON scene document. Exit 0 = loaded, 1 = refused, 2 = not dispatched.

func _initialize() -> void:
	var sim: Node = load("res://autoload/SimClient.gd").new()
	root.add_child(sim)
	sim.scene_load_response.connect(func(_t: int, payload: Dictionary) -> void:
		print("D18_PROBE loaded ", JSON.stringify(payload))
		quit(0))
	sim.scene_load_failed.connect(func(_t: int, detail: String, code: int) -> void:
		print("D18_PROBE refused ", code, " ", detail.left(400))
		quit(1))
	await process_frame  # SimClient._ready (which loads the credential) runs once it is in the tree
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string(OS.get_environment("D18_SCENE_DOC")))
	var dispatch: int = sim.load_scene_doc(doc if doc is Dictionary else {}, 1)
	print("D18_PROBE dispatch ", dispatch)
	if dispatch != 0:
		quit(2)

extends SceneTree
## trixel_obj_mesh.gd: builds a pinned Trixel OBJ at its measured size, and refuses one whose pinned hash differs.
## Usage: godot --headless --path . --script res://tests/test_trixel_obj_mesh.gd -- <mesh entry json>

const TrixelObjMesh = preload("res://trixel_proof/trixel32d_placement/godot/trixel_obj_mesh.gd")


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var entry: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var checks := {}
	var mesh := TrixelObjMesh.build(entry)
	var want := Vector3(float(entry["size_m"][0]), float(entry["size_m"][1]), float(entry["size_m"][2]))
	checks["01_BUILDS"] = mesh != null
	checks["02_AT_MEASURED_SIZE"] = mesh != null and mesh.get_aabb().size.is_equal_approx(want)
	checks["03_TRIANGLES"] = mesh != null and mesh.surface_get_array_len(0) == int(entry["triangles"]) * 3
	var mat: StandardMaterial3D = mesh.surface_get_material(0) if mesh != null else null
	checks["04_TEXTURED_NEAREST"] = mat != null and mat.albedo_texture != null \
		and mat.texture_filter == BaseMaterial3D.TEXTURE_FILTER_NEAREST
	var tampered := entry.duplicate(true)
	tampered["closure_sha256"] = "tampered"
	tampered["textures"][0]["sha256"] = "0".repeat(64)
	checks["05_REFUSES_CHANGED_TEXTURE"] = TrixelObjMesh.build(tampered) == null and "pinned" in TrixelObjMesh.last_error
	var ok := not checks.values().has(false)
	print("TRIXEL_OBJ_MESH=%s %s" % [ok, checks])
	quit(0 if ok else 1)

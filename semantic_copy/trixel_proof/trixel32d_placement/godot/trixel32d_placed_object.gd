extends Node3D
## Presents one placed object exactly as GodotSim holds it (Trixel lane C). Godot decides nothing here.
##
## `entity` is a runtime bridge entity whose `placement` EngAInOS validated against GodotSim's ground:
##   placement.anchor_position / basis_rows   the object's physical frame (this node's transform, unit scale)
##   placement.visual   billboard: {origin, scale} - a Sprite3D turning to the camera about Y, never rotated by the
##                      placement; mesh: {origin, basis_rows, scale} - the asset (or the declared box) in that frame
## `collision` is what GodotSim holds for the entity (snapshot.spatial.entities[id].collision,
## engain.collision_shapes.v1): Trixel's collider, which becomes the StaticBody3D unchanged. Godot derives none.
## `asset` is the asset registry entry for entity.asset_ref (engain.assets_manifest.v1), or {} when none is
## assigned: a Codex sprite entry (codex.texture + codex.region), a Trixel OBJ mesh (entry.mesh, its files pinned by
## SHA-256; trixel_obj_mesh.gd) or a scene path. Without one, or when it does not match what Trixel measured, the
## declared box is drawn, so a missing or changed asset never moves or resizes anything.

const CodexTexture = preload("res://acceptance_game/kit/codex_texture.gd")
const CollisionShapes = preload("res://trixel_proof/collision/engain_collision_shapes.gd")
const TrixelObjMesh = preload("res://trixel_proof/trixel32d_placement/godot/trixel_obj_mesh.gd")

var p_anchor := "bottom_center"
var asset_kind := ""


static func basis_from_rows(rows: Array) -> Basis:
	return Basis(Vector3(rows[0][0], rows[1][0], rows[2][0]), Vector3(rows[0][1], rows[1][1], rows[2][1]),
		Vector3(rows[0][2], rows[1][2], rows[2][2]))


static func vec3(v: Array) -> Vector3:
	return Vector3(float(v[0]), float(v[1]), float(v[2]))


func present(entity: Dictionary, asset: Dictionary, collision: Array) -> bool:
	var p: Dictionary = entity["placement"]
	name = String(entity["entity_id"]).validate_node_name()
	set_meta("entity_id", entity["entity_id"])
	set_meta("asset_ref", entity.get("asset_ref"))
	set_meta("construction", entity.get("construction", {}))
	transform = Transform3D(basis_from_rows(p["basis_rows"]), vec3(p["anchor_position"]))
	var dims := vec3(p["dimensions_m"])
	var visual: Dictionary = p["visual"]
	var world_to_local := transform.affine_inverse()
	p_anchor = String(p.get("anchor", "bottom_center"))
	asset_kind = String(p.get("asset_kind", ""))
	# What Trixel sized the visual to: its own visual_size_m (uniform by default, independent of the collider), or,
	# from a Trixel older than 2026-12-22, the physical dimensions it then always stretched to.
	var drawn_m := vec3(p["visual_size_m"]) if p.has("visual_size_m") else dims
	if visual["type"] == "billboard":
		_present_billboard(visual, dims, drawn_m, asset, world_to_local)
	else:
		_present_mesh(visual, dims, drawn_m, asset, world_to_local)
	if collision.is_empty():
		return true
	var body := CollisionShapes.build_body(collision, world_to_local)
	if body == null:
		return false
	add_child(body)
	return true


func _present_billboard(visual: Dictionary, dims: Vector3, drawn_m: Vector3, asset: Dictionary, world_to_local: Transform3D) -> void:
	var codex: Dictionary = asset.get("codex", {})
	var tex: Texture2D = CodexTexture.load_region(String(codex["texture"]), codex.get("region", null)) \
		if codex.has("texture") else null
	if tex == null:
		_box(dims, String(p_anchor))
		return
	var scale_v := vec3(visual["scale"])  # metres per asset pixel, from Trixel's asset frame
	# Present an asset only at the size Trixel placed it: a sprite whose pixels differ from the ones Trixel scaled
	# (another asset than the one measured, or a box placement) would be drawn at the wrong size. Draw the
	# declared box and say so: the environment needs rebuilding with this asset.
	var drawn := Vector2(tex.get_width() * scale_v.x, tex.get_height() * scale_v.y)
	if String(asset_kind) != "sprite_2d" or absf(drawn.x - drawn_m.x) > 0.01 * drawn_m.x or absf(drawn.y - drawn_m.y) > 0.01 * drawn_m.y:
		push_warning("[trixel32d_placed_object] %s: asset %s px does not match its placement (%s m); rebuild to use it" \
			% [name, tex.get_size(), Vector2(drawn_m.x, drawn_m.y)])
		set_meta("asset_mismatch", true)
		_box(dims, String(p_anchor))
		return
	var sprite := Sprite3D.new()
	sprite.name = "Visual"
	sprite.texture = tex
	sprite.pixel_size = scale_v.y
	sprite.scale = Vector3(scale_v.x / scale_v.y, 1.0, 1.0)
	sprite.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
	sprite.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	sprite.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	sprite.shaded = false
	sprite.position = world_to_local * vec3(visual["origin"])
	add_child(sprite)


func _present_mesh(visual: Dictionary, dims: Vector3, drawn_m: Vector3, asset: Dictionary, world_to_local: Transform3D) -> void:
	var path := String(asset.get("path", ""))
	var node: Node3D = null
	if asset.get("mesh") is Dictionary:
		node = _trixel_mesh(asset["mesh"], vec3(visual["scale"]), drawn_m)
	elif not asset.has("codex") and (path.ends_with(".glb") or path.ends_with(".gltf") or path.ends_with(".tscn") \
			or path.ends_with(".scn")):
		var packed := load(path) as PackedScene
		node = packed.instantiate() as Node3D if packed != null else null
	if node == null:
		_box(dims, String(p_anchor))
		return
	node.name = "Visual"
	var world := Transform3D(basis_from_rows(visual["basis_rows"]).scaled_local(vec3(visual["scale"])),
		vec3(visual["origin"]))
	node.transform = world_to_local * world
	add_child(node)


## The pinned Trixel mesh, only when it is the mesh Trixel measured and placed (same bounds at Trixel's scale);
## otherwise null, with a warning and asset_mismatch set, so the declared box is drawn instead.
func _trixel_mesh(entry: Dictionary, scale_v: Vector3, drawn_m: Vector3) -> MeshInstance3D:
	var mesh := TrixelObjMesh.build(entry)
	if mesh == null:
		push_warning("[trixel32d_placed_object] %s: mesh not drawn: %s" % [name, TrixelObjMesh.last_error])
		set_meta("asset_mismatch", true)
		return null
	var drawn := mesh.get_aabb().size * scale_v
	var off := (drawn - drawn_m).abs()
	if String(asset_kind) != "mesh_3d" or off.x > 0.01 * drawn_m.x or off.y > 0.01 * drawn_m.y or off.z > 0.01 * drawn_m.z:
		push_warning("[trixel32d_placed_object] %s: mesh %s m does not match its placement (%s m); rebuild to use it" \
			% [name, drawn, drawn_m])
		set_meta("asset_mismatch", true)
		return null
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	set_meta("mesh_closure_sha256", String(entry.get("closure_sha256", "")))
	return mi


func _box(dims: Vector3, anchor: String) -> void:
	# The declared box in the object's own frame: a bottom-centre anchor is its base, a centre anchor its middle.
	var mi := MeshInstance3D.new()
	mi.name = "Visual"
	var box := BoxMesh.new()
	box.size = dims
	mi.mesh = box
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.62, 0.55, 0.45)
	mi.material_override = mat
	mi.position = Vector3(0.0, dims.y / 2.0, 0.0) if anchor == "bottom_center" else Vector3.ZERO
	add_child(mi)

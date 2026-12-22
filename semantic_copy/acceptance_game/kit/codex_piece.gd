extends Node3D
## One Codex structure (ground | water | wall | prop | exit), built from its asset-manifest entry.
## Main._spawn_bridge_entity instances this scene for every entity the active manifest maps here and
## calls apply_asset(entry, entity). The visual is whatever the manifest names: replacing the asset
## means changing the Codex slot and re-emitting, never editing this file.

const CodexTexture := preload("res://acceptance_game/kit/codex_texture.gd")
const TrixelObjMesh := preload("res://trixel_proof/trixel32d_placement/godot/trixel_obj_mesh.gd")

var codex: Dictionary = {}


func apply_asset(entry: Dictionary, entity: Dictionary) -> void:
	codex = entry.get("codex", {})
	set_meta("entity_id", String(entity.get("entity_id", name)))
	set_meta("codex", codex)
	var kind := String(codex.get("kind", ""))
	var size: Array = codex.get("size", [1.0, 1.0])
	var w := float(size[0])
	var h := float(size[1])
	match kind:
		"ground", "water":
			_build_flat(w, h, kind == "water")
		"wall":
			_build_upright(w, h, false)
		"prop":
			if entry.get("mesh") is Dictionary:
				_build_mesh(entry["mesh"], w, h)
			else:
				_build_upright(w, h, true)
		"exit":
			_build_exit(w, h)
		_:
			push_warning("[codex_piece] unknown kind %s for %s" % [kind, name])


## A Trixel mesh (pinned files, trixel_obj_mesh.gd) scaled uniformly to the structure's height, its bounding-box
## bottom centre on this node. Nothing is drawn (with a warning) when a pinned file changed.
func _build_mesh(entry: Dictionary, w: float, h: float) -> void:
	var mesh := TrixelObjMesh.build(entry)
	if mesh == null:
		push_warning("[codex_piece] %s: mesh not drawn: %s" % [name, TrixelObjMesh.last_error])
		return
	var box := mesh.get_aabb()
	var k := h / box.size.y
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.scale = Vector3(k, k, k)
	mi.position = -Vector3(box.get_center().x, box.position.y, box.get_center().z) * k
	add_child(mi)
	if bool(codex.get("solid", true)):
		_add_box(Vector3(w, h, w), Vector3(0, h * 0.5, 0))


func _texture() -> Texture2D:
	return CodexTexture.load_region(String(codex.get("texture", "")), codex.get("region", null))


func _build_flat(w: float, d: float, blocks: bool) -> void:
	var tex := _texture()
	var mesh := PlaneMesh.new()
	mesh.size = Vector2(w, d)
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = tex
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var tile = codex.get("tile", null)
	if tile != null and float(tile) > 0.0:
		mat.texture_repeat = true
		mat.uv1_scale = Vector3(w / float(tile), d / float(tile), 1.0)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position.y = 0.01 if blocks else 0.0  # water sits just above the ground it overlaps
	add_child(mi)
	# Ground is a floor; water is a barrier the player cannot walk into.
	if blocks:
		_add_box(Vector3(w, 2.0, d), Vector3(0, 1.0, 0))
	else:
		_add_box(Vector3(w, 0.2, d), Vector3(0, -0.1, 0))


func _build_upright(w: float, h: float, billboard: bool) -> void:
	var tex := _texture()
	if tex == null:
		return
	var sprite := Sprite3D.new()
	sprite.texture = tex
	sprite.pixel_size = h / float(tex.get_height())
	sprite.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	sprite.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	sprite.shaded = false
	if billboard:
		sprite.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
	else:
		# walls keep their authored width
		sprite.scale.x = w / (tex.get_width() * sprite.pixel_size)
	sprite.position.y = h * 0.5
	add_child(sprite)
	if bool(codex.get("solid", true)):
		if billboard:
			_add_box(Vector3(w * 0.6, h, w * 0.6), Vector3(0, h * 0.5, 0))
		else:
			_add_box(Vector3(w, h, 0.4), Vector3(0, h * 0.5, 0))


func _build_exit(w: float, d: float) -> void:
	var area := Area3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(w, 2.0, d)
	shape.shape = box
	shape.position.y = 1.0
	area.add_child(shape)
	area.body_entered.connect(_on_exit_entered)
	add_child(area)


func _on_exit_entered(body: Node) -> void:
	if not body.has_method("is_codex_player"):
		return
	var target := String(codex.get("to_scene", ""))
	var main := get_tree().current_scene
	if target.is_empty() or main == null or not main.has_method("_on_scene_selected"):
		push_warning("[codex_piece] exit %s cannot transition to %s" % [name, target])
		return
	CodexTexture.arrive_from = String(codex.get("record_ref", ""))
	print("[codex_piece] exit %s -> %s" % [name, target])
	# The host's own scene-load path: signed /scene/load to EngAIn, snapshot, entity hydration.
	main.call_deferred("_on_scene_selected", target)


func _add_box(size: Vector3, offset: Vector3) -> void:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	shape.position = offset
	body.add_child(shape)
	add_child(body)

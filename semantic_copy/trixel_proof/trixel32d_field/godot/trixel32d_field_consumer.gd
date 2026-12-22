extends RefCounted

## Trixel 3.2d lane B consumer: a recipe patch field (trixel.recipe_patch_field_build.v1,
## from trixel3.2d tools/build_recipe_patch_field_v1.py) becomes one ground node.
##
## Consumer only: it checks what it is given and never invents geometry.
##  - Every cell is Trixel's canonical top: corners nw, ne, sw, se and triangles
##    (nw, ne, sw) (ne, se, sw), the same split GodotSim's ground query uses
##    (tier2/godotsim/kernels/ground_field.py).
##  - The authorized transform is baked into ONE scene-space triangle array. The
##    render mesh and the ConcavePolygonShape3D are both built from that array and
##    compared after construction, so collision is the drawn triangles, not merely
##    the same height samples. Nothing is scaled at the node: physics never sees a
##    non-uniform scale.
##  - Artwork: each cell shows its own recipe's atlas tile, UV from the cell address
##    across the patch's 16x16 art region (one tile pixel per cell).
##
## The payload's bytes are bound by the authorization; the atlas is bound by the
## payload (recipe_atlas.png_sha256) and lives next to it.

const PAYLOAD_CONTRACT := "trixel.recipe_patch_field_build.v1"
const FIELD_CONTRACT := "trixel.global_sample_patch_field.v1"
const ATLAS_FILENAME := "recipe_atlas.png"
const CELLS := 16
const SAMPLES := 17
const REPORT_CONTRACT := "godot.trixel32d_field_consume_report.v1"


## Returns {"report": Dictionary, "node": Node3D or null, "faces": PackedVector3Array}.
## node: Node3D holding "Ground" (MeshInstance3D) and "Collision" (StaticBody3D with
## one ConcavePolygonShape3D on the given layer/mask). Not added to any tree.
static func consume_file(payload_path: String, expected_sha256: String, authorized: Transform3D,
		collision_layer: int, collision_mask: int) -> Dictionary:
	var bytes := FileAccess.get_file_as_bytes(payload_path)
	if bytes.is_empty():
		return _fail("payload could not be read")
	if _sha256(bytes) != expected_sha256:
		return _fail("payload bytes do not match the expected sha256")
	var doc: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not doc is Dictionary or doc.get("contract_id") != PAYLOAD_CONTRACT:
		return _fail("payload is not a %s document" % PAYLOAD_CONTRACT)
	if authorized.basis.determinant() <= 0.0:
		return _fail("authorized transform must keep orientation (positive determinant)")
	var field: Variant = doc.get("field")
	var patches: Variant = doc.get("patches")
	var atlas_info: Variant = doc.get("recipe_atlas")
	var cell_recipes: Variant = doc.get("cell_recipes")
	if not field is Dictionary or field.get("contract_id") != FIELD_CONTRACT or not patches is Array \
			or not atlas_info is Dictionary or not cell_recipes is Array or doc.get("cell_order") != "row_major_z_then_x":
		return _fail("payload does not carry a global-sample patch field")
	var dims: Variant = field.get("field_patch_dimensions")
	var origin: Variant = field.get("field_patch_origin")
	if not dims is Array or dims.size() != 2 or not origin is Array or origin.size() != 2:
		return _fail("field patch dimensions/origin are malformed")
	var width := int(dims[0])
	var depth := int(dims[1])
	var cells_x := width * CELLS
	var cells_z := depth * CELLS
	var samples_x := cells_x + 1
	var samples_z := cells_z + 1
	if width < 1 or depth < 1 or patches.size() != width * depth or cell_recipes.size() != cells_x * cells_z:
		return _fail("patch or cell counts do not match the field dimensions")

	# Atlas: bound by sha in the authorized payload, read from beside it.
	var atlas_bytes := FileAccess.get_file_as_bytes(payload_path.get_base_dir().path_join(ATLAS_FILENAME))
	if atlas_bytes.is_empty() or _sha256(atlas_bytes) != atlas_info.get("png_sha256"):
		return _fail("recipe atlas is missing or does not match recipe_atlas.png_sha256")
	var image := Image.new()
	if image.load_png_from_buffer(atlas_bytes) != OK:
		return _fail("recipe atlas is not a PNG")
	var atlas_px: Variant = atlas_info.get("pixel_dimensions")
	if not atlas_px is Array or atlas_px.size() != 2 or image.get_width() != int(atlas_px[0]) or image.get_height() != int(atlas_px[1]):
		return _fail("recipe atlas does not match recipe_atlas.pixel_dimensions")
	var tiles: Variant = atlas_info.get("tiles")
	if not tiles is Dictionary:
		return _fail("recipe atlas tiles are malformed")

	# Global samples, seam-checked: one value per global address (float64, as authored).
	var global := PackedFloat64Array()
	global.resize(samples_x * samples_z)
	var seen := PackedByteArray()
	seen.resize(samples_x * samples_z)
	for patch in patches:
		var address: Variant = patch.get("patch_address") if patch is Dictionary else null
		var values: Variant = patch.get("elevation_samples") if patch is Dictionary else null
		if not address is Array or address.size() != 2 or not values is Array or values.size() != SAMPLES * SAMPLES:
			return _fail("malformed patch packet")
		var px := int(address[0]) - int(origin[0])
		var pz := int(address[1]) - int(origin[1])
		if px < 0 or px >= width or pz < 0 or pz >= depth:
			return _fail("patch %s lies outside the field" % str(address))
		for lz in range(SAMPLES):
			for lx in range(SAMPLES):
				var gi := (pz * CELLS + lz) * samples_x + px * CELLS + lx
				var v := float(values[lz * SAMPLES + lx])
				if seen[gi] == 1 and global[gi] != v:
					return _fail("conflicting elevation at a shared global sample")
				global[gi] = v
				seen[gi] = 1
	if seen.count(0) != 0:
		return _fail("field does not cover every global sample")

	# One scene-space triangle list: positions are both the mesh and the collider.
	var aw := float(image.get_width())
	var ah := float(image.get_height())
	var normal_basis := authorized.basis.inverse().transposed()
	var faces := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	faces.resize(cells_x * cells_z * 6)
	normals.resize(faces.size())
	uvs.resize(faces.size())
	var corner_offsets := [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]  # nw ne sw se
	var order := [0, 1, 2, 1, 3, 2]  # compile_canonical_top: (nw, ne, sw) (ne, se, sw)
	var w := 0
	for gz in range(cells_z):
		for gx in range(cells_x):
			var recipe: Variant = cell_recipes[gz * cells_x + gx]
			var tile: Variant = tiles.get(recipe)
			if not tile is Dictionary:
				return _fail("cell recipe %s has no atlas tile" % str(recipe))
			var o: Array = tile["pixel_origin"]
			var d: Array = tile["pixel_dimensions"]
			var lx := gx % CELLS
			var lz := gz % CELLS
			var tu := float(d[0]) / CELLS
			var tv := float(d[1]) / CELLS
			var corner_pos := []
			var corner_uv := []
			var corner_n := []
			for c in corner_offsets:
				var sx: int = gx + c.x
				var sz: int = gz + c.y
				corner_pos.append(authorized * Vector3(sx, global[sz * samples_x + sx], sz))
				corner_uv.append(Vector2((float(o[0]) + (lx + c.x) * tu) / aw, (float(o[1]) + (lz + c.y) * tv) / ah))
				corner_n.append((normal_basis * _local_normal(global, samples_x, samples_z, sx, sz)).normalized())
			for i in order:
				faces[w] = corner_pos[i]
				normals[w] = corner_n[i]
				uvs[w] = corner_uv[i]
				w += 1

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = faces
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := StandardMaterial3D.new()
	material.albedo_texture = ImageTexture.create_from_image(image)
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	material.roughness = 1.0
	mesh.surface_set_material(0, material)

	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	# The collider must be exactly the drawn triangles, vertex for vertex.
	if mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] != faces or shape.get_faces() != faces:
		return _fail("render and collision triangles differ")

	var root := Node3D.new()
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	ground.mesh = mesh
	root.add_child(ground)
	var body := StaticBody3D.new()
	body.name = "Collision"
	body.collision_layer = collision_layer
	body.collision_mask = collision_mask
	var collider := CollisionShape3D.new()
	collider.name = "Triangles"
	collider.shape = shape
	body.add_child(collider)
	root.add_child(body)
	return {
		"node": root,
		"faces": faces,
		"report": {
			"contract": REPORT_CONTRACT, "result": "ACCEPTED", "first_blocking_error": null,
			"request_id": doc.get("request_id"), "atlas_png_sha256": atlas_info.get("png_sha256"),
			"field_cell_dimensions": [cells_x, cells_z], "triangle_count": faces.size() / 3,
			"collision": "CONCAVE_EXACT_RENDER_TRIANGLES",
		},
	}


static func _local_normal(global: PackedFloat64Array, samples_x: int, samples_z: int, x: int, z: int) -> Vector3:
	# Shading only: central differences over shared global samples, so normals agree across patch seams.
	var xl := maxi(x - 1, 0)
	var xr := mini(x + 1, samples_x - 1)
	var zu := maxi(z - 1, 0)
	var zd := mini(z + 1, samples_z - 1)
	var dx := (global[z * samples_x + xr] - global[z * samples_x + xl]) / float(xr - xl)
	var dz := (global[zd * samples_x + x] - global[zu * samples_x + x]) / float(zd - zu)
	return Vector3(-dx, 1.0, -dz)


static func _sha256(data: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(data)
	return hashing.finish().hex_encode()


static func _fail(message: String) -> Dictionary:
	return {"node": null, "faces": PackedVector3Array(),
		"report": {"contract": REPORT_CONTRACT, "result": "REJECTED", "first_blocking_error": message}}

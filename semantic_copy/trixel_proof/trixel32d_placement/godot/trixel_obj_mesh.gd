extends RefCounted
## Reads a Trixel-exported OBJ at runtime into an ArrayMesh, exactly as the asset registry pinned it.
##
## `entry` is a registry entry's `mesh` block, written by the Codex (codex/obj_mesh.py describe()): the OBJ, MTL and
## texture paths with their SHA-256, the materials (Kd colour + texture) parsed from that MTL, and the limits. Every
## pinned file must still hash to its pinned value, or nothing is drawn (the caller draws the declared box and says
## why): a changed OBJ, MTL or texture never alters a pinned mesh silently. The MTL is not re-parsed here; its bytes
## are pinned, and its materials travel in the entry.
##
## Frame: Trixel's OBJ is metres, right-handed, +Y up. Its winding is not consistent across exports (pillar, ramps and
## walls are clockwise seen from outside; terraces and hub counter-clockwise; some meshes mix both), and some are open
## shells (the pillar has no caps), so every face is drawn on both sides (Godot flips the normal for a back face) and
## no winding is assumed. Texture v is flipped (OBJ v=0 is the bottom row). Faces are fan-triangulated; normals flat. Only v, vt, vn, f, o, g, s, usemtl, mtllib are accepted.
## A material without a texture is drawn in its Kd colour; one missing from the entry in the fallback colour.

const MAX_FACE_VERTICES := 64
const DIRECTIVES := ["v", "vt", "vn", "f", "o", "g", "s", "usemtl", "mtllib"]

static var _cache: Dictionary = {}
static var last_error := ""


static func _pinned(dep: Variant, limit: int) -> bool:
	if not dep is Dictionary:
		return false
	var path := String(dep.get("path", ""))
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() > limit:
		last_error = "%s: missing or larger than %d bytes" % [path, limit]
		return false
	f.close()
	if FileAccess.get_sha256(path) != String(dep.get("sha256", "")):
		last_error = "%s: content differs from its pinned sha256" % path
		return false
	return true


static func _material(entry: Dictionary, name: String) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED   # Trixel's exports do not share one winding (see above)
	var m: Variant = (entry.get("materials", {}) as Dictionary).get(name)
	if not m is Dictionary:
		m = entry.get("fallback_material", {"albedo": [0.62, 0.55, 0.45], "texture": null})
	var kd: Array = m.get("albedo", [1.0, 1.0, 1.0])
	mat.albedo_color = Color(float(kd[0]), float(kd[1]), float(kd[2]))
	var tex_path: Variant = m.get("texture")
	if tex_path is String and not String(tex_path).is_empty():
		var image := Image.load_from_file(String(tex_path))
		if image != null and not image.is_empty():
			mat.albedo_texture = ImageTexture.create_from_image(image)
	return mat


static func _index(token: String, count: int) -> int:
	if not token.is_valid_int():
		return -1
	var i := token.to_int()
	i = i - 1 if i > 0 else count + i
	return i if i >= 0 and i < count else -1


## The mesh, or null with last_error set. Cached per closure hash (the same pinned files give the same mesh).
static func build(entry: Dictionary) -> ArrayMesh:
	last_error = ""
	var key := String(entry.get("closure_sha256", ""))
	if not key.is_empty() and _cache.has(key):
		return _cache[key]
	var limits: Dictionary = entry.get("limits", {})
	var max_bytes := int(limits.get("max_file_bytes", 8388608))
	var max_vertices := int(limits.get("max_vertices", 200000))
	var max_faces := int(limits.get("max_faces", 200000))
	if not _pinned(entry.get("obj"), max_bytes):
		return null
	if entry.get("mtl") != null and not _pinned(entry.get("mtl"), max_bytes):
		return null
	for tex in entry.get("textures", []):
		if not _pinned(tex, max_bytes):
			return null
	var text := FileAccess.get_file_as_string(String(entry["obj"]["path"]))
	var v := PackedVector3Array()
	var vt := PackedVector2Array()
	var faces := 0
	var surfaces: Dictionary = {}   # material name -> SurfaceTool
	var current := ""
	var n := 0
	for raw in text.split("\n"):
		n += 1
		var line := raw.split("#", true, 1)[0].strip_edges()
		if line.is_empty():
			continue
		var parts := line.split(" ", false)
		var key_word := parts[0]
		if not key_word in DIRECTIVES:
			last_error = "line %d: unsupported OBJ directive %s" % [n, key_word]
			return null
		match key_word:
			"v":
				if parts.size() < 4 or v.size() >= max_vertices:
					last_error = "line %d: bad vertex, or more than %d" % [n, max_vertices]
					return null
				v.append(Vector3(parts[1].to_float(), parts[2].to_float(), parts[3].to_float()))
			"vt":
				if parts.size() < 3:
					last_error = "line %d: bad texture coordinate" % n
					return null
				vt.append(Vector2(parts[1].to_float(), 1.0 - parts[2].to_float()))
			"usemtl":
				current = parts[1] if parts.size() > 1 else ""
			"f":
				faces += 1
				if parts.size() < 4 or parts.size() - 1 > MAX_FACE_VERTICES or faces > max_faces:
					last_error = "line %d: a face needs 3-%d vertices (at most %d faces)" % [n, MAX_FACE_VERTICES, max_faces]
					return null
				var corners: Array = []
				for c in parts.slice(1):
					var refs := String(c).split("/")
					var vi := _index(refs[0], v.size())
					var ti := _index(refs[1], vt.size()) if refs.size() > 1 and not refs[1].is_empty() else -2
					if vi < 0 or ti == -1:
						last_error = "line %d: face index out of range" % n
						return null
					corners.append([vi, ti])
				if not surfaces.has(current):
					var st := SurfaceTool.new()
					st.begin(Mesh.PRIMITIVE_TRIANGLES)
					surfaces[current] = st
				var tool: SurfaceTool = surfaces[current]
				for k in range(1, corners.size() - 1):
					for corner in [corners[0], corners[k], corners[k + 1]]:
						if int(corner[1]) >= 0:
							tool.set_uv(vt[int(corner[1])])
						tool.add_vertex(v[int(corner[0])])
	if surfaces.is_empty():
		last_error = "no faces"
		return null
	var mesh := ArrayMesh.new()
	for name in surfaces:
		var st: SurfaceTool = surfaces[name]
		st.generate_normals()
		st.set_material(_material(entry, String(name)))
		st.commit(mesh)
	if not key.is_empty():
		_cache[key] = mesh
	return mesh

extends RefCounted
## Loads Codex-assigned images straight from their pack folder (no res:// import step), so a slot
## change in the Codex takes effect on the next emit without touching this project.

static var _cache: Dictionary = {}
## Environment record the player just left; the next scene's player stands at the exit leading back there.
static var arrive_from: String = ""


static func load_region(path: String, region: Variant) -> Texture2D:
	var key := "%s|%s" % [path, str(region)]
	if _cache.has(key):
		return _cache[key]
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		push_warning("[codex_texture] cannot load %s" % path)
		return null
	if typeof(region) == TYPE_ARRAY and (region as Array).size() == 4:
		var r: Array = region
		image = image.get_region(Rect2i(int(r[0]), int(r[1]), int(r[2]), int(r[3])))
	var tex := ImageTexture.create_from_image(image)
	_cache[key] = tex
	return tex

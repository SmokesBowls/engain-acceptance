extends CharacterBody3D
## The Codex character the player controls. Movement is local to this client (not an EngAIn
## command): a recorded limitation of this test, not an authority decision.

const CodexTexture := preload("res://acceptance_game/kit/codex_texture.gd")
const SPEED := 4.0
const GRAVITY := 18.0

var codex: Dictionary = {}
var _sprite: Sprite3D
var _camera: Camera3D
var _anim_time := 0.0


func is_codex_player() -> bool:
	return true


func apply_asset(entry: Dictionary, entity: Dictionary) -> void:
	codex = entry.get("codex", {})
	set_meta("entity_id", String(entity.get("entity_id", name)))
	set_meta("codex", codex)
	var tex := CodexTexture.load_region(String(codex.get("texture", "")), null)
	_sprite = $Sprite
	_camera = $Camera
	if tex != null:
		_sprite.texture = tex
		_sprite.hframes = max(1, int(codex.get("frames", 1)))
		_sprite.pixel_size = 1.8 / float(tex.get_height())
	call_deferred("_place_at_arrival")


func _place_at_arrival() -> void:
	# Coming through an exit: stand where the matching entrance of this scene says to arrive.
	if CodexTexture.arrive_from.is_empty():
		return
	for node in get_parent().get_children():
		var c: Dictionary = node.get_meta("codex", {})
		if String(c.get("kind", "")) == "exit" and String(c.get("to_env", "")) == CodexTexture.arrive_from:
			var arrive: Array = c.get("arrive", [0, 0])
			global_position = Vector3(float(arrive[0]), 0.1, float(arrive[1]))
			break
	CodexTexture.arrive_from = ""


func _physics_process(delta: float) -> void:
	if _camera != null and not _camera.current:
		_camera.make_current()
	var input := Vector2(
		float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
		float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if input.length() > 1.0:
		input = input.normalized()
	velocity.x = input.x * SPEED
	velocity.z = input.y * SPEED
	velocity.y = 0.0 if is_on_floor() else velocity.y - GRAVITY * delta
	move_and_slide()
	if _sprite != null and _sprite.hframes > 1:
		if input == Vector2.ZERO:
			_sprite.frame = 0
		else:
			_anim_time += delta
			_sprite.frame = int(_anim_time * 10.0) % _sprite.hframes
			if input.x != 0.0:
				_sprite.flip_h = input.x < 0.0

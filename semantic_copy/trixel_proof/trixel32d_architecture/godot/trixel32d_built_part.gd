extends Node3D
## Presents one built architecture part (Trixel builders, trixel.construction.v1) exactly as GodotSim holds it.
##
## `entity` is a runtime bridge entity whose `construction_solids` EngAInOS validated: oriented boxes in world space
## ({center, size_m, basis_rows, walkable, role}). Each becomes a box mesh, so what is drawn is what is solid.
## `collision` is what GodotSim collides with for the entity (snapshot.spatial.entities[id].collision,
## engain.collision_shapes.v1); it becomes the StaticBody3D unchanged. Godot derives no geometry of its own.
## The node sits at the world origin (parents are unrotated mounts), so solids and shapes stay in world space.

const CollisionShapes = preload("res://trixel_proof/collision/engain_collision_shapes.gd")

const WALKABLE_COLOR := Color(0.62, 0.58, 0.52)
const SOLID_COLOR := Color(0.45, 0.43, 0.40)


func present(entity: Dictionary, collision: Array) -> bool:
	name = String(entity["entity_id"]).validate_node_name()
	set_meta("entity_id", entity["entity_id"])
	set_meta("construction", entity.get("construction", {}))
	var walk := StandardMaterial3D.new()
	walk.albedo_color = WALKABLE_COLOR
	var wall := StandardMaterial3D.new()
	wall.albedo_color = SOLID_COLOR
	for s in entity.get("construction_solids", []):
		if not s is Dictionary or not s.get("size_m") is Array or not s.get("basis_rows") is Array:
			push_error("[trixel32d_built_part] %s: malformed solid %s" % [name, s])
			return false
		var mesh := BoxMesh.new()
		mesh.size = CollisionShapes.vec3(s["size_m"])
		var mi := MeshInstance3D.new()
		mi.name = String(s.get("id", "solid")).validate_node_name()
		mi.mesh = mesh
		mi.material_override = walk if s.get("walkable") == true else wall
		mi.transform = Transform3D(CollisionShapes.basis_from_rows(s["basis_rows"]), CollisionShapes.vec3(s["center"]))
		add_child(mi)
	if collision.is_empty():
		return true
	var body := CollisionShapes.build_body(collision, Transform3D.IDENTITY)
	if body == null:
		return false
	add_child(body)
	return true

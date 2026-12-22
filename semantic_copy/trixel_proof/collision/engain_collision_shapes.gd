extends RefCounted
## engain.collision_shapes.v1 in Godot: the exact solids GodotSim collides with, as one StaticBody3D.
##
## Godot derives no physical geometry of its own: every record GodotSim holds for an entity
## (snapshot.spatial.entities[id].collision) becomes one CollisionShape3D with the same centre, size and rotation.
##   {"shape": "box", "center": [x,y,z], "size_m": [w,h,d], "basis_rows": [[...],[...],[...]], "walkable": bool}
##   {"shape": "cylinder", ...}  axis = local y, height h, radius w / 2
## The body is placed at `world_to_local` so the caller can parent it under any node; shapes stay in world space.

const COLLISION_LAYER := 1


static func basis_from_rows(rows: Array) -> Basis:
	return Basis(Vector3(rows[0][0], rows[1][0], rows[2][0]), Vector3(rows[0][1], rows[1][1], rows[2][1]),
		Vector3(rows[0][2], rows[1][2], rows[2][2]))


static func vec3(v: Array) -> Vector3:
	return Vector3(float(v[0]), float(v[1]), float(v[2]))


## Returns the body, or null (with an error pushed) when a record is not a known shape; never a partial body.
static func build_body(shapes: Array, world_to_local: Transform3D) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = "Collision"
	body.collision_layer = COLLISION_LAYER
	body.collision_mask = 0
	body.transform = world_to_local
	for i in shapes.size():
		var record: Variant = shapes[i]
		if not record is Dictionary or not String(record.get("shape", "")) in ["box", "cylinder"]:
			push_error("[engain_collision_shapes] record %d is not a box or cylinder: %s" % [i, record])
			body.free()
			return null
		var size := vec3(record["size_m"])
		var cs := CollisionShape3D.new()
		cs.name = "Shape%03d" % i
		if record["shape"] == "box":
			var box := BoxShape3D.new()
			box.size = size
			cs.shape = box
		else:
			var cyl := CylinderShape3D.new()
			cyl.radius = size.x / 2.0
			cyl.height = size.y
			cs.shape = cyl
		cs.transform = Transform3D(basis_from_rows(record["basis_rows"]), vec3(record["center"]))
		cs.set_meta("record", record)
		body.add_child(cs)
	return body

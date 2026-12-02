class_name StoneSystem
extends Node3D

const MAX_STONES := 96
const STONE_STRIDE_FLOATS := 20

var _water_sim: WaterSimGPU
var _stone_mat: ShaderMaterial

var stones: Array[Dictionary] = []
var _static_obstacles: Array[Dictionary] = []
var _held_body: RigidBody3D = null
var _highlighted_body: RigidBody3D = null

var _pack_floats := PackedFloat32Array()


func setup(
	water_sim: WaterSimGPU,
	stone_mat: ShaderMaterial,
	stone_spots: Array[Dictionary],
	static_obstacles: Array[Dictionary]
) -> void:
	_water_sim = water_sim
	_stone_mat = stone_mat
	_static_obstacles = static_obstacles.duplicate()
	_pack_floats.resize(MAX_STONES * STONE_STRIDE_FLOATS)

	for child in get_children():
		child.queue_free()
	stones.clear()

	var rng := RandomNumberGenerator.new()
	rng.seed = 900177

	var stone_phys_mat := PhysicsMaterial.new()
	stone_phys_mat.friction = 0.88
	stone_phys_mat.bounce = 0.06

	# Warm Provençal limestone, honey ochre & cool Cévennes granite color palette
	var palette: Array[Color] = [
		Color(0.84, 0.79, 0.70, 1.0),
		Color(0.76, 0.71, 0.63, 1.0),
		Color(0.68, 0.66, 0.62, 1.0),
		Color(0.82, 0.73, 0.59, 1.0),
		Color(0.62, 0.64, 0.66, 1.0),
		Color(0.78, 0.67, 0.56, 1.0),
	]

	var max_dyn := mini(stone_spots.size(), MAX_STONES - _static_obstacles.size())
	for i in range(max_dyn):
		var spot := stone_spots[i]
		var is_slab := bool(spot["is_slab"])
		var spawn_pos: Vector3 = spot["pos"]

		var radii: Vector3
		var mass_kg: float
		if is_slab:
			# Flat Provençal limestone dam-building slab (8.5 - 16 kg)
			radii = Vector3(
				rng.randf_range(0.30, 0.48),
				rng.randf_range(0.09, 0.14),
				rng.randf_range(0.22, 0.36)
			)
			mass_kg = clampf(radii.x * radii.y * radii.z * 680.0, 8.5, 16.5)
		else:
			# Rounded water-worn river cobble (1.8 - 4.8 kg)
			var r := rng.randf_range(0.14, 0.25)
			radii = Vector3(
				r * rng.randf_range(0.9, 1.25),
				r * rng.randf_range(0.65, 0.92),
				r * rng.randf_range(0.85, 1.15)
			)
			mass_kg = clampf(radii.x * radii.y * radii.z * 540.0, 1.8, 5.2)

		var body := RigidBody3D.new()
		body.name = "RiverStone_%d" % i
		body.position = spawn_pos
		body.rotation = Vector3(rng.randf_range(-0.1, 0.1), rng.randf_range(0.0, TAU), rng.randf_range(-0.1, 0.1))
		body.mass = mass_kg
		body.physics_material_override = stone_phys_mat
		body.linear_damp = 0.35
		body.angular_damp = 0.65
		body.collision_layer = 2
		body.collision_mask = 1 | 2
		body.continuous_cd = true
		body.set_meta("is_river_stone", true)
		body.set_meta("stone_index", i)
		add_child(body)

		var mesh := CreekGenerator.create_faceted_rock_mesh(radii, 1200 + i * 53, is_slab)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = _stone_mat
		var tint := palette[i % palette.size()]
		tint = tint.lightened(rng.randf_range(-0.05, 0.05))
		mi.set_instance_shader_parameter("stone_tint", tint)
		mi.set_instance_shader_parameter("highlight", 0.0)
		body.add_child(mi)

		var col := CollisionShape3D.new()
		col.shape = mesh.create_convex_shape(true, false)
		body.add_child(col)

		stones.append({
			"body": body,
			"mesh": mi,
			"radii": radii,
			"is_slab": is_slab,
			"spawn_pos": spawn_pos,
			"spawn_rot": body.rotation,
		})

	_pack_and_upload_stones()


func set_held_stone(body: RigidBody3D) -> void:
	_held_body = body
	if body != null:
		set_highlighted_stone(null)


func set_highlighted_stone(body: RigidBody3D) -> void:
	if _highlighted_body == body:
		return
	if _highlighted_body != null and is_instance_valid(_highlighted_body):
		var old_idx := int(_highlighted_body.get_meta("stone_index", -1))
		if old_idx >= 0 and old_idx < stones.size():
			var old_mi: MeshInstance3D = stones[old_idx]["mesh"]
			old_mi.set_instance_shader_parameter("highlight", 0.0)
	_highlighted_body = body
	if _highlighted_body != null and is_instance_valid(_highlighted_body):
		var new_idx := int(_highlighted_body.get_meta("stone_index", -1))
		if new_idx >= 0 and new_idx < stones.size():
			var new_mi: MeshInstance3D = stones[new_idx]["mesh"]
			new_mi.set_instance_shader_parameter("highlight", 1.0)


func reset_stones() -> void:
	_held_body = null
	set_highlighted_stone(null)
	for s in stones:
		var body: RigidBody3D = s["body"]
		body.linear_velocity = Vector3.ZERO
		body.angular_velocity = Vector3.ZERO
		body.position = s["spawn_pos"]
		body.rotation = s["spawn_rot"]
		body.sleeping = false
	_pack_and_upload_stones()


func _physics_process(_delta: float) -> void:
	if _water_sim == null or not _water_sim.is_initialized:
		return

	# Two-way Water -> Stone hydrodynamic forces (buoyancy + drag + tumbling torque!)
	for s in stones:
		var body: RigidBody3D = s["body"]
		if body == _held_body:
			continue

		var pos := body.global_position
		# Respawn gently upstream on pebble bar if a stone washes completely past the bridge!
		if pos.z > 50.4 or pos.y < -4.0 or pos.x < 0.5 or pos.x > 50.7:
			body.position = s["spawn_pos"]
			body.linear_velocity = Vector3.ZERO
			body.angular_velocity = Vector3.ZERO
			continue

		var phys := _water_sim.sample_phys_at(pos.x, pos.z) # ground_h, depth, vx, vz
		var depth := phys.y
		if depth > 0.015:
			var water_y := phys.x + depth
			var radii: Vector3 = s["radii"]
			var bot_y := pos.y - radii.y
			var sub := clampf((water_y - bot_y) / maxf(radii.y * 2.0, 0.08), 0.0, 1.0)

			if sub > 0.02:
				# 1) Buoyancy (limestone ~2.55x water density -> supports ~39% weight underwater)
				var buoy_f := body.mass * 9.81 * 0.39 * sub
				body.apply_central_force(Vector3(0.0, buoy_f, 0.0))

				# 2) Hydrodynamic drag force & gentle rolling torque
				var water_vel := Vector3(phys.z, 0.0, phys.w)
				var rel_vel := water_vel - body.linear_velocity
				var rel_spd := rel_vel.length()

				# Cross-sectional area exposed to flow
				var is_slab := bool(s["is_slab"])
				var area := (radii.x + radii.z) * radii.y * (1.75 if is_slab else 2.2) * sub
				var cd := 0.85 if is_slab else 1.15
				var drag_force := 0.5 * 1000.0 * cd * area * rel_vel * minf(rel_spd, 3.8)
				# Cap peak impulse so physics remains calm and authentic
				var max_force := body.mass * 24.0
				if drag_force.length() > max_force:
					drag_force = drag_force.normalized() * max_force

				# Apply slightly above center of mass so fast rapids naturally tip/roll loose cobbles!
				var offset := Vector3(0.0, radii.y * (0.20 if is_slab else 0.45), 0.0)
				body.apply_force(drag_force, offset)

				# Subtle viscous water damping prevents jitter
				body.apply_central_force(-body.linear_velocity * body.mass * 1.15 * sub)
				body.apply_torque(-body.angular_velocity * body.mass * 0.16 * sub)

	_pack_and_upload_stones()


func _pack_and_upload_stones() -> void:
	var count := 0

	# Pack static anchor & headwater boulders first so GPU water flows naturally around them
	for ob in _static_obstacles:
		if count >= MAX_STONES:
			break
		_write_stone_slot(count, ob["pos"], ob["basis"], ob["radii"], bool(ob["is_slab"]))
		count += 1

	# Pack all non-held dynamic stones
	for s in stones:
		if count >= MAX_STONES:
			break
		var body: RigidBody3D = s["body"]
		if body == _held_body:
			continue
		var xf := body.global_transform
		_write_stone_slot(count, xf.origin, xf.basis, s["radii"], bool(s["is_slab"]))
		count += 1

	# Clear remaining slots
	for i in range(count, MAX_STONES):
		_pack_floats[i * STONE_STRIDE_FLOATS + 7] = 0.0

	_water_sim.upload_stones(_pack_floats, count)


func _write_stone_slot(idx: int, pos: Vector3, basis: Basis, radii: Vector3, is_slab: bool) -> void:
	var o := idx * STONE_STRIDE_FLOATS
	# vec4 pos_shape
	_pack_floats[o + 0] = pos.x
	_pack_floats[o + 1] = pos.y
	_pack_floats[o + 2] = pos.z
	_pack_floats[o + 3] = 1.0 if is_slab else 2.0
	# vec4 radii + active
	_pack_floats[o + 4] = radii.x
	_pack_floats[o + 5] = radii.y
	_pack_floats[o + 6] = radii.z
	_pack_floats[o + 7] = 1.0
	# vec4 bx, by, bz (orthonormal local axes in world space)
	var bx := basis.x.normalized()
	var by := basis.y.normalized()
	var bz := basis.z.normalized()
	_pack_floats[o + 8] = bx.x;  _pack_floats[o + 9] = bx.y;  _pack_floats[o + 10] = bx.z; _pack_floats[o + 11] = 0.0
	_pack_floats[o + 12] = by.x; _pack_floats[o + 13] = by.y; _pack_floats[o + 14] = by.z; _pack_floats[o + 15] = 0.0
	_pack_floats[o + 16] = bz.x; _pack_floats[o + 17] = bz.y; _pack_floats[o + 18] = bz.z; _pack_floats[o + 19] = 0.0

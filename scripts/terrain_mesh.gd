class_name TerrainMesh
extends Node3D

const WORLD_SIZE := 51.2
const MESH_RES := 256 # 256x256 quads (0.20 m vertex spacing)
const PHYS_RES := 128

var mesh_instance: MeshInstance3D
var static_body: StaticBody3D
var collision_shape: CollisionShape3D
var height_shape: HeightMapShape3D
var terrain_mat: ShaderMaterial

var _water_sim: WaterSimGPU
var _last_phys_rev := -1
var _sync_timer := 0.0


func setup(water_sim: WaterSimGPU, mat: ShaderMaterial, initial_ground_128: PackedFloat32Array) -> void:
	_water_sim = water_sim
	terrain_mat = mat

	mesh_instance = MeshInstance3D.new()
	mesh_instance.name = "PlayableTerrainMesh"
	mesh_instance.mesh = _build_grid_mesh(MESH_RES, WORLD_SIZE)
	mesh_instance.material_override = terrain_mat
	mesh_instance.custom_aabb = AABB(Vector3(-2.0, -6.0, -2.0), Vector3(WORLD_SIZE + 4.0, 32.0, WORLD_SIZE + 4.0))
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mesh_instance)

	# Dynamic Jolt HeightMapShape3D synced asynchronously from GPU readback
	static_body = StaticBody3D.new()
	static_body.name = "TerrainCollider"
	static_body.collision_layer = 1
	static_body.collision_mask = 0
	var phys_mat := PhysicsMaterial.new()
	phys_mat.friction = 0.88
	phys_mat.bounce = 0.04
	static_body.physics_material_override = phys_mat
	add_child(static_body)

	height_shape = HeightMapShape3D.new()
	height_shape.map_width = PHYS_RES
	height_shape.map_depth = PHYS_RES
	height_shape.map_data = initial_ground_128

	collision_shape = CollisionShape3D.new()
	collision_shape.shape = height_shape
	var step_scale := WORLD_SIZE / float(PHYS_RES - 1)
	collision_shape.scale = Vector3(step_scale, 1.0, step_scale)
	collision_shape.position = Vector3(WORLD_SIZE * 0.5, 0.0, WORLD_SIZE * 0.5)
	static_body.add_child(collision_shape)

	_last_phys_rev = water_sim.phys_revision


func _physics_process(delta: float) -> void:
	if _water_sim == null or height_shape == null:
		return
	_sync_timer += delta
	# Update terrain Jolt collision at ~4 Hz whenever new GPU heightmap data arrives
	if _sync_timer >= 0.25 and _water_sim.phys_revision != _last_phys_rev:
		_sync_timer = 0.0
		_last_phys_rev = _water_sim.phys_revision
		var h128 := _water_sim.get_ground_heightmap_128()
		if h128.size() == PHYS_RES * PHYS_RES:
			height_shape.map_data = h128


func set_brush_preview(world_pos: Vector3, radius: float, mode: int) -> void:
	if terrain_mat == null:
		return
	terrain_mat.set_shader_parameter("brush_pos", world_pos)
	terrain_mat.set_shader_parameter("brush_radius", radius)
	terrain_mat.set_shader_parameter("brush_mode", mode)


static func _build_grid_mesh(res: int, size: float) -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()

	var stride := res + 1
	var vcount := stride * stride
	verts.resize(vcount)
	uvs.resize(vcount)
	normals.resize(vcount)

	var inv_res := 1.0 / float(res)
	var vi := 0
	for iz in range(stride):
		var v := float(iz) * inv_res
		var wz := v * size
		for ix in range(stride):
			var u := float(ix) * inv_res
			var wx := u * size
			verts[vi] = Vector3(wx, 0.0, wz)
			uvs[vi] = Vector2(u, v)
			normals[vi] = Vector3.UP
			vi += 1

	indices.resize(res * res * 6)
	var ii := 0
	for iz in range(res):
		for ix in range(res):
			var a := iz * stride + ix
			var b := a + 1
			var c := a + stride
			var d := c + 1
			indices[ii] = a
			indices[ii + 1] = b
			indices[ii + 2] = d
			indices[ii + 3] = a
			indices[ii + 4] = d
			indices[ii + 5] = c
			ii += 6

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

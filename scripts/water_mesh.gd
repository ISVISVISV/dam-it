class_name WaterMesh
extends MeshInstance3D

const WORLD_SIZE := 51.2
const MESH_RES := 256


func setup(water_mat: ShaderMaterial) -> void:
	mesh = TerrainMesh._build_grid_mesh(MESH_RES, WORLD_SIZE)
	material_override = water_mat
	custom_aabb = AABB(Vector3(-2.0, -6.0, -2.0), Vector3(WORLD_SIZE + 4.0, 32.0, WORLD_SIZE + 4.0))
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

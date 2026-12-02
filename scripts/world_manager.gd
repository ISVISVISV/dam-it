class_name WorldManager
extends Node3D

@onready var world_env: WorldEnvironment = $WorldEnvironment
@onready var sun_light: DirectionalLight3D = $SunLight
@onready var water_sim: WaterSimGPU = $WaterSimGPU
@onready var terrain_mesh: TerrainMesh = $TerrainMesh
@onready var water_mesh: WaterMesh = $WaterMesh
@onready var stone_system: StoneSystem = $StoneSystem
@onready var backdrop_root: Node3D = $BackdropRoot
@onready var player: PlayerController = $Player
@onready var hud: GameHUD = $HUD

var _sky_mat: ShaderMaterial
var _terrain_mat: ShaderMaterial
var _water_mat: ShaderMaterial
var _stone_mat: ShaderMaterial
var _backdrop_mat: ShaderMaterial

var _init_data: Dictionary = {}
var _storm_enabled := false
var _storm_blend := 0.0


func _ready() -> void:
	_init_data = CreekGenerator.generate_initial_state()

	# 1) Initialize GPU shallow-water + erosion compute simulation
	if not water_sim.initialize(_init_data):
		push_error("WorldManager: Failed to initialize WaterSimGPU!")
		return

	# 2) Build shared stylized Provençal shaders & bind live Texture2DRD maps
	_setup_materials()

	# 3) Build playable GPU-displaced terrain & water meshes
	terrain_mesh.setup(water_sim, _terrain_mat, _init_data["ground_128"])
	water_mesh.setup(_water_mat)

	# 4) Build Cévennes gorge backdrop, arched Provençal stone bridge, anchor boulders & trees
	var anchor_obstacles := CreekGenerator.build_scenic_environment(backdrop_root, _backdrop_mat, _stone_mat)

	# 5) Spawn 62 interactive limestone slabs & river cobbles (plus static anchor obstacles)
	stone_system.setup(water_sim, _stone_mat, _init_data["stone_spots"], anchor_obstacles)

	# 6) Wire Player & HUD
	player.water_sim = water_sim
	player.terrain_mesh = terrain_mesh
	player.stone_system = stone_system
	player.tool_changed.connect(hud.set_active_tool)
	player.mouse_capture_changed.connect(hud.set_mouse_captured)

	# Spawn player on sunny pebble bar looking upstream toward Chokepoint 1 riffles!
	var look_z := 16.5
	var look_x := CreekGenerator.creek_center_x(look_z)
	var look_y := CreekGenerator.creek_bed_y(look_z) + 0.5
	player.place_at_spawn(_init_data["spawn_pos"], Vector3(look_x, look_y, look_z))


func _setup_materials() -> void:
	if world_env != null and world_env.environment != null and world_env.environment.sky != null:
		_sky_mat = world_env.environment.sky.sky_material as ShaderMaterial

	_terrain_mat = ShaderMaterial.new()
	_terrain_mat.shader = load("res://shaders/terrain.gdshader") as Shader
	_terrain_mat.set_shader_parameter("disp_height", water_sim.disp_height_tex)
	_terrain_mat.set_shader_parameter("disp_flow", water_sim.disp_flow_tex)
	_terrain_mat.set_shader_parameter("world_size", WaterSimGPU.WORLD_SIZE)
	_terrain_mat.set_shader_parameter("grid_size", float(WaterSimGPU.GRID_W))

	_water_mat = ShaderMaterial.new()
	_water_mat.shader = load("res://shaders/water.gdshader") as Shader
	_water_mat.set_shader_parameter("disp_height", water_sim.disp_height_tex)
	_water_mat.set_shader_parameter("disp_flow", water_sim.disp_flow_tex)
	_water_mat.set_shader_parameter("world_size", WaterSimGPU.WORLD_SIZE)
	_water_mat.set_shader_parameter("grid_size", float(WaterSimGPU.GRID_W))

	_stone_mat = ShaderMaterial.new()
	_stone_mat.shader = load("res://shaders/stone.gdshader") as Shader
	_stone_mat.set_shader_parameter("disp_height", water_sim.disp_height_tex)
	_stone_mat.set_shader_parameter("world_size", WaterSimGPU.WORLD_SIZE)

	_backdrop_mat = ShaderMaterial.new()
	_backdrop_mat.shader = load("res://shaders/backdrop.gdshader") as Shader


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var k := event as InputEventKey
		if k.keycode == KEY_R:
			_storm_enabled = not _storm_enabled
			hud.set_storm_active(_storm_enabled)
		elif k.keycode == KEY_U:
			hud.toggle_ui()
		elif k.keycode == KEY_F9:
			_reset_creek()


func _process(delta: float) -> void:
	var target := 1.0 if _storm_enabled else 0.0
	if absf(_storm_blend - target) > 0.001:
		_storm_blend = move_toward(_storm_blend, target, delta * 0.65)
		_apply_weather(_storm_blend)


func _apply_weather(storm: float) -> void:
	water_sim.storm_factor = storm
	if _sky_mat != null:
		_sky_mat.set_shader_parameter("storm_amount", storm)
	if _water_mat != null:
		_water_mat.set_shader_parameter("storm_amount", storm)
	if _backdrop_mat != null:
		_backdrop_mat.set_shader_parameter("storm_amount", storm)

	if sun_light != null:
		# Warm golden Provençal afternoon -> dramatic silver-indigo summer cloudburst
		sun_light.light_energy = lerpf(2.15, 0.58, storm)
		sun_light.light_color = Color(1.0, 0.90, 0.72).lerp(Color(0.66, 0.76, 0.88), storm)

	if world_env != null and world_env.environment != null:
		world_env.environment.ambient_light_energy = lerpf(0.34, 0.28, storm)
		world_env.environment.fog_light_color = Color(0.78, 0.83, 0.84).lerp(Color(0.40, 0.46, 0.52), storm)
		world_env.environment.fog_density = lerpf(0.0012, 0.0040, storm)


func _reset_creek() -> void:
	_storm_enabled = false
	_storm_blend = 0.0
	_apply_weather(0.0)
	hud.set_storm_active(false)
	water_sim.request_reset(_init_data["state_bytes"], _init_data["ground_128"])
	stone_system.reset_stones()
	var look_z := 16.5
	var look_x := CreekGenerator.creek_center_x(look_z)
	var look_y := CreekGenerator.creek_bed_y(look_z) + 0.5
	player.place_at_spawn(_init_data["spawn_pos"], Vector3(look_x, look_y, look_z))

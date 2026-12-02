class_name WaterSimGPU
extends Node

const GRID_W := 512
const GRID_H := 512
const CELL_SIZE := 0.10
const WORLD_SIZE := 51.2
const PHYS_W := 128
const PHYS_H := 128
const MAX_STONES := 192
const STONE_STRIDE_FLOATS := 20 # 5 * vec4 = 80 bytes

var rd: RenderingDevice
var is_initialized := false
var _shutting_down := false

# Display Texture2DRD wrappers bound directly to terrain / water / stone shaders (zero copy!)
var disp_height_tex: Texture2DRD
var disp_flow_tex: Texture2DRD

# Simulation parameters
var source_cx := 25.6
var source_rad := 2.0
var inflow_rate := 1.15
var storm_factor := 0.0
var substeps_per_frame := 10

# Compute shader & pipeline RIDs
var _sh_obstacle := RID()
var _pl_obstacle := RID()
var _sh_flux := RID()
var _pl_flux := RID()
var _sh_water := RID()
var _pl_water := RID()
var _sh_erosion := RID()
var _pl_erosion := RID()
var _sh_brush := RID()
var _pl_brush := RID()
var _sh_pack := RID()
var _pl_pack := RID()

# GPU Textures & Buffers
var _state_tex: Array[RID] = [RID(), RID()]
var _flux1_tex: Array[RID] = [RID(), RID()]
var _flux2_tex: Array[RID] = [RID(), RID()]
var _flow_tex: Array[RID] = [RID(), RID()]
var _obstacle_tex := RID()
var _disp_height_rid := RID()
var _disp_flow_rid := RID()
var _phys_small_rid := RID()
var _stone_buf_rid := RID()

# Pre-created uniform sets for zero-allocation per-frame dispatch
var _us_obstacle: Array[RID] = [RID(), RID()]
var _us_flux: Array[RID] = [RID(), RID()]       # indexed by state_idx*2 + flux_idx -> size 4
var _us_water: Array[RID] = [RID(), RID()]      # indexed by state_idx*4 + flux_idx*2 + flow_idx -> size 8
var _us_erosion: Array[RID] = [RID(), RID()]    # indexed by state_idx*2 + flow_idx -> size 4
var _us_brush: Array[RID] = [RID(), RID()]
var _us_pack: Array[RID] = [RID(), RID()]       # indexed by state_idx*2 + flow_idx -> size 4

# Ping-pong active indices (touched on render thread only!)
var _s_idx := 0
var _f_idx := 0
var _fl_idx := 0

# Thread-safe staging for stone buffer, brush commands, and reset requests
var _cmd_mutex := Mutex.new()
var _pending_stone_bytes := PackedByteArray()
var _pending_stone_count := 0
var _stone_dirty := false

var _brush_active := false
var _brush_pos := Vector2.ZERO
var _brush_radius := 0.8
var _brush_strength := 0.0
var _brush_mat := 0

var _pending_reset_bytes := PackedByteArray()
var _reset_dirty := false

# Thread-safe async 128x128 CPU readback snapshot (ground_h, water_depth, vx, vz)
var _phys_mutex := Mutex.new()
var _phys_data := PackedFloat32Array()
var _ground_128 := PackedFloat32Array()
var phys_revision := 0
var _readback_in_flight := false
var _frame_counter := 0


func initialize(init_data: Dictionary) -> bool:
	rd = RenderingServer.get_rendering_device()
	if rd == null:
		push_error("WaterSimGPU: RenderingDevice unavailable (requires Forward+ Vulkan renderer).")
		return false

	source_cx = float(init_data["source_cx"])
	source_rad = float(init_data["source_rad"])

	# Seed CPU physics arrays immediately so frame 0 collisions & queries work before first GPU readback
	_ground_128 = init_data["ground_128"].duplicate()
	_phys_data.resize(PHYS_W * PHYS_H * 4)
	for i in range(PHYS_W * PHYS_H):
		_phys_data[i * 4] = _ground_128[i]
		_phys_data[i * 4 + 1] = 0.0
		_phys_data[i * 4 + 2] = 0.0
		_phys_data[i * 4 + 3] = 0.0
	phys_revision = 1

	disp_height_tex = Texture2DRD.new()
	disp_flow_tex = Texture2DRD.new()

	var state_bytes: PackedByteArray = init_data["state_bytes"]
	RenderingServer.call_on_render_thread(_init_gpu_resources.bind(state_bytes))
	is_initialized = true
	return true


func _compile_compute(path: String) -> Array:
	var sf := load(path) as RDShaderFile
	if sf == null:
		push_error("WaterSimGPU: Failed to load shader file: %s" % path)
		return [RID(), RID()]
	var spirv := sf.get_spirv()
	if spirv.compile_error_compute != "":
		push_error("WaterSimGPU: Compute compile error in %s:\n%s" % [path, spirv.compile_error_compute])
		return [RID(), RID()]
	var sh := rd.shader_create_from_spirv(spirv)
	var pl := rd.compute_pipeline_create(sh)
	return [sh, pl]


func _make_tex(w: int, h: int, fmt: RenderingDevice.DataFormat, usage: int, init_bytes: PackedByteArray = PackedByteArray()) -> RID:
	var tf := RDTextureFormat.new()
	tf.format = fmt
	tf.width = w
	tf.height = h
	tf.texture_type = RenderingDevice.TEXTURE_TYPE_2D
	tf.usage_bits = usage
	var data: Array[PackedByteArray] = []
	if not init_bytes.is_empty():
		data.append(init_bytes)
	return rd.texture_create(tf, RDTextureView.new(), data)


func _make_img_uniform(binding: int, tex_rid: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u.binding = binding
	u.add_id(tex_rid)
	return u


func _make_buf_uniform(binding: int, buf_rid: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u.binding = binding
	u.add_id(buf_rid)
	return u


func _init_gpu_resources(state_bytes: PackedByteArray) -> void:
	if _shutting_down:
		return

	var res := _compile_compute("res://shaders/sim/obstacle_raster.glsl")
	_sh_obstacle = res[0]; _pl_obstacle = res[1]
	res = _compile_compute("res://shaders/sim/flux.glsl")
	_sh_flux = res[0]; _pl_flux = res[1]
	res = _compile_compute("res://shaders/sim/water_step.glsl")
	_sh_water = res[0]; _pl_water = res[1]
	res = _compile_compute("res://shaders/sim/erosion.glsl")
	_sh_erosion = res[0]; _pl_erosion = res[1]
	res = _compile_compute("res://shaders/sim/brush.glsl")
	_sh_brush = res[0]; _pl_brush = res[1]
	res = _compile_compute("res://shaders/sim/visual_pack.glsl")
	_sh_pack = res[0]; _pl_pack = res[1]

	var zero_512 := PackedByteArray()
	zero_512.resize(GRID_W * GRID_H * 16) # RGBA32F
	var zero_512_half := PackedByteArray()
	zero_512_half.resize(GRID_W * GRID_H * 8) # RGBA16F
	var zero_128 := PackedByteArray()
	zero_128.resize(PHYS_W * PHYS_H * 16) # RGBA32F

	var sim_usage := (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	)
	var disp_usage := (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	)
	var phys_usage := (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)

	_state_tex[0] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, state_bytes)
	_state_tex[1] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, state_bytes)
	_flux1_tex[0] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_flux1_tex[1] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_flux2_tex[0] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_flux2_tex[1] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_flow_tex[0] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_flow_tex[1] = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)
	_obstacle_tex = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, sim_usage, zero_512)

	_disp_height_rid = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, disp_usage, zero_512_half)
	_disp_flow_rid = _make_tex(GRID_W, GRID_H, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, disp_usage, zero_512_half)
	_phys_small_rid = _make_tex(PHYS_W, PHYS_H, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, phys_usage, zero_128)

	var zero_stones := PackedByteArray()
	zero_stones.resize(MAX_STONES * STONE_STRIDE_FLOATS * 4)
	_stone_buf_rid = rd.storage_buffer_create(zero_stones.size(), zero_stones)

	# Bind Texture2DRD wrappers to display textures
	disp_height_tex.texture_rd_rid = _disp_height_rid
	disp_flow_tex.texture_rd_rid = _disp_flow_rid

	# Pre-create all ping-pong uniform sets
	_us_obstacle.resize(2)
	_us_brush.resize(2)
	for s in range(2):
		var s_out := 1 - s
		var u_obs: Array[RDUniform] = [
			_make_img_uniform(0, _state_tex[s]),
			_make_img_uniform(1, _obstacle_tex),
			_make_buf_uniform(2, _stone_buf_rid),
		]
		_us_obstacle[s] = rd.uniform_set_create(u_obs, _sh_obstacle, 0)

		var u_br: Array[RDUniform] = [
			_make_img_uniform(0, _state_tex[s]),
			_make_img_uniform(1, _obstacle_tex),
			_make_img_uniform(2, _state_tex[s_out]),
		]
		_us_brush[s] = rd.uniform_set_create(u_br, _sh_brush, 0)

	_us_flux.resize(4)
	for s in range(2):
		for f in range(2):
			var f_out := 1 - f
			var u_flx: Array[RDUniform] = [
				_make_img_uniform(0, _state_tex[s]),
				_make_img_uniform(1, _obstacle_tex),
				_make_img_uniform(2, _flux1_tex[f]),
				_make_img_uniform(3, _flux2_tex[f]),
				_make_img_uniform(4, _flux1_tex[f_out]),
				_make_img_uniform(5, _flux2_tex[f_out]),
			]
			_us_flux[s * 2 + f] = rd.uniform_set_create(u_flx, _sh_flux, 0)

	_us_water.resize(8)
	for s in range(2):
		var s_out := 1 - s
		for f in range(2):
			for fl in range(2):
				var fl_out := 1 - fl
				var u_wat: Array[RDUniform] = [
					_make_img_uniform(0, _state_tex[s]),
					_make_img_uniform(1, _flux1_tex[f]),
					_make_img_uniform(2, _flux2_tex[f]),
					_make_img_uniform(3, _flow_tex[fl]),
					_make_img_uniform(4, _obstacle_tex),
					_make_img_uniform(5, _state_tex[s_out]),
					_make_img_uniform(6, _flow_tex[fl_out]),
				]
				_us_water[s * 4 + f * 2 + fl] = rd.uniform_set_create(u_wat, _sh_water, 0)

	_us_erosion.resize(4)
	_us_pack.resize(4)
	for s in range(2):
		var s_out := 1 - s
		for fl in range(2):
			var fl_out := 1 - fl
			var u_ero: Array[RDUniform] = [
				_make_img_uniform(0, _state_tex[s]),
				_make_img_uniform(1, _flow_tex[fl]),
				_make_img_uniform(2, _obstacle_tex),
				_make_img_uniform(3, _state_tex[s_out]),
				_make_img_uniform(4, _flow_tex[fl_out]),
			]
			_us_erosion[s * 2 + fl] = rd.uniform_set_create(u_ero, _sh_erosion, 0)

			var u_pck: Array[RDUniform] = [
				_make_img_uniform(0, _state_tex[s]),
				_make_img_uniform(1, _flow_tex[fl]),
				_make_img_uniform(2, _obstacle_tex),
				_make_img_uniform(3, _disp_height_rid),
				_make_img_uniform(4, _disp_flow_rid),
				_make_img_uniform(5, _phys_small_rid),
			]
			_us_pack[s * 2 + fl] = rd.uniform_set_create(u_pck, _sh_pack, 0)

	# Initial visual pack so frame 0 renders exact terrain & creek immediately!
	var cl := rd.compute_list_begin()
	_dispatch_pack(cl)
	rd.compute_list_end()


func upload_stones(stone_floats: PackedFloat32Array, active_count: int) -> void:
	var bytes := stone_floats.to_byte_array()
	_cmd_mutex.lock()
	_pending_stone_bytes = bytes
	_pending_stone_count = mini(active_count, MAX_STONES)
	_stone_dirty = true
	_cmd_mutex.unlock()


func set_brush_action(active: bool, pos_xz: Vector2, radius: float, strength: float, mat_type: int) -> void:
	_cmd_mutex.lock()
	_brush_active = active
	_brush_pos = pos_xz
	_brush_radius = radius
	_brush_strength = strength
	_brush_mat = mat_type
	_cmd_mutex.unlock()


func request_reset(state_bytes: PackedByteArray, ground_128: PackedFloat32Array) -> void:
	_cmd_mutex.lock()
	_pending_reset_bytes = state_bytes.duplicate()
	_reset_dirty = true
	_cmd_mutex.unlock()

	_phys_mutex.lock()
	_ground_128 = ground_128.duplicate()
	for i in range(PHYS_W * PHYS_H):
		_phys_data[i * 4] = _ground_128[i]
		_phys_data[i * 4 + 1] = 0.0
		_phys_data[i * 4 + 2] = 0.0
		_phys_data[i * 4 + 3] = 0.0
	phys_revision += 1
	_phys_mutex.unlock()


func _process(delta: float) -> void:
	if not is_initialized or _shutting_down:
		return
	var clamped_dt := clampf(delta, 0.004, 0.033)
	RenderingServer.call_on_render_thread(_step_render_thread.bind(clamped_dt, storm_factor))


func _step_render_thread(dt: float, storm: float) -> void:
	if _shutting_down or not _pl_flux.is_valid():
		return

	# Grab staged commands safely
	_cmd_mutex.lock()
	var do_reset := _reset_dirty
	var reset_bytes := _pending_reset_bytes if do_reset else PackedByteArray()
	_reset_dirty = false

	var do_stones := _stone_dirty
	var stone_bytes := _pending_stone_bytes if do_stones else PackedByteArray()
	var stone_count := _pending_stone_count
	_stone_dirty = false

	var b_act := _brush_active
	var b_pos := _brush_pos
	var b_rad := _brush_radius
	var b_str := _brush_strength
	var b_mat := _brush_mat
	_cmd_mutex.unlock()

	if do_reset and not reset_bytes.is_empty():
		var zero_512 := PackedByteArray()
		zero_512.resize(GRID_W * GRID_H * 16)
		rd.texture_update(_state_tex[0], 0, reset_bytes)
		rd.texture_update(_state_tex[1], 0, reset_bytes)
		rd.texture_update(_flux1_tex[0], 0, zero_512)
		rd.texture_update(_flux1_tex[1], 0, zero_512)
		rd.texture_update(_flux2_tex[0], 0, zero_512)
		rd.texture_update(_flux2_tex[1], 0, zero_512)
		rd.texture_update(_flow_tex[0], 0, zero_512)
		rd.texture_update(_flow_tex[1], 0, zero_512)
		_s_idx = 0
		_f_idx = 0
		_fl_idx = 0

	if do_stones and not stone_bytes.is_empty():
		rd.buffer_update(_stone_buf_rid, 0, stone_bytes.size(), stone_bytes)

	var gx: int = GRID_W >> 3
	var gy: int = GRID_H >> 3

	var cl := rd.compute_list_begin()

	# 1) Rasterize rotated 3D stones into obstacle heightmap
	var pc_obs := PackedFloat32Array([float(GRID_W), float(GRID_H), CELL_SIZE, float(stone_count)]).to_byte_array()
	rd.compute_list_bind_compute_pipeline(cl, _pl_obstacle)
	rd.compute_list_bind_uniform_set(cl, _us_obstacle[_s_idx], 0)
	rd.compute_list_set_push_constant(cl, pc_obs, pc_obs.size())
	rd.compute_list_dispatch(cl, gx, gy, 1)
	rd.compute_list_add_barrier(cl)

	# 2) Optional gravel/clay pour-and-bury brush pass
	if b_act and absf(b_str) > 1e-4:
		var pc_brush := PackedFloat32Array([
			float(GRID_W), float(GRID_H), CELL_SIZE, dt,
			b_pos.x, b_pos.y, b_rad, b_str,
			float(b_mat), 0.0, 0.0, 0.0
		]).to_byte_array()
		rd.compute_list_bind_compute_pipeline(cl, _pl_brush)
		rd.compute_list_bind_uniform_set(cl, _us_brush[_s_idx], 0)
		rd.compute_list_set_push_constant(cl, pc_brush, pc_brush.size())
		rd.compute_list_dispatch(cl, gx, gy, 1)
		rd.compute_list_add_barrier(cl)
		_s_idx = 1 - _s_idx

	# 3) Shallow-water substeps (virtual pipe flux + water height/velocity/foam)
	var sub_dt := clampf(dt / float(substeps_per_frame), 0.0012, 0.0048)
	var pc_flux := PackedFloat32Array([
		float(GRID_W), float(GRID_H), CELL_SIZE, sub_dt,
		9.81, 1.35, 0.0, 0.0
	]).to_byte_array()
	var pc_water := PackedFloat32Array([
		float(GRID_W), float(GRID_H), CELL_SIZE, sub_dt,
		inflow_rate, storm, source_cx, source_rad
	]).to_byte_array()

	for _step in range(substeps_per_frame):
		rd.compute_list_bind_compute_pipeline(cl, _pl_flux)
		rd.compute_list_bind_uniform_set(cl, _us_flux[_s_idx * 2 + _f_idx], 0)
		rd.compute_list_set_push_constant(cl, pc_flux, pc_flux.size())
		rd.compute_list_dispatch(cl, gx, gy, 1)
		rd.compute_list_add_barrier(cl)
		_f_idx = 1 - _f_idx

		rd.compute_list_bind_compute_pipeline(cl, _pl_water)
		rd.compute_list_bind_uniform_set(cl, _us_water[_s_idx * 4 + _f_idx * 2 + _fl_idx], 0)
		rd.compute_list_set_push_constant(cl, pc_water, pc_water.size())
		rd.compute_list_dispatch(cl, gx, gy, 1)
		rd.compute_list_add_barrier(cl)
		_s_idx = 1 - _s_idx
		_fl_idx = 1 - _fl_idx

	# 4) Hydraulic erosion + deposition + stone-aware thermal slumping
	var pc_erode := PackedFloat32Array([
		float(GRID_W), float(GRID_H), CELL_SIZE, dt,
		0.55, 0.14, 0.42, 2.2
	]).to_byte_array()
	rd.compute_list_bind_compute_pipeline(cl, _pl_erosion)
	rd.compute_list_bind_uniform_set(cl, _us_erosion[_s_idx * 2 + _fl_idx], 0)
	rd.compute_list_set_push_constant(cl, pc_erode, pc_erode.size())
	rd.compute_list_dispatch(cl, gx, gy, 1)
	rd.compute_list_add_barrier(cl)
	_s_idx = 1 - _s_idx
	_fl_idx = 1 - _fl_idx

	# 5) Pack RGBA16F display textures & 128x128 async physics readback texture
	_dispatch_pack(cl)
	rd.compute_list_end()

	# Trigger non-blocking GPU -> CPU readback every 3 frames
	_frame_counter += 1
	if (_frame_counter % 3) == 0 and not _readback_in_flight:
		_readback_in_flight = true
		rd.texture_get_data_async(_phys_small_rid, 0, _on_phys_readback)


func _dispatch_pack(cl: int) -> void:
	var pc_pack := PackedFloat32Array([float(GRID_W), float(GRID_H), 0.0, 0.0]).to_byte_array()
	rd.compute_list_bind_compute_pipeline(cl, _pl_pack)
	rd.compute_list_bind_uniform_set(cl, _us_pack[_s_idx * 2 + _fl_idx], 0)
	rd.compute_list_set_push_constant(cl, pc_pack, pc_pack.size())
	rd.compute_list_dispatch(cl, GRID_W >> 3, GRID_H >> 3, 1)


func _on_phys_readback(data: PackedByteArray) -> void:
	_readback_in_flight = false
	if _shutting_down or data.size() < PHYS_W * PHYS_H * 16:
		return
	var floats := data.to_float32_array()
	_phys_mutex.lock()
	_phys_data = floats
	if _ground_128.size() != PHYS_W * PHYS_H:
		_ground_128.resize(PHYS_W * PHYS_H)
	for i in range(PHYS_W * PHYS_H):
		_ground_128[i] = floats[i * 4]
	phys_revision += 1
	_phys_mutex.unlock()


## Bilinear CPU query of latest GPU simulation state: returns Vector4(ground_h, water_depth, vx, vz).
func sample_phys_at(wx: float, wz: float) -> Vector4:
	_phys_mutex.lock()
	if _phys_data.size() < PHYS_W * PHYS_H * 4:
		_phys_mutex.unlock()
		return Vector4.ZERO

	var fx := clampf(wx / WORLD_SIZE * float(PHYS_W) - 0.5, 0.0, float(PHYS_W - 1) - 1e-4)
	var fz := clampf(wz / WORLD_SIZE * float(PHYS_H) - 0.5, 0.0, float(PHYS_H - 1) - 1e-4)
	var x0 := int(floorf(fx))
	var z0 := int(floorf(fz))
	var x1 := mini(x0 + 1, PHYS_W - 1)
	var z1 := mini(z0 + 1, PHYS_H - 1)
	var tx := fx - float(x0)
	var tz := fz - float(z0)

	var i00 := (z0 * PHYS_W + x0) * 4
	var i10 := (z0 * PHYS_W + x1) * 4
	var i01 := (z1 * PHYS_W + x0) * 4
	var i11 := (z1 * PHYS_W + x1) * 4

	var r := lerpf(lerpf(_phys_data[i00], _phys_data[i10], tx), lerpf(_phys_data[i01], _phys_data[i11], tx), tz)
	var g := lerpf(lerpf(_phys_data[i00 + 1], _phys_data[i10 + 1], tx), lerpf(_phys_data[i01 + 1], _phys_data[i11 + 1], tx), tz)
	var b := lerpf(lerpf(_phys_data[i00 + 2], _phys_data[i10 + 2], tx), lerpf(_phys_data[i01 + 2], _phys_data[i11 + 2], tx), tz)
	var a := lerpf(lerpf(_phys_data[i00 + 3], _phys_data[i10 + 3], tx), lerpf(_phys_data[i01 + 3], _phys_data[i11 + 3], tx), tz)
	_phys_mutex.unlock()
	return Vector4(r, g, b, a)


func get_ground_heightmap_128() -> PackedFloat32Array:
	_phys_mutex.lock()
	var copy := _ground_128.duplicate()
	_phys_mutex.unlock()
	return copy


func _exit_tree() -> void:
	_shutting_down = true
	if disp_height_tex != null:
		disp_height_tex.texture_rd_rid = RID()
	if disp_flow_tex != null:
		disp_flow_tex.texture_rd_rid = RID()
	if rd != null and is_initialized:
		RenderingServer.call_on_render_thread(_free_gpu_resources)


func _free_rid_safe(rid: RID) -> void:
	if rid.is_valid():
		rd.free_rid(rid)


func _free_gpu_resources() -> void:
	if rd == null:
		return
	# Free shaders first so dependent pipelines and uniform sets are released before textures/buffers
	for sh in [_sh_obstacle, _sh_flux, _sh_water, _sh_erosion, _sh_brush, _sh_pack]:
		_free_rid_safe(sh)
	for arr in [_state_tex, _flux1_tex, _flux2_tex, _flow_tex]:
		for r in arr:
			_free_rid_safe(r)
	_free_rid_safe(_obstacle_tex)
	_free_rid_safe(_disp_height_rid)
	_free_rid_safe(_disp_flow_rid)
	_free_rid_safe(_phys_small_rid)
	_free_rid_safe(_stone_buf_rid)

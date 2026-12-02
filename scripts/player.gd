class_name PlayerController
extends CharacterBody3D

signal tool_changed(tool_id: int)
signal mouse_capture_changed(captured: bool)

enum ToolMode {
	STONE = 1,
	GRAVEL = 2,
	CLAY = 3,
}

const WALK_SPEED := 4.4
const SPRINT_SPEED := 7.0
const JUMP_VELOCITY := 5.2
const GRAVITY := 15.5
const MOUSE_SENS := 0.0022
const PICKUP_RANGE := 5.4
const BRUSH_RANGE := 9.0

@onready var camera: Camera3D = $Camera3D

var water_sim: WaterSimGPU
var terrain_mesh: TerrainMesh
var stone_system: StoneSystem

var current_tool: int = ToolMode.STONE
var brush_radius := 0.75

var _pitch := -0.14
var _held_stone: RigidBody3D = null
var _hold_yaw := 0.0
var _hold_pitch := 0.0
var _hold_dist := 1.95
var _saved_layer := 2
var _saved_mask := 3


func _ready() -> void:
	collision_layer = 4
	collision_mask = 1 # Collide smoothly with terrain, bridge & anchor boulders; wade smoothly over pebbles!
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	mouse_capture_changed.emit(true)
	camera.rotation.x = _pitch


func place_at_spawn(spawn_pos: Vector3, look_target: Vector3) -> void:
	global_position = spawn_pos
	velocity = Vector3.ZERO
	var flat_dir := Vector3(look_target.x - spawn_pos.x, 0.0, look_target.z - spawn_pos.z)
	if flat_dir.length_squared() > 0.01:
		rotation.y = atan2(-flat_dir.x, -flat_dir.z)
	_pitch = -0.16
	camera.rotation.x = _pitch


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var k := event as InputEventKey
		if k.keycode == KEY_ESCAPE:
			var want_cap := Input.mouse_mode != Input.MOUSE_MODE_CAPTURED
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if want_cap else Input.MOUSE_MODE_VISIBLE
			mouse_capture_changed.emit(want_cap)
			return
		if k.keycode == KEY_1:
			_switch_tool(ToolMode.STONE)
		elif k.keycode == KEY_2:
			_switch_tool(ToolMode.GRAVEL)
		elif k.keycode == KEY_3:
			_switch_tool(ToolMode.CLAY)

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
				mouse_capture_changed.emit(true)
			return

		if mb.pressed:
			if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				_handle_scroll(1.0)
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_handle_scroll(-1.0)
			elif current_tool == ToolMode.STONE:
				if mb.button_index == MOUSE_BUTTON_LEFT:
					_handle_stone_lmb()
				elif mb.button_index == MOUSE_BUTTON_RIGHT and _held_stone != null:
					_release_held_stone(false)

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var mm := event as InputEventMouseMotion
		rotation.y -= mm.relative.x * MOUSE_SENS
		_pitch = clampf(_pitch - mm.relative.y * MOUSE_SENS, -1.35, 1.35)
		camera.rotation.x = _pitch


func _switch_tool(new_tool: int) -> void:
	if current_tool == new_tool:
		return
	if _held_stone != null:
		_release_held_stone(false)
	current_tool = new_tool
	if stone_system != null:
		stone_system.set_highlighted_stone(null)
	if water_sim != null:
		water_sim.set_brush_action(false, Vector2.ZERO, brush_radius, 0.0, 0)
	if terrain_mesh != null:
		terrain_mesh.set_brush_preview(Vector3(-100, 0, -100), brush_radius, 0)
	tool_changed.emit(current_tool)


func _handle_scroll(dir: float) -> void:
	if current_tool == ToolMode.STONE:
		if _held_stone != null:
			if Input.is_key_pressed(KEY_SHIFT):
				# Flip slab flat <-> upright like a sluice wall!
				_hold_pitch = clampf(_hold_pitch + dir * 0.28, -1.45, 1.45)
			else:
				_hold_yaw += dir * 0.30
	else:
		brush_radius = clampf(brush_radius + dir * 0.14, 0.35, 1.85)


func _handle_stone_lmb() -> void:
	if _held_stone != null:
		_release_held_stone(true)
		return

	var hit := _raycast_center(PICKUP_RANGE, 2)
	if not hit.is_empty():
		var col: Object = hit["collider"]
		if col is RigidBody3D and col.get_meta("is_river_stone", false):
			_grab_stone(col as RigidBody3D)


func _grab_stone(body: RigidBody3D) -> void:
	_held_stone = body
	_saved_layer = body.collision_layer
	_saved_mask = body.collision_mask
	body.collision_layer = 0
	body.collision_mask = 0
	body.gravity_scale = 0.0
	body.linear_velocity = Vector3.ZERO
	body.angular_velocity = Vector3.ZERO
	body.sleeping = false

	# Keep natural yaw offset relative to player's view
	_hold_yaw = body.rotation.y - rotation.y
	_hold_pitch = 0.0
	if stone_system != null:
		stone_system.set_held_stone(body)


func _release_held_stone(place_firmly: bool) -> void:
	if _held_stone == null or not is_instance_valid(_held_stone):
		_held_stone = null
		return
	var body := _held_stone
	_held_stone = null
	body.collision_layer = _saved_layer
	body.collision_mask = _saved_mask
	body.gravity_scale = 1.0
	body.angular_velocity = Vector3.ZERO
	if place_firmly:
		body.linear_velocity = Vector3(0.0, -0.65, 0.0)
	else:
		body.linear_velocity = velocity * 0.35
	body.sleeping = false
	if stone_system != null:
		stone_system.set_held_stone(null)


func _physics_process(delta: float) -> void:
	_process_movement(delta)
	_process_tools(delta)


func _process_movement(delta: float) -> void:
	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var move_dir := (transform.basis * Vector3(input_dir.x, 0.0, input_dir.y)).normalized()

	# Check live creek water depth & flow velocity for realistic wading feel
	var water_depth := 0.0
	var water_vel := Vector3.ZERO
	if water_sim != null and water_sim.is_initialized:
		var phys := water_sim.sample_phys_at(global_position.x, global_position.z)
		water_depth = phys.y
		water_vel = Vector3(phys.z, 0.0, phys.w)

	var wade_slow := lerpf(1.0, 0.68, clampf(water_depth / 0.55, 0.0, 1.0))
	var target_speed := (SPRINT_SPEED if Input.is_action_pressed("sprint") else WALK_SPEED) * wade_slow

	var horiz := Vector3(velocity.x, 0.0, velocity.z)
	var target_horiz := move_dir * target_speed
	# Gentle push of fast rapids when wading knee-deep
	if water_depth > 0.14 and is_on_floor():
		target_horiz += water_vel * clampf(water_depth * 0.65, 0.0, 0.38)

	var accel := 12.0 if is_on_floor() else 4.5
	horiz = horiz.lerp(target_horiz, clampf(accel * delta, 0.0, 1.0))
	velocity.x = horiz.x
	velocity.z = horiz.z

	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	elif Input.is_action_just_pressed("jump") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		velocity.y = JUMP_VELOCITY * lerpf(1.0, 0.82, clampf(water_depth / 0.5, 0.0, 1.0))

	move_and_slide()

	# Soft playable valley boundaries so player never falls off the edge of the 51.2 m creek
	global_position.x = clampf(global_position.x, 2.0, 49.2)
	global_position.z = clampf(global_position.z, 3.8, 49.0)
	if global_position.y < -3.0:
		global_position.y = 6.0
		velocity = Vector3.ZERO


func _process_tools(delta: float) -> void:
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		if water_sim != null:
			water_sim.set_brush_action(false, Vector2.ZERO, brush_radius, 0.0, 0)
		return

	if current_tool == ToolMode.STONE:
		if water_sim != null:
			water_sim.set_brush_action(false, Vector2.ZERO, brush_radius, 0.0, 0)
		_update_stone_tool(delta)
	else:
		_update_brush_tool()


func _update_stone_tool(delta: float) -> void:
	if _held_stone != null and is_instance_valid(_held_stone):
		var cam_pos := camera.global_position
		var cam_fwd := -camera.global_transform.basis.z
		var target_pos := cam_pos + cam_fwd * _hold_dist

		# Keep stone gently above the creek bed / surface if looking downward
		var terrain_hit := _raycast_center(_hold_dist + 0.55, 1)
		if not terrain_hit.is_empty():
			var hit_p: Vector3 = terrain_hit["position"]
			var d := cam_pos.distance_to(hit_p)
			if d < _hold_dist:
				target_pos = hit_p + Vector3(0.0, 0.24, 0.0)

		# Smooth spring-damped float (tactile, weighty, zero bare hands!)
		_held_stone.global_position = _held_stone.global_position.lerp(target_pos, clampf(16.0 * delta, 0.0, 1.0))

		var target_basis := Basis(Vector3.UP, rotation.y + _hold_yaw) * Basis(Vector3.RIGHT, _hold_pitch)
		var cur_q := _held_stone.global_transform.basis.get_rotation_quaternion()
		var tgt_q := target_basis.get_rotation_quaternion()
		_held_stone.global_transform.basis = Basis(cur_q.slerp(tgt_q, clampf(14.0 * delta, 0.0, 1.0)))

		# Project subtle landing ring right under the floating stone!
		if terrain_mesh != null:
			terrain_mesh.set_brush_preview(_held_stone.global_position, 0.34, 3)
	else:
		if terrain_mesh != null:
			terrain_mesh.set_brush_preview(Vector3(-100, 0, -100), 0.3, 0)
		# Highlight pickable stone under crosshair
		var hit := _raycast_center(PICKUP_RANGE, 2)
		if not hit.is_empty() and hit["collider"] is RigidBody3D and hit["collider"].get_meta("is_river_stone", false):
			if stone_system != null:
				stone_system.set_highlighted_stone(hit["collider"] as RigidBody3D)
		else:
			if stone_system != null:
				stone_system.set_highlighted_stone(null)


func _update_brush_tool() -> void:
	var hit := _raycast_center(BRUSH_RANGE, 1)
	if hit.is_empty():
		if terrain_mesh != null:
			terrain_mesh.set_brush_preview(Vector3(-100, 0, -100), brush_radius, 0)
		if water_sim != null:
			water_sim.set_brush_action(false, Vector2.ZERO, brush_radius, 0.0, 0)
		return

	var hit_pos: Vector3 = hit["position"]
	var is_clay := (current_tool == ToolMode.CLAY)
	var mode_id := 2 if is_clay else 1

	if terrain_mesh != null:
		terrain_mesh.set_brush_preview(hit_pos, brush_radius, mode_id)

	var pour := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var dig := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if water_sim != null:
		if pour and not dig:
			var rate := 0.52 if is_clay else 0.62
			water_sim.set_brush_action(true, Vector2(hit_pos.x, hit_pos.z), brush_radius, rate, 1 if is_clay else 0)
		elif dig and not pour:
			water_sim.set_brush_action(true, Vector2(hit_pos.x, hit_pos.z), brush_radius, -0.68, 1 if is_clay else 0)
		else:
			water_sim.set_brush_action(false, Vector2(hit_pos.x, hit_pos.z), brush_radius, 0.0, 0)


func _raycast_center(max_dist: float, mask: int) -> Dictionary:
	var space := get_world_3d().direct_space_state
	var origin := camera.global_position
	var end := origin + (-camera.global_transform.basis.z) * max_dist
	var query := PhysicsRayQueryParameters3D.create(origin, end, mask)
	var excl: Array[RID] = [get_rid()]
	query.exclude = excl
	return space.intersect_ray(query)

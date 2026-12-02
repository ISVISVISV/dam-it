class_name CreekGenerator
extends RefCounted

const GRID_W := 512
const GRID_H := 512
const CELL_SIZE := 0.10
const WORLD_SIZE := 51.2 # GRID_W * CELL_SIZE


static func _smoothstep(edge0: float, edge1: float, x: float) -> float:
	var t := clampf((x - edge0) / maxf(edge1 - edge0, 1e-6), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


static func _hash2(ix: int, iz: int) -> float:
	var n := sin(float(ix) * 127.1 + float(iz) * 311.7) * 43758.5453123
	return n - floorf(n)


static func _vnoise(x: float, z: float) -> float:
	var ix := int(floorf(x))
	var iz := int(floorf(z))
	var fx := x - float(ix)
	var fz := z - float(iz)
	var ux := fx * fx * (3.0 - 2.0 * fx)
	var uz := fz * fz * (3.0 - 2.0 * fz)
	var a := _hash2(ix, iz)
	var b := _hash2(ix + 1, iz)
	var c := _hash2(ix, iz + 1)
	var d := _hash2(ix + 1, iz + 1)
	return lerpf(lerpf(a, b, ux), lerpf(c, d, ux), uz)


static func _fbm(x: float, z: float) -> float:
	var v := 0.0
	var amp := 0.5
	var fx := x
	var fz := z
	for _i in range(4):
		v += amp * _vnoise(fx, fz)
		var nx := fx * 1.62 + fz * 1.21 + 7.3
		var nz := -fx * 1.21 + fz * 1.62 + 3.1
		fx = nx
		fz = nz
		amp *= 0.5
	return v


## Meandering Cévennes creek centerline X in meters for any world Z.
static func creek_center_x(wz: float) -> float:
	return 25.6 + 5.2 * sin(wz * 0.118 - 0.55) + 2.3 * cos(wz * 0.062 + 0.7)


## Half-width of the creek channel (narrows at two natural dam chokepoints!).
static func creek_half_width(wz: float) -> float:
	var base := 2.45 + 0.75 * sin(wz * 0.16 + 0.9)
	# Chokepoint 1 around z = 18.5 m (ideal first dam spot!)
	var choke1 := exp(-pow((wz - 18.5) / 3.4, 2.0)) * 0.85
	# Chokepoint 2 around z = 32.5 m (fast second riffle!)
	var choke2 := exp(-pow((wz - 32.5) / 3.6, 2.0)) * 0.75
	# Wide sunny pebble-bar pool around z = 25.5 m
	var pool := exp(-pow((wz - 25.5) / 4.2, 2.0)) * 0.95
	return clampf(base - choke1 - choke2 + pool, 1.45, 3.85)


## Stepped mountain-brook bed elevation (4.3 m total drop with 3 lively riffles!).
static func creek_bed_y(wz: float) -> float:
	var u := clampf(wz / WORLD_SIZE, 0.0, 1.0)
	var linear_drop := lerpf(5.65, 1.35, u)
	# Three natural Cévennes limestone riffle ledges -> acceleration + sparkling rapids
	var step1 := 0.42 * (1.0 - _smoothstep(6.5, 11.2, wz))
	var step2 := 0.36 * (1.0 - _smoothstep(19.0, 23.0, wz))
	var step3 := 0.34 * (1.0 - _smoothstep(33.5, 38.0, wz))
	# Keep overall range centered around ~5.7 -> ~1.35 m
	return linear_drop + (step1 + step2 + step3) * 0.55 - 0.30


## Evaluate total initial terrain height (bedrock + gravel + clay) at any world (wx, wz).
## Used both inside the 51.2 m playable grid and to seamlessly stitch the 420 m gorge backdrop!
static func evaluate_valley_height(wx: float, wz: float) -> Dictionary:
	var cx := creek_center_x(wz)
	var hw := creek_half_width(wz)
	var bed_y := creek_bed_y(wz)

	var dx := wx - cx
	var abs_dx := absf(dx)

	# Asymmetric pebble bar on the inner bend around z = 20..30 m so wading in feels natural
	var bar_shift := 0.65 * sin(wz * 0.118 - 0.55)
	var bank_dist := absf(dx - bar_shift * 0.35)

	# Smooth U-shaped cobble channel rising into well-defined banks & limestone valley walls
	var ch_t := _smoothstep(hw * 0.55, hw * 1.42, bank_dist)
	var bank_rise := ch_t * 1.18

	# Secondary valley hillside rise toward east/west gorge edges
	var valley_t := _smoothstep(hw * 1.25, 22.0, abs_dx)
	var hill_noise := (_fbm(wx * 0.085, wz * 0.085) - 0.45) * 1.65
	var terraces := sin((abs_dx * 0.32 + hill_noise * 0.4) * 3.14159) * 0.14 * valley_t
	var valley_rise := pow(valley_t, 1.48) * 5.8 + hill_noise * valley_t + terraces

	# Upstream spring headwall cleft at z < 2.2 m
	var head_wall := (1.0 - _smoothstep(0.4, 3.0, wz)) * _smoothstep(hw * 0.65, hw * 2.0, abs_dx) * 1.8

	# Fine natural bed undulation
	var bed_ripple := (_fbm(wx * 0.45 + 12.0, wz * 0.45 + 5.0) - 0.5) * 0.16
	var bedrock_h := bed_y + bank_rise + valley_rise + head_wall + bed_ripple

	# Gravel/pebble layer: rich inside channel & pebble bars, thinner on high rocky slopes
	var in_channel := 1.0 - _smoothstep(hw * 0.85, hw * 2.1, bank_dist)
	var bar_zone := exp(-pow((wz - 25.0) / 7.5, 2.0)) * _smoothstep(hw * 0.35, hw * 1.15, dx) * (1.0 - _smoothstep(hw * 1.15, hw * 2.3, dx))
	var gravel_noise := _fbm(wx * 0.28 + 31.0, wz * 0.28 + 19.0)
	var gravel_h := (0.16 + 0.18 * gravel_noise) * in_channel + 0.26 * bar_zone + 0.06 * (1.0 - valley_t)
	# Expose some clean limestone bedrock ledges right at the 3 riffle drops!
	var riffle_expose := exp(-pow((wz - 9.0) / 1.5, 2.0)) + exp(-pow((wz - 21.0) / 1.4, 2.0)) + exp(-pow((wz - 35.5) / 1.6, 2.0))
	gravel_h *= clampf(1.0 - riffle_expose * 0.68, 0.18, 1.0)
	gravel_h = maxf(0.0, gravel_h)

	# Natural Provençal ochre clay pockets tucked along outer river bends
	var clay_pocket := _smoothstep(0.56, 0.82, _fbm(wx * 0.17 + 77.0, wz * 0.17 + 41.0))
	var clay_zone := _smoothstep(hw * 0.75, hw * 1.35, bank_dist) * (1.0 - _smoothstep(hw * 1.5, hw * 2.8, bank_dist))
	var clay_h := clay_pocket * clay_zone * 0.15

	# Pre-fill realistic flowing water column in channel so rapids run immediately on Frame 1
	var total_g := bedrock_h + gravel_h + clay_h
	var water_target := bed_y + 0.36
	var water_d := maxf(0.0, water_target - total_g)
	if abs_dx > hw * 1.35:
		water_d = 0.0
	if wz > WORLD_SIZE - 0.8:
		water_d *= clampf((WORLD_SIZE - wz) / 0.8, 0.0, 1.0)

	return {
		"bedrock": bedrock_h,
		"gravel": gravel_h,
		"clay": clay_h,
		"water": water_d,
		"total": total_g,
	}


## Generate initial GPU state buffer (512x512 RGBA32F) + 128x128 initial collision heightmap + gameplay points.
static func generate_initial_state() -> Dictionary:
	var floats := PackedFloat32Array()
	floats.resize(GRID_W * GRID_H * 4)

	var idx := 0
	for iz in range(GRID_H):
		var wz := (float(iz) + 0.5) * CELL_SIZE
		for ix in range(GRID_W):
			var wx := (float(ix) + 0.5) * CELL_SIZE
			var h := evaluate_valley_height(wx, wz)
			floats[idx] = h["bedrock"]
			floats[idx + 1] = h["gravel"]
			floats[idx + 2] = h["clay"]
			floats[idx + 3] = h["water"]
			idx += 4

	# Build 128x128 downsampled initial ground heightmap for immediate Jolt HeightMapShape3D collision
	var ground_128 := PackedFloat32Array()
	ground_128.resize(128 * 128)
	for gz in range(128):
		for gx in range(128):
			var sum_h := 0.0
			for dz in range(4):
				for dx in range(4):
					var p := ((gz * 4 + dz) * GRID_W + (gx * 4 + dx)) * 4
					sum_h += floats[p] + floats[p + 1] + floats[p + 2]
			ground_128[gz * 128 + gx] = sum_h * 0.0625

	# Player spawns on the warm sunlit pebble bar at z = 25.5 m, slightly to the right bank,
	# facing upstream toward the first sparkling riffle & dam chokepoint!
	var spawn_z := 26.2
	var spawn_x := creek_center_x(spawn_z) + creek_half_width(spawn_z) * 1.18
	var spawn_h := float(evaluate_valley_height(spawn_x, spawn_z)["total"])
	var spawn_pos := Vector3(spawn_x, spawn_h + 1.05, spawn_z)

	# Generous natural stone bars & creek-bank piles (168 movable stones!)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20260714
	var stone_spots: Array[Dictionary] = []

	# 1) Dense stone piles right around the spawn pebble bar & Chokepoint 1 (immediate dam building!)
	for _i in range(74):
		var wz := rng.randf_range(13.5, 29.5)
		var cx := creek_center_x(wz)
		var hw := creek_half_width(wz)
		var side := -1.0 if rng.randf() < 0.42 else 1.0
		var wx := cx + side * rng.randf_range(hw * 0.25, hw * 1.65)
		var h_info := evaluate_valley_height(wx, wz)
		var r_pick := rng.randf()
		var size_class := 0 if r_pick < 0.42 else (1 if r_pick < 0.76 else 2)
		stone_spots.append({
			"pos": Vector3(wx, float(h_info["total"]) + 0.16, wz),
			"is_slab": size_class == 0 or (size_class == 1 and rng.randf() < 0.5),
			"size_class": size_class,
		})

	# 2) Rich cluster around Chokepoint 2 & downstream pools toward the arched bridge
	for _i in range(54):
		var wz := rng.randf_range(29.5, 42.8)
		var cx := creek_center_x(wz)
		var hw := creek_half_width(wz)
		var wx := cx + rng.randf_range(-hw * 1.65, hw * 1.65)
		var h_info := evaluate_valley_height(wx, wz)
		var r_pick := rng.randf()
		var size_class := 0 if r_pick < 0.36 else (1 if r_pick < 0.72 else 2)
		stone_spots.append({
			"pos": Vector3(wx, float(h_info["total"]) + 0.16, wz),
			"is_slab": size_class == 0 or (size_class == 1 and rng.randf() < 0.5),
			"size_class": size_class,
		})

	# 3) Upstream cascade boulders & cobbles (z = 5..14 m)
	for _i in range(40):
		var wz := rng.randf_range(5.2, 13.8)
		var cx := creek_center_x(wz)
		var hw := creek_half_width(wz)
		var wx := cx + rng.randf_range(-hw * 1.55, hw * 1.55)
		var h_info := evaluate_valley_height(wx, wz)
		var r_pick := rng.randf()
		var size_class := 0 if r_pick < 0.38 else (1 if r_pick < 0.72 else 2)
		stone_spots.append({
			"pos": Vector3(wx, float(h_info["total"]) + 0.16, wz),
			"is_slab": size_class == 0,
			"size_class": size_class,
		})

	return {
		"state_bytes": floats.to_byte_array(),
		"ground_128": ground_128,
		"source_cx": creek_center_x(2.0),
		"source_rad": creek_half_width(2.0) * 0.85,
		"spawn_pos": spawn_pos,
		"stone_spots": stone_spots,
	}


## Build the surrounding Cévennes limestone gorge, arched Provençal stone bridge,
## headwater waterfall boulders, anchor boulders, and stylized Mediterranean trees!
static func build_scenic_environment(
	parent: Node3D,
	backdrop_mat: ShaderMaterial,
	stone_mat: ShaderMaterial
) -> Array[Dictionary]:
	for child in parent.get_children():
		child.queue_free()

	_build_gorge_backdrop(parent, backdrop_mat)
	_build_provencal_bridge(parent, stone_mat)
	var anchor_obstacles := _build_anchor_and_headwater_boulders(parent, stone_mat)
	_build_mediterranean_trees(parent)
	return anchor_obstacles


static func _gorge_height_world(wx: float, wz: float) -> float:
	# Exact edge match at the boundary of [0..51.2] x [0..51.2]
	var cx_clamped := clampf(wx, 0.0, WORLD_SIZE)
	var cz_clamped := clampf(wz, 0.0, WORLD_SIZE)
	var edge_h := float(evaluate_valley_height(cx_clamped, cz_clamped)["total"])

	# Distance outside the playable 51.2 m box
	var ox := maxf(0.0, maxf(-wx, wx - WORLD_SIZE))
	var oz := maxf(0.0, maxf(-wz, wz - WORLD_SIZE))
	var out_dist := sqrt(ox * ox + oz * oz)
	if out_dist < 0.001:
		return edge_h - 0.45 # Tuck inner hole slightly below playable terrain

	var blend := _smoothstep(0.0, 26.0, out_dist)
	# Sweeping Cévennes gorge walls flanking east/west, dramatic mountain ridge upstream (-Z),
	# and an open sunlit Provence valley view downstream (+Z)!
	var side_dist := absf(wx - creek_center_x(clampf(wz, -80.0, 130.0)))
	var gorge_walls := pow(clampf((side_dist - 14.0) / 140.0, 0.0, 1.6), 1.38) * 52.0

	var upstream_peaks := 0.0
	if wz < 0.0:
		var up_d := -wz
		upstream_peaks = pow(clampf(up_d / 135.0, 0.0, 1.5), 1.25) * 44.0
		# Carve upper gorge ravine feeding our spring
		var ravine := exp(-pow((wx - creek_center_x(0.0)) / 14.0, 2.0))
		upstream_peaks *= (1.0 - 0.58 * ravine)

	var downstream_drop := 0.0
	if wz > WORLD_SIZE:
		var dn_d := wz - WORLD_SIZE
		# Gentle river canyon continuing downstream + distant rolling lavender hills
		var valley_floor := exp(-pow((wx - creek_center_x(WORLD_SIZE)) / 24.0, 2.0))
		downstream_drop = -minf(dn_d * 0.08, 6.5) * valley_floor + pow(clampf(dn_d / 170.0, 0.0, 1.4), 1.6) * 24.0 * (1.0 - 0.65 * valley_floor)

	var ridge_noise := (_fbm(wx * 0.015 + 4.0, wz * 0.015 + 9.0) - 0.42) * 24.0
	var detail_noise := (_fbm(wx * 0.055 + 21.0, wz * 0.055 + 13.0) - 0.5) * 5.2

	var far_h := edge_h + gorge_walls + upstream_peaks + downstream_drop + (ridge_noise + detail_noise) * blend
	return lerpf(edge_h - 0.04, far_h, _smoothstep(0.0, 8.0, out_dist))


static func _build_gorge_backdrop(parent: Node3D, backdrop_mat: ShaderMaterial) -> void:
	# Non-uniform grid: high density near the 51.2 m playable boundary, wide sweep out to +-195 m!
	var coords: PackedFloat32Array = PackedFloat32Array()
	var n_outer := 26
	var n_inner := 24
	for i in range(n_outer):
		var t := float(i) / float(n_outer)
		var d := pow(1.0 - t, 1.85) * 185.0
		coords.append(-d)
	for i in range(n_inner + 1):
		coords.append(WORLD_SIZE * float(i) / float(n_inner))
	for i in range(1, n_outer + 1):
		var t := float(i) / float(n_outer)
		var d := pow(t, 1.85) * 185.0
		coords.append(WORLD_SIZE + d)

	var cnt := coords.size()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var heights := PackedFloat32Array()
	heights.resize(cnt * cnt)
	for iz in range(cnt):
		for ix in range(cnt):
			heights[iz * cnt + ix] = _gorge_height_world(coords[ix], coords[iz])

	for iz in range(cnt - 1):
		var z0 := coords[iz]
		var z1 := coords[iz + 1]
		var zm := 0.5 * (z0 + z1)
		for ix in range(cnt - 1):
			var x0 := coords[ix]
			var x1 := coords[ix + 1]
			var xm := 0.5 * (x0 + x1)
			# Skip strictly interior quads (covered by the live GPU-displaced playable terrain!)
			if xm > 0.35 and xm < WORLD_SIZE - 0.35 and zm > 0.35 and zm < WORLD_SIZE - 0.35:
				continue

			var v00 := Vector3(x0, heights[iz * cnt + ix], z0)
			var v10 := Vector3(x1, heights[iz * cnt + ix + 1], z0)
			var v01 := Vector3(x0, heights[(iz + 1) * cnt + ix], z1)
			var v11 := Vector3(x1, heights[(iz + 1) * cnt + ix + 1], z1)

			st.add_vertex(v00)
			st.add_vertex(v10)
			st.add_vertex(v11)

			st.add_vertex(v00)
			st.add_vertex(v11)
			st.add_vertex(v01)

	st.generate_normals()
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.name = "CevennesGorgeBackdrop"
	mi.mesh = mesh
	mi.material_override = backdrop_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(mi)


static func _build_provencal_bridge(parent: Node3D, stone_mat: ShaderMaterial) -> void:
	# Charming stone arch footbridge spanning the downstream exit at z = 45.2 m
	var bridge_z := 45.2
	var cx := creek_center_x(bridge_z)
	var bed_y := creek_bed_y(bridge_z)
	var span := 8.8
	var deck_w := 2.4
	var arch_crown_y := bed_y + 2.35
	var spring_y := bed_y + 0.55

	var root := StaticBody3D.new()
	root.name = "ProvencalStoneBridge"
	parent.add_child(root)

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var segs := 18
	for i in range(segs):
		var t0 := float(i) / float(segs)
		var t1 := float(i + 1) / float(segs)
		var x0 := cx + (t0 - 0.5) * span
		var x1 := cx + (t1 - 0.5) * span

		var a0 := sin(t0 * PI)
		var a1 := sin(t1 * PI)
		var top0 := arch_crown_y + 0.42 + (1.0 - a0) * -0.45
		var top1 := arch_crown_y + 0.42 + (1.0 - a1) * -0.45
		var bot0 := lerpf(spring_y - 0.8, arch_crown_y - 0.12, pow(a0, 0.72))
		var bot1 := lerpf(spring_y - 0.8, arch_crown_y - 0.12, pow(a1, 0.72))

		var z_lo := bridge_z - deck_w * 0.5
		var z_hi := bridge_z + deck_w * 0.5

		_add_quad(st, Vector3(x0, top0, z_lo), Vector3(x1, top1, z_lo), Vector3(x1, top1, z_hi), Vector3(x0, top0, z_hi))
		_add_quad(st, Vector3(x0, bot0, z_hi), Vector3(x1, bot1, z_hi), Vector3(x1, bot1, z_lo), Vector3(x0, bot0, z_lo))
		_add_quad(st, Vector3(x0, bot0, z_lo), Vector3(x1, bot1, z_lo), Vector3(x1, top1, z_lo), Vector3(x0, top0, z_lo))
		_add_quad(st, Vector3(x1, bot1, z_hi), Vector3(x0, bot0, z_hi), Vector3(x0, top0, z_hi), Vector3(x1, top1, z_hi))

		# Low warm limestone parapets along both sides of the footbridge
		var wall_h := 0.62
		var wall_t := 0.28
		for side: float in [-1.0, 1.0]:
			var wz0: float = bridge_z + side * (deck_w * 0.5 - wall_t * 0.5)
			_add_box(st,
				Vector3(x0, top0, wz0 - wall_t * 0.5),
				Vector3(x1, top1 + wall_h, wz0 + wall_t * 0.5),
				top1 - top0
			)

	st.generate_normals()
	var bridge_mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.name = "BridgeMesh"
	mi.mesh = bridge_mesh
	mi.material_override = stone_mat
	mi.set_instance_shader_parameter("stone_tint", Color(0.84, 0.77, 0.64, 1.0))
	mi.set_instance_shader_parameter("highlight", 0.0)
	root.add_child(mi)

	# Walkable collision box along the arched deck
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(span, 0.45, deck_w)
	col.shape = shape
	col.position = Vector3(cx, arch_crown_y + 0.05, bridge_z)
	root.add_child(col)


static func _add_quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	st.add_vertex(a)
	st.add_vertex(b)
	st.add_vertex(c)
	st.add_vertex(a)
	st.add_vertex(c)
	st.add_vertex(d)


static func _add_box(st: SurfaceTool, pmin: Vector3, pmax: Vector3, slope_dy: float) -> void:
	var x0 := pmin.x
	var x1 := pmax.x
	var y0_l := pmin.y
	var y1_l := pmax.y - slope_dy
	var y0_r := pmin.y + slope_dy
	var y1_r := pmax.y
	var z0 := pmin.z
	var z1 := pmax.z
	_add_quad(st, Vector3(x0, y1_l, z0), Vector3(x1, y1_r, z0), Vector3(x1, y1_r, z1), Vector3(x0, y1_l, z1))
	_add_quad(st, Vector3(x0, y0_l, z0), Vector3(x1, y0_r, z0), Vector3(x1, y1_r, z0), Vector3(x0, y1_l, z0))
	_add_quad(st, Vector3(x1, y0_r, z1), Vector3(x0, y0_l, z1), Vector3(x0, y1_l, z1), Vector3(x1, y1_r, z1))
	_add_quad(st, Vector3(x0, y0_l, z1), Vector3(x0, y0_l, z0), Vector3(x0, y1_l, z0), Vector3(x0, y1_l, z1))
	_add_quad(st, Vector3(x1, y0_r, z0), Vector3(x1, y0_r, z1), Vector3(x1, y1_r, z1), Vector3(x1, y1_r, z0))


## Build stylized faceted limestone boulder mesh (shared helper for anchor boulders & headwater rocks).
static func create_faceted_rock_mesh(radii: Vector3, seed_val: int, is_slab: bool) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val

	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	sphere.radial_segments = 12 if is_slab else 10
	sphere.rings = 6 if is_slab else 7

	var base_mesh := ArrayMesh.new()
	base_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sphere.get_mesh_arrays())

	var mdt := MeshDataTool.new()
	mdt.create_from_surface(base_mesh, 0)

	# Random plane chiseling directions for stylized Provençal limestone facets
	var dirs: Array[Vector3] = []
	for _k in range(5):
		dirs.append(Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0)).normalized())

	for i in range(mdt.get_vertex_count()):
		var v := mdt.get_vertex(i)
		var p := v
		if is_slab:
			# Flatten top & bottom with natural chiseled slab perimeter
			p.y = clampf(p.y * 1.18, -0.82, 0.82)
			var angle := atan2(p.z, p.x)
			var rim := 1.0 + 0.14 * sin(angle * 3.0 + float(seed_val)) + 0.08 * cos(angle * 5.0 - float(seed_val) * 0.7)
			p.x *= rim
			p.z *= rim
		else:
			# Rounded water-worn river cobble with gentle organic asymmetry
			var wobble := 1.0
			for d in dirs:
				wobble += 0.07 * sin(p.dot(d) * 3.8 + float(seed_val))
			p *= clampf(wobble, 0.80, 1.18)
		p = Vector3(p.x * radii.x, p.y * radii.y, p.z * radii.z)
		mdt.set_vertex(i, p)

	var out := ArrayMesh.new()
	mdt.commit_to_surface(out)

	# Rebuild crisp chiseled normals for flat slabs and smooth water-worn normals for river cobbles
	var st := SurfaceTool.new()
	st.create_from(out, 0)
	if is_slab:
		st.deindex()
	st.generate_normals()
	return st.commit()


static func _build_anchor_and_headwater_boulders(parent: Node3D, stone_mat: ShaderMaterial) -> Array[Dictionary]:
	var specs: Array[Dictionary] = [
		# Headwater limestone cleft boulders framing the upstream spring cascade (z ~ 1.5..4.5 m)
		{"z": 1.6, "side": -1.35, "r": Vector3(2.2, 1.5, 1.8), "slab": false, "tint": Color(0.76, 0.72, 0.64)},
		{"z": 1.8, "side": 1.35, "r": Vector3(2.1, 1.6, 1.9), "slab": false, "tint": Color(0.80, 0.75, 0.66)},
		{"z": 3.4, "side": -1.6, "r": Vector3(1.5, 1.0, 1.3), "slab": true, "tint": Color(0.74, 0.70, 0.63)},
		{"z": 3.8, "side": 1.55, "r": Vector3(1.4, 0.9, 1.2), "slab": false, "tint": Color(0.78, 0.73, 0.64)},
		# Natural bank anchor boulders framing Chokepoint 1 (z ~ 18.5 m) and Chokepoint 2 (z ~ 32.5 m)
		{"z": 18.2, "side": -1.15, "r": Vector3(1.15, 0.72, 0.95), "slab": false, "tint": Color(0.78, 0.74, 0.66)},
		{"z": 19.1, "side": 1.25, "r": Vector3(1.05, 0.65, 0.85), "slab": true, "tint": Color(0.82, 0.76, 0.66)},
		{"z": 31.8, "side": -1.20, "r": Vector3(1.25, 0.78, 1.05), "slab": false, "tint": Color(0.72, 0.70, 0.66)},
		{"z": 33.0, "side": 1.25, "r": Vector3(1.10, 0.68, 0.92), "slab": false, "tint": Color(0.79, 0.74, 0.65)},
	]

	var obstacles: Array[Dictionary] = []
	for i in range(specs.size()):
		var sp := specs[i]
		var wz := float(sp["z"])
		var cx := creek_center_x(wz)
		var hw := creek_half_width(wz)
		var wx := cx + float(sp["side"]) * hw
		var gh := float(evaluate_valley_height(wx, wz)["total"])
		var radii: Vector3 = sp["r"]

		var body := StaticBody3D.new()
		body.name = "AnchorBoulder_%d" % i
		body.position = Vector3(wx, gh + radii.y * 0.35, wz)
		body.rotation = Vector3(0.0, float(i) * 1.17, 0.0)
		parent.add_child(body)

		var mesh := create_faceted_rock_mesh(radii, 900 + i * 37, bool(sp["slab"]))
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = stone_mat
		mi.set_instance_shader_parameter("stone_tint", sp["tint"])
		mi.set_instance_shader_parameter("highlight", 0.0)
		body.add_child(mi)

		var col := CollisionShape3D.new()
		col.shape = mesh.create_convex_shape(true, false)
		body.add_child(col)

		obstacles.append({
			"pos": body.position,
			"basis": Basis.from_euler(body.rotation),
			"radii": radii,
			"is_slab": bool(sp["slab"]),
		})
	return obstacles


static func _build_mediterranean_trees(parent: Node3D) -> void:
	# Stylized warm-lit Provençal cypresses & rounded Mediterranean plane/oak trees along banks & ridges
	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.41, 0.32, 0.24)
	trunk_mat.roughness = 0.92

	var cypress_mat := StandardMaterial3D.new()
	cypress_mat.albedo_color = Color(0.20, 0.34, 0.19)
	cypress_mat.roughness = 0.88

	var plane_mat := StandardMaterial3D.new()
	plane_mat.albedo_color = Color(0.34, 0.50, 0.23)
	plane_mat.roughness = 0.86

	var olive_mat := StandardMaterial3D.new()
	olive_mat.albedo_color = Color(0.45, 0.53, 0.36)
	olive_mat.roughness = 0.88

	var rng := RandomNumberGenerator.new()
	rng.seed = 424242

	var tree_root := Node3D.new()
	tree_root.name = "MediterraneanTrees"
	parent.add_child(tree_root)

	for i in range(52):
		var wz := rng.randf_range(-18.0, 74.0)
		var cx := creek_center_x(clampf(wz, 0.0, WORLD_SIZE))
		var side := -1.0 if (i % 2 == 0) else 1.0
		var dist := rng.randf_range(9.5, 42.0)
		var wx := cx + side * dist
		# Don't block bridge deck
		if absf(wz - 45.2) < 4.5 and dist < 11.0:
			continue

		var gy := 0.0
		if wx > 0.5 and wx < WORLD_SIZE - 0.5 and wz > 0.5 and wz < WORLD_SIZE - 0.5:
			gy = float(evaluate_valley_height(wx, wz)["total"])
		else:
			gy = _gorge_height_world(wx, wz)

		var t_node := Node3D.new()
		t_node.position = Vector3(wx, gy - 0.15, wz)
		t_node.rotation.y = rng.randf_range(0.0, TAU)
		var sc := rng.randf_range(0.82, 1.38)
		t_node.scale = Vector3.ONE * sc
		tree_root.add_child(t_node)

		var kind := i % 3
		if kind == 0:
			# Iconic slender Provençal cypress
			var trunk := MeshInstance3D.new()
			var cyl := CylinderMesh.new()
			cyl.top_radius = 0.14
			cyl.bottom_radius = 0.24
			cyl.height = 2.2
			cyl.radial_segments = 7
			trunk.mesh = cyl
			trunk.position.y = 1.1
			trunk.material_override = trunk_mat
			t_node.add_child(trunk)

			for k in range(3):
				var lobe := MeshInstance3D.new()
				var sph := SphereMesh.new()
				sph.radius = lerpf(1.05, 0.55, float(k) / 2.0)
				sph.height = lerpf(3.8, 2.4, float(k) / 2.0)
				sph.radial_segments = 9
				sph.rings = 6
				lobe.mesh = sph
				lobe.position = Vector3(0.0, 2.8 + float(k) * 1.55, 0.0)
				lobe.material_override = cypress_mat
				t_node.add_child(lobe)
		else:
			# Sculpted painterly multi-lobe Cévennes plane / olive tree (Tiny Glade warmth!)
			var trunk := MeshInstance3D.new()
			var cyl := CylinderMesh.new()
			cyl.top_radius = 0.18
			cyl.bottom_radius = 0.34
			cyl.height = 3.0
			cyl.radial_segments = 7
			trunk.mesh = cyl
			trunk.position.y = 1.5
			trunk.rotation.z = rng.randf_range(-0.08, 0.08)
			trunk.material_override = trunk_mat
			t_node.add_child(trunk)

			var f_mat := plane_mat if kind == 1 else olive_mat
			var offsets: Array[Vector3] = [
				Vector3(0.0, 4.1, 0.0),
				Vector3(1.15, 3.5, 0.55),
				Vector3(-1.1, 3.6, -0.45),
				Vector3(0.35, 3.4, -1.05),
				Vector3(-0.45, 3.5, 1.05),
			]
			var radii_list: Array[float] = [1.85, 1.35, 1.40, 1.25, 1.25]
			for k in range(offsets.size()):
				var lobe := MeshInstance3D.new()
				var sph := SphereMesh.new()
				sph.radius = radii_list[k]
				sph.height = radii_list[k] * 1.52
				sph.radial_segments = 9
				sph.rings = 6
				lobe.mesh = sph
				lobe.position = offsets[k]
				lobe.material_override = f_mat
				t_node.add_child(lobe)

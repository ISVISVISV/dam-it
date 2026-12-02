#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

struct StoneData {
	vec4 pos_shape; // xyz = world position, w = shape (0=off, 1=slab, 2=cobble)
	vec4 radii;     // xyz = half-extents (rx, ry, rz), w = active (0/1)
	vec4 bx;        // local X axis in world space
	vec4 by;        // local Y axis in world space
	vec4 bz;        // local Z axis in world space
};

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform writeonly image2D obstacle_out;
layout(set = 0, binding = 2, std430) readonly buffer StoneBuffer {
	StoneData stones[];
} stone_buf;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float cell_size;
	float stone_count;
} u;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	int gw = int(u.grid_w + 0.5);
	int gh = int(u.grid_h + 0.5);
	if (id.x >= gw || id.y >= gh) {
		return;
	}

	vec4 st = imageLoad(state_in, id);
	float ground_h = st.r + st.g + st.b;
	float wx = (float(id.x) + 0.5) * u.cell_size;
	float wz = (float(id.y) + 0.5) * u.cell_size;

	float best_top = -100.0;
	float best_bot = 100.0;
	float mask = 0.0;

	int count = int(u.stone_count + 0.5);
	for (int i = 0; i < count; i++) {
		StoneData s = stone_buf.stones[i];
		if (s.radii.w < 0.5) {
			continue;
		}

		float dx = wx - s.pos_shape.x;
		float dz = wz - s.pos_shape.z;
		float max_r = length(s.radii.xyz) + 0.04;
		if (dx * dx + dz * dz > max_r * max_r) {
			continue;
		}

		vec3 offset = vec3(dx, 0.0, dz);
		vec3 bx = s.bx.xyz;
		vec3 by = s.by.xyz;
		vec3 bz = s.bz.xyz;

		vec3 o = vec3(dot(offset, bx), dot(offset, by), dot(offset, bz));
		vec3 d = vec3(bx.y, by.y, bz.y);
		vec3 rad = max(s.radii.xyz, vec3(0.03));

		float t_bot = 0.0;
		float t_top = 0.0;
		bool hit = false;

		if (s.pos_shape.w < 1.5) {
			// Flat Provençal limestone slab: rotated rounded box
			vec3 slab_rad = rad * 0.96;
			vec3 on = o / slab_rad;
			vec3 dn = d / slab_rad;
			float tmin = -1e5;
			float tmax = 1e5;
			bool valid = true;

			for (int k = 0; k < 3; k++) {
				if (abs(dn[k]) > 1e-5) {
					float t1 = (-1.0 - on[k]) / dn[k];
					float t2 = (1.0 - on[k]) / dn[k];
					tmin = max(tmin, min(t1, t2));
					tmax = min(tmax, max(t1, t2));
				} else if (abs(on[k]) > 1.0) {
					valid = false;
				}
			}

			if (valid && tmax > tmin) {
				t_bot = tmin;
				t_top = tmax;
				hit = true;
			}
		} else {
			// Rounded river cobble: exact rotated 3D ellipsoid
			vec3 on = o / rad;
			vec3 dn = d / rad;
			float a = dot(dn, dn);
			float b = dot(on, dn);
			float c = dot(on, on) - 1.0;
			float disc = b * b - a * c;
			if (disc >= 0.0 && a > 1e-6) {
				float sd = sqrt(disc);
				t_bot = (-b - sd) / a;
				t_top = (-b + sd) / a;
				hit = true;
			}
		}

		if (hit) {
			float top_y = s.pos_shape.y + t_top;
			float bot_y = s.pos_shape.y + t_bot;
			// Only block creek flow if stone sits near/in the bed (not high in the air)
			if (bot_y < ground_h + st.a + 0.45 && top_y > ground_h - 0.15) {
				if (top_y > best_top) {
					best_top = top_y;
					best_bot = bot_y;
				}
				mask = 1.0;
			}
		}
	}

	imageStore(obstacle_out, id, vec4(best_top, mask, best_bot, 0.0));
}

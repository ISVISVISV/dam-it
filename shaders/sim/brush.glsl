#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D obstacle_in;
layout(set = 0, binding = 2, rgba32f) uniform writeonly image2D state_out;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float cell_size;
	float dt;
	float pos_x;
	float pos_z;
	float radius;
	float strength; // > 0 pour, < 0 dig
	float mat_type; // 0 = gravel, 1 = clay
	float pad0;
	float pad1;
	float pad2;
} u;

float ground_at(ivec2 p, int gw, int gh) {
	vec4 s = imageLoad(state_in, clamp(p, ivec2(0), ivec2(gw - 1, gh - 1)));
	return s.r + s.g + s.b;
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	int gw = int(u.grid_w + 0.5);
	int gh = int(u.grid_h + 0.5);
	if (id.x >= gw || id.y >= gh) {
		return;
	}

	vec4 st = imageLoad(state_in, id);
	float wx = (float(id.x) + 0.5) * u.cell_size;
	float wz = (float(id.y) + 0.5) * u.cell_size;

	float dist = length(vec2(wx - u.pos_x, wz - u.pos_z));
	if (dist >= u.radius || abs(u.strength) < 1e-5 || id.x < 3 || id.x >= gw - 3 || id.y < 10 || id.y >= gh - 6) {
		imageStore(state_out, id, st);
		return;
	}

	float t = clamp(1.0 - dist / u.radius, 0.0, 1.0);
	float falloff = t * t * (3.0 - 2.0 * t);

	float bedrock = st.r;
	float gravel = st.g;
	float clay = st.b;
	float depth = st.a;
	float g_here = bedrock + gravel + clay;

	if (u.strength > 0.0) {
		// Deltawerk-inspired pour-and-bury envelope:
		// Fills grooves & gaps between stones first before building up mounds!
		float env_max = g_here;
		int r_pix = max(2, int(u.radius / u.cell_size * 0.45));
		const ivec2 dirs[12] = ivec2[12](
			ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1),
			ivec2(1, 1), ivec2(-1, 1), ivec2(1, -1), ivec2(-1, -1),
			ivec2(2, 0), ivec2(-2, 0), ivec2(0, 2), ivec2(0, -2)
		);
		for (int i = 0; i < 12; i++) {
			ivec2 sp = id + (dirs[i] * r_pix) / 2;
			env_max = max(env_max, ground_at(sp, gw, gh));
		}

		// Groove fill bonus when lower than local surroundings
		float deficit = max(0.0, env_max - g_here);
		float add_base = u.strength * falloff * u.dt;
		float add_fill = min(deficit, add_base * 2.4);
		float add_h = max(add_base, add_fill);

		// Don't bury stones cleanly above their tops if user is packing seams
		vec4 ob = imageLoad(obstacle_in, id);
		if (ob.g > 0.5 && g_here > ob.r + 0.04) {
			add_h *= 0.35;
		}

		if (u.mat_type < 0.5) {
			gravel += add_h;
		} else {
			clay += add_h;
		}
	} else {
		// Smooth channel digging — cuts loose gravel & clay cleanly down to limestone bedrock
		float dig_h = (-u.strength) * falloff * u.dt;
		float take_g = min(gravel, dig_h);
		gravel -= take_g;
		float rem = dig_h - take_g;
		if (rem > 0.0) {
			clay = max(0.0, clay - rem * 0.85);
		}
	}

	imageStore(state_out, id, vec4(bedrock, gravel, clay, depth));
}

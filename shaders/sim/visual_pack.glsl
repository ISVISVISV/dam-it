#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D flow_in;
layout(set = 0, binding = 2, rgba32f) uniform readonly image2D obstacle_in;
layout(set = 0, binding = 3, rgba16f) uniform writeonly image2D disp_height_out;
layout(set = 0, binding = 4, rgba16f) uniform writeonly image2D disp_flow_out;
layout(set = 0, binding = 5, rgba32f) uniform writeonly image2D phys_small_out;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float pad0;
	float pad1;
} u;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	int gw = int(u.grid_w + 0.5);
	int gh = int(u.grid_h + 0.5);
	if (id.x >= gw || id.y >= gh) {
		return;
	}

	vec4 st = imageLoad(state_in, id);
	vec4 fl = imageLoad(flow_in, id);
	vec4 ob = imageLoad(obstacle_in, id);

	float ground_h = st.r + st.g + st.b;
	float loose = st.g + st.b;
	float depth = st.a;
	bool on_stone = (ob.g > 0.5 && ob.r > ground_h + 0.01);

	// Sample surrounding non-stone wet waterline to prevent jagged water spikes on boulder edges!
	float w_sum = 0.0;
	float w_cnt = 0.0;
	const ivec2 offs[8] = ivec2[8](
		ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1),
		ivec2(-2, 0), ivec2(2, 0), ivec2(0, -2), ivec2(0, 2)
	);
	for (int i = 0; i < 8; i++) {
		ivec2 np = clamp(id + offs[i], ivec2(0), ivec2(gw - 1, gh - 1));
		vec4 nst = imageLoad(state_in, np);
		vec4 nob = imageLoad(obstacle_in, np);
		float ng = nst.r + nst.g + nst.b;
		bool n_stone = (nob.g > 0.5 && nob.r > ng + 0.01);
		if (nst.a > 0.004 && !n_stone) {
			w_sum += ng + nst.a;
			w_cnt += 1.0;
		}
	}
	float neigh_water_y = (w_cnt > 0.0) ? (w_sum / w_cnt) : (ground_h - 0.03);

	float water_y = ground_h + depth;
	float vis_depth = depth;

	if (on_stone) {
		// If water is genuinely overflowing over the top of a stone (e.g. a dam crest),
		// render the spillway smoothly; otherwise tuck the water mesh flush into the boulder base!
		if (depth > 0.022 && (w_cnt == 0.0 || neigh_water_y > ob.r - 0.06)) {
			float spill_t = smoothstep(0.022, 0.065, depth);
			float base_y = (w_cnt > 0.0) ? neigh_water_y : ob.r;
			water_y = mix(base_y - 0.01, ob.r + depth, spill_t);
			vis_depth = depth * spill_t;
		} else {
			water_y = (w_cnt > 0.0) ? (neigh_water_y - 0.015) : (ground_h - 0.04);
			vis_depth = 0.0;
		}
	} else if (depth < 0.003) {
		if (w_cnt > 0.0) {
			water_y = min(neigh_water_y - 0.008, ground_h + 0.004);
		} else {
			water_y = ground_h - 0.03;
		}
		vis_depth = 0.0;
	}

	// Material blend tag:
	// 0.0 = exposed limestone bedrock, ~0.45 = river pebbles/gravel, ~1.0 = Provençal clay
	float loose_mask = clamp(loose / 0.055, 0.0, 1.0);
	float clay_ratio = (loose > 1e-4) ? (st.b / loose) : 0.0;
	float mat_tag = loose_mask * (0.45 + 0.55 * clay_ratio);

	imageStore(disp_height_out, id, vec4(ground_h, water_y, vis_depth, mat_tag));

	float spd = length(fl.rg);
	imageStore(disp_flow_out, id, vec4(fl.r, fl.g, spd, clamp(fl.a, 0.0, 1.0)));

	// Downsample 4x4 -> 128x128 physics readback texture on every (4k, 4m) thread
	if ((id.x & 3) == 0 && (id.y & 3) == 0) {
		vec4 accum = vec4(0.0);
		for (int dz = 0; dz < 4; dz++) {
			for (int dx = 0; dx < 4; dx++) {
				ivec2 sp = clamp(id + ivec2(dx, dz), ivec2(0), ivec2(gw - 1, gh - 1));
				vec4 sst = imageLoad(state_in, sp);
				vec4 sfl = imageLoad(flow_in, sp);
				accum.r += sst.r + sst.g + sst.b;
				accum.g += sst.a;
				accum.b += sfl.r;
				accum.a += sfl.g;
			}
		}
		imageStore(phys_small_out, id >> 2, accum * 0.0625);
	}
}

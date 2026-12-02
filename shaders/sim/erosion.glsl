#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D flow_in;
layout(set = 0, binding = 2, rgba32f) uniform readonly image2D obstacle_in;
layout(set = 0, binding = 3, rgba32f) uniform writeonly image2D state_out;
layout(set = 0, binding = 4, rgba32f) uniform writeonly image2D flow_out;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float cell_size;
	float dt;
	float erode_gravel;
	float erode_clay;
	float deposit_rate;
	float slump_rate;
} u;

vec4 load_st(ivec2 p, int gw, int gh) {
	return imageLoad(state_in, clamp(p, ivec2(0), ivec2(gw - 1, gh - 1)));
}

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

	float bedrock = st.r;
	float gravel = st.g;
	float clay = st.b;
	float depth = st.a;
	float ground = bedrock + gravel + clay;

	vec2 vel = fl.rg;
	float speed = length(vel);

	// Semi-Lagrangian advection of suspended sediment
	vec2 back = vec2(id) - vel * (u.dt / u.cell_size);
	ivec2 b0 = clamp(ivec2(floor(back)), ivec2(0), ivec2(gw - 2, gh - 2));
	vec2 f = clamp(back - vec2(b0), vec2(0.0), vec2(1.0));
	float s00 = imageLoad(flow_in, b0).b;
	float s10 = imageLoad(flow_in, b0 + ivec2(1, 0)).b;
	float s01 = imageLoad(flow_in, b0 + ivec2(0, 1)).b;
	float s11 = imageLoad(flow_in, b0 + ivec2(1, 1)).b;
	float sed = mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);

	// Keep edges/spring head stable
	bool interior = (id.x > 3 && id.x < gw - 4 && id.y > 14 && id.y < gh - 8);

	if (interior && depth > 0.008) {
		// Compute local bed slope
		vec4 stL = load_st(id + ivec2(-1, 0), gw, gh);
		vec4 stR = load_st(id + ivec2(1, 0), gw, gh);
		vec4 stU = load_st(id + ivec2(0, -1), gw, gh);
		vec4 stD = load_st(id + ivec2(0, 1), gw, gh);
		float gL = stL.r + stL.g + stL.b;
		float gR = stR.r + stR.g + stR.b;
		float gU = stU.r + stU.g + stU.b;
		float gD = stD.r + stD.g + stD.b;
		float grad = length(vec2(gR - gL, gD - gU)) / (2.0 * u.cell_size);
		float sin_tilt = max(0.06, grad / sqrt(1.0 + grad * grad));

		// Sediment carrying capacity scales with water speed & slope
		float depth_w = smoothstep(0.008, 0.08, depth);
		float capacity = 0.045 * speed * sin_tilt * depth_w;
		// Stone armor protects sediment directly underneath a heavy stone
		float armor = (ob.g > 0.5) ? 0.18 : 1.0;

		if (capacity > sed) {
			float diff = capacity - sed;
			// Erode loose gravel first; clay resists ~3.5x harder (great for sealing dams!)
			if (gravel > 0.001) {
				float dg = min(gravel, diff * u.erode_gravel * armor * u.dt);
				gravel -= dg;
				sed += dg;
			} else if (clay > 0.001) {
				float dc = min(clay, diff * u.erode_clay * armor * u.dt);
				clay -= dc;
				sed += dc;
			}
		} else {
			// Deposit in calm pools behind dams!
			float dep = min(sed, (sed - capacity) * u.deposit_rate * u.dt);
			gravel += dep;
			sed -= dep;
		}
	} else if (depth <= 0.004 && sed > 0.0) {
		float dep = sed * min(1.0, 2.0 * u.dt);
		gravel += dep;
		sed -= dep;
	}

	// Thermal slumping (angle of repose for gravel ~34 deg, clay ~54 deg)
	if (interior && ob.g < 0.5) {
		float total_loose = gravel + clay;
		float clay_frac = (total_loose > 1e-4) ? (clay / total_loose) : 0.0;
		float talus = mix(0.68, 1.35, clay_frac) * u.cell_size;

		ivec2 offs[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
		float delta_loose = 0.0;
		for (int i = 0; i < 4; i++) {
			ivec2 n_id = id + offs[i];
			vec4 n_st = load_st(n_id, gw, gh);
			vec4 n_ob = imageLoad(obstacle_in, n_id);
			float n_ground = n_st.r + n_st.g + n_st.b;
			// Stones act as retaining walls preventing gravel from slumping through them!
			float n_wall = max(n_ground, n_ob.r);
			float dh = ground - n_wall;
			if (dh > talus && total_loose > 0.001) {
				delta_loose -= (dh - talus) * 0.14;
			}
			// Receive slump from higher neighbors without stones
			float n_loose = n_st.g + n_st.b;
			if (n_ob.g < 0.5 && n_loose > 0.001) {
				float n_clay_f = n_st.b / n_loose;
				float n_talus = mix(0.68, 1.35, n_clay_f) * u.cell_size;
				float dh_in = n_ground - ground;
				if (dh_in > n_talus) {
					delta_loose += min(n_loose, (dh_in - n_talus) * 0.14);
				}
			}
		}

		float slump_step = clamp(delta_loose * u.slump_rate * u.dt, -total_loose * 0.5, 0.06);
		if (slump_step < 0.0) {
			float rem = -slump_step;
			float rg = min(gravel, rem);
			gravel -= rg;
			clay = max(0.0, clay - (rem - rg));
		} else if (slump_step > 0.0) {
			gravel += slump_step * (1.0 - clay_frac * 0.5);
			clay += slump_step * (clay_frac * 0.5);
		}
	}

	gravel = max(0.0, gravel);
	clay = max(0.0, clay);
	sed = clamp(sed, 0.0, 0.5);

	imageStore(state_out, id, vec4(bedrock, gravel, clay, depth));
	imageStore(flow_out, id, vec4(vel.x, vel.y, sed, fl.a));
}

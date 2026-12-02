#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D flux1_in;
layout(set = 0, binding = 2, rgba32f) uniform readonly image2D flux2_in;
layout(set = 0, binding = 3, rgba32f) uniform readonly image2D flow_in;
layout(set = 0, binding = 4, rgba32f) uniform readonly image2D obstacle_in;
layout(set = 0, binding = 5, rgba32f) uniform writeonly image2D state_out;
layout(set = 0, binding = 6, rgba32f) uniform writeonly image2D flow_out;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float cell_size;
	float dt;
	float inflow_rate;
	float storm_factor;
	float source_cx;
	float source_rad;
} u;

vec4 load_f1(ivec2 p, int gw, int gh) {
	if (p.x < 0 || p.y < 0 || p.x >= gw || p.y >= gh) {
		return vec4(0.0);
	}
	return imageLoad(flux1_in, p);
}

vec4 load_f2(ivec2 p, int gw, int gh) {
	if (p.x < 0 || p.y < 0 || p.x >= gw || p.y >= gh) {
		return vec4(0.0);
	}
	return imageLoad(flux2_in, p);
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
	vec4 f1 = imageLoad(flux1_in, id);
	vec4 f2 = imageLoad(flux2_in, id);

	// Incoming cardinal fluxes
	float inL = load_f1(id + ivec2(-1, 0), gw, gh).y;
	float inR = load_f1(id + ivec2(1, 0), gw, gh).x;
	float inU = load_f1(id + ivec2(0, -1), gw, gh).w;
	float inD = load_f1(id + ivec2(0, 1), gw, gh).z;

	// Incoming diagonal fluxes
	float inUL = load_f2(id + ivec2(-1, -1), gw, gh).w;
	float inUR = load_f2(id + ivec2(1, -1), gw, gh).z;
	float inDL = load_f2(id + ivec2(-1, 1), gw, gh).y;
	float inDR = load_f2(id + ivec2(1, 1), gw, gh).x;

	float total_in = inL + inR + inU + inD + inUL + inUR + inDL + inDR;
	float total_out = f1.x + f1.y + f1.z + f1.w + f2.x + f2.y + f2.z + f2.w;

	float d_old = st.a;
	float d_new = max(0.0, d_old + (total_in - total_out) * u.dt);

	// Upstream Cévennes mountain spring / cascade inflow (z cells 4..18)
	float wx = (float(id.x) + 0.5) * u.cell_size;
	float wz = (float(id.y) + 0.5) * u.cell_size;
	float dx_src = (wx - u.source_cx) / max(u.source_rad, 0.5);
	float dz_src = (wz - 2.0) / 1.4;
	float r2 = dx_src * dx_src + dz_src * dz_src;
	if (r2 < 1.0) {
		float falloff = (1.0 - r2);
		float rate = u.inflow_rate * mix(1.0, 2.75, clamp(u.storm_factor, 0.0, 1.0));
		d_new += falloff * rate * u.dt;
	}

	// Light summer rain across whole basin during storm mode
	if (u.storm_factor > 0.05 && id.y > 4 && id.y < gh - 8) {
		d_new += u.storm_factor * 0.008 * u.dt;
	}

	// Open downstream outflow sink (past bridge at z >= 50.4 m)
	if (id.y >= gh - 6) {
		float drain = smoothstep(float(gh - 6), float(gh - 1), float(id.y));
		d_new *= max(0.0, 1.0 - drain * 12.0 * u.dt);
	}
	// Very gentle evaporation on razor-thin stray films so dry gravel stays crisp
	if (d_new < 0.0025) {
		d_new = max(0.0, d_new - 0.003 * u.dt);
	}
	// Clamp extreme spikes
	d_new = min(d_new, 3.5);

	// Compute physical horizontal velocity (m/s) from net directional pipe flux
	float qx = 0.5 * ((inL - f1.x) + (f1.y - inR) + 0.707 * ((inUL - f2.x) + (inDL - f2.z) + (f2.y - inUR) + (f2.w - inDR)));
	float qz = 0.5 * ((inU - f1.z) + (f1.w - inD) + 0.707 * ((inUL - f2.x) + (inUR - f2.y) + (f2.z - inDL) + (f2.w - inDR)));

	float d_avg = 0.5 * (d_old + d_new);
	vec2 vel = vec2(0.0);
	if (d_avg > 0.004) {
		float denom = max(d_avg, 0.025);
		vel = vec2(qx, qz) * u.cell_size / denom;
		float spd_raw = length(vel);
		if (spd_raw > 5.5) {
			vel *= 5.5 / spd_raw;
		}
	}
	// Smooth velocity slightly to reduce checkerboarding
	vel = mix(fl.rg, vel, 0.45);
	float spd = length(vel);

	// Stylized whitewater foam generation (rapids, steep drops, stone crests, spring head)
	float g_here = st.r + st.g + st.b;
	float s_here = max(g_here, ob.r);
	vec4 st_d = imageLoad(state_in, clamp(id + ivec2(0, 1), ivec2(0), ivec2(gw - 1, gh - 1)));
	vec4 ob_d = imageLoad(obstacle_in, clamp(id + ivec2(0, 1), ivec2(0), ivec2(gw - 1, gh - 1)));
	float s_down = max(st_d.r + st_d.g + st_d.b, ob_d.r);
	float drop_slope = max(0.0, (s_here - s_down) / u.cell_size);

	float foam_gen = 0.0;
	if (d_new > 0.008) {
		// Fast rapids foam
		foam_gen += smoothstep(0.65, 2.2, spd) * 1.45;
		// Water spilling over riffle ledges or stone dam crests
		foam_gen += smoothstep(0.18, 0.65, drop_slope) * smoothstep(0.15, 0.7, spd) * 2.2;
		// Extra churn directly over submerged stones
		if (ob.g > 0.5 && ob.r > g_here) {
			foam_gen += smoothstep(0.25, 1.1, spd) * 1.3;
		}
		// Spring splash foam at headwaters
		if (r2 < 1.1) {
			foam_gen += (1.0 - min(r2, 1.0)) * 2.0;
		}
	}

	// Advect previous foam gently downstream for frothy whitewater trails!
	vec2 prev_pos = vec2(id) - vel * (u.dt / u.cell_size) * 1.2;
	ivec2 adv_id = clamp(ivec2(round(prev_pos)), ivec2(0), ivec2(gw - 1, gh - 1));
	float prev_foam = mix(fl.a, imageLoad(flow_in, adv_id).a, 0.55);

	float foam = prev_foam * exp(-1.65 * u.dt) + foam_gen * u.dt;
	if (d_new < 0.005) {
		foam *= exp(-8.0 * u.dt);
	}
	foam = clamp(foam, 0.0, 1.35);

	st.a = d_new;
	imageStore(state_out, id, st);
	imageStore(flow_out, id, vec4(vel.x, vel.y, fl.b, foam));
}

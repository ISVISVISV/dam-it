shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_height : filter_linear, repeat_disable;
uniform sampler2D disp_flow : filter_linear, repeat_disable;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_linear_mipmap;

uniform float world_size = 51.2;
uniform float grid_size = 512.0;
uniform float storm_amount : hint_range(0.0, 1.0) = 0.0;

uniform vec3 shallow_tint : source_color = vec3(0.56, 0.86, 0.80);
uniform vec3 deep_tint : source_color = vec3(0.07, 0.34, 0.38);
uniform vec3 sky_reflect_day : source_color = vec3(0.62, 0.84, 0.98);
uniform vec3 sky_reflect_storm : source_color = vec3(0.36, 0.43, 0.50);

varying vec3 v_world_pos;
varying vec2 v_sim_uv;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.5);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash21(i), hash21(i + vec2(1.0, 0.0)), u.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), u.x),
		u.y
	);
}

// Dual-phase flow-advected wave height so ripples stream smoothly along current
float flow_wave(vec2 wp, vec2 vel, float t) {
	float speed = length(vel);
	vec2 dir_v = (speed > 0.04) ? vel : vec2(0.0, 0.25);
	float p0 = fract(t * 0.42);
	float p1 = fract(t * 0.42 + 0.5);
	float blend = abs(2.0 * p0 - 1.0);

	vec2 uv0 = wp * 2.2 - dir_v * p0 * 1.65;
	vec2 uv1 = wp * 2.2 - dir_v * p1 * 1.65 + vec2(7.3, 4.1);

	float n0 = vnoise(uv0) * 0.65 + vnoise(uv0 * 2.3 + vec2(0.0, -t * 1.4)) * 0.35;
	float n1 = vnoise(uv1) * 0.65 + vnoise(uv1 * 2.3 + vec2(0.0, -t * 1.4)) * 0.35;
	return mix(n0, n1, blend);
}

// Crisp animated sunlit water caustics
float caustics_pattern(vec2 p, float t) {
	float a = sin(p.x * 3.1 + t * 2.1 + cos(p.y * 2.7 - t * 1.6));
	float b = sin(p.y * 3.4 - t * 1.9 + cos(p.x * 2.9 + t * 1.4));
	float c = abs(a + b);
	return pow(clamp(1.0 - c * 0.55, 0.0, 1.0), 3.0);
}

void vertex() {
	vec2 sim_uv = clamp(VERTEX.xz / world_size, vec2(0.0), vec2(1.0));
	vec4 dh = textureLod(disp_height, sim_uv, 0.0);
	float wy = dh.g;
	float depth = dh.b;

	// Subtle live surface ripple displacement in fast water
	vec4 fl = textureLod(disp_flow, sim_uv, 0.0);
	float ripple = sin(VERTEX.x * 5.2 + VERTEX.z * 4.4 - TIME * 4.5) * 0.008 * clamp(fl.b, 0.0, 1.5);
	VERTEX.y = wy + ripple * smoothstep(0.01, 0.06, depth);

	float du = 1.0 / grid_size;
	float step_m = world_size / grid_size;
	float wL = textureLod(disp_height, clamp(sim_uv - vec2(du, 0.0), vec2(0.0), vec2(1.0)), 0.0).g;
	float wR = textureLod(disp_height, clamp(sim_uv + vec2(du, 0.0), vec2(0.0), vec2(1.0)), 0.0).g;
	float wU = textureLod(disp_height, clamp(sim_uv - vec2(0.0, du), vec2(0.0), vec2(1.0)), 0.0).g;
	float wD = textureLod(disp_height, clamp(sim_uv + vec2(0.0, du), vec2(0.0), vec2(1.0)), 0.0).g;

	NORMAL = normalize(vec3(wL - wR, 2.0 * step_m, wU - wD));
	v_sim_uv = sim_uv;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 dh = texture(disp_height, v_sim_uv);
	vec4 fl = texture(disp_flow, v_sim_uv);
	float depth = dh.b;
	vec2 vel = fl.rg;
	float speed = fl.b;
	float sim_foam = fl.a;

	// Clean dry discard so banks & dry stone tops are razor-crisp
	if (depth < 0.002) {
		discard;
	}

	vec2 wp = v_world_pos.xz;
	// Perturbed micro-normal from flow-advected ripples
	float eps = 0.06;
	float h0 = flow_wave(wp, vel, TIME);
	float hx = flow_wave(wp + vec2(eps, 0.0), vel, TIME);
	float hz = flow_wave(wp + vec2(0.0, eps), vel, TIME);
	float wave_amp = mix(0.08, 0.24, clamp(speed * 0.65, 0.0, 1.0));
	vec3 ripple_n = normalize(vec3((h0 - hx) * wave_amp / eps, 1.0, (h0 - hz) * wave_amp / eps));

	vec3 view_n = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(ripple_n, 0.0)).xyz, 0.55));
	NORMAL = view_n;

	// Screen-space refraction + real depth thickness
	vec2 refract_off = ripple_n.xz * clamp(depth * 0.055, 0.002, 0.022);
	vec2 ref_uv = clamp(SCREEN_UV + refract_off, vec2(0.002), vec2(0.998));
	vec3 bg_col = texture(screen_tex, ref_uv).rgb;

	float raw_d = texture(depth_tex, SCREEN_UV).r;
	vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, raw_d, 1.0);
	vec4 bg_view = INV_PROJECTION_MATRIX * ndc;
	bg_view.xyz /= (abs(bg_view.w) > 1e-6 ? bg_view.w : 1.0);
	float view_thick = max(0.0, (-bg_view.z) - (-VERTEX.z));
	float eff_depth = max(depth, min(view_thick, depth * 1.8));

	// Crystal-clear shallow Provençal brook -> luminous emerald-turquoise pools!
	float absorb = 1.0 - exp(-eff_depth * 3.2);
	vec3 water_tint = mix(shallow_tint, deep_tint, smoothstep(0.04, 0.68, eff_depth));
	// Slightly murkier teal-slate during a summer flash flood
	water_tint = mix(water_tint, vec3(0.24, 0.34, 0.32), storm_amount * 0.42);

	// Sunlit underwater caustics shimmering on the gravel bed
	float caust = caustics_pattern(wp * 2.1 - vel * TIME * 0.35, TIME);
	float caust_vis = smoothstep(0.015, 0.12, eff_depth) * exp(-eff_depth * 1.8) * (1.0 - storm_amount * 0.75);
	vec3 refracted = bg_col * mix(vec3(1.0), water_tint * 1.18, clamp(absorb * 0.85, 0.0, 0.92));
	refracted += vec3(0.96, 0.98, 0.82) * caust * caust_vis * 0.34;
	// Deep pool tint floor
	vec3 col = mix(refracted, water_tint * 0.92, clamp(absorb * 0.58, 0.0, 0.78));

	// Fresnel Provençal sky reflection
	float ndv = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(1.0 - ndv, 3.6);
	vec3 sky_col = mix(sky_reflect_day, sky_reflect_storm, storm_amount);
	col = mix(col, sky_col, clamp(fresnel * 0.62, 0.0, 0.68));

	// Crisp stylized painterly whitewater foam (rapids, over dam crests, shoreline edge)
	float foam_noise = flow_wave(wp * 1.9 + vec2(3.2, 1.7), vel * 1.2, TIME * 1.35);
	float rapid_foam = smoothstep(0.22, 0.72, sim_foam * 0.85 + foam_noise * 0.42 - 0.12);
	float edge_foam = smoothstep(0.045, 0.008, eff_depth) * smoothstep(0.45, 0.72, foam_noise) * smoothstep(0.15, 0.7, speed);
	float foam = clamp(max(rapid_foam, edge_foam * 0.85), 0.0, 1.0);
	// Stylized painterly crispness
	foam = smoothstep(0.18, 0.58, foam);
	vec3 foam_col = mix(vec3(0.98, 0.98, 0.95), vec3(0.84, 0.88, 0.90), storm_amount * 0.5);
	col = mix(col, foam_col, foam * 0.90);

	// Soft sunlit sparkles on rippling fast water
	float sparkle = pow(clamp(h0 * (1.0 - foam), 0.0, 1.0), 10.0) * smoothstep(0.3, 1.4, speed) * (1.0 - storm_amount * 0.85);
	col += vec3(1.0, 0.97, 0.86) * sparkle * 0.85;

	float edge_alpha = smoothstep(0.002, 0.018, depth);
	ALBEDO = col;
	ALPHA = clamp(max(edge_alpha, foam * 0.95), 0.0, 1.0);
	ROUGHNESS = mix(0.06, 0.52, foam);
	METALLIC = 0.0;
	SPECULAR = mix(0.88, 0.25, foam);
}

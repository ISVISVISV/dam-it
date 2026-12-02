shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_height : filter_linear, repeat_disable;
uniform sampler2D disp_flow : filter_linear, repeat_disable;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_linear_mipmap;

uniform float world_size = 51.2;
uniform float grid_size = 512.0;
uniform float storm_amount : hint_range(0.0, 1.0) = 0.0;

uniform vec3 shallow_tint : source_color = vec3(0.42, 0.76, 0.66);
uniform vec3 deep_tint : source_color = vec3(0.03, 0.23, 0.25);
uniform vec3 sky_reflect_day : source_color = vec3(0.38, 0.66, 0.90);
uniform vec3 sky_reflect_storm : source_color = vec3(0.26, 0.33, 0.40);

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

// Energetic dual-phase flow-advected mountain-brook chop & directional ripples
float flow_wave(vec2 wp, vec2 vel, float t) {
	float speed = length(vel);
	vec2 dir_v = (speed > 0.05) ? vel : vec2(0.0, 0.35);
	float p0 = fract(t * 0.68);
	float p1 = fract(t * 0.68 + 0.5);
	float blend = abs(2.0 * p0 - 1.0);

	vec2 uv0 = wp * 2.8 - dir_v * p0 * 2.2;
	vec2 uv1 = wp * 2.8 - dir_v * p1 * 2.2 + vec2(7.3, 4.1);

	float n0 = vnoise(uv0) * 0.55 + vnoise(uv0 * 2.6 + vec2(0.0, -t * 2.6)) * 0.30 + vnoise(uv0 * 5.2 + vec2(t * 1.4, -t * 3.1)) * 0.15;
	float n1 = vnoise(uv1) * 0.55 + vnoise(uv1 * 2.6 + vec2(0.0, -t * 2.6)) * 0.30 + vnoise(uv1 * 5.2 + vec2(t * 1.4, -t * 3.1)) * 0.15;
	return mix(n0, n1, blend);
}

// Crisp animated sunlit water caustics
float caustics_pattern(vec2 p, float t) {
	float a = sin(p.x * 3.4 + t * 2.6 + cos(p.y * 2.9 - t * 2.0));
	float b = sin(p.y * 3.7 - t * 2.4 + cos(p.x * 3.1 + t * 1.8));
	float c = abs(a + b);
	return pow(clamp(1.0 - c * 0.55, 0.0, 1.0), 3.2);
}

void vertex() {
	vec2 sim_uv = clamp(VERTEX.xz / world_size, vec2(0.0), vec2(1.0));
	vec4 dh = textureLod(disp_height, sim_uv, 0.0);
	float wy = dh.g;
	float depth = dh.b;

	// Live lively surface wave displacement driven by local flow velocity
	vec4 fl = textureLod(disp_flow, sim_uv, 0.0);
	float spd = fl.b;
	float w1 = sin(VERTEX.x * 5.6 + VERTEX.z * 5.0 - TIME * 6.5) * cos(VERTEX.x * 3.1 - VERTEX.z * 4.2 + TIME * 4.2);
	float w2 = sin(VERTEX.z * 9.5 - TIME * 9.0 + VERTEX.x * 2.4) * 0.5;
	float chop = (w1 + w2) * 0.015 * clamp(spd * 0.85 + 0.18, 0.0, 2.2);
	VERTEX.y = wy + chop * smoothstep(0.012, 0.065, depth);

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

	if (depth < 0.003) {
		discard;
	}

	vec2 wp = v_world_pos.xz;
	// Strong crisp flow-advected wave normals so the water visibly races & shimmers!
	float eps = 0.05;
	float h0 = flow_wave(wp, vel, TIME);
	float hx = flow_wave(wp + vec2(eps, 0.0), vel, TIME);
	float hz = flow_wave(wp + vec2(0.0, eps), vel, TIME);
	float wave_amp = mix(0.14, 0.42, clamp(speed * 0.55, 0.0, 1.0));
	vec3 ripple_n = normalize(vec3((h0 - hx) * wave_amp / eps, 1.0, (h0 - hz) * wave_amp / eps));

	vec3 view_n = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(ripple_n, 0.0)).xyz, 0.72));
	NORMAL = view_n;

	// Screen-space refraction showing sunlit pebbles clearly in shallow water
	vec2 refract_off = ripple_n.xz * clamp(depth * 0.065, 0.003, 0.028);
	vec2 ref_uv = clamp(SCREEN_UV + refract_off, vec2(0.002), vec2(0.998));
	vec3 bg_col = texture(screen_tex, ref_uv).rgb;

	float raw_d = texture(depth_tex, SCREEN_UV).r;
	vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, raw_d, 1.0);
	vec4 bg_view = INV_PROJECTION_MATRIX * ndc;
	bg_view.xyz /= (abs(bg_view.w) > 1e-6 ? bg_view.w : 1.0);
	float view_thick = max(0.0, (-bg_view.z) - (-VERTEX.z));
	float eff_depth = max(depth, min(view_thick, depth * 1.6));

	// Crystal-clear shallow brook -> rich Cévennes emerald-teal deep pools
	float absorb = 1.0 - exp(-eff_depth * 4.2);
	vec3 water_tint = mix(shallow_tint, deep_tint, smoothstep(0.05, 0.55, eff_depth));
	water_tint = mix(water_tint, vec3(0.16, 0.25, 0.24), storm_amount * 0.45);

	// Sunlit underwater caustics racing along the gravel bed
	float caust = caustics_pattern(wp * 2.3 - vel * TIME * 0.48, TIME);
	float caust_vis = smoothstep(0.015, 0.10, eff_depth) * exp(-eff_depth * 2.1) * (1.0 - storm_amount * 0.75);
	vec3 refracted = bg_col * mix(vec3(1.0), water_tint * 1.12, clamp(absorb * 0.88, 0.0, 0.94));
	refracted += vec3(1.0, 0.96, 0.74) * caust * caust_vis * 0.42;
	vec3 col = mix(refracted, water_tint * 0.82, clamp(absorb * 0.62, 0.0, 0.82));

	// Crisp Fresnel sky reflection
	float ndv = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(1.0 - ndv, 3.8);
	vec3 sky_col = mix(sky_reflect_day, sky_reflect_storm, storm_amount);
	col = mix(col, sky_col, clamp(fresnel * 0.55, 0.0, 0.60));

	// Lacy, frothy painterly whitewater foam ribbons (rapids, stone wakes, dam crests)
	float foam_tex = flow_wave(wp * 2.4 + vec2(3.2, 1.7), vel * 1.35, TIME * 1.55);
	float rapid_foam = smoothstep(0.28, 0.76, sim_foam * 0.92 + foam_tex * 0.44 - 0.16);
	float edge_foam = smoothstep(0.038, 0.008, eff_depth) * smoothstep(0.48, 0.75, foam_tex) * smoothstep(0.25, 0.95, speed);
	float foam = clamp(max(rapid_foam, edge_foam * 0.82), 0.0, 1.0);
	foam = smoothstep(0.20, 0.60, foam);
	vec3 foam_col = mix(vec3(0.98, 0.97, 0.92), vec3(0.78, 0.83, 0.86), storm_amount * 0.5);
	col = mix(col, foam_col, foam * 0.92);

	// Golden sunlit glints on rippling rapids
	float sparkle = pow(clamp(h0 * (1.0 - foam), 0.0, 1.0), 8.0) * smoothstep(0.20, 1.2, speed) * (1.0 - storm_amount * 0.85);
	col += vec3(1.0, 0.95, 0.78) * sparkle * 1.25;

	float edge_alpha = smoothstep(0.003, 0.020, depth);
	ALBEDO = col;
	ALPHA = clamp(max(edge_alpha, foam * 0.95), 0.0, 1.0);
	ROUGHNESS = mix(0.04, 0.48, foam);
	METALLIC = 0.0;
	SPECULAR = mix(0.92, 0.25, foam);
}

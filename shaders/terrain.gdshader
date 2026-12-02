shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_height : filter_linear, repeat_disable;
uniform sampler2D disp_flow : filter_linear, repeat_disable;
uniform float world_size = 51.2;
uniform float grid_size = 512.0;

uniform vec3 brush_pos = vec3(-100.0, 0.0, -100.0);
uniform float brush_radius = 0.8;
uniform int brush_mode = 0; // 0 = off, 1 = gravel, 2 = clay, 3 = stone landing

varying vec3 v_world_pos;
varying vec2 v_sim_uv;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.12);
	return fract(p.x * p.y);
}

vec2 hash22(vec2 p) {
	float n = sin(dot(p, vec2(41.0, 289.0)));
	return fract(vec2(262144.0, 32768.0) * n);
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

// Organic rounded river pebbles (domain-warped, zero tile/grout look)
vec2 organic_pebbles(vec2 p) {
	vec2 n = floor(p);
	vec2 f = fract(p);
	float md = 8.0;
	float cid = 0.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g) * 0.78 + 0.11;
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < md) {
				md = d;
				cid = hash21(n + g);
			}
		}
	}
	return vec2(sqrt(md), cid);
}

void vertex() {
	vec2 sim_uv = clamp(VERTEX.xz / world_size, vec2(0.0), vec2(1.0));
	float h = textureLod(disp_height, sim_uv, 0.0).r;
	VERTEX.y = h;

	float du = 1.0 / grid_size;
	float step_m = world_size / grid_size;
	float hL = textureLod(disp_height, clamp(sim_uv - vec2(du, 0.0), vec2(0.0), vec2(1.0)), 0.0).r;
	float hR = textureLod(disp_height, clamp(sim_uv + vec2(du, 0.0), vec2(0.0), vec2(1.0)), 0.0).r;
	float hU = textureLod(disp_height, clamp(sim_uv - vec2(0.0, du), vec2(0.0), vec2(1.0)), 0.0).r;
	float hD = textureLod(disp_height, clamp(sim_uv + vec2(0.0, du), vec2(0.0), vec2(1.0)), 0.0).r;

	NORMAL = normalize(vec3(hL - hR, 2.0 * step_m, hU - hD));
	v_sim_uv = sim_uv;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 dh = texture(disp_height, v_sim_uv);
	float ground_h = dh.r;
	float water_y = dh.g;
	float depth = dh.b;
	float mat_tag = dh.a;

	float du = 1.0 / grid_size;
	float step_m = world_size / grid_size;
	float hL = texture(disp_height, clamp(v_sim_uv - vec2(du, 0.0), vec2(0.0), vec2(1.0))).r;
	float hR = texture(disp_height, clamp(v_sim_uv + vec2(du, 0.0), vec2(0.0), vec2(1.0))).r;
	float hU = texture(disp_height, clamp(v_sim_uv - vec2(0.0, du), vec2(0.0), vec2(1.0))).r;
	float hD = texture(disp_height, clamp(v_sim_uv + vec2(0.0, du), vec2(0.0), vec2(1.0))).r;
	vec3 world_n = normalize(vec3(hL - hR, 2.0 * step_m, hU - hD));
	float slope = 1.0 - clamp(world_n.y, 0.0, 1.0);

	vec2 wp = v_world_pos.xz;
	float macro = vnoise(wp * 0.22);
	float brush = vnoise(wp * 1.45 + vec2(macro * 1.8, -macro * 1.2));
	float fine = vnoise(wp * 8.5);
	vec2 warp = vec2(vnoise(wp * 2.2), vnoise(wp * 2.2 + vec2(9.4, 3.7))) * 0.28;

	// 1) Rich warm Provençal limestone bedrock (golden-ochre strata + cool shaded rock)
	float strata = sin(ground_h * 8.5 + macro * 3.2) * 0.5 + 0.5;
	vec3 rock_light = vec3(0.68, 0.59, 0.46);
	vec3 rock_warm = vec3(0.52, 0.43, 0.33);
	vec3 rock_cool = vec3(0.36, 0.36, 0.38);
	vec3 bedrock_col = mix(rock_warm, rock_light, smoothstep(0.18, 0.85, strata * 0.6 + brush * 0.4));
	bedrock_col = mix(bedrock_col, rock_cool, smoothstep(0.28, 0.72, slope) * 0.55);

	// 2) Organic warm river gravel & pebbles embedded in golden river sand (no cobblestone tile lines!)
	vec2 peb_big = organic_pebbles(wp * 4.8 + warp);
	vec2 peb_sm = organic_pebbles(wp * 11.5 - warp * 1.4 + vec2(4.1, 7.3));
	vec3 sand_base = mix(vec3(0.54, 0.44, 0.33), vec3(0.65, 0.54, 0.40), brush);

	vec3 peb_col;
	if (peb_big.y < 0.28) {
		peb_col = vec3(0.67, 0.59, 0.47); // warm limestone pebble
	} else if (peb_big.y < 0.58) {
		peb_col = vec3(0.52, 0.42, 0.32); // warm river ochre
	} else if (peb_big.y < 0.84) {
		peb_col = vec3(0.39, 0.42, 0.45); // cool Cévennes slate
	} else {
		peb_col = vec3(0.62, 0.41, 0.29); // sun-baked terracotta
	}
	float dome_big = smoothstep(0.54, 0.16, peb_big.x);
	float dome_sm = smoothstep(0.50, 0.18, peb_sm.x);
	vec3 gravel_col = mix(sand_base, peb_col * mix(0.84, 1.12, dome_big), dome_big * 0.78);
	gravel_col = mix(gravel_col, sand_base * 0.82, (1.0 - dome_big) * (1.0 - dome_sm) * 0.35);
	gravel_col *= mix(0.92, 1.07, fine);

	// 3) Rich earthy Provençal terracotta-ochre river clay
	vec3 clay_a = vec3(0.49, 0.25, 0.14);
	vec3 clay_b = vec3(0.63, 0.36, 0.21);
	vec3 clay_col = mix(clay_a, clay_b, smoothstep(0.22, 0.82, brush * 0.72 + fine * 0.28));

	float w_gravel = smoothstep(0.06, 0.40, mat_tag);
	float w_clay = smoothstep(0.50, 0.90, mat_tag);
	vec3 col = mix(bedrock_col, gravel_col, w_gravel);
	col = mix(col, clay_col, w_clay);

	// Live wetness + capillary shoreline darkening
	float neigh_w_y = (depth > 0.003) ? water_y : -100.0;
	vec2 cap_off = vec2(2.5 / grid_size, 0.0);
	vec4 dL = texture(disp_height, clamp(v_sim_uv - cap_off.xy, vec2(0.0), vec2(1.0)));
	vec4 dR = texture(disp_height, clamp(v_sim_uv + cap_off.xy, vec2(0.0), vec2(1.0)));
	vec4 dU = texture(disp_height, clamp(v_sim_uv - cap_off.yx, vec2(0.0), vec2(1.0)));
	vec4 dD = texture(disp_height, clamp(v_sim_uv + cap_off.yx, vec2(0.0), vec2(1.0)));
	if (dL.b > 0.004) neigh_w_y = max(neigh_w_y, dL.g);
	if (dR.b > 0.004) neigh_w_y = max(neigh_w_y, dR.g);
	if (dU.b > 0.004) neigh_w_y = max(neigh_w_y, dU.g);
	if (dD.b > 0.004) neigh_w_y = max(neigh_w_y, dD.g);

	float cap_wet = smoothstep(0.11, -0.01, ground_h - neigh_w_y);
	float wet = clamp(max(smoothstep(0.001, 0.015, depth), cap_wet), 0.0, 1.0);

	// 4) Deep sunlit Mediterranean olive-green & golden grass on dry upper banks
	float bank_slope_ok = smoothstep(0.46, 0.14, slope);
	float creek_base = mix(5.55, 1.35, v_sim_uv.y);
	float bank_elev = ground_h - creek_base;
	float grass_mask = smoothstep(0.78, 1.48, bank_elev) * bank_slope_ok * (1.0 - wet) * (1.0 - w_clay * 0.85);
	vec3 grass_deep = vec3(0.20, 0.34, 0.13);
	vec3 grass_warm = vec3(0.42, 0.49, 0.18);
	vec3 grass_col = mix(grass_deep, grass_warm, smoothstep(0.22, 0.82, macro * 0.58 + brush * 0.42));
	float lav_noise = vnoise(wp * 0.55 + vec2(9.2, 3.1));
	float lav_mask = smoothstep(0.75, 0.88, lav_noise) * smoothstep(1.4, 2.3, bank_elev) * grass_mask;
	grass_col = mix(grass_col, vec3(0.42, 0.31, 0.58), lav_mask * 0.65);

	col = mix(col, grass_col, grass_mask * 0.94);

	// Rich glossy wet darkening (strong visual contrast between wet creek bed and dry sunlit stone!)
	vec3 wet_tint = col * vec3(0.38, 0.41, 0.42);
	col = mix(col, wet_tint, wet * 0.90);

	float rough = mix(0.88, 0.74, w_clay);
	rough = mix(rough, 0.94, grass_mask);
	rough = mix(rough, 0.12, wet);

	// Subtle stylized tool ring directly projected on terrain
	if (brush_mode > 0) {
		float bdist = length(wp - brush_pos.xz);
		float ring = smoothstep(0.055, 0.014, abs(bdist - brush_radius));
		float inner = smoothstep(brush_radius, 0.0, bdist) * 0.12;
		vec3 ring_col = (brush_mode == 1) ? vec3(0.98, 0.88, 0.60)
			: (brush_mode == 2) ? vec3(0.94, 0.46, 0.24)
			: vec3(0.74, 0.95, 0.96);
		col = mix(col, ring_col, clamp(ring * 0.82 + inner, 0.0, 0.9));
	}

	ALBEDO = col;
	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = mix(0.32, 0.80, wet);
}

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

// Stylized rounded river pebble Voronoi pattern (returns vec2(edge_dist, cell_id))
vec2 pebble_voronoi(vec2 p) {
	vec2 n = floor(p);
	vec2 f = fract(p);
	float md = 8.0;
	float md2 = 8.0;
	float cid = 0.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g) * 0.72 + 0.14;
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < md) {
				md2 = md;
				md = d;
				cid = hash21(n + g);
			} else if (d < md2) {
				md2 = d;
			}
		}
	}
	return vec2(sqrt(md2) - sqrt(md), cid);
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

	// Recompute crisp fragment-level slope normal from disp_height
	float du = 1.0 / grid_size;
	float step_m = world_size / grid_size;
	float hL = texture(disp_height, clamp(v_sim_uv - vec2(du, 0.0), vec2(0.0), vec2(1.0))).r;
	float hR = texture(disp_height, clamp(v_sim_uv + vec2(du, 0.0), vec2(0.0), vec2(1.0))).r;
	float hU = texture(disp_height, clamp(v_sim_uv - vec2(0.0, du), vec2(0.0), vec2(1.0))).r;
	float hD = texture(disp_height, clamp(v_sim_uv + vec2(0.0, du), vec2(0.0), vec2(1.0))).r;
	vec3 world_n = normalize(vec3(hL - hR, 2.0 * step_m, hU - hD));
	float slope = 1.0 - clamp(world_n.y, 0.0, 1.0);

	// Painterly brushwork base noise
	vec2 wp = v_world_pos.xz;
	float macro = vnoise(wp * 0.24);
	float brush = vnoise(wp * 1.85 + vec2(macro * 1.4, -macro * 0.9));
	float fine = vnoise(wp * 7.5);

	// 1) Sun-bleached Provençal limestone bedrock (warm cream strata + cool shadow crevices)
	float strata = sin(ground_h * 9.5 + macro * 3.0) * 0.5 + 0.5;
	vec3 rock_light = vec3(0.79, 0.74, 0.64);
	vec3 rock_warm = vec3(0.68, 0.60, 0.50);
	vec3 rock_cool = vec3(0.50, 0.49, 0.48);
	vec3 bedrock_col = mix(rock_warm, rock_light, smoothstep(0.2, 0.85, strata * 0.65 + brush * 0.35));
	bedrock_col = mix(bedrock_col, rock_cool, smoothstep(0.35, 0.8, slope) * 0.45);

	// 2) Stylized Provençal river gravel & rounded pebbles
	vec2 peb1 = pebble_voronoi(wp * 5.8);
	vec2 peb2 = pebble_voronoi(wp * 12.5 + vec2(4.1, 7.3));
	float peb_id = peb1.y;
	vec3 peb_palette;
	if (peb_id < 0.30) {
		peb_palette = vec3(0.76, 0.71, 0.61); // pale limestone pebble
	} else if (peb_id < 0.62) {
		peb_palette = vec3(0.63, 0.56, 0.47); // warm river ochre
	} else if (peb_id < 0.86) {
		peb_palette = vec3(0.52, 0.54, 0.56); // cool Cévennes slate
	} else {
		peb_palette = vec3(0.71, 0.55, 0.43); // sun-baked terracotta pebble
	}
	float peb_grout = smoothstep(0.02, 0.14, peb1.x);
	vec3 gravel_col = mix(vec3(0.42, 0.38, 0.33), peb_palette, peb_grout);
	gravel_col *= mix(0.90, 1.07, smoothstep(0.05, 0.25, peb2.x));
	gravel_col *= mix(0.92, 1.06, brush);

	// 3) Smooth Provençal ochre-terracotta river clay (clearly distinct when sealing dams!)
	vec3 clay_a = vec3(0.66, 0.42, 0.27);
	vec3 clay_b = vec3(0.76, 0.54, 0.35);
	vec3 clay_col = mix(clay_a, clay_b, smoothstep(0.25, 0.8, brush * 0.7 + fine * 0.3));

	// Blend Bedrock -> Gravel -> Clay from mat_tag
	float w_gravel = smoothstep(0.06, 0.40, mat_tag);
	float w_clay = smoothstep(0.50, 0.90, mat_tag);
	vec3 col = mix(bedrock_col, gravel_col, w_gravel);
	col = mix(col, clay_col, w_clay);

	// Live wetness + capillary shoreline darkening (check adjacent water up to +9 cm higher)
	float wet_sample = depth;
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

	float cap_wet = smoothstep(0.10, -0.01, ground_h - neigh_w_y);
	float wet = clamp(max(smoothstep(0.001, 0.015, wet_sample), cap_wet), 0.0, 1.0);

	// 4) Sunlit Mediterranean grass & thyme/lavender hints on dry upper banks
	float bank_slope_ok = smoothstep(0.46, 0.14, slope);
	// Estimate creek valley baseline linearly along Z (5.5m upstream -> 1.3m downstream)
	float creek_base = mix(5.55, 1.35, v_sim_uv.y);
	float bank_elev = ground_h - creek_base;
	float grass_mask = smoothstep(0.68, 1.35, bank_elev) * bank_slope_ok * (1.0 - wet) * (1.0 - w_clay * 0.85);
	vec3 grass_olive = vec3(0.36, 0.48, 0.24);
	vec3 grass_sun = vec3(0.55, 0.62, 0.30);
	vec3 grass_col = mix(grass_olive, grass_sun, smoothstep(0.25, 0.82, macro * 0.6 + brush * 0.4));
	// Occasional subtle wild Provence lavender patches on sunny high banks
	float lav_noise = vnoise(wp * 0.65 + vec2(9.2, 3.1));
	float lav_mask = smoothstep(0.76, 0.88, lav_noise) * smoothstep(1.3, 2.2, bank_elev) * grass_mask;
	grass_col = mix(grass_col, vec3(0.52, 0.44, 0.68), lav_mask * 0.65);

	col = mix(col, grass_col, grass_mask * 0.92);

	// Apply dark glossy river wetness (makes dry vs wet gravel/rock pop!)
	vec3 wet_tint = col * vec3(0.46, 0.49, 0.50);
	col = mix(col, wet_tint, wet * 0.88);

	float rough = mix(0.86, 0.72, w_clay);
	rough = mix(rough, 0.92, grass_mask);
	rough = mix(rough, 0.14, wet);

	// Subtle stylized tool ring directly projected on terrain
	if (brush_mode > 0) {
		float bdist = length(wp - brush_pos.xz);
		float ring = smoothstep(0.06, 0.015, abs(bdist - brush_radius));
		float inner = smoothstep(brush_radius, 0.0, bdist) * 0.14;
		vec3 ring_col = (brush_mode == 1) ? vec3(0.98, 0.90, 0.68)
			: (brush_mode == 2) ? vec3(0.95, 0.55, 0.34)
			: vec3(0.78, 0.95, 0.98);
		col = mix(col, ring_col, clamp(ring * 0.82 + inner, 0.0, 0.9));
	}

	ALBEDO = col;
	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = mix(0.35, 0.78, wet);
}

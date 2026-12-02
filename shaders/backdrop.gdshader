shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform vec3 horizon_haze_day : source_color = vec3(0.76, 0.84, 0.88);
uniform vec3 horizon_haze_storm : source_color = vec3(0.42, 0.47, 0.53);
uniform float storm_amount : hint_range(0.0, 1.0) = 0.0;

varying vec3 v_world_pos;
varying vec3 v_world_n;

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

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_n = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 wp = v_world_pos.xz;
	float macro = vnoise(wp * 0.025);
	float mid = vnoise(wp * 0.11 + vec2(macro * 2.0, -macro * 1.5));
	float slope = 1.0 - clamp(v_world_n.y, 0.0, 1.0);

	// Cévennes / Provence terraced limestone cliffs + rich Mediterranean maquis hills
	float strata = sin(v_world_pos.y * 0.85 + macro * 4.5) * 0.5 + 0.5;
	vec3 limestone_hi = vec3(0.76, 0.67, 0.53);
	vec3 limestone_ochre = vec3(0.58, 0.46, 0.34);
	vec3 cliff_col = mix(limestone_ochre, limestone_hi, smoothstep(0.22, 0.82, strata * 0.65 + mid * 0.35));

	vec3 maquis_dark = vec3(0.18, 0.30, 0.13);
	vec3 maquis_sun = vec3(0.40, 0.47, 0.20);
	vec3 meadow_col = mix(maquis_dark, maquis_sun, smoothstep(0.2, 0.82, macro * 0.55 + mid * 0.45));

	// Hints of sun-drenched Provence lavender fields on gentle distant slopes
	float lav = smoothstep(0.70, 0.86, vnoise(wp * 0.045 + vec2(13.0, 7.0))) * smoothstep(0.25, 0.08, slope);
	meadow_col = mix(meadow_col, vec3(0.54, 0.46, 0.66), lav * 0.48);

	float cliff_mask = smoothstep(0.20, 0.44, slope);
	vec3 col = mix(meadow_col, cliff_col, cliff_mask);

	// Soft painterly atmospheric perspective toward distant gorge ridges
	float dist_from_center = length(wp - vec2(25.6, 25.6));
	float haze = smoothstep(52.0, 210.0, dist_from_center);
	vec3 haze_col = mix(horizon_haze_day, horizon_haze_storm, storm_amount);
	col = mix(col, haze_col, haze * 0.68);

	ALBEDO = col;
	ROUGHNESS = 0.92;
	METALLIC = 0.0;
	SPECULAR = 0.22;
}

shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_height : filter_linear, repeat_disable;
uniform float world_size = 51.2;

instance uniform vec4 stone_tint : source_color = vec4(0.82, 0.78, 0.71, 1.0);
instance uniform float highlight = 0.0;

varying vec3 v_world_pos;
varying vec3 v_world_n;
varying vec3 v_local_pos;

float hash31(vec3 p) {
	p = fract(p * vec3(127.1, 311.7, 74.7));
	p += dot(p, p.yzx + 19.19);
	return fract((p.x + p.y) * p.z);
}

float vnoise3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	vec3 u = f * f * (3.0 - 2.0 * f);
	float n000 = hash31(i + vec3(0.0, 0.0, 0.0));
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));
	float nx00 = mix(n000, n100, u.x);
	float nx10 = mix(n010, n110, u.x);
	float nx01 = mix(n001, n101, u.x);
	float nx11 = mix(n011, n111, u.x);
	return mix(mix(nx00, nx10, u.y), mix(nx01, nx11, u.y), u.z);
}

void vertex() {
	v_local_pos = VERTEX;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_n = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	// Stylized painterly Provençal limestone grain & mineral fleck
	float grain = vnoise3(v_local_pos * 5.2);
	float fleck = vnoise3(v_local_pos * 16.0);
	float bands = sin(v_local_pos.y * 18.0 + grain * 3.5) * 0.5 + 0.5;

	vec3 base = stone_tint.rgb;
	vec3 warm_hi = base * vec3(1.16, 1.10, 1.00);
	vec3 cool_lo = base * vec3(0.66, 0.69, 0.74);
	vec3 col = mix(cool_lo, warm_hi, smoothstep(0.18, 0.86, grain * 0.62 + bands * 0.38));
	col *= mix(0.86, 1.09, fleck);

	// Subtle sunlit warm olive-moss kiss on dry upward-facing crevices
	float up = clamp(v_world_n.y, 0.0, 1.0);
	float moss = smoothstep(0.62, 0.90, up) * smoothstep(0.48, 0.78, grain) * 0.32;

	// Live creek waterline wetness sampled straight from GPU disp_height!
	vec2 sim_uv = clamp(v_world_pos.xz / world_size, vec2(0.0), vec2(1.0));
	vec4 dh = texture(disp_height, sim_uv);
	float water_y = dh.g;
	float depth = dh.b;
	float du = 3.0 / 512.0;
	vec4 dL = texture(disp_height, clamp(sim_uv - vec2(du, 0.0), vec2(0.0), vec2(1.0)));
	vec4 dR = texture(disp_height, clamp(sim_uv + vec2(du, 0.0), vec2(0.0), vec2(1.0)));
	vec4 dU = texture(disp_height, clamp(sim_uv - vec2(0.0, du), vec2(0.0), vec2(1.0)));
	vec4 dD = texture(disp_height, clamp(sim_uv + vec2(0.0, du), vec2(0.0), vec2(1.0)));

	float local_wy = (depth > 0.004) ? water_y : -100.0;
	if (dL.b > 0.005) local_wy = max(local_wy, dL.g);
	if (dR.b > 0.005) local_wy = max(local_wy, dR.g);
	if (dU.b > 0.005) local_wy = max(local_wy, dU.g);
	if (dD.b > 0.005) local_wy = max(local_wy, dD.g);

	float above_water = v_world_pos.y - local_wy;
	float wet = smoothstep(0.10, -0.015, above_water);
	float foam_ring = smoothstep(0.030, 0.0, abs(above_water)) * smoothstep(0.42, 0.76, fleck) * step(-50.0, local_wy);

	col = mix(col, vec3(0.24, 0.36, 0.14), moss * (1.0 - wet));
	col = mix(col, col * vec3(0.36, 0.40, 0.42), wet * 0.92);
	col = mix(col, vec3(0.96, 0.97, 0.94), foam_ring * 0.48);

	// Gentle warm rim glow when player looks at a pickable stone
	float rim = pow(1.0 - clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0), 2.4);
	EMISSION = vec3(1.0, 0.90, 0.62) * (rim * 0.42 + 0.06) * highlight;

	ALBEDO = col;
	ROUGHNESS = mix(0.84, 0.14, wet);
	METALLIC = 0.0;
	SPECULAR = mix(0.38, 0.82, wet);
}

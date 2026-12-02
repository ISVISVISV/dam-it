shader_type sky;

uniform vec3 day_zenith : source_color = vec3(0.18, 0.47, 0.84);
uniform vec3 day_mid : source_color = vec3(0.46, 0.73, 0.94);
uniform vec3 day_horizon : source_color = vec3(0.97, 0.92, 0.80);
uniform vec3 storm_zenith : source_color = vec3(0.15, 0.21, 0.30);
uniform vec3 storm_horizon : source_color = vec3(0.45, 0.50, 0.56);
uniform vec3 ground_color : source_color = vec3(0.36, 0.39, 0.30);
uniform float storm_amount : hint_range(0.0, 1.0) = 0.0;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.5);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.52;
	mat2 rot = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = rot * p * 2.04 + vec2(11.3, 5.7);
		a *= 0.5;
	}
	return v;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	float elev = dir.y;

	// Warm Mediterranean summer gradient -> moody Cévennes storm sky
	vec3 zenith = mix(day_zenith, storm_zenith, storm_amount);
	vec3 mid = mix(day_mid, mix(storm_zenith, storm_horizon, 0.5), storm_amount);
	vec3 horizon = mix(day_horizon, storm_horizon, storm_amount);

	float h_mid = smoothstep(0.0, 0.32, max(elev, 0.0));
	float h_top = smoothstep(0.22, 0.88, max(elev, 0.0));
	vec3 col = mix(horizon, mid, h_mid);
	col = mix(col, zenith, h_top);

	// Sun glow & warm Provençal aureole
	vec3 sun_dir = normalize(LIGHT0_DIRECTION);
	float sun_dot = max(dot(dir, sun_dir), 0.0);
	float sun_strength = mix(1.0, 0.18, storm_amount);
	col += vec3(1.0, 0.86, 0.62) * pow(sun_dot, 10.0) * 0.28 * sun_strength;
	col += vec3(1.0, 0.95, 0.82) * pow(sun_dot, 96.0) * 0.75 * sun_strength;
	float sun_disk = smoothstep(0.9985, 0.9994, sun_dot);
	col = mix(col, vec3(1.0, 0.98, 0.90) * 2.2, sun_disk * sun_strength);

	// Painterly drifting Provençal cumulus clouds
	if (elev > 0.015) {
		vec2 cloud_uv = dir.xz / (elev + 0.22) * 1.15 + vec2(TIME * 0.008, TIME * 0.004);
		float n1 = fbm(cloud_uv);
		float n2 = fbm(cloud_uv * 2.1 - vec2(TIME * 0.005, 0.0));
		float shape = n1 * 0.72 + n2 * 0.28;

		float thresh_lo = mix(0.54, 0.30, storm_amount);
		float thresh_hi = mix(0.74, 0.58, storm_amount);
		float cloud_mask = smoothstep(thresh_lo, thresh_hi, shape);
		// Fade clouds gently near horizon for soft atmospheric haze
		cloud_mask *= smoothstep(0.02, 0.16, elev);

		// Painterly two-tone cloud lighting (warm sunlit tops, cool lavender-blue bellies)
		float lit_sample = fbm(cloud_uv + sun_dir.xz * 0.14);
		float cloud_lit = clamp(0.55 + (shape - lit_sample) * 2.6 + sun_dot * 0.25, 0.0, 1.0);
		vec3 cloud_shadow = mix(vec3(0.68, 0.76, 0.88), vec3(0.26, 0.30, 0.38), storm_amount);
		vec3 cloud_bright = mix(vec3(1.0, 0.98, 0.93), vec3(0.60, 0.64, 0.70), storm_amount);
		vec3 cloud_col = mix(cloud_shadow, cloud_bright, smoothstep(0.25, 0.82, cloud_lit));
		// Golden sun rim on clouds
		cloud_col += vec3(1.0, 0.88, 0.68) * pow(sun_dot, 4.0) * 0.22 * sun_strength;

		col = mix(col, cloud_col, cloud_mask * mix(0.86, 0.95, storm_amount));
	}

	// Below horizon blends cleanly into warm hillside earth
	if (elev < 0.0) {
		col = mix(horizon * 0.92, ground_color, smoothstep(0.0, -0.22, elev));
	}

	COLOR = col;
}

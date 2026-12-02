#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D obstacle_in;
layout(set = 0, binding = 2, rgba32f) uniform readonly image2D flux1_in;
layout(set = 0, binding = 3, rgba32f) uniform readonly image2D flux2_in;
layout(set = 0, binding = 4, rgba32f) uniform writeonly image2D flux1_out;
layout(set = 0, binding = 5, rgba32f) uniform writeonly image2D flux2_out;

layout(push_constant, std430) uniform Params {
	float grid_w;
	float grid_h;
	float cell_size;
	float dt;
	float gravity;
	float friction; // physical damping rate (1/s), frame-rate independent!
	float pad0;
	float pad1;
} u;

float surface_y(ivec2 p, int gw, int gh) {
	ivec2 c = clamp(p, ivec2(0), ivec2(gw - 1, gh - 1));
	vec4 st = imageLoad(state_in, c);
	vec4 ob = imageLoad(obstacle_in, c);
	float g = st.r + st.g + st.b;
	float s = max(g, ob.r);
	return s + st.a;
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	int gw = int(u.grid_w + 0.5);
	int gh = int(u.grid_h + 0.5);
	if (id.x >= gw || id.y >= gh) {
		return;
	}

	vec4 st = imageLoad(state_in, id);
	float depth = st.a;
	if (depth <= 1e-6) {
		imageStore(flux1_out, id, vec4(0.0));
		imageStore(flux2_out, id, vec4(0.0));
		return;
	}

	vec4 ob = imageLoad(obstacle_in, id);
	float g_here = st.r + st.g + st.b;
	float s_here = max(g_here, ob.r);
	float w_here = s_here + depth;

	vec4 f1 = imageLoad(flux1_in, id);
	vec4 f2 = imageLoad(flux2_in, id);

	// Lively shallow-water virtual pipe acceleration (snappy ripples & fast creek flow!)
	float pipe_k = u.dt * u.gravity * 2.2 / (u.cell_size * u.cell_size);

	// Physical frame-rate-independent bed friction (smooth lively water, never molasses!)
	float bed_fric = mix(u.friction * 2.4, u.friction, clamp(depth / 0.10, 0.0, 1.0));
	if (ob.g > 0.5 && ob.r > g_here) {
		bed_fric *= 1.35;
	}
	float damp = exp(-bed_fric * u.dt);

	// 4 Cardinal neighbors: L(-x), R(+x), U(-z), D(+z)
	float wL = surface_y(id + ivec2(-1, 0), gw, gh);
	float wR = surface_y(id + ivec2(1, 0), gw, gh);
	float wU = surface_y(id + ivec2(0, -1), gw, gh);
	float wD = surface_y(id + ivec2(0, 1), gw, gh);

	f1.x = max(0.0, f1.x * damp + pipe_k * (w_here - wL));
	f1.y = max(0.0, f1.y * damp + pipe_k * (w_here - wR));
	f1.z = max(0.0, f1.z * damp + pipe_k * (w_here - wU));
	f1.w = max(0.0, f1.w * damp + pipe_k * (w_here - wD));

	// 4 Diagonal neighbors for isotropic flow around rounded rocks
	float diag_k = pipe_k * 0.30;
	float wUL = surface_y(id + ivec2(-1, -1), gw, gh);
	float wUR = surface_y(id + ivec2(1, -1), gw, gh);
	float wDL = surface_y(id + ivec2(-1, 1), gw, gh);
	float wDR = surface_y(id + ivec2(1, 1), gw, gh);

	f2.x = max(0.0, f2.x * damp + diag_k * (w_here - wUL));
	f2.y = max(0.0, f2.y * damp + diag_k * (w_here - wUR));
	f2.z = max(0.0, f2.z * damp + diag_k * (w_here - wDL));
	f2.w = max(0.0, f2.w * damp + diag_k * (w_here - wDR));

	// Keep closed side/upstream edges, open fast outflow at downstream (+z)
	if (id.x == 0) {
		f1.x = 0.0;
		f2.x = 0.0;
		f2.z = 0.0;
	}
	if (id.x == gw - 1) {
		f1.y = 0.0;
		f2.y = 0.0;
		f2.w = 0.0;
	}
	if (id.y == 0) {
		f1.z = 0.0;
		f2.x = 0.0;
		f2.y = 0.0;
	}
	if (id.y == gh - 1) {
		f1.w = 0.0;
		f2.z = 0.0;
		f2.w = 0.0;
	}

	// Unconditional CFL mass-conservation cap
	float total_out = (f1.x + f1.y + f1.z + f1.w + f2.x + f2.y + f2.z + f2.w) * u.dt;
	if (total_out > depth && total_out > 1e-8) {
		float scale = (depth / total_out) * 0.992;
		f1 *= scale;
		f2 *= scale;
	}

	imageStore(flux1_out, id, f1);
	imageStore(flux2_out, id, f2);
}

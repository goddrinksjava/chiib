#version 450
// Example Tier-3 custom shader (slice 8b): a small circular refraction
// lens over the backdrop snapshot. Reads set=0 binding1 (backdrop) and
// binding3 user UBO {strength, phase, pad, pad}; follows the built-in
// MODE/ALIASED specialization contract.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 1) uniform sampler2D backdrop;
layout(set = 0, binding = 3, std140) uniform Lens_Data {
    float strength;
    float phase;
    float pad0;
    float pad1;
};
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
layout(location = 0) in vec2 fpos;
layout(location = 1) in vec2 fuv01;
layout(location = 0) out vec4 out_color;
void main() {
    vec2 p = fuv01 * 2.0 - 1.0;
    float r = length(p);
    float edge = 1.0 - smoothstep(0.90, 1.0, r);
    if (edge <= 0.0) { discard; }
    vec2 dir = r > 1e-4 ? p / r : vec2(0.0);
    float ripple = sin(p.y * 9.0 + phase) * strength;
    vec2 uv = fpos / max(pc.view, vec2(1.0)) + dir * ripple * 18.0 / max(pc.view, vec2(1.0));
    vec4 b = texture(backdrop, uv);
    vec3 straight = b.a > 0.0 ? b.rgb / b.a : vec3(0.0);
    vec3 rgb = straight * vec3(0.95, 1.0, 1.08) + vec3(0.05, 0.07, 0.12) * (1.0 - r);
    float alpha = b.a * edge;
    vec3 premult = rgb * alpha;
    if (MODE == 0) {
        out_color = alpha > 0.0 ? vec4(premult / alpha, alpha) : vec4(0.0);
    } else if (MODE == 3) {
        out_color = vec4(premult, edge);
    } else {
        out_color = vec4(premult, alpha);
    }
}

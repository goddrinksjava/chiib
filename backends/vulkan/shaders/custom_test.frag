#version 450
// Test custom shader (slice 8b): reads the clip atlas/Effect_Head_UBO
// (bindings 0/2), the backdrop snapshot (binding 1), and a 16-byte user UBO
// (binding 3), swaps red/blue channels, applies a straight-linear tint, and
// applies rounded-rect/path clip coverage (rect clips are also scissored by
// the backend). Follows the built-in MODE/ALIASED specialization contract so
// pipeline blend variants match.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
struct Effect_Head {
    vec4 rect;
    vec4 radii;
    vec4 clip0;
    vec4 clip1;
    vec4 xf0;
    vec4 xf1;
    vec4 xinv0;
    vec4 xinv1;
    uint ctype;
    uint p0;
    uint p1;
    uint p2;
    vec4 params0;
    vec4 params1;
    vec4 tint;
};
layout(set = 0, binding = 0) uniform sampler2D atlas;
layout(set = 0, binding = 1) uniform sampler2D backdrop;
layout(set = 0, binding = 2, std140) uniform Effect_Head_UBO {
    Effect_Head head;
};
layout(set = 0, binding = 3, std140) uniform Test_Data {
    vec4 tint;
};
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
layout(location = 0) in vec2 fpos;
layout(location = 1) in vec2 fuv01;
layout(location = 0) out vec4 out_color;

float rrect_sdf(vec2 p, vec4 rect, vec4 radii) {
    vec2 c = rect.xy + rect.zw * 0.5;
    float rad = p.x < c.x ? (p.y < c.y ? radii.x : radii.w)
                          : (p.y < c.y ? radii.y : radii.z);
    vec2 h = rect.zw * 0.5;
    vec2 q = abs(p - c) - (h - rad);
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - rad;
}

float clip_cov(vec2 p) {
    if (head.ctype == 0u) return 1.0;
    if (head.ctype == 3u) {
        vec2 uv = (p - head.clip0.xy) / max(head.clip0.zw, vec2(1.0));
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x >= 1.0 || uv.y >= 1.0) return 0.0;
        float c = texture(atlas, head.clip1.xy + uv * head.clip1.zw).r;
        return ALIASED != 0 ? (c >= 0.5 ? 1.0 : 0.0) : c;
    }
    float sd = rrect_sdf(p, head.clip0, head.clip1);
    return ALIASED != 0 ? (sd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - sd, 0.0, 1.0);
}

void main() {
    vec2 uv = fpos / max(pc.view, vec2(1.0));
    vec4 b = texture(backdrop, uv);
    vec3 straight = b.a > 0.0 ? b.rgb / b.a : vec3(0.0);
    vec3 rgb = vec3(straight.b, straight.g, straight.r) * tint.rgb;
    float alpha = b.a * tint.a * clip_cov(fpos);
    vec3 premult = rgb * alpha;
    if (MODE == 0) {
        out_color = alpha > 0.0 ? vec4(premult / alpha, alpha) : vec4(0.0);
    } else if (MODE == 3) {
        out_color = vec4(premult, alpha > 0.0 ? 1.0 : 0.0);
    } else {
        out_color = vec4(premult, alpha);
    }
}

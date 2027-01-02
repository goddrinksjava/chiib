#version 450
// Path paint (GPU pass): O(1) per-pixel coverage from CPU-tessellated
// vertices (fill / stroke already triangulated with AA fringe coverage).
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 1) uniform sampler2D atlas;
layout(location = 0) in vec2 fpos;
layout(location = 1) smooth in float v_cov;
layout(location = 2) flat in uint v_ctype;
layout(location = 3) smooth in vec4 v_color;
layout(location = 4) smooth in vec4 v_clip0;
layout(location = 5) smooth in vec4 v_clip1;
layout(location = 0, index = 0) out vec4 out_color;
layout(location = 0, index = 1) out vec4 out_cov;

float rrect_sdf(vec2 p, vec4 rect, vec4 radii) {
    vec2 c = rect.xy + rect.zw * 0.5;
    float rad = p.x < c.x ? (p.y < c.y ? radii.x : radii.w)
                          : (p.y < c.y ? radii.y : radii.z);
    vec2 h = rect.zw * 0.5;
    vec2 q = abs(p - c) - (h - rad);
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - rad;
}

float clip_cov(vec2 p) {
    if (v_ctype == 0u) return 1.0;
    if (v_ctype == 3u) {
        vec2 uv = (p - v_clip0.xy) / max(v_clip0.zw, vec2(1.0));
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x >= 1.0 || uv.y >= 1.0) return 0.0;
        float c = textureLod(atlas, v_clip1.xy + uv * v_clip1.zw, 0.0).r;
        return ALIASED != 0 ? (c >= 0.5 ? 1.0 : 0.0) : c;
    }
    float sd = rrect_sdf(p, v_clip0, v_clip1);
    return ALIASED != 0 ? (sd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - sd, 0.0, 1.0);
}

void main() {
    float ck = clip_cov(fpos);
    float cov = clamp(v_cov, 0.0, 1.0);
    if (ALIASED != 0) cov = v_cov >= 0.5 ? 1.0 : 0.0;
    cov *= ck;
    vec3 premult = v_color.rgb * v_color.a * cov;
    float alpha = v_color.a * cov;
    out_cov = vec4(0.0);
    if (MODE == 0) {
        out_color = alpha > 0.0 ? vec4(premult / alpha, alpha) : vec4(0.0);
    } else if (MODE == 3) {
        out_color = vec4(premult, alpha);
        out_cov = vec4(0.0, 0.0, 0.0, cov);
    } else if (MODE == 4) {
        out_color = vec4(0.0, 0.0, 0.0, cov);
    } else {
        out_color = vec4(premult, alpha);
    }
}

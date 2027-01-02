#version 450
// Separable Gaussian blur. PASS 0 (horizontal) renders into
// blur_tmp without clip/SDF/tint; PASS 1 (vertical) samples blur_tmp and
// composites the tinted result into the active target with rounded-rect
// SDF, clip, and MODE/ALIASED. Backdrop and source layouts are
// SHADER_READ_ONLY_OPTIMAL; coordinates are target texel space.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(constant_id = 2) const int PASS = 0;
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
        float c = textureLod(atlas, head.clip1.xy + uv * head.clip1.zw, 0.0).r;
        return ALIASED != 0 ? (c >= 0.5 ? 1.0 : 0.0) : c;
    }
    float sd = rrect_sdf(p, head.clip0, head.clip1);
    return ALIASED != 0 ? (sd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - sd, 0.0, 1.0);
}

vec4 gaussian_1d(vec2 p, vec2 dir, float radius, float sigma) {
    vec2 sz = vec2(textureSize(backdrop, 0));
    vec2 inv_sz = 1.0 / max(sz, vec2(1.0));
    int half_w = int(ceil(radius * 2.5));
    // Step-scale paired bilinear taps for large radii so radius=64 stays
    // bounded (~65 taps instead of 321 per pass) with smooth Gaussian weights.
    float stride = max(1.0, float(half_w) / 32.0);
    int steps = int(ceil(float(half_w) / stride));
    vec4 acc = texture(backdrop, clamp(p * inv_sz, vec2(0.0), vec2(1.0)));
    float wsum = 1.0;
    for (int i = 1; i <= steps; i += 2) {
        float d0 = float(i) * stride;
        float w0 = exp(-0.5 * (d0 / sigma) * (d0 / sigma));
        if (i + 1 <= steps) {
            float d1 = float(i + 1) * stride;
            float w1 = exp(-0.5 * (d1 / sigma) * (d1 / sigma));
            float w = w0 + w1;
            float off = (d0 * w0 + d1 * w1) / max(w, 1e-6);
            vec2 uv_p = clamp((p + dir * off) * inv_sz, vec2(0.0), vec2(1.0));
            vec2 uv_n = clamp((p - dir * off) * inv_sz, vec2(0.0), vec2(1.0));
            acc += (texture(backdrop, uv_p) + texture(backdrop, uv_n)) * w;
            wsum += 2.0 * w;
        } else {
            vec2 uv_p = clamp((p + dir * d0) * inv_sz, vec2(0.0), vec2(1.0));
            vec2 uv_n = clamp((p - dir * d0) * inv_sz, vec2(0.0), vec2(1.0));
            acc += (texture(backdrop, uv_p) + texture(backdrop, uv_n)) * w0;
            wsum += 2.0 * w0;
        }
    }
    return wsum > 0.0 ? acc / wsum : vec4(0.0);
}

void main() {
    vec2 dir = vec2(head.params0.x, head.params0.y);
    vec2 p = gl_FragCoord.xy;
    vec4 blurred = gaussian_1d(p, dir, head.params0.z, head.params0.w);
    if (PASS == 0) {
        out_color = blurred;
        return;
    }
    float ck = clip_cov(fpos);
    vec2 local = head.rect.xy + fuv01 * head.rect.zw;
    vec4 rr = min(head.radii, vec4(min(head.rect.z, head.rect.w) * 0.5));
    float sd = rrect_sdf(local, head.rect, rr);
    float cov;
    if (ALIASED != 0) {
        cov = sd <= 0.0 ? 1.0 : 0.0;
    } else {
        float fw = max(fwidth(sd), 1.0);
        if (head.xf0.w > 0.5) fw = max(fw, 1.5);
        cov = clamp(0.5 - sd / fw, 0.0, 1.0);
    }
    cov *= ck;

    vec4 tint = head.tint;
    vec4 res = vec4(tint.rgb * tint.a + blurred.rgb * (1.0 - tint.a),
                    tint.a + blurred.a * (1.0 - tint.a));
    if (head.params1.x > 0.0) {
        float ns = max(head.params1.y, 1.0);
        ivec2 icell = ivec2(floor(p / ns));
        // Isotropic PCG2D integer hash (no diagonal banding / FP artifacts).
        uvec2 u = uvec2(icell) * uvec2(1664525u, 1013904223u) + uvec2(1013904223u, 1664525u);
        u.x += u.y * 1664525u;
        u.y += u.x * 1013904223u;
        u ^= u >> 16u;
        u.x += u.y * 1664525u;
        u.y += u.x * 1013904223u;
        u ^= u >> 16u;
        float h1 = float(u.x & 0x00FFFFFFu) * (1.0 / 16777216.0);
        float h2 = float(u.y & 0x00FFFFFFu) * (1.0 / 16777216.0);
        float grain = head.params1.z != 0.0
            ? (sin(h1 * 6.2831853 + head.params1.z * (3.0 + h2 * 4.0))) * head.params1.x
            : (h1 + h2 - 1.0) * head.params1.x; // triangular PDF (TPDF) grain
        res.rgb = clamp(res.rgb + vec3(grain), vec3(0.0), vec3(1.0));
    }
    vec3 premult = res.rgb * cov;
    float alpha = res.a * cov;
    if (MODE == 0) {
        out_color = alpha > 0.0 ? vec4(premult / alpha, alpha) : vec4(0.0);
    } else if (MODE == 3) {
        out_color = vec4(premult, cov);
    } else {
        out_color = vec4(premult, alpha);
    }
}

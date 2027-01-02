#version 450
// Gradient fragment shader: multi-stop linear/radial gradients
// and 4-corner bilinear gradients over a rounded-rect SDF with clip.
// Data arrives in Effect_Head_UBO (binding 2) and Grad_UBO (binding 3),
// both UNIFORM_BUFFER_DYNAMIC (no SSBOs).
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
layout(set = 0, binding = 2, std140) uniform Effect_Head_UBO {
    Effect_Head head;
};
layout(set = 0, binding = 3, std140) uniform Grad_UBO {
    vec4 stops[16];
    vec4 offsets[4];
    vec4 corners[4];
    vec4 p0p1;
    uvec4 meta;
};
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
layout(location = 0) in vec2 fpos;
layout(location = 1) in vec2 fuv01;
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

float stop_offset(uint i) {
    return offsets[int(i >> 2u)][int(i & 3u)];
}

vec4 eval_stops(float t) {
    t = clamp(t, 0.0, 1.0);
    uint n = meta.y;
    if (n == 0u) return vec4(0.0);
    if (t <= stop_offset(0u)) return stops[0];
    for (uint i = 0u; i + 1u < n; i++) {
        float a = stop_offset(i);
        float b = stop_offset(i + 1u);
        if (t <= b) {
            float span = b - a;
            if (span <= 1e-6) return stops[i + 1u];
            float f = clamp((t - a) / span, 0.0, 1.0);
            return mix(stops[i], stops[i + 1u], f);
        }
    }
    return stops[n - 1u];
}

void main() {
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

    vec4 col;
    uint kind = meta.x;
    if (kind == 2u) {
        float u = clamp(fuv01.x, 0.0, 1.0);
        float v = clamp(fuv01.y, 0.0, 1.0);
        vec4 top = mix(corners[0], corners[1], u);
        vec4 bot = mix(corners[3], corners[2], u);
        col = mix(top, bot, v);
    } else {
        vec2 p0 = p0p1.xy;
        vec2 p1 = p0p1.zw;
        float t;
        if (kind == 1u) {
            float rad = max(p1.x, 1e-6);
            t = length(fuv01 - p0) / rad;
        } else {
            vec2 d = p1 - p0;
            float denom = dot(d, d);
            t = denom > 1e-12 ? dot(fuv01 - p0, d) / denom : 0.0;
        }
        col = eval_stops(t);
    }
    if (head.params1.x > 0.0) {
        float ns = max(head.params1.y, 1.0);
        ivec2 icell = ivec2(floor(gl_FragCoord.xy / ns));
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
        if (head.params1.z != 0.0) {
            col.a = clamp(col.a * (1.0 + grain), 0.0, 1.0);
        } else {
            col.rgb = clamp(col.rgb + vec3(grain), vec3(0.0), vec3(1.0));
        }
    }
    vec3 premult = col.rgb * col.a * cov;
    float alpha = col.a * cov;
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

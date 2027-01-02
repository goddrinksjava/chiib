#version 450
// Rect paint: analytic SDF coverage (rounded corners), border ring;
// shadow = separate welded instance (misc.y = shadow blur radius).
// Instance data arrives as flat varyings (instanced vertex attributes).
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 0) uniform sampler2D atlas;
layout(location = 0) in vec2 fpos;
layout(location = 1) smooth in vec4 v_rect;
layout(location = 2) smooth in vec4 v_clip0;
layout(location = 3) smooth in vec4 v_clip1;
layout(location = 4) smooth in vec4 v_fill;
layout(location = 5) smooth in vec4 v_radii;
layout(location = 6) smooth in vec4 v_border;
layout(location = 7) smooth in vec4 v_misc;
layout(location = 8) flat in uint v_ctype;
layout(location = 9) in vec4 v_xinv0; // inverse transform rows (has in w)
layout(location = 10) in vec4 v_xinv1;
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
    vec2 p = fpos;
    float ck = clip_cov(p); // clip is screen-space: always fpos
    // geometry SDF runs in rect-local space (inverse-mapped when the
    // record carries a paint transform; identity otherwise)
    vec2 lp = v_xinv0.w > 0.5
        ? vec2(v_xinv0.x * p.x + v_xinv0.y * p.y + v_xinv0.z,
               v_xinv1.x * p.x + v_xinv1.y * p.y + v_xinv1.z)
        : p;
    vec4 rr = min(v_radii, vec4(min(v_rect.z, v_rect.w) * 0.5));
    float sd = rrect_sdf(lp, v_rect, rr);
    float cov;
    if (v_misc.y > 0.0) {
        cov = 1.0 - smoothstep(-v_misc.y, v_misc.y, sd); // smooth cubic shadow falloff
    } else if (ALIASED != 0) {
        cov = sd <= 0.0 ? 1.0 : 0.0;
    } else {
        // Feather ramp: fwidth(sd) keeps the ramp one *screen* pixel
        // under magnification; transformed records get a 1.5px floor
        // — a rotating edge with a 1px ramp crawls visibly at small
        // sizes (temporal aliasing of the point-sampled SDF), the
        // wider ramp approximates pixel-area coverage. Axis-aligned
        // untransformed rects keep the historical exact 1px ramp.
        float fw = max(fwidth(sd), 1.0);
        if (v_xinv0.w > 0.5) fw = max(fw, 1.5);
        cov = clamp(0.5 - sd / fw, 0.0, 1.0);
    }
    cov *= ck;

    float bw = v_misc.x;
    vec3 premult;
    float alpha;
    if (bw > 0.0 && v_border.a > 0.0 && v_misc.y <= 0.0) {
        if (2.0 * bw >= min(v_rect.z, v_rect.w)) {
            premult = v_border.rgb * v_border.a * cov;
            alpha = v_border.a * cov;
        } else {
            vec4 inner_rect = vec4(v_rect.xy + bw, v_rect.zw - 2.0 * bw);
            vec4 ir = max(rr - bw, vec4(0.0));
            float isd = rrect_sdf(lp, inner_rect, ir);
            float ifw = max(fwidth(isd), 1.0);
            if (v_xinv0.w > 0.5) ifw = max(ifw, 1.5);
            float icov = ALIASED != 0 ? (isd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - isd / ifw, 0.0, 1.0);
            icov *= ck;
            float bcov = max(cov - icov, 0.0);
            premult = v_border.rgb * v_border.a * bcov + v_fill.rgb * v_fill.a * icov;
            float ab = v_border.a * bcov;
            float af = v_fill.a * icov;
            alpha = ab + af;
        }
    } else {
        premult = v_fill.rgb * v_fill.a * cov;
        alpha = v_fill.a * cov;
    }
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

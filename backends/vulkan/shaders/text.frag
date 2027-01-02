#version 450
// Glyph paint: atlas alpha (binding 1) or color (binding 2); tint =
// run color (straight linear). MODE spec selects presentation.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 0) uniform sampler2D atlas;
layout(set = 0, binding = 1) uniform sampler2D glyph_alpha;
layout(set = 0, binding = 2) uniform sampler2D glyph_color;
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
layout(location = 0) in vec2 fpos;
layout(location = 1) in vec2 fuv;
layout(location = 2) smooth in vec4 v_clip0;
layout(location = 3) smooth in vec4 v_clip1;
layout(location = 4) smooth in vec4 v_color;
layout(location = 5) flat in uvec2 v_meta; // x use_color, y clip_type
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
    if (v_meta.y == 0u) return 1.0;
    if (v_meta.y == 3u) {
        vec2 uv = (p - v_clip0.xy) / max(v_clip0.zw, vec2(1.0));
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x >= 1.0 || uv.y >= 1.0) return 0.0;
        float c = textureLod(atlas, v_clip1.xy + uv * v_clip1.zw, 0.0).r;
        return ALIASED != 0 ? (c >= 0.5 ? 1.0 : 0.0) : c;
    }
    float sd = rrect_sdf(p, v_clip0, v_clip1);
    return ALIASED != 0 ? (sd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - sd, 0.0, 1.0);
}

vec3 srgb_decode(vec3 c) {
    // exact IEC piecewise curve (color atlas holds sRGB-encoded premultiplied bytes)
    vec3 lo = c / 12.92;
    vec3 hi = pow((c + 0.055) / 1.055, vec3(2.4));
    return vec3(c.r <= 0.04045 ? lo.r : hi.r,
                c.g <= 0.04045 ? lo.g : hi.g,
                c.b <= 0.04045 ? lo.b : hi.b);
}

void main() {
    vec2 auv = fuv / pc.atlas_size;
    vec4 straight;
    float glyph_cov = 1.0;
    if (v_meta.x != 0u) {
        vec4 gc = texture(glyph_color, auv);
        vec3 rgb = gc.a > 0.0 ? gc.rgb / gc.a : vec3(0.0);
        vec3 glyph = srgb_decode(rgb) * v_color.rgb;
        straight = vec4(glyph, gc.a * v_color.a);
    } else {
        // Luminance-aware coverage contrast for linear-light text blending:
        // dark text boosts thin stems on light surfaces; light text gently
        // tightens bloom on dark surfaces (0 -> 0, 1 -> 1 preserved).
        float cov_a = clamp(texture(glyph_alpha, auv).r, 0.0, 1.0);
        float luma = clamp(dot(v_color.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        float text_gamma = mix(0.68, 1.18, sqrt(luma));
        cov_a = pow(cov_a, text_gamma);
        glyph_cov = cov_a;
        straight = vec4(v_color.rgb, v_color.a * cov_a);
    }
    float cov = clip_cov(fpos);
    float mask_cov = cov * glyph_cov;
    vec3 premult = straight.rgb * straight.a * cov;
    float alpha = straight.a * cov;
    out_cov = vec4(0.0);
    if (MODE == 0) {
        out_color = vec4(straight.rgb, alpha);
    } else if (MODE == 3) {
        out_color = vec4(premult, alpha);
        out_cov = vec4(0.0, 0.0, 0.0, mask_cov);
    } else if (MODE == 4) {
        out_color = vec4(0.0, 0.0, 0.0, mask_cov);
    } else {
        out_color = vec4(premult, alpha);
    }
}

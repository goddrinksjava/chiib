#version 450
// External-YCbCr image: samples an AHardwareBuffer imported through a
// VkSamplerYcbcrConversion immutable combined sampler (YCbCr -> encoded
// RGB), then applies the same TRC decode + primaries->linear Rec.709
// conversion as chiib:images so the dedicated draw run has exact color
// parity with the CPU YUV_420_888 path.
// meta: x packed (w << 16) | h, y Trc enum, z Primaries enum, w clip_type.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 0) uniform sampler2D atlas;
layout(set = 0, binding = 1) uniform sampler2D ycbcr_tex;
layout(location = 0) in vec2 fpos;
layout(location = 1) in vec2 fuv01;
layout(location = 2) smooth in vec4 v_clip0;
layout(location = 3) smooth in vec4 v_clip1;
layout(location = 4) smooth in vec4 v_src;
layout(location = 5) smooth in vec4 v_tint;
layout(location = 6) flat in uvec4 v_meta;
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
    if (v_meta.w == 0u) return 1.0;
    if (v_meta.w == 3u) {
        vec2 uv = (p - v_clip0.xy) / max(v_clip0.zw, vec2(1.0));
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x >= 1.0 || uv.y >= 1.0) return 0.0;
        float c = textureLod(atlas, v_clip1.xy + uv * v_clip1.zw, 0.0).r;
        return ALIASED != 0 ? (c >= 0.5 ? 1.0 : 0.0) : c;
    }
    float sd = rrect_sdf(p, v_clip0, v_clip1);
    return ALIASED != 0 ? (sd <= 0.0 ? 1.0 : 0.0) : clamp(0.5 - sd, 0.0, 1.0);
}

float clamp01(float v) {
    return clamp(v, 0.0, 1.0);
}

float srgb_decode(float v) {
    if (!(v > 0.0)) return 0.0;
    if (v <= 0.04045) return v / 12.92;
    return pow((v + 0.055) / 1.055, 2.4);
}

float pq_decode(float v) {
    if (!(v > 0.0)) return 0.0;
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float vp = pow(clamp01(v), 1.0 / m2);
    float num = max(vp - c1, 0.0);
    float den = c2 - c3 * vp;
    if (den <= 0.0) return 0.0;
    return pow(num / den, 1.0 / m1) * (10000.0 / 203.0);
}

float hlg_inv_oetf(float v) {
    const float a = 0.17883277;
    const float b = 0.28466892;
    const float c = 0.55991073;
    float x = clamp01(v);
    if (x <= 0.5) return x * x / 3.0;
    return (exp((x - c) / a) + b) / 12.0;
}

vec3 decode_trc(vec3 c, uint trc) {
    c = clamp(c, vec3(0.0), vec3(1.0));
    if (trc == 1u) return c; // Linear
    if (trc == 0u) return vec3(srgb_decode(c.r), srgb_decode(c.g), srgb_decode(c.b));
    if (trc == 2u) return vec3(pq_decode(c.r), pq_decode(c.g), pq_decode(c.b));
    if (trc == 3u) return pow(c, vec3(2.4)); // Bt1886
    if (trc == 4u) { // Hlg
        vec3 e = vec3(hlg_inv_oetf(c.r), hlg_inv_oetf(c.g), hlg_inv_oetf(c.b));
        float ys = 0.2627 * e.r + 0.6780 * e.g + 0.0593 * e.b;
        if (!(ys > 0.0)) return vec3(0.0);
        float gain = (1000.0 / 203.0) * pow(ys, 0.2);
        return e * gain;
    }
    return c;
}

vec3 apply_rows(vec3 c, vec3 r0, vec3 r1, vec3 r2) {
    return vec3(dot(c, r0), dot(c, r1), dot(c, r2));
}

vec3 primaries_to_709(vec3 c, uint prim) {
    if (prim == 1u) { // Bt2020
        return apply_rows(c,
            vec3(1.660491383824, -0.587641484245, -0.072849899579),
            vec3(-0.124550474774, 1.132201049351, -0.007650574577),
            vec3(-0.018347580304, -0.145305248662, 1.163652828966));
    }
    if (prim == 2u) { // P3
        return apply_rows(c,
            vec3(1.2249401, -0.2249401, 0.0),
            vec3(-0.0420569, 1.0420569, 0.0),
            vec3(-0.0196376, -0.0786360, 1.0982736));
    }
    if (prim == 3u) { // Bt601_Ntsc
        return apply_rows(c,
            vec3(0.939542064, 0.050181357, 0.010276579),
            vec3(0.017772223, 0.965792862, 0.016434914),
            vec3(-0.001621600, -0.004369750, 1.005991350));
    }
    if (prim == 4u) { // Bt601_Pal
        return apply_rows(c,
            vec3(1.044043209, -0.044043209, 0.0),
            vec3(0.0, 1.0, 0.0),
            vec3(0.0, 0.011793378, 0.988206622));
    }
    return c;
}

void main() {
    float cov = clip_cov(fpos);
    vec2 tuv = vec2(float(v_meta.x >> 16), float(v_meta.x & 0xFFFFu));
    vec2 uv = (v_src.xy + fuv01 * v_src.zw) / max(tuv, vec2(1.0));
    vec4 samp = texture(ycbcr_tex, uv);
    vec3 enc = clamp(samp.rgb, vec3(0.0), vec3(1.0));
    vec3 lin = primaries_to_709(decode_trc(enc, v_meta.y), v_meta.z);
    vec3 straight = lin * v_tint.rgb;
    vec3 premult = lin * v_tint.rgb * v_tint.a * cov;
    float alpha = v_tint.a * cov;
    out_cov = vec4(0.0);
    if (MODE == 0) {
        out_color = vec4(straight, alpha);
    } else if (MODE == 3) {
        out_color = vec4(premult, alpha);
        out_cov = vec4(0.0, 0.0, 0.0, cov);
    } else if (MODE == 4) {
        out_color = vec4(0.0, 0.0, 0.0, cov);
    } else {
        out_color = vec4(premult, alpha);
    }
}

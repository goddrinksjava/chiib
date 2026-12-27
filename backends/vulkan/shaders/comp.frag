#version 450
// Composite: the ONLY display transfer in the pipeline (§5 standing
// rule — transfer happens exactly once, here). Scene texture is
// premultiplied scene-linear Rec.709 (values may exceed 1.0 for HDR).
//   SPACE_SRGB:   linear -> sRGB encode (SDR displays; also Auto)
//   SPACE_SCRGB:  passthrough (linear float swapchain)
//   SPACE_PQ:     BT.2020 conversion + BT.2390 EETF + ST2084 inverse
//   SPACE_SRGBHW: sRGB-format swapchain passthrough (hardware encodes)
layout(constant_id = 0) const int SPACE = 0;
layout(set = 0, binding = 0) uniform sampler2D scene;
layout(location = 0) in vec2 fuv;
layout(location = 0) out vec4 out_color;

vec3 lin_to_srgb(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    vec3 lo = c * 12.92;
    vec3 hi = 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
    return mix(hi, lo, lessThanEqual(c, vec3(0.04045 / 12.92)));
}

vec3 rec709_to_2020(vec3 c) {
    return vec3(
        dot(c, vec3(0.6274040, 0.3292820, 0.0433136)),
        dot(c, vec3(0.0690970, 0.9195400, 0.0113612)),
        dot(c, vec3(0.0163916, 0.0880132, 0.8955950)));
}

// ST 2084 inverse EOTF: normalized luminance (nits / 10000) -> PQ signal.
vec3 pq_encode(vec3 nits) {
    vec3 Y = clamp(nits / 10000.0, 0.0, 1.0);
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    vec3 Yp = pow(Y, vec3(m1));
    vec3 num = c1 + c2 * Yp;
    vec3 den = 1.0 + c3 * Yp;
    return pow(num / den, vec3(m2));
}

// Basic BT.2390 EETF: Hermite-spline shoulder above knee KS=0.75 in
// peak-normalized luminance (scene nits -> display peak Lw nits).
vec3 pq_eetf(vec3 rgb_nits, float Lw) {
    float Y = dot(rgb_nits, vec3(0.2627, 0.6780, 0.0593));
    float peak = max(Lw, 1e-4);
    float Yn = Y / peak;
    const float KS = 0.75;
    float mapped = Yn;
    if (Yn > KS) {
        float t = (Yn - KS) / (1.0 - KS);
        float t2 = t * t;
        float t3 = t2 * t;
        float h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
        float h10 = t3 - 2.0 * t2 + t;
        float h01 = -2.0 * t3 + 3.0 * t2;
        mapped = h00 * KS + h10 * (1.0 - KS) + h01 * 1.0;
        mapped = clamp(mapped, 0.0, 1.0);
    }
    float scale = Yn > 0.0 ? (mapped * peak) / max(Y, 1e-9) : 1.0;
    return pq_encode(rgb_nits * scale);
}

layout(push_constant) uniform PC { float Lw; float premult; uint pre_rot; } pc;

void main() {
    vec2 uv = fuv;
    if (pc.pre_rot == 1u) {
        uv = vec2(fuv.y, 1.0 - fuv.x);
    } else if (pc.pre_rot == 2u) {
        uv = vec2(1.0 - fuv.x, 1.0 - fuv.y);
    } else if (pc.pre_rot == 3u) {
        uv = vec2(1.0 - fuv.y, fuv.x);
    }
    vec4 s = texture(scene, uv);
    vec3 straight = s.a > 0.0 ? s.rgb / s.a : vec3(0.0);
    vec3 col;
    if (SPACE == 1) {
        col = straight;
    } else if (SPACE == 2) {
        vec3 rgb_2020 = rec709_to_2020(straight);
        col = pq_eetf(rgb_2020 * 203.0, pc.Lw);
    } else if (SPACE == 3) {
        col = straight; // sRGB-format swapchain: hardware encodes
    } else if (SPACE == 4) {
        out_color = s;
        return;
    } else {
        col = lin_to_srgb(straight);
    }
    if (pc.premult > 0.5) {
        col *= s.a;
    }
    out_color = vec4(col, s.a);
}

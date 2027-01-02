#version 450
#extension GL_EXT_nonuniform_qualifier : enable
#extension GL_EXT_samplerless_texture_functions : enable
// Image sample: explicit LOD from derivatives, separate
// image/sampler arrays (texs[slot], texs_smp[variant]).
// meta: x tex slot, y sampler variant, z max_lod float-bits, w clip_type
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const int ALIASED = 0;
layout(set = 0, binding = 0) uniform sampler2D atlas;
// The variable-descriptor-count binding must be the highest binding number
// (VUID-VkDescriptorSetLayoutBindingFlagsCreateInfo-pBindingFlags-03004).
layout(set = 0, binding = 1) uniform sampler texs_smp[];
layout(set = 0, binding = 2) uniform texture2D texs[];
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

void main() {
    float cov = clip_cov(fpos);
    vec2 tuv = vec2(textureSize(texs[nonuniformEXT(v_meta.x)], 0));
    vec2 uv = (v_src.xy + fuv01 * v_src.zw) / max(tuv, vec2(1.0));
    vec4 samp;
    if (ALIASED != 0) {
        samp = textureLod(sampler2D(texs[nonuniformEXT(v_meta.x)], texs_smp[nonuniformEXT(v_meta.y)]), uv, 0.0);
    } else {
        float max_lod = uintBitsToFloat(v_meta.z);
        vec2 dx = dFdx(uv);
        vec2 dy = dFdy(uv);
        float px_rate = max(length(dx * tuv), length(dy * tuv));
        float max_rate = exp2(max_lod);
        if (px_rate > max_rate && px_rate > 0.0) {
            float sc = max_rate / px_rate;
            dx *= sc;
            dy *= sc;
        }
        samp = textureGrad(sampler2D(texs[nonuniformEXT(v_meta.x)], texs_smp[nonuniformEXT(v_meta.y)]), uv, dx, dy);
    }
    vec3 straight = samp.a > 0.0 ? samp.rgb / samp.a * v_tint.rgb : vec3(0.0);
    vec3 premult = samp.rgb * v_tint.rgb * v_tint.a * cov;
    float alpha = samp.a * v_tint.a * cov;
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

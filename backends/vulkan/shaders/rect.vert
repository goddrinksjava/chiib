#version 450
// Instanced vertex attributes (locations mirror weld Rect_Inst layout).
layout(location = 0) in vec4 in_rect;
layout(location = 1) in vec4 in_clip0;
layout(location = 2) in vec4 in_clip1;
layout(location = 3) in uvec2 in_meta2;
layout(location = 4) in vec4 in_fill;
layout(location = 5) in vec4 in_radii;
layout(location = 6) in vec4 in_border;
layout(location = 7) in vec4 in_misc;
layout(location = 8) in vec4 in_xf0;
layout(location = 9) in vec4 in_xf1;
layout(location = 0) out vec2 fpos;
layout(location = 1) smooth out vec4 v_rect;
layout(location = 2) smooth out vec4 v_clip0;
layout(location = 3) smooth out vec4 v_clip1;
layout(location = 4) smooth out vec4 v_fill;
layout(location = 5) smooth out vec4 v_radii;
layout(location = 6) smooth out vec4 v_border;
layout(location = 7) smooth out vec4 v_misc;
layout(location = 8) flat out uint v_ctype;
layout(location = 9) out vec4 v_xinv0;
layout(location = 10) out vec4 v_xinv1;
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
void main() {
    vec2 c = vec2(float(gl_VertexIndex == 1 || gl_VertexIndex == 3 || gl_VertexIndex == 4), float(gl_VertexIndex == 2 || gl_VertexIndex == 4 || gl_VertexIndex == 5));
    float pad = in_misc.y > 0.0 ? in_misc.y + 2.0 : 2.0;
    vec2 pos = in_rect.xy - pad + c * (in_rect.zw + 2.0 * pad);
    if (in_xf0.w > 0.5) {
        pos = vec2(in_xf0.x * pos.x + in_xf0.y * pos.y + in_xf0.z,
                   in_xf1.x * pos.x + in_xf1.y * pos.y + in_xf1.z);
        float det = in_xf0.x * in_xf1.y - in_xf0.y * in_xf1.x;
        float ia = in_xf1.y / det;
        float ib = -in_xf0.y / det;
        float ic = -in_xf1.x / det;
        float id = in_xf0.x / det;
        v_xinv0 = vec4(ia, ib, -(ia * in_xf0.z + ib * in_xf1.z), 1.0);
        v_xinv1 = vec4(ic, id, -(ic * in_xf0.z + id * in_xf1.z), 0.0);
    } else {
        v_xinv0 = vec4(1.0, 0.0, 0.0, 0.0);
        v_xinv1 = vec4(0.0, 1.0, 0.0, 0.0);
    }
    fpos = pos;
    v_rect = in_rect;
    v_clip0 = in_clip0;
    v_clip1 = in_clip1;
    v_fill = in_fill;
    v_radii = in_radii;
    v_border = in_border;
    v_misc = in_misc;
    v_ctype = in_meta2.x;
    gl_Position = vec4(pos.x / pc.view.x * 2.0 - 1.0, pos.y / pc.view.y * 2.0 - 1.0, 0.0, 1.0);
}

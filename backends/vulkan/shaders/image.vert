#version 450
// Attributes: 0 rect, 1 clip0, 2 clip1, 3 meta2 uvec2, 4 src, 5 tint, 6 meta uvec4
layout(location = 0) in vec4 in_rect;
layout(location = 1) in vec4 in_clip0;
layout(location = 2) in vec4 in_clip1;
layout(location = 3) in uvec2 in_meta2;
layout(location = 4) in vec4 in_src;
layout(location = 5) in vec4 in_tint;
layout(location = 6) in uvec4 in_meta;
layout(location = 7) in vec4 in_xf0; // (a,b,tx,has)
layout(location = 8) in vec4 in_xf1; // (c,d,ty,ia)
layout(location = 0) out vec2 fpos;
layout(location = 1) out vec2 fuv01;
layout(location = 2) smooth out vec4 v_clip0;
layout(location = 3) smooth out vec4 v_clip1;
layout(location = 4) smooth out vec4 v_src;
layout(location = 5) smooth out vec4 v_tint;
layout(location = 6) flat out uvec4 v_meta;
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
void main() {
    vec2 c = vec2(float(gl_VertexIndex == 1 || gl_VertexIndex == 3 || gl_VertexIndex == 4), float(gl_VertexIndex == 2 || gl_VertexIndex == 4 || gl_VertexIndex == 5));
    vec2 pos = in_rect.xy + c * in_rect.zw;
    if (in_xf0.w > 0.5) {
        pos = vec2(in_xf0.x * pos.x + in_xf0.y * pos.y + in_xf0.z,
                   in_xf1.x * pos.x + in_xf1.y * pos.y + in_xf1.z);
    }
    fpos = pos;
    fuv01 = c;
    v_clip0 = in_clip0;
    v_clip1 = in_clip1;
    v_src = in_src;
    v_tint = in_tint;
    v_meta = uvec4(in_meta.x, in_meta.y, in_meta.z, in_meta2.x);
    gl_Position = vec4(pos.x / pc.view.x * 2.0 - 1.0, pos.y / pc.view.y * 2.0 - 1.0, 0.0, 1.0);
}

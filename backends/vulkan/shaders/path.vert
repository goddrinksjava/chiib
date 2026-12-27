#version 450
// CPU-tessellated path vertices: binding 0 per-vertex Path_Vert
// (loc 0 pos, 1 cov) and binding 1 per-instance Path_Batch
// (loc 2 color, 3 clip0, 4 clip1, 5 ctype, 6 offset).
layout(location = 0) in vec2 in_pos;
layout(location = 1) in float in_cov;
layout(location = 2) in vec4 in_color;
layout(location = 3) in vec4 in_clip0;
layout(location = 4) in vec4 in_clip1;
layout(location = 5) in uint in_ctype;
layout(location = 6) in vec2 in_offset;
layout(location = 0) out vec2 fpos;
layout(location = 1) smooth out float v_cov;
layout(location = 2) flat out uint v_ctype;
layout(location = 3) smooth out vec4 v_color;
layout(location = 4) smooth out vec4 v_clip0;
layout(location = 5) smooth out vec4 v_clip1;
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
void main() {
    vec2 p = in_pos + in_offset;
    fpos = p;
    v_cov = in_cov;
    v_ctype = in_ctype;
    v_color = in_color;
    v_clip0 = in_clip0;
    v_clip1 = in_clip1;
    gl_Position = vec4(p.x / pc.view.x * 2.0 - 1.0,
                       p.y / pc.view.y * 2.0 - 1.0, 0.0, 1.0);
}

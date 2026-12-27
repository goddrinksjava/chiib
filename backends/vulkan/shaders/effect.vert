#version 450
// Slice 8b effect quad vertex shader. Reads Effect_Head_UBO (no vertex
// attributes); expands the rect by 2 px so analytic SDF fringes land
// inside the quad. fuv01 is the rect-local coordinate (can fall outside
// [0, 1] on the fringe).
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
layout(set = 0, binding = 2, std140) uniform Effect_Head_UBO {
    Effect_Head head;
};
layout(push_constant) uniform PC { vec2 view; vec2 atlas_size; } pc;
layout(location = 0) out vec2 fpos;
layout(location = 1) out vec2 fuv01;
void main() {
    vec2 c = vec2(float(gl_VertexIndex == 1 || gl_VertexIndex == 3 || gl_VertexIndex == 4),
                  float(gl_VertexIndex == 2 || gl_VertexIndex == 4 || gl_VertexIndex == 5));
    vec2 local = head.rect.xy - 2.0 + c * (head.rect.zw + 4.0);
    vec2 pos = local;
    if (head.xf0.w > 0.5) {
        pos = vec2(head.xf0.x * local.x + head.xf0.y * local.y + head.xf0.z,
                   head.xf1.x * local.x + head.xf1.y * local.y + head.xf1.z);
    }
    fpos = pos;
    fuv01 = (local - head.rect.xy) / max(head.rect.zw, vec2(1e-6));
    gl_Position = vec4(pos.x / pc.view.x * 2.0 - 1.0, pos.y / pc.view.y * 2.0 - 1.0, 0.0, 1.0);
}

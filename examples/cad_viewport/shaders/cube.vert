#version 450
// Hardcoded cube (36 triangle-list vertices), per-face linear color.
// Push constant carries the caller's combined model-view-projection matrix.
const vec3 CORNERS[8] = vec3[8](
    vec3(-1.0, -1.0, -1.0), vec3( 1.0, -1.0, -1.0),
    vec3( 1.0,  1.0, -1.0), vec3(-1.0,  1.0, -1.0),
    vec3(-1.0, -1.0,  1.0), vec3( 1.0, -1.0,  1.0),
    vec3( 1.0,  1.0,  1.0), vec3(-1.0,  1.0,  1.0));
const int TRI[36] = int[36](
    0, 1, 2, 0, 2, 3,
    4, 6, 5, 4, 7, 6,
    0, 4, 5, 0, 5, 1,
    3, 2, 6, 3, 6, 7,
    0, 3, 7, 0, 7, 4,
    1, 5, 6, 1, 6, 2);
const vec4 FACE_COLOR[6] = vec4[6](
    vec4(0.35, 0.22, 0.16, 1.0),
    vec4(0.85, 0.30, 0.18, 1.0),
    vec4(0.20, 0.52, 0.32, 1.0),
    vec4(0.22, 0.58, 0.82, 1.0),
    vec4(0.78, 0.68, 0.20, 1.0),
    vec4(0.50, 0.34, 0.78, 1.0));
layout(push_constant) uniform PC { mat4 mvp; } pc;
layout(location = 0) out vec4 v_color;
void main() {
    int corner = TRI[gl_VertexIndex];
    int face = gl_VertexIndex / 6;
    gl_Position = pc.mvp * vec4(CORNERS[corner] * 0.62, 1.0);
    v_color = FACE_COLOR[face];
}

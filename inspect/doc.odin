// Package inspect implements chiib's dev diagnostics overlay, freeze/pick
// inspector, raddbg-inspired composable user state visualization, pure-Odin
// LZ4-compressed circular frame/thumbnail capture rings, and timeline scrubber
// (docs/design/plan-diagnostics-inspector.md).
//
// `inspect` imports `ui`, `render`, `widgets`, and `shell`; `shell` never
// imports `inspect` (integration goes through `shell.shell_set_frame_hook`).
package inspect

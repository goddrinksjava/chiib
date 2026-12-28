// Package luau embeds the Luau scripting runtime inside chiib for Luau-owned
// apps, Odin-hosted scripted applets, OTA updates, and sandboxed modules.
//
// FFI is isolated to `foreign.odin`; `ui` and `widgets` contain no foreign
// blocks. Modules run in sandboxed environments with per-module memory caps,
// per-frame CPU budgets, `chiib:plugin` capability `Policy` enforcement,
// scope-safe error boundaries (`ui.scope_mark` / `wdg.style_scope_mark`),
// `chiib.schema` state-preserving hot reload, and event-driven timer wakes
// (`ui.wake`) so idle scripts trigger zero frame renders.
package luau

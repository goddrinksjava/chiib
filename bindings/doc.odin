// Package bindings provides the VM-agnostic layer shared by dynamic language
// bindings (`chiib:luau`, future `chiib:js`, etc.) and C-FFI hosts (C#, Java
// Panama, Rust, Swift):
//
// - `State_Store`: owns per-key transient widget states (`Text_Input_State`,
//   `Scroll_State`, `Combo_State`, `Modal_State`, `Number_Input_State`,
//   `Tree_State`, `Tooltip_State`, `Toast_Queue`) plus cached reflection
//   descriptors.
// - `Table_Reader` + `fill_struct`: O(passed_keys) zero-allocation
//   `runtime.type_info_of(T)` deserializer for dynamic VMs.
// - `cabi.odin`: flat blittable `@(export)` C-ABI entrypoints for zero-boxing
//   static FFI hosts.
// - `Module_Spec` + `emit_module_defs`: generates `.d.luau`, `.d.ts`, and
//   `.h` definitions directly from Odin `type_info` for both first-party and
//   third-party packages.
// - `Registry` + `Module` + `add_proc`/`add_proc_typed_opts`/`add_proc_module`:
//   VM-neutral binding modules consumed by every language adapter (Luau now,
//   future JS/TS) and by the app-scoped `bindings.install` service.
// - `add_scope_proc`: callback-scoped open/close pairs (`@(deferred_in=...)`
//   in the source generator), with automatic body invocation and cleanup.
// - `chiib:bindings/gen` (`chiib bindings generate`): AST-based source
//   generator for public package APIs honoring `// bind: skip|name=|doc=`
//   directives and leaving non-1:1 surfaces to explicit `Proc_Spec` overrides.
//
// Struct field annotations use standard Odin struct tags:
//   - `` `bind:"skip"` ``       omit the field from bindings and typedefs
//   - `` `bind:"name=alias"` `` expose the field under `alias`
//   - `` `bind:"doc=text"` ``   attach a doc comment in generated typedefs
// Multiple directives can be comma-separated: `` `bind:"name=pad,doc=Inner padding"` ``.
package bindings

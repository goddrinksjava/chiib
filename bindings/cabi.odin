package bindings

// Flat, zero-marshalling C-ABI entrypoints for statically-typed FFI languages
// (C# LibraryImport, Java 22+ Panama MemorySegment, Rust, Swift, C/C++).
//
// Blittable C structs pass directly by pointer/value without boxing, string-key
// hashing, or GC allocations, while sharing the exact same `State_Store` as
// dynamic VMs (`chiib:luau`, future `chiib:js`).

import "base:runtime"
import "core:c"
import "core:mem"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"

// Chiib_Str is a non-owning UTF-8 slice across the C-ABI boundary.
Chiib_Str :: struct {
	ptr: [^]u8,
	len: c.size_t,
}

@(private = "file")
c_str :: #force_inline proc "contextless" (s: Chiib_Str) -> string {
	if s.ptr == nil || s.len == 0 { return "" }
	return string(s.ptr[:s.len])
}

// chiib_ui_context_create allocates and initializes a `ui.Context` for C-FFI hosts.
@(export)
chiib_ui_context_create :: proc "c" () -> ^ui.Context {
	context = runtime.default_context()
	ctx := new(ui.Context)
	ui.keymap_init(ctx)
	return ctx
}

// chiib_ui_context_destroy frees a `ui.Context` created by `chiib_ui_context_create`.
@(export)
chiib_ui_context_destroy :: proc "c" (ctx: ^ui.Context) {
	if ctx == nil { return }
	context = runtime.default_context()
	ui.destroy_context(ctx)
	free(ctx)
}

// chiib_ui_begin_frame begins a frame on a C-FFI-owned `ui.Context`.
@(export)
chiib_ui_begin_frame :: proc "c" (ctx: ^ui.Context, w, h, scale: f32, now_ms: i64) {
	if ctx == nil { return }
	context = runtime.default_context()
	ui.begin_frame(ctx, {ui.Px(w), ui.Px(h)}, scale, now_ms)
}

// chiib_ui_end_frame ends a frame and returns `ui.Error` as u8 (0 = None).
@(export)
chiib_ui_end_frame :: proc "c" (ctx: ^ui.Context) -> u8 {
	if ctx == nil { return 0 }
	context = runtime.default_context()
	return u8(ui.end_frame(ctx))
}

// chiib_ui_open_column opens a fill/fill column container on `ctx`.
@(export)
chiib_ui_open_column :: proc "c" (ctx: ^ui.Context, key: u64, gap_dp: f32) {
	if ctx == nil { return }
	context = runtime.default_context()
	ui.column(ctx, ui.Options{key = key, width = ui.fill(), height = ui.fill(), gap = ui.dp(ctx, gap_dp)})
}

// chiib_ui_close closes the innermost open container on `ctx`.
@(export)
chiib_ui_close :: proc "c" (ctx: ^ui.Context) {
	if ctx == nil { return }
	context = runtime.default_context()
	ui.end(ctx)
}

// chiib_state_store_create allocates and initializes a `State_Store` for C-FFI hosts.
@(export)
chiib_state_store_create :: proc "c" () -> ^State_Store {
	context = runtime.default_context()
	s := new(State_Store)
	state_store_init(s)
	return s
}

// chiib_state_store_destroy frees a `State_Store` created by `chiib_state_store_create`.
@(export)
chiib_state_store_destroy :: proc "c" (s: ^State_Store) {
	if s == nil { return }
	context = runtime.default_context()
	state_store_destroy(s)
	free(s)
}

// chiib_wdg_button declares a button with zero marshalling overhead.
@(export)
chiib_wdg_button :: proc "c" (ctx: ^ui.Context, key: u64, label: Chiib_Str, variant: u8) -> bool {
	if ctx == nil { return false }
	context = runtime.default_context()
	return wdg.button(ctx, key, c_str(label), wdg.Button_Variant(variant))
}

// chiib_wdg_checkbox declares a checkbox and mutates `value^` in place.
@(export)
chiib_wdg_checkbox :: proc "c" (ctx: ^ui.Context, key: u64, label: Chiib_Str, value: ^bool) -> bool {
	if ctx == nil || value == nil { return false }
	context = runtime.default_context()
	return wdg.checkbox(ctx, key, c_str(label), value)
}

// chiib_wdg_toggle declares a toggle switch and mutates `value^` in place.
@(export)
chiib_wdg_toggle :: proc "c" (ctx: ^ui.Context, key: u64, label: Chiib_Str, value: ^bool) -> bool {
	if ctx == nil || value == nil { return false }
	context = runtime.default_context()
	return wdg.toggle(ctx, key, c_str(label), value)
}

// chiib_wdg_slider declares a slider and mutates `value^` in place.
@(export)
chiib_wdg_slider :: proc "c" (ctx: ^ui.Context, key: u64, value: ^f32, min_val, max_val, step: f32) -> bool {
	if ctx == nil || value == nil { return false }
	context = runtime.default_context()
	return wdg.slider(ctx, key, value, wdg.Slider_Opts{min = min_val, max = max_val, step = step})
}

// chiib_wdg_progress declares a progress bar.
@(export)
chiib_wdg_progress :: proc "c" (ctx: ^ui.Context, key: u64, fraction: f32) {
	if ctx == nil { return }
	context = runtime.default_context()
	wdg.progress(ctx, key, fraction)
}

// chiib_wdg_badge declares a status badge.
@(export)
chiib_wdg_badge :: proc "c" (ctx: ^ui.Context, label: Chiib_Str, tone: u8) {
	if ctx == nil { return }
	context = runtime.default_context()
	wdg.badge(ctx, c_str(label), wdg.Badge_Tone(tone))
}

// ---------------------------------------------------------------------------
// Plugin & Platform C-ABI Bridge (shared with C#, Java Panama, Rust, Swift)
// ---------------------------------------------------------------------------

// chiib_platform_name returns the canonical platform identifier (`"android"`,
// `"linux"`, `"macos"`, `"windows"`) as a static non-owning `Chiib_Str`.
@(export)
chiib_platform_name :: proc "c" () -> Chiib_Str {
	s := plug.platform_name()
	return Chiib_Str{ptr = raw_data(s), len = c.size_t(len(s))}
}

// chiib_plugin_registry_create allocates and initializes a `plugin.Registry`.
@(export)
chiib_plugin_registry_create :: proc "c" () -> ^plug.Registry {
	context = runtime.default_context()
	r := new(plug.Registry)
	plug.registry_init(r)
	return r
}

// chiib_plugin_registry_destroy frees a `plugin.Registry`.
@(export)
chiib_plugin_registry_destroy :: proc "c" (r: ^plug.Registry) {
	if r == nil { return }
	context = runtime.default_context()
	plug.registry_destroy(r)
	free(r)
}

// chiib_plugin_has_method reports whether `channel.method` is registered on `r`.
@(export)
chiib_plugin_has_method :: proc "c" (r: ^plug.Registry, channel, method: Chiib_Str) -> bool {
	if r == nil { return false }
	context = runtime.default_context()
	return plug.has_method(r, c_str(channel), c_str(method))
}

// chiib_plugin_call_json invokes `channel.method` with JSON-encoded `args_json`
// and writes the JSON-encoded result into caller-provided `out_buf[:out_cap]`.
// Returns `plugin.Error_Kind` as u8 (0 = None). Sets `out_len^` to the full
// encoded byte length (even if truncated by `out_cap`).
@(export)
chiib_plugin_call_json :: proc "c" (
	r: ^plug.Registry,
	channel, method, args_json: Chiib_Str,
	out_buf: [^]u8,
	out_cap: c.size_t,
	out_len: ^c.size_t,
) -> u8 {
	if out_len != nil { out_len^ = 0 }
	if r == nil { return u8(plug.Error_Kind.Failed) }
	context = runtime.default_context()
	defer free_all(context.temp_allocator)

	args: plug.Value = nil
	if args_json.ptr != nil && args_json.len > 0 {
		v, ok := plug.value_from_json(args_json.ptr[:args_json.len], context.temp_allocator)
		if !ok { return u8(plug.Error_Kind.Invalid_Args) }
		args = v
	}
	res, err := plug.call(r, nil, c_str(channel), c_str(method), args, context.temp_allocator)
	if err.kind != .None {
		return u8(err.kind)
	}
	js, jok := plug.value_to_json(res, context.temp_allocator)
	if !jok { return u8(plug.Error_Kind.Failed) }
	if out_len != nil { out_len^ = c.size_t(len(js)) }
	if out_buf != nil && out_cap > 0 && len(js) > 0 {
		n := min(int(out_cap), len(js))
		mem.copy(out_buf, raw_data(js), n)
	}
	return u8(plug.Error_Kind.None)
}

// chiib_wdg_divider declares a horizontal or vertical divider.
@(export)
chiib_wdg_divider :: proc "c" (ctx: ^ui.Context, vertical: bool) {
	if ctx == nil { return }
	context = runtime.default_context()
	wdg.divider(ctx, vertical)
}

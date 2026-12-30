package bindings_widgets

// Flat, zero-marshalling C-ABI widget entrypoints for statically-typed FFI
// languages (C#, Java Panama, Rust, Swift, C/C++). Hosted in `bindings/widgets`
// so core `chiib:bindings` has no dependency on `chiib:widgets`.

import "base:runtime"
import bind "chiib:bindings"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
c_str :: #force_inline proc "contextless" (s: bind.Chiib_Str) -> string {
	if s.ptr == nil || s.len == 0 { return "" }
	return string(s.ptr[:s.len])
}

// chiib_wdg_button declares a button with zero marshalling overhead.
@(export)
chiib_wdg_button :: proc "c" (ctx: ^ui.Context, key: u64, label: bind.Chiib_Str, variant: u8) -> bool {
	if ctx == nil { return false }
	context = runtime.default_context()
	return wdg.button(ctx, key, c_str(label), wdg.Button_Variant(variant))
}

// chiib_wdg_checkbox declares a checkbox and mutates `value^` in place.
@(export)
chiib_wdg_checkbox :: proc "c" (ctx: ^ui.Context, key: u64, label: bind.Chiib_Str, value: ^bool) -> bool {
	if ctx == nil || value == nil { return false }
	context = runtime.default_context()
	return wdg.checkbox(ctx, key, c_str(label), value)
}

// chiib_wdg_toggle declares a toggle switch and mutates `value^` in place.
@(export)
chiib_wdg_toggle :: proc "c" (ctx: ^ui.Context, key: u64, label: bind.Chiib_Str, value: ^bool) -> bool {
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
chiib_wdg_badge :: proc "c" (ctx: ^ui.Context, label: bind.Chiib_Str, tone: u8) {
	if ctx == nil { return }
	context = runtime.default_context()
	wdg.badge(ctx, c_str(label), wdg.Badge_Tone(tone))
}

// chiib_wdg_divider declares a horizontal or vertical divider.
@(export)
chiib_wdg_divider :: proc "c" (ctx: ^ui.Context, vertical: bool) {
	if ctx == nil { return }
	context = runtime.default_context()
	wdg.divider(ctx, vertical)
}

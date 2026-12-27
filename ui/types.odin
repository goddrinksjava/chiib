package ui

import "core:mem"

// Physical pixels. Every length in Options, geometry, streams, and
// widget styles is Px; callers convert logical dp explicitly with
// ui.dp(ctx, v) / ui.dp_inset(ctx, ...).
Px :: distinct f32

// allocator_can_free reports whether an allocator supports individual
// freeing (frame-arena scratch allocations are bulk-released instead).
allocator_can_free :: proc(a: mem.Allocator) -> bool {
	return .Free in mem.query_features(a)
}

// dp converts logical pixels to physical Px at the context's display
// scale (initialized to 1 by ui.init and normalized > 0 by ui.begin_frame).
dp :: proc(ctx: ^Context, v: f32) -> Px {
	return Px(v * ctx.scale)
}

// dp_inset converts a logical-pixel inset to physical Px.
dp_inset :: proc(ctx: ^Context, l, t, r, b: f32) -> Inset {
	return {dp(ctx, l), dp(ctx, t), dp(ctx, r), dp(ctx, b)}
}

// dp_pad returns a uniform logical-pixel inset scaled to physical Px.
dp_pad :: proc(ctx: ^Context, all: f32) -> Inset {
	p := dp(ctx, all)
	return {p, p, p, p}
}

// dp_pad_xy returns a symmetric logical-pixel inset scaled to physical Px.
dp_pad_xy :: proc(ctx: ^Context, x, y: f32) -> Inset {
	px, py := dp(ctx, x), dp(ctx, y)
	return {px, py, px, py}
}

Vec2 :: struct {
	x, y: Px,
}

Rect :: struct {
	x, y, w, h: Px,
}

// Insets are OS-reserved content margins in physical pixels (status bars,
// cutouts, navigation bars, live IME).
Insets :: struct {
	top:    f32,
	right:  f32,
	bottom: f32,
	left:   f32,
}

// Packed sRGB via Color.srgb8 / Color.srgb (decoded to linear at
// construction in slice 2 when render.Color lands). Slice 1 stores the
// packed bits only; 0 = transparent, checked exactly.
Packed_Color :: distinct u32

pack_srgb8 :: proc(r, g, b, a: u8) -> Packed_Color {
	return Packed_Color(u32(r) | u32(g) << 8 | u32(b) << 16 | u32(a) << 24)
}

// clipboard_set/get: process-local clipboard (Context-owned bytes).
clipboard_set :: proc(ctx: ^Context, text: string) {
	clear(&ctx.clipboard)
	for i in 0..<len(text) { append(&ctx.clipboard, text[i]) }
	ctx.clipboard_dirty = true
}

clipboard_get :: proc(ctx: ^Context) -> (string, bool) {
	if len(ctx.clipboard) == 0 { return "", false }
	return string(ctx.clipboard[:]), true
}

package material3

// Ambient Material 3 design-token scopes beyond Color_Scheme:
// - `typography_scope` (custom font families / type scale)
// - `shapes_scope`     (custom corner radius scale)
// - `motion_scope`     (Standard vs Expressive spring physics)
// Plus M3 Window Size Classes (`Compact` / `Medium` / `Expanded`) for
// responsive navigation switching (bottom_bar -> nav_rail -> nav_drawer).

import ui "chiib:ui"

Typography :: [Type_Role]Type_Style

@(private = "file")
TYPO_EXT :: u64(0x4D335F5459504F5F)
@(private = "file")
SHAPES_EXT :: u64(0x4D335F5348415045)
@(private = "file")
MOTION_EXT :: u64(0x4D335F4D4F54494F)

@(private = "file")
Typo_Node :: struct {
	parent: ^Typo_Node,
	typo:   Typography,
}

@(private = "file")
Shapes_Node :: struct {
	parent: ^Shapes_Node,
	shapes: Shapes,
}

@(private = "file")
Motion_Node :: struct {
	parent: ^Motion_Node,
	scheme: Motion_Scheme,
}

// current_typography returns the active Material 3 typography scale.
current_typography :: proc(ctx: ^ui.Context) -> Typography {
	if n := cast(^Typo_Node)ui.context_ext_get(ctx, TYPO_EXT); n != nil {
		return n.typo
	}
	return DEFAULT_TYPOGRAPHY
}

// typography_push makes `typo` the active Material 3 typography scale until
// `typography_pop`.
typography_push :: proc(ctx: ^ui.Context, typo: Typography) {
	n := new(Typo_Node, ui.frame_allocator(ctx))
	n.parent = cast(^Typo_Node)ui.context_ext_get(ctx, TYPO_EXT)
	n.typo = typo
	ui.context_ext_set(ctx, TYPO_EXT, n)
}

typography_pop :: proc(ctx: ^ui.Context) {
	if n := cast(^Typo_Node)ui.context_ext_get(ctx, TYPO_EXT); n != nil {
		ui.context_ext_set(ctx, TYPO_EXT, n.parent)
	}
}

// typography_scope pushes `typo` for the lexical scope (`if m3.typography_scope(...)`).
@(deferred_in = typography_scope_end)
typography_scope :: proc(ctx: ^ui.Context, typo: Typography) -> bool {
	typography_push(ctx, typo)
	return true
}

typography_scope_end :: proc(ctx: ^ui.Context, _: Typography) {
	typography_pop(ctx)
}

// current_shapes returns the active Material 3 corner-radius scale.
current_shapes :: proc(ctx: ^ui.Context) -> Shapes {
	if n := cast(^Shapes_Node)ui.context_ext_get(ctx, SHAPES_EXT); n != nil {
		return n.shapes
	}
	return DEFAULT_SHAPES
}

// shapes_push makes `shapes` the active Material 3 shape scale until `shapes_pop`.
shapes_push :: proc(ctx: ^ui.Context, shapes: Shapes) {
	n := new(Shapes_Node, ui.frame_allocator(ctx))
	n.parent = cast(^Shapes_Node)ui.context_ext_get(ctx, SHAPES_EXT)
	n.shapes = shapes
	ui.context_ext_set(ctx, SHAPES_EXT, n)
}

shapes_pop :: proc(ctx: ^ui.Context) {
	if n := cast(^Shapes_Node)ui.context_ext_get(ctx, SHAPES_EXT); n != nil {
		ui.context_ext_set(ctx, SHAPES_EXT, n.parent)
	}
}

// shapes_scope pushes `shapes` for the lexical scope (`if m3.shapes_scope(...)`).
@(deferred_in = shapes_scope_end)
shapes_scope :: proc(ctx: ^ui.Context, shapes: Shapes) -> bool {
	shapes_push(ctx, shapes)
	return true
}

shapes_scope_end :: proc(ctx: ^ui.Context, _: Shapes) {
	shapes_pop(ctx)
}

// current_motion returns the active Material 3 motion scheme (`.Standard` by default).
current_motion :: proc(ctx: ^ui.Context) -> Motion_Scheme {
	if n := cast(^Motion_Node)ui.context_ext_get(ctx, MOTION_EXT); n != nil {
		return n.scheme
	}
	return .Standard
}

// motion_push makes `scheme` the active Material 3 motion scheme until `motion_pop`.
motion_push :: proc(ctx: ^ui.Context, scheme: Motion_Scheme) {
	n := new(Motion_Node, ui.frame_allocator(ctx))
	n.parent = cast(^Motion_Node)ui.context_ext_get(ctx, MOTION_EXT)
	n.scheme = scheme
	ui.context_ext_set(ctx, MOTION_EXT, n)
}

motion_pop :: proc(ctx: ^ui.Context) {
	if n := cast(^Motion_Node)ui.context_ext_get(ctx, MOTION_EXT); n != nil {
		ui.context_ext_set(ctx, MOTION_EXT, n.parent)
	}
}

// motion_scope pushes `scheme` for the lexical scope (`if m3.motion_scope(...)`).
@(deferred_in = motion_scope_end)
motion_scope :: proc(ctx: ^ui.Context, scheme: Motion_Scheme) -> bool {
	motion_push(ctx, scheme)
	return true
}

motion_scope_end :: proc(ctx: ^ui.Context, _: Motion_Scheme) {
	motion_pop(ctx)
}

// Window_Size_Class classifies viewport width in logical dp per Material 3
// adaptive layout guidelines: Compact (< 600 dp), Medium (600–839 dp),
// Expanded (>= 840 dp).
Window_Size_Class :: enum u8 {
	Compact,
	Medium,
	Expanded,
}

// window_size_class returns the Material 3 width class for `ctx.avail.x`.
window_size_class :: proc(ctx: ^ui.Context) -> Window_Size_Class {
	if ctx == nil { return .Compact }
	scale := ctx.scale > 0 ? ctx.scale : 1.0
	w_dp := f32(ctx.avail.x) / scale
	if w_dp >= 840 { return .Expanded }
	if w_dp >= 600 { return .Medium }
	return .Compact
}

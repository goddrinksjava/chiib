package material3

// Material 3 Card container (Elevated, Filled, Outlined) with elevation
// shadows, tonal surface roles, and optional clickable state layer + ripple.

import ui "chiib:ui"

// Card_Variant selects a Material 3 card container emphasis.
Card_Variant :: enum u8 {
	Elevated,
	Filled,
	Outlined,
}

// Card_Opts configures a Material 3 card container. Zero color/radius fields
// inherit from the active color scheme and shape scale.
Card_Opts :: struct {
	width:     ui.Sizing,
	height:    ui.Sizing,
	pad:       ui.Inset,
	gap:       ui.Px,
	radius:    ui.Px,
	bg:        ui.Packed_Color,
	border:    ui.Packed_Color,
	clickable: bool,
	disabled:  bool,
}

// card_scope opens a Material 3 card container and auto-closes it at scope
// exit. For clickable cards, query `ui.signal(ctx, key).left_clicked` or use
// `card_begin`/`card_end`.
@(deferred_in = card_scope_end)
card_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	variant: Card_Variant = .Elevated,
	opts: Card_Opts = {},
) -> bool {
	_, _ = card_begin(ctx, key, variant, opts)
	return true
}

card_scope_end :: proc(ctx: ^ui.Context, _: u64, _: Card_Variant, _: Card_Opts) {
	ui.end(ctx)
}

// card_begin opens a Material 3 card container, returning its node index and
// whether a clickable card was clicked/activated this frame. Pair with `card_end`.
card_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	variant: Card_Variant = .Elevated,
	opts: Card_Opts = {},
	loc := #caller_location,
) -> (node: i32, clicked: bool) {
	scheme := current_scheme(ctx)
	disabled := opts.disabled || ui.scope_disabled(ctx)
	clickable := opts.clickable && !disabled
	sig := clickable ? ui.signal(ctx, key) : ui.Signal{}
	if clickable && sig.hovering { ui.cursor_request(ctx, .Hand) }

	bg: ui.Packed_Color
	border: ui.Packed_Color
	elev: Elevation_Level = .Level0
	switch variant {
	case .Elevated:
		bg = scheme.surface_container_low
		elev = (clickable && sig.hovering) ? .Level2 : .Level1
	case .Filled:
		bg = scheme.surface_container_highest
	case .Outlined:
		bg = scheme.surface
		border = scheme.outline_variant
	}
	if opts.bg != 0 { bg = opts.bg }
	if opts.border != 0 { border = opts.border }
	if clickable {
		bg = state_layer_bg(ctx, key, bg, scheme.on_surface, sig, disabled)
	}
	sh := elevation_shadow(ctx, scheme, elev)
	w := opts.width.kind == .Fit && opts.width.value == 0 ? ui.fill() : opts.width
	h := opts.height
	pad := opts.pad
	if pad == {} { pad = ui.dp_pad(ctx, 16) }
	gap := opts.gap > 0 ? opts.gap : ui.dp(ctx, 8)
	rad := opts.radius > 0 ? opts.radius : ui.dp(ctx, current_shapes(ctx).medium)

	node = ui.column(ctx, ui.Options{
		key         = key,
		width       = w,
		height      = h,
		bg          = bg,
		border      = border,
		border_w    = border != 0 ? ui.dp(ctx, 1) : 0,
		radius      = rad,
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = pad,
		gap         = gap,
		clip        = .Local,
		clickable   = clickable,
		focusable   = clickable,
	}, loc)
	if clickable {
		ripple_attach(ctx, node, key, scheme.on_surface, sig, disabled)
	}
	ui.debug_name_static(ctx, "material3.card", loc = loc)
	return node, clickable && (sig.left_clicked || sig.activated)
}

// card_end closes a card opened with `card_begin`.
card_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

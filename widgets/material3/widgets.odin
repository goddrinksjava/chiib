package material3

import "core:fmt"
import ui "chiib:ui"
import r "chiib:render"

// Icon_Draw_Proc paints a vector icon inside node-local bounds with a linear
// color, compatible with chiib-icons generated draw procs.
Icon_Draw_Proc :: #type proc(dl: ^ui.Draw_List, box: ui.Rect, col: r.Color, user: rawptr)

// Divider_Style configures a Material 3 divider. Zero fields use the active
// scheme outline-variant and a 1 dp hairline.
Divider_Style :: struct {
	color:     ui.Packed_Color,
	thickness: ui.Px,
}

// divider declares a horizontal or vertical Material 3 divider.
divider :: proc(
	ctx: ^ui.Context,
	vertical := false,
	style: Divider_Style = {},
	loc := #caller_location,
) {
	scheme := current_scheme(ctx)
	color := style.color != 0 ? style.color : scheme.outline_variant
	thickness := style.thickness > 0 ? style.thickness : ui.dp(ctx, 1)
	ui.box(ctx, ui.Options{
		width  = vertical ? ui.fixed(thickness) : ui.fill(),
		height = vertical ? ui.fill() : ui.fixed(thickness),
		bg     = color,
		hit    = .Ignore,
	}, loc)
}

// Badge_Style configures a Material 3 badge pill. Zero fields use the active
// scheme primary-container / on-primary-container roles.
Badge_Style :: struct {
	bg: ui.Packed_Color,
	fg: ui.Packed_Color,
}

// badge declares a compact Material 3 badge pill.
badge :: proc(ctx: ^ui.Context, label: string, style: Badge_Style = {}, loc := #caller_location) {
	scheme := current_scheme(ctx)
	bg := style.bg != 0 ? style.bg : scheme.primary_container
	fg := style.fg != 0 ? style.fg : scheme.on_primary_container
	if ui.row_scope(ctx, ui.Options{
		width  = ui.fit(),
		height = ui.fit(),
		bg     = bg,
		radius = ui.dp(ctx, 8),
		pad    = ui.dp_pad_xy(ctx, 8, 2),
		cross  = .Center,
	}) {
		text(ctx, label, .Label_Small, {color = fg})
	}
}

// badge_dot declares a 6 dp Material 3 small notification dot badge (`error`
// color by default).
badge_dot :: proc(ctx: ^ui.Context, color: ui.Packed_Color = 0, loc := #caller_location) {
	scheme := current_scheme(ctx)
	col := color != 0 ? color : scheme.error
	sz := ui.dp(ctx, 6)
	ui.box(ctx, ui.Options{
		width  = ui.fixed(sz),
		height = ui.fixed(sz),
		bg     = col,
		radius = sz * 0.5,
		hit    = .Ignore,
	}, loc)
}

// badge_count declares a Material 3 numeric count badge (`"3"`, `"99+"`) in
// `error` / `on_error` roles. Does nothing when `count <= 0`.
badge_count :: proc(ctx: ^ui.Context, count: int, max_count := 99, loc := #caller_location) {
	if count <= 0 { return }
	cap_n := max_count > 0 ? max_count : 99
	scheme := current_scheme(ctx)
	lbl := count > cap_n ? fmt.tprintf("%d+", cap_n) : fmt.tprintf("%d", count)
	if ui.row_scope(ctx, ui.Options{
		width   = ui.Sizing{kind = .Fit, min = ui.dp(ctx, 16), max = ui.inf_px()},
		height  = ui.fixed(ui.dp(ctx, 16)),
		bg      = scheme.error,
		radius  = ui.dp(ctx, 8),
		pad     = ui.dp_pad_xy(ctx, 4, 0),
		justify = .Center,
		cross   = .Center,
		hit     = .Ignore,
	}, loc) {
		text(ctx, lbl, .Label_Small, {color = scheme.on_error, hit = .Ignore})
	}
}

// Button_Variant selects a Material 3 button emphasis.
Button_Variant :: enum u8 { Filled, Tonal, Outlined, Text, Elevated, Danger }

// Button_Opts configures a Material 3 button. Zero visual fields inherit from
// the active color scheme, shape scale, and variant.
Button_Opts :: struct {
	height:    ui.Px,
	radius:    ui.Px,
	bg:        ui.Packed_Color,
	fg:        ui.Packed_Color,
	icon:      string,         // optional leading glyph fallback
	draw_icon: Icon_Draw_Proc, // optional leading vector icon
	icon_user: rawptr,
	disabled:  bool,
	label_sem: string,         // optional semantic label for button_scope
}

// button_begin opens a composable Material 3 button container (for custom
// children like icon + text + badge), returning its resolved content color and
// whether it was clicked/activated this frame. Pair with `button_end`.
button_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	variant: Button_Variant = .Filled,
	opts: Button_Opts = {},
	loc := #caller_location,
) -> (fg: ui.Packed_Color, activated: bool) {
	scheme := current_scheme(ctx)
	disabled := opts.disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	activated = !disabled && (sig.left_clicked || sig.activated)
	if sig.hovering && !disabled { ui.cursor_request(ctx, .Hand) }

	bg: ui.Packed_Color
	border: ui.Packed_Color
	elev: Elevation_Level = .Level0
	switch variant {
	case .Filled:
		bg = scheme.primary
		fg = scheme.on_primary
	case .Tonal:
		bg = scheme.secondary_container
		fg = scheme.on_secondary_container
	case .Outlined:
		bg = 0
		fg = scheme.primary
		border = scheme.outline
	case .Text:
		bg = 0
		fg = scheme.primary
	case .Elevated:
		bg = scheme.surface_container_low
		fg = scheme.primary
		elev = sig.hovering && !disabled ? .Level2 : .Level1
	case .Danger:
		bg = scheme.error
		fg = scheme.on_error
	}
	if opts.bg != 0 { bg = opts.bg }
	if opts.fg != 0 { fg = opts.fg }
	if disabled {
		bg = 0
		fg = with_alpha_muted(fg)
		elev = .Level0
	} else {
		bg = state_layer_bg(ctx, key, bg, fg, sig, disabled)
	}
	sh := elevation_shadow(ctx, scheme, elev)
	h := opts.height > 0 ? opts.height : ui.dp(ctx, 40)
	rad := opts.radius > 0 ? opts.radius : h * 0.5
	has_icon := len(opts.icon) > 0 || opts.draw_icon != nil
	pad_l := has_icon ? ui.dp(ctx, 16) : ui.dp(ctx, 24)
	node := ui.row(ctx, ui.Options{
		key         = key,
		width       = ui.fit(),
		height      = ui.fixed(h),
		bg          = bg,
		border      = border,
		border_w    = border != 0 ? ui.dp(ctx, 1) : 0,
		radius      = rad,
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.Inset{l = pad_l, r = ui.dp(ctx, 24)},
		gap         = ui.dp(ctx, 8),
		justify     = .Center,
		cross       = .Center,
		clickable   = !disabled,
		focusable   = !disabled,
		sem         = ui.Sem_Opts{role = .Button, label = opts.label_sem},
	})
	ripple_attach(ctx, node, key, fg, sig, disabled)
	ui.debug_name_static(ctx, "material3.button", loc = loc)
	return fg, activated
}

// button_end closes a button opened with `button_begin`.
button_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// button_scope opens a composable Material 3 button container and auto-closes
// it at scope exit. Check `ui.signal(ctx, key).left_clicked` or use
// `button_begin`/`button_end` for activation.
@(deferred_in = button_scope_end)
button_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	variant: Button_Variant = .Filled,
	opts: Button_Opts = {},
) -> bool {
	_, _ = button_begin(ctx, key, variant, opts)
	return true
}

button_scope_end :: proc(ctx: ^ui.Context, _: u64, _: Button_Variant, _: Button_Opts) {
	ui.end(ctx)
}

// button declares a Material 3 button (with optional leading icon) and returns
// true when clicked or activated.
button :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	variant: Button_Variant = .Filled,
	opts: Button_Opts = {},
	loc := #caller_location,
) -> bool {
	o := opts
	if len(o.label_sem) == 0 { o.label_sem = label }
	fg, activated := button_begin(ctx, key, variant, o, loc)
	if len(o.icon) > 0 || o.draw_icon != nil {
		draw_icon_or_glyph(ctx, o.draw_icon, o.icon_user, o.icon, 18, fg)
	}
	text(ctx, label, .Label_Large, {color = fg, hit = .Ignore})
	button_end(ctx)
	return activated
}

// with_alpha_muted dims a disabled label color.
@(private = "package")
with_alpha_muted :: proc(c: ui.Packed_Color) -> ui.Packed_Color {
	return ui.rgba(u8(c >> 24), u8(c >> 16), u8(c >> 8), 115)
}

@(private = "file")
TOGGLE_T_SALT :: u64(0x4D335F544F475F54)
@(private = "file")
TOGGLE_SZ_SALT :: u64(0x4D335F544F475F53)

@(private = "file")
Toggle_Draw :: struct {
	t:          f32, // 0..1 thumb slide progress
	thumb_r:    f32, // physical px
	halo_r:     f32, // physical px
	border_w:   f32, // physical px
	track_col:  r.Color,
	border_col: r.Color,
	thumb_col:  r.Color,
	halo_col:   r.Color,
}

@(private = "file")
toggle_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Toggle_Draw)user
	if d == nil || box.w <= 0 || box.h <= 0 { return }
	rad := f32(box.h) * 0.5
	rr := [4]f32{rad, rad, rad, rad}
	ui.dl_rect(dl, box, d.track_col, rr)
	if d.border_w > 0 && d.border_col.a > 0 {
		ui.dl_rect_stroke(dl, box, d.border_col, d.border_w, rr)
	}
	cy := box.y + box.h * 0.5
	x0 := box.x + box.h * 0.5
	x1 := box.x + box.w - box.h * 0.5
	cx := x0 + ui.Px(f32(x1 - x0) * clamp(d.t, 0, 1))
	if d.halo_col.a > 0.002 {
		ui.dl_circle(dl, ui.Vec2{cx, cy}, ui.Px(d.halo_r), d.halo_col)
	}
	ui.dl_circle(dl, ui.Vec2{cx, cy}, ui.Px(d.thumb_r), d.thumb_col)
}

// toggle declares a Material 3 switch row bound to `value`; returns true on
// the frame it is toggled by click or activation. The effective `value^`
// updates immediately while thumb slide, thumb size, and track color animate
// via M3 springs.
toggle :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	value: ^bool,
	loc := #caller_location,
) -> bool {
	if value == nil { return false }
	scheme := current_scheme(ctx)
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	toggled := false
	if !disabled && (sig.left_clicked || sig.activated) {
		value^ = !value^
		toggled = true
	}
	if sig.hovering && !disabled { ui.cursor_request(ctx, .Hand) }

	vis_t := spring(ctx, key ~ TOGGLE_T_SALT, value^ ? 1.0 : 0.0, .Spatial_Fast, 0.005)
	target_diam_dp: f32 = sig.pressed && !disabled ? 28.0 : (value^ ? 24.0 : 16.0)
	vis_diam_dp := spring(ctx, key ~ TOGGLE_SZ_SALT, target_diam_dp, .Spatial_Fast, 0.05)

	track_p := lerp_packed_color(scheme.surface_container_highest, scheme.primary, vis_t)
	border_p := lerp_packed_color(scheme.outline, scheme.primary, vis_t)
	thumb_p := lerp_packed_color(scheme.outline, scheme.on_primary, vis_t)
	halo_a := state_layer_alpha(ctx, key, sig, disabled)
	halo_base := r.packed_srgb(u32(value^ ? scheme.primary : scheme.on_surface))

	draw := Toggle_Draw{
		t          = vis_t,
		thumb_r    = f32(ui.dp(ctx, vis_diam_dp * 0.5)),
		halo_r     = f32(ui.dp(ctx, 20)),
		border_w   = f32(ui.dp(ctx, 2)),
		track_col  = r.packed_srgb(u32(track_p)),
		border_col = r.packed_srgb(u32(border_p)),
		thumb_col  = r.packed_srgb(u32(thumb_p)),
		halo_col   = r.Color{halo_base.r, halo_base.g, halo_base.b, halo_a},
	}

	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 40)),
		gap       = ui.dp(ctx, 12),
		cross     = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{role = .Check_Box, label = label, states = value^ ? ui.Sem_State{.Checked} : {}},
	}) {
		ui.debug_name_static(ctx, "material3.toggle", loc = loc)
		ui.custom_draw_val(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, 52)),
			height = ui.fixed(ui.dp(ctx, 32)),
			hit    = .Ignore,
		}, toggle_draw_cb, draw, loc)
		if len(label) > 0 {
			text(ctx, label, .Body_Large, {color = scheme.on_surface})
		}
	}
	return toggled
}

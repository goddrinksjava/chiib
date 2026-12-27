package widgets

// Compact square icon button rendered with a caller-supplied vector draw proc
// (compatible with chiib-icons generated `draw_user` procs and custom ui.dl_*
// painters). Zero steady-state heap allocations.

import ui "chiib:ui"
import r "chiib:render"

// Icon_Draw_Proc paints a vector icon inside node-local `box` with linear `col`.
Icon_Draw_Proc :: #type proc(dl: ^ui.Draw_List, box: ui.Rect, col: r.Color, user: rawptr)

// Icon_Button_Opts configures state and sizing for `icon_button`.
Icon_Button_Opts :: struct {
	active:   bool,
	accent:   ui.Packed_Color, // 0 = theme.colors.accent
	disabled: bool,
	size:     ui.Px,           // 0 = 26dp
	icon_pad: ui.Px,           // 0 = 5dp
}

// Icon_Button_Outcome reports one-frame click and live hover/press states.
Icon_Button_Outcome :: struct {
	clicked:  bool,
	hovering: bool,
	pressed:  bool,
}

@(private = "file")
Icon_Button_Draw :: struct {
	draw:       Icon_Draw_Proc,
	user:       rawptr,
	focused:    bool,
	disabled:   bool,
	bg:         ui.Packed_Color,
	border:     ui.Packed_Color,
	fg:         ui.Packed_Color,
	focus_ring: ui.Packed_Color,
	radius:     ui.Px,
	icon_pad:   ui.Px,
}

@(private = "file")
icon_button_draw_proc :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Icon_Button_Draw)user
	rc := ui.Rect{0, 0, vp.w, vp.h}
	rad := [4]f32{f32(d.radius), f32(d.radius), f32(d.radius), f32(d.radius)}
	bdr := d.focused ? d.focus_ring : d.border
	bw := d.focused ? f32(1.5) : (bdr != 0 ? f32(1.0) : f32(0))
	if d.bg != 0 || bdr != 0 {
		ui.dl_rect(dl, rc, d.bg != 0 ? ui.linear(d.bg) : {}, rad, bdr != 0 ? ui.linear(bdr) : {}, bw)
	}
	if d.draw != nil {
		ibox := ui.Rect{d.icon_pad, d.icon_pad, max(vp.w - 2 * d.icon_pad, 1), max(vp.h - 2 * d.icon_pad, 1)}
		fg := ui.linear(d.fg)
		if d.disabled { fg = r.with_alpha(fg, 0.38) }
		d.draw(dl, ibox, fg, d.user)
	}
}

// icon_button dispatches to `icon_button_glyph` (string glyph) or
// `vector_icon_button` (vector `Icon_Draw_Proc`).
icon_button :: proc {
	icon_button_glyph,
	vector_icon_button,
}

// vector_icon_button declares a compact vector-icon button rendered via `draw`.
// `label` is exposed as the semantic accessible name. Returns click/hover edges.
vector_icon_button :: proc(
	ctx: ^ui.Context,
	key: u64,
	draw: Icon_Draw_Proc,
	user: rawptr,
	label: string,
	opts: Icon_Button_Opts = {},
	loc := #caller_location,
) -> (out: Icon_Button_Outcome) {
	assert(key != 0, "icon_button requires a key")
	theme := current_theme_ptr(ctx)
	c := theme.colors
	disabled := opts.disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	focused := widget_focused(ctx, key, disabled)
	activated := !disabled && (sig.left_clicked || sig.activated || (focused && (ui.key_press(ctx, key, .Enter) || ui.key_press(ctx, key, .Space))))
	is_pressed := !disabled && sig.pressed
	if sig.hovering && !disabled {
		ui.cursor_request(ctx, .Hand)
	}

	act_col := opts.accent != 0 ? opts.accent : c.accent
	bg: ui.Packed_Color = 0
	bdr: ui.Packed_Color = 0
	fg := c.on_surface_dim
	if opts.active {
		bg = with_alpha(act_col, 42)
		bdr = with_alpha(act_col, 160)
		fg = act_col
	} else if is_pressed {
		bg = with_alpha(c.on_surface, 36)
		fg = c.on_surface
	} else if !disabled && sig.hovering {
		bg = with_alpha(c.on_surface, 22)
		fg = c.on_surface
	}

	sz := opts.size > 0 ? opts.size : ui.dp(ctx, 26)
	ipad := opts.icon_pad > 0 ? opts.icon_pad : ui.dp(ctx, 5)
	al := ui.frame_allocator(ctx)
	d := new(Icon_Button_Draw, al)
	d.draw = draw
	d.user = user
	d.focused = focused
	d.disabled = disabled
	d.bg = bg
	d.border = bdr
	d.fg = fg
	d.focus_ring = c.accent
	d.radius = ui.dp(ctx, theme.shapes.radius_s)
	d.icon_pad = ipad

	_ = ui.custom_draw(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fixed(sz),
		height    = ui.sizing_fixed(sz),
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{role = .Button, label = label, states = opts.active ? {.Checked} : {}},
	}, icon_button_draw_proc, d, loc)
	ui.debug_name_static(ctx, "icon_button", i32(len(ui.cur_tree(ctx).nodes) - 1), loc)

	out.clicked = activated
	out.hovering = sig.hovering
	out.pressed = is_pressed
	return out
}

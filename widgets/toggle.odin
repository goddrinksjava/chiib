package widgets

// The toggle: an animated pill switch with a circular thumb that slides
// between its off and on positions. The row (track + optional label) is
// the clickable, focusable key; Space/Enter toggles it while focused.

import ui "chiib:ui"
import t "chiib:text"

// Toggle_Style is a toggle's look. Lengths are physical Px (scaled by
// toggle_style_default/toggle_style_themed).
Toggle_Style :: struct {
	track_w, track_h, thumb_d, gap: ui.Px,
	track_off:     ui.Packed_Color,
	track_on:      ui.Packed_Color,
	track_border:  ui.Packed_Color,
	thumb_bg:      ui.Packed_Color,
	label_color:   ui.Packed_Color,
	font:          t.Font_Id,
	font_size:     ui.Px,
	half_life_ms:  f32,
}

// toggle declares an on/off switch bound to `value`, flipping it and
// returning true on the frame it is activated by click, or by Space/Enter
// while focused. Disabled scope blocks activation.
toggle :: proc(ctx: ^ui.Context, key: u64, label: string, value: ^bool, style: Toggle_Style = {}, loc := #caller_location) -> bool {
	assert(key != 0, "toggle requires a key")
	assert(value != nil, "toggle requires a value")
	sty := merge_style(style, toggle_style_default(ctx))
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	toggled := false
	if !disabled && (sig.left_clicked || sig.activated) {
		value^ = !value^
		toggled = true
	}
	if sig.hovering {
		ui.cursor_request(ctx, .Hand)
	}

	target: f32 = value^ ? 1.0 : 0.0
	k := ui.anim(ctx, key, target, sty.half_life_ms, 0.001)
	if k != target { ui.wake_next_frame(ctx) }
	inset := (sty.track_h - sty.thumb_d) * 0.5
	if inset < 0 { inset = 0 }
	track_col := blend_packed(sty.track_off, sty.track_on, k)

	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(), height = ui.sizing_fit(),
		clickable = true, focusable = true,
		gap = sty.gap, cross = .Center,
		sem = ui.Sem_Opts{
			role = .Check_Box,
			label = label,
			states = value^ ? ui.Sem_State{.Checked} : ui.Sem_State{},
		},
	})
	ui.debug_name_static(ctx, "toggle", loc = loc)
	focused := widget_focused(ctx, key, disabled)
	track_border := sty.track_border
	track_border_w: ui.Px = 0
	if track_border != 0 { track_border_w = ui.dp(ctx, 1) }
	if focused {
		track_border = current_theme_ptr(ctx).colors.accent
		track_border_w = max(track_border_w, ui.dp(ctx, 1.5))
	}
	ui.absolute(ctx, ui.Options{
		width = ui.sizing_fixed(sty.track_w),
		height = ui.sizing_fixed(sty.track_h),
		bg = track_col,
		border = track_border, border_w = track_border_w,
		radius = sty.track_h * 0.5,
		hit = .Ignore,
	})
	thumb_x := inset + ui.Px(f32(sty.track_w - sty.thumb_d - 2 * inset) * k)
	ui.box(ctx, ui.Options{
		width = ui.sizing_fixed(sty.thumb_d),
		height = ui.sizing_fixed(sty.thumb_d),
		bg = sty.thumb_bg,
		radius = sty.thumb_d * 0.5,
		fixed_pos = {thumb_x, inset},
		hit = .Ignore,
	})
	ui.end(ctx)
	if label != "" {
		ui.label(ctx, label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.label_color,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	return toggled
}

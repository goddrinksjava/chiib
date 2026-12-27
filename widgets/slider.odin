package widgets

// Continuous slider with pointer drag/click-to-jump, keyboard stepping,
// animated thumb scaling, and optional right-aligned value readout.

import "core:fmt"
import "core:math"
import ui "chiib:ui"
import t "chiib:text"

// Slider_Opts configures a slider's range, step size, and optional readout.
Slider_Opts :: struct {
	min:          f32,
	max:          f32,
	step:         f32,
	show_value:   bool,
	value_suffix: string,
}

// Slider_Style configures a slider's appearance. Lengths are physical Px.
Slider_Style :: struct {
	track_h:      ui.Px,
	thumb_d:      ui.Px,
	thumb_hot_d:  ui.Px,
	row_h:        ui.Px,
	gap:          ui.Px,
	track_bg:     ui.Packed_Color,
	fill_bg:      ui.Packed_Color,
	thumb_bg:     ui.Packed_Color,
	thumb_border: ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	value_color:  ui.Packed_Color,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// slider_style_themed returns a slider style derived from `theme`, scaled
// for `ctx`.
slider_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Slider_Style {
	c := theme.colors
	return Slider_Style{
		track_h      = ui.dp(ctx, 4),
		thumb_d      = ui.dp(ctx, 14),
		thumb_hot_d  = ui.dp(ctx, 17),
		row_h        = ui.dp(ctx, 24),
		gap          = ui.dp(ctx, theme.spacing.m),
		track_bg     = c.surface_hover,
		fill_bg      = c.accent,
		thumb_bg     = c.on_surface,
		thumb_border = c.accent,
		focus_ring   = c.accent,
		value_color  = c.on_surface_dim,
		font         = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.caption),
		half_life_ms = 1000.0 / 60.0,
	}
}

// slider_style_default resolves a slider style from active theme and style
// scopes.
slider_style_default :: proc(ctx: ^ui.Context) -> Slider_Style {
	theme := current_theme_ptr(ctx)
	st := slider_style_themed(ctx, theme)
	if v, ok := style_scope_text_color(ctx); ok { st.value_color = v }
	if v, ok := style_scope_background(ctx); ok { st.track_bg = v }
	return st
}

// slider declares a horizontal slider bound to `value` and returns true on
// frames where `value^` changes via pointer drag, click-to-jump, or keys.
slider :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^f32,
	opts: Slider_Opts,
	style: Slider_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "slider requires a key")
	assert(value != nil, "slider requires a value pointer")
	sty := merge_style(style, slider_style_default(ctx))
	disabled := ui.scope_disabled(ctx)

	lo := opts.min
	hi := opts.max
	if hi < lo { lo, hi = hi, lo }
	span := hi - lo
	step := opts.step
	if step <= 0 {
		step = span > 0 ? span / 100.0 : 1
	}

	cur := clamp(value^, lo, hi)
	changed := false
	track_key := ui.key_from(key, "track")
	sig := ui.signal(ctx, track_key)
	hovered := !disabled && (sig.hovering || sig.dragging)
	focused := widget_focused(ctx, track_key, disabled)

	if hovered {
		ui.cursor_request(ctx, sig.dragging ? .Grabbing : .Hand)
	}
	if sig.dragging {
		ui.drag_consume(ctx, track_key)
	}

	if !disabled && span > 0 {
		// Pointer click or continuous drag maps pointer X onto track rect.
		pointer_hit := sig.dragging || sig.left_clicked
		if pointer_hit {
			if tr, ok := ui.last_rect(ctx, track_key); ok && tr.w > 0 {
				pad_r := f32(sty.thumb_d) * 0.5
				usable := max(f32(tr.w) - 2 * pad_r, 1)
				px := f32(ctx.mouse.x)
				if sig.left_clicked && !sig.dragging {
					px = f32(sig.press_pos.x)
				}
				frac := clamp((px - (f32(tr.x) + pad_r)) / usable, 0, 1)
				raw := lo + frac * span
				next := opts.step > 0 ? clamp(lo + math.round((raw - lo) / opts.step) * opts.step, lo, hi) : raw
				if next != cur {
					cur = next
					changed = true
				}
			}
		}

		// Keyboard stepping while focused.
		if focused {
			if ui.key_press(ctx, track_key, .Left, 0, 0) || ui.key_press(ctx, track_key, .Down, 0, 0) {
				next := clamp(cur - step, lo, hi)
				if next != cur { cur = next; changed = true }
			}
			if ui.key_press(ctx, track_key, .Right, 0, 0) || ui.key_press(ctx, track_key, .Up, 0, 0) {
				next := clamp(cur + step, lo, hi)
				if next != cur { cur = next; changed = true }
			}
			if ui.key_press(ctx, track_key, .Page_Down, 0, 0) {
				next := clamp(cur - 10 * step, lo, hi)
				if next != cur { cur = next; changed = true }
			}
			if ui.key_press(ctx, track_key, .Page_Up, 0, 0) {
				next := clamp(cur + 10 * step, lo, hi)
				if next != cur { cur = next; changed = true }
			}
			if ui.key_press(ctx, track_key, .Home, 0, 0) {
				if lo != cur { cur = lo; changed = true }
			}
			if ui.key_press(ctx, track_key, .End, 0, 0) {
				if hi != cur { cur = hi; changed = true }
			}
		}
	}

	if changed {
		value^ = cur
	}

	frac: f32 = span > 0 ? clamp((cur - lo) / span, 0, 1) : 0
	hot_target: f32 = hovered ? 1.0 : 0.0
	hk := ui.anim(ctx, ui.key_from(key, "hot"), hot_target, sty.half_life_ms, 0.005)
	if hk != hot_target { ui.wake_next_frame(ctx) }

	val_str := ""
	if opts.show_value {
		buf := make([]u8, 48, ui.frame_allocator(ctx))
		if opts.value_suffix != "" {
			val_str = fmt.bprintf(buf, "%.2f %s", cur, opts.value_suffix)
		} else {
			val_str = fmt.bprintf(buf, "%.2f", cur)
		}
	}

	if disabled { ui.push_alpha(ctx, 0.45) }
	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		gap = sty.gap,
		cross = .Center,
	})
	ui.debug_name_static(ctx, "slider", loc = loc)

	// Track container uses custom draw for crisp pixel alignment of rail,
	// accent fill, and animated thumb independent of previous-frame width.
	Draw_Data :: struct {
		frac:         f32,
		hk:           f32,
		focused:      bool,
		track_h:      ui.Px,
		thumb_d:      ui.Px,
		thumb_hot_d:  ui.Px,
		track_bg:     ui.Packed_Color,
		fill_bg:      ui.Packed_Color,
		thumb_bg:     ui.Packed_Color,
		thumb_border: ui.Packed_Color,
		focus_ring:   ui.Packed_Color,
	}
	dd := Draw_Data{
		frac         = frac,
		hk           = hk,
		focused      = focused,
		track_h      = sty.track_h,
		thumb_d      = sty.thumb_d,
		thumb_hot_d  = sty.thumb_hot_d,
		track_bg     = sty.track_bg,
		fill_bg      = sty.fill_bg,
		thumb_bg     = sty.thumb_bg,
		thumb_border = sty.thumb_border,
		focus_ring   = sty.focus_ring,
	}
	draw_slider := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		w := f32(rect.w)
		h := f32(rect.h)
		pad_r := f32(d.thumb_d) * 0.5
		usable := max(w - 2 * pad_r, 0)
		cy := h * 0.5
		th := f32(d.track_h)
		tr := th * 0.5
		radii := [4]f32{tr, tr, tr, tr}
		rail := ui.Rect{ui.Px(pad_r), ui.Px(cy - tr), ui.Px(usable), ui.Px(th)}
		ui.dl_rect(dl, rail, ui.linear(d.track_bg), radii)
		fill_w := usable * d.frac
		if fill_w > 0 {
			fill_rc := ui.Rect{ui.Px(pad_r), ui.Px(cy - tr), ui.Px(fill_w), ui.Px(th)}
			ui.dl_rect(dl, fill_rc, ui.linear(d.fill_bg), radii)
		}
		td := f32(d.thumb_d) + (f32(d.thumb_hot_d) - f32(d.thumb_d)) * d.hk
		cx := pad_r + fill_w
		bcol := d.focused ? d.focus_ring : d.thumb_border
		bw: f32 = d.focused ? 2.0 : 1.0
		ui.dl_circle(dl, ui.Vec2{ui.Px(cx), ui.Px(cy)}, ui.Px(td * 0.5), ui.linear(d.thumb_bg), ui.Stroke{color = ui.linear(bcol), width = ui.Px(bw)})
	}

	sem_val := ""
	{
		vbuf := make([]u8, 32, ui.frame_allocator(ctx))
		sem_val = fmt.bprintf(vbuf, "%.2f", cur)
	}
	ui.custom_draw_val(ctx, ui.Options{
		key = track_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		clickable = !disabled,
		focusable = !disabled,
		sem = ui.Sem_Opts{
			role = .Slider,
			label = "Slider",
			value = sem_val,
			states = disabled ? ui.Sem_State{.Disabled} : ui.Sem_State{},
		},
	}, draw_slider, dd)

	if opts.show_value {
		ui.label(ctx, val_str, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.value_color,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	if disabled { ui.pop_alpha(ctx) }
	return changed
}

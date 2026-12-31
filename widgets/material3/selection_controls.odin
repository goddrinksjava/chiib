package material3

// Material 3 selection & range controls: Checkbox (binary & tristate), Radio,
// and Slider with state layers, spring motion, and keyboard support.

import "core:math"
import ui "chiib:ui"
import r "chiib:render"

// Checkbox_State represents a Material 3 tri-state checkbox value.
Checkbox_State :: enum u8 {
	Unchecked,
	Checked,
	Indeterminate,
}

// checkbox declares a Material 3 checkbox bound to `checked^`; returns true on
// the frame its value changes.
checkbox :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	checked: ^bool,
	disabled := false,
	loc := #caller_location,
) -> bool {
	if checked == nil { return false }
	st: Checkbox_State = checked^ ? .Checked : .Unchecked
	if checkbox_tristate(ctx, key, label, &st, disabled, loc) {
		checked^ = (st == .Checked)
		return true
	}
	return false
}

// checkbox_tristate declares a Material 3 tri-state checkbox; clicking cycles
// Unchecked/Indeterminate -> Checked -> Unchecked.
checkbox_tristate :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	state: ^Checkbox_State,
	disabled := false,
	loc := #caller_location,
) -> bool {
	if state == nil { return false }
	scheme := current_scheme(ctx)
	dis := disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	changed := false
	if !dis && (sig.left_clicked || sig.activated) {
		state^ = (state^ == .Checked) ? .Unchecked : .Checked
		changed = true
	}
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }

	active := state^ != .Unchecked
	fill_t := spring(ctx, key ~ u64(0x4D335F43425F464C), active ? 1.0 : 0.0, .Spatial_Fast, 0.01)
	box_bg := lerp_packed_color(0, scheme.primary, fill_t)
	box_bdr := lerp_packed_color(scheme.on_surface_variant, scheme.primary, fill_t)
	mark_col := scheme.on_primary
	halo_ink := active ? scheme.primary : scheme.on_surface
	if dis {
		box_bg = active ? with_alpha_muted(scheme.on_surface) : 0
		box_bdr = with_alpha_muted(scheme.on_surface)
		mark_col = scheme.surface
	}
	halo_bg := state_layer_bg(ctx, key, 0, halo_ink, sig, dis)

	sem_st: ui.Sem_State
	if state^ == .Checked { sem_st += {.Checked} }
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 40)),
		gap       = ui.dp(ctx, 8),
		cross     = .Center,
		clickable = !dis,
		focusable = !dis,
		sem       = ui.Sem_Opts{role = .Check_Box, label = label, states = sem_st},
	}, loc) {
		halo := ui.row(ctx, ui.Options{
			width   = ui.fixed(ui.dp(ctx, 40)),
			height  = ui.fixed(ui.dp(ctx, 40)),
			bg      = halo_bg,
			radius  = ui.dp(ctx, 20),
			justify = .Center,
			cross   = .Center,
			hit     = .Ignore,
		})
		ripple_attach(ctx, halo, key, halo_ink, sig, dis)
		if ui.row_scope(ctx, ui.Options{
			width    = ui.fixed(ui.dp(ctx, 18)),
			height   = ui.fixed(ui.dp(ctx, 18)),
			bg       = box_bg,
			border   = box_bdr,
			border_w = ui.dp(ctx, 2),
			radius   = ui.dp(ctx, 2),
			justify  = .Center,
			cross    = .Center,
			hit      = .Ignore,
		}) {
			if state^ == .Checked {
				ui.label(ctx, "✓", ui.Options{font_size = ui.dp(ctx, 13), text_color = mark_col, hit = .Ignore})
			} else if state^ == .Indeterminate {
				ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 10)), height = ui.fixed(ui.dp(ctx, 2)), bg = mark_col, hit = .Ignore})
			}
		}
		ui.end(ctx)
		if len(label) > 0 {
			text(ctx, label, .Body_Large, {color = dis ? with_alpha_muted(scheme.on_surface) : scheme.on_surface})
		}
		ui.debug_name_static(ctx, "material3.checkbox", loc = loc)
	}
	return changed
}

@(private = "file")
RADIO_DOT_SALT :: u64(0x4D335F524144494F)

// radio declares a Material 3 radio button with spring-animated inner dot.
// Returns true when clicked or activated while unselected.
radio :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	selected: bool,
	disabled := false,
	loc := #caller_location,
) -> bool {
	scheme := current_scheme(ctx)
	dis := disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	picked := !dis && !selected && (sig.left_clicked || sig.activated)
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }

	ring_col := selected ? scheme.primary : scheme.on_surface_variant
	if dis { ring_col = with_alpha_muted(scheme.on_surface) }
	halo_bg := state_layer_bg(ctx, key, 0, ring_col, sig, dis)
	dot_t := spring(ctx, key ~ RADIO_DOT_SALT, selected ? 1.0 : 0.0, .Spatial_Fast, 0.01)

	sem_st: ui.Sem_State
	if selected { sem_st += {.Checked} }
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 40)),
		gap       = ui.dp(ctx, 8),
		cross     = .Center,
		clickable = !dis,
		focusable = !dis,
		sem       = ui.Sem_Opts{role = .Radio, label = label, states = sem_st},
	}, loc) {
		halo := ui.row(ctx, ui.Options{
			width   = ui.fixed(ui.dp(ctx, 40)),
			height  = ui.fixed(ui.dp(ctx, 40)),
			bg      = halo_bg,
			radius  = ui.dp(ctx, 20),
			justify = .Center,
			cross   = .Center,
			hit     = .Ignore,
		})
		ripple_attach(ctx, halo, key, ring_col, sig, dis)
		if ui.row_scope(ctx, ui.Options{
			width    = ui.fixed(ui.dp(ctx, 20)),
			height   = ui.fixed(ui.dp(ctx, 20)),
			border   = ring_col,
			border_w = ui.dp(ctx, 2),
			radius   = ui.dp(ctx, 10),
			justify  = .Center,
			cross    = .Center,
			hit      = .Ignore,
		}) {
			if dot_t > 0.02 {
				d := ui.dp(ctx, 10 * clamp(dot_t, 0, 1.2))
				ui.box(ctx, ui.Options{
					width  = ui.fixed(d),
					height = ui.fixed(d),
					bg     = ring_col,
					radius = d * 0.5,
					hit    = .Ignore,
				})
			}
		}
		ui.end(ctx)
		if len(label) > 0 {
			text(ctx, label, .Body_Large, {color = dis ? with_alpha_muted(scheme.on_surface) : scheme.on_surface})
		}
		ui.debug_name_static(ctx, "material3.radio", loc = loc)
	}
	return picked
}

// Slider_Opts configures a Material 3 slider.
Slider_Opts :: struct {
	min:      f32,
	max:      f32,
	steps:    i32, // 0 = continuous; >0 = discrete divisions
	disabled: bool,
	width:    ui.Sizing,
	label:    string,
}

@(private = "file")
Slider_Draw :: struct {
	frac:          f32,
	active_col:    r.Color,
	inactive_col:  r.Color,
	thumb_col:     r.Color,
	halo_col:      r.Color,
	track_h:       f32,
	thumb_r:       f32,
	halo_r:        f32,
	steps:         i32,
}

@(private = "file")
slider_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Slider_Draw)user
	if d == nil || box.w <= 0 || box.h <= 0 { return }
	pad := ui.Px(d.thumb_r)
	track_x := box.x + pad
	track_w := max(box.w - pad * 2, ui.Px(1))
	cy := box.y + box.h * 0.5
	th := ui.Px(d.track_h)
	ty := cy - th * 0.5
	rr := [4]f32{d.track_h * 0.5, d.track_h * 0.5, d.track_h * 0.5, d.track_h * 0.5}

	// Inactive track
	ui.dl_rect(dl, ui.Rect{x = track_x, y = ty, w = track_w, h = th}, d.inactive_col, rr)
	// Active track
	active_w := ui.Px(f32(track_w) * clamp(d.frac, 0, 1))
	if active_w > 0 {
		ui.dl_rect(dl, ui.Rect{x = track_x, y = ty, w = active_w, h = th}, d.active_col, rr)
	}
	// Discrete step ticks
	if d.steps > 1 {
		for i in 0..=d.steps {
			tf := f32(i) / f32(d.steps)
			tx := track_x + ui.Px(f32(track_w) * tf)
			tick_col := tf <= d.frac ? d.inactive_col : d.active_col
			ui.dl_circle(dl, ui.Vec2{tx, cy}, ui.Px(d.track_h * 0.25), tick_col)
		}
	}
	// State-layer halo & thumb
	cx := track_x + active_w
	if d.halo_col.a > 0.002 {
		ui.dl_circle(dl, ui.Vec2{cx, cy}, ui.Px(d.halo_r), d.halo_col)
	}
	ui.dl_circle(dl, ui.Vec2{cx, cy}, ui.Px(d.thumb_r), d.thumb_col)
}

// slider declares a Material 3 slider bound to `value^` in `[opts.min, opts.max]`.
// Returns true on frames where `value^` changes via pointer drag or arrow keys.
slider :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^f32,
	opts: Slider_Opts = {min = 0, max = 1},
	loc := #caller_location,
) -> bool {
	if value == nil { return false }
	scheme := current_scheme(ctx)
	dis := opts.disabled || ui.scope_disabled(ctx)
	lo := opts.min
	hi := opts.max
	if hi <= lo { hi = lo + 1 }

	sig := ui.signal(ctx, key)
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }
	changed := false

	// Pointer press / drag updates value from last_rect.
	if !dis && (sig.pressed || sig.dragging) {
		if pr, ok := ui.last_rect(ctx, key); ok && pr.w > 0 {
			pad := ui.dp(ctx, 10)
			tw := max(f32(pr.w - pad * 2), f32(1))
			px := sig.dragging ? sig.origin.x + sig.offset.x : sig.press_pos.x
			f := clamp((f32(px - pr.x - pad)) / tw, 0, 1)
			if opts.steps > 0 {
				f = math.round_f32(f * f32(opts.steps)) / f32(opts.steps)
			}
			nv := lo + f * (hi - lo)
			if nv != value^ {
				value^ = nv
				changed = true
			}
		}
	}

	// Keyboard Left/Right stepping when focused.
	if !dis && ui.focus_visible(ctx, key) {
		step := opts.steps > 0 ? (hi - lo) / f32(opts.steps) : (hi - lo) * 0.05
		if ui.key_take(ctx, .Left, 0, 0) || ui.key_take(ctx, .Down, 0, 0) {
			nv := clamp(value^ - step, lo, hi)
			if nv != value^ { value^ = nv; changed = true }
		}
		if ui.key_take(ctx, .Right, 0, 0) || ui.key_take(ctx, .Up, 0, 0) {
			nv := clamp(value^ + step, lo, hi)
			if nv != value^ { value^ = nv; changed = true }
		}
	}

	value^ = clamp(value^, lo, hi)
	frac := (value^ - lo) / (hi - lo)
	// Effective `value^` updates immediately; visual thumb smoothly springs on
	// stepped/keyboard jumps while staying crisp during continuous drag.
	vis_frac := (sig.dragging && opts.steps <= 0) ? frac : spring(ctx, key ~ u64(0x4D335F534C5F4652), frac, .Spatial_Fast, 0.002)
	halo_a := state_layer_alpha(ctx, key, sig, dis)
	act_p := dis ? with_alpha_muted(scheme.on_surface) : scheme.primary
	inact_p := scheme.surface_container_highest
	act_c := r.packed_srgb(u32(act_p))
	halo_c := r.Color{act_c.r, act_c.g, act_c.b, halo_a}

	draw := Slider_Draw{
		frac         = vis_frac,
		active_col   = act_c,
		inactive_col = r.packed_srgb(u32(inact_p)),
		thumb_col    = act_c,
		halo_col     = halo_c,
		track_h      = f32(ui.dp(ctx, 4)),
		thumb_r      = f32(ui.dp(ctx, 10)),
		halo_r       = f32(ui.dp(ctx, 20)),
		steps        = opts.steps,
	}
	w := opts.width.kind == .Fit && opts.width.value == 0 ? ui.fill() : opts.width
	ui.custom_draw_val(ctx, ui.Options{
		key       = key,
		width     = w,
		height    = ui.fixed(ui.dp(ctx, 40)),
		clickable = !dis,
		focusable = !dis,
		sem       = ui.Sem_Opts{role = .Slider, label = opts.label},
	}, slider_draw_cb, draw, loc)
	ui.debug_name_static(ctx, "material3.slider", loc = loc)
	return changed
}

@(private = "file")
Range_Slider_Draw :: struct {
	lo_frac:      f32,
	hi_frac:      f32,
	active_col:   r.Color,
	inactive_col: r.Color,
	thumb_col:    r.Color,
	halo_col:     r.Color,
	track_h:      f32,
	thumb_r:      f32,
	halo_r:       f32,
	active_thumb: i32, // 0 = none, 1 = lo, 2 = hi
}

@(private = "file")
range_slider_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Range_Slider_Draw)user
	if d == nil || box.w <= 0 || box.h <= 0 { return }
	pad := ui.Px(d.thumb_r)
	track_x := box.x + pad
	track_w := max(box.w - pad * 2, ui.Px(1))
	cy := box.y + box.h * 0.5
	th := ui.Px(d.track_h)
	ty := cy - th * 0.5
	rr := [4]f32{d.track_h * 0.5, d.track_h * 0.5, d.track_h * 0.5, d.track_h * 0.5}

	ui.dl_rect(dl, ui.Rect{x = track_x, y = ty, w = track_w, h = th}, d.inactive_col, rr)
	x_lo := track_x + ui.Px(f32(track_w) * clamp(d.lo_frac, 0, 1))
	x_hi := track_x + ui.Px(f32(track_w) * clamp(d.hi_frac, 0, 1))
	if x_hi > x_lo {
		ui.dl_rect(dl, ui.Rect{x = x_lo, y = ty, w = x_hi - x_lo, h = th}, d.active_col, rr)
	}
	if d.halo_col.a > 0.002 {
		hx := d.active_thumb == 2 ? x_hi : x_lo
		ui.dl_circle(dl, ui.Vec2{hx, cy}, ui.Px(d.halo_r), d.halo_col)
	}
	ui.dl_circle(dl, ui.Vec2{x_lo, cy}, ui.Px(d.thumb_r), d.thumb_col)
	ui.dl_circle(dl, ui.Vec2{x_hi, cy}, ui.Px(d.thumb_r), d.thumb_col)
}

// range_slider declares a Material 3 two-thumb range slider bound to
// `lo_val^..hi_val^` within `[opts.min, opts.max]`. Dragging grabs the nearer
// thumb and clamps `lo_val^ <= hi_val^`. Returns true when either end changes.
range_slider :: proc(
	ctx: ^ui.Context,
	key: u64,
	lo_val, hi_val: ^f32,
	opts: Slider_Opts = {min = 0, max = 1},
	loc := #caller_location,
) -> bool {
	if lo_val == nil || hi_val == nil { return false }
	scheme := current_scheme(ctx)
	dis := opts.disabled || ui.scope_disabled(ctx)
	lo := opts.min
	hi := opts.max
	if hi <= lo { hi = lo + 1 }

	sig := ui.signal(ctx, key)
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }
	changed := false
	active_thumb: i32 = 0

	if !dis && (sig.pressed || sig.dragging) {
		if pr, ok := ui.last_rect(ctx, key); ok && pr.w > 0 {
			pad := ui.dp(ctx, 10)
			tw := max(f32(pr.w - pad * 2), f32(1))
			px := sig.dragging ? sig.origin.x + sig.offset.x : sig.press_pos.x
			f := clamp((f32(px - pr.x - pad)) / tw, 0, 1)
			if opts.steps > 0 {
				f = math.round_f32(f * f32(opts.steps)) / f32(opts.steps)
			}
			nv := lo + f * (hi - lo)
			d_lo := abs(nv - lo_val^)
			d_hi := abs(nv - hi_val^)
			if d_lo <= d_hi {
				active_thumb = 1
				clamped := min(nv, hi_val^)
				if clamped != lo_val^ { lo_val^ = clamped; changed = true }
			} else {
				active_thumb = 2
				clamped := max(nv, lo_val^)
				if clamped != hi_val^ { hi_val^ = clamped; changed = true }
			}
		}
	}

	lo_val^ = clamp(lo_val^, lo, hi)
	hi_val^ = clamp(hi_val^, lo_val^, hi)
	lo_f := (lo_val^ - lo) / (hi - lo)
	hi_f := (hi_val^ - lo) / (hi - lo)
	vis_lo := (sig.dragging && opts.steps <= 0) ? lo_f : spring(ctx, key ~ u64(0x4D335F52535F4C4F), lo_f, .Spatial_Fast, 0.002)
	vis_hi := (sig.dragging && opts.steps <= 0) ? hi_f : spring(ctx, key ~ u64(0x4D335F52535F4849), hi_f, .Spatial_Fast, 0.002)

	halo_a := state_layer_alpha(ctx, key, sig, dis)
	act_p := dis ? with_alpha_muted(scheme.on_surface) : scheme.primary
	act_c := r.packed_srgb(u32(act_p))
	draw := Range_Slider_Draw{
		lo_frac      = vis_lo,
		hi_frac      = vis_hi,
		active_col   = act_c,
		inactive_col = r.packed_srgb(u32(scheme.surface_container_highest)),
		thumb_col    = act_c,
		halo_col     = r.Color{act_c.r, act_c.g, act_c.b, halo_a},
		track_h      = f32(ui.dp(ctx, 4)),
		thumb_r      = f32(ui.dp(ctx, 10)),
		halo_r       = f32(ui.dp(ctx, 20)),
		active_thumb = active_thumb,
	}
	w := opts.width.kind == .Fit && opts.width.value == 0 ? ui.fill() : opts.width
	ui.custom_draw_val(ctx, ui.Options{
		key       = key,
		width     = w,
		height    = ui.fixed(ui.dp(ctx, 40)),
		clickable = !dis,
		focusable = !dis,
		sem       = ui.Sem_Opts{role = .Slider, label = opts.label},
	}, range_slider_draw_cb, draw, loc)
	ui.debug_name_static(ctx, "material3.range_slider", loc = loc)
	return changed
}

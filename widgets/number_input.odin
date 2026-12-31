package widgets

// Composable fixed-point numeric input with optional drag-to-scrub, magnetic
// detent latching, opt-in pointer-lock relative dragging, click/Enter inline
// text editing, Up/Down arrow stepping, and custom left/right UI slots.

import "core:math"
import "core:strings"
import ui "chiib:ui"
import t "chiib:text"

// Number_Input_Format_Proc formats a fixed-point `raw` value (scaled by
// 10^decimals) into `buf` without heap allocation.
Number_Input_Format_Proc :: #type proc(buf: []u8, raw: i64, decimals: u8, user: rawptr) -> string

// Number_Input_Parse_Proc parses user-entered text into a fixed-point `i64`
// scaled by 10^decimals.
Number_Input_Parse_Proc :: #type proc(text: string, decimals: u8, user: rawptr) -> (i64, bool)

// Number_Input_Slot_Proc declares arbitrary child UI inside the left or right
// slot of a number_input (e.g. an icon, label, reset button, or stepper).
Number_Input_Slot_Proc :: #type proc(ctx: ^ui.Context, user: rawptr)

// Number_Input_Opts configures fixed-point precision, bounds, stepping,
// magnetic latching, pointer lock, formatting, and custom left/right slots.
// All numeric values (`min_val`, `max_val`, `step`, `latch_step`,
// `latch_origin`) are in scaled fixed-point units (value * 10^decimals).
Number_Input_Opts :: struct {
	decimals:             u8, // 0..9 (0 = integer, 2 = hundredths, etc.)
	has_min:              bool,
	min_val:              i64,
	has_max:              bool,
	max_val:              i64,
	step:                 i64, // Up/Down arrow step in fixed-point units (<= 0 -> 1)
	speed:                f64, // drag LSBs per logical dp (<= 0 -> 1.0)
	no_drag:              bool, // disable horizontal drag scrubbing
	pointer_lock:         bool, // opt-in: lock OS pointer & use relative deltas while dragging
	latch_step:           i64, // magnetic detent spacing in fixed-point units (<= 0 -> disabled)
	latch_origin:         i64, // anchor offset for latch points (default 0)
	latch_resistance_dp:  f32, // logical dp push required to unlatch (<= 0 -> 12.0)
	latch_bypass_mods:    u32, // modifier mask disabling latch (0 -> ui.Mods_Alt)
	disable_latch_bypass: bool,
	value_align:          Maybe(ui.Text_Align), // nil -> .Center
	show_fill:            bool, // subtle progress fill when has_min && has_max
	sem_label:            string,
	left_slot:            Number_Input_Slot_Proc,
	right_slot:           Number_Input_Slot_Proc,
	format_proc:          Number_Input_Format_Proc,
	parse_proc:           Number_Input_Parse_Proc,
	user:                 rawptr,
}

// Number_Input_State holds persistent drag, latch, and inline-edit state for
// a number_input widget. Call number_input_state_destroy on shutdown.
Number_Input_State :: struct {
	dragging:       bool,
	last_mouse_x:   ui.Px,
	sub_lsb:        f64,
	latched:        bool,
	latch_val:      i64,
	latch_accum_dp: f32,
	editing:        bool,
	edit_saved:     i64,
	input:          Text_Input_State,
}

// Number_Input_Style configures colors, typography, and geometry for
// number_input. Lengths are physical Px.
Number_Input_Style :: struct {
	bg:           ui.Packed_Color,
	bg_hover:     ui.Packed_Color,
	bg_active:    ui.Packed_Color,
	fill_bg:      ui.Packed_Color,
	border:       ui.Packed_Color,
	border_hover: ui.Packed_Color,
	border_focus: ui.Packed_Color,
	border_latch: ui.Packed_Color,
	text_color:   ui.Packed_Color,
	border_w:     ui.Px,
	radius:       ui.Px,
	height:       ui.Px,
	pad_x:        ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
	input:        Text_Input_Style,
}

// number_input_state_destroy releases heap memory owned by `st` (its inline
// text-input buffer).
number_input_state_destroy :: proc(st: ^Number_Input_State) {
	if st == nil { return }
	delete(st.input.text)
	st^ = {}
}

// fixed_scale returns 10^decimals for decimals in 0..9 (clamped at 9).
fixed_scale :: proc(decimals: u8) -> i64 {
	d := min(decimals, u8(9))
	s: i64 = 1
	for _ in 0..<d { s *= 10 }
	return s
}

// fixed_from_f64 converts a floating-point value to fixed-point scaled by
// 10^decimals, rounding to nearest.
fixed_from_f64 :: proc(v: f64, decimals: u8) -> i64 {
	return i64(math.round(v * f64(fixed_scale(decimals))))
}

// fixed_to_f64 converts a fixed-point `raw` value scaled by 10^decimals back
// to f64.
fixed_to_f64 :: proc(raw: i64, decimals: u8) -> f64 {
	return f64(raw) / f64(fixed_scale(decimals))
}

// fixed_format writes the exact decimal representation of `raw` (scaled by
// 10^decimals) into `buf` without floating-point rounding or heap allocation.
fixed_format :: proc(buf: []u8, raw: i64, decimals: u8) -> string {
	if len(buf) == 0 { return "" }
	dec := int(min(decimals, u8(9)))
	neg := raw < 0
	mag: u64 = raw < 0 ? u64(-(raw + 1)) + 1 : u64(raw)

	tmp: [32]u8
	n := 0
	if mag == 0 {
		tmp[n] = '0'
		n += 1
	} else {
		for mag > 0 {
			tmp[n] = u8('0' + (mag % 10))
			mag /= 10
			n += 1
		}
	}
	for n <= dec {
		tmp[n] = '0'
		n += 1
	}

	pos := 0
	if neg && pos < len(buf) {
		buf[pos] = '-'
		pos += 1
	}
	for i := n - 1; i >= dec; i -= 1 {
		if pos < len(buf) {
			buf[pos] = tmp[i]
			pos += 1
		}
	}
	if dec > 0 && pos < len(buf) {
		buf[pos] = '.'
		pos += 1
		for i := dec - 1; i >= 0; i -= 1 {
			if pos < len(buf) {
				buf[pos] = tmp[i]
				pos += 1
			}
		}
	}
	return string(buf[:pos])
}

// fixed_parse parses an exact decimal string into a fixed-point `i64` scaled
// by 10^decimals. Extra fractional digits round half-up; rejects empty or
// non-numeric strings.
fixed_parse :: proc(text: string, decimals: u8) -> (i64, bool) {
	s := strings.trim_space(text)
	if len(s) == 0 { return 0, false }
	dec := int(min(decimals, u8(9)))
	idx := 0
	neg := false
	if s[idx] == '-' {
		neg = true
		idx += 1
	} else if s[idx] == '+' {
		idx += 1
	}
	if idx >= len(s) { return 0, false }

	int_part: i64 = 0
	saw_digit := false
	for idx < len(s) && s[idx] >= '0' && s[idx] <= '9' {
		saw_digit = true
		d := i64(s[idx] - '0')
		if int_part > (max(i64) - d) / 10 { return 0, false }
		int_part = int_part * 10 + d
		idx += 1
	}

	frac_part: i64 = 0
	frac_digits := 0
	round_up := false
	if idx < len(s) && s[idx] == '.' {
		idx += 1
		for idx < len(s) && s[idx] >= '0' && s[idx] <= '9' {
			saw_digit = true
			d := i64(s[idx] - '0')
			if frac_digits < dec {
				frac_part = frac_part * 10 + d
				frac_digits += 1
			} else if frac_digits == dec {
				if d >= 5 { round_up = true }
				frac_digits += 1
			}
			idx += 1
		}
	}
	if !saw_digit || idx != len(s) { return 0, false }
	for frac_digits < dec {
		frac_part *= 10
		frac_digits += 1
	}
	scale := fixed_scale(u8(dec))
	if int_part > (max(i64) - frac_part - (round_up ? 1 : 0)) / scale {
		return 0, false
	}
	mag := int_part * scale + frac_part + (round_up ? 1 : 0)
	if neg { return -mag, true }
	return mag, true
}

@(private = "file")
floor_div_i64 :: proc(a, b: i64) -> i64 {
	q := a / b
	r := a % b
	if r != 0 && ((r < 0) != (b < 0)) { q -= 1 }
	return q
}

@(private = "file")
ceil_div_i64 :: proc(a, b: i64) -> i64 {
	q := a / b
	r := a % b
	if r != 0 && ((r < 0) == (b < 0)) { q += 1 }
	return q
}

@(private = "file")
number_input_clamp :: proc(raw: i64, opts: Number_Input_Opts) -> i64 {
	v := raw
	if opts.has_min && v < opts.min_val { v = opts.min_val }
	if opts.has_max && v > opts.max_val { v = opts.max_val }
	return v
}

// number_input_apply_delta advances a fixed-point `raw` value by `dx_dp`
// logical pixels, applying magnetic latch (detent) hold/release semantics
// unless `bypass_latch` is true or `opts.latch_step <= 0`.
number_input_apply_delta :: proc(
	raw: i64,
	st: ^Number_Input_State,
	dx_dp: f32,
	opts: Number_Input_Opts,
	bypass_latch := false,
) -> i64 {
	if st == nil || dx_dp == 0 { return number_input_clamp(raw, opts) }
	speed := opts.speed > 0 ? opts.speed : 1.0
	res_dp := opts.latch_resistance_dp > 0 ? opts.latch_resistance_dp : 12.0

	if opts.latch_step <= 0 || bypass_latch {
		st.latched = false
		st.latch_accum_dp = 0
		st.sub_lsb += f64(dx_dp) * speed
		steps := i64(math.trunc(st.sub_lsb))
		st.sub_lsb -= f64(steps)
		return number_input_clamp(raw + steps, opts)
	}

	cur := raw
	rem_dp := dx_dp
	for _ in 0..<8 {
		if rem_dp == 0 { break }
		if st.latched {
			st.latch_accum_dp += rem_dp
			rem_dp = 0
			if math.abs(st.latch_accum_dp) < res_dp {
				cur = st.latch_val
				break
			}
			sign: f32 = st.latch_accum_dp > 0 ? 1 : -1
			overflow := st.latch_accum_dp - sign * res_dp
			cur = st.latch_val
			st.latched = false
			st.latch_accum_dp = 0
			st.sub_lsb = 0
			rem_dp = overflow
			continue
		}

		st.sub_lsb += f64(rem_dp) * speed
		rem_dp = 0
		steps := i64(math.trunc(st.sub_lsb))
		st.sub_lsb -= f64(steps)
		next := cur + steps
		if steps > 0 {
			k := floor_div_i64(cur - opts.latch_origin, opts.latch_step) + 1
			target := opts.latch_origin + k * opts.latch_step
			if next >= target {
				leftover_lsb := f64(next - target) + st.sub_lsb
				leftover_dp := f32(leftover_lsb / speed)
				cur = target
				st.latched = true
				st.latch_val = target
				st.latch_accum_dp = leftover_dp
				st.sub_lsb = 0
				if st.latch_accum_dp >= res_dp {
					continue
				}
				break
			}
		} else if steps < 0 {
			k := ceil_div_i64(cur - opts.latch_origin, opts.latch_step) - 1
			target := opts.latch_origin + k * opts.latch_step
			if next <= target {
				leftover_lsb := f64(next - target) + st.sub_lsb
				leftover_dp := f32(leftover_lsb / speed)
				cur = target
				st.latched = true
				st.latch_val = target
				st.latch_accum_dp = leftover_dp
				st.sub_lsb = 0
				if st.latch_accum_dp <= -res_dp {
					continue
				}
				break
			}
		}
		cur = next
		break
	}

	clamped := number_input_clamp(cur, opts)
	if clamped != cur {
		st.latched = false
		st.latch_accum_dp = 0
		st.sub_lsb = 0
	}
	return clamped
}

// number_input_style_themed returns a number input style derived from `theme`,
// scaled for `ctx`.
number_input_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Number_Input_Style {
	c := theme.colors
	return Number_Input_Style{
		bg           = c.field,
		bg_hover     = c.surface_hover,
		bg_active    = c.surface_selected,
		fill_bg      = ui.Packed_Color((u32(c.accent) & 0x00FFFFFF) | (u32(52) << 24)),
		border       = c.border,
		border_hover = c.border_hover,
		border_focus = c.accent,
		border_latch = c.ok,
		text_color   = c.on_surface,
		border_w     = ui.dp(ctx, theme.shapes.border_w),
		radius       = ui.dp(ctx, theme.shapes.radius_s),
		height       = ui.dp(ctx, 28),
		pad_x        = ui.dp(ctx, theme.spacing.s),
		font         = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		input        = text_input_style_themed(ctx, theme),
	}
}

// number_input_style_default resolves a number input style from active theme
// and style scopes.
number_input_style_default :: proc(ctx: ^ui.Context) -> Number_Input_Style {
	theme := current_theme_ptr(ctx)
	st := number_input_style_themed(ctx, theme)
	apply_scope_overrides(ctx, bg = &st.bg, border = &st.border, text_color = &st.text_color, radius = &st.radius)
	st.input = text_input_style_default(ctx)
	return st
}

@(private = "file")
number_input_set_edit_text :: proc(st: ^Number_Input_State, s: string) {
	clear(&st.input.text)
	append(&st.input.text, s)
	st.input.anchor = 0
	st.input.head = i32(len(st.input.text))
}

@(private = "file")
number_input_format_buf :: proc(buf: []u8, raw: i64, opts: Number_Input_Opts) -> string {
	if opts.format_proc != nil {
		return opts.format_proc(buf, raw, opts.decimals, opts.user)
	}
	return fixed_format(buf, raw, opts.decimals)
}

@(private = "file")
number_input_parse_str :: proc(text: string, opts: Number_Input_Opts) -> (i64, bool) {
	if opts.parse_proc != nil {
		return opts.parse_proc(text, opts.decimals, opts.user)
	}
	return fixed_parse(text, opts.decimals)
}

// number_input_fixed declares a fixed-point numeric input bound to `value`
// (scaled by 10^opts.decimals). Supports horizontal drag scrubbing (with
// optional magnetic latch and opt-in pointer lock), Up/Down arrow stepping,
// click/Enter inline text editing, and custom left/right UI slots. Returns
// true on frames where `value^` changes.
number_input_fixed :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^i64,
	st: ^Number_Input_State,
	opts: Number_Input_Opts = {},
	style: Number_Input_Style = {},
	loc := #caller_location,
) -> bool {
	if value == nil || st == nil { return false }
	sty := merge_style(style, number_input_style_default(ctx))
	disabled := ui.scope_disabled(ctx)
	changed := false

	cur := number_input_clamp(value^, opts)
	if cur != value^ { value^ = cur }

	input_key := ui.key_from(key, "edit")
	if disabled && (st.dragging || st.editing) {
		st.dragging = false
		st.latched = false
		st.latch_accum_dp = 0
		st.editing = false
	}

	if !st.editing {
		sig := ui.signal(ctx, key)
		if !disabled {
			if !opts.no_drag && (sig.hovering || sig.dragging) {
				ui.cursor_request(ctx, .Resize_EW)
			}
			if !opts.no_drag && sig.drag_started {
				st.dragging = true
				st.last_mouse_x = ctx.mouse.x
				st.sub_lsb = 0
				st.latched = false
				st.latch_accum_dp = 0
			}
			if !opts.no_drag && sig.dragging && st.dragging {
				if opts.pointer_lock {
					ui.pointer_lock_request(ctx)
				}
				dx_px: f32
				if opts.pointer_lock && ui.is_pointer_locked(ctx) {
					dx_px = f32(ui.pointer_relative_delta(ctx).x)
				} else {
					dx_px = f32(ctx.mouse.x - st.last_mouse_x)
					st.last_mouse_x = ctx.mouse.x
				}
				if dx_px != 0 {
					dx_dp := dx_px / ctx.scale
					bypass_mask := opts.latch_bypass_mods != 0 ? opts.latch_bypass_mods : ui.Mods_Alt
					bypass := !opts.disable_latch_bypass && ((ui.pointer_mods(ctx) & bypass_mask) != 0)
					next := number_input_apply_delta(value^, st, dx_dp, opts, bypass)
					if next != value^ {
						value^ = next
						changed = true
					}
				}
			} else if st.dragging {
				st.dragging = false
				st.latched = false
				st.latch_accum_dp = 0
				st.sub_lsb = 0
			}

			// Up/Down arrows step when focused.
			if ctx.focus_id == key {
				step := opts.step > 0 ? opts.step : 1
				if ui.key_take(ctx, .Up, 0, 0) {
					next := number_input_clamp(value^ + step, opts)
					if next != value^ { value^ = next; changed = true }
				} else if ui.key_take(ctx, .Down, 0, 0) {
					next := number_input_clamp(value^ - step, opts)
					if next != value^ { value^ = next; changed = true }
				}
			}

			// Plain click (no drag) or Enter/Space while focused -> inline edit.
			if (sig.left_clicked && !st.dragging) || sig.activated {
				st.editing = true
				st.edit_saved = value^
				buf: [64]u8
				// Edit the plain numeric representation so unit suffixes don't
				// interfere with typing.
				number_input_set_edit_text(st, fixed_format(buf[:], value^, opts.decimals))
				ui.set_focus(ctx, input_key)
				ui.wake_next_frame(ctx)
			}
		}
	}

	// Inline text-editing mode.
	if st.editing {
		inner_style := sty.input
		inner_style.border = sty.border_focus
		inner_style.radius = sty.radius
		inner_style.font = sty.font
		inner_style.font_size = sty.font_size
		res := text_input(ctx, input_key, ui.Options{
			width  = ui.sizing_fill(),
			height = ui.sizing_fixed(sty.height),
		}, Text_Input_Opts{}, &st.input, inner_style)

		if res.committed || res.focus_lost {
			if parsed, ok := number_input_parse_str(string(st.input.text[:]), opts); ok {
				clamped := number_input_clamp(parsed, opts)
				if clamped != value^ {
					value^ = clamped
					changed = true
				}
			} else if !res.committed {
				value^ = st.edit_saved
			}
			st.editing = false
		}
		return changed
	}

	sig := ui.signal(ctx, key)
	bg := sty.bg
	bdr := sty.border
	if st.dragging {
		bg = sty.bg_active
		bdr = st.latched ? sty.border_latch : sty.border_focus
	} else if ui.focus_visible(ctx, key) {
		bdr = sty.border_focus
	} else if sig.hovering {
		bg = sty.bg_hover
		bdr = sty.border_hover
	}

	vbuf := make([]u8, 64, ui.frame_allocator(ctx))
	val_str := number_input_format_buf(vbuf, value^, opts)
	align := opts.value_align.? or_else .Center

	if ui.overlay_scope(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fill(),
		height    = ui.sizing_fixed(sty.height),
		bg        = bg,
		clip      = .Local,
		border    = bdr,
		border_w  = sty.border_w,
		radius    = sty.radius,
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{
			role  = .Slider,
			label = opts.sem_label,
			value = val_str,
		},
	}) {
		ui.debug_name_static(ctx, "number_input", loc = loc)
		if opts.show_fill && opts.has_min && opts.has_max && opts.max_val > opts.min_val {
			frac := clamp(f32(f64(value^ - opts.min_val) / f64(opts.max_val - opts.min_val)), 0, 1)
			if frac > 0 {
				ui.box(ctx, ui.Options{
					width  = ui.sizing_pct(frac),
					height = ui.sizing_fill(),
					bg     = sty.fill_bg,
				})
			}
		}
		if ui.row_scope(ctx, ui.Options{
			width  = ui.sizing_fill(),
			height = ui.sizing_fill(),
			pad    = {l = sty.pad_x, r = sty.pad_x},
			gap    = ui.dp(ctx, 4),
			cross  = .Center,
		}) {
			if opts.left_slot != nil {
				opts.left_slot(ctx, opts.user)
			}
			ui.label(ctx, val_str, ui.Options{
				width      = ui.sizing_grow(),
				height     = ui.sizing_fill(),
				font       = sty.font,
				font_size  = sty.font_size,
				text_color = sty.text_color,
				text_align = {x = align, y = .Center},
				wrap       = .None,
			})
			if opts.right_slot != nil {
				opts.right_slot(ctx, opts.user)
			}
		}
	}

	return changed
}

// number_input is a convenience wrapper over number_input_fixed for
// caller-owned f64 values. Bounds, step, and latch_step in `opts` remain in
// fixed-point units scaled by 10^opts.decimals (use fixed_from_f64).
number_input :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^f64,
	st: ^Number_Input_State,
	opts: Number_Input_Opts = {},
	style: Number_Input_Style = {},
) -> bool {
	if value == nil { return false }
	raw := fixed_from_f64(value^, opts.decimals)
	if number_input_fixed(ctx, key, &raw, st, opts, style) {
		value^ = fixed_to_f64(raw, opts.decimals)
		return true
	}
	return false
}

// number_input_f32 is a convenience wrapper over number_input_fixed for
// caller-owned f32 values.
number_input_f32 :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^f32,
	st: ^Number_Input_State,
	opts: Number_Input_Opts = {},
	style: Number_Input_Style = {},
) -> bool {
	if value == nil { return false }
	raw := fixed_from_f64(f64(value^), opts.decimals)
	if number_input_fixed(ctx, key, &raw, st, opts, style) {
		value^ = f32(fixed_to_f64(raw, opts.decimals))
		return true
	}
	return false
}

// number_input_int is a convenience wrapper over number_input_fixed for
// integer values (forces opts.decimals = 0).
number_input_int :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^int,
	st: ^Number_Input_State,
	opts: Number_Input_Opts = {},
	style: Number_Input_Style = {},
) -> bool {
	if value == nil { return false }
	o := opts
	o.decimals = 0
	raw := i64(value^)
	if number_input_fixed(ctx, key, &raw, st, o, style) {
		value^ = int(raw)
		return true
	}
	return false
}

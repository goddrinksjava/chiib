package widgets

// Multi-series line and area plot with Heckbert nice ticks, smooth monotonic
// splines, vertical area gradients, horizontal reference lines, hover crosshair,
// and frosted-glass floating legend.

import "core:fmt"
import "core:math"
import ui "chiib:ui"

// Line_Series defines one plotted line/area series. When `xs` is empty,
// uniform sample indices `0..len(ys)-1` are used.
Line_Series :: struct {
	label:     string,
	xs:        []f32,
	ys:        []f32,
	color:     ui.Packed_Color,
	fill_area: bool,
	smooth:    bool,
	stroke_w:  ui.Px,
}

// Ref_Line draws a horizontal threshold marker line across the plot area.
Ref_Line :: struct {
	value:  f32,
	label:  string,
	color:  ui.Packed_Color,
	dashed: bool,
}

// Line_Plot_Opts configures axes, gridlines, legend, crosshair, and thresholds.
Line_Plot_Opts :: struct {
	title:          string,
	x_label:        string,
	y_label:        string,
	y_min:          f32,
	y_max:          f32,
	auto_y:         bool,
	smooth_y:       bool, // animate auto_y bounds smoothly with hysteresis (ideal for live streams)
	show_grid:      bool,
	show_legend:    bool,
	show_crosshair: bool,
	ref_lines:      []Ref_Line,
}

// line_plot renders a multi-series line/area chart inside a themed card frame.
// Zero steady-state allocations.
line_plot :: proc(
	ctx: ^ui.Context,
	key: u64,
	series: []Line_Series,
	opts: Line_Plot_Opts = {auto_y = true, show_grid = true, show_legend = true, show_crosshair = true},
	style: Chart_Style = {},
	loc := #caller_location,
) {
	assert(key != 0, "line_plot requires a key")
	sty := resolve_chart_style(ctx, style)
	al := ui.frame_allocator(ctx)

	canvas_key := ui.key_from(key, "canvas")
	sig := ui.signal(ctx, canvas_key)
	hover_pos := ctx.mouse
	is_hover := opts.show_crosshair && sig.hovering

	// Copy series slices into frame arena for safe Draw_Proc access.
	scopies := make([]Line_Series, len(series), al)
	legend := make([dynamic]Legend_Entry, 0, len(series), al)
	for s, i in series {
		c := s
		c.color = s.color != 0 ? s.color : palette_color(&sty, i)
		c.stroke_w = s.stroke_w > 0 ? s.stroke_w : ui.dp(ctx, 2)
		if len(s.xs) > 0 {
			xc := make([]f32, len(s.xs), al)
			copy(xc, s.xs)
			c.xs = xc
		}
		if len(s.ys) > 0 {
			yc := make([]f32, len(s.ys), al)
			copy(yc, s.ys)
			c.ys = yc
		}
		scopies[i] = c
		if s.label != "" {
			append(&legend, Legend_Entry{label = s.label, color = c.color})
		}
	}
	rcopies := make([]Ref_Line, len(opts.ref_lines), al)
	copy(rcopies, opts.ref_lines)

	// Optional smooth animated Y-axis bounds with hysteresis for live streams.
	eff_y_min := opts.y_min
	eff_y_max := opts.y_max
	eff_auto_y := opts.auto_y
	eff_smooth_bounds := false
	if opts.auto_y && opts.smooth_y {
		has_y := false
		raw_lo: f32 = 0
		raw_hi: f32 = 1
		for s in scopies {
			for y in s.ys {
				if !has_y {
					raw_lo, raw_hi = y, y
					has_y = true
				} else {
					if y < raw_lo { raw_lo = y }
					if y > raw_hi { raw_hi = y }
				}
			}
		}
		for rl in rcopies {
			if !has_y {
				raw_lo, raw_hi = rl.value, rl.value
				has_y = true
			} else {
				if rl.value < raw_lo { raw_lo = rl.value }
				if rl.value > raw_hi { raw_hi = rl.value }
			}
		}
		if raw_hi - raw_lo < 1e-6 { raw_lo -= 1; raw_hi += 1 }
		nt: [12]f64
		nt_n := nice_ticks(f64(raw_lo), f64(raw_hi), 5, nt[:])
		tgt_lo := nt_n >= 2 ? f32(nt[0]) : raw_lo
		tgt_hi := nt_n >= 2 ? f32(nt[nt_n - 1]) : raw_hi

		k_lo := ui.key_from(key, "y_lo")
		k_hi := ui.key_from(key, "y_hi")
		e_lo := ui.anim_entry(ctx, k_lo)
		e_hi := ui.anim_entry(ctx, k_hi)
		if !e_lo.just_born && !e_hi.just_born {
			prev_lo := e_lo.current
			prev_hi := e_hi.current
			tgt_span := max(tgt_hi - tgt_lo, 1e-6)
			// Hysteresis: expand immediately, but only shrink once data clears
			// the proposed tighter bound by >= 15% of the new span so values
			// hovering across a tick boundary never bounce the scale.
			if tgt_hi < prev_hi && raw_hi > tgt_hi - 0.15 * tgt_span {
				tgt_hi = prev_hi
			}
			if tgt_lo > prev_lo && raw_lo < tgt_lo + 0.15 * tgt_span {
				tgt_lo = prev_lo
			}
		}
		eps := max((tgt_hi - tgt_lo) * 0.002, 0.01)
		eff_y_min = ui.anim(ctx, k_lo, tgt_lo, 90, eps)
		eff_y_max = ui.anim(ctx, k_hi, tgt_hi, 90, eps)
		if eff_y_min != tgt_lo || eff_y_max != tgt_hi {
			ui.wake_next_frame(ctx)
		}
		eff_auto_y = false
		eff_smooth_bounds = true
	}

	Draw_Data :: struct {
		series:         []Line_Series,
		ref_lines:      []Ref_Line,
		y_min, y_max:   f32,
		auto_y:         bool,
		smooth_bounds:  bool,
		show_grid:      bool,
		show_crosshair: bool,
		is_hover:       bool,
		hover_x:        f32,
		style:          Chart_Style,
	}
	dd := Draw_Data{
		series         = scopies,
		ref_lines      = rcopies,
		y_min          = eff_y_min,
		y_max          = eff_y_max,
		auto_y         = eff_auto_y,
		smooth_bounds  = eff_smooth_bounds,
		show_grid      = opts.show_grid,
		show_crosshair = opts.show_crosshair,
		is_hover       = is_hover,
		hover_x        = f32(hover_pos.x),
		style          = sty,
	}

	draw_plot := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		if rect.w <= 8 || rect.h <= 8 { return }
		al := ui.frame_allocator(dl.ctx)
		pad_l := f32(ui.dp(dl.ctx, 44))
		pad_r := f32(ui.dp(dl.ctx, 14))
		pad_t := f32(ui.dp(dl.ctx, 14))
		pad_b := f32(ui.dp(dl.ctx, 22))
		pw := max(f32(rect.w) - pad_l - pad_r, 1)
		ph := max(f32(rect.h) - pad_t - pad_b, 1)

		// Compute X/Y data bounds.
		has_pt := false
		x_lo: f32 = 0
		x_hi: f32 = 1
		y_lo := d.y_min
		y_hi := d.y_max
		for s in d.series {
			for y, i in s.ys {
				x := (i < len(s.xs)) ? s.xs[i] : f32(i)
				if !has_pt {
					x_lo, x_hi = x, x
					if d.auto_y || d.y_max <= d.y_min {
						y_lo, y_hi = y, y
					}
					has_pt = true
				} else {
					if x < x_lo { x_lo = x }
					if x > x_hi { x_hi = x }
					if d.auto_y || d.y_max <= d.y_min {
						if y < y_lo { y_lo = y }
						if y > y_hi { y_hi = y }
					}
				}
			}
		}
		if d.auto_y || d.y_max <= d.y_min {
			for rl in d.ref_lines {
				if rl.value < y_lo { y_lo = rl.value }
				if rl.value > y_hi { y_hi = rl.value }
			}
		}
		if x_hi - x_lo < 1e-6 { x_hi = x_lo + 1 }
		if y_hi - y_lo < 1e-6 { y_lo -= 1; y_hi += 1 }

		var_ticks: [12]f64
		tick_n := nice_ticks(f64(y_lo), f64(y_hi), 5, var_ticks[:])
		if tick_n >= 2 && !d.smooth_bounds && d.auto_y {
			y_lo = f32(var_ticks[0])
			y_hi = f32(var_ticks[tick_n - 1])
		}
		y_rng := max(y_hi - y_lo, 1e-6)
		x_rng := max(x_hi - x_lo, 1e-6)

		// Gridlines and Y-axis tick labels.
		if d.show_grid {
			grid_col := ui.linear(d.style.grid)
			txt_col := ui.linear(d.style.axis_text)
			lbl_buf: [24]u8
			for i in 0..<tick_n {
				tv := f32(var_ticks[i])
				if tv < y_lo - y_rng * 0.001 || tv > y_hi + y_rng * 0.001 { continue }
				ty := pad_t + (1.0 - (tv - y_lo) / y_rng) * ph
				ui.dl_line(dl, {ui.Px(pad_l), ui.Px(ty)}, {ui.Px(pad_l + pw), ui.Px(ty)}, grid_col, 1)
				s := math.abs(tv) >= 100 || tv == math.trunc(tv) ? fmt.bprintf(lbl_buf[:], "%.0f", tv) : fmt.bprintf(lbl_buf[:], "%.1f", tv)
				ui.dl_text(dl, {ui.Px(4), ui.Px(ty - f32(d.style.font_size) * 0.55)}, s, d.style.font, f32(d.style.font_size), txt_col)
			}
		}

		// Horizontal reference lines.
		for rl in d.ref_lines {
			if rl.value < y_lo || rl.value > y_hi { continue }
			ry := pad_t + (1.0 - (rl.value - y_lo) / y_rng) * ph
			rcol := ui.linear(rl.color != 0 ? rl.color : d.style.crosshair)
			if rl.dashed {
				dash: f32 = 6
				gap: f32 = 4
				for x := pad_l; x < pad_l + pw; x += dash + gap {
					ui.dl_line(dl, {ui.Px(x), ui.Px(ry)}, {ui.Px(min(x + dash, pad_l + pw)), ui.Px(ry)}, rcol, 1.2)
				}
			} else {
				ui.dl_line(dl, {ui.Px(pad_l), ui.Px(ry)}, {ui.Px(pad_l + pw), ui.Px(ry)}, rcol, 1.2)
			}
			if rl.label != "" {
				ui.dl_text(dl, {ui.Px(pad_l + 6), ui.Px(ry - f32(d.style.font_size) - 2)}, rl.label, d.style.font, f32(d.style.font_size), rcol)
			}
		}

		// Plot each series (area gradient fill behind stroke), collecting
		// interpolated crosshair dots along the exact plotted curve.
		Hover_Dot :: struct {
			pos:   ui.Vec2,
			color: ui.Packed_Color,
		}
		want_cross := d.show_crosshair && d.is_hover && has_pt
		local_x := clamp(d.hover_x - f32(dl.rect.x), pad_l, pad_l + pw)
		dots := make([dynamic]Hover_Dot, 0, len(d.series), al)

		for s in d.series {
			n := len(s.ys)
			if n == 0 { continue }
			raw := make([]ui.Vec2, n, al)
			for y, i in s.ys {
				xv := (i < len(s.xs)) ? s.xs[i] : f32(i)
				px := pad_l + ((xv - x_lo) / x_rng) * pw
				py := pad_t + (1.0 - (y - y_lo) / y_rng) * ph
				raw[i] = {ui.Px(px), ui.Px(py)}
			}
			lin := ui.linear(s.color)
			if n == 1 {
				ui.dl_circle(dl, raw[0], 3, lin)
				if want_cross {
					append(&dots, Hover_Dot{pos = raw[0], color = s.color})
				}
				continue
			}
			pts := s.smooth ? catmull_rom_adaptive(raw, 0.7, 4.0, 8, al, true) : raw
			if s.fill_area {
				draw_area_gradient(
					dl, rect, pts, ui.Px(pad_t + ph),
					ui.Rect{ui.Px(pad_l), ui.Px(pad_t), ui.Px(pw), ui.Px(ph)},
					lin, 0.28, al,
				)
			}
			ui.dl_polyline(dl, pts, lin, f32(s.stroke_w), .Round, .Round, false)

			if want_cross && len(pts) >= 2 {
				py := f32(pts[0].y)
				if local_x <= f32(pts[0].x) {
					py = f32(pts[0].y)
				} else if local_x >= f32(pts[len(pts) - 1].x) {
					py = f32(pts[len(pts) - 1].y)
				} else {
					for j in 0..<len(pts) - 1 {
						x0 := f32(pts[j].x)
						x1 := f32(pts[j + 1].x)
						if local_x >= x0 && local_x <= x1 {
							dx := x1 - x0
							t := dx > 1e-6 ? (local_x - x0) / dx : 0
							py = f32(pts[j].y) + (f32(pts[j + 1].y) - f32(pts[j].y)) * t
							break
						}
					}
				}
				append(&dots, Hover_Dot{pos = {ui.Px(local_x), ui.Px(py)}, color = s.color})
			}
		}

		// Hover crosshair line + curve-interpolated dots.
		if want_cross {
			ui.dl_line(dl, {ui.Px(local_x), ui.Px(pad_t)}, {ui.Px(local_x), ui.Px(pad_t + ph)}, ui.linear(d.style.crosshair), 1)
			for dot in dots {
				ui.dl_circle(dl, dot.pos, 4, ui.linear(dot.color), ui.Stroke{color = ui.linear(d.style.bg), width = 1.5})
			}
		}
	}

	chart_card_emit(ctx, key, "line_plot", opts.title, canvas_key, .Auto, sty, legend[:], opts.show_legend, draw_plot, dd, loc)
}

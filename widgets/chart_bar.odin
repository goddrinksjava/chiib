package widgets

// Grouped and stacked bar chart (vertical or horizontal) with rounded bar caps,
// gridlines, hover highlight, and optional frosted-glass legend.

import "core:fmt"
import "core:math"
import ui "chiib:ui"

// Bar_Series defines one bar series aligned with `categories`.
Bar_Series :: struct {
	label:  string,
	values: []f32,
	color:  ui.Packed_Color,
}

// Bar_Mode selects grouped side-by-side or stacked bar layout.
Bar_Mode :: enum u8 {
	Grouped,
	Stacked,
}

// bar_chart renders a grouped or stacked bar chart (vertical or horizontal)
// with rounded bar caps. Zero steady-state allocations.
bar_chart :: proc(
	ctx: ^ui.Context,
	key: u64,
	categories: []string,
	series: []Bar_Series,
	mode: Bar_Mode = .Grouped,
	horizontal := false,
	style: Chart_Style = {},
	title := "",
	show_legend := true,
	loc := #caller_location,
) {
	assert(key != 0, "bar_chart requires a key")
	sty := resolve_chart_style(ctx, style)
	al := ui.frame_allocator(ctx)

	canvas_key := ui.key_from(key, "canvas")
	sig := ui.signal(ctx, canvas_key)

	ccopies := make([]string, len(categories), al)
	copy(ccopies, categories)
	scopies := make([]Bar_Series, len(series), al)
	legend := make([dynamic]Legend_Entry, 0, len(series), al)
	for s, i in series {
		c := s
		c.color = s.color != 0 ? s.color : palette_color(&sty, i)
		vc := make([]f32, len(s.values), al)
		copy(vc, s.values)
		c.values = vc
		scopies[i] = c
		if s.label != "" {
			append(&legend, Legend_Entry{label = s.label, color = c.color})
		}
	}

	Draw_Data :: struct {
		categories: []string,
		series:     []Bar_Series,
		mode:       Bar_Mode,
		horizontal: bool,
		hovering:   bool,
		mx, my:     f32,
		style:      Chart_Style,
	}
	dd := Draw_Data{
		categories = ccopies,
		series     = scopies,
		mode       = mode,
		horizontal = horizontal,
		hovering   = sig.hovering,
		mx         = f32(ctx.mouse.x),
		my         = f32(ctx.mouse.y),
		style      = sty,
	}

	draw_bars := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		ncat := len(d.categories)
		nser := len(d.series)
		if ncat == 0 || nser == 0 || rect.w <= 8 || rect.h <= 8 { return }

		pad_l := f32(ui.dp(dl.ctx, d.horizontal ? 64 : 40))
		pad_r := f32(ui.dp(dl.ctx, 14))
		pad_t := f32(ui.dp(dl.ctx, 14))
		pad_b := f32(ui.dp(dl.ctx, 24))
		pw := max(f32(rect.w) - pad_l - pad_r, 1)
		ph := max(f32(rect.h) - pad_t - pad_b, 1)

		max_v: f32 = 0
		for ci in 0..<ncat {
			if d.mode == .Stacked {
				sum: f32 = 0
				for s in d.series {
					if ci < len(s.values) && s.values[ci] > 0 { sum += s.values[ci] }
				}
				if sum > max_v { max_v = sum }
			} else {
				for s in d.series {
					if ci < len(s.values) && s.values[ci] > max_v { max_v = s.values[ci] }
				}
			}
		}
		if max_v <= 0 { max_v = 1 }

		ticks: [10]f64
		tn := nice_ticks(0, f64(max_v), 5, ticks[:])
		if tn >= 2 && f32(ticks[tn - 1]) > 0 {
			max_v = f32(ticks[tn - 1])
		}

		// Gridlines.
		grid_col := ui.linear(d.style.grid)
		txt_col := ui.linear(d.style.axis_text)
		lbl_buf: [24]u8
		last_tick_right: f32 = -1e9
		for i in 0..<tn {
			tv := f32(ticks[i])
			frac := clamp(tv / max_v, 0, 1)
			s := fmt.bprintf(lbl_buf[:], "%.0f", tv)
			if d.horizontal {
				gx := pad_l + frac * pw
				ui.dl_line(dl, {ui.Px(gx), ui.Px(pad_t)}, {ui.Px(gx), ui.Px(pad_t + ph)}, grid_col, 1)
				tsz := ui.dl_measure_text(dl, s, d.style.font, f32(d.style.font_size))
				tx := gx - f32(tsz.x) * 0.5
				if tx >= last_tick_right + 6 {
					ui.dl_text(dl, {ui.Px(tx), ui.Px(pad_t + ph + 4)}, s, d.style.font, f32(d.style.font_size), txt_col)
					last_tick_right = tx + f32(tsz.x)
				}
			} else {
				gy := pad_t + (1.0 - frac) * ph
				ui.dl_line(dl, {ui.Px(pad_l), ui.Px(gy)}, {ui.Px(pad_l + pw), ui.Px(gy)}, grid_col, 1)
				ui.dl_text(dl, {ui.Px(4), ui.Px(gy - f32(d.style.font_size) * 0.55)}, s, d.style.font, f32(d.style.font_size), txt_col)
			}
		}

		rad := f32(ui.dp(dl.ctx, 4))
		lmx := d.mx - f32(dl.rect.x)
		lmy := d.my - f32(dl.rect.y)
		band := (d.horizontal ? ph : pw) / f32(ncat)
		inner := band * 0.72
		off := (band - inner) * 0.5
		last_cat_right: f32 = -1e9

		for ci in 0..<ncat {
			band_start := (d.horizontal ? pad_t : pad_l) + f32(ci) * band
			// Category label (centered under vertical band; skip collisions).
			if d.horizontal {
				ui.dl_text(dl, {ui.Px(4), ui.Px(band_start + band * 0.5 - f32(d.style.font_size) * 0.5)}, d.categories[ci], d.style.font, f32(d.style.font_size), txt_col)
			} else {
				csz := ui.dl_measure_text(dl, d.categories[ci], d.style.font, f32(d.style.font_size))
				cx := band_start + (band - f32(csz.x)) * 0.5
				if cx >= last_cat_right + 6 {
					ui.dl_text(dl, {ui.Px(cx), ui.Px(pad_t + ph + 6)}, d.categories[ci], d.style.font, f32(d.style.font_size), txt_col)
					last_cat_right = cx + f32(csz.x)
				}
			}

			if d.mode == .Grouped {
				bw := inner / f32(nser)
				for s, si in d.series {
					v: f32 = (ci < len(s.values) && s.values[ci] > 0) ? s.values[ci] : 0
					frac := clamp(v / max_v, 0, 1)
					lin := ui.linear(s.color)
					rc: ui.Rect
					radii: [4]f32
					if d.horizontal {
						w_bar := frac * pw
						y0 := band_start + off + f32(si) * bw
						rc = {ui.Px(pad_l), ui.Px(y0 + 1), ui.Px(w_bar), ui.Px(max(bw - 2, 1))}
						cr := min(rad, f32(rc.h) * 0.5, w_bar)
						radii = {0, cr, cr, 0}
					} else {
						h_bar := frac * ph
						x0 := band_start + off + f32(si) * bw
						rc = {ui.Px(x0 + 1), ui.Px(pad_t + ph - h_bar), ui.Px(max(bw - 2, 1)), ui.Px(h_bar)}
						cr := min(rad, f32(rc.w) * 0.5, h_bar)
						radii = {cr, cr, 0, 0}
					}
					if d.hovering && lmx >= f32(rc.x) && lmx <= f32(rc.x + rc.w) && lmy >= f32(rc.y) && lmy <= f32(rc.y + rc.h) {
						lin.r = min(lin.r * 1.15, 1)
						lin.g = min(lin.g * 1.15, 1)
						lin.b = min(lin.b * 1.15, 1)
					}
					if rc.w > 0 && rc.h > 0 {
						ui.dl_rect(dl, rc, lin, radii)
					}
				}
			} else {
				acc: f32 = 0
				for s, si in d.series {
					v: f32 = (ci < len(s.values) && s.values[ci] > 0) ? s.values[ci] : 0
					if v <= 0 { continue }
					is_top := si == nser - 1
					lin := ui.linear(s.color)
					f0 := clamp(acc / max_v, 0, 1)
					f1 := clamp((acc + v) / max_v, 0, 1)
					acc += v
					rc: ui.Rect
					radii: [4]f32
					if d.horizontal {
						x0 := pad_l + f0 * pw
						w_bar := (f1 - f0) * pw
						rc = {ui.Px(x0), ui.Px(band_start + off), ui.Px(w_bar), ui.Px(max(inner, 1))}
						if is_top {
							cr := min(rad, f32(rc.h) * 0.5, w_bar)
							radii = {0, cr, cr, 0}
						}
					} else {
						h_bar := (f1 - f0) * ph
						y0 := pad_t + ph - f1 * ph
						rc = {ui.Px(band_start + off), ui.Px(y0), ui.Px(max(inner, 1)), ui.Px(h_bar)}
						if is_top {
							cr := min(rad, f32(rc.w) * 0.5, h_bar)
							radii = {cr, cr, 0, 0}
						}
					}
					if rc.w > 0 && rc.h > 0 {
						ui.dl_rect(dl, rc, lin, radii)
					}
				}
			}
		}
	}

	chart_card_emit(ctx, key, "bar_chart", title, canvas_key, .Auto, sty, legend[:], show_legend, draw_bars, dd, loc)
}

package widgets

// General N-axis radar (spider) chart supporting any N >= 3 axes with
// concentric N-gon grid rings, radial spokes, outer axis labels,
// translucent filled series polygons, strokes, and vertex dots.

import "core:math"
import ui "chiib:ui"

// Radar_Series defines one normalized [0, 1] polygon series over `axes`.
Radar_Series :: struct {
	label:      string,
	values:     []f32,
	color:      ui.Packed_Color,
	fill_alpha: f32,
}

// radar_chart renders an N-axis spider chart for any `len(axes) >= 3`.
// Vertex angles are evenly distributed starting at top (-PI/2).
// Zero steady-state allocations.
radar_chart :: proc(
	ctx: ^ui.Context,
	key: u64,
	axes: []string,
	series: []Radar_Series,
	rings: i32 = 4,
	style: Chart_Style = {},
	title := "",
	show_legend := true,
	loc := #caller_location,
) {
	assert(key != 0, "radar_chart requires a key")
	sty := resolve_chart_style(ctx, style)
	al := ui.frame_allocator(ctx)

	acopies := make([]string, len(axes), al)
	copy(acopies, axes)
	scopies := make([]Radar_Series, len(series), al)
	legend := make([dynamic]Legend_Entry, 0, len(series), al)
	for s, i in series {
		c := s
		c.color = s.color != 0 ? s.color : palette_color(&sty, i)
		c.fill_alpha = s.fill_alpha > 0 ? clamp(s.fill_alpha, 0, 1) : 0.24
		vc := make([]f32, len(s.values), al)
		copy(vc, s.values)
		c.values = vc
		scopies[i] = c
		if s.label != "" {
			append(&legend, Legend_Entry{label = s.label, color = c.color})
		}
	}

	Draw_Data :: struct {
		axes:   []string,
		series: []Radar_Series,
		rings:  i32,
		style:  Chart_Style,
	}
	dd := Draw_Data{
		axes   = acopies,
		series = scopies,
		rings  = max(rings, 1),
		style  = sty,
	}

	draw_radar := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		n := len(d.axes)
		if n < 3 || rect.w <= 8 || rect.h <= 8 { return }
		al := ui.frame_allocator(dl.ctx)
		cx := f32(rect.w) * 0.5
		cy := f32(rect.h) * 0.5
		max_r := min(f32(rect.w), f32(rect.h)) * 0.34
		grid_col := ui.linear(d.style.grid)
		txt_col := ui.linear(d.style.axis_text)

		// Concentric N-gon rings.
		ring_pts := make([]ui.Vec2, n, al)
		for ri: i32 = 1; ri <= d.rings; ri += 1 {
			r_val := max_r * (f32(ri) / f32(d.rings))
			for i in 0..<n {
				ang := f32(-math.PI * 0.5) + math.TAU * f32(i) / f32(n)
				ring_pts[i] = {ui.Px(cx + math.cos(ang) * r_val), ui.Px(cy + math.sin(ang) * r_val)}
			}
			ui.dl_polyline(dl, ring_pts, grid_col, 1, .Butt, .Miter, true)
		}

		// Radial spokes and outer axis labels.
		lbl_r := max_r + f32(ui.dp(dl.ctx, 14))
		for label, i in d.axes {
			ang := f32(-math.PI * 0.5) + math.TAU * f32(i) / f32(n)
			vx := cx + math.cos(ang) * max_r
			vy := cy + math.sin(ang) * max_r
			ui.dl_line(dl, {ui.Px(cx), ui.Px(cy)}, {ui.Px(vx), ui.Px(vy)}, grid_col, 1)
			lx := cx + math.cos(ang) * lbl_r
			ly := cy + math.sin(ang) * lbl_r
			sz := ui.dl_measure_text(dl, label, d.style.font, f32(d.style.font_size))
			ui.dl_text(dl, {ui.Px(lx - f32(sz.x) * 0.5), ui.Px(ly - f32(sz.y) * 0.5)}, label, d.style.font, f32(d.style.font_size), txt_col)
		}

		// Series polygons, strokes, and vertex dots.
		poly := make([]ui.Vec2, n, al)
		for s in d.series {
			for i in 0..<n {
				v: f32 = i < len(s.values) ? clamp(s.values[i], 0, 1) : 0
				ang := f32(-math.PI * 0.5) + math.TAU * f32(i) / f32(n)
				rv := max_r * v
				poly[i] = {ui.Px(cx + math.cos(ang) * rv), ui.Px(cy + math.sin(ang) * rv)}
			}
			lin := ui.linear(s.color)
			fill := color_with_alpha(lin, s.fill_alpha)
			ui.dl_path(dl, {}, poly, fill, ui.Stroke{color = lin, width = ui.dp(dl.ctx, 1.8), cap = .Round, join = .Round}, .Nonzero, true)
			for p in poly {
				ui.dl_circle(dl, p, ui.dp(dl.ctx, 3), lin)
			}
		}
	}

	chart_card_emit(ctx, key, "radar_chart", title, ui.key_from(key, "canvas"), .Ignore, sty, legend[:], show_legend, draw_radar, dd, loc)
}

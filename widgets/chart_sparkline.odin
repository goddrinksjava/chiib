package widgets

// Compact inline sparkline with optional smooth curve and vertical area
// gradient fill for KPI cards and widgets.table cells.

import ui "chiib:ui"

// Sparkline_Opts configures a sparkline's appearance and value range.
Sparkline_Opts :: struct {
	color:      ui.Packed_Color,
	fill_alpha: f32,
	stroke_w:   ui.Px,
	smooth:     bool,
	min_v:      f32,
	max_v:      f32,
	auto_range: bool,
}

// sparkline renders a compact line+area chart over `values`. Safe on empty
// or single-point slices. Zero steady-state allocations.
sparkline :: proc(
	ctx: ^ui.Context,
	key: u64,
	values: []f32,
	opts: Sparkline_Opts = {fill_alpha = 0.28, stroke_w = 1.6, smooth = true, auto_range = true},
	style: Chart_Style = {},
	loc := #caller_location,
) {
	assert(key != 0, "sparkline requires a key")
	sty := resolve_chart_style(ctx, style)
	col := opts.color != 0 ? opts.color : sty.palette[0]
	sw := opts.stroke_w > 0 ? opts.stroke_w : ui.dp(ctx, 1.6)

	Draw_Data :: struct {
		values:     []f32,
		color:      ui.Packed_Color,
		fill_alpha: f32,
		stroke_w:   ui.Px,
		smooth:     bool,
		min_v:      f32,
		max_v:      f32,
		auto_range: bool,
	}
	// Copy values into frame arena so Draw_Proc never sees a dangling slice.
	vals_copy := make([]f32, len(values), ui.frame_allocator(ctx))
	copy(vals_copy, values)

	dd := Draw_Data{
		values     = vals_copy,
		color      = col,
		fill_alpha = clamp(opts.fill_alpha, 0, 1),
		stroke_w   = sw,
		smooth     = opts.smooth,
		min_v      = opts.min_v,
		max_v      = opts.max_v,
		auto_range = opts.auto_range,
	}

	draw_spark := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		if len(d.values) == 0 || rect.w <= 1 || rect.h <= 1 { return }
		w_px := f32(rect.w)
		h_px := f32(rect.h)
		pad_y := max(f32(d.stroke_w), 1)
		plot_h := max(h_px - 2 * pad_y, 1)

		lo := d.min_v
		hi := d.max_v
		if d.auto_range || hi <= lo {
			lo = d.values[0]
			hi = d.values[0]
			for v in d.values {
				if v < lo { lo = v }
				if v > hi { hi = v }
			}
			if hi - lo < 1e-6 {
				lo -= 1
				hi += 1
			}
		}
		rng := max(hi - lo, 1e-6)
		al := ui.frame_allocator(dl.ctx)
		raw := make([]ui.Vec2, len(d.values), al)
		n := len(d.values)
		for v, i in d.values {
			x := n == 1 ? w_px * 0.5 : (f32(i) / f32(n - 1)) * w_px
			t := clamp((v - lo) / rng, 0, 1)
			y := pad_y + (1.0 - t) * plot_h
			raw[i] = {ui.Px(x), ui.Px(y)}
		}

		if n == 1 {
			ui.dl_circle(dl, raw[0], max(d.stroke_w * 1.5, 2), ui.linear(d.color))
			return
		}

		pts := d.smooth ? catmull_rom_adaptive(raw, 0.7, 4.0, 8, al, true) : raw
		lin := ui.linear(d.color)
		if d.fill_alpha > 0 {
			draw_area_gradient(dl, rect, pts, ui.Px(h_px), ui.Rect{0, 0, rect.w, rect.h}, lin, d.fill_alpha, al)
		}
		ui.dl_polyline(dl, pts, lin, f32(d.stroke_w), .Round, .Round, false)
	}

	node := ui.custom_draw_val(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		hit = .Ignore,
	}, draw_spark, dd)
	ui.debug_name_static(ctx, "sparkline", node, loc)
}

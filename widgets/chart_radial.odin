package widgets

// Radial charts: gapped donut chart and single/concentric multi-ring gauges.

import "core:math"
import ui "chiib:ui"

// Donut_Slice describes one segment in a donut chart.
Donut_Slice :: struct {
	label: string,
	value: f32,
	color: ui.Packed_Color,
}

// Ring_Arc describes one concentric arc inside a ring_gauge.
Ring_Arc :: struct {
	fraction:    f32,
	color:       ui.Packed_Color,
	track_color: ui.Packed_Color,
}

// donut_chart renders a gapped ring donut chart with optional legend.
// Zero steady-state allocations.
donut_chart :: proc(
	ctx: ^ui.Context,
	key: u64,
	slices: []Donut_Slice,
	inner_ratio: f32 = 0.62,
	gap_rad: f32 = 0,
	show_legend := true,
	style: Chart_Style = {},
	title := "",
	loc := #caller_location,
) {
	assert(key != 0, "donut_chart requires a key")
	sty := resolve_chart_style(ctx, style)
	al := ui.frame_allocator(ctx)

	scopies := make([]Donut_Slice, len(slices), al)
	legend := make([dynamic]Legend_Entry, 0, len(slices), al)
	for s, i in slices {
		c := s
		c.color = s.color != 0 ? s.color : palette_color(&sty, i)
		scopies[i] = c
		if s.label != "" {
			append(&legend, Legend_Entry{label = s.label, color = c.color})
		}
	}

	Draw_Data :: struct {
		slices:      []Donut_Slice,
		inner_ratio: f32,
		gap_rad:     f32,
	}
	dd := Draw_Data{
		slices      = scopies,
		inner_ratio = clamp(inner_ratio, 0.0, 0.92),
		gap_rad     = max(gap_rad, 0),
	}

	draw_donut := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		total: f32 = 0
		active_n := 0
		for s in d.slices {
			if s.value > 0 {
				total += s.value
				active_n += 1
			}
		}
		if total <= 0 || rect.w <= 4 || rect.h <= 4 { return }
		outer := min(f32(rect.w), f32(rect.h)) * 0.45
		inner := outer * d.inner_ratio
		cx := f32(rect.w) * 0.5
		cy := f32(rect.h) * 0.5
		angle := f32(-math.PI * 0.5)
		gap := active_n > 1 ? d.gap_rad : 0
		al := ui.frame_allocator(dl.ctx)

		// Adaptive angular step for <= 0.25 px chord error on outer radius.
		ratio := clamp(1.0 - 0.25 / max(outer, 1), -1.0, 1.0)
		max_ang := max(2.0 * math.acos(ratio), 0.04)

		drawn := 0
		for s in d.slices {
			if s.value <= 0 { continue }
			sweep := (s.value / total) * math.TAU
			a0 := angle + gap * 0.5
			a1 := angle + sweep - gap * 0.5
			// Overlap trailing edge slightly under the next slice when gap == 0
			// so subpixel AA along shared radial edges never leaks background.
			if gap <= 0 && active_n > 1 && drawn < active_n - 1 {
				a1 += 0.008
			}
			if a1 > a0 {
				steps := clamp(int(math.ceil((a1 - a0) / max_ang)), 4, 256)
				pts := make([dynamic]ui.Vec2, 0, (steps + 1) * 2, al)
				for i in 0..=steps {
					a := a0 + (a1 - a0) * f32(i) / f32(steps)
					append(&pts, ui.Vec2{ui.Px(cx + math.cos(a) * outer), ui.Px(cy + math.sin(a) * outer)})
				}
				if inner > 0.5 {
					for i := steps; i >= 0; i -= 1 {
						a := a0 + (a1 - a0) * f32(i) / f32(steps)
						append(&pts, ui.Vec2{ui.Px(cx + math.cos(a) * inner), ui.Px(cy + math.sin(a) * inner)})
					}
				} else {
					append(&pts, ui.Vec2{ui.Px(cx), ui.Px(cy)})
				}
				ui.dl_path(dl, {}, pts[:], ui.linear(s.color), ui.stroke_none(), .Nonzero, true)
			}
			angle += sweep
			drawn += 1
		}
	}

	chart_card_emit(ctx, key, "donut_chart", title, ui.key_from(key, "canvas"), .Ignore, sty, legend[:], show_legend, draw_donut, dd, loc)
}

// ring_gauge renders single or concentric multi-ring progress gauges with
// centered title and optional subtitle. Zero steady-state allocations.
ring_gauge :: proc(
	ctx: ^ui.Context,
	key: u64,
	arcs: []Ring_Arc,
	center_title: string,
	center_sub := "",
	style: Chart_Style = {},
) {
	assert(key != 0, "ring_gauge requires a key")
	sty := resolve_chart_style(ctx, style)
	al := ui.frame_allocator(ctx)

	acopies := make([]Ring_Arc, len(arcs), al)
	for a, i in arcs {
		c := a
		c.fraction = clamp(a.fraction, 0, 1)
		c.color = a.color != 0 ? a.color : palette_color(&sty, i)
		c.track_color = a.track_color != 0 ? a.track_color : sty.grid
		acopies[i] = c
	}

	Draw_Data :: struct {
		arcs:  []Ring_Arc,
		style: Chart_Style,
	}
	dd := Draw_Data{arcs = acopies, style = sty}

	draw_rings := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		if len(d.arcs) == 0 || rect.w <= 4 || rect.h <= 4 { return }
		cx := rect.w * 0.5
		cy := rect.h * 0.5
		max_r := min(f32(rect.w), f32(rect.h)) * 0.45
		ring_w := f32(ui.dp(dl.ctx, 8))
		ring_gap := f32(ui.dp(dl.ctx, 5))
		for a, i in d.arcs {
			rad := max_r - ring_w * 0.5 - f32(i) * (ring_w + ring_gap)
			if rad <= 2 { break }
			// Use dl_arc for both track and progress so both share the exact
			// centerline radius `rad` and stroke width `ring_w`.
			ui.dl_arc(dl, {cx, cy}, ui.Px(rad), 0, math.TAU, ui.linear(a.track_color), ring_w, .Butt)
			if a.fraction > 0 {
				start := f32(-math.PI * 0.5)
				end := start + a.fraction * math.TAU
				ui.dl_arc(dl, {cx, cy}, ui.Px(rad), start, end, ui.linear(a.color), ring_w, .Round)
			}
		}
	}

	ui.absolute(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		clip = .Local,
	})
	ui.custom_draw_val(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		fixed_pos = {0, 0},
		hit = .Ignore,
	}, draw_rings, dd)
	ui.column(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		fixed_pos = {0, 0},
		justify = .Center,
		cross = .Center,
		gap = ui.dp(ctx, 2),
		hit = .Ignore,
	})
	if center_title != "" {
		ui.label(ctx, center_title, ui.Options{
			font = sty.font,
			font_size = sty.title_size * 1.3,
			text_color = sty.title_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	if center_sub != "" {
		ui.label(ctx, center_sub, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.axis_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	ui.end(ctx)
}

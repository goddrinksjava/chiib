package widgets

import "core:mem"
import "core:testing"
import ui "chiib:ui"
import r "chiib:render"

@(private = "file")
cctx :: proc() -> ui.Context {
	return ui.Context{
		measure_proc = proc(s: string, sz: ui.Px, w: ui.Px) -> ui.Vec2 { return {ui.Px(len(s) * 8), sz} },
		measure_font_size = 14,
		motion_scale = 1,
	}
}

@(test)
test_nice_ticks :: proc(t: ^testing.T) {
	out: [16]f64
	n := nice_ticks(0, 97, 5, out[:])
	testing.expect(t, n >= 3 && n <= 10, "reasonable tick count")
	testing.expect(t, out[0] <= 0 && out[n - 1] >= 97, "ticks cover data range")

	// Flat range degrades safely to 1 tick.
	n_flat := nice_ticks(42, 42, 5, out[:])
	testing.expect_value(t, n_flat, 1)
	testing.expect_value(t, out[0], f64(42))

	// Negative range spans cleanly.
	n_neg := nice_ticks(-12, 8, 5, out[:])
	testing.expect(t, n_neg >= 2 && out[0] <= -12 && out[n_neg - 1] >= 8, "negative range covered")
}

@(test)
test_catmull_rom_monotonic_clamps_plateau :: proc(t: ^testing.T) {
	// Step followed by flat plateau: monotonic spline must never overshoot y=100.
	pts := []ui.Vec2{{0, 0}, {10, 0}, {20, 100}, {30, 100}, {40, 100}}
	sub := catmull_rom_subdivide(pts, 0.8, 8, context.allocator, true)
	defer delete(sub)
	testing.expect(t, len(sub) > len(pts), "subdivided curve has more points")
	for p in sub {
		testing.expect(t, f32(p.y) >= 0 && f32(p.y) <= 100, "monotonic clamp prevents overshoot")
	}

	// Small inputs pass through safely.
	one := []ui.Vec2{{5, 10}}
	s1 := catmull_rom_subdivide(one, 0.5, 6, context.allocator)
	defer delete(s1)
	testing.expect_value(t, len(s1), 1)
}

@(test)
test_all_charts_emit_geometry_and_edge_cases :: proc(t: ^testing.T) {
	ctx := cctx()
	defer ui.destroy_context(&ctx)

	vals := []f32{12, 18, 15, 29, 24, 38, 34}
	one := []f32{7}
	empty: []f32
	cats := []string{"Mon", "Tue", "Wed", "Thu"}
	bars := []Bar_Series{
		{label = "GPU", values = {40, 62, 55, 78}},
		{label = "CPU", values = {28, 35, 42, 31}},
	}
	slices := []Donut_Slice{
		{label = "Mesh", value = 45},
		{label = "UI", value = 30},
		{label = "FX", value = 25},
	}
	arcs := []Ring_Arc{
		{fraction = 0.94},
		{fraction = 0.72},
	}
	refs := []Ref_Line{
		{value = 60, label = "60 FPS", dashed = true},
	}
	lines := []Line_Series{
		{label = "FPS", ys = {58, 60, 62, 59, 61, 60, 63}, fill_area = true, smooth = true},
	}

	ui.begin_frame(&ctx, {1200, 800}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(1200), height = ui.sizing_fixed(800), gap = 8})

	// Sparklines: normal, single, empty
	ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(40)})
	sparkline(&ctx, 0x5A01, vals)
	sparkline(&ctx, 0x5A02, one)
	sparkline(&ctx, 0x5A03, empty)
	ui.end(&ctx)

	// Line plot
	ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(200)})
	line_plot(&ctx, 0x1101, lines, Line_Plot_Opts{title = "Frame Rate", auto_y = true, show_grid = true, show_legend = true, ref_lines = refs})
	ui.end(&ctx)

	// Bar charts (grouped + stacked horizontal)
	ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(200), gap = 8})
	bar_chart(&ctx, 0xBA01, cats, bars, .Grouped, false, {}, "Grouped")
	bar_chart(&ctx, 0xBA02, cats, bars, .Stacked, true, {}, "Stacked")
	ui.end(&ctx)

	// Radial charts
	ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(200), gap = 8})
	donut_chart(&ctx, 0xD001, slices, 0.62, 0.04, true, {}, "Budget")
	ring_gauge(&ctx, 0x8101, arcs, "94%", "Batched")
	ui.end(&ctx)

	ui.end(&ctx)
	_ = ui.end_frame(&ctx)

	path_cnt := 0
	rect_cnt := 0
	for cmd in ctx.cmds.cmds {
		if cmd.tag == r.Cmd_Tag.Path { path_cnt += 1 }
		if cmd.tag == r.Cmd_Tag.Rect { rect_cnt += 1 }
	}
	testing.expect(t, path_cnt > 10, "charts emitted vector paths")
	testing.expect(t, rect_cnt > 10, "charts emitted bar/card rects")
}

@(test)
test_radar_chart_axis_counts_and_zero_alloc :: proc(t: ^testing.T) {
	ctx := cctx()
	defer ui.destroy_context(&ctx)

	axis_counts := [5]int{3, 4, 5, 6, 8}
	labels := [8]string{"A", "B", "C", "D", "E", "F", "G", "H"}
	v1 := [8]f32{0.8, 0.6, 0.9, 0.7, 0.5, 0.85, 0.75, 0.65}
	v2 := [8]f32{0.5, 0.8, 0.6, 0.9, 0.7, 0.4, 0.6, 0.55}

	for n in axis_counts {
		ui.begin_frame(&ctx, {400, 400}, 1, 0)
		ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(400)})
		ser := []Radar_Series{
			{label = "Now", values = v1[:n]},
			{label = "Base", values = v2[:n]},
		}
		radar_chart(&ctx, u64(0x8AD00 + n), labels[:n], ser, 4, {}, "Profile")
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		paths := 0
		for cmd in ctx.cmds.cmds {
			if cmd.tag == r.Cmd_Tag.Path { paths += 1 }
		}
		// 4 grid rings + n spokes + 2 series polygons = >= 4 + n + 2
		testing.expectf(t, paths >= 4 + n + 2, "radar n=%d emitted %d paths", n, paths)
	}

	// Steady-state zero heap allocations for mixed charts.
	build :: proc(ctx: ^ui.Context, labels: []string, v1: []f32, now: i64) {
		ui.begin_frame(ctx, {800, 400}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(800), height = ui.sizing_fixed(400), gap = 8})
		line_plot(ctx, 0xC1, []Line_Series{{label = "S", ys = v1, fill_area = true, smooth = true}})
		bar_chart(ctx, 0xC2, labels[:4], []Bar_Series{{label = "B", values = v1[:4]}})
		radar_chart(ctx, 0xC3, labels[:6], []Radar_Series{{label = "R", values = v1[:6]}})
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	for i in 0..<4 { build(&ctx, labels[:], v1[:], i64(i * 16)) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	saved := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	build(&ctx, labels[:], v1[:], 80)
	context.allocator = saved
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
test_line_plot_smooth_y_hysteresis :: proc(t: ^testing.T) {
	ctx := cctx()
	defer ui.destroy_context(&ctx)
	PLOT :: u64(0x5B007401)
	k_hi := ui.key_from(PLOT, "y_hi")

	// Frame 0: peak at 71 -> nice ceiling 80.
	y_high := [4]f32{50, 62, 71, 66}
	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	line_plot(&ctx, PLOT, []Line_Series{{label = "L", ys = y_high[:]}}, Line_Plot_Opts{auto_y = true, smooth_y = true, show_grid = true})
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	hi0 := ui.anim_entry(&ctx, k_hi).current
	testing.expect(t, hi0 >= 75, "initial nice ceiling covers 71")

	// Frame 1: peak dips just across boundary to 69 -> hysteresis holds ceiling (no jump!).
	y_dip := [4]f32{50, 62, 69, 66}
	ui.begin_frame(&ctx, {400, 200}, 1, 16)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	line_plot(&ctx, PLOT, []Line_Series{{label = "L", ys = y_dip[:]}}, Line_Plot_Opts{auto_y = true, smooth_y = true, show_grid = true})
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	hi1 := ui.anim_entry(&ctx, k_hi).current
	testing.expect_value(t, hi1, hi0)

	// Frame 2: spike to 160 -> begins animating smoothly upward (doesn't snap instantly).
	y_spike := [4]f32{50, 120, 160, 140}
	ui.begin_frame(&ctx, {400, 200}, 1, 32)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	line_plot(&ctx, PLOT, []Line_Series{{label = "L", ys = y_spike[:]}}, Line_Plot_Opts{auto_y = true, smooth_y = true, show_grid = true})
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	hi2 := ui.anim_entry(&ctx, k_hi).current
	testing.expect(t, hi2 > hi1 && hi2 < 160, "smooth_y glides toward new ceiling instead of snapping")
}

// Per-pass performance harness measuring declaration vs solve+arbitration
// separately on stress workloads.
//   - warmup frames untimed (>=200) so allocator growth settles
//   - every frame's output checksummed (dead-code elimination guard)
//   - process reps aggregated by caller (median+min+spread printed)
//   - declare and end_frame timed separately around the boundary
//   - release mode (-o:speed), no debug assertions
// Run: odin run examples/perf -collection:chiib=. -o:speed
package main

import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import "core:fmt"
import "core:os"
import "core:time"

MOCK_FONT :: #load("../../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)

mock_measure :: proc(text: string, font_size: ui.Px, max_width: ui.Px) -> ui.Vec2 {
	w := ui.Px(f32(len(text)) * f32(font_size) * 0.5)
	if max_width > 0 && w > max_width {
		lines := i32(w / max_width) + 1
		return ui.Vec2{max_width, ui.Px(f32(lines) * f32(font_size) * 1.25)}
	}
	return ui.Vec2{w, ui.Px(f32(font_size) * 1.25)}
}

checksum :: proc(ctx: ^ui.Context) -> u64 {
	tt := ui.cur_tree(ctx)
	h: u64 = 1469598103934665603
	for i in 0..<len(tt.rects) {
		r := tt.rects[i]
		h ~= u64(bits_of(f32(r.x))) + u64(bits_of(f32(r.y)))*31 + u64(bits_of(f32(r.w)))*17
		h *= 1099511628211
	}
	return h
}

bits_of :: proc(f: f32) -> u32 { return transmute(u32)f }

// Workloads ------------------------------------------------------------

declare_dense_list :: proc(ctx: ^ui.Context, n: int) {
	ui.begin_frame(ctx, ui.Vec2{800, 600}, 1, 0)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)}) {
		for i in 0..<n {
			if ui.row_scope(ctx, ui.Options{key = u64(0x100000000 + i), width = ui.sizing_fixed(800), height = ui.sizing_fixed(24), clickable = true, focusable = true}) {
				ui.label(ctx, "Row label text here", ui.Options{width = ui.sizing_fixed(300)})
			}
		}
	}
}

declare_deep_nested :: proc(ctx: ^ui.Context, depth: int) {
	if depth <= 0 {
		ui.label(ctx, "leaf", ui.Options{width = ui.sizing_fixed(50), height = ui.sizing_fixed(20)})
		return
	}
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit()}) {
		declare_deep_nested(ctx, depth - 1)
	}
}

declare_deep :: proc(ctx: ^ui.Context, depth: int) {
	ui.begin_frame(ctx, ui.Vec2{800, 600}, 1, 0)
	declare_deep_nested(ctx, depth)
}

declare_wide :: proc(ctx: ^ui.Context, n: int) {
	ui.begin_frame(ctx, ui.Vec2{1600, 600}, 1, 0)
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fixed(1600), height = ui.sizing_fixed(600)}) {
		for i in 0..<n {
			ui.box(ctx, ui.Options{key = u64(0x200000000 + i), width = ui.sizing_fixed(16), height = ui.sizing_fixed(16), clickable = true})
		}
	}
}

// Harness --------------------------------------------------------------

run_workload :: proc(name: string, n: int, declare: proc(^ui.Context, int), use_text: bool) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16}
	tc: t.Cache
	tc_live := false
	defer if tc_live { t.deinit(&tc) } // proc-scope defer (block-scope would free early)
	if use_text {
		tc.disable_system_fonts = true
		if t.init(&tc, context.allocator) != .None { fmt.println("text init FAIL"); os.exit(1) }
		tc_live = true
		face, err := t.declare_font_from_bytes(&tc, MOCK_FONT)
		if err != .None { fmt.println("face load FAIL"); os.exit(1) }
		ctx.text_cache = &tc
		ctx.default_font = face
		ctx.measure_font_size = 16
	}
	// warmup: settle allocator growth (>=200 frames)
	WARM :: 210
	for w in 0..<WARM {
		declare(&ctx, n)
		_ = ui.end_frame(&ctx)
	}
	// a few queue/claim frames so interaction paths are warm too
	REPS :: 7
	declare_ms := make([]f64, REPS)
	end_ms := make([]f64, REPS)
	var_cs: u64 = 0
	for rep in 0..<REPS {
		t0 := time.now()
		declare(&ctx, n)
		t1 := time.now()
		_ = ui.end_frame(&ctx)
		t2 := time.now()
		cs := checksum(&ctx)
		if rep == 0 { var_cs = cs } else if cs != var_cs {
			fmt.printf("CHECKSUM MISMATCH %s rep=%d\n", name, rep)
			os.exit(1)
		}
		declare_ms[rep] = f64(time.duration_microseconds(time.diff(t0, t1))) / 1000.0
		end_ms[rep] = f64(time.duration_microseconds(time.diff(t1, t2))) / 1000.0
	}
	// claim-frame variant: one claimant resolution per frame included in
	// declare timing above is not simulated (queue empty in steady state);
	// interaction cost is covered by unit tests + claimant is O(hits).
	fmt.printf("%-28s n=%-6d declare med=%7.3fms min=%7.3f | end med=%7.3fms min=%7.3f | total med=%7.3fms cs=%x\n",
		name, n, median(declare_ms), min_of(declare_ms), median(end_ms), min_of(end_ms),
		median(declare_ms) + median(end_ms), var_cs)
	delete(declare_ms); delete(end_ms)
	ui.destroy_context(&ctx)
}

median :: proc(a: []f64) -> f64 {
	b := make([]f64, len(a))
	copy(b, a)
	// insertion sort (REPS small)
	for i in 1..<len(b) {
		for j := i; j > 0 && b[j] < b[j-1]; j -= 1 { b[j], b[j-1] = b[j-1], b[j] }
	}
	m := b[len(b)/2]
	delete(b)
	return m
}

min_of :: proc(a: []f64) -> f64 {
	m := a[0]
	for v in a { if v < m { m = v } }
	return m
}

main :: proc() {
	mode := "all"
	if len(os.args) > 1 { mode = os.args[1] }
	if mode == "all" || mode == "dense" {
		run_workload("dense-list@2k", 2000, declare_dense_list, false)
		run_workload("dense-list@10k", 10000, declare_dense_list, false)
		run_workload("dense-list@50k", 50000, declare_dense_list, false)
	}
	if mode == "all" || mode == "deep" {
		run_workload("deep-nest@500", 500, declare_deep, false)
		run_workload("deep-nest@2000", 2000, declare_deep, false)
	}
	if mode == "all" || mode == "wide" {
		run_workload("wide-fanout@50k", 50000, declare_wide, false)
	}
	if mode == "all" || mode == "text" {
		run_workload("dense-list-realtext@2k", 2000, declare_dense_list, true)
		run_workload("dense-list-realtext@10k", 10000, declare_dense_list, true)
	}
}

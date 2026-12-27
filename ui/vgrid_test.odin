package ui

import "core:mem"
import "core:testing"

@(private = "file")
vg_ctx :: proc() -> Context {
	return Context{measure_proc = proc(s: string, sz: Px, w: Px) -> Vec2 { return {Px(len(s) * 8), sz} }, measure_font_size = 16, motion_scale = 1}
}

@(test)
test_vgrid_fixed_cols_and_windowing :: proc(t: ^testing.T) {
	ctx := vg_ctx()
	defer destroy_context(&ctx)
	scroll: Scroll_State
	vg: VGrid_State

	SCROLL_K :: u64(0x901D01)
	spec := VGrid_Spec{count = 100, cols = 4, cell_h = 50, gap_x = 8, gap_y = 10}

	run_frame :: proc(ctx: ^Context, vg: ^VGrid_State, scroll: ^Scroll_State, spec: VGrid_Spec, now: i64) -> (first, last: i32) {
		begin_frame(ctx, {400, 200}, 1, now)
		sopts := Scroll_Opts{key = SCROLL_K, width = sizing_fixed(400), height = sizing_fixed(200)}
		panel := scroll_begin(ctx, sopts, scroll)
		first, last = vgrid_begin(ctx, vg, scroll, 400, 200, spec)
		for r := vg.first_row; r < vg.last_row; r += 1 {
			vgrid_row_begin(ctx, vg)
			for c: i32 = 0; c < vg.cols; c += 1 {
				idx := r * vg.cols + c
				if idx >= vg.count { break }
				box(ctx, Options{
					key = vgrid_cell_key(vg, u64(idx + 1)),
					width = sizing_fixed(vg.cell_w),
					height = sizing_fixed(vg.cell_h),
				})
			}
			vgrid_row_end(ctx)
		}
		vgrid_end(ctx, vg, scroll)
		scroll_end(ctx, sopts, scroll, panel)
		_ = end_frame(ctx)
		return first, last
	}

	first, last := run_frame(&ctx, &vg, &scroll, spec, 0)
	testing.expect_value(t, vg.cols, i32(4))
	testing.expect_value(t, vg.rows, i32(25))
	testing.expect_value(t, first, i32(0))
	testing.expect(t, last > first && last < spec.count, "only visible window declared")
	expected_total := Px(25 * 50 + 24 * 10)
	testing.expect_value(t, scroll.content_h, expected_total)

	// Scroll to middle: window shifts cleanly.
	scroll.scroll_y = 600
	first2, last2 := run_frame(&ctx, &vg, &scroll, spec, 16)
	testing.expect(t, first2 > 0, "scrolled past row 0")
	testing.expect(t, last2 > first2 && last2 < spec.count, "still windowed in middle")

	// Warm up both double-buffered trees at scrolled offset.
	for i in 0..<4 {
		_, _ = run_frame(&ctx, &vg, &scroll, spec, 32 + i64(i * 16))
	}

	// Steady-state zero heap allocations.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	saved := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	_, _ = run_frame(&ctx, &vg, &scroll, spec, 96)
	context.allocator = saved
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
test_vgrid_autofit_partial_last_and_empty :: proc(t: ^testing.T) {
	ctx := vg_ctx()
	defer destroy_context(&ctx)
	scroll: Scroll_State
	vg: VGrid_State

	// Auto-fit: viewport 330, min_cell_w 100, gap_x 10 -> (330+10)/(100+10) = 3 cols
	begin_frame(&ctx, {330, 200}, 1, 0)
	sopts1 := Scroll_Opts{key = 0x901D02, width = sizing_fixed(330), height = sizing_fixed(200)}
	p1 := scroll_begin(&ctx, sopts1, &scroll)
	first, last := vgrid_begin(&ctx, &vg, &scroll, 330, 200, VGrid_Spec{count = 7, min_cell_w = 100, cell_h = 40, gap_x = 10, gap_y = 8})
	vgrid_end(&ctx, &vg, &scroll)
	scroll_end(&ctx, sopts1, &scroll, p1)
	_ = end_frame(&ctx)

	testing.expect_value(t, vg.cols, i32(3))
	testing.expect_value(t, vg.rows, i32(3))
	testing.expect_value(t, first, i32(0))
	testing.expect_value(t, last, i32(7))
	testing.expect_value(t, vg.cell_w, Px(103.333336))

	// Empty grid
	vg2: VGrid_State
	scroll2: Scroll_State
	begin_frame(&ctx, {300, 200}, 1, 16)
	sopts2 := Scroll_Opts{key = 0x901D03, width = sizing_fixed(300), height = sizing_fixed(200)}
	p2 := scroll_begin(&ctx, sopts2, &scroll2)
	f0, l0 := vgrid_begin(&ctx, &vg2, &scroll2, 300, 200, VGrid_Spec{count = 0, cols = 4, cell_h = 40})
	vgrid_end(&ctx, &vg2, &scroll2)
	scroll_end(&ctx, sopts2, &scroll2, p2)
	_ = end_frame(&ctx)

	testing.expect_value(t, f0, i32(0))
	testing.expect_value(t, l0, i32(0))
	testing.expect_value(t, vg2.rows, i32(0))
	testing.expect_value(t, scroll2.content_h, Px(0))
}

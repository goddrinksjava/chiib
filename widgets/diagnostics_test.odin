package widgets

import "core:mem"
import "core:testing"
import ui "chiib:ui"

@(test)
test_diagnostics_panel_expanded_collapsed_and_zero_alloc :: proc(tst: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	ctx: ui.Context
	ui.init(&ctx, alloc)
	defer ui.destroy_context(&ctx)
	th := theme_catppuccin_mocha()

	hist := [8]f32{1.2, 1.5, 1.3, 2.0, 1.8, 1.4, 1.1, 1.6}
	collapsed := false
	opts := Diagnostics_Opts{
		title     = "Dev",
		stats     = Diagnostics_Stats{
			show           = true,
			fps            = 60.0,
			frame_ms       = 1.4,
			frame_history  = hist[:],
			frames_partial = 10,
			frames_full    = 2,
			frames_skipped = 5,
			tess_hits      = 20,
			tess_misses    = 4,
		},
		banner    = Diagnostics_Banner{text = "gen 2 · 2 ms swap"},
		collapsed = &collapsed,
	}

	// Warmup frame (populates persistent state / cmdlist capacity).
	ui.begin_frame(&ctx, {800, 600}, 1, 0)
	_ = theme_scope(&ctx, &th)
	if diagnostics_begin(&ctx, ui.key_from(1, "diag"), opts) {
		text(&ctx, "custom child", .Caption)
		diagnostics_end(&ctx)
	}
	_ = ui.end_frame(&ctx)

	// Steady-state frame must not allocate on the heap.
	before_allocs := track.total_allocation_count
	ui.begin_frame(&ctx, {800, 600}, 1, 16)
	_ = theme_scope(&ctx, &th)
	if diagnostics_begin(&ctx, ui.key_from(1, "diag"), opts) {
		text(&ctx, "custom child", .Caption)
		diagnostics_end(&ctx)
	}
	_ = ui.end_frame(&ctx)
	testing.expect_value(tst, track.total_allocation_count, before_allocs)
	testing.expect(tst, len(ctx.cmds.paths) > 0, "sparkline path emitted inside diagnostics panel")

	// Collapsed state closes itself and returns false.
	collapsed = true
	ui.begin_frame(&ctx, {800, 600}, 1, 32)
	_ = theme_scope(&ctx, &th)
	expanded := diagnostics_begin(&ctx, ui.key_from(1, "diag"), opts)
	testing.expect(tst, !expanded, "collapsed diagnostics_begin returns false")
	_ = ui.end_frame(&ctx)
}

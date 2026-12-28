package widgets

import "core:testing"
import ui "chiib:ui"

@(test)
test_palette_outside_root_container :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	PAL :: u64(0x9A1E7701)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{{title = "Action A"}}

	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(&ctx, ui.Options{width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
	ui.end(&ctx)
	// Palette declared after the root container closed (and root was anonymous):
	// must not assert and must emit palette nodes.
	out := palette(&ctx, PAL, entries, {}, &pst)
	err := ui.end_frame(&ctx)
	testing.expect_value(t, err, ui.Error.None)
	testing.expect(t, out.kind == .Open, "palette opens cleanly outside root container")
	pidx := find_node_index(&ctx, PAL)
	testing.expect(t, pidx >= 0, "palette node present in tree")
	if pidx >= 0 {
		r0 := ui.cur_tree(&ctx).rects[0]
		pr := ui.cur_tree(&ctx).rects[pidx]
		testing.expect(t, r0.w == 480 && r0.h == 320, "primary root stays laid out behind multi-root palette")
		testing.expect(t, pr.w > 0 && pr.h > 0 && pr.x > 0 && pr.y > 0, "multi-root palette centered in viewport")
	}
}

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

@(test)
test_palette_click_row_chooses_not_dismisses :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	PAL :: u64(0x9A1E7702)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{
		{title = "Color Theme", keywords = "gruvbox dark"},
		{title = "Font Size Larger", keywords = "text zoom"},
	}

	step :: proc(ctx: ^ui.Context, pst: ^Palette_State, entries: []Palette_Entry, now: i64) -> Palette_Outcome {
		ui.begin_frame(ctx, {640, 480}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(640), height = ui.sizing_fixed(480)})
		ui.end(ctx)
		out := palette(ctx, PAL, entries, {}, pst)
		_ = ui.end_frame(ctx)
		return out
	}

	// Open and settle focus onto query input.
	_ = step(&ctx, &pst, entries, 0)
	_ = step(&ctx, &pst, entries, 200)
	_ = step(&ctx, &pst, entries, 400)

	// Locate row 1 ("Font Size Larger") and click it (press on frame A, release on frame B).
	row1_key := ui.key_from_i(PAL, "row", 1)
	r1, ok := ui.last_rect(&ctx, row1_key)
	testing.expect(t, ok && r1.w > 0 && r1.h > 0, "row 1 rect present")
	pt := ui.Vec2{r1.x + r1.w * 0.5, r1.y + r1.h * 0.5}

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = pt})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = pt, button = .Left})
	_ = step(&ctx, &pst, entries, 416)
	// Realistic human click: mouse held down for 2 frames (~32ms) before release!
	_ = step(&ctx, &pst, entries, 432)
	_ = step(&ctx, &pst, entries, 448)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = pt, button = .Left})
	out := step(&ctx, &pst, entries, 464)

	// Advance fade until terminal outcome is emitted.
	now := i64(448)
	for out.kind == .Open && now < 1200 {
		out = step(&ctx, &pst, entries, now)
		now += 32
	}
	testing.expect_value(t, out.kind, Palette_Outcome_Kind.Chosen)
	testing.expect_value(t, out.index, i32(1))
}

@(test)
test_palette_arrow_keys_navigate :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	PAL :: u64(0x9A1E7703)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{
		{title = "First"},
		{title = "Second"},
		{title = "Third"},
	}

	step :: proc(ctx: ^ui.Context, pst: ^Palette_State, entries: []Palette_Entry, now: i64) -> Palette_Outcome {
		ui.begin_frame(ctx, {640, 480}, 1, now)
		if ui.inert_scope(ctx, true) {
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fixed(640), height = ui.sizing_fixed(480)}) {
				_ = button(ctx, ui.key_from(0, "bg_btn"), "Background")
			}
		}
		out := palette(ctx, PAL, entries, {}, pst)
		_ = ui.end_frame(ctx)
		return out
	}

	// Open palette (frame 0), settle focus (frame 1).
	_ = step(&ctx, &pst, entries, 0)
	_ = step(&ctx, &pst, entries, 16)
	testing.expect_value(t, pst.selected, i32(0))

	// Press Down -> should select index 1.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	_ = step(&ctx, &pst, entries, 32)
	testing.expect_value(t, pst.selected, i32(1))

	// Press Down again -> should select index 2.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	_ = step(&ctx, &pst, entries, 48)
	testing.expect_value(t, pst.selected, i32(2))

	// Press Up -> should select index 1.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Up})
	_ = step(&ctx, &pst, entries, 64)
	testing.expect_value(t, pst.selected, i32(1))
}

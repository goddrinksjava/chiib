package render

import "core:math"
import "core:testing"

@(private="file")
emit_test_rect :: proc(cl: ^CmdList, x, y, w, h: f32, fill: Color, rp_extra: Rect_Payload = {}) {
	rp := rp_extra
	rp.fill = fill
	pidx := i32(len(cl.rects))
	append(&cl.rects, rp)
	cmdlist_emit(cl, Cmd{
		tag = .Rect,
		blend = .Over,
		coverage = .Analytic,
		clip_idx = NO_CLIP,
		payload = pidx,
		rect = {x, y, w, h},
	})
}

@(test)
test_dirty_grid_identical_skips :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)

	emit_test_rect(&cl, 10, 10, 50, 50, srgb8(200, 50, 50, 255))
	ch := color_hash({})

	// Frame 1: invalid grid -> Full.
	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o1, Dirty_Outcome.Full)
	testing.expect_value(t, c1, 1)
	dirty_grid_commit(&g, o1, r1[:c1])

	// Frame 2: identical CmdList -> Skip.
	o2, _, c2 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o2, Dirty_Outcome.Skip)
	testing.expect_value(t, c2, 0)

	// Frame 3: identical CmdList with newly pushed clip (different clip.gen) -> still Skip.
	cmdlist_reset(&cl)
	ci := cmdlist_push_clip(&cl, ClipEntry{kind = .Rect, rect = {0, 0, 200, 200}})
	rp := Rect_Payload{fill = srgb8(200, 50, 50, 255)}
	append(&cl.rects, rp)
	cmdlist_emit(&cl, Cmd{tag = .Rect, clip_idx = ci, payload = 0, rect = {10, 10, 50, 50}})
	o3, r3, c3 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o3, Dirty_Outcome.Partial)
	dirty_grid_commit(&g, o3, r3[:c3])

	cmdlist_reset(&cl)
	ci2 := cmdlist_push_clip(&cl, ClipEntry{kind = .Rect, rect = {0, 0, 200, 200}})
	append(&cl.rects, rp)
	cmdlist_emit(&cl, Cmd{tag = .Rect, clip_idx = ci2, payload = 0, rect = {10, 10, 50, 50}})
	o4, _, _ := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o4, Dirty_Outcome.Skip)
}

@(test)
test_dirty_grid_partial_move_and_recolor :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)
	ch := color_hash({})

	// Frame 1: static rect + moving rect.
	emit_test_rect(&cl, 10, 10, 40, 40, srgb8(255, 0, 0, 255))
	emit_test_rect(&cl, 200, 200, 40, 40, srgb8(0, 255, 0, 255))
	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o1, Dirty_Outcome.Full)
	dirty_grid_commit(&g, o1, r1[:c1])

	// Frame 2: move second rect to (350, 350).
	cmdlist_reset(&cl)
	emit_test_rect(&cl, 10, 10, 40, 40, srgb8(255, 0, 0, 255))
	emit_test_rect(&cl, 350, 350, 40, 40, srgb8(0, 255, 0, 255))
	o2, r2, c2 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o2, Dirty_Outcome.Partial)
	testing.expect(t, c2 >= 1 && c2 <= 2, "expected 1..2 dirty rects covering old and new positions")

	// Verify old position (200..240) and new position (350..390) are covered,
	// while static rect (10..50) is NOT covered.
	covers :: proc(rects: []Dirty_Rect, px, py: i32) -> bool {
		for r in rects {
			if px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h {
				return true
			}
		}
		return false
	}
	testing.expect(t, covers(r2[:c2], 220, 220), "old rect center should be dirty")
	testing.expect(t, covers(r2[:c2], 370, 370), "new rect center should be dirty")
	testing.expect(t, !covers(r2[:c2], 20, 20), "static rect should remain clean")
}

@(test)
test_dirty_grid_threshold_and_rect_cap :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)
	ch := color_hash({})

	// Frame 1: empty.
	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	dirty_grid_commit(&g, o1, r1[:c1])

	// Frame 2: full-screen rect (>55% dirty) -> Full.
	emit_test_rect(&cl, 0, 0, 512, 512, srgb8(10, 20, 30, 255))
	o2, _, _ := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o2, Dirty_Outcome.Full)
	dirty_grid_commit(&g, o2, {})

	// Frame 3: 5 disjoint 10x10 rects in separate cells -> exceeds DIRTY_MAX_RECTS (4) -> Full.
	cmdlist_reset(&cl)
	emit_test_rect(&cl, 0, 0, 512, 512, srgb8(10, 20, 30, 255))
	for i in 0 ..< 5 {
		x := f32((i % 3) * 192 + 8)
		y := f32((i / 3) * 192 + 8)
		emit_test_rect(&cl, x, y, 10, 10, srgb8(255, 255, 255, 255))
	}
	o3, _, _ := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o3, Dirty_Outcome.Full)
}

@(test)
test_dirty_grid_epochs_invalidate_cells :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)
	ch := color_hash({})

	// Image at (10, 10, 40, 40) + Text at (300, 300, 40, 20).
	append(&cl.images, Image_Payload{tex_idx = 7, tex_gen = 1, src = {0, 0, 40, 40}, tint = {1, 1, 1, 1}})
	cmdlist_emit(&cl, Cmd{tag = .Image, clip_idx = NO_CLIP, payload = 0, rect = {10, 10, 40, 40}})

	append(&cl.glyphs, Glyph_Inst{glyph_index = 42, face = 1, atlas = {0, 0, 10, 12}, advance = 10, offset = {300, 300}})
	append(&cl.runs, Glyph_Run{inst_off = 0, inst_cnt = 1, size_px = 16, baseline = 12, line_h = 18, color = {1, 1, 1, 1}})
	cmdlist_emit(&cl, Cmd{tag = .Text, clip_idx = NO_CLIP, payload = 0, rect = {300, 300, 40, 20}})

	epoch: u64 = 1
	resolver :: proc(tex_idx, tex_gen: u32, user: rawptr) -> u64 {
		ep := (^u64)(user)^
		return ep if tex_idx == 7 else 0
	}

	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 10, resolver, &epoch)
	dirty_grid_commit(&g, o1, r1[:c1])

	// Same epochs -> Skip.
	o2, _, _ := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 10, resolver, &epoch)
	testing.expect_value(t, o2, Dirty_Outcome.Skip)

	// Bump texture epoch -> Partial covering only the image cell.
	epoch = 2
	o3, r3, c3 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 10, resolver, &epoch)
	testing.expect_value(t, o3, Dirty_Outcome.Partial)
	testing.expect_value(t, c3, 1)
	testing.expect(t, r3[0].x == 0 && r3[0].y == 0 && r3[0].w <= 64 && r3[0].h <= 64, "only image cell should be dirty")
	dirty_grid_commit(&g, o3, r3[:c3])

	// Bump glyph atlas epoch -> Partial covering only the text cell.
	o4, r4, c4 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 11, resolver, &epoch)
	testing.expect_value(t, o4, Dirty_Outcome.Partial)
	testing.expect_value(t, c4, 1)
	testing.expect(t, r4[0].x >= 256 && r4[0].y >= 256, "only text cell should be dirty")
}

@(test)
test_dirty_grid_backdrop_blur_dependency :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)
	ch := color_hash({})

	build_scene :: proc(cl: ^CmdList, bg_col: Color) {
		cmdlist_reset(cl)
		// Small rect at (100, 100, 20, 20) underneath / adjacent to blur.
		emit_test_rect(cl, 100, 100, 20, 20, bg_col)
		// Backdrop_Blur covering (100, 100, 200, 100) with radius 16.
		append(&cl.effects, Effect_Payload{kind = .Backdrop_Blur, radius = 16, tint = {1, 1, 1, 0.2}})
		cmdlist_emit(cl, Cmd{tag = .Effect, clip_idx = NO_CLIP, payload = 0, rect = {100, 100, 200, 100}})
	}

	build_scene(&cl, srgb8(255, 0, 0, 255))
	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	dirty_grid_commit(&g, o1, r1[:c1])

	// Recolor only the tiny rect at (100,100,20,20); the entire blur (100..300) must become dirty.
	build_scene(&cl, srgb8(0, 0, 255, 255))
	o2, r2, c2 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o2, Dirty_Outcome.Partial)
	testing.expect_value(t, c2, 1)
	testing.expect(t, r2[0].x <= 100 && r2[0].x + r2[0].w >= 300, "blur full width should be dirty")
	testing.expect(t, r2[0].y <= 100 && r2[0].y + r2[0].h >= 200, "blur full height should be dirty")
}

@(test)
test_dirty_grid_shadow_and_xform_bounds :: proc(t: ^testing.T) {
	cl: CmdList
	defer cmdlist_free(&cl)

	// Rect with shadow offset (40, 0) and blur 10.
	emit_test_rect(&cl, 100, 100, 40, 40, srgb8(255, 255, 255, 255), Rect_Payload{
		shadow_dx = 40,
		shadow_dy = 0,
		shadow_blur = 10,
		shadow = srgb8(0, 0, 0, 180),
	})
	aabb, ok := cmd_bounds(&cl, &cl.cmds[0], 512, 512)
	testing.expect(t, ok, "shadow rect bounds should be non-empty")
	testing.expect(t, aabb[2] >= 200, "shadow blur + dx should expand right edge past 200")

	// Rotated rect (45 deg around center 200,200).
	cmdlist_reset(&cl)
	append(&cl.xforms, xform_rotate_about(200, 200, math.PI * 0.25))
	append(&cl.rects, Rect_Payload{fill = srgb8(255, 0, 0, 255)})
	c := Cmd{tag = .Rect, clip_idx = NO_CLIP, payload = 0, rect = {150, 180, 100, 40}}
	cmd_set_xform(&c, 0)
	cmdlist_emit(&cl, c)

	raabb, rok := cmd_bounds(&cl, &cl.cmds[0], 512, 512)
	testing.expect(t, rok, "rotated rect bounds should be non-empty")
	// Unrotated y was [180..220]; 45-deg rotated 100x40 has height ~99px -> y0 < 155, y1 > 245.
	testing.expect(t, raabb[1] < 160 && raabb[3] > 240, "rotated rect should expand vertical AABB")
}

@(test)
test_dirty_grid_union_since_buffer_age :: proc(t: ^testing.T) {
	g: Dirty_Grid
	defer dirty_grid_deinit(&g)

	cl: CmdList
	defer cmdlist_free(&cl)
	ch := color_hash({})

	// Frame 1: Full (seq 1).
	emit_test_rect(&cl, 10, 10, 20, 20, srgb8(255, 0, 0, 255))
	o1, r1, c1 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	dirty_grid_commit(&g, o1, r1[:c1])
	testing.expect_value(t, g.frame_seq, u64(1))

	// Frame 2: Partial at cell (0,0) (seq 2).
	cmdlist_reset(&cl)
	emit_test_rect(&cl, 10, 10, 20, 20, srgb8(0, 255, 0, 255))
	o2, r2, c2 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o2, Dirty_Outcome.Partial)
	dirty_grid_commit(&g, o2, r2[:c2])
	testing.expect_value(t, g.frame_seq, u64(2))

	// Frame 3 pending: Partial at cell (4,4) (256..320).
	cmdlist_reset(&cl)
	emit_test_rect(&cl, 10, 10, 20, 20, srgb8(0, 255, 0, 255))
	emit_test_rect(&cl, 260, 260, 20, 20, srgb8(0, 0, 255, 255))
	o3, r3, c3 := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
	testing.expect_value(t, o3, Dirty_Outcome.Partial)

	// Image last seen at seq 1 (buffer_age = 2): union of frame 2 + pending frame 3 -> 2 rects.
	full2, u2, uc2 := dirty_grid_union_since(&g, 1, o3, r3[:c3])
	testing.expect(t, !full2, "buffer_age 2 with 2 small rects should stay partial")
	testing.expect_value(t, uc2, 2)
	_ = u2

	// Image never seen (seq 0) -> full.
	full0, _, _ := dirty_grid_union_since(&g, 0, o3, r3[:c3])
	testing.expect(t, full0, "uninitialized swapchain image must trigger full composite")

	// Commit frame 3..8 to overflow DIRTY_HISTORY_CAP (6).
	dirty_grid_commit(&g, o3, r3[:c3])
	for i in 0 ..< DIRTY_HISTORY_CAP {
		cmdlist_reset(&cl)
		emit_test_rect(&cl, 10, 10, 20, 20, srgb8(u8(i * 30), 255, 0, 255))
		oi, ri, ci := dirty_grid_evaluate(&g, &cl, 512, 512, ch, 0)
		dirty_grid_commit(&g, oi, ri[:ci])
	}
	full_old, _, _ := dirty_grid_union_since(&g, 1, .Partial, r3[:c3])
	testing.expect(t, full_old, "history overflow must fall back to full composite")
}

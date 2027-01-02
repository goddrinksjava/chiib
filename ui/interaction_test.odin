package ui

import "core:testing"
import r "chiib:render"

test_ctx :: proc() -> Context {
	return Context{measure_proc = mock_measure, measure_font_size = 16}
}


fixed_box :: proc(ctx: ^Context, k: u64, x, y, w, h: Px, clickable, focusable: bool) {
	// absolute-ish placement via fixed sizing in a root column is complex;
	// use root row children with fixed sizes — positions derive from layout.
	box(ctx, Options{
		key = k, width = sizing_fixed(w), height = sizing_fixed(h),
		clickable = clickable, focusable = focusable,
	})
	_ = x; _ = y
}

@(private = "file")
drag_box_frame :: proc(ctx: ^Context, k: u64, now: i64) -> Signal {
	begin_frame(ctx, Vec2{400, 100}, 1, now)
	row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	fixed_box(ctx, k, 0, 0, 100, 50, true, false)
	s := signal(ctx, k)
	end(ctx)
	_ = end_frame(ctx)
	return s
}

@(test)
test_claimant_and_click :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K1 :: 0xA11CE001
	// frame 1: declare two clickable boxes, solve (geometry exists frame 2)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	fixed_box(&ctx, 0xB0B20002, 0, 0, 100, 50, true, true)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// frame 2: press on first box (its rect from frame 1), then release
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	fixed_box(&ctx, 0xB0B20002, 0, 0, 100, 50, true, true)
	end(&ctx)
	testing.expect(t, claim(&ctx, K1), "press claimant should be first box")
	s := signal(&ctx, K1)
	testing.expect(t, s.seq != 0 && !s.dragging, "claimant pressed (below drag slop)")
	testing.expect(t, !signal(&ctx, 0xB0B20002).dragging, "non-claimant never drags")
	testing.expect(t, end_frame(&ctx) == .None)
	// press-to-focus: claimant was focusable
	testing.expect(t, ctx.focus_id_prev == K1, "press-to-focus arbitrated")

	// frame 3: release without move -> left_clicked, snapshot pure (call twice)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{10, 10}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 32)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	fixed_box(&ctx, 0xB0B20002, 0, 0, 100, 50, true, true)
	end(&ctx)
	s1 := signal(&ctx, K1)
	s2 := signal(&ctx, K1)
	testing.expect(t, s1.left_clicked && s2.left_clicked, "snapshot is pure/repeatable")
	testing.expect(t, s1.released)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_drag_suppresses_click :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K1 :: 0xD12A6001
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// move far, then release -> no click
	push_event(&ctx, Event{kind = .Move, pos = Vec2{80, 40}})
	push_event(&ctx, Event{kind = .Release, pos = Vec2{80, 40}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 32)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	fixed_box(&ctx, K1, 0, 0, 100, 50, true, true)
	end(&ctx)
	s := signal(&ctx, K1)
	testing.expect(t, s.released && !s.left_clicked, "dragged press must not click")
	testing.expect(t, s.offset.x == 70 && s.offset.y == 30, "final offset on release frame")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_drag_slop_jitter_and_release_in_rect :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K :: u64(0xD5A60001)
	_ = drag_box_frame(&ctx, K, 0)

	// 2 px jitter still clicks
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	s := drag_box_frame(&ctx, K, 16)
	testing.expect(t, !s.dragging, "press inside slop is not dragging")
	push_event(&ctx, Event{kind = .Move, pos = Vec2{12, 11}})
	push_event(&ctx, Event{kind = .Release, pos = Vec2{12, 11}, button = .Left})
	s = drag_box_frame(&ctx, K, 32)
	testing.expect(t, s.released && s.left_clicked, "2 px jitter click succeeds")

	// 4 px drag sets dragging and suppresses the click
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	_ = drag_box_frame(&ctx, K, 48)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{10, 14}})
	s = drag_box_frame(&ctx, K, 64)
	testing.expect(t, s.dragging, "4 px movement latches dragging")
	push_event(&ctx, Event{kind = .Release, pos = Vec2{10, 14}, button = .Left})
	s = drag_box_frame(&ctx, K, 80)
	testing.expect(t, s.released && !s.left_clicked, "drag suppresses the click")

	// sub-slop release outside the rect is not a click
	push_event(&ctx, Event{kind = .Press, pos = Vec2{99, 40}, button = .Left})
	_ = drag_box_frame(&ctx, K, 96)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{101, 40}})
	push_event(&ctx, Event{kind = .Release, pos = Vec2{101, 40}, button = .Left})
	s = drag_box_frame(&ctx, K, 112)
	testing.expect(t, s.released && !s.left_clicked, "release outside the rect suppresses the click")
}

@(private = "file")
hover_declare :: proc(ctx: ^Context) {
	CLIP :: u64(0xC11F0001)
	CV :: u64(0xC11F0002)
	CC :: u64(0xC11F0003)
	UNDER :: u64(0xC11F0004)
	POPUP :: u64(0xC11F0005)
	absolute(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	absolute(ctx, Options{
		key = CLIP, width = sizing_fixed(100), height = sizing_fixed(50),
		clip = .Local, fixed_pos = {0, 0},
	})
	box(ctx, Options{key = CV, width = sizing_fixed(20), height = sizing_fixed(20), fixed_pos = {10, 10}})
	box(ctx, Options{key = CC, width = sizing_fixed(20), height = sizing_fixed(20), fixed_pos = {10, 80}})
	end(ctx)
	box(ctx, Options{key = UNDER, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, fixed_pos = {150, 0}})
	box(ctx, Options{key = POPUP, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, z = 10, fixed_pos = {150, 0}})
	end(ctx)
}

@(test)
test_hovered_respects_clip_and_occlusion :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	CLIP :: u64(0xC11F0001)
	CV :: u64(0xC11F0002)
	CC :: u64(0xC11F0003)
	UNDER :: u64(0xC11F0004)
	POPUP :: u64(0xC11F0005)
	_ = CLIP
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	hover_declare(&ctx)
	_ = end_frame(&ctx)

	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	hover_declare(&ctx)
	ctx.mouse = Vec2{15, 15}
	testing.expect(t, hovered(&ctx, CV), "visible child hovers")
	ctx.mouse = Vec2{15, 85}
	testing.expect(t, !hovered(&ctx, CC), "clipped scroll child does not hover")
	ctx.mouse = Vec2{160, 10}
	testing.expect(t, !hovered(&ctx, UNDER), "popup-occluded box does not hover")
	testing.expect(t, hovered(&ctx, POPUP), "popup itself hovers")
	_ = end_frame(&ctx)
}

@(test)
test_ime_claim_tiers_and_unfocus_block :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	A :: u64(0x11AE0001)
	B :: u64(0x11AE0002)
	C :: u64(0x11AE0003)
	begin_frame(&ctx, Vec2{400, 100}, 1, 0)
	_ = end_frame(&ctx)
	// press-seq beats restore; higher seq wins among presses
	begin_frame(&ctx, Vec2{400, 100}, 1, 16)
	ime_claim(&ctx, A)
	ime_claim_press(&ctx, B, 5)
	ime_claim_press(&ctx, C, 3)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.ime_key == B, "press claim with higher seq beats restore and lower seq")
	// current owner beats another restorer
	begin_frame(&ctx, Vec2{400, 100}, 1, 32)
	ime_claim(&ctx, A)
	ime_claim(&ctx, B)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.ime_key == B, "current owner wins among restore claims")
	// unfocus frame blocks a same-frame restore claim
	begin_frame(&ctx, Vec2{400, 100}, 1, 48)
	ime_unfocus(&ctx)
	ime_claim(&ctx, C)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.ime_key == 0, "unfocus_frame blocks same-frame restore")
}

@(test)
test_pointer_left_releases_grab_and_clears_mouse_down :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K1 :: 0xB1AF0001
	declare :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
		fixed_box(ctx, K1, 0, 0, 100, 50, true, false)
		end(ctx)
	}
	begin_frame(&ctx, Vec2{400, 50}, 1, 0)
	declare(&ctx)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Left})
	begin_frame(&ctx, Vec2{400, 50}, 1, 16)
	declare(&ctx)
	testing.expect(t, claim(&ctx, K1), "press grabs the box")
	testing.expect(t, .Left in ctx.mouse_down, "mouse_down records the button")
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Pointer_Left})
	begin_frame(&ctx, Vec2{400, 50}, 1, 32)
	declare(&ctx)
	testing.expect(t, ctx.mouse_down == {}, "pointer leave clears mouse_down")
	s := signal(&ctx, K1)
	testing.expect(t, s.released, "pointer leave releases the grab")
	testing.expect(t, !s.dragging, "grab is no longer active")
	_ = end_frame(&ctx)
}


@(test)
test_focus_janitor_and_tab :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KA :: 0xF0C50001
	KB :: 0xF0C50002
	declare_two :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
		fixed_box(ctx, KA, 0, 0, 50, 50, true, true)
		fixed_box(ctx, KB, 0, 0, 50, 50, true, true)
		end(ctx)
	}
	// f1: set focus to KA during build
	begin_frame(&ctx, Vec2{400, 50}, 1, 0)
	declare_two(&ctx)
	set_focus(&ctx, KA)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == KA)

	// f2: Tab -> KB (framework consumed at begin_frame)
	push_event(&ctx, Event{kind = .Key, code = .Tab})
	begin_frame(&ctx, Vec2{400, 50}, 1, 16)
	declare_two(&ctx)
	testing.expect(t, ctx.focus_id == KB, "tab moved pending focus to KB")
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == KB)

	// f3: KB vanishes -> janitor clears
	begin_frame(&ctx, Vec2{400, 50}, 1, 32)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
	fixed_box(&ctx, KA, 0, 0, 50, 50, true, true)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == 0, "vanished focus janitored to 0")
}

@(test)
test_key_tiers :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KF :: 0x1E700001
	declare_field :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
		fixed_box(ctx, KF, 0, 0, 100, 50, true, true)
		end(ctx)
	}
	begin_frame(&ctx, Vec2{400, 50}, 1, 0)
	declare_field(&ctx)
	set_focus(&ctx, KF)
	testing.expect(t, end_frame(&ctx) == .None)

	// Ctrl+S chord fires through focus; plain 's' chord gated (focus held)
	push_event(&ctx, Event{kind = .Key, code = .Unknown, base = 's', mods = Mods_Ctrl})
	begin_frame(&ctx, Vec2{400, 50}, 1, 16)
	declare_field(&ctx)
	testing.expect(t, ctx.focus_active_last, "focus active last frame")
	testing.expect(t, chord(&ctx, Chord_Spec{base = 's', mods = Mods_Ctrl}), "ctrl+s chord")
	// repeat excluded from chords
	push_event(&ctx, Event{kind = .Key, code = .Unknown, base = 's', mods = Mods_Ctrl, repeat = true})
	testing.expect(t, !chord(&ctx, Chord_Spec{base = 's', mods = Mods_Ctrl}), "repeat not a chord")
	// key_press focus-gated, repeat-draining
	testing.expect(t, key_press(&ctx, KF, .Unknown, 's', Mods_Ctrl), "focused key_press")
	testing.expect(t, !key_press(&ctx, 0xDEAD, .Unknown, 's', Mods_Ctrl), "unfocused key_press false")
	// text_take
	push_event(&ctx, Event{kind = .Text, text = "x"})
	txt, ok := text_take(&ctx, KF)
	testing.expect(t, ok && txt == "x")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_stall_preserves_discrete_events :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KS :: 0x57A11001
	declare_one :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
		fixed_box(ctx, KS, 0, 0, 100, 50, true, true)
		end(ctx)
	}
	begin_frame(&ctx, Vec2{400, 50}, 1, 0)
	declare_one(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// simulate GPU stall: events queued, NO begin_frame runs for a while;
	// moves coalesce, discrete press/release/key/text survive in order.
	push_event(&ctx, Event{kind = .Move, pos = Vec2{5, 5}})
	push_event(&ctx, Event{kind = .Move, pos = Vec2{9, 9}})
	push_event(&ctx, Event{kind = .Press, pos = Vec2{9, 9}, button = .Left})
	push_event(&ctx, Event{kind = .Text, text = "hi"})
	push_event(&ctx, Event{kind = .Key, code = .Escape})
	push_event(&ctx, Event{kind = .Release, pos = Vec2{9, 9}, button = .Left})
	moves := 0
	for ev in ctx.events { if ev.kind == .Move { moves += 1 } }
	testing.expect(t, moves == 1, "moves coalesced to latest")

	// first begin_frame after stall: press resolves, all discrete present
	begin_frame(&ctx, Vec2{400, 50}, 1, 100)
	declare_one(&ctx)
	testing.expect(t, claim(&ctx, KS), "queued press still claims after stall")
	testing.expect(t, key_take(&ctx, .Escape, 0, 0), "queued escape preserved")
	txt, ok := text_take(&ctx, 0)
	testing.expect(t, ok && txt == "hi", "queued text preserved")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_ix_forget_if_unqueried :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KX :: 0x1C000001
	begin_frame(&ctx, Vec2{100, 100}, 1, 0)
	st := ix_get(&ctx, KX)
	st.seq = 42
	testing.expect(t, end_frame(&ctx) == .None)
	// frame 2: not queried -> forgotten at next begin (frame 3 sweep uses
	// touched=frame1, dropped when frame_no-1 > touched)
	begin_frame(&ctx, Vec2{100, 100}, 1, 16)
	testing.expect(t, end_frame(&ctx) == .None)
	begin_frame(&ctx, Vec2{100, 100}, 1, 32)
	found := false
	for e in ctx.ix { if e.key == KX { found = true } }
	testing.expect(t, !found, "unqueried ix state forgotten")
	testing.expect(t, end_frame(&ctx) == .None)
	// re-query reborn fresh
	begin_frame(&ctx, Vec2{100, 100}, 1, 48)
	st2 := ix_get(&ctx, KX)
	testing.expect(t, st2.seq == 0, "reborn fresh")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_focus_restore_conditional :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	owner: u64 = 0x0B0B0B0B
	other: u64 = 0x0C0C0C0C
	target: u64 = 0x0D0D0D0D
	declare_all :: proc(ctx: ^Context, owner, other, target: u64) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(50)})
		fixed_box(ctx, owner, 0, 0, 50, 50, true, true)
		fixed_box(ctx, other, 0, 0, 50, 50, true, true)
		fixed_box(ctx, target, 0, 0, 50, 50, true, true)
		end(ctx)
	}
	declare_all(&ctx, owner, other, target)
	begin_frame(&ctx, Vec2{400, 50}, 1, 0)
	declare_all(&ctx, owner, other, target)
	set_focus(&ctx, owner)
	testing.expect(t, end_frame(&ctx) == .None)

	begin_frame(&ctx, Vec2{400, 50}, 1, 16)
	declare_all(&ctx, owner, other, target)
	saved := focus_remember(&ctx)
	testing.expect(t, saved == owner)
	// deliberate navigation away: focus moves to other -> restore must NOT override
	set_focus(&ctx, other)
	testing.expect(t, !focus_restore(&ctx, owner, saved), "deliberate navigation wins")
	// focus back on owner -> restore works
	set_focus(&ctx, owner)
	testing.expect(t, focus_restore(&ctx, owner, target), "restore to declared target")
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == target)
}

@(test)
test_label_real_text_measure :: proc(t: ^testing.T) {
	// label() now measures through the real backend when attached.
	// (Full backend test lives in odin/text; here we verify the wiring:
	// with text_cache set, a label's solved size is non-zero and stable.)
	ctx := test_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 100}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	label(&ctx, "Hello", Options{key = 0x1ABE1001})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	r := root_rect(&ctx)
	testing.expect(t, r.w > 0 && r.h > 0, "label solved to positive size")
	// extras stream carries the text (node.extra_idx wired)
	tt := cur_tree(&ctx)
	found := false
	for ei in 0..<len(tt.extras) {
		e := &tt.extras[ei]
		if e.kind == .Text && extra_text(tt, &e.data.(Text_Extra)) == "Hello" { found = true }
	}
	testing.expect(t, found, "Text_Extra in extras stream")
}

@(test)
test_unclosed_containers_recover_typed :: proc(t: ^testing.T) {
	// regression (fuzz seed 3): under-pop must return .Unbalanced and
	// force-close, never trap (asserts never compile out in this dialect)
	ctx := test_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{width = sizing_fixed(100), height = sizing_fixed(50)})
	// no end(): early-return-mid-build shape
	err := end_frame(&ctx)
	testing.expect(t, err == .Unbalanced, "under-pop surfaces typed error")
	testing.expect(t, len(ctx.open) == 0, "force-closed")
}

@(test)
test_claimant_supersede_same_pass :: proc(t: ^testing.T) {
	// regression (fuzz seed 153): press->release->press in one stall
	// batch; the second grab must survive housekeeping
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K1 :: u64(0x5EED153001)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{key = K1, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, focusable = true})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// stall batch: press, release, press again at same spot
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	push_event(&ctx, Event{kind = .Release, pos = Vec2{10, 10}, button = .Left})
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{key = K1, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, focusable = true})
	end(&ctx)
	testing.expect(t, claim(&ctx, K1), "second press is the claimant")
	testing.expect(t, end_frame(&ctx) == .None)
	// claimant identity must survive housekeeping (new grab, seq != release)
	testing.expect(t, ctx.grab_active, "grab still active after housekeeping")
	testing.expect(t, ctx.claimant_key == K1 && ctx.claimant_seq != 0, "claimant identity intact")
}

@(test)
test_float_hit_escapes_local_and_clips_to_bound :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	ANCH :: u64(0xF10A7A1)
	FLOAT :: u64(0xF10A7A2)
	declare_local :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		row(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(50), clip = .Local})
		box(ctx, Options{key = ANCH, width = sizing_fixed(40), height = sizing_fixed(20)})
		box(ctx, Options{
			key = FLOAT, width = sizing_fixed(140), height = sizing_fixed(60),
			clickable = true,
			float = Float_Spec{anchor = ANCH, at = .Below},
		})
		end(ctx)
		end(ctx)
	}
	// first frame solves geometry
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	declare_local(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// click at (110, 60): inside the float (0..140 x 20..80), outside the
	// Local box (0..100 x 0..50)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{110, 60}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	declare_local(&ctx)
	testing.expect(t, claim(&ctx, FLOAT), "float outside Local clip receives clicks")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{110, 60}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 32)
	declare_local(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	// Bound ancestor: float is visible/clickable outside Local but clipped
	// to the Bound box (100 wide)
	declare_bound :: proc(ctx: ^Context) {
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		row(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(100), clip = .Bound, radius = 8})
		row(ctx, Options{width = sizing_fixed(80), height = sizing_fixed(40), clip = .Local})
		box(ctx, Options{key = ANCH, width = sizing_fixed(40), height = sizing_fixed(20)})
		end(ctx)
		box(ctx, Options{
			key = FLOAT, width = sizing_fixed(140), height = sizing_fixed(60),
			clickable = true,
			float = Float_Spec{anchor = ANCH, at = .Below},
		})
		end(ctx)
		end(ctx)
	}
	begin_frame(&ctx, Vec2{400, 200}, 1, 48)
	declare_bound(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Press, pos = Vec2{130, 60}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 64)
	declare_bound(&ctx)
	testing.expect(t, !claim(&ctx, FLOAT), "float clipped by Bound ancestor rejects outside click")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{130, 60}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 80)
	declare_bound(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Press, pos = Vec2{50, 60}, button = .Left})
	begin_frame(&ctx, Vec2{400, 200}, 1, 96)
	declare_bound(&ctx)
	testing.expect(t, claim(&ctx, FLOAT), "float inside Bound ancestor receives click outside Local")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_path_point_in_polygon_hit :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KP :: u64(0x9A7A0001)
	declare :: proc(ctx: ^Context, kp: u64, pts: []Vec2, rule: r.Path_Fill_Rule) {
		begin_frame(ctx, Vec2{400, 300}, 1, 0)
		overlay(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
		path(ctx, Options{key = kp, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true},
			pts, r.srgb8(255, 255, 255, 255), stroke_none(), rule)
		end(ctx)
	}
	tri := []Vec2{{0, 0}, {100, 0}, {50, 100}}
	declare(&ctx, KP, tri, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)

	// inside triangle
	push_event(&ctx, Event{kind = .Press, pos = Vec2{50, 20}, button = .Left})
	declare(&ctx, KP, tri, .Nonzero)
	testing.expect(t, claim(&ctx, KP), "point inside triangle claims")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{50, 20}, button = .Left})
	declare(&ctx, KP, tri, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)

	// inside bounding rect but outside triangle (90,90) misses
	push_event(&ctx, Event{kind = .Press, pos = Vec2{90, 90}, button = .Left})
	declare(&ctx, KP, tri, .Nonzero)
	testing.expect(t, !claim(&ctx, KP), "bounding-box corner outside polygon misses")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{90, 90}, button = .Left})
	declare(&ctx, KP, tri, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_path_concave_and_even_odd_hole_hit :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KP :: u64(0x9A7A0002)
	declare :: proc(ctx: ^Context, kp: u64, pts: []Vec2, rule: r.Path_Fill_Rule) {
		begin_frame(ctx, Vec2{400, 300}, 1, 0)
		overlay(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
		path(ctx, Options{key = kp, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true},
			pts, r.srgb8(255, 255, 255, 255), stroke_none(), rule)
		end(ctx)
	}
	lshape := []Vec2{{0, 0}, {100, 0}, {100, 40}, {40, 40}, {40, 100}, {0, 100}}
	declare(&ctx, KP, lshape, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 90}, button = .Left})
	declare(&ctx, KP, lshape, .Nonzero)
	testing.expect(t, claim(&ctx, KP), "concave polygon inside arm claims")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{10, 90}, button = .Left})
	declare(&ctx, KP, lshape, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{80, 80}, button = .Left})
	declare(&ctx, KP, lshape, .Nonzero)
	testing.expect(t, !claim(&ctx, KP), "concave notch miss")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{80, 80}, button = .Left})
	declare(&ctx, KP, lshape, .Nonzero)
	testing.expect(t, end_frame(&ctx) == .None)

	// Even_Odd square with hole: two closed loops, each repeating its
	// start point (the flatten_path Close convention; the return bridges
	// between loops cancel under even-odd).
	hole := []Vec2{
		{0, 0}, {100, 0}, {100, 100}, {0, 100}, {0, 0},
		{30, 30}, {70, 30}, {70, 70}, {30, 70}, {30, 30},
	}
	push_event(&ctx, Event{kind = .Press, pos = Vec2{50, 50}, button = .Left})
	declare(&ctx, KP, hole, .Even_Odd)
	testing.expect(t, !claim(&ctx, KP), "Even_Odd hole misses")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{50, 50}, button = .Left})
	declare(&ctx, KP, hole, .Even_Odd)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 50}, button = .Left})
	declare(&ctx, KP, hole, .Even_Odd)
	testing.expect(t, claim(&ctx, KP), "Even_Odd ring outside hole claims")
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{10, 50}, button = .Left})
	declare(&ctx, KP, hole, .Even_Odd)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_path_pass_never_claims_or_shadows :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	KL :: u64(0x9A7A0003)
	KP :: u64(0x9A7A0004)
	declare :: proc(ctx: ^Context, kl, kp: u64) {
		begin_frame(ctx, Vec2{400, 300}, 1, 0)
		overlay(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
		box(ctx, Options{key = kl, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true})
		pts := []Vec2{{0, 0}, {100, 0}, {100, 100}, {0, 100}}
		path(ctx, Options{key = kp, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true, hit = .Pass},
			pts, r.srgb8(255, 0, 0, 255), stroke_none(), .Nonzero)
		end(ctx)
	}
	declare(&ctx, KL, KP)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{50, 50}, button = .Left})
	declare(&ctx, KL, KP)
	testing.expect(t, claim(&ctx, KL), "Pass path never claims or shadows lower node")
	testing.expect(t, !claim(&ctx, KP))
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_inert_scope_channels_and_nesting :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_BG :: u64(0x1AE27001)
	K_FG :: u64(0x1AE27002)

	// 1. Channel masking + nesting + re-enable
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	testing.expect(t, scope_inert(&ctx) == {}, "default inert scope empty")
	push_inert(&ctx, true)
	testing.expect(t, scope_inert(&ctx) == INPUT_ALL, "default push_inert sets INPUT_ALL")
	push_inert(&ctx, false, {.Wheel})
	testing.expect(t, scope_inert(&ctx) == Input_Channels{.Pointer, .Keyboard}, "selective re-enable clears only Wheel")
	push_inert(&ctx, false)
	testing.expect(t, scope_inert(&ctx) == {}, "push_inert(false) clears all")
	pop_inert(&ctx)
	testing.expect(t, scope_inert(&ctx) == Input_Channels{.Pointer, .Keyboard}, "pop restores previous mask")
	pop_inert(&ctx)
	testing.expect(t, scope_inert(&ctx) == INPUT_ALL, "pop restores INPUT_ALL")
	pop_inert(&ctx)
	testing.expect(t, scope_inert(&ctx) == {}, "pop restores empty")

	// Establish two focusable boxes: K_BG (inert when flag set), K_FG (active)
	build :: proc(ctx: ^Context, now: i64, bg_inert: Input_Channels) -> (bg_sig: Signal, bg_esc: bool, bg_chord: bool, fg_esc: bool) {
		begin_frame(ctx, Vec2{400, 200}, 1, now)
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		push_inert(ctx, true, bg_inert)
		box(ctx, Options{key = K_BG, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, focusable = true})
		bg_sig = signal(ctx, K_BG)
		bg_esc = key_take(ctx, .Escape, 0, 0)
		bg_chord = chord(ctx, Chord_Spec{base = 'k', mods = Mods_Ctrl})
		pop_inert(ctx)
		box(ctx, Options{key = K_FG, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, focusable = true})
		fg_esc = key_take(ctx, .Escape, 0, 0)
		end(ctx)
		_ = end_frame(ctx)
		return
	}
	_ = end_frame(&ctx)

	// Frame 1: establish layout and focus K_BG
	_, _, _, _ = build(&ctx, 16, {})
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left})
	push_event(&ctx, Event{kind = .Release, pos = {20, 20}, button = .Left})
	bg_sig, _, _, _ := build(&ctx, 32, {})
	testing.expect(t, bg_sig.left_clicked, "K_BG clicked when active")
	testing.expect(t, ctx.focus_id_prev == K_BG, "K_BG focused")

	// Frame 2: K_BG becomes inert (INPUT_ALL) -> Escape skips K_BG and reaches K_FG;
	// Ctrl+K suppressed; focus_id preserved on K_BG while inert, not cleared
	push_event(&ctx, Event{kind = .Key, code = .Escape})
	push_event(&ctx, Event{kind = .Key, base = 'k', mods = Mods_Ctrl})
	push_event(&ctx, Event{kind = .Move, pos = {20, 20}})
	bg_sig2, bg_esc, bg_chord, fg_esc := build(&ctx, 48, INPUT_ALL)
	testing.expect(t, !bg_sig2.hovering, "pointer-inert suppresses hover")
	testing.expect(t, !bg_esc, "keyboard-inert suppresses key_take")
	testing.expect(t, !bg_chord, "keyboard-inert suppresses chord")
	testing.expect(t, fg_esc, "Escape falls through to non-inert K_FG")
	testing.expect(t, ctx.focus_id_prev == K_BG, "temporary inertness preserves focus_id")
	testing.expect(t, !ctx.focus_active_last, "inert focused node does not count as active focus")

	// Frame 3: Tab skips K_BG (Inert_Keyboard) and lands on K_FG
	push_event(&ctx, Event{kind = .Key, code = .Tab})
	_, _, _, _ = build(&ctx, 64, INPUT_ALL)
	testing.expect(t, ctx.focus_id_prev == K_FG, "Tab skips keyboard-inert K_BG")

	// Frame 4: selective .Keyboard only still allows pointer hover on K_BG
	push_event(&ctx, Event{kind = .Move, pos = {20, 20}})
	bg_sig3, _, _, _ := build(&ctx, 80, {.Keyboard})
	testing.expect(t, bg_sig3.hovering, "keyboard-only inert still allows pointer hover")
}

@(test)
test_box_hits_clip_occlusion_and_inert :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_DROP :: u64(0xB0C1001)
	K_COVER :: u64(0xB0C1002)
	K_CLIP :: u64(0xB0C1003)

	build :: proc(ctx: ^Context, now: i64, with_cover: bool, drop_inert: bool) {
		begin_frame(ctx, Vec2{400, 200}, 1, now)
		column(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		column(ctx, Options{key = K_CLIP, width = sizing_fixed(100), height = sizing_fixed(60), clip = .Local})
		push_inert(ctx, drop_inert, {.Pointer})
		box(ctx, Options{key = K_DROP, width = sizing_fixed(200), height = sizing_fixed(60)})
		pop_inert(ctx)
		end(ctx)
		if with_cover {
			box(ctx, Options{
				key = K_COVER, width = sizing_fixed(60), height = sizing_fixed(60),
				clickable = true, hit = .Stop, z = 200,
				float = Float_Spec{anchor = K_CLIP, at = .TopLeft},
			})
		}
		end(ctx)
		_ = end_frame(ctx)
	}

	build(&ctx, 0, false, false)
	testing.expect(t, box_hits(&ctx, K_DROP, {50, 30}), "inside drop box and clip hits")
	testing.expect(t, !box_hits(&ctx, K_DROP, {150, 30}), "outside ancestor Local clip misses")
	testing.expect(t, !box_hits(&ctx, K_DROP, {50, 90}), "outside drop box misses")

	// Higher-z Stop overlay occludes the covered left half [0..60)
	build(&ctx, 16, true, false)
	testing.expect(t, !box_hits(&ctx, K_DROP, {30, 30}), "occluded region rejected by box_hits")
	testing.expect(t, box_hits(&ctx, K_DROP, {80, 30}), "uncovered region still hits")

	// Pointer-inert drop box is rejected
	build(&ctx, 32, false, true)
	testing.expect(t, !box_hits(&ctx, K_DROP, {50, 30}), "pointer-inert box rejected by box_hits")

	// subtree_hits includes clickable children of the container while
	// box_hits stays surface-only; external overlays still occlude both.
	K_CHILD :: u64(0xB0C1004)
	build_sub :: proc(ctx: ^Context, now: i64, with_overlay: bool) {
		begin_frame(ctx, Vec2{400, 200}, 1, now)
		column(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		column(ctx, Options{key = K_DROP, width = sizing_fixed(200), height = sizing_fixed(80)})
		box(ctx, Options{key = K_CHILD, width = sizing_fixed(80), height = sizing_fixed(30), clickable = true})
		end(ctx)
		if with_overlay {
			box(ctx, Options{
				key = K_COVER, width = sizing_fixed(40), height = sizing_fixed(30),
				clickable = true, hit = .Stop, z = 200,
				float = Float_Spec{anchor = K_DROP, at = .TopLeft},
			})
		}
		end(ctx)
		_ = end_frame(ctx)
	}
	build_sub(&ctx, 48, false)
	testing.expect(t, !box_hits(&ctx, K_DROP, {20, 15}), "box_hits excludes clickable child")
	testing.expect(t, subtree_hits(&ctx, K_DROP, {20, 15}), "subtree_hits includes clickable child")
	testing.expect(t, box_hits(&ctx, K_DROP, {120, 50}) && subtree_hits(&ctx, K_DROP, {120, 50}), "exposed region hits both")
	build_sub(&ctx, 64, true)
	testing.expect(t, !subtree_hits(&ctx, K_DROP, {20, 15}), "external floating overlay still occludes subtree_hits")
	testing.expect(t, subtree_hits(&ctx, K_DROP, {60, 15}), "uncovered part of clickable child still hits subtree_hits")
}

@(test)
test_arbitrary_rect_hit_helpers :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_CLIP :: u64(0x2EC7001)
	K_BOX :: u64(0x2EC7002)
	K_CHILD :: u64(0x2EC7003)
	K_OVER :: u64(0x2EC7004)

	// K_CLIP at (20, 10) size (120, 80) with Local clip; K_BOX inside it
	// at (20, 10) size (200, 80) with clickable K_CHILD at local (0..50, 0..30).
	// Optional floating overlay K_OVER (z=200) covers window (20..45, 10..40).
	build :: proc(ctx: ^Context, now: i64, with_overlay: bool) {
		begin_frame(ctx, Vec2{400, 200}, 1, now)
		column(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200), pad = {20, 10, 0, 0}})
		column(ctx, Options{key = K_CLIP, width = sizing_fixed(120), height = sizing_fixed(80), clip = .Local})
		column(ctx, Options{key = K_BOX, width = sizing_fixed(200), height = sizing_fixed(80)})
		box(ctx, Options{key = K_CHILD, width = sizing_fixed(50), height = sizing_fixed(30), clickable = true})
		end(ctx)
		end(ctx)
		if with_overlay {
			box(ctx, Options{
				key = K_OVER, width = sizing_fixed(25), height = sizing_fixed(30),
				clickable = true, hit = .Stop, z = 200,
				float = Float_Spec{anchor = K_BOX, at = .TopLeft},
			})
		}
		end(ctx)
		_ = end_frame(ctx)
	}

	local_r := Rect{0, 0, 180, 60} // extends past K_CLIP (120px wide)
	win_r := Rect{20, 10, 100, 60}

	build(&ctx, 0, false)
	// Box-local without occlusion: respects clip by default, bypasses clip when clip=false
	testing.expect(t, box_rect_contains(&ctx, K_BOX, local_r, {30, 20}), "box_rect_contains hits inside box & clip")
	testing.expect(t, !box_rect_contains(&ctx, K_BOX, local_r, {160, 20}), "box_rect_contains respects ancestor clip")
	testing.expect(t, box_rect_contains(&ctx, K_BOX, local_r, {160, 20}, clip = false), "box_rect_contains(clip=false) ignores clip")

	// Box-local with occlusion: surface excludes clickable child; subtree includes it
	testing.expect(t, !box_rect_hits(&ctx, K_BOX, local_r, {30, 20}), "box_rect_hits occluded by clickable child")
	testing.expect(t, subtree_rect_hits(&ctx, K_BOX, local_r, {30, 20}), "subtree_rect_hits includes clickable child")
	testing.expect(t, box_rect_hits(&ctx, K_BOX, local_r, {90, 20}), "box_rect_hits hits exposed portion")
	testing.expect(t, !subtree_rect_hits(&ctx, K_BOX, local_r, {160, 20}), "subtree_rect_hits respects clip")

	// With floating overlay (z=200) over (20..45, 10..40):
	build(&ctx, 16, true)
	// No-occlusion variants still hit
	testing.expect(t, box_rect_contains(&ctx, K_BOX, local_r, {30, 20}), "box_rect_contains ignores overlay occlusion")
	testing.expect(t, point_in_rect({30, 20}, win_r), "point_in_rect ignores overlay occlusion")
	// Occlusion-aware variants reject under overlay and hit outside overlay
	testing.expect(t, !subtree_rect_hits(&ctx, K_BOX, local_r, {30, 20}), "subtree_rect_hits occluded by floating overlay")
	testing.expect(t, subtree_rect_hits(&ctx, K_BOX, local_r, {60, 20}), "subtree_rect_hits hits uncovered child")
	testing.expect(t, !rect_hits(&ctx, win_r, {30, 20}), "rect_hits(z=0) occluded by z=200 overlay")
	testing.expect(t, rect_hits(&ctx, win_r, {60, 20}), "rect_hits hits uncovered window rect")
	testing.expect(t, rect_hits(&ctx, win_r, {30, 20}, z = 200), "rect_hits(z=200) not occluded by equal-z overlay")
}

@(test)
test_signal_drag_started_one_shot_and_wake :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_DRAG :: u64(0xD2A6001)

	frame :: proc(ctx: ^Context, now: i64) -> Signal {
		begin_frame(ctx, Vec2{300, 100}, 1, now)
		row(ctx, Options{width = sizing_fixed(300), height = sizing_fixed(100)})
		box(ctx, Options{key = K_DRAG, width = sizing_fixed(80), height = sizing_fixed(40), clickable = true})
		end(ctx)
		sig := signal(ctx, K_DRAG)
		_ = end_frame(ctx)
		return sig
	}

	_ = frame(&ctx, 0)
	// Press inside K_DRAG -> not dragging yet
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left})
	s1 := frame(&ctx, 16)
	testing.expect(t, !s1.dragging && !s1.drag_started, "press alone does not start drag")

	// Small move within 4px slop -> still not dragging
	push_event(&ctx, Event{kind = .Move, pos = {22, 20}})
	s2 := frame(&ctx, 32)
	testing.expect(t, !s2.dragging && !s2.drag_started, "move within slop does not start drag")

	// Move past 4px slop -> drag_started fires once and wakes next frame
	push_event(&ctx, Event{kind = .Move, pos = {30, 20}})
	s3 := frame(&ctx, 48)
	testing.expect(t, s3.dragging && s3.drag_started, "crossing slop fires drag_started")
	testing.expect(t, ctx.wake_at_ms == 48, "drag_started schedules wake_next_frame")

	// Continued move -> dragging stays true, drag_started is false
	push_event(&ctx, Event{kind = .Move, pos = {45, 20}})
	s4 := frame(&ctx, 64)
	testing.expect(t, s4.dragging && !s4.drag_started, "drag_started is one-shot")
}

@(test)
test_wake_next_frame_discrete_actions :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_BTN :: u64(0x7A4E0001)
	K_FOC :: u64(0x7A4E0002)
	K_POP :: u64(0x7A4E0003)

	build_scene :: proc(ctx: ^Context, now: i64, query_btn := true, query_pop := false) -> Signal {
		begin_frame(ctx, Vec2{400, 200}, 1, now)
		row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		box(ctx, Options{key = K_BTN, width = sizing_fixed(60), height = sizing_fixed(40), clickable = true})
		box(ctx, Options{key = K_FOC, width = sizing_fixed(60), height = sizing_fixed(40), clickable = true, focusable = true})
		box(ctx, Options{key = K_POP, width = sizing_fixed(60), height = sizing_fixed(40), clickable = true})
		end(ctx)
		sig: Signal
		if query_btn { sig = signal(ctx, K_BTN) }
		if query_pop { _ = press_outside(ctx, K_POP) }
		return sig
	}

	// seed previous-frame geometry
	_ = build_scene(&ctx, 10)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "idle frame does not wake")

	// hover / move must NOT wake
	push_event(&ctx, Event{kind = .Move, pos = Vec2{20, 20}})
	sig := build_scene(&ctx, 20)
	testing.expect(t, sig.hovering)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "pointer move/hover does not wake")

	// bare left press on non-focusable box must NOT wake
	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Left})
	_ = build_scene(&ctx, 30)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "bare left press on non-focusable box does not wake")

	// left release -> left_clicked wakes next frame
	push_event(&ctx, Event{kind = .Release, pos = Vec2{20, 20}, button = .Left})
	sig = build_scene(&ctx, 40)
	testing.expect(t, sig.left_clicked)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 40, "left_clicked schedules wake_next_frame")

	// follow-up settle frame returns to idle (-1)
	_ = build_scene(&ctx, 56)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "settle frame returns to blocking idle")

	// middle click wakes
	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Middle})
	_ = build_scene(&ctx, 70)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{20, 20}, button = .Middle})
	sig = build_scene(&ctx, 80)
	testing.expect(t, sig.middle_clicked)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 80, "middle_clicked schedules wake_next_frame")

	// right press wakes immediately
	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Right})
	sig = build_scene(&ctx, 90)
	testing.expect(t, sig.right_pressed)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 90, "right_pressed schedules wake_next_frame")
	push_event(&ctx, Event{kind = .Release, pos = Vec2{20, 20}, button = .Right})
	_ = build_scene(&ctx, 100)
	testing.expect(t, end_frame(&ctx) == .None)

	// drag start wakes once; continued drag move does NOT wake; drag release wakes once
	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Left})
	_ = build_scene(&ctx, 110)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{40, 20}})
	sig = build_scene(&ctx, 120)
	testing.expect(t, sig.dragging && sig.drag_started)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 120, "drag_started schedules wake_next_frame")
	push_event(&ctx, Event{kind = .Move, pos = Vec2{55, 20}})
	sig = build_scene(&ctx, 125)
	testing.expect(t, sig.dragging && !sig.drag_started)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "active drag move does not wake")
	push_event(&ctx, Event{kind = .Release, pos = Vec2{55, 20}, button = .Left})
	sig = build_scene(&ctx, 130)
	testing.expect(t, sig.released && !sig.left_clicked)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 130, "drag release schedules wake_next_frame")

	// click on background or unqueried claimant must NOT wake
	push_event(&ctx, Event{kind = .Press, pos = Vec2{350, 150}, button = .Left})
	_ = build_scene(&ctx, 140)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{350, 150}, button = .Left})
	_ = build_scene(&ctx, 150)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "background click does not wake")

	push_event(&ctx, Event{kind = .Press, pos = Vec2{20, 20}, button = .Left})
	_ = build_scene(&ctx, 160, query_btn = false)
	testing.expect(t, end_frame(&ctx) == .None)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{20, 20}, button = .Left})
	_ = build_scene(&ctx, 170, query_btn = false)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == -1, "unqueried claimant click does not wake")

	// press_outside returning true wakes
	push_event(&ctx, Event{kind = .Press, pos = Vec2{350, 150}, button = .Left})
	_ = build_scene(&ctx, 180, query_btn = false, query_pop = true)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.wake_at_ms == 180, "press_outside true schedules wake_next_frame")
	push_event(&ctx, Event{kind = .Release, pos = Vec2{350, 150}, button = .Left})
	_ = build_scene(&ctx, 190, query_btn = false)
	testing.expect(t, end_frame(&ctx) == .None)

	// key_peek does NOT wake; key_take, chord, text_take, wheel_take wake
	push_event(&ctx, Event{kind = .Key, code = .Escape})
	_ = build_scene(&ctx, 200, query_btn = false)
	testing.expect(t, key_peek(&ctx, .Escape, 0, 0))
	testing.expect(t, ctx.wake_at_ms == -1, "key_peek does not wake")
	testing.expect(t, key_take(&ctx, .Escape, 0, 0))
	testing.expect(t, ctx.wake_at_ms == 200, "key_take schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Key, base = 'k', mods = Mods_Ctrl})
	_ = build_scene(&ctx, 210, query_btn = false)
	testing.expect(t, chord(&ctx, Chord_Spec{base = 'k', mods = Mods_Ctrl}))
	testing.expect(t, ctx.wake_at_ms == 210, "chord schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Text, text = "a"})
	_ = build_scene(&ctx, 220, query_btn = false)
	txt, ok := text_take(&ctx, 0)
	testing.expect(t, ok && txt == "a")
	testing.expect(t, ctx.wake_at_ms == 220, "text_take schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Wheel, pos = Vec2{20, 20}, delta = Vec2{0, 1}})
	_ = build_scene(&ctx, 230, query_btn = false)
	peek_w := wheel_peek(&ctx, K_BTN, 0, 0)
	testing.expect(t, peek_w.claimed && ctx.wake_at_ms == -1, "wheel_peek does not wake")
	take_w := wheel_take(&ctx, K_BTN, 0, 0)
	testing.expect(t, take_w.claimed && ctx.wake_at_ms == 230, "wheel_take schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)

	// focused key_press and Signal.activated wake
	_ = build_scene(&ctx, 240, query_btn = false)
	set_focus(&ctx, K_FOC)
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Key, code = .F2})
	_ = build_scene(&ctx, 250, query_btn = false)
	testing.expect(t, key_press(&ctx, K_FOC, .F2, 0, 0))
	testing.expect(t, ctx.wake_at_ms == 250, "key_press schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)

	push_event(&ctx, Event{kind = .Key, code = .Enter})
	_ = build_scene(&ctx, 260, query_btn = false)
	fsig := signal(&ctx, K_FOC)
	testing.expect(t, fsig.activated && ctx.wake_at_ms == 260, "Signal.activated schedules wake_next_frame")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_level_lift_sticky_paint_and_hit :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	HDR :: u64(0x5A1001)
	HDR_CHILD :: u64(0x5A1002)
	ROW :: u64(0x5A1003)

	build := proc(ctx: ^Context) {
		begin_frame(ctx, {200, 200}, 1, 0)
		column(ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
		// sticky header declared BEFORE row, overlapping same rect
		overlay(ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(255, 0, 0), sticky_top = 0, sticky_top_set = true, clickable = true})
		box(ctx, {key = HDR_CHILD, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(255, 100, 0), clickable = true})
		end(ctx)
		box(ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(0, 0, 255), clickable = true})
		end(ctx)
		_ = end_frame(ctx)
	}
	build(&ctx)
	tt := cur_tree(&ctx)
	hi := find_node_index(&ctx, HDR)
	hci := find_node_index(&ctx, HDR_CHILD)
	ri := find_node_index(&ctx, ROW)
	testing.expect(tst, node_flag(&tt.nodes[hi], .Level_Lift), "sticky header stamps Level_Lift")
	testing.expect(tst, node_flag(&tt.nodes[hci], .Level_Lift), "Level_Lift propagates to subtree")
	testing.expect(tst, !node_flag(&tt.nodes[ri], .Level_Lift), "regular row is not lifted")

	// sticky header must paint AFTER regular row in walk_order
	pos_h, pos_r := -1, -1
	for i in 0..<len(tt.nodes) {
		if ctx.walk_order[i] == hi { pos_h = i }
		if ctx.walk_order[i] == ri { pos_r = i }
	}
	testing.expect(tst, pos_h > pos_r, "sticky header paints after row")

	// hit priority: put row overlapping sticky header at (10,10)
	begin_frame(&ctx, {200, 200}, 1, 16)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	box(&ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), sticky_top = 0, sticky_top_set = true, clickable = true})
	box(&ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), clickable = true})
	end(&ctx)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left})
	begin_frame(&ctx, {200, 200}, 1, 32)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	box(&ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), sticky_top = 0, sticky_top_set = true, clickable = true})
	box(&ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), clickable = true})
	end(&ctx)
	testing.expect(tst, claim(&ctx, HDR), "lifted sticky header wins hit over later row")
	_ = end_frame(&ctx)
}

@(test)
test_level_lift_overlay_scrollbar_hit :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5A2001, width = sizing_fixed(200), height = sizing_fixed(200), axes = {.Y}}
	thumb_key := key_from(opts.key, "scroll_thumb_v")
	ROW :: u64(0x5A2002)

	frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
		begin_frame(ctx, {200, 200}, 1, 0)
		p := scroll_begin(ctx, opts, st)
		// Deeper clickable row spanning full width under the overlay thumb
		box(ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(1000), clickable = true})
		scrollbar_thumb(ctx, opts, st, true)
		scroll_end(ctx, opts, st, p)
		_ = end_frame(ctx)
	}
	frame(&ctx, &st, opts)
	frame(&ctx, &st, opts)

	tr, ok := last_rect(&ctx, thumb_key)
	testing.expect(tst, ok, "thumb rect exists")
	push_event(&ctx, Event{kind = .Press, pos = {tr.x + tr.w * 0.5, tr.y + tr.h * 0.5}, button = .Left})
	frame(&ctx, &st, opts)
	testing.expect(tst, claim(&ctx, thumb_key), "overlay scrollbar thumb wins click over deeper row")
}

@(test)
test_declared_focusable_skips_inert_keyboard :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	TGT :: u64(0x5A9001)
	OWN :: u64(0x5A9002)

	begin_frame(&ctx, {200, 200}, 1, 0)
	row(&ctx, {width = sizing_fixed(200), height = sizing_fixed(100)})
	push_inert(&ctx, true, {.Keyboard})
	box(&ctx, {key = TGT, width = sizing_fixed(50), height = sizing_fixed(20), focusable = true})
	pop_inert(&ctx)
	box(&ctx, {key = OWN, width = sizing_fixed(50), height = sizing_fixed(20), focusable = true})
	set_focus(&ctx, OWN)
	testing.expect(tst, !declared_focusable(&ctx, TGT), "inert-keyboard node must not be declared_focusable")
	testing.expect(tst, !focus_restore(&ctx, OWN, TGT), "focus_restore must reject inert-keyboard target")
	end(&ctx)
	_ = end_frame(&ctx)
}

@(test)
test_hit_test_respects_ancestor_paint_scale :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	CARD :: u64(0x5B1001)
	BTN :: u64(0x5B1002)

	// Card at (100, 100), width 200, height 100, visually scaled by 0.5 about TopLeft.
	// Child button is laid out at local (100, 40, 80x40) -> layout rect (200..280, 140..180).
	// Visually under paint_scale=0.5 about (100, 100), button is at (150..190, 120..140).
	frame :: proc(ctx: ^Context) -> bool {
		begin_frame(ctx, {400, 300}, 1, 0)
		absolute(ctx, {width = sizing_fixed(400), height = sizing_fixed(300)})
		column(ctx, {
			key = CARD, width = sizing_fixed(200), height = sizing_fixed(100),
			fixed_pos = {100, 100}, paint_scale = 0.5, squish_at = .TopLeft,
			clip = .Local, clickable = true, pad = {100, 40, 0, 0},
		})
		box(ctx, {key = BTN, width = sizing_fixed(80), height = sizing_fixed(40), clickable = true})
		end(ctx)
		end(ctx)
		h := hovered(ctx, BTN)
		_ = end_frame(ctx)
		return h
	}

	_ = frame(&ctx)
	// Pointer at visual center of scaled button (170, 130): must hover BTN!
	push_event(&ctx, Event{kind = .Move, pos = {170, 130}})
	testing.expect(tst, frame(&ctx), "pointer over visually paint-scaled button must hover it")

	// Pointer at unscaled layout center (240, 160): outside visually scaled card, must NOT hover BTN!
	push_event(&ctx, Event{kind = .Move, pos = {240, 160}})
	testing.expect(tst, !frame(&ctx), "pointer at unscaled layout rect outside visual scale must not hover")
}

@(test)
test_dialog_preserves_arrow_keys_from_tab_nav :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	DLG :: u64(0x5B2001)
	BTN :: u64(0x5B2002)

	build :: proc(ctx: ^Context) -> (down_ok, up_ok: bool) {
		begin_frame(ctx, {400, 300}, 1, 0)
		column(ctx, {width = sizing_fixed(400), height = sizing_fixed(300)})
		box(ctx, {key = BTN, width = sizing_fixed(80), height = sizing_fixed(30), focusable = true})
		column(ctx, {
			key = DLG, width = sizing_fixed(200), height = sizing_fixed(120),
			layer = .Modal, sem = Sem_Opts{role = .Dialog, label = "Picker", states = {.Modal}},
		})
		down_ok = key_take(ctx, .Down, 0, 0)
		up_ok = key_take(ctx, .Up, 0, 0)
		end(ctx)
		end(ctx)
		_ = end_frame(ctx)
		return
	}

	_, _ = build(&ctx)
	push_event(&ctx, Event{kind = .Key, code = .Down})
	d1, _ := build(&ctx)
	testing.expect(tst, d1, "Down arrow must reach open .Dialog via key_take, not be stolen by tab nav")

	push_event(&ctx, Event{kind = .Key, code = .Up})
	_, u1 := build(&ctx)
	testing.expect(tst, u1, "Up arrow must reach open .Dialog via key_take, not be stolen by tab nav")
}

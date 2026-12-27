package ui

import "core:testing"

@(private = "file")
mobile_declare_box :: proc(ctx: ^Context, key: u64) {
	row(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	box(ctx, Options{key = key, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true, focusable = true})
	end(ctx)
}

@(test)
test_mobile_wake_buckets_and_query_helpers :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0xBAC00001)

	frame_decl :: proc(ctx: ^Context, now: i64, declare: bool) {
		begin_frame(ctx, {400, 100}, 1, now)
		if declare { mobile_declare_box(ctx, K) }
		_ = end_frame(ctx)
	}
	frame_decl(&ctx, 0, true)
	frame_decl(&ctx, 16, true)
	begin_frame(&ctx, {400, 100}, 1, 32)
	mobile_declare_box(&ctx, K)
	set_focus(&ctx, K)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.focus_id_prev == K, "focus installed")

	// Bucket B: Back_Progress peeks without consuming or waking; Move never wakes.
	push_event(&ctx, Event{kind = .Back_Progress, back_progress = 0.42})
	begin_frame(&ctx, {400, 100}, 1, 48)
	p, active := back_progress(&ctx)
	testing.expect(t, active && p > 0.41 && p < 0.43, "progress should be 0.42")
	_, active2 := back_progress(&ctx)
	testing.expect(t, active2, "back_progress is non-consuming")
	mobile_declare_box(&ctx, K)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.wake_at_ms == -1, "Back_Progress never auto-wakes")

	push_event(&ctx, Event{kind = .Move, pos = {10, 10}})
	begin_frame(&ctx, {400, 100}, 1, 64)
	mobile_declare_box(&ctx, K)
	_ = signal(&ctx, K)
	_ = end_frame(&ctx)
	testing.expect(t, ctx.wake_at_ms == -1, "Move hover never auto-wakes")

	// Bucket A: back_take / back_cancelled consume and wake one settle frame.
	push_event(&ctx, Event{kind = .Back_Commit})
	begin_frame(&ctx, {400, 100}, 1, 80)
	testing.expect(t, back_take(&ctx), "commit taken")
	testing.expect(t, ctx.wake_at_ms == 80, "Back_Commit wakes")
	testing.expect(t, !back_take(&ctx), "commit consumed")
	mobile_declare_box(&ctx, K)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Back_Cancel})
	begin_frame(&ctx, {400, 100}, 1, 96)
	testing.expect(t, back_cancelled(&ctx), "cancel taken")
	testing.expect(t, ctx.wake_at_ms == 96, "Back_Cancel wakes")
	mobile_declare_box(&ctx, K)
	_ = end_frame(&ctx)

	// Ime_Action is focus-gated and wakes on consumption.
	push_event(&ctx, Event{kind = .Ime_Action, ime_action = .Done})
	begin_frame(&ctx, {400, 100}, 1, 112)
	testing.expect(t, ime_action_take(&ctx, K) == .Done, "ime action for focused key")
	testing.expect(t, ctx.wake_at_ms == 112, "Ime_Action wakes")
	mobile_declare_box(&ctx, K)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Ime_Action, ime_action = .Search})
	begin_frame(&ctx, {400, 100}, 1, 128)
	testing.expect(t, ime_action_take(&ctx, 0xDEAD) == .None, "unfocused key rejected")
	testing.expect(t, ime_action_take(&ctx, K) == .Search, "queued action remains available")
	_ = end_frame(&ctx)

	// consume_event bucket A positive for Pointer_Cancel.
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	begin_frame(&ctx, {400, 100}, 1, 144)
	found := false
	for i in 0..<len(ctx.events) {
		if ctx.events[i].kind == .Pointer_Cancel {
			consume_event(&ctx, &ctx.events[i])
			found = true
			break
		}
	}
	testing.expect(t, found && ctx.wake_at_ms == 144, "Pointer_Cancel consume wakes")
	_ = end_frame(&ctx)
}

@(test)
test_pointer_cancel_aborts_grab_without_click_and_wakes :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0xCA0C0001)

	frame :: proc(ctx: ^Context, now: i64) -> Signal {
		begin_frame(ctx, {400, 100}, 1, now)
		mobile_declare_box(ctx, K)
		s := signal(ctx, K)
		_ = end_frame(ctx)
		return s
	}
	_ = frame(&ctx, 0)
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left})
	_ = frame(&ctx, 16)
	testing.expect(t, claim(&ctx, K), "press grabbed")
	push_event(&ctx, Event{kind = .Move, pos = {40, 20}})
	s := frame(&ctx, 32)
	testing.expect(t, s.dragging, "drag active before cancel")

	push_event(&ctx, Event{kind = .Pointer_Cancel})
	begin_frame(&ctx, {400, 100}, 1, 48)
	mobile_declare_box(&ctx, K)
	s2 := signal(&ctx, K)
	testing.expect(t, ctx.wake_at_ms == 48, "cancel of active grab wakes")
	testing.expect(t, !claim(&ctx, K), "cancel clears claimant")
	testing.expect(t, ctx.mouse_down == {}, "cancel clears mouse_down")
	testing.expect(t, ctx.grab_active == false && !ctx.grab_dragged, "cancel clears grab/drag state")
	testing.expect(t, !s2.dragging && !s2.released && !s2.left_clicked && !s2.activated, "cancel fires no click/release/activated")
	_ = end_frame(&ctx)

	// A later release must not turn into a click.
	push_event(&ctx, Event{kind = .Release, pos = {20, 20}, button = .Left})
	s3 := frame(&ctx, 64)
	testing.expect(t, !s3.left_clicked && !s3.released, "release after cancel is inert")
}

@(test)
test_touch_slop_no_sticky_hover_and_hover_restore :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	KT :: u64(0x70C00001)
	KM :: u64(0x70C00002)

	frame_touch :: proc(ctx: ^Context, now: i64) -> Signal {
		begin_frame(ctx, {400, 100}, 1, now)
		mobile_declare_box(ctx, KT)
		s := signal(ctx, KT)
		_ = end_frame(ctx)
		return s
	}
	_ = frame_touch(&ctx, 0)
	// Touch slop: 6 px does not drag, 9 px does (8 dp at scale 1).
	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left, pointer_kind = .Touch})
	_ = frame_touch(&ctx, 16)
	push_event(&ctx, Event{kind = .Move, pos = {16, 10}, pointer_kind = .Touch})
	s1 := frame_touch(&ctx, 32)
	testing.expect(t, !s1.dragging, "6 px touch move stays inside 8 dp slop")
	push_event(&ctx, Event{kind = .Move, pos = {19, 10}, pointer_kind = .Touch})
	s2 := frame_touch(&ctx, 48)
	testing.expect(t, s2.dragging, "9 px touch move crosses 8 dp slop")
	push_event(&ctx, Event{kind = .Release, pos = {19, 10}, button = .Left, pointer_kind = .Touch})
	s3 := frame_touch(&ctx, 64)
	testing.expect(t, s3.released && !s3.left_clicked, "touch drag release does not click")
	testing.expect(t, !s3.hovering, "touch lift clears hover on release frame")
	s4 := frame_touch(&ctx, 80)
	testing.expect(t, !s4.hovering, "no sticky hover after touch lift")
	testing.expect(t, ctx.wake_at_ms == -1, "touch hover lift does not wake")

	// A mouse move restores hover.
	push_event(&ctx, Event{kind = .Move, pos = {10, 10}, pointer_kind = .Mouse})
	s5 := frame_touch(&ctx, 96)
	testing.expect(t, s5.hovering, "mouse move clears touch hover suppression")

	// Touch tap: press + release without slop still clicks, hover stays clear.
	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left, pointer_kind = .Touch})
	_ = frame_touch(&ctx, 112)
	push_event(&ctx, Event{kind = .Release, pos = {10, 10}, button = .Left, pointer_kind = .Touch})
	tap := frame_touch(&ctx, 128)
	testing.expect(t, tap.left_clicked, "tap inside slop clicks")
	testing.expect(t, !tap.hovering, "tap does not leave hover")
	_ = KM

	// Mouse slop remains 4 px.
	frame_mouse :: proc(ctx: ^Context, now: i64) -> Signal {
		begin_frame(ctx, {400, 100}, 1, now)
		mobile_declare_box(ctx, KT)
		s := signal(ctx, KT)
		_ = end_frame(ctx)
		return s
	}
	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left, pointer_kind = .Mouse})
	_ = frame_mouse(&ctx, 144)
	push_event(&ctx, Event{kind = .Move, pos = {14, 10}, pointer_kind = .Mouse})
	m := frame_mouse(&ctx, 160)
	testing.expect(t, m.dragging, "4 px mouse move crosses mouse slop")
}

@(test)
test_safe_insets_and_pointer_history_roundtrip :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	set_safe_insets(&ctx, Insets{top = 24, right = 2, bottom = 48, left = 4})
	got := safe_insets(&ctx)
	testing.expect(t, got.top == 24 && got.right == 2 && got.bottom == 48 && got.left == 4, "safe insets round-trip")

	hist := [2]Pointer_Sample{
		{pos = {1, 2}, pressure = 0.25, tilt_x = 0.1, tilt_y = -0.1, time_ns = 100},
		{pos = {3, 4}, pressure = 0.75, tilt_x = 0.2, tilt_y = -0.2, time_ns = 200},
	}
	push_event_with_history(&ctx, Event{kind = .Move, pos = {3, 4}, pointer_kind = .Pen, pointer_id = 7}, hist[:])
	testing.expect(t, len(ctx.events) == 1 && ctx.events[0].hist_len == 2, "history attached")
	h := event_history(&ctx, ctx.events[0])
	testing.expect(t, len(h) == 2 && h[1].pos.x == 3 && h[1].pressure == 0.75, "event_history round-trip")

	begin_frame(&ctx, {400, 100}, 1, 0)
	h2 := event_history(&ctx, ctx.events[0])
	testing.expect(t, len(h2) == 2, "history survives begin_frame until frame finish")
	_ = end_frame(&ctx)
	begin_frame(&ctx, {400, 100}, 1, 16)
	testing.expect(t, len(ctx.pointer_history) == 0, "history cleared once queued moves are gone")
	_ = end_frame(&ctx)
}

@(private = "file")
mobile_scroll_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts, now: i64) {
	begin_frame(ctx, {300, 300}, 1, now)
	panel := scroll_begin(ctx, opts, st)
	box(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(1000)})
	scrollbar_thumb(ctx, opts, st, true)
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_pointer_cancel_aborts_scroll_thumb_and_selection_drag :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	// Scroll thumb drag aborts cleanly.
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C0C001, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	mobile_scroll_frame(&ctx, &st, opts, 0)
	mobile_scroll_frame(&ctx, &st, opts, 16)
	push_event(&ctx, Event{kind = .Press, pos = {287, 8}, button = .Left})
	mobile_scroll_frame(&ctx, &st, opts, 32)
	push_event(&ctx, Event{kind = .Move, pos = {287, 20}})
	mobile_scroll_frame(&ctx, &st, opts, 48)
	push_event(&ctx, Event{kind = .Move, pos = {287, 40}})
	mobile_scroll_frame(&ctx, &st, opts, 64)
	testing.expect(t, st.drag_y_active, "thumb drag active before cancel")
	before := st.scroll_y
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	mobile_scroll_frame(&ctx, &st, opts, 80)
	testing.expect(t, !st.drag_y_active && !st.drag_x_active, "cancel clears thumb drag flags")
	testing.expect(t, st.scroll_y == before, "cancel does not move scroll position")

	// Selection-area drag aborts without publishing primary.
	AREA :: u64(0x5C0C101)
	LABEL :: u64(0x5C0C102)
	area_frame :: proc(ctx: ^Context, now: i64) {
		begin_frame(ctx, {480, 320}, 1, now)
		column(ctx, Options{width = sizing_fixed(480), height = sizing_fixed(320)})
		selection_area_begin(ctx, Options{key = AREA, width = sizing_fixed(400), height = sizing_fixed(60)})
		label(ctx, "hello world", Options{key = LABEL, font_size = 16})
		selection_area_end(ctx)
		end(ctx)
		_ = end_frame(ctx)
	}
	area_frame(&ctx, 0)
	area_frame(&ctx, 16)
	li := find_node_index(&ctx, LABEL)
	lr := cur_tree(&ctx).rects[li]
	push_event(&ctx, Event{kind = .Press, pos = {lr.x + 8, lr.y + lr.h * 0.5}, button = .Left})
	push_event(&ctx, Event{kind = .Move, pos = {lr.x + 80, lr.y + lr.h * 0.5}})
	area_frame(&ctx, 32)
	testing.expect(t, ctx.area.has_sel && ctx.area.sel.dragging, "selection drag active before cancel")
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	area_frame(&ctx, 48)
	testing.expect(t, !ctx.area.sel.dragging, "cancel stops selection drag")
	if _, ok := primary_get(&ctx); ok {
		testing.expect(t, false, "cancel must not publish primary")
	}
}

@(test)
test_pointer_cancel_wakes_without_active_grab :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0xBAC00002)
	begin_frame(&ctx, {400, 100}, 1, 0)
	mobile_declare_box(&ctx, K)
	_ = end_frame(&ctx)
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	begin_frame(&ctx, {400, 100}, 1, 16)
	mobile_declare_box(&ctx, K)
	testing.expect(t, ctx.wake_at_ms == 16, "Pointer_Cancel schedules one settle frame")
	_ = end_frame(&ctx)
}

package ui

import "core:testing"

@(private = "file")
mob_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

@(private = "file")
Mob_List_State :: struct {
	clicks: int,
}

@(private = "file")
mob_scroll_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts, ms: ^Mob_List_State, now: i64) {
	begin_frame(ctx, {300, 300}, 1, now)
	panel := scroll_begin(ctx, opts, st)
	child_key := key_from(opts.key, "mob_child")
	if signal(ctx, child_key).left_clicked { ms.clicks += 1 }
	box(ctx, Options{
		key = child_key, width = sizing_fixed(300), height = sizing_fixed(1000),
		bg = pack_srgb8(80, 120, 200, 255), clickable = true,
	})
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(private = "file")
mob_scroll_opts :: proc() -> Scroll_Opts {
	return Scroll_Opts{key = 0x5C000A1, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
}

@(private = "file")
mob_scroll_fling_setup :: proc(t: ^testing.T, ctx: ^Context, st: ^Scroll_State, ms: ^Mob_List_State) -> Scroll_Opts {
	opts := mob_scroll_opts()
	st.content_w = 300
	st.content_h = 1000
	mob_scroll_frame(ctx, st, opts, ms, 0)
	mob_scroll_frame(ctx, st, opts, ms, 16)
	push_event(ctx, Event{kind = .Press, pos = {50, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(ctx, st, opts, ms, 32)
	push_event(ctx, Event{kind = .Move, pos = {50, 88}, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(ctx, st, opts, ms, 48)
	push_event(ctx, Event{kind = .Move, pos = {50, 76}, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(ctx, st, opts, ms, 64)
	return opts
}

@(test)
test_scroll_touch_fling_decays_and_snaps_to_idle :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	ms: Mob_List_State
	opts := mob_scroll_fling_setup(t, &ctx, &st, &ms)
	push_event(&ctx, Event{kind = .Release, pos = {50, 76}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 80)
	testing.expect(t, st.vy < -120, "upward flick launches negative screen-y velocity")
	testing.expect(t, ctx.wake_at_ms == 80, "release with active fling wakes the next frame")
	before := st.scroll_y
	// Run until the exponential decay snaps to rest.
	settled_at: i64 = -1
	for i in 0..<240 {
		now := i64(96 + i * 16)
		mob_scroll_frame(&ctx, &st, opts, &ms, now)
		if i < 5 {
			testing.expect(t, st.scroll_y > before, "fling advances scroll in the natural touch direction")
		}
		if st.vx == 0 && st.vy == 0 && st.overscroll_x == 0 && st.overscroll_y == 0 && ctx.wake_at_ms == -1 {
			settled_at = now
			break
		}
	}
	testing.expect(t, settled_at >= 0, "fling snaps to rest and parks at 0% idle")
	testing.expect(t, mob_abs(st.vy) == 0 && mob_abs(st.vx) == 0, "velocities zero at rest")
}

@(test)
test_scroll_touch_resting_finger_launches_no_fling :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	ms: Mob_List_State
	opts := mob_scroll_fling_setup(t, &ctx, &st, &ms)
	// Finger sits still for >80 ms before lift: no accidental fling.
	mob_scroll_frame(&ctx, &st, opts, &ms, 96)
	mob_scroll_frame(&ctx, &st, opts, &ms, 144)
	push_event(&ctx, Event{kind = .Release, pos = {50, 76}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 192)
	testing.expect(t, st.vx == 0 && st.vy == 0, "resting finger produces zero fling velocity")
	testing.expect(t, ctx.wake_at_ms == -1, "resting lift parks immediately")
	before := st.scroll_y
	mob_scroll_frame(&ctx, &st, opts, &ms, 208)
	testing.expect(t, st.scroll_y == before, "no fling after resting lift")
}

@(test)
test_scroll_overscroll_resistance_and_spring_return :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	ms: Mob_List_State
	opts := mob_scroll_opts()
	st.content_w = 300
	st.content_h = 1000
	mob_scroll_frame(&ctx, &st, opts, &ms, 0)
	mob_scroll_frame(&ctx, &st, opts, &ms, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 32)
	push_event(&ctx, Event{kind = .Move, pos = {50, 260}, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 48)
	testing.expect(t, st.scroll_y == 0, "scroll stays clamped at the top bound")
	testing.expect(t, st.overscroll_y < 0, "dragging past the top creates negative overscroll")
	testing.expect(t, mob_abs(f32(st.overscroll_y)) < 0.35 * 200, "rubber-band resistance is below the raw displacement cap")
	testing.expect(t, mob_abs(f32(st.overscroll_y)) < 160, "resistance shrinks raw displacement")
	// Hold still past the 80 ms still window so release does not fling.
	mob_scroll_frame(&ctx, &st, opts, &ms, 96)
	mob_scroll_frame(&ctx, &st, opts, &ms, 160)
	push_event(&ctx, Event{kind = .Release, pos = {50, 260}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 224)
	testing.expect(t, st.vy == 0, "held overscroll release has no fling velocity")
	testing.expect(t, st.overscroll_y != 0, "overscroll persists into the spring return")
	settled := false
	for i in 0..<120 {
		now := i64(240 + i * 16)
		mob_scroll_frame(&ctx, &st, opts, &ms, now)
		if st.overscroll_y == 0 && st.vx == 0 && st.vy == 0 && ctx.wake_at_ms == -1 {
			settled = true
			break
		}
	}
	testing.expect(t, settled, "overscroll springs back to 0 and parks at 0% idle")
}

@(test)
test_scroll_tap_to_halt_stops_fling_and_suppresses_click :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	ms: Mob_List_State
	opts := mob_scroll_fling_setup(t, &ctx, &st, &ms)
	push_event(&ctx, Event{kind = .Release, pos = {50, 76}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 80)
	testing.expect(t, st.vy != 0, "fling active before tap")
	mob_scroll_frame(&ctx, &st, opts, &ms, 96)
	testing.expect(t, st.vy != 0, "fling still active mid-flight")
	halt_before := st.scroll_y
	push_event(&ctx, Event{kind = .Press, pos = {50, 80}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 112)
	testing.expect(t, st.vx == 0 && st.vy == 0, "tapping a flinging panel zeroes velocity")
	testing.expect(t, st.scroll_y == halt_before, "halted frame does not advance offset")
	testing.expect(t, st.halted_fling, "halt marks the panel")
	push_event(&ctx, Event{kind = .Release, pos = {50, 80}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 128)
	testing.expect(t, ms.clicks == 0, "stopping tap does not click the child")
	// The release edge settles one frame (Bucket A), then parks.
	mob_scroll_frame(&ctx, &st, opts, &ms, 144)
	testing.expect(t, ctx.wake_at_ms == -1, "halted fling parks at 0% idle")
}

@(private = "file")
Mob_LP_Frame_State :: struct {
	key:  u64,
	st:   ^Long_Press_State,
	fire: bool,
	sig:  Signal,
}

@(private = "file")
mob_lp_frame :: proc(ctx: ^Context, fs: ^Mob_LP_Frame_State, now: i64) {
	begin_frame(ctx, {300, 200}, 1, now)
	box(ctx, Options{
		key = fs.key, width = sizing_fixed(120), height = sizing_fixed(80),
		bg = pack_srgb8(60, 90, 120, 255), clickable = true,
	})
	fs.fire = long_press(ctx, fs.key, fs.st, 500)
	fs.sig = signal(ctx, fs.key)
	_ = end_frame(ctx)
}

@(test)
test_long_press_deadline_fire_and_click_suppression :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0x1A9F0001)
	lp: Long_Press_State
	fs := Mob_LP_Frame_State{key = K, st = &lp}
	mob_lp_frame(&ctx, &fs, 0)
	mob_lp_frame(&ctx, &fs, 16)
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 32)
	testing.expect(t, !fs.fire, "long press does not fire on press frame")
	testing.expect(t, ctx.wake_at_ms == 532, "schedules exact deadline wake (0 idle frames while waiting)")
	testing.expect(t, poll_timeout_ms(&ctx) == 500, "poll timeout lands on the deadline")
	// Deadline frame: fires once, Bucket A settle wake.
	mob_lp_frame(&ctx, &fs, 532)
	testing.expect(t, fs.fire, "fires at >= delay_ms")
	testing.expect(t, ctx.wake_at_ms == 532, "firing wakes one settle frame")
	testing.expect(t, ctx.grab_suppressed_click, "long press suppresses click on lift")
	mob_lp_frame(&ctx, &fs, 548)
	testing.expect(t, !fs.fire, "fires only once per press")
	push_event(&ctx, Event{kind = .Release, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 564)
	testing.expect(t, !fs.sig.left_clicked, "lift after long press does not also click")
}

@(test)
test_long_press_cancels_on_drag_release_cancel_and_focus_loss :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0x1A9F0002)
	// Drag past 8 dp slop cancels.
	lp: Long_Press_State
	fs := Mob_LP_Frame_State{key = K, st = &lp}
	mob_lp_frame(&ctx, &fs, 0)
	mob_lp_frame(&ctx, &fs, 16)
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 32)
	push_event(&ctx, Event{kind = .Move, pos = {29, 20}, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 48)
	testing.expect(t, !lp.pressed && !lp.fired, "8 dp drag cancels long press")
	mob_lp_frame(&ctx, &fs, 600)
	testing.expect(t, !fs.fire, "cancelled drag never fires at the old deadline")
	push_event(&ctx, Event{kind = .Release, pos = {29, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 616)

	// Early release cancels.
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 632)
	push_event(&ctx, Event{kind = .Release, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 664)
	testing.expect(t, !lp.pressed && !lp.fired, "early release cancels long press")
	mob_lp_frame(&ctx, &fs, 1200)
	testing.expect(t, !fs.fire, "early release never fires later")

	// Pointer cancel cancels.
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 1216)
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	mob_lp_frame(&ctx, &fs, 1232)
	testing.expect(t, !lp.pressed && !lp.fired, "Pointer_Cancel cancels long press")
	mob_lp_frame(&ctx, &fs, 1800)
	testing.expect(t, !fs.fire, "cancelled press never fires")

	// Focus loss cancels.
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_lp_frame(&ctx, &fs, 1816)
	push_event(&ctx, Event{kind = .Focus_Lost})
	mob_lp_frame(&ctx, &fs, 1832)
	testing.expect(t, !lp.pressed && !lp.fired, "Focus_Lost cancels long press")
}

@(private = "file")
Mob_Pinch_Frame_State :: struct {
	key: u64,
	st:  ^Pinch_Pan_State,
	res: Pinch_Pan_Result,
}

@(private = "file")
mob_pinch_frame :: proc(ctx: ^Context, ps: ^Mob_Pinch_Frame_State, now: i64) {
	begin_frame(ctx, {300, 200}, 1, now)
	box(ctx, Options{
		key = ps.key, width = sizing_fixed(300), height = sizing_fixed(200),
		bg = pack_srgb8(40, 60, 80, 255),
	})
	ps.res = pinch_pan(ctx, ps.key, ps.st)
	_ = end_frame(ctx)
}

@(test)
test_pinch_pan_math_buckets_and_single_pointer_restore :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0x919C0001)
	ps: Pinch_Pan_State
	fs := Mob_Pinch_Frame_State{key = K, st = &ps}
	mob_pinch_frame(&ctx, &fs, 0)
	mob_pinch_frame(&ctx, &fs, 16)
	// Second pointer down starts the gesture (Bucket A wake).
	push_event(&ctx, Event{kind = .Press, pos = {100, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_pinch_frame(&ctx, &fs, 32)
	testing.expect(t, !fs.res.active && !fs.res.started, "one pointer does not pinch")
	push_event(&ctx, Event{kind = .Press, pos = {200, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	mob_pinch_frame(&ctx, &fs, 48)
	testing.expect(t, fs.res.active && fs.res.started, "two pointers inside key start pinch/pan")
	testing.expect(t, ctx.wake_at_ms == 48, "start edge is Bucket A")
	testing.expect(t, mob_abs(f32(fs.res.centroid.x) - 150) < 0.01 && mob_abs(f32(fs.res.centroid.y) - 100) < 0.01, "initial centroid midpoint")

	// Move both pointers apart: Bucket B (no wake), scale_delta multiplicative.
	push_event(&ctx, Event{kind = .Move, pos = {80, 100}, pointer_kind = .Touch, pointer_id = 1})
	push_event(&ctx, Event{kind = .Move, pos = {220, 100}, pointer_kind = .Touch, pointer_id = 2})
	mob_pinch_frame(&ctx, &fs, 64)
	testing.expect(t, fs.res.active && !fs.res.started && !fs.res.ended, "moving keeps gesture active")
	testing.expect(t, mob_abs(fs.res.scale_delta - 1.4) < 0.01, "two-finger scale math")
	testing.expect(t, mob_abs(f32(fs.res.pan_delta.x)) < 0.01, "symmetric expansion has no pan")
	testing.expect(t, ctx.wake_at_ms == -1, "continuous move is Bucket B (no wake)")

	// Secondary-only move updates the pair but leaves primary ctx.mouse alone.
	primary_mouse_before := ctx.mouse
	push_event(&ctx, Event{kind = .Move, pos = {220, 140}, pointer_kind = .Touch, pointer_id = 2})
	mob_pinch_frame(&ctx, &fs, 80)
	testing.expect(t, ctx.mouse == primary_mouse_before, "secondary pointer move does not disturb ctx.mouse")
	testing.expect(t, mob_abs(f32(fs.res.pan_delta.y) - 20) < 0.01, "secondary move pans centroid")
	testing.expect(t, ctx.wake_at_ms == -1, "secondary move does not wake")
	testing.expect(t, fs.res.centroid.x == 150 && fs.res.centroid.y == 120, "centroid tracks midpoint")

	// Release one pointer: ended edge is Bucket A.
	push_event(&ctx, Event{kind = .Release, pos = {220, 140}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	mob_pinch_frame(&ctx, &fs, 96)
	testing.expect(t, fs.res.ended && !fs.res.active, "lifting one finger ends pinch")
	testing.expect(t, ctx.wake_at_ms == 96, "end edge is Bucket A")
	push_event(&ctx, Event{kind = .Release, pos = {80, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_pinch_frame(&ctx, &fs, 112)
	testing.expect(t, ctx.wake_at_ms == -1, "post-pinch idle parks")

	// Single-pointer touch click is unaffected after the gesture.
	push_event(&ctx, Event{kind = .Press, pos = {40, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 3})
	mob_pinch_frame(&ctx, &fs, 128)
	push_event(&ctx, Event{kind = .Release, pos = {40, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 3})
	mob_pinch_frame(&ctx, &fs, 144)
	testing.expect(t, !fs.res.active, "single pointer does not activate pinch")
}

@(test)
test_pinch_pan_pointer_cancel_aborts :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K :: u64(0x919C0002)
	ps: Pinch_Pan_State
	fs := Mob_Pinch_Frame_State{key = K, st = &ps}
	mob_pinch_frame(&ctx, &fs, 0)
	mob_pinch_frame(&ctx, &fs, 16)
	push_event(&ctx, Event{kind = .Press, pos = {100, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_pinch_frame(&ctx, &fs, 32)
	push_event(&ctx, Event{kind = .Press, pos = {200, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	mob_pinch_frame(&ctx, &fs, 48)
	testing.expect(t, fs.res.active, "pinch active before cancel")
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	mob_pinch_frame(&ctx, &fs, 64)
	testing.expect(t, fs.res.ended && !fs.res.active, "Pointer_Cancel aborts pinch")
	testing.expect(t, ctx.wake_at_ms == 64, "cancel edge schedules settle frame")
	testing.expect(t, active_pointer_count(&ctx) == 0, "Pointer_Cancel clears active pointers")
}

@(test)
test_multi_pointer_suppresses_single_click_and_touch_scroll :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	// Two-finger press on a clickable box must not turn into a click.
	K :: u64(0x919C0003)
	clicks := 0
	frame :: proc(ctx: ^Context, now: i64, clicks: ^int) {
		begin_frame(ctx, {300, 200}, 1, now)
		box(ctx, Options{key = 0x919C0003, width = sizing_fixed(200), height = sizing_fixed(100), clickable = true})
		if signal(ctx, 0x919C0003).left_clicked { clicks^ += 1 }
		_ = end_frame(ctx)
	}
	frame(&ctx, 0, &clicks)
	frame(&ctx, 16, &clicks)
	push_event(&ctx, Event{kind = .Press, pos = {50, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	frame(&ctx, 32, &clicks)
	push_event(&ctx, Event{kind = .Press, pos = {120, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	frame(&ctx, 48, &clicks)
	push_event(&ctx, Event{kind = .Release, pos = {50, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	frame(&ctx, 64, &clicks)
	push_event(&ctx, Event{kind = .Release, pos = {120, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	frame(&ctx, 80, &clicks)
	testing.expect(t, clicks == 0, "multi-touch gesture suppresses left_clicked")
	testing.expect(t, active_pointer_count(&ctx) == 0, "all pointers released")
	_ = K

	// Two fingers suppress touch scroll in a panel.
	st: Scroll_State
	ms: Mob_List_State
	opts := mob_scroll_opts()
	st.content_w = 300
	st.content_h = 1000
	mob_scroll_frame(&ctx, &st, opts, &ms, 96)
	mob_scroll_frame(&ctx, &st, opts, &ms, 112)
	push_event(&ctx, Event{kind = .Press, pos = {50, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	mob_scroll_frame(&ctx, &st, opts, &ms, 128)
	push_event(&ctx, Event{kind = .Press, pos = {150, 100}, button = .Left, pointer_kind = .Touch, pointer_id = 2})
	mob_scroll_frame(&ctx, &st, opts, &ms, 144)
	push_event(&ctx, Event{kind = .Move, pos = {50, 40}, pointer_kind = .Touch, pointer_id = 1})
	push_event(&ctx, Event{kind = .Move, pos = {150, 40}, pointer_kind = .Touch, pointer_id = 2})
	mob_scroll_frame(&ctx, &st, opts, &ms, 160)
	testing.expect(t, st.scroll_y == 0, "two-finger move does not scroll the list")
	testing.expect(t, !st.touch_scroll_dragging, "touch scroll remains disarmed during pinch")
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	mob_scroll_frame(&ctx, &st, opts, &ms, 176)
}

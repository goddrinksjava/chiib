package ui

import "core:testing"

@(test)
test_motion_scale_zero_snaps_without_wake :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	K_FROM :: u64(0xA110001)
	K_ANIM :: u64(0xA110002)

	set_motion_scale(&ctx, 1)
	begin_frame(&ctx, {100, 100}, 1, 0)
	v_from0 := anim_from(&ctx, K_FROM, 0, 1, 100, 0.001)
	v_anim0 := anim(&ctx, K_ANIM, 0, 100, 0.001)
	testing.expect_value(t, v_from0, f32(0))
	testing.expect_value(t, v_anim0, f32(0))
	_ = end_frame(&ctx)

	set_motion_scale(&ctx, 0)
	testing.expect_value(t, effective_motion_scale(&ctx), f32(0))
	begin_frame(&ctx, {100, 100}, 1, 16)
	v_from1 := anim_from(&ctx, K_FROM, 0, 1, 100, 0.001)
	v_anim1 := anim(&ctx, K_ANIM, 1, 100, 0.001)
	testing.expect_value(t, v_from1, f32(1))
	testing.expect_value(t, v_anim1, f32(1))
	testing.expect(t, ctx.wake_at_ms == -1, "motion_scale == 0 does not call wake_next_frame")
	_ = end_frame(&ctx)

	set_motion_scale(&ctx, -2)
	testing.expect_value(t, effective_motion_scale(&ctx), f32(0))
	nan := transmute(f32)u32(0x7FC00000)
	set_motion_scale(&ctx, nan)
	testing.expect_value(t, effective_motion_scale(&ctx), f32(0))
}

@(test)
test_motion_scale_changes_anim_speed :: proc(t: ^testing.T) {
	value_at :: proc(scale: f32) -> f32 {
		ctx := new_test_context()
		defer destroy_context(&ctx)
		set_motion_scale(&ctx, scale)
		K :: u64(0xA110010)
		begin_frame(&ctx, {100, 100}, 1, 0)
		_ = anim_from(&ctx, K, 0, 1, 100, 0.0001)
		_ = end_frame(&ctx)
		begin_frame(&ctx, {100, 100}, 1, 50)
		v := anim_from(&ctx, K, 0, 1, 100, 0.0001)
		_ = end_frame(&ctx)
		return v
	}

	v_fast := value_at(0.5)
	v_normal := value_at(1.0)
	v_slow := value_at(2.0)
	testing.expectf(t, v_fast > v_normal, "0.5x duration reaches closer (%v vs %v)", v_fast, v_normal)
	testing.expectf(t, v_normal > v_slow, "2x duration reaches less far (%v vs %v)", v_normal, v_slow)
	testing.expect(t, v_fast > 0 && v_fast < 1 && v_slow > 0 && v_slow < 1, "scaled samples stay in flight")
}

@(test)
test_motion_scale_zero_zeroes_scroll_motion_without_wake :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	set_motion_scale(&ctx, 0)

	st: Scroll_State
	st.content_w = 300
	st.content_h = 1000
	st.vx = 500
	st.vy = -400
	st.overscroll_x = 12
	st.overscroll_y = -9
	opts := Scroll_Opts{
		key = 0xA110020, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y},
	}

	begin_frame(&ctx, {300, 300}, 1, 0)
	p := scroll_begin(&ctx, opts, &st)
	testing.expect(t, st.vx == 0 && st.vy == 0, "fling velocities zeroed immediately")
	testing.expect(t, st.overscroll_x == 0 && st.overscroll_y == 0, "overscroll zeroed immediately")
	testing.expect(t, ctx.wake_at_ms == -1, "scroll motion does not wake when motion_scale == 0")
	box(&ctx, {width = sizing_fixed(300), height = sizing_fixed(1000)})
	scroll_end(&ctx, opts, &st, p)
	_ = end_frame(&ctx)
}

@(test)
test_anim_fixes_and_dt_cap :: proc(tst: ^testing.T) {
	// half_life_ms <= 0 snaps to target
	testing.expectf(tst, anim_step(0, 1, 0, 0.01, 16) == 1, "half_life<=0 snaps to target")
	// post-step epsilon snap
	testing.expectf(tst, anim_step(0.985, 1, 16, 0.01, 16) == 1, "post-step epsilon snaps to target")

	ctx := new_test_context()
	defer destroy_context(&ctx)
	AK :: u64(0x5A6001)

	begin_frame(&ctx, {100, 100}, 1, 0)
	v0 := anim_from(&ctx, AK, 0, 1, 100, 0.001)
	testing.expect(tst, v0 == 0, "born at from on frame 0")
	testing.expect(tst, ctx.wake_at_ms >= 0, "anim_from wakes next frame when current != target")
	_ = end_frame(&ctx)

	// active frame gap 120ms must clamp dt_ms to 50ms
	begin_frame(&ctx, {100, 100}, 1, 120)
	testing.expectf(tst, ctx.dt_ms == 50, "expected dt_ms capped at 50, got %d", ctx.dt_ms)
	v1 := anim(&ctx, AK, 1, 100, 0.001)
	v2 := anim(&ctx, AK, 1, 100, 0.001)
	testing.expectf(tst, v1 == v2, "calling anim twice in same frame must not double-step (%v vs %v)", v1, v2)
	testing.expect(tst, ctx.wake_at_ms >= 0, "anim wakes next frame while moving")
	_ = end_frame(&ctx)
}

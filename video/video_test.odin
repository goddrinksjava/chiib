package video

import "core:testing"
import "core:time"
import ui "chiib:ui"

@(test)
test_timeline_hold_drop_eos :: proc(t: ^testing.T) {
	tl: Timeline
	// before the first frame is due: hold, wait for queued_pts[0]
	d := timeline_select(&tl, 50, []i64{100, 200, 300})
	testing.expect(t, d.present_index == -1 && d.drop_count == 0 && d.next_due_ns == 100 && d.has_next)
	testing.expect(t, !tl.has_current && tl.dropped_frames == 0)
	// due first frame
	d = timeline_select(&tl, 100, []i64{100, 200, 300})
	testing.expect(t, d.present_index == 0 && d.drop_count == 0 && d.next_due_ns == 200 && d.has_next)
	testing.expect(t, tl.has_current && tl.current_pts_ns == 100)
	// late: frames 200,300 past -> drop 0,1 select 2 (never seeks)
	d = timeline_select(&tl, 400, []i64{200, 300, 400, 500})
	testing.expect(t, d.present_index == 2 && d.drop_count == 2 && d.next_due_ns == 500 && d.has_next)
	testing.expect(t, tl.dropped_frames == 2 && tl.current_pts_ns == 400)
	// hold current between frames
	d = timeline_select(&tl, 450, []i64{500})
	testing.expect(t, d.present_index == -1 && d.next_due_ns == 500 && d.has_next)
	// EOS with empty queue holds last frame
	tl.eos = true
	d = timeline_select(&tl, 1000, nil)
	testing.expect(t, d.present_index == -1 && !d.has_next && tl.has_current)
}

@(test)
test_timeline_reset_keeps_dropped :: proc(t: ^testing.T) {
	tl := Timeline{has_current = true, current_pts_ns = 500, dropped_frames = 7, eos = true}
	timeline_reset(&tl)
	testing.expect(t, !tl.has_current && tl.current_pts_ns == 0 && !tl.eos)
	testing.expect(t, tl.dropped_frames == 7, "dropped metric kept across seek")
	timeline_reset(&tl, true)
	testing.expect(t, tl.dropped_frames == 0, "optional dropped reset")
}

@(test)
test_media_clock_pause_resume_fallback :: proc(t: ^testing.T) {
	mc: Media_Clock
	media_clock_init(&mc)
	media_clock_rebase(&mc, 1_000_000_000, 0)
	v0 := media_clock_now_ns(&mc)
	testing.expect(t, v0 >= 1_000_000_000 && v0 < 1_100_000_000, "rebased origin")
	media_clock_pause(&mc)
	v := media_clock_now_ns(&mc)
	testing.expect(t, v >= v0 && v < 1_100_000_000, "paused holds value")
	testing.expect(t, media_clock_now_ns(&mc) == v, "paused value frozen")
	media_clock_resume(&mc)
	testing.expect(t, media_clock_now_ns(&mc) >= v, "resume advances")
}

@(test)
test_media_clock_audio_master_and_eos_handoff :: proc(t: ^testing.T) {
	Ctx :: struct { pos: i64, valid: bool, calls: int }
	query :: proc(user: rawptr) -> (i64, bool) {
		c := cast(^Ctx)user
		c.calls += 1
		return c.pos, c.valid
	}
	ctx := Ctx{pos = 1000, valid = true}
	mc: Media_Clock
	media_clock_init(&mc, &ctx, query)
	mc.audio_active = true
	// open at media pts 5s with sink already at 1us
	media_clock_rebase(&mc, 5_000_000_000, 1000)
	testing.expect(t, media_clock_now_ns(&mc) == 5_000_000_000)
	ctx.pos = 1_000_000_000
	testing.expect(t, media_clock_now_ns(&mc) == 5_999_999_000, "maps sink origin delta")

	// minor backward jitter (<20ms) clamps instead of reversing
	ctx.pos = 999_000_000 // 1 ms backwards
	testing.expect(t, media_clock_now_ns(&mc) == 5_999_999_000, "backward jitter clamped")

	// larger forward step then underrun freeze keeps monotonic
	ctx.pos = 1_021_000_000
	got := media_clock_now_ns(&mc)
	testing.expect(t, got >= 6_019_999_000, "advances with audio")

	// invalid sink clock falls back seamlessly
	before := got
	ctx.valid = false
	fb := media_clock_now_ns(&mc)
	testing.expect(t, fb >= before, "monotonic fallback continues without jump")

	// EOS latches monotonic and plays out
	ctx.valid = true
	ctx.pos = 1_050_000_000
	at_eos := media_clock_now_ns(&mc)
	media_clock_set_audio_eos(&mc)
	ctx.pos += 5_000_000_000 // sink no longer drives
	after := media_clock_now_ns(&mc)
	testing.expect(t, after >= at_eos && after < at_eos + 1_000_000_000, "audio EOS hands off without jump")
	testing.expect(t, mc.audio_eos)
}

@(test)
test_media_clock_mute_reactivate_latches :: proc(t: ^testing.T) {
	Ctx :: struct { pos: i64 }
	query :: proc(user: rawptr) -> (i64, bool) {
		c := cast(^Ctx)user
		return c.pos, true
	}
	ctx := Ctx{pos = 0}
	mc: Media_Clock
	media_clock_init(&mc, &ctx, query)
	mc.audio_active = true
	media_clock_rebase(&mc, 0, 0)
	ctx.pos = 1_000_000_000
	testing.expect(t, media_clock_now_ns(&mc) == 1_000_000_000)
	media_clock_set_audio_active(&mc, false)
	// fallback advances; sink position stays frozen while muted
	time.sleep(10 * time.Millisecond)
	after_mute := media_clock_now_ns(&mc)
	testing.expect(t, after_mute >= 1_008_000_000, "monotonic fallback runs while muted")
	// reactivation rebases origin to frozen sink pos; no backward jump
	media_clock_set_audio_active(&mc, true)
	now := media_clock_now_ns(&mc)
	testing.expect(t, now >= after_mute, "reactivation latches media time")
	ctx.pos += 1_000_000_000
	pos2 := media_clock_now_ns(&mc)
	testing.expect(t, pos2 == now + 1_000_000_000 || pos2 >= now + 990_000_000, "continues from latched time")
}

@(test)
test_choose_path_and_display_dims :: proc(t: ^testing.T) {
	testing.expect(t, choose_path(.Texture, true, .None) == Path_Choice{false, .None})
	c := choose_path(.Auto, true, .None)
	testing.expect(t, c.use_subsurface && c.fallback == .None)
	c = choose_path(.Subsurface, false, .No_Alpha)
	testing.expect(t, !c.use_subsurface && c.fallback == .No_Alpha)
	c = choose_path(.Auto, true, .Scene_Conflict)
	testing.expect(t, !c.use_subsurface && c.fallback == .Scene_Conflict)
	c = choose_path(.Subsurface, false, .None)
	testing.expect(t, !c.use_subsurface && c.fallback == .Unsupported)

	w, h := display_dims(640, 480, 4, 3)
	testing.expect(t, w == ui.Px(640 * 4.0 / 3.0) && h == ui.Px(480), "SAR width correction")
	w2, h2 := display_dims(1920, 1080, 0, 0)
	testing.expect(t, w2 == 1920 && h2 == 1080, "invalid SAR treated as 1:1")
}

@(test)
test_wake_ceiling_ms_math :: proc(t: ^testing.T) {
	testing.expect(t, video_wake_delay_ms(0, 0) == 1, "due now still wakes 1 ms")
	testing.expect(t, video_wake_delay_ms(0, 1_000_000) == 1, "exactly 1 ms")
	testing.expect(t, video_wake_delay_ms(0, 1_000_001) == 2, "ceiling division")
	testing.expect(t, video_wake_delay_ms(0, 16_700_000) == 17, "16.7ms rounds up to 17")
	testing.expect(t, video_wake_delay_ms(500_000_000, 16_000_000) == 1, "past due clamps to 1ms")
}

@(test)
test_video_texture_view_schedules_wake :: proc(t: ^testing.T) {
	ctx: ui.Context
	ctx.measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {50, 16} }
	ctx.measure_font_size = 16
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {320, 240}, 1, 1000)
	ctx.wake_at_ms = -1
	ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)})
	node := video_texture_view(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)}, 3, 1, 640, 480, true, 100_000_000, 116_700_000, true)
	testing.expect(t, node >= 0)
	testing.expect(t, ctx.wake_at_ms == 1017, "wake at ceiling ms after PTS offset")
	// not playing / no next frame schedules nothing
	ctx.wake_at_ms = -1
	_ = video_texture_view(&ctx, ui.Options{width = ui.sizing_fixed(10), height = ui.sizing_fixed(10)}, 3, 1, 640, 480, false, 0, 100, true)
	testing.expect(t, ctx.wake_at_ms == -1, "paused schedules no wake")
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None)
}

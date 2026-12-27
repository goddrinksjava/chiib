package video

// Stateless playback helpers: path policy, SAR-corrected display
// dimensions, and the video texture widget that schedules the shell
// wake at the next frame's PTS deadline.

import ui "chiib:ui"

// Path_Mode selects automatic or forced presentation path.
Path_Mode :: enum u8 { Auto, Subsurface, Texture }

// Subsurface_Fallback names why texture output was chosen for a
// subsurface-capable request. Scene_Conflict covers rotation/skew or
// Backdrop_Blur over video (apps use ui.texture() for those).
Subsurface_Fallback :: enum u8 {
	None,
	Unsupported,
	No_Alpha,
	Surface_Failed,
	Scene_Conflict,
}

// Path_Choice is the pure path decision result.
Path_Choice :: struct {
	use_subsurface: bool,
	fallback:       Subsurface_Fallback,
}

// choose_path applies the playback path policy: .Texture always picks
// texture; .Subsurface and .Auto pick subsurface iff `sub_available`
// and `reason == .None`, otherwise texture with the given reason.
choose_path :: proc(mode: Path_Mode, sub_available: bool, reason: Subsurface_Fallback) -> Path_Choice {
	if mode == .Texture { return {use_subsurface = false, fallback = .None} }
	if sub_available && reason == .None { return {use_subsurface = true, fallback = .None} }
	fb := reason
	if fb == .None { fb = .Unsupported }
	return {use_subsurface = false, fallback = fb}
}

// display_dims returns SAR-corrected natural dimensions for ui.texture.
// Invalid SAR (<= 0 numerator or denominator) is treated as 1:1.
display_dims :: proc(w, h, sar_num, sar_den: i32) -> (nat_w, nat_h: ui.Px) {
	nw := f32(w)
	if sar_num > 0 && sar_den > 0 {
		nw = f32(w) * f32(sar_num) / f32(sar_den)
	}
	return ui.Px(nw), ui.Px(f32(h))
}

// VIDEO_WAKE_MIN_MS is the minimum wake delay so the shell never spins
// inside the same millisecond on a due frame.
VIDEO_WAKE_MIN_MS :: i64(1)

// video_wake_delay_ms converts the nanosecond gap to the next frame PTS
// to a non-negative ceiling millisecond delay (at least 1 ms).
video_wake_delay_ms :: proc(now_ns, next_due_ns: i64) -> i64 {
	delta := next_due_ns - now_ns
	if delta < 0 { delta = 0 }
	ms := (delta + 999_999) / 1_000_000
	if ms < VIDEO_WAKE_MIN_MS { ms = VIDEO_WAKE_MIN_MS }
	return ms
}

// video_texture_view declares a ui.texture with SAR-corrected natural
// dimensions and, while playing with a queued next frame, schedules
// ui.wake at the ceiling-millisecond deadline after next_due_ns.
video_texture_view :: proc(
	ctx: ^ui.Context,
	opts: ui.Options,
	tex_idx, tex_gen: u32,
	nat_w, nat_h: ui.Px,
	playing: bool,
	now_ns: i64,
	next_due_ns: i64,
	has_next: bool,
	fit := ui.Texture_Fit.Fit,
) -> i32 {
	if playing && has_next {
		ms := video_wake_delay_ms(now_ns, next_due_ns)
		ui.wake(ctx, ctx.now_ms + ms)
	}
	return ui.texture(ctx, opts, tex_idx, tex_gen, nat_w, nat_h, ui.Texture_Params{tint = {1, 1, 1, 1}, fit = fit})
}

package video

// Clocks for video pacing. Clock is a caller-supplied time source in
// nanoseconds. Monotonic_Clock is paused/resettable tick_now. Media_Clock
// derives media time from an injected audio sink position with a
// seamless monotonic fallback for pause, mute, underrun, audio-less
// files, and audio EOS.

import "core:time"

// Clock is a caller-supplied nanosecond time source; `now_ns` must be
// non-nil when the clock is consumed.
Clock :: struct {
	user:   rawptr,
	now_ns: proc(user: rawptr) -> i64,
}

// clock_now_ns reads `c` (0 when unset).
clock_now_ns :: proc(c: Clock) -> i64 {
	if c.now_ns == nil { return 0 }
	return c.now_ns(c.user)
}

// Monotonic_Clock is a tick_now-backed time source with pause/resume
// and rebase. The zero value starts on first use at 0 ns.
Monotonic_Clock :: struct {
	started:  bool,
	running:  bool,
	base_ns:  i64,
	last_tick: time.Tick,
}

// monotonic_clock_now_ns returns the current monotonic time; while
// paused it returns the frozen value.
monotonic_clock_now_ns :: proc(mc: ^Monotonic_Clock) -> i64 {
	if !mc.started {
		mc.started = true
		mc.running = true
		mc.base_ns = 0
		mc.last_tick = time.tick_now()
		return 0
	}
	if !mc.running { return mc.base_ns }
	return mc.base_ns + time.duration_nanoseconds(time.tick_diff(mc.last_tick, time.tick_now()))
}

// monotonic_clock_pause freezes the clock at its current value.
monotonic_clock_pause :: proc(mc: ^Monotonic_Clock) {
	if !mc.started {
		_ = monotonic_clock_now_ns(mc)
	}
	if !mc.running { return }
	mc.base_ns = monotonic_clock_now_ns(mc)
	mc.running = false
}

// monotonic_clock_resume continues a paused clock from its frozen value.
monotonic_clock_resume :: proc(mc: ^Monotonic_Clock) {
	if !mc.started {
		_ = monotonic_clock_now_ns(mc)
	}
	if mc.running { return }
	mc.last_tick = time.tick_now()
	mc.running = true
}

// monotonic_clock_reset rebases the clock to pts_ns without changing
// its paused/running state.
monotonic_clock_reset :: proc(mc: ^Monotonic_Clock, pts_ns: i64) {
	if !mc.started {
		mc.started = true
		mc.running = true
	}
	mc.base_ns = pts_ns
	mc.last_tick = time.tick_now()
}

// monotonic_clock_proc adapts a Monotonic_Clock to the Clock proc shape.
monotonic_clock_proc :: proc(user: rawptr) -> i64 {
	return monotonic_clock_now_ns(cast(^Monotonic_Clock)user)
}

// monotonic_clock_clock returns a Clock aliasing `mc`.
monotonic_clock_clock :: proc(mc: ^Monotonic_Clock) -> Clock {
	return Clock{user = mc, now_ns = monotonic_clock_proc}
}

// Sink_Position_Proc queries the active audio sink playback position
// in nanoseconds. Returns valid=false until audio is actually rolling.
Sink_Position_Proc :: proc(user: rawptr) -> (pos_ns: i64, valid: bool)

// Jitter clamp threshold for small backward sink-position steps.
MEDIA_CLOCK_JITTER_NS :: i64(20_000_000)

// Media_Clock coordinates audio-master playback time with a monotonic
// fallback. Zero value is idle; call media_clock_rebase on open/seek.
Media_Clock :: struct {
	audio_user:      rawptr,
	audio_pos_ns:    Sink_Position_Proc,
	paused:          bool,
	media_origin_ns: i64, // PTS at the audio/sink origin
	sink_origin_ns:  i64, // sink position at rebase
	last_now_ns:     i64, // last reported media time
	audio_active:    bool, // audio sink owns the clock
	audio_eos:       bool, // audio finished; monotonic plays out video
	started:         bool,
	mono:            Monotonic_Clock,
}

// media_clock_init resets a Media_Clock and binds its audio position
// query (may be nil for monotonic-only playback).
media_clock_init :: proc(mc: ^Media_Clock, user: rawptr = nil, pos_proc: Sink_Position_Proc = nil) {
	mc^ = Media_Clock{}
	mc.audio_user = user
	mc.audio_pos_ns = pos_proc
	mc.started = true
	mc.mono = Monotonic_Clock{started = true, running = true, base_ns = 0, last_tick = time.tick_now()}
}

// media_clock_rebase resets the audio/video origin on open or seek to
// target_pts_ns at the given current sink position. Clears audio EOS
// and keeps the paused state.
media_clock_rebase :: proc(mc: ^Media_Clock, target_pts_ns: i64, sink_pos_ns: i64) {
	if !mc.started {
		media_clock_init(mc, mc.audio_user, mc.audio_pos_ns)
	}
	mc.media_origin_ns = target_pts_ns
	mc.sink_origin_ns = sink_pos_ns
	mc.last_now_ns = target_pts_ns
	mc.audio_eos = false
	mc.started = true
	mc.mono.started = true
	mc.mono.base_ns = target_pts_ns
	mc.mono.last_tick = time.tick_now()
	mc.mono.running = !mc.paused
}

// media_clock_set_audio_active selects or releases the audio master
// clock (mute/unmute/resume). Transitions latch the current media time
// and, when activating, rebase the sink origin to the current sink
// position so playback continues from the latched time without a jump.
media_clock_set_audio_active :: proc(mc: ^Media_Clock, active: bool) {
	if !mc.started { _ = media_clock_now_ns(mc) }
	if active == mc.audio_active { return }
	last := media_clock_now_ns(mc)
	mc.last_now_ns = last
	if active {
		pos: i64 = 0
		if mc.audio_pos_ns != nil {
			p, valid := mc.audio_pos_ns(mc.audio_user)
			if valid { pos = p }
		}
		mc.media_origin_ns = last
		mc.sink_origin_ns = pos
		mc.audio_eos = false
	}
	mc.mono.started = true
	mc.mono.base_ns = last
	mc.mono.last_tick = time.tick_now()
	mc.mono.running = !mc.paused
	mc.audio_active = active
}

// media_clock_set_audio_eos marks audio finished; remaining video plays
// out on the monotonic fallback from the current media time.
media_clock_set_audio_eos :: proc(mc: ^Media_Clock) {
	if mc.audio_eos { return }
	if !mc.started { _ = media_clock_now_ns(mc) }
	mc.last_now_ns = media_clock_now_ns(mc)
	monotonic_clock_reset(&mc.mono, mc.last_now_ns)
	mc.audio_eos = true
}

// media_clock_pause freezes media time at its current value.
media_clock_pause :: proc(mc: ^Media_Clock) {
	if mc.paused { return }
	if !mc.started { _ = media_clock_now_ns(mc) }
	mc.last_now_ns = media_clock_now_ns(mc)
	mc.paused = true
	monotonic_clock_pause(&mc.mono)
}

// media_clock_resume continues media time from its frozen value.
media_clock_resume :: proc(mc: ^Media_Clock) {
	if !mc.paused { return }
	mc.paused = false
	monotonic_clock_resume(&mc.mono)
}

// media_clock_now_ns returns the current media PTS in nanoseconds.
// While paused it returns the frozen value; while audio is active and
// has not reached EOS it maps the sink position from the rebased origin
// and clamps backward jitter so Timeline never sees micro-reversals;
// otherwise it advances the monotonic fallback seamlessly from the
// last media time.
media_clock_now_ns :: proc(mc: ^Media_Clock) -> i64 {
	if !mc.started {
		media_clock_init(mc, mc.audio_user, mc.audio_pos_ns)
		return 0
	}
	if mc.paused { return mc.last_now_ns }
	if mc.audio_active && !mc.audio_eos && mc.audio_pos_ns != nil {
		pos, valid := mc.audio_pos_ns(mc.audio_user)
		if valid {
			computed := mc.media_origin_ns + (pos - mc.sink_origin_ns)
			if computed < mc.last_now_ns { computed = mc.last_now_ns }
			mc.last_now_ns = computed
			// Keep the fallback aligned so EOS/mute never jumps.
			mc.mono.base_ns = computed
			mc.mono.last_tick = time.tick_now()
			mc.mono.running = true
			return computed
		}
	}
	now := monotonic_clock_now_ns(&mc.mono)
	if now < mc.last_now_ns { now = mc.last_now_ns }
	mc.last_now_ns = now
	return now
}

// media_clock_proc adapts a Media_Clock to the Clock proc shape.
media_clock_proc :: proc(user: rawptr) -> i64 {
	return media_clock_now_ns(cast(^Media_Clock)user)
}

// media_clock_clock returns a Clock aliasing `mc`.
media_clock_clock :: proc(mc: ^Media_Clock) -> Clock {
	return Clock{user = mc, now_ns = media_clock_proc}
}

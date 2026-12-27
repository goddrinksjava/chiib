package aaudio

// Pure AAudio playback-clock math. Kept host-testable (no FFI or runtime
// state): converts a stream timestamp, consumed/written frame counters and
// monotonic-now into an `audio.Sink_Clock`.

import a "chiib:audio"

@(private = "file")
MAX_CLOCK_INTERP_NS :: i128(500_000_000)

@(private = "file")
clamp_i128 :: proc(v, lo, hi: i128) -> i128 {
	if v < lo { return lo }
	if v > hi { return hi }
	return v
}

// compute_aaudio_clock derives an audio.Sink_Clock snapshot from AAudio
// counters. queued is the frames written but not yet presented at the
// timestamp; raw latency is queued playback time and is reduced by the
// elapsed monotonic time since the timestamp while playing. The elapsed
// term is not clamped to one burst: AAudio timestamp updates can be much
// less frequent than bursts (e.g. ~100 ms on some devices), and clamping
// would freeze playback position between updates then jump (choppy video).
// A generous 500 ms safety clamp bounds a stalled driver timestamp, and
// interpolation is disabled while paused or underrunning. Invalid
// clock/timestamp inputs return valid=false.
compute_aaudio_clock :: proc(
	consumed_media_frames: u64,
	total_written_frames: u64,
	ts_frame_pos: i64,
	ts_time_ns: i64,
	mono_now_ns: i64,
	sample_rate: i32,
	burst_frames: i32,
	playing: bool,
	underrunning: bool,
	ts_ok: bool,
) -> a.Sink_Clock {
	_ = burst_frames
	if sample_rate <= 0 {
		return a.Sink_Clock{}
	}
	sr := i128(sample_rate)
	queued_i := i128(total_written_frames) - i128(ts_frame_pos)
	if queued_i < 0 { queued_i = 0 }
	raw_latency := (queued_i * 1_000_000_000) / sr
	elapsed: i128 = 0
	if ts_ok && playing && !underrunning {
		elapsed = clamp_i128(i128(mono_now_ns) - i128(ts_time_ns), 0, MAX_CLOCK_INTERP_NS)
	}
	latency := raw_latency - elapsed
	if latency < 0 { latency = 0 }
	if latency > i128(max(i64)) { latency = i128(max(i64)) }
	return a.Sink_Clock{
		played_frames = consumed_media_frames,
		latency_ns = i64(latency),
		sample_rate = sample_rate,
		valid = ts_ok,
	}
}

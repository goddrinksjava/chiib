package audio

// Backend-agnostic audio sink interface and timing types. Interleaved
// IEEE 754 f32 samples in [-1, 1].

// Sink_Format enumerates accepted sample encodings (interleaved f32 only).
Sink_Format :: enum u8 { F32 }

// Sink_Config describes the sink stream. Zero fields select defaults via
// sink_config_default: 48 kHz stereo F32 with a 1.0 s (48000-frame) ring.
Sink_Config :: struct {
	sample_rate:   i32,
	channels:      i32,
	format:        Sink_Format,
	buffer_frames: i32,
}

// sink_config_default returns 48 kHz, 2 channels, F32, 48000 frames.
sink_config_default :: proc() -> Sink_Config {
	return Sink_Config{sample_rate = 48000, channels = 2, format = .F32, buffer_frames = 48000}
}

// Sink_Error is the typed audio sink failure set. Unavailable and
// Version_Mismatch are expected environment failures; Device_Lost is a
// runtime environment failure; Unsupported is an unsupported format.
Sink_Error :: enum u8 { None, Unavailable, Version_Mismatch, Unsupported, Device_Lost, Overflow }

// Sink_Clock is one snapshot of sink playback timing. played_frames is
// the number of real (non-silence) media frames consumed; latency_ns is
// pipeline/graph delay to subtract from the played position.
Sink_Clock :: struct {
	played_frames: u64,
	latency_ns:    i64,
	sample_rate:   i32,
	valid:         bool,
}

// sink_position_ns returns the interpolated playback position in
// nanoseconds (played duration minus latency), clamped to >= 0.
// Returns 0 for an invalid snapshot.
sink_position_ns :: proc(c: Sink_Clock) -> i64 {
	if !c.valid || c.sample_rate <= 0 { return 0 }
	played_ns := (i128(c.played_frames) * 1_000_000_000) / i128(c.sample_rate)
	pos := played_ns - i128(c.latency_ns)
	if pos < 0 { return 0 }
	if pos > i128(max(i64)) { return max(i64) }
	return i64(pos)
}

// Sink_Proc is the backend vtable. write accepts interleaved f32 samples
// (slice length = frames * channels), performs a non-blocking partial
// write, and returns the frames actually consumed. flush discards queued
// audio without blocking. close releases the sink and its user data.
Sink_Proc :: struct {
	write:                  proc(user: rawptr, frames_f32: []f32) -> (frames_written: int, err: Sink_Error),
	available_write_frames: proc(user: rawptr) -> int,
	flush:                  proc(user: rawptr) -> Sink_Error,
	pause:                  proc(user: rawptr) -> Sink_Error,
	resume:                 proc(user: rawptr) -> Sink_Error,
	clock:                  proc(user: rawptr) -> Sink_Clock,
	underrun_frames:        proc(user: rawptr) -> u64,
	close:                  proc(user: rawptr),
}

// Sink is a type-erased audio output handle.
Sink :: struct {
	user: rawptr,
	vt:   ^Sink_Proc,
}

// sink_write forwards one partial write to the sink (zero frames /
// .Unavailable when unset).
sink_write :: proc(s: Sink, frames_f32: []f32) -> (int, Sink_Error) {
	if s.vt == nil || s.vt.write == nil { return 0, .Unavailable }
	return s.vt.write(s.user, frames_f32)
}

// sink_available_write_frames returns how many interleaved frames the
// sink can accept without blocking (0 when unset).
sink_available_write_frames :: proc(s: Sink) -> int {
	if s.vt == nil || s.vt.available_write_frames == nil { return 0 }
	return s.vt.available_write_frames(s.user)
}

// sink_flush discards queued audio at the sink.
sink_flush :: proc(s: Sink) -> Sink_Error {
	if s.vt == nil || s.vt.flush == nil { return .Unavailable }
	return s.vt.flush(s.user)
}

// sink_pause pauses sink playback.
sink_pause :: proc(s: Sink) -> Sink_Error {
	if s.vt == nil || s.vt.pause == nil { return .Unavailable }
	return s.vt.pause(s.user)
}

// sink_resume resumes sink playback.
sink_resume :: proc(s: Sink) -> Sink_Error {
	if s.vt == nil || s.vt.resume == nil { return .Unavailable }
	return s.vt.resume(s.user)
}

// sink_clock returns the current sink clock snapshot.
sink_clock :: proc(s: Sink) -> Sink_Clock {
	if s.vt == nil || s.vt.clock == nil { return {} }
	return s.vt.clock(s.user)
}

// sink_underrun_frames returns the cumulative underrun frame count.
sink_underrun_frames :: proc(s: Sink) -> u64 {
	if s.vt == nil || s.vt.underrun_frames == nil { return 0 }
	return s.vt.underrun_frames(s.user)
}

// sink_close closes the sink (no-op when unset).
sink_close :: proc(s: ^Sink) {
	if s == nil { return }
	if s.vt != nil && s.vt.close != nil { s.vt.close(s.user) }
	s.vt = nil
	s.user = nil
}

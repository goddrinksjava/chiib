package aaudio

// AAudio output stream lifecycle, realtime data callback, error
// disconnect handling, and interpolated playback clock.
//
// INVARIANT (contained unsafe): all AAudio C calls and C callbacks live
// in this file; callbacks validate raw pointers, touch only the lock-free
// Sample_Ring and atomics, and never close the stream from the error
// callback (the owner polls device_lost and closes from its thread).

import "core:mem"
import "core:sync"
import "core:sys/linux"
import a "chiib:audio"

Sink :: struct {
	api:        ^AAudio_Api,
	allocator:  mem.Allocator,
	stream:     ^AAudioStream,
	ring:       a.Sample_Ring,
	cfg:        a.Sink_Config,
	burst_frames: i32,
	performance_mode: i32,
	paused:     bool,
	closed:     bool,
	// RT/UI atomics
	consumed_media_frames: u64,
	total_written_frames:  u64,
	underrunning:          u32,
	device_lost:           u32,
}

@(private = "file")
monotonic_now_ns :: proc() -> i64 {
	ts, err := linux.clock_gettime(.MONOTONIC)
	if err != .NONE { return 0 }
	sec := i64(ts.time_sec)
	nsec := i64(ts.time_nsec)
	if sec > (max(i64) - nsec) / 1_000_000_000 { return max(i64) }
	return sec * 1_000_000_000 + nsec
}

@(private = "file")
rt_data_callback :: proc "c" (stream: ^AAudioStream, user: rawptr, audio_data: rawptr, num_frames: i32) -> i32 #no_bounds_check {
	_ = stream
	if user == nil || audio_data == nil || num_frames <= 0 { return AAUDIO_CALLBACK_RESULT_CONTINUE }
	s := cast(^Sink)user
	ch := int(s.cfg.channels)
	if ch <= 0 { return AAUDIO_CALLBACK_RESULT_CONTINUE }
	want := int(num_frames)
	out := (cast([^]f32)audio_data)[:want * ch]
	real := a.sample_ring_read_or_silence(&s.ring, out)
	if real > 0 {
		sync.atomic_add_explicit(&s.consumed_media_frames, u64(real), .Release)
	}
	sync.atomic_add_explicit(&s.total_written_frames, u64(want), .Release)
	if real < want {
		sync.atomic_store_explicit(&s.underrunning, u32(1), .Relaxed)
	} else {
		sync.atomic_store_explicit(&s.underrunning, u32(0), .Relaxed)
	}
	return AAUDIO_CALLBACK_RESULT_CONTINUE
}

@(private = "file")
rt_error_callback :: proc "c" (stream: ^AAudioStream, user: rawptr, error: i32) {
	_ = stream
	if user == nil { return }
	s := cast(^Sink)user
	if error == AAUDIO_ERROR_DISCONNECTED {
		sync.atomic_store_explicit(&s.device_lost, u32(1), .Release)
	}
}

@(private = "file")
map_load_error :: proc(err: Load_Error) -> a.Sink_Error {
	switch err {
	case .None: return .None
	case .Missing_Library, .Missing_Symbol: return .Unavailable
	}
	return .Unavailable
}

@(private = "file")
normalize_config :: proc(cfg: a.Sink_Config) -> a.Sink_Config {
	out := cfg
	if out.sample_rate <= 0 { out.sample_rate = 48000 }
	if out.channels <= 0 { out.channels = 2 }
	if out.buffer_frames <= 0 { out.buffer_frames = 48000 }
	return out
}

// sink_open loads libaaudio.so, creates a shared OUTPUT stream (PCM_FLOAT,
// USAGE_MEDIA, CONTENT_TYPE_MOVIE), attaches the RT callback over a
// Sample_Ring, and starts playback. It first requests
// AAUDIO_PERFORMANCE_MODE_LOW_LATENCY (MMAP fast path) and falls back to
// AAUDIO_PERFORMANCE_MODE_NONE (normal mixer path) when the device's
// low-latency stream fails to open or start. Returns .Unavailable on
// desktop / missing libaaudio or when no stream can be created, and
// .Unsupported for a non-FLOAT stream format.
sink_open :: proc(cfg: a.Sink_Config = {}, allocator := context.allocator) -> (^Sink, a.Sink_Error) {
	api, lerr, _ := load_library()
	if lerr != .None { return nil, map_load_error(lerr) }
	if api == nil { return nil, .Unavailable }
	return sink_open_with_api(api, cfg, allocator)
}

// sink_open_with_api opens a sink against an injected AAudio_Api; the
// regular sink_open dynamic-loads libaaudio.so and forwards here. Kept
// package-private so host tests can inject a failing low-latency mock.
@(private)
sink_open_with_api :: proc(api: ^AAudio_Api, cfg: a.Sink_Config, allocator: mem.Allocator) -> (^Sink, a.Sink_Error) {
	norm := normalize_config(cfg)
	s := new(Sink, allocator)
	if s == nil { return nil, .Unavailable }
	s.allocator = allocator
	s.api = api
	modes := [?]i32{AAUDIO_PERFORMANCE_MODE_LOW_LATENCY, AAUDIO_PERFORMANCE_MODE_NONE}
	last_err := a.Sink_Error.Unavailable
	for mode in modes {
		// Reset all per-attempt state (the RT callback may have touched
		// atomics/ring during a failed start).
		s.stream = nil
		s.ring = {}
		s.cfg = norm
		s.burst_frames = 0
		s.performance_mode = mode
		s.paused = false
		s.closed = false
		sync.atomic_store_explicit(&s.consumed_media_frames, u64(0), .Relaxed)
		sync.atomic_store_explicit(&s.total_written_frames, u64(0), .Relaxed)
		sync.atomic_store_explicit(&s.underrunning, u32(0), .Relaxed)
		sync.atomic_store_explicit(&s.device_lost, u32(0), .Relaxed)

		builder: ^AAudioStreamBuilder
		if api.createStreamBuilder(&builder) != AAUDIO_OK || builder == nil {
			last_err = .Unavailable
			continue
		}
		api.setDirection(builder, AAUDIO_DIRECTION_OUTPUT)
		api.setSharingMode(builder, AAUDIO_SHARING_MODE_SHARED)
		api.setPerformanceMode(builder, mode)
		api.setUsage(builder, AAUDIO_USAGE_MEDIA)
		api.setContentType(builder, AAUDIO_CONTENT_TYPE_MOVIE)
		api.setFormat(builder, AAUDIO_FORMAT_PCM_FLOAT)
		api.setSampleRate(builder, norm.sample_rate)
		api.setChannelCount(builder, norm.channels)
		api.setDataCallback(builder, rt_data_callback, s)
		api.setErrorCallback(builder, rt_error_callback, s)
		stream: ^AAudioStream
		open_res := api.openStream(builder, &stream)
		_ = api.builder_delete(builder)
		if open_res != AAUDIO_OK || stream == nil {
			if stream != nil { _ = api.stream_close(stream) }
			last_err = .Unavailable
			continue
		}
		actual_fmt := api.getFormat(stream)
		if actual_fmt != AAUDIO_FORMAT_PCM_FLOAT {
			_ = api.stream_close(stream)
			last_err = .Unsupported
			continue
		}
		actual_rate := api.getSampleRate(stream)
		actual_ch := api.getChannelCount(stream)
		if actual_rate > 0 { s.cfg.sample_rate = actual_rate }
		if actual_ch > 0 { s.cfg.channels = actual_ch }
		burst := api.getFramesPerBurst(stream)
		if burst > 0 { s.burst_frames = burst }
		if !a.sample_ring_init(&s.ring, int(norm.buffer_frames), int(s.cfg.channels), allocator) {
			_ = api.stream_close(stream)
			s.ring = {}
			last_err = .Unavailable
			continue
		}
		s.stream = stream
		if api.requestStart(stream) != AAUDIO_OK {
			a.sample_ring_free(&s.ring)
			s.ring = {}
			_ = api.stream_close(stream)
			s.stream = nil
			last_err = .Unavailable
			continue
		}
		return s, .None
	}
	free(s, allocator)
	return nil, last_err
}

@(private = "file")
sink_dispose :: proc(s: ^Sink, free_struct: bool) {
	if s == nil { return }
	api := s.api
	if s.stream != nil && api != nil {
		_ = api.requestStop(s.stream)
		_ = api.stream_close(s.stream)
		s.stream = nil
	}
	a.sample_ring_free(&s.ring)
	if free_struct {
		allocator := s.allocator
		free(s, allocator)
	}
}

// sink_close stops and closes the AAudio stream (joining the RT thread),
// then frees the ring and sink. Idempotent.
sink_close :: proc(s: ^Sink) {
	if s == nil || s.closed { return }
	s.closed = true
	sink_dispose(s, true)
}

@(private = "file")
sink_write_proc :: proc(user: rawptr, frames_f32: []f32) -> (int, a.Sink_Error) {
	s := cast(^Sink)user
	if s == nil || s.closed { return 0, .Unavailable }
	if sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0 { return 0, .Device_Lost }
	return a.sample_ring_write(&s.ring, frames_f32)
}

@(private = "file")
sink_available_write_proc :: proc(user: rawptr) -> int {
	s := cast(^Sink)user
	if s == nil || s.closed { return 0 }
	return a.sample_ring_available_write_frames(&s.ring)
}

@(private = "file")
sink_flush_proc :: proc(user: rawptr) -> a.Sink_Error {
	s := cast(^Sink)user
	if s == nil || s.closed || s.stream == nil || s.api == nil { return .Unavailable }
	if sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0 { return .Device_Lost }
	a.sample_ring_flush(&s.ring)
	if s.paused {
		res := s.api.requestFlush(s.stream)
		if res != AAUDIO_OK { return .Unavailable }
	}
	return .None
}

@(private = "file")
sink_pause_proc :: proc(user: rawptr) -> a.Sink_Error {
	s := cast(^Sink)user
	if s == nil || s.closed || s.stream == nil || s.api == nil { return .Unavailable }
	if sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0 { return .Device_Lost }
	res := s.api.requestPause(s.stream)
	s.paused = true
	if res != AAUDIO_OK { return .Unavailable }
	return .None
}

@(private = "file")
sink_resume_proc :: proc(user: rawptr) -> a.Sink_Error {
	s := cast(^Sink)user
	if s == nil || s.closed || s.stream == nil || s.api == nil { return .Unavailable }
	if sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0 { return .Device_Lost }
	res := s.api.requestStart(s.stream)
	s.paused = false
	if res != AAUDIO_OK { return .Unavailable }
	return .None
}

@(private = "file")
sink_clock_proc :: proc(user: rawptr) -> a.Sink_Clock {
	s := cast(^Sink)user
	if s == nil || s.closed || s.stream == nil || s.api == nil { return {} }
	if sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0 { return {} }
	ts_frame: i64
	ts_time: i64
	ts_ok := s.api.getTimestamp(s.stream, CLOCK_MONOTONIC, &ts_frame, &ts_time) == AAUDIO_OK
	mono_now := monotonic_now_ns()
	consumed := sync.atomic_load_explicit(&s.consumed_media_frames, .Acquire)
	written := sync.atomic_load_explicit(&s.total_written_frames, .Acquire)
	underrunning := sync.atomic_load_explicit(&s.underrunning, .Relaxed) != 0
	playing := !s.paused
	return compute_aaudio_clock(consumed, written, ts_frame, ts_time, mono_now,
		s.cfg.sample_rate, s.burst_frames, playing, underrunning, ts_ok)
}

@(private = "file")
sink_underrun_proc :: proc(user: rawptr) -> u64 {
	s := cast(^Sink)user
	if s == nil || s.closed { return 0 }
	return a.sample_ring_underrun_frames(&s.ring)
}

@(private = "file")
sink_close_proc :: proc(user: rawptr) {
	sink_close(cast(^Sink)user)
}

@(private)
sink_procs := a.Sink_Proc{
	write = sink_write_proc,
	available_write_frames = sink_available_write_proc,
	flush = sink_flush_proc,
	pause = sink_pause_proc,
	resume = sink_resume_proc,
	clock = sink_clock_proc,
	underrun_frames = sink_underrun_proc,
	close = sink_close_proc,
}

// audio_sink returns the backend-agnostic proc-table handle for `s`.
// Closing through that handle releases the Sink struct.
audio_sink :: proc(s: ^Sink) -> a.Sink {
	return a.Sink{user = s, vt = &sink_procs}
}

// sink_device_lost reports whether the error callback observed a
// disconnected audio device; the owner should close the sink from its
// own thread.
sink_device_lost :: proc(s: ^Sink) -> bool {
	if s == nil { return false }
	return sync.atomic_load_explicit(&s.device_lost, .Acquire) != 0
}

// sink_low_latency reports whether the opened stream uses the
// low-latency performance mode rather than the normal mixer fallback.
sink_low_latency :: proc(s: ^Sink) -> bool {
	return s != nil && s.performance_mode == AAUDIO_PERFORMANCE_MODE_LOW_LATENCY
}

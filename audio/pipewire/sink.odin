package pipewire

// PipeWire output stream lifecycle, realtime callback, and interpolated
// playback clock. All PipeWire object access is serialized through the
// thread loop lock; teardown stops the RT thread before freeing the
// ring and sink. The RT process callback only touches the SPSC ring and
// atomics (no context, allocation, locks, or syscalls).
//
// INVARIANT (contained unsafe): all PipeWire C calls and C callbacks are
// confined to this file; every C callback validates raw pointers before
// dereferencing and never lets a C ABI call unwind into Odin.

import "core:c"
import "core:mem"
import "core:sync"
import a "chiib:audio"

Sink :: struct {
	api:        ^Pw_Api,
	allocator:  mem.Allocator,
	loop:       ^Pw_Thread_Loop,
	stream:     ^Pw_Stream,
	events:     Pw_Stream_Events, // must outlive the stream
	ring:       a.Sample_Ring,
	cfg:        a.Sink_Config,
	paused:     bool,
	closed:     bool,
	// RT/UI atomics
	consumed_media_frames: u64,
	streaming:             u32,
	process_underrun:      u32,
	device_error:          u32,
}

// rt_frames_requested computes the output frame count from PipeWire's
// suggested `requested` (0 = no suggestion) clamped to maxsize/stride.
rt_frames_requested :: proc "contextless" (requested: u64, maxsize: u64, stride: int) -> int {
	if stride <= 0 { return 0 }
	max_frames := maxsize / u64(stride)
	want := requested
	if want == 0 || want > max_frames { want = max_frames }
	return int(want)
}

// compute_clock_position calculates the interpolated playback position
// in nanoseconds from a pw_time snapshot and consumed real frames.
// Returns valid=false before the first quantum (zero denom or now).
compute_clock_position :: proc(
	consumed_frames: u64,
	t: Pw_Time,
	sample_rate: i32,
	mono_now_ns: i64,
	playing: bool,
	underrunning: bool,
) -> (pos_ns: i64, valid: bool) {
	if sample_rate <= 0 || t.rate.denom == 0 || t.now == 0 { return 0, false }
	sr := i128(sample_rate)
	consumed_ns := (i128(consumed_frames) * 1_000_000_000) / sr
	delay_ns := (i128(t.delay) * 1_000_000_000 * i128(t.rate.num)) / i128(t.rate.denom)
	buffered_ns := (i128(t.buffered) * 1_000_000_000) / sr
	base_ns := consumed_ns - delay_ns - buffered_ns
	if base_ns < 0 { base_ns = 0 }
	quantum_ns: i128 = 0
	if t.size > 0 {
		quantum_ns = (i128(t.size) * 1_000_000_000) / sr
	}
	interp: i128 = 0
	if playing && !underrunning {
		d := i128(mono_now_ns) - i128(t.now)
		if d < 0 { d = 0 }
		if d > quantum_ns { d = quantum_ns }
		interp = d
	}
	pos := base_ns + interp
	if pos < 0 { pos = 0 }
	if pos > i128(max(i64)) { return max(i64), true }
	return i64(pos), true
}

@(private = "file")
rt_state_changed :: proc "c" (data: rawptr, old: i32, state: i32, error: cstring) {
	_ = old
	_ = error
	if data == nil { return }
	s := cast(^Sink)data
	if state == PW_STREAM_STATE_STREAMING {
		sync.atomic_store_explicit(&s.streaming, u32(1), .Release)
	} else {
		sync.atomic_store_explicit(&s.streaming, u32(0), .Release)
	}
	if state == PW_STREAM_STATE_ERROR {
		sync.atomic_store_explicit(&s.device_error, u32(1), .Release)
	}
}

@(private = "file")
rt_process :: proc "c" (data: rawptr) #no_bounds_check {
	if data == nil { return }
	s := cast(^Sink)data
	if s.api == nil || s.stream == nil { return }
	api := s.api
	buf := api.stream_dequeue_buffer(s.stream)
	if buf == nil || buf.buffer == nil { return }
	sb := buf.buffer
	if sb.n_datas == 0 || sb.datas == nil { return }
	d := &sb.datas[0]
	if d.data == nil || d.chunk == nil || d.maxsize == 0 { return }
	ch := int(s.cfg.channels)
	if ch <= 0 { return }
	stride := ch * size_of(f32)
	want := rt_frames_requested(buf.requested, u64(d.maxsize), stride)
	if want > 0 {
		out := (cast([^]f32)d.data)[:want * ch]
		real := a.sample_ring_read_or_silence(&s.ring, out)
		if real > 0 {
			sync.atomic_add_explicit(&s.consumed_media_frames, u64(real), .Release)
		}
		if real < want {
			sync.atomic_store_explicit(&s.process_underrun, u32(1), .Relaxed)
		} else {
			sync.atomic_store_explicit(&s.process_underrun, u32(0), .Relaxed)
		}
	}
	d.chunk.offset = 0
	d.chunk.stride = i32(stride)
	d.chunk.size = u32(want * stride)
	buf.size = u64(want)
	_ = api.stream_queue_buffer(s.stream, buf)
}

@(private = "file")
map_load_error :: proc(err: Load_Error) -> a.Sink_Error {
	switch err {
	case .None: return .None
	case .Version_Mismatch: return .Version_Mismatch
	case .Missing_Library, .Missing_Symbol, .Init_Failed: return .Unavailable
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

// sink_open loads PipeWire, creates a thread loop and output stream
// connected to the default sink with raw F32 format and RT_PROCESS, and
// starts playback. Zero config fields take defaults (48 kHz stereo F32,
// 48000-frame ring). Returns typed errors for missing/incompatible
// libraries or connection failure.
sink_open :: proc(cfg: a.Sink_Config = {}, load_cfg: Load_Config = {}, allocator := context.allocator) -> (^Sink, a.Sink_Error) {
	norm := normalize_config(cfg)
	api, lerr, _ := load_library(load_cfg)
	if lerr != .None { return nil, map_load_error(lerr) }
	if api == nil { return nil, .Unavailable }
	s := new(Sink, allocator)
	if s == nil { return nil, .Unavailable }
	s.allocator = allocator
	s.api = api
	s.cfg = norm
	if !a.sample_ring_init(&s.ring, int(norm.buffer_frames), int(norm.channels), allocator) {
		free(s, allocator)
		return nil, .Unavailable
	}
	pod_buf: [256]u8
	_, pod_ok := build_audio_format_pod(norm, pod_buf[:])
	if !pod_ok {
		sink_dispose(s, false)
		return nil, .Unsupported
	}
	s.events.version = PW_VERSION_STREAM_EVENTS
	s.events.state_changed = rt_state_changed
	s.events.process = rt_process
	s.loop = api.thread_loop_new("chiib-audio", nil)
	if s.loop == nil {
		sink_dispose(s, false)
		return nil, .Unavailable
	}
	api.thread_loop_lock(s.loop)
	props := api.properties_new_string("media.type=Audio media.category=Playback media.role=Music node.name=chiib-audio")
	if props == nil {
		api.thread_loop_unlock(s.loop)
		sink_dispose(s, false)
		return nil, .Unavailable
	}
	loop_obj := api.thread_loop_get_loop(s.loop)
	s.stream = api.stream_new_simple(loop_obj, "chiib-audio", props, &s.events, s)
	if s.stream == nil {
		// ownership of props may still be with caller on failure
		api.properties_free(props)
		api.thread_loop_unlock(s.loop)
		sink_dispose(s, false)
		return nil, .Unavailable
	}
	pod_ptr := rawptr(raw_data(pod_buf[:]))
	params := [1]rawptr{pod_ptr}
	flags := PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS
	connect_res := api.stream_connect(s.stream, PW_DIRECTION_OUTPUT, PW_ID_ANY, flags, &params[0], 1)
	api.thread_loop_unlock(s.loop)
	if connect_res < 0 {
		sink_dispose(s, false)
		return nil, .Unavailable
	}
	if api.thread_loop_start(s.loop) < 0 {
		sink_dispose(s, false)
		return nil, .Unavailable
	}
	return s, .None
}

@(private = "file")
sink_dispose :: proc(s: ^Sink, free_struct: bool) {
	if s == nil { return }
	api := s.api
	if s.loop != nil && api != nil {
		if s.stream != nil {
			api.thread_loop_lock(s.loop)
			_ = api.stream_set_active(s.stream, false)
			_ = api.stream_disconnect(s.stream)
			api.stream_destroy(s.stream)
			api.thread_loop_unlock(s.loop)
			s.stream = nil
		}
		api.thread_loop_stop(s.loop)
		api.thread_loop_destroy(s.loop)
		s.loop = nil
	}
	a.sample_ring_free(&s.ring)
	if free_struct {
		allocator := s.allocator
		free(s, allocator)
	}
}

// sink_close stops the RT thread and stream, frees the ring, and
// releases the sink. Idempotent.
sink_close :: proc(s: ^Sink) {
	if s == nil || s.closed { return }
	s.closed = true
	sink_dispose(s, true)
}

@(private = "file")
sink_write_proc :: proc(user: rawptr, frames_f32: []f32) -> (int, a.Sink_Error) {
	s := cast(^Sink)user
	if s == nil || s.closed { return 0, .Unavailable }
	if sync.atomic_load_explicit(&s.device_error, .Acquire) != 0 { return 0, .Device_Lost }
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
	if s == nil || s.closed || s.loop == nil || s.stream == nil || s.api == nil { return .Unavailable }
	s.api.thread_loop_lock(s.loop)
	res := s.api.stream_flush(s.stream, false)
	s.api.thread_loop_unlock(s.loop)
	a.sample_ring_flush(&s.ring)
	if res < 0 { return .Unavailable }
	return .None
}

@(private = "file")
sink_pause_proc :: proc(user: rawptr) -> a.Sink_Error {
	s := cast(^Sink)user
	if s == nil || s.closed || s.loop == nil || s.stream == nil || s.api == nil { return .Unavailable }
	s.api.thread_loop_lock(s.loop)
	res := s.api.stream_set_active(s.stream, false)
	s.api.thread_loop_unlock(s.loop)
	s.paused = true
	if res < 0 { return .Unavailable }
	return .None
}

@(private = "file")
sink_resume_proc :: proc(user: rawptr) -> a.Sink_Error {
	s := cast(^Sink)user
	if s == nil || s.closed || s.loop == nil || s.stream == nil || s.api == nil { return .Unavailable }
	s.api.thread_loop_lock(s.loop)
	res := s.api.stream_set_active(s.stream, true)
	s.api.thread_loop_unlock(s.loop)
	s.paused = false
	if res < 0 { return .Unavailable }
	return .None
}

@(private = "file")
sink_clock_proc :: proc(user: rawptr) -> a.Sink_Clock {
	s := cast(^Sink)user
	if s == nil || s.closed || s.loop == nil || s.stream == nil || s.api == nil { return {} }
	t: Pw_Time
	s.api.thread_loop_lock(s.loop)
	res := s.api.stream_get_time_n(s.stream, &t, c.size_t(size_of(Pw_Time)))
	mono_now := s.api.stream_get_nsec(s.stream)
	s.api.thread_loop_unlock(s.loop)
	if res < 0 { return {} }
	consumed := sync.atomic_load_explicit(&s.consumed_media_frames, .Acquire)
	playing := sync.atomic_load_explicit(&s.streaming, .Acquire) != 0 && !s.paused
	underrunning := sync.atomic_load_explicit(&s.process_underrun, .Relaxed) != 0
	pos, valid := compute_clock_position(consumed, t, s.cfg.sample_rate, i64(mono_now), playing, underrunning)
	if !valid { return {} }
	// Encode latency so audio.sink_position_ns returns exactly pos.
	consumed_ns := (i128(consumed) * 1_000_000_000) / i128(s.cfg.sample_rate)
	latency := i64(consumed_ns - i128(pos))
	return a.Sink_Clock{
		played_frames = consumed,
		latency_ns = latency,
		sample_rate = s.cfg.sample_rate,
		valid = true,
	}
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

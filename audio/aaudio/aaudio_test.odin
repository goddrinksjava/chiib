package aaudio

import "core:testing"
import a "chiib:audio"

@(test)
test_compute_aaudio_clock_latency_and_interp :: proc(t: ^testing.T) {
	// 10 frames queued at 48 kHz = 208_333 ns raw latency, 16-frame burst
	// interpolation max = 333_333 ns; 5 ms elapsed subtracts 5_000_000.
	c := compute_aaudio_clock(
		consumed_media_frames = 1000,
		total_written_frames = 2000,
		ts_frame_pos = 1990,
		ts_time_ns = 1_000_000_000,
		mono_now_ns = 1_001_000_000,
		sample_rate = 48000,
		burst_frames = 16,
		playing = true,
		underrunning = false,
		ts_ok = true,
	)
	testing.expect(t, c.valid, "timestamp valid")
	testing.expect(t, c.played_frames == 1000)
	testing.expect(t, c.sample_rate == 48000)
	// elapsed clamped to burst interval 16/48000 s = 333_333 ns > raw latency
	// 208_333 ns, so latency clamps to zero.
	testing.expect(t, c.latency_ns == 0, "latency clamped at zero when elapsed exceeds queued")

	// 10 frames queued = 208_333 ns; elapsed 50 us reduces latency.
	c2 := compute_aaudio_clock(0, 1000, 990, 1_000_000_000, 1_000_050_000, 48000, 16, true, false, true)
	testing.expect(t, c2.valid)
	expect_lat: i64 = 208333 - 50000
	d := c2.latency_ns - expect_lat
	if d < 0 { d = -d }
	testing.expect(t, d <= 2, "interpolated latency reduced by elapsed")

	// Long timestamp gap: elapsed must subtract beyond one burst interval
	// (the old burst clamp froze media time between sparse AAudio updates).
	c_long := compute_aaudio_clock(0, 2000, 1000, 1_000_000_000, 1_100_000_000, 1000, 16, true, false, true)
	testing.expect(t, c_long.valid)
	testing.expect(t, c_long.latency_ns == 900_000_000, "elapsed not clamped to one burst")
	// Stalled driver timestamp: elapsed interpolation is capped at 500 ms.
	c_cap := compute_aaudio_clock(0, 1000, 0, 1_000_000_000, 3_000_000_000, 1000, 16, true, false, true)
	testing.expect(t, c_cap.valid)
	testing.expect(t, c_cap.latency_ns == 500_000_000, "elapsed interpolation capped at 500 ms")
}

@(test)
test_compute_aaudio_clock_underrun_pause_and_zero_ts :: proc(t: ^testing.T) {
	// Underrunning or paused: no interpolation subtraction.
	c := compute_aaudio_clock(10, 1000, 990, 1_000_000_000, 1_050_000_000, 48000, 16, true, true, true)
	expect_lat: i64 = (10 * 1_000_000_000) / 48000
	testing.expect(t, c.valid)
	testing.expect(t, c.latency_ns == i64(expect_lat), "underrun disables interp")
	c_pause := compute_aaudio_clock(10, 1000, 990, 1_000_000_000, 1_050_000_000, 48000, 16, false, false, true)
	testing.expect(t, c_pause.latency_ns == i64(expect_lat), "paused disables interp")
	// Backwards monotonic clock clamps elapsed to zero.
	c_back := compute_aaudio_clock(0, 1000, 990, 1_000_000_000, 999_000_000, 48000, 16, true, false, true)
	testing.expect(t, c_back.latency_ns == i64(expect_lat), "backwards time clamped to zero")
	// Zero/absent timestamp is invalid and computes no interpolation.
	c_zero := compute_aaudio_clock(5, 1000, 0, 0, 0, 48000, 16, true, false, false)
	testing.expect(t, !c_zero.valid, "zero timestamp invalid")
	testing.expect(t, c_zero.latency_ns == (1000 * 1_000_000_000) / 48000, "queued latency still computed")
	// Invalid rate guard.
	bad := compute_aaudio_clock(0, 10, 0, 0, 0, 0, 16, true, false, true)
	testing.expect(t, !bad.valid)
}

@(test)
test_aaudio_missing_library_is_unavailable :: proc(t: ^testing.T) {
	// On desktop Linux libaaudio.so is absent; the loader must return a
	// typed failure and sink_open must report .Unavailable without leaks.
	s, err := sink_open(a.sink_config_default(), context.allocator)
	testing.expect(t, err == .Unavailable, "missing libaaudio maps to Unavailable")
	testing.expect(t, s == nil, "no sink on failure")
}


@(private = "file")
Mock_AAudio_State :: struct {
	fail_low_latency: bool,
	perf_mode:        i32,
	error_cb:         AAudio_Error_Callback,
	error_user:       rawptr,
	data_cb:          AAudio_Data_Callback,
	data_user:        rawptr,
	closed:           bool,
	stopped:          bool,
}
@(private = "file")
mock_state: Mock_AAudio_State
@(private = "file")
mock_builder_byte: u8
@(private = "file")
mock_stream_byte: u8

@(private = "file")
mock_create_builder :: proc "c" (builder: ^^AAudioStreamBuilder) -> i32 {
	builder^ = cast(^AAudioStreamBuilder)cast(rawptr)&mock_builder_byte
	mock_state.perf_mode = 0
	return AAUDIO_OK
}
@(private = "file")
mock_builder_delete :: proc "c" (builder: ^AAudioStreamBuilder) -> i32 { _ = builder; return AAUDIO_OK }
@(private = "file")
mock_set_direction :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_sharing :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_perf :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; mock_state.perf_mode = v }
@(private = "file")
mock_set_usage :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_content :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_format :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_rate :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_channels :: proc "c" (b: ^AAudioStreamBuilder, v: i32) { _ = b; _ = v }
@(private = "file")
mock_set_data_cb :: proc "c" (b: ^AAudioStreamBuilder, cb: AAudio_Data_Callback, user: rawptr) {
	_ = b
	mock_state.data_cb = cb
	mock_state.data_user = user
}
@(private = "file")
mock_set_error_cb :: proc "c" (b: ^AAudioStreamBuilder, cb: AAudio_Error_Callback, user: rawptr) {
	_ = b
	mock_state.error_cb = cb
	mock_state.error_user = user
}
@(private = "file")
mock_open :: proc "c" (b: ^AAudioStreamBuilder, stream: ^^AAudioStream) -> i32 {
	_ = b
	if mock_state.fail_low_latency && mock_state.perf_mode == AAUDIO_PERFORMANCE_MODE_LOW_LATENCY {
		return -1
	}
	stream^ = cast(^AAudioStream)cast(rawptr)&mock_stream_byte
	return AAUDIO_OK
}
@(private = "file")
mock_close :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; mock_state.closed = true; return AAUDIO_OK }
@(private = "file")
mock_start :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return AAUDIO_OK }
@(private = "file")
mock_pause :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return AAUDIO_OK }
@(private = "file")
mock_flush :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return AAUDIO_OK }
@(private = "file")
mock_stop :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; mock_state.stopped = true; return AAUDIO_OK }
@(private = "file")
mock_get_state :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return 0 }
@(private = "file")
mock_wait_state :: proc "c" (s: ^AAudioStream, a: i32, b: ^i32, t: i64) -> i32 { _ = s; _ = a; _ = b; _ = t; return 0 }
@(private = "file")
mock_get_rate :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return 48000 }
@(private = "file")
mock_get_channels :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return 2 }
@(private = "file")
mock_get_format :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return AAUDIO_FORMAT_PCM_FLOAT }
@(private = "file")
mock_get_burst :: proc "c" (s: ^AAudioStream) -> i32 { _ = s; return 16 }
@(private = "file")
mock_get_written :: proc "c" (s: ^AAudioStream) -> i64 { _ = s; return 0 }
@(private = "file")
mock_get_timestamp :: proc "c" (s: ^AAudioStream, clock: i32, frame: ^i64, time: ^i64) -> i32 {
	_ = s; _ = clock; _ = frame; _ = time; return -1
}

@(private = "file")
mock_api: AAudio_Api = AAudio_Api{
	createStreamBuilder = mock_create_builder,
	builder_delete = mock_builder_delete,
	setDirection = mock_set_direction,
	setSharingMode = mock_set_sharing,
	setPerformanceMode = mock_set_perf,
	setUsage = mock_set_usage,
	setContentType = mock_set_content,
	setFormat = mock_set_format,
	setSampleRate = mock_set_rate,
	setChannelCount = mock_set_channels,
	setDataCallback = mock_set_data_cb,
	setErrorCallback = mock_set_error_cb,
	openStream = mock_open,
	stream_close = mock_close,
	requestStart = mock_start,
	requestPause = mock_pause,
	requestFlush = mock_flush,
	requestStop = mock_stop,
	getState = mock_get_state,
	waitForStateChange = mock_wait_state,
	getSampleRate = mock_get_rate,
	getChannelCount = mock_get_channels,
	getFormat = mock_get_format,
	getFramesPerBurst = mock_get_burst,
	getFramesWritten = mock_get_written,
	getTimestamp = mock_get_timestamp,
}

@(test)
test_aaudio_mock_low_latency_fallback_and_disconnect :: proc(t: ^testing.T) {
	// Low-latency open fails -> sink_open_with_api retries normal mixer.
	mock_state = Mock_AAudio_State{fail_low_latency = true}
	s, err := sink_open_with_api(&mock_api, a.sink_config_default(), context.allocator)
	testing.expect(t, err == .None && s != nil, "fallback open succeeds")
	if s == nil { return }
	testing.expect(t, !sink_low_latency(s), "opened with normal mixer mode")
	testing.expect(t, s.performance_mode == AAUDIO_PERFORMANCE_MODE_NONE, "performance mode NONE")
	testing.expect(t, mock_state.perf_mode == AAUDIO_PERFORMANCE_MODE_NONE, "builder requested NONE on retry")
	// Device disconnect latches Device_Lost and write returns it.
	testing.expect(t, mock_state.error_cb != nil, "error callback registered")
	if mock_state.error_cb != nil {
		mock_state.error_cb(cast(^AAudioStream)cast(rawptr)&mock_stream_byte, mock_state.error_user, AAUDIO_ERROR_DISCONNECTED)
	}
	testing.expect(t, sink_device_lost(s), "disconnect latches device_lost")
	iface := audio_sink(s)
	sample: [2]f32
	_, werr := iface.vt.write(iface.user, sample[:])
	testing.expect(t, werr == .Device_Lost, "write reports Device_Lost after disconnect")
	sink_close(s)
	testing.expect(t, mock_state.closed && mock_state.stopped, "close stops and closes stream")

	// Low-latency success path uses low_latency mode.
	mock_state = Mock_AAudio_State{fail_low_latency = false}
	s2, err2 := sink_open_with_api(&mock_api, a.sink_config_default(), context.allocator)
	testing.expect(t, err2 == .None && s2 != nil, "low-latency open succeeds")
	if s2 != nil {
		testing.expect(t, sink_low_latency(s2), "low-latency selected when available")
		sink_close(s2)
	}
	mock_state = {}
}

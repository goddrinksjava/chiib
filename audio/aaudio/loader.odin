package aaudio

// Runtime loader for libaaudio.so. The library is loaded once and kept
// process-resident; every required symbol is resolved before the API is
// published. Missing libraries/symbols return typed errors.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all dynlib calls
// and symbol-address casts live in this file; opaque AAudio handle types
// stay rawptr-backed and proc pointers are only called after a complete
// load succeeds.

import "core:dynlib"
import "core:fmt"
import "core:sync"

AAUDIO_LIB_NAME :: "libaaudio.so"

AAUDIO_OK :: i32(0)
AAUDIO_ERROR_DISCONNECTED :: i32(-899)

AAUDIO_DIRECTION_OUTPUT :: i32(0)
AAUDIO_SHARING_MODE_SHARED :: i32(1)
AAUDIO_PERFORMANCE_MODE_NONE :: i32(10)
AAUDIO_PERFORMANCE_MODE_LOW_LATENCY :: i32(12)
AAUDIO_USAGE_MEDIA :: i32(1)
AAUDIO_CONTENT_TYPE_MOVIE :: i32(3)
AAUDIO_FORMAT_PCM_FLOAT :: i32(2)
AAUDIO_CALLBACK_RESULT_CONTINUE :: i32(0)

CLOCK_MONOTONIC :: i32(1)

AAudioStream :: struct {}
AAudioStreamBuilder :: struct {}

AAudio_Data_Callback :: #type proc "c" (stream: ^AAudioStream, user: rawptr, audio_data: rawptr, num_frames: i32) -> i32
AAudio_Error_Callback :: #type proc "c" (stream: ^AAudioStream, user: rawptr, error: i32)

AAudio_Api :: struct {
	library: rawptr,

	createStreamBuilder:      proc "c" (builder: ^^AAudioStreamBuilder) -> i32,
	builder_delete:           proc "c" (builder: ^AAudioStreamBuilder) -> i32,
	setDirection:             proc "c" (builder: ^AAudioStreamBuilder, direction: i32),
	setSharingMode:           proc "c" (builder: ^AAudioStreamBuilder, mode: i32),
	setPerformanceMode:       proc "c" (builder: ^AAudioStreamBuilder, mode: i32),
	setUsage:                 proc "c" (builder: ^AAudioStreamBuilder, usage: i32),
	setContentType:           proc "c" (builder: ^AAudioStreamBuilder, content_type: i32),
	setFormat:                proc "c" (builder: ^AAudioStreamBuilder, format: i32),
	setSampleRate:            proc "c" (builder: ^AAudioStreamBuilder, sample_rate: i32),
	setChannelCount:          proc "c" (builder: ^AAudioStreamBuilder, channel_count: i32),
	setDataCallback:          proc "c" (builder: ^AAudioStreamBuilder, callback: AAudio_Data_Callback, user: rawptr),
	setErrorCallback:         proc "c" (builder: ^AAudioStreamBuilder, callback: AAudio_Error_Callback, user: rawptr),
	openStream:               proc "c" (builder: ^AAudioStreamBuilder, stream: ^^AAudioStream) -> i32,
	stream_close:             proc "c" (stream: ^AAudioStream) -> i32,
	requestStart:             proc "c" (stream: ^AAudioStream) -> i32,
	requestPause:             proc "c" (stream: ^AAudioStream) -> i32,
	requestFlush:             proc "c" (stream: ^AAudioStream) -> i32,
	requestStop:              proc "c" (stream: ^AAudioStream) -> i32,
	getState:                 proc "c" (stream: ^AAudioStream) -> i32,
	waitForStateChange:       proc "c" (stream: ^AAudioStream, input_state: i32, next_state: ^i32, timeout_ns: i64) -> i32,
	getSampleRate:            proc "c" (stream: ^AAudioStream) -> i32,
	getChannelCount:          proc "c" (stream: ^AAudioStream) -> i32,
	getFormat:                proc "c" (stream: ^AAudioStream) -> i32,
	getFramesPerBurst:        proc "c" (stream: ^AAudioStream) -> i32,
	getFramesWritten:         proc "c" (stream: ^AAudioStream) -> i64,
	getTimestamp:             proc "c" (stream: ^AAudioStream, clock_id: i32, frame_pos: ^i64, time_ns: ^i64) -> i32,
}

Load_Error :: enum u8 { None, Missing_Library, Missing_Symbol }

@(private = "file")
api: AAudio_Api
@(private = "file")
api_ready: bool
@(private = "file")
api_mutex: sync.Mutex
@(private = "file")
diag_buf: [384]u8
@(private = "file")
diag_len: int

@(private = "file")
set_diag :: proc(format: string, args: ..any) {
	s := fmt.bprintf(diag_buf[:], format, ..args)
	diag_len = len(s)
}

// load_diagnostic returns the human-readable reason for the last load
// failure (empty after success).
load_diagnostic :: proc() -> string {
	return string(diag_buf[:diag_len])
}

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, found := dynlib.symbol_address(lib, name)
	if !found { return false }
	field^ = cast(T)ptr
	return true
}

// load_library loads libaaudio.so and resolves the complete AAudio surface
// used by the sink. Successful loads stay process-resident; failures are
// not cached and return a typed error.
load_library :: proc() -> (result: ^AAudio_Api, err: Load_Error, diagnostic: string) {
	sync.mutex_lock(&api_mutex)
	defer sync.mutex_unlock(&api_mutex)
	if api_ready { return &api, .None, "" }
	lib, ok := dynlib.load_library(AAUDIO_LIB_NAME)
	if !ok {
		set_diag("aaudio: could not load %s", AAUDIO_LIB_NAME)
		return nil, .Missing_Library, load_diagnostic()
	}
	next: AAudio_Api
	next.library = rawptr(lib)
	missing: string
	fail_sym :: proc(name: string) {
		set_diag("aaudio: missing symbol %s", name)
	}
	if !resolve(&next.createStreamBuilder, lib, "AAudio_createStreamBuilder") { missing = "AAudio_createStreamBuilder" }
	if missing == "" && !resolve(&next.builder_delete, lib, "AAudioStreamBuilder_delete") { missing = "AAudioStreamBuilder_delete" }
	if missing == "" && !resolve(&next.setDirection, lib, "AAudioStreamBuilder_setDirection") { missing = "AAudioStreamBuilder_setDirection" }
	if missing == "" && !resolve(&next.setSharingMode, lib, "AAudioStreamBuilder_setSharingMode") { missing = "AAudioStreamBuilder_setSharingMode" }
	if missing == "" && !resolve(&next.setPerformanceMode, lib, "AAudioStreamBuilder_setPerformanceMode") { missing = "AAudioStreamBuilder_setPerformanceMode" }
	if missing == "" && !resolve(&next.setUsage, lib, "AAudioStreamBuilder_setUsage") { missing = "AAudioStreamBuilder_setUsage" }
	if missing == "" && !resolve(&next.setContentType, lib, "AAudioStreamBuilder_setContentType") { missing = "AAudioStreamBuilder_setContentType" }
	if missing == "" && !resolve(&next.setFormat, lib, "AAudioStreamBuilder_setFormat") { missing = "AAudioStreamBuilder_setFormat" }
	if missing == "" && !resolve(&next.setSampleRate, lib, "AAudioStreamBuilder_setSampleRate") { missing = "AAudioStreamBuilder_setSampleRate" }
	if missing == "" && !resolve(&next.setChannelCount, lib, "AAudioStreamBuilder_setChannelCount") { missing = "AAudioStreamBuilder_setChannelCount" }
	if missing == "" && !resolve(&next.setDataCallback, lib, "AAudioStreamBuilder_setDataCallback") { missing = "AAudioStreamBuilder_setDataCallback" }
	if missing == "" && !resolve(&next.setErrorCallback, lib, "AAudioStreamBuilder_setErrorCallback") { missing = "AAudioStreamBuilder_setErrorCallback" }
	if missing == "" && !resolve(&next.openStream, lib, "AAudioStreamBuilder_openStream") { missing = "AAudioStreamBuilder_openStream" }
	if missing == "" && !resolve(&next.stream_close, lib, "AAudioStream_close") { missing = "AAudioStream_close" }
	if missing == "" && !resolve(&next.requestStart, lib, "AAudioStream_requestStart") { missing = "AAudioStream_requestStart" }
	if missing == "" && !resolve(&next.requestPause, lib, "AAudioStream_requestPause") { missing = "AAudioStream_requestPause" }
	if missing == "" && !resolve(&next.requestFlush, lib, "AAudioStream_requestFlush") { missing = "AAudioStream_requestFlush" }
	if missing == "" && !resolve(&next.requestStop, lib, "AAudioStream_requestStop") { missing = "AAudioStream_requestStop" }
	if missing == "" && !resolve(&next.getState, lib, "AAudioStream_getState") { missing = "AAudioStream_getState" }
	if missing == "" && !resolve(&next.waitForStateChange, lib, "AAudioStream_waitForStateChange") { missing = "AAudioStream_waitForStateChange" }
	if missing == "" && !resolve(&next.getSampleRate, lib, "AAudioStream_getSampleRate") { missing = "AAudioStream_getSampleRate" }
	if missing == "" && !resolve(&next.getChannelCount, lib, "AAudioStream_getChannelCount") { missing = "AAudioStream_getChannelCount" }
	if missing == "" && !resolve(&next.getFormat, lib, "AAudioStream_getFormat") { missing = "AAudioStream_getFormat" }
	if missing == "" && !resolve(&next.getFramesPerBurst, lib, "AAudioStream_getFramesPerBurst") { missing = "AAudioStream_getFramesPerBurst" }
	if missing == "" && !resolve(&next.getFramesWritten, lib, "AAudioStream_getFramesWritten") { missing = "AAudioStream_getFramesWritten" }
	if missing == "" && !resolve(&next.getTimestamp, lib, "AAudioStream_getTimestamp") { missing = "AAudioStream_getTimestamp" }
	if missing != "" {
		fail_sym(missing)
		dynlib.unload_library(lib)
		return nil, .Missing_Symbol, load_diagnostic()
	}
	api = next
	api_ready = true
	return &api, .None, ""
}

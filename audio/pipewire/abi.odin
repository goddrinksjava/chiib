package pipewire

// Minimal C ABI mirrors for PipeWire/SPA 1.x. Every struct size and field
// offset is asserted in pipewire_test.odin and scripts/verify-abi.c.
//
// INVARIANT (contained unsafe): these layouts mirror the system PipeWire
// headers exactly; only fields read or written by the sink are present.
// Changes here must update verify-abi.c in the same change.

import "core:c"

@(private)
Pw_Thread_Loop :: distinct struct{}
@(private)
Pw_Stream :: distinct struct{}
@(private)
Pw_Properties :: distinct struct{}

// Spa_Fraction mirrors struct spa_fraction (8 B).
Spa_Fraction :: struct {
	num:   u32,
	denom: u32,
}

// Spa_Hook mirrors struct spa_hook (48 B, opaque to callers).
Spa_Hook :: struct {
	next:    rawptr,
	prev:    rawptr,
	funcs:   rawptr,
	data:    rawptr,
	removed: rawptr,
	priv:    rawptr,
}

// Spa_Chunk mirrors struct spa_chunk (16 B).
Spa_Chunk :: struct {
	offset: u32,
	size:   u32,
	stride: i32,
	flags:  i32,
}

// Spa_Data mirrors struct spa_data (40 B).
Spa_Data :: struct {
	type:      u32,
	flags:     u32,
	fd:        i64,
	mapoffset: u32,
	maxsize:   u32,
	data:      rawptr,
	chunk:     ^Spa_Chunk,
}

// Spa_Buffer mirrors struct spa_buffer (24 B).
Spa_Buffer :: struct {
	n_metas: u32,
	n_datas: u32,
	metas:   rawptr,
	datas:   [^]Spa_Data,
}

// Pw_Buffer mirrors struct pw_buffer (40 B).
Pw_Buffer :: struct {
	buffer:    ^Spa_Buffer,
	user_data: rawptr,
	size:      u64,
	requested: u64,
	time:      u64,
}

// Pw_Time mirrors struct pw_time (64 B).
Pw_Time :: struct {
	now:            i64,
	rate:           Spa_Fraction,
	ticks:          u64,
	delay:          i64,
	queued:         u64,
	buffered:       u64,
	queued_buffers: u32,
	avail_buffers:  u32,
	size:           u64,
}

// Pw_Stream_Events mirrors struct pw_stream_events version 2 (96 B).
// Slot ordering through process at slot 8 is part of the ABI.
Pw_Stream_Events :: struct {
	version:       u32,
	destroy:       proc "c" (data: rawptr),
	state_changed: proc "c" (data: rawptr, old: i32, state: i32, error: cstring),
	control_info:  proc "c" (data: rawptr, id: u32, control: rawptr),
	io_changed:    proc "c" (data: rawptr, id: u32, area: rawptr, size: u32),
	param_changed: proc "c" (data: rawptr, id: u32, param: rawptr),
	add_buffer:    proc "c" (data: rawptr, buffer: ^Pw_Buffer),
	remove_buffer: proc "c" (data: rawptr, buffer: ^Pw_Buffer),
	process:       proc "c" (data: rawptr),
	drained:       proc "c" (data: rawptr),
	command:       proc "c" (data: rawptr, command: rawptr),
	trigger_done:  proc "c" (data: rawptr),
}

Pw_Api :: struct {
	// Loaded process-resident library handle.
	library:                rawptr,
	init:                   proc "c" (argc: ^c.int, argv: ^^cstring),
	get_library_version:    proc "c" () -> cstring,
	properties_new_string:  proc "c" (args: cstring) -> ^Pw_Properties,
	properties_free:        proc "c" (props: ^Pw_Properties),
	thread_loop_new:        proc "c" (name: cstring, props: rawptr) -> ^Pw_Thread_Loop,
	thread_loop_destroy:    proc "c" (loop: ^Pw_Thread_Loop),
	thread_loop_start:      proc "c" (loop: ^Pw_Thread_Loop) -> c.int,
	thread_loop_stop:       proc "c" (loop: ^Pw_Thread_Loop),
	thread_loop_lock:       proc "c" (loop: ^Pw_Thread_Loop),
	thread_loop_unlock:     proc "c" (loop: ^Pw_Thread_Loop),
	thread_loop_get_loop:   proc "c" (loop: ^Pw_Thread_Loop) -> rawptr,
	stream_new_simple:      proc "c" (loop: rawptr, name: cstring, props: ^Pw_Properties, events: ^Pw_Stream_Events, data: rawptr) -> ^Pw_Stream,
	stream_connect:         proc "c" (stream: ^Pw_Stream, direction: i32, target_id: u32, flags: i32, params: ^rawptr, n_params: u32) -> c.int,
	stream_disconnect:      proc "c" (stream: ^Pw_Stream) -> c.int,
	stream_destroy:         proc "c" (stream: ^Pw_Stream),
	stream_set_active:      proc "c" (stream: ^Pw_Stream, active: bool) -> c.int,
	stream_flush:           proc "c" (stream: ^Pw_Stream, drain: bool) -> c.int,
	stream_dequeue_buffer:  proc "c" (stream: ^Pw_Stream) -> ^Pw_Buffer,
	stream_queue_buffer:    proc "c" (stream: ^Pw_Stream, buffer: ^Pw_Buffer) -> c.int,
	stream_get_time_n:      proc "c" (stream: ^Pw_Stream, time: ^Pw_Time, size: c.size_t) -> c.int,
	stream_get_nsec:        proc "c" (stream: ^Pw_Stream) -> u64,
}

// Protocol/SPA constants mirrored from PipeWire 1.x / SPA 0.2 headers.
SPA_TYPE_OBJECT_Format :: u32(262147)
SPA_PARAM_EnumFormat :: u32(3)
SPA_MEDIA_TYPE_audio :: u32(1)
SPA_MEDIA_SUBTYPE_raw :: u32(1)
SPA_FORMAT_mediaType :: u32(1)
SPA_FORMAT_mediaSubtype :: u32(2)
SPA_FORMAT_AUDIO_format :: u32(65537)
SPA_FORMAT_AUDIO_rate :: u32(65539)
SPA_FORMAT_AUDIO_channels :: u32(65540)
SPA_AUDIO_FORMAT_F32_LE :: u32(283)
SPA_POD_TYPE_Id :: u32(3)
SPA_POD_TYPE_Int :: u32(4)
SPA_POD_TYPE_Object :: u32(15)
PW_DIRECTION_OUTPUT :: i32(1)
PW_ID_ANY :: u32(0xffffffff)
PW_STREAM_FLAG_AUTOCONNECT :: i32(1 << 0)
PW_STREAM_FLAG_MAP_BUFFERS :: i32(1 << 2)
PW_STREAM_FLAG_RT_PROCESS :: i32(1 << 4)
PW_STREAM_STATE_ERROR :: i32(-1)
PW_STREAM_STATE_STREAMING :: i32(3)
PW_VERSION_STREAM_EVENTS :: u32(2)

package video

// Synchronous frame source seam shared by decoders. One decode_step
// yields interleaved video, audio, or EOF — matching container demux
// without hidden packet queues. Borrowed views are valid only until the
// next decode_step/seek/close call.

import img "chiib:images"

// Decode_Error is the typed decode failure set. Unsupported_Codec is an
// expected environment failure (e.g. HEVC disabled on ffmpeg-free).
Decode_Error :: enum u8 {
	None,
	Open_Failed,
	No_Streams,
	Unsupported_Codec,
	Invalid_Data,
	Seek_Failed,
	Alloc_Failed,
	Closed,
}

// Step_Kind names what one decode_step produced.
Step_Kind :: enum u8 {
	Video,
	Audio,
	Eof,
}

// Media_Info describes the opened stream. duration_ns is < 0 when
// unknown/live; sar defaults to 1:1 when <= 0.
Media_Info :: struct {
	duration_ns: i64,
	has_video:   bool,
	has_audio:   bool,
	width, height: i32,
	sar_num:     i32,
	sar_den:     i32,
	fps_num:     i32,
	fps_den:     i32,
	sample_rate: i32,
	channels:    i32,
}

// Video_Frame_View borrows one decoded YUV frame until the next
// decode_step/seek/close call.
Video_Frame_View :: struct {
	pts_ns:      i64,
	duration_ns: i64,
	sar_num:     i32,
	sar_den:     i32,
	yuv:         img.YUV_Frame,
}

// Audio_Chunk_View borrows interleaved f32 samples until the next
// decode_step/seek/close call.
Audio_Chunk_View :: struct {
	pts_ns:      i64,
	sample_rate: i32,
	channels:    i32,
	samples_f32: []f32,
}

// Step_Result carries the single item produced by one decode_step; only
// the field matching `kind` is meaningful.
Step_Result :: struct {
	kind:  Step_Kind,
	video: Video_Frame_View,
	audio: Audio_Chunk_View,
}

// Frame_Source_Proc is the decoder vtable. `decode_step` is
// synchronous and non-reentrant; views borrow decoder-owned storage.
Frame_Source_Proc :: struct {
	info:        proc(user: rawptr) -> Media_Info,
	decode_step: proc(user: rawptr) -> (Step_Result, Decode_Error),
	seek:        proc(user: rawptr, target_ns: i64) -> Decode_Error,
	close:       proc(user: rawptr),
}

// Frame_Source is a type-erased decoder handle.
Frame_Source :: struct {
	user: rawptr,
	vt:   ^Frame_Source_Proc,
}

package ffmpeg

// Synchronous FFmpeg 9.x decoder implementing video.Frame_Source.
// One decode_step drains decoder frames before reading the next packet;
// on container EOF it flushes active decoders and swr delay, then
// returns Eof. Video frames in Yuv420p/Nv12/P010/Yuv420p10 pass
// zero-copy; other formats repack through a cached SwsContext. Audio is
// resampled to the configured interleaved F32 target.
//
// INVARIANT (contained unsafe): every libav* call, pointer cast, and
// borrowed ABI view stays in this file; raw pointers from FFmpeg are
// validated for nil before dereference and all allocated contexts are
// freed in decoder_dispose.

import "core:c"
import "core:mem"
import "core:strings"
import img "chiib:images"
import "chiib:video"

// Audio_Target selects the interleaved F32 output format (zero fields
// default to 48000 Hz stereo).
Audio_Target :: struct {
	sample_rate: i32,
	channels:    i32,
}

target_audio_default :: proc() -> Audio_Target {
	return Audio_Target{sample_rate = 48000, channels = 2}
}

PREROLL_MAX_SKIP :: 600

Decoder :: struct {
	lib:       ^Lib,
	allocator: mem.Allocator,
	target:    Audio_Target,

	fmt:             ^AVFormatContext,
	video_stream:    ^AVStream,
	audio_stream:    ^AVStream,
	video_idx:       c.int,
	audio_idx:       c.int,
	video_ctx:       ^AVCodecContext,
	audio_ctx:       ^AVCodecContext,
	video_frame:     ^AVFrame,
	audio_frame:     ^AVFrame,
	packet:          ^AVPacket,
	swr:             ^SwrContext,
	out_layout:      AVChannelLayout,
	audio_out:       [dynamic]f32,
	info:            video.Media_Info,
	has_video:       bool,
	has_audio:       bool,

	// decode state machine
	sent_stream:      i32, // -1 none, 0 video, 1 audio
	eof_input:        bool,
	video_eof:        bool,
	audio_eof:        bool,
	video_flush_sent: bool,
	audio_flush_sent: bool,
	swr_flushed:      bool,
	video_borrowed:   bool,
	audio_flush_pts_ns: i64,

	// seek preroll
	preroll_active:   bool,
	preroll_target_ns: i64,
	preroll_skipped:  int,

	// sws repack staging
	sws:          ^SwsContext,
	sws_src_fmt:  c.int,
	sws_w:        i32,
	sws_h:        i32,
	sws_dst_fmt:  c.int,
	sws_buf:      []u8,
	sws_y_stride: i32,
	sws_uv_stride: i32,

	// timestamp fallback
	video_last_pts_ns: i64,
	video_last_dur_ns: i64,
	audio_last_pts_ns: i64,
	closed:            bool,
}

@(private = "file")
aligned64 :: proc(v: i32) -> i32 {
	return (v + 63) & ~i32(63)
}

@(private = "file")
pts_to_ns :: proc(ts: i64, tb: AVRational) -> i64 {
	if ts == AV_NOPTS_VALUE || tb.den <= 0 { return AV_NOPTS_VALUE }
	val := (i128(ts) * 1_000_000_000 * i128(tb.num)) / i128(tb.den)
	if val > i128(max(i64)) { return max(i64) }
	if val < i128(min(i64)) { return min(i64) }
	return i64(val)
}

@(private = "file")
primaries_from_ffmpeg :: proc(v: c.int) -> img.Primaries {
	switch v {
	case AVCOL_PRI_BT2020: return .Bt2020
	case AVCOL_PRI_SMPTE432: return .P3
	case AVCOL_PRI_SMPTE170M: return .Bt601_Ntsc
	case AVCOL_PRI_BT470BG: return .Bt601_Pal
	case AVCOL_PRI_BT709: return .Bt709
	}
	return .Bt709
}

@(private = "file")
trc_from_ffmpeg :: proc(v: c.int) -> img.Trc {
	switch v {
	case AVCOL_TRC_LINEAR: return .Linear
	case AVCOL_TRC_IEC61966_2_1: return .Srgb
	case AVCOL_TRC_SMPTE2084: return .Pq
	case AVCOL_TRC_ARIB_STD_B67: return .Hlg
	case AVCOL_TRC_BT709, AVCOL_TRC_SMPTE170M, AVCOL_TRC_BT2020_10, AVCOL_TRC_BT2020_12:
		return .Bt1886
	}
	return .Bt1886
}

@(private = "file")
matrix_from_ffmpeg :: proc(v: c.int, height: i32) -> img.Yuv_Matrix {
	switch v {
	case AVCOL_SPC_BT470BG, AVCOL_SPC_SMPTE170M: return .Bt601
	case AVCOL_SPC_BT2020_NCL: return .Bt2020_Ncl
	case AVCOL_SPC_BT709: return .Bt709
	}
	if height <= 576 { return .Bt601 }
	return .Bt709
}

@(private = "file")
merge_color_range :: proc(frame_v, par_v: c.int, format: c.int) -> img.Color_Range {
	if format == AV_PIX_FMT_YUVJ420P { return .Full }
	v := frame_v
	if v == AVCOL_RANGE_UNSPECIFIED { v = par_v }
	if v == AVCOL_RANGE_JPEG { return .Full }
	return .Limited
}

@(private = "file")
merge_pri :: proc(frame_v, par_v: c.int) -> c.int {
	v := frame_v
	if v == 2 || v == 0 { v = par_v }
	if v == 2 || v == 0 { return AVCOL_PRI_BT709 }
	return v
}

@(private = "file")
merge_trc :: proc(frame_v, par_v: c.int) -> c.int {
	v := frame_v
	if v == 2 || v == 0 { v = par_v }
	if v == 2 || v == 0 { return AVCOL_TRC_BT709 }
	return v
}

@(private = "file")
merge_space :: proc(frame_v, par_v: c.int) -> c.int {
	v := frame_v
	if v == 2 { v = par_v }
	if v == 2 { return 2 }
	return v
}

@(private = "file")
merge_range :: proc(frame_v, par_v: c.int) -> c.int {
	v := frame_v
	if v == AVCOL_RANGE_UNSPECIFIED { v = par_v }
	return v
}

// decoder_dispose releases all FFmpeg contexts, frames, staging and the
// Decoder struct. Idempotent through nil checks.
@(private = "file")
decoder_dispose :: proc(d: ^Decoder) {
	if d == nil { return }
	lib := d.lib
	if lib != nil {
		if d.swr != nil { lib.swr_free(&d.swr) }
		if d.has_audio { lib.av_channel_layout_uninit(&d.out_layout) }
		if d.sws != nil { lib.sws_freeContext(d.sws); d.sws = nil }
		if d.video_frame != nil { lib.av_frame_free(&d.video_frame) }
		if d.audio_frame != nil { lib.av_frame_free(&d.audio_frame) }
		if d.packet != nil { lib.av_packet_free(&d.packet) }
		if d.video_ctx != nil { lib.avcodec_free_context(&d.video_ctx) }
		if d.audio_ctx != nil { lib.avcodec_free_context(&d.audio_ctx) }
		if d.fmt != nil { lib.avformat_close_input(&d.fmt) }
	}
	if d.sws_buf != nil { delete(d.sws_buf, d.allocator) }
	delete(d.audio_out)
	allocator := d.allocator
	free(d, allocator)
}

@(private = "file")
open_codec :: proc(d: ^Decoder, idx: c.int, is_video: bool) -> video.Decode_Error {
	stream := d.fmt.streams[u32(idx)]
	if stream == nil || stream.codecpar == nil { return .Invalid_Data }
	par := stream.codecpar
	codec := d.lib.avcodec_find_decoder(par.codec_id)
	if codec == nil { return .Unsupported_Codec }
	ctx := d.lib.avcodec_alloc_context3(codec)
	if ctx == nil { return .Alloc_Failed }
	if d.lib.avcodec_parameters_to_context(ctx, par) < 0 {
		d.lib.avcodec_free_context(&ctx)
		return .Invalid_Data
	}
	// Give the decoder the stream timebase so FFmpeg can adjust frame
	// timestamps for Opus pre-skip/discard-padding instead of warning.
	if stream.time_base.num > 0 && stream.time_base.den > 0 {
		if d.lib.av_opt_set_q(rawptr(ctx), "pkt_timebase", stream.time_base, 0) < 0 {
			d.lib.avcodec_free_context(&ctx)
			return .Open_Failed
		}
	}
	if d.lib.avcodec_open2(ctx, codec, nil) < 0 {
		d.lib.avcodec_free_context(&ctx)
		return .Open_Failed
	}
	if is_video {
		d.video_stream = stream
		d.video_ctx = ctx
	} else {
		d.audio_stream = stream
		d.audio_ctx = ctx
	}
	return .None
}

// open opens `path`, selects the best video and audio streams
// independently, opens their decoders (missing decoders map to
// Unsupported_Codec), and configures swresample for the target audio
// format. Returns a Decoder implementing video.Frame_Source.
open :: proc(lib: ^Lib, path: string, target: Audio_Target = {}, allocator := context.allocator) -> (^Decoder, video.Decode_Error) {
	if lib == nil || path == "" { return nil, .Open_Failed }
	tgt := target
	if tgt.sample_rate <= 0 { tgt.sample_rate = 48000 }
	if tgt.channels <= 0 { tgt.channels = 2 }
	d := new(Decoder, allocator)
	if d == nil { return nil, .Alloc_Failed }
	d^ = Decoder{
		lib = lib,
		allocator = allocator,
		target = tgt,
		video_idx = -1,
		audio_idx = -1,
		sent_stream = -1,
		video_eof = true,
		audio_eof = true,
		swr_flushed = true,
		video_last_pts_ns = AV_NOPTS_VALUE,
		audio_last_pts_ns = AV_NOPTS_VALUE,
	}
	cpath := strings.clone_to_cstring(path, allocator)
	defer delete(cpath, allocator)
	fmt: ^AVFormatContext
	open_res := lib.avformat_open_input(&fmt, cpath, nil, nil)
	if open_res < 0 || fmt == nil {
		if fmt != nil { lib.avformat_close_input(&fmt) }
		free(d, allocator)
		return nil, .Open_Failed
	}
	d.fmt = fmt
	if lib.avformat_find_stream_info(fmt, nil) < 0 {
		decoder_dispose(d)
		return nil, .Open_Failed
	}
	v_idx := lib.av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
	if v_idx < 0 { v_idx = -1 }
	a_idx := lib.av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
	if a_idx < 0 { a_idx = -1 }
	if v_idx < 0 && a_idx < 0 {
		decoder_dispose(d)
		return nil, .No_Streams
	}
	d.video_idx = v_idx
	d.audio_idx = a_idx
	d.has_video = v_idx >= 0
	d.has_audio = a_idx >= 0
	if d.has_video {
		if err := open_codec(d, v_idx, true); err != .None {
			decoder_dispose(d)
			return nil, err
		}
	}
	if d.has_audio {
		if err := open_codec(d, a_idx, false); err != .None {
			decoder_dispose(d)
			return nil, err
		}
	}
	// Frames and packet.
	if d.has_video {
		d.video_frame = lib.av_frame_alloc()
		if d.video_frame == nil { decoder_dispose(d); return nil, .Alloc_Failed }
	}
	if d.has_audio {
		d.audio_frame = lib.av_frame_alloc()
		if d.audio_frame == nil { decoder_dispose(d); return nil, .Alloc_Failed }
	}
	d.packet = lib.av_packet_alloc()
	if d.packet == nil { decoder_dispose(d); return nil, .Alloc_Failed }

	// Audio resampler to target interleaved F32.
	if d.has_audio {
		par := d.audio_stream.codecpar
		if par == nil || par.ch_layout.nb_channels <= 0 || par.format < 0 || par.sample_rate <= 0 {
			decoder_dispose(d)
			return nil, .Invalid_Data
		}
		lib.av_channel_layout_default(&d.out_layout, c.int(tgt.channels))
		swr := d.swr
		res := lib.swr_alloc_set_opts2(
			&swr,
			&d.out_layout, AV_SAMPLE_FMT_FLT, c.int(tgt.sample_rate),
			&par.ch_layout, par.format, par.sample_rate,
			0, nil,
		)
		d.swr = swr
		if res < 0 || d.swr == nil { decoder_dispose(d); return nil, .Open_Failed }
		if lib.swr_init(d.swr) < 0 { decoder_dispose(d); return nil, .Open_Failed }
		d.audio_out.allocator = allocator
	}

	// Media_Info.
	info: video.Media_Info
	info.duration_ns = -1
	if fmt.duration > 0 {
		info.duration_ns = fmt.duration * 1000 // AV_TIME_BASE us -> ns
	}
	info.has_video = d.has_video
	info.has_audio = d.has_audio
	if d.has_video {
		par := d.video_stream.codecpar
		info.width = par.width
		info.height = par.height
		sar := d.video_stream.sample_aspect_ratio
		if sar.num <= 0 || sar.den <= 0 { sar = par.sample_aspect_ratio }
		if sar.num <= 0 || sar.den <= 0 { sar = AVRational{1, 1} }
		info.sar_num = sar.num
		info.sar_den = sar.den
		fps := d.video_stream.avg_frame_rate
		if fps.num <= 0 || fps.den <= 0 { fps = par.framerate }
		info.fps_num = fps.num
		info.fps_den = fps.den
	}
	if d.has_audio {
		par := d.audio_stream.codecpar
		info.sample_rate = par.sample_rate
		info.channels = par.ch_layout.nb_channels
	}
	d.info = info
	d.video_eof = !d.has_video
	d.audio_eof = !d.has_audio
	d.swr_flushed = !d.has_audio
	return d, .None
}

// as_frame_source returns the video.Frame_Source vtable handle for `d`.
// The source borrows `d`; close through the vt frees the Decoder.
as_frame_source :: proc(d: ^Decoder) -> video.Frame_Source {
	return video.Frame_Source{user = d, vt = &decoder_procs}
}

// decoder_close frees the decoder and all FFmpeg resources.
decoder_close :: proc(d: ^Decoder) {
	if d == nil || d.closed { return }
	d.closed = true
	decoder_dispose(d)
}

@(private = "file")
decoder_info_proc :: proc(user: rawptr) -> video.Media_Info {
	d := cast(^Decoder)user
	if d == nil { return {} }
	return d.info
}

@(private = "file")
decoder_close_proc :: proc(user: rawptr) {
	decoder_close(cast(^Decoder)user)
}

@(private = "file")
frame_pts_ns :: proc(d: ^Decoder, frame: ^AVFrame, is_video: bool) -> (pts_ns: i64, dur_ns: i64) {
	tb: AVRational
	if is_video { tb = d.video_stream.time_base } else { tb = d.audio_stream.time_base }
	ts := frame.best_effort_timestamp
	if ts == AV_NOPTS_VALUE { ts = frame.pts }
	if ts == AV_NOPTS_VALUE {
		if is_video {
			if d.video_last_pts_ns != AV_NOPTS_VALUE {
				pts_ns = d.video_last_pts_ns + d.video_last_dur_ns
			} else {
				pts_ns = 0
			}
		} else {
			if d.audio_last_pts_ns != AV_NOPTS_VALUE {
				pts_ns = d.audio_last_pts_ns
			} else {
				pts_ns = 0
			}
		}
	} else {
		pts_ns = pts_to_ns(ts, tb)
		if pts_ns == AV_NOPTS_VALUE { pts_ns = 0 }
	}
	if is_video {
		if frame.duration > 0 {
			dur_ns = pts_to_ns(frame.duration, tb)
			if dur_ns == AV_NOPTS_VALUE || dur_ns < 0 { dur_ns = 0 }
		} else {
			fps := d.video_stream.avg_frame_rate
			if fps.num > 0 && fps.den > 0 {
				dur_ns = i64((i128(1_000_000_000) * i128(fps.den)) / i128(fps.num))
			}
		}
		d.video_last_pts_ns = pts_ns
		d.video_last_dur_ns = dur_ns
	} else {
		d.audio_last_pts_ns = pts_ns + i64((i128(frame.nb_samples) * 1_000_000_000) / i128(d.audio_stream.codecpar.sample_rate))
	}
	return pts_ns, dur_ns
}

@(private = "file")
build_yuv_view :: proc(d: ^Decoder, frame: ^AVFrame, yuv: ^img.YUV_Frame) -> video.Decode_Error {
	w := frame.width
	h := frame.height
	if w <= 0 || h <= 0 { return .Invalid_Data }
	par := d.video_stream.codecpar
	cw := (w + 1) / 2
	ch := (h + 1) / 2
	pri_v := merge_pri(frame.color_primaries, par.color_primaries)
	trc_v := merge_trc(frame.color_trc, par.color_trc)
	space_v := merge_space(frame.colorspace, par.color_space)
	range_v := merge_range(frame.color_range, par.color_range)
	yuv.w = w
	yuv.h = h
	yuv.primaries = primaries_from_ffmpeg(pri_v)
	yuv.trc = trc_from_ffmpeg(trc_v)
	yuv.yuv_matrix = matrix_from_ffmpeg(space_v, h)
	yuv.color_range = merge_color_range(range_v, par.color_range, frame.format)
	fill_plane :: proc(planes: ^[3][^]u8, linesize: ^[3]i32, pbytes: ^[3]int, p: int, rows: i32, row_bytes: i32, ptr: rawptr, ls: c.int) -> bool {
		if ptr == nil || ls == 0 { return false }
		abs_ls := ls < 0 ? -ls : ls
		if abs_ls < row_bytes { return false }
		planes[p] = cast([^]u8)ptr
		linesize[p] = i32(ls)
		pbytes[p] = int(rows) * int(abs_ls)
		return true
	}
	switch frame.format {
	case AV_PIX_FMT_YUV420P, AV_PIX_FMT_YUVJ420P:
		yuv.format = .Yuv420p
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 0, h, w, frame.data[0], frame.linesize[0]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 1, ch, cw, frame.data[1], frame.linesize[1]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 2, ch, cw, frame.data[2], frame.linesize[2]) { return .Invalid_Data }
		return .None
	case AV_PIX_FMT_NV12:
		yuv.format = .Nv12
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 0, h, w, frame.data[0], frame.linesize[0]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 1, ch, cw * 2, frame.data[1], frame.linesize[1]) { return .Invalid_Data }
		yuv.plane_bytes[2] = 0
		return .None
	case AV_PIX_FMT_P010LE:
		yuv.format = .P010
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 0, h, w * 2, frame.data[0], frame.linesize[0]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 1, ch, cw * 4, frame.data[1], frame.linesize[1]) { return .Invalid_Data }
		yuv.plane_bytes[2] = 0
		return .None
	case AV_PIX_FMT_YUV420P10LE:
		yuv.format = .Yuv420p10
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 0, h, w * 2, frame.data[0], frame.linesize[0]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 1, ch, cw * 2, frame.data[1], frame.linesize[1]) { return .Invalid_Data }
		if !fill_plane(&yuv.planes, &yuv.linesize, &yuv.plane_bytes, 2, ch, cw * 2, frame.data[2], frame.linesize[2]) { return .Invalid_Data }
		return .None
	}
	// Format repack via cached SwsContext into planar YUV420P (or P10).
	dst_fmt: c.int = AV_PIX_FMT_YUV420P
	if frame.format == AV_PIX_FMT_YUV422P10LE || frame.format == AV_PIX_FMT_YUV444P10LE || frame.format == AV_PIX_FMT_YUV420P16LE {
		dst_fmt = AV_PIX_FMT_YUV420P10LE
	}
	need_new := d.sws == nil || d.sws_src_fmt != frame.format || d.sws_w != w || d.sws_h != h || d.sws_dst_fmt != dst_fmt
	if need_new {
		if d.sws != nil { d.lib.sws_freeContext(d.sws); d.sws = nil }
		d.sws = d.lib.sws_getContext(w, h, frame.format, w, h, dst_fmt, SWS_BILINEAR, nil, nil, nil)
		if d.sws == nil { return .Alloc_Failed }
		d.sws_src_fmt = frame.format
		d.sws_w = w
		d.sws_h = h
		d.sws_dst_fmt = dst_fmt
	}
	bps: i32 = dst_fmt == AV_PIX_FMT_YUV420P10LE ? 2 : 1
	d.sws_y_stride = aligned64(w * bps)
	d.sws_uv_stride = aligned64(cw * bps)
	total := int(d.sws_y_stride) * int(h) + int(d.sws_uv_stride) * int(ch) * 2
	if len(d.sws_buf) < total {
		if d.sws_buf != nil { delete(d.sws_buf, d.allocator) }
		d.sws_buf = make([]u8, total, d.allocator)
		if d.sws_buf == nil { return .Alloc_Failed }
	}
	base := raw_data(d.sws_buf)
	y_ptr := base
	u_ptr := mem.ptr_offset(cast(^u8)base, int(d.sws_y_stride) * int(h))
	v_ptr := mem.ptr_offset(cast(^u8)u_ptr, int(d.sws_uv_stride) * int(ch))
	dst_ptrs := [4]rawptr{rawptr(y_ptr), rawptr(u_ptr), rawptr(v_ptr), nil}
	dst_strides := [4]c.int{c.int(d.sws_y_stride), c.int(d.sws_uv_stride), c.int(d.sws_uv_stride), 0}
	src_ptrs := [8]rawptr{}
	for i in 0..<8 { src_ptrs[i] = frame.data[i] }
	src_strides := [8]c.int{}
	for i in 0..<8 { src_strides[i] = frame.linesize[i] }
	res := d.lib.sws_scale(d.sws, &src_ptrs[0], &src_strides[0], 0, h, &dst_ptrs[0], &dst_strides[0])
	if res <= 0 { return .Invalid_Data }
	if dst_fmt == AV_PIX_FMT_YUV420P10LE {
		yuv.format = .Yuv420p10
		yuv.planes = {cast([^]u8)dst_ptrs[0], cast([^]u8)dst_ptrs[1], cast([^]u8)dst_ptrs[2]}
		yuv.linesize = {d.sws_y_stride, d.sws_uv_stride, d.sws_uv_stride}
		yuv.plane_bytes = {int(d.sws_y_stride) * int(h), int(d.sws_uv_stride) * int(ch), int(d.sws_uv_stride) * int(ch)}
	} else {
		yuv.format = .Yuv420p
		yuv.planes = {cast([^]u8)dst_ptrs[0], cast([^]u8)dst_ptrs[1], cast([^]u8)dst_ptrs[2]}
		yuv.linesize = {d.sws_y_stride, d.sws_uv_stride, d.sws_uv_stride}
		yuv.plane_bytes = {int(d.sws_y_stride) * int(h), int(d.sws_uv_stride) * int(ch), int(d.sws_uv_stride) * int(ch)}
	}
	return .None
}

@(private = "file")
convert_audio_frame :: proc(d: ^Decoder, frame: ^AVFrame) -> (frames_out: int, err: video.Decode_Error) {
	in_samples := frame.nb_samples
	if in_samples <= 0 { return 0, .None }
	out_cap := d.lib.swr_get_out_samples(d.swr, in_samples)
	if out_cap < 0 { return 0, .Invalid_Data }
	if out_cap == 0 { out_cap = in_samples + 1024 }
	ch := int(d.target.channels)
	resize(&d.audio_out, int(out_cap) * ch)
	if len(d.audio_out) == 0 { return 0, .Alloc_Failed }
	out_ptr: rawptr = raw_data(d.audio_out)
	out_arr := [1]rawptr{out_ptr}
	in_ptr: ^rawptr = &frame.data[0]
	n := d.lib.swr_convert(d.swr, &out_arr[0], out_cap, in_ptr, in_samples)
	if n < 0 { return 0, .Invalid_Data }
	return int(n), .None
}

@(private = "file")
flush_swr :: proc(d: ^Decoder) -> (frames_out: int, err: video.Decode_Error) {
	if d.swr == nil { return 0, .None }
	out_cap := d.lib.swr_get_out_samples(d.swr, 0)
	if out_cap < 0 { return 0, .Invalid_Data }
	if out_cap == 0 { out_cap = 1024 }
	ch := int(d.target.channels)
	resize(&d.audio_out, int(out_cap) * ch)
	if len(d.audio_out) == 0 { return 0, .Alloc_Failed }
	out_arr := [1]rawptr{raw_data(d.audio_out)}
	n := d.lib.swr_convert(d.swr, &out_arr[0], out_cap, nil, 0)
	if n < 0 { return 0, .Invalid_Data }
	return int(n), .None
}

@(private = "file")
skip_preroll :: proc(d: ^Decoder, pts_ns: i64) -> bool {
	if !d.preroll_active { return false }
	if pts_ns >= 0 && pts_ns < d.preroll_target_ns && d.preroll_skipped < PREROLL_MAX_SKIP {
		d.preroll_skipped += 1
		return true
	}
	d.preroll_active = false
	return false
}

@(private = "file")
decoder_step_proc :: proc(user: rawptr) -> (res: video.Step_Result, err: video.Decode_Error) {
	d := cast(^Decoder)user
	if d == nil || d.closed { return {}, .Closed }
	if d.video_borrowed && d.video_frame != nil {
		d.lib.av_frame_unref(d.video_frame)
		d.video_borrowed = false
	}
	for {
		// Drain currently submitted decoder.
		if d.sent_stream == 0 && d.video_ctx != nil {
			df := d.video_frame
			ret := d.lib.avcodec_receive_frame(d.video_ctx, df)
			if ret == 0 {
				pts_ns, dur_ns := frame_pts_ns(d, df, true)
				if skip_preroll(d, pts_ns) {
					d.lib.av_frame_unref(df)
					continue
				}
				yuv: img.YUV_Frame
				if yerr := build_yuv_view(d, df, &yuv); yerr != .None {
					d.lib.av_frame_unref(df)
					return {}, yerr
				}
				sar := df.sample_aspect_ratio
				par := d.video_stream.codecpar
				if sar.num <= 0 || sar.den <= 0 { sar = par.sample_aspect_ratio }
				if sar.num <= 0 || sar.den <= 0 { sar = AVRational{1, 1} }
				d.video_borrowed = true
				res.kind = .Video
				res.video = video.Video_Frame_View{
					pts_ns = pts_ns,
					duration_ns = dur_ns,
					sar_num = sar.num,
					sar_den = sar.den,
					yuv = yuv,
				}
				return res, .None
			}
			if ret == AVERROR_EAGAIN {
				d.sent_stream = -1
			} else if ret == AVERROR_EOF {
				d.video_eof = true
				d.sent_stream = -1
			} else {
				d.sent_stream = -1
				return {}, .Invalid_Data
			}
			continue
		}
		if d.sent_stream == 1 && d.audio_ctx != nil {
			af := d.audio_frame
			ret := d.lib.avcodec_receive_frame(d.audio_ctx, af)
			if ret == 0 {
				pts_ns, _ := frame_pts_ns(d, af, false)
				if skip_preroll(d, pts_ns) {
					d.lib.av_frame_unref(af)
					continue
				}
				n, cerr := convert_audio_frame(d, af)
				if cerr != .None {
					d.lib.av_frame_unref(af)
					return {}, cerr
				}
				if n > 0 {
					ch := int(d.target.channels)
					d.audio_flush_pts_ns = pts_ns + i64((i128(n) * 1_000_000_000) / i128(d.target.sample_rate))
					samples := d.audio_out[:n * ch]
					d.lib.av_frame_unref(af)
					res.kind = .Audio
					res.audio = video.Audio_Chunk_View{
						pts_ns = pts_ns,
						sample_rate = d.target.sample_rate,
						channels = d.target.channels,
						samples_f32 = samples,
					}
					return res, .None
				}
				d.lib.av_frame_unref(af)
				continue
			}
			if ret == AVERROR_EAGAIN {
				d.sent_stream = -1
			} else if ret == AVERROR_EOF {
				d.audio_eof = true
				d.sent_stream = -1
			} else {
				d.sent_stream = -1
				return {}, .Invalid_Data
			}
			continue
		}
		// EOF / flush coordination.
		if d.eof_input && d.sent_stream == -1 {
			if (!d.has_video || d.video_eof) && (!d.has_audio || d.audio_eof) {
				if !d.swr_flushed {
					d.swr_flushed = true
					n, ferr := flush_swr(d)
					if ferr != .None { return {}, ferr }
					if n > 0 {
						ch := int(d.target.channels)
						res.kind = .Audio
						res.audio = video.Audio_Chunk_View{
							pts_ns = d.audio_flush_pts_ns,
							sample_rate = d.target.sample_rate,
							channels = d.target.channels,
							samples_f32 = d.audio_out[:n * ch],
						}
						return res, .None
					}
				}
				return video.Step_Result{kind = .Eof}, .None
			}
			if d.has_video && !d.video_eof {
				d.sent_stream = 0
				continue
			}
			if d.has_audio && !d.audio_eof {
				d.sent_stream = 1
				continue
			}
		}
		if d.eof_input { continue }
		// Read next packet.
		ret := d.lib.av_read_frame(d.fmt, d.packet)
		if ret < 0 {
			if ret != AVERROR_EOF {
				return {}, .Invalid_Data
			}
			d.eof_input = true
			if d.has_video && !d.video_flush_sent && d.video_ctx != nil {
				_ = d.lib.avcodec_send_packet(d.video_ctx, nil)
				d.video_flush_sent = true
			}
			if d.has_audio && !d.audio_flush_sent && d.audio_ctx != nil {
				_ = d.lib.avcodec_send_packet(d.audio_ctx, nil)
				d.audio_flush_sent = true
			}
			if d.has_video && !d.video_eof {
				d.sent_stream = 0
			} else if d.has_audio && !d.audio_eof {
				d.sent_stream = 1
			}
			continue
		}
		idx := d.packet.stream_index
		if idx == d.video_idx && d.video_ctx != nil {
			sret := d.lib.avcodec_send_packet(d.video_ctx, d.packet)
			d.lib.av_packet_unref(d.packet)
			if sret < 0 && sret != AVERROR_EAGAIN { return {}, .Invalid_Data }
			d.sent_stream = 0
			continue
		} else if idx == d.audio_idx && d.audio_ctx != nil {
			sret := d.lib.avcodec_send_packet(d.audio_ctx, d.packet)
			d.lib.av_packet_unref(d.packet)
			if sret < 0 && sret != AVERROR_EAGAIN { return {}, .Invalid_Data }
			d.sent_stream = 1
			continue
		} else {
			d.lib.av_packet_unref(d.packet)
			continue
		}
	}
}

@(private = "file")
decoder_seek_proc :: proc(user: rawptr, target_ns: i64) -> video.Decode_Error {
	d := cast(^Decoder)user
	if d == nil || d.closed { return .Closed }
	if d.fmt == nil { return .Seek_Failed }
	target := target_ns < 0 ? 0 : target_ns
	ts_us := i64((i128(target) * i128(AV_TIME_BASE)) / 1_000_000_000)
	ret := d.lib.av_seek_frame(d.fmt, -1, ts_us, AVSEEK_FLAG_BACKWARD)
	if ret < 0 { return .Seek_Failed }
	if d.video_ctx != nil { d.lib.avcodec_flush_buffers(d.video_ctx) }
	if d.audio_ctx != nil { d.lib.avcodec_flush_buffers(d.audio_ctx) }
	if d.swr != nil { _ = d.lib.swr_init(d.swr) }
	if d.video_borrowed && d.video_frame != nil {
		d.lib.av_frame_unref(d.video_frame)
		d.video_borrowed = false
	}
	if d.packet != nil { d.lib.av_packet_unref(d.packet) }
	d.sent_stream = -1
	d.eof_input = false
	d.video_eof = !d.has_video
	d.audio_eof = !d.has_audio
	d.video_flush_sent = false
	d.audio_flush_sent = false
	d.swr_flushed = !d.has_audio
	d.video_last_pts_ns = AV_NOPTS_VALUE
	d.audio_last_pts_ns = AV_NOPTS_VALUE
	d.preroll_active = true
	d.preroll_target_ns = target
	d.preroll_skipped = 0
	return .None
}

@(private = "file")
decoder_procs := video.Frame_Source_Proc{
	info = decoder_info_proc,
	decode_step = decoder_step_proc,
	seek = decoder_seek_proc,
	close = decoder_close_proc,
}

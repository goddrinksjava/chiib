package ffmpeg

// Minimal FFmpeg 9.x ABI mirrors. Only fields used by the decoder are
// declared, but every mirrored field is placed at its exact FFmpeg 9
// offset via explicit padding; scripts/verify-abi.c and abi tests assert
// sizes/offsets. AVCodecContext, SwsContext, SwrContext remain opaque.
//
// INVARIANT (contained unsafe): every C struct layout here mirrors
// libav* 9.x (libavutil 61, libavcodec 63, libavformat 63, libswscale 10,
// libswresample 7). Any mirrored field change must update verify-abi.c.

import "core:c"

AV_NOPTS_VALUE :: i64(-0x8000_0000_0000_0000)
AVERROR_EOF :: c.int(-0x20464F45)
AVERROR_STREAM_NOT_FOUND :: c.int(-0x525453F8)
AVERROR_EAGAIN :: c.int(-11) when ODIN_OS == .Linux else c.int(-35)
AV_TIME_BASE :: i64(1_000_000)
AVSEEK_FLAG_BACKWARD :: c.int(1)

// Pixel/sample/media/codec/color enum values (FFmpeg 9.x).
AVMEDIA_TYPE_UNKNOWN :: c.int(-1)
AVMEDIA_TYPE_VIDEO :: c.int(0)
AVMEDIA_TYPE_AUDIO :: c.int(1)

AV_CODEC_ID_VP9 :: c.int(166)
AV_CODEC_ID_OPUS :: c.int(86076)

AV_PIX_FMT_NONE :: c.int(-1)
AV_PIX_FMT_YUV420P :: c.int(0)
AV_PIX_FMT_RGB24 :: c.int(2)
AV_PIX_FMT_YUV422P :: c.int(4)
AV_PIX_FMT_YUV444P :: c.int(5)
AV_PIX_FMT_YUVJ420P :: c.int(12)
AV_PIX_FMT_NV12 :: c.int(23)
AV_PIX_FMT_YUV420P16LE :: c.int(45)
AV_PIX_FMT_YUV420P10LE :: c.int(62)
AV_PIX_FMT_YUV422P10LE :: c.int(64)
AV_PIX_FMT_YUV444P10LE :: c.int(68)
AV_PIX_FMT_P010LE :: c.int(158)

AV_SAMPLE_FMT_NONE :: c.int(-1)
AV_SAMPLE_FMT_FLT :: c.int(3)

AVCOL_RANGE_UNSPECIFIED :: c.int(0)
AVCOL_RANGE_MPEG :: c.int(1)
AVCOL_RANGE_JPEG :: c.int(2)

AVCOL_PRI_BT709 :: c.int(1)
AVCOL_PRI_BT470BG :: c.int(5)
AVCOL_PRI_SMPTE170M :: c.int(6)
AVCOL_PRI_BT2020 :: c.int(9)
AVCOL_PRI_SMPTE432 :: c.int(12)

AVCOL_TRC_BT709 :: c.int(1)
AVCOL_TRC_SMPTE170M :: c.int(6)
AVCOL_TRC_LINEAR :: c.int(8)
AVCOL_TRC_IEC61966_2_1 :: c.int(13)
AVCOL_TRC_BT2020_10 :: c.int(14)
AVCOL_TRC_BT2020_12 :: c.int(15)
AVCOL_TRC_SMPTE2084 :: c.int(16)
AVCOL_TRC_ARIB_STD_B67 :: c.int(18)

AVCOL_SPC_RGB :: c.int(0)
AVCOL_SPC_BT709 :: c.int(1)
AVCOL_SPC_BT470BG :: c.int(5)
AVCOL_SPC_SMPTE170M :: c.int(6)
AVCOL_SPC_BT2020_NCL :: c.int(9)

SWS_BILINEAR :: c.int(2)

// AVRational mirrors libavutil/rational.h (8 B).
AVRational :: struct {
	num: c.int,
	den: c.int,
}

// AVChannelLayout mirrors libavutil/channel_layout.h (24 B).
AVChannelLayout :: struct {
	order:       c.int,
	nb_channels: c.int,
	u:           u64,
	opaque:      rawptr,
}

// AVFormatContext mirrors the FFmpeg 9 fields needed by the decoder
// (size 480 B).
AVFormatContext :: struct {
	av_class:   rawptr,
	iformat:    rawptr,
	oformat:    rawptr,
	priv_data:  rawptr,
	pb:         rawptr,
	ctx_flags:  c.int,
	nb_streams: c.uint,
	streams:    [^]^AVStream,
	_pad0:      [48]u8, // 56 -> 104
	duration:   i64,
	_tail:      [368]u8, // 112 -> 480
}

// AVStream mirrors the FFmpeg 9 fields needed by the decoder (216 B).
AVStream :: struct {
	av_class:           rawptr,
	index:              c.int,
	id:                 c.int,
	codecpar:           ^AVCodecParameters,
	priv_data:          rawptr,
	time_base:          AVRational,
	start_time:         i64,
	duration:           i64,
	nb_frames:          i64,
	disposition:        c.int,
	discard:            c.int,
	sample_aspect_ratio: AVRational,
	metadata:           rawptr,
	avg_frame_rate:     AVRational,
	_tail:              [120]u8, // 96 -> 216
}

// AVCodecParameters mirrors the FFmpeg 9 fields needed by the decoder
// (184 B).
AVCodecParameters :: struct {
	codec_type:           c.int,
	codec_id:             c.int,
	codec_tag:            u32,
	_pad0:                [4]u8,
	extradata:            rawptr,
	extradata_size:       c.int,
	_pad1:                [4]u8,
	coded_side_data:      rawptr,
	nb_coded_side_data:   c.int,
	format:               c.int,
	bit_rate:             i64,
	bits_per_coded_sample: c.int,
	bits_per_raw_sample:  c.int,
	profile:              c.int,
	level:                c.int,
	width:                c.int,
	height:               c.int,
	sample_aspect_ratio:  AVRational,
	framerate:            AVRational,
	field_order:          c.int,
	color_range:          c.int,
	color_primaries:      c.int,
	color_trc:            c.int,
	color_space:          c.int,
	chroma_location:      c.int,
	video_delay:          c.int,
	_pad2:                [4]u8,
	ch_layout:            AVChannelLayout,
	sample_rate:          c.int,
	block_align:          c.int,
	frame_size:           c.int,
	_tail:                [20]u8, // 164 -> 184
}

// AVPacket mirrors the FFmpeg 9 fields read by the decoder (104 B).
AVPacket :: struct {
	buf:             rawptr,
	pts:             i64,
	dts:             i64,
	data:            rawptr,
	size:            c.int,
	stream_index:    c.int,
	flags:           c.int,
	_pad0:           [4]u8,
	side_data:       rawptr,
	side_data_elems: c.int,
	_pad1:           [4]u8,
	duration:        i64,
	pos:             i64,
	opaque:          rawptr,
	opaque_ref:      rawptr,
	time_base:       AVRational,
}

// AVFrame mirrors the FFmpeg 9 fields read by the decoder (424 B).
AVFrame :: struct {
	data:                 [8]rawptr,
	linesize:             [8]c.int,
	extended_data:        rawptr,
	width:                c.int,
	height:               c.int,
	nb_samples:           c.int,
	format:               c.int,
	pict_type:            c.int,
	sample_aspect_ratio:  AVRational,
	_pad0:                [4]u8,
	pts:                  i64,
	pkt_dts:              i64,
	time_base:            AVRational,
	quality:              c.int,
	_pad1:                [4]u8,
	opaque:               rawptr,
	repeat_pict:          c.int,
	sample_rate:          c.int,
	buf:                  [8]rawptr,
	extended_buf:         rawptr,
	nb_extended_buf:      c.int,
	_pad2:                [4]u8,
	side_data:            rawptr,
	nb_side_data:         c.int,
	flags:                c.int,
	color_range:          c.int,
	color_primaries:      c.int,
	color_trc:            c.int,
	colorspace:           c.int,
	chroma_location:      c.int,
	_pad3:                [4]u8,
	best_effort_timestamp: i64,
	metadata:             rawptr,
	decode_error_flags:   c.int,
	_pad4:                [4]u8,
	hw_frames_ctx:        rawptr,
	opaque_ref:           rawptr,
	crop_top:             c.size_t,
	crop_bottom:          c.size_t,
	crop_left:            c.size_t,
	crop_right:           c.size_t,
	private_ref:          rawptr,
	ch_layout:            AVChannelLayout,
	duration:             i64,
	alpha_mode:           c.int,
	_tail:                [4]u8, // 420 -> 424
}

@(private)
AVCodecContext :: distinct struct{}
@(private)
SwsContext :: distinct struct{}
@(private)
SwrContext :: distinct struct{}

// Lib_Error is the typed loader failure set.
Lib_Error :: enum u8 { None, Missing_Library, Version_Mismatch, Unsupported_Abi, Missing_Symbol }

// Lib_Spec names one dynamic library in a tuple and its expected major.
Lib_Spec :: struct {
	filename:       string,
	version_symbol: string,
	major:          u32,
}

// Lib_Tuple describes one FFmpeg major tuple. Entries are in strict
// reverse-dependency load order: avutil, swresample, swscale, avcodec,
// avformat.
Lib_Tuple :: struct {
	specs: [5]Lib_Spec,
}

// FFMPEG_9_TUPLE is the FFmpeg 9.x tuple.
FFMPEG_9_TUPLE :: Lib_Tuple{
	specs = {
		{"libavutil.so.61", "avutil_version", 61},
		{"libswresample.so.7", "swresample_version", 7},
		{"libswscale.so.10", "swscale_version", 10},
		{"libavcodec.so.63", "avcodec_version", 63},
		{"libavformat.so.63", "avformat_version", 63},
	},
}

// Lib holds process-resident library handles and all resolved FFmpeg 9
// function pointers used by the decoder.
Lib :: struct {
	handles: [5]rawptr,

	// libavutil
	avutil_version:                  proc "c" () -> c.uint,
	av_frame_alloc:                  proc "c" () -> ^AVFrame,
	av_frame_free:                   proc "c" (frame: ^^AVFrame),
	av_frame_unref:                  proc "c" (frame: ^AVFrame),
	av_channel_layout_default:       proc "c" (layout: ^AVChannelLayout, nb_channels: c.int),
	av_channel_layout_uninit:        proc "c" (layout: ^AVChannelLayout),
	av_strerror:                     proc "c" (errnum: c.int, errbuf: cstring, size: c.size_t) -> c.int,
	av_opt_set_q:                    proc "c" (obj: rawptr, name: cstring, val: AVRational, search_flags: c.int) -> c.int,

	// libswresample
	swresample_version:              proc "c" () -> c.uint,
	swr_alloc_set_opts2:             proc "c" (ps: ^^SwrContext, out_layout: ^AVChannelLayout, out_fmt, out_rate: c.int, in_layout: ^AVChannelLayout, in_fmt, in_rate, log_offset: c.int, log_ctx: rawptr) -> c.int,
	swr_init:                        proc "c" (s: ^SwrContext) -> c.int,
	swr_convert:                     proc "c" (s: ^SwrContext, output: ^rawptr, out_count: c.int, input: ^rawptr, in_count: c.int) -> c.int,
	swr_free:                        proc "c" (s: ^^SwrContext),
	swr_get_out_samples:             proc "c" (s: ^SwrContext, in_samples: c.int) -> c.int,

	// libswscale
	swscale_version:                 proc "c" () -> c.uint,
	sws_getContext:                  proc "c" (srcW, srcH: c.int, srcFmt: c.int, dstW, dstH: c.int, dstFmt: c.int, flags: c.int, srcFilter, dstFilter: rawptr, param: ^f64) -> ^SwsContext,
	sws_scale:                       proc "c" (ctx: ^SwsContext, srcSlice: ^rawptr, srcStride: ^c.int, srcSliceY, srcSliceH: c.int, dst: ^rawptr, dstStride: ^c.int) -> c.int,
	sws_freeContext:                 proc "c" (ctx: ^SwsContext),

	// libavcodec
	avcodec_version:                 proc "c" () -> c.uint,
	avcodec_find_decoder:            proc "c" (id: c.int) -> rawptr,
	avcodec_alloc_context3:          proc "c" (codec: rawptr) -> ^AVCodecContext,
	avcodec_parameters_to_context:   proc "c" (ctx: ^AVCodecContext, par: ^AVCodecParameters) -> c.int,
	avcodec_open2:                   proc "c" (ctx: ^AVCodecContext, codec: rawptr, options: rawptr) -> c.int,
	avcodec_flush_buffers:           proc "c" (ctx: ^AVCodecContext),
	avcodec_send_packet:             proc "c" (ctx: ^AVCodecContext, pkt: ^AVPacket) -> c.int,
	avcodec_receive_frame:           proc "c" (ctx: ^AVCodecContext, frame: ^AVFrame) -> c.int,
	avcodec_free_context:            proc "c" (ctx: ^^AVCodecContext),
	av_packet_alloc:                 proc "c" () -> ^AVPacket,
	av_packet_free:                  proc "c" (pkt: ^^AVPacket),
	av_packet_unref:                 proc "c" (pkt: ^AVPacket),

	// libavformat
	avformat_version:                proc "c" () -> c.uint,
	avformat_open_input:             proc "c" (ps: ^^AVFormatContext, url: cstring, fmt: rawptr, options: rawptr) -> c.int,
	avformat_find_stream_info:       proc "c" (ic: ^AVFormatContext, options: rawptr) -> c.int,
	avformat_close_input:            proc "c" (s: ^^AVFormatContext),
	av_find_best_stream:             proc "c" (ic: ^AVFormatContext, typ: c.int, wanted: c.int, related: c.int, decoder_ret: rawptr, flags: c.int) -> c.int,
	av_read_frame:                   proc "c" (s: ^AVFormatContext, pkt: ^AVPacket) -> c.int,
	av_seek_frame:                   proc "c" (s: ^AVFormatContext, stream_index: c.int, timestamp: i64, flags: c.int) -> c.int,
}

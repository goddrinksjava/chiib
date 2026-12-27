package android_video

// Synchronous Android NDK decoder implementing video.Frame_Source.
// AMediaExtractor demuxes selected video/audio tracks; AMediaCodec video
// frames are rendered into an AImageReader YUV_420_888 surface and mapped
// onto images.YUV_Frame, while audio output buffers are converted to
// stereo f32 and resampled to the target rate in pure Odin.
//
// INVARIANT (contained unsafe): every libmediandk call, opaque handle and
// borrowed AImage plane pointer stays in this file; all borrowed views are
// released at the start of the next decode_step/seek/close and every handle
// acquired in open is released in decoder_dispose.

import "core:c"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:time"
import img "chiib:images"
import "chiib:video"

Audio_Target :: struct {
	sample_rate: i32,
	channels:    i32,
}

// target_audio_default returns 48 kHz stereo output.
target_audio_default :: proc() -> Audio_Target {
	return Audio_Target{sample_rate = 48000, channels = 2}
}

PREROLL_MAX_SKIP :: 600
MAX_VIDEO_IMAGE_POLLS :: 2000
AHB_READER_MAX_IMAGES :: 8

// Ahb_Output describes the zero-copy hardware buffer backing the most
// recent Video step when the decoder is in AHB output mode. `image` is an
// owned AImage* kept alive so the codec cannot reuse the underlying
// AHardwareBuffer while it is queued or displayed; the caller must hand it
// to ahb_image_release when done. `fence_fd` is borrowed (duplicate before
// transferring it to SurfaceFlinger); `ahb` stays valid while image lives.
Ahb_Image :: distinct rawptr

Ahb_Output :: struct {
	ahb:       rawptr,
	image:     Ahb_Image,
	fence_fd:  i32,
	data_space: i32,
	w, h:      i32,
	color:     Color_Meta,
}

Decoder :: struct {
	lib:       ^Media_Lib,
	allocator: mem.Allocator,
	target:    Audio_Target,

	extractor:           ^AMediaExtractor,
	file:                ^os.File,
	owned_fd:            i32,
	video_track_idx:     i32,
	audio_track_idx:     i32,
	video_track_format:  ^AMediaFormat,
	audio_track_format:  ^AMediaFormat,
	video_codec:         ^AMediaCodec,
	audio_codec:         ^AMediaCodec,
	reader:              ^AImageReader,

	info: video.Media_Info,
	video_color: Color_Meta,
	want_ahb:  bool,
	ahb_active: bool,
	ahb_ptr:    rawptr,
	ahb_fence:  i32,
	ahb_data_space: i32,
	ahb_w, ahb_h: i32,

	// CPU video output via AMediaCodec ByteBuffer (no output Surface):
	// decoder reports its actual buffer layout in the output format.
	byte_video: bool,
	byte_format: i32,
	byte_stride: i32,
	byte_slice_height: i32,
	byte_crop_left: i32,
	byte_crop_top: i32,
	borrowed_codec_index: i32, // -1 = none

	// AImage acquired for the current Video step (AHB mode), owned by the
	// caller once decoder_ahb_output hands it off.
	ahb_image: ^AImage,
	video_frame_width, video_frame_height: i32,
	video_fps_num, video_fps_den: i32,

	// Sample staging (kept across decode_step calls while an input buffer
	// is unavailable).
	input_buf:       [dynamic]u8,
	pending_sample:  bool,
	pending_video:   bool,
	pending_size:    int,
	pending_time_us: i64,

	// Decoder state.
	eof_input:        bool,
	video_eos_sent:   bool,
	audio_eos_sent:   bool,
	video_eof:        bool,
	audio_eof:        bool,
	pending_frame:    bool,
	pending_frame_pts_ns: i64,
	pending_frame_polls: int,

	// Seek preroll.
	preroll_active:   bool,
	preroll_target_ns: i64,
	preroll_skipped:  int,

	// Audio conversion/resampling.
	audio_pcm_fmt:      PCM_Format,
	audio_src_rate:     i32,
	audio_channels:     i32,
	audio_resampler:    Resampler,
	audio_scratch:      [dynamic]f32,
	audio_out:          [dynamic]f32,
	audio_error:        video.Decode_Error,

	closed: bool,
}

@(private = "file")
map_error :: proc() -> video.Decode_Error { return .Invalid_Data }

@(private = "file")
format_i32 :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, key: cstring, def: i32) -> i32 {
	if fmt == nil || api == nil || api.format_getInt32 == nil { return def }
	v: i32
	if api.format_getInt32(fmt, key, &v) { return v }
	return def
}

@(private = "file")
format_i64 :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, key: cstring, def: i64) -> i64 {
	if fmt == nil || api == nil || api.format_getInt64 == nil { return def }
	v: i64
	if api.format_getInt64(fmt, key, &v) { return v }
	return def
}

@(private = "file")
format_f32 :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, key: cstring, def: f32) -> f32 {
	if fmt == nil || api == nil || api.format_getFloat == nil { return def }
	v: f32
	if api.format_getFloat(fmt, key, &v) { return v }
	return def
}

@(private = "file")
format_string :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, key: cstring) -> (string, bool) {
	if fmt == nil || api == nil || api.format_getString == nil { return "", false }
	out: cstring
	if api.format_getString(fmt, key, &out) && out != nil { return string(out), true }
	return "", false
}

@(private = "file")
read_color_meta :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, height: i32) -> Color_Meta {
	std := format_i32(api, fmt, cstring("color-standard"), COLOR_STANDARD_UNSPECIFIED)
	xf := format_i32(api, fmt, cstring("color-transfer"), COLOR_TRANSFER_UNSPECIFIED)
	rng := format_i32(api, fmt, cstring("color-range"), COLOR_RANGE_UNSPECIFIED)
	return map_color_meta(std, xf, rng, height)
}

@(private = "file")
read_display_dims :: proc(api: ^Media_Lib, fmt: ^AMediaFormat, default_w, default_h: i32) -> (w, h: i32) {
	w = format_i32(api, fmt, cstring("width"), default_w)
	h = format_i32(api, fmt, cstring("height"), default_h)
	dw := format_i32(api, fmt, cstring("display-width"), 0)
	dh := format_i32(api, fmt, cstring("display-height"), 0)
	if dw > 0 { w = dw }
	if dh > 0 { h = dh }
	crop_left := format_i32(api, fmt, cstring("crop-left"), 0)
	crop_top := format_i32(api, fmt, cstring("crop-top"), 0)
	crop_right := format_i32(api, fmt, cstring("crop-right"), 0)
	crop_bottom := format_i32(api, fmt, cstring("crop-bottom"), 0)
	cw := crop_right - crop_left
	ch := crop_bottom - crop_top
	if cw > 0 && ch > 0 {
		w = cw
		h = ch
	}
	return w, h
}

@(private = "file")
release_borrowed_codec_buffer :: proc(d: ^Decoder) {
	if d == nil || d.borrowed_codec_index < 0 { return }
	if d.video_codec != nil && d.lib != nil && d.lib.codec_releaseOutputBuffer != nil {
		_ = d.lib.codec_releaseOutputBuffer(d.video_codec, c.size_t(d.borrowed_codec_index), false)
	}
	d.borrowed_codec_index = -1
}

@(private = "file")
release_borrowed_image :: proc(d: ^Decoder) {
	if d == nil { return }
	release_borrowed_codec_buffer(d)
	if d.ahb_fence >= 0 {
		_ = linux.close(linux.Fd(d.ahb_fence))
		d.ahb_fence = -1
	}
	if d.ahb_image != nil && d.lib != nil && d.lib.image_delete != nil {
		d.lib.image_delete(d.ahb_image)
		d.ahb_image = nil
	}
	d.ahb_ptr = nil
}

@(private = "file")
decoder_dispose :: proc(d: ^Decoder) {
	if d == nil { return }
	lib := d.lib
	release_borrowed_image(d)
	if lib != nil {
		if d.video_codec != nil {
			if lib.codec_stop != nil { _ = lib.codec_stop(d.video_codec) }
			if lib.codec_delete != nil { _ = lib.codec_delete(d.video_codec) }
			d.video_codec = nil
		}
		if d.audio_codec != nil {
			if lib.codec_stop != nil { _ = lib.codec_stop(d.audio_codec) }
			if lib.codec_delete != nil { _ = lib.codec_delete(d.audio_codec) }
			d.audio_codec = nil
		}
		if d.reader != nil {
			if lib.image_reader_delete != nil { lib.image_reader_delete(d.reader) }
			d.reader = nil
		}
		if d.extractor != nil {
			if lib.extractor_delete != nil { _ = lib.extractor_delete(d.extractor) }
			d.extractor = nil
		}
		if d.video_track_format != nil {
			if lib.format_delete != nil { _ = lib.format_delete(d.video_track_format) }
			d.video_track_format = nil
		}
		if d.audio_track_format != nil {
			if lib.format_delete != nil { _ = lib.format_delete(d.audio_track_format) }
			d.audio_track_format = nil
		}
	}
	if d.file != nil {
		_ = os.close(d.file)
		d.file = nil
	} else if d.owned_fd >= 0 {
		_ = linux.close(linux.Fd(d.owned_fd))
		d.owned_fd = -1
	}
	if d.input_buf != nil { delete(d.input_buf) }
	if d.audio_scratch != nil { delete(d.audio_scratch) }
	if d.audio_out != nil { delete(d.audio_out) }
	allocator := d.allocator
	free(d, allocator)
}

@(private = "file")
reset_decoder_after_seek :: proc(d: ^Decoder) {
	if d.ahb_fence >= 0 {
		_ = linux.close(linux.Fd(d.ahb_fence))
		d.ahb_fence = -1
	}
	d.ahb_ptr = nil
	d.ahb_data_space = 0
	d.pending_sample = false
	d.eof_input = false
	d.video_eos_sent = false
	d.audio_eos_sent = false
	d.video_eof = d.video_codec == nil
	d.audio_eof = d.audio_codec == nil
	d.pending_frame = false
	d.pending_frame_polls = 0
	d.preroll_active = true
	d.preroll_skipped = 0
	d.audio_error = .None
	clear(&d.audio_out)
	clear(&d.audio_scratch)
	if d.audio_codec != nil {
		resampler_reset(&d.audio_resampler, d.audio_src_rate, d.target.sample_rate)
	}
}

@(private = "file")
read_audio_format :: proc(d: ^Decoder, fmt: ^AMediaFormat) -> bool {
	if fmt == nil { return false }
	api := d.lib
	sr := format_i32(api, fmt, cstring("sample-rate"), d.audio_src_rate)
	ch := format_i32(api, fmt, cstring("channel-count"), d.audio_channels)
	enc := format_i32(api, fmt, cstring("pcm-encoding"), PCM_ENCODING_16BIT)
	pcm_fmt, ok := pcm_format_from_encoding(enc)
	if !ok || !pcm_channels_supported(ch) || sr <= 0 { return false }
	d.audio_src_rate = sr
	d.audio_channels = ch
	d.audio_pcm_fmt = pcm_fmt
	d.info.sample_rate = sr
	d.info.channels = ch
	resampler_reset(&d.audio_resampler, sr, d.target.sample_rate)
	return true
}

@(private = "file")
read_video_output_format :: proc(d: ^Decoder) {
	if d == nil || d.video_codec == nil || d.lib == nil { return }
	fmt := d.lib.codec_getOutputFormat(d.video_codec)
	if fmt == nil { return }
	defer _ = d.lib.format_delete(fmt)
	w, h := read_display_dims(d.lib, fmt, d.info.width, d.info.height)
	if w > 0 && h > 0 {
		d.info.width = w
		d.info.height = h
	}
	// Color metadata stays from the extractor track format: surface and
	// ByteBuffer codecs may inject different resolution-based guesses
	// (e.g. BT.601_NTSC) for untagged streams, which made AHB->Vulkan
	// colors diverge from the CPU path.
	if d.byte_video {
		d.byte_format = format_i32(d.lib, fmt, cstring("color-format"), d.byte_format)
		d.byte_stride = format_i32(d.lib, fmt, cstring("stride"), d.info.width)
		d.byte_slice_height = format_i32(d.lib, fmt, cstring("slice-height"), d.info.height)
		cl := format_i32(d.lib, fmt, cstring("crop-left"), 0)
		ct := format_i32(d.lib, fmt, cstring("crop-top"), 0)
		cr := format_i32(d.lib, fmt, cstring("crop-right"), 0)
		cb := format_i32(d.lib, fmt, cstring("crop-bottom"), 0)
		if cr > cl && cb > ct {
			d.byte_crop_left = cl
			d.byte_crop_top = ct
		} else {
			d.byte_crop_left = 0
			d.byte_crop_top = 0
		}
	}
}

@(private = "file")
read_audio_output_format :: proc(d: ^Decoder) {
	if d == nil || d.audio_codec == nil || d.lib == nil { return }
	fmt := d.lib.codec_getOutputFormat(d.audio_codec)
	if fmt == nil { return }
	defer _ = d.lib.format_delete(fmt)
	if !read_audio_format(d, fmt) {
		d.audio_error = .Unsupported_Codec
	}
}

@(private = "file")
open_video_codec_attempt :: proc(d: ^Decoder, fmt: ^AMediaFormat, cmime: cstring, want_ahb: bool) -> video.Decode_Error {
	api := d.lib
	codec := api.codec_createDecoderByType(cmime)
	if codec == nil { return .Unsupported_Codec }
	if !want_ahb {
		// CPU YUV path: decode to AMediaCodec output ByteBuffers. The
		// NDK AImageReader YUV_420_888 path can receive vendor UBWC
		// buffers (e.g. Qualcomm VENUS_NV12_UBWC 0x7FA30C06) whose chroma
		// planes are unavailable through AImage_getPlaneData; ByteBuffer
		// output reports planar (19) or semi-planar NV12 (21) directly.
		if api.codec_configure(codec, fmt, nil, nil, 0) != AMEDIA_OK {
			_ = api.codec_delete(codec)
			return .Open_Failed
		}
		if api.codec_start(codec) != AMEDIA_OK {
			_ = api.codec_stop(codec)
			_ = api.codec_delete(codec)
			return .Open_Failed
		}
		d.video_codec = codec
		d.reader = nil
		d.ahb_active = false
		d.byte_video = true
		return .None
	}
	usage := AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_COMPOSER_OVERLAY
	reader: ^AImageReader
	if api.image_reader_newWithUsage(max(d.info.width, 16), max(d.info.height, 16), AIMAGE_FORMAT_PRIVATE, usage, AHB_READER_MAX_IMAGES, &reader) != AMEDIA_OK || reader == nil {
		_ = api.codec_delete(codec)
		return .Open_Failed
	}
	window: rawptr
	if api.image_reader_getWindow(reader, &window) != AMEDIA_OK || window == nil {
		api.image_reader_delete(reader)
		_ = api.codec_delete(codec)
		return .Open_Failed
	}
	if api.codec_configure(codec, fmt, window, nil, 0) != AMEDIA_OK {
		api.image_reader_delete(reader)
		_ = api.codec_delete(codec)
		return .Open_Failed
	}
	if api.codec_start(codec) != AMEDIA_OK {
		_ = api.codec_stop(codec)
		api.image_reader_delete(reader)
		_ = api.codec_delete(codec)
		return .Open_Failed
	}
	d.video_codec = codec
	d.reader = reader
	d.ahb_active = true
	d.byte_video = false
	return .None
}

@(private = "file")
open_codec :: proc(d: ^Decoder, is_video: bool, fmt: ^AMediaFormat) -> video.Decode_Error {
	api := d.lib
	mime, ok := format_string(api, fmt, cstring("mime"))
	if !ok || len(mime) == 0 { return .Unsupported_Codec }
	cmime, cerr := strings.clone_to_cstring(mime, context.temp_allocator)
	if cerr != nil { return .Alloc_Failed }
	if is_video {
		if d.want_ahb {
			err := open_video_codec_attempt(d, fmt, cmime, true)
			if err == .None { return .None }
		}
		err := open_video_codec_attempt(d, fmt, cmime, false)
		if err == .None { d.ahb_active = false }
		return err
	}
	codec := api.codec_createDecoderByType(cmime)
	if codec == nil { return .Unsupported_Codec }
	d.audio_codec = codec
	if api.codec_configure(codec, fmt, nil, nil, 0) != AMEDIA_OK { return .Open_Failed }
	if api.codec_start(codec) != AMEDIA_OK { return .Open_Failed }
	return .None
}

@(private = "file")
open_internal :: proc(
	fd: i32, offset, length: i64, target: Audio_Target,
	allocator: mem.Allocator, file: ^os.File, own_fd: bool, want_ahb: bool = false,
) -> (^Decoder, video.Decode_Error) {
	api, lerr, _ := load_library()
	if lerr != .None || api == nil { return nil, .Open_Failed }
	tgt := target
	if tgt.sample_rate <= 0 { tgt.sample_rate = 48000 }
	if tgt.channels <= 0 { tgt.channels = 2 }
	d := new(Decoder, allocator)
	if d == nil { return nil, .Alloc_Failed }
	d^ = Decoder{
		lib = api,
		allocator = allocator,
		target = tgt,
		owned_fd = -1,
		video_track_idx = -1,
		audio_track_idx = -1,
		ahb_fence = -1,
		want_ahb = want_ahb,
		audio_src_rate = tgt.sample_rate,
		audio_channels = 2,
		audio_pcm_fmt = .S16_Le,
		borrowed_codec_index = -1,
	}
	d.input_buf.allocator = allocator
	d.audio_scratch.allocator = allocator
	d.audio_out.allocator = allocator
	d.info.duration_ns = -1
	d.info.sar_num = 1
	d.info.sar_den = 1
	ext := api.extractor_new()
	if ext == nil { decoder_dispose(d); return nil, .Alloc_Failed }
	d.extractor = ext
	if api.extractor_setDataSourceFd(ext, fd, offset, length) != AMEDIA_OK {
		decoder_dispose(d)
		return nil, .Open_Failed
	}
	count := int(api.extractor_getTrackCount(ext))
	if count <= 0 { decoder_dispose(d); return nil, .No_Streams }
	for i in 0..<count {
		fmt := api.extractor_getTrackFormat(ext, c.size_t(i))
		if fmt == nil { continue }
		mime, has_mime := format_string(api, fmt, cstring("mime"))
		if !has_mime {
			_ = api.format_delete(fmt)
			continue
		}
		if strings.has_prefix(mime, "video/") && d.video_track_idx < 0 {
			d.video_track_idx = i32(i)
			d.video_track_format = fmt
			w, h := read_display_dims(api, fmt, 0, 0)
			if w <= 0 || h <= 0 {
				w = format_i32(api, fmt, cstring("width"), 16)
				h = format_i32(api, fmt, cstring("height"), 16)
			}
			d.info.has_video = true
			d.info.width = w
			d.info.height = h
			fps := format_f32(api, fmt, cstring("frame-rate"), 0)
			if fps > 0 {
				d.info.fps_num = i32(fps * 1000 + 0.5)
				d.info.fps_den = 1000
				d.video_fps_num = d.info.fps_num
				d.video_fps_den = d.info.fps_den
			}
			sarw := format_i32(api, fmt, cstring("sar-width"), 0)
			sarh := format_i32(api, fmt, cstring("sar-height"), 0)
			if sarw > 0 && sarh > 0 {
				d.info.sar_num = sarw
				d.info.sar_den = sarh
			}
			d.video_color = read_color_meta(api, fmt, h)
			d.video_frame_width = w
			d.video_frame_height = h
		} else if strings.has_prefix(mime, "audio/") && d.audio_track_idx < 0 {
			d.audio_track_idx = i32(i)
			d.audio_track_format = fmt
			d.info.has_audio = true
			sr := format_i32(api, fmt, cstring("sample-rate"), 48000)
			ch := format_i32(api, fmt, cstring("channel-count"), 2)
			d.info.sample_rate = sr
			d.info.channels = ch
			_ = read_audio_format(d, fmt)
		} else {
			_ = api.format_delete(fmt)
		}
	}
	if !d.info.has_video && !d.info.has_audio {
		decoder_dispose(d)
		return nil, .No_Streams
	}
	// Duration: NDK MediaFormat stores it under the "durationUs" key
	// (microseconds); fall back to the file format and "duration".
	dur_us := format_i64(api, d.video_track_format, cstring("durationUs"), -1)
	if dur_us < 0 { dur_us = format_i64(api, d.audio_track_format, cstring("durationUs"), -1) }
	if dur_us < 0 { dur_us = format_i64(api, d.video_track_format, cstring("duration"), -1) }
	if dur_us < 0 { dur_us = format_i64(api, d.audio_track_format, cstring("duration"), -1) }
	if dur_us < 0 {
		ffmt := api.extractor_getFileFormat(ext)
		if ffmt != nil {
			defer _ = api.format_delete(ffmt)
			dur_us = format_i64(api, ffmt, cstring("durationUs"), -1)
			if dur_us < 0 { dur_us = format_i64(api, ffmt, cstring("duration"), -1) }
		}
	}
	if dur_us > 0 { d.info.duration_ns = dur_us * 1000 }
	// Select only the chosen video/audio tracks.
	for i in 0..<count {
		if i32(i) == d.video_track_idx || i32(i) == d.audio_track_idx {
			if api.extractor_selectTrack(ext, c.size_t(i)) != AMEDIA_OK {
				decoder_dispose(d)
				return nil, .Open_Failed
			}
		} else {
			_ = api.extractor_unselectTrack(ext, c.size_t(i))
		}
	}
	if d.info.has_video {
		if err := open_codec(d, true, d.video_track_format); err != .None {
			decoder_dispose(d)
			return nil, err
		}
	}
	if d.info.has_audio {
		if err := open_codec(d, false, d.audio_track_format); err != .None {
			decoder_dispose(d)
			return nil, err
		}
	}
	d.video_eof = d.video_codec == nil
	d.audio_eof = d.audio_codec == nil
	d.video_eos_sent = d.video_codec == nil
	d.audio_eos_sent = d.audio_codec == nil
	d.file = file
	d.owned_fd = own_fd ? fd : -1
	return d, .None
}

// open_fd opens a decoder over an fd/offset/length (e.g. an uncompressed
// APK asset from AAsset_openFileDescriptor64). On success the Decoder
// takes ownership of `fd` and closes it on close; on failure the caller
// still owns it.
open_fd :: proc(fd: i32, offset, length: i64, target: Audio_Target = {}, allocator := context.allocator, ahb_mode := false) -> (^Decoder, video.Decode_Error) {
	if fd < 0 { return nil, .Open_Failed }
	return open_internal(fd, offset, length, target, allocator, nil, true, ahb_mode)
}

// open_file opens a decoder over a media file path. The decoder owns the
// opened file descriptor until close.
open_file :: proc(path: string, target: Audio_Target = {}, allocator := context.allocator, ahb_mode := false) -> (^Decoder, video.Decode_Error) {
	if len(path) == 0 { return nil, .Open_Failed }
	f, err := os.open(path, os.O_RDONLY)
	if err != nil { return nil, .Open_Failed }
	size, serr := os.file_size(f)
	if serr != nil {
		_ = os.close(f)
		return nil, .Open_Failed
	}
	fd := i32(os.fd(f))
	d, derr := open_internal(fd, 0, size, target, allocator, f, false, ahb_mode)
	if derr != .None {
		_ = os.close(f)
		return nil, derr
	}
	return d, .None
}

// as_frame_source returns the video.Frame_Source vtable handle for `d`.
// The source borrows `d`; close through the vt frees the Decoder.
as_frame_source :: proc(d: ^Decoder) -> video.Frame_Source {
	return video.Frame_Source{user = d, vt = &decoder_procs}
}

// decoder_close releases the decoder and all NDK handles. Idempotent.
decoder_close :: proc(d: ^Decoder) {
	if d == nil || d.closed { return }
	d.closed = true
	decoder_dispose(d)
}

@(private = "file")
video_frame_duration_ns :: proc(d: ^Decoder) -> i64 {
	if d.video_fps_num > 0 && d.video_fps_den > 0 {
		return i64((i128(1_000_000_000) * i128(d.video_fps_den)) / i128(d.video_fps_num))
	}
	return 33_333_333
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
acquire_video_image :: proc(d: ^Decoder) -> (^AImage, i32, bool) {
	if d == nil || d.reader == nil || d.lib == nil { return nil, -1, false }
	img: ^AImage
	if d.ahb_active && d.lib.image_reader_acquireNextImageAsync != nil {
		fence: i32 = -1
		res := d.lib.image_reader_acquireNextImageAsync(d.reader, &img, &fence)
		if res == AMEDIA_OK && img != nil { return img, fence, true }
		if fence >= 0 { _ = linux.close(linux.Fd(fence)) }
		return nil, -1, false
	}
	res := d.lib.image_reader_acquireLatestImage(d.reader, &img)
	if res == AMEDIA_OK && img != nil { return img, -1, true }
	return nil, -1, false
}

@(private = "file")
build_ahb_result :: proc(d: ^Decoder, image: ^AImage, fence: i32, pts_ns: i64) -> (res: video.Step_Result, ok: bool) {
	api := d.lib
	ahb_raw: rawptr
	if api.image_getHardwareBuffer(image, &ahb_raw) != AMEDIA_OK || ahb_raw == nil { return res, false }
	ds: i32
	if api.image_getDataSpace(image, &ds) != AMEDIA_OK { ds = 0 }
	w, h := image_width_height(api, image)
	if w <= 0 || h <= 0 {
		w, h = ahb_describe_dims(ahb_raw)
	}
	if w <= 0 || h <= 0 { return res, false }
	d.ahb_ptr = ahb_raw
	d.ahb_image = image
	d.ahb_fence = fence
	d.ahb_data_space = ds
	d.ahb_w = w
	d.ahb_h = h
	res.kind = .Video
	res.video = video.Video_Frame_View{
		pts_ns = pts_ns,
		duration_ns = video_frame_duration_ns(d),
		sar_num = d.info.sar_num,
		sar_den = d.info.sar_den,
		yuv = img.YUV_Frame{
			w = w, h = h,
			primaries = d.video_color.primaries,
			yuv_matrix = d.video_color.yuv_matrix,
			trc = d.video_color.trc,
			color_range = d.video_color.color_range,
		},
	}
	return res, true
}

@(private = "file")
image_width_height :: proc(api: ^Media_Lib, image: ^AImage) -> (w, h: i32) {
	if api.image_getWidth(image, &w) != AMEDIA_OK { w = 0 }
	if api.image_getHeight(image, &h) != AMEDIA_OK { h = 0 }
	return w, h
}

@(private = "file")
read_next_sample :: proc(d: ^Decoder) -> bool {
	api := d.lib
	if d.extractor == nil { return false }
	for {
		size := api.extractor_getSampleSize(d.extractor)
		if size < 0 { return false }
		track := api.extractor_getSampleTrackIndex(d.extractor)
		if track == d.video_track_idx || track == d.audio_track_idx {
			if len(d.input_buf) < int(size) {
				resize(&d.input_buf, int(size))
				if len(d.input_buf) < int(size) { return false }
			}
			read := api.extractor_readSampleData(d.extractor, raw_data(d.input_buf), c.size_t(size))
			if read < 0 { return false }
			d.pending_sample = true
			d.pending_video = track == d.video_track_idx
			d.pending_size = int(read)
			d.pending_time_us = api.extractor_getSampleTime(d.extractor)
			if !api.extractor_advance(d.extractor) {
				d.eof_input = true
			}
			return true
		}
		if !api.extractor_advance(d.extractor) { return false }
	}
}

@(private = "file")
queue_pending_sample :: proc(d: ^Decoder) -> (done: bool, err: video.Decode_Error) {
	api := d.lib
	codec := d.pending_video ? d.video_codec : d.audio_codec
	if codec == nil {
		d.pending_sample = false
		return true, .None
	}
	idx := api.codec_dequeueInputBuffer(codec, 2_000)
	if idx < 0 { return false, .None }
	in_size: c.size_t
	in_ptr := api.codec_getInputBuffer(codec, c.size_t(idx), &in_size)
	if in_ptr == nil || int(in_size) < d.pending_size { return false, .Invalid_Data }
	if d.pending_size > 0 {
		copy((cast([^]u8)in_ptr)[:d.pending_size], d.input_buf[:d.pending_size])
	}
	time_us := d.pending_time_us
	if time_us < 0 { time_us = 0 }
	if api.codec_queueInputBuffer(codec, c.size_t(idx), c.long(0), c.size_t(d.pending_size), u64(time_us), 0) != AMEDIA_OK {
		return false, .Invalid_Data
	}
	d.pending_sample = false
	return true, .None
}

@(private = "file")
send_eos_if_needed :: proc(d: ^Decoder) {
	api := d.lib
	if d.video_codec != nil && !d.video_eos_sent {
		idx := api.codec_dequeueInputBuffer(d.video_codec, 0)
		if idx >= 0 {
			if api.codec_queueInputBuffer(d.video_codec, c.size_t(idx), c.long(0), 0, 0, AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) == AMEDIA_OK {
				d.video_eos_sent = true
			} else {
				d.video_eos_sent = true
			}
		}
	}
	if d.audio_codec != nil && !d.audio_eos_sent {
		idx := api.codec_dequeueInputBuffer(d.audio_codec, 0)
		if idx >= 0 {
			if api.codec_queueInputBuffer(d.audio_codec, c.size_t(idx), c.long(0), 0, 0, AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) == AMEDIA_OK {
				d.audio_eos_sent = true
			} else {
				d.audio_eos_sent = true
			}
		}
	}
}

// decoder_ahb_active reports whether the decoder is producing hardware
// buffers (AHB output mode negotiated successfully with AImageReader).
decoder_ahb_active :: proc(d: ^Decoder) -> bool {
	return d != nil && d.ahb_active
}

// decoder_ahb_output returns the AHB output of the most recent Video step
// in AHB mode (ok=false in CPU mode or before the first frame). Ownership
// of `image` transfers to the caller; release it with ahb_image_release.
decoder_ahb_output :: proc(d: ^Decoder) -> (out: Ahb_Output, ok: bool) {
	if d == nil || !d.ahb_active || d.ahb_ptr == nil || d.ahb_image == nil { return out, false }
	out = Ahb_Output{
		ahb = d.ahb_ptr,
		image = Ahb_Image(d.ahb_image),
		fence_fd = d.ahb_fence,
		data_space = d.ahb_data_space,
		w = d.ahb_w,
		h = d.ahb_h,
		color = d.video_color,
	}
	d.ahb_image = nil // ownership transferred to caller
	return out, true
}

// ahb_image_release returns an AImage* handed out by decoder_ahb_output
// (returns the underlying buffer to its AImageReader).
ahb_image_release :: proc(image: Ahb_Image) {
	if rawptr(image) == nil { return }
	api, lerr, _ := load_library()
	if lerr == .None && api != nil && api.image_delete != nil {
		api.image_delete(cast(^AImage)rawptr(image))
	}
}

@(private = "file")
decoder_step_proc :: proc(user: rawptr) -> (res: video.Step_Result, err: video.Decode_Error) {
	d := cast(^Decoder)user
	if d == nil || d.closed { return {}, .Closed }
	release_borrowed_image(d)
	if d.audio_error != .None { return {}, d.audio_error }
	api := d.lib
	for {
		// 1. Pending rendered video output awaits an AImageReader AHB image.
		if d.pending_frame && d.reader != nil && d.ahb_active {
			if image, fence, ok := acquire_video_image(d); ok {
				d.pending_frame = false
				d.pending_frame_polls = 0
				pts := d.pending_frame_pts_ns
				if skip_preroll(d, pts) {
					if fence >= 0 { _ = linux.close(linux.Fd(fence)) }
					api.image_delete(image)
					continue
				}
				vres, aok := build_ahb_result(d, image, fence, pts)
				if !aok {
					if fence >= 0 { _ = linux.close(linux.Fd(fence)) }
					api.image_delete(image)
					return {}, .Invalid_Data
				}
				return vres, .None
			}
			d.pending_frame_polls += 1
			if d.pending_frame_polls > MAX_VIDEO_IMAGE_POLLS {
				d.pending_frame = false
				return {}, .Invalid_Data
			}
		}
		// 2. Drain video output.
		if d.video_codec != nil && !d.video_eof && !d.pending_frame {
			info: AMediaCodecBufferInfo
			idx := api.codec_dequeueOutputBuffer(d.video_codec, &info, 0)
			if idx >= 0 {
				if info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG != 0 {
					_ = api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), false)
					continue
				}
				if info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM != 0 {
					_ = api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), false)
					d.video_eof = true
					continue
				}
				if d.byte_video {
					pts := info.presentationTimeUs * 1000
					out_size: c.size_t
					out_ptr := api.codec_getOutputBuffer(d.video_codec, c.size_t(idx), &out_size)
					slice, vok := output_buffer_slice(cast([^]u8)out_ptr, int(out_size), int(info.offset), int(info.size))
					if !vok {
						_ = api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), false)
						return {}, .Invalid_Data
					}
					if skip_preroll(d, pts) {
						_ = api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), false)
						continue
					}
					yuv, cok := classify_yuv420_bytebuffer(
						base = raw_data(slice),
						length = len(slice),
						width = d.info.width,
						height = d.info.height,
						stride = d.byte_stride,
						slice_height = d.byte_slice_height,
						crop_left = d.byte_crop_left,
						crop_top = d.byte_crop_top,
						color_format = d.byte_format,
						color = d.video_color,
					)
					if !cok {
						_ = api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), false)
						return {}, .Unsupported_Codec
					}
					d.borrowed_codec_index = i32(idx)
					res.kind = .Video
					res.video = video.Video_Frame_View{
						pts_ns = pts,
						duration_ns = video_frame_duration_ns(d),
						sar_num = d.info.sar_num,
						sar_den = d.info.sar_den,
						yuv = yuv,
					}
					return res, .None
				}
				if api.codec_releaseOutputBuffer(d.video_codec, c.size_t(idx), true) != AMEDIA_OK {
					return {}, map_error()
				}
				d.pending_frame = true
				d.pending_frame_pts_ns = info.presentationTimeUs * 1000
				d.pending_frame_polls = 0
				continue
			} else if idx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED {
				read_video_output_format(d)
				continue
			} else if idx == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED {
				continue
			}
		}
		// 3. Drain audio output.
		if d.audio_codec != nil && !d.audio_eof {
			info: AMediaCodecBufferInfo
			idx := api.codec_dequeueOutputBuffer(d.audio_codec, &info, 0)
			if idx >= 0 {
				if info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG != 0 {
					_ = api.codec_releaseOutputBuffer(d.audio_codec, c.size_t(idx), false)
					continue
				}
				if info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM != 0 {
					_ = api.codec_releaseOutputBuffer(d.audio_codec, c.size_t(idx), false)
					d.audio_eof = true
					continue
				}
				out_size: c.size_t
				out_ptr := api.codec_getOutputBuffer(d.audio_codec, c.size_t(idx), &out_size)
				consumed := false
				raw, aok := output_buffer_slice(cast([^]u8)out_ptr, int(out_size), int(info.offset), int(info.size))
				if aok && len(raw) > 0 {
					if !pcm_decode_to_stereo_into(raw, d.audio_pcm_fmt, d.audio_channels, &d.audio_scratch) {
						_ = api.codec_releaseOutputBuffer(d.audio_codec, c.size_t(idx), false)
						return {}, .Unsupported_Codec
					}
					if !resampler_process(&d.audio_resampler, d.audio_scratch[:], &d.audio_out) {
						_ = api.codec_releaseOutputBuffer(d.audio_codec, c.size_t(idx), false)
						return {}, .Invalid_Data
					}
					consumed = true
				}
				_ = api.codec_releaseOutputBuffer(d.audio_codec, c.size_t(idx), false)
				if consumed && len(d.audio_out) >= 2 {
					pts := info.presentationTimeUs * 1000
					if skip_preroll(d, pts) {
						clear(&d.audio_out)
						continue
					}
					res.kind = .Audio
					res.audio = video.Audio_Chunk_View{
						pts_ns = pts,
						sample_rate = d.target.sample_rate,
						channels = 2,
						samples_f32 = d.audio_out[:],
					}
					return res, .None
				}
				continue
			} else if idx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED {
				read_audio_output_format(d)
				if d.audio_error != .None { return {}, d.audio_error }
				continue
			} else if idx == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED {
				continue
			}
		}
		// 4. Try queueing a pending extractor sample.
		if d.pending_sample {
			done, serr := queue_pending_sample(d)
			if serr != .None { return {}, serr }
			if done { continue }
		}
		// 5. Read the next sample from the extractor.
		if !d.eof_input && !d.pending_sample {
			if !read_next_sample(d) {
				d.eof_input = true
			}
			continue
		}
		// 6. Feed EOS after the final pending sample has been queued.
		if d.eof_input && !d.pending_sample {
			send_eos_if_needed(d)
			video_done := d.video_codec == nil || d.video_eof
			audio_done := d.audio_codec == nil || d.audio_eof
			if video_done && audio_done { return video.Step_Result{kind = .Eof}, .None }
		}
		// 7. Brief sleep to avoid busy-spinning while a codec emits.
		if d.pending_frame {
			time.sleep(time.Millisecond)
		} else if d.pending_sample {
			time.sleep(time.Microsecond * 500)
		} else if d.eof_input {
			time.sleep(time.Millisecond)
		}
	}
}

@(private = "file")
decoder_seek_proc :: proc(user: rawptr, target_ns: i64) -> video.Decode_Error {
	d := cast(^Decoder)user
	if d == nil || d.closed { return .Closed }
	if d.extractor == nil || d.lib == nil { return .Seek_Failed }
	release_borrowed_image(d)
	target := target_ns < 0 ? 0 : target_ns
	target_us := i64((i128(target) * 1_000_000) / 1_000_000_000)
	if d.lib.extractor_seekTo(d.extractor, target_us, AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC) != AMEDIA_OK {
		return .Seek_Failed
	}
	if d.video_codec != nil {
		if d.lib.codec_flush(d.video_codec) != AMEDIA_OK { return .Seek_Failed }
		_ = d.lib.codec_start(d.video_codec)
	}
	if d.audio_codec != nil {
		if d.lib.codec_flush(d.audio_codec) != AMEDIA_OK { return .Seek_Failed }
		_ = d.lib.codec_start(d.audio_codec)
	}
	if d.reader != nil {
		for {
			img: ^AImage
			if d.lib.image_reader_acquireLatestImage(d.reader, &img) == AMEDIA_OK && img != nil {
				d.lib.image_delete(img)
			} else {
				break
			}
		}
	}
	reset_decoder_after_seek(d)
	d.preroll_target_ns = target
	return .None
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
decoder_procs := video.Frame_Source_Proc{
	info = decoder_info_proc,
	decode_step = decoder_step_proc,
	seek = decoder_seek_proc,
	close = decoder_close_proc,
}

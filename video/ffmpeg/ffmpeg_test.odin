package ffmpeg

import "core:os"
import "core:math"
import "core:testing"
import img "chiib:images"
import "chiib:video"

@(test)
test_abit_layout_matches_ffmpeg9 :: proc(t: ^testing.T) {
	testing.expect(t, size_of(AVRational) == 8 && offset_of(AVRational, num) == 0 && offset_of(AVRational, den) == 4)
	testing.expect(t, size_of(AVChannelLayout) == 24)
	testing.expect(t, offset_of(AVChannelLayout, order) == 0 && offset_of(AVChannelLayout, nb_channels) == 4)
	testing.expect(t, offset_of(AVChannelLayout, u) == 8 && offset_of(AVChannelLayout, opaque) == 16)
	testing.expect(t, size_of(AVFormatContext) == 480)
	testing.expect(t, offset_of(AVFormatContext, pb) == 32 && offset_of(AVFormatContext, ctx_flags) == 40)
	testing.expect(t, offset_of(AVFormatContext, nb_streams) == 44 && offset_of(AVFormatContext, streams) == 48)
	testing.expect(t, offset_of(AVFormatContext, duration) == 104)
	testing.expect(t, size_of(AVStream) == 216)
	testing.expect(t, offset_of(AVStream, index) == 8 && offset_of(AVStream, id) == 12)
	testing.expect(t, offset_of(AVStream, codecpar) == 16 && offset_of(AVStream, priv_data) == 24)
	testing.expect(t, offset_of(AVStream, time_base) == 32 && offset_of(AVStream, start_time) == 40)
	testing.expect(t, offset_of(AVStream, duration) == 48 && offset_of(AVStream, nb_frames) == 56)
	testing.expect(t, offset_of(AVStream, disposition) == 64 && offset_of(AVStream, discard) == 68)
	testing.expect(t, offset_of(AVStream, sample_aspect_ratio) == 72)
	testing.expect(t, offset_of(AVStream, metadata) == 80 && offset_of(AVStream, avg_frame_rate) == 88)
	testing.expect(t, size_of(AVCodecParameters) == 184)
	testing.expect(t, offset_of(AVCodecParameters, codec_type) == 0 && offset_of(AVCodecParameters, codec_id) == 4)
	testing.expect(t, offset_of(AVCodecParameters, codec_tag) == 8)
	testing.expect(t, offset_of(AVCodecParameters, extradata) == 16 && offset_of(AVCodecParameters, extradata_size) == 24)
	testing.expect(t, offset_of(AVCodecParameters, coded_side_data) == 32 && offset_of(AVCodecParameters, nb_coded_side_data) == 40)
	testing.expect(t, offset_of(AVCodecParameters, format) == 44 && offset_of(AVCodecParameters, bit_rate) == 48)
	testing.expect(t, offset_of(AVCodecParameters, width) == 72 && offset_of(AVCodecParameters, height) == 76)
	testing.expect(t, offset_of(AVCodecParameters, sample_aspect_ratio) == 80 && offset_of(AVCodecParameters, framerate) == 88)
	testing.expect(t, offset_of(AVCodecParameters, field_order) == 96)
	testing.expect(t, offset_of(AVCodecParameters, color_range) == 100 && offset_of(AVCodecParameters, color_primaries) == 104)
	testing.expect(t, offset_of(AVCodecParameters, color_trc) == 108 && offset_of(AVCodecParameters, color_space) == 112)
	testing.expect(t, offset_of(AVCodecParameters, chroma_location) == 116 && offset_of(AVCodecParameters, video_delay) == 120)
	testing.expect(t, offset_of(AVCodecParameters, ch_layout) == 128)
	testing.expect(t, offset_of(AVCodecParameters, sample_rate) == 152 && offset_of(AVCodecParameters, block_align) == 156)
	testing.expect(t, offset_of(AVCodecParameters, frame_size) == 160)
	testing.expect(t, size_of(AVPacket) == 104)
	testing.expect(t, offset_of(AVPacket, buf) == 0 && offset_of(AVPacket, pts) == 8 && offset_of(AVPacket, dts) == 16)
	testing.expect(t, offset_of(AVPacket, data) == 24 && offset_of(AVPacket, size) == 32 && offset_of(AVPacket, stream_index) == 36)
	testing.expect(t, offset_of(AVPacket, flags) == 40 && offset_of(AVPacket, side_data) == 48 && offset_of(AVPacket, side_data_elems) == 56)
	testing.expect(t, offset_of(AVPacket, duration) == 64 && offset_of(AVPacket, pos) == 72)
	testing.expect(t, offset_of(AVPacket, opaque) == 80 && offset_of(AVPacket, opaque_ref) == 88 && offset_of(AVPacket, time_base) == 96)
	testing.expect(t, size_of(AVFrame) == 424)
	testing.expect(t, offset_of(AVFrame, data) == 0 && offset_of(AVFrame, linesize) == 64 && offset_of(AVFrame, extended_data) == 96)
	testing.expect(t, offset_of(AVFrame, width) == 104 && offset_of(AVFrame, height) == 108)
	testing.expect(t, offset_of(AVFrame, nb_samples) == 112 && offset_of(AVFrame, format) == 116)
	testing.expect(t, offset_of(AVFrame, sample_aspect_ratio) == 124)
	testing.expect(t, offset_of(AVFrame, pts) == 136 && offset_of(AVFrame, pkt_dts) == 144)
	testing.expect(t, offset_of(AVFrame, time_base) == 152 && offset_of(AVFrame, sample_rate) == 180)
	testing.expect(t, offset_of(AVFrame, flags) == 276 && offset_of(AVFrame, color_range) == 280)
	testing.expect(t, offset_of(AVFrame, color_primaries) == 284 && offset_of(AVFrame, color_trc) == 288)
	testing.expect(t, offset_of(AVFrame, colorspace) == 292 && offset_of(AVFrame, chroma_location) == 296)
	testing.expect(t, offset_of(AVFrame, best_effort_timestamp) == 304 && offset_of(AVFrame, metadata) == 312)
	testing.expect(t, offset_of(AVFrame, decode_error_flags) == 320)
	testing.expect(t, offset_of(AVFrame, ch_layout) == 384 && offset_of(AVFrame, duration) == 408)
	testing.expect(t, offset_of(AVFrame, alpha_mode) == 416)
	testing.expect(t, AV_NOPTS_VALUE == min(i64))
	testing.expect(t, AVERROR_EOF == -541478725)
	testing.expect(t, AVERROR_STREAM_NOT_FOUND == -1381258232)
	testing.expect(t, version_major(61 << 16) == 61 && version_major(63 << 16) == 63)
	testing.expect(t, version_matches(61 << 16, 61) && !version_matches(61 << 16, 63))
}

@(test)
test_loader_order_and_errors :: proc(t: ^testing.T) {
	want := [?]string{"libavutil.so.61", "libswresample.so.7", "libswscale.so.10", "libavcodec.so.63", "libavformat.so.63"}
	tup := FFMPEG_9_TUPLE
	for i in 0..<5 {
		testing.expect(t, tup.specs[i].filename == want[i], "strict reverse-dependency order")
	}
	_, _, err := try_load_tuple("/nonexistent/chiib/ffmpeg", false, FFMPEG_9_TUPLE)
	testing.expect(t, err == .Missing_Library, "missing dir is Missing_Library")
	testing.expect(t, len(last_diag()) > 0, "diagnostic names failed library")

	// Version mismatch on a real library if system dir exists.
	if os.exists("/usr/lib64/libavutil.so.61") {
		bad := FFMPEG_9_TUPLE
		bad.specs[0].major = 1
		_, _, verr := try_load_tuple("/usr/lib64", false, bad)
		testing.expect(t, verr == .Version_Mismatch, "wrong major is Version_Mismatch")
	}
	// System load (skipped honestly when runtime libs absent).
	lib, lerr, _ := load_library()
	if lerr == .Missing_Library {
		testing.expect(t, true, "FFmpeg 9 libs absent; loader skipped")
		return
	}
	testing.expect(t, lerr == .None && lib != nil, "FFmpeg 9 tuple loads")
	lib2, lerr2, _ := load_library()
	testing.expect(t, lerr2 == .None && lib2 == lib, "cached process-resident")
}

@(test)
test_loader_fallback_after_bad_search_path :: proc(t: ^testing.T) {
	lib, lerr, _ := load_library(Load_Config{search_paths = []string{"/nonexistent/chiib/ffmpeg"}})
	if lerr == .Missing_Library {
		testing.expect(t, true, "FFmpeg 9 libs absent; fallback skipped")
		return
	}
	testing.expect(t, lerr == .None && lib != nil, "falls through bad explicit path to system")
}

@(private = "file")
fixture_path :: proc() -> string {
	if os.exists("odin/video/ffmpeg/testdata/test.webm") { return "odin/video/ffmpeg/testdata/test.webm" }
	return "testdata/test.webm"
}

@(test)
test_decode_fixture_frames_audio_and_eof :: proc(t: ^testing.T) {
	lib, lerr, _ := load_library()
	if lerr == .Missing_Library {
		testing.expect(t, true, "FFmpeg 9 libs absent; decode skipped")
		return
	}
	testing.expect(t, lerr == .None)
	path := fixture_path()
	if !os.exists(path) {
		testing.expect(t, true, "fixture not found; decode skipped")
		return
	}
	dec, oerr := open(lib, path, target_audio_default(), context.allocator)
	testing.expect(t, oerr == .None, "fixture opens")
	if oerr != .None { return }
	src := as_frame_source(dec)
	defer src.vt.close(src.user)

	info := src.vt.info(src.user)
	testing.expect(t, info.has_video && info.has_audio, "both streams found")
	testing.expect(t, info.width == 64 && info.height == 64, "exact dimensions")
	testing.expect(t, info.fps_num == 10 && info.fps_den == 1, "exact fps")
	testing.expect(t, info.sample_rate == 48000 && info.channels == 1, "source audio info")
	testing.expect(t, info.duration_ns > 900_000_000 && info.duration_ns < 1_200_000_000, "duration from container")

	video_count := 0
	audio_chunks := 0
	audio_frames_total := 0
	audio_sq_sum: f64 = 0
	audio_sample_count := 0
	crossings := 0
	prev_sign := 0
	audio_first_pts := i64(min(i64))
	dst := make([]byte, 64 * 64 * 8)
	defer delete(dst)

	for {
		res, err := src.vt.decode_step(src.user)
		if err != .None {
			testing.expectf(t, false, "decode_step error %v at video %d", err, video_count)
			break
		}
		if res.kind == .Eof { break }
		if res.kind == .Video {
			idx := video_count
			video_count += 1
			v := res.video
			testing.expect(t, v.yuv.w == 64 && v.yuv.h == 64)
			testing.expect(t, v.yuv.format == .Yuv420p, "zero-copy VP9 output format")
			testing.expect(t, v.yuv.primaries == .Bt709 && v.yuv.trc == .Bt1886 && v.yuv.yuv_matrix == .Bt709, "colorimetry tags")
			testing.expect(t, v.yuv.color_range == .Limited, "limited range tag")
			expected_pts := i64(idx) * 100_000_000
			testing.expectf(t, abs(v.pts_ns - expected_pts) < 5_000_000, "pts %d expected %d", v.pts_ns, expected_pts)
			testing.expectf(t, abs(v.duration_ns - 100_000_000) < 5_000_000, "duration %d", v.duration_ns)
			testing.expect(t, img.convert_yuv_to_linear_into(v.yuv, dst) == .None)
			if idx % 2 == 0 {
				c := img.read_half4(dst, (32 * 64 + 32) * 8)
				switch idx / 2 {
				case 0: testing.expectf(t, c.r > 0.5 && c.g < 0.15 && c.b < 0.15, "red frame got %v", c)
				case 1: testing.expectf(t, c.g > 0.35 && c.r < 0.15 && c.b < 0.15, "green frame got %v", c)
				case 2: testing.expectf(t, c.b > 0.5 && c.r < 0.15 && c.g < 0.15, "blue frame got %v", c)
				case 3: testing.expectf(t, c.r > 0.8 && c.g > 0.8 && c.b > 0.8, "white frame got %v", c)
				case 4: testing.expectf(t, c.r < 0.05 && c.g < 0.05 && c.b < 0.05, "black frame got %v", c)
				}
			}
		} else if res.kind == .Audio {
			a := res.audio
			audio_chunks += 1
			testing.expect(t, a.sample_rate == 48000 && a.channels == 2, "resampled target format")
			testing.expect(t, len(a.samples_f32) % 2 == 0 && len(a.samples_f32) > 0)
			if audio_chunks == 1 { audio_first_pts = a.pts_ns }
			for i := 0; i + 1 < len(a.samples_f32); i += 2 {
				s := f64(a.samples_f32[i])
				audio_sq_sum += s * s
				audio_sample_count += 1
				sign := s > 0 ? 1 : (s < 0 ? -1 : 0)
				if sign != 0 && prev_sign != 0 && sign != prev_sign { crossings += 1 }
				if sign != 0 { prev_sign = sign }
			}
			audio_frames_total += len(a.samples_f32) / 2
		}
	}
	testing.expect(t, video_count == 10, "all 10 VP9 frames decoded")
	testing.expect(t, audio_chunks >= 1, "Opus audio decoded")
	testing.expect(t, audio_frames_total >= 40000 && audio_frames_total <= 60000, "roughly 1 s of 48 kHz audio")
	testing.expect(t, audio_first_pts <= 10_000_000 && audio_first_pts >= -10_000_000, "audio starts near zero")
	rms := f64(0)
	if audio_sample_count > 0 { rms = math.sqrt(audio_sq_sum / f64(audio_sample_count)) }
	testing.expectf(t, rms > 0.02 && rms < 0.5, "non-silent sine tone rms=%f", rms)
	duration_s := f64(audio_frames_total) / 48000.0
	freq := f64(crossings) / 2.0 / duration_s
	testing.expectf(t, freq > 380 && freq < 500, "440 Hz sine tone (got %f Hz)", freq)
	// EOF is terminal and sticky.
	res2, err2 := src.vt.decode_step(src.user)
	testing.expect(t, err2 == .None && res2.kind == .Eof, "repeat Eof")
}

@(test)
test_decode_seek_preroll :: proc(t: ^testing.T) {
	lib, lerr, _ := load_library()
	if lerr == .Missing_Library { testing.expect(t, true, "libs absent; seek skipped"); return }
	testing.expect(t, lerr == .None)
	path := fixture_path()
	if !os.exists(path) { testing.expect(t, true, "fixture not found; seek skipped"); return }
	dec, oerr := open(lib, path, target_audio_default(), context.allocator)
	testing.expect(t, oerr == .None)
	if oerr != .None { return }
	src := as_frame_source(dec)
	defer src.vt.close(src.user)
	// decode one item then seek to 0.5 s; preroll must land at/after target
	r, e := src.vt.decode_step(src.user)
	testing.expect(t, e == .None && r.kind != .Eof)
	testing.expect(t, src.vt.seek(src.user, 500_000_000) == .None)
	first_video_pts := i64(min(i64))
	frames_after := 0
	for {
		res, err := src.vt.decode_step(src.user)
		testing.expect(t, err == .None)
		if err != .None || res.kind == .Eof { break }
		if res.kind == .Video {
			if first_video_pts == min(i64) { first_video_pts = res.video.pts_ns }
			testing.expect(t, res.video.pts_ns >= 500_000_000 - 1_000_000, "post-seek frame not before target")
			frames_after += 1
		}
	}
	testing.expect(t, first_video_pts >= 500_000_000 - 1_000_000 && first_video_pts <= 650_000_000,
		"seek lands accurately near target")
	testing.expect(t, frames_after >= 1 && frames_after <= 6, "plays out remaining frames after seek")
	// seek back to start
	testing.expect(t, src.vt.seek(src.user, 0) == .None)
	got_video := false
	for {
		res, err := src.vt.decode_step(src.user)
		testing.expect(t, err == .None)
		if err != .None || res.kind == .Eof { break }
		if res.kind == .Video {
			testing.expect(t, abs(res.video.pts_ns) < 5_000_000, "restart near zero")
			got_video = true
			break
		}
	}
	testing.expect(t, got_video)
}

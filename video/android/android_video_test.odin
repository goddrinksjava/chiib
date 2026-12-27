package android_video

import "core:testing"

@(test)
test_color_map_defaults_and_sdr :: proc(t: ^testing.T) {
	m := map_color_meta(0, 0, 0, 1080)
	testing.expect(t, m.primaries == .Bt709 && m.yuv_matrix == .Bt709 && m.trc == .Bt1886 && m.color_range == .Limited)
	sd := map_color_meta(0, 0, 0, 576)
	testing.expect(t, sd.yuv_matrix == .Bt601, "SD height defaults to BT.601 matrix")
	hd := map_color_meta(1, 3, 2, 1080)
	testing.expect(t, hd.primaries == .Bt709 && hd.yuv_matrix == .Bt709 && hd.trc == .Bt1886 && hd.color_range == .Limited)
	pal := map_color_meta(2, 1, 1, 1080)
	testing.expect(t, pal.primaries == .Bt601_Pal && pal.yuv_matrix == .Bt601 && pal.trc == .Linear && pal.color_range == .Full)
	ntsc := map_color_meta(4, 6, 2, 720)
	testing.expect(t, ntsc.primaries == .Bt601_Ntsc && ntsc.trc == .Pq)
	b2020 := map_color_meta(6, 7, 2, 2160)
	testing.expect(t, b2020.primaries == .Bt2020 && b2020.yuv_matrix == .Bt2020_Ncl && b2020.trc == .Hlg)
	// Untagged SD track defaults: BT.709 primaries, BT.601 matrix, Limited.
	untagged := map_color_meta(0, 0, 2, 270)
	testing.expect(t, untagged.primaries == .Bt709 && untagged.yuv_matrix == .Bt601 && untagged.trc == .Bt1886)
}

@(test)
test_pcm_conversion_and_resampling :: proc(t: ^testing.T) {
	out: [dynamic]f32
	defer delete(out)
	// mono 16-bit: 0x4000 -> +0.5, 0xC000 -> -0.5
	raw := []u8{0x00, 0x40, 0x00, 0xC0}
	ok := pcm_decode_to_stereo_into(raw, .S16_Le, 1, &out)
	testing.expect(t, ok && len(out) == 4)
	testing.expect(t, out[0] == 0.5 && out[1] == 0.5 && out[2] == -0.5 && out[3] == -0.5)
	// stereo float
	fraw := []u8{0, 0, 0xC0, 0x3F, 0, 0, 0, 0} // 1.5, 0.0 (truncated value >1 preserved)
	ok2 := pcm_decode_to_stereo_into(fraw, .F32_Le, 2, &out)
	testing.expect(t, ok2 && len(out) == 2 && out[0] > 1.49 && out[0] < 1.51 && out[1] == 0)
	// 6 channel fold: FL=1, FR=0, FC=0, LFE=0.5, BL=0, BR=0 -> L=1 clamped, R=0
	six: [dynamic]f32
	defer delete(six)
	six_raw := make([]u8, 6 * 2)
	defer delete(six_raw)
	// FL=0x7FFF (1), rest zero
	six_raw[0] = 0xFF; six_raw[1] = 0x7F
	ok3 := pcm_decode_to_stereo_into(six_raw, .S16_Le, 6, &six)
	testing.expect(t, ok3 && len(six) == 2 && six[0] > 0.99 && six[1] == 0)
	// unsupported channels
	testing.expect(t, !pcm_decode_to_stereo_into(raw, .S16_Le, 3, &out))
	// fractional resampling 48k -> 24k halves frame count
	r: Resampler
	resampler_reset(&r, 48000, 24000)
	samples := [8]f32{0, 0, 1, 1, 2, 2, 3, 3}
	routed: [dynamic]f32
	defer delete(routed)
	okr := resampler_process(&r, samples[:], &routed)
	testing.expect(t, okr && len(routed) == 2 * 2, "24k output frames")
	testing.expect(t, routed[0] == 0 && routed[2] == 2)
	// 24k -> 48k doubles and linearly interpolates midpoint
	resampler_reset(&r, 24000, 48000)
	in2 := [4]f32{0, 0, 2, 2}
	okr2 := resampler_process(&r, in2[:], &routed)
	testing.expect(t, okr2 && len(routed) == 3 * 2, "48k output frames")
	// frames: pos 0 -> 0, pos 0.5 -> 1, pos 1 -> 2; tail carried at pos -0.5
	testing.expect(t, routed[2] == 1 && routed[4] == 2)
	// Next chunk at 24k->48k completes the carried midpoint at pos -0.5.
	in3 := [2]f32{3, 3}
	okr3 := resampler_process(&r, in3[:], &routed)
	testing.expect(t, okr3 && len(routed) == 2 * 2 && routed[0] > 2.49 && routed[0] < 2.51 && routed[2] == 3)
}

@(test)
test_android_video_missing_library :: proc(t: ^testing.T) {
	// On desktop Linux libmediandk.so is absent: open_file must return
	// .Open_Failed without leaking.
	d, err := open_file("/nonexistent/video.webm")
	testing.expect(t, d == nil && err == .Open_Failed)
	_, err2 := open_fd(3, 0, 1)
	testing.expect(t, err2 == .Open_Failed, "missing mediandk maps to Open_Failed")
	// struct ABI sizes (verified against NDK headers in verify-abi.c too)
	testing.expect(t, size_of(AMediaCodecBufferInfo) == 24)
	testing.expect(t, offset_of(AMediaCodecBufferInfo, presentationTimeUs) == 8)
}

@(test)
test_android_data_space_and_pcm_encoding :: proc(t: ^testing.T) {
	m := Color_Meta{primaries = .Bt709, trc = .Bt1886, color_range = .Limited}
	ds := android_data_space(m)
	expect := i32((u32(1) << 16) | (u32(3) << 22) | (u32(2) << 27))
	testing.expect(t, ds == expect, "BT709/SDR limited dataspace bits")
	m2 := Color_Meta{primaries = .Bt2020, trc = .Hlg, color_range = .Full}
	ds2 := android_data_space(m2)
	expect2 := i32((u32(6) << 16) | (u32(8) << 22) | (u32(1) << 27))
	testing.expect(t, ds2 == expect2, "BT2020/HLG full dataspace bits")
	f1, ok1 := pcm_format_from_encoding(2)
	f2, ok2 := pcm_format_from_encoding(4)
	_, ok3 := pcm_format_from_encoding(3)
	testing.expect(t, ok1 && f1 == .S16_Le && ok2 && f2 == .F32_Le && !ok3)
}

@(test)
test_classify_yuv420_bytebuffer_layouts :: proc(t: ^testing.T) {
	meta := Color_Meta{primaries = .Bt709, yuv_matrix = .Bt709, trc = .Bt1886, color_range = .Limited}
	// Planar I420 (emulator COLOR_FormatYUV420Planar=19), 4x4, stride 4.
	planar := make([]u8, 24)
	defer delete(planar)
	f, ok := classify_yuv420_bytebuffer(raw_data(planar), len(planar), 4, 4, 4, 4, 0, 0,
		COLOR_FORMAT_YUV420_PLANAR, meta)
	testing.expect(t, ok && f.format == .Yuv420p && f.w == 4 && f.h == 4)
	testing.expect(t, f.planes[0] == raw_data(planar) && f.linesize[0] == 4)
	testing.expect(t, f.planes[1] == &planar[16] && f.planes[2] == &planar[20], "planar U/V offsets")
	testing.expect(t, f.linesize[1] == 2 && f.primaries == .Bt709)

	// Semi-planar NV12 (phone COLOR_FormatYUV420SemiPlanar=21), 4x4, stride 6,
	// slice-height 6 (padded), with a 2x2 crop at (2,2).
	semi := make([]u8, 6 * 6 + 6 * 2)
	defer delete(semi)
	f2, ok2 := classify_yuv420_bytebuffer(raw_data(semi), len(semi), 2, 2, 6, 6, 2, 2,
		COLOR_FORMAT_YUV420_SEMIPLANAR, meta)
	testing.expect(t, ok2 && f2.format == .Nv12 && f2.w == 2 && f2.h == 2)
	testing.expect(t, f2.planes[0] == &semi[2 * 6 + 2], "NV12 cropped Y pointer")
	testing.expect(t, f2.planes[1] == &semi[36 + 1 * 6 + 2], "NV12 cropped UV pair pointer")
	testing.expect(t, f2.linesize[1] == 6)

	// Phone observed first buffer: 480x270, stride 512, slice 288.
	phone := make([]u8, 512 * 288 + 512 * 135)
	defer delete(phone)
	f3, ok3 := classify_yuv420_bytebuffer(raw_data(phone), len(phone), 480, 270, 512, 288, 0, 0,
		COLOR_FORMAT_YUV420_SEMIPLANAR, meta)
	testing.expect(t, ok3 && f3.format == .Nv12)
	testing.expect(t, f3.planes[0] == raw_data(phone))
	testing.expect(t, f3.planes[1] == &phone[512 * 288])

	// Reject short buffers, bad strides, and unknown color formats.
	_, bad_len := classify_yuv420_bytebuffer(raw_data(planar), len(planar) - 1, 4, 4, 4, 4, 0, 0,
		COLOR_FORMAT_YUV420_PLANAR, meta)
	testing.expect(t, !bad_len, "short planar buffer rejected")
	_, bad_stride := classify_yuv420_bytebuffer(raw_data(planar), len(planar), 4, 4, 2, 4, 0, 0,
		COLOR_FORMAT_YUV420_PLANAR, meta)
	testing.expect(t, !bad_stride, "stride narrower than width rejected")
	_, bad_fmt := classify_yuv420_bytebuffer(raw_data(planar), len(planar), 4, 4, 4, 4, 0, 0, 0x7F420888, meta)
	testing.expect(t, !bad_fmt, "unknown color format rejected")
	_, bad_slice := classify_yuv420_bytebuffer(raw_data(phone), len(phone), 480, 270, 512, 269, 0, 0,
		COLOR_FORMAT_YUV420_SEMIPLANAR, meta)
	testing.expect(t, !bad_slice, "slice height smaller than frame height rejected")

	// Odd dimensions: 5x3 frame in an even 6x4 plane layout (planar and NV12).
	odd_planar := make([]u8, 36)
	defer delete(odd_planar)
	f4, ok4 := classify_yuv420_bytebuffer(raw_data(odd_planar), len(odd_planar), 5, 3, 6, 4, 0, 0,
		COLOR_FORMAT_YUV420_PLANAR, meta)
	testing.expect(t, ok4 && f4.format == .Yuv420p && f4.w == 5 && f4.h == 3)
	testing.expect(t, f4.linesize[0] == 6 && f4.linesize[1] == 3)
	testing.expect(t, f4.planes[1] == &odd_planar[24] && f4.planes[2] == &odd_planar[30],
		"odd planar U/V offsets use chroma slice height 2")
	f5, ok5 := classify_yuv420_bytebuffer(raw_data(odd_planar), 36, 5, 3, 6, 4, 0, 0,
		COLOR_FORMAT_YUV420_SEMIPLANAR, meta)
	testing.expect(t, ok5 && f5.format == .Nv12 && f5.w == 5 && f5.h == 3 && f5.planes[1] == &odd_planar[24])

	// Non-zero crop origin in both planar and semi-planar layouts: 4x4
	// frame at (2,2) inside an 8x8 padded coded buffer.
	cropped := make([]u8, 8 * 8 + 8 * 4 + 8 * 4)
	defer delete(cropped)
	f6, ok6 := classify_yuv420_bytebuffer(raw_data(cropped), len(cropped), 4, 4, 8, 8, 2, 2,
		COLOR_FORMAT_YUV420_PLANAR, meta)
	testing.expect(t, ok6 && f6.format == .Yuv420p && f6.w == 4 && f6.h == 4)
	testing.expect(t, f6.planes[0] == &cropped[2 * 8 + 2], "planar cropped Y pointer")
	testing.expect(t, f6.planes[1] == &cropped[64 + 1 * 4 + 1], "planar cropped U pointer")
	testing.expect(t, f6.planes[2] == &cropped[64 + 16 + 1 * 4 + 1], "planar cropped V pointer")
	f7, ok7 := classify_yuv420_bytebuffer(raw_data(cropped), len(cropped), 4, 4, 8, 8, 2, 2,
		COLOR_FORMAT_YUV420_SEMIPLANAR, meta)
	testing.expect(t, ok7 && f7.format == .Nv12)
	testing.expect(t, f7.planes[0] == &cropped[2 * 8 + 2], "NV12 cropped Y pointer at offset")
	testing.expect(t, f7.planes[1] == &cropped[64 + 1 * 8 + 2], "NV12 cropped UV pair pointer at offset")
}

@(test)
test_android_hardware_buffer_usage_constants :: proc(t: ^testing.T) {
	testing.expect(t, AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN == 3)
	testing.expect(t, AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN == (3 << 4))
	testing.expect(t, AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE == (1 << 8))
	testing.expect(t, AHARDWAREBUFFER_USAGE_COMPOSER_OVERLAY == (1 << 11))
	testing.expect(t, COLOR_FORMAT_YUV420_PLANAR == 19)
	testing.expect(t, COLOR_FORMAT_YUV420_SEMIPLANAR == 21)
}


@(test)
test_output_buffer_slice_offset_bounds :: proc(t: ^testing.T) {
	buf: [16]u8
	for i in 0..<len(buf) { buf[i] = u8(i) }
	sl, ok := output_buffer_slice(&buf[0], len(buf), 4, 6)
	testing.expect(t, ok && len(sl) == 6 && sl[0] == 4 && sl[5] == 9, "offset/size subslice")
	_, bad_nil := output_buffer_slice(nil, 16, 0, 4)
	testing.expect(t, !bad_nil, "nil base rejected")
	_, bad_neg := output_buffer_slice(&buf[0], len(buf), -1, 4)
	testing.expect(t, !bad_neg, "negative offset rejected")
	_, bad_size := output_buffer_slice(&buf[0], len(buf), 0, 0)
	testing.expect(t, !bad_size, "zero size rejected")
	_, bad_span := output_buffer_slice(&buf[0], len(buf), 12, 5)
	testing.expect(t, !bad_span, "out-of-range span rejected")
	_, bad_off := output_buffer_slice(&buf[0], len(buf), 20, 1)
	testing.expect(t, !bad_off, "offset past capacity rejected")
}

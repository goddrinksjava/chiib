package images

// YUV frame description and CPU conversion to linear premultiplied
// Rec.709 RGBA16F. One conversion point shared by every path: range
// expansion -> inverse matrix -> clamp encoded RGB -> TRC decode ->
// primaries to Rec.709. Negative linesizes walk upward from row 0.

import "core:mem"
import "core:math"
import r "chiib:render"

// YUV_Format enumerates the source plane layouts accepted by the CPU
// converter. P010 carries 10-bit values in the high bits; Yuv420p10
// carries them in the low bits (FFmpeg software 10-bit output).
YUV_Format :: enum u8 {
	Yuv420p, // 3 planes: Y (8b), U (8b), V (8b)
	Nv12, // 2 planes: Y (8b), interleaved UV (8b)
	Nv21, // 2 planes: Y (8b), interleaved VU (8b)
	P010, // 2 planes: Y (u16, >> 6), interleaved UV (u16, >> 6)
	Yuv420p10, // 3 planes: Y/U/V (u16, & 0x3FF)
}

// Yuv_Matrix names the YCbCr inverse matrix independently of Primaries:
// containers frequently combine BT.601/709/2020 matrices with other
// primaries.
Yuv_Matrix :: enum u8 { Bt709, Bt601, Bt2020_Ncl }

// YUV_Frame describes one decoded YUV image borrowed for conversion.
// `planes[p]` points at displayed row 0; `linesize` is a signed byte
// stride; `plane_bytes[p]` is the accessible byte span starting at row 0
// in the stride direction (0 only for unused planes).
YUV_Frame :: struct {
	format:      YUV_Format,
	w, h:        i32,
	planes:      [3][^]u8,
	linesize:    [3]i32,
	plane_bytes: [3]int,
	yuv_matrix:  Yuv_Matrix,
	primaries:   Primaries,
	trc:         Trc,
	color_range: Color_Range,
}

@(private = "file")
lut_srgb8: [256]f32
@(private = "file")
lut_bt18868: [256]f32
@(private = "file")
lut_pq8: [256]f32
@(private = "file")
lut_hlg_inv8: [256]f32
@(private = "file")
lut_srgb10: [1024]f32
@(private = "file")
lut_bt188610: [1024]f32
@(private = "file")
lut_pq10: [1024]f32
@(private = "file")
lut_hlg_inv10: [1024]f32

@(init)
init_yuv_luts :: proc "contextless" () {
	for i in 0..<256 {
		v := f32(i) / 255.0
		lut_srgb8[i] = r.srgb_to_linear(v)
		lut_bt18868[i] = f32(0)
		lut_pq8[i] = pq_to_linear(v)
		lut_hlg_inv8[i] = hlg_inv_oetf(v)
	}
	for i in 0..<256 {
		v := f32(i) / 255.0
		if v > 0 {
			lut_bt18868[i] = math.pow(v, 2.4)
		}
	}
	for i in 0..<1024 {
		v := f32(i) / 1023.0
		lut_srgb10[i] = r.srgb_to_linear(v)
		lut_bt188610[i] = f32(0)
		lut_pq10[i] = pq_to_linear(v)
		lut_hlg_inv10[i] = hlg_inv_oetf(v)
	}
	for i in 0..<1024 {
		v := f32(i) / 1023.0
		if v > 0 {
			lut_bt188610[i] = math.pow(v, 2.4)
		}
	}
}

// lut_sample linearly interpolates a normalized-domain LUT in [0, 1].
@(private = "file")
lut_sample :: proc(lut: []f32, v: f32) -> f32 {
	if !(v > 0) { return 0 }
	if v >= 1 { return lut[len(lut) - 1] }
	x := v * f32(len(lut) - 1)
	i := int(x)
	if i >= len(lut) - 1 { return lut[len(lut) - 1] }
	t := x - f32(i)
	return lut[i] + (lut[i + 1] - lut[i]) * t
}

@(private = "file")
yuv_format_depth :: proc(fmt: YUV_Format) -> (depth: int, bytes_per_sample: int) {
	switch fmt {
	case .Yuv420p, .Nv12, .Nv21: return 8, 1
	case .P010, .Yuv420p10: return 10, 2
	}
	return 8, 1
}

// yuv_frame_valid checks dimensions, pointers, strides and plane spans
// against plane_bytes. A frame either fully validates or reports
// .Bad_Desc; no partial read occurs.
@(private = "file")
yuv_frame_valid :: proc(frame: YUV_Frame) -> bool {
	if frame.w <= 0 || frame.h <= 0 { return false }
	_, bps := yuv_format_depth(frame.format)
	cw := (frame.w + 1) / 2
	ch := (frame.h + 1) / 2
	check_plane :: proc(frame: YUV_Frame, p: int, rows: i32, row_bytes: i32) -> bool {
		if frame.planes[p] == nil { return false }
		ls := frame.linesize[p]
		abs_ls := ls < 0 ? -ls : ls
		if ls == 0 || abs_ls < row_bytes { return false }
		span := int(rows - 1) * int(abs_ls) + int(row_bytes)
		return frame.plane_bytes[p] >= span
	}
	if !check_plane(frame, 0, frame.h, frame.w * i32(bps)) { return false }
	switch frame.format {
	case .Nv12, .Nv21, .P010:
		if !check_plane(frame, 1, ch, cw * 2 * i32(bps)) { return false }
	case .Yuv420p, .Yuv420p10:
		if !check_plane(frame, 1, ch, cw * i32(bps)) { return false }
		if !check_plane(frame, 2, ch, cw * i32(bps)) { return false }
	}
	return true
}

@(private = "file")
row_ptr :: proc(frame: YUV_Frame, plane: int, y: i32) -> ^u8 {
	base := cast(^u8)frame.planes[plane]
	return mem.ptr_offset(base, int(y) * int(frame.linesize[plane]))
}

@(private = "file")
byte_at :: proc(p: ^u8, byte_off: int) -> u8 {
	return mem.ptr_offset(p, byte_off)^
}

@(private = "file")
load_u16_at :: proc(p: ^u8, byte_off: int) -> u16 {
	return u16(byte_at(p, byte_off)) | u16(byte_at(p, byte_off + 1)) << 8
}

@(private = "file")
matrix_coeffs :: proc(m: Yuv_Matrix) -> (kr, kb: f32) {
	switch m {
	case .Bt709: return 0.2126, 0.0722
	case .Bt601: return 0.299, 0.114
	case .Bt2020_Ncl: return 0.2627, 0.0593
	}
	return 0.2126, 0.0722
}

@(private = "file")
decode_trc_lut :: proc(r_enc, g_enc, b_enc: f32, trc: Trc, depth: int) -> r.Color {
	if trc == .Hlg {
		e: r.Color
		if depth == 10 {
			e = {lut_sample(lut_hlg_inv10[:], r_enc), lut_sample(lut_hlg_inv10[:], g_enc), lut_sample(lut_hlg_inv10[:], b_enc), 1}
		} else {
			e = {lut_sample(lut_hlg_inv8[:], r_enc), lut_sample(lut_hlg_inv8[:], g_enc), lut_sample(lut_hlg_inv8[:], b_enc), 1}
		}
		ys := f32(0.2627) * e.r + f32(0.6780) * e.g + f32(0.0593) * e.b
		if !(ys > 0) { return {0, 0, 0, 1} }
		gain := f32(1000.0 / 203.0) * math.pow(ys, 0.2)
		return {e.r * gain, e.g * gain, e.b * gain, 1}
	}
	r_v, g_v, b_v: f32
	switch trc {
	case .Linear:
		r_v, g_v, b_v = r_enc, g_enc, b_enc
	case .Srgb:
		if depth == 10 {
			r_v = lut_sample(lut_srgb10[:], r_enc)
			g_v = lut_sample(lut_srgb10[:], g_enc)
			b_v = lut_sample(lut_srgb10[:], b_enc)
		} else {
			r_v = lut_sample(lut_srgb8[:], r_enc)
			g_v = lut_sample(lut_srgb8[:], g_enc)
			b_v = lut_sample(lut_srgb8[:], b_enc)
		}
	case .Pq:
		if depth == 10 {
			r_v = lut_sample(lut_pq10[:], r_enc)
			g_v = lut_sample(lut_pq10[:], g_enc)
			b_v = lut_sample(lut_pq10[:], b_enc)
		} else {
			r_v = lut_sample(lut_pq8[:], r_enc)
			g_v = lut_sample(lut_pq8[:], g_enc)
			b_v = lut_sample(lut_pq8[:], b_enc)
		}
	case .Bt1886:
		if depth == 10 {
			r_v = lut_sample(lut_bt188610[:], r_enc)
			g_v = lut_sample(lut_bt188610[:], g_enc)
			b_v = lut_sample(lut_bt188610[:], b_enc)
		} else {
			r_v = lut_sample(lut_bt18868[:], r_enc)
			g_v = lut_sample(lut_bt18868[:], g_enc)
			b_v = lut_sample(lut_bt18868[:], b_enc)
		}
	case .Hlg:
		unreachable()
	}
	return {r_v, g_v, b_v, 1}
}

@(private = "file")
yuv_convert_pixel :: proc(frame: YUV_Frame, x, y: i32, depth, bps: int, kr, kb: f32, cw, ch: i32) -> r.Color {
	full := frame.color_range == .Full
	y_row := row_ptr(frame, 0, y)
	y_raw: f32
	if bps == 1 {
		y_raw = f32(byte_at(y_row, int(x)))
	} else {
		v := load_u16_at(y_row, int(x) * 2)
		switch frame.format {
		case .P010:
			y_raw = f32(v >> 6)
		case .Yuv420p10:
			y_raw = f32(v & 0x3FF)
		case .Yuv420p, .Nv12, .Nv21:
		}
	}
	cx := x / 2
	cy := y / 2
	if cx >= cw { cx = cw - 1 }
	if cy >= ch { cy = ch - 1 }
	u_raw, v_raw: f32
	switch frame.format {
	case .Yuv420p:
		u_row := row_ptr(frame, 1, cy)
		v_row := row_ptr(frame, 2, cy)
		u_raw = f32(byte_at(u_row, int(cx)))
		v_raw = f32(byte_at(v_row, int(cx)))
	case .Nv12:
		uv_row := row_ptr(frame, 1, cy)
		u_raw = f32(byte_at(uv_row, int(cx) * 2))
		v_raw = f32(byte_at(uv_row, int(cx) * 2 + 1))
	case .Nv21:
		uv_row := row_ptr(frame, 1, cy)
		v_raw = f32(byte_at(uv_row, int(cx) * 2))
		u_raw = f32(byte_at(uv_row, int(cx) * 2 + 1))
	case .P010:
		uv_row := row_ptr(frame, 1, cy)
		u16v := load_u16_at(uv_row, int(cx) * 4)
		v16v := load_u16_at(uv_row, int(cx) * 4 + 2)
		u_raw = f32(u16v >> 6)
		v_raw = f32(v16v >> 6)
	case .Yuv420p10:
		u_row := row_ptr(frame, 1, cy)
		v_row := row_ptr(frame, 2, cy)
		u_raw = f32(load_u16_at(u_row, int(cx) * 2) & 0x3FF)
		v_raw = f32(load_u16_at(v_row, int(cx) * 2) & 0x3FF)
	}
	yy, cb, cr: f32
	if bps == 1 {
		if full {
			yy = y_raw / 255.0
			cb = (u_raw - 128.0) / 255.0
			cr = (v_raw - 128.0) / 255.0
		} else {
			yy = (y_raw - 16.0) / 219.0
			cb = (u_raw - 128.0) / 224.0
			cr = (v_raw - 128.0) / 224.0
		}
	} else {
		if full {
			yy = y_raw / 1023.0
			cb = (u_raw - 512.0) / 1023.0
			cr = (v_raw - 512.0) / 1023.0
		} else {
			yy = (y_raw - 64.0) / 876.0
			cb = (u_raw - 512.0) / 896.0
			cr = (v_raw - 512.0) / 896.0
		}
	}
	r_enc := yy + 2.0 * (1.0 - kr) * cr
	b_enc := yy + 2.0 * (1.0 - kb) * cb
	kg := 1.0 - kr - kb
	g_enc := (yy - kr * r_enc - kb * b_enc) / kg
	r_enc = clamp01(r_enc)
	g_enc = clamp01(g_enc)
	b_enc = clamp01(b_enc)
	_ = depth
	return decode_trc_lut(r_enc, g_enc, b_enc, frame.trc, bps == 2 ? 10 : 8)
}

// convert_yuv_to_linear_into decodes `frame` into a caller-owned
// RGBA16F buffer of exactly w*h*8 bytes (linear premultiplied Rec.709,
// alpha 1). Performs zero heap allocation; negative out-of-gamut values
// after the primaries matrix are preserved. Returns .Bad_Desc for an
// invalid frame or destination length.
convert_yuv_to_linear_into :: proc(frame: YUV_Frame, dst_rgba16f: []byte) -> Tex_Error {
	if !yuv_frame_valid(frame) { return .Bad_Desc }
	if len(dst_rgba16f) != int(frame.w) * int(frame.h) * 8 { return .Bad_Desc }
	depth, bps := yuv_format_depth(frame.format)
	_ = depth
	kr, kb := matrix_coeffs(frame.yuv_matrix)
	cw := (frame.w + 1) / 2
	ch := (frame.h + 1) / 2
	for y in 0..<frame.h {
		for x in 0..<frame.w {
			enc := yuv_convert_pixel(frame, x, y, depth, bps, kr, kb, cw, ch)
			lin := primaries_to_709(enc, frame.primaries)
			pre := r.premultiplied(lin)
			write_half4(dst_rgba16f, (int(y) * int(frame.w) + int(x)) * 8, pre)
		}
	}
	return .None
}

// convert_yuv_to_linear allocates and converts a YUV frame into linear
// premultiplied Rec.709 RGBA16F (w*h*8 bytes). Caller owns the returned
// slice and frees it with `allocator`.
convert_yuv_to_linear :: proc(frame: YUV_Frame, allocator: mem.Allocator) -> ([]byte, Tex_Error) {
	if !yuv_frame_valid(frame) { return nil, .Bad_Desc }
	out := make([]byte, int(frame.w) * int(frame.h) * 8, allocator)
	if out == nil { return nil, .Alloc_Failed }
	err := convert_yuv_to_linear_into(frame, out)
	if err != .None {
		delete(out, allocator)
		return nil, err
	}
	return out, .None
}

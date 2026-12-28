package images

import "core:mem"
import "core:testing"
import r "chiib:render"

approx :: proc(a, b, tol: f32) -> bool {
	d := a - b
	if d < 0 { d = -d }
	return d <= tol
}

// 2x2 RGBA PNG fixture: red, green / blue, white (straight, sRGB)
test_png_2x2 := []u8{
	137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0, 114, 182, 13, 36, 0, 0, 0, 19, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192, 240, 31, 12, 25, 24, 254, 131, 1, 0, 73, 200, 9, 247, 20, 99, 50, 157, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
}

@(test)
test_validate_rejects :: proc(t: ^testing.T) {
	lim := Limits{max_dim = 8192}
	good := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 2, h = 2, pixels = make([]u8, 16)}
	defer delete(good.pixels)
	testing.expect(t, validate(good, lim) == .None)

	bad_len := good
	bad_len.pixels = good.pixels[:8]
	testing.expect(t, validate(bad_len, lim) == .Bad_Desc)

	too_big := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 8193, h = 1, pixels = make([]u8, 8193 * 4)}
	defer delete(too_big.pixels)
	testing.expect(t, validate(too_big, lim) == .Too_Large, "oversize rejects, never silent downscale")

	bt1886 := good
	bt1886.trc = .Bt1886
	testing.expect(t, validate(bt1886, lim) == .None, "Bt1886 active")

	hlg := good
	hlg.trc = .Hlg
	testing.expect(t, validate(hlg, lim) == .None, "Hlg active")

	zero := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 0, h = 4}
	testing.expect(t, validate(zero, lim) == .Bad_Desc)
}

@(test)
test_convert_srgb_premult :: proc(t: ^testing.T) {
	// straight sRGB red 255,0,0 alpha 128 -> linear premultiplied:
	// r = 1.0(srgb) * 128/255; g=b=0
	px := []u8{255, 0, 0, 128}
	desc := Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, premultiplied = false, w = 1, h = 1, pixels = px}
	out, err := convert(desc, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, 128.0 / 255.0, 1e-3), "premultiplied in linear")
	testing.expect(t, approx(c.a, 128.0 / 255.0, 1e-3))
	testing.expect(t, approx(c.g, 0, 1e-4) && approx(c.b, 0, 1e-4))

	// premultiplied-encoded source: stored rgb already premultiplied
	// in encoded space (r=128 with a=128 means straight r=255):
	// un-premultiply -> decode -> premultiply in linear must land at
	// the same linear value as the straight path above.
	desc2 := Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, premultiplied = true, w = 1, h = 1, pixels = []u8{128, 0, 0, 128}}
	out2, err2 := convert(desc2, context.allocator)
	testing.expect(t, err2 == .None)
	defer delete(out2)
	c2 := read_half4(out2, 0)
	testing.expect(t, approx(c2.r, c.r, 2e-3), "premult source round-trips")
}

@(test)
test_mip_averages_in_linear :: proc(t: ^testing.T) {
	// Brightness regression: mips must average LINEAR premultiplied,
	// never encoded values. 2x2 checker red/green/blue/white encoded
	// sRGB -> mip level 1 must equal the mean of decoded linears,
	// which is NOT the decode of the encoded mean (0.5 -> 0.214).
	px := []u8{
		255, 0, 0, 255, 0, 255, 0, 255,
		0, 0, 255, 255, 255, 255, 255, 255,
	}
	desc := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 2, h = 2, pixels = px}
	l0, err := convert(desc, context.allocator)
	testing.expect(t, err == .None)
	defer delete(l0)
	chain, cerr := mip_chain(l0, 2, 2, context.allocator)
	testing.expect(t, cerr == .None)
	defer delete(chain.data)
	testing.expect(t, chain.levels == 2, "2 levels for 2x2 (1x1 tail)")

	mip := read_half4(chain.data, level_offset(chain, 1))
	// mean of linears: r=(1+0+0+1)/4=0.5, g=0.5, b=(0+0+1+1)/4=0.5
	testing.expect(t, approx(mip.r, 0.5, 1e-3), "linear average r")
	testing.expect(t, approx(mip.g, 0.5, 1e-3))
	testing.expect(t, approx(mip.b, 0.5, 1e-3))
	// encoded-mean-then-decode would give 0.214 — explicitly rejected
	testing.expect(t, !approx(mip.r, 0.214, 0.02), "must not average encoded values")
}

@(test)
test_mip_chain_dims :: proc(t: ^testing.T) {
	px := make([]u8, 5 * 3 * 8) // converted RGBA16F level0 bytes
	defer delete(px)
	chain, err := mip_chain(px, 5, 3, context.allocator)
	testing.expect(t, err == .None)
	defer delete(chain.data)
	testing.expect(t, chain.levels == 3, "ilog2(5)+1")
	w1, h1 := level_dims_strict(5, 3, 1)
	testing.expect(t, w1 == 2 && h1 == 1)
	w2, h2 := level_dims_strict(5, 3, 2)
	testing.expect(t, w2 == 1 && h2 == 1)
}

@(test)
test_decode_png_fixture :: proc(t: ^testing.T) {
	desc, err := decode_png(test_png_2x2, context.allocator)
	testing.expect(t, err == .None)
	defer delete(desc.pixels)
	testing.expect(t, desc.w == 2 && desc.h == 2)
	testing.expect(t, desc.format == .Rgba8_Srgb)
	testing.expect(t, desc.pixels[0] == 255 && desc.pixels[3] == 255, "red texel")

	out, cerr := convert(desc, context.allocator)
	testing.expect(t, cerr == .None)
	defer delete(out)
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, 1, 1e-3) && approx(c.g, 0, 1e-3), "red decodes to linear 1,0")

	bad, berr := decode_png([]u8{1, 2, 3}, context.allocator)
	testing.expect(t, berr == .Decode_Failed)
	_ = bad
}

@(test)
test_primaries_identity_and_p3 :: proc(t: ^testing.T) {
	c := r.Color{0.5, 0.25, 0.125, 1}
	testing.expect(t, primaries_to_709(c, .Bt709) == c, "Bt709 identity")
	p3 := primaries_to_709(c, .P3)
	testing.expect(t, p3.a == 1)
	testing.expect(t, p3.r != c.r || p3.g != c.g, "P3 converts")

	// white maps to white
	w := primaries_to_709({1, 1, 1, 1}, .P3)
	testing.expect(t, approx(w.r, 1, 1e-4) && approx(w.g, 1, 1e-4) && approx(w.b, 1, 1e-4), "P3 white -> white")
	// pure P3 green is out of gamut in Rec.709: negative red survives (no clamp)
	g := primaries_to_709({0, 1, 0, 1}, .P3)
	testing.expect(t, g.r < -0.1, "P3 green yields negative linear red")
}

@(test)
test_half_subnormal_and_nan :: proc(t: ^testing.T) {
	// smallest positive subnormal = 2^-24
	v := half_to_f32(0x0001)
	testing.expect(t, approx(v, 5.9604645e-8, 1e-12), "half subnormal 2^-24")
	// largest/first normal boundary: 0x03FF = 1023 * 2^-24
	testing.expect(t, approx(half_to_f32(0x03FF), 1023.0 * 5.9604645e-8, 1e-10))
	// negative zero
	testing.expect(t, half_to_f32(0x8000) == 0)
	// NaN preserves a NaN encoding rather than collapsing to inf
	h := f32_to_half(transmute(f32)u32(0x7FC00000))
	testing.expect(t, (h & 0x7C00) == 0x7C00 && (h & 0x3FF) != 0, "NaN stays NaN")
	hv := half_to_f32(h)
	testing.expect(t, hv != hv, "NaN round-trips as NaN")
	testing.expect(t, f32_to_half(transmute(f32)u32(0x7F800000)) == 0x7C00, "inf stays inf")
}

@(test)
test_pq_203_nit_white :: proc(t: ^testing.T) {
	testing.expect(t, pq_to_linear(0) == 0)
	// signal 1.0 -> 10000 nits -> scene-linear 10000/203
	testing.expect(t, approx(pq_to_linear(1), 10000.0 / 203.0, 1e-3), "PQ peak maps to 203-nit white units")
}

@(test)
test_mip_odd_edge_covers_last_texel :: proc(t: ^testing.T) {
	// 3x1 linear: mip must average all three texels (last odd column kept)
	l0 := make([]byte, 3 * 8)
	defer delete(l0)
	for i in 0..<3 {
		write_half4(l0, i * 8, {f32(i + 1), 0, 0, 1})
	}
	chain, err := mip_chain(l0, 3, 1, context.allocator)
	testing.expect(t, err == .None)
	defer delete(chain.data)
	m := read_half4(chain.data, level_offset(chain, 1))
	testing.expect(t, approx(m.r, 2.0, 1e-3), "3-tap edge mean")

	// 5x1: second dest column covers source columns 2,3,4 (weights equal)
	l5 := make([]byte, 5 * 8)
	defer delete(l5)
	for i in 0..<5 {
		write_half4(l5, i * 8, {f32(i + 1), 0, 0, 1})
	}
	c5, e5 := mip_chain(l5, 5, 1, context.allocator)
	testing.expect(t, e5 == .None)
	defer delete(c5.data)
	testing.expect(t, approx(read_half4(c5.data, level_offset(c5, 1)).r, 1.5, 1e-3), "first pair")
	testing.expect(t, approx(read_half4(c5.data, level_offset(c5, 1) + 8).r, 4.0, 1e-3), "odd edge averages 3 texels")
}

@(test)
test_resize_guards_and_allocator :: proc(t: ^testing.T) {
	px := make([]u8, 4 * 4 * 4)
	defer delete(px)
	for i in 0..<len(px) { px[i] = 255 }
	desc := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 4, h = 4, pixels = px}
	_, _, _, err := resize_for_upload(desc, 0, context.allocator)
	testing.expect(t, err == .Bad_Desc, "max_dim <= 0 rejects")

	// custom tracking allocator: every allocation is freed by the caller/errors
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	al := mem.tracking_allocator(&track)
	conv, cerr := convert(desc, al)
	testing.expect(t, cerr == .None)
	chain, merr := mip_chain(conv, 4, 4, al)
	testing.expect(t, merr == .None)
	res, rw, rh, rerr := resize_for_upload(desc, 2, al)
	testing.expect(t, rerr == .None && rw == 2 && rh == 2)
	delete(res, al)
	delete(chain.data, al)
	delete(conv, al)
	testing.expect(t, len(track.allocation_map) == 0, "all image temporaries freed")
	testing.expect(t, len(track.bad_free_array) == 0)
}

@(test)
test_resize_for_upload :: proc(t: ^testing.T) {
	px := make([]u8, 8 * 8 * 4)
	defer delete(px)
	for i in 0..<len(px) { px[i] = 200 }
	desc := Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 8, h = 8, pixels = px}
	out, w, h, err := resize_for_upload(desc, 2, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	testing.expect(t, w == 2 && h == 2, "halved to fit")
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, r.srgb_to_linear(200.0 / 255.0) * (200.0 / 255.0), 2e-3), "uniform premultiplied stays uniform")
}

@(test)
test_color_range_limited_expansion :: proc(t: ^testing.T) {
	px := [8]u8{16, 16, 16, 255, 235, 235, 235, 255}
	desc := Tex_Desc{format = .Rgba8_Srgb, trc = .Linear, color_range = .Limited, w = 2, h = 1, pixels = px[:]}
	out, err := convert(desc, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	c0 := read_half4(out, 0)
	c1 := read_half4(out, 8)
	testing.expect(t, approx(c0.r, 0.0, 1e-3), "limited 16 maps to 0.0")
	testing.expect(t, approx(c1.r, 1.0, 1e-3), "limited 235 maps to 1.0")
}

@(test)
test_bt1886_and_hlg_decode :: proc(t: ^testing.T) {
	v := bt1886_to_linear(0.5)
	testing.expect(t, approx(v, 0.18946454, 1e-5), "Bt1886 pure 2.4 power law, no black lift")
	testing.expect(t, bt1886_to_linear(0) == 0 && bt1886_to_linear(-1) == 0)
	testing.expect(t, approx(bt1886_to_linear(1), 1, 1e-5))

	// neutral 75% HLG -> ~1.0 scene-linear (203-nit reference white)
	hlg := hlg_to_linear({0.75, 0.75, 0.75, 1})
	testing.expect(t, approx(hlg.r, 1.0, 2e-3), "75% HLG reference white")
	testing.expect(t, approx(hlg.g, 1.0, 2e-3) && approx(hlg.b, 1.0, 2e-3))
	testing.expect(t, hlg.a == 1)
	black := hlg_to_linear({0, 0, 0, 1})
	testing.expect(t, black.r == 0 && black.g == 0 && black.b == 0, "HLG black")
	peak := hlg_to_linear({1, 1, 1, 1})
	testing.expect(t, approx(peak.r, 1000.0 / 203.0, 0.05), "HLG peak maps to nominal peak / 203")
	// inverse OETF low segment exactness: E'=0.5 -> E=1/12
	testing.expect(t, approx(hlg_inv_oetf(0.5), 1.0 / 12.0, 1e-6))

	// generic convert path honors both new TRCs
	px := []u8{128, 128, 128, 255}
	out, err := convert(Tex_Desc{format = .Rgba8_Srgb, trc = .Bt1886, w = 1, h = 1, pixels = px}, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, bt1886_to_linear(128.0 / 255.0), 2e-3))
}

@(test)
test_bt601_primaries_matrices :: proc(t: ^testing.T) {
	white := r.Color{1, 1, 1, 1}
	for p in ([2]Primaries{.Bt601_Ntsc, .Bt601_Pal}) {
		w := primaries_to_709(white, p)
		testing.expect(t, approx(w.r, 1, 1e-5) && approx(w.g, 1, 1e-5) && approx(w.b, 1, 1e-5), "SD white -> Rec.709 white")
	}
	// red primary maps to a positive red, distinct from Bt709 identity
	red := r.Color{1, 0, 0, 1}
	n := primaries_to_709(red, .Bt601_Ntsc)
	pal := primaries_to_709(red, .Bt601_Pal)
	testing.expect(t, n.r < 1.0 && n.g > 0.0, "NTSC red differs from 709")
	testing.expect(t, pal.r > 1.0, "PAL red expands into 709")
	pal_green := primaries_to_709(r.Color{0, 1, 0, 1}, .Bt601_Pal)
	testing.expect(t, pal_green.r < 0.0, "PAL green yields negative linear red")
}

@(test)
test_yuv_420p_limited_bt709 :: proc(t: ^testing.T) {
	// 2x2 solid white (Y=235, U=V=128): limited BT.709 -> linear white.
	y := [4]u8{235, 235, 235, 235}
	u := [1]u8{128}
	v := [1]u8{128}
	frame := YUV_Frame{
		format = .Yuv420p, w = 2, h = 2,
		planes = {cast([^]u8)&y[0], cast([^]u8)&u[0], cast([^]u8)&v[0]},
		linesize = {2, 1, 1},
		plane_bytes = {4, 1, 1},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	out, err := convert_yuv_to_linear(frame, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, 1, 2e-3) && approx(c.g, 1, 2e-3) && approx(c.b, 1, 2e-3) && approx(c.a, 1, 1e-6), "limited white")

	// black Y=16 -> linear 0
	y_black := [4]u8{16, 16, 16, 16}
	frame.planes[0] = cast([^]u8)&y_black[0]
	out2, err2 := convert_yuv_to_linear(frame, context.allocator)
	testing.expect(t, err2 == .None)
	defer delete(out2)
	b := read_half4(out2, 0)
	testing.expect(t, b.r == 0 && b.g == 0 && b.b == 0 && b.a == 1, "limited black")
}

@(test)
test_yuv_full_range_separate_matrix :: proc(t: ^testing.T) {
	// Full-range 8-bit: white 255 -> 1.0; neutral chroma 128.
	// Matrix separate from primaries: BT.601 matrix with BT.709 primaries.
	y := [1]u8{255}
	u := [1]u8{128}
	v := [1]u8{128}
	frame := YUV_Frame{
		format = .Yuv420p, w = 1, h = 1,
		planes = {cast([^]u8)&y[0], cast([^]u8)&u[0], cast([^]u8)&v[0]},
		linesize = {1, 1, 1}, plane_bytes = {1, 1, 1},
		yuv_matrix = .Bt601, primaries = .Bt709, trc = .Srgb, color_range = .Full,
	}
	out, err := convert_yuv_to_linear(frame, context.allocator)
	testing.expect(t, err == .None)
	defer delete(out)
	c := read_half4(out, 0)
	testing.expect(t, approx(c.r, 1, 2e-3) && approx(c.g, 1, 2e-3) && approx(c.b, 1, 2e-3))
	// chroma 128 is neutral even under BT.601 matrix
	u[0] = 128
	out2, err2 := convert_yuv_to_linear(frame, context.allocator)
	testing.expect(t, err2 == .None)
	defer delete(out2)
	c2 := read_half4(out2, 0)
	testing.expect(t, approx(c2.r, c2.g, 2e-3) && approx(c2.g, c2.b, 2e-3), "neutral chroma stays gray")
}

@(test)
test_yuv_nv12_p010_yuv420p10 :: proc(t: ^testing.T) {
	// NV12 2x2 full white limited
	ny := [4]u8{235, 235, 235, 235}
	nuv := [2]u8{128, 128}
	fnv12 := YUV_Frame{
		format = .Nv12, w = 2, h = 2,
		planes = {cast([^]u8)&ny[0], cast([^]u8)&nuv[0], nil},
		linesize = {2, 2, 0}, plane_bytes = {4, 2, 0},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	o1, e1 := convert_yuv_to_linear(fnv12, context.allocator)
	testing.expect(t, e1 == .None)
	defer delete(o1)
	w1 := read_half4(o1, 0)
	testing.expect(t, approx(w1.r, 1, 2e-3) && approx(w1.g, 1, 2e-3) && approx(w1.b, 1, 2e-3))

	// P010 2x2 limited white: Y=64<<6, UV=512<<6
	py := [4]u16{940 << 6, 940 << 6, 940 << 6, 940 << 6}
	puv := [2]u16{512 << 6, 512 << 6}
	fp010 := YUV_Frame{
		format = .P010, w = 2, h = 2,
		planes = {cast([^]u8)&py[0], cast([^]u8)&puv[0], nil},
		linesize = {4, 4, 0}, plane_bytes = {8, 8, 0},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	o2, e2 := convert_yuv_to_linear(fp010, context.allocator)
	testing.expect(t, e2 == .None)
	defer delete(o2)
	w2 := read_half4(o2, 0)
	testing.expect(t, approx(w2.r, 1, 2e-3) && approx(w2.g, 1, 2e-3) && approx(w2.b, 1, 2e-3))

	// Yuv420p10 2x2 limited white: Y=876+64=940, U=V=512
	y10 := [4]u16{940, 940, 940, 940}
	u10 := [1]u16{512}
	v10 := [1]u16{512}
	f10 := YUV_Frame{
		format = .Yuv420p10, w = 2, h = 2,
		planes = {cast([^]u8)&y10[0], cast([^]u8)&u10[0], cast([^]u8)&v10[0]},
		linesize = {4, 2, 2}, plane_bytes = {8, 2, 2},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	o3, e3 := convert_yuv_to_linear(f10, context.allocator)
	testing.expect(t, e3 == .None)
	defer delete(o3)
	w3 := read_half4(o3, 0)
	testing.expect(t, approx(w3.r, 1, 2e-3) && approx(w3.g, 1, 2e-3) && approx(w3.b, 1, 2e-3))
}

@(test)
test_yuv_negative_stride_odd_dims_and_into :: proc(t: ^testing.T) {
	// 3x3 limited BT.709: top row black (16), bottom row white (235),
	// stored bottom-up with negative stride pointing at displayed row 0.
	// low-to-high memory: bottom displayed row first (16), top last (235)
	y := [9]u8{
		16, 16, 16,
		128, 128, 128,
		235, 235, 235,
	}
	u := [4]u8{128, 128, 128, 128}
	v := [4]u8{128, 128, 128, 128}
	frame := YUV_Frame{
		format = .Yuv420p, w = 3, h = 3,
		planes = {cast([^]u8)&y[6], cast([^]u8)&u[2], cast([^]u8)&v[2]},
		linesize = {-3, -2, -2},
		plane_bytes = {9, 4, 4},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	dst := make([]byte, 3 * 3 * 8)
	defer delete(dst)
	err := convert_yuv_to_linear_into(frame, dst)
	testing.expect(t, err == .None, "negative stride + odd dims convert")
	if err == .None {
		// displayed row 0 is y[0..3] (235 -> white); row 2 is y[6..9] (16 -> black)
		top := read_half4(dst, 0)
		bot := read_half4(dst, (2 * 3 + 1) * 8)
		testing.expect(t, approx(top.r, 1, 2e-3), "row 0 white")
		testing.expect(t, bot.r == 0 && bot.g == 0 && bot.b == 0, "row 2 black")
	}
	// short destination is rejected
	testing.expect(t, convert_yuv_to_linear_into(frame, dst[:8]) == .Bad_Desc)
	// under-sized plane span is rejected instead of reading past bounds
	bad := frame
	bad.plane_bytes[0] = 8
	testing.expect(t, convert_yuv_to_linear_into(bad, dst) == .Bad_Desc)
}

@(test)
test_yuv_lut_matches_exact_trc :: proc(t: ^testing.T) {
	// solid mid-gray limited BT.709 with sRGB and Bt1886: LUT path must
	// stay within tight tolerance of the exact scalar decode.
	y := [1]u8{126}
	u := [1]u8{128}
	v := [1]u8{128}
	for trc in ([2]Trc{.Srgb, .Bt1886}) {
		frame := YUV_Frame{
			format = .Yuv420p, w = 1, h = 1,
			planes = {cast([^]u8)&y[0], cast([^]u8)&u[0], cast([^]u8)&v[0]},
			linesize = {1, 1, 1}, plane_bytes = {1, 1, 1},
			yuv_matrix = .Bt709, primaries = .Bt709, trc = trc, color_range = .Limited,
		}
		out, err := convert_yuv_to_linear(frame, context.allocator)
		testing.expect(t, err == .None)
		defer delete(out)
		c := read_half4(out, 0)
		enc := f32((126.0 - 16.0) / 219.0)
		exact: f32
		switch trc {
		case .Srgb: exact = r.srgb_to_linear(enc)
		case .Bt1886: exact = bt1886_to_linear(enc)
		case .Linear, .Pq, .Hlg:
		}
		testing.expect(t, approx(c.r, exact, 1e-3), "LUT matches exact TRC")
	}
}

@(test)
test_yuv_nv21_matches_nv12_with_swapped_chroma :: proc(t: ^testing.T) {
	y_data := [8]u8{40, 60, 180, 220, 50, 90, 200, 235}
	// 4x2 luma -> 2x2 chroma; Nv12 stores U,V pairs, Nv21 stores V,U pairs.
	nv12_data := [4]u8{90, 160, 150, 110}
	nv21_data := [4]u8{160, 90, 110, 150}
	frame12 := YUV_Frame{
		format = .Nv12, w = 4, h = 2,
		planes = {cast([^]u8)&y_data[0], cast([^]u8)&nv12_data[0], nil},
		linesize = {4, 4, 0}, plane_bytes = {8, 4, 0},
		yuv_matrix = .Bt709, primaries = .Bt709, trc = .Bt1886, color_range = .Limited,
	}
	frame21 := frame12
	frame21.format = .Nv21
	frame21.planes[1] = cast([^]u8)&nv21_data[0]
	o12, e12 := convert_yuv_to_linear(frame12, context.allocator)
	testing.expect(t, e12 == .None)
	defer delete(o12)
	o21, e21 := convert_yuv_to_linear(frame21, context.allocator)
	testing.expect(t, e21 == .None)
	defer delete(o21)
	testing.expect(t, len(o12) == len(o21))
	for i in 0..<len(o12) {
		testing.expect(t, o12[i] == o21[i], "Nv21 equals Nv12 with swapped chroma bytes")
	}
	// Feeding the Nv21 chroma buffer as Nv12 must differ on non-neutral chroma.
	frame12_wrong := frame12
	frame12_wrong.planes[1] = frame21.planes[1]
	ow, ew := convert_yuv_to_linear(frame12_wrong, context.allocator)
	testing.expect(t, ew == .None)
	defer delete(ow)
	differs := false
	for i in 0..<len(o12) {
		if o12[i] != ow[i] { differs = true; break }
	}
	testing.expect(t, differs, "swapped chroma changes output")
}

// 1x1 QOI RGBA pixel (10, 20, 30, 255): 14-byte header + QOI_OP_RGBA (0xff, r, g, b, a) + 8-byte end marker.
test_qoi_1x1 := []u8{
	'q', 'o', 'i', 'f',
	0, 0, 0, 1, // width = 1
	0, 0, 0, 1, // height = 1
	4,          // channels = RGBA
	0,          // colorspace = sRGB with linear alpha
	0xff, 10, 20, 30, 255,
	0, 0, 0, 0, 0, 0, 0, 1,
}

// 1x1 baseline 8-bit grayscale JPEG (SOI, APP0, DQT, SOF0 1x1x1, DHT DC/AC, SOS, 1-block scan, EOI).
test_jpeg_1x1 := []u8{
	0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x01, 0x00, 0x48,
	0x00, 0x48, 0x00, 0x00, 0xff, 0xdb, 0x00, 0x43, 0x00, 0x03, 0x02, 0x02, 0x03, 0x02, 0x02, 0x03,
	0x03, 0x03, 0x03, 0x04, 0x03, 0x03, 0x04, 0x05, 0x08, 0x05, 0x05, 0x04, 0x04, 0x05, 0x0a, 0x07,
	0x07, 0x06, 0x08, 0x0c, 0x0a, 0x0c, 0x0c, 0x0b, 0x0a, 0x0b, 0x0b, 0x0d, 0x0e, 0x12, 0x10, 0x0d,
	0x0e, 0x11, 0x0e, 0x0b, 0x0b, 0x10, 0x16, 0x10, 0x11, 0x13, 0x14, 0x15, 0x15, 0x15, 0x0c, 0x0f,
	0x17, 0x18, 0x16, 0x14, 0x18, 0x12, 0x14, 0x15, 0x14, 0xff, 0xc0, 0x00, 0x0b, 0x08, 0x00, 0x01,
	0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xff, 0xc4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0xff, 0xc4, 0x00, 0x14,
	0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3f, 0x00, 0x37, 0xff, 0xd9,
}

@(test)
test_decode_bytes_sniffs_formats :: proc(t: ^testing.T) {
	// PNG via decode_bytes
	d_png, e_png := decode_bytes(test_png_2x2, context.allocator)
	testing.expect(t, e_png == .None, "decode_bytes sniffs PNG")
	defer delete(d_png.pixels)
	testing.expect(t, d_png.w == 2 && d_png.h == 2 && d_png.pixels[0] == 255 && d_png.pixels[3] == 255)

	// QOI via decode_bytes
	d_qoi, e_qoi := decode_bytes(test_qoi_1x1, context.allocator)
	testing.expect(t, e_qoi == .None, "decode_bytes sniffs QOI")
	defer delete(d_qoi.pixels)
	testing.expect(t, d_qoi.w == 1 && d_qoi.h == 1)
	testing.expect(t, d_qoi.pixels[0] == 10 && d_qoi.pixels[1] == 20 && d_qoi.pixels[2] == 30 && d_qoi.pixels[3] == 255)

	// JPEG via decode_jpeg and decode_bytes
	d_jpg, e_jpg := decode_jpeg(test_jpeg_1x1, context.allocator)
	testing.expect(t, e_jpg == .None, "decode_jpeg decodes 1x1 JPEG")
	defer delete(d_jpg.pixels)
	testing.expect(t, d_jpg.w == 1 && d_jpg.h == 1 && d_jpg.format == .Rgba8_Srgb && d_jpg.pixels[3] == 255)

	d_jpg2, e_jpg2 := decode_bytes(test_jpeg_1x1, context.allocator)
	testing.expect(t, e_jpg2 == .None, "decode_bytes sniffs JPEG")
	defer delete(d_jpg2.pixels)
	testing.expect(t, d_jpg2.w == 1 && d_jpg2.h == 1 && d_jpg2.pixels[0] == d_jpg.pixels[0])

	// Empty, garbage, and missing file return Decode_Failed
	_, e_empty := decode_bytes(nil, context.allocator)
	testing.expect(t, e_empty == .Decode_Failed)
	_, e_bad := decode_bytes([]u8{1, 2, 3, 4}, context.allocator)
	testing.expect(t, e_bad == .Decode_Failed)
	_, e_file := decode_file("/nonexistent/chiib_test_missing.png", context.allocator)
	testing.expect(t, e_file == .Decode_Failed)
}

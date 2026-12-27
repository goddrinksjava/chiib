package images

// Image pipeline pure math (plan §5). Synchronous, allocator-explicit,
// no GPU types. The one conversion point lives here: decode ->
// un-premultiply -> TRC-decode to linear -> primaries matrix to
// Rec.709-linear -> premultiply -> mip chain. Backends consume the
// converted scratch identically, so CPU and GPU color math cannot
// diverge (§8). Glyph/mask atlases are exempt (coverage, not color).

import "core:mem"
import r "chiib:render"
import "core:math"

Pix_Format :: enum { Rgba8_Srgb, Bgra8_Srgb, Rgba16_Float, Rgba32_Float, Rgb10_A2, R8 }

Primaries :: enum { Bt709, Bt2020, P3, Bt601_Ntsc, Bt601_Pal }

Trc :: enum { Srgb, Linear, Pq, Bt1886, Hlg }

Color_Range :: enum u8 { Full, Limited }

Tex_Desc :: struct {
	format:        Pix_Format,
	primaries:     Primaries,
	trc:           Trc,
	premultiplied: bool, // alpha interpretation of `pixels`
	color_range:   Color_Range, // zero value = Full
	w, h:          i32,
	pixels:        []byte, // borrowed by validate; convert copies
}

// Tex_Error is the typed registration failure set (§5 limits policy).
// Oversize/alloc failures reject at registration — never a silent
// downscale (downscaling is the caller's explicit resize_for_upload).
Tex_Error :: enum {
	None,
	Too_Large,
	Alloc_Failed,
	Bad_Desc, // zero dims, unknown format/trc combo, byte-length mismatch
	Decode_Failed,
	Unsupported,
}

// Limits mirrors ShellConfig surface (§5): queried at registration.
Limits :: struct {
	max_dim:         i32, // backend capability clamped by app config (default 8192)
	max_total_bytes: int, // 0 = unbounded-but-reported
}

// bytes_per_pixel for each format.
bytes_per_pixel :: proc(fmt: Pix_Format) -> int {
	switch fmt {
	case .Rgba8_Srgb, .Bgra8_Srgb: return 4
	case .Rgba16_Float: return 8
	case .Rgba32_Float: return 16
	case .Rgb10_A2: return 4
	case .R8: return 1
	}
	return 4
}

// expected_bytes validates desc dimensions against the payload length.
expected_bytes :: proc(desc: Tex_Desc) -> int {
	if desc.w <= 0 || desc.h <= 0 { return -1 }
	return int(desc.w) * int(desc.h) * bytes_per_pixel(desc.format)
}

// validate checks a descriptor against limits without touching pixels.
// Order: shape errors (Bad_Desc) before budget errors (Too_Large), so
// callers can distinguish "fix your desc" from "respect the cap".
validate :: proc(desc: Tex_Desc, limits: Limits) -> Tex_Error {
	exp := expected_bytes(desc)
	if exp < 0 || len(desc.pixels) != exp { return .Bad_Desc }
	switch desc.trc {
	case .Srgb, .Linear, .Pq, .Bt1886, .Hlg:
	}
	if limits.max_dim > 0 && (desc.w > limits.max_dim || desc.h > limits.max_dim) {
		return .Too_Large
	}
	if limits.max_total_bytes > 0 && exp > limits.max_total_bytes {
		return .Too_Large
	}
	return .None
}

// Mip_Chain is converted level-0 (scene-linear premultiplied Rec.709,
// RGBA16F texels) plus its box-downsampled pyramid. Levels are
// allocator-owned slices in `data` at cumulative offsets.
Mip_Chain :: struct {
	w, h:   i32,
	levels: i32, // ilog2(max(w,h))+1, 1x1 tail included
	data:   []byte, // float16x4 per texel (8 bytes)
}

// level_dims returns (w,h) of level i (i=0 is full size).
level_dims :: proc(chain: Mip_Chain, i: i32) -> (i32, i32) {
	w, h := chain.w, chain.h
	for l in i32(0)..<i {
		w = max(w / 2, 1)
		h = max(h / 2, 1)
	}
	return w, h
}

// level_offset returns the byte offset of level i in chain.data.
level_offset :: proc(chain: Mip_Chain, i: i32) -> int {
	off := 0
	for l in i32(0)..<i {
		w, h := level_dims_strict(chain.w, chain.h, l)
		off += int(w) * int(h) * 8
	}
	return off
}

level_dims_strict :: proc(w0, h0, i: i32) -> (i32, i32) {
	w, h := w0, h0
	for l in i32(0)..<i {
		w = max(w / 2, 1)
		h = max(h / 2, 1)
	}
	return w, h
}

// convert runs the one conversion point: Tex_Desc -> linear
// premultiplied Rec.709 RGBA16F level-0. Steps: read texel per format
// (+ byte swap for BGRA); when `premultiplied`, divide RGB by alpha in
// encoded space (alpha == 0 zeroes the texel); TRC-decode to linear;
// primaries matrix to Rec.709 (negative out-of-gamut values kept);
// premultiply in linear space. Bt1886 applies the pure 2.4 power law and
// Hlg applies the inverse OETF plus BT.2100/BT.2408 OOTF.
convert :: proc(desc: Tex_Desc, allocator: mem.Allocator) -> ([]byte, Tex_Error) {
	exp := expected_bytes(desc)
	if exp < 0 || len(desc.pixels) != exp { return nil, .Bad_Desc }
	out := make([]byte, int(desc.w) * int(desc.h) * 8, allocator)
	if out == nil { return nil, .Alloc_Failed }
	bpp := bytes_per_pixel(desc.format)
	for y in 0..<int(desc.h) {
		for x in 0..<int(desc.w) {
			i := (y * int(desc.w) + x) * bpp
			c := read_texel(desc, desc.pixels[i:i+bpp]) // encoded, as stored
			if desc.premultiplied {
				if c.a > 0 {
					c.r /= c.a; c.g /= c.a; c.b /= c.a
				} else {
					c = {0, 0, 0, 0}
				}
			}
			if desc.color_range == .Limited {
				scale := f32(255.0 / 219.0)
				bias := f32(16.0 / 255.0)
				c.r = clamp01((c.r - bias) * scale)
				c.g = clamp01((c.g - bias) * scale)
				c.b = clamp01((c.b - bias) * scale)
			}
			lin := trc_decode(c, desc.trc)
			lin = primaries_to_709(lin, desc.primaries)
			pre := r.premultiplied(lin)
			write_half4(out, (y * int(desc.w) + x) * 8, pre)
		}
	}
	return out, .None
}

// convert_rgba8_srgb_premul_to_linear_into converts premultiplied sRGB RGBA8
// (`w*h*4` bytes) into linear premultiplied Rec.709 RGBA16F (`w*h*8` bytes)
// in-place into caller-owned `dst_rgba16f` with zero heap allocations.
// Matches `convert` math for `.Rgba8_Srgb` / `.Bt709` / `.Srgb` / premultiplied.
convert_rgba8_srgb_premul_to_linear_into :: proc(
	src_rgba8: []byte,
	dst_rgba16f: []byte,
	w, h: i32,
) -> Tex_Error {
	if w <= 0 || h <= 0 { return .Bad_Desc }
	n := int(w) * int(h)
	if len(src_rgba8) < n * 4 || len(dst_rgba16f) < n * 8 { return .Bad_Desc }
	for i in 0..<n {
		si := i * 4
		a_u8 := src_rgba8[si + 3]
		if a_u8 == 0 {
			write_half4(dst_rgba16f, i * 8, {0, 0, 0, 0})
			continue
		}
		a := f32(a_u8) / 255.0
		inv_a := 1.0 / a
		sr := clamp01((f32(src_rgba8[si + 0]) / 255.0) * inv_a)
		sg := clamp01((f32(src_rgba8[si + 1]) / 255.0) * inv_a)
		sb := clamp01((f32(src_rgba8[si + 2]) / 255.0) * inv_a)
		lr := r.srgb_to_linear(sr) * a
		lg := r.srgb_to_linear(sg) * a
		lb := r.srgb_to_linear(sb) * a
		write_half4(dst_rgba16f, i * 8, {lr, lg, lb, a})
	}
	return .None
}

read_texel :: proc(desc: Tex_Desc, px: []byte) -> r.Color {
	switch desc.format {
	case .Rgba8_Srgb:
		return {f32(px[0]) / 255.0, f32(px[1]) / 255.0, f32(px[2]) / 255.0, f32(px[3]) / 255.0}
	case .Bgra8_Srgb:
		return {f32(px[2]) / 255.0, f32(px[1]) / 255.0, f32(px[0]) / 255.0, f32(px[3]) / 255.0}
	case .Rgba16_Float:
		return {half_to_f32(load_u16(px[0:])), half_to_f32(load_u16(px[2:])), half_to_f32(load_u16(px[4:])), half_to_f32(load_u16(px[6:]))}
	case .Rgba32_Float:
		return {load_f32(px[0:]), load_f32(px[4:]), load_f32(px[8:]), load_f32(px[12:])}
	case .Rgb10_A2:
		v := u32(px[0]) | u32(px[1]) << 8 | u32(px[2]) << 16 | u32(px[3]) << 24
		return {f32(v&0x3FF) / 1023.0, f32((v>>10)&0x3FF) / 1023.0, f32((v>>20)&0x3FF) / 1023.0, f32((v>>30)&0x3) / 3.0}
	case .R8:
		v := f32(px[0]) / 255.0
		return {v, v, v, 1.0}
	}
	return {}
}

load_u16 :: proc(b: []byte) -> u16 { return u16(b[0]) | u16(b[1]) << 8 }
load_f32 :: proc(b: []byte) -> f32 {
	bits := u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
	return transmute(f32)bits
}

// trc_decode maps encoded RGB to linear light. Alpha is coverage and
// passes through unchanged (never TRC-decoded). Bt1886 is the pure 2.4
// power law with no black lift; Hlg decodes the RGB triple together
// through the inverse OETF and display-referred OOTF (1.0 == 203 nits).
trc_decode :: proc(c: r.Color, trc: Trc) -> r.Color {
	switch trc {
	case .Linear: return c
	case .Srgb:
		return {r.srgb_to_linear(c.r), r.srgb_to_linear(c.g), r.srgb_to_linear(c.b), c.a}
	case .Pq:
		return {pq_to_linear(c.r), pq_to_linear(c.g), pq_to_linear(c.b), c.a}
	case .Bt1886:
		return {bt1886_to_linear(c.r), bt1886_to_linear(c.g), bt1886_to_linear(c.b), c.a}
	case .Hlg:
		return hlg_to_linear(c)
	}
	return c
}

// bt1886_to_linear decodes one BT.1886 component (pure 2.4 power law, no
// black lift).
bt1886_to_linear :: proc "contextless" (v: f32) -> f32 {
	if !(v > 0) { return 0 }
	return math.pow(clamp01(v), 2.4)
}

// hlg_inv_oetf inverts the BT.2100 HLG OETF on one [0,1] signal value.
hlg_inv_oetf :: proc "contextless" (e: f32) -> f32 {
	a :: f32(0.17883277)
	b :: f32(0.28466892)
	c :: f32(0.55991073)
	x := clamp01(e)
	if x <= 0.5 { return x * x / 3.0 }
	return (math.exp((x - c) / a) + b) / 12.0
}

// hlg_to_linear decodes an encoded HLG RGB triple to scene-linear where
// 1.0 is the 203-nit reference white: inverse OETF per channel followed
// by the display-referred OOTF (nominal peak 1000 cd/m^2, gamma 1.2).
hlg_to_linear :: proc "contextless" (c: r.Color) -> r.Color {
	e := r.Color{hlg_inv_oetf(c.r), hlg_inv_oetf(c.g), hlg_inv_oetf(c.b), c.a}
	ys := f32(0.2627) * e.r + f32(0.6780) * e.g + f32(0.0593) * e.b
	if !(ys > 0) { return {0, 0, 0, c.a} }
	gain := f32(1000.0 / 203.0) * math.pow(ys, 0.2)
	return {e.r * gain, e.g * gain, e.b * gain, c.a}
}

// pq_to_linear inverts ST 2084 (signal EOTF^{-1} domain: input is the
// PQ-encoded component in [0,1] of a 10/12-bit code value) and returns
// scene-linear where 1.0 is the 203-nit SDR reference white (BT.2408).
pq_to_linear :: proc "contextless" (v: f32) -> f32 {
	if !(v > 0) { return 0 }
	m1 := f32(0.1593017578125)
	m2 := f32(78.84375)
	c1 := f32(0.8359375)
	c2 := f32(18.8515625)
	c3 := f32(18.6875)
	vp := math.pow(clamp01(v), 1.0 / m2)
	num := max(vp - c1, 0)
	den := c2 - c3 * vp
	if den <= 0 { return 0 }
	return math.pow(num / den, 1.0 / m1) * (10000.0 / 203.0)
}

// primaries_to_709 converts linear RGB between primaries via XYZ
// (D65 for Bt709/P3; Bt2020 D65 as well). Identity for Bt709.
// Out-of-gamut negative Rec.709 values are preserved (never clamped).
primaries_to_709 :: proc(c: r.Color, from: Primaries) -> r.Color {
	switch from {
	case .Bt709: return c
	case .P3:
		// True P3(D65) -> Bt.709(D65) linear matrix.
		m := [3][3]f32{
			{1.2249401, -0.2249401, 0.0},
			{-0.0420569, 1.0420569, 0.0},
			{-0.0196376, -0.0786360, 1.0982736},
		}
		return apply3(c, m)
	case .Bt2020:
		// Bt2020 -> Bt709 linear matrix (BT.2087, D65 both):
		m := [3][3]f32{
			{1.660491383824, -0.587641484245, -0.072849899579},
			{-0.124550474774, 1.132201049351, -0.007650574577},
			{-0.018347580304, -0.145305248662, 1.163652828966},
		}
		return apply3(c, m)
	case .Bt601_Ntsc:
		// SMPTE 170M 525-line (D65) -> Rec.709 linear, XYZ-derived.
		m := [3][3]f32{
			{0.939542064, 0.050181357, 0.010276579},
			{0.017772223, 0.965792862, 0.016434914},
			{-0.001621600, -0.004369750, 1.005991350},
		}
		return apply3(c, m)
	case .Bt601_Pal:
		// BT.470BG 625-line (D65) -> Rec.709 linear, XYZ-derived.
		m := [3][3]f32{
			{1.044043209, -0.044043209, 0.0},
			{0.0, 1.0, 0.0},
			{0.0, 0.011793378, 0.988206622},
		}
		return apply3(c, m)
	}
	return c
}

apply3 :: proc(c: r.Color, m: [3][3]f32) -> r.Color {
	return {
		m[0][0] * c.r + m[0][1] * c.g + m[0][2] * c.b,
		m[1][0] * c.r + m[1][1] * c.g + m[1][2] * c.b,
		m[2][0] * c.r + m[2][1] * c.g + m[2][2] * c.b,
		c.a,
	}
}

// mip_chain builds the full pyramid over converted linear
// premultiplied level-0 (RGBA16F). 2x2 box downsample; odd edges
// replicate the edge texel. The generator never sees encoded values.
mip_chain :: proc(level0: []byte, w, h: i32, allocator: mem.Allocator) -> (Mip_Chain, Tex_Error) {
	if w <= 0 || h <= 0 || len(level0) != int(w) * int(h) * 8 { return {}, .Bad_Desc }
	levels := ilog2(max(w, h)) + 1
	total := 0
	cw, ch := w, h
	for l in i32(0)..<levels {
		total += int(cw) * int(ch) * 8
		cw = max(cw / 2, 1)
		ch = max(ch / 2, 1)
	}
	data := make([]byte, total, allocator)
	if data == nil { return {}, .Alloc_Failed }
	copy(data, level0)
	// build levels
	src_off := 0
	sw, sh := w, h
	for l in i32(1)..<levels {
		dw, dh := max(sw / 2, 1), max(sh / 2, 1)
		dst_off := src_off + int(sw) * int(sh) * 8
		for y in 0..<int(dh) {
			for x in 0..<int(dw) {
				yc := edge_taps(y, int(dh), int(sh))
				xc := edge_taps(x, int(dw), int(sw))
				sum: r.Color
				cnt: f32 = 0
				for dy in 0..<yc.n {
					for dx in 0..<xc.n {
						sx := min(2 * x + dx, int(sw) - 1)
						sy := min(2 * y + dy, int(sh) - 1)
						sum = addc(sum, read_half4(data, src_off + (sy * int(sw) + sx) * 8))
						cnt += 1
					}
				}
				inv := 1.0 / cnt
				write_half4(data, dst_off + (y * int(dw) + x) * 8, {sum.r * inv, sum.g * inv, sum.b * inv, sum.a * inv})
			}
		}
		src_off = dst_off
		sw, sh = dw, dh
	}
	return Mip_Chain{w = w, h = h, levels = levels, data = data}, .None
}

Taps :: struct { n: int }

// edge_taps returns the source tap count for dest index `i` covering
// source dimension `src`: the odd last column/row (src >= 3) takes a
// third tap so the edge texel is never dropped.
edge_taps :: proc(i, dst_dim, src: int) -> Taps {
	if dst_dim > 1 && i == dst_dim - 1 && src >= 3 && (src & 1) == 1 {
		return {3}
	}
	if dst_dim == 1 && src >= 3 {
		return {3}
	}
	return {2}
}

ilog2 :: proc(v: i32) -> i32 {
	n: i32 = 0
	x := v
	for x > 1 { x >>= 1; n += 1 }
	return n
}

// resize_for_upload is the caller's explicit downscale (§5 policy):
// converts then box-downsamples to fit max_dim by repeated halving in
// linear space, returning fresh converted RGBA16F level-0 data. Never
// called implicitly by registration.
resize_for_upload :: proc(desc: Tex_Desc, max_dim: i32, allocator: mem.Allocator) -> ([]byte, i32, i32, Tex_Error) {
	if max_dim <= 0 { return nil, 0, 0, .Bad_Desc }
	conv, err := convert(desc, allocator)
	if err != .None { return nil, 0, 0, err }
	w, h := desc.w, desc.h
	cur := conv
	for w > max_dim || h > max_dim {
		nw, nh := max(w / 2, 1), max(h / 2, 1)
		next := make([]byte, int(nw) * int(nh) * 8, allocator)
		if next == nil { delete(cur, allocator); return nil, 0, 0, .Alloc_Failed }
		for y in 0..<int(nh) {
			for x in 0..<int(nw) {
				yc := edge_taps(y, int(nh), int(h))
				xc := edge_taps(x, int(nw), int(w))
				sum: r.Color
				cnt: f32 = 0
				for dy in 0..<yc.n {
					for dx in 0..<xc.n {
						sx := min(2 * x + dx, int(w) - 1)
						sy := min(2 * y + dy, int(h) - 1)
						sum = addc(sum, read_half4(cur, (sy * int(w) + sx) * 8))
						cnt += 1
					}
				}
				inv := 1.0 / cnt
				write_half4(next, (y * int(nw) + x) * 8, {sum.r * inv, sum.g * inv, sum.b * inv, sum.a * inv})
			}
		}
		delete(cur, allocator)
		cur = next
		w, h = nw, nh
	}
	return cur, w, h, .None
}

addc :: proc(a, b: r.Color) -> r.Color { return {a.r + b.r, a.g + b.g, a.b + b.b, a.a + b.a} }
clamp01 :: proc "contextless" (v: f32) -> f32 { return min(max(v, 0), 1) }

// half float codec (IEEE 754 binary16, round-to-nearest-even on write).
f32_to_half :: proc(v: f32) -> u16 {
	bits := transmute(u32)v
	sign := (bits >> 16) & 0x8000
	exp := int((bits >> 23) & 0xFF) - 112
	frac := bits & 0x7FFFFF
	if exp == 143 && frac != 0 {
		// NaN: keep a quiet NaN payload instead of collapsing to infinity
		return u16(sign | 0x7E00 | (frac >> 13))
	}
	if exp >= 31 { return u16(sign | 0x7C00) }
	if exp <= 0 {
		if exp < -10 { return u16(sign) }
		frac |= 0x800000
		shift := u32(14 - exp)
		half := u16(frac >> shift)
		round := (frac >> (shift - 1)) & 1
		rest := frac & ((1 << (shift - 1)) - 1)
		if round == 1 && (rest != 0 || (half & 1) == 1) { half += 1 }
		return u16(sign) | half
	}
	half := u16(sign | (u32(exp) << 10) | (frac >> 13))
	round := u32((frac >> 12) & 1)
	rest := frac & 0xFFF
	if round == 1 && (rest != 0 || (half & 1) == 1) { half += 1 }
	return half
}

half_to_f32 :: proc(h: u16) -> f32 {
	sign := u32(h & 0x8000) << 16
	exp := int((h >> 10) & 0x1F)
	frac := u32(h & 0x3FF)
	if exp == 0 {
		if frac == 0 { return transmute(f32)sign }
		e := -14
		f := frac
		for (f & 0x400) == 0 { f <<= 1; e -= 1 }
		f &= 0x3FF
		return transmute(f32)(sign | (u32(127 + e) << 23) | (f << 13))
	}
	if exp == 31 {
		return transmute(f32)(sign | 0x7F800000 | (frac << 13))
	}
	return transmute(f32)(sign | (u32(exp + 112) << 23) | (frac << 13))
}

read_half4 :: proc(data: []byte, off: int) -> r.Color {
	return {
		half_to_f32(load_u16(data[off:])),
		half_to_f32(load_u16(data[off + 2:])),
		half_to_f32(load_u16(data[off + 4:])),
		half_to_f32(load_u16(data[off + 6:])),
	}
}

write_half4 :: proc(data: []byte, off: int, c: r.Color) {
	vals := [4]u16{f32_to_half(c.r), f32_to_half(c.g), f32_to_half(c.b), f32_to_half(c.a)}
	for i in 0..<4 {
		data[off + i * 2] = u8(vals[i])
		data[off + i * 2 + 1] = u8(vals[i] >> 8)
	}
}


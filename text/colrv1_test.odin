package text

import "core:math"
import "core:os"
import "core:testing"

@(test)
test_colrv1_affine_matrix_helpers :: proc(t: ^testing.T) {
	id := mat23_identity()
	p := mat23_apply(id, [2]f32{3, 4})
	testing.expect(t, p[0] == 3 && p[1] == 4)
	tr := mat23_translate(10, 20)
	sc := mat23_scale(2, 3)
	m := mat23_mul(tr, sc)
	q := mat23_apply(m, [2]f32{1, 2})
	testing.expect(t, math.abs(q[0] - 12) < 1e-5 && math.abs(q[1] - 26) < 1e-5)
	inv, ok := mat23_inverse(m)
	testing.expect(t, ok)
	back := mat23_apply(inv, q)
	testing.expect(t, math.abs(back[0] - 1) < 1e-5 && math.abs(back[1] - 2) < 1e-5)
	_, singular := mat23_inverse(Mat23{xx = 0, yy = 0})
	testing.expect(t, !singular, "singular matrix has no inverse")
	testing.expect(t, ft_fixed_f32(65536) == 1 && ft_f2dot14_f32(8192) == 0.5)
}

@(test)
test_colrv1_gradient_evaluators :: proc(t: ^testing.T) {
	// Linear: three-point basis projection, including a non-orthogonal p2.
	p0 := [2]f32{0, 0}
	p1 := [2]f32{10, 0}
	p2 := [2]f32{0, 10}
	testing.expect(t, math.abs(colr_linear_t([2]f32{5, 3}, p0, p1, p2) - 0.5) < 1e-5)
	testing.expect(t, math.abs(colr_linear_t([2]f32{5, 20}, p0, p1, p2) - 0.5) < 1e-5)
	p2b := [2]f32{5, 10}
	pt := [2]f32{5, 5} // 0.25*e1 + 0.5*e2
	testing.expect(t, math.abs(colr_linear_t(pt, p0, p1, p2b) - 0.25) < 1e-5)

	// Radial: concentric two-circle parameter + outside pad.
	testing.expect(t, math.abs(colr_radial_t([2]f32{5, 0}, [2]f32{0, 0}, 0, [2]f32{0, 0}, 10) - 0.5) < 1e-4)
	testing.expect(t, math.abs(colr_radial_t([2]f32{0, 5}, [2]f32{0, 0}, 0, [2]f32{0, 0}, 10) - 0.5) < 1e-4)
	testing.expect(t, colr_radial_t([2]f32{20, 0}, [2]f32{0, 0}, 0, [2]f32{0, 0}, 10) > 1.9)

	// Sweep: counter-clockwise from +y; outside gap yields t<0/t>1.
	start: f32 = 0
	end: f32 = PI_F32 / 2
	testing.expect(t, math.abs(colr_sweep_t([2]f32{0, 1}, [2]f32{0, 0}, start, end)) < 1e-4)
	testing.expect(t, math.abs(colr_sweep_t([2]f32{-1, 0}, [2]f32{0, 0}, start, end) - 1) < 1e-4)
	testing.expect(t, colr_sweep_t([2]f32{1, 0}, [2]f32{0, 0}, start, end) < 0)

	// Extend modes.
	testing.expect(t, math.abs(colr_extend_t(-0.25, FT_COLR_PAINT_EXTEND_PAD)) < 1e-6)
	testing.expect(t, math.abs(colr_extend_t(1.25, FT_COLR_PAINT_EXTEND_PAD) - 1) < 1e-6)
	testing.expect(t, math.abs(colr_extend_t(1.25, FT_COLR_PAINT_EXTEND_REPEAT) - 0.25) < 1e-6)
	testing.expect(t, math.abs(colr_extend_t(1.25, FT_COLR_PAINT_EXTEND_REFLECT) - 0.75) < 1e-6)
	testing.expect(t, math.abs(colr_extend_t(-0.25, FT_COLR_PAINT_EXTEND_REFLECT) - 0.25) < 1e-6)
}

@(test)
test_colrv1_stop_interpolation_and_extend :: proc(t: ^testing.T) {
	stops := []Gradient_Stop{
		{offset = 0.0, color = {0.5, 0.0, 0.0, 0.5}},
		{offset = 1.0, color = {0.0, 0.0, 1.0, 1.0}},
	}
	mid := colr_sample_stops(stops, 0.5, FT_COLR_PAINT_EXTEND_PAD)
	testing.expect(t, math.abs(mid[0] - 0.25) < 1e-5 && math.abs(mid[2] - 0.5) < 1e-5 && math.abs(mid[3] - 0.75) < 1e-5)
	pad_hi := colr_sample_stops(stops, 2.0, FT_COLR_PAINT_EXTEND_PAD)
	testing.expect(t, pad_hi == stops[1].color)
	rep := colr_sample_stops(stops, 1.5, FT_COLR_PAINT_EXTEND_REPEAT)
	testing.expect(t, math.abs(rep[2] - mid[2]) < 1e-5 && math.abs(rep[3] - mid[3]) < 1e-5)
	refl := colr_sample_stops(stops, 1.5, FT_COLR_PAINT_EXTEND_REFLECT)
	testing.expect(t, math.abs(refl[2] - mid[2]) < 1e-5 && math.abs(refl[3] - mid[3]) < 1e-5)
}

@(test)
test_colrv1_compositing_math :: proc(t: ^testing.T) {
	src := [4]f32{0.5, 0.0, 0.0, 0.5}
	dst := [4]f32{0.0, 0.0, 0.5, 0.5}
	over := colr_composite_f32(FT_COLR_COMPOSITE_SRC_OVER, src, dst)
	testing.expect(t, math.abs(over[0] - 0.5) < 1e-5 && math.abs(over[2] - 0.25) < 1e-5 && math.abs(over[3] - 0.75) < 1e-5)

	red := [4]f32{1, 0, 0, 1}
	blue := [4]f32{0, 0, 1, 1}
	mul := colr_composite_f32(FT_COLR_COMPOSITE_MULTIPLY, red, blue)
	testing.expect(t, mul[0] == 0 && mul[2] == 0 && mul[3] == 1)
	scr := colr_composite_f32(FT_COLR_COMPOSITE_SCREEN, red, blue)
	testing.expect(t, scr[0] == 1 && scr[2] == 1 && scr[3] == 1)
	clr := colr_composite_f32(FT_COLR_COMPOSITE_CLEAR, red, blue)
	testing.expect(t, clr[3] == 0)
	plus := colr_composite_f32(FT_COLR_COMPOSITE_PLUS, src, dst)
	testing.expect(t, plus[3] == 1 && plus[0] == 0.5 && plus[2] == 0.5)

	// All 28 modes stay finite, in range, and premultiplied (rgb <= a).
	for mode in 0..<28 {
		out := colr_composite_f32(i32(mode), src, dst)
		for i in 0..<4 {
			testing.expect(t, out[i] == out[i] && out[i] >= 0 && out[i] <= 1)
		}
		testing.expect(t, out[0] <= out[3] + 1e-6 && out[1] <= out[3] + 1e-6 && out[2] <= out[3] + 1e-6)
		u := colr_composite_u8(i32(mode), colr_u8_from_f32(src), colr_u8_from_f32(dst))
		testing.expect(t, u[0] <= u[3] && u[1] <= u[3] && u[2] <= u[3])
	}
}

@(private = "file")
colrv1_test_u16 :: proc(b: []u8, off: int) -> u16 {
	return u16(b[off]) << 8 | u16(b[off + 1])
}

@(private = "file")
colrv1_test_u32 :: proc(b: []u8, off: int) -> u32 {
	return u32(b[off]) << 24 | u32(b[off + 1]) << 16 | u32(b[off + 2]) << 8 | u32(b[off + 3])
}

// colrv1_sfnt_has_v1_colr reports whether SFNT bytes carry a COLR table with
// version >= 1. FT_HAS_COLOR is also set by CBDT/CBLC bitmap emoji fonts, so
// the integration test must check the actual table before expecting COLR v1
// paint graphs. Handles TrueType/OpenType collections via the first face
// offset.
@(private = "file")
colrv1_sfnt_has_v1_colr :: proc(data: []u8) -> bool {
	if len(data) < 12 { return false }
	face_off := 0
	if string(data[0:4]) == "ttcf" {
		if len(data) < 16 { return false }
		face_off = int(colrv1_test_u32(data, 12))
		if face_off < 0 || face_off + 12 > len(data) { return false }
	}
	num_tables := int(colrv1_test_u16(data, face_off + 4))
	dir_off := face_off + 12
	if num_tables <= 0 || dir_off + num_tables * 16 > len(data) { return false }
	for i in 0..<num_tables {
		rec := dir_off + i * 16
		if string(data[rec:rec + 4]) != "COLR" { continue }
		table_off := int(colrv1_test_u32(data, rec + 8))
		if table_off < 0 || table_off + 2 > len(data) { return false }
		return colrv1_test_u16(data, table_off) >= 1
	}
	return false
}

@(private = "file")
colrv1_file_has_v1_colr :: proc(path: string) -> bool {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil { return false }
	defer delete(data)
	return colrv1_sfnt_has_v1_colr(data)
}

@(private = "file")
colrv1_test_font_path :: proc() -> string {
	candidates := []string{
		"/usr/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf",
		"/usr/share/fonts/google-noto-color-emoji-fonts/NotoColorEmoji.ttf",
		"/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",
		"/usr/share/fonts/noto/NotoColorEmoji.ttf",
		"/system/fonts/NotoColorEmoji.ttf",
	}
	for p in candidates {
		if os.exists(p) && colrv1_file_has_v1_colr(p) { return p }
	}
	return ""
}

@(test)
test_colrv1_sfnt_table_probe_distinguishes_bitmap_and_v1 :: proc(t: ^testing.T) {
	// Minimal single-table SFNT: header (12) + COLR directory record (16) +
	// 2-byte table payload. The tag/version determine the probe result.
	buf: [30]u8
	buf[0] = 0x00; buf[1] = 0x01; buf[2] = 0x00; buf[3] = 0x00
	buf[4] = 0x00; buf[5] = 0x01 // numTables = 1
	buf[12] = 'C'; buf[13] = 'O'; buf[14] = 'L'; buf[15] = 'R'
	buf[20] = 0x00; buf[21] = 0x00; buf[22] = 0x00; buf[23] = 28 // table offset
	buf[24] = 0x00; buf[25] = 0x00; buf[26] = 0x00; buf[27] = 2  // table length
	buf[28] = 0x00; buf[29] = 0x01 // COLR version 1
	testing.expect(t, colrv1_sfnt_has_v1_colr(buf[:]), "COLR v1 table accepted")
	buf[29] = 0x00
	testing.expect(t, !colrv1_sfnt_has_v1_colr(buf[:]), "COLR v0 table rejected")
	buf[15] = 'X'
	testing.expect(t, !colrv1_sfnt_has_v1_colr(buf[:]), "non-COLR font rejected")
}

@(test)
test_colrv1_real_emoji_rasterization :: proc(t: ^testing.T) {
	path := colrv1_test_font_path()
	if path == "" {
		testing.expect(t, true, "no COLR v1 emoji font available; integration check skipped")
		return
	}
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face_id, ferr := load_face_file(&cache, path)
	if testing.expect(t, ferr == .None && face_id != FACE_NONE, "COLR v1 font loads") == false { return }
	font := declare_font_from_face(&cache, face_id)
	entry := hb_face_entry(&cache, face_id)
	if !entry.has_color {
		testing.expect(t, true, "font has no color flag; skipping")
		return
	}
	testing.expect(t, sys_face_supports_codepoint(&cache, path, 0, '🚀'),
		"resolver capability probe accepts COLR v1 color face")
	emojis := []string{"🚀", "🔥", "😀"}
	for s in emojis {
		run := shape_run(&cache, s, font, 48, 0)
		if !testing.expect(t, len(run.glyphs) > 0, "emoji shapes to a glyph") { continue }
		g := run.glyphs[0]
		root := FT_OpaquePaint{}
		has_paint := FT_Get_Color_Glyph_Paint(entry.ft_face, g.glyph_index, FT_COLOR_INCLUDE_ROOT_TRANSFORM, &root) != 0
		if !testing.expect(t, has_paint, "glyph exposes COLR v1 paint graph") { continue }
		testing.expect(t, face_glyph_rasterizable(entry.ft_face, g.glyph_index), "COLR v1 glyph passes rasterizable probe")
		ge, rerr := rasterize_glyph(&cache, g.face, g.glyph_index, 48, true)
		testing.expect(t, rerr == .None && ge.rect.w > 0 && ge.rect.h > 0, "COLR v1 glyph rasterizes non-empty")
		testing.expect(t, ge.color, "COLR v1 glyph lands in the color atlas")
		if ge.rect.w <= 0 || ge.rect.h <= 0 || cache.atlas_color == nil { continue }
		colored := 0
		opaque := 0
		for y in 0..<int(ge.rect.h) {
			for x in 0..<int(ge.rect.w) {
				idx := (int(ge.rect.y + i32(y)) * int(cache.atlas_w) + int(ge.rect.x + i32(x))) * 4
				r := cache.atlas_color[idx + 0]
				gc := cache.atlas_color[idx + 1]
				b := cache.atlas_color[idx + 2]
				a := cache.atlas_color[idx + 3]
				testing.expect(t, r <= a && gc <= a && b <= a, "premultiplied alpha invariant")
				if a > 0 {
					opaque += 1
					if r > 0 || gc > 0 || b > 0 { colored += 1 }
				}
			}
		}
		testing.expect(t, opaque > 20, "emoji has visible coverage")
		testing.expect(t, colored > 20, "emoji has non-zero colored RGB pixels")
	}
}

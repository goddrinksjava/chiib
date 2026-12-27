package images

// Headless guard that image_ycbcr.frag's color math stays in parity with
// chiib:images (TRC constants/formulas and primaries->Rec.709 matrices).
// The shader source is compiled into the test binary so drift fails `odin test`.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:testing"
import r "chiib:render"

@(private = "file")
SHADER_YCBCR_FRAG :: #load("../backends/vulkan/shaders/image_ycbcr.frag", []u8)

@(private = "file")
find_sub :: proc(src, needle: string, start: int = 0) -> int {
	if len(needle) == 0 { return start }
	s := start
	if s < 0 { s = 0 }
	if len(needle) > len(src) { return -1 }
	for i in s..=len(src) - len(needle) {
		match := true
		for j in 0..<len(needle) {
			if src[i + j] != needle[j] { match = false; break }
		}
		if match { return i }
	}
	return -1
}

@(private = "file")
parse_float_at :: proc(src: string, pos: ^int) -> (v: f32, ok: bool) {
	i := pos^
	for i < len(src) && (src[i] == ' ' || src[i] == '\t' || src[i] == '\n' || src[i] == '\r' || src[i] == ',') {
		i += 1
	}
	start := i
	if i < len(src) && (src[i] == '-' || src[i] == '+') { i += 1 }
	for i < len(src) {
		c := src[i]
		if (c >= '0' && c <= '9') || c == '.' || c == 'e' || c == 'E' {
			if (c == 'e' || c == 'E') && i + 1 < len(src) && (src[i + 1] == '-' || src[i + 1] == '+') {
				i += 2
				continue
			}
			i += 1
			continue
		}
		if (c == '-' || c == '+') && i > start && (src[i - 1] == 'e' || src[i - 1] == 'E') {
			i += 1
			continue
		}
		break
	}
	if i <= start { return 0, false }
	val, ok2 := strconv.parse_f32(src[start:i])
	if !ok2 { return 0, false }
	pos^ = i
	return val, true
}

@(private = "file")
parse_prim_matrix :: proc(src, marker: string) -> (m: [3][3]f32, ok: bool) {
	base := find_sub(src, marker)
	if base < 0 { return m, false }
	pos := base + len(marker)
	for row in 0..<3 {
		vpos := find_sub(src, "vec3(", pos)
		if vpos < 0 { return m, false }
		pos = vpos + len("vec3(")
		for col in 0..<3 {
			val, fok := parse_float_at(src, &pos)
			if !fok { return m, false }
			m[row][col] = val
		}
	}
	return m, true
}

@(private = "file")
extract_const_f32 :: proc(src, name: string) -> (f32, bool) {
	marker := fmt.tprintf("const float %s = ", name)
	idx := find_sub(src, marker)
	if idx < 0 { return 0, false }
	pos := idx + len(marker)
	return parse_float_at(src, &pos)
}

@(private = "file")
cpu_primaries_matrix :: proc(p: Primaries) -> [3][3]f32 {
	c0 := primaries_to_709(r.Color{1, 0, 0, 1}, p)
	c1 := primaries_to_709(r.Color{0, 1, 0, 1}, p)
	c2 := primaries_to_709(r.Color{0, 0, 1, 1}, p)
	return [3][3]f32{
		{c0.r, c1.r, c2.r},
		{c0.g, c1.g, c2.g},
		{c0.b, c1.b, c2.b},
	}
}

@(private = "file")
check_primaries :: proc(t: ^testing.T, src, marker: string, p: Primaries) {
	shader_m, ok := parse_prim_matrix(src, marker)
	testing.expectf(t, ok, "parse shader primaries block for %v", p)
	if !ok { return }
	cpu_m := cpu_primaries_matrix(p)
	for row in 0..<3 {
		for col in 0..<3 {
			d := abs(shader_m[row][col] - cpu_m[row][col])
			testing.expectf(t, d < 5e-6, "%v matrix[%d][%d] shader=%v cpu=%v", p, row, col, shader_m[row][col], cpu_m[row][col])
		}
	}
}

@(test)
test_image_ycbcr_shader_color_parity :: proc(t: ^testing.T) {
	src := string(SHADER_YCBCR_FRAG)

	// Shader numeric enum ordinals must match chiib:images enums.
	testing.expect(t, i32(Primaries.Bt709) == 0 && i32(Primaries.Bt2020) == 1 &&
		i32(Primaries.P3) == 2 && i32(Primaries.Bt601_Ntsc) == 3 && i32(Primaries.Bt601_Pal) == 4,
		"Primaries enum ordinals match shader prim checks")
	testing.expect(t, i32(Trc.Srgb) == 0 && i32(Trc.Linear) == 1 && i32(Trc.Pq) == 2 &&
		i32(Trc.Bt1886) == 3 && i32(Trc.Hlg) == 4,
		"Trc enum ordinals match shader trc checks")

	check_primaries(t, src, "if (prim == 1u) { // Bt2020", .Bt2020)
	check_primaries(t, src, "if (prim == 2u) { // P3", .P3)
	check_primaries(t, src, "if (prim == 3u) { // Bt601_Ntsc", .Bt601_Ntsc)
	check_primaries(t, src, "if (prim == 4u) { // Bt601_Pal", .Bt601_Pal)

	// PQ decode constants and formula.
	m1, m1_ok := extract_const_f32(src, "m1")
	m2, m2_ok := extract_const_f32(src, "m2")
	c1, c1_ok := extract_const_f32(src, "c1")
	c2, c2_ok := extract_const_f32(src, "c2")
	c3, c3_ok := extract_const_f32(src, "c3")
	testing.expect(t, m1_ok && m2_ok && c1_ok && c2_ok && c3_ok, "PQ constants parsed")
	shader_pq :: proc(v, m1, m2, c1, c2, c3: f32) -> f32 {
		if !(v > 0) { return 0 }
		vc := clamp01(v)
		vp := math.pow(vc, 1.0 / m2)
		num := max(vp - c1, 0)
		den := c2 - c3 * vp
		if den <= 0 { return 0 }
		return math.pow(num / den, 1.0 / m1) * (10000.0 / 203.0)
	}
	for v in ([7]f32{0.0, 0.001, 0.02, 0.1, 0.5, 0.9, 1.0}) {
		sv := shader_pq(v, m1, m2, c1, c2, c3)
		cv := pq_to_linear(v)
		testing.expectf(t, abs(sv - cv) <= 1e-4 * max(1.0, cv), "PQ parity at %v: shader=%v cpu=%v", v, sv, cv)
	}

	// HLG inverse OETF + OOTF constants and formula.
	a, a_ok := extract_const_f32(src, "a")
	b, b_ok := extract_const_f32(src, "b")
	c, c_ok := extract_const_f32(src, "c")
	testing.expect(t, a_ok && b_ok && c_ok, "HLG constants parsed")
	shader_hlg_inv :: proc(v, a, b, c: f32) -> f32 {
		x := clamp01(v)
		if x <= 0.5 { return x * x / 3.0 }
		return (math.exp((x - c) / a) + b) / 12.0
	}
	for rgb in ([4][3]f32{{0.0, 0.0, 0.0}, {0.2, 0.5, 0.8}, {0.5, 0.5, 0.5}, {1.0, 0.9, 0.1}}) {
		er := shader_hlg_inv(rgb[0], a, b, c)
		eg := shader_hlg_inv(rgb[1], a, b, c)
		eb := shader_hlg_inv(rgb[2], a, b, c)
		ys := 0.2627 * er + 0.6780 * eg + 0.0593 * eb
		s := r.Color{0, 0, 0, 1}
		if ys > 0 {
			gain := (1000.0 / 203.0) * math.pow(ys, 0.2)
			s = r.Color{er * gain, eg * gain, eb * gain, 1}
		}
		cpu := hlg_to_linear(r.Color{rgb[0], rgb[1], rgb[2], 1})
		testing.expectf(t, abs(s.r - cpu.r) <= 2e-4 * max(1.0, cpu.r) &&
			abs(s.g - cpu.g) <= 2e-4 * max(1.0, cpu.g) &&
			abs(s.b - cpu.b) <= 2e-4 * max(1.0, cpu.b),
			"HLG parity %v: shader=%v cpu=%v", rgb, s, cpu)
	}

	// Bt1886 exponent parsed from shader matches CPU pure 2.4 power law.
	bt_marker := "if (trc == 3u) return pow(c, vec3("
	bt_idx := find_sub(src, bt_marker)
	testing.expect(t, bt_idx >= 0, "Bt1886 shader branch found")
	if bt_idx >= 0 {
		pos := bt_idx + len(bt_marker)
		exp, exp_ok := parse_float_at(src, &pos)
		testing.expect(t, exp_ok, "Bt1886 exponent parsed")
		for v in ([5]f32{0.0, 0.02, 0.25, 0.7, 1.0}) {
			sv := math.pow(clamp01(v), exp)
			cv := bt1886_to_linear(v)
			testing.expectf(t, abs(sv - cv) <= 1e-5, "Bt1886 parity at %v: shader=%v cpu=%v", v, sv, cv)
		}
	}

	// sRGB formula strings present in shader and samples match trc_decode.
	testing.expect(t, find_sub(src, "if (v <= 0.04045) return v / 12.92;") >= 0 &&
		find_sub(src, "return pow((v + 0.055) / 1.055, 2.4);") >= 0,
		"sRGB shader formula matches chiib:images convention")
	shader_srgb :: proc(v: f32) -> f32 {
		if !(v > 0) { return 0 }
		if v <= 0.04045 { return v / 12.92 }
		return math.pow((v + 0.055) / 1.055, 2.4)
	}
	for v in ([6]f32{0.0, 0.01, 0.04045, 0.2, 0.6, 1.0}) {
		sv := shader_srgb(v)
		cv := trc_decode(r.Color{v, v, v, 1}, .Srgb).r
		testing.expectf(t, abs(sv - cv) <= 1e-6, "sRGB parity at %v: shader=%v cpu=%v", v, sv, cv)
	}
}

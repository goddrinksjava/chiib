package text

// OpenType COLR v1 paint-graph CPU rasterizer.
//
// INVARIANT (contained unsafe): this file calls only the FreeType
// bindings declared in backend_harfbuzz.odin; no foreign declaration
// lives here. Paint-graph geometry is evaluated in local font units
// (y-up) through a 2x3 float affine stack, then rasterized into the
// canvas's premultiplied-sRGB RGBA byte grid. Canvas bounds come from
// FT_Get_Color_Glyph_ClipBox when available, otherwise from a paint
// traversal over GLYPH outlines, falling back to the em box. Depth and
// node caps stop cyclic/malformed graphs from recursing unbounded.

import "core:math"
import "core:mem"

MAX_COLR_DEPTH :: 64
MAX_COLR_NODES :: 4096
MAX_COLR_CANVAS :: 256
MAX_COLR_STOPS :: 128
PI_F32 :: f32(3.14159265358979323846)

// --- pure affine / fixed-point / gradient / compositing math ---

// Mat23 is a 2x3 affine matrix: x' = xx*x + xy*y + dx,
// y' = yx*x + yy*y + dy.
Mat23 :: struct {
	xx, xy, dx: f32,
	yx, yy, dy: f32,
}

mat23_identity :: proc() -> Mat23 {
	return Mat23{xx = 1, yy = 1}
}

mat23_translate :: proc(tx, ty: f32) -> Mat23 {
	return Mat23{xx = 1, yy = 1, dx = tx, dy = ty}
}

mat23_scale :: proc(sx, sy: f32) -> Mat23 {
	return Mat23{xx = sx, yy = sy}
}

mat23_mul :: proc(a, b: Mat23) -> Mat23 {
	// apply b first, then a
	return Mat23{
		xx = a.xx * b.xx + a.xy * b.yx,
		xy = a.xx * b.xy + a.xy * b.yy,
		dx = a.xx * b.dx + a.xy * b.dy + a.dx,
		yx = a.yx * b.xx + a.yy * b.yx,
		yy = a.yx * b.xy + a.yy * b.yy,
		dy = a.yx * b.dx + a.yy * b.dy + a.dy,
	}
}

mat23_apply :: proc(m: Mat23, p: [2]f32) -> [2]f32 {
	return [2]f32{
		m.xx * p[0] + m.xy * p[1] + m.dx,
		m.yx * p[0] + m.yy * p[1] + m.dy,
	}
}

mat23_inverse :: proc(m: Mat23) -> (Mat23, bool) {
	det := m.xx * m.yy - m.xy * m.yx
	if abs(det) < 1e-12 { return {}, false }
	inv_det := 1.0 / det
	ixx := m.yy * inv_det
	ixy := -m.xy * inv_det
	iyx := -m.yx * inv_det
	iyy := m.xx * inv_det
	return Mat23{
		xx = ixx, xy = ixy,
		dx = -(ixx * m.dx + ixy * m.dy),
		yx = iyx, yy = iyy,
		dy = -(iyx * m.dx + iyy * m.dy),
	}, true
}

ft_fixed_f32 :: proc(v: FT_Fixed) -> f32 {
	return f32(v) / 65536.0
}

ft_f2dot14_f32 :: proc(v: i16) -> f32 {
	return f32(v) / 16384.0
}

ft_vec_font_units :: proc(v: FT_Vector) -> [2]f32 {
	return [2]f32{ft_fixed_f32(v.x), ft_fixed_f32(v.y)}
}

Mat23_Fixed :: proc(a: FT_Affine23) -> Mat23 {
	return Mat23{
		xx = ft_fixed_f32(a.xx), xy = ft_fixed_f32(a.xy), dx = ft_fixed_f32(a.dx),
		yx = ft_fixed_f32(a.yx), yy = ft_fixed_f32(a.yy), dy = ft_fixed_f32(a.dy),
	}
}

// colr_extend_t maps raw gradient parameter `t` onto [0, 1] per the
// COLR v1 extend mode (pad, repeat, reflect).
colr_extend_t :: proc(t: f32, extend: i32) -> f32 {
	if !(t == t) { return 0 }
	switch extend {
	case FT_COLR_PAINT_EXTEND_REPEAT:
		return t - math.floor(t)
	case FT_COLR_PAINT_EXTEND_REFLECT:
		m := t - 2.0 * math.floor(t * 0.5)
		if m > 1.0 { m = 2.0 - m }
		return clamp(m, 0, 1)
	case FT_COLR_PAINT_EXTEND_PAD:
		return clamp(t, 0, 1)
	}
	return clamp(t, 0, 1)
}

// Gradient_Stop carries a premultiplied-sRGB color in [0, 1].
Gradient_Stop :: struct {
	offset: f32,
	color:  [4]f32,
}

// colr_sample_stops interpolates premultiplied-sRGB stops at `t` with
// the given extend mode; returns transparent when there are no stops.
colr_sample_stops :: proc(stops: []Gradient_Stop, t: f32, extend: i32) -> [4]f32 {
	if len(stops) == 0 { return {0, 0, 0, 0} }
	tt := colr_extend_t(t, extend)
	if tt <= stops[0].offset { return stops[0].color }
	last := stops[len(stops) - 1]
	if tt >= last.offset { return last.color }
	for i in 1..<len(stops) {
		if tt <= stops[i].offset {
			o0 := stops[i - 1].offset
			o1 := stops[i].offset
			if o1 <= o0 { return stops[i].color }
			f := (tt - o0) / (o1 - o0)
			c0 := stops[i - 1].color
			c1 := stops[i].color
			return [4]f32{
				c0[0] + (c1[0] - c0[0]) * f,
				c0[1] + (c1[1] - c0[1]) * f,
				c0[2] + (c1[2] - c0[2]) * f,
				c0[3] + (c1[3] - c0[3]) * f,
			}
		}
	}
	return last.color
}

// colr_linear_t evaluates the 3-point linear gradient parameter:
// solve P - p0 = t*(p1 - p0) + s*(p2 - p0).
colr_linear_t :: proc(p, p0, p1, p2: [2]f32) -> f32 {
	e1 := [2]f32{p1[0] - p0[0], p1[1] - p0[1]}
	e2 := [2]f32{p2[0] - p0[0], p2[1] - p0[1]}
	q := [2]f32{p[0] - p0[0], p[1] - p0[1]}
	cross := e1[0] * e2[1] - e1[1] * e2[0]
	if abs(cross) > 1e-9 {
		return (q[0] * e2[1] - q[1] * e2[0]) / cross
	}
	denom := e1[0] * e1[0] + e1[1] * e1[1]
	if denom <= 1e-12 { return 0 }
	return (q[0] * e1[0] + q[1] * e1[1]) / denom
}

// colr_radial_t solves the two-circle conical parameter
// |P - (c0 + t*d)| = r0 + t*dr, preferring the smallest non-negative
// valid root; degenerate and non-intersecting cases degrade to a
// clamped vertex/linear solution instead of NaN.
colr_radial_t :: proc(p, c0: [2]f32, r0: f32, c1: [2]f32, r1: f32) -> f32 {
	d := [2]f32{c1[0] - c0[0], c1[1] - c0[1]}
	q := [2]f32{p[0] - c0[0], p[1] - c0[1]}
	dr := r1 - r0
	dd := d[0] * d[0] + d[1] * d[1]
	a := dd - dr * dr
	b := -2.0 * (q[0] * d[0] + q[1] * d[1] + r0 * dr)
	c := q[0] * q[0] + q[1] * q[1] - r0 * r0
	a_eps := 1e-6 * max(f32(1), abs(dd) + dr * dr)
	if abs(a) <= a_eps {
		if abs(b) <= 1e-12 { return 0 }
		return -c / b
	}
	disc := b * b - 4.0 * a * c
	if disc < 0 { return -b / (2.0 * a) }
	sq := math.sqrt(disc)
	t0 := (-b - sq) / (2.0 * a)
	t1 := (-b + sq) / (2.0 * a)
	rad0 := r0 + t0 * dr
	rad1 := r0 + t1 * dr
	ok0 := rad0 >= -1e-5
	ok1 := rad1 >= -1e-5
	if ok0 && !ok1 { return t0 }
	if ok1 && !ok0 { return t1 }
	if !ok0 && !ok1 {
		return abs(t0) <= abs(t1) ? t0 : t1
	}
	if t0 >= 0 && t1 >= 0 { return min(t0, t1) }
	if t0 >= 0 { return t0 }
	if t1 >= 0 { return t1 }
	return max(t0, t1)
}

// colr_sweep_t evaluates the sweep gradient parameter. Angles are
// radians counter-clockwise from the positive y axis; the outside gap
// is split at its midpoint so pad/repeat/reflect see t<0 or t>1.
colr_sweep_t :: proc(p, center: [2]f32, start_angle, end_angle: f32) -> f32 {
	dx := p[0] - center[0]
	dy := p[1] - center[1]
	phi := math.atan2(-dx, dy)
	two_pi := 2.0 * PI_F32
	for phi < 0 { phi += two_pi }
	for phi >= two_pi { phi -= two_pi }
	span := end_angle - start_angle
	for span <= 0 { span += two_pi }
	if span <= 1e-12 { return 0 }
	d := phi - start_angle
	for d < 0 { d += two_pi }
	for d >= two_pi { d -= two_pi }
	if d <= span { return d / span }
	gap := two_pi - span
	if gap <= 0 { return d / span }
	if d - span <= two_pi - d {
		return d / span
	}
	return (d - two_pi) / span
}

colr_f32_from_u8 :: proc(c: [4]u8) -> [4]f32 {
	return [4]f32{
		f32(c[0]) / 255.0, f32(c[1]) / 255.0,
		f32(c[2]) / 255.0, f32(c[3]) / 255.0,
	}
}

colr_u8_from_f32 :: proc(c: [4]f32) -> [4]u8 {
	a := clamp(c[3], 0, 1)
	r := clamp(c[0], 0, a)
	g := clamp(c[1], 0, a)
	b := clamp(c[2], 0, a)
	return [4]u8{
		u8(r * 255.0 + 0.5), u8(g * 255.0 + 0.5),
		u8(b * 255.0 + 0.5), u8(a * 255.0 + 0.5),
	}
}

colr_lum :: proc(c: [3]f32) -> f32 {
	return 0.30 * c[0] + 0.59 * c[1] + 0.11 * c[2]
}

colr_clip_color :: proc(c: [3]f32) -> [3]f32 {
	l := colr_lum(c)
	n := min(c[0], min(c[1], c[2]))
	x := max(c[0], max(c[1], c[2]))
	out := c
	if n < 0 {
		for i in 0..<3 {
			out[i] = l + ((out[i] - l) * l) / (l - n)
		}
	}
	if x > 1 {
		for i in 0..<3 {
			out[i] = l + ((out[i] - l) * (1 - l)) / (x - l)
		}
	}
	return [3]f32{clamp(out[0], 0, 1), clamp(out[1], 0, 1), clamp(out[2], 0, 1)}
}

colr_set_lum :: proc(c: [3]f32, l: f32) -> [3]f32 {
	d := l - colr_lum(c)
	return colr_clip_color([3]f32{c[0] + d, c[1] + d, c[2] + d})
}

colr_set_sat :: proc(c: [3]f32, s: f32) -> [3]f32 {
	mn := min(c[0], min(c[1], c[2]))
	mx := max(c[0], max(c[1], c[2]))
	if mx <= mn { return [3]f32{0, 0, 0} }
	out: [3]f32
	for i in 0..<3 {
		if c[i] == mx {
			out[i] = s
		} else if c[i] == mn {
			out[i] = 0
		} else {
			out[i] = (c[i] - mn) * s / (mx - mn)
		}
	}
	return out
}

colr_hsl_blend :: proc(mode: i32, cb, cs: [3]f32) -> [3]f32 {
	switch mode {
	case FT_COLR_COMPOSITE_HSL_HUE:
		return colr_set_lum(colr_set_sat(cs, max(cb[0], max(cb[1], cb[2])) - min(cb[0], min(cb[1], cb[2]))), colr_lum(cb))
	case FT_COLR_COMPOSITE_HSL_SATURATION:
		return colr_set_lum(colr_set_sat(cb, max(cs[0], max(cs[1], cs[2])) - min(cs[0], min(cs[1], cs[2]))), colr_lum(cb))
	case FT_COLR_COMPOSITE_HSL_COLOR:
		return colr_set_lum(cs, colr_lum(cb))
	case FT_COLR_COMPOSITE_HSL_LUMINOSITY:
		return colr_set_lum(cb, colr_lum(cs))
	}
	return cs
}

colr_soft_light_d :: proc(cb: f32) -> f32 {
	if cb <= 0.25 {
		return ((16.0 * cb - 12.0) * cb + 4.0) * cb
	}
	return math.sqrt(cb)
}

colr_separable_channel :: proc(mode: i32, cb, cs: f32) -> f32 {
	switch mode {
	case FT_COLR_COMPOSITE_SCREEN:
		return cb + cs - cb * cs
	case FT_COLR_COMPOSITE_OVERLAY:
		if cb <= 0.5 { return 2.0 * cb * cs }
		return 1.0 - 2.0 * (1.0 - cb) * (1.0 - cs)
	case FT_COLR_COMPOSITE_DARKEN:
		return min(cb, cs)
	case FT_COLR_COMPOSITE_LIGHTEN:
		return max(cb, cs)
	case FT_COLR_COMPOSITE_COLOR_DODGE:
		if cb <= 0 { return 0 }
		if cs >= 1 { return 1 }
		return min(f32(1), cb / (1.0 - cs))
	case FT_COLR_COMPOSITE_COLOR_BURN:
		if cb >= 1 { return 1 }
		if cs <= 0 { return 0 }
		return 1.0 - min(f32(1), (1.0 - cb) / cs)
	case FT_COLR_COMPOSITE_HARD_LIGHT:
		if cs <= 0.5 { return 2.0 * cb * cs }
		return 1.0 - 2.0 * (1.0 - cb) * (1.0 - cs)
	case FT_COLR_COMPOSITE_SOFT_LIGHT:
		if cs <= 0.5 {
			return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb)
		}
		return cb + (2.0 * cs - 1.0) * (colr_soft_light_d(cb) - cb)
	case FT_COLR_COMPOSITE_DIFFERENCE:
		return abs(cb - cs)
	case FT_COLR_COMPOSITE_EXCLUSION:
		return cb + cs - 2.0 * cb * cs
	case FT_COLR_COMPOSITE_MULTIPLY:
		return cb * cs
	}
	return cs
}

colr_blend_rgb :: proc(mode: i32, cb, cs: [3]f32) -> [3]f32 {
	switch mode {
	case FT_COLR_COMPOSITE_HSL_HUE,
	     FT_COLR_COMPOSITE_HSL_SATURATION,
	     FT_COLR_COMPOSITE_HSL_COLOR,
	     FT_COLR_COMPOSITE_HSL_LUMINOSITY:
		return colr_hsl_blend(mode, cb, cs)
	}
	return [3]f32{
		colr_separable_channel(mode, cb[0], cs[0]),
		colr_separable_channel(mode, cb[1], cs[1]),
		colr_separable_channel(mode, cb[2], cs[2]),
	}
}

// colr_composite_f32 composites premultiplied-sRGB source over backdrop
// using one OpenType FT_Composite_Mode (W3C Porter-Duff + blending).
colr_composite_f32 :: proc(mode: i32, src, dst: [4]f32) -> [4]f32 {
	sa := clamp(src[3], 0, 1)
	da := clamp(dst[3], 0, 1)
	switch mode {
	case FT_COLR_COMPOSITE_CLEAR:
		return {0, 0, 0, 0}
	case FT_COLR_COMPOSITE_SRC:
		return [4]f32{clamp(src[0], 0, sa), clamp(src[1], 0, sa), clamp(src[2], 0, sa), sa}
	case FT_COLR_COMPOSITE_DEST:
		return [4]f32{clamp(dst[0], 0, da), clamp(dst[1], 0, da), clamp(dst[2], 0, da), da}
	case FT_COLR_COMPOSITE_PLUS:
		ao := min(sa + da, f32(1))
		return [4]f32{
			clamp(src[0] + dst[0], 0, ao),
			clamp(src[1] + dst[1], 0, ao),
			clamp(src[2] + dst[2], 0, ao), ao,
		}
	case FT_COLR_COMPOSITE_SRC_OVER,
	     FT_COLR_COMPOSITE_DEST_OVER,
	     FT_COLR_COMPOSITE_SRC_IN,
	     FT_COLR_COMPOSITE_DEST_IN,
	     FT_COLR_COMPOSITE_SRC_OUT,
	     FT_COLR_COMPOSITE_DEST_OUT,
	     FT_COLR_COMPOSITE_SRC_ATOP,
	     FT_COLR_COMPOSITE_DEST_ATOP,
	     FT_COLR_COMPOSITE_XOR:
		fa: f32
		fb: f32
		switch mode {
		case FT_COLR_COMPOSITE_SRC_OVER: fa = 1; fb = 1 - sa
		case FT_COLR_COMPOSITE_DEST_OVER: fa = 1 - da; fb = 1
		case FT_COLR_COMPOSITE_SRC_IN: fa = da; fb = 0
		case FT_COLR_COMPOSITE_DEST_IN: fa = 0; fb = sa
		case FT_COLR_COMPOSITE_SRC_OUT: fa = 1 - da; fb = 0
		case FT_COLR_COMPOSITE_DEST_OUT: fa = 0; fb = 1 - sa
		case FT_COLR_COMPOSITE_SRC_ATOP: fa = da; fb = 1 - sa
		case FT_COLR_COMPOSITE_DEST_ATOP: fa = 1 - da; fb = sa
		case FT_COLR_COMPOSITE_XOR: fa = 1 - da; fb = 1 - sa
		case: fa = 1; fb = 1 - sa
		}
		ao := clamp(fa * sa + fb * da, 0, 1)
		return [4]f32{
			clamp(fa * src[0] + fb * dst[0], 0, ao),
			clamp(fa * src[1] + fb * dst[1], 0, ao),
			clamp(fa * src[2] + fb * dst[2], 0, ao), ao,
		}
	case FT_COLR_COMPOSITE_SCREEN,
	     FT_COLR_COMPOSITE_OVERLAY,
	     FT_COLR_COMPOSITE_DARKEN,
	     FT_COLR_COMPOSITE_LIGHTEN,
	     FT_COLR_COMPOSITE_COLOR_DODGE,
	     FT_COLR_COMPOSITE_COLOR_BURN,
	     FT_COLR_COMPOSITE_HARD_LIGHT,
	     FT_COLR_COMPOSITE_SOFT_LIGHT,
	     FT_COLR_COMPOSITE_DIFFERENCE,
	     FT_COLR_COMPOSITE_EXCLUSION,
	     FT_COLR_COMPOSITE_MULTIPLY,
	     FT_COLR_COMPOSITE_HSL_HUE,
	     FT_COLR_COMPOSITE_HSL_SATURATION,
	     FT_COLR_COMPOSITE_HSL_COLOR,
	     FT_COLR_COMPOSITE_HSL_LUMINOSITY:
		ao := clamp(sa + da - sa * da, 0, 1)
		cs := [3]f32{0, 0, 0}
		cb := [3]f32{0, 0, 0}
		if sa > 0 { cs = [3]f32{src[0] / sa, src[1] / sa, src[2] / sa} }
		if da > 0 { cb = [3]f32{dst[0] / da, dst[1] / da, dst[2] / da} }
		blended := colr_blend_rgb(mode, cb, cs)
		out: [4]f32
		for i in 0..<3 {
			v := (1 - da) * src[i] + (1 - sa) * dst[i] + sa * da * blended[i]
			out[i] = clamp(v, 0, ao)
		}
		out[3] = ao
		return out
	}
	return colr_composite_f32(FT_COLR_COMPOSITE_SRC_OVER, src, dst)
}

colr_composite_u8 :: proc(mode: i32, src, dst: [4]u8) -> [4]u8 {
	return colr_u8_from_f32(colr_composite_f32(mode, colr_f32_from_u8(src), colr_f32_from_u8(dst)))
}

// colr_colorindex_color converts a CPAL color index + 2.14 alpha to a
// premultiplied sRGB byte color. Palette index 0xFFFF is the current
// text foreground (opaque white; the run tint is applied by the walk).
colr_colorindex_color :: proc(ci: FT_ColorIndex, palette: ^FT_Color, palette_len: u16) -> [4]u8 {
	alpha := clamp(ft_f2dot14_f32(ci.alpha), 0, 1)
	r, g, b: f32
	a := alpha
	if ci.palette_index == 0xFFFF {
		r = 1; g = 1; b = 1
	} else if palette != nil && ci.palette_index < palette_len {
		pc := (cast([^]FT_Color)palette)[int(ci.palette_index)]
		r = f32(pc.red) / 255.0
		g = f32(pc.green) / 255.0
		b = f32(pc.blue) / 255.0
		a = alpha * f32(pc.alpha) / 255.0
	} else {
		return {0, 0, 0, 0}
	}
	return colr_u8_from_f32([4]f32{r * a, g * a, b * a, a})
}

colr_colorindex_f32 :: proc(ci: FT_ColorIndex, palette: ^FT_Color, palette_len: u16) -> [4]f32 {
	return colr_f32_from_u8(colr_colorindex_color(ci, palette, palette_len))
}

// --- rasterizer state and paint graph evaluation ---

Colr_Scratch :: struct {
	buf:  []u8,
	used: bool,
}

Colr_Ctx :: struct {
	cache:        ^Cache,
	face:         FT_Face,
	palette:      ^FT_Color,
	palette_len:  u16,
	w, h:         i32,
	ft_scale_x:   f32, // FreeType face-scale px per font unit
	ft_scale_y:   f32,
	nodes:        int,
	scratch:      [16]Colr_Scratch,
	extra:        [dynamic][]u8,
}

colr_scratch_borrow :: proc(rc: ^Colr_Ctx) -> []u8 {
	for i in 0..<len(rc.scratch) {
		s := &rc.scratch[i]
		if !s.used {
			if s.buf == nil {
				s.buf = make([]u8, int(rc.w) * int(rc.h) * 4, rc.cache.arena)
			}
			s.used = true
			mem.zero_slice(s.buf)
			return s.buf
		}
	}
	buf := make([]u8, int(rc.w) * int(rc.h) * 4, rc.cache.arena)
	mem.zero_slice(buf)
	append(&rc.extra, buf)
	return buf
}

colr_scratch_release :: proc(rc: ^Colr_Ctx, buf: []u8) {
	for i in 0..<len(rc.scratch) {
		s := &rc.scratch[i]
		if s.buf != nil && raw_data(s.buf) == raw_data(buf) && len(s.buf) == len(buf) {
			s.used = false
			return
		}
	}
}

colr_scratch_cleanup :: proc(rc: ^Colr_Ctx) {
	for i in 0..<len(rc.scratch) {
		if rc.scratch[i].buf != nil {
			delete(rc.scratch[i].buf, rc.cache.arena)
			rc.scratch[i].buf = nil
		}
	}
	for b in rc.extra {
		if b != nil { delete(b, rc.cache.arena) }
	}
	delete(rc.extra)
}

colr_read_stops :: proc(rc: ^Colr_Ctx, cl: FT_ColorLine) -> (stops: [MAX_COLR_STOPS]Gradient_Stop, n: int) {
	iter := cl.color_stop_iterator
	for n < len(stops) {
		cs: FT_ColorStop
		if FT_Get_Colorline_Stops(rc.face, &cs, &iter) == 0 { break }
		stops[n] = Gradient_Stop{
			offset = ft_fixed_f32(cs.stop_offset),
			color = colr_colorindex_f32(cs.color, rc.palette, rc.palette_len),
		}
		n += 1
	}
	// Keep stops ordered for sampling (fonts should already be sorted).
	for i in 1..<n {
		j := i
		for j > 0 && stops[j - 1].offset > stops[j].offset {
			stops[j - 1], stops[j] = stops[j], stops[j - 1]
			j -= 1
		}
	}
	return stops, n
}

colr_fill_gradient :: proc(rc: ^Colr_Ctx, out: []u8, m: Mat23, kind: i32, paint: ^FT_COLR_Paint) -> bool {
	inv, ok := mat23_inverse(m)
	if !ok {
		mem.zero_slice(out)
		return false
	}
	cl: FT_ColorLine
	extend: i32
	switch kind {
	case FT_COLR_PAINTFORMAT_LINEAR_GRADIENT:
		cl = paint.u.linear_gradient.colorline
	case FT_COLR_PAINTFORMAT_RADIAL_GRADIENT:
		cl = paint.u.radial_gradient.colorline
	case FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		cl = paint.u.sweep_gradient.colorline
	}
	extend = cl.extend
	stops, stop_n := colr_read_stops(rc, cl)
	if stop_n == 0 {
		mem.zero_slice(out)
		return true
	}
	w := int(rc.w)
	h := int(rc.h)
	switch kind {
	case FT_COLR_PAINTFORMAT_LINEAR_GRADIENT:
		p0 := ft_vec_font_units(paint.u.linear_gradient.p0)
		p1 := ft_vec_font_units(paint.u.linear_gradient.p1)
		p2 := ft_vec_font_units(paint.u.linear_gradient.p2)
		for row in 0..<h {
			y := f32(h - row) - 0.5
			for col in 0..<w {
				p := mat23_apply(inv, [2]f32{f32(col) + 0.5, y})
				t := colr_linear_t(p, p0, p1, p2)
				c := colr_sample_stops(stops[:stop_n], t, extend)
				di := (row * w + col) * 4
				rgb := colr_u8_from_f32(c)
				out[di + 0] = rgb[0]; out[di + 1] = rgb[1]
				out[di + 2] = rgb[2]; out[di + 3] = rgb[3]
			}
		}
	case FT_COLR_PAINTFORMAT_RADIAL_GRADIENT:
		c0 := ft_vec_font_units(paint.u.radial_gradient.c0)
		r0 := ft_fixed_f32(paint.u.radial_gradient.r0)
		c1 := ft_vec_font_units(paint.u.radial_gradient.c1)
		r1 := ft_fixed_f32(paint.u.radial_gradient.r1)
		for row in 0..<h {
			y := f32(h - row) - 0.5
			for col in 0..<w {
				p := mat23_apply(inv, [2]f32{f32(col) + 0.5, y})
				t := colr_radial_t(p, c0, r0, c1, r1)
				c := colr_sample_stops(stops[:stop_n], t, extend)
				di := (row * w + col) * 4
				rgb := colr_u8_from_f32(c)
				out[di + 0] = rgb[0]; out[di + 1] = rgb[1]
				out[di + 2] = rgb[2]; out[di + 3] = rgb[3]
			}
		}
	case FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		center := ft_vec_font_units(paint.u.sweep_gradient.center)
		start_angle := ft_fixed_f32(paint.u.sweep_gradient.start_angle) * PI_F32
		end_angle := ft_fixed_f32(paint.u.sweep_gradient.end_angle) * PI_F32
		for row in 0..<h {
			y := f32(h - row) - 0.5
			for col in 0..<w {
				p := mat23_apply(inv, [2]f32{f32(col) + 0.5, y})
				t := colr_sweep_t(p, center, start_angle, end_angle)
				c := colr_sample_stops(stops[:stop_n], t, extend)
				di := (row * w + col) * 4
				rgb := colr_u8_from_f32(c)
				out[di + 0] = rgb[0]; out[di + 1] = rgb[1]
				out[di + 2] = rgb[2]; out[di + 3] = rgb[3]
			}
		}
	}
	return true
}

colr_fill_solid :: proc(rc: ^Colr_Ctx, out: []u8, color: FT_ColorIndex) {
	c := colr_colorindex_color(color, rc.palette, rc.palette_len)
	for i := 0; i + 3 < len(out); i += 4 {
		out[i + 0] = c[0]; out[i + 1] = c[1]
		out[i + 2] = c[2]; out[i + 3] = c[3]
	}
}

colr_over_into :: proc(dst, src: []u8) {
	for i := 0; i + 3 < len(dst); i += 4 {
		d := [4]u8{dst[i + 0], dst[i + 1], dst[i + 2], dst[i + 3]}
		s := [4]u8{src[i + 0], src[i + 1], src[i + 2], src[i + 3]}
		o := colr_composite_u8(FT_COLR_COMPOSITE_SRC_OVER, s, d)
		dst[i + 0] = o[0]; dst[i + 1] = o[1]; dst[i + 2] = o[2]; dst[i + 3] = o[3]
	}
}

colr_mask_glyph :: proc(rc: ^Colr_Ctx, glyph_id: u32, m: Mat23, out: []u8) -> bool {
	mask := colr_scratch_borrow(rc)
	defer colr_scratch_release(rc, mask)
	n_px := int(rc.w) * int(rc.h)
	mem.zero_slice(mask[:n_px])
	if abs(m.xx*m.yy - m.xy*m.yx) < 1e-12 || rc.ft_scale_x == 0 || rc.ft_scale_y == 0 {
		mem.zero_slice(out)
		return false
	}
	mat := FT_Matrix{
		xx = FT_Fixed(math.round((m.xx / rc.ft_scale_x) * 65536.0)),
		xy = FT_Fixed(math.round((m.xy / rc.ft_scale_y) * 65536.0)),
		yx = FT_Fixed(math.round((m.yx / rc.ft_scale_x) * 65536.0)),
		yy = FT_Fixed(math.round((m.yy / rc.ft_scale_y) * 65536.0)),
	}
	delta := FT_Vector{
		x = FT_Pos(math.round(m.dx * 64.0)),
		y = FT_Pos(math.round(m.dy * 64.0)),
	}
	FT_Set_Transform(rc.face, &mat, &delta)
	defer FT_Set_Transform(rc.face, nil, nil)
	if FT_Load_Glyph(rc.face, glyph_id, FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP) != 0 {
		mem.zero_slice(out)
		return false
	}
	rec := cast(^FT_FaceRec)(rawptr(rc.face))
	slot := cast(^FT_GlyphSlotRec)(rawptr(rec.glyph))
	if slot == nil {
		mem.zero_slice(out)
		return false
	}
	if FT_Render_Glyph(FT_GlyphSlot(rawptr(slot)), FT_RENDER_NORMAL) != 0 {
		mem.zero_slice(out)
		return false
	}
	bm := slot.bitmap
	if bm.buffer != nil && bm.width > 0 && bm.rows > 0 && bm.pixel_mode == FT_PIXEL_MODE_GRAY {
		rows := int(bm.rows)
		width := int(bm.width)
		pitch := int(bm.pitch)
		apitch := pitch < 0 ? -pitch : pitch
		flip := pitch < 0
		r0 := int(rc.h) - int(slot.bitmap_top)
		x0 := int(slot.bitmap_left)
		for by in 0..<rows {
			dy_row := r0 + by
			if dy_row < 0 || dy_row >= int(rc.h) { continue }
			sy := flip ? (rows - 1 - by) : by
			src_row := cast([^]u8)(rawptr(uintptr(rawptr(bm.buffer)) + uintptr(sy * apitch)))
			for bx in 0..<width {
				dx_col := x0 + bx
				if dx_col < 0 || dx_col >= int(rc.w) { continue }
				mask[dy_row * int(rc.w) + dx_col] = src_row[bx]
			}
		}
	}
	for i in 0..<n_px {
		mv := u32(mask[i])
		di := i * 4
		out[di + 0] = u8((u32(out[di + 0]) * mv + 127) / 255)
		out[di + 1] = u8((u32(out[di + 1]) * mv + 127) / 255)
		out[di + 2] = u8((u32(out[di + 2]) * mv + 127) / 255)
		out[di + 3] = u8((u32(out[di + 3]) * mv + 127) / 255)
	}
	return true
}

colr_eval_paint :: proc(rc: ^Colr_Ctx, op: FT_OpaquePaint, m: Mat23, out: []u8, depth: int) -> bool {
	if depth > MAX_COLR_DEPTH { mem.zero_slice(out); return false }
	rc.nodes += 1
	if rc.nodes > MAX_COLR_NODES { mem.zero_slice(out); return false }
	paint: FT_COLR_Paint
	if FT_Get_Paint(rc.face, op, &paint) == 0 {
		mem.zero_slice(out)
		return false
	}
	switch paint.format {
	case FT_COLR_PAINTFORMAT_SOLID:
		colr_fill_solid(rc, out, paint.u.solid.color)
		return true
	case FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
	     FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
	     FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		return colr_fill_gradient(rc, out, m, paint.format, &paint)
	case FT_COLR_PAINTFORMAT_COLR_LAYERS:
		mem.zero_slice(out)
		iter := paint.u.colr_layers.layer_iterator
		count := 0
		for count < MAX_COLR_NODES {
			layer := FT_OpaquePaint{}
			if FT_Get_Paint_Layers(rc.face, &iter, &layer) == 0 { break }
			count += 1
			tmp := colr_scratch_borrow(rc)
			ok := colr_eval_paint(rc, layer, m, tmp, depth + 1)
			if !ok {
				colr_scratch_release(rc, tmp)
				mem.zero_slice(out)
				return false
			}
			colr_over_into(out, tmp)
			colr_scratch_release(rc, tmp)
		}
		return true
	case FT_COLR_PAINTFORMAT_GLYPH:
		if !colr_eval_paint(rc, paint.u.glyph.paint, m, out, depth + 1) {
			mem.zero_slice(out)
			return false
		}
		return colr_mask_glyph(rc, paint.u.glyph.glyphID, m, out)
	case FT_COLR_PAINTFORMAT_COLR_GLYPH:
		child := FT_OpaquePaint{}
		if FT_Get_Color_Glyph_Paint(rc.face, paint.u.colr_glyph.glyphID, FT_COLOR_NO_ROOT_TRANSFORM, &child) == 0 {
			mem.zero_slice(out)
			return false
		}
		return colr_eval_paint(rc, child, m, out, depth + 1)
	case FT_COLR_PAINTFORMAT_TRANSFORM:
		t := Mat23_Fixed(paint.u.transform.affine)
		return colr_eval_paint(rc, paint.u.transform.paint, mat23_mul(m, t), out, depth + 1)
	case FT_COLR_PAINTFORMAT_TRANSLATE:
		t := mat23_translate(ft_fixed_f32(paint.u.translate.dx), ft_fixed_f32(paint.u.translate.dy))
		return colr_eval_paint(rc, paint.u.translate.paint, mat23_mul(m, t), out, depth + 1)
	case FT_COLR_PAINTFORMAT_SCALE:
		sx := ft_fixed_f32(paint.u.scale.scale_x)
		sy := ft_fixed_f32(paint.u.scale.scale_y)
		cx := ft_fixed_f32(paint.u.scale.center_x)
		cy := ft_fixed_f32(paint.u.scale.center_y)
		// translate(c) * scale * translate(-c)
		t := Mat23{
			xx = sx, xy = 0, dx = cx - sx * cx,
			yx = 0, yy = sy, dy = cy - sy * cy,
		}
		return colr_eval_paint(rc, paint.u.scale.paint, mat23_mul(m, t), out, depth + 1)
	case FT_COLR_PAINTFORMAT_ROTATE:
		ang := ft_fixed_f32(paint.u.rotate.angle) * PI_F32
		cx := ft_fixed_f32(paint.u.rotate.center_x)
		cy := ft_fixed_f32(paint.u.rotate.center_y)
		cs := math.cos(ang)
		sn := math.sin(ang)
		// rotate about c in y-up space: x'=cs*x - sn*y, y'=sn*x + cs*y
		t := Mat23{
			xx = cs, xy = -sn, dx = cx - cs * cx + sn * cy,
			yx = sn, yy = cs, dy = cy - sn * cx - cs * cy,
		}
		return colr_eval_paint(rc, paint.u.rotate.paint, mat23_mul(m, t), out, depth + 1)
	case FT_COLR_PAINTFORMAT_SKEW:
		ax := ft_fixed_f32(paint.u.skew.x_skew_angle) * PI_F32
		ay := ft_fixed_f32(paint.u.skew.y_skew_angle) * PI_F32
		cx := ft_fixed_f32(paint.u.skew.center_x)
		cy := ft_fixed_f32(paint.u.skew.center_y)
		tx := math.tan(ax)
		ty := math.tan(ay)
		// skew about c: x'=x+tx*y, y'=ty*x+y
		t := Mat23{
			xx = 1, xy = tx, dx = -tx * cy,
			yx = ty, yy = 1, dy = -ty * cx,
		}
		return colr_eval_paint(rc, paint.u.skew.paint, mat23_mul(m, t), out, depth + 1)
	case FT_COLR_PAINTFORMAT_COMPOSITE:
		src_buf := colr_scratch_borrow(rc)
		back_buf := colr_scratch_borrow(rc)
		ok_s := colr_eval_paint(rc, paint.u.composite.source_paint, m, src_buf, depth + 1)
		ok_b := ok_s && colr_eval_paint(rc, paint.u.composite.backdrop_paint, m, back_buf, depth + 1)
		if !ok_s || !ok_b {
			colr_scratch_release(rc, src_buf)
			colr_scratch_release(rc, back_buf)
			mem.zero_slice(out)
			return false
		}
		mode := paint.u.composite.composite_mode
		for i := 0; i + 3 < len(out); i += 4 {
			s := [4]u8{src_buf[i + 0], src_buf[i + 1], src_buf[i + 2], src_buf[i + 3]}
			b := [4]u8{back_buf[i + 0], back_buf[i + 1], back_buf[i + 2], back_buf[i + 3]}
			o := colr_composite_u8(mode, s, b)
			out[i + 0] = o[0]; out[i + 1] = o[1]; out[i + 2] = o[2]; out[i + 3] = o[3]
		}
		colr_scratch_release(rc, src_buf)
		colr_scratch_release(rc, back_buf)
		return true
	}
	mem.zero_slice(out)
	return false
}

// --- bounding box traversal (clip-box fallback) ---

Colr_Bounds :: struct {
	min_x, min_y, max_x, max_y: f32,
	valid:                       bool,
}

colr_bounds_add_point :: proc(b: ^Colr_Bounds, p: [2]f32) {
	if !b.valid {
		b.min_x = p[0]; b.max_x = p[0]
		b.min_y = p[1]; b.max_y = p[1]
		b.valid = true
		return
	}
	if p[0] < b.min_x { b.min_x = p[0] }
	if p[0] > b.max_x { b.max_x = p[0] }
	if p[1] < b.min_y { b.min_y = p[1] }
	if p[1] > b.max_y { b.max_y = p[1] }
}

colr_bounds_paint :: proc(rc: ^Colr_Ctx, op: FT_OpaquePaint, m: Mat23, b: ^Colr_Bounds, depth: int, count: ^int) {
	if depth > MAX_COLR_DEPTH { return }
	count^ += 1
	if count^ > MAX_COLR_NODES { return }
	paint: FT_COLR_Paint
	if FT_Get_Paint(rc.face, op, &paint) == 0 { return }
	switch paint.format {
	case FT_COLR_PAINTFORMAT_TRANSFORM:
		colr_bounds_paint(rc, paint.u.transform.paint, mat23_mul(m, Mat23_Fixed(paint.u.transform.affine)), b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_TRANSLATE:
		t := mat23_translate(ft_fixed_f32(paint.u.translate.dx), ft_fixed_f32(paint.u.translate.dy))
		colr_bounds_paint(rc, paint.u.translate.paint, mat23_mul(m, t), b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_SCALE:
		sx := ft_fixed_f32(paint.u.scale.scale_x)
		sy := ft_fixed_f32(paint.u.scale.scale_y)
		cx := ft_fixed_f32(paint.u.scale.center_x)
		cy := ft_fixed_f32(paint.u.scale.center_y)
		t := Mat23{xx = sx, yy = sy, dx = cx - sx * cx, dy = cy - sy * cy}
		colr_bounds_paint(rc, paint.u.scale.paint, mat23_mul(m, t), b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_ROTATE:
		ang := ft_fixed_f32(paint.u.rotate.angle) * PI_F32
		cx := ft_fixed_f32(paint.u.rotate.center_x)
		cy := ft_fixed_f32(paint.u.rotate.center_y)
		cs := math.cos(ang); sn := math.sin(ang)
		t := Mat23{xx = cs, xy = -sn, dx = cx - cs * cx + sn * cy, yx = sn, yy = cs, dy = cy - sn * cx - cs * cy}
		colr_bounds_paint(rc, paint.u.rotate.paint, mat23_mul(m, t), b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_SKEW:
		ax := ft_fixed_f32(paint.u.skew.x_skew_angle) * PI_F32
		ay := ft_fixed_f32(paint.u.skew.y_skew_angle) * PI_F32
		cx := ft_fixed_f32(paint.u.skew.center_x)
		cy := ft_fixed_f32(paint.u.skew.center_y)
		tx := math.tan(ax); ty := math.tan(ay)
		t := Mat23{xx = 1, xy = tx, dx = -tx * cy, yx = ty, yy = 1, dy = -ty * cx}
		colr_bounds_paint(rc, paint.u.skew.paint, mat23_mul(m, t), b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_GLYPH:
		gid := paint.u.glyph.glyphID
		if FT_Load_Glyph(rc.face, gid, FT_LOAD_NO_SCALE | FT_LOAD_NO_BITMAP) == 0 {
			rec := cast(^FT_FaceRec)(rawptr(rc.face))
			slot := cast(^FT_GlyphSlotRec)(rawptr(rec.glyph))
			if slot != nil && slot.outline.n_points > 0 && slot.outline.points != nil {
				pts := cast([^]FT_Vector)slot.outline.points
				for i in 0..<int(slot.outline.n_points) {
					v := pts[i]
					p := mat23_apply(m, [2]f32{f32(v.x), f32(v.y)})
					colr_bounds_add_point(b, p)
				}
			}
		}
	case FT_COLR_PAINTFORMAT_COLR_GLYPH:
		child := FT_OpaquePaint{}
		if FT_Get_Color_Glyph_Paint(rc.face, paint.u.colr_glyph.glyphID, FT_COLOR_NO_ROOT_TRANSFORM, &child) != 0 {
			colr_bounds_paint(rc, child, m, b, depth + 1, count)
		}
	case FT_COLR_PAINTFORMAT_COLR_LAYERS:
		iter := paint.u.colr_layers.layer_iterator
		layers := 0
		for layers < MAX_COLR_NODES {
			layer := FT_OpaquePaint{}
			if FT_Get_Paint_Layers(rc.face, &iter, &layer) == 0 { break }
			layers += 1
			colr_bounds_paint(rc, layer, m, b, depth + 1, count)
		}
	case FT_COLR_PAINTFORMAT_COMPOSITE:
		colr_bounds_paint(rc, paint.u.composite.source_paint, m, b, depth + 1, count)
		colr_bounds_paint(rc, paint.u.composite.backdrop_paint, m, b, depth + 1, count)
	case FT_COLR_PAINTFORMAT_SOLID,
	     FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
	     FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
	     FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		// Fills have no geometry of their own; coverage comes from GLYPH.
	}
}

// colrv1_rasterize rasterizes a COLR v1 glyph into premultiplied sRGB
// RGBA, returning a color Glyph_Bitmap ready for the text cache. The
// face must already be sized for `size_px`; FT_Set_Transform is restored
// to identity before return.
colrv1_rasterize :: proc(
	cache: ^Cache,
	entry: ^Face_Entry,
	glyph_index: u32,
	size_px: f32,
	root_paint: FT_OpaquePaint,
) -> (Glyph_Bitmap, bool) {
	face := entry.ft_face
	rc := Colr_Ctx{cache = cache, face = face}
	defer colr_scratch_cleanup(&rc)

	// Palette 0 is the default; background palette selection is not part of
	// the text cache contract.
	pd: FT_Palette_Data
	if FT_Palette_Data_Get(face, &pd) == 0 && pd.num_palettes > 0 && pd.num_palette_entries > 0 {
		pal: ^FT_Color
		if FT_Palette_Select(face, 0, &pal) == 0 && pal != nil {
			rc.palette = pal
			rc.palette_len = pd.num_palette_entries
		}
	}

	// Root transform: FreeType returns it as the first paint object when
	// requested with FT_COLOR_INCLUDE_ROOT_TRANSFORM.
	root_p: FT_COLR_Paint
	root_scale_x := f32(0)
	root_scale_y := f32(0)
	if FT_Get_Paint(face, root_paint, &root_p) != 0 && root_p.format == FT_COLR_PAINTFORMAT_TRANSFORM {
		root_scale_x = ft_fixed_f32(root_p.u.transform.affine.xx)
		root_scale_y = ft_fixed_f32(root_p.u.transform.affine.yy)
	}
	if !(root_scale_x != 0) || !(root_scale_y != 0) {
		rec := cast(^FT_FaceRec)(rawptr(face))
		upem := f32(max(int(entry.units_per_em), 1))
		if rec != nil && rec.units_per_EM > 0 { upem = f32(rec.units_per_EM) }
		root_scale_x = f32(size_px) / upem
		root_scale_y = root_scale_x
	}
	rc.ft_scale_x = root_scale_x
	rc.ft_scale_y = root_scale_y

	// Bounds: clip box when present, else paint-graph outline traversal,
	// else the em box.
	bounds := Colr_Bounds{}
	clip: FT_ClipBox
	if FT_Get_Color_Glyph_ClipBox(face, glyph_index, &clip) != 0 {
		corners := [4]FT_Vector{clip.bottom_left, clip.top_left, clip.top_right, clip.bottom_right}
		for c in corners {
			colr_bounds_add_point(&bounds, [2]f32{f32(c.x) / 64.0, f32(c.y) / 64.0})
		}
	}
	if !bounds.valid {
		count := 0
		colr_bounds_paint(&rc, root_paint, mat23_identity(), &bounds, 0, &count)
	}
	if !bounds.valid {
		bounds = Colr_Bounds{min_x = 0, min_y = 0, max_x = size_px, max_y = size_px, valid = true}
	}

	x0 := i32(math.floor_f32(bounds.min_x)) - 1
	x1 := i32(math.ceil_f32(bounds.max_x)) + 1
	y0 := i32(math.floor_f32(bounds.min_y)) - 1
	y1 := i32(math.ceil_f32(bounds.max_y)) + 1
	if x1 <= x0 { x1 = x0 + 1 }
	if y1 <= y0 { y1 = y0 + 1 }
	// Atlas-safe cap for pathological fonts: clip around the glyph center.
	if x1 - x0 > MAX_COLR_CANVAS {
		mid := (x0 + x1) / 2
		x0 = mid - MAX_COLR_CANVAS / 2
		x1 = x0 + MAX_COLR_CANVAS
	}
	if y1 - y0 > MAX_COLR_CANVAS {
		mid := (y0 + y1) / 2
		y0 = mid - MAX_COLR_CANVAS / 2
		y1 = y0 + MAX_COLR_CANVAS
	}
	w := x1 - x0
	h := y1 - y0
	rc.w = w
	rc.h = h
	rc.extra.allocator = cache.arena

	rgba := make([]u8, int(w) * int(h) * 4, cache.arena)
	if rgba == nil { return {}, false }
	base_m := mat23_translate(f32(-x0), f32(-y0))
	ok := colr_eval_paint(&rc, root_paint, base_m, rgba, 0)
	if !ok {
		delete(rgba, cache.arena)
		return {}, false
	}
	alpha := make([]u8, int(w) * int(h), cache.arena)
	if alpha == nil {
		delete(rgba, cache.arena)
		return {}, false
	}
	for i in 0..<int(w) * int(h) {
		alpha[i] = rgba[i * 4 + 3]
	}
	return Glyph_Bitmap{
		width = w, height = h, pitch = w,
		left = x0, top = y1,
		alpha = alpha, color = rgba,
	}, true
}

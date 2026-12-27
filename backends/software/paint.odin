package software

// Record painting: rect spans, glyph blits, image sampling, path
// fill+stroke over the premultiplied-linear pixmap (plan §8 CPU twin).
// Analytic coverage: rects via SDF (exact for axis-aligned integer
// rects — the golden-test class), paths via scanpath supersampling,
// glyphs via atlas alpha, images via mip-selected bilinear. Aliased
// coverage: pixel-center tests for geometry; glyph/image sampling
// unchanged (their coverage is data, not geometry).
//
// Malformed records (bad payload/clip indices, unresolvable textures)
// are skipped + counted on Backend (§8 containment) — never a crash.

import "core:math"
import r "chiib:render"
import img "chiib:images"

// record_xform resolves a record's paint transform: returns
// (forward, inverse, state) — 0 = identity (existing exact paths
// unchanged), 1 = valid transform, 2 = present-but-invalid
// (paint_record skips the record, counted — never degrades to
// painting untransformed geometry).
record_xform :: proc(b: ^Backend, cl: ^r.CmdList, c: ^r.Cmd) -> (r.Xform, r.Xform, i32) {
	idx := r.cmd_xform_idx(c)
	if idx < 0 { return r.xform_identity(), r.xform_identity(), 0 }
	if int(idx) >= len(cl.xforms) { b.errors += 1; return {}, {}, 2 }
	x := cl.xforms[idx]
	det := x.a * x.d - x.b * x.c
	if det < 1e-9 && det > -1e-9 { b.errors += 1; return {}, {}, 2 }
	inv := r.Xform{
		a = x.d / det, b = -x.b / det,
		c = -x.c / det, d = x.a / det,
	}
	inv.tx = -(inv.a * x.tx + inv.b * x.ty)
	inv.ty = -(inv.c * x.tx + inv.d * x.ty)
	return x, inv, 1
}

// xform_aabb maps a rect's corners forward and returns the
// integer pixel bounds enclosing them (padded).
xform_aabb :: proc(x: r.Xform, rx, ry, rw, rh: f32, pad: i32) -> (i32, i32, i32, i32) {
	x0, y0 := rx, ry
	x1, y1 := rx + rw, ry
	x2, y2 := rx, ry + rh
	x3, y3 := x1, y1 + rh
	p0x, p0y := r.xform_apply(x, x0, y0)
	p1x, p1y := r.xform_apply(x, x1, y1)
	p2x, p2y := r.xform_apply(x, x2, y2)
	p3x, p3y := r.xform_apply(x, x3, y3)
	minx := min(min(p0x, p1x), min(p2x, p3x))
	miny := min(min(p0y, p1y), min(p2y, p3y))
	maxx := max(max(p0x, p1x), max(p2x, p3x))
	maxy := max(max(p0y, p1y), max(p2y, p3y))
	return clamp_to_i32(minx) - pad, clamp_to_i32(miny) - pad, clamp_to_i32(maxx + 0.999) + pad, clamp_to_i32(maxy + 0.999) + pad
}

clamp_to_i32 :: proc(v: f32) -> i32 {
	if !(v == v) { return 0 }
	if v > 1e7 { return i32(1e7) }
	if v < -1e7 { return i32(-1e7) }
	return i32(v)
}

paint_record :: proc(b: ^Backend, target: ^Pixmap, cl: ^r.CmdList, c: ^r.Cmd, atlas: Glyph_Atlas, resolve: Tex_Resolver, resolve_user: rawptr) {
	clip: ^Clip_Compiled
	if c.clip_idx != r.NO_CLIP {
		clip = clip_compile(b, cl, c.clip_idx)
		if clip == nil { return } // counted in clip_compile
	}
	fwd_xf, inv_xf, xf_state := record_xform(b, cl, c)
	if xf_state == 2 { return } // invalid transform: counted above
	has_xf := xf_state == 1
	switch c.tag {
	case .Rect:
		if c.payload < 0 || int(c.payload) >= len(cl.rects) { b.errors += 1; return }
		paint_rect(b, target, c, &cl.rects[c.payload], clip, inv_xf, has_xf, fwd_xf)
	case .Text:
		if c.payload < 0 || int(c.payload) >= len(cl.runs) { b.errors += 1; return }
		paint_text(b, target, cl, &cl.runs[c.payload], c, atlas, clip, inv_xf, has_xf, fwd_xf)
	case .Image:
		if c.payload < 0 || int(c.payload) >= len(cl.images) { b.errors += 1; return }
		paint_image(b, target, c, &cl.images[c.payload], clip, resolve, resolve_user, inv_xf, has_xf, fwd_xf)
	case .Path:
		if c.payload < 0 || int(c.payload) >= len(cl.paths) { b.errors += 1; return }
		paint_path(b, target, cl, c, &cl.paths[c.payload], clip, fwd_xf, has_xf)
	case .Effect:
		if c.payload < 0 || int(c.payload) >= len(cl.effects) { b.errors += 1; return }
		paint_effect(b, target, cl, c, &cl.effects[c.payload], clip, inv_xf, has_xf, fwd_xf)
	case .Custom:
		// GPU-only Tier-3 records skip cleanly on the CPU twin (capability gate)
		b.custom_skipped += 1
	}
}

// --- rects --------------------------------------------------------------

// rect_coverage_pf evaluates analytic coverage of (possibly rounded)
// rect at pixel center (px, py) via SDF. Aliased: hard inside test.
rect_coverage :: proc(px, py: f32, x0, y0, w, h: f32, radii: [4]f32, aliased: bool, ramp: f32 = 1.0) -> f32 {
	cx := x0 + w * 0.5
	cy := y0 + h * 0.5
	if aliased {
		if px < x0 || py < y0 || px >= x0 + w || py >= y0 + h { return 0 }
		if corner_radius_at(px, py, cx, cy, radii) > 0 {
			sd := rrect_sdf_corners(px, py, cx, cy, w * 0.5, h * 0.5, radii)
			return sd <= 0 ? 1 : 0
		}
		return 1
	}
	return clamp01(0.5 - rrect_sdf_corners(px, py, cx, cy, w * 0.5, h * 0.5, radii) / ramp)
}

rect_bounds_px :: proc(x0, y0, w, h: f32, pad: i32) -> (i32, i32, i32, i32) {
	xa := clamp_to_i32(x0) - pad
	ya := clamp_to_i32(y0) - pad
	xb := clamp_to_i32(x0 + w + 0.999) + pad
	yb := clamp_to_i32(y0 + h + 0.999) + pad
	return xa, ya, xb, yb
}

fin4 :: proc(r: [4]f32) -> bool {
	for v in r { if v != v || v > 1e30 || v < -1e30 { return false } }
	return true
}

paint_rect :: proc(b: ^Backend, target: ^Pixmap, c: ^r.Cmd, p: ^r.Rect_Payload, clip: ^Clip_Compiled, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	x0, y0, w, h := c.rect[0], c.rect[1], c.rect[2], c.rect[3]
	if !fin4(c.rect) { b.errors += 1; return }
	if w <= 0 || h <= 0 { return }
	aliased := c.coverage == .Aliased
	radii := [4]f32{p.radius_tl, p.radius_tr, p.radius_br, p.radius_bl}
	half := min(w, h) * 0.5
	for i in 0..<4 { radii[i] = min(max(radii[i], 0), half) }

	// shadow first (under fill): offset rect, blur falloff via SDF ramp
	if p.shadow.a > 0 && p.shadow_blur > 0 {
		sx0 := x0 + p.shadow_dx
		sy0 := y0 + p.shadow_dy
		// scale estimate for pad width under uniform scale/rotation
		pad := i32(p.shadow_blur) + 2
		if has_xf {
			det := fwd_xf.a * fwd_xf.d - fwd_xf.b * fwd_xf.c
			sc := sqrt_abs(det)
			pad = i32(f32(pad) * sc) + 2
		}
		xa, ya, xb, yb: i32
		if has_xf {
			xa, ya, xb, yb = xform_aabb(fwd_xf, sx0, sy0, w, h, pad)
		} else {
			xa, ya, xb, yb = rect_bounds_px(sx0, sy0, w, h, i32(p.shadow_blur) + 2)
		}
		xa, ya, xb, yb = clamp_bounds_scissor(b, target, xa, ya, xb, yb)
		for y in ya..<yb {
			for x in xa..<xb {
				px := f32(x) + 0.5
				py := f32(y) + 0.5
				if has_xf { px, py = r.xform_apply(inv_xf, px, py) }
				sd := rrect_sdf_corners(px, py, sx0 + w * 0.5, sy0 + h * 0.5, w * 0.5, h * 0.5, radii)
				cov := clamp01(0.5 - sd / max(p.shadow_blur, 0.001))
				if cov <= 0 { continue }
				cov *= clip_coverage(clip, x, y)
				paint_straight(target.px, int((y * target.w + x) * 4), p.shadow, c.blend, cov)
			}
		}
	}

	xa, ya, xb, yb: i32
	if has_xf {
		xa, ya, xb, yb = xform_aabb(fwd_xf, x0, y0, w, h, 2)
	} else {
		xa, ya, xb, yb = rect_bounds_px(x0, y0, w, h, 2)
	}
	xa, ya, xb, yb = clamp_bounds_scissor(b, target, xa, ya, xb, yb)
	has_border := p.border.a > 0 && p.border_w > 0
	// Fast path: axis-aligned rect (plain, rounded, or bordered) skips
	// per-pixel rrect_sdf/sqrtf for strictly interior pixels where
	// cov == 1, inner == 1 (pure fill, 0 border), and clip == 1.
	if !has_xf && (clip == nil || clip.kind == .Rect || clip.kind == .RRect) {
		max_r := max(max(radii[0], radii[1]), max(radii[2], radii[3]))
		inset := max(max_r, has_border ? p.border_w : 0) + 1.5
		cx0, cy0, cx1, cy1 := x0 + inset, y0 + inset, x0 + w - inset, y0 + h - inset
		if clip != nil {
			cinset: f32 = 0.5
			if clip.kind == .RRect {
				// Conservative interior inset of the RRect clip mask (mask == 255 inside).
				cinset = max(max(clip.radii[0], clip.radii[1]), max(clip.radii[2], clip.radii[3])) + 2.0
			}
			cx0 = max(cx0, clip.rect[0] + cinset)
			cy0 = max(cy0, clip.rect[1] + cinset)
			cx1 = min(cx1, clip.rect[0] + clip.rect[2] - cinset)
			cy1 = min(cy1, clip.rect[1] + clip.rect[3] - cinset)
		}
		ix0 := max(xa, i32(ceil_f(cx0)))
		iy0 := max(ya, i32(ceil_f(cy0)))
		ix1 := min(xb, i32(floor_f(cx1)))
		iy1 := min(yb, i32(floor_f(cy1)))
		if ix1 > ix0 && iy1 > iy0 {
			sr := p.fill.r * p.fill.a
			sg := p.fill.g * p.fill.a
			sb := p.fill.b * p.fill.a
			sa := p.fill.a
			opaque_over := (c.blend == .Over || c.blend == .Copy) && sa >= 1.0
			fill_visible := sa > 0 || c.blend == .Copy || c.blend == .Erase
			paint_edge_px :: proc(target: ^Pixmap, c: ^r.Cmd, p: ^r.Rect_Payload, clip: ^Clip_Compiled, x, y: i32, x0, y0, w, h: f32, radii: [4]f32, aliased, has_border: bool) {
				px := f32(x) + 0.5
				py := f32(y) + 0.5
				cov := rect_coverage(px, py, x0, y0, w, h, radii, aliased, 1.0)
				if cov <= 0 { return }
				ck := clip_coverage(clip, x, y)
				if ck <= 0 { return }
				di := int((y * target.w + x) * 4)
				if has_border {
					iw := w - 2 * p.border_w
					ih := h - 2 * p.border_w
					inner := f32(0)
					if iw > 0 && ih > 0 {
						ir := radii
						for i in 0..<4 { ir[i] = max(radii[i] - p.border_w, 0) }
						inner = rect_coverage(px, py, x0 + p.border_w, y0 + p.border_w, iw, ih, ir, aliased, 1.0)
					}
					wb := max(cov - inner, 0)
					wf := max(inner, 0)
					inv := 1.0 / cov
					br := (p.border.r * p.border.a * wb + p.fill.r * p.fill.a * wf) * inv
					bg := (p.border.g * p.border.a * wb + p.fill.g * p.fill.a * wf) * inv
					bb := (p.border.b * p.border.a * wb + p.fill.b * p.fill.a * wf) * inv
					ba := (p.border.a * wb + p.fill.a * wf) * inv
					paint_span(target.px, di, br, bg, bb, ba, c.blend, cov * ck)
				} else {
					paint_straight(target.px, di, p.fill, c.blend, cov * ck)
				}
			}
			for y in ya ..< yb {
				if y >= iy0 && y < iy1 {
					for x in xa ..< ix0 {
						paint_edge_px(target, c, p, clip, x, y, x0, y0, w, h, radii, aliased, has_border)
					}
					if fill_visible {
						row_off := int(y * target.w)
						if opaque_over {
							fill_v := F32x4{sr, sg, sb, 1.0}
							for x in ix0 ..< ix1 {
								store_f32x4(target.px, (row_off + int(x)) * 4, fill_v)
							}
						} else if c.blend == .Over {
							src_v := F32x4{sr, sg, sb, sa}
							ia_v := F32x4(1.0 - sa)
							for x in ix0 ..< ix1 {
								di := (row_off + int(x)) * 4
								store_f32x4(target.px, di, src_v + load_f32x4(target.px, di) * ia_v)
							}
						} else {
							for x in ix0 ..< ix1 {
								paint_span(target.px, (row_off + int(x)) * 4, sr, sg, sb, sa, c.blend, 1.0)
							}
						}
					}
					for x in ix1 ..< xb {
						paint_edge_px(target, c, p, clip, x, y, x0, y0, w, h, radii, aliased, has_border)
					}
				} else {
					for x in xa ..< xb {
						paint_edge_px(target, c, p, clip, x, y, x0, y0, w, h, radii, aliased, has_border)
					}
				}
			}
			return
		}
	}
	for y in ya..<yb {
		for x in xa..<xb {
			px := f32(x) + 0.5
			py := f32(y) + 0.5
			if has_xf { px, py = r.xform_apply(inv_xf, px, py) }
			cov := rect_coverage(px, py, x0, y0, w, h, radii, aliased, has_xf ? 1.5 : 1.0)
			if cov <= 0 { continue }
			ck := clip_coverage(clip, x, y)
			if ck <= 0 { continue }
			di := int((y * target.w + x) * 4)
			// border + fill: combine in one premultiplied blend so the
			// anti-aliased inner seam does not double-darken
			if has_border {
				iw := w - 2 * p.border_w
				ih := h - 2 * p.border_w
				inner := f32(0)
				if iw > 0 && ih > 0 {
					ir := radii
					for i in 0..<4 { ir[i] = max(radii[i] - p.border_w, 0) }
					inner = rect_coverage(px, py, x0 + p.border_w, y0 + p.border_w, iw, ih, ir, aliased, has_xf ? 1.5 : 1.0)
				}
				wb := max(cov - inner, 0)
				wf := max(inner, 0)
				inv := 1.0 / cov
				sr := (p.border.r * p.border.a * wb + p.fill.r * p.fill.a * wf) * inv
				sg := (p.border.g * p.border.a * wb + p.fill.g * p.fill.a * wf) * inv
				sb := (p.border.b * p.border.a * wb + p.fill.b * p.fill.a * wf) * inv
				sa := (p.border.a * wb + p.fill.a * wf) * inv
				paint_span(target.px, di, sr, sg, sb, sa, c.blend, cov * ck)
			} else {
				paint_straight(target.px, di, p.fill, c.blend, cov * ck)
			}
		}
	}
}

sqrt_abs :: proc(v: f32) -> f32 {
	a := v
	if a < 0 { a = -a }
	if a == 0 { return 0 }
	// Newton from bit seed (same approach as clip sqrtf)
	bits := transmute(u32)a
	x := transmute(f32)((bits >> 1) + 0x1F800000)
	for i in 0..<5 { x = 0.5 * (x + a / x) }
	return x
}

// --- text ---------------------------------------------------------------

// color_glyph_rgba samples a premultiplied sRGB-encoded color-atlas texel,
// un-premultiplies in the encoded domain, decodes to linear, and applies
// the run tint (straight linear).
@(private = "file")
color_glyph_rgba :: proc(atlas_color: []u8, si: int, tint: r.Color) -> r.Color {
	a := f32(atlas_color[si + 3]) / 255.0
	if a <= 0 { return {} }
	rr := (f32(atlas_color[si + 0]) / 255.0) / a
	gg := (f32(atlas_color[si + 1]) / 255.0) / a
	bb := (f32(atlas_color[si + 2]) / 255.0) / a
	return r.Color{
		r.srgb_to_linear(rr) * tint.r,
		r.srgb_to_linear(gg) * tint.g,
		r.srgb_to_linear(bb) * tint.b,
		a * tint.a,
	}
}

@(private = "file")
glyph_contrast_lut :: proc(b: ^Backend, col: r.Color) -> ^[256]f32 {
	if !b.glyph_lut_valid || b.glyph_lut_color != col {
		luma := clamp(col.r * 0.2126 + col.g * 0.7152 + col.b * 0.0722, 0.0, 1.0)
		gamma := 0.68 + (1.18 - 0.68) * math.sqrt(luma)
		b.glyph_lut[0] = 0
		b.glyph_lut[255] = 1
		for i in 1 ..< 255 {
			b.glyph_lut[i] = math.pow(f32(i) / 255.0, gamma)
		}
		b.glyph_lut_color = col
		b.glyph_lut_valid = true
	}
	return &b.glyph_lut
}

@(private = "file")
paint_glyph_px :: #force_inline proc(target: ^Pixmap, di: int, atlas: Glyph_Atlas, sx, sy: int, is_color: bool, run_color: r.Color, blend: r.Blend_Mode, cov: f32, lut: ^[256]f32) {
	if is_color && atlas.color != nil {
		cc := color_glyph_rgba(atlas.color, (sy * int(atlas.w) + sx) * 4, run_color)
		paint_straight(target.px, di, cc, blend, cov)
	} else if atlas.alpha != nil {
		a := lut[atlas.alpha[sy * int(atlas.w) + sx]]
		if a > 0 { paint_straight(target.px, di, run_color, blend, a * cov) }
	}
}

paint_text :: proc(b: ^Backend, target: ^Pixmap, cl: ^r.CmdList, run: ^r.Glyph_Run, c: ^r.Cmd, atlas: Glyph_Atlas, clip: ^Clip_Compiled, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	if atlas.alpha == nil && atlas.color == nil { b.errors += 1; return }
	if run.inst_off < 0 || run.inst_cnt < 0 || int(run.inst_off) + int(run.inst_cnt) > len(cl.glyphs) {
		b.errors += 1
		return
	}
	lut := glyph_contrast_lut(b, run.color)
	for ii in 0..<int(run.inst_cnt) {
		inst := &cl.glyphs[int(run.inst_off) + ii]
		ax, ay, aw, ah := inst.atlas[0], inst.atlas[1], inst.atlas[2], inst.atlas[3]
		if aw <= 0 || ah <= 0 { continue }
		ox, oy := inst.offset[0], inst.offset[1]
		if has_xf {
			xa, ya, xb, yb := xform_aabb(fwd_xf, ox, oy, f32(aw), f32(ah), 1)
			xa, ya, xb, yb = clamp_bounds_scissor(b, target, xa, ya, xb, yb)
			for ty in ya..<yb {
				for tx in xa..<xb {
					lx, ly := r.xform_apply(inv_xf, f32(tx) + 0.5, f32(ty) + 0.5)
					gx := int(floor_f(lx - ox))
					gy := int(floor_f(ly - oy))
					if gx < 0 || gy < 0 || gx >= int(aw) || gy >= int(ah) { continue }
					sx := int(ax) + gx
					sy := int(ay) + gy
					if sx < 0 || sx >= int(atlas.w) || sy < 0 || sy >= int(atlas.h) { continue }
					cov := clip_coverage(clip, tx, ty)
					if cov <= 0 { continue }
					di := (int(ty) * int(target.w) + int(tx)) * 4
					paint_glyph_px(target, di, atlas, sx, sy, inst.is_color, run.color, c.blend, cov, lut)
				}
			}
			continue
		}
		dx := int(ox + 0.5)
		dy := int(oy + 0.5)
		tx0_i, ty0_i, tx1_i, ty1_i := clamp_bounds_scissor(b, target, i32(dx), i32(dy), i32(dx) + aw, i32(dy) + ah)
		for ty in int(ty0_i)..<int(ty1_i) {
			sy := int(ay) + (ty - dy)
			if sy < 0 || sy >= int(atlas.h) { continue }
			for tx in int(tx0_i)..<int(tx1_i) {
				sx := int(ax) + (tx - dx)
				if sx < 0 || sx >= int(atlas.w) { continue }
				cov := clip_coverage(clip, i32(tx), i32(ty))
				if cov <= 0 { continue }
				di := (ty * int(target.w) + tx) * 4
				paint_glyph_px(target, di, atlas, sx, sy, inst.is_color, run.color, c.blend, cov, lut)
			}
		}
	}
}

// --- images -------------------------------------------------------------

paint_image :: proc(b: ^Backend, target: ^Pixmap, c: ^r.Cmd, p: ^r.Image_Payload, clip: ^Clip_Compiled, resolve: Tex_Resolver, resolve_user: rawptr, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	if resolve == nil { b.tex_miss += 1; return }
	chain := resolve(p.tex_idx, p.tex_gen, resolve_user)
	if chain == nil { b.tex_miss += 1; return }
	dst_x, dst_y, dst_w, dst_h := c.rect[0], c.rect[1], c.rect[2], c.rect[3]
	if !fin4(c.rect) || !fin4(p.src) { b.errors += 1; return }
	if dst_w <= 0 || dst_h <= 0 { return }
	src_x, src_y, src_w, src_h := p.src[0], p.src[1], p.src[2], p.src[3]
	if src_w <= 0 || src_h <= 0 { return }

	// mip level from dst/src ratio (CPU twin of derivative LOD, §5)
	level: i32 = 0
	if p.filter == .Linear {
		ratio := max(src_w / dst_w, src_h / dst_h)
		if ratio > 1.0 { level = ilog2_f(ratio) }
		if level > chain.levels - 1 { level = chain.levels - 1 }
	}
	lw, lh := img.level_dims_strict(chain.w, chain.h, level)
	loff := img.level_offset(chain^, level)
	// scale src rect into level space
	ls := f32(lw) / f32(chain.w)
	lsx := src_x * ls
	lsy := src_y * ls
	lsw := src_w * ls
	lsh := src_h * ls

	xa, ya, xb, yb: i32
	if has_xf {
		xa, ya, xb, yb = xform_aabb(fwd_xf, dst_x, dst_y, dst_w, dst_h, 1)
	} else {
		xa, ya, xb, yb = rect_bounds_px(dst_x, dst_y, dst_w, dst_h, 1)
	}
	xa, ya, xb, yb = clamp_bounds_scissor(b, target, xa, ya, xb, yb)
	for y in ya..<yb {
		for x in xa..<xb {
			px := f32(x) + 0.5
			py := f32(y) + 0.5
			if has_xf { px, py = r.xform_apply(inv_xf, px, py) }
			if px < dst_x || py < dst_y || px >= dst_x + dst_w || py >= dst_y + dst_h { continue }
			cov := clip_coverage(clip, x, y)
			if cov <= 0 { continue }
			u := lsx + (px - dst_x) / dst_w * lsw
			v := lsy + (py - dst_y) / dst_h * lsh
			samp := sample_level(chain.data, loff, lw, lh, u, v, p.filter, p.address)
			// samp is already premultiplied linear; tint is straight:
			// premultiply tint once (no double premultiplication)
			ta := p.tint.a
			sr := samp.r * p.tint.r * ta
			sg := samp.g * p.tint.g * ta
			sb := samp.b * p.tint.b * ta
			sa := samp.a * ta
			paint_span(target.px, int((y * target.w + x) * 4), sr, sg, sb, sa, c.blend, cov)
		}
	}
}

// sample_level reads one texel (converted linear premultiplied) with
// linear/nearest filtering and address wrap. Coordinates are in
// level texel space (pixel centers at .5).
sample_level :: proc(data: []byte, off: int, lw, lh: i32, u, v: f32, filter: r.Filter_Mode, address: r.Address_Mode) -> r.Color {
	addr :: proc(t: f32, n: i32, mode: r.Address_Mode) -> f32 {
		if n <= 0 { return 0 }
		fn := f32(n)
		switch mode {
		case .Clamp_To_Edge:
			return min(max(t, 0.5), fn - 0.5)
		case .Repeat:
			x := t - fn * f32(int(t / fn))
			if x < 0 { x += fn }
			return x
		case .Mirrored_Repeat:
			m := fn * 2
			x := t - m * f32(int(t / m))
			if x < 0 { x += m }
			if x > fn { x = m - x }
			return x
		}
		return t
	}
	uu := addr(u, lw, address)
	vv := addr(v, lh, address)
	if filter == .Nearest {
		x := min(max(int(uu), 0), int(lw) - 1)
		y := min(max(int(vv), 0), int(lh) - 1)
		return read_texel_premult(data, off + (y * int(lw) + x) * 8)
	}
	// bilinear: texel centers at i+0.5; neighbors follow address mode
	fx := uu - 0.5
	fy := vv - 0.5
	x0 := int(floor_f(fx))
	y0 := int(floor_f(fy))
	tx := fx - f32(x0)
	ty := fy - f32(y0)
	c00 := read_texel_premult(data, off + (addr_idx(y0, lh, address) * int(lw) + addr_idx(x0, lw, address)) * 8)
	c10 := read_texel_premult(data, off + (addr_idx(y0, lh, address) * int(lw) + addr_idx(x0 + 1, lw, address)) * 8)
	c01 := read_texel_premult(data, off + (addr_idx(y0 + 1, lh, address) * int(lw) + addr_idx(x0, lw, address)) * 8)
	c11 := read_texel_premult(data, off + (addr_idx(y0 + 1, lh, address) * int(lw) + addr_idx(x0 + 1, lw, address)) * 8)
	lerp := proc(a, b, t: f32) -> f32 { return a + (b - a) * t }
	top := r.Color{lerp(c00.r, c10.r, tx), lerp(c00.g, c10.g, tx), lerp(c00.b, c10.b, tx), lerp(c00.a, c10.a, tx)}
	bot := r.Color{lerp(c01.r, c11.r, tx), lerp(c01.g, c11.g, tx), lerp(c01.b, c11.b, tx), lerp(c01.a, c11.a, tx)}
	return {lerp(top.r, bot.r, ty), lerp(top.g, bot.g, ty), lerp(top.b, bot.b, ty), lerp(top.a, bot.a, ty)}
}

addr_idx :: proc(i: int, n: i32, mode: r.Address_Mode) -> int {
	nn := int(n)
	if nn <= 0 { return 0 }
	switch mode {
	case .Clamp_To_Edge:
		return clamp_idx(i, n)
	case .Repeat:
		m := i % nn
		if m < 0 { m += nn }
		return m
	case .Mirrored_Repeat:
		period := nn * 2
		m := i % period
		if m < 0 { m += period }
		if m >= nn { m = period - 1 - m }
		return m
	}
	return clamp_idx(i, n)
}

clamp_idx :: proc(i: int, n: i32) -> int {
	if i < 0 { return 0 }
	if i >= int(n) { return int(n) - 1 }
	return i
}

floor_f :: proc(v: f32) -> f32 {
	i := int(v)
	if v < 0 && f32(i) != v { i -= 1 }
	return f32(i)
}

// ilog2_f: floor(log2(v)) for v >= 1 via exponent bits (exact).
ilog2_f :: proc(v: f32) -> i32 {
	if v < 1 { return 0 }
	bits := transmute(u32)v
	return i32((bits >> 23) & 0xFF) - 127
}

read_texel_premult :: proc(data: []byte, off: int) -> r.Color {
	return {
		img.half_to_f32(img_load_u16(data[off:])),
		img.half_to_f32(img_load_u16(data[off+2:])),
		img.half_to_f32(img_load_u16(data[off+4:])),
		img.half_to_f32(img_load_u16(data[off+6:])),
	}
}

img_load_u16 :: proc(b: []byte) -> u16 { return u16(b[0]) | u16(b[1]) << 8 }

// paint_cov blends a u16 coverage buffer (bounds at bx0,by0) with one color.
paint_cov :: proc(b: ^Backend, target: ^Pixmap, cov: []u16, bw, bh: i32, bx0, by0: i32, col: r.Color, blend: r.Blend_Mode, clip: ^Clip_Compiled, max_cov: f32) {
	_ = b
	for y in 0..<int(bh) {
		for x in 0..<int(bw) {
			cv := cov[y * int(bw) + x]
			if cv == 0 { continue }
			k := f32(min(cv, u16(max_cov))) / max_cov
			tx := bx0 + i32(x)
			ty := by0 + i32(y)
			if tx < 0 || ty < 0 || tx >= target.w || ty >= target.h { continue }
			k *= clip_coverage(clip, tx, ty)
			if k <= 0 { continue }
			paint_straight(target.px, int((ty * target.w + tx) * 4), col, blend, k)
		}
	}
}

// --- paths --------------------------------------------------------------

paint_path :: proc(b: ^Backend, target: ^Pixmap, cl: ^r.CmdList, c: ^r.Cmd, p: ^r.Path_Payload, clip: ^Clip_Compiled, fwd_xf: r.Xform, has_xf: bool) {
	if p.pts_off < 0 || p.pts_cnt < 0 || int(p.pts_off) + int(p.pts_cnt) > len(cl.path_pts) {
		b.errors += 1
		return
	}
	raw_pts := cl.path_pts[int(p.pts_off):int(p.pts_off) + int(p.pts_cnt)]
	for rp in raw_pts {
		if rp.x != rp.x || rp.y != rp.y || rp.x > 1e30 || rp.y > 1e30 || rp.x < -1e30 || rp.y < -1e30 {
			b.errors += 1
			return
		}
	}
	if len(raw_pts) < 2 && p.fill.a <= 0 && p.stroke.a <= 0 && c.blend != .Erase { return }
	// wire points are node-local; translate into target space, then
	// forward-transform when the record carries one (exact for
	// paths: points map, scan conversion unchanged).
	tpts := make([dynamic]r.Vec2_Like, 0, len(raw_pts), b.allocator)
	defer delete(tpts)
	for rp in raw_pts {
		lx := rp.x + c.rect[0]
		ly := rp.y + c.rect[1]
		if has_xf { lx, ly = r.xform_apply(fwd_xf, lx, ly) }
		append(&tpts, r.Vec2_Like{lx, ly})
	}
	pts := tpts[:]
	aliased := c.coverage == .Aliased
	ss: i32 = aliased ? 1 : SS
	max_cov := f32(ss * ss)
	// uniform scale factor for stroke width (sqrt |det|; rotation = 1)
	stroke_scale: f32 = 1
	if has_xf {
		det := fwd_xf.a * fwd_xf.d - fwd_xf.b * fwd_xf.c
		stroke_scale = sqrt_abs(det)
	}

	// bounds: tight AABB of the transformed path points (a path paints
	// nothing outside its vertices + stroke pad; using c.rect here would
	// inflate a 1-px gridline to the entire canvas).
	if len(pts) == 0 { return }
	minx, miny := f32(1e30), f32(1e30)
	maxx, maxy := f32(-1e30), f32(-1e30)
	for pt in pts {
		if pt.x < minx { minx = pt.x }
		if pt.x > maxx { maxx = pt.x }
		if pt.y < miny { miny = pt.y }
		if pt.y > maxy { maxy = pt.y }
	}
	bx0 := i32(floor_f(minx)) - 1
	by0 := i32(floor_f(miny)) - 1
	bx1 := i32(floor_f(maxx)) + 2
	by1 := i32(floor_f(maxy)) + 2
	if p.stroke.a > 0 && p.stroke_width > 0 {
		pad := i32(p.stroke_width * stroke_scale) + 2
		bx0 -= pad; by0 -= pad; bx1 += pad; by1 += pad
	}
	bx0, by0, bx1, by1 = clamp_bounds_scissor(b, target, bx0, by0, bx1, by1)
	bw := bx1 - bx0
	bh := by1 - by0
	if bw <= 0 || bh <= 0 { return }

	rect4 := [4]f32{f32(bx0), f32(by0), f32(bw), f32(bh)}

	// fill and stroke paint from SEPARATE coverage buffers (stroke over
	// fill, the usual painter's order); merging them would paint stroke
	// color across the whole interior.
	if (p.fill.a > 0 || c.blend == .Erase) && p.closed && len(pts) >= 3 {
		cov := make([]u16, int(bw) * int(bh), b.allocator)
		defer delete(cov, b.allocator)
		scan_fill(b, cov, bw, bh, rect4, pts, p.rule, aliased)
		paint_cov(b, target, cov, bw, bh, bx0, by0, p.fill, c.blend, clip, max_cov)
	}
	if (p.stroke.a > 0 || c.blend == .Erase) && p.stroke_width > 0 && len(pts) >= 2 {
		hw := p.stroke_width * stroke_scale * 0.5
		if !p.closed {
			outline := make([dynamic]r.Vec2_Like, 0, len(pts) * 2 + 16, b.allocator)
			defer delete(outline)
			if stroke_open_outline(pts, hw, p.cap, p.join, &outline, b.allocator) {
				cov := make([]u16, int(bw) * int(bh), b.allocator)
				defer delete(cov, b.allocator)
				scan_fill(b, cov, bw, bh, rect4, outline[:], .Nonzero, aliased)
				paint_cov(b, target, cov, bw, bh, bx0, by0, p.stroke, c.blend, clip, max_cov)
			}
		} else {
			scov := make([]i16, int(bw) * int(bh), b.allocator)
			defer delete(scov, b.allocator)
			tmp := make([]u16, int(bw) * int(bh), b.allocator)
			defer delete(tmp, b.allocator)
			outer := make([dynamic]r.Vec2_Like, 0, 16, b.allocator)
			inner := make([dynamic]r.Vec2_Like, 0, 16, b.allocator)
			defer delete(outer)
			defer delete(inner)
			ok_o := offset_ring(pts, hw, p.join, &outer, b.allocator)
			ok_i := offset_ring(pts, -hw, p.join, &inner, b.allocator)
			if ok_o {
				for i in 0..<len(tmp) { tmp[i] = 0 }
				scan_fill(b, tmp, bw, bh, rect4, outer[:], .Nonzero, aliased)
				for i in 0..<len(tmp) { scov[i] += i16(tmp[i]) }
			}
			if ok_i {
				for i in 0..<len(tmp) { tmp[i] = 0 }
				scan_fill(b, tmp, bw, bh, rect4, inner[:], .Nonzero, aliased)
				for i in 0..<len(tmp) { scov[i] -= i16(tmp[i]) }
			}
			for y in 0..<int(bh) {
				for x in 0..<int(bw) {
					v := scov[y * int(bw) + x]
					if v <= 0 { continue }
					k := min(f32(v), max_cov) / max_cov
					tx := bx0 + i32(x)
					ty := by0 + i32(y)
					k *= clip_coverage(clip, tx, ty)
					if k <= 0 { continue }
					paint_straight(target.px, int((ty * target.w + tx) * 4), p.stroke, c.blend, k)
				}
			}
		}
	}
}

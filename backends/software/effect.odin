package software

// CPU twins for GPU effects: multi-stop linear/radial and 4-corner
// gradients, plus separable Gaussian backdrop blur over a snapshot of
// the current target. Malformed payloads skip + count (never crash).

import "core:math"
import r "chiib:render"

MAX_BLUR_RADIUS :: f32(64.0)

clamp_blur_radius :: proc(radius: f32) -> f32 {
	if !(radius > 0) { return 0 }
	return min(radius, MAX_BLUR_RADIUS)
}

blur_kernel_half :: proc(radius: f32) -> int {
	return int(math.ceil_f32(radius * 2.5))
}

blur_sigma :: proc(radius: f32) -> f32 {
	return max(radius * 0.5, 0.5)
}

lerp_color :: proc(a, b: r.Color, t: f32) -> r.Color {
	return {
		a.r + (b.r - a.r) * t,
		a.g + (b.g - a.g) * t,
		a.b + (b.b - a.b) * t,
		a.a + (b.a - a.a) * t,
	}
}

// eval_gradient_stops clamps t to [0, 1] and linearly interpolates
// between the bracketing stops in straight linear color space.
eval_gradient_stops :: proc(stops: []r.Gradient_Stop, t: f32) -> r.Color {
	tt := clamp01(t)
	if len(stops) == 0 { return {} }
	if tt <= stops[0].offset { return stops[0].color }
	for i in 0..<len(stops) - 1 {
		a := stops[i]
		b := stops[i + 1]
		if tt <= b.offset {
			span := b.offset - a.offset
			if span <= 1e-12 { return b.color }
			return lerp_color(a.color, b.color, (tt - a.offset) / span)
		}
	}
	return stops[len(stops) - 1].color
}

fin2 :: proc(v: [2]f32) -> bool {
	return v[0] == v[0] && v[1] == v[1] && v[0] > -1e30 && v[0] < 1e30 && v[1] > -1e30 && v[1] < 1e30
}

fin_color :: proc(c: r.Color) -> bool {
	return c.r == c.r && c.g == c.g && c.b == c.b && c.a == c.a &&
		c.r > -1e30 && c.r < 1e30 && c.g > -1e30 && c.g < 1e30 &&
		c.b > -1e30 && c.b < 1e30 && c.a > -1e30 && c.a < 1e30
}

clamp_i :: proc(v, lo, hi: int) -> int {
	if v < lo { return lo }
	if v > hi { return hi }
	return v
}

paint_effect :: proc(b: ^Backend, target: ^Pixmap, cl: ^r.CmdList, c: ^r.Cmd, p: ^r.Effect_Payload, clip: ^Clip_Compiled, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	if !fin4(c.rect) { b.errors += 1; return }
	x0, y0, w, h := c.rect[0], c.rect[1], c.rect[2], c.rect[3]
	if w <= 0 || h <= 0 { return }
	if !fin4(p.radii) { b.errors += 1; return }
	switch p.kind {
	case .Gradient:
		if p.grad_kind != .Linear && p.grad_kind != .Radial && p.grad_kind != .Four_Corner {
			b.errors += 1
			return
		}
		if !fin2(p.p0) || !fin2(p.p1) || p.radius != p.radius { b.errors += 1; return }
		for i in 0..<4 {
			if !fin_color(p.corners[i]) { b.errors += 1; return }
		}
		cnt := int(p.stop_cnt)
		if cnt < 0 || p.stop_off < 0 { b.errors += 1; return }
		if cnt > 16 { cnt = 16 }
		if int(p.stop_off) + cnt > len(cl.grad_stops) { b.errors += 1; return }
		stops := cl.grad_stops[int(p.stop_off):int(p.stop_off) + cnt] if cnt > 0 else nil
		for s in stops {
			if s.offset != s.offset || !fin_color(s.color) { b.errors += 1; return }
		}
		paint_gradient(b, target, c, p, stops, x0, y0, w, h, clip, inv_xf, has_xf, fwd_xf)
	case .Backdrop_Blur:
		if !(p.radius >= 0) || p.radius > 1e30 || !fin_color(p.tint) { b.errors += 1; return }
		paint_backdrop_blur(b, target, c, p, x0, y0, w, h, clip, inv_xf, has_xf, fwd_xf)
	}
}

paint_gradient :: proc(b: ^Backend, target: ^Pixmap, c: ^r.Cmd, p: ^r.Effect_Payload, stops: []r.Gradient_Stop, x0, y0, w, h: f32, clip: ^Clip_Compiled, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	aliased := c.coverage == .Aliased
	radii := [4]f32{p.radii[0], p.radii[1], p.radii[2], p.radii[3]}
	half := min(w, h) * 0.5
	for i in 0..<4 { radii[i] = clamp(radii[i], 0, half) }
	ramp: f32 = has_xf ? 1.5 : 1.0

	xa, ya, xb, yb: i32
	if has_xf {
		xa, ya, xb, yb = xform_aabb(fwd_xf, x0, y0, w, h, 2)
	} else {
		xa, ya, xb, yb = rect_bounds_px(x0, y0, w, h, 2)
	}
	xa, ya, xb, yb = clamp_bounds_scissor(b, target, xa, ya, xb, yb)
	if clip != nil {
		// Intersect loop bounds with clip bounds up front.
		cxa := max(xa, i32(floor_f(clip.rect[0])))
		cya := max(ya, i32(floor_f(clip.rect[1])))
		cxb := min(xb, i32(ceil_f(clip.rect[0] + clip.rect[2])))
		cyb := min(yb, i32(ceil_f(clip.rect[1] + clip.rect[3])))
		xa, ya, xb, yb = cxa, cya, cxb, cyb
		if xb <= xa || yb <= ya { return }
	}
	no_radii := !has_xf && radii[0] == 0 && radii[1] == 0 && radii[2] == 0 && radii[3] == 0
	is_vertical_linear := !has_xf && p.grad_kind == .Linear && p.p1[0] == p.p0[0] && p.p1[1] != p.p0[1]
	inv_w := 1.0 / w
	inv_h := 1.0 / h

	// Fast path: axis-aligned vertical linear gradient with no rounded corners
	// and Over blend (area fills under charts). Avoids per-pixel clip_coverage
	// and paint_straight function-call overhead.
	if is_vertical_linear && no_radii && c.blend == .Over && (clip == nil || clip.kind == .Path || clip.kind == .RRect) {
		ix0 := max(xa, i32(ceil_f(x0 + 0.5)))
		ix1 := min(xb, i32(floor_f(x0 + w - 0.5)))
		has_mask := clip != nil && clip.mask != nil
		crx := has_mask ? clip.rect[0] : 0
		cry := has_mask ? clip.rect[1] : 0
		cmw := has_mask ? int(clip.mw) : 0
		cmh := has_mask ? int(clip.mh) : 0
		inv255 :: f32(1.0 / 255.0)
		for y in ya ..< yb {
			py := f32(y) + 0.5
			y_cov: f32 = 1.0
			if aliased {
				if py < y0 || py >= y0 + h { continue }
			} else {
				y_cov = clamp01(0.5 - max(y0 - py, py - (y0 + h)))
				if y_cov <= 0 { continue }
			}
			v := (py - y0) * inv_h
			rc := eval_gradient_stops(stops, (v - p.p0[1]) / (p.p1[1] - p.p0[1]))
			if rc.a <= 0 { continue }
			sr := rc.r * rc.a * y_cov
			sg := rc.g * rc.a * y_cov
			sb := rc.b * rc.a * y_cov
			sa := rc.a * y_cov
			my := has_mask ? int(py - cry) : 0
			if has_mask && (my < 0 || my >= cmh) { continue }
			mrow := my * cmw
			trow := int(y * target.w)
			for x in xa ..< xb {
				k: f32 = 1.0
				if has_mask {
					mx := int(f32(x) + 0.5 - crx)
					if mx < 0 || mx >= cmw { continue }
					mv := clip.mask[mrow + mx]
					if mv == 0 { continue }
					if mv < 255 { k = f32(mv) * inv255 }
				}
				if x < ix0 || x >= ix1 {
					px := f32(x) + 0.5
					if aliased {
						if px < x0 || px >= x0 + w { continue }
					} else {
						xc := clamp01(0.5 - max(x0 - px, px - (x0 + w)))
						if xc <= 0 { continue }
						k *= xc
					}
				}
				di := (trow + int(x)) * 4
				ea := sa * k
				ia := 1.0 - ea
				target.px[di + 0] = sr * k + target.px[di + 0] * ia
				target.px[di + 1] = sg * k + target.px[di + 1] * ia
				target.px[di + 2] = sb * k + target.px[di + 2] * ia
				target.px[di + 3] = ea + target.px[di + 3] * ia
			}
		}
		return
	}
	for y in ya..<yb {
		py := f32(y) + 0.5
		row_col: r.Color
		if is_vertical_linear {
			v := (py - y0) * inv_h
			row_col = eval_gradient_stops(stops, (v - p.p0[1]) / (p.p1[1] - p.p0[1]))
		}
		y_cov: f32 = 1.0
		if no_radii {
			if aliased {
				if py < y0 || py >= y0 + h { continue }
			} else {
				y_cov = clamp01(0.5 - max(y0 - py, py - (y0 + h)))
				if y_cov <= 0 { continue }
			}
		}
		row_off := int(y * target.w)
		for x in xa..<xb {
			ck := clip_coverage(clip, x, y)
			if ck <= 0 { continue }
			px := f32(x) + 0.5
			if has_xf { px, py = r.xform_apply(inv_xf, px, f32(y) + 0.5) }
			cov: f32
			if no_radii {
				if aliased {
					if px < x0 || px >= x0 + w { continue }
					cov = 1.0
				} else {
					x_cov := clamp01(0.5 - max(x0 - px, px - (x0 + w)))
					cov = min(x_cov, y_cov)
					if cov <= 0 { continue }
				}
			} else {
				cov = rect_coverage(px, py, x0, y0, w, h, radii, aliased, ramp)
				if cov <= 0 { continue }
			}
			col: r.Color
			if is_vertical_linear {
				col = row_col
			} else {
				u := (px - x0) * inv_w
				v := (py - y0) * inv_h
				switch p.grad_kind {
				case .Linear:
					dx := p.p1[0] - p.p0[0]
					dy := p.p1[1] - p.p0[1]
					denom := dx * dx + dy * dy
					t: f32 = 0
					if denom > 1e-12 {
						t = ((u - p.p0[0]) * dx + (v - p.p0[1]) * dy) / denom
					}
					col = eval_gradient_stops(stops, t)
				case .Radial:
					ddx := u - p.p0[0]
					ddy := v - p.p0[1]
					dist := sqrt_abs(ddx * ddx + ddy * ddy)
					rad := p.p1[0]
					if rad <= 1e-6 { rad = 1e-6 }
					col = eval_gradient_stops(stops, dist / rad)
				case .Four_Corner:
					uu := clamp01(u)
					vv := clamp01(v)
					top := lerp_color(p.corners[0], p.corners[1], uu)
					bot := lerp_color(p.corners[3], p.corners[2], uu)
					col = lerp_color(top, bot, vv)
				}
			}
			if p.noise_amount > 0 {
				grain := effect_noise_sw(f32(x) + 0.5, f32(y) + 0.5, p.noise_scale, p.noise_phase) * clamp(p.noise_amount, 0, 1)
				if p.noise_phase != 0 {
					col.a = clamp01(col.a * (1.0 + grain))
				} else {
					col.r = clamp01(col.r + grain)
					col.g = clamp01(col.g + grain)
					col.b = clamp01(col.b + grain)
				}
			}
			paint_straight(target.px, (row_off + int(x)) * 4, col, c.blend, cov * ck)
		}
	}
}

paint_backdrop_blur :: proc(b: ^Backend, target: ^Pixmap, c: ^r.Cmd, p: ^r.Effect_Payload, x0, y0, w, h: f32, clip: ^Clip_Compiled, inv_xf: r.Xform, has_xf: bool, fwd_xf: r.Xform) {
	aliased := c.coverage == .Aliased
	radii := [4]f32{p.radii[0], p.radii[1], p.radii[2], p.radii[3]}
	half := min(w, h) * 0.5
	for i in 0..<4 { radii[i] = clamp(radii[i], 0, half) }
	radius := clamp_blur_radius(p.radius)
	halo := blur_kernel_half(radius)
	sigma := blur_sigma(radius)

	minx, miny, maxx, maxy: f32
	if has_xf {
		p0x, p0y := r.xform_apply(fwd_xf, x0, y0)
		p1x, p1y := r.xform_apply(fwd_xf, x0 + w, y0)
		p2x, p2y := r.xform_apply(fwd_xf, x0, y0 + h)
		p3x, p3y := r.xform_apply(fwd_xf, x0 + w, y0 + h)
		minx = min(min(p0x, p1x), min(p2x, p3x))
		miny = min(min(p0y, p1y), min(p2y, p3y))
		maxx = max(max(p0x, p1x), max(p2x, p3x))
		maxy = max(max(p0y, p1y), max(p2y, p3y))
	} else {
		minx, miny, maxx, maxy = x0, y0, x0 + w, y0 + h
	}
	if minx != minx || miny != miny || maxx != maxx || maxy != maxy { return }

	sx0 := i32(math.floor_f32(minx)) - i32(halo)
	sy0 := i32(math.floor_f32(miny)) - i32(halo)
	sx1 := i32(math.ceil_f32(maxx)) + i32(halo)
	sy1 := i32(math.ceil_f32(maxy)) + i32(halo)
	sx0 = max(sx0, 0); sy0 = max(sy0, 0)
	sx1 = min(sx1, target.w); sy1 = min(sy1, target.h)
	if sx1 <= sx0 || sy1 <= sy0 { return }
	sw := int(sx1 - sx0)
	sh := int(sy1 - sy0)

	snap := make([]f32, sw * sh * 4, b.allocator)
	defer delete(snap, b.allocator)
	for yy in 0..<sh {
		for xx in 0..<sw {
			si := ((int(sy0) + yy) * int(target.w) + (int(sx0) + xx)) * 4
			di := (yy * sw + xx) * 4
			for k in 0..<4 { snap[di + k] = target.px[si + k] }
		}
	}

	// 1D Gaussian weights over [-halo, halo], normalized.
	taps := halo * 2 + 1
	weights := make([]f32, taps, b.allocator)
	defer delete(weights, b.allocator)
	wsum: f32 = 0
	for j in -halo..=halo {
		w := math.exp_f32(-0.5 * (f32(j) / sigma) * (f32(j) / sigma))
		weights[j + halo] = w
		wsum += w
	}
	if wsum > 0 {
		for i in 0..<taps { weights[i] /= wsum }
	}

	hbuf := make([]f32, sw * sh * 4, b.allocator)
	defer delete(hbuf, b.allocator)
	for yy in 0..<sh {
		for xx in 0..<sw {
			ar, ag, ab, aa: f32
			for j in -halo..=halo {
				cx := clamp_i(xx + j, 0, sw - 1)
				wgt := weights[j + halo]
				si := (yy * sw + cx) * 4
				ar += snap[si] * wgt
				ag += snap[si+1] * wgt
				ab += snap[si+2] * wgt
				aa += snap[si+3] * wgt
			}
			di := (yy * sw + xx) * 4
			hbuf[di] = ar; hbuf[di+1] = ag; hbuf[di+2] = ab; hbuf[di+3] = aa
		}
	}

	px0 := i32(math.floor_f32(minx)) - 1
	py0 := i32(math.floor_f32(miny)) - 1
	px1 := i32(math.ceil_f32(maxx)) + 1
	py1 := i32(math.ceil_f32(maxy)) + 1
	px0, py0, px1, py1 = clamp_bounds_scissor(b, target, px0, py0, px1, py1)
	ramp: f32 = has_xf ? 1.5 : 1.0
	ta := p.tint.a
	inv_ta := 1.0 - ta
	for y in py0..<py1 {
		for x in px0..<px1 {
			px := f32(x) + 0.5
			py := f32(y) + 0.5
			if has_xf { px, py = r.xform_apply(inv_xf, px, py) }
			cov := rect_coverage(px, py, x0, y0, w, h, radii, aliased, ramp)
			if cov <= 0 { continue }
			ck := clip_coverage(clip, x, y)
			if ck <= 0 { continue }
			sx := clamp_i(int(x) - int(sx0), 0, sw - 1)
			br, bg, bb, ba: f32
			for j in -halo..=halo {
				sy := clamp_i(int(y) - int(sy0) + j, 0, sh - 1)
				wgt := weights[j + halo]
				si := (sy * sw + sx) * 4
				br += hbuf[si] * wgt
				bg += hbuf[si+1] * wgt
				bb += hbuf[si+2] * wgt
				ba += hbuf[si+3] * wgt
			}
			// tint (straight) Over blurred backdrop (premultiplied)
			sr := p.tint.r * ta + br * inv_ta
			sg := p.tint.g * ta + bg * inv_ta
			sb := p.tint.b * ta + bb * inv_ta
			sa := ta + ba * inv_ta
			if p.noise_amount > 0 {
				grain := effect_noise_sw(f32(x) + 0.5, f32(y) + 0.5, p.noise_scale, p.noise_phase) * clamp(p.noise_amount, 0, 1)
				sr = clamp01(sr + grain)
				sg = clamp01(sg + grain)
				sb = clamp01(sb + grain)
			}
			di := (int(y) * int(target.w) + int(x)) * 4
			paint_span(target.px, di, sr, sg, sb, sa, c.blend, cov * ck)
		}
	}
}

@(private = "file")
effect_noise_sw :: proc(px, py, scale, phase: f32) -> f32 {
	s := max(scale, f32(1.0))
	cx := math.floor_f32(px / s)
	cy := math.floor_f32(py / s)
	qx := cx * 0.1031 - math.floor_f32(cx * 0.1031)
	qy := cy * 0.1030 - math.floor_f32(cy * 0.1030)
	d := qx * (qy + 33.33) + qy * (qx + 33.33)
	t1 := (qx + qy) * d
	h1 := t1 - math.floor_f32(t1)
	t2 := (qx * 1.37 + qy * 0.73 + 0.41) * (d + 19.19)
	h2 := t2 - math.floor_f32(t2)
	nv := phase != 0 ? 0.5 + 0.5 * math.sin_f32(h1 * 6.2831853 + phase * (3.0 + h2 * 4.0)) : h1
	return nv * 2.0 - 1.0
}

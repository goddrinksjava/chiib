package software

// Semantic clip compilation (§8): ClipEntry -> per-record mask.
// Rect clips are exact span intersection (bounds only, zero alloc).
// RRect and Path clips compile to bounds-sized A8 submasks (the CPU
// clip killer guardrail: never full-screen masks). Records consume
// the mask by multiplying coverage; a compiled mask is cached per
// (list generation, clip index) — indices are stable within a
// CmdList, and the backend is synchronous per frame.
//
// ClipEntry.gen is the walk-assigned generation; two frame slots
// could reuse an index with different content, so the cache keys on
// (gen, idx) and is flushed when the CmdList identity changes.

import "core:math"
import r "chiib:render"

Clip_Compiled :: struct {
	kind:   r.Clip_Kind,
	rect:   [4]f32, // effective bounds (mask space)
	radii:  [4]f32, // corner radii (RRect kind)
	mask:   []u8, // A8 submasks rows over rect (nil for Rect kind)
	mw, mh: i32,
	idx:    i32,
	gen:    u32,
}

clip_compile :: proc(b: ^Backend, cl: ^r.CmdList, idx: i32) -> ^Clip_Compiled {
	if idx < 0 || int(idx) >= len(cl.clips) {
		b.clip_miss += 1
		return nil
	}
	e := &cl.clips[idx]
	// per-render cache (flushed at render entry — see software.odin)
	for i in 0 ..< len(b.clip_cache) {
		cc := &b.clip_cache[i]
		if cc.idx == idx && cc.gen == e.gen {
			return cc
		}
	}
	cc := Clip_Compiled {
		kind  = e.kind,
		rect  = e.rect,
		radii = e.radii,
		idx   = idx,
		gen   = e.gen,
	}
	switch e.kind {
	case .Rect:
	// bounds only; mask applied as span intersection
	case .RRect:
		if e.rect[2] > 4096 || e.rect[3] > 4096 || e.rect[2] < 0 || e.rect[3] < 0 {
			b.errors += 1
			cc.kind = .Rect
		} else {
			cc.mw = i32(max(int(e.rect[2] + 0.5), 0))
			cc.mh = i32(max(int(e.rect[3] + 0.5), 0))
			if cc.mw > 0 && cc.mh > 0 {
				cc.mask = make([]u8, cc.mw * cc.mh, b.allocator)
				compile_rrect_mask(&cc, e)
			}
		}
	case .Path:
		if e.rect[2] > 4096 || e.rect[3] > 4096 || e.rect[2] < 0 || e.rect[3] < 0 {
			b.errors += 1
			cc.kind = .Rect
		} else {
			cc.mw = i32(max(int(e.rect[2] + 0.5), 0))
			cc.mh = i32(max(int(e.rect[3] + 0.5), 0))
			if cc.mw > 0 && cc.mh > 0 {
				cc.mask = make([]u8, cc.mw * cc.mh, b.allocator)
				if e.path_off < 0 || e.path_cnt < 0 || int(e.path_off) + int(e.path_cnt) > len(cl.path_pts) {
					b.errors += 1
				} else {
					pts := cl.path_pts[int(e.path_off):int(e.path_off) + int(e.path_cnt)]
					compile_path_mask(b, &cc, pts)
				}
			}
		}
	}
	append(&b.clip_cache, cc)
	return &b.clip_cache[len(b.clip_cache) - 1]
}

// clip_coverage returns the mask multiplier for pixel (x, y) in
// target space. Rect clips are exact bounds tests; compiled masks
// sample the submask (nearest texel of the A8 plane — mask texels
// are per-pixel coverage already).
clip_coverage :: proc(cc: ^Clip_Compiled, x, y: i32) -> f32 {
	if cc == nil {return 1.0}
	fx, fy := f32(x) + 0.5, f32(y) + 0.5
	rx, ry, rw, rh := cc.rect[0], cc.rect[1], cc.rect[2], cc.rect[3]
	if fx < rx || fy < ry || fx >= rx + rw || fy >= ry + rh {return 0}
	if cc.kind == .Rect {return 1.0}
	mx := int(fx - rx)
	my := int(fy - ry)
	if mx < 0 || my < 0 || mx >= int(cc.mw) || my >= int(cc.mh) {return 0}
	return f32(cc.mask[my * int(cc.mw) + mx]) / 255.0
}

// compile_rrect_mask evaluates rounded-rect SDF coverage per pixel,
// filling the strictly interior rectangle with 255 directly.
compile_rrect_mask :: proc(cc: ^Clip_Compiled, e: ^r.ClipEntry) {
	x0, y0, w, h := e.rect[0], e.rect[1], e.rect[2], e.rect[3]
	cx := x0 + w * 0.5
	cy := y0 + h * 0.5
	hw := w * 0.5
	hh := h * 0.5
	max_r := max(max(e.radii[0], e.radii[1]), max(e.radii[2], e.radii[3]))
	inset := int(max_r + 2.0)
	mw := int(cc.mw)
	mh := int(cc.mh)
	ix0 := min(inset, mw)
	ix1 := max(mw - inset, ix0)
	iy0 := min(inset, mh)
	iy1 := max(mh - inset, iy0)
	for y in 0 ..< mh {
		row := y * mw
		py := y0 + f32(y) + 0.5
		if y >= iy0 && y < iy1 && ix1 > ix0 {
			for x in 0 ..< ix0 {
				px := x0 + f32(x) + 0.5
				rad := corner_radius(e, px < cx, py < cy)
				cov := clamp01(0.5 - rrect_sdf(px, py, cx, cy, hw, hh, rad))
				cc.mask[row + x] = u8(cov * 255.0 + 0.5)
			}
			for x in ix0 ..< ix1 {
				cc.mask[row + x] = 255
			}
			for x in ix1 ..< mw {
				px := x0 + f32(x) + 0.5
				rad := corner_radius(e, px < cx, py < cy)
				cov := clamp01(0.5 - rrect_sdf(px, py, cx, cy, hw, hh, rad))
				cc.mask[row + x] = u8(cov * 255.0 + 0.5)
			}
		} else {
			for x in 0 ..< mw {
				px := x0 + f32(x) + 0.5
				rad := corner_radius(e, px < cx, py < cy)
				cov := clamp01(0.5 - rrect_sdf(px, py, cx, cy, hw, hh, rad))
				cc.mask[row + x] = u8(cov * 255.0 + 0.5)
			}
		}
	}
}

corner_radius :: proc(e: ^r.ClipEntry, left, top: bool) -> f32 {
	// radii order in wire: tl, tr, br, bl
	if top && left {return e.radii[0]}
	if top {return e.radii[1]}
	if left {return e.radii[3]}
	return e.radii[2]
}

corner_radius_at :: proc(px, py, cx, cy: f32, radii: [4]f32) -> f32 {
	if py < cy {
		if px < cx { return radii[0] }
		return radii[1]
	}
	if px < cx { return radii[3] }
	return radii[2]
}

rrect_sdf_corners :: proc(px, py, cx, cy, hw, hh: f32, radii: [4]f32) -> f32 {
	rad := corner_radius_at(px, py, cx, cy, radii)
	return rrect_sdf(px, py, cx, cy, hw, hh, rad)
}

// rrect_sdf: signed distance to a rounded rectangle centered (cx,cy)
// with half-extents (hw,hh) and corner radius rad (negative inside).
rrect_sdf :: proc(px, py, cx, cy, hw, hh, rad: f32) -> f32 {
	qx := abs(px - cx) - (hw - rad)
	qy := abs(py - cy) - (hh - rad)
	ax := max(qx, 0)
	ay := max(qy, 0)
	outside := sqrtf(ax * ax + ay * ay)
	inside := min(max(qx, qy), 0)
	return outside + inside - rad
}

sqrtf :: proc(v: f32) -> f32 {
	return v > 0 ? math.sqrt(v) : 0
}

// compile_path_mask scan-converts the clip polygon into the A8 mask
// (bounds-relative via scan_fill with the entry rect as bounds).
compile_path_mask :: proc(b: ^Backend, cc: ^Clip_Compiled, pts: []r.Vec2_Like) {
	if cc.mw <= 0 || cc.mh <= 0 {return}
	cov := make([]u16, int(cc.mw) * int(cc.mh), b.allocator)
	defer delete(cov, b.allocator)
	scan_fill(b, cov, cc.mw, cc.mh, cc.rect, pts, .Even_Odd, false)
	for i in 0 ..< len(cov) {
		v := cov[i]
		if v > 64 {v = 64}
		cc.mask[i] = u8(u32(v) * 255 / 64)
	}
}

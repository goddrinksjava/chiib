package render

import "core:math"

// Spatial hash grid for cached rendering (whole-frame hash skip +
// partial dirty-rect redraw + swapchain buffer_age history union).
//
// Backend-agnostic: consumed by both Vulkan (persistent scene image +
// partial renderArea + VK_KHR_incremental_present) and Software
// (partial clear + scissor-clipped rasterization).

DIRTY_CELL_SIZE      :: i32(64)
DIRTY_MAX_RECTS      :: 4
DIRTY_FULL_THRESHOLD :: f32(0.55)
DIRTY_HISTORY_CAP    :: 6

Dirty_Rect :: struct {
	x, y, w, h: i32,
}

Dirty_Outcome :: enum u8 {
	Skip,
	Partial,
	Full,
}

// Optional callback returning the current content epoch for a texture
// or GPU canvas handle so in-place mutations invalidate overlapping
// cells even when the CmdList itself is unchanged.
Dirty_Resolve_Epoch :: #type proc(tex_idx, tex_gen: u32, user: rawptr) -> u64

Dirty_Frame_Record :: struct {
	frame_seq: u64,
	full:      bool,
	rects:     [DIRTY_MAX_RECTS]Dirty_Rect,
	rect_cnt:  int,
}

Dirty_Blur_Entry :: struct {
	// Cell ranges (inclusive) for the blur's painted area and its
	// expanded backdrop-sampling area.
	cx0, cy0, cx1, cy1:     i32,
	sx0, sy0, sx1, sy1:     i32,
}

Dirty_Grid :: struct {
	w, h:       i32,
	cols, rows: i32,
	cells_cur:  [dynamic]u64,
	cells_prev: [dynamic]u64,
	dirty_mask: [dynamic]bool,
	blurs:      [dynamic]Dirty_Blur_Entry,
	valid:      bool,
	frame_seq:  u64,
	history:    [DIRTY_HISTORY_CAP]Dirty_Frame_Record,
}

dirty_grid_deinit :: proc(g: ^Dirty_Grid) {
	delete(g.cells_cur)
	delete(g.cells_prev)
	delete(g.dirty_mask)
	delete(g.blurs)
	g^ = {}
}

// dirty_grid_invalidate forces the next evaluation to return .Full
// and clears swapchain history (call on resize, swapchain recreate,
// or explicit invalidation).
dirty_grid_invalidate :: proc(g: ^Dirty_Grid) {
	g.valid = false
	for i in 0 ..< DIRTY_HISTORY_CAP {
		g.history[i] = {}
	}
}

// 64-bit mixing helpers (splitmix64 / FNV-style avalanche).
@(private="file")
mix64 :: proc "contextless" (h, v: u64) -> u64 {
	x := h ~ (v + 0x9E3779B97F4A7C15 + (h << 6) + (h >> 2))
	x = (x ~ (x >> 30)) * 0xBF58476D1CE4E5B9
	x = (x ~ (x >> 27)) * 0x94D049BB133111EB
	return x ~ (x >> 31)
}

@(private="file")
hash_u32 :: proc "contextless" (h: u64, v: u32) -> u64 {
	return mix64(h, u64(v))
}

@(private="file")
hash_i32 :: proc "contextless" (h: u64, v: i32) -> u64 {
	return mix64(h, u64(u32(v)))
}

@(private="file")
hash_f32 :: proc "contextless" (h: u64, v: f32) -> u64 {
	// Normalize -0.0 to +0.0 so bit-patterns match numerically equal zeroes.
	n := f32(0) if v == 0 else v
	return mix64(h, u64(transmute(u32)n))
}

@(private="file")
hash_color :: proc "contextless" (h: u64, c: Color) -> u64 {
	h := h
	h = hash_f32(h, c.r)
	h = hash_f32(h, c.g)
	h = hash_f32(h, c.b)
	h = hash_f32(h, c.a)
	return h
}

@(private="file")
hash_rect4 :: proc "contextless" (h: u64, r: [4]f32) -> u64 {
	h := h
	h = hash_f32(h, r[0])
	h = hash_f32(h, r[1])
	h = hash_f32(h, r[2])
	h = hash_f32(h, r[3])
	return h
}

// color_hash returns a stable 64-bit hash for a Color (e.g. clear color).
color_hash :: proc "contextless" (c: Color) -> u64 {
	return hash_color(0xCBF29CE484222325, c)
}

// cmd_bounds computes a conservative screen-space AABB [x0, y0, x1, y1]
// in physical pixels for command `c`, clamped to [0..w, 0..h]. Returns
// ok = false when the clipped footprint is empty.
cmd_bounds :: proc(cl: ^CmdList, c: ^Cmd, w, h: i32) -> (aabb: [4]f32, ok: bool) {
	if w <= 0 || h <= 0 {
		return {}, false
	}

	x0 := c.rect[0]
	y0 := c.rect[1]
	x1 := c.rect[0] + c.rect[2]
	y1 := c.rect[1] + c.rect[3]

	// Ensure min <= max even for degenerate negative dimensions.
	if x1 < x0 { x0, x1 = x1, x0 }
	if y1 < y0 { y0, y1 = y1, y0 }

	#partial switch c.tag {
	case .Rect:
		if c.payload >= 0 && int(c.payload) < len(cl.rects) {
			p := cl.rects[c.payload]
			if p.border.a > 0 && p.border_w > 0 {
				pad := math.ceil(p.border_w) + 1
				x0 -= pad
				y0 -= pad
				x1 += pad
				y1 += pad
			}
			if p.shadow.a > 0 {
				// Gaussian shadow extends ~3*sigma + offset.
				blur_pad := math.ceil(math.abs(p.shadow_blur) * 3.0) + 2
				sx0 := c.rect[0] + p.shadow_dx - blur_pad
				sy0 := c.rect[1] + p.shadow_dy - blur_pad
				sx1 := c.rect[0] + c.rect[2] + p.shadow_dx + blur_pad
				sy1 := c.rect[1] + c.rect[3] + p.shadow_dy + blur_pad
				if sx0 < x0 { x0 = sx0 }
				if sy0 < y0 { y0 = sy0 }
				if sx1 > x1 { x1 = sx1 }
				if sy1 > y1 { y1 = sy1 }
			}
		}
		// 1px AA margin.
		x0 -= 1; y0 -= 1; x1 += 1; y1 += 1

	case .Text:
		// Glyphs carry absolute pen-placed coordinates in `gi.offset`
		// (see vulkan weld.odin / software paint.odin).
		if c.payload >= 0 && int(c.payload) < len(cl.runs) {
			run := cl.runs[c.payload]
			if run.inst_cnt > 0 && run.inst_off >= 0 &&
				int(run.inst_off + run.inst_cnt) <= len(cl.glyphs) {
				for gi in cl.glyphs[run.inst_off : run.inst_off + run.inst_cnt] {
					if gi.atlas[2] <= 0 || gi.atlas[3] <= 0 {
						continue
					}
					gx0 := gi.offset[0] - 1
					gy0 := gi.offset[1] - 1
					gx1 := gx0 + f32(gi.atlas[2]) + 2
					gy1 := gy0 + f32(gi.atlas[3]) + 2
					if gx0 < x0 { x0 = gx0 }
					if gy0 < y0 { y0 = gy0 }
					if gx1 > x1 { x1 = gx1 }
					if gy1 > y1 { y1 = gy1 }
				}
			}
		}
		x0 -= 1; y0 -= 1; x1 += 1; y1 += 1

	case .Path:
		if c.payload >= 0 && int(c.payload) < len(cl.paths) {
			p := cl.paths[c.payload]
			if p.pts_cnt > 0 && p.pts_off >= 0 &&
				int(p.pts_off + p.pts_cnt) <= len(cl.path_pts) {
				pts := cl.path_pts[p.pts_off : p.pts_off + p.pts_cnt]
				ox := c.rect[0]
				oy := c.rect[1]
				for pt in pts {
					px := pt.x + ox
					py := pt.y + oy
					if px < x0 { x0 = px }
					if py < y0 { y0 = py }
					if px > x1 { x1 = px }
					if py > y1 { y1 = py }
				}
			}
			pad := f32(2)
			if p.stroke.a > 0 && p.stroke_width > 0 {
				pad = math.ceil(p.stroke_width * 0.5) + 2
			}
			x0 -= pad; y0 -= pad; x1 += pad; y1 += pad
		}

	case .Effect:
		x0 -= 1; y0 -= 1; x1 += 1; y1 += 1

	case .Image, .Custom:
		x0 -= 1; y0 -= 1; x1 += 1; y1 += 1
	}

	// Transform all 4 corners if the command carries a paint transform.
	if xf_idx := cmd_xform_idx(c); xf_idx >= 0 && int(xf_idx) < len(cl.xforms) {
		xf := cl.xforms[xf_idx]
		tx0, ty0 := xform_apply(xf, x0, y0)
		tx1, ty1 := xform_apply(xf, x1, y0)
		tx2, ty2 := xform_apply(xf, x0, y1)
		tx3, ty3 := xform_apply(xf, x1, y1)
		x0 = min(min(tx0, tx1), min(tx2, tx3))
		y0 = min(min(ty0, ty1), min(ty2, ty3))
		x1 = max(max(tx0, tx1), max(tx2, tx3))
		y1 = max(max(ty0, ty1), max(ty2, ty3))
	}

	// Intersect with clip entry rect (if any).
	if c.clip_idx >= 0 && int(c.clip_idx) < len(cl.clips) {
		cr := cl.clips[c.clip_idx].rect
		cx0 := cr[0]
		cy0 := cr[1]
		cx1 := cr[0] + cr[2]
		cy1 := cr[1] + cr[3]
		if cx0 > x0 { x0 = cx0 }
		if cy0 > y0 { y0 = cy0 }
		if cx1 < x1 { x1 = cx1 }
		if cy1 < y1 { y1 = cy1 }
	}

	// Clamp to viewport.
	if x0 < 0 { x0 = 0 }
	if y0 < 0 { y0 = 0 }
	if x1 > f32(w) { x1 = f32(w) }
	if y1 > f32(h) { y1 = f32(h) }

	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return {x0, y0, x1, y1}, true
}

// cmd_intersects_rect returns true when conservative AABB [x0, y0, x1, y1]
// overlaps `dr`.
cmd_intersects_rect :: proc "contextless" (aabb: [4]f32, dr: Dirty_Rect) -> bool {
	if dr.w <= 0 || dr.h <= 0 {
		return false
	}
	return aabb[2] > f32(dr.x) &&
		aabb[0] < f32(dr.x + dr.w) &&
		aabb[3] > f32(dr.y) &&
		aabb[1] < f32(dr.y + dr.h)
}

@(private="file")
hash_cmd :: proc(
	cl: ^CmdList,
	c: ^Cmd,
	atlas_epoch: u64,
	resolve_epoch: Dirty_Resolve_Epoch,
	resolve_user: rawptr,
) -> u64 {
	h: u64 = 0xCBF29CE484222325
	h = hash_u32(h, u32(c.tag) | (u32(c.blend) << 8) | (u32(c.coverage) << 16))
	h = hash_u32(h, u32(c.layer))
	h = hash_rect4(h, c.rect)

	// Effective clip (skip monotonic `gen`; hash semantic fields only).
	if c.clip_idx >= 0 && int(c.clip_idx) < len(cl.clips) {
		ce := cl.clips[c.clip_idx]
		h = hash_u32(h, u32(ce.kind) | 0x100)
		h = hash_rect4(h, ce.rect)
		if ce.kind == .RRect {
			h = hash_rect4(h, ce.radii)
		} else if ce.kind == .Path && ce.path_cnt > 0 && ce.path_off >= 0 &&
			int(ce.path_off + ce.path_cnt) <= len(cl.path_pts) {
			h = hash_i32(h, ce.path_cnt)
			for pt in cl.path_pts[ce.path_off : ce.path_off + ce.path_cnt] {
				h = hash_f32(h, pt.x)
				h = hash_f32(h, pt.y)
			}
		}
	} else {
		h = hash_u32(h, 0)
	}

	// Effective paint transform.
	if xf_idx := cmd_xform_idx(c); xf_idx >= 0 && int(xf_idx) < len(cl.xforms) {
		xf := cl.xforms[xf_idx]
		h = hash_u32(h, 1)
		h = hash_f32(h, xf.a)
		h = hash_f32(h, xf.b)
		h = hash_f32(h, xf.c)
		h = hash_f32(h, xf.d)
		h = hash_f32(h, xf.tx)
		h = hash_f32(h, xf.ty)
	} else {
		h = hash_u32(h, 0)
	}

	// Side-table payload by tag (never hashing unstable pool offsets).
	switch c.tag {
	case .Rect:
		if c.payload >= 0 && int(c.payload) < len(cl.rects) {
			p := cl.rects[c.payload]
			h = hash_color(h, p.fill)
			h = hash_f32(h, p.radius_tl)
			h = hash_f32(h, p.radius_tr)
			h = hash_f32(h, p.radius_br)
			h = hash_f32(h, p.radius_bl)
			h = hash_f32(h, p.border_w)
			h = hash_color(h, p.border)
			h = hash_f32(h, p.shadow_dx)
			h = hash_f32(h, p.shadow_dy)
			h = hash_f32(h, p.shadow_blur)
			h = hash_color(h, p.shadow)
		}

	case .Text:
		if c.payload >= 0 && int(c.payload) < len(cl.runs) {
			run := cl.runs[c.payload]
			h = mix64(h, atlas_epoch)
			h = hash_i32(h, run.inst_cnt)
			h = hash_f32(h, run.size_px)
			h = hash_f32(h, run.baseline)
			h = hash_f32(h, run.line_h)
			h = hash_color(h, run.color)
			if run.inst_cnt > 0 && run.inst_off >= 0 &&
				int(run.inst_off + run.inst_cnt) <= len(cl.glyphs) {
				for gi in cl.glyphs[run.inst_off : run.inst_off + run.inst_cnt] {
					h = hash_u32(h, gi.glyph_index)
					h = hash_u32(h, gi.face)
					h = hash_i32(h, gi.atlas[0])
					h = hash_i32(h, gi.atlas[1])
					h = hash_i32(h, gi.atlas[2])
					h = hash_i32(h, gi.atlas[3])
					h = hash_f32(h, gi.advance)
					h = hash_f32(h, gi.offset[0])
					h = hash_f32(h, gi.offset[1])
					h = hash_u32(h, gi.cluster)
					h = hash_u32(h, u32(gi.is_color))
				}
			}
		}

	case .Image:
		if c.payload >= 0 && int(c.payload) < len(cl.images) {
			p := cl.images[c.payload]
			h = hash_u32(h, p.tex_idx)
			h = hash_u32(h, p.tex_gen)
			if resolve_epoch != nil {
				h = mix64(h, resolve_epoch(p.tex_idx, p.tex_gen, resolve_user))
			}
			h = hash_rect4(h, p.src)
			h = hash_color(h, p.tint)
			h = hash_u32(h, u32(p.filter) | (u32(p.address) << 8))
		}

	case .Path:
		if c.payload >= 0 && int(c.payload) < len(cl.paths) {
			p := cl.paths[c.payload]
			h = hash_i32(h, p.pts_cnt)
			h = hash_color(h, p.fill)
			h = hash_color(h, p.stroke)
			h = hash_f32(h, p.stroke_width)
			h = hash_u32(h, u32(p.cap) | (u32(p.join) << 8) | (u32(p.rule) << 16) | (u32(p.closed) << 24))
			if p.pts_cnt > 0 && p.pts_off >= 0 &&
				int(p.pts_off + p.pts_cnt) <= len(cl.path_pts) {
				for pt in cl.path_pts[p.pts_off : p.pts_off + p.pts_cnt] {
					h = hash_f32(h, pt.x)
					h = hash_f32(h, pt.y)
				}
			}
		}

	case .Effect:
		if c.payload >= 0 && int(c.payload) < len(cl.effects) {
			p := cl.effects[c.payload]
			h = hash_u32(h, u32(p.kind) | (u32(p.grad_kind) << 8))
			h = hash_rect4(h, p.radii)
			h = hash_f32(h, p.radius)
			h = hash_f32(h, p.p0[0])
			h = hash_f32(h, p.p0[1])
			h = hash_f32(h, p.p1[0])
			h = hash_f32(h, p.p1[1])
			h = hash_color(h, p.tint)
			for ci in 0 ..< 4 {
				h = hash_color(h, p.corners[ci])
			}
			h = hash_i32(h, p.stop_cnt)
			if p.stop_cnt > 0 && p.stop_off >= 0 &&
				int(p.stop_off + p.stop_cnt) <= len(cl.grad_stops) {
				for st in cl.grad_stops[p.stop_off : p.stop_off + p.stop_cnt] {
					h = hash_f32(h, st.offset)
					h = hash_color(h, st.color)
				}
			}
		}

	case .Custom:
		if c.payload >= 0 && int(c.payload) < len(cl.customs) {
			p := cl.customs[c.payload]
			h = hash_u32(h, p.shader_id)
			h = hash_i32(h, p.data_len)
			h = hash_u32(h, p.flags)
			if p.data_len > 0 && p.data_off >= 0 &&
				int(p.data_off + p.data_len) <= len(cl.custom_data) {
				blob := cl.custom_data[p.data_off : p.data_off + p.data_len]
				i := 0
				for i + 8 <= len(blob) {
					w := u64(blob[i]) |
						(u64(blob[i + 1]) << 8) |
						(u64(blob[i + 2]) << 16) |
						(u64(blob[i + 3]) << 24) |
						(u64(blob[i + 4]) << 32) |
						(u64(blob[i + 5]) << 40) |
						(u64(blob[i + 6]) << 48) |
						(u64(blob[i + 7]) << 56)
					h = mix64(h, w)
					i += 8
				}
				for i < len(blob) {
					h = hash_u32(h, u32(blob[i]))
					i += 1
				}
			}
		}
	}

	return h
}

// hash_subsurfaces hashes all subsurface placements so frames with
// moving/changing subsurfaces never falsely return .Skip.
@(private="file")
hash_subsurfaces :: proc(cl: ^CmdList) -> u64 {
	h: u64 = 0x517CC1B727220A95
	h = hash_u32(h, u32(len(cl.subsurfaces)))
	for s in cl.subsurfaces {
		h = hash_u32(h, u32(s.id))
		h = hash_u32(h, u32(s.layer) | (u32(s.visible) << 8) | (u32(s.has_non_aligned) << 16))
		h = hash_i32(h, s.z_order)
		h = hash_rect4(h, s.content_rect)
		h = hash_rect4(h, s.clip_rect)
		h = hash_rect4(h, s.radii)
	}
	return h
}

// merge_dirty_mask greedily merges dirty cells into at most
// DIRTY_MAX_RECTS disjoint cell-aligned pixel rects clamped to [w, h].
// Returns ok = false when more than DIRTY_MAX_RECTS rects are needed.
@(private="file")
merge_dirty_mask :: proc(
	mask: []bool,
	cols, rows, w, h: i32,
) -> (rects: [DIRTY_MAX_RECTS]Dirty_Rect, rect_cnt: int, ok: bool) {
	// Consume mask in-place as cells are covered by emitted rects.
	for cy in 0 ..< rows {
		for cx in 0 ..< cols {
			if !mask[cy * cols + cx] {
				continue
			}
			// Extend horizontally as far as contiguous dirty cells go.
			x1 := cx + 1
			for x1 < cols && mask[cy * cols + x1] {
				x1 += 1
			}
			// Extend vertically while every cell in [cx..x1) is dirty.
			y1 := cy + 1
			for y1 < rows {
				row_ok := true
				for rx in cx ..< x1 {
					if !mask[y1 * cols + rx] {
						row_ok = false
						break
					}
				}
				if !row_ok {
					break
				}
				y1 += 1
			}
			// Clear consumed cells.
			for ry in cy ..< y1 {
				for rx in cx ..< x1 {
					mask[ry * cols + rx] = false
				}
			}
			if rect_cnt >= DIRTY_MAX_RECTS {
				return {}, 0, false
			}
			px0 := cx * DIRTY_CELL_SIZE
			py0 := cy * DIRTY_CELL_SIZE
			px1 := min(x1 * DIRTY_CELL_SIZE, w)
			py1 := min(y1 * DIRTY_CELL_SIZE, h)
			rects[rect_cnt] = {x = px0, y = py0, w = px1 - px0, h = py1 - py0}
			rect_cnt += 1
		}
	}
	return rects, rect_cnt, true
}

// dirty_grid_evaluate hashes `cl` into `g.cells_cur` and compares
// against `g.cells_prev` to decide Skip / Partial / Full.
// Does NOT commit `g.cells_cur` into `g.cells_prev`; call
// `dirty_grid_commit` only after the frame actually succeeds.
dirty_grid_evaluate :: proc(
	g: ^Dirty_Grid,
	cl: ^CmdList,
	w, h: i32,
	clear_color_hash: u64,
	atlas_epoch: u64,
	resolve_epoch: Dirty_Resolve_Epoch = nil,
	resolve_user: rawptr = nil,
) -> (outcome: Dirty_Outcome, rects: [DIRTY_MAX_RECTS]Dirty_Rect, rect_cnt: int) {
	if w <= 0 || h <= 0 {
		return .Skip, {}, 0
	}

	cols := (w + DIRTY_CELL_SIZE - 1) / DIRTY_CELL_SIZE
	rows := (h + DIRTY_CELL_SIZE - 1) / DIRTY_CELL_SIZE
	total := int(cols * rows)

	if w != g.w || h != g.h || len(g.cells_cur) != total {
		g.w = w
		g.h = h
		g.cols = cols
		g.rows = rows
		resize(&g.cells_cur, total)
		resize(&g.cells_prev, total)
		resize(&g.dirty_mask, total)
		dirty_grid_invalidate(g)
	}

	seed := mix64(clear_color_hash, (u64(u32(w)) << 32) | u64(u32(h)))
	if len(cl.subsurfaces) > 0 {
		seed = mix64(seed, hash_subsurfaces(cl))
	}
	for i in 0 ..< total {
		g.cells_cur[i] = seed
	}
	clear(&g.blurs)

	// Conservative full-frame bailout on changes when custom shaders or
	// subsurfaces are present (still populates cells_cur so identical
	// frames return .Skip).
	force_full_on_diff := len(cl.subsurfaces) > 0

	for i in 0 ..< len(cl.cmds) {
		c := &cl.cmds[i]
		if c.tag == .Custom {
			force_full_on_diff = true
		}

		aabb, ok := cmd_bounds(cl, c, w, h)
		if !ok {
			continue
		}

		ch := hash_cmd(cl, c, atlas_epoch, resolve_epoch, resolve_user)

		cx0 := clamp(i32(math.floor(aabb[0])) / DIRTY_CELL_SIZE, 0, cols - 1)
		cy0 := clamp(i32(math.floor(aabb[1])) / DIRTY_CELL_SIZE, 0, rows - 1)
		cx1 := clamp(i32(math.ceil(aabb[2]) - 1) / DIRTY_CELL_SIZE, 0, cols - 1)
		cy1 := clamp(i32(math.ceil(aabb[3]) - 1) / DIRTY_CELL_SIZE, 0, rows - 1)

		for cy in cy0 ..= cy1 {
			row_off := int(cy * cols)
			for cx in cx0 ..= cx1 {
				g.cells_cur[row_off + int(cx)] = mix64(g.cells_cur[row_off + int(cx)], ch)
			}
		}

		// Record Backdrop_Blur regions so changes underneath within
		// blur halo (~2.5 * radius) propagate to the blur's painted cells.
		if c.tag == .Effect && c.payload >= 0 && int(c.payload) < len(cl.effects) {
			ep := cl.effects[c.payload]
			if ep.kind == .Backdrop_Blur {
				pad := math.ceil(max(ep.radius, 0) * 2.5) + 1
				sx0_px := max(aabb[0] - pad, 0)
				sy0_px := max(aabb[1] - pad, 0)
				sx1_px := min(aabb[2] + pad, f32(w))
				sy1_px := min(aabb[3] + pad, f32(h))
				append(&g.blurs, Dirty_Blur_Entry{
					cx0 = cx0, cy0 = cy0, cx1 = cx1, cy1 = cy1,
					sx0 = clamp(i32(math.floor(sx0_px)) / DIRTY_CELL_SIZE, 0, cols - 1),
					sy0 = clamp(i32(math.floor(sy0_px)) / DIRTY_CELL_SIZE, 0, rows - 1),
					sx1 = clamp(i32(math.ceil(sx1_px) - 1) / DIRTY_CELL_SIZE, 0, cols - 1),
					sy1 = clamp(i32(math.ceil(sy1_px) - 1) / DIRTY_CELL_SIZE, 0, rows - 1),
				})
			}
		}
	}

	if !g.valid {
		rects[0] = {0, 0, w, h}
		return .Full, rects, 1
	}

	dirty_count := 0
	for i in 0 ..< total {
		d := g.cells_cur[i] != g.cells_prev[i]
		g.dirty_mask[i] = d
		if d {
			dirty_count += 1
		}
	}

	if dirty_count == 0 {
		return .Skip, {}, 0
	}

	if force_full_on_diff {
		rects[0] = {0, 0, w, h}
		return .Full, rects, 1
	}

	// Propagate dirty cells into any overlapping Backdrop_Blur whose
	// sampling footprint intersects a dirty cell (fixed-point, bounded).
	if len(g.blurs) > 0 {
		for _ in 0 ..< 4 {
			changed := false
			for b in g.blurs {
				src_dirty := false
				outer: for cy in b.sy0 ..= b.sy1 {
					row_off := int(cy * cols)
					for cx in b.sx0 ..= b.sx1 {
						if g.dirty_mask[row_off + int(cx)] {
							src_dirty = true
							break outer
						}
					}
				}
				if !src_dirty {
					continue
				}
				for cy in b.cy0 ..= b.cy1 {
					row_off := int(cy * cols)
					for cx in b.cx0 ..= b.cx1 {
						idx := row_off + int(cx)
						if !g.dirty_mask[idx] {
							g.dirty_mask[idx] = true
							dirty_count += 1
							changed = true
						}
					}
				}
			}
			if !changed {
				break
			}
		}
	}

	if f32(dirty_count) / f32(total) > DIRTY_FULL_THRESHOLD {
		rects[0] = {0, 0, w, h}
		return .Full, rects, 1
	}

	merged, cnt, ok := merge_dirty_mask(g.dirty_mask[:total], cols, rows, w, h)
	if !ok || cnt == 0 {
		rects[0] = {0, 0, w, h}
		return .Full, rects, 1
	}

	return .Partial, merged, cnt
}

// dirty_grid_commit promotes `cells_cur` into `cells_prev` and appends
// the committed frame's dirty rects to the ring history. Call only
// after a frame has been presented / rasterized successfully.
dirty_grid_commit :: proc(g: ^Dirty_Grid, outcome: Dirty_Outcome, rects: []Dirty_Rect) {
	if outcome == .Skip {
		return
	}
	g.cells_cur, g.cells_prev = g.cells_prev, g.cells_cur
	g.valid = true
	g.frame_seq += 1

	slot := &g.history[g.frame_seq % DIRTY_HISTORY_CAP]
	slot.frame_seq = g.frame_seq
	slot.full = (outcome == .Full)
	slot.rect_cnt = 0
	if !slot.full {
		n := min(len(rects), DIRTY_MAX_RECTS)
		for i in 0 ..< n {
			slot.rects[i] = rects[i]
		}
		slot.rect_cnt = n
	}
}

// dirty_grid_union_since computes the union of dirty rects from
// (last_seen_seq, g.frame_seq] plus the current frame's pending rects
// for a swapchain image last presented at `last_seen_seq`.
// Returns full = true when the image has never been presented, fell
// behind the history window, crossed a .Full frame, or the union
// exceeds DIRTY_FULL_THRESHOLD / DIRTY_MAX_RECTS.
dirty_grid_union_since :: proc(
	g: ^Dirty_Grid,
	last_seen_seq: u64,
	pending_outcome: Dirty_Outcome,
	pending_rects: []Dirty_Rect,
) -> (full: bool, rects: [DIRTY_MAX_RECTS]Dirty_Rect, rect_cnt: int) {
	if !g.valid || last_seen_seq == 0 || pending_outcome == .Full {
		rects[0] = {0, 0, g.w, g.h}
		return true, rects, 1
	}
	if last_seen_seq > g.frame_seq {
		rects[0] = {0, 0, g.w, g.h}
		return true, rects, 1
	}
	age := g.frame_seq - last_seen_seq
	if age >= DIRTY_HISTORY_CAP {
		rects[0] = {0, 0, g.w, g.h}
		return true, rects, 1
	}

	cols := g.cols
	rows := g.rows
	total := int(cols * rows)
	if total <= 0 {
		return false, {}, 0
	}

	for i in 0 ..< total {
		g.dirty_mask[i] = false
	}
	dirty_count := 0

	mark_rect :: proc(mask: []bool, cols, rows: i32, dr: Dirty_Rect, count: ^int) {
		if dr.w <= 0 || dr.h <= 0 {
			return
		}
		cx0 := clamp(dr.x / DIRTY_CELL_SIZE, 0, cols - 1)
		cy0 := clamp(dr.y / DIRTY_CELL_SIZE, 0, rows - 1)
		cx1 := clamp((dr.x + dr.w - 1) / DIRTY_CELL_SIZE, 0, cols - 1)
		cy1 := clamp((dr.y + dr.h - 1) / DIRTY_CELL_SIZE, 0, rows - 1)
		for cy in cy0 ..= cy1 {
			row_off := int(cy * cols)
			for cx in cx0 ..= cx1 {
				idx := row_off + int(cx)
				if !mask[idx] {
					mask[idx] = true
					count^ += 1
				}
			}
		}
	}

	// Accumulate committed frames in (last_seen_seq, g.frame_seq].
	for seq := last_seen_seq + 1; seq <= g.frame_seq; seq += 1 {
		slot := g.history[seq % DIRTY_HISTORY_CAP]
		if slot.frame_seq != seq || slot.full {
			rects[0] = {0, 0, g.w, g.h}
			return true, rects, 1
		}
		for i in 0 ..< slot.rect_cnt {
			mark_rect(g.dirty_mask[:total], cols, rows, slot.rects[i], &dirty_count)
		}
	}

	// Add the current pending frame's rects.
	for dr in pending_rects {
		mark_rect(g.dirty_mask[:total], cols, rows, dr, &dirty_count)
	}

	if dirty_count == 0 {
		return false, {}, 0
	}

	if f32(dirty_count) / f32(total) > DIRTY_FULL_THRESHOLD {
		rects[0] = {0, 0, g.w, g.h}
		return true, rects, 1
	}

	merged, cnt, ok := merge_dirty_mask(g.dirty_mask[:total], cols, rows, g.w, g.h)
	if !ok || cnt == 0 {
		rects[0] = {0, 0, g.w, g.h}
		return true, rects, 1
	}

	return false, merged, cnt
}

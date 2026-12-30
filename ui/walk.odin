package ui

import "core:slice"
import r "chiib:render"
import t "chiib:text"

// Frame walk: solved tree -> render.CmdList wire records.
// Runs at end_frame after solve + arbitration. Emission order is the
// global paint order (z ascending, preorder stable within z) — NOT a
// tree recursion — while clip/alpha are tree-scoped state resolved by
// a preorder merge-scan into per-node stamp arrays first:
//
//   pass 1 (preorder): resolved alpha (Alpha_Change merge-scan) and
//     effective clip index (stack + intersection at push) per node.
//   pass 2 (paint order): counting-sort node indices by z (stable),
//     emit bg rect, then the node's extra record (text/image/path).
//
// Records carry the effective clip INDEX and fully-resolved colors
// (scope alpha baked in, packed sRGB decoded to linear at emission —
// the one conversion boundary). Backends never re-walk state.
//
// Clip intersection contract: rect x rect exact; containment ->
// inner entry (flow-layout case, exact); other overlaps ->
// rect(bounds intersect) — a documented approximation; exact
// path-outline intersection may replace it if overlaps become common.

walk :: proc(ctx: ^Context) {
	tt := cur_tree(ctx)
	cl := &ctx.cmds
	n := len(tt.nodes)
	if n == 0 { return }
	if find_root(tt) < 0 { return }
	walk_start: i32 = 0
	walk_end := i32(n)

	// index marks by node once per walk (emit_bands binary-searches)
	if len(tt.text_marks) > 1 {
		slice.sort_by(tt.text_marks[:], proc(a, b: Text_Mark) -> bool { return a.node < b.node })
	}
	xform_table_clear(ctx)

	resize(&ctx.walk_alpha, n)
	resize(&ctx.walk_clip, n)
	resize(&ctx.walk_outer_clip, n)
	resize(&ctx.walk_xform, n)
	walk_resolve_state(ctx, tt, walk_start, walk_end)
	emit_sem_entries(ctx, tt, walk_start, walk_end)

	// stable counting sort by (z, level), preorder within each bucket;
	// Isolate_Z subtrees sort locally and paint atomically at their own (z, level).
	resize(&ctx.walk_order, n)
	walk_emit_range(ctx, tt, walk_start, walk_end, 0)
}

@(private = "file")
walk_emit_range :: proc(ctx: ^Context, tt: ^Frame_Tree, start, end: i32, off: int) {
	if start >= end { return }
	counts: [512]i32
	m := 0
	i := start
	for i < end {
		level := node_flag(&tt.nodes[i], .Level_Lift) ? 1 : 0
		b := int(tt.zs[i]) * 2 + level
		counts[b] += 1
		m += 1
		if node_flag(&tt.nodes[i], .Isolate_Z) && tt.ends[i] > i {
			i = min(tt.ends[i], end)
		} else {
			i += 1
		}
	}
	pos: [512]i32
	acc := i32(off)
	for b in 0..<512 {
		pos[b] = acc
		acc += counts[b]
	}
	i = start
	for i < end {
		level := node_flag(&tt.nodes[i], .Level_Lift) ? 1 : 0
		b := int(tt.zs[i]) * 2 + level
		ctx.walk_order[int(pos[b])] = i
		pos[b] += 1
		if node_flag(&tt.nodes[i], .Isolate_Z) && tt.ends[i] > i {
			i = min(tt.ends[i], end)
		} else {
			i += 1
		}
	}
	for oi in off..<off + m {
		idx := ctx.walk_order[oi]
		emit_node(ctx, tt, idx)
		if node_flag(&tt.nodes[idx], .Isolate_Z) && tt.ends[idx] > idx + 1 {
			walk_emit_range(ctx, tt, idx + 1, min(tt.ends[idx], end), off + m)
		}
	}
}

// walk_resolve_state: preorder merge-scan for alpha + effective clip.
// Restore frames (per container) return running alpha/clip to the
// parent's values at subtree exit; Alpha_Change entries are absolute
// resolved values, so siblings after a faded subtree restore exactly.
walk_resolve_state :: proc(ctx: ^Context, tt: ^Frame_Tree, start, end: i32) {
	cl := &ctx.cmds
	changes := tt.alpha_changes
	ci := 0
	for ci < len(changes) && changes[ci].node < start { ci += 1 }
	frames := &ctx.walk_frames
	clear(frames)
	running_alpha: f32 = 1.0
	cur_clip_idx: i32 = r.NO_CLIP
	cur_clip: r.ClipEntry
	cur_xform := r.xform_identity()

	for i in int(start)..<int(end) {
		for len(frames^) > 0 && i32(i) >= (frames^)[len(frames^)-1].exit {
			top := (frames^)[len(frames^)-1]
			resize(frames, len(frames^)-1)
			cur_clip_idx = top.clip_idx
			cur_clip = top.clip
			cur_xform = top.xform
		}
		for ci < len(changes) && changes[ci].node == i32(i) {
			running_alpha = changes[ci].alpha
			ci += 1
		}
		ctx.walk_alpha[i] = running_alpha

		hdr := tt.decl[i].header
		mode := Clip_Mode((hdr >> 15) & 3)
		is_container := tt.ends[i] > i32(i)
		// paint transform: node's own decor composes parent ∘ own
		// (squish outer, rotation inner). Paint only: layout and hit
		// geometry ignore it.
		saved_xform := cur_xform
		saved_clip := cur_clip
		saved_clip_idx := cur_clip_idx
		if node_flag(&tt.nodes[i], .Floating) {
			// floats escape Local scroll ancestry; they clip to the
			// anchor's nearest Bound ancestor (or nothing)
			pd := node_pos_decor(tt, i32(i))
			if pd != nil && pd.stamp_clip >= 0 && int(pd.stamp_clip) < len(ctx.walk_clip) {
				ci := ctx.walk_clip[pd.stamp_clip]
				cur_clip_idx = ci
				if ci != r.NO_CLIP && int(ci) < len(cl.clips) {
					cur_clip = cl.clips[ci]
				} else {
					cur_clip = {}
				}
			} else {
				cur_clip_idx = r.NO_CLIP
				cur_clip = {}
			}
		}
		node_xform := node_paint_xform(tt, i32(i))
		if !r.xform_is_identity(node_xform) {
			cur_xform = r.xform_compose(cur_xform, node_xform)
		}
		// Outer clip (pre-own-clip) is used for the node's own decor rect
		// so a clipping container's drop shadow is not sliced by its own rect.
		ctx.walk_outer_clip[i] = cur_clip_idx
		if mode == .Local || mode == .Bound {
			own := clip_transform_axis_aligned(node_clip_entry(tt, i32(i)), cur_xform)
			inter := clip_intersect(cur_clip, own, cur_clip_idx != r.NO_CLIP)
			if cur_clip_idx == r.NO_CLIP || !clip_equal(inter, cur_clip) {
				eff := r.cmdlist_push_clip(cl, inter)
				cur_clip = inter
				cur_clip_idx = eff
			}
		}
		if is_container {
			exit := tt.ends[i]
			if exit < 0 { exit = end }
			append(frames, Walk_Frame{exit = exit, clip_idx = saved_clip_idx, clip = saved_clip, xform = saved_xform})
		}
		ctx.walk_clip[i] = cur_clip_idx
		ctx.walk_xform[i] = cur_xform
		if !is_container {
			// a leaf's own transform and clip apply to itself only —
			// restore before the next sibling
			cur_xform = saved_xform
			cur_clip = saved_clip
			cur_clip_idx = saved_clip_idx
		}
	}
}

// node_paint_xform composes one node's own paint transform decor
// (identity when undecorated): translate ∘ scale_about(pivot) ∘ rotate_about(center).
// Scale stays positive (>= 0.01) so inverse cull math remains well-formed.
node_paint_xform :: proc(tt: ^Frame_Tree, idx: i32) -> r.Xform {
	wd := node_walk_decor(tt, idx)
	if wd == nil { return r.xform_identity() }
	has_off := wd.paint_offset.x != 0 || wd.paint_offset.y != 0 ||
		wd.paint_offset_frac.x != 0 || wd.paint_offset_frac.y != 0
	has_scale := wd.paint_scale != 0 || wd.squish != 0
	if wd.rotation == 0 && !has_scale && !has_off { return r.xform_identity() }
	rect := tt.rects[idx]
	cx := f32(rect.x) + f32(rect.w) * 0.5
	cy := f32(rect.y) + f32(rect.h) * 0.5
	x := r.xform_identity()
	if wd.rotation != 0 {
		x = r.xform_rotate_about(cx, cy, wd.rotation)
	}
	if has_scale {
		eff_scale: f32 = 1.0
		if wd.paint_scale > 0 {
			eff_scale *= max(wd.paint_scale, f32(0.01))
		}
		if wd.squish != 0 {
			eff_scale *= 1.0 - clamp(wd.squish, 0, 0.95)
		}
		if eff_scale != 1.0 {
			px, py := cx, cy
			switch wd.squish_at {
			case .TopLeft: px, py = f32(rect.x), f32(rect.y)
			case .TopRight: px, py = f32(rect.x + rect.w), f32(rect.y)
			case .BottomLeft: px, py = f32(rect.x), f32(rect.y + rect.h)
			case .BottomRight: px, py = f32(rect.x + rect.w), f32(rect.y + rect.h)
			case .Center:
			}
			x = r.xform_compose(r.xform_scale_about(px, py, eff_scale), x)
		}
	}
	if has_off {
		dx := f32(wd.paint_offset.x) + f32(wd.paint_offset_frac.x) * f32(rect.w)
		dy := f32(wd.paint_offset.y) + f32(wd.paint_offset_frac.y) * f32(rect.h)
		if dx != 0 || dy != 0 {
			x = r.xform_compose(r.xform_translate(dx, dy), x)
		}
	}
	return x
}

// clip_transform_axis_aligned maps an axis-aligned clip entry through `xf`
// when `xf` has no rotation or shear (`b == 0 && c == 0`).
clip_transform_axis_aligned :: proc(e: r.ClipEntry, xf: r.Xform) -> r.ClipEntry {
	if r.xform_is_identity(xf) || xf.b != 0 || xf.c != 0 { return e }
	out := e
	x0 := xf.a * e.rect[0] + xf.tx
	y0 := xf.d * e.rect[1] + xf.ty
	x1 := xf.a * (e.rect[0] + e.rect[2]) + xf.tx
	y1 := xf.d * (e.rect[1] + e.rect[3]) + xf.ty
	out.rect = {min(x0, x1), min(y0, y1), abs(x1 - x0), abs(y1 - y0)}
	if out.kind == .RRect {
		s := min(abs(xf.a), abs(xf.d))
		for k in 0..<4 { out.radii[k] = e.radii[k] * s }
	}
	return out
}

xform_hash :: proc(x: r.Xform) -> u64 {
	h: u64 = 0x9E3779B97F4A7C15
	h = (h ~ u64(transmute(u32)x.a)) * 0xBF58476D1CE4E5B9
	h = (h ~ u64(transmute(u32)x.b)) * 0x94D049BB133111EB
	h = (h ~ u64(transmute(u32)x.c)) * 0xBF58476D1CE4E5B9
	h = (h ~ u64(transmute(u32)x.d)) * 0x94D049BB133111EB
	h = (h ~ u64(transmute(u32)x.tx)) * 0xBF58476D1CE4E5B9
	h = (h ~ u64(transmute(u32)x.ty)) * 0x94D049BB133111EB
	h ~= h >> 29
	return h
}

xform_table_clear :: proc(ctx: ^Context) {
	if len(ctx.xform_intern) == 0 {
		ctx.xform_intern = make([]i32, 64)
	}
	for i in 0..<len(ctx.xform_intern) { ctx.xform_intern[i] = 0 }
}

xform_table_grow :: proc(ctx: ^Context) {
	old := ctx.xform_intern
	bigger := make([]i32, len(old) * 2)
	ctx.xform_intern = bigger
	mask := u64(len(bigger) - 1)
	for i in 0..<len(ctx.cmds.xforms) {
		x := ctx.cmds.xforms[i]
		slot := xform_hash(x) & mask
		for probe in 0..<len(bigger) {
			s := (slot + u64(probe)) & mask
			if bigger[s] == 0 {
				bigger[s] = i32(i) + 1
				break
			}
		}
	}
	delete(old)
}

// intern_xform dedupes a nontrivial transform into the frame's
// side table, returning its index (records carry it via FLAG_XFORM).
// Identity never interns; non-finite transforms degrade to identity
// (counted). Overflow past the 23-bit packed index degrades to
// identity + counted.
intern_xform :: proc(ctx: ^Context, x: r.Xform) -> i32 {
	if r.xform_is_identity(x) { return r.NO_XFORM }
	if !is_finite_f32(x.a) || !is_finite_f32(x.b) || !is_finite_f32(x.c) ||
	   !is_finite_f32(x.d) || !is_finite_f32(x.tx) || !is_finite_f32(x.ty) {
		ctx.xform_overflow += 1
		return r.NO_XFORM
	}
	cl := &ctx.cmds
	if len(cl.xforms) >= (1 << 23) {
		ctx.xform_overflow += 1
		return r.NO_XFORM
	}
	if len(ctx.xform_intern) == 0 {
		ctx.xform_intern = make([]i32, 64)
	}
	if (len(cl.xforms) + 1) * 10 >= len(ctx.xform_intern) * 7 {
		xform_table_grow(ctx)
	}
	mask := u64(len(ctx.xform_intern) - 1)
	slot := xform_hash(x) & mask
	for probe in 0..<len(ctx.xform_intern) {
		s := (slot + u64(probe)) & mask
		v := ctx.xform_intern[s]
		if v == 0 {
			idx := i32(len(cl.xforms))
			append(&cl.xforms, x)
			ctx.xform_intern[s] = idx + 1
			return idx
		}
		ei := v - 1
		if ei >= 0 && int(ei) < len(cl.xforms) && r.xform_equal(cl.xforms[ei], x) {
			return ei
		}
	}
	idx := i32(len(cl.xforms))
	append(&cl.xforms, x)
	return idx
}

is_finite_f32 :: proc(v: f32) -> bool { return v == v && v > -1e30 && v < 1e30 }

Walk_Frame :: struct {
	exit:     i32,
	clip_idx: i32,
	clip:     r.ClipEntry,
	xform:    r.Xform,
}

node_clip_entry :: proc(tt: ^Frame_Tree, idx: i32) -> r.ClipEntry {
	rct := tt.rects[idx]
	wd := node_walk_decor(tt, idx)
	e: r.ClipEntry
	e.rect = {f32(rct.x), f32(rct.y), f32(rct.w), f32(rct.h)}
	if wd == nil { e.kind = .Rect; return e }
	half := min(f32(rct.w), f32(rct.h)) * 0.5
	radii: [4]f32
	any := false
	for i in 0..<4 {
		rr := clamp(f32(wd.radii[i]), 0, half)
		radii[i] = rr
		if rr > 0 { any = true }
	}
	if any {
		e.kind = .RRect
		e.radii = radii
	} else {
		e.kind = .Rect
	}
	return e
}

clip_equal :: proc(a, b: r.ClipEntry) -> bool {
	if a.kind != b.kind { return false }
	for i in 0..<4 {
		if a.rect[i] != b.rect[i] || a.radii[i] != b.radii[i] { return false }
	}
	if a.kind == .Path {
		if a.path_off != b.path_off || a.path_cnt != b.path_cnt { return false }
	}
	return true
}

// clip_intersect computes the effective clip (see contract above).
clip_intersect :: proc(parent, own: r.ClipEntry, has_parent: bool) -> r.ClipEntry {
	if !has_parent { return own }
	ix := max(parent.rect[0], own.rect[0])
	iy := max(parent.rect[1], own.rect[1])
	ix2 := min(parent.rect[0] + parent.rect[2], own.rect[0] + own.rect[2])
	iy2 := min(parent.rect[1] + parent.rect[3], own.rect[1] + own.rect[3])
	iw := max(ix2 - ix, 0)
	ih := max(iy2 - iy, 0)
	bounds := [4]f32{ix, iy, iw, ih}
	own_inside := own.rect[0] >= parent.rect[0] && own.rect[1] >= parent.rect[1] &&
	              own.rect[0] + own.rect[2] <= parent.rect[0] + parent.rect[2] &&
	              own.rect[1] + own.rect[3] <= parent.rect[1] + parent.rect[3]
	parent_inside := parent.rect[0] >= own.rect[0] && parent.rect[1] >= own.rect[1] &&
	                 parent.rect[0] + parent.rect[2] <= own.rect[0] + own.rect[2] &&
	                 parent.rect[1] + parent.rect[3] <= own.rect[1] + own.rect[3]
	// a sharp child inside a rounded parent keeps the parent's rounded
	// corners only when their rects match; otherwise return the smaller
	// intersection rect so inner clip bounds are never dropped
	if parent.kind == .RRect && own.kind == .Rect && own_inside {
		if own.rect == parent.rect { return parent }
		return r.ClipEntry{kind = .Rect, rect = bounds}
	}
	// a path clip intersecting an axis-aligned rect stays a path clip
	// whose bounds are cropped to the intersection (both backends clip
	// the mask to its entry rect, so the polygon is preserved)
	if parent.kind == .Path && own.kind != .Path {
		e := parent
		e.rect = bounds
		return e
	}
	if own.kind == .Path && parent.kind == .Rect {
		e := own
		e.rect = bounds
		return e
	}
	if own_inside { return own }
	if parent_inside { return parent }
	return r.ClipEntry{kind = .Rect, rect = bounds}
}

// emit_node writes one node's records (bg rect, then extra). Skip
// rules (deterministic, conformance-tested): transparent bg emits no
// rect; empty text emits no text record; zero-area rects still emit
// (backends cull) — emission never branches on backend capability.
@(private = "file")
node_clip_empty :: proc(ctx: ^Context, clip_idx: i32) -> bool {
	if clip_idx == r.NO_CLIP || clip_idx < 0 || int(clip_idx) >= len(ctx.cmds.clips) {
		return false
	}
	cr := ctx.cmds.clips[clip_idx].rect
	return cr[2] <= 0 || cr[3] <= 0
}

@(private = "file")
node_aabb_culled :: proc(ctx: ^Context, rect: Rect, clip_idx: i32, xf: r.Xform, pad_l, pad_t, pad_r, pad_b: f32) -> bool {
	cl := &ctx.cmds
	cx0, cy0, cx1, cy1: f32
	if clip_idx != r.NO_CLIP && clip_idx >= 0 && int(clip_idx) < len(cl.clips) {
		cr := cl.clips[clip_idx].rect
		if cr[2] <= 0 || cr[3] <= 0 { return true }
		cx0 = cr[0]
		cy0 = cr[1]
		cx1 = cr[0] + cr[2]
		cy1 = cr[1] + cr[3]
	} else if ctx.avail.x > 0 && ctx.avail.y > 0 {
		cx0 = 0
		cy0 = 0
		cx1 = f32(ctx.avail.x)
		cy1 = f32(ctx.avail.y)
	} else {
		return false
	}
	lx0 := f32(rect.x) - pad_l
	ly0 := f32(rect.y) - pad_t
	lx1 := f32(rect.x + rect.w) + pad_r
	ly1 := f32(rect.y + rect.h) + pad_b
	ax0, ay0, ax1, ay1: f32
	if r.xform_is_identity(xf) {
		ax0, ay0, ax1, ay1 = lx0, ly0, lx1, ly1
	} else {
		p0x, p0y := r.xform_apply(xf, lx0, ly0)
		p1x, p1y := r.xform_apply(xf, lx1, ly0)
		p2x, p2y := r.xform_apply(xf, lx1, ly1)
		p3x, p3y := r.xform_apply(xf, lx0, ly1)
		ax0 = min(min(p0x, p1x), min(p2x, p3x))
		ay0 = min(min(p0y, p1y), min(p2y, p3y))
		ax1 = max(max(p0x, p1x), max(p2x, p3x))
		ay1 = max(max(p0y, p1y), max(p2y, p3y))
	}
	return !(ax0 < cx1 && ax1 >= cx0 && ay0 < cy1 && ay1 >= cy0)
}

emit_node :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32) {
	if node_flag(&tt.nodes[idx], .Hidden) { return }
	cl := &ctx.cmds
	rect := tt.rects[idx]
	alpha := ctx.walk_alpha[idx]
	clip_idx := ctx.walk_clip[idx]
	outer_clip_idx := ctx.walk_outer_clip[idx]
	xf := ctx.walk_xform[idx]

	// walk decor (border/radii/shadow) when present
	wd := node_walk_decor(tt, idx)

	// background rect (+ decor). A border-only or shadow-only box
	// still emits (fill may be transparent — the payload carries it).
	// For image and effect nodes with a border, the border is deferred
	// until after the image/effect so it stays crisp over the content.
	ei := tt.nodes[idx].extra_idx
	extra_over_bg := ei >= 0 && int(ei) < len(tt.extras) && (tt.extras[ei].kind == .Texture || tt.extras[ei].kind == .Effect)
	bg := r.packed_srgb(u32(tt.bgs[idx]))
	has_shadow := wd != nil && (u32(wd.shadow_color) >> 24) != 0 &&
		(wd.shadow_dx != 0 || wd.shadow_dy != 0 || wd.shadow_blur > 0)
	has_border := wd != nil && (u32(wd.border_color) >> 24) != 0 && wd.border_w > 0
	rect_clip_idx := has_shadow ? outer_clip_idx : clip_idx

	// sparse subsurface declarations: resolve placement geometry and
	// emit an anti-aliased underlay hole when applicable.
	underlay_visible := false
	if node_flag(&tt.nodes[idx], .Has_Subsurface) {
		content_rect := [4]f32{f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)}
		x0 := content_rect[0]
		y0 := content_rect[1]
		x1 := x0 + content_rect[2]
		y1 := y0 + content_rect[3]
		if clip_idx != r.NO_CLIP && clip_idx >= 0 && int(clip_idx) < len(cl.clips) {
			cr := cl.clips[clip_idx].rect
			x0 = max(x0, cr[0])
			y0 = max(y0, cr[1])
			x1 = min(x1, cr[0] + cr[2])
			y1 = min(y1, cr[1] + cr[3])
		}
		x0 = max(x0, 0)
		y0 = max(y0, 0)
		x1 = min(x1, f32(ctx.avail.x))
		y1 = min(y1, f32(ctx.avail.y))
		if x1 < x0 { x1 = x0 }
		if y1 < y0 { y1 = y0 }
		clip_rect := [4]f32{x0, y0, x1 - x0, y1 - y0}
		radii := [4]f32{}
		half := min(f32(rect.w), f32(rect.h)) * 0.5
		if wd != nil {
			for i in 0..<4 { radii[i] = clamp(f32(wd.radii[i]), 0, half) }
		}
		visible := clip_rect[2] > 0 && clip_rect[3] > 0
		non_aligned := xf.b != 0 || xf.c != 0
		for e in tt.subsurfaces {
			if e.node != idx { continue }
			if e.layer == .Underlay && visible { underlay_visible = true }
			zo := i32(len(cl.subsurfaces))
			append(&cl.subsurfaces, r.Subsurface_Placement{
				id = e.id,
				layer = e.layer,
				content_rect = content_rect,
				clip_rect = clip_rect,
				radii = radii,
				z_order = zo,
				visible = visible,
				has_non_aligned = non_aligned,
			})
		}
	}

	defer_border := extra_over_bg && has_border && !underlay_visible
	has_pre_border := has_border && !defer_border
	has_decor_paint := has_pre_border || has_shadow

	if underlay_visible && alpha > 0 {
		xf_idx := intern_xform(ctx, xf)
		half := min(f32(rect.w), f32(rect.h)) * 0.5
		radii: [4]f32
		if wd != nil {
			for i in 0..<4 { radii[i] = clamp(f32(wd.radii[i]), 0, half) }
		}
		// 1. shadow-only rect (extends outside the box)
		if has_shadow {
			bl := max(f32(wd.shadow_blur), 0)
			pad_l := max(-f32(wd.shadow_dx), 0) + bl
			pad_t := max(-f32(wd.shadow_dy), 0) + bl
			pad_r := max(f32(wd.shadow_dx), 0) + bl
			pad_b := max(f32(wd.shadow_dy), 0) + bl
			if !node_aabb_culled(ctx, rect, outer_clip_idx, xf, pad_l, pad_t, pad_r, pad_b) {
				sp := r.Rect_Payload{}
				sp.radius_tl = radii[0]; sp.radius_tr = radii[1]
				sp.radius_br = radii[2]; sp.radius_bl = radii[3]
				sp.shadow_dx = f32(wd.shadow_dx)
				sp.shadow_dy = f32(wd.shadow_dy)
				sp.shadow_blur = f32(wd.shadow_blur)
				sp.shadow = r.with_alpha(r.packed_srgb(u32(wd.shadow_color)), alpha)
				payload := i32(len(cl.rects))
				append(&cl.rects, sp)
				scmd := r.Cmd{
					tag = .Rect, blend = .Over, coverage = .Analytic,
					clip_idx = outer_clip_idx, payload = payload,
					rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
				}
				if xf_idx >= 0 { r.cmd_set_xform(&scmd, xf_idx) }
				r.cmdlist_emit(cl, scmd)
			}
		}
		// 2. hole-punch (Porter-Duff Destination-Out) to transparent
		{
			hp := r.Rect_Payload{
				fill = {0, 0, 0, 1},
				radius_tl = radii[0], radius_tr = radii[1],
				radius_br = radii[2], radius_bl = radii[3],
			}
			emit_rect_cmd(cl, hp, rect, clip_idx, xf_idx, .Erase)
		}
		// 3. box's own bg + border (no shadow) paints above the hole
		if bg.a > 0 || has_border {
			bw := has_border ? f32(wd.border_w) : 0
			if !node_aabb_culled(ctx, rect, clip_idx, xf, bw, bw, bw, bw) {
				p := r.Rect_Payload{
					fill = r.with_alpha(bg, alpha),
					radius_tl = radii[0], radius_tr = radii[1],
					radius_br = radii[2], radius_bl = radii[3],
				}
				if has_border {
					p.border_w = bw
					p.border = r.with_alpha(r.packed_srgb(u32(wd.border_color)), alpha)
				}
				emit_rect_cmd(cl, p, rect, clip_idx, xf_idx)
			}
		}
	} else if (bg.a > 0 || has_decor_paint) && alpha > 0 {
		if decl_layout(tt.decl[idx]) == .Inline && inline_node_is_child(tt, idx) {
			frags := inline_frags_of(tt, idx)
			if len(frags) > 0 {
				bw := has_border ? f32(wd.border_w) : 0
				xf_idx := intern_xform(ctx, xf)
				col := r.with_alpha(bg, alpha)
				for f, fi in frags {
					fr := f.rect
					if node_aabb_culled(ctx, fr, rect_clip_idx, xf, bw, bw, bw, bw) { continue }
					p := r.Rect_Payload{fill = col}
					if wd != nil {
						half := min(f32(fr.w), f32(fr.h)) * 0.5
						if fi == 0 {
							p.radius_tl = clamp(f32(wd.radii[0]), 0, half)
							p.radius_bl = clamp(f32(wd.radii[3]), 0, half)
						}
						if fi == len(frags) - 1 {
							p.radius_tr = clamp(f32(wd.radii[1]), 0, half)
							p.radius_br = clamp(f32(wd.radii[2]), 0, half)
						}
						if has_border {
							p.border_w = bw
							p.border = r.with_alpha(r.packed_srgb(u32(wd.border_color)), alpha)
						}
					}
					emit_rect_cmd(cl, p, fr, rect_clip_idx, xf_idx)
				}
			}
		} else {
			pad_l, pad_t, pad_r, pad_b: f32 = 0, 0, 0, 0
			if has_pre_border {
				bw := f32(wd.border_w)
				pad_l = bw; pad_t = bw; pad_r = bw; pad_b = bw
			}
			if has_shadow {
				bl := max(f32(wd.shadow_blur), 0)
				pad_l = max(pad_l, max(-f32(wd.shadow_dx), 0) + bl)
				pad_t = max(pad_t, max(-f32(wd.shadow_dy), 0) + bl)
				pad_r = max(pad_r, max(f32(wd.shadow_dx), 0) + bl)
				pad_b = max(pad_b, max(f32(wd.shadow_dy), 0) + bl)
			}
			if !node_aabb_culled(ctx, rect, rect_clip_idx, xf, pad_l, pad_t, pad_r, pad_b) {
				p := r.Rect_Payload{fill = r.with_alpha(bg, alpha)}
				if wd != nil {
					set_payload_radii(&p, wd, rect)
					if has_pre_border {
						p.border_w = f32(wd.border_w)
						p.border = r.with_alpha(r.packed_srgb(u32(wd.border_color)), alpha)
					}
					if has_shadow {
						p.shadow_dx = f32(wd.shadow_dx)
						p.shadow_dy = f32(wd.shadow_dy)
						p.shadow_blur = f32(wd.shadow_blur)
						p.shadow = r.with_alpha(r.packed_srgb(u32(wd.shadow_color)), alpha)
					}
				}
				emit_rect_cmd(cl, p, rect, rect_clip_idx, intern_xform(ctx, xf))
			}
		}
	}

	if decl_layout(tt.decl[idx]) == .Inline && len(tt.inline_ellipses) > 0 {
		emit_inline_ellipses(ctx, tt, idx, alpha, clip_idx, xf)
	}

	if ei < 0 || int(ei) >= len(tt.extras) { return }
	e := &tt.extras[ei]
	if e.kind == .Path || e.kind == .Custom {
		if node_clip_empty(ctx, clip_idx) { return }
	} else {
		if node_aabb_culled(ctx, rect, clip_idx, xf, 0, 0, 0, 0) { return }
	}
	switch e.kind {
	case .Text:
		if len(inline_frags_of(tt, idx)) > 0 {
			emit_inline_text(ctx, tt, idx, &e.data.(Text_Extra), alpha, clip_idx, xf)
		} else {
			emit_text(ctx, tt, idx, &e.data.(Text_Extra), rect, alpha, clip_idx, xf)
		}
	case .Texture:
		emit_image(ctx, tt, idx, &e.data.(Texture_Extra), rect, alpha, clip_idx, xf)
		if defer_border { emit_deferred_border(ctx, wd, rect, alpha, rect_clip_idx, xf) }
	case .Path:
		emit_path(ctx, tt, idx, &e.data.(Path_Extra), rect, alpha, clip_idx, xf)
	case .Custom:
		emit_custom_draw(ctx, tt, idx, &e.data.(Custom_Extra), rect, alpha, clip_idx, xf)
	case .Effect:
		emit_effect(ctx, tt, idx, &e.data.(Effect_Extra), rect, alpha, clip_idx, xf)
		if defer_border { emit_deferred_border(ctx, wd, rect, alpha, rect_clip_idx, xf) }
	case .Custom_Shader:
		emit_custom_shader(ctx, tt, idx, &e.data.(Custom_Shader_Extra), rect, alpha, clip_idx, xf)
	case .None:
	}
}

@(private = "file")
emit_rect_cmd :: proc(cl: ^r.CmdList, p: r.Rect_Payload, rect: Rect, clip_idx, xf_idx: i32, blend: r.Blend_Mode = .Over) {
	payload := i32(len(cl.rects))
	append(&cl.rects, p)
	cmd := r.Cmd{
		tag = .Rect, blend = blend, coverage = .Analytic,
		clip_idx = clip_idx, payload = payload,
		rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
	}
	if xf_idx >= 0 { r.cmd_set_xform(&cmd, xf_idx) }
	r.cmdlist_emit(cl, cmd)
}

@(private = "file")
set_payload_radii :: proc(p: ^r.Rect_Payload, wd: ^Walk_Decor, rect: Rect) {
	half := min(f32(rect.w), f32(rect.h)) * 0.5
	p.radius_tl = clamp(f32(wd.radii[0]), 0, half)
	p.radius_tr = clamp(f32(wd.radii[1]), 0, half)
	p.radius_br = clamp(f32(wd.radii[2]), 0, half)
	p.radius_bl = clamp(f32(wd.radii[3]), 0, half)
}

@(private = "file")
emit_deferred_border :: proc(ctx: ^Context, wd: ^Walk_Decor, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if wd == nil || !(alpha > 0) { return }
	bw := f32(wd.border_w)
	if node_aabb_culled(ctx, rect, clip_idx, xf, bw, bw, bw, bw) { return }
	p := r.Rect_Payload{
		border_w = bw,
		border = r.with_alpha(r.packed_srgb(u32(wd.border_color)), alpha),
	}
	set_payload_radii(&p, wd, rect)
	emit_rect_cmd(&ctx.cmds, p, rect, clip_idx, intern_xform(ctx, xf))
}

emit_inline_ellipses :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, alpha: f32, clip_idx: i32, xf: r.Xform) {
	es := inline_ellipses_of(tt, idx)
	if len(es) == 0 { return }
	cache := ctx.text_cache
	if cache == nil { return }
	cl := &ctx.cmds
	for e in es {
		size := f32(e.size)
		if size <= 0 { continue }
		run: t.Shaped_Run
		ok := false
		if e.shaped >= 0 {
			run, ok = t.shaped_run_at(cache, e.shaped)
		}
		if !ok {
			params := t.Shape_Params{letter_spacing = e.letter_spacing, hinted = e.hinting != .Off}
			run = t.shape_run_params(cache, "…", e.font, size, params)
		}
		if len(run.glyphs) == 0 { continue }
		col := r.packed_srgb(u32(e.color))
		if e.color == 0 { col = r.packed_srgb(u32(pack_srgb8(0, 0, 0, 255))) }
		col = r.with_alpha(col, alpha)
		if col.a <= 0 { continue }
		pen := f32(e.rect.x)
		baseline_abs := f32(e.rect.y) + f32(e.baseline)
		run_start := i32(len(cl.glyphs))
		for g in run.glyphs {
			entry, err := t.rasterize_glyph(cache, g.face, g.glyph_index, size, e.hinting != .Off)
			if err != .None {
				ctx.glyph_dropped += 1
				continue
			}
			append(&cl.glyphs, r.Glyph_Inst{
				glyph_index = g.glyph_index, face = u32(g.face),
				atlas = {entry.rect.x, entry.rect.y, entry.rect.w, entry.rect.h},
				advance = g.advance,
				offset = {round_f32(pen) + g.x_offset + f32(entry.left), round_f32(baseline_abs) - f32(entry.top) - g.y_offset},
				cluster = g.cluster, is_color = entry.color,
			})
			pen += g.advance
		}
		cnt := i32(len(cl.glyphs)) - run_start
		if cnt <= 0 { continue }
		ridx := i32(len(cl.runs))
		append(&cl.runs, r.Glyph_Run{
			inst_off = run_start, inst_cnt = cnt, size_px = size,
			baseline = f32(e.baseline), line_h = f32(e.rect.h), color = col,
		})
		cmd := r.Cmd{
			tag = .Text, blend = .Over, coverage = .Analytic,
			clip_idx = clip_idx, payload = ridx,
			rect = {f32(e.rect.x), f32(e.rect.y), f32(e.rect.w), f32(e.rect.h)},
		}
		xf_idx := intern_xform(ctx, xf)
		if xf_idx >= 0 { r.cmd_set_xform(&cmd, xf_idx) }
		r.cmdlist_emit(cl, cmd)
	}
}

emit_effect :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, ee: ^Effect_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if alpha <= 0 { return }
	if ee.index < 0 || int(ee.index) >= len(tt.effects) { return }
	rec := tt.effects[ee.index]
	cl := &ctx.cmds
	p := r.Effect_Payload{
		kind = rec.kind,
		p0 = {f32(rec.p0.x), f32(rec.p0.y)},
		p1 = {f32(rec.p1.x), f32(rec.p1.y)},
		noise_amount = rec.noise_amount,
		noise_scale = rec.noise_scale,
		noise_phase = rec.noise_phase,
	}
	half := min(f32(rect.w), f32(rect.h)) * 0.5
	wd := node_walk_decor(tt, idx)
	if wd != nil {
		for i in 0..<4 { p.radii[i] = clamp(f32(wd.radii[i]), 0, half) }
	}
	if rec.kind == .Gradient {
		p.grad_kind = rec.grad_kind
		for i in 0..<4 { p.corners[i] = r.with_alpha(rec.corners[i], alpha) }
		cnt := clamp(rec.stop_cnt, 0, 16)
		if rec.stop_off < 0 || int(rec.stop_off) + int(cnt) > len(tt.grad_stops) {
			cnt = 0
		}
		p.stop_off = i32(len(cl.grad_stops))
		p.stop_cnt = cnt
		for i in 0..<int(cnt) {
			s := tt.grad_stops[int(rec.stop_off) + i]
			append(&cl.grad_stops, r.Gradient_Stop{offset = s.offset, color = r.with_alpha(s.color, alpha)})
		}
		if rec.grad_kind == .Radial { p.radius = f32(rec.p1.x) }
	} else {
		p.radius = f32(rec.blur_radius)
		p.tint = r.with_alpha(rec.tint, alpha)
	}
	pidx := i32(len(cl.effects))
	append(&cl.effects, p)
	xf_idx := intern_xform(ctx, xf)
	ecmd := r.Cmd{
		tag = .Effect, blend = .Over, coverage = .Analytic,
		clip_idx = clip_idx, payload = pidx,
		rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
	}
	if xf_idx >= 0 { r.cmd_set_xform(&ecmd, xf_idx) }
	r.cmdlist_emit(cl, ecmd)
}

emit_custom_shader :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, ce: ^Custom_Shader_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if alpha <= 0 { return }
	if ce.data_off < 0 || ce.data_len < 0 || int(ce.data_off) + int(ce.data_len) > len(tt.custom_bytes) { return }
	cl := &ctx.cmds
	bytes := tt.custom_bytes[int(ce.data_off):int(ce.data_off) + int(ce.data_len)]
	off, length := r.cmdlist_push_custom_data(cl, bytes)
	pidx := i32(len(cl.customs))
	append(&cl.customs, r.Custom_Payload{shader_id = ce.shader_id, data_off = off, data_len = length})
	xf_idx := intern_xform(ctx, xf)
	ccmd := r.Cmd{
		tag = .Custom, blend = .Over, coverage = .Analytic,
		clip_idx = clip_idx, payload = pidx,
		rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
	}
	if xf_idx >= 0 { r.cmd_set_xform(&ccmd, xf_idx) }
	r.cmdlist_emit(cl, ccmd)
}

emit_custom_draw :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, ce: ^Custom_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if ce.draw == nil { return }
	cl := &ctx.cmds
	dl: Draw_List
	dl.ctx = ctx
	dl.rect = rect
	dl.clip_idx = clip_idx
	dl.has_clip = clip_idx != r.NO_CLIP && clip_idx >= 0 && int(clip_idx) < len(cl.clips)
	if dl.has_clip { dl.clip = cl.clips[clip_idx] }
	dl.base_xform = xf
	dl.xform = xf
	dl.alpha = alpha
	dl.layer = 0
	dl.base_layer = 0
	dl.aa = .Analytic
	dl.blend = .Over
	ce.draw(&dl, Rect{0, 0, rect.w, rect.h}, ce.user)
	d := dl_stack_depths(&dl)
	if d[0] != 0 || d[1] != 0 || d[2] != 0 || d[3] != 0 || d[4] != 0 || d[5] != 0 {
		record_error(ctx, .Unbalanced)
		// restore the entry state (nothing leaks; the walk's next node
		// gets its own fresh Draw_List)
		dl.clip_idx = clip_idx
		dl.has_clip = clip_idx != r.NO_CLIP && clip_idx >= 0 && int(clip_idx) < len(cl.clips)
		if dl.has_clip { dl.clip = cl.clips[clip_idx] } else { dl.clip = {} }
		dl.base_xform = xf
		dl.xform = xf
		dl.alpha = alpha
		dl.layer = 0
		dl.aa = .Analytic
		dl.blend = .Over
	}
}

emit_path :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, pe: ^Path_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if alpha <= 0 { return }
	cl := &ctx.cmds
	// copy flattened points into the cmdlist side table (wire owns them)
	start := len(cl.path_pts)
	for i in 0..<int(pe.pts_cnt) {
		p := tt.path_pts[int(pe.pts_off) + i]
		append(&cl.path_pts, r.Vec2_Like{f32(p.x), f32(p.y)})
	}
	payload := r.Path_Payload{
		pts_off = i32(start),
		pts_cnt = i32(len(cl.path_pts) - start),
		fill = r.with_alpha(r.Color{pe.fill[0], pe.fill[1], pe.fill[2], pe.fill[3]}, alpha),
		stroke = r.with_alpha(r.Color{pe.stroke_color[0], pe.stroke_color[1], pe.stroke_color[2], pe.stroke_color[3]}, alpha),
		stroke_width = f32(pe.stroke_width),
		cap = r.Cap_Style((pe.packed >> 2) & 3),
		join = r.Join_Style((pe.packed >> 4) & 3),
		rule = r.Path_Fill_Rule(pe.packed & 3),
		closed = (pe.packed >> 6) & 1 == 1,
	}
	pidx := i32(len(cl.paths))
	append(&cl.paths, payload)
	xf_idx := intern_xform(ctx, xf)
	pcmd := r.Cmd{
		tag = .Path, blend = .Over, coverage = .Analytic,
		clip_idx = clip_idx, payload = pidx,
		rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
	}
	if xf_idx >= 0 { r.cmd_set_xform(&pcmd, xf_idx) }
	r.cmdlist_emit(cl, pcmd)
}

emit_image :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, te: ^Texture_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	if alpha <= 0 { return }
	cl := &ctx.cmds
	img_clip_idx := clip_idx
	if wd := node_walk_decor(tt, idx); wd != nil {
		if wd.radii[0] > 0 || wd.radii[1] > 0 || wd.radii[2] > 0 || wd.radii[3] > 0 {
			own := node_clip_entry(tt, idx)
			if own.kind == .RRect {
				has_parent := clip_idx != r.NO_CLIP && clip_idx >= 0 && int(clip_idx) < len(cl.clips)
				parent := has_parent ? cl.clips[clip_idx] : r.ClipEntry{}
				inter := clip_intersect(parent, own, has_parent)
				if !has_parent || !clip_equal(inter, parent) {
					img_clip_idx = r.cmdlist_push_clip(cl, inter)
				}
			}
		}
	}
	fit := Texture_Fit(te.packed & 3)
	dst, src := texture_fit_rect(rect, te.nat_w, te.nat_h, fit)
	payload := r.Image_Payload{
		tex_idx = te.idx,
		tex_gen = te.gen,
		src = {f32(src.x), f32(src.y), f32(src.w), f32(src.h)},
		tint = r.with_alpha(r.Color{te.tint[0], te.tint[1], te.tint[2], te.tint[3]}, alpha),
		filter = r.Filter_Mode((te.packed >> 2) & 3),
		address = r.Address_Mode((te.packed >> 4) & 3),
	}
	pidx := i32(len(cl.images))
	append(&cl.images, payload)
	xf_idx := intern_xform(ctx, xf)
	icmd := r.Cmd{
		tag = .Image, blend = .Over, coverage = .Analytic,
		clip_idx = img_clip_idx, payload = pidx,
		rect = {f32(dst.x), f32(dst.y), f32(dst.w), f32(dst.h)},
	}
	if xf_idx >= 0 { r.cmd_set_xform(&icmd, xf_idx) }
	r.cmdlist_emit(cl, icmd)
}

Text_Line_Layout :: struct {
	start:        int,
	end:          int, // exclusive glyph index
	ellipsis:     bool,
	byte_start:   i32,
	vis_byte_end: i32,
	byte_end:     i32,
	width:        f32, // drawn line width including the ellipsis trailer
}

// text_layout_lines wraps a shaped run and applies ellipsis trimming with
// the same rules for glyphs, bands and hit testing. Caller owns the slice
// on allocators that can free (frame allocators bulk-release).
text_layout_lines :: proc(
	run: t.Shaped_Run,
	text_str: string,
	ell_w: f32,
	ellipsize: bool,
	max_lines: int,
	wrap: Wrap_Mode,
	avail_w: f32,
	allocator := context.allocator,
) -> []Text_Line_Layout {
	spans := t.break_lines(run, text_str, avail_w, wrap, i32(max_lines), allocator)
	if allocator_can_free(allocator) { defer delete(spans, allocator) }
	out := make([dynamic]Text_Line_Layout, 0, len(spans), allocator)
	for sp in spans {
		start := sp.glyph_start
		end := sp.vis_glyph_end
		w := sp.width
		draw_trailer := false
		if sp.truncated && ellipsize {
			if ell_w > 0 && ell_w <= avail_w {
				for end > start && w + ell_w > avail_w {
					end -= 1
					w -= run.glyphs[end].advance
				}
				// Step back to a cluster boundary so multi-glyph clusters
				// (ligatures / combining marks) are never split.
				for end > start && end < len(run.glyphs) &&
				    (run.glyphs[end].is_combining || run.glyphs[end].cluster == run.glyphs[end - 1].cluster) {
					end -= 1
					w -= run.glyphs[end].advance
				}
				draw_trailer = true
			} else {
				end = start
				w = 0
			}
		}
		width := w
		if draw_trailer { width += ell_w }
		append(&out, Text_Line_Layout{
			start = start, end = end, ellipsis = draw_trailer,
			byte_start = i32(sp.byte_start), vis_byte_end = i32(sp.vis_byte_end),
			byte_end = i32(sp.byte_end), width = width,
		})
	}
	return out[:]
}

@(private = "file")
walk_rect_cmd :: proc(ctx: ^Context, x0, x1, y, h: f32, col: r.Color, clip_idx: i32, xf: r.Xform) {
	if x1 <= x0 || h <= 0 || col.a <= 0 { return }
	cl := &ctx.cmds
	xf_idx := intern_xform(ctx, xf)
	payload := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = col})
	cmd := r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = clip_idx, payload = payload, rect = {x0, y, x1 - x0, h}}
	if xf_idx >= 0 { r.cmd_set_xform(&cmd, xf_idx) }
	r.cmdlist_emit(cl, cmd)
}

@(private = "file")
walk_underline_y :: proc(ctx: ^Context, tt: ^Frame_Tree, te: ^Text_Extra, sp: ^Text_Span, baseline: f32) -> (f32, f32) {
	base_font := t.Font_Id(te.style)
	base_size := transmute(f32)te.packed
	if base_size <= 0 { base_size = f32(ctx.measure_font_size) }
	if base_size <= 0 { base_size = 16 }
	font := base_font
	sz := base_size
	if sp != nil {
		if sp.font != 0 { font = sp.font }
		if sp.font_size != 0 { sz = f32(sp.font_size) }
	}
	mets := face_metrics(ctx, font, sz)
	return baseline + mets.descent * 0.5, 1
}

@(private = "file")
walk_emit_underline :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	te: ^Text_Extra,
	run: t.Shaped_Run,
	frag_rect: Rect,
	baseline: f32,
	byte_start, byte_end: i32,
	style: Text_Style,
	spans: []Text_Span,
	alpha: f32,
	clip_idx: i32,
	xf: r.Xform,
) {
	base_col := r.packed_srgb(u32(te.color))
	if te.color == 0 { base_col = r.packed_srgb(u32(pack_srgb8(0, 0, 0, 255))) }
	base_col = r.with_alpha(base_col, alpha)
	if style.underline {
		y, th := walk_underline_y(ctx, tt, te, nil, baseline)
		walk_rect_cmd(ctx, f32(frag_rect.x), f32(frag_rect.x + frag_rect.w), y, th, base_col, clip_idx, xf)
	}
	for &sp in spans {
		if !sp.underline { continue }
		lo := max(sp.start, byte_start)
		hi := min(sp.end, byte_end)
		if hi <= lo { continue }
		x0 := f32(frag_rect.x) + run_caret_x(run, byte_start, lo)
		x1 := f32(frag_rect.x) + run_caret_x(run, byte_start, hi)
		packed_col := sp.color != 0 ? sp.color : te.color
		if packed_col == 0 { packed_col = pack_srgb8(0, 0, 0, 255) }
		lin_col := r.with_alpha(r.packed_srgb(u32(packed_col)), alpha)
		y, th := walk_underline_y(ctx, tt, te, &sp, baseline)
		walk_rect_cmd(ctx, x0, x1, y, th, lin_col, clip_idx, xf)
	}
}

@(private = "file")
emit_inline_text :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, te: ^Text_Extra, alpha: f32, clip_idx: i32, xf: r.Xform) {
	cache := ctx.text_cache
	if cache == nil { return }
	text_str := extra_text(tt, te)
	if text_str == "" { return }
	cl := &ctx.cmds
	run, have := ensure_text_shaped(ctx, tt, te)
	if !have || len(run.glyphs) == 0 { return }
	size := transmute(f32)te.packed
	font := t.Font_Id(te.style)
	style := text_style_of(tt, te)
	hinted := style.hinting != .Off
	base_col := r.packed_srgb(u32(te.color))
	if te.color == 0 { base_col = r.packed_srgb(u32(pack_srgb8(0, 0, 0, 255))) }
	base_col = r.with_alpha(base_col, alpha)
	if base_col.a <= 0 { return }
	spans: []Text_Span
	if te.spans_idx >= 0 && te.spans_cnt > 0 {
		lo := int(te.spans_idx)
		hi := min(lo + int(te.spans_cnt), len(tt.text_spans))
		if lo >= 0 && lo < hi { spans = tt.text_spans[lo:hi] }
	}
	span_color :: proc(spans: []Text_Span, cluster: u32, base: r.Color, alpha: f32) -> r.Color {
		b := i32(cluster)
		for sp in spans {
			if sp.start <= b && b < sp.end {
				c := sp.color != 0 ? sp.color : 0
				if c != 0 { return r.with_alpha(r.packed_srgb(u32(c)), alpha) }
				break
			}
		}
		return base
	}
	frags := inline_frags_of(tt, idx)
	for f in frags {
		line_h := f32(f.rect.h)
		baseline_abs := f32(f.rect.y) + f32(f.baseline)
		// Bands: marks then selection, in fragment-local byte coordinates.
		mlo, mhi := mark_range(tt, idx)
		for mi in mlo..<mhi {
			m := tt.text_marks[mi]
			lo := max(m.lo, f.byte_start)
			hi := min(m.hi, f.byte_end)
			if hi <= lo { continue }
			x0 := f32(f.rect.x) + run_caret_x(run, f.byte_start, lo)
			x1 := f32(f.rect.x) + run_caret_x(run, f.byte_start, hi)
			col := r.Color{m.color[0], m.color[1], m.color[2], m.color[3] * alpha}
			walk_rect_cmd(ctx, x0, x1, f32(f.rect.y), line_h, col, clip_idx, xf)
		}
		if te.sel_lo < te.sel_hi && te.sel_color != 0 {
			lo := max(te.sel_lo, f.byte_start)
			hi := min(te.sel_hi, f.byte_end)
			if hi > lo {
				x0 := f32(f.rect.x) + run_caret_x(run, f.byte_start, lo)
				x1 := f32(f.rect.x) + run_caret_x(run, f.byte_start, hi)
				walk_rect_cmd(ctx, x0, x1, f32(f.rect.y), line_h, r.with_alpha(r.packed_srgb(u32(te.sel_color)), alpha), clip_idx, xf)
			}
		}
		walk_emit_underline(ctx, tt, te, run, f.rect, baseline_abs, f.byte_start, f.byte_end, style, spans, alpha, clip_idx, xf)

		// Glyph runs for this fragment.
		pen_x := f32(f.rect.x)
		cur_col := base_col
		cur_size := size
		run_start := i32(len(cl.glyphs))
		emit_run :: proc(ctx: ^Context, cl: ^r.CmdList, start: i32, color: r.Color, size, baseline, line_h: f32, rect: Rect, clip_idx: i32, xf: r.Xform) {
			cnt := i32(len(cl.glyphs)) - start
			if cnt <= 0 { return }
			run_idx := i32(len(cl.runs))
			append(&cl.runs, r.Glyph_Run{inst_off = start, inst_cnt = cnt, size_px = size, baseline = baseline, line_h = line_h, color = color})
			cmd := r.Cmd{tag = .Text, blend = .Over, coverage = .Analytic, clip_idx = clip_idx, payload = run_idx, rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)}}
			xf_idx := intern_xform(ctx, xf)
			if xf_idx >= 0 { r.cmd_set_xform(&cmd, xf_idx) }
			r.cmdlist_emit(cl, cmd)
		}
		for gi in int(f.glyph_start)..<int(f.vis_glyph_end) {
			if gi < 0 || gi >= len(run.glyphs) { break }
			g := run.glyphs[gi]
			gc := span_color(spans, g.cluster, base_col, alpha)
			if te.sel_lo < te.sel_hi && te.sel_text_color != 0 {
				b := i32(g.cluster)
				if b >= te.sel_lo && b < te.sel_hi { gc = r.with_alpha(r.packed_srgb(u32(te.sel_text_color)), alpha) }
			}
			gs := g.size_px > 0 ? g.size_px : size
			if gc != cur_col || gs != cur_size {
				emit_run(ctx, cl, run_start, cur_col, cur_size, f32(f.baseline), line_h, f.rect, clip_idx, xf)
				run_start = i32(len(cl.glyphs))
				cur_col = gc
				cur_size = gs
			}
			entry, err := t.rasterize_glyph(cache, g.face, g.glyph_index, gs, hinted)
			if err != .None {
				ctx.glyph_dropped += 1
			} else {
				append(&cl.glyphs, r.Glyph_Inst{
					glyph_index = g.glyph_index, face = u32(g.face),
					atlas = {entry.rect.x, entry.rect.y, entry.rect.w, entry.rect.h},
					advance = g.advance,
					offset = {round_f32(pen_x) + g.x_offset + f32(entry.left), round_f32(baseline_abs) - f32(entry.top) - g.y_offset},
					cluster = g.cluster, is_color = entry.color,
				})
			}
			pen_x += g.advance
		}
		emit_run(ctx, cl, run_start, cur_col, cur_size, f32(f.baseline), line_h, f.rect, clip_idx, xf)
	}
}

emit_text :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, te: ^Text_Extra, rect: Rect, alpha: f32, clip_idx: i32, xf: r.Xform) {
	cache := ctx.text_cache
	if cache == nil { return } // mock-measure mode: no glyphs to emit
	text := extra_text(tt, te)
	if text == "" { return }
	cl := &ctx.cmds

	size := transmute(f32)te.packed
	font := t.Font_Id(te.style)
	run, have := ensure_text_shaped(ctx, tt, te)
	if !have || len(run.glyphs) == 0 { return }
	style := text_style_of(tt, te)
	hinted := style.hinting != .Off

	col := r.packed_srgb(u32(te.color))
	if te.color == 0 {
		col = r.packed_srgb(u32(pack_srgb8(0, 0, 0, 255))) // default ink
	}
	col = r.with_alpha(col, alpha)
	if col.a <= 0 { return }

	max_lines := int(te.max_lines) // 0 = unbounded (wrap), else cap
	ellipsize := node_flag(&tt.nodes[idx], .Ellipsize)
	avail_w := f32(soft_wrap_w(rect.w))

	emit_glyph :: proc(ctx: ^Context, cache: ^t.Cache, g: t.Glyph, size: f32, x_in, baseline_in: f32, hinted: bool) {
		x := round_f32(x_in)
		baseline := round_f32(baseline_in)
		entry, err := t.rasterize_glyph(cache, g.face, g.glyph_index, size, hinted)
		if err != .None {
			ctx.glyph_dropped += 1 // resource exhaustion: degrade visibly (counted)
			return
		}
		append(&ctx.cmds.glyphs, r.Glyph_Inst{
			glyph_index = g.glyph_index,
			face = u32(g.face),
			atlas = {entry.rect.x, entry.rect.y, entry.rect.w, entry.rect.h},
			advance = g.advance,
			offset = {x + g.x_offset + f32(entry.left), baseline - f32(entry.top) - g.y_offset},
			cluster = g.cluster,
			is_color = entry.color,
		})
	}

	// Per-glyph color: selection tint wins inside the selection range,
	// else the covering span's color (one forward cursor, O(glyphs+spans)),
	// else the run color.
	spans: []Text_Span
	if te.spans_idx >= 0 && te.spans_cnt > 0 {
		lo := int(te.spans_idx)
		hi := min(lo + int(te.spans_cnt), len(tt.text_spans))
		if lo >= 0 && lo < hi { spans = tt.text_spans[lo:hi] }
	}
	span_cursor := 0
	span_tint :: proc(spans: []Text_Span, cluster: u32, base: r.Color, alpha: f32, cursor: ^int) -> r.Color {
		b := i32(cluster)
		for cursor^ < len(spans) && spans[cursor^].end <= b { cursor^ += 1 }
		if cursor^ < len(spans) {
			sp := spans[cursor^]
			if sp.start <= b && b < sp.end {
				return r.with_alpha(r.packed_srgb(u32(sp.color)), alpha)
			}
		}
		return base
	}

	close_run :: proc(ctx: ^Context, cl: ^r.CmdList, start: i32, color: r.Color, size, baseline, line_h: f32, rect: Rect, clip_idx: i32, xf_idx: i32) -> bool {
		cnt := i32(len(cl.glyphs)) - start
		if cnt <= 0 { return false }
		ridx := i32(len(cl.runs))
		append(&cl.runs, r.Glyph_Run{
			inst_off = start, inst_cnt = cnt,
			size_px = size, baseline = baseline, line_h = line_h, color = color,
		})
		tcmd := r.Cmd{
			tag = .Text, blend = .Over, coverage = .Analytic,
			clip_idx = clip_idx, payload = ridx,
			rect = {f32(rect.x), f32(rect.y), f32(rect.w), f32(rect.h)},
		}
		if xf_idx >= 0 { r.cmd_set_xform(&tcmd, xf_idx) }
		r.cmdlist_emit(cl, tcmd)
		return true
	}

	// Layout lines via the shared helper so paint matches measure, hit
	// testing and bands identically; ellipsis uses the same
	// spacing/hinting/tab shaping.
	layout := text_layout_box(
		cache, run, text, font, size, style, te.wrap_mode, max_lines, ellipsize, avail_w,
		frame_allocator(ctx),
	)
	mets := layout.mets
	line_h := layout.line_h
	ell_run := layout.ell_run
	lines := layout.lines
	count := len(lines)
	block_y := f32(rect.y) + (f32(rect.h) - line_h * f32(count)) * align_factor(style.text_align.y)

	// Bands behind the text: marks for this node, then the selection
	// band. Rects emit before the text record (paint order within the
	// node: bg, bands, glyphs); the band pass consumes the same line
	// layout as glyph placement.
	emit_bands(ctx, tt, idx, te, &run, lines, rect, block_y, line_h, style, alpha, clip_idx, xf)
	if style.underline || (te.spans_idx >= 0 && te.spans_cnt > 0) {
		span_list: []Text_Span
		if te.spans_idx >= 0 && te.spans_cnt > 0 {
			lo := int(te.spans_idx)
			hi := min(lo + int(te.spans_cnt), len(tt.text_spans))
			if lo >= 0 && lo < hi { span_list = tt.text_spans[lo:hi] }
		}
		for ln, li in lines {
			line_x := f32(rect.x) + (f32(rect.w) - ln.width) * align_factor(style.text_align.x)
			ly := block_y + f32(li) * line_h
			baseline := ly + (line_h - (mets.ascent + mets.descent)) * 0.5 + mets.ascent
			frag_rect := Rect{x = Px(line_x), y = Px(ly), w = Px(ln.width), h = Px(line_h)}
			walk_emit_underline(ctx, tt, te, run, frag_rect, baseline, i32(ln.byte_start), i32(ln.byte_end), style, span_list, alpha, clip_idx, xf)
		}
	}

	xf_idx := r.NO_XFORM
	xf_done := false
	ensure_xf :: proc(ctx: ^Context, xf: r.Xform, done: ^bool, out: ^i32) {
		if !done^ {
			out^ = intern_xform(ctx, xf)
			done^ = true
		}
	}

	cur_run_color := col
	cur_run_size := size
	run_start := i32(len(cl.glyphs))
	for li in 0..<len(lines) {
		ln := lines[li]
		line_x := f32(rect.x) + (f32(rect.w) - ln.width) * align_factor(style.text_align.x)
		line_y := block_y + f32(li) * line_h +
			(line_h - (mets.ascent + mets.descent)) * 0.5 + mets.ascent
		line_baseline := line_y - f32(rect.y)
		pen_x := line_x
		for gidx in ln.start..<ln.end {
			g := run.glyphs[gidx]
			gc := span_tint(spans, g.cluster, col, alpha, &span_cursor)
			if te.sel_lo < te.sel_hi && te.sel_text_color != 0 {
				b := i32(g.cluster)
				if b >= te.sel_lo && b < te.sel_hi {
					gc = r.with_alpha(r.packed_srgb(u32(te.sel_text_color)), alpha)
				}
			}
			gs := g.size_px > 0 ? g.size_px : size
			if gc != cur_run_color || gs != cur_run_size {
				ensure_xf(ctx, xf, &xf_done, &xf_idx)
				close_run(ctx, cl, run_start, cur_run_color, cur_run_size, line_baseline, line_h, rect, clip_idx, xf_idx)
				run_start = i32(len(cl.glyphs))
				cur_run_color = gc
				cur_run_size = gs
			}
			emit_glyph(ctx, cache, g, gs, round_f32(pen_x), round_f32(line_y), hinted)
			pen_x += g.advance
		}
		if ln.ellipsis {
			if cur_run_color != col || cur_run_size != size {
				ensure_xf(ctx, xf, &xf_done, &xf_idx)
				close_run(ctx, cl, run_start, cur_run_color, cur_run_size, line_baseline, line_h, rect, clip_idx, xf_idx)
				run_start = i32(len(cl.glyphs))
				cur_run_color = col
				cur_run_size = size
			}
			emit_ellipsis(ctx, cache, ell_run, size, pen_x, line_y, col, hinted)
		}
		ensure_xf(ctx, xf, &xf_done, &xf_idx)
		close_run(ctx, cl, run_start, cur_run_color, cur_run_size, line_baseline, line_h, rect, clip_idx, xf_idx)
		run_start = i32(len(cl.glyphs))
	}
}

// Text_Seg is one wrapped visual row of a shaped run: byte range
// [start, sel_end) (sel_end includes trailing spaces the visible
// range trims), the width where its last glyph ends, and the byte
// offset where visible text ends.
Text_Seg :: struct {
	start:   i32,
	vis_end: i32, // trailing spaces trimmed for drawing
	sel_end: i32,
	width:   f32, // advance sum over [start, sel_end)
}

// text_segments wraps a shaped run at max_w via the shared chiib:text
// line breaker (`mode` selects .Word / .Char / .None). Returns segments;
// caller owns the slice.
text_segments :: proc(run: t.Shaped_Run, text_str: string, max_w: f32, mode: Wrap_Mode = .Word, allocator := context.allocator) -> []Text_Seg {
	Col :: struct {
		out: [dynamic]Text_Seg,
	}
	col := Col{out = make([dynamic]Text_Seg, 0, 4, allocator)}
	if len(run.glyphs) == 0 && len(text_str) == 0 { return col.out[:] }
	aw := max_w
	if aw <= 0 { aw = run.width }
	sink :: proc(sp: t.Line_Span, user: rawptr) {
		c := cast(^Col)user
		append(&c.out, Text_Seg{
			start   = i32(sp.byte_start),
			vis_end = i32(sp.vis_byte_end),
			sel_end = i32(sp.byte_end),
			width   = sp.width,
		})
	}
	t.break_lines_each(run, text_str, aw, 0, mode, sink, &col)
	return col.out[:]
}

// run_caret_x returns the x of byte `byte_off` within the segment
// starting at seg_start: sum of advances of glyphs whose cluster is
// in [seg_start, byte_off). Bytes inside a cluster snap to the next
// boundary (a byte at or after a cluster start counts that cluster
// only when byte_off is past its start).
run_caret_x :: proc(run: t.Shaped_Run, seg_start, byte_off: i32) -> f32 {
	x: f32 = 0
	for g in run.glyphs {
		c := i32(g.cluster)
		if c < seg_start { continue }
		if c >= byte_off { break }
		x += g.advance
	}
	return x
}

// run_byte_at_x returns the byte nearest x (line-relative, segment
// starting at seg_start) by the midpoint rule over cluster advances.
// Multi-glyph clusters (base + combining marks) are grouped before
// the midpoint test.
run_byte_at_x :: proc(run: t.Shaped_Run, seg_start: i32, x: f32, seg_sel_end: i32) -> i32 {
	pen: f32 = 0
	last := seg_sel_end
	gi := 0
	for gi < len(run.glyphs) {
		g := run.glyphs[gi]
		c := i32(g.cluster)
		if c < seg_start { gi += 1; continue }
		if c >= seg_sel_end { break }
		cluster_adv: f32 = 0
		gj := gi
		for gj < len(run.glyphs) && i32(run.glyphs[gj].cluster) == c {
			cluster_adv += run.glyphs[gj].advance
			gj += 1
		}
		if x < pen + cluster_adv * 0.5 { return c }
		pen += cluster_adv
		if gj < len(run.glyphs) {
			last = i32(run.glyphs[gj].cluster)
		} else {
			last = seg_sel_end
		}
		gi = gj
	}
	return last
}

// mark_range binary-searches the node-sorted text_marks for `idx`.
mark_range :: proc(tt: ^Frame_Tree, idx: i32) -> (lo, hi: int) {
	ms := tt.text_marks
	l, h := 0, len(ms)
	for l < h {
		mid := (l + h) / 2
		if ms[mid].node < idx { l = mid + 1 } else { h = mid }
	}
	lo = l
	h = len(ms)
	for l < h {
		mid := (l + h) / 2
		if ms[mid].node <= idx { l = mid + 1 } else { h = mid }
	}
	return lo, l
}

// emit_bands emits mark and selection band rects behind a text node.
// Bands consume the same wrapped/drawn line layout and alignment as the
// glyphs, so band edges cannot drift from glyph placement.
emit_bands :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, te: ^Text_Extra, run: ^t.Shaped_Run, lines: []Text_Line_Layout, rect: Rect, block_y, line_h: f32, style: Text_Style, alpha: f32, clip_idx: i32, xf: r.Xform) {
	cl := &ctx.cmds
	mlo, mhi := mark_range(tt, idx)
	has_marks := mlo < mhi
	has_sel := te.sel_lo < te.sel_hi && te.sel_color != 0
	if !has_marks && !has_sel { return }
	xf_idx := r.NO_XFORM
	any_emitted := false
	emit_band :: proc(ctx: ^Context, cl: ^r.CmdList, x0, x1, y, h: f32, col: r.Color, clip_idx: i32, xf_idx: i32) {
		if x1 <= x0 || h <= 0 { return }
		payload := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = col})
		bcmd := r.Cmd{
			tag = .Rect, blend = .Over, coverage = .Analytic,
			clip_idx = clip_idx, payload = payload,
			rect = {x0, y, x1 - x0, h},
		}
		if xf_idx >= 0 { r.cmd_set_xform(&bcmd, xf_idx) }
		r.cmdlist_emit(cl, bcmd)
	}
	for si in 0..<len(lines) {
		ln := lines[si]
		y := block_y + f32(si) * line_h
		base_x := f32(rect.x) + (f32(rect.w) - ln.width) * align_factor(style.text_align.x)
		if has_marks {
			for mi in mlo..<mhi {
				m := tt.text_marks[mi]
				lo := max(m.lo, ln.byte_start)
				hi := min(m.hi, ln.byte_end)
				if hi <= lo { continue }
				if !any_emitted { xf_idx = intern_xform(ctx, xf); any_emitted = true }
				x0 := base_x + run_caret_x(run^, ln.byte_start, lo)
				x1 := base_x + run_caret_x(run^, ln.byte_start, hi)
				col := r.Color{m.color[0], m.color[1], m.color[2], m.color[3] * alpha}
				emit_band(ctx, cl, x0, x1, y, line_h, col, clip_idx, xf_idx)
			}
		}
		if has_sel {
			lo := max(te.sel_lo, ln.byte_start)
			hi := min(te.sel_hi, ln.byte_end)
			if hi > lo {
				if !any_emitted { xf_idx = intern_xform(ctx, xf); any_emitted = true }
				x0 := base_x + run_caret_x(run^, ln.byte_start, lo)
				x1 := base_x + run_caret_x(run^, ln.byte_start, hi)
				col := r.with_alpha(r.packed_srgb(u32(te.sel_color)), alpha)
				emit_band(ctx, cl, x0, x1, y, line_h, col, clip_idx, xf_idx)
			}
		}
	}
}

// emit_ellipsis places the shaped U+2026 run at the current pen position
// (the walk truncates the last fitting line here). If the ellipsis itself
// fails to rasterize, degradation is counted like any glyph.
emit_ellipsis :: proc(ctx: ^Context, cache: ^t.Cache, run: t.Shaped_Run, size: f32, x, baseline: f32, col: r.Color, hinted: bool) {
	rx := round_f32(x)
	rb := round_f32(baseline)
	for g in run.glyphs {
		entry, err := t.rasterize_glyph(cache, g.face, g.glyph_index, size, hinted)
		if err != .None {
			ctx.glyph_dropped += 1
			continue
		}
		append(&ctx.cmds.glyphs, r.Glyph_Inst{
			glyph_index = g.glyph_index,
			face = u32(g.face),
			atlas = {entry.rect.x, entry.rect.y, entry.rect.w, entry.rect.h},
			advance = g.advance,
			offset = {rx + g.x_offset + f32(entry.left), rb - f32(entry.top) - g.y_offset},
			cluster = g.cluster,
			is_color = entry.color,
		})
	}
}

round_f32 :: proc(v: f32) -> f32 {
	if !(v == v) { return 0 }
	vc := clamp(v, -16777216.0, 16777216.0)
	i := int(vc)
	f := vc - f32(i)
	if f >= 0.5 { i += 1 }
	if f < -0.5 { i -= 1 }
	return f32(i)
}

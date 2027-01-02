package ui

// Hit testing, clip intersection, z/depth priority, and polygon/path containment.

import rr "chiib:render"

// node_hit_pos maps window-space `pos` through the inverse of `idx`'s
// accumulated paint transform (ancestor + own `Has_Walk_Decor` transforms).
// Fast-paths to `pos` when the tree has no walk decors or no decorated
// ancestor, keeping hit-testing aligned with `paint_scale` / `squish` /
// `rotation` / `paint_offset` during animations (e.g. smooth graph zoom).
node_hit_pos :: proc(pt: ^Frame_Tree, idx: i32, pos: Vec2) -> Vec2 {
	if len(pt.walk_decor) == 0 || idx < 0 || int(idx) >= len(pt.nodes) { return pos }
	chain: [32]i32
	n_chain := 0
	cur := idx
	for cur >= 0 && int(cur) < len(pt.nodes) {
		if node_flag(&pt.nodes[cur], .Has_Walk_Decor) {
			if n_chain < len(chain) {
				chain[n_chain] = cur
				n_chain += 1
			}
		}
		cur = pt.nodes[cur].parent
	}
	if n_chain == 0 { return pos }
	xf := rr.xform_identity()
	for ci := n_chain - 1; ci >= 0; ci -= 1 {
		nx := node_paint_xform(pt, chain[ci])
		if !rr.xform_is_identity(nx) {
			xf = rr.xform_compose(xf, nx)
		}
	}
	if rr.xform_is_identity(xf) { return pos }
	det := xf.a * xf.d - xf.b * xf.c
	if det > -1e-9 && det < 1e-9 { return pos }
	px := f32(pos.x) - xf.tx
	py := f32(pos.y) - xf.ty
	lx := (xf.d * px - xf.b * py) / det
	ly := (-xf.c * px + xf.a * py) / det
	return {Px(lx), Px(ly)}
}

// hit_claimant: topmost (z, depth, preorder-index) eligible box at pos
// in the previous tree. Eligible = clickable header bit or Hit_Stop.
hit_claimant :: proc(ctx: ^Context, pt: ^Frame_Tree, pos: Vec2) -> (u64, i32) {
	best_key: u64 = 0
	best_node: i32 = -1
	i := 0
	for i < len(pt.nodes) {
		n := &pt.nodes[i]
		hdr := pt.decl[i].header
		hit_mode := Hit_Mode(u8((hdr >> 13) & 3))
		if hit_mode == .Ignore {
			// .Ignore excludes the entire subtree
			if pt.ends[i] > i32(i) {
				i = int(pt.ends[i])
				continue
			}
			i += 1
			continue
		}
		if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || n.key == 0 || hit_mode == .Pass {
			i += 1
			continue
		}
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hit_mode != .Stop {
			i += 1
			continue
		}
		lpos := node_hit_pos(pt, i32(i), pos)
		if !inline_node_point_hit(pt, i32(i), lpos) {
			i += 1
			continue
		}
		if !path_extra_hits(pt, i32(i), lpos) { i += 1; continue }
		if node_clipped_at(pt, i32(i), pos, false) { i += 1; continue }
		if hit_node_beats(pt, i32(i), best_node) {
			best_key = n.key
			best_node = i32(i)
		}
		i += 1
	}
	// Defended manual regions (signal_in) claim in their owner's priority.
	for reg in ctx.regions_prev {
		if reg.key == 0 { continue }
		if pos.x < reg.rect.x || pos.y < reg.rect.y || pos.x >= reg.rect.x + reg.rect.w || pos.y >= reg.rect.y + reg.rect.h { continue }
		ridx, rok := lookup_prev(ctx, reg.key)
		if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
		rn := &pt.nodes[ridx]
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) || rn.key == 0 { continue }
		rhdr := pt.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		if hit_node_beats(pt, ridx, best_node) {
			best_key = rn.key
			best_node = ridx
		}
	}
	return best_key, best_node
}

// hit_node_beats reports whether `cand` outranks `best` in paint/hit order,
// respecting Isolate_Z stacking-context boundaries when present.
@(private = "file")
hit_node_beats :: proc(pt: ^Frame_Tree, cand, best: i32) -> bool {
	if best < 0 { return true }
	ea := cand
	eb := best
	if pt.has_isolate_z {
		ea = hit_stacking_rep(pt, cand, best)
		eb = hit_stacking_rep(pt, best, cand)
	}
	za := u32(pt.zs[ea])
	zb := u32(pt.zs[eb])
	if za != zb { return za > zb }
	la := node_level(pt, ea)
	lb := node_level(pt, eb)
	if la != lb { return la > lb }
	da := node_depth(pt, ea)
	db := node_depth(pt, eb)
	if da != db { return da > db }
	return ea > eb
}

// hit_stacking_rep returns the highest Isolate_Z ancestor of `node` that does
// not contain `other` (or `node` itself if no such boundary separates them).
@(private = "file")
hit_stacking_rep :: proc(pt: ^Frame_Tree, node, other: i32) -> i32 {
	rep := node
	cur := pt.nodes[node].parent
	for cur >= 0 {
		if node_flag(&pt.nodes[cur], .Isolate_Z) {
			end := pt.ends[cur]
			if end < 0 { end = cur + 1 }
			if other < cur || other >= end {
				rep = cur
			} else {
				break
			}
		}
		cur = pt.nodes[cur].parent
	}
	return rep
}

// point_in_polygon tests `pt` against a closed polygon in node-local
// points (origin is the node rect's xy). Even_Odd uses crossing parity;
// Nonzero uses the winding number. When `starts` is provided, each subpath
// closes against its own start index with no bridging edge between subpaths.
point_in_polygon :: proc(pt: Vec2, pts: []Vec2, origin: Vec2, rule: rr.Path_Fill_Rule, starts: []i32 = nil) -> bool {
	n := len(pts)
	if n < 3 { return false }
	px := f32(pt.x - origin.x)
	py := f32(pt.y - origin.y)
	eval_subpath :: proc(pts: []Vec2, s, e: int, px, py: f32, rule: rr.Path_Fill_Rule, inside: ^bool, winding: ^int) {
		if e - s < 3 { return }
		if rule == .Even_Odd {
			j := e - 1
			for i in s..<e {
				ax := f32(pts[i].x)
				ay := f32(pts[i].y)
				bx := f32(pts[j].x)
				by := f32(pts[j].y)
				if (ay > py) != (by > py) {
					xint := ax + (py - ay) * (bx - ax) / (by - ay)
					if px < xint { inside^ = !inside^ }
				}
				j = i
			}
			return
		}
		j := e - 1
		for i in s..<e {
			ax := f32(pts[i].x)
			ay := f32(pts[i].y)
			bx := f32(pts[j].x)
			by := f32(pts[j].y)
			if ay <= py {
				if by > py {
					cross := (bx - ax) * (py - ay) - (px - ax) * (by - ay)
					if cross > 0 { winding^ += 1 }
				}
			} else {
				if by <= py {
					cross := (bx - ax) * (py - ay) - (px - ax) * (by - ay)
					if cross < 0 { winding^ -= 1 }
				}
			}
			j = i
		}
	}
	inside := false
	winding := 0
	if len(starts) == 0 {
		eval_subpath(pts, 0, n, px, py, rule, &inside, &winding)
	} else {
		for si in 0..<len(starts) {
			s := clamp(int(starts[si]), 0, n)
			e := n
			if si + 1 < len(starts) { e = clamp(int(starts[si + 1]), s, n) }
			eval_subpath(pts, s, e, px, py, rule, &inside, &winding)
		}
	}
	return rule == .Even_Odd ? inside : winding != 0
}

node_level :: proc(t: ^Frame_Tree, idx: i32) -> u32 {
	return node_flag(&t.nodes[idx], .Level_Lift) ? 1 : 0
}

node_depth :: proc(t: ^Frame_Tree, idx: i32) -> i32 {
	d: i32 = 0
	cur := idx
	for cur >= 0 && t.nodes[cur].parent >= 0 {
		d += 1
		cur = t.nodes[cur].parent
	}
	return d
}

// pointer_drag_slop returns the drag threshold in physical px: 8 dp for
// touch and 4 dp for mouse/pen.
pointer_drag_slop :: proc(ctx: ^Context, kind: Pointer_Kind) -> f32 {
	scale := ctx.scale
	base: f32 = 4.0
	if kind == .Touch { base = 8.0 }
	return base * scale
}

// grab_update_drag latches the drag slop once the pointer travels past its
// kind's threshold from the press origin.
grab_update_drag :: proc(ctx: ^Context) {
	if !ctx.grab_active || ctx.grab_dragged { return }
	slop := pointer_drag_slop(ctx, ctx.grab_pointer_kind)
	dx := f32(ctx.mouse.x - ctx.grab_origin.x)
	dy := f32(ctx.mouse.y - ctx.grab_origin.y)
	if dx * dx + dy * dy >= slop * slop {
		ctx.grab_dragged = true
		ctx.grab_drag_started = true
	}
}

// box_hits reports whether `pos` (window-local physical px) hits `key`'s
// exposed surface in the last solved tree (previous frame during build,
// completed current frame between end_frame and the next begin_frame —
// e.g., shell on_app_event). Respects clip ancestors, path polygons,
// float stamp clips, z-occlusion (including clickable children), and
// Disabled/Inert_Pointer flags.
box_hits :: proc(ctx: ^Context, key: u64, pos: Vec2) -> bool {
	return box_hits_impl(ctx, key, pos, false)
}

// subtree_hits is box_hits for container regions (such as drop targets):
// non-floating descendants of `key` count as part of `key` rather than
// occluders, while external higher-priority boxes and floating overlays
// still occlude it.
subtree_hits :: proc(ctx: ^Context, key: u64, pos: Vec2) -> bool {
	return box_hits_impl(ctx, key, pos, true)
}

@(private = "file")
last_solved_node :: proc(ctx: ^Context, key: u64) -> (tree: ^Frame_Tree, idx: i32, regions: []Signal_Region, use_prev: bool, ok: bool) {
	if ctx == nil || key == 0 { return nil, -1, nil, false, false }
	use_prev = ctx.in_frame
	if use_prev {
		tree = prev_tree(ctx)
		idx, ok = lookup_prev(ctx, key)
		regions = ctx.regions_prev[:]
	} else {
		tree = cur_tree(ctx)
		idx, ok = lookup_cur(ctx, key)
		regions = ctx.regions_building[:]
	}
	return tree, idx, regions, use_prev, ok
}

@(private = "file")
box_hits_impl :: proc(ctx: ^Context, key: u64, pos: Vec2, skip_descendants: bool) -> bool {
	tree, idx, regions, use_prev, ok := last_solved_node(ctx, key)
	if !ok { return false }
	n := &tree.nodes[idx]
	if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { return false }
	return point_hits_prev_node(ctx, tree, idx, pos) && !press_shadowed_in(ctx, tree, idx, pos, regions, use_prev, skip_descendants)
}

// box_rect_contains tests whether `pos` (window-local physical px) falls
// inside `local_rect` relative to `key`'s last solved rect, without
// occlusion awareness (optional effective clip clamp when `clip` is true).
box_rect_contains :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	tree, idx, _, _, ok := last_solved_node(ctx, key)
	if !ok { return false }
	if node_flag(&tree.nodes[idx], .Hidden) { return false }
	r := tree.rects[idx]
	win_r := Rect{r.x + local_rect.x, r.y + local_rect.y, local_rect.w, local_rect.h}
	if clip {
		if c, has_c := prev_node_effective_clip(tree, idx); has_c {
			win_r = rect_intersect(win_r, c)
		}
	}
	return point_in_rect(pos, win_r)
}

@(private = "file")
box_rect_hits_impl :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip: bool, skip_descendants: bool) -> bool {
	tree, idx, regions, use_prev, ok := last_solved_node(ctx, key)
	if !ok { return false }
	n := &tree.nodes[idx]
	if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { return false }
	hdr := tree.decl[idx].header
	hit_mode := Hit_Mode((hdr >> 13) & 3)
	if hit_mode == .Ignore || hit_mode == .Pass { return false }
	r := tree.rects[idx]
	win_r := Rect{r.x + local_rect.x, r.y + local_rect.y, local_rect.w, local_rect.h}
	if clip {
		if c, has_c := prev_node_effective_clip(tree, idx); has_c {
			win_r = rect_intersect(win_r, c)
		}
	}
	if !point_in_rect(pos, win_r) { return false }
	return !press_shadowed_in(ctx, tree, idx, pos, regions, use_prev, skip_descendants)
}

// box_rect_hits tests `local_rect` relative to `key`'s last solved rect
// with surface occlusion (clickable children inside `key` occlude it).
box_rect_hits :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	return box_rect_hits_impl(ctx, key, local_rect, pos, clip, false)
}

// subtree_rect_hits tests `local_rect` relative to `key`'s last solved
// rect with subtree occlusion (non-floating children count as part of
// `key`; external higher-priority boxes and floating overlays occlude).
subtree_rect_hits :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	return box_rect_hits_impl(ctx, key, local_rect, pos, clip, true)
}

// rect_hits tests a window-local physical-px `rect` at `pos` with
// occlusion awareness: rejects when any non-disabled, non-pointer-inert
// clickable/.Stop node (or signal_in region) with z > `z` covers `pos`.
// For window-local tests without occlusion, use point_in_rect(pos, rect).
rect_hits :: proc(ctx: ^Context, rect: Rect, pos: Vec2, z: u8 = 0) -> bool {
	if !point_in_rect(pos, rect) { return false }
	if ctx == nil { return true }
	use_prev := ctx.in_frame
	tree := use_prev ? prev_tree(ctx) : cur_tree(ctx)
	regions := use_prev ? ctx.regions_prev[:] : ctx.regions_building[:]
	for j in 0..<len(tree.nodes) {
		n := &tree.nodes[j]
		if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
		if tree.zs[j] <= z { continue }
		hdr := tree.decl[j].header
		hmode := Hit_Mode((hdr >> 13) & 3)
		if hmode == .Ignore || hmode == .Pass { continue }
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hmode != .Stop { continue }
		if point_hits_prev_node(ctx, tree, i32(j), pos) { return false }
	}
	for reg in regions {
		if reg.key == 0 { continue }
		if !point_in_rect(pos, reg.rect) { continue }
		ridx: i32
		rok: bool
		if use_prev {
			ridx, rok = lookup_prev(ctx, reg.key)
		} else {
			ridx, rok = lookup_cur(ctx, reg.key)
		}
		if !rok || ridx < 0 || int(ridx) >= len(tree.nodes) { continue }
		rn := &tree.nodes[ridx]
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
		if tree.zs[ridx] <= z { continue }
		rhdr := tree.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		return false
	}
	return true
}

@(private = "file")
path_extra_hits :: proc(pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	n := &pt.nodes[idx]
	if n.extra_idx < 0 || int(n.extra_idx) >= len(pt.extras) { return true }
	e := &pt.extras[n.extra_idx]
	if e.kind != .Path { return true }
	pe := &e.data.(Path_Extra)
	if pe.pts_off < 0 || pe.pts_cnt <= 0 || int(pe.pts_off) + int(pe.pts_cnt) > len(pt.path_pts) {
		return false
	}
	pts := pt.path_pts[int(pe.pts_off):int(pe.pts_off) + int(pe.pts_cnt)]
	starts: []i32
	if pe.starts_cnt > 0 && pe.starts_off >= 0 && int(pe.starts_off) + int(pe.starts_cnt) <= len(pt.path_starts) {
		starts = pt.path_starts[int(pe.starts_off):int(pe.starts_off) + int(pe.starts_cnt)]
	}
	rule := rr.Path_Fill_Rule(pe.packed & 3)
	r := pt.rects[idx]
	return point_in_polygon(pos, pts, Vec2{r.x, r.y}, rule, starts)
}

// node_clipped_at walks ancestor clips (respecting float stamp_clip).
// Returns true if `pos` is clipped out (or an ancestor has Hit_Mode.Ignore
// when `check_ignore` is true).
@(private = "file")
node_clipped_at :: proc(pt: ^Frame_Tree, idx: i32, pos: Vec2, check_ignore: bool) -> bool {
	n := &pt.nodes[idx]
	anc := n.parent
	if node_flag(n, .Floating) {
		pd := node_pos_decor(pt, idx)
		anc = pd != nil ? pd.stamp_clip : -1
	}
	for anc >= 0 && int(anc) < len(pt.nodes) {
		an := &pt.nodes[anc]
		if node_flag(an, .Floating) {
			pd := node_pos_decor(pt, anc)
			anc = pd != nil ? pd.stamp_clip : -1
			continue
		}
		ahdr := pt.decl[anc].header
		if check_ignore && Hit_Mode((ahdr >> 13) & 3) == .Ignore { return true }
		cmode := Clip_Mode((ahdr >> 15) & 3)
		if (cmode == .Local || cmode == .Bound) && !point_in_rect(node_hit_pos(pt, anc, pos), pt.rects[anc]) {
			return true
		}
		anc = an.parent
	}
	return false
}

// point_hits_prev_node answers whether `pos` hits a previous-frame node:
// rect, ancestor clips (float stamp_clip included), Hit_Mode (Ignore/Pass
// reject), and path polygon silhouette.
point_hits_prev_node :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	_ = ctx
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	n := &pt.nodes[idx]
	if n.key == 0 { return false }
	hdr := pt.decl[idx].header
	hit_mode := Hit_Mode((hdr >> 13) & 3)
	if hit_mode == .Ignore || hit_mode == .Pass { return false }
	lpos := node_hit_pos(pt, idx, pos)
	if !inline_node_point_hit(pt, idx, lpos) { return false }
	if !path_extra_hits(pt, idx, lpos) { return false }
	return !node_clipped_at(pt, idx, pos, true)
}

@(private = "file")
node_priority_gt :: proc(pt: ^Frame_Tree, a, b: i32) -> bool {
	az := u32(pt.zs[a])
	bz := u32(pt.zs[b])
	if az != bz { return az > bz }
	al := node_level(pt, a)
	bl := node_level(pt, b)
	if al != bl { return al > bl }
	ad := node_depth(pt, a)
	bd := node_depth(pt, b)
	if ad != bd { return ad > bd }
	return a > b
}

// press_shadowed reports whether a clickable/Stop box, or a defended
// signal_in region, with higher (z, depth, preorder) covers `pos`.
// Uses an O(1) per-frame cache for the topmost hit node at `pos`.
press_shadowed :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	if !ctx.hover_top_valid || ctx.hover_top_pos != pos {
		top: i32 = -1
		for j in 0..<len(pt.nodes) {
			n := &pt.nodes[j]
			if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
			hdr := pt.decl[j].header
			hmode := Hit_Mode((hdr >> 13) & 3)
			if hmode == .Ignore || hmode == .Pass { continue }
			clickable := (hdr & (1 << 12)) != 0
			if !clickable && hmode != .Stop { continue }
			if top >= 0 && !node_priority_gt(pt, i32(j), top) { continue }
			if point_hits_prev_node(ctx, pt, i32(j), pos) { top = i32(j) }
		}
		for reg in ctx.regions_prev {
			if reg.key == 0 || !point_in_rect(pos, reg.rect) { continue }
			ridx, rok := lookup_prev(ctx, reg.key)
			if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
			rn := &pt.nodes[ridx]
			if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
			rhdr := pt.decl[ridx].header
			rhit := Hit_Mode((rhdr >> 13) & 3)
			if rhit == .Ignore || rhit == .Pass { continue }
			rclick := (rhdr & (1 << 12)) != 0
			if !rclick && rhit != .Stop { continue }
			if top < 0 || node_priority_gt(pt, ridx, top) { top = ridx }
		}
		ctx.hover_top_valid = true
		ctx.hover_top_pos = pos
		ctx.hover_top_node = top
	}
	top := ctx.hover_top_node
	return top >= 0 && top != idx && node_priority_gt(pt, top, idx)
}

@(private = "package")
press_shadowed_in :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2, regions: []Signal_Region, use_prev: bool, skip_descendants: bool) -> bool {
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	sub_end := pt.ends[idx]
	for j in 0..<len(pt.nodes) {
		if i32(j) == idx { continue }
		n := &pt.nodes[j]
		if skip_descendants && sub_end > idx && i32(j) > idx && i32(j) < sub_end && !node_flag(n, .Floating) { continue }
		if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
		hdr := pt.decl[j].header
		hmode := Hit_Mode((hdr >> 13) & 3)
		if hmode == .Ignore || hmode == .Pass { continue }
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hmode != .Stop { continue }
		if !node_priority_gt(pt, i32(j), idx) { continue }
		if point_hits_prev_node(ctx, pt, i32(j), pos) { return true }
	}
	for reg in regions {
		if reg.key == 0 || reg.key == pt.nodes[idx].key { continue }
		if pos.x < reg.rect.x || pos.y < reg.rect.y || pos.x >= reg.rect.x + reg.rect.w || pos.y >= reg.rect.y + reg.rect.h { continue }
		ridx: i32
		rok: bool
		if use_prev {
			ridx, rok = lookup_prev(ctx, reg.key)
		} else {
			ridx, rok = lookup_cur(ctx, reg.key)
		}
		if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
		rn := &pt.nodes[ridx]
		if skip_descendants && sub_end > idx && ridx > idx && ridx < sub_end && !node_flag(rn, .Floating) { continue }
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
		rhdr := pt.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		if node_priority_gt(pt, ridx, idx) { return true }
	}
	return false
}

@(private = "package")
rect_intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

@(private = "package")
prev_node_effective_clip :: proc(pt: ^Frame_Tree, idx: i32) -> (Rect, bool) {
	have := false
	acc: Rect
	apply :: proc(acc: ^Rect, have: ^bool, r: Rect) {
		if !have^ {
			acc^ = r
			have^ = true
			return
		}
		acc^ = rect_intersect(acc^, r)
	}
	hdr := pt.decl[idx].header
	mode := Clip_Mode((hdr >> 15) & 3)
	if mode == .Local || mode == .Bound { apply(&acc, &have, pt.rects[idx]) }
	anc := pt.nodes[idx].parent
	if node_flag(&pt.nodes[idx], .Floating) {
		if pd := node_pos_decor(pt, idx); pd != nil { anc = pd.stamp_clip } else { anc = -1 }
	}
	for anc >= 0 && int(anc) < len(pt.nodes) {
		an := &pt.nodes[anc]
		if node_flag(an, .Floating) {
			if pd := node_pos_decor(pt, anc); pd != nil { anc = pd.stamp_clip; continue } else { break }
		}
		ahdr := pt.decl[anc].header
		cmode := Clip_Mode((ahdr >> 15) & 3)
		if cmode == .Local || cmode == .Bound { apply(&acc, &have, pt.rects[anc]) }
		anc = an.parent
	}
	return acc, have
}


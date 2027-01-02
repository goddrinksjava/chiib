package ui

import "core:mem"
import "core:time"
import t "chiib:text"

// Four-pass layout: intrinsic widths (inside-out) -> final
// widths (outside-in) -> intrinsic heights at final widths -> final
// heights (outside-in) -> positions. Measure is pure: no pass writes
// another pass's outputs.

// Layout_Ctx carries the per-pass container cursor and solved root
// bounds so container params are fetched once per container per pass
// (declaration/preorder order == ascending node index).
Layout_Ctx :: struct {
	ctx:             ^Context,
	t:               ^Frame_Tree,
	ccursor:         int,
	root:            i32,
	win:             Rect,
	sticky_active:   bool,
	sticky_top_y:    Px,
	sticky_bottom_y: Px,
	inline_prepared: [dynamic]Inline_Prepared_Entry, // frame-allocated cache (measure_heights -> position)
	inline_prep_idx: []i32,                          // lazy per-node index into inline_prepared (-1 = none)
}

// Layout_Phase tracks the solver phase so custom-layout procs cannot
// mutate Context state during measure/place passes.
Layout_Phase :: enum u8 { Idle, Measure, Place }

Layout_Memo :: struct {
	kid:   i32,
	space: Space,
	size:  Vec2,
}

Layout_Forced :: struct {
	kid:   i32,
	size:  Vec2,
	has_x: bool,
	has_y: bool,
}

layout_mutation_blocked :: proc(ctx: ^Context) -> bool {
	if ctx.layout_phase == .Idle { return false }
	record_error(ctx, .Layout_Contract)
	return true
}

// layout_entry_for returns the node's Layout_Entry (t.layouts sorted by
// node), or nil when the node has no custom layout proc.
layout_entry_for :: proc(t: ^Frame_Tree, idx: i32) -> ^Layout_Entry {
	lo, hi := 0, len(t.layouts)
	for lo < hi {
		mid := (lo + hi) / 2
		if t.layouts[mid].node < idx { lo = mid + 1 } else { hi = mid }
	}
	if lo < len(t.layouts) && t.layouts[lo].node == idx { return &t.layouts[lo] }
	return nil
}

layout_kids_contains :: proc(kids: []i32, kid: i32) -> bool {
	for k in kids { if k == kid { return true } }
	return false
}

layout_space_equal :: proc(a, b: Space) -> bool {
	if a.avail.x != b.avail.x || a.avail.y != b.avail.y ||
	   a.has_forced_x != b.has_forced_x || a.has_forced_y != b.has_forced_y { return false }
	if a.has_forced_x && a.forced.x != b.forced.x { return false }
	if a.has_forced_y && a.forced.y != b.forced.y { return false }
	return true
}

layout_forced_for :: proc(ctx: ^Context, kid: i32) -> (Layout_Forced, bool) {
	for f in ctx.layout_forced {
		if f.kid == kid { return f, true }
	}
	return {}, false
}

solve :: proc(ctx: ^Context) {
	t := cur_tree(ctx)
	clear(&t.kid_scratch)
	// pre-size: bump appends must never reallocate mid-solve (ancestor
	// frames hold kids slices into this backing store)
	reserve(&t.kid_scratch, len(t.nodes) + 64)
	if len(t.nodes) == 0 { return }
	clear(&ctx.layout_memo)
	clear(&ctx.layout_forced)
	resize(&ctx.layout_depth, len(t.nodes))
	for i in 0..<len(ctx.layout_depth) { ctx.layout_depth[i] = 0 }
	resize(&ctx.layout_placed, len(t.nodes))
	for i in 0..<len(ctx.layout_placed) { ctx.layout_placed[i] = false }
	ctx.layout_phase = .Idle
	ctx.layout_active_node = -1
	ctx.layout_active_kids = nil
	ctx.layout_lctx = nil
	defer {
		ctx.layout_phase = .Idle
		ctx.layout_active_node = -1
		ctx.layout_active_kids = nil
		ctx.layout_lctx = nil
	}
	if find_root(t) < 0 {
		record_error(ctx, .Layout_Contract)
		return
	}
	avail := ctx.avail
	s := Layout_Ctx{ctx = ctx, t = t, root = 0}
	ctx.layout_lctx = &s
	first_solved := false
	for root: i32 = 0; int(root) < len(t.nodes); {
		if t.nodes[root].parent != -1 {
			root += 1
			continue
		}
		s.root = root
		ctx.layout_phase = .Measure
		when CHIIB_INSPECT {
			m_tok := profile_pass_begin(ctx, .Measure, "measure")
			m_t0 := time.tick_now()
		}
		s.ccursor = 0
		measure_widths(&s, root, avail.x, true)
		s.ccursor = 0
		assign_widths(&s, root)
		s.ccursor = 0
		measure_heights(&s, root, avail.y, true)
		s.ccursor = 0
		assign_heights(&s, root)
		when CHIIB_INSPECT {
			ctx.pass_timings.measure_us += u32(max(i64(time.tick_since(m_t0)) / i64(time.Microsecond), 0))
			profile_span_end(ctx, m_tok)
		}
		if !first_solved && !is_float_node(t, root) {
			s.win = Rect{0, 0, t.sizes[root].x, t.sizes[root].y}
			first_solved = true
		} else {
			s.win = Rect{0, 0, avail.x, avail.y}
		}
		ctx.layout_phase = .Place
		when CHIIB_INSPECT {
			s_tok := profile_pass_begin(ctx, .Solve, "solve")
			s_t0 := time.tick_now()
		}
		s.ccursor = 0
		if is_float_node(t, root) {
			fp := float_place_child(&s, root, -1)
			position(&s, root, fp.x, fp.y)
		} else {
			position(&s, root, 0, 0)
		}
		when CHIIB_INSPECT {
			ctx.pass_timings.solve_us += u32(max(i64(time.tick_since(s_t0)) / i64(time.Microsecond), 0))
			profile_span_end(ctx, s_tok)
		}
		end := t.ends[root]
		root = end > root ? end : root + 1
	}
	sort_inline_frags(t)
}

// layout_invoke runs a custom container's Layout_Proc for one pass with
// the capability-scoped callbacks, restoring the surrounding active
// state (nested containers and measure-subtree solves nest cleanly).
layout_invoke :: proc(ctx: ^Context, t: ^Frame_Tree, idx: i32, lpe: ^Layout_Entry, pass: Layout_Pass, space: Space, kids: []i32) -> Layout_Result {
	if lpe == nil || lpe.layout_proc == nil { return {} }
	if idx < 0 || int(idx) >= len(ctx.layout_depth) {
		record_error(ctx, .Layout_Contract)
		return {}
	}
	if ctx.layout_depth[idx] > 0 {
		record_error(ctx, .Layout_Contract)
		return {}
	}
	ctx.layout_depth[idx] += 1
	defer ctx.layout_depth[idx] -= 1
	prev_node := ctx.layout_active_node
	prev_pass := ctx.layout_active_pass
	prev_kids := ctx.layout_active_kids
	ctx.layout_active_node = idx
	ctx.layout_active_pass = pass
	ctx.layout_active_kids = kids
	res := lpe.layout_proc(ctx, idx, kids, space, pass, lpe.user, layout_measure_cb, layout_place_cb)
	ctx.layout_active_node = prev_node
	ctx.layout_active_pass = prev_pass
	ctx.layout_active_kids = prev_kids
	if !is_finite(res.size.x) || !is_finite(res.size.y) ||
	   !is_finite(res.content.x) || !is_finite(res.content.y) {
		record_error(ctx, .Layout_Contract)
		return {}
	}
	return res
}

layout_measure_cb :: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2 {
	t := cur_tree(ctx)
	active := ctx.layout_active_node
	if active < 0 || kid < 0 || int(kid) >= len(t.nodes) {
		record_error(ctx, .Layout_Contract)
		return {}
	}
	if t.nodes[kid].parent != active || !layout_kids_contains(ctx.layout_active_kids, kid) {
		record_error(ctx, .Layout_Contract)
		return {}
	}
	if ctx.layout_active_pass == .Place {
		if space.has_forced_x || space.has_forced_y { record_error(ctx, .Layout_Contract) }
		return t.sizes[kid]
	}
	if space.has_forced_x || space.has_forced_y {
		found := false
		for &f in ctx.layout_forced {
			if f.kid == kid {
				if space.has_forced_x {
					f.size.x = space.forced.x
					f.has_x = true
				}
				if space.has_forced_y {
					f.size.y = space.forced.y
					f.has_y = true
				}
				found = true
				break
			}
		}
		if !found {
			append(&ctx.layout_forced, Layout_Forced{
				kid = kid, size = space.forced,
				has_x = space.has_forced_x, has_y = space.has_forced_y,
			})
		}
	}
	for m in ctx.layout_memo {
		if m.kid == kid && layout_space_equal(m.space, space) { return m.size }
	}
	out: Vec2
	kd := t.decl[kid]
	if space.has_forced_x && space.has_forced_y {
		out = {
			clamp_px(space.forced.x, kd.w_min, kd.w_max),
			clamp_px(space.forced.y, kd.h_min, kd.h_max),
		}
	} else {
		out = layout_measure_subtree(ctx, t, kid, space.avail)
		if space.has_forced_x { out.x = clamp_px(space.forced.x, kd.w_min, kd.w_max) }
		if space.has_forced_y { out.y = clamp_px(space.forced.y, kd.h_min, kd.h_max) }
	}
	append(&ctx.layout_memo, Layout_Memo{kid = kid, space = space, size = out})
	return out
}

layout_place_cb :: proc(ctx: ^Context, kid: i32, pos: Vec2) {
	t := cur_tree(ctx)
	active := ctx.layout_active_node
	s := ctx.layout_lctx
	if active < 0 || ctx.layout_phase != .Place || ctx.layout_active_pass != .Place || s == nil {
		record_error(ctx, .Layout_Contract)
		return
	}
	if kid < 0 || int(kid) >= len(t.nodes) || t.nodes[kid].parent != active ||
	   !layout_kids_contains(ctx.layout_active_kids, kid) {
		record_error(ctx, .Layout_Contract)
		return
	}
	if !is_finite(pos.x) || !is_finite(pos.y) {
		record_error(ctx, .Layout_Contract)
		return
	}
	if int(kid) < len(ctx.layout_placed) && ctx.layout_placed[kid] {
		record_error(ctx, .Layout_Contract)
	} else if int(kid) < len(ctx.layout_placed) {
		ctx.layout_placed[kid] = true
	}
	cp := container_params(t, active)
	rect := t.rects[active]
	position(s, kid, rect.x + cp.pad_left + pos.x, rect.y + cp.pad_top + pos.y)
}

// layout_measure_subtree solves a kid subtree against `avail` as a
// standalone root (declared sizing resolved by the standard solver).
layout_measure_subtree :: proc(ctx: ^Context, t: ^Frame_Tree, kid: i32, avail: Vec2) -> Vec2 {
	// Advisory measurement: snapshot the subtree's solved sizes and
	// restore them afterward, so measuring never writes a kid's final
	// size directly (sizing ownership).
	end := t.ends[kid]
	if end < 0 { end = kid + 1 }
	if end > i32(len(t.nodes)) { end = i32(len(t.nodes)) }
	saved := make([dynamic]Vec2, 0, int(end - kid), frame_allocator(ctx))
	for i in int(kid)..<int(end) { append(&saved, t.sizes[i]) }
	saved_memo_len := len(ctx.layout_memo)
	forced_saved: [dynamic]Layout_Forced
	if len(ctx.layout_forced) > 0 {
		forced_saved = make([dynamic]Layout_Forced, 0, len(ctx.layout_forced), frame_allocator(ctx))
		append(&forced_saved, ..ctx.layout_forced[:])
	}
	s := Layout_Ctx{ctx = ctx, t = t, root = kid}
	prev_lctx := ctx.layout_lctx
	ctx.layout_lctx = &s
	measure_widths(&s, kid, avail.x, false)
	layout_resolve_axis(t, kid, true, avail.x)
	assign_widths(&s, kid)
	measure_heights(&s, kid, avail.y, false)
	layout_resolve_axis(t, kid, false, avail.y)
	assign_heights(&s, kid)
	out := t.sizes[kid]
	ctx.layout_lctx = prev_lctx
	for i in int(kid)..<int(end) {
		t.sizes[i] = saved[i - int(kid)]
	}
	resize(&ctx.layout_memo, saved_memo_len)
	clear(&ctx.layout_forced)
	append(&ctx.layout_forced, ..forced_saved[:])
	return out
}

layout_resolve_axis :: proc(t: ^Frame_Tree, kid: i32, horizontal: bool, avail: Px) {
	d := &t.decl[kid]
	kind := horizontal ? decl_w_kind(d^) : decl_h_kind(d^)
	val := horizontal ? d.w_value : d.h_value
	lo := horizontal ? d.w_min : d.h_min
	hi := horizontal ? d.w_max : d.h_max
	switch kind {
	case .Fill:
		if horizontal { t.sizes[kid].x = clamp_px(avail, lo, hi) } else { t.sizes[kid].y = clamp_px(avail, lo, hi) }
	case .Pct:
		v := clamp_px(Px(f32(avail) * f32(val)), lo, hi)
		if horizontal { t.sizes[kid].x = v } else { t.sizes[kid].y = v }
	case .Fixed, .Fit, .Grow, .Unset:
	}
}

find_root :: proc(t: ^Frame_Tree) -> i32 {
	// last parentless box declared wins (two roots = orphan, a
	// surprising-but-rare case handled deterministically).
	root: i32 = -1
	for i in 0..<len(t.nodes) {
		if t.nodes[i].parent == -1 { root = i32(i) }
	}
	return root
}

is_float_node :: proc(t: ^Frame_Tree, idx: i32) -> bool {
	return node_flag(&t.nodes[idx], .Floating)
}

decl_w_kind :: proc(d: Decl) -> Sizing_Kind { return Sizing_Kind(d.header & 0x7) }
decl_h_kind :: proc(d: Decl) -> Sizing_Kind { return Sizing_Kind((d.header >> 3) & 0x7) }
decl_layout :: proc(d: Decl) -> Layout_Kind { return Layout_Kind((d.header >> 17) & 0x7) }

decl_inline_align :: proc(d: Decl) -> Inline_Align { return Inline_Align((d.header >> 21) & 0x7) }

// decl_align_self decodes the 2-bit align_self plus the stretch bit.
decl_align_self :: proc(hdr: u32) -> Align_Self {
	if hdr & (1 << 20) != 0 { return .Stretch }
	return Align_Self((hdr >> 6) & 3)
}

effective_cross :: proc(t: ^Frame_Tree, kid: i32, container_cross: Align_Self) -> Align_Self {
	own := decl_align_self(t.decl[kid].header)
	if own != .Inherit { return own }
	return container_cross
}

justify_distribute :: proc(justify: Justify, leftover: Px, n: int) -> (Px, Px) {
	if n <= 0 { return 0, 0 }
	if leftover <= 0 {
		switch justify {
		case .End: return leftover, 0
		case .Center: return leftover * 0.5, 0
		case .Start, .Between, .Around, .Evenly: return 0, 0
		}
	}
	switch justify {
	case .Center: return leftover * 0.5, 0
	case .End: return leftover, 0
	case .Between:
		if n > 1 { return 0, leftover / Px(n - 1) }
		return 0, 0
	case .Around:
		extra := leftover / Px(n)
		return extra * 0.5, extra
	case .Evenly:
		extra := leftover / Px(n + 1)
		return extra, extra
	case .Start:
	}
	return 0, 0
}

align_content_distribute :: proc(mode: Align_Content, leftover: Px, n_lines: int) -> (lead, per, stretch: Px) {
	if n_lines <= 0 { return 0, 0, 0 }
	if mode == .Stretch {
		return 0, 0, leftover > 0 ? leftover / Px(n_lines) : 0
	}
	j: Justify
	switch mode {
	case .Start, .Stretch: j = .Start
	case .Center:          j = .Center
	case .End:             j = .End
	case .Between:         j = .Between
	case .Around:          j = .Around
	case .Evenly:          j = .Evenly
	}
	l, p := justify_distribute(j, leftover, n_lines)
	return l, p, 0
}

@(private = "file")
overlap_for :: proc(t: ^Frame_Tree, k: i32) -> (Px, Px) {
	if pd := node_pos_decor(t, k); pd != nil {
		return pd.overlap_lead, pd.overlap_trail
	}
	return 0, 0
}

@(private = "file")
wrap_break :: proc(t: ^Frame_Tree, kids: []i32, main_is_x: bool, inner_main, gap: Px, alloc: mem.Allocator) -> []Wrap_Line {
	// A child joins the current line when the line's used main extent
	// plus the inter-child gap still fits; an oversized child starts its
	// own line and overflows alone.
	out := make([dynamic]Wrap_Line, 0, 4, alloc)
	line: Wrap_Line
	in_line := false
	for ki in 0..<len(kids) {
		k := kids[ki]
		if is_float_node(t, k) { continue }
		sz := t.sizes[k]
		km := main_is_x ? sz.x : sz.y
		kc := main_is_x ? sz.y : sz.x
		if in_line && line.main_w + gap + km > inner_main {
			line.end = ki
			append(&out, line)
			line = {}
			in_line = false
		}
		if !in_line {
			line.start = ki
			in_line = true
		} else {
			line.main_w += gap
		}
		line.main_w += km
		if kc > line.cross { line.cross = kc }
	}
	if in_line {
		line.end = len(kids)
		append(&out, line)
	}
	return out[:]
}

Wrap_Line :: struct {
	start, end: int, // child-index range in kids (floats inside are skipped)
	main_w:     Px,
	cross:      Px, // max child cross extent on this line
}

wrap_lines_extent :: proc(lines: []Wrap_Line, gap_lines: Px) -> Px {
	total: Px = 0
	for ln in lines { total += ln.cross }
	if len(lines) > 1 { total += gap_lines * Px(len(lines) - 1) }
	return total
}

// soft_wrap_w clamps a wrap width to a positive floor so a zero-width box
// wraps glyph-by-glyph instead of falling into the unwrapped path.
soft_wrap_w :: proc(w: Px) -> Px {
	return w > 0 ? w : Px(1e-6)
}

clamp_px :: proc(v, lo, hi: Px) -> Px {
	r := v
	if r < lo { r = lo }
	if r > hi { r = hi }
	return r
}

// cp_at advances the preorder container cursor to `idx` and returns its
// params when the node is a container. O(1) amortized in preorder traversal,
// with binary-search fallback for out-of-order custom-layout probes.
cp_at :: proc(s: ^Layout_Ctx, idx: i32) -> (Container_Params, bool) {
	cs := s.t.containers[:]
	n := len(cs)
	if n == 0 { return {}, false }
	c := s.ccursor
	if c < n {
		if cs[c].node == idx {
			s.ccursor = c + 1
			return cs[c].params, true
		}
		if cs[c].node > idx {
			// Still ahead of idx in preorder: if idx was visited earlier (out-of-order
			// custom layout), fall back to binary search; otherwise idx is a leaf.
			if c > 0 && cs[c - 1].node >= idx {
				ei := container_entry_index(s.t, idx)
				if ei >= 0 { return cs[ei].params, true }
			}
			return {}, false
		}
		// Advance forward in preorder.
		for c < n && cs[c].node < idx { c += 1 }
		s.ccursor = c
		if c < n && cs[c].node == idx {
			s.ccursor = c + 1
			return cs[c].params, true
		}
		return {}, false
	}
	// Cursor reached end (only possible on out-of-order probe).
	ei := container_entry_index(s.t, idx)
	if ei < 0 { return {}, false }
	return cs[ei].params, true
}

// intrinsic width: Fit = content (text mock or children sum/max), Fixed =
// value, Grow = content, Fill/Pct contribute 0 (resolved in assign pass).
measure_widths :: proc(s: ^Layout_Ctx, idx: i32, avail_w: Px, is_root: bool) {
	ctx := s.ctx
	t := s.t
	d := &t.decl[idx]
	cp, has_cp := cp_at(s, idx)
	kids, kstart := children_of(t, idx)
	defer resize(&t.kid_scratch, kstart)
	w_kind := decl_w_kind(d^)
	layout_kind := decl_layout(d^)
	inner_avail := avail_w
	if has_cp {
		inner_avail -= cp.pad_left + cp.pad_right
		if inner_avail < 0 { inner_avail = 0 }
		if w_kind == .Fixed {
			fw := clamp_px(d.w_value, d.w_min, d.w_max) - (cp.pad_left + cp.pad_right)
			if fw < 0 { fw = 0 }
			if fw < inner_avail { inner_avail = fw }
		}
	}
	if len(kids) == 0 {
		if te := text_extra_of(ctx, idx); te != nil && extra_text(t, te) != "" {
			m := measure_text_extra(ctx, t, te, inner_avail)
			switch w_kind {
			case .Fixed: t.sizes[idx].x = clamp_px(d.w_value, d.w_min, d.w_max)
			case .Fit, .Unset, .Grow: t.sizes[idx].x = clamp_px(m.x, d.w_min, d.w_max)
			case .Fill, .Pct: t.sizes[idx].x = clamp_px(0, d.w_min, d.w_max)
			}
		} else {
			switch w_kind {
			case .Fixed: t.sizes[idx].x = clamp_px(d.w_value, d.w_min, d.w_max)
			case .Fit, .Unset, .Grow:
				if has_cp {
					t.sizes[idx].x = clamp_px(cp.pad_left + cp.pad_right, d.w_min, d.w_max)
				} else {
					t.sizes[idx].x = clamp_px(0, d.w_min, d.w_max)
				}
			case .Fill, .Pct: t.sizes[idx].x = clamp_px(0, d.w_min, d.w_max)
			}
		}
	} else {
		for k in kids { measure_widths(s, k, inner_avail, false) }
		switch w_kind {
		case .Fixed: t.sizes[idx].x = clamp_px(d.w_value, d.w_min, d.w_max)
		case .Fit, .Unset, .Grow:
			if layout_kind == .Custom {
				t.sizes[idx].x = clamp_px(0, d.w_min, d.w_max)
			} else if layout_kind == .Inline {
				if inline_node_is_child(t, idx) {
					t.sizes[idx].x = 0
				} else {
					ext := inline_measure_extent(s, idx, f32(inner_avail), false)
					t.sizes[idx].x = clamp_px(ext.x + cp.pad_left + cp.pad_right, d.w_min, d.w_max)
				}
			} else {
				t.sizes[idx].x = clamp_px(content_width(s, idx, cp, kids), d.w_min, d.w_max)
			}
		case .Fill, .Pct:
			t.sizes[idx].x = clamp_px(0, d.w_min, d.w_max)
		}
	}
	if layout_kind == .Custom {
		if lpe := layout_entry_for(t, idx); lpe != nil {
			res := layout_invoke(ctx, t, idx, lpe, .Width, Space{avail = Vec2{inner_avail, ctx.avail.y}}, kids)
			if w_kind == .Fit || w_kind == .Unset || w_kind == .Grow {
				t.sizes[idx].x = clamp_px(res.size.x, d.w_min, d.w_max)
			}
		}
	}
	if is_root {
		if w_kind == .Fill {
			t.sizes[idx].x = clamp_px(avail_w, d.w_min, d.w_max)
		} else if w_kind == .Pct {
			t.sizes[idx].x = clamp_px(Px(f32(avail_w) * f32(d.w_value)), d.w_min, d.w_max)
		}
	}
}

@(private = "file")
max_child_extent :: proc(t: ^Frame_Tree, idx: i32, is_x: bool, use_fixed_pos: bool = false) -> Px {
	m: Px = 0
	for k := t.nodes[idx].first; k != -1; k = t.nodes[k].next {
		if is_float_node(t, k) { continue }
		v := is_x ? t.sizes[k].x : t.sizes[k].y
		if use_fixed_pos {
			fp := node_fixed_pos(t, k)
			v += is_x ? fp.x : fp.y
		}
		if v > m { m = v }
	}
	return m
}

@(private = "file")
sum_child_extent :: proc(t: ^Frame_Tree, idx: i32, is_x: bool, gap: Px) -> Px {
	sum: Px = 0
	first := true
	for k := t.nodes[idx].first; k != -1; k = t.nodes[k].next {
		if is_float_node(t, k) { continue }
		if !first { sum += gap }
		sum += is_x ? t.sizes[k].x : t.sizes[k].y
		first = false
	}
	return sum
}

content_width :: proc(s: ^Layout_Ctx, idx: i32, cp: Container_Params, kids: []i32) -> Px {
	t := s.t
	d := t.decl[idx]
	pad := cp.pad_left + cp.pad_right
	switch decl_layout(d) {
	case .Flow_Y, .Overlay:
		return max_child_extent(t, idx, true) + pad
	case .Absolute:
		return max_child_extent(t, idx, true, true) + pad
	case .Wrap_X:
		w_kind := decl_w_kind(d)
		if w_kind == .Fixed || w_kind == .Fill || w_kind == .Pct { return t.sizes[idx].x }
		return max_child_extent(t, idx, true) + pad
	case .Wrap_Y:
		w_kind := decl_w_kind(d)
		if w_kind == .Fit || w_kind == .Unset || w_kind == .Grow {
			return max_child_extent(t, idx, true) + pad
		}
		inner_h := max(t.sizes[idx].y - (cp.pad_top + cp.pad_bottom), 0)
		cols := wrap_break(t, kids, false, inner_h, cp.gap, frame_allocator(s.ctx))
		return wrap_lines_extent(cols, cp.gap_lines) + pad
	case .Inline:
		return t.sizes[idx].x
	case .Custom, .Flow_X:
		return sum_child_extent(t, idx, true, cp.gap) + pad
	}
	return pad
}

// final widths: Fill/Grow distribute leftover among kids of Flow containers;
// Overlay/Absolute kids keep intrinsic (Fixed/Fit) sizes.
assign_widths :: proc(s: ^Layout_Ctx, idx: i32) {
	t := s.t
	if t.nodes[idx].first == -1 { return }
	d := t.decl[idx]
	cp, _ := cp_at(s, idx)
	// this box's final width already in sizes[idx].x (root or parent-set)
	kids, kstart := children_of(t, idx)
	defer resize(&t.kid_scratch, kstart)
	inner := max(t.sizes[idx].x - (cp.pad_left + cp.pad_right), 0)
	if decl_layout(d) == .Inline {
		inline_assign_widths(s, idx, inner)
		return
	}
	for k in kids {
		if is_float_node(t, k) { continue }
		kd := t.decl[k]
		if decl_w_kind(kd) == .Pct {
			t.sizes[k].x = clamp_px(Px(f32(inner) * f32(kd.w_value)), kd.w_min, kd.w_max)
		}
	}
	switch decl_layout(d) {
	case .Flow_X, .Wrap_X:
		distribute_main(s, idx, kids, .x, cp)
	case .Flow_Y:
		// cross-axis (width): Fill kids take the inner width; Fit kids
		// stretch to it when the effective cross is Stretch; wrapped Fit
		// text leaves clamp to inner (fit-content) so opt-out wrapping
		// works inside Fill/Grow columns without requiring width = fill().
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			kind := decl_w_kind(kd)
			if kind == .Fill || kind == .Grow {
				t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
			} else if kind == .Fit && effective_cross(t, k, cp.cross) == .Stretch {
				t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
			} else if kind == .Fit && t.sizes[k].x > inner {
				if te := text_extra_of(s.ctx, k); te != nil && te.wrap_mode != .None {
					t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
				}
			}
		}
	case .Wrap_Y:
		// cross-axis Fit stretching waits until assign_heights when column
		// breaks are final (matching Wrap_X line-wise stretch).
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			kind := decl_w_kind(kd)
			if kind == .Fill || kind == .Grow {
				t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
			} else if kind == .Fit && t.sizes[k].x > inner {
				if te := text_extra_of(s.ctx, k); te != nil && te.wrap_mode != .None {
					t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
				}
			}
		}
	case .Inline:
		// handled by inline_assign_widths/heights above
	case .Overlay, .Absolute, .Custom:
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			if decl_layout(d) == .Custom {
				if forced, ok := layout_forced_for(s.ctx, k); ok && forced.has_x {
					t.sizes[k].x = clamp_px(forced.size.x, kd.w_min, kd.w_max)
					continue
				}
			}
			kind := decl_w_kind(kd)
			if kind == .Fill || kind == .Grow {
				t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
			} else if decl_layout(d) == .Overlay && kind == .Fit && t.sizes[k].x > inner {
				if te := text_extra_of(s.ctx, k); te != nil && te.wrap_mode != .None {
					t.sizes[k].x = clamp_px(inner, kd.w_min, kd.w_max)
				}
			}
		}
	}
	for k in kids { assign_widths(s, k) }
}

D_Main_Entry :: struct {
	kid:       i32,
	kind:      Sizing_Kind,
	base:      Px,
	hyp:       Px,
	min_v:     Px,
	max_v:     Px,
	weight:    f32,
	shrink:    f32,
	out:       Px,
	active:    bool,
}

distribute_main :: proc(s: ^Layout_Ctx, idx: i32, kids: []i32, axis: enum { x, y }, cp: Container_Params) {
	t := s.t
	is_x := axis == .x
	main_size := is_x ? t.sizes[idx].x : t.sizes[idx].y
	pad := is_x ? (cp.pad_left + cp.pad_right) : (cp.pad_top + cp.pad_bottom)
	inner := main_size - pad
	if inner < 0 { inner = 0 }
	entries := make([]D_Main_Entry, len(kids), frame_allocator(s.ctx))
	n := 0
	fixed_sum: Px = 0
	total_weight: f32 = 0
	for k in kids {
		if is_float_node(t, k) { continue }
		kd := t.decl[k]
		kind := is_x ? decl_w_kind(kd) : decl_h_kind(kd)
		cur := is_x ? t.sizes[k].x : t.sizes[k].y
		weight := f32(is_x ? kd.w_value : kd.h_value)
		if !(weight >= 0) { weight = 0 }
		lo := is_x ? kd.w_min : kd.h_min
		hi := is_x ? kd.w_max : kd.h_max
		e := D_Main_Entry{kid = k, kind = kind, min_v = lo, max_v = hi, weight = weight, hyp = cur, base = cur}
		switch kind {
		case .Fill:
			e.hyp = 0
			e.base = 0
			total_weight += weight
		case .Grow:
			base := clamp_px(cur, lo, hi)
			e.base = base
			e.hyp = base
			total_weight += weight
			fixed_sum += base // grow keeps its intrinsic base
		case .Fixed, .Fit, .Unset, .Pct:
			hyp := clamp_px(cur, lo, hi)
			e.hyp = hyp
			e.base = hyp
			fixed_sum += hyp
			floor := lo > 0 ? lo : 0
			sh := kd.shrink
			if sh > 0 && hyp > floor { e.shrink = sh }
		}
		entries[n] = e
		n += 1
	}
	if n > 1 { fixed_sum += cp.gap * Px(n - 1) }
	overflow := fixed_sum - inner
	donors := 0
	for i in 0..<n { if entries[i].shrink > 0 { donors += 1 } }
	if overflow > 0 && donors > 0 {
		// CSS frozen-items shrink donation: donors give up space
		// proportionally to factor × hypothetical, floored at min; a
		// floored donor freezes and the remainder redistributes.
		for i in 0..<n {
			e := &entries[i]
			if e.kind == .Fill || e.kind == .Grow {
				e.out = clamp_px(0, e.min_v, e.max_v)
				e.active = false
			} else {
				e.out = e.hyp
				e.active = e.shrink > 0
			}
		}
		rem := overflow
		for _round in 0..=n {
			scaled: f32 = 0
			for i in 0..<n {
				if entries[i].active { scaled += entries[i].shrink * f32(entries[i].hyp) }
			}
			if scaled <= 0 { break }
			froze := false
			for i in 0..<n {
				e := &entries[i]
				if !e.active { continue }
				nw := Px(f32(e.hyp) - f32(rem) * (e.shrink * f32(e.hyp)) / scaled)
				floor := e.min_v > 0 ? e.min_v : 0
				if nw <= floor {
					nw = floor
					e.active = false
					froze = true
				}
				e.out = clamp_px(nw, floor, e.max_v)
			}
			if !froze { break }
			absorbed: f32 = 0
			for i in 0..<n {
				e := &entries[i]
				if e.kind == .Fill || e.kind == .Grow || e.shrink <= 0 || e.active { continue }
				absorbed += f32(e.hyp - e.out)
			}
			rem = Px(f32(overflow) - absorbed)
		}
		for i in 0..<n {
			k := entries[i].kid
			if is_x { t.sizes[k].x = entries[i].out } else { t.sizes[k].y = entries[i].out }
		}
		return
	}
	if total_weight <= 0 { return }
	// Fill/Grow shares with iterative frozen min/max re-division
	rem_free := inner - fixed_sum
	if rem_free < 0 { rem_free = 0 }
	rem_weight := total_weight
	for i in 0..<n {
		entries[i].active = entries[i].kind == .Fill || entries[i].kind == .Grow
		entries[i].out = 0
	}
	for _round in 0..=n {
		if rem_weight <= 0 { break }
		unit := f32(rem_free) / rem_weight
		hit := false
		for i in 0..<n {
			e := &entries[i]
			if !e.active { continue }
			base := e.kind == .Grow ? e.base : 0
			raw := base + Px(e.weight * unit)
			val := clamp_px(raw, e.min_v, e.max_v)
			if val != raw {
				e.out = val
				e.active = false
				hit = true
				consume := val - base
				if consume < 0 { consume = 0 }
				rem_free -= consume
				if rem_free < 0 { rem_free = 0 }
				rem_weight -= e.weight
			}
		}
		if !hit {
			for i in 0..<n {
				e := &entries[i]
				if !e.active { continue }
				base := e.kind == .Grow ? e.base : 0
				e.out = clamp_px(base + Px(e.weight * unit), e.min_v, e.max_v)
			}
			break
		}
	}
	for i in 0..<n {
		if entries[i].kind != .Fill && entries[i].kind != .Grow { continue }
		k := entries[i].kid
		if is_x { t.sizes[k].x = entries[i].out } else { t.sizes[k].y = entries[i].out }
	}
}

measure_heights :: proc(s: ^Layout_Ctx, idx: i32, avail_h: Px, is_root: bool) {
	ctx := s.ctx
	t := s.t
	d := &t.decl[idx]
	cp, has_cp := cp_at(s, idx)
	kids, kstart := children_of(t, idx)
	defer resize(&t.kid_scratch, kstart)
	h_kind := decl_h_kind(d^)
	layout_kind := decl_layout(d^)
	inner_avail := avail_h
	if has_cp {
		inner_avail -= cp.pad_top + cp.pad_bottom
		if inner_avail < 0 { inner_avail = 0 }
		if h_kind == .Fixed {
			fh := clamp_px(d.h_value, d.h_min, d.h_max) - (cp.pad_top + cp.pad_bottom)
			if fh < 0 { fh = 0 }
			if fh < inner_avail { inner_avail = fh }
		}
	}
	for k in kids { measure_heights(s, k, inner_avail, false) }
	if len(kids) == 0 {
		if te := text_extra_of(ctx, idx); te != nil && extra_text(t, te) != "" {
			m := measure_text_extra(ctx, t, te, t.sizes[idx].x)
			switch h_kind {
			case .Fixed: t.sizes[idx].y = clamp_px(d.h_value, d.h_min, d.h_max)
			case .Fit, .Unset, .Grow: t.sizes[idx].y = clamp_px(m.y, d.h_min, d.h_max)
			case .Fill, .Pct: t.sizes[idx].y = clamp_px(0, d.h_min, d.h_max)
			}
		} else {
			switch h_kind {
			case .Fixed: t.sizes[idx].y = clamp_px(d.h_value, d.h_min, d.h_max)
			case .Fit, .Unset, .Grow:
				if has_cp {
					t.sizes[idx].y = clamp_px(cp.pad_top + cp.pad_bottom, d.h_min, d.h_max)
				} else {
					t.sizes[idx].y = clamp_px(0, d.h_min, d.h_max)
				}
			case .Fill, .Pct: t.sizes[idx].y = clamp_px(0, d.h_min, d.h_max)
			}
		}
	} else {
		switch h_kind {
		case .Fixed: t.sizes[idx].y = clamp_px(d.h_value, d.h_min, d.h_max)
		case .Fit, .Unset, .Grow:
			if layout_kind == .Custom {
				t.sizes[idx].y = clamp_px(0, d.h_min, d.h_max)
			} else if layout_kind == .Inline {
				if inline_node_is_child(t, idx) {
					t.sizes[idx].y = 0
				} else {
					inner_w := t.sizes[idx].x - (cp.pad_left + cp.pad_right)
					if inner_w < 0 { inner_w = 0 }
					ext := inline_measure_extent(s, idx, f32(inner_w), true)
					t.sizes[idx].y = clamp_px(ext.y + cp.pad_top + cp.pad_bottom, d.h_min, d.h_max)
				}
			} else {
				t.sizes[idx].y = clamp_px(content_height(s, idx, cp, kids), d.h_min, d.h_max)
			}
		case .Fill, .Pct:
			t.sizes[idx].y = clamp_px(0, d.h_min, d.h_max)
		}
	}
	if layout_kind == .Custom {
		if lpe := layout_entry_for(t, idx); lpe != nil {
			inner_w := t.sizes[idx].x - (cp.pad_left + cp.pad_right)
			if inner_w < 0 { inner_w = 0 }
			res := layout_invoke(ctx, t, idx, lpe, .Height, Space{avail = Vec2{inner_w, inner_avail}}, kids)
			if h_kind == .Fit || h_kind == .Unset || h_kind == .Grow {
				t.sizes[idx].y = clamp_px(res.size.y, d.h_min, d.h_max)
			}
		}
	}
	if is_root {
		if h_kind == .Fill {
			t.sizes[idx].y = clamp_px(avail_h, d.h_min, d.h_max)
		} else if h_kind == .Pct {
			t.sizes[idx].y = clamp_px(Px(f32(avail_h) * f32(d.h_value)), d.h_min, d.h_max)
		}
	}
}

content_height :: proc(s: ^Layout_Ctx, idx: i32, cp: Container_Params, kids: []i32) -> Px {
	t := s.t
	d := t.decl[idx]
	pad := cp.pad_top + cp.pad_bottom
	switch decl_layout(d) {
	case .Flow_X, .Overlay:
		return max_child_extent(t, idx, false) + pad
	case .Absolute:
		return max_child_extent(t, idx, false, true) + pad
	case .Wrap_X:
		inner_w := max(t.sizes[idx].x - (cp.pad_left + cp.pad_right), 0)
		lines := wrap_break(t, kids, true, inner_w, cp.gap, frame_allocator(s.ctx))
		return wrap_lines_extent(lines, cp.gap_lines) + pad
	case .Wrap_Y:
		h_kind := decl_h_kind(d)
		if h_kind == .Fixed || h_kind == .Fill || h_kind == .Pct { return t.sizes[idx].y }
		return sum_child_extent(t, idx, false, cp.gap) + pad
	case .Inline:
		return t.sizes[idx].y
	case .Flow_Y, .Custom:
		return sum_child_extent(t, idx, false, cp.gap) + pad
	}
	return pad
}

// assign_heights is the top-down height pass: Flow_Y main-axis Fill/Grow
// distribution and Flow_X cross-axis Fill height propagation through
// arbitrary nesting depths (mirrors assign_widths).
assign_heights :: proc(s: ^Layout_Ctx, idx: i32) {
	t := s.t
	if t.nodes[idx].first == -1 { return }
	d := t.decl[idx]
	cp, _ := cp_at(s, idx)
	kids, kstart := children_of(t, idx)
	defer resize(&t.kid_scratch, kstart)
	inner := max(t.sizes[idx].y - (cp.pad_top + cp.pad_bottom), 0)
	if decl_layout(d) == .Inline {
		inline_assign_heights(s, idx)
		return
	}
	for k in kids {
		if is_float_node(t, k) { continue }
		kd := t.decl[k]
		if decl_h_kind(kd) == .Pct {
			t.sizes[k].y = clamp_px(Px(f32(inner) * f32(kd.h_value)), kd.h_min, kd.h_max)
		}
	}
	switch decl_layout(d) {
	case .Flow_Y:
		distribute_main(s, idx, kids, .y, cp)
	case .Wrap_Y:
		// main-axis heights are the wrap axis: Fill takes the viewport,
		// other kinds keep their measured heights
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			hk := decl_h_kind(kd)
			if hk == .Fill || hk == .Grow {
				t.sizes[k].y = clamp_px(inner, kd.h_min, kd.h_max)
			}
		}
		// column-wise cross stretch: pin Fit children to their column width
		// (after align-content Stretch grows the column)
		inner_w := t.sizes[idx].x - (cp.pad_left + cp.pad_right)
		if inner_w < 0 { inner_w = 0 }
		cols := wrap_break(t, kids, false, inner, cp.gap, frame_allocator(s.ctx))
		total_w := wrap_lines_extent(cols, cp.gap_lines)
		_, _, stretch_c := align_content_distribute(cp.align_content, inner_w - total_w, len(cols))
		for col in cols {
			cw := col.cross + stretch_c
			for j in col.start..<col.end {
				k := kids[j]
				if is_float_node(t, k) { continue }
				kd := t.decl[k]
				if decl_w_kind(kd) == .Fit && effective_cross(t, k, cp.cross) == .Stretch {
					nw := clamp_px(cw, kd.w_min, kd.w_max)
					if nw != t.sizes[k].x {
						t.sizes[k].x = nw
						assign_widths(s, k)
					}
				}
			}
		}
	case .Flow_X:
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			kind := decl_h_kind(kd)
			if kind == .Fill || kind == .Grow {
				t.sizes[k].y = clamp_px(inner, kd.h_min, kd.h_max)
			} else if kind == .Fit && effective_cross(t, k, cp.cross) == .Stretch {
				t.sizes[k].y = clamp_px(inner, kd.h_min, kd.h_max)
			}
		}
	case .Wrap_X:
		// line-wise cross stretch: pin Fit children to their line height
		// (after align-content Stretch grows the line)
		inner_w := t.sizes[idx].x - (cp.pad_left + cp.pad_right)
		if inner_w < 0 { inner_w = 0 }
		lines := wrap_break(t, kids, true, inner_w, cp.gap, frame_allocator(s.ctx))
		total_h := wrap_lines_extent(lines, cp.gap_lines)
		_, _, stretch_c := align_content_distribute(cp.align_content, inner - total_h, len(lines))
		for ln in lines {
			lh := ln.cross + stretch_c
			for j in ln.start..<ln.end {
				k := kids[j]
				if is_float_node(t, k) { continue }
				kd := t.decl[k]
				kind := decl_h_kind(kd)
				if kind == .Fill || kind == .Grow {
					t.sizes[k].y = clamp_px(inner, kd.h_min, kd.h_max)
				} else if kind == .Fit && effective_cross(t, k, cp.cross) == .Stretch {
					t.sizes[k].y = clamp_px(lh, kd.h_min, kd.h_max)
				}
			}
		}
	case .Inline:
		// handled by inline_assign_widths/heights above
	case .Overlay, .Absolute, .Custom:
		for k in kids {
			if is_float_node(t, k) { continue }
			kd := t.decl[k]
			if decl_layout(d) == .Custom {
				if forced, ok := layout_forced_for(s.ctx, k); ok && forced.has_y {
					t.sizes[k].y = clamp_px(forced.size.y, kd.h_min, kd.h_max)
					continue
				}
			}
			hk := decl_h_kind(kd)
			if hk == .Fill || hk == .Grow {
				t.sizes[k].y = clamp_px(inner, kd.h_min, kd.h_max)
			}
		}
	}
	for k in kids { assign_heights(s, k) }
}

// layout_is_y_scroller reports whether idx is a Y-axis scroll panel.
layout_is_y_scroller :: proc(ctx: ^Context, idx: i32) -> bool {
	if len(ctx.scroll_panels) == 0 { return false }
	for reg in ctx.scroll_panels {
		if reg.panel == idx && .Y in scroll_axes(reg.opts) { return true }
	}
	return false
}

// sticky_adjust pins a non-float child's natural Y inside a Y-scroller's
// viewport, clamped to its parent's content box (pushed off at the end).
sticky_adjust :: proc(s: ^Layout_Ctx, k: i32, nat_y, cont_top, cont_bottom: Px) -> Px {
	if !s.sticky_active || is_float_node(s.t, k) { return nat_y }
	pd := node_pos_decor(s.t, k)
	if pd == nil || (!pd.sticky_top_set && !pd.sticky_bottom_set) { return nat_y }
	h := s.t.sizes[k].y
	y := nat_y
	if pd.sticky_top_set {
		pin := s.sticky_top_y + pd.sticky_top
		lim := cont_bottom - h
		if pin > lim { pin = lim }
		if y < pin { y = pin }
	}
	if pd.sticky_bottom_set {
		pin := s.sticky_bottom_y - pd.sticky_bottom - h
		if pin < cont_top { pin = cont_top }
		if y > pin { y = pin }
	}
	return y
}

position :: proc(s: ^Layout_Ctx, idx: i32, x, y: Px) {
	ctx := s.ctx
	t := s.t
	t.rects[idx] = {x, y, t.sizes[idx].x, t.sizes[idx].y}
	cp, _ := cp_at(s, idx)
	kids, kstart := children_of(t, idx)
	defer resize(&t.kid_scratch, kstart)
	d := t.decl[idx]
	if len(kids) == 0 {
		if decl_layout(d) == .Custom {
			if lpe := layout_entry_for(t, idx); lpe != nil {
				inner_w := t.sizes[idx].x - (cp.pad_left + cp.pad_right)
				inner_h := t.sizes[idx].y - (cp.pad_top + cp.pad_bottom)
				if inner_w < 0 { inner_w = 0 }
				if inner_h < 0 { inner_h = 0 }
				res := layout_invoke(ctx, t, idx, lpe, .Place, Space{avail = Vec2{inner_w, inner_h}}, kids)
				cw := res.content.x
				ch := res.content.y
				if cw <= 0 { cw = t.sizes[idx].x }
				if ch <= 0 { ch = t.sizes[idx].y }
				t.content[idx] = {cw, ch}
				return
			}
		}
		t.content[idx] = {t.sizes[idx].x, t.sizes[idx].y}
		return
	}
	cx := x + cp.pad_left
	cy := y + cp.pad_top
	inner_w := t.sizes[idx].x - cp.pad_left - cp.pad_right
	inner_h := t.sizes[idx].y - cp.pad_top - cp.pad_bottom
	old_sticky_active := s.sticky_active
	old_sticky_top := s.sticky_top_y
	old_sticky_bottom := s.sticky_bottom_y
	defer {
		s.sticky_active = old_sticky_active
		s.sticky_top_y = old_sticky_top
		s.sticky_bottom_y = old_sticky_bottom
	}
	if layout_is_y_scroller(ctx, idx) {
		s.sticky_active = true
		s.sticky_top_y = y
		s.sticky_bottom_y = y + t.sizes[idx].y
	}
	switch decl_layout(d) {
	case .Flow_X, .Flow_Y:
		main_is_x := decl_layout(d) == .Flow_X
		used: Px = 0
		flow_n := 0
		for k in kids {
			if is_float_node(t, k) { continue }
			flow_n += 1
			used += (main_is_x ? t.sizes[k].x : t.sizes[k].y) + cp.gap
		}
		if flow_n > 0 { used -= cp.gap }
		inner_main := main_is_x ? inner_w : inner_h
		inner_cross := main_is_x ? inner_h : inner_w
		lead, extra := justify_distribute(cp.justify, inner_main - used, flow_n)
		cur := (main_is_x ? cx : cy) + lead
		for k in kids {
			if is_float_node(t, k) {
				fp := float_place_child(s, k, idx)
				position(s, k, fp.x, fp.y)
				continue
			}
			ol, ot := overlap_for(t, k)
			if main_is_x {
				ky := sticky_adjust(s, k, cy + cross_off(ctx, k, cp.cross, inner_cross, t.sizes[k].y), cy, cy + inner_h)
				position(s, k, cur - ol, ky)
				cur += t.sizes[k].x - ol - ot + cp.gap + extra
			} else {
				kx := cx + cross_off(ctx, k, cp.cross, inner_cross, t.sizes[k].x)
				ny := sticky_adjust(s, k, cur - ol, cy, cy + inner_h)
				position(s, k, kx, ny)
				cur += t.sizes[k].y - ol - ot + cp.gap + extra
			}
		}
	case .Wrap_X, .Wrap_Y:
		main_is_x := decl_layout(d) == .Wrap_X
		inner_main := main_is_x ? inner_w : inner_h
		inner_cross := main_is_x ? inner_h : inner_w
		lines := wrap_break(t, kids, main_is_x, inner_main, cp.gap, frame_allocator(ctx))
		total_c := wrap_lines_extent(lines, cp.gap_lines)
		lead_c, per_c, stretch_c := align_content_distribute(cp.align_content, inner_cross - total_c, len(lines))
		ccur := (main_is_x ? cy : cx) + lead_c
		for ln in lines {
			lc := ln.cross + stretch_c
			n_items := 0
			for j in ln.start..<ln.end {
				if !is_float_node(t, kids[j]) { n_items += 1 }
			}
			lead_j, extra_j := justify_distribute(cp.justify, inner_main - ln.main_w, n_items)
			mcur := (main_is_x ? cx : cy) + lead_j
			for j in ln.start..<ln.end {
				k := kids[j]
				if is_float_node(t, k) { continue }
				ol, ot := overlap_for(t, k)
				if main_is_x {
					ky := sticky_adjust(s, k, ccur + cross_off(ctx, k, cp.cross, lc, t.sizes[k].y), cy, cy + inner_h)
					position(s, k, mcur - ol, ky)
					mcur += t.sizes[k].x - ol - ot + cp.gap + extra_j
				} else {
					kx := ccur + cross_off(ctx, k, cp.cross, lc, t.sizes[k].x)
					ny := sticky_adjust(s, k, mcur - ol, cy, cy + inner_h)
					position(s, k, kx, ny)
					mcur += t.sizes[k].y - ol - ot + cp.gap + extra_j
				}
			}
			ccur += lc + cp.gap_lines + per_c
		}
		for k in kids {
			if !is_float_node(t, k) { continue }
			fp := float_place_child(s, k, idx)
			position(s, k, fp.x, fp.y)
		}
	case .Overlay:
		for k in kids {
			if is_float_node(t, k) {
				fp := float_place_child(s, k, idx)
				position(s, k, fp.x, fp.y)
				continue
			}
			ky := sticky_adjust(s, k, cy, cy, cy + inner_h)
			position(s, k, cx, ky)
		}
	case .Custom:
		if lpe := layout_entry_for(t, idx); lpe != nil {
			for k in kids {
				if int(k) < len(ctx.layout_placed) { ctx.layout_placed[k] = false }
			}
			res := layout_invoke(ctx, t, idx, lpe, .Place, Space{avail = Vec2{inner_w, inner_h}}, kids)
			for k in kids {
				if int(k) < len(ctx.layout_placed) && ctx.layout_placed[k] { continue }
				record_error(ctx, .Layout_Contract)
				position(s, k, cx, cy)
			}
			cw := res.content.x
			ch := res.content.y
			if cw <= 0 { cw = t.sizes[idx].x }
			if ch <= 0 { ch = t.sizes[idx].y }
			t.content[idx] = {cw, ch}
		} else {
			for k in kids { position(s, k, cx, cy) }
			t.content[idx] = {t.sizes[idx].x, t.sizes[idx].y}
		}
	case .Absolute:
		for k in kids {
			if is_float_node(t, k) {
				fp := float_place_child(s, k, idx)
				position(s, k, fp.x, fp.y)
				continue
			}
			fp := node_fixed_pos(t, k)
			ky := sticky_adjust(s, k, cy + fp.y, cy, cy + inner_h)
			position(s, k, cx + fp.x, ky)
		}
	case .Inline:
		inline_position_flow(s, idx, x, y)
	}
	// content extent (solved): true unclamped extent for scrolling/scrollbars
	switch decl_layout(d) {
	case .Custom:
	// set by the custom Place invocation above
	case .Inline:
	// set by inline flow above
	case .Overlay, .Absolute, .Flow_X, .Flow_Y, .Wrap_X, .Wrap_Y:
		t.content[idx] = {content_width(s, idx, cp, kids), content_height(s, idx, cp, kids)}
	}
}

// float_place_child resolves an anchored float's rect from its anchor
// (declaration-order contract: the anchor must be an earlier node).
float_place_child :: proc(s: ^Layout_Ctx, k: i32, parent: i32) -> Vec2 {
	t := s.t
	pd := node_pos_decor(t, k)
	if pd == nil { return {} }
	anchor_rect := parent >= 0 ? t.rects[parent] : Rect{0, 0, s.ctx.avail.x, s.ctx.avail.y}
	if pd.anchor_key == 0 {
		anchor_rect = Rect{0, 0, s.ctx.avail.x, s.ctx.avail.y}
		pd.stamp_clip = -1
	} else if ai, aok := lookup_cur(s.ctx, pd.anchor_key); aok && ai >= 0 && ai < k {
		anchor_rect = t.rects[ai]
		// nearest Bound ancestor of the anchor (including itself): the
		// float paints and hit-tests against this clip instead of any
		// Local scroll ancestry between the anchor and the root
		bound: i32 = -1
		for anc := ai; anc >= 0; anc = t.nodes[anc].parent {
			if Clip_Mode((t.decl[anc].header >> 15) & 3) == .Bound {
				bound = anc
				break
			}
		}
		pd.stamp_clip = bound
	} else {
		pd.stamp_clip = -1
		record_error(s.ctx, .Layout_Contract)
	}
	sz := t.sizes[k]
	fx, fy := float_place(pd.anchor_at, pd.anchor_dx, pd.anchor_dy, sz, anchor_rect)
	if pd.keep_inside {
		fx, fy = keep_inside_rect(fx, fy, sz, anchor_rect, s.win)
	}
	return {fx, fy}
}

// float_place: corner forms are inward-positive from that corner of
// the anchor; Above/Below place outside on that side (End twins
// align the right edges). dx/dy are inward offsets from the named
// corner's edges.
float_place :: proc(at: Anchor_At, dx, dy: Px, size: Vec2, a: Rect) -> (Px, Px) {
	switch at {
	case .TopLeft: return a.x + dx, a.y + dy
	case .TopRight: return a.x + a.w - dx - size.x, a.y + dy
	case .BottomLeft: return a.x + dx, a.y + a.h - dy - size.y
	case .BottomRight: return a.x + a.w - dx - size.x, a.y + a.h - dy - size.y
	case .Above: return a.x + dx, a.y - dy - size.y
	case .Below: return a.x + dx, a.y + a.h + dy
	case .AboveEnd: return a.x + a.w - dx - size.x, a.y - dy - size.y
	case .BelowEnd: return a.x + a.w - dx - size.x, a.y + a.h + dy
	}
	return a.x, a.y
}

// keep_inside_rect: flip across the anchor's
// vertical center when the mirror overflows less, then shift the
// least that fits inside `win` on both axes.
keep_inside_rect :: proc(x_in, y_in: Px, size: Vec2, anchor, win: Rect) -> (Px, Px) {
	over :: proc(y: Px, size_y: Px, win: Rect) -> Px {
		o1 := win.y - y
		if o1 < 0 { o1 = 0 }
		o2 := y + size_y - (win.y + win.h)
		if o2 < 0 { o2 = 0 }
		return o1 + o2
	}
	y := y_in
	if over(y, size.y, win) > 0 {
		flipped := 2 * (anchor.y + anchor.h * 0.5) - (y + size.y)
		if over(flipped, size.y, win) < over(y, size.y, win) { y = flipped }
	}
	nx := min(x_in, win.x + win.w - size.x)
	if nx < win.x { nx = win.x }
	ny := min(y, win.y + win.h - size.y)
	if ny < win.y { ny = win.y }
	return nx, ny
}

children_of :: proc(t: ^Frame_Tree, idx: i32) -> ([]i32, int) {
	// Bump-arena collection (Frame_Tree.kid_scratch): callers restore the
	// length on exit so ancestor slices never dangle on growth.
	start := len(t.kid_scratch)
	for k := t.nodes[idx].first; k != -1; k = t.nodes[k].next {
		append(&t.kid_scratch, k)
	}
	return t.kid_scratch[start:], start
}

container_entry_index :: proc(t: ^Frame_Tree, idx: i32) -> i32 {
	// entries are appended in declaration order (node indices monotone),
	// so the stream is sorted by node: binary search, O(log n).
	lo, hi := 0, len(t.containers)
	for lo < hi {
		mid := (lo + hi) / 2
		if t.containers[mid].node < idx { lo = mid + 1 } else { hi = mid }
	}
	if lo < len(t.containers) && t.containers[lo].node == idx { return i32(lo) }
	return -1
}

container_params :: proc(t: ^Frame_Tree, idx: i32) -> Container_Params {
	ei := container_entry_index(t, idx)
	if ei < 0 { return {} }
	return t.containers[ei].params
}

container_pad_w :: proc(t: ^Frame_Tree, idx: i32) -> Px {
	cp := container_params(t, idx)
	return cp.pad_left + cp.pad_right
}

// text_extra_of returns the node's Text_Extra (extras stream), or nil.
text_extra_of :: proc(ctx: ^Context, idx: i32) -> ^Text_Extra {
	t := cur_tree(ctx)
	ei := t.nodes[idx].extra_idx
	if ei < 0 || int(ei) >= len(t.extras) { return nil }
	e := &t.extras[ei]
	if e.kind != .Text { return nil }
	return &e.data.(Text_Extra)
}

// text_style_of returns a text extra's sparse style record or the zero
// defaults when none was stored.
text_style_of :: proc(tt: ^Frame_Tree, te: ^Text_Extra) -> Text_Style {
	if te.style_idx < 0 || int(te.style_idx) >= len(tt.text_styles) { return {} }
	return tt.text_styles[te.style_idx]
}

// text_shape_params builds the shaping parameters for a text style.
text_shape_params :: proc(style: Text_Style) -> t.Shape_Params {
	return t.Shape_Params{
		letter_spacing = style.letter_spacing,
		hinted = style.hinting != .Off,
		origin_x = 0,
		tab_columns = style.tab_columns,
		show_tabs = style.show_tabs,
	}
}

// text_effective_line_h returns the declared line height when positive,
// else the face's ascent + descent + line_gap.
text_effective_line_h :: proc(mets: t.Face_Metrics, style: Text_Style) -> f32 {
	if style.line_height > 0 { return f32(style.line_height) }
	return mets.ascent + mets.descent + mets.line_gap
}

// ensure_text_shaped resolves a text extra's shaped run (box style plus
// any geometry-overriding spans). Color-only spans leave the box's
// single run and its shaping-cache entry untouched.
ensure_text_shaped :: proc(ctx: ^Context, tt: ^Frame_Tree, te: ^Text_Extra) -> (t.Shaped_Run, bool) {
	cache := ctx.text_cache
	if cache == nil { return {}, false }
	if te.shaped >= 0 {
		if run, ok := t.shaped_run_at(cache, te.shaped); ok { return run, true }
	}
	text := extra_text(tt, te)
	font := t.Font_Id(te.style)
	sz := transmute(f32)te.packed
	style := text_style_of(tt, te)
	params := text_shape_params(style)
	lo := int(te.spans_idx)
	hi := lo
	has_geom := false
	if lo >= 0 && te.spans_cnt > 0 {
		hi = min(lo + int(te.spans_cnt), len(tt.text_spans))
		for si in lo..<hi {
			sp := tt.text_spans[si]
			f := sp.font != 0 ? sp.font : font
			s := sp.font_size != 0 ? sp.font_size : Px(sz)
			if f != font || s != Px(sz) {
				has_geom = true
				break
			}
		}
	}
	slot: i32
	if !has_geom {
		slot = t.shape_run_slot_params(cache, text, font, sz, params)
	} else {
		gs := make([dynamic]t.Span, 0, hi - lo, frame_allocator(ctx))
		for si in lo..<hi {
			sp := tt.text_spans[si]
			f := sp.font != 0 ? sp.font : font
			s := sp.font_size != 0 ? sp.font_size : Px(sz)
			if f == font && s == Px(sz) { continue }
			append(&gs, t.Span{start = u32(sp.start), end = u32(sp.end), font = f, size_px = f32(s)})
		}
		slot = t.shape_spans_slot_params(cache, text, font, sz, params, gs[:])
	}
	te.shaped = slot
	run, ok := t.shaped_run_at(cache, slot)
	return run, ok
}

// measure_text_extra measures a text extra: real backend when attached,
// mock proc otherwise. Caches the shaped-run slot in te.shaped so later
// passes and walk reuse it without re-hashing.
measure_text_extra :: proc(ctx: ^Context, tt: ^Frame_Tree, te: ^Text_Extra, avail_w: Px) -> Vec2 {
	text := extra_text(tt, te)
	wrap := te.wrap_mode != .None
	if ctx.text_cache != nil {
		cache := ctx.text_cache
		run, ok := ensure_text_shaped(ctx, tt, te)
		if !ok { return {} }
		sz := transmute(f32)te.packed
		font := t.Font_Id(te.style)
		maxw: f32 = 0
		if wrap { maxw = f32(soft_wrap_w(avail_w)) }
		style := text_style_of(tt, te)
		lh: f32 = style.line_height > 0 ? f32(style.line_height) : 0
		m := t.measure_run(cache, run, text, font, sz, maxw, i32(te.max_lines), te.wrap_mode, lh)
		te.text_w = Px(m.width)
		return Vec2{Px(m.width), Px(m.height)}
	}
	if ctx.measure_proc == nil { return {} }
	maxw: Px = wrap ? soft_wrap_w(avail_w) : 0
	return ctx.measure_proc(text, Px(transmute(f32)te.packed), maxw)
}

// cross_off resolves one kid's cross-axis offset: per-kid align_self
// (decl header bits 6..7) overrides the container cross.
cross_off :: proc(ctx: ^Context, kid: i32, container_cross: Align_Self, inner, kid_size: Px) -> Px {
	t := cur_tree(ctx)
	mode := effective_cross(t, kid, container_cross)
	leftover := inner - kid_size
	switch mode {
	case .Center: return leftover * 0.5
	case .End: return leftover
	case .Start, .Inherit, .Stretch: return 0
	}
	return 0
}

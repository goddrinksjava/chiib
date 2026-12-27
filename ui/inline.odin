package ui

import "core:slice"
import t "chiib:text"

@(private = "file")
Inline_Item :: struct {
	text:       bool,
	node:       i32,
	groups_off: i32,
	groups_cnt: i32,
	pad_l:      f32,
	pad_r:      f32,
}

@(private = "file")
Inline_Group_Info :: struct {
	node:  i32,
	pad_l: f32,
	pad_r: f32,
	pad_t: f32,
	pad_b: f32,
}

@(private = "file")
Inline_Metric :: struct {
	text:      bool,
	has_spans: bool,
	font:      t.Font_Id,
	base_size: f32,
	ascent:    f32,
	descent:   f32,
	height:    f32,
	align:     Inline_Align,
}

@(private = "file")
Inline_Line_Metrics :: struct {
	line_h:   f32,
	baseline: f32, // offset from line top
	text_a:   f32,
	text_d:   f32,
}

@(private = "file")
Inline_Group_Span :: struct {
	grp_idx: i32, // index into unique_groups
	min_x:   f32,
	max_x:   f32,
}

Inline_Prepared :: struct {
	items:         []Inline_Item,
	item_groups:   []i32, // local indices into unique_groups
	unique_groups: []Inline_Group_Info,
	segments:      []t.Inline_Segment,
	metrics:       []Inline_Metric,
	result:        t.Inline_Break_Result,
	ellipses:      []Inline_Ellipsis,
}

Inline_Prepared_Entry :: struct {
	node:     i32,
	avail_w:  f32,
	prepared: Inline_Prepared,
}

inline_frag_range :: proc(tt: ^Frame_Tree, idx: i32) -> (lo, hi: int) {
	fr := tt.inline_frags
	l, h := 0, len(fr)
	for l < h {
		mid := (l + h) / 2
		if fr[mid].node < idx { l = mid + 1 } else { h = mid }
	}
	lo = l
	h = len(fr)
	for l < h {
		mid := (l + h) / 2
		if fr[mid].node <= idx { l = mid + 1 } else { h = mid }
	}
	return lo, l
}

inline_frags_of :: proc(tt: ^Frame_Tree, idx: i32) -> []Inline_Frag {
	lo, hi := inline_frag_range(tt, idx)
	return tt.inline_frags[lo:hi]
}

sort_inline_frags :: proc(tt: ^Frame_Tree) {
	if len(tt.inline_frags) > 1 {
		slice.sort_by(tt.inline_frags[:], proc(a, b: Inline_Frag) -> bool {
			if a.node != b.node { return a.node < b.node }
			if a.line != b.line { return a.line < b.line }
			return a.rect.y < b.rect.y
		})
	}
	if len(tt.inline_ellipses) > 1 {
		slice.sort_by(tt.inline_ellipses[:], proc(a, b: Inline_Ellipsis) -> bool {
			if a.node != b.node { return a.node < b.node }
			return a.line < b.line
		})
	}
}

inline_ellipses_of :: proc(tt: ^Frame_Tree, idx: i32) -> []Inline_Ellipsis {
	es := tt.inline_ellipses
	l, h := 0, len(es)
	for l < h {
		mid := (l + h) / 2
		if es[mid].node < idx { l = mid + 1 } else { h = mid }
	}
	lo := l
	h = len(es)
	for l < h {
		mid := (l + h) / 2
		if es[mid].node <= idx { l = mid + 1 } else { h = mid }
	}
	return es[lo:l]
}

// inline_rects returns the last-solved fragment rects for a fragmented inline
// node keyed by key. During build it reads the previous tree; after end_frame
// it reads the current solved tree. Caller owns the returned slice.
inline_rects :: proc(ctx: ^Context, key: u64, allocator := context.allocator) -> []Rect {
	out: [dynamic]Rect
	out.allocator = allocator
	if ctx == nil || key == 0 { return out[:] }
	idx: i32
	ok: bool
	tt: ^Frame_Tree
	if ctx.in_frame {
		tt = prev_tree(ctx)
		idx, ok = lookup_prev(ctx, key)
	} else {
		tt = cur_tree(ctx)
		idx, ok = lookup_cur(ctx, key)
	}
	if !ok { return out[:] }
	for f in inline_frags_of(tt, idx) { append(&out, f.rect) }
	return out[:]
}

inline_node_is_text :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32) -> bool {
	if idx < 0 || int(idx) >= len(tt.nodes) { return false }
	ei := tt.nodes[idx].extra_idx
	if ei < 0 || int(ei) >= len(tt.extras) { return false }
	return tt.extras[ei].kind == .Text
}

inline_node_point_hit :: proc(tt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	if idx < 0 || int(idx) >= len(tt.nodes) { return false }
	if node_flag(&tt.nodes[idx], .Hidden) { return false }
	if frags := inline_frags_of(tt, idx); len(frags) > 0 {
		for f in frags {
			if point_in_rect(pos, f.rect) { return true }
		}
		return false
	}
	return point_in_rect(pos, tt.rects[idx])
}

inline_atomic_context :: proc(tt: ^Frame_Tree, idx: i32) -> bool {
	if idx < 0 || int(idx) >= len(tt.nodes) { return false }
	cur := tt.nodes[idx].parent
	for cur >= 0 && decl_layout(tt.decl[cur]) == .Inline { cur = tt.nodes[cur].parent }
	if cur < 0 { return false }
	for p := tt.nodes[cur].parent; p >= 0; p = tt.nodes[p].parent {
		if decl_layout(tt.decl[p]) == .Inline { return true }
	}
	return false
}

inline_common_root :: proc(tt: ^Frame_Tree, idx: i32) -> i32 {
	if idx < 0 || int(idx) >= len(tt.nodes) { return -1 }
	p := tt.nodes[idx].parent
	if p < 0 || decl_layout(tt.decl[p]) != .Inline { return -1 }
	root := p
	for p >= 0 && decl_layout(tt.decl[p]) == .Inline {
		root = p
		p = tt.nodes[p].parent
	}
	return root
}

inline_node_is_child :: proc(tt: ^Frame_Tree, idx: i32) -> bool {
	if idx < 0 || int(idx) >= len(tt.nodes) { return false }
	par := tt.nodes[idx].parent
	if par < 0 || int(par) >= len(tt.nodes) { return false }
	return decl_layout(tt.decl[par]) == .Inline
}

@(private = "file")
inline_visible_text_len_tree :: proc(tt: ^Frame_Tree, idx: i32, full_len: i32) -> i32 {
	if idx < 0 || int(idx) >= len(tt.nodes) { return 0 }
	if node_flag(&tt.nodes[idx], .Hidden) { return 0 }
	if frags := inline_frags_of(tt, idx); len(frags) > 0 {
		m: i32 = 0
		for f in frags {
			if f.byte_end > m { m = f.byte_end }
		}
		return clamp(m, 0, full_len)
	}
	if inline_node_is_child(tt, idx) { return 0 }
	return full_len
}

// inline_node_visible_text_len returns the visible byte prefix of an inline
// text node after truncation. During build/areas_resolve before solve, the
// current tree has no fragments yet, so it reads the previous tree's solved
// fragments by key. Non-inline text boxes return full_len.
inline_node_visible_text_len :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, full_len: i32) -> i32 {
	if tt == nil || idx < 0 || int(idx) >= len(tt.nodes) { return 0 }
	if len(inline_frags_of(tt, idx)) > 0 || node_flag(&tt.nodes[idx], .Hidden) || !inline_node_is_child(tt, idx) {
		return inline_visible_text_len_tree(tt, idx, full_len)
	}
	if ctx != nil && tt == cur_tree(ctx) && tt.nodes[idx].key != 0 {
		if pidx, ok := lookup_prev(ctx, tt.nodes[idx].key); ok {
			return inline_visible_text_len_tree(prev_tree(ctx), pidx, full_len)
		}
	}
	return 0
}

@(private = "file")
inline_hide_subtree :: proc(tt: ^Frame_Tree, node: i32) {
	if node < 0 || int(node) >= len(tt.nodes) { return }
	tt.nodes[node].flags |= 1 << u32(Node_Flag.Hidden)
	for k := tt.nodes[node].first; k != -1; k = tt.nodes[k].next {
		inline_hide_subtree(tt, k)
	}
}

@(private = "file")
inline_collect_items :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	parent: i32,
	chain: ^[dynamic]i32,
	items: ^[dynamic]Inline_Item,
	item_groups: ^[dynamic]i32,
	unique_groups: ^[dynamic]Inline_Group_Info,
) {
	for k := tt.nodes[parent].first; k != -1; k = tt.nodes[k].next {
		kind := decl_layout(tt.decl[k])
		if kind == .Inline {
			gcp := container_params(tt, k)
			gi := i32(len(unique_groups^))
			append(unique_groups, Inline_Group_Info{
				node  = k,
				pad_l = f32(gcp.pad_left),
				pad_r = f32(gcp.pad_right),
				pad_t = f32(gcp.pad_top),
				pad_b = f32(gcp.pad_bottom),
			})
			first_item := len(items^)
			append(chain, gi)
			inline_collect_items(ctx, tt, k, chain, items, item_groups, unique_groups)
			pop(chain)
			last_item := len(items^) - 1
			if last_item >= first_item {
				items[first_item].pad_l += f32(gcp.pad_left)
				items[last_item].pad_r += f32(gcp.pad_right)
			}
			continue
		}
		text := inline_node_is_text(ctx, tt, k)
		is_text_run := text && (tt.nodes[k].first == -1)
		off := i32(len(item_groups^))
		for g in chain^ { append(item_groups, g) }
		append(items, Inline_Item{text = is_text_run, node = k, groups_off = off, groups_cnt = i32(len(chain^))})
	}
}

@(private = "file")
inline_mock_run :: proc(ctx: ^Context, te: ^Text_Extra, text_str: string) -> t.Shaped_Run {
	if len(text_str) == 0 { return {} }
	size := transmute(f32)te.packed
	if size <= 0 { size = f32(ctx.measure_font_size) }
	if size <= 0 { size = 16 }
	w: f32
	if ctx.measure_proc != nil {
		m := ctx.measure_proc(text_str, Px(size), 0)
		w = f32(m.x)
	} else {
		w = f32(len(text_str)) * size * 0.5
	}
	per := w / f32(max(len(text_str), 1))
	glyphs := make([]t.Glyph, len(text_str), frame_allocator(ctx))
	for i in 0..<len(text_str) {
		glyphs[i] = t.Glyph{cluster = u32(i), advance = per}
	}
	return t.Shaped_Run{glyphs = glyphs, width = w}
}

inline_shape_run :: proc(ctx: ^Context, tt: ^Frame_Tree, node: i32, te: ^Text_Extra) -> t.Shaped_Run {
	if ctx.text_cache != nil {
		run, ok := ensure_text_shaped(ctx, tt, te)
		if ok { return run }
	}
	return inline_mock_run(ctx, te, extra_text(tt, te))
}

@(private = "file")
inline_ellipsis_shape :: proc(ctx: ^Context, tt: ^Frame_Tree, node: i32, te: ^Text_Extra) -> (width: f32, slot: i32) {
	size := transmute(f32)te.packed
	if size <= 0 { size = f32(ctx.measure_font_size) }
	if size <= 0 { size = 16 }
	if ctx.text_cache != nil {
		style := text_style_of(tt, te)
		s := t.shape_run_slot_params(ctx.text_cache, "…", t.Font_Id(te.style), size, text_shape_params(style))
		if run, ok := t.shaped_run_at(ctx.text_cache, s); ok {
			return run.width, s
		}
		return 0, -1
	}
	if ctx.measure_proc != nil {
		m := ctx.measure_proc("…", Px(size), 0)
		return f32(m.x), -1
	}
	return size * 0.5, -1
}

@(private = "file")
inline_trim_last_line :: proc(
	ctx: ^Context,
	items: []Inline_Item,
	segments: []t.Inline_Segment,
	metrics: []Inline_Metric,
	res: ^t.Inline_Break_Result,
	limit: f32,
	ell_w: f32,
) -> int {
	if len(res.lines) == 0 { return -1 }
	li := len(res.lines) - 1
	ln := &res.lines[li]
	total_w := ln.width
	keep := int(ln.frag_count)
	start := int(ln.frag_start)
	// Drop or trim trailing items until content + ellipsis fits.
	for keep > 0 && limit > 0 && total_w + ell_w > limit {
		fidx := start + keep - 1
		f := &res.frags[fidx]
		seg_i := int(f.segment)
		if seg_i < 0 || seg_i >= len(items) {
			total_w -= f.width
			keep -= 1
			continue
		}
		if !items[seg_i].text {
			total_w -= f.width
			keep -= 1
			continue
		}
		run := segments[seg_i].run
		gi_start := int(f.glyph_start)
		gi_end := int(f.vis_glyph_end)
		if gi_end > len(run.glyphs) { gi_end = len(run.glyphs) }
		if gi_start >= gi_end {
			total_w -= f.width
			keep -= 1
			continue
		}
		// Find the start of the last visible cluster.
		last_cs := gi_start
		scan := gi_start
		for scan < gi_end {
			last_cs = scan
			g := run.glyphs[scan]
			scan += 1
			for scan < gi_end && (run.glyphs[scan].cluster == g.cluster || run.glyphs[scan].is_combining) {
				scan += 1
			}
		}
		if last_cs <= gi_start {
			total_w -= f.width
			keep -= 1
			continue
		}
		new_w := f.pad_left
		for k in gi_start..<last_cs { new_w += run.glyphs[k].advance }
		old_w := f.width
		new_vis_byte := f.vis_byte_end
		if last_cs < len(run.glyphs) { new_vis_byte = i32(run.glyphs[last_cs].cluster) }
		if new_vis_byte < f.byte_start { new_vis_byte = f.byte_start }
		f.vis_glyph_end = i32(last_cs)
		f.glyph_end = i32(last_cs)
		f.vis_byte_end = new_vis_byte
		f.byte_end = new_vis_byte
		f.pad_right = 0
		f.width = new_w
		total_w = total_w - old_w + new_w
	}
	ln.frag_count = i32(keep)
	ln.width = total_w + ell_w
	return li
}

@(private = "file")
inline_prepare :: proc(ctx: ^Context, tt: ^Frame_Tree, idx: i32, avail_w: f32) -> Inline_Prepared {
	item_dyn := make([dynamic]Inline_Item, 0, 8, frame_allocator(ctx))
	group_dyn := make([dynamic]i32, 0, 8, frame_allocator(ctx))
	unique_groups := make([dynamic]Inline_Group_Info, 0, 4, frame_allocator(ctx))
	chain := make([dynamic]i32, 0, 4, frame_allocator(ctx))
	inline_collect_items(ctx, tt, idx, &chain, &item_dyn, &group_dyn, &unique_groups)
	items := item_dyn[:]
	item_groups := group_dyn[:]
	segments := make([]t.Inline_Segment, len(items), frame_allocator(ctx))
	metrics := make([]Inline_Metric, len(items), frame_allocator(ctx))
	for it, i in items {
		if it.text {
			te := text_extra_of(ctx, it.node)
			if te == nil { continue }
			run := inline_shape_run(ctx, tt, it.node, te)
			segments[i] = t.Inline_Segment{
				kind      = .Text,
				text      = extra_text(tt, te),
				run       = run,
				pad_left  = it.pad_l,
				pad_right = it.pad_r,
			}
			size := transmute(f32)te.packed
			if size <= 0 { size = f32(ctx.measure_font_size) }
			if size <= 0 { size = 16 }
			font := t.Font_Id(te.style)
			mets := face_metrics(ctx, font, size)
			style := text_style_of(tt, te)
			lh := text_effective_line_h(mets, style)
			if lh <= 0 { lh = size * 1.2 }
			asc := lh * 0.5 + (mets.ascent - mets.descent) * 0.5
			desc := lh - asc
			metrics[i] = Inline_Metric{
				text      = true,
				has_spans = te.spans_idx >= 0 && te.spans_cnt > 0,
				font      = font,
				base_size = size,
				ascent    = asc,
				descent   = desc,
				height    = lh,
			}
		} else {
			w := f32(tt.sizes[it.node].x)
			h := f32(tt.sizes[it.node].y)
			segments[i] = t.Inline_Segment{
				kind      = .Atom,
				width     = w,
				pad_left  = it.pad_l,
				pad_right = it.pad_r,
			}
			metrics[i] = Inline_Metric{text = false, height = h, align = decl_inline_align(tt.decl[it.node])}
		}
	}
	cp := container_params(tt, idx)
	breaker_w := avail_w
	if cp.wrap_mode == .None { breaker_w = 0 }
	res := t.break_inline(segments, breaker_w, cp.wrap_mode, i32(cp.max_lines), frame_allocator(ctx))
	ellipses := make([dynamic]Inline_Ellipsis, 0, 1, frame_allocator(ctx))
	if cp.ellipsize && len(res.lines) > 0 && res.lines[len(res.lines)-1].truncated {
		// Use the base style of the last kept text fragment.
		style_seg := -1
		for li := len(res.lines) - 1; li >= 0 && style_seg < 0; li -= 1 {
			ln := res.lines[li]
			for fi := int(ln.frag_start + ln.frag_count) - 1; fi >= int(ln.frag_start); fi -= 1 {
				f := res.frags[fi]
				if int(f.segment) >= 0 && int(f.segment) < len(items) && items[f.segment].text {
					style_seg = int(f.segment)
					break
				}
			}
		}
		if style_seg >= 0 {
			te := text_extra_of(ctx, items[style_seg].node)
			if te != nil {
				style := text_style_of(tt, te)
				ell_w, ell_slot := inline_ellipsis_shape(ctx, tt, items[style_seg].node, te)
				if ell_w > 0 {
					li := inline_trim_last_line(ctx, items, segments, metrics, &res, avail_w, ell_w)
					if li >= 0 {
						size := transmute(f32)te.packed
						if size <= 0 { size = f32(ctx.measure_font_size) }
						if size <= 0 { size = 16 }
						col := te.color != 0 ? te.color : DEFAULT_TEXT_INK
						e := Inline_Ellipsis{
							node = idx, line = i32(li), font = t.Font_Id(te.style), size = Px(size),
							color = col, hinting = style.hinting, letter_spacing = style.letter_spacing,
							width = ell_w, shaped = ell_slot,
						}
						if style_seg < len(metrics) {
							e.ascent = metrics[style_seg].ascent
							e.descent = metrics[style_seg].descent
							e.line_h = metrics[style_seg].height
						}
						append(&ellipses, e)
					}
				}
			}
		}
	}
	return Inline_Prepared{
		items         = items,
		item_groups   = item_groups,
		unique_groups = unique_groups[:],
		segments      = segments,
		metrics       = metrics,
		result        = res,
		ellipses      = ellipses[:],
	}
}

@(private = "file")
inline_get_prepared :: proc(s: ^Layout_Ctx, idx: i32, avail_w: f32, cache_store: bool) -> ^Inline_Prepared {
	ctx := s.ctx
	tt := s.t
	if len(s.inline_prep_idx) > int(idx) {
		ci := s.inline_prep_idx[idx]
		if ci >= 0 {
			e := &s.inline_prepared[ci]
			if e.avail_w == avail_w {
				return &e.prepared
			}
			e.avail_w = avail_w
			e.prepared = inline_prepare(ctx, tt, idx, avail_w)
			return &e.prepared
		}
	}
	prep := inline_prepare(ctx, tt, idx, avail_w)
	if !cache_store {
		p := new(Inline_Prepared, frame_allocator(ctx))
		p^ = prep
		return p
	}
	if len(s.inline_prep_idx) == 0 {
		s.inline_prep_idx = make([]i32, len(tt.nodes), frame_allocator(ctx))
		for i in 0..<len(s.inline_prep_idx) { s.inline_prep_idx[i] = -1 }
		s.inline_prepared = make([dynamic]Inline_Prepared_Entry, 0, 8, frame_allocator(ctx))
	}
	ci := i32(len(s.inline_prepared))
	append(&s.inline_prepared, Inline_Prepared_Entry{node = idx, avail_w = avail_w, prepared = prep})
	s.inline_prep_idx[idx] = ci
	return &s.inline_prepared[ci].prepared
}

@(private = "file")
inline_atom_rel_offsets :: proc(align: Inline_Align, h, a_text, d_text: f32) -> (top, bottom: f32) {
	switch align {
	case .Baseline:
		return -h, 0
	case .Text_Top:
		return -a_text, -a_text + h
	case .Text_Bottom:
		return d_text - h, d_text
	case .Text_Center:
		center := (d_text - a_text) * 0.5
		top = center - h * 0.5
		return top, top + h
	case .Line_Top, .Line_Center, .Line_Bottom:
		return 0, 0
	}
	return 0, 0
}

@(private = "file")
inline_atom_top_from_line_top :: proc(align: Inline_Align, h, a_text, d_text, line_h, baseline: f32) -> f32 {
	switch align {
	case .Line_Top: return 0
	case .Line_Center: return (line_h - h) * 0.5
	case .Line_Bottom: return line_h - h
	case .Baseline: return baseline - h
	case .Text_Top: return baseline - a_text
	case .Text_Bottom: return baseline + d_text - h
	case .Text_Center: return baseline + (d_text - a_text) * 0.5 - h * 0.5
	}
	return baseline - h
}

@(private = "file")
inline_line_metrics :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	items: []Inline_Item,
	metrics: []Inline_Metric,
	res: ^t.Inline_Break_Result,
	ellipses: []Inline_Ellipsis,
	li: int,
) -> Inline_Line_Metrics {
	ln := res.lines[li]
	text_a: f32 = 0
	text_d: f32 = 0
	// Pass 1: text metrics (including geometry-overriding rich spans on this fragment).
	for fi in int(ln.frag_start)..<int(ln.frag_start + ln.frag_count) {
		f := res.frags[fi]
		if int(f.segment) < 0 || int(f.segment) >= len(metrics) { continue }
		m := metrics[f.segment]
		if m.text {
			if m.ascent > text_a { text_a = m.ascent }
			if m.descent > text_d { text_d = m.descent }
			if m.has_spans && f.vis_byte_end > f.byte_start {
				te := text_extra_of(ctx, items[f.segment].node)
				if te != nil && te.spans_idx >= 0 && te.spans_cnt > 0 {
					style := text_style_of(tt, te)
					lo := int(te.spans_idx)
					hi := min(lo + int(te.spans_cnt), len(tt.text_spans))
					for si in lo..<hi {
						sp := tt.text_spans[si]
						if sp.end <= f.byte_start || sp.start >= f.vis_byte_end { continue }
						if sp.font == 0 && sp.font_size == 0 { continue }
						sf := sp.font != 0 ? sp.font : m.font
						ss := sp.font_size != 0 ? f32(sp.font_size) : m.base_size
						smets := face_metrics(ctx, sf, ss)
						slh := text_effective_line_h(smets, style)
						if slh <= 0 { slh = ss * 1.2 }
						sasc := slh * 0.5 + (smets.ascent - smets.descent) * 0.5
						sdesc := slh - sasc
						if sasc > text_a { text_a = sasc }
						if sdesc > text_d { text_d = sdesc }
					}
				}
			}
		}
	}
	has_ell := len(ellipses) > 0 && ellipses[0].line == i32(li)
	if has_ell {
		e := ellipses[0]
		if e.ascent > text_a { text_a = e.ascent }
		if e.descent > text_d { text_d = e.descent }
	}
	// Pass 2: atom contributions.
	a0 := text_a
	d0 := text_d
	max_line_h: f32 = 0
	for fi in int(ln.frag_start)..<int(ln.frag_start + ln.frag_count) {
		f := res.frags[fi]
		if int(f.segment) < 0 || int(f.segment) >= len(metrics) { continue }
		m := metrics[f.segment]
		if m.text { continue }
		if m.align == .Line_Top || m.align == .Line_Center || m.align == .Line_Bottom {
			if m.height > max_line_h { max_line_h = m.height }
			continue
		}
		top, bottom := inline_atom_rel_offsets(m.align, m.height, text_a, text_d)
		if -top > a0 { a0 = -top }
		if bottom > d0 { d0 = bottom }
	}
	h0 := a0 + d0
	line_h := max(h0, max_line_h)
	extra := (line_h - h0) * 0.5
	return Inline_Line_Metrics{line_h = line_h, baseline = extra + a0, text_a = text_a, text_d = text_d}
}

// inline_measure_extent computes the inline content extent at avail_w without
// writing geometry. When cache_store is true (measure_heights), the prepared
// layout is cached on Layout_Ctx for reuse by inline_position_flow.
inline_measure_extent :: proc(s: ^Layout_Ctx, idx: i32, avail_w: f32, cache_store: bool) -> Vec2 {
	p := inline_get_prepared(s, idx, avail_w, cache_store)
	widest: f32 = 0
	total_h: f32 = 0
	for li in 0..<len(p.result.lines) {
		ln := p.result.lines[li]
		if ln.width > widest { widest = ln.width }
		lm := inline_line_metrics(s.ctx, s.t, p.items, p.metrics, &p.result, p.ellipses, li)
		total_h += lm.line_h
	}
	return Vec2{Px(widest), Px(total_h)}
}

inline_assign_widths :: proc(s: ^Layout_Ctx, idx: i32, inner_w: Px) {
	tree := s.t
	for k := tree.nodes[idx].first; k != -1; k = tree.nodes[k].next {
		if decl_layout(tree.decl[k]) == .Inline {
			inline_assign_widths(s, k, inner_w)
			continue
		}
		if inline_node_is_text(s.ctx, tree, k) && tree.nodes[k].first == -1 {
			continue
		}
		kd := &tree.decl[k]
		kind := decl_w_kind(kd^)
		if kind == .Fill {
			tree.sizes[k].x = clamp_px(inner_w, kd.w_min, kd.w_max)
		} else if kind == .Pct {
			tree.sizes[k].x = clamp_px(Px(f32(inner_w) * f32(kd.w_value)), kd.w_min, kd.w_max)
		}
		if tree.nodes[k].first != -1 || decl_layout(tree.decl[k]) == .Custom {
			assign_widths(s, k)
		}
	}
}

inline_assign_heights :: proc(s: ^Layout_Ctx, idx: i32) {
	tree := s.t
	for k := tree.nodes[idx].first; k != -1; k = tree.nodes[k].next {
		if decl_layout(tree.decl[k]) == .Inline {
			inline_assign_heights(s, k)
			continue
		}
		if inline_node_is_text(s.ctx, tree, k) && tree.nodes[k].first == -1 {
			continue
		}
		if tree.nodes[k].first != -1 || decl_layout(tree.decl[k]) == .Custom {
			assign_heights(s, k)
		}
	}
}

@(private = "file")
inline_union_bbox :: proc(bbox: []Rect, has: []bool, node: i32, r: Rect) {
	if !has[node] {
		bbox[node] = r
		has[node] = true
		return
	}
	b := &bbox[node]
	x0 := min(b.x, r.x)
	y0 := min(b.y, r.y)
	x1 := max(b.x + b.w, r.x + r.w)
	y1 := max(b.y + b.h, r.y + r.h)
	b^ = Rect{x = x0, y = y0, w = x1 - x0, h = y1 - y0}
}

inline_position_flow :: proc(s: ^Layout_Ctx, idx: i32, x, y: Px) {
	ctx := s.ctx
	tt := s.t
	cp := container_params(tt, idx)
	inner_w := tt.sizes[idx].x - cp.pad_left - cp.pad_right
	inner_h := tt.sizes[idx].y - cp.pad_top - cp.pad_bottom
	if inner_w < 0 { inner_w = 0 }
	if inner_h < 0 { inner_h = 0 }
	p := inline_get_prepared(s, idx, f32(inner_w), false)
	items := p.items
	item_groups := p.item_groups
	unique_groups := p.unique_groups
	metrics := p.metrics
	res := &p.result

	// Phase 1: total line height for block vertical alignment.
	line_metrics := make([]Inline_Line_Metrics, len(res.lines), frame_allocator(ctx))
	total_h: f32 = 0
	widest: f32 = 0
	for li in 0..<len(res.lines) {
		lm := inline_line_metrics(ctx, tt, items, metrics, res, p.ellipses, li)
		line_metrics[li] = lm
		total_h += lm.line_h
		if res.lines[li].width > widest { widest = res.lines[li].width }
	}
	content_x := x + cp.pad_left
	content_y := y + cp.pad_top
	line_y: f32 = f32(content_y) + (f32(inner_h) - total_h) * align_factor(cp.text_align.y)
	align_x := align_factor(cp.text_align.x)

	item_bbox := make([]Rect, len(items), frame_allocator(ctx))
	item_has := make([]bool, len(items), frame_allocator(ctx))
	grp_bbox := make([]Rect, len(unique_groups), frame_allocator(ctx))
	grp_has := make([]bool, len(unique_groups), frame_allocator(ctx))
	visible := make([]bool, len(items), frame_allocator(ctx))
	gspans := make([dynamic]Inline_Group_Span, 0, max(len(unique_groups), 4), frame_allocator(ctx))

	for li in 0..<len(res.lines) {
		ln := res.lines[li]
		lm := line_metrics[li]
		lh := lm.line_h
		base := lm.baseline
		line_x := f32(content_x) + (f32(inner_w) - ln.width) * align_x
		pen := line_x
		clear(&gspans)
		for fi in int(ln.frag_start)..<int(ln.frag_start + ln.frag_count) {
			f := res.frags[fi]
			if int(f.segment) < 0 || int(f.segment) >= len(items) { continue }
			seg_i := int(f.segment)
			it := items[seg_i]
			visible[seg_i] = true
			if it.text {
				text_x := pen + f.pad_left
				text_w := max(f.width - f.pad_left - f.pad_right, 0)
				rect := Rect{x = Px(text_x), y = Px(line_y), w = Px(text_w), h = Px(lh)}
				append(&tt.inline_frags, Inline_Frag{
					node = it.node, line = i32(li), rect = rect, baseline = Px(base), text = true,
					byte_start = f.byte_start, vis_byte_end = f.vis_byte_end, byte_end = f.byte_end,
					glyph_start = f.glyph_start, vis_glyph_end = f.vis_glyph_end, glyph_end = f.glyph_end,
					width = text_w,
				})
				inline_union_bbox(item_bbox, item_has, i32(seg_i), rect)
			} else {
				node := it.node
				sz := tt.sizes[node]
				align := metrics[seg_i].align
				ay := line_y + inline_atom_top_from_line_top(align, f32(sz.y), lm.text_a, lm.text_d, lh, base)
				rect := Rect{x = Px(pen + f.pad_left), y = Px(ay), w = sz.x, h = sz.y}
				tt.rects[node] = rect
				tt.content[node] = {sz.x, sz.y}
				if tt.nodes[node].first != -1 || decl_layout(tt.decl[node]) == .Custom {
					position(s, node, rect.x, rect.y)
				}
			}
			for gi in int(it.groups_off)..<int(it.groups_off + it.groups_cnt) {
				gidx := item_groups[gi]
				found := false
				for &sp in gspans {
					if sp.grp_idx == gidx {
						sp.min_x = min(sp.min_x, pen)
						sp.max_x = max(sp.max_x, pen + f.width)
						found = true
						break
					}
				}
				if !found { append(&gspans, Inline_Group_Span{grp_idx = gidx, min_x = pen, max_x = pen + f.width}) }
			}
			pen += f.width
		}
		if len(p.ellipses) > 0 && p.ellipses[0].line == i32(li) {
			e := p.ellipses[0]
			e.rect = Rect{x = Px(pen), y = Px(line_y), w = Px(e.width), h = Px(lh)}
			e.baseline = Px(base)
			append(&tt.inline_ellipses, e)
			pen += e.width
		}
		for sp in gspans {
			ginfo := unique_groups[sp.grp_idx]
			gy := line_y - ginfo.pad_t
			gh := lh + ginfo.pad_t + ginfo.pad_b
			gbase := base + ginfo.pad_t
			rect := Rect{x = Px(sp.min_x), y = Px(gy), w = Px(sp.max_x - sp.min_x), h = Px(gh)}
			append(&tt.inline_frags, Inline_Frag{
				node = ginfo.node, line = i32(li), rect = rect, baseline = Px(gbase), text = false,
				width = sp.max_x - sp.min_x,
			})
			inline_union_bbox(grp_bbox, grp_has, sp.grp_idx, rect)
		}
		line_y += lh
	}

	// Hide overflow nodes dropped by max_lines/ellipsis.
	truncated := false
	for ln in res.lines {
		if ln.truncated { truncated = true; break }
	}
	if truncated {
		group_vis := make([]bool, len(unique_groups), frame_allocator(ctx))
		for i in 0..<len(items) {
			if !visible[i] { continue }
			it := items[i]
			for gi in int(it.groups_off)..<int(it.groups_off + it.groups_cnt) {
				group_vis[item_groups[gi]] = true
			}
		}
		for i in 0..<len(items) {
			if !visible[i] {
				inline_hide_subtree(tt, items[i].node)
			}
		}
		for gi in 0..<len(unique_groups) {
			if !group_vis[gi] {
				tt.nodes[unique_groups[gi].node].flags |= 1 << u32(Node_Flag.Hidden)
			}
		}
	}

	for i in 0..<len(items) {
		if item_has[i] {
			n := items[i].node
			tt.rects[n] = item_bbox[i]
			tt.sizes[n] = {item_bbox[i].w, item_bbox[i].h}
			tt.content[n] = {item_bbox[i].w, item_bbox[i].h}
		}
	}
	for gi in 0..<len(unique_groups) {
		if grp_has[gi] {
			n := unique_groups[gi].node
			tt.rects[n] = grp_bbox[gi]
			tt.sizes[n] = {grp_bbox[gi].w, grp_bbox[gi].h}
			tt.content[n] = {grp_bbox[gi].w, grp_bbox[gi].h}
		}
	}
	tt.content[idx] = {Px(widest + f32(cp.pad_left + cp.pad_right)), Px(total_h + f32(cp.pad_top + cp.pad_bottom))}
}

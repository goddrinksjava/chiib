package ui

// Selection areas (selection groups and range tracking):
// browser-style text selection over the plain labels declared inside
// an area container. One selection exists at a time, held as two
// (text-box key, byte) points — never screen points — so it survives
// scrolls and relayouts, and is dropped when a box it names is gone.
//
// The gesture resolves at end_frame (areas_resolve), after every
// widget has queried the frame's press and called drag_consume:
//   - a press nothing claimed inside the area starts the selection
//     (double click: word, triple: whole box, Shift extends);
//   - a press a widget claimed waits: past the drag slop, if the
//     claimant did not drag_consume, the selection starts at the
//     press point and the claimant's grab is dropped (no click —
//     exactly as a link behaves in a browser).
// Ctrl+C copies when no keyboard widget owns the key (focus_active_last
// gate), Escape drops (peeked, never consumed), a finished drag
// publishes the primary selection. Highlights paint as bands behind
// the glyphs via the walk (Text_Extra.sel_lo/hi + sel_color).

import buf "chiib:buffer"
import r "chiib:render"
import t "chiib:text"

// LINE_SEP is the default fragment separator (the platform line
// separator): a copy puts it between boxes that declared no text_sep.
when ODIN_OS == .Windows {
	LINE_SEP :: "\r\n"
} else {
	LINE_SEP :: "\n"
}

Sel_Unit :: enum u8 { Char, Word, Para }

Text_Pt :: struct {
	key:  u64,
	byte: i32,
}

Area_Sel :: struct {
	area:     u64,
	anchor:   Text_Pt,
	focus:    Text_Pt,
	unit:     Sel_Unit,
	init_lo:  Text_Pt, // unit the gesture began on (word/para keep it whole)
	init_hi:  Text_Pt,
	dragging: bool,
}

Area_Press :: struct {
	area: u64,
	pos:  Vec2,
	owner: u64,
}

Area_State :: struct {
	sel:           Area_Sel,
	has_sel:       bool,
	press:         Area_Press,
	has_press:     bool,
	select_all_key: u64, // honored at the next areas_resolve
	handled_press: bool,
	text:          [dynamic]u8, // selected text as of last frame's resolve
}

// --- group scalar (plan §2.1) ---

// begin_selection sets the running selection group; labels declared
// afterwards snapshot it into their Text_Extra.sel_group. Container
// end() restores the value saved at open, so the scope cannot leak
// past its container even without a matching end_selection.
begin_selection :: proc(ctx: ^Context, group: u32) {
	ctx.select_group = group
}

// end_selection resets the running group to 0 (none).
end_selection :: proc(ctx: ^Context) {
	ctx.select_group = 0
}

@(deferred_in=end_selection_scope)
selection_group_scope :: proc(ctx: ^Context, group: u32) -> bool {
	begin_selection(ctx, group)
	return true
}

end_selection_scope :: proc(ctx: ^Context, _: u32) {
	end_selection(ctx)
}

// --- area container ---

// selection_area_begin opens an area container (Overlay layout; wrap
// its content in row/column as needed). Every plain text box inside
// at any depth participates, nested areas excepted. Returns the
// container node index.
selection_area_begin :: proc(ctx: ^Context, o: Options) -> i32 {
	idx := overlay(ctx, o)
	key := cur_tree(ctx).nodes[idx].key
	assert(key != 0, "selection_area_begin requires a key (area identity)")
	// group for this area: derived from its key, nonzero
	g := key ~ (key >> 32)
	ctx.select_group = u32(g) | 1
	return idx
}

// selection_area_end closes the innermost area: records its span for
// fragments/resolution, asks for the text cursor over selectable text,
// and ends the container (restoring the parent's group).
selection_area_end :: proc(ctx: ^Context) -> i32 {
	if len(ctx.open) == 0 { return -1 }
	idx := ctx.open[len(ctx.open)-1]
	end(ctx)
	append(&ctx.area_spans_rec, [2]i32{idx, i32(len(cur_tree(ctx).nodes))})
	area_close_cursor(ctx, idx)
	return idx
}

@(deferred_in=selection_area_end_scope)
selection_area_scope :: proc(ctx: ^Context, o: Options) -> bool {
	selection_area_begin(ctx, o)
	return true
}

selection_area_end_scope :: proc(ctx: ^Context, _: Options) {
	selection_area_end(ctx)
}

area_close_cursor :: proc(ctx: ^Context, area_node: i32) {
	if ctx.cursor_requested { return }
	items := area_items_list(ctx, area_node, i32(len(cur_tree(ctx).nodes)))
	if _, ok := area_truncated_end_point(ctx, items[:], ctx.mouse.x, ctx.mouse.y); ok {
		cursor_request(ctx, .Text)
		return
	}
	pt := prev_tree(ctx)
	for it in items {
		key := cur_tree(ctx).nodes[it].key
		idx, ok := lookup_prev(ctx, key)
		if !ok { continue }
		if !point_hits_prev_node(ctx, pt, idx, ctx.mouse) { continue }
		if press_shadowed(ctx, pt, idx, ctx.mouse) { continue }
		r := pt.rects[idx]
		if !point_in_rect(ctx.mouse, r) { continue }
		_, inside := text_hit_prev(ctx, idx, ctx.mouse.x, ctx.mouse.y)
		if inside {
			cursor_request(ctx, .Text)
			break
		}
	}
}

point_in_rect :: proc(p: Vec2, r: Rect) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h
}

// --- items & fragments ---

// area_items_list returns current-tree node indices of an area's
// participating text boxes: text extras, non-empty, not NO_SELECT,
// declaration order, nested area spans skipped.
area_items_list :: proc(ctx: ^Context, area_node, span_end: i32) -> [dynamic]i32 {
	tt := cur_tree(ctx)
	items := make([dynamic]i32, 0, 16, frame_allocator(ctx))
	i := area_node + 1
	for i < span_end {
		// nested area? jump past its span
		skipped := false
		for sp in ctx.area_spans_rec {
			if sp[0] == i && sp[0] > area_node {
				i = sp[1]
				skipped = true
				break
			}
		}
		if skipped { continue }
		if int(i) >= len(tt.nodes) { break }
		n := &tt.nodes[i]
		if n.extra_idx >= 0 && n.key != 0 && !node_flag(n, .No_Select) && !inline_atomic_context(tt, i) {
			e := &tt.extras[n.extra_idx]
			if e.kind == .Text {
				te := &e.data.(Text_Extra)
				if extra_text(tt, te) != "" { append(&items, i) }
			}
		}
		i += 1
	}
	return items
}

Text_Fragment :: struct {
	key:   u64, // the text box's key (area_select/find name it)
	order: i32, // node index this frame (comparable across boxes)
	text:  string, // verbatim; borrowed from the frame tree
	sep:   string, // what follows: text_sep or LINE_SEP when unset
}

Text_Fragments :: struct {
	next: i32,
	end:  i32,
	area: i32,
}

// text_fragments_begin starts an iteration over the area keyed
// `area_key` (call after the area closed this frame). Empty when the
// area is unknown or unclosed.
text_fragments_begin :: proc(ctx: ^Context, area_key: u64) -> Text_Fragments {
	tt := cur_tree(ctx)
	for sp in ctx.area_spans_rec {
		if int(sp[0]) < len(tt.nodes) && tt.nodes[sp[0]].key == area_key {
			return Text_Fragments{next = sp[0] + 1, end = sp[1], area = sp[0]}
		}
	}
	return Text_Fragments{next = 0, end = 0, area = 0}
}

// text_fragments_next yields the next fragment (same filter as area
// items: NO_SELECT/empty/nested excluded; off-screen boxes included).
text_fragments_next :: proc(ctx: ^Context, it: ^Text_Fragments) -> (Text_Fragment, bool) {
	tt := cur_tree(ctx)
	for it.next < it.end {
		i := it.next
		skipped := false
		for sp in ctx.area_spans_rec {
			if sp[0] == i && sp[0] > it.area {
				it.next = sp[1]
				skipped = true
				break
			}
		}
		if skipped { continue }
		it.next += 1
		if int(i) >= len(tt.nodes) { continue }
		n := &tt.nodes[i]
		if n.extra_idx < 0 || n.key == 0 || node_flag(n, .No_Select) || inline_atomic_context(tt, i) { continue }
		e := &tt.extras[n.extra_idx]
		if e.kind != .Text { continue }
		te := &e.data.(Text_Extra)
		etext := extra_text(tt, te)
		if etext == "" { continue }
		sep := LINE_SEP
		if node_flag(n, .Has_Text_Sep) {
			sep = extra_text_sep(tt, te)
		} else {
			// Peek next selectable text item for inline separator relation.
			j := it.next
			for j < it.end {
				skip_nested := false
				for sp in ctx.area_spans_rec {
					if sp[0] == j && sp[0] > it.area { j = sp[1]; skip_nested = true; break }
				}
				if skip_nested { continue }
				if int(j) >= len(tt.nodes) { break }
				nn := &tt.nodes[j]
				if nn.extra_idx >= 0 && nn.key != 0 && !node_flag(nn, .No_Select) && !inline_atomic_context(tt, j) {
					ee := &tt.extras[nn.extra_idx]
					if ee.kind == .Text {
						te2 := &ee.data.(Text_Extra)
						if extra_text(tt, te2) != "" {
							sep = fragment_sep_between(ctx, i, j)
							break
						}
					}
				}
				j += 1
			}
		}
		return Text_Fragment{key = n.key, order = i, text = etext, sep = sep}, true
	}
	return {}, false
}

// --- programmatic selection ---

// area_select selects [anchor, focus] in the area keyed `area_key`
// (each a (text box key, byte) point), as if dragged: highlighted and
// copyable from the next resolve. Does not publish the primary.
area_select :: proc(ctx: ^Context, area_key: u64, anchor, focus: Text_Pt) {
	ctx.area.sel = Area_Sel{
		area = area_key, anchor = anchor, focus = focus,
		unit = .Char, init_lo = anchor, init_hi = focus, dragging = false,
	}
	ctx.area.has_sel = true
	ctx.area.has_press = false
}

// select_all asks the area keyed `area_key` to select all its text at
// the next areas_resolve (this frame's, wherever called).
select_all :: proc(ctx: ^Context, area_key: u64) {
	ctx.area.select_all_key = area_key
}

// selection_clear drops the selection, whichever area holds it.
selection_clear :: proc(ctx: ^Context) {
	ctx.area.has_sel = false
	clear(&ctx.area.text)
}

// selection_text returns the selected text as of the last resolve
// (empty when nothing is selected), with copy separators.
selection_text :: proc(ctx: ^Context) -> (string, bool) {
	if !ctx.area.has_sel { return "", false }
	return string(ctx.area.text[:]), true
}

// mark_text paints a band of `color` behind bytes [lo, hi) of the
// text box keyed `key`, this frame (call after the box declared).
// Ranges past the text or off a rune boundary are a programming error.
mark_text :: proc(ctx: ^Context, key: u64, lo, hi: i32, color: r.Color) {
	idx, ok := lookup_cur(ctx, key)
	if !ok { return }
	tt := cur_tree(ctx)
	if idx < 0 || int(idx) >= len(tt.nodes) { return }
	n := &tt.nodes[idx]
	if n.extra_idx < 0 { return }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return }
	te := &e.data.(Text_Extra)
	etext := extra_text(tt, te)
	assert(lo >= 0 && lo <= hi && hi <= i32(len(etext)), "mark_text range outside text")
	assert(is_rune_boundary_str(etext, lo) && is_rune_boundary_str(etext, hi), "mark_text off a rune boundary")
	if hi > lo {
		append(&tt.text_marks, Text_Mark{node = idx, lo = lo, hi = hi, color = {color.r, color.g, color.b, color.a}})
	}
}

is_rune_boundary_str :: proc(s: string, off: i32) -> bool {
	if off <= 0 || off >= i32(len(s)) { return true }
	return (s[off] & 0xC0) != 0x80
}

// text_set_selection stamps the selection byte range on the CURRENT
// tree's text box `key` (band + tint at the walk). Used by area
// resolution; apps may use it for a find-current-match tint.
text_set_selection :: proc(ctx: ^Context, key: u64, lo, hi: i32) {
	idx, ok := lookup_cur(ctx, key)
	if !ok { return }
	tt := cur_tree(ctx)
	n := &tt.nodes[idx]
	if n.extra_idx < 0 { return }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return }
	te := &e.data.(Text_Extra)
	te.sel_lo = lo
	te.sel_hi = hi
}

// --- geometry: pointer -> text byte (previous frame) ---

// text_hit_prev maps a surface point to a byte in the previous
// frame's text node `idx`. inside = the point is over drawn glyphs
// of that row (for the text cursor). Mock mode (no text cache)
// approximates by the mock measure's per-char width.
text_hit_prev :: proc(ctx: ^Context, idx: i32, x, y: Px) -> (i32, bool) {
	pt := prev_tree(ctx)
	if idx < 0 || int(idx) >= len(pt.nodes) { return 0, false }
	n := &pt.nodes[idx]
	if node_flag(n, .Hidden) || n.extra_idx < 0 { return 0, false }
	e := &pt.extras[n.extra_idx]
	if e.kind != .Text { return 0, false }
	te := &e.data.(Text_Extra)
	if frags := inline_frags_of(pt, idx); len(frags) > 0 {
		hit, iok := inline_text_hit_frags(ctx, pt, idx, te, frags, x, y)
		if !iok { return 0, false }
		return hit.byte, hit.inside
	}
	hit, ok := text_hit_geometry(ctx, pt, idx, te, pt.rects[idx], x, y)
	if !ok { return 0, false }
	return hit.byte, hit.inside
}

// area_truncated_end_point maps a point on an inline ellipsis (or past its
// left edge on the truncated last line) to the end of the last selectable
// text run in that inline container, including hidden overflow runs.
area_truncated_end_point :: proc(ctx: ^Context, items: []i32, x, y: Px) -> (Text_Pt, bool) {
	pt := prev_tree(ctx)
	ct := cur_tree(ctx)
	for e in pt.inline_ellipses {
		if f32(y) < f32(e.rect.y) || f32(y) >= f32(e.rect.y + e.rect.h) || f32(x) < f32(e.rect.x) { continue }
		end := pt.ends[e.node]
		if end <= e.node { end = i32(len(pt.nodes)) }
		for ii := len(items) - 1; ii >= 0; ii -= 1 {
			ci := items[ii]
			if ci < 0 || int(ci) >= len(ct.nodes) || ct.nodes[ci].extra_idx < 0 { continue }
			key := ct.nodes[ci].key
			if key == 0 { continue }
			pidx, ok := lookup_prev(ctx, key)
			if !ok || pidx < e.node || pidx >= end { continue }
			te := &ct.extras[ct.nodes[ci].extra_idx].data.(Text_Extra)
			return Text_Pt{key = key, byte = i32(len(extra_text(ct, te)))}, true
		}
	}
	return {}, false
}

// area_point finds the (box, byte) nearest a surface point among
// items: visibly-over boxes first (tier 0), then distance (dy, dx).
// None when no item has previous-frame geometry.
area_point :: proc(ctx: ^Context, items: []i32, x, y: Px) -> (Text_Pt, bool) {
	if p, ok := area_truncated_end_point(ctx, items, x, y); ok { return p, true }
	pt := prev_tree(ctx)
	best_tier := u8(255)
	best_dy: f32 = 1e30
	best_dx: f32 = 1e30
	best_node := i32(-1)
	for it in items {
		key := cur_tree(ctx).nodes[it].key
		idx, ok := lookup_prev(ctx, key)
		if !ok { continue }
		r := pt.rects[idx]
		dy: f32 = 0
		dx: f32 = 0
		tier: u8 = 1
		if frags := inline_frags_of(pt, idx); len(frags) > 0 {
			best_t: u8 = 1
			best_y: f32 = 1e30
			best_x: f32 = 1e30
			found := false
			for f in frags {
				fy: f32 = 0
				if y < f.rect.y { fy = f32(f.rect.y - y) } else if y > f.rect.y + f.rect.h { fy = f32(y - f.rect.y - f.rect.h) }
				fx: f32 = 0
				if x < f.rect.x { fx = f32(f.rect.x - x) } else if x > f.rect.x + f.rect.w { fx = f32(x - f.rect.x - f.rect.w) }
				ft: u8 = point_in_rect({x, y}, f.rect) ? 0 : 1
				if !found || ft < best_t || (ft == best_t && (fy < best_y || (fy == best_y && fx < best_x))) {
					found = true; best_t = ft; best_y = fy; best_x = fx; r = f.rect
				}
			}
			tier = best_t
			dy = best_y
			dx = best_x
		} else {
			if y < r.y { dy = f32(r.y - y) } else if y > r.y + r.h { dy = f32(y - r.y - r.h) }
			if x < r.x { dx = f32(r.x - x) } else if x > r.x + r.w { dx = f32(x - r.x - r.w) }
			tier = point_in_rect({x, y}, r) ? 0 : 1
		}
		// Clamp to the box to test clip/path/ignore at the nearest point;
		// scrolled-out or occluded items never hijack drags.
		tx, ty := x, y
		if tier == 1 {
			tx = clamp(x, r.x, r.x + r.w)
			ty = clamp(y, r.y, r.y + r.h)
			if tx >= r.x + r.w { tx = r.x + r.w - 0.01 }
			if ty >= r.y + r.h { ty = r.y + r.h - 0.01 }
		}
		if !point_hits_prev_node(ctx, pt, idx, Vec2{tx, ty}) { continue }
		if press_shadowed(ctx, pt, idx, Vec2{x, y}) { continue }
		if best_node < 0 || tier < best_tier ||
		   (tier == best_tier && (dy < best_dy || (dy == best_dy && dx < best_dx))) {
			best_node = idx
			best_tier = tier
			best_dy = dy
			best_dx = dx
		}
	}
	if best_node < 0 { return {}, false }
	b, _ := text_hit_prev(ctx, best_node, x, y)
	return Text_Pt{key = pt.nodes[best_node].key, byte = b}, true
}

sane_byte :: proc(text: string, n: i32) -> i32 {
	b := clamp(n, 0, i32(len(text)))
	for b > 0 && b < i32(len(text)) && (text[b] & 0xC0) == 0x80 { b -= 1 }
	return b
}

unit_range_str :: proc(unit: Sel_Unit, text: string, n: i32) -> (i32, i32) {
	switch unit {
	case .Char:
		return n, n
	case .Para:
		return 0, i32(len(text))
	case .Word:
		lo, hi := buf.string_word_range(text, int(n))
		return i32(lo), i32(hi)
	}
	return n, n
}

item_pos :: proc(ctx: ^Context, items: []i32, key: u64) -> (int, bool) {
	tt := cur_tree(ctx)
	for i in 0..<len(items) {
		if tt.nodes[items[i]].key == key { return i, true }
	}
	return 0, false
}

item_text :: proc(ctx: ^Context, items: []i32, pos: int) -> string {
	tt := cur_tree(ctx)
	n := &tt.nodes[items[pos]]
	return extra_text(tt, &tt.extras[n.extra_idx].data.(Text_Extra))
}

left_mouse_down :: proc(ctx: ^Context) -> bool {
	return .Left in ctx.mouse_down
}

// --- resolution (end_frame, before focus arbitration) ---

// areas_resolve runs every closed area's gesture/highlight/copy, in
// close order (nested first). Called from end_frame before
// arbitrate_focus so a stolen grab never focuses its claimant.
areas_resolve :: proc(ctx: ^Context) {
	for si in 0..<len(ctx.area_spans_rec) {
		sp := ctx.area_spans_rec[si]
		area_resolve_one(ctx, sp[0], sp[1])
	}
}

// area_frame_end: a press no area took (outside every area) drops the
// selection, unless it extends it (Shift).
area_frame_end :: proc(ctx: ^Context) {
	mods := ctx.claimant_key != 0 ? ctx.claimant_mods : ctx.press_mods
	if ctx.press_this_frame && !ctx.area.handled_press && mods & Mods_Shift == 0 {
		if ctx.area.has_sel {
			// A pointer-inert selection area keeps its selection when an
			// overlay above it receives a click.
			if idx, ok := lookup_cur(ctx, ctx.area.sel.area); ok {
				if node_flag(&cur_tree(ctx).nodes[idx], .Inert_Pointer) { return }
			}
		}
		ctx.area.has_sel = false
	}
}

area_resolve_one :: proc(ctx: ^Context, area_node, span_end: i32) {
	tt := cur_tree(ctx)
	if int(area_node) >= len(tt.nodes) { return }
	area_key := tt.nodes[area_node].key
	inert_ptr := node_flag(&tt.nodes[area_node], .Inert_Pointer)
	inert_kbd := node_flag(&tt.nodes[area_node], .Inert_Keyboard)
	items := area_items_list(ctx, area_node, span_end)
	_, area_ok := lookup_prev(ctx, area_key)
	if !area_ok { return } // first frame: no geometry yet
	area_rect, _ := last_rect(ctx, area_key)
	press_button := ctx.claimant_key != 0 ? ctx.claimant_button : ctx.press_button
	press_pos := ctx.claimant_key != 0 ? ctx.claimant_pos : ctx.press_pos
	press_mods := ctx.claimant_key != 0 ? ctx.claimant_mods : ctx.press_mods

	// ---- a press inside the area ----
	if !inert_ptr && ctx.press_this_frame && !ctx.area.handled_press && press_button == .Left {
		px, py := press_pos.x, press_pos.y
		if point_in_rect({px, py}, area_rect) {
			ctx.area.handled_press = true
			shift := press_mods & Mods_Shift != 0
			if ctx.claimant_key != 0 {
				// claimed by a widget: maybe a click, maybe a drag
				ctx.area.press = Area_Press{area = area_key, pos = press_pos, owner = ctx.claimant_key}
				ctx.area.has_press = true
				if !shift { ctx.area.has_sel = false }
			} else if hit, ok := area_point(ctx, items[:], px, py); ok {
				unit: Sel_Unit = .Char
				switch ctx.press_count_this {
				case 0, 1: unit = .Char
				case 2: unit = .Word
				case: unit = .Para
				}
				extending := shift && ctx.area.has_sel && ctx.area.sel.area == area_key &&
					can_find(item_pos(ctx, items[:], ctx.area.sel.anchor.key))
				if extending {
					ctx.area.sel.focus = hit
					ctx.area.sel.unit = .Char
					ctx.area.sel.dragging = true
				} else {
					pos, _ := item_pos(ctx, items[:], hit.key)
					lo, hi := unit_range_str(unit, item_text(ctx, items[:], pos), hit.byte)
					ctx.area.sel = Area_Sel{
						area = area_key,
						anchor = {hit.key, lo}, focus = {hit.key, hi},
						unit = unit,
						init_lo = {hit.key, lo}, init_hi = {hit.key, hi},
						dragging = true,
					}
					ctx.area.has_sel = true
				}
			} else {
				ctx.area.has_sel = false
			}
		}
	}

	// ---- a claimed press that became a drag ----
	if !inert_ptr && ctx.area.has_press && ctx.area.press.area == area_key {
		if ctx.pointer_cancel_this_frame {
			ctx.area.has_press = false
		} else if !left_mouse_down(ctx) || ctx.drag_consumed_key == ctx.area.press.owner {
			ctx.area.has_press = false
		} else {
			slop := pointer_drag_slop(ctx, ctx.press_pointer_kind)
			dx := f32(ctx.mouse.x - ctx.area.press.pos.x)
			dy := f32(ctx.mouse.y - ctx.area.press.pos.y)
			if dx * dx + dy * dy >= slop * slop {
				ctx.area.has_press = false
				if hit, ok := area_point(ctx, items[:], ctx.area.press.pos.x, ctx.area.press.pos.y); ok {
					ctx.area.sel = Area_Sel{
						area = area_key, anchor = hit, focus = hit,
						unit = .Char, init_lo = hit, init_hi = hit, dragging = true,
					}
					ctx.area.has_sel = true
					// the claimant never sees a release: no click
					ctx.grab_active = false
					ctx.claimant_key = 0
					ctx.claimant_seq = 0
				}
			}
		}
	}

	// ---- the drag follows the pointer ----
	finished := false
	if !inert_ptr && ctx.area.has_sel && ctx.area.sel.area == area_key && ctx.area.sel.dragging {
		if ctx.pointer_cancel_this_frame {
			ctx.area.sel.dragging = false
		} else if left_mouse_down(ctx) {
			if hit, ok := area_point(ctx, items[:], ctx.mouse.x, ctx.mouse.y); ok {
				s := ctx.area.sel
				switch s.unit {
				case .Char:
					s.focus = hit
				case .Word, .Para:
					pos, pok := item_pos(ctx, items[:], hit.key)
					ipos, iok := item_pos(ctx, items[:], s.init_lo.key)
					if pok && iok {
						ulo, uhi := unit_range_str(s.unit, item_text(ctx, items[:], pos), hit.byte)
						before := pos < ipos || (pos == ipos && hit.byte < s.init_lo.byte)
						if before {
							s.anchor = s.init_hi
							s.focus = {hit.key, ulo}
						} else {
							s.anchor = s.init_lo
							s.focus = {hit.key, uhi}
						}
					}
				}
				ctx.area.sel = s
			}
		} else {
			finished = true
			ctx.area.sel.dragging = false
		}
	}

	// ---- select all: asked, or Ctrl+A over the area ----
	if len(items) == 0 {
		if ctx.area.select_all_key == area_key { ctx.area.select_all_key = 0 }
	}
	if len(items) > 0 {
		asked := ctx.area.select_all_key == area_key
		shortcut := false
		if !inert_kbd && !asked && !ctx.focus_active_last {
			mine := ctx.area.has_sel && ctx.area.sel.area == area_key
			free_over := !inert_ptr && !ctx.area.has_sel && point_in_rect(ctx.mouse, area_rect)
			if (mine || free_over) && key_take_exact(ctx, .Unknown, 'a', Mods_Ctrl) {
				shortcut = true
			}
		}
		if asked || shortcut {
			if asked { ctx.area.select_all_key = 0 }
			first := tt.nodes[items[0]].key
			last_node := &tt.nodes[items[len(items)-1]]
			last_text := extra_text(tt, &tt.extras[last_node.extra_idx].data.(Text_Extra))
			last := last_node.key
			last_len := i32(len(last_text))
			ctx.area.sel = Area_Sel{
				area = area_key,
				anchor = {first, 0}, focus = {last, last_len},
				unit = .Char,
				init_lo = {first, 0}, init_hi = {last, last_len},
				dragging = false,
			}
			ctx.area.has_sel = true
			ctx.area.has_press = false
		}
	}

	// ---- highlight, copy ----
	if !ctx.area.has_sel || ctx.area.sel.area != area_key { return }
	// Escape drops the selection before any bands are stamped this frame
	if !inert_kbd && key_peek(ctx, .Escape, 0, 0) {
		ctx.area.has_sel = false
		clear(&ctx.area.text)
		return
	}
	s := ctx.area.sel
	ai, aok := item_pos(ctx, items[:], s.anchor.key)
	fi, fok := item_pos(ctx, items[:], s.focus.key)
	if !aok || !fok {
		ctx.area.has_sel = false // a named box is gone: drop, never copy
		return
	}
	lo_pos, lo_byte := ai, sane_byte(item_text(ctx, items[:], ai), s.anchor.byte)
	hi_pos, hi_byte := fi, sane_byte(item_text(ctx, items[:], fi), s.focus.byte)
	if lo_pos > hi_pos || (lo_pos == hi_pos && lo_byte > hi_byte) {
		lo_pos, hi_pos = hi_pos, lo_pos
		lo_byte, hi_byte = hi_byte, lo_byte
	}
	clear(&ctx.area.text)
	if lo_pos != hi_pos || lo_byte != hi_byte {
		sep: string = ""
		for p in lo_pos..=hi_pos {
			text := item_text(ctx, items[:], p)
			from := p == lo_pos ? lo_byte : 0
			to := p == hi_pos ? hi_byte : i32(len(text))
			if to > from {
				// stamp the band on this item's extra (walk paints it)
				te := &tt.extras[tt.nodes[items[p]].extra_idx].data.(Text_Extra)
				te.sel_lo = from
				te.sel_hi = to
				if te.sel_color == 0 {
					te.sel_color = pack_srgb8(60, 100, 200, 160)
				}
				if len(ctx.area.text) > 0 {
					for i in 0..<len(sep) { append(&ctx.area.text, sep[i]) }
				}
				for i in from..<to { append(&ctx.area.text, text[i]) }
				// Separator between this item and the next selected item.
				sep = p < hi_pos ? fragment_sep_between(ctx, items[p], items[p + 1]) : ""
			}
		}
	}
	selected := string(ctx.area.text[:])
	if finished && len(selected) > 0 {
		primary_set(ctx, selected)
	}
	if !inert_kbd && len(selected) > 0 && !ctx.focus_active_last && key_take_exact(ctx, .Unknown, 'c', Mods_Ctrl) {
		clipboard_set(ctx, selected)
	}
}

can_find :: proc(pos: int, ok: bool) -> bool { return ok }

fragment_sep :: proc(ctx: ^Context, node: i32) -> string {
	tt := cur_tree(ctx)
	n := &tt.nodes[node]
	if node_flag(n, .Has_Text_Sep) {
		return extra_text_sep(tt, &tt.extras[n.extra_idx].data.(Text_Extra))
	}
	return LINE_SEP
}

fragment_sep_between :: proc(ctx: ^Context, left, right: i32) -> string {
	tt := cur_tree(ctx)
	ln := &tt.nodes[left]
	if node_flag(ln, .Has_Text_Sep) {
		return extra_text_sep(tt, &tt.extras[ln.extra_idx].data.(Text_Extra))
	}
	lr := inline_common_root(tt, left)
	rr := inline_common_root(tt, right)
	if lr >= 0 && lr == rr { return "" }
	return LINE_SEP
}

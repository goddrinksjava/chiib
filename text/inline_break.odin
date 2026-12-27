package text

import "core:mem"
import "core:unicode/utf8"

// Inline_Segment is one item in an inline line-breaking pass: a shaped text
// run over real bytes, or an atomic inline box with an explicit advance.
Inline_Segment_Kind :: enum u8 { Text, Atom }

Inline_Segment :: struct {
	kind:      Inline_Segment_Kind,
	text:      string,     // Text: real source bytes; Atom: empty
	run:       Shaped_Run, // Text: shaped glyphs; Atom: unused
	width:     f32,        // Atom: advance width
	pad_left:  f32,        // Leading inline padding (non-breakable from first item)
	pad_right: f32,        // Trailing inline padding (non-breakable from last item)
}

// Inline_Span_Frag is one segment's contribution to one visual line.
// Atom fragments carry zero byte/glyph ranges and their advance in width.
// `width` includes `pad_left` and `pad_right` when present on this fragment.
Inline_Span_Frag :: struct {
	segment:       i32,
	byte_start:    i32,
	vis_byte_end:  i32,
	byte_end:      i32,
	glyph_start:   i32,
	vis_glyph_end: i32,
	glyph_end:     i32,
	width:         f32,
	pad_left:      f32,
	pad_right:     f32,
}

// Inline_Line_Span is one visual line: a range in the flat fragment stream.
Inline_Line_Span :: struct {
	frag_start: i32,
	frag_count: i32,
	width:      f32,
	truncated:  bool,
}

Inline_Break_Result :: struct {
	lines: []Inline_Line_Span,
	frags: []Inline_Span_Frag,
}

@(private = "file")
IB_Item_Kind :: enum u8 { Glyph, Atom }

@(private = "file")
IB_Item :: struct {
	kind:         IB_Item_Kind,
	seg:          i32,
	gi:           i32,
	cluster:      i32,
	advance:      f32,
	pad_left:     f32,
	pad_right:    f32,
	is_combining: bool,
}

@(private = "file")
IB_Unit :: struct {
	text:            bool, // true = text unit, false = atom
	start:           int,  // item index range [start, end)
	end:             int,
	vis_end:         int,
	full_w:          f32,
	vis_w:           f32,
	hard:            bool,
	no_break_before: bool,
	no_break_after:  bool,
	atom_w:          f32,
}

@(private = "file")
IB_Builder :: struct {
	segments: []Inline_Segment,
	lines:    [dynamic]Inline_Line_Span,
	frags:    [dynamic]Inline_Span_Frag,
}

@(private = "file")
ib_no_break_before_after_atom :: #force_inline proc(r: rune) -> bool {
	cls := LB_Class(uax14_lookup_raw(r) & LB_CLASS_MASK)
	#partial switch cls {
	case .CL, .CP, .EX, .IS, .NS, .SY, .WJ, .ZWJ, .GL, .QU_Pf:
		return true
	}
	return false
}

@(private = "file")
ib_no_break_after_before_atom :: #force_inline proc(r: rune) -> bool {
	cls := LB_Class(uax14_lookup_raw(r) & LB_CLASS_MASK)
	#partial switch cls {
	case .OP, .WJ, .ZWJ, .GL, .QU_Pi:
		return true
	}
	return false
}

@(private = "file")
ib_item_at_byte :: proc(items: []IB_Item, lo, hi: int, global_byte: int) -> int {
	l, h := lo, hi
	for l < h {
		mid := (l + h) / 2
		if int(items[mid].cluster) < global_byte {
			l = mid + 1
		} else {
			h = mid
		}
	}
	return l
}

@(private = "file")
ib_item_width :: proc(items: []IB_Item, lo, hi: int) -> f32 {
	w: f32 = 0
	for i in lo..<hi { w += items[i].advance + items[i].pad_left + items[i].pad_right }
	return w
}

@(private = "file")
ib_emit_line :: proc(b: ^IB_Builder, items: []IB_Item, start, end, visible_end: int, truncated: bool) {
	frag_start := i32(len(b.frags))
	width: f32 = 0
	i := start
	for i < end {
		it := items[i]
		if it.kind == .Atom {
			fw := it.pad_left + it.advance + it.pad_right
			append(&b.frags, Inline_Span_Frag{
				segment = it.seg,
				width = fw,
				pad_left = it.pad_left,
				pad_right = it.pad_right,
			})
			width += fw
			i += 1
			continue
		}
		seg_i := int(it.seg)
		if seg_i < 0 || seg_i >= len(b.segments) { i += 1; continue }
		seg := &b.segments[seg_i]
		// Contiguous glyph items of one segment on this line.
		s := i
		j := i
		for j < end && items[j].kind == .Glyph && int(items[j].seg) == seg_i { j += 1 }
		if j == s { i += 1; continue }
		gi_start := items[s].gi
		gi_end := items[j-1].gi + 1
		vis_items := clamp(visible_end - s, 0, j - s)
		vis_gi_end := gi_start + i32(vis_items)
		byte_start := i32(0)
		if int(gi_start) < len(seg.run.glyphs) { byte_start = i32(seg.run.glyphs[gi_start].cluster) }
		byte_end: i32 = i32(len(seg.text))
		if int(gi_end) < len(seg.run.glyphs) { byte_end = i32(seg.run.glyphs[gi_end].cluster) }
		vis_byte_end := byte_end
		if vis_gi_end < gi_end && int(vis_gi_end) < len(seg.run.glyphs) {
			vis_byte_end = i32(seg.run.glyphs[vis_gi_end].cluster)
		}
		fw := ib_item_width(items, s, s + vis_items)
		pad_l := vis_items > 0 ? items[s].pad_left : 0
		pad_r: f32 = 0
		if vis_items > 0 {
			if s + vis_items == j {
				pad_r = items[j-1].pad_right
			} else if items[j-1].pad_right > 0 {
				pad_r = items[j-1].pad_right
				fw += pad_r
			}
		}
		append(&b.frags, Inline_Span_Frag{
			segment = it.seg,
			byte_start = byte_start,
			vis_byte_end = vis_byte_end,
			byte_end = byte_end,
			glyph_start = gi_start,
			vis_glyph_end = vis_gi_end,
			glyph_end = gi_end,
			width = fw,
			pad_left = pad_l,
			pad_right = pad_r,
		})
		width += fw
		i = j
	}
	append(&b.lines, Inline_Line_Span{
		frag_start = frag_start,
		frag_count = i32(len(b.frags)) - frag_start,
		width = width,
		truncated = truncated,
	})
}

@(private = "file")
ib_next_unit_cluster :: proc(items: []IB_Item, i, limit: int) -> int {
	if i >= limit { return i }
	start := items[i]
	j := i + 1
	for j < limit {
		it := items[j]
		if it.kind != .Glyph || it.seg != start.seg { break }
		if it.cluster == start.cluster || it.is_combining { j += 1; continue }
		break
	}
	return j
}

// break_inline wraps ordered inline segments (shaped text runs and atomic
// widths) into lines. UAX #14 runs over adjacent real text bytes only; atoms
// are unbreakable and offer a break opportunity before/after. The returned
// slices are allocated from allocator.
break_inline :: proc(
	segments: []Inline_Segment,
	max_width: f32,
	mode: Wrap_Mode = .Word,
	max_lines: i32 = 0,
	allocator := context.allocator,
) -> Inline_Break_Result {
	b: IB_Builder
	b.segments = segments
	b.lines.allocator = allocator
	b.frags.allocator = allocator
	free_temps := .Free in mem.query_features(allocator)
	items := make([dynamic]IB_Item, 0, 16, allocator)
	defer if free_temps { delete(items) }
	units := make([dynamic]IB_Unit, 0, 16, allocator)
	defer if free_temps { delete(units) }

	// Build flattened items and break units, processing maximal text zones.
	si := 0
	for si < len(segments) {
		if segments[si].kind == .Atom {
			idx := len(items)
			pl := segments[si].pad_left
			pr := segments[si].pad_right
			aw := segments[si].width + pl + pr
			append(&items, IB_Item{kind = .Atom, seg = i32(si), advance = segments[si].width, pad_left = pl, pad_right = pr})
			append(&units, IB_Unit{text = false, start = idx, end = idx + 1, vis_end = idx + 1, full_w = aw, vis_w = aw, atom_w = aw})
			si += 1
			continue
		}
		zstart := si
		for si < len(segments) && segments[si].kind == .Text { si += 1 }
		zend := si
		zone_len: int
		for k in zstart..<zend { zone_len += len(segments[k].text) }
		if zone_len == 0 {
			// Keep empty text segments out of line breaking.
			continue
		}
		zone_bytes := make([]u8, zone_len, allocator)
		defer if free_temps { delete(zone_bytes) }
		offs := make([]int, zend - zstart, allocator)
		defer if free_temps { delete(offs) }
		pos := 0
		zone_item_start := len(items)
		for k in zstart..<zend {
			seg := &segments[k]
			offs[k - zstart] = pos
			for bi in 0..<len(seg.text) {
				zone_bytes[pos + bi] = seg.text[bi]
			}
			pos += len(seg.text)
			gcnt := len(seg.run.glyphs)
			for gi in 0..<gcnt {
				g := seg.run.glyphs[gi]
				append(&items, IB_Item{
					kind = .Glyph,
					seg = i32(k),
					gi = i32(gi),
					cluster = i32(offs[k - zstart] + int(g.cluster)),
					advance = g.advance,
					pad_left = gi == 0 ? seg.pad_left : 0,
					pad_right = gi == gcnt - 1 ? seg.pad_right : 0,
					is_combining = g.is_combining,
				})
			}
		}
		zone_item_end := len(items)
		zone_text := string(zone_bytes[:])
		zone_unit_start := len(units)

		if mode == .Word {
			it := line_break_iter_init(zone_text)
			seg_bs := 0
			cursor := zone_item_start
			for {
				seg_be, kind, ok := line_break_next(&it)
				if !ok { break }
				hard := kind == .Mandatory && ends_with_hard_break(zone_text, seg_bs, seg_be)
				vis_be := strip_trailing_bytes(zone_text, seg_bs, seg_be, !hard)
				u_start := ib_item_at_byte(items[:], cursor, zone_item_end, seg_bs)
				u_end := ib_item_at_byte(items[:], u_start, zone_item_end, seg_be)
				u_vis := ib_item_at_byte(items[:], u_start, u_end, vis_be)
				cursor = u_end
				if u_vis > u_end { u_vis = u_end }
				if u_vis < u_start { u_vis = u_start }
				if u_end > u_start {
					vis_w := ib_item_width(items[:], u_start, u_vis)
					if u_vis > u_start && u_vis < u_end && items[u_end-1].pad_right > 0 {
						vis_w += items[u_end-1].pad_right
					}
					append(&units, IB_Unit{
						text = true, start = u_start, end = u_end, vis_end = u_vis,
						full_w = ib_item_width(items[:], u_start, u_end),
						vis_w = vis_w,
						hard = hard,
					})
				} else if hard {
					// Empty logical line from a hard break at a zone edge.
					append(&units, IB_Unit{text = true, start = u_start, end = u_start, vis_end = u_start, hard = true})
				}
				if seg_be >= len(zone_text) && !hard { break }
				seg_bs = seg_be
				if seg_be >= len(zone_text) {
					if hard && zend == len(segments) {
						// Trailing empty line after final hard break.
						append(&units, IB_Unit{text = true, start = zone_item_end, end = zone_item_end, vis_end = zone_item_end, hard = true})
					}
					break
				}
			}
			// Glue punctuation to adjacent atoms so `[icon].` and `([icon]` do not orphan.
			if len(units) > zone_unit_start {
				if zstart > 0 && segments[zstart-1].kind == .Atom {
					r, w := utf8.decode_rune_in_string(zone_text)
					if w > 0 && ib_no_break_before_after_atom(r) {
						units[zone_unit_start].no_break_before = true
					}
				}
				if zend < len(segments) && segments[zend].kind == .Atom {
					last_u := &units[len(units)-1]
					if !last_u.hard {
						r, w := utf8.decode_last_rune_in_string(zone_text)
						if w > 0 && ib_no_break_after_before_atom(r) {
							last_u.no_break_after = true
						}
					}
				}
			}
		} else if mode == .Char {
			it := line_break_iter_init(zone_text)
			para_bs := 0
			cursor := zone_item_start
			for {
				brk, kind, ok := line_break_next(&it)
				if !ok { break }
				if kind != .Mandatory { continue }
				hard := ends_with_hard_break(zone_text, para_bs, brk)
				vis_be := strip_trailing_bytes(zone_text, para_bs, brk, false)
				p_start := ib_item_at_byte(items[:], cursor, zone_item_end, para_bs)
				p_end := ib_item_at_byte(items[:], p_start, zone_item_end, brk)
				p_vis := ib_item_at_byte(items[:], p_start, p_end, vis_be)
				cursor = p_end
				if p_vis > p_end { p_vis = p_end }
				ci := p_start
				last_added := -1
				for ci < p_vis {
					cn := ib_next_unit_cluster(items[:], ci, p_vis)
					if cn <= ci { break }
					w := ib_item_width(items[:], ci, cn)
					append(&units, IB_Unit{text = true, start = ci, end = cn, vis_end = cn, full_w = w, vis_w = w})
					last_added = len(units) - 1
					ci = cn
				}
				if last_added >= 0 && hard { units[last_added].hard = true }
				if last_added < 0 && hard {
					append(&units, IB_Unit{text = true, start = p_start, end = p_start, vis_end = p_start, hard = true})
				}
				if brk >= len(zone_text) {
					if hard && zend == len(segments) {
						append(&units, IB_Unit{text = true, start = zone_item_end, end = zone_item_end, vis_end = zone_item_end, hard = true})
					}
					break
				}
				para_bs = brk
			}
		} else { // .None
			it := line_break_iter_init(zone_text)
			para_bs := 0
			cursor := zone_item_start
			for {
				brk, kind, ok := line_break_next(&it)
				if !ok { break }
				if kind != .Mandatory { continue }
				hard := ends_with_hard_break(zone_text, para_bs, brk)
				vis_be := strip_trailing_bytes(zone_text, para_bs, brk, false)
				u_start := ib_item_at_byte(items[:], cursor, zone_item_end, para_bs)
				u_end := ib_item_at_byte(items[:], u_start, zone_item_end, brk)
				u_vis := ib_item_at_byte(items[:], u_start, u_end, vis_be)
				cursor = u_end
				if u_vis > u_end { u_vis = u_end }
				if u_end > u_start {
					append(&units, IB_Unit{
						text = true, start = u_start, end = u_end, vis_end = u_vis,
						full_w = ib_item_width(items[:], u_start, u_end),
						vis_w = ib_item_width(items[:], u_start, u_vis),
						hard = hard,
					})
				}
				if brk >= len(zone_text) {
					if hard && zend == len(segments) {
						append(&units, IB_Unit{text = true, start = zone_item_end, end = zone_item_end, vis_end = zone_item_end, hard = true})
					}
					break
				}
				para_bs = brk
			}
		}
	}

	if len(units) == 0 {
		ib_emit_line(&b, items[:], 0, 0, 0, false)
		return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]}
	}

	// Greedy line build over units. Items are contiguous across units.
	line_start := 0
	line_full_w: f32 = 0
	line_has := false
	emitted: i32 = 0
	last_vis_end := 0
	last_end := 0
	last_hard := false
	soft_wrap := mode != .None && max_width > 0
	ui := 0
	for ui < len(units) {
		grp_end := ui + 1
		if mode == .Word {
			for grp_end < len(units) && !units[grp_end-1].hard &&
				(units[grp_end-1].no_break_after || units[grp_end].no_break_before) {
				grp_end += 1
			}
		}
		grp_full_w: f32 = 0
		grp_vis_w: f32 = 0
		for k in ui..<grp_end {
			grp_full_w += units[k].full_w
			if k + 1 < grp_end {
				grp_vis_w += units[k].full_w
			} else {
				grp_vis_w += units[k].vis_w
			}
		}
		u := units[ui]
		u_last := units[grp_end-1]
		// Wrap before a break group if it doesn't fit on a non-empty line.
		if soft_wrap && line_has && line_full_w + grp_vis_w > max_width {
			trunc := max_lines > 0 && emitted + 1 >= max_lines
			ib_emit_line(&b, items[:], line_start, last_end, last_vis_end, trunc)
			emitted += 1
			if trunc {
				return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]}
			}
			line_start = u.start
			line_full_w = 0
			line_has = false
		}
		// Word-mode cluster fallback for a single overlong text unit on an empty line.
		if soft_wrap && !line_has && mode == .Word && grp_end == ui + 1 && u.text && u.vis_w > max_width && u.vis_end > u.start {
			cluster_start := u.start
			ci := u.start
			line_full_w = 0
			line_has = false
			for ci < u.vis_end {
				cn := ib_next_unit_cluster(items[:], ci, u.vis_end)
				if cn <= ci { break }
				cw := ib_item_width(items[:], ci, cn)
				if line_has && line_full_w + cw > max_width {
					trunc := max_lines > 0 && emitted + 1 >= max_lines
					ib_emit_line(&b, items[:], cluster_start, ci, ci, trunc)
					emitted += 1
					if trunc { return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]} }
					cluster_start = ci
					line_full_w = 0
					line_has = false
				}
				line_full_w += cw
				line_has = true
				ci = cn
			}
			line_start = cluster_start
			last_vis_end = u.vis_end
			last_end = u.end
			last_hard = u.hard
			if u.hard {
				trunc := max_lines > 0 && emitted + 1 >= max_lines && ui + 1 < len(units)
				ib_emit_line(&b, items[:], line_start, last_end, last_vis_end, trunc)
				emitted += 1
				if trunc { return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]} }
				line_start = u.end
				line_full_w = 0
				line_has = false
				last_vis_end = u.end
				last_end = u.end
				last_hard = false
			}
			ui += 1
			continue
		}
		if !line_has {
			line_start = u.start
			line_full_w = grp_full_w
			line_has = true
		} else {
			line_full_w += grp_full_w
		}
		last_vis_end = u_last.vis_end
		last_end = u_last.end
		last_hard = u_last.hard
		if u_last.hard {
			trunc := max_lines > 0 && emitted + 1 >= max_lines && grp_end < len(units)
			ib_emit_line(&b, items[:], line_start, last_end, last_vis_end, trunc)
			emitted += 1
			if trunc { return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]} }
			line_start = u_last.end
			line_full_w = 0
			line_has = false
			last_vis_end = u_last.end
			last_end = u_last.end
			last_hard = false
		}
		ui = grp_end
	}
	if line_has || emitted == 0 {
		// Plain EOT: keep trailing spaces when they fit in the line budget.
		vis_end := last_vis_end
		if !last_hard && mode == .Word {
			last_u := units[len(units)-1]
			// trailing spaces are included in full width; include if they fit
			if !soft_wrap || line_full_w <= max_width {
				vis_end = last_end
			}
		}
		ib_emit_line(&b, items[:], line_start, last_end, vis_end, false)
	}
	return Inline_Break_Result{lines = b.lines[:], frags = b.frags[:]}
}

break_inline_free :: proc(res: ^Inline_Break_Result, allocator := context.allocator) {
	if res == nil { return }
	if .Free in mem.query_features(allocator) {
		delete(res.lines, allocator)
		delete(res.frags, allocator)
	}
	res^ = {}
}

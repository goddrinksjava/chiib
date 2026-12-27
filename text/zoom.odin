package text

import "core:math"
import "core:unicode/utf8"

// font_px_step snaps a target pixel size to a cache-friendly geometric
// ladder (4 steps per octave: 2^(ceil(log2(px)*4)/4), clamped to
// [4, 256]) and returns the remainder squish in [0, 1/4) so callers can
// scale the stepped text back down via paint squish without upscaling
// blur or glyph-atlas thrash. stepped_px * (1 - squish) == target_px.
font_px_step :: proc(target_px: f32) -> (stepped_px: f32, squish: f32) {
	x := target_px
	if !(x > 0) { x = 4 }
	if x < 4 { x = 4 }
	if x > 256 { x = 256 }
	l := math.log2(x) * f32(4)
	stepped := math.pow(f32(2), math.ceil(l) / f32(4))
	if stepped < x { stepped = x }
	if stepped > 256 { stepped = 256 }
	s := f32(1) - x / stepped
	if s < 0 { s = 0 }
	if s >= 0.25 { s = 0.25 }
	return stepped, s
}

// fit_prefix returns the largest UTF-8 cluster boundary in text_str
// whose cumulative shaped advance fits max_width, plus that width.
fit_prefix :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32,
	max_width: f32, letter_spacing: f32 = 0) -> (byte_end: int, width: f32) {
	if len(text_str) == 0 || !(max_width > 0) { return 0, 0 }
	run := shape_run(cache, text_str, font, size_px, letter_spacing)
	pen: f32 = 0
	i := 0
	for i < len(run.glyphs) {
		c := int(run.glyphs[i].cluster)
		adv: f32 = 0
		for i < len(run.glyphs) && int(run.glyphs[i].cluster) == c {
			adv += run.glyphs[i].advance
			i += 1
		}
		if pen + adv > max_width { return c, pen }
		pen += adv
	}
	return len(text_str), pen
}

// Line_Span is one visual line of a shaped run.
// Logical ranges [byte_start, byte_end) and [glyph_start, glyph_end)
// partition the source text and glyph slice contiguously (including
// hanging break spaces and hard-break characters). Visual ranges
// [byte_start, vis_byte_end) and [glyph_start, vis_glyph_end) exclude
// hanging break whitespace and hard-break characters; `width` is the
// advance sum over [glyph_start, vis_glyph_end).
Line_Span :: struct {
	byte_start:    int,
	vis_byte_end:  int,
	byte_end:      int,
	glyph_start:   int,
	vis_glyph_end: int,
	glyph_end:     int,
	width:         f32,
	truncated:     bool,
}

Line_Sink :: proc(span: Line_Span, user: rawptr)

@(private = "package")
is_hard_break_rune :: #force_inline proc(r: rune) -> bool {
	cls := LB_Class(uax14_lookup_raw(r) & LB_CLASS_MASK)
	return cls == .BK || cls == .CR || cls == .LF || cls == .NL
}

@(private = "package")
is_hang_space_rune :: #force_inline proc(r: rune) -> bool {
	cls := LB_Class(uax14_lookup_raw(r) & LB_CLASS_MASK)
	return cls == .SP || cls == .ZW
}

@(private = "package")
ends_with_hard_break :: proc(s: string, lo, hi: int) -> bool {
	if hi <= lo { return false }
	r, _ := utf8.decode_last_rune_in_string(s[lo:hi])
	return is_hard_break_rune(r)
}

@(private = "package")
strip_trailing_bytes :: proc(s: string, lo, hi: int, strip_spaces: bool) -> int {
	p := hi
	for p > lo {
		r, w := utf8.decode_last_rune_in_string(s[lo:p])
		if w <= 0 { break }
		if is_hard_break_rune(r) || (strip_spaces && is_hang_space_rune(r)) {
			p -= w
			continue
		}
		break
	}
	return p
}

@(private = "file")
glyphs_up_to_byte :: proc(glyphs: []Glyph, start_gi, byte_lim: int) -> (gi: int, adv: f32) {
	gi = start_gi
	for gi < len(glyphs) && int(glyphs[gi].cluster) < byte_lim {
		adv += glyphs[gi].advance
		gi += 1
	}
	return gi, adv
}

// next_cluster_end returns the glyph index past the atomic cluster starting at
// `gi` (same cluster byte offset plus any following combining glyphs), along
// with the cluster's total advance.
@(private = "file")
next_cluster_end :: proc(glyphs: []Glyph, gi: int) -> (end_gi: int, adv: f32) {
	if gi >= len(glyphs) { return gi, 0 }
	c := glyphs[gi].cluster
	adv = glyphs[gi].advance
	end_gi = gi + 1
	for end_gi < len(glyphs) {
		g := glyphs[end_gi]
		if g.cluster == c || g.is_combining {
			adv += g.advance
			end_gi += 1
		} else {
			break
		}
	}
	return end_gi, adv
}

// emit_mandatory_only splits only on hard-break characters (no soft wrap).
@(private = "file")
emit_mandatory_only :: proc(
	run: Shaped_Run,
	text_str: string,
	max_width: f32,
	max_lines: i32,
	emit: Line_Sink,
	user: rawptr,
) {
	if len(text_str) == 0 && len(run.glyphs) == 0 {
		emit(Line_Span{}, user)
		return
	}

	line_bs := 0
	line_gs := 0
	emitted: i32 = 0
	it := line_break_iter_init(text_str)
	for brk, kind, ok := line_break_next(&it); ok; brk, kind, ok = line_break_next(&it) {
		if kind != .Mandatory { continue }
		hard := ends_with_hard_break(text_str, line_bs, brk)
		vis_be := strip_trailing_bytes(text_str, line_bs, brk, false)
		vis_ge, vis_w := glyphs_up_to_byte(run.glyphs, line_gs, vis_be)
		full_ge, _ := glyphs_up_to_byte(run.glyphs, vis_ge, brk)
		has_more := brk < len(text_str) || hard
		is_last_allowed := max_lines > 0 && emitted + 1 >= max_lines
		if is_last_allowed {
			overflow_w := max_width > 0 && vis_w > max_width
			emit(Line_Span{
				byte_start    = line_bs,
				vis_byte_end  = vis_be,
				byte_end      = brk,
				glyph_start   = line_gs,
				vis_glyph_end = vis_ge,
				glyph_end     = full_ge,
				width         = vis_w,
				truncated     = has_more || overflow_w,
			}, user)
			return
		}
		emit(Line_Span{
			byte_start    = line_bs,
			vis_byte_end  = vis_be,
			byte_end      = brk,
			glyph_start   = line_gs,
			vis_glyph_end = vis_ge,
			glyph_end     = full_ge,
			width         = vis_w,
			truncated     = false,
		}, user)
		emitted += 1
		line_bs = brk
		line_gs = full_ge
		if brk == len(text_str) && hard {
			// Text ended with an explicit newline: emit the trailing empty line.
			emit(Line_Span{
				byte_start    = brk,
				vis_byte_end  = brk,
				byte_end      = brk,
				glyph_start   = full_ge,
				vis_glyph_end = full_ge,
				glyph_end     = full_ge,
				width         = 0,
				truncated     = false,
			}, user)
			emitted += 1
		}
	}
	if emitted == 0 {
		emit(Line_Span{
			byte_start    = 0,
			vis_byte_end  = len(text_str),
			byte_end      = len(text_str),
			glyph_start   = 0,
			vis_glyph_end = len(run.glyphs),
			glyph_end     = len(run.glyphs),
			width         = run.width,
		}, user)
	}
}

// emit_char_wrapped greedily breaks on cluster boundaries plus hard breaks.
@(private = "file")
emit_char_wrapped :: proc(
	run: Shaped_Run,
	text_str: string,
	max_width: f32,
	max_lines: i32,
	emit: Line_Sink,
	user: rawptr,
) {
	if len(run.glyphs) == 0 {
		emit(Line_Span{byte_end = len(text_str), vis_byte_end = len(text_str)}, user)
		return
	}
	line_bs := 0
	line_gs := 0
	emitted: i32 = 0

	// Split first by mandatory hard breaks, then cluster-wrap each paragraph.
	it := line_break_iter_init(text_str)
	for brk, kind, ok := line_break_next(&it); ok; brk, kind, ok = line_break_next(&it) {
		if kind != .Mandatory { continue }
		hard := ends_with_hard_break(text_str, line_bs, brk)
		vis_be := strip_trailing_bytes(text_str, line_bs, brk, false)
		para_vis_ge, _ := glyphs_up_to_byte(run.glyphs, line_gs, vis_be)
		para_full_ge, _ := glyphs_up_to_byte(run.glyphs, para_vis_ge, brk)

		cur_bs := line_bs
		cur_gs := line_gs
		cur_w: f32 = 0
		gi := line_gs
		for gi < para_vis_ge {
			nxt_gi, c_adv := next_cluster_end(run.glyphs, gi)
			if nxt_gi > para_vis_ge {
				nxt_gi = para_vis_ge
				c_adv = 0
				for k in gi..<nxt_gi { c_adv += run.glyphs[k].advance }
			}
			if cur_w > 0 && cur_w + c_adv > max_width {
				cut_b := int(run.glyphs[gi].cluster)
				if cut_b < cur_bs { cut_b = cur_bs }
				if cut_b > vis_be { cut_b = vis_be }
				if max_lines > 0 && emitted + 1 >= max_lines {
					emit(Line_Span{
						byte_start    = cur_bs,
						vis_byte_end  = cut_b,
						byte_end      = cut_b,
						glyph_start   = cur_gs,
						vis_glyph_end = gi,
						glyph_end     = gi,
						width         = cur_w,
						truncated     = true,
					}, user)
					return
				}
				emit(Line_Span{
					byte_start    = cur_bs,
					vis_byte_end  = cut_b,
					byte_end      = cut_b,
					glyph_start   = cur_gs,
					vis_glyph_end = gi,
					glyph_end     = gi,
					width         = cur_w,
					truncated     = false,
				}, user)
				emitted += 1
				cur_bs = cut_b
				cur_gs = gi
				cur_w = 0
			}
			cur_w += c_adv
			gi = nxt_gi
		}

		// Close paragraph line
		has_more := brk < len(text_str) || hard
		if max_lines > 0 && emitted + 1 >= max_lines && has_more {
			emit(Line_Span{
				byte_start    = cur_bs,
				vis_byte_end  = vis_be,
				byte_end      = brk,
				glyph_start   = cur_gs,
				vis_glyph_end = para_vis_ge,
				glyph_end     = para_full_ge,
				width         = cur_w,
				truncated     = true,
			}, user)
			return
		}
		emit(Line_Span{
			byte_start    = cur_bs,
			vis_byte_end  = vis_be,
			byte_end      = brk,
			glyph_start   = cur_gs,
			vis_glyph_end = para_vis_ge,
			glyph_end     = para_full_ge,
			width         = cur_w,
			truncated     = false,
		}, user)
		emitted += 1
		line_bs = brk
		line_gs = para_full_ge
		if brk == len(text_str) && hard {
			emit(Line_Span{
				byte_start    = brk,
				vis_byte_end  = brk,
				byte_end      = brk,
				glyph_start   = para_full_ge,
				vis_glyph_end = para_full_ge,
				glyph_end     = para_full_ge,
				width         = 0,
				truncated     = false,
			}, user)
			emitted += 1
		}
	}
}

// emit_word_wrapped breaks at UAX #14 opportunities, hangs break whitespace at
// line ends, honors mandatory breaks, and falls back to cluster breaking when
// a single unbroken token exceeds max_width.
@(private = "file")
emit_word_wrapped :: proc(
	run: Shaped_Run,
	text_str: string,
	max_width: f32,
	max_lines: i32,
	emit: Line_Sink,
	user: rawptr,
) {
	if len(run.glyphs) == 0 {
		emit(Line_Span{byte_end = len(text_str), vis_byte_end = len(text_str)}, user)
		return
	}

	line_bs := 0
	line_vis_be := 0
	line_be := 0
	line_gs := 0
	line_vis_ge := 0
	line_ge := 0
	line_vis_w: f32 = 0
	line_full_w: f32 = 0
	line_has := false
	emitted: i32 = 0

	seg_bs := 0
	seg_gs := 0

	it := line_break_iter_init(text_str)
	for seg_be, kind, ok := line_break_next(&it); ok; seg_be, kind, ok = line_break_next(&it) {
		hard := kind == .Mandatory && ends_with_hard_break(text_str, seg_bs, seg_be)
		is_eot := seg_be == len(text_str) && !hard

		// Strip hanging spaces on breakable segments (not at plain end-of-text
		// unless the trailing space itself would overflow max_width).
		seg_vis_be := strip_trailing_bytes(text_str, seg_bs, seg_be, !hard)
		seg_vis_ge, seg_ink_w := glyphs_up_to_byte(run.glyphs, seg_gs, seg_vis_be)
		seg_ge, seg_tail_w := glyphs_up_to_byte(run.glyphs, seg_vis_ge, seg_be)
		seg_full_w := seg_ink_w + seg_tail_w

		// Check if this segment fits on the current line.
		if line_has && line_full_w + seg_ink_w > max_width {
			// Wrap before this segment.
			if max_lines > 0 && emitted + 1 >= max_lines {
				emit(Line_Span{
					byte_start    = line_bs,
					vis_byte_end  = line_vis_be,
					byte_end      = line_be,
					glyph_start   = line_gs,
					vis_glyph_end = line_vis_ge,
					glyph_end     = line_ge,
					width         = line_vis_w,
					truncated     = true,
				}, user)
				return
			}
			emit(Line_Span{
				byte_start    = line_bs,
				vis_byte_end  = line_vis_be,
				byte_end      = line_be,
				glyph_start   = line_gs,
				vis_glyph_end = line_vis_ge,
				glyph_end     = line_ge,
				width         = line_vis_w,
				truncated     = false,
			}, user)
			emitted += 1
			line_bs = seg_bs
			line_vis_be = seg_bs
			line_be = seg_bs
			line_gs = seg_gs
			line_vis_ge = seg_gs
			line_ge = seg_gs
			line_vis_w = 0
			line_full_w = 0
			line_has = false
		}

		// Does the unbroken token itself exceed max_width on an empty line?
		if !line_has && seg_ink_w > max_width {
			cur_bs := seg_bs
			cur_gs := seg_gs
			cur_w: f32 = 0
			gi := seg_gs
			for gi < seg_vis_ge {
				nxt_gi, c_adv := next_cluster_end(run.glyphs, gi)
				if nxt_gi > seg_vis_ge {
					nxt_gi = seg_vis_ge
					c_adv = 0
					for k in gi..<nxt_gi { c_adv += run.glyphs[k].advance }
				}
				if cur_w > 0 && cur_w + c_adv > max_width {
					cut_b := int(run.glyphs[gi].cluster)
					if cut_b < cur_bs { cut_b = cur_bs }
					if cut_b > seg_vis_be { cut_b = seg_vis_be }
					if max_lines > 0 && emitted + 1 >= max_lines {
						emit(Line_Span{
							byte_start    = cur_bs,
							vis_byte_end  = cut_b,
							byte_end      = cut_b,
							glyph_start   = cur_gs,
							vis_glyph_end = gi,
							glyph_end     = gi,
							width         = cur_w,
							truncated     = true,
						}, user)
						return
					}
					emit(Line_Span{
						byte_start    = cur_bs,
						vis_byte_end  = cut_b,
						byte_end      = cut_b,
						glyph_start   = cur_gs,
						vis_glyph_end = gi,
						glyph_end     = gi,
						width         = cur_w,
						truncated     = false,
					}, user)
					emitted += 1
					cur_bs = cut_b
					cur_gs = gi
					cur_w = 0
				}
				cur_w += c_adv
				gi = nxt_gi
			}
			line_bs = cur_bs
			line_gs = cur_gs
			line_vis_be = seg_vis_be
			line_vis_ge = seg_vis_ge
			line_vis_w = cur_w
			line_be = seg_be
			line_ge = seg_ge
			line_full_w = cur_w + seg_tail_w
			line_has = true
		} else {
			// Append segment onto current line.
			if !line_has {
				line_bs = seg_bs
				line_gs = seg_gs
				if seg_vis_be > seg_bs {
					line_vis_be = seg_vis_be
					line_vis_ge = seg_vis_ge
					line_vis_w = seg_ink_w
				} else {
					// Pure whitespace segment at start of line
					line_vis_be = seg_vis_be
					line_vis_ge = seg_vis_ge
					line_vis_w = 0
				}
				line_be = seg_be
				line_ge = seg_ge
				line_full_w = seg_full_w
				line_has = true
			} else {
				if seg_vis_be > seg_bs {
					line_vis_be = seg_vis_be
					line_vis_ge = seg_vis_ge
					line_vis_w = line_full_w + seg_ink_w
				}
				line_be = seg_be
				line_ge = seg_ge
				line_full_w += seg_full_w
			}
		}

		// Plain end-of-text: if trailing spaces fit inside max_width, keep them
		// in the visual span so unwrapped single-line measurement matches run.width.
		if is_eot && line_full_w <= max_width {
			line_vis_be = line_be
			line_vis_ge = line_ge
			line_vis_w = line_full_w
		}

		// Mandatory hard break forces a new line immediately.
		if hard {
			has_more := seg_be < len(text_str) || hard
			if max_lines > 0 && emitted + 1 >= max_lines && has_more {
				emit(Line_Span{
					byte_start    = line_bs,
					vis_byte_end  = line_vis_be,
					byte_end      = line_be,
					glyph_start   = line_gs,
					vis_glyph_end = line_vis_ge,
					glyph_end     = line_ge,
					width         = line_vis_w,
					truncated     = true,
				}, user)
				return
			}
			emit(Line_Span{
				byte_start    = line_bs,
				vis_byte_end  = line_vis_be,
				byte_end      = line_be,
				glyph_start   = line_gs,
				vis_glyph_end = line_vis_ge,
				glyph_end     = line_ge,
				width         = line_vis_w,
				truncated     = false,
			}, user)
			emitted += 1
			line_bs = seg_be
			line_vis_be = seg_be
			line_be = seg_be
			line_gs = seg_ge
			line_vis_ge = seg_ge
			line_ge = seg_ge
			line_vis_w = 0
			line_full_w = 0
			line_has = false
			if seg_be == len(text_str) {
				// Trailing empty line after final hard break.
				emit(Line_Span{
					byte_start    = seg_be,
					vis_byte_end  = seg_be,
					byte_end      = seg_be,
					glyph_start   = seg_ge,
					vis_glyph_end = seg_ge,
					glyph_end     = seg_ge,
					width         = 0,
					truncated     = false,
				}, user)
				emitted += 1
			}
		}

		seg_bs = seg_be
		seg_gs = seg_ge
	}

	if line_has || emitted == 0 {
		emit(Line_Span{
			byte_start    = line_bs,
			vis_byte_end  = line_vis_be,
			byte_end      = line_be,
			glyph_start   = line_gs,
			vis_glyph_end = line_vis_ge,
			glyph_end     = line_ge,
			width         = line_vis_w,
			truncated     = false,
		}, user)
	}
}

// break_lines_each is the single shared line-breaking engine in chiib:text.
// measure_run, break_lines, and chiib:ui walk/selection/editor all dispatch
// through it so layout, paint, selection, and editor stay identical.
break_lines_each :: proc(
	run: Shaped_Run,
	text_str: string,
	max_width: f32,
	max_lines: i32,
	mode: Wrap_Mode,
	emit: Line_Sink,
	user: rawptr,
) {
	if mode == .None || !(max_width > 0) {
		emit_mandatory_only(run, text_str, max_width, max_lines, emit, user)
		return
	}
	switch mode {
	case .Word:
		emit_word_wrapped(run, text_str, max_width, max_lines, emit, user)
	case .Char:
		emit_char_wrapped(run, text_str, max_width, max_lines, emit, user)
	case .None:
		emit_mandatory_only(run, text_str, max_width, max_lines, emit, user)
	}
}

// break_lines wraps a shaped run at max_width using `mode` (default .Word:
// UAX #14 word-boundary breaking with cluster fallback for overlong tokens)
// and caps at `max_lines` (0 = unbounded). Caller owns the returned slice.
break_lines :: proc(
	run: Shaped_Run,
	text_str: string,
	max_width: f32,
	mode: Wrap_Mode = .Word,
	max_lines: i32 = 0,
	allocator := context.allocator,
) -> []Line_Span {
	Collector :: struct {
		out: [dynamic]Line_Span,
	}
	col := Collector{out = make([dynamic]Line_Span, 0, 4, allocator)}
	sink :: proc(span: Line_Span, user: rawptr) {
		c := cast(^Collector)user
		append(&c.out, span)
	}
	break_lines_each(run, text_str, max_width, max_lines, mode, sink, &col)
	return col.out[:]
}

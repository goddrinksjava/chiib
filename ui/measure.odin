package ui

// Build-time text measurement, caret/byte walks and the current-tree hit
// map. Measurement and hit testing consume the same line layout helper as
// the box walk (text_layout_box -> text_layout_lines), so solved boxes,
// painted lines, selection bands and pointer mapping cannot drift.

import t "chiib:text"

// Text_Constraints configures measure_text_metrics. The zero value is one
// unwrapped line, no spacing, face-metrics line height, hinted, unbounded,
// no ellipsis.
Text_Constraints :: struct {
	max_w:          Px,
	wrap:           Wrap_Mode,
	letter_spacing: f32,
	line_height:    Px,
	hinting:        Hinting_Mode,
	max_lines:      i32,
	ellipsis:       bool,
}

// Text_Line is one visual line of the measured text in absolute source
// byte offsets (the Text_Seg/editor convention). vis_end excludes trailing
// break whitespace; sel_end keeps it. width is the drawn line width and
// includes the ellipsis trailer when the line carries one.
Text_Line :: struct {
	start:   i32,
	vis_end: i32,
	sel_end: i32,
	width:   f32,
}

// Text_Metrics is the result of measure_text_metrics. Lines, heights and
// the shaped run borrow the frame arena / shaping cache and are read-only
// until the next frame.
Text_Metrics :: struct {
	width:        f32, // widest drawn line (Odin fit convention)
	height:       f32, // line_count * line height
	line_count:   i32,
	line_heights: []f32,
	lines:        []Text_Line,
	trailer:      t.Shaped_Run, // empty glyphs when no trailer fired
	run:          t.Shaped_Run,
}

// Text_Hit is the byte boundary nearest a surface point. inside is true
// only when the point lies within the aligned text block and line extent.
Text_Hit :: struct {
	byte:   i32,
	inside: bool,
}

// Text_Layout_Box is the shared line layout consumed by the walk, bands,
// hit testing and the measurement service.
Text_Layout_Box :: struct {
	style:     Text_Style,
	params:    t.Shape_Params,
	mets:      t.Face_Metrics,
	line_h:    f32,
	max_lines: int,
	ellipsize: bool,
	avail_w:   f32,
	ell_run:   t.Shaped_Run,
	ell_w:     f32,
	lines:     []Text_Line_Layout,
}

text_layout_box :: proc(
	cache: ^t.Cache,
	run: t.Shaped_Run,
	text_str: string,
	font: t.Font_Id,
	size: f32,
	style: Text_Style,
	wrap: Wrap_Mode,
	max_lines: int,
	ellipsize: bool,
	avail_w: f32,
	allocator := context.allocator,
) -> Text_Layout_Box {
	params := text_shape_params(style)
	mets := t.face_metrics(cache, font, size)
	line_h := text_effective_line_h(mets, style)
	ell_run: t.Shaped_Run
	ell_w: f32 = 0
	if max_lines > 0 && ellipsize {
		ell_run = t.shape_run_params(cache, "…", font, size, params)
		ell_w = ell_run.width
	}
	lines := text_layout_lines(run, text_str, ell_w, ellipsize, max_lines, wrap, avail_w, allocator)
	return Text_Layout_Box{
		style = style,
		params = params,
		mets = mets,
		line_h = line_h,
		max_lines = max_lines,
		ellipsize = ellipsize,
		avail_w = avail_w,
		ell_run = ell_run,
		ell_w = ell_w,
		lines = lines,
	}
}

// Text_Box_Geom is the solved per-box text geometry shared by hit testing
// and procedural span queries. It borrows the shaped run and frame-arena
// line layout for the current frame.
Text_Box_Geom :: struct {
	run:     t.Shaped_Run,
	style:   Text_Style,
	line_h:  f32,
	block_y: f32,
	block_h: f32,
	align_x: f32,
	lines:   []Text_Line_Layout,
}

text_box_geom :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	idx: i32,
	te: ^Text_Extra,
	rect: Rect,
	allocator := context.allocator,
) -> (Text_Box_Geom, bool) {
	cache := ctx.text_cache
	if cache == nil { return {}, false }
	text_str := extra_text(tt, te)
	size := transmute(f32)te.packed
	font := t.Font_Id(te.style)
	run, have := ensure_text_shaped(ctx, tt, te)
	if !have { return {}, false }
	style := text_style_of(tt, te)
	mets := t.face_metrics(cache, font, size)
	line_h := text_effective_line_h(mets, style)
	if line_h <= 0 { line_h = f32(rect.h) }
	max_lines := int(te.max_lines)
	ellipsize := node_flag(&tt.nodes[idx], .Ellipsize)
	avail_w := f32(soft_wrap_w(rect.w))
	layout := text_layout_box(
		cache, run, text_str, font, size, style, te.wrap_mode, max_lines, ellipsize, avail_w,
		allocator,
	)
	if len(layout.lines) == 0 { return {}, false }
	block_h := f32(len(layout.lines)) * line_h
	block_y := f32(rect.y) + (f32(rect.h) - block_h) * align_factor(style.text_align.y)
	return Text_Box_Geom{
		run = run,
		style = style,
		line_h = line_h,
		block_y = block_y,
		block_h = block_h,
		align_x = align_factor(style.text_align.x),
		lines = layout.lines,
	}, true
}

// text_current_prev_geometry resolves a current-tree text node's owning
// Text_Extra and the node's previous-frame rect (same one-frame geometry
// convention as text_hit). Anonymous nodes and missing extras/geometry
// return false.
text_current_prev_geometry :: proc(
	ctx: ^Context,
	idx: i32,
) -> (tt: ^Frame_Tree, te: ^Text_Extra, rect: Rect, ok: bool) {
	tt = cur_tree(ctx)
	if idx < 0 || int(idx) >= len(tt.nodes) { return nil, nil, {}, false }
	n := &tt.nodes[idx]
	if n.key == 0 || n.extra_idx < 0 { return nil, nil, {}, false }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return nil, nil, {}, false }
	te = &e.data.(Text_Extra)
	pidx, found := lookup_prev(ctx, n.key)
	if !found { return nil, nil, {}, false }
	rect = prev_tree(ctx).rects[pidx]
	return tt, te, rect, true
}

// text_span_line_fragment intersects a byte span with one drawn line and
// returns its window rect (line-height tall, x over the span's drawn
// glyphs). The ellipsis trailer and bytes trimmed from the line are not
// included: only glyphs in [ln.start, ln.end) count.
text_span_line_fragment :: proc(
	run: t.Shaped_Run,
	ln: Text_Line_Layout,
	start, end: i32,
	line_x, line_y, line_h: f32,
) -> (Rect, bool) {
	pen: f32 = 0
	x0, x1: f32 = 0, 0
	found := false
	gi_lo := max(ln.start, 0)
	gi_hi := min(ln.end, len(run.glyphs))
	for gi in gi_lo..<gi_hi {
		g := run.glyphs[gi]
		c := i32(g.cluster)
		if c >= start && c < end {
			if !found {
				x0 = pen
				found = true
			}
			x1 = pen + g.advance
		}
		pen += g.advance
	}
	if !found || x1 <= x0 { return {}, false }
	return Rect{x = Px(line_x + x0), y = Px(line_y), w = Px(x1 - x0), h = Px(line_h)}, true
}

// inline_text_hit_frags maps a surface point to a byte in one inline text
// node using its solved fragments (same fragment geometry as drawing).
inline_text_hit_frags :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	idx: i32,
	te: ^Text_Extra,
	frags: []Inline_Frag,
	x, y: Px,
) -> (Text_Hit, bool) {
	if len(frags) == 0 { return {}, false }
	text_str := extra_text(tt, te)
	if len(text_str) == 0 { return {}, false }
	fi := 0
	best_dy: f32 = 1e30
	for f, i in frags {
		dy: f32 = 0
		if f32(y) < f32(f.rect.y) { dy = f32(f.rect.y) - f32(y) } else if f32(y) >= f32(f.rect.y + f.rect.h) { dy = f32(y) - f32(f.rect.y + f.rect.h) }
		if dy < best_dy { best_dy = dy; fi = i }
		if dy == 0 { fi = i; break }
	}
	f := frags[fi]
	lx := f32(x) - f32(f.rect.x)
	run := inline_shape_run(ctx, tt, idx, te)
	if ctx.text_cache == nil || len(run.glyphs) == 0 {
		// Mock/no-glyph fallback: linear byte spread across the fragment.
		start_b := int(f.byte_start)
		end_b := int(f.byte_end)
		if end_b < start_b { end_b = start_b }
		n := max(end_b - start_b, 1)
		b := start_b + clamp(int(lx / max(f32(f.width), 1) * f32(n)), 0, n)
		inside := f32(x) >= f32(f.rect.x) && f32(x) <= f32(f.rect.x + f.rect.w) && f32(y) >= f32(f.rect.y) && f32(y) <= f32(f.rect.y + f.rect.h)
		return Text_Hit{byte = i32(clamp(b, 0, len(text_str))), inside = inside}, true
	}
	b := run_byte_at_x(run, f.byte_start, lx, f.byte_end)
	inside := f32(x) >= f32(f.rect.x) && f32(x) <= f32(f.rect.x + f.rect.w) && f32(y) >= f32(f.rect.y) && f32(y) <= f32(f.rect.y + f.rect.h)
	return Text_Hit{byte = b, inside = inside}, true
}

inline_prev_geometry :: proc(ctx: ^Context, idx: i32) -> (pt: ^Frame_Tree, pidx: i32, te: ^Text_Extra, frags: []Inline_Frag, ok: bool) {
	tt := cur_tree(ctx)
	if idx < 0 || int(idx) >= len(tt.nodes) { return }
	key := tt.nodes[idx].key
	if key == 0 { return }
	pidx, ok = lookup_prev(ctx, key)
	if !ok { return }
	pt = prev_tree(ctx)
	if pidx < 0 || int(pidx) >= len(pt.nodes) || node_flag(&pt.nodes[pidx], .Hidden) || pt.nodes[pidx].extra_idx < 0 { return nil, -1, nil, nil, false }
	e := &pt.extras[pt.nodes[pidx].extra_idx]
	if e.kind != .Text { return nil, -1, nil, nil, false }
	frags = inline_frags_of(pt, pidx)
	if len(frags) == 0 { return nil, -1, nil, nil, false }
	return pt, pidx, &e.data.(Text_Extra), frags, true
}

inline_span_rects_frags :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	idx: i32,
	te: ^Text_Extra,
	frags: []Inline_Frag,
	start, end: i32,
	allocator := context.allocator,
) -> []Rect {
	out: [dynamic]Rect
	out.allocator = allocator
	run := inline_shape_run(ctx, tt, idx, te)
	for f in frags {
		lo := max(start, f.byte_start)
		hi := min(end, f.byte_end)
		if hi <= lo { continue }
		x0 := f32(f.rect.x) + run_caret_x(run, f.byte_start, lo)
		x1 := f32(f.rect.x) + run_caret_x(run, f.byte_start, hi)
		if x1 > x0 {
			append(&out, Rect{x = Px(x0), y = f.rect.y, w = Px(x1 - x0), h = f.rect.h})
		}
	}
	return out[:]
}

// text_span_rects returns the drawn line-fragment rects of the byte range
// [start, end) on current-tree text node `idx`, using the node's
// previous-frame rect (same geometry tolerance as text_hit). It allocates
// with `allocator` (typically frame_allocator); an empty slice means the
// node/geometry is not available or no part of the range is drawn.
text_span_rects :: proc(
	ctx: ^Context,
	idx: i32,
	start, end: i32,
	allocator := context.allocator,
) -> []Rect {
	out: [dynamic]Rect
	out.allocator = allocator
	tt, te, rect, ok := text_current_prev_geometry(ctx, idx)
	if !ok { return out[:] }
	text_str := extra_text(tt, te)
	assert(start >= 0 && start <= end && end <= i32(len(text_str)), "text_span_rects range outside text")
	if end <= start { return out[:] }
	if pt, pidx, pte, frags, ipok := inline_prev_geometry(ctx, idx); ipok {
		return inline_span_rects_frags(ctx, pt, pidx, pte, frags, start, end, allocator)
	}
	if ctx.text_cache == nil {
		// mock: 0.5*font_size per byte (matches text_hit's mock fallback)
		fs := Px(transmute(f32)te.packed)
		if fs <= 0 { fs = ctx.measure_font_size }
		if fs <= 0 { fs = 16 }
		per := fs * 0.5
		x0 := f32(rect.x) + f32(start) * f32(per)
		x1 := f32(rect.x) + f32(end) * f32(per)
		append(&out, Rect{x = Px(x0), y = rect.y, w = Px(x1 - x0), h = fs})
		return out[:]
	}
	geom, gok := text_box_geom(ctx, tt, idx, te, rect, frame_allocator(ctx))
	if !gok { return out[:] }
	for ln, li in geom.lines {
		line_x := f32(rect.x) + (f32(rect.w) - ln.width) * geom.align_x
		line_y := geom.block_y + f32(li) * geom.line_h
		if r, found := text_span_line_fragment(geom.run, ln, start, end, line_x, line_y, geom.line_h); found {
			append(&out, r)
		}
	}
	return out[:]
}

// text_span_hit maps a point to the nearest text byte while reporting
// whether the point is inside the drawn extent of [start, end) on the hit
// line. It shares the current-tree text/spans and previous-frame rect
// geometry with text_hit/text_span_rects.
text_span_hit :: proc(
	ctx: ^Context,
	idx: i32,
	start, end: i32,
	x, y: Px,
) -> (Text_Hit, bool) {
	tt, te, rect, ok := text_current_prev_geometry(ctx, idx)
	if !ok { return {}, false }
	text_str := extra_text(tt, te)
	assert(start >= 0 && start <= end && end <= i32(len(text_str)), "text_span_hit range outside text")
	if end <= start { return {}, false }
	if pt, pidx, pte, frags, ipok := inline_prev_geometry(ctx, idx); ipok {
		hit, hok := inline_text_hit_frags(ctx, pt, pidx, pte, frags, x, y)
		if !hok { return {}, false }
		rects := inline_span_rects_frags(ctx, pt, pidx, pte, frags, start, end, frame_allocator(ctx))
		inside := false
		for r in rects {
			if f32(x) >= f32(r.x) && f32(x) < f32(r.x + r.w) && y >= r.y && y < r.y + r.h { inside = true; break }
		}
		hit.inside = inside
		return hit, true
	}
	if ctx.text_cache == nil {
		fs := Px(transmute(f32)te.packed)
		if fs <= 0 { fs = ctx.measure_font_size }
		if fs <= 0 { fs = 16 }
		per := fs * 0.5
		x0 := f32(rect.x) + f32(start) * f32(per)
		x1 := f32(rect.x) + f32(end) * f32(per)
		hit, hok := text_hit_geometry(ctx, tt, idx, te, rect, x, y)
		if !hok { return {}, false }
		inside := f32(x) >= x0 && f32(x) < x1 && y >= rect.y && y < rect.y + fs
		hit.inside = inside
		return hit, true
	}
	geom, gok := text_box_geom(ctx, tt, idx, te, rect, frame_allocator(ctx))
	if !gok { return {}, false }
	fy := f32(y)
	if fy < geom.block_y {
		return Text_Hit{byte = geom.lines[0].byte_start, inside = false}, true
	}
	if fy >= geom.block_y + geom.block_h {
		return Text_Hit{byte = geom.lines[len(geom.lines) - 1].byte_end, inside = false}, true
	}
	row := 0
	if geom.line_h > 0 { row = int((fy - geom.block_y) / geom.line_h) }
	if row < 0 { row = 0 }
	if row >= len(geom.lines) { row = len(geom.lines) - 1 }
	ln := geom.lines[row]
	line_x := f32(rect.x) + (f32(rect.w) - ln.width) * geom.align_x
	lx := f32(x) - line_x
	byte := run_byte_at_x(geom.run, ln.byte_start, lx, ln.byte_end)
	inside := false
	line_y := geom.block_y + f32(row) * geom.line_h
	if fr, found := text_span_line_fragment(geom.run, ln, start, end, line_x, line_y, geom.line_h); found {
		inside = f32(x) >= f32(fr.x) && f32(x) < f32(fr.x + fr.w) && fy >= f32(fr.y) && fy < f32(fr.y + fr.h)
	}
	return Text_Hit{byte = byte, inside = inside}, true
}

// measure_text_metrics shapes and lays out text without declaring a box.
// It returns zero metrics without a text cache or font (mock layout keeps
// using ctx.measure_proc). The width is the widest drawn line (including an
// ellipsis trailer), matching Odin box fit measurement rather than Rust's
// wrapped max_w fill convention. With ellipsis on and max_lines 0, the last
// kept line is capped at one line, matching label's text_max_lines policy.
measure_text_metrics :: proc(
	ctx: ^Context,
	text: string,
	font: t.Font_Id,
	size: f32,
	c: Text_Constraints = {},
) -> Text_Metrics {
	cache := ctx.text_cache
	if cache == nil || font == t.FONT_NONE || len(text) == 0 { return {} }
	assert(int(font) <= len(cache.specs), "bad Font_Id")
	params := t.shape_params(c.letter_spacing, c.hinting != .Off)
	run := t.shape_run_params(cache, text, font, size, params)
	style := Text_Style{
		line_height = c.line_height,
		letter_spacing = c.letter_spacing,
		hinting = c.hinting,
	}
	max_lines := int(c.max_lines)
	if c.ellipsis && max_lines == 0 { max_lines = 1 }
	// Wrap_Mode's zero value is .Word (labels default to wrapping); a zero
	// Text_Constraints must still mean no soft wrap, so max_w <= 0 disables
	// soft wrapping. A positive max_w with .None stays unwrapped but still
	// bounds ellipsis truncation.
	soft_wrap := c.wrap != .None && c.max_w > 0
	wrap := soft_wrap ? c.wrap : Wrap_Mode.None
	avail_w: f32 = 0
	if soft_wrap {
		avail_w = f32(soft_wrap_w(c.max_w))
	} else if c.max_w > 0 {
		avail_w = f32(c.max_w)
	}
	layout := text_layout_box(
		cache, run, text, font, size, style, wrap, max_lines, c.ellipsis, avail_w,
		frame_allocator(ctx),
	)
	if len(layout.lines) == 0 { return {} }
	lines := make([]Text_Line, len(layout.lines), frame_allocator(ctx))
	heights := make([]f32, len(layout.lines), frame_allocator(ctx))
	width: f32 = 0
	trailer: t.Shaped_Run
	for ln, i in layout.lines {
		lines[i] = Text_Line{
			start = ln.byte_start,
			vis_end = ln.vis_byte_end,
			sel_end = ln.byte_end,
			width = ln.width,
		}
		heights[i] = layout.line_h
		if ln.width > width { width = ln.width }
		if ln.ellipsis && len(trailer.glyphs) == 0 { trailer = layout.ell_run }
	}
	return Text_Metrics{
		width = width,
		height = f32(len(layout.lines)) * layout.line_h,
		line_count = i32(len(layout.lines)),
		line_heights = heights,
		lines = lines,
		trailer = trailer,
		run = run,
	}
}

// text_metrics_caret_x_at returns the line-relative caret x for a byte
// offset: the glyph boundary within the line containing byte (the last
// line whose start is <= byte). Bytes inside a cluster snap forward; bytes
// past the end return the line's full extent; empty metrics return 0.
text_metrics_caret_x_at :: proc(m: ^Text_Metrics, byte: i32) -> f32 {
	if m == nil || len(m.lines) == 0 { return 0 }
	b := byte
	if b < 0 { b = 0 }
	li := 0
	for ln, i in m.lines {
		if ln.start <= b {
			li = i
		} else {
			break
		}
	}
	return run_caret_x(m.run, m.lines[li].start, b)
}

// text_metrics_byte_at_line_x maps x (line-relative) on line `line`
// (clamped) to the nearest cluster boundary by the midpoint rule; at or
// past the end it returns the line's untrimmed end.
text_metrics_byte_at_line_x :: proc(m: ^Text_Metrics, line: i32, x: f32) -> i32 {
	if m == nil || len(m.lines) == 0 { return 0 }
	li := int(clamp(line, 0, i32(len(m.lines) - 1)))
	ln := m.lines[li]
	return run_byte_at_x(m.run, ln.start, x, ln.sel_end)
}

// text_metrics_byte_at_x is the first-line pointer->byte twin.
text_metrics_byte_at_x :: proc(m: ^Text_Metrics, x: f32) -> i32 {
	if m == nil || len(m.lines) == 0 { return 0 }
	return text_metrics_byte_at_line_x(m, 0, x)
}

// text_metrics_boundary_xs returns the first line's cluster boundaries:
// 0, each following cluster start, and the line extent. Allocated from
// allocator (callers commonly pass frame_allocator); empty metrics return
// an empty slice.
text_metrics_boundary_xs :: proc(m: ^Text_Metrics, allocator := context.allocator) -> []f32 {
	out: [dynamic]f32
	out.allocator = allocator
	if m == nil || len(m.lines) == 0 { return out[:] }
	line := m.lines[0]
	append(&out, 0)
	pen: f32 = 0
	gi := 0
	for gi < len(m.run.glyphs) {
		c := i32(m.run.glyphs[gi].cluster)
		if c < line.start {
			gi += 1
			continue
		}
		if c >= line.sel_end { break }
		adv: f32 = 0
		gj := gi
		for gj < len(m.run.glyphs) && m.run.glyphs[gj].cluster == m.run.glyphs[gi].cluster {
			adv += m.run.glyphs[gj].advance
			gj += 1
		}
		pen += adv
		append(&out, pen)
		gi = gj
	}
	return out[:]
}

// text_hit maps a surface point to a byte in the CURRENT frame's text node
// `idx`, using the previous frame's rect (one-frame geometry tolerance).
// It returns false on the first frame, for anonymous nodes, missing/empty
// text, or no previous geometry.
text_hit :: proc(ctx: ^Context, idx: i32, x, y: Px) -> (Text_Hit, bool) {
	tt := cur_tree(ctx)
	if idx < 0 || int(idx) >= len(tt.nodes) { return {}, false }
	n := &tt.nodes[idx]
	if n.key == 0 || node_flag(n, .Hidden) || n.extra_idx < 0 { return {}, false }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return {}, false }
	te := &e.data.(Text_Extra)
	if extra_text(tt, te) == "" { return {}, false }
	pidx, ok := lookup_prev(ctx, n.key)
	if !ok { return {}, false }
	if pt, _, pte, frags, ipok := inline_prev_geometry(ctx, idx); ipok {
		return inline_text_hit_frags(ctx, pt, pidx, pte, frags, x, y)
	}
	rect := prev_tree(ctx).rects[pidx]
	return text_hit_geometry(ctx, tt, idx, te, rect, x, y)
}

// text_hit_geometry is the shared pointer->byte core for text_hit and
// text_hit_prev. tt owns the text/style/spans and node flags; rect is the
// previous-frame box geometry.
text_hit_geometry :: proc(
	ctx: ^Context,
	tt: ^Frame_Tree,
	idx: i32,
	te: ^Text_Extra,
	rect: Rect,
	x, y: Px,
) -> (Text_Hit, bool) {
	etext := extra_text(tt, te)
	if ctx.text_cache == nil {
		// mock: 0.5*font_size per byte (ui_test mock_measure law), single line
		fs := Px(transmute(f32)te.packed)
		if fs <= 0 { fs = ctx.measure_font_size }
		if fs <= 0 { fs = 16 }
		per := fs * 0.5
		lx_raw := x - rect.x
		lx := lx_raw
		if lx < 0 { lx = 0 }
		b := i32(lx / per)
		if b > i32(len(etext)) { b = i32(len(etext)) }
		for b > 0 && b < i32(len(etext)) && (etext[b] & 0xC0) == 0x80 { b -= 1 }
		inside := lx_raw >= 0 && lx_raw <= Px(len(etext)) * per && y >= rect.y && y < rect.y + fs
		return Text_Hit{byte = b, inside = inside}, true
	}
	geom, have := text_box_geom(ctx, tt, idx, te, rect, frame_allocator(ctx))
	if !have { return {}, false }
	fy := f32(y)
	if fy < geom.block_y {
		return Text_Hit{byte = geom.lines[0].byte_start, inside = false}, true
	}
	if fy >= geom.block_y + geom.block_h {
		return Text_Hit{byte = geom.lines[len(geom.lines) - 1].byte_end, inside = false}, true
	}
	row := 0
	if geom.line_h > 0 { row = int((fy - geom.block_y) / geom.line_h) }
	if row < 0 { row = 0 }
	if row >= len(geom.lines) { row = len(geom.lines) - 1 }
	ln := geom.lines[row]
	tx := f32(rect.x) + (f32(rect.w) - ln.width) * geom.align_x
	lx := f32(x) - tx
	b := run_byte_at_x(geom.run, ln.byte_start, lx, ln.byte_end)
	inside := lx >= 0 && lx <= ln.width && fy >= geom.block_y && fy < geom.block_y + geom.block_h
	return Text_Hit{byte = b, inside = inside}, true
}

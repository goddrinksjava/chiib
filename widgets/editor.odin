package widgets

// Multi-line editor widget (plan §9, slice 5): a buffer.Document drawn
// in a scroll panel — visible rows only, selection and caret — with
// exact geometry from a line map (per-line widths + visual row counts,
// Fenwick over rows, max-tree over widths). An edit re-hashes the
// lines (cheap, no shaping), diffs against the cached hashes, and
// re-measures only the changed middle; a font-size/scale or wrap-width
// change re-measures everything (the map key carries them). Width
// changes are O(lines) hash-only — visible rows shape lazily at draw.
//
// Focus/keys follow the §2.6 tiers the way text_input does, walking
// the queued events in seq order while focused (Rust editor_op table):
// Tab inserts unless tab_mode = .Navigate (Backtab always navigates
// out); Escape is NEVER consumed; Enter inserts "\n". Clipboard is the
// process-local store (ui.clipboard_set/get); middle-press pastes the
// primary selection and moves the caret there. Highlights and marks
// are drawn only for the buffer version they were set at — an edit
// pauses them until the app sets new ones.
//
// Drawing declares one label per visible row over an .absolute canvas
// inside ui.scroll_begin's panel (the plan §2.4 built-in), selection and
// mark bands as boxes behind them, the caret last. Row text is real
// shaping of the row's byte piece — caret/selection/piece widths read
// the same glyphs the walk draws, so geometry cannot drift.
//
// Real shaping draws tabs directly (tab-stop advances) and, when
// Editor_State.show_tabs is set, displays each tab as the face's U+2192
// arrow colored with Editor_Style.tab_mark. The no-cache mock path keeps
// tab-to-space expansion for stable headless geometry; real caret,
// selection and drawing math read the same shaped row pieces.

import "core:math"
import "core:strings"
import uutf8 "core:unicode/utf8"
import buf "chiib:buffer"
import r "chiib:render"
import t "chiib:text"
import ui "chiib:ui"

// --- line map ---

Editor_Map_Key :: struct {
	font:   t.Font_Id,
	px_bits: u32, // physical text size bits (steps at scale)
	wrap:   ui.Wrap_Mode,
	wrap_w_bits: u32, // 0 when unwrapped
	tab:    i32, // tab stop in columns
}

// Editor_Layout_Stats reports what the last line-map sync cost.
Editor_Layout_Stats :: struct {
	lines:    i32,
	measured: i32, // lines shaped by the sync (changed middle, or all)
}

Editor_Line_Map :: struct {
	key:            Editor_Map_Key,
	has_key:        bool,
	version:        u64,
	hashes:         [dynamic]u64,
	widths:         [dynamic]f32, // natural (unwrapped) width per line; 0 wrapped
	rows:           [dynamic]i32, // visual rows per line (>= 1)
	scratch_widths: [dynamic]f32, // retained swap scratch for line_map_sync
	scratch_rows:   [dynamic]i32,
	fen:            [dynamic]i32, // Fenwick over rows, 1-based (fen[0] unused)
	wmax:           [dynamic]f32, // max segment tree over widths
	total:          i32, // total visual rows
	stats:          Editor_Layout_Stats,
	measured_count: i32, // lines shaped by the most recent sync
}

// line_map_sync brings the map in line with `doc` under `key`.
// `measure(text) -> (width, rows)` runs only for lines whose hash
// changed (or all on a key change). The trees rebuild when the line
// count changes; point updates otherwise.
line_map_sync :: proc(m: ^Editor_Line_Map, doc: ^buf.Document, key: Editor_Map_Key, measure: proc(text: string, user: rawptr) -> (f32, i32), user: rawptr) {
	if m.has_key && m.key == key && m.version == buf.document_version(doc) { return }
	m.measured_count = 0
	hashes := buf.document_line_hashes(doc)
	defer delete(hashes)
	n := len(hashes)
	old_n := len(m.hashes)
	same_key := m.has_key && m.key == key
	head, tail := 0, 0
	if same_key {
		lim := min(old_n, n)
		for head < lim && m.hashes[head] == hashes[head] { head += 1 }
		for tail < lim - head && m.hashes[old_n-1-tail] == hashes[n-1-tail] { tail += 1 }
	}
	clear(&m.scratch_widths); reserve(&m.scratch_widths, n)
	clear(&m.scratch_rows); reserve(&m.scratch_rows, n)
	for i in 0..<head { append(&m.scratch_widths, m.widths[i]); append(&m.scratch_rows, m.rows[i]) }
	if head < n - tail {
		Line_Sync_Ctx :: struct {
			widths:  ^[dynamic]f32,
			rows:    ^[dynamic]i32,
			measure: proc(text: string, user: rawptr) -> (f32, i32),
			user:    rawptr,
			count:   ^i32,
		}
		lsc := Line_Sync_Ctx{widths = &m.scratch_widths, rows = &m.scratch_rows, measure = measure, user = user, count = &m.measured_count}
		buf.document_each_line(doc, head, n - tail, proc(_: int, text: string, u: rawptr) {
			c := cast(^Line_Sync_Ctx)u
			w, rr := c.measure(text, c.user)
			append(c.widths, w)
			append(c.rows, max(rr, 1))
			c.count^ += 1
		}, &lsc)
	}
	for i in (old_n - tail)..<old_n { append(&m.scratch_widths, m.widths[i]); append(&m.scratch_rows, m.rows[i]) }

	if same_key && n == old_n {
		for i in head..<(n - tail) {
			delta := m.scratch_rows[i] - m.rows[i]
			if delta != 0 {
				line_map_fen_add(m, i32(i), delta)
				m.total += delta
			}
			line_map_wmax_set(m, i32(i), m.scratch_widths[i])
		}
	} else {
		m.total = 0
		for rv in m.scratch_rows { m.total += rv }
		clear(&m.fen)
		resize(&m.fen, n + 1)
		for i in 1..=n {
			m.fen[i] += m.scratch_rows[i-1]
			j := i + (i & -i)
			if j <= n { m.fen[j] += m.fen[i] }
		}
		clear(&m.wmax)
		resize(&m.wmax, 2 * max(n, 1))
		for i in 0..<n { m.wmax[n+i] = m.scratch_widths[i] }
		for i := n - 1; i >= 1; i -= 1 {
			m.wmax[i] = max(m.wmax[2*i], m.wmax[2*i+1])
		}
	}
	m.widths, m.scratch_widths = m.scratch_widths, m.widths
	m.rows, m.scratch_rows = m.scratch_rows, m.rows
	clear(&m.hashes)
	reserve(&m.hashes, len(hashes))
	for hv in hashes { append(&m.hashes, hv) }
	m.key = key
	m.has_key = true
	m.version = buf.document_version(doc)
	m.stats = Editor_Layout_Stats{lines = i32(n), measured = m.measured_count}
}

line_map_fen_add :: proc(m: ^Editor_Line_Map, line, delta: i32) {
	n := i32(len(m.rows))
	i := line + 1
	for i <= n {
		m.fen[i] += delta
		i += i & -i
	}
}

line_map_wmax_set :: proc(m: ^Editor_Line_Map, line: i32, w: f32) {
	n := len(m.rows)
	i := n + int(line)
	if i >= len(m.wmax) { return }
	m.wmax[i] = w
	for i > 1 {
		i >>= 1
		m.wmax[i] = max(m.wmax[2*i], m.wmax[2*i+1])
	}
}

// line_map_locate returns (line, row-in-line) for visual row `row`.
line_map_locate :: proc(m: ^Editor_Line_Map, row: i32) -> (i32, i32) {
	n := len(m.rows)
	if n == 0 { return 0, 0 }
	r := clamp(row, 0, max(m.total - 1, 0))
	pos := 0
	rem := r
	pw := 1
	for pw * 2 <= n { pw *= 2 }
	for pw > 0 {
		next := pos + pw
		if next <= n && m.fen[next] <= rem {
			pos = next
			rem -= m.fen[next]
		}
		pw >>= 1
	}
	line := min(pos, n - 1)
	return i32(line), rem
}

// line_map_row_of_line: first visual row of `line`.
line_map_row_of_line :: proc(m: ^Editor_Line_Map, line: i32) -> i32 {
	sum: i32 = 0
	i := line
	for i > 0 {
		sum += m.fen[i]
		i -= i & -i
	}
	return sum
}

line_map_max_width :: proc(m: ^Editor_Line_Map) -> f32 {
	if len(m.wmax) > 1 { return m.wmax[1] }
	return 0
}

line_map_destroy :: proc(m: ^Editor_Line_Map) {
	delete(m.hashes); delete(m.widths); delete(m.rows)
	delete(m.scratch_widths); delete(m.scratch_rows)
	delete(m.fen); delete(m.wmax)
}

// --- state ---

Editor_Tab_Mode :: enum u8 { Insert, Navigate }

Editor_Highlight :: struct {
	lo, hi: i32, // byte range in the document
	color:  ui.Packed_Color,
}

Editor_Mark :: struct {
	lo, hi: i32,
}

Editor_Gran :: enum u8 { Char, Word, Line }

Editor_Drag :: struct {
	gran: Editor_Gran,
	lo:   i32,
	hi:   i32,
}

// Editor_State is app-owned (like Text_Input_State / ui.Scroll_State):
// the document, scroll position, wrap mode, line-map caches, and the
// editor's interaction memory. Create with editor_state_new, load
// text with buf.document_set_text(&st.doc, ...), free with
// editor_state_destroy.
Editor_State :: struct {
	doc:        buf.Document, // embedded by value; app may take it out
	scroll:     ui.Scroll_State,
	wrap:       ui.Wrap_Mode, // soft-wrap mode at viewport width (editor_state_new sets .None)
	show_caret: bool, // false hides the caret always
	read_only:  bool, // navigation/selection/copy work; edits ignored
	tab_mode:   Editor_Tab_Mode,
	tab_stop:   i32, // tab width in space columns (0 = 4)
	show_tabs:  bool, // draw tabs as the face's U+2192 arrow when present
	// opts echoed per frame via editor() opts (kept here for helpers)
	viewport_hint: ui.Vec2, // (w,h) physical px for THIS frame; (0,0) = none
	goal_x:     ui.Px, // column a vertical run keeps (physical px)
	goal_has:   bool,
	reveal:     bool, // a caret move still owes the view a scroll
	reveal_whole: bool, // reveal shows the whole selection, not just the head
	drag:       Editor_Drag,
	dragging:   bool,
	lmap:       Editor_Line_Map,
	highlights: [dynamic]Editor_Highlight,
	highlights_version: u64,
	marks:      [dynamic]Editor_Mark,
	marks_version: u64,
	built_key:  u64,
	built_idx:  i32,
	built_frame: u64, // build_index of last declaration
	was_focused: bool,
}

editor_state_new :: proc(text: string = "", allocator := context.allocator) -> Editor_State {
	st := Editor_State{
		doc = buf.document_from_text(text, allocator),
		wrap = .None,
		show_caret = true,
	}
	return st
}

editor_state_destroy :: proc(st: ^Editor_State) {
	buf.document_destroy(&st.doc)
	line_map_destroy(&st.lmap)
	delete(st.highlights)
	delete(st.marks)
}

// editor_set_highlights colors byte ranges (sorted, apart, inside the
// text — anything else asserts in dev). They belong to the buffer's
// current version: after an edit they stop drawing until set again.
editor_set_highlights :: proc(st: ^Editor_State, ranges: []Editor_Highlight) {
	prev: i32 = 0
	for rg in ranges {
		assert(rg.lo >= prev && rg.lo < rg.hi, "highlights must be sorted and apart")
		assert(rg.hi <= i32(buf.document_len(&st.doc)), "highlight range past the text")
		prev = rg.hi
	}
	clear(&st.highlights)
	for rg in ranges { append(&st.highlights, rg) }
	st.highlights_version = buf.document_version(&st.doc)
}

// editor_set_marks bands byte ranges behind the text (search matches):
// sorted, apart, inside the text, same version-gating as highlights.
editor_set_marks :: proc(st: ^Editor_State, ranges: []Editor_Mark) {
	prev: i32 = 0
	for rg in ranges {
		assert(rg.lo >= prev && rg.lo < rg.hi, "marks must be sorted and apart")
		assert(rg.hi <= i32(buf.document_len(&st.doc)), "mark range past the text")
		prev = rg.hi
	}
	clear(&st.marks)
	for rg in ranges { append(&st.marks, rg) }
	st.marks_version = buf.document_version(&st.doc)
}

// editor_marks returns the marks drawn now (empty once text moved on).
editor_marks :: proc(st: ^Editor_State) -> []Editor_Mark {
	if st.marks_version == buf.document_version(&st.doc) { return st.marks[:] }
	return nil
}

// editor_reveal_caret asks the next editor() call to scroll the
// minimum that shows the caret (head of the selection).
editor_reveal_caret :: proc(st: ^Editor_State) {
	st.reveal = true
	st.reveal_whole = false
}

// editor_reveal_selection asks the next call to show the whole
// selection when it fits, else its start.
editor_reveal_selection :: proc(st: ^Editor_State) {
	st.reveal = true
	st.reveal_whole = true
}

// editor_rows returns total visual rows as of the last build.
editor_rows :: proc(st: ^Editor_State) -> i32 { return st.lmap.total }

// editor_layout_stats reports the last line-map sync cost.
editor_layout_stats :: proc(st: ^Editor_State) -> Editor_Layout_Stats { return st.lmap.stats }

// editor_max_line_width returns the widest line's natural width
// (physical px; 0 while wrapped) as of the last build.
editor_max_line_width :: proc(st: ^Editor_State) -> f32 { return line_map_max_width(&st.lmap) }

// editor_height_for returns the physical-px height showing at most
// max_rows rows (or the whole document when shorter), for sizing a
// box that holds the editor: rows from the last build (first frame:
// logical line count), row height from the text metrics at
// text_size * scale plus vertical padding. Opts must match the ones
// passed to editor().
editor_height_for :: proc(ctx: ^ui.Context, st: ^Editor_State, o: ui.Options, eo: Editor_Style, max_rows: i32) -> ui.Px {
	rows := st.lmap.total
	if rows <= 0 { rows = i32(buf.document_line_count(&st.doc)) }
	rows = clamp(rows, 1, max(max_rows, 1))
	sty := resolve_editor_style(ctx, eo, o.font, o.font_size)
	g := editor_geo(ctx, o, sty, st, 0, 0)
	return ui.Px(f32(rows)) * g.row_h + 2 * g.pad_y
}

// --- opts / result ---

// Editor_Style is the editor's look. Lengths are physical ui.Px (0 = the
// scaled default); colors are packed sRGB8. Zero colors resolve to the
// defaults below.
Editor_Style :: struct {
	font:           t.Font_Id, // via ui.Options.font normally; 0 = ui.Options.font
	font_size:      ui.Px, // physical px; 0 = ui.Options.font_size / theme default
	plain_bg:       ui.Packed_Color, // field background (0 = default dark)
	text_color:     ui.Packed_Color,
	selection:      ui.Packed_Color, // selection band fill
	mark:           ui.Packed_Color, // marks band fill
	selection_text: ui.Packed_Color, // selected glyphs tint (0 = keep text)
	tab_mark:       ui.Packed_Color, // tab-arrow color while show_tabs is on (0 = faint default)
	caret:          ui.Packed_Color,
	caret_w:        ui.Px, // px (default ui.dp(1.5))
	pad_x:          ui.Px, // px (default ui.dp(8))
	pad_y:          ui.Px, // px (default ui.dp(6))
}

editor_style_phys :: proc(ctx: ^ui.Context, v: ui.Px, def: f32) -> ui.Px {
	if v == 0 { return ui.dp(ctx, def) }
	return v
}

editor_style_pad_x :: proc(ctx: ^ui.Context, eo: Editor_Style) -> ui.Px { return editor_style_phys(ctx, eo.pad_x, 8) }
editor_style_pad_y :: proc(ctx: ^ui.Context, eo: Editor_Style) -> ui.Px { return editor_style_phys(ctx, eo.pad_y, 6) }

// resolve_editor_style merges explicit Editor_Style fields over the dedicated
// editor scope/theme defaults, with Options.font/font_size as legacy explicit
// overrides when the style leaves them unset.
@(private)
resolve_editor_style :: proc(ctx: ^ui.Context, style: Editor_Style, opt_font: t.Font_Id, opt_font_size: ui.Px) -> Editor_Style {
	out := editor_style_default(ctx)
	if style.font != t.FONT_NONE { out.font = style.font }
	if style.font_size != 0 { out.font_size = style.font_size }
	if style.plain_bg != 0 { out.plain_bg = style.plain_bg }
	if style.text_color != 0 { out.text_color = style.text_color }
	if style.selection != 0 { out.selection = style.selection }
	if style.mark != 0 { out.mark = style.mark }
	if style.selection_text != 0 { out.selection_text = style.selection_text }
	if style.tab_mark != 0 { out.tab_mark = style.tab_mark }
	if style.caret != 0 { out.caret = style.caret }
	if style.caret_w != 0 { out.caret_w = style.caret_w }
	if style.pad_x != 0 { out.pad_x = style.pad_x }
	if style.pad_y != 0 { out.pad_y = style.pad_y }
	if style.font == t.FONT_NONE && opt_font != t.FONT_NONE { out.font = opt_font }
	if style.font_size == 0 && opt_font_size != 0 { out.font_size = opt_font_size }
	return out
}

// Editor_Result reports this frame's edges (like text_input's).
Editor_Result :: struct {
	changed:     bool, // text mutated this frame
	pressed:     bool, // a press landed on the editor this frame
	focused:     bool,
	focus_gained: bool,
	focus_lost:  bool,
	key:         u64,
	idx:         i32, // outer node index this frame (fragment order)
}

// --- geometry shared by ops and drawing ---

// Editor_Geo is the frame's numbers, all physical px.
Editor_Geo :: struct {
	font:      t.Font_Id,
	text_px:   f32, // physical size the run shapes at
	row_h:     ui.Px,
	pad_x:     ui.Px,
	pad_y:     ui.Px,
	wrap:      ui.Wrap_Mode,
	wrap_w:    f32, // 0 unwrapped
	vis_w:     ui.Px,
	vis_h:     ui.Px,
	tab_stop:  i32,
	show_tabs: bool,
}

editor_tab_columns :: proc(g: Editor_Geo) -> u8 {
	return u8(clamp(g.tab_stop, 1, 255))
}

editor_shape_params :: proc(g: Editor_Geo, origin_x: f32 = 0) -> t.Shape_Params {
	return t.Shape_Params{
		hinted = true,
		origin_x = origin_x,
		tab_columns = editor_tab_columns(g),
		show_tabs = g.show_tabs,
	}
}

// editor_geo resolves geometry for one editor() call from ui.Options +
// Editor_Style + the visible size. font_size is physical ui.Px (types.odin
// units rule).
editor_geo :: proc(ctx: ^ui.Context, o: ui.Options, eo: Editor_Style, st: ^Editor_State, vis_w, vis_h: ui.Px) -> Editor_Geo {
	font := ui.resolve_ambient_font(ctx, eo.font != t.FONT_NONE ? eo.font : o.font)
	sz := eo.font_size
	if sz == 0 { sz = o.font_size }
	if sz == 0 { sz = ctx.measure_font_size }
	text_px := f32(sz)
	row_h: ui.Px
	if ctx.text_cache != nil {
		m := t.face_metrics(ctx.text_cache, font, text_px)
		row_h = ui.Px(m.ascent + m.descent + m.line_gap)
	} else {
		row_h = ui.Px(text_px * 1.35)
	}
	wrap_w: f32 = 0
	if st.wrap != .None {
		wrap_w = max(f32(vis_w - 2 * editor_style_pad_x(ctx, eo)), text_px)
	}
	tab := st.tab_stop
	if tab <= 0 { tab = 4 }
	return Editor_Geo{
		font = font, text_px = text_px, row_h = row_h,
		pad_x = editor_style_pad_x(ctx, eo), pad_y = editor_style_pad_y(ctx, eo),
		wrap = st.wrap, wrap_w = wrap_w, vis_w = vis_w, vis_h = vis_h,
		tab_stop = tab, show_tabs = st.show_tabs,
	}
}

// --- text measuring over pieces (real shaping or mock) ---

// shape_piece shapes `text` at the geo size with the editor's tab policy
// (cache or mock fallback: the mock has no glyphs, so widths come from
// measure_proc and caret math degenerates to per-byte steps — tests drive
// the mock path).
shape_piece :: proc(ctx: ^ui.Context, g: Editor_Geo, text: string, origin_x: f32 = 0) -> t.Shaped_Run {
	if ctx.text_cache != nil {
		return t.shape_from_params(ctx.text_cache, text, g.font, g.text_px, editor_shape_params(g, origin_x))
	}
	return {}
}

piece_width :: proc(ctx: ^ui.Context, g: Editor_Geo, text: string) -> f32 {
	if ctx.text_cache != nil {
		return shape_piece(ctx, g, text).width
	}
	m := ctx.measure_proc(text, ui.Px(g.text_px), 0)
	return f32(m.x)
}

// piece_caret_x: x of byte `b` (into piece text) in the shaped piece.
piece_caret_x :: proc(ctx: ^ui.Context, g: Editor_Geo, text: string, b: i32) -> f32 {
	if ctx.text_cache != nil {
		run := shape_piece(ctx, g, text)
		return ui.run_caret_x(run, 0, b)
	}
	sub := text[:clamp(b, 0, i32(len(text)))]
	return f32(ctx.measure_proc(sub, ui.Px(g.text_px), 0).x)
}

// piece_byte_at_x: byte nearest x in the piece (midpoint rule).
piece_byte_at_x :: proc(ctx: ^ui.Context, g: Editor_Geo, text: string, x: f32) -> i32 {
	if ctx.text_cache != nil {
		run := shape_piece(ctx, g, text)
		return ui.run_byte_at_x(run, 0, x, i32(len(text)))
	}
	// mock: binary search over byte prefixes (monotonic widths)
	lo, hi := i32(0), i32(len(text))
	for lo < hi {
		mid := (lo + hi) / 2
		if piece_caret_x(ctx, g, text, mid) < x { lo = mid + 1 } else { hi = mid }
	}
	return lo
}

// --- tab expansion ---

// expand_tabs is the mock/no-cache fallback: replaces each '\t' with
// spaces to the next tab stop (stop = tab_stop columns of the space
// advance at this size), and returns the expanded string plus a byte
// map piece_byte -> doc_byte (len(expanded)+1 entries; the map is
// doc-relative via `base`). The real text-cache path shapes tabs
// directly and never calls this. The map is built by the caller when it
// needs caret math; width measuring needs only the expansion.
// Returns (expanded, map, owned): owned=true means `expanded` is a
// fresh allocation the caller must delete; false means it borrows
// `text` (no tabs present). The map (when want_map) is always owned.
	expand_tabs :: proc(ctx: ^ui.Context, g: Editor_Geo, base: i32, text: string, want_map: bool, allocator := context.allocator) -> (string, []i32, bool) {
	if !strings_contains_byte(text, '\t') {
		if !want_map { return text, nil, false }
		m := make([]i32, len(text) + 1, allocator)
		for i in 0..=len(text) { m[i] = base + i32(i) }
		return text, m, false
	}
	space_w := piece_width(ctx, g, " ")
	if space_w <= 0 { space_w = g.text_px * 0.5 }
	stop_w := f32(g.tab_stop) * space_w
	out := make([dynamic]u8, 0, len(text) + 8, allocator)
	bmap := make([dynamic]i32, 0, len(text) + 8, allocator)
	col: f32 = 0
	i := 0
	for i < len(text) {
		if text[i] == '\t' {
			// next tab stop in space columns; epsilon guards accumulation drift
			target := (math.floor((col + 1e-4) / stop_w) + 1) * stop_w
			for col + 1e-4 < target {
				append(&out, ' ')
				append(&bmap, base + i32(i))
				col += space_w
			}
			i += 1
			continue
		}
		seg_start := i
		for i < len(text) && text[i] != '\t' { i += 1 }
		seg := text[seg_start:i]
		// copy the rune bytes once and measure the whole segment once
		k := 0
		for k < len(seg) {
			_, sz := decode_utf8_rune(seg[k:])
			if sz <= 0 { sz = 1 }
			for t2 in 0..<sz {
				append(&out, seg[k + t2])
				append(&bmap, base + i32(seg_start + k))
			}
			k += sz
		}
		col += piece_width(ctx, g, seg)
	}
	append(&bmap, base + i32(len(text)))
	expanded := string(out[:])
	if want_map { return expanded, bmap[:], true }
	if ui.allocator_can_free(allocator) { delete(bmap[:], allocator) }
	return expanded, nil, true
}

strings_contains_byte :: proc(s: string, b: u8) -> bool {
	return strings.index_byte(s, b) >= 0
}

decode_utf8_rune :: proc(s: string) -> (rune, int) {
	if len(s) == 0 { return 0, 0 }
	r, n := uutf8.decode_rune_in_string(s)
	return r, n > 0 ? n : 1
}

// map_piece_byte converts an expanded-piece byte to a document byte
// via the expansion map (map[piece_byte]).
map_piece_byte :: proc(bmap: []i32, piece_byte: i32) -> i32 {
	if piece_byte < 0 { return bmap[0] }
	if int(piece_byte) >= len(bmap) { return bmap[len(bmap)-1] }
	return bmap[piece_byte]
}

// --- wrapped row segmentation of one logical line ---

// Editor_Row is one visual row of a logical line in DOCUMENT bytes:
// [start, vis_end) drawn, sel_end includes trailing spaces.
Editor_Row :: struct {
	start:   i32,
	vis_end: i32,
	sel_end: i32,
}

// editor_can_approx reports whether the approximate single-character path
// is safe for this line: real cache, default hinting/zero spacing (the
// editor shapes that way), and any tabs agree with the cache's tab columns
// (the per-editor tab_stop may differ from the cache-wide default).
editor_can_approx :: proc(ctx: ^ui.Context, g: Editor_Geo, text: string) -> bool {
	if ctx.text_cache == nil { return false }
	if strings_contains_byte(text, '\t') && g.tab_stop != i32(t.tab_columns(ctx.text_cache)) {
		return false
	}
	return true
}

// line_rows returns the visual rows of one logical line (document
// bytes ls..ls+len). Unwrapped (.None): one row whole line. Wrapped
// (.Word / .Char): segmentation via the shared chiib:text breaker over
// the directly shaped line (mock fallback: expanded+shaped piece);
// trailing break spaces trimmed from vis_end. Caller frees the slice
// (allocator).
line_rows :: proc(ctx: ^ui.Context, g: Editor_Geo, ls: i32, text: string, allocator := context.allocator) -> []Editor_Row {
	if g.wrap == .None {
		single := make([]Editor_Row, 1, allocator)
		single[0] = {start = ls, vis_end = ls + i32(len(text)), sel_end = ls + i32(len(text))}
		return single
	}
	out := make([dynamic]Editor_Row, 0, 4, allocator)
	if len(text) == 0 {
		append(&out, Editor_Row{start = ls, vis_end = ls, sel_end = ls})
		return out[:]
	}
	free_temps := ui.allocator_can_free(allocator)
	if ctx.text_cache == nil {
		// mock mode: expand tabs and use measure_proc wrapped height for
		// the row count; .Word breaks on whitespace, .Char splits evenly.
		expanded, bmap, eowned := expand_tabs(ctx, g, ls, text, true, allocator)
		defer if eowned && free_temps { delete(expanded, allocator) }
		defer if free_temps { delete(bmap, allocator) }
		m := ctx.measure_proc(expanded, ui.Px(g.text_px), ui.Px(g.wrap_w))
		rows_n := max(int(m.y / ui.Px(g.row_h)), 1)
		per := max(1, len(expanded) / rows_n)
		pos := 0
		for pos < len(expanded) {
			end := min(pos + per, len(expanded))
			if g.wrap == .Word && end < len(expanded) {
				// Look back for a space break opportunity within this row.
				sp := end
				for sp > pos && expanded[sp - 1] != ' ' { sp -= 1 }
				if sp > pos { end = sp }
			}
			for end > pos + 1 && end < len(expanded) && (expanded[end] & 0xC0) == 0x80 {
				end -= 1
			}
			if end <= pos { end = min(pos + 1, len(expanded)) }
			vis := end
			if g.wrap == .Word {
				for vis > pos && expanded[vis - 1] == ' ' { vis -= 1 }
			}
			append(&out, Editor_Row{
				start = map_piece_byte(bmap, i32(pos)),
				vis_end = map_piece_byte(bmap, i32(vis)),
				sel_end = map_piece_byte(bmap, i32(end)),
			})
			pos = end
		}
		if len(out) == 0 { append(&out, Editor_Row{start = ls, vis_end = ls, sel_end = ls}) }
		return out[:]
	}
	// Real path: try the approximate single-character run first (safe here:
	// the editor shapes with letter_spacing 0 and default hinting); any
	// character that cannot be summed falls back to real shaping. Tabs keep
	// their tab-stop advances in the synthetic run.
	glyphs: [dynamic]t.Glyph
	glyphs.allocator = allocator
	defer if free_temps { delete(glyphs) }
	run: t.Shaped_Run
	if editor_can_approx(ctx, g, text) {
		if w, approx_ok := t.approx_glyphs(ctx.text_cache, text, g.font, g.text_px, &glyphs); approx_ok {
			run = t.Shaped_Run{glyphs = glyphs[:], width = w}
		} else {
			run = shape_piece(ctx, g, text)
		}
	} else {
		run = shape_piece(ctx, g, text)
	}
	segs := ui.text_segments(run, text, g.wrap_w, g.wrap, allocator)
	defer if free_temps { delete(segs, allocator) }
	for seg in segs {
		vis := seg.vis_end
		for vis > seg.start && text[vis-1] == ' ' { vis -= 1 }
		append(&out, Editor_Row{
			start = ls + seg.start,
			vis_end = ls + vis,
			sel_end = ls + seg.sel_end,
		})
	}
	if len(out) == 0 { append(&out, Editor_Row{start = ls, vis_end = ls, sel_end = ls}) }
	return out[:]
}

// --- line-map measure closure ---

editor_measure_ctx :: struct {
	ctx: ^ui.Context,
	g:   Editor_Geo,
}

// editor_measure_line: (natural width, visual rows) for one logical
// line text (no '\n'). Wrapped: width 0, rows from segmentation.
// Unwrapped: shaped width of the direct line (mock: expanded line), 1 row.
editor_measure_line :: proc(text: string, user: rawptr) -> (f32, i32) {
	em := cast(^editor_measure_ctx)user
	g := em.g
	if g.wrap != .None {
		rows := line_rows(em.ctx, g, 0, text)
		defer delete(rows)
		return 0, i32(len(rows))
	}
	if em.ctx.text_cache != nil {
		if editor_can_approx(em.ctx, g, text) {
			if w, approx_ok := t.approx_width(em.ctx.text_cache, text, g.font, g.text_px); approx_ok {
				return w, 1
			}
		}
		return piece_width(em.ctx, g, text), 1
	}
	expanded, _, eowned := expand_tabs(em.ctx, g, 0, text, false)
	defer if eowned { delete(expanded) }
	return piece_width(em.ctx, g, expanded), 1
}

editor_sync_map :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo) {
	key := Editor_Map_Key{
		font = g.font,
		px_bits = transmute(u32)g.text_px,
		wrap = g.wrap,
		wrap_w_bits = transmute(u32)g.wrap_w,
		tab = g.tab_stop,
	}
	em := editor_measure_ctx{ctx = ctx, g = g}
	line_map_sync(&st.lmap, &st.doc, key, editor_measure_line, &em)
}

// --- caret geometry over the map ---

Editor_Caret_Pos :: struct {
	row: i32, // absolute visual row
	x:   f32, // caret x within the row (piece-relative, expanded)
}

// caret_pos_of: where document offset `off` sits (row + x). x is
// measured on the expanded row piece.
caret_pos_of :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, off: i32) -> Editor_Caret_Pos {
	doc := &st.doc
	line := buf.document_line_of(doc, int(off))
	ls := i32(buf.document_line_start(doc, line))
	text := buf.document_line_text(doc, line)
	defer delete(text, doc.allocator)
	local := clamp(off - ls, 0, i32(len(text)))
	rows := line_rows(ctx, g, ls, text)
	defer delete(rows)
	r := 0
	for i in 0..<len(rows) {
		if rows[i].start <= ls + local { r = i } else { break }
	}
	if len(rows) == 0 { return {row = line_map_row_of_line(&st.lmap, i32(line)), x = 0} }
	row := rows[r]
	target := clamp(off, row.start, row.sel_end)
	if ctx.text_cache != nil {
		piece := buf.document_slice(doc, int(row.start), int(row.sel_end))
		defer delete(piece, doc.allocator)
		x := piece_caret_x(ctx, g, piece, target - row.start)
		return {row = line_map_row_of_line(&st.lmap, i32(line)) + i32(r), x = x}
	}
	// mock: piece in document bytes [row.start, row.sel_end), expanded
	piece_doc := buf.document_slice(doc, int(row.start), int(row.sel_end))
	defer delete(piece_doc, doc.allocator)
	expanded, bmap, eowned := expand_tabs(ctx, g, row.start, piece_doc, true)
	defer if eowned { delete(expanded) }
	defer delete(bmap)
	// document byte -> expanded byte: first piece byte whose map entry
	// is at or past the target document byte
	pb: i32 = i32(len(bmap) - 1)
	for i in 0..<len(bmap) {
		if bmap[i] >= target { pb = i32(i); break }
	}
	x := piece_caret_x(ctx, g, expanded, pb)
	return {row = line_map_row_of_line(&st.lmap, i32(line)) + i32(r), x = x}
}

// row_target: document offset in absolute visual row `row` nearest
// column x (piece-relative). Wrapped non-last rows never return the
// boundary belonging to the next row.
row_target :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, row: i32, x: f32) -> i32 {
	doc := &st.doc
	line, r := line_map_locate(&st.lmap, row)
	ls := i32(buf.document_line_start(doc, int(line)))
	text := buf.document_line_text(doc, int(line))
	defer delete(text, doc.allocator)
	rows := line_rows(ctx, g, ls, text)
	defer delete(rows)
	if r < 0 { r = 0 }
	if int(r) >= len(rows) { r = i32(len(rows)) - 1 }
	if len(rows) == 0 { return ls }
	erow := rows[r]
	last := int(r) + 1 == len(rows)
	if ctx.text_cache != nil {
		piece := buf.document_slice(doc, int(erow.start), int(erow.sel_end))
		defer delete(piece, doc.allocator)
		b := erow.start + piece_byte_at_x(ctx, g, piece, x)
		if !last && b >= erow.sel_end {
			b = max(erow.start, i32(buf.grapheme_prev(doc, int(erow.sel_end))))
		}
		return b
	}
	piece_doc := buf.document_slice(doc, int(erow.start), int(erow.sel_end))
	defer delete(piece_doc, doc.allocator)
	expanded, bmap, eowned := expand_tabs(ctx, g, erow.start, piece_doc, true)
	defer if eowned { delete(expanded) }
	defer delete(bmap)
	pb := piece_byte_at_x(ctx, g, expanded, x)
	b := map_piece_byte(bmap, pb)
	if !last && b >= erow.sel_end {
		b = max(erow.start, i32(buf.grapheme_prev(doc, int(erow.sel_end))))
	}
	return b
}

// offset_at: document offset under a pointer position. origin is the
// content's top-left in surface coords (panel pos + scroll).
offset_at :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, pos: ui.Vec2, origin: ui.Vec2) -> i32 {
	cx := f32(pos.x - origin.x - g.pad_x)
	cy := f32(pos.y - origin.y - g.pad_y)
	row := i32(f32(cy) / f32(g.row_h))
	if cy < 0 { row = 0 }
	row = clamp(row, 0, max(st.lmap.total - 1, 0))
	return row_target(ctx, st, g, row, cx)
}

// --- operations (the Rust editor_op table over Odin's event queue) ---

Editor_Op_Kind :: enum u8 {
	None, Insert, Backspace, Delete, Del_Word_Back, Del_Word_Fwd,
	Left, Right, Word_Left, Word_Right, Up, Down, Page_Up, Page_Down,
	Line_Start, Line_End, Doc_Start, Doc_End,
	Select_All, Copy, Cut, Paste, Undo, Redo,
}

Editor_Op :: struct {
	kind:   Editor_Op_Kind,
	text:   string, // Insert payload (borrowed from the event)
	select: bool,
}

// editor_filter drops ASCII controls except \n \r \t (Rust parity).
editor_filter :: proc(s: string, allocator := context.allocator) -> string {
	keep_all := true
	for i in 0..<len(s) {
		b := s[i]
		if b < 0x20 && b != '\n' && b != '\r' && b != '\t' { keep_all = false; break }
		if b == 0x7F { keep_all = false; break }
	}
	if keep_all { return s }
	out := make([dynamic]u8, 0, len(s), allocator)
	for i in 0..<len(s) {
		b := s[i]
		if (b < 0x20 && b != '\n' && b != '\r' && b != '\t') || b == 0x7F { continue }
		append(&out, b)
	}
	return string(out[:])
}

editor_op_for_event :: proc(ev: ^ui.Event, st: ^Editor_State) -> Editor_Op {
	if ev.kind == .Text {
		if ui.is_command_chord(ev.mods, ev.base, ev.text) { return {} }
		return {kind = .Insert, text = ev.text}
	}
	if ev.kind != .Key { return {} }
	shift := ev.mods & ui.Mods_Shift != 0
	ctrl := ev.mods & ui.Mods_Ctrl != 0
	if ctrl {
		#partial switch ev.code {
		case .Backspace: return {kind = .Del_Word_Back}
		case .Delete: return {kind = .Del_Word_Fwd}
		case .Left: return {kind = .Word_Left, select = shift}
		case .Right: return {kind = .Word_Right, select = shift}
		case .Home: return {kind = .Doc_Start, select = shift}
		case .End: return {kind = .Doc_End, select = shift}
		case: break
		}
		// fold base letter case for Ctrl chords; exact ui.Mods_Ctrl (no Shift)
		// except Ctrl+Shift+Z (redo); other Ctrl+Shift+letter chords pass
		// through to app shortcuts
		if ev.mods == ui.Mods_Ctrl || ev.mods == (ui.Mods_Ctrl | ui.Mods_Shift) {
			b := ui.key_letter(ev.base, ev.text)
			if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
			if ev.mods == (ui.Mods_Ctrl | ui.Mods_Shift) {
				if b == 'z' { return {kind = .Redo} }
			} else {
				switch b {
				case 'a': return {kind = .Select_All}
				case 'c': return {kind = .Copy}
				case 'x': return {kind = .Cut}
				case 'v': return {kind = .Paste}
				case 'z': return {kind = .Undo}
				case 'y': return {kind = .Redo}
				}
			}
		}
		return {}
	}
	// non-Ctrl ops reject Alt/Super chords (they are shortcuts, not edits)
	if ev.mods & (ui.Mods_Alt | ui.Mods_Super) != 0 { return {} }
#partial switch ev.code {
	case .Backspace: return {kind = .Backspace}
	case .Delete: return {kind = .Delete}
	case .Left: return {kind = .Left, select = shift}
	case .Right: return {kind = .Right, select = shift}
	case .Up: return {kind = .Up, select = shift}
	case .Down: return {kind = .Down, select = shift}
	case .Page_Up: return {kind = .Page_Up, select = shift}
	case .Page_Down: return {kind = .Page_Down, select = shift}
	case .Home: return {kind = .Line_Start, select = shift}
	case .End: return {kind = .Line_End, select = shift}
	case .Enter: return {kind = .Insert, text = "\n"}
	case .Tab:
		if st.tab_mode == .Navigate { return {} } // left for ui.focus_next below
		return {kind = .Insert, text = "\t"}
	case: break
	}
	// printable base letter (the editor caller encodes ev.base via its
	// scratch when op.text is empty)
	if ev.base != 0 && ev.base >= 0x20 && ev.base != 0x7F {
		return {kind = .Insert, text = ""}
	}
	return {}
}

// encode_rune_into writes r's UTF-8 into dst, returning the length.
encode_rune_into :: proc(dst: []byte, r: rune) -> int {
	b, n := uutf8.encode_rune(r)
	copy(dst[:n], b[:n])
	return n
}

editor_vertical_move :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, delta_rows: i32, select: bool) {
	editor_sync_map(ctx, st, g)
	doc := &st.doc
	head := i32(doc.sel.head)
	cp := caret_pos_of(ctx, st, g, head)
	if !st.goal_has {
		st.goal_x = ui.Px(cp.x)
		st.goal_has = true
	}
	target := cp.row + delta_rows
	off: i32
	if target < 0 {
		off = 0
	} else if target >= st.lmap.total {
		off = i32(buf.document_len(doc))
	} else {
		off = row_target(ctx, st, g, target, f32(st.goal_x))
	}
	buf.document_move_to(doc, int(off), select)
}

// editor_apply_op applies one op. Returns true when text mutated.
// goal_x resets for every non-vertical op (Rust parity).
editor_apply_op :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, op: Editor_Op, base_text: string) -> bool {
	doc := &st.doc
	now := u64(ctx.now_ms)
	ro := st.read_only
	vertical := op.kind == .Up || op.kind == .Down || op.kind == .Page_Up || op.kind == .Page_Down
	if !vertical { st.goal_has = false }
	changed := false
	switch op.kind {
	case .None:
	case .Insert:
		if !ro {
			txt := op.text
			if txt == "" { txt = base_text }
			f := editor_filter(txt)
			defer if f != txt { delete(f) }
			if len(f) > 0 { changed = buf.document_insert(doc, f, now) }
		}
	case .Backspace:
		if !ro { changed = buf.document_delete_backward(doc, now) }
	case .Delete:
		if !ro { changed = buf.document_delete_forward(doc, now) }
	case .Del_Word_Back:
		if !ro { changed = buf.document_delete_word_backward(doc, now) }
	case .Del_Word_Fwd:
		if !ro { changed = buf.document_delete_word_forward(doc, now) }
	case .Left: buf.document_move_left(doc, op.select)
	case .Right: buf.document_move_right(doc, op.select)
	case .Word_Left: buf.document_move_word_left(doc, op.select)
	case .Word_Right: buf.document_move_word_right(doc, op.select)
	case .Line_Start: buf.document_move_line_start(doc, op.select)
	case .Line_End: buf.document_move_line_end(doc, op.select)
	case .Doc_Start: buf.document_move_doc_start(doc, op.select)
	case .Doc_End: buf.document_move_doc_end(doc, op.select)
	case .Up: editor_vertical_move(ctx, st, g, -1, op.select)
	case .Down: editor_vertical_move(ctx, st, g, 1, op.select)
	case .Page_Up:
		page := max(i32(f32(g.vis_h) / f32(g.row_h)) - 1, 1)
		editor_vertical_move(ctx, st, g, -page, op.select)
	case .Page_Down:
		page := max(i32(f32(g.vis_h) / f32(g.row_h)) - 1, 1)
		editor_vertical_move(ctx, st, g, page, op.select)
	case .Select_All: buf.document_select_all(doc)
	case .Copy:
		sel := buf.document_selected_text(doc)
		if len(sel) > 0 {
			ui.clipboard_set(ctx, sel)
			delete(sel, doc.allocator)
		}
	case .Cut:
		if !ro {
			sel := buf.document_selected_text(doc)
			if len(sel) > 0 {
				ui.clipboard_set(ctx, sel)
				delete(sel, doc.allocator)
				changed = buf.document_delete_selection(doc, now)
			}
		}
	case .Paste:
		if !ro {
			ctx.clipboard_paste_req = true
		}
	case .Undo:
		if !ro { changed = buf.document_undo(doc) }
	case .Redo:
		if !ro { changed = buf.document_redo(doc) }
	}
	return changed
}

// --- the widget ---

// editor declares the editor: a scroll panel (both axes) holding the
// visible rows of st.doc with selection/caret, plus scrollbar thumbs.
// `o` is the outer box's ui.Options (sizing/bg/font/focusable via key);
// `eo` carries the look. Requires a nonzero key (focus identity).
// Returns this frame's edges. The outer node index (result.idx) is
// the same declaration order find/fragments use.
editor :: proc(ctx: ^ui.Context, key: u64, o: ui.Options, eo: Editor_Style, st: ^Editor_State, loc := #caller_location) -> Editor_Result {
	assert(key != 0, "editor requires a key (focus identity)")
	assert(st != nil, "editor requires state")
	doc := &st.doc
	sty := resolve_editor_style(ctx, eo, o.font, o.font_size)

	oo := o
	oo.key = key
	oo.clickable = true
	oo.focusable = true
	if oo.sem.role == .None { oo.sem.role = .Text_Area }
	if st.read_only { oo.sem.states |= {.Read_Only} }
	if oo.bg == 0 && sty.plain_bg != 0 { oo.bg = sty.plain_bg }
	panel_key := ui.key_of(key, 0x5C80711)
	outer := ui.open_container(ctx, oo, .Flow_Y)
	ui.debug_name_static(ctx, "editor", outer, loc)
	ui.cur_tree(ctx).nodes[outer].flags |= 1 << u32(ui.Node_Flag.Text_Holder)
	st.built_key = key
	st.built_idx = outer
	st.built_frame = ctx.build_index

	inert_ptr := ui.inert_has(ctx, .Pointer)
	inert_kbd := ui.inert_has(ctx, .Keyboard)
	has_focus := ctx.focus_id_prev == key
	focused := has_focus && !inert_kbd
	focus_lost_edge := !inert_kbd && st.was_focused && !has_focus
	focus_gained_edge := !inert_kbd && has_focus && !st.was_focused
	if focus_gained_edge { ui.caret_blink_restart(ctx) }

	sig := ui.signal(ctx, key)
	pressed := false
	left_press := false
	middle_press := false
	press_pos := sig.press_pos
	press_shift := false
	press_count := i32(ctx.press_count_this)
	if press_count < 1 { press_count = 1 }
	// press frame: the claimant press resolved this frame for our key
	if !inert_ptr && ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Left {
		pressed = true
		left_press = true
		press_shift = ctx.claimant_mods & ui.Mods_Shift != 0
	}
	if !inert_ptr && ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Middle {
		pressed = true
		middle_press = true
	}
	if !inert_ptr && ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Right {
		pressed = true
	}
	if sig.dragging {
		ui.drag_consume(ctx, key)
	}
	if pressed {
		ui.set_focus(ctx, key)
		ui.ime_claim_press(ctx, key, ctx.claimant_seq)
	}
	if ui.press_outside(ctx, key) { ui.clear_focus_if(ctx, key) }
	if ui.hovered(ctx, key) {
		ui.cursor_request(ctx, .Text)
	}
	_ = press_pos

	// viewport: last frame's panel size; first frame falls back to the
	// window and asks for another (wake) — the standing one-frame rule.
	vis_w, vis_h := ctx.avail.x, ctx.avail.y
	if r, ok := ui.last_rect(ctx, panel_key); ok {
		vis_w, vis_h = r.w, r.h
	} else {
		ui.wake_next_frame(ctx)
	}
	if st.viewport_hint.x > 0 { vis_w = max(vis_w, st.viewport_hint.x) }
	if st.viewport_hint.y > 0 { vis_h = max(vis_h, st.viewport_hint.y) }
	st.viewport_hint = {}

	g := editor_geo(ctx, o, sty, st, vis_w, vis_h)
	changed_any := false

	// ---- keyboard input (focused editor takes its ops) ----
	if focused {
		if ctx.ime_unfocus_frame != ctx.build_index {
			ui.ime_claim(ctx, key)
		}
		before_sel := doc.sel
		before_ver := buf.document_version(doc)
		has_text_frame := false
		for ev in ctx.events {
			if ev.kind == .Text && !ev.consumed && len(ev.text) > 0 {
				has_text_frame = true
				break
			}
		}
		for ei in 0..<len(ctx.events) {
			ev := &ctx.events[ei]
			if ev.consumed { continue }
			// Tab/Shift+Tab in Navigate mode: consume + ui.focus_next; leave
			// modified chords (Ctrl+Tab, Alt+Tab) for the app
			if ev.kind == .Key && ev.code == .Tab && !ev.repeat && st.tab_mode == .Navigate &&
			   (ev.mods == 0 || ev.mods == ui.Mods_Shift) {
				ui.consume_event(ctx, ev)
				ui.focus_next(ctx, ev.mods == ui.Mods_Shift ? -1 : 1)
				continue
			}
			if ev.kind == .Ime_Delete_Surrounding {
				if !st.read_only {
					total := buf.document_len(doc)
					head := doc.sel.head
					lo := clamp(head - int(ev.before_bytes), 0, total)
					hi := clamp(head + int(ev.after_bytes), 0, total)
					lo = buf.document_snap(doc, lo)
					hi = buf.document_snap(doc, hi)
					if hi > lo {
						buf.document_set_selection(doc, lo, hi)
						if buf.document_delete_selection(doc, u64(ctx.now_ms)) { changed_any = true }
					}
				}
				ui.consume_event(ctx, ev)
				continue
			}
			op := editor_op_for_event(ev, st)
			if op.kind == .None { continue }
			// a .Text event for this frame already carries the character:
			// don't insert the same key's base fallback a second time
			if op.kind == .Insert && ev.kind == .Key && op.text == "" && ev.base != 0 && has_text_frame {
				ui.consume_event(ctx, ev)
				continue
			}
			// base-letter fallback scratch (only when text empty)
			base_text: string
			scratch: [4]byte
			if op.kind == .Insert && op.text == "" && ev.base != 0 {
				n := encode_rune_into(scratch[:], ev.base)
				base_text = string(scratch[:n])
			}
			if editor_apply_op(ctx, st, g, op, base_text) { changed_any = true }
			ui.consume_event(ctx, ev)
		}
		if doc.sel != before_sel || buf.document_version(doc) != before_ver {
			st.reveal = true
			st.reveal_whole = false
			ui.caret_blink_restart(ctx)
		}
	}
	editor_sync_map(ctx, st, g)

	// ---- mouse (press places/selects; drag extends + auto-scrolls) ----
	if pr, ok := ui.last_rect(ctx, panel_key); ok {
		origin := ui.Vec2{pr.x - st.scroll.scroll_x, pr.y - st.scroll.scroll_y}
		if left_press {
			off := offset_at(ctx, st, g, press_pos, origin)
			switch {
			case press_count <= 1 && press_shift:
				anchor := i32(doc.sel.anchor)
				buf.document_move_to(doc, int(off), true)
				st.drag = {gran = .Char, lo = anchor, hi = anchor}
				st.dragging = true
			case press_count <= 1:
				buf.document_set_selection(doc, int(off), int(off))
				st.drag = {gran = .Char, lo = off, hi = off}
				st.dragging = true
			case press_count == 2:
				lo, hi := buf.document_word_range(doc, int(off))
				buf.document_set_selection(doc, int(lo), int(hi))
				st.drag = {gran = .Word, lo = i32(lo), hi = i32(hi)}
				st.dragging = true
			case:
				lo, hi := buf.document_line_range_with_newline(doc, int(off))
				buf.document_set_selection(doc, int(lo), int(hi))
				st.drag = {gran = .Line, lo = i32(lo), hi = i32(hi)}
				st.dragging = true
			}
			st.goal_has = false
			ui.caret_blink_restart(ctx)
		} else if middle_press {
			off := offset_at(ctx, st, g, press_pos, origin)
			buf.document_set_selection(doc, int(off), int(off))
			st.goal_has = false
			if !st.read_only {
				if txt, ok := ui.primary_get(ctx); ok && len(txt) > 0 {
					f := editor_filter(txt)
					defer if f != txt { delete(f) }
					if len(f) > 0 { if buf.document_insert(doc, f, u64(ctx.now_ms)) { changed_any = true } }
					ctx.primary_paste_req = false
				} else {
					ctx.primary_paste_req = true
				}
			}
			ui.caret_blink_restart(ctx)
			editor_sync_map(ctx, st, g)
		} else if st.dragging {
			if ctx.pointer_cancel_this_frame {
				st.dragging = false
			} else if ui.left_mouse_down(ctx) {
				// auto-scroll while the pointer is outside the panel
				scalef := ctx.scale
				speed :: proc(dist, scalef: f32, row_h: ui.Px) -> f32 {
					s := dist * 0.25
					lo := 2.0 * scalef
					hi := 3.0 * f32(row_h)
					if s < lo { return lo }
					if s > hi { return hi }
					return s
				}
				moved_out := false
				mx, my := ctx.mouse.x, ctx.mouse.y
				if my < pr.y {
					st.scroll.scroll_y -= ui.Px(speed(f32(pr.y - my), scalef, g.row_h))
					if st.scroll.scroll_y < 0 { st.scroll.scroll_y = 0 }
					moved_out = true
				} else if my > pr.y + pr.h {
					st.scroll.scroll_y += ui.Px(speed(f32(my - pr.y - pr.h), scalef, g.row_h))
					moved_out = true
				}
				if g.wrap == .None {
					if mx < pr.x {
						st.scroll.scroll_x -= ui.Px(speed(f32(pr.x - mx), scalef, g.row_h))
						if st.scroll.scroll_x < 0 { st.scroll.scroll_x = 0 }
						moved_out = true
					} else if mx > pr.x + pr.w {
						st.scroll.scroll_x += ui.Px(speed(f32(mx - pr.x - pr.w), scalef, g.row_h))
						moved_out = true
					}
				}
				origin2 := ui.Vec2{pr.x - st.scroll.scroll_x, pr.y - st.scroll.scroll_y}
				at := offset_at(ctx, st, g, ctx.mouse, origin2)
				anchor, head := st.drag.lo, at
				if st.drag.gran != .Char {
					ulo, uhi: i32
					if st.drag.gran == .Word {
						lo, hi := buf.document_word_range(doc, int(at))
						ulo, uhi = i32(lo), i32(hi)
					} else {
						lo, hi := buf.document_line_range_with_newline(doc, int(at))
						ulo, uhi = i32(lo), i32(hi)
					}
					if at < st.drag.lo {
						anchor, head = st.drag.hi, ulo
					} else {
						anchor, head = st.drag.lo, uhi
					}
				}
				if doc.sel.anchor != int(anchor) || doc.sel.head != int(head) {
					buf.document_set_selection(doc, int(anchor), int(head))
					ui.caret_blink_restart(ctx)
					editor_sync_map(ctx, st, g)
				}
				if moved_out { ui.wake_next_frame(ctx) }
			} else {
				// released: the finished selection is the primary
				sel := buf.document_selected_text(doc)
				if len(sel) > 0 {
					ui.primary_set(ctx, sel)
					delete(sel, doc.allocator)
				}
				st.dragging = false
			}
		}
	}

	// ---- reveal (same-frame scroll to the caret/selection) ----
	if st.reveal {
		editor_reveal(ctx, st, g, vis_w, vis_h, sty)
	}

	// model extents pre-clamp same-frame in ui.scroll_begin
	content_w := g.wrap != .None ? ui.Px(g.wrap_w) + 2 * g.pad_x : ui.Px(line_map_max_width(&st.lmap)) + 2 * g.pad_x
	content_h := ui.Px(f32(st.lmap.total) * f32(g.row_h)) + 2 * g.pad_y
	st.scroll.content_w = content_w
	st.scroll.content_h = content_h

	sopts := ui.Scroll_Opts{
		key = panel_key,
		width = ui.sizing_fill(1), height = ui.sizing_fill(1),
		bg = sty.plain_bg, axes = {.X, .Y},
	}
	panel := ui.scroll_begin(ctx, sopts, &st.scroll)
	editor_draw(ctx, key, st, sty, g, vis_w, vis_h)
	ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
	ui.scrollbar_thumb(ctx, sopts, &st.scroll, false)
	ui.scroll_end(ctx, sopts, &st.scroll, panel)

	ui.end(ctx) // outer
	if !inert_kbd { st.was_focused = has_focus }
	return Editor_Result{
		changed = changed_any,
		pressed = pressed,
		focused = focused,
		focus_gained = focus_gained_edge,
		focus_lost = focus_lost_edge,
		key = key,
		idx = outer,
	}
}

// editor_reveal scrolls so the caret (or whole selection) shows,
// moving the least that takes; clears the pending reveal when the
// target is already in view or the move landed.
editor_reveal :: proc(ctx: ^ui.Context, st: ^Editor_State, g: Editor_Geo, vis_w, vis_h: ui.Px, eo: Editor_Style = {}) {
	doc := &st.doc
	whole := st.reveal_whole && doc.sel.anchor != doc.sel.head
	head_off := i32(doc.sel.head)
	if whole {
		lo, _ := buf.selection_range(doc.sel)
		head_off = i32(lo)
	}
	cp := caret_pos_of(ctx, st, g, head_off)
	content_w := g.wrap != .None ? ui.Px(g.wrap_w) + 2 * g.pad_x : ui.Px(line_map_max_width(&st.lmap)) + 2 * g.pad_x
	content_h := ui.Px(f32(st.lmap.total) * f32(g.row_h)) + 2 * g.pad_y
	_ = content_w
	moved := false
	top := g.pad_y + ui.Px(f32(cp.row)) * g.row_h
	bottom := top + g.row_h
	if cp.row == 0 { top = 0 }
	if cp.row + 1 == st.lmap.total { bottom += g.pad_y }
	view_top := st.scroll.scroll_y
	if top < view_top {
		st.scroll.scroll_y = top
		moved = true
	} else if bottom > view_top + vis_h {
		st.scroll.scroll_y = bottom - vis_h
		moved = true
	}
	if st.scroll.scroll_y < 0 { st.scroll.scroll_y = 0 }
	max_y := content_h - vis_h
	if max_y < 0 { max_y = 0 }
	if st.scroll.scroll_y > max_y { st.scroll.scroll_y = max_y }
	if g.wrap == .None {
		scale := ctx.scale
		caret_w := eo.caret_w
		if caret_w <= 0 { caret_w = ui.dp(ctx, 1.5) }
		margin := ui.Px(4.0 * scale) + caret_w
		x := g.pad_x + ui.Px(cp.x)
		view_left := st.scroll.scroll_x
		x_end: ui.Px
		has_end := false
		if whole {
			_, hi := buf.selection_range(doc.sel)
			ce := caret_pos_of(ctx, st, g, i32(hi))
			if ce.row == cp.row {
				x_end = g.pad_x + ui.Px(ce.x)
				has_end = true
			}
		}
		move_x := proc(st: ^Editor_State, v: ui.Px, vis_w: ui.Px, view_left: ui.Px, x: ui.Px, margin: ui.Px, x_end: ui.Px, has_end: bool) -> bool {
			moved2 := false
			to_left := x - margin
			if has_end && x_end - x + 2 * margin <= vis_w {
				if to_left < view_left {
					st.scroll.scroll_x = max(to_left, 0)
					moved2 = true
				} else if x_end + margin > view_left + vis_w {
					st.scroll.scroll_x = x_end + margin - vis_w
					moved2 = true
				}
			} else {
				if to_left < view_left || (has_end && x + margin > view_left + vis_w) {
					st.scroll.scroll_x = max(to_left, 0)
					moved2 = true
				} else if !has_end && x + margin > view_left + vis_w {
					st.scroll.scroll_x = x + margin - vis_w
					moved2 = true
				}
			}
			return moved2
		}
		if move_x(st, 0, vis_w, view_left, x, margin, x_end, has_end) { moved = true }
		if st.scroll.scroll_x < 0 { st.scroll.scroll_x = 0 }
		max_x := content_w - vis_w
		if max_x < 0 { max_x = 0 }
		if st.scroll.scroll_x > max_x { st.scroll.scroll_x = max_x }
	}
	if moved {
		// keep the reveal pending: the next frame re-clamps against the
		// solved panel geometry (first-frame ctx.avail fallback converges)
		ui.wake_next_frame(ctx)
	} else {
		st.reveal = false
		st.reveal_whole = false
	}
}

@(private = "file")
first_mark_overlap :: proc(marks: []Editor_Mark, row_start: i32) -> int {
	l, h := 0, len(marks)
	for l < h {
		m := (l + h) / 2
		if marks[m].hi <= row_start { l = m + 1 } else { h = m }
	}
	return l
}

@(private = "file")
first_highlight_overlap :: proc(hls: []Editor_Highlight, row_start: i32) -> int {
	l, h := 0, len(hls)
	for l < h {
		m := (l + h) / 2
		if hls[m].hi <= row_start { l = m + 1 } else { h = m }
	}
	return l
}

// dim_tabs returns color spans over `text` with every tab byte colored
// `color`, cutting any input spans that overlap a tab. Spans stay sorted,
// non-overlapping and color-only (geometry fields zero).
dim_tabs :: proc(spans: []ui.Text_Span, text: string, color: ui.Packed_Color, allocator := context.allocator) -> []ui.Text_Span {
	out := make([dynamic]ui.Text_Span, 0, len(spans) + 4, allocator)
	n := len(text)
	if n == 0 { return out[:] }
	paint := make([]ui.Packed_Color, n, allocator)
	present := make([]bool, n, allocator)
	for sp in spans {
		a := clamp(int(sp.start), 0, n)
		b := clamp(int(sp.end), 0, n)
		for i in a..<b {
			paint[i] = sp.color
			present[i] = true
		}
	}
	for i in 0..<n {
		if text[i] == '\t' {
			paint[i] = color
			present[i] = true
		}
	}
	i := 0
	for i < n {
		if !present[i] {
			i += 1
			continue
		}
		start := i
		c := paint[i]
		i += 1
		for i < n && present[i] && paint[i] == c { i += 1 }
		append(&out, ui.Text_Span{start = i32(start), end = i32(i), color = c})
	}
	return out[:]
}

// row_doc_x maps a document byte to its x offset inside the current row
// piece: direct shaped glyphs on the real path, expansion map on mock.
row_doc_x :: proc(
	ctx: ^ui.Context,
	g: Editor_Geo,
	erow: Editor_Row,
	piece_full: string,
	run_full: t.Shaped_Run,
	expanded: string,
	bmap: []i32,
	doc_byte: i32,
) -> f32 {
	if ctx.text_cache != nil {
		local := clamp(doc_byte - erow.start, 0, i32(len(piece_full)))
		return ui.run_caret_x(run_full, 0, local)
	}
	return doc_byte_to_piece_x(ctx, g, expanded, bmap, doc_byte)
}

// editor_draw declares the visible rows inside the scroll wrapper:
// mark bands, selection bands, row labels, caret — all .absolute
// kids of a canvas, exactly placed (Rust parity).
editor_draw :: proc(ctx: ^ui.Context, key: u64, st: ^Editor_State, eo: Editor_Style, g: Editor_Geo, vis_w, vis_h: ui.Px) {
	doc := &st.doc
	canvas := ui.absolute(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit(), hit = .Ignore})
	_ = canvas

	// colors (defaults mirror text_input's)
	text_col := eo.text_color
	if text_col == 0 { text_col = ui.pack_srgb8(230, 230, 235, 255) }
	sel_col := eo.selection
	if sel_col == 0 { sel_col = ui.pack_srgb8(60, 100, 200, 160) }
	mark_col := eo.mark
	if mark_col == 0 { mark_col = ui.pack_srgb8(200, 170, 60, 90) }
	tab_mark_col := eo.tab_mark
	if tab_mark_col == 0 { tab_mark_col = ui.pack_srgb8(140, 140, 145, 115) }
	caret_col := eo.caret
	if caret_col == 0 { caret_col = ui.pack_srgb8(120, 180, 255, 255) }

	content_h := ui.Px(f32(st.lmap.total) * f32(g.row_h)) + 2 * g.pad_y
	view_top := clamp(st.scroll.scroll_y, 0, max(content_h - vis_h, 0))
	top_row := int((f32(view_top - g.pad_y) / f32(g.row_h)))
	if view_top < g.pad_y { top_row = 0 }
	if top_row < 0 { top_row = 0 }
	bottom_row := int((f32(view_top + vis_h - g.pad_y) / f32(g.row_h))) + 1
	// wheel prediction expands the visible window (does not shift view_top)
	if scan := ui.wheel_peek(ctx, ui.key_of(key, 0x5C80711), 0, ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super); scan.claimed {
		unit := scan.pixels ? f32(1) : ui.wheel_line_px(ctx)
		px := scan.dy * unit
		extra_rows := int(math.ceil(abs(px) / max(f32(g.row_h), 1.0)))
		if scan.dy > 0 {
			bottom_row += extra_rows + 1
		} else if scan.dy < 0 {
			top_row -= extra_rows + 1
			if top_row < 0 { top_row = 0 }
		}
	}
	EDGE_ROWS :: 2
	r0 := clamp(top_row - EDGE_ROWS, 0, int(max(st.lmap.total - 1, 0)))
	r1 := clamp(bottom_row + EDGE_ROWS, r0, int(st.lmap.total))

	sel_lo, sel_hi := buf.selection_range(doc.sel)
	lit := st.highlights_version == buf.document_version(doc) && len(st.highlights) > 0
	marked := editor_marks(st)

	caret_at_x, caret_at_y: ui.Px
	have_caret := false
	inert_kbd := ui.inert_has(ctx, .Keyboard)
	draw_caret := !inert_kbd && st.show_caret && (ctx.focus_id_prev == key || ui.ime_owned_by(ctx, key)) && ui.caret_blink_on(ctx)

	if r0 < r1 {
		frame_al := ui.frame_allocator(ctx)
		line, in_line := line_map_locate(&st.lmap, i32(r0))
		line_row0 := i32(r0) - in_line
		for int(line) < len(st.lmap.rows) && line_row0 < i32(r1) {
			nrows := st.lmap.rows[line]
			ls := i32(buf.document_line_start(doc, int(line)))
			text := buf.document_line_text_alloc(doc, int(line), frame_al)
			rows := line_rows(ctx, g, ls, text, frame_al)
			for r in 0..<int(nrows) {
				abs_row := line_row0 + i32(r)
				if abs_row < i32(r0) { continue }
				if abs_row >= i32(r1) { break }
				if r >= len(rows) { break }
				erow := rows[r]
				y := g.pad_y + ui.Px(f32(abs_row)) * g.row_h
				piece_full: string
				run_full: t.Shaped_Run
				expanded: string
				bmap: []i32
				if ctx.text_cache != nil {
					piece_full = buf.document_slice_alloc(doc, int(erow.start), int(erow.sel_end), frame_al)
					run_full = shape_piece(ctx, g, piece_full)
				} else {
					piece_doc := buf.document_slice_alloc(doc, int(erow.start), int(erow.sel_end), frame_al)
					expanded, bmap, _ = expand_tabs(ctx, g, erow.start, piece_doc, true, frame_al)
				}
				// marks bands behind the text (binary search: sorted, apart)
				mi := first_mark_overlap(marked, erow.start)
				for ; mi < len(marked) && marked[mi].lo < erow.sel_end; mi += 1 {
					mk := marked[mi]
					lo := max(mk.lo, erow.start)
					hi := min(mk.hi, erow.sel_end)
					if hi > lo {
						x0 := row_doc_x(ctx, g, erow, piece_full, run_full, expanded, bmap, lo)
						x1 := row_doc_x(ctx, g, erow, piece_full, run_full, expanded, bmap, hi)
						ui.box(ctx, ui.Options{
							width = ui.sizing_fixed(ui.Px(x1 - x0)), height = ui.sizing_fixed(g.row_h),
							bg = mark_col, hit = .Ignore,
							fixed_pos = {g.pad_x + ui.Px(x0), y},
						})
					}
				}
				// selection band
				touches := sel_lo < sel_hi && sel_hi > int(erow.start) && sel_lo <= int(erow.sel_end)
				if touches {
					lo := max(i32(sel_lo), erow.start)
					hi := min(i32(sel_hi), erow.sel_end)
					includes_nl := i32(sel_hi) > erow.sel_end && int(line) + 1 < buf.document_line_count(doc) && r == int(nrows) - 1
					x0 := row_doc_x(ctx, g, erow, piece_full, run_full, expanded, bmap, lo)
					x1 := row_doc_x(ctx, g, erow, piece_full, run_full, expanded, bmap, hi)
					if includes_nl && r == int(nrows) - 1 {
						x1 += f32(g.text_px) * 0.5
					}
					if x1 > x0 {
						ui.box(ctx, ui.Options{
							width = ui.sizing_fixed(ui.Px(x1 - x0)), height = ui.sizing_fixed(g.row_h),
							bg = sel_col, hit = .Ignore,
							fixed_pos = {g.pad_x + ui.Px(x0), y},
						})
					}
				}
				// row text piece: direct document slice (real shaping) or
				// the visible prefix of the mock expansion
				vis_piece: string
				if ctx.text_cache != nil {
					vis_piece = buf.document_slice_alloc(doc, int(erow.start), int(erow.vis_end), frame_al)
				} else {
					vis_len := int(piece_byte_of_doc(bmap, erow.vis_end))
					if vis_len > len(expanded) { vis_len = len(expanded) }
					vis_piece = expanded[:vis_len]
				}
				if len(vis_piece) > 0 {
					tl_w := piece_width(ctx, g, vis_piece)
					// spans: highlights clipped to this piece + selection tint
					final_spans: []ui.Text_Span
					if lit {
						spans := make([dynamic]ui.Text_Span, 0, 4, frame_al)
						hi0 := first_highlight_overlap(st.highlights[:], erow.start)
						for hi_i := hi0; hi_i < len(st.highlights) && st.highlights[hi_i].lo < erow.vis_end; hi_i += 1 {
							hl := st.highlights[hi_i]
							lo := max(hl.lo, erow.start)
							hi := min(hl.hi, erow.vis_end)
							if hi > lo {
								plo, phi: i32
								if ctx.text_cache != nil {
									plo = lo - erow.start
									phi = hi - erow.start
								} else {
									plo = piece_byte_of_doc(bmap, lo)
									phi = piece_byte_of_doc(bmap, hi)
								}
								append(&spans, ui.Text_Span{start = plo, end = phi, color = hl.color})
							}
						}
						final_spans = spans[:]
					}
					if st.show_tabs && ctx.text_cache != nil && strings_contains_byte(vis_piece, '\t') {
						final_spans = dim_tabs(final_spans, vis_piece, tab_mark_col, frame_al)
					}
					piece_idx := ui.label_impl(ctx, vis_piece, ui.Options{
						key = ui.key_of(ui.key_of(key, u64(line)), u64(r)),
						width = ui.sizing_fixed(ui.Px(tl_w)), height = ui.sizing_fixed(g.row_h),
						font = g.font,
						font_size = ui.Px(g.text_px),
						text_color = text_col,
						sel_text_color = eo.selection_text,
						wrap = .None,
						no_select = true, hit = .Ignore,
						spans = final_spans,
						fixed_pos = {g.pad_x, y},
					}, true, editor_tab_columns(g), g.show_tabs)
					// selection tint range on the piece
					if touches && eo.selection_text != 0 {
						plo, phi: i32
						a := max(i32(sel_lo), erow.start)
						b := min(i32(sel_hi), erow.vis_end)
						if ctx.text_cache != nil {
							plo = clamp(a - erow.start, 0, i32(len(vis_piece)))
							phi = clamp(b - erow.start, 0, i32(len(vis_piece)))
						} else {
							plo = piece_byte_of_doc(bmap, a)
							phi = piece_byte_of_doc(bmap, b)
						}
						if phi > plo {
							ui.text_set_selection(ctx, ui.cur_tree(ctx).nodes[piece_idx].key, plo, phi)
						}
					}
				}

				// caret tracking
				head := i32(doc.sel.head)
				if head >= erow.start && (head < erow.sel_end || (r == int(nrows) - 1 && head <= erow.sel_end)) {
					x := row_doc_x(ctx, g, erow, piece_full, run_full, expanded, bmap, head)
					caret_at_x = g.pad_x + ui.Px(x)
					caret_at_y = y
					have_caret = true
				}
			}
			line_row0 += nrows
			line += 1
		}
	}

	if draw_caret && have_caret {
		cw := editor_style_phys(ctx, eo.caret_w, 1.5)
		if cw < 1 { cw = 1 }
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(cw), height = ui.sizing_fixed(g.row_h),
			bg = caret_col, hit = .Ignore,
			fixed_pos = {caret_at_x, caret_at_y},
		})
	}
	ui.end(ctx) // canvas

	// IME caret from last frame's panel geometry
	if ui.ime_owned_by(ctx, key) {
		if pr, ok := ui.last_rect(ctx, ui.key_of(key, 0x5C80711)); ok && have_caret {
			ui.ime_set_caret(ctx, key, ui.Rect{
				x = pr.x + caret_at_x - st.scroll.scroll_x,
				y = pr.y + caret_at_y - st.scroll.scroll_y,
				w = 1, h = g.row_h,
			})
		}
	}
}

// doc_byte_to_piece_x: mock-path caret x of a document byte within an
// expanded piece (bmap: piece_byte -> doc_byte).
doc_byte_to_piece_x :: proc(ctx: ^ui.Context, g: Editor_Geo, expanded: string, bmap: []i32, doc_byte: i32) -> f32 {
	pb := piece_byte_of_doc(bmap, doc_byte)
	return piece_caret_x(ctx, g, expanded, pb)
}

// piece_byte_of_doc inverts the expansion map: first piece byte whose
// document byte is at or past doc_byte.
piece_byte_of_doc :: proc(bmap: []i32, doc_byte: i32) -> i32 {
	if len(bmap) == 0 { return 0 }
	for i in 0..<len(bmap) {
		if bmap[i] >= doc_byte { return i32(i) }
	}
	return i32(len(bmap) - 1)
}

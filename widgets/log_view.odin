package widgets

// Optimized virtualized read-only streaming log / code viewer built on
// ui.vlist + ui.selection_area. Features selectable & copyable text,
// right-aligned editor-style line number gutter, auto-follow with scroll-up
// pause, and pluggable callback-based syntax highlighting.

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import t "chiib:text"

// Log_Highlight_Proc produces syntax color spans for a single visible line.
// Append spans to `out_spans` (backed by frame_allocator) and optionally
// return a fallback base color (0 = style default text color).
Log_Highlight_Proc :: #type proc(
	line_idx: i32,
	text: string,
	theme: ^Theme,
	out_spans: ^[dynamic]ui.Text_Span,
	user: rawptr,
) -> ui.Packed_Color

// Log_Highlighter pairs a highlight callback with optional caller state.
// A zero value uses log_highlight_default.
Log_Highlighter :: struct {
	highlight: Log_Highlight_Proc,
	user:      rawptr,
}

// Log_Ref optionally cross-links a log line to an item owned by an inspector extension
// (e.g. an HTTP request ID in a Network panel). Zero value means no link.
Log_Ref :: struct {
	ext_id:  u64,
	item_id: u64,
}

// Log_Line is one entry passed to log_view. Explicit `spans` override the
// highlighter for that line; `level_color` adds a left gutter accent bar.
// Structured fields (`has_level`, `level`, `tag`, `detail`, `ref`) default to zero
// for backward compatibility; legacy lines with `has_level == false` always
// pass severity filters.
Log_Line :: struct {
	text:        string,
	spans:       []ui.Text_Span,
	level_color: ui.Packed_Color,
	has_level:   bool,
	level:       log.Level,
	tag:         string,
	detail:      string,
	ref:         Log_Ref,
}

// Log_Level_Mask is a bit set of hidden core:log severities (zero = all shown).
Log_Level_Mask :: bit_set[log.Level; u64]

// Log_Filter_State holds optional filter, search, cached visible-index, and
// detail-pane state shared across log_filter_bar, log_view, and log_detail_pane.
// Call log_filter_state_destroy on shutdown.
Log_Filter_State :: struct {
	hidden_levels: Log_Level_Mask,
	tag_filter:    string,             // legacy single-tag filter ("" = all)
	tag_filters:   [dynamic]string,    // multi-select tag filters (empty = all)
	tag_picker:    Multi_Select_State, // collapsible/scrollable source picker state
	search:        Text_Input_State,   // reuses widgets.text_input
	visible:       [dynamic]i32,       // cached filtered source-line indices (capacity retained)
	filter_gen:    u64,                // bumped on any filter mutation
	cached_gen:    u64,                // filter_gen corresponding to `visible`
	cached_count:  i32,                // source len(lines) scanned into `visible`
	detail_open:   bool,
	detail_scroll: ui.Scroll_State,
}

// log_filter_state_init resets `f` to show all levels, all tags, and no search.
log_filter_state_init :: proc(f: ^Log_Filter_State) {
	if f == nil { return }
	f.hidden_levels = {}
	f.tag_filter = ""
	clear(&f.tag_filters)
	f.tag_picker.open = false
	clear(&f.tag_picker.search.text)
	clear(&f.search.text)
	clear(&f.visible)
	f.filter_gen = 1
	f.cached_gen = 0
	f.cached_count = 0
	f.detail_open = false
}

// log_filter_state_destroy frees heap storage owned by `f`.
log_filter_state_destroy :: proc(f: ^Log_Filter_State) {
	if f == nil { return }
	delete(f.tag_filters)
	multi_select_state_destroy(&f.tag_picker)
	delete(f.search.text)
	delete(f.visible)
	f^ = {}
}

// log_filter_is_active reports whether any severity, tag, or search filter is set.
log_filter_is_active :: proc(f: ^Log_Filter_State) -> bool {
	if f == nil { return false }
	return f.hidden_levels != {} || len(f.tag_filter) > 0 || len(f.tag_filters) > 0 || len(f.search.text) > 0
}

// log_tag_color maps a log package/tag name deterministically to a theme palette color.
log_tag_color :: proc(tag: string, theme: ^Theme) -> ui.Packed_Color {
	if len(tag) == 0 { return theme.colors.on_surface_faint }
	h: u32 = 2166136261
	for i := 0; i < len(tag); i += 1 {
		h ~= u32(tag[i])
		h *= 16777619
	}
	pal := theme.colors.chart_palette
	return pal[int(h % u32(len(pal)))]
}

@(private = "file")
ascii_lower :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' { return b + ('a' - 'A') }
	return b
}

@(private = "package")
contains_fold_ascii :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	if len(needle) > len(haystack) { return false }
	limit := len(haystack) - len(needle)
	for i := 0; i <= limit; i += 1 {
		ok := true
		for j := 0; j < len(needle); j += 1 {
			if ascii_lower(haystack[i + j]) != ascii_lower(needle[j]) {
				ok = false
				break
			}
		}
		if ok { return true }
	}
	return false
}

@(private = "package")
log_line_matches :: proc(f: ^Log_Filter_State, ln: ^Log_Line) -> bool {
	if ln.has_level && (ln.level in f.hidden_levels) {
		return false
	}
	if len(f.tag_filters) > 0 {
		matched := false
		for tg in f.tag_filters {
			if ln.tag == tg {
				matched = true
				break
			}
		}
		if !matched { return false }
	} else if len(f.tag_filter) > 0 && ln.tag != f.tag_filter {
		return false
	}
	if len(f.search.text) > 0 {
		q := string(f.search.text[:])
		if !contains_fold_ascii(ln.text, q) && !contains_fold_ascii(ln.tag, q) {
			return false
		}
	}
	return true
}

// log_filter_sync keeps `f.visible` synchronized with `lines` using O(1) cache
// hits when unchanged, O(delta) incremental appends when streaming, and full
// rebuild only on filter change or shrink/reset.
log_filter_sync :: proc(f: ^Log_Filter_State, lines: []Log_Line) {
	if f == nil || !log_filter_is_active(f) { return }
	n := i32(len(lines))
	if f.cached_gen == f.filter_gen && f.cached_count == n {
		return
	}
	start: i32 = 0
	if f.cached_gen == f.filter_gen && f.cached_count >= 0 && f.cached_count < n {
		start = f.cached_count
	} else {
		clear(&f.visible)
	}
	for i := start; i < n; i += 1 {
		if log_line_matches(f, &lines[i]) {
			append(&f.visible, i)
		}
	}
	f.cached_gen = f.filter_gen
	f.cached_count = n
}

// Log_View_State holds persistent scroll, vlist, auto-follow, expanded rows,
// and selection state for a log viewer. Call log_view_state_destroy on shutdown.
Log_View_State :: struct {
	scroll:      ui.Scroll_State,
	vlist:       ui.VList_State,
	auto_follow: bool,
	last_count:  i32,
	selected:    i32,
	last_scroll: ui.Px,
	expanded:    [dynamic]i32, // source line indices currently expanded
}

// Log_View_Style configures a log viewer's appearance. Lengths are physical Px.
Log_View_Style :: struct {
	bg:           ui.Packed_Color,
	gutter_bg:    ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	text:         ui.Packed_Color,
	line_no_col:  ui.Packed_Color,
	sel_color:    ui.Packed_Color,
	sel_text:     ui.Packed_Color,
	row_sel_bg:   ui.Packed_Color,
	row_hover_bg: ui.Packed_Color,
	pill_bg:      ui.Packed_Color,
	pill_border:  ui.Packed_Color,
	pill_text:    ui.Packed_Color,
	row_h:        ui.Px,
	gutter_w:     ui.Px,
	pad_x:        ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
}

// log_view_style_themed returns a log viewer style derived from `theme`,
// scaled for `ctx`.
log_view_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Log_View_Style {
	c := theme.colors
	return Log_View_Style{
		bg           = c.field,
		gutter_bg    = c.surface,
		border       = c.border,
		border_w     = max(ui.dp(ctx, theme.shapes.border_w), 1),
		text         = c.on_surface,
		line_no_col  = c.on_surface_faint,
		sel_color    = c.selection,
		sel_text     = c.on_selection,
		row_sel_bg   = with_alpha(c.surface_selected, 140),
		row_hover_bg = with_alpha(c.surface_hover, 90),
		pill_bg      = with_alpha(c.surface_raised, 224),
		pill_border  = c.border_raised,
		pill_text    = c.accent,
		row_h        = ui.dp(ctx, 21),
		gutter_w     = ui.dp(ctx, 52),
		pad_x        = ui.dp(ctx, theme.spacing.m),
		font         = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.small),
	}
}

// log_view_style_default resolves a log viewer style from active theme/scopes.
log_view_style_default :: proc(ctx: ^ui.Context) -> Log_View_Style {
	theme := current_theme_ptr(ctx)
	st := log_view_style_themed(ctx, theme)
	if v, ok := style_scope_text_font(ctx); ok { st.font = v }
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w)
	if v, ok := style_scope_selection_color(ctx); ok { st.sel_color = v }
	if v, ok := style_scope_selection_text_color(ctx); ok { st.sel_text = v }
	return st
}

// log_view_state_init enables auto-follow and clears selection and expanded rows.
log_view_state_init :: proc(st: ^Log_View_State) {
	st.auto_follow = true
	st.selected = -1
	st.last_count = -1
	clear(&st.expanded)
}

// log_view_state_destroy releases storage owned by `st`.
log_view_state_destroy :: proc(st: ^Log_View_State) {
	ui.vlist_free(&st.vlist)
	delete(st.expanded)
}

@(private = "package")
log_row_is_expanded :: proc(st: ^Log_View_State, src_i: i32) -> bool {
	for x in st.expanded {
		if x == src_i { return true }
	}
	return false
}

@(private = "file")
log_row_toggle_expanded :: proc(st: ^Log_View_State, src_i: i32) {
	for x, i in st.expanded {
		if x == src_i {
			ordered_remove(&st.expanded, i)
			return
		}
	}
	append(&st.expanded, src_i)
}

// log_collapse_single_line replaces '\n'/'\r' with spaces for 1-line collapsed display.
// Returns `s` verbatim (zero copies) when it contains no newline characters.
@(private = "file")
log_collapse_single_line :: proc(s: string, al: mem.Allocator) -> string {
	has_nl := false
	for i := 0; i < len(s); i += 1 {
		if s[i] == '\n' || s[i] == '\r' {
			has_nl = true
			break
		}
	}
	if !has_nl { return s }
	buf := make([]u8, len(s), al)
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		buf[i] = (c == '\n' || c == '\r') ? ' ' : c
	}
	return string(buf)
}

// log_highlight_default is the built-in log syntax highlighter: colors log
// levels (ERR/WARN/INFO/DEBUG/OK), timestamps, quoted strings, key=value
// keys, and numeric/duration literals from `theme`.
log_highlight_default :: proc(
	_: i32,
	text: string,
	theme: ^Theme,
	out_spans: ^[dynamic]ui.Text_Span,
	_: rawptr,
) -> ui.Packed_Color {
	c := theme.colors
	syn := theme.syntax
	n := len(text)
	i := 0
	for i < n {
		ch := text[i]
		if ch == ' ' || ch == '\t' {
			i += 1
			continue
		}
		// Quoted string "..."
		if ch == '"' {
			start := i
			i += 1
			for i < n && text[i] != '"' {
				if text[i] == '\\' && i + 1 < n { i += 1 }
				i += 1
			}
			if i < n { i += 1 }
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = syn.string})
			continue
		}
		// Token scan until whitespace
		start := i
		for i < n && text[i] != ' ' && text[i] != '\t' { i += 1 }
		tok := text[start:i]

		// Log severity keywords
		if tok == "ERR" || tok == "ERROR" || tok == "FATAL" || tok == "PANIC" || tok == "[ERR]" || tok == "[ERROR]" {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.error})
			continue
		}
		if tok == "WARN" || tok == "WARNING" || tok == "[WARN]" {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.warn})
			continue
		}
		if tok == "INFO" || tok == "[INFO]" {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.info})
			continue
		}
		if tok == "DEBUG" || tok == "TRACE" || tok == "[DEBUG]" {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.on_surface_faint})
			continue
		}
		if tok == "OK" || tok == "PASS" {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.ok})
			continue
		}

		// Timestamp like 12:34:56 or 2026-12-22
		if len(tok) >= 8 && ((tok[2] == ':' && tok[5] == ':') || (tok[4] == '-' && tok[7] == '-')) {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = c.on_surface_faint})
			continue
		}

		// key=value pairs
		eq := -1
		for k in 1..<len(tok) - 1 {
			if tok[k] == '=' { eq = k; break }
		}
		if eq > 0 {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(start + eq), color = syn.key})
			val := tok[eq + 1:]
			if len(val) > 0 && val[0] >= '0' && val[0] <= '9' {
				append(out_spans, ui.Text_Span{start = i32(start + eq + 1), end = i32(i), color = syn.number})
			} else if len(val) > 0 && val[0] == '"' {
				append(out_spans, ui.Text_Span{start = i32(start + eq + 1), end = i32(i), color = syn.string})
			}
			continue
		}

		// Leading-digit numbers/durations (e.g. 16.2ms, 0042, 99%)
		if tok[0] >= '0' && tok[0] <= '9' {
			append(out_spans, ui.Text_Span{start = i32(start), end = i32(i), color = syn.number})
		}
	}
	return 0
}

@(private = "file")
log_row_id :: proc(i: i32, user: rawptr) -> u64 {
	return u64(i) + 1
}

// log_view renders a virtualized read-only streaming log/code viewer over
// `lines` with selectable text, aligned monospace line numbers, and pluggable
// syntax highlighting. Returns the clicked row index, or -1.
log_view :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Log_View_State,
	lines: []Log_Line,
	show_line_numbers := true,
	style: Log_View_Style = {},
	highlighter: Log_Highlighter = {},
	filter: ^Log_Filter_State = nil,
	loc := #caller_location,
) -> (clicked_row: i32) {
	assert(key != 0, "log_view requires a key")
	assert(st != nil, "log_view requires state")
	theme := current_theme_ptr(ctx)
	sty := merge_style(style, log_view_style_default(ctx))
	clicked_row = -1

	hl_proc: Log_Highlight_Proc = log_highlight_default
	if highlighter.highlight != nil { hl_proc = highlighter.highlight }
	hl_user := highlighter.user

	filtered := filter != nil && log_filter_is_active(filter)
	if filtered {
		log_filter_sync(filter, lines)
	}
	count := filtered ? i32(len(filter.visible)) : i32(len(lines))
	scroll_key := ui.key_from(key, "scroll")
	area_key := ui.key_from(key, "sel_area")
	vp_w: ui.Px = 0
	vp_h := ui.dp(ctx, 300)
	if pr, ok := ui.last_rect(ctx, scroll_key); ok {
		if pr.w > 0 { vp_w = pr.w }
		if pr.h > 0 { vp_h = pr.h }
	}
	row_w := vp_w > 0 ? ui.sizing_fixed(vp_w) : ui.sizing_fill(1)
	total_h := ui.Px(f32(count) * f32(sty.row_h))
	max_scroll := max(total_h - vp_h, 0)

	// Detect manual upward scroll -> pause auto_follow.
	if st.auto_follow && st.scroll.scroll_y < st.last_scroll - ui.Px(1) && st.scroll.scroll_y < max_scroll - ui.Px(2) {
		st.auto_follow = false
	}

	// Re-enable auto_follow via End or 'G' while focused.
	if !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == key {
		if ui.key_press(ctx, key, .End, 0, 0) || ui.key_press(ctx, key, .Unknown, 'G', 0) {
			st.auto_follow = true
		}
	}

	// Snap to bottom when auto_follow is active and new lines arrived.
	if st.auto_follow && count > st.last_count {
		st.scroll.scroll_y = max_scroll
		st.scroll.want_y = max_scroll
	}
	if count == 0 {
		clear(&st.expanded)
	}
	st.last_count = count

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		clip = .Local,
		focusable = true,
		sem = ui.Sem_Opts{role = .Text_Area, label = "Log view", states = {.Read_Only}},
	})
	ui.debug_name_static(ctx, "log_view", loc = loc)

	sopts := ui.Scroll_Opts{
		key = scroll_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes = {.Y},
	}
	panel := ui.scroll_begin(ctx, sopts, &st.scroll)
	ui.selection_area_begin(ctx, ui.Options{
		key = area_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		sel_color = sty.sel_color,
		sel_text_color = sty.sel_text,
	})
	first, last := ui.vlist_begin(ctx, &st.vlist, &st.scroll, vp_h, count, log_row_id, u64(count), sty.row_h, nil)

	// Measure aligned tag column width (capped for legibility) across visible rows.
	has_any_tag := false
	max_tag_chars := 0
	for i := first; i < last; i += 1 {
		src_i := filtered ? filter.visible[i] : i
		ln := lines[src_i]
		if len(ln.tag) > 0 {
			has_any_tag = true
			if len(ln.tag) > max_tag_chars { max_tag_chars = len(ln.tag) }
		}
	}
	tag_col_w: ui.Px = 0
	if has_any_tag {
		est_tag_w := ui.Px(f32(max_tag_chars) * f32(sty.font_size) * 0.62) + ui.dp(ctx, 4)
		tag_col_w = clamp(est_tag_w, ui.dp(ctx, 40), ui.dp(ctx, 90))
	}

	al := ui.frame_allocator(ctx)
	for i := first; i < last; i += 1 {
		src_i := filtered ? filter.visible[i] : i
		ln := lines[src_i]
		rk := ui.vlist_row_key(&st.vlist, log_row_id(src_i, nil))
		sig := ui.signal(ctx, rk)
		if sig.left_clicked {
			log_row_toggle_expanded(st, src_i)
			st.selected = src_i
			clicked_row = src_i
			if filter != nil && (len(ln.detail) > 0 || ln.ref.ext_id != 0) {
				filter.detail_open = true
			}
		}
		is_exp := log_row_is_expanded(st, src_i)
		is_sel := st.selected == src_i
		bg: ui.Packed_Color = 0
		if is_sel {
			bg = sty.row_sel_bg
		} else if sig.hovering {
			bg = sty.row_hover_bg
		}
		row_h_sizing := is_exp ? ui.Sizing{kind = .Fit, min = sty.row_h, max = ui.inf_px()} : ui.sizing_fixed(sty.row_h)
		ui.row(ctx, ui.Options{
			key = rk,
			width = row_w,
			height = row_h_sizing,
			bg = bg,
			cross = is_exp ? .Stretch : .Center,
			clickable = true,
		})
		if show_line_numbers {
			ui.row(ctx, ui.Options{
				width = ui.sizing_fixed(sty.gutter_w),
				height = ui.sizing_fill(1),
				bg = sty.gutter_bg,
				pad = {ui.dp(ctx, 6), is_exp ? ui.dp(ctx, 3) : 0, ui.dp(ctx, 8), 0},
				justify = .End,
				cross = is_exp ? .Start : .Center,
				hit = .Ignore,
			})
			nbuf := make([]u8, 16, al)
			ns := fmt.bprintf(nbuf, "%d", src_i + 1)
			ui.label(ctx, ns, ui.Options{
				font = sty.font,
				font_size = sty.font_size,
				text_color = sty.line_no_col,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
			})
			ui.end(ctx)
			gutter_col := ln.level_color
			if gutter_col == 0 && ln.has_level {
				switch ln.level {
				case .Debug:   gutter_col = theme.colors.on_surface_faint
				case .Info:    gutter_col = theme.colors.info
				case .Warning: gutter_col = theme.colors.warn
				case .Error, .Fatal: gutter_col = theme.colors.error
				}
			}
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(max(sty.border_w, 1)),
				height = ui.sizing_fill(1),
				bg = gutter_col != 0 ? gutter_col : sty.border,
				hit = .Ignore,
			})
		}

		disp_text := is_exp ? ln.text : log_collapse_single_line(ln.text, al)

		// Compute syntax spans for visible line only (zero steady-state alloc).
		spans := ln.spans
		base_col := sty.text
		if len(spans) == 0 && hl_proc != nil {
			sbuf := make([dynamic]ui.Text_Span, 0, 8, al)
			if override := hl_proc(src_i, disp_text, theme, &sbuf, hl_user); override != 0 {
				base_col = override
			}
			spans = sbuf[:]
		}

		ui.row(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = is_exp ? ui.sizing_fit() : ui.sizing_fill(1),
			pad = {sty.pad_x, is_exp ? ui.dp(ctx, 3) : 0, sty.pad_x, is_exp ? ui.dp(ctx, 3) : 0},
			gap = ui.dp(ctx, 8),
			cross = is_exp ? .Start : .Center,
			clip = .Local,
		})
		if has_any_tag {
			if ui.row_scope(ctx, ui.Options{
				width  = ui.sizing_fixed(tag_col_w),
				height = ui.sizing_fit(),
				cross  = .Center,
				clip   = .Local,
				hit    = .Ignore,
			}) {
				if len(ln.tag) > 0 {
					tcol := log_tag_color(ln.tag, theme)
					ui.label(ctx, ln.tag, ui.Options{
						width      = ui.sizing_fill(1),
						font       = sty.font,
						font_size  = sty.font_size,
						text_color = tcol,
						wrap       = .None,
						ellipsize  = true,
						max_lines  = 1,
						no_select  = true,
						hit        = .Ignore,
					})
				}
			}
		}
		ui.label(ctx, disp_text, ui.Options{
			key = ui.key_from(rk, "txt"),
			width = ui.sizing_fill(1),
			font = sty.font,
			font_size = sty.font_size,
			text_color = base_col,
			sel_color = sty.sel_color,
			sel_text_color = sty.sel_text,
			spans = spans,
			wrap = is_exp ? .Word : .None,
			ellipsize = !is_exp,
			max_lines = is_exp ? 0 : 1,
			text_sep = "\n",
			has_text_sep = true,
		})
		ui.end(ctx)
		ui.end(ctx)
	}

	ui.vlist_end(ctx, &st.vlist, &st.scroll)
	ui.selection_area_end(ctx)
	ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
	ui.scroll_end(ctx, sopts, &st.scroll, panel)

	// Floating "Follow ↓" pill when paused away from bottom.
	if !st.auto_follow && max_scroll > 0 {
		pk := ui.key_from(key, "follow")
		psig := ui.signal(ctx, pk)
		if psig.hovering { ui.cursor_request(ctx, .Hand) }
		if psig.left_clicked {
			st.auto_follow = true
			st.scroll.scroll_y = max_scroll
			st.scroll.want_y = max_scroll
		}
		ui.row(ctx, ui.Options{
			key = pk,
			width = ui.sizing_fit(),
			height = ui.sizing_fit(),
			bg = sty.pill_bg,
			border = sty.pill_border,
			border_w = sty.border_w,
			radius = ui.dp(ctx, 14),
			pad = ui.dp_inset(ctx, 10, 4, 10, 4),
			clickable = true,
			z = 1,
			float = ui.Float_Spec{
				anchor = key,
				at = .BottomRight,
				dx = ui.dp(ctx, 12),
				dy = ui.dp(ctx, 12),
				keep_inside = true,
			},
			sem = ui.Sem_Opts{role = .Button, label = "Follow tail"},
		})
		ui.label(ctx, "Follow ↓", ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.pill_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
	}

	ui.end(ctx)
	st.last_scroll = st.scroll.scroll_y
	return clicked_row
}

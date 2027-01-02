package widgets

// Virtualized unified and side-by-side line diff viewer built on
// `ui.scroll_begin` + `ui.vlist`. Computes line diffs in pure Odin (no
// external dependencies) and accepts an optional external span provider for
// language-specific syntax coloring without coupling `chiib` to any tokenizer.

import "core:fmt"
import "core:strings"
import t "chiib:text"
import ui "chiib:ui"

// Diff_Mode selects unified (single-column) or side-by-side presentation.
Diff_Mode :: enum u8 {
	Unified,
	Side_By_Side,
}

// Diff_Line_Kind classifies one side of a diff row.
Diff_Line_Kind :: enum u8 {
	Context,
	Added,
	Removed,
	Empty, // alignment filler in Side_By_Side mode
}

// Diff_Row is one rendered row in either unified or side-by-side mode.
// Slices borrow from the `old_text` / `new_text` strings passed to
// `diff_viewer_set_texts`.
Diff_Row :: struct {
	left_kind:  Diff_Line_Kind,
	left_line:  i32, // 1-based line number, 0 when absent
	left_text:  string,
	right_kind: Diff_Line_Kind,
	right_line: i32, // 1-based line number, 0 when absent
	right_text: string,
	hunk:       i32, // 1-based hunk id for changed rows, 0 for context
}

// Diff_Stats summarizes changes computed by `diff_viewer_set_texts`.
Diff_Stats :: struct {
	added:   i32,
	removed: i32,
	hunks:   i32,
}

// Diff_Viewer_Opts configures optional hooks for `diff_viewer`.
Diff_Viewer_Opts :: struct {
	tokenizer:   Line_Tokenizer,
	tok_user:    rawptr,
	show_header: bool, // optional built-in summary bar (+added / -removed)
}

// Diff_Viewer_Style configures `diff_viewer` appearance. Lengths are physical Px.
Diff_Viewer_Style :: struct {
	bg:           ui.Packed_Color,
	gutter_bg:    ui.Packed_Color,
	gutter_text:  ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	radius:       ui.Px,
	text:         ui.Packed_Color,
	add_bg:       ui.Packed_Color,
	add_gutter:   ui.Packed_Color,
	add_sign:     ui.Packed_Color,
	del_bg:       ui.Packed_Color,
	del_gutter:   ui.Packed_Color,
	del_sign:     ui.Packed_Color,
	empty_bg:     ui.Packed_Color,
	hover_bg:     ui.Packed_Color,
	selected_bg:  ui.Packed_Color,
	font:         t.Font_Id,
	font_size:    ui.Px,
	row_h:        ui.Px,
	gutter_w:     ui.Px,
}

// Diff_Viewer_State holds persistent diff rows, scroll, vlist, and selection
// state. Release with `diff_viewer_state_destroy`.
Diff_Viewer_State :: struct {
	mode:         Diff_Mode,
	scroll:       ui.Scroll_State,
	vlist:        ui.VList_State,
	unified_rows: [dynamic]Diff_Row,
	split_rows:   [dynamic]Diff_Row,
	stats:        Diff_Stats,
	gen:          u64,
	selected_row: i32,
}

// diff_viewer_state_init initializes `st` with `selected_row = -1`.
diff_viewer_state_init :: proc(st: ^Diff_Viewer_State, mode: Diff_Mode = .Side_By_Side) {
	st.mode = mode
	st.selected_row = -1
}

// diff_viewer_state_destroy frees dynamic storage owned by `st`.
diff_viewer_state_destroy :: proc(st: ^Diff_Viewer_State) {
	if st == nil { return }
	ui.vlist_free(&st.vlist)
	delete(st.unified_rows)
	delete(st.split_rows)
	st.unified_rows = nil
	st.split_rows = nil
}

// diff_viewer_style_themed returns a theme-derived `Diff_Viewer_Style` scaled for `ctx`.
diff_viewer_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Diff_Viewer_Style {
	c := theme.colors
	font := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Diff_Viewer_Style{
		bg          = c.surface,
		gutter_bg   = c.background,
		gutter_text = c.on_surface_faint,
		border      = c.border,
		border_w    = ui.dp(ctx, theme.shapes.border_w),
		radius      = ui.dp(ctx, theme.shapes.radius_m),
		text        = c.on_surface,
		add_bg      = with_alpha(c.ok, 30),
		add_gutter  = with_alpha(c.ok, 52),
		add_sign    = c.ok,
		del_bg      = with_alpha(c.error, 30),
		del_gutter  = with_alpha(c.error, 52),
		del_sign    = c.error,
		empty_bg    = with_alpha(c.background, 150),
		hover_bg    = with_alpha(c.surface_hover, 110),
		selected_bg = with_alpha(c.accent, 42),
		font        = font,
		font_size   = ui.dp(ctx, theme.text.small),
		row_h       = ui.dp(ctx, 22),
		gutter_w    = ui.dp(ctx, 38),
	}
}

// diff_viewer_style_default resolves a `Diff_Viewer_Style` from the active theme.
diff_viewer_style_default :: proc(ctx: ^ui.Context) -> Diff_Viewer_Style {
	theme := current_theme_ptr(ctx)
	st := diff_viewer_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, st.font, theme)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

@(private = "file")
split_lines_borrowed :: proc(s: string, out: ^[dynamic]string) {
	clear(out)
	if len(s) == 0 { return }
	rem := s
	for {
		nl := strings.index_byte(rem, '\n')
		if nl < 0 {
			line := rem
			if len(line) > 0 && line[len(line) - 1] == '\r' {
				line = line[:len(line) - 1]
			}
			append(out, line)
			break
		}
		line := rem[:nl]
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		append(out, line)
		rem = rem[nl + 1:]
	}
}

@(private = "file")
Diff_Op :: struct {
	kind:       Diff_Line_Kind,
	old_idx:    i32, // 0-based
	new_idx:    i32, // 0-based
	text:       string,
}

// diff_viewer_set_texts computes line diffs between `old_text` and `new_text`
// and populates both unified and side-by-side row tables. `old_text` and
// `new_text` must remain alive while `st` is rendered.
diff_viewer_set_texts :: proc(st: ^Diff_Viewer_State, old_text, new_text: string) {
	assert(st != nil, "diff_viewer_set_texts requires state")
	clear(&st.unified_rows)
	clear(&st.split_rows)
	st.stats = {}
	st.gen += 1
	st.selected_row = -1

	old_lines: [dynamic]string
	new_lines: [dynamic]string
	defer delete(old_lines)
	defer delete(new_lines)
	split_lines_borrowed(old_text, &old_lines)
	split_lines_borrowed(new_text, &new_lines)

	n := len(old_lines)
	m := len(new_lines)

	// Strip common prefix and suffix to shrink the diff core.
	prefix := 0
	for prefix < n && prefix < m && old_lines[prefix] == new_lines[prefix] {
		prefix += 1
	}
	suffix := 0
	for suffix < (n - prefix) && suffix < (m - prefix) &&
		old_lines[n - 1 - suffix] == new_lines[m - 1 - suffix] {
		suffix += 1
	}

	ops: [dynamic]Diff_Op
	defer delete(ops)
	reserve(&ops, max(n, m) + 16)

	for i in 0 ..< prefix {
		append(&ops, Diff_Op{kind = .Context, old_idx = i32(i), new_idx = i32(i), text = old_lines[i]})
	}

	mid_n := n - prefix - suffix
	mid_m := m - prefix - suffix

	// Compute LCS DP for the middle slice (bounded cell cap falls back to
	// whole-hunk delete+insert so pathological inputs never blow memory).
	MAX_DP_CELLS :: 4_000_000
	if mid_n > 0 && mid_m > 0 && mid_n * mid_m <= MAX_DP_CELLS {
		cols := mid_m + 1
		dp := make([]i32, (mid_n + 1) * cols)
		defer delete(dp)
		for i := mid_n - 1; i >= 0; i -= 1 {
			oi := old_lines[prefix + i]
			row_off := i * cols
			next_off := (i + 1) * cols
			for j := mid_m - 1; j >= 0; j -= 1 {
				if oi == new_lines[prefix + j] {
					dp[row_off + j] = dp[next_off + j + 1] + 1
				} else {
					a := dp[next_off + j]
					b := dp[row_off + j + 1]
					dp[row_off + j] = a >= b ? a : b
				}
			}
		}

		i, j := 0, 0
		for i < mid_n || j < mid_m {
			if i < mid_n && j < mid_m && old_lines[prefix + i] == new_lines[prefix + j] {
				append(&ops, Diff_Op{
					kind    = .Context,
					old_idx = i32(prefix + i),
					new_idx = i32(prefix + j),
					text    = old_lines[prefix + i],
				})
				i += 1
				j += 1
			} else if i < mid_n && (j == mid_m || dp[(i + 1) * cols + j] >= dp[i * cols + j + 1]) {
				append(&ops, Diff_Op{
					kind    = .Removed,
					old_idx = i32(prefix + i),
					new_idx = -1,
					text    = old_lines[prefix + i],
				})
				i += 1
			} else {
				append(&ops, Diff_Op{
					kind    = .Added,
					old_idx = -1,
					new_idx = i32(prefix + j),
					text    = new_lines[prefix + j],
				})
				j += 1
			}
		}
	} else {
		for i in 0 ..< mid_n {
			append(&ops, Diff_Op{kind = .Removed, old_idx = i32(prefix + i), new_idx = -1, text = old_lines[prefix + i]})
		}
		for j in 0 ..< mid_m {
			append(&ops, Diff_Op{kind = .Added, old_idx = -1, new_idx = i32(prefix + j), text = new_lines[prefix + j]})
		}
	}

	for s in 0 ..< suffix {
		oi := n - suffix + s
		ni := m - suffix + s
		append(&ops, Diff_Op{kind = .Context, old_idx = i32(oi), new_idx = i32(ni), text = old_lines[oi]})
	}

	// Build unified rows + hunk ids + stats.
	hunk_id: i32 = 0
	in_hunk := false
	for op in ops {
		row_hunk: i32 = 0
		if op.kind == .Context {
			in_hunk = false
		} else {
			if !in_hunk {
				hunk_id += 1
				in_hunk = true
			}
			row_hunk = hunk_id
			if op.kind == .Added { st.stats.added += 1 }
			if op.kind == .Removed { st.stats.removed += 1 }
		}
		append(&st.unified_rows, Diff_Row{
			left_kind  = op.kind,
			left_line  = op.old_idx >= 0 ? op.old_idx + 1 : 0,
			left_text  = op.text,
			right_kind = op.kind,
			right_line = op.new_idx >= 0 ? op.new_idx + 1 : 0,
			right_text = op.text,
			hunk       = row_hunk,
		})
	}
	st.stats.hunks = hunk_id

	// Build side-by-side rows by pairing contiguous Removed + Added runs.
	hunk_id = 0
	idx := 0
	for idx < len(ops) {
		if ops[idx].kind == .Context {
			op := ops[idx]
			append(&st.split_rows, Diff_Row{
				left_kind  = .Context,
				left_line  = op.old_idx + 1,
				left_text  = op.text,
				right_kind = .Context,
				right_line = op.new_idx + 1,
				right_text = op.text,
				hunk       = 0,
			})
			idx += 1
			continue
		}
		hunk_id += 1
		rem_start := idx
		for idx < len(ops) && ops[idx].kind == .Removed { idx += 1 }
		rem_end := idx
		add_start := idx
		for idx < len(ops) && ops[idx].kind == .Added { idx += 1 }
		add_end := idx

		n_rem := rem_end - rem_start
		n_add := add_end - add_start
		pairs := max(n_rem, n_add)
		for k in 0 ..< pairs {
			row := Diff_Row{hunk = hunk_id}
			if k < n_rem {
				r := ops[rem_start + k]
				row.left_kind = .Removed
				row.left_line = r.old_idx + 1
				row.left_text = r.text
			} else {
				row.left_kind = .Empty
			}
			if k < n_add {
				a := ops[add_start + k]
				row.right_kind = .Added
				row.right_line = a.new_idx + 1
				row.right_text = a.text
			} else {
				row.right_kind = .Empty
			}
			append(&st.split_rows, row)
		}
	}
}

@(private = "file")
diff_row_id :: proc(i: i32, user: rawptr) -> u64 {
	_ = user
	return u64(i) + 1
}

@(private = "file")
draw_diff_code_line :: proc(
	ctx: ^ui.Context,
	line: string,
	sty: ^Diff_Viewer_Style,
	opts: ^Diff_Viewer_Opts,
) {
	if len(line) == 0 {
		return
	}
	if opts.tokenizer == nil {
		ui.label(ctx, line, ui.Options{
			text_color = sty.text,
			font       = sty.font,
			font_size  = sty.font_size,
			wrap       = .None,
			hit        = .Ignore,
		})
		return
	}
	spans_buf: [64]Syntax_Span
	count := opts.tokenizer(line, spans_buf[:], opts.tok_user)
	if count <= 0 {
		ui.label(ctx, line, ui.Options{
			text_color = sty.text,
			font       = sty.font,
			font_size  = sty.font_size,
			wrap       = .None,
			hit        = .Ignore,
		})
		return
	}
	if count > len(spans_buf) { count = len(spans_buf) }
	theme := current_theme_ptr(ctx)
	cursor: i32 = 0
	line_len := i32(len(line))
	for s in spans_buf[:count] {
		a := clamp(s.start, cursor, line_len)
		b := clamp(s.end, a, line_len)
		if a > cursor {
			ui.label(ctx, line[cursor:a], ui.Options{
				text_color = sty.text,
				font       = sty.font,
				font_size  = sty.font_size,
				wrap       = .None,
				hit        = .Ignore,
			})
		}
		if b > a {
			col := s.color != 0 ? s.color : syntax_role_color(theme, s.role)
			ui.label(ctx, line[a:b], ui.Options{
				text_color = col,
				font       = sty.font,
				font_size  = sty.font_size,
				wrap       = .None,
				hit        = .Ignore,
			})
		}
		cursor = b
	}
	if cursor < line_len {
		ui.label(ctx, line[cursor:line_len], ui.Options{
			text_color = sty.text,
			font       = sty.font,
			font_size  = sty.font_size,
			wrap       = .None,
			hit        = .Ignore,
		})
	}
}

@(private = "file")
draw_diff_pane_cell :: proc(
	ctx: ^ui.Context,
	kind: Diff_Line_Kind,
	line_no: i32,
	text: string,
	sty: ^Diff_Viewer_Style,
	opts: ^Diff_Viewer_Opts,
) {
	bg: ui.Packed_Color = 0
	gutter_bg := sty.gutter_bg
	sign := " "
	sign_col := sty.gutter_text
	switch kind {
	case .Context:
	case .Added:
		bg = sty.add_bg
		gutter_bg = sty.add_gutter
		sign = "+"
		sign_col = sty.add_sign
	case .Removed:
		bg = sty.del_bg
		gutter_bg = sty.del_gutter
		sign = "-"
		sign_col = sty.del_sign
	case .Empty:
		bg = sty.empty_bg
		gutter_bg = sty.empty_bg
	}

	if ui.row_scope(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		bg     = bg,
		cross  = .Center,
		clip   = .Local,
	}) {
		if ui.row_scope(ctx, ui.Options{
			width   = ui.sizing_fixed(sty.gutter_w),
			height  = ui.sizing_fixed(sty.row_h),
			bg      = gutter_bg,
			cross   = .Center,
			justify = .End,
			pad     = {0, 0, ui.dp(ctx, 6), 0},
		}) {
			if line_no > 0 {
				num_buf: [16]u8
				ui.label(ctx, fmt.bprintf(num_buf[:], "%d", line_no), ui.Options{
					text_color = sty.gutter_text,
					font       = sty.font,
					font_size  = sty.font_size,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
			}
		}
		if ui.row_scope(ctx, ui.Options{
			width   = ui.sizing_fixed(ui.dp(ctx, 18)),
			height  = ui.sizing_fixed(sty.row_h),
			cross   = .Center,
			justify = .Center,
		}) {
			ui.label(ctx, sign, ui.Options{
				text_color = sign_col,
				font       = sty.font,
				font_size  = sty.font_size,
				wrap       = .None,
				no_select  = true,
				hit        = .Ignore,
			})
		}
		if ui.row_scope(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(sty.row_h),
			cross  = .Center,
			pad    = {ui.dp(ctx, 4), 0, ui.dp(ctx, 8), 0},
			clip   = .Local,
		}) {
			if kind != .Empty {
				draw_diff_code_line(ctx, text, sty, opts)
			}
		}
	}
}

// diff_viewer renders `st` inside the current layout container and returns the
// index of any row clicked this frame (`-1` if none).
diff_viewer :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Diff_Viewer_State,
	opts: Diff_Viewer_Opts = {},
	style: Diff_Viewer_Style = {},
	loc := #caller_location,
) -> (clicked_row: i32) {
	assert(key != 0, "diff_viewer requires a key")
	assert(st != nil, "diff_viewer requires state")
	sty := merge_style(style, diff_viewer_style_default(ctx))
	local_opts := opts
	clicked_row = -1

	rows := st.mode == .Side_By_Side ? st.split_rows[:] : st.unified_rows[:]
	row_count := i32(len(rows))
	vlist_gen := st.gen * 2 + u64(st.mode)

	scroll_key := ui.key_from(key, "scroll")
	vp_h: ui.Px = ui.dp(ctx, 320)
	if pr, ok := ui.last_rect(ctx, scroll_key); ok && pr.h > 0 {
		vp_h = pr.h
	}

	if ui.column_scope(ctx, ui.Options{
		key      = key,
		width    = ui.sizing_fill(1),
		height   = ui.sizing_fill(1),
		bg       = sty.bg,
		border   = sty.border,
		border_w = sty.border_w,
		radius   = sty.radius,
		clip     = .Local,
	}) {
		ui.debug_name_static(ctx, "diff_viewer", loc = loc)
		if local_opts.show_header {
			if ui.row_scope(ctx, ui.Options{
				width = ui.sizing_fill(1),
				bg    = sty.gutter_bg,
				pad   = ui.dp_inset(ctx, 10, 6, 10, 6),
				gap   = ui.dp(ctx, 8),
				cross = .Center,
			}) {
				abuf, rbuf, hbuf: [24]u8
				badge(ctx, fmt.bprintf(abuf[:], "+%d", st.stats.added), .Ok)
				badge(ctx, fmt.bprintf(rbuf[:], "-%d", st.stats.removed), .Error)
				badge(ctx, fmt.bprintf(hbuf[:], "%d hunks", st.stats.hunks), .Neutral)
			}
			divider(ctx)
		}

		sopts := ui.Scroll_Opts{
			key    = scroll_key,
			width  = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			axes   = {.Y},
		}
		snode := ui.scroll_begin(ctx, sopts, &st.scroll)
		first, last := ui.vlist_begin(ctx, &st.vlist, &st.scroll, vp_h, row_count, diff_row_id, vlist_gen, sty.row_h, nil)
		for i := first; i < last; i += 1 {
			r := rows[i]
			rkey := ui.vlist_row_key(&st.vlist, diff_row_id(i, nil))
			sig := ui.signal(ctx, rkey)
			if sig.hovering { ui.cursor_request(ctx, .Hand) }
			if sig.left_clicked {
				st.selected_row = i
				clicked_row = i
			}
			row_bg: ui.Packed_Color = 0
			if st.selected_row == i {
				row_bg = sty.selected_bg
			} else if sig.hovering {
				row_bg = sty.hover_bg
			}

			if ui.row_scope(ctx, ui.Options{
				key       = rkey,
				width     = ui.sizing_fill(1),
				height    = ui.sizing_fixed(sty.row_h),
				bg        = row_bg,
				clickable = true,
			}) {
				if st.mode == .Unified {
					bg: ui.Packed_Color = 0
					gutter_bg := sty.gutter_bg
					sign := " "
					sign_col := sty.gutter_text
					switch r.left_kind {
					case .Context, .Empty:
					case .Added:
						bg = sty.add_bg
						gutter_bg = sty.add_gutter
						sign = "+"
						sign_col = sty.add_sign
					case .Removed:
						bg = sty.del_bg
						gutter_bg = sty.del_gutter
						sign = "-"
						sign_col = sty.del_sign
					}
					if ui.row_scope(ctx, ui.Options{
						width  = ui.sizing_fill(1),
						height = ui.sizing_fixed(sty.row_h),
						bg     = bg,
						cross  = .Center,
						clip   = .Local,
					}) {
						if ui.row_scope(ctx, ui.Options{
							width   = ui.sizing_fixed(sty.gutter_w),
							height  = ui.sizing_fixed(sty.row_h),
							bg      = gutter_bg,
							cross   = .Center,
							justify = .End,
							pad     = {0, 0, ui.dp(ctx, 5), 0},
						}) {
							if r.left_line > 0 {
								nb: [16]u8
								ui.label(ctx, fmt.bprintf(nb[:], "%d", r.left_line), ui.Options{text_color = sty.gutter_text, font = sty.font, font_size = sty.font_size, wrap = .None, no_select = true, hit = .Ignore})
							}
						}
						if ui.row_scope(ctx, ui.Options{
							width   = ui.sizing_fixed(sty.gutter_w),
							height  = ui.sizing_fixed(sty.row_h),
							bg      = gutter_bg,
							cross   = .Center,
							justify = .End,
							pad     = {0, 0, ui.dp(ctx, 6), 0},
						}) {
							if r.right_line > 0 {
								nb: [16]u8
								ui.label(ctx, fmt.bprintf(nb[:], "%d", r.right_line), ui.Options{text_color = sty.gutter_text, font = sty.font, font_size = sty.font_size, wrap = .None, no_select = true, hit = .Ignore})
							}
						}
						if ui.row_scope(ctx, ui.Options{
							width   = ui.sizing_fixed(ui.dp(ctx, 18)),
							height  = ui.sizing_fixed(sty.row_h),
							cross   = .Center,
							justify = .Center,
						}) {
							ui.label(ctx, sign, ui.Options{text_color = sign_col, font = sty.font, font_size = sty.font_size, wrap = .None, no_select = true, hit = .Ignore})
						}
						if ui.row_scope(ctx, ui.Options{
							width  = ui.sizing_fill(1),
							height = ui.sizing_fixed(sty.row_h),
							cross  = .Center,
							pad    = {ui.dp(ctx, 4), 0, ui.dp(ctx, 8), 0},
							clip   = .Local,
						}) {
							draw_diff_code_line(ctx, r.left_text, &sty, &local_opts)
						}
					}
				} else {
					draw_diff_pane_cell(ctx, r.left_kind, r.left_line, r.left_text, &sty, &local_opts)
					ui.box(ctx, ui.Options{width = ui.sizing_fixed(ui.dp(ctx, 1)), height = ui.sizing_fixed(sty.row_h), bg = sty.border, hit = .Ignore})
					draw_diff_pane_cell(ctx, r.right_kind, r.right_line, r.right_text, &sty, &local_opts)
				}
			}
		}
		ui.vlist_end(ctx, &st.vlist, &st.scroll)
		ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
		ui.scroll_end(ctx, sopts, &st.scroll, snode)
	}
	return clicked_row
}

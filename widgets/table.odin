package widgets

// Virtualized data table built on ui.scroll_begin + ui.vlist + widgets.sash.
// Features sticky sortable header row, column drag-resize, keyboard
// navigation (Up/Down/Page_Up/Page_Down/Home/End/Enter), hover/selected/
// alternating row styling, and Sem_Role.Table.

import ui "chiib:ui"
import t "chiib:text"

// Table_Column describes one column in a virtualized table.
Table_Column :: struct {
	title:     string,
	width:     ui.Px,
	weight:    f32,
	min_w:     ui.Px,
	align:     ui.Text_Align,
	sortable:  bool,
	resizable: bool,
}

// Table_Sort identifies the active sort column (`col == -1` when unsorted).
Table_Sort :: struct {
	col:  i32,
	desc: bool,
}

// Table_State holds persistent scroll, vlist, resize, sort, and selection
// state for a table. Call table_state_destroy on shutdown.
Table_State :: struct {
	scroll:        ui.Scroll_State,
	vlist:         ui.VList_State,
	col_widths:    [dynamic]ui.Px,
	col_resizable: [dynamic]bool,
	col_aligns:    [dynamic]ui.Text_Align,
	sashes:        [dynamic]Sash_State,
	sash_bases:    [dynamic]ui.Px,
	sort:          Table_Sort,
	selected:      i32,
	anchor:        i32,
	row_count:     i32,
	// Internal per-frame context for table_row_*/table_cell_*/table_end.
	active_key:    u64,
	scroll_opts:   ui.Scroll_Opts,
	scroll_node:   i32,
	active_sty:    Table_Style,
	col_count:     i32,
	page_rows:     i32,
}

// Table_Style configures a table's appearance. Lengths are physical Px.
Table_Style :: struct {
	bg:           ui.Packed_Color,
	header_bg:    ui.Packed_Color,
	header_hover: ui.Packed_Color,
	row_alt_bg:   ui.Packed_Color,
	row_hover_bg: ui.Packed_Color,
	row_sel_bg:   ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	text:         ui.Packed_Color,
	header_text:  ui.Packed_Color,
	accent:       ui.Packed_Color,
	header_h:     ui.Px,
	row_h:        ui.Px,
	cell_pad_x:   ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
	header_size:  ui.Px,
}

// table_style_themed returns a table style derived from `theme`, scaled for `ctx`.
table_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Table_Style {
	c := theme.colors
	return Table_Style{
		bg           = c.surface,
		header_bg    = c.surface_raised,
		header_hover = c.surface_hover,
		row_alt_bg   = with_alpha(c.surface_raised, 90),
		row_hover_bg = c.surface_hover,
		row_sel_bg   = c.surface_selected,
		border       = c.border,
		border_w     = max(ui.dp(ctx, theme.shapes.border_w), 1),
		text         = c.on_surface,
		header_text  = c.on_surface_dim,
		accent       = c.accent,
		header_h     = ui.dp(ctx, 30),
		row_h        = ui.dp(ctx, 28),
		cell_pad_x   = ui.dp(ctx, theme.spacing.m),
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.small),
		header_size  = ui.dp(ctx, theme.text.caption),
	}
}

// table_style_default resolves a table style from active theme/scopes.
table_style_default :: proc(ctx: ^ui.Context) -> Table_Style {
	theme := current_theme_ptr(ctx)
	st := table_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w)
	return st
}

// table_state_init sets `st.sort.col = -1` and `st.selected = -1`.
table_state_init :: proc(st: ^Table_State) {
	st.sort = {col = -1}
	st.selected = -1
	st.anchor = -1
}

// table_state_destroy releases dynamic storage owned by `st`.
table_state_destroy :: proc(st: ^Table_State) {
	ui.vlist_free(&st.vlist)
	delete(st.col_widths)
	delete(st.col_resizable)
	delete(st.col_aligns)
	delete(st.sashes)
	delete(st.sash_bases)
}

// table_begin opens a virtualized table, renders its sticky sortable header
// row with drag-resize sashes, handles keyboard navigation, and returns the
// visible row range `[first, last)`. Close with table_end.
table_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Table_State,
	cols: []Table_Column,
	row_count: i32,
	row_id: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	user: rawptr = nil,
	style: Table_Style = {},
	loc := #caller_location,
) -> (first, last: i32, sort_changed: bool, activated_row: i32) {
	assert(key != 0, "table_begin requires a key")
	assert(st != nil, "table_begin requires state")
	sty := merge_style(style, table_style_default(ctx))
	activated_row = -1
	st.active_key = key
	st.active_sty = sty
	st.col_count = i32(len(cols))
	st.row_count = max(row_count, 0)

	// Ensure column metadata arrays match column count.
	if len(st.col_widths) != len(cols) {
		resize(&st.col_widths, len(cols))
		resize(&st.col_resizable, len(cols))
		resize(&st.col_aligns, len(cols))
		resize(&st.sashes, len(cols))
		resize(&st.sash_bases, len(cols))
		for col, i in cols {
			w := col.width > 0 ? col.width : ui.dp(ctx, 140)
			if col.min_w > 0 && w < col.min_w { w = col.min_w }
			st.col_widths[i] = w
		}
	}
	for col, i in cols {
		st.col_resizable[i] = col.resizable && i < len(cols) - 1
		st.col_aligns[i] = col.align
	}

	// Determine viewport height from previous frame's solved rect.
	vp_h: ui.Px = ui.dp(ctx, 300)
	if pr, ok := ui.last_rect(ctx, ui.key_from(key, "scroll")); ok && pr.h > 0 {
		vp_h = pr.h
	}
	page_rows := max(i32(f32(vp_h) / max(f32(sty.row_h), 1)), 1)
	st.page_rows = page_rows

	// Keyboard navigation when table holds focus.
	focused := !ui.scope_disabled(ctx) && !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == key
	if focused && st.row_count > 0 {
		sel := st.selected
		moved := false
		if ui.key_press(ctx, key, .Down, 0, 0) {
			sel = sel < 0 ? 0 : min(sel + 1, st.row_count - 1)
			moved = true
		} else if ui.key_press(ctx, key, .Up, 0, 0) {
			sel = sel < 0 ? 0 : max(sel - 1, 0)
			moved = true
		} else if ui.key_press(ctx, key, .Page_Down, 0, 0) {
			sel = sel < 0 ? 0 : min(sel + page_rows, st.row_count - 1)
			moved = true
		} else if ui.key_press(ctx, key, .Page_Up, 0, 0) {
			sel = sel < 0 ? 0 : max(sel - page_rows, 0)
			moved = true
		} else if ui.key_press(ctx, key, .Home, 0, 0) {
			sel = 0
			moved = true
		} else if ui.key_press(ctx, key, .End, 0, 0) {
			sel = st.row_count - 1
			moved = true
		}
		if moved {
			st.selected = sel
			st.anchor = sel
			ui.vlist_reveal(&st.vlist, &st.scroll, sel)
		}
		if st.selected >= 0 && ui.key_press(ctx, key, .Enter, 0, 0) {
			activated_row = st.selected
		}
	}

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		clip = .Local,
		focusable = true,
		sem = ui.Sem_Opts{role = .Table, label = "Table"},
	})
	ui.debug_name_static(ctx, "table", loc = loc)

	// Sticky header row.
	ui.row(ctx, ui.Options{
		key = ui.key_from(key, "hdr"),
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.header_h),
		bg = sty.header_bg,
		cross = .Center,
	})
	for col, ci in cols {
		hk := ui.key_from_i(key, "col", u64(ci))
		hsig := ui.signal(ctx, hk)
		if col.sortable && hsig.hovering { ui.cursor_request(ctx, .Hand) }
		if col.sortable && hsig.left_clicked {
			if st.sort.col == i32(ci) {
				st.sort.desc = !st.sort.desc
			} else {
				st.sort.col = i32(ci)
				st.sort.desc = false
			}
			sort_changed = true
		}
		col_w := st.col_widths[ci]
		justify := ui.Justify.Start
		if col.align == .Center { justify = .Center }
		if col.align == .End { justify = .End }
		ui.row(ctx, ui.Options{
			key = hk,
			width = ui.sizing_fixed(col_w),
			height = ui.sizing_fill(1),
			bg = (col.sortable && hsig.hovering) ? sty.header_hover : 0,
			pad = {sty.cell_pad_x, 0, sty.cell_pad_x, 0},
			gap = ui.dp(ctx, 4),
			justify = justify,
			cross = .Center,
			clickable = col.sortable,
			clip = .Local,
		})
		ui.label(ctx, col.title, ui.Options{
			font = sty.font,
			font_size = sty.header_size,
			text_color = (st.sort.col == i32(ci)) ? sty.accent : sty.header_text,
			wrap = .None,
			ellipsize = true,
			no_select = true,
			hit = .Ignore,
		})
		if col.sortable && st.sort.col == i32(ci) {
			ui.label(ctx, st.sort.desc ? "▼" : "▲", ui.Options{
				font = sty.font,
				font_size = sty.header_size,
				text_color = sty.accent,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
			})
		}
		ui.end(ctx)

		if col.resizable && ci < len(cols) - 1 {
			sk := ui.key_from_i(key, "sash", u64(ci))
			sopts := Sash_Opts{
				key = sk,
				vertical = true,
				bar_w = max(sty.border_w, 1),
				grab = ui.dp(ctx, 4),
				bg = sty.border,
				hot_bg = sty.accent,
				length = ui.sizing_fill(1),
			}
			sres := sash(ctx, sopts, &st.sashes[ci])
			if sres.started {
				st.sash_bases[ci] = st.col_widths[ci]
			}
			if sres.changed {
				min_w := col.min_w > 0 ? col.min_w : ui.dp(ctx, 40)
				st.col_widths[ci] = max(min_w, st.sash_bases[ci] + sres.offset)
			}
		}
	}
	ui.end(ctx) // header row

	// Header bottom border.
	ui.box(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.border_w),
		bg = sty.border,
		hit = .Ignore,
	})

	// Virtualized scroll body.
	sopts := ui.Scroll_Opts{
		key = ui.key_from(key, "scroll"),
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes = {.Y},
	}
	st.scroll_opts = sopts
	st.scroll_node = ui.scroll_begin(ctx, sopts, &st.scroll)
	first, last = ui.vlist_begin(ctx, &st.vlist, &st.scroll, vp_h, st.row_count, row_id, gen, sty.row_h, user)
	return first, last, sort_changed, activated_row
}

// table_row_begin opens one virtualized table row inside table_begin..table_end.
// Returns the row's interaction signal and updates selection on left click.
table_row_begin :: proc(ctx: ^ui.Context, st: ^Table_State, row_idx: i32, row_id: u64) -> ui.Signal {
	rk := ui.vlist_row_key(&st.vlist, row_id)
	sig := ui.signal(ctx, rk)
	sty := st.active_sty
	if sig.left_clicked {
		st.selected = row_idx
		st.anchor = row_idx
		ui.set_focus(ctx, st.active_key)
	}
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	selected := st.selected == row_idx
	bg: ui.Packed_Color = 0
	if selected {
		bg = sty.row_sel_bg
	} else if sig.hovering {
		bg = sty.row_hover_bg
	} else if (row_idx & 1) == 1 {
		bg = sty.row_alt_bg
	}
	ui.row(ctx, ui.Options{
		key = rk,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		bg = bg,
		cross = .Center,
		clickable = true,
		sem = ui.Sem_Opts{
			role = .List_Item,
			states = selected ? ui.Sem_State{.Selected} : ui.Sem_State{},
		},
	})
	return sig
}

// table_cell_begin opens one column cell sized and aligned to its header.
table_cell_begin :: proc(ctx: ^ui.Context, st: ^Table_State, col_idx: i32) {
	w := ui.dp(ctx, 140)
	justify := ui.Justify.Start
	if col_idx >= 0 && int(col_idx) < len(st.col_widths) {
		w = st.col_widths[col_idx]
		if int(col_idx) < len(st.col_aligns) {
			if st.col_aligns[col_idx] == .Center { justify = .Center }
			if st.col_aligns[col_idx] == .End { justify = .End }
		}
	}
	sty := st.active_sty
	// Account for the 1 px sash spacer between resizable columns so body
	// cells stay pixel-aligned with header columns.
	if col_idx > 0 && int(col_idx - 1) < len(st.col_resizable) && st.col_resizable[col_idx - 1] {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(max(sty.border_w, 1)),
			height = ui.sizing_fill(1),
			bg = with_alpha(sty.border, 90),
			hit = .Ignore,
		})
	}
	ui.row(ctx, ui.Options{
		width = ui.sizing_fixed(w),
		height = ui.sizing_fill(1),
		pad = {sty.cell_pad_x, 0, sty.cell_pad_x, 0},
		justify = justify,
		cross = .Center,
		clip = .Local,
		hit = .Ignore,
	})
}

// table_cell_end closes a cell opened with table_cell_begin.
table_cell_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// table_row_end closes a row opened with table_row_begin.
table_row_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// table_end closes the virtualized body, scroll panel, and outer table container.
table_end :: proc(ctx: ^ui.Context, st: ^Table_State) {
	ui.vlist_end(ctx, &st.vlist, &st.scroll)
	ui.scrollbar_thumb(ctx, st.scroll_opts, &st.scroll, true)
	ui.scroll_end(ctx, st.scroll_opts, &st.scroll, st.scroll_node)
	ui.end(ctx)
}

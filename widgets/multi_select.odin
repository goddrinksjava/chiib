package widgets

// Collapsible, scrollable multi-selection dropdown (`multi_select`): compact
// trigger pill with one-click quick-clear (`×`) when filtered, floating
// popover with "Show all" reset, optional search filter, and scrollable
// checkbox rows with optional per-option color dots. Zero steady-state heap
// allocations.

import "core:fmt"
import ui "chiib:ui"
import t "chiib:text"

// Multi_Select_Option describes one toggleable item in `multi_select`.
Multi_Select_Option :: struct {
	label: string,
	color: ui.Packed_Color, // 0 = no dot
}

// Multi_Select_Opts configures labels, searchability, and popover bounds.
Multi_Select_Opts :: struct {
	all_label:   string, // shown when 0 items selected (default "All")
	placeholder: string, // search input placeholder (default "Filter…")
	searchable:  bool,   // always show search (auto-enabled when len(options) > 6)
	max_height:  ui.Px,  // scrollable list ceiling (default 180dp)
	popup_width: ui.Px,  // popover width (default 200dp)
}

// Multi_Select_State holds persistent open, scroll, and search state.
Multi_Select_State :: struct {
	open:   bool,
	scroll: ui.Scroll_State,
	search: Text_Input_State,
}

multi_select_state_destroy :: proc(st: ^Multi_Select_State) {
	if st == nil { return }
	delete(st.search.text)
	st^ = {}
}

@(private = "file")
ms_contains :: proc(selected: []string, label: string) -> bool {
	for s in selected {
		if s == label { return true }
	}
	return false
}

@(private = "file")
ms_toggle :: proc(selected: ^[dynamic]string, label: string) {
	for s, i in selected {
		if s == label {
			ordered_remove(selected, i)
			return
		}
	}
	append(selected, label)
}

@(private = "file")
MS_Chevron_Draw :: struct {
	open:  bool,
	color: ui.Packed_Color,
}

@(private = "file")
ms_chevron_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^MS_Chevron_Draw)user
	s := min(vp.w, vp.h)
	if s <= 2 { return }
	ox := (vp.w - s) * 0.5
	oy := (vp.h - s) * 0.5
	col := ui.linear(d.color)
	sw := max(f32(s) * 0.14, 1.1)
	if d.open {
		pts := [3]ui.Vec2{{ox + s * 0.22, oy + s * 0.64}, {ox + s * 0.50, oy + s * 0.34}, {ox + s * 0.78, oy + s * 0.64}}
		ui.dl_polyline(dl, pts[:], col, sw, .Round, .Round, false)
	} else {
		pts := [3]ui.Vec2{{ox + s * 0.22, oy + s * 0.36}, {ox + s * 0.50, oy + s * 0.66}, {ox + s * 0.78, oy + s * 0.36}}
		ui.dl_polyline(dl, pts[:], col, sw, .Round, .Round, false)
	}
}

@(private = "file")
MS_Check_Draw :: struct {
	checked: bool,
	accent:  ui.Packed_Color,
	border:  ui.Packed_Color,
	fg:      ui.Packed_Color,
}

@(private = "file")
ms_check_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^MS_Check_Draw)user
	s := min(vp.w, vp.h)
	if s <= 2 { return }
	ox := (vp.w - s) * 0.5
	oy := (vp.h - s) * 0.5
	rc := ui.Rect{ox, oy, s, s}
	if d.checked {
		ui.dl_rect(dl, rc, ui.linear(d.accent), {2.5, 2.5, 2.5, 2.5})
		pts := [3]ui.Vec2{
			{ox + s * 0.22, oy + s * 0.52},
			{ox + s * 0.44, oy + s * 0.74},
			{ox + s * 0.78, oy + s * 0.28},
		}
		ui.dl_polyline(dl, pts[:], ui.linear(d.fg), max(f32(s) * 0.16, 1.3), .Round, .Round, false)
	} else {
		ui.dl_rect_stroke(dl, rc, ui.linear(d.border), 1.1, {2.5, 2.5, 2.5, 2.5})
	}
}

@(private = "file")
ms_point_in_rect :: proc(p: ui.Vec2, rc: ui.Rect) -> bool {
	return p.x >= rc.x && p.y >= rc.y && p.x < rc.x + rc.w && p.y < rc.y + rc.h
}

// multi_select declares a collapsible, scrollable multi-selection dropdown.
// An empty `selected^` slice represents "show all". Returns true when
// `selected^` was modified this frame.
multi_select :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Multi_Select_State,
	options: []Multi_Select_Option,
	selected: ^[dynamic]string,
	opts: Multi_Select_Opts = {},
	loc := #caller_location,
) -> (changed: bool) {
	assert(key != 0, "multi_select requires a key")
	assert(st != nil, "multi_select requires state")
	assert(selected != nil, "multi_select requires selected slice pointer")

	theme := current_theme_ptr(ctx)
	al := ui.frame_allocator(ctx)
	all_lbl := len(opts.all_label) > 0 ? opts.all_label : "All"
	n_sel := len(selected^)
	has_filter := n_sel > 0

	// Resolve trigger label & optional dot color when exactly 1 option selected.
	trig_lbl := all_lbl
	trig_dot: ui.Packed_Color = 0
	if n_sel == 1 {
		trig_lbl = selected^[0]
		for opt in options {
			if opt.label == trig_lbl {
				trig_dot = opt.color
				break
			}
		}
	} else if n_sel > 1 {
		trig_lbl = fmt.aprintf("%s +%d", selected^[0], n_sel - 1, allocator = al)
	}

	trig_key := key
	clr_key := ui.key_from(key, "clr")
	pop_key := ui.key_from(key, "pop")

	sig := ui.signal(ctx, trig_key)
	clr_sig := has_filter ? ui.signal(ctx, clr_key) : ui.Signal{}
	if sig.hovering || clr_sig.hovering { ui.cursor_request(ctx, .Hand) }

	if has_filter && clr_sig.left_clicked {
		clear(selected)
		changed = true
		n_sel = 0
		has_filter = false
	} else if sig.left_clicked || sig.activated {
		st.open = !st.open
		if !st.open { clear(&st.search.text) }
	}

	// Close on Escape or outside click.
	if st.open {
		for ev in ctx.events {
			if ev.kind == .Key && ev.code == .Escape && !ev.repeat {
				st.open = false
				clear(&st.search.text)
				break
			}
		}
		if st.open && ctx.press_this_frame && ui.press_outside(ctx, pop_key) {
			if tr, ok := ui.last_rect(ctx, trig_key); !ok || !ms_point_in_rect(ctx.mouse, tr) {
				st.open = false
				clear(&st.search.text)
			}
		}
	}

	// Derive styling from combo_style_themed so multi_select matches standard comboboxes.
	csty := combo_style_themed(ctx, theme)

	// Trigger field (matches combo/text_input chrome).
	bg := has_filter ? with_alpha(theme.colors.accent, 26) : (st.open || sig.hovering ? theme.colors.surface_hover : theme.colors.field)
	bdr := st.open ? theme.colors.accent : (has_filter ? with_alpha(theme.colors.accent, 150) : (sig.hovering ? theme.colors.border_raised : theme.colors.border))
	fg := (has_filter || st.open || sig.hovering) ? theme.colors.on_surface : theme.colors.on_surface_dim

	if ui.row_scope(ctx, ui.Options{
		key       = trig_key,
		width     = ui.sizing_fit(),
		height    = ui.sizing_fixed(ui.dp(ctx, 22)),
		pad       = ui.dp_inset(ctx, 7, 0, 5, 0),
		gap       = ui.dp(ctx, 5),
		bg        = bg,
		border    = bdr,
		border_w  = max(csty.body_border_w, 1),
		radius    = ui.dp(ctx, theme.shapes.radius_s),
		clickable = true,
		focusable = true,
		cross     = .Center,
		sem       = ui.Sem_Opts{role = .Button, label = trig_lbl, states = st.open ? {.Expanded} : {}},
	}, loc) {
		ui.debug_name_static(ctx, "multi_select", loc = loc)
		if trig_dot != 0 {
			_ = ui.box(ctx, ui.Options{
				width  = ui.sizing_fixed(ui.dp(ctx, 5.5)),
				height = ui.sizing_fixed(ui.dp(ctx, 5.5)),
				bg     = trig_dot,
				radius = ui.dp(ctx, 3),
				hit    = .Ignore,
			})
		}
		_ = ui.label(ctx, trig_lbl, ui.Options{
			font       = theme.fonts.body,
			font_size  = ui.dp(ctx, 10),
			text_color = fg,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
		if has_filter {
			if ui.row_scope(ctx, ui.Options{
				key       = clr_key,
				width     = ui.sizing_fixed(ui.dp(ctx, 14)),
				height    = ui.sizing_fixed(ui.dp(ctx, 14)),
				bg        = clr_sig.hovering ? with_alpha(theme.colors.on_surface, 32) : 0,
				radius    = ui.dp(ctx, 3),
				clickable = true,
				hit       = .Stop,
				justify   = .Center,
				cross     = .Center,
			}) {
				_ = ui.label(ctx, "×", ui.Options{
					font       = theme.fonts.body,
					font_size  = ui.dp(ctx, 11),
					text_color = clr_sig.hovering ? theme.colors.on_surface : theme.colors.on_surface_dim,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
			}
		}
		chd := new(MS_Chevron_Draw, al)
		chd.open = st.open
		chd.color = fg
		_ = ui.custom_draw(ctx, ui.Options{
			width  = ui.sizing_fixed(ui.dp(ctx, 10)),
			height = ui.sizing_fixed(ui.dp(ctx, 10)),
			hit    = .Ignore,
		}, ms_chevron_draw, chd)
	}

	if !st.open { return changed }

	// Floating collapsible, scrollable option popover styled like wdg.combo.
	pop_w := opts.popup_width > 0 ? opts.popup_width : max(csty.min_width, ui.dp(ctx, 204))
	max_h := opts.max_height > 0 ? opts.max_height : ui.dp(ctx, 196)
	row_h := csty.row_h
	show_search := opts.searchable || len(options) > 6
	q := string(st.search.text[:])

	// Count matching options to size the scroll region tightly.
	match_cnt := 0
	for opt in options {
		if len(q) == 0 || contains_fold_ascii(opt.label, q) {
			match_cnt += 1
		}
	}
	list_h := min(ui.Px(f32(max(match_cnt, 1)) * f32(row_h) + f32(ui.dp(ctx, 4))), max_h)

	ui.column(ctx, ui.Options{
		key         = pop_key,
		width       = ui.sizing_fixed(pop_w),
		height      = ui.sizing_fit(),
		bg          = csty.body_bg,
		border      = csty.body_border,
		border_w    = max(csty.body_border_w, 1),
		radius      = csty.body_radius,
		shadow      = csty.shadow,
		shadow_blur = csty.shadow_blur,
		shadow_dy   = csty.shadow_dy,
		pad         = {csty.pad, csty.pad, csty.pad, csty.pad},
		gap         = ui.dp(ctx, 4),
		clickable   = true,
		hit         = .Stop,
		layer       = .Popover,
		float       = ui.Float_Spec{anchor = trig_key, at = .Below, dy = csty.offset, keep_inside = true},
	})

	// Top header: "Show all" one-click reset.
	all_k := ui.key_from(pop_key, "all")
	all_sig := ui.signal(ctx, all_k)
	if all_sig.hovering { ui.cursor_request(ctx, .Hand) }
	if all_sig.left_clicked && has_filter {
		clear(selected)
		changed = true
		has_filter = false
		n_sel = 0
	}
	if ui.row_scope(ctx, ui.Options{
		key       = all_k,
		width     = ui.sizing_fill(1),
		height    = ui.sizing_fixed(row_h),
		pad       = {csty.row_pad_x, 0, csty.row_pad_x, 0},
		gap       = ui.dp(ctx, 6),
		bg        = !has_filter ? csty.chosen_fill : (all_sig.hovering ? csty.hover_fill : 0),
		radius    = csty.row_radius,
		clickable = true,
		cross     = .Center,
	}) {
		_ = ui.label(ctx, has_filter ? "Show all (clear filter)" : all_lbl, ui.Options{
			width      = ui.sizing_fill(1),
			font       = csty.row_font,
			font_size  = csty.row_size,
			text_color = !has_filter ? theme.colors.accent : csty.row_text,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
		_ = ui.label(ctx, fmt.aprintf("%d", len(options), allocator = al), ui.Options{
			font       = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
			font_size  = ui.dp(ctx, 10),
			text_color = csty.detail_text,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
	}

	if show_search {
		ti_opts := text_input_default()
		ti_opts.placeholder = len(opts.placeholder) > 0 ? opts.placeholder : "Filter…"
		_ = text_input(ctx, ui.key_from(pop_key, "srch"), ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 24)),
		}, ti_opts, &st.search)
	}

	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(1),
		bg     = with_alpha(csty.body_border, 130),
		hit    = .Ignore,
	})

	// Scrollable checkbox option list.
	sopts := ui.Scroll_Opts{
		key    = ui.key_from(pop_key, "scr"),
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(list_h),
		axes   = {.Y},
	}
	pnl := ui.scroll_begin(ctx, sopts, &st.scroll)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 1)}) {
		if match_cnt == 0 {
			_ = ui.label(ctx, "No matching items", ui.Options{
				font       = csty.row_font,
				font_size  = csty.row_size,
				text_color = csty.detail_text,
				pad        = {csty.row_pad_x, ui.dp(ctx, 4), csty.row_pad_x, ui.dp(ctx, 4)},
				wrap       = .None,
				no_select  = true,
			})
		} else {
			for opt, idx in options {
				if len(q) > 0 && !contains_fold_ascii(opt.label, q) { continue }
				rk := ui.key_from_i(pop_key, "opt", u64(idx))
				rsig := ui.signal(ctx, rk)
				if rsig.hovering { ui.cursor_request(ctx, .Hand) }
				is_chk := ms_contains(selected^[:], opt.label)
				if rsig.left_clicked {
					ms_toggle(selected, opt.label)
					is_chk = !is_chk
					changed = true
				}
				rbg := is_chk ? csty.chosen_fill : (rsig.hovering ? csty.hover_fill : 0)
				if ui.row_scope(ctx, ui.Options{
					key       = rk,
					width     = ui.sizing_fill(1),
					height    = ui.sizing_fixed(row_h),
					pad       = {csty.row_pad_x, 0, csty.row_pad_x, 0},
					gap       = ui.dp(ctx, 8),
					bg        = rbg,
					radius    = csty.row_radius,
					clickable = true,
					cross     = .Center,
				}) {
					ckd := new(MS_Check_Draw, al)
					ckd.checked = is_chk
					ckd.accent = theme.colors.accent
					ckd.border = theme.colors.border_raised
					ckd.fg = theme.colors.on_accent
					_ = ui.custom_draw(ctx, ui.Options{
						width  = ui.sizing_fixed(ui.dp(ctx, 13)),
						height = ui.sizing_fixed(ui.dp(ctx, 13)),
						hit    = .Ignore,
					}, ms_check_draw, ckd)

					if opt.color != 0 {
						_ = ui.box(ctx, ui.Options{
							width  = ui.sizing_fixed(ui.dp(ctx, 6)),
							height = ui.sizing_fixed(ui.dp(ctx, 6)),
							bg     = opt.color,
							radius = ui.dp(ctx, 3),
							hit    = .Ignore,
						})
					}

					_ = ui.label(ctx, opt.label, ui.Options{
						width      = ui.sizing_fill(1),
						font       = csty.row_font,
						font_size  = csty.row_size,
						text_color = is_chk ? csty.row_text : theme.colors.on_surface_dim,
						wrap       = .None,
						ellipsize  = true,
						max_lines  = 1,
						no_select  = true,
						hit        = .Ignore,
					})
				}
			}
		}
	}
	ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
	ui.scroll_end(ctx, sopts, &st.scroll, pnl)

	ui.end(ctx)
	return changed
}

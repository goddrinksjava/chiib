package inspect

// State dump tree and inspector settings panel.

import "core:fmt"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import t "chiib:text"
import wdg "chiib:widgets"

// state_dump_pane renders the hierarchical State_Snapshot with widgets.tree,
// inline summaries, inline RGBA color swatches, and k vs k-1 diff badges.
state_dump_pane :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, snap: ^State_Snapshot, diff: []State_Diff_Kind, hint := "") {
	if snap == nil || len(snap.nodes) == 0 {
		msg := len(hint) > 0 ? hint : "No app state registered. Call inspect.inspect_state_register(&ctrl, \"app\", &state)."
		wdg.text(ctx, msg, .Caption)
		return
	}
	al := ui.frame_allocator(ctx)
	n_sn := len(snap.nodes)
	collapsed := make([]bool, n_sn, al)
	for id in ctrl.state_expanded {
		if id >= 0 && int(id) < n_sn { collapsed[id] = true }
	}
	hidden_anc := make([]bool, n_sn, al)
	depths := make([]i32, n_sn, al)
	for i in 0 ..< n_sn {
		p := snap.nodes[i].parent
		if p >= 0 && int(p) < i {
			depths[i] = depths[p] + 1
			hidden_anc[i] = hidden_anc[p] || collapsed[p]
		}
	}
	views := make([dynamic]wdg.Tree_Node_View, 0, n_sn, al)
	for i in 0 ..< n_sn {
		if hidden_anc[i] { continue }
		sn := &snap.nodes[i]
		depth := depths[i]

		kstr := state_node_key(snap, sn)
		vstr := state_node_val(snap, sn)
		lbl := len(vstr) > 0 ? fmt.aprintf("%s: %s", kstr, vstr, allocator = al) : kstr
		badge := ""
		if i < len(diff) {
			switch diff[i] {
			case .Unchanged:
			case .Added:         badge = "+"
			case .Changed:       badge = "Δ"
			case .Child_Changed: badge = "•"
			}
		}
		if .Virtual in sn.flags && len(badge) == 0 { badge = "fn" }

		has_kids := sn.kind == .Group || sn.kind == .Table
		is_exp := !id_set_contains(ctrl.state_expanded[:], i32(i))
		lead_proc: wdg.Tree_Leading_Proc = nil
		lead_user: rawptr = nil
		if sn.kind == .Color {
			lead_proc = state_color_leading
			lead_user = sn
		} else if has_kids {
			lead_proc = tree_chevron_leading
		}
		append(&views, wdg.Tree_Node_View{
			id           = u64(i) + 1,
			depth        = depth,
			label        = lbl,
			badge        = badge,
			has_children = has_kids,
			expanded     = is_exp,
			leading      = lead_proc,
			leading_user = lead_user,
		})
	}
	out := wdg.tree(ctx, ui.key_from(key, "st_tree"), &ctrl.state_tree_st, views[:])
	if out.toggled_id > 0 {
		idx := i32(out.toggled_id - 1)
		if idx >= 0 && int(idx) < len(snap.nodes) {
			id_set_toggle(&ctrl.state_expanded, idx)
		}
	}
}

// --- Dedicated Settings panel -----------------------------------------------

@(private = "file")
settings_nav_item :: proc(ctx: ^ui.Context, key: u64, label: string, selected: bool, full_width := false) -> bool {
	theme := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	bg := selected ? wdg.with_alpha(theme.colors.accent, 34) : (sig.hovering ? wdg.with_alpha(theme.colors.on_surface, 16) : 0)
	bdr := selected ? wdg.with_alpha(theme.colors.accent, 140) : 0
	fg := selected ? theme.colors.accent : (sig.hovering ? theme.colors.on_surface : theme.colors.on_surface_dim)
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = full_width ? ui.sizing_fill(1) : ui.sizing_fit(),
		height    = ui.sizing_fixed(ui.dp(ctx, 24)),
		pad       = ui.dp_inset(ctx, 8, 0, 8, 0),
		bg        = bg,
		border    = bdr,
		border_w  = bdr != 0 ? 1 : 0,
		radius    = ui.dp(ctx, 4),
		clickable = true,
		cross     = .Center,
	}) {
		_ = ui.label(ctx, label, ui.Options{
			font       = theme.fonts.body,
			font_size  = ui.dp(ctx, 11),
			text_color = fg,
			wrap       = .None,
			ellipsize  = full_width,
			max_lines  = 1,
			no_select  = true,
			hit        = .Ignore,
		})
	}
	return sig.left_clicked || sig.activated
}

@(private = "file")
settings_section_header :: proc(ctx: ^ui.Context, title: string, desc: string = "") {
	theme := wdg.current_theme(ctx)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}) {
		_ = ui.label(ctx, title, ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 10),
			text_color = theme.colors.on_surface_faint,
			wrap       = .None,
			no_select  = true,
		})
		if len(desc) > 0 {
			_ = ui.label(ctx, desc, ui.Options{
				width      = ui.sizing_fill(1),
				font       = theme.fonts.body,
				font_size  = ui.dp(ctx, 10),
				text_color = theme.colors.on_surface_faint,
				wrap       = .Word,
				no_select  = true,
			})
		}
	}
}

@(private = "package")
inspector_settings_panel :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, panel_w: ui.Px, mode: Panel_Mode = .Overlay, actions: Panel_Actions = {}) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	pos := ctrl.panel_cfg.position
	cur_mb := ctrl.capture.cfg.max_bytes / (1024 * 1024)
	cur_win := ctrl.capture.cfg.window_ms

	// Collect extensions that contribute a settings section.
	ext_indices := make([dynamic]int, 0, len(ctrl.extensions), al)
	for &ext, i in ctrl.extensions {
		if ext.draw_settings != nil {
			append(&ext_indices, i)
		}
	}
	max_sec := i32(2 + len(ext_indices))
	if ctrl.settings_section < 0 || ctrl.settings_section > max_sec {
		ctrl.settings_section = 0
	}

	// Header strip: title + Done button.
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
		wdg.text(ctx, "Settings", .Body)
		wdg.text(ctx, "Inspector & extension preferences", .Caption)
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
		if seg_pill(ctx, ui.key_from(key, "done"), "Done", false) {
			ctrl.settings_open = false
		}
	}

	render_sections :: proc(
		ctrl: ^Controller, ctx: ^ui.Context, key: u64, al: mem.Allocator,
		theme: ^wdg.Theme, pos: Inspector_Position, cur_mb: int, cur_win: i64,
		ext_indices: []int, mode: Panel_Mode, actions: Panel_Actions,
	) {
		sec := ctrl.settings_section
		sopts := ui.Scroll_Opts{
			key    = ui.key_from(key, "scr"),
			width  = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			axes   = {.Y},
		}
		sp := ui.scroll_begin(ctx, sopts, &ctrl.settings_scroll)
		if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 10)}) {
			// Section 1: General & Layout
			if sec == 0 || sec == 1 {
				if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
					settings_section_header(ctx, "GENERAL")
					if ui.column_scope(ctx, ui.Options{
						width    = ui.sizing_fill(1),
						height   = ui.sizing_fit(),
						bg       = theme.colors.surface,
						border   = theme.colors.border,
						border_w = 1,
						radius   = ui.dp(ctx, 6),
						pad      = ui.dp_inset(ctx, 10, 8, 10, 8),
						gap      = ui.dp(ctx, 8),
					}) {
						// Dock position (overlay only)
						if mode == .Overlay {
							if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
								wdg.settings_row_label(ctx, "Dock position", "Window edge where the inspector attaches")
								if ui.row_scope(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center}) {
									if icon_button(ctx, ui.key_from(key, "d_l"), .Dock_Left, "Dock Left", pos == .Left, 0, false, 24, ctrl) {
										ctrl.panel_cfg.position = .Left
									}
									if icon_button(ctx, ui.key_from(key, "d_b"), .Dock_Bottom, "Dock Bottom", pos == .Bottom, 0, false, 24, ctrl) {
										ctrl.panel_cfg.position = .Bottom
									}
									if icon_button(ctx, ui.key_from(key, "d_r"), .Dock_Right, "Dock Right", pos == .Right, 0, false, 24, ctrl) {
										ctrl.panel_cfg.position = .Right
									}
								}
							}
							panel_divider(ctx)
						}
						// Pick anonymous layout boxes
						if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
							wdg.settings_row_label(ctx, "Pick layout boxes", "Include anonymous row/column containers while picking")
							if seg_pill(ctx, ui.key_from(key, "lay"), ctrl.include_layout ? "ON" : "OFF", ctrl.include_layout) {
								ctrl.include_layout = !ctrl.include_layout
							}
						}
						if mode == .Overlay {
							panel_divider(ctx)
							// Panel collapse
							if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
								wdg.settings_row_label(ctx, "Compact header", "Collapse the inspector body down to the top bar")
								if seg_pill(ctx, ui.key_from(key, "col"), ctrl.collapsed ? "Expand" : "Collapse", ctrl.collapsed) {
									ctrl.collapsed = !ctrl.collapsed
									ctrl.settings_open = false
								}
							}
						}
					}
				}
			}

			// Section 2: Frame Capture
			if sec == 0 || sec == 2 {
				if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
					settings_section_header(ctx, "FRAME CAPTURE")
					if ui.column_scope(ctx, ui.Options{
						width    = ui.sizing_fill(1),
						height   = ui.sizing_fit(),
						bg       = theme.colors.surface,
						border   = theme.colors.border,
						border_w = 1,
						radius   = ui.dp(ctx, 6),
						pad      = ui.dp_inset(ctx, 10, 8, 10, 8),
						gap      = ui.dp(ctx, 8),
					}) {
						if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
							wdg.settings_row_label(ctx, "Ring memory budget", "Max compressed frame history buffer")
							mb_sel: i32 = cur_mb == 16 ? 0 : (cur_mb == 64 ? 2 : 1)
							mb_items := [3]wdg.Segmented_Item{{label = "16M"}, {label = "32M"}, {label = "64M"}}
							if wdg.segmented_control(ctx, ui.key_from(key, "ring_mb"), mb_items[:], &mb_sel) {
								mbs := [3]int{16, 32, 64}
								panel_action_capture_reconfigure(ctrl, mbs[clamp(int(mb_sel), 0, 2)] * 1024 * 1024, cur_win, actions)
							}
						}
						panel_divider(ctx)
						if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
							wdg.settings_row_label(ctx, "Time window", "Rolling capture retention span")
							win_sel: i32 = cur_win == 15_000 ? 0 : (cur_win < 0 ? 2 : 1)
							win_items := [3]wdg.Segmented_Item{{label = "15s"}, {label = "30s"}, {label = "∞"}}
							if wdg.segmented_control(ctx, ui.key_from(key, "win_seg"), win_items[:], &win_sel) {
								wins := [3]i64{15_000, 30_000, -1}
								panel_action_capture_reconfigure(ctrl, len(ctrl.capture.ring.buf), wins[clamp(int(win_sel), 0, 2)], actions)
							}
						}
					}
				}
			}

			// Section 3+: Extension settings sections
			for idx, ei in ext_indices {
				sec_id := i32(3 + ei)
				if sec != 0 && sec != sec_id { continue }
				ext := &ctrl.extensions[idx]
				title := len(ext.name) > 0 ? strings.to_upper(ext.name, al) : "EXTENSION"
				if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
					settings_section_header(ctx, title)
					if ui.column_scope(ctx, ui.Options{
						width    = ui.sizing_fill(1),
						height   = ui.sizing_fit(),
						bg       = theme.colors.surface,
						border   = theme.colors.border,
						border_w = 1,
						radius   = ui.dp(ctx, 6),
						pad      = ui.dp_inset(ctx, 10, 8, 10, 8),
						gap      = ui.dp(ctx, 8),
					}) {
						ext.draw_settings(ctx, ui.key_from_i(key, "ext_cfg", ext.id), ext.user)
					}
				}
			}
		}
		ui.scrollbar_thumb(ctx, sopts, &ctrl.settings_scroll, true)
		ui.scroll_end(ctx, sopts, &ctrl.settings_scroll, sp)
	}

	render_nav := proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, ext_indices: []int, full_w: bool) {
		if settings_nav_item(ctx, ui.key_from(key, "n_all"), "All", ctrl.settings_section == 0, full_w) { ctrl.settings_section = 0 }
		if settings_nav_item(ctx, ui.key_from(key, "n_gen"), "General", ctrl.settings_section == 1, full_w) { ctrl.settings_section = 1 }
		if settings_nav_item(ctx, ui.key_from(key, "n_cap"), "Capture", ctrl.settings_section == 2, full_w) { ctrl.settings_section = 2 }
		for idx, ei in ext_indices {
			ext := &ctrl.extensions[idx]
			lbl := len(ext.name) > 0 ? ext.name : "Extension"
			if settings_nav_item(ctx, ui.key_from_i(key, "n_ext", ext.id), lbl, ctrl.settings_section == i32(3 + ei), full_w) {
				ctrl.settings_section = i32(3 + ei)
			}
		}
	}

	wide := panel_w >= ui.dp(ctx, 500)
	if wide {
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = ui.dp(ctx, 10)}) {
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fixed(ui.dp(ctx, 114)), height = ui.sizing_fill(1), gap = ui.dp(ctx, 2)}) {
				render_nav(ctrl, ctx, key, ext_indices[:], true)
			}
			_ = ui.box(ctx, ui.Options{width = ui.sizing_fixed(1), height = ui.sizing_fill(1), bg = wdg.with_alpha(theme.colors.border_raised, 140), hit = .Ignore})
			render_sections(ctrl, ctx, key, al, &theme, pos, cur_mb, cur_win, ext_indices[:], mode, actions)
		}
	} else {
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center, clip = .Local}) {
			render_nav(ctrl, ctx, key, ext_indices[:], false)
		}
		render_sections(ctrl, ctx, key, al, &theme, pos, cur_mb, cur_win, ext_indices[:], mode, actions)
	}
}


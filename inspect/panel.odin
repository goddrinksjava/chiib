package inspect

// Inspector overlay UI: single-row chrome, dedicated settings panel,
// strictly-interior mouse resize handle, box-model highlight painter,
// recorded-input overlay, dedicated live vector thumbnail preview, and
// composable tab panels.

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import wdg "chiib:widgets"
import ico "chiib:icons"

// --- Helpers ----------------------------------------------------------------

@(private = "file")
point_in_rect :: proc(p: ui.Vec2, rc: ui.Rect) -> bool {
	return p.x >= rc.x && p.y >= rc.y && p.x < rc.x + rc.w && p.y < rc.y + rc.h
}

@(private = "package")
id_set_contains :: proc(set: []i32, v: i32) -> bool {
	for x in set {
		if x == v { return true }
	}
	return false
}

@(private = "package")
id_set_toggle :: proc(set: ^[dynamic]i32, v: i32) {
	for x, i in set {
		if x == v {
			ordered_remove(set, i)
			return
		}
	}
	append(set, v)
}

@(private = "file")
Resize_Handle_Draw :: struct {
	pos:      Inspector_Position,
	hovered:  bool,
	dragging: bool,
	accent:   ui.Packed_Color,
}

@(private = "file")
resize_handle_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Resize_Handle_Draw)user
	if !d.hovered && !d.dragging { return }
	alpha := d.dragging ? f32(0.95) : f32(0.55)
	col := r.with_alpha(ui.linear(d.accent), alpha)
	switch d.pos {
	case .Right:
		ui.dl_rect(dl, {0, 0, 2, vp.h}, col, {})
		gh := min(vp.h * 0.25, ui.Px(36))
		ui.dl_rect(dl, {2, (vp.h - gh) * 0.5, 2, gh}, col, {1, 1, 1, 1})
	case .Left:
		ui.dl_rect(dl, {max(vp.w - 2, 0), 0, 2, vp.h}, col, {})
		gh := min(vp.h * 0.25, ui.Px(36))
		ui.dl_rect(dl, {max(vp.w - 4, 0), (vp.h - gh) * 0.5, 2, gh}, col, {1, 1, 1, 1})
	case .Bottom:
		ui.dl_rect(dl, {0, 0, vp.w, 2}, col, {})
		gw := min(vp.w * 0.25, ui.Px(36))
		ui.dl_rect(dl, {(vp.w - gw) * 0.5, 2, gw, 2}, col, {1, 1, 1, 1})
	}
}

@(private = "package")
panel_divider :: proc(ctx: ^ui.Context) {
	theme := wdg.current_theme(ctx)
	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(1),
		bg     = wdg.with_alpha(theme.colors.border_raised, 140),
		hit    = .Ignore,
	})
}

@(private = "package")
v_divider :: proc(ctx: ^ui.Context, h_dp: f32 = 16) {
	theme := wdg.current_theme(ctx)
	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fixed(1),
		height = ui.sizing_fixed(ui.dp(ctx, h_dp)),
		bg     = wdg.with_alpha(theme.colors.border_raised, 150),
		hit    = .Ignore,
	})
}

@(private = "package")
prop_row :: proc(ctx: ^ui.Context, label, value: string, key: u64 = 0) {
	wdg.kv_row(ctx, key, label, value, wdg.KV_Row_Opts{
		key_width  = ui.dp(ctx, 88),
		font_size  = ui.dp(ctx, 11),
		divider    = false,
		mono_key   = false,
		mono_value = true,
		selectable = key != 0,
	})
}

@(private = "package")
status_chip :: proc(ctx: ^ui.Context, label: string, color: ui.Packed_Color, active := true) {
	theme := wdg.current_theme(ctx)
	bg := active ? wdg.with_alpha(color, 34) : wdg.with_alpha(theme.colors.on_surface, 12)
	bdr := active ? wdg.with_alpha(color, 125) : wdg.with_alpha(theme.colors.border, 110)
	fg := active ? color : theme.colors.on_surface_faint
	if ui.row_scope(ctx, ui.Options{
		width    = ui.sizing_fit(),
		height   = ui.sizing_fit(),
		pad      = ui.dp_inset(ctx, 6, 2, 6, 2),
		bg       = bg,
		border   = bdr,
		border_w = 1,
		radius   = ui.dp(ctx, 4),
		cross    = .Center,
	}) {
		_ = ui.label(ctx, label, ui.Options{
			font       = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
			font_size  = ui.dp(ctx, 10),
			text_color = fg,
			wrap       = .None,
			no_select  = true,
		})
	}
}

@(private = "package")
seg_pill :: proc(ctx: ^ui.Context, key: u64, label: string, selected: bool) -> bool {
	theme := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	bg := selected ? wdg.with_alpha(theme.colors.accent, 44) : (sig.hovering ? wdg.with_alpha(theme.colors.on_surface, 20) : 0)
	bdr := selected ? wdg.with_alpha(theme.colors.accent, 160) : theme.colors.border
	fg := selected ? theme.colors.accent : (sig.hovering ? theme.colors.on_surface : theme.colors.on_surface_dim)
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fit(),
		height    = ui.sizing_fit(),
		pad       = ui.dp_inset(ctx, 7, 3, 7, 3),
		bg        = bg,
		border    = bdr,
		border_w  = 1,
		radius    = ui.dp(ctx, 4),
		clickable = true,
		cross     = .Center,
	}) {
		_ = ui.label(ctx, label, ui.Options{
			font       = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
			font_size  = ui.dp(ctx, 10),
			text_color = fg,
			wrap       = .None,
			no_select  = true,
		})
	}
	return sig.left_clicked || sig.activated
}

// --- Tree leading chevron & inline color swatch -----------------------------

@(private = "file")
Chevron_Draw_Data :: struct {
	open_k: f32,
	color:  ui.Packed_Color,
}

@(private = "file")
chevron_draw_proc :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Chevron_Draw_Data)user
	s := min(vp.w, vp.h)
	if s <= 2 { return }
	ox := (vp.w - s) * 0.5
	oy := (vp.h - s) * 0.5
	col := ui.linear(d.color)
	sw := max(f32(s) * 0.14, 1.2)
	if d.open_k > 0.5 {
		pts := [3]ui.Vec2{
			{ox + s * 0.22, oy + s * 0.34},
			{ox + s * 0.50, oy + s * 0.66},
			{ox + s * 0.78, oy + s * 0.34},
		}
		ui.dl_polyline(dl, pts[:], col, sw, .Round, .Round, false)
	} else {
		pts := [3]ui.Vec2{
			{ox + s * 0.34, oy + s * 0.22},
			{ox + s * 0.66, oy + s * 0.50},
			{ox + s * 0.34, oy + s * 0.78},
		}
		ui.dl_polyline(dl, pts[:], col, sw, .Round, .Round, false)
	}
}

@(private = "package")
tree_chevron_leading :: proc(ctx: ^ui.Context, open_k: f32, expanded: bool, selected: bool, user: rawptr) {
	_ = expanded; _ = user
	theme := wdg.current_theme(ctx)
	al := ui.frame_allocator(ctx)
	d := new(Chevron_Draw_Data, al)
	d.open_k = open_k
	d.color = selected ? theme.colors.on_surface : theme.colors.on_surface_dim
	sz := ui.dp(ctx, 13)
	_ = ui.custom_draw(ctx, ui.Options{
		width  = ui.sizing_fixed(sz),
		height = ui.sizing_fixed(sz),
		hit    = .Ignore,
	}, chevron_draw_proc, d)
}

@(private = "file")
Swatch_Draw_Data :: struct {
	rgba:   [4]f32,
	border: ui.Packed_Color,
}

@(private = "file")
swatch_draw_proc :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Swatch_Draw_Data)user
	sz := min(vp.w, vp.h) - 2
	if sz <= 2 { return }
	ox := (vp.w - sz) * 0.5
	oy := (vp.h - sz) * 0.5
	rc := ui.Rect{ox, oy, sz, sz}
	half := sz * 0.5
	ui.dl_rect(dl, {ox, oy, half, half}, ui.linear(ui.pack_srgb8(180, 180, 180, 255)), {})
	ui.dl_rect(dl, {ox + half, oy + half, half, half}, ui.linear(ui.pack_srgb8(180, 180, 180, 255)), {})
	ui.dl_rect(dl, {ox + half, oy, half, half}, ui.linear(ui.pack_srgb8(100, 100, 100, 255)), {})
	ui.dl_rect(dl, {ox, oy + half, half, half}, ui.linear(ui.pack_srgb8(100, 100, 100, 255)), {})
	fill := r.Color{d.rgba[0], d.rgba[1], d.rgba[2], d.rgba[3]}
	ui.dl_rect(dl, rc, fill, {2, 2, 2, 2}, ui.linear(d.border), 1)
}

@(private = "package")
state_color_leading :: proc(ctx: ^ui.Context, open_k: f32, expanded: bool, selected: bool, user: rawptr) {
	_ = open_k; _ = expanded; _ = selected
	sn := cast(^State_Node)user
	if sn == nil { return }
	theme := wdg.current_theme(ctx)
	al := ui.frame_allocator(ctx)
	d := new(Swatch_Draw_Data, al)
	d.rgba = sn.aux
	d.border = theme.colors.border_raised
	sz := ui.dp(ctx, 14)
	_ = ui.custom_draw(ctx, ui.Options{
		width  = ui.sizing_fixed(sz),
		height = ui.sizing_fixed(sz),
		hit    = .Ignore,
	}, swatch_draw_proc, d)
}

// --- Box-model highlight & recorded-input overlay ---------------------------

@(private = "file")
Box_Highlight_Data :: struct {
	rect:         ui.Rect,
	has_rect:     bool,
	has_pad:      bool,
	pad:          ui.Inset,
	border_w:     ui.Px,
	has_clip:     bool,
	clip_rect:    ui.Rect,
	badge_text:   string,
	font:         t.Font_Id,
	font_size:    ui.Px,
	scrim:        bool,
	is_replay:    bool,
	replay_label: string,
	has_rec_ptr:  bool,
	rec_ptr:      ui.Vec2,
	rec_pressed:  bool,
}

@(private = "file")
box_highlight_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Box_Highlight_Data)user
	if d.scrim {
		ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(ui.pack_srgb8(10, 12, 18, 36)), {})
	}
	if d.has_rect && d.rect.w > 0 && d.rect.h > 0 {
		rc := d.rect
		if d.has_clip {
			ui.dl_rect(dl, d.clip_rect, {}, {}, ui.linear(ui.pack_srgb8(232, 74, 198, 220)), 1.5)
		}
		content := rc
		if d.has_pad {
			ui.dl_rect(dl, rc, ui.linear(ui.pack_srgb8(64, 200, 120, 64)), {})
			content = {
				x = rc.x + d.pad.l,
				y = rc.y + d.pad.t,
				w = max(rc.w - d.pad.l - d.pad.r, 0),
				h = max(rc.h - d.pad.t - d.pad.b, 0),
			}
		}
		if content.w > 0 && content.h > 0 {
			ui.dl_rect(dl, content, ui.linear(ui.pack_srgb8(76, 154, 255, 72)), {})
		}
		bw := max(f32(d.border_w), 1.5)
		ui.dl_rect(dl, rc, {}, {}, ui.linear(ui.pack_srgb8(255, 196, 64, 235)), bw)

		if len(d.badge_text) > 0 {
			tw := ui.Px(f32(len(d.badge_text)) * f32(d.font_size) * 0.62 + 14)
			th := d.font_size + 10
			bx := clamp(rc.x, ui.Px(4), max(vp.w - tw - 4, ui.Px(4)))
			by := rc.y - th - 4
			if by < 4 { by = rc.y + rc.h + 4 }
			brc := ui.Rect{bx, by, tw, th}
			ui.dl_rect(dl, brc, ui.linear(ui.pack_srgb8(20, 24, 34, 238)), {4, 4, 4, 4}, ui.linear(ui.pack_srgb8(96, 165, 250, 220)), 1)
			ui.dl_text(dl, {brc.x + 7, brc.y + 5}, d.badge_text, d.font, f32(d.font_size), ui.linear(ui.pack_srgb8(240, 244, 250, 255)))
		}
	}

	if d.is_replay {
		if d.has_rec_ptr {
			ring_col := d.rec_pressed ? ui.linear(ui.pack_srgb8(248, 113, 113, 240)) : ui.linear(ui.pack_srgb8(56, 189, 248, 240))
			ui.dl_circle_stroke(dl, d.rec_ptr, 10, ring_col, 2.0)
			if d.rec_pressed {
				ui.dl_circle(dl, d.rec_ptr, 4.5, ring_col)
			} else {
				ui.dl_circle(dl, d.rec_ptr, 2.5, ring_col)
			}
		}
		if len(d.replay_label) > 0 {
			tw := ui.Px(f32(len(d.replay_label)) * f32(d.font_size) * 0.62 + 22)
			th := d.font_size + 10
			brc := ui.Rect{10, 10, tw, th}
			ui.dl_rect(dl, brc, ui.linear(ui.pack_srgb8(20, 24, 34, 240)), {4, 4, 4, 4}, ui.linear(ui.pack_srgb8(245, 158, 11, 225)), 1.2)
			ui.dl_circle(dl, {brc.x + 9, brc.y + th * 0.5}, 3.5, ui.linear(ui.pack_srgb8(245, 158, 11, 255)))
			ui.dl_text(dl, {brc.x + 17, brc.y + 5}, d.replay_label, d.font, f32(d.font_size), ui.linear(ui.pack_srgb8(248, 250, 252, 255)))
		}
	}
}


// --- Shared panel chrome & tab body -----------------------------------------

@(private = "file")
panel_top_row :: proc(
	ctrl: ^Controller,
	ctx: ^ui.Context,
	key: u64,
	view: ^Panel_View,
	panel_w: ui.Px,
	mode: Panel_Mode,
	actions: Panel_Actions,
) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	gear_key := ui.key_from(key, "gear")
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
		if icon_button(ctx, ui.key_from(key, "pick"), .Pick, ctrl.pick_armed ? "Cancel pick (Esc)" : "Pick node from app", ctrl.pick_armed, theme.colors.info, false, 24, ctrl) {
			panel_action_pick(ctrl, !ctrl.pick_armed, actions)
		}
		if icon_button(ctx, ui.key_from(key, "freeze"), view.target_frozen ? .Play : .Freeze, view.target_frozen ? "Resume app" : "Freeze app", view.target_frozen, theme.colors.warn, false, 24, ctrl) {
			panel_action_freeze(ctrl, !view.target_frozen, actions)
		}

		v_divider(ctx, 16)

		tab_defs := make([dynamic]Inspector_Tab_Def, 0, int(BUILTIN_TAB_COUNT) + len(ctrl.extensions), al)
		append(&tab_defs,
			Inspector_Tab_Def{icon = .Tab_Tree,    label = "Tree",  tooltip = "UI Node Tree"},
			Inspector_Tab_Def{icon = .Tab_Details, label = "Box",   tooltip = "Box Model & Details"},
			Inspector_Tab_Def{icon = .Tab_Profile, label = "Prof",  tooltip = "Profiler & Flame Graph"},
			Inspector_Tab_Def{icon = .Tab_Input,   label = "In",    tooltip = "Input & Focus"},
			Inspector_Tab_Def{icon = .Tab_State,   label = "State", tooltip = "App State"},
			Inspector_Tab_Def{icon = .Tab_Logs,    label = "Logs",  tooltip = "Log Stream"},
			Inspector_Tab_Def{icon = .Tab_Capture, label = "Cap",   tooltip = "Frame Capture & Replay"},
		)
		for &ext in ctrl.extensions {
			if tb, has_tab := ext.tab.?; has_tab {
				bc := 0
				bcol: ui.Packed_Color = 0
				if tb.badge != nil {
					bc, bcol = tb.badge(ext.user)
				}
				append(&tab_defs, Inspector_Tab_Def{
					icon        = tb.icon,
					draw_icon   = tb.draw_icon,
					icon_user   = ext.user,
					label       = tb.label,
					tooltip     = len(tb.tooltip) > 0 ? tb.tooltip : tb.label,
					badge_count = bc,
					badge_color = bcol,
				})
			}
		}
		compact_tabs := panel_w < ui.dp(ctx, 560) || len(tab_defs) > 8
		if icon_tab_bar(ctx, ui.key_from(key, "tabs"), tab_defs[:], &ctrl.active_tab, compact_tabs, ctrl) {
			ctrl.settings_open = false
		}

		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})

		if ctrl.scrub_index >= 0 {
			if icon_button(ctx, ui.key_from(key, "live"), .Live, fmt.aprintf("Replaying #%d — click for Live", ctrl.scrub_index + 1, allocator = al), true, theme.colors.ok, false, 24, ctrl) {
				ctrl.scrub_index = -1
				ctrl.frozen = false
				ctrl.playing = false
			}
		}
		if icon_button(ctx, gear_key, .Settings, ctrl.settings_open ? "Close settings (Esc)" : "Inspector settings", ctrl.settings_open, 0, false, 24, ctrl) {
			ctrl.settings_open = !ctrl.settings_open
			if ctrl.settings_open { ctrl.collapsed = false }
		}
		if mode == .Overlay {
			if icon_button(ctx, ui.key_from(key, "cls"), .Close, "Close inspector", false, 0, false, 24, ctrl) {
				ctrl.open = false
				ctrl.settings_open = false
				ctrl.frozen = false
				ctrl.pick_armed = false
				ctrl.hover_node = -1
				ctrl.tree_hover_node = -1
				ctrl.scrub_index = -1
				ctrl.playing = false
				controller_mark_dirty(ctrl)
				if actions.close != nil { actions.close(actions.user) }
			}
		}
	}
}

@(private = "file")
panel_logs_tab :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, view: ^Panel_View, actions: Panel_Actions, mode: Panel_Mode) {
	log_lines := view.logs
	log_tags := view.log_tags
	using_ring := view.log_ring != nil && len(log_lines) == 0
	if using_ring {
		log_lines, log_tags = log_ring_sync_ui(view.log_ring)
	}
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5), cross = .Center}) {
		ti_opts := wdg.text_input_default()
		ti_opts.placeholder = "Filter logs…"
		res := wdg.text_input(ctx, ui.key_from(key, "l_srch"), ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 24)),
		}, ti_opts, &ctrl.log_filter.search)
		if res.changed {
			ctrl.log_filter.filter_gen += 1
		}
		if using_ring || actions.log_clear != nil {
			v_divider(ctx, 16)
			if icon_button(ctx, ui.key_from(key, "l_clr"), .Clear, "Clear logs", false, wdg.current_theme(ctx).colors.error, len(log_lines) == 0, 24, ctrl) {
				if view.log_ring != nil {
					log_ring_clear(view.log_ring)
					ctrl.log_state.selected = -1
					ctrl.log_filter.detail_open = false
				} else if actions.log_clear != nil {
					actions.log_clear(actions.user)
				}
			}
		}
	}
	_ = wdg.log_filter_bar(ctx, ui.key_from(key, "l_flt"), &ctrl.log_filter, wdg.Log_Filter_Opts{tags = log_tags, show_search = false})
	_ = wdg.log_view(ctx, ui.key_from(key, "l_view"), &ctrl.log_state, log_lines, true, {}, {}, &ctrl.log_filter)
	det_out := wdg.log_detail_pane(ctx, ui.key_from(key, "l_detail"), &ctrl.log_state, &ctrl.log_filter, log_lines)
	if det_out.jumped {
		inspect_focus_extension_item(ctrl, det_out.jump_ref.ext_id, det_out.jump_ref.item_id)
	}
}

@(private = "file")
panel_tab_body :: proc(
	ctrl: ^Controller,
	ctx: ^ui.Context,
	key: u64,
	view: ^Panel_View,
	panel_w: ui.Px,
	panel_h: ui.Px,
	mode: Panel_Mode,
	actions: Panel_Actions,
) {
	if ctrl.settings_open {
		inspector_settings_panel(ctrl, ctx, ui.key_from(key, "settings"), panel_w, mode, actions)
		return
	}
	switch Inspector_Tab(ctrl.active_tab) {
	case .Tree:
		node_tree(ctrl, ctx, ui.key_from(key, "p_tree"), view.tree)
	case .Details:
		node_details(ctrl, ctx, ui.key_from(key, "p_det"), view.tree, view.scale, actions)
	case .Profile:
		profile_panel(ctrl, ctx, ui.key_from(key, "p_prof"), view.tree, view.timings)
	case .Input:
		input_monitor(ctx, view.input, view.wake)
	case .State:
		state_dump_pane(ctrl, ctx, ui.key_from(key, "p_state"), view.state, view.state_diff, view.state_hint)
	case .Logs:
		panel_logs_tab(ctrl, ctx, ui.key_from(key, "p_logs"), view, actions, mode)
	case .Capture:
		capture_scrubber(ctrl, ctx, ui.key_from(key, "p_cap"), actions, view.capture_w, view.capture_h, panel_w, panel_h)
	}
	// Extension tab body when active_tab >= BUILTIN_TAB_COUNT.
	if ctrl.active_tab >= BUILTIN_TAB_COUNT {
		ext_idx := ctrl.active_tab - BUILTIN_TAB_COUNT
		cur_ext: i32 = 0
		for &ext in ctrl.extensions {
			if tb, has_tab := ext.tab.?; has_tab {
				if cur_ext == ext_idx {
					if tb.draw != nil {
						tb.draw(ctx, ui.key_from_i(key, "ext_tab", ext.id), ext.user)
					}
					break
				}
				cur_ext += 1
			}
		}
	}
}

@(private = "file")
panel_footer :: proc(ctrl: ^Controller, ctx: ^ui.Context, view: ^Panel_View, mode: Panel_Mode) {
	al := ui.frame_allocator(ctx)
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
		tot_us := u64(view.timings.build_us) + u64(view.timings.measure_us) + u64(view.timings.solve_us) + u64(view.timings.emit_us) + u64(view.timings.render_us) + u64(view.timings.present_us)
		n_nodes := view.tree != nil ? len(view.tree.nodes) : 0
		mode_lbl := view.is_replay ? fmt.aprintf("REPLAY #%d/%d", ctrl.scrub_index + 1, len(ctrl.capture.slots), allocator = al) : (view.target_frozen ? "FROZEN" : "LIVE")
		wdg.text(ctx, fmt.aprintf("%s · %.2f ms · %d nodes", mode_lbl, f64(tot_us) / 1000.0, n_nodes, allocator = al), .Caption)
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
		hint := "Inspector"
		if ctrl.pick_armed {
			hint = mode == .Overlay ? "Click canvas · Esc cancels" : "Pick armed — tap/click the app · Esc cancels"
		} else if view.is_replay {
			hint = "←/→ step · Esc live"
		}
		wdg.text(ctx, hint, .Caption)
	}
}

@(private = "file")
panel_handle_escape :: proc(ctrl: ^Controller, ctx: ^ui.Context) {
	esc_pressed := false
	for ev in ctx.events {
		if ev.kind == .Key && ev.code == .Escape && !ev.repeat {
			esc_pressed = true
			break
		}
	}
	if !esc_pressed { return }
	if ctrl.settings_open {
		ctrl.settings_open = false
	} else if ctrl.pick_armed {
		ctrl.pick_armed = false
		ctrl.hover_node = -1
	} else if ctrl.pinned_node >= 0 {
		ctrl.pinned_node = -1
		ctrl.pinned_key = 0
	} else if ctrl.scrub_index >= 0 || ctrl.frozen {
		ctrl.frozen = false
		ctrl.scrub_index = -1
		ctrl.playing = false
	}
}

// inspect_build_workspace renders the full shared inspector panel into a
// regular window context (DevTools Companion). Overlay chrome/anchor logic is
// skipped; tabs, controls, settings, and footer are identical to the overlay.
inspect_build_workspace :: proc(
	ctrl: ^Controller,
	ctx: ^ui.Context,
	view: Panel_View,
	actions: Panel_Actions = {},
) {
	if ctrl == nil || ctx == nil { return }
	KEY :: u64(0x1A59EC71)
	ctrl.has_tip_pending = false
	controller_step_playback(ctrl, ctx.now_ms)
	for &ext in ctrl.extensions {
		if ext.on_frame != nil { ext.on_frame(ctx.now_ms, ext.user) }
	}
	panel_handle_escape(ctrl, ctx)
	theme := wdg.current_theme(ctx)
	panel_w := max(ctx.avail.x - ui.dp(ctx, 18), ui.dp(ctx, 200))
	panel_h := max(ctx.avail.y - ui.dp(ctx, 82), ui.dp(ctx, 160))
	ui.column(ctx, ui.Options{
		key       = KEY,
		width     = ui.sizing_fill(1),
		height    = ui.sizing_fill(1),
		bg        = theme.colors.surface_raised,
		border    = theme.colors.border_raised,
		border_w  = max(ui.dp(ctx, theme.shapes.border_w), 1),
		pad       = ui.dp_inset(ctx, 8, 0, 8, 6),
		gap       = ui.dp(ctx, 6),
		clip      = .Local,
		clickable = true,
		hit       = .Stop,
	})
	stripe_col := theme.colors.accent
	if ctrl.pick_armed {
		stripe_col = theme.colors.info
	} else if view.is_replay || view.target_frozen {
		stripe_col = theme.colors.warn
	} else if ctrl.capture.enabled {
		stripe_col = theme.colors.error
	}
	_ = ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(2), bg = stripe_col, hit = .Ignore})
	v := view
	panel_top_row(ctrl, ctx, KEY, &v, panel_w, .Workspace, actions)
	if !ctrl.collapsed {
		panel_divider(ctx)
		if ui.column_scope(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			gap    = ui.dp(ctx, 6),
			clip   = .Local,
		}) {
			panel_tab_body(ctrl, ctx, KEY, &v, panel_w, panel_h, .Workspace, actions)
		}
		panel_divider(ctx)
		panel_footer(ctrl, ctx, &v, .Workspace)
	}
	ui.end(ctx)
	wdg.tooltip(ctx, ui.key_from(KEY, "tooltip"), &ctrl.tooltip_state, ctrl.tip_pending, ctrl.has_tip_pending)
}

// --- Single tabbed overlay panel --------------------------------------------

@(private = "package")
inspector_build_overlay :: proc(ctrl: ^Controller, overlay_ctx: ^ui.Context, app_ctx: ^ui.Context) {
	al := ui.frame_allocator(overlay_ctx)
	PANEL_KEY :: u64(0x1A59EC70)
	ctrl.has_tip_pending = false

	controller_step_playback(ctrl, overlay_ctx.now_ms)
	for &ext in ctrl.extensions {
		if ext.on_frame != nil { ext.on_frame(overlay_ctx.now_ms, ext.user) }
	}
	panel_handle_escape(ctrl, overlay_ctx)

	// Pick target tree (scrubbed decoded frame vs live/frozen app frame).
	active_tree := app_ctx != nil ? ui.cur_tree(app_ctx) : nil
	active_timings := app_ctx != nil ? app_ctx.pass_timings : ui.Pass_Timings_Us{}
	if ctrl.scrub_index < 0 && Inspector_Tab(ctrl.active_tab) == .State && len(ctrl.live_state.nodes) == 0 && len(ctrl.state_reg.roots) > 0 {
		state_capture_all(&ctrl.state_reg, &ctrl.live_state)
	}
	active_state := &ctrl.live_state
	is_replay := false
	if ctrl.scrub_index >= 0 && int(ctrl.scrub_index) < len(ctrl.capture.slots) {
		if ctrl.decoded_slot != ctrl.scrub_index {
			if capture_decode_slot(&ctrl.capture, int(ctrl.scrub_index), &ctrl.decoded) {
				ctrl.decoded_slot = ctrl.scrub_index
			}
		}
		if ctrl.decoded_slot == ctrl.scrub_index {
			active_tree = &ctrl.decoded.tree
			active_timings = ctrl.decoded.timings
			active_state = &ctrl.decoded.state
			is_replay = true
		}
	}
	view := panel_view_from_context(ctrl, app_ctx, active_tree, active_timings, active_state, is_replay)
	view.state_diff = is_replay ? nil : ctrl.state_diff[:]
	view.wake = is_replay ? ctrl.decoded.wake : .None

	// Only hover-pick on canvas when Pick is explicitly armed AND pointer is
	// outside the inspector panel itself. Never leave hover_node stuck on.
	panel_rc, has_panel_rc := ui.last_rect(overlay_ctx, PANEL_KEY)
	ptr_over_panel := has_panel_rc && point_in_rect(overlay_ctx.mouse, panel_rc)
	if active_tree != nil && ctrl.pick_armed && !ptr_over_panel {
		ui.cursor_request(overlay_ctx, .Hand)
		ctrl.hover_node = ui.inspect_hit_pick(active_tree, overlay_ctx.mouse, ctrl.include_layout)
		if overlay_ctx.press_this_frame && overlay_ctx.claimant_key == 0 && ctrl.hover_node >= 0 {
			ctrl.pinned_node = ctrl.hover_node
			ctrl.pinned_key = active_tree.nodes[ctrl.hover_node].key
			ctrl.pick_serial += 1
			ctrl.pick_armed = false
			ctrl.hover_node = -1
			ctrl.settings_open = false
			ctrl.active_tab = i32(Inspector_Tab.Tree)
			clear(&ctrl.tree_search.text)
			p := active_tree.nodes[ctrl.pinned_node].parent
			for p >= 0 && int(p) < len(active_tree.nodes) {
				for x, idx in ctrl.tree_expanded {
					if x == p {
						ordered_remove(&ctrl.tree_expanded, idx)
						break
					}
				}
				p = active_tree.nodes[p].parent
			}
			ctrl.tree_reveal_pending = true
		}
	} else {
		ctrl.hover_node = -1
	}

	hl_node: i32 = -1
	if ctrl.pick_armed {
		hl_node = ctrl.hover_node
	} else if Inspector_Tab(ctrl.active_tab) == .Tree && ctrl.tree_hover_node >= 0 {
		hl_node = ctrl.tree_hover_node
	} else if (Inspector_Tab(ctrl.active_tab) == .Tree || Inspector_Tab(ctrl.active_tab) == .Details) && ctrl.pinned_node >= 0 {
		hl_node = ctrl.pinned_node
	}

	show_canvas_overlay := active_tree != nil && (ctrl.frozen || ctrl.pick_armed || hl_node >= 0 || is_replay)
	if show_canvas_overlay {
		hd := new(Box_Highlight_Data, al)
		hd.scrim = ctrl.frozen && !is_replay
		theme := wdg.current_theme(overlay_ctx)
		hd.font = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
		hd.font_size = ui.dp(overlay_ctx, 11)
		if hl_node >= 0 && int(hl_node) < len(active_tree.nodes) {
			hd.has_rect = true
			hd.rect = active_tree.rects[hl_node]
			if cp, ok := find_container_params(active_tree, hl_node); ok {
				hd.has_pad = true
				hd.pad = {cp.pad_left, cp.pad_top, cp.pad_right, cp.pad_bottom}
			}
			if wd := ui.node_walk_decor(active_tree, hl_node); wd != nil {
				hd.border_w = wd.border_w
			}
			hd.badge_text = fmt.aprintf("%s  %.0f×%.0f", format_node_label(active_tree, hl_node, al), f32(hd.rect.w), f32(hd.rect.h), allocator = al)
		}
		if is_replay {
			hd.is_replay = true
			hd.replay_label = fmt.aprintf("REPLAY #%d / %d", ctrl.scrub_index + 1, len(ctrl.capture.slots), allocator = al)
			for ev in ctrl.decoded.events {
				#partial switch ev.kind {
				case .Move, .Press, .Release, .Wheel:
					hd.has_rec_ptr = true
					hd.rec_ptr = ev.pos
					if ev.kind == .Press { hd.rec_pressed = true }
				}
			}
		}
		_ = ui.custom_draw(overlay_ctx, ui.Options{
			width  = ui.sizing_fixed(overlay_ctx.avail.x),
			height = ui.sizing_fixed(overlay_ctx.avail.y),
			layer  = .Base,
			hit    = .Ignore,
			float  = ui.Float_Spec{viewport = true, at = .TopLeft},
		}, box_highlight_draw, hd)
	}

	theme := wdg.current_theme(overlay_ctx)
	pos := ctrl.panel_cfg.position
	is_bottom := pos == .Bottom
	margin := ctrl.panel_cfg.margin
	min_sz := is_bottom ? ui.dp(overlay_ctx, 200) : ui.dp(overlay_ctx, 320)
	max_sz := is_bottom ? max(overlay_ctx.avail.y * 0.85, min_sz) : max(overlay_ctx.avail.x * 0.85, min_sz)
	def_sz := is_bottom ? ui.dp(overlay_ctx, 380) : ui.dp(overlay_ctx, 460)
	sz := clamp(ctrl.panel_cfg.size > 0 ? ctrl.panel_cfg.size : def_sz, min_sz, max_sz)

	resize_key := ui.key_from(PANEL_KEY, "resize")
	if !ctrl.collapsed {
		rsig := ui.signal(overlay_ctx, resize_key)
		if rsig.hovering || rsig.dragging {
			ui.cursor_request(overlay_ctx, is_bottom ? .Resize_NS : .Resize_EW)
		}
		if rsig.dragging {
			ui.drag_consume(overlay_ctx, resize_key)
			new_sz := sz
			switch pos {
			case .Right:  new_sz = (overlay_ctx.avail.x - margin) - overlay_ctx.mouse.x
			case .Left:   new_sz = overlay_ctx.mouse.x - margin
			case .Bottom: new_sz = (overlay_ctx.avail.y - margin) - overlay_ctx.mouse.y
			}
			sz = clamp(new_sz, min_sz, max_sz)
			ctrl.panel_cfg.size = sz
		}
	}

	pw := is_bottom ? overlay_ctx.avail.x : min(sz, overlay_ctx.avail.x * 0.85)
	ph := ctrl.collapsed ? ui.dp(overlay_ctx, 38) : (is_bottom ? min(sz, overlay_ctx.avail.y * 0.85) : overlay_ctx.avail.y)
	anchor_at := ui.Anchor_At.TopRight
	if pos == .Left { anchor_at = .TopLeft } else if pos == .Bottom { anchor_at = .BottomLeft }

	ui.column(overlay_ctx, ui.Options{
		key         = PANEL_KEY,
		width       = ui.sizing_fixed(pw),
		height      = ui.sizing_fixed(ph),
		bg          = theme.colors.surface_raised,
		border      = theme.colors.border_raised,
		border_w    = max(ui.dp(overlay_ctx, theme.shapes.border_w), 1),
		shadow      = wdg.with_alpha(ui.pack_srgb8(0, 0, 0, 255), 115),
		shadow_blur = ui.dp(overlay_ctx, 18),
		pad         = ui.dp_inset(overlay_ctx, 8, 0, 8, 6),
		gap         = ui.dp(overlay_ctx, 6),
		clip        = .Local,
		clickable   = true,
		hit         = .Stop,
		layer       = .Raised,
		float       = ui.Float_Spec{viewport = true, at = anchor_at, dx = margin, dy = margin},
	})

	stripe_col := theme.colors.accent
	if ctrl.pick_armed {
		stripe_col = theme.colors.info
	} else if is_replay || ctrl.frozen {
		stripe_col = theme.colors.warn
	} else if ctrl.capture.enabled {
		stripe_col = theme.colors.error
	}
	_ = ui.box(overlay_ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(2), bg = stripe_col, hit = .Ignore})

	panel_top_row(ctrl, overlay_ctx, PANEL_KEY, &view, pw, .Overlay, {})

	if !ctrl.collapsed {
		panel_divider(overlay_ctx)
		if ui.column_scope(overlay_ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			gap    = ui.dp(overlay_ctx, 6),
			clip   = .Local,
		}) {
			panel_tab_body(ctrl, overlay_ctx, PANEL_KEY, &view, pw - ui.dp(overlay_ctx, 16), ph - ui.dp(overlay_ctx, 76), .Overlay, {})
		}
		panel_divider(overlay_ctx)
		panel_footer(ctrl, overlay_ctx, &view, .Overlay)
	}
	ui.end(overlay_ctx)

	if !ctrl.collapsed {
		grab_px := ui.dp(overlay_ctx, 6)
		rx, ry, rw, rh: ui.Px
		switch pos {
		case .Right:
			rx = overlay_ctx.avail.x - pw - margin
			ry = margin
			rw = grab_px
			rh = ph
		case .Left:
			rx = margin + pw - grab_px
			ry = margin
			rw = grab_px
			rh = ph
		case .Bottom:
			rx = margin
			ry = overlay_ctx.avail.y - ph - margin
			rw = pw
			rh = grab_px
		}
		rsig := ui.signal(overlay_ctx, resize_key)
		rhd := new(Resize_Handle_Draw, al)
		rhd.pos = pos
		rhd.hovered = rsig.hovering
		rhd.dragging = rsig.dragging
		rhd.accent = theme.colors.accent
		_ = ui.custom_draw(overlay_ctx, ui.Options{
			key       = resize_key,
			width     = ui.sizing_fixed(rw),
			height    = ui.sizing_fixed(rh),
			clickable = true,
			hit       = .Stop,
			layer     = .Raised,
			z         = 1,
			float     = ui.Float_Spec{viewport = true, at = .TopLeft, dx = rx, dy = ry},
			sem       = ui.Sem_Opts{role = .Slider, label = "Resize inspector panel"},
		}, resize_handle_draw, rhd)
	}

	wdg.tooltip(overlay_ctx, ui.key_from(PANEL_KEY, "tooltip"), &ctrl.tooltip_state, ctrl.tip_pending, ctrl.has_tip_pending)
}

package inspect

// Node tree and node details inspector panels.

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import wdg "chiib:widgets"
import ico "chiib:icons"

@(private = "package")
find_container_params :: proc(tr: ^ui.Frame_Tree, node: i32) -> (ui.Container_Params, bool) {
	if tr == nil || node < 0 { return {}, false }
	for c in tr.containers {
		if c.node == node { return c.params, true }
	}
	return {}, false
}

@(private = "file")
Tree_Node_Kind :: enum u8 {
	Widget,
	Row,
	Column,
	Wrap,
	Overlay,
	Absolute,
	Inline,
	Custom_Layout,
	Text,
	Texture,
	Path,
	Custom_Draw,
	Effect,
	Box,
}

@(private = "file")
Node_Summary :: struct {
	kind:     Tree_Node_Kind,
	tag:      string,
	preview:  string,
	loc_str:  string,
	children: i32,
}

@(private = "file")
inspect_node_summary :: proc(tr: ^ui.Frame_Tree, node: i32, al: mem.Allocator) -> Node_Summary {
	if tr == nil || node < 0 || int(node) >= len(tr.nodes) {
		return Node_Summary{kind = .Box, tag = "<none>"}
	}
	out: Node_Summary
	n := tr.nodes[node]
	if cp, ok := find_container_params(tr, node); ok {
		out.children = cp.child_count
	}
	if info, ok := ui.debug_node_find(tr, node); ok {
		nm := ui.debug_node_name(tr, info)
		if info.loc.line > 0 && len(info.loc.file_path) > 0 {
			out.loc_str = fmt.aprintf("%s:%d", filepath.base(info.loc.file_path), info.loc.line, allocator = al)
		}
		if len(nm) > 0 {
			out.kind = .Widget
			out.tag = nm
		}
	}

	// Determine structural kind & preview (for unnamed nodes, or preview for named text nodes).
	if n.extra_idx >= 0 && int(n.extra_idx) < len(tr.extras) {
		e := &tr.extras[n.extra_idx]
		#partial switch e.kind {
		case .Text:
			if len(out.tag) == 0 {
				out.kind = .Text
				out.tag = "label"
			}
			te := &e.data.(ui.Text_Extra)
			txt := ui.extra_text(tr, te)
			buf: [28]u8
			m := min(len(txt), len(buf))
			for i in 0 ..< m {
				c := txt[i]
				buf[i] = (c == '\n' || c == '\r' || c == '\t') ? ' ' : c
			}
			if m > 0 {
				if len(txt) > m {
					out.preview = fmt.aprintf("\"%s…\"", string(buf[:m]), allocator = al)
				} else {
					out.preview = fmt.aprintf("\"%s\"", string(buf[:m]), allocator = al)
				}
			}
		case .Texture:
			if len(out.tag) == 0 { out.kind = .Texture; out.tag = "texture" }
		case .Path:
			if len(out.tag) == 0 { out.kind = .Path; out.tag = "path" }
		case .Custom:
			if len(out.tag) == 0 { out.kind = .Custom_Draw; out.tag = "custom_draw" }
		case .Effect:
			if len(out.tag) == 0 { out.kind = .Effect; out.tag = "effect" }
		case .Custom_Shader:
			if len(out.tag) == 0 { out.kind = .Effect; out.tag = "shader" }
		case .None:
		}
	}

	if len(out.tag) == 0 {
		if n.first >= 0 {
			switch ui.decl_layout(tr.decl[node]) {
			case .Flow_X:   out.kind = .Row;           out.tag = "row"
			case .Flow_Y:   out.kind = .Column;        out.tag = "column"
			case .Wrap_X:   out.kind = .Wrap;          out.tag = "wrap_row"
			case .Wrap_Y:   out.kind = .Wrap;          out.tag = "wrap_col"
			case .Absolute: out.kind = .Absolute;      out.tag = "absolute"
			case .Inline:   out.kind = .Inline;        out.tag = "inline"
			case .Custom:   out.kind = .Custom_Layout; out.tag = "custom_layout"
			case .Overlay:  out.kind = .Overlay;       out.tag = "overlay"
			}
		} else {
			out.kind = .Box
			out.tag = "box"
		}
	}

	if len(out.preview) == 0 {
		if out.children > 0 {
			out.preview = fmt.aprintf("· %d", out.children, allocator = al)
		} else if n.key != 0 {
			out.preview = fmt.aprintf("#%d", node, allocator = al)
		}
	}
	return out
}

@(private = "package")
format_node_label :: proc(tr: ^ui.Frame_Tree, node: i32, al: mem.Allocator) -> string {
	s := inspect_node_summary(tr, node, al)
	if len(s.preview) > 0 && s.preview[0] == '"' {
		if len(s.loc_str) > 0 {
			return fmt.aprintf("%s %s @ %s", s.tag, s.preview, s.loc_str, allocator = al)
		}
		return fmt.aprintf("%s %s", s.tag, s.preview, allocator = al)
	}
	if len(s.loc_str) > 0 {
		return fmt.aprintf("%s @ %s", s.tag, s.loc_str, allocator = al)
	}
	return fmt.aprintf("%s #%d", s.tag, node, allocator = al)
}

@(private = "file")
format_node_short :: proc(tr: ^ui.Frame_Tree, node: i32, al: mem.Allocator) -> string {
	if tr == nil || node < 0 || int(node) >= len(tr.nodes) { return "?" }
	if info, ok := ui.debug_node_find(tr, node); ok {
		nm := ui.debug_node_name(tr, info)
		if len(nm) > 0 { return nm }
	}
	n := tr.nodes[node]
	if n.first >= 0 {
		switch ui.decl_layout(tr.decl[node]) {
		case .Flow_X:   return "row"
		case .Flow_Y:   return "col"
		case .Wrap_X:   return "wrap"
		case .Wrap_Y:   return "wrap"
		case .Absolute: return "abs"
		case .Inline:   return "inline"
		case .Custom:   return "custom"
		case .Overlay:  return "overlay"
		}
	}
	return fmt.aprintf("#%d", node, allocator = al)
}

// --- Visual box-model diagram (Details tab) ---------------------------------

@(private = "file")
Box_Diagram_Data :: struct {
	w, h:     f32,
	pad_l:    f32,
	pad_t:    f32,
	pad_r:    f32,
	pad_b:    f32,
	border_w: f32,
	font:     t.Font_Id,
	font_sz:  ui.Px,
	bg:       ui.Packed_Color,
	text_col: ui.Packed_Color,
}

@(private = "file")
box_diagram_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Box_Diagram_Data)user
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), {6, 6, 6, 6}, ui.linear(ui.pack_srgb8(70, 80, 100, 90)), 1)
	outer := ui.Rect{8, 8, max(vp.w - 16, 1), max(vp.h - 16, 1)}
	ui.dl_rect(dl, outer, ui.linear(ui.pack_srgb8(255, 196, 64, 24)), {4, 4, 4, 4}, ui.linear(ui.pack_srgb8(255, 196, 64, 195)), 1.2)
	pad_rc := ui.Rect{outer.x + 20, outer.y + 18, max(outer.w - 40, 1), max(outer.h - 36, 1)}
	ui.dl_rect(dl, pad_rc, ui.linear(ui.pack_srgb8(52, 211, 153, 36)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(52, 211, 153, 180)), 1.0)
	cnt_rc := ui.Rect{pad_rc.x + 26, pad_rc.y + 16, max(pad_rc.w - 52, 1), max(pad_rc.h - 32, 1)}
	ui.dl_rect(dl, cnt_rc, ui.linear(ui.pack_srgb8(56, 189, 248, 56)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(56, 189, 248, 215)), 1.0)

	tc := ui.linear(d.text_col)
	fs := f32(d.font_sz)
	b_bw: [20]u8
	s_bw := d.border_w > 0 ? fmt.bprintf(b_bw[:], "border %.0f", d.border_w) : "border"
	ui.dl_text(dl, {outer.x + 5, outer.y + 2}, s_bw, d.font, fs * 0.88, ui.linear(ui.pack_srgb8(255, 196, 64, 230)))
	ui.dl_text(dl, {pad_rc.x + 5, pad_rc.y + 2}, "pad", d.font, fs * 0.88, ui.linear(ui.pack_srgb8(74, 222, 128, 230)))

	b_t, b_b, b_l, b_r, b_c: [24]u8
	st := fmt.bprintf(b_t[:], "%.0f", d.pad_t)
	sb := fmt.bprintf(b_b[:], "%.0f", d.pad_b)
	sl := fmt.bprintf(b_l[:], "%.0f", d.pad_l)
	sr := fmt.bprintf(b_r[:], "%.0f", d.pad_r)
	cw := max(d.w - d.pad_l - d.pad_r, 0)
	ch := max(d.h - d.pad_t - d.pad_b, 0)
	sc := fmt.bprintf(b_c[:], "%.0f × %.0f", cw, ch)

	ui.dl_text(dl, {pad_rc.x + pad_rc.w * 0.5 - 6, pad_rc.y + 2}, st, d.font, fs * 0.88, tc)
	ui.dl_text(dl, {pad_rc.x + pad_rc.w * 0.5 - 6, pad_rc.y + pad_rc.h - d.font_sz - 1}, sb, d.font, fs * 0.88, tc)
	ui.dl_text(dl, {pad_rc.x + 6, pad_rc.y + pad_rc.h * 0.5 - d.font_sz * 0.5}, sl, d.font, fs * 0.88, tc)
	ui.dl_text(dl, {pad_rc.x + pad_rc.w - 20, pad_rc.y + pad_rc.h * 0.5 - d.font_sz * 0.5}, sr, d.font, fs * 0.88, tc)

	est_cw := ui.Px(f32(len(sc)) * fs * 0.58)
	ui.dl_text(dl, {cnt_rc.x + max((cnt_rc.w - est_cw) * 0.5, 2), cnt_rc.y + max((cnt_rc.h - d.font_sz) * 0.5, 1)}, sc, d.font, fs, tc)
}


// --- Rich DevTools Node Tree helpers ----------------------------------------

@(private = "file")
Node_Kind_Icon_Data :: struct {
	kind:  Tree_Node_Kind,
	color: ui.Packed_Color,
}

@(private = "file")
node_kind_color :: proc(kind: Tree_Node_Kind, theme: ^wdg.Theme) -> ui.Packed_Color {
	pal := theme.colors.chart_palette
	switch kind {
	case .Widget:        return theme.colors.accent
	case .Row:           return pal[0]
	case .Column:        return pal[1]
	case .Wrap:          return pal[2]
	case .Overlay:       return pal[3]
	case .Absolute:      return pal[3]
	case .Inline:        return theme.colors.ok
	case .Custom_Layout: return pal[2]
	case .Text:          return theme.colors.ok
	case .Texture:       return pal[5]
	case .Path:          return pal[4]
	case .Custom_Draw:   return pal[4]
	case .Effect:        return pal[5]
	case .Box:           return theme.colors.on_surface_dim
	}
	return theme.colors.on_surface_dim
}

@(private = "file")
node_kind_lucide_icon :: proc(kind: Tree_Node_Kind) -> ico.Icon {
	switch kind {
	case .Widget:        return .Component
	case .Row:           return .Columns_2
	case .Column:        return .Rows_2
	case .Wrap:          return .Layout_Grid
	case .Overlay:       return .Layers
	case .Absolute:      return .Layers
	case .Inline:        return .Type
	case .Custom_Layout: return .Layout_Grid
	case .Text:          return .Type
	case .Texture:       return .Image
	case .Path:          return .Sparkles
	case .Custom_Draw:   return .Sparkles
	case .Effect:        return .Sparkles
	case .Box:           return .Box
	}
	return .Box
}

@(private = "file")
node_kind_icon_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Node_Kind_Icon_Data)user
	ico.dl_draw(dl, vp, node_kind_lucide_icon(d.kind), ui.linear(d.color))
}

@(private = "file")
Rich_Tree_Row_Ctx :: struct {
	summary:   Node_Summary,
	rect:      ui.Rect,
	badge:     string,
	badge_col: ui.Packed_Color,
}

@(private = "file")
rich_tree_row_content :: proc(ctx: ^ui.Context, selected: bool, hovered: bool, user: rawptr) {
	rcx := cast(^Rich_Tree_Row_Ctx)user
	if rcx == nil { return }
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	kind_col := node_kind_color(rcx.summary.kind, &theme)

	// Color-coded Lucide node-kind icon.
	kid := new(Node_Kind_Icon_Data, al)
	kid.kind = rcx.summary.kind
	kid.color = kind_col
	_ = ui.custom_draw(ctx, ui.Options{
		width  = ui.sizing_fixed(ui.dp(ctx, 12)),
		height = ui.sizing_fixed(ui.dp(ctx, 12)),
		hit    = .Ignore,
	}, node_kind_icon_draw, kid)

	// Syntax-highlighted tag name.
	_ = ui.label(ctx, rcx.summary.tag, ui.Options{
		font       = mono,
		font_size  = ui.dp(ctx, 11),
		text_color = selected ? theme.colors.on_surface : kind_col,
		wrap       = .None,
		no_select  = true,
		hit        = .Ignore,
	})

	// Inline preview ("text" in warm string tone, or subtle child count / #id).
	if len(rcx.summary.preview) > 0 {
		is_str := rcx.summary.preview[0] == '"'
		pre_col := is_str ? theme.colors.warn : theme.colors.on_surface_faint
		_ = ui.label(ctx, rcx.summary.preview, ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 10),
			text_color = pre_col,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
	}

	// Trailing file:line source location (fills remaining space, ellipsizes cleanly).
	if len(rcx.summary.loc_str) > 0 {
		_ = ui.label(ctx, rcx.summary.loc_str, ui.Options{
			width      = ui.sizing_fill(1),
			font       = mono,
			font_size  = ui.dp(ctx, 9.5),
			text_color = wdg.with_alpha(theme.colors.on_surface_faint, selected || hovered ? 230 : 165),
			wrap       = .None,
			ellipsize  = true,
			max_lines  = 1,
			no_select  = true,
			hit        = .Ignore,
		})
	} else {
		_ = ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1), hit = .Ignore})
	}

	// Right-aligned live dimensions on selected or hovered row.
	if selected || hovered {
		_ = ui.label(ctx, fmt.aprintf("%.0f×%.0f", f32(rcx.rect.w), f32(rcx.rect.h), allocator = al), ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 9.5),
			text_color = theme.colors.on_surface_dim,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
	}

	// Right-aligned compact semantic flag badge (float / clip / hidden).
	if len(rcx.badge) > 0 {
		if ui.row_scope(ctx, ui.Options{
			width    = ui.sizing_fit(),
			height   = ui.sizing_fit(),
			pad      = ui.dp_inset(ctx, 4, 1, 4, 1),
			bg       = wdg.with_alpha(rcx.badge_col, 32),
			border   = wdg.with_alpha(rcx.badge_col, 120),
			border_w = 1,
			radius   = ui.dp(ctx, 3),
			hit      = .Ignore,
		}) {
			_ = ui.label(ctx, rcx.badge, ui.Options{
				font       = mono,
				font_size  = ui.dp(ctx, 9),
				text_color = rcx.badge_col,
				wrap       = .None,
				no_select  = true,
				hit        = .Ignore,
			})
		}
	}
}

// --- Standalone composable tab panels ---------------------------------------

// node_tree renders a DevTools-grade virtualized node tree over `tr` using
// `wdg.tree` with rich `draw_content` rows, Lucide node-kind icons, per-box
// file:line locations, and hover live-highlighting.
node_tree :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, tr: ^ui.Frame_Tree) {
	if tr == nil || len(tr.nodes) == 0 {
		wdg.text(ctx, "No nodes in frame tree", .Caption)
		return
	}
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body

	query := strings.to_lower(string(ctrl.tree_search.text[:]), al)
	has_query := len(query) > 0

	views := make([dynamic]wdg.Tree_Node_View, 0, min(len(tr.nodes), 256), al)
	// Single-pass O(N) collapsed + depth computation (parents precede children in tr.nodes).
	n_nodes := len(tr.nodes)
	collapsed := make([]bool, n_nodes, al)
	for id in ctrl.tree_expanded {
		if id >= 0 && int(id) < n_nodes { collapsed[id] = true }
	}
	hidden_anc := make([]bool, n_nodes, al)
	depths := make([]i32, n_nodes, al)
	for i in 0 ..< n_nodes {
		p := tr.nodes[i].parent
		if p >= 0 && int(p) < i {
			depths[i] = depths[p] + 1
			hidden_anc[i] = hidden_anc[p] || collapsed[p]
		}
	}

	pinned_row_idx := -1
	for i in 0 ..< n_nodes {
		n := &tr.nodes[i]
		if !has_query && hidden_anc[i] { continue }
		sum := inspect_node_summary(tr, i32(i), al)
		if has_query {
			m_tag := strings.contains(strings.to_lower(sum.tag, al), query)
			m_pre := len(sum.preview) > 0 && strings.contains(strings.to_lower(sum.preview, al), query)
			m_loc := len(sum.loc_str) > 0 && strings.contains(strings.to_lower(sum.loc_str, al), query)
			if !m_tag && !m_pre && !m_loc { continue }
		}
		depth := depths[i]
		badge := ""
		bcol: ui.Packed_Color = 0
		if ui.node_flag(n, .Hidden) {
			badge = "hidden"; bcol = theme.colors.error
		} else if ui.node_flag(n, .Floating) {
			badge = "float"; bcol = theme.colors.info
		} else if ui.Clip_Mode((tr.decl[i].header >> 15) & 3) != .None {
			badge = "clip"; bcol = theme.colors.warn
		}
		has_kids := n.first >= 0
		is_exp := !collapsed[i]
		is_pinned := ctrl.pinned_node == i32(i)
		if is_pinned { pinned_row_idx = len(views) }

		rcx := new(Rich_Tree_Row_Ctx, al)
		rcx.summary = sum
		rcx.rect = tr.rects[i]
		rcx.badge = badge
		rcx.badge_col = bcol

		append(&views, wdg.Tree_Node_View{
			id           = u64(i) + 1,
			depth        = has_query ? 0 : depth,
			label        = sum.tag,
			badge        = badge,
			has_children = has_kids && !has_query,
			expanded     = is_exp,
			selected     = is_pinned,
			leading      = has_kids && !has_query ? tree_chevron_leading : nil,
			draw_content = rich_tree_row_content,
			content_user = rcx,
		})
	}

	// Top toolbar: search input + match count + Expand All / Collapse All.
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
		ti_opts := wdg.text_input_default()
		ti_opts.placeholder = "Filter nodes, text, or file:line…"
		_ = wdg.text_input(ctx, ui.key_from(key, "search"), ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 24)),
		}, ti_opts, &ctrl.tree_search)

		cnt_txt := has_query ? fmt.aprintf("%d/%d", len(views), len(tr.nodes), allocator = al) : fmt.aprintf("%d", len(tr.nodes), allocator = al)
		_ = ui.label(ctx, cnt_txt, ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 9.5),
			text_color = theme.colors.on_surface_faint,
			wrap       = .None,
			no_select  = true,
		})

		v_divider(ctx, 14)

		if icon_button(ctx, ui.key_from(key, "exp_all"), .Expand_All, "Expand all nodes", false, 0, len(ctrl.tree_expanded) == 0, 24, ctrl) {
			clear(&ctrl.tree_expanded)
		}
		if icon_button(ctx, ui.key_from(key, "col_all"), .Collapse_All, "Collapse all containers", false, 0, false, 24, ctrl) {
			clear(&ctrl.tree_expanded)
			for i in 1 ..< len(tr.nodes) {
				if tr.nodes[i].first >= 0 {
					append(&ctrl.tree_expanded, i32(i))
				}
			}
		}
	}

	sty := wdg.tree_style_default(ctx)
	sty.row_h = ui.dp(ctx, 24)
	sty.indent_px = ui.dp(ctx, 14)
	sty.pad_x = ui.dp(ctx, 4)

	// Scroll to newly picked node so it is centered and immediately visible.
	if ctrl.tree_reveal_pending && pinned_row_idx >= 0 {
		ctrl.tree_reveal_pending = false
		target_y := max(ui.Px(f32(pinned_row_idx) * f32(sty.row_h)) - ui.dp(ctx, 96), 0)
		ctrl.tree_state.scroll.scroll_y = target_y
		ctrl.tree_state.scroll.want_y = target_y
		ui.vlist_reveal(&ctrl.tree_state.vlist, &ctrl.tree_state.scroll, i32(pinned_row_idx))
	}

	out := wdg.tree(ctx, ui.key_from(key, "tree"), &ctrl.tree_state, views[:], sty)
	ctrl.tree_hover_node = out.hovered_id > 0 ? i32(out.hovered_id - 1) : -1
	if out.toggled_id > 0 {
		idx := i32(out.toggled_id - 1)
		if idx >= 0 && int(idx) < len(tr.nodes) {
			id_set_toggle(&ctrl.tree_expanded, idx)
		}
	}
	if out.selected_id > 0 {
		idx := i32(out.selected_id - 1)
		if idx >= 0 && int(idx) < len(tr.nodes) {
			ctrl.pinned_node = idx
			ctrl.pinned_key = tr.nodes[idx].key
		}
	}
}

// node_details renders clickable ancestor breadcrumbs, visual box-model diagram,
// and structured layout/sizing metadata for the pinned node in `tr`.
node_details :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, tr: ^ui.Frame_Tree, scale: f32, actions: Panel_Actions = {}) {
	if tr == nil || ctrl.pinned_node < 0 || int(ctrl.pinned_node) >= len(tr.nodes) {
		wdg.text(ctx, "Use Pick (Ctrl+Shift+C) or select a node in Tree.", .Caption)
		return
	}
	idx := ctrl.pinned_node
	n := tr.nodes[idx]
	rc := tr.rects[idx]
	al := ui.frame_allocator(ctx)
	inv_s := scale > 0 ? 1.0 / scale : 1.0
	theme := wdg.current_theme(ctx)

	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8)}) {
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
			if n.parent >= 0 {
				if icon_button(ctx, ui.key_from(key, "parent"), .Parent_Up, "Select parent node", false, 0, false, 22, ctrl, .Below) {
					ctrl.pinned_node = n.parent
					ctrl.pinned_key = tr.nodes[n.parent].key
				}
			}
			if ui.selection_area_scope(ctx, ui.Options{
				key            = ui.key_from(key, "hdr_sel"),
				width          = ui.sizing_fill(1),
				height         = ui.sizing_fit(),
				sel_color      = theme.colors.selection,
				sel_text_color = theme.colors.on_selection,
			}) {
				_ = ui.label(ctx, format_node_label(tr, idx, al), ui.Options{
					key            = ui.key_from(key, "hdr_lbl"),
					width          = ui.sizing_fill(1),
					font           = theme.fonts.body,
					font_size      = ui.dp(ctx, theme.text.body),
					text_color     = theme.colors.on_surface,
					sel_color      = theme.colors.selection,
					sel_text_color = theme.colors.on_selection,
					wrap           = .None,
					ellipsize      = true,
					max_lines      = 1,
				})
			}
		}

		// Clickable ancestor breadcrumb strip.
		chain: [8]i32
		clen := 0
		cur := idx
		for cur >= 0 && int(cur) < len(tr.nodes) && clen < len(chain) {
			chain[clen] = cur
			clen += 1
			cur = tr.nodes[cur].parent
		}
		if clen > 1 {
			if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2), cross = .Center, clip = .Local}) {
				for k := clen - 1; k >= 0; k -= 1 {
					anc := chain[k]
					is_self := anc == idx
					bk := ui.key_from_i(key, "bc", u64(anc))
					sig := ui.signal(ctx, bk)
					if !is_self && sig.hovering { ui.cursor_request(ctx, .Hand) }
					if !is_self && sig.left_clicked {
						ctrl.pinned_node = anc
						ctrl.pinned_key = tr.nodes[anc].key
					}
					bg := is_self ? wdg.with_alpha(theme.colors.accent, 34) : (sig.hovering ? wdg.with_alpha(theme.colors.on_surface, 20) : 0)
					if ui.row_scope(ctx, ui.Options{
						key       = bk,
						width     = ui.sizing_fit(),
						height    = ui.sizing_fit(),
						pad       = ui.dp_inset(ctx, 4, 1, 4, 1),
						bg        = bg,
						radius    = ui.dp(ctx, 3),
						clickable = !is_self,
					}) {
						_ = ui.label(ctx, format_node_short(tr, anc, al), ui.Options{
							font       = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
							font_size  = ui.dp(ctx, 10),
							text_color = is_self ? theme.colors.accent : theme.colors.on_surface_dim,
							wrap       = .None,
							no_select  = true,
						})
					}
					if k > 0 {
						_ = ui.label(ctx, "›", ui.Options{
							font       = theme.fonts.body,
							font_size  = ui.dp(ctx, 10),
							text_color = theme.colors.on_surface_faint,
							wrap       = .None,
							no_select  = true,
						})
					}
				}
			}
		}

		bd := new(Box_Diagram_Data, al)
		bd.w = f32(rc.w)
		bd.h = f32(rc.h)
		if cp, has_c := find_container_params(tr, idx); has_c {
			bd.pad_l = f32(cp.pad_left)
			bd.pad_t = f32(cp.pad_top)
			bd.pad_r = f32(cp.pad_right)
			bd.pad_b = f32(cp.pad_bottom)
		}
		if wd := ui.node_walk_decor(tr, idx); wd != nil {
			bd.border_w = f32(wd.border_w)
		}
		bd.font = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
		bd.font_sz = ui.dp(ctx, 10)
		bd.bg = theme.colors.field
		bd.text_col = theme.colors.on_surface
		_ = ui.custom_draw(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 104)),
			hit    = .Ignore,
		}, box_diagram_draw, bd)

		hdr := tr.decl[idx].header
		wk := ui.Sizing_Kind(hdr & 7)
		hk := ui.Sizing_Kind((hdr >> 3) & 7)
		lk := ui.Layout_Kind((hdr >> 17) & 7)
		hm := ui.Hit_Mode((hdr >> 13) & 3)
		cm := ui.Clip_Mode((hdr >> 15) & 3)
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			if ui.node_flag(&n, .Floating)  { status_chip(ctx, "float", theme.colors.info) }
			if cm != .None                  { status_chip(ctx, fmt.aprintf("clip:%v", cm, allocator = al), theme.colors.warn) }
			if ui.node_flag(&n, .Hidden)    { status_chip(ctx, "hidden", theme.colors.error) }
			if ui.node_flag(&n, .Disabled)  { status_chip(ctx, "disabled", theme.colors.on_surface_faint) }
			if ui.node_flag(&n, .Focusable) { status_chip(ctx, "focusable", theme.colors.ok) }
		}

		if ui.selection_area_scope(ctx, ui.Options{
			key            = ui.key_from(key, "props_sel"),
			width          = ui.sizing_fill(1),
			height         = ui.sizing_fit(),
			bg             = theme.colors.surface,
			border         = theme.colors.border,
			border_w       = 1,
			radius         = ui.dp(ctx, 5),
			pad            = ui.dp_inset(ctx, 8, 6, 8, 6),
			sel_color      = theme.colors.selection,
			sel_text_color = theme.colors.on_selection,
		}) {
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4)}) {
				prop_row(ctx, "Bounds", fmt.aprintf("(%.0f, %.0f)  %.0f × %.0f px", f32(rc.x), f32(rc.y), f32(rc.w), f32(rc.h), allocator = al), ui.key_from(key, "p_b"))
				prop_row(ctx, "DP Size", fmt.aprintf("%.1f × %.1f dp  (z=%d)", f32(rc.w) * inv_s, f32(rc.h) * inv_s, tr.zs[idx], allocator = al), ui.key_from(key, "p_dp"))
				prop_row(ctx, "Identity", fmt.aprintf("#%d  key=0x%X", idx, n.key, allocator = al), ui.key_from(key, "p_id"))
				prop_row(ctx, "Sizing", fmt.aprintf("%v × %v  (%v)", wk, hk, lk, allocator = al), ui.key_from(key, "p_sz"))
				prop_row(ctx, "Hit / Clip", fmt.aprintf("%v / %v", hm, cm, allocator = al), ui.key_from(key, "p_hc"))
				if cp, has_c := find_container_params(tr, idx); has_c {
					prop_row(ctx, "Container", fmt.aprintf("gap=%.0f  children=%d", f32(cp.gap), cp.child_count, allocator = al), ui.key_from(key, "p_ct"))
				}
				if dbg, has_d := ui.debug_node_find(tr, idx); has_d && len(dbg.loc.file_path) > 0 {
					prop_row(ctx, "Source", fmt.aprintf("%s:%d", filepath.base(dbg.loc.file_path), dbg.loc.line, allocator = al), ui.key_from(key, "p_src"))
					if actions.open_source != nil {
						if wdg.button(ctx, ui.key_from(key, "open_src"), "Open in Editor", .Secondary) {
							actions.open_source(actions.user, dbg.loc.file_path, dbg.loc.line)
						}
					}
				}
			}
		}
	}
}


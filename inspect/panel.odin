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

@(private = "file")
id_set_contains :: proc(set: []i32, v: i32) -> bool {
	for x in set {
		if x == v { return true }
	}
	return false
}

@(private = "file")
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

@(private = "file")
panel_divider :: proc(ctx: ^ui.Context) {
	theme := wdg.current_theme(ctx)
	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(1),
		bg     = wdg.with_alpha(theme.colors.border_raised, 140),
		hit    = .Ignore,
	})
}

@(private = "file")
v_divider :: proc(ctx: ^ui.Context, h_dp: f32 = 16) {
	theme := wdg.current_theme(ctx)
	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fixed(1),
		height = ui.sizing_fixed(ui.dp(ctx, h_dp)),
		bg     = wdg.with_alpha(theme.colors.border_raised, 150),
		hit    = .Ignore,
	})
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

// --- Pass breakdown bar (Profile tab) ---------------------------------------

@(private = "file")
Pass_Bar_Draw :: struct {
	vals:   [5]f32, // build, measure, solve, emit, render (ms)
	colors: [5]ui.Packed_Color,
	bg:     ui.Packed_Color,
	border: ui.Packed_Color,
}

@(private = "file")
pass_bar_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Pass_Bar_Draw)user
	rad := [4]f32{4, 4, 4, 4}
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), rad, ui.linear(d.border), 1)
	tot: f32 = 0
	for v in d.vals { tot += max(v, 0) }
	if tot <= 0 { return }
	x := ui.Px(2)
	inner_w := max(vp.w - 4, 1)
	h := max(vp.h - 4, 1)
	for v, i in d.vals {
		if v <= 0 { continue }
		w := max(inner_w * ui.Px(v / tot), 2)
		if x + w > vp.w - 2 { w = max(vp.w - 2 - x, 1) }
		ui.dl_rect(dl, {x, 2, w, h}, ui.linear(d.colors[i]), {2, 2, 2, 2})
		x += w + 1
		if x >= vp.w - 2 { break }
	}
}

// --- Live vector thumbnail preview (Capture tab) ----------------------------

@(private = "file")
Frame_Preview_Data :: struct {
	has_tex:     bool,
	tex:         ui.Texture_Id,
	tex_w, tex_h: i32,
	cmds:        ^r.CmdList,
	src_w:       f32,
	src_h:       f32,
	has_ptr:     bool,
	ptr:         ui.Vec2,
	ptr_pressed: bool,
	badge_left:  string,
	badge_right: string,
	bg:          ui.Packed_Color,
	border:      ui.Packed_Color,
	accent:      ui.Packed_Color,
	font:        t.Font_Id,
	font_sz:     ui.Px,
	empty_text:  string,
}

@(private = "file")
frame_preview_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Frame_Preview_Data)user
	rad := [4]f32{6, 6, 6, 6}
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), rad, ui.linear(d.border), 1)

	if (!d.has_tex && (d.cmds == nil || len(d.cmds.cmds) == 0)) || d.src_w <= 0 || d.src_h <= 0 {
		msg := len(d.empty_text) > 0 ? d.empty_text : "No captured frame — interact with the app while recording"
		tw := ui.Px(f32(len(msg)) * f32(d.font_sz) * 0.58)
		ui.dl_text(dl, {max((vp.w - tw) * 0.5, 8), vp.h * 0.5 - 6}, msg, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(140, 150, 170, 200)))
		return
	}

	pad := ui.Px(2)
	avail_w := max(f32(vp.w - 2 * pad), 1)
	avail_h := max(f32(vp.h - 2 * pad), 1)
	sc := min(avail_w / d.src_w, avail_h / d.src_h)
	dw := d.src_w * sc
	dh := d.src_h * sc
	ox := f32(pad) + (avail_w - dw) * 0.5
	oy := f32(pad) + (avail_h - dh) * 0.5
	dst_rc := ui.Rect{ui.Px(ox), ui.Px(oy), ui.Px(dw), ui.Px(dh)}

	if d.has_tex && d.tex_w > 0 && d.tex_h > 0 {
		ui.dl_texture(dl, d.tex, dst_rc, {0, 0, ui.Px(d.tex_w), ui.Px(d.tex_h)}, {1, 1, 1, 1}, .Linear)
		ui.dl_rect_stroke(dl, dst_rc, ui.linear(ui.pack_srgb8(70, 82, 104, 150)), 1, {3, 3, 3, 3})
	} else if d.cmds != nil {
		// Headless fallback when no GPU/software backend is attached.
		ui.dl_rect(dl, dst_rc, ui.linear(ui.pack_srgb8(14, 17, 23, 255)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(60, 70, 90, 120)), 1)
		limit := min(len(d.cmds.cmds), 320)
		for i in 0 ..< limit {
			c := d.cmds.cmds[i]
			rx := ox + c.rect[0] * sc
			ry := oy + c.rect[1] * sc
			rw := c.rect[2] * sc
			rh := c.rect[3] * sc
			if rw < 0.75 || rh < 0.75 { continue }
			if rx + rw < ox || ry + rh < oy || rx > ox + dw || ry > oy + dh { continue }
			m_rc := ui.Rect{ui.Px(rx), ui.Px(ry), ui.Px(rw), ui.Px(rh)}
			if c.tag == .Rect && c.payload >= 0 && int(c.payload) < len(d.cmds.rects) {
				rp := d.cmds.rects[c.payload]
				if rp.fill.a > 0.02 || rp.border.a > 0.02 {
					mr := clamp(rp.radius_tl * sc, 0, min(rw, rh) * 0.5)
					bw := rp.border_w > 0 ? max(rp.border_w * sc, 0.75) : 0
					ui.dl_rect(dl, m_rc, rp.fill, {mr, mr, mr, mr}, rp.border, bw)
				}
			}
		}
	}

	if d.has_ptr {
		px := ui.Px(ox + f32(d.ptr.x) * sc)
		py := ui.Px(oy + f32(d.ptr.y) * sc)
		pcol := d.ptr_pressed ? ui.linear(ui.pack_srgb8(248, 113, 113, 255)) : ui.linear(ui.pack_srgb8(56, 189, 248, 255))
		ui.dl_circle_stroke(dl, {px, py}, 5, pcol, 1.4)
		ui.dl_circle(dl, {px, py}, 2.2, pcol)
	}

	if len(d.badge_left) > 0 {
		tw := ui.Px(f32(len(d.badge_left)) * f32(d.font_sz) * 0.60 + 12)
		th := d.font_sz + 6
		ui.dl_rect(dl, {8, 8, tw, th}, ui.linear(ui.pack_srgb8(16, 20, 28, 224)), {3, 3, 3, 3}, ui.linear(d.accent), 1)
		ui.dl_text(dl, {14, 10}, d.badge_left, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(240, 244, 250, 255)))
	}
	if len(d.badge_right) > 0 {
		tw := ui.Px(f32(len(d.badge_right)) * f32(d.font_sz) * 0.60 + 12)
		th := d.font_sz + 6
		rx := max(vp.w - tw - 8, ui.Px(8))
		ui.dl_rect(dl, {rx, 8, tw, th}, ui.linear(ui.pack_srgb8(16, 20, 28, 224)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(90, 100, 120, 180)), 1)
		ui.dl_text(dl, {rx + 6, 10}, d.badge_right, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(220, 226, 236, 255)))
	}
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

// profile_panel renders pass timing summary, breakdown bar, span filter,
// depth-fitted interactive flame graph, selected-span card, and clickable
// Top Spans breakdown (zero empty dead space).
profile_panel :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, tr: ^ui.Frame_Tree, timings: ui.Pass_Timings_Us) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	pal := theme.colors.chart_palette
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body

	b_ms := f32(timings.build_us) / 1000.0
	m_ms := f32(timings.measure_us) / 1000.0
	s_ms := f32(timings.solve_us) / 1000.0
	e_ms := f32(timings.emit_us) / 1000.0
	r_ms := f32(timings.render_us + timings.present_us) / 1000.0
	tot_ms := b_ms + m_ms + s_ms + e_ms + r_ms

	pass_color :: proc(p: ui.Profile_Pass, pal: [8]ui.Packed_Color) -> ui.Packed_Color {
		switch p {
		case .Build:   return pal[0]
		case .Measure: return pal[1]
		case .Solve:   return pal[2]
		case .Emit:    return pal[3]
		case .Render:  return pal[4]
		case .Present: return pal[5]
		case .User:    return pal[6]
		}
		return pal[6]
	}

	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = ui.dp(ctx, 6)}) {
		// Summary header.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
			wdg.text(ctx, fmt.aprintf("Frame %.2f ms", tot_ms, allocator = al), .Body)
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			budget_col := tot_ms > 16.67 ? theme.colors.error : (tot_ms > 8.33 ? theme.colors.warn : theme.colors.ok)
			status_chip(ctx, tot_ms > 16.67 ? "OVER 16.7ms" : "60fps OK", budget_col)
		}

		// Stacked pass breakdown bar.
		pbd := new(Pass_Bar_Draw, al)
		pbd.vals = {b_ms, m_ms, s_ms, e_ms, r_ms}
		pbd.colors = {pal[0], pal[1], pal[2], pal[3], pal[4]}
		pbd.bg = theme.colors.field
		pbd.border = theme.colors.border
		_ = ui.custom_draw(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 10)),
			hit    = .Ignore,
		}, pass_bar_draw, pbd)

		// Clean dot-legend row.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center, clip = .Local}) {
			names := [5]string{"Build", "Meas", "Solve", "Emit", "Render"}
			vals := [5]f32{b_ms, m_ms, s_ms, e_ms, r_ms}
			for i in 0 ..< 5 {
				if ui.row_scope(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center}) {
					_ = ui.box(ctx, ui.Options{
						width  = ui.sizing_fixed(ui.dp(ctx, 6)),
						height = ui.sizing_fixed(ui.dp(ctx, 6)),
						bg     = pal[i],
						radius = ui.dp(ctx, 3),
					})
					_ = ui.label(ctx, fmt.aprintf("%s %.2f", names[i], vals[i], allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.on_surface_dim,
						wrap       = .None,
						no_select  = true,
					})
				}
			}
		}

		// Span filter + reset-zoom button.
		is_zoomed := ctrl.flame_state.zoom_span != nil || ctrl.flame_state.custom_zoom
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			f_opts := wdg.text_input_default()
			f_opts.placeholder = "Filter spans… (wheel zoom · drag pan · dbl-click reset)"
			_ = wdg.text_input(ctx, ui.key_from(key, "flt"), ui.Options{
				width  = ui.sizing_fill(1),
				height = ui.sizing_fixed(ui.dp(ctx, 24)),
			}, f_opts, &ctrl.flame_filter)
			if is_zoomed {
				if icon_button(ctx, ui.key_from(key, "rz"), .Reset_Zoom, "Reset flame graph zoom (Esc)", true, theme.colors.accent, false, 24, ctrl) {
					ctrl.flame_state.zoom_span = nil
					ctrl.flame_state.custom_zoom = false
				}
			}
		}

		// Depth-fitted interactive flame graph (no giant empty void below spans!).
		fg_ideal := wdg.flame_graph_ideal_height(ctx, tr, &ctrl.flame_state)
		fg_h := clamp(fg_ideal, ui.dp(ctx, 88), ui.dp(ctx, 260))
		fg_out := wdg.flame_graph(ctx, ui.key_from(key, "fg"), &ctrl.flame_state, tr, &ctrl.selected_span, wdg.Flame_Graph_Opts{
			filter        = string(ctrl.flame_filter.text[:]),
			zoomable      = true,
			hover_tooltip = true,
			height        = fg_h,
		})

		// Compute total frame span duration for percentages.
		frame_tot_us: f64 = 0
		if tr != nil {
			for &sp in tr.profile_spans {
				end_us := f64(sp.start_us) + f64(sp.dur_us)
				if end_us > frame_tot_us { frame_tot_us = end_us }
			}
		}
		if frame_tot_us <= 0 { frame_tot_us = max(f64(tot_ms) * 1000.0, 1.0) }

		// Selected span detail card (selectable).
		if tr != nil && ctrl.selected_span >= 0 && int(ctrl.selected_span) < len(tr.profile_spans) {
			sp := &tr.profile_spans[ctrl.selected_span]
			nm := ui.profile_span_name(tr, sp)
			child_sum: u64 = 0
			for i in 0 ..< len(tr.profile_spans) {
				if tr.profile_spans[i].parent == ctrl.selected_span {
					child_sum += u64(tr.profile_spans[i].dur_us)
				}
			}
			self_us := u64(sp.dur_us) > child_sum ? u32(u64(sp.dur_us) - child_sum) : 0
			pct := (f64(sp.dur_us) / frame_tot_us) * 100.0
			if ui.selection_area_scope(ctx, ui.Options{
				key            = ui.key_from(key, "sp_sel"),
				width          = ui.sizing_fill(1),
				height         = ui.sizing_fit(),
				bg             = theme.colors.surface,
				border         = wdg.with_alpha(theme.colors.accent, 120),
				border_w       = 1,
				radius         = ui.dp(ctx, 5),
				pad            = ui.dp_inset(ctx, 8, 6, 8, 6),
				sel_color      = theme.colors.selection,
				sel_text_color = theme.colors.on_selection,
			}) {
				if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3)}) {
					if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
						_ = ui.box(ctx, ui.Options{
							width  = ui.sizing_fixed(ui.dp(ctx, 7)),
							height = ui.sizing_fixed(ui.dp(ctx, 7)),
							bg     = pass_color(sp.pass, pal),
							radius = ui.dp(ctx, 3.5),
						})
						_ = ui.label(ctx, nm, ui.Options{
							key            = ui.key_from(key, "sp_nm"),
							width          = ui.sizing_fill(1),
							font           = mono,
							font_size      = ui.dp(ctx, 11),
							text_color     = theme.colors.on_surface,
							sel_color      = theme.colors.selection,
							sel_text_color = theme.colors.on_selection,
							wrap           = .None,
							ellipsize      = true,
							max_lines      = 1,
						})
						status_chip(ctx, fmt.aprintf("%.1f%%", pct, allocator = al), pass_color(sp.pass, pal))
					}
					prop_row(ctx, "Total / Self", fmt.aprintf("%.3f ms  /  %.3f ms  (%d µs)",
						f64(sp.dur_us) / 1000.0, f64(self_us) / 1000.0, sp.dur_us, allocator = al), ui.key_from(key, "sp_ts"))
					prop_row(ctx, "Window", fmt.aprintf("%.2f → %.2f ms  (pass=%v)",
						f64(sp.start_us) / 1000.0, f64(sp.start_us + sp.dur_us) / 1000.0, sp.pass, allocator = al), ui.key_from(key, "sp_win"))
					if sp.loc.line > 0 && len(sp.loc.file_path) > 0 {
						prop_row(ctx, "Source", fmt.aprintf("%s:%d", filepath.base(sp.loc.file_path), sp.loc.line, allocator = al), ui.key_from(key, "sp_src"))
					}
				}
			}
		}

		// Top Spans breakdown (fills remaining vertical space cleanly; click selects, dbl-click zooms).
		if tr != nil && len(tr.profile_spans) > 0 {
			flt_str := string(ctrl.flame_filter.text[:])
			flt_low := len(flt_str) > 0 ? strings.to_lower(flt_str, al) : ""
			MAX_TOP :: 24
			top_idx: [MAX_TOP]i32
			top_cnt := 0
			for i in 0 ..< len(tr.profile_spans) {
				sp := &tr.profile_spans[i]
				if sp.dur_us == 0 { continue }
				if len(flt_low) > 0 {
					nm_low := strings.to_lower(ui.profile_span_name(tr, sp), al)
					if !strings.contains(nm_low, flt_low) { continue }
				}
				// Insertion sort into top-MAX_TOP by descending dur_us (zero heap alloc).
				pos := top_cnt
				for pos > 0 && tr.profile_spans[top_idx[pos - 1]].dur_us < sp.dur_us {
					if pos < MAX_TOP { top_idx[pos] = top_idx[pos - 1] }
					pos -= 1
				}
				if pos < MAX_TOP {
					top_idx[pos] = i32(i)
					if top_cnt < MAX_TOP { top_cnt += 1 }
				}
			}

			if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
				_ = ui.label(ctx, "TOP SPANS", ui.Options{
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = theme.colors.on_surface_faint,
					wrap       = .None,
					no_select  = true,
				})
				ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
				if is_zoomed {
					_ = ui.label(ctx, fmt.aprintf("View %.2f–%.2f ms", fg_out.zoom_lo_us / 1000.0, fg_out.zoom_hi_us / 1000.0, allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.accent,
						wrap       = .None,
						no_select  = true,
					})
				} else {
					_ = ui.label(ctx, fmt.aprintf("%d spans", len(tr.profile_spans), allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.on_surface_faint,
						wrap       = .None,
						no_select  = true,
					})
				}
			}

			sopts := ui.Scroll_Opts{
				key    = ui.key_from(key, "top_scr"),
				width  = ui.sizing_fill(1),
				height = ui.sizing_fill(1),
				axes   = {.Y},
			}
			sp_pnl := ui.scroll_begin(ctx, sopts, &ctrl.profile_scroll)
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}) {
				for ti in 0 ..< top_cnt {
					idx := top_idx[ti]
					sp := &tr.profile_spans[idx]
					nm := ui.profile_span_name(tr, sp)
					rk := ui.key_from_i(key, "ts", u64(idx))
					rsig := ui.signal(ctx, rk)
					is_sel := ctrl.selected_span == idx
					if rsig.hovering { ui.cursor_request(ctx, .Hand) }
					if rsig.double_clicked {
						ctrl.selected_span = idx
						ctrl.flame_state.zoom_span = idx
						ctrl.flame_state.custom_zoom = false
					} else if rsig.left_clicked {
						ctrl.selected_span = idx
					}
					row_bg := is_sel ? wdg.with_alpha(theme.colors.accent, 34) : (rsig.hovering ? wdg.with_alpha(theme.colors.on_surface, 16) : 0)
					pct := (f64(sp.dur_us) / frame_tot_us) * 100.0
					if ui.row_scope(ctx, ui.Options{
						key       = rk,
						width     = ui.sizing_fill(1),
						height    = ui.sizing_fixed(ui.dp(ctx, 22)),
						pad       = ui.dp_inset(ctx, 6, 0, 6, 0),
						gap       = ui.dp(ctx, 6),
						bg        = row_bg,
						radius    = ui.dp(ctx, 4),
						clickable = true,
						cross     = .Center,
					}) {
						_ = ui.box(ctx, ui.Options{
							width  = ui.sizing_fixed(ui.dp(ctx, 6)),
							height = ui.sizing_fixed(ui.dp(ctx, 6)),
							bg     = pass_color(sp.pass, pal),
							radius = ui.dp(ctx, 3),
							hit    = .Ignore,
						})
						_ = ui.label(ctx, nm, ui.Options{
							width      = ui.sizing_fill(1),
							font       = mono,
							font_size  = ui.dp(ctx, 11),
							text_color = is_sel ? theme.colors.on_surface : theme.colors.on_surface_dim,
							wrap       = .None,
							ellipsize  = true,
							max_lines  = 1,
							no_select  = true,
							hit        = .Ignore,
						})
						dur_lbl := sp.dur_us >= 1000 ? fmt.aprintf("%.2fms", f64(sp.dur_us) / 1000.0, allocator = al) : fmt.aprintf("%dµs", sp.dur_us, allocator = al)
						_ = ui.label(ctx, dur_lbl, ui.Options{
							width      = ui.sizing_fixed(ui.dp(ctx, 54)),
							font       = mono,
							font_size  = ui.dp(ctx, 10),
							text_color = theme.colors.on_surface,
							wrap       = .None,
							no_select  = true,
							hit        = .Ignore,
						})
						_ = ui.label(ctx, fmt.aprintf("%4.1f%%", pct, allocator = al), ui.Options{
							width      = ui.sizing_fixed(ui.dp(ctx, 38)),
							font       = mono,
							font_size  = ui.dp(ctx, 10),
							text_color = theme.colors.on_surface_faint,
							wrap       = .None,
							no_select  = true,
							hit        = .Ignore,
						})
					}
				}
			}
			ui.scrollbar_thumb(ctx, sopts, &ctrl.profile_scroll, true)
			ui.scroll_end(ctx, sopts, &ctrl.profile_scroll, sp_pnl)
		}
	}
}

// input_monitor renders structured cards for wake, pointer, modifiers, focus, and claimant.
input_monitor :: proc(ctx: ^ui.Context, input: Panel_Input, wake: ui.Wake_Reason) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	IN_KEY :: u64(0x1A59EC75)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8)}) {
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			status_chip(ctx, "CTRL", theme.colors.accent, (input.mods & ui.Mods_Ctrl) != 0)
			status_chip(ctx, "SHIFT", theme.colors.accent, (input.mods & ui.Mods_Shift) != 0)
			status_chip(ctx, "ALT", theme.colors.accent, (input.mods & ui.Mods_Alt) != 0)
			status_chip(ctx, "SUPER", theme.colors.accent, (input.mods & ui.Mods_Super) != 0)
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			if input.grab_active { status_chip(ctx, "GRAB", theme.colors.warn) }
			if input.pointer_locked { status_chip(ctx, "LOCKED", theme.colors.error) }
		}

		if ui.selection_area_scope(ctx, ui.Options{
			key            = ui.key_from(IN_KEY, "sel"),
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
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
				prop_row(ctx, "Wake", fmt.aprintf("%v", wake, allocator = al), ui.key_from(IN_KEY, "wake"))
				prop_row(ctx, "Pointer", fmt.aprintf("(%.1f, %.1f)  cursor=%v", f32(input.mouse.x), f32(input.mouse.y), input.cursor_shape, allocator = al), ui.key_from(IN_KEY, "ptr"))
				prop_row(ctx, "Focus", fmt.aprintf("0x%X  (prev 0x%X)", input.focus_id, input.focus_id_prev, allocator = al), ui.key_from(IN_KEY, "foc"))
				prop_row(ctx, "Claimant", fmt.aprintf("0x%X  seq=%d", input.claimant_key, input.claimant_seq, allocator = al), ui.key_from(IN_KEY, "clm"))
			}
		}
	}
}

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

@(private = "file")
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

@(private = "file")
nearest_thumb_keyframe :: proc(slots: []Capture_Slot_Meta, target: i32, every_ms: i64) -> i32 {
	n := i32(len(slots))
	if n == 0 || target < 0 || target >= n { return -1 }
	step_ms := every_ms > 0 ? every_ms : 5_000
	t_target := slots[target].now_ms
	best_i: i32 = 0
	best_dt := abs(t_target - slots[0].now_ms)
	last_kf_t := slots[0].now_ms
	for i := i32(1); i < n; i += 1 {
		if slots[i].now_ms - last_kf_t < step_ms { continue }
		last_kf_t = slots[i].now_ms
		dt := abs(t_target - slots[i].now_ms)
		if dt < best_dt {
			best_dt = dt
			best_i = i
		}
	}
	return best_i
}

// capture_scrubber renders a responsive, scrollable Capture panel with a true
// rendered-image thumbnail preview (aspect-matched to panel width/height with
// zero wasted side letterboxing), transport/record bar, scrollable timeline,
// and bottom frame telemetry card.
capture_scrubber :: proc(
	ctrl: ^Controller,
	ctx: ^ui.Context,
	key: u64,
	actions: Panel_Actions = {},
	fallback_w: f32 = 0,
	fallback_h: f32 = 0,
	avail_w: ui.Px = 0,
	avail_h: ui.Px = 0,
) {
	al := ui.frame_allocator(ctx)
	n := len(ctrl.capture.slots)
	theme := wdg.current_theme(ctx)

	inner_w := avail_w > 0 ? avail_w : ui.dp(ctx, 420)
	inner_h := avail_h > 0 ? avail_h : ui.dp(ctx, 420)

	// Build timeline samples & tracks.
	samples := make([]Timeline_Sample, n, al)
	b_vals := make([]f32, n, al)
	l_vals := make([]f32, n, al)
	r_vals := make([]f32, n, al)
	// Mark 5s keyframe ticks on the timeline filmstrip.
	kf_step_ms := ctrl.capture.cfg.thumbs.every_ms > 0 ? ctrl.capture.cfg.thumbs.every_ms : 5_000
	last_kf_ms: i64 = n > 0 ? ctrl.capture.slots[0].now_ms : 0
	for sl, i in ctrl.capture.slots {
		evs: bit_set[Timeline_Event; u8]
		if .Has_Press in sl.event_flags { evs |= {.Press} }
		if .Has_Key in sl.event_flags { evs |= {.Key} }
		if .Has_Wheel in sl.event_flags { evs |= {.Wheel} }
		if .Has_Text in sl.event_flags { evs |= {.Text} }
		is_kf := (i == 0) || (sl.now_ms - last_kf_ms >= kf_step_ms)
		if is_kf { last_kf_ms = sl.now_ms }
		samples[i] = Timeline_Sample{
			now_ms        = sl.now_ms,
			frame_dt_ms   = sl.frame_dt_ms,
			events        = evs,
			has_thumbnail = sl.has_thumb || is_kf,
		}
		b_vals[i] = f32(sl.timings.build_us) / 1000.0
		l_vals[i] = f32(sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us) / 1000.0
		r_vals[i] = f32(sl.timings.render_us + sl.timings.present_us) / 1000.0
	}
	tracks := [?]Timeline_Track{
		{label = "Build", values = b_vals},
		{label = "Layout/Emit", values = l_vals},
		{label = "Render", values = r_vals},
	}

	// Resolve which slot to inspect (hovered on timeline when not panning, scrubbed, or newest).
	preview_slot := ctrl.scrub_index >= 0 ? ctrl.scrub_index : i32(n - 1)
	is_panning_tl := timeline_is_panning(&ctrl.timeline_state)
	is_hover_preview := !is_panning_tl && ctrl.hover_timeline_slot >= 0 && int(ctrl.hover_timeline_slot) < n
	disp_slot := is_hover_preview ? ctrl.hover_timeline_slot : preview_slot

	preview_cmds: ^r.CmdList = nil
	preview_seq: u64 = 0
	preview_w: f32 = fallback_w > 0 ? fallback_w : 800
	preview_h: f32 = fallback_h > 0 ? fallback_h : 600
	preview_has_ptr := false
	preview_ptr := ui.Vec2{}
	preview_pressed := false
	badge_l := ""
	badge_r := ""

	// Snap thumbnail rasterization to the nearest 5s keyframe so sweeping across
	// hundreds of frames stays 0ms (cached GPU texture) while telemetry shows exact disp_slot.
	thumb_slot := nearest_thumb_keyframe(ctrl.capture.slots[:], disp_slot, kf_step_ms)

	if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
		src_slot := thumb_slot >= 0 ? thumb_slot : disp_slot
		dec_ptr: ^Decoded_Frame = nil
		if actions.capture_preview_slot != nil {
			// Remote capture mirror has metadata only; target renders preview
			// frames through the capture_preview_slot hook.
		} else if src_slot == ctrl.decoded_slot {
			dec_ptr = &ctrl.decoded
		} else {
			if ctrl.hover_decoded_slot != src_slot {
				if capture_decode_slot(&ctrl.capture, int(src_slot), &ctrl.hover_decoded) {
					ctrl.hover_decoded_slot = src_slot
				}
			}
			if ctrl.hover_decoded_slot == src_slot {
				dec_ptr = &ctrl.hover_decoded
			}
		}
		if dec_ptr != nil {
			preview_cmds = &dec_ptr.cmds
			preview_seq = dec_ptr.frame_seq
			if dec_ptr.avail.x > 0 && dec_ptr.avail.y > 0 {
				preview_w = f32(dec_ptr.avail.x)
				preview_h = f32(dec_ptr.avail.y)
			}
			for ev in dec_ptr.events {
				#partial switch ev.kind {
				case .Move, .Press, .Release, .Wheel:
					preview_has_ptr = true
					preview_ptr = ev.pos
					if ev.kind == .Press { preview_pressed = true }
				}
			}
		}
		sl := ctrl.capture.slots[disp_slot]
		tot_ms := f64(sl.timings.build_us + sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us + sl.timings.render_us + sl.timings.present_us) / 1000.0
		if src_slot != disp_slot {
			badge_l = fmt.aprintf("#%d / %d (kf #%d)", disp_slot + 1, n, src_slot + 1, allocator = al)
		} else {
			badge_l = is_hover_preview ? fmt.aprintf("HOVER #%d / %d", disp_slot + 1, n, allocator = al) : fmt.aprintf("FRAME #%d / %d", disp_slot + 1, n, allocator = al)
		}
		badge_r = fmt.aprintf("%.2f ms · %v", tot_ms, sl.wake, allocator = al)
	}

	// Rasterize thumbnail at panel-matched resolution (capped at 720px instead of 1920px
	// to avoid 50-200ms CPU software rasterization stalls on the UI thread during scrub/hover).
	tex_id: ui.Texture_Id
	tex_w, tex_h: i32
	has_tex := false
	remote_preview := actions.capture_preview_slot != nil
	if remote_preview {
		if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
			tex_id, tex_w, tex_h, has_tex = actions.capture_preview_slot(actions.user, disp_slot)
		}
	} else if n > 0 && preview_cmds != nil {
		if is_panning_tl && ctrl.thumb_preview.tex_valid {
			tex_id = ui.Texture_Id{idx = ctrl.thumb_preview.tex.idx, gen = ctrl.thumb_preview.tex.gen}
			tex_w = ctrl.thumb_preview.tex_w
			tex_h = ctrl.thumb_preview.tex_h
			has_tex = true
		} else {
			thumb_max_side := clamp(i32(max(f32(inner_w), 320.0) * 1.25), 320, 720)
			tex_id, tex_w, tex_h, has_tex = thumb_preview_ensure(
				&ctrl.thumb_preview, ctrl.shell, preview_cmds, preview_seq, preview_w, preview_h, thumb_max_side,
			)
		}
	}

	aspect := clamp(preview_h / max(preview_w, 1), f32(0.35), f32(1.8))
	// Wide & short (e.g. Bottom dock): 2-column split (thumbnail left, timeline right).
	wide_split := inner_w >= ui.dp(ctx, 640) && inner_h < ui.dp(ctx, 440)

	pd := new(Frame_Preview_Data, al)
	pd.has_tex = has_tex
	pd.tex = tex_id
	pd.tex_w = tex_w
	pd.tex_h = tex_h
	pd.cmds = preview_cmds
	pd.src_w = preview_w
	pd.src_h = preview_h
	pd.has_ptr = preview_has_ptr
	pd.ptr = preview_ptr
	pd.ptr_pressed = preview_pressed
	pd.badge_left = badge_l
	pd.badge_right = badge_r
	pd.bg = theme.colors.field
	pd.border = is_hover_preview ? theme.colors.info : theme.colors.border_raised
	pd.accent = is_hover_preview ? theme.colors.info : theme.colors.accent
	pd.font = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	pd.font_sz = ui.dp(ctx, 10)
	if remote_preview { pd.empty_text = "Loading captured frame preview…" }

	// Helper closure-less section renderer for transport + timeline + telemetry.
	render_controls :: proc(
		ctrl: ^Controller, ctx: ^ui.Context, key: u64, al: mem.Allocator,
		theme: ^wdg.Theme, n: int, disp_slot: i32,
		samples: []Timeline_Sample, tracks: []Timeline_Track, tl_h: ui.Px,
		actions: Panel_Actions,
	) {
		// Record & Transport bar.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center}) {
			if icon_button(ctx, ui.key_from(key, "rec"), .Record, ctrl.capture.enabled ? "Recording frames — click to pause" : "Start recording frames", ctrl.capture.enabled, theme.colors.error, false, 24, ctrl) {
				panel_action_capture_enabled(ctrl, !ctrl.capture.enabled, actions)
			}
			v_divider(ctx, 14)
			if icon_button(ctx, ui.key_from(key, "play"), ctrl.playing ? .Freeze : .Play, ctrl.playing ? "Pause replay (Space)" : "Play captured frames (Space)", ctrl.playing, 0, n == 0, 24, ctrl) && n > 0 {
				ctrl.playing = !ctrl.playing
				if ctrl.playing {
					ctrl.frozen = true
					if ctrl.scrub_index < 0 || ctrl.scrub_index >= i32(n - 1) {
						ctrl.scrub_index = 0
					}
					ctrl.last_step_ms = ctx.now_ms
					ctrl.play_accum_ms = 0
				}
			}
			if icon_button(ctx, ui.key_from(key, "pevt"), .Prev_Event, "Previous input event (Shift+←)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				for i := cur - 1; i >= 0; i -= 1 {
					if ctrl.capture.slots[i].event_flags != {} {
						ctrl.scrub_index = i
						ctrl.frozen = true
						ctrl.playing = false
						break
					}
				}
			}
			if icon_button(ctx, ui.key_from(key, "prev"), .Step_Prev, "Previous frame (←)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				ctrl.scrub_index = max(cur - 1, 0)
				ctrl.frozen = true
				ctrl.playing = false
			}
			if icon_button(ctx, ui.key_from(key, "next"), .Step_Next, "Next frame (→)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				ctrl.scrub_index = min(cur + 1, i32(n - 1))
				ctrl.frozen = true
				ctrl.playing = false
			}
			if icon_button(ctx, ui.key_from(key, "nevt"), .Next_Event, "Next input event (Shift+→)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(0) : ctrl.scrub_index
				for i := cur + 1; i < i32(n); i += 1 {
					if ctrl.capture.slots[i].event_flags != {} {
						ctrl.scrub_index = i
						ctrl.frozen = true
						ctrl.playing = false
						break
					}
				}
			}
			spd_key := ui.key_from(key, "spd")
			spd_lbl := "1×"
			if ctrl.play_speed < 0.4 { spd_lbl = "¼×" } else if ctrl.play_speed < 0.8 { spd_lbl = "½×" }
			spd_sig := ui.signal(ctx, spd_key)
			if spd_sig.hovering { controller_tip_hover(ctrl, spd_key, "Cycle playback speed (1× / ½× / ¼×)", .Below) }
			if seg_pill(ctx, spd_key, spd_lbl, ctrl.play_speed < 0.9) {
				if ctrl.play_speed >= 0.9 { ctrl.play_speed = 0.25 } else if ctrl.play_speed < 0.4 { ctrl.play_speed = 0.5 } else { ctrl.play_speed = 1.0 }
			}
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			if timeline_is_zoomed(&ctrl.timeline_state, n) {
				if icon_button(ctx, ui.key_from(key, "rz"), .Reset_Zoom, "Reset timeline zoom (Esc / dbl-click)", true, theme.colors.accent, false, 24, ctrl) {
					timeline_reset_zoom(&ctrl.timeline_state, n)
				}
			}
			if icon_button(ctx, ui.key_from(key, "clr"), .Clear, "Clear capture ring", false, 0, n == 0, 24, ctrl) {
				panel_action_capture_clear(ctrl, actions)
			}
		}

		// Interactive Scrollable/Zoomable Timeline Scrubber.
		cur_idx := ctrl.scrub_index < 0 ? i32(max(n - 1, 0)) : ctrl.scrub_index
		out := timeline_scrubber(ctx, ui.key_from(key, "tl"), &ctrl.timeline_state, &cur_idx, samples, tracks, Timeline_Opts{
			value_unit       = "ms",
			budget           = 16.67,
			idle_gap_ms      = 250,
			height           = tl_h,
			show_dt          = true,
			show_events      = true,
			show_axis        = true,
			show_hover_label = true,
			enable_range     = true,
			zoomable         = true,
			show_thumbnails  = true,
			preview_on_hover = true,
		})
		ctrl.hover_timeline_slot = (out.hover_index >= 0 && int(out.hover_index) < n) ? out.hover_index : -1
		if out.scrub_started {
			ctrl.was_playing = ctrl.playing
			ctrl.playing = false
		}
		if (out.changed || out.scrub_started) && n > 0 {
			ctrl.scrub_index = cur_idx
			ctrl.frozen = true
		}
		if out.scrub_ended && ctrl.was_playing {
			ctrl.playing = true
			ctrl.last_step_ms = ctx.now_ms
			ctrl.play_accum_ms = 0
		}
		if out.activated && n > 0 {
			ctrl.playing = !ctrl.playing
			if ctrl.playing {
				ctrl.frozen = true
				if ctrl.scrub_index < 0 || ctrl.scrub_index >= i32(n - 1) { ctrl.scrub_index = 0 }
				ctrl.last_step_ms = ctx.now_ms
				ctrl.play_accum_ms = 0
			}
		}

		// Bottom Frame Telemetry & Input Events Card.
		if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
			sl := ctrl.capture.slots[disp_slot]
			if ui.column_scope(ctx, ui.Options{
				width    = ui.sizing_fill(1),
				height   = ui.sizing_fit(),
				bg       = theme.colors.surface,
				border   = theme.colors.border,
				border_w = 1,
				radius   = ui.dp(ctx, 5),
				pad      = ui.dp_inset(ctx, 8, 6, 8, 6),
				gap      = ui.dp(ctx, 4),
			}) {
				if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
					if .Has_Press in sl.event_flags { status_chip(ctx, "PRESS", theme.colors.error) }
					if .Has_Key in sl.event_flags   { status_chip(ctx, "KEY", theme.colors.info) }
					if .Has_Wheel in sl.event_flags { status_chip(ctx, "WHEEL", theme.colors.ok) }
					if .Has_Text in sl.event_flags  { status_chip(ctx, "TEXT", theme.colors.warn) }
					if sl.event_flags == {}         { status_chip(ctx, "NO INPUT", theme.colors.on_surface_faint, false) }
					ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
					wdg.text(ctx, fmt.aprintf("Ring %.1f / %.0f MB",
						f64(ctrl.capture.ring.used) / (1024.0 * 1024.0),
						f64(ctrl.capture.cfg.max_bytes) / (1024.0 * 1024.0),
						allocator = al), .Caption)
				}
				if ui.selection_area_scope(ctx, ui.Options{
					key            = ui.key_from(key, "tel_sel"),
					width          = ui.sizing_fill(1),
					height         = ui.sizing_fit(),
					sel_color      = theme.colors.selection,
					sel_text_color = theme.colors.on_selection,
				}) {
					if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4)}) {
						prop_row(ctx, "Timings", fmt.aprintf("B %.2f · L %.2f · R %.2f ms  (dt %.1f ms)",
							f64(sl.timings.build_us) / 1000.0,
							f64(sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us) / 1000.0,
							f64(sl.timings.render_us + sl.timings.present_us) / 1000.0,
							sl.frame_dt_ms, allocator = al), ui.key_from(key, "tel_t"))
						prop_row(ctx, "Storage", fmt.aprintf("%.1f KB compressed (%.1f KB raw) · wake=%v",
							f64(sl.blob_len) / 1024.0, f64(sl.raw_len) / 1024.0, sl.wake, allocator = al), ui.key_from(key, "tel_s"))
					}
				}
			}
		}
	}

	// Scrollable container so short windows never clip Capture content.
	sopts := ui.Scroll_Opts{
		key    = ui.key_from(key, "scroll"),
		width  = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes   = {.Y},
	}
	spanel := ui.scroll_begin(ctx, sopts, &ctrl.capture_scroll)

	if wide_split {
		// Wide/short (Bottom dock): left = aspect-fitted true-image thumbnail, right = controls + timeline.
		thumb_h := clamp(inner_h - ui.dp(ctx, 14), ui.dp(ctx, 130), ui.dp(ctx, 300))
		thumb_w := clamp(thumb_h / ui.Px(aspect), ui.dp(ctx, 160), inner_w * 0.44)
		// Recompute exact aspect-matched height so there are zero side borders.
		thumb_h = clamp(thumb_w * ui.Px(aspect), ui.dp(ctx, 110), thumb_h)
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 10), cross = .Start}) {
			_ = ui.custom_draw(ctx, ui.Options{
				width  = ui.sizing_fixed(thumb_w),
				height = ui.sizing_fixed(thumb_h),
				hit    = .Ignore,
			}, frame_preview_draw, pd)
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6)}) {
				render_controls(ctrl, ctx, key, al, &theme, n, disp_slot, samples, tracks[:], ui.dp(ctx, 145), actions)
			}
		}
	} else {
		// Side-dock / tall window: dedicated full-width thumbnail whose height matches
		// the frame's exact aspect ratio (zero wasted side borders; scrolls on short windows).
		thumb_h := clamp(inner_w * ui.Px(aspect), ui.dp(ctx, 110), max(inner_h * 0.52, ui.dp(ctx, 200)))
		if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8)}) {
			_ = ui.custom_draw(ctx, ui.Options{
				width  = ui.sizing_fill(1),
				height = ui.sizing_fixed(thumb_h),
				hit    = .Ignore,
			}, frame_preview_draw, pd)
			render_controls(ctrl, ctx, key, al, &theme, n, disp_slot, samples, tracks[:], ui.dp(ctx, 160), actions)
		}
	}

	ui.scrollbar_thumb(ctx, sopts, &ctrl.capture_scroll, true)
	ui.scroll_end(ctx, sopts, &ctrl.capture_scroll, spanel)
}

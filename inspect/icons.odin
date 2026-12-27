package inspect

// Inspector icon mapping onto Lucide (`chiib:icons`, compiled via `chiib-icons`
// into pure ui.dl_* draw-list commands) and thin tooltip-aware wrappers around
// `widgets.icon_button`.

import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import wdg "chiib:widgets"
import ico "chiib:icons"

Icon_Kind :: enum u8 {
	Pick,
	Freeze,
	Play,
	Record,
	Dock_Right,
	Dock_Bottom,
	Dock_Left,
	Collapse,
	Expand,
	Expand_All,
	Collapse_All,
	Close,
	Live,
	Step_Prev,
	Step_Next,
	Prev_Event,
	Next_Event,
	Clear,
	Parent_Up,
	Layout_Boxes,
	Settings,
	Reset_Zoom,
	Tab_Tree,
	Tab_Details,
	Tab_Profile,
	Tab_Input,
	Tab_State,
	Tab_Logs,
	Tab_Capture,
	Tab_Network,
}

// icon_kind_to_lucide maps each inspector `Icon_Kind` to its Lucide `chiib:icons.Icon`.
icon_kind_to_lucide :: proc(kind: Icon_Kind) -> ico.Icon {
	switch kind {
	case .Pick:         return .Crosshair
	case .Freeze:       return .Pause
	case .Play:         return .Play
	case .Record:       return .Circle_Dot
	case .Dock_Right:   return .Panel_Right
	case .Dock_Bottom:  return .Panel_Bottom
	case .Dock_Left:    return .Panel_Left
	case .Collapse:     return .Chevron_Down
	case .Expand:       return .Chevron_Up
	case .Expand_All:   return .Chevrons_Up_Down
	case .Collapse_All: return .Chevrons_Down_Up
	case .Close:        return .X
	case .Live:         return .Radio
	case .Step_Prev:    return .Skip_Back
	case .Step_Next:    return .Skip_Forward
	case .Prev_Event:   return .Rewind
	case .Next_Event:   return .Fast_Forward
	case .Clear:        return .Trash_2
	case .Parent_Up:    return .Arrow_Up
	case .Layout_Boxes: return .Layout_Grid
	case .Settings:     return .Settings
	case .Reset_Zoom:   return .Rotate_Ccw
	case .Tab_Tree:     return .List_Tree
	case .Tab_Details:  return .Box
	case .Tab_Profile:  return .Flame
	case .Tab_Input:    return .Mouse_Pointer
	case .Tab_State:    return .Braces
	case .Tab_Logs:     return .Scroll_Text
	case .Tab_Capture:  return .Activity
	case .Tab_Network:  return .Arrow_Up_Down
	}
	return .None
}

// dl_draw_icon draws `kind` inside node-local square `box` using Lucide vector ops.
dl_draw_icon :: proc(dl: ^ui.Draw_List, box: ui.Rect, kind: Icon_Kind, col: r.Color, active := false) {
	luc := icon_kind_to_lucide(kind)
	if kind == .Record && active {
		s := min(box.w, box.h)
		c := ui.Vec2{box.x + box.w * 0.5, box.y + box.h * 0.5}
		ui.dl_circle(dl, c, s * 0.18, col)
	}
	ico.dl_draw(dl, box, luc, col)
}

@(private = "file")
icon_btn_record_active_draw :: proc(dl: ^ui.Draw_List, box: ui.Rect, col: r.Color, user: rawptr) {
	_ = user
	dl_draw_icon(dl, box, .Record, col, true)
}

// icon_button declares a compact Lucide vector-icon button via `wdg.icon_button`.
// When `ctrl` is non-nil, hovering registers `label` as a hover tooltip.
icon_button :: proc(
	ctx: ^ui.Context,
	key: u64,
	icon: Icon_Kind,
	label: string,
	active := false,
	accent: ui.Packed_Color = 0,
	disabled := false,
	size_dp: f32 = 26,
	ctrl: ^Controller = nil,
	tip_side: wdg.Menu_Side = .Below,
) -> bool {
	draw_fn: wdg.Icon_Draw_Proc = ico.draw_user
	user := rawptr(uintptr(icon_kind_to_lucide(icon)))
	if icon == .Record && active {
		draw_fn = icon_btn_record_active_draw
		user = nil
	}
	out := wdg.icon_button(ctx, key, draw_fn, user, label, wdg.Icon_Button_Opts{
		active   = active,
		accent   = accent,
		disabled = disabled,
		size     = ui.dp(ctx, size_dp),
		icon_pad = ui.dp(ctx, 5),
	})
	if out.hovering && ctrl != nil {
		controller_tip_hover(ctrl, key, label, tip_side)
	}
	return out.clicked
}

@(private = "file")
Icon_Tab_Draw :: struct {
	icon:        Icon_Kind,
	draw_icon:   Extension_Icon_Proc,
	icon_user:   rawptr,
	label:       string,
	active:      bool,
	hovered:     bool,
	fg:          ui.Packed_Color,
	bg:          ui.Packed_Color,
	accent:      ui.Packed_Color,
	badge_count: int,
	badge_color: ui.Packed_Color,
	font:        t.Font_Id,
	font_sz:     ui.Px,
	icon_sz:     ui.Px,
	pad_x:       ui.Px,
	gap:         ui.Px,
}

@(private = "file")
icon_tab_draw_proc :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Icon_Tab_Draw)user
	if d.bg != 0 {
		ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), {4, 4, 0, 0})
	}
	fg := ui.linear(d.fg)
	iy := (vp.h - d.icon_sz) * 0.5
	if d.draw_icon != nil {
		d.draw_icon(dl, {d.pad_x, iy, d.icon_sz, d.icon_sz}, fg, d.active, d.icon_user)
	} else {
		dl_draw_icon(dl, {d.pad_x, iy, d.icon_sz, d.icon_sz}, d.icon, fg, d.active)
	}
	if len(d.label) > 0 {
		ty := (vp.h - d.font_sz) * 0.5 - 1
		ui.dl_text(dl, {d.pad_x + d.icon_sz + d.gap, ty}, d.label, d.font, f32(d.font_sz), fg)
	}
	if d.badge_count > 0 {
		bc := d.badge_color != 0 ? d.badge_color : d.accent
		ui.dl_circle(dl, {vp.w - 4, 5}, 3, ui.linear(bc))
	}
	if d.active {
		ui.dl_rect(dl, {2, vp.h - 2, max(vp.w - 4, 1), 2}, ui.linear(d.accent), {1, 1, 0, 0})
	}
}

Inspector_Tab_Def :: struct {
	icon:        Icon_Kind,
	draw_icon:   Extension_Icon_Proc,
	icon_user:   rawptr,
	label:       string,
	tooltip:     string,
	badge_count: int,
	badge_color: ui.Packed_Color,
}

// icon_tab_bar renders a compact Lucide icon-led tab bar.
icon_tab_bar :: proc(ctx: ^ui.Context, key: u64, tabs: []Inspector_Tab_Def, active: ^i32, compact := false, ctrl: ^Controller = nil) -> bool {
	theme := wdg.current_theme(ctx)
	c := theme.colors
	al := ui.frame_allocator(ctx)
	changed := false
	if ui.row_scope(ctx, ui.Options{
		width  = ui.sizing_fit(),
		height = ui.sizing_fit(),
		gap    = ui.dp(ctx, 2),
		cross  = .Center,
	}) {
		for tb, i in tabs {
			tk := ui.key_from_i(key, "tab", u64(i))
			sig := ui.signal(ctx, tk)
			is_act := active^ == i32(i)
			if sig.hovering {
				ui.cursor_request(ctx, .Hand)
				if ctrl != nil {
					tip_txt := len(tb.tooltip) > 0 ? tb.tooltip : tb.label
					controller_tip_hover(ctrl, tk, tip_txt, .Below)
				}
			}
			if (sig.left_clicked || sig.activated) && !is_act {
				active^ = i32(i)
				changed = true
				is_act = true
			}
			d := new(Icon_Tab_Draw, al)
			d.icon = tb.icon
			d.draw_icon = tb.draw_icon
			d.icon_user = tb.icon_user
			d.label = compact ? "" : tb.label
			d.active = is_act
			d.hovered = sig.hovering
			d.fg = is_act ? c.on_surface : (sig.hovering ? c.on_surface : c.on_surface_dim)
			d.bg = is_act ? wdg.with_alpha(c.accent, 22) : (sig.hovering ? wdg.with_alpha(c.on_surface, 14) : 0)
			d.accent = c.accent
			d.badge_count = tb.badge_count
			d.badge_color = tb.badge_color
			d.font = theme.fonts.body
			d.font_sz = ui.dp(ctx, 11)
			d.icon_sz = ui.dp(ctx, 13)
			d.pad_x = ui.dp(ctx, compact ? 7 : 6)
			d.gap = ui.dp(ctx, 4)

			est_w := d.pad_x * 2 + d.icon_sz
			if len(d.label) > 0 {
				est_w += d.gap + ui.Px(f32(len(d.label)) * f32(d.font_sz) * 0.56)
			}
			_ = ui.custom_draw(ctx, ui.Options{
				key       = tk,
				width     = ui.sizing_fixed(est_w),
				height    = ui.sizing_fixed(ui.dp(ctx, 26)),
				clickable = true,
				focusable = true,
				sem       = ui.Sem_Opts{role = .Tab, label = tb.label},
			}, icon_tab_draw_proc, d)
		}
	}
	return changed
}

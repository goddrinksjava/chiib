package widgets

// Single-select segmented control: cohesive pill container with raised active
// segment, optional colored status dot and count badge per item, and keyboard
// Left/Right arrow navigation.

import "core:fmt"
import ui "chiib:ui"
import t "chiib:text"

// Segmented_Item describes one selectable option inside `segmented_control`.
Segmented_Item :: struct {
	label:     string,
	dot_color: ui.Packed_Color, // 0 = no dot
	count:     int,             // > 0 displays a compact trailing count
}

// Segmented_Control_Style configures colors, typography, and dimensions. Lengths are physical Px.
Segmented_Control_Style :: struct {
	track_bg:        ui.Packed_Color,
	track_border:    ui.Packed_Color,
	active_bg:       ui.Packed_Color,
	active_border:   ui.Packed_Color,
	hover_bg:        ui.Packed_Color,
	text:            ui.Packed_Color,
	text_dim:        ui.Packed_Color,
	accent:          ui.Packed_Color,
	count_dim:       ui.Packed_Color,
	item_height:     ui.Px,
	pad_x:           ui.Px,
	radius:          ui.Px,
	item_radius:     ui.Px,
	font:            t.Font_Id,
	mono_font:       t.Font_Id,
	font_size:       ui.Px,
	count_font_size: ui.Px,
}

// segmented_control_style_themed derives a Segmented_Control_Style from `theme`, scaled for `ctx`.
segmented_control_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Segmented_Control_Style {
	c := theme.colors
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Segmented_Control_Style{
		track_bg        = c.field,
		track_border    = c.border,
		active_bg       = c.surface_raised,
		active_border   = with_alpha(c.border_raised, 200),
		hover_bg        = with_alpha(c.on_surface, 14),
		text            = c.on_surface,
		text_dim        = c.on_surface_dim,
		accent          = c.accent,
		count_dim       = c.on_surface_faint,
		item_height     = ui.dp(ctx, 20),
		pad_x           = ui.dp(ctx, 7),
		radius          = ui.dp(ctx, 5),
		item_radius     = ui.dp(ctx, 3.5),
		font            = theme.fonts.body,
		mono_font       = mono,
		font_size       = ui.dp(ctx, 10),
		count_font_size = ui.dp(ctx, 9.5),
	}
}

// segmented_control_style_default resolves a Segmented_Control_Style from active theme/scopes.
segmented_control_style_default :: proc(ctx: ^ui.Context) -> Segmented_Control_Style {
	theme := current_theme_ptr(ctx)
	return segmented_control_style_themed(ctx, theme)
}

// segmented_control declares a single-select segmented bar over `items`,
// updating `selected^` on click or Left/Right arrow press. Returns true when
// `selected^` changed this frame.
segmented_control :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Segmented_Item,
	selected: ^i32,
	style: Segmented_Control_Style = {},
	loc := #caller_location,
) -> (changed: bool) {
	assert(key != 0, "segmented_control requires a key")
	assert(selected != nil, "segmented_control requires a selected pointer")
	if len(items) == 0 { return false }

	sty := merge_style(style, segmented_control_style_default(ctx))
	al := ui.frame_allocator(ctx)

	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.sizing_fit(),
		height   = ui.sizing_fit(),
		pad      = ui.dp_inset(ctx, 2, 2, 2, 2),
		gap      = ui.dp(ctx, 2),
		bg       = sty.track_bg,
		border   = sty.track_border,
		border_w = 1,
		radius   = sty.radius,
		cross    = .Center,
	}, loc) {
		ui.debug_name_static(ctx, "segmented_control", loc = loc)

		for it, idx in items {
			ik := ui.key_from_i(key, "seg", u64(idx))
			sig := ui.signal(ctx, ik)
			is_act := selected^ == i32(idx)
			focused := !ui.scope_disabled(ctx) && !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == ik

			if sig.hovering { ui.cursor_request(ctx, .Hand) }
			if (sig.left_clicked || sig.activated) && !is_act {
				selected^ = i32(idx)
				is_act = true
				changed = true
			}
			if focused {
				if ui.key_press(ctx, ik, .Left, 0, 0) && selected^ > 0 {
					selected^ -= 1
					changed = true
				} else if ui.key_press(ctx, ik, .Right, 0, 0) && int(selected^) + 1 < len(items) {
					selected^ += 1
					changed = true
				}
			}

			bg := is_act ? sty.active_bg : (sig.hovering ? sty.hover_bg : 0)
			bdr := is_act ? sty.active_border : 0
			fg := is_act ? sty.text : (sig.hovering ? sty.text : sty.text_dim)

			if ui.row_scope(ctx, ui.Options{
				key       = ik,
				width     = ui.sizing_fit(),
				height    = ui.sizing_fixed(sty.item_height),
				pad       = {sty.pad_x, 0, sty.pad_x, 0},
				gap       = ui.dp(ctx, 4),
				bg        = bg,
				border    = bdr,
				border_w  = bdr != 0 ? 1 : 0,
				radius    = sty.item_radius,
				clickable = true,
				focusable = true,
				cross     = .Center,
				sem       = ui.Sem_Opts{role = .Tab, label = it.label, states = is_act ? {.Selected} : {}},
			}) {
				if it.dot_color != 0 {
					_ = ui.box(ctx, ui.Options{
						width  = ui.sizing_fixed(ui.dp(ctx, 5.5)),
						height = ui.sizing_fixed(ui.dp(ctx, 5.5)),
						bg     = is_act ? it.dot_color : with_alpha(it.dot_color, 165),
						radius = ui.dp(ctx, 3),
						hit    = .Ignore,
					})
				}
				_ = ui.label(ctx, it.label, ui.Options{
					font       = sty.font,
					font_size  = sty.font_size,
					text_color = fg,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
				if it.count > 0 {
					_ = ui.label(ctx, fmt.aprintf("%d", it.count, allocator = al), ui.Options{
						font       = sty.mono_font,
						font_size  = sty.count_font_size,
						text_color = is_act ? sty.accent : sty.count_dim,
						wrap       = .None,
						no_select  = true,
						hit        = .Ignore,
					})
				}
			}
		}
	}
	return changed
}

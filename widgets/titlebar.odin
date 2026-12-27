package widgets

// Optional, themeable CSD titlebar widget. Stays pure (`ui` only, no `shell`
// import): returns a `Titlebar_Result` whose `action` the caller dispatches
// to `shell_window_start_move`, `shell_window_set_minimized`,
// `shell_window_set_maximized`, `shell_close_window`, or
// `shell_window_show_menu`.

import ui "chiib:ui"
import t "chiib:text"

// Titlebar_Action is the window-management action requested on this frame.
Titlebar_Action :: enum u8 {
	None,
	Drag_Move,
	Minimize,
	Toggle_Maximize,
	Close,
	Show_Menu,
}

// Titlebar_Result is returned by `titlebar` / `titlebar_end`. `menu_pos` is
// populated in physical px when `action == .Show_Menu`.
Titlebar_Result :: struct {
	action:   Titlebar_Action,
	menu_pos: ui.Vec2,
}

// Titlebar_Style is a CSD titlebar's look and control layout. Lengths are
// physical Px (scaled by `titlebar_style_default` / `titlebar_style_themed`).
Titlebar_Style :: struct {
	height:         ui.Px,
	pad_x:          ui.Px,
	gap:            ui.Px,
	btn_w:          ui.Px,
	btn_h:          ui.Px,
	btn_radius:     ui.Px,
	bg:             ui.Packed_Color,
	bg_inactive:    ui.Packed_Color,
	border:         ui.Packed_Color,
	title_color:    ui.Packed_Color,
	title_inactive: ui.Packed_Color,
	btn_fg:         ui.Packed_Color,
	btn_hover:      ui.Packed_Color,
	btn_active:     ui.Packed_Color,
	close_hover:    ui.Packed_Color,
	close_fg_hover: ui.Packed_Color,
	font:           t.Font_Id,
	font_size:      ui.Px,
	button_side:    Titlebar_Side,
	buttons:        bit_set[Titlebar_Button],
}

// Titlebar_Scope tracks state between `titlebar_begin` and `titlebar_end`.
Titlebar_Scope :: struct {
	key:       u64,
	style:     Titlebar_Style,
	active:    bool,
	maximized: bool,
	result:    Titlebar_Result,
}

// titlebar_style_themed returns the themed CSD titlebar look (physical
// lengths scaled for `ctx`).
titlebar_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Titlebar_Style {
	c := theme.colors
	tb := theme.titlebar
	h := tb.height > 0 ? tb.height : 34
	btns := tb.buttons
	if btns == {} && tb.height == 0 {
		btns = {.Minimize, .Maximize, .Close}
	}
	return Titlebar_Style{
		height = ui.dp(ctx, h),
		pad_x = ui.dp(ctx, theme.spacing.m),
		gap = ui.dp(ctx, theme.spacing.s),
		btn_w = ui.dp(ctx, 28),
		btn_h = ui.dp(ctx, 24),
		btn_radius = ui.dp(ctx, theme.shapes.radius_s),
		bg = c.surface,
		bg_inactive = c.background,
		border = c.border,
		title_color = c.on_surface,
		title_inactive = c.on_surface_dim,
		btn_fg = c.on_surface,
		btn_hover = c.surface_hover,
		btn_active = c.surface_selected,
		close_hover = c.error,
		close_fg_hover = c.on_accent,
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.small),
		button_side = tb.button_side,
		buttons = btns,
	}
}

// titlebar_style_default resolves the titlebar look from the active theme
// scope (or `theme_dark()`).
titlebar_style_default :: proc(ctx: ^ui.Context) -> Titlebar_Style {
	theme := current_theme_ptr(ctx)
	st := titlebar_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	return st
}

@(private = "file")
titlebar_subkey :: proc(key: u64, salt: u64) -> u64 {
	k := key ~ salt
	if k == 0 { k = salt }
	return k
}

@(private = "file")
titlebar_emit_controls :: proc(ctx: ^ui.Context, sc: ^Titlebar_Scope) {
	st := &sc.style
	// Order follows standard conventions:
	//   Right: [Minimize, Maximize, Close]
	//   Left:  [Close, Minimize, Maximize]
	order: [3]Titlebar_Button = st.button_side == .Left \
		? [3]Titlebar_Button{.Close, .Minimize, .Maximize} \
		: [3]Titlebar_Button{.Minimize, .Maximize, .Close}

	for btn in order {
		if btn not_in st.buttons { continue }
		salt: u64
		glyph: string
		sem_label: string
		act: Titlebar_Action
		is_close := false
		switch btn {
		case .Minimize:
			salt = 0x5442_0001
			glyph = "−"
			sem_label = "Minimize"
			act = .Minimize
		case .Maximize:
			salt = 0x5442_0002
			glyph = sc.maximized ? "▫" : "□"
			sem_label = sc.maximized ? "Restore" : "Maximize"
			act = .Toggle_Maximize
		case .Close:
			salt = 0x5442_0003
			glyph = "×"
			sem_label = "Close"
			act = .Close
			is_close = true
		}
		bk := titlebar_subkey(sc.key, salt)
		sig := ui.signal(ctx, bk)
		if sig.hovering { ui.cursor_request(ctx, .Hand) }
		if sig.left_clicked || sig.activated {
			sc.result.action = act
		}
		bg: ui.Packed_Color = 0
		fg := sc.active ? st.btn_fg : st.title_inactive
		if sig.dragging {
			bg = is_close ? st.close_hover : st.btn_active
			if is_close { fg = st.close_fg_hover }
		} else if sig.hovering {
			bg = is_close ? st.close_hover : st.btn_hover
			if is_close { fg = st.close_fg_hover }
		}
		ui.row(ctx, ui.Options{
			key = bk,
			width = ui.sizing_fixed(st.btn_w),
			height = ui.sizing_fixed(st.btn_h),
			justify = .Center,
			cross = .Center,
			bg = bg,
			radius = st.btn_radius,
			clickable = true,
			focusable = true,
			sem = ui.Sem_Opts{role = .Button, label = sem_label},
		})
		ui.label(ctx, glyph, ui.Options{
			font = st.font,
			font_size = st.font_size,
			text_color = fg,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
	}
}

// titlebar_begin opens a CSD titlebar row. Callers may declare custom content
// (tabs, menus, search inputs) between `titlebar_begin` and `titlebar_end`,
// then pass the returned `Titlebar_Scope` to `titlebar_end`.
titlebar_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	active: bool = true,
	maximized: bool = false,
	style: Titlebar_Style = {},
) -> Titlebar_Scope {
	assert(key != 0, "titlebar requires a key")
	st := style
	if st == {} { st = titlebar_style_default(ctx) }
	sc := Titlebar_Scope{
		key = key,
		style = st,
		active = active,
		maximized = maximized,
	}
	bg := active ? st.bg : st.bg_inactive
	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_grow(),
		height = ui.sizing_fixed(st.height),
		bg = bg,
		pad = ui.pad_xy(st.pad_x, 0),
		gap = st.gap,
		cross = .Center,
	})
	if st.button_side == .Left {
		titlebar_emit_controls(ctx, &sc)
	}
	return sc
}

// titlebar_end finishes a CSD titlebar opened with `titlebar_begin`. Emits a
// growable drag strip (supporting move on drag, maximize toggle on
// double-click, and window menu on right-click), emits right-side controls
// when configured, closes the titlebar row, and returns the resulting action.
titlebar_end :: proc(ctx: ^ui.Context, sc: ^Titlebar_Scope) -> Titlebar_Result {
	return titlebar_end_with_title(ctx, sc, "")
}

@(private = "file")
titlebar_end_with_title :: proc(ctx: ^ui.Context, sc: ^Titlebar_Scope, title: string) -> Titlebar_Result {
	assert(sc != nil, "titlebar_end requires a Titlebar_Scope")
	drag_key := titlebar_subkey(sc.key, 0x5442_0004)
	sig := ui.signal(ctx, drag_key)
	if sc.result.action == .None {
		if sig.double_clicked {
			sc.result.action = .Toggle_Maximize
		} else if sig.right_pressed {
			sc.result.action = .Show_Menu
			sc.result.menu_pos = ctx.mouse
		} else if sig.drag_started {
			sc.result.action = .Drag_Move
		}
	}
	// Flexible drag region filling remaining space between custom content
	// and right-side controls (holds the title label when using `titlebar`).
	ui.row(ctx, ui.Options{
		key = drag_key,
		width = ui.sizing_grow(),
		height = ui.sizing_grow(),
		cross = .Center,
		clickable = true,
	})
	if title != "" {
		ui.label(ctx, title, ui.Options{
			font = sc.style.font,
			font_size = sc.style.font_size,
			text_color = sc.active ? sc.style.title_color : sc.style.title_inactive,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	if sc.style.button_side == .Right {
		titlebar_emit_controls(ctx, sc)
	}
	ui.end(ctx)
	return sc.result
}

// titlebar declares a complete CSD titlebar with `title` and themed window
// controls. Convenience wrapper over `titlebar_begin` / `titlebar_end`.
titlebar :: proc(
	ctx: ^ui.Context,
	key: u64,
	title: string,
	active: bool = true,
	maximized: bool = false,
	style: Titlebar_Style = {},
) -> Titlebar_Result {
	sc := titlebar_begin(ctx, key, active, maximized, style)
	return titlebar_end_with_title(ctx, &sc, title)
}

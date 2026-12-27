package widgets

import "core:testing"
import ui "chiib:ui"
import txt "chiib:text"

SCOPE_TI_KEY :: u64(0x5C0BE001)
SCOPE_TI_SCOPE_KEY :: u64(0x5C0BE002)
SCOPE_TI_EXPLICIT_KEY :: u64(0x5C0BE003)
SCOPE_EDITOR_KEY :: u64(0x5C0BE004)
SCOPE_CHIP_KEY :: u64(0x5C0BE005)

scope_ctx :: proc() -> ui.Context {
	c := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.keymap_init(&c)
	return c
}

@(test)
test_style_scope_defaults_and_theme_scope :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	dark := theme_dark()

	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	// No scope: fall back to theme_dark().
	base := text_input_style_default(&ctx)
	testing.expect(t, base.bg == dark.colors.field, "default style uses dark field")
	testing.expect(t, base.text_color == dark.colors.on_surface, "default style uses dark ink")
	testing.expect(t, base.font_size == ui.dp(&ctx, dark.text.field), "default style uses dark field size")

	th := theme_dark()
	th.colors.field = ui.pack_srgb8(1, 2, 3, 255)
	th.colors.border = ui.pack_srgb8(4, 5, 6, 255)
	th.text.field = 22
	if theme_scope(&ctx, &th) {
		cur := current_theme(&ctx)
		testing.expect(t, cur.colors.field == th.colors.field, "current_theme sees theme scope")
		st := text_input_style_default(&ctx)
		testing.expect(t, st.bg == th.colors.field, "theme scope drives field background")
		testing.expect(t, st.border == th.colors.border, "theme scope drives field border")
		testing.expect(t, st.font_size == ui.dp(&ctx, 22), "theme scope drives field text size")
	}
	testing.expect(t, current_theme(&ctx).colors.field == dark.colors.field, "theme scope restores")
	_ = ui.end_frame(&ctx)
}

@(test)
test_style_scope_priority_property_over_theme :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 200}, 1, 0)

	th := theme_dark()
	th.colors.field = ui.pack_srgb8(10, 11, 12, 255)
	c1 := ui.pack_srgb8(20, 21, 22, 255)
	c2 := ui.pack_srgb8(30, 31, 32, 255)

	// Property scope outside theme scope still beats the theme scope.
	if background_scope(&ctx, c1) {
		if theme_scope(&ctx, &th) {
			v, ok := style_scope_background(&ctx)
			testing.expect(t, ok && v == c1, "getter sees property override")
			st := text_input_style_default(&ctx)
			testing.expect(t, st.bg == c1, "property scope beats nested theme scope")
		}
		v, ok := style_scope_background(&ctx)
		testing.expect(t, ok && v == c1, "property survives inner theme scope close")
	}

	// Theme scope outside property scope: property still wins.
	if theme_scope(&ctx, &th) {
		if background_scope(&ctx, c2) {
			st := text_input_style_default(&ctx)
			testing.expect(t, st.bg == c2, "nested property scope beats enclosing theme scope")
		}
		st := text_input_style_default(&ctx)
		testing.expect(t, st.bg == th.colors.field, "theme applies again after property scope closes")
	}

	// Nearest property override wins and restores structurally.
	if background_scope(&ctx, c1) {
		if background_scope(&ctx, c2) {
			v, ok := style_scope_background(&ctx)
			testing.expect(t, ok && v == c2, "innermost property scope wins")
		}
		v, ok := style_scope_background(&ctx)
		testing.expect(t, ok && v == c1, "outer property scope restored")
	}
	_, ok := style_scope_background(&ctx)
	testing.expect(t, !ok, "property scope unwinds")
	_ = ui.end_frame(&ctx)
}

@(test)
test_style_scope_property_mapping :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	th.colors.field = ui.pack_srgb8(1, 1, 1, 255)
	th.colors.on_surface = ui.pack_srgb8(2, 2, 2, 255)
	th.colors.selection = ui.pack_srgb8(3, 3, 3, 255)
	th.colors.on_selection = ui.pack_srgb8(4, 4, 4, 255)
	th.colors.border = ui.pack_srgb8(5, 5, 5, 255)
	th.colors.accent = ui.pack_srgb8(6, 6, 6, 255)
	font := txt.Font_Id(12)
	text_col := ui.pack_srgb8(11, 12, 13, 255)
	sel_col := ui.pack_srgb8(14, 15, 16, 255)
	sel_text_col := ui.pack_srgb8(17, 18, 19, 255)
	bg_col := ui.pack_srgb8(21, 22, 23, 255)
	border_col := ui.pack_srgb8(24, 25, 26, 255)
	caret_col := ui.pack_srgb8(27, 28, 29, 255)

	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	if theme_scope(&ctx, &th) {
		if text_font_scope(&ctx, font) {
			if text_size_scope(&ctx, ui.Px(33)) {
				if text_color_scope(&ctx, text_col) {
					if selection_color_scope(&ctx, sel_col) {
						if selection_text_color_scope(&ctx, sel_text_col) {
							if background_scope(&ctx, bg_col) {
								if border_scope(&ctx, border_col) {
									if border_width_scope(&ctx, ui.Px(2)) {
										if radius_scope(&ctx, ui.Px(9)) {
											if caret_color_scope(&ctx, caret_col) {
												vf, okf := style_scope_text_font(&ctx)
												vs, oks := style_scope_text_size(&ctx)
												vc, okc := style_scope_text_color(&ctx)
												vsel, oksel := style_scope_selection_color(&ctx)
												vselt, okselt := style_scope_selection_text_color(&ctx)
												vbg, okbg := style_scope_background(&ctx)
												vb, okb := style_scope_border(&ctx)
												vbw, okbw := style_scope_border_width(&ctx)
												vr, okr := style_scope_radius(&ctx)
												vcar, okcar := style_scope_caret_color(&ctx)
												testing.expect(t, okf && vf == font, "text font getter")
												testing.expect(t, oks && vs == ui.Px(33), "text size getter")
												testing.expect(t, okc && vc == text_col, "text color getter")
												testing.expect(t, oksel && vsel == sel_col, "selection color getter")
												testing.expect(t, okselt && vselt == sel_text_col, "selection text getter")
												testing.expect(t, okbg && vbg == bg_col, "background getter")
												testing.expect(t, okb && vb == border_col, "border getter")
												testing.expect(t, okbw && vbw == ui.Px(2), "border width getter")
												testing.expect(t, okr && vr == ui.Px(9), "radius getter")
												testing.expect(t, okcar && vcar == caret_col, "caret getter")

												st := text_input_style_default(&ctx)
												testing.expect(t, st.font == font, "text font maps to input")
												testing.expect(t, st.font_size == ui.Px(33), "text size maps to input")
												testing.expect(t, st.text_color == text_col, "text color maps to input")
												testing.expect(t, st.sel_color == sel_col, "selection color maps to input")
												testing.expect(t, st.sel_text_color == sel_text_col, "selection text maps to input")
												testing.expect(t, st.bg == bg_col, "background maps to input")
												testing.expect(t, st.border == border_col, "border maps to input")
												testing.expect(t, st.border_w == ui.Px(2), "border width maps to input")
												testing.expect(t, st.radius == ui.Px(9), "radius maps to input")
												testing.expect(t, st.caret_color == caret_col, "caret maps to input")
											}
										}
									}
								}
							}
						}
					}
				}
			}
		}
	}
	_ = ui.end_frame(&ctx)
}

@(test)
test_style_scope_widget_default_and_explicit_style :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	theme_bg := ui.pack_srgb8(41, 42, 43, 255)
	scope_bg := ui.pack_srgb8(51, 52, 53, 255)
	explicit_bg := ui.pack_srgb8(61, 62, 63, 255)
	th.colors.field = theme_bg

	// Omitted style resolves the active theme scope.
	{
		st: Text_Input_State
		defer delete(st.text)
		ui.begin_frame(&ctx, {400, 100}, 1, 0)
		ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
		if theme_scope(&ctx, &th) {
			_ = text_input(&ctx, SCOPE_TI_KEY, ui.Options{
				width = ui.sizing_fixed(200), height = ui.sizing_fixed(24),
			}, text_input_default(), &st)
		}
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		idx := find_node_index(&ctx, SCOPE_TI_KEY)
		testing.expect(t, idx >= 0, "field declared")
		if idx >= 0 {
			testing.expect(t, ui.cur_tree(&ctx).bgs[idx] == theme_bg, "omitted style uses theme scope")
		}
	}

	// Property scope beats theme scope on a default-styled field.
	{
		st: Text_Input_State
		defer delete(st.text)
		ui.begin_frame(&ctx, {400, 100}, 1, 0)
		ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
		if theme_scope(&ctx, &th) {
			if background_scope(&ctx, scope_bg) {
				_ = text_input(&ctx, SCOPE_TI_SCOPE_KEY, ui.Options{
					width = ui.sizing_fixed(200), height = ui.sizing_fixed(24),
				}, text_input_default(), &st)
			}
		}
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		idx := find_node_index(&ctx, SCOPE_TI_SCOPE_KEY)
		testing.expect(t, idx >= 0, "scoped field declared")
		if idx >= 0 {
			testing.expect(t, ui.cur_tree(&ctx).bgs[idx] == scope_bg, "property scope drives default field")
		}
	}

	// Explicit style wins over both scopes.
	{
		st: Text_Input_State
		defer delete(st.text)
		ui.begin_frame(&ctx, {400, 100}, 1, 0)
		ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
		if theme_scope(&ctx, &th) {
			if background_scope(&ctx, scope_bg) {
				_ = text_input(&ctx, SCOPE_TI_EXPLICIT_KEY, ui.Options{
					width = ui.sizing_fixed(200), height = ui.sizing_fixed(24),
				}, text_input_default(), &st, Text_Input_Style{bg = explicit_bg})
			}
		}
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		idx := find_node_index(&ctx, SCOPE_TI_EXPLICIT_KEY)
		testing.expect(t, idx >= 0, "explicit field declared")
		if idx >= 0 {
			testing.expect(t, ui.cur_tree(&ctx).bgs[idx] == explicit_bg, "explicit style beats scopes")
		}
	}

	// Pure themed constructor does not merge property scopes.
	{
		ui.begin_frame(&ctx, {400, 100}, 1, 0)
		if theme_scope(&ctx, &th) {
			if background_scope(&ctx, scope_bg) {
				st := text_input_style_themed(&ctx, &th)
				testing.expect(t, st.bg == theme_bg, "themed constructor ignores property scope")
			}
		}
		_ = ui.end_frame(&ctx)
	}
}

@(test)
test_style_scope_other_widget_defaults :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	th.fonts.body = txt.Font_Id(4)
	th.colors.surface_raised = ui.pack_srgb8(31, 32, 33, 255)
	th.colors.accent = ui.pack_srgb8(34, 35, 36, 255)
	th.colors.on_surface = ui.pack_srgb8(37, 38, 39, 255)
	th.text.small = 17
	th.text.body = 18
	th.text.caption = 13
	bg := ui.pack_srgb8(41, 42, 43, 255)
	tc := ui.pack_srgb8(44, 45, 46, 255)

	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	if theme_scope(&ctx, &th) {
		if background_scope(&ctx, bg) {
			if text_color_scope(&ctx, tc) {
				m := menu_style_default(&ctx)
				testing.expect(t, m.body_bg == bg, "menu background scope")
				testing.expect(t, m.row_text == tc, "menu text color scope")
				testing.expect(t, m.font == th.fonts.body, "menu theme font")
				testing.expect(t, m.font_size == ui.dp(&ctx, th.text.small), "menu theme size")

				tp := tooltip_style_default(&ctx)
				testing.expect(t, tp.body_bg == bg, "tooltip background scope")
				testing.expect(t, tp.text == tc, "tooltip text color scope")
				testing.expect(t, tp.font == th.fonts.body, "tooltip theme font")

				mo := modal_style_default(&ctx)
				testing.expect(t, mo.body_bg == bg, "modal background scope")
				testing.expect(t, mo.body_border == th.colors.border_raised, "modal theme border")

				sa := sash_style_default(&ctx)
				testing.expect(t, sa.bg == bg, "sash background scope")

				tg := toggle_style_default(&ctx)
				testing.expect(t, tg.track_off == bg, "toggle background scope")
				testing.expect(t, tg.label_color == tc, "toggle text color scope")
				testing.expect(t, tg.font == th.fonts.body, "toggle theme font")
				testing.expect(t, tg.font_size == ui.dp(&ctx, th.text.body), "toggle theme size")

				cb := combo_style_default(&ctx)
				testing.expect(t, cb.body_bg == bg, "combo background scope")
				testing.expect(t, cb.row_text == tc, "combo text color scope")
				testing.expect(t, cb.field_font == th.fonts.body, "combo theme font")
				testing.expect(t, cb.input.bg == bg, "combo input inherits background scope")

				pl := palette_style_default(&ctx)
				testing.expect(t, pl.body_bg == bg, "palette background scope")
				testing.expect(t, pl.row_text == tc, "palette text color scope")
				testing.expect(t, pl.input.bg == bg, "palette input inherits background scope")

				ch := chip_style_default(&ctx)
				testing.expect(t, ch.idle.bg == bg && ch.idle.has_bg, "chip background scope")
				testing.expect(t, ch.idle.text == tc && ch.idle.has_text, "chip text color scope")
				testing.expect(t, ch.font == th.fonts.body, "chip theme font")
				testing.expect(t, ch.font_size == ui.dp(&ctx, th.text.caption), "chip theme size")
			}
		}
	}
	_ = ui.end_frame(&ctx)

	// Omitted style on a real widget resolves the scopes.
	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	if theme_scope(&ctx, &th) {
		if background_scope(&ctx, bg) {
			_ = chip(&ctx, SCOPE_CHIP_KEY, "Chip", false)
		}
	}
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	ci := find_node_index(&ctx, SCOPE_CHIP_KEY)
	testing.expect(t, ci >= 0, "chip declared")
	if ci >= 0 {
		testing.expect(t, ui.cur_tree(&ctx).bgs[ci] == bg, "chip omitted style uses scopes")
	}
}

@(test)
test_style_scope_frame_reset_and_context_isolation :: proc(t: ^testing.T) {
	a := scope_ctx()
	defer ui.destroy_context(&a)
	b := scope_ctx()
	defer ui.destroy_context(&b)
	dark := theme_dark()
	th := theme_dark()
	th.colors.field = ui.pack_srgb8(71, 72, 73, 255)
	scope_col := ui.pack_srgb8(81, 82, 83, 255)

	ui.begin_frame(&a, {400, 100}, 1, 0)
	if theme_scope(&a, &th) {
		if background_scope(&a, scope_col) {
			// Another context on the same thread sees nothing from a.
			ui.begin_frame(&b, {400, 100}, 1, 0)
			testing.expect(t, current_theme(&b).colors.field == dark.colors.field, "context b sees dark theme")
			_, ok_b := style_scope_background(&b)
			testing.expect(t, !ok_b, "context b has no property scope")
			stb := text_input_style_default(&b)
			testing.expect(t, stb.bg == dark.colors.field, "context b default style is dark")
			_ = ui.end_frame(&b)

			// A new frame resets extensions even while the block's deferred
			// scope ends have not run yet.
			ui.begin_frame(&a, {400, 100}, 1, 0)
			testing.expect(t, current_theme(&a).colors.field == dark.colors.field, "frame reset clears theme scope")
			_, ok_a := style_scope_background(&a)
			testing.expect(t, !ok_a, "frame reset clears property scope")
			sta := text_input_style_default(&a)
			testing.expect(t, sta.bg == dark.colors.field, "frame reset restores default style")
			_ = ui.end_frame(&a)
		}
	}
}

@(test)
test_editor_style_scopes_ignore_generic_scopes :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	th.colors.field = ui.pack_srgb8(91, 92, 93, 255)
	th.colors.on_surface = ui.pack_srgb8(94, 95, 96, 255)
	th.colors.selection = ui.pack_srgb8(97, 98, 99, 255)
	th.colors.accent = ui.pack_srgb8(100, 101, 102, 255)
	th.text.field = 21
	generic_bg := ui.pack_srgb8(111, 112, 113, 255)
	generic_text := ui.pack_srgb8(121, 122, 123, 255)
	generic_sel := ui.pack_srgb8(131, 132, 133, 255)
	generic_caret := ui.pack_srgb8(141, 142, 143, 255)
	ed_bg := ui.pack_srgb8(151, 152, 153, 255)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	if text_size_scope(&ctx, ui.Px(40)) {
		if text_color_scope(&ctx, generic_text) {
			if selection_color_scope(&ctx, generic_sel) {
				if caret_color_scope(&ctx, generic_caret) {
					if background_scope(&ctx, generic_bg) {
						if theme_scope(&ctx, &th) {
							ed := editor_style_default(&ctx)
							testing.expect(t, ed.plain_bg == th.colors.field, "editor uses theme background")
							testing.expect(t, ed.text_color == th.colors.on_surface, "editor uses theme text")
							testing.expect(t, ed.font_size == ui.dp(&ctx, th.text.field), "editor uses theme field size")
							testing.expect(t, ed.selection == th.colors.selection, "editor uses theme selection")
							testing.expect(t, ed.caret == th.colors.accent, "editor uses theme caret")
							testing.expect(t, ed.selection != generic_sel, "editor ignores selection scope")
							testing.expect(t, ed.caret != generic_caret, "editor ignores caret scope")
							testing.expect(t, ed.text_color != generic_text, "editor ignores text color scope")
							testing.expect(t, ed.font_size != ui.Px(40), "editor ignores text size scope")

							if editor_style_scope(&ctx, Editor_Style{plain_bg = ed_bg, pad_x = ui.Px(7)}) {
								ed2 := editor_style_default(&ctx)
								testing.expect(t, ed2.plain_bg == ed_bg, "editor scope overrides background")
								testing.expect(t, ed2.pad_x == ui.Px(7), "editor scope overrides padding")
								testing.expect(t, ed2.text_color == th.colors.on_surface, "editor scope keeps theme text")
								testing.expect(t, ed2.selection == th.colors.selection, "editor scope keeps theme selection")
								testing.expect(t, ed2.font_size == ui.dp(&ctx, th.text.field), "editor scope keeps theme size")
							}
							after := editor_style_default(&ctx)
							testing.expect(t, after.plain_bg == th.colors.field, "editor scope restores")

							// Explicit themed constructor is pure theme, ignoring scopes.
							pure := editor_style_themed(&ctx, &th)
							testing.expect(t, pure.plain_bg == th.colors.field, "editor themed constructor ignores scopes")
							testing.expect(t, pure.pad_x == ui.dp(&ctx, th.spacing.m), "editor themed padding from theme")
						}
					}
				}
			}
		}
	}

	// Actual editor widget with no explicit style uses the dedicated path.
	st := editor_state_new("hello")
	defer editor_state_destroy(&st)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	if background_scope(&ctx, generic_bg) {
		if theme_scope(&ctx, &th) {
			if editor_style_scope(&ctx, Editor_Style{plain_bg = ed_bg}) {
				_ = editor(&ctx, SCOPE_EDITOR_KEY, ui.Options{
					width = ui.sizing_fixed(300), height = ui.sizing_fixed(150),
				}, {}, &st)
			}
		}
	}
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	idx := find_node_index(&ctx, SCOPE_EDITOR_KEY)
	testing.expect(t, idx >= 0, "editor declared")
	if idx >= 0 {
		testing.expect(t, ui.cur_tree(&ctx).bgs[idx] == ed_bg, "editor widget honors editor style scope, not generic background")
	}

	// Explicit Editor_Style beats the editor scope and generic scopes.
	explicit_bg := ui.pack_srgb8(161, 162, 163, 255)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	if background_scope(&ctx, generic_bg) {
		if theme_scope(&ctx, &th) {
			if editor_style_scope(&ctx, Editor_Style{plain_bg = ed_bg}) {
				_ = editor(&ctx, SCOPE_EDITOR_KEY, ui.Options{
					width = ui.sizing_fixed(300), height = ui.sizing_fixed(150),
					bg = explicit_bg,
				}, Editor_Style{plain_bg = explicit_bg}, &st)
			}
		}
	}
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	idx = find_node_index(&ctx, SCOPE_EDITOR_KEY)
	testing.expect(t, idx >= 0, "explicit editor declared")
	if idx >= 0 {
		testing.expect(t, ui.cur_tree(&ctx).bgs[idx] == explicit_bg, "explicit editor style beats scopes")
	}
}

@(test)
test_style_scope_data_and_chrome_widgets :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	bg := ui.pack_srgb8(41, 42, 43, 255)
	bd := ui.pack_srgb8(51, 52, 53, 255)
	tc := ui.pack_srgb8(61, 62, 63, 255)
	bw := ui.Px(3)
	rad := ui.Px(9)

	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	if theme_scope(&ctx, &th) {
		if style_scope(&ctx, Style_Overrides{
			background = bg,
			border     = bd,
			border_w   = bw,
			radius     = rad,
			text_color = tc,
		}) {
			// Border scope beats background scope for border hairlines (sash & split).
			sa := sash_style_default(&ctx)
			testing.expect(t, sa.bg == bd && sa.bar_w == bw, "sash prefers border_scope over background_scope")

			sp := split_style_default(&ctx)
			testing.expect(t, sp.bg == bd && sp.bar_w == bw, "split honors border_scope and border_w")

			tb := toolbar_style_default(&ctx)
			testing.expect(t, tb.bg == bg && tb.border == bd && tb.border_w == bw && tb.text == tc, "toolbar honors style_scope")

			sb := status_bar_style_default(&ctx)
			testing.expect(t, sb.bg == bg && sb.border == bd && sb.border_w == bw && sb.text == tc, "status_bar honors style_scope")

			lv := log_view_style_default(&ctx)
			testing.expect(t, lv.bg == bg && lv.border == bd && lv.border_w == bw && lv.text == tc, "log_view_style_default honors style_scope")

			tbl := table_style_default(&ctx)
			testing.expect(t, tbl.bg == bg && tbl.border == bd && tbl.border_w == bw && tbl.text == tc, "table honors style_scope")

			tst := toast_style_default(&ctx)
			testing.expect(t, tst.body_bg == bg && tst.body_border == bd && tst.border_w == bw && tst.radius == rad && tst.title_color == tc, "toast honors style_scope")

			tr := tree_style_default(&ctx)
			testing.expect(t, tr.bg == bg && tr.border == bd && tr.border_w == bw && tr.radius == rad && tr.text == tc, "tree honors style_scope")
		}
	}
	_ = ui.end_frame(&ctx)

	// log_view widget with omitted style resolves log_view_style_default (including scopes).
	SCOPE_LOG_KEY :: u64(0x5C09E106)
	lv_st: Log_View_State
	log_view_state_init(&lv_st)
	defer log_view_state_destroy(&lv_st)
	lines := [?]Log_Line{{text = "hello"}}
	ui.begin_frame(&ctx, {400, 200}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	if background_scope(&ctx, bg) {
		_ = log_view(&ctx, SCOPE_LOG_KEY, &lv_st, lines[:])
	}
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	li := find_node_index(&ctx, SCOPE_LOG_KEY)
	testing.expect(t, li >= 0, "log_view declared")
	if li >= 0 {
		testing.expect(t, ui.cur_tree(&ctx).bgs[li] == bg, "log_view omitted style honors background_scope")
	}
}

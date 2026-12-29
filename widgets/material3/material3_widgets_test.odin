package material3

import "core:testing"
import ui "chiib:ui"

@(test)
test_motion_springs_and_easing :: proc(t: ^testing.T) {
	// Expressive Spatial_Fast is underdamped (zeta < 1) and overshoots; Effects are critically damped (zeta == 1).
	exp_fast := spring_spec(.Spatial_Fast, .Expressive)
	std_eff := spring_spec(.Effects_Default, .Standard)
	testing.expect(t, exp_fast.damping_ratio < 1.0 && exp_fast.stiffness > 0, "expressive spatial spring underdamped")
	testing.expect(t, std_eff.damping_ratio == 1.0, "effects spring critically damped")

	// Analytical spring converges cleanly from 0 -> 1.
	val, vel: f32 = 0, 0
	overshot := false
	for _ in 0..<80 {
		val, vel = ui.spring_step(val, vel, 1.0, exp_fast.stiffness, exp_fast.damping_ratio, 0.001, 16)
		if val > 1.0 { overshot = true }
	}
	testing.expect(t, overshot, "underdamped expressive spring overshoots target")
	testing.expect(t, abs(val - 1.0) <= 0.002, "spring settles at target")

	// Easing endpoints & monotonicity.
	testing.expect(t, ease_standard(0) == 0 && ease_standard(1) == 1)
	testing.expect(t, ease_emphasized_decelerate(0.5) > 0.5, "decelerate curve front-loaded")
	testing.expect(t, ease_emphasized_accelerate(0.5) < 0.5, "accelerate curve back-loaded")
}

@(test)
test_elevation_and_state_layers :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 400}, 2.0, 100)
	defer ui.end_frame(&ctx)

	sh0 := elevation_shadow(&ctx, DEFAULT_LIGHT, .Level0)
	sh3 := elevation_shadow(&ctx, DEFAULT_LIGHT, .Level3)
	sh5 := elevation_shadow(&ctx, DEFAULT_LIGHT, .Level5)
	testing.expect(t, sh0.blur == 0 && sh0.color == 0, "Level0 has no shadow")
	testing.expect(t, sh3.blur > 0 && sh5.blur > sh3.blur, "higher elevation increases blur")

	// State layer blends content color over transparent and opaque backgrounds.
	blended_clear := blend_state_layer(0, DEFAULT_LIGHT.primary, STATE_LAYER_HOVER)
	testing.expect(t, (u32(blended_clear) & 0xFF) > 0, "state layer over transparent produces tinted alpha")
	blended_opaque := blend_state_layer(DEFAULT_LIGHT.surface, DEFAULT_LIGHT.on_surface, STATE_LAYER_PRESSED)
	testing.expect(t, blended_opaque != DEFAULT_LIGHT.surface, "state layer modifies opaque surface")
}

@(test)
test_material3_all_new_widgets_declare_and_interact :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	tf_st: Text_Field_State
	defer text_field_state_destroy(&tf_st)
	text_field_set_text(&tf_st, "hello")

	chk := false
	chk3 := Checkbox_State.Indeterminate
	rad_sel := i32(0)
	sl_val: f32 = 0.5
	tab_idx := i32(0)
	drawer_idx := i32(0)
	drawer_open := true
	menu_open := true
	dt := Date_Value{year = 2026, month = 2, day = 15}
	tm := Time_Value{hour = 14, minute = 30}

	tab_items := [2]Tab_Item{{label = "One", icon = "★"}, {label = "Two"}}
	drawer_items := [2]Nav_Drawer_Item{{label = "Inbox", badge = "3"}, {label = "Sent"}}
	menu_items := [2]Menu_Item{{label = "Copy", trailing = "Ctrl+C"}, {label = "Delete", divider_after = true}}

	ui.begin_frame(&ctx, {800, 900}, 1.0, 100)
	if ui.column_scope(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill()}) {
		if card_scope(&ctx, ui.key_from(0, "card1"), .Elevated, {clickable = true}) {
			text(&ctx, "Card Body")
		}
		_ = icon_button(&ctx, ui.key_from(0, "ib1"), .Filled, {icon = "+", label = "Add"})
		_, _ = text_field(&ctx, ui.key_from(0, "tf1"), &tf_st, .Outlined, {label = "Name", supporting_text = "Required"})
		_ = checkbox(&ctx, ui.key_from(0, "cb1"), "Accept", &chk)
		_ = checkbox_tristate(&ctx, ui.key_from(0, "cb3"), "All", &chk3)
		if radio(&ctx, ui.key_from(0, "r0"), "A", rad_sel == 0) { rad_sel = 0 }
		if radio(&ctx, ui.key_from(0, "r1"), "B", rad_sel == 1) { rad_sel = 1 }
		_ = slider(&ctx, ui.key_from(0, "sl1"), &sl_val, {min = 0, max = 1, steps = 4})
		progress_linear(&ctx, ui.key_from(0, "pl1"), 0.4)
		progress_linear(&ctx, ui.key_from(0, "pl2"), -1)
		progress_circular(&ctx, ui.key_from(0, "pc1"), 0.75)
		progress_circular(&ctx, ui.key_from(0, "pc2"), -1)
		_ = tabs(&ctx, ui.key_from(0, "tabs1"), tab_items[:], &tab_idx, .Primary)
		_ = nav_drawer(&ctx, ui.key_from(0, "nd1"), drawer_items[:], &drawer_idx, &drawer_open, .Standard, "Mail")
		_ = menu(&ctx, ui.key_from(0, "m1"), ui.key_from(0, "ib1"), &menu_open, menu_items[:])
		tooltip(&ctx, ui.key_from(0, "tt1"), ui.key_from(0, "ib1"), "Add item", "Action", .Rich)
		_ = date_picker(&ctx, ui.key_from(0, "dp1"), &dt)
		_ = time_picker(&ctx, ui.key_from(0, "tp1"), &tm, false)
	}
	err := ui.end_frame(&ctx)
	testing.expect(t, err == .None, "all new M3 widgets lay out and emit draw commands cleanly")
	testing.expect(t, date_days_in_month(2024, 2) == 29 && date_days_in_month(2026, 2) == 28, "leap year math")
	testing.expect(t, date_weekday(2026, 12, 29) == 2, "2026-12-29 is Tuesday")
	testing.expect(t, text_field_text(&tf_st) == "hello", "text_field_text returns content")
}

@(test)
test_material3_scopes_composability_chips_range_and_filter :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	// Window size classes across viewport widths & DPR.
	ui.begin_frame(&ctx, {400, 800}, 1.0, 0)
	testing.expect(t, window_size_class(&ctx) == .Compact, "400dp -> Compact")
	_ = ui.end_frame(&ctx)

	ui.begin_frame(&ctx, {1400, 800}, 2.0, 16)
	testing.expect(t, window_size_class(&ctx) == .Medium, "1400px @2x = 700dp -> Medium")
	_ = ui.end_frame(&ctx)

	ui.begin_frame(&ctx, {1000, 800}, 1.0, 32)
	testing.expect(t, window_size_class(&ctx) == .Expanded, "1000dp -> Expanded")

	// Scopes push & pop cleanly.
	custom_shapes := DEFAULT_SHAPES
	custom_shapes.medium = 20
	custom_typo := DEFAULT_TYPOGRAPHY
	custom_typo[.Body_Large].font_size = 18

	testing.expect(t, current_motion(&ctx) == .Standard)
	if motion_scope(&ctx, .Expressive) {
		testing.expect(t, current_motion(&ctx) == .Expressive)
	}
	testing.expect(t, current_motion(&ctx) == .Standard, "motion_scope restores on exit")

	if shapes_scope(&ctx, custom_shapes) {
		testing.expect(t, current_shapes(&ctx).medium == 20)
	}
	testing.expect(t, current_shapes(&ctx).medium == DEFAULT_SHAPES.medium)

	if typography_scope(&ctx, custom_typo) {
		testing.expect(t, current_typography(&ctx)[.Body_Large].font_size == 18)
	}
	testing.expect(t, current_typography(&ctx)[.Body_Large].font_size == 16)

	// Composable scopes, chips, range_slider, badges, and filtered text_field.
	tf: Text_Field_State
	defer text_field_state_destroy(&tf)
	lo: f32 = 20
	hi: f32 = 80
	dlg_open := true
	back_hit := false
	max_dec := 2

	if ui.column_scope(&ctx, ui.Options{key = ui.key_from(0, "r2"), width = ui.fill(), height = ui.fill()}) {
		if top_bar_scope(&ctx, ui.key_from(0, "tb"), "Title", {show_back = true}, &back_hit) {
			badge_dot(&ctx)
			badge_count(&ctx, 120)
		}
		if button_scope(&ctx, ui.key_from(0, "bs"), .Tonal, {bg = ui.rgb(40, 80, 120)}) {
			text(&ctx, "Custom")
		}
		_ = button(&ctx, ui.key_from(0, "bi"), "Add", .Filled, {icon = "+"})
		if list_tile_scope(&ctx, ui.key_from(0, "lt"), {show_divider = true}) {
			text(&ctx, "Custom Tile")
		}
		_ = assist_chip(&ctx, ui.key_from(0, "ac"), "Assist", {icon = "★", elevated = true})
		_, _ = input_chip(&ctx, ui.key_from(0, "ic"), "Tag", true, true)
		_ = suggestion_chip(&ctx, ui.key_from(0, "sc"), "Try this")
		_ = range_slider(&ctx, ui.key_from(0, "rs"), &lo, &hi, {min = 0, max = 100, steps = 10})
		_, _ = text_field(&ctx, ui.key_from(0, "tf_dec"), &tf, .Filled, {
			label       = "Amount",
			prefix      = "$",
			suffix      = "USD",
			obscure     = false,
			max_length  = 10,
			on_filter   = filter_decimal,
			filter_user = &max_dec,
		})
		if dialog_scope(&ctx, ui.key_from(0, "dlg"), &dlg_open, "Custom Dialog") {
			text(&ctx, "Body widget")
		}
	}
	testing.expect(t, ui.end_frame(&ctx) == .None, "all composable M3 scopes & widgets lay out cleanly")

	// Direct unit check on M3 text filters.
	buf := make([dynamic]u8)
	defer delete(buf)
	append(&buf, ..transmute([]u8)string("42.50"))
	testing.expect(t, filter_decimal("", &buf, &max_dec), "42.50 passes 2-decimal filter")
	append(&buf, '1')
	testing.expect(t, !filter_decimal("42.50", &buf, &max_dec), "42.501 rejected by 2-decimal filter")
	clear(&buf)
	append(&buf, ..transmute([]u8)string("abc"))
	testing.expect(t, filter_uppercase("", &buf, nil) && string(buf[:]) == "ABC", "uppercase filter transforms")
}

package widgets

import "core:testing"
import ui "chiib:ui"
import r "chiib:render"

@(test)
test_theme_presets_and_chart_palette :: proc(tst: ^testing.T) {
	testing.expect(tst, theme_dark() == theme_catppuccin_mocha(), "theme_dark defaults to Catppuccin Mocha")
	testing.expect(tst, theme_light() == theme_catppuccin_latte(), "theme_light defaults to Catppuccin Latte")

	presets := []Theme{
		theme_catppuccin_mocha(),
		theme_catppuccin_latte(),
		theme_one_dark(),
		theme_one_light(),
		theme_gruvbox_dark(),
		theme_gruvbox_light(),
		theme_ayu_dark(),
	}
	for th in presets {
		testing.expect(tst, th.colors.background != 0 && th.colors.surface != 0 && th.colors.on_surface != 0)
		testing.expect(tst, th.overlay.blur_radius > 0 && th.overlay.surface_alpha > 0 && th.overlay.surface_alpha < 255)
		testing.expect(tst, th.overlay.noise > 0 && th.overlay.noise <= 0.1, "default theme includes subtle frosted glass noise")
		for col in th.colors.chart_palette {
			testing.expect(tst, (u32(col) >> 24) == 255, "chart palette colors are opaque sRGB8")
		}
	}
}

@(test)
test_overlay_backdrop_blur_toggle :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	K_HOST :: u64(0xB10001)
	K_MODAL :: u64(0xB10002)

	// Default theme (blur_radius > 0) emits Backdrop_Blur effect + crisp border after it.
	mst := Modal_State{open = true}
	ui.begin_frame(&ctx, ui.Vec2{800, 600}, 1, 0)
	ui.column(&ctx, ui.Options{key = K_HOST, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
	if modal_begin(&ctx, K_MODAL, &mst) {
		ui.box(&ctx, ui.Options{width = ui.sizing_fixed(100), height = ui.sizing_fixed(20)})
		_ = modal_end(&ctx, K_MODAL)
	}
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)

	blur_idx := -1
	blur_noise: f32 = 0
	border_after_blur := false
	for cmd, ci in ctx.cmds.cmds {
		if cmd.tag == .Effect && ctx.cmds.effects[cmd.payload].kind == .Backdrop_Blur {
			blur_idx = ci
			blur_noise = ctx.cmds.effects[cmd.payload].noise_amount
		} else if blur_idx >= 0 && cmd.tag == .Rect {
			p := ctx.cmds.rects[cmd.payload]
			if p.fill.a == 0 && p.border_w > 0 {
				border_after_blur = true
			}
		}
	}
	testing.expect(tst, blur_idx >= 0, "default theme emits Backdrop_Blur for modal")
	testing.expect(tst, blur_noise > 0, "default frosted overlay emits subtle noise")
	testing.expect(tst, border_after_blur, "modal border renders after Backdrop_Blur")

	// Theme with noise = 0 keeps blur but emits noise_amount == 0.
	clean := theme_dark()
	clean.overlay.noise = 0
	ui.begin_frame(&ctx, ui.Vec2{800, 600}, 1, 8)
	theme_scope(&ctx, &clean)
	ui.column(&ctx, ui.Options{key = K_HOST, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
	if modal_begin(&ctx, K_MODAL, &mst) {
		ui.box(&ctx, ui.Options{width = ui.sizing_fixed(100), height = ui.sizing_fixed(20)})
		_ = modal_end(&ctx, K_MODAL)
	}
	ui.end(&ctx)
	theme_scope_end(&ctx, &clean)
	ui.end_frame(&ctx)

	clean_noise: f32 = -1
	for cmd in ctx.cmds.cmds {
		if cmd.tag == .Effect && ctx.cmds.effects[cmd.payload].kind == .Backdrop_Blur {
			clean_noise = ctx.cmds.effects[cmd.payload].noise_amount
		}
	}
	testing.expect(tst, clean_noise == 0, "theme.overlay.noise = 0 disables blur grain")

	// Opaque theme (blur_radius == 0) emits zero Backdrop_Blur effects.
	opaque := theme_dark()
	opaque.overlay.blur_radius = 0
	ui.begin_frame(&ctx, ui.Vec2{800, 600}, 1, 16)
	theme_scope(&ctx, &opaque)
	ui.column(&ctx, ui.Options{key = K_HOST, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
	if modal_begin(&ctx, K_MODAL, &mst) {
		ui.box(&ctx, ui.Options{width = ui.sizing_fixed(100), height = ui.sizing_fixed(20)})
		_ = modal_end(&ctx, K_MODAL)
	}
	ui.end(&ctx)
	theme_scope_end(&ctx, &opaque)
	ui.end_frame(&ctx)

	blur_count := 0
	for cmd in ctx.cmds.cmds {
		if cmd.tag == .Effect && ctx.cmds.effects[cmd.payload].kind == .Backdrop_Blur {
			blur_count += 1
		}
	}
	testing.expect_value(tst, blur_count, 0)
}

@(test)
test_format_chord_and_kbd :: proc(tst: ^testing.T) {
	buf: [64]u8

	c1, ok1 := ui.chord_parse("Ctrl+Shift+K")
	testing.expect(tst, ok1)
	testing.expect_value(tst, format_chord(buf[:], c1), "Ctrl+Shift+K")

	c2, ok2 := ui.chord_parse("Alt+F4")
	testing.expect(tst, ok2)
	testing.expect_value(tst, format_chord(buf[:], c2), "Alt+F4")

	c3, ok3 := ui.chord_parse("Ctrl++")
	testing.expect(tst, ok3)
	testing.expect_value(tst, format_chord(buf[:], c3), "Ctrl++")

	testing.expect_value(tst, format_chord(buf[:], ui.Chord_Spec{}), "")

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, ui.Vec2{300, 100}, 1, 0)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(40)})
	kbd(&ctx, "Ctrl+Shift+K")
	kbd_chord(&ctx, c2)
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)

	// 3 caps for Ctrl+Shift+K + 2 caps for Alt+F4 = 5 cap rects.
	rect_cnt := 0
	for cmd in ctx.cmds.cmds {
		if cmd.tag == .Rect { rect_cnt += 1 }
	}
	testing.expect_value(tst, rect_cnt, 5)
}

@(test)
test_palette_inline_rebind :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	K_HOST :: u64(0xB20001)
	K_PAL :: u64(0xB20002)

	entries := []Palette_Entry{
		{title = "Toggle sidebar", hint = "Ctrl+B", rebindable = true},
		{title = "Static command", hint = "F1", rebindable = false},
	}
	st: Palette_State
	defer palette_state_destroy(&st)

	step_pal :: proc(ctx: ^ui.Context, entries: []Palette_Entry, st: ^Palette_State, t_ms: i64) -> Palette_Outcome {
		ui.begin_frame(ctx, ui.Vec2{800, 600}, 1, t_ms)
		ui.column(ctx, ui.Options{key = K_HOST, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
		out := palette(ctx, K_PAL, entries, {}, st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}

	// Open palette (frame 1 focuses query, frame 2 settles).
	_ = step_pal(&ctx, entries, &st, 0)
	_ = step_pal(&ctx, entries, &st, 16)
	testing.expect(tst, !st.rebinding)

	// Alt+Enter starts rebinding selected row 0.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter, mods = ui.Mods_Alt})
	out1 := step_pal(&ctx, entries, &st, 32)
	testing.expect_value(tst, out1.kind, Palette_Outcome_Kind.Open)
	testing.expect(tst, st.rebinding && st.rebind_index == 0, "Alt+Enter enters rebind mode")

	// Escape cancels rebind without dismissing the palette.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape, mods = 0})
	out2 := step_pal(&ctx, entries, &st, 48)
	testing.expect_value(tst, out2.kind, Palette_Outcome_Kind.Open)
	testing.expect(tst, !st.rebinding && !st.has_closing, "Escape cancels rebind without closing palette")

	// Re-enter rebind and capture Ctrl+Shift+P.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter, mods = ui.Mods_Alt})
	_ = step_pal(&ctx, entries, &st, 64)
	testing.expect(tst, st.rebinding)

	ui.push_event(&ctx, ui.Event{kind = .Key, base = 'P', mods = ui.Mods_Ctrl | ui.Mods_Shift})
	out3 := step_pal(&ctx, entries, &st, 80)
	testing.expect_value(tst, out3.kind, Palette_Outcome_Kind.Rebind)
	testing.expect_value(tst, out3.index, i32(0))
	testing.expect(tst, !out3.cleared)
	testing.expect_value(tst, out3.chord.base, rune('p'))
	testing.expect_value(tst, out3.chord.mods, ui.Mods_Ctrl | ui.Mods_Shift)
	testing.expect(tst, !st.rebinding && !st.has_closing, "rebind completes while keeping palette open")

	// Re-enter rebind and press Backspace to clear shortcut.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter, mods = ui.Mods_Alt})
	_ = step_pal(&ctx, entries, &st, 96)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Backspace, mods = 0})
	out4 := step_pal(&ctx, entries, &st, 112)
	testing.expect_value(tst, out4.kind, Palette_Outcome_Kind.Rebind)
	testing.expect_value(tst, out4.index, i32(0))
	testing.expect(tst, out4.cleared, "Backspace clears shortcut")
}

#+build linux:android
package main

// android_demo — Android showcase app exercising safe-inset layout,
// fling/overscroll scrolling, long-press context menu, pinch/two-finger pan,
// COLR v1 emoji rendering, text_input with IME/clipboard, predictive-back
// modal, rotation preTransform, and background/foreground preservation.

import "core:fmt"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"
import and "chiib:platform/android"

LIST_CARDS :: 40

State :: struct {
	inited:        bool,
	count:         int,
	chip_a:        bool,
	chip_b:        bool,
	toggle_on:     bool,
	scroll:        ui.Scroll_State,
	row_taps:      [LIST_CARDS]int,
	card_taps:     [LIST_CARDS]int,
	card_lp:       [LIST_CARDS]ui.Long_Press_State,
	last_tap:      int,
	input:         wdg.Text_Input_State,
	modal:         wdg.Modal_State,
	menu_open:     bool,
	menu_card:     int,
	menu_anim:     wdg.Menu_Anim,
	pinch:         ui.Pinch_Pan_State,
	pinch_scale:   f32,
	pinch_offset:  ui.Vec2,
	status_buf:    [256]u8,
	status_len:    int,
	pointer_kind:  ui.Pointer_Kind,
	pressure:      f32,
	has_pointer:   bool,
	frame_count:   u64,
	back_cancels:  int,
	ime_done:      int,
	last_logged_scroll_y: ui.Px,
	last_logged_progress: f32,
}

@(private = "file")
set_status :: proc(st: ^State, text: string) {
	n := min(len(text), len(st.status_buf))
	copy(st.status_buf[:n], transmute([]u8)text[:n])
	st.status_len = n
}

@(private = "file")
append_initial_text :: proc(st: ^State, text: string) {
	for i in 0..<len(text) { append(&st.input.text, text[i]) }
	st.input.anchor = i32(len(st.input.text))
	st.input.head = st.input.anchor
}

@(private = "file")
abs_f32 :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

@(private = "file")
pointer_kind_text :: proc(kind: ui.Pointer_Kind) -> string {
	switch kind {
	case .Mouse: return "mouse"
	case .Touch: return "touch"
	case .Pen: return "pen"
	}
	return "?"
}

@(private = "file")
small_button :: proc(ctx: ^ui.Context, key: u64, text: string, theme: ^wdg.Theme) -> bool {
	sig := ui.signal(ctx, key)
	bg := theme.colors.surface_raised
	border := theme.colors.border_raised
	if sig.hovering {
		bg = theme.colors.surface_hover
		border = theme.colors.border_hover
	}
	if ui.row_scope(ctx, ui.Options{
		key = key,
		width = ui.sizing_fixed(ui.dp(ctx, 64)), height = ui.sizing_fixed(ui.dp(ctx, 32)),
		bg = bg, border = border, border_w = ui.dp(ctx, theme.shapes.border_w),
		radius = ui.dp(ctx, theme.shapes.radius_m),
		clickable = true, focusable = true,
		pad = ui.dp_inset(ctx, 10, 4, 10, 4),
		justify = .Center, cross = .Center,
		sem = ui.Sem_Opts{role = .Button, label = text},
	}) {
		ui.label(ctx, text, ui.Options{
			font_size = ui.dp(ctx, theme.text.small),
			text_color = theme.colors.on_surface,
			wrap = .None, no_select = true, hit = .Ignore,
		})
	}
	return sig.left_clicked
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	if st == nil { return }
	if !st.inited { st.inited = true }
	st.frame_count += 1

	for ev in ctx.events {
		if ev.kind == .Press || ev.kind == .Move {
			st.pointer_kind = ev.pointer_kind
			st.pressure = ev.pressure
			st.has_pointer = true
		}
	}

	theme := wdg.theme_dark()
	_ = wdg.theme_scope(ctx, &theme) // default widget styles use this theme for the build
	ins := ui.safe_insets(ctx)
	root := ui.key_from(0, "android_demo")
	root_pad := ui.Inset{
		l = ui.Px(ins.left) + ui.dp(ctx, 12),
		t = ui.Px(ins.top) + ui.dp(ctx, 10),
		r = ui.Px(ins.right) + ui.dp(ctx, 12),
		b = ui.Px(ins.bottom) + ui.dp(ctx, 8),
	}

	if ui.inert_scope(ctx, st.modal.open) {
		if ui.column_scope(ctx, ui.Options{
			key = root, width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
			clip = .Bound,
			pad = root_pad, gap = ui.dp(ctx, 6),
			font = ctx.default_font,
			font_size = ui.dp(ctx, theme.text.body),
			text_color = theme.colors.on_surface,
		}) {

			// Header
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				wdg.text_title(ctx, "chiib Android", {width = ui.sizing_grow(1), wrap = .None, no_select = true})
				frame_buf: [48]u8
				wdg.text_caption(ctx, fmt.bprintf(frame_buf[:], "frames %d", st.frame_count), {
					wrap = .None, no_select = true,
				})
			}

			// Counter + chips + toggle row.
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 6), cross = .Center}) {
				if wdg.chip(ctx, ui.key_from(root, "count_btn"), "Counter +1", false) {
					st.count += 1
					log_buf: [64]u8
					and.android_log_info(fmt.bprintf(log_buf[:], "demo: counter=%d", st.count))
				}
				count_buf: [48]u8
				ui.label(ctx, fmt.bprintf(count_buf[:], "Count: %d", st.count), ui.Options{
					font_size = ui.dp(ctx, theme.text.body), text_color = theme.colors.on_surface,
					wrap = .None, no_select = true, hit = .Ignore,
				})
				if wdg.chip(ctx, ui.key_from(root, "chip_a"), "Chip A", st.chip_a) {
					st.chip_a = !st.chip_a
					log_buf: [64]u8
					and.android_log_info(fmt.bprintf(log_buf[:], "demo: chip_a=%v", st.chip_a))
				}
				if wdg.chip(ctx, ui.key_from(root, "chip_b"), "Chip B", st.chip_b) {
					st.chip_b = !st.chip_b
					log_buf: [64]u8
					and.android_log_info(fmt.bprintf(log_buf[:], "demo: chip_b=%v", st.chip_b))
				}
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				if wdg.toggle(ctx, ui.key_from(root, "toggle"), "Toggle", &st.toggle_on) {
					log_buf: [64]u8
					and.android_log_info(fmt.bprintf(log_buf[:], "demo: toggle=%v", st.toggle_on))
				}
				if wdg.chip(ctx, ui.key_from(root, "open_modal"), "Open modal", st.modal.open) {
					st.modal.open = true
					and.android_log_info("demo: modal opened")
				}
				if st.last_tap >= 0 {
					tap_buf: [64]u8
					ui.label(ctx, fmt.bprintf(tap_buf[:], "last tap: card %d", st.last_tap + 1), ui.Options{
						font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
						wrap = .None, no_select = true, hit = .Ignore,
					})
				}
			}

			// COLR v1 emoji showcase row.
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				ui.label(ctx, "COLR v1 emoji", ui.Options{
					font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
					wrap = .None, no_select = true, hit = .Ignore,
				})
				ui.label(ctx, "🚀🔥🎨🧪🎉😀👍❤️👨‍👩‍👧‍👦👋🏽🇺🇸", ui.Options{
					width = ui.sizing_grow(1), font_size = ui.dp(ctx, 22),
					text_color = theme.colors.on_surface,
					wrap = .None, no_select = true, hit = .Ignore,
				})
			}

			// Pinch-to-zoom / two-finger pan card.
			pinch_key := ui.key_from(root, "pinch_card")
			pinch_res := ui.pinch_pan(ctx, pinch_key, &st.pinch)
			if pinch_res.active {
				ns := st.pinch_scale * pinch_res.scale_delta
				if ns < 0.5 { ns = 0.5 }
				if ns > 4.0 { ns = 4.0 }
				st.pinch_scale = ns
				st.pinch_offset.x += pinch_res.pan_delta.x
				st.pinch_offset.y += pinch_res.pan_delta.y
			}
			if pinch_res.started {
				and.android_log_info("demo: pinch/pan started")
			}
			if pinch_res.ended {
				log_buf: [96]u8
				and.android_log_info(fmt.bprintf(log_buf[:], "demo: pinch/pan ended scale=%.2f", st.pinch_scale))
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				ui.label(ctx, "Pinch & pan (2 fingers)", ui.Options{
					font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
					wrap = .None, no_select = true, hit = .Ignore,
				})
				pinch_buf: [96]u8
				pinch_text := fmt.bprintf(pinch_buf[:], "%.2fx · c %.0f,%.0f · pan %.0f,%.0f",
					st.pinch_scale, f32(pinch_res.centroid.x), f32(pinch_res.centroid.y),
					f32(st.pinch_offset.x), f32(st.pinch_offset.y))
				ui.label(ctx, pinch_text, ui.Options{
					font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
					wrap = .None, no_select = true, hit = .Ignore,
				})
				if wdg.chip(ctx, ui.key_from(root, "pinch_reset"), "Reset", false) {
					st.pinch_scale = 1.0
					st.pinch_offset = {}
					set_status(st, "pinch/pan reset")
					and.android_log_info("demo: pinch/pan reset")
				}
			}
			{
				if ui.absolute_scope(ctx, ui.Options{
					key = pinch_key, width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 90)),
					bg = theme.colors.surface, radius = ui.dp(ctx, theme.shapes.radius_m),
					clip = .Local,
				}) {
					cell_base := ui.dp(ctx, 20)
					gap := ui.dp(ctx, 2)
					for gy in 0..<5 {
						for gx in 0..<10 {
							cell := ui.Px(f32(cell_base) * st.pinch_scale)
							px := st.pinch_offset.x + ui.Px(f32(gx) * f32(cell))
							py := st.pinch_offset.y + ui.Px(f32(gy) * f32(cell))
							w := cell - gap
							if w < ui.dp(ctx, 1) { w = ui.dp(ctx, 1) }
							col := ((gx + gy) % 3 == 0) ? theme.colors.accent :
								((gx + gy) % 3 == 1) ? theme.colors.surface_selected : theme.colors.surface_raised
							ui.box(ctx, ui.Options{
								width = ui.sizing_fixed(w), height = ui.sizing_fixed(w),
								fixed_pos = {px, py}, bg = col,
								radius = ui.dp(ctx, 2), hit = .Ignore,
							})
						}
					}
				}
			}

			// Live scroll velocity / overscroll readout.
			scroll_key := ui.key_from(root, "scroll")
			scroll_read_buf: [128]u8
			ui.label(ctx, fmt.bprintf(scroll_read_buf[:],
				"v %.0f,%.0f · overscroll %.1f,%.1f · %d cards",
				st.scroll.vx, st.scroll.vy, f32(st.scroll.overscroll_x), f32(st.scroll.overscroll_y), LIST_CARDS), ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				wrap = .None, no_select = true, hit = .Ignore,
			})

			// Fling + overscroll + long-press card list.
			sopts := ui.Scroll_Opts{
				key = scroll_key,
				width = ui.fill(1), height = ui.fill(1),
				bg = theme.colors.surface,
				radius = ui.dp(ctx, theme.shapes.radius_m),
				axes = {.Y},
			}
			if ui.scroll_scope(ctx, sopts, &st.scroll) {
				if ui.column_scope(ctx, ui.Options{
					width = ui.sizing_fill(1), height = ui.sizing_fit(),
					pad = ui.dp_inset(ctx, 8, 8, 8, 8), gap = ui.dp(ctx, 6),
				}) {
					for i in 0..<LIST_CARDS {
						card_key := ui.key_from_i(scroll_key, "card", u64(i))
						tap_key := ui.key_from_i(card_key, "tap", u64(i))
						selected := st.last_tap == i
						card_sig := ui.signal(ctx, card_key)
						if ui.row_scope(ctx, ui.Options{
							key = card_key, width = ui.fill(1), height = ui.sizing_fit(),
							bg = selected ? theme.colors.surface_selected : theme.colors.surface_raised,
							radius = ui.dp(ctx, theme.shapes.radius_s),
							pad = ui.dp_inset(ctx, 10, 6, 8, 6),
							gap = ui.dp(ctx, 8), cross = .Center,
							clickable = true,
						}) {
							if ui.long_press(ctx, card_key, &st.card_lp[i], 500) {
								st.menu_open = true
								st.menu_card = i
								st.menu_anim = {}
								menu_buf: [96]u8
								set_status(st, fmt.bprintf(st.status_buf[:], "long press: card %d", i + 1))
								and.android_log_info(fmt.bprintf(menu_buf[:], "demo: long press card %d", i + 1))
							}
							if card_sig.left_clicked {
								st.card_taps[i] += 1
								st.last_tap = i
								card_log: [96]u8
								and.android_log_info(fmt.bprintf(card_log[:], "demo: card %d click x%d", i + 1, st.card_taps[i]))
							}
							card_buf: [96]u8
							ui.label(ctx, fmt.bprintf(card_buf[:], "Card %02d — fling, tap-stop, hold", i + 1), ui.Options{
								width = ui.sizing_grow(1),
								font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
								wrap = .None, no_select = true, hit = .Ignore,
							})
							tap_label_buf: [32]u8
							tap_label := fmt.bprintf(tap_label_buf[:], "Tap %d", st.row_taps[i])
							if wdg.chip(ctx, tap_key, tap_label, false) {
								st.row_taps[i] += 1
								st.last_tap = i
								log_buf: [64]u8
								and.android_log_info(fmt.bprintf(log_buf[:], "demo: card %d tap x%d", i + 1, st.row_taps[i]))
							}
						}
					}
				} // scroll content column
				ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
			}
			if st.scroll.scroll_y != st.last_logged_scroll_y {
				st.last_logged_scroll_y = st.scroll.scroll_y
				scroll_log: [120]u8
				and.android_log_info(fmt.bprintf(scroll_log[:], "demo: scroll_y=%.0f vy=%.0f os=%.1f",
					f32(st.scroll.scroll_y), st.scroll.vy, f32(st.scroll.overscroll_y)))
			}

			// Text input + clipboard actions.
			input_key := ui.key_from(root, "input")
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 6), cross = .Center}) {
				topts := wdg.text_input_default()
				topts.placeholder = "Type emoji/text (Gboard + clipboard)"
				field_was_focused := ctx.focus_id_prev == input_key
				res := wdg.text_input(ctx, input_key, ui.Options{
					width = ui.sizing_fill(1), height = ui.sizing_fixed(ui.dp(ctx, 36)),
					font_size = ui.dp(ctx, theme.text.field),
				}, topts, &st.input)
				action := ui.ime_action_take(ctx, input_key)
				if res.focus_gained { and.android_log_info("demo: input focused") }
				if res.focus_lost { and.android_log_info("demo: input focus lost") }
				if res.changed {
					changed_buf: [128]u8
					and.android_log_info(fmt.bprintf(changed_buf[:], "demo: input changed len=%d", len(st.input.text)))
				}
				if res.committed || action == .Done {
					st.ime_done += 1
					ui.set_focus(ctx, 0)
					status_buf: [256]u8
					set_status(st, fmt.bprintf(status_buf[:], "IME done #%d: %s", st.ime_done, string(st.input.text[:])))
					done_buf: [256]u8
					and.android_log_info(fmt.bprintf(done_buf[:], "demo: ime done #%d len=%d text=%s",
						st.ime_done, len(st.input.text), string(st.input.text[:])))
				}
				if small_button(ctx, ui.key_from(root, "copy"), "Copy", &theme) {
					ui.clipboard_set(ctx, string(st.input.text[:]))
					if field_was_focused { ui.set_focus(ctx, input_key) }
					status_buf: [128]u8
					set_status(st, fmt.bprintf(status_buf[:], "copied %d bytes to clipboard", len(st.input.text)))
					copy_buf: [96]u8
					and.android_log_info(fmt.bprintf(copy_buf[:], "demo: copy %d bytes", len(st.input.text)))
				}
				if small_button(ctx, ui.key_from(root, "paste"), "Paste", &theme) {
					ctx.clipboard_paste_req = true
					ui.set_focus(ctx, input_key)
					set_status(st, "clipboard paste requested")
					and.android_log_info("demo: paste requested")
				}
				if small_button(ctx, ui.key_from(root, "clear"), "Clear", &theme) {
					clear(&st.input.text)
					st.input.anchor = 0
					st.input.head = 0
					if field_was_focused { ui.set_focus(ctx, input_key) }
					set_status(st, "field cleared")
					and.android_log_info("demo: field cleared")
				}
			}

			// Status footer (logical/physical extents, scale, insets, pointer, frames).
			pw, ph, lw, lh := sh.shell_android_display_size()
			pkind := st.has_pointer ? pointer_kind_text(st.pointer_kind) : "none"
			footer1_buf: [160]u8
			footer1 := fmt.bprintf(footer1_buf[:], "phys %dx%d · log %dx%d · scale %.2f",
				pw, ph, lw, lh, ctx.scale)
			ui.label(ctx, footer1, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, no_select = true, wrap = .None,
			})
			footer2_buf: [192]u8
			footer2 := fmt.bprintf(footer2_buf[:],
				"insets %.0f/%.0f/%.0f/%.0f · ptr %s p=%.2f · frames %d · done %d",
				ins.top, ins.right, ins.bottom, ins.left, pkind, st.pressure, st.frame_count, st.ime_done)
			ui.label(ctx, footer2, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, no_select = true, wrap = .None,
			})
			status_text := st.status_len > 0 ? string(st.status_buf[:st.status_len]) : "ready"
			ui.label(ctx, status_text, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.accent, no_select = true, wrap = .None,
			})

		}

		// Long-press card context menu (floats over the root).
		if st.menu_open && st.menu_card >= 0 && st.menu_card < LIST_CARDS {
			anchor_key := ui.key_from_i(scroll_key, "card", u64(st.menu_card))
			items := []wdg.Menu_Item{
				wdg.menu_item("Pin card"),
				wdg.menu_item("Clear tap count"),
				wdg.menu_item("Copy status"),
			}
			menu_key := ui.key_from(root, "card_menu")
			out := wdg.menu(ctx, menu_key, wdg.Menu_At{anchor = anchor_key, side = .Below, align = .Start},
				items, wdg.menu_style_themed(ctx, &theme), &st.menu_anim)
			switch out.kind {
			case .Chosen:
				log_buf: [96]u8
				switch out.index {
				case 0:
					set_status(st, fmt.bprintf(st.status_buf[:], "pinned card %d", st.menu_card + 1))
				case 1:
					st.card_taps[st.menu_card] = 0
					st.row_taps[st.menu_card] = 0
					set_status(st, fmt.bprintf(st.status_buf[:], "cleared card %d taps", st.menu_card + 1))
				case 2:
					set_status(st, fmt.bprintf(st.status_buf[:], "copied status for card %d", st.menu_card + 1))
				}
				and.android_log_info(fmt.bprintf(log_buf[:], "demo: menu card %d choice %d", st.menu_card + 1, out.index))
				st.menu_open = false
			case .Dismissed:
				set_status(st, st.menu_card >= 0 ? fmt.bprintf(st.status_buf[:], "menu dismissed (card %d)", st.menu_card + 1) : "menu dismissed")
				st.menu_open = false
			case .Open:
			}
		}

		// Predictive-back modal (floats over the root).
		modal_key := ui.key_from(root, "modal")
		back_dismiss := false
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.modal, &modal_outcome) {
			ui.label(ctx, "Predictive back", ui.Options{
				font_size = ui.dp(ctx, theme.text.title), text_color = theme.colors.on_surface,
				no_select = true,
			})
			ui.label(ctx, "Swipe from the edge; release to dismiss, cancel to keep it open.", ui.Options{
				font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
				no_select = true,
			})
			prog, active := ui.back_progress(ctx)
			p := clamp(prog, 0, 1)
			if ui.row_scope(ctx, ui.Options{
				width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 8)),
				bg = theme.colors.surface, radius = ui.dp(ctx, theme.shapes.radius_s),
				clip = .Local,
			}) {
				if active && p > 0 {
					ui.box(ctx, ui.Options{
						width = ui.sizing_pct(p), height = ui.fill(1),
						bg = theme.colors.accent, radius = ui.dp(ctx, theme.shapes.radius_s),
					})
				}
			}
			progress_buf: [64]u8
			progress_text := active ? fmt.bprintf(progress_buf[:], "back progress: %.0f%%", p * 100) : "back progress: idle"
			ui.label(ctx, progress_text, ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				no_select = true,
			})
			if active && abs_f32(p - st.last_logged_progress) >= 0.2 {
				st.last_logged_progress = p
				prog_log: [64]u8
				and.android_log_info(fmt.bprintf(prog_log[:], "demo: back progress %.2f", p))
			}
			if !active { st.last_logged_progress = 0 }
			back_dismiss = ui.back_take(ctx)
			if back_dismiss {
				set_status(st, "predictive back committed")
				and.android_log_info("demo: predictive back committed")
			}
			if ui.back_cancelled(ctx) {
				st.back_cancels += 1
				set_status(st, "predictive back cancelled")
				and.android_log_info("demo: predictive back cancelled")
			}
			if wdg.chip(ctx, ui.key_from(modal_key, "close"), "Close modal", false) {
				back_dismiss = true
				set_status(st, "modal closed")
				and.android_log_info("demo: modal closed by button")
			}
		}
		if modal_outcome == .Dismissed || back_dismiss {
			wdg.modal_close(ctx, modal_key, &st.modal)
			if modal_outcome == .Dismissed {
				set_status(st, "modal dismissed")
				and.android_log_info("demo: modal dismissed")
			}
		}

	} // root
}

app_init :: proc(state: rawptr) {
	st := cast(^State)state
	if st == nil { return }
	st.input.text.allocator = context.allocator
	st.input.anchor = 0
	st.input.head = 0
	st.last_tap = -1
	st.count = 0
	st.chip_a = true
	st.menu_open = false
	st.menu_card = -1
	st.menu_anim = {}
	st.pinch = {}
	st.pinch_scale = 1.0
	st.pinch_offset = {}
	for i in 0..<LIST_CARDS {
		st.card_lp[i] = {}
		st.card_taps[i] = 0
		st.row_taps[i] = 0
	}
	append_initial_text(st, "Hello chiib 🚀🔥🎨😀")
	st.inited = true
}

app_deinit :: proc(state: rawptr) {
	st := cast(^State)state
	if st == nil { return }
	delete(st.input.text)
	st.input.text = nil
	st.inited = false
}

g_state: State

@(init)
android_demo_register :: proc "contextless" () {
	and.android_register_app(build, app_init, app_deinit, &g_state)
}

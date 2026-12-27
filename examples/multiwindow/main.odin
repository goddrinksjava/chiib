package main

// multiwindow — multi-window shell example with separately resizable and
// closable inspector windows, close veto with a confirm modal, Wayland
// clipboard + text-input-v3 IME, a background worker waking an idle loop via
// Shell_Handle.request_frame, and window backdrop switching across
// Opaque / Transparent / Blur.

import "core:fmt"
import "core:os"
import "core:time"
import "core:sync"
import "core:thread"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"
import pl "chiib:platform/wayland"

Worker_Arg :: struct {
	handle:  sh.Shell_Handle,
	counter: ^i32,
}

worker_proc :: proc(arg: Worker_Arg) {
	time.sleep(500 * time.Millisecond)
	sync.atomic_add(arg.counter, 1)
	sh.handle_request_frame(arg.handle)
}

Extra_State :: struct {
	key:        sh.Window_Key,
	clicks:     i32,
	text_input: wdg.Text_Input_State,
}

State :: struct {
	main_key:           sh.Window_Key,
	handle:             sh.Shell_Handle,
	veto:               bool,
	confirm:            wdg.Modal_State,
	text_input:         wdg.Text_Input_State,
	worker_count:       i32, // atomic: worker writes, build reads
	workers:            [dynamic]^thread.Thread,
	backdrop_request:   pl.Window_Backdrop,
	backdrop_effective: pl.Window_Backdrop,
	opened:             [64]sh.Window_Key,
	opened_n:           int,
	extras:             [32]Extra_State,
	extras_n:           int,
}

backdrop_label :: proc(b: pl.Window_Backdrop) -> string {
	switch b {
	case .Opaque: return "Opaque"
	case .Transparent: return "Transparent"
	case .Blur: return "Blur"
	case .Mica: return "Mica"
	case .Mica_Alt: return "Mica_Alt"
	}
	return "?"
}

extra_for :: proc(st: ^State, key: sh.Window_Key) -> ^Extra_State {
	for i in 0..<st.extras_n {
		if st.extras[i].key == key { return &st.extras[i] }
	}
	if st.extras_n >= len(st.extras) { return &st.extras[len(st.extras)-1] }
	e := &st.extras[st.extras_n]
	st.extras_n += 1
	e.key = key
	return e
}

close_secondary_windows :: proc(s: ^sh.Shell, st: ^State) {
	for i in 0..<st.opened_n {
		sh.shell_close_window(s, st.opened[i])
	}
	st.opened_n = 0
}

build_main :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, st: ^State) {
	theme := wdg.theme_dark({body = s.font_body, mono = s.font_mono})
	_ = wdg.theme_scope(ctx, &theme) // default widget styles use this theme for the build
	root := ui.key_from(u64(key), "root")
	modal_key := ui.key_from(root, "modal")
	spawn_key := ui.key_from(root, "spawn")
	veto_key := ui.key_from(root, "veto")
	wake_key := ui.key_from(root, "wake")
	bd_keys := [3]u64{
		ui.key_from(root, "bd_opaque"),
		ui.key_from(root, "bd_transparent"),
		ui.key_from(root, "bd_blur"),
	}
	text_key := ui.key_from(root, "text")
	quit_key := ui.key_from(modal_key, "quit")
	cancel_key := ui.key_from(modal_key, "cancel")

	if ui.column_scope(ctx, ui.Options{
		key = root, width = ui.fill(), height = ui.fill(),
		bg = theme.colors.background,
		pad = ui.dp_inset(ctx, 18, 18, 18, 18), gap = ui.dp(ctx, 10),
		font_size = ui.dp(ctx, theme.text.body), text_color = theme.colors.on_surface,
	}) {
		if ui.inert_scope(ctx, st.confirm.open) {
			wdg.text_title(ctx, "Multi-window shell")
			wdg.text_small(ctx, "Spawn independent windows, veto close with a confirm dialog, copy/paste + IME, wake an idle loop from a worker, and switch the window backdrop.", {
				text_color = theme.colors.on_surface_dim,
			})

			// window actions
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				if wdg.chip(ctx, spawn_key, "Open inspector window", false) {
					k, err := sh.shell_open_window(s, "chiib inspector", "chiib-multiwindow", 420, 360, .Opaque)
					if err == .None && st.opened_n < len(st.opened) {
						st.opened[st.opened_n] = k
						st.opened_n += 1
					}
				}
				wdg.toggle(ctx, veto_key, "Veto close (confirm dialog)", &st.veto)
				if wdg.chip(ctx, wake_key, "Worker wake (500 ms)", false) {
					arg := Worker_Arg{handle = st.handle, counter = &st.worker_count}
					if t := thread.create_and_start_with_poly_data(arg, worker_proc); t != nil {
						append(&st.workers, t)
					}
				}
			}

			wake_buf: [96]byte
			wake_str := fmt.bprintf(wake_buf[:], "Worker wakes: %d", sync.atomic_load(&st.worker_count))
			ui.label(ctx, wake_str, ui.Options{font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim})

			// backdrop selector + capabilities
			caps := sh.shell_window_backdrop_capabilities(s, key)
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				if wdg.chip(ctx, bd_keys[0], "Opaque", st.backdrop_request == .Opaque) {
					st.backdrop_request = .Opaque
					st.backdrop_effective = sh.shell_set_window_backdrop(s, key, pl.Window_Backdrop_Desc{kind = .Opaque})
				}
				if wdg.chip(ctx, bd_keys[1], "Transparent", st.backdrop_request == .Transparent) {
					st.backdrop_request = .Transparent
					st.backdrop_effective = sh.shell_set_window_backdrop(s, key, pl.Window_Backdrop_Desc{kind = .Transparent})
				}
				if wdg.chip(ctx, bd_keys[2], "Blur", st.backdrop_request == .Blur) {
					st.backdrop_request = .Blur
					st.backdrop_effective = sh.shell_set_window_backdrop(s, key, pl.Window_Backdrop_Desc{kind = .Blur})
				}
			}

			caps_buf: [128]byte
			caps_text: string
			if .Blur in caps {
				caps_text = fmt.bprintf(caps_buf[:], "Backdrop capabilities: Opaque, Transparent, Blur")
			} else {
				caps_text = fmt.bprintf(caps_buf[:], "Backdrop capabilities: Opaque, Transparent (no blur)")
			}
			ui.label(ctx, caps_text, ui.Options{font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim})
			eff_buf: [128]byte
			eff_text := fmt.bprintf(eff_buf[:], "Requested %s -> effective %s", backdrop_label(st.backdrop_request), backdrop_label(st.backdrop_effective))
			ui.label(ctx, eff_text, ui.Options{font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim})

			// text field: clipboard + IME
			wdg.text_small(ctx, "Clipboard + IME field (Ctrl+C / Ctrl+V; preedit appears while composing):")
			to := wdg.text_input_default()
			to.placeholder = "type or paste here"
			wdg.text_input(ctx, text_key, ui.Options{
				width = ui.fill(), height = ui.fixed(ui.dp(ctx, 32)),
				font_size = ui.dp(ctx, theme.text.field),
				pad = ui.dp_inset(ctx, 8, 4, 8, 4),
				radius = ui.dp(ctx, 4),
				bg = theme.colors.field,
			}, to, &st.text_input)
			len_buf: [64]byte
			len_text := fmt.bprintf(len_buf[:], "Characters: %d", len(st.text_input.text))
			wdg.text_caption(ctx, len_text, {text_color = theme.colors.on_surface_faint})

		}

		// Quit confirmation modal (shown when a vetoed close was requested)
		quit_now, cancel_now: bool
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.confirm, &modal_outcome) {
			wdg.text_title(ctx, "Quit?")
			wdg.text_small(ctx, "Close the main window and all inspector windows.", {
				text_color = theme.colors.on_surface_dim,
			})
			if ui.row_scope(ctx, ui.Options{width = ui.fit(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				quit_now = wdg.chip(ctx, quit_key, "Quit", false)
				cancel_now = wdg.chip(ctx, cancel_key, "Cancel", false)
			}
		}
		if quit_now {
			close_secondary_windows(s, st)
			sh.shell_close_window(s, key)
			wdg.modal_close(ctx, modal_key, &st.confirm)
		} else if cancel_now || modal_outcome == .Dismissed {
			wdg.modal_close(ctx, modal_key, &st.confirm)
		}
	}
}

build_inspector :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, st: ^State) {
	ex := extra_for(st, key)
	theme := wdg.theme_dark({body = s.font_body, mono = s.font_mono})
	_ = wdg.theme_scope(ctx, &theme) // default widget styles use this theme for the build
	root := ui.key_from(u64(key), "root")
	click_key := ui.key_from(root, "click")
	text_key := ui.key_from(root, "text")

	if ui.column_scope(ctx, ui.Options{
		key = root, width = ui.fill(), height = ui.fill(),
		bg = theme.colors.background,
		pad = ui.dp_inset(ctx, 16, 16, 16, 16), gap = ui.dp(ctx, 8),
		font_size = ui.dp(ctx, theme.text.body), text_color = theme.colors.on_surface,
	}) {
		wdg.text_title(ctx, "Inspector window")
		wdg.text_small(ctx, "Independent input, resize, and close (per-window state).", {
			text_color = theme.colors.on_surface_dim,
		})
		btn_buf: [64]byte
		btn_text := fmt.bprintf(btn_buf[:], "Clicks: %d", ex.clicks)
		if wdg.chip(ctx, click_key, btn_text, false) {
			ex.clicks += 1
		}
		to := wdg.text_input_default()
		to.placeholder = "inspector text"
		wdg.text_input(ctx, text_key, ui.Options{
			width = ui.fill(), height = ui.fixed(ui.dp(ctx, 30)),
			font_size = ui.dp(ctx, theme.text.field),
			pad = ui.dp_inset(ctx, 8, 4, 8, 4),
			radius = ui.dp(ctx, 4),
			bg = theme.colors.field,
		}, to, &ex.text_input)
	}
}

multi_build :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, state: rawptr) {
	st := cast(^State)state
	if key == st.main_key {
		build_main(s, key, ctx, st)
	} else {
		build_inspector(s, key, ctx, st)
	}
}

multi_close :: proc(s: ^sh.Shell, key: sh.Window_Key, state: rawptr) -> sh.Close_Action {
	st := cast(^State)state
	if key == st.main_key {
		if st.veto {
			st.confirm.open = true
			return .Dismiss
		}
		close_secondary_windows(s, st)
	}
	return .Close
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("multiwindow: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("multiwindow: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)

	st: State
	st.workers.allocator = context.allocator
	key, err := sh.shell_open_window(&s, "chiib multiwindow", "chiib-multiwindow", 760, 520, .Opaque)
	if err != .None {
		fmt.eprintf("multiwindow: window failed (%v)\n", err)
		os.exit(1)
	}
	st.main_key = key
	st.handle = sh.shell_handle(&s)
	st.backdrop_request = .Opaque
	st.backdrop_effective = .Opaque

	run_err := sh.shell_run_multi(&s, &st, multi_build, multi_close)

	// join worker threads before the display disappears
	for t in st.workers {
		thread.join(t)
		thread.destroy(t)
	}
	delete(st.workers)
	delete(st.text_input.text)
	for i in 0..<st.extras_n {
		delete(st.extras[i].text_input.text)
	}
	if run_err != .None {
		fmt.eprintf("multiwindow: run failed (%v)\n", run_err)
		os.exit(1)
	}
}

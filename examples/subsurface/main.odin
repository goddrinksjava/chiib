package main

// subsurface — Wayland subsurface underlay example. Opens an .Opaque window
// whose main swapchain is PRE_MULTIPLIED (opaque layer-0 clear + Wayland
// opaque-region hole subtraction), with a producer thread presenting a
// 60 Hz animated pattern directly onto a Wayland subsurface. Controls, menu,
// and modal float above the underlay; the UI-stall toggle sleeps 50 ms inside
// build while the producer keeps presenting independently.

import "core:fmt"
import "core:math"
import "core:os"
import "core:sync"
import "core:time"
import "core:thread"
import vk "vendor:vulkan"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"
import r "chiib:render"
import vk_backend "chiib:backends/vulkan"

Worker_Arg :: struct {
	presenter: sh.Subsurface_Presenter,
	backend:   ^vk_backend.Backend,
	stop:      ^u32,
	paused:    ^u32,
	speed:     ^i32,
	counter:   u64,
	start:     time.Time,
}

State :: struct {
	key:          sh.Window_Key,
	sub_id:       r.Subsurface_Id,
	presenter:    sh.Subsurface_Presenter,
	backend:      ^vk_backend.Backend,
	worker:       ^thread.Thread,
	worker_arg:   Worker_Arg,
	stop_flag:    u32,
	paused:       u32,
	speed_idx:    i32,
	overlay_mode: bool,
	stall_ui:     bool,
	menu_open:    bool,
	menu_anim:    wdg.Menu_Anim,
	modal:        wdg.Modal_State,
	scroll:       ui.Scroll_State,
}

clear_rect :: proc(frame: ^vk_backend.Subsurface_Frame, backend: ^vk_backend.Backend, x, y, w, h: f32, col: [4]f32) {
	W := f32(frame.extent.width)
	H := f32(frame.extent.height)
	x0 := clamp(x, 0, W)
	y0 := clamp(y, 0, H)
	x1 := clamp(x + w, 0, W)
	y1 := clamp(y + h, 0, H)
	if x1 <= x0 || y1 <= y0 { return }
	att := vk.ClearAttachment{
		aspectMask = {.COLOR}, colorAttachment = 0,
		clearValue = vk.ClearValue{color = vk.ClearColorValue{float32 = col}},
	}
	rect := vk.ClearRect{
		rect = vk.Rect2D{offset = {i32(x0 + 0.5), i32(y0 + 0.5)}, extent = {u32(x1 - x0 + 0.5), u32(y1 - y0 + 0.5)}},
		baseArrayLayer = 0, layerCount = 1,
	}
	backend.disp.CmdClearAttachments(frame.cmd, 1, &att, 1, &rect)
}

produce_subsurface_frame :: proc(frame: ^vk_backend.Subsurface_Frame, user: rawptr) {
	arg := cast(^Worker_Arg)user
	speed_i := sync.atomic_load(arg.speed)
	speed: f32 = 1.0
	if speed_i <= 0 { speed = 0.5 }
	if speed_i >= 2 { speed = 2.0 }
	arg.counter += 1
	phase := f32(arg.counter) * 0.055 * speed
	W := f32(frame.extent.width)
	H := f32(frame.extent.height)
	backend := arg.backend

	// base wash
	clear_rect(frame, backend, 0, 0, W, H, {0.025, 0.035, 0.06, 1.0})
	// animated colored horizontal bands
	band_h := H / 10.0
	for i in 0..<10 {
		u := f32(i) / 10.0
		bob := math.sin_f32(phase * 0.7 + u * 6.28) * 0.5 + 0.5
		col := [4]f32{0.06 + 0.18 * bob, 0.10 + 0.25 * (1.0 - bob), 0.22 + 0.30 * u, 1.0}
		clear_rect(frame, backend, 0, f32(i) * band_h, W, band_h + 1.0, col)
	}
	// vertical sweeping bar
	cx := W * (0.5 + 0.38 * math.cos_f32(phase))
	bar_w := max(W * 0.10, 8.0)
	clear_rect(frame, backend, cx - bar_w * 0.5, 0, bar_w, H, {0.95, 0.42, 0.14, 1.0})
	// horizontal counter-sweeping bar
	cy := H * (0.5 + 0.32 * math.sin_f32(phase * 1.31))
	bar_hh := max(H * 0.12, 8.0)
	clear_rect(frame, backend, 0, cy - bar_hh * 0.5, W, bar_hh, {0.16, 0.72, 0.92, 1.0})
	// pulsing center square
	pulse := 0.14 + 0.07 * math.sin_f32(phase * 2.1)
	sz := min(W, H) * pulse
	clear_rect(frame, backend, W * 0.5 - sz * 0.5, H * 0.5 - sz * 0.5, sz, sz, {0.96, 0.92, 0.42, 1.0})
}

worker_proc :: proc(arg: ^Worker_Arg) {
	for sync.atomic_load(arg.stop) == 0 {
		if sync.atomic_load(arg.paused) == 0 {
			_ = sh.subsurface_presenter_present(arg.presenter, produce_subsurface_frame, arg)
		}
		time.sleep(16 * time.Millisecond)
	}
}

stop_worker :: proc(st: ^State) {
	sync.atomic_store(&st.stop_flag, u32(1))
	if st.worker != nil {
		thread.join(st.worker)
		thread.destroy(st.worker)
		st.worker = nil
	}
}

build_ui :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, state: rawptr) {
	st := cast(^State)state
	theme := wdg.theme_dark({body = s.font_body, mono = s.font_mono})
	chip_st := wdg.chip_style_themed(ctx, &theme)
	root := ui.key_from(u64(key), "root")
	btn_menu := ui.key_from(root, "menu_btn")
	btn_dialog := ui.key_from(root, "dialog_btn")
	menu_key := ui.key_from(root, "menu")
	modal_key := ui.key_from(root, "modal")
	scroll_key := ui.key_from(root, "scroll")
	card_key := ui.key_from(root, "card")
	pause_key := ui.key_from(card_key, "pause")
	chip_keys := [3]u64{
		ui.key_from(root, "speed_slow"),
		ui.key_from(root, "speed_normal"),
		ui.key_from(root, "speed_fast"),
	}
	overlay_key := ui.key_from(root, "overlay_toggle")
	stall_key := ui.key_from(root, "stall_toggle")

	if ui.column_scope(ctx, ui.Options{
		key = root, width = ui.fill(), height = ui.fill(),
		bg = theme.colors.background,
		clip = .Bound,
		pad = ui.dp_inset(ctx, 16, 14, 16, 14), gap = ui.dp(ctx, 10),
		font = theme.fonts.body, font_size = ui.dp(ctx, theme.text.body),
		text_color = theme.colors.on_surface,
	}) {
		if ui.inert_scope(ctx, st.modal.open) {

			ui.label(ctx, "Composited subsurface (Wayland wl_subsurface + Vulkan child swapchain)", ui.Options{
				font_size = ui.dp(ctx, theme.text.title), text_color = theme.colors.on_surface,
			})
			ui.label(ctx, "The producer thread animates the card below at 60 Hz independent of UI frames. The card's rounded hole is an Erase blend over an opaque PRE_MULTIPLIED window; controls, popups and the modal render above it.", ui.Options{
				font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
			})

			// top controls
			paused_val := sync.atomic_load(&st.paused) != 0
			overlay_val := st.overlay_mode
			stall_val := st.stall_ui
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				if wdg.toggle(ctx, ui.key_from(root, "pause_toggle"), "Pause producer", &paused_val, wdg.toggle_style_themed(ctx, &theme)) {
					sync.atomic_store(&st.paused, paused_val ? u32(1) : u32(0))
				}
				if wdg.toggle(ctx, overlay_key, "Overlay layer", &overlay_val, wdg.toggle_style_themed(ctx, &theme)) {
					st.overlay_mode = overlay_val
				}
				if wdg.toggle(ctx, stall_key, "Stall UI 50 ms", &stall_val, wdg.toggle_style_themed(ctx, &theme)) {
					st.stall_ui = stall_val
				}
			}

			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				speed_now := sync.atomic_load(&st.speed_idx)
				if wdg.chip(ctx, chip_keys[0], "0.5x", speed_now == 0, chip_st) { sync.atomic_store(&st.speed_idx, i32(0)) }
				if wdg.chip(ctx, chip_keys[1], "1x", speed_now == 1, chip_st) { sync.atomic_store(&st.speed_idx, i32(1)) }
				if wdg.chip(ctx, chip_keys[2], "2x", speed_now == 2, chip_st) { sync.atomic_store(&st.speed_idx, i32(2)) }
				if wdg.chip(ctx, btn_menu, "Menu", st.menu_open, chip_st) {
					st.menu_open = true
					st.menu_anim = {}
				}
				if wdg.chip(ctx, btn_dialog, "Dialog", st.modal.open, chip_st) {
					st.modal.open = true
				}
			}

			// scrollable area containing the underlay card (scroll off to hide)
			sopts := ui.Scroll_Opts{
				key = scroll_key,
				width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 250)),
				bg = theme.colors.surface,
				radius = ui.dp(ctx, theme.shapes.radius_m),
				axes = {.Y},
			}
			if ui.scroll_scope(ctx, sopts, &st.scroll) {
				card_w := ui.dp(ctx, 460)
				card_h := ui.dp(ctx, 220)
				if ui.column_scope(ctx, ui.Options{
					width = ui.fill(1), height = ui.fit(),
					pad = ui.dp_inset(ctx, 18, 16, 18, 16), gap = ui.dp(ctx, 12),
				}) {
					if ui.absolute_scope(ctx, ui.Options{
						key = card_key,
						width = ui.fixed(card_w), height = ui.fixed(card_h),
						bg = 0,
						border = ui.pack_srgb8(255, 255, 255, 230), border_w = ui.dp(ctx, 2),
						radius = ui.dp(ctx, 16),
						shadow = ui.pack_srgb8(0, 0, 0, 170), shadow_blur = ui.dp(ctx, 18), shadow_dy = ui.dp(ctx, 6),
					}) {
						sub_layer := st.overlay_mode ? r.Subsurface_Layer.Overlay : r.Subsurface_Layer.Underlay
						ui.subsurface(ctx, st.sub_id, ui.Subsurface_Opts{layer = sub_layer})
						// translucent dark scrim above the underlay hole
						ui.box(ctx, ui.Options{
							width = ui.fixed(card_w), height = ui.fixed(card_h),
							bg = ui.pack_srgb8(0, 0, 0, 48),
							radius = ui.dp(ctx, 16), hit = .Ignore,
						})
						// clickable controls rendered directly above the underlay inside the card
						if ui.row_scope(ctx, ui.Options{
							fixed_pos = {ui.dp(ctx, 16), card_h - ui.dp(ctx, 50)},
							width = ui.fit(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center,
						}) {
							paused_now := sync.atomic_load(&st.paused) != 0
							if wdg.chip(ctx, pause_key, paused_now ? "Play" : "Pause", paused_now, chip_st) {
								sync.atomic_store(&st.paused, paused_now ? u32(0) : u32(1))
							}
							speed_cur := sync.atomic_load(&st.speed_idx)
							if wdg.chip(ctx, ui.key_from(card_key, "slow"), "Slow", speed_cur == 0, chip_st) { sync.atomic_store(&st.speed_idx, i32(0)) }
							if wdg.chip(ctx, ui.key_from(card_key, "norm"), "Normal", speed_cur == 1, chip_st) { sync.atomic_store(&st.speed_idx, i32(1)) }
							if wdg.chip(ctx, ui.key_from(card_key, "fast"), "Fast", speed_cur == 2, chip_st) { sync.atomic_store(&st.speed_idx, i32(2)) }
						}
					} // card

					// tall spacer so the card can be scrolled completely off-screen
					ui.box(ctx, ui.Options{
						width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 300)),
						bg = 0,
					})
				} // scroll content column
			}

			ui.label(ctx, "Scroll the panel to crop the subsurface live; scrolling it fully off unmaps it. Toggle Overlay to stack above the UI instead.", ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_faint,
			})

		}

		if st.menu_open {
			items := []wdg.Menu_Item{
				wdg.menu_item("Overlay above UI"),
				wdg.menu_item("Underlay below UI"),
				{label = "Disabled item", enabled = false},
			}
			out := wdg.menu(ctx, menu_key, wdg.Menu_At{anchor = btn_menu, side = .Below, align = .Start}, items, wdg.menu_style_themed(ctx, &theme), &st.menu_anim)
			switch out.kind {
			case .Chosen:
				if out.index == 0 { st.overlay_mode = true }
				if out.index == 1 { st.overlay_mode = false }
				st.menu_open = false
			case .Dismissed:
				st.menu_open = false
			case .Open:
			}
		}

		ok := false
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.modal, &modal_outcome, wdg.modal_style_themed(ctx, &theme)) {
			ui.label(ctx, "Modal over the underlay", ui.Options{
				font_size = ui.dp(ctx, theme.text.title), text_color = theme.colors.on_surface,
			})
			ui.label(ctx, "The scrim and dialog intercept clicks above the composited subsurface.", ui.Options{
				font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
			})
			if ui.row_scope(ctx, ui.Options{width = ui.fit(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				ok = wdg.chip(ctx, ui.key_from(modal_key, "ok"), "OK", false, chip_st)
				_ = wdg.chip(ctx, ui.key_from(modal_key, "cancel"), "Cancel", false, chip_st)
			}
		}
		if ok || modal_outcome == .Dismissed {
			wdg.modal_close(ctx, modal_key, &st.modal)
		}
	}

	if st.stall_ui {
		time.sleep(50 * time.Millisecond)
	}
}

multi_build :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, state: rawptr) {
	build_ui(s, key, ctx, state)
}

multi_close :: proc(s: ^sh.Shell, key: sh.Window_Key, state: rawptr) -> sh.Close_Action {
	st := cast(^State)state
	if key == st.key { stop_worker(st) }
	return .Close
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	s: sh.Shell
	if err := sh.shell_init(&s, context.allocator, font_path); err != .None {
		fmt.eprintf("subsurface: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)

	st: State
	key, err := sh.shell_open_window(&s, "chiib subsurface", "chiib-subsurface", 1040, 680, .Opaque)
	if err != .None {
		fmt.eprintf("subsurface: window failed (%v)\n", err)
		os.exit(1)
	}
	st.key = key
	st.backend = &s.backend
	id, serr := sh.shell_subsurface_create(&s, key, sh.Subsurface_Desc{layer = .Underlay})
	if serr != .None {
		fmt.eprintf("subsurface: create failed (%v)\n", serr)
		os.exit(1)
	}
	st.sub_id = id
	presenter, pok := sh.shell_subsurface_presenter(&s, key, id)
	if !pok {
		fmt.eprintf("subsurface: presenter unavailable\n")
		os.exit(1)
	}
	st.presenter = presenter
	st.worker_arg = Worker_Arg{
		presenter = presenter,
		backend = &s.backend,
		stop = &st.stop_flag,
		paused = &st.paused,
		speed = &st.speed_idx,
		start = time.now(),
	}
	st.worker = thread.create_and_start_with_poly_data(&st.worker_arg, worker_proc)

	run_err := sh.shell_run_multi(&s, &st, multi_build, multi_close)
	stop_worker(&st)
	if run_err != .None {
		fmt.eprintf("subsurface: run failed (%v)\n", run_err)
		os.exit(1)
	}
}

package main

// settings — widget gallery and conventional form layout example: Theme
// tokens and themed widget styles, chips, text fields with label focus and
// validation, restricted and free/debounced combos, collapsible sections,
// scrollable body with floating popups, command palette, anchored menu,
// icon tooltips, window decor showcase, and a Quit modal.

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"

State :: struct {
	chip_a, chip_b:   bool,
	menu_open:        bool,
	menu_anim:        wdg.Menu_Anim,
	menu_status:      [160]byte,
	menu_status_len:  int,
	modal_st:         wdg.Modal_State,
	quit:             bool,
	tip_st:           wdg.Tooltip_State,
	spin:             f32,
	inited:           bool,
	body_scroll:      ui.Scroll_State,
	name_input:       wdg.Text_Input_State,
	endpoint_input:   wdg.Text_Input_State,
	name_msg:         [64]byte,
	name_msg_len:     int,
	name_msg_ok:      bool,
	endpoint_msg:     [64]byte,
	endpoint_msg_len: int,
	endpoint_msg_ok:  bool,
	density_st:       wdg.Combo_State,
	region_st:        wdg.Combo_State,
	region_search:    [64]byte,
	region_search_len: int,
	palette_open:     bool,
	palette_st:       wdg.Palette_State,
	rename_open:      bool,
	rename_st:        wdg.Palette_State,
	advanced_open:    bool,
}

open_choose :: proc(st: ^State) {
	if st.palette_open || st.rename_open { return }
	wdg.palette_state_destroy(&st.palette_st)
	st.palette_st = {}
	st.palette_open = true
}

open_rename :: proc(st: ^State) {
	if st.palette_open || st.rename_open { return }
	wdg.palette_state_destroy(&st.rename_st)
	st.rename_st = wdg.palette_state_text("New name", "Rename")
	for b in st.name_input.text { append(&st.rename_st.query.text, b) }
	wdg.palette_state_select_on_focus(&st.rename_st)
	st.rename_open = true
}

reset_form :: proc(st: ^State) {
	wdg.combo_state_set_option(&st.density_st, 1, "Comfortable")
	wdg.combo_state_clear(&st.region_st)
	st.chip_a = false
	st.chip_b = false
	clear(&st.name_input.text)
	st.name_input.anchor = 0
	st.name_input.head = 0
	clear(&st.endpoint_input.text)
	st.endpoint_input.anchor = 0
	st.endpoint_input.head = 0
	st.region_search_len = 0
	msg := fmt.bprintf(st.menu_status[:], "form reset")
	st.menu_status_len = len(msg)
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	st.spin += f32(ctx.dt_ms) * 0.001
	ui.wake_next_frame(ctx)

	theme := wdg.theme_dark()
	_ = wdg.theme_scope(ctx, &theme) // default widget styles use this theme for the build
	body_scroll_key := ui.key_from(0, "settings_body_scroll")

	root := ui.key_from(0, "settings")
	anchor_key := ui.key_from(root, "anchor")
	menu_key := ui.key_from(root, "menu")
	modal_btn_key := ui.key_from(root, "modal_btn")
	modal_key := ui.key_from(root, "modal")
	icon1_key := ui.key_from(root, "icon1")
	icon2_key := ui.key_from(root, "icon2")
	tip_key := ui.key_from(root, "tip")
	pal_key := ui.key_from(root, "palette")
	rename_key := ui.key_from(root, "rename_palette")
	chip_keys := [2]u64{ui.key_from_i(root, "chip", 0), ui.key_from_i(root, "chip", 1)}
	cmds_btn_key := ui.key_from(root, "cmds_btn")
	rename_btn_key := ui.key_from(root, "rename_btn")
	name_key := ui.key_from(root, "name_field")
	name_label_key := ui.key_from(root, "name_label")
	endpoint_key := ui.key_from(root, "endpoint_field")
	endpoint_label_key := ui.key_from(root, "endpoint_label")
	density_key := ui.key_from(root, "density_combo")
	region_key := ui.key_from(root, "region_combo")
	adv_chip_key := ui.key_from(root, "adv_chip")
	adv_anim_key := ui.key_from(root, "adv_anim")
	adv_panel_key := ui.key_from(root, "adv_panel")

	if ui.inert_scope(ctx, st.modal_st.open) {

		if ui.chord(ctx, ui.Chord_Spec{base = 'k', mods = ui.Mods_Ctrl}) {
			open_choose(st)
		}
		if ui.chord(ctx, ui.Chord_Spec{base = 'r', mods = ui.Mods_Ctrl}) {
			open_rename(st)
		}

		// Window root: Bound clip (floats from the scroll body clip here).
		if ui.column_scope(ctx, ui.Options{
			key = root, width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
			clip = .Bound,
			pad = ui.dp_inset(ctx, 16, 14, 16, 14), gap = ui.dp(ctx, 10),
			font = theme.fonts.body,
			font_size = ui.dp(ctx, theme.text.body),
			text_color = theme.colors.on_surface,
		}) {

			// header: title + palette buttons
			if ui.row_scope(ctx, {width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				wdg.text_title(ctx, "Settings", {width = ui.sizing_grow(1)})
				if ui.row_scope(ctx, ui.Options{
					key = cmds_btn_key,
					width = ui.fixed(ui.dp(ctx, 120)), height = ui.fixed(ui.dp(ctx, 28)),
					bg = theme.colors.surface_raised, radius = ui.dp(ctx, theme.shapes.radius_m),
					border = theme.colors.border_raised, border_w = ui.dp(ctx, theme.shapes.border_w),
					clickable = true, focusable = true,
					pad = ui.dp_inset(ctx, 10, 4, 10, 4), justify = .Center, cross = .Center,
				}) {
					wdg.text_body(ctx, "Commands…", {wrap = .None, no_select = true, hit = .Ignore})
				}
				if ui.signal(ctx, cmds_btn_key).left_clicked { open_choose(st) }
				if ui.row_scope(ctx, ui.Options{
					key = rename_btn_key,
					width = ui.fixed(ui.dp(ctx, 96)), height = ui.fixed(ui.dp(ctx, 28)),
					bg = theme.colors.surface_raised, radius = ui.dp(ctx, theme.shapes.radius_m),
					border = theme.colors.border_raised, border_w = ui.dp(ctx, theme.shapes.border_w),
					clickable = true, focusable = true,
					pad = ui.dp_inset(ctx, 10, 4, 10, 4), justify = .Center, cross = .Center,
				}) {
					wdg.text_body(ctx, "Rename…", {wrap = .None, no_select = true, hit = .Ignore})
				}
				if ui.signal(ctx, rename_btn_key).left_clicked { open_rename(st) }
			}

			// chips
			if ui.row_scope(ctx, {gap = ui.dp(ctx, 8)}) {
				if wdg.chip(ctx, chip_keys[0], "Compact", st.chip_a) { st.chip_a = !st.chip_a }
				if wdg.chip(ctx, chip_keys[1], "Comfortable", st.chip_b) { st.chip_b = !st.chip_b }
			}

			// Local scrollable body inside the Bound window root
			sopts := ui.Scroll_Opts{
				key = body_scroll_key,
				width = ui.fill(1), height = ui.fill(1),
				bg = theme.colors.surface,
				radius = ui.dp(ctx, theme.shapes.radius_m),
				axes = {.Y},
			}
			if ui.scroll_scope(ctx, sopts, &st.body_scroll) {
				body_w := ctx.avail.x - 2 * ui.dp(ctx, 16) - ui.dp(ctx, 8)
				if r, ok := ui.last_rect(ctx, body_scroll_key); ok && r.w > 0 {
					body_w = r.w - ui.dp(ctx, 8)
				}
				if ui.column_scope(ctx, ui.Options{
					width = ui.sizing_fixed(body_w), height = ui.sizing_fit(),
					pad = ui.dp_inset(ctx, 14, 12, 14, 12),
					gap = ui.dp(ctx, 10),
				}) {

					// --- text fields with label focus + validation on commit ---
					ui.label(ctx, "Display name", ui.Options{
						key = name_label_key, clickable = true, no_select = true,
						font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
					})
					if ui.signal(ctx, name_label_key).left_clicked { ui.set_focus(ctx, name_key) }
					name_opts := wdg.text_input_default()
					name_opts.placeholder = "Display name"
					name_res := wdg.text_input(ctx, name_key, ui.Options{
						width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 30)),
						font_size = ui.dp(ctx, theme.text.field),
					}, name_opts, &st.name_input)
					if name_res.committed {
						if len(st.name_input.text) == 0 {
							msg := fmt.bprintf(st.name_msg[:], "Name cannot be empty")
							st.name_msg_len = len(msg)
							st.name_msg_ok = false
						} else {
							msg := fmt.bprintf(st.name_msg[:], "Name saved")
							st.name_msg_len = len(msg)
							st.name_msg_ok = true
						}
					}
					if st.name_msg_len > 0 {
						wdg.text_caption(ctx, string(st.name_msg[:st.name_msg_len]), {
							text_color = st.name_msg_ok ? theme.colors.ok : theme.colors.error,
						})
					}

					ui.label(ctx, "Endpoint URL", ui.Options{
						key = endpoint_label_key, clickable = true, no_select = true,
						font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
					})
					if ui.signal(ctx, endpoint_label_key).left_clicked { ui.set_focus(ctx, endpoint_key) }
					ep_opts := wdg.text_input_default()
					ep_opts.placeholder = "https://…"
					ep_res := wdg.text_input(ctx, endpoint_key, ui.Options{
						width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 30)),
						font_size = ui.dp(ctx, theme.text.field),
					}, ep_opts, &st.endpoint_input)
					if ep_res.committed {
						text := string(st.endpoint_input.text[:])
						valid := false
						if len(text) >= 3 {
							for i in 0..<len(text) - 2 {
								if text[i] == ':' && text[i + 1] == '/' && text[i + 2] == '/' {
									valid = true
									break
								}
							}
						}
						if valid {
							msg := fmt.bprintf(st.endpoint_msg[:], "Endpoint looks valid")
							st.endpoint_msg_len = len(msg)
							st.endpoint_msg_ok = true
						} else {
							msg := fmt.bprintf(st.endpoint_msg[:], "Endpoint needs a scheme (https://)")
							st.endpoint_msg_len = len(msg)
							st.endpoint_msg_ok = false
						}
					}
					if st.endpoint_msg_len > 0 {
						wdg.text_caption(ctx, string(st.endpoint_msg[:st.endpoint_msg_len]), {
							text_color = st.endpoint_msg_ok ? theme.colors.ok : theme.colors.error,
						})
					}

					// --- combos: restricted local filter, free + debounced search ---
					if wdg.text_color_scope(ctx, theme.colors.on_surface_dim) {
						wdg.text_small(ctx, "Density / Theme preset")
					}
					density_options := []wdg.Combo_Option{
						{label = "Compact", detail = "dense rows"},
						{label = "Comfortable", detail = "roomy rows"},
						{label = "Spacious", detail = "airy", keywords = {"wide", "large"}},
					}
					dopts := wdg.combo_opts_default()
					dopts.placeholder = "Choose a density"
					dinfo := wdg.combo(ctx, density_key, dopts, density_options, {}, &st.density_st)
					if dinfo.changed {
						name := ""
						if dinfo.choice.kind == .Option && int(dinfo.choice.index) < len(density_options) {
							name = density_options[dinfo.choice.index].label
						}
						msg := fmt.bprintf(st.menu_status[:], "density: %s", name)
						st.menu_status_len = len(msg)
					}

					if wdg.text_color_scope(ctx, theme.colors.on_surface_dim) {
						wdg.text_small(ctx, "Tag / Region (free + debounced search)")
					}
					region_options := []wdg.Combo_Option{
						{label = "North", detail = "eu-n"},
						{label = "South", detail = "eu-s"},
						{label = "West", detail = "us-w"},
						{label = "East", detail = "us-e"},
					}
					ropts := wdg.combo_opts_default()
					ropts.freedom = .Free
					ropts.debounce_ms = 150
					ropts.placeholder = "Type a tag or pick a region"
					rinfo := wdg.combo(ctx, region_key, ropts, region_options, {}, &st.region_st)
					if rinfo.search_due {
						if len(rinfo.search_query) == 0 {
							msg := fmt.bprintf(st.region_search[:], "search: (all)")
							st.region_search_len = len(msg)
						} else {
							msg := fmt.bprintf(st.region_search[:], "search: %s", rinfo.search_query)
							st.region_search_len = len(msg)
						}
					}
					if st.region_search_len > 0 {
						wdg.text_caption(ctx, string(st.region_search[:st.region_search_len]))
					}

					// --- collapsible Advanced section (anim + Local clip) ---
					if ui.row_scope(ctx, {gap = ui.dp(ctx, 8), cross = .Center}) {
						if wdg.chip(ctx, adv_chip_key, "Advanced", st.advanced_open) {
							st.advanced_open = !st.advanced_open
						}
						wdg.text_caption(ctx, st.advanced_open ? "collapse" : "expand")
					}
					adv_target: f32 = st.advanced_open ? 1 : 0
					ak := ui.anim(ctx, adv_anim_key, adv_target, 1000.0 / 60.0, 0.005)
					if ak != adv_target { ui.wake_next_frame(ctx) }
					if ak > 0.001 {
						adv_h := ui.Px(f32(ui.dp(ctx, 110)) * ak)
						if ui.column_scope(ctx, ui.Options{
							key = adv_panel_key,
							width = ui.fill(1), height = ui.sizing_fixed(adv_h),
							clip = .Local,
							bg = theme.colors.surface_raised,
							radius = ui.dp(ctx, theme.shapes.radius_m),
							pad = ui.dp_inset(ctx, theme.spacing.m, theme.spacing.s, theme.spacing.m, theme.spacing.s),
							gap = ui.dp(ctx, theme.spacing.s),
						}) {
							wdg.text_small(ctx, "Advanced options")
							wdg.text_caption(ctx, "Wrap width: 96 columns")
							wdg.text_caption(ctx, "Persist layout on exit: on")
						}
					}

					// --- anchored menu (float escapes Local scroll; clips to Bound root) ---
					if ui.row_scope(ctx, {gap = ui.dp(ctx, 8), cross = .Center}) {
						if ui.row_scope(ctx, ui.Options{
							key = anchor_key, width = ui.fixed(ui.dp(ctx, 170)), height = ui.fixed(ui.dp(ctx, 30)),
							bg = theme.colors.surface_raised, clickable = true, focusable = true,
							radius = ui.dp(ctx, theme.shapes.radius_m),
							border = theme.colors.border_raised, border_w = ui.dp(ctx, theme.shapes.border_w),
							pad = ui.dp_inset(ctx, 10, 4, 10, 4), cross = .Center,
						}) {
							wdg.text_body(ctx, "Dock position", {no_select = true})
						}
						if ui.signal(ctx, anchor_key).left_clicked {
							st.menu_open = !st.menu_open
							st.menu_anim = {}
						}
						if st.menu_open {
							items := []wdg.Menu_Item{
								wdg.menu_item("Dock to the left"),
								wdg.menu_item("Dock to the right"),
								{label = "Disabled option", enabled = false},
							}
							items[0].selected = st.chip_a
							out := wdg.menu(ctx, menu_key, wdg.Menu_At{anchor = anchor_key, side = .Below, align = .Start}, items, {}, &st.menu_anim)
							switch out.kind {
							case .Chosen:
								msg := fmt.bprintf(st.menu_status[:], "chosen: %s", items[out.index].label)
								st.menu_status_len = len(msg)
								st.menu_open = false
							case .Dismissed:
								msg := fmt.bprintf(st.menu_status[:], "menu dismissed")
								st.menu_status_len = len(msg)
								st.menu_open = false
							case .Open:
							}
						}
						wdg.text_caption(ctx, "modal / menu / palette floats escape the scroll clip")
					}

					// --- icon tooltips ---
					if ui.row_scope(ctx, {gap = ui.dp(ctx, 10)}) {
						ui.box(ctx, ui.Options{
							key = icon1_key, width = ui.fixed(ui.dp(ctx, 30)), height = ui.fixed(ui.dp(ctx, 24)),
							bg = theme.colors.surface_raised, clickable = true, radius = ui.dp(ctx, theme.shapes.radius_s),
						})
						ui.box(ctx, ui.Options{
							key = icon2_key, width = ui.fixed(ui.dp(ctx, 30)), height = ui.fixed(ui.dp(ctx, 24)),
							bg = theme.colors.surface_raised, clickable = true, radius = ui.dp(ctx, theme.shapes.radius_s),
						})
					}
					{
						tip := wdg.Tip{}
						has := false
						if ui.hovered(ctx, icon1_key) { tip = {at = {anchor = icon1_key, side = .Above, align = .Start}, text = "First icon"}; has = true }
						if ui.hovered(ctx, icon2_key) { tip = {at = {anchor = icon2_key, side = .Above, align = .Start}, text = "Second icon"}; has = true }
						wdg.tooltip(ctx, tip_key, &st.tip_st, tip, has)
					}

					// --- decor showcase ---
					if ui.row_scope(ctx, {gap = ui.dp(ctx, 12), cross = .Center}) {
						ui.box(ctx, ui.Options{
							width = ui.fixed(ui.dp(ctx, 90)), height = ui.fixed(ui.dp(ctx, 40)),
							bg = theme.colors.surface_raised,
							border = theme.colors.accent, border_w = ui.dp(ctx, 2),
							shadow = theme.colors.background, shadow_blur = ui.dp(ctx, 10), shadow_dy = ui.dp(ctx, 4),
							radius = ui.dp(ctx, theme.shapes.radius_l),
						})
						ui.box(ctx, ui.Options{
							width = ui.fixed(ui.dp(ctx, 36)), height = ui.fixed(ui.dp(ctx, 36)),
							bg = theme.colors.warn,
							radius = ui.dp(ctx, theme.shapes.radius_m),
							rotation = st.spin,
						})
					}

					// --- Quit button ---
					if ui.row_scope(ctx, {gap = ui.dp(ctx, 8), cross = .Center}) {
						if ui.row_scope(ctx, ui.Options{
							key = modal_btn_key, width = ui.fixed(ui.dp(ctx, 150)), height = ui.fixed(ui.dp(ctx, 30)),
							bg = theme.colors.surface_raised, clickable = true, focusable = true,
							radius = ui.dp(ctx, theme.shapes.radius_m),
							border = theme.colors.border_raised, border_w = ui.dp(ctx, theme.shapes.border_w),
							pad = ui.dp_inset(ctx, 10, 4, 10, 4), cross = .Center,
						}) {
							wdg.text_body(ctx, "Quit…", {wrap = .None, no_select = true})
						}
						if ui.signal(ctx, modal_btn_key).left_clicked {
							st.modal_st.open = true
						}
						wdg.text_caption(ctx, "modal: scrim press / Escape dismisses")
					}

				} // body column
				ui.scrollbar_thumb(ctx, sopts, &st.body_scroll, true)
			}

			if st.menu_status_len > 0 {
				wdg.text_small(ctx, string(st.menu_status[:st.menu_status_len]), {
					text_color = theme.colors.on_surface_dim,
				})
			}

			// --- palette (Choose + Text/Rename) ---
			if st.palette_open {
				entries := []wdg.Palette_Entry{
					{title = "Toggle compact mode", hint = "Ctrl+1", has_toggle = true, on = st.chip_a},
					{title = "Rename display name", hint = "Ctrl+R"},
					{title = "Reset form"},
				}
				out := wdg.palette(ctx, pal_key, entries, {}, &st.palette_st)
				switch out.kind {
				case .Chosen:
					st.palette_open = false
					switch out.index {
					case 0:
						st.chip_a = !st.chip_a
						msg := fmt.bprintf(st.menu_status[:], "toggled compact mode")
						st.menu_status_len = len(msg)
					case 1:
						open_rename(st)
					case 2:
						reset_form(st)
					}
				case .Dismissed:
					st.palette_open = false
					msg := fmt.bprintf(st.menu_status[:], "palette dismissed")
					st.menu_status_len = len(msg)
				case .Submitted, .Open, .Rebind:
				}
			}
			if st.rename_open {
				out := wdg.palette(ctx, rename_key, nil, {}, &st.rename_st)
				switch out.kind {
				case .Submitted:
					st.rename_open = false
					clear(&st.name_input.text)
					append(&st.name_input.text, out.text)
					st.name_input.anchor = i32(len(st.name_input.text))
					st.name_input.head = st.name_input.anchor
					msg := fmt.bprintf(st.menu_status[:], "renamed")
					st.menu_status_len = len(msg)
				case .Dismissed:
					st.rename_open = false
					msg := fmt.bprintf(st.menu_status[:], "rename dismissed")
					st.menu_status_len = len(msg)
				case .Chosen, .Open, .Rebind:
				}
			}

		}

		// --- Quit modal ---
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.modal_st, &modal_outcome) {
			wdg.text_title(ctx, "Unsaved changes")
			wdg.text_small(ctx, "Save them all and quit, discard, or keep working.", {
				text_color = theme.colors.on_surface_dim,
			})
		}
		if modal_outcome == .Dismissed {
			st.modal_st.open = false
			wdg.modal_close(ctx, modal_key, &st.modal_st)
		}

	}
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("settings: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("settings: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib settings", "chiib-settings", 640, 480); err != .None {
		fmt.eprintf("settings: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	defer {
		wdg.tooltip_destroy(&st.tip_st)
		wdg.palette_state_destroy(&st.palette_st)
		wdg.palette_state_destroy(&st.rename_st)
		wdg.combo_state_destroy(&st.density_st)
		wdg.combo_state_destroy(&st.region_st)
		delete(st.name_input.text)
		delete(st.endpoint_input.text)
	}
	append(&st.name_input.text, "Operations")
	st.name_input.anchor = i32(len(st.name_input.text))
	st.name_input.head = st.name_input.anchor
	append(&st.endpoint_input.text, "https://api.example")
	st.endpoint_input.anchor = i32(len(st.endpoint_input.text))
	st.endpoint_input.head = st.endpoint_input.anchor
	wdg.combo_state_set_option(&st.density_st, 1, "Comfortable")
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("settings: run failed (%v)\n", err)
		os.exit(1)
	}
}

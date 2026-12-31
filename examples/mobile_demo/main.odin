package main

// mobile_demo — interactive Material 3 mobile widget showcase wired with:
//   - `chiib:widgets/material3` (Material 3 theme/schemes, widgets, transitions)
//     and `chiib:platform/mobile` (safe_area) + direct `ui.back_*` / `ui.transition_*`
//   - `chiib:storage` (sandboxed atomic file persistence across runs)
//   - `chiib:inspect/remote` (live TCP JSON-RPC server inspectable from
//     `tools/chiib-inspect --port <port> --token <token>`)

import "core:encoding/json"
import "core:fmt"
import "core:os"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import plat "chiib:platform"
import sh "chiib:shell"
import stor "chiib:storage"
import ui "chiib:ui"
import m3 "chiib:widgets/material3"
import pm "chiib:platform/mobile"

View :: enum u8 {
	Home,
	Detail,
}

State :: struct {
	view:             View,
	outgoing_view:    View,
	nav_forward:      bool,
	nav_tween:        ui.Tween,
	predictive_back:  bool,
	active_tab:       i32,
	dark_mode:        bool,
	seg_filter:       i32,
	pick_idx:         i32,
	pick_scroll:      ui.Scroll_State,
	feed_scroll:      ui.Scroll_State,
	sheet:            m3.Bottom_Sheet_State,
	action_open:      bool,
	dialog_open:      bool,
	snackbar:         m3.Snackbar_State,
	swipe_rows:       [4]m3.Swipe_Row_State,
	saved_count:      i64,
}

g_state: State
g_app: app.Context

navigate_to :: proc(st: ^State, next: View, forward: bool) {
	if st.view == next { return }
	st.outgoing_view = st.view
	st.view = next
	st.nav_forward = forward
	st.predictive_back = false
	ui.tween_start(&st.nav_tween, m3.DURATION_MEDIUM_1)
}

Demo_Prefs :: struct {
	dark_mode:   bool,
	saved_count: i64,
}

persist_prefs :: proc(a: ^app.Context) {
	st := app.state(a, State)
	store := stor.store(a)
	if store == nil { return }
	raw, err := json.marshal(Demo_Prefs{dark_mode = st.dark_mode, saved_count = st.saved_count}, allocator = context.temp_allocator)
	if err == nil {
		_ = stor.file_write(store, "prefs.json", raw)
	}
}

draw_view :: proc(a: ^app.Context, ctx: ^ui.Context, st: ^State, v: View) {
	switch v {
	case .Detail:
		if ui.key_scope(ctx, "view_detail") {
			if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
				if m3.top_bar(ctx, ui.key(ctx, "top"), "Item Detail", {show_back = true, subtitle = "Predictive-back enabled"}) {
					navigate_to(st, .Home, forward = false)
				}
				if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 12)}) {
					m3.text(ctx, "App-owned typed view with M3 transition.", .Title_Large)
					m3.text(ctx, fmt.tprintf("Persisted counter: %d", st.saved_count))
					if m3.button(ctx, ui.key(ctx, "inc"), "Increment & Save to chiib:storage", .Filled) {
						st.saved_count += 1
						persist_prefs(a)
						logging.push(a, .Info, "storage", fmt.tprintf("saved_count=%d", st.saved_count))
						m3.snackbar_show(&st.snackbar, ctx.now_ms, fmt.tprintf("Saved count: %d", st.saved_count), "Undo")
					}
					if m3.button(ctx, ui.key(ctx, "open_dlg"), "Show Alert Dialog", .Danger) {
						st.dialog_open = true
					}
				}
			}
		}
	case .Home:
		if ui.key_scope(ctx, "view_home") {
			if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
				subtitle := ""
				when ui.CHIIB_INSPECT {
					if srv := remote.server(a); srv != nil {
						subtitle = fmt.tprintf("Remote :%d", srv.port)
					}
				}
				_ = m3.top_bar(ctx, ui.key(ctx, "top"), "chiib Mobile", {subtitle = subtitle})
				if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 12), gap = ui.dp(ctx, 10)}) {
					switch st.active_tab {
					case 0:
						_ = m3.segmented_buttons(ctx, ui.key(ctx, "seg"), {"All", "Active", "Done"}, &st.seg_filter)
						if ui.scroll_scope(ctx, {key = ui.key(ctx, "feed"), width = ui.fill(), height = ui.grow(), thumbs = {.Y}}, &st.feed_scroll) {
							titles := [4]string{"Watchlist Sync", "Offline Cache", "Push Alerts", "Theme Engine"}
							for title, i in titles {
								r_clk, a_clk := m3.swipe_row(ctx, ui.key_i(ctx, "sr", u64(i)), title, "Archive", &st.swipe_rows[i], "Swipe left for action")
								if r_clk { navigate_to(st, .Detail, forward = true) }
								if a_clk { m3.snackbar_show(&st.snackbar, ctx.now_ms, fmt.tprintf("Archived %s", title)) }
							}
							if m3.list_tile(ctx, ui.key(ctx, "t_sheet"), {
								title = "Open Bottom Sheet", subtitle = "Drag handle down or press Back",
								leading_badge = "S", trailing_text = ">", show_divider = true,
							}) {
								st.sheet.open = true
							}
							if m3.list_tile(ctx, ui.key(ctx, "t_act"), {
								title = "Open Action Sheet", subtitle = "52 dp touch actions",
								leading_badge = "A", trailing_text = ">",
							}) {
								st.action_open = true
							}
						}
						if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), justify = .End}) {
							if m3.fab(ctx, ui.key(ctx, "fab"), {icon = "+", label = "New"}) {
								navigate_to(st, .Detail, forward = true)
							}
						}
					case 1:
						m3.text(ctx, "Reminder Interval", .Title_Large)
						_ = m3.picker(ctx, ui.key(ctx, "pk"), {"5 min", "15 min", "30 min", "1 hour", "Daily"}, &st.pick_idx, &st.pick_scroll)
						if m3.toggle(ctx, ui.key(ctx, "dark"), "Material 3 Dark Theme", &st.dark_mode) {
							persist_prefs(a)
						}
						used, quota := stor.store_usage(stor.store(a))
						m3.text(ctx, fmt.tprintf("Storage usage: %d / %d bytes", used, quota), .Body_Small)
					}
				}
				nav_items := []m3.Bottom_Nav_Item{
					{label = "Feed", icon = "F", badge = int(st.saved_count)},
					{label = "Settings", icon = "S"},
				}
				_ = m3.bottom_bar(ctx, ui.key(ctx, "bot"), nav_items, &st.active_tab)
			}
		}
	}
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	st := app.state(a, State)

	theme := m3.default_theme()
	scheme := m3.scheme_for(&theme.schemes, st.dark_mode)

	if m3.theme_scope(ctx, scheme) {
		if pm.safe_area_scope(ctx, pm.SAFE_ALL, ui.key_from(0, "mobile_root"), scheme.background) {
			// Compute transition state: live predictive-back gesture takes priority
			// while on Detail with no modal overlay open; otherwise step nav_tween.
			has_overlay := st.sheet.open || st.action_open || st.dialog_open
			back_p, back_live := ui.back_progress(ctx)
			t_active := false
			spec := ui.Transition_Spec{outgoing = ui.POSE_IDENTITY, incoming = ui.POSE_IDENTITY}
			outgoing_v := st.outgoing_view
			incoming_v := st.view

			if st.view == .Detail && !has_overlay && back_live {
				t_active = true
				outgoing_v = .Detail
				incoming_v = .Home
				spec = m3.transition_predictive_back(back_p)
			} else if tw_t, tw_act := ui.tween_step(ctx, &st.nav_tween); tw_act {
				t_active = true
				eased := m3.ease_standard(tw_t)
				if st.predictive_back {
					spec = m3.transition_predictive_back(eased)
				} else {
					spec = m3.transition_shared_axis_x(eased, forward = st.nav_forward, distance = ui.dp(ctx, 30))
				}
			}

			if ui.transition_scope(ctx, {width = ui.fill(), height = ui.grow()}) {
				if t_active {
					for side in ui.transition_sides(spec.order) {
						if ui.transition_layer(ctx, side, spec, active = true) {
							draw_view(a, ctx, st, side == .Outgoing ? outgoing_v : incoming_v)
						}
					}
				} else {
					draw_view(a, ctx, st, st.view)
				}
			}

			// Modals & snackbar (consume back before screen-level back)
			if m3.bottom_sheet_scope(ctx, ui.key(ctx, "bs"), &st.sheet) {
				m3.text(ctx, "Material 3 Bottom Sheet", .Title_Large)
				m3.text(ctx, "Drag the handle down or tap the dimmed scrim to dismiss.")
				if m3.button(ctx, ui.key(ctx, "bs_close"), "Close Sheet", .Filled) {
					st.sheet.open = false
				}
			}
			if idx, picked := m3.action_sheet(ctx, ui.key(ctx, "as"), &st.action_open, "Quick Actions", {
				{label = "Share Link"},
				{label = "Reset Counter", destructive = true},
			}); picked {
				if idx == 1 {
					st.saved_count = 0
					persist_prefs(a)
					m3.snackbar_show(&st.snackbar, ctx.now_ms, "Counter reset")
				}
			}
			if res := m3.alert_dialog(ctx, ui.key(ctx, "dlg"), &st.dialog_open, "Reset Counter?", "This clears the persisted count in chiib:storage.", "Reset", "Cancel", true); res == .Confirmed {
				st.saved_count = 0
				persist_prefs(a)
			}
			if m3.snackbar(ctx, ui.key(ctx, "sb"), &st.snackbar, 76) {
				if st.saved_count > 0 { st.saved_count -= 1; persist_prefs(a) }
			}

			// App-level back handling runs after overlays.
			if st.view == .Detail {
				if ui.back_take(ctx) {
					st.outgoing_view = .Detail
					st.view = .Home
					st.nav_forward = false
					st.predictive_back = true
					ui.tween_start(&st.nav_tween, m3.DURATION_SHORT_4, from = back_p, to = 1)
				} else {
					_ = ui.back_cancelled(ctx)
				}
			}
		}
	}
}

setup :: proc(a: ^app.Context) {
	logging.install(a)
	app.on_deinit(a, proc(a: ^app.Context, _: rawptr) {
		st := app.state(a, State)
		m3.snackbar_destroy(&st.snackbar)
	})

	st := app.state(a, State)
	root_dir := "/tmp/chiib-mobile-demo"
	dirs, dirs_ok := plat.app_dirs("chiib-mobile-demo")
	defer plat.app_dirs_destroy(&dirs)
	if dirs_ok && len(dirs.data_dir) > 0 {
		root_dir = dirs.data_dir
	}
	if _, err := stor.install(a, {
		root_dir    = root_dir,
		namespace   = "demo",
		quota_bytes = 1024 * 1024,
	}); err != .None {
		fmt.eprintf("mobile_demo: storage open failed (%v)\n", err)
	} else if store := stor.store(a); store != nil {
		if raw, rerr := stor.file_read(store, "prefs.json", context.temp_allocator); rerr == .None {
			prefs: Demo_Prefs
			if json.unmarshal(raw, &prefs, allocator = context.temp_allocator) == nil {
				st.dark_mode = prefs.dark_mode
				st.saved_count = prefs.saved_count
			}
		}
	}

	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		if srv := remote.install(a, {app_name = "mobile_demo", port = 0, dev_mode = true}); srv != nil {
			fmt.printf("mobile_demo: Remote Inspector listening on 127.0.0.1:%d token=%s\n", srv.port, srv.token)
		}
	}
}

main :: proc() {
	g_state.dark_mode = true

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" { font_path = env }
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref { os.exit(1) }

	app.init(&g_app, {setup = setup, build = build})
	app.set_state(&g_app, &g_state)
	if err := app.run(&g_app, {
		shell = {backend = pref},
		font_path = font_path,
		title = "chiib Mobile Demo",
		app_id = "chiib-mobile-demo",
		width = 390,
		height = 844,
	}); err != .None {
		fmt.eprintf("mobile_demo: run failed (%v)\n", err)
		os.exit(1)
	}
}

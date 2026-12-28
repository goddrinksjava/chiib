package main

// mobile_demo — interactive Material 3 mobile widget showcase wired with:
//   - `chiib:widgets/mobile` (Material 3 dark/light themes, safe_area, top_bar,
//     bottom_bar, Nav_Stack + predictive back, list_tile, swipe_row,
//     bottom_sheet, action_sheet, alert_dialog, picker, segmented_buttons,
//     fab, snackbar)
//   - `chiib:storage` (sandboxed atomic KV persistence across runs)
//   - `chiib:inspect/remote` (live TCP JSON-RPC server inspectable from
//     `tools/chiib-inspect --port <port> --token <token>`)

import "core:fmt"
import "core:os"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import plug "chiib:plugin"
import sh "chiib:shell"
import stor "chiib:storage"
import ui "chiib:ui"
import wdg "chiib:widgets"
import mob "chiib:widgets/mobile"

State :: struct {
	nav:          mob.Nav_Stack,
	active_tab:  i32,
	dark_mode:   bool,
	seg_filter:  i32,
	pick_idx:    i32,
	pick_scroll: ui.Scroll_State,
	feed_scroll: ui.Scroll_State,
	sheet:       mob.Bottom_Sheet_State,
	action_open: bool,
	dialog_open: bool,
	snackbar:    mob.Snackbar_State,
	swipe_rows:  [4]mob.Swipe_Row_State,
	saved_count: i64,
}

g_state: State
g_app: app.Context

persist_prefs :: proc(a: ^app.Context) {
	st := app.state(a, State)
	store := stor.store(a)
	if store == nil { return }
	_ = stor.kv_set(store, "dark_mode", st.dark_mode)
	_ = stor.kv_set(store, "saved_count", st.saved_count)
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	st := app.state(a, State)

	theme := st.dark_mode ? mob.theme_material3_dark() : mob.theme_material3_light()
	route, _, _ := mob.nav_stack_step(ctx, &st.nav)

	if wdg.theme_scope(ctx, &theme) {
		if ui.column_scope(ctx, ui.Options{
			key = ui.key_from(0, "mobile_root"), width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
		}) {
			if route == "detail" {
				if mob.top_bar(ctx, ui.key(ctx, "top"), "Item Detail", {show_back = true, subtitle = "Predictive-back enabled"}) {
					_ = mob.nav_pop(&st.nav)
				}
				if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 12)}) {
					wdg.text(ctx, "Pushed route inside Nav_Stack.", .Title)
					wdg.text(ctx, fmt.tprintf("Persisted counter: %d", st.saved_count))
					if wdg.button(ctx, ui.key(ctx, "inc"), "Increment & Save to chiib:storage", .Primary) {
						st.saved_count += 1
						persist_prefs(a)
						logging.push(a, .Info, "storage", fmt.tprintf("saved_count=%d", st.saved_count))
						mob.snackbar_show(&st.snackbar, ctx.now_ms, fmt.tprintf("Saved count: %d", st.saved_count), "Undo")
					}
					if wdg.button(ctx, ui.key(ctx, "open_dlg"), "Show Alert Dialog", .Danger) {
						st.dialog_open = true
					}
				}
			} else {
				subtitle := ""
				when ui.CHIIB_INSPECT {
					if srv := remote.server(a); srv != nil {
						subtitle = fmt.tprintf("Remote :%d", srv.port)
					}
				}
				_ = mob.top_bar(ctx, ui.key(ctx, "top"), "chiib Mobile", {subtitle = subtitle})
				if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 12), gap = ui.dp(ctx, 10)}) {
					switch st.active_tab {
					case 0:
						_ = mob.segmented_buttons(ctx, ui.key(ctx, "seg"), {"All", "Active", "Done"}, &st.seg_filter)
						if ui.scroll_scope(ctx, {key = ui.key(ctx, "feed"), width = ui.fill(), height = ui.grow(), thumbs = {.Y}}, &st.feed_scroll) {
							titles := [4]string{"Watchlist Sync", "Offline Cache", "Push Alerts", "Theme Engine"}
							for title, i in titles {
								r_clk, a_clk := mob.swipe_row(ctx, ui.key_i(ctx, "sr", u64(i)), title, "Archive", &st.swipe_rows[i], "Swipe left for action")
								if r_clk { _ = mob.nav_push(&st.nav, "detail") }
								if a_clk { mob.snackbar_show(&st.snackbar, ctx.now_ms, fmt.tprintf("Archived %s", title)) }
							}
							if mob.list_tile(ctx, ui.key(ctx, "t_sheet"), {
								title = "Open Bottom Sheet", subtitle = "Drag handle down or press Back",
								leading_badge = "S", trailing_text = ">", show_divider = true,
							}) {
								st.sheet.open = true
							}
							if mob.list_tile(ctx, ui.key(ctx, "t_act"), {
								title = "Open Action Sheet", subtitle = "52 dp touch actions",
								leading_badge = "A", trailing_text = ">",
							}) {
								st.action_open = true
							}
						}
						if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), justify = .End}) {
							if mob.fab(ctx, ui.key(ctx, "fab"), {icon = "+", label = "New"}) {
								_ = mob.nav_push(&st.nav, "detail")
							}
						}
					case 1:
						wdg.text(ctx, "Reminder Interval", .Title)
						_ = mob.picker(ctx, ui.key(ctx, "pk"), {"5 min", "15 min", "30 min", "1 hour", "Daily"}, &st.pick_idx, &st.pick_scroll)
						if wdg.toggle(ctx, ui.key(ctx, "dark"), "Material 3 Dark Theme", &st.dark_mode) {
							persist_prefs(a)
						}
						used, quota := stor.store_usage(stor.store(a))
						wdg.text(ctx, fmt.tprintf("Storage usage: %d / %d bytes", used, quota), .Caption)
					}
				}
				nav_items := []mob.Bottom_Nav_Item{
					{label = "Feed", icon = "F", badge = int(st.saved_count)},
					{label = "Settings", icon = "S"},
				}
				_ = mob.bottom_bar(ctx, ui.key(ctx, "bot"), nav_items, &st.active_tab)
			}

			// Modals & snackbar
			if mob.bottom_sheet_scope(ctx, ui.key(ctx, "bs"), &st.sheet) {
				wdg.text(ctx, "Material 3 Bottom Sheet", .Title)
				wdg.text(ctx, "Drag the handle down or tap the dimmed scrim to dismiss.")
				if wdg.button(ctx, ui.key(ctx, "bs_close"), "Close Sheet", .Primary) {
					st.sheet.open = false
				}
			}
			if idx, picked := mob.action_sheet(ctx, ui.key(ctx, "as"), &st.action_open, "Quick Actions", {
				{label = "Share Link"},
				{label = "Reset Counter", destructive = true},
			}); picked {
				if idx == 1 {
					st.saved_count = 0
					persist_prefs(a)
					mob.snackbar_show(&st.snackbar, ctx.now_ms, "Counter reset")
				}
			}
			if res := mob.alert_dialog(ctx, ui.key(ctx, "dlg"), &st.dialog_open, "Reset Counter?", "This clears the persisted count in chiib:storage.", "Reset", "Cancel", true); res == .Confirmed {
				st.saved_count = 0
				persist_prefs(a)
			}
			if mob.snackbar(ctx, ui.key(ctx, "sb"), &st.snackbar, 76) {
				if st.saved_count > 0 { st.saved_count -= 1; persist_prefs(a) }
			}
		}
	}
}

setup :: proc(a: ^app.Context) {
	st := app.state(a, State)
	logging.install(a)
	mob.nav_stack_init(&st.nav, "home", a.allocator)
	app.on_deinit(a, proc(a: ^app.Context, _: rawptr) {
		st := app.state(a, State)
		mob.snackbar_destroy(&st.snackbar)
		mob.nav_stack_destroy(&st.nav)
	})

	if _, err := stor.install(a, {
		root_dir    = "/tmp/chiib-mobile-demo",
		namespace   = "demo",
		quota_bytes = 1024 * 1024,
	}); err != .None {
		fmt.eprintf("mobile_demo: storage open failed (%v)\n", err)
	} else if store := stor.store(a); store != nil {
		if v, ok := stor.kv_get(store, "dark_mode"); ok {
			if b, bok := plug.value_as_bool(v); bok { st.dark_mode = b }
			plug.value_destroy(v)
		}
		if v, ok := stor.kv_get(store, "saved_count"); ok {
			if iv, iok := plug.value_as_i64(v); iok { st.saved_count = iv }
			plug.value_destroy(v)
		}
	}

	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		if srv := remote.install(a, {app_name = "mobile_demo", port = 9229, dev_mode = true}); srv != nil {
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

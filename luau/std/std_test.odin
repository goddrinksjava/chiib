package luau_std

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import bind_wdg "chiib:bindings/widgets"
import http_pkg "chiib:http"
import luau "chiib:luau"
import ui "chiib:ui"

@(test)
test_strict_luau_ui_and_button_click :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {widgets()}}))
	defer luau.destroy(&rt)

	src := `
--!strict
type State = { count: number }

local function init(): State
	return { count = 0 }
end

local function frame(state: State)
	ui.column({ width = ui.fill(), height = ui.fill(), gap = 8 }, function()
		ui.label("Count: " .. tostring(state.count), { key = ui.key("lbl") })
		if wdg.button(ui.key("inc"), "Increment") then
			state.count += 1
		end
	end)
end

return { init = init, frame = frame }
`
	mod_id, err := luau.load_module(&rt, "counter.luau", src)
	testing.expect_value(t, err.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	run_frame :: proc(rt: ^luau.Runtime, ctx: ^ui.Context, mod_id: luau.Module_Id, now: i64) -> luau.Error {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		e := luau.render(rt, ctx, mod_id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return e
	}

	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 0).kind, luau.Error_Kind.None)

	btn_key := ui.key_from(ui.key_from(0, "host"), "inc")
	slot, ok, _ := ui.keymap_lookup(&ctx, btn_key)
	testing.expect(t, ok, "Luau button declared in ui tree")
	rect := ui.rect_of(&ctx, ctx.keymap[slot].cur_idx)

	cx := f32(rect.x + rect.w * 0.5)
	cy := f32(rect.y + rect.h * 0.5)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {ui.Px(cx), ui.Px(cy)}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {ui.Px(cx), ui.Px(cy)}, button = .Left})
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 16).kind, luau.Error_Kind.None)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {ui.Px(cx), ui.Px(cy)}, button = .Left})
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 32).kind, luau.Error_Kind.None)

	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 48).kind, luau.Error_Kind.None)
	lbl_key := ui.key_from(ui.key_from(0, "host"), "lbl")
	lbl_slot, lbl_ok, _ := ui.keymap_lookup(&ctx, lbl_key)
	testing.expect(t, lbl_ok && ctx.keymap[lbl_slot].cur_idx >= 0, "label node exists")
}

@(test)
test_async_http_coroutine_and_host_policy :: proc(t: ^testing.T) {
	Mock_Conn :: struct {
		resp:   string,
		offset: int,
	}
	mock_transport := http_pkg.Transport{
		dial = proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (http_pkg.Conn, http_pkg.Timings, http_pkg.Error) {
			mc := new(Mock_Conn)
			mc.resp = "HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nhello-luau!"
			return http_pkg.Conn(mc), {}, .None
		},
		read = proc(user: rawptr, conn: http_pkg.Conn, buf: []u8, timeout_ms: i64) -> (int, http_pkg.Error) {
			c := (^Mock_Conn)(conn)
			if c.offset >= len(c.resp) { return 0, .None }
			n := copy(buf, c.resp[c.offset:])
			c.offset += n
			return n, .None
		},
		write = proc(user: rawptr, conn: http_pkg.Conn, buf: []u8, timeout_ms: i64) -> (int, http_pkg.Error) {
			return len(buf), .None
		},
		close = proc(user: rawptr, conn: http_pkg.Conn) {
			free((^Mock_Conn)(conn))
		},
	}

	client: http_pkg.Client
	http_pkg.client_init(&client, {transport = mock_transport})
	defer http_pkg.client_destroy(&client)

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {http(&client)}}))
	defer luau.destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `
return {
	init = function() return { started = false, result = "pending" } end,
	frame = function(st)
		if not st.started then
			st.started = true
			task.spawn(function()
				local res, err = http.get("http://api.example.com/hello")
				if err ~= nil then
					st.result = "err:" .. err
				else
					st.result = tostring(res.status) .. ":" .. res.body
				end
			end)
		end
		chiib.log(st.result)
	end,
}
`
	mod_denied, e1 := luau.load_module(&rt, "http_denied.luau", src, {})
	testing.expect_value(t, e1.kind, luau.Error_Kind.None)
	mod_ok, e2 := luau.load_module(&rt, "http_ok.luau", src, {allowed_http_hosts = {"*.example.com"}})
	testing.expect_value(t, e2.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, luau.render(&rt, &ctx, mod_denied).kind, luau.Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "err:http host denied by policy")

	for i in 0 ..< 40 {
		ui.begin_frame(&ctx, {400, 300}, 1, i64(i * 16))
		ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
		testing.expect_value(t, luau.render(&rt, &ctx, mod_ok).kind, luau.Error_Kind.None)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		if logged == "200:hello-luau!" { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, logged, "200:hello-luau!")

	ui.begin_frame(&ctx, {400, 300}, 1, 1000)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, luau.render(&rt, &ctx, mod_ok).kind, luau.Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
}

@(test)
test_expanded_widget_suite_from_luau :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {default_frame_budget_us = 200_000, modules = {widgets()}}))
	defer luau.destroy(&rt)

	src := `
--!strict
return {
	init = function()
		return {
			tab = 1,
			seg = 1,
			combo_idx = 1,
			num = 42,
			open_sec = true,
			modal_open = false,
			radio_idx = 1,
			chip_on = true,
		}
	end,
	frame = function(st: any)
		ui.column({ width = ui.fill(), height = ui.fill(), gap = 6 }, function()
			wdg.toolbar(ui.key("tb"), function()
				wdg.badge("SUITE", "ok")
				wdg.kbd("Ctrl+K")
			end)
			st.tab = wdg.tabs(ui.key("t"), { { label = "General" }, { label = "Charts" } }, st.tab, "underline")
			st.seg = wdg.segmented(ui.key("s"), { { label = "Day" }, { label = "Week" }, { label = "Month" } }, st.seg)
			st.combo_idx = wdg.combo(ui.key("c"), { { label = "Alpha" }, { label = "Beta" }, { label = "Gamma" } }, st.combo_idx)
			st.num = wdg.number_input(ui.key("n"), st.num, { min = 0, max = 100 })
			if wdg.radio(ui.key("r1"), "Option A", st.radio_idx == 1) then st.radio_idx = 1 end
			if wdg.chip(ui.key("ch1"), "Active", st.chip_on) then st.chip_on = not st.chip_on end
			wdg.kv_row(ui.key("kv1"), "engine", "luau")
			_ = wdg.list_row(ui.key("lr1"), { title = "Row One", selected = true, subtitle = "Subtitle" })
			wdg.sparkline(ui.key("sp1"), { 1, 4, 2, 8, 5, 9 })
			st.open_sec = wdg.collapsible(ui.key("col1"), "Details", st.open_sec, function()
				wdg.text("Inside collapsible")
			end)
			st.modal_open = wdg.modal(ui.key("m1"), st.modal_open, function()
				wdg.text("Modal body")
			end)
			wdg.toasts(ui.key("toasts"))
		end)
	end,
}
`
	mod_id, err := luau.load_module(&rt, "widgets_suite.luau", src)
	testing.expect_value(t, err.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {800, 600}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, luau.render(&rt, &ctx, mod_id).kind, luau.Error_Kind.None)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_luau_vlist_vgrid_icons_and_material3_parity :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {default_frame_budget_us = 200_000, modules = {all()}}))
	defer luau.destroy(&rt)

	src := `
--!strict
return {
	init = function()
		return { rendered_rows = 0, query = "", tab = 1, dlg_open = true }
	end,
	frame = function(st: any)
		st.rendered_rows = 0
		local w, h = ui.avail()
		assert(w == 390 and h == 844)
		local seeded = material3.scheme_from_seed(ui.hex(0x6750A4), { dark = true, variant = "vibrant" })
			assert(type(seeded.primary) == "number")
		material3.seed_scope({ seed = ui.hex(0x6750A4), dark = false }, function()
			assert(type(material3.current_scheme().primary) == "number")
		end)
		material3.theme_scope(material3.default_scheme({ dark = true }), function()
			material3.color_scope({ primary = ui.hex(0xFF0000) }, function()
				assert(material3.current_scheme().primary == ui.hex(0xFF0000))
			end)
			local back, act = material3.top_bar(ui.key("tb"), "Now in Chiib", { actions = { { icon = "search" }, { icon = "settings" } } })
			assert(back == false and act == 0)
			st.query = material3.search_bar(ui.key("sb"), "Search topics...", st.query)
			_ = material3.filter_chip(ui.key("fc1"), "Compose", true)
			wdg.icon("sparkles", 18)
			_ = wdg.icon_button(ui.key("ib1"), "settings", { active = false })
			wdg.spinner(ui.key("sp"), 24)
			ui.image(ui.key("hero"), "asset://cover.png", { height = ui.fixed(120) })
			ui.vlist(ui.key("vl"), 10000, 48, function(i: number)
				st.rendered_rows += 1
				wdg.text("Item " .. tostring(i))
			end)
			assert(st.rendered_rows > 0 and st.rendered_rows < 60)
			ui.vgrid(ui.key("vg"), 100, 2, 64, function(i: number)
				wdg.text("Topic " .. tostring(i))
			end)
			st.dlg_open = material3.dialog(ui.key("dlg"), st.dlg_open, "Settings", function()
				wdg.text("Theme options")
			end)
			platform.safe_area({ edges = { "top" }, key = ui.key("safe") }, function()
				wdg.text("Safe")
			end)
			material3.action_sheet(ui.key("as"), false, "Actions", { { label = "Delete", destructive = true } })
			material3.list_tile(ui.key("lt"), { title = "Tile" })
			material3.adaptive_scaffold_scope(ui.key("asc"), {}, function()
				local kind = material3.current_scaffold_kind()
				assert(type(kind) == "string")
				material3.adaptive_nav_scope(function()
					local clicked = material3.adaptive_nav_item_scope(ui.key("ani"), true, "For You", function()
						wdg.text("For You")
					end)
					assert(type(clicked) == "boolean")
				end)
				material3.adaptive_content_scope(function()
					material3.list_detail_scope(ui.key("ald"), false, {}, function()
						material3.list_detail_list(function()
							wdg.text("List")
						end)
						material3.list_detail_detail(function()
							wdg.text("Detail")
						end)
					end)
				end)
			end)
			st.tab = material3.bottom_bar(ui.key("bb"), {
				{ label = "For You", icon = "sparkles" },
				{ label = "Saved", icon = "check" },
				{ label = "Interests", icon = "globe" },
			}, st.tab)
		end)
	end,
}
`
	mod_id, lerr := luau.load_module(&rt, "m3_parity.luau", src)
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {390, 844}, 1.0, 100)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill()})
	rerr := luau.render(&rt, &ctx, mod_id, .Return)
	testing.expect_value(t, rerr.kind, luau.Error_Kind.None)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_luau_scopes_themes_options_and_extra_widgets :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {default_frame_budget_us = 200_000, modules = {all()}}))
	defer luau.destroy(&rt)

	logged := ""
	rt.on_log = proc(mod_name, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `
return {
	init = function() return { open = true, tab = 1, page = 1 } end,
	frame = function(st)
		ui.column({
			key = ui.key("root"), width = ui.fill(), height = ui.fill(),
			gap = 8, gap_lines = 4, pad = ui.pad(8), shadow = ui.rgba(0,0,0,80),
			radii4 = { 6, 6, 6, 6 }, wheel = { "up", "down" },
		}, function()
			ui.overlay({ key = ui.key("ov"), width = ui.fill(), height = ui.fit() }, function()
				ui.absolute({ key = ui.key("abs"), width = ui.fit(), height = ui.fit() }, function()
					ui.wrap_row({ gap = 4 }, function()
						ui.wrap_column({ gap = 4 }, function()
							ui.inline({ gap = 4 }, function()
								ui.label("scoped", { text_align = { x = "center" }, max_lines = 2, ellipsize = true })
							end)
						end)
					end)
				end)
			end)
			ui.inert_scope(true, { "pointer" }, function()
				ui.disabled_scope(true, function()
					ui.alpha_scope(0.5, function()
						wdg.text("scoped widgets")
					end)
				end)
			end)
			ui.selection_area_scope({ key = ui.key("selarea"), width = ui.fill(), height = ui.fit() }, function()
				ui.label("selectable text", { no_select = false })
			end)

			wdg.style_scope({ font_size = 18, text_color = ui.hex(0xFFFFFF), radius = 8 }, function()
				wdg.text_color_scope(ui.hex(0xAABBCC), function()
					wdg.background_scope(ui.hex(0x112233), function()
						wdg.border_scope(ui.hex(0x445566), function()
							wdg.border_width_scope(2, function()
								wdg.radius_scope(10, function()
									wdg.text("style scopes")
								end)
							end)
						end)
					end)
				end)
			end)

			local one_dark = wdg.theme_one_dark()
			one_dark.colors.accent = ui.hex(0xFF0000)
			wdg.theme_scope(one_dark, function()
				local active = wdg.current_theme()
				assert(type(active) == "table" and type(active.colors) == "table")
				assert(active.colors.background ~= nil)
				assert(active.colors.accent == ui.hex(0xFF0000))
			end)
			local m3 = material3.default_scheme({ dark = true })
			material3.theme_scope(m3, function()
				local active = material3.current_scheme()
				assert(active.surface == material3.default_scheme({ dark = true }).surface)
			end)
			assert(type(wdg.theme_default) == "function")
			assert(type(wdg.theme_dark) == "function")
			assert(type(wdg.theme_light) == "function")
			assert(type(wdg.theme_catppuccin_mocha) == "function")
			assert(type(wdg.theme_catppuccin_latte) == "function")
			assert(type(wdg.theme_one_light) == "function")
			assert(type(wdg.theme_gruvbox_dark) == "function")
			assert(type(wdg.theme_gruvbox_light) == "function")
			assert(type(wdg.theme_ayu_dark) == "function")

			wdg.card(ui.key("card1"), {}, function()
				wdg.status_bar(ui.key("sb"), function()
					wdg.text("status")
				end)
				wdg.toolbar(ui.key("tb"), function()
					wdg.text("toolbar")
				end)
				if wdg.button(ui.key("btn"), "Click") then st.tab += 1 end
			end)

			wdg.badge("ok", "ok", {})
			wdg.kbd("Ctrl+S", {})
			wdg.divider(false, {})
			wdg.progress(ui.key("prog"), 0.4, {})
			wdg.spinner(ui.key("spin"), 18, {})
			wdg.slider(ui.key("sl"), 0.5, 0, 1, {}, {})
			wdg.segmented(ui.key("seg"), { { label = "A" }, { label = "B" } }, 1, {})
			wdg.tabs(ui.key("tabs"), { { label = "One" }, { label = "Two" } }, 1, "segmented", {})
			wdg.combo(ui.key("combo"), { { label = "x" }, { label = "y" } }, 1, {}, {})
			wdg.collapsible(ui.key("col"), "Title", true, function()
				wdg.text("body")
			end, {})
			wdg.modal(ui.key("mod"), false, function() wdg.text("m") end, {})
			wdg.toasts(ui.key("toasts"), {})
			wdg.toast_push("title", "body", "info", 1000)
			wdg.toast_dismiss(1)
			wdg.banner(ui.key("ban"), "hello", "warn", true, {})
			wdg.breadcrumb(ui.key("bc"), { "root", "leaf" }, {})
			wdg.settings_row_label("Setting", "Sub")
			wdg.bottom_nav(ui.key("bn"), { { label = "Home" }, { label = "Settings" } }, 1, 0, {})
			wdg.tooltip(ui.key("tip"), ui.key("btn"), "Tip text", { side = "above", align = "end" })

			local sel, sel_changed = wdg.multi_select(ui.key("ms"), { { label = "alpha" }, { label = "beta" } }, { "alpha" }, {})
			assert(type(sel) == "table" and #sel == 1)

			wdg.split_pane(ui.key("split"), "horizontal", { min_a = 100, min_b = 100, ratio = 0.5 }, function()
				wdg.text("left")
			end, function()
				wdg.text("right")
			end)

			local sel_id, tog_id, hov_id = wdg.tree(ui.key("tree"), {
				{ id = 1, depth = 0, label = "Root", has_children = true, expanded = true },
				{ id = 2, depth = 1, label = "Leaf", selected = true },
			}, {})
			assert(sel_id ~= nil)

			local sort_col, sort_desc, act = wdg.table(ui.key("tbl"), {
				{ title = "Name", weight = 1, sortable = true, resizable = true },
				{ title = "Value", weight = 1 },
			}, 3, function(row, col)
				wdg.text("r" .. tostring(row) .. "c" .. tostring(col))
			end, {})
			assert(sort_col ~= nil)

			wdg.bar_chart(ui.key("bar"), { "A", "B" }, { { label = "S1", values = { 2, 3 } } }, { title = "Bars" })
			wdg.line_plot(ui.key("line"), { { label = "S1", ys = { 1, 2, 3 }, smooth = true } }, { title = "Lines" })
			wdg.radar_chart(ui.key("radar"), { "a", "b", "c" }, { { label = "S", values = { 0.5, 0.7, 0.4 } } }, { title = "Radar" })
			wdg.donut_chart(ui.key("donut"), { { label = "a", value = 3 }, { label = "b", value = 5 } }, { title = "Donut" })
			wdg.ring_gauge(ui.key("gauge"), { { fraction = 0.7 } }, "70%", "done", {})
			wdg.menu(ui.key("menu"), ui.key("btn"), { { label = "One" } }, {})
			local _branch_open, show_branch = wdg.tree_branch_begin(ui.key("tb_root"), "Root", 0, true, false, "2", {})
			if show_branch then
				wdg.tree_leaf(ui.key("tb_leaf"), "Leaf", 1, false, "ok", {})
				wdg.tree_branch_end()
			end

			ui.clipboard_set("clip")
			local got, gok = ui.clipboard_get()
			assert(gok and got == "clip")
			local a = ui.anim(ui.key("anim1"), 1.0)
			assert(type(a) == "number")
			ui.wake_after(10)
			ui.wake_next_frame()
			chiib.log("ok")
		end)
		end
	}
`
	mod_id, err := luau.load_module(&rt, "scopes_test.luau", src)
	testing.expectf(t, err.kind == luau.Error_Kind.None, "compile error: %s", err.message)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {480, 640}, 1, 0)
	run_errors := 0
	for i in 0 ..< 4 {
		ui.begin_frame(&ctx, {480, 640}, 1, i64(i * 16))
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr := luau.render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		if rerr.kind != .None {
			run_errors += 1
			testing.expectf(t, false, "frame %d error %v: %s", i, rerr.kind, rerr.message)
			break
		}
	}
	testing.expect_value(t, run_errors, 0)
	testing.expect_value(t, logged, "ok")
}

@(test)
test_luau_text_filter_and_material3_extra_widgets :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {default_frame_budget_us = 200_000, modules = {all()}}))
	defer luau.destroy(&rt)

	src := `
return {
	init = function()
		return {
			amt = "",
			code = "",
			m3_val = "",
			sw = false,
			cb = false,
			cb3 = "indeterminate",
			sl = 0.5,
			lo = 20,
			hi = 80,
			tab = 1,
			drawer = 1,
			drawer_open = true,
			menu_open = true,
			dt = { year = 2026, month = 12, day = 29 },
			tm = { hour = 14, minute = 30 },
		}
	end,
	frame = function(st)
		assert(wdg.filter_digits("", "123") == true)
		assert(wdg.filter_digits("", "12a") == false)
		assert(wdg.filter_int("", "-42") == true)
		assert(wdg.filter_decimal("", "12.34", 2) == true)
		assert(wdg.filter_decimal("", "12.345", 2) == false)
		assert(wdg.filter_uppercase("", "abC") == "ABC")

		st.amt = wdg.text_input(ui.key("amt"), st.amt, {
			on_filter = function(old, proposed)
				return wdg.filter_decimal(old, proposed, 2)
			end,
		})
		st.code = wdg.text_input(ui.key("code"), st.code, {
			on_filter = wdg.filter_uppercase,
		})

		assert(material3.window_size_class() == "expanded")
		material3.motion_scope("expressive", function()
			material3.shapes_scope({ medium = 18 }, function()
				material3.typography_scope({ body_large = { font_size = 17 } }, function()
					material3.top_bar_scope(ui.key("tb"), "Demo", { show_back = true }, function()
						material3.badge_dot()
						material3.badge_count(120)
					end)
					local ib_key = ui.key("ib1")
					material3.card(ui.key("c1"), "elevated", { clickable = true }, function()
						material3.button_scope(ui.key("bs1"), "tonal", {}, function()
							material3.text("Custom")
						end)
						material3.icon_button(ib_key, "filled", { icon = "plus", label = "Add" })
						st.m3_val = material3.text_field(ui.key("tf1"), st.m3_val, "outlined", {
							label = "Price",
							prefix = "$",
							max_length = 8,
							on_filter = function(old, proposed)
								return material3.filter_decimal(old, proposed, 2)
							end,
						})
					end)
					material3.list_tile_scope(ui.key("lt1"), { show_divider = true }, function()
						st.sw = material3.toggle(ui.key("tg1"), "Dark", st.sw)
					end)
					st.cb = material3.checkbox(ui.key("cb1"), "Agree", st.cb)
					st.cb3 = material3.checkbox_tristate(ui.key("cb3"), "All", st.cb3)
					material3.radio(ui.key("rd1"), "Opt A", true)
					st.sl = material3.slider(ui.key("sl1"), st.sl, { min = 0, max = 1, steps = 4 })
					st.lo, st.hi = material3.range_slider(ui.key("rs1"), st.lo, st.hi, { min = 0, max = 100 })
					material3.progress_linear(ui.key("pl1"), 0.5)
					material3.progress_linear(ui.key("pl2"))
					material3.progress_circular(ui.key("pc1"), 0.75)
					material3.progress_circular(ui.key("pc2"))
					material3.assist_chip(ui.key("ac1"), "Assist", { icon = "star", elevated = true })
					material3.suggestion_chip(ui.key("sc1"), "Try")
					material3.input_chip(ui.key("ic1"), "Tag", true, true)
					st.tab = material3.tabs(ui.key("tabs1"), { { label = "One", icon = "home" }, "Two" }, st.tab, "primary")
					st.drawer, _, st.drawer_open = material3.nav_drawer(ui.key("nd1"), { { label = "Inbox", badge = "2" } }, st.drawer, { open = st.drawer_open, variant = "standard", header = "Mail" })
					local _picked
					_picked, st.menu_open = material3.menu(ui.key("mn1"), ib_key, st.menu_open, { "Copy", { label = "Delete", divider_after = true } })
					material3.tooltip(ui.key("tt1"), ib_key, "Add item", "Action", "rich")
					st.dt = material3.date_picker(ui.key("dp1"), st.dt)
					st.tm = material3.time_picker(ui.key("tp1"), st.tm, false)
				end)
			end)
		end)
	end,
}
`
	mod_id, err := luau.load_module(&rt, "m3_extra_test.luau", src)
	testing.expectf(t, err.kind == luau.Error_Kind.None, "load error: %s", err.message)

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {900, 1000}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := luau.render(&rt, &ctx, mod_id)
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None)
	testing.expectf(t, rerr.kind == luau.Error_Kind.None, "render error: %s", rerr.message)

	amt_key := ui.key(&ctx, "amt")
	if r, ok := ui.last_rect(&ctx, amt_key); ok {
		cp := ui.Vec2{r.x + r.w * 0.5, r.y + r.h * 0.5}
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = cp, button = .Left})
		ui.begin_frame(&ctx, {900, 1000}, 1, 16)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		_ = luau.render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)

		ui.push_event(&ctx, ui.Event{kind = .Release, pos = cp, button = .Left})
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "12.34"})
		ui.begin_frame(&ctx, {900, 1000}, 1, 32)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr2 := luau.render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		testing.expectf(t, rerr2.kind == luau.Error_Kind.None, "edit1 error: %s", rerr2.message)

		st_amt := bind_wdg.text_input_state(&rt.states, amt_key)
		testing.expect(t, string(st_amt.text[:]) == "12.34", "Luau decimal filter accepted 12.34")

		ui.push_event(&ctx, ui.Event{kind = .Text, text = "5"})
		ui.begin_frame(&ctx, {900, 1000}, 1, 48)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr3 := luau.render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		testing.expectf(t, rerr3.kind == luau.Error_Kind.None, "edit2 error: %s", rerr3.message)
		testing.expect(t, string(st_amt.text[:]) == "12.34", "Luau decimal filter rejected 3rd decimal digit")
	}
}

@(test)
test_async_ws_connect_send_recv_and_policy :: proc(t: ^testing.T) {
	// Minimal local RFC 6455 echo server on loopback ephemeral port.
	Ws_Echo_Srv :: struct {
		listener: net.TCP_Socket,
		port:     int,
		thr:      ^thread.Thread,
	}
	listener, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "listen_tcp for ws test")
	if lerr != nil { return }
	ep, _ := net.bound_endpoint(listener)

	srv := Ws_Echo_Srv{listener = listener, port = ep.port}
	srv.thr = thread.create(proc(th: ^thread.Thread) {
		s := cast(^Ws_Echo_Srv)th.data
		client_sock, _, aerr := net.accept_tcp(s.listener)
		if aerr != nil { return }
		defer net.close(client_sock)

		req_buf: [2048]u8
		n, _ := net.recv_tcp(client_sock, req_buf[:])
		req_str := string(req_buf[:n])
		ws_key := ""
		for line in strings.split_lines(req_str, context.temp_allocator) {
			if strings.has_prefix(strings.to_lower(line, context.temp_allocator), "sec-websocket-key:") {
				ws_key = strings.trim_space(line[len("sec-websocket-key:"):])
				break
			}
		}
		accept := http_pkg.ws_compute_accept(ws_key, context.temp_allocator)
		resp := fmt.tprintf(
			"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n",
			accept,
		)
		_, _ = net.send_tcp(client_sock, transmute([]u8)resp)

		// Read one masked client text frame (<126 bytes) and echo it unmasked.
		hdr: [2]u8
		if rn, _ := net.recv_tcp(client_sock, hdr[:]); rn < 2 { return }
		plen := int(hdr[1] & 0x7F)
		mask: [4]u8
		_, _ = net.recv_tcp(client_sock, mask[:])
		payload := make([]u8, plen, context.temp_allocator)
		_, _ = net.recv_tcp(client_sock, payload)
		for i in 0 ..< plen { payload[i] ~= mask[i % 4] }

		reply := fmt.tprintf("echo:%s", string(payload))
		frame := make([dynamic]u8, 0, 2 + len(reply), context.temp_allocator)
		append(&frame, 0x81, u8(len(reply)))
		append(&frame, ..transmute([]u8)reply)
		_, _ = net.send_tcp(client_sock, frame[:])
		// Keep socket open briefly until client closes.
		tmp: [16]u8
		_, _ = net.recv_tcp(client_sock, tmp[:])
	})
	srv.thr.data = &srv
	thread.start(srv.thr)
	defer {
		net.close(srv.listener)
		thread.join(srv.thr)
		thread.destroy(srv.thr)
	}

	wake_count := 0
	client: http_pkg.Client
	http_pkg.client_init(&client, {
		on_wake = proc(user: rawptr) {
			sync.atomic_add(cast(^int)user, 1)
		},
		wake_user = &wake_count,
	})
	defer http_pkg.client_destroy(&client)

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {ws(&client)}}))
	defer luau.destroy(&rt)

	logged := ""
	rt.on_log = proc(_, msg: string, user: rawptr) {
		out := cast(^string)user
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := fmt.tprintf(`
return {{
	init = function() return {{ started = false, id = nil, status = "init" }} end,
	frame = function(st)
		if not st.started then
			st.started = true
			local _, derr = ws.connect("ws://blocked.example.com/ws", {{}})
			assert(derr == "ws host denied by policy")
			local id, err = ws.connect("ws://127.0.0.1:%d/echo", {{
				on_open = function()
					st.status = "open"
					local ok, serr = ws.send(st.id, "ping")
					assert(ok and serr == nil)
				end,
				on_message = function(data, is_bin)
					assert(is_bin == false)
					st.status = data
					ws.close(st.id)
				end,
			}})
			assert(id ~= nil and err == nil)
			st.id = id
		end
		chiib.log(st.status)
	end,
}}
`, srv.port)

	mod_id, merr := luau.load_module(&rt, "ws_test.luau", src, {allowed_http_hosts = {"127.0.0.1"}})
	testing.expectf(t, merr.kind == .None, "ws load error: %s", merr.message)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	for i in 0 ..< 80 {
		ui.begin_frame(&ctx, {400, 300}, 1, i64(i * 16))
		ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
		rerr := luau.render(&rt, &ctx, mod_id)
		testing.expectf(t, rerr.kind == .None, "ws render error: %s", rerr.message)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		if logged == "echo:ping" { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, logged, "echo:ping")
	testing.expect(t, sync.atomic_load(&wake_count) >= 2, "on_wake fired on open + message")
}

@(test)
test_luau_graph_and_tab_scopes :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {widgets()}}))
	defer luau.destroy(&rt)

	src := `
return {
	init = function()
		return {
			x1 = 20, y1 = 40,
			x2 = 320, y2 = 60,
			laid_out = false,
		}
	end,
	frame = function(st)
		if not st.laid_out then
			local pos = wdg.graph_auto_layout(
				{ { width = 200, height = 90 }, { width = 200, height = 90 } },
				{ { from = 1, to = 2 } }
			)
			assert(#pos == 2 and pos[2].x > pos[1].x)
			st.x1, st.y1 = pos[1].x, pos[1].y
			st.x2, st.y2 = pos[2].x, pos[2].y
			st.laid_out = true
		end
		ui.tab_order_scope(5, function()
			ui.tab_skip_scope(true, function()
				local k = ui.key("skip_btn")
				wdg.button(k, "Skipped", "ghost")
				assert(ui.focus_visible(k) == false)
			end)
		end)
		local gk = ui.key("g1")
		local evs = wdg.graph(gk, { smooth_camera = false }, function()
			wdg.graph_group(1, { 1, 2 }, { title = "Stage 1" })
			wdg.graph_edge(10, 1, 2, 2, 1, { arrow = true, label = "ok" })
			st.x1, st.y1 = wdg.graph_node(1, st.x1, st.y1, {
				title = "Source",
				category = "src",
				ports = { { id = 2, side = "right" } },
			}, function()
				wdg.text("Hello")
			end)
			st.x2, st.y2 = wdg.graph_node(2, st.x2, st.y2, {
				title = "Sink",
				category = "dst",
				ports = { { id = 1, side = "left" } },
			})
			wdg.graph_minimap(ui.key("mm"), gk, { corner = "bottom_right" })
			wdg.graph_controls(ui.key("ctl"), gk, { corner = "bottom_left", show_auto_layout = true })
		end)
		assert(type(evs) == "table")
		assert(#wdg.graph_selected_nodes(gk) == 0)
	end,
}
`
	mod_id, err := luau.load_module(&rt, "graph_test.luau", src)
	testing.expectf(t, err.kind == .None, "load error: %s", err.message)

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	for frame in 0 ..< 2 {
		ui.begin_frame(&ctx, {900, 600}, 1, i64(frame) * 16)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr := luau.render(&rt, &ctx, mod_id)
		testing.expectf(t, rerr.kind == .None, "render error: %s", rerr.message)
		ui.end(&ctx)
		testing.expect(t, ui.end_frame(&ctx) == .None)
	}
}

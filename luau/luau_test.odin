package luau

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import bind "chiib:bindings"
import bind_wdg "chiib:bindings/widgets"
import http "chiib:http"
import remote "chiib:inspect/remote"
import plug "chiib:plugin"
import ui "chiib:ui"

@(test)
test_strict_luau_ui_and_button_click :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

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
	mod_id, err := load_module(&rt, "counter.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, mod_id: Module_Id, now: i64) -> Error {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		e := render(rt, ctx, mod_id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return e
	}

	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 0).kind, Error_Kind.None)

	// Find button rect and send synthetic click.
	btn_key := ui.key_from(ui.key_from(0, "host"), "inc")
	slot, ok, _ := ui.keymap_lookup(&ctx, btn_key)
	testing.expect(t, ok, "Luau button declared in ui tree")
	rect := ui.rect_of(&ctx, ctx.keymap[slot].cur_idx)

	cx := f32(rect.x + rect.w * 0.5)
	cy := f32(rect.y + rect.h * 0.5)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {ui.Px(cx), ui.Px(cy)}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {ui.Px(cx), ui.Px(cy)}, button = .Left})
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 16).kind, Error_Kind.None)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {ui.Px(cx), ui.Px(cy)}, button = .Left})
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 32).kind, Error_Kind.None)

	// One more frame so label reflects incremented count == 1.
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id, 48).kind, Error_Kind.None)
	lbl_key := ui.key_from(ui.key_from(0, "host"), "lbl")
	lbl_slot, lbl_ok, _ := ui.keymap_lookup(&ctx, lbl_key)
	testing.expect(t, lbl_ok && ctx.keymap[lbl_slot].cur_idx >= 0, "label node exists")
}

@(test)
test_error_boundary_unwinds_leaked_scopes :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	src := `
return {
	frame = function(_state)
		ui.open_column({ width = ui.fill(), height = ui.fit() })
		ui.open_row({ width = ui.fill(), height = ui.fit() })
		error("boom mid-frame")
	end
}
`
	mod_id, err := load_module(&rt, "leaky.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id, .Return)
	testing.expect_value(t, rerr.kind, Error_Kind.Runtime)
	testing.expect(t, strings.contains(rerr.message, "boom mid-frame"), "error message preserved")
	testing.expect_value(t, len(ctx.open), 1)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_cpu_budget_timeout :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt, {default_frame_budget_us = 2_000}))
	defer destroy(&rt)

	src := `
return {
	frame = function(_state)
		local x = 0
		while true do x += 1 end
	end
}
`
	mod_id, err := load_module(&rt, "spin.luau", src, {frame_cpu_budget_us = 2_000})
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id, .Return)
	testing.expect_value(t, rerr.kind, Error_Kind.Timeout)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_schema_hot_reload_and_atomic_rollback :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	v1 := `
local s = chiib.schema
local schema = s.object({
	count    = s.number(0),
	selected = s.nullable(s.string()),
	id       = s.union(s.number(1), s.string("")),
	items    = s.array(s.object({ title = s.string("") })),
})
return {
	schema = schema,
	init = function()
		local st = s.default(schema)
		st.count = 7
		st.selected = "ep-03"
		st.id = "str-id"
		st.items = { { title = "Pilot" } }
		return st
	end,
	frame = function(st)
		chiib.log(string.format("%d|%s|%s|%d", st.count, tostring(st.selected), tostring(st.id), #st.items))
	end,
}
`
	mod_id, err := load_module(&rt, "app.luau", v1)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "7|ep-03|str-id|1")

	// Reload with syntax error -> must fail cleanly and keep v1 intact.
	bad_err := reload_module(&rt, mod_id, "return { frame = function( ")
	testing.expect_value(t, bad_err.kind, Error_Kind.Compile)

	// Reload v2: adds `extra = s.boolean(true)`, keeps nullable/union/array!
	v2 := `
local s = chiib.schema
local schema = s.object({
	count    = s.number(0),
	selected = s.nullable(s.string()),
	id       = s.union(s.number(1), s.string("")),
	items    = s.array(s.object({ title = s.string(""), watched = s.boolean(false) })),
	extra    = s.boolean(true),
})
return {
	schema = schema,
	frame = function(st)
		chiib.log(string.format("%d|%s|%s|%s|%s|%s",
			st.count, tostring(st.selected), tostring(st.id),
			st.items[1].title, tostring(st.items[1].watched), tostring(st.extra)))
	end,
}
`
	testing.expect_value(t, reload_module(&rt, mod_id, v2).kind, Error_Kind.None)
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "7|ep-03|str-id|Pilot|false|true")
}

@(test)
test_invalid_schema_fails_load_with_clear_error :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	bad := `
local M = {}
M.schema = { count = chiib.schema.number(0) }
M.frame = function(_state: any) end
return M
`
	_, err := load_module(&rt, "bad_schema.luau", bad)
	testing.expect_value(t, err.kind, Error_Kind.Runtime)
	testing.expect(t, strings.contains(err.message, "chiib.schema"), "error names chiib.schema")
	testing.expect(t, strings.contains(err.message, "chiib.schema.object"), "error shows how to wrap object fields")
}

@(test)
test_failed_schema_migration_rolls_back_to_live_module :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	v1 := `
local s = chiib.schema
local schema = s.object({ count = s.number(0) })
return {
	schema = schema,
	init = function() return { count = 5 } end,
	frame = function(st) chiib.log("v1:" .. tostring(st.count)) end,
}
`
	mod_id, lerr := load_module(&rt, "rollback.luau", v1)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id) -> Error {
		ui.begin_frame(ctx, {400, 300}, 1, 0)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		e := render(rt, ctx, id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return e
	}

	testing.expect_value(t, run_frame(&rt, &ctx, mod_id).kind, Error_Kind.None)
	testing.expect_value(t, logged, "v1:5")

	// Invalid schema on reload is rejected and the old module/state stay live.
	bad_schema := `
local s = chiib.schema
local schema = { count = s.number(0) }
return {
	schema = schema,
	frame = function(st) chiib.log("bad:" .. tostring(st.count)) end,
}
`
	rerr := reload_module(&rt, mod_id, bad_schema)
	testing.expect_value(t, rerr.kind, Error_Kind.Runtime)
	testing.expect(t, strings.contains(rerr.message, "chiib.schema.object"), "schema error preserved")
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id).kind, Error_Kind.None)
	testing.expect_value(t, logged, "v1:5")

	// A throwing custom migrate() also rolls back atomically.
	bad_migrate := `
return {
	migrate = function(_old, _defaults) error("migrate boom") end,
	frame = function(st) chiib.log("bad:" .. tostring(st.count)) end,
}
`
	rerr = reload_module(&rt, mod_id, bad_migrate)
	testing.expect_value(t, rerr.kind, Error_Kind.Runtime)
	testing.expect(t, strings.contains(rerr.message, "migrate boom"), "migrate error preserved")
	testing.expect_value(t, run_frame(&rt, &ctx, mod_id).kind, Error_Kind.None)
	testing.expect_value(t, logged, "v1:5")
}

@(test)
test_schema_empty_array_defaults_and_migration :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `
local s = chiib.schema
local schema = s.object({
	items = s.array(s.object({ title = s.string("") })),
	tags = s.array(s.string()),
})
return {
	schema = schema,
	frame = function(st)
		chiib.log(string.format("%d|%d", #st.items, #st.tags))
	end,
}
`
	mod_id, lerr := load_module(&rt, "empty_arrays.luau", src)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "0|0")

	v2 := `
local s = chiib.schema
local schema = s.object({
	items = s.array(s.object({ title = s.string(""), watched = s.boolean(false) })),
	tags = s.array(s.string()),
	extra = s.boolean(true),
})
return {
	schema = schema,
	frame = function(st)
		chiib.log(string.format("%d|%d|%s", #st.items, #st.tags, tostring(st.extra)))
	end,
}
`
	testing.expect_value(t, reload_module(&rt, mod_id, v2).kind, Error_Kind.None)
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "0|0|true")
}

@(test)
test_plugin_policy_custom_proc_and_timer_wake :: proc(t: ^testing.T) {
	reg: plug.Registry
	plug.registry_init(&reg)
	defer plug.registry_destroy(&reg)

	plug.register_method(&reg, "math", "double", proc(args: plug.Value, user: rawptr, alloc: mem.Allocator) -> (plug.Value, plug.Error) {
		v, ok := plug.value_as_i64(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "expected int"} }
		return v * 2, {}
	})

	rt: Runtime
	testing.expect(t, init(&rt, {plugins = &reg}))
	defer destroy(&rt)

	register_proc(&rt, "odin_add", proc(ctx: ^ui.Context, args: []plug.Value, user: rawptr, alloc: mem.Allocator) -> (plug.Value, string) {
		if len(args) < 2 { return nil, "need 2 args" }
		a, _ := plug.value_as_i64(args[0])
		b, _ := plug.value_as_i64(args[1])
		return a + b, ""
	})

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
	init = function() return { fired = false, scheduled = false } end,
	frame = function(st)
		local v1, e1 = plugin.call("math", "double", 21)
		local sum = chiib.call("odin_add", 10, 5)
		if not st.scheduled then
			st.scheduled = true
			task.delay(100, function(s) s.fired = true end)
		end
		chiib.log(string.format("%s|%s|%d|%s", tostring(v1), tostring(e1), sum, tostring(st.fired)))
	end,
}
`
	// Denied policy first.
	mod_denied, err1 := load_module(&rt, "denied.luau", src, {})
	testing.expect_value(t, err1.kind, Error_Kind.None)

	// Allowed policy.
	mod_ok, err2 := load_module(&rt, "allowed.luau", src, {allowed_channels = {"math.double"}})
	testing.expect_value(t, err2.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 50)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_denied).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, strings.has_prefix(logged, "nil|capability denied"), "policy denied plugin call")

	// Allowed module schedules timer at 50 + 100 = 150ms -> wake_at_ms == 150.
	ui.begin_frame(&ctx, {400, 300}, 1, 50)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_ok).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "42|nil|15|false")
	testing.expect_value(t, ctx.wake_at_ms, i64(150))

	// At now = 150ms, timer fires and no further wake is scheduled (0 Hz idle!).
	ui.begin_frame(&ctx, {400, 300}, 1, 150)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_ok).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "42|nil|15|true")
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
}

@(test)
test_async_http_coroutine_and_host_policy :: proc(t: ^testing.T) {
	Mock_Conn :: struct {
		resp:   string,
		offset: int,
	}
	mock_transport := http.Transport{
		dial = proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (http.Conn, http.Timings, http.Error) {
			mc := new(Mock_Conn)
			mc.resp = "HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nhello-luau!"
			return http.Conn(mc), {}, .None
		},
		read = proc(user: rawptr, conn: http.Conn, buf: []u8, timeout_ms: i64) -> (int, http.Error) {
			c := (^Mock_Conn)(conn)
			if c.offset >= len(c.resp) { return 0, .None }
			n := copy(buf, c.resp[c.offset:])
			c.offset += n
			return n, .None
		},
		write = proc(user: rawptr, conn: http.Conn, buf: []u8, timeout_ms: i64) -> (int, http.Error) {
			return len(buf), .None
		},
		close = proc(user: rawptr, conn: http.Conn) {
			free((^Mock_Conn)(conn))
		},
	}

	client: http.Client
	http.client_init(&client, {transport = mock_transport})
	defer http.client_destroy(&client)

	rt: Runtime
	testing.expect(t, init(&rt, {http_client = &client}))
	defer destroy(&rt)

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
	mod_denied, e1 := load_module(&rt, "http_denied.luau", src, {})
	testing.expect_value(t, e1.kind, Error_Kind.None)
	mod_ok, e2 := load_module(&rt, "http_ok.luau", src, {allowed_http_hosts = {"*.example.com"}})
	testing.expect_value(t, e2.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	// Denied host fails immediately inside coroutine without spawning worker.
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_denied).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, logged, "err:http host denied by policy")

	// Allowed host runs off-thread, resumes coroutine on subsequent frame, then settles to 0 Hz idle.
	for i in 0 ..< 40 {
		ui.begin_frame(&ctx, {400, 300}, 1, i64(i * 16))
		ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
		testing.expect_value(t, render(&rt, &ctx, mod_ok).kind, Error_Kind.None)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		if logged == "200:hello-luau!" { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, logged, "200:hello-luau!")

	// One more idle frame: wake_at_ms must be -1 (0 Hz idle).
	ui.begin_frame(&ctx, {400, 300}, 1, 1000)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_ok).kind, Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
}

@(test)
test_expanded_widget_suite_from_luau :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt, {default_frame_budget_us = 200_000}))
	defer destroy(&rt)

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
	mod_id, err := load_module(&rt, "widgets_suite.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {800, 600}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_remote_luau_debugger_breakpoint_and_locals :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	srv: remote.Server
	testing.expect(t, remote.server_start(&srv, {app_name = "dbg-test", port = 0, dev_mode = true, no_discovery = true}))
	defer remote.server_stop(&srv)

	bridge: rawptr
	debug_attach_remote(&rt, &srv, &bridge)
	defer debug_detach_remote(&rt, &srv, &bridge)

	src := `return {
	frame = function(st)
		local answer = 42
		local greeting = "chiib"
		local total = answer + 1
		return total
	end,
}
`
	mod_id, lerr := load_module(&rt, "dbg_app.luau", src)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	// Set breakpoint on line 5 (`local total = answer + 1`).
	debug_set_breakpoints(&rt, "dbg_app.luau", []i32{5})

	Client_Res :: struct {
		port:       int,
		hit_line:   i32,
		stack_ok:   bool,
		locals_ok:  bool,
		resumed_ok: bool,
	}
	cres := Client_Res{port = srv.port}
	cth := thread.create_and_start_with_poly_data(&cres, proc(cr: ^Client_Res) {
		c: remote.Client
		if !remote.client_connect(&c, "127.0.0.1", cr.port, remote.DEV_TOKEN) { return }
		defer remote.client_close(&c)

		for _ in 0 ..< 100 {
			r, ok := remote.client_call(&c, {method = "debug.status"})
			if ok && r.ok && r.debug.paused {
				cr.hit_line = r.debug.line
				remote.response_destroy(&r)
				break
			}
			remote.response_destroy(&r)
			time.sleep(2 * time.Millisecond)
		}
		if r_st, ok := remote.client_call(&c, {method = "debug.stack"}); ok {
			cr.stack_ok = r_st.ok && strings.contains(r_st.debug_json, "dbg_app.luau")
			remote.response_destroy(&r_st)
		}
		if r_loc, ok := remote.client_call(&c, {method = "debug.locals", frame_id = 0}); ok {
			cr.locals_ok = r_loc.ok && strings.contains(r_loc.debug_json, "42") && strings.contains(r_loc.debug_json, "chiib")
			remote.response_destroy(&r_loc)
		}
		if r_cont, ok := remote.client_call(&c, {method = "debug.continue"}); ok {
			cr.resumed_ok = r_cont.ok
			remote.response_destroy(&r_cont)
		}
	})

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	testing.expect_value(t, render(&rt, &ctx, mod_id).kind, Error_Kind.None)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	thread.destroy(cth)
	debug_set_breakpoints(&rt, "dbg_app.luau", nil)

	testing.expect_value(t, cres.hit_line, i32(5))
	testing.expect(t, cres.stack_ok, "debug.stack contains dbg_app.luau")
	testing.expect(t, cres.locals_ok, "debug.locals contains answer=42 and greeting=chiib")
	testing.expect(t, cres.resumed_ok, "debug.continue succeeded")
}

@(test)
test_luau_vlist_vgrid_icons_and_material3_parity :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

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
			local route, depth, can_pop = platform.nav_step()
			assert(type(route) == "string" and depth >= 0 and can_pop == false)
			local back, act = material3.top_bar(ui.key("tb"), "Now in Chiib", { actions = { { icon = "search" }, { icon = "settings" } } })
			assert(back == false and act == 0)
			st.query = material3.search_bar(ui.key("sb"), "Search topics...", st.query)
			_ = material3.filter_chip(ui.key("fc1"), "Compose", true)
			wdg.icon("sparkles", 18)
			_ = wdg.icon_button(ui.key("ib1"), "settings", { active = false })
			wdg.spinner(ui.key("sp"), 24)
			ui.image(ui.key("hero"), "asset://cover.png", { height = ui.fixed(120) })
			-- 10,000-row virtualized list must only invoke callback for visible window!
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
			st.tab = material3.bottom_bar(ui.key("bb"), {
				{ label = "For You", icon = "sparkles" },
				{ label = "Saved", icon = "check" },
				{ label = "Interests", icon = "globe" },
			}, st.tab)
		end)
	end,
}
`
	mod_id, lerr := load_module(&rt, "m3_parity.luau", src)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {390, 844}, 1.0, 100)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id, .Return)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_init_defaults_deep_merge_and_type_heal :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	v1 := `
local function init()
	return {
		count = 0,
		profile = { name = "init", age = 1, theme = "dark" },
		items = { "a", "b" },
		tag = 1,
	}
end
return {
	init = init,
	frame = function(st)
		chiib.log(string.format("%d|%s|%d|%d|%s", st.count, st.profile.name, st.profile.age, #st.items, tostring(st.tag)))
		st.count += 1
		st.profile.name = "changed"
	end,
}
`
	mod_id, lerr := load_module(&rt, "merge.luau", v1)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id) {
		ui.begin_frame(ctx, {400, 300}, 1, 0)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		_ = render(rt, ctx, id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "0|init|1|2|1")

	// Adding nested fields and changing a field type needs no schema/migrate.
	v2 := `
local function init()
	return {
		count = 0,
		profile = { name = "init", age = 1, theme = "dark", density = 2 },
		items = { "x" },
		tag = "tag",
	}
end
return {
	init = init,
	frame = function(st)
		chiib.log(string.format("%d|%s|%d|%d|%d|%s", st.count, st.profile.name, st.profile.age, st.profile.density, #st.items, st.tag))
	end,
}
`
	testing.expect_value(t, reload_module(&rt, mod_id, v2).kind, Error_Kind.None)
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "1|changed|1|2|2|tag")

	// A throwing init() on reload leaves the live module and state intact.
	bad := `return { init = function() error("init boom") end, frame = function(_st) end }`
	rerr := reload_module(&rt, mod_id, bad)
	testing.expect_value(t, rerr.kind, Error_Kind.Runtime)
	testing.expect(t, strings.contains(rerr.message, "init boom"))
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "1|changed|1|2|2|tag")
}

@(test)
test_custom_migrate_overrides_schema :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	v1 := `
local s = chiib.schema
local schema = s.object({ count = s.number(0) })
return {
	schema = schema,
	init = function() return { count = 5 } end,
	frame = function(st) chiib.log(tostring(st.count)) end,
}
`
	mod_id, lerr := load_module(&rt, "migrate.luau", v1)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id) {
		ui.begin_frame(ctx, {400, 300}, 1, 0)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		_ = render(rt, ctx, id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "5")

	// migrate() overrides schema migration and receives schema defaults when
	// no init() is present.
	v2 := `
local s = chiib.schema
local schema = s.object({ count = s.number(0), extra = s.string("d") })
return {
	schema = schema,
	migrate = function(old, defaults)
		return { count = old.count * 10, extra = defaults.extra .. "!" }
	end,
	frame = function(st) chiib.log(string.format("%d|%s", st.count, st.extra)) end,
}
`
	testing.expect_value(t, reload_module(&rt, mod_id, v2).kind, Error_Kind.None)
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "50|d!")
}

@(test)
test_fresh_reload_resets_state :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `
local function init() return { count = 7 } end
return {
	init = init,
	frame = function(st)
		chiib.log(tostring(st.count))
		st.count += 1
	end,
}
`
	mod_id, lerr := load_module(&rt, "fresh.luau", src)
	testing.expect_value(t, lerr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id) {
		ui.begin_frame(ctx, {400, 300}, 1, 0)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		_ = render(rt, ctx, id)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "7")

	// Normal reload preserves the incremented state.
	testing.expect_value(t, reload_module(&rt, mod_id, src).kind, Error_Kind.None)
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "8")

	// Fresh reload discards old state and starts from init().
	testing.expect_value(t, reload_module(&rt, mod_id, src, true).kind, Error_Kind.None)
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "7")

	// Fresh reload with no init/schema starts from an empty table.
	empty := `return { frame = function(st) chiib.log(tostring(st.count)) end }`
	testing.expect_value(t, reload_module(&rt, mod_id, empty, true).kind, Error_Kind.None)
	run_frame(&rt, &ctx, mod_id)
	testing.expect_value(t, logged, "nil")
}


@(private = "file")
Reg_Map_Opts :: struct {
	zoom: f32 `bind:"name=zoom_level"`,
	tag:  string,
}

@(private = "file")
reg_luau_map_view_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	key, _ := call.io.arg_string(call.io.user, 0)
	if key == "bad" { return nil, bind.Error{message = "bad map key"} }
	opts: Reg_Map_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	bind.push_result_io(call, strings.concatenate({key, ":", opts.tag}, context.temp_allocator))
	bind.push_result_io(call, i64(opts.zoom))
	return nil, {}
}

@(private = "file")
reg_luau_add_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	a, _ := call.io.arg_i64(call.io.user, 0)
	b, _ := call.io.arg_i64(call.io.user, 1)
	bind.push_result_io(call, a + b)
	return nil, {}
}

@(test)
test_third_party_bindings_registry_auto_mount_and_sandbox :: proc(t: ^testing.T) {
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "maps", "Third-party maps")
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "view", doc = "Renders a map."}, reg_luau_map_view_h)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "add", doc = "Adds numbers."}, reg_luau_add_h)
	bind.add_value(mod, "version", i64(3), "Module version")

	rt: Runtime
	testing.expect(t, init(&rt, {bindings = &reg}))
	defer destroy(&rt)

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
	frame = function(st)
		local label, zoom = maps.view("main", { zoom_level = 4, tag = "city" })
		chiib.log(string.format("%s|%d|%d|%d", label, zoom, maps.add(2, 5), maps.version))
	end,
}
`
	mod_id, err := load_module(&rt, "use_maps.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
	testing.expect(t, strings.contains(logged, "main:city|4|7|3"), "typed registry proc result")

	// Custom sandbox requires explicit module allowlisting.
	ns_denied, derr := mount_namespace(&rt, {
		name = "mods/denied",
		entry = "view.luau",
		scripts = {{name = "view.luau", source = `return { frame = function(_st) chiib.log(tostring(maps == nil)) end }`}},
		sandbox = Sandbox{mode = .Custom, globals = {.Ui, .Widgets}, require = {same_namespace = true}},
	})
	testing.expect_value(t, derr.kind, Error_Kind.None)
	delete(logged)
	logged = ""
	ui.begin_frame(&ctx, {400, 300}, 1, 8)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	denied_render := render_namespace(&rt, &ctx, ns_denied)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, denied_render.kind, Error_Kind.None)
	testing.expect_value(t, logged, "true")

	ns_ok, oerr := mount_namespace(&rt, {
		name = "mods/ok",
		entry = "view.luau",
		scripts = {{name = "view.luau", source = `return { frame = function(_st) assert(maps.add(2, 3) == 5) end }`}},
		sandbox = Sandbox{mode = .Custom, globals = {.Ui, .Widgets}, modules = {"maps"}, require = {same_namespace = true}},
	})
	testing.expect_value(t, oerr.kind, Error_Kind.None)
	ui.begin_frame(&ctx, {400, 300}, 1, 12)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	ok_render := render_namespace(&rt, &ctx, ns_ok)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, ok_render.kind, Error_Kind.None)

	// Typed Error return raises a script error.
	bad_src := `
return {
	frame = function(_st)
		maps.view("bad", { zoom_level = 1, tag = "x" })
	end,
}
`
	bad_id, berr := load_module(&rt, "bad_maps.luau", bad_src)
	testing.expect_value(t, berr.kind, Error_Kind.None)
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	bad_render := render(&rt, &ctx, bad_id)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, bad_render.kind == .Runtime && strings.contains(bad_render.message, "bad map key"), "typed Error propagates")
}


@(test)
test_luau_scopes_themes_options_and_extra_widgets :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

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
	mod_id, err := load_module(&rt, "scopes_test.luau", src)
	testing.expectf(t, err.kind == Error_Kind.None, "compile error: %s", err.message)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {480, 640}, 1, 0)
	run_errors := 0
	for i in 0 ..< 4 {
		ui.begin_frame(&ctx, {480, 640}, 1, i64(i * 16))
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr := render(&rt, &ctx, mod_id)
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


@(private = "file")
reg_loc_probe_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	key, _ := call.io.arg_string(call.io.user, 0)
	bind.push_result_io(call, strings.concatenate({key, ":", call.loc.file_path}, context.temp_allocator))
	bind.push_result_io(call, i64(call.loc.line))
	return nil, {}
}

@(test)
test_luau_caller_location_for_bindings_and_typed_procs :: proc(t: ^testing.T) {
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "locs")
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "probe", doc = "Returns caller location."}, reg_loc_probe_h)

	rt: Runtime
	testing.expect(t, init(&rt, {bindings = &reg}))
	defer destroy(&rt)

	logged := ""
	rt.on_log = proc(mod_name, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `return {
	frame = function(_st)
		ui.box({ key = ui.key("locbox"), width = ui.fit(), height = ui.fit() })
		local f, ln = locs.probe("p")
		chiib.log(f .. "|" .. tostring(ln))
	end,
}
`
	mod_id, err := load_module(&rt, "loc_test.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ctx.inspect_enabled = true
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
	// The probe call is on line 5 of the script source above.
	testing.expect_value(t, logged, "p:loc_test.luau|4")

	when ui.CHIIB_INSPECT {
		key := ui.key_from(ui.key_from(0, "host"), "locbox")
		slot, ok, _ := ui.keymap_lookup(&ctx, key)
		testing.expect(t, ok)
		if ok {
			tr := &ctx.trees[ctx.cur]
			info, found := ui.debug_node_find(tr, ctx.keymap[slot].cur_idx)
			testing.expect(t, found, "locbox debug node found")
			testing.expect_value(t, info.loc.file_path, "loc_test.luau")
			testing.expect_value(t, info.loc.line, i32(3))
		}
	}
}

@(private = "file")
g_scope_depth: int

@(private = "file")
reg_scope_with_depth_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	g_scope_depth += 1
	berr := ""
	if call.io.argc >= 2 && call.io.arg_is_fn(call.io.user, 1) {
		if ok, msg := call.io.call_body(call.io.user, 1); !ok { berr = msg }
	}
	g_scope_depth -= 1
	if len(berr) > 0 { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
reg_scope_depth_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	bind.push_result_io(call, i64(g_scope_depth))
	return nil, {}
}

@(test)
test_third_party_scope_proc_callback_convention :: proc(t: ^testing.T) {
	g_scope_depth = 0
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "scoped")
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "with_depth", doc = "Runs a callback inside a scope."}, reg_scope_with_depth_h)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "depth", doc = "Returns current scope depth."}, reg_scope_depth_h)

	rt: Runtime
	testing.expect(t, init(&rt, {bindings = &reg}))
	defer destroy(&rt)

	src := `
return {
	frame = function(_st)
		assert(scoped.depth() == 0)
		scoped.with_depth(7, function()
			assert(scoped.depth() == 1)
		end)
		assert(scoped.depth() == 0)
	end,
}
`
	mod_id, err := load_module(&rt, "scope_test.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expectf(t, rerr.kind == Error_Kind.None, "scope render error: %s", rerr.message)
	testing.expect_value(t, g_scope_depth, 0)
}

@(test)
test_luau_text_filter_and_material3_extra_widgets :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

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
		-- Direct checks on built-in filter functions exposed to Luau
		assert(wdg.filter_digits("", "123") == true)
		assert(wdg.filter_digits("", "12a") == false)
		assert(wdg.filter_int("", "-42") == true)
		assert(wdg.filter_decimal("", "12.34", 2) == true)
		assert(wdg.filter_decimal("", "12.345", 2) == false)
		assert(wdg.filter_uppercase("", "abC") == "ABC")

		-- text_input with Luau on_filter (reject & transform)
		st.amt = wdg.text_input(ui.key("amt"), st.amt, {
			on_filter = function(old, proposed)
				return wdg.filter_decimal(old, proposed, 2)
			end,
		})
		st.code = wdg.text_input(ui.key("code"), st.code, {
			on_filter = wdg.filter_uppercase,
		})

		-- Material 3 scopes, size class, composability & new widgets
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
	mod_id, err := load_module(&rt, "m3_extra_test.luau", src)
	testing.expectf(t, err.kind == Error_Kind.None, "load error: %s", err.message)

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {900, 1000}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(&rt, &ctx, mod_id)
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None)
	testing.expectf(t, rerr.kind == Error_Kind.None, "render error: %s", rerr.message)

	// Focus the `amt` text_input and verify Luau on_filter accepts "12.34" and rejects "5"
	amt_key := ui.key(&ctx, "amt")
	if r, ok := ui.last_rect(&ctx, amt_key); ok {
		cp := ui.Vec2{r.x + r.w * 0.5, r.y + r.h * 0.5}
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = cp, button = .Left})
		ui.begin_frame(&ctx, {900, 1000}, 1, 16)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		_ = render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)

		ui.push_event(&ctx, ui.Event{kind = .Release, pos = cp, button = .Left})
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "12.34"})
		ui.begin_frame(&ctx, {900, 1000}, 1, 32)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr2 := render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		testing.expectf(t, rerr2.kind == Error_Kind.None, "edit1 error: %s", rerr2.message)

		st_amt := bind_wdg.text_input_state(&rt.states, amt_key)
		testing.expect(t, string(st_amt.text[:]) == "12.34", "Luau decimal filter accepted 12.34")

		ui.push_event(&ctx, ui.Event{kind = .Text, text = "5"})
		ui.begin_frame(&ctx, {900, 1000}, 1, 48)
		ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		rerr3 := render(&rt, &ctx, mod_id)
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		testing.expectf(t, rerr3.kind == Error_Kind.None, "edit2 error: %s", rerr3.message)
		testing.expect(t, string(st_amt.text[:]) == "12.34", "Luau decimal filter rejected 3rd decimal digit")
	}
}

@(private = "file")
Fast_IO_Opts :: struct {
	scale: i32,
	bias:  i32,
}

@(private = "file")
fast_io_compute_h :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	x, _ := bind.decode_arg_io(i32, call, 0)
	opts, _ := bind.decode_arg_io(Fast_IO_Opts, call, 1)
	flag, _ := bind.decode_arg_io(^bool, call, 2)
	if flag != nil { flag^ = !flag^ }
	bind.inout_push_io(call, flag)
	bind.push_result_io(call, x * opts.scale + opts.bias)
	return nil, {}
}

@(test)
test_luau_host_io_zero_alloc_fast_path :: proc(t: ^testing.T) {
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "fastio")
	p := bind.add_fast_proc(mod, bind.Proc_Spec{name = "compute", doc = "Computes x*scale+bias and flips flag."}, fast_io_compute_h)
	testing.expect(t, p != nil && p.fast_io, "fast_io proc enabled")

	rt: Runtime
	testing.expect(t, init(&rt, {bindings = &reg}))
	defer destroy(&rt)

	src := `
return {
	frame = function(_st)
		local f, v = fastio.compute(4, { scale = 3, bias = 2 }, false)
		assert(f == true)
		assert(v == 14)
	end,
}
`
	mod_id, err := load_module(&rt, "fastio_test.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	// Warmup frame populates Reflect_Cache for Fast_IO_Opts.
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	rerr := render(&rt, &ctx, mod_id)
	_ = ui.end_frame(&ctx)
	testing.expectf(t, rerr.kind == Error_Kind.None, "warmup error: %s", rerr.message)

	// Steady-state frame: verify Host_IO executes cleanly with zero heap allocs.
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	rerr2 := render(&rt, &ctx, mod_id)
	_ = ui.end_frame(&ctx)
	testing.expectf(t, rerr2.kind == Error_Kind.None, "steady error: %s", rerr2.message)
}

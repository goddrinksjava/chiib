package luau

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import bind "chiib:bindings"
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
		ui.label("Count: " .. tostring(state.count), { key = "lbl" })
		if wdg.button("inc", "Increment") then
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
	testing.expect(t, init(&rt))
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
			wdg.toolbar("tb", function()
				wdg.badge("SUITE", "ok")
				wdg.kbd("Ctrl+K")
			end)
			st.tab = wdg.tabs("t", { "General", "Charts" }, st.tab, "underline")
			st.seg = wdg.segmented("s", { "Day", "Week", "Month" }, st.seg)
			st.combo_idx = wdg.combo("c", { "Alpha", "Beta", "Gamma" }, st.combo_idx)
			st.num = wdg.number_input("n", st.num, { min = 0, max = 100 })
			if wdg.radio("r1", "Option A", st.radio_idx == 1) then st.radio_idx = 1 end
			if wdg.chip("ch1", "Active", st.chip_on) then st.chip_on = not st.chip_on end
			wdg.kv_row("kv1", "engine", "luau")
			_ = wdg.list_row("lr1", "Row One", true, "Subtitle")
			wdg.sparkline("sp1", { 1, 4, 2, 8, 5, 9 })
			st.open_sec = wdg.collapsible("col1", "Details", st.open_sec, function()
				wdg.text("Inside collapsible")
			end)
			st.modal_open = wdg.modal("m1", st.modal_open, function()
				wdg.text("Modal body")
			end)
			wdg.toasts("toasts")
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
		mobile.theme_scope("dark", function()
			local route, depth, can_pop = mobile.nav_step()
			assert(type(route) == "string" and depth >= 0 and can_pop == false)
			local back, act = mobile.top_bar("tb", "Now in Chiib", { actions = { "search", "settings" } })
			assert(back == false and act == 0)
			st.query = mobile.search_bar("sb", "Search topics...", st.query)
			_ = mobile.filter_chip("fc1", "Compose", true)
			wdg.icon("sparkles", 18)
			_ = wdg.icon_button("ib1", "settings", false)
			wdg.spinner("sp", 24)
			ui.image("hero", "asset://cover.png", { height = ui.fixed(120) })
			-- 10,000-row virtualized list must only invoke callback for visible window!
			ui.vlist("vl", 10000, 48, function(i: number)
				st.rendered_rows += 1
				wdg.text("Item " .. tostring(i))
			end)
			assert(st.rendered_rows > 0 and st.rendered_rows < 60)
			ui.vgrid("vg", 100, 2, 64, function(i: number)
				wdg.text("Topic " .. tostring(i))
			end)
			st.dlg_open = mobile.dialog("dlg", st.dlg_open, "Settings", function()
				wdg.text("Theme options")
			end)
			st.tab = mobile.bottom_bar("bb", {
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
reg_luau_map_view :: proc(call: ^bind.Call, key: string, opts: Reg_Map_Opts) -> (string, i64, bind.Error) {
	if key == "bad" { return "", 0, bind.Error{message = "bad map key"} }
	// options struct decoded from a Lua table; context and state reachable
	_ = call
	return strings.concatenate({key, ":", opts.tag}, context.temp_allocator), i64(opts.zoom), {}
}

@(private = "file")
reg_luau_add :: proc(a: i64, b: i64) -> i64 { return a + b }

@(test)
test_third_party_bindings_registry_auto_mount_and_sandbox :: proc(t: ^testing.T) {
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "maps", "Third-party maps")
	bind.add_proc(mod, "view", "Renders a map.", reg_luau_map_view)
	bind.add_proc(mod, "add", "Adds numbers.", reg_luau_add)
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
			gap = 8, gap_lines = 4, pad = 8, shadow = ui.rgba(0,0,0,80),
			radii4 = { 6, 6, 6, 6 }, wheel = "vertical",
		}, function()
			ui.overlay({ key = "ov", width = ui.fill(), height = ui.fit() }, function()
				ui.absolute({ key = "abs", width = ui.fit(), height = ui.fit() }, function()
					ui.wrap_row({ gap = 4 }, function()
						ui.wrap_column({ gap = 4 }, function()
							ui.inline({ gap = 4 }, function()
								ui.label("scoped", { text_align = "center", max_lines = 2, ellipsize = true })
							end)
						end)
					end)
				end)
			end)
			ui.inert_scope(true, "pointer", function()
				ui.disabled_scope(true, function()
					ui.alpha_scope(0.5, function()
						wdg.text("scoped widgets")
					end)
				end)
			end)
			ui.selection_area_scope({ key = "selarea", width = ui.fill(), height = ui.fit() }, function()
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

			wdg.theme_scope("one_dark", function()
				local th = wdg.current_theme()
				assert(type(th) == "table" and type(th.colors) == "table")
				assert(th.colors.background ~= nil)
			end)
			wdg.theme_scope({ preset = "catppuccin_mocha", accent = ui.hex(0xFF0000) }, function()
				local th = wdg.current_theme()
				assert(th.colors.accent == ui.hex(0xFF0000))
			end)

			wdg.card("card1", {}, function()
				wdg.status_bar("sb", function()
					wdg.text("status")
				end)
				wdg.toolbar("tb", function()
					wdg.text("toolbar")
				end)
				if wdg.button(ui.key("btn"), "Click") then st.tab += 1 end
			end)

			wdg.badge("ok", "ok", {})
			wdg.kbd("Ctrl+S", {})
			wdg.divider(false, {})
			wdg.progress("prog", 0.4, {})
			wdg.spinner("spin", 18, {})
			wdg.slider("sl", 0.5, 0, 1, {}, {})
			wdg.segmented("seg", { "A", "B" }, 1, {})
			wdg.tabs("tabs", { "One", "Two" }, 1, "segmented", {})
			wdg.combo("combo", { "x", "y" }, 1, {}, {})
			wdg.collapsible("col", "Title", true, function()
				wdg.text("body")
			end, {})
			wdg.modal("mod", false, function() wdg.text("m") end, {})
			wdg.toasts("toasts", {})
			wdg.toast_push("title", "body", "info", 1000)
			wdg.toast_dismiss(1)
			wdg.banner("ban", "hello", "warn", true, {})
			wdg.breadcrumb("bc", { "root", "leaf" }, {})
			wdg.settings_row_label("Setting", "Sub")
			wdg.bottom_nav("bn", { "Home", "Settings" }, 1, 0, {})
			wdg.tooltip("tip", "btn", "Tip text", { side = "above", align = "end" })

			local sel, sel_changed = wdg.multi_select("ms", { "alpha", "beta" }, { "alpha" }, {})
			assert(type(sel) == "table" and #sel == 1)

			wdg.split_pane("split", "horizontal", { min_a = 100, min_b = 100, ratio = 0.5 }, function()
				wdg.text("left")
			end, function()
				wdg.text("right")
			end)

			local sel_id, tog_id, hov_id = wdg.tree("tree", {
				{ id = 1, depth = 0, label = "Root", has_children = true, expanded = true },
				{ id = 2, depth = 1, label = "Leaf", selected = true },
			}, {})
			assert(sel_id ~= nil)

			local sort_col, sort_desc, act = wdg.table("tbl", {
				{ title = "Name", weight = 1, sortable = true, resizable = true },
				{ title = "Value", weight = 1 },
			}, 3, function(row, col)
				wdg.text("r" .. tostring(row) .. "c" .. tostring(col))
			end, {})
			assert(sort_col ~= nil)

			wdg.bar_chart("bar", { "A", "B" }, { { label = "S1", values = { 2, 3 } } }, { title = "Bars" })
			wdg.line_plot("line", { { label = "S1", ys = { 1, 2, 3 }, smooth = true } }, { title = "Lines" })
			wdg.radar_chart("radar", { "a", "b", "c" }, { { label = "S", values = { 0.5, 0.7, 0.4 } } }, { title = "Radar" })
			wdg.donut_chart("donut", { { label = "a", value = 3 }, { label = "b", value = 5 } }, { title = "Donut" })
			wdg.ring_gauge("gauge", { { fraction = 0.7 } }, "70%", "done", {})

			ui.clipboard_set("clip")
			local got, gok = ui.clipboard_get()
			assert(gok and got == "clip")
			local a = ui.anim("anim1", 1.0)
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
reg_loc_probe_proc :: proc(key: string, loc: runtime.Source_Code_Location) -> (string, i64) {
	return strings.concatenate({key, ":", loc.file_path}, context.temp_allocator), i64(loc.line)
}

@(test)
test_luau_caller_location_for_bindings_and_typed_procs :: proc(t: ^testing.T) {
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "locs")
	bind.add_proc(mod, "probe", "Returns caller location.", reg_loc_probe_proc)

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
		ui.box({ key = "locbox", width = ui.fit(), height = ui.fit() })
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
reg_scope_open :: proc(call: ^bind.Call, x: i64) -> bool {
	_ = call
	_ = x
	g_scope_depth += 1
	return true
}

@(private = "file")
reg_scope_close :: proc(call: ^bind.Call, x: i64) {
	_ = call
	_ = x
	g_scope_depth -= 1
}

@(private = "file")
reg_scope_depth :: proc() -> i64 {
	return i64(g_scope_depth)
}

@(test)
test_third_party_scope_proc_callback_convention :: proc(t: ^testing.T) {
	g_scope_depth = 0
	reg: bind.Registry
	bind.registry_init(&reg)
	defer bind.registry_destroy(&reg)
	mod := bind.register_module(&reg, "scoped")
	bind.add_scope_proc(mod, "with_depth", "Runs a callback inside a scope.", reg_scope_open, reg_scope_close)
	bind.add_proc(mod, "depth", "Returns current scope depth.", reg_scope_depth)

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

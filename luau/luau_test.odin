package luau

import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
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

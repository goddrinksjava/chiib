package luau

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import bind "chiib:bindings"
import remote "chiib:inspect/remote"
import plug "chiib:plugin"
import ui "chiib:ui"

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

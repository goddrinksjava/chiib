package luau

import "core:mem"
import "core:strings"
import "core:testing"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
push_test_i64 :: proc(ctx: ^ui.Context, args: []plug.Value, user: rawptr, alloc: mem.Allocator) -> (plug.Value, string) {
	_ = ctx; _ = args; _ = alloc
	n := cast(^i64)user
	return n^, ""
}

@(test)
test_namespace_require_reload_all_and_atomic_failure :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	files := []Script_File{
		{name = "lib/math.luau", source = `return { add = function(a, b) return a + b end }`},
		{name = "views/main.luau", source = `
local math = require("../lib/math")
return { compute = function(x) return math.add(x, 2) end }
`},
	}
	ns, merr := mount_namespace(&rt, {
		name    = "mods/test",
		scripts = files,
		sandbox = Sandbox{mode = .Custom, globals = {.Require}, require = Require_Rules{same_namespace = true}},
	})
	testing.expect_value(t, merr.kind, Error_Kind.None)
	testing.expect(t, ns != 0)

	val, cerr := call_export(&rt, ns, "views/main.luau", "compute", {i64(5)}, context.temp_allocator)
	testing.expect_value(t, cerr.kind, Error_Kind.None)
	iv, iok := plug.value_as_i64(val)
	testing.expect(t, iok)
	testing.expect_value(t, iv, i64(7))

	new_files := []Script_File{
		{name = "lib/math.luau", source = `return { add = function(a, b) return a + b + 10 end }`},
		{name = "views/main.luau", source = `
local math = require("../lib/math")
return { compute = function(x) return math.add(x, 2) end }
`},
	}
	testing.expect_value(t, reload_namespace(&rt, ns, new_files, false).kind, Error_Kind.None)
	val2, cerr2 := call_export(&rt, ns, "views/main.luau", "compute", {i64(5)}, context.temp_allocator)
	testing.expect_value(t, cerr2.kind, Error_Kind.None)
	iv2, _ := plug.value_as_i64(val2)
	testing.expect_value(t, iv2, i64(17))

	bad_files := []Script_File{
		{name = "lib/math.luau", source = `return { add = function(a, b) return a + b + 100 end }`},
		{name = "views/main.luau", source = `error("broken")`},
	}
	testing.expect(t, reload_namespace(&rt, ns, bad_files, false).kind != Error_Kind.None)
	val3, cerr3 := call_export(&rt, ns, "views/main.luau", "compute", {i64(5)}, context.temp_allocator)
	testing.expect_value(t, cerr3.kind, Error_Kind.None)
	iv3, _ := plug.value_as_i64(val3)
	testing.expect_value(t, iv3, i64(17))
}

@(test)
test_sandbox_globals_custom_procs_and_require_scope :: proc(t: ^testing.T) {
	rt: Runtime
	plug_reg: plug.Registry
	plug.registry_init(&plug_reg)
	defer plug.registry_destroy(&plug_reg)
	testing.expect(t, init(&rt, {plugins = &plug_reg}))
	defer destroy(&rt)
	allowed_val := i64(7)
	secret_val := i64(99)
	register_proc(&rt, "allowed", push_test_i64, &allowed_val)
	register_proc(&rt, "secret", push_test_i64, &secret_val)

	files := []Script_File{
		{name = "lib/helper.luau", source = `return { val = 41 }`},
		{name = "views/view.luau", source = `
local helper = require("../lib/helper")
return {
	globals_ok = function()
		return plugin == nil and http == nil and task == nil and json == nil
			and ui ~= nil and wdg == nil and _G.plugin == nil and _G.ui ~= nil
			and helper.val == 41
	end,
	call_allowed = function() return chiib.call("allowed") end,
	call_secret = function() return chiib.call("secret") end,
}
`},
	}
	sb := Sandbox{
		mode = .Custom,
		globals = {.Ui, .Widgets, .Require, .Chiib_Call},
		custom_procs = {"allowed"},
		require = Require_Rules{same_namespace = true},
	}
	ns, merr := mount_namespace(&rt, {name = "mods/sandbox", scripts = files, sandbox = sb})
	testing.expect_value(t, merr.kind, Error_Kind.None)

	gb, gerr := call_export(&rt, ns, "views/view.luau", "globals_ok", nil, context.temp_allocator)
	testing.expect_value(t, gerr.kind, Error_Kind.None)
	b, bok := plug.value_as_bool(gb)
	testing.expect(t, bok && b, "sandbox globals filtered and local require works")

	av, aerr := call_export(&rt, ns, "views/view.luau", "call_allowed", nil, context.temp_allocator)
	testing.expect_value(t, aerr.kind, Error_Kind.None)
	aiv, _ := plug.value_as_i64(av)
	testing.expect_value(t, aiv, i64(7))

	_, serr := call_export(&rt, ns, "views/view.luau", "call_secret", nil, context.temp_allocator)
	testing.expect(t, serr.kind != Error_Kind.None)
	testing.expect(t, strings.contains(serr.message, "denied"), "disallowed custom proc is denied")

	_, eerr := mount_namespace(&rt, {
		name = "mods/other",
		scripts = {{name = "lib.luau", source = `return { x = 1 }`}},
		sandbox = Sandbox{mode = .Custom, globals = {.Require}},
	})
	testing.expect_value(t, eerr.kind, Error_Kind.None)
	deny_files := []Script_File{
		{name = "deny.luau", source = `
return { x = function()
	local m = require("@mods/other:lib")
	return m.x
end }
`},
	}
	deny_ns, derr := mount_namespace(&rt, {
		name = "mods/deny",
		scripts = deny_files,
		sandbox = Sandbox{mode = .Custom, globals = {.Require}, require = Require_Rules{same_namespace = true}},
	})
	testing.expect_value(t, derr.kind, Error_Kind.None)
	_, dcerr := call_export(&rt, deny_ns, "deny.luau", "x", nil, context.temp_allocator)
	testing.expect(t, dcerr.kind != Error_Kind.None)
	testing.expect(t, strings.contains(dcerr.message, "denied"))
}

@(test)
test_namespace_script_loader_and_external_require :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	Loaded :: struct {
		rt:     ^Runtime,
		called: int,
	}
	st: Loaded
	st.rt = &rt
	set_script_loader(&rt, proc(rt: ^Runtime, namespace: string, user: rawptr) -> bool {
		l := cast(^Loaded)user
		if namespace != "mods/lazy" { return false }
		l.called += 1
		_, err := mount_namespace(rt, {
			name    = "mods/lazy",
			scripts = {{name = "view.luau", source = `return { ping = function() return 123 end }`}},
			sandbox = Sandbox{mode = .Custom, globals = {.Require}},
		})
		return err.kind == Error_Kind.None
	}, &st)

	files := []Script_File{
		{name = "use.luau", source = `
local lazy = require("@mods/lazy:view")
return { ping = function() return lazy.ping() end }
`},
	}
	sb := Sandbox{
		mode = .Custom,
		globals = {.Require},
		require = Require_Rules{allow_namespaces = {"mods/lazy"}},
	}
	ns, merr := mount_namespace(&rt, {name = "mods/app", scripts = files, sandbox = sb})
	testing.expect_value(t, merr.kind, Error_Kind.None)
	v, cerr := call_export(&rt, ns, "use.luau", "ping", nil, context.temp_allocator)
	testing.expect_value(t, cerr.kind, Error_Kind.None)
	iv, _ := plug.value_as_i64(v)
	testing.expect_value(t, iv, i64(123))
	testing.expect_value(t, st.called, 1)
}

@(private = "file")
read_state_count :: proc(rt: ^Runtime, m: ^Module_Slot) -> i64 {
	L := rt.L
	getref(L, m.state_ref)
	getfield(L, -1, "count")
	n := i64(tonumber(L, -1))
	lua_pop(L, 2)
	return n
}

@(test)
test_entry_namespace_reload_all_preserves_state :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)
	files := []Script_File{
		{name = "views/counter.luau", source = `return { next = function(n) return n + 1 end }`},
		{name = "app.luau", source = `
local counter = require("./views/counter")
return {
	init = function() return { count = 0 } end,
	frame = function(state)
		state.count = counter.next(state.count)
		ui.label("count=" .. tostring(state.count), { key = ui.key("lbl") })
	end,
}
`},
	}
	ns_id, merr := mount_namespace(&rt, {
		name = "app2", entry = "app.luau", scripts = files, sandbox = app_sandbox(),
	})
	testing.expect_value(t, merr.kind, Error_Kind.None)
	entry_id, ok := namespace_entry_id(&rt, ns_id)
	testing.expect(t, ok)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	run_frame :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id, now: i64) -> Error {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		err := render(rt, ctx, id)
		_ = ui.end_frame(ctx)
		return err
	}
	testing.expect_value(t, run_frame(&rt, &ctx, entry_id, 0).kind, Error_Kind.None)
	m := find_module(&rt, entry_id)
	testing.expect(t, m != nil)
	testing.expect_value(t, read_state_count(&rt, m), i64(1))

	new_files := []Script_File{
		{name = "views/counter.luau", source = `return { next = function(n) return n + 10 end }`},
		files[1],
	}
	testing.expect_value(t, reload_namespace(&rt, ns_id, new_files, false).kind, Error_Kind.None)
	testing.expect_value(t, run_frame(&rt, &ctx, entry_id, 16).kind, Error_Kind.None)
	testing.expect_value(t, read_state_count(&rt, m), i64(11))
}

@(test)
test_call_export_with_ctx_and_scope_unwind :: proc(t: ^testing.T) {
	rt: Runtime
	testing.expect(t, init(&rt))
	defer destroy(&rt)

	files := []Script_File{
		{name = "view.luau", source = `
return {
	draw = function(title)
		ui.label(title, { key = ui.key("agent_lbl") })
		ui.box({ key = ui.key("agent_btn"), width = ui.fixed(60), height = ui.fixed(28) })
	end,
	leak = function()
		ui.open_column({ width = ui.fill(), height = ui.fill() })
		error("boom after open_column")
	end,
}
`},
	}
	sb := Sandbox{mode = .Custom, globals = {.Ui, .Widgets, .Require}}
	ns, merr := mount_namespace(&rt, {name = "mods/view", scripts = files, sandbox = sb})
	testing.expect_value(t, merr.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	_, derr := call_export_with_ctx(&rt, &ctx, ns, "view.luau", "draw", []plug.Value{"Hello"}, context.temp_allocator)
	testing.expect_value(t, derr.kind, Error_Kind.None)
	_, lbl_ok, _ := ui.keymap_lookup(&ctx, ui.key_from(ui.key_from(0, "host"), "agent_lbl"))
	testing.expect(t, lbl_ok, "sandboxed view export declared UI inside host frame")
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	// A view export that leaks an open UI scope must be unwound on error.
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	_, lerr := call_export_with_ctx(&rt, &ctx, ns, "view.luau", "leak", nil, context.temp_allocator)
	testing.expect(t, lerr.kind != Error_Kind.None)
	testing.expect_value(t, len(ctx.open), 1) // only the host's outer column remains
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	// A no-UI sandbox cannot declare UI even with a frame context.
	no_ui_ns, nmerr := mount_namespace(&rt, {
		name = "mods/no_ui",
		scripts = files,
		sandbox = Sandbox{mode = .Custom, globals = {}},
	})
	testing.expect_value(t, nmerr.kind, Error_Kind.None)
	ui.begin_frame(&ctx, {400, 300}, 1, 32)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	_, nerr := call_export_with_ctx(&rt, &ctx, no_ui_ns, "view.luau", "draw", []plug.Value{"Hello"}, context.temp_allocator)
	testing.expect(t, nerr.kind != Error_Kind.None)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
}

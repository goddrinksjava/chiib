package luau

// Generic dynamic binding adapter: mounts every module in the app-scoped
// `chiib:bindings.Registry` as a global table of `plugin.Value`-speaking
// procedures, so third-party Odin packages register a binding once and Luau
// (and future JS/TS runtimes sharing the registry) can call it automatically.

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import plug "chiib:plugin"

@(private = "file")
l_registry_proc :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	entry := cast(^bind.Proc)(touserdata(L, upvalueindex(1)))
	if rt == nil || entry == nil || entry.handler == nil {
		lua_raise(L, "binding procedure unavailable")
	}
	nargs := int(gettop(L))
	args := make([]plug.Value, max(nargs, 0), context.temp_allocator)
	for i in 0 ..< nargs {
		args[i] = to_plugin_value(L, c.int(i + 1), context.temp_allocator)
	}
	call := bind.Call{
		ctx        = rt.active_ctx,
		state      = &rt.states,
		cache      = &rt.states.reflect,
		allocator  = context.temp_allocator,
		registry   = rt.bindings,
		module     = entry.module,
		proc_entry = entry,
		args       = args,
		user       = entry.user != nil ? entry.user : (entry.module != nil ? entry.module.user : nil),
		loc        = lua_caller_location(L, rt),
	}
	results, err := entry.handler(&call, args, entry.call_user)
	if len(err.message) > 0 {
		lua_raise(L, err.message)
	}
	for r in results {
		push_plugin_value(L, r)
	}
	return c.int(len(results))
}


@(private = "file")
l_registry_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	scope := cast(^bind.Scope_Proc)(touserdata(L, upvalueindex(1)))
	if rt == nil || scope == nil || scope.open_handler == nil || scope.close_handler == nil {
		lua_raise(L, "scope procedure unavailable")
	}
	nargs := int(gettop(L))
	body_idx: c.int = 0
	if nargs >= 1 && type(L, c.int(nargs)) == LUA_TFUNCTION {
		body_idx = c.int(nargs)
		nargs -= 1
	}
	args := make([]plug.Value, max(nargs, 0), context.temp_allocator)
	for i in 0 ..< nargs {
		args[i] = to_plugin_value(L, c.int(i + 1), context.temp_allocator)
	}
	call := bind.Call{
		ctx        = rt.active_ctx,
		state      = &rt.states,
		cache      = &rt.states.reflect,
		allocator  = context.temp_allocator,
		registry   = rt.bindings,
		module     = scope.module,
		args       = args,
		user       = scope.user,
		loc        = lua_caller_location(L, rt),
	}
	open_res, err := scope.open_handler(&call, args, scope.open_holder)
	if len(err.message) > 0 { lua_raise(L, err.message) }

	run_body := true
	if scope.mode == .Deferred_In_Out && len(open_res) > 0 {
		if b, ok := open_res[0].(bool); ok && !b { run_body = false }
	}
	body_err := ""
	if run_body && body_idx != 0 {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		if st != LUA_OK {
			body_err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
		}
	}
	close_args := args
	if scope.mode == .Deferred_In_Out && len(open_res) > 0 {
		close_args = make([]plug.Value, len(args) + len(open_res), context.temp_allocator)
		copy(close_args, args)
		for r, i in open_res { close_args[len(args) + i] = r }
	}
	call.args = close_args
	call.loc = lua_caller_location(L, rt) // re-capture in case callback yielded/changed stacks
	_, cerr := scope.close_handler(&call, close_args, scope.close_holder)
	if body_err != "" { lua_raise(L, body_err) }
	if len(cerr.message) > 0 { lua_raise(L, cerr.message) }
	return 0
}

@(private)
mount_binding_module_into_table :: proc(L: ^Lua_State, mod: ^bind.Module) {
	if L == nil || mod == nil { return }
	for val in mod.values {
		cname := strings.clone_to_cstring(val.name, context.temp_allocator)
		push_plugin_value(L, val.value)
		setfield(L, -2, cname)
	}
	for p in mod.procs {
		cname := strings.clone_to_cstring(p.name, context.temp_allocator)
		pushlightuserdata(L, rawptr(p))
		pushcclosure(L, l_registry_proc, cname, 1)
		setfield(L, -2, cname)
	}
	for sc in mod.scopes {
		cname := strings.clone_to_cstring(sc.name, context.temp_allocator)
		pushlightuserdata(L, rawptr(sc))
		pushcclosure(L, l_registry_scope, cname, 1)
		setfield(L, -2, cname)
	}
}

@(private)
register_binding_modules :: proc(rt: ^Runtime) {
	if rt == nil || rt.L == nil || rt.bindings == nil { return }
	L := rt.L
	for mod in rt.bindings.modules {
		if mod == nil { continue }
		createtable(L, 0, c.int(len(mod.procs) + len(mod.values)))
		mount_binding_module_into_table(L, mod)
		setreadonly(L, -1, 1)
		mname := strings.clone_to_cstring(mod.name, context.temp_allocator)
		setglobal(L, mname)
	}
}

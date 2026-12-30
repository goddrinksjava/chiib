package luau

import "core:c"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
plugin_err_kind_name :: proc(k: plug.Error_Kind) -> string {
	switch k {
	case .None:                 return "none"
	case .Unknown_Channel:      return "unknown_channel"
	case .Unknown_Method:       return "unknown_method"
	case .Policy_Denied:        return "policy_denied"
	case .Permission_Denied:    return "permission_denied"
	case .Unsupported_Platform: return "unsupported_platform"
	case .Invalid_Args:         return "invalid_args"
	case .Failed:               return "failed"
	}
	return "failed"
}

@(private = "file")
l_plugin_has :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil || rt.plugins == nil {
		pushboolean(L, 0)
		return 1
	}
	channel := lua_to_str(L, 1)
	if gettop(L) >= 2 && type(L, 2) == LUA_TSTRING {
		method := lua_to_str(L, 2)
		pushboolean(L, plug.has_method(rt.plugins, channel, method) ? 1 : 0)
		return 1
	}
	pushboolean(L, plug.has_channel(rt.plugins, channel) ? 1 : 0)
	return 1
}

@(private = "file")
l_plugin_call :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil || rt.plugins == nil {
		pushnil(L)
		lua_push_str(L, "no plugin registry attached")
		lua_push_str(L, "failed")
		return 3
	}
	channel := lua_to_str(L, 1)
	method := lua_to_str(L, 2)
	args: plug.Value = nil
	if gettop(L) >= 3 && type(L, 3) != LUA_TNIL {
		args = to_plugin_value(L, 3, context.temp_allocator)
	}
	pol: ^plug.Policy = nil
	if rt.active_mod != nil {
		pol = &rt.active_mod.policy
	}
	res, err := plug.call(rt.plugins, pol, channel, method, args, context.temp_allocator)
	if err.kind != .None {
		pushnil(L)
		lua_push_str(L, err.message)
		lua_push_str(L, plugin_err_kind_name(err.kind))
		return 3
	}
	push_plugin_value(L, res)
	pushnil(L)
	pushnil(L)
	return 3
}

@(private = "file")
l_json_encode :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	v := to_plugin_value(L, 1, context.temp_allocator)
	js, ok := plug.value_to_json(v, context.temp_allocator)
	if !ok {
		pushnil(L)
		lua_push_str(L, "json encode failed")
		return 2
	}
	lua_push_str(L, js)
	return 1
}

@(private = "file")
l_json_decode :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	s := lua_to_str(L, 1)
	v, ok := plug.value_from_json(transmute([]u8)s, context.temp_allocator)
	if !ok {
		pushnil(L)
		lua_push_str(L, "json decode failed")
		return 2
	}
	push_plugin_value(L, v)
	return 1
}

@(private = "file")
l_task_delay :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	if rt.active_mod == nil { return 0 }
	delay_ms := i64(tonumber(L, 1))
	if delay_ms < 0 { delay_ms = 0 }
	if type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "task.delay(ms, fn) expects a function as argument 2")
	}
	max_t := rt.active_mod.policy.max_timers > 0 ? rt.active_mod.policy.max_timers : 64
	active_cnt := 0
	for t in rt.timers { if t.module_id == rt.active_mod.id { active_cnt += 1 } }
	if active_cnt >= max_t {
		lua_raise(L, "task.delay timer cap exceeded")
	}
	fn_ref := ref(L, 2)
	fire_at := ctx.now_ms + delay_ms
	append(&rt.timers, Timer_Entry{
		module_id  = rt.active_mod.id,
		fire_at_ms = fire_at,
		fn_ref     = fn_ref,
	})
	ui.wake(ctx, fire_at)
	return 0
}

@(private = "file")
l_chiib_log :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil || rt.on_log == nil { return 0 }
	msg := lua_to_str(L, 1)
	mod_name := rt.active_mod != nil ? rt.active_mod.name : "luau"
	rt.on_log(mod_name, msg, rt.log_user)
	return 0
}

@(private = "file")
l_chiib_call :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil { lua_raise(L, "chiib runtime unavailable") }
	name := lua_to_str(L, 1)
	if !module_allows_custom_proc(rt, name) {
		lua_raise(L, "custom proc denied by sandbox")
	}
	entry, ok := rt.custom_procs[name]
	if !ok || entry.handler == nil {
		lua_raise(L, strings.concatenate({"unknown registered proc: ", name}, context.temp_allocator))
	}
	nargs := int(gettop(L)) - 1
	args := make([]plug.Value, max(nargs, 0), context.temp_allocator)
	for i in 0 ..< nargs {
		args[i] = to_plugin_value(L, c.int(i + 2), context.temp_allocator)
	}
	res, err_msg := entry.handler(rt.active_ctx, args, entry.user, context.temp_allocator)
	if len(err_msg) > 0 {
		lua_raise(L, err_msg)
	}
	push_plugin_value(L, res)
	return 1
}

@(private)
register_capability_bindings :: proc(rt: ^Runtime) {
	L := rt.L

	createtable(L, 0, 2)
	register_fn(L, "call", l_plugin_call)
	register_fn(L, "has", l_plugin_has)
	setglobal(L, "plugin")

	createtable(L, 0, 2)
	register_fn(L, "encode", l_json_encode)
	register_fn(L, "decode", l_json_decode)
	setglobal(L, "json")

	createtable(L, 0, 2)
	register_fn(L, "delay", l_task_delay)
	setglobal(L, "task")
	_ = eval_builtin_chunk(rt, "=chiib_task", `
function task.spawn(fn, ...)
	local co = coroutine.create(fn)
	local ok, err = coroutine.resume(co, ...)
	if not ok then
		error(err, 0)
	end
	return co
end
`)

	createtable(L, 0, 5)
	register_fn(L, "log", l_chiib_log)
	register_fn(L, "call", l_chiib_call)
	lua_push_str(L, plug.platform_name())
	setfield(L, -2, "platform")
	setglobal(L, "chiib")
}

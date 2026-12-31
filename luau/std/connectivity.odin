package luau_std

// Luau bindings for live network connectivity (`chiib:capabilities`).
// Lazily starts the underlying OS connectivity watcher only while at least
// one Luau subscriber is active, and automatically unsubscribes on module
// reload/unload or runtime teardown.

import "core:c"
import cap "chiib:capabilities"
import luau "chiib:luau"
import ui "chiib:ui"

@(private = "file")
Net_Lua_Sub :: struct {
	id:         u64,
	module_id:  luau.Module_Id,
	generation: u32,
	fn_ref:     c.int,
}

@(private = "file")
Net_State :: struct {
	host:       ^cap.Host,
	rt:         ^luau.Runtime,
	host_sub:   cap.Connectivity_Sub,
	next_id:    u64,
	subs:       [dynamic]Net_Lua_Sub,
	pending:    bool,
	last_state: cap.Connectivity_State,
}

@(private = "file")
push_connectivity_state :: proc(L: ^luau.Lua_State, st: cap.Connectivity_State) {
	luau.createtable(L, 0, 4)
	luau.push_string(L, cap.network_type_name(st.network))
	luau.setfield(L, -2, "network")
	luau.pushboolean(L, cap.connectivity_online(st) ? 1 : 0)
	luau.setfield(L, -2, "online")
	luau.pushboolean(L, st.metered ? 1 : 0)
	luau.setfield(L, -2, "metered")
	luau.pushboolean(L, st.validated ? 1 : 0)
	luau.setfield(L, -2, "validated")
}

@(private = "file")
on_host_connectivity :: proc(st: cap.Connectivity_State, user: rawptr) {
	ns := cast(^Net_State)user
	if ns == nil { return }
	ns.last_state = st
	ns.pending = true
}

@(private = "file")
l_net_status :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	ns := cast(^Net_State)luau.touserdata(L, luau.upvalueindex(1))
	st := ns != nil ? cap.connectivity(ns.host) : cap.Connectivity_State{}
	push_connectivity_state(L, st)
	return 1
}

@(private = "file")
l_net_subscribe :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	ns := cast(^Net_State)luau.touserdata(L, luau.upvalueindex(1))
	if ns == nil || ns.host == nil || luau.type(L, 1) != luau.LUA_TFUNCTION {
		luau.pushinteger(L, 0)
		return 1
	}
	rt := luau.runtime_from_lua(L)
	mod_id, gen, _, ok := luau.active_module_info(rt)
	if !ok {
		luau.pushinteger(L, 0)
		return 1
	}

	ref := luau.ref(L, 1)
	id := ns.next_id
	if id == 0 { id = 1 }
	ns.next_id = id + 1
	append(&ns.subs, Net_Lua_Sub{
		id         = id,
		module_id  = mod_id,
		generation = gen,
		fn_ref     = ref,
	})
	if ns.host_sub == 0 {
		ns.host_sub = cap.connectivity_subscribe(ns.host, on_host_connectivity, ns)
	}
	luau.pushnumber(L, f64(id))
	return 1
}

@(private = "file")
l_net_unsubscribe :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	ns := cast(^Net_State)luau.touserdata(L, luau.upvalueindex(1))
	if ns == nil || luau.type(L, 1) != luau.LUA_TNUMBER { return 0 }
	target := u64(luau.tonumber(L, 1))
	for s, i in ns.subs {
		if s.id == target {
			if s.fn_ref != luau.LUA_NOREF { luau.unref(L, s.fn_ref) }
			ordered_remove(&ns.subs, i)
			break
		}
	}
	if len(ns.subs) == 0 && ns.host_sub != 0 && ns.host != nil {
		cap.connectivity_unsubscribe(ns.host, ns.host_sub)
		ns.host_sub = 0
	}
	return 0
}

@(private = "file")
drain_net :: proc(
	rt: ^luau.Runtime,
	ctx: ^ui.Context,
	mod_id: luau.Module_Id,
	generation: u32,
	budget: u32,
	user: rawptr,
) -> (ok: bool, kind: luau.Error_Kind, msg: string) {
	_ = ctx
	ns := cast(^Net_State)user
	if ns == nil || ns.host == nil { return true, .None, "" }

	// Prune stale subscriptions from reloaded modules.
	for i := 0; i < len(ns.subs); {
		s := ns.subs[i]
		if s.module_id == mod_id && s.generation != generation {
			if rt.L != nil && s.fn_ref != luau.LUA_NOREF {
				luau.unref(rt.L, s.fn_ref)
			}
			ordered_remove(&ns.subs, i)
		} else {
			i += 1
		}
	}
	if len(ns.subs) == 0 && ns.host_sub != 0 {
		cap.connectivity_unsubscribe(ns.host, ns.host_sub)
		ns.host_sub = 0
		ns.pending = false
		return true, .None, ""
	}

	cap.connectivity_poll(ns.host)
	if !ns.pending { return true, .None, "" }
	ns.pending = false
	st := ns.last_state

	L := rt.L
	// Snapshot matching refs to allow callbacks to unsubscribe safely.
	refs := make([dynamic]c.int, 0, len(ns.subs), context.temp_allocator)
	for s in ns.subs {
		if s.module_id == mod_id && s.generation == generation && s.fn_ref != luau.LUA_NOREF {
			append(&refs, s.fn_ref)
		}
	}
	for ref in refs {
		luau.getref(L, ref)
		push_connectivity_state(L, st)
		luau.reset_flags(L)
		luau.set_deadline_us(L, budget)
		pcall_st := luau.pcall(L, 1, 0)
		luau.clear_deadline(L)
		if pcall_st != luau.LUA_OK {
			ek, em := luau.classify_pcall_error(L, pcall_st)
			return false, ek, em
		}
	}
	return true, .None, ""
}

@(private = "file")
destroy_net :: proc(rt: ^luau.Runtime, user: rawptr) {
	ns := cast(^Net_State)user
	if ns == nil { return }
	if ns.host_sub != 0 && ns.host != nil {
		cap.connectivity_unsubscribe(ns.host, ns.host_sub)
		ns.host_sub = 0
	}
	for s in ns.subs {
		if rt.L != nil && s.fn_ref != luau.LUA_NOREF {
			luau.unref(rt.L, s.fn_ref)
		}
	}
	delete(ns.subs)
	free(ns, rt.allocator)
}

@(private = "package")
install_net :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	ns := new(Net_State, rt.allocator)
	ns.host = cast(^cap.Host)user
	ns.rt = rt
	ns.next_id = 1
	ns.subs = make([dynamic]Net_Lua_Sub, 0, 4, rt.allocator)

	luau.createtable(L, 0, 3)
	luau.pushlightuserdata(L, ns)
	luau.pushcclosure(L, l_net_status, "status", 1)
	luau.setfield(L, -2, "status")

	luau.pushlightuserdata(L, ns)
	luau.pushcclosure(L, l_net_subscribe, "subscribe", 1)
	luau.setfield(L, -2, "subscribe")

	luau.pushlightuserdata(L, ns)
	luau.pushcclosure(L, l_net_unsubscribe, "unsubscribe", 1)
	luau.setfield(L, -2, "unsubscribe")

	luau.setglobal(L, "net")
	luau.add_drain_hook(rt, {drain = drain_net, user = ns})
	luau.add_destroy_hook(rt, {destroy = destroy_net, user = ns})
}

// net returns a Module_Installer that mounts the `net` global table
// (`status`, `subscribe`, `unsubscribe`) backed by `host`. Lazily starts the
// OS connectivity watcher only while at least one Luau subscriber is active.
net :: proc(host: ^cap.Host = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_net,
		user    = host,
	}
}

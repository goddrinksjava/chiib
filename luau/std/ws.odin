package luau_std

// Non-blocking WebSocket bindings (`ws.*`) for `chiib:luau`.
//
// Each `ws.connect(url, opts)` runs TCP/TLS/RFC-6455 handshake and frame
// reads on a dedicated background reader thread (matching OkHttp's WebSocket
// model), pushes events onto a mutex-guarded queue, wakes the UI via
// `client.on_wake` (or 16ms `ui.wake` fallback), and delivers `on_open`,
// `on_message`, `on_close`, and `on_error` callbacks on the UI thread via
// `luau.Drain_Hook` right before `frame(state)`.

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import http_pkg "chiib:http"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
Ws_Event_Kind :: enum u8 {
	Open,
	Message,
	Close,
	Error,
}

@(private = "file")
Ws_Event :: struct {
	conn_id:    u64,
	module_id:  luau.Module_Id,
	generation: u32,
	kind:       Ws_Event_Kind,
	is_binary:  bool,
	data:       string,
}

@(private = "file")
Ws_Conn :: struct {
	id:             u64,
	state:          ^Ws_State,
	rt:             ^luau.Runtime,
	module_id:      luau.Module_Id,
	generation:     u32,
	url:            string,
	headers:        []http_pkg.Header,
	on_open_ref:    c.int,
	on_message_ref: c.int,
	on_close_ref:   c.int,
	on_error_ref:   c.int,

	send_mu:        sync.Mutex,
	ws:             http_pkg.Websocket,
	open:           bool, // atomic
	closing:        bool, // atomic
	thr:            ^thread.Thread,
	refs_released:  bool,
}

@(private = "file")
Ws_State :: struct {
	client:  ^http_pkg.Client,
	mu:      sync.Mutex,
	next_id: u64,
	conns:   map[u64]^Ws_Conn,
	events:  [dynamic]Ws_Event,
}

@(private = "file")
ws_push_event :: proc(st: ^Ws_State, ev: Ws_Event) {
	sync.mutex_lock(&st.mu)
	append(&st.events, ev)
	sync.mutex_unlock(&st.mu)
	if st.client != nil && st.client.on_wake != nil {
		st.client.on_wake(st.client.wake_user)
	}
}

@(private = "file")
ws_reader_thread :: proc(t: ^thread.Thread) {
	conn := cast(^Ws_Conn)t.data
	st := conn.state
	alloc := conn.rt.allocator
	if st.client != nil && st.client.allocator.procedure != nil {
		context.allocator = st.client.allocator
	} else if alloc.procedure != nil {
		context.allocator = alloc
	}

	ws_val, derr := http_pkg.ws_dial(st.client, conn.url, conn.headers, 50, alloc)
	if derr != .None {
		if !sync.atomic_load(&conn.closing) {
			ws_push_event(st, Ws_Event{
				conn_id    = conn.id,
				module_id  = conn.module_id,
				generation = conn.generation,
				kind       = .Error,
				data       = fmt.aprintf("%v", derr, allocator = alloc),
			})
		}
		free_all(context.temp_allocator)
		return
	}

	sync.mutex_lock(&conn.send_mu)
	conn.ws = ws_val
	sync.atomic_store(&conn.open, true)
	was_closing := sync.atomic_load(&conn.closing)
	sync.mutex_unlock(&conn.send_mu)
	if was_closing {
		sync.mutex_lock(&conn.send_mu)
		sync.atomic_store(&conn.open, false)
		http_pkg.ws_close(&conn.ws)
		sync.mutex_unlock(&conn.send_mu)
		free_all(context.temp_allocator)
		return
	}

	ws_push_event(st, Ws_Event{
		conn_id    = conn.id,
		module_id  = conn.module_id,
		generation = conn.generation,
		kind       = .Open,
	})

	for !sync.atomic_load(&conn.closing) {
		msg, rerr := http_pkg.ws_recv(&conn.ws, alloc)
		if rerr == .Timeout {
			http_pkg.ws_message_destroy(&msg)
			free_all(context.temp_allocator)
			continue
		}
		if rerr != .None {
			http_pkg.ws_message_destroy(&msg)
			sync.atomic_store(&conn.open, false)
			if sync.atomic_load(&conn.closing) || rerr == .Closed {
				ws_push_event(st, Ws_Event{
					conn_id    = conn.id,
					module_id  = conn.module_id,
					generation = conn.generation,
					kind       = .Close,
				})
			} else {
				ws_push_event(st, Ws_Event{
					conn_id    = conn.id,
					module_id  = conn.module_id,
					generation = conn.generation,
					kind       = .Error,
					data       = fmt.aprintf("%v", rerr, allocator = alloc),
				})
			}
			break
		}
		payload := len(msg.data) > 0 ? strings.clone(string(msg.data), alloc) : ""
		is_bin := msg.opcode == .Binary
		http_pkg.ws_message_destroy(&msg)
		ws_push_event(st, Ws_Event{
			conn_id    = conn.id,
			module_id  = conn.module_id,
			generation = conn.generation,
			kind       = .Message,
			is_binary  = is_bin,
			data       = payload,
		})
		free_all(context.temp_allocator)
	}

	sync.mutex_lock(&conn.send_mu)
	sync.atomic_store(&conn.open, false)
	http_pkg.ws_close(&conn.ws)
	sync.mutex_unlock(&conn.send_mu)
	free_all(context.temp_allocator)
}

@(private = "file")
unref_conn_callbacks :: proc(L: ^luau.Lua_State, conn: ^Ws_Conn) {
	if conn == nil || conn.refs_released || L == nil { return }
	conn.refs_released = true
	if conn.on_open_ref != luau.LUA_NOREF { luau.unref(L, conn.on_open_ref); conn.on_open_ref = luau.LUA_NOREF }
	if conn.on_message_ref != luau.LUA_NOREF { luau.unref(L, conn.on_message_ref); conn.on_message_ref = luau.LUA_NOREF }
	if conn.on_close_ref != luau.LUA_NOREF { luau.unref(L, conn.on_close_ref); conn.on_close_ref = luau.LUA_NOREF }
	if conn.on_error_ref != luau.LUA_NOREF { luau.unref(L, conn.on_error_ref); conn.on_error_ref = luau.LUA_NOREF }
}

@(private = "file")
l_ws_connect :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Ws_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod {
		luau.pushnil(L)
		luau.push_string(L, "ws.connect requires an active module")
		return 2
	}
	if st == nil || st.client == nil {
		luau.pushnil(L)
		luau.push_string(L, "no http client configured on luau runtime")
		return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushnil(L)
		luau.push_string(L, "ws.connect(url, opts) expects a string url")
		return 2
	}
	url := luau.stack_string(L, 1)
	pu, perr := http_pkg.url_parse(url)
	if perr != .None {
		luau.pushnil(L)
		luau.push_string(L, "ws.connect: invalid url")
		return 2
	}
	if !plug.policy_allows_host(policy, pu.host) {
		luau.pushnil(L)
		luau.push_string(L, "ws host denied by policy")
		return 2
	}

	alloc := rt.allocator
	on_open_ref := luau.LUA_NOREF
	on_msg_ref := luau.LUA_NOREF
	on_close_ref := luau.LUA_NOREF
	on_err_ref := luau.LUA_NOREF
	hdrs := make([dynamic]http_pkg.Header, 0, 4, alloc)

	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TTABLE {
		if luau.getfield(L, 2, "on_open") == luau.LUA_TFUNCTION { on_open_ref = luau.ref(L, -1) }
		luau.pop(L, 1)
		if luau.getfield(L, 2, "on_message") == luau.LUA_TFUNCTION { on_msg_ref = luau.ref(L, -1) }
		luau.pop(L, 1)
		if luau.getfield(L, 2, "on_close") == luau.LUA_TFUNCTION { on_close_ref = luau.ref(L, -1) }
		luau.pop(L, 1)
		if luau.getfield(L, 2, "on_error") == luau.LUA_TFUNCTION { on_err_ref = luau.ref(L, -1) }
		luau.pop(L, 1)
		if luau.getfield(L, 2, "headers") == luau.LUA_TTABLE {
			tbl_idx := luau.gettop(L)
			luau.pushnil(L)
			for luau.next(L, tbl_idx) != 0 {
				if luau.type(L, -2) == luau.LUA_TSTRING && luau.type(L, -1) == luau.LUA_TSTRING {
					append(&hdrs, http_pkg.Header{
						name  = strings.clone(luau.stack_string(L, -2), alloc),
						value = strings.clone(luau.stack_string(L, -1), alloc),
					})
				}
				luau.pop(L, 1)
			}
		}
		luau.pop(L, 1)
	}

	conn := new(Ws_Conn, alloc)
	conn^ = Ws_Conn{
		state          = st,
		rt             = rt,
		module_id      = mod_id,
		generation     = mod_gen,
		url            = strings.clone(url, alloc),
		headers        = hdrs[:],
		on_open_ref    = on_open_ref,
		on_message_ref = on_msg_ref,
		on_close_ref   = on_close_ref,
		on_error_ref   = on_err_ref,
	}

	sync.mutex_lock(&st.mu)
	st.next_id += 1
	conn.id = st.next_id
	st.conns[conn.id] = conn
	sync.mutex_unlock(&st.mu)

	conn.thr = thread.create(ws_reader_thread)
	conn.thr.data = conn
	thread.start(conn.thr)

	if rt.active_ctx != nil && st.client.on_wake == nil {
		ui.wake(rt.active_ctx, rt.active_ctx.now_ms + 16)
	}
	luau.pushinteger(L, i64(conn.id))
	luau.pushnil(L)
	return 2
}

@(private = "file")
ws_send_impl :: proc(L: ^luau.Lua_State, binary: bool) -> c.int {
	st := cast(^Ws_State)luau.touserdata(L, luau.upvalueindex(1))
	id := u64(luau.tointeger(L, 1))
	if st == nil || id == 0 {
		luau.pushboolean(L, 0)
		luau.push_string(L, "invalid websocket handle")
		return 2
	}
	sync.mutex_lock(&st.mu)
	conn, ok := st.conns[id]
	sync.mutex_unlock(&st.mu)
	if !ok || conn == nil {
		luau.pushboolean(L, 0)
		luau.push_string(L, "unknown websocket handle")
		return 2
	}
	data := luau.stack_string(L, 2)
	sync.mutex_lock(&conn.send_mu)
	defer sync.mutex_unlock(&conn.send_mu)
	if !sync.atomic_load(&conn.open) {
		luau.pushboolean(L, 0)
		luau.push_string(L, "websocket is not open")
		return 2
	}
	err: http_pkg.Error
	if binary {
		err = http_pkg.ws_send_binary(&conn.ws, transmute([]u8)data)
	} else {
		err = http_pkg.ws_send_text(&conn.ws, data)
	}
	if err != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, fmt.tprintf("%v", err))
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_ws_send :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	return ws_send_impl(L, false)
}

@(private = "file")
l_ws_send_binary :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	return ws_send_impl(L, true)
}

@(private = "file")
l_ws_close :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	st := cast(^Ws_State)luau.touserdata(L, luau.upvalueindex(1))
	id := u64(luau.tointeger(L, 1))
	if st == nil || id == 0 {
		luau.pushboolean(L, 0)
		return 1
	}
	sync.mutex_lock(&st.mu)
	conn, ok := st.conns[id]
	sync.mutex_unlock(&st.mu)
	if !ok || conn == nil {
		luau.pushboolean(L, 0)
		return 1
	}
	sync.atomic_store(&conn.closing, true)
	sync.atomic_store(&conn.open, false)
	luau.pushboolean(L, 1)
	return 1
}

@(private = "file")
l_ws_is_open :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	st := cast(^Ws_State)luau.touserdata(L, luau.upvalueindex(1))
	id := u64(luau.tointeger(L, 1))
	if st == nil || id == 0 {
		luau.pushboolean(L, 0)
		return 1
	}
	sync.mutex_lock(&st.mu)
	conn, ok := st.conns[id]
	sync.mutex_unlock(&st.mu)
	luau.pushboolean(L, (ok && conn != nil && sync.atomic_load(&conn.open)) ? 1 : 0)
	return 1
}

@(private = "file")
drain_ws :: proc(rt: ^luau.Runtime, ctx: ^ui.Context, mod_id: luau.Module_Id, generation: u32, budget: u32, user: rawptr) -> (ok: bool, kind: luau.Error_Kind, msg: string) {
	st := cast(^Ws_State)user
	if st == nil { return true, .None, "" }
	L := rt.L

	batch: [dynamic]Ws_Event
	defer delete(batch)
	has_live := false

	sync.mutex_lock(&st.mu)
	for i := len(st.events) - 1; i >= 0; i -= 1 {
		if st.events[i].module_id == mod_id {
			append(&batch, st.events[i])
			ordered_remove(&st.events, i)
		}
	}
	for _, conn in st.conns {
		if conn.module_id == mod_id && conn.generation == generation && !sync.atomic_load(&conn.closing) {
			has_live = true
			break
		}
	}
	sync.mutex_unlock(&st.mu)

	if has_live && ctx != nil && (st.client == nil || st.client.on_wake == nil) {
		ui.wake(ctx, ctx.now_ms + 16)
	}

	for i := len(batch) - 1; i >= 0; i -= 1 {
		ev := batch[i]
		defer delete(ev.data, rt.allocator)

		sync.mutex_lock(&st.mu)
		conn := st.conns[ev.conn_id]
		sync.mutex_unlock(&st.mu)
		if conn == nil { continue }

		if ev.generation != generation {
			sync.atomic_store(&conn.closing, true)
			unref_conn_callbacks(L, conn)
			continue
		}

		cb_ref := luau.LUA_NOREF
		nargs: c.int = 0
		switch ev.kind {
		case .Open:
			cb_ref = conn.on_open_ref
		case .Message:
			cb_ref = conn.on_message_ref
		case .Close:
			cb_ref = conn.on_close_ref
		case .Error:
			cb_ref = conn.on_error_ref
		}

		if cb_ref != luau.LUA_NOREF {
			luau.getref(L, cb_ref)
			switch ev.kind {
			case .Open:
				nargs = 0
			case .Message:
				luau.push_string(L, ev.data)
				luau.pushboolean(L, ev.is_binary ? 1 : 0)
				nargs = 2
			case .Close:
				nargs = 0
			case .Error:
				luau.push_string(L, ev.data)
				nargs = 1
			}
			luau.reset_flags(L)
			luau.set_deadline_us(L, budget)
			pcall_st := luau.pcall(L, nargs, 0)
			luau.clear_deadline(L)
			if pcall_st != luau.LUA_OK {
				ek, em := luau.classify_pcall_error(L, pcall_st)
				for j := i - 1; j >= 0; j -= 1 {
					delete(batch[j].data, rt.allocator)
				}
				return false, ek, em
			}
		}

		if ev.kind == .Close || ev.kind == .Error {
			unref_conn_callbacks(L, conn)
		}
	}
	return true, .None, ""
}

@(private = "file")
destroy_ws :: proc(rt: ^luau.Runtime, user: rawptr) {
	st := cast(^Ws_State)user
	if st == nil { return }
	alloc := rt.allocator

	sync.mutex_lock(&st.mu)
	conns := make([dynamic]^Ws_Conn, 0, len(st.conns), alloc)
	for _, conn in st.conns {
		sync.atomic_store(&conn.closing, true)
		append(&conns, conn)
	}
	clear(&st.conns)
	sync.mutex_unlock(&st.mu)

	for conn in conns {
		sync.atomic_store(&conn.closing, true)
		sync.atomic_store(&conn.open, false)
		if conn.thr != nil {
			thread.join(conn.thr)
			thread.destroy(conn.thr)
		}
		unref_conn_callbacks(rt.L, conn)
		delete(conn.url, alloc)
		for h in conn.headers {
			delete(h.name, alloc)
			delete(h.value, alloc)
		}
		delete(conn.headers, alloc)
		free(conn, alloc)
	}
	delete(conns)

	sync.mutex_lock(&st.mu)
	for ev in st.events {
		delete(ev.data, alloc)
	}
	delete(st.events)
	delete(st.conns)
	sync.mutex_unlock(&st.mu)
	free(st, alloc)
}

@(private = "package")
install_ws :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	st := new(Ws_State, rt.allocator)
	st.client = cast(^http_pkg.Client)user
	st.conns = make(map[u64]^Ws_Conn, 4, rt.allocator)
	st.events = make([dynamic]Ws_Event, 0, 8, rt.allocator)

	luau.createtable(L, 0, 5)

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_ws_connect, "connect", 1)
	luau.setfield(L, -2, "connect")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_ws_send, "send", 1)
	luau.setfield(L, -2, "send")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_ws_send_binary, "send_binary", 1)
	luau.setfield(L, -2, "send_binary")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_ws_close, "close", 1)
	luau.setfield(L, -2, "close")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_ws_is_open, "is_open", 1)
	luau.setfield(L, -2, "is_open")

	luau.setglobal(L, "ws")
	luau.add_drain_hook(rt, {drain = drain_ws, user = st})
	luau.add_destroy_hook(rt, {destroy = destroy_ws, user = st})
}

// ws returns a Module_Installer that mounts the non-blocking `ws` global table
// (`connect`, `send`, `send_binary`, `close`, `is_open`) backed by `client`.
ws :: proc(client: ^http_pkg.Client = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_ws,
		user    = client,
	}
}

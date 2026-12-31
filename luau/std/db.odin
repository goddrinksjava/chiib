package luau_std

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import db_pkg "chiib:db"
import luau "chiib:luau"
import ui "chiib:ui"

@(private = "file")
Db_Pending :: struct {
	job_id:     db_pkg.Job_Id,
	module_id:  luau.Module_Id,
	generation: u32,
	cb_ref:     c.int,
}

@(private = "file")
Db_State :: struct {
	worker:  ^db_pkg.Worker,
	pending: [dynamic]Db_Pending,
}

@(private = "file")
read_luau_params :: proc(L: ^luau.Lua_State, idx: c.int, al := context.temp_allocator) -> []db_pkg.Value {
	if luau.type(L, idx) != luau.LUA_TTABLE { return nil }
	n := int(luau.objlen(L, idx))
	if n <= 0 { return nil }
	out := make([]db_pkg.Value, n, al)
	for i in 0 ..< n {
		luau.rawgeti(L, idx, c.int(i + 1))
		switch luau.type(L, -1) {
		case luau.LUA_TNIL:
			out[i] = nil
		case luau.LUA_TBOOLEAN:
			out[i] = i64(luau.toboolean(L, -1) != 0 ? 1 : 0)
		case luau.LUA_TNUMBER:
			num := luau.tonumber(L, -1)
			if math.trunc(num) == num && num >= -9007199254740992.0 && num <= 9007199254740992.0 {
				out[i] = i64(num)
			} else {
				out[i] = num
			}
		case luau.LUA_TSTRING:
			out[i] = strings.clone(luau.stack_string(L, -1), al)
		case:
			out[i] = nil
		}
		luau.pop(L, 1)
	}
	return out
}

@(private = "file")
read_luau_job_opts :: proc(L: ^luau.Lua_State, idx: c.int) -> db_pkg.Job_Opts {
	opts: db_pkg.Job_Opts
	if luau.type(L, idx) != luau.LUA_TTABLE { return opts }
	luau.getfield(L, idx, "slot")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tointeger(L, -1)
		if v > 0 { opts.slot = u32(v) }
	}
	luau.pop(L, 1)
	luau.getfield(L, idx, "tag")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tointeger(L, -1)
		if v > 0 { opts.tag = u64(v) }
	}
	luau.pop(L, 1)
	return opts
}

@(private = "file")
push_db_value :: proc(L: ^luau.Lua_State, v: db_pkg.Value) {
	switch val in v {
	case i64:    luau.pushnumber(L, f64(val))
	case f64:    luau.pushnumber(L, val)
	case string: luau.push_string(L, val)
	case []u8:   luau.push_string(L, string(val))
	case:        luau.pushnil(L)
	}
}

@(private = "file")
push_result_set :: proc(L: ^luau.Lua_State, res: ^db_pkg.Result_Set) {
	luau.createtable(L, 0, 2)
	luau.pushinteger(L, i64(res.row_count))
	luau.setfield(L, -2, "row_count")

	luau.createtable(L, c.int(len(res.cols)), 0)
	for col, c_i in res.cols {
		luau.createtable(L, 0, 4)
		luau.push_string(L, col.name)
		luau.setfield(L, -2, "name")

		switch d in col.data {
		case db_pkg.Column_Null:
			luau.push_string(L, "null")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, 0, 0)
			luau.setfield(L, -2, "values")
		case db_pkg.Column_Int:
			luau.push_string(L, "int")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, c.int(len(d.values)), 0)
			for v, r_i in d.values {
				if len(d.nulls) > r_i && d.nulls[r_i] {
					luau.pushnil(L)
				} else {
					luau.pushnumber(L, f64(v))
				}
				luau.rawseti(L, -2, c.int(r_i + 1))
			}
			luau.setfield(L, -2, "values")
		case db_pkg.Column_Float:
			luau.push_string(L, "float")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, c.int(len(d.values)), 0)
			for v, r_i in d.values {
				if len(d.nulls) > r_i && d.nulls[r_i] {
					luau.pushnil(L)
				} else {
					luau.pushnumber(L, v)
				}
				luau.rawseti(L, -2, c.int(r_i + 1))
			}
			luau.setfield(L, -2, "values")
		case db_pkg.Column_Text:
			luau.push_string(L, "text")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, c.int(len(d.values)), 0)
			for v, r_i in d.values {
				if len(d.nulls) > r_i && d.nulls[r_i] {
					luau.pushnil(L)
				} else {
					luau.push_string(L, v)
				}
				luau.rawseti(L, -2, c.int(r_i + 1))
			}
			luau.setfield(L, -2, "values")
		case db_pkg.Column_Blob:
			luau.push_string(L, "blob")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, c.int(len(d.values)), 0)
			for v, r_i in d.values {
				if len(d.nulls) > r_i && d.nulls[r_i] {
					luau.pushnil(L)
				} else {
					luau.push_string(L, string(v))
				}
				luau.rawseti(L, -2, c.int(r_i + 1))
			}
			luau.setfield(L, -2, "values")
		case db_pkg.Column_Mixed:
			luau.push_string(L, "mixed")
			luau.setfield(L, -2, "kind")
			luau.createtable(L, c.int(len(d.values)), 0)
			for v, r_i in d.values {
				push_db_value(L, v)
				luau.rawseti(L, -2, c.int(r_i + 1))
			}
			luau.setfield(L, -2, "values")
		}
		luau.rawseti(L, -2, c.int(c_i + 1))
	}
	luau.setfield(L, -2, "cols")
}

@(private = "file")
l_db_submit :: proc "c" (L: ^luau.Lua_State, is_query: bool) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Db_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, _, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.worker == nil {
		luau.pushboolean(L, 0)
		luau.push_string(L, "db worker not attached")
		return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushboolean(L, 0)
		luau.push_string(L, "db expects SQL string as argument 1")
		return 2
	}
	if luau.type(L, 4) != luau.LUA_TFUNCTION {
		luau.pushboolean(L, 0)
		luau.push_string(L, "db internal submit expects callback as argument 4")
		return 2
	}

	sql := luau.stack_string(L, 1)
	params := read_luau_params(L, 2, context.temp_allocator)
	opts := read_luau_job_opts(L, 3)

	luau.pushvalue(L, 4)
	cb_ref := luau.ref(L, -1)

	id: db_pkg.Job_Id
	err: db_pkg.Error
	if is_query {
		id, err = db_pkg.query_async(st.worker, sql, params, opts)
	} else {
		id, err = db_pkg.exec_async(st.worker, sql, params, opts)
	}
	if err != .None {
		luau.unref(L, cb_ref)
		luau.pushboolean(L, 0)
		luau.push_string(L, fmt.tprintf("%v", err))
		return 2
	}

	append(&st.pending, Db_Pending{
		job_id     = id,
		module_id  = mod_id,
		generation = mod_gen,
		cb_ref     = cb_ref,
	})
	if rt.active_ctx != nil && st.worker.on_wake == nil {
		ui.wake(rt.active_ctx, rt.active_ctx.now_ms + 16)
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_db_query_raw :: proc "c" (L: ^luau.Lua_State) -> c.int {
	return l_db_submit(L, true)
}

@(private = "file")
l_db_exec_raw :: proc "c" (L: ^luau.Lua_State) -> c.int {
	return l_db_submit(L, false)
}

@(private = "file")
l_db_fts_escape :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.push_string(L, "")
		return 1
	}
	prefix := true
	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TBOOLEAN {
		prefix = luau.toboolean(L, 2) != 0
	}
	escaped := db_pkg.fts_escape(luau.stack_string(L, 1), prefix, context.temp_allocator)
	luau.push_string(L, escaped)
	return 1
}

@(private = "file")
l_db_write_gen :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	st := cast(^Db_State)luau.touserdata(L, luau.upvalueindex(1))
	gen: u64 = st != nil && st.worker != nil ? db_pkg.write_gen(st.worker) : 0
	luau.pushnumber(L, f64(gen))
	return 1
}

@(private = "file")
CHIIB_DB_CORO_LUAU :: `
local function run_async(fn, sql, params, opts, cb)
	if cb ~= nil then
		local ok, err = fn(sql, params, opts, cb)
		if not ok then cb(nil, err) end
		return
	end
	local co = coroutine.running()
	if co == nil then
		error("db.query/db.exec without callback must be called inside task.spawn()", 2)
	end
	local ok, err = fn(sql, params, opts, function(res, rerr)
		coroutine.resume(co, res, rerr)
	end)
	if not ok then
		return nil, err
	end
	return coroutine.yield()
end

function db.query(sql, params, opts, cb)
	return run_async(db._query, sql, params, opts, cb)
end

function db.exec(sql, params, opts, cb)
	return run_async(db._exec, sql, params, opts, cb)
end
`

@(private = "file")
drain_db :: proc(rt: ^luau.Runtime, ctx: ^ui.Context, mod_id: luau.Module_Id, generation: u32, budget: u32, user: rawptr) -> (ok: bool, kind: luau.Error_Kind, msg: string) {
	_ = ctx
	st := cast(^Db_State)user
	if st == nil || st.worker == nil || len(st.pending) == 0 {
		return true, .None, ""
	}
	L := rt.L

	i := 0
	for i < len(st.pending) {
		p := st.pending[i]
		cj, ready := db_pkg.take(st.worker, p.job_id)
		if !ready {
			i += 1
			continue
		}
		ordered_remove(&st.pending, i)
		defer db_pkg.completed_job_destroy(&cj)

		if p.module_id != mod_id || p.generation != generation {
			if p.cb_ref != luau.LUA_NOREF { luau.unref(L, p.cb_ref) }
			continue
		}

		luau.getref(L, p.cb_ref)
		luau.unref(L, p.cb_ref)
		if cj.err != .None {
			luau.pushnil(L)
			if len(cj.err_msg) > 0 {
				luau.push_string(L, cj.err_msg)
			} else {
				luau.push_string(L, fmt.tprintf("%v", cj.err))
			}
		} else if cj.kind == .Query {
			push_result_set(L, &cj.result)
			luau.pushnil(L)
		} else {
			luau.pushnumber(L, f64(cj.changes))
			luau.pushnil(L)
		}

		luau.reset_flags(L)
		luau.set_deadline_us(L, budget)
		pcall_st := luau.pcall(L, 2, 0)
		luau.clear_deadline(L)
		if pcall_st != luau.LUA_OK {
			ek, em := luau.classify_pcall_error(L, pcall_st)
			return false, ek, em
		}
	}
	return true, .None, ""
}

@(private = "file")
destroy_db :: proc(rt: ^luau.Runtime, user: rawptr) {
	st := cast(^Db_State)user
	if st == nil { return }
	for p in st.pending {
		if rt.L != nil && p.cb_ref != luau.LUA_NOREF {
			luau.unref(rt.L, p.cb_ref)
		}
	}
	delete(st.pending)
	free(st, rt.allocator)
}

@(private = "package")
install_db :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	st := new(Db_State, rt.allocator)
	st.worker = cast(^db_pkg.Worker)user
	st.pending = make([dynamic]Db_Pending, 0, 8, rt.allocator)

	luau.createtable(L, 0, 6)
	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_db_query_raw, "_query", 1)
	luau.setfield(L, -2, "_query")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_db_exec_raw, "_exec", 1)
	luau.setfield(L, -2, "_exec")

	luau.pushcclosure(L, l_db_fts_escape, "fts_escape", 0)
	luau.setfield(L, -2, "fts_escape")

	luau.pushlightuserdata(L, st)
	luau.pushcclosure(L, l_db_write_gen, "write_gen", 1)
	luau.setfield(L, -2, "write_gen")

	luau.setglobal(L, "db")

	_ = luau.eval_builtin_chunk(rt, "=chiib_db", CHIIB_DB_CORO_LUAU)
	luau.add_drain_hook(rt, {drain = drain_db, user = st})
	luau.add_destroy_hook(rt, {destroy = destroy_db, user = st})
}

// db returns a Module_Installer that mounts the `db` global table
// (`query`, `exec`, `fts_escape`, `write_gen`) backed by `worker` (may be nil
// if SQLite is unused). Inside `task.spawn()`, `db.query` and `db.exec` yield
// the coroutine and resume when the background worker completes.
db :: proc(worker: ^db_pkg.Worker = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_db,
		user    = worker,
	}
}

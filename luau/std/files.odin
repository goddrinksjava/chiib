package luau_std

// Luau coroutine module for cross-platform async file/folder picking and URI /
// Android SAF document & tree operations (`chiib:capabilities`).
//
// Security contract for `picker_only` mode (enabled either via
// `Files_Options.picker_only = true` or per-module `Policy.files_picker_only = true`):
//   - Grants are tracked per `(module_id, generation)` in an exact-match
//     `capabilities.Uri_Grant_Set` (never prefix-matched, never shared across
//     sibling modules or across reloads).
//   - `files.pick` grants `.Read` ONLY on user-selected URIs (cannot write or
//     delete).
//   - `files.save` and `files.pick_dir` grant `.Read_Write` on user-selected
//     targets.
//   - `files.list_dir` inherits the parent tree's grant level onto returned
//     children and omits POSIX symlinks.
//   - `files.create_file` / `files.create_dir` require `.Read_Write` on the
//     parent tree, reject multi-segment/`..` names, and grant `.Read_Write` on
//     the created child.
//   - `files.delete` requires `.Read_Write` and revokes the grant on success.
//   - All POSIX operations reject symlinks under `picker_only` so a symlink
//     inside a user-picked directory cannot escape to arbitrary host files.

import "core:c"
import "core:strings"
import caps "chiib:capabilities"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

// Files_Options configures `luau_std.files`.
Files_Options :: struct {
	// When true, enforces picker-only URI grants for every module regardless of
	// `Policy.files_picker_only`.
	picker_only: bool,
}

@(private = "file")
Grant_Key :: struct {
	module_id:  luau.Module_Id,
	generation: u32,
}

@(private = "file")
Files_Pending :: struct {
	req_id:     caps.Pick_Request_Id,
	kind:       caps.Pick_Kind,
	module_id:  luau.Module_Id,
	generation: u32,
	cb_ref:     c.int,
}

@(private = "file")
Files_State :: struct {
	host:        ^caps.Host,
	picker_only: bool,
	pending:     [dynamic]Files_Pending,
	grants:      map[Grant_Key]^caps.Uri_Grant_Set,
}

@(private = "file")
is_picker_only :: proc(st: ^Files_State, policy: ^plug.Policy) -> bool {
	if st != nil && st.picker_only { return true }
	if policy != nil && policy.files_picker_only { return true }
	return false
}

@(private = "file")
get_or_create_grants :: proc(st: ^Files_State, mod_id: luau.Module_Id, gen: u32, al := context.allocator) -> ^caps.Uri_Grant_Set {
	key := Grant_Key{module_id = mod_id, generation = gen}
	if gs, ok := st.grants[key]; ok { return gs }
	gs := new(caps.Uri_Grant_Set, al)
	caps.uri_grant_set_init(gs, al)
	st.grants[key] = gs
	return gs
}

@(private = "file")
check_module_grant :: proc(st: ^Files_State, mod_id: luau.Module_Id, gen: u32, policy: ^plug.Policy, uri: string, need: caps.Uri_Grant_Mode) -> (allowed: bool, strict: bool) {
	strict = is_picker_only(st, policy)
	if !strict { return true, false }
	gs, ok := st.grants[Grant_Key{module_id = mod_id, generation = gen}]
	if !ok || gs == nil { return false, true }
	return caps.uri_grant_check(gs, uri, need), true
}

@(private = "file")
read_pick_opts :: proc(L: ^luau.Lua_State, idx: c.int, al := context.temp_allocator) -> caps.Pick_Options {
	opts: caps.Pick_Options
	if luau.type(L, idx) != luau.LUA_TTABLE { return opts }
	if luau.getfield(L, idx, "multi") == luau.LUA_TBOOLEAN {
		opts.multi = luau.toboolean(L, -1) != 0
	}
	luau.pop(L, 1)
	if luau.getfield(L, idx, "multiple") == luau.LUA_TBOOLEAN {
		opts.multi = opts.multi || luau.toboolean(L, -1) != 0
	}
	luau.pop(L, 1)
	if luau.getfield(L, idx, "persist_permission") == luau.LUA_TBOOLEAN {
		opts.persist_permission = luau.toboolean(L, -1) != 0
	}
	luau.pop(L, 1)
	if luau.getfield(L, idx, "suggested_name") == luau.LUA_TSTRING {
		opts.suggested_name = strings.clone(luau.stack_string(L, -1), al)
	}
	luau.pop(L, 1)
	if luau.getfield(L, idx, "mime_types") == luau.LUA_TTABLE {
		n := int(luau.objlen(L, -1))
		if n > 0 {
			mimes := make([dynamic]string, 0, n, al)
			for i in 1 ..= n {
				luau.rawgeti(L, -1, c.int(i))
				if luau.type(L, -1) == luau.LUA_TSTRING {
					append(&mimes, strings.clone(luau.stack_string(L, -1), al))
				}
				luau.pop(L, 1)
			}
			opts.mime_types = mimes[:]
		}
	}
	luau.pop(L, 1)
	return opts
}

@(private = "file")
l_files_pick_raw :: proc "c" (L: ^luau.Lua_State, kind: caps.Pick_Kind) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, _, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushboolean(L, 0)
		luau.push_string(L, "files capability host not attached")
		return 2
	}
	if luau.type(L, 2) != luau.LUA_TFUNCTION {
		luau.pushboolean(L, 0)
		luau.push_string(L, "files picker expects callback")
		return 2
	}

	opts := read_pick_opts(L, 1, context.temp_allocator)
	luau.pushvalue(L, 2)
	cb_ref := luau.ref(L, -1)

	id: caps.Pick_Request_Id
	err: plug.Error
	switch kind {
	case .Open_File:      id, err = caps.pick_files_async(st.host, opts)
	case .Save_File:      id, err = caps.save_file_async(st.host, opts)
	case .Open_Directory: id, err = caps.pick_dir_async(st.host, opts)
	}
	if err.kind != .None {
		luau.unref(L, cb_ref)
		luau.pushboolean(L, 0)
		luau.push_string(L, len(err.message) > 0 ? err.message : "picker failed")
		return 2
	}

	append(&st.pending, Files_Pending{
		req_id     = id,
		kind       = kind,
		module_id  = mod_id,
		generation = mod_gen,
		cb_ref     = cb_ref,
	})
	if rt.active_ctx != nil && st.host.on_wake == nil {
		ui.wake(rt.active_ctx, rt.active_ctx.now_ms + 16)
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_pick :: proc "c" (L: ^luau.Lua_State) -> c.int { return l_files_pick_raw(L, .Open_File) }
@(private = "file")
l_files_save :: proc "c" (L: ^luau.Lua_State) -> c.int { return l_files_pick_raw(L, .Save_File) }
@(private = "file")
l_files_pick_dir :: proc "c" (L: ^luau.Lua_State) -> c.int { return l_files_pick_raw(L, .Open_Directory) }

@(private = "file")
l_files_stat :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushnil(L); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushnil(L); luau.push_string(L, "files.stat expects uri string"); return 2
	}
	uri := luau.stack_string(L, 1)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, uri, .Read)
	if !ok_g {
		luau.pushnil(L); luau.push_string(L, "uri denied by picker_only policy"); return 2
	}
	info, err := caps.uri_stat(st.host, uri, context.temp_allocator, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushnil(L); luau.push_string(L, err.message); return 2
	}
	luau.createtable(L, 0, 4)
	luau.push_string(L, info.display_name); luau.setfield(L, -2, "display_name")
	luau.push_string(L, info.mime_type);    luau.setfield(L, -2, "mime_type")
	luau.pushnumber(L, f64(info.size));     luau.setfield(L, -2, "size")
	luau.pushboolean(L, info.is_dir ? 1 : 0); luau.setfield(L, -2, "is_dir")
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_read :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushnil(L); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushnil(L); luau.push_string(L, "files.read expects uri string"); return 2
	}
	uri := luau.stack_string(L, 1)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, uri, .Read)
	if !ok_g {
		luau.pushnil(L); luau.push_string(L, "uri denied by picker_only policy"); return 2
	}
	max_b: i64 = 0
	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TNUMBER {
		max_b = i64(luau.tonumber(L, 2))
	}
	data, err := caps.uri_read_all(st.host, uri, max_b, context.temp_allocator, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushnil(L); luau.push_string(L, err.message); return 2
	}
	luau.push_string(L, string(data))
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_write :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushboolean(L, 0); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING || luau.type(L, 2) != luau.LUA_TSTRING {
		luau.pushboolean(L, 0); luau.push_string(L, "files.write expects (uri, data)"); return 2
	}
	uri := luau.stack_string(L, 1)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, uri, .Read_Write)
	if !ok_g {
		luau.pushboolean(L, 0); luau.push_string(L, "write denied by picker_only policy"); return 2
	}
	data := luau.stack_string(L, 2)
	err := caps.uri_write_all(st.host, uri, transmute([]u8)data, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushboolean(L, 0); luau.push_string(L, err.message); return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_list_dir :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushnil(L); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushnil(L); luau.push_string(L, "files.list_dir expects tree_uri string"); return 2
	}
	uri := luau.stack_string(L, 1)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, uri, .Read)
	if !ok_g {
		luau.pushnil(L); luau.push_string(L, "directory denied by picker_only policy"); return 2
	}
	entries, err := caps.uri_list_dir(st.host, uri, context.temp_allocator, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushnil(L); luau.push_string(L, err.message); return 2
	}

	// Under picker_only, children inherit the parent directory's grant level.
	if strict {
		gs := get_or_create_grants(st, mod_id, mod_gen, rt.allocator)
		parent_mode := caps.uri_grant_mode(gs, uri)
		for e in entries {
			caps.uri_grant_add(gs, e.uri, parent_mode)
		}
	}

	luau.createtable(L, c.int(len(entries)), 0)
	for e, i in entries {
		luau.createtable(L, 0, 5)
		luau.push_string(L, e.uri);              luau.setfield(L, -2, "uri")
		luau.push_string(L, e.display_name);     luau.setfield(L, -2, "display_name")
		luau.push_string(L, e.mime_type);        luau.setfield(L, -2, "mime_type")
		luau.pushnumber(L, f64(e.size));         luau.setfield(L, -2, "size")
		luau.pushboolean(L, e.is_dir ? 1 : 0);   luau.setfield(L, -2, "is_dir")
		luau.rawseti(L, -2, c.int(i + 1))
	}
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_create_file :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushnil(L); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING || luau.type(L, 2) != luau.LUA_TSTRING {
		luau.pushnil(L); luau.push_string(L, "files.create_file expects (tree_uri, name, mime?)"); return 2
	}
	tree_uri := luau.stack_string(L, 1)
	name := luau.stack_string(L, 2)
	mime := "application/octet-stream"
	if luau.gettop(L) >= 3 && luau.type(L, 3) == luau.LUA_TSTRING {
		mime = luau.stack_string(L, 3)
	}
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, tree_uri, .Read_Write)
	if !ok_g {
		luau.pushnil(L); luau.push_string(L, "create_file denied by picker_only policy"); return 2
	}
	child, err := caps.uri_create_file(st.host, tree_uri, name, mime, context.temp_allocator, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushnil(L); luau.push_string(L, err.message); return 2
	}
	if strict {
		gs := get_or_create_grants(st, mod_id, mod_gen, rt.allocator)
		caps.uri_grant_add(gs, child, .Read_Write)
	}
	luau.push_string(L, child)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_create_dir :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushnil(L); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING || luau.type(L, 2) != luau.LUA_TSTRING {
		luau.pushnil(L); luau.push_string(L, "files.create_dir expects (tree_uri, name)"); return 2
	}
	tree_uri := luau.stack_string(L, 1)
	name := luau.stack_string(L, 2)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, tree_uri, .Read_Write)
	if !ok_g {
		luau.pushnil(L); luau.push_string(L, "create_dir denied by picker_only policy"); return 2
	}
	child, err := caps.uri_create_dir(st.host, tree_uri, name, context.temp_allocator, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushnil(L); luau.push_string(L, err.message); return 2
	}
	if strict {
		gs := get_or_create_grants(st, mod_id, mod_gen, rt.allocator)
		caps.uri_grant_add(gs, child, .Read_Write)
	}
	luau.push_string(L, child)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_delete :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushboolean(L, 0); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushboolean(L, 0); luau.push_string(L, "files.delete expects uri string"); return 2
	}
	uri := luau.stack_string(L, 1)
	ok_g, strict := check_module_grant(st, mod_id, mod_gen, policy, uri, .Read_Write)
	if !ok_g {
		luau.pushboolean(L, 0); luau.push_string(L, "delete denied by picker_only policy"); return 2
	}
	err := caps.uri_delete(st.host, uri, reject_symlinks = strict)
	if err.kind != .None {
		luau.pushboolean(L, 0); luau.push_string(L, err.message); return 2
	}
	if strict {
		if gs, ok := st.grants[Grant_Key{module_id = mod_id, generation = mod_gen}]; ok {
			caps.uri_grant_revoke(gs, uri)
		}
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_files_persist_permission :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	st := cast(^Files_State)luau.touserdata(L, luau.upvalueindex(1))
	mod_id, mod_gen, policy, has_mod := luau.active_module_info(rt)
	if rt == nil || !has_mod || st == nil || st.host == nil {
		luau.pushboolean(L, 0); luau.push_string(L, "files host not attached"); return 2
	}
	if luau.type(L, 1) != luau.LUA_TSTRING {
		luau.pushboolean(L, 0); luau.push_string(L, "files.persist_permission expects uri string"); return 2
	}
	uri := luau.stack_string(L, 1)
	mode := caps.Uri_Mode.Read
	need := caps.Uri_Grant_Mode.Read
	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TSTRING {
		m := luau.stack_string(L, 2)
		if m == "rw" || m == "write" || m == "read_write" {
			mode = .Read_Write
			need = .Read_Write
		}
	}
	ok_g, _ := check_module_grant(st, mod_id, mod_gen, policy, uri, need)
	if !ok_g {
		luau.pushboolean(L, 0); luau.push_string(L, "persist_permission denied by picker_only policy"); return 2
	}
	err := caps.uri_persist_permission(st.host, uri, mode)
	if err.kind != .None {
		luau.pushboolean(L, 0); luau.push_string(L, err.message); return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
CHIIB_FILES_CORO_LUAU :: `
local function run_pick(fn, opts, cb)
	if cb ~= nil then
		local ok, err = fn(opts, cb)
		if not ok then cb(nil, err) end
		return
	end
	local co = coroutine.running()
	if co == nil then
		error("files.pick/save/pick_dir without callback must be called inside task.spawn()", 2)
	end
	local ok, err = fn(opts, function(res, rerr)
		coroutine.resume(co, res, rerr)
	end)
	if not ok then
		return nil, err
	end
	return coroutine.yield()
end

function files.pick(opts, cb)
	return run_pick(files._pick, opts, cb)
end

function files.save(opts, cb)
	return run_pick(files._save, opts, cb)
end

function files.pick_dir(opts, cb)
	return run_pick(files._pick_dir, opts, cb)
end
`

@(private = "file")
drain_files :: proc(rt: ^luau.Runtime, ctx: ^ui.Context, mod_id: luau.Module_Id, generation: u32, budget: u32, user: rawptr) -> (ok: bool, kind: luau.Error_Kind, msg: string) {
	_ = ctx
	st := cast(^Files_State)user
	if st == nil || st.host == nil || len(st.pending) == 0 {
		return true, .None, ""
	}
	L := rt.L

	i := 0
	for i < len(st.pending) {
		p := st.pending[i]
		res, ready := caps.pick_take(st.host, p.req_id)
		if !ready {
			i += 1
			continue
		}
		ordered_remove(&st.pending, i)
		defer caps.pick_result_destroy(&res)

		if p.module_id != mod_id || p.generation != generation {
			if p.cb_ref != luau.LUA_NOREF { luau.unref(L, p.cb_ref) }
			continue
		}

		// Record exact user-picked URIs into this module's grant table:
		// Open_File -> .Read only; Save_File / Open_Directory -> .Read_Write.
		if res.err.kind == .None && !res.cancelled && len(res.uris) > 0 {
			grant_mode: caps.Uri_Grant_Mode = p.kind == .Open_File ? .Read : .Read_Write
			gs := get_or_create_grants(st, p.module_id, p.generation, rt.allocator)
			for u in res.uris {
				caps.uri_grant_add(gs, u, grant_mode)
			}
		}

		luau.getref(L, p.cb_ref)
		luau.unref(L, p.cb_ref)
		if res.err.kind != .None {
			luau.pushnil(L)
			luau.push_string(L, len(res.err.message) > 0 ? res.err.message : "picker error")
		} else {
			luau.createtable(L, 0, 2)
			luau.pushboolean(L, res.cancelled ? 1 : 0)
			luau.setfield(L, -2, "cancelled")
			luau.createtable(L, c.int(len(res.uris)), 0)
			for u, idx in res.uris {
				luau.push_string(L, u)
				luau.rawseti(L, -2, c.int(idx + 1))
			}
			luau.setfield(L, -2, "uris")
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
destroy_files :: proc(rt: ^luau.Runtime, user: rawptr) {
	st := cast(^Files_State)user
	if st == nil { return }
	for p in st.pending {
		if rt.L != nil && p.cb_ref != luau.LUA_NOREF {
			luau.unref(rt.L, p.cb_ref)
		}
	}
	delete(st.pending)
	for _, gs in st.grants {
		if gs != nil {
			caps.uri_grant_set_destroy(gs)
			free(gs, rt.allocator)
		}
	}
	delete(st.grants)
	free(st, rt.allocator)
}

@(private = "file")
Files_Install_Arg :: struct {
	host:        ^caps.Host,
	picker_only: bool,
}

@(private = "package")
install_files_with :: proc(rt: ^luau.Runtime, host: ^caps.Host, picker_only: bool) {
	L := rt.L
	st := new(Files_State, rt.allocator)
	st.host = host
	st.picker_only = picker_only
	st.pending = make([dynamic]Files_Pending, 0, 4, rt.allocator)
	st.grants = make(map[Grant_Key]^caps.Uri_Grant_Set, 4, rt.allocator)

	luau.createtable(L, 0, 12)

	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_pick, "_pick", 1); luau.setfield(L, -2, "_pick")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_save, "_save", 1); luau.setfield(L, -2, "_save")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_pick_dir, "_pick_dir", 1); luau.setfield(L, -2, "_pick_dir")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_stat, "stat", 1); luau.setfield(L, -2, "stat")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_read, "read", 1); luau.setfield(L, -2, "read")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_write, "write", 1); luau.setfield(L, -2, "write")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_list_dir, "list_dir", 1); luau.setfield(L, -2, "list_dir")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_create_file, "create_file", 1); luau.setfield(L, -2, "create_file")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_create_dir, "create_dir", 1); luau.setfield(L, -2, "create_dir")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_delete, "delete", 1); luau.setfield(L, -2, "delete")
	luau.pushlightuserdata(L, st); luau.pushcclosure(L, l_files_persist_permission, "persist_permission", 1); luau.setfield(L, -2, "persist_permission")

	luau.setglobal(L, "files")

	_ = luau.eval_builtin_chunk(rt, "=chiib_files", CHIIB_FILES_CORO_LUAU)
	luau.add_drain_hook(rt, {drain = drain_files, user = st})
	luau.add_destroy_hook(rt, {destroy = destroy_files, user = st})
}

@(private = "file")
install_files_default :: proc(rt: ^luau.Runtime, user: rawptr) {
	install_files_with(rt, cast(^caps.Host)user, false)
}

@(private = "file")
install_files_picker_only :: proc(rt: ^luau.Runtime, user: rawptr) {
	install_files_with(rt, cast(^caps.Host)user, true)
}

// files returns a Module_Installer that mounts the `files` global table
// (`pick`, `save`, `pick_dir`, `stat`, `read`, `write`, `list_dir`,
// `create_file`, `create_dir`, `delete`, `persist_permission`) backed by
// `host`. Set `opts.picker_only = true` (or `Policy.files_picker_only = true`
// per module) to restrict all file/tree access to exact user-picked URIs.
files :: proc(host: ^caps.Host, opts: Files_Options = {}) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = opts.picker_only ? install_files_picker_only : install_files_default,
		user    = host,
	}
}

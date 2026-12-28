package luau

// Foreign interface to the pinned Luau C++17 static shim built by
// `scripts/build-luau-shim.sh`.
//
// Invariant: Every C++ exception and Luau internal type terminates inside
// `luau/shim/src/chiib_luau_shim.cpp`. Odin holds only opaque `^Lua_State`
// handles and plain C pointers; bytecode buffers returned by `compile` are
// always freed via `free_bytecode`. No `foreign` blocks exist outside this
// file in `chiib:luau`.

import "core:c"

when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .arm64 {
	foreign import chiib_luau {
		"shim/lib/android_arm64/libchiib_luau.a",
		"system:c++_static",
		"system:c++abi",
		"system:m",
	}
} else when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .amd64 {
	foreign import chiib_luau {
		"shim/lib/android_x86_64/libchiib_luau.a",
		"system:c++_static",
		"system:c++abi",
		"system:m",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import chiib_luau {
		"shim/lib/linux_amd64/libchiib_luau.a",
		"system:stdc++",
		"system:m",
	}
}

Lua_State :: struct {}
Lua_CFunction :: #type proc "c" (L: ^Lua_State) -> c.int
Debug_Pause_CProc :: #type proc "c" (L: ^Lua_State, user: rawptr)

// Luau type tags (from lua.h).
LUA_TNONE          :: c.int(-1)
LUA_TNIL           :: c.int(0)
LUA_TBOOLEAN       :: c.int(1)
LUA_TLIGHTUSERDATA :: c.int(2)
LUA_TNUMBER        :: c.int(3)
LUA_TVECTOR        :: c.int(4)
LUA_TSTRING        :: c.int(5)
LUA_TTABLE         :: c.int(6)
LUA_TFUNCTION      :: c.int(7)
LUA_TUSERDATA      :: c.int(8)
LUA_TTHREAD        :: c.int(9)
LUA_TBUFFER        :: c.int(10)

LUA_OK       :: c.int(0)
LUA_YIELD    :: c.int(1)
LUA_ERRRUN   :: c.int(2)
LUA_ERRSYNTAX :: c.int(3)
LUA_ERRMEM   :: c.int(4)
LUA_ERRERR   :: c.int(5)

LUA_NOREF  :: c.int(-1)
LUA_REFNIL :: c.int(-1)

@(default_calling_convention = "c", link_prefix = "chiib_luau_")
foreign chiib_luau {
	open              :: proc(max_memory_bytes: c.size_t) -> ^Lua_State ---
	close             :: proc(L: ^Lua_State) ---
	sandbox           :: proc(L: ^Lua_State) ---
	set_app_userdata  :: proc(L: ^Lua_State, ud: rawptr) ---
	get_app_userdata  :: proc(L: ^Lua_State) -> rawptr ---
	set_memory_limit  :: proc(L: ^Lua_State, max_memory_bytes: c.size_t) ---
	memory_bytes      :: proc(L: ^Lua_State) -> c.size_t ---
	oom_tripped       :: proc(L: ^Lua_State) -> c.int ---
	reset_flags       :: proc(L: ^Lua_State) ---
	@(link_name = "chiib_luau_caller_location")
	c_caller_location :: proc(
		L: ^Lua_State,
		out_source: [^]u8,
		source_cap: c.size_t,
		out_line: ^c.int,
		out_name: [^]u8,
		name_cap: c.size_t,
	) -> c.int ---
	set_deadline_us   :: proc(L: ^Lua_State, budget_us: u32) ---
	clear_deadline    :: proc(L: ^Lua_State) ---
	timed_out         :: proc(L: ^Lua_State) -> c.int ---

	compile           :: proc(src: [^]u8, src_len: c.size_t, opt_level: c.int, out_len: ^c.size_t) -> [^]u8 ---
	free_bytecode     :: proc(bc: [^]u8) ---
	load              :: proc(L: ^Lua_State, chunk_name: cstring, bc: [^]u8, bc_len: c.size_t, env_idx: c.int) -> c.int ---
	pcall             :: proc(L: ^Lua_State, nargs: c.int, nresults: c.int) -> c.int ---

	gettop            :: proc(L: ^Lua_State) -> c.int ---
	settop            :: proc(L: ^Lua_State, idx: c.int) ---
	pushvalue         :: proc(L: ^Lua_State, idx: c.int) ---
	remove            :: proc(L: ^Lua_State, idx: c.int) ---
	insert            :: proc(L: ^Lua_State, idx: c.int) ---
	type              :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	isnumber          :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	isstring          :: proc(L: ^Lua_State, idx: c.int) -> c.int ---

	toboolean         :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	tonumber          :: proc(L: ^Lua_State, idx: c.int) -> f64 ---
	tointeger         :: proc(L: ^Lua_State, idx: c.int) -> i64 ---
	tolstring         :: proc(L: ^Lua_State, idx: c.int, out_len: ^c.size_t) -> [^]u8 ---
	touserdata        :: proc(L: ^Lua_State, idx: c.int) -> rawptr ---
	objlen            :: proc(L: ^Lua_State, idx: c.int) -> c.int ---

	pushnil           :: proc(L: ^Lua_State) ---
	pushboolean       :: proc(L: ^Lua_State, b: c.int) ---
	pushnumber        :: proc(L: ^Lua_State, n: f64) ---
	pushinteger       :: proc(L: ^Lua_State, n: i64) ---
	pushlstring       :: proc(L: ^Lua_State, s: [^]u8, len: c.size_t) ---
	pushlightuserdata :: proc(L: ^Lua_State, p: rawptr) ---
	pushcclosure      :: proc(L: ^Lua_State, fn: Lua_CFunction, debugname: cstring, nup: c.int) ---

	createtable       :: proc(L: ^Lua_State, narr: c.int, nrec: c.int) ---
	getfield          :: proc(L: ^Lua_State, idx: c.int, k: cstring) -> c.int ---
	setfield          :: proc(L: ^Lua_State, idx: c.int, k: cstring) ---
	gettable          :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	settable          :: proc(L: ^Lua_State, idx: c.int) ---
	rawgeti           :: proc(L: ^Lua_State, idx: c.int, n: c.int) -> c.int ---
	rawseti           :: proc(L: ^Lua_State, idx: c.int, n: c.int) ---
	getglobal         :: proc(L: ^Lua_State, name: cstring) -> c.int ---
	setglobal         :: proc(L: ^Lua_State, name: cstring) ---
	next              :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	setmetatable      :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	setreadonly       :: proc(L: ^Lua_State, idx: c.int, enabled: c.int) ---

	ref               :: proc(L: ^Lua_State, idx: c.int) -> c.int ---
	unref             :: proc(L: ^Lua_State, ref_id: c.int) ---
	getref            :: proc(L: ^Lua_State, ref_id: c.int) -> c.int ---
	upvalueindex      :: proc(i: c.int) -> c.int ---

	error_str             :: proc(L: ^Lua_State, msg: [^]u8, len: c.size_t) -> ! ---
	gc_collect            :: proc(L: ^Lua_State) ---
	gc_step               :: proc(L: ^Lua_State, step_kb: c.int) ---

	@(link_name = "chiib_luau_debug_set_pause_cb")
	c_debug_set_pause_cb    :: proc(L: ^Lua_State, cb: Debug_Pause_CProc, user: rawptr) ---
	@(link_name = "chiib_luau_debug_set_breakpoints")
	c_debug_set_breakpoints :: proc(L: ^Lua_State, source: cstring, lines: [^]c.int, count: c.int) ---
	@(link_name = "chiib_luau_debug_resume")
	c_debug_resume          :: proc(L: ^Lua_State, step_mode: c.int) ---
	@(link_name = "chiib_luau_debug_is_paused")
	c_debug_is_paused       :: proc(L: ^Lua_State, src_buf: [^]u8, src_cap: c.size_t, out_line: ^c.int) -> c.int ---
	@(link_name = "chiib_luau_debug_get_stack_json")
	c_debug_get_stack_json  :: proc(L: ^Lua_State, out_buf: [^]u8, out_cap: c.size_t) -> c.size_t ---
	@(link_name = "chiib_luau_debug_get_locals_json")
	c_debug_get_locals_json :: proc(L: ^Lua_State, level: c.int, out_buf: [^]u8, out_cap: c.size_t) -> c.size_t ---
}

@(private)
lua_pop :: #force_inline proc(L: ^Lua_State, n: c.int) {
	settop(L, -n - 1)
}

@(private)
lua_absindex :: #force_inline proc(L: ^Lua_State, idx: c.int) -> c.int {
	if idx > 0 || idx <= -10000 { return idx }
	return gettop(L) + idx + 1
}

@(private)
lua_push_str :: #force_inline proc(L: ^Lua_State, s: string) {
	if len(s) == 0 {
		pushlstring(L, nil, 0)
	} else {
		pushlstring(L, raw_data(s), c.size_t(len(s)))
	}
}

@(private)
lua_to_str :: proc(L: ^Lua_State, idx: c.int) -> string {
	n: c.size_t = 0
	p := tolstring(L, idx, &n)
	if p == nil || n == 0 { return "" }
	return string(p[:n])
}

@(private)
lua_raise :: proc(L: ^Lua_State, msg: string) -> ! {
	error_str(L, raw_data(msg), c.size_t(len(msg)))
}

// Thin C-ABI shim over Luau (VM + Compiler) for chiib:luau.
//
// Invariant: All C++ exceptions and Luau C++ types stop at this boundary.
// Odin interacts exclusively through opaque `lua_State*` handles and plain C
// functions. Memory caps are enforced by the custom `lua_Alloc` callback and
// per-frame CPU budgets are enforced via `lua_callbacks(L)->interrupt`.

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <new>

namespace {

struct Chiib_Luau_Host {
	size_t max_memory_bytes = 0; // 0 = unlimited
	size_t cur_memory_bytes = 0;
	bool   oom_tripped      = false;

	bool                                  has_deadline = false;
	std::chrono::steady_clock::time_point deadline     = {};
	bool                                  timed_out    = false;

	void* app_userdata = nullptr;
};

void* chiib_luau_alloc(void* ud, void* ptr, size_t osize, size_t nsize) {
	auto* host = static_cast<Chiib_Luau_Host*>(ud);
	if (nsize == 0) {
		if (ptr != nullptr) {
			if (host->cur_memory_bytes >= osize) {
				host->cur_memory_bytes -= osize;
			} else {
				host->cur_memory_bytes = 0;
			}
			std::free(ptr);
		}
		return nullptr;
	}
	size_t old_sz = (ptr != nullptr) ? osize : 0;
	size_t next_total = host->cur_memory_bytes - old_sz + nsize;
	if (host->max_memory_bytes > 0 && next_total > host->max_memory_bytes) {
		host->oom_tripped = true;
		return nullptr;
	}
	void* next = std::realloc(ptr, nsize);
	if (next == nullptr) {
		host->oom_tripped = true;
		return nullptr;
	}
	host->cur_memory_bytes = next_total;
	return next;
}

void chiib_luau_interrupt(lua_State* L, int gc) {
	if (gc >= 0) return; // inside GC step, do not abort
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr || !host->has_deadline) return;
	if (std::chrono::steady_clock::now() >= host->deadline) {
		host->timed_out = true;
		luaL_error(L, "luau frame CPU budget exceeded");
	}
}

} // namespace

extern "C" {

lua_State* chiib_luau_open(size_t max_memory_bytes) {
	auto* host = new (std::nothrow) Chiib_Luau_Host();
	if (host == nullptr) return nullptr;
	host->max_memory_bytes = max_memory_bytes;

	lua_State* L = lua_newstate(chiib_luau_alloc, host);
	if (L == nullptr) {
		delete host;
		return nullptr;
	}
	lua_callbacks(L)->userdata = host;
	lua_callbacks(L)->interrupt = chiib_luau_interrupt;

	luaL_openlibs(L);
	return L;
}

void chiib_luau_close(lua_State* L) {
	if (L == nullptr) return;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	lua_close(L);
	delete host;
}

void chiib_luau_sandbox(lua_State* L) {
	luaL_sandbox(L);
}

void chiib_luau_set_app_userdata(lua_State* L, void* ud) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host != nullptr) host->app_userdata = ud;
}

void* chiib_luau_get_app_userdata(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	return (host != nullptr) ? host->app_userdata : nullptr;
}

void chiib_luau_set_memory_limit(lua_State* L, size_t max_memory_bytes) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host != nullptr) {
		host->max_memory_bytes = max_memory_bytes;
		host->oom_tripped = false;
	}
}

size_t chiib_luau_memory_bytes(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	return (host != nullptr) ? host->cur_memory_bytes : 0;
}

int chiib_luau_oom_tripped(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	return (host != nullptr && host->oom_tripped) ? 1 : 0;
}

void chiib_luau_reset_flags(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host != nullptr) {
		host->oom_tripped = false;
		host->timed_out = false;
	}
}

void chiib_luau_set_deadline_us(lua_State* L, uint32_t budget_us) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr) return;
	host->timed_out = false;
	if (budget_us == 0) {
		host->has_deadline = false;
	} else {
		host->has_deadline = true;
		host->deadline = std::chrono::steady_clock::now() + std::chrono::microseconds(budget_us);
	}
}

void chiib_luau_clear_deadline(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host != nullptr) host->has_deadline = false;
}

int chiib_luau_timed_out(lua_State* L) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	return (host != nullptr && host->timed_out) ? 1 : 0;
}

char* chiib_luau_compile(const char* src, size_t src_len, int opt_level, size_t* out_len) {
	lua_CompileOptions opts = {};
	opts.optimizationLevel = opt_level;
	opts.debugLevel = 2; // full line info + local names for clear stack traces
	opts.typeInfoLevel = 1;
	return luau_compile(src, src_len, &opts, out_len);
}

void chiib_luau_free_bytecode(char* bc) {
	std::free(bc);
}

int chiib_luau_load(lua_State* L, const char* chunk_name, const char* bc, size_t bc_len, int env_idx) {
	return luau_load(L, chunk_name, bc, bc_len, env_idx);
}

int chiib_luau_pcall(lua_State* L, int nargs, int nresults) {
	return lua_pcall(L, nargs, nresults, 0);
}

// Stack & value primitives
int chiib_luau_gettop(lua_State* L) { return lua_gettop(L); }
void chiib_luau_settop(lua_State* L, int idx) { lua_settop(L, idx); }
void chiib_luau_pushvalue(lua_State* L, int idx) { lua_pushvalue(L, idx); }
void chiib_luau_remove(lua_State* L, int idx) { lua_remove(L, idx); }
void chiib_luau_insert(lua_State* L, int idx) { lua_insert(L, idx); }
int chiib_luau_type(lua_State* L, int idx) { return lua_type(L, idx); }
int chiib_luau_isnumber(lua_State* L, int idx) { return lua_isnumber(L, idx); }
int chiib_luau_isstring(lua_State* L, int idx) { return lua_isstring(L, idx); }

int chiib_luau_toboolean(lua_State* L, int idx) { return lua_toboolean(L, idx); }
double chiib_luau_tonumber(lua_State* L, int idx) { return lua_tonumber(L, idx); }
int64_t chiib_luau_tointeger(lua_State* L, int idx) { return static_cast<int64_t>(lua_tointeger(L, idx)); }
const char* chiib_luau_tolstring(lua_State* L, int idx, size_t* out_len) { return lua_tolstring(L, idx, out_len); }
void* chiib_luau_touserdata(lua_State* L, int idx) { return lua_touserdata(L, idx); }
int chiib_luau_objlen(lua_State* L, int idx) { return lua_objlen(L, idx); }

void chiib_luau_pushnil(lua_State* L) { lua_pushnil(L); }
void chiib_luau_pushboolean(lua_State* L, int b) { lua_pushboolean(L, b); }
void chiib_luau_pushnumber(lua_State* L, double n) { lua_pushnumber(L, n); }
void chiib_luau_pushinteger(lua_State* L, int64_t n) { lua_pushinteger(L, static_cast<int>(n)); }
void chiib_luau_pushlstring(lua_State* L, const char* s, size_t len) { lua_pushlstring(L, s, len); }
void chiib_luau_pushlightuserdata(lua_State* L, void* p) { lua_pushlightuserdata(L, p); }
void chiib_luau_pushcclosure(lua_State* L, lua_CFunction fn, const char* debugname, int nup) {
	lua_pushcclosurek(L, fn, debugname, nup, nullptr);
}

void chiib_luau_createtable(lua_State* L, int narr, int nrec) { lua_createtable(L, narr, nrec); }
int chiib_luau_getfield(lua_State* L, int idx, const char* k) { return lua_getfield(L, idx, k); }
void chiib_luau_setfield(lua_State* L, int idx, const char* k) { lua_setfield(L, idx, k); }
int chiib_luau_gettable(lua_State* L, int idx) { return lua_gettable(L, idx); }
void chiib_luau_settable(lua_State* L, int idx) { lua_settable(L, idx); }
int chiib_luau_rawgeti(lua_State* L, int idx, int n) { return lua_rawgeti(L, idx, n); }
void chiib_luau_rawseti(lua_State* L, int idx, int n) { lua_rawseti(L, idx, n); }
int chiib_luau_getglobal(lua_State* L, const char* name) { return lua_getglobal(L, name); }
void chiib_luau_setglobal(lua_State* L, const char* name) { lua_setglobal(L, name); }
int chiib_luau_next(lua_State* L, int idx) { return lua_next(L, idx); }
int chiib_luau_setmetatable(lua_State* L, int idx) { return lua_setmetatable(L, idx); }
void chiib_luau_setreadonly(lua_State* L, int idx, int enabled) { lua_setreadonly(L, idx, enabled); }

int chiib_luau_ref(lua_State* L, int idx) { return lua_ref(L, idx); }
void chiib_luau_unref(lua_State* L, int ref) { lua_unref(L, ref); }
int chiib_luau_getref(lua_State* L, int ref) { return lua_getref(L, ref); }

int chiib_luau_upvalueindex(int i) { return lua_upvalueindex(i); }

void chiib_luau_error_str(lua_State* L, const char* msg, size_t len) {
	lua_pushlstring(L, msg, len);
	lua_error(L);
}

void chiib_luau_gc_collect(lua_State* L) {
	lua_gc(L, LUA_GCCOLLECT, 0);
}

void chiib_luau_gc_step(lua_State* L, int step_kb) {
	lua_gc(L, LUA_GCSTEP, step_kb);
}

} // extern "C"

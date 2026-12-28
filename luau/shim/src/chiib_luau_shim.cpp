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
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

struct Chiib_Luau_Host {
	size_t max_memory_bytes = 0; // 0 = unlimited
	size_t cur_memory_bytes = 0;
	bool   oom_tripped      = false;

	bool                                  has_deadline = false;
	std::chrono::steady_clock::time_point deadline     = {};
	bool                                  timed_out    = false;

	void* app_userdata = nullptr;

	// Debugger state (zero overhead when breakpoints empty and step_mode == 0).
	using Debug_Pause_Cb = void (*)(lua_State* L, void* user);
	Debug_Pause_Cb                                 on_debug_pause   = nullptr;
	void*                                          debug_pause_user = nullptr;
	std::unordered_map<std::string, std::vector<int>> breakpoints;
	bool                                           debug_paused     = false;
	int                                            step_mode        = 0; // 0=none, 1=in, 2=over, 3=out
	int                                            step_depth       = 0;
	std::string                                    last_hit_source;
	int                                            last_hit_line    = -1;
	std::string                                    paused_source;
	int                                            paused_line      = 0;
	lua_State*                                     paused_L         = nullptr;
};

static int chiib_luau_stack_depth(lua_State* L) {
	int depth = 0;
	lua_Debug ar;
	while (lua_getinfo(L, depth, "n", &ar) != 0) depth++;
	return depth;
}

static bool chiib_luau_source_matches(const std::string& bp_src, const char* ar_src) {
	if (ar_src == nullptr) return false;
	const char* s = (ar_src[0] == '@' || ar_src[0] == '=') ? ar_src + 1 : ar_src;
	if (bp_src == s) return true;
	// Match by basename suffix so "/abs/path/app.luau" matches "app.luau".
	size_t slen = std::strlen(s);
	if (bp_src.size() > slen && bp_src[bp_src.size() - slen - 1] == '/' &&
	    bp_src.compare(bp_src.size() - slen, slen, s) == 0) {
		return true;
	}
	if (slen > bp_src.size() && s[slen - bp_src.size() - 1] == '/' &&
	    std::strcmp(s + slen - bp_src.size(), bp_src.c_str()) == 0) {
		return true;
	}
	return false;
}

static bool chiib_luau_has_breakpoint(const Chiib_Luau_Host* host, const char* ar_src, int line) {
	for (const auto& kv : host->breakpoints) {
		if (!chiib_luau_source_matches(kv.first, ar_src)) continue;
		for (int l : kv.second) {
			if (l == line) return true;
		}
	}
	return false;
}

static void chiib_luau_debugstep(lua_State* L, lua_Debug* ar) {
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr || ar == nullptr || ar->currentline <= 0) return;

	lua_Debug full;
	if (lua_getinfo(L, 0, "sl", &full) == 0) return;
	const char* src = full.source ? full.source : "";
	int line = ar->currentline;

	if (line == host->last_hit_line && host->last_hit_source == src) {
		return;
	}

	bool should_break = false;
	int depth = chiib_luau_stack_depth(L);
	if (host->step_mode == 1) {
		should_break = true;
	} else if (host->step_mode == 2 && depth <= host->step_depth) {
		should_break = true;
	} else if (host->step_mode == 3 && depth < host->step_depth) {
		should_break = true;
	} else if (chiib_luau_has_breakpoint(host, src, line)) {
		should_break = true;
	}

	if (!should_break) return;

	host->last_hit_source = src;
	host->last_hit_line = line;
	host->paused_source = (src[0] == '@' || src[0] == '=') ? (src + 1) : src;
	host->paused_line = line;
	host->paused_L = L;
	host->debug_paused = true;
	host->step_mode = 0;

	bool saved_deadline = host->has_deadline;
	auto pause_start = std::chrono::steady_clock::now();
	host->has_deadline = false;
	if (host->on_debug_pause != nullptr) {
		while (host->debug_paused) {
			host->on_debug_pause(L, host->debug_pause_user);
		}
	} else {
		host->debug_paused = false;
	}
	if (saved_deadline) {
		host->deadline += (std::chrono::steady_clock::now() - pause_start);
	}
	host->has_deadline = saved_deadline;
	host->paused_L = nullptr;

	// Disable single-step if no breakpoints remain and not stepping.
	if (host->step_mode == 0 && host->breakpoints.empty()) {
		lua_singlestep(L, 0);
	}
}

static void json_append_escaped(std::string& out, const char* s) {
	out.push_back('"');
	if (s != nullptr) {
		for (const unsigned char* p = reinterpret_cast<const unsigned char*>(s); *p; ++p) {
			switch (*p) {
			case '"':  out += "\\\""; break;
			case '\\': out += "\\\\"; break;
			case '\n': out += "\\n"; break;
			case '\r': out += "\\r"; break;
			case '\t': out += "\\t"; break;
			default:
				if (*p >= 0x20) out.push_back(static_cast<char>(*p));
				break;
			}
		}
	}
	out.push_back('"');
}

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

int chiib_luau_caller_location(lua_State* L, char* out_source, size_t source_cap, int* out_line, char* out_name, size_t name_cap) {
	if (out_line != nullptr) *out_line = 0;
	if (out_source != nullptr && source_cap > 0) out_source[0] = '\0';
	if (out_name != nullptr && name_cap > 0) out_name[0] = '\0';
	if (L == nullptr) return 0;
	auto copy_buf = [](char* dst, size_t cap, const char* src) {
		if (dst == nullptr || cap == 0) return;
		if (src == nullptr) src = "";
		size_t n = std::strlen(src);
		if (n >= cap) n = cap - 1;
		if (n > 0) std::memcpy(dst, src, n);
		dst[n] = '\0';
	};
	lua_Debug ar;
	// Level 0 is the current C binding; scan outwards for the first Lua frame
	// with a source line (robust across coroutines and nested C helpers).
	for (int level = 1; level <= 32; ++level) {
		std::memset(&ar, 0, sizeof(ar));
		if (lua_getinfo(L, level, "sln", &ar) == 0) break;
		if (ar.what == nullptr || std::strcmp(ar.what, "Lua") != 0) continue;
		if (ar.currentline <= 0) continue;
		const char* src = ar.source ? ar.source : "";
		if (src[0] == '@' || src[0] == '=') src++;
		copy_buf(out_source, source_cap, src);
		copy_buf(out_name, name_cap, ar.name ? ar.name : "");
		if (out_line != nullptr) *out_line = ar.currentline;
		return 1;
	}
	return 0;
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

void chiib_luau_debug_set_pause_cb(lua_State* L, void (*cb)(lua_State*, void*), void* user) {
	if (L == nullptr) return;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr) return;
	host->on_debug_pause = cb;
	host->debug_pause_user = user;
	lua_callbacks(L)->debugstep = chiib_luau_debugstep;
}

void chiib_luau_debug_set_breakpoints(lua_State* L, const char* source, const int* lines, int count) {
	if (L == nullptr || source == nullptr) return;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr) return;
	std::string key(source);
	if (lines == nullptr || count <= 0) {
		host->breakpoints.erase(key);
	} else {
		std::vector<int> vec(lines, lines + count);
		host->breakpoints[key] = std::move(vec);
	}
	bool active = !host->breakpoints.empty() || host->step_mode != 0;
	lua_callbacks(L)->debugstep = active ? chiib_luau_debugstep : nullptr;
	lua_singlestep(L, active ? 1 : 0);
}

void chiib_luau_debug_resume(lua_State* L, int step_mode) {
	if (L == nullptr) return;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr) return;
	host->step_mode = step_mode;
	if (host->paused_L != nullptr) {
		host->step_depth = chiib_luau_stack_depth(host->paused_L);
	}
	if (step_mode != 0) {
		lua_callbacks(L)->debugstep = chiib_luau_debugstep;
		lua_singlestep(L, 1);
	}
	host->debug_paused = false;
}

int chiib_luau_debug_is_paused(lua_State* L, char* src_buf, size_t src_cap, int* out_line) {
	if (L == nullptr) return 0;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	if (host == nullptr || !host->debug_paused) return 0;
	if (src_buf != nullptr && src_cap > 0) {
		size_t n = host->paused_source.size();
		if (n >= src_cap) n = src_cap - 1;
		std::memcpy(src_buf, host->paused_source.data(), n);
		src_buf[n] = '\0';
	}
	if (out_line != nullptr) *out_line = host->paused_line;
	return 1;
}

size_t chiib_luau_debug_get_stack_json(lua_State* L, char* out_buf, size_t out_cap) {
	if (L == nullptr) return 0;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	lua_State* target = (host != nullptr && host->paused_L != nullptr) ? host->paused_L : L;

	std::string js = "[";
	lua_Debug ar;
	for (int level = 0; lua_getinfo(target, level, "sln", &ar) != 0; ++level) {
		if (level > 0) js.push_back(',');
		const char* src = ar.source ? ar.source : "";
		if (src[0] == '@' || src[0] == '=') src++;
		const char* name = (ar.name && ar.name[0]) ? ar.name : "<chunk>";
		js += "{\"id\":";
		js += std::to_string(level);
		js += ",\"name\":";
		json_append_escaped(js, name);
		js += ",\"source\":";
		json_append_escaped(js, src);
		js += ",\"line\":";
		js += std::to_string(ar.currentline);
		js.push_back('}');
	}
	js.push_back(']');
	if (out_buf != nullptr && out_cap > 0) {
		size_t n = js.size() < out_cap ? js.size() : out_cap;
		std::memcpy(out_buf, js.data(), n);
	}
	return js.size();
}

size_t chiib_luau_debug_get_locals_json(lua_State* L, int level, char* out_buf, size_t out_cap) {
	if (L == nullptr) return 0;
	auto* host = static_cast<Chiib_Luau_Host*>(lua_callbacks(L)->userdata);
	lua_State* target = (host != nullptr && host->paused_L != nullptr) ? host->paused_L : L;

	std::string js = "[";
	bool first = true;
	for (int idx = 1; ; ++idx) {
		const char* name = lua_getlocal(target, level, idx);
		if (name == nullptr) break;
		int t = lua_type(target, -1);
		const char* tname = lua_typename(target, t);
		std::string val_str;
		switch (t) {
		case LUA_TNIL:     val_str = "nil"; break;
		case LUA_TBOOLEAN: val_str = lua_toboolean(target, -1) ? "true" : "false"; break;
		case LUA_TNUMBER: {
			char numbuf[64];
			std::snprintf(numbuf, sizeof(numbuf), "%.14g", lua_tonumber(target, -1));
			val_str = numbuf;
			break;
		}
		case LUA_TSTRING: {
			size_t slen = 0;
			const char* sp = lua_tolstring(target, -1, &slen);
			val_str.assign(sp ? sp : "", slen < 120 ? slen : 120);
			break;
		}
		default:
			val_str = tname ? tname : "value";
			break;
		}
		lua_pop(target, 1);

		if (!first) js.push_back(',');
		first = false;
		js += "{\"name\":";
		json_append_escaped(js, name);
		js += ",\"type\":";
		json_append_escaped(js, tname ? tname : "any");
		js += ",\"value\":";
		json_append_escaped(js, val_str.c_str());
		js.push_back('}');
	}
	js.push_back(']');
	if (out_buf != nullptr && out_cap > 0) {
		size_t n = js.size() < out_cap ? js.size() : out_cap;
		std::memcpy(out_buf, js.data(), n);
	}
	return js.size();
}

} // extern "C"

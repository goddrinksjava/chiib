package luau

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import bind "chiib:bindings"
import plug "chiib:plugin"
import ui "chiib:ui"

// Error_Kind classifies Luau compilation, execution, budget, and policy errors.
Error_Kind :: enum u8 {
	None,
	Compile,
	Runtime,
	OOM,
	Timeout,
	Policy_Denied,
	Invalid_Module,
}

// Error describes a Luau failure. `message` is owned by the module or caller's
// allocator (cloned into `Module_Slot.last_error` and returned by value).
Error :: struct {
	kind:    Error_Kind,
	message: string,
}

// Error_Action selects what `render` does when a Luau module errors.
Error_Action :: enum u8 {
	Return, // unwind scopes and return Error (for isolation / fallback / OTA rollback)
	Panic,  // unwind scopes and panic (Compose-style strict app mode)
}

// Module_Id uniquely identifies a loaded Luau module in a `Runtime`.
Module_Id :: distinct u32

// Module_Kind distinguishes the app-contract entry module (frame/state) from
// helper/library modules that return arbitrary exports.
Module_Kind :: enum u8 { App, Library }

// Custom_Proc allows Odin hosts to expose custom procs or widgets to Luau
// modules via `register_proc`. `ctx` is non-nil when called during `render`.
Custom_Proc :: proc(ctx: ^ui.Context, args: []plug.Value, user: rawptr, allocator: mem.Allocator) -> (plug.Value, string)

// Log_Proc receives `chiib.log(msg)` / `print(...)` output from Luau modules.
Log_Proc :: proc(module_name, message: string, user: rawptr)

@(private)
Custom_Proc_Entry :: struct {
	handler: Custom_Proc,
	user:    rawptr,
}

@(private)
Timer_Entry :: struct {
	module_id:  Module_Id,
	fire_at_ms: i64,
	fn_ref:     c.int,
}

@(private)
Module_Slot :: struct {
	id:             Module_Id,
	namespace:      Namespace_Id,
	name:           string, // canonical module path within the namespace
	kind:           Module_Kind,
	active:         bool,
	loading:        bool,
	generation:     u32,
	policy:         plug.Policy,
	env_ref:        c.int,
	frame_ref:      c.int,
	state_ref:      c.int,
	schema_ref:     c.int,
	migrate_ref:    c.int,
	exports_ref:    c.int,
	last_error_buf: string,
	last_error:     Error,
}

// Image_Resolve_Proc resolves an image path or URL to a GPU `ui.Texture_Id`
// for `ui.image(key, src, opts)` in Luau. Returns `ok = false` while loading.
Image_Resolve_Proc :: proc(src: string, user: rawptr) -> (tex: ui.Texture_Id, w, h: i32, ok: bool)

// Module_Installer mounts an optional Luau global library (such as `wdg`,
// `material3`, `platform`, or `http` from `chiib:luau/std`) onto a Runtime
// during `init`, before the global table is sandboxed.
Module_Installer :: struct {
	install: proc(rt: ^Runtime, user: rawptr),
	user:    rawptr,
}

// Frame_Guard_Mark is an opaque stack-allocated token returned by
// `Frame_Guard.mark` and passed back to `Frame_Guard.unwind`.
Frame_Guard_Mark :: [4]uintptr

// Frame_Guard saves and unwinds external ambient scope state (such as widget
// style scopes) around Luau frame execution and exported calls.
Frame_Guard :: struct {
	mark:   proc(ctx: ^ui.Context, user: rawptr) -> Frame_Guard_Mark,
	unwind: proc(ctx: ^ui.Context, mark: Frame_Guard_Mark, user: rawptr),
	user:   rawptr,
}

// Drain_Hook runs before each frame for an active module to deliver background
// completions (e.g. async HTTP callbacks). Return ok == false on a Lua error.
Drain_Hook :: struct {
	drain: proc(rt: ^Runtime, ctx: ^ui.Context, mod_id: Module_Id, generation: u32, budget_us: u32, user: rawptr) -> (ok: bool, kind: Error_Kind, msg: string),
	user:  rawptr,
}

// Destroy_Hook runs during `destroy` before `close(rt.L)` so optional modules
// can unref Lua callbacks and free module-owned state.
Destroy_Hook :: struct {
	destroy: proc(rt: ^Runtime, user: rawptr),
	user:    rawptr,
}

// Config configures a Luau `Runtime`. Zero values pick safe defaults
// (16 MiB memory cap, 16 ms default per-frame CPU budget).
Config :: struct {
	max_memory_bytes:        u64, // 0 -> 16 MiB
	default_frame_budget_us: u32, // 0 -> 16,000 us
	plugins:                 ^plug.Registry,
	bindings:                ^bind.Registry,
	builtin_bindings:        bind.Registry,
	modules:                 []Module_Installer,
	on_log:                  Log_Proc,
	log_user:                rawptr,
	resolve_image:           Image_Resolve_Proc,
	image_user:              rawptr,
}

// Runtime owns a Luau VM, loaded modules, registered Odin procs, and timers.
Runtime :: struct {
	L:                       ^Lua_State,
	allocator:               mem.Allocator,
	default_frame_budget_us: u32,
	plugins:                 ^plug.Registry,
	bindings:                ^bind.Registry,
	builtin_bindings:        bind.Registry,
	on_log:                  Log_Proc,
	log_user:                rawptr,
	resolve_image:           Image_Resolve_Proc,
	image_user:              rawptr,

	modules:      [dynamic]^Module_Slot,
	namespaces:   [dynamic]^Namespace_Slot,
	next_mod_id:  u32,
	next_namespace_id: Namespace_Id,
	load_ctx:     ^Load_Context,
	script_loader:     Script_Loader_Proc,
	script_loader_user: rawptr,
	custom_procs: map[string]Custom_Proc_Entry,
	timers:       [dynamic]Timer_Entry,
	loc_intern:   map[string]bool, // stable Lua source/procedure strings for Source_Code_Location

	frame_guards:  [dynamic]Frame_Guard,
	drain_hooks:   [dynamic]Drain_Hook,
	destroy_hooks: [dynamic]Destroy_Hook,

	// Transient widget states owned per-key via shared chiib:bindings.State_Store.
	states:       bind.State_Store,
	vlists:       map[u64]ui.VList_State,
	vgrids:       map[u64]ui.VGrid_State,

	// Bound only during render / module load so C callbacks can reach context.
	active_ctx:   ^ui.Context,
	active_mod:   ^Module_Slot,
	host_context: runtime.Context,
}

// Built-in Luau helper for `chiib.schema`: exact hot-reload state migration
// supporting nullable fields, empty arrays, unions, nested objects, and defaults.
@(private = "file")
CHIIB_SCHEMA_LUAU :: `
local s = {}

function s.number(def) return { _kind = "number", default = def or 0 } end
function s.string(def) return { _kind = "string", default = def or "" } end
function s.boolean(def) return { _kind = "boolean", default = (def == true) } end
function s.nullable(inner, def) return { _kind = "nullable", inner = inner, default = def } end
function s.array(elem, def) return { _kind = "array", elem = elem, default = def } end
function s.object(fields) return { _kind = "object", fields = fields } end
function s.union(...)
	local variants = { ... }
	return { _kind = "union", variants = variants, default = variants[1] and variants[1].default }
end

local function validate_schema(schema, path)
	if type(schema) ~= "table" then
		error("chiib.schema: expected a schema at " .. path .. " (use chiib.schema.object/array/number/...)", 3)
	end
	local k = schema._kind
	if k == "number" or k == "string" or k == "boolean" then
		return
	elseif k == "nullable" then
		validate_schema(schema.inner, path)
	elseif k == "array" then
		validate_schema(schema.elem, path .. "[]")
	elseif k == "object" then
		if type(schema.fields) ~= "table" then
			error("chiib.schema: object schema at " .. path .. " is missing fields", 3)
		end
		for fk, fs in pairs(schema.fields) do
			validate_schema(fs, path .. "." .. tostring(fk))
		end
	elseif k == "union" then
		if type(schema.variants) ~= "table" or #schema.variants == 0 then
			error("chiib.schema: union schema at " .. path .. " has no variants", 3)
		end
		for i, v in ipairs(schema.variants) do
			validate_schema(v, path .. "[" .. tostring(i) .. "]")
		end
	elseif k == nil then
		error("chiib.schema: table at " .. path .. " is not a schema; wrap object fields in chiib.schema.object({...})", 3)
	else
		error("chiib.schema: unknown schema kind '" .. tostring(k) .. "' at " .. path, 3)
	end
end

local function make_default(schema)
	if type(schema) ~= "table" then return nil end
	local k = schema._kind
	if k == "number" or k == "string" or k == "boolean" then
		return schema.default
	elseif k == "nullable" then
		return schema.default
	elseif k == "array" then
		if type(schema.default) == "table" then
			local copy = {}
			for i, v in ipairs(schema.default) do copy[i] = v end
			return copy
		end
		return {}
	elseif k == "object" then
		local out = {}
		for fk, fs in pairs(schema.fields) do
			out[fk] = make_default(fs)
		end
		return out
	elseif k == "union" then
		if schema.variants[1] then return make_default(schema.variants[1]) end
		return nil
	end
	return nil
end

local function matches(schema, val)
	if type(schema) ~= "table" then return false end
	local k = schema._kind
	if k == "number" then return type(val) == "number" end
	if k == "string" then return type(val) == "string" end
	if k == "boolean" then return type(val) == "boolean" end
	if k == "nullable" then return val == nil or matches(schema.inner, val) end
	if k == "array" then return type(val) == "table" end
	if k == "object" then return type(val) == "table" end
	if k == "union" then
		for _, v in ipairs(schema.variants) do
			if matches(v, val) then return true end
		end
		return false
	end
	return false
end

local function migrate_value(schema, old_val)
	if type(schema) ~= "table" then return old_val end
	local k = schema._kind
	if k == "number" or k == "string" or k == "boolean" then
		if type(old_val) == k then return old_val end
		return schema.default
	elseif k == "nullable" then
		if old_val == nil then return nil end
		if matches(schema.inner, old_val) then return migrate_value(schema.inner, old_val) end
		return schema.default
	elseif k == "array" then
		if type(old_val) ~= "table" then return make_default(schema) end
		local out = {}
		for i, item in ipairs(old_val) do
			out[i] = migrate_value(schema.elem, item)
		end
		return out
	elseif k == "object" then
		local out = {}
		local src = (type(old_val) == "table") and old_val or {}
		for fk, fs in pairs(schema.fields) do
			if src[fk] ~= nil then
				out[fk] = migrate_value(fs, src[fk])
			else
				out[fk] = make_default(fs)
			end
		end
		return out
	elseif k == "union" then
		for _, v in ipairs(schema.variants) do
			if matches(v, old_val) then return migrate_value(v, old_val) end
		end
		return make_default(schema)
	end
	return old_val
end

function s.default(schema)
	validate_schema(schema, "schema")
	return make_default(schema)
end

function s.migrate(schema, old_value)
	validate_schema(schema, "schema")
	return migrate_value(schema, old_value)
end

local function clone_value(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, val in pairs(v) do out[k] = clone_value(val) end
	return out
end

local function is_array(t)
	local n = #t
	if n == 0 then return false end
	local count = 0
	for _ in pairs(t) do count += 1 end
	return count == n
end

local function merge_defaults(old, defaults)
	if type(defaults) ~= "table" then return clone_value(defaults) end
	if type(old) ~= "table" then return clone_value(defaults) end
	if is_array(defaults) then
		if is_array(old) or next(old) == nil then return old end
		return clone_value(defaults)
	end
	for k, dval in pairs(defaults) do
		local oval = old[k]
		if oval == nil then
			old[k] = clone_value(dval)
		elseif type(oval) == "table" and type(dval) == "table" then
			old[k] = merge_defaults(oval, dval)
		elseif type(oval) ~= type(dval) then
			old[k] = clone_value(dval)
		end
	end
	return old
end

function s.merge_defaults(old, defaults)
	return merge_defaults(old, defaults)
end

return s
`

// init initializes a Luau `Runtime` with the given `cfg` and registers built-in
// `ui`, `plugin`, `json`, `task`, and `chiib` libraries, plus any opt-in
// `cfg.modules` (such as `chiib:luau/std`).
init :: proc(rt: ^Runtime, cfg: Config = {}, allocator := context.allocator) -> bool {
	rt.allocator = allocator
	rt.host_context = context
	rt.default_frame_budget_us = cfg.default_frame_budget_us > 0 ? cfg.default_frame_budget_us : 16_000
	rt.plugins = cfg.plugins
	rt.bindings = cfg.bindings
	bind.registry_init(&rt.builtin_bindings, rt.allocator)
	rt.on_log = cfg.on_log
	rt.log_user = cfg.log_user
	rt.resolve_image = cfg.resolve_image
	rt.image_user = cfg.image_user
	rt.next_mod_id = 1
	rt.modules = make([dynamic]^Module_Slot, 0, 8, allocator)
	rt.namespaces = make([dynamic]^Namespace_Slot, 0, 4, allocator)
	rt.custom_procs = make(map[string]Custom_Proc_Entry, 8, allocator)
	rt.loc_intern = make(map[string]bool, 8, allocator)
	rt.timers = make([dynamic]Timer_Entry, 0, 8, allocator)
	rt.frame_guards = make([dynamic]Frame_Guard, 0, 4, allocator)
	rt.drain_hooks = make([dynamic]Drain_Hook, 0, 4, allocator)
	rt.destroy_hooks = make([dynamic]Destroy_Hook, 0, 4, allocator)
	bind.state_store_init(&rt.states, allocator)
	rt.vlists = make(map[u64]ui.VList_State, 4, allocator)
	rt.vgrids = make(map[u64]ui.VGrid_State, 4, allocator)

	max_mem := cfg.max_memory_bytes > 0 ? cfg.max_memory_bytes : 16 * 1024 * 1024
	rt.L = open(c.size_t(max_mem))
	if rt.L == nil { return false }
	set_app_userdata(rt.L, rt)

	register_ui_bindings(rt)
	register_capability_bindings(rt)
	register_binding_modules(rt)
	install_schema_library(rt)
	for m in cfg.modules {
		if m.install != nil { m.install(rt, m.user) }
	}
	sandbox(rt.L)
	return true
}

// destroy frees the Luau VM, all loaded modules, timers, and transient widget states.
destroy :: proc(rt: ^Runtime) {
	if rt == nil { return }
	for i := len(rt.destroy_hooks) - 1; i >= 0; i -= 1 {
		h := rt.destroy_hooks[i]
		if h.destroy != nil { h.destroy(rt, h.user) }
	}
	delete(rt.destroy_hooks)
	delete(rt.drain_hooks)
	delete(rt.frame_guards)
	for m in rt.modules {
		destroy_module_slot(rt, m)
	}
	delete(rt.modules)
	for ns in rt.namespaces {
		destroy_namespace_slot(rt, ns)
	}
	delete(rt.namespaces)
	for t in rt.timers {
		if rt.L != nil && t.fn_ref != LUA_NOREF { unref(rt.L, t.fn_ref) }
	}
	delete(rt.timers)
	for k in rt.custom_procs { delete(k, rt.allocator) }
	delete(rt.custom_procs)
	for k in rt.loc_intern { delete(k, rt.allocator) }
	delete(rt.loc_intern)
	bind.state_store_destroy(&rt.states)
	bind.registry_destroy(&rt.builtin_bindings)
	for _, &vl in rt.vlists { ui.vlist_free(&vl) }
	delete(rt.vlists)
	delete(rt.vgrids)
	if rt.L != nil {
		close(rt.L)
		rt.L = nil
	}
}

// add_frame_guard registers an external scope guard unwound around Luau frames.
add_frame_guard :: proc(rt: ^Runtime, guard: Frame_Guard) {
	if rt == nil || guard.mark == nil || guard.unwind == nil { return }
	append(&rt.frame_guards, guard)
}

// add_drain_hook registers a per-frame completion drain hook for optional modules.
add_drain_hook :: proc(rt: ^Runtime, hook: Drain_Hook) {
	if rt == nil || hook.drain == nil { return }
	append(&rt.drain_hooks, hook)
}

// add_destroy_hook registers a teardown hook invoked before `close(rt.L)`.
add_destroy_hook :: proc(rt: ^Runtime, hook: Destroy_Hook) {
	if rt == nil || hook.destroy == nil { return }
	append(&rt.destroy_hooks, hook)
}

// eval_builtin_chunk compiles and executes a trusted Luau helper chunk during
// module installation (before `sandbox`).
eval_builtin_chunk :: proc(rt: ^Runtime, chunk_name: cstring, src: string) -> bool {
	if rt == nil || rt.L == nil { return false }
	L := rt.L
	bc_len: c.size_t = 0
	bc := compile(raw_data(src), c.size_t(len(src)), 2, &bc_len)
	if bc == nil { return false }
	defer free_bytecode(bc)
	if load(L, chunk_name, bc, bc_len, 0) != LUA_OK {
		lua_pop(L, 1)
		return false
	}
	if pcall(L, 0, 0) != LUA_OK {
		lua_pop(L, 1)
		return false
	}
	return true
}

@(private)
save_frame_guards :: proc(rt: ^Runtime, ctx: ^ui.Context, marks: []Frame_Guard_Mark) -> int {
	if rt == nil || ctx == nil { return 0 }
	n := min(len(rt.frame_guards), len(marks))
	for i in 0 ..< n {
		marks[i] = rt.frame_guards[i].mark(ctx, rt.frame_guards[i].user)
	}
	return n
}

@(private)
unwind_frame_guards :: proc(rt: ^Runtime, ctx: ^ui.Context, marks: []Frame_Guard_Mark, count: int) {
	if rt == nil || ctx == nil { return }
	for i := count - 1; i >= 0; i -= 1 {
		rt.frame_guards[i].unwind(ctx, marks[i], rt.frame_guards[i].user)
	}
}

// memory_bytes returns the current Luau VM heap allocation in bytes.
memory_bytes_used :: proc(rt: ^Runtime) -> u64 {
	if rt == nil || rt.L == nil { return 0 }
	return u64(memory_bytes(rt.L))
}

// register_proc exposes an Odin procedure or custom widget to Luau scripts as
// `chiib.call(name, ...)`.
register_proc :: proc(rt: ^Runtime, name: string, handler: Custom_Proc, user: rawptr = nil) {
	if _, exists := rt.custom_procs[name]; exists {
		rt.custom_procs[name] = Custom_Proc_Entry{handler = handler, user = user}
		return
	}
	rt.custom_procs[strings.clone(name, rt.allocator)] = Custom_Proc_Entry{handler = handler, user = user}
}

@(private = "file")
install_schema_library :: proc(rt: ^Runtime) {
	L := rt.L
	src := CHIIB_SCHEMA_LUAU
	bc_len: c.size_t = 0
	bc := compile(raw_data(src), c.size_t(len(src)), 2, &bc_len)
	if bc == nil { return }
	defer free_bytecode(bc)
	if load(L, "=chiib_schema", bc, bc_len, 0) != LUA_OK {
		lua_pop(L, 1)
		return
	}
	if pcall(L, 0, 1) != LUA_OK {
		lua_pop(L, 1)
		return
	}
	// Attach as chiib.schema
	getglobal(L, "chiib")
	if type(L, -1) == LUA_TTABLE {
		pushvalue(L, -2)
		setfield(L, -2, "schema")
	}
	lua_pop(L, 2)
}

@(private = "package")
release_module_refs :: proc(rt: ^Runtime, m: ^Module_Slot) {
	if rt.L == nil { return }
	if m.env_ref != LUA_NOREF && m.env_ref != 0 { unref(rt.L, m.env_ref); m.env_ref = LUA_NOREF }
	if m.frame_ref != LUA_NOREF && m.frame_ref != 0 { unref(rt.L, m.frame_ref); m.frame_ref = LUA_NOREF }
	if m.state_ref != LUA_NOREF && m.state_ref != 0 { unref(rt.L, m.state_ref); m.state_ref = LUA_NOREF }
	if m.schema_ref != LUA_NOREF && m.schema_ref != 0 { unref(rt.L, m.schema_ref); m.schema_ref = LUA_NOREF }
	if m.migrate_ref != LUA_NOREF && m.migrate_ref != 0 { unref(rt.L, m.migrate_ref); m.migrate_ref = LUA_NOREF }
	if m.exports_ref != LUA_NOREF && m.exports_ref != 0 { unref(rt.L, m.exports_ref); m.exports_ref = LUA_NOREF }
}

@(private = "package")
find_module :: proc(rt: ^Runtime, id: Module_Id) -> ^Module_Slot {
	for m in rt.modules {
		if m.id == id && m.active { return m }
	}
	return nil
}

@(private = "file")
set_module_error :: proc(rt: ^Runtime, m: ^Module_Slot, kind: Error_Kind, msg: string) -> Error {
	delete(m.last_error_buf, rt.allocator)
	m.last_error_buf = strings.clone(msg, rt.allocator)
	m.last_error = Error{kind = kind, message = m.last_error_buf}
	return m.last_error
}

@(private)
classify_lua_error :: proc(L: ^Lua_State, status: c.int) -> Error_Kind {
	if oom_tripped(L) != 0 || status == LUA_ERRMEM { return .OOM }
	if timed_out(L) != 0 { return .Timeout }
	return .Runtime
}

// Compile and evaluate a module chunk into a fresh sandboxed environment table.
// On success pushes: env_table, module_value (2 values on stack).
@(private = "package")
eval_module_chunk :: proc(
	rt: ^Runtime,
	ns: ^Namespace_Slot,
	name, source: string,
	budget_us: u32,
	require_frame: bool,
) -> (ok: bool, err_kind: Error_Kind, err_msg: string) {
	L := rt.L
	bc_len: c.size_t = 0
	bc := compile(raw_data(source), c.size_t(len(source)), 2, &bc_len)
	if bc == nil {
		return false, .Compile, "luau compile failed (OOM)"
	}
	defer free_bytecode(bc)

	push_module_env(rt, ns, name)

	chunk_cstr := fmt.ctprintf("=%s", name)
	reset_flags(L)
	if load(L, chunk_cstr, bc, bc_len, -1) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 2) // error + env
		return false, .Compile, msg
	}

	set_deadline_us(L, budget_us)
	status := pcall(L, 0, 1)
	clear_deadline(L)
	if status != LUA_OK {
		kind := classify_lua_error(L, status)
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 2) // error + env
		return false, kind, msg
	}
	if !require_frame {
		return true, .None, "" // env, module_value
	}
	if type(L, -1) != LUA_TTABLE {
		lua_pop(L, 2)
		return false, .Invalid_Module, "luau module must return a table with at least a `frame` function"
	}
	getfield(L, -1, "frame")
	if type(L, -1) != LUA_TFUNCTION {
		lua_pop(L, 3)
		return false, .Invalid_Module, "luau module table missing `frame(state)` function"
	}
	lua_pop(L, 1) // pop frame check; leave env, mod_table on stack
	return true, .None, ""
}

// create_app_module evaluates an app-contract module in `ns`, initializes its
// state, and appends it as an active module. Used by mount_namespace and the
// low-level load_module wrapper.
@(private = "package")
create_app_module :: proc(
	rt: ^Runtime,
	ns: ^Namespace_Slot,
	path, source: string,
	policy: plug.Policy,
) -> (slot: ^Module_Slot, err: Error, ok: bool) {
	if rt == nil || ns == nil { return nil, Error{kind = .Invalid_Module, message = "nil runtime or namespace"}, false }
	L := rt.L
	budget := policy.frame_cpu_budget_us > 0 ? policy.frame_cpu_budget_us : rt.default_frame_budget_us
	slot = new(Module_Slot, rt.allocator)
	slot^ = Module_Slot{
		id          = Module_Id(rt.next_mod_id),
		namespace   = ns.id,
		name        = strings.clone(path, rt.allocator),
		kind        = .App,
		active      = false,
		generation  = 1,
		policy      = clone_policy(policy, rt.allocator),
		env_ref     = LUA_NOREF,
		frame_ref   = LUA_NOREF,
		state_ref   = LUA_NOREF,
		schema_ref  = LUA_NOREF,
		migrate_ref = LUA_NOREF,
		exports_ref = LUA_NOREF,
	}
	rt.next_mod_id += 1

	prev_mod := rt.active_mod
	prev_ctx := rt.active_ctx
	rt.active_mod = slot
	rt.active_ctx = nil
	defer {
		rt.active_mod = prev_mod
		rt.active_ctx = prev_ctx
	}

	eok, ekind, emsg := eval_module_chunk(rt, ns, slot.name, source, budget, true)
	if !eok {
		destroy_module_slot(rt, slot)
		return nil, Error{kind = ekind, message = strings.clone(emsg, context.temp_allocator)}, false
	}
	// Stack: env (-2), mod_table (-1)
	slot.env_ref = ref(L, -2)
	getfield(L, -1, "frame")
	slot.frame_ref = ref(L, -1)
	lua_pop(L, 1)

	getfield(L, -1, "schema")
	if type(L, -1) == LUA_TTABLE { slot.schema_ref = ref(L, -1) }
	lua_pop(L, 1)

	getfield(L, -1, "migrate")
	if type(L, -1) == LUA_TFUNCTION { slot.migrate_ref = ref(L, -1) }
	lua_pop(L, 1)

	// Initialize state: prefer init(), else schema default, else empty table.
	getfield(L, -1, "init")
	if type(L, -1) == LUA_TFUNCTION {
		set_deadline_us(L, budget)
		st := pcall(L, 0, 1)
		clear_deadline(L)
		if st != LUA_OK {
			kind := classify_lua_error(L, st)
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 3) // err + mod_table + env
			destroy_module_slot(rt, slot)
			return nil, Error{kind = kind, message = msg}, false
		}
		slot.state_ref = ref(L, -1)
		lua_pop(L, 1)
	} else {
		lua_pop(L, 1)
		if slot.schema_ref != LUA_NOREF {
			getglobal(L, "chiib")
			getfield(L, -1, "schema")
			getfield(L, -1, "default")
			getref(L, slot.schema_ref)
			set_deadline_us(L, budget)
			st := pcall(L, 1, 1)
			clear_deadline(L)
			if st != LUA_OK {
				kind := classify_lua_error(L, st)
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 3) // err + schema + chiib
				lua_pop(L, 2) // mod_table + env
				destroy_module_slot(rt, slot)
				return nil, Error{kind = kind, message = msg}, false
			}
			slot.state_ref = ref(L, -1)
			lua_pop(L, 3) // result + schema + chiib
		}
		if slot.state_ref == LUA_NOREF {
			createtable(L, 0, 0)
			slot.state_ref = ref(L, -1)
			lua_pop(L, 1)
		}
	}

	lua_pop(L, 2) // mod_table + env
	slot.active = true
	append(&rt.modules, slot)
	return slot, {}, true
}

// load_module compiles and initializes a Luau module with the given `policy`.
// The script must return a table `{ frame = function(state) ... end }` and may
// optionally provide `init = function() -> state`, `schema = chiib.schema...`,
// and `migrate = function(old_state, defaults) -> state`.
load_module :: proc(rt: ^Runtime, name, source: string, policy: plug.Policy = {}) -> (Module_Id, Error) {
	if rt == nil { return 0, Error{kind = .Invalid_Module, message = "nil runtime"} }
	norm, nok := normalize_script_name(name)
	if !nok { return 0, Error{kind = .Invalid_Module, message = "invalid module path"} }
	sb := app_sandbox()
	sb.policy = policy
	rt.next_namespace_id += 1
	ns_name := fmt.tprintf("module:%d", u32(rt.next_namespace_id))
	ns_id, merr := mount_namespace(rt, Namespace_Config{
		name    = ns_name,
		entry   = norm,
		scripts = []Script_File{{name = norm, source = source}},
		sandbox = sb,
	})
	if merr.kind != .None { return 0, merr }
	ns := find_namespace(rt, ns_id)
	if ns == nil || ns.entry_id == 0 { return 0, Error{kind = .Invalid_Module, message = "module load failed"} }
	return ns.entry_id, {}
}

// reload_app_module compiles `source` and atomically swaps it into app module
// `m`, migrating state. Used by legacy reload_module and namespace reload.
@(private = "package")
reload_app_module :: proc(rt: ^Runtime, m: ^Module_Slot, source: string, reset_state: bool) -> Error {
	if rt == nil || m == nil { return Error{kind = .Invalid_Module, message = "unknown module id"} }
	L := rt.L
	ns := find_namespace(rt, m.namespace)
	budget := m.policy.frame_cpu_budget_us > 0 ? m.policy.frame_cpu_budget_us : rt.default_frame_budget_us

	prev_mod := rt.active_mod
	prev_ctx := rt.active_ctx
	rt.active_mod = m
	rt.active_ctx = nil
	defer {
		rt.active_mod = prev_mod
		rt.active_ctx = prev_ctx
	}

	ok, ekind, emsg := eval_module_chunk(rt, ns, m.name, source, budget, true)
	if !ok {
		return set_module_error(rt, m, ekind, emsg)
	}
	// Stack: new_env (-2), new_mod (-1)
	new_env_ref := ref(L, -2)
	getfield(L, -1, "frame")
	new_frame_ref := ref(L, -1)
	lua_pop(L, 1)

	new_schema_ref := LUA_NOREF
	getfield(L, -1, "schema")
	if type(L, -1) == LUA_TTABLE { new_schema_ref = ref(L, -1) }
	lua_pop(L, 1)

	new_migrate_ref := LUA_NOREF
	getfield(L, -1, "migrate")
	if type(L, -1) == LUA_TFUNCTION { new_migrate_ref = ref(L, -1) }
	lua_pop(L, 1)

	// Compute new defaults from init() if present.
	new_defaults_ref := LUA_NOREF
	getfield(L, -1, "init")
	if type(L, -1) == LUA_TFUNCTION {
		set_deadline_us(L, budget)
		st := pcall(L, 0, 1)
		clear_deadline(L)
		if st != LUA_OK {
			kind := classify_lua_error(L, st)
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 3) // err + new_mod + new_env
			unref(L, new_env_ref)
			unref(L, new_frame_ref)
			if new_schema_ref != LUA_NOREF { unref(L, new_schema_ref) }
			if new_migrate_ref != LUA_NOREF { unref(L, new_migrate_ref) }
			return set_module_error(rt, m, kind, msg)
		}
		new_defaults_ref = ref(L, -1)
		lua_pop(L, 1)
	} else {
		lua_pop(L, 1)
	}

	// Migrate old state into new state. Failure rolls back to the live module.
	new_state_ref := LUA_NOREF
	derived_defaults_ref := LUA_NOREF
	if reset_state {
		// Discard old state; start from init defaults, schema defaults, or {}.
		if new_defaults_ref != LUA_NOREF {
			new_state_ref = new_defaults_ref
			new_defaults_ref = LUA_NOREF
		} else if new_schema_ref != LUA_NOREF {
			getglobal(L, "chiib")
			getfield(L, -1, "schema")
			getfield(L, -1, "default")
			getref(L, new_schema_ref)
			set_deadline_us(L, budget)
			st := pcall(L, 1, 1)
			clear_deadline(L)
			if st != LUA_OK {
				kind := classify_lua_error(L, st)
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 3) // err + schema + chiib
				lua_pop(L, 2) // new_mod + new_env
				unref(L, new_env_ref)
				unref(L, new_frame_ref)
				unref(L, new_schema_ref)
				if new_migrate_ref != LUA_NOREF { unref(L, new_migrate_ref) }
				return set_module_error(rt, m, kind, msg)
			}
			new_state_ref = ref(L, -1)
			lua_pop(L, 3) // result + schema + chiib
		} else {
			createtable(L, 0, 0)
			new_state_ref = ref(L, -1)
			lua_pop(L, 1)
		}
	} else if new_migrate_ref != LUA_NOREF {
		// Custom migrate(old, defaults) overrides schema migration and merging.
		migrate_defaults_ref := new_defaults_ref
		if migrate_defaults_ref == LUA_NOREF && new_schema_ref != LUA_NOREF {
			getglobal(L, "chiib")
			getfield(L, -1, "schema")
			getfield(L, -1, "default")
			getref(L, new_schema_ref)
			set_deadline_us(L, budget)
			st := pcall(L, 1, 1)
			clear_deadline(L)
			if st != LUA_OK {
				kind := classify_lua_error(L, st)
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 3) // err + schema + chiib
				lua_pop(L, 2) // new_mod + new_env
				unref(L, new_env_ref)
				unref(L, new_frame_ref)
				unref(L, new_schema_ref)
				unref(L, new_migrate_ref)
				return set_module_error(rt, m, kind, msg)
			}
			derived_defaults_ref = ref(L, -1)
			lua_pop(L, 3) // result + schema + chiib
			migrate_defaults_ref = derived_defaults_ref
		}
		getref(L, new_migrate_ref)
		getref(L, m.state_ref)
		if migrate_defaults_ref != LUA_NOREF { getref(L, migrate_defaults_ref) } else { pushnil(L) }
		set_deadline_us(L, budget)
		st := pcall(L, 2, 1)
		clear_deadline(L)
		if st != LUA_OK {
			kind := classify_lua_error(L, st)
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1) // err
			lua_pop(L, 2) // new_mod + new_env
			unref(L, new_env_ref)
			unref(L, new_frame_ref)
			unref(L, new_schema_ref)
			unref(L, new_migrate_ref)
			if new_defaults_ref != LUA_NOREF { unref(L, new_defaults_ref) }
			if derived_defaults_ref != LUA_NOREF { unref(L, derived_defaults_ref) }
			return set_module_error(rt, m, kind, msg)
		}
		new_state_ref = ref(L, -1)
		lua_pop(L, 1)
		if derived_defaults_ref != LUA_NOREF { unref(L, derived_defaults_ref) }
	} else if new_schema_ref != LUA_NOREF {
		getglobal(L, "chiib")
		getfield(L, -1, "schema")
		getfield(L, -1, "migrate")
		getref(L, new_schema_ref)
		getref(L, m.state_ref)
		set_deadline_us(L, budget)
		st := pcall(L, 2, 1)
		clear_deadline(L)
		if st != LUA_OK {
			kind := classify_lua_error(L, st)
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 3) // err + schema + chiib
			lua_pop(L, 2) // new_mod + new_env
			unref(L, new_env_ref)
			unref(L, new_frame_ref)
			unref(L, new_schema_ref)
			if new_migrate_ref != LUA_NOREF { unref(L, new_migrate_ref) }
			if new_defaults_ref != LUA_NOREF { unref(L, new_defaults_ref) }
			return set_module_error(rt, m, kind, msg)
		}
		new_state_ref = ref(L, -1)
		lua_pop(L, 3) // result + schema + chiib
	} else if new_defaults_ref != LUA_NOREF {
		// Recursive default-filling merge: preserve existing values/arrays,
		// add newly introduced fields from init(), heal scalar type changes.
		getglobal(L, "chiib")
		getfield(L, -1, "schema")
		getfield(L, -1, "merge_defaults")
		getref(L, m.state_ref)
		getref(L, new_defaults_ref)
		set_deadline_us(L, budget)
		st := pcall(L, 2, 1)
		clear_deadline(L)
		if st != LUA_OK {
			kind := classify_lua_error(L, st)
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 3) // err + schema + chiib
			lua_pop(L, 2) // new_mod + new_env
			unref(L, new_env_ref)
			unref(L, new_frame_ref)
			if new_schema_ref != LUA_NOREF { unref(L, new_schema_ref) }
			if new_migrate_ref != LUA_NOREF { unref(L, new_migrate_ref) }
			if new_defaults_ref != LUA_NOREF { unref(L, new_defaults_ref) }
			return set_module_error(rt, m, kind, msg)
		}
		new_state_ref = ref(L, -1)
		lua_pop(L, 3) // result + schema + chiib
	} else {
		// Preserve old state directly.
		getref(L, m.state_ref)
		new_state_ref = ref(L, -1)
		lua_pop(L, 1)
	}

	if new_defaults_ref != LUA_NOREF { unref(L, new_defaults_ref) }
	lua_pop(L, 2) // new_mod + new_env

	// Cancel pending timers belonging to the old generation.
	for i := len(rt.timers) - 1; i >= 0; i -= 1 {
		if rt.timers[i].module_id == m.id {
			unref(L, rt.timers[i].fn_ref)
			ordered_remove(&rt.timers, i)
		}
	}

	// Atomic swap.
	release_module_refs(rt, m)
	m.env_ref = new_env_ref
	m.frame_ref = new_frame_ref
	m.state_ref = new_state_ref
	m.schema_ref = new_schema_ref
	m.migrate_ref = new_migrate_ref
	m.generation += 1
	m.last_error = {}
	return {}
}

// reload_module reloads a single app module by id (legacy single-module API).
reload_module :: proc(rt: ^Runtime, id: Module_Id, source: string, reset_state := false) -> Error {
	m := find_module(rt, id)
	if m == nil { return Error{kind = .Invalid_Module, message = "unknown module id"} }
	rerr := reload_app_module(rt, m, source, reset_state)
	if rerr.kind != .None { return rerr }
	if ns := find_namespace(rt, m.namespace); ns != nil {
		// Keep the namespace's source map in sync for subsequent require/lookup.
		if _, exists := ns.scripts[m.name]; exists {
			old_src := ns.scripts[m.name]
			ns.scripts[m.name] = strings.clone(source, rt.allocator)
			delete(old_src, rt.allocator)
		} else {
			ns.scripts[strings.clone(m.name, rt.allocator)] = strings.clone(source, rt.allocator)
		}
	}
	return {}
}

// render executes module `id`'s `frame(state)` inside `ctx`, firing any due
// timers and scheduling `ui.wake` for future timers (0 Hz when idle).
// Always unwinds leaked `ui` and `widgets` scopes on error; if `action == .Panic`,
// panics after unwinding.
render :: proc(rt: ^Runtime, ctx: ^ui.Context, id: Module_Id, action: Error_Action = .Return) -> Error {
	m := find_module(rt, id)
	if m == nil { return Error{kind = .Invalid_Module, message = "unknown module id"} }
	L := rt.L
	budget := m.policy.frame_cpu_budget_us > 0 ? m.policy.frame_cpu_budget_us : rt.default_frame_budget_us

	ui_mark := ui.scope_mark(ctx)
	guard_marks: [8]Frame_Guard_Mark
	guard_n := save_frame_guards(rt, ctx, guard_marks[:])

	prev_ctx := rt.active_ctx
	prev_mod := rt.active_mod
	prev_host_ctx := rt.host_context
	rt.active_ctx = ctx
	rt.active_mod = m
	rt.host_context = context
	defer {
		rt.active_ctx = prev_ctx
		rt.active_mod = prev_mod
		rt.host_context = prev_host_ctx
	}

	// Fire due timers for this module and schedule ui.wake for the nearest future one.
	next_wake: i64 = -1
	for i := len(rt.timers) - 1; i >= 0; i -= 1 {
		tm := rt.timers[i]
		if tm.module_id != id { continue }
		if ctx.now_ms >= tm.fire_at_ms {
			fn_ref := tm.fn_ref
			ordered_remove(&rt.timers, i)
			getref(L, fn_ref)
			unref(L, fn_ref)
			getref(L, m.state_ref)
			reset_flags(L)
			set_deadline_us(L, budget)
			st := pcall(L, 1, 0)
			clear_deadline(L)
			if st != LUA_OK {
				kind := classify_lua_error(L, st)
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				ui.scope_unwind(ctx, ui_mark)
				unwind_frame_guards(rt, ctx, guard_marks[:], guard_n)
				err := set_module_error(rt, m, kind, msg)
				if action == .Panic { panic(err.message) }
				return err
			}
		} else if next_wake < 0 || tm.fire_at_ms < next_wake {
			next_wake = tm.fire_at_ms
		}
	}
	if next_wake >= 0 {
		ui.wake(ctx, next_wake)
	}

	// Drain optional module background completions (e.g. HTTP).
	for dh in rt.drain_hooks {
		if h_ok, h_kind, h_msg := dh.drain(rt, ctx, m.id, m.generation, budget, dh.user); !h_ok {
			ui.scope_unwind(ctx, ui_mark)
			unwind_frame_guards(rt, ctx, guard_marks[:], guard_n)
			err := set_module_error(rt, m, h_kind, h_msg)
			if action == .Panic { panic(err.message) }
			return err
		}
	}

	// Invoke frame(state).
	getref(L, m.frame_ref)
	getref(L, m.state_ref)
	reset_flags(L)
	set_deadline_us(L, budget)
	status := pcall(L, 1, 0)
	clear_deadline(L)

	if status != LUA_OK {
		kind := classify_lua_error(L, status)
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		ui.scope_unwind(ctx, ui_mark)
		unwind_frame_guards(rt, ctx, guard_marks[:], guard_n)
		err := set_module_error(rt, m, kind, msg)
		if action == .Panic { panic(err.message) }
		return err
	}

	// Unwind any scopes accidentally left open by a non-throwing script.
	ui.scope_unwind(ctx, ui_mark)
	unwind_frame_guards(rt, ctx, guard_marks[:], guard_n)

	gc_step(L, 4)
	m.last_error = {}
	return {}
}

// step_headless pumps due timers (`task.delay`) and registered `drain_hooks`
// for `id` without requiring a `ui.Context` or invoking `frame(state)`.
// Used by headless background job runners (`luau_std.run_bg_job`).
step_headless :: proc(rt: ^Runtime, id: Module_Id, now_ms: i64) -> Error {
	if rt == nil || rt.L == nil {
		return Error{kind = .Runtime, message = "runtime not initialized"}
	}
	m := find_module(rt, id)
	if m == nil {
		return Error{kind = .Invalid_Module, message = "unknown module id"}
	}
	if m.last_error.kind != .None {
		return m.last_error
	}

	L := rt.L
	budget := m.policy.frame_cpu_budget_us > 0 ? m.policy.frame_cpu_budget_us : rt.default_frame_budget_us

	prev_ctx := rt.active_ctx
	prev_mod := rt.active_mod
	prev_host_ctx := rt.host_context
	rt.active_ctx = nil
	rt.active_mod = m
	rt.host_context = context
	defer {
		rt.active_ctx = prev_ctx
		rt.active_mod = prev_mod
		rt.host_context = prev_host_ctx
	}

	// Fire due timers for this module.
	for i := len(rt.timers) - 1; i >= 0; i -= 1 {
		tm := rt.timers[i]
		if tm.module_id != id { continue }
		if now_ms >= tm.fire_at_ms {
			fn_ref := tm.fn_ref
			ordered_remove(&rt.timers, i)
			getref(L, fn_ref)
			unref(L, fn_ref)
			getref(L, m.state_ref)
			reset_flags(L)
			set_deadline_us(L, budget)
			st := pcall(L, 1, 0)
			clear_deadline(L)
			if st != LUA_OK {
				kind := classify_lua_error(L, st)
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				return set_module_error(rt, m, kind, msg)
			}
		}
	}

	// Drain module background completions (HTTP, DB, etc.) with ctx = nil.
	for dh in rt.drain_hooks {
		if h_ok, h_kind, h_msg := dh.drain(rt, nil, m.id, m.generation, budget, dh.user); !h_ok {
			return set_module_error(rt, m, h_kind, h_msg)
		}
	}
	return {}
}

// module_last_error returns the most recent error recorded for module `id`.
module_last_error :: proc(rt: ^Runtime, id: Module_Id) -> Error {
	m := find_module(rt, id)
	if m == nil { return {} }
	return m.last_error
}

// runtime_from_lua returns the Runtime owning `L` (nil if unbound).
runtime_from_lua :: #force_inline proc(L: ^Lua_State) -> ^Runtime {
	return get_runtime(L)
}

// active_module_info returns the currently executing module's id, generation,
// and policy (ok == false outside module execution).
active_module_info :: proc(rt: ^Runtime) -> (id: Module_Id, generation: u32, policy: ^plug.Policy, ok: bool) {
	if rt == nil || rt.active_mod == nil { return 0, 0, nil, false }
	return rt.active_mod.id, rt.active_mod.generation, &rt.active_mod.policy, true
}

// require_active_ui returns the active Runtime and ui.Context, or raises a
// Luau error if called outside `frame(state)`.
require_active_ui :: proc(L: ^Lua_State) -> (^Runtime, ^ui.Context) {
	return require_active_ctx(L)
}

// odin_context recovers the host Odin context inside a C-ABI Lua_CFunction.
odin_context :: #force_inline proc "contextless" (L: ^Lua_State) -> runtime.Context {
	return odin_ctx_for_c(L)
}

// stack_string reads a Luau string at stack index `idx` (empty if not string).
stack_string :: proc(L: ^Lua_State, idx: c.int) -> string {
	return lua_to_str(L, idx)
}

// push_string pushes an Odin string onto the Luau stack.
push_string :: proc(L: ^Lua_State, s: string) {
	lua_push_str(L, s)
}

// pop removes `n` values from the top of the Luau stack.
pop :: proc(L: ^Lua_State, n: c.int = 1) {
	lua_pop(L, n)
}

// raise throws a Luau runtime error with `msg`.
raise :: proc(L: ^Lua_State, msg: string) -> ! {
	lua_raise(L, msg)
}

// stack_key reads a widget key at stack index `idx` or raises a Luau error.
stack_key :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> u64 {
	return lua_key(L, idx, ctx)
}

// classify_pcall_error maps a non-LUA_OK pcall status and top-of-stack error
// value into `(Error_Kind, message)` (cloned with `context.temp_allocator`)
// and pops the error value.
classify_pcall_error :: proc(L: ^Lua_State, status: c.int) -> (Error_Kind, string) {
	kind := classify_lua_error(L, status)
	msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
	lua_pop(L, 1)
	return kind, msg
}

@(private)
get_runtime :: #force_inline proc(L: ^Lua_State) -> ^Runtime {
	return cast(^Runtime)get_app_userdata(L)
}

@(private)
require_active_ctx :: proc(L: ^Lua_State) -> (^Runtime, ^ui.Context) {
	rt := get_runtime(L)
	if rt == nil || rt.active_ctx == nil {
		lua_raise(L, "ui/wdg calls are only valid inside frame(state)")
	}
	return rt, rt.active_ctx
}

@(private)
odin_ctx_for_c :: #force_inline proc "contextless" (L: ^Lua_State) -> runtime.Context {
	rt := cast(^Runtime)get_app_userdata(L)
	if rt != nil && rt.host_context.allocator.procedure != nil {
		return rt.host_context
	}
	return runtime.default_context()
}

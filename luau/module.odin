package luau

// Multi-module Luau support: script namespaces, sandboxed module environments,
// relative `require`, atomic namespace reload, and generic runtime mounting.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

// Script_File is one Luau source file in a namespace. Names are canonical
// POSIX-like relative paths (`"views/counter.luau"`).
Script_File :: struct {
	name:   string,
	source: string,
}

// Script_Loader_Proc lets the host lazily mount a namespace when a script
// requires `"@<namespace>/..."` and that namespace is not mounted yet. The
// loader must call mount_namespace itself (owning policy/sandbox decisions) and
// return true when the namespace is available.
Script_Loader_Proc :: proc(rt: ^Runtime, namespace: string, user: rawptr) -> bool

// Global identifies one ambient Luau global that can be exposed by a sandbox.
Global :: enum u8 {
	Ui,
	Widgets,
	Material3,
	Platform,
	Json,
	Task,
	Plugin,
	Http,
	Db,
	Files,
	Require,
	Chiib_Call,
}

// Sandbox_Mode selects trusted app defaults (all globals/procs) or an explicit
// custom sandbox configuration.
Sandbox_Mode :: enum u8 {
	App,
	Custom,
}

// Require_Rules gates module imports from a sandboxed module.
Require_Rules :: struct {
	same_namespace:   bool,
	allow_namespaces: []string, // external namespace names; "*" allows all
	allow_modules:    []string, // exact "namespace:path" entries
}

// Sandbox configures a module namespace's ambient globals, custom procs,
// require visibility, and capability policy. Zero value is the trusted App
// mode; set mode = .Custom to restrict a namespace (e.g. agent-written views).
Sandbox :: struct {
	mode:            Sandbox_Mode,
	globals:         bit_set[Global],
	custom_procs:    []string, // allowlisted chiib.call names; "*" allows all
	allow_all_procs: bool,
	modules:         []string, // registry module names exposed in Custom mode; "*" allows all
	require:         Require_Rules,
	policy:          plug.Policy,
}

// Namespace_Id identifies a mounted script namespace in a Runtime.
Namespace_Id :: distinct u32

// Namespace_Config configures mount_namespace. `entry` is optional; when set,
// that module must follow the app contract (init/frame/schema/migrate).
Namespace_Config :: struct {
	name:    string,
	entry:   string,
	scripts: []Script_File,
	sandbox: Sandbox,
}

@(private = "package")
Namespace_Slot :: struct {
	id:         Namespace_Id,
	name:       string,
	entry:      string,
	sandbox:    Sandbox,
	scripts:    map[string]string, // canonical path -> source
	modules:    map[string]Module_Id,
	entry_id:   Module_Id,
	generation: u32,
	active:     bool,
}

@(private = "package")
Load_Context :: struct {
	namespace: Namespace_Id,
	scripts:   ^map[string]string,
	pending:   map[string]^Module_Slot, // canonical path -> pending module
}

// app_sandbox returns the trusted default sandbox for application scripts.
app_sandbox :: proc() -> Sandbox {
	return Sandbox{
		mode            = .App,
		require         = Require_Rules{same_namespace = true},
		allow_all_procs = true,
	}
}

// set_script_loader registers the host callback used when a script requires an
// unmounted `@namespace`.
set_script_loader :: proc(rt: ^Runtime, loader: Script_Loader_Proc, user: rawptr = nil) {
	if rt == nil { return }
	rt.script_loader = loader
	rt.script_loader_user = user
}

// --- cloning / freeing helpers ---------------------------------------------

@(private = "package")
clone_policy :: proc(src: plug.Policy, al: mem.Allocator) -> plug.Policy {
	dst := src
	dst.allowed_channels = make([]string, len(src.allowed_channels), al)
	for s, i in src.allowed_channels { dst.allowed_channels[i] = strings.clone(s, al) }
	dst.allowed_http_hosts = make([]string, len(src.allowed_http_hosts), al)
	for s, i in src.allowed_http_hosts { dst.allowed_http_hosts[i] = strings.clone(s, al) }
	dst.storage_namespace = strings.clone(src.storage_namespace, al)
	if len(src.runtime_grants) > 0 {
		dst.runtime_grants = make(map[string]bool, len(src.runtime_grants), al)
		for k, v in src.runtime_grants {
			dst.runtime_grants[strings.clone(k, al)] = v
		}
	} else {
		dst.runtime_grants = nil
	}
	return dst
}

@(private = "package")
free_policy :: proc(p: ^plug.Policy, al: mem.Allocator) {
	if p == nil { return }
	for s in p.allowed_channels { delete(s, al) }
	delete(p.allowed_channels)
	for s in p.allowed_http_hosts { delete(s, al) }
	delete(p.allowed_http_hosts)
	delete(p.storage_namespace, al)
	plug.policy_destroy(p, al)
	p^ = {}
}

@(private = "package")
clone_sandbox :: proc(src: Sandbox, al: mem.Allocator) -> Sandbox {
	dst := src
	dst.policy = clone_policy(src.policy, al)
	dst.custom_procs = make([]string, len(src.custom_procs), al)
	for s, i in src.custom_procs { dst.custom_procs[i] = strings.clone(s, al) }
	dst.modules = make([]string, len(src.modules), al)
	for s, i in src.modules { dst.modules[i] = strings.clone(s, al) }
	dst.require.same_namespace = src.require.same_namespace
	dst.require.allow_namespaces = make([]string, len(src.require.allow_namespaces), al)
	for s, i in src.require.allow_namespaces { dst.require.allow_namespaces[i] = strings.clone(s, al) }
	dst.require.allow_modules = make([]string, len(src.require.allow_modules), al)
	for s, i in src.require.allow_modules { dst.require.allow_modules[i] = strings.clone(s, al) }
	return dst
}

@(private = "package")
free_sandbox :: proc(s: ^Sandbox, al: mem.Allocator) {
	if s == nil { return }
	for v in s.custom_procs { delete(v, al) }
	delete(s.custom_procs)
	for v in s.modules { delete(v, al) }
	delete(s.modules)
	for v in s.require.allow_namespaces { delete(v, al) }
	delete(s.require.allow_namespaces)
	for v in s.require.allow_modules { delete(v, al) }
	delete(s.require.allow_modules)
	free_policy(&s.policy, al)
	s^ = {}
}

@(private = "file")
free_string_slice :: proc(s: []string, al: mem.Allocator) {
	for v in s { delete(v, al) }
	delete(s, al)
}

@(private = "package")
normalize_script_name :: proc(raw: string) -> (string, bool) {
	if len(raw) == 0 || raw[0] == '/' { return "", false }
	for i in 0 ..< len(raw) {
		ch := raw[i]
		if ch == '\\' || ch == 0 { return "", false }
	}
	b := strings.builder_make(context.temp_allocator)
	count := 0
	rest := raw
	for seg in strings.split_iterator(&rest, "/") {
		if len(seg) == 0 || seg == "." { continue }
		if seg == ".." { return "", false }
		if count > 0 { strings.write_byte(&b, '/') }
		strings.write_string(&b, seg)
		count += 1
	}
	if count == 0 { return "", false }
	return strings.to_string(b), true
}

@(private = "file")
free_script_map :: proc(m: ^map[string]string, al: mem.Allocator) {
	if m == nil { return }
	for k, v in m^ {
		delete(k, al)
		delete(v, al)
	}
	delete(m^)
	m^ = nil
}

@(private = "file")
clone_scripts_map :: proc(files: []Script_File, al: mem.Allocator) -> (map[string]string, bool) {
	m := make(map[string]string, max(len(files), 4), al)
	for f in files {
		norm, ok := normalize_script_name(f.name)
		if !ok {
			free_script_map(&m, al)
			return nil, false
		}
		if norm in m {
			free_script_map(&m, al)
			return nil, false
		}
		m[strings.clone(norm, al)] = strings.clone(f.source, al)
	}
	return m, true
}

@(private = "package")
destroy_module_slot :: proc(rt: ^Runtime, m: ^Module_Slot) {
	if rt == nil || m == nil { return }
	release_module_refs(rt, m)
	delete(m.name, rt.allocator)
	delete(m.last_error_buf, rt.allocator)
	free_policy(&m.policy, rt.allocator)
	free(m, rt.allocator)
}

@(private = "package")
destroy_namespace_slot :: proc(rt: ^Runtime, ns: ^Namespace_Slot) {
	if rt == nil || ns == nil { return }
	free_script_map(&ns.scripts, rt.allocator)
	if ns.modules != nil {
		for k in ns.modules { delete(k, rt.allocator) }
		delete(ns.modules)
	}
	free_sandbox(&ns.sandbox, rt.allocator)
	delete(ns.name, rt.allocator)
	delete(ns.entry, rt.allocator)
	free(ns, rt.allocator)
}

@(private = "package")
find_namespace :: proc(rt: ^Runtime, id: Namespace_Id) -> ^Namespace_Slot {
	if rt == nil { return nil }
	for ns in rt.namespaces {
		if ns != nil && ns.id == id { return ns }
	}
	return nil
}

// find_namespace_by_name returns the active namespace named `name` (nil if
// absent).
find_namespace_by_name :: proc(rt: ^Runtime, name: string) -> ^Namespace_Slot {
	if rt == nil { return nil }
	for ns in rt.namespaces {
		if ns != nil && ns.active && ns.name == name { return ns }
	}
	return nil
}

@(private = "package")
find_namespace_module :: proc(rt: ^Runtime, ns: ^Namespace_Slot, path: string) -> ^Module_Slot {
	if rt == nil || ns == nil { return nil }
	id, ok := ns.modules[path]
	if !ok { return nil }
	return find_module(rt, id)
}

@(private = "file")
sandbox_allows_namespace :: proc(parent: ^Sandbox, target_ns_name: string) -> bool {
	if parent == nil { return true }
	for n in parent.require.allow_namespaces {
		if n == "*" || n == target_ns_name { return true }
	}
	for entry in parent.require.allow_modules {
		if entry == "*" { return true }
		colon := strings.index_byte(entry, ':')
		if colon > 0 && entry[:colon] == target_ns_name { return true }
	}
	return false
}

@(private = "file")
sandbox_allows_require :: proc(parent: ^Sandbox, target_ns_name, target_path: string, same_ns: bool) -> bool {
	if parent == nil { return true }
	if same_ns {
		if parent.mode == .App { return true }
		return parent.require.same_namespace
	}
	for n in parent.require.allow_namespaces {
		if n == "*" || n == target_ns_name { return true }
	}
	for entry in parent.require.allow_modules {
		if entry == "*" { return true }
		// entry is "namespace:path"; also accept "namespace:*".
		colon := strings.index_byte(entry, ':')
		if colon > 0 && entry[:colon] == target_ns_name {
			pat := entry[colon+1:]
			if pat == "*" || pat == target_path { return true }
		}
	}
	return false
}

@(private = "file")
copy_table_field :: proc(L: ^Lua_State, src_idx, dst_idx: c.int, name: string) {
	lua_push_str(L, name)
	gettable(L, src_idx)
	if type(L, -1) == LUA_TNIL {
		lua_pop(L, 1)
		return
	}
	lua_push_str(L, name)
	insert(L, -2)
	settable(L, dst_idx)
}

@(private = "file")
is_gated_global :: proc(k: string) -> bool {
	switch k {
	case "_G", "require", "ui", "wdg", "material3", "platform", "plugin", "json", "task", "http", "ws", "db", "files", "chiib":
		return true
	}
	return false
}

@(private = "file")
is_binding_module_global :: proc(rt: ^Runtime, name: string) -> bool {
	if rt == nil || rt.bindings == nil { return false }
	for mod in rt.bindings.modules {
		if mod.name == name { return true }
	}
	return false
}

@(private = "file")
push_filtered_globals :: proc(rt: ^Runtime, sandbox: Sandbox) {
	L := rt.L
	createtable(L, 0, 24)
	base_idx := lua_absindex(L, -1)

	// Start from the safe standard globals exposed in _G, excluding chiib's
	// injected globals (which are re-added selectively below).
	getglobal(L, "_G")
	g_idx := lua_absindex(L, -1)
	pushnil(L)
	for next(L, g_idx) != 0 {
		if type(L, -2) == LUA_TSTRING {
			k := lua_to_str(L, -2)
			if !is_gated_global(k) && !is_binding_module_global(rt, k) {
				lua_push_str(L, k)
				pushvalue(L, -2) // value is at -2 while key string is on top
				settable(L, base_idx)
			}
		}
		lua_pop(L, 1) // pop value
	}
	lua_pop(L, 1) // pop _G

	if .Ui in sandbox.globals { getglobal(L, "ui"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "ui") } else { lua_pop(L, 1) } }
	if .Widgets in sandbox.globals { getglobal(L, "wdg"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "wdg") } else { lua_pop(L, 1) } }
	if .Material3 in sandbox.globals { getglobal(L, "material3"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "material3") } else { lua_pop(L, 1) } }
	if .Platform in sandbox.globals { getglobal(L, "platform"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "platform") } else { lua_pop(L, 1) } }
	if .Json in sandbox.globals { getglobal(L, "json"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "json") } else { lua_pop(L, 1) } }
	if .Task in sandbox.globals { getglobal(L, "task"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "task") } else { lua_pop(L, 1) } }
	if .Plugin in sandbox.globals { getglobal(L, "plugin"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "plugin") } else { lua_pop(L, 1) } }
	if .Http in sandbox.globals {
		getglobal(L, "http"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "http") } else { lua_pop(L, 1) }
		getglobal(L, "ws");   if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "ws") }   else { lua_pop(L, 1) }
	}
	if .Db in sandbox.globals { getglobal(L, "db"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "db") } else { lua_pop(L, 1) } }
	if .Files in sandbox.globals { getglobal(L, "files"); if type(L, -1) != LUA_TNIL { setfield(L, base_idx, "files") } else { lua_pop(L, 1) } }

	// Third-party registry modules: exposed only when explicitly allowed by
	// the sandbox (or "*"). App-mode modules see the whole _G via __index.
	if rt != nil && rt.bindings != nil {
		for mod in rt.bindings.modules {
			allowed := false
			for name in sandbox.modules {
				if name == "*" || name == mod.name { allowed = true; break }
			}
			if !allowed { continue }
			cname := strings.clone_to_cstring(mod.name, context.temp_allocator)
			if getglobal(L, cname) == LUA_TTABLE {
				setfield(L, base_idx, cname)
			} else {
				lua_pop(L, 1)
			}
		}
	}

	// Filtered chiib table: schema/log always, call only when permitted.
	getglobal(L, "chiib")
	if type(L, -1) == LUA_TTABLE {
		chiib_idx := lua_absindex(L, -1)
		createtable(L, 0, 4)
		new_idx := lua_absindex(L, -1)
		copy_table_field(L, chiib_idx, new_idx, "schema")
		copy_table_field(L, chiib_idx, new_idx, "log")
		if .Chiib_Call in sandbox.globals { copy_table_field(L, chiib_idx, new_idx, "call") }
		setfield(L, base_idx, "chiib")
	}
	lua_pop(L, 1)

	// _G points at the filtered globals table, never the real global table.
	pushvalue(L, base_idx)
	setfield(L, base_idx, "_G")
	setreadonly(L, base_idx, 1)
}

@(private = "package")
push_module_env :: proc(rt: ^Runtime, ns: ^Namespace_Slot, path: string) {
	L := rt.L
	createtable(L, 0, 8) // env
	env_idx := lua_absindex(L, -1)
	createtable(L, 0, 1) // metatable
	custom := ns != nil && ns.sandbox.mode == .Custom
	if custom {
		push_filtered_globals(rt, ns.sandbox)
		setfield(L, -2, "__index")
	} else {
		getglobal(L, "_G")
		setfield(L, -2, "__index")
	}
	setmetatable(L, env_idx)

	allow_require := ns == nil || ns.sandbox.mode == .App || (.Require in ns.sandbox.globals)
	if allow_require {
		pushnumber(L, f64(ns != nil ? u32(ns.id) : 0))
		lua_push_str(L, path)
		pushcclosure(L, l_require, "require", 2)
		setfield(L, env_idx, "require")
	}
}

// --- require ----------------------------------------------------------------

@(private = "file")
Module_Require_Result :: struct {
	ns:      ^Namespace_Slot,
	path:    string, // canonical key from scripts map or temp path
	same_ns: bool,
}

@(private = "file")
resolve_require_path :: proc(
	requester: string,
	spec: string,
) -> (path: string, ok: bool) {
	if len(spec) == 0 || spec[0] == '/' { return "", false }
	for i in 0 ..< len(spec) {
		if spec[i] == '\\' || spec[i] == 0 { return "", false }
	}
	segs := make([dynamic]string, 0, 8, context.temp_allocator)
	relative := strings.has_prefix(spec, "./") || strings.has_prefix(spec, "../")
	if relative {
		slash := strings.last_index_byte(requester, '/')
		base := slash >= 0 ? requester[:slash] : ""
		if len(base) > 0 {
			rest := base
			for seg in strings.split_iterator(&rest, "/") {
				if len(seg) > 0 && seg != "." { append(&segs, seg) }
			}
		}
	}
	rest := spec
	for seg in strings.split_iterator(&rest, "/") {
		if len(seg) == 0 || seg == "." { continue }
		if seg == ".." {
			if len(segs) == 0 { return "", false }
			resize(&segs, len(segs) - 1)
			continue
		}
		append(&segs, seg)
	}
	if len(segs) == 0 { return "", false }
	b := strings.builder_make(context.temp_allocator)
	for seg, i in segs {
		if i > 0 { strings.write_byte(&b, '/') }
		strings.write_string(&b, seg)
	}
	return strings.to_string(b), true
}

@(private = "file")
require_source_for :: proc(scripts: ^map[string]string, path: string) -> (canon: string, source: string, ok: bool) {
	if scripts == nil { return "", "", false }
	if src, found := scripts[path]; found { return path, src, true }
	alt := fmt.tprintf("%s.luau", path)
	if src, found := scripts[alt]; found { return alt, src, true }
	return "", "", false
}

@(private = "package")
module_allows_custom_proc :: proc(rt: ^Runtime, name: string) -> bool {
	if rt == nil || rt.active_mod == nil { return true }
	ns := find_namespace(rt, rt.active_mod.namespace)
	if ns == nil || ns.sandbox.mode == .App || ns.sandbox.allow_all_procs { return true }
	for p in ns.sandbox.custom_procs {
		if p == "*" || p == name { return true }
	}
	return false
}

@(private = "file")
load_library_into_context :: proc(
	rt: ^Runtime,
	parent_ns: ^Namespace_Slot,
	canon_path: string,
	source: string,
	same_ns: bool,
) -> (slot: ^Module_Slot, err: Error, ok: bool) {
	L := rt.L
	ctx := rt.load_ctx
	target_ns := parent_ns
	if ctx != nil && same_ns && ctx.namespace == parent_ns.id {
		if p, exists := ctx.pending[canon_path]; exists {
			if p.loading {
				return nil, Error{kind = .Runtime, message = "require cycle"},
					false
			}
			return p, {}, true
		}
	}

	slot = new(Module_Slot, rt.allocator)
	slot^ = Module_Slot{
		id        = Module_Id(rt.next_mod_id),
		namespace = target_ns.id,
		name      = strings.clone(canon_path, rt.allocator),
		kind      = .Library,
		active    = false,
		loading   = true,
		generation = 1,
		policy    = clone_policy(target_ns.sandbox.policy, rt.allocator),
		env_ref   = LUA_NOREF,
		frame_ref = LUA_NOREF,
		state_ref = LUA_NOREF,
		schema_ref = LUA_NOREF,
		migrate_ref = LUA_NOREF,
		exports_ref = LUA_NOREF,
	}
	rt.next_mod_id += 1

	if ctx != nil && ctx.namespace == target_ns.id {
		key := strings.clone(canon_path, rt.allocator)
		ctx.pending[key] = slot
	}

	prev_mod := rt.active_mod
	prev_ctx := rt.active_ctx
	rt.active_mod = slot
	defer {
		rt.active_mod = prev_mod
		rt.active_ctx = prev_ctx
	}

	budget := slot.policy.frame_cpu_budget_us > 0 ? slot.policy.frame_cpu_budget_us : rt.default_frame_budget_us
	eok, ekind, emsg := eval_module_chunk(rt, target_ns, slot.name, source, budget, false)
	if !eok {
		if ctx != nil && ctx.namespace == target_ns.id {
			if k, _ := delete_key(&ctx.pending, canon_path); len(k) > 0 {
				delete(k, rt.allocator)
			}
		}
		destroy_module_slot(rt, slot)
		return nil, Error{kind = ekind, message = strings.clone(emsg, context.temp_allocator)}, false
	}
	// Stack: env (-2), module value (-1)
	slot.env_ref = ref(L, -2)
	slot.exports_ref = ref(L, -1)
	lua_pop(L, 2)
	slot.loading = false

	if ctx != nil && ctx.namespace == target_ns.id {
		slot.active = false // committed when generation swaps
	} else {
		slot.active = true
		append(&rt.modules, slot)
		mkey := strings.clone(canon_path, rt.allocator)
		target_ns.modules[mkey] = slot.id
	}
	return slot, {}, true
}

@(private = "file")
push_exports :: proc(L: ^Lua_State, slot: ^Module_Slot) {
	if slot != nil && slot.exports_ref != LUA_NOREF && slot.exports_ref != 0 {
		getref(L, slot.exports_ref)
	} else {
		pushnil(L)
	}
}

@(private = "file")
require_push_module :: proc(
	rt: ^Runtime,
	parent_ns: ^Namespace_Slot,
	requester: string,
	spec: string,
) -> (err: string, ok: bool) {
	L := rt.L
	if len(spec) == 0 { return "require: empty module path", false }
	same_ns := true
	target_name := parent_ns.name
	target_spec := spec
	path_base := requester

	if spec[0] == '@' {
		colon := strings.index_byte(spec, ':')
		if colon <= 1 || colon + 1 >= len(spec) {
			return "require: invalid namespace spec (use @namespace:path)", false
		}
		same_ns = false
		target_name = spec[1:colon]
		target_spec = spec[colon+1:]
		path_base = ""
	}
	raw_path, nok := resolve_require_path(len(path_base) > 0 ? path_base : "", target_spec)
	if !nok {
		return fmt.tprintf("require: invalid module path '%s'", spec), false
	}

	target_ns: ^Namespace_Slot
	if same_ns {
		target_ns = parent_ns
	} else {
		target_ns = find_namespace_by_name(rt, target_name)
		if target_ns == nil && rt.script_loader != nil {
			if !sandbox_allows_namespace(&parent_ns.sandbox, target_name) {
				return fmt.tprintf("require: '%s' denied by sandbox", spec), false
			}
			_ = rt.script_loader(rt, target_name, rt.script_loader_user)
			target_ns = find_namespace_by_name(rt, target_name)
		}
		if target_ns == nil {
			return fmt.tprintf("require: namespace '%s' is not mounted", target_name), false
		}
	}

	scripts_map := &target_ns.scripts
	if ctx := rt.load_ctx; ctx != nil && ctx.namespace == target_ns.id && ctx.scripts != nil {
		scripts_map = ctx.scripts
	}
	canon_path, source, found := require_source_for(scripts_map, raw_path)
	if !found {
		return fmt.tprintf("require: module '%s' not found", raw_path), false
	}
	if !sandbox_allows_require(&parent_ns.sandbox, target_ns.name, canon_path, same_ns) {
		return fmt.tprintf("require: '%s' denied by sandbox", spec), false
	}

	slot: ^Module_Slot
	ctx := rt.load_ctx
	if same_ns && ctx != nil && ctx.namespace == target_ns.id {
		if p, exists := ctx.pending[canon_path]; exists {
			if p.loading { return fmt.tprintf("require cycle while loading '%s'", canon_path), false }
			push_exports(L, p)
			return "", true
		}
		_, lerr, l_ok := load_library_into_context(rt, target_ns, canon_path, source, true)
		if !l_ok { return lerr.message, false }
		// load_library_into_context stored it in ctx.pending; fetch by canonical key.
		slot = ctx.pending[canon_path]
	} else {
		if existing := find_namespace_module(rt, target_ns, canon_path); existing != nil {
			slot = existing
		} else {
			loaded, lerr, l_ok := load_library_into_context(rt, target_ns, canon_path, source, false)
			if !l_ok { return lerr.message, false }
			slot = loaded
		}
	}
	if slot == nil { return fmt.tprintf("require: failed to load '%s'", canon_path), false }
	push_exports(L, slot)
	return "", true
}

@(private)
l_require :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	if rt == nil { lua_raise(L, "luau runtime unavailable") }
	if type(L, 1) != LUA_TSTRING {
		lua_raise(L, "require expects a module path string")
	}
	spec := lua_to_str(L, 1)

	pushvalue(L, upvalueindex(1))
	ns_num := tonumber(L, -1)
	lua_pop(L, 1)
	pushvalue(L, upvalueindex(2))
	requester := strings.clone(lua_to_str(L, -1), context.temp_allocator)
	lua_pop(L, 1)

	parent_ns := find_namespace(rt, Namespace_Id(u32(ns_num)))
	if parent_ns == nil { lua_raise(L, "require: current module has no namespace") }

	err_msg, ok := require_push_module(rt, parent_ns, requester, spec)
	if !ok {
		lua_raise(L, len(err_msg) > 0 ? err_msg : "require failed")
	}
	return 1
}

// --- namespaces -------------------------------------------------------------

@(private = "file")
clear_load_context :: proc(rt: ^Runtime, ctx: ^Load_Context, release_pending: bool) {
	if release_pending {
		for k, slot in ctx.pending {
			if slot != nil {
				destroy_module_slot(rt, slot)
			}
			delete(k, rt.allocator)
		}
	} else {
		for k in ctx.pending { delete(k, rt.allocator) }
	}
	delete(ctx.pending)
	ctx^ = {}
	if rt.load_ctx == ctx { rt.load_ctx = nil }
}

@(private = "file")
commit_pending_libraries :: proc(rt: ^Runtime, ns: ^Namespace_Slot, ctx: ^Load_Context) {
	for k, slot in ctx.pending {
		_ = k
		if slot == nil { continue }
		slot.active = true
		append(&rt.modules, slot)
		mkey := strings.clone(slot.name, rt.allocator)
		ns.modules[mkey] = slot.id
	}
	for k in ctx.pending { delete(k, rt.allocator) }
	delete(ctx.pending)
	ctx.pending = nil
}

@(private = "file")
load_all_libraries_in_context :: proc(rt: ^Runtime, ns: ^Namespace_Slot, ctx: ^Load_Context, skip_entry: string) -> (err: Error, ok: bool) {
	// Iterate over the context script map; loading a library can require other
	// libraries and add pending entries, so iterate keys collected first.
	paths := make([dynamic]string, 0, len(ctx.scripts^), context.temp_allocator)
	for k in ctx.scripts^ {
		if len(skip_entry) > 0 && k == skip_entry { continue }
		append(&paths, k)
	}
	for path in paths {
		if _, exists := ctx.pending[path]; exists { continue }
		src, found := ctx.scripts^[path]
		if !found { continue }
		_, lerr, l_ok := load_library_into_context(rt, ns, path, src, true)
		if !l_ok { return lerr, false }
	}
	return {}, true
}

@(private = "file")
remove_namespace_non_entry_modules :: proc(rt: ^Runtime, ns: ^Namespace_Slot, keep_entry_id: Module_Id) {
	to_remove: [dynamic]Module_Id
	for k, id in ns.modules {
		if id != keep_entry_id { append(&to_remove, id) }
	}
	for id in to_remove {
		// Remove id from rt.modules and free slot.
		for i in 0 ..< len(rt.modules) {
			if rt.modules[i].id == id {
				m := rt.modules[i]
				// Cancel timers for removed module.
				for ti := len(rt.timers) - 1; ti >= 0; ti -= 1 {
					if rt.timers[ti].module_id == id {
						unref(rt.L, rt.timers[ti].fn_ref)
						ordered_remove(&rt.timers, ti)
					}
				}
				destroy_module_slot(rt, m)
				ordered_remove(&rt.modules, i)
				break
			}
		}
	}
	delete(to_remove)
	// Rebuild ns.modules for entry only (pending libraries are added after).
	new_map := make(map[string]Module_Id, 4, rt.allocator)
	if ns.entry_id != 0 && keep_entry_id == ns.entry_id {
		for k, id in ns.modules {
			if id == ns.entry_id { new_map[strings.clone(k, rt.allocator)] = id }
		}
	}
	for k in ns.modules { delete(k, rt.allocator) }
	delete(ns.modules)
	ns.modules = new_map
}

@(private = "file")
sync_scripts_map :: proc(dst, src: ^map[string]string, al: mem.Allocator) {
	free_script_map(dst, al)
	dst^ = src^
	src^ = nil
}

// mount_namespace creates and loads a namespace from `cfg`. Names are unique
// among active namespaces; scripts are validated/loaded eagerly and either the
// whole namespace mounts or nothing changes.
mount_namespace :: proc(rt: ^Runtime, cfg: Namespace_Config) -> (id: Namespace_Id, err: Error) {
	if rt == nil { return 0, Error{kind = .Invalid_Module, message = "nil runtime"} }
	name_norm, name_ok := normalize_script_name(cfg.name)
	if !name_ok {
		return 0, Error{kind = .Invalid_Module, message = "invalid namespace name"}
	}
	if find_namespace_by_name(rt, name_norm) != nil {
		return 0, Error{kind = .Invalid_Module, message = "namespace already mounted"}
	}
	entry_norm := ""
	if len(cfg.entry) > 0 {
		e, eok := normalize_script_name(cfg.entry)
		if !eok { return 0, Error{kind = .Invalid_Module, message = "invalid entry path"} }
		entry_norm = strings.clone(e, rt.allocator)
	}
	scripts, sok := clone_scripts_map(cfg.scripts, rt.allocator)
	if !sok {
		if len(entry_norm) > 0 { delete(entry_norm, rt.allocator) }
		return 0, Error{kind = .Invalid_Module, message = "invalid or duplicate script path"}
	}
	if len(entry_norm) > 0 {
		if entry_norm not_in scripts {
			free_script_map(&scripts, rt.allocator)
			delete(entry_norm, rt.allocator)
			return 0, Error{kind = .Invalid_Module, message = "entry module missing from scripts"}
		}
	}

	ns := new(Namespace_Slot, rt.allocator)
	rt.next_namespace_id += 1
	ns^ = Namespace_Slot{
		id      = rt.next_namespace_id,
		name    = strings.clone(name_norm, rt.allocator),
		entry   = entry_norm,
		sandbox = clone_sandbox(cfg.sandbox, rt.allocator),
		scripts = scripts,
		modules = make(map[string]Module_Id, 8, rt.allocator),
		active  = true,
	}
	append(&rt.namespaces, ns)

	ctx := Load_Context{
		namespace = ns.id,
		scripts   = &ns.scripts,
		pending   = make(map[string]^Module_Slot, 8, rt.allocator),
	}
	prev_load_ctx := rt.load_ctx
	rt.load_ctx = &ctx
	defer { rt.load_ctx = prev_load_ctx }

	if lerr, ok := load_all_libraries_in_context(rt, ns, &ctx, ns.entry); !ok {
		clear_load_context(rt, &ctx, true)
		ordered_remove(&rt.namespaces, len(rt.namespaces)-1)
		destroy_namespace_slot(rt, ns)
		return 0, lerr
	}

	if len(ns.entry) > 0 {
		src := ns.scripts[ns.entry]
		slot, aerr, ok := create_app_module(rt, ns, ns.entry, src, ns.sandbox.policy)
		if !ok {
			clear_load_context(rt, &ctx, true)
			ordered_remove(&rt.namespaces, len(rt.namespaces)-1)
			destroy_namespace_slot(rt, ns)
			return 0, aerr
		}
		ns.entry_id = slot.id
		mkey := strings.clone(ns.entry, rt.allocator)
		ns.modules[mkey] = slot.id
	}
	commit_pending_libraries(rt, ns, &ctx)
	ctx.scripts = nil
	return ns.id, {}
}

// reload_namespace replaces a namespace's entire script set and rebuilds all
// modules in it atomically. Entry state migrates unless `reset_state` is true;
// failure leaves the previous generation and state untouched.
reload_namespace :: proc(rt: ^Runtime, id: Namespace_Id, files: []Script_File, reset_state := false) -> Error {
	if rt == nil { return Error{kind = .Invalid_Module, message = "nil runtime"} }
	ns := find_namespace(rt, id)
	if ns == nil || !ns.active {
		return Error{kind = .Invalid_Module, message = "unknown namespace"}
	}
	new_scripts, sok := clone_scripts_map(files, rt.allocator)
	if !sok {
		return Error{kind = .Invalid_Module, message = "invalid or duplicate script path"}
	}
	if len(ns.entry) > 0 && ns.entry not_in new_scripts {
		free_script_map(&new_scripts, rt.allocator)
		return Error{kind = .Invalid_Module, message = "entry module missing from scripts"}
	}

	// Compile-check every script before touching the live generation.
	for k, src in new_scripts {
		bc_len: c.size_t = 0
		bc := compile(raw_data(src), c.size_t(len(src)), 2, &bc_len)
		if bc == nil {
			free_script_map(&new_scripts, rt.allocator)
			return Error{kind = .Compile, message = fmt.aprintf("compile failed: %s", k, allocator = context.temp_allocator)}
		}
		free_bytecode(bc)
	}

	ctx := Load_Context{
		namespace = ns.id,
		scripts   = &new_scripts,
		pending   = make(map[string]^Module_Slot, 8, rt.allocator),
	}
	prev_load_ctx := rt.load_ctx
	rt.load_ctx = &ctx
	defer { rt.load_ctx = prev_load_ctx }

	if lerr, ok := load_all_libraries_in_context(rt, ns, &ctx, ns.entry); !ok {
		clear_load_context(rt, &ctx, true)
		free_script_map(&new_scripts, rt.allocator)
		return lerr
	}

	if len(ns.entry) > 0 {
		old_entry := find_module(rt, ns.entry_id)
		if old_entry == nil {
			clear_load_context(rt, &ctx, true)
			free_script_map(&new_scripts, rt.allocator)
			return Error{kind = .Invalid_Module, message = "entry module not loaded"}
		}
		if rerr := reload_app_module(rt, old_entry, new_scripts[ns.entry], reset_state); rerr.kind != .None {
			clear_load_context(rt, &ctx, true)
			free_script_map(&new_scripts, rt.allocator)
			return rerr
		}
		// Swap helper modules: keep entry, replace everything else.
		remove_namespace_non_entry_modules(rt, ns, ns.entry_id)
		commit_pending_libraries(rt, ns, &ctx)
	} else {
		// Library-only namespace: replace all modules with the pending set.
		remove_namespace_non_entry_modules(rt, ns, 0)
		commit_pending_libraries(rt, ns, &ctx)
	}
	sync_scripts_map(&ns.scripts, &new_scripts, rt.allocator)
	ns.generation += 1
	ctx.pending = nil
	ctx.scripts = nil
	return {}
}

// unmount_namespace removes a namespace and all of its modules.
unmount_namespace :: proc(rt: ^Runtime, id: Namespace_Id) -> bool {
	if rt == nil { return false }
	for ni in 0 ..< len(rt.namespaces) {
		ns := rt.namespaces[ni]
		if ns == nil || ns.id != id { continue }
		ids: [dynamic]Module_Id
		for _, mid in ns.modules { append(&ids, mid) }
		for mid in ids {
			for mi in 0 ..< len(rt.modules) {
				if rt.modules[mi].id == mid {
					destroy_module_slot(rt, rt.modules[mi])
					ordered_remove(&rt.modules, mi)
					break
				}
			}
		}
		ordered_remove(&rt.namespaces, ni)
		destroy_namespace_slot(rt, ns)
		return true
	}
	return false
}

// namespace_entry_id returns the entry module id for a mounted namespace.
namespace_entry_id :: proc(rt: ^Runtime, id: Namespace_Id) -> (Module_Id, bool) {
	ns := find_namespace(rt, id)
	if ns == nil || ns.entry_id == 0 { return 0, false }
	return ns.entry_id, true
}

// namespace_module_id returns a loaded module id inside namespace `ns_id`.
namespace_module_id :: proc(rt: ^Runtime, ns_id: Namespace_Id, path: string) -> (Module_Id, bool) {
	ns := find_namespace(rt, ns_id)
	if ns == nil { return 0, false }
	id, ok := ns.modules[path]
	return id, ok
}

// render_namespace renders a namespace entry module through its frame(state)
// contract inside `ctx`.
render_namespace :: proc(rt: ^Runtime, ctx: ^ui.Context, ns_id: Namespace_Id, action: Error_Action = .Return) -> Error {
	if rt == nil { return Error{kind = .Invalid_Module, message = "nil runtime"} }
	ns := find_namespace(rt, ns_id)
	if ns == nil || !ns.active || ns.entry_id == 0 {
		return Error{kind = .Invalid_Module, message = "namespace has no loaded entry module"}
	}
	return render(rt, ctx, ns.entry_id, action)
}

// call_export invokes a function exported by a module in a mounted namespace
// (loading the module on demand from the namespace script set if needed).
// Ambient UI calls are unavailable because no frame context is active; use
// call_export_with_ctx for view exports that declare UI.
call_export :: proc(
	rt: ^Runtime,
	ns_id: Namespace_Id,
	module_path, export: string,
	args: []plug.Value = nil,
	allocator := context.allocator,
) -> (result: plug.Value, err: Error) {
	return call_export_internal(rt, nil, ns_id, module_path, export, args, allocator)
}

// call_export_with_ctx invokes an exported module function inside an active UI
// frame context so UI-capable sandboxed view modules can declare UI. UI and
// widget scopes are unwound on both success and error.
call_export_with_ctx :: proc(
	rt: ^Runtime,
	ctx: ^ui.Context,
	ns_id: Namespace_Id,
	module_path, export: string,
	args: []plug.Value = nil,
	allocator := context.allocator,
) -> (result: plug.Value, err: Error) {
	return call_export_internal(rt, ctx, ns_id, module_path, export, args, allocator)
}

@(private = "file")
call_export_internal :: proc(
	rt: ^Runtime,
	ctx: ^ui.Context,
	ns_id: Namespace_Id,
	module_path, export: string,
	args: []plug.Value,
	allocator: mem.Allocator,
) -> (result: plug.Value, err: Error) {
	if rt == nil { return nil, Error{kind = .Invalid_Module, message = "nil runtime"} }
	ns := find_namespace(rt, ns_id)
	if ns == nil || !ns.active {
		return nil, Error{kind = .Invalid_Module, message = "unknown namespace"}
	}
	norm, nok := normalize_script_name(module_path)
	if !nok { return nil, Error{kind = .Invalid_Module, message = "invalid module path"} }
	canon, source, found := require_source_for(&ns.scripts, norm)
	if !found { return nil, Error{kind = .Invalid_Module, message = "module not found in namespace"} }
	slot := find_namespace_module(rt, ns, canon)
	if slot == nil {
		slot = find_module(rt, ns.entry_id)
		if len(ns.entry) == 0 || canon != ns.entry {
			loaded, lerr, ok := load_library_into_context(rt, ns, canon, source, false)
			if !ok { return nil, lerr }
			slot = loaded
		}
	}
	if slot == nil { return nil, Error{kind = .Invalid_Module, message = "module not loaded"} }
	L := rt.L
	if slot.exports_ref == LUA_NOREF || slot.exports_ref == 0 {
		return nil, Error{kind = .Invalid_Module, message = "module has no exports"}
	}
	prev_mod := rt.active_mod
	prev_ctx := rt.active_ctx
	prev_host_ctx := rt.host_context
	rt.active_mod = slot
	rt.active_ctx = ctx
	rt.host_context = context
	ui_mark: ui.Scope_Mark
	guard_marks: [8]Frame_Guard_Mark
	guard_n := 0
	if ctx != nil {
		ui_mark = ui.scope_mark(ctx)
		guard_n = save_frame_guards(rt, ctx, guard_marks[:])
	}
	defer {
		if ctx != nil {
			ui.scope_unwind(ctx, ui_mark)
			unwind_frame_guards(rt, ctx, guard_marks[:], guard_n)
		}
		rt.active_mod = prev_mod
		rt.active_ctx = prev_ctx
		rt.host_context = prev_host_ctx
	}
	budget := slot.policy.frame_cpu_budget_us > 0 ? slot.policy.frame_cpu_budget_us : rt.default_frame_budget_us
	getref(L, slot.exports_ref)
	lua_push_str(L, export)
	if type(L, -2) != LUA_TTABLE {
		lua_pop(L, 2)
		return nil, Error{kind = .Invalid_Module, message = "module exports is not a table"}
	}
	gettable(L, -2) // exports, fn
	// Remove exports table below function.
	if type(L, -1) != LUA_TFUNCTION {
		lua_pop(L, 2)
		return nil, Error{kind = .Invalid_Module, message = "export is not a function"}
	}
	insert(L, -2)
	lua_pop(L, 1) // pop exports table below the function
	for a in args { push_plugin_value(L, a) }
	reset_flags(L)
	set_deadline_us(L, budget)
	st := pcall(L, c.int(len(args)), 1)
	clear_deadline(L)
	if st != LUA_OK {
		kind := classify_lua_error(L, st)
		msg := strings.clone(lua_to_str(L, -1), allocator)
		lua_pop(L, 1)
		return nil, Error{kind = kind, message = msg}
	}
	if type(L, -1) == LUA_TNIL {
		lua_pop(L, 1)
		return nil, {}
	}
	res := to_plugin_value(L, -1, allocator)
	lua_pop(L, 1)
	return res, {}
}

package bindings

// VM-agnostic binding registry shared by dynamic language adapters (Luau
// today, future JS/TS/WASM bindings) and third-party Odin packages.
//
// A package registers a module once with `register_module`, adds its
// procedures/values/types with `add_proc`/`add_value`/`add_type`, and every
// installed VM runtime exposes that module automatically as a global table.
// The same metadata drives `.d.luau`/`.d.ts`/`.h` definition generation.

import "base:runtime"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

// Error is returned by typed binding procedures to report a handled failure
// to the calling script (omitted from generated signatures and results).
Error :: struct {
	message: string,
}

// Handler is the uniform VM-neutral procedure signature. `args` are already
// converted to `plugin.Value`; results are pushed back by the VM adapter.
// Return a non-empty Error.message to raise/report a script-visible error.
Handler :: proc(call: ^Call, args: []plug.Value, user: rawptr) -> (results: []plug.Value, err: Error)

// Call is the execution context passed to binding handlers.
Call :: struct {
	ctx:       ^ui.Context,
	state:     ^State_Store,
	cache:     ^Reflect_Cache,
	allocator: mem.Allocator,
	registry:  ^Registry,
	module:    ^Module,
	proc_entry: ^Proc,
	args:      []plug.Value,
	io:        ^Host_IO, // non-nil when host VM supports zero-alloc direct I/O
	user:      rawptr,
	loc:       runtime.Source_Code_Location, // VM caller location (injected for Source_Code_Location params)
}

// Proc is one registered callable on a module table.
Proc :: struct {
	module:  ^Module,
	name:    string,
	doc:     string,
	spec:      Proc_Spec,
	handler:   Handler,
	holder:    rawptr, // typed function holder (owned by module)
	user:      rawptr, // handler-provided user pointer (Call.user)
	call_user: rawptr, // third Handler argument: holder for typed procs, user otherwise
	fast_io:   bool,   // true when handler supports direct `Call.io` without `args` slice
}

// Scope_Mode selects how a scope procedure passes its opener result to its
// closer. Deferred_In calls closer with the same script arguments;
// Deferred_In_Out appends the opener's results (e.g. an open bool) to closer.
Scope_Mode :: enum u8 {
	Deferred_In,
	Deferred_In_Out,
}

// Scope_Proc is a callback-scoped binding: the VM opens with `open_handler`,
// invokes the script body callback, then always calls `close_handler` with the
// same arguments (plus opener results for Deferred_In_Out).
Scope_Proc :: struct {
	module:        ^Module,
	name:          string,
	doc:           string,
	spec:          Proc_Spec,
	open_handler:  Handler,
	close_handler: Handler,
	open_holder:   rawptr,
	close_holder:  rawptr,
	open_user:     rawptr,
	close_user:    rawptr,
	mode:          Scope_Mode,
	user:          rawptr,
	fast_io:       bool,
}

// Scope_Overrides configures typed scope registration.
Scope_Overrides :: struct {
	doc:     string,
	params:  []Param_Spec,
	returns: []Param_Spec,
	mode:    Scope_Mode,
	skip:    bool,
}

// Module_Value is a constant exposed on a module table.
Module_Value :: struct {
	name:  string,
	doc:   string,
	value: plug.Value,
}

// Module is one registered namespace/global table (for example `"maps"`).
Module :: struct {
	registry: ^Registry,
	name:     string,
	doc:      string,
	id:       u64, // stable identity for State_Store user_state keys
	spec:     Module_Spec,
	procs:    [dynamic]^Proc,
	scopes:   [dynamic]^Scope_Proc,
	values:   [dynamic]Module_Value,
	holders:  [dynamic]rawptr,
	user:     rawptr,
}

// Registry owns all registered binding modules.
Registry :: struct {
	allocator:  mem.Allocator,
	modules:    [dynamic]^Module,
	next_id:    u64,
	reflect:    Reflect_Cache,
}

// registry_init initializes an empty registry with `allocator`.
registry_init :: proc(r: ^Registry, allocator := context.allocator) {
	r.allocator = allocator.procedure != nil ? allocator : context.allocator
	r.next_id = 1
	r.modules = make([dynamic]^Module, 0, 8, r.allocator)
	reflect_cache_init(&r.reflect, r.allocator)
}

// registry_destroy frees every module, procedure, value, and cached type
// descriptor owned by `r`.
registry_destroy :: proc(r: ^Registry) {
	if r == nil || r.allocator.procedure == nil { return }
	for m in r.modules {
		for p in m.procs {
			delete(p.name, r.allocator)
			delete(p.doc, r.allocator)
			free_proc_spec(&p.spec, r.allocator)
			free(p, r.allocator)
		}
		delete(m.procs)
		for sc in m.scopes {
			delete(sc.name, r.allocator)
			delete(sc.doc, r.allocator)
			free_proc_spec(&sc.spec, r.allocator)
			free(sc, r.allocator)
		}
		delete(m.scopes)
		for v in m.values {
			delete(v.name, r.allocator)
			delete(v.doc, r.allocator)
			plug.value_destroy(v.value, r.allocator)
		}
		delete(m.values)
		for h in m.holders { free(h, r.allocator) }
		delete(m.holders)
		delete(m.name, r.allocator)
		delete(m.doc, r.allocator)
		for t in m.spec.types {
			delete(t.name, r.allocator)
			delete(t.doc, r.allocator)
			for fd in t.field_docs {
				delete(fd.field, r.allocator)
				delete(fd.doc, r.allocator)
			}
			delete(t.field_docs, r.allocator)
		}
		for &sp in m.spec.procs {
			free_proc_spec(&sp, r.allocator)
		}
		module_spec_destroy(&m.spec)
		free(m, r.allocator)
	}
	delete(r.modules)
	reflect_cache_destroy(&r.reflect)
	r.modules = nil
	r.allocator = {}
}

@(private = "file")
free_param_specs :: proc(spec: ^Proc_Spec, allocator: mem.Allocator) {
	for p in spec.params {
		delete(p.name, allocator)
		delete(p.type_str, allocator)
	}
	delete(spec.params)
	spec.params = nil
	for p in spec.returns {
		delete(p.name, allocator)
		delete(p.type_str, allocator)
	}
	delete(spec.returns)
	spec.returns = nil
}

@(private = "file")
free_proc_spec :: proc(spec: ^Proc_Spec, allocator: mem.Allocator) {
	delete(spec.name, allocator)
	delete(spec.doc, allocator)
	free_param_specs(spec, allocator)
}

// registry_module finds a registered module by name (nil when absent).
registry_module :: proc(r: ^Registry, name: string) -> ^Module {
	if r == nil { return nil }
	for m in r.modules {
		if m.name == name { return m }
	}
	return nil
}

// register_module creates (or returns the existing) module table `name`.
register_module :: proc(r: ^Registry, name: string, doc := "") -> ^Module {
	if r == nil { return nil }
	if existing := registry_module(r, name); existing != nil { return existing }
	m := new(Module, r.allocator)
	m^ = Module{
		registry = r,
		name     = strings.clone(name, r.allocator),
		doc      = strings.clone(doc, r.allocator),
		id       = r.next_id,
		procs    = make([dynamic]^Proc, 0, 8, r.allocator),
		scopes   = make([dynamic]^Scope_Proc, 0, 4, r.allocator),
		values   = make([dynamic]Module_Value, 0, 4, r.allocator),
		holders  = make([dynamic]rawptr, 0, 4, r.allocator),
	}
	r.next_id += 1
	module_spec_init(&m.spec, m.name, m.doc, r.allocator)
	append(&r.modules, m)
	return m
}

// add_value exposes a constant on a module table for every VM.
add_value :: proc(m: ^Module, name: string, value: plug.Value, doc := "") {
	if m == nil { return }
	al := m.registry.allocator
	append(&m.values, Module_Value{
		name  = strings.clone(name, al),
		doc   = strings.clone(doc, al),
		value = plug.value_clone(value, al),
	})
}

// add_type_module registers a struct type on a module's generated definitions.
add_type_module :: proc(m: ^Module, name: string, ti: ^runtime.Type_Info, doc := "") {
	if m == nil { return }
	for t in m.spec.types {
		if t.name == name { return }
	}
	add_type_spec(&m.spec, strings.clone(name, m.registry.allocator), ti, strings.clone(doc, m.registry.allocator))
}

// add_enum_module registers an enum type on a module's generated definitions.
add_enum_module :: proc(m: ^Module, name: string, ti: ^runtime.Type_Info, doc := "") {
	if m == nil { return }
	for t in m.spec.types {
		if t.name == name { return }
	}
	add_enum_spec(&m.spec, strings.clone(name, m.registry.allocator), ti, strings.clone(doc, m.registry.allocator))
}

// add_type_docs registers a struct type with source-derived field docs. Field
// docs with a `bind:"doc=..."` tag take precedence over these defaults.
add_type_docs :: proc(
	m: ^Module,
	name: string,
	ti: ^runtime.Type_Info,
	doc := "",
	field_docs: []Field_Doc = nil,
) {
	if m == nil { return }
	for t in m.spec.types {
		if t.name == name { return }
	}
	al := m.registry.allocator
	clone_fd := make([]Field_Doc, len(field_docs), al)
	for fd, i in field_docs {
		clone_fd[i] = Field_Doc{
			field = strings.clone(fd.field, al),
			doc   = strings.clone(fd.doc, al),
		}
	}
	append(&m.spec.types, Type_Spec{
		name       = strings.clone(name, al),
		doc        = strings.clone(doc, al),
		ti         = ti,
		field_docs = clone_fd,
	})
}

// add_type/add_enum/add_proc dispatch to the Module_Spec metadata overloads
// (used directly with `Module_Spec`) or to registry `Module` helpers.
add_type :: proc { add_type_spec, add_type_module }
add_enum :: proc { add_enum_spec, add_enum_module }
add_proc :: proc { add_proc_spec, add_proc_module }

@(private = "file")
clone_param_specs :: proc(src: []Param_Spec, allocator: mem.Allocator) -> []Param_Spec {
	out := make([]Param_Spec, len(src), allocator)
	for p, i in src {
		out[i] = Param_Spec{
			name     = strings.clone(p.name, allocator),
			type_str = strings.clone(p.type_str, allocator),
			role     = p.role,
		}
	}
	return out
}

// add_proc_module registers a VM-neutral handler with explicit Proc_Spec
// metadata for generated definitions.
add_proc_module :: proc(m: ^Module, spec: Proc_Spec, handler: Handler, user: rawptr = nil) -> ^Proc {
	if m == nil || handler == nil { return nil }
	al := m.registry.allocator
	p := new(Proc, al)
	p^ = Proc{
		module    = m,
		name      = strings.clone(spec.name, al),
		doc       = strings.clone(spec.doc, al),
		handler   = handler,
		user      = user,
		call_user = user,
	}
	p.spec = Proc_Spec{
		name    = strings.clone(spec.name, al),
		doc     = strings.clone(spec.doc, al),
		params  = clone_param_specs(spec.params, al),
		returns = clone_param_specs(spec.returns, al),
	}
	append(&m.procs, p)
	add_proc_spec(&m.spec, Proc_Spec{
		name    = strings.clone(spec.name, al),
		doc     = strings.clone(spec.doc, al),
		params  = clone_param_specs(spec.params, al),
		returns = clone_param_specs(spec.returns, al),
	})
	return p
}

// add_fast_proc registers a language-agnostic `Host_IO` handler (`fast_io = true`)
// that reads arguments and pushes results directly via `call.io`.
add_fast_proc :: proc(m: ^Module, spec: Proc_Spec, handler: Handler, user: rawptr = nil) -> ^Proc {
	p := add_proc_module(m, spec, handler, user)
	if p != nil { p.fast_io = true }
	return p
}

// find_binding_proc looks up a registered procedure on a module.
find_binding_proc :: proc(m: ^Module, name: string) -> ^Proc {
	if m == nil { return nil }
	for p in m.procs {
		if p.name == name { return p }
	}
	return nil
}

// registry_emit_defs writes combined definitions for every registered module
// in `lang` (.Luau for luau-lsp/chiib.d.luau, .TypeScript for TS hosts).
registry_emit_defs :: proc(sb: ^strings.Builder, r: ^Registry, lang: Target_Lang) {
	if r == nil { return }
	for m, i in r.modules {
		if i > 0 { strings.write_byte(sb, '\n') }
		emit_module_defs(sb, &m.spec, lang)
	}
}

// module_emit_defs writes one module's definitions in `lang`.
module_emit_defs :: proc(sb: ^strings.Builder, m: ^Module, lang: Target_Lang) {
	if m == nil { return }
	emit_module_defs(sb, &m.spec, lang)
}

// --- handler argument/result helpers --------------------------------------

// arg_value returns the argument at `idx` (nil/false when absent).
arg_value :: proc(args: []plug.Value, idx: int) -> (plug.Value, bool) {
	if idx < 0 || idx >= len(args) { return nil, false }
	return args[idx], true
}

// arg_bool extracts a boolean argument, returning `default` when absent.
arg_bool :: proc(args: []plug.Value, idx: int, default := false) -> bool {
	if idx < 0 || idx >= len(args) { return default }
	if b, ok := plug.value_as_bool(args[idx]); ok { return b }
	return default
}

// arg_i64 extracts an integer argument, returning `default` when absent.
arg_i64 :: proc(args: []plug.Value, idx: int, default: i64 = 0) -> i64 {
	if idx < 0 || idx >= len(args) { return default }
	if v, ok := plug.value_as_i64(args[idx]); ok { return v }
	return default
}

// arg_f64 extracts a numeric argument, returning `default` when absent.
arg_f64 :: proc(args: []plug.Value, idx: int, default: f64 = 0) -> f64 {
	if idx < 0 || idx >= len(args) { return default }
	if v, ok := plug.value_as_f64(args[idx]); ok { return v }
	return default
}

// arg_string extracts a string argument, returning `default` when absent.
arg_string :: proc(args: []plug.Value, idx: int, default := "") -> string {
	if idx < 0 || idx >= len(args) { return default }
	if s, ok := plug.value_as_string(args[idx]); ok { return s }
	return default
}

// arg_strings extracts a string-array argument. Strings are borrowed from
// `args`; the returned slice is allocated with `allocator`.
arg_strings :: proc(args: []plug.Value, idx: int, allocator := context.temp_allocator) -> (out: []string, ok: bool) {
	if idx < 0 || idx >= len(args) { return nil, false }
	arr, is_arr := args[idx].([]plug.Value)
	if !is_arr { return nil, false }
	out = make([]string, len(arr), allocator)
	for v, i in arr {
		s, sok := plug.value_as_string(v)
		if !sok { return nil, false }
		out[i] = s
	}
	return out, true
}

// arg_struct fills `dst` (a struct or Sizing/Inset) from argument `idx` via
// reflection. Returns false when the argument is missing or not a table/number.
arg_struct :: proc(call: ^Call, args: []plug.Value, idx: int, dst: ^$T) -> bool {
	if call == nil || idx < 0 || idx >= len(args) { return false }
	v := args[idx]
	_, is_table := v.(map[string]plug.Value)
	_, is_num := plug.value_as_f64(v)
	if !is_table && !is_num { return false }
	cache := call.cache
	tmp: Reflect_Cache
	if cache == nil && call.registry != nil { cache = &call.registry.reflect }
	if cache == nil {
		reflect_cache_init(&tmp, context.temp_allocator)
		defer reflect_cache_destroy(&tmp)
		cache = &tmp
	}
	fill_from_value(cache, v, call.ctx, dst)
	return true
}

// result_value converts an Odin value to a binding result using the call's
// allocator and active UI context (so Px encodes as logical dp).
result_value :: proc(call: ^Call, v: any) -> plug.Value {
	al := context.allocator
	ctx: ^ui.Context = nil
	if call != nil {
		if call.allocator.procedure != nil { al = call.allocator }
		ctx = call.ctx
	}
	return to_value(v, al, ctx)
}

// result_list allocates a result slice of `n` elements owned by the call's
// scratch allocator.
result_list :: proc(call: ^Call, n: int) -> []plug.Value {
	al := context.temp_allocator
	if call != nil && call.allocator.procedure != nil { al = call.allocator }
	if n <= 0 { return nil }
	return make([]plug.Value, n, al)
}

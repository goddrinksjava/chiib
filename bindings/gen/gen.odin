package bindings_gen

// Automatic Odin-source binding generator for `chiib:bindings`.
//
// Scans a package's AST and emits direct zero-allocation `Host_IO` wrappers
// plus full `bind.Proc_Spec` metadata (real parameter names, types, defaults,
// and `Param_Role`) — no polymorphic `typed.odin` overload table required.
//
// Conventions honored from declaration doc comments:
//   // bind: skip            exclude the declaration
//   // bind: name=alias      expose under a different script name
//   // bind: doc=text        override the generated doc text
// Declarations marked `@(private)`, `@(private="file")`, `@(private="package")`,
// `@(init)`, `@(fini)`, or `@(test)` are never included. Generic/polymorphic
// procedures and foreign procedures are skipped.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:odin/ast"
import "core:odin/parser"

Generate_Options :: struct {
	module_name:           string,   // script/global module name; defaults to package name
	doc:                   string,   // module doc comment
	out_path:              string,   // defaults to <package_dir>/bindings_gen.odin
	func_name:             string,   // generated function name; default "register_bindings_generated"
	standalone:            bool,     // emit register_bindings wrapper if absent
	no_standalone:         bool,     // suppress register_bindings wrapper even if absent
	target_pkg:            string,   // emitted package name; defaults to scanned package name
	source_import:         string,   // optional import path for scanned package when generating cross-package
	source_alias:          string,   // alias for source_import (e.g. "m3")
	extra_imports:         []string, // extra import lines (e.g. `ui "chiib:ui"`)
	include_names:         []string, // if non-empty, only emit declarations with these Odin names
	preserve_scope_suffix: bool,     // keep trailing "_scope" on @(deferred_in) script names
}

@(private = "file")
Doc_Info :: struct {
	doc:     string,
	name:    string,
	skip:    bool,
	has_doc: bool,
}

@(private = "file")
Param_Info :: struct {
	name:         string,
	type_src:     string,
	default_src:  string,
	has_default:  bool,
	inject_kind:  Inject_Kind,
	is_inout:     bool,
	script_type:  string,
}

@(private = "file")
Inject_Kind :: enum u8 {
	None,
	Ui_Context,
	Bind_Call,
	Source_Loc,
	Raw_User,
	State_Ptr,
}

@(private = "file")
State_Hooks :: struct {
	state_structs: map[string]bool,   // Foo_State -> true iff declared as a struct (not enum)
	init_procs:    map[string]string, // State_Type_Name -> single-arg init proc name
	destroy_procs: map[string]string, // State_Type_Name -> destroy proc name
}

@(private = "file")
Ret_Info :: struct {
	name:        string,
	type_src:    string,
	is_error:    bool,
	script_type: string,
}

@(private = "file")
expr_src :: proc(file: ^ast.File, e: ^ast.Expr) -> string {
	if file == nil || e == nil { return "" }
	lo := e.pos.offset
	hi := e.end.offset
	if lo < 0 || hi <= lo || hi > len(file.src) { return "" }
	return strings.trim_space(file.src[lo:hi])
}

@(private = "file")
attr_name :: proc(e: ^ast.Expr) -> string {
	if e == nil { return "" }
	#partial switch v in e.derived_expr {
	case ^ast.Ident:         return v.name
	case ^ast.Field_Value:   return attr_name(v.field)
	case ^ast.Call_Expr:     return attr_name(v.expr)
	case ^ast.Selector_Expr: return v.field != nil ? v.field.name : ""
	}
	return ""
}

@(private = "file")
attr_value_ident :: proc(e: ^ast.Expr) -> string {
	if e == nil { return "" }
	if id, ok := e.derived_expr.(^ast.Ident); ok { return id.name }
	return ""
}

@(private = "file")
find_deferred_attribute :: proc(vd: ^ast.Value_Decl) -> (close_name: string, mode: string, ok: bool) {
	for attr in vd.attributes {
		for elem in attr.elems {
			name := ""
			value := ""
			#partial switch v in elem.derived_expr {
			case ^ast.Field_Value:
				name = attr_name(v.field)
				value = attr_value_ident(v.value)
			case ^ast.Ident:
				name = v.name
			}
			if (name == "deferred_in" || name == "deferred_in_out") && len(value) > 0 {
				return value, name, true
			}
		}
	}
	return "", "", false
}

@(private = "file")
decl_skipped_by_attr :: proc(vd: ^ast.Value_Decl) -> bool {
	for attr in vd.attributes {
		for elem in attr.elems {
			switch attr_name(elem) {
			case "private", "init", "fini", "test", "export":
				return true
			}
		}
	}
	return false
}

@(private = "file")
parse_docs :: proc(docs: ^ast.Comment_Group) -> Doc_Info {
	info: Doc_Info
	if docs == nil { return info }
	lines: [dynamic]string
	defer delete(lines)
	for tok in docs.list {
		text := tok.text
		if tok.kind == .Comment {
			if strings.has_prefix(text, "//") {
				text = text[2:]
			} else if strings.has_prefix(text, "/*") {
				text = strings.trim_prefix(text, "/*")
				text = strings.trim_suffix(text, "*/")
			}
		}
		rest := text
		for raw_line in strings.split_lines_iterator(&rest) {
			line := strings.trim_space(raw_line)
			if strings.has_prefix(line, "*") { line = strings.trim_space(line[1:]) }
			if len(line) == 0 { continue }
			lower := strings.to_lower(line, context.temp_allocator)
			if strings.has_prefix(lower, "bind:") || strings.has_prefix(lower, "bind ") {
				dir := strings.trim_space(line[5:])
				dlower := strings.to_lower(dir, context.temp_allocator)
				if dlower == "skip" || dlower == "hidden" {
					info.skip = true
				} else if strings.has_prefix(dlower, "name=") {
					info.name = strings.trim_space(dir[5:])
				} else if strings.has_prefix(dlower, "doc=") || strings.has_prefix(dlower, "doc ") {
					info.doc = strings.trim_space(dir[4:])
					info.has_doc = true
				}
				continue
			}
			append(&lines, line)
		}
	}
	if len(lines) > 0 && !info.has_doc {
		sb: strings.Builder
		strings.builder_init(&sb, context.temp_allocator)
		for line, i in lines {
			if i > 0 { strings.write_byte(&sb, '\n') }
			strings.write_string(&sb, line)
		}
		info.doc = strings.to_string(sb)
	}
	return info
}

@(private = "file")
write_quoted :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0 ..< len(s) {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(sb, `\"`)
		case '\\': strings.write_string(sb, `\\`)
		case '\n': strings.write_string(sb, `\n`)
		case '\r': strings.write_string(sb, `\r`)
		case '\t': strings.write_string(sb, `\t`)
		case:      strings.write_byte(sb, ch)
		}
	}
	strings.write_byte(sb, '"')
}

@(private = "file")
plain_doc_only :: proc(docs: ^ast.Comment_Group) -> string {
	info := parse_docs(docs)
	return info.doc
}

@(private = "file")
collect_struct_field_docs :: proc(st: ^ast.Struct_Type) -> []string {
	if st == nil || st.fields == nil { return nil }
	entries := make([dynamic]string, 0, 4, context.temp_allocator)
	for field in st.fields.list {
		if field == nil { continue }
		doc := plain_doc_only(field.docs)
		if len(doc) == 0 { continue }
		for n in field.names {
			if id, ok := n.derived_expr.(^ast.Ident); ok {
				if len(id.name) > 0 && id.name[0] == '_' { continue }
				sb: strings.Builder
				strings.builder_init(&sb, context.temp_allocator)
				strings.write_string(&sb, "{field = ")
				write_quoted(&sb, id.name)
				strings.write_string(&sb, ", doc = ")
				write_quoted(&sb, doc)
				strings.write_string(&sb, "}")
				append(&entries, strings.to_string(sb))
			}
		}
	}
	return entries[:]
}

@(private = "file")
decl_single_name :: proc(vd: ^ast.Value_Decl) -> (string, bool) {
	if len(vd.names) != 1 { return "", false }
	id, ok := vd.names[0].derived_expr.(^ast.Ident)
	if !ok || len(id.name) == 0 { return "", false }
	return id.name, true
}

@(private = "file")
odin_type_to_script :: proc(ts: string) -> string {
	t := strings.trim_space(ts)
	if strings.has_prefix(t, "^") {
		inner := strings.trim_space(t[1:])
		if inner == "[dynamic]u8" { return "string" }
		return odin_type_to_script(inner)
	}
	switch t {
	case "bool":
		return "boolean"
	case "string":
		return "string"
	case "int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "f32", "f64",
	     "ui.Px", "ui.Packed_Color", "Px", "Packed_Color":
		return "number"
	}
	if strings.has_prefix(t, "Maybe(") && strings.has_suffix(t, ")") {
		return fmt.tprintf("%s?", odin_type_to_script(t[6:len(t) - 1]))
	}
	if dot := strings.last_index_byte(t, '.'); dot >= 0 {
		return t[dot + 1:]
	}
	return len(t) > 0 ? t : "any"
}

@(private = "file")
state_type_base :: proc(type_src: string) -> (string, bool) {
	t := strings.trim_space(type_src)
	if !strings.has_prefix(t, "^") { return "", false }
	inner := strings.trim_space(t[1:])
	if dot := strings.last_index_byte(inner, '.'); dot >= 0 {
		inner = inner[dot + 1:]
	}
	if !strings.has_suffix(inner, "_State") { return "", false }
	return inner, true
}

@(private = "file")
fnv64_str :: proc(s: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(s) {
		h ~= u64(s[i])
		h *= 0x100000001b3
	}
	return h
}

@(private = "file")
mark_state_ptr_params :: proc(params: []Param_Info, state_structs: ^map[string]bool) {
	if state_structs == nil { return }
	has_key := false
	for p in params {
		if p.inject_kind == .None && p.name == "key" && p.type_src == "u64" {
			has_key = true
			break
		}
	}
	if !has_key { return }
	for &p in params {
		if p.inject_kind != .None { continue }
		if base, ok := state_type_base(p.type_src); ok && state_structs[base] {
			p.inject_kind = .State_Ptr
			p.is_inout = false
		}
	}
}

@(private = "file")
classify_inject :: proc(type_src: string) -> Inject_Kind {
	t := strings.trim_space(type_src)
	if strings.has_suffix(t, ".Context") && strings.has_prefix(t, "^") { return .Ui_Context }
	if strings.has_suffix(t, ".Call") && strings.has_prefix(t, "^") { return .Bind_Call }
	if strings.has_suffix(t, "Source_Code_Location") { return .Source_Loc }
	if t == "rawptr" { return .Raw_User }
	return .None
}

@(private = "file")
extract_params :: proc(file: ^ast.File, pt: ^ast.Proc_Type) -> []Param_Info {
	if pt == nil || pt.params == nil { return nil }
	out := make([dynamic]Param_Info, 0, 8, context.temp_allocator)
	for field in pt.params.list {
		if field == nil { continue }
		ts := expr_src(file, field.type)
		ds := expr_src(file, field.default_value)
		has_def := field.default_value != nil && len(ds) > 0
		if len(ts) == 0 && has_def {
			// Infer basic type from default literal when Odin omits explicit type.
			switch {
			case ds == "true" || ds == "false": ts = "bool"
			case strings.has_prefix(ds, `"`):   ts = "string"
			case strings.contains(ds, "."):     ts = "f32"
			case ds == "#caller_location":      ts = "runtime.Source_Code_Location"
			case:                               ts = "int"
			}
		}
		inj := classify_inject(ts)
		is_inout := inj == .None && strings.has_prefix(ts, "^")
		stype := odin_type_to_script(ts)
		if has_def && !strings.has_suffix(stype, "?") {
			stype = fmt.tprintf("%s?", stype)
		}
		if len(field.names) == 0 {
			append(&out, Param_Info{
				name        = fmt.tprintf("arg%d", len(out)),
				type_src    = ts,
				default_src = ds,
				has_default = has_def,
				inject_kind = inj,
				is_inout    = is_inout,
				script_type = stype,
			})
		} else {
			for n in field.names {
				nm := expr_src(file, n)
				if len(nm) == 0 || nm == "_" { nm = fmt.tprintf("arg%d", len(out)) }
				append(&out, Param_Info{
					name        = nm,
					type_src    = ts,
					default_src = ds,
					has_default = has_def,
					inject_kind = inj,
					is_inout    = is_inout,
					script_type = stype,
				})
			}
		}
	}
	return out[:]
}

@(private = "file")
extract_results :: proc(file: ^ast.File, pt: ^ast.Proc_Type) -> []Ret_Info {
	if pt == nil || pt.results == nil { return nil }
	out := make([dynamic]Ret_Info, 0, 4, context.temp_allocator)
	for field in pt.results.list {
		if field == nil { continue }
		ts := expr_src(file, field.type)
		is_err := ts == "Error" || strings.has_suffix(ts, ".Error")
		stype := odin_type_to_script(ts)
		if len(field.names) == 0 {
			append(&out, Ret_Info{
				name        = fmt.tprintf("r%d", len(out)),
				type_src    = ts,
				is_error    = is_err,
				script_type = stype,
			})
		} else {
			for n in field.names {
				nm := expr_src(file, n)
				if len(nm) == 0 || nm == "_" { nm = fmt.tprintf("r%d", len(out)) }
				append(&out, Ret_Info{
					name        = nm,
					type_src    = ts,
					is_error    = is_err,
					script_type = stype,
				})
			}
		}
	}
	return out[:]
}

@(private = "file")
qualify_pkg_type :: proc(type_src, alias: string) -> string {
	if len(alias) == 0 || len(type_src) == 0 { return type_src }
	prefix := ""
	rest := type_src
	for len(rest) > 0 {
		if rest[0] == '^' {
			prefix = strings.concatenate({prefix, "^"}, context.temp_allocator)
			rest = rest[1:]
		} else if strings.has_prefix(rest, "[]") {
			prefix = strings.concatenate({prefix, "[]"}, context.temp_allocator)
			rest = rest[2:]
		} else {
			break
		}
	}
	if len(rest) == 0 || strings.contains_rune(rest, '.') { return type_src }
	if rest[0] >= 'A' && rest[0] <= 'Z' {
		return fmt.tprintf("%s%s.%s", prefix, alias, rest)
	}
	return type_src
}

@(private = "file")
qualify_pkg_default :: proc(def_src, alias: string) -> string {
	if len(alias) == 0 || len(def_src) == 0 { return def_src }
	if def_src[0] >= 'A' && def_src[0] <= 'Z' && !strings.contains_rune(def_src, '.') {
		return fmt.tprintf("%s.%s", alias, def_src)
	}
	return def_src
}

@(private = "file")
emit_state_ptr_arg :: proc(
	wrappers: ^strings.Builder,
	param_idx: int,
	key_var: string,
	p: Param_Info,
	source_alias: string,
	hooks: ^State_Hooks,
	needs_mem: ^bool,
) -> string {
	base, _ := state_type_base(p.type_src)
	qptr := qualify_pkg_type(p.type_src, source_alias)
	qval := strings.trim_prefix(qptr, "^")
	tag := fnv64_str(base)
	vname := fmt.tprintf("_st%d", param_idx)
	init_name := hooks != nil ? hooks.init_procs[base] : ""
	dest_name := hooks != nil ? hooks.destroy_procs[base] : ""
	dest_arg := ""
	if len(dest_name) > 0 {
		needs_mem^ = true
		qdest := len(source_alias) > 0 ? fmt.tprintf("%s.%s", source_alias, dest_name) : dest_name
		dest_arg = fmt.tprintf(", proc(ptr: rawptr, al: mem.Allocator) {{ %s(cast(%s)ptr); free(ptr, al) }}", qdest, qptr)
	}
	if len(init_name) > 0 {
		qinit := len(source_alias) > 0 ? fmt.tprintf("%s.%s", source_alias, init_name) : init_name
		fmt.sbprintf(wrappers, "\t%s, _ex%d := bind.user_state_ex(call.state, u64(0x%X), %s, %s%s)\n", vname, param_idx, tag, key_var, qval, dest_arg)
		fmt.sbprintf(wrappers, "\tif !_ex%d {{ %s(%s) }}\n", param_idx, qinit, vname)
	} else {
		fmt.sbprintf(wrappers, "\t%s := bind.user_state(call.state, u64(0x%X), %s, %s%s)\n", vname, tag, key_var, qval, dest_arg)
	}
	return vname
}

@(private = "file")
emit_proc_wrapper :: proc(
	wrappers: ^strings.Builder,
	reg_sb: ^strings.Builder,
	proc_name: string,
	call_target: string,
	source_alias: string,
	script_name: string,
	doc: string,
	params: []Param_Info,
	results: []Ret_Info,
	hooks: ^State_Hooks,
	needs_mem: ^bool,
) {
	wname := fmt.tprintf("_bind_%s", proc_name)
	fmt.sbprintf(wrappers, "@(private = \"file\")\n%s :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {{\n", wname)
	strings.write_string(wrappers, "\tif call == nil || call.io == nil { return nil, bind.Error{message = \"Host_IO required\"} }\n")
	strings.write_string(wrappers, "\tio := call.io\n")

	needs_ctx := false
	needs_state := false
	key_var := "u64(0)"
	for p, i in params {
		if p.inject_kind == .Ui_Context { needs_ctx = true }
		if p.inject_kind == .State_Ptr { needs_state = true }
		if p.inject_kind == .None && p.name == "key" && p.type_src == "u64" {
			key_var = fmt.tprintf("_a%d", i)
		}
	}
	if needs_ctx {
		strings.write_string(wrappers, "\tif call.ctx == nil { return nil, bind.Error{message = \"UI call requires an active frame context\"} }\n")
	}
	if needs_state {
		strings.write_string(wrappers, "\tif call.state == nil { return nil, bind.Error{message = \"UI call requires a State_Store\"} }\n")
	}

	script_idx := 0
	call_args := make([dynamic]string, 0, len(params), context.temp_allocator)
	for p, i in params {
		switch p.inject_kind {
		case .Ui_Context:
			append(&call_args, "call.ctx")
		case .Bind_Call:
			append(&call_args, "call")
		case .Source_Loc:
			append(&call_args, "call.loc")
		case .Raw_User:
			append(&call_args, "call.user")
		case .State_Ptr:
			append(&call_args, emit_state_ptr_arg(wrappers, i, key_var, p, source_alias, hooks, needs_mem))
		case .None:
			vname := fmt.tprintf("_a%d", i)
			qtype := qualify_pkg_type(p.type_src, source_alias)
			if p.has_default && !p.is_inout && p.default_src != "#caller_location" {
				qdef := qualify_pkg_default(p.default_src, source_alias)
				fmt.sbprintf(wrappers, "\t%s: %s = %s\n", vname, qtype, qdef)
				fmt.sbprintf(wrappers, "\tif %d < io.argc && io.arg_kind(io.user, %d) != .Nil {{\n", script_idx, script_idx)
				fmt.sbprintf(wrappers, "\t\tv, ok := bind.decode_arg_io(%s, call, %d)\n", qtype, script_idx)
				strings.write_string(wrappers, "\t\tif !ok { return nil, bind.Error{message = \"invalid argument\"} }\n")
				fmt.sbprintf(wrappers, "\t\t%s = v\n\t}}\n", vname)
			} else if p.has_default && p.is_inout && p.default_src == "nil" {
				fmt.sbprintf(wrappers, "\t%s, _ := bind.decode_arg_io(%s, call, %d)\n", vname, qtype, script_idx)
			} else {
				fmt.sbprintf(wrappers, "\t%s, _ok%d := bind.decode_arg_io(%s, call, %d)\n", vname, i, qtype, script_idx)
				fmt.sbprintf(wrappers, "\tif !_ok%d {{ return nil, bind.Error{{message = \"invalid argument\"}} }}\n", i)
			}
			append(&call_args, vname)
			script_idx += 1
		}
	}

	// Emit call + result captures.
	strings.write_byte(wrappers, '\t')
	if len(results) > 0 {
		for _, i in results {
			if i > 0 { strings.write_string(wrappers, ", ") }
			fmt.sbprintf(wrappers, "_r%d", i)
		}
		strings.write_string(wrappers, " := ")
	}
	fmt.sbprintf(wrappers, "%s(%s)\n", call_target, strings.join(call_args[:], ", ", context.temp_allocator))

	// Check trailing Error result.
	for r, i in results {
		if r.is_error {
			fmt.sbprintf(wrappers, "\tif len(_r%d.message) > 0 {{ return nil, _r%d }}\n", i, i)
		}
	}

	// Push mutated in_out params first, then non-Error returns.
	for p, i in params {
		if p.is_inout {
			fmt.sbprintf(wrappers, "\tbind.inout_push_io(call, _a%d)\n", i)
		}
	}
	for r, i in results {
		if !r.is_error {
			fmt.sbprintf(wrappers, "\tbind.push_result_io(call, _r%d)\n", i)
		}
	}
	strings.write_string(wrappers, "\treturn nil, {}\n}\n\n")

	// Emit registration with full Proc_Spec.
	strings.write_string(reg_sb, "\tbind.add_fast_proc(m, bind.Proc_Spec{name = ")
	write_quoted(reg_sb, script_name)
	strings.write_string(reg_sb, ", doc = ")
	write_quoted(reg_sb, doc)

	// Params spec
	has_p := false
	for p in params { if p.inject_kind == .None { has_p = true; break } }
	if has_p {
		strings.write_string(reg_sb, ", params = {")
		first := true
		for p in params {
			if p.inject_kind != .None { continue }
			if !first { strings.write_string(reg_sb, ", ") }
			first = false
			strings.write_string(reg_sb, "{name = ")
			write_quoted(reg_sb, p.name)
			strings.write_string(reg_sb, ", type_str = ")
			write_quoted(reg_sb, p.script_type)
			if p.is_inout { strings.write_string(reg_sb, ", role = .In_Out") }
			strings.write_byte(reg_sb, '}')
		}
		strings.write_byte(reg_sb, '}')
	}

	// Returns spec (in_out params + non-Error results)
	has_r := false
	for p in params { if p.is_inout { has_r = true; break } }
	for r in results { if !r.is_error { has_r = true; break } }
	if has_r {
		strings.write_string(reg_sb, ", returns = {")
		first := true
		for p in params {
			if !p.is_inout { continue }
			if !first { strings.write_string(reg_sb, ", ") }
			first = false
			strings.write_string(reg_sb, "{name = ")
			write_quoted(reg_sb, p.name)
			strings.write_string(reg_sb, ", type_str = ")
			write_quoted(reg_sb, strings.trim_suffix(p.script_type, "?"))
			strings.write_string(reg_sb, ", role = .In_Out}")
		}
		for r in results {
			if r.is_error { continue }
			if !first { strings.write_string(reg_sb, ", ") }
			first = false
			strings.write_string(reg_sb, "{name = ")
			write_quoted(reg_sb, r.name)
			strings.write_string(reg_sb, ", type_str = ")
			write_quoted(reg_sb, r.script_type)
			strings.write_byte(reg_sb, '}')
		}
		strings.write_byte(reg_sb, '}')
	}

	fmt.sbprintf(reg_sb, "}}, %s)", wname)
}

@(private = "file")
emit_scope_wrapper :: proc(
	wrappers: ^strings.Builder,
	reg_sb: ^strings.Builder,
	open_name: string,
	call_target: string,
	source_alias: string,
	close_name: string,
	mode: string,
	script_name: string,
	doc: string,
	params: []Param_Info,
	results: []Ret_Info,
	hooks: ^State_Hooks,
	needs_mem: ^bool,
) {
	wname := fmt.tprintf("_bind_%s", open_name)
	fmt.sbprintf(wrappers, "@(private = \"file\")\n%s :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {{\n", wname)
	strings.write_string(wrappers, "\tif call == nil || call.io == nil { return nil, bind.Error{message = \"Host_IO required\"} }\n")
	strings.write_string(wrappers, "\tio := call.io\n")

	needs_ctx := false
	needs_state := false
	key_var := "u64(0)"
	for p, i in params {
		if p.inject_kind == .Ui_Context { needs_ctx = true }
		if p.inject_kind == .State_Ptr { needs_state = true }
		if p.inject_kind == .None && p.name == "key" && p.type_src == "u64" {
			key_var = fmt.tprintf("_a%d", i)
		}
	}
	if needs_ctx {
		strings.write_string(wrappers, "\tif call.ctx == nil { return nil, bind.Error{message = \"UI scope requires an active frame context\"} }\n")
	}
	if needs_state {
		strings.write_string(wrappers, "\tif call.state == nil { return nil, bind.Error{message = \"UI scope requires a State_Store\"} }\n")
	}

	strings.write_string(wrappers, "\tbody_idx := -1\n")
	strings.write_string(wrappers, "\tif io.argc >= 1 && io.arg_is_fn(io.user, io.argc - 1) { body_idx = io.argc - 1 }\n")

	script_idx := 0
	call_args := make([dynamic]string, 0, len(params), context.temp_allocator)
	for p, i in params {
		switch p.inject_kind {
		case .Ui_Context:
			append(&call_args, "call.ctx")
		case .Bind_Call:
			append(&call_args, "call")
		case .Source_Loc:
			append(&call_args, "call.loc")
		case .Raw_User:
			append(&call_args, "call.user")
		case .State_Ptr:
			append(&call_args, emit_state_ptr_arg(wrappers, i, key_var, p, source_alias, hooks, needs_mem))
		case .None:
			vname := fmt.tprintf("_a%d", i)
			qtype := qualify_pkg_type(p.type_src, source_alias)
			if p.has_default && !p.is_inout && p.default_src != "#caller_location" {
				qdef := qualify_pkg_default(p.default_src, source_alias)
				fmt.sbprintf(wrappers, "\t%s: %s = %s\n", vname, qtype, qdef)
				fmt.sbprintf(wrappers, "\tif %d < io.argc && %d != body_idx && io.arg_kind(io.user, %d) != .Nil {{\n", script_idx, script_idx, script_idx)
				fmt.sbprintf(wrappers, "\t\tv, ok := bind.decode_arg_io(%s, call, %d)\n", qtype, script_idx)
				strings.write_string(wrappers, "\t\tif !ok { return nil, bind.Error{message = \"invalid argument\"} }\n")
				fmt.sbprintf(wrappers, "\t\t%s = v\n\t}}\n", vname)
			} else {
				fmt.sbprintf(wrappers, "\t%s, _ok%d := bind.decode_arg_io(%s, call, %d)\n", vname, i, qtype, script_idx)
				fmt.sbprintf(wrappers, "\tif !_ok%d {{ return nil, bind.Error{{message = \"invalid argument\"}} }}\n", i)
			}
			append(&call_args, vname)
			script_idx += 1
		}
	}

	args_joined := strings.join(call_args[:], ", ", context.temp_allocator)
	_ = close_name
	_ = mode
	strings.write_string(wrappers, "\t_body_err := \"\"\n")
	extra_rets := 0
	if len(results) > 1 {
		extra_rets = len(results) - 1
		ret_names := make([dynamic]string, 0, len(results), context.temp_allocator)
		for i in 0..<extra_rets {
			append(&ret_names, fmt.tprintf("_r%d", i))
		}
		append(&ret_names, "_open")
		fmt.sbprintf(wrappers, "\t%s := %s(%s)\n", strings.join(ret_names[:], ", ", context.temp_allocator), call_target, args_joined)
		strings.write_string(wrappers, "\tif _open {\n")
		strings.write_string(wrappers, "\t\tif body_idx >= 0 {\n")
		strings.write_string(wrappers, "\t\t\tif bok, berr := io.call_body(io.user, body_idx); !bok { _body_err = berr }\n")
		strings.write_string(wrappers, "\t\t}\n\t}\n")
	} else if len(results) == 1 {
		fmt.sbprintf(wrappers, "\tif %s(%s) {{\n", call_target, args_joined)
		strings.write_string(wrappers, "\t\tif body_idx >= 0 {\n")
		strings.write_string(wrappers, "\t\t\tif bok, berr := io.call_body(io.user, body_idx); !bok { _body_err = berr }\n")
		strings.write_string(wrappers, "\t\t}\n\t}\n")
	} else {
		fmt.sbprintf(wrappers, "\t%s(%s)\n", call_target, args_joined)
		strings.write_string(wrappers, "\tif body_idx >= 0 {\n")
		strings.write_string(wrappers, "\t\tif bok, berr := io.call_body(io.user, body_idx); !bok { _body_err = berr }\n")
		strings.write_string(wrappers, "\t}\n")
	}
	strings.write_string(wrappers, "\tif len(_body_err) > 0 { return nil, bind.Error{message = _body_err} }\n")
	for i in 0..<extra_rets {
		fmt.sbprintf(wrappers, "\tbind.push_result_io(call, _r%d)\n", i)
	}
	strings.write_string(wrappers, "\treturn nil, {}\n}\n\n")

	strings.write_string(reg_sb, "\tbind.add_fast_proc(m, bind.Proc_Spec{name = ")
	write_quoted(reg_sb, script_name)
	strings.write_string(reg_sb, ", doc = ")
	write_quoted(reg_sb, doc)
	strings.write_string(reg_sb, ", params = {")
	first := true
	for p in params {
		if p.inject_kind != .None { continue }
		if !first { strings.write_string(reg_sb, ", ") }
		first = false
		strings.write_string(reg_sb, "{name = ")
		write_quoted(reg_sb, p.name)
		strings.write_string(reg_sb, ", type_str = ")
		write_quoted(reg_sb, p.script_type)
		strings.write_byte(reg_sb, '}')
	}
	if !first { strings.write_string(reg_sb, ", ") }
	strings.write_string(reg_sb, "{name = \"body\", type_str = \"() -> ()\", role = .Scope_Body}}")
	if extra_rets > 0 {
		strings.write_string(reg_sb, ", returns = {")
		for i in 0..<extra_rets {
			if i > 0 { strings.write_string(reg_sb, ", ") }
			strings.write_string(reg_sb, "{name = ")
			write_quoted(reg_sb, results[i].name)
			strings.write_string(reg_sb, ", type_str = ")
			write_quoted(reg_sb, results[i].script_type)
			strings.write_byte(reg_sb, '}')
		}
		strings.write_byte(reg_sb, '}')
	}
	fmt.sbprintf(reg_sb, "}}, %s)", wname)
}

// generate_source builds the generated Odin registration source for the
// package in `package_dir` without writing any file.
generate_source :: proc(package_dir: string, opts: Generate_Options) -> (source: string, ok: bool, err: string) {
	caller_alloc := context.allocator
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, caller_alloc, caller_alloc)
	defer mem.dynamic_arena_destroy(&arena)
	context.allocator = mem.dynamic_arena_allocator(&arena)
	pkg, pok := parser.parse_package_from_path(package_dir)
	context.allocator = caller_alloc
	if !pok || pkg == nil { return "", false, "failed to parse Odin package" }
	module_name := len(opts.module_name) > 0 ? opts.module_name : pkg.name
	func_name := len(opts.func_name) > 0 ? opts.func_name : "register_bindings_generated"

	paths: [dynamic]string
	defer delete(paths)
	for path in pkg.files {
		if strings.contains(path, "bindings_gen.odin") { continue }
		append(&paths, path)
	}
	slice.sort(paths[:])

	has_hand_register := false
	entries: [dynamic]string
	defer delete(entries)
	wrappers_sb: strings.Builder
	strings.builder_init(&wrappers_sb, context.temp_allocator)
	close_names: map[string]bool
	defer delete(close_names)
	hooks: State_Hooks
	defer delete(hooks.state_structs)
	defer delete(hooks.init_procs)
	defer delete(hooks.destroy_procs)

	for path in paths {
		file := pkg.files[path]
		if file == nil || strings.contains(file.src, "Code generated by `chiib bindings generate`") { continue }
		for stmt in file.decls {
			vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd == nil { continue }
			if cn, _, found := find_deferred_attribute(vd); found { close_names[cn] = true }
			if decl_skipped_by_attr(vd) || len(vd.values) != 1 { continue }
			pname, pok := decl_single_name(vd)
			if !pok { continue }
			if st, is_st := vd.values[0].derived_expr.(^ast.Struct_Type); is_st && st != nil {
				if strings.has_suffix(pname, "_State") {
					hooks.state_structs[pname] = true
				}
				continue
			}
			pl, is_pl := vd.values[0].derived_expr.(^ast.Proc_Lit)
			if !is_pl || pl == nil || pl.type == nil || pl.type.generic || pl.body == nil { continue }
			ps := extract_params(file, pl.type)
			if len(ps) == 0 { continue }
			if sbase, sok := state_type_base(ps[0].type_src); sok {
				// Single-required-arg init/destroy procs on ^Foo_State.
				req_count := 0
				for p in ps { if !p.has_default { req_count += 1 } }
				if req_count == 1 {
					if strings.has_suffix(pname, "_destroy") {
						hooks.destroy_procs[sbase] = pname
					} else if strings.has_suffix(pname, "_init") {
						hooks.init_procs[sbase] = pname
					}
				}
			}
		}
	}

	include_set: map[string]bool
	defer delete(include_set)
	for n in opts.include_names { include_set[n] = true }

	has_wrappers := false
	needs_mem := false
	for path in paths {
		file := pkg.files[path]
		if file == nil || strings.contains(file.src, "Code generated by `chiib bindings generate`") { continue }
		for stmt in file.decls {
			vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd == nil { continue }
			name, name_ok := decl_single_name(vd)
			if !name_ok { continue }
			if name == "register_bindings" { has_hand_register = true }
			if len(include_set) > 0 && !include_set[name] { continue }
			if decl_skipped_by_attr(vd) { continue }
			info := parse_docs(vd.docs)
			if info.skip { continue }
			if len(vd.values) != 1 { continue }
			val := vd.values[0].derived_expr
			script_name := len(info.name) > 0 ? info.name : name
			call_target := len(opts.source_alias) > 0 ? fmt.tprintf("%s.%s", opts.source_alias, name) : name
			#partial switch v in val {
			case ^ast.Proc_Lit:
				if v == nil || v.type == nil || v.type.generic || v.body == nil { continue }
				if len(v.where_clauses) > 0 { continue }
				params := extract_params(file, v.type)
				mark_state_ptr_params(params, &hooks.state_structs)
				results := extract_results(file, v.type)
				if close_name, mode, is_scope := find_deferred_attribute(vd); is_scope {
					if !opts.preserve_scope_suffix && len(info.name) == 0 && strings.has_suffix(script_name, "_scope") {
						script_name = script_name[:len(script_name) - len("_scope")]
					}
					reg_sb: strings.Builder
					strings.builder_init(&reg_sb, context.temp_allocator)
					emit_scope_wrapper(&wrappers_sb, &reg_sb, name, call_target, opts.source_alias, close_name, mode, script_name, info.doc, params, results, &hooks, &needs_mem)
					append(&entries, strings.clone(strings.to_string(reg_sb), context.temp_allocator))
					has_wrappers = true
					continue
				}
				if close_names[name] { continue }
				reg_sb: strings.Builder
				strings.builder_init(&reg_sb, context.temp_allocator)
				emit_proc_wrapper(&wrappers_sb, &reg_sb, name, call_target, opts.source_alias, script_name, info.doc, params, results, &hooks, &needs_mem)
				append(&entries, strings.clone(strings.to_string(reg_sb), context.temp_allocator))
				has_wrappers = true
			case ^ast.Struct_Type:
				if v == nil || v.poly_params != nil || len(v.where_clauses) > 0 { continue }
				fdocs := collect_struct_field_docs(v)
				sb: strings.Builder
				strings.builder_init(&sb, context.temp_allocator)
				if len(fdocs) > 0 {
					strings.write_string(&sb, "\tbind.add_type_docs(m, ")
				} else {
					strings.write_string(&sb, "\tbind.add_type(m, ")
				}
				write_quoted(&sb, script_name)
				strings.write_string(&sb, ", type_info_of(")
				strings.write_string(&sb, call_target)
				strings.write_string(&sb, "), ")
				write_quoted(&sb, info.doc)
				if len(fdocs) > 0 {
					strings.write_string(&sb, ", []bind.Field_Doc{")
					for fd, i in fdocs {
						if i > 0 { strings.write_string(&sb, ", ") }
						strings.write_string(&sb, fd)
					}
					strings.write_string(&sb, "}")
				}
				strings.write_string(&sb, ")")
				append(&entries, strings.clone(strings.to_string(sb), context.temp_allocator))
			case ^ast.Enum_Type:
				if v == nil { continue }
				sb: strings.Builder
				strings.builder_init(&sb, context.temp_allocator)
				strings.write_string(&sb, "\tbind.add_enum(m, ")
				write_quoted(&sb, script_name)
				strings.write_string(&sb, ", type_info_of(")
				strings.write_string(&sb, call_target)
				strings.write_string(&sb, "), ")
				write_quoted(&sb, info.doc)
				strings.write_string(&sb, ")")
				append(&entries, strings.clone(strings.to_string(sb), context.temp_allocator))
			}
		}
	}

	out_pkg := len(opts.target_pkg) > 0 ? opts.target_pkg : pkg.name
	sb: strings.Builder
	strings.builder_init(&sb)
	strings.write_string(&sb, "// Code generated by `chiib bindings generate`; DO NOT EDIT.\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, out_pkg)
	strings.write_string(&sb, "\n\n")
	if needs_mem {
		strings.write_string(&sb, "import \"core:mem\"\n")
	}
	strings.write_string(&sb, "import bind \"chiib:bindings\"\n")
	if has_wrappers {
		strings.write_string(&sb, "import plug \"chiib:plugin\"\n")
	}
	if len(opts.source_import) > 0 {
		if len(opts.source_alias) > 0 {
			fmt.sbprintf(&sb, "import %s \"%s\"\n", opts.source_alias, opts.source_import)
		} else {
			fmt.sbprintf(&sb, "import \"%s\"\n", opts.source_import)
		}
	}
	for imp in opts.extra_imports {
		fmt.sbprintf(&sb, "import %s\n", imp)
	}
	strings.write_byte(&sb, '\n')
	if has_wrappers {
		strings.write_string(&sb, strings.to_string(wrappers_sb))
	}
	strings.write_string(&sb, "// ")
	strings.write_string(&sb, func_name)
	strings.write_string(&sb, " registers public ")
	strings.write_string(&sb, pkg.name)
	strings.write_string(&sb, " declarations on `m`.\n")
	strings.write_string(&sb, func_name)
	strings.write_string(&sb, " :: proc(m: ^bind.Module) {\n")
	for e in entries {
		strings.write_string(&sb, e)
		strings.write_byte(&sb, '\n')
	}
	strings.write_string(&sb, "}\n")
	if !opts.no_standalone && (opts.standalone || !has_hand_register) {
		strings.write_string(&sb, "\n// register_bindings creates the module and registers generated bindings.\n")
		strings.write_string(&sb, "register_bindings :: proc(reg: ^bind.Registry) {\n")
		strings.write_string(&sb, "\tm := bind.register_module(reg, ")
		write_quoted(&sb, module_name)
		strings.write_string(&sb, ", ")
		write_quoted(&sb, opts.doc)
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, "\t")
		strings.write_string(&sb, func_name)
		strings.write_string(&sb, "(m)\n}\n")
	}
	return strings.to_string(sb), true, ""
}

// generate writes the generated registration file for `package_dir` to
// `opts.out_path` (default `<package_dir>/bindings_gen.odin`).
generate :: proc(package_dir: string, opts: Generate_Options) -> (out_path: string, ok: bool, err: string) {
	out := len(opts.out_path) > 0 ? opts.out_path : fmt.tprintf("%s/bindings_gen.odin", package_dir)
	src, sok, serr := generate_source(package_dir, opts)
	if !sok { return out, false, serr }
	defer delete(src)
	if werr := os.write_entire_file(out, transmute([]u8)src); werr != nil {
		return out, false, fmt.aprintf("failed to write %s", out)
	}
	return out, true, ""
}

package bindings_gen

// Automatic Odin-source binding generator for chiib:bindings.
//
// Scans a package's AST and emits a small registration file that calls the
// typed `bindings.add_proc`/`add_type`/`add_enum` entry points for public
// declarations. Non-1:1 surfaces can opt out with `// bind: skip` or be added
// by a hand-written `register_bindings` hook (the generated function is
// `register_bindings_generated` when a hand-written hook already exists).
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
	module_name: string, // script/global module name; defaults to package name
	doc:         string, // module doc comment
	out_path:    string, // defaults to <package_dir>/bindings_gen.odin
	func_name:   string, // generated function name; default "register_bindings_generated"
	standalone:  bool,   // emit register_bindings wrapper if absent
}

@(private = "file")
Doc_Info :: struct {
	doc:       string,
	name:      string,
	skip:      bool,
	has_doc:   bool,
}

@(private = "file")
attr_name :: proc(e: ^ast.Expr) -> string {
	if e == nil { return "" }
	#partial switch v in e.derived_expr {
	case ^ast.Ident:        return v.name
	case ^ast.Field_Value:  return attr_name(v.field)
	case ^ast.Call_Expr:    return attr_name(v.expr)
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
			// strip leading '*' from block comments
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
				} else if strings.has_prefix(dlower, "doc=") {
					info.doc = strings.trim_space(dir[4:])
					info.has_doc = true
				} else if strings.has_prefix(dlower, "doc ") {
					info.doc = strings.trim_space(dir[4:])
					info.has_doc = true
				}
				continue
			}
			append(&lines, line)
		}
	}
	if len(lines) > 0 {
		sb: strings.Builder
		strings.builder_init(&sb, context.temp_allocator)
		for line, i in lines {
			if i > 0 { strings.write_byte(&sb, '\n') }
			strings.write_string(&sb, line)
		}
		if !info.has_doc {
			info.doc = strings.to_string(sb)
		}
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
		if len(doc) == 0 {
			// attach to next field with docs? Odin groups docs per field.
			continue
		}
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

// generate_source builds the generated Odin registration source for the
// package in `package_dir` without writing any file.
generate_source :: proc(package_dir: string, opts: Generate_Options) -> (source: string, ok: bool, err: string) {
	// AST nodes are arena-owned for the duration of generation; the returned
	// source is allocated with the caller's allocator after parsing.
	arena: mem.Arena
	arena_buf := make([]byte, 8 * 1024 * 1024, context.allocator)
	caller_alloc := context.allocator
	mem.arena_init(&arena, arena_buf)
	context.allocator = mem.arena_allocator(&arena)
	pkg, pok := parser.parse_package_from_path(package_dir)
	context.allocator = caller_alloc
	defer {
		mem.arena_free_all(&arena)
		delete(arena_buf, caller_alloc)
	}
	if !pok || pkg == nil { return "", false, "failed to parse Odin package" }
	module_name := len(opts.module_name) > 0 ? opts.module_name : pkg.name
	func_name := len(opts.func_name) > 0 ? opts.func_name : "register_bindings_generated"

	// Deterministic file order; ignore the generated file itself.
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
	close_names: map[string]bool
	defer delete(close_names)
	for path in paths {
		file := pkg.files[path]
		if file == nil || strings.contains(file.src, "Code generated by `chiib bindings generate`") { continue }
		for stmt in file.decls {
			vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd == nil { continue }
			if cn, _, ok := find_deferred_attribute(vd); ok { close_names[cn] = true }
		}
	}

	for path in paths {
		file := pkg.files[path]
		if file == nil { continue }
		if strings.contains(file.src, "Code generated by `chiib bindings generate`") { continue }
		for stmt in file.decls {
			vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd == nil { continue }
			name, name_ok := decl_single_name(vd)
			if !name_ok { continue }
			if name == "register_bindings" { has_hand_register = true }
			if decl_skipped_by_attr(vd) { continue }
			info := parse_docs(vd.docs)
			if info.skip { continue }
			if len(vd.values) != 1 { continue }
			val := vd.values[0].derived_expr
			script_name := len(info.name) > 0 ? info.name : name
			#partial switch v in val {
			case ^ast.Proc_Lit:
				if v == nil || v.type == nil || v.type.generic || v.body == nil { continue }
				if len(v.where_clauses) > 0 { continue }
				if close_name, mode, is_scope := find_deferred_attribute(vd); is_scope {
					if len(info.name) == 0 && strings.has_suffix(script_name, "_scope") {
						script_name = script_name[:len(script_name) - len("_scope")]
					}
					sb: strings.Builder
					strings.builder_init(&sb, context.temp_allocator)
					strings.write_string(&sb, "\tbind.add_scope_proc(m, ")
					write_quoted(&sb, script_name)
					strings.write_string(&sb, ", ")
					write_quoted(&sb, info.doc)
					strings.write_string(&sb, ", ")
					strings.write_string(&sb, name)
					strings.write_string(&sb, ", ")
					strings.write_string(&sb, close_name)
					if mode == "deferred_in_out" {
						strings.write_string(&sb, ", bind.Scope_Overrides{mode = .Deferred_In_Out}")
					}
					strings.write_string(&sb, ")")
					append(&entries, strings.clone(strings.to_string(sb), context.temp_allocator))
					continue
				}
				if close_names[name] { continue }
				sb: strings.Builder
				strings.builder_init(&sb, context.temp_allocator)
				strings.write_string(&sb, "\tbind.add_proc(m, ")
				write_quoted(&sb, script_name)
				strings.write_string(&sb, ", ")
				write_quoted(&sb, info.doc)
				strings.write_string(&sb, ", ")
				strings.write_string(&sb, name)
				strings.write_string(&sb, ")")
				append(&entries, strings.clone(strings.to_string(sb), context.temp_allocator))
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
				strings.write_string(&sb, name)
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
				strings.write_string(&sb, name)
				strings.write_string(&sb, "), ")
				write_quoted(&sb, info.doc)
				strings.write_string(&sb, ")")
				append(&entries, strings.clone(strings.to_string(sb), context.temp_allocator))
			case:
				// constants/groups/other declarations are not auto-registered
			}
		}
	}

	sb: strings.Builder
	strings.builder_init(&sb)
	strings.write_string(&sb, "// Code generated by `chiib bindings generate`; DO NOT EDIT.\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, pkg.name)
	strings.write_string(&sb, "\n\nimport bind \"chiib:bindings\"\n\n")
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
	if opts.standalone || !has_hand_register {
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


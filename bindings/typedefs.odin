package bindings

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import ui "chiib:ui"

// Target_Lang selects the output syntax for `emit_struct_type`,
// `emit_enum_type`, and `emit_module_defs`.
Target_Lang :: enum u8 {
	Luau,
	TypeScript,
	C_Header,
}

// Param_Spec describes one parameter or return value in a `Proc_Spec`.
Param_Spec :: struct {
	name:     string,
	type_str: string, // e.g. "string", "number", "boolean", "MapOpts?"
}

// Proc_Spec describes one exported procedure/widget in a `Module_Spec`.
Proc_Spec :: struct {
	name:    string,
	doc:     string,
	params:  []Param_Spec,
	returns: []Param_Spec,
}

// Type_Spec pairs an exported type name with its Odin `Type_Info`.
Type_Spec :: struct {
	name:    string,
	doc:     string,
	ti:      ^runtime.Type_Info,
	is_enum: bool,
}

// Module_Spec collects types, enums, and procedures exposed by a first-party
// or third-party Odin package so `emit_module_defs` can generate `.d.luau`,
// `.d.ts`, or `.h` definitions from one source of truth.
Module_Spec :: struct {
	allocator: mem.Allocator,
	name:      string,
	doc:       string,
	types:     [dynamic]Type_Spec,
	procs:     [dynamic]Proc_Spec,
}

// module_spec_init initializes a `Module_Spec` for module `name`.
module_spec_init :: proc(m: ^Module_Spec, name: string, doc := "", allocator := context.allocator) {
	m.allocator = allocator
	m.name = name
	m.doc = doc
	m.types = make([dynamic]Type_Spec, 0, 8, allocator)
	m.procs = make([dynamic]Proc_Spec, 0, 16, allocator)
}

// module_spec_destroy frees slices owned by `m`.
module_spec_destroy :: proc(m: ^Module_Spec) {
	if m == nil { return }
	delete(m.types)
	delete(m.procs)
}

// add_type registers a struct `Type_Info` on `m`.
add_type :: proc(m: ^Module_Spec, name: string, ti: ^runtime.Type_Info, doc := "") {
	append(&m.types, Type_Spec{name = name, doc = doc, ti = ti, is_enum = false})
}

// add_enum registers an enum `Type_Info` on `m`.
add_enum :: proc(m: ^Module_Spec, name: string, ti: ^runtime.Type_Info, doc := "") {
	append(&m.types, Type_Spec{name = name, doc = doc, ti = ti, is_enum = true})
}

// add_proc registers a procedure signature on `m`.
add_proc :: proc(m: ^Module_Spec, p: Proc_Spec) {
	append(&m.procs, p)
}

@(private = "file")
write_doc_comment :: proc(sb: ^strings.Builder, doc: string, indent: string, lang: Target_Lang) {
	if len(doc) == 0 { return }
	strings.write_string(sb, indent)
	switch lang {
	case .Luau:
		strings.write_string(sb, "-- ")
		strings.write_string(sb, doc)
		strings.write_byte(sb, '\n')
	case .TypeScript, .C_Header:
		strings.write_string(sb, "/** ")
		strings.write_string(sb, doc)
		strings.write_string(sb, " */\n")
	}
}

@(private = "file")
write_c_type :: proc(sb: ^strings.Builder, ti: ^runtime.Type_Info) -> bool {
	if ti == type_info_of(ui.Px) {
		strings.write_string(sb, "float")
		return true
	}
	if ti == type_info_of(ui.Packed_Color) {
		strings.write_string(sb, "uint32_t")
		return true
	}
	if ti == type_info_of(ui.Sizing) {
		strings.write_string(sb, "Chiib_Sizing")
		return true
	}
	if ti == type_info_of(ui.Inset) {
		strings.write_string(sb, "Chiib_Inset")
		return true
	}
	base := runtime.type_info_base(ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Boolean:
		strings.write_string(sb, "bool")
		return true
	case ^runtime.Type_Info_Integer:
		if v.signed {
			switch base.size {
			case 1: strings.write_string(sb, "int8_t")
			case 2: strings.write_string(sb, "int16_t")
			case 4: strings.write_string(sb, "int32_t")
			case 8: strings.write_string(sb, "int64_t")
			}
		} else {
			switch base.size {
			case 1: strings.write_string(sb, "uint8_t")
			case 2: strings.write_string(sb, "uint16_t")
			case 4: strings.write_string(sb, "uint32_t")
			case 8: strings.write_string(sb, "uint64_t")
			}
		}
		return true
	case ^runtime.Type_Info_Float:
		strings.write_string(sb, base.size == 4 ? "float" : "double")
		return true
	case ^runtime.Type_Info_String:
		if v.is_cstring { return false }
		strings.write_string(sb, "Chiib_Str")
		return true
	case ^runtime.Type_Info_Enum:
		return write_c_type(sb, v.base)
	}
	return false
}

@(private = "file")
write_type_expr :: proc(sb: ^strings.Builder, ti: ^runtime.Type_Info, lang: Target_Lang) -> bool {
	if lang == .C_Header {
		return write_c_type(sb, ti)
	}
	if ti == type_info_of(ui.Px) || ti == type_info_of(ui.Packed_Color) {
		strings.write_string(sb, "number")
		return true
	}
	if ti == type_info_of(ui.Sizing) {
		strings.write_string(sb, lang == .Luau ? "(Sizing | number)" : "Sizing | number")
		return true
	}
	if ti == type_info_of(ui.Inset) {
		strings.write_string(sb, "Inset")
		return true
	}
	base := runtime.type_info_base(ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Boolean:
		strings.write_string(sb, "boolean")
		return true
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Float:
		strings.write_string(sb, "number")
		return true
	case ^runtime.Type_Info_String:
		if v.is_cstring { return false }
		strings.write_string(sb, "string")
		return true
	case ^runtime.Type_Info_Enum:
		for name, i in v.names {
			if i > 0 { strings.write_string(sb, " | ") }
			strings.write_byte(sb, '"')
			lower := strings.to_lower(name, context.temp_allocator)
			strings.write_string(sb, lower)
			strings.write_byte(sb, '"')
		}
		return len(v.names) > 0
	case ^runtime.Type_Info_Union:
		if len(v.variants) == 1 && !v.no_nil {
			return write_type_expr(sb, v.variants[0], lang)
		}
		return false
	}
	return false
}

// emit_enum_type writes a Luau/TypeScript string-union type or a C `typedef enum`
// declaration for Odin enum `ti` into `sb`.
emit_enum_type :: proc(sb: ^strings.Builder, type_name: string, ti: ^runtime.Type_Info, lang: Target_Lang, doc := "") {
	base := runtime.type_info_base(ti)
	e, ok := base.variant.(^runtime.Type_Info_Enum)
	if !ok { return }

	write_doc_comment(sb, doc, "", lang)
	switch lang {
	case .Luau:
		strings.write_string(sb, "export type ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " = ")
		for name, i in e.names {
			if i > 0 { strings.write_string(sb, " | ") }
			strings.write_byte(sb, '"')
			strings.write_string(sb, strings.to_lower(name, context.temp_allocator))
			strings.write_byte(sb, '"')
		}
		strings.write_byte(sb, '\n')
	case .TypeScript:
		strings.write_string(sb, "export type ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " = ")
		for name, i in e.names {
			if i > 0 { strings.write_string(sb, " | ") }
			strings.write_byte(sb, '"')
			strings.write_string(sb, strings.to_lower(name, context.temp_allocator))
			strings.write_byte(sb, '"')
		}
		strings.write_string(sb, ";\n")
	case .C_Header:
		strings.write_string(sb, "typedef enum ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " {\n")
		for name, i in e.names {
			fmt.sbprintf(sb, "\t%s_%s = %d,\n", type_name, name, i64(e.values[i]))
		}
		strings.write_string(sb, "} ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, ";\n")
	}
}

// emit_struct_type writes a Luau `export type`, TypeScript `export interface`,
// or blittable C `typedef struct` declaration for Odin struct type `ti` into
// `sb`, honoring `bind:"skip"`, `bind:"name=..."`, and `bind:"doc=..."` tags.
emit_struct_type :: proc(sb: ^strings.Builder, type_name: string, ti: ^runtime.Type_Info, lang: Target_Lang, doc := "") {
	base := runtime.type_info_base(ti)
	s, ok := base.variant.(^runtime.Type_Info_Struct)
	if !ok { return }

	write_doc_comment(sb, doc, "", lang)
	switch lang {
	case .Luau:
		strings.write_string(sb, "export type ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " = {\n")
	case .TypeScript:
		strings.write_string(sb, "export interface ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " {\n")
	case .C_Header:
		strings.write_string(sb, "typedef struct ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, " {\n")
	}

	field_sb: strings.Builder
	strings.builder_init(&field_sb, context.temp_allocator)
	for i in 0 ..< int(s.field_count) {
		bt := parse_bind_tag(s.tags[i])
		if bt.skip { continue }
		fname := len(bt.name) > 0 ? bt.name : s.names[i]
		if len(fname) == 0 || fname == "_" { continue }
		strings.builder_reset(&field_sb)
		if !write_type_expr(&field_sb, s.types[i], lang) { continue }
		write_doc_comment(sb, bt.doc, "\t", lang)
		strings.write_byte(sb, '\t')
		switch lang {
		case .Luau:
			strings.write_string(sb, fname)
			strings.write_string(sb, ": (")
			strings.write_string(sb, strings.to_string(field_sb))
			strings.write_string(sb, ")?,\n")
		case .TypeScript:
			strings.write_string(sb, fname)
			strings.write_string(sb, "?: ")
			strings.write_string(sb, strings.to_string(field_sb))
			strings.write_string(sb, ";\n")
		case .C_Header:
			strings.write_string(sb, strings.to_string(field_sb))
			strings.write_byte(sb, ' ')
			strings.write_string(sb, fname)
			strings.write_string(sb, ";\n")
		}
	}
	if lang == .C_Header {
		strings.write_string(sb, "} ")
		strings.write_string(sb, type_name)
		strings.write_string(sb, ";\n")
	} else {
		strings.write_string(sb, "}\n")
	}
}

@(private = "file")
map_param_type_for_c :: proc(t: string) -> string {
	clean := strings.trim_suffix(t, "?")
	switch clean {
	case "string":  return "Chiib_Str"
	case "number":  return "double"
	case "boolean": return "bool"
	case "any":     return "void*"
	}
	return clean
}

// emit_module_defs writes a complete `.d.luau`, `.d.ts`, or `.h` module
// definition for `m` into `sb`. Third-party Odin packages can feed the `.Luau`
// output directly into `luau_analysis.load_defs` for full static type-checking.
emit_module_defs :: proc(sb: ^strings.Builder, m: ^Module_Spec, lang: Target_Lang) {
	write_doc_comment(sb, m.doc, "", lang)
	for ts in m.types {
		if ts.is_enum {
			emit_enum_type(sb, ts.name, ts.ti, lang, ts.doc)
		} else {
			emit_struct_type(sb, ts.name, ts.ti, lang, ts.doc)
		}
		strings.write_byte(sb, '\n')
	}
	if len(m.procs) == 0 { return }

	switch lang {
	case .Luau:
		strings.write_string(sb, "declare ")
		strings.write_string(sb, m.name)
		strings.write_string(sb, ": {\n")
		for p in m.procs {
			write_doc_comment(sb, p.doc, "\t", lang)
			strings.write_byte(sb, '\t')
			strings.write_string(sb, p.name)
			strings.write_string(sb, ": (")
			for param, i in p.params {
				if i > 0 { strings.write_string(sb, ", ") }
				strings.write_string(sb, param.name)
				strings.write_string(sb, ": ")
				strings.write_string(sb, param.type_str)
			}
			strings.write_string(sb, ") -> ")
			if len(p.returns) == 0 {
				strings.write_string(sb, "()")
			} else if len(p.returns) == 1 {
				strings.write_string(sb, p.returns[0].type_str)
			} else {
				strings.write_byte(sb, '(')
				for ret, i in p.returns {
					if i > 0 { strings.write_string(sb, ", ") }
					strings.write_string(sb, ret.type_str)
				}
				strings.write_byte(sb, ')')
			}
			strings.write_string(sb, ",\n")
		}
		strings.write_string(sb, "}\n")

	case .TypeScript:
		strings.write_string(sb, "export declare namespace ")
		strings.write_string(sb, m.name)
		strings.write_string(sb, " {\n")
		for p in m.procs {
			write_doc_comment(sb, p.doc, "\t", lang)
			strings.write_string(sb, "\tfunction ")
			strings.write_string(sb, p.name)
			strings.write_byte(sb, '(')
			for param, i in p.params {
				if i > 0 { strings.write_string(sb, ", ") }
				opt := strings.has_suffix(param.type_str, "?")
				strings.write_string(sb, param.name)
				if opt { strings.write_byte(sb, '?') }
				strings.write_string(sb, ": ")
				strings.write_string(sb, opt ? param.type_str[:len(param.type_str)-1] : param.type_str)
			}
			strings.write_string(sb, "): ")
			if len(p.returns) == 0 {
				strings.write_string(sb, "void")
			} else if len(p.returns) == 1 {
				strings.write_string(sb, p.returns[0].type_str)
			} else {
				strings.write_byte(sb, '[')
				for ret, i in p.returns {
					if i > 0 { strings.write_string(sb, ", ") }
					strings.write_string(sb, ret.type_str)
				}
				strings.write_byte(sb, ']')
			}
			strings.write_string(sb, ";\n")
		}
		strings.write_string(sb, "}\n")

	case .C_Header:
		for p in m.procs {
			write_doc_comment(sb, p.doc, "", lang)
			ret_c := len(p.returns) >= 1 ? map_param_type_for_c(p.returns[0].type_str) : "void"
			fmt.sbprintf(sb, "%s chiib_%s_%s(", ret_c, m.name, p.name)
			for param, i in p.params {
				if i > 0 { strings.write_string(sb, ", ") }
				fmt.sbprintf(sb, "%s %s", map_param_type_for_c(param.type_str), param.name)
			}
			strings.write_string(sb, ");\n")
		}
	}
}

package bindings

// Canonical JSON API Intermediate Representation (`api.json`).
//
// Exports a `Registry` (modules, types, enums, constants, and procedures with
// `Param_Role` semantics) as a stable, deterministic JSON document that drives
// `.d.luau`, `.d.ts`, `.h`, and external language projections (C#, Swift,
// Python, Rust) from one source of truth.

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"

API_IR :: struct {
	schema_version: int             `json:"schema_version"`,
	modules:        []API_Module_IR `json:"modules"`,
}

API_Module_IR :: struct {
	name:  string        `json:"name"`,
	doc:   string        `json:"doc,omitempty"`,
	types: []API_Type_IR `json:"types,omitempty"`,
	procs: []API_Proc_IR `json:"procs,omitempty"`,
}

API_Type_IR :: struct {
	name:     string         `json:"name"`,
	kind:     string         `json:"kind"`, // "struct" or "enum"
	doc:      string         `json:"doc,omitempty"`,
	fields:   []API_Field_IR `json:"fields,omitempty"`,
	variants: []string       `json:"variants,omitempty"`,
}

API_Field_IR :: struct {
	name:     string `json:"name"`,
	type:     string `json:"type"`,
	doc:      string `json:"doc,omitempty"`,
	readonly: bool   `json:"readonly,omitempty"`,
}

API_Proc_IR :: struct {
	name:    string         `json:"name"`,
	doc:     string         `json:"doc,omitempty"`,
	params:  []API_Param_IR `json:"params,omitempty"`,
	returns: []API_Param_IR `json:"returns,omitempty"`,
}

API_Param_IR :: struct {
	name: string `json:"name"`,
	type: string `json:"type"`,
	role: string `json:"role,omitempty"`, // omitted for "in"; "in_out"|"index"|"callback"|"scope_body"
}

@(private = "file")
role_to_string :: proc(r: Param_Role) -> string {
	switch r {
	case .In:         return ""
	case .In_Out:     return "in_out"
	case .Index:      return "index"
	case .Callback:   return "callback"
	case .Scope_Body: return "scope_body"
	}
	return ""
}

@(private = "file")
build_type_ir :: proc(ts: Type_Spec, al: mem.Allocator) -> API_Type_IR {
	if ts.is_enum {
		variants := make([dynamic]string, 0, 8, al)
		if ts.ti != nil {
			base := runtime.type_info_base(ts.ti)
			if e, ok := base.variant.(^runtime.Type_Info_Enum); ok {
				for nm in e.names {
					append(&variants, strings.to_lower(nm, al))
				}
			}
		}
		return API_Type_IR{
			name     = ts.name,
			kind     = "enum",
			doc      = ts.doc,
			variants = variants[:],
		}
	}

	fields := make([dynamic]API_Field_IR, 0, 8, al)
	if ts.ti != nil {
		base := runtime.type_info_base(ts.ti)
		if s, ok := base.variant.(^runtime.Type_Info_Struct); ok {
			for i in 0 ..< int(s.field_count) {
				bt := parse_bind_tag(s.tags[i])
				if !field_bind_visible(s.names[i], bt) { continue }
				fname := len(bt.name) > 0 ? bt.name : s.names[i]
				if len(fname) == 0 || fname == "_" { continue }
				fdoc := bt.doc
				if len(fdoc) == 0 {
					for fd in ts.field_docs {
						if fd.field == s.names[i] { fdoc = fd.doc; break }
					}
				}
				append(&fields, API_Field_IR{
					name     = fname,
					type     = type_name(s.types[i], .Luau),
					doc      = fdoc,
					readonly = bt.readonly,
				})
			}
		}
	}
	return API_Type_IR{
		name   = ts.name,
		kind   = "struct",
		doc    = ts.doc,
		fields = fields[:],
	}
}

@(private = "file")
build_params_ir :: proc(ps: []Param_Spec, al: mem.Allocator) -> []API_Param_IR {
	if len(ps) == 0 { return nil }
	out := make([]API_Param_IR, len(ps), al)
	for p, i in ps {
		out[i] = API_Param_IR{
			name = p.name,
			type = p.type_str,
			role = role_to_string(p.role),
		}
	}
	return out
}

// registry_to_api_ir converts all registered modules in `reg` into a canonical
// `API_IR` tree allocated with `allocator`.
registry_to_api_ir :: proc(reg: ^Registry, allocator := context.temp_allocator) -> API_IR {
	if reg == nil { return API_IR{schema_version = 1} }
	mods := make([]API_Module_IR, len(reg.modules), allocator)
	for m, mi in reg.modules {
		types := make([]API_Type_IR, len(m.spec.types), allocator)
		for ts, ti in m.spec.types {
			types[ti] = build_type_ir(ts, allocator)
		}
		procs := make([]API_Proc_IR, len(m.spec.procs), allocator)
		for ps, pi in m.spec.procs {
			procs[pi] = API_Proc_IR{
				name    = ps.name,
				doc     = ps.doc,
				params  = build_params_ir(ps.params, allocator),
				returns = build_params_ir(ps.returns, allocator),
			}
		}
		mods[mi] = API_Module_IR{
			name  = m.name,
			doc   = m.doc,
			types = types,
			procs = procs,
		}
	}
	return API_IR{schema_version = 1, modules = mods}
}

// emit_registry_json serializes `reg` to deterministic, pretty-printed JSON.
emit_registry_json :: proc(reg: ^Registry, allocator := context.allocator) -> (string, bool) {
	ir := registry_to_api_ir(reg, context.temp_allocator)
	bytes, err := json.marshal(ir, {pretty = true, use_spaces = true, spaces = 2}, allocator)
	if err != nil { return "", false }
	return string(bytes), true
}

// emit_module_luau_block emits a single `declare <mod.name>: { ... }` block
// from `mod` for splicing into `chiib.d.luau`.
emit_module_luau_block :: proc(sb: ^strings.Builder, mod: ^API_Module_IR) {
	if mod == nil { return }
	fmt.sbprintf(sb, "declare %s: {{\n", mod.name)
	for p in mod.procs {
		if len(p.doc) > 0 { fmt.sbprintf(sb, "\t--- %s\n", p.doc) }
		fmt.sbprintf(sb, "\t%s: (", p.name)
		for a, i in p.params {
			if i > 0 { strings.write_string(sb, ", ") }
			fmt.sbprintf(sb, "%s: %s", a.name, a.type)
		}
		strings.write_string(sb, ") -> ")
		if len(p.returns) == 0 {
			strings.write_string(sb, "()")
		} else if len(p.returns) == 1 {
			strings.write_string(sb, p.returns[0].type)
		} else {
			strings.write_byte(sb, '(')
			for r, i in p.returns {
				if i > 0 { strings.write_string(sb, ", ") }
				strings.write_string(sb, r.type)
			}
			strings.write_byte(sb, ')')
		}
		strings.write_string(sb, ",\n")
	}
	strings.write_string(sb, "}")
}

// emit_defs_from_api_ir emits `.d.luau` or `.d.ts` declarations directly from
// a parsed `API_IR` (enabling external tools to project any target language
// solely from `api.json`).
emit_defs_from_api_ir :: proc(sb: ^strings.Builder, ir: ^API_IR, lang: Target_Lang) {
	if ir == nil { return }
	for mod in ir.modules {
		for t in mod.types {
			if t.kind == "enum" {
				if lang == .Luau {
					fmt.sbprintf(sb, "export type %s = ", t.name)
					for v, i in t.variants {
						if i > 0 { strings.write_string(sb, " | ") }
						fmt.sbprintf(sb, "\"%s\"", v)
					}
					strings.write_byte(sb, '\n')
				} else if lang == .TypeScript {
					fmt.sbprintf(sb, "export type %s = ", t.name)
					for v, i in t.variants {
						if i > 0 { strings.write_string(sb, " | ") }
						fmt.sbprintf(sb, "'%s'", v)
					}
					strings.write_string(sb, ";\n")
				}
			} else {
				if lang == .Luau {
					fmt.sbprintf(sb, "export type %s = {{\n", t.name)
					for f in t.fields {
						fmt.sbprintf(sb, "\t%s: (%s)?,\n", f.name, f.type)
					}
					strings.write_string(sb, "}\n")
				} else if lang == .TypeScript {
					fmt.sbprintf(sb, "export interface %s {{\n", t.name)
					for f in t.fields {
						ro := f.readonly ? "readonly " : ""
						fmt.sbprintf(sb, "  %s%s?: %s;\n", ro, f.name, f.type)
					}
					strings.write_string(sb, "}\n")
				}
			}
		}
		if lang == .Luau {
			fmt.sbprintf(sb, "declare %s: {{\n", mod.name)
			for p in mod.procs {
				if len(p.doc) > 0 { fmt.sbprintf(sb, "\t--- %s\n", p.doc) }
				fmt.sbprintf(sb, "\t%s: (", p.name)
				for a, i in p.params {
					if i > 0 { strings.write_string(sb, ", ") }
					fmt.sbprintf(sb, "%s: %s", a.name, a.type)
				}
				strings.write_string(sb, ") -> ")
				if len(p.returns) == 0 {
					strings.write_string(sb, "()")
				} else if len(p.returns) == 1 {
					strings.write_string(sb, p.returns[0].type)
				} else {
					strings.write_byte(sb, '(')
					for r, i in p.returns {
						if i > 0 { strings.write_string(sb, ", ") }
						strings.write_string(sb, r.type)
					}
					strings.write_byte(sb, ')')
				}
				strings.write_string(sb, ",\n")
			}
			strings.write_string(sb, "}\n")
		} else if lang == .TypeScript {
			fmt.sbprintf(sb, "export declare namespace %s {{\n", mod.name)
			for p in mod.procs {
				if len(p.doc) > 0 { fmt.sbprintf(sb, "  /** %s */\n", p.doc) }
				fmt.sbprintf(sb, "  function %s(", p.name)
				for a, i in p.params {
					if i > 0 { strings.write_string(sb, ", ") }
					fmt.sbprintf(sb, "%s: %s", a.name, a.type)
				}
				strings.write_string(sb, "): ")
				if len(p.returns) == 0 {
					strings.write_string(sb, "void")
				} else if len(p.returns) == 1 {
					strings.write_string(sb, p.returns[0].type)
				} else {
					strings.write_byte(sb, '[')
					for r, i in p.returns {
						if i > 0 { strings.write_string(sb, ", ") }
						strings.write_string(sb, r.type)
					}
					strings.write_byte(sb, ']')
				}
				strings.write_string(sb, ";\n")
			}
			strings.write_string(sb, "}\n")
		}
	}
}

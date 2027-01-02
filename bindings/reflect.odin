package bindings

import "base:runtime"
import "core:strings"
import ui "chiib:ui"

// Value_Kind classifies a dynamic VM value passed to `Field_Visit_Proc`.
Value_Kind :: enum u8 {
	Nil,
	Bool,
	Number,
	String,
	Table,
	Other,
}

// Field_Visit_Proc is called once per key-value pair actually present in a
// dynamic VM table during `Table_Reader.iter_fields`. `key` and `val_handle`
// are valid only for the duration of the callback.
Field_Visit_Proc :: proc(visit_ctx: rawptr, key: string, val_handle: int, kind: Value_Kind)

// Unknown_Field_Proc is optionally invoked when a dynamic VM table contains a
// key that does not match any bindable field on the target Odin struct.
Unknown_Field_Proc :: proc(struct_name, field_name: string, user: rawptr)

// Table_Reader is a zero-allocation vtable implemented by each dynamic VM
// (Luau, JS, Python, etc.). `iter_fields` iterates ONLY the keys actually
// present in the VM table, giving O(passed_keys) deserialization regardless of
// how many fields the target Odin struct has.
Table_Reader :: struct {
	user:        rawptr,
	iter_fields: proc(user: rawptr, table_handle: int, visit_ctx: rawptr, visit: Field_Visit_Proc),
	as_bool:     proc(user: rawptr, val_handle: int) -> bool,
	as_f64:      proc(user: rawptr, val_handle: int) -> f64,
	// Returned string is borrowed for the duration of the Field_Visit_Proc call.
	as_string:   proc(user: rawptr, val_handle: int) -> string,
}

@(private)
Field_Desc :: struct {
	offset: uintptr,
	ti:     ^runtime.Type_Info,
}

@(private)
Struct_Desc :: struct {
	name:   string,
	fields: map[string]Field_Desc,
}

// Reflect_Cache caches O(1) field-lookup descriptors per Odin struct type so
// `fill_struct` does zero reflection walking in steady state. Descriptors are
// heap-allocated (`^Struct_Desc`) so recursive nested-struct fills that trigger
// map rehashes never invalidate an outer frame's descriptor pointer.
Reflect_Cache :: struct {
	allocator: runtime.Allocator,
	descs:     map[^runtime.Type_Info]^Struct_Desc,
}

// reflect_cache_init initializes `c` with `allocator`.
reflect_cache_init :: proc(c: ^Reflect_Cache, allocator := context.allocator) {
	c.allocator = allocator
	c.descs = make(map[^runtime.Type_Info]^Struct_Desc, 16, allocator)
}

// reflect_cache_destroy frees all cached struct descriptors.
reflect_cache_destroy :: proc(c: ^Reflect_Cache) {
	if c == nil { return }
	for _, d in c.descs {
		if d != nil {
			delete(d.fields)
			free(d, c.allocator)
		}
	}
	delete(c.descs)
	c.descs = nil
}

// Bind_Tag holds parsed `bind:"..."` struct field tag directives.
Bind_Tag :: struct {
	skip:     bool,
	expose:   bool, // expose an underscore-prefixed field
	readonly: bool, // readable/emitted in defs, never accepted as input
	name:     string,
	doc:      string,
}

// parse_bind_tag extracts `skip`, `expose`, `readonly`, `name=...`, and
// `doc=...` directives from an Odin struct field tag string (e.g.
// `` `bind:"name=pad,doc=Inner padding"` ``).
parse_bind_tag :: proc(raw_tag: string) -> (out: Bind_Tag) {
	prefix := `bind:"`
	idx := strings.index(raw_tag, prefix)
	if idx < 0 { return }
	rest := raw_tag[idx+len(prefix):]
	end := strings.index_byte(rest, '"')
	if end < 0 { return }
	body := rest[:end]
	for part in strings.split_iterator(&body, ",") {
		p := strings.trim_space(part)
		if p == "skip" {
			out.skip = true
		} else if p == "expose" {
			out.expose = true
		} else if p == "readonly" || p == "read-only" {
			out.readonly = true
		} else if strings.has_prefix(p, "name=") {
			out.name = strings.trim_space(p[5:])
		} else if strings.has_prefix(p, "doc=") {
			out.doc = strings.trim_space(p[4:])
		}
	}
	return out
}

// field_bind_visible reports whether a struct field participates in generic
// bindings/reflection/typedefs. Fields named with a leading `_` are private
// implementation detail and are excluded unless explicitly tagged `expose`.
@(private)
field_bind_visible :: proc(field_name: string, bt: Bind_Tag) -> bool {
	if bt.skip { return false }
	if len(field_name) > 0 && field_name[0] == '_' && !bt.expose { return false }
	return true
}

@(private = "file")
get_struct_desc :: proc(c: ^Reflect_Cache, ti: ^runtime.Type_Info) -> (^Struct_Desc, bool) {
	if c == nil { return nil, false }
	if c.descs == nil {
		reflect_cache_init(c, c.allocator.procedure != nil ? c.allocator : context.allocator)
	}
	if d, ok := c.descs[ti]; ok { return d, true }

	base := runtime.type_info_base(ti)
	s, ok := base.variant.(^runtime.Type_Info_Struct)
	if !ok { return nil, false }

	name := ""
	if named, is_named := ti.variant.(^runtime.Type_Info_Named); is_named {
		name = named.name
	}
	fields := make(map[string]Field_Desc, int(s.field_count), c.allocator)
	for i in 0 ..< int(s.field_count) {
		bt := parse_bind_tag(s.tags[i])
		raw_name := s.names[i]
		if !field_bind_visible(raw_name, bt) || bt.readonly { continue }
		fname := len(bt.name) > 0 ? bt.name : raw_name
		if len(fname) == 0 || fname == "_" { continue }
		fields[fname] = Field_Desc{offset = s.offsets[i], ti = s.types[i]}
	}
	d := new(Struct_Desc, c.allocator)
	d^ = Struct_Desc{name = name, fields = fields}
	c.descs[ti] = d
	return d, true
}

@(private = "file")
Sizing_Visit :: struct {
	r:      ^Table_Reader,
	ctx:    ^ui.Context,
	out:    ui.Sizing,
	raw_v:  f32,
	has_v:  bool,
}

@(private = "file")
read_sizing :: proc(r: ^Table_Reader, h: int, kind: Value_Kind, ctx: ^ui.Context) -> ui.Sizing {
	if kind == .Number {
		v := f32(r.as_f64(r.user, h))
		return ui.fixed(ctx != nil ? ui.dp(ctx, v) : ui.Px(v))
	}
	if kind != .Table { return {} }
	sv := Sizing_Visit{r = r, ctx = ctx, out = ui.sizing_fit()}
	r.iter_fields(r.user, h, &sv, proc(vc: rawptr, key: string, vh: int, vk: Value_Kind) {
		s := (^Sizing_Visit)(vc)
		switch key {
		case "kind":
			if vk == .String {
				switch s.r.as_string(s.r.user, vh) {
				case "fixed": s.out.kind = .Fixed
				case "fill":  s.out.kind = .Fill
				case "fit":   s.out.kind = .Fit
				case "grow":  s.out.kind = .Grow
				case "pct":   s.out.kind = .Pct
				}
			}
		case "value":
			if vk == .Number { s.raw_v = f32(s.r.as_f64(s.r.user, vh)); s.has_v = true }
		case "min":
			if vk == .Number {
				v := f32(s.r.as_f64(s.r.user, vh))
				s.out.min = s.ctx != nil ? ui.dp(s.ctx, v) : ui.Px(v)
			}
		case "max":
			if vk == .Number {
				v := f32(s.r.as_f64(s.r.user, vh))
				s.out.max = s.ctx != nil ? ui.dp(s.ctx, v) : ui.Px(v)
			}
		}
	})
	if sv.has_v {
		if sv.out.kind == .Fixed {
			sv.out.value = ctx != nil ? ui.dp(ctx, sv.raw_v) : ui.Px(sv.raw_v)
		} else {
			sv.out.value = ui.Px(sv.raw_v)
		}
	}
	return sv.out
}

@(private = "file")
Inset_Visit :: struct {
	r:   ^Table_Reader,
	ctx: ^ui.Context,
	out: ui.Inset,
}

@(private = "file")
read_inset :: proc(r: ^Table_Reader, h: int, kind: Value_Kind, ctx: ^ui.Context) -> ui.Inset {
	if kind != .Table { return {} }
	iv := Inset_Visit{r = r, ctx = ctx}
	r.iter_fields(r.user, h, &iv, proc(vc: rawptr, key: string, vh: int, vk: Value_Kind) {
		if vk != .Number { return }
		s := (^Inset_Visit)(vc)
		v := f32(s.r.as_f64(s.r.user, vh))
		px := s.ctx != nil ? ui.dp(s.ctx, v) : ui.Px(v)
		switch key {
		case "l": s.out.l = px
		case "t": s.out.t = px
		case "r": s.out.r = px
		case "b": s.out.b = px
		}
	})
	return iv.out
}

@(private = "file")
write_int :: proc(dst: rawptr, size: int, is_signed: bool, v: f64) {
	if is_signed {
		switch size {
		case 1: (^i8)(dst)^ = i8(v)
		case 2: (^i16)(dst)^ = i16(v)
		case 4: (^i32)(dst)^ = i32(v)
		case 8: (^i64)(dst)^ = i64(v)
		}
	} else {
		switch size {
		case 1: (^u8)(dst)^ = u8(v)
		case 2: (^u16)(dst)^ = u16(v)
		case 4: (^u32)(dst)^ = u32(v)
		case 8: (^u64)(dst)^ = u64(v)
		}
	}
}

@(private = "package")
match_enum_name :: proc(e: ^runtime.Type_Info_Enum, raw: string) -> (runtime.Type_Info_Enum_Value, bool) {
	for name, i in e.names {
		if strings.equal_fold(name, raw) { return e.values[i], true }
	}
	return 0, false
}

@(private = "file")
Struct_Visit :: struct {
	cache:        ^Reflect_Cache,
	r:            ^Table_Reader,
	ctx:          ^ui.Context,
	desc:         ^Struct_Desc,
	dst:          [^]u8,
	depth:        int,
	on_unknown:   Unknown_Field_Proc,
	unknown_user: rawptr,
}

@(private = "package")
fill_value_raw :: proc(
	cache: ^Reflect_Cache,
	r: ^Table_Reader,
	h: int,
	kind: Value_Kind,
	ctx: ^ui.Context,
	dst: rawptr,
	ti: ^runtime.Type_Info,
	depth: int,
	on_unknown: Unknown_Field_Proc,
	unknown_user: rawptr,
) {
	if kind == .Nil || depth > 8 { return }

	if ti == type_info_of(ui.Px) {
		if kind == .Number {
			v := f32(r.as_f64(r.user, h))
			(^ui.Px)(dst)^ = ctx != nil ? ui.dp(ctx, v) : ui.Px(v)
		}
		return
	}
	if ti == type_info_of(ui.Packed_Color) {
		if kind == .Number { (^ui.Packed_Color)(dst)^ = ui.Packed_Color(u32(r.as_f64(r.user, h))) }
		return
	}
	if ti == type_info_of(ui.Sizing) {
		(^ui.Sizing)(dst)^ = read_sizing(r, h, kind, ctx)
		return
	}
	if ti == type_info_of(ui.Inset) {
		(^ui.Inset)(dst)^ = read_inset(r, h, kind, ctx)
		return
	}

	base := runtime.type_info_base(ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Boolean:
		if kind == .Bool { (^bool)(dst)^ = r.as_bool(r.user, h) }
	case ^runtime.Type_Info_Integer:
		if kind == .Number { write_int(dst, base.size, v.signed, r.as_f64(r.user, h)) }
	case ^runtime.Type_Info_Float:
		if kind == .Number {
			if base.size == 4 {
				(^f32)(dst)^ = f32(r.as_f64(r.user, h))
			} else if base.size == 8 {
				(^f64)(dst)^ = r.as_f64(r.user, h)
			}
		}
	case ^runtime.Type_Info_String:
		if kind == .String && !v.is_cstring {
			s := r.as_string(r.user, h)
			alloc := ctx != nil ? ui.frame_allocator(ctx) : context.temp_allocator
			(^string)(dst)^ = strings.clone(s, alloc)
		}
	case ^runtime.Type_Info_Enum:
		if kind == .String {
			if ev, ok := match_enum_name(v, r.as_string(r.user, h)); ok {
				eb := runtime.type_info_base(v.base)
				if ei, is_int := eb.variant.(^runtime.Type_Info_Integer); is_int {
					write_int(dst, eb.size, ei.signed, f64(ev))
				}
			}
		} else if kind == .Number {
			eb := runtime.type_info_base(v.base)
			if ei, is_int := eb.variant.(^runtime.Type_Info_Integer); is_int {
				write_int(dst, eb.size, ei.signed, r.as_f64(r.user, h))
			}
		}
	case ^runtime.Type_Info_Union:
		if len(v.variants) == 1 && !v.no_nil {
			inner_ti := v.variants[0]
			fill_value_raw(cache, r, h, kind, ctx, dst, inner_ti, depth + 1, on_unknown, unknown_user)
			tag_ptr := rawptr(uintptr(dst) + v.tag_offset)
			tag_base := runtime.type_info_base(v.tag_type)
			if ti_int, ok := tag_base.variant.(^runtime.Type_Info_Integer); ok {
				write_int(tag_ptr, tag_base.size, ti_int.signed, 1)
			}
		}
	case ^runtime.Type_Info_Struct:
		if kind == .Table {
			fill_struct_raw(cache, r, h, ctx, dst, ti, depth + 1, on_unknown, unknown_user)
		}
	}
}

@(private = "file")
fill_struct_raw :: proc(
	cache: ^Reflect_Cache,
	r: ^Table_Reader,
	table_handle: int,
	ctx: ^ui.Context,
	dst: rawptr,
	ti: ^runtime.Type_Info,
	depth: int,
	on_unknown: Unknown_Field_Proc,
	unknown_user: rawptr,
) {
	if depth > 8 { return }
	desc, ok := get_struct_desc(cache, ti)
	if !ok { return }
	sv := Struct_Visit{
		cache        = cache,
		r            = r,
		ctx          = ctx,
		desc         = desc,
		dst          = ([^]u8)(dst),
		depth        = depth,
		on_unknown   = on_unknown,
		unknown_user = unknown_user,
	}
	r.iter_fields(r.user, table_handle, &sv, proc(vc: rawptr, key: string, vh: int, vk: Value_Kind) {
		s := (^Struct_Visit)(vc)
		fd, found := s.desc.fields[key]
		if !found {
			if s.on_unknown != nil { s.on_unknown(s.desc.name, key, s.unknown_user) }
			return
		}
		if vk != .Nil {
			fill_value_raw(s.cache, s.r, vh, vk, s.ctx, rawptr(&s.dst[fd.offset]), fd.ti, s.depth, s.on_unknown, s.unknown_user)
		}
	})
}

// fill_struct populates fields of `dst` from dynamic table `table_handle` via
// `r` in O(passed_keys) time using cached O(1) field descriptors in `cache`.
// Zero steady-state heap allocations except string fields cloned into
// `ui.frame_allocator(ctx)`.
fill_struct :: proc(
	cache: ^Reflect_Cache,
	r: ^Table_Reader,
	table_handle: int,
	ctx: ^ui.Context,
	dst: ^$T,
	on_unknown: Unknown_Field_Proc = nil,
	unknown_user: rawptr = nil,
) {
	fill_struct_raw(cache, r, table_handle, ctx, rawptr(dst), type_info_of(T), 0, on_unknown, unknown_user)
}

// fill_struct_by_type is the type-erased counterpart of `fill_struct` for
// `Host_IO.arg_array_fill` adapters.
fill_struct_by_type :: proc(
	cache: ^Reflect_Cache,
	r: ^Table_Reader,
	table_handle: int,
	ctx: ^ui.Context,
	dst: rawptr,
	ti: ^runtime.Type_Info,
) {
	fill_struct_raw(cache, r, table_handle, ctx, dst, ti, 0, nil, nil)
}

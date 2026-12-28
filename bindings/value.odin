package bindings

// plug.Value conversion and structure filling shared by every dynamic VM
// adapter (Luau today, future JS/TS/WASM bindings) and third-party bindings.
// Everything crossing this layer is a plain `plugin.Value`, so a binding
// registered once works under any language runtime.

import "base:runtime"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
value_kind :: proc(v: plug.Value) -> Value_Kind {
	switch _ in v {
	case nil:                 return .Nil
	case bool:                return .Bool
	case i64, f64:            return .Number
	case string:              return .String
	case map[string]plug.Value: return .Table
	case []u8, []plug.Value:  return .Other
	}
	return .Other
}

@(private = "file")
Plug_Reader_State :: struct {
	stack: [dynamic]plug.Value,
}

@(private = "file")
make_plug_reader :: proc(st: ^Plug_Reader_State, root: plug.Value) -> (Table_Reader, int) {
	clear(&st.stack)
	append(&st.stack, root)
	r := Table_Reader{
		user = st,
		iter_fields = proc(user: rawptr, table_handle: int, visit_ctx: rawptr, visit: Field_Visit_Proc) {
			s := (^Plug_Reader_State)(user)
			if table_handle < 0 || table_handle >= len(s.stack) { return }
			m, ok := s.stack[table_handle].(map[string]plug.Value)
			if !ok { return }
			for k, v in m {
				append(&s.stack, v)
				h := len(s.stack) - 1
				visit(visit_ctx, k, h, value_kind(v))
				resize(&s.stack, h)
			}
		},
		as_bool = proc(user: rawptr, h: int) -> bool {
			s := (^Plug_Reader_State)(user)
			if h < 0 || h >= len(s.stack) { return false }
			b, _ := plug.value_as_bool(s.stack[h])
			return b
		},
		as_f64 = proc(user: rawptr, h: int) -> f64 {
			s := (^Plug_Reader_State)(user)
			if h < 0 || h >= len(s.stack) { return 0 }
			v, _ := plug.value_as_f64(s.stack[h])
			return v
		},
		as_string = proc(user: rawptr, h: int) -> string {
			s := (^Plug_Reader_State)(user)
			if h < 0 || h >= len(s.stack) { return "" }
			v, _ := plug.value_as_string(s.stack[h])
			return v
		},
	}
	return r, 0
}

// fill_from_value populates `dst` of type `T` from a `plugin.Value` table
// (or number for Sizing/Inset) using cached reflection descriptors. Struct
// fields honor `bind:"skip"`, `bind:"name=..."`, and Px/Packed_Color/Sizing/
// Inset/Maybe/Enum conversion identical to `fill_struct`, so third-party
// option structs need no per-language deserializers.
fill_from_value :: proc(
	cache: ^Reflect_Cache,
	v: plug.Value,
	ctx: ^ui.Context,
	dst: ^$T,
	on_unknown: Unknown_Field_Proc = nil,
	unknown_user: rawptr = nil,
) {
	if cache == nil { return }
	st: Plug_Reader_State
	defer delete(st.stack)
	r, h := make_plug_reader(&st, v)
	fill_value_raw(cache, &r, h, value_kind(v), ctx, rawptr(dst), type_info_of(T), 0, on_unknown, unknown_user)
}

@(private = "file")
read_int_raw :: proc(ptr: rawptr, size: int, signed: bool) -> i64 {
	if signed {
		switch size {
		case 1: return i64((^i8)(ptr)^)
		case 2: return i64((^i16)(ptr)^)
		case 4: return i64((^i32)(ptr)^)
		case 8: return (^i64)(ptr)^
		}
	} else {
		switch size {
		case 1: return i64((^u8)(ptr)^)
		case 2: return i64((^u16)(ptr)^)
		case 4: return i64((^u32)(ptr)^)
		case 8: return i64((^u64)(ptr)^)
		}
	}
	return 0
}

@(private = "file")
enum_name_for_value :: proc(e: ^runtime.Type_Info_Enum, raw: i64) -> (string, bool) {
	for name, i in e.names {
		if i64(e.values[i]) == raw { return name, true }
	}
	return "", false
}

@(private = "file")
encode_struct_fields :: proc(
	ptr: rawptr,
	s: ^runtime.Type_Info_Struct,
	allocator: mem.Allocator,
	ctx: ^ui.Context,
) -> plug.Value {
	out := make(map[string]plug.Value, int(s.field_count), allocator)
	for i in 0 ..< int(s.field_count) {
		bt := parse_bind_tag(s.tags[i])
		if !field_bind_visible(s.names[i], bt) { continue }
		fname := len(bt.name) > 0 ? bt.name : s.names[i]
		if len(fname) == 0 || fname == "_" { continue }
		fptr := rawptr(uintptr(ptr) + s.offsets[i])
		val := encode_ptr(fptr, s.types[i], allocator, ctx)
		out[strings.clone(fname, allocator)] = val
	}
	return out
}

@(private = "file")
encode_slice_elems :: proc(
	data: rawptr,
	length: int,
	elem_ti: ^runtime.Type_Info,
	elem_size: int,
	allocator: mem.Allocator,
	ctx: ^ui.Context,
) -> plug.Value {
	if length <= 0 || data == nil { return make([]plug.Value, 0, allocator) }
	out := make([]plug.Value, length, allocator)
	for i in 0 ..< length {
		out[i] = encode_ptr(rawptr(uintptr(data) + uintptr(i * elem_size)), elem_ti, allocator, ctx)
	}
	return out
}

@(private = "file")
encode_ptr :: proc(
	ptr: rawptr,
	ti: ^runtime.Type_Info,
	allocator: mem.Allocator,
	ctx: ^ui.Context,
) -> plug.Value {
	if ptr == nil || ti == nil { return nil }
	if ti == type_info_of(plug.Value) {
		return plug.value_clone((^plug.Value)(ptr)^, allocator)
	}
	if ti == type_info_of(ui.Px) {
		v := f32((^ui.Px)(ptr)^)
		if ctx != nil && ctx.scale > 0 { v /= ctx.scale }
		return f64(v)
	}
	if ti == type_info_of(ui.Packed_Color) {
		return i64(u32((^ui.Packed_Color)(ptr)^))
	}
	base := runtime.type_info_base(ti)
	#partial switch b in base.variant {
	case ^runtime.Type_Info_Boolean:
		return (^bool)(ptr)^
	case ^runtime.Type_Info_Integer:
		return read_int_raw(ptr, base.size, b.signed)
	case ^runtime.Type_Info_Float:
		if base.size == 4 { return f64((^f32)(ptr)^) }
		return (^f64)(ptr)^
	case ^runtime.Type_Info_String:
		if b.is_cstring { return nil }
		return strings.clone((^string)(ptr)^, allocator)
	case ^runtime.Type_Info_Enum:
		raw := read_int_raw(ptr, base.size, true)
		if name, ok := enum_name_for_value(b, raw); ok {
			return strings.clone(strings.to_lower(name, allocator), allocator)
		}
		return raw
	case ^runtime.Type_Info_Union:
		if len(b.variants) == 1 && !b.no_nil {
			tag_ptr := rawptr(uintptr(ptr) + b.tag_offset)
			tag_base := runtime.type_info_base(b.tag_type)
			tag := i64(0)
			if ti_int, ok := tag_base.variant.(^runtime.Type_Info_Integer); ok {
				tag = read_int_raw(tag_ptr, tag_base.size, ti_int.signed)
			} else {
				tag = read_int_raw(tag_ptr, tag_base.size, false)
			}
			if tag == 0 { return nil }
			return encode_ptr(ptr, b.variants[0], allocator, ctx)
		}
		return nil
	case ^runtime.Type_Info_Struct:
		return encode_struct_fields(ptr, b, allocator, ctx)
	case ^runtime.Type_Info_Slice:
		rs := (^runtime.Raw_Slice)(ptr)^
		return encode_slice_elems(rs.data, rs.len, b.elem, b.elem_size, allocator, ctx)
	case ^runtime.Type_Info_Dynamic_Array:
		rd := (^runtime.Raw_Dynamic_Array)(ptr)^
		return encode_slice_elems(rd.data, rd.len, b.elem, b.elem_size, allocator, ctx)
	case ^runtime.Type_Info_Array:
		return encode_slice_elems(ptr, b.count, b.elem, b.elem_size, allocator, ctx)
	case ^runtime.Type_Info_Procedure, ^runtime.Type_Info_Pointer, ^runtime.Type_Info_Map, ^runtime.Type_Info_Bit_Set:
		return nil
	}
	return nil
}

// to_value converts any Odin value into a `plugin.Value` using the same
// conventions as dynamic VM bindings: integers are i64, floats f64, enums
// lowercase strings, `ui.Px` logical dp (when `ctx` is supplied), packed
// colors u32, and structs maps honoring `bind` tags. Unsupported fields
// (function pointers, raw pointers, maps, bit sets) encode as nil.
to_value :: proc(v: any, allocator := context.allocator, ctx: ^ui.Context = nil) -> plug.Value {
	if v.id == nil || v.data == nil { return nil }
	return encode_ptr(v.data, type_info_of(v.id), allocator, ctx)
}

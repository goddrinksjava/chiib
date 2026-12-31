package db

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:strings"

@(private = "file")
assign_value_to_any :: proc(dst: any, val: Value, is_null: bool, allocator: mem.Allocator) -> Error {
	ti := runtime.type_info_base(type_info_of(dst.id))

	// Support Maybe(T): a union with 1 variant and no_nil == false.
	if u, is_union := ti.variant.(^runtime.Type_Info_Union); is_union && len(u.variants) == 1 && !u.no_nil {
		if is_null {
			mem.zero(dst.data, ti.size)
			return .None
		}
		inner_ti := u.variants[0]
		inner_any := any{data = dst.data, id = inner_ti.id}
		if err := assign_value_to_any(inner_any, val, false, allocator); err != .None {
			return err
		}
		// Set union tag to 1 (present).
		tag_ptr := rawptr(uintptr(dst.data) + u.tag_offset)
		switch u.tag_type.size {
		case 1: (cast(^u8)tag_ptr)^ = 1
		case 2: (cast(^u16)tag_ptr)^ = 1
		case 4: (cast(^u32)tag_ptr)^ = 1
		case 8: (cast(^u64)tag_ptr)^ = 1
		}
		return .None
	}

	if is_null {
		mem.zero(dst.data, ti.size)
		return .None
	}

	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Integer:
		iv: i64
		switch sv in val {
		case i64:    iv = sv
		case f64:    iv = i64(sv)
		case string: return .Type_Mismatch
		case []u8:   return .Type_Mismatch
		}
		if v.signed {
			switch ti.size {
			case 1: (cast(^i8)dst.data)^ = i8(iv)
			case 2: (cast(^i16)dst.data)^ = i16(iv)
			case 4: (cast(^i32)dst.data)^ = i32(iv)
			case 8: (cast(^i64)dst.data)^ = iv
			case:   return .Type_Mismatch
			}
		} else {
			if iv < 0 { return .Type_Mismatch }
			uv := u64(iv)
			switch ti.size {
			case 1: (cast(^u8)dst.data)^ = u8(uv)
			case 2: (cast(^u16)dst.data)^ = u16(uv)
			case 4: (cast(^u32)dst.data)^ = u32(uv)
			case 8: (cast(^u64)dst.data)^ = uv
			case:   return .Type_Mismatch
			}
		}
		return .None

	case ^runtime.Type_Info_Float:
		fv: f64
		switch sv in val {
		case f64:    fv = sv
		case i64:    fv = f64(sv)
		case string: return .Type_Mismatch
		case []u8:   return .Type_Mismatch
		}
		switch ti.size {
		case 4: (cast(^f32)dst.data)^ = f32(fv)
		case 8: (cast(^f64)dst.data)^ = fv
		case:   return .Type_Mismatch
		}
		return .None

	case ^runtime.Type_Info_Boolean:
		bv: bool
		switch sv in val {
		case i64:    bv = sv != 0
		case f64:    bv = sv != 0
		case string: bv = sv == "1" || sv == "true" || sv == "TRUE"
		case []u8:   return .Type_Mismatch
		}
		switch ti.size {
		case 1: (cast(^bool)dst.data)^ = bv
		case 2: (cast(^b16)dst.data)^ = b16(bv)
		case 4: (cast(^b32)dst.data)^ = b32(bv)
		case 8: (cast(^b64)dst.data)^ = b64(bv)
		case:   return .Type_Mismatch
		}
		return .None

	case ^runtime.Type_Info_String:
		if v.is_cstring { return .Type_Mismatch }
		s, ok := val.(string)
		if !ok { return .Type_Mismatch }
		(cast(^string)dst.data)^ = strings.clone(s, allocator)
		return .None

	case ^runtime.Type_Info_Slice:
		if v.elem == type_info_of(u8) {
			switch sv in val {
			case []u8:
				(cast(^[]u8)dst.data)^ = slice.clone(sv, allocator)
				return .None
			case string:
				(cast(^[]u8)dst.data)^ = slice.clone(transmute([]u8)sv, allocator)
				return .None
			case i64, f64:
				return .Type_Mismatch
			}
		}
		return .Type_Mismatch

	case ^runtime.Type_Info_Enum:
		switch sv in val {
		case i64:
			base_any := any{data = dst.data, id = v.base.id}
			return assign_value_to_any(base_any, sv, false, allocator)
		case string:
			for name, i in v.names {
				if name == sv {
					base_any := any{data = dst.data, id = v.base.id}
					return assign_value_to_any(base_any, i64(v.values[i]), false, allocator)
				}
			}
			return .Type_Mismatch
		case f64, []u8:
			return .Type_Mismatch
		}
	}
	return .Type_Mismatch
}

@(private = "file")
Field_Map :: struct {
	col_idx: int,
	offset:  uintptr,
	id:      typeid,
}

// scan_result scans every row of `res` into a newly allocated `[]T` using
// runtime `type_info`. Columns match struct field names or `` `db:"col"` ``
// tags. Supports ints, floats, `bool`, `string` (cloned into `allocator`),
// `[]u8` (cloned), enums (int or name), and `Maybe(V)` (maps SQL NULL to nil).
scan_result :: proc(res: ^Result_Set, $T: typeid, allocator := context.allocator) -> ([]T, Error) {
	if res == nil || res.row_count == 0 { return nil, .None }

	fields := reflect.struct_fields_zipped(T)
	fmap := make([dynamic]Field_Map, 0, len(fields), context.temp_allocator)
	for f in fields {
		col_name := f.name
		if tag_name, ok := reflect.struct_tag_lookup(f.tag, "db"); ok {
			if tag_name == "-" { continue }
			if len(tag_name) > 0 { col_name = tag_name }
		}
		idx := result_col_index(res, col_name)
		if idx >= 0 {
			append(&fmap, Field_Map{col_idx = idx, offset = f.offset, id = f.type.id})
		}
	}

	out := make([]T, res.row_count, allocator)
	for row_i in 0 ..< res.row_count {
		base_ptr := uintptr(&out[row_i])
		for fm in fmap {
			val, is_null := result_value_at(res, fm.col_idx, row_i)
			dst := any{data = rawptr(base_ptr + fm.offset), id = fm.id}
			if err := assign_value_to_any(dst, val, is_null, allocator); err != .None {
				delete(out, allocator)
				return nil, err
			}
		}
	}
	return out, .None
}

// query_all executes `sql` with `params` and scans all rows into `[]T` using
// `scan_result`. Any `string` or `[]u8` fields are allocated from `allocator`.
query_all :: proc(d: ^DB, $T: typeid, sql: string, params: []Value = nil, allocator := context.allocator) -> ([]T, Error) {
	res, err := query(d, sql, params, context.temp_allocator)
	if err != .None { return nil, err }
	defer result_destroy(&res)
	return scan_result(&res, T, allocator)
}

// query_one executes `sql` with `params` and scans the first row into `T`.
// Returns `(zero, false, .None)` when the query produces zero rows.
query_one :: proc(d: ^DB, $T: typeid, sql: string, params: []Value = nil, allocator := context.allocator) -> (row: T, found: bool, err: Error) {
	res, qerr := query(d, sql, params, context.temp_allocator)
	if qerr != .None { return {}, false, qerr }
	defer result_destroy(&res)
	if res.row_count == 0 { return {}, false, .None }
	rows, serr := scan_result(&res, T, allocator)
	if serr != .None { return {}, false, serr }
	defer delete(rows, allocator)
	return rows[0], true, .None
}

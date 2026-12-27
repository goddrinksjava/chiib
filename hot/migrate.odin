package hot

// Field-by-name RTTI state migration across DLL reloads.
//
// Operates strictly on structural ^runtime.Type_Info (never comparing ti.id,
// which is per-binary). Preserves non-zero default initializers in `dst` when
// a field is new or has an incompatible type, resets proc and raw pointer
// fields to nil so stale .text/data addresses never survive unload, and
// migrates host-allocated [dynamic]T and map[K]V containers cleanly.

import "base:runtime"
import "core:mem"

// Migrate_Stats counts migration outcomes for host diagnostics.
Migrate_Stats :: struct {
	fields_copied:     u32,
	fields_reset:      u32,
	elements_migrated: u32,
}

@(private = "file")
unwrap_named :: proc(ti: ^runtime.Type_Info) -> ^runtime.Type_Info {
	t := ti
	for t != nil {
		if n, ok := t.variant.(^runtime.Type_Info_Named); ok {
			t = n.base
		} else {
			break
		}
	}
	return t
}

// type_contains_unstable returns true if `ti` contains any proc, raw pointer,
// slice, dynamic array, map, any, or typeid that cannot be blindly memcopied
// across a DLL reload.
@(private = "file")
type_contains_unstable :: proc(ti: ^runtime.Type_Info, depth := 0) -> bool {
	if ti == nil || depth > 32 { return true }
	t := unwrap_named(ti)
	#partial switch v in t.variant {
	case ^runtime.Type_Info_Boolean,
	     ^runtime.Type_Info_Integer,
	     ^runtime.Type_Info_Float,
	     ^runtime.Type_Info_Rune,
	     ^runtime.Type_Info_Enum,
	     ^runtime.Type_Info_Bit_Set,
	     ^runtime.Type_Info_Complex,
	     ^runtime.Type_Info_Quaternion:
		return false
	case ^runtime.Type_Info_Array:
		return type_contains_unstable(v.elem, depth + 1)
	case ^runtime.Type_Info_Struct:
		for i in 0 ..< int(v.field_count) {
			if type_contains_unstable(v.types[i], depth + 1) { return true }
		}
		return false
	case ^runtime.Type_Info_Union:
		for vt in v.variants {
			if type_contains_unstable(vt, depth + 1) { return true }
		}
		return false
	case:
		return true
	}
}

// same_layout reports whether `a` and `b` have identical in-memory layout
// across DLL-local Type_Info trees (never comparing ti.id).
same_layout :: proc(a, b: ^runtime.Type_Info, depth := 0) -> bool {
	if a == nil || b == nil || depth > 32 { return false }
	ua := unwrap_named(a)
	ub := unwrap_named(b)
	if ua.size != ub.size || ua.align != ub.align { return false }
	#partial switch va in ua.variant {
	case ^runtime.Type_Info_Boolean:
		_, ok := ub.variant.(^runtime.Type_Info_Boolean)
		return ok
	case ^runtime.Type_Info_Rune:
		_, ok := ub.variant.(^runtime.Type_Info_Rune)
		return ok
	case ^runtime.Type_Info_Integer:
		vb, ok := ub.variant.(^runtime.Type_Info_Integer)
		return ok && va.signed == vb.signed
	case ^runtime.Type_Info_Float:
		_, ok := ub.variant.(^runtime.Type_Info_Float)
		return ok
	case ^runtime.Type_Info_String:
		vb, ok := ub.variant.(^runtime.Type_Info_String)
		return ok && va.is_cstring == vb.is_cstring
	case ^runtime.Type_Info_Enum:
		vb, ok := ub.variant.(^runtime.Type_Info_Enum)
		if !ok || len(va.names) != len(vb.names) { return false }
		if !same_layout(va.base, vb.base, depth + 1) { return false }
		for i in 0 ..< len(va.names) {
			if va.names[i] != vb.names[i] || va.values[i] != vb.values[i] { return false }
		}
		return true
	case ^runtime.Type_Info_Bit_Set:
		vb, ok := ub.variant.(^runtime.Type_Info_Bit_Set)
		if !ok || va.lower != vb.lower || va.upper != vb.upper { return false }
		return same_layout(va.elem, vb.elem, depth + 1)
	case ^runtime.Type_Info_Array:
		vb, ok := ub.variant.(^runtime.Type_Info_Array)
		if !ok || va.count != vb.count { return false }
		return same_layout(va.elem, vb.elem, depth + 1)
	case ^runtime.Type_Info_Struct:
		vb, ok := ub.variant.(^runtime.Type_Info_Struct)
		if !ok || va.field_count != vb.field_count { return false }
		for i in 0 ..< int(va.field_count) {
			if va.names[i] != vb.names[i] || va.offsets[i] != vb.offsets[i] { return false }
			if !same_layout(va.types[i], vb.types[i], depth + 1) { return false }
		}
		return true
	case ^runtime.Type_Info_Union:
		vb, ok := ub.variant.(^runtime.Type_Info_Union)
		if !ok || len(va.variants) != len(vb.variants) || va.tag_offset != vb.tag_offset || va.no_nil != vb.no_nil {
			return false
		}
		for i in 0 ..< len(va.variants) {
			if !same_layout(va.variants[i], vb.variants[i], depth + 1) { return false }
		}
		return true
	case:
		return false
	}
}

@(private = "file")
is_nonzero_bytes :: proc(p: rawptr, n: int) -> bool {
	if p == nil || n <= 0 { return false }
	bs := (cast([^]u8)p)[:n]
	for b in bs {
		if b != 0 { return true }
	}
	return false
}

@(private = "file")
read_int_val :: proc(p: rawptr, ti: ^runtime.Type_Info) -> (i64, u64, bool, bool) {
	u := unwrap_named(ti)
	iv, ok := u.variant.(^runtime.Type_Info_Integer)
	if !ok { return 0, 0, false, false }
	if iv.signed {
		switch u.size {
		case 1: return i64((^i8)(p)^), 0, true, true
		case 2: return i64((^i16)(p)^), 0, true, true
		case 4: return i64((^i32)(p)^), 0, true, true
		case 8: return (^i64)(p)^, 0, true, true
		}
	} else {
		switch u.size {
		case 1: return 0, u64((^u8)(p)^), false, true
		case 2: return 0, u64((^u16)(p)^), false, true
		case 4: return 0, u64((^u32)(p)^), false, true
		case 8: return 0, (^u64)(p)^, false, true
		}
	}
	return 0, 0, false, false
}

@(private = "file")
write_int_val :: proc(p: rawptr, ti: ^runtime.Type_Info, s_val: i64, u_val: u64, from_signed: bool) -> bool {
	u := unwrap_named(ti)
	iv, ok := u.variant.(^runtime.Type_Info_Integer)
	if !ok { return false }
	if iv.signed {
		v := from_signed ? s_val : i64(u_val)
		switch u.size {
		case 1: (^i8)(p)^ = i8(v); return true
		case 2: (^i16)(p)^ = i16(v); return true
		case 4: (^i32)(p)^ = i32(v); return true
		case 8: (^i64)(p)^ = v; return true
		}
	} else {
		if from_signed && s_val < 0 { return false }
		v := from_signed ? u64(s_val) : u_val
		switch u.size {
		case 1: (^u8)(p)^ = u8(v); return true
		case 2: (^u16)(p)^ = u16(v); return true
		case 4: (^u32)(p)^ = u32(v); return true
		case 8: (^u64)(p)^ = v; return true
		}
	}
	return false
}

@(private = "file")
read_float_val :: proc(p: rawptr, ti: ^runtime.Type_Info) -> (f64, bool) {
	u := unwrap_named(ti)
	if _, ok := u.variant.(^runtime.Type_Info_Float); !ok { return 0, false }
	switch u.size {
	case 4: return f64((^f32)(p)^), true
	case 8: return (^f64)(p)^, true
	}
	return 0, false
}

@(private = "file")
write_float_val :: proc(p: rawptr, ti: ^runtime.Type_Info, v: f64) -> bool {
	u := unwrap_named(ti)
	if _, ok := u.variant.(^runtime.Type_Info_Float); !ok { return false }
	switch u.size {
	case 4: (^f32)(p)^ = f32(v); return true
	case 8: (^f64)(p)^ = v; return true
	}
	return false
}

@(private = "file")
read_enum_i64 :: proc(p: rawptr, base: ^runtime.Type_Info) -> (i64, bool) {
	sv, uv, signed, ok := read_int_val(p, base)
	if !ok { return 0, false }
	return signed ? sv : i64(uv), true
}

@(private = "file")
read_union_tag :: proc(p: rawptr, u: runtime.Type_Info_Union) -> i64 {
	if u.tag_type == nil { return 0 }
	tp := rawptr(uintptr(p) + u.tag_offset)
	sv, uv, signed, ok := read_int_val(tp, u.tag_type)
	if !ok { return 0 }
	return signed ? sv : i64(uv)
}

@(private = "file")
write_union_tag :: proc(p: rawptr, u: runtime.Type_Info_Union, tag: i64) {
	if u.tag_type == nil { return }
	tp := rawptr(uintptr(p) + u.tag_offset)
	_ = write_int_val(tp, u.tag_type, tag, u64(tag), true)
}

@(private = "file")
variant_display_name :: proc(ti: ^runtime.Type_Info) -> string {
	if ti == nil { return "" }
	if n, ok := ti.variant.(^runtime.Type_Info_Named); ok {
		return n.name
	}
	return ""
}

@(private = "file")
is_allocator_type :: proc(ti: ^runtime.Type_Info) -> bool {
	if ti == nil { return false }
	n, ok := ti.variant.(^runtime.Type_Info_Named)
	if !ok || n.name != "Allocator" { return false }
	st, sok := unwrap_named(ti).variant.(^runtime.Type_Info_Struct)
	if !sok || st.field_count != 2 { return false }
	return st.names[0] == "procedure" && st.names[1] == "data"
}

// migrate_value copies compatible data from `src` (typed `src_ti`) into
// pre-initialized `dst` (typed `dst_ti`). Host-allocated [dynamic]T and
// map[K]V move or rebuild using `host_alloc`. Unmatched new fields keep
// their defaults in `dst`; proc and raw pointer fields reset to nil;
// mem.Allocator fields rebind to `host_alloc` so host-backed containers
// remain valid across DLL unloads.
migrate_value :: proc(
	dst: rawptr,
	dst_ti: ^runtime.Type_Info,
	src: rawptr,
	src_ti: ^runtime.Type_Info,
	host_alloc: mem.Allocator,
	stats: ^Migrate_Stats,
) {
	if dst == nil || src == nil || dst_ti == nil || src_ti == nil { return }

	// Rebind mem.Allocator fields to host_alloc rather than zeroing their proc/data.
	if is_allocator_type(dst_ti) && is_allocator_type(src_ti) {
		if host_alloc.procedure != nil {
			(^mem.Allocator)(dst)^ = host_alloc
		}
		if stats != nil { stats.fields_copied += 1 }
		return
	}

	// Fast path: identical layout and pure value data (no pointers/procs/containers).
	if same_layout(dst_ti, src_ti) && !type_contains_unstable(dst_ti) {
		mem.copy(dst, src, dst_ti.size)
		if stats != nil { stats.fields_copied += 1 }
		return
	}

	dt := unwrap_named(dst_ti)
	st := unwrap_named(src_ti)

	#partial switch dv in dt.variant {
	case ^runtime.Type_Info_Boolean:
		if _, ok := st.variant.(^runtime.Type_Info_Boolean); ok && dt.size == st.size {
			mem.copy(dst, src, dt.size)
			if stats != nil { stats.fields_copied += 1 }
		} else {
			if stats != nil { stats.fields_reset += 1 }
		}

	case ^runtime.Type_Info_Rune:
		if _, ok := st.variant.(^runtime.Type_Info_Rune); ok {
			mem.copy(dst, src, dt.size)
			if stats != nil { stats.fields_copied += 1 }
		} else {
			if stats != nil { stats.fields_reset += 1 }
		}

	case ^runtime.Type_Info_Integer:
		if sv, uv, signed, ok := read_int_val(src, st); ok {
			if write_int_val(dst, dt, sv, uv, signed) {
				if stats != nil { stats.fields_copied += 1 }
				return
			}
		}
		if stats != nil { stats.fields_reset += 1 }

	case ^runtime.Type_Info_Float:
		if fv, ok := read_float_val(src, st); ok {
			if write_float_val(dst, dt, fv) {
				if stats != nil { stats.fields_copied += 1 }
				return
			}
		} else if sv, uv, signed, ok := read_int_val(src, st); ok {
			fv2 := signed ? f64(sv) : f64(uv)
			if write_float_val(dst, dt, fv2) {
				if stats != nil { stats.fields_copied += 1 }
				return
			}
		}
		if stats != nil { stats.fields_reset += 1 }

	case ^runtime.Type_Info_String:
		if sv, ok := st.variant.(^runtime.Type_Info_String); ok && dv.is_cstring == sv.is_cstring {
			mem.copy(dst, src, dt.size)
			if stats != nil { stats.fields_copied += 1 }
		} else {
			if stats != nil { stats.fields_reset += 1 }
		}

	case ^runtime.Type_Info_Enum:
		sv, ok := st.variant.(^runtime.Type_Info_Enum)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		old_val, ok_r := read_enum_i64(src, sv.base)
		if !ok_r {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		old_name := ""
		found_old := false
		for i in 0 ..< len(sv.values) {
			if i64(sv.values[i]) == old_val {
				old_name = sv.names[i]
				found_old = true
				break
			}
		}
		if !found_old {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		for i in 0 ..< len(dv.names) {
			if dv.names[i] == old_name {
				new_v := i64(dv.values[i])
				_ = write_int_val(dst, dv.base, new_v, u64(new_v), true)
				if stats != nil { stats.fields_copied += 1 }
				return
			}
		}
		if stats != nil { stats.fields_reset += 1 }

	case ^runtime.Type_Info_Bit_Set:
		if same_layout(dt, st) {
			mem.copy(dst, src, dt.size)
			if stats != nil { stats.fields_copied += 1 }
		} else {
			if stats != nil { stats.fields_reset += 1 }
		}

	case ^runtime.Type_Info_Array:
		sv, ok := st.variant.(^runtime.Type_Info_Array)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		n := min(dv.count, sv.count)
		for i in 0 ..< n {
			de := rawptr(uintptr(dst) + uintptr(i * dv.elem_size))
			se := rawptr(uintptr(src) + uintptr(i * sv.elem_size))
			migrate_value(de, dv.elem, se, sv.elem, host_alloc, stats)
			if stats != nil { stats.elements_migrated += 1 }
		}

	case ^runtime.Type_Info_Struct:
		sv, ok := st.variant.(^runtime.Type_Info_Struct)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		for di in 0 ..< int(dv.field_count) {
			dname := dv.names[di]
			for si in 0 ..< int(sv.field_count) {
				if sv.names[si] == dname {
					df := rawptr(uintptr(dst) + dv.offsets[di])
					sf := rawptr(uintptr(src) + sv.offsets[si])
					migrate_value(df, dv.types[di], sf, sv.types[si], host_alloc, stats)
					break
				}
			}
		}

	case ^runtime.Type_Info_Union:
		sv, ok := st.variant.(^runtime.Type_Info_Union)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		old_tag := read_union_tag(src, sv^)
		if !sv.no_nil && old_tag == 0 {
			mem.zero(dst, dt.size)
			if stats != nil { stats.fields_copied += 1 }
			return
		}
		sidx := int(sv.no_nil ? old_tag : old_tag - 1)
		if sidx < 0 || sidx >= len(sv.variants) {
			mem.zero(dst, dt.size)
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		svar := sv.variants[sidx]
		sname := variant_display_name(svar)
		didx := -1
		// Prefer matching by named variant first, then structural compatibility.
		if len(sname) > 0 {
			for i in 0 ..< len(dv.variants) {
				if variant_display_name(dv.variants[i]) == sname {
					didx = i
					break
				}
			}
		}
		if didx < 0 {
			for i in 0 ..< len(dv.variants) {
				if same_layout(dv.variants[i], svar) {
					didx = i
					break
				}
			}
		}
		if didx < 0 {
			mem.zero(dst, dt.size)
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		mem.zero(dst, dt.size)
		migrate_value(dst, dv.variants[didx], src, svar, host_alloc, stats)
		new_tag := i64(dv.no_nil ? didx : didx + 1)
		write_union_tag(dst, dv^, new_tag)

	case ^runtime.Type_Info_Dynamic_Array:
		sv, ok := st.variant.(^runtime.Type_Info_Dynamic_Array)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		src_raw := (^runtime.Raw_Dynamic_Array)(src)
		dst_raw := (^runtime.Raw_Dynamic_Array)(dst)
		if src_raw.len == 0 {
			dst_raw.allocator = host_alloc
			if stats != nil { stats.fields_copied += 1 }
			return
		}
		if same_layout(dv.elem, sv.elem) && !type_contains_unstable(dv.elem) {
			// O(1) header transfer; always rebind allocator to host_alloc so
			// it never points into an unloaded DLL's .text segment.
			dst_raw^ = src_raw^
			if host_alloc.procedure != nil { dst_raw.allocator = host_alloc }
			src_raw^ = {}
			if stats != nil {
				stats.fields_copied += 1
				stats.elements_migrated += u32(dst_raw.len)
			}
			return
		}
		// Element layout changed: allocate new backing on host_alloc and migrate each element.
		n := src_raw.len
		if host_alloc.procedure == nil {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		new_bytes, alloc_err := mem.alloc_bytes(n * dv.elem_size, max(dv.elem.align, 1), host_alloc)
		if alloc_err != .None {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		mem.zero(raw_data(new_bytes), len(new_bytes))
		for i in 0 ..< n {
			de := rawptr(uintptr(raw_data(new_bytes)) + uintptr(i * dv.elem_size))
			se := rawptr(uintptr(src_raw.data) + uintptr(i * sv.elem_size))
			migrate_value(de, dv.elem, se, sv.elem, host_alloc, stats)
			if stats != nil { stats.elements_migrated += 1 }
		}
		if src_raw.data != nil && src_raw.allocator.procedure != nil {
			_ = mem.free(src_raw.data, src_raw.allocator)
		}
		src_raw^ = {}
		dst_raw^ = runtime.Raw_Dynamic_Array{
			data      = raw_data(new_bytes),
			len       = n,
			cap       = n,
			allocator = host_alloc,
		}
		if stats != nil { stats.fields_copied += 1 }

	case ^runtime.Type_Info_Map:
		sv, ok := st.variant.(^runtime.Type_Info_Map)
		if !ok {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		src_raw := (^runtime.Raw_Map)(src)
		dst_raw := (^runtime.Raw_Map)(dst)
		if src_raw.len == 0 {
			dst_raw.allocator = host_alloc
			if stats != nil { stats.fields_copied += 1 }
			return
		}
		if same_layout(dv.key, sv.key) && same_layout(dv.value, sv.value) &&
		   !type_contains_unstable(dv.key) && !type_contains_unstable(dv.value) {
			dst_raw^ = src_raw^
			if host_alloc.procedure != nil { dst_raw.allocator = host_alloc }
			src_raw^ = {}
			if stats != nil {
				stats.fields_copied += 1
				stats.elements_migrated += u32(dst_raw.len)
			}
			return
		}
		// Key or value layout changed: iterate source map entries and insert migrated pairs.
		if host_alloc.procedure == nil || dv.map_info == nil || sv.map_info == nil {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		dst_raw^ = runtime.Raw_Map{allocator = host_alloc}
		key_tmp, kerr := mem.alloc_bytes(max(dv.key.size, 1), max(dv.key.align, 1), host_alloc)
		val_tmp, verr := mem.alloc_bytes(max(dv.value.size, 1), max(dv.value.align, 1), host_alloc)
		defer if kerr == .None { mem.free(raw_data(key_tmp), host_alloc) }
		defer if verr == .None { mem.free(raw_data(val_tmp), host_alloc) }
		if kerr != .None || verr != .None {
			if stats != nil { stats.fields_reset += 1 }
			return
		}
		s_cap := uintptr(runtime.map_cap(src_raw^))
		ks, vs, hs, _, _ := runtime.map_kvh_data_dynamic(src_raw^, sv.map_info)
		for bucket in 0 ..< s_cap {
			if hs[bucket] == 0 { continue }
			sk := runtime.map_cell_index_dynamic(ks, sv.map_info.ks, bucket)
			sv_ptr := runtime.map_cell_index_dynamic(vs, sv.map_info.vs, bucket)
			mem.zero(raw_data(key_tmp), len(key_tmp))
			mem.zero(raw_data(val_tmp), len(val_tmp))
			migrate_value(raw_data(key_tmp), dv.key, rawptr(sk), sv.key, host_alloc, stats)
			migrate_value(raw_data(val_tmp), dv.value, rawptr(sv_ptr), sv.value, host_alloc, stats)
			h := dv.map_info.key_hasher(raw_data(key_tmp), runtime.map_seed(dst_raw^))
			_, _ = runtime.__dynamic_map_set_extra(dst_raw, dv.map_info, h, raw_data(key_tmp), raw_data(val_tmp))
			if stats != nil { stats.elements_migrated += 1 }
		}
		_ = runtime.map_free_dynamic(src_raw^, sv.map_info)
		src_raw^ = {}
		if stats != nil { stats.fields_copied += 1 }

	case ^runtime.Type_Info_Procedure,
	     ^runtime.Type_Info_Pointer,
	     ^runtime.Type_Info_Multi_Pointer,
	     ^runtime.Type_Info_Slice,
	     ^runtime.Type_Info_Any,
	     ^runtime.Type_Info_Type_Id:
		if is_nonzero_bytes(src, st.size) && stats != nil {
			stats.fields_reset += 1
		}
		mem.zero(dst, dt.size)

	case:
		if stats != nil { stats.fields_reset += 1 }
	}
}

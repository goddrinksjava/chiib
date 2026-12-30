package bindings

// Zero-allocation host VM call I/O vtable (`Host_IO`).
//
// When a language adapter (Luau, JS/TS, C#) populates `Call.io`, typed
// binding trampolines read primitive/enum/struct arguments directly off the
// host VM stack (using `Table_Reader` for structs with zero intermediate
// `map[string]plug.Value`) and push return values (including mutated `in_out`
// pointer values) directly onto the host return stack with zero `[]plug.Value`
// slice allocation. Callers without `Call.io` (e.g. C-ABI or unit tests)
// continue to use the `[]plug.Value` path transparently.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

Host_IO :: struct {
	user:       rawptr,
	argc:       int, // number of script arguments available
	index_base: i32, // 1 for Luau, 0 for JS/TS/C#
	ret_count:  int, // number of return values pushed via push_*

	// Direct argument readers (0-based `idx` into script call arguments).
	arg_kind:   proc(u: rawptr, idx: int) -> Value_Kind,
	arg_bool:   proc(u: rawptr, idx: int) -> (bool, bool),
	arg_i64:    proc(u: rawptr, idx: int) -> (i64, bool),
	arg_f64:    proc(u: rawptr, idx: int) -> (f64, bool),
	arg_string: proc(u: rawptr, idx: int) -> (string, bool),
	arg_bytes:  proc(u: rawptr, idx: int) -> ([]u8, bool),
	// Lazy table/struct reader (zero intermediate map allocation).
	arg_table:        proc(u: rawptr, idx: int) -> (Table_Reader, int, bool),
	// Optional array element access (0-based `arr_idx`, 0-based `elem_idx`).
	arg_array_len:    proc(u: rawptr, idx: int) -> (int, bool),
	arg_array_str:    proc(u: rawptr, arr_idx: int, elem_idx: int) -> (string, bool),
	arg_array_f64:    proc(u: rawptr, arr_idx: int, elem_idx: int) -> (f64, bool),
	arg_array_fill:   proc(u: rawptr, arr_idx: int, elem_idx: int, cache: ^Reflect_Cache, ctx: ^ui.Context, dst: rawptr, ti: ^runtime.Type_Info) -> bool,
	// Fallback to boxed plug.Value for complex/nested types (slices, maps, unions).
	arg_value:        proc(u: rawptr, idx: int, al: mem.Allocator) -> plug.Value,

	// Direct result writers (push straight onto host return stack).
	push_nil:         proc(u: rawptr),
	push_bool:        proc(u: rawptr, v: bool),
	push_i64:         proc(u: rawptr, v: i64),
	push_f64:         proc(u: rawptr, v: f64),
	push_string:      proc(u: rawptr, v: string),
	push_bytes:       proc(u: rawptr, v: []u8),
	push_value:       proc(u: rawptr, v: plug.Value),

	// Optional write-back hook for `ref T` host languages (e.g. C#). When nil,
	// mutated In_Out values are pushed onto the return stack instead.
	write_inout:      proc(u: rawptr, arg_idx: int, v: plug.Value) -> bool,

	// Synchronous host callbacks (scope bodies & text input filters).
	arg_is_fn:        proc(u: rawptr, idx: int) -> bool,
	call_body:        proc(u: rawptr, fn_idx: int) -> (ok: bool, err: string),
	arg_field_fn:     proc(u: rawptr, table_idx: int, field: string) -> (fn_handle: int, exists: bool, ok: bool),
	release_fn:       proc(u: rawptr, fn_handle: int),
	call_text_filter: proc(u: rawptr, fn_handle: int, old_text: string, proposed: ^[dynamic]u8) -> (accepted: bool, err: string),
	call_fn:          proc(u: rawptr, fn_idx: int, nargs: int, nrets: int) -> (ok: bool, err: string),
	call_fn_2i:       proc(u: rawptr, fn_idx: int, a: i64, b: i64) -> (ok: bool, err: string),
}

// Host_Filter_Bridge bridges a language-agnostic `Host_IO` callback handle to
// Odin's `Text_Filter_Proc` (`proc(old_text: string, proposed: ^[dynamic]u8, user: rawptr) -> bool`).
Host_Filter_Bridge :: struct {
	io:        ^Host_IO,
	fn_handle: int,
	err_msg:   string,
}

// host_io_text_filter_trampoline invokes `Host_IO.call_text_filter` from an
// Odin `Text_Filter_Proc` callback (shared by Luau, JS/TS, C#).
host_io_text_filter_trampoline :: proc(old_text: string, proposed: ^[dynamic]u8, user: rawptr) -> bool {
	b := cast(^Host_Filter_Bridge)user
	if b == nil || b.io == nil || b.io.call_text_filter == nil { return true }
	accepted, err := b.io.call_text_filter(b.io.user, b.fn_handle, old_text, proposed)
	if len(err) > 0 {
		b.err_msg = err
		return false
	}
	return accepted
}

// host_io_arg_index reads a host-indexed integer (e.g. 1-based in Luau,
// 0-based in JS/C#) and converts it to a 0-based Odin i32 index.
host_io_arg_index :: proc(io: ^Host_IO, idx: int) -> (i32, bool) {
	if io == nil || idx < 0 || idx >= io.argc { return 0, false }
	v, ok := io.arg_i64(io.user, idx)
	if !ok { return 0, false }
	return i32(v) - io.index_base, true
}

// host_io_push_index converts a 0-based Odin index (or < 0 for "none") to the
// host's index base (1-based in Luau with 0 = none, 0-based in JS/C# with -1 = none).
host_io_push_index :: proc(io: ^Host_IO, zero_based: i32) {
	if io == nil { return }
	if zero_based < 0 {
		io.push_i64(io.user, io.index_base > 0 ? 0 : -1)
	} else {
		io.push_i64(io.user, i64(zero_based + io.index_base))
	}
	io.ret_count += 1
}

// host_io_key reads a numeric widget key from argument `idx`.
host_io_key :: proc(io: ^Host_IO, idx: int) -> (u64, bool) {
	if io == nil || idx < 0 || idx >= io.argc { return 0, false }
	fv, ok := io.arg_f64(io.user, idx)
	if !ok { return 0, false }
	return u64(fv), true
}

// host_io_require_key reads a numeric widget key or returns a descriptive error.
host_io_require_key :: proc(io: ^Host_IO, idx: int) -> (u64, Error) {
	k, ok := host_io_key(io, idx)
	if !ok {
		return 0, Error{message = "widget key must be a number (use ui.key(\"name\") or ui.key_from(base, \"name\"))"}
	}
	return k, {}
}

// host_io_fill_struct populates `dst` from the table at argument `idx` using
// zero-allocation `Table_Reader` reflection.
host_io_fill_struct :: proc(call: ^Call, idx: int, dst: ^$T) -> bool {
	io := call.io
	if io == nil || idx < 0 || idx >= io.argc { return false }
	reader, handle, ok := io.arg_table(io.user, idx)
	if !ok { return false }
	cache := call.cache
	if cache == nil && call.registry != nil { cache = &call.registry.reflect }
	fill_struct(cache, &reader, handle, call.ctx, dst)
	return true
}

// host_io_require_ctx verifies an active UI frame context is bound on `call`.
host_io_require_ctx :: proc(call: ^Call) -> (^ui.Context, Error) {
	if call == nil || call.ctx == nil || call.io == nil {
		return nil, Error{message = "UI widget called outside an active frame"}
	}
	return call.ctx, {}
}

// decode_arg_io reads argument `idx` directly from `call.io` without boxing
// into `plug.Value` for primitives, enums, structs, and `in_out` pointers.
decode_arg_io :: proc($T: typeid, call: ^Call, idx: int) -> (out: T, ok: bool) {
	io := call.io
	if idx < 0 || idx >= io.argc { return {}, true }
	kind := io.arg_kind(io.user, idx)

	when T == plug.Value {
		return io.arg_value(io.user, idx, call.allocator), true
	} else when intrinsics.type_is_pointer(T) && T != ^Call && T != ^ui.Context && T != rawptr {
		if kind == .Nil { return nil, true }
		Inner :: intrinsics.type_elem_type(T)
		slot := new(Inner, call.allocator)
		when Inner == [dynamic]u8 {
			if s, sok := io.arg_string(io.user, idx); sok {
				slot^ = make([dynamic]u8, len(s), call.allocator)
				copy(slot^[:], transmute([]u8)s)
				return T(slot), true
			}
			if bs, bok := io.arg_bytes(io.user, idx); bok {
				slot^ = make([dynamic]u8, len(bs), call.allocator)
				copy(slot^[:], bs)
				return T(slot), true
			}
			return nil, false
		} else {
			iv, iok := decode_arg_io(Inner, call, idx)
			if !iok { return nil, false }
			slot^ = iv
			return T(slot), true
		}
	} else when T == bool {
		if kind == .Nil { return false, true }
		return io.arg_bool(io.user, idx)
	} else when T == string {
		if kind == .Nil { return "", true }
		return io.arg_string(io.user, idx)
	} else when intrinsics.type_is_integer(T) && !intrinsics.type_is_enum(T) {
		if kind == .Nil { return 0, true }
		iv, iok := io.arg_i64(io.user, idx)
		if !iok { return 0, false }
		return T(iv), true
	} else when intrinsics.type_is_float(T) {
		if kind == .Nil { return 0, true }
		fv, fok := io.arg_f64(io.user, idx)
		if !fok { return 0, false }
		return T(fv), true
	} else when T == ui.Px {
		if kind == .Nil { return 0, true }
		fv, fok := io.arg_f64(io.user, idx)
		if !fok { return 0, false }
		if call.ctx != nil { return ui.dp(call.ctx, f32(fv)), true }
		return ui.Px(fv), true
	} else when T == ui.Packed_Color {
		if kind == .Nil { return 0, true }
		iv, iok := io.arg_i64(io.user, idx)
		if !iok { return 0, false }
		return ui.Packed_Color(u32(iv)), true
	} else when intrinsics.type_is_enum(T) {
		if kind == .Nil { return {}, true }
		ti := type_info_of(T)
		base := runtime.type_info_base(ti)
		e, is_enum := base.variant.(^runtime.Type_Info_Enum)
		if !is_enum { return {}, false }
		if s, sok := io.arg_string(io.user, idx); sok {
			if ev, matched := match_enum_name(e, s); matched { return T(ev), true }
			return {}, false
		}
		if iv, iok := io.arg_i64(io.user, idx); iok {
			return T(iv), true
		}
		return {}, false
	} else when intrinsics.type_is_struct(T) {
		if kind == .Nil { return {}, true }
		if reader, handle, tok := io.arg_table(io.user, idx); tok {
			cache := call.cache
			tmp: Reflect_Cache
			if cache == nil && call.registry != nil { cache = &call.registry.reflect }
			if cache == nil {
				reflect_cache_init(&tmp, context.temp_allocator)
				defer reflect_cache_destroy(&tmp)
				cache = &tmp
			}
			decoded: T
			fill_struct(cache, &reader, handle, call.ctx, &decoded)
			return decoded, true
		}
		// Fallback (e.g. Sizing passed as a plain number).
		v := io.arg_value(io.user, idx, call.allocator)
		return decode_value(T, call, v)
	} else {
		v := io.arg_value(io.user, idx, call.allocator)
		return decode_value(T, call, v)
	}
}

// push_result_io writes a return value directly onto `call.io` without
// allocating `[]plug.Value` for primitives, strings, enums, and byte buffers.
push_result_io :: proc(call: ^Call, val: $T) {
	io := call.io
	when T == bool {
		io.push_bool(io.user, val)
	} else when T == string {
		io.push_string(io.user, val)
	} else when T == ui.Px {
		v := f64(val)
		if call.ctx != nil && call.ctx.scale > 0 { v /= f64(call.ctx.scale) }
		io.push_f64(io.user, v)
	} else when T == ui.Packed_Color {
		io.push_i64(io.user, i64(u32(val)))
	} else when intrinsics.type_is_integer(T) && !intrinsics.type_is_enum(T) {
		io.push_i64(io.user, i64(val))
	} else when intrinsics.type_is_float(T) {
		io.push_f64(io.user, f64(val))
	} else when intrinsics.type_is_enum(T) {
		ti := runtime.type_info_base(type_info_of(T))
		if e, ok := ti.variant.(^runtime.Type_Info_Enum); ok {
			iv := i64(val)
			for ev, i in e.values {
				if i64(ev) == iv {
					io.push_string(io.user, strings.to_lower(e.names[i], call.allocator))
					io.ret_count += 1
					return
				}
			}
		}
		io.push_i64(io.user, i64(val))
	} else when T == []u8 {
		io.push_bytes(io.user, val)
	} else {
		io.push_value(io.user, to_value(val, call.allocator, call.ctx))
	}
	io.ret_count += 1
}

// inout_push_io pushes the mutated value of an `in_out` pointer parameter onto `call.io`.
inout_push_io :: proc(call: ^Call, val: $T) {
	when intrinsics.type_is_pointer(T) && T != ^Call && T != ^ui.Context && T != rawptr {
		if val == nil { return }
		Inner :: intrinsics.type_elem_type(T)
		when Inner == [dynamic]u8 {
			call.io.push_string(call.io.user, string(val^[:]))
			call.io.ret_count += 1
		} else {
			push_result_io(call, val^)
		}
	}
}

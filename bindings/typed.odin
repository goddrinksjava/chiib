package bindings

// Automatic typed binding trampolines and value conversion used by
// `add_proc_typed`. The arity/return dispatch is compile-time generated for
// Odin's type-erased procedure values (0..8 parameters, 0..4 results); keep
// this in sync with the parameter/result limits documented on add_proc_typed.
// A leading `^Call`/`^ui.Context` parameter and a trailing
// `runtime.Source_Code_Location` parameter are injected from `Call` and are not
// exposed to scripts.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private)
arg_error :: proc(idx: int) -> Error {
	_ = idx
	return Error{message = "invalid argument"}
}

@(private)
decode_enum_raw :: proc(ti: ^runtime.Type_Info, v: plug.Value) -> (raw: i64, ok: bool) {
	base := runtime.type_info_base(ti)
	e, is_enum := base.variant.(^runtime.Type_Info_Enum)
	if !is_enum { return 0, false }
	if s, sok := plug.value_as_string(v); sok {
		if ev, matched := match_enum_name(e, s); matched {
			return i64(ev), true
		}
		return 0, false
	}
	if iv, iok := plug.value_as_i64(v); iok {
		return iv, true
	}
	return 0, false
}

@(private)
decode_arg :: proc($T: typeid, call: ^Call, args: []plug.Value, idx: int) -> (out: T, ok: bool) {
	if idx < 0 || idx >= len(args) { return {}, true }
	return decode_value(T, call, args[idx])
}

@(private)
decode_value :: proc($T: typeid, call: ^Call, v: plug.Value) -> (out: T, ok: bool) {
	when T == plug.Value {
		return v, true
	} else when T == bool {
		b, bok := plug.value_as_bool(v)
		return b, bok
	} else when T == string {
		s, sok := plug.value_as_string(v)
		return s, sok
	} else when intrinsics.type_is_integer(T) && !intrinsics.type_is_enum(T) {
		iv, iok := plug.value_as_i64(v)
		if !iok { return 0, false }
		return T(iv), true
	} else when intrinsics.type_is_float(T) {
		fv, fok := plug.value_as_f64(v)
		if !fok { return 0, false }
		return T(fv), true
	} else when T == ui.Px {
		fv, fok := plug.value_as_f64(v)
		if !fok { return 0, false }
		if call != nil && call.ctx != nil {
			return ui.dp(call.ctx, f32(fv)), true
		}
		return ui.Px(fv), true
	} else when T == ui.Packed_Color {
		iv, iok := plug.value_as_i64(v)
		if !iok { return 0, false }
		return ui.Packed_Color(u32(iv)), true
	} else when intrinsics.type_is_enum(T) {
		raw, eok := decode_enum_raw(type_info_of(T), v)
		if !eok { return 0, false }
		return T(raw), true
	} else when intrinsics.type_is_slice(T) {
		Elem :: intrinsics.type_elem_type(T)
		if Elem == u8 {
			if bs, bok := v.([]u8); bok {
				out := make([]u8, len(bs), call.allocator)
				copy(out, bs)
				return T(out), true
			}
		}
		arr, aok := v.([]plug.Value)
		if !aok { return {}, false }
		out := make([]Elem, len(arr), call.allocator)
		for item, i in arr {
			ev, eok := decode_value(Elem, call, item)
			if !eok { return {}, false }
			out[i] = ev
		}
		return T(out), true
	} else when intrinsics.type_is_struct(T) {
		if v == nil { return {}, true }
		_, is_table := v.(map[string]plug.Value)
		_, is_num := plug.value_as_f64(v)
		if !is_table && !is_num { return {}, false }
		cache := call != nil ? call.cache : nil
		tmp: Reflect_Cache
		if cache == nil && call != nil && call.registry != nil { cache = &call.registry.reflect }
		if cache == nil {
			reflect_cache_init(&tmp, context.temp_allocator)
			defer reflect_cache_destroy(&tmp)
			cache = &tmp
		}
		decoded: T
		ctx := call != nil ? call.ctx : nil
		fill_from_value(cache, v, ctx, &decoded)
		return decoded, true
	} else when intrinsics.type_is_union(T) {
		when intrinsics.type_union_variant_count(T) == 1 {
			Inner :: intrinsics.type_variant_type_of(T, 0)
			if v == nil { return {}, true }
			iv, iok := decode_value(Inner, call, v)
			if !iok { return {}, false }
			decoded: T
			(^Inner)(&decoded)^ = iv
			Tag :: intrinsics.type_union_tag_type(T)
			tag_ptr := (^Tag)(rawptr(uintptr(&decoded) + intrinsics.type_union_tag_offset(T)))
			tag_ptr^ = Tag(1)
			return decoded, true
		} else {
			#assert(false, "bindings: only single-variant Maybe unions are supported in typed bindings")
			return {}, false
		}
	} else {
		#assert(false, "bindings: unsupported typed binding parameter type")
		return {}, false
	}
}

@(private)
make_typed_handler :: proc(fn: $F, allocator: mem.Allocator) -> (handler: Handler, holder: rawptr) {
	h := new(Typed_Holder(F), allocator)
	h.fn = fn
	P :: proc(call: ^Call, args: []plug.Value, holder: ^Typed_Holder(F)) -> ([]plug.Value, Error)
	p: P = typed_trampoline
	return cast(Handler)p, rawptr(h)
}
@(private)
typed_trampoline :: proc(call: ^Call, args: []plug.Value, holder: ^Typed_Holder($F)) -> (results: []plug.Value, err: Error) {
    h := holder
    NPARAMS :: intrinsics.type_proc_parameter_count(F)
    NRETS :: intrinsics.type_proc_return_count(F)
    when NPARAMS == 0 {
        when NRETS == 0 {
            h.fn()
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn()
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn()
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn()
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn()
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn()
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn()
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn()
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn()
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
    }
    else when NPARAMS == 1 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
        when NRETS == 0 {
            h.fn(call)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
        when NRETS == 0 {
            h.fn(call.ctx)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 0)
            when TL == runtime.Source_Code_Location {
        when NRETS == 0 {
            h.fn(call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
        when NRETS == 0 {
            h.fn(nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(a0)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 2 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 1)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
        when NRETS == 0 {
            h.fn(call, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
        when NRETS == 0 {
            h.fn(call.ctx, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
        when NRETS == 0 {
            h.fn(call, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
        when NRETS == 0 {
            h.fn(call.ctx, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call, a0)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call.ctx, a0)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 1)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(a0, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(a0, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(a0, a1)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 3 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 2)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call, a0, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call, a0, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call, a0, a1)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 2)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(a0, a1, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(a0, a1, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(a0, a1, a2)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 4 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        T3 :: intrinsics.type_proc_parameter_type(F, 3)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 3)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call, a0, a1, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call, a0, a1, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 3)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 5 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        T3 :: intrinsics.type_proc_parameter_type(F, 3)
        T4 :: intrinsics.type_proc_parameter_type(F, 4)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 4)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 4)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 6 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        T3 :: intrinsics.type_proc_parameter_type(F, 3)
        T4 :: intrinsics.type_proc_parameter_type(F, 4)
        T5 :: intrinsics.type_proc_parameter_type(F, 5)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 5)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 5)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 7 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        T3 :: intrinsics.type_proc_parameter_type(F, 3)
        T4 :: intrinsics.type_proc_parameter_type(F, 4)
        T5 :: intrinsics.type_proc_parameter_type(F, 5)
        T6 :: intrinsics.type_proc_parameter_type(F, 6)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 6)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, a5)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 6)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                A6 :: T6
                a6, ok6 := decode_arg(A6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, a6)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else when NPARAMS == 8 {
        T0 :: intrinsics.type_proc_parameter_type(F, 0)
        T1 :: intrinsics.type_proc_parameter_type(F, 1)
        T2 :: intrinsics.type_proc_parameter_type(F, 2)
        T3 :: intrinsics.type_proc_parameter_type(F, 3)
        T4 :: intrinsics.type_proc_parameter_type(F, 4)
        T5 :: intrinsics.type_proc_parameter_type(F, 5)
        T6 :: intrinsics.type_proc_parameter_type(F, 6)
        T7 :: intrinsics.type_proc_parameter_type(F, 7)
        when T0 == ^Call || T0 == ^ui.Context {
            TL :: intrinsics.type_proc_parameter_type(F, 7)
            when TL == runtime.Source_Code_Location {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else when TL == rawptr {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, a5, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            } else {
                when T0 == ^Call {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
                    A6 :: T7
                    a6, ok6 := decode_arg(A6, call, args, 6)
                    if !ok6 { return nil, arg_error(6) }
        when NRETS == 0 {
            h.fn(call, a0, a1, a2, a3, a4, a5, a6)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                } else {
                    A0 :: T1
                    a0, ok0 := decode_arg(A0, call, args, 0)
                    if !ok0 { return nil, arg_error(0) }
                    A1 :: T2
                    a1, ok1 := decode_arg(A1, call, args, 1)
                    if !ok1 { return nil, arg_error(1) }
                    A2 :: T3
                    a2, ok2 := decode_arg(A2, call, args, 2)
                    if !ok2 { return nil, arg_error(2) }
                    A3 :: T4
                    a3, ok3 := decode_arg(A3, call, args, 3)
                    if !ok3 { return nil, arg_error(3) }
                    A4 :: T5
                    a4, ok4 := decode_arg(A4, call, args, 4)
                    if !ok4 { return nil, arg_error(4) }
                    A5 :: T6
                    a5, ok5 := decode_arg(A5, call, args, 5)
                    if !ok5 { return nil, arg_error(5) }
                    A6 :: T7
                    a6, ok6 := decode_arg(A6, call, args, 6)
                    if !ok6 { return nil, arg_error(6) }
        when NRETS == 0 {
            h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(call.ctx, a0, a1, a2, a3, a4, a5, a6)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
                }
            }
        } else {
            TL :: intrinsics.type_proc_parameter_type(F, 7)
            when TL == runtime.Source_Code_Location {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                A6 :: T6
                a6, ok6 := decode_arg(A6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else when TL == rawptr {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                A6 :: T6
                a6, ok6 := decode_arg(A6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, nil)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            } else {
                A0 :: T0
                a0, ok0 := decode_arg(A0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                A1 :: T1
                a1, ok1 := decode_arg(A1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                A2 :: T2
                a2, ok2 := decode_arg(A2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                A3 :: T3
                a3, ok3 := decode_arg(A3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                A4 :: T4
                a4, ok4 := decode_arg(A4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                A5 :: T5
                a5, ok5 := decode_arg(A5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                A6 :: T6
                a6, ok6 := decode_arg(A6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
                A7 :: T7
                a7, ok7 := decode_arg(A7, call, args, 7)
                if !ok7 { return nil, arg_error(7) }
        when NRETS == 0 {
            h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
            return nil, {}
        }
        else when NRETS == 1 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            when R0 == Error {
                e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                if e.message != "" { return nil, e }
                return nil, {}
            } else {
                v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 2 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            when R1 == Error {
                v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                if e.message != "" { return nil, e }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 3 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            when R2 == Error {
                v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                if e.message != "" { return nil, e }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            }
        }
        else when NRETS == 4 {
            R0 :: intrinsics.type_proc_return_type(F, 0)
            R1 :: intrinsics.type_proc_return_type(F, 1)
            R2 :: intrinsics.type_proc_return_type(F, 2)
            R3 :: intrinsics.type_proc_return_type(F, 3)
            when R3 == Error {
                v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                if e.message != "" { return nil, e }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                res := result_list(call, 4)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                res[3] = to_value(v3, call.allocator, call.ctx)
                return res, {}
            }
        }
        else {
            return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
        }
            }
        }
    }
    else {
        return nil, Error{message = "bindings: typed procedure takes more than 8 parameters"}
    }
}

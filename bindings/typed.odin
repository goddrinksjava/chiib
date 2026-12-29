package bindings

// Automatic typed binding trampolines and value conversion used by
// `add_proc_typed`. The arity/return dispatch is compile-time generated for
// Odin's type-erased procedure values (0..8 parameters, 0..4 results); keep
// this in sync with the parameter/result limits documented on add_proc_typed.
// A leading `^Call`/`^ui.Context` parameter and a trailing
// `runtime.Source_Code_Location`/`rawptr` parameter are injected from `Call`
// and are not exposed to scripts.
//
// Generic in_out pointer parameters (`^bool`, `^i32`, `^f32`, `^Struct`,
// `^[dynamic]u8`) are decoded from script values into frame-local slots, passed
// by pointer to Odin, and their mutated values are prepended to the returned
// script tuple (omitted/nil script args stay nil and are not returned).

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
	if call != nil && call.io != nil {
		return decode_arg_io(T, call, idx)
	}
	if idx < 0 || idx >= len(args) { return {}, true }
	return decode_value(T, call, args[idx])
}

@(private)
decode_value :: proc($T: typeid, call: ^Call, v: plug.Value) -> (out: T, ok: bool) {
	when T == plug.Value {
		return v, true
	} else when intrinsics.type_is_pointer(T) && T != ^Call && T != ^ui.Context && T != rawptr {
		if v == nil { return nil, true }
		Inner :: intrinsics.type_elem_type(T)
		slot := new(Inner, call.allocator)
		when Inner == [dynamic]u8 {
			if s, sok := plug.value_as_string(v); sok {
				slot^ = make([dynamic]u8, len(s), call.allocator)
				copy(slot^[:], transmute([]u8)s)
				return T(slot), true
			}
			if bs, bok := v.([]u8); bok {
				slot^ = make([dynamic]u8, len(bs), call.allocator)
				copy(slot^[:], bs)
				return T(slot), true
			}
			return nil, false
		} else {
			iv, iok := decode_value(Inner, call, v)
			if !iok { return nil, false }
			slot^ = iv
			return T(slot), true
		}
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
		if !eok { return {}, false }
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
inout_count :: proc(val: $T) -> int {
	when intrinsics.type_is_pointer(T) && T != ^Call && T != ^ui.Context && T != rawptr {
		return val != nil ? 1 : 0
	} else {
		return 0
	}
}

@(private)
inout_write :: proc(res: []plug.Value, idx: ^int, call: ^Call, val: $T) {
	when intrinsics.type_is_pointer(T) && T != ^Call && T != ^ui.Context && T != rawptr {
		if val == nil { return }
		Inner :: intrinsics.type_elem_type(T)
		when Inner == [dynamic]u8 {
			res[idx^] = strings.clone(string(val^[:]), call.allocator)
		} else {
			res[idx^] = to_value(val^, call.allocator, call.ctx)
		}
		idx^ += 1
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
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    return nil, {}
                }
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
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    return nil, {}
                }
                res := result_list(call, 1)
                res[0] = to_value(v0, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1 := h.fn()
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    push_result_io(call, v1)
                    return nil, {}
                }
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
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    push_result_io(call, v1)
                    return nil, {}
                }
                res := result_list(call, 2)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2 := h.fn()
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    push_result_io(call, v1)
                    push_result_io(call, v2)
                    return nil, {}
                }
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
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    push_result_io(call, v1)
                    push_result_io(call, v2)
                    return nil, {}
                }
                res := result_list(call, 3)
                res[0] = to_value(v0, call.allocator, call.ctx)
                res[1] = to_value(v1, call.allocator, call.ctx)
                res[2] = to_value(v2, call.allocator, call.ctx)
                return res, {}
            } else {
                v0, v1, v2, v3 := h.fn()
                if call != nil && call.io != nil {
                    push_result_io(call, v0)
                    push_result_io(call, v1)
                    push_result_io(call, v2)
                    push_result_io(call, v3)
                    return nil, {}
                }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        res := result_list(call, 1)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1 := h.fn(call)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        res := result_list(call, 2)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(call)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        res := result_list(call, 3)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        res[2] = to_value(v2, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(call)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        res := result_list(call, 1)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1 := h.fn(call.ctx)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        res := result_list(call, 2)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(call.ctx)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        res := result_list(call, 3)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        res[2] = to_value(v2, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(call.ctx)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        res := result_list(call, 1)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1 := h.fn(call.loc)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        res := result_list(call, 2)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(call.loc)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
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
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        res := result_list(call, 3)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        res[2] = to_value(v2, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(call.loc)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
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
                    h.fn(call.user)
                        return nil, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(call.user)
                        if e.message != "" { return nil, e }
                        return nil, {}
                    } else {
                        v0 := h.fn(call.user)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        res := result_list(call, 1)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        res := result_list(call, 1)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1 := h.fn(call.user)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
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
                        v0, v1, e := h.fn(call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        res := result_list(call, 2)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(call.user)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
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
                        v0, v1, v2, e := h.fn(call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        res := result_list(call, 3)
                        res[0] = to_value(v0, call.allocator, call.ctx)
                        res[1] = to_value(v1, call.allocator, call.ctx)
                        res[2] = to_value(v2, call.allocator, call.ctx)
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(call.user)
                        if call != nil && call.io != nil {
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                when NRETS == 0 {
                    h.fn(a0)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                    } else {
                        v0 := h.fn(a0)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 1)
                when TL == runtime.Source_Code_Location {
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            res := result_list(call, 2)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            res := result_list(call, 3)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            res[2] = to_value(v2, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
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
                        h.fn(call, call.user)
                            return nil, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, call.user)
                            if e.message != "" { return nil, e }
                            return nil, {}
                        } else {
                            v0 := h.fn(call, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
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
                            v0, v1, e := h.fn(call, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            res := result_list(call, 2)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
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
                            v0, v1, v2, e := h.fn(call, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            res := result_list(call, 3)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            res[2] = to_value(v2, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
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
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 1)
                when TL == runtime.Source_Code_Location {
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            res := result_list(call, 2)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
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
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            res := result_list(call, 3)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            res[2] = to_value(v2, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, call.loc)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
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
                        h.fn(call.ctx, call.user)
                            return nil, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, call.user)
                            if e.message != "" { return nil, e }
                            return nil, {}
                        } else {
                            v0 := h.fn(call.ctx, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            res := result_list(call, 1)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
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
                            v0, v1, e := h.fn(call.ctx, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            res := result_list(call, 2)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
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
                            v0, v1, v2, e := h.fn(call.ctx, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            res := result_list(call, 3)
                            res[0] = to_value(v0, call.allocator, call.ctx)
                            res[1] = to_value(v1, call.allocator, call.ctx)
                            res[2] = to_value(v2, call.allocator, call.ctx)
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, call.user)
                            if call != nil && call.io != nil {
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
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
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                when NRETS == 0 {
                    h.fn(a0, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                when NRETS == 0 {
                    h.fn(a0, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                when NRETS == 0 {
                    h.fn(a0, a1)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 2)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 2)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                when NRETS == 0 {
                    h.fn(a0, a1, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                when NRETS == 0 {
                    h.fn(a0, a1, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 3)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 3)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, a2, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, a2, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 4)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 4)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, a2, a3, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, a2, a3, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 5)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 5)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, a2, a3, a4, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 6)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 6)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                P6 :: intrinsics.type_proc_parameter_type(F, 6)
                a6, ok6 := decode_arg(P6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
        when T0 == ^Call || T0 == ^ui.Context {
            when T0 == ^Call {
                TL :: intrinsics.type_proc_parameter_type(F, 7)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    P7 :: intrinsics.type_proc_parameter_type(F, 7)
                    a7, ok7 := decode_arg(P7, call, args, 6)
                    if !ok7 { return nil, arg_error(6) }
                    when NRETS == 0 {
                        h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            return res, {}
                        } else {
                            v0 := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                }
            } else {
                TL :: intrinsics.type_proc_parameter_type(F, 7)
                when TL == runtime.Source_Code_Location {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.loc)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else when TL == rawptr {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, call.user)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else {
                        return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                    }
                } else {
                    P1 :: intrinsics.type_proc_parameter_type(F, 1)
                    a1, ok1 := decode_arg(P1, call, args, 0)
                    if !ok1 { return nil, arg_error(0) }
                    P2 :: intrinsics.type_proc_parameter_type(F, 2)
                    a2, ok2 := decode_arg(P2, call, args, 1)
                    if !ok2 { return nil, arg_error(1) }
                    P3 :: intrinsics.type_proc_parameter_type(F, 3)
                    a3, ok3 := decode_arg(P3, call, args, 2)
                    if !ok3 { return nil, arg_error(2) }
                    P4 :: intrinsics.type_proc_parameter_type(F, 4)
                    a4, ok4 := decode_arg(P4, call, args, 3)
                    if !ok4 { return nil, arg_error(3) }
                    P5 :: intrinsics.type_proc_parameter_type(F, 5)
                    a5, ok5 := decode_arg(P5, call, args, 4)
                    if !ok5 { return nil, arg_error(4) }
                    P6 :: intrinsics.type_proc_parameter_type(F, 6)
                    a6, ok6 := decode_arg(P6, call, args, 5)
                    if !ok6 { return nil, arg_error(5) }
                    P7 :: intrinsics.type_proc_parameter_type(F, 7)
                    a7, ok7 := decode_arg(P7, call, args, 6)
                    if !ok7 { return nil, arg_error(6) }
                    when NRETS == 0 {
                        h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            return res, {}
                    }
                    else when NRETS == 1 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        when R0 == Error {
                            e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            if io_n == 0 { return nil, {} }
                            res := result_list(call, io_n)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            return res, {}
                        } else {
                            v0 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 2 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        when R1 == Error {
                            v0, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 1)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 3 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        when R2 == Error {
                            v0, v1, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 2)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        }
                    }
                    else when NRETS == 4 {
                        R0 :: intrinsics.type_proc_return_type(F, 0)
                        R1 :: intrinsics.type_proc_return_type(F, 1)
                        R2 :: intrinsics.type_proc_return_type(F, 2)
                        R3 :: intrinsics.type_proc_return_type(F, 3)
                        when R3 == Error {
                            v0, v1, v2, e := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if e.message != "" { return nil, e }
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 3)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            return res, {}
                        } else {
                            v0, v1, v2, v3 := h.fn(call.ctx, a1, a2, a3, a4, a5, a6, a7)
                            if call != nil && call.io != nil {
                                inout_push_io(call, a1)
                                inout_push_io(call, a2)
                                inout_push_io(call, a3)
                                inout_push_io(call, a4)
                                inout_push_io(call, a5)
                                inout_push_io(call, a6)
                                inout_push_io(call, a7)
                                push_result_io(call, v0)
                                push_result_io(call, v1)
                                push_result_io(call, v2)
                                push_result_io(call, v3)
                                return nil, {}
                            }
                            io_n := inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                            res := result_list(call, io_n + 4)
                            ri := 0
                            inout_write(res, &ri, call, a1)
                            inout_write(res, &ri, call, a2)
                            inout_write(res, &ri, call, a3)
                            inout_write(res, &ri, call, a4)
                            inout_write(res, &ri, call, a5)
                            inout_write(res, &ri, call, a6)
                            inout_write(res, &ri, call, a7)
                            res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                            res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                P6 :: intrinsics.type_proc_parameter_type(F, 6)
                a6, ok6 := decode_arg(P6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.loc)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else when TL == rawptr {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                P6 :: intrinsics.type_proc_parameter_type(F, 6)
                a6, ok6 := decode_arg(P6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 3 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    when R2 == Error {
                        v0, v1, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 4 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    R2 :: intrinsics.type_proc_return_type(F, 2)
                    R3 :: intrinsics.type_proc_return_type(F, 3)
                    when R3 == Error {
                        v0, v1, v2, e := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, call.user)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else {
                    return nil, Error{message = "bindings: typed procedure returns more than 4 values"}
                }
            } else {
                P0 :: intrinsics.type_proc_parameter_type(F, 0)
                a0, ok0 := decode_arg(P0, call, args, 0)
                if !ok0 { return nil, arg_error(0) }
                P1 :: intrinsics.type_proc_parameter_type(F, 1)
                a1, ok1 := decode_arg(P1, call, args, 1)
                if !ok1 { return nil, arg_error(1) }
                P2 :: intrinsics.type_proc_parameter_type(F, 2)
                a2, ok2 := decode_arg(P2, call, args, 2)
                if !ok2 { return nil, arg_error(2) }
                P3 :: intrinsics.type_proc_parameter_type(F, 3)
                a3, ok3 := decode_arg(P3, call, args, 3)
                if !ok3 { return nil, arg_error(3) }
                P4 :: intrinsics.type_proc_parameter_type(F, 4)
                a4, ok4 := decode_arg(P4, call, args, 4)
                if !ok4 { return nil, arg_error(4) }
                P5 :: intrinsics.type_proc_parameter_type(F, 5)
                a5, ok5 := decode_arg(P5, call, args, 5)
                if !ok5 { return nil, arg_error(5) }
                P6 :: intrinsics.type_proc_parameter_type(F, 6)
                a6, ok6 := decode_arg(P6, call, args, 6)
                if !ok6 { return nil, arg_error(6) }
                P7 :: intrinsics.type_proc_parameter_type(F, 7)
                a7, ok7 := decode_arg(P7, call, args, 7)
                if !ok7 { return nil, arg_error(7) }
                when NRETS == 0 {
                    h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        return res, {}
                }
                else when NRETS == 1 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    when R0 == Error {
                        e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        if io_n == 0 { return nil, {} }
                        res := result_list(call, io_n)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        return res, {}
                    } else {
                        v0 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    }
                }
                else when NRETS == 2 {
                    R0 :: intrinsics.type_proc_return_type(F, 0)
                    R1 :: intrinsics.type_proc_return_type(F, 1)
                    when R1 == Error {
                        v0, e := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if e.message != "" { return nil, e }
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 1)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 2)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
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
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 3)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        return res, {}
                    } else {
                        v0, v1, v2, v3 := h.fn(a0, a1, a2, a3, a4, a5, a6, a7)
                        if call != nil && call.io != nil {
                            inout_push_io(call, a0)
                            inout_push_io(call, a1)
                            inout_push_io(call, a2)
                            inout_push_io(call, a3)
                            inout_push_io(call, a4)
                            inout_push_io(call, a5)
                            inout_push_io(call, a6)
                            inout_push_io(call, a7)
                            push_result_io(call, v0)
                            push_result_io(call, v1)
                            push_result_io(call, v2)
                            push_result_io(call, v3)
                            return nil, {}
                        }
                        io_n := inout_count(a0) + inout_count(a1) + inout_count(a2) + inout_count(a3) + inout_count(a4) + inout_count(a5) + inout_count(a6) + inout_count(a7)
                        res := result_list(call, io_n + 4)
                        ri := 0
                        inout_write(res, &ri, call, a0)
                        inout_write(res, &ri, call, a1)
                        inout_write(res, &ri, call, a2)
                        inout_write(res, &ri, call, a3)
                        inout_write(res, &ri, call, a4)
                        inout_write(res, &ri, call, a5)
                        inout_write(res, &ri, call, a6)
                        inout_write(res, &ri, call, a7)
                        res[ri] = to_value(v0, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v1, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v2, call.allocator, call.ctx); ri += 1
                        res[ri] = to_value(v3, call.allocator, call.ctx); ri += 1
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

package plugin

import "core:encoding/json"
import "core:mem"
import "core:strings"

// Value is the language-agnostic data representation exchanged across plugin
// method calls and event channels. A `nil` Value represents null.
Value :: union {
	bool,
	i64,
	f64,
	string,
	[]u8,
	[]Value,
	map[string]Value,
}

// value_clone deep-copies `v` using `allocator`. Caller owns the returned
// value and frees it with `value_destroy`.
value_clone :: proc(v: Value, allocator := context.allocator) -> Value {
	switch val in v {
	case bool:
		return val
	case i64:
		return val
	case f64:
		return val
	case string:
		return strings.clone(val, allocator)
	case []u8:
		out := make([]u8, len(val), allocator)
		copy(out, val)
		return out
	case []Value:
		out := make([]Value, len(val), allocator)
		for item, i in val {
			out[i] = value_clone(item, allocator)
		}
		return out
	case map[string]Value:
		out := make(map[string]Value, len(val), allocator)
		for k, item in val {
			out[strings.clone(k, allocator)] = value_clone(item, allocator)
		}
		return out
	}
	return nil
}

// value_destroy recursively frees all heap memory owned by `v`.
value_destroy :: proc(v: Value, allocator := context.allocator) {
	switch val in v {
	case bool, i64, f64:
		return
	case string:
		delete(val, allocator)
	case []u8:
		delete(val, allocator)
	case []Value:
		for item in val {
			value_destroy(item, allocator)
		}
		delete(val, allocator)
	case map[string]Value:
		for k, item in val {
			delete(k, allocator)
			value_destroy(item, allocator)
		}
		delete(val)
	}
}

// value_map_get looks up `key` in a map `Value`, returning (nil, false) if `v`
// is not a map or `key` is absent.
value_map_get :: proc(v: Value, key: string) -> (Value, bool) {
	m, ok := v.(map[string]Value)
	if !ok { return nil, false }
	item, found := m[key]
	return item, found
}

// value_as_string extracts a string from `v`.
value_as_string :: proc(v: Value) -> (string, bool) {
	s, ok := v.(string)
	return s, ok
}

// value_as_i64 extracts an integer from `v`, truncating `f64` if exact.
value_as_i64 :: proc(v: Value) -> (i64, bool) {
	switch val in v {
	case i64:
		return val, true
	case f64:
		iv := i64(val)
		if f64(iv) == val { return iv, true }
	case bool, string, []u8, []Value, map[string]Value:
	}
	return 0, false
}

// value_as_f64 extracts a floating-point number from `v`, widening `i64`.
value_as_f64 :: proc(v: Value) -> (f64, bool) {
	switch val in v {
	case f64:
		return val, true
	case i64:
		return f64(val), true
	case bool, string, []u8, []Value, map[string]Value:
	}
	return 0, false
}

// value_as_bool extracts a boolean from `v`.
value_as_bool :: proc(v: Value) -> (bool, bool) {
	b, ok := v.(bool)
	return b, ok
}

@(private = "file")
to_json_value :: proc(v: Value, allocator: mem.Allocator) -> json.Value {
	switch val in v {
	case bool:
		return val
	case i64:
		return val
	case f64:
		return val
	case string:
		return strings.clone(val, allocator)
	case []u8:
		arr := make(json.Array, len(val), allocator)
		for b, i in val { arr[i] = i64(b) }
		return arr
	case []Value:
		arr := make(json.Array, len(val), allocator)
		for item, i in val { arr[i] = to_json_value(item, allocator) }
		return arr
	case map[string]Value:
		obj := make(json.Object, len(val), allocator)
		for k, item in val { obj[strings.clone(k, allocator)] = to_json_value(item, allocator) }
		return obj
	}
	return nil
}

@(private = "file")
from_json_value :: proc(jv: json.Value, allocator: mem.Allocator) -> Value {
	switch val in jv {
	case json.Null:
		return nil
	case json.Boolean:
		return bool(val)
	case json.Integer:
		return i64(val)
	case json.Float:
		return f64(val)
	case json.String:
		return strings.clone(string(val), allocator)
	case json.Array:
		out := make([]Value, len(val), allocator)
		for item, i in val { out[i] = from_json_value(item, allocator) }
		return out
	case json.Object:
		out := make(map[string]Value, len(val), allocator)
		for k, item in val { out[strings.clone(k, allocator)] = from_json_value(item, allocator) }
		return out
	}
	return nil
}

// value_to_json serializes `v` to a JSON string owned by `allocator`.
value_to_json :: proc(v: Value, allocator := context.allocator) -> (string, bool) {
	jv := to_json_value(v, context.temp_allocator)
	defer json.destroy_value(jv, context.temp_allocator)
	data, err := json.marshal(jv, allocator = allocator)
	if err != nil { return "", false }
	return string(data), true
}

// value_from_json parses JSON bytes into an owned `Value` allocated with
// `allocator`. Caller frees the result with `value_destroy`.
value_from_json :: proc(data: []u8, allocator := context.allocator) -> (Value, bool) {
	jv, err := json.parse(data, allocator = context.temp_allocator)
	if err != nil { return nil, false }
	defer json.destroy_value(jv, context.temp_allocator)
	return from_json_value(jv, allocator), true
}

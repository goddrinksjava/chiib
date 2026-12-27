package inspect

// raddbg-inspired composable user state visualization
// (docs/design/plan-diagnostics-inspector.md §4.5).
//
// Three composable layers preserve default RTTI walking for untouched fields:
//   1. Odin struct field tags (`inspect:"omit|hex|bin|color|table|inline|len|bytes|label:..."`)
//   2. Declarative per-type rules (`inspect_type_omit`, `inspect_type_only`,
//      `inspect_type_field_fmt`, `inspect_type_view_fmt`) + built-in chiib type views
//   3. Procedural composable views (`inspect_type_view`) with recursive
//      `state_walk_*` fallback and an active `(ptr, ti)` recursion guard.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"

// State_Handle identifies one registered root app-state pointer (0 = invalid).
State_Handle :: distinct u32

// State_Node_Kind classifies how a node in the state tree is presented.
State_Node_Kind :: enum u8 {
	Value,     // leaf text ("42", "0x00FF", ".Running", "\"hello\"")
	Group,     // expandable struct / array / container; val = inline summary
	Color,     // inline RGBA swatch (aux = r,g,b,a) + formatted text
	Table,     // 2D matrix / grid (aux[0]=rows, aux[1]=cols; children = cells)
	Bytes,     // compact hex/ASCII byte preview
	Truncated, // explicit "… (+N more)" indicator
}

// State_Node_Flag annotates state nodes without extra fields.
State_Node_Flag :: enum u8 {
	Virtual,  // computed/derived row not backed by a direct struct field
	Fallback, // unreadable/opaque type (rawptr, proc, map, etc.)
	Inline,   // prefer compact single-line summary when collapsed
}

// State_Node is one pointer-free hierarchical record in a State_Snapshot.
State_Node :: struct {
	parent:  i32, // -1 = root
	kind:    State_Node_Kind,
	flags:   bit_set[State_Node_Flag; u8],
	key_off: i32,
	key_len: i32,
	val_off: i32,
	val_len: i32,
	aux:     [4]f32, // RGBA for .Color, {rows, cols, 0, 0} for .Table
}

// State_Snapshot holds one frame's hierarchical state nodes and string arena.
State_Snapshot :: struct {
	nodes:     [dynamic]State_Node,
	strings:   [dynamic]u8,
	truncated: bool,
}

state_snapshot_reset :: proc(s: ^State_Snapshot) {
	if s == nil { return }
	clear(&s.nodes)
	clear(&s.strings)
	s.truncated = false
}

state_snapshot_destroy :: proc(s: ^State_Snapshot) {
	if s == nil { return }
	delete(s.nodes)
	delete(s.strings)
	s^ = {}
}

state_snapshot_copy :: proc(dst, src: ^State_Snapshot) {
	if dst == nil || src == nil { return }
	clear(&dst.nodes)
	clear(&dst.strings)
	append(&dst.nodes, ..src.nodes[:])
	append(&dst.strings, ..src.strings[:])
	dst.truncated = src.truncated
}

state_node_key :: proc(s: ^State_Snapshot, n: ^State_Node) -> string {
	if s == nil || n == nil || n.key_len <= 0 { return "" }
	end := int(n.key_off) + int(n.key_len)
	if n.key_off < 0 || end > len(s.strings) { return "" }
	return string(s.strings[n.key_off:end])
}

state_node_val :: proc(s: ^State_Snapshot, n: ^State_Node) -> string {
	if s == nil || n == nil || n.val_len <= 0 { return "" }
	end := int(n.val_off) + int(n.val_len)
	if n.val_off < 0 || end > len(s.strings) { return "" }
	return string(s.strings[n.val_off:end])
}

// State_Dump_Limits bounds per-frame state walking to prevent runaway memory/time.
State_Dump_Limits :: struct {
	max_depth:      i32, // default 6
	max_items:      i32, // default 32 per array/slice/container
	max_string_len: i32, // default 128 bytes
	max_nodes:      i32, // default 512 nodes per frame total
	max_bytes:      i32, // default 16 KB per frame string arena
}

state_dump_limits_default :: proc() -> State_Dump_Limits {
	return State_Dump_Limits{
		max_depth      = 6,
		max_items      = 32,
		max_string_len = 128,
		max_nodes      = 512,
		max_bytes      = 16 * 1024,
	}
}

// State_Field_Fmt selects a built-in display rule for a field or type.
State_Field_Fmt :: enum u8 {
	Default,
	Omit,
	Hex,
	Bin,
	Color,
	Table,
	Inline,
	Len,
	Bytes,
}

// State_View_Trampoline bridges type-erased registry storage to typed `^T`
// callbacks without needing closures in Odin.
State_View_Trampoline :: #type proc(w: ^State_Writer, ptr: rawptr, fn_raw: rawptr, user: rawptr)

State_Root_Entry :: struct {
	handle: State_Handle,
	name:   string, // owned clone
	ptr:    rawptr,
	ti:     ^runtime.Type_Info,
}

State_Field_Override :: struct {
	field: string, // owned clone
	fmt:   State_Field_Fmt,
}

State_Type_Rule :: struct {
	ti:              ^runtime.Type_Info,
	type_name:       string, // owned clone for structural/hot-reload fallback match
	view_fmt:        State_Field_Fmt,
	omit_fields:     [dynamic]string,
	only_fields:     [dynamic]string,
	field_overrides: [dynamic]State_Field_Override,
	trampoline:      State_View_Trampoline,
	fn_raw:          rawptr,
	user:            rawptr,
	is_dll_view:     bool,
}

// State_Session_Override stores an interactive UI override (hex/omit/pin) set
// by the user in the State tab for a dotted node path without recompiling.
State_Session_Override :: struct {
	path: string, // owned clone
	fmt:  State_Field_Fmt,
	pin:  bool,
}

// State_Registry owns registered app-state roots, per-type visualization rules,
// and session-local UI overrides.
State_Registry :: struct {
	allocator:         mem.Allocator,
	next_handle:       u32,
	roots:             [dynamic]State_Root_Entry,
	rules:             [dynamic]State_Type_Rule,
	session_overrides: [dynamic]State_Session_Override,
	limits:            State_Dump_Limits,
}

// state_registry_init prepares `reg` and installs built-in chiib type views.
state_registry_init :: proc(reg: ^State_Registry, allocator := context.allocator) {
	reg.allocator = allocator
	reg.limits = state_dump_limits_default()
	// Built-in chiib type views out of the box.
	registry_type_view_fmt(reg, ui.Packed_Color, .Color)
	registry_type_view_fmt(reg, r.Color, .Color)
	registry_type_view_fmt(reg, ui.Vec2, .Inline)
	registry_type_view_fmt(reg, ui.Rect, .Inline)
	registry_type_view_fmt(reg, ui.Inset, .Inline)
	registry_type_omit(reg, ui.Scroll_State, {"vel_x", "vel_y", "dragging_thumb_x", "dragging_thumb_y"})
}

state_registry_destroy :: proc(reg: ^State_Registry) {
	if reg == nil { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	for e in reg.roots { delete(e.name, al) }
	delete(reg.roots)
	for &rule in reg.rules {
		delete(rule.type_name, al)
		for f in rule.omit_fields { delete(f, al) }
		delete(rule.omit_fields)
		for f in rule.only_fields { delete(f, al) }
		delete(rule.only_fields)
		for fo in rule.field_overrides { delete(fo.field, al) }
		delete(rule.field_overrides)
	}
	delete(reg.rules)
	for o in reg.session_overrides { delete(o.path, al) }
	delete(reg.session_overrides)
	reg^ = {}
}

// state_registry_clear_dll_views clears procedural State_View_Proc pointers
// registered by a hot-reloaded DLL before DLL unload (same invariant as hot.set_logger).
state_registry_clear_dll_views :: proc(reg: ^State_Registry) {
	if reg == nil { return }
	for &rule in reg.rules {
		if rule.is_dll_view {
			rule.trampoline = nil
			rule.fn_raw = nil
			rule.user = nil
			rule.is_dll_view = false
		}
	}
}

@(private = "file")
type_display_name :: proc(ti: ^runtime.Type_Info) -> string {
	if ti == nil { return "" }
	if n, ok := ti.variant.(^runtime.Type_Info_Named); ok {
		return n.name
	}
	return ""
}

@(private = "file")
registry_find_or_add_rule :: proc(reg: ^State_Registry, ti: ^runtime.Type_Info) -> ^State_Type_Rule {
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	tname := type_display_name(ti)
	for &rule in reg.rules {
		if rule.ti == ti || (len(tname) > 0 && rule.type_name == tname) {
			return &rule
		}
	}
	append(&reg.rules, State_Type_Rule{
		ti        = ti,
		type_name = len(tname) > 0 ? strings.clone(tname, al) : "",
	})
	return &reg.rules[len(reg.rules) - 1]
}

@(private = "file")
registry_find_rule :: proc(reg: ^State_Registry, ti: ^runtime.Type_Info) -> ^State_Type_Rule {
	if reg == nil || ti == nil { return nil }
	tname := type_display_name(ti)
	for &rule in reg.rules {
		if rule.ti == ti { return &rule }
	}
	if len(tname) > 0 {
		for &rule in reg.rules {
			if rule.type_name == tname { return &rule }
		}
	}
	return nil
}

registry_register_root_raw :: proc(reg: ^State_Registry, name: string, ptr: rawptr, ti: ^runtime.Type_Info) -> State_Handle {
	if reg == nil || ptr == nil || ti == nil { return 0 }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	reg.next_handle += 1
	h := State_Handle(reg.next_handle)
	append(&reg.roots, State_Root_Entry{
		handle = h,
		name   = strings.clone(name, al),
		ptr    = ptr,
		ti     = ti,
	})
	return h
}

registry_register_root :: proc(reg: ^State_Registry, name: string, ptr: ^$T) -> State_Handle {
	return registry_register_root_raw(reg, name, rawptr(ptr), type_info_of(T))
}

registry_unregister_root :: proc(reg: ^State_Registry, handle: State_Handle) {
	if reg == nil || handle == 0 { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	for i in 0 ..< len(reg.roots) {
		if reg.roots[i].handle == handle {
			delete(reg.roots[i].name, al)
			ordered_remove(&reg.roots, i)
			return
		}
	}
}

registry_type_omit :: proc(reg: ^State_Registry, $T: typeid, fields: []string) {
	if reg == nil { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	rule := registry_find_or_add_rule(reg, type_info_of(T))
	for f in fields {
		dup := false
		for ex in rule.omit_fields {
			if ex == f { dup = true; break }
		}
		if !dup { append(&rule.omit_fields, strings.clone(f, al)) }
	}
}

registry_type_only :: proc(reg: ^State_Registry, $T: typeid, fields: []string) {
	if reg == nil { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	rule := registry_find_or_add_rule(reg, type_info_of(T))
	for f in rule.only_fields { delete(f, al) }
	clear(&rule.only_fields)
	for f in fields {
		append(&rule.only_fields, strings.clone(f, al))
	}
}

registry_type_field_fmt :: proc(reg: ^State_Registry, $T: typeid, field: string, f: State_Field_Fmt) {
	if reg == nil { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	rule := registry_find_or_add_rule(reg, type_info_of(T))
	for &fo in rule.field_overrides {
		if fo.field == field {
			fo.fmt = f
			return
		}
	}
	append(&rule.field_overrides, State_Field_Override{field = strings.clone(field, al), fmt = f})
}

registry_type_view_fmt :: proc(reg: ^State_Registry, $T: typeid, f: State_Field_Fmt) {
	if reg == nil { return }
	rule := registry_find_or_add_rule(reg, type_info_of(T))
	rule.view_fmt = f
}

registry_type_view :: proc(
	reg: ^State_Registry,
	$T: typeid,
	fn: proc(w: ^State_Writer, val: ^T, user: rawptr),
	user: rawptr = nil,
	is_dll := false,
) {
	if reg == nil { return }
	tramp :: proc(w: ^State_Writer, ptr: rawptr, fn_raw: rawptr, u: rawptr) {
		typed := cast(proc(w: ^State_Writer, val: ^T, user: rawptr))fn_raw
		typed(w, cast(^T)ptr, u)
	}
	rule := registry_find_or_add_rule(reg, type_info_of(T))
	rule.trampoline = tramp
	rule.fn_raw = rawptr(fn)
	rule.user = user
	rule.is_dll_view = is_dll
}

registry_set_session_override :: proc(reg: ^State_Registry, path: string, f: State_Field_Fmt, pin: bool) {
	if reg == nil || len(path) == 0 { return }
	al := reg.allocator
	if al.procedure == nil { al = context.allocator }
	for &o in reg.session_overrides {
		if o.path == path {
			o.fmt = f
			o.pin = pin
			return
		}
	}
	append(&reg.session_overrides, State_Session_Override{
		path = strings.clone(path, al),
		fmt  = f,
		pin  = pin,
	})
}

// --- State_Writer & RTTI walker ---------------------------------------------

@(private = "file")
Active_View_Guard :: struct {
	ptr: rawptr,
	ti:  ^runtime.Type_Info,
}

// State_Writer is passed to procedural State_View_Proc callbacks and drives
// bounded, zero-alloc hierarchical state capture.
State_Writer :: struct {
	reg:        ^State_Registry,
	out:        ^State_Snapshot,
	limits:     State_Dump_Limits,
	cur_parent: i32,
	depth:      i32,
	guards:     [16]Active_View_Guard,
	guard_len:  int,
}

@(private = "file")
writer_append_str :: proc(w: ^State_Writer, s: string) -> (off: i32, length: i32) {
	if len(s) == 0 { return -1, 0 }
	max_b := int(w.limits.max_bytes)
	if len(w.out.strings) >= max_b {
		w.out.truncated = true
		return -1, 0
	}
	avail := max_b - len(w.out.strings)
	n := min(len(s), avail)
	if n < len(s) { w.out.truncated = true }
	off = i32(len(w.out.strings))
	for i in 0 ..< n { append(&w.out.strings, s[i]) }
	return off, i32(n)
}

@(private = "file")
writer_add_node :: proc(
	w: ^State_Writer,
	kind: State_Node_Kind,
	key, val: string,
	flags: bit_set[State_Node_Flag; u8] = {},
	aux: [4]f32 = {},
) -> i32 {
	if w == nil || w.out == nil { return -1 }
	if i32(len(w.out.nodes)) >= w.limits.max_nodes {
		w.out.truncated = true
		return -1
	}
	koff, klen := writer_append_str(w, key)
	voff, vlen := writer_append_str(w, val)
	idx := i32(len(w.out.nodes))
	append(&w.out.nodes, State_Node{
		parent  = w.cur_parent,
		kind    = kind,
		flags   = flags,
		key_off = koff,
		key_len = klen,
		val_off = voff,
		val_len = vlen,
		aux     = aux,
	})
	return idx
}

state_max_items :: proc(w: ^State_Writer) -> int {
	if w == nil { return 32 }
	return int(max(w.limits.max_items, 1))
}

state_summary :: proc(w: ^State_Writer, text: string) {
	if w == nil || w.out == nil || w.cur_parent < 0 || int(w.cur_parent) >= len(w.out.nodes) { return }
	voff, vlen := writer_append_str(w, text)
	w.out.nodes[w.cur_parent].val_off = voff
	w.out.nodes[w.cur_parent].val_len = vlen
}

state_value :: proc(w: ^State_Writer, key, val: string) {
	_ = writer_add_node(w, .Value, key, val)
}

state_virtual :: proc(w: ^State_Writer, key, val: string) {
	_ = writer_add_node(w, .Value, key, val, {.Virtual})
}

state_color :: proc(w: ^State_Writer, key: string, rgba: [4]f32, text := "") {
	buf: [64]u8
	lbl := text
	if len(lbl) == 0 {
		r8 := u8(clamp(rgba[0] * 255.0 + 0.5, 0, 255))
		g8 := u8(clamp(rgba[1] * 255.0 + 0.5, 0, 255))
		b8 := u8(clamp(rgba[2] * 255.0 + 0.5, 0, 255))
		a8 := u8(clamp(rgba[3] * 255.0 + 0.5, 0, 255))
		lbl = fmt.bprintf(buf[:], "#%02X%02X%02X%02X", r8, g8, b8, a8)
	}
	_ = writer_add_node(w, .Color, key, lbl, {}, rgba)
}

state_table :: proc(w: ^State_Writer, key: string, rows, cols: i32, cells: []f32) {
	buf: [64]u8
	sum := fmt.bprintf(buf[:], "%dx%d", rows, cols)
	grp := writer_add_node(w, .Table, key, sum, {}, {f32(rows), f32(cols), 0, 0})
	if grp < 0 { return }
	prev := w.cur_parent
	w.cur_parent = grp
	defer w.cur_parent = prev
	for r_i in 0 ..< int(rows) {
		rbuf: [256]u8
		pos := 0
		for c_i in 0 ..< int(cols) {
			ci := r_i * int(cols) + c_i
			if ci >= len(cells) { break }
			sep := c_i > 0 ? "  " : ""
			s := fmt.bprintf(rbuf[pos:], "%s%.3f", sep, cells[ci])
			pos += len(s)
		}
		kbuf: [16]u8
		rk := fmt.bprintf(kbuf[:], "[%d]", r_i)
		_ = writer_add_node(w, .Value, rk, string(rbuf[:pos]))
	}
}

state_bytes :: proc(w: ^State_Writer, key: string, data: []u8) {
	buf: [128]u8
	show := min(len(data), 16)
	pos := 0
	for i in 0 ..< show {
		sep := i > 0 ? " " : ""
		s := fmt.bprintf(buf[pos:], "%s%02X", sep, data[i])
		pos += len(s)
	}
	if len(data) > show {
		s := fmt.bprintf(buf[pos:], " … (%d B)", len(data))
		pos += len(s)
	}
	_ = writer_add_node(w, .Bytes, key, string(buf[:pos]))
}

state_group_begin :: proc(w: ^State_Writer, key: string, summary := "") -> i32 {
	prev := w.cur_parent
	idx := writer_add_node(w, .Group, key, summary)
	if idx >= 0 {
		w.cur_parent = idx
		w.depth += 1
	}
	return prev
}

state_group_end :: proc(w: ^State_Writer, saved_parent: i32) {
	if w == nil { return }
	w.cur_parent = saved_parent
	if w.depth > 0 { w.depth -= 1 }
}

state_truncated :: proc(w: ^State_Writer, omitted: int) {
	if omitted <= 0 { return }
	buf: [32]u8
	s := fmt.bprintf(buf[:], "… (+%d more)", omitted)
	_ = writer_add_node(w, .Truncated, "…", s)
}

state_walk :: proc(w: ^State_Writer, key: string, ptr: ^$T) {
	state_walk_any(w, key, rawptr(ptr), type_info_of(T))
}

state_walk_index :: proc(w: ^State_Writer, idx: int, ptr: ^$T) {
	buf: [24]u8
	k := fmt.bprintf(buf[:], "[%d]", idx)
	state_walk_any(w, k, rawptr(ptr), type_info_of(T))
}

state_walk_fields :: proc(w: ^State_Writer, ptr: ^$T) {
	walk_struct_fields(w, rawptr(ptr), type_info_of(T), nil, nil, nil)
}

state_walk_fields_except :: proc(w: ^State_Writer, ptr: ^$T, omit: []string) {
	walk_struct_fields(w, rawptr(ptr), type_info_of(T), omit, nil, nil)
}

state_walk_fields_only :: proc(w: ^State_Writer, ptr: ^$T, only: []string) {
	walk_struct_fields(w, rawptr(ptr), type_info_of(T), nil, only, nil)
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

@(private = "file")
parse_inspect_tag :: proc(tag: string) -> (fmt_kind: State_Field_Fmt, label: string) {
	if len(tag) == 0 { return .Default, "" }
	val, ok := reflect.struct_tag_lookup(reflect.Struct_Tag(tag), "inspect")
	if !ok || len(val) == 0 { return .Default, "" }
	rest := val
	for len(rest) > 0 {
		tok := rest
		if idx := strings.index_byte(rest, ','); idx >= 0 {
			tok = rest[:idx]
			rest = rest[idx + 1:]
		} else {
			rest = ""
		}
		tok = strings.trim_space(tok)
		switch tok {
		case "omit":   fmt_kind = .Omit
		case "hex":    fmt_kind = .Hex
		case "bin":    fmt_kind = .Bin
		case "color":  fmt_kind = .Color
		case "table":  fmt_kind = .Table
		case "inline": fmt_kind = .Inline
		case "len":    fmt_kind = .Len
		case "bytes":  fmt_kind = .Bytes
		case:
			if strings.has_prefix(tok, "label:") {
				label = tok[len("label:"):]
			}
		}
	}
	return fmt_kind, label
}

@(private = "file")
read_int_u64 :: proc(ptr: rawptr, ti: ^runtime.Type_Info) -> (sval: i64, uval: u64, signed: bool, ok: bool) {
	u := unwrap_named(ti)
	iv, is_int := u.variant.(^runtime.Type_Info_Integer)
	if !is_int { return 0, 0, false, false }
	if iv.signed {
		switch u.size {
		case 1: return i64((^i8)(ptr)^), 0, true, true
		case 2: return i64((^i16)(ptr)^), 0, true, true
		case 4: return i64((^i32)(ptr)^), 0, true, true
		case 8: return (^i64)(ptr)^, 0, true, true
		}
	} else {
		switch u.size {
		case 1: return 0, u64((^u8)(ptr)^), false, true
		case 2: return 0, u64((^u16)(ptr)^), false, true
		case 4: return 0, u64((^u32)(ptr)^), false, true
		case 8: return 0, (^u64)(ptr)^, false, true
		}
	}
	return 0, 0, false, false
}

@(private = "file")
read_f64 :: proc(ptr: rawptr, ti: ^runtime.Type_Info) -> (f64, bool) {
	u := unwrap_named(ti)
	if _, ok := u.variant.(^runtime.Type_Info_Float); !ok { return 0, false }
	switch u.size {
	case 4: return f64((^f32)(ptr)^), true
	case 8: return (^f64)(ptr)^, true
	}
	return 0, false
}

@(private = "file")
extract_color_rgba :: proc(ptr: rawptr, ti: ^runtime.Type_Info) -> ([4]f32, bool) {
	u := unwrap_named(ti)
	if iv, ok := u.variant.(^runtime.Type_Info_Integer); ok && !iv.signed && u.size == 4 {
		v := (^u32)(ptr)^
		return {
			f32(v & 0xFF) / 255.0,
			f32((v >> 8) & 0xFF) / 255.0,
			f32((v >> 16) & 0xFF) / 255.0,
			f32((v >> 24) & 0xFF) / 255.0,
		}, true
	}
	if av, ok := u.variant.(^runtime.Type_Info_Array); ok && av.count == 4 {
		eu := unwrap_named(av.elem)
		if _, is_f := eu.variant.(^runtime.Type_Info_Float); is_f && eu.size == 4 {
			arr := (^[4]f32)(ptr)^
			return arr, true
		}
		if _, is_i := eu.variant.(^runtime.Type_Info_Integer); is_i && eu.size == 1 {
			arr := (^[4]u8)(ptr)^
			return {f32(arr[0]) / 255.0, f32(arr[1]) / 255.0, f32(arr[2]) / 255.0, f32(arr[3]) / 255.0}, true
		}
	}
	if sv, ok := u.variant.(^runtime.Type_Info_Struct); ok && sv.field_count == 4 && u.size == 16 {
		// e.g. render.Color{r, g, b, a: f32}
		all_f32 := true
		for i in 0 ..< 4 {
			eu := unwrap_named(sv.types[i])
			if _, is_f := eu.variant.(^runtime.Type_Info_Float); !is_f || eu.size != 4 {
				all_f32 = false
				break
			}
		}
		if all_f32 {
			arr := (^[4]f32)(ptr)^
			return arr, true
		}
	}
	return {}, false
}

@(private = "file")
format_scalar_into :: proc(buf: []u8, ptr: rawptr, ti: ^runtime.Type_Info, fmt_kind: State_Field_Fmt) -> (string, bool) {
	u := unwrap_named(ti)
	#partial switch v in u.variant {
	case ^runtime.Type_Info_Boolean:
		b := (^bool)(ptr)^
		return b ? "true" : "false", true
	case ^runtime.Type_Info_Integer:
		sv, uv, signed, ok := read_int_u64(ptr, ti)
		if !ok { return "", false }
		if fmt_kind == .Hex {
			hv := signed ? u64(sv) : uv
			return fmt.bprintf(buf, "0x%X", hv), true
		}
		if fmt_kind == .Bin {
			hv := signed ? u64(sv) : uv
			return fmt.bprintf(buf, "0b%b", hv), true
		}
		if signed { return fmt.bprintf(buf, "%d", sv), true }
		return fmt.bprintf(buf, "%d", uv), true
	case ^runtime.Type_Info_Float:
		fv, ok := read_f64(ptr, ti)
		if !ok { return "", false }
		return fmt.bprintf(buf, "%.4g", fv), true
	case ^runtime.Type_Info_Rune:
		rn := (^rune)(ptr)^
		return fmt.bprintf(buf, "'%r'", rn), true
	case ^runtime.Type_Info_Enum:
		sv, uv, signed, ok := read_int_u64(ptr, v.base)
		if !ok { return "", false }
		val := signed ? runtime.Type_Info_Enum_Value(sv) : runtime.Type_Info_Enum_Value(uv)
		for ev, idx in v.values {
			if ev == val && idx < len(v.names) {
				return fmt.bprintf(buf, ".%s", v.names[idx]), true
			}
		}
		return fmt.bprintf(buf, "%d", val), true
	case ^runtime.Type_Info_String:
		if v.is_cstring {
			cs := (^cstring)(ptr)^
			if cs == nil { return "nil", true }
			s := string(cs)
			n := min(len(s), min(len(buf) - 4, 96))
			return fmt.bprintf(buf, "\"%s\"", s[:n]), true
		}
		s := (^string)(ptr)^
		n := min(len(s), min(len(buf) - 4, 96))
		if n < len(s) {
			return fmt.bprintf(buf, "\"%s…\" (%d B)", s[:n], len(s)), true
		}
		return fmt.bprintf(buf, "\"%s\"", s[:n]), true
	}
	return "", false
}

@(private = "file")
format_inline_struct :: proc(buf: []u8, ptr: rawptr, ti: ^runtime.Type_Info) -> (string, bool) {
	u := unwrap_named(ti)
	sv, ok := u.variant.(^runtime.Type_Info_Struct)
	if !ok || sv.field_count == 0 || sv.field_count > 6 { return "", false }
	pos := 0
	buf[pos] = '{'; pos += 1
	tmp: [48]u8
	for i in 0 ..< int(sv.field_count) {
		if i > 0 && pos + 2 < len(buf) {
			buf[pos] = ','; buf[pos + 1] = ' '; pos += 2
		}
		fp := rawptr(uintptr(ptr) + sv.offsets[i])
		fs, fok := format_scalar_into(tmp[:], fp, sv.types[i], .Default)
		if !fok { return "", false }
		s := fmt.bprintf(buf[pos:], "%s=%s", sv.names[i], fs)
		pos += len(s)
		if pos + 2 >= len(buf) { break }
	}
	if pos < len(buf) { buf[pos] = '}'; pos += 1 }
	return string(buf[:pos]), true
}

@(private = "file")
field_in_list :: proc(name: string, list: []string) -> bool {
	for x in list {
		if x == name { return true }
	}
	return false
}

@(private = "file")
walk_struct_fields :: proc(
	w: ^State_Writer,
	ptr: rawptr,
	ti: ^runtime.Type_Info,
	omit: []string,
	only: []string,
	rule: ^State_Type_Rule,
) {
	u := unwrap_named(ti)
	sv, ok := u.variant.(^runtime.Type_Info_Struct)
	if !ok { return }

	// If `only` is specified (either argument or rule), emit fields in `only` order.
	effective_only := only
	if len(effective_only) == 0 && rule != nil && len(rule.only_fields) > 0 {
		effective_only = rule.only_fields[:]
	}

	emit_field :: proc(w: ^State_Writer, ptr: rawptr, sv: ^runtime.Type_Info_Struct, i: int, omit: []string, rule: ^State_Type_Rule) {
		fname := sv.names[i]
		if field_in_list(fname, omit) { return }
		if rule != nil && field_in_list(fname, rule.omit_fields[:]) { return }
		tag_fmt, tag_label := parse_inspect_tag(sv.tags[i])
		eff_fmt := tag_fmt
		if eff_fmt == .Default && rule != nil {
			for fo in rule.field_overrides {
				if fo.field == fname { eff_fmt = fo.fmt; break }
			}
		}
		if eff_fmt == .Omit { return }
		disp := len(tag_label) > 0 ? tag_label : fname
		fp := rawptr(uintptr(ptr) + sv.offsets[i])
		walk_value_fmt(w, disp, fp, sv.types[i], eff_fmt)
	}

	if len(effective_only) > 0 {
		for want in effective_only {
			for i in 0 ..< int(sv.field_count) {
				if sv.names[i] == want {
					emit_field(w, ptr, sv, i, omit, rule)
					break
				}
			}
		}
		return
	}

	lim := min(int(sv.field_count), int(w.limits.max_items))
	for i in 0 ..< lim {
		emit_field(w, ptr, sv, i, omit, rule)
	}
	if int(sv.field_count) > lim {
		state_truncated(w, int(sv.field_count) - lim)
	}
}

@(private = "file")
walk_value_fmt :: proc(w: ^State_Writer, key: string, ptr: rawptr, ti: ^runtime.Type_Info, field_fmt: State_Field_Fmt) {
	if w == nil || ptr == nil || ti == nil {
		_ = writer_add_node(w, .Value, key, "nil", {.Fallback})
		return
	}
	if field_fmt == .Omit { return }

	rule := registry_find_rule(w.reg, ti)
	eff_fmt := field_fmt
	if eff_fmt == .Default && rule != nil && rule.view_fmt != .Default {
		eff_fmt = rule.view_fmt
	}
	if eff_fmt == .Omit { return }

	// Check recursion guard before invoking procedural custom view.
	if rule != nil && rule.trampoline != nil && field_fmt == .Default {
		already := false
		for i in 0 ..< w.guard_len {
			if w.guards[i].ptr == ptr && w.guards[i].ti == ti {
				already = true
				break
			}
		}
		if !already && w.guard_len < len(w.guards) {
			w.guards[w.guard_len] = Active_View_Guard{ptr = ptr, ti = ti}
			w.guard_len += 1
			saved := state_group_begin(w, key, type_display_name(ti))
			rule.trampoline(w, ptr, rule.fn_raw, rule.user)
			state_group_end(w, saved)
			w.guard_len -= 1
			return
		}
	}

	// Specialized visualizers (Color, Table, Bytes, Len, Inline).
	if eff_fmt == .Color {
		if rgba, ok := extract_color_rgba(ptr, ti); ok {
			state_color(w, key, rgba)
			return
		}
	}

	u := unwrap_named(ti)
	if eff_fmt == .Table {
		if mv, ok := u.variant.(^runtime.Type_Info_Matrix); ok {
			eu := unwrap_named(mv.elem)
			if _, is_f := eu.variant.(^runtime.Type_Info_Float); is_f && eu.size == 4 {
				cells := (cast([^]f32)ptr)[:mv.row_count * mv.column_count]
				state_table(w, key, i32(mv.row_count), i32(mv.column_count), cells)
				return
			}
		}
	}

	if eff_fmt == .Bytes {
		#partial switch v in u.variant {
		case ^runtime.Type_Info_Slice:
			if v.elem_size == 1 {
				raw := (^runtime.Raw_Slice)(ptr)^
				if raw.data != nil && raw.len >= 0 {
					state_bytes(w, key, (cast([^]u8)raw.data)[:raw.len])
					return
				}
			}
		case ^runtime.Type_Info_Array:
			if v.elem_size == 1 {
				state_bytes(w, key, (cast([^]u8)ptr)[:v.count])
				return
			}
		}
	}

	if eff_fmt == .Len {
		buf: [48]u8
		#partial switch v in u.variant {
		case ^runtime.Type_Info_String:
			s := (^string)(ptr)^
			state_value(w, key, fmt.bprintf(buf[:], "%d bytes", len(s)))
			return
		case ^runtime.Type_Info_Slice:
			raw := (^runtime.Raw_Slice)(ptr)^
			state_value(w, key, fmt.bprintf(buf[:], "[%d items]", raw.len))
			return
		case ^runtime.Type_Info_Dynamic_Array:
			raw := (^runtime.Raw_Dynamic_Array)(ptr)^
			state_value(w, key, fmt.bprintf(buf[:], "[%d / %d items]", raw.len, raw.cap))
			return
		case ^runtime.Type_Info_Array:
			state_value(w, key, fmt.bprintf(buf[:], "[%d items]", v.count))
			return
		}
	}

	if eff_fmt == .Inline {
		buf: [160]u8
		if s, ok := format_inline_struct(buf[:], ptr, ti); ok {
			_ = writer_add_node(w, .Value, key, s, {.Inline})
			return
		}
	}

	// Scalars
	sbuf: [160]u8
	if s, ok := format_scalar_into(sbuf[:], ptr, ti, eff_fmt); ok {
		state_value(w, key, s)
		return
	}

	// Depth guard for composite types
	if w.depth >= w.limits.max_depth {
		_ = writer_add_node(w, .Truncated, key, "… (max depth)")
		return
	}

	#partial switch v in u.variant {
	case ^runtime.Type_Info_Bit_Set:
		sv, uv, signed, ok := read_int_u64(ptr, v.underlying != nil ? v.underlying : ti)
		hv := ok ? (signed ? u64(sv) : uv) : 0
		state_value(w, key, fmt.bprintf(sbuf[:], "0x%X", hv))
	case ^runtime.Type_Info_Struct:
		sum := type_display_name(ti)
		if is, ok := format_inline_struct(sbuf[:], ptr, ti); ok {
			sum = is
		}
		saved := state_group_begin(w, key, sum)
		walk_struct_fields(w, ptr, ti, nil, nil, rule)
		state_group_end(w, saved)
	case ^runtime.Type_Info_Array:
		saved := state_group_begin(w, key, fmt.bprintf(sbuf[:], "[%d]", v.count))
		walk_sequence_elems(w, ptr, v.count, v.elem_size, v.elem)
		state_group_end(w, saved)
	case ^runtime.Type_Info_Slice:
		raw := (^runtime.Raw_Slice)(ptr)^
		saved := state_group_begin(w, key, fmt.bprintf(sbuf[:], "[%d]", raw.len))
		walk_sequence_elems(w, raw.data, raw.len, v.elem_size, v.elem)
		state_group_end(w, saved)
	case ^runtime.Type_Info_Dynamic_Array:
		raw := (^runtime.Raw_Dynamic_Array)(ptr)^
		saved := state_group_begin(w, key, fmt.bprintf(sbuf[:], "[%d / %d]", raw.len, raw.cap))
		walk_sequence_elems(w, raw.data, raw.len, v.elem_size, v.elem)
		state_group_end(w, saved)
	case ^runtime.Type_Info_Pointer:
		p := (^rawptr)(ptr)^
		_ = writer_add_node(w, .Value, key, fmt.bprintf(sbuf[:], "0x%X", uintptr(p)), {.Fallback})
	case ^runtime.Type_Info_Multi_Pointer:
		p := (^rawptr)(ptr)^
		_ = writer_add_node(w, .Value, key, fmt.bprintf(sbuf[:], "[^] 0x%X", uintptr(p)), {.Fallback})
	case ^runtime.Type_Info_Procedure:
		p := (^rawptr)(ptr)^
		_ = writer_add_node(w, .Value, key, fmt.bprintf(sbuf[:], "proc 0x%X", uintptr(p)), {.Fallback})
	case ^runtime.Type_Info_Map:
		raw := (^runtime.Raw_Map)(ptr)^
		_ = writer_add_node(w, .Value, key, fmt.bprintf(sbuf[:], "map[%d entries]", raw.len), {.Fallback})
	case:
		tname := type_display_name(ti)
		if len(tname) == 0 { tname = "<opaque>" }
		_ = writer_add_node(w, .Value, key, tname, {.Fallback})
	}
}

@(private = "file")
walk_sequence_elems :: proc(w: ^State_Writer, data: rawptr, count, elem_size: int, elem_ti: ^runtime.Type_Info) {
	if data == nil || count <= 0 { return }
	lim := min(count, int(w.limits.max_items))
	for i in 0 ..< lim {
		kbuf: [24]u8
		ek := fmt.bprintf(kbuf[:], "[%d]", i)
		walk_value_fmt(w, ek, rawptr(uintptr(data) + uintptr(i * elem_size)), elem_ti, .Default)
	}
	if count > lim { state_truncated(w, count - lim) }
}

state_walk_any :: proc(w: ^State_Writer, key: string, ptr: rawptr, ti: ^runtime.Type_Info) {
	walk_value_fmt(w, key, ptr, ti, .Default)
}

// state_capture_all walks every registered root in `reg` into `out` (reusing
// `out`'s backing arrays for zero steady-state allocations).
state_capture_all :: proc(reg: ^State_Registry, out: ^State_Snapshot) {
	state_snapshot_reset(out)
	if reg == nil || len(reg.roots) == 0 { return }
	w := State_Writer{
		reg        = reg,
		out        = out,
		limits     = reg.limits,
		cur_parent = -1,
		depth      = 0,
	}
	for root in reg.roots {
		walk_value_fmt(&w, root.name, root.ptr, root.ti, .Default)
	}
}

// --- Hierarchical diff with collapsed-parent change rollup ------------------

State_Diff_Kind :: enum u8 {
	Unchanged,
	Added,
	Changed,
	Child_Changed, // rolled up onto ancestors of Added/Changed nodes
}

// state_snapshot_diff computes per-node diff kinds for `cur` relative to `prev`
// and rolls up `.Child_Changed` onto every ancestor of a modified node.
// `out_kinds` is resized to `len(cur.nodes)`.
state_snapshot_diff :: proc(cur, prev: ^State_Snapshot, out_kinds: ^[dynamic]State_Diff_Kind) {
	clear(out_kinds)
	if cur == nil || len(cur.nodes) == 0 { return }
	resize(out_kinds, len(cur.nodes))
	if prev == nil || len(prev.nodes) == 0 {
		return
	}

	// Precompute cumulative FNV-1a path hashes on stack (snapshots are bounded
	// to <= 512 nodes by default) so path matching avoids O(N^2 * D) root walks.
	path_hash_mix :: proc(h: u64, s: string) -> u64 {
		v := (h ~ 0x9E3779B97F4A7C15) * 0x100000001B3
		for i in 0 ..< len(s) {
			v = (v ~ u64(s[i])) * 0x100000001B3
		}
		return v
	}
	same_path :: proc(a: ^State_Snapshot, ai: i32, b: ^State_Snapshot, bi: i32) -> bool {
		ca, cb := ai, bi
		for ca >= 0 && cb >= 0 {
			if state_node_key(a, &a.nodes[ca]) != state_node_key(b, &b.nodes[cb]) {
				return false
			}
			ca = a.nodes[ca].parent
			cb = b.nodes[cb].parent
		}
		return ca == cb
	}

	cur_h := make([]u64, len(cur.nodes), context.temp_allocator)
	for i in 0 ..< len(cur.nodes) {
		p := cur.nodes[i].parent
		ph := (p >= 0 && int(p) < i) ? cur_h[p] : u64(0xCBF29CE484222325)
		cur_h[i] = path_hash_mix(ph, state_node_key(cur, &cur.nodes[i]))
	}
	prev_h := make([]u64, len(prev.nodes), context.temp_allocator)
	for j in 0 ..< len(prev.nodes) {
		p := prev.nodes[j].parent
		ph := (p >= 0 && int(p) < j) ? prev_h[p] : u64(0xCBF29CE484222325)
		prev_h[j] = path_hash_mix(ph, state_node_key(prev, &prev.nodes[j]))
	}

	for i in 0 ..< len(cur.nodes) {
		cn := &cur.nodes[i]
		ch := cur_h[i]
		matched := -1
		for j in 0 ..< len(prev.nodes) {
			if prev_h[j] == ch && same_path(cur, i32(i), prev, i32(j)) {
				matched = j
				break
			}
		}
		if matched < 0 {
			out_kinds[i] = .Added
		} else {
			pn := &prev.nodes[matched]
			if cn.kind != pn.kind || state_node_val(cur, cn) != state_node_val(prev, pn) || cn.aux != pn.aux {
				out_kinds[i] = .Changed
			} else {
				out_kinds[i] = .Unchanged
			}
		}
	}

	// Roll up Child_Changed onto ancestors so collapsed groups show a change badge.
	for i in 0 ..< len(cur.nodes) {
		if out_kinds[i] == .Added || out_kinds[i] == .Changed {
			p := cur.nodes[i].parent
			for p >= 0 && int(p) < len(out_kinds) {
				if out_kinds[p] == .Unchanged {
					out_kinds[p] = .Child_Changed
				}
				p = cur.nodes[p].parent
			}
		}
	}
}

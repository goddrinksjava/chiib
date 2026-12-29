#+feature dynamic-literals

package bindings

import "core:c"
import "core:mem"
import "core:strings"
import "core:testing"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
Mock_Val :: union {
	bool,
	f64,
	string,
	map[string]Mock_Val,
}

@(private = "file")
Mock_VM :: struct {
	stack:       [dynamic]Mock_Val,
	visit_count: int,
}

@(private = "file")
mock_reader :: proc(vm: ^Mock_VM) -> Table_Reader {
	return Table_Reader{
		user = vm,
		iter_fields = proc(user: rawptr, table_handle: int, visit_ctx: rawptr, visit: Field_Visit_Proc) {
			vm := (^Mock_VM)(user)
			m, ok := vm.stack[table_handle].(map[string]Mock_Val)
			if !ok { return }
			for k, v in m {
				vm.visit_count += 1
				append(&vm.stack, v)
				idx := len(vm.stack) - 1
				kind := Value_Kind.Nil
				switch _ in v {
				case bool:                kind = .Bool
				case f64:                 kind = .Number
				case string:              kind = .String
				case map[string]Mock_Val: kind = .Table
				}
				visit(visit_ctx, k, idx, kind)
				pop(&vm.stack)
			}
		},
		as_bool   = proc(user: rawptr, h: int) -> bool   { v, _ := ((^Mock_VM)(user)).stack[h].(bool); return v },
		as_f64    = proc(user: rawptr, h: int) -> f64    { v, _ := ((^Mock_VM)(user)).stack[h].(f64); return v },
		as_string = proc(user: rawptr, h: int) -> string { v, _ := ((^Mock_VM)(user)).stack[h].(string); return v },
	}
}

@(test)
test_fill_struct_is_o_passed_keys_and_reports_unknown :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 2.0, 0)
	defer _ = ui.end_frame(&ctx)

	cache: Reflect_Cache
	reflect_cache_init(&cache)
	defer reflect_cache_destroy(&cache)

	vm: Mock_VM
	defer delete(vm.stack)
	// Pass only 3 keys into 50+ field ui.Options (including 1 typo key).
	opt_tbl := make(map[string]Mock_Val)
	defer delete(opt_tbl)
	opt_tbl["gap"] = f64(8)
	opt_tbl["justify"] = string("between")
	opt_tbl["padding_typo"] = f64(12)
	append(&vm.stack, opt_tbl)

	unknown_field: string
	r := mock_reader(&vm)
	o: ui.Options
	fill_struct(&cache, &r, 0, &ctx, &o, proc(sname, fname: string, u: rawptr) {
		(^string)(u)^ = fname
	}, &unknown_field)

	// Must visit ONLY the 3 passed keys, never all 50+ fields of ui.Options!
	testing.expect_value(t, vm.visit_count, 3)
	testing.expect_value(t, o.gap, ui.Px(16))
	testing.expect_value(t, o.justify, ui.Justify.Between)
	testing.expect_value(t, unknown_field, "padding_typo")
}

@(test)
test_emit_struct_type_luau_ts_and_c_header :: proc(t: ^testing.T) {
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)

	emit_struct_type(&sb, "SliderOpts", type_info_of(wdg.Slider_Opts), .Luau)
	testing.expect(t, strings.contains(strings.to_string(sb), "min: (number)?,"), "luau min field")

	strings.builder_reset(&sb)
	emit_struct_type(&sb, "SliderOpts", type_info_of(wdg.Slider_Opts), .TypeScript)
	testing.expect(t, strings.contains(strings.to_string(sb), "min?: number;"), "ts min field")

	strings.builder_reset(&sb)
	emit_struct_type(&sb, "Chiib_Slider_Opts", type_info_of(wdg.Slider_Opts), .C_Header)
	c_out := strings.to_string(sb)
	testing.expect(t, strings.contains(c_out, "typedef struct Chiib_Slider_Opts {"), "c header")
	testing.expect(t, strings.contains(c_out, "float min;"), "c float min field")
}

@(test)
test_state_store_and_cabi_roundtrip :: proc(t: ^testing.T) {
	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)

	ti := text_input_state(&ss, 1)
	append(&ti.text, ..transmute([]u8)string("hello"))
	_ = scroll_state(&ss, 2)
	_ = combo_state(&ss, 3)
	_ = modal_state(&ss, 4)
	_ = number_input_state(&ss, 5)
	_ = tree_state(&ss, 6)
	_ = tooltip_state(&ss, 7)
	testing.expect_value(t, string(text_input_state(&ss, 1).text[:]), "hello")

	// Direct C-ABI widget declaration with zero marshalling.
	ctx := chiib_ui_context_create()
	defer chiib_ui_context_destroy(ctx)
	chiib_ui_begin_frame(ctx, 400, 300, 1, 0)
	chiib_ui_open_column(ctx, 1, 8)
	lbl := "Go"
	_ = chiib_wdg_button(ctx, 2, Chiib_Str{ptr = raw_data(lbl), len = c.size_t(len(lbl))}, 0)
	val: f32 = 0.5
	_ = chiib_wdg_slider(ctx, 3, &val, 0, 1, 0.1)
	chiib_wdg_progress(ctx, 4, 0.5)
	chiib_ui_close(ctx)
	testing.expect_value(t, chiib_ui_end_frame(ctx), u8(ui.Error.None))
}

@(test)
test_third_party_module_spec_and_bind_tags :: proc(t: ^testing.T) {
	Map_Style :: enum u8 { Standard, Satellite, Dark }
	Map_Opts :: struct {
		zoom:     f32       `bind:"name=zoom_level,doc=Camera zoom level"`,
		style:    Map_Style `bind:"doc=Tile style"`,
		internal: rawptr    `bind:"skip"`,
	}

	spec: Module_Spec
	module_spec_init(&spec, "maps", "Third-party map widget")
	defer module_spec_destroy(&spec)
	add_enum(&spec, "MapStyle", type_info_of(Map_Style), "Map tile themes")
	add_type(&spec, "MapOpts", type_info_of(Map_Opts), "Map options")
	add_proc(&spec, {
		name    = "view",
		doc     = "Renders an interactive map.",
		params  = {{name = "key", type_str = "string"}, {name = "opts", type_str = "MapOpts?"}},
		returns = {{name = "clicked", type_str = "boolean"}},
	})

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)

	emit_module_defs(&sb, &spec, .Luau)
	luau_defs := strings.to_string(sb)
	testing.expect(t, strings.contains(luau_defs, `export type MapStyle = "standard" | "satellite" | "dark"`), "luau enum")
	testing.expect(t, strings.contains(luau_defs, "--- Map tile themes"), "luau docs use Moonwave --- comments")
	testing.expect(t, strings.contains(luau_defs, "--- Renders an interactive map."), "luau proc doc attached")
	testing.expect(t, strings.contains(luau_defs, "--- Camera zoom level"), "luau field doc attached")
	testing.expect(t, strings.contains(luau_defs, "zoom_level: (number)?,"), "luau renamed field")
	testing.expect(t, !strings.contains(luau_defs, "internal"), "skipped field omitted")
	testing.expect(t, strings.contains(luau_defs, "declare maps: {"), "luau module block")

	strings.builder_reset(&sb)
	emit_module_defs(&sb, &spec, .TypeScript)
	ts_defs := strings.to_string(sb)
	testing.expect(t, strings.contains(ts_defs, "export declare namespace maps {"), "ts namespace")
	testing.expect(t, strings.contains(ts_defs, "function view(key: string, opts?: MapOpts): boolean;"), "ts proc")

	strings.builder_reset(&sb)
	emit_module_defs(&sb, &spec, .C_Header)
	c_defs := strings.to_string(sb)
	testing.expect(t, strings.contains(c_defs, "typedef enum MapStyle {"), "c enum")
	testing.expect(t, strings.contains(c_defs, "bool chiib_maps_view(Chiib_Str key, MapOpts opts);"), "c proc")
}

@(test)
test_cabi_plugin_bridge :: proc(t: ^testing.T) {
	plat := chiib_platform_name()
	testing.expect(t, plat.ptr != nil && plat.len > 0)

	reg := chiib_plugin_registry_create()
	defer chiib_plugin_registry_destroy(reg)

	plug.register_method(reg, "echo", "say", proc(args: plug.Value, _: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		if s, ok := plug.value_as_string(args); ok {
			return strings.clone(s, al), {}
		}
		return strings.clone("empty", al), {}
	})

	ch_s := "echo"
	m_s := "say"
	arg_s := `"hello-cabi"`
	ch := Chiib_Str{ptr = raw_data(ch_s), len = c.size_t(len(ch_s))}
	m := Chiib_Str{ptr = raw_data(m_s), len = c.size_t(len(m_s))}
	a := Chiib_Str{ptr = raw_data(arg_s), len = c.size_t(len(arg_s))}

	testing.expect(t, chiib_plugin_has_method(reg, ch, m))

	buf: [64]u8
	out_len: c.size_t
	rc := chiib_plugin_call_json(reg, ch, m, a, &buf[0], len(buf), &out_len)
	testing.expect_value(t, rc, u8(0))
	testing.expect_value(t, string(buf[:out_len]), `"hello-cabi"`)
}

@(private = "file")
Reg_Tone :: enum u8 { Cool, Warm }
@(private = "file")
Reg_Opts :: struct {
	zoom:     f32  `bind:"name=zoom_level,doc=Camera zoom level"`,
	tone:     Reg_Tone `bind:"doc=Tone"`,
	internal: rawptr `bind:"skip"`,
}
@(private = "file")
reg_map_view :: proc(call: ^Call, key: string, opts: Reg_Opts) -> (bool, string, Error) {
	_ = call
	if key == "bad" { return false, "", Error{message = "bad key"} }
	return opts.zoom > 1, key, {}
}
@(private = "file")
reg_map_count :: proc() -> i64 { return 42 }
@(private = "file")
reg_map_maybe :: proc(n: Maybe(i32)) -> i32 {
	if v, ok := n.?; ok { return v }
	return -1
}

@(test)
test_registry_typed_proc_mount_and_defs :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)

	mod := register_module(&reg, "maps", "Third-party map bindings")
	testing.expect(t, mod != nil)
	p := add_proc(mod, "view", "Renders a map.", reg_map_view)
	testing.expect(t, p != nil)
	add_proc(mod, "count", "Returns a count.", reg_map_count)
	add_proc(mod, "maybe", "Tests Maybe params.", reg_map_maybe)
	add_value(mod, "default_zoom", i64(2), "Default zoom")

	// Generated definitions include auto-registered enum/struct and all procs.
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	registry_emit_defs(&sb, &reg, .Luau)
	defs := strings.to_string(sb)
	testing.expect(t, strings.contains(defs, `export type Reg_Tone = "cool" | "warm"`), "auto enum")
	testing.expect(t, strings.contains(defs, "zoom_level: (number)?,"), "renamed field")
	testing.expect(t, strings.contains(defs, "view: (key: string, opts: Reg_Opts) -> (boolean, string),"), "luau proc")
	testing.expect(t, !strings.contains(defs, "Error"), "Error return omitted")

	strings.builder_reset(&sb)
	registry_emit_defs(&sb, &reg, .TypeScript)
	ts := strings.to_string(sb)
	testing.expect(t, strings.contains(ts, "export declare namespace maps {"), "ts namespace")
	testing.expect(t, strings.contains(ts, "function view(key: string, opts: Reg_Opts): [boolean, string];"), "ts proc")

	// Invoke handlers through the VM-neutral Call surface.
	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	call := Call{
		state     = &ss,
		cache     = &reg.reflect,
		allocator = context.temp_allocator,
		registry  = &reg,
		module    = mod,
		user      = nil,
	}
	opts := map[string]plug.Value{
		"zoom_level" = f64(2),
		"tone"       = "warm",
	}
	defer delete(opts)
	args := []plug.Value{"hello", opts}
	res, err := p.handler(&call, args, p.call_user)
	testing.expect_value(t, err.message, "")
	testing.expect_value(t, len(res), 2)
	testing.expect_value(t, res[0].(bool), true)
	testing.expect_value(t, res[1].(string), "hello")

	_, err2 := p.handler(&call, []plug.Value{"bad"}, p.call_user)
	testing.expect(t, err2.message == "bad key", "error return propagated")

	cp := find_binding_proc(mod, "count")
	cres, cerr := cp.handler(&call, nil, cp.call_user)
	testing.expect_value(t, cerr.message, "")
	testing.expect_value(t, cres[0].(i64), i64(42))

	mp := find_binding_proc(mod, "maybe")
	mres, _ := mp.handler(&call, []plug.Value{i64(7)}, mp.call_user)
	testing.expect_value(t, mres[0].(i64), i64(7))
	mres2, _ := mp.handler(&call, nil, mp.call_user)
	testing.expect_value(t, mres2[0].(i64), i64(-1))
}

@(test)
test_value_roundtrip_and_fill_from_value :: proc(t: ^testing.T) {
	Value_Opts :: struct {
		zoom:  f32 `bind:"name=zoom_level"`,
		color: ui.Packed_Color,
		skip:  rawptr `bind:"skip"`,
	}
	o: Value_Opts
	cache: Reflect_Cache
	reflect_cache_init(&cache)
	defer reflect_cache_destroy(&cache)
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	v := map[string]plug.Value{
		"zoom_level" = f64(3),
		"color"      = i64(0xAABBCCDD),
	}
	defer delete(v)
	fill_from_value(&cache, v, &ctx, &o)
	testing.expect_value(t, o.zoom, 3)
	testing.expect_value(t, u32(o.color), u32(0xAABBCCDD))

	out := to_value(o, context.temp_allocator, &ctx)
	m := out.(map[string]plug.Value)
	testing.expect_value(t, m["zoom_level"].(f64), f64(3))

	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	Slot :: struct { n: int }
	a := user_state(&ss, 1, 9, Slot)
	a.n = 5
	b := user_state(&ss, 1, 9, Slot)
	testing.expect(t, a == b && b.n == 5)
}

@(test)
test_bind_field_visibility_readonly_expose_and_proc_overrides :: proc(t: ^testing.T) {
	Fields_Opts :: struct {
		visible:  i32,
		_hidden:  i32,
		ro:       i32 `bind:"readonly"`,
		_exposed: i32 `bind:"expose"`,
	}
	cache: Reflect_Cache
	reflect_cache_init(&cache)
	defer reflect_cache_destroy(&cache)
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	o: Fields_Opts
	v := map[string]plug.Value{
		"visible"  = i64(1),
		"_hidden"  = i64(2),
		"ro"       = i64(3),
		"_exposed" = i64(4),
	}
	defer delete(v)
	fill_from_value(&cache, v, &ctx, &o)
	testing.expect_value(t, o.visible, i32(1))
	testing.expect_value(t, o._hidden, i32(0))
	testing.expect_value(t, o.ro, i32(0))
	testing.expect_value(t, o._exposed, i32(4))

	encoded, ok := to_value(o, context.temp_allocator, &ctx).(map[string]plug.Value)
	testing.expect(t, ok)
	_, hidden_present := encoded["_hidden"]
	testing.expect(t, !hidden_present, "_hidden excluded from output")
	_, exposed_present := encoded["_exposed"]
	testing.expect(t, exposed_present, "expose field included")
	_, ro_present := encoded["ro"]
	testing.expect(t, ro_present, "readonly field included in output")

	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)
	mod := register_module(&reg, "fieldtest")
	add_type(mod, "Fields_Opts", type_info_of(Fields_Opts), "Fields")
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	registry_emit_defs(&sb, &reg, .Luau)
	defs := strings.to_string(sb)
	testing.expect(t, !strings.contains(defs, "_hidden"), "_hidden omitted from defs")
	testing.expect(t, strings.contains(defs, "ro: (number)?,"), "readonly emitted in defs")
	testing.expect(t, strings.contains(defs, "_exposed: (number)?,"), "expose emitted in defs")

	// Typed registration overrides: doc/params/returns and skip.
	p := add_proc_typed_opts(mod, "add", "auto doc", reg_map_count, {
		doc = "override doc",
		params = {{name = "x", type_str = "number"}},
		returns = {{name = "sum", type_str = "number"}},
	})
	testing.expect(t, p != nil)
	testing.expect_value(t, p.spec.doc, "override doc")
	testing.expect_value(t, len(p.spec.params), 1)
	testing.expect_value(t, p.spec.params[0].type_str, "number")
	testing.expect_value(t, len(p.spec.returns), 1)
	testing.expect(t, add_proc_typed_opts(mod, "skipped", "", reg_map_count, {skip = true}) == nil)
	testing.expect(t, find_binding_proc(mod, "skipped") == nil)
	_ = reg_map_maybe
}

@(private = "file")
reg_user_probe :: proc(key: string, user: rawptr) -> string {
	if user == nil { return strings.concatenate({key, ":nil"}, context.temp_allocator) }
	return strings.concatenate({key, ":user"}, context.temp_allocator)
}

@(test)
test_typed_proc_hides_trailing_rawptr_param :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)
	mod := register_module(&reg, "probe")
	p := add_proc(mod, "check", "Checks hidden rawptr.", reg_user_probe)
	testing.expect(t, p != nil)
	testing.expect_value(t, len(p.spec.params), 1)
	testing.expect_value(t, p.spec.params[0].name, "key")
	testing.expect(t, strings.contains(p.spec.params[0].type_str, "string"))

	// Invoke through the VM-neutral handler; trailing rawptr receives nil.
	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	call := Call{
		state     = &ss,
		cache     = &reg.reflect,
		allocator = context.temp_allocator,
		registry  = &reg,
		module    = mod,
	}
	res, err := p.handler(&call, []plug.Value{"x"}, p.call_user)
	testing.expect_value(t, err.message, "")
	testing.expect_value(t, res[0].(string), "x:nil")
}

@(private = "file")
Inout_Pair :: struct {
	x: i32,
	y: i32,
}

@(private = "file")
inout_flip :: proc(val: ^bool) -> bool {
	if val == nil { return false }
	val^ = !val^
	return true
}

@(private = "file")
inout_bump_pair :: proc(p: ^Inout_Pair, dx: i32, opt_extra: ^i32 = nil) -> bool {
	if p == nil { return false }
	p.x += dx
	if opt_extra != nil { p.y += opt_extra^; opt_extra^ = 0 }
	return true
}

@(private = "file")
inout_upper_buf :: proc(buf: ^[dynamic]u8) -> bool {
	if buf == nil { return false }
	for &b in buf^ {
		if b >= 'a' && b <= 'z' { b -= 32 }
	}
	return true
}

@(test)
test_typed_proc_inout_pointers_and_buffer :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)
	mod := register_module(&reg, "io")
	p_flip := add_proc(mod, "flip", "Flips a bool in-out.", inout_flip)
	p_pair := add_proc(mod, "bump", "Bumps a struct in-out.", inout_bump_pair)
	p_buf := add_proc(mod, "upper", "Uppercases a byte buffer in-out.", inout_upper_buf)

	// Spec & typedefs expose inner types and prepend mutated params to returns.
	testing.expect_value(t, len(p_flip.spec.params), 1)
	testing.expect_value(t, p_flip.spec.params[0].type_str, "boolean")
	testing.expect_value(t, len(p_flip.spec.returns), 2)
	testing.expect_value(t, p_flip.spec.returns[0].type_str, "boolean")
	testing.expect_value(t, p_flip.spec.returns[1].type_str, "boolean")
	testing.expect_value(t, p_buf.spec.params[0].type_str, "string")
	testing.expect_value(t, p_buf.spec.returns[0].type_str, "string")

	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	call := Call{state = &ss, cache = &reg.reflect, allocator = context.temp_allocator, registry = &reg, module = mod}

	// ^bool in-out -> returns (flipped, true)
	r1, e1 := p_flip.handler(&call, []plug.Value{false}, p_flip.call_user)
	testing.expect_value(t, e1.message, "")
	testing.expect_value(t, len(r1), 2)
	testing.expect_value(t, r1[0].(bool), true)
	testing.expect_value(t, r1[1].(bool), true)

	// ^Struct in-out with omitted optional ^i32 -> only non-nil in-out returned
	pair_in := make(map[string]plug.Value, 2, context.temp_allocator)
	pair_in["x"] = i64(10)
	pair_in["y"] = i64(20)
	r2, e2 := p_pair.handler(&call, []plug.Value{pair_in, i64(5)}, p_pair.call_user)
	testing.expect_value(t, e2.message, "")
	testing.expect_value(t, len(r2), 2)
	out_pair := r2[0].(map[string]plug.Value)
	testing.expect_value(t, out_pair["x"].(i64), i64(15))
	testing.expect_value(t, out_pair["y"].(i64), i64(20))
	testing.expect_value(t, r2[1].(bool), true)

	// ^[dynamic]u8 in-out -> string in, mutated string out
	r3, e3 := p_buf.handler(&call, []plug.Value{"abC9"}, p_buf.call_user)
	testing.expect_value(t, e3.message, "")
	testing.expect_value(t, len(r3), 2)
	testing.expect_value(t, r3[0].(string), "ABC9")
	testing.expect_value(t, r3[1].(bool), true)
}

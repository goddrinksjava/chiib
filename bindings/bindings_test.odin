#+feature dynamic-literals

package bindings

import "core:c"
import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:testing"
import plug "chiib:plugin"
import ui "chiib:ui"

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
	Sample_Slider_Opts :: struct {
		min:  f32,
		max:  f32,
		step: f32,
	}
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)

	emit_struct_type(&sb, "SliderOpts", type_info_of(Sample_Slider_Opts), .Luau)
	testing.expect(t, strings.contains(strings.to_string(sb), "min: (number)?,"), "luau min field")

	strings.builder_reset(&sb)
	emit_struct_type(&sb, "SliderOpts", type_info_of(Sample_Slider_Opts), .TypeScript)
	testing.expect(t, strings.contains(strings.to_string(sb), "min?: number;"), "ts min field")

	strings.builder_reset(&sb)
	emit_struct_type(&sb, "Chiib_Slider_Opts", type_info_of(Sample_Slider_Opts), .C_Header)
	c_out := strings.to_string(sb)
	testing.expect(t, strings.contains(c_out, "typedef struct Chiib_Slider_Opts {"), "c header")
	testing.expect(t, strings.contains(c_out, "float min;"), "c float min field")
}

@(test)
test_state_store_and_cabi_roundtrip :: proc(t: ^testing.T) {
	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)

	Demo_State :: struct {
		count: int,
		label: string,
	}
	ds := user_state(&ss, 0x1234, 1, Demo_State)
	ds.count = 42
	ds.label = "hello"
	_ = scroll_state(&ss, 2)
	testing.expect_value(t, user_state(&ss, 0x1234, 1, Demo_State).count, 42)
	testing.expect_value(t, user_state(&ss, 0x1234, 1, Demo_State).label, "hello")

	// Direct C-ABI UI context & container declaration with zero marshalling.
	ctx := chiib_ui_context_create()
	defer chiib_ui_context_destroy(ctx)
	chiib_ui_begin_frame(ctx, 400, 300, 1, 0)
	chiib_ui_open_column(ctx, 1, 8)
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
reg_map_view_h :: proc(call: ^Call, args: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	key, _ := decode_value(string, call, len(args) > 0 ? args[0] : nil)
	if key == "bad" { return nil, Error{message = "bad key"} }
	opts, _ := decode_value(Reg_Opts, call, len(args) > 1 ? args[1] : nil)
	res := result_list(call, 2)
	res[0] = opts.zoom > 1
	res[1] = key
	return res, {}
}

@(private = "file")
reg_map_count_h :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	res := result_list(call, 1)
	res[0] = i64(42)
	return res, {}
}

@(test)
test_registry_proc_mount_and_defs :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)

	mod := register_module(&reg, "maps", "Third-party map bindings")
	testing.expect(t, mod != nil)
	add_enum(mod, "Reg_Tone", type_info_of(Reg_Tone), "Tone")
	add_type(mod, "Reg_Opts", type_info_of(Reg_Opts), "Opts")
	p := add_proc(mod, Proc_Spec{
		name    = "view",
		doc     = "Renders a map.",
		params  = {{name = "key", type_str = "string"}, {name = "opts", type_str = "Reg_Opts"}},
		returns = {{name = "ok", type_str = "boolean"}, {name = "key", type_str = "string"}},
	}, reg_map_view_h)
	testing.expect(t, p != nil)
	add_proc(mod, Proc_Spec{
		name    = "count",
		doc     = "Returns a count.",
		returns = {{name = "n", type_str = "number"}},
	}, reg_map_count_h)
	add_value(mod, "default_zoom", i64(2), "Default zoom")

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	registry_emit_defs(&sb, &reg, .Luau)
	defs := strings.to_string(sb)
	testing.expect(t, strings.contains(defs, `export type Reg_Tone = "cool" | "warm"`), "enum")
	testing.expect(t, strings.contains(defs, "zoom_level: (number)?,"), "renamed field")
	testing.expect(t, strings.contains(defs, "view: (key: string, opts: Reg_Opts) -> (boolean, string),"), "luau proc")

	strings.builder_reset(&sb)
	registry_emit_defs(&sb, &reg, .TypeScript)
	ts := strings.to_string(sb)
	testing.expect(t, strings.contains(ts, "export declare namespace maps {"), "ts namespace")
	testing.expect(t, strings.contains(ts, "function view(key: string, opts: Reg_Opts): [boolean, string];"), "ts proc")

	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	call := Call{state = &ss, cache = &reg.reflect, allocator = context.temp_allocator, registry = &reg, module = mod}
	opts := map[string]plug.Value{"zoom_level" = f64(2), "tone" = "warm"}
	defer delete(opts)
	res, err := p.handler(&call, []plug.Value{"hello", opts}, p.call_user)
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
	v := map[string]plug.Value{"zoom_level" = f64(3), "color" = i64(0xAABBCCDD)}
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
test_bind_field_visibility_readonly_expose_and_param_roles :: proc(t: ^testing.T) {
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
	v := map[string]plug.Value{"visible" = i64(1), "_hidden" = i64(2), "ro" = i64(3), "_exposed" = i64(4)}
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
	p := add_fast_proc(mod, Proc_Spec{
		name    = "pick",
		doc     = "Picks an item.",
		params  = {{name = "idx", type_str = "number", role = .Index}},
		returns = {{name = "idx", type_str = "number", role = .Index}},
	}, reg_map_count_h)
	testing.expect(t, p != nil && p.fast_io)
	testing.expect_value(t, p.spec.params[0].role, Param_Role.Index)
	testing.expect_value(t, p.spec.returns[0].role, Param_Role.Index)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	registry_emit_defs(&sb, &reg, .Luau)
	defs := strings.to_string(sb)
	testing.expect(t, !strings.contains(defs, "_hidden"), "_hidden omitted from defs")
	testing.expect(t, strings.contains(defs, "ro: (number)?,"), "readonly emitted in defs")
	testing.expect(t, strings.contains(defs, "_exposed: (number)?,"), "expose emitted in defs")
}

@(test)
test_decode_value_inout_pointers_and_buffer :: proc(t: ^testing.T) {
	Inout_Pair :: struct { x: i32, y: i32 }
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)
	ss: State_Store
	state_store_init(&ss)
	defer state_store_destroy(&ss)
	call := Call{state = &ss, cache = &reg.reflect, allocator = context.temp_allocator, registry = &reg}

	bp, bok := decode_value(^bool, &call, false)
	testing.expect(t, bok && bp != nil && !bp^)

	pair_in := map[string]plug.Value{"x" = i64(10), "y" = i64(20)}
	defer delete(pair_in)
	pp, pok := decode_value(^Inout_Pair, &call, pair_in)
	testing.expect(t, pok && pp != nil && pp.x == 10 && pp.y == 20)

	buf, bufok := decode_value(^[dynamic]u8, &call, "abC9")
	testing.expect(t, bufok && buf != nil && string(buf^[:]) == "abC9")
}

@(test)
test_api_json_ir_roundtrip_and_projection :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)
	mod := register_module(&reg, "demo", "Demo module")
	add_enum(mod, "Reg_Tone", type_info_of(Reg_Tone), "Color tone")
	add_type(mod, "Reg_Opts", type_info_of(Reg_Opts), "Map options")
	add_fast_proc(mod, Proc_Spec{
		name    = "select",
		doc     = "Selects an item.",
		params  = {{name = "idx", type_str = "number", role = .Index}},
		returns = {{name = "idx", type_str = "number", role = .Index}, {name = "changed", type_str = "boolean"}},
	}, reg_map_count_h)

	raw_json, ok := emit_registry_json(&reg, context.allocator)
	defer delete(raw_json)
	testing.expect(t, ok && len(raw_json) > 0)
	testing.expect(t, strings.contains(raw_json, `"schema_version": 1`))
	testing.expect(t, strings.contains(raw_json, `"role": "index"`))

	parsed: API_IR
	uerr := json.unmarshal(transmute([]u8)raw_json, &parsed, allocator = context.temp_allocator)
	testing.expect(t, uerr == nil && len(parsed.modules) == 1)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	emit_defs_from_api_ir(&sb, &parsed, .Luau)
	luau_out := strings.to_string(sb)
	testing.expect(t, strings.contains(luau_out, "declare demo: {"))
	testing.expect(t, strings.contains(luau_out, "select: (idx: number) -> (number, boolean),"))

	strings.builder_reset(&sb)
	emit_defs_from_api_ir(&sb, &parsed, .TypeScript)
	ts_out := strings.to_string(sb)
	testing.expect(t, strings.contains(ts_out, "export declare namespace demo {"))
	testing.expect(t, strings.contains(ts_out, "function select(idx: number): [number, boolean];"))
}

@(test)
test_reflect_cache_nested_rehash_pointer_stability :: proc(t: ^testing.T) {
	// 18 distinct nested struct types force `Reflect_Cache.descs` (initial cap 16)
	// to rehash mid-`fill_struct` while the outer struct's `Struct_Desc` is live.
	S01 :: struct { v: i32 }
	S02 :: struct { v: i32 }
	S03 :: struct { v: i32 }
	S04 :: struct { v: i32 }
	S05 :: struct { v: i32 }
	S06 :: struct { v: i32 }
	S07 :: struct { v: i32 }
	S08 :: struct { v: i32 }
	S09 :: struct { v: i32 }
	S10 :: struct { v: i32 }
	S11 :: struct { v: i32 }
	S12 :: struct { v: i32 }
	S13 :: struct { v: i32 }
	S14 :: struct { v: i32 }
	S15 :: struct { v: i32 }
	S16 :: struct { v: i32 }
	S17 :: struct { v: i32 }
	S18 :: struct { v: i32 }
	Outer :: struct {
		s01: S01, s02: S02, s03: S03, s04: S04, s05: S05, s06: S06,
		s07: S07, s08: S08, s09: S09, s10: S10, s11: S11, s12: S12,
		s13: S13, s14: S14, s15: S15, s16: S16, s17: S17, s18: S18,
	}

	cache: Reflect_Cache
	reflect_cache_init(&cache)
	defer reflect_cache_destroy(&cache)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	m := make(map[string]plug.Value, 18, context.temp_allocator)
	names := [18]string{
		"s01", "s02", "s03", "s04", "s05", "s06",
		"s07", "s08", "s09", "s10", "s11", "s12",
		"s13", "s14", "s15", "s16", "s17", "s18",
	}
	for name, i in names {
		sub := make(map[string]plug.Value, 1, context.temp_allocator)
		sub["v"] = i64(i + 1)
		m[name] = sub
	}

	out: Outer
	fill_from_value(&cache, m, &ctx, &out)
	testing.expect_value(t, out.s01.v, i32(1))
	testing.expect_value(t, out.s09.v, i32(9))
	testing.expect_value(t, out.s18.v, i32(18))
}

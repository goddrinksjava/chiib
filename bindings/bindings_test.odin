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
		params  = {{"key", "string"}, {"opts", "MapOpts?"}},
		returns = {{"clicked", "boolean"}},
	})

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)

	emit_module_defs(&sb, &spec, .Luau)
	luau_defs := strings.to_string(sb)
	testing.expect(t, strings.contains(luau_defs, `export type MapStyle = "standard" | "satellite" | "dark"`), "luau enum")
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

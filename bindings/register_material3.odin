package bindings

// Language-agnostic Material 3 extra bindings hosted inside `chiib:bindings`.
//
// Every procedure here speaks only `Host_IO` (zero `^Lua_State`, zero JS/C#
// specifics), so Luau, TypeScript/JS, C#, and C-ABI all share one
// implementation:
// - 15 widgets/scopes are auto-bound directly via `add_proc` / `add_scope_proc`
//   (using generic `in_out` pointers & `Param_Role`).
// - 18 widgets needing Lucide icon lookup, `index_base` adjustment, `State_Store`
//   text buffers, or `Host_Filter_Bridge` callbacks use `add_fast_proc` over
//   `call.io`.

import "core:strings"
import ic "chiib:icons"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"
import m3 "chiib:widgets/material3"

@(private = "file")
resolve_icon :: proc(name: string) -> (m3.Icon_Draw_Proc, rawptr) {
	if id, ok := ic.by_name(name); ok {
		return ic.draw_user, rawptr(uintptr(id))
	}
	return nil, nil
}

@(private = "file")
io_key :: proc(io: ^Host_IO, idx: int) -> u64 {
	v, ok := io.arg_i64(io.user, idx)
	if !ok { return 0 }
	return u64(v)
}

@(private = "file")
io_fill_struct :: proc(call: ^Call, idx: int, dst: ^$T) -> bool {
	io := call.io
	if io == nil || idx < 0 || idx >= io.argc { return false }
	reader, handle, ok := io.arg_table(io.user, idx)
	if !ok { return false }
	cache := call.cache
	if cache == nil && call.registry != nil { cache = &call.registry.reflect }
	fill_struct(cache, &reader, handle, call.ctx, dst)
	return true
}

@(private = "file")
h_m3_typography_scope :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	if io == nil || io.argc < 2 || !io.arg_is_fn(io.user, 1) {
		return nil, Error{message = "material3.typography_scope expects (overrides, body)"}
	}
	typo := m3.current_typography(call.ctx)
	if reader, handle, ok := io.arg_table(io.user, 0); ok {
		role_names := [m3.Type_Role]string{
			.Display_Large   = "display_large",
			.Display_Medium  = "display_medium",
			.Display_Small   = "display_small",
			.Headline_Large  = "headline_large",
			.Headline_Medium = "headline_medium",
			.Headline_Small  = "headline_small",
			.Title_Large     = "title_large",
			.Title_Medium    = "title_medium",
			.Title_Small     = "title_small",
			.Body_Large      = "body_large",
			.Body_Medium     = "body_medium",
			.Body_Small      = "body_small",
			.Label_Large     = "label_large",
			.Label_Medium    = "label_medium",
			.Label_Small     = "label_small",
		}
		Typo_Visit :: struct {
			reader: ^Table_Reader,
			cache:  ^Reflect_Cache,
			ctx:    ^ui.Context,
			typo:   ^m3.Typography,
			names:  ^[m3.Type_Role]string,
		}
		vc := Typo_Visit{reader = &reader, cache = call.cache, ctx = call.ctx, typo = &typo, names = &role_names}
		reader.iter_fields(reader.user, handle, &vc, proc(u: rawptr, k: string, vh: int, kind: Value_Kind) {
			if kind != .Table { return }
			v := cast(^Typo_Visit)u
			for rname, role in v.names^ {
				if rname == k {
					fill_struct(v.cache, v.reader, vh, v.ctx, &v.typo[role])
					return
				}
			}
		})
	}
	m3.typography_push(call.ctx, typo)
	ok, err := io.call_body(io.user, 1)
	m3.typography_pop(call.ctx)
	if !ok { return nil, Error{message = err} }
	return nil, {}
}

@(private = "file")
parse_m3_btn_var :: proc(s: string) -> m3.Button_Variant {
	switch s {
	case "tonal":    return .Tonal
	case "outlined": return .Outlined
	case "text":     return .Text
	case "elevated": return .Elevated
	case "danger":   return .Danger
	}
	return .Filled
}

@(private = "file")
h_m3_button_scope :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	variant := m3.Button_Variant.Filled
	opts: m3.Button_Opts
	body_idx := 1
	if s, ok := io.arg_string(io.user, 1); ok {
		variant = parse_m3_btn_var(s)
		body_idx = 2
	}
	if body_idx < io.argc && io.arg_kind(io.user, body_idx) == .Table {
		_ = io_fill_struct(call, body_idx, &opts)
		body_idx += 1
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, Error{message = "material3.button_scope expects (key, variant?, opts?, body)"}
	}
	_, clicked := m3.button_begin(call.ctx, k, variant, opts, loc = call.loc)
	ok, err := io.call_body(io.user, body_idx)
	m3.button_end(call.ctx)
	if !ok { return nil, Error{message = err} }
	io.push_bool(io.user, clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_card :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	variant := m3.Card_Variant.Elevated
	opts: m3.Card_Opts
	body_idx := 1
	if s, ok := io.arg_string(io.user, 1); ok {
		switch s {
		case "filled":   variant = .Filled
		case "outlined": variant = .Outlined
		}
		body_idx = 2
	}
	if body_idx < io.argc && io.arg_kind(io.user, body_idx) == .Table {
		_ = io_fill_struct(call, body_idx, &opts)
		body_idx += 1
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, Error{message = "material3.card expects (key, variant?, opts?, body)"}
	}
	_, clicked := m3.card_begin(call.ctx, k, variant, opts, loc = call.loc)
	ok, err := io.call_body(io.user, body_idx)
	m3.card_end(call.ctx)
	if !ok { return nil, Error{message = err} }
	io.push_bool(io.user, clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_top_bar_scope :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	title, _ := io.arg_string(io.user, 1)
	opts: m3.Top_Bar_Opts
	body_idx := 2
	if io.argc >= 3 && io.arg_kind(io.user, 2) == .Table {
		_ = io_fill_struct(call, 2, &opts)
		body_idx = 3
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, Error{message = "material3.top_bar_scope expects (key, title, opts?, body)"}
	}
	back := false
	ok := true
	err := ""
	if m3.top_bar_scope(call.ctx, k, title, opts, &back) {
		ok, err = io.call_body(io.user, body_idx)
	}
	if !ok { return nil, Error{message = err} }
	io.push_bool(io.user, back); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_text_field :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	val, _ := io.arg_string(io.user, 1)
	variant := m3.Text_Field_Variant.Outlined
	opts: m3.Text_Field_Opts
	opt_idx := 2
	if s, ok := io.arg_string(io.user, 2); ok {
		if s == "filled" { variant = .Filled }
		opt_idx = 3
	}
	bridge: Host_Filter_Bridge
	has_filter := false
	if opt_idx < io.argc && io.arg_kind(io.user, opt_idx) == .Table {
		_ = io_fill_struct(call, opt_idx, &opts)
		if io.arg_field_fn != nil {
			fh, exists, is_fn := io.arg_field_fn(io.user, opt_idx, "on_filter")
			if exists && !is_fn {
				return nil, Error{message = "material3.text_field opts.on_filter must be a function"}
			}
			if exists {
				bridge = Host_Filter_Bridge{io = io, fn_handle = fh}
				opts.on_filter = host_io_text_filter_trampoline
				opts.filter_user = &bridge
				has_filter = true
			}
		}
	}
	st := material3_search_bar_state(call.state, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
	}
	changed, submitted := m3.text_field(call.ctx, k, st, variant, opts, loc = call.loc)
	if has_filter && io.release_fn != nil { io.release_fn(io.user, bridge.fn_handle) }
	if len(bridge.err_msg) > 0 { return nil, Error{message = bridge.err_msg} }
	io.push_string(io.user, string(st.text[:])); io.ret_count += 1
	io.push_bool(io.user, changed);              io.ret_count += 1
	io.push_bool(io.user, submitted);            io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_progress_linear :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	val: f32 = -1
	if fv, ok := io.arg_f64(io.user, 1); ok { val = f32(fv) }
	m3.progress_linear(call.ctx, k, val, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_m3_progress_circular :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	val: f32 = -1
	sz: f32 = 40
	sw: f32 = 4
	if fv, ok := io.arg_f64(io.user, 1); ok { val = f32(fv) }
	if fv, ok := io.arg_f64(io.user, 2); ok { sz = f32(fv) }
	if fv, ok := io.arg_f64(io.user, 3); ok { sw = f32(fv) }
	m3.progress_circular(call.ctx, k, val, sz, sw, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_m3_icon_button :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	variant := m3.Icon_Button_Variant.Standard
	opts: m3.Icon_Button_Opts
	opt_idx := 1
	if s, ok := io.arg_string(io.user, 1); ok {
		switch s {
		case "filled":   variant = .Filled
		case "tonal":    variant = .Tonal
		case "outlined": variant = .Outlined
		}
		opt_idx = 2
	}
	if io_fill_struct(call, opt_idx, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.icon_button(call.ctx, k, variant, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_assist_chip :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	lbl, _ := io.arg_string(io.user, 1)
	opts: m3.Chip_Opts
	if io_fill_struct(call, 2, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.assist_chip(call.ctx, k, lbl, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_suggestion_chip :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	lbl, _ := io.arg_string(io.user, 1)
	opts: m3.Chip_Opts
	if io_fill_struct(call, 2, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.suggestion_chip(call.ctx, k, lbl, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_input_chip :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	lbl, _ := io.arg_string(io.user, 1)
	sel, _ := io.arg_bool(io.user, 2)
	dism := true
	if b, ok := io.arg_bool(io.user, 3); ok { dism = b }
	opts: m3.Chip_Opts
	if io_fill_struct(call, 4, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	clicked, dismissed := m3.input_chip(call.ctx, k, lbl, sel, dism, opts, loc = call.loc)
	io.push_bool(io.user, clicked);   io.ret_count += 1
	io.push_bool(io.user, dismissed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_tabs :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, Error{message = "material3.tabs expects items array"} }
	items := make([]m3.Tab_Item, n, ui.frame_allocator(call.ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 1, i); sok {
			items[i].label = strings.clone(s, ui.frame_allocator(call.ctx))
		} else if io.arg_array_fill(io.user, 1, i, call.cache, call.ctx, &items[i], type_info_of(m3.Tab_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	active, _ := host_io_arg_index(io, 2)
	variant := m3.Tab_Variant.Primary
	if s, ok := io.arg_string(io.user, 3); ok && s == "secondary" { variant = .Secondary }
	changed := m3.tabs(call.ctx, k, items, &active, variant, loc = call.loc)
	host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_nav_drawer :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, Error{message = "material3.nav_drawer expects items array"} }
	items := make([]m3.Nav_Drawer_Item, n, ui.frame_allocator(call.ctx))
	for i in 0 ..< n {
		if io.arg_array_fill(io.user, 1, i, call.cache, call.ctx, &items[i], type_info_of(m3.Nav_Drawer_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	active, _ := host_io_arg_index(io, 2)
	Drawer_Opts :: struct {
		open:     Maybe(bool),
		variant:  m3.Nav_Drawer_Variant,
		header:   string,
		width_dp: f32,
	}
	dopts: Drawer_Opts
	_ = io_fill_struct(call, 3, &dopts)
	open := dopts.open.? or_else true
	w_dp := dopts.width_dp > 0 ? dopts.width_dp : 300
	changed := m3.nav_drawer(call.ctx, k, items, &active, &open, dopts.variant, dopts.header, w_dp, loc = call.loc)
	host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	io.push_bool(io.user, open);    io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_menu :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	k := io_key(io, 0)
	anchor := io_key(io, 1)
	open, _ := io.arg_bool(io.user, 2)
	n, aok := io.arg_array_len(io.user, 3)
	if !aok { return nil, Error{message = "material3.menu expects items array"} }
	items := make([]m3.Menu_Item, n, ui.frame_allocator(call.ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 3, i); sok {
			items[i].label = strings.clone(s, ui.frame_allocator(call.ctx))
		} else if io.arg_array_fill(io.user, 3, i, call.cache, call.ctx, &items[i], type_info_of(m3.Menu_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	min_w: f32 = 160
	if fv, ok := io.arg_f64(io.user, 4); ok { min_w = f32(fv) }
	picked := m3.menu(call.ctx, k, anchor, &open, items, min_w, loc = call.loc)
	host_io_push_index(io, picked)
	io.push_bool(io.user, open); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_filter_digits :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_digits(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_filter_int :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_int(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_filter_decimal :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	max_dec: int = -1
	user: rawptr = nil
	if iv, ok := io.arg_i64(io.user, 2); ok {
		max_dec = int(iv)
		user = &max_dec
	}
	io.push_bool(io.user, wdg.text_filter_decimal(old, &buf, user)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_filter_uppercase :: proc(call: ^Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	_ = wdg.text_filter_uppercase(old, &buf, nil)
	io.push_string(io.user, string(buf[:])); io.ret_count += 1
	return nil, {}
}

// register_material3_extra registers all extended Material 3 widgets, scopes,
// and filters into `mod` using language-agnostic `add_proc`, `add_scope_proc`,
// and `Host_IO`-backed `add_fast_proc`.
register_material3_extra :: proc(mod: ^Module) {
	// Auto-bound via generic `in_out` pointers & `@(deferred_in)` scopes.
	add_proc(mod, "window_size_class", "Material 3 window width class.", m3.window_size_class)
	add_scope_proc(mod, "shapes_scope", "Material 3 shapes scope.", m3.shapes_scope, m3.shapes_scope_end)
	add_scope_proc(mod, "motion_scope", "Material 3 motion scope.", m3.motion_scope, m3.motion_scope_end)
	add_scope_proc(mod, "list_tile_scope", "Composable Material 3 list tile scope.", m3.list_tile_scope, m3.list_tile_scope_end)
	add_proc(mod, "toggle", "Material 3 switch.", m3.toggle)
	add_proc(mod, "checkbox", "Material 3 checkbox.", m3.checkbox)
	add_proc(mod, "checkbox_tristate", "Material 3 tri-state checkbox.", m3.checkbox_tristate)
	add_proc(mod, "radio", "Material 3 radio button.", m3.radio)
	add_proc(mod, "slider", "Material 3 slider.", m3.slider)
	add_proc(mod, "range_slider", "Material 3 two-thumb range slider.", m3.range_slider)
	add_proc(mod, "badge_dot", "Material 3 6dp notification dot badge.", m3.badge_dot)
	add_proc(mod, "badge_count", "Material 3 numeric count badge.", m3.badge_count)
	add_proc(mod, "tooltip", "Material 3 plain or rich tooltip.", m3.tooltip)
	add_proc(mod, "date_picker", "Material 3 calendar date picker.", m3.date_picker)
	add_proc(mod, "time_picker", "Material 3 time picker.", m3.time_picker)

	// Language-agnostic Host_IO handlers (shared across Luau, JS/TS, C#).
	add_fast_proc(mod, Proc_Spec{name = "typography_scope", doc = "Material 3 typography scope."}, h_m3_typography_scope)
	add_fast_proc(mod, Proc_Spec{name = "button_scope", doc = "Composable Material 3 button scope."}, h_m3_button_scope)
	add_fast_proc(mod, Proc_Spec{name = "card", doc = "Composable Material 3 card container."}, h_m3_card)
	add_fast_proc(mod, Proc_Spec{name = "top_bar_scope", doc = "Composable Material 3 top bar scope."}, h_m3_top_bar_scope)
	add_fast_proc(mod, Proc_Spec{name = "icon_button", doc = "Material 3 icon button."}, h_m3_icon_button)
	add_fast_proc(mod, Proc_Spec{name = "text_field", doc = "Material 3 text field with on_filter."}, h_m3_text_field)
	add_fast_proc(mod, Proc_Spec{name = "progress_linear", doc = "Material 3 linear progress indicator."}, h_m3_progress_linear)
	add_fast_proc(mod, Proc_Spec{name = "progress_circular", doc = "Material 3 circular progress indicator."}, h_m3_progress_circular)
	add_fast_proc(mod, Proc_Spec{name = "assist_chip", doc = "Material 3 assist chip."}, h_m3_assist_chip)
	add_fast_proc(mod, Proc_Spec{name = "suggestion_chip", doc = "Material 3 suggestion chip."}, h_m3_suggestion_chip)
	add_fast_proc(mod, Proc_Spec{name = "input_chip", doc = "Material 3 input chip."}, h_m3_input_chip)
	add_fast_proc(mod, Proc_Spec{name = "tabs", doc = "Material 3 tabs.", params = {{name = "key", type_str = "number"}, {name = "items", type_str = "any"}, {name = "active", type_str = "number", role = .Index}}}, h_m3_tabs)
	add_fast_proc(mod, Proc_Spec{name = "nav_drawer", doc = "Material 3 navigation drawer.", params = {{name = "key", type_str = "number"}, {name = "items", type_str = "any"}, {name = "active", type_str = "number", role = .Index}}}, h_m3_nav_drawer)
	add_fast_proc(mod, Proc_Spec{name = "menu", doc = "Material 3 dropdown menu.", returns = {{name = "picked", type_str = "number", role = .Index}, {name = "open", type_str = "boolean", role = .In_Out}}}, h_m3_menu)
	add_fast_proc(mod, Proc_Spec{name = "filter_digits", doc = "Built-in digits text filter."}, h_filter_digits)
	add_fast_proc(mod, Proc_Spec{name = "filter_int", doc = "Built-in integer text filter."}, h_filter_int)
	add_fast_proc(mod, Proc_Spec{name = "filter_decimal", doc = "Built-in decimal text filter."}, h_filter_decimal)
	add_fast_proc(mod, Proc_Spec{name = "filter_uppercase", doc = "Built-in uppercase text filter."}, h_filter_uppercase)
}

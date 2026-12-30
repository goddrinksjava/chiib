package bindings_material3

// Language-agnostic Material 3 bindings hosted inside `chiib:bindings`.
//
// Every procedure here speaks only `bind.Host_IO` (zero `^Lua_State`, zero JS/C#
// specifics), so Luau, TypeScript/JS, C#, and C-ABI all share one
// implementation:
// - 1:1 widgets and `@(deferred_in)` scopes are auto-bound via `bind.add_proc` /
//   `bind.add_scope_proc` (using generic `in_out` pointers & `Param_Role`).
// - Widgets needing Lucide icon lookup, `index_base` adjustment, `State_Store`
//   persistence, or `bind.Host_Filter_Bridge` callbacks use `bind.add_fast_proc` over
//   `call.io`.

import "core:strings"
import bind "chiib:bindings"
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
parse_m3_contrast :: proc(s: string) -> m3.Contrast {
	switch s {
	case "medium": return .Medium
	case "high":   return .High
	}
	return .Standard
}

@(private = "file")
parse_m3_variant :: proc(name: string) -> m3.Scheme_Variant {
	switch strings.to_lower(name, context.temp_allocator) {
	case "vibrant":     return .Vibrant
	case "expressive":  return .Expressive
	case "content":     return .Content
	case "neutral":     return .Neutral
	case "monochrome":  return .Monochrome
	case "fidelity":    return .Fidelity
	case "rainbow":     return .Rainbow
	case "fruit_salad": return .Fruit_Salad
	}
	return .Tonal_Spot
}

@(private = "file")
parse_m3_type_role :: proc(name: string) -> m3.Type_Role {
	switch strings.to_lower(name, context.temp_allocator) {
	case "display_large":   return .Display_Large
	case "display_medium":  return .Display_Medium
	case "display_small":   return .Display_Small
	case "headline_large":  return .Headline_Large
	case "headline_medium": return .Headline_Medium
	case "headline_small":  return .Headline_Small
	case "title_large":     return .Title_Large
	case "title_medium":    return .Title_Medium
	case "title_small":     return .Title_Small
	case "body_large":      return .Body_Large
	case "body_medium":     return .Body_Medium
	case "body_small":      return .Body_Small
	case "label_large":     return .Label_Large
	case "label_medium":    return .Label_Medium
	case "label_small":     return .Label_Small
	}
	return .Body_Large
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

// --- Themes & scopes -------------------------------------------------------

@(private = "file")
h_m3_default_scheme :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	Opts :: struct {
		dark:     bool,
		contrast: string,
	}
	opts: Opts
	_ = bind.host_io_fill_struct(call, 0, &opts)
	base := m3.default_theme()
	scheme := m3.scheme_for(&base.schemes, opts.dark, parse_m3_contrast(opts.contrast))
	io.push_value(io.user, bind.to_value(scheme, call.allocator, ctx)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_theme_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.argc < 2 || io.arg_kind(io.user, 0) != .Table || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "material3.theme_scope expects (scheme, body)"}
	}
	scheme: m3.Color_Scheme
	_ = bind.host_io_fill_struct(call, 0, &scheme)
	m3.scheme_push(ctx, scheme)
	ok, berr := io.call_body(io.user, 1)
	m3.scheme_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_m3_color_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.argc < 2 || io.arg_kind(io.user, 0) != .Table || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "material3.color_scope expects (overrides, body)"}
	}
	overrides: m3.Color_Overrides
	_ = bind.host_io_fill_struct(call, 0, &overrides)
	scheme := m3.current_scheme(ctx)
	m3.apply_color_overrides(&scheme, overrides)
	m3.scheme_push(ctx, scheme)
	ok, berr := io.call_body(io.user, 1)
	m3.scheme_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_m3_scheme_from_seed :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	seed_v, sok := io.arg_f64(io.user, 0)
	if !sok { return nil, bind.Error{message = "material3.scheme_from_seed expects (seed, opts?)"} }
	Opts :: struct {
		dark:     bool,
		contrast: string,
		variant:  string,
	}
	o: Opts
	_ = bind.host_io_fill_struct(call, 1, &o)
	sopts := m3.Scheme_Options{
		seed     = ui.Packed_Color(u32(seed_v)),
		dark     = o.dark,
		contrast = parse_m3_contrast(o.contrast),
		variant  = parse_m3_variant(o.variant),
	}
	scheme := m3.scheme_from_options(sopts)
	io.push_value(io.user, bind.to_value(scheme, call.allocator, ctx)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_seed_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.argc < 2 || io.arg_kind(io.user, 0) != .Table || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "material3.seed_scope expects (opts, body)"}
	}
	Opts :: struct {
		seed:     Maybe(ui.Packed_Color),
		dark:     bool,
		contrast: string,
		variant:  string,
	}
	o: Opts
	_ = bind.host_io_fill_struct(call, 0, &o)
	seed, has_seed := o.seed.?
	if !has_seed { return nil, bind.Error{message = "material3.seed_scope requires opts.seed"} }
	sopts := m3.Scheme_Options{
		seed     = seed,
		dark     = o.dark,
		contrast = parse_m3_contrast(o.contrast),
		variant  = parse_m3_variant(o.variant),
	}
	m3.scheme_push(ctx, m3.scheme_from_options_cached(sopts))
	ok, berr := io.call_body(io.user, 1)
	m3.scheme_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_m3_typography_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.argc < 2 || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "material3.typography_scope expects (overrides, body)"}
	}
	typo := m3.current_typography(ctx)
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
			reader: ^bind.Table_Reader,
			cache:  ^bind.Reflect_Cache,
			ctx:    ^ui.Context,
			typo:   ^m3.Typography,
			names:  ^[m3.Type_Role]string,
		}
		vc := Typo_Visit{reader = &reader, cache = call.cache, ctx = ctx, typo = &typo, names = &role_names}
		reader.iter_fields(reader.user, handle, &vc, proc(u: rawptr, k: string, vh: int, kind: bind.Value_Kind) {
			if kind != .Table { return }
			v := cast(^Typo_Visit)u
			for rname, role in v.names^ {
				if rname == k {
					bind.fill_struct(v.cache, v.reader, vh, v.ctx, &v.typo[role])
					return
				}
			}
		})
	}
	m3.typography_push(ctx, typo)
	ok, berr := io.call_body(io.user, 1)
	m3.typography_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

// --- Core Material 3 widgets -----------------------------------------------

@(private = "file")
h_m3_text :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	content, _ := io.arg_string(io.user, 0)
	role := m3.Type_Role.Body_Large
	if s, ok := io.arg_string(io.user, 1); ok { role = parse_m3_type_role(s) }
	opts: m3.Text_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	m3.text(ctx, content, role, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_m3_divider :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	vertical, _ := call.io.arg_bool(call.io.user, 0)
	m3.divider(ctx, vertical, {}, call.loc)
	return nil, {}
}

@(private = "file")
h_m3_badge :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	m3.badge(ctx, txt, {}, call.loc)
	return nil, {}
}

@(private = "file")
h_m3_button :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	variant := m3.Button_Variant.Filled
	if s, ok := io.arg_string(io.user, 2); ok { variant = parse_m3_btn_var(s) }
	opts: m3.Button_Opts
	_ = bind.host_io_fill_struct(call, 3, &opts)
	io.push_bool(io.user, m3.button(ctx, k, label, variant, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_button_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	variant := m3.Button_Variant.Filled
	opts: m3.Button_Opts
	body_idx := 1
	if s, ok := io.arg_string(io.user, 1); ok {
		variant = parse_m3_btn_var(s)
		body_idx = 2
	}
	if body_idx < io.argc && io.arg_kind(io.user, body_idx) == .Table {
		_ = bind.host_io_fill_struct(call, body_idx, &opts)
		body_idx += 1
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, bind.Error{message = "material3.button_scope expects (key, variant?, opts?, body)"}
	}
	_, clicked := m3.button_begin(ctx, k, variant, opts, loc = call.loc)
	ok, berr := io.call_body(io.user, body_idx)
	m3.button_end(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_card :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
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
		_ = bind.host_io_fill_struct(call, body_idx, &opts)
		body_idx += 1
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, bind.Error{message = "material3.card expects (key, variant?, opts?, body)"}
	}
	_, clicked := m3.card_begin(ctx, k, variant, opts, loc = call.loc)
	ok, berr := io.call_body(io.user, body_idx)
	m3.card_end(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_top_bar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	title, _ := io.arg_string(io.user, 1)
	opts: m3.Top_Bar_Opts
	act_clicked: i32 = -1
	opts.out_action = &act_clicked
	if io.argc >= 3 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &opts)
		if len(opts.back_text) > 0 {
			opts.back_icon, opts.back_user = resolve_icon(opts.back_text)
		}
		// Extract optional `actions = { { icon = "..." }, ... }`.
		val := io.arg_value(io.user, 2, call.allocator)
		if m, ok := val.(map[string]plug.Value); ok {
			if av, has := m["actions"]; has {
				if arr, aok := av.([]plug.Value); aok && len(arr) > 0 {
					acts := make([]m3.Top_Bar_Action, len(arr), ui.frame_allocator(ctx))
					for item, i in arr {
						im, iok := item.(map[string]plug.Value)
						if !iok {
							return nil, bind.Error{message = "material3.top_bar actions must be tables with an icon field"}
						}
						nm := ""
						if iv, ih := im["icon"]; ih {
							if s, sok := iv.(string); sok { nm = strings.clone(s, ui.frame_allocator(ctx)) }
						}
						fn, usr := resolve_icon(nm)
						acts[i] = {icon = nm, draw_icon = fn, icon_user = usr}
					}
					opts.actions = acts
				}
			}
		}
	}
	back := m3.top_bar(ctx, k, title, opts)
	io.push_bool(io.user, back); io.ret_count += 1
	bind.host_io_push_index(io, act_clicked)
	return nil, {}
}

@(private = "file")
h_m3_top_bar_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	title, _ := io.arg_string(io.user, 1)
	opts: m3.Top_Bar_Opts
	body_idx := 2
	if io.argc >= 3 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &opts)
		body_idx = 3
	}
	if body_idx >= io.argc || !io.arg_is_fn(io.user, body_idx) {
		return nil, bind.Error{message = "material3.top_bar_scope expects (key, title, opts?, body)"}
	}
	back := false
	ok := true
	berr := ""
	if m3.top_bar_scope(ctx, k, title, opts, &back) {
		ok, berr = io.call_body(io.user, body_idx)
	}
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, back); io.ret_count += 1
	return nil, {}
}

@(private = "file")
parse_nav_items_io :: proc(call: ^bind.Call, idx: int) -> ([]m3.Bottom_Nav_Item, bind.Error) {
	io := call.io
	n, aok := io.arg_array_len(io.user, idx)
	if !aok { return nil, {} }
	items := make([]m3.Bottom_Nav_Item, n, ui.frame_allocator(call.ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, idx, i, call.cache, call.ctx, &items[i], type_info_of(m3.Bottom_Nav_Item)) {
			return nil, bind.Error{message = "mobile navigation items must be tables"}
		}
		if len(items[i].icon) > 0 {
			items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon)
		}
	}
	return items, {}
}

@(private = "file")
h_m3_bottom_bar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	items, ierr := parse_nav_items_io(call, 1)
	if len(ierr.message) > 0 { return nil, ierr }
	active, _ := bind.host_io_arg_index(io, 2)
	changed := m3.bottom_bar(ctx, k, items, &active)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_nav_rail :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	items, ierr := parse_nav_items_io(call, 1)
	if len(ierr.message) > 0 { return nil, ierr }
	active, _ := bind.host_io_arg_index(io, 2)
	changed := m3.nav_rail(ctx, k, items, &active)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_fab :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	opts := m3.Fab_Opts{icon = "plus"}
	_ = bind.host_io_fill_struct(call, 1, &opts)
	if len(opts.icon) > 0 { opts.draw_icon, opts.icon_user = resolve_icon(opts.icon) }
	io.push_bool(io.user, m3.fab(ctx, k, opts)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_list_tile :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	if io.arg_kind(io.user, 1) != .Table {
		return nil, bind.Error{message = "material3.list_tile expects an opts table"}
	}
	opts: m3.List_Tile_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	io.push_bool(io.user, m3.list_tile(ctx, k, opts)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_search_bar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	placeholder, _ := io.arg_string(io.user, 1)
	val, _ := io.arg_string(io.user, 2)
	st := search_bar_state(call.state, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
	}
	s_fn, s_usr := resolve_icon("search")
	c_fn, c_usr := resolve_icon("x")
	changed, submitted := m3.search_bar(ctx, k, placeholder, st, s_fn, s_usr, c_fn, c_usr)
	io.push_string(io.user, string(st.text[:])); io.ret_count += 1
	io.push_bool(io.user, changed);              io.ret_count += 1
	io.push_bool(io.user, submitted);            io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_filter_chip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	lbl, _ := io.arg_string(io.user, 1)
	sel, _ := io.arg_bool(io.user, 2)
	io.push_bool(io.user, m3.filter_chip(ctx, k, lbl, sel)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_segmented :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "material3.segmented expects array of labels"} }
	labels := make([]string, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 1, i); sok {
			labels[i] = strings.clone(s, ui.frame_allocator(ctx))
		}
	}
	sel, _ := bind.host_io_arg_index(io, 2)
	changed := m3.segmented_buttons(ctx, k, labels, &sel)
	bind.host_io_push_index(io, sel)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_picker :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "material3.picker expects array of strings"} }
	opts := make([]string, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 1, i); sok {
			opts[i] = strings.clone(s, ui.frame_allocator(ctx))
		}
	}
	sel, _ := bind.host_io_arg_index(io, 2)
	rows := 5
	if rv, ok := io.arg_i64(io.user, 3); ok { rows = int(rv) }
	sc := bind.scroll_state(call.state, k)
	changed := m3.picker(ctx, k, opts, &sel, sc, rows)
	bind.host_io_push_index(io, sel)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_dialog :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	open, _ := io.arg_bool(io.user, 1)
	title, _ := io.arg_string(io.user, 2)
	width_dp: f32 = 320
	if fv, ok := io.arg_f64(io.user, 4); ok { width_dp = f32(fv) }
	ok := true
	berr := ""
	if m3.dialog_scope(ctx, k, &open, title, width_dp) {
		if io.argc >= 4 && io.arg_is_fn(io.user, 3) {
			ok, berr = io.call_body(io.user, 3)
		}
	}
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, open); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_bottom_sheet :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	want_open, _ := io.arg_bool(io.user, 1)
	st := bottom_sheet_state(call.state, k)
	st.open = want_open
	dismissed := false
	ok := true
	berr := ""
	if m3.bottom_sheet_scope(ctx, k, st, &dismissed) {
		if io.argc >= 3 && io.arg_is_fn(io.user, 2) {
			ok, berr = io.call_body(io.user, 2)
		}
	}
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, st.open);   io.ret_count += 1
	io.push_bool(io.user, dismissed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_action_sheet :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	open, _ := io.arg_bool(io.user, 1)
	title, _ := io.arg_string(io.user, 2)
	n, _ := io.arg_array_len(io.user, 3)
	items := make([]m3.Action_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 3, i, call.cache, ctx, &items[i], type_info_of(m3.Action_Item)) {
			return nil, bind.Error{message = "material3.action_sheet items must be tables"}
		}
	}
	chosen, picked := m3.action_sheet(ctx, k, &open, title, items)
	io.push_bool(io.user, open); io.ret_count += 1
	bind.host_io_push_index(io, chosen)
	io.push_bool(io.user, picked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_alert_dialog :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	open, _ := io.arg_bool(io.user, 1)
	title, _ := io.arg_string(io.user, 2)
	msg, _ := io.arg_string(io.user, 3)
	confirm := "OK"
	if s, ok := io.arg_string(io.user, 4); ok { confirm = s }
	cancel := "Cancel"
	if s, ok := io.arg_string(io.user, 5); ok { cancel = s }
	destructive, _ := io.arg_bool(io.user, 6)
	res := m3.alert_dialog(ctx, k, &open, title, msg, confirm, cancel, destructive)
	io.push_bool(io.user, open); io.ret_count += 1
	switch res {
	case .None:      io.push_string(io.user, "none")
	case .Confirmed: io.push_string(io.user, "confirmed")
	case .Cancelled: io.push_string(io.user, "cancelled")
	}
	io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_swipe_row :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	title, _ := io.arg_string(io.user, 1)
	action_lbl, _ := io.arg_string(io.user, 2)
	sub, _ := io.arg_string(io.user, 3)
	st := swipe_row_state(call.state, k)
	r_clk, a_clk := m3.swipe_row(ctx, k, title, action_lbl, st, sub)
	io.push_bool(io.user, r_clk); io.ret_count += 1
	io.push_bool(io.user, a_clk); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_pull_to_refresh :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	refreshing, _ := io.arg_bool(io.user, 1)
	st := pull_refresh_state(call.state, k)
	st.refreshing = refreshing
	sc := bind.scroll_state(call.state, k)
	trig := m3.pull_to_refresh(ctx, k, st, sc)
	ok := true
	berr := ""
	if io.argc >= 3 && io.arg_is_fn(io.user, 2) {
		if ui.scroll_scope(ctx, {key = k, width = ui.fill(), height = ui.grow(), thumbs = {.Y}}, sc) {
			ok, berr = io.call_body(io.user, 2)
		}
	}
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, trig); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_snackbar_show :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	msg, _ := io.arg_string(io.user, 0)
	act, _ := io.arg_string(io.user, 1)
	ttl: i64 = 3500
	if tv, ok := io.arg_i64(io.user, 2); ok { ttl = tv }
	m3.snackbar_show(snackbar_state(call.state), ctx.now_ms, msg, act, ttl, call.state.allocator)
	return nil, {}
}

@(private = "file")
h_m3_snackbar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k: u64
	if io.argc >= 1 && io.arg_kind(io.user, 0) != .Nil {
		kerr: bind.Error
		k, kerr = bind.host_io_require_key(io, 0)
		if len(kerr.message) > 0 { return nil, kerr }
	} else {
		k = ui.key(ctx, "snackbar")
	}
	off: f32 = 16
	if fv, ok := io.arg_f64(io.user, 1); ok { off = f32(fv) }
	io.push_bool(io.user, m3.snackbar(ctx, k, snackbar_state(call.state), off)); io.ret_count += 1
	return nil, {}
}

// --- Extended Material 3 widgets & filters ---------------------------------

@(private = "file")
h_m3_text_field :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val, _ := io.arg_string(io.user, 1)
	variant := m3.Text_Field_Variant.Outlined
	opts: m3.Text_Field_Opts
	opt_idx := 2
	if s, ok := io.arg_string(io.user, 2); ok {
		if s == "filled" { variant = .Filled }
		opt_idx = 3
	}
	bridge: bind.Host_Filter_Bridge
	has_filter := false
	if opt_idx < io.argc && io.arg_kind(io.user, opt_idx) == .Table {
		_ = bind.host_io_fill_struct(call, opt_idx, &opts)
		if io.arg_field_fn != nil {
			fh, exists, is_fn := io.arg_field_fn(io.user, opt_idx, "on_filter")
			if exists && !is_fn {
				return nil, bind.Error{message = "material3.text_field opts.on_filter must be a function"}
			}
			if exists {
				bridge = bind.Host_Filter_Bridge{io = io, fn_handle = fh}
				opts.on_filter = bind.host_io_text_filter_trampoline
				opts.filter_user = &bridge
				has_filter = true
			}
		}
	}
	st := search_bar_state(call.state, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
	}
	changed, submitted := m3.text_field(ctx, k, st, variant, opts, loc = call.loc)
	if has_filter && io.release_fn != nil { io.release_fn(io.user, bridge.fn_handle) }
	if len(bridge.err_msg) > 0 { return nil, bind.Error{message = bridge.err_msg} }
	io.push_string(io.user, string(st.text[:])); io.ret_count += 1
	io.push_bool(io.user, changed);              io.ret_count += 1
	io.push_bool(io.user, submitted);            io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_progress_linear :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val: f32 = -1
	if fv, ok := io.arg_f64(io.user, 1); ok { val = f32(fv) }
	m3.progress_linear(ctx, k, val, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_m3_progress_circular :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val: f32 = -1
	sz: f32 = 40
	sw: f32 = 4
	if fv, ok := io.arg_f64(io.user, 1); ok { val = f32(fv) }
	if fv, ok := io.arg_f64(io.user, 2); ok { sz = f32(fv) }
	if fv, ok := io.arg_f64(io.user, 3); ok { sw = f32(fv) }
	m3.progress_circular(ctx, k, val, sz, sw, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_m3_icon_button :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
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
	if bind.host_io_fill_struct(call, opt_idx, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.icon_button(ctx, k, variant, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_assist_chip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	lbl, _ := io.arg_string(io.user, 1)
	opts: m3.Chip_Opts
	if bind.host_io_fill_struct(call, 2, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.assist_chip(ctx, k, lbl, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_suggestion_chip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	lbl, _ := io.arg_string(io.user, 1)
	opts: m3.Chip_Opts
	if bind.host_io_fill_struct(call, 2, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	io.push_bool(io.user, m3.suggestion_chip(ctx, k, lbl, opts, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_input_chip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	lbl, _ := io.arg_string(io.user, 1)
	sel, _ := io.arg_bool(io.user, 2)
	dism := true
	if b, ok := io.arg_bool(io.user, 3); ok { dism = b }
	opts: m3.Chip_Opts
	if bind.host_io_fill_struct(call, 4, &opts) && len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_icon(opts.icon)
	}
	clicked, dismissed := m3.input_chip(ctx, k, lbl, sel, dism, opts, loc = call.loc)
	io.push_bool(io.user, clicked);   io.ret_count += 1
	io.push_bool(io.user, dismissed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_tabs :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "material3.tabs expects items array"} }
	items := make([]m3.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 1, i); sok {
			items[i].label = strings.clone(s, ui.frame_allocator(ctx))
		} else if io.arg_array_fill(io.user, 1, i, call.cache, ctx, &items[i], type_info_of(m3.Tab_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	active, _ := bind.host_io_arg_index(io, 2)
	variant := m3.Tab_Variant.Primary
	if s, ok := io.arg_string(io.user, 3); ok && s == "secondary" { variant = .Secondary }
	changed := m3.tabs(ctx, k, items, &active, variant, loc = call.loc)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_nav_drawer :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "material3.nav_drawer expects items array"} }
	items := make([]m3.Nav_Drawer_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if io.arg_array_fill(io.user, 1, i, call.cache, ctx, &items[i], type_info_of(m3.Nav_Drawer_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	active, _ := bind.host_io_arg_index(io, 2)
	Drawer_Opts :: struct {
		open:     Maybe(bool),
		variant:  m3.Nav_Drawer_Variant,
		header:   string,
		width_dp: f32,
	}
	dopts: Drawer_Opts
	_ = bind.host_io_fill_struct(call, 3, &dopts)
	open := dopts.open.? or_else true
	w_dp := dopts.width_dp > 0 ? dopts.width_dp : 300
	changed := m3.nav_drawer(ctx, k, items, &active, &open, dopts.variant, dopts.header, w_dp, loc = call.loc)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	io.push_bool(io.user, open);    io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_m3_menu :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	anchor, aerr := bind.host_io_require_key(io, 1)
	if len(aerr.message) > 0 { return nil, aerr }
	open, _ := io.arg_bool(io.user, 2)
	n, aok := io.arg_array_len(io.user, 3)
	if !aok { return nil, bind.Error{message = "material3.menu expects items array"} }
	items := make([]m3.Menu_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, 3, i); sok {
			items[i].label = strings.clone(s, ui.frame_allocator(ctx))
		} else if io.arg_array_fill(io.user, 3, i, call.cache, ctx, &items[i], type_info_of(m3.Menu_Item)) {
			if len(items[i].icon) > 0 { items[i].draw_icon, items[i].icon_user = resolve_icon(items[i].icon) }
		}
	}
	min_w: f32 = 160
	if fv, ok := io.arg_f64(io.user, 4); ok { min_w = f32(fv) }
	picked := m3.menu(ctx, k, anchor, &open, items, min_w, loc = call.loc)
	bind.host_io_push_index(io, picked)
	io.push_bool(io.user, open); io.ret_count += 1
	return nil, {}
}

@(private)
h_filter_digits :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_digits(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

@(private)
h_filter_int :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_int(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

@(private)
h_filter_decimal :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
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

@(private)
h_filter_uppercase :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	_ = wdg.text_filter_uppercase(old, &buf, nil)
	io.push_string(io.user, string(buf[:])); io.ret_count += 1
	return nil, {}
}

// register registers the complete Material 3 widget, theme, scope, and filter
// API into `mod` using language-agnostic `Host_IO` handlers.
register :: proc(mod: ^bind.Module) {
	register_generated(mod)

	// Language-agnostic bind.Host_IO handlers (shared across Luau, JS/TS, C#).
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "default_scheme", doc = "Default Material 3 Color_Scheme.", params = {{name = "opts", type_str = "SchemeOptions?"}}, returns = {{name = "r0", type_str = "ColorScheme"}}}, h_m3_default_scheme)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_scope", doc = "Push a Material 3 Color_Scheme for body.", params = {{name = "scheme", type_str = "ColorScheme"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_m3_theme_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "color_scope", doc = "Override active Material 3 colors for body.", params = {{name = "overrides", type_str = "ColorOverrides"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_m3_color_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "scheme_from_seed", doc = "Generate a Material 3 Color_Scheme from a seed color.", params = {{name = "seed", type_str = "PackedColor"}, {name = "opts", type_str = "SchemeOptions?"}}, returns = {{name = "r0", type_str = "ColorScheme"}}}, h_m3_scheme_from_seed)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "seed_scope", doc = "Push a seed-generated Material 3 Color_Scheme for body.", params = {{name = "opts", type_str = "SeedSchemeOptions"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_m3_seed_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "typography_scope", doc = "Material 3 typography scope.", params = {{name = "overrides", type_str = "{ [string]: { [string]: any } }"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_m3_typography_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text", doc = "Material 3 typographic text.", params = {{name = "content", type_str = "string"}, {name = "role", type_str = "Material3TypeRole?"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_m3_text)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "divider", doc = "Material 3 divider.", params = {{name = "vertical", type_str = "boolean?"}}}, h_m3_divider)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "badge", doc = "Material 3 badge.", params = {{name = "label", type_str = "string"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_m3_badge)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "button", doc = "Material 3 button.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "variant", type_str = "Material3ButtonVariant?"}, {name = "opts", type_str = "{ height: number?, disabled: boolean? }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_button)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "button_scope", doc = "Composable Material 3 button scope.", params = {{name = "key", type_str = "Key"}, {name = "variant", type_str = "Material3ButtonVariant?"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_button_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "card", doc = "Composable Material 3 card container.", params = {{name = "key", type_str = "Key"}, {name = "variant", type_str = "(\"elevated\" | \"filled\" | \"outlined\")?"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_card)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "top_bar", doc = "Material 3 top app bar.", params = {{name = "key", type_str = "Key"}, {name = "title", type_str = "string"}, {name = "opts", type_str = "{ subtitle: string?, show_back: boolean?, back_text: string?, actions: { TopBarAction }?, bg: PackedColor? }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "number"}}}, h_m3_top_bar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "top_bar_scope", doc = "Composable Material 3 top bar scope.", params = {{name = "key", type_str = "Key"}, {name = "title", type_str = "string"}, {name = "opts", type_str = "{ subtitle: string?, show_back: boolean?, back_text: string?, bg: PackedColor? }?"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_top_bar_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "bottom_bar", doc = "Material 3 bottom navigation bar.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ BottomNavItem }"}, {name = "active", type_str = "number", role = .Index}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_bottom_bar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "nav_rail", doc = "Material 3 navigation rail.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ BottomNavItem }"}, {name = "active", type_str = "number", role = .Index}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_nav_rail)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "fab", doc = "Material 3 floating action button.", params = {{name = "key", type_str = "Key"}, {name = "opts", type_str = "{ icon: string?, label: string?, bg: PackedColor?, fg: PackedColor? }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_fab)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "list_tile", doc = "Material 3 list tile.", params = {{name = "key", type_str = "Key"}, {name = "opts", type_str = "{ title: string, subtitle: string?, leading_badge: string?, trailing_text: string?, selected: boolean?, show_divider: boolean? }"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_list_tile)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "search_bar", doc = "Material 3 search bar.", params = {{name = "key", type_str = "Key"}, {name = "placeholder", type_str = "string"}, {name = "value", type_str = "string?"}}, returns = {{name = "r0", type_str = "string"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "boolean"}}}, h_m3_search_bar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_chip", doc = "Material 3 filter chip.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "selected", type_str = "boolean"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_filter_chip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "segmented", doc = "Material 3 segmented buttons.", params = {{name = "key", type_str = "Key"}, {name = "labels", type_str = "{ string }"}, {name = "selected", type_str = "number", role = .Index}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_segmented)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "picker", doc = "Material 3 wheel picker.", params = {{name = "key", type_str = "Key"}, {name = "options", type_str = "{ string }"}, {name = "selected", type_str = "number", role = .Index}, {name = "visible_rows", type_str = "number?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_picker)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "dialog", doc = "Material 3 dialog scope.", params = {{name = "key", type_str = "Key"}, {name = "open", type_str = "boolean"}, {name = "title", type_str = "string"}, {name = "body", type_str = "() -> (), width_dp: number?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_dialog)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "bottom_sheet", doc = "Material 3 bottom sheet scope.", params = {{name = "key", type_str = "Key"}, {name = "open", type_str = "boolean"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_m3_bottom_sheet)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "action_sheet", doc = "Material 3 action sheet.", params = {{name = "key", type_str = "Key"}, {name = "open", type_str = "boolean"}, {name = "title", type_str = "string"}, {name = "items", type_str = "{ MobileActionItem }"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "number"}, {name = "r2", type_str = "boolean"}}}, h_m3_action_sheet)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "alert_dialog", doc = "Material 3 alert dialog.", params = {{name = "key", type_str = "Key"}, {name = "open", type_str = "boolean"}, {name = "title", type_str = "string"}, {name = "message", type_str = "string"}, {name = "confirm", type_str = "string?"}, {name = "cancel", type_str = "string?"}, {name = "destructive", type_str = "boolean?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "\"none\" | \"confirmed\" | \"cancelled\""}}}, h_m3_alert_dialog)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "swipe_row", doc = "Material 3 swipe-to-reveal row.", params = {{name = "key", type_str = "Key"}, {name = "title", type_str = "string"}, {name = "action_label", type_str = "string"}, {name = "subtitle", type_str = "string?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_m3_swipe_row)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "pull_to_refresh", doc = "Material 3 pull-to-refresh container.", params = {{name = "key", type_str = "Key"}, {name = "refreshing", type_str = "boolean"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_pull_to_refresh)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "snackbar_show", doc = "Queue a Material 3 snackbar message.", params = {{name = "message", type_str = "string"}, {name = "action_label", type_str = "string?"}, {name = "ttl_ms", type_str = "number?"}}}, h_m3_snackbar_show)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "snackbar", doc = "Render active Material 3 snackbar.", params = {{name = "key", type_str = "Key?"}, {name = "bottom_offset_dp", type_str = "number?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_snackbar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "icon_button", doc = "Material 3 icon button.", params = {{name = "key", type_str = "Key"}, {name = "variant", type_str = "(\"standard\" | \"filled\" | \"tonal\" | \"outlined\")?"}, {name = "opts", type_str = "{ icon: string?, label: string?, selected: boolean?, toggleable: boolean?, disabled: boolean?, size_dp: number? }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_icon_button)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_field", doc = "Material 3 text field with on_filter.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "string"}, {name = "variant", type_str = "(\"outlined\" | \"filled\")?"}, {name = "opts", type_str = "{ label: string?, placeholder: string?, supporting_text: string?, error_text: string?, prefix: string?, suffix: string?, obscure: boolean?, max_length: number?, on_filter: TextFilterFn?, disabled: boolean?, read_only: boolean? }?"}}, returns = {{name = "r0", type_str = "string"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "boolean"}}}, h_m3_text_field)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "progress_linear", doc = "Material 3 linear progress indicator.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "number?"}}}, h_m3_progress_linear)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "progress_circular", doc = "Material 3 circular progress indicator.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "number?"}, {name = "size_dp", type_str = "number?"}, {name = "stroke_dp", type_str = "number?"}}}, h_m3_progress_circular)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "assist_chip", doc = "Material 3 assist chip.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "opts", type_str = "{ icon: string?, elevated: boolean?, disabled: boolean? }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_assist_chip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "suggestion_chip", doc = "Material 3 suggestion chip.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "opts", type_str = "{ icon: string?, elevated: boolean?, disabled: boolean? }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_m3_suggestion_chip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "input_chip", doc = "Material 3 input chip.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "selected", type_str = "boolean?"}, {name = "dismissible", type_str = "boolean?"}, {name = "opts", type_str = "{ icon: string?, disabled: boolean? }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_m3_input_chip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tabs", doc = "Material 3 tabs.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ string | { label: string, icon: string? } }"}, {name = "active", type_str = "number", role = .Index}, {name = "variant", type_str = "(\"primary\" | \"secondary\")?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_tabs)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "nav_drawer", doc = "Material 3 navigation drawer.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ { label: string, icon: string?, badge: string? } }"}, {name = "active", type_str = "number", role = .Index}, {name = "opts", type_str = "{ open: boolean?, variant: (\"standard\" | \"modal\")?, header: string?, width_dp: number? }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "boolean"}}}, h_m3_nav_drawer)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "menu", doc = "Material 3 dropdown menu.", params = {{name = "key", type_str = "Key"}, {name = "anchor", type_str = "Key"}, {name = "open", type_str = "boolean", role = .In_Out}, {name = "items", type_str = "{ string | { label: string, icon: string?, trailing: string?, disabled: boolean?, divider_after: boolean? } }"}, {name = "min_width_dp", type_str = "number?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_m3_menu)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_digits", doc = "Built-in digits text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_filter_digits)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_int", doc = "Built-in integer text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_filter_int)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_decimal", doc = "Built-in decimal text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}, {name = "max_decimals", type_str = "number?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_filter_decimal)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_uppercase", doc = "Built-in uppercase text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "string"}}}, h_filter_uppercase)
}

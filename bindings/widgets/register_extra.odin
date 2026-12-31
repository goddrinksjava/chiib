package bindings_widgets

// Additional language-agnostic standard widget (`wdg.*`) bindings:
// chrome bars, tooltip/menu, tabs/tree/table, multi-select, split panes,
// charts, and banners.

import "core:strings"
import bind "chiib:bindings"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
parse_tone_io :: proc(io: ^bind.Host_IO, idx: int) -> wdg.Toast_Tone {
	if s, ok := io.arg_string(io.user, idx); ok {
		switch s {
		case "ok":    return .Ok
		case "warn":  return .Warn
		case "error": return .Error
		}
	}
	return .Info
}

@(private = "file")
parse_menu_side :: proc(s: string) -> wdg.Menu_Side {
	return strings.equal_fold(s, "above") ? .Above : .Below
}

@(private = "file")
parse_menu_align :: proc(s: string) -> wdg.Menu_Align {
	return strings.equal_fold(s, "end") ? .End : .Start
}

// --- bars / banners / text shortcuts / sash -------------------------------

@(private = "file")
h_wdg_status_bar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	style: wdg.Bar_Style
	k, body_idx, serr := parse_scope_key_style_body_io(call, &style)
	if len(serr.message) > 0 { return nil, serr }
	wdg.status_bar_begin(ctx, k, style)
	ok, berr := call.io.call_body(call.io.user, body_idx)
	wdg.status_bar_end(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_wdg_bottom_nav :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	items := make([]wdg.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &items[i], type_info_of(wdg.Tab_Item)) {
			return nil, bind.Error{message = "items must be tables"}
		}
	}
	active, _ := bind.host_io_arg_index(io, 2)
	safe_bottom: ui.Px = 0
	if fv, ok := io.arg_f64(io.user, 3); ok { safe_bottom = ui.dp(ctx, f32(fv)) }
	style: wdg.Bar_Style
	_ = bind.host_io_fill_struct(call, 4, &style)
	changed := wdg.bottom_nav(ctx, k, items, &active, safe_bottom, style)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_breadcrumb :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	crumbs := make([]string, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if s, ok := io.arg_array_str(io.user, 1, i); ok {
			crumbs[i] = strings.clone(s, ui.frame_allocator(ctx))
		}
	}
	style: wdg.Bar_Style
	_ = bind.host_io_fill_struct(call, 2, &style)
	clicked := wdg.breadcrumb(ctx, k, crumbs, style)
	bind.host_io_push_index(io, clicked)
	return nil, {}
}

@(private = "file")
h_wdg_banner :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	txt, _ := io.arg_string(io.user, 1)
	tone := parse_tone_io(io, 2)
	dismissible, _ := io.arg_bool(io.user, 3)
	style: wdg.Toast_Style
	_ = bind.host_io_fill_struct(call, 4, &style)
	io.push_bool(io.user, wdg.banner(ctx, k, txt, tone, dismissible, style)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_toast_dismiss :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	id, _ := call.io.arg_f64(call.io.user, 0)
	wdg.toast_dismiss(toast_queue(call.state), u64(id))
	return nil, {}
}

@(private = "file")
h_wdg_settings_row_label :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	title, _ := io.arg_string(io.user, 0)
	sub, _ := io.arg_string(io.user, 1)
	wdg.settings_row_label(ctx, title, sub, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_text_title :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	wdg.text_title(ctx, txt, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_text_body :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	wdg.text_body(ctx, txt, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_text_small :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	wdg.text_small(ctx, txt, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_text_caption :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	wdg.text_caption(ctx, txt, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_text_field :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	txt, _ := call.io.arg_string(call.io.user, 0)
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	wdg.text_field(ctx, txt, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_sash :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	opts := wdg.sash_style_default(ctx)
	opts.key = k
	if bind.host_io_fill_struct(call, 1, &opts) { opts.key = k }
	st := sash_state(call.state, k)
	res := wdg.sash(ctx, opts, st, loc = call.loc)
	off := f32(res.offset)
	if ctx.scale > 0 { off /= ctx.scale }
	io.push_bool(io.user, res.changed);  io.ret_count += 1
	io.push_f64(io.user, f64(off));      io.ret_count += 1
	io.push_bool(io.user, res.started);  io.ret_count += 1
	io.push_bool(io.user, res.ended);    io.ret_count += 1
	io.push_bool(io.user, res.hovering); io.ret_count += 1
	return nil, {}
}

// --- tooltip / menu -------------------------------------------------------

@(private = "file")
h_wdg_tooltip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	anchor, aerr := bind.host_io_require_key(io, 1)
	if len(aerr.message) > 0 { return nil, aerr }
	txt, _ := io.arg_string(io.user, 2)
	style: wdg.Tooltip_Style
	Place :: struct { side: string, align: string }
	place: Place
	_ = bind.host_io_fill_struct(call, 3, &style)
	_ = bind.host_io_fill_struct(call, 3, &place)
	st := tooltip_state(call.state, k)
	has_tip := ui.hovered(ctx, anchor)
	tip := wdg.Tip{at = wdg.Menu_At{anchor = anchor, side = parse_menu_side(place.side), align = parse_menu_align(place.align)}, text = txt}
	wdg.tooltip(ctx, k, st, tip, has_tip, style, loc = call.loc)
	io.push_bool(io.user, wdg.tooltip_visible(st)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_menu :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	anchor, aerr := bind.host_io_require_key(io, 1)
	if len(aerr.message) > 0 { return nil, aerr }
	n, _ := io.arg_array_len(io.user, 2)
	items := make([]wdg.Menu_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		items[i].enabled = true
		if !io.arg_array_fill(io.user, 2, i, call.cache, ctx, &items[i], type_info_of(wdg.Menu_Item)) {
			return nil, bind.Error{message = "wdg.menu items must be tables"}
		}
		if items[i].label != "" {
			items[i].label = strings.clone(items[i].label, ui.frame_allocator(ctx))
		}
	}
	style: wdg.Menu_Style
	Place :: struct { side: string, align: string }
	place: Place
	_ = bind.host_io_fill_struct(call, 4, &style)
	_ = bind.host_io_fill_struct(call, 4, &place)
	anim := menu_state(call.state, k)
	out := wdg.menu(ctx, k, wdg.Menu_At{anchor = anchor, side = parse_menu_side(place.side), align = parse_menu_align(place.align)}, items, style, anim, loc = call.loc)
	switch out.kind {
	case .Open:
		io.push_string(io.user, "open"); io.ret_count += 1
		bind.host_io_push_index(io, -1)
	case .Chosen:
		io.push_string(io.user, "chosen"); io.ret_count += 1
		bind.host_io_push_index(io, out.index)
		anim^ = {}
	case .Dismissed:
		io.push_string(io.user, "dismissed"); io.ret_count += 1
		bind.host_io_push_index(io, -1)
		anim^ = {}
	}
	return nil, {}
}

// --- multi_select / split / tree / table ----------------------------------

@(private = "file")
h_wdg_multi_select :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	options := make([]wdg.Multi_Select_Option, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &options[i], type_info_of(wdg.Multi_Select_Option)) {
			return nil, bind.Error{message = "wdg.multi_select options must be tables"}
		}
	}
	selected := make([dynamic]string, 0, 4, call.allocator)
	if ns, ok := io.arg_array_len(io.user, 2); ok {
		for i in 0 ..< ns {
			if s, sok := io.arg_array_str(io.user, 2, i); sok { append(&selected, s) }
		}
	}
	opts: wdg.Multi_Select_Opts
	_ = bind.host_io_fill_struct(call, 3, &opts)
	st := multi_select_state(call.state, k)
	changed := wdg.multi_select(ctx, k, st, options, &selected, opts, loc = call.loc)
	out_arr := make([]plug.Value, len(selected), call.allocator)
	for s, i in selected { out_arr[i] = s }
	io.push_value(io.user, out_arr); io.ret_count += 1
	io.push_bool(io.user, changed);  io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_split_pane :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	axis := wdg.Split_Axis.Horizontal
	if s, ok := io.arg_string(io.user, 1); ok && s == "vertical" { axis = .Vertical }
	if io.argc < 4 || io.arg_kind(io.user, 2) != .Table || !io.arg_is_fn(io.user, 3) {
		return nil, bind.Error{message = "wdg.split_pane expects (key, axis, opts, primary, secondary?)"}
	}
	style: wdg.Split_Style
	Split_Extra :: struct {
		min_a: ui.Px,
		min_b: ui.Px,
		open:  Maybe(bool),
		ratio: f32,
	}
	ex: Split_Extra
	_ = bind.host_io_fill_struct(call, 2, &style)
	_ = bind.host_io_fill_struct(call, 2, &ex)
	open := ex.open.? or_else true
	st := split_state(call.state, k)
	st.open = open
	if ex.ratio > 0 && st.ratio <= 0 { st.ratio = ex.ratio }
	wdg.split_begin(ctx, k, axis, st, ex.min_a, ex.min_b, style, loc = call.loc)
	ok, berr := io.call_body(io.user, 3)
	if !ok {
		wdg.split_end(ctx, nil)
		return nil, bind.Error{message = berr}
	}
	show_second := wdg.split_second(ctx, k, st, style)
	err2 := ""
	if show_second && io.argc >= 5 && io.arg_is_fn(io.user, 4) {
		ok2, msg2 := io.call_body(io.user, 4)
		if !ok2 { err2 = msg2 }
	}
	wdg.split_end(ctx, st)
	if len(err2) > 0 { return nil, bind.Error{message = err2} }
	return nil, {}
}

@(private = "file")
h_wdg_tree :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	nodes := make([]wdg.Tree_Node_View, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		_ = io.arg_array_fill(io.user, 1, i, call.cache, ctx, &nodes[i], type_info_of(wdg.Tree_Node_View))
	}
	style: wdg.Tree_Style
	_ = bind.host_io_fill_struct(call, 2, &style)
	st := tree_state(call.state, k)
	out := wdg.tree(ctx, k, st, nodes, style, loc = call.loc)
	io.push_f64(io.user, f64(out.selected_id)); io.ret_count += 1
	io.push_f64(io.user, f64(out.toggled_id));  io.ret_count += 1
	io.push_f64(io.user, f64(out.hovered_id));  io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_tree_branch_begin :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	depth_i, _ := io.arg_i64(io.user, 2)
	open, _ := io.arg_bool(io.user, 3)
	selected, _ := io.arg_bool(io.user, 4)
	badge, _ := io.arg_string(io.user, 5)
	style: wdg.Tree_Style
	_ = bind.host_io_fill_struct(call, 6, &style)
	show, clicked := wdg.tree_branch_begin(ctx, k, label, i32(depth_i), &open, selected, badge, nil, nil, style)
	io.push_bool(io.user, open);    io.ret_count += 1
	io.push_bool(io.user, show);    io.ret_count += 1
	io.push_bool(io.user, clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_tree_leaf :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	depth_i, _ := io.arg_i64(io.user, 2)
	selected, _ := io.arg_bool(io.user, 3)
	trailing, _ := io.arg_string(io.user, 4)
	style: wdg.Tree_Style
	_ = bind.host_io_fill_struct(call, 5, &style)
	io.push_bool(io.user, wdg.tree_leaf(ctx, k, label, i32(depth_i), selected, trailing, nil, nil, style)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
table_cell_row_id :: proc(i: i32, _: rawptr) -> u64 {
	return u64(i) + 1
}

@(private = "file")
h_wdg_table :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	nc, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "wdg.table expects an array of columns"} }
	cols := make([]wdg.Table_Column, nc, ui.frame_allocator(ctx))
	for i in 0 ..< nc {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &cols[i], type_info_of(wdg.Table_Column)) {
			return nil, bind.Error{message = "wdg.table columns must be tables"}
		}
	}
	rc_i, _ := io.arg_i64(io.user, 2)
	row_count := i32(rc_i)
	render_idx := -1
	style: wdg.Table_Style
	for i in 3 ..< io.argc {
		if io.arg_is_fn(io.user, i) && render_idx < 0 { render_idx = i }
		else if io.arg_kind(io.user, i) == .Table { _ = bind.host_io_fill_struct(call, i, &style) }
	}
	st := table_state(call.state, k)
	first, last, _, activated := wdg.table_begin(ctx, k, st, cols, row_count, table_cell_row_id, u64(row_count), nil, style, loc = call.loc)
	for row in first ..< last {
		rid := table_cell_row_id(row, nil)
		_ = wdg.table_row_begin(ctx, st, row, rid)
		for ci in 0 ..< nc {
			wdg.table_cell_begin(ctx, st, i32(ci))
			if render_idx >= 0 && io.call_fn_2i != nil {
				ok, berr := io.call_fn_2i(io.user, render_idx, i64(row + io.index_base), i64(i32(ci) + io.index_base))
				if !ok {
					wdg.table_cell_end(ctx)
					wdg.table_row_end(ctx)
					wdg.table_end(ctx, st)
					return nil, bind.Error{message = berr}
				}
			}
			wdg.table_cell_end(ctx)
		}
		wdg.table_row_end(ctx)
	}
	wdg.table_end(ctx, st)
	bind.host_io_push_index(io, st.sort.col)
	io.push_bool(io.user, st.sort.desc); io.ret_count += 1
	bind.host_io_push_index(io, activated)
	return nil, {}
}

// --- charts ---------------------------------------------------------------

@(private = "file")
plug_f32_slice :: proc(v: plug.Value, ctx: ^ui.Context) -> []f32 {
	arr, ok := v.([]plug.Value)
	if !ok { return nil }
	out := make([]f32, len(arr), ui.frame_allocator(ctx))
	for item, i in arr {
		if n, nok := plug_num(item); nok { out[i] = f32(n) }
	}
	return out
}

@(private = "file")
fill_chart_style_io :: proc(call: ^bind.Call, idx: int, style: ^wdg.Chart_Style) {
	if !bind.host_io_fill_struct(call, idx, style) { return }
	val := call.io.arg_value(call.io.user, idx, call.allocator)
	if m, ok := val.(map[string]plug.Value); ok {
		fill_chart_palette_from_map(m, style)
	}
}

@(private = "file")
fill_chart_palette_from_map :: proc(m: map[string]plug.Value, style: ^wdg.Chart_Style) {
	if pv, has := m["palette"]; has {
		if arr, aok := pv.([]plug.Value); aok {
			for item, i in arr {
				if i >= 8 { break }
				if n, nok := plug_num(item); nok { style.palette[i] = ui.Packed_Color(u32(n)) }
			}
		}
	}
}

@(private = "file")
h_wdg_bar_chart :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	nc, _ := io.arg_array_len(io.user, 1)
	categories := make([]string, nc, ui.frame_allocator(ctx))
	for i in 0 ..< nc {
		if s, ok := io.arg_array_str(io.user, 1, i); ok {
			categories[i] = strings.clone(s, ui.frame_allocator(ctx))
		}
	}
	series_val := io.arg_value(io.user, 2, call.allocator)
	series_arr, _ := series_val.([]plug.Value)
	series := make([]wdg.Bar_Series, len(series_arr), ui.frame_allocator(ctx))
	for item, i in series_arr {
		if sm, ok := item.(map[string]plug.Value); ok {
			if lv, lh := sm["label"]; lh {
				if s, sok := lv.(string); sok { series[i].label = strings.clone(s, ui.frame_allocator(ctx)) }
			}
			if cv, ch := sm["color"]; ch {
				if n, nok := plug_num(cv); nok { series[i].color = ui.Packed_Color(u32(n)) }
			}
			if vv, vh := sm["values"]; vh { series[i].values = plug_f32_slice(vv, ctx) }
		}
	}
	style: wdg.Chart_Style
	Opts :: struct {
		mode:        string,
		horizontal:  bool,
		title:       string,
		show_legend: Maybe(bool),
	}
	o: Opts
	fill_chart_style_io(call, 3, &style)
	_ = bind.host_io_fill_struct(call, 3, &o)
	mode := strings.equal_fold(o.mode, "stacked") ? wdg.Bar_Mode.Stacked : wdg.Bar_Mode.Grouped
	wdg.bar_chart(ctx, k, categories, series, mode, o.horizontal, style, o.title, o.show_legend.? or_else true, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_line_plot :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	series_val := io.arg_value(io.user, 1, call.allocator)
	series_arr, _ := series_val.([]plug.Value)
	series := make([]wdg.Line_Series, len(series_arr), ui.frame_allocator(ctx))
	for item, i in series_arr {
		if sm, ok := item.(map[string]plug.Value); ok {
			s := &series[i]
			if lv, lh := sm["label"]; lh {
				if str, sok := lv.(string); sok { s.label = strings.clone(str, ui.frame_allocator(ctx)) }
			}
			if cv, ch := sm["color"]; ch {
				if n, nok := plug_num(cv); nok { s.color = ui.Packed_Color(u32(n)) }
			}
			if fv, fh := sm["fill_area"]; fh { if b, bok := fv.(bool); bok { s.fill_area = b } }
			if sv, sh := sm["smooth"]; sh { if b, bok := sv.(bool); bok { s.smooth = b } }
			if wv, wh := sm["stroke_w"]; wh { if n, nok := plug_num(wv); nok { s.stroke_w = ui.dp(ctx, f32(n)) } }
			if xv, xh := sm["xs"]; xh { s.xs = plug_f32_slice(xv, ctx) }
			if yv, yh := sm["ys"]; yh { s.ys = plug_f32_slice(yv, ctx) }
		}
	}
	opts := wdg.Line_Plot_Opts{auto_y = true, show_grid = true, show_legend = true, show_crosshair = true}
	style: wdg.Chart_Style
	if io.argc >= 3 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &opts)
		opt_val := io.arg_value(io.user, 2, call.allocator)
		if om, ok := opt_val.(map[string]plug.Value); ok {
			if rv, rh := om["ref_lines"]; rh {
				if rarr, rok := rv.([]plug.Value); rok {
					refs := make([]wdg.Ref_Line, len(rarr), ui.frame_allocator(ctx))
					for ritem, ri in rarr {
						if rm, rmok := ritem.(map[string]plug.Value); rmok {
							if v, vh := rm["value"]; vh { if n, nok := plug_num(v); nok { refs[ri].value = f32(n) } }
							if v, vh := rm["label"]; vh { if str, sok := v.(string); sok { refs[ri].label = strings.clone(str, ui.frame_allocator(ctx)) } }
							if v, vh := rm["color"]; vh { if n, nok := plug_num(v); nok { refs[ri].color = ui.Packed_Color(u32(n)) } }
							if v, vh := rm["dashed"]; vh { if b, bok := v.(bool); bok { refs[ri].dashed = b } }
						}
					}
					opts.ref_lines = refs
				}
			}
			if sv, sh := om["style"]; sh {
				if sm, smok := sv.(map[string]plug.Value); smok {
					// Decode nested `opts.style` fields if present.
					fill_chart_palette_from_map(sm, &style)
				}
			}
		}
	}
	fill_chart_style_io(call, 3, &style)
	wdg.line_plot(ctx, k, series, opts, style, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_radar_chart :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	na, _ := io.arg_array_len(io.user, 1)
	axes := make([]string, na, ui.frame_allocator(ctx))
	for i in 0 ..< na {
		if s, ok := io.arg_array_str(io.user, 1, i); ok {
			axes[i] = strings.clone(s, ui.frame_allocator(ctx))
		}
	}
	series_val := io.arg_value(io.user, 2, call.allocator)
	series_arr, _ := series_val.([]plug.Value)
	series := make([]wdg.Radar_Series, len(series_arr), ui.frame_allocator(ctx))
	for item, i in series_arr {
		if sm, ok := item.(map[string]plug.Value); ok {
			s := &series[i]
			if lv, lh := sm["label"]; lh { if str, sok := lv.(string); sok { s.label = strings.clone(str, ui.frame_allocator(ctx)) } }
			if cv, ch := sm["color"]; ch { if n, nok := plug_num(cv); nok { s.color = ui.Packed_Color(u32(n)) } }
			if av, ah := sm["fill_alpha"]; ah { if n, nok := plug_num(av); nok { s.fill_alpha = f32(n) } }
			if vv, vh := sm["values"]; vh { s.values = plug_f32_slice(vv, ctx) }
		}
	}
	style: wdg.Chart_Style
	Opts :: struct {
		rings:       Maybe(i32),
		title:       string,
		show_legend: Maybe(bool),
	}
	o: Opts
	fill_chart_style_io(call, 3, &style)
	_ = bind.host_io_fill_struct(call, 3, &o)
	wdg.radar_chart(ctx, k, axes, series, o.rings.? or_else 4, style, o.title, o.show_legend.? or_else true, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_donut_chart :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	slices := make([]wdg.Donut_Slice, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		_ = io.arg_array_fill(io.user, 1, i, call.cache, ctx, &slices[i], type_info_of(wdg.Donut_Slice))
	}
	style: wdg.Chart_Style
	Opts :: struct {
		inner_ratio: Maybe(f32),
		gap_rad:     f32,
		show_legend: Maybe(bool),
		title:       string,
	}
	o: Opts
	fill_chart_style_io(call, 2, &style)
	_ = bind.host_io_fill_struct(call, 2, &o)
	wdg.donut_chart(ctx, k, slices, o.inner_ratio.? or_else 0.62, o.gap_rad, o.show_legend.? or_else true, style, o.title, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_ring_gauge :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, _ := io.arg_array_len(io.user, 1)
	arcs := make([]wdg.Ring_Arc, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		_ = io.arg_array_fill(io.user, 1, i, call.cache, ctx, &arcs[i], type_info_of(wdg.Ring_Arc))
	}
	center_title, _ := io.arg_string(io.user, 2)
	center_sub, _ := io.arg_string(io.user, 3)
	style: wdg.Chart_Style
	fill_chart_style_io(call, 4, &style)
	wdg.ring_gauge(ctx, k, arcs, center_title, center_sub, style)
	return nil, {}
}

@(private = "file")
h_wdg_tree_branch_end :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	wdg.tree_branch_end(ctx)
	return nil, {}
}

@(private)
register_widgets_extra :: proc(mod: ^bind.Module) {
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tree_branch_end", doc = "End a tree branch container."}, h_wdg_tree_branch_end)

	bind.add_fast_proc(mod, bind.Proc_Spec{name = "status_bar", doc = "Status bar container scope.", params = {{name = "(body", type_str = "() -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()"}}, returns = {{name = "r0", type_str = ")"}}}, h_wdg_status_bar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "bottom_nav", doc = "Bottom navigation bar.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ TabItem }"}, {name = "active", type_str = "number", role = .Index}, {name = "safe_bottom_dp", type_str = "number?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_bottom_nav)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "breadcrumb", doc = "Breadcrumb navigation trail.", params = {{name = "key", type_str = "Key"}, {name = "crumbs", type_str = "{ string }"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}}}, h_wdg_breadcrumb)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "banner", doc = "Inline notification banner.", params = {{name = "key", type_str = "Key"}, {name = "text", type_str = "string"}, {name = "tone", type_str = "ToastTone?"}, {name = "dismissible", type_str = "boolean?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_banner)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "toast_dismiss", doc = "Dismiss a toast by id.", params = {{name = "id", type_str = "number"}}}, h_wdg_toast_dismiss)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "settings_row_label", doc = "Settings row title and subtitle.", params = {{name = "title", type_str = "string"}, {name = "subtitle", type_str = "string?"}}}, h_wdg_settings_row_label)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_title", doc = "Title-role themed text.", params = {{name = "content", type_str = "string"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text_title)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_body", doc = "Body-role themed text.", params = {{name = "content", type_str = "string"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text_body)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_small", doc = "Small-role themed text.", params = {{name = "content", type_str = "string"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text_small)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_caption", doc = "Caption-role themed text.", params = {{name = "content", type_str = "string"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text_caption)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_field", doc = "Field-role themed text.", params = {{name = "content", type_str = "string"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text_field)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "sash", doc = "Draggable resize sash.", params = {{name = "key", type_str = "Key"}, {name = "opts", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "number"}, {name = "r2", type_str = "boolean"}, {name = "r3", type_str = "boolean"}, {name = "r4", type_str = "boolean"}}}, h_wdg_sash)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tooltip", doc = "Hover tooltip anchored to a key.", params = {{name = "key", type_str = "Key"}, {name = "anchor_key", type_str = "Key"}, {name = "text", type_str = "string"}, {name = "opts", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_tooltip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "menu", doc = "Popup menu anchored to a key.", params = {{name = "key", type_str = "Key"}, {name = "anchor_key", type_str = "Key"}, {name = "items", type_str = "{ MenuItem }"}, {name = "opts", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "\"open\" | \"chosen\" | \"dismissed\""}, {name = "r1", type_str = "number"}}}, h_wdg_menu)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "multi_select", doc = "Multi-select dropdown.", params = {{name = "key", type_str = "Key"}, {name = "options", type_str = "{ MultiSelectOption }"}, {name = "selected", type_str = "{ string }"}, {name = "opts", type_str = "MultiSelectOpts?"}}, returns = {{name = "r0", type_str = "{ string }"}, {name = "r1", type_str = "boolean"}}}, h_wdg_multi_select)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "split_pane", doc = "Resizable split pane scope.", params = {{name = "key", type_str = "Key"}, {name = "axis", type_str = "(\"horizontal\" | \"vertical\")"}, {name = "opts", type_str = "SplitPaneOpts"}, {name = "primary", type_str = "() -> (), secondary: (() -> ())?"}}}, h_wdg_split_pane)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tree", doc = "Flat-list tree view.", params = {{name = "key", type_str = "Key"}, {name = "nodes", type_str = "{ any }"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "number"}, {name = "r2", type_str = "number"}}}, h_wdg_tree)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tree_branch_begin", doc = "Begin a collapsible tree branch.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "depth", type_str = "number"}, {name = "open", type_str = "boolean"}, {name = "selected", type_str = "boolean?"}, {name = "badge", type_str = "string?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "boolean"}}}, h_wdg_tree_branch_begin)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tree_leaf", doc = "Tree leaf row.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "depth", type_str = "number"}, {name = "selected", type_str = "boolean?"}, {name = "trailing", type_str = "string?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_tree_leaf)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "table", doc = "Virtualized data table.", params = {{name = "key", type_str = "Key"}, {name = "columns", type_str = "{ TableColumn }"}, {name = "row_count", type_str = "number"}, {name = "render_cell", type_str = "((row: number, col: number) -> ()), style: { [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "number"}}}, h_wdg_table)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "bar_chart", doc = "Grouped or stacked bar chart.", params = {{name = "key", type_str = "Key"}, {name = "categories", type_str = "{ string }"}, {name = "series", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_bar_chart)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "line_plot", doc = "Multi-series line/area plot.", params = {{name = "key", type_str = "Key"}, {name = "series", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_line_plot)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "radar_chart", doc = "Radar / spider chart.", params = {{name = "key", type_str = "Key"}, {name = "axes", type_str = "{ string }"}, {name = "series", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_radar_chart)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "donut_chart", doc = "Donut / pie chart.", params = {{name = "key", type_str = "Key"}, {name = "slices", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_donut_chart)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "ring_gauge", doc = "Concentric ring gauge.", params = {{name = "key", type_str = "Key"}, {name = "arcs", type_str = "{ any }"}, {name = "center_title", type_str = "string?"}, {name = "center_sub", type_str = "string?"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_ring_gauge)
	register_widgets_graph(mod)
}

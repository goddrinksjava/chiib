package bindings_widgets

// Language-agnostic standard widget (`wdg.*`) bindings hosted inside
// `chiib:bindings`.
//
// Every procedure speaks only `bind.Host_IO` and `State_Store` (zero `^Lua_State`,
// zero JS/C# specifics), so Luau, TypeScript/JS, C#, and C-ABI share a single
// implementation.

import ic "chiib:icons"
import bind "chiib:bindings"
import plug "chiib:plugin"
import t "chiib:text"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
h_wdg_button :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	variant := wdg.Button_Variant.Default
	if s, ok := io.arg_string(io.user, 2); ok {
		switch s {
		case "default":   variant = .Default
		case "primary":   variant = .Primary
		case "secondary": variant = .Secondary
		case "ghost":     variant = .Ghost
		case "danger":    variant = .Danger
		}
	}
	style: wdg.Button_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	io.push_bool(io.user, wdg.button(ctx, k, label, variant, style, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_checkbox :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	val, _ := io.arg_bool(io.user, 2)
	style: wdg.Checkbox_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	changed := wdg.checkbox(ctx, k, label, &val, style, loc = call.loc)
	io.push_bool(io.user, val);     io.ret_count += 1
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_toggle :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	val, _ := io.arg_bool(io.user, 2)
	style: wdg.Toggle_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	changed := wdg.toggle(ctx, k, label, &val, style, loc = call.loc)
	io.push_bool(io.user, val);     io.ret_count += 1
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_radio :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	selected, _ := io.arg_bool(io.user, 2)
	style: wdg.Radio_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	io.push_bool(io.user, wdg.radio(ctx, k, label, selected, style, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_chip :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	active, _ := io.arg_bool(io.user, 2)
	style: wdg.Chip_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	io.push_bool(io.user, wdg.chip(ctx, k, label, active, style, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_slider :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val_f, _ := io.arg_f64(io.user, 1)
	lo_f, _ := io.arg_f64(io.user, 2)
	hi_f, _ := io.arg_f64(io.user, 3)
	val := f32(val_f)
	opts := wdg.Slider_Opts{min = f32(lo_f), max = f32(hi_f)}
	_ = bind.host_io_fill_struct(call, 4, &opts)
	style: wdg.Slider_Style
	_ = bind.host_io_fill_struct(call, 5, &style)
	changed := wdg.slider(ctx, k, &val, opts, style, loc = call.loc)
	io.push_f64(io.user, f64(val)); io.ret_count += 1
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_number_input :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val, _ := io.arg_f64(io.user, 1)
	opts: wdg.Number_Input_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	st := number_input_state(call.state, k)
	changed := wdg.number_input(ctx, k, &val, st, opts)
	io.push_f64(io.user, val);      io.ret_count += 1
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_text_input :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	val, _ := io.arg_string(io.user, 1)
	topts: wdg.Text_Input_Opts
	bridge: bind.Host_Filter_Bridge
	has_filter := false
	if io.argc >= 3 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &topts)
		if io.arg_field_fn != nil {
			fh, exists, is_fn := io.arg_field_fn(io.user, 2, "on_filter")
			if exists && !is_fn {
				return nil, bind.Error{message = "wdg.text_input opts.on_filter must be a function"}
			}
			if exists {
				bridge = bind.Host_Filter_Bridge{io = io, fn_handle = fh}
				topts.on_filter = bind.host_io_text_filter_trampoline
				topts.filter_user = &bridge
				has_filter = true
			}
		}
	}
	st := text_input_state(call.state, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
		st.anchor = st.head
	}
	out := wdg.text_input(ctx, k, {width = ui.fill()}, topts, st, loc = call.loc)
	if has_filter && io.release_fn != nil { io.release_fn(io.user, bridge.fn_handle) }
	if len(bridge.err_msg) > 0 { return nil, bind.Error{message = bridge.err_msg} }
	io.push_string(io.user, string(st.text[:])); io.ret_count += 1
	io.push_bool(io.user, out.changed);          io.ret_count += 1
	io.push_bool(io.user, out.committed);        io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_text :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	txt, _ := io.arg_string(io.user, 0)
	role := wdg.Text_Role.Body
	if io.argc >= 2 {
		kind := io.arg_kind(io.user, 1)
		if kind == .String {
			s, _ := io.arg_string(io.user, 1)
			switch s {
			case "title":   role = .Title
			case "body":    role = .Body
			case "small":   role = .Small
			case "caption": role = .Caption
			case "field":   role = .Field
			}
		} else if kind != .Nil {
			return nil, bind.Error{message = "wdg.text expects (content, role?, opts?); use wdg.text_title/body/small/caption/field for role shortcuts"}
		}
	}
	opts: wdg.Text_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	wdg.text(ctx, txt, role, opts, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_badge :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	txt, _ := io.arg_string(io.user, 0)
	tone := wdg.Badge_Tone.Neutral
	if s, ok := io.arg_string(io.user, 1); ok {
		switch s {
		case "accent": tone = .Accent
		case "ok":     tone = .Ok
		case "warn":   tone = .Warn
		case "error":  tone = .Error
		case "info":   tone = .Info
		}
	}
	style: wdg.Badge_Style
	_ = bind.host_io_fill_struct(call, 2, &style)
	wdg.badge(ctx, txt, tone, style, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_kbd :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	txt, _ := io.arg_string(io.user, 0)
	style: wdg.Kbd_Style
	_ = bind.host_io_fill_struct(call, 1, &style)
	wdg.kbd(ctx, txt, style)
	return nil, {}
}

@(private = "file")
h_wdg_kv_row :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	label, _ := io.arg_string(io.user, 1)
	val, _ := io.arg_string(io.user, 2)
	opts := wdg.KV_Row_Opts{divider = true, mono_key = true, mono_value = true, selectable = true}
	_ = bind.host_io_fill_struct(call, 3, &opts)
	wdg.kv_row(ctx, k, label, val, opts, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_divider :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	vertical, _ := io.arg_bool(io.user, 0)
	style: wdg.Divider_Style
	for i in 0 ..< io.argc {
		if io.arg_kind(io.user, i) == .Table { _ = bind.host_io_fill_struct(call, i, &style) }
	}
	wdg.divider(ctx, vertical, style, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_progress :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	frac, _ := io.arg_f64(io.user, 1)
	style: wdg.Progress_Style
	_ = bind.host_io_fill_struct(call, 2, &style)
	wdg.progress(ctx, k, f32(frac), style, loc = call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_list_row :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	if io.arg_kind(io.user, 1) != .Table {
		return nil, bind.Error{message = "wdg.list_row expects an opts table"}
	}
	opts: wdg.List_Row_Opts
	_ = bind.host_io_fill_struct(call, 1, &opts)
	sig := wdg.list_row(ctx, k, opts, loc = call.loc)
	io.push_bool(io.user, sig.left_clicked); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_segmented :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "wdg.segmented expects an array of labels"} }
	items := make([]wdg.Segmented_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &items[i], type_info_of(wdg.Segmented_Item)) {
			return nil, bind.Error{message = "wdg.segmented items must be tables"}
		}
	}
	sel, _ := bind.host_io_arg_index(io, 2)
	style: wdg.Segmented_Control_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	changed := wdg.segmented_control(ctx, k, items, &sel, style, loc = call.loc)
	bind.host_io_push_index(io, sel)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_tabs :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "wdg.tabs expects an array of tab labels/items"} }
	items := make([]wdg.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &items[i], type_info_of(wdg.Tab_Item)) {
			return nil, bind.Error{message = "wdg.tabs items must be tables"}
		}
	}
	active, _ := bind.host_io_arg_index(io, 2)
	variant := wdg.Tab_Variant.Underline
	if s, ok := io.arg_string(io.user, 3); ok {
		switch s {
		case "segmented": variant = .Segmented
		case "underline": variant = .Underline
		}
	}
	style: wdg.Tabs_Style
	_ = bind.host_io_fill_struct(call, 4, &style)
	changed := wdg.tabs(ctx, k, items, &active, variant, style, loc = call.loc)
	bind.host_io_push_index(io, active)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_combo :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "wdg.combo expects an array of option labels"} }
	options := make([]wdg.Combo_Option, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if !io.arg_array_fill(io.user, 1, i, call.cache, ctx, &options[i], type_info_of(wdg.Combo_Option)) {
			return nil, bind.Error{message = "wdg.combo options must be tables"}
		}
	}
	selected_i32, _ := bind.host_io_arg_index(io, 2)
	selected := int(selected_i32)
	opts := wdg.combo_opts_default()
	_ = bind.host_io_fill_struct(call, 3, &opts)
	st := combo_state(call.state, k)
	if !st.open && selected >= 0 && selected < n && (st.chosen_kind != .Option || int(st.chosen_index) != selected) {
		st.chosen_kind = .Option
		st.chosen_index = i32(selected)
		clear(&st.shown)
		append(&st.shown, ..transmute([]u8)options[selected].label)
	}
	style: wdg.Combo_Style
	_ = bind.host_io_fill_struct(call, 4, &style)
	info := wdg.combo(ctx, k, opts, options, style, st)
	bind.host_io_push_index(io, st.chosen_index)
	io.push_bool(io.user, info.changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_sparkline :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	n, aok := io.arg_array_len(io.user, 1)
	if !aok { return nil, bind.Error{message = "wdg.sparkline expects an array of numbers"} }
	vals := make([]f32, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if fv, ok := io.arg_array_f64(io.user, 1, i); ok { vals[i] = f32(fv) }
	}
	opts := wdg.Sparkline_Opts{fill_alpha = 0.28, stroke_w = 1.6, smooth = true, auto_range = true}
	_ = bind.host_io_fill_struct(call, 2, &opts)
	wdg.sparkline(ctx, k, vals, opts, loc = call.loc)
	return nil, {}
}

@(private)
parse_scope_key_style_body_io :: proc(call: ^bind.Call, dst: ^$T) -> (key: u64, body_idx: int, err: bind.Error) {
	io := call.io
	if io.argc >= 1 && io.arg_is_fn(io.user, 0) {
		return 0, 0, {}
	}
	if io.argc >= 1 && io.arg_kind(io.user, 0) == .Number {
		key, _ = bind.host_io_key(io, 0)
	} else {
		return 0, -1, bind.Error{message = "scope expects (body), (key, body), or (key, style, body) with a numeric key"}
	}
	if io.argc >= 2 && io.arg_is_fn(io.user, 1) {
		return key, 1, {}
	}
	if io.argc >= 2 && io.arg_kind(io.user, 1) == .Table {
		_ = bind.host_io_fill_struct(call, 1, dst)
	}
	if io.argc >= 3 && io.arg_is_fn(io.user, 2) {
		return key, 2, {}
	}
	return 0, -1, bind.Error{message = "scope expects a body callback"}
}

@(private = "file")
h_wdg_card :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	style: wdg.Card_Style
	k, body_idx, serr := parse_scope_key_style_body_io(call, &style)
	if len(serr.message) > 0 { return nil, serr }
	wdg.card_begin(ctx, k, style, loc = call.loc)
	ok, berr := call.io.call_body(call.io.user, body_idx)
	wdg.card_end(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_wdg_toolbar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	style: wdg.Bar_Style
	k, body_idx, serr := parse_scope_key_style_body_io(call, &style)
	if len(serr.message) > 0 { return nil, serr }
	wdg.toolbar_begin(ctx, k, style)
	ok, berr := call.io.call_body(call.io.user, body_idx)
	wdg.toolbar_end(ctx, style)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_wdg_collapsible :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	title, _ := io.arg_string(io.user, 1)
	open, _ := io.arg_bool(io.user, 2)
	style: wdg.Collapsible_Style
	body_idx := -1
	for i in 3 ..< io.argc {
		if io.arg_is_fn(io.user, i) && body_idx < 0 { body_idx = i }
		else if io.arg_kind(io.user, i) == .Table { _ = bind.host_io_fill_struct(call, i, &style) }
	}
	if wdg.collapsible_begin(ctx, k, title, &open, style, loc = call.loc) {
		ok := true
		berr := ""
		if body_idx >= 0 {
			ok, berr = io.call_body(io.user, body_idx)
		}
		wdg.collapsible_end(ctx)
		if !ok { return nil, bind.Error{message = berr} }
	}
	io.push_bool(io.user, open); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_modal :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	want_open, _ := io.arg_bool(io.user, 1)
	if io.argc < 3 || !io.arg_is_fn(io.user, 2) {
		return nil, bind.Error{message = "wdg.modal expects (key, open, body, style?)"}
	}
	st := modal_state(call.state, k)
	st.open = want_open
	outcome := wdg.Modal_Outcome.Open
	style: wdg.Modal_Style
	_ = bind.host_io_fill_struct(call, 3, &style)
	ok := true
	berr := ""
	if wdg.modal_scope(ctx, k, st, &outcome, style, loc = call.loc) {
		ok, berr = io.call_body(io.user, 2)
	}
	if !ok { return nil, bind.Error{message = berr} }
	io.push_bool(io.user, st.open && outcome != .Dismissed); io.ret_count += 1
	io.push_bool(io.user, outcome == .Dismissed);            io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_toast_push :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	title, _ := io.arg_string(io.user, 0)
	body, _ := io.arg_string(io.user, 1)
	tone := wdg.Toast_Tone.Info
	if s, ok := io.arg_string(io.user, 2); ok {
		switch s {
		case "info":  tone = .Info
		case "ok":    tone = .Ok
		case "warn":  tone = .Warn
		case "error": tone = .Error
		}
	}
	ttl: i64 = 4000
	if tv, ok := io.arg_i64(io.user, 3); ok { ttl = tv }
	wdg.toast_push(toast_queue(call.state), ctx.now_ms, title, body, tone, ttl)
	return nil, {}
}

@(private = "file")
h_wdg_toasts :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k: u64
	if io.argc >= 1 && io.arg_kind(io.user, 0) != .Nil {
		kerr: bind.Error
		k, kerr = bind.host_io_require_key(io, 0)
		if len(kerr.message) > 0 { return nil, kerr }
	} else {
		k = ui.key(ctx, "toasts")
	}
	host_key := len(ctx.frame_stack) > 0 ? ctx.frame_stack[0].parent_key : u64(0)
	style: wdg.Toast_Style
	_ = bind.host_io_fill_struct(call, 1, &style)
	action_id := wdg.toasts(ctx, k, toast_queue(call.state), host_key, style)
	io.push_i64(io.user, i64(action_id)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_spinner :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	sz := ui.dp(ctx, 24)
	if fv, ok := io.arg_f64(io.user, 1); ok { sz = ui.dp(ctx, f32(fv)) }
	style: wdg.Progress_Style
	for i in 1 ..< io.argc {
		if io.arg_kind(io.user, i) == .Table { _ = bind.host_io_fill_struct(call, i, &style) }
	}
	wdg.spinner(ctx, k, sz, style, loc = call.loc)
	return nil, {}
}

@(private = "file")
Host_Icon_Draw :: struct {
	icon:  ic.Icon,
	color: ui.Packed_Color,
}

@(private = "file")
host_icon_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Host_Icon_Draw)user
	if d == nil { return }
	ic.dl_draw(dl, box, d.icon, ui.linear(d.color))
}

@(private = "file")
h_wdg_icon :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	name, _ := io.arg_string(io.user, 0)
	sz_dp: f32 = 18
	if fv, ok := io.arg_f64(io.user, 1); ok { sz_dp = f32(fv) }
	col := wdg.current_theme(ctx).colors.on_surface
	if cv, ok := io.arg_f64(io.user, 2); ok { col = ui.Packed_Color(u32(cv)) }
	if icon_id, ok := ic.by_name(name); ok {
		sz := ui.dp(ctx, sz_dp)
		ui.custom_draw_val(ctx, ui.Options{width = ui.fixed(sz), height = ui.fixed(sz)}, host_icon_draw_cb, Host_Icon_Draw{
			icon  = icon_id,
			color = col,
		}, call.loc)
	} else {
		ui.label(ctx, name, ui.Options{font_size = ui.dp(ctx, sz_dp), text_color = col}, call.loc)
	}
	return nil, {}
}

@(private = "file")
h_wdg_icon_button :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	name, _ := io.arg_string(io.user, 1)
	opts: wdg.Icon_Button_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	if icon_id, ok := ic.by_name(name); ok {
		out := wdg.icon_button(ctx, k, ic.draw_user, rawptr(uintptr(icon_id)), name, opts, loc = call.loc)
		io.push_bool(io.user, out.clicked); io.ret_count += 1
		return nil, {}
	}
	io.push_bool(io.user, wdg.icon_button(ctx, k, name, name, loc = call.loc)); io.ret_count += 1
	return nil, {}
}

// --- Style & Theme Scopes --------------------------------------------------

@(private = "file")
run_style_scope_io :: proc(call: ^bind.Call, ov: wdg.Style_Overrides, body_idx: int) -> ([]plug.Value, bind.Error) {
	ctx := call.ctx
	io := call.io
	wdg.style_push(ctx, ov)
	ok := true
	berr := ""
	if body_idx >= 0 && body_idx < io.argc && io.arg_is_fn(io.user, body_idx) {
		ok, berr = io.call_body(io.user, body_idx)
	}
	wdg.style_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_wdg_style_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.argc < 2 || io.arg_kind(io.user, 0) != .Table || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "wdg.style_scope expects (overrides, body)"}
	}
	ov: wdg.Style_Overrides
	_ = bind.host_io_fill_struct(call, 0, &ov)
	return run_style_scope_io(call, ov, 1)
}

@(private = "file")
h_wdg_text_font_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	ov: wdg.Style_Overrides
	if fv, ok := call.io.arg_f64(call.io.user, 0); ok { ov.font = t.Font_Id(u32(fv)) }
	return run_style_scope_io(call, ov, 1)
}

@(private = "file")
h_wdg_text_size_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{font_size = ui.dp(ctx, f32(fv))}, 1)
}

@(private = "file")
h_wdg_text_color_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{text_color = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_text_weight_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{weight = u16(clamp(int(fv), 0, 65535))}, 1)
}

@(private = "file")
h_wdg_text_slant_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	ov: wdg.Style_Overrides
	if s, ok := call.io.arg_string(call.io.user, 0); ok {
		switch s {
		case "upright": ov.slant = t.Font_Slant.Upright
		case "italic":  ov.slant = t.Font_Slant.Italic
		case "oblique": ov.slant = t.Font_Slant.Oblique
		}
	}
	return run_style_scope_io(call, ov, 1)
}

@(private = "file")
h_wdg_line_height_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{line_height = ui.dp(ctx, f32(fv))}, 1)
}

@(private = "file")
h_wdg_letter_spacing_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{letter_spacing = f32(fv)}, 1)
}

@(private = "file")
h_wdg_hinting_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	ov: wdg.Style_Overrides
	if s, ok := call.io.arg_string(call.io.user, 0); ok {
		switch s {
		case "default": ov.hinting = ui.Hinting_Mode.Default
		case "off":     ov.hinting = ui.Hinting_Mode.Off
		case "on":      ov.hinting = ui.Hinting_Mode.On
		}
	}
	return run_style_scope_io(call, ov, 1)
}

@(private = "file")
h_wdg_selection_color_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{selection_color = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_selection_text_color_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{selection_text_color = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_background_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{background = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_border_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{border = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_border_width_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{border_w = ui.dp(ctx, f32(fv))}, 1)
}

@(private = "file")
h_wdg_radius_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{radius = ui.dp(ctx, f32(fv))}, 1)
}

@(private = "file")
h_wdg_caret_color_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	_, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	fv, _ := call.io.arg_f64(call.io.user, 0)
	return run_style_scope_io(call, wdg.Style_Overrides{caret_color = ui.Packed_Color(u32(fv))}, 1)
}

@(private = "file")
h_wdg_editor_style_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	style: wdg.Editor_Style
	_ = bind.host_io_fill_struct(call, 0, &style)
	wdg.editor_style_push(ctx, style)
	ok := true
	berr := ""
	if io.argc >= 2 && io.arg_is_fn(io.user, 1) {
		ok, berr = io.call_body(io.user, 1)
	}
	wdg.editor_style_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

// --- Themes ----------------------------------------------------------------

@(private = "file")
parse_theme_fonts_io :: proc(call: ^bind.Call) -> wdg.Fonts {
	fonts: wdg.Fonts
	_ = bind.host_io_fill_struct(call, 0, &fonts)
	return fonts
}

@(private = "file")
push_theme_io :: proc(call: ^bind.Call, theme: wdg.Theme) -> ([]plug.Value, bind.Error) {
	call.io.push_value(call.io.user, bind.to_value(theme, call.allocator, call.ctx))
	call.io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_theme_default :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_default())
}

@(private = "file")
h_wdg_theme_dark :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_dark(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_light :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_light(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_catppuccin_mocha :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_catppuccin_mocha(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_catppuccin_latte :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_catppuccin_latte(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_one_dark :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_one_dark(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_one_light :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_one_light(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_gruvbox_dark :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_gruvbox_dark(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_gruvbox_light :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_gruvbox_light(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_ayu_dark :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	return push_theme_io(call, wdg.theme_ayu_dark(parse_theme_fonts_io(call)))
}

@(private = "file")
h_wdg_theme_scope :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	if io.arg_kind(io.user, 0) != .Table {
		return nil, bind.Error{message = "wdg.theme_scope expects a Theme table (create one with wdg.theme_*())"}
	}
	if io.argc < 2 || !io.arg_is_fn(io.user, 1) {
		return nil, bind.Error{message = "wdg.theme_scope expects a callback function"}
	}
	theme := new(wdg.Theme, ui.frame_allocator(ctx))
	theme^ = wdg.theme_dark()
	_ = bind.host_io_fill_struct(call, 0, theme)
	// Fill fixed-array `colors.chart_palette` and bit_set `titlebar.buttons`.
	val := io.arg_value(io.user, 0, call.allocator)
	if m, ok := val.(map[string]plug.Value); ok {
		if cv, has := m["colors"]; has {
			if cm, cok := cv.(map[string]plug.Value); cok {
				if pv, phas := cm["chart_palette"]; phas {
					if arr, aok := pv.([]plug.Value); aok {
						for item, i in arr {
							if i >= 8 { break }
							if n, nok := plug_num(item); nok {
								theme.colors.chart_palette[i] = ui.Packed_Color(u32(n))
							}
						}
					}
				}
			}
		}
		if tv, has := m["titlebar"]; has {
			if tm, tok := tv.(map[string]plug.Value); tok {
				if bv, bhas := tm["buttons"]; bhas {
					if arr, aok := bv.([]plug.Value); aok {
						set: bit_set[wdg.Titlebar_Button]
						for item in arr {
							if s, sok := item.(string); sok {
								switch s {
								case "minimize": set |= {.Minimize}
								case "maximize": set |= {.Maximize}
								case "close":    set |= {.Close}
								}
							}
						}
						theme.titlebar.buttons = set
					}
				}
			}
		}
	}
	wdg.theme_push(ctx, theme)
	ok, berr := io.call_body(io.user, 1)
	wdg.theme_pop(ctx)
	if !ok { return nil, bind.Error{message = berr} }
	return nil, {}
}

@(private = "file")
h_wdg_current_theme :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	call.io.push_value(call.io.user, bind.to_value(wdg.current_theme(ctx), call.allocator, ctx))
	call.io.ret_count += 1
	return nil, {}
}

@(private)
plug_num :: proc(v: plug.Value) -> (f64, bool) {
	#partial switch x in v {
	case f64: return x, true
	case i64: return f64(x), true
	}
	return 0, false
}


// Shared built-in text filter Host_IO handlers.
filter_digits_handler :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_digits(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

filter_int_handler :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	io.push_bool(io.user, wdg.text_filter_int(old, &buf, nil)); io.ret_count += 1
	return nil, {}
}

filter_decimal_handler :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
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

filter_uppercase_handler :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	io := call.io
	old, _ := io.arg_string(io.user, 0)
	prop, _ := io.arg_string(io.user, 1)
	buf := make([dynamic]u8, len(prop), call.allocator)
	copy(buf[:], transmute([]u8)prop)
	_ = wdg.text_filter_uppercase(old, &buf, nil)
	io.push_string(io.user, string(buf[:])); io.ret_count += 1
	return nil, {}
}

// register registers the complete standard `wdg.*` widget, scope,
// theme, chart, and filter API into `mod` using language-agnostic `bind.Host_IO`.
register :: proc(mod: ^bind.Module) {
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "button", doc = "Standard button.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "variant", type_str = "ButtonVariant?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_button)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "icon", doc = "Lucide vector icon.", params = {{name = "name", type_str = "string"}, {name = "size_dp", type_str = "number?"}, {name = "color", type_str = "PackedColor?"}}}, h_wdg_icon)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "icon_button", doc = "Icon button.", params = {{name = "key", type_str = "Key"}, {name = "icon_name", type_str = "string"}, {name = "opts", type_str = "IconButtonOpts?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_icon_button)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "checkbox", doc = "Checkbox.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "value", type_str = "boolean"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_wdg_checkbox)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "toggle", doc = "Toggle switch.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "value", type_str = "boolean"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_wdg_toggle)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "radio", doc = "Radio button.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "selected", type_str = "boolean"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_radio)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "chip", doc = "Toggleable chip.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "active", type_str = "boolean"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_chip)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "slider", doc = "Horizontal slider.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "number"}, {name = "min", type_str = "number"}, {name = "max", type_str = "number"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_slider)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "number_input", doc = "Numeric stepper/input.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "number"}, {name = "opts", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_number_input)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_input", doc = "Text input with optional on_filter.", params = {{name = "key", type_str = "Key"}, {name = "value", type_str = "string"}, {name = "opts", type_str = "TextInputOpts?"}}, returns = {{name = "r0", type_str = "string"}, {name = "r1", type_str = "boolean"}, {name = "r2", type_str = "boolean"}}}, h_wdg_text_input)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_digits", doc = "Built-in digits text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "boolean"}}}, filter_digits_handler)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_int", doc = "Built-in integer text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "boolean"}}}, filter_int_handler)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_decimal", doc = "Built-in decimal text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}, {name = "max_decimals", type_str = "number?"}}, returns = {{name = "r0", type_str = "boolean"}}}, filter_decimal_handler)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "filter_uppercase", doc = "Built-in uppercase text filter.", params = {{name = "old_text", type_str = "string"}, {name = "proposed", type_str = "string"}}, returns = {{name = "r0", type_str = "string"}}}, filter_uppercase_handler)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text", doc = "Themed text.", params = {{name = "content", type_str = "string"}, {name = "role", type_str = "TextRole?"}, {name = "opts", type_str = "TextOptions?"}}}, h_wdg_text)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "badge", doc = "Status badge.", params = {{name = "content", type_str = "string"}, {name = "tone", type_str = "BadgeTone?"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_badge)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "kbd", doc = "Keyboard shortcut keycap.", params = {{name = "shortcut", type_str = "string"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_kbd)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "kv_row", doc = "Key-value display row.", params = {{name = "key", type_str = "Key"}, {name = "label", type_str = "string"}, {name = "value", type_str = "string"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_kv_row)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "divider", doc = "Horizontal or vertical divider.", params = {{name = "vertical", type_str = "boolean?"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_divider)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "progress", doc = "Linear progress bar.", params = {{name = "key", type_str = "Key"}, {name = "fraction", type_str = "number"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_progress)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "spinner", doc = "Indeterminate spinner.", params = {{name = "key", type_str = "Key"}, {name = "size_dp", type_str = "number?"}, {name = "style", type_str = "{ [string]: any }?"}}}, h_wdg_spinner)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "list_row", doc = "Selectable list row.", params = {{name = "key", type_str = "Key"}, {name = "opts", type_str = "ListRowOpts"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_list_row)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "segmented", doc = "Segmented control.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ SegmentedItem }"}, {name = "selected", type_str = "number", role = .Index}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_segmented)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "tabs", doc = "Tab strip.", params = {{name = "key", type_str = "Key"}, {name = "items", type_str = "{ TabItem }"}, {name = "active", type_str = "number", role = .Index}, {name = "variant", type_str = "TabVariant?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_tabs)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "combo", doc = "Searchable combobox.", params = {{name = "key", type_str = "Key"}, {name = "options", type_str = "{ ComboOption }"}, {name = "selected", type_str = "number", role = .Index}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "boolean"}}}, h_wdg_combo)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "sparkline", doc = "Inline sparkline chart.", params = {{name = "key", type_str = "Key"}, {name = "values", type_str = "{ number }"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_sparkline)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "card", doc = "Card container scope.", params = {{name = "(body", type_str = "() -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()"}}, returns = {{name = "r0", type_str = ")"}}}, h_wdg_card)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "toolbar", doc = "Toolbar scope.", params = {{name = "(body", type_str = "() -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()"}}, returns = {{name = "r0", type_str = ")"}}}, h_wdg_toolbar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "collapsible", doc = "Collapsible disclosure scope.", params = {{name = "key", type_str = "Key"}, {name = "title", type_str = "string"}, {name = "open", type_str = "boolean"}, {name = "body", type_str = "() -> (), style: { [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_collapsible)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "modal", doc = "Modal overlay scope.", params = {{name = "key", type_str = "Key"}, {name = "open", type_str = "boolean"}, {name = "body", type_str = "() -> (), style: { [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_wdg_modal)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "toast_push", doc = "Enqueue a toast notification.", params = {{name = "title", type_str = "string"}, {name = "body", type_str = "string?"}, {name = "tone", type_str = "ToastTone?"}, {name = "ttl_ms", type_str = "number?"}}}, h_wdg_toast_push)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "toasts", doc = "Render active toast queue.", params = {{name = "key", type_str = "Key?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}}}, h_wdg_toasts)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "style_scope", doc = "Push style overrides for body.", params = {{name = "overrides", type_str = "StyleOverrides"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_style_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_font_scope", doc = "Push font override for body.", params = {{name = "font", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_text_font_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_size_scope", doc = "Push font size override for body.", params = {{name = "size_dp", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_text_size_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_color_scope", doc = "Push text color override for body.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_text_color_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_weight_scope", doc = "Push font weight override for body.", params = {{name = "weight", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_text_weight_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "text_slant_scope", doc = "Push font slant override for body.", params = {{name = "slant", type_str = "TextSlant"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_text_slant_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "line_height_scope", doc = "Push line height override for body.", params = {{name = "height_dp", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_line_height_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "letter_spacing_scope", doc = "Push letter spacing override for body.", params = {{name = "spacing", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_letter_spacing_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "hinting_scope", doc = "Push font hinting override for body.", params = {{name = "mode", type_str = "(\"default\" | \"off\" | \"on\")"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_hinting_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "selection_color_scope", doc = "Push selection background color override.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_selection_color_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "selection_text_color_scope", doc = "Push selection text color override.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_selection_text_color_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "background_scope", doc = "Push background color override.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_background_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "border_scope", doc = "Push border color override.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_border_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "border_width_scope", doc = "Push border width override.", params = {{name = "width_dp", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_border_width_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "radius_scope", doc = "Push corner radius override.", params = {{name = "radius_dp", type_str = "number"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_radius_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "caret_color_scope", doc = "Push caret color override.", params = {{name = "color", type_str = "PackedColor"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_caret_color_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "editor_style_scope", doc = "Push code editor style for body.", params = {{name = "style", type_str = "{ [string]: any }"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_editor_style_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_default", doc = "Default theme preset.", returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_default)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_dark", doc = "Dark theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_dark)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_light", doc = "Light theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_light)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_catppuccin_mocha", doc = "Catppuccin Mocha theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_catppuccin_mocha)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_catppuccin_latte", doc = "Catppuccin Latte theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_catppuccin_latte)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_one_dark", doc = "One Dark theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_one_dark)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_one_light", doc = "One Light theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_one_light)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_gruvbox_dark", doc = "Gruvbox Dark theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_gruvbox_dark)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_gruvbox_light", doc = "Gruvbox Light theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_gruvbox_light)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_ayu_dark", doc = "Ayu Dark theme preset.", params = {{name = "fonts", type_str = "ThemeFonts?"}}, returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_theme_ayu_dark)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "theme_scope", doc = "Push a Theme table for body.", params = {{name = "theme", type_str = "Theme"}, {name = "body", type_str = "() -> ()", role = .Scope_Body}}}, h_wdg_theme_scope)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "current_theme", doc = "Active Theme table.", returns = {{name = "r0", type_str = "Theme"}}}, h_wdg_current_theme)
	register_widgets_extra(mod)
	register_extra_widgets(mod)
	register_generated(mod)
}

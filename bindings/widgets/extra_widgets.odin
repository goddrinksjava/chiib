package bindings_widgets

// Language-agnostic bindings for stateful/callback-driven widgets that cannot
// be emitted directly from their raw Odin pointer/proc signatures:
// `wdg.diff_viewer`, `wdg.editor`, `wdg.flame_graph`, `wdg.log_view`,
// `wdg.log_filter_bar`, `wdg.log_detail_pane`, and `wdg.a2ui_surface`.

import bind "chiib:bindings"
import buf "chiib:buffer"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
fnv64_bytes :: proc(s: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(s) {
		h ~= u64(s[i])
		h *= 0x100000001b3
	}
	return h
}

// --- diff_viewer -------------------------------------------------------------

@(private = "file")
h_wdg_diff_viewer :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	old_text, _ := io.arg_string(io.user, 1)
	new_text, _ := io.arg_string(io.user, 2)

	opts: wdg.Diff_Viewer_Opts
	style: wdg.Diff_Viewer_Style
	Mode_Opt :: struct { mode: string }
	mopt: Mode_Opt
	if io.argc > 3 && io.arg_kind(io.user, 3) == .Table {
		_ = bind.host_io_fill_struct(call, 3, &opts)
		_ = bind.host_io_fill_struct(call, 3, &mopt)
	}
	if io.argc > 4 && io.arg_kind(io.user, 4) == .Table {
		_ = bind.host_io_fill_struct(call, 4, &style)
	}

	slot := diff_viewer_state(call.state, k)
	if mopt.mode == "side_by_side" {
		slot.st.mode = .Side_By_Side
	} else if mopt.mode == "unified" {
		slot.st.mode = .Unified
	}
	oh := fnv64_bytes(old_text)
	nh := fnv64_bytes(new_text)
	if !slot.seeded || slot.old_hash != oh || slot.new_hash != nh {
		wdg.diff_viewer_set_texts(&slot.st, old_text, new_text)
		slot.old_hash = oh
		slot.new_hash = nh
		slot.seeded = true
	}

	clicked := wdg.diff_viewer(ctx, k, &slot.st, opts, style, call.loc)
	io.push_i64(io.user, i64(clicked)); io.ret_count += 1
	return nil, {}
}

// --- editor ------------------------------------------------------------------

@(private = "file")
h_wdg_editor :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	text_in, _ := io.arg_string(io.user, 1)

	eo := wdg.editor_style_default(ctx)
	if io.argc > 2 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &eo)
	}

	slot := editor_state(call.state, k)
	th := fnv64_bytes(text_in)
	if !slot.seeded || slot.init_hash != th {
		buf.document_set_text(&slot.st.doc, text_in)
		slot.init_hash = th
		slot.seeded = true
	}

	res := wdg.editor(ctx, k, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
	}, eo, &slot.st, call.loc)

	cur_text := buf.document_slice(&slot.st.doc, 0, buf.document_len(&slot.st.doc))
	if res.changed {
		slot.init_hash = fnv64_bytes(cur_text)
	}
	io.push_string(io.user, cur_text); io.ret_count += 1
	io.push_bool(io.user, res.changed); io.ret_count += 1
	return nil, {}
}

// --- flame_graph -------------------------------------------------------------

@(private = "file")
h_wdg_flame_graph :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }

	sel: i32 = -1
	if io.argc > 1 && io.arg_kind(io.user, 1) == .Number {
		if n, ok := io.arg_i64(io.user, 1); ok { sel = i32(n) }
	}
	opts := wdg.Flame_Graph_Opts{zoomable = true, hover_tooltip = true}
	style: wdg.Flame_Graph_Style
	if io.argc > 2 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &opts)
	}
	if io.argc > 3 && io.arg_kind(io.user, 3) == .Table {
		_ = bind.host_io_fill_struct(call, 3, &style)
	}

	st := flame_graph_state(call.state, k)
	out := wdg.flame_graph(ctx, k, st, ui.prev_tree(ctx), &sel, opts, style, call.loc)
	io.push_i64(io.user, i64(out.hover_span)); io.ret_count += 1
	io.push_i64(io.user, i64(out.selected_span)); io.ret_count += 1
	io.push_i64(io.user, i64(out.zoom_span)); io.ret_count += 1
	return nil, {}
}

// --- log_view / log_filter_bar / log_detail_pane -----------------------------

@(private = "file")
decode_log_lines :: proc(call: ^bind.Call, arg_idx: int) -> []wdg.Log_Line {
	io := call.io
	if arg_idx >= io.argc || io.arg_kind(io.user, arg_idx) != .Table { return nil }
	n, nok := io.arg_array_len(io.user, arg_idx)
	if !nok || n <= 0 { return nil }
	al := ui.frame_allocator(call.ctx)
	out := make([]wdg.Log_Line, n, al)
	for i in 0 ..< n {
		if s, sok := io.arg_array_str(io.user, arg_idx, i); sok {
			out[i].text = s
		} else {
			_ = io.arg_array_fill(io.user, arg_idx, i, call.cache, call.ctx, &out[i], type_info_of(wdg.Log_Line))
		}
	}
	return out
}

@(private = "file")
h_wdg_log_view :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }

	lines := decode_log_lines(call, 1)
	show_ln := true
	if io.argc > 2 && io.arg_kind(io.user, 2) == .Bool {
		if b, ok := io.arg_bool(io.user, 2); ok { show_ln = b }
	}
	style: wdg.Log_View_Style
	if io.argc > 3 && io.arg_kind(io.user, 3) == .Table {
		_ = bind.host_io_fill_struct(call, 3, &style)
	}

	st := log_view_state(call.state, k)
	flt := log_filter_state(call.state, k)
	clicked := wdg.log_view(ctx, k, st, lines, show_ln, style, {}, flt, call.loc)
	io.push_i64(io.user, i64(clicked)); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_log_filter_bar :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	view_key, vkerr := bind.host_io_require_key(io, 1)
	if len(vkerr.message) > 0 { return nil, vkerr }

	opts := wdg.Log_Filter_Opts{show_search = true}
	style: wdg.Log_Filter_Bar_Style
	if io.argc > 2 && io.arg_kind(io.user, 2) == .Table {
		_ = bind.host_io_fill_struct(call, 2, &opts)
	}
	if io.argc > 3 && io.arg_kind(io.user, 3) == .Table {
		_ = bind.host_io_fill_struct(call, 3, &style)
	}

	flt := log_filter_state(call.state, view_key)
	changed := wdg.log_filter_bar(ctx, k, flt, opts, style, call.loc)
	io.push_bool(io.user, changed); io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_log_detail_pane :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	view_key, vkerr := bind.host_io_require_key(io, 1)
	if len(vkerr.message) > 0 { return nil, vkerr }

	lines := decode_log_lines(call, 2)
	opts := wdg.Log_Detail_Opts{show_close = true, show_copy = true}
	style: wdg.Log_Detail_Pane_Style
	if io.argc > 3 && io.arg_kind(io.user, 3) == .Table {
		_ = bind.host_io_fill_struct(call, 3, &opts)
	}
	if io.argc > 4 && io.arg_kind(io.user, 4) == .Table {
		_ = bind.host_io_fill_struct(call, 4, &style)
	}

	st := log_view_state(call.state, view_key)
	flt := log_filter_state(call.state, view_key)
	out := wdg.log_detail_pane(ctx, k, st, flt, lines, opts, style, call.loc)
	io.push_bool(io.user, out.closed); io.ret_count += 1
	io.push_bool(io.user, out.copied); io.ret_count += 1
	return nil, {}
}

// --- a2ui_surface ------------------------------------------------------------

@(private = "file")
h_wdg_a2ui_surface :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	root_id, _ := io.arg_string(io.user, 1)

	surf := a2ui_surface_state(call.state, k)
	surf.root_id = root_id
	if io.argc > 2 && io.arg_kind(io.user, 2) == .Table {
		if n, nok := io.arg_array_len(io.user, 2); nok && n > 0 {
			for i in 0 ..< n {
				comp: wdg.A2UI_Component
				if io.arg_array_fill(io.user, 2, i, call.cache, call.ctx, &comp, type_info_of(wdg.A2UI_Component)) {
					if len(comp.id) > 0 {
						wdg.a2ui_upsert_component(surf, comp)
					}
				}
			}
		}
	}

	actions := wdg.a2ui_surface(ctx, k, surf)
	bind.push_result_io(call, actions)
	return nil, {}
}

@(private = "package")
register_extra_widgets :: proc(mod: ^bind.Module) {
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "diff_viewer", doc = "Virtualized unified or side-by-side line diff viewer.", params = {{name = "key", type_str = "Key"}, {name = "old_text", type_str = "string"}, {name = "new_text", type_str = "string"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}}}, h_wdg_diff_viewer)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "editor", doc = "Multi-line code/text editor with selection, caret, and undo.", params = {{name = "key", type_str = "Key"}, {name = "text", type_str = "string"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "string"}, {name = "r1", type_str = "boolean"}}}, h_wdg_editor)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "flame_graph", doc = "Interactive frame-profile flame graph over the previous frame tree.", params = {{name = "key", type_str = "Key"}, {name = "selected", type_str = "number?"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "number"}, {name = "r2", type_str = "number"}}}, h_wdg_flame_graph)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "log_view", doc = "Virtualized read-only streaming log/code viewer.", params = {{name = "key", type_str = "Key"}, {name = "lines", type_str = "{ any }"}, {name = "show_line_numbers", type_str = "boolean?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "number"}}}, h_wdg_log_view)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "log_filter_bar", doc = "Severity chips, tag pills, and search filter bar bound to a log_view key.", params = {{name = "key", type_str = "Key"}, {name = "view_key", type_str = "Key"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}}}, h_wdg_log_filter_bar)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "log_detail_pane", doc = "Scrollable detail pane for the currently selected line of a log_view.", params = {{name = "key", type_str = "Key"}, {name = "view_key", type_str = "Key"}, {name = "lines", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "style", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "boolean"}, {name = "r1", type_str = "boolean"}}}, h_wdg_log_detail_pane)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "a2ui_surface", doc = "Declarative Agent-to-UI (A2UI) surface renderer; returns frame actions.", params = {{name = "key", type_str = "Key"}, {name = "root_id", type_str = "string"}, {name = "components", type_str = "{ any }"}}, returns = {{name = "r0", type_str = "{ any }"}}}, h_wdg_a2ui_surface)
}

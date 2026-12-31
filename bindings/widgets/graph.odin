package bindings_widgets

// Language-agnostic bindings for the composable Node Graph widget suite
// (`wdg.graph`, `wdg.graph_node`, `wdg.graph_edge`, `wdg.graph_group`,
// `wdg.graph_minimap`, `wdg.graph_controls`, `wdg.graph_overlay`,
// `wdg.graph_auto_layout`, and camera/selection helpers).

import "core:strings"
import bind "chiib:bindings"
import plug "chiib:plugin"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
graph_event_kind_str :: proc(k: wdg.Graph_Event_Kind) -> string {
	switch k {
	case .Node_Selected:          return "node_selected"
	case .Node_Double_Clicked:    return "node_double_clicked"
	case .Node_Moved:             return "node_moved"
	case .Group_Clicked:          return "group_clicked"
	case .Group_Moved:            return "group_moved"
	case .Group_Renamed:          return "group_renamed"
	case .Group_Rename_Cancelled: return "group_rename_cancelled"
	case .Edge_Created:           return "edge_created"
	case .Edge_Selected:          return "edge_selected"
	case .Edge_Delete_Requested:  return "edge_delete_requested"
	case .Wire_Dropped_On_Canvas: return "wire_dropped_on_canvas"
	case .Delete_Requested:       return "delete_requested"
	case .Auto_Layout_Requested:  return "auto_layout_requested"
	case .Canvas_Clicked:         return "canvas_clicked"
	case .Canvas_Double_Clicked:  return "canvas_double_clicked"
	case .Canvas_Right_Clicked:   return "canvas_right_clicked"
	}
	return ""
}

@(private = "file")
h_wdg_graph :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }

	opts: wdg.Graph_Opts
	body_idx := -1
	if io.arg_is_fn(io.user, 1) {
		body_idx = 1
	} else {
		_ = bind.host_io_fill_struct(call, 1, &opts)
		if io.arg_is_fn(io.user, 2) { body_idx = 2 }
	}

	st := graph_state(call.state, k)
	body_ok := true
	body_err := ""
	{
		if wdg.graph_scope(ctx, k, st, opts, call.loc) {
			if body_idx >= 0 {
				body_ok, body_err = io.call_body(io.user, body_idx)
			}
		}
	}
	if !body_ok { return nil, bind.Error{message = body_err} }

	al := ui.frame_allocator(ctx)
	evs := wdg.graph_events(st)
	out := make([]plug.Value, len(evs), al)
	for ev, i in evs {
		m := make(map[string]plug.Value, 12, al)
		m["kind"] = graph_event_kind_str(ev.kind)
		if ev.node_id != 0  { m["node_id"]  = f64(ev.node_id) }
		if ev.port_id != 0  { m["port_id"]  = f64(ev.port_id) }
		if ev.to_node != 0  { m["to_node"]  = f64(ev.to_node) }
		if ev.to_port != 0  { m["to_port"]  = f64(ev.to_port) }
		if ev.edge_id != 0  { m["edge_id"]  = f64(ev.edge_id) }
		if ev.group_id != 0 { m["group_id"] = f64(ev.group_id) }
		m["x"] = f64(ev.world_pos.x)
		m["y"] = f64(ev.world_pos.y)
		m["dx"] = f64(ev.delta.x)
		m["dy"] = f64(ev.delta.y)
		out[i] = m
	}
	io.push_value(io.user, out)
	io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_graph_node :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	nid_f, ok_id := io.arg_f64(io.user, 0)
	if !ok_id || nid_f <= 0 { return nil, bind.Error{message = "wdg.graph_node requires numeric node_id"} }
	x_f, _ := io.arg_f64(io.user, 1)
	y_f, _ := io.arg_f64(io.user, 2)
	pos := [2]f32{f32(x_f), f32(y_f)}

	opts: wdg.Graph_Node_Opts
	body_idx := -1
	if io.arg_is_fn(io.user, 3) {
		body_idx = 3
	} else {
		_ = bind.host_io_fill_struct(call, 3, &opts)
		if io.arg_is_fn(io.user, 4) { body_idx = 4 }
	}

	opened := false
	body_ok := true
	body_err := ""
	{
		if wdg.graph_node_scope(ctx, u64(nid_f), &pos, opts, call.loc) {
			opened = true
			if body_idx >= 0 {
				body_ok, body_err = io.call_body(io.user, body_idx)
			}
		}
	}
	if !body_ok { return nil, bind.Error{message = body_err} }

	io.push_f64(io.user, f64(pos.x)); io.ret_count += 1
	io.push_f64(io.user, f64(pos.y)); io.ret_count += 1
	io.push_bool(io.user, opened);    io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_graph_edge :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	eid, _ := io.arg_f64(io.user, 0)
	fn, _  := io.arg_f64(io.user, 1)
	fp, _  := io.arg_f64(io.user, 2)
	tn, _  := io.arg_f64(io.user, 3)
	tp, _  := io.arg_f64(io.user, 4)
	opts: wdg.Graph_Edge_Opts
	_ = bind.host_io_fill_struct(call, 5, &opts)
	wdg.graph_edge(ctx, u64(eid), u64(fn), u64(fp), u64(tn), u64(tp), opts)
	return nil, {}
}

@(private = "file")
h_wdg_graph_group :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	gid, _ := io.arg_f64(io.user, 0)
	n, _ := io.arg_array_len(io.user, 1)
	members := make([]u64, n, ui.frame_allocator(ctx))
	for i in 0 ..< n {
		if v, ok := io.arg_array_f64(io.user, 1, i); ok {
			members[i] = u64(v)
		}
	}
	opts: wdg.Graph_Group_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	wdg.graph_group(ctx, u64(gid), members, opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_graph_minimap :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	gk, gkerr := bind.host_io_require_key(io, 1)
	if len(gkerr.message) > 0 { return nil, gkerr }
	opts: wdg.Graph_Minimap_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	wdg.graph_minimap(ctx, k, graph_state(call.state, gk), opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_graph_controls :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	gk, gkerr := bind.host_io_require_key(io, 1)
	if len(gkerr.message) > 0 { return nil, gkerr }
	opts: wdg.Graph_Controls_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)
	wdg.graph_controls(ctx, k, graph_state(call.state, gk), opts, call.loc)
	return nil, {}
}

@(private = "file")
h_wdg_graph_overlay :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	k, kerr := bind.host_io_require_key(io, 0)
	if len(kerr.message) > 0 { return nil, kerr }
	xf, _ := io.arg_f64(io.user, 1)
	yf, _ := io.arg_f64(io.user, 2)
	Overlay_Opts :: struct {
		width:  ui.Sizing,
		height: ui.Sizing,
		layer:  ui.Layer,
	}
	o := Overlay_Opts{layer = .Raised}
	body_idx := -1
	if io.arg_is_fn(io.user, 3) {
		body_idx = 3
	} else {
		_ = bind.host_io_fill_struct(call, 3, &o)
		if io.arg_is_fn(io.user, 4) { body_idx = 4 }
	}
	pos := ui.Vec2{ui.Px(f32(xf)), ui.Px(f32(yf))}
	body_ok := true
	body_err := ""
	{
		if wdg.graph_overlay_scope(ctx, k, pos, o.width, o.height, o.layer, call.loc) {
			if body_idx >= 0 {
				body_ok, body_err = io.call_body(io.user, body_idx)
			}
		}
	}
	if !body_ok { return nil, bind.Error{message = body_err} }
	return nil, {}
}

@(private = "file")
h_wdg_graph_fit :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	gk, gkerr := bind.host_io_require_key(call.io, 0)
	if len(gkerr.message) > 0 { return nil, gkerr }
	wdg.graph_fit(graph_state(call.state, gk))
	return nil, {}
}

@(private = "file")
h_wdg_graph_focus_node :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	gk, gkerr := bind.host_io_require_key(call.io, 0)
	if len(gkerr.message) > 0 { return nil, gkerr }
	nid, _ := call.io.arg_f64(call.io.user, 1)
	wdg.graph_focus_node(graph_state(call.state, gk), u64(nid))
	return nil, {}
}

@(private = "file")
h_wdg_graph_clear_selection :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	if _, err := bind.host_io_require_ctx(call); len(err.message) > 0 { return nil, err }
	gk, gkerr := bind.host_io_require_key(call.io, 0)
	if len(gkerr.message) > 0 { return nil, gkerr }
	wdg.graph_clear_selection(graph_state(call.state, gk))
	return nil, {}
}

@(private = "file")
h_wdg_graph_selected_nodes :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	gk, gkerr := bind.host_io_require_key(call.io, 0)
	if len(gkerr.message) > 0 { return nil, gkerr }
	st := graph_state(call.state, gk)
	out := make([]plug.Value, len(st.selected_nodes), ui.frame_allocator(ctx))
	for id, i in st.selected_nodes {
		out[i] = f64(id)
	}
	call.io.push_value(call.io.user, out)
	call.io.ret_count += 1
	return nil, {}
}

@(private = "file")
h_wdg_graph_auto_layout :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	ctx, err := bind.host_io_require_ctx(call)
	if len(err.message) > 0 { return nil, err }
	io := call.io
	al := ui.frame_allocator(ctx)

	nn, _ := io.arg_array_len(io.user, 0)
	lnodes := make([]wdg.Graph_Layout_Node, nn, al)
	for i in 0 ..< nn {
		_ = io.arg_array_fill(io.user, 0, i, call.cache, ctx, &lnodes[i], type_info_of(wdg.Graph_Layout_Node))
	}
	ne, _ := io.arg_array_len(io.user, 1)
	ledges := make([]wdg.Graph_Layout_Edge, ne, al)
	for i in 0 ..< ne {
		_ = io.arg_array_fill(io.user, 1, i, call.cache, ctx, &ledges[i], type_info_of(wdg.Graph_Layout_Edge))
		// Convert 1-based Luau indices to 0-based Odin indices.
		ledges[i].from -= int(io.index_base)
		ledges[i].to -= int(io.index_base)
	}
	opts: wdg.Graph_Layout_Opts
	_ = bind.host_io_fill_struct(call, 2, &opts)

	pos_out := make([][2]f32, nn, al)
	wdg.graph_auto_layout(lnodes, ledges, opts, pos_out)

	res := make([]plug.Value, nn, al)
	for p, i in pos_out {
		m := make(map[string]plug.Value, 2, al)
		m["x"] = f64(p.x)
		m["y"] = f64(p.y)
		res[i] = m
	}
	io.push_value(io.user, res)
	io.ret_count += 1
	return nil, {}
}

@(private)
register_widgets_graph :: proc(mod: ^bind.Module) {
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph", doc = "Interactive node-graph canvas scope; returns frame events.", params = {{name = "key", type_str = "Key"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "body", type_str = "() -> ()"}}, returns = {{name = "r0", type_str = "{ any }"}}}, h_wdg_graph)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_node", doc = "Node card scope inside wdg.graph; returns updated (x, y, visible).", params = {{name = "node_id", type_str = "number"}, {name = "x", type_str = "number"}, {name = "y", type_str = "number"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "body", type_str = "(() -> ())?"}}, returns = {{name = "r0", type_str = "number"}, {name = "r1", type_str = "number"}, {name = "r2", type_str = "boolean"}}}, h_wdg_graph_node)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_edge", doc = "Directed wire between two node ports inside wdg.graph.", params = {{name = "edge_id", type_str = "number"}, {name = "from_node", type_str = "number"}, {name = "from_port", type_str = "number"}, {name = "to_node", type_str = "number"}, {name = "to_port", type_str = "number"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_graph_edge)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_group", doc = "Auto-fitting backdrop group wrapping member node IDs.", params = {{name = "group_id", type_str = "number"}, {name = "member_ids", type_str = "{ number }"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_graph_group)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_minimap", doc = "Standalone opt-in minimap overlay for a graph.", params = {{name = "key", type_str = "Key"}, {name = "graph_key", type_str = "Key"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_graph_minimap)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_controls", doc = "Standalone opt-in camera controls pill for a graph.", params = {{name = "key", type_str = "Key"}, {name = "graph_key", type_str = "Key"}, {name = "opts", type_str = "{ [string]: any }?"}}}, h_wdg_graph_controls)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_overlay", doc = "Floating frosted-glass overlay container above a graph canvas.", params = {{name = "key", type_str = "Key"}, {name = "x", type_str = "number"}, {name = "y", type_str = "number"}, {name = "opts", type_str = "{ [string]: any }?"}, {name = "body", type_str = "() -> ()"}}}, h_wdg_graph_overlay)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_fit", doc = "Schedule fitting the graph camera to all nodes.", params = {{name = "graph_key", type_str = "Key"}}}, h_wdg_graph_fit)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_focus_node", doc = "Center the graph camera on node_id.", params = {{name = "graph_key", type_str = "Key"}, {name = "node_id", type_str = "number"}}}, h_wdg_graph_focus_node)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_clear_selection", doc = "Clear all selected nodes and edges in a graph.", params = {{name = "graph_key", type_str = "Key"}}}, h_wdg_graph_clear_selection)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_selected_nodes", doc = "Return array of currently selected node IDs.", params = {{name = "graph_key", type_str = "Key"}}, returns = {{name = "r0", type_str = "{ number }"}}}, h_wdg_graph_selected_nodes)
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "graph_auto_layout", doc = "Compute cycle-safe layered DAG positions for nodes and edges.", params = {{name = "nodes", type_str = "{ any }"}, {name = "edges", type_str = "{ any }"}, {name = "opts", type_str = "{ [string]: any }?"}}, returns = {{name = "r0", type_str = "{ { x: number, y: number } }"}}}, h_wdg_graph_auto_layout)
}

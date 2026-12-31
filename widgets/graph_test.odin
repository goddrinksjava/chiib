package widgets

import "core:math"
import "core:testing"
import ui "chiib:ui"

@(test)
test_graph_layout_cycle_safe_and_pinned :: proc(t: ^testing.T) {
	nodes := []Graph_Layout_Node{
		{width = 200, height = 60},
		{width = 200, height = 60},
		{width = 200, height = 60, pinned = true, pos = {999, 555}},
	}
	// Include a back-edge 1 -> 0 to verify cycle cutting terminates cleanly.
	edges := []Graph_Layout_Edge{
		{from = 0, to = 1},
		{from = 1, to = 0},
		{from = 1, to = 2},
	}
	out: [3][2]f32
	graph_auto_layout(nodes, edges, {direction = .Left_To_Right, layer_gap = 80, node_gap = 20}, out[:])

	// Cycle-safe layout terminates cleanly with distinct layers, and pinned node 2 keeps its exact position.
	testing.expect(t, out[0].x != out[1].x)
	testing.expect_value(t, out[2], [2]f32{999, 555})

	// Acyclic DAG orders layers strictly left-to-right, with extra group separation.
	dag_edges := []Graph_Layout_Edge{{from = 0, to = 1}, {from = 1, to = 2}}
	dag_nodes := []Graph_Layout_Node{
		{width = 200, height = 60, group_id = 1},
		{width = 200, height = 60, group_id = 1},
		{width = 200, height = 60, group_id = 2},
	}
	dag_out: [3][2]f32
	graph_auto_layout(dag_nodes, dag_edges, {direction = .Left_To_Right, layer_gap = 120, node_gap = 56, group_gap = 64}, dag_out[:])
	testing.expect(t, dag_out[1].x > dag_out[0].x)
	// Gap between layer 1 (group 1) and layer 2 (group 2) includes group_gap (64).
	testing.expect(t, (dag_out[2].x - (dag_out[1].x + 200)) >= 120 + 64 - 0.01)

	// Cycle detection helper.
	testing.expect(t, graph_would_cycle(3, dag_edges, 2, 0))
	testing.expect(t, graph_would_cycle(3, dag_edges, 1, 1))
	testing.expect(t, !graph_would_cycle(3, dag_edges, 0, 2))
}

@(test)
test_graph_view_zoom_about_and_curve_hit :: proc(t: ^testing.T) {
	v := graph_view_default()
	pt := [2]f32{300, 200}
	w_before := graph_view_to_world(v, pt)
	v2 := graph_view_zoom_about(v, pt, 1.5)
	w_after := graph_view_to_world(v2, pt)
	testing.expect(t, math.abs(w_before.x - w_after.x) < 0.01)
	testing.expect(t, math.abs(w_before.y - w_after.y) < 0.01)

	pts: [16][2]f32
	n := graph_bezier_points({0, 0}, {200, 0}, .Left_To_Right, pts[:])
	testing.expect_value(t, n, 16)
	testing.expect(t, graph_point_to_curve_dist({100, 2}, pts[:n]) <= 2.1)
	testing.expect(t, graph_point_to_curve_dist({100, 40}, pts[:n]) >= 39.0)
}

@(test)
test_graph_magnetic_detent_latching :: proc(t: ^testing.T) {
	axis: Graph_Latch_Axis
	cands := []f32{100.0}

	// Approaching 100.0 from 96.0 with +4.0 crosses into latch at 100.0.
	p1, g1, hg1 := graph_latch_step(&axis, 96.0, 4.0, 1.0, cands, 0, 12.0, false)
	testing.expect_value(t, p1, 100.0)
	testing.expect_value(t, g1, 100.0)
	testing.expect(t, hg1)
	testing.expect(t, axis.latched)

	// Small push (+6dp < 12dp resistance) holds cleanly at 100.0.
	p2, _, hg2 := graph_latch_step(&axis, p1, 6.0, 1.0, cands, 0, 12.0, false)
	testing.expect_value(t, p2, 100.0)
	testing.expect(t, hg2)

	// Pushing another +10dp (total 16dp >= 12dp) breaks free smoothly with +4dp overflow.
	p3, _, hg3 := graph_latch_step(&axis, p2, 10.0, 1.0, cands, 0, 12.0, false)
	testing.expect_value(t, p3, 104.0)
	testing.expect(t, !hg3)
	testing.expect(t, !axis.latched)

	// Bypass (Alt held) skips latching completely.
	p4, _, hg4 := graph_latch_step(&axis, 98.0, 2.0, 1.0, cands, 0, 12.0, true)
	testing.expect_value(t, p4, 100.0)
	testing.expect(t, !hg4)
	testing.expect(t, !axis.latched)
}

@(test)
test_graph_widget_headless_frame_zero_leaks :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	st: Graph_State
	graph_state_init(&st)
	defer graph_state_destroy(&st)

	p1 := [2]f32{20, 40}
	p2 := [2]f32{300, 60}
	grp_members := []u64{1, 2}
	ports1 := []Graph_Port_Spec{{id = 2, side = .Right}}
	ports2 := []Graph_Port_Spec{{id = 1, side = .Left}}

	for frame in 0 ..< 2 {
		ui.begin_frame(&ctx, {800, 600}, 1, i64(frame) * 16)
		if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
			graph_group(&ctx, 1, grp_members, {title = "Stage 1"})
			graph_edge(&ctx, 10, 1, 2, 2, 1, {arrow = true, label = "ok"})
			if graph_node_scope(&ctx, 1, &p1, {title = "Source", category = "src", status = .Ok, ports = ports1}) {
				text(&ctx, "body 1")
			}
			if graph_node_scope(&ctx, 2, &p2, {title = "Sink", category = "dst", status = .Running, ports = ports2}) {
				text(&ctx, "body 2")
			}
			graph_minimap(&ctx, ui.key(&ctx, "mm"), &st)
			graph_controls(&ctx, ui.key(&ctx, "ctl"), &st, {show_auto_layout = true})
		}
		ui.end_frame(&ctx)
	}
	testing.expect_value(t, len(st.nodes_prev), 2)
	testing.expect_value(t, len(st.ports_prev), 2)
}

@(test)
test_graph_delete_key_while_hovering_node :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	st: Graph_State
	graph_state_init(&st)
	defer graph_state_destroy(&st)

	p1 := [2]f32{40, 40}
	// Frame 1: lay out canvas and node, select node 1, hover mouse over node 1.
	ui.begin_frame(&ctx, {800, 600}, 1, 0)
	if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
		if graph_node_scope(&ctx, 1, &p1, {title = "Node 1"}) {}
	}
	ui.end_frame(&ctx)
	graph_select_node(&st, 1)

	// Frame 2: mouse hovers directly over node 1 and user presses Delete.
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {80, 60}})
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Delete})
	ui.begin_frame(&ctx, {800, 600}, 1, 16)
	if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
		if graph_node_scope(&ctx, 1, &p1, {title = "Node 1"}) {}
	}
	saw_delete := false
	for ev in graph_events(&st) {
		if ev.kind == .Delete_Requested { saw_delete = true }
	}
	ui.end_frame(&ctx)
	testing.expect(t, saw_delete, "Delete emits Delete_Requested even while hovering over a node")
}

@(test)
test_graph_node_body_child_clickable :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	st: Graph_State
	graph_state_init(&st)
	defer graph_state_destroy(&st)

	p1 := [2]f32{40, 40}
	val := false
	tg_key := ui.key_from(ui.key(&ctx, "g"), "tg_1")

	// Frames 0..1: frame 0 measures canvas viewport; frame 1 lays out node & toggle.
	for f in 0 ..< 2 {
		ui.begin_frame(&ctx, {800, 600}, 1, i64(f) * 16)
		if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
			if graph_node_scope(&ctx, 1, &p1, {title = "Gate"}) {
				_ = toggle(&ctx, tg_key, "Approve", &val)
			}
		}
		ui.end_frame(&ctx)
	}

	// Frame 2: read toggle rect from prev frame and click it.
	ui.begin_frame(&ctx, {800, 600}, 1, 32)
	tr, ok := ui.last_rect(&ctx, tg_key)
	ui.end_frame(&ctx)
	testing.expect(t, ok && tr.w > 0 && tr.h > 0, "toggle laid out inside graph node")
	cx := tr.x + tr.w * 0.5
	cy := tr.y + tr.h * 0.5

	// Re-declare node so prev frame has it, then click on next frame.
	ui.begin_frame(&ctx, {800, 600}, 1, 48)
	if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
		if graph_node_scope(&ctx, 1, &p1, {title = "Gate"}) {
			_ = toggle(&ctx, tg_key, "Approve", &val)
		}
	}
	ui.end_frame(&ctx)

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {cx, cy}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {cx, cy}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {cx, cy}, button = .Left})
	ui.begin_frame(&ctx, {800, 600}, 1, 64)
	if graph_scope(&ctx, ui.key(&ctx, "g"), &st) {
		if graph_node_scope(&ctx, 1, &p1, {title = "Gate"}) {
			_ = toggle(&ctx, tg_key, "Approve", &val)
		}
	}
	ui.end_frame(&ctx)
	testing.expect(t, val, "clicking toggle inside graph_node_scope flips its value")
}

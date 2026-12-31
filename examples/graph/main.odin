package main

// graph — interactive Node Graph showcase built on `chiib:widgets` (`graph_scope`,
// `graph_node_scope`, `graph_edge`, `graph_group`, `graph_minimap`, `graph_controls`,
// `graph_overlay_scope`, magnetic detent latching, and `graph_auto_layout`).
//
// All demo state (nodes, edges, groups, and inline string buffers) lives in a
// single heap-backed virtual arena with fixed-capacity arrays — zero per-entity
// heap allocations, zero stack bloat, and single-shot teardown.

import sa "core:container/small_array"
import "core:fmt"
import "core:math"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import app "chiib:app"
import ui "chiib:ui"
import wdg "chiib:widgets"

MAX_NODES  :: 512
MAX_EDGES  :: 1024
MAX_GROUPS :: 64

Fixed_Str :: struct($N: int) {
	buf: [N]u8,
	len: int,
}

fstr_make :: proc($N: int, s: string) -> (res: Fixed_Str(N)) {
	n := min(len(s), N)
	copy(res.buf[:n], s[:n])
	res.len = n
	return res
}

fstr_set :: proc(dst: ^Fixed_Str($N), s: string) {
	n := min(len(s), N)
	copy(dst.buf[:n], s[:n])
	dst.len = n
}

fstr_get :: proc(s: ^Fixed_Str($N)) -> string {
	return string(s.buf[:s.len])
}

Node_Kind :: enum u8 {
	Trigger,
	Feasibility,
	Consult,
	Scenario,
	Approval,
	Produce,
	Bitacora,
}

Demo_Node :: struct {
	id:        u64,
	kind:      Node_Kind,
	title:     Fixed_Str(64),
	subtitle:  Fixed_Str(64),
	category:  Fixed_Str(24),
	pos:       [2]f32,
	status:    wdg.Graph_Node_Status,
	group_id:  u64,
	approve:   bool,
	dry_run:   bool,
	retries:   i64,
	timeout_s: i64,
	backoff:   i32, // 0 = None, 1 = Linear, 2 = Exp
	latency:   [12]f32,
	progress:  f32,
}

Inspector_State :: struct {
	synced_id:     u64,
	title_input:   wdg.Text_Input_State,
	sub_input:     wdg.Text_Input_State,
	retries_input: wdg.Number_Input_State,
	timeout_input: wdg.Number_Input_State,
}

inspector_destroy :: proc(ins: ^Inspector_State) {
	wdg.text_input_state_destroy(&ins.title_input)
	wdg.text_input_state_destroy(&ins.sub_input)
	wdg.number_input_state_destroy(&ins.retries_input)
	wdg.number_input_state_destroy(&ins.timeout_input)
}

timeout_format :: proc(buf: []u8, raw: i64, decimals: u8, user: rawptr) -> string {
	_, _ = decimals, user
	return fmt.bprintf(buf, "%ds", raw)
}

timeout_parse :: proc(text: string, decimals: u8, user: rawptr) -> (i64, bool) {
	_ = user
	trimmed := strings.trim_space(text)
	trimmed = strings.trim_suffix(trimmed, "s")
	trimmed = strings.trim_space(trimmed)
	return wdg.fixed_parse(trimmed, decimals)
}

backoff_name :: proc(b: i32) -> string {
	switch b {
	case 0: return "none"
	case 1: return "linear"
	case:   return "exp"
	}
}

Demo_Edge :: struct {
	id:        u64,
	from_node: u64,
	from_port: u64,
	to_node:   u64,
	to_port:   u64,
	label:     Fixed_Str(32),
	animated:  bool,
}

Demo_Group :: struct {
	id:    u64,
	title: Fixed_Str(64),
	pal:   int,
}

Quick_Add :: struct {
	open:      bool,
	from_node: u64,
	from_port: u64,
	world_pos: [2]f32,
}

App_State :: struct {
	graph:              wdg.Graph_State,
	nodes:              sa.Small_Array(MAX_NODES, Demo_Node),
	edges:              sa.Small_Array(MAX_EDGES, Demo_Edge),
	groups:             sa.Small_Array(MAX_GROUPS, Demo_Group),
	next_id:            u64,
	grid:               wdg.Graph_Grid_Style,
	edge_style:         wdg.Graph_Edge_Style,
	show_map:           bool,
	theme_idx:          int,
	quick_add:          Quick_Add,
	renaming_group:     u64,
	group_rename_input: wdg.Text_Input_State,
	inspector:          Inspector_State,
}

PORT_IN  :: u64(1)
PORT_OUT :: u64(2)
PORT_ALT :: u64(3)

node_palette_idx :: proc(k: Node_Kind) -> int {
	switch k {
	case .Trigger:     return 0
	case .Feasibility: return 4
	case .Consult:     return 5
	case .Scenario:    return 2
	case .Approval:    return 3
	case .Produce:     return 1
	case .Bitacora:    return 6
	}
	return 0
}

prune_empty_groups :: proc(st: ^App_State) {
	nodes := sa.slice(&st.nodes)
	for i := sa.len(st.groups) - 1; i >= 0; i -= 1 {
		gid := sa.get(st.groups, i).id
		has_member := false
		for n in nodes {
			if n.group_id == gid { has_member = true; break }
		}
		if !has_member {
			sa.ordered_remove(&st.groups, i)
		}
	}
}

delete_selected :: proc(st: ^App_State) {
	if st.graph.selected_edge != 0 {
		edges := sa.slice(&st.edges)
		for ed, i in edges {
			if ed.id == st.graph.selected_edge {
				sa.ordered_remove(&st.edges, i)
				break
			}
		}
	} else {
		for i := sa.len(st.nodes) - 1; i >= 0; i -= 1 {
			nid := sa.get(st.nodes, i).id
			if wdg.graph_is_selected(&st.graph, nid) {
				sa.ordered_remove(&st.nodes, i)
				for j := sa.len(st.edges) - 1; j >= 0; j -= 1 {
					ed := sa.get(st.edges, j)
					if ed.from_node == nid || ed.to_node == nid {
						sa.ordered_remove(&st.edges, j)
					}
				}
			}
		}
		prune_empty_groups(st)
	}
	wdg.graph_clear_selection(&st.graph)
}

seed_demo_graph :: proc(st: ^App_State) {
	wdg.graph_state_init(&st.graph)
	st.show_map = true
	st.grid = .Dots
	st.edge_style = .Bezier
	st.next_id = 100

	sa.append(&st.groups,
		Demo_Group{id = 1, title = fstr_make(64, "Discovery & Validation"), pal = 4},
		Demo_Group{id = 2, title = fstr_make(64, "Provisioning & Audit"), pal = 2},
	)

	sa.append(&st.nodes,
		Demo_Node{
			id = 10, kind = .Trigger,
			title = fstr_make(64, "LAN-to-LAN Order"), subtitle = fstr_make(64, "Webhook · API v2"),
			category = fstr_make(24, "trigger"), pos = {20, 140}, status = .Ok,
			retries = 0, timeout_s = 15, backoff = 0,
			latency = {12, 15, 11, 18, 14, 13, 19, 16, 12, 14, 13, 15},
		},
		Demo_Node{
			id = 11, kind = .Feasibility,
			title = fstr_make(64, "Check Feasibility"), subtitle = fstr_make(64, "4 sites · Fiber L2"),
			category = fstr_make(24, "feasibility"), pos = {280, 76}, status = .Ok, group_id = 1,
			retries = 2, timeout_s = 20, backoff = 1,
			latency = {42, 38, 45, 51, 40, 37, 44, 48, 39, 41, 43, 38},
		},
		Demo_Node{
			id = 12, kind = .Consult,
			title = fstr_make(64, "Consult Inventory"), subtitle = fstr_make(64, "OLT ports & VLANs"),
			category = fstr_make(24, "consult"), pos = {280, 224}, status = .Running, group_id = 1,
			retries = 3, timeout_s = 45, backoff = 2, progress = 0.68,
		},
		Demo_Node{
			id = 13, kind = .Approval,
			title = fstr_make(64, "Operator Approval"), subtitle = fstr_make(64, "Gated write check"),
			category = fstr_make(24, "gate"), pos = {555, 146}, status = .Warn, group_id = 1,
			retries = 0, timeout_s = 300, backoff = 0, approve = true,
		},
		Demo_Node{
			id = 14, kind = .Scenario,
			title = fstr_make(64, "Provision L2 Link"), subtitle = fstr_make(64, "contract 88412 · 1G"),
			category = fstr_make(24, "scenario"), pos = {890, 92}, status = .Running, group_id = 2,
			retries = 3, timeout_s = 60, backoff = 2, progress = 0.42,
		},
		Demo_Node{
			id = 15, kind = .Produce,
			title = fstr_make(64, "Emit Pulsar Event"), subtitle = fstr_make(64, "topic: l2.provisioned"),
			category = fstr_make(24, "produce"), pos = {1160, 82}, status = .Idle, group_id = 2,
			retries = 3, timeout_s = 30, backoff = 2,
		},
		Demo_Node{
			id = 16, kind = .Bitacora,
			title = fstr_make(64, "Write Bitacora"), subtitle = fstr_make(64, "ambiente: prod-mx"),
			category = fstr_make(24, "bitacora"), pos = {1160, 224}, status = .Idle, group_id = 2,
			retries = 2, timeout_s = 30, backoff = 2,
		},
	)

	sa.append(&st.edges,
		Demo_Edge{id = 20, from_node = 10, from_port = PORT_OUT, to_node = 11, to_port = PORT_IN, label = fstr_make(32, "order"), animated = true},
		Demo_Edge{id = 21, from_node = 10, from_port = PORT_OUT, to_node = 12, to_port = PORT_IN, animated = true},
		Demo_Edge{id = 22, from_node = 11, from_port = PORT_OUT, to_node = 13, to_port = PORT_IN, label = fstr_make(32, "ok")},
		Demo_Edge{id = 23, from_node = 12, from_port = PORT_OUT, to_node = 13, to_port = PORT_IN, animated = true},
		Demo_Edge{id = 24, from_node = 13, from_port = PORT_OUT, to_node = 14, to_port = PORT_IN, label = fstr_make(32, "approved"), animated = true},
		Demo_Edge{id = 25, from_node = 14, from_port = PORT_OUT, to_node = 15, to_port = PORT_IN},
		Demo_Edge{id = 26, from_node = 14, from_port = PORT_ALT, to_node = 16, to_port = PORT_IN, label = fstr_make(32, "audit")},
	)

	run_auto_layout(st)
}

run_auto_layout :: proc(st: ^App_State) {
	nodes := sa.slice(&st.nodes)
	edges := sa.slice(&st.edges)
	n := len(nodes)
	if n == 0 { return }
	lnodes := make([]wdg.Graph_Layout_Node, n, context.temp_allocator)
	for nd, i in nodes {
		lnodes[i] = {width = 256, height = 116, group_id = nd.group_id, pos = nd.pos}
	}
	ledges := make([dynamic]wdg.Graph_Layout_Edge, 0, len(edges), context.temp_allocator)
	for ed in edges {
		fi, ti := -1, -1
		for nd, i in nodes {
			if nd.id == ed.from_node { fi = i }
			if nd.id == ed.to_node { ti = i }
		}
		if fi >= 0 && ti >= 0 {
			append(&ledges, wdg.Graph_Layout_Edge{from = fi, to = ti})
		}
	}
	out := make([][2]f32, n, context.temp_allocator)
	wdg.graph_auto_layout(lnodes, ledges[:], {
		direction = .Left_To_Right,
		layer_gap = 128,
		node_gap  = 64,
		group_gap = 72,
	}, out)
	for i in 0 ..< n {
		nodes[i].pos = out[i]
	}
	wdg.graph_fit(&st.graph)
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	st := app.service_get(a, App_State)
	if st == nil { return }
	th: wdg.Theme
	switch st.theme_idx % 3 {
	case 0: th = wdg.theme_catppuccin_mocha()
	case 1: th = wdg.theme_dark()
	case:   th = wdg.theme_light()
	}

	if wdg.theme_scope(ctx, &th) {
		if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fill(), bg = th.colors.surface}) {
			// Sleek top toolbar.
			if ui.row_scope(ctx, ui.Options{
				width    = ui.fill(),
				height   = ui.fixed(ui.dp(ctx, 44)),
				pad      = ui.pad_xy(ui.dp(ctx, 14), ui.dp(ctx, 6)),
				gap      = ui.dp(ctx, 8),
				cross    = .Center,
				bg       = th.colors.surface_raised,
				border   = th.colors.border,
				border_w = 1,
			}) {
				wdg.text(ctx, "Provisioning Pipeline", .Title)
				ui.box(ctx, ui.Options{width = ui.grow()})
				if len(st.graph.selected_nodes) > 0 {
					if wdg.button(ctx, ui.key(ctx, "btn_group"), "Group", .Secondary) {
						if sa.len(st.groups) < MAX_GROUPS {
							st.next_id += 1
							gid := st.next_id
							g := Demo_Group{id = gid, pal = sa.len(st.groups)}
							s := fmt.bprintf(g.title.buf[:], "Group %d", sa.len(st.groups) + 1)
							g.title.len = len(s)
							sa.append(&st.groups, g)
							for &n in sa.slice(&st.nodes) {
								if wdg.graph_is_selected(&st.graph, n.id) {
									n.group_id = gid
								}
							}
							prune_empty_groups(st)
						}
					}
					any_grouped := false
					for n in sa.slice(&st.nodes) {
						if wdg.graph_is_selected(&st.graph, n.id) && n.group_id != 0 {
							any_grouped = true
							break
						}
					}
					if any_grouped {
						if wdg.button(ctx, ui.key(ctx, "btn_ungroup"), "Ungroup", .Ghost) {
							for &n in sa.slice(&st.nodes) {
								if wdg.graph_is_selected(&st.graph, n.id) {
									n.group_id = 0
								}
							}
							prune_empty_groups(st)
						}
					}
				}
				if len(st.graph.selected_nodes) > 0 || st.graph.selected_edge != 0 {
					if wdg.button(ctx, ui.key(ctx, "btn_del"), "Delete", .Danger) {
						delete_selected(st)
					}
				}
				if wdg.button(ctx, ui.key(ctx, "btn_grid"), st.grid == .Dots ? "Grid: Dots" : (st.grid == .Lines ? "Grid: Lines" : "Grid: Crosses"), .Ghost) {
					st.grid = wdg.Graph_Grid_Style((int(st.grid) + 1) % 3)
				}
				if wdg.button(ctx, ui.key(ctx, "btn_edge"), st.edge_style == .Bezier ? "Wires: Bezier" : "Wires: Ortho", .Ghost) {
					st.edge_style = st.edge_style == .Bezier ? .Orthogonal : .Bezier
				}
				if wdg.button(ctx, ui.key(ctx, "btn_map"), st.show_map ? "Minimap: On" : "Minimap: Off", .Ghost) {
					st.show_map = !st.show_map
				}
				if wdg.button(ctx, ui.key(ctx, "btn_theme"), "Theme", .Ghost) {
					st.theme_idx = (st.theme_idx + 1) % 3
				}
			}

			// Main interactive Node Graph canvas.
			if wdg.graph_scope(ctx, ui.key(ctx, "main_graph"), &st.graph, {
				grid          = st.grid,
				smooth_camera = true,
			}) {
				nodes := sa.slice(&st.nodes)
				edges := sa.slice(&st.edges)
				groups := sa.slice(&st.groups)

				// 1. Auto-fitting backdrop groups.
				for &g in groups {
					members := make([dynamic]u64, 0, len(nodes), context.temp_allocator)
					for nd in nodes {
						if nd.group_id == g.id { append(&members, nd.id) }
					}
					wdg.graph_group(ctx, g.id, members[:], {
						title       = fstr_get(&g.title),
						color       = th.colors.chart_palette[g.pal % len(th.colors.chart_palette)],
						title_input = (g.id == st.renaming_group) ? &st.group_rename_input : nil,
					})
				}

				// 2. Edges.
				for &ed in edges {
					wdg.graph_edge(ctx, ed.id, ed.from_node, ed.from_port, ed.to_node, ed.to_port, {
						style    = st.edge_style,
						label    = fstr_get(&ed.label),
						arrow    = true,
						animated = ed.animated,
					})
				}

				// 3. Nodes with arbitrary child widgets inside the card!
				for &n in nodes {
					acc := th.colors.chart_palette[node_palette_idx(n.kind) % len(th.colors.chart_palette)]
					ports_buf: [3]wdg.Graph_Port_Spec
					pn := 0
					if n.kind != .Trigger {
						ports_buf[pn] = {id = PORT_IN, side = .Left, color = acc}
						pn += 1
					}
					if n.kind != .Produce && n.kind != .Bitacora {
						ports_buf[pn] = {id = PORT_OUT, side = .Right, color = acc}
						pn += 1
					}
					if n.kind == .Scenario {
						ports_buf[pn] = {id = PORT_ALT, side = .Right, color = th.colors.chart_palette[6]}
						pn += 1
					}

					if wdg.graph_node_scope(ctx, n.id, &n.pos, {
						title      = fstr_get(&n.title),
						subtitle   = fstr_get(&n.subtitle),
						category   = fstr_get(&n.category),
						width      = 256,
						min_height = 96,
						accent     = acc,
						status     = n.status,
						ports      = ports_buf[:pn],
					}) {
						if st.graph.target_view.zoom >= 0.65 {
							switch n.kind {
							case .Trigger, .Feasibility:
								if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 26))}) {
									wdg.sparkline(ctx, ui.key_from_i(ui.key(ctx, "sp"), "n", n.id), n.latency[:], {
										color      = acc,
										fill_alpha = 0.28,
										stroke_w   = 1.6,
										smooth     = true,
										auto_range = true,
									})
								}
							case .Consult, .Scenario:
								wdg.progress(ctx, ui.key_from_i(ui.key(ctx, "pb"), "n", n.id), n.progress)
								if n.kind == .Scenario {
									pbuf: [48]u8
									pstr := fmt.bprintf(pbuf[:], "%s · %ds · ×%d%s", backoff_name(n.backoff), n.timeout_s, n.retries, n.dry_run ? " · dry" : "")
									wdg.kv_row(ctx, ui.key_from_i(ui.key(ctx, "skv"), "n", n.id), "policy", pstr, {
										fit_key    = true,
										no_wrap    = true,
										mono_key   = true,
										mono_value = true,
									})
								}
							case .Approval:
								_ = wdg.toggle(ctx, ui.key_from_i(ui.key(ctx, "tg"), "n", n.id), "Approval gate", &n.approve)
							case .Produce, .Bitacora:
								rbuf: [48]u8
								rstr := fmt.bprintf(rbuf[:], "%s · %ds (×%d)", backoff_name(n.backoff), n.timeout_s, n.retries)
								wdg.kv_row(ctx, ui.key_from_i(ui.key(ctx, "kv"), "n", n.id), "retry", rstr, {
									fit_key    = true,
									no_wrap    = true,
									mono_key   = true,
									mono_value = true,
								})
							}
						}
					}
				}

				// 4. Standalone opt-in Minimap & Controls.
				if st.show_map {
					wdg.graph_minimap(ctx, ui.key(ctx, "minimap"), &st.graph, {corner = .Bottom_Right})
				}
				wdg.graph_controls(ctx, ui.key(ctx, "controls"), &st.graph, {
					corner           = .Bottom_Left,
					show_auto_layout = true,
				})

				// 5. Studio-style floating Node Inspector (top-right when a single node is selected).
				if len(st.graph.selected_nodes) == 1 && st.graph.viewport.x > 1 {
					sel_id := st.graph.selected_nodes[0]
					sel_node: ^Demo_Node = nil
					for &nd in nodes {
						if nd.id == sel_id { sel_node = &nd; break }
					}
					if sel_node != nil {
						if st.inspector.synced_id != sel_id {
							st.inspector.synced_id = sel_id
							clear(&st.inspector.title_input.text)
							for b in transmute([]u8)fstr_get(&sel_node.title) { append(&st.inspector.title_input.text, b) }
							clear(&st.inspector.sub_input.text)
							for b in transmute([]u8)fstr_get(&sel_node.subtitle) { append(&st.inspector.sub_input.text, b) }
						}
						acc := th.colors.chart_palette[node_palette_idx(sel_node.kind) % len(th.colors.chart_palette)]
						ins_k := ui.key(ctx, "node_inspector")
						if ui.hovered(ctx, ins_k) { st.graph.overlay_hit = true }
						iw := ui.dp(ctx, 304)
						im := ui.dp(ctx, 14)
						ipos := ui.Vec2{ui.Px(st.graph.viewport.x) - iw - im, im}
						if ui.column_scope(ctx, ui.Options{
							key         = ins_k,
							width       = ui.fixed(iw),
							height      = ui.fit(),
							cross       = .Stretch,
							fixed_pos   = ipos,
							clip        = .Local,
							bg          = th.colors.surface,
							border      = th.colors.border_raised,
							border_w    = 1,
							radius      = ui.dp(ctx, th.shapes.radius_l),
							shadow      = ui.rgba(0, 0, 0, 115),
							shadow_blur = ui.dp(ctx, 20),
							shadow_dy   = ui.dp(ctx, 6),
							clickable   = true,
							layer       = .Raised,
							z           = 4,
						}) {
							// Accent top bar tying the inspector visually to the selected card.
							ui.box(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 3)), bg = acc, hit = .Ignore})

							// Tinted header band.
							if ui.row_scope(ctx, ui.Options{
								width  = ui.fill(),
								height = ui.fit(),
								pad    = ui.pad_xy(ui.dp(ctx, 12), ui.dp(ctx, 10)),
								gap    = ui.dp(ctx, 8),
								cross  = .Center,
								bg     = wdg.with_alpha(acc, 24),
							}) {
								if ui.row_scope(ctx, ui.Options{
									width  = ui.fit(),
									height = ui.fit(),
									pad    = ui.pad_xy(ui.dp(ctx, 6), ui.dp(ctx, 2)),
									bg     = wdg.with_alpha(acc, 56),
									radius = ui.dp(ctx, 4),
								}) {
									ui.label(ctx, fstr_get(&sel_node.category), ui.Options{
										font_size  = ui.dp(ctx, 10),
										text_color = th.colors.on_surface,
										wrap       = .None,
									})
								}
								ui.label(ctx, fstr_get(&sel_node.title), ui.Options{
									width      = ui.grow(),
									font_size  = ui.dp(ctx, 13),
									text_color = th.colors.on_surface,
									wrap       = .None,
									ellipsize  = true,
								})
								if wdg.button(ctx, ui.key(ctx, "ins_close"), "×", .Ghost) {
									wdg.graph_clear_selection(&st.graph)
								}
							}

							// Sectioned body with distinct raised sub-cards.
							if ui.column_scope(ctx, ui.Options{
								width  = ui.fill(),
								height = ui.fit(),
								cross  = .Stretch,
								pad    = ui.pad_all(ui.dp(ctx, 10)),
								gap    = ui.dp(ctx, 10),
							}) {
								card_opts := ui.Options{
									width    = ui.fill(),
									height   = ui.fit(),
									cross    = .Stretch,
									pad      = ui.pad_all(ui.dp(ctx, 10)),
									gap      = ui.dp(ctx, 7),
									bg       = th.colors.surface_raised,
									border   = th.colors.border,
									border_w = 1,
									radius   = ui.dp(ctx, th.shapes.radius_m),
								}

								// Card 1: Identity & live status.
								if ui.column_scope(ctx, card_opts) {
									ui.label(ctx, "IDENTITY", ui.Options{
										font_size      = ui.dp(ctx, 10),
										letter_spacing = 0.8,
										text_color     = th.colors.on_surface_faint,
										wrap           = .None,
									})
									tr := wdg.text_input(ctx, ui.key(ctx, "ins_title"), ui.Options{
										width  = ui.fill(),
										height = ui.fixed(ui.dp(ctx, 28)),
									}, {max_len = 64, placeholder = "Node title"}, &st.inspector.title_input)
									if tr.changed {
										fstr_set(&sel_node.title, string(st.inspector.title_input.text[:]))
									}
									sr := wdg.text_input(ctx, ui.key(ctx, "ins_sub"), ui.Options{
										width  = ui.fill(),
										height = ui.fixed(ui.dp(ctx, 28)),
									}, {max_len = 64, placeholder = "Subtitle / metadata"}, &st.inspector.sub_input)
									if sr.changed {
										fstr_set(&sel_node.subtitle, string(st.inspector.sub_input.text[:]))
									}
									status_items := [?]wdg.Segmented_Item{
										{label = "Idle", dot_color = th.colors.on_surface_faint},
										{label = "Run",  dot_color = th.colors.chart_palette[0]},
										{label = "Ok",   dot_color = th.colors.chart_palette[2]},
										{label = "Warn", dot_color = th.colors.chart_palette[3]},
										{label = "Err",  dot_color = th.colors.chart_palette[1]},
									}
									cur_st := max(i32(sel_node.status) - 1, 0)
									if wdg.segmented_control(ctx, ui.key(ctx, "ins_status"), status_items[:], &cur_st) {
										sel_node.status = wdg.Graph_Node_Status(cur_st + 1)
									}
								}

								// Card 2: Execution policy (backoff, retries, timeout, dry-run).
								if ui.column_scope(ctx, card_opts) {
									ui.label(ctx, "EXECUTION POLICY", ui.Options{
										font_size      = ui.dp(ctx, 10),
										letter_spacing = 0.8,
										text_color     = th.colors.on_surface_faint,
										wrap           = .None,
									})
									backoff_items := [?]wdg.Segmented_Item{
										{label = "None"},
										{label = "Linear"},
										{label = "Exponential"},
									}
									_ = wdg.segmented_control(ctx, ui.key(ctx, "ins_backoff"), backoff_items[:], &sel_node.backoff)

									if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8)}) {
										if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 3)}) {
											wdg.text(ctx, "Retries", .Caption)
											_ = wdg.number_input_fixed(ctx, ui.key(ctx, "ins_retries"), &sel_node.retries, &st.inspector.retries_input, {
												decimals = 0, has_min = true, min_val = 0, has_max = true, max_val = 10,
												step = 1, speed = 0.2, latch_step = 1, sem_label = "Retries",
											})
										}
										if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 3)}) {
											wdg.text(ctx, "Timeout", .Caption)
											_ = wdg.number_input_fixed(ctx, ui.key(ctx, "ins_timeout"), &sel_node.timeout_s, &st.inspector.timeout_input, {
												decimals = 0, has_min = true, min_val = 5, has_max = true, max_val = 300,
												step = 5, speed = 1.0, latch_step = 15,
												format_proc = timeout_format, parse_proc = timeout_parse,
												sem_label = "Timeout seconds",
											})
										}
									}
									_ = wdg.toggle(ctx, ui.key(ctx, "ins_dry"), "Dry-run mode (no side effects)", &sel_node.dry_run)
								}

								// Card 3: Kind-specific runtime / telemetry controls.
								if ui.column_scope(ctx, card_opts) {
									ui.label(ctx, "RUNTIME", ui.Options{
										font_size      = ui.dp(ctx, 10),
										letter_spacing = 0.8,
										text_color     = th.colors.on_surface_faint,
										wrap           = .None,
									})
									switch sel_node.kind {
									case .Trigger, .Feasibility:
										if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 34))}) {
											wdg.sparkline(ctx, ui.key(ctx, "ins_sp"), sel_node.latency[:], {
												color = acc, fill_alpha = 0.3, stroke_w = 1.8, smooth = true, auto_range = true,
											})
										}
										if wdg.button(ctx, ui.key(ctx, "ins_spike"), "Inject Latency Spike", .Secondary) {
											for i in 0 ..< len(sel_node.latency) - 1 {
												sel_node.latency[i] = sel_node.latency[i + 1]
											}
											sel_node.latency[len(sel_node.latency) - 1] = sel_node.latency[len(sel_node.latency) - 2] > 70 ? 22 : 92
										}
									case .Consult, .Scenario:
										if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), cross = .Center}) {
											wdg.text(ctx, "Completion", .Caption)
											ui.box(ctx, ui.Options{width = ui.grow()})
											pbuf: [16]u8
											ui.label(ctx, fmt.bprintf(pbuf[:], "%d%%", int(math.round(sel_node.progress * 100))), ui.Options{
												font_size  = ui.dp(ctx, 12),
												text_color = acc,
												wrap       = .None,
											})
										}
										_ = wdg.slider(ctx, ui.key(ctx, "ins_prog"), &sel_node.progress, {min = 0, max = 1})
									case .Approval:
										_ = wdg.toggle(ctx, ui.key(ctx, "ins_approve"), "Require operator approval", &sel_node.approve)
									case .Produce, .Bitacora:
										ebuf: [48]u8
										estr := fmt.bprintf(ebuf[:], "%s · %ds · ×%d%s", backoff_name(sel_node.backoff), sel_node.timeout_s, sel_node.retries, sel_node.dry_run ? " · dry" : "")
										wdg.kv_row(ctx, ui.key(ctx, "ins_eff"), "effective", estr, {
											fit_key = true, no_wrap = true, mono_key = true, mono_value = true,
										})
									}
								}
							}

							// Footer action bar separated by top hairline.
							ui.box(ctx, ui.Options{width = ui.fill(), height = ui.fixed(1), bg = th.colors.border, hit = .Ignore})
							if ui.row_scope(ctx, ui.Options{
								width  = ui.fill(),
								height = ui.fit(),
								pad    = ui.pad_xy(ui.dp(ctx, 10), ui.dp(ctx, 8)),
								gap    = ui.dp(ctx, 8),
								cross  = .Center,
								bg     = th.colors.surface_raised,
							}) {
								if wdg.button(ctx, ui.key(ctx, "ins_focus"), "Center View", .Secondary) {
									wdg.graph_focus_node(&st.graph, sel_id)
								}
								ui.box(ctx, ui.Options{width = ui.grow()})
								if wdg.button(ctx, ui.key(ctx, "ins_del"), "Delete", .Danger) {
									delete_selected(st)
								}
							}
						}
					}
				} else {
					st.inspector.synced_id = 0
				}

				// 6. Empty-canvas hint when all nodes have been deleted.
				if sa.len(st.nodes) == 0 && !st.quick_add.open && st.graph.viewport.x > 1 {
					ew := ui.dp(ctx, 250)
					eh := ui.dp(ctx, 56)
					epos := ui.Vec2{
						ui.Px(st.graph.viewport.x * 0.5) - ew * 0.5,
						ui.Px(st.graph.viewport.y * 0.5) - eh * 0.5,
					}
					if wdg.graph_overlay_scope(ctx, ui.key(ctx, "empty_canvas"), epos, ui.fixed(ew)) {
						wdg.text(ctx, "No nodes in graph", .Title)
						wdg.text(ctx, "Right-click canvas to add a node.", .Caption)
					}
				}

				// 6. Drop-wire-on-canvas / right-click quick-add popup!
				if st.quick_add.open {
					sp := wdg.graph_view_to_screen(st.graph.view, st.quick_add.world_pos)
					if wdg.graph_overlay_scope(ctx, ui.key(ctx, "quick_add"), {ui.Px(sp.x), ui.Px(sp.y)}, ui.fixed(ui.dp(ctx, 188))) {
						wdg.text(ctx, st.quick_add.from_node != 0 ? "Add & Connect Node" : "Add Node", .Caption)
						add_kinds := [?]struct { label: string, kind: Node_Kind, cat: string }{
							{"Feasibility Check", .Feasibility, "feasibility"},
							{"Consult Inventory", .Consult,     "consult"},
							{"Operator Gate",     .Approval,    "gate"},
							{"Scenario Step",     .Scenario,    "scenario"},
							{"Bitacora Log",      .Bitacora,    "bitacora"},
						}
						for ak, i in add_kinds {
							if wdg.button(ctx, ui.key_from_i(ui.key(ctx, "qa_btn"), "k", u64(i)), ak.label, .Ghost) {
								if sa.len(st.nodes) < MAX_NODES {
									st.next_id += 1
									nid := st.next_id
									sub := st.quick_add.from_node != 0 ? "Added from wire" : "New node"
									sa.append(&st.nodes, Demo_Node{
										id        = nid,
										kind      = ak.kind,
										title     = fstr_make(64, ak.label),
										subtitle  = fstr_make(64, sub),
										category  = fstr_make(24, ak.cat),
										pos       = st.quick_add.world_pos,
										status    = .Idle,
										retries   = 3,
										timeout_s = 30,
										backoff   = 2,
										progress  = 0.25,
									})
									if st.quick_add.from_node != 0 && sa.len(st.edges) < MAX_EDGES {
										st.next_id += 1
										sa.append(&st.edges, Demo_Edge{
											id        = st.next_id,
											from_node = st.quick_add.from_node,
											from_port = st.quick_add.from_port,
											to_node   = nid,
											to_port   = PORT_IN,
											animated  = true,
										})
									}
								}
								st.quick_add.open = false
							}
						}
						if wdg.button(ctx, ui.key(ctx, "qa_cancel"), "Cancel", .Ghost) {
							st.quick_add.open = false
						}
					}
				}
			}

			// Dismiss quick-add popup on Escape.
			if st.quick_add.open {
				for ev in ctx.events {
					if ev.kind == .Key && ev.code == .Escape {
						st.quick_add.open = false
					}
				}
			}

			// Handle graph events emitted this frame.
			for ev in wdg.graph_events(&st.graph) {
				#partial switch ev.kind {
				case .Canvas_Clicked, .Node_Selected, .Edge_Selected:
					st.quick_add.open = false
				case .Group_Clicked:
					for &g in sa.slice(&st.groups) {
						if g.id == ev.group_id {
							clear(&st.group_rename_input.text)
							cur_t := fstr_get(&g.title)
							for b in transmute([]u8)cur_t {
								append(&st.group_rename_input.text, b)
							}
							st.renaming_group = ev.group_id
							break
						}
					}
				case .Group_Renamed:
					trimmed := strings.trim_space(string(st.group_rename_input.text[:]))
					if len(trimmed) > 0 {
						for &g in sa.slice(&st.groups) {
							if g.id == ev.group_id {
								fstr_set(&g.title, trimmed)
								break
							}
						}
					}
					st.renaming_group = 0
				case .Group_Rename_Cancelled:
					st.renaming_group = 0
				case .Group_Moved:
					for &n in sa.slice(&st.nodes) {
						if n.group_id == ev.group_id {
							n.pos.x += ev.delta.x
							n.pos.y += ev.delta.y
						}
					}
				case .Edge_Created:
					dup := false
					for ed in sa.slice(&st.edges) {
						if ed.from_node == ev.node_id && ed.to_node == ev.to_node { dup = true; break }
					}
					if !dup && sa.len(st.edges) < MAX_EDGES {
						st.next_id += 1
						sa.append(&st.edges, Demo_Edge{
							id        = st.next_id,
							from_node = ev.node_id,
							from_port = ev.port_id,
							to_node   = ev.to_node,
							to_port   = ev.to_port,
							animated  = true,
						})
					}
				case .Edge_Delete_Requested:
					for ed, i in sa.slice(&st.edges) {
						if ed.id == ev.edge_id { sa.ordered_remove(&st.edges, i); break }
					}
				case .Wire_Dropped_On_Canvas:
					st.quick_add = Quick_Add{
						open      = true,
						from_node = ev.node_id,
						from_port = ev.port_id,
						world_pos = ev.world_pos,
					}
				case .Canvas_Double_Clicked, .Canvas_Right_Clicked:
					st.quick_add = Quick_Add{
						open      = true,
						world_pos = ev.world_pos,
					}
				case .Delete_Requested:
					delete_selected(st)
				case .Auto_Layout_Requested:
					run_auto_layout(st)
				}
			}
		}
	}
}

main :: proc() {
	// Allocate the entire fixed-capacity demo state on the heap in one virtual
	// arena (zero stack bloat, zero per-entity heap allocations).
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena); err != .None {
		fmt.eprintln("graph demo arena init failed:", err)
		os.exit(1)
	}
	defer vmem.arena_destroy(&arena)

	st := new(App_State, vmem.arena_allocator(&arena))
	seed_demo_graph(st)
	defer {
		wdg.graph_state_destroy(&st.graph)
		wdg.text_input_state_destroy(&st.group_rename_input)
		inspector_destroy(&st.inspector)
	}

	a: app.Context
	app.init(&a, {build = build})
	app.service_set(&a, st)

	if err := app.run(&a, {
		title  = "chiib — Node Graph Showcase",
		width  = 1360,
		height = 820,
	}); err != .None {
		fmt.eprintln("graph demo error:", err)
		os.exit(1)
	}
}

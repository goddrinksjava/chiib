package widgets

// Composable Node Graph widget suite matching the visual polish of `chart_*`:
// zoom-adaptive dot/grid canvas, elevated themed node cards supporting
// arbitrary child widgets (icons, images, sparklines, inline editors, KV rows),
// multi-port sockets, glowing cubic-Bezier/orthogonal wires with animated flow,
// magnetic detent latching with alignment guides, marquee multi-select,
// backdrop groups, and standalone opt-in frosted-glass minimap & controls.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"

// Graph_Grid_Style selects the canvas background pattern.
Graph_Grid_Style :: enum u8 {
	Dots,
	Lines,
	Crosses,
	None,
}

// Graph_Edge_Style selects how edges route between ports.
Graph_Edge_Style :: enum u8 {
	Bezier,
	Orthogonal,
}

// Graph_Port_Side selects which edge of a node card a port sits on.
Graph_Port_Side :: enum u8 {
	Left,
	Right,
	Top,
	Bottom,
}

// Graph_Node_Status renders a live status indicator dot in the node header.
Graph_Node_Status :: enum u8 {
	None,
	Idle,
	Running,
	Ok,
	Warn,
	Error,
}

// Graph_Corner positions standalone floating overlays (`graph_minimap`, `graph_controls`).
Graph_Corner :: enum u8 {
	Bottom_Right,
	Bottom_Left,
	Top_Right,
	Top_Left,
}

// Graph_Port_Spec describes one connection socket on a node.
Graph_Port_Spec :: struct {
	id:    u64,             // unique port id within the node
	label: string,          // optional label rendered inside the card next to the port
	side:  Graph_Port_Side, // .Left (input), .Right (output), .Top, .Bottom
	color: ui.Packed_Color, // 0 -> accent/theme default
}

// Graph_Style configures colors, radii, typography, and frosted-glass overlays.
Graph_Style :: struct {
	bg:                   ui.Packed_Color,
	grid_minor:           ui.Packed_Color,
	grid_major:           ui.Packed_Color,
	border:               ui.Packed_Color,
	node_bg:              ui.Packed_Color,
	node_header_bg:       ui.Packed_Color,
	node_border:          ui.Packed_Color,
	node_border_hover:    ui.Packed_Color,
	node_border_selected: ui.Packed_Color,
	text:                 ui.Packed_Color,
	text_dim:             ui.Packed_Color,
	edge_default:         ui.Packed_Color,
	edge_selected:        ui.Packed_Color,
	guide:                ui.Packed_Color,
	marquee_fill:         ui.Packed_Color,
	marquee_border:       ui.Packed_Color,
	overlay_bg:           ui.Packed_Color,
	overlay_border:       ui.Packed_Color,
	overlay_blur:         ui.Px,
	overlay_noise:        f32,
	palette:              [8]ui.Packed_Color,
	font:                 t.Font_Id,
	mono_font:            t.Font_Id,
	radius:               ui.Px,
	node_radius:          ui.Px,
	border_w:             ui.Px,
}

// graph_style_themed derives a Graph_Style from `theme`, matching `chart_style_themed`.
graph_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Graph_Style {
	c := theme.colors
	ov_bg, ov_blur := overlay_surface_style(ctx, theme, c.surface_raised)
	return Graph_Style{
		bg                   = c.surface,
		grid_minor           = with_alpha(c.border, 120),
		grid_major           = with_alpha(c.border_raised, 190),
		border               = c.border,
		node_bg              = c.surface_raised,
		node_header_bg       = c.surface_hover,
		node_border          = c.border_raised,
		node_border_hover    = with_alpha(c.accent, 180),
		node_border_selected = c.accent,
		text                 = c.on_surface,
		text_dim             = c.on_surface_dim,
		edge_default         = with_alpha(c.on_surface_faint, 185),
		edge_selected        = c.accent,
		guide                = with_alpha(c.accent, 210),
		marquee_fill         = with_alpha(c.accent, 36),
		marquee_border       = with_alpha(c.accent, 210),
		overlay_bg           = ov_bg,
		overlay_border       = c.border_raised,
		overlay_blur         = ov_blur,
		overlay_noise        = overlay_surface_noise(theme),
		palette              = c.chart_palette,
		font                 = theme.fonts.body,
		mono_font            = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
		radius               = ui.dp(ctx, theme.shapes.radius_l),
		node_radius          = ui.dp(ctx, theme.shapes.radius_m),
		border_w             = ui.dp(ctx, theme.shapes.border_w),
	}
}

// graph_style_default resolves a Graph_Style from the active theme scope.
graph_style_default :: proc(ctx: ^ui.Context) -> Graph_Style {
	return graph_style_themed(ctx, current_theme_ptr(ctx))
}

@(private = "file")
resolve_graph_style :: proc(ctx: ^ui.Context, style: Graph_Style) -> Graph_Style {
	return merge_style(style, graph_style_default(ctx))
}

// Graph_Event_Kind classifies user interactions emitted by `graph_scope`.
Graph_Event_Kind :: enum u8 {
	Node_Selected,
	Node_Double_Clicked,
	Node_Moved,
	Group_Clicked,
	Group_Moved,
	Group_Renamed,
	Group_Rename_Cancelled,
	Edge_Created,
	Edge_Selected,
	Edge_Delete_Requested,
	Wire_Dropped_On_Canvas,
	Delete_Requested,
	Auto_Layout_Requested,
	Canvas_Clicked,
	Canvas_Double_Clicked,
	Canvas_Right_Clicked,
}

// Graph_Event reports one interaction from the current frame. Read via
// `graph_events(&state)`.
Graph_Event :: struct {
	kind:      Graph_Event_Kind,
	node_id:   u64,
	port_id:   u64,
	to_node:   u64,
	to_port:   u64,
	edge_id:   u64,
	group_id:  u64,
	world_pos: [2]f32,
	delta:     [2]f32,
}

// Graph_Opts configures `graph_scope`.
Graph_Opts :: struct {
	grid:                 Graph_Grid_Style,
	grid_step:            f32,  // world units between dots/lines (<= 0 -> 24)
	direction:            Graph_Direction,
	min_zoom:             f32,  // <= 0 -> 0.2
	max_zoom:             f32,  // <= 0 -> 2.5
	smooth_camera:        bool, // ease pan/zoom (false = instant 1:1, true = smooth decay)
	// Magnetic detent latching during node drag (mirrors `number_input`):
	latch_alignment:      bool, // latch to neighbor edges/centers (default true when latch_resistance_dp >= 0)
	disable_latch:        bool, // disable all magnetic latching
	latch_grid:           f32,  // optional world-unit grid detent spacing (<= 0 -> alignment only)
	latch_resistance_dp:  f32,  // logical dp push to break latch (<= 0 -> 11.0)
	latch_max_distance:   f32,  // max world edge-to-edge distance for latch targets (<= 0 -> 320)
	latch_bypass_mods:    u32,  // modifier mask bypassing latch (0 -> ui.Mods_Alt)
	axis_lock_mods:       u32,  // modifier mask locking drag to X or Y axis (0 -> ui.Mods_Shift)
	read_only:            bool, // disallow dragging, wiring, and delete shortcuts
	tab_navigable:        bool, // include graph nodes/controls in Tab focus order (default false)
	width:                ui.Sizing,
	height:               ui.Sizing,
	style:                Graph_Style,
}

// Graph_Node_Opts configures one node declared via `graph_node_scope`.
Graph_Node_Opts :: struct {
	title:        string,
	subtitle:     string,
	category:     string,
	width:        f32,             // world units at zoom 1 (<= 0 -> 220)
	min_height:   f32,             // minimum height in world units (<= 0 -> 72)
	accent:       ui.Packed_Color, // 0 -> theme accent / palette
	status:       Graph_Node_Status,
	ports:        []Graph_Port_Spec,
	draggable:    Maybe(bool), // default true (unless graph is read_only)
	hide_header:  bool,        // render body-only card without default header
}

// Graph_Edge_Opts configures one edge declared via `graph_edge`.
Graph_Edge_Opts :: struct {
	style:    Graph_Edge_Style,
	color:    ui.Packed_Color, // 0 -> style.edge_default (or source port color)
	width:    f32,             // logical px at zoom 1 (<= 0 -> 2.25)
	label:    string,          // optional pill badge at curve midpoint
	arrow:    bool,            // draw directional arrowhead at target port
	animated: bool,            // draw animated flow pulse dots along the edge
}

// Graph_Group_Opts configures an auto-fitting backdrop frame declared via `graph_group`.
Graph_Group_Opts :: struct {
	title:       string,
	color:       ui.Packed_Color, // 0 -> style.palette[0]
	padding:     f32,             // world units around member nodes (<= 0 -> 24)
	draggable:   Maybe(bool),     // default true
	title_input: ^Text_Input_State, // non-nil -> render inline title rename editor in header
}

// Graph_Minimap_Opts configures standalone `graph_minimap`.
Graph_Minimap_Opts :: struct {
	corner: Graph_Corner,
	width:  f32, // logical dp (<= 0 -> 176)
	height: f32, // logical dp (<= 0 -> 116)
	margin: f32, // logical dp from canvas edge (<= 0 -> 14)
}

// Graph_Controls_Opts configures standalone `graph_controls`.
Graph_Controls_Opts :: struct {
	corner:           Graph_Corner,
	margin:           f32,  // logical dp from canvas edge (<= 0 -> 14)
	show_auto_layout: bool, // include an "Auto" layout button emitting Auto_Layout_Requested
}

@(private = "file")
Graph_Group_Record :: struct {
	id:   u64,
	pos:  [2]f32,
	size: [2]f32,
}

@(private = "file")
Graph_Guide_Line :: struct {
	coord: f32, // world x (vertical guide) or world y (horizontal guide)
	span0: f32, // perpendicular world start
	span1: f32, // perpendicular world end
}

@(private = "file")
Graph_Gap_Guide :: struct {
	axis_x: bool, // true = horizontal gap between left/right boxes; false = vertical gap
	start:  f32,  // world start along axis
	end:    f32,  // world end along axis
	cross:  f32,  // world coordinate on perpendicular axis
	gap:    f32,  // world gap distance
}

@(private = "file")
Graph_Latch_Pair :: struct {
	snap:  f32,
	guide: f32,
	span0: f32,
	span1: f32,
}

@(private = "file")
Graph_Gap_Cand :: struct {
	snap:   f32,
	guide1: Graph_Gap_Guide,
	guide2: Graph_Gap_Guide,
}

@(private = "file")
Graph_Peer_Rect :: struct {
	pos:       [2]f32,
	size:      [2]f32,
	perp_dist: f32,
}

@(private = "file")
graph_rect_edge_dist :: proc(a_pos, a_size, b_pos, b_size: [2]f32) -> f32 {
	dx: f32 = 0
	if a_pos.x + a_size.x < b_pos.x {
		dx = b_pos.x - (a_pos.x + a_size.x)
	} else if b_pos.x + b_size.x < a_pos.x {
		dx = a_pos.x - (b_pos.x + b_size.x)
	}
	dy: f32 = 0
	if a_pos.y + a_size.y < b_pos.y {
		dy = b_pos.y - (a_pos.y + a_size.y)
	} else if b_pos.y + b_size.y < a_pos.y {
		dy = a_pos.y - (b_pos.y + b_size.y)
	}
	return math.sqrt(dx*dx + dy*dy)
}

@(private = "file")
graph_overlap_mid :: proc(a0, a1, b0, b1: f32) -> f32 {
	lo := max(a0, b0)
	hi := min(a1, b1)
	if lo <= hi { return (lo + hi) * 0.5 }
	return ((a0 + a1) * 0.5 + (b0 + b1) * 0.5) * 0.5
}

@(private = "file")
graph_rect_in_view :: proc(view: Graph_View, viewport, pos, size: [2]f32, margin_px: f32 = 80.0) -> bool {
	if viewport.x <= 1 || viewport.y <= 1 { return true }
	sp0 := graph_view_to_screen(view, pos)
	sp1 := [2]f32{sp0.x + size.x * view.zoom, sp0.y + size.y * view.zoom}
	return sp1.x >= -margin_px && sp0.x <= viewport.x + margin_px &&
	       sp1.y >= -margin_px && sp0.y <= viewport.y + margin_px
}

@(private = "file")
graph_add_rect_latch_cands :: proc(
	cx, cy: ^[dynamic]f32,
	px, py: ^[dynamic]Graph_Latch_Pair,
	my_pos, my_size, other_pos, other_size: [2]f32,
) {
	span_y0 := min(my_pos.y, other_pos.y)
	span_y1 := max(my_pos.y + my_size.y, other_pos.y + other_size.y)
	xl := other_pos.x
	xc := other_pos.x + (other_size.x - my_size.x) * 0.5
	xr := other_pos.x + other_size.x - my_size.x
	append(cx, xl, xc, xr)
	append(px,
		Graph_Latch_Pair{snap = xl, guide = other_pos.x, span0 = span_y0, span1 = span_y1},
		Graph_Latch_Pair{snap = xc, guide = other_pos.x + other_size.x * 0.5, span0 = span_y0, span1 = span_y1},
		Graph_Latch_Pair{snap = xr, guide = other_pos.x + other_size.x, span0 = span_y0, span1 = span_y1},
	)
	span_x0 := min(my_pos.x, other_pos.x)
	span_x1 := max(my_pos.x + my_size.x, other_pos.x + other_size.x)
	yt := other_pos.y
	yc := other_pos.y + (other_size.y - my_size.y) * 0.5
	yb := other_pos.y + other_size.y - my_size.y
	append(cy, yt, yc, yb)
	append(py,
		Graph_Latch_Pair{snap = yt, guide = other_pos.y, span0 = span_x0, span1 = span_x1},
		Graph_Latch_Pair{snap = yc, guide = other_pos.y + other_size.y * 0.5, span0 = span_x0, span1 = span_x1},
		Graph_Latch_Pair{snap = yb, guide = other_pos.y + other_size.y, span0 = span_x0, span1 = span_x1},
	)
}

@(private = "file")
graph_resolve_guides :: proc(
	snap_val: f32,
	pairs: []Graph_Latch_Pair,
	fallback_span0, fallback_span1: f32,
	out: ^[3]Graph_Guide_Line,
) -> int {
	n := 0
	for p in pairs {
		if math.abs(p.snap - snap_val) <= 0.01 {
			merged := false
			for i in 0 ..< n {
				if math.abs(out[i].coord - p.guide) <= 0.5 {
					out[i].span0 = min(out[i].span0, p.span0)
					out[i].span1 = max(out[i].span1, p.span1)
					merged = true
					break
				}
			}
			if !merged && n < len(out^) {
				out[n] = Graph_Guide_Line{coord = p.guide, span0 = p.span0, span1 = p.span1}
				n += 1
			}
		}
	}
	if n == 0 {
		out[0] = Graph_Guide_Line{coord = snap_val, span0 = fallback_span0, span1 = fallback_span1}
		n = 1
	}
	return n
}

@(private = "file")
graph_apply_drag_latch :: proc(
	st: ^Graph_State,
	my_pos, my_size, dw: [2]f32,
	z: f32,
	exclude_node: u64,
	exclude_group: u64,
	exclude_members: []u64,
	bypass: bool,
	lock_x := false,
	lock_y := false,
) -> [2]f32 {
	gopts := &st.active_opts
	max_dist := gopts.latch_max_distance > 0 ? gopts.latch_max_distance : 320.0
	st.guide_x_count = 0
	st.guide_y_count = 0
	st.gap_guide_count = 0

	peers := make([dynamic]Graph_Peer_Rect, 0, len(st.nodes_prev) + len(st.groups_prev), context.temp_allocator)
	if !bypass {
		my_cx := my_pos.x + my_size.x * 0.5
		my_cy := my_pos.y + my_size.y * 0.5
		for other in st.nodes_prev {
			if exclude_node != 0 && (other.id == exclude_node || graph_is_selected(st, other.id)) { continue }
			is_mem := false
			for mid in exclude_members {
				if mid == other.id { is_mem = true; break }
			}
			if is_mem { continue }
			// When dragging a group, skip nodes enclosed inside another group so
			// groups latch cleanly to other groups + ungrouped nodes only.
			if exclude_group != 0 {
				in_other_grp := false
				for og in st.groups_prev {
					if og.id == exclude_group { continue }
					if other.pos.x >= og.pos.x && other.pos.x + other.size.x <= og.pos.x + og.size.x &&
					   other.pos.y >= og.pos.y && other.pos.y + other.size.y <= og.pos.y + og.size.y {
						in_other_grp = true
						break
					}
				}
				if in_other_grp { continue }
			}
			if !graph_rect_in_view(st.view, st.viewport, other.pos, other.size) { continue }
			if graph_rect_edge_dist(my_pos, my_size, other.pos, other.size) > max_dist { continue }
			dx := (other.pos.x + other.size.x * 0.5) - my_cx
			dy := (other.pos.y + other.size.y * 0.5) - my_cy
			append(&peers, Graph_Peer_Rect{pos = other.pos, size = other.size, perp_dist = dx*dx + dy*dy})
		}
		for og in st.groups_prev {
			if exclude_group != 0 && og.id == exclude_group { continue }
			if exclude_node != 0 {
				encloses := my_pos.x >= og.pos.x && my_pos.x + my_size.x <= og.pos.x + og.size.x &&
				            my_pos.y >= og.pos.y && my_pos.y + my_size.y <= og.pos.y + og.size.y
				if encloses { continue }
			}
			if !graph_rect_in_view(st.view, st.viewport, og.pos, og.size) { continue }
			if graph_rect_edge_dist(my_pos, my_size, og.pos, og.size) > max_dist { continue }
			dx := (og.pos.x + og.size.x * 0.5) - my_cx
			dy := (og.pos.y + og.size.y * 0.5) - my_cy
			append(&peers, Graph_Peer_Rect{pos = og.pos, size = og.size, perp_dist = dx*dx + dy*dy})
		}
		// Sort peers by nearest distance first so perpendicular tie-breaking favors closer neighbors.
		for i in 1 ..< len(peers) {
			v := peers[i]
			j := i - 1
			for j >= 0 && peers[j].perp_dist > v.perp_dist {
				peers[j + 1] = peers[j]
				j -= 1
			}
			peers[j + 1] = v
		}
	}

	cap_n := len(peers) * 4 + 16
	cands_x := make([dynamic]f32, 0, cap_n, context.temp_allocator)
	cands_y := make([dynamic]f32, 0, cap_n, context.temp_allocator)
	pairs_x := make([dynamic]Graph_Latch_Pair, 0, cap_n, context.temp_allocator)
	pairs_y := make([dynamic]Graph_Latch_Pair, 0, cap_n, context.temp_allocator)
	gaps_x := make([dynamic]Graph_Gap_Cand, 0, 16, context.temp_allocator)
	gaps_y := make([dynamic]Graph_Gap_Cand, 0, 16, context.temp_allocator)

	for p in peers {
		graph_add_rect_latch_cands(&cands_x, &cands_y, &pairs_x, &pairs_y, my_pos, my_size, p.pos, p.size)
	}

	// Equal-spacing (gap) latching on X (peers sharing similar Y band) and Y (peers sharing similar X band).
	if !bypass && len(peers) >= 2 {
		// Horizontal gap peers: Y-range within 60 world units of dragged box.
		x_peers := make([dynamic]Graph_Peer_Rect, 0, len(peers), context.temp_allocator)
		for p in peers {
			if p.pos.y + p.size.y >= my_pos.y - 60 && p.pos.y <= my_pos.y + my_size.y + 60 {
				append(&x_peers, p)
			}
		}
		for i in 1 ..< len(x_peers) {
			v := x_peers[i]
			j := i - 1
			for j >= 0 && x_peers[j].pos.x > v.pos.x {
				x_peers[j + 1] = x_peers[j]
				j -= 1
			}
			x_peers[j + 1] = v
		}
		for i in 0 ..< len(x_peers) - 1 {
			a := x_peers[i]
			b := x_peers[i + 1]
			// Require A and B to share a vertical band so gap guides connect real neighbors.
			if a.pos.y + a.size.y < b.pos.y || a.pos.y > b.pos.y + b.size.y { continue }
			a_r := a.pos.x + a.size.x
			b_l := b.pos.x
			b_r := b.pos.x + b.size.x
			g := b_l - a_r
			cross_ab := graph_overlap_mid(a.pos.y, a.pos.y + a.size.y, b.pos.y, b.pos.y + b.size.y)
			cross_bm := graph_overlap_mid(b.pos.y, b.pos.y + b.size.y, my_pos.y, my_pos.y + my_size.y)
			cross_ma := graph_overlap_mid(my_pos.y, my_pos.y + my_size.y, a.pos.y, a.pos.y + a.size.y)
			if g >= 8 && g <= 420 {
				// Right of B matching A<->B gap.
				sr := b_r + g
				append(&cands_x, sr)
				append(&gaps_x, Graph_Gap_Cand{
					snap   = sr,
					guide1 = {axis_x = true, start = a_r, end = b_l, cross = cross_ab, gap = g},
					guide2 = {axis_x = true, start = b_r, end = sr, cross = cross_bm, gap = g},
				})
				// Left of A matching A<->B gap.
				sl := a.pos.x - g - my_size.x
				append(&cands_x, sl)
				append(&gaps_x, Graph_Gap_Cand{
					snap   = sl,
					guide1 = {axis_x = true, start = sl + my_size.x, end = a.pos.x, cross = cross_ma, gap = g},
					guide2 = {axis_x = true, start = a_r, end = b_l, cross = cross_ab, gap = g},
				})
			}
			// Centered between A and B.
			avail := b_l - a_r - my_size.x
			if avail >= 16 && avail <= 840 {
				hg := avail * 0.5
				sm := a_r + hg
				append(&cands_x, sm)
				append(&gaps_x, Graph_Gap_Cand{
					snap   = sm,
					guide1 = {axis_x = true, start = a_r, end = sm, cross = cross_ma, gap = hg},
					guide2 = {axis_x = true, start = sm + my_size.x, end = b_l, cross = cross_bm, gap = hg},
				})
			}
		}

		// Vertical gap peers: X-range within 60 world units of dragged box.
		y_peers := make([dynamic]Graph_Peer_Rect, 0, len(peers), context.temp_allocator)
		for p in peers {
			if p.pos.x + p.size.x >= my_pos.x - 60 && p.pos.x <= my_pos.x + my_size.x + 60 {
				append(&y_peers, p)
			}
		}
		for i in 1 ..< len(y_peers) {
			v := y_peers[i]
			j := i - 1
			for j >= 0 && y_peers[j].pos.y > v.pos.y {
				y_peers[j + 1] = y_peers[j]
				j -= 1
			}
			y_peers[j + 1] = v
		}
		for i in 0 ..< len(y_peers) - 1 {
			a := y_peers[i]
			b := y_peers[i + 1]
			if a.pos.x + a.size.x < b.pos.x || a.pos.x > b.pos.x + b.size.x { continue }
			a_b := a.pos.y + a.size.y
			b_t := b.pos.y
			b_b := b.pos.y + b.size.y
			g := b_t - a_b
			cross_ab := graph_overlap_mid(a.pos.x, a.pos.x + a.size.x, b.pos.x, b.pos.x + b.size.x)
			cross_bm := graph_overlap_mid(b.pos.x, b.pos.x + b.size.x, my_pos.x, my_pos.x + my_size.x)
			cross_ma := graph_overlap_mid(my_pos.x, my_pos.x + my_size.x, a.pos.x, a.pos.x + a.size.x)
			if g >= 8 && g <= 420 {
				sb := b_b + g
				append(&cands_y, sb)
				append(&gaps_y, Graph_Gap_Cand{
					snap   = sb,
					guide1 = {axis_x = false, start = a_b, end = b_t, cross = cross_ab, gap = g},
					guide2 = {axis_x = false, start = b_b, end = sb, cross = cross_bm, gap = g},
				})
				st_y := a.pos.y - g - my_size.y
				append(&cands_y, st_y)
				append(&gaps_y, Graph_Gap_Cand{
					snap   = st_y,
					guide1 = {axis_x = false, start = st_y + my_size.y, end = a.pos.y, cross = cross_ma, gap = g},
					guide2 = {axis_x = false, start = a_b, end = b_t, cross = cross_ab, gap = g},
				})
			}
			avail := b_t - a_b - my_size.y
			if avail >= 16 && avail <= 840 {
				hg := avail * 0.5
				sm := a_b + hg
				append(&cands_y, sm)
				append(&gaps_y, Graph_Gap_Cand{
					snap   = sm,
					guide1 = {axis_x = false, start = a_b, end = sm, cross = cross_ma, gap = hg},
					guide2 = {axis_x = false, start = sm + my_size.y, end = b_t, cross = cross_bm, gap = hg},
				})
			}
		}
	}

	nx, gx, hgx := my_pos.x + dw.x, f32(0), false
	ny, gy, hgy := my_pos.y + dw.y, f32(0), false
	if !lock_x {
		nx, gx, hgx = graph_latch_step(&st.latch_x, my_pos.x, dw.x, z, cands_x[:], gopts.latch_grid, gopts.latch_resistance_dp, bypass)
	}
	if !lock_y {
		ny, gy, hgy = graph_latch_step(&st.latch_y, my_pos.y, dw.y, z, cands_y[:], gopts.latch_grid, gopts.latch_resistance_dp, bypass)
	}

	if hgx {
		matched_gap := false
		for gc in gaps_x {
			if math.abs(gc.snap - gx) <= 0.01 {
				if st.gap_guide_count + 2 <= len(st.gap_guides) {
					st.gap_guides[st.gap_guide_count] = gc.guide1
					st.gap_guides[st.gap_guide_count + 1] = gc.guide2
					st.gap_guide_count += 2
				}
				matched_gap = true
				break
			}
		}
		if !matched_gap {
			st.guide_x_count = graph_resolve_guides(gx, pairs_x[:], ny, ny + my_size.y, &st.guides_x)
		}
	}
	if hgy {
		matched_gap := false
		for gc in gaps_y {
			if math.abs(gc.snap - gy) <= 0.01 {
				if st.gap_guide_count + 2 <= len(st.gap_guides) {
					st.gap_guides[st.gap_guide_count] = gc.guide1
					st.gap_guides[st.gap_guide_count + 1] = gc.guide2
					st.gap_guide_count += 2
				}
				matched_gap = true
				break
			}
		}
		if !matched_gap {
			st.guide_y_count = graph_resolve_guides(gy, pairs_y[:], nx, nx + my_size.x, &st.guides_y)
		}
	}
	return {nx, ny}
}

@(private = "file")
Graph_Node_Record :: struct {
	id:       u64,
	pos:      [2]f32,
	size:     [2]f32,
	accent:   ui.Packed_Color,
	selected: bool,
}

@(private = "file")
Graph_Port_Record :: struct {
	node_id:   u64,
	port_id:   u64,
	side:      Graph_Port_Side,
	world_pos: [2]f32,
	color:     ui.Packed_Color,
}

@(private = "file")
Graph_Edge_Record :: struct {
	id:        u64,
	from_node: u64,
	from_port: u64,
	to_node:   u64,
	to_port:   u64,
	from_w:    [2]f32,
	to_w:      [2]f32,
	style:     Graph_Edge_Style,
	color:     ui.Packed_Color,
	width:     f32,
	label:     string,
	arrow:     bool,
	animated:  bool,
	selected:  bool,
	hovered:   bool,
	lit:       bool,
}

// Graph_State owns persistent camera, selection, dragging, latching, wiring,
// and previous-frame geometry for one `graph_scope`. Free with `graph_state_destroy`.
Graph_State :: struct {
	allocator: mem.Allocator,

	view:          Graph_View,
	target_view:   Graph_View,
	viewport:      [2]f32, // physical px of canvas
	canvas_origin: [2]f32, // window-space top-left of canvas
	initialized:   bool,
	fit_requested: bool,

	panning:    bool,
	last_mouse: [2]f32,

	selected_nodes: [dynamic]u64,
	selected_edge:  u64,
	hovered_node:   u64,
	hovered_edge:   u64,

	dragging_node:    u64,
	dragging_group:   u64,
	drag_delta:       [2]f32, // screen-px mouse delta for current frame
	drag_start_world: [2]f32, // world origin when axis-lock engaged
	drag_raw_world:   [2]f32, // unconstrained world cursor position since axis-lock engaged
	drag_lock_axis:        u8,     // 0 = unlocked, 1 = horizontal (lock Y), 2 = vertical (lock X)
	drag_was_locked:       bool,   // previous-frame axis-lock modifier state
	last_group_drag_id:    u64,    // group_id that emitted Group_Moved on the previous frame
	last_group_drag_delta: [2]f32, // delta emitted on previous frame (keeps group bbox in sync with member nodes)
	cur_group_drag_id:      u64,
	cur_group_drag_delta:   [2]f32,
	cur_group_drag_members: [dynamic]u64,
	latch_x:        Graph_Latch_Axis,
	latch_y:        Graph_Latch_Axis,
	guides_x:        [3]Graph_Guide_Line,
	guide_x_count:   int,
	guides_y:        [3]Graph_Guide_Line,
	guide_y_count:   int,
	gap_guides:      [4]Graph_Gap_Guide,
	gap_guide_count: int,

	marquee_active: bool,
	marquee_start:  [2]f32,
	marquee_end:    [2]f32,

	wire_active:     bool,
	wire_from_node:  u64,
	wire_from_port:  u64,
	wire_from_side:  Graph_Port_Side,
	wire_from_world: [2]f32,
	wire_from_color: ui.Packed_Color,
	wire_hover_node: u64,
	wire_hover_port: u64,

	nodes_prev:  [dynamic]Graph_Node_Record,
	nodes_cur:   [dynamic]Graph_Node_Record,
	groups_prev: [dynamic]Graph_Group_Record,
	groups_cur:  [dynamic]Graph_Group_Record,
	ports_prev:  [dynamic]Graph_Port_Record,
	ports_cur:  [dynamic]Graph_Port_Record,
	edges_cur:  [dynamic]Graph_Edge_Record,
	events:     [dynamic]Graph_Event,

	// Per-frame active scope cache (valid inside graph_scope .. graph_scope_end).
	active_key:      u64,
	active_opts:     Graph_Opts,
	active_style:    Graph_Style,
	active_now:      i64,
	overlay_hit:      bool,
	saved_ctx_scale:  f32,
	prev_layout_zoom:    f32, // `lz` used to lay out node cards on the previous frame
	active_rename_group: u64, // group_id currently showing inline title_input
	zoom_input:          Number_Input_State,
}

@(private = "file")
GRAPH_ACTIVE_EXT_KEY :: u64(0x6772_6170_685F_7374)

@(private = "file")
active_graph :: #force_inline proc(ctx: ^ui.Context) -> ^Graph_State {
	return cast(^Graph_State)ui.context_ext_get(ctx, GRAPH_ACTIVE_EXT_KEY)
}

// graph_state_init initializes `st` with `allocator`. Free with `graph_state_destroy`.
graph_state_init :: proc(st: ^Graph_State, allocator := context.allocator) {
	st^ = {}
	st.allocator = allocator
	st.view = graph_view_default()
	st.target_view = graph_view_default()
	st.selected_nodes = make([dynamic]u64, 0, 8, allocator)
	st.nodes_prev = make([dynamic]Graph_Node_Record, 0, 32, allocator)
	st.nodes_cur = make([dynamic]Graph_Node_Record, 0, 32, allocator)
	st.groups_prev = make([dynamic]Graph_Group_Record, 0, 8, allocator)
	st.groups_cur = make([dynamic]Graph_Group_Record, 0, 8, allocator)
	st.ports_prev = make([dynamic]Graph_Port_Record, 0, 64, allocator)
	st.ports_cur = make([dynamic]Graph_Port_Record, 0, 64, allocator)
	st.edges_cur = make([dynamic]Graph_Edge_Record, 0, 64, allocator)
	st.events = make([dynamic]Graph_Event, 0, 8, allocator)
	st.cur_group_drag_members = make([dynamic]u64, 0, 16, allocator)
}

// graph_state_destroy frees all buffers owned by `st`.
graph_state_destroy :: proc(st: ^Graph_State) {
	if st == nil { return }
	delete(st.selected_nodes)
	delete(st.cur_group_drag_members)
	delete(st.nodes_prev)
	delete(st.nodes_cur)
	delete(st.groups_prev)
	delete(st.groups_cur)
	delete(st.ports_prev)
	delete(st.ports_cur)
	delete(st.edges_cur)
	delete(st.events)
	number_input_state_destroy(&st.zoom_input)
	st^ = {}
}

@(private = "file")
ensure_graph_init :: proc(st: ^Graph_State) {
	if st.allocator.procedure == nil {
		graph_state_init(st)
	}
	if st.view.zoom <= 0.001 { st.view.zoom = 1.0 }
	if st.target_view.zoom <= 0.001 { st.target_view.zoom = 1.0 }
}

// graph_events returns the slice of `Graph_Event`s emitted during the current frame.
graph_events :: proc(st: ^Graph_State) -> []Graph_Event {
	if st == nil { return nil }
	return st.events[:]
}

// graph_is_selected reports whether `node_id` is currently selected.
graph_is_selected :: proc(st: ^Graph_State, node_id: u64) -> bool {
	if st == nil || node_id == 0 { return false }
	for id in st.selected_nodes {
		if id == node_id { return true }
	}
	return false
}

// graph_select_node selects `node_id` (clearing prior selection when `additive == false`).
graph_select_node :: proc(st: ^Graph_State, node_id: u64, additive := false) {
	if st == nil || node_id == 0 { return }
	ensure_graph_init(st)
	st.selected_edge = 0
	if !additive {
		clear(&st.selected_nodes)
		append(&st.selected_nodes, node_id)
		return
	}
	for id, i in st.selected_nodes {
		if id == node_id {
			ordered_remove(&st.selected_nodes, i)
			return
		}
	}
	append(&st.selected_nodes, node_id)
}

// graph_clear_selection clears all selected nodes and edges.
graph_clear_selection :: proc(st: ^Graph_State) {
	if st == nil { return }
	clear(&st.selected_nodes)
	st.selected_edge = 0
}

// graph_fit schedules fitting the camera to all nodes on the next frame.
graph_fit :: proc(st: ^Graph_State) {
	if st == nil { return }
	st.fit_requested = true
}

// graph_focus_node centers the camera on `node_id` if present in the previous frame.
graph_focus_node :: proc(st: ^Graph_State, node_id: u64) {
	if st == nil || st.viewport.x <= 1 || st.viewport.y <= 1 { return }
	for n in st.nodes_prev {
		if n.id == node_id {
			cx := n.pos.x + n.size.x * 0.5
			cy := n.pos.y + n.size.y * 0.5
			z := st.target_view.zoom
			st.target_view.pan = {st.viewport.x * 0.5 - cx * z, st.viewport.y * 0.5 - cy * z}
			st.view.pan = st.target_view.pan
			return
		}
	}
}

// graph_node_screen_rect returns the canvas-local screen rectangle of `node_id`
// from the previous frame (useful for anchoring floating action toolbars).
graph_node_screen_rect :: proc(st: ^Graph_State, node_id: u64) -> (rect: ui.Rect, ok: bool) {
	if st == nil { return {}, false }
	for n in st.nodes_prev {
		if n.id == node_id {
			p := graph_view_to_screen(st.view, n.pos)
			return ui.Rect{
				x = ui.Px(p.x),
				y = ui.Px(p.y),
				w = ui.Px(n.size.x * st.view.zoom),
				h = ui.Px(n.size.y * st.view.zoom),
			}, true
		}
	}
	return {}, false
}

@(private = "file")
find_port_prev :: proc(st: ^Graph_State, node_id, port_id: u64) -> (Graph_Port_Record, bool) {
	for p in st.ports_prev {
		if p.node_id == node_id && (port_id == 0 || p.port_id == port_id) {
			return p, true
		}
	}
	return {}, false
}

@(private = "file")
graph_node_bounds_prev :: proc(st: ^Graph_State) -> (Graph_Bounds, bool) {
	if len(st.nodes_prev) == 0 { return {}, false }
	b := Graph_Bounds{x0 = 1e30, y0 = 1e30, x1 = -1e30, y1 = -1e30}
	for n in st.nodes_prev {
		b.x0 = min(b.x0, n.pos.x)
		b.y0 = min(b.y0, n.pos.y)
		b.x1 = max(b.x1, n.pos.x + n.size.x)
		b.y1 = max(b.y1, n.pos.y + n.size.y)
	}
	return b, true
}

@(private = "file")
status_color :: proc(sty: ^Graph_Style, status: Graph_Node_Status) -> ui.Packed_Color {
	switch status {
	case .None:    return 0
	case .Idle:    return sty.text_dim
	case .Running: return sty.palette[0] // accent / info blue
	case .Ok:      return sty.palette[2] // green
	case .Warn:    return sty.palette[3] // amber
	case .Error:   return sty.palette[1] // coral/red
	}
	return 0
}

@(private = "file")
draw_graph_background :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	st := cast(^Graph_State)user
	if st == nil || rect.w <= 1 || rect.h <= 1 { return }
	sty := &st.active_style
	opts := &st.active_opts
	w := f32(rect.w)
	h := f32(rect.h)
	z := st.view.zoom > 0.001 ? st.view.zoom : 1.0
	ox := st.view.pan.x
	oy := st.view.pan.y

	// 1. Grid / dot-matrix background.
	if opts.grid != .None {
		step := opts.grid_step > 0 ? opts.grid_step : 24.0
		// Adaptive stride so dots/lines never crowd when zoomed out.
		for step * z < 14.0 { step *= 2.0 }
		major := step * 4.0

		wx0 := -ox / z
		wx1 := (w - ox) / z
		wy0 := -oy / z
		wy1 := (h - oy) / z
		ix0 := int(math.floor(wx0 / step))
		ix1 := int(math.ceil(wx1 / step))
		iy0 := int(math.floor(wy0 / step))
		iy1 := int(math.ceil(wy1 / step))

		minor_c := ui.linear(sty.grid_minor)
		major_c := ui.linear(sty.grid_major)

		switch opts.grid {
		case .Dots:
			dot_r := ui.Px(clamp(1.25 * math.sqrt(z), 0.9, 2.2))
			major_r := ui.Px(clamp(1.85 * math.sqrt(z), 1.2, 2.8))
			for iy in iy0 ..= iy1 {
				sy := f32(iy) * step * z + oy
				if sy < -4 || sy > h + 4 { continue }
				my := iy % 4 == 0
				for ix in ix0 ..= ix1 {
					sx := f32(ix) * step * z + ox
					if sx < -4 || sx > w + 4 { continue }
					if my && ix % 4 == 0 {
						ui.dl_circle(dl, {ui.Px(sx), ui.Px(sy)}, major_r, major_c)
					} else {
						ui.dl_circle(dl, {ui.Px(sx), ui.Px(sy)}, dot_r, minor_c)
					}
				}
			}
		case .Lines:
			ui.dl_push_aa(dl, .Aliased)
			for ix in ix0 ..= ix1 {
				sx := f32(ix) * step * z + ox
				col := (ix % 4 == 0) ? major_c : minor_c
				ui.dl_rect(dl, {ui.Px(sx), 0, 1, rect.h}, col)
			}
			for iy in iy0 ..= iy1 {
				sy := f32(iy) * step * z + oy
				col := (iy % 4 == 0) ? major_c : minor_c
				ui.dl_rect(dl, {0, ui.Px(sy), rect.w, 1}, col)
			}
			ui.dl_pop_aa(dl)
		case .Crosses:
			arm := ui.Px(clamp(3.0 * z, 2.0, 5.0))
			for iy in iy0 ..= iy1 {
				if iy % 2 != 0 { continue }
				sy := f32(iy) * step * z + oy
				for ix in ix0 ..= ix1 {
					if ix % 2 != 0 { continue }
					sx := f32(ix) * step * z + ox
					col := (ix % 4 == 0 && iy % 4 == 0) ? major_c : minor_c
					ui.dl_line(dl, {ui.Px(sx) - arm, ui.Px(sy)}, {ui.Px(sx) + arm, ui.Px(sy)}, col, 1.0)
					ui.dl_line(dl, {ui.Px(sx), ui.Px(sy) - arm}, {ui.Px(sx), ui.Px(sy) + arm}, col, 1.0)
				}
			}
		case .None:
		}
		_ = major
	}

	// 2. Scoped alignment & equal-spacing guides during magnetic latching drag.
	if st.guide_x_count > 0 || st.guide_y_count > 0 || st.gap_guide_count > 0 {
		gc := ui.linear(sty.guide)
		overhang := f32(12.0)
		for i in 0 ..< st.guide_x_count {
			g := st.guides_x[i]
			sx := g.coord * z + ox
			y0 := g.span0 * z + oy - overhang
			y1 := g.span1 * z + oy + overhang
			ui.dl_line(dl, {ui.Px(sx), ui.Px(y0)}, {ui.Px(sx), ui.Px(y1)}, gc, 1.25)
		}
		for i in 0 ..< st.guide_y_count {
			g := st.guides_y[i]
			sy := g.coord * z + oy
			x0 := g.span0 * z + ox - overhang
			x1 := g.span1 * z + ox + overhang
			ui.dl_line(dl, {ui.Px(x0), ui.Px(sy)}, {ui.Px(x1), ui.Px(sy)}, gc, 1.25)
		}
		tick := f32(4.0)
		for i in 0 ..< st.gap_guide_count {
			gg := st.gap_guides[i]
			if gg.axis_x {
				x0 := gg.start * z + ox
				x1 := gg.end * z + ox
				cy := gg.cross * z + oy
				ui.dl_line(dl, {ui.Px(x0), ui.Px(cy)}, {ui.Px(x1), ui.Px(cy)}, gc, 1.25)
				ui.dl_line(dl, {ui.Px(x0), ui.Px(cy - tick)}, {ui.Px(x0), ui.Px(cy + tick)}, gc, 1.25)
				ui.dl_line(dl, {ui.Px(x1), ui.Px(cy - tick)}, {ui.Px(x1), ui.Px(cy + tick)}, gc, 1.25)
				if math.abs(x1 - x0) >= 24 {
					gbuf: [16]u8
					gstr := fmt.bprintf(gbuf[:], "%d", int(math.round(gg.gap)))
					msz := ui.dl_measure_text(dl, gstr, sty.mono_font, 10.0)
					if msz.x > 0 && msz.y > 0 {
						mx := (x0 + x1) * 0.5
						pill := ui.Rect{
							x = ui.Px(mx) - msz.x * 0.5 - 4,
							y = ui.Px(cy) - msz.y * 0.5 - 2,
							w = msz.x + 8,
							h = msz.y + 4,
						}
						ui.dl_rect(dl, pill, ui.linear(sty.node_bg), {3, 3, 3, 3}, gc, 1.0)
						ui.dl_text(dl, {pill.x + 4, pill.y + 2}, gstr, sty.mono_font, 10.0, gc)
					}
				}
			} else {
				y0 := gg.start * z + oy
				y1 := gg.end * z + oy
				cx := gg.cross * z + ox
				ui.dl_line(dl, {ui.Px(cx), ui.Px(y0)}, {ui.Px(cx), ui.Px(y1)}, gc, 1.25)
				ui.dl_line(dl, {ui.Px(cx - tick), ui.Px(y0)}, {ui.Px(cx + tick), ui.Px(y0)}, gc, 1.25)
				ui.dl_line(dl, {ui.Px(cx - tick), ui.Px(y1)}, {ui.Px(cx + tick), ui.Px(y1)}, gc, 1.25)
				if math.abs(y1 - y0) >= 22 {
					gbuf: [16]u8
					gstr := fmt.bprintf(gbuf[:], "%d", int(math.round(gg.gap)))
					msz := ui.dl_measure_text(dl, gstr, sty.mono_font, 10.0)
					if msz.x > 0 && msz.y > 0 {
						my := (y0 + y1) * 0.5
						pill := ui.Rect{
							x = ui.Px(cx) - msz.x * 0.5 - 4,
							y = ui.Px(my) - msz.y * 0.5 - 2,
							w = msz.x + 8,
							h = msz.y + 4,
						}
						ui.dl_rect(dl, pill, ui.linear(sty.node_bg), {3, 3, 3, 3}, gc, 1.0)
						ui.dl_text(dl, {pill.x + 4, pill.y + 2}, gstr, sty.mono_font, 10.0, gc)
					}
				}
			}
		}
	}

	// 3. Edges (drawn behind nodes with glow halos, arrowheads, flow pulses, and midpoint labels).
	dir := opts.direction
	for e in st.edges_cur {
		p0 := graph_view_to_screen(st.view, e.from_w)
		p3 := graph_view_to_screen(st.view, e.to_w)
		base_col := e.color != 0 ? e.color : sty.edge_default
		if e.selected { base_col = sty.edge_selected }
		col := ui.linear(base_col)
		if !e.selected && !e.hovered && !e.lit && len(st.selected_nodes) > 0 {
			col.a *= 0.45
		}
		lw := max(1.25, (e.width > 0 ? e.width : 2.25) * z)
		if e.selected || e.hovered { lw *= 1.35 }

		c1, c2: [2]f32
		if dir == .Left_To_Right {
			pull := max(math.abs(p3.x - p0.x) * 0.5, 48.0 * z)
			c1 = {p0.x + pull, p0.y}
			c2 = {p3.x - pull, p3.y}
		} else {
			pull := max(math.abs(p3.y - p0.y) * 0.5, 48.0 * z)
			c1 = {p0.x, p0.y + pull}
			c2 = {p3.x, p3.y - pull}
		}

		if e.style == .Orthogonal {
			ortho: [4][2]f32
			_ = graph_orthogonal_points(p0, p3, dir, ortho[:])
			vpts := [4]ui.Vec2{
				{ui.Px(ortho[0].x), ui.Px(ortho[0].y)},
				{ui.Px(ortho[1].x), ui.Px(ortho[1].y)},
				{ui.Px(ortho[2].x), ui.Px(ortho[2].y)},
				{ui.Px(ortho[3].x), ui.Px(ortho[3].y)},
			}
			if e.selected || e.hovered || e.lit {
				halo := col
				halo.a *= 0.28
				ui.dl_polyline(dl, vpts[:], halo, lw * 3.0)
			}
			ui.dl_polyline(dl, vpts[:], col, lw)
		} else {
			vp0 := ui.Vec2{ui.Px(p0.x), ui.Px(p0.y)}
			vc1 := ui.Vec2{ui.Px(c1.x), ui.Px(c1.y)}
			vc2 := ui.Vec2{ui.Px(c2.x), ui.Px(c2.y)}
			vp3 := ui.Vec2{ui.Px(p3.x), ui.Px(p3.y)}
			if e.selected || e.hovered || e.lit {
				halo := col
				halo.a *= 0.28
				ui.dl_bezier_cubic(dl, vp0, vc1, vc2, vp3, halo, lw * 3.0)
			}
			ui.dl_bezier_cubic(dl, vp0, vc1, vc2, vp3, col, lw)

			// Animated flow pulse dots along Bezier when `animated == true`.
			if e.animated {
				phase := math.mod(f64(st.active_now) * 0.00055, 1.0)
				pulse_c := col
				pulse_c.a = 1.0
				for k in 0 ..< 3 {
					tt := f32(math.mod(phase + f64(k) / 3.0, 1.0))
					u := 1.0 - tt
					px := u*u*u*p0.x + 3*u*u*tt*c1.x + 3*u*tt*tt*c2.x + tt*tt*tt*p3.x
					py := u*u*u*p0.y + 3*u*u*tt*c1.y + 3*u*tt*tt*c2.y + tt*tt*tt*p3.y
					ui.dl_circle(dl, {ui.Px(px), ui.Px(py)}, ui.Px(lw * 1.4), pulse_c)
				}
			}
		}

		// Optional directional arrowhead at target port.
		if e.arrow {
			asz := clamp(7.5 * z, 4.5, 11.0)
			if dir == .Left_To_Right {
				ui.dl_triangle(dl,
					{ui.Px(p3.x), ui.Px(p3.y)},
					{ui.Px(p3.x - asz), ui.Px(p3.y - asz * 0.55)},
					{ui.Px(p3.x - asz), ui.Px(p3.y + asz * 0.55)},
					col)
			} else {
				ui.dl_triangle(dl,
					{ui.Px(p3.x), ui.Px(p3.y)},
					{ui.Px(p3.x - asz * 0.55), ui.Px(p3.y - asz)},
					{ui.Px(p3.x + asz * 0.55), ui.Px(p3.y - asz)},
					col)
			}
		}

		// Optional midpoint label pill.
		if len(e.label) > 0 && sty.font != t.FONT_NONE && z >= 0.45 {
			mx := (p0.x + 3*c1.x + 3*c2.x + p3.x) * 0.125
			my := (p0.y + 3*c1.y + 3*c2.y + p3.y) * 0.125
			fsz := clamp(11.0 * z, 9.0, 14.0)
			msz := ui.dl_measure_text(dl, e.label, sty.font, fsz)
			pad_x := ui.Px(6.0 * z)
			pad_y := ui.Px(2.5 * z)
			pill := ui.Rect{
				x = ui.Px(mx) - msz.x * 0.5 - pad_x,
				y = ui.Px(my) - msz.y * 0.5 - pad_y,
				w = msz.x + pad_x * 2,
				h = msz.y + pad_y * 2,
			}
			rad := f32(pill.h) * 0.5
			ui.dl_rect(dl, pill, ui.linear(sty.node_bg), {rad, rad, rad, rad}, ui.linear(sty.node_border), 1.0)
			ui.dl_text(dl, {pill.x + pad_x, pill.y + pad_y}, e.label, sty.font, fsz, ui.linear(sty.text_dim))
		}
	}
}

@(private = "file")
draw_graph_foreground :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	_ = rect
	st := cast(^Graph_State)user
	if st == nil { return }
	sty := &st.active_style
	z := st.view.zoom > 0.001 ? st.view.zoom : 1.0

	// 1. Live wire being dragged from a port.
	if st.wire_active {
		p0 := graph_view_to_screen(st.view, st.wire_from_world)
		p3 := st.last_mouse
		if st.wire_hover_node != 0 {
			if hp, ok := find_port_prev(st, st.wire_hover_node, st.wire_hover_port); ok {
				p3 = graph_view_to_screen(st.view, hp.world_pos)
			}
		}
		dir := st.active_opts.direction
		c1, c2: [2]f32
		if dir == .Left_To_Right {
			pull := max(math.abs(p3.x - p0.x) * 0.5, 48.0 * z)
			c1 = {p0.x + pull, p0.y}
			c2 = {p3.x - pull, p3.y}
		} else {
			pull := max(math.abs(p3.y - p0.y) * 0.5, 48.0 * z)
			c1 = {p0.x, p0.y + pull}
			c2 = {p3.x, p3.y - pull}
		}
		wcol := ui.linear(st.wire_from_color != 0 ? st.wire_from_color : sty.edge_selected)
		halo := wcol
		halo.a *= 0.30
		lw := max(1.8, 2.5 * z)
		vp0 := ui.Vec2{ui.Px(p0.x), ui.Px(p0.y)}
		vc1 := ui.Vec2{ui.Px(c1.x), ui.Px(c1.y)}
		vc2 := ui.Vec2{ui.Px(c2.x), ui.Px(c2.y)}
		vp3 := ui.Vec2{ui.Px(p3.x), ui.Px(p3.y)}
		ui.dl_bezier_cubic(dl, vp0, vc1, vc2, vp3, halo, lw * 3.0)
		ui.dl_bezier_cubic(dl, vp0, vc1, vc2, vp3, wcol, lw)
		ui.dl_circle(dl, vp3, ui.Px(max(3.5, 4.5 * z)), wcol)
	}

	// 2. Marquee selection box.
	if st.marquee_active {
		x0 := min(st.marquee_start.x, st.marquee_end.x)
		y0 := min(st.marquee_start.y, st.marquee_end.y)
		x1 := max(st.marquee_start.x, st.marquee_end.x)
		y1 := max(st.marquee_start.y, st.marquee_end.y)
		ui.dl_rect(dl,
			{ui.Px(x0), ui.Px(y0), ui.Px(x1 - x0), ui.Px(y1 - y0)},
			ui.linear(sty.marquee_fill), {3, 3, 3, 3},
			ui.linear(sty.marquee_border), 1.25)
	}
}

// graph_scope opens an interactive Node Graph canvas scope. Inside the scope,
// declare backdrop groups (`graph_group`), edges (`graph_edge`), nodes
// (`graph_node_scope`), and optional overlays (`graph_minimap`, `graph_controls`,
// `graph_overlay_scope`). Pair via `@(deferred_in_out)`.
@(deferred_in_out = graph_scope_end)
graph_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Graph_State,
	opts: Graph_Opts = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "graph_scope requires a non-zero key")
	if st == nil { return false }
	ensure_graph_init(st)

	sty := resolve_graph_style(ctx, opts.style)
	st.active_key = key
	st.active_opts = opts
	st.active_style = sty
	st.active_now = ctx.now_ms
	st.overlay_hit = false
	st.drag_delta = {0, 0}
	st.cur_group_drag_id = 0
	st.cur_group_drag_delta = {0, 0}
	clear(&st.cur_group_drag_members)

	clear(&st.events)
	clear(&st.nodes_cur)
	clear(&st.groups_cur)
	clear(&st.ports_cur)
	clear(&st.edges_cur)

	canvas_key := ui.key_from(key, "canvas")
	sig := ui.signal(ctx, canvas_key)
	prev_rect, has_rect := ui.last_rect(ctx, canvas_key)
	if has_rect && prev_rect.w > 1 && prev_rect.h > 1 {
		st.viewport = {f32(prev_rect.w), f32(prev_rect.h)}
		st.canvas_origin = {f32(prev_rect.x), f32(prev_rect.y)}
	}
	local_mouse := [2]f32{f32(ctx.mouse.x) - st.canvas_origin.x, f32(ctx.mouse.y) - st.canvas_origin.y}
	mouse_dx := local_mouse.x - st.last_mouse.x
	mouse_dy := local_mouse.y - st.last_mouse.y
	st.last_mouse = local_mouse

	min_z := opts.min_zoom > 0 ? opts.min_zoom : 0.2
	max_z := opts.max_zoom > 0 ? opts.max_zoom : 2.5

	// Handle deferred Fit request once viewport and previous-frame nodes exist.
	if st.fit_requested && st.viewport.x > 1 && st.viewport.y > 1 {
		if b, bok := graph_node_bounds_prev(st); bok {
			st.target_view = graph_view_fit(b, st.viewport, 64.0, min_z, min(max_z, 1.0))
			if !opts.smooth_camera {
				st.view = st.target_view
			}
			st.fit_requested = false
		}
	}

	// Smooth camera interpolation when enabled.
	if opts.smooth_camera {
		t_cam := f32(0.28)
		st.view.zoom += (st.target_view.zoom - st.view.zoom) * t_cam
		st.view.pan.x += (st.target_view.pan.x - st.view.pan.x) * t_cam
		st.view.pan.y += (st.target_view.pan.y - st.view.pan.y) * t_cam
		if math.abs(st.target_view.zoom - st.view.zoom) > 0.0005 ||
		   math.abs(st.target_view.pan.x - st.view.pan.x) > 0.1 ||
		   math.abs(st.target_view.pan.y - st.view.pan.y) > 0.1 {
			ui.wake(ctx, ctx.now_ms + 16)
		} else {
			st.view = st.target_view
		}
	} else {
		st.view = st.target_view
	}

	// Wheel zoom about pointer (works over empty canvas and over nodes).
	canvas_hovered := has_rect && ui.hovered_in(ctx, prev_rect)
	if canvas_hovered {
		wheel_y: f32 = 0
		for ev in ctx.events {
			if ev.kind == .Wheel {
				wheel_y += f32(ev.delta.y)
			}
		}
		if wheel_y != 0 {
			factor := math.exp_f32(-wheel_y * 0.12)
			st.target_view = graph_view_zoom_about(st.target_view, local_mouse, factor, min_z, max_z)
			if !opts.smooth_camera { st.view = st.target_view }
			ui.wake(ctx, ctx.now_ms + 16)
		}
	}

	// Panning (middle mouse drag, or left drag on empty canvas without Shift).
	mid_down := ui.Button.Middle in ctx.mouse_down
	left_down := ui.Button.Left in ctx.mouse_down
	if !mid_down && !left_down {
		if st.marquee_active {
			// Commit marquee selection against previous-frame nodes.
			x0 := min(st.marquee_start.x, st.marquee_end.x)
			y0 := min(st.marquee_start.y, st.marquee_end.y)
			x1 := max(st.marquee_start.x, st.marquee_end.x)
			y1 := max(st.marquee_start.y, st.marquee_end.y)
			clear(&st.selected_nodes)
			st.selected_edge = 0
			for n in st.nodes_prev {
				p0 := graph_view_to_screen(st.view, n.pos)
				p1 := [2]f32{p0.x + n.size.x * st.view.zoom, p0.y + n.size.y * st.view.zoom}
				if p1.x >= x0 && p0.x <= x1 && p1.y >= y0 && p0.y <= y1 {
					append(&st.selected_nodes, n.id)
				}
			}
			st.marquee_active = false
		}
		if st.wire_active {
			if st.wire_hover_node != 0 && st.wire_hover_node != st.wire_from_node {
				append(&st.events, Graph_Event{
					kind    = .Edge_Created,
					node_id = st.wire_from_node,
					port_id = st.wire_from_port,
					to_node = st.wire_hover_node,
					to_port = st.wire_hover_port,
				})
			} else {
				append(&st.events, Graph_Event{
					kind      = .Wire_Dropped_On_Canvas,
					node_id   = st.wire_from_node,
					port_id   = st.wire_from_port,
					world_pos = graph_view_to_world(st.view, local_mouse),
				})
			}
			st.wire_active = false
			st.wire_hover_node = 0
			st.wire_hover_port = 0
		}
		st.panning = false
		st.dragging_node = 0
		st.dragging_group = 0
		st.drag_lock_axis = 0
		st.drag_was_locked = false
		st.latch_x = {}
		st.latch_y = {}
		st.guide_x_count = 0
		st.guide_y_count = 0
		st.gap_guide_count = 0
	}

	if sig.dragging && ctx.claimant_key == canvas_key {
		if mid_down || (left_down && (sig.press_mods & ui.Mods_Shift) == 0) {
			st.panning = true
		} else if left_down && (sig.press_mods & ui.Mods_Shift) != 0 && !opts.read_only {
			if !st.marquee_active {
				st.marquee_active = true
				st.marquee_start = local_mouse
			}
			st.marquee_end = local_mouse
		}
	}

	if st.panning {
		st.target_view.pan.x += mouse_dx
		st.target_view.pan.y += mouse_dy
		st.view.pan = st.target_view.pan
		ui.cursor_request(ctx, .Grabbing)
	}

	if sig.double_clicked && ctx.claimant_key == canvas_key {
		append(&st.events, Graph_Event{
			kind      = .Canvas_Double_Clicked,
			world_pos = graph_view_to_world(st.view, local_mouse),
		})
	}

	// Keyboard shortcuts when canvas is hovered (including over nodes) or has
	// an active selection, and no text field holds focus.
	if !ui.focus_is_text(ctx, ctx.focus_id) && !opts.read_only {
		for ev in ctx.events {
			if ev.kind == .Key && ev.frame_seen == u32(ctx.frame_no) {
				#partial switch ev.code {
				case .Delete, .Backspace:
					if len(st.selected_nodes) > 0 || st.selected_edge != 0 {
						append(&st.events, Graph_Event{
							kind    = .Delete_Requested,
							edge_id = st.selected_edge,
						})
					}
				case .Escape:
					if canvas_hovered || len(st.selected_nodes) > 0 || st.selected_edge != 0 {
						graph_clear_selection(st)
					}
				case:
					if canvas_hovered && (ev.base == 'f' || ev.base == 'F') && (ev.mods & (ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super)) == 0 {
						graph_fit(st)
					}
				}
			}
		}
	}

	// Compute live wire snap target from previous-frame ports.
	if st.wire_active {
		st.wire_hover_node = 0
		st.wire_hover_port = 0
		best_d := f32(22.0)
		for p in st.ports_prev {
			if p.node_id == st.wire_from_node { continue }
			// Snap output->input or opposite sides.
			if p.side == st.wire_from_side { continue }
			sp := graph_view_to_screen(st.view, p.world_pos)
			d := math.sqrt((sp.x - local_mouse.x)*(sp.x - local_mouse.x) + (sp.y - local_mouse.y)*(sp.y - local_mouse.y))
			if d < best_d {
				best_d = d
				st.wire_hover_node = p.node_id
				st.wire_hover_port = p.port_id
			}
		}
	}

	// Store frame mouse delta on state for node/group drags inside the scope.
	st.drag_delta = {mouse_dx, mouse_dy}

	w_sz := opts.width.kind != .Unset ? opts.width : ui.fill()
	h_sz := opts.height.kind != .Unset ? opts.height : ui.fill()

	_ = ui.absolute(ctx, ui.Options{
		key       = canvas_key,
		width     = w_sz,
		height    = h_sz,
		clip      = .Local,
		bg        = sty.bg,
		border    = sty.border,
		border_w  = sty.border_w,
		radius    = sty.radius,
		clickable = true,
		wheel     = {.Up, .Down},
	}, loc = loc)
	ui.debug_name_static(ctx, "graph_canvas", loc = loc)

	ui.context_ext_set(ctx, GRAPH_ACTIVE_EXT_KEY, st)
	ui.push_tab_skip(ctx, !opts.tab_navigable)

	// Background layer: grid + alignment guides + all edges.
	ui.custom_draw(ctx, ui.Options{
		width  = ui.fill(),
		height = ui.fill(),
		hit    = .Ignore,
	}, draw_graph_background, st)

	return true
}

// graph_scope_end closes `graph_scope`, emits the foreground overlay (active
// wire + marquee), handles edge picking on canvas click, and swaps frame caches.
graph_scope_end :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Graph_State,
	opts: Graph_Opts = {},
	loc := #caller_location,
	opened: bool = false,
) {
	_, _, _ = key, opts, loc
	if !opened || st == nil { return }

	canvas_key := ui.key_from(st.active_key, "canvas")
	sig := ui.signal(ctx, canvas_key)
	local_mouse := st.last_mouse

	// Edge hit-testing (hover & click on empty canvas).
	st.hovered_edge = 0
	best_edge: u64 = 0
	best_dist := f32(8.0)
	curve_buf: [24][2]f32
	ortho_buf: [4][2]f32
	for &e in st.edges_cur {
		p0 := graph_view_to_screen(st.view, e.from_w)
		p3 := graph_view_to_screen(st.view, e.to_w)
		d: f32 = 1e30
		if e.style == .Orthogonal {
			n := graph_orthogonal_points(p0, p3, st.active_opts.direction, ortho_buf[:])
			d = graph_point_to_curve_dist(local_mouse, ortho_buf[:n])
		} else {
			n := graph_bezier_points(p0, p3, st.active_opts.direction, curve_buf[:])
			d = graph_point_to_curve_dist(local_mouse, curve_buf[:n])
		}
		if d < best_dist {
			best_dist = d
			best_edge = e.id
		}
	}
	if best_edge != 0 && sig.hovering {
		st.hovered_edge = best_edge
		for &e in st.edges_cur {
			if e.id == best_edge { e.hovered = true }
		}
	}
	if sig.right_pressed && !st.overlay_hit {
		append(&st.events, Graph_Event{
			kind      = .Canvas_Right_Clicked,
			world_pos = graph_view_to_world(st.view, local_mouse),
		})
	}
	if sig.left_clicked && !st.overlay_hit {
		if best_edge != 0 {
			clear(&st.selected_nodes)
			st.selected_edge = best_edge
			append(&st.events, Graph_Event{kind = .Edge_Selected, edge_id = best_edge})
		} else {
			graph_clear_selection(st)
			append(&st.events, Graph_Event{
				kind      = .Canvas_Clicked,
				world_pos = graph_view_to_world(st.view, local_mouse),
			})
		}
	}

	// Render quick-disconnect `×` button at midpoint of selected edge.
	if st.selected_edge != 0 && !st.active_opts.read_only {
		for e in st.edges_cur {
			if e.id != st.selected_edge { continue }
			p0 := graph_view_to_screen(st.view, e.from_w)
			p3 := graph_view_to_screen(st.view, e.to_w)
			mx := (p0.x + p3.x) * 0.5
			my := (p0.y + p3.y) * 0.5
			btn_sz := ui.dp(ctx, 20)
			btn_k := ui.key_from_i(st.active_key, "edge_del", e.id)
			bsig := ui.signal(ctx, btn_k)
			if bsig.left_clicked {
				append(&st.events, Graph_Event{kind = .Edge_Delete_Requested, edge_id = e.id})
				st.selected_edge = 0
			}
			sty := &st.active_style
			bg := bsig.hovering ? sty.palette[1] : sty.node_bg
			if ui.row_scope(ctx, ui.Options{
				key       = btn_k,
				width     = ui.fixed(btn_sz),
				height    = ui.fixed(btn_sz),
				fixed_pos = {ui.Px(mx) - btn_sz * 0.5, ui.Px(my) - btn_sz * 0.5},
				bg        = bg,
				border    = sty.edge_selected,
				border_w  = 1,
				radius    = btn_sz * 0.5,
				justify   = .Center,
				cross     = .Center,
				clickable = true,
				z         = 3,
			}) {
				ui.label(ctx, "×", ui.Options{
					font       = sty.font,
					font_size  = ui.dp(ctx, 13),
					text_color = sty.text,
					hit        = .Ignore,
				})
			}
			break
		}
	}

	// Foreground layer: live dragged wire + marquee box (above nodes, below Raised overlays).
	ui.custom_draw(ctx, ui.Options{
		width  = ui.fill(),
		height = ui.fill(),
		hit    = .Ignore,
		z      = 4,
	}, draw_graph_foreground, st)

	// Request redraw when any animated edge is visible.
	for e in st.edges_cur {
		if e.animated {
			ui.wake(ctx, ctx.now_ms + 16)
			break
		}
	}

	// Swap current -> previous frame geometry caches.
	clear(&st.nodes_prev)
	for n in st.nodes_cur { append(&st.nodes_prev, n) }
	clear(&st.groups_prev)
	for g in st.groups_cur { append(&st.groups_prev, g) }
	clear(&st.ports_prev)
	for p in st.ports_cur { append(&st.ports_prev, p) }
	zoom_settled := math.abs(st.view.zoom - st.target_view.zoom) <= 0.001
	st.prev_layout_zoom = (!zoom_settled && st.active_opts.smooth_camera) ? st.target_view.zoom : st.view.zoom
	st.last_group_drag_id = st.cur_group_drag_id
	st.last_group_drag_delta = st.cur_group_drag_delta

	ui.context_ext_set(ctx, GRAPH_ACTIVE_EXT_KEY, nil)
	ui.pop_tab_skip(ctx)
	ui.end(ctx)
}

// graph_group declares a translucent tinted backdrop frame that automatically
// wraps `member_ids` (auto-growing/shrinking as member nodes move). Dragging
// its header emits `Group_Moved{group_id, delta}` so the caller can translate
// all member nodes together.
graph_group :: proc(
	ctx: ^ui.Context,
	group_id: u64,
	member_ids: []u64,
	opts: Graph_Group_Opts = {},
	loc := #caller_location,
) {
	st := active_graph(ctx)
	if st == nil || group_id == 0 || len(member_ids) == 0 { return }
	sty := &st.active_style
	z := st.view.zoom

	// Compute world-space bounding box of all member nodes from previous frame.
	x0, y0 := f32(1e30), f32(1e30)
	x1, y1 := f32(-1e30), f32(-1e30)
	found := false
	for mid in member_ids {
		for n in st.nodes_prev {
			if n.id == mid {
				x0 = min(x0, n.pos.x)
				y0 = min(y0, n.pos.y)
				x1 = max(x1, n.pos.x + n.size.x)
				y1 = max(y1, n.pos.y + n.size.y)
				found = true
				break
			}
		}
	}
	if !found { return }

	pad := opts.padding > 0 ? opts.padding : 24.0
	hdr_world := f32(30.0)
	gpos := [2]f32{x0 - pad, y0 - pad - hdr_world}
	gsize := [2]f32{(x1 - x0) + pad * 2, (y1 - y0) + pad * 2 + hdr_world}

	append(&st.groups_cur, Graph_Group_Record{
		id   = group_id,
		pos  = gpos,
		size = gsize,
	})

	sp := graph_view_to_screen(st.view, gpos)
	sw := gsize.x * z
	sh := gsize.y * z
	if sp.x + sw < -16 || sp.x > st.viewport.x + 16 || sp.y + sh < -16 || sp.y > st.viewport.y + 16 {
		return
	}

	col := opts.color != 0 ? opts.color : sty.palette[0]
	bg := with_alpha(col, 20)
	hdr_bg := with_alpha(col, 44)
	bdr := with_alpha(col, 100)

	hdr_k := ui.key_from_i(st.active_key, "grp_hdr", group_id)
	hsig := ui.signal(ctx, hdr_k)
	editing := opts.title_input != nil && !st.active_opts.read_only
	can_drag := !st.active_opts.read_only && !editing && (opts.draggable.? or_else true)
	if !editing && !st.active_opts.read_only && hsig.left_clicked {
		append(&st.events, Graph_Event{kind = .Group_Clicked, group_id = group_id})
	}
	if can_drag && hsig.hovering { ui.cursor_request(ctx, .Grab) }
	if can_drag && hsig.dragging && ui.Button.Left in ctx.mouse_down && ctx.claimant_key == hdr_k {
		if st.dragging_group == 0 {
			st.dragging_group = group_id
			st.drag_start_world = gpos
			st.drag_raw_world = gpos
			st.drag_lock_axis = 0
			st.drag_was_locked = false
			st.latch_x = {}
			st.latch_y = {}
		}
		if st.dragging_group == group_id {
			dw := [2]f32{st.drag_delta.x / z, st.drag_delta.y / z}
			gopts := &st.active_opts
			bypass_mask := gopts.latch_bypass_mods != 0 ? gopts.latch_bypass_mods : ui.Mods_Alt
			bypass := gopts.disable_latch || (ctx.mods & bypass_mask) != 0
			lock_mask := gopts.axis_lock_mods != 0 ? gopts.axis_lock_mods : ui.Mods_Shift
			axis_lock := (ctx.mods & lock_mask) != 0

			if axis_lock && !st.drag_was_locked {
				st.drag_start_world = gpos
				st.drag_raw_world = gpos
				st.drag_lock_axis = 0
			} else if !axis_lock {
				st.drag_lock_axis = 0
			}
			st.drag_was_locked = axis_lock

			if dw.x != 0 || dw.y != 0 {
				lock_x, lock_y := false, false
				if axis_lock {
					st.drag_raw_world.x += dw.x
					st.drag_raw_world.y += dw.y
					if st.drag_lock_axis == 0 {
						adx := math.abs(st.drag_raw_world.x - st.drag_start_world.x)
						ady := math.abs(st.drag_raw_world.y - st.drag_start_world.y)
						if max(adx, ady) >= 2.0 / max(z, 0.01) {
							st.drag_lock_axis = adx >= ady ? 1 : 2
						}
					}
					if st.drag_lock_axis == 1 {
						lock_y = true
						dw.y = 0
					} else if st.drag_lock_axis == 2 {
						lock_x = true
						dw.x = 0
					} else {
						lock_x, lock_y = true, true
						dw = {0, 0}
					}
				}
				if dw.x != 0 || dw.y != 0 {
					next_pos := graph_apply_drag_latch(st, gpos, gsize, dw, z, 0, group_id, member_ids, bypass, lock_x, lock_y)
					moved := [2]f32{next_pos.x - gpos.x, next_pos.y - gpos.y}
					if moved.x != 0 || moved.y != 0 {
						st.cur_group_drag_id = group_id
						st.cur_group_drag_delta = moved
						clear(&st.cur_group_drag_members)
						for mid in member_ids { append(&st.cur_group_drag_members, mid) }
						// Shift group backdrop & ports immediately on this frame so
						// group + member nodes + edges stay pixel-locked with zero lag.
						sp.x += moved.x * z
						sp.y += moved.y * z
						for &p in st.ports_prev {
							for mid in member_ids {
								if p.node_id == mid {
									p.world_pos.x += moved.x
									p.world_pos.y += moved.y
									break
								}
							}
						}
						append(&st.events, Graph_Event{kind = .Group_Moved, group_id = group_id, delta = moved})
					}
				}
			} else if bypass {
				st.guide_x_count = 0
				st.guide_y_count = 0
				st.gap_guide_count = 0
			}
		}
		ui.cursor_request(ctx, .Grabbing)
	}

	rad := ui.Px(clamp(f32(sty.node_radius) * z, 4, 14))
	hdr_h := max(18.0, hdr_world * z)
	// Backdrop frame (non-hitting body so clicks inside still reach canvas/marquee).
	ui.box(ctx, ui.Options{
		width     = ui.fixed(ui.Px(sw)),
		height    = ui.fixed(ui.Px(sh)),
		fixed_pos = {ui.Px(sp.x), ui.Px(sp.y)},
		bg        = bg,
		border    = bdr,
		border_w  = 1,
		radius    = rad,
		hit       = .Ignore,
	}, loc = loc)
	// Separate clickable header bar sitting at the top of the frame.
	if ui.row_scope(ctx, ui.Options{
		key        = hdr_k,
		width      = ui.fixed(ui.Px(sw)),
		height     = ui.fixed(ui.Px(hdr_h)),
		fixed_pos  = {ui.Px(sp.x), ui.Px(sp.y)},
		pad        = ui.pad_xy(ui.Px(10 * z), ui.Px(4 * z)),
		bg         = hdr_bg,
		radii4     = {rad, rad, 0, 0},
		radii4_set = true,
		cross      = .Center,
		clickable  = can_drag,
	}) {
		if editing {
			edit_k := ui.key_from_i(st.active_key, "grp_edit", group_id)
			if st.active_rename_group != group_id {
				st.active_rename_group = group_id
				opts.title_input.anchor = 0
				opts.title_input.head = i32(len(opts.title_input.text))
				ui.set_focus(ctx, edit_k)
			}
			res := text_input(ctx, edit_k, ui.Options{
				width  = ui.fill(),
				height = ui.fixed(ui.Px(max(14.0, hdr_h - 4.0))),
				pad    = ui.pad_xy(ui.Px(4 * z), 0),
				cross  = .Center,
			}, {
				no_esc_unfocus = true,
				max_len        = 64,
			}, opts.title_input, {
				bg           = with_alpha(sty.node_bg, 220),
				font         = sty.font,
				font_size    = ui.Px(max(9.0, f32(ui.dp(ctx, 12)) * z)),
				text_color   = sty.text,
				border       = col,
				focus_border = col,
				border_w     = 1,
				radius       = ui.Px(4 * z),
			})
			esc := false
			if ctx.focus_id == edit_k {
				for ev in ctx.events {
					if ev.kind == .Key && ev.code == .Escape && ev.frame_seen == u32(ctx.frame_no) {
						esc = true
						break
					}
				}
			}
			if esc {
				ui.set_focus(ctx, 0)
				st.active_rename_group = 0
				append(&st.events, Graph_Event{kind = .Group_Rename_Cancelled, group_id = group_id})
			} else if res.committed || res.focus_lost {
				if res.committed { ui.set_focus(ctx, 0) }
				st.active_rename_group = 0
				append(&st.events, Graph_Event{kind = .Group_Renamed, group_id = group_id})
			}
		} else if len(opts.title) > 0 && z >= 0.35 {
			ui.label(ctx, opts.title, ui.Options{
				font       = sty.font,
				font_size  = ui.Px(f32(ui.dp(ctx, 12)) * z),
				wrap       = .None,
				hinting    = .Off,
				text_color = sty.text,
				hit        = .Ignore,
			})
		}
	}
}

// graph_edge registers a directed edge between `(from_node, from_port)` and
// `(to_node, to_port)` to be rendered in the graph's edge layer.
graph_edge :: proc(
	ctx: ^ui.Context,
	edge_id: u64,
	from_node, from_port: u64,
	to_node, to_port: u64,
	opts: Graph_Edge_Opts = {},
) {
	_ = ctx
	st := active_graph(ctx)
	if st == nil || edge_id == 0 { return }

	fp, fok := find_port_prev(st, from_node, from_port)
	tp, tok := find_port_prev(st, to_node, to_port)
	if !fok || !tok { return }

	col := opts.color
	if col == 0 { col = fp.color }
	sel := st.selected_edge == edge_id
	lit := graph_is_selected(st, from_node) || graph_is_selected(st, to_node) ||
	       st.hovered_node == from_node || st.hovered_node == to_node

	append(&st.edges_cur, Graph_Edge_Record{
		id        = edge_id,
		from_node = from_node,
		from_port = from_port,
		to_node   = to_node,
		to_port   = to_port,
		from_w    = fp.world_pos,
		to_w      = tp.world_pos,
		style     = opts.style,
		color     = col,
		width     = opts.width,
		label     = opts.label,
		arrow     = opts.arrow,
		animated  = opts.animated,
		selected  = sel,
		hovered   = st.hovered_edge == edge_id,
		lit       = lit,
	})
}

// graph_node_scope declares an elevated, themed node card at world position
// `pos^`. Any `ui.*` / `wdg.*` widgets declared inside the scope render inside
// the node's body. Returns false when viewport-culled.
@(deferred_in_out = graph_node_scope_end)
graph_node_scope :: proc(
	ctx: ^ui.Context,
	node_id: u64,
	pos: ^[2]f32,
	opts: Graph_Node_Opts = {},
	loc := #caller_location,
) -> bool {
	st := active_graph(ctx)
	if st == nil || pos == nil || node_id == 0 { return false }
	sty := &st.active_style
	z := st.view.zoom

	nw := f32(ui.dp(ctx, opts.width > 0 ? opts.width : 248.0))
	nh := f32(ui.dp(ctx, opts.min_height > 0 ? opts.min_height : 84.0))
	accent := opts.accent != 0 ? opts.accent : sty.palette[0]
	selected := graph_is_selected(st, node_id)

	// Derive each node's world size from its previous-frame laid-out rect divided
	// by the layout zoom `prev_layout_zoom` actually used on that frame. That way
	// ports, edges, and group backdrops track card content/LOD changes immediately
	// (even mid-zoom) without waiting for smooth-camera animations to settle.
	zoom_settled := math.abs(st.view.zoom - st.target_view.zoom) <= 0.001
	node_key := ui.key_from_i(st.active_key, "node", node_id)
	prev_lz := st.prev_layout_zoom > 0.001 ? st.prev_layout_zoom : z
	if pr, has_pr := ui.last_rect(ctx, node_key); has_pr && pr.w > 1 && pr.h > 1 && prev_lz > 0.01 {
		nw = max(nw, f32(pr.w) / prev_lz)
		nh = max(nh, f32(pr.h) / prev_lz)
	} else {
		for prev in st.nodes_prev {
			if prev.id == node_id {
				nw = max(nw, prev.size.x)
				nh = max(nh, prev.size.y)
				break
			}
		}
	}

	// Apply active group drag delta directly to member nodes so dragging a
	// group moves its members automatically (without requiring manual event
	// handling from callers).
	if st.cur_group_drag_id != 0 && (st.cur_group_drag_delta.x != 0 || st.cur_group_drag_delta.y != 0) {
		for mid in st.cur_group_drag_members {
			if mid == node_id {
				pos.x += st.cur_group_drag_delta.x
				pos.y += st.cur_group_drag_delta.y
				break
			}
		}
	}

	// Apply multi-node drag delta from the primary dragged node.
	if st.dragging_node != 0 && st.dragging_node != node_id && selected {
		dw := [2]f32{st.drag_delta.x / z, st.drag_delta.y / z}
		if dw.x != 0 || dw.y != 0 {
			pos.x += dw.x
			pos.y += dw.y
			append(&st.events, Graph_Event{kind = .Node_Moved, node_id = node_id, world_pos = pos^, delta = dw})
		}
	}

	// Record node & port positions even when culled (so edges & minimap stay exact).
	append(&st.nodes_cur, Graph_Node_Record{
		id       = node_id,
		pos      = pos^,
		size     = {nw, nh},
		accent   = accent,
		selected = selected,
	})

	// Count ports per side to distribute evenly along each edge.
	side_counts: [4]int
	for p in opts.ports { side_counts[int(p.side)] += 1 }
	side_seen: [4]int
	for p in opts.ports {
		si := int(p.side)
		idx := side_seen[si]
		side_seen[si] += 1
		frac := f32(idx + 1) / f32(side_counts[si] + 1)
		wp: [2]f32
		switch p.side {
		case .Left:   wp = {pos.x, pos.y + nh * frac}
		case .Right:  wp = {pos.x + nw, pos.y + nh * frac}
		case .Top:    wp = {pos.x + nw * frac, pos.y}
		case .Bottom: wp = {pos.x + nw * frac, pos.y + nh}
		}
		append(&st.ports_cur, Graph_Port_Record{
			node_id   = node_id,
			port_id   = p.id,
			side      = p.side,
			world_pos = wp,
			color     = p.color != 0 ? p.color : accent,
		})
	}

	// Viewport culling.
	sp := graph_view_to_screen(st.view, pos^)
	sw := nw * z
	sh := nh * z
	if sp.x + sw < -32 || sp.x > st.viewport.x + 32 || sp.y + sh < -32 || sp.y > st.viewport.y + 32 {
		return false
	}

	// Handle node selection, double-click, and magnetic-latching drag.
	nsig := ui.signal(ctx, node_key)
	if nsig.hovering { st.hovered_node = node_id }
	if nsig.left_clicked {
		add := (nsig.press_mods & (ui.Mods_Shift | ui.Mods_Ctrl)) != 0
		graph_select_node(st, node_id, add)
		selected = graph_is_selected(st, node_id)
		append(&st.events, Graph_Event{kind = .Node_Selected, node_id = node_id})
	}
	if nsig.double_clicked {
		append(&st.events, Graph_Event{kind = .Node_Double_Clicked, node_id = node_id})
	}

	can_drag := !st.active_opts.read_only && (opts.draggable.? or_else true)
	if can_drag && nsig.dragging && ui.Button.Left in ctx.mouse_down && ctx.claimant_key == node_key && !st.panning && !st.wire_active {
		if st.dragging_node == 0 {
			st.dragging_node = node_id
			st.drag_start_world = pos^
			st.drag_raw_world = pos^
			st.drag_lock_axis = 0
			st.drag_was_locked = false
			st.latch_x = {}
			st.latch_y = {}
			if !selected {
				graph_select_node(st, node_id, false)
				selected = true
			}
		}
		if st.dragging_node == node_id {
			dw_x := st.drag_delta.x / z
			dw_y := st.drag_delta.y / z
			gopts := &st.active_opts
			bypass_mask := gopts.latch_bypass_mods != 0 ? gopts.latch_bypass_mods : ui.Mods_Alt
			bypass := gopts.disable_latch || (ctx.mods & bypass_mask) != 0
			lock_mask := gopts.axis_lock_mods != 0 ? gopts.axis_lock_mods : ui.Mods_Shift
			axis_lock := (ctx.mods & lock_mask) != 0

			if axis_lock && !st.drag_was_locked {
				st.drag_start_world = pos^
				st.drag_raw_world = pos^
				st.drag_lock_axis = 0
			} else if !axis_lock {
				st.drag_lock_axis = 0
			}
			st.drag_was_locked = axis_lock

			if dw_x != 0 || dw_y != 0 {
				lock_x, lock_y := false, false
				if axis_lock {
					st.drag_raw_world.x += dw_x
					st.drag_raw_world.y += dw_y
					if st.drag_lock_axis == 0 {
						adx := math.abs(st.drag_raw_world.x - st.drag_start_world.x)
						ady := math.abs(st.drag_raw_world.y - st.drag_start_world.y)
						if max(adx, ady) >= 2.0 / max(z, 0.01) {
							st.drag_lock_axis = adx >= ady ? 1 : 2
						}
					}
					if st.drag_lock_axis == 1 {
						lock_y = true
						dw_y = 0
					} else if st.drag_lock_axis == 2 {
						lock_x = true
						dw_x = 0
					} else {
						lock_x, lock_y = true, true
						dw_x, dw_y = 0, 0
					}
				}
				if dw_x != 0 || dw_y != 0 {
					old_pos := pos^
					next_pos := graph_apply_drag_latch(st, pos^, {nw, nh}, {dw_x, dw_y}, z, node_id, 0, nil, bypass, lock_x, lock_y)
					pos^ = next_pos
					moved := [2]f32{pos.x - old_pos.x, pos.y - old_pos.y}
					if moved.x != 0 || moved.y != 0 {
						append(&st.events, Graph_Event{kind = .Node_Moved, node_id = node_id, world_pos = pos^, delta = moved})
					}
				}
			} else if bypass {
				st.guide_x_count = 0
				st.guide_y_count = 0
				st.gap_guide_count = 0
			}
			ui.cursor_request(ctx, .Grabbing)
		}
	}

	// Render port sockets (outside/straddling card edge, clickable for wiring).
	port_d := clamp(10.0 * z, 7.0, 14.0)
	side_seen = {}
	for p in opts.ports {
		si := int(p.side)
		idx := side_seen[si]
		side_seen[si] += 1
		frac := f32(idx + 1) / f32(side_counts[si] + 1)
		px, py: f32
		switch p.side {
		case .Left:   px, py = sp.x - port_d * 0.5, sp.y + sh * frac - port_d * 0.5
		case .Right:  px, py = sp.x + sw - port_d * 0.5, sp.y + sh * frac - port_d * 0.5
		case .Top:    px, py = sp.x + sw * frac - port_d * 0.5, sp.y - port_d * 0.5
		case .Bottom: px, py = sp.x + sw * frac - port_d * 0.5, sp.y + sh - port_d * 0.5
		}
		pk := ui.key_from_i(node_key, "port", p.id)
		psig := ui.signal(ctx, pk)
		is_snap := st.wire_active && st.wire_hover_node == node_id && st.wire_hover_port == p.id
		if !st.active_opts.read_only {
			if psig.hovering { ui.cursor_request(ctx, .Grab) }
			if psig.dragging && ui.Button.Left in ctx.mouse_down && ctx.claimant_key == pk {
				if !st.wire_active {
					st.wire_active = true
					st.wire_from_node = node_id
					st.wire_from_port = p.id
					st.wire_from_side = p.side
					st.wire_from_color = p.color != 0 ? p.color : accent
					switch p.side {
					case .Left:   st.wire_from_world = {pos.x, pos.y + nh * frac}
					case .Right:  st.wire_from_world = {pos.x + nw, pos.y + nh * frac}
					case .Top:    st.wire_from_world = {pos.x + nw * frac, pos.y}
					case .Bottom: st.wire_from_world = {pos.x + nw * frac, pos.y + nh}
					}
				}
			}
		}
		d := (psig.hovering || is_snap) ? port_d * 1.35 : port_d
		off := (d - port_d) * 0.5
		pcol := p.color != 0 ? p.color : accent
		ui.box(ctx, ui.Options{
			key       = pk,
			width     = ui.fixed(ui.Px(d)),
			height    = ui.fixed(ui.Px(d)),
			fixed_pos = {ui.Px(px - off), ui.Px(py - off)},
			bg        = pcol,
			border    = sty.node_bg,
			border_w  = ui.Px(max(1.5, 2.0 * z)),
			radius    = ui.Px(d * 0.5),
			clickable = !st.active_opts.read_only,
			z         = selected ? 2 : 1,
		})
	}

	// Card border & elevation styling.
	bdr_col := sty.node_border
	bdr_w := max(f32(sty.border_w), 1.0)
	if selected {
		bdr_col = accent
		bdr_w = max(bdr_w * 2.0, 2.0)
	} else if nsig.hovering {
		bdr_col = with_alpha(accent, 190)
		bdr_w = max(bdr_w * 1.5, 1.5)
	}

	// During smooth zoom transitions, lay out the card at its settled target
	// zoom and scale continuously via GPU `paint_scale` about TopLeft so text,
	// chips, borders, and child widgets zoom smoothly as one unit with zero
	// layout jitter, landing at paint_scale == 1.0 (crisp native rasterization).
	lz := (!zoom_settled && st.active_opts.smooth_camera) ? st.target_view.zoom : z
	pscale := (!zoom_settled && st.active_opts.smooth_camera && lz > 0.001) ? (z / lz) : f32(0)

	rad := ui.Px(clamp(f32(sty.node_radius) * lz, 4, 14))
	min_w := ui.dp(ctx, opts.width > 0 ? opts.width : 248.0) * ui.Px(lz)
	min_h := ui.dp(ctx, opts.min_height > 0 ? opts.min_height : 84.0) * ui.Px(lz)
	_ = ui.column(ctx, ui.Options{
		key         = node_key,
		width       = ui.Sizing{kind = .Fit, min = min_w, max = ui.inf_px()},
		height      = ui.Sizing{kind = .Fit, min = min_h, max = ui.inf_px()},
		cross       = .Stretch,
		fixed_pos   = {ui.Px(sp.x), ui.Px(sp.y)},
		paint_scale = pscale,
		squish_at   = .TopLeft,
		clip        = .Local,
		bg          = sty.node_bg,
		border      = bdr_col,
		border_w    = ui.Px(bdr_w),
		radius      = rad,
		shadow      = ui.rgba(0, 0, 0, selected ? 110 : 70),
		shadow_blur = ui.Px(clamp(14.0 * lz, 3, 24)),
		shadow_dy   = ui.Px(clamp(4.0 * lz, 1, 8)),
		clickable   = true,
		z           = selected ? 2 : 1,
	}, loc = loc)
	ui.debug_name_static(ctx, "graph_node", loc = loc)

	// Top accent stripe (3px high, chart-card look).
	ui.box(ctx, ui.Options{
		width  = ui.fill(),
		height = ui.fixed(ui.Px(max(2.0, 3.0 * lz))),
		bg     = accent,
		hit    = .Ignore,
	})

	// Default polished header (title, category pill, status dot, subtitle).
	if !opts.hide_header && (len(opts.title) > 0 || len(opts.category) > 0 || opts.status != .None) {
		hdr_pad_x := ui.dp(ctx, 10) * ui.Px(lz)
		hdr_pad_y := ui.dp(ctx, 7) * ui.Px(lz)
		if ui.column_scope(ctx, ui.Options{
			width  = ui.fit(),
			height = ui.fit(),
			cross  = .Stretch,
			pad    = ui.pad_xy(hdr_pad_x, hdr_pad_y),
			gap    = ui.Px(2 * lz),
			bg     = with_alpha(accent, 22),
			hit    = .Ignore,
		}) {
			if ui.row_scope(ctx, ui.Options{
				width  = ui.fit(),
				height = ui.fit(),
				gap    = ui.Px(8 * lz),
				cross  = .Center,
				hit    = .Ignore,
			}) {
				if opts.status != .None {
					dot := ui.Px(clamp(7.0 * lz, 4, 10))
					ui.box(ctx, ui.Options{
						width  = ui.fixed(dot),
						height = ui.fixed(dot),
						bg     = status_color(sty, opts.status),
						radius = dot * 0.5,
						hit    = .Ignore,
					})
				}
				if len(opts.title) > 0 && lz >= 0.3 {
					ui.label(ctx, opts.title, ui.Options{
						width      = ui.fit(),
						font       = sty.font,
						font_size  = ui.Px(f32(ui.dp(ctx, 13)) * lz),
						wrap       = .None,
						hinting    = .Off,
						text_color = sty.text,
						hit        = .Ignore,
					})
				}
				ui.box(ctx, ui.Options{width = ui.grow(), hit = .Ignore})
				if len(opts.category) > 0 && lz >= 0.5 {
					if ui.row_scope(ctx, ui.Options{
						width  = ui.fit(),
						height = ui.fit(),
						pad    = ui.pad_xy(ui.Px(6 * lz), ui.Px(2 * lz)),
						bg     = with_alpha(accent, 44),
						radius = ui.Px(4 * lz),
						hit    = .Ignore,
					}) {
						ui.label(ctx, opts.category, ui.Options{
							font       = sty.mono_font,
							font_size  = ui.Px(f32(ui.dp(ctx, 10)) * lz),
							wrap       = .None,
							hinting    = .Off,
							text_color = sty.text,
							hit        = .Ignore,
						})
					}
				}
			}
			if len(opts.subtitle) > 0 && lz >= 0.45 {
				ui.label(ctx, opts.subtitle, ui.Options{
					width      = ui.fit(),
					font       = sty.font,
					font_size  = ui.Px(f32(ui.dp(ctx, 11)) * lz),
					wrap       = .None,
					hinting    = .Off,
					text_color = sty.text_dim,
					hit        = .Ignore,
				})
			}
		}
	}

	// Open body container for caller's arbitrary widgets. Temporarily scale
	// `ctx.scale` by `lz` so every `wdg.*` widget (`toggle`, `kv_row`, `button`,
	// `progress`, `sparkline`, etc.) scales 1:1 with the node and zooms smoothly
	// under `paint_scale` with zero boilerplate; restored in `graph_node_scope_end`.
	_ = ui.column(ctx, ui.Options{
		width  = ui.fit(),
		height = ui.fit(),
		cross  = .Stretch,
		pad    = ui.pad_xy(ui.dp(ctx, 10) * ui.Px(lz), ui.dp(ctx, 8) * ui.Px(lz)),
		gap    = ui.dp(ctx, 6) * ui.Px(lz),
	})
	st.saved_ctx_scale = ctx.scale
	ctx.scale = st.saved_ctx_scale * lz
	return true
}

// graph_node_scope_end closes the body and card opened by `graph_node_scope`.
graph_node_scope_end :: proc(
	ctx: ^ui.Context,
	node_id: u64,
	pos: ^[2]f32,
	opts: Graph_Node_Opts = {},
	loc := #caller_location,
	opened: bool = false,
) {
	_, _, _, _ = node_id, pos, opts, loc
	if !opened { return }
	if st := active_graph(ctx); st != nil && st.saved_ctx_scale > 0 {
		ctx.scale = st.saved_ctx_scale
		st.saved_ctx_scale = 0
	}
	ui.end(ctx) // body
	ui.end(ctx) // card
}

// --- Standalone opt-in floating widgets ---

@(private = "file")
corner_fixed_pos :: proc(viewport: [2]f32, w, h, margin: f32, corner: Graph_Corner) -> ui.Vec2 {
	switch corner {
	case .Top_Left:     return {ui.Px(margin), ui.Px(margin)}
	case .Top_Right:    return {ui.Px(max(margin, viewport.x - w - margin)), ui.Px(margin)}
	case .Bottom_Left:  return {ui.Px(margin), ui.Px(max(margin, viewport.y - h - margin))}
	case .Bottom_Right: return {ui.Px(max(margin, viewport.x - w - margin)), ui.Px(max(margin, viewport.y - h - margin))}
	}
	return {ui.Px(margin), ui.Px(margin)}
}

@(private = "file")
draw_graph_minimap_content :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	st := cast(^Graph_State)user
	if st == nil || rect.w <= 12 || rect.h <= 12 { return }
	sty := &st.active_style
	b, bok := graph_node_bounds_prev(st)
	if !bok { return }

	pad_w := max((b.x1 - b.x0) * 0.16, 100.0)
	pad_h := max((b.y1 - b.y0) * 0.16, 100.0)
	wx0, wy0 := b.x0 - pad_w, b.y0 - pad_h
	wx1, wy1 := b.x1 + pad_w, b.y1 + pad_h
	span_x := max(wx1 - wx0, 1.0)
	span_y := max(wy1 - wy0, 1.0)

	inner_pad := f32(10.0)
	mw := max(f32(rect.w) - inner_pad * 2, 1.0)
	mh := max(f32(rect.h) - inner_pad * 2, 1.0)
	scale := min(mw / span_x, mh / span_y)
	ox := inner_pad + (mw - span_x * scale) * 0.5
	oy := inner_pad + (mh - span_y * scale) * 0.5

	// 1. Faint topology edges so the graph structure is readable at a glance.
	edge_c := ui.linear(sty.text_dim)
	edge_c.a = 0.28
	for e in st.edges_cur {
		x0 := ox + (e.from_w.x - wx0) * scale
		y0 := oy + (e.from_w.y - wy0) * scale
		x1 := ox + (e.to_w.x - wx0) * scale
		y1 := oy + (e.to_w.y - wy0) * scale
		ui.dl_line(dl, {ui.Px(x0), ui.Px(y0)}, {ui.Px(x1), ui.Px(y1)}, edge_c, 1.0)
	}

	// 2. Rounded node pills with subtle accent top-edge.
	for n in st.nodes_prev {
		nx := ox + (n.pos.x - wx0) * scale
		ny := oy + (n.pos.y - wy0) * scale
		nw := max(n.size.x * scale, 5.0)
		nh := max(n.size.y * scale, 3.5)
		fill_c := ui.linear(n.selected ? n.accent : sty.node_header_bg)
		fill_c.a = n.selected ? 0.92 : 0.85
		bdr_c := ui.linear(n.accent)
		bdr_c.a = n.selected ? 1.0 : 0.55
		ui.dl_rect(dl, {ui.Px(nx), ui.Px(ny), ui.Px(nw), ui.Px(nh)}, fill_c, {2, 2, 2, 2}, bdr_c, 1.0)
	}

	// 3. Viewport lens: subtle dimmed mask outside the active viewport +
	//    crisp corner-accented frame.
	if st.viewport.x > 1 && st.viewport.y > 1 {
		v0 := graph_view_to_world(st.view, {0, 0})
		v1 := graph_view_to_world(st.view, st.viewport)
		rx0 := clamp(ox + (v0.x - wx0) * scale, 0, f32(rect.w))
		ry0 := clamp(oy + (v0.y - wy0) * scale, 0, f32(rect.h))
		rx1 := clamp(ox + (v1.x - wx0) * scale, 0, f32(rect.w))
		ry1 := clamp(oy + (v1.y - wy0) * scale, 0, f32(rect.h))
		if rx1 > rx0 + 2 && ry1 > ry0 + 2 {
			mask := r.Color{0, 0, 0, 0.28}
			w := f32(rect.w)
			h := f32(rect.h)
			if ry0 > 0 { ui.dl_rect(dl, {0, 0, ui.Px(w), ui.Px(ry0)}, mask) }
			if ry1 < h { ui.dl_rect(dl, {0, ui.Px(ry1), ui.Px(w), ui.Px(h - ry1)}, mask) }
			if rx0 > 0 { ui.dl_rect(dl, {0, ui.Px(ry0), ui.Px(rx0), ui.Px(ry1 - ry0)}, mask) }
			if rx1 < w { ui.dl_rect(dl, {ui.Px(rx1), ui.Px(ry0), ui.Px(w - rx1), ui.Px(ry1 - ry0)}, mask) }

			frame_c := ui.linear(sty.text)
			frame_c.a = 0.65
			ui.dl_rect_stroke(dl, {ui.Px(rx0), ui.Px(ry0), ui.Px(rx1 - rx0), ui.Px(ry1 - ry0)}, frame_c, 1.0, {2, 2, 2, 2})
		}
	}
}

// graph_minimap renders a standalone, opt-in frosted-glass minimap widget
// showing all nodes and the current viewport. Click or drag inside the minimap
// to pan the graph camera.
graph_minimap :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Graph_State,
	opts: Graph_Minimap_Opts = {},
	loc := #caller_location,
) {
	if st == nil || key == 0 { return }
	sty := st.active_style.border != 0 ? st.active_style : graph_style_default(ctx)
	mw := f32(ui.dp(ctx, opts.width > 0 ? opts.width : 176))
	mh := f32(ui.dp(ctx, opts.height > 0 ? opts.height : 116))
	margin := f32(ui.dp(ctx, opts.margin > 0 ? opts.margin : 14))

	sig := ui.signal(ctx, key)
	if sig.hovering || sig.dragging { st.overlay_hit = true }
	if (sig.pressed || sig.dragging) && ui.Button.Left in ctx.mouse_down {
		if mr, has_mr := ui.last_rect(ctx, key); has_mr && mr.w > 8 && mr.h > 8 {
			if b, bok := graph_node_bounds_prev(st); bok {
				pad_w := max((b.x1 - b.x0) * 0.12, 80.0)
				pad_h := max((b.y1 - b.y0) * 0.12, 80.0)
				wx0, wy0 := b.x0 - pad_w, b.y0 - pad_h
				span_x := max((b.x1 + pad_w) - wx0, 1.0)
				span_y := max((b.y1 + pad_h) - wy0, 1.0)
				inner := f32(6.0)
				scale := min((f32(mr.w) - inner * 2) / span_x, (f32(mr.h) - inner * 2) / span_y)
				ox := inner + (f32(mr.w) - inner * 2 - span_x * scale) * 0.5
				oy := inner + (f32(mr.h) - inner * 2 - span_y * scale) * 0.5
				lx := f32(ctx.mouse.x - mr.x)
				ly := f32(ctx.mouse.y - mr.y)
				world_x := wx0 + (lx - ox) / scale
				world_y := wy0 + (ly - oy) / scale
				z := st.target_view.zoom
				st.target_view.pan = {st.viewport.x * 0.5 - world_x * z, st.viewport.y * 0.5 - world_y * z}
				st.view.pan = st.target_view.pan
			}
		}
	}

	pos := corner_fixed_pos(st.viewport, mw, mh, margin, opts.corner)
	_ = ui.column(ctx, ui.Options{
		key         = key,
		width       = ui.fixed(ui.Px(mw)),
		height      = ui.fixed(ui.Px(mh)),
		fixed_pos   = pos,
		clip        = .Local,
		bg          = sty.bg,
		border      = sty.overlay_border,
		border_w    = 1,
		radius      = sty.node_radius,
		shadow      = ui.rgba(0, 0, 0, 90),
		shadow_blur = ui.dp(ctx, 14),
		shadow_dy   = ui.dp(ctx, 4),
		clickable   = true,
		layer       = .Raised,
		z           = 0,
	}, loc = loc)
	ui.custom_draw(ctx, ui.Options{
		width  = ui.fill(),
		height = ui.fill(),
		hit    = .Ignore,
	}, draw_graph_minimap_content, st)
	ui.end(ctx)
}

@(private = "file")
graph_zoom_format :: proc(buf: []u8, raw: i64, decimals: u8, user: rawptr) -> string {
	_, _ = decimals, user
	return fmt.bprintf(buf, "%d%%", raw)
}

@(private = "file")
graph_zoom_parse :: proc(text: string, decimals: u8, user: rawptr) -> (i64, bool) {
	_ = user
	trimmed := strings.trim_space(text)
	trimmed = strings.trim_suffix(trimmed, "%")
	trimmed = strings.trim_space(trimmed)
	return fixed_parse(trimmed, decimals)
}

// graph_controls renders a standalone, opt-in frosted-glass camera control pill
// (Zoom −, clickable/editable/scrubbable percentage, Zoom +, Fit, and optional
// Auto-layout button).
graph_controls :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Graph_State,
	opts: Graph_Controls_Opts = {},
	loc := #caller_location,
) {
	if st == nil || key == 0 { return }
	sty := st.active_style.border != 0 ? st.active_style : graph_style_default(ctx)
	margin := f32(ui.dp(ctx, opts.margin > 0 ? opts.margin : 14))
	ch := f32(ui.dp(ctx, 32))
	cw := f32(ui.dp(ctx, opts.show_auto_layout ? 256 : 206))

	pos := corner_fixed_pos(st.viewport, cw, ch, margin, opts.corner)
	min_z := st.active_opts.min_zoom > 0 ? st.active_opts.min_zoom : 0.2
	max_z := st.active_opts.max_zoom > 0 ? st.active_opts.max_zoom : 2.5
	center := [2]f32{st.viewport.x * 0.5, st.viewport.y * 0.5}

	node := ui.row(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.Px(ch)),
		fixed_pos = pos,
		pad       = ui.pad_xy(ui.dp(ctx, 6), ui.dp(ctx, 3)),
		gap       = ui.dp(ctx, 4),
		cross     = .Center,
		bg        = overlay_blur_active(sty.overlay_bg, sty.overlay_blur) ? 0 : sty.overlay_bg,
		border    = sty.overlay_border,
		border_w  = 1,
		radius    = ui.Px(ch * 0.5),
		clickable = true,
		layer     = .Raised,
		z         = 0,
	}, loc = loc)
	apply_overlay_backdrop(ctx, node, sty.overlay_bg, sty.overlay_blur, sty.overlay_noise)
	if true {
		defer ui.end(ctx)
		if ui.hovered(ctx, key) || st.zoom_input.editing || st.zoom_input.dragging {
			st.overlay_hit = true
		}
		if button(ctx, ui.key_from(key, "zout"), "−", .Ghost) {
			st.target_view = graph_view_zoom_about(st.target_view, center, 0.85, min_z, max_z)
			if !st.active_opts.smooth_camera { st.view = st.target_view }
		}
		disp_z := (st.zoom_input.editing || st.zoom_input.dragging) ? st.target_view.zoom : st.view.zoom
		zoom_pct := i64(math.round(disp_z * 100.0))
		if ui.row_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 56)), height = ui.fit()}) {
			if number_input_fixed(ctx, ui.key_from(key, "zpct"), &zoom_pct, &st.zoom_input, {
				decimals    = 0,
				has_min     = true,
				min_val     = i64(math.round(min_z * 100.0)),
				has_max     = true,
				max_val     = i64(math.round(max_z * 100.0)),
				step        = 5,
				speed       = 0.75,
				latch_step  = 25,
				format_proc = graph_zoom_format,
				parse_proc  = graph_zoom_parse,
				sem_label   = "Zoom percentage",
			}, {
				bg         = 0,
				bg_hover   = with_alpha(sty.node_header_bg, 140),
				bg_active  = sty.node_header_bg,
				border     = 0,
				border_w   = 1,
				radius     = ui.dp(ctx, 6),
				height     = ui.dp(ctx, 24),
				pad_x      = ui.dp(ctx, 4),
				font       = sty.mono_font,
				font_size  = ui.dp(ctx, 11),
				text_color = sty.text,
			}) {
				new_z := clamp(f32(zoom_pct) / 100.0, min_z, max_z)
				if st.target_view.zoom > 0.001 {
					factor := new_z / st.target_view.zoom
					st.target_view = graph_view_zoom_about(st.target_view, center, factor, min_z, max_z)
					st.target_view.zoom = new_z
					if !st.active_opts.smooth_camera || st.zoom_input.dragging {
						st.view = st.target_view
					}
				}
			}
		}
		if button(ctx, ui.key_from(key, "zin"), "+", .Ghost) {
			st.target_view = graph_view_zoom_about(st.target_view, center, 1.18, min_z, max_z)
			if !st.active_opts.smooth_camera { st.view = st.target_view }
		}
		if button(ctx, ui.key_from(key, "fit"), "Fit", .Ghost) {
			graph_fit(st)
		}
		if opts.show_auto_layout {
			if button(ctx, ui.key_from(key, "auto"), "Auto", .Ghost) {
				append(&st.events, Graph_Event{kind = .Auto_Layout_Requested})
			}
		}
	}
}

// graph_overlay_scope opens a floating frosted-glass overlay container above
// the graph canvas (e.g. for a node inspector, quick-add menu, or action pill)
// without letting pointer clicks fall through to canvas pan/zoom.
@(deferred_in_out = graph_overlay_scope_end)
graph_overlay_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	fixed_pos: ui.Vec2,
	width: ui.Sizing = {},
	height: ui.Sizing = {},
	layer: ui.Layer = .Raised,
	loc := #caller_location,
) -> bool {
	st := active_graph(ctx)
	sty := (st != nil && st.active_style.border != 0) ? st.active_style : graph_style_default(ctx)
	if st != nil && ui.hovered(ctx, key) { st.overlay_hit = true }
	w := width.kind != .Unset ? width : ui.fit()
	h := height.kind != .Unset ? height : ui.fit()
	node := ui.column(ctx, ui.Options{
		key       = key,
		width     = w,
		height    = h,
		fixed_pos = fixed_pos,
		pad       = ui.pad_all(ui.dp(ctx, 10)),
		gap       = ui.dp(ctx, 6),
		bg        = overlay_blur_active(sty.overlay_bg, sty.overlay_blur) ? 0 : sty.overlay_bg,
		border    = sty.overlay_border,
		border_w  = 1,
		radius    = sty.node_radius,
		clickable = true,
		layer     = layer,
		z         = 4,
	}, loc = loc)
	apply_overlay_backdrop(ctx, node, sty.overlay_bg, sty.overlay_blur, sty.overlay_noise)
	return true
}

graph_overlay_scope_end :: proc(
	ctx: ^ui.Context,
	key: u64,
	fixed_pos: ui.Vec2,
	width: ui.Sizing = {},
	height: ui.Sizing = {},
	layer: ui.Layer = .Raised,
	loc := #caller_location,
	opened: bool = false,
) {
	_, _, _, _, _, _ = key, fixed_pos, width, height, layer, loc
	if !opened { return }
	ui.end(ctx)
}

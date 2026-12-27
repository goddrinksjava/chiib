package main

// graph — interactive node graph editor with viewport-culled declaration,
// custom layout stage, Draw_List grid and decimated minimap, Bezier ribbon
// edges (ui.path), port grabs, marquee selection, and zoom-compensated text.

import "core:fmt"
import "core:math"
import "core:os"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import sh "chiib:shell"

NODE_COUNT :: 240
EDGE_COUNT :: 320
MAX_EDGES :: 640
RIBBON_STEPS :: 28
PLACE_MAX :: 1024

Node_Model :: struct {
	wx, wy: f32,
	ww, wh: f32,
}

Edge_Model :: struct {
	from, to: i32,
	color:    u8,
}

State :: struct {
	nodes: [NODE_COUNT]Node_Model,
	edges: [MAX_EDGES]Edge_Model,
	edge_count: int,
	selected: [NODE_COUNT]bool,
	pan: Vec2,
	zoom: f32,
	font: t.Font_Id,
	place_slots: [PLACE_MAX]Vec2,
	place_count: int,
	viewport: Vec2,
	world_min: Vec2,
	world_max: Vec2,
	world_content: Vec2,
	minimap_rect: ui.Rect,
	marquee_active: bool,
	marquee_start: Vec2,
	marquee_end: Vec2,
	dragging_node: i32,
	wire_from: i32,
	space_down: bool,
	last_mouse: Vec2,
	visible_nodes: int,
	visible_edges: int,
	hud_buf: [128]byte,
	zoom_buf: [64]byte,
}

Vec2 :: ui.Vec2

BASE_KEY :: u64(0x6A4B0001)

node_key :: proc(i: i32) -> u64 { return ui.key_from_i(BASE_KEY, "node", u64(i)) }
in_port_key :: proc(i: i32) -> u64 { return ui.key_from_i(BASE_KEY, "in", u64(i)) }
out_port_key :: proc(i: i32) -> u64 { return ui.key_from_i(BASE_KEY, "out", u64(i)) }
CANVAS_KEY :: u64(0x6A4B0002)
MINIMAP_KEY :: u64(0x6A4B0003)

graph_init :: proc(st: ^State) {
	st.zoom = 1.0
	st.pan = {40, 40}
	st.font = t.FONT_NONE
	st.dragging_node = -1
	st.wire_from = -1
	minx, miny := f32(1e30), f32(1e30)
	maxx, maxy := f32(-1e30), f32(-1e30)
	cols := 16
	for i in 0 ..< NODE_COUNT {
		col := i % cols
		row := i / cols
		h := u64(i) * 0x9E3779B97F4A7C15
		h ~= h >> 29
		jx := f32(int(h % 41) - 20)
		jy := f32(int((h >> 8) % 31) - 15)
		wx := f32(col) * 210 + jx
		wy := f32(row) * 140 + jy
		ww := 150 + f32(i % 3) * 18
		wh := f32(66)
		st.nodes[i] = Node_Model{wx = wx, wy = wy, ww = ww, wh = wh}
		minx = min(minx, wx)
		miny = min(miny, wy)
		maxx = max(maxx, wx + ww)
		maxy = max(maxy, wy + wh)
	}
	st.world_min = {ui.Px(minx - 80), ui.Px(miny - 80)}
	st.world_max = {ui.Px(maxx + 80), ui.Px(maxy + 80)}
	st.world_content = {ui.Px(maxx - minx + 160), ui.Px(maxy - miny + 160)}
	// deterministic edge soup: nearby nodes, a few long links
	for e in 0 ..< EDGE_COUNT {
		from := i32((e * 7) % NODE_COUNT)
		step := i32(1 + (e * 13) % 17)
		to := (from + step) % NODE_COUNT
		if to == from { to = (to + 1) % NODE_COUNT }
		st.edges[e] = Edge_Model{from = from, to = to, color = u8(e % 5)}
	}
	st.edge_count = EDGE_COUNT
}

world_to_screen :: proc(st: ^State, wx, wy: f32) -> (f32, f32) {
	return wx * st.zoom + f32(st.pan.x), wy * st.zoom + f32(st.pan.y)
}

port_size_px :: proc(zoom: f32) -> f32 {
	return max(8, 12 * zoom)
}

floor_f32 :: proc(v: f32) -> int {
	i := int(v)
	if v < 0 && f32(i) != v { i -= 1 }
	return i
}

// graph_stage_layout places the precomputed visible kids (grid, edges,
// nodes, preview wire) and reports the world content extent.
graph_stage_layout :: proc(ctx: ^ui.Context, node: i32, kids: []i32, space: ui.Space,
	pass: ui.Layout_Pass, user: rawptr,
	measure: proc(ctx: ^ui.Context, kid: i32, space: ui.Space) -> Vec2,
	place: proc(ctx: ^ui.Context, kid: i32, pos: Vec2)) -> ui.Layout_Result {
	st := cast(^State)user
	switch pass {
	case .Width, .Height:
		return {size = st.viewport, content = st.world_content}
	case .Place:
		for i in 0 ..< len(kids) {
			pos := Vec2{}
			if i < st.place_count { pos = st.place_slots[i] }
			place(ctx, kids[i], pos)
		}
		return {size = st.viewport, content = st.world_content}
	}
	return {}
}

// build_edge_ribbon samples the edge's 28-step cubic into a pan-invariant
// local ribbon polygon; returns its screen bounds and writes local points.
build_edge_ribbon :: proc(st: ^State, ed: ^Edge_Model, local_out: ^[58]Vec2) -> (ui.Rect, bool) {
	na := st.nodes[ed.from]
	nb := st.nodes[ed.to]
	awx := na.wx + na.ww
	awy := na.wy + na.wh * 0.5
	bwx := nb.wx
	bwy := nb.wy + nb.wh * 0.5
	zoom := st.zoom
	samples: [RIBBON_STEPS + 1]Vec2
	for i in 0 ..= RIBBON_STEPS {
		tt := f32(i) / f32(RIBBON_STEPS)
		u := 1.0 - tt
		dx := bwx - awx
		c1x := awx + dx * 0.45
		c1y := awy
		c2x := bwx - dx * 0.45
		c2y := bwy
		wx := u*u*u*awx + 3*u*u*tt*c1x + 3*u*tt*tt*c2x + tt*tt*tt*bwx
		wy := u*u*u*awy + 3*u*u*tt*c1y + 3*u*tt*tt*c2y + tt*tt*tt*bwy
		sx := (wx - awx) * zoom
		sy := (wy - awy) * zoom
		samples[i] = {ui.Px(sx), ui.Px(sy)}
	}
	half := max(2.0, 5.0 * zoom)
	minx, miny := f32(1e30), f32(1e30)
	maxx, maxy := f32(-1e30), f32(-1e30)
	pts: [58]Vec2
	for i in 0 ..= RIBBON_STEPS {
		p := samples[i]
		prevp := samples[max(i-1, 0)]
		nextp := samples[min(i+1, RIBBON_STEPS)]
		tx := f32(nextp.x - prevp.x)
		ty := f32(nextp.y - prevp.y)
		l := math.sqrt(tx*tx + ty*ty)
		sq := l > 1e-6 ? 1.0 / l : 0.0
		nx := -ty * sq * half
		ny := tx * sq * half
		lp := Vec2{ui.Px(f32(p.x) + nx), ui.Px(f32(p.y) + ny)}
		rp := Vec2{ui.Px(f32(p.x) - nx), ui.Px(f32(p.y) - ny)}
		pts[i] = lp
		pts[2 * RIBBON_STEPS + 1 - i] = rp
		minx = min(minx, min(f32(lp.x), f32(rp.x)))
		maxx = max(maxx, max(f32(lp.x), f32(rp.x)))
		miny = min(miny, min(f32(lp.y), f32(rp.y)))
		maxy = max(maxy, max(f32(lp.y), f32(rp.y)))
	}
	for i in 0 ..< 58 {
		local_out[i] = Vec2{ui.Px(f32(pts[i].x) - minx), ui.Px(f32(pts[i].y) - miny)}
	}
	bx := awx * zoom + f32(st.pan.x)
	by := awy * zoom + f32(st.pan.y)
	return ui.Rect{ui.Px(minx + bx), ui.Px(miny + by), ui.Px(maxx - minx), ui.Px(maxy - miny)}, true
}

edge_fill_color :: proc(idx: u8) -> r.Color {
	switch idx % 5 {
	case 0: return r.Color{0.28, 0.52, 0.95, 0.34}
	case 1: return r.Color{0.85, 0.42, 0.65, 0.32}
	case 2: return r.Color{0.35, 0.78, 0.52, 0.32}
	case 3: return r.Color{0.90, 0.68, 0.28, 0.32}
	case:  return r.Color{0.55, 0.45, 0.92, 0.32}
	}
}

edge_stroke_color :: proc(idx: u8) -> r.Color {
	c := edge_fill_color(idx)
	return r.Color{c.r * 1.6, c.g * 1.6, c.b * 1.6, 0.9}
}

draw_grid :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	st := cast(^State)user
	w := f32(rect.w)
	h := f32(rect.h)
	zoom := st.zoom
	if zoom <= 0.01 { zoom = 0.01 }
	ox := f32(st.pan.x)
	oy := f32(st.pan.y)
	minor_col := ui.linear(ui.hex(0x1D212B))
	major_col := ui.linear(ui.hex(0x2A3140))
	ui.dl_push_aa(dl, .Aliased)
	defer ui.dl_pop_aa(dl)
	wx0 := (0 - ox) / zoom
	wx1 := (w - ox) / zoom
	wy0 := (0 - oy) / zoom
	wy1 := (h - oy) / zoom
	minor_step := f32(40)
	major_step := f32(200)
	if minor_step * zoom >= 8 {
		ix0 := floor_f32(wx0 / minor_step)
		ix1 := floor_f32(wx1 / minor_step)
		for ix in ix0 ..= ix1 {
			if ix % 5 == 0 { continue }
			sx := f32(ix) * minor_step * zoom + ox
			ui.dl_rect(dl, {ui.Px(sx), 0, 1, rect.h}, minor_col)
		}
		iy0 := floor_f32(wy0 / minor_step)
		iy1 := floor_f32(wy1 / minor_step)
		for iy in iy0 ..= iy1 {
			if iy % 5 == 0 { continue }
			sy := f32(iy) * minor_step * zoom + oy
			ui.dl_rect(dl, {0, ui.Px(sy), rect.w, 1}, minor_col)
		}
	}
	ix0 := floor_f32(wx0 / major_step)
	ix1 := floor_f32(wx1 / major_step)
	for ix in ix0 ..= ix1 {
		sx := f32(ix) * major_step * zoom + ox
		ui.dl_rect(dl, {ui.Px(sx), 0, 1, rect.h}, major_col)
	}
	iy0 := floor_f32(wy0 / major_step)
	iy1 := floor_f32(wy1 / major_step)
	for iy in iy0 ..= iy1 {
		sy := f32(iy) * major_step * zoom + oy
		ui.dl_rect(dl, {0, ui.Px(sy), rect.w, 1}, major_col)
	}
}

draw_minimap :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	st := cast(^State)user
	w := f32(rect.w)
	h := f32(rect.h)
	bg := ui.linear(ui.hex(0x121620))
	border := ui.linear(ui.hex(0x2A3242))
	ui.dl_rect(dl, {0, 0, rect.w, rect.h}, bg, {6, 6, 6, 6}, border, 1)
	// decimated node occupancy grid (cells of 8 px)
	CELL :: 8
	cells_w := int(w - 16) / CELL + 1
	cells_h := int(h - 16) / CELL + 1
	occ: [32 * 24]bool
	if cells_w > 32 { cells_w = 32 }
	if cells_h > 24 { cells_h = 24 }
	wminx, wminy := f32(st.world_min.x), f32(st.world_min.y)
	wmaxx, wmaxy := f32(st.world_max.x), f32(st.world_max.y)
	spanx := wmaxx - wminx
	spany := wmaxy - wminy
	map_x :: proc(fx: f32, w: f32) -> f32 { return 8 + fx * (w - 16) }
	map_y :: proc(fy: f32, h: f32) -> f32 { return 8 + fy * (h - 16) }
	for n in st.nodes {
		fx := (n.wx + n.ww * 0.5 - wminx) / spanx
		fy := (n.wy + n.wh * 0.5 - wminy) / spany
		cx := int(fx * f32(int(w - 16))) / CELL
		cy := int(fy * f32(int(h - 16))) / CELL
		if cx >= 0 && cx < cells_w && cy >= 0 && cy < cells_h {
			occ[cy * cells_w + cx] = true
		}
	}
	node_col := ui.linear(ui.hex(0x6B7A94))
	for cy in 0 ..< cells_h {
		for cx in 0 ..< cells_w {
			if !occ[cy * cells_w + cx] { continue }
			ui.dl_rect(dl, {ui.Px(8 + f32(cx * CELL)), ui.Px(8 + f32(cy * CELL)), ui.Px(CELL - 1), ui.Px(CELL - 1)}, node_col)
		}
	}
	// viewport outline in world space
	zoom := st.zoom
	if zoom <= 0.01 { zoom = 0.01 }
	vw := f32(st.viewport.x)
	vh := f32(st.viewport.y)
	ox := f32(st.pan.x)
	oy := f32(st.pan.y)
	wx0 := (0 - ox) / zoom
	wy0 := (0 - oy) / zoom
	wx1 := (vw - ox) / zoom
	wy1 := (vh - oy) / zoom
	x0 := ui.Px(map_x((wx0 - wminx) / spanx, w))
	y0 := ui.Px(map_y((wy0 - wminy) / spany, h))
	x1 := ui.Px(map_x((wx1 - wminx) / spanx, w))
	y1 := ui.Px(map_y((wy1 - wminy) / spany, h))
	ui.dl_rect_stroke(dl, {x0, y0, x1 - x0, y1 - y0}, ui.linear(ui.hex(0x5B8CFF)), 1.25)
}

draw_marquee :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	st := cast(^State)user
	if !st.marquee_active { return }
	x0 := min(st.marquee_start.x, st.marquee_end.x)
	y0 := min(st.marquee_start.y, st.marquee_end.y)
	x1 := max(st.marquee_start.x, st.marquee_end.x)
	y1 := max(st.marquee_start.y, st.marquee_end.y)
	ui.dl_rect(dl, {x0, y0, x1 - x0, y1 - y0}, ui.linear(ui.hex(0x5B8CFF, 36)), {}, ui.linear(ui.hex(0x5B8CFF, 200)), 1)
}

minimap_world_to_screen_pan :: proc(st: ^State, mm: ui.Rect, mouse: Vec2) {
	// map minimap cursor to a world point and center the viewport on it
	local_x := clamp((f32(mouse.x) - f32(mm.x) - 8) / max(f32(mm.w) - 16, 1), 0, 1)
	local_y := clamp((f32(mouse.y) - f32(mm.y) - 8) / max(f32(mm.h) - 16, 1), 0, 1)
	wx := f32(st.world_min.x) + local_x * (f32(st.world_max.x) - f32(st.world_min.x))
	wy := f32(st.world_min.y) + local_y * (f32(st.world_max.y) - f32(st.world_min.y))
	st.pan = {
		ui.Px(f32(st.viewport.x) * 0.5 - wx * st.zoom),
		ui.Px(f32(st.viewport.y) * 0.5 - wy * st.zoom),
	}
}

input_port_screen_center :: proc(st: ^State, i: i32) -> Vec2 {
	n := st.nodes[i]
	sx, sy := world_to_screen(st, n.wx, n.wy)
	ps := port_size_px(st.zoom)
	return {ui.Px(sx + ps * 0.5), ui.Px(sy + n.wh * st.zoom * 0.5)}
}

out_port_screen_center :: proc(st: ^State, i: i32) -> Vec2 {
	n := st.nodes[i]
	sx, sy := world_to_screen(st, n.wx, n.wy)
	ps := port_size_px(st.zoom)
	return {ui.Px(sx + n.ww * st.zoom - ps * 0.5), ui.Px(sy + n.wh * st.zoom * 0.5)}
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	vw := f32(ctx.avail.x)
	vh := f32(ctx.avail.y)
	if vw <= 1 { vw = 1200 }
	if vh <= 1 { vh = 760 }
	st.viewport = {ui.Px(vw), ui.Px(vh)}
	st.minimap_rect = {ui.Px(vw - 196), ui.Px(vh - 144), 180, 124}

	// --- input: space key state, pan, zoom, minimap, marquee ---
	for ev in ctx.events {
		if ev.kind == .Key && ev.code == .Space && !ev.repeat { st.space_down = true }
		if ev.kind == .Key_Up && ev.code == .Space { st.space_down = false }
	}
	delta := Vec2{ctx.mouse.x - st.last_mouse.x, ctx.mouse.y - st.last_mouse.y}
	pan_mode := st.space_down || (ui.Button.Middle in ctx.mouse_down)
	if pan_mode {
		st.pan.x += delta.x
		st.pan.y += delta.y
		st.dragging_node = -1
	}
	if scan := ui.wheel_take(ctx, CANVAS_KEY, 0, ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super); scan.claimed {
		if scan.dy != 0 {
			old_zoom := st.zoom
			new_zoom := clamp(old_zoom * math.pow(f32(1.12), -f32(scan.dy)), 0.25, 3.0)
			if new_zoom != old_zoom {
				wx := (f32(ctx.mouse.x) - f32(st.pan.x)) / old_zoom
				wy := (f32(ctx.mouse.y) - f32(st.pan.y)) / old_zoom
				st.zoom = new_zoom
				st.pan = {ui.Px(f32(ctx.mouse.x) - wx * new_zoom), ui.Px(f32(ctx.mouse.y) - wy * new_zoom)}
			}
		}
	}
	// minimap pan
	msig := ui.signal(ctx, MINIMAP_KEY)
	if msig.dragging || msig.left_clicked {
		minimap_world_to_screen_pan(st, st.minimap_rect, ctx.mouse)
	}
	// node drag movement (from previous frame's drag state)
	if st.dragging_node >= 0 {
		if !(ui.Button.Left in ctx.mouse_down) || pan_mode || ctx.claimant_key != node_key(st.dragging_node) {
			st.dragging_node = -1
		} else if delta.x != 0 || delta.y != 0 {
			dxw := f32(delta.x) / st.zoom
			dyw := f32(delta.y) / st.zoom
			for i in 0 ..< NODE_COUNT {
				if st.selected[i] {
					st.nodes[i].wx += dxw
					st.nodes[i].wy += dyw
				}
			}
		}
	}
	// canvas marquee
	csig := ui.signal(ctx, CANVAS_KEY)
	if csig.dragging && ui.Button.Left in ctx.mouse_down && !pan_mode {
		if !st.marquee_active {
			st.marquee_active = true
			st.marquee_start = csig.press_pos
		}
		st.marquee_end = ctx.mouse
	}
	if csig.released {
		if st.marquee_active {
			mx0 := min(st.marquee_start.x, ctx.mouse.x)
			my0 := min(st.marquee_start.y, ctx.mouse.y)
			mx1 := max(st.marquee_start.x, ctx.mouse.x)
			my1 := max(st.marquee_start.y, ctx.mouse.y)
			tiny := (mx1 - mx0) < 3 && (my1 - my0) < 3
			add := (csig.press_mods & ui.Mods_Shift) != 0
			if !add {
				for i in 0 ..< NODE_COUNT { st.selected[i] = false }
			}
			if !tiny {
				for i in 0 ..< NODE_COUNT {
					n := st.nodes[i]
					sx, sy := world_to_screen(st, n.wx, n.wy)
					nx0 := ui.Px(sx)
					ny0 := ui.Px(sy)
					nx1 := ui.Px(sx + n.ww * st.zoom)
					ny1 := ui.Px(sy + n.wh * st.zoom)
					if nx1 < mx0 || nx0 > mx1 || ny1 < my0 || ny0 > my1 { continue }
					st.selected[i] = true
				}
			}
			st.marquee_active = false
		}
	} else if !ctx.grab_active && st.marquee_active {
		st.marquee_active = false
	}

	zoom := st.zoom
	wx0 := (0 - f32(st.pan.x)) / zoom
	wy0 := (0 - f32(st.pan.y)) / zoom
	wx1 := (vw - f32(st.pan.x)) / zoom
	wy1 := (vh - f32(st.pan.y)) / zoom

	root_k := ui.key_from(0, "graph_root")
	if ui.absolute_scope(ctx, ui.Options{key = root_k, width = ui.fill(), height = ui.fill(), bg = ui.rgb(17, 19, 25), font = st.font}) {
		st.place_count = 0
		st.visible_nodes = 0
		st.visible_edges = 0
		if ui.custom_layout_scope(ctx, ui.Options{
			key = CANVAS_KEY, width = ui.fixed(ui.Px(vw)), height = ui.fixed(ui.Px(vh)),
			clickable = true,
		}, graph_stage_layout, st) {

			// grid background (world-aligned hairlines)
			ui.custom_draw(ctx, ui.Options{key = 0, width = ui.fixed(ui.Px(vw)), height = ui.fixed(ui.Px(vh)), hit = .Ignore}, draw_grid, st)
			if st.place_count < PLACE_MAX { st.place_slots[st.place_count] = {0, 0}; st.place_count += 1 }

			// ribbon edges (ui.path), culled by world AABB
			local_pts: [58]Vec2
			for e in 0 ..< st.edge_count {
				ed := st.edges[e]
				na := st.nodes[ed.from]
				nb := st.nodes[ed.to]
				eminx := min(na.wx, nb.wx) - 20
				emaxx := max(na.wx + na.ww, nb.wx + nb.ww) + 20
				eminy := min(na.wy, nb.wy) - 20
				emaxy := max(na.wy + na.wh, nb.wy + nb.wh) + 20
				if emaxx < wx0 || eminx > wx1 || emaxy < wy0 || eminy > wy1 { continue }
				bounds, ok := build_edge_ribbon(st, &ed, &local_pts)
				if !ok { continue }
				ui.path(ctx, ui.Options{
					key = 0, width = ui.fixed(bounds.w), height = ui.fixed(bounds.h), hit = .Pass,
				}, local_pts[:], edge_fill_color(ed.color),
					ui.Stroke{color = edge_stroke_color(ed.color), width = ui.Px(max(1.0, 1.5 * zoom)), cap = .Butt, join = .Miter},
					.Nonzero, true)
				if st.place_count < PLACE_MAX {
					st.place_slots[st.place_count] = {bounds.x, bounds.y}
					st.place_count += 1
				}
				st.visible_edges += 1
			}

			// visible nodes
			ps := port_size_px(zoom)
			for i in 0 ..< NODE_COUNT {
				n := st.nodes[i]
				if n.wx + n.ww < wx0 || n.wx > wx1 || n.wy + n.wh < wy0 || n.wy > wy1 { continue }
				key := node_key(i32(i))
				nsig := ui.signal(ctx, key)
				if nsig.left_clicked {
					add := (nsig.press_mods & ui.Mods_Shift) != 0
					if add {
						st.selected[i] = !st.selected[i]
					} else {
						for j in 0 ..< NODE_COUNT { st.selected[j] = false }
						st.selected[i] = true
					}
				}
				if nsig.dragging && ui.Button.Left in ctx.mouse_down && !pan_mode && ctx.claimant_key == key {
					if st.dragging_node < 0 {
						st.dragging_node = i32(i)
						if !st.selected[i] {
							for j in 0 ..< NODE_COUNT { st.selected[j] = false }
							st.selected[i] = true
						}
					}
				}
				sx, sy := world_to_screen(st, n.wx, n.wy)
				sw := n.ww * zoom
				sh := n.wh * zoom
				bg := ui.rgb(40, 45, 58)
				if st.selected[i] { bg = ui.rgb(48, 72, 118) }
				else if ui.hovered(ctx, key) { bg = ui.rgb(48, 54, 70) }
				if ui.absolute_scope(ctx, ui.Options{
					key = key, width = ui.fixed(ui.Px(sw)), height = ui.fixed(ui.Px(sh)),
					bg = bg, radius = ui.Px(min(7 * zoom, 12)), border = ui.rgb(70, 82, 104), border_w = 1,
					clickable = true, clip = .Bound,
				}) {
					if st.place_count < PLACE_MAX {
						st.place_slots[st.place_count] = {ui.Px(sx), ui.Px(sy)}
						st.place_count += 1
					}
					// zoom-compensated title: stepped font size + squish
					base_px := f32(ui.dp(ctx, 14))
					stepped, squish := t.font_px_step(base_px * zoom)
					title := fmt.bprintf(st.zoom_buf[:], "node %d", i)
					ui.label(ctx, title, ui.Options{
						key = 0, font_size = ui.Px(stepped), squish = squish, squish_at = .TopLeft,
						width = ui.sizing_pct(1), height = ui.fit(),
						fixed_pos = {ui.Px(10 * zoom), ui.Px(8 * zoom)},
						text_color = ui.rgb(224, 228, 238),
					})
					// input port
					in_k := in_port_key(i32(i))
					ui.box(ctx, ui.Options{
						key = in_k, width = ui.fixed(ui.Px(ps)), height = ui.fixed(ui.Px(ps)),
						fixed_pos = {0, ui.Px(sh * 0.5 - ps * 0.5)},
						bg = ui.rgb(110, 150, 210), radius = ui.Px(ps * 0.5), clickable = true,
					})
					// output port
					out_k := out_port_key(i32(i))
					ui.box(ctx, ui.Options{
						key = out_k, width = ui.fixed(ui.Px(ps)), height = ui.fixed(ui.Px(ps)),
						fixed_pos = {ui.Px(sw - ps), ui.Px(sh * 0.5 - ps * 0.5)},
						bg = ui.rgb(240, 170, 80), radius = ui.Px(ps * 0.5), clickable = true,
					})
					osig := ui.signal(ctx, out_k)
					if osig.hovering { ui.cursor_request(ctx, .Grab) }
					if osig.dragging && ui.Button.Left in ctx.mouse_down {
						ui.cursor_request(ctx, .Grabbing)
						if st.wire_from < 0 { st.wire_from = i32(i) }
					}
					if osig.released {
						if st.wire_from == i32(i) {
							target := i32(-1)
							best: f32 = 18 * 18
							for j in 0 ..< NODE_COUNT {
								if i32(j) == st.wire_from { continue }
								c := input_port_screen_center(st, i32(j))
								dx := f32(ctx.mouse.x - c.x)
								dy := f32(ctx.mouse.y - c.y)
								d2 := dx*dx + dy*dy
								if d2 <= best { best = d2; target = i32(j) }
							}
							if target >= 0 && st.edge_count < MAX_EDGES {
								st.edges[st.edge_count] = Edge_Model{from = st.wire_from, to = target, color = u8(st.edge_count % 5)}
								st.edge_count += 1
							}
						}
						st.wire_from = -1
					}
				}
				st.visible_nodes += 1
			}
			if st.wire_from >= 0 && !(ui.Button.Left in ctx.mouse_down) {
				st.wire_from = -1
			}
			// live preview wire from the dragged output port
			if st.wire_from >= 0 {
				src := out_port_screen_center(st, st.wire_from)
				mx := f32(ctx.mouse.x)
				my := f32(ctx.mouse.y)
				preview: [29]Vec2
				minx, miny := f32(1e30), f32(1e30)
				maxx, maxy := f32(-1e30), f32(-1e30)
				dx := mx - f32(src.x)
				c1x := f32(src.x) + dx * 0.5
				c1y := f32(src.y)
				c2x := mx - dx * 0.5
				c2y := my
				for i in 0 ..= RIBBON_STEPS {
					tt := f32(i) / f32(RIBBON_STEPS)
					u := 1.0 - tt
					px := u*u*u*f32(src.x) + 3*u*u*tt*c1x + 3*u*tt*tt*c2x + tt*tt*tt*mx
					py := u*u*u*f32(src.y) + 3*u*u*tt*c1y + 3*u*tt*tt*c2y + tt*tt*tt*my
					preview[i] = {ui.Px(px), ui.Px(py)}
					minx = min(minx, px); maxx = max(maxx, px)
					miny = min(miny, py); maxy = max(maxy, py)
				}
				minx -= 4; miny -= 4; maxx += 4; maxy += 4
				for i in 0 ..= RIBBON_STEPS {
					preview[i] = {ui.Px(f32(preview[i].x) - minx), ui.Px(f32(preview[i].y) - miny)}
				}
				ui.path(ctx, ui.Options{
					key = 0, width = ui.fixed(ui.Px(maxx - minx)), height = ui.fixed(ui.Px(maxy - miny)), hit = .Pass,
				}, preview[:], {}, ui.Stroke{color = ui.linear(ui.hex(0x8FB8FF)), width = ui.Px(2.5), cap = .Round, join = .Round}, .Nonzero, false)
				if st.place_count < PLACE_MAX {
					st.place_slots[st.place_count] = {ui.Px(minx), ui.Px(miny)}
					st.place_count += 1
				}
				ui.cursor_request(ctx, .Grabbing)
			}
		}

		// marquee overlay (non-interactive) + HUD labels + minimap
		ui.custom_draw(ctx, ui.Options{
			key = 0, width = ui.fixed(ui.Px(vw)), height = ui.fixed(ui.Px(vh)), hit = .Ignore,
			fixed_pos = {0, 0},
		}, draw_marquee, st)
		hud := fmt.bprintf(st.hud_buf[:], "nodes %d/%d   edges %d/%d   zoom %.2fx",
			st.visible_nodes, NODE_COUNT, st.visible_edges, st.edge_count, st.zoom)
		ui.label(ctx, hud, ui.Options{
			key = 0, width = ui.fit(), height = ui.fit(),
			fixed_pos = {12, 10}, font_size = ui.dp(ctx, 13), text_color = ui.rgb(190, 197, 212),
		})
		ui.custom_draw(ctx, ui.Options{
			key = MINIMAP_KEY, width = ui.fixed(180), height = ui.fixed(124),
			fixed_pos = {st.minimap_rect.x, st.minimap_rect.y}, clickable = true,
		}, draw_minimap, st)
	}

	st.last_mouse = ctx.mouse
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("graph: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("graph: shell init failed (%v) — check font path %s\n", err, font_path)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib graph", "chiib-graph", 1200, 760); err != .None {
		fmt.eprintf("graph: window failed (%v)\n", err)
		os.exit(1)
	}
	st := new(State)
	defer free(st)
	graph_init(st)
	if err := sh.run(&s, build, st); err != .None {
		fmt.eprintf("graph: run failed (%v)\n", err)
		os.exit(1)
	}
}

package ui

import "core:math"

// Scroll panels: scroll_begin/end with wheel claim at
// scroll_end (inner pops first), limit-decline chaining, per-axis
// containment, and same-frame-exact interactive thumbs declared as
// siblings of the shifted content wrapper inside the panel. Extents:
// app model extents (st.content_*) pre-clamp same-frame; otherwise the
// previous frame's measured content extent clamps the shown offset
// while the app's chosen offset (`want_*`) survives temporary shrinks.

Scroll_Axis :: enum u8 { X, Y }

Scroll_Flow :: enum u8 { Auto, Column, Row, None }

Touch_Sample :: struct {
	pos:     Vec2,
	time_ms: i64,
}
SCROLL_VEL_SAMPLES :: 6
FLING_FRICTION :: 3.2
FLING_MIN_SPEED_DP :: 120.0
FLING_MAX_SPEED_DP :: 6000.0
FLING_VEL_WINDOW_MS :: 100
FLING_STILL_MS :: 80
OVERSCROLL_DAMP_DP :: 0.35
OVERSCROLL_RETURN_RATE :: 14.0
OVERSCROLL_SNAP_PX :: 0.5
FLING_STOP_SPEED_DP :: 12.0

Scroll_State :: struct {
	scroll_x, scroll_y: Px, // shown (clamped) offsets; app may write these
	want_x, want_y:     Px, // chosen offsets (may lie beyond current room)
	held_x, held_y:     Px, // last clamped value applied to scroll_x/y
	content_w, content_h: Px, // app model extents (0 = unknown -> measured)
	last_content_w, last_content_h: Px, // measured last frame
	contain_x, contain_y: bool, // decline stops chaining on that axis
	last_shift_x:       Px, // horizontal shift applied to the wrapper last frame
	last_shift_y:       Px, // shift applied to the wrapper last frame
	key:                u64, // panel key (set by scroll_begin)
	// thumb drag state (engine-driven; positive scroll convention)
	drag_x_active, drag_y_active: bool,
	drag_start_x, drag_start_y: Px,
	drag_start_scroll_x, drag_start_scroll_y: Px,
	// 1:1 touch-drag state (finger delta, natural touch direction)
	touch_scroll_active:    bool,
	touch_scroll_dragging:  bool,
	touch_start_pos:        Vec2,
	touch_start_scroll_x:   Px,
	touch_start_scroll_y:   Px,
	// Touch fling / overscroll state (velocities are screen px/s)
	vx, vy:           f32,
	overscroll_x:     Px,
	overscroll_y:     Px,
	halted_fling:     bool,
	samples:          [SCROLL_VEL_SAMPLES]Touch_Sample,
	sample_count:     int,
	sample_next:      int,
	// this frame's thumb declarations (scrollbar_thumb -> scroll_end)
	want_thumb_v, want_thumb_h: bool,
}

@(private = "file")
scroll_wrapper_pos :: proc(st: ^Scroll_State) -> Vec2 {
	return Vec2{-st.scroll_x - st.overscroll_x, -st.scroll_y - st.overscroll_y}
}

@(private = "file")
scroll_soft_overscroll :: proc(raw, viewport: f32) -> Px {
	if viewport <= 0 { return 0 }
	limit := f32(OVERSCROLL_DAMP_DP) * viewport
	if limit <= 0 { return 0 }
	v := raw / (1.0 + abs(raw) / limit)
	if v > limit { v = limit }
	if v < -limit { v = -limit }
	return Px(v)
}

@(private = "file")
scroll_touch_clear_samples :: proc(st: ^Scroll_State) {
	st.sample_count = 0
	st.sample_next = 0
}

@(private = "file")
scroll_touch_record_sample :: proc(st: ^Scroll_State, pos: Vec2, now_ms: i64) {
	if st.sample_count > 0 {
		last_idx := (st.sample_next + SCROLL_VEL_SAMPLES - 1) % SCROLL_VEL_SAMPLES
		if st.samples[last_idx].pos == pos { return }
	}
	st.samples[st.sample_next] = Touch_Sample{pos = pos, time_ms = now_ms}
	st.sample_next = (st.sample_next + 1) % SCROLL_VEL_SAMPLES
	if st.sample_count < SCROLL_VEL_SAMPLES { st.sample_count += 1 }
}

@(private = "file")
scroll_touch_compute_velocity :: proc(ctx: ^Context, st: ^Scroll_State) -> (vx, vy: f32) {
	if st.sample_count < 2 { return 0, 0 }
	now := ctx.now_ms
	newest_time: i64 = 0
	newest_pos: Vec2
	oldest_time: i64 = 0
	oldest_pos: Vec2
	have_newest := false
	have_oldest := false
	for i in 0..<st.sample_count {
		s := st.samples[(st.sample_next + SCROLL_VEL_SAMPLES - st.sample_count + i) % SCROLL_VEL_SAMPLES]
		if s.time_ms > now || now - s.time_ms > FLING_VEL_WINDOW_MS { continue }
		if !have_newest || s.time_ms > newest_time {
			newest_time = s.time_ms
			newest_pos = s.pos
			have_newest = true
		}
		if !have_oldest || s.time_ms < oldest_time {
			oldest_time = s.time_ms
			oldest_pos = s.pos
			have_oldest = true
		}
	}
	if !have_newest || !have_oldest { return 0, 0 }
	if now - newest_time > FLING_STILL_MS { return 0, 0 }
	dt_ms := newest_time - oldest_time
	if dt_ms < 8 { return 0, 0 }
	vx = f32(newest_pos.x - oldest_pos.x) / f32(dt_ms) * 1000.0
	vy = f32(newest_pos.y - oldest_pos.y) / f32(dt_ms) * 1000.0
	return vx, vy
}

@(private = "file")
scroll_step_axis :: proc(
	scroll, want, held: ^Px,
	vel: ^f32,
	overscroll: ^Px,
	content, viewport: Px,
	enabled: bool,
	dt, scale: f32,
) {
	if !enabled { return }
	if dt > 0 && vel^ != 0 {
		decay := math.exp_f32(-FLING_FRICTION * dt)
		vel^ *= decay
		desired := scroll^ - Px(vel^ * dt)
		has_bound := content > 0 && viewport > 0
		max_scroll := Px(0)
		if has_bound { max_scroll = max(content - viewport, 0) }
		if has_bound {
			if desired < 0 {
				excess := f32(desired)
				overscroll^ = scroll_soft_overscroll(excess, f32(viewport))
				vel^ = 0
				desired = 0
			} else if desired > max_scroll {
				excess := f32(desired - max_scroll)
				overscroll^ = scroll_soft_overscroll(excess, f32(viewport))
				vel^ = 0
				desired = max_scroll
			}
		} else if desired < 0 {
			excess := f32(desired)
			overscroll^ = scroll_soft_overscroll(excess, f32(viewport))
			vel^ = 0
			desired = 0
		}
		scroll^ = desired
		want^ = desired
		held^ = desired
	}
	if dt > 0 && overscroll^ != 0 {
		f := math.exp_f32(-OVERSCROLL_RETURN_RATE * dt)
		overscroll^ = Px(f32(overscroll^) * f)
		if abs(f32(overscroll^)) < OVERSCROLL_SNAP_PX { overscroll^ = 0 }
	}
	if abs(vel^) < FLING_STOP_SPEED_DP * scale { vel^ = 0 }
}

@(private = "file")
scroll_step_motion :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State) {
	if !(ctx.motion_scale > 0) {
		st.vx = 0
		st.vy = 0
		st.overscroll_x = 0
		st.overscroll_y = 0
		return
	}
	axes := scroll_axes(opts)
	pw, ph := scroll_view_dims(ctx, -1, opts)
	cw := st.content_w
	if cw == 0 { cw = st.last_content_w }
	ch := st.content_h
	if ch == 0 { ch = st.last_content_h }
	scale := ctx.scale
	dt_ms := clamp(ctx.dt_ms, 0, 50)
	dt := f32(dt_ms) / 1000.0
	dt_scale := 1.0 / ctx.motion_scale
	if dt_scale < 0.001 { dt_scale = 0.001 }
	if dt_scale > 64.0 { dt_scale = 64.0 }
	dt *= dt_scale
	scroll_step_axis(&st.scroll_x, &st.want_x, &st.held_x, &st.vx, &st.overscroll_x, cw, pw, .X in axes, dt, scale)
	scroll_step_axis(&st.scroll_y, &st.want_y, &st.held_y, &st.vy, &st.overscroll_y, ch, ph, .Y in axes, dt, scale)
	if st.vx != 0 || st.vy != 0 || st.overscroll_x != 0 || st.overscroll_y != 0 {
		wake_next_frame(ctx)
	}
}

@(private = "file")
scroll_sync_wrappers :: proc(ctx: ^Context) -> bool {
	tt := cur_tree(ctx)
	any_moved := false
	for reg in ctx.scroll_panels {
		if reg.panel < 0 || int(reg.panel) >= len(tt.nodes) || reg.state == nil { continue }
		wrap := tt.nodes[reg.panel].first
		if wrap >= 0 {
			want := scroll_wrapper_pos(reg.state)
			if node_fixed_pos(tt, wrap) != want {
				set_node_fixed_pos(tt, wrap, want)
				any_moved = true
			}
		}
		reg.state.last_shift_x = reg.state.scroll_x
		reg.state.last_shift_y = reg.state.scroll_y
		update_scroll_thumb_node(ctx, reg, true)
		update_scroll_thumb_node(ctx, reg, false)
	}
	return any_moved
}

Scroll_Opts :: struct {
	key:    u64,
	width:  Sizing,
	height: Sizing,
	bg:     Packed_Color,
	clip:   Clip_Mode, // default Local (panels clip by definition)
	radius: Px,
	axes:   bit_set[Scroll_Axis], // enabled wheel axes (default Y)
	thumbs: bit_set[Scroll_Axis], // automatic scrollbar thumbs (e.g. {.Y})
	flow:   Scroll_Flow, // wrapper flow (Auto: Column for Y, Row for X)
	gutter: Px, // reserved scrollbar gutter (0 = overlay)
}

scroll_axes :: proc(opts: Scroll_Opts) -> bit_set[Scroll_Axis] {
	if card(opts.axes) == 0 { return {.Y} }
	return opts.axes
}

// scroll_begin opens panel + shifted content wrapper. App declares
// content kids between begin/end. Returns panel node index.
// The panel key (opts.key) is the wheel claimant identity.
scroll_begin :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State) -> i32 {
	axes := scroll_axes(opts)
	st.key = opts.key
	st.want_thumb_v = .Y in opts.thumbs
	st.want_thumb_h = .X in opts.thumbs
	// Tap-to-halt mid-fling: a touch press inside a moving panel stops it
	// immediately and consumes the claimant so the stopping tap does not
	// click the item under the finger.
	if ctx.press_this_frame && ctx.press_pointer_kind == .Touch &&
	   !inert_has(ctx, .Pointer) && (st.vx != 0 || st.vy != 0) {
		if r, ok := last_rect(ctx, opts.key); ok && point_in_rect(ctx.press_pos, r) {
			st.vx = 0
			st.vy = 0
			st.halted_fling = true
			ctx.grab_suppressed_click = true
		}
	}
	scroll_step_motion(ctx, opts, st)
	// adopt direct app writes as the new chosen offset
	if st.scroll_x != st.held_x { st.want_x = st.scroll_x }
	if st.scroll_y != st.held_y { st.want_y = st.scroll_y }
	// paint-reclamp: show the chosen offset clamped to known extents;
	// want_* stays unclamped so a temporary shrink keeps the position
	pw0, ph0 := scroll_view_dims(ctx, -1, opts)
	cw0 := st.content_w
	if cw0 == 0 { cw0 = st.last_content_w }
	ch0 := st.content_h
	if ch0 == 0 { ch0 = st.last_content_h }
	if cw0 > 0 {
		st.scroll_x = clamp_px(st.want_x, 0, max(cw0 - pw0, 0))
	} else if st.want_x < 0 {
		st.scroll_x = 0
	} else {
		st.scroll_x = st.want_x
	}
	if ch0 > 0 {
		st.scroll_y = clamp_px(st.want_y, 0, max(ch0 - ph0, 0))
	} else if st.want_y < 0 {
		st.scroll_y = 0
	} else {
		st.scroll_y = st.want_y
	}
	st.held_x = st.scroll_x
	st.held_y = st.scroll_y

	panel_pad := Inset{}
	if opts.gutter > 0 {
		if .Y in axes { panel_pad.r = opts.gutter }
		if .X in axes { panel_pad.b = opts.gutter }
	}
	o := Options{
		key = opts.key,
		width = opts.width, height = opts.height,
		bg = opts.bg, radius = opts.radius,
		clip = opts.clip != .None ? opts.clip : .Local,
		pad = panel_pad,
	}
	panel := absolute(ctx, o)
	flow := opts.flow
	if flow == .Auto {
		flow = .Column if .Y in axes else .Row
	}
	wo := Options{
		width = sizing_fit(), height = sizing_fit(),
		fixed_pos = scroll_wrapper_pos(st),
		hit = .Pass,
	}
	if flow == .Column && .Y in axes && !(.X in axes) {
		if opts.width.kind != .Fit && opts.width.kind != .Unset {
			wo.width = sizing_fill(1)
		} else if opts.gutter > 0 && pw0 > 0 {
			wo.width = sizing_fixed(pw0)
		}
	} else if flow == .Row && .X in axes && !(.Y in axes) {
		if opts.height.kind != .Fit && opts.height.kind != .Unset {
			wo.height = sizing_fill(1)
		} else if opts.gutter > 0 && ph0 > 0 {
			wo.height = sizing_fixed(ph0)
		}
	} else if opts.gutter > 0 {
		if flow == .Column && .Y in axes && pw0 > 0 { wo.width = sizing_fixed(pw0) }
		if flow == .Row && .X in axes && ph0 > 0 { wo.height = sizing_fixed(ph0) }
	}
	switch flow {
	case .Column: column(ctx, wo)
	case .Row: row(ctx, wo)
	case .None, .Auto: absolute(ctx, wo)
	}
	return panel
}

@(private = "file")
scroll_claim_axis :: proc(scroll, want_ptr, held: ^Px, delta_raw, unit: f32, content_ext, view_ext: Px) -> (moved: bool, leftover_delta: f32) {
	old_shown := scroll^
	delta := Px(delta_raw * unit)
	want := want_ptr^
	if content_ext > 0 && view_ext > 0 {
		max_s := max(content_ext - view_ext, 0)
		want = max_s > 0 ? clamp_px(clamp_px(want, 0, max_s) + delta, 0, max_s) : 0
		want_ptr^ = want
		scroll^ = clamp_px(want, 0, max_s)
		held^ = scroll^
	} else {
		want = max(want + delta, 0)
		want_ptr^ = want
		scroll^ = want
		held^ = want
	}
	applied := scroll^ - old_shown
	return applied != 0, delta_raw - f32(applied) / unit
}

// scroll_claim applies one wheel event `ei` to this panel if it can
// move. Returns true if the event was consumed by this panel (possibly
// partially at a limit — remaining delta stays for outer panels via
// the return value's remainder in `leftover`).
scroll_claim :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State, scan: Wheel_Scan, ei: int = -1) -> (taken: bool, leftover: Wheel_Scan) {
	leftover = scan
	axes := scroll_axes(opts)
	pw, ph := scroll_view_dims(ctx, 0, opts)
	ch := st.content_h != 0 ? st.content_h : st.last_content_h
	cw := st.content_w != 0 ? st.content_w : st.last_content_w
	unit := scan.pixels ? f32(1) : wheel_line_px(ctx)
	moved := false
	if st.scroll_y != st.held_y { st.want_y = st.scroll_y }
	if st.scroll_x != st.held_x { st.want_x = st.scroll_x }
	if .Y in axes && scan.dy != 0 {
		m, rem := scroll_claim_axis(&st.scroll_y, &st.want_y, &st.held_y, scan.dy, unit, ch, ph)
		if m { moved = true }
		leftover.dy = rem
	}
	if .X in axes && scan.dx != 0 {
		m, rem := scroll_claim_axis(&st.scroll_x, &st.want_x, &st.held_x, scan.dx, unit, cw, pw)
		if m { moved = true }
		leftover.dx = rem
	}
	if moved && ei >= 0 && ei < len(ctx.events) {
		ev := &ctx.events[ei]
		ev.delta.x = Px(leftover.dx)
		ev.delta.y = Px(leftover.dy)
		if leftover.dx == 0 && leftover.dy == 0 { ev.consumed = true }
	}
	return moved, leftover
}

// scroll_end closes wrapper, declares requested thumbs as siblings of the
// wrapper inside the panel, then closes the panel.
scroll_end :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State, panel: i32) {
	end(ctx) // wrapper
	has_v := st.want_thumb_v
	has_h := st.want_thumb_h
	thumb_v_node: i32 = -1
	thumb_h_node: i32 = -1
	if has_v { thumb_v_node = declare_scroll_thumb(ctx, opts, st, true, has_v, has_h) }
	if has_h { thumb_h_node = declare_scroll_thumb(ctx, opts, st, false, has_v, has_h) }
	end(ctx) // panel
	st.want_thumb_v = false
	st.want_thumb_h = false
	append(&ctx.scroll_panels, Scroll_Panel_Reg{
		key = opts.key, panel = panel, state = st, opts = opts,
		thumb_v_node = thumb_v_node, thumb_h_node = thumb_h_node,
		inert_wheel = inert_has(ctx, .Wheel),
	})
}

// scroll_scope opens a panel and closes it at block exit.
// Use `if ui.scroll_scope(ctx, opts, &st) { ... }`.
@(deferred_in=scroll_scope_end)
scroll_scope :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State) -> bool {
	_ = scroll_begin(ctx, opts, st)
	return true
}

scroll_scope_end :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State) {
	panel: i32 = -1
	if len(ctx.open) >= 2 {
		panel = ctx.open[len(ctx.open) - 2]
	}
	scroll_end(ctx, opts, st, panel)
}

// scroll_record_extents runs post-solve (end_frame) so the content
// extent is the solved one, not the pre-solve zero. The wrapper content
// extent is already unshifted.
scroll_record_extents :: proc(ctx: ^Context) {
	for reg in ctx.scroll_panels {
		if reg.panel < 0 { continue }
		if r, ok := content_rect(ctx, reg.panel); ok {
			reg.state.last_content_w = r.w
			reg.state.last_content_h = r.h
		}
	}
}

// scroll_update_thumbs reconciles scroll geometry after solve: clamps the
// shown offsets against the current solved viewport (keeping want_* as the
// app's chosen offset), shifts the wrapper subtree if the solved viewport
// changed, and places thumbs from the current frame's panel rect and content
// extents. declare_scroll_thumb can only see the previous frame's rect during
// build, so this pass is what makes resize/rotation thumbs same-frame exact.
@(private)
scroll_update_thumbs :: proc(ctx: ^Context) {
	tt := cur_tree(ctx)
	for reg in ctx.scroll_panels {
		if reg.panel < 0 || int(reg.panel) >= len(tt.nodes) || reg.state == nil { continue }
		st := reg.state
		panel_rect := tt.rects[reg.panel]
		pw, ph := panel_rect.w, panel_rect.h
		vw, vh := pw, ph
		if reg.opts.gutter > 0 {
			axes := scroll_axes(reg.opts)
			if .Y in axes { vw = max(vw - reg.opts.gutter, 0) }
			if .X in axes { vh = max(vh - reg.opts.gutter, 0) }
		}
		cw := st.content_w
		if cw == 0 { cw = st.last_content_w }
		ch := st.content_h
		if ch == 0 { ch = st.last_content_h }
		old_x, old_y := st.scroll_x, st.scroll_y
		if cw > 0 {
			st.scroll_x = clamp_px(st.scroll_x, 0, max(cw - vw, 0))
		} else if st.scroll_x < 0 {
			st.scroll_x = 0
		}
		if ch > 0 {
			st.scroll_y = clamp_px(st.scroll_y, 0, max(ch - vh, 0))
		} else if st.scroll_y < 0 {
			st.scroll_y = 0
		}
		if st.scroll_x != old_x || st.scroll_y != old_y {
			st.held_x = st.scroll_x
			st.held_y = st.scroll_y
		}
		wrap := tt.nodes[reg.panel].first
		if wrap >= 0 {
			want := scroll_wrapper_pos(st)
			cur := node_fixed_pos(tt, wrap)
			if cur != want {
				dx := want.x - cur.x
				dy := want.y - cur.y
				set_node_fixed_pos(tt, wrap, want)
				end := tt.ends[wrap]
				if end < wrap { end = wrap + 1 }
				if end > i32(len(tt.nodes)) { end = i32(len(tt.nodes)) }
				for i in wrap..<end {
					tt.rects[i].x += dx
					tt.rects[i].y += dy
				}
			}
		}
		st.last_shift_x = st.scroll_x
		st.last_shift_y = st.scroll_y

		has_v := reg.thumb_v_node >= 0
		has_h := reg.thumb_h_node >= 0
		scale := ctx.scale
		cp := container_params(tt, reg.panel)
		origin := Vec2{panel_rect.x + cp.pad_left, panel_rect.y + cp.pad_top}
		if has_v {
			geom, gok := thumb_geom(pw, ph, vw, vh, cw, ch, st.scroll_x, st.scroll_y, scale, true, has_v, has_h, reg.opts.gutter)
			scroll_place_thumb_node(tt, reg.thumb_v_node, origin, geom, gok, true)
		}
		if has_h {
			geom, gok := thumb_geom(pw, ph, vw, vh, cw, ch, st.scroll_x, st.scroll_y, scale, false, has_v, has_h, reg.opts.gutter)
			scroll_place_thumb_node(tt, reg.thumb_h_node, origin, geom, gok, false)
		}
	}
}

@(private = "file")
scroll_place_thumb_node :: proc(tt: ^Frame_Tree, node: i32, origin: Vec2, geom: Thumb_Geom, gok, vertical: bool) {
	if node < 0 || int(node) >= len(tt.nodes) { return }
	if !gok {
		tt.sizes[node] = {}
		tt.rects[node] = Rect{-100000, -100000, 0, 0}
		set_node_fixed_pos(tt, node, {})
		return
	}
	w := vertical ? geom.thick : geom.len
	h := vertical ? geom.len : geom.thick
	set_node_fixed_pos(tt, node, geom.off)
	tt.sizes[node] = {w, h}
	tt.rects[node] = Rect{origin.x + geom.off.x, origin.y + geom.off.y, w, h}
}

// scroll_arbitrate_wheel runs once at end_frame (after build, before
// solve): for each queued wheel event (in seq order), walk panels
// innermost-first hovering; leftovers chain outward per axis; contained
// axes never chain.
scroll_arbitrate_wheel :: proc(ctx: ^Context) {
	any_moved := false
	for ei in 0..<len(ctx.events) {
		ev := &ctx.events[ei]
		if ev.kind != .Wheel || ev.consumed { continue }
		if ev.frame_seen == 0 { ev.frame_seen = u32(ctx.frame_no) }
		if ev.frame_seen < u32(ctx.frame_no) { continue }
		if ev.mods & Mods_Ctrl != 0 { continue }
		scan := Wheel_Scan{dx = f32(ev.delta.x), dy = f32(ev.delta.y), claimed = true, pixels = ev.wheel_pixels}
		ev_moved := false
		for pi in 0..<len(ctx.scroll_panels) {
			reg := &ctx.scroll_panels[pi]
			if reg.inert_wheel || reg.key == 0 || !wheel_hovered(ctx, reg.key) { continue }
			axes := scroll_axes(reg.opts)
			shift := ev.mods & Mods_Shift != 0
			rotated := shift && .X in axes
			pscan := scan
			if rotated {
				pscan.dx = scan.dx + scan.dy
				pscan.dy = 0
			}
			moved, left := scroll_claim(ctx, reg.opts, reg.state, pscan, -1)
			if moved {
				any_moved = true
				ev_moved = true
			}
			if rotated {
				if moved {
					scan = Wheel_Scan{dx = 0, dy = left.dx, claimed = scan.claimed, pixels = scan.pixels}
				}
			} else {
				scan = left
			}
			if .Y in axes && reg.state.contain_y { scan.dy = 0 }
			if .X in axes && reg.state.contain_x { scan.dx = 0 }
			if scan.dx == 0 && scan.dy == 0 { break }
		}
		if scan.dx == 0 && scan.dy == 0 {
			ev.delta = {0, 0}
			ev.consumed = true
		} else if ev_moved {
			ev.delta.x = Px(scan.dx)
			ev.delta.y = Px(scan.dy)
		}
	}
	// keep the shifted wrapper glued to the new offsets (same-frame paint)
	// and re-place the thumbs from the updated scroll values
	if scroll_sync_wrappers(ctx) || any_moved { wake_next_frame(ctx) }
}

// scroll_touch_arbitrate runs once at end_frame before area resolution.
// It tracks one touch gesture from press through slop (8 dp), steals the
// claimant from child clickables via drag_consume once scrolling starts,
// and applies the finger delta 1:1 to the innermost scroll panel under the
// press, chaining leftover delta outward unless contain_x/contain_y stops it.
@(private = "file")
scroll_panel_start_contains :: proc(ctx: ^Context, reg: ^Scroll_Panel_Reg, pos: Vec2) -> bool {
	if reg == nil || reg.state == nil { return false }
	r, ok := last_rect(ctx, reg.key)
	if !ok { return false }
	return pos.x >= r.x && pos.y >= r.y && pos.x < r.x + r.w && pos.y < r.y + r.h
}

@(private = "file")
scroll_panel_can_move_any :: proc(ctx: ^Context, reg: ^Scroll_Panel_Reg) -> bool {
	st := reg.state
	axes := scroll_axes(reg.opts)
	pw, ph := scroll_view_dims(ctx, -1, reg.opts)
	cw := st.content_w
	if cw == 0 { cw = st.last_content_w }
	ch := st.content_h
	if ch == 0 { ch = st.last_content_h }
	if .X in axes && (cw <= 0 || (pw > 0 && cw > pw)) { return true }
	if .Y in axes && (ch <= 0 || (ph > 0 && ch > ph)) { return true }
	return false
}

@(private = "file")
scroll_touch_press_eligible :: proc(ctx: ^Context, reg: ^Scroll_Panel_Reg, pos: Vec2) -> bool {
	if reg.key == 0 || reg.state == nil { return false }
	if reg.inert_wheel { return false }
	if ctx.claimant_key == scroll_thumb_key(reg.opts, true) || ctx.claimant_key == scroll_thumb_key(reg.opts, false) {
		return false
	}
	if !scroll_panel_start_contains(ctx, reg, pos) { return false }
	if !scroll_panel_can_move_any(ctx, reg) { return false }
	if ctx.claimant_key != 0 {
		pidx, pok := lookup_prev(ctx, reg.key)
		pt := prev_tree(ctx)
		if !pok || pidx < 0 || int(pidx) >= len(pt.nodes) { return false }
		ci := ctx.claimant_node_prev
		if ci < 0 || ci < pidx || ci >= pt.ends[pidx] { return false }
	}
	return true
}

@(private = "file")
scroll_touch_apply_axis :: proc(ctx: ^Context, base_idx: int, axis_x: bool, delta: f32) -> bool {
	regs := ctx.scroll_panels
	if base_idx < 0 || base_idx >= len(regs) { return false }
	base := regs[base_idx].state
	if base == nil { return false }
	rem := delta
	moved := false
	last_state: ^Scroll_State = nil
	last_view: Px = 0
	for j in base_idx..<len(regs) {
		reg := &regs[j]
		st := reg.state
		if st == nil { continue }
		if j != base_idx {
			if !scroll_panel_start_contains(ctx, reg, base.touch_start_pos) { continue }
		}
		axes := scroll_axes(reg.opts)
		enabled := axis_x ? .X in axes : .Y in axes
		if !enabled { continue }
		if j != base_idx && !st.touch_scroll_active {
			if rem == 0 { break }
			st.touch_scroll_active = true
			st.touch_scroll_dragging = true
			st.touch_start_pos = base.touch_start_pos
			st.touch_start_scroll_x = st.scroll_x
			st.touch_start_scroll_y = st.scroll_y
		}
		start_scroll := axis_x ? st.touch_start_scroll_x : st.touch_start_scroll_y
		prev_scroll := axis_x ? st.scroll_x : st.scroll_y
		pw, ph := scroll_view_dims(ctx, -1, reg.opts)
		cw := st.content_w
		if cw == 0 { cw = st.last_content_w }
		ch := st.content_h
		if ch == 0 { ch = st.last_content_h }
		desired := start_scroll - Px(rem)
		target := desired
		if axis_x {
			if cw > 0 && pw > 0 {
				target = clamp_px(desired, 0, max(cw - pw, 0))
			} else if target < 0 {
				target = 0
			}
			st.scroll_x = target
			st.want_x = target
			st.held_x = target
			last_state = st
			last_view = pw
		} else {
			if ch > 0 && ph > 0 {
				target = clamp_px(desired, 0, max(ch - ph, 0))
			} else if target < 0 {
				target = 0
			}
			st.scroll_y = target
			st.want_y = target
			st.held_y = target
			last_state = st
			last_view = ph
		}
		applied := target - start_scroll
		if target != prev_scroll { moved = true }
		rem -= -f32(applied)
		if axis_x && st.contain_x { break }
		if !axis_x && st.contain_y { break }
		if rem == 0 { break }
	}
	if last_state != nil && rem != 0 {
		raw := -rem
		if axis_x {
			last_state.overscroll_x = scroll_soft_overscroll(raw, f32(last_view))
		} else {
			last_state.overscroll_y = scroll_soft_overscroll(raw, f32(last_view))
		}
	}
	return moved
}

@(private = "file")
scroll_touch_steal :: proc(ctx: ^Context, reg: ^Scroll_Panel_Reg) {
	st := reg.state
	if st == nil { return }
	if reg.key != 0 && ctx.claimant_key != reg.key {
		ctx.claimant_key = reg.key
		ctx.claimant_button = .Left
		ctx.grab_active = true
		ctx.grab_origin = st.touch_start_pos
		ctx.grab_pos = ctx.mouse
		ctx.grab_pointer_kind = .Touch
		ctx.grab_dragged = true
		ctx.grab_drag_started = false
		ctx.released_this_frame = false
		ctx.release_seq = 0
	}
	if reg.key != 0 {
		_ = drag_consume(ctx, reg.key)
	} else {
		ctx.claimant_key = 0
		ctx.claimant_seq = 0
		ctx.grab_active = false
		ctx.grab_dragged = false
	}
	// Scroll wins over any text selection drag that started on the same press.
	ctx.area.has_press = false
	if ctx.area.has_sel { ctx.area.sel.dragging = false }
}

@(private)
scroll_touch_arbitrate :: proc(ctx: ^Context) {
	if len(ctx.scroll_panels) == 0 { return }
	// Multi-pointer gestures or pointer cancel suppress single-pointer touch scrolling.
	if active_pointer_count(ctx) >= 2 || ctx.pointer_cancel_this_frame {
		changed := ctx.pointer_cancel_this_frame
		for reg in ctx.scroll_panels {
			st := reg.state
			if st == nil { continue }
			if ctx.pointer_cancel_this_frame || st.touch_scroll_active || st.touch_scroll_dragging ||
			   st.vx != 0 || st.vy != 0 || st.overscroll_x != 0 || st.overscroll_y != 0 {
				st.touch_scroll_active = false
				st.touch_scroll_dragging = false
				st.vx = 0
				st.vy = 0
				st.overscroll_x = 0
				st.overscroll_y = 0
				st.halted_fling = false
				scroll_touch_clear_samples(st)
				changed = true
			}
		}
		if changed { scroll_sync_wrappers(ctx) }
		return
	}
	if !left_mouse_down(ctx) {
		any_motion := false
		changed := false
		for reg in ctx.scroll_panels {
			st := reg.state
			if st == nil { continue }
			if st.touch_scroll_active {
				if st.touch_scroll_dragging {
					scroll_touch_record_sample(st, ctx.mouse, ctx.now_ms)
					vx, vy := scroll_touch_compute_velocity(ctx, st)
					axes := scroll_axes(reg.opts)
					scale := ctx.scale
					thresh := FLING_MIN_SPEED_DP * scale
					maxv := FLING_MAX_SPEED_DP * scale
					if .X in axes && abs(vx) >= thresh {
						if vx > maxv { vx = maxv } else if vx < -maxv { vx = -maxv }
						st.vx = vx
					} else {
						st.vx = 0
					}
					if .Y in axes && abs(vy) >= thresh {
						if vy > maxv { vy = maxv } else if vy < -maxv { vy = -maxv }
						st.vy = vy
					} else {
						st.vy = 0
					}
				}
				st.touch_scroll_active = false
				st.touch_scroll_dragging = false
				st.halted_fling = false
				scroll_touch_clear_samples(st)
				changed = true
			}
			if st.vx != 0 || st.vy != 0 || st.overscroll_x != 0 || st.overscroll_y != 0 {
				any_motion = true
			}
		}
		if changed { scroll_sync_wrappers(ctx) }
		if any_motion { wake_next_frame(ctx) }
		return
	}
	// Find an already-active touch gesture (innermost registered first).
	base_idx := -1
	for i in 0..<len(ctx.scroll_panels) {
		if ctx.scroll_panels[i].state != nil && ctx.scroll_panels[i].state.touch_scroll_active {
			base_idx = i
			break
		}
	}
	if base_idx < 0 {
		if !ctx.press_this_frame || ctx.press_pointer_kind != .Touch || inert_has(ctx, .Pointer) { return }
		for i in 0..<len(ctx.scroll_panels) {
			reg := &ctx.scroll_panels[i]
			if !scroll_touch_press_eligible(ctx, reg, ctx.press_pos) { continue }
			st := reg.state
			st.touch_scroll_active = true
			st.touch_scroll_dragging = false
			st.touch_start_pos = ctx.press_pos
			st.touch_start_scroll_x = st.scroll_x
			st.touch_start_scroll_y = st.scroll_y
			scroll_touch_clear_samples(st)
			scroll_touch_record_sample(st, ctx.press_pos, ctx.now_ms)
			base_idx = i
			break
		}
		if base_idx < 0 { return }
	}
	base := ctx.scroll_panels[base_idx].state
	if base == nil { return }
	dx := f32(ctx.mouse.x - base.touch_start_pos.x)
	dy := f32(ctx.mouse.y - base.touch_start_pos.y)
	if !base.touch_scroll_dragging {
		slop := pointer_drag_slop(ctx, .Touch)
		can_x, can_y := false, false
		for j in base_idx..<len(ctx.scroll_panels) {
			reg := &ctx.scroll_panels[j]
			if j != base_idx && !scroll_panel_start_contains(ctx, reg, base.touch_start_pos) { continue }
			axes := scroll_axes(reg.opts)
			if .X in axes { can_x = true }
			if .Y in axes { can_y = true }
		}
		crossed := (can_y && abs(dy) >= slop) || (can_x && abs(dx) >= slop)
		if !crossed { return }
		base.touch_scroll_dragging = true
		scroll_touch_steal(ctx, &ctx.scroll_panels[base_idx])
	}
	for reg in ctx.scroll_panels {
		if reg.state != nil {
			reg.state.overscroll_x = 0
			reg.state.overscroll_y = 0
		}
	}
	moved := false
	if scroll_touch_apply_axis(ctx, base_idx, true, dx) { moved = true }
	if scroll_touch_apply_axis(ctx, base_idx, false, dy) { moved = true }
	scroll_touch_record_sample(base, ctx.mouse, ctx.now_ms)
	// Keep shifted wrappers and thumbs glued to the new offsets same-frame.
	if scroll_sync_wrappers(ctx) || moved { wake_next_frame(ctx) }
}

Scroll_Panel_Reg :: struct {
	key:          u64,
	panel:        i32,
	state:        ^Scroll_State,
	opts:         Scroll_Opts,
	thumb_v_node: i32,
	thumb_h_node: i32,
	inert_wheel:  bool,
}

// wheel_hovered is the scroll-specific pointer test: inside the panel
// (clips/path respected) without occlusion shadowing, so the wheel works
// over the panel's own scrollbar thumb and through to the panel.
wheel_hovered :: proc(ctx: ^Context, key: u64) -> bool {
	idx, ok := lookup_prev(ctx, key)
	if !ok { return false }
	return point_hits_prev_node(ctx, prev_tree(ctx), idx, ctx.mouse)
}

wheel_ctrl_held :: proc(ctx: ^Context) -> bool {
	for ev in ctx.events {
		if ev.kind == .Wheel && !ev.consumed && ev.mods & Mods_Ctrl != 0 { return true }
	}
	return false
}

wheel_line_px :: proc(ctx: ^Context) -> f32 {
	// one wheel line ~= 3 text rows ~= 48 physical px at scale 1
	return 48.0 * ctx.scale
}

panel_dims :: proc(ctx: ^Context, panel: i32, opts: Scroll_Opts) -> (Px, Px) {
	if opts.width.kind == .Fixed && opts.height.kind == .Fixed {
		return opts.width.value, opts.height.value
	}
	if r, ok := last_rect(ctx, opts.key); ok { return r.w, r.h }
	w: Px = 0
	h: Px = 0
	if opts.width.kind == .Fixed { w = opts.width.value }
	if opts.height.kind == .Fixed { h = opts.height.value }
	return w, h
}

// scroll_view_dims is the content viewport inside the panel: a nonzero
// gutter reserves scrollbar lanes (vertical bar takes width, horizontal
// takes height).
scroll_view_dims :: proc(ctx: ^Context, panel: i32, opts: Scroll_Opts) -> (Px, Px) {
	pw, ph := panel_dims(ctx, panel, opts)
	if opts.gutter > 0 {
		axes := scroll_axes(opts)
		if .Y in axes { pw = max(pw - opts.gutter, 0) }
		if .X in axes { ph = max(ph - opts.gutter, 0) }
	}
	return pw, ph
}

content_rect :: proc(ctx: ^Context, panel: i32) -> (Rect, bool) {
	// wrapper is panel's first child (declared first in scroll_begin)
	t := cur_tree(ctx)
	if int(panel) >= len(t.nodes) { return {}, false }
	first := t.nodes[panel].first
	if first < 0 { return {}, false }
	c := t.content[first]
	return Rect{0, 0, c.x, c.y}, true
}

// reveal scrolls the scroller keyed `scroller_key` the minimum that brings
// `target_key` into its viewport (previous-frame rects), aligning a target
// larger than the viewport to its start. Writing replaces the remembered
// offset.
reveal :: proc(ctx: ^Context, scroller_key, target_key: u64, st: ^Scroll_State) {
	view, vok := last_rect(ctx, scroller_key)
	if !vok { return }
	target, tok := last_rect(ctx, target_key)
	if !tok { return }
	shift :: proc(lo, len, vlo, vlen: Px) -> Px {
		if lo < vlo || len > vlen {
			return vlo - lo
		} else if lo + len > vlo + vlen {
			return (vlo + vlen) - (lo + len)
		}
		return 0
	}
	apply_axis :: proc(delta, content_ext, last_ext, view_ext: Px, scroll, want, held: ^Px) {
		if delta == 0 { return }
		ns := max(scroll^ - delta, 0)
		ce := content_ext != 0 ? content_ext : last_ext
		if ce > 0 { ns = clamp_px(ns, 0, max(ce - view_ext, 0)) }
		scroll^ = ns
		want^ = ns
		held^ = ns
	}
	apply_axis(shift(target.y, target.h, view.y, view.h), st.content_h, st.last_content_h, view.h, &st.scroll_y, &st.want_y, &st.held_y)
	apply_axis(shift(target.x, target.w, view.x, view.w), st.content_w, st.last_content_w, view.w, &st.scroll_x, &st.want_x, &st.held_x)
}

// --- scrollbar thumbs -------------------------------------------------------

THUMB_GRAB_PAD :: f32(5.0) // logical px each side
THUMB_EDGE_INSET :: f32(4.0) // logical px from panel edges
THUMB_THICK :: f32(6.0) // logical px across the track
THUMB_MIN_LEN :: f32(12.0) // logical px along the track
THUMB_AXIS_YIELD :: f32(10.0) // corner inset for the other axis's bar

Thumb_Geom :: struct {
	thick:      Px,
	len:        Px,
	track:      Px,
	max_scroll: Px,
	off:        Vec2,
}

// thumb_geom computes one axis's scrollbar geometry from panel/viewport
// and content extents (positive scroll convention).
thumb_geom :: proc(pw, ph, vw, vh, cw, ch, scroll_x, scroll_y: Px, scale: f32, vertical, has_v, has_h: bool, gutter: Px) -> (Thumb_Geom, bool) {
	sc := scale > 0 ? scale : 1
	panel_main := vertical ? ph : pw
	panel_cross := vertical ? pw : ph
	view_main := vertical ? vh : vw
	content_main := vertical ? ch : cw
	scroll_main := vertical ? scroll_y : scroll_x
	has_other := vertical ? has_h : has_v
	if content_main <= view_main || view_main <= 1 { return {}, false }
	inset := Px(THUMB_EDGE_INSET * sc)
	track := panel_main - 2 * inset
	if has_other { track -= gutter > 0 ? gutter : Px(THUMB_AXIS_YIELD * sc) }
	if track <= 1 { return {}, false }
	tlen := clamp_px(track * view_main / content_main, Px(THUMB_MIN_LEN * sc), track)
	max_scroll := content_main - view_main
	progress := max_scroll > 0 ? f32(scroll_main) / f32(max_scroll) : 0
	slide := Px(progress * f32(track - tlen))
	thick := Px(THUMB_THICK * sc)
	cross_pos := gutter > 0 ? panel_cross - gutter + (gutter - thick) * 0.5 : panel_cross - inset - thick
	off := vertical ? Vec2{cross_pos, inset + slide} : Vec2{inset + slide, cross_pos}
	return Thumb_Geom{thick = thick, len = tlen, track = track, max_scroll = max_scroll, off = off}, true
}

@(private = "file")
scroll_thumb_geom :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State, vertical, has_v, has_h: bool) -> (Thumb_Geom, bool) {
	pw, ph := panel_dims(ctx, -1, opts)
	vw, vh := scroll_view_dims(ctx, -1, opts)
	cw := st.content_w
	if cw == 0 { cw = st.last_content_w }
	ch := st.content_h
	if ch == 0 { ch = st.last_content_h }
	return thumb_geom(pw, ph, vw, vh, cw, ch, st.scroll_x, st.scroll_y, ctx.scale, vertical, has_v, has_h, opts.gutter)
}

// scrollbar_thumb requests the vertical or horizontal thumb for the
// current scroll panel; scroll_end declares it as a sibling of the wrap
// inside the panel (so it never inflates the content extent).
scrollbar_thumb :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State, vertical: bool) {
	if vertical {
		st.want_thumb_v = true
	} else {
		st.want_thumb_h = true
	}
}

@(private = "file")
scroll_thumb_key :: proc(opts: Scroll_Opts, vertical: bool) -> u64 {
	if opts.key == 0 { return 0 }
	return key_from(opts.key, vertical ? "scroll_thumb_v" : "scroll_thumb_h")
}

@(private = "file")
declare_scroll_thumb :: proc(ctx: ^Context, opts: Scroll_Opts, st: ^Scroll_State, vertical, has_v, has_h: bool) -> i32 {
	thumb_key := scroll_thumb_key(opts, vertical)
	if thumb_key == 0 { return -1 }
	geom, gok := scroll_thumb_geom(ctx, opts, st, vertical, has_v, has_h)
	scale := ctx.scale

	// interaction against last frame's thumb rect, with the widened grab
	sig: Signal
	if tr, ok := last_rect(ctx, thumb_key); ok {
		pad := Px(THUMB_GRAB_PAD * scale)
		grab := vertical ? Rect{tr.x - pad, tr.y, tr.w + 2 * pad, tr.h} : Rect{tr.x, tr.y - pad, tr.w, tr.h + 2 * pad}
		sig = signal_in(ctx, thumb_key, grab)
	} else {
		sig = signal(ctx, thumb_key)
	}
	if ctx.pointer_cancel_this_frame {
		st.drag_x_active = false
		st.drag_y_active = false
	}
	pressed := ctx.press_this_frame && ctx.claimant_key == thumb_key && ctx.claimant_button == .Left
	drag_active := vertical ? &st.drag_y_active : &st.drag_x_active
	drag_start := vertical ? &st.drag_start_y : &st.drag_start_x
	drag_start_scroll := vertical ? &st.drag_start_scroll_y : &st.drag_start_scroll_x
	scroll_p := vertical ? &st.scroll_y : &st.scroll_x
	want_p := vertical ? &st.want_y : &st.want_x
	held_p := vertical ? &st.held_y : &st.held_x
	mouse_axis := vertical ? ctx.mouse.y : ctx.mouse.x
	if pressed {
		drag_active^ = false
		drag_start^ = mouse_axis
		drag_start_scroll^ = scroll_p^
	}
	if sig.dragging {
		drag_consume(ctx, thumb_key)
		if !drag_active^ {
			drag_active^ = true
			drag_start^ = mouse_axis
			drag_start_scroll^ = scroll_p^
		}
		if gok && geom.max_scroll > 0 && geom.track > geom.len {
			travel := f32(mouse_axis - drag_start^)
			px_per_scroll := f32(geom.track - geom.len) / f32(geom.max_scroll)
			if px_per_scroll > 0 {
				ns := clamp_px(Px(f32(drag_start_scroll^) + travel / px_per_scroll), 0, geom.max_scroll)
				scroll_p^ = ns
				want_p^ = ns
				held_p^ = ns
			}
		}
	}

	hot := sig.dragging || sig.hovering
	if hot { cursor_request(ctx, .Arrow) }
	// recompute placement after any drag write so the thumb tracks the pointer
	geom, gok = scroll_thumb_geom(ctx, opts, st, vertical, has_v, has_h)
	if !gok { return -1 }
	bg := hot ? pack_srgb8(255, 255, 255, 96) : pack_srgb8(255, 255, 255, 48)
	w := vertical ? geom.thick : geom.len
	h := vertical ? geom.len : geom.thick
	radius := geom.thick * 0.5
	idx := box(ctx, Options{
		key = thumb_key,
		width = sizing_fixed(w), height = sizing_fixed(h),
		bg = bg, radius = radius,
		clickable = true, hit = .Stop,
		fixed_pos = geom.off,
	})
	if idx >= 0 && opts.gutter == 0 {
		cur_tree(ctx).nodes[idx].flags |= 1 << u32(Node_Flag.Level_Lift)
	}
	return idx
}

@(private = "file")
update_scroll_thumb_node :: proc(ctx: ^Context, reg: Scroll_Panel_Reg, vertical: bool) {
	node := vertical ? reg.thumb_v_node : reg.thumb_h_node
	if node < 0 { return }
	tt := cur_tree(ctx)
	if int(node) >= len(tt.nodes) { return }
	has_v := reg.thumb_v_node >= 0
	has_h := reg.thumb_h_node >= 0
	geom, gok := scroll_thumb_geom(ctx, reg.opts, reg.state, vertical, has_v, has_h)
	if !gok { return }
	if node_fixed_pos(tt, node) != geom.off {
		set_node_fixed_pos(tt, node, geom.off)
	}
}

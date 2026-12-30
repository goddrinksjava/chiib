package ui

// Touch and pointer gesture recognizers (long press, pinch-to-zoom/pan).

import "core:math"

// --- mobile gesture primitives ---

// Long_Press_State is the caller-owned timer/state for ui.long_press.
Long_Press_State :: struct {
	timer:   Timer,
	fired:   bool,
	pressed: bool,
	origin:  Vec2,
	kind:    Pointer_Kind,
}

@(private = "file")
long_press_reset :: proc(st: ^Long_Press_State) {
	timer_stop(&st.timer)
	st.pressed = false
	st.fired = false
}

// long_press returns true on the single frame a press on `key` has been
// held for `delay_ms` without dragging past pointer slop. Waiting uses one
// exact wake deadline; firing wakes one settle frame and suppresses the
// subsequent release click. Drag slop, release, focus loss, and
// Pointer_Cancel cancel without firing.
long_press :: proc(ctx: ^Context, key: u64, st: ^Long_Press_State, delay_ms := i64(500)) -> bool {
	if ctx == nil || st == nil || key == 0 || inert_has(ctx, .Pointer) {
		if st != nil { long_press_reset(st) }
		return false
	}
	cancelled := ctx.pointer_cancel_this_frame
	if !cancelled {
		for ev in ctx.events {
			if ev.kind == .Focus_Lost || ev.kind == .Pointer_Left {
				cancelled = true
				break
			}
		}
	}
	if cancelled {
		long_press_reset(st)
		return false
	}
	if st.pressed && !left_mouse_down(ctx) {
		long_press_reset(st)
	}
	if !st.pressed && ctx.press_this_frame && ctx.press_button == .Left {
		if subtree_hits(ctx, key, ctx.press_pos) {
			st.pressed = true
			st.fired = false
			st.origin = ctx.press_pos
			st.kind = ctx.press_pointer_kind
			timer_restart(ctx, &st.timer)
		}
	}
	if !st.pressed { return false }
	slop := pointer_drag_slop(ctx, st.kind)
	dx := f32(ctx.mouse.x - st.origin.x)
	dy := f32(ctx.mouse.y - st.origin.y)
	if dx * dx + dy * dy >= slop * slop {
		long_press_reset(st)
		return false
	}
	if st.fired { return false }
	elapsed, ok := timer_elapsed(ctx, &st.timer)
	if ok && elapsed >= delay_ms {
		st.fired = true
		timer_stop(&st.timer)
		ctx.grab_suppressed_click = true
		wake_next_frame(ctx)
		return true
	}
	timer_wake(ctx, &st.timer, delay_ms)
	return false
}

// Pinch_Pan_State is the caller-owned two-pointer gesture state.
Pinch_Pan_State :: struct {
	active:      bool,
	id_a, id_b:  u32,
	prev_dist:   f32,
	prev_center: Vec2,
}

// Pinch_Pan_Result is one frame's pinch/pan query output.
Pinch_Pan_Result :: struct {
	active:      bool,
	started:     bool, // Bucket A edge -> wake_next_frame
	ended:       bool, // Bucket A edge -> wake_next_frame
	scale_delta: f32,  // multiplicative factor (1.0 when unchanged)
	pan_delta:   Vec2, // centroid movement in physical px
	centroid:    Vec2, // current midpoint in physical px
}

@(private = "file")
pinch_pan_point_allowed :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	n := &pt.nodes[idx]
	if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) { return false }
	if !point_hits_prev_node(ctx, pt, idx, pos) { return false }
	if press_shadowed_in(ctx, pt, idx, pos, ctx.regions_prev[:], true, true) { return false }
	return true
}

// pinch_pan reports a two-pointer pinch/pan inside `key`'s previous-frame
// rect, ignoring presses shadowed by higher overlays and pointer-inert
// scopes. Movement is Bucket B (no wake); start, end, and cancel abort are
// Bucket A and wake one settle frame. While two pointers are active the
// context suppresses single-pointer clicks and touch scrolling.
pinch_pan :: proc(ctx: ^Context, key: u64, st: ^Pinch_Pan_State) -> Pinch_Pan_Result {
	res: Pinch_Pan_Result
	res.scale_delta = 1.0
	if ctx == nil || st == nil || key == 0 {
		res.scale_delta = 1.0
		return res
	}
	if inert_has(ctx, .Pointer) {
		if st.active {
			st.active = false
			res.ended = true
			res.centroid = st.prev_center
			wake_next_frame(ctx)
		}
		return res
	}
	idx, have_prev := lookup_prev(ctx, key)
	pt := prev_tree(ctx)
	if !st.active {
		if ctx.pointer_cancel_this_frame || !have_prev { return res }
		eligible: [2]int = {-1, -1}
		n := 0
		for i in 0..<MAX_POINTERS {
			if !ctx.pointers[i].active { continue }
			if !pinch_pan_point_allowed(ctx, pt, idx, ctx.pointers[i].pos) { continue }
			if n < 2 { eligible[n] = i; n += 1 }
		}
		if n < 2 { return res }
		a := ctx.pointers[eligible[0]].pos
		b := ctx.pointers[eligible[1]].pos
		dx := f32(b.x - a.x)
		dy := f32(b.y - a.y)
		dist := math_sqrt(dx * dx + dy * dy)
		center := Vec2{(a.x + b.x) * 0.5, (a.y + b.y) * 0.5}
		st.active = true
		st.id_a = ctx.pointers[eligible[0]].id
		st.id_b = ctx.pointers[eligible[1]].id
		st.prev_dist = dist
		st.prev_center = center
		res.active = true
		res.started = true
		res.scale_delta = 1.0
		res.centroid = center
		wake_next_frame(ctx)
		return res
	}
	ia := pointer_slot_find(ctx, st.id_a)
	ib := pointer_slot_find(ctx, st.id_b)
	if ia < 0 || ib < 0 || ctx.pointer_cancel_this_frame {
		st.active = false
		res.active = false
		res.ended = true
		res.scale_delta = 1.0
		res.centroid = st.prev_center
		wake_next_frame(ctx)
		return res
	}
	a := ctx.pointers[ia].pos
	b := ctx.pointers[ib].pos
	dx := f32(b.x - a.x)
	dy := f32(b.y - a.y)
	dist := math_sqrt(dx * dx + dy * dy)
	center := Vec2{(a.x + b.x) * 0.5, (a.y + b.y) * 0.5}
	scale_delta: f32 = 1.0
	if st.prev_dist > 0 && dist > 0 {
		scale_delta = dist / st.prev_dist
	}
	pan_delta := Vec2{center.x - st.prev_center.x, center.y - st.prev_center.y}
	st.prev_dist = dist
	st.prev_center = center
	res.active = true
	res.scale_delta = scale_delta
	res.pan_delta = pan_delta
	res.centroid = center
	return res
}

@(private = "file")
math_sqrt :: proc(v: f32) -> f32 {
	return f32(math.sqrt(f64(v)))
}


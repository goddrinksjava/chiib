package ui

import "core:time"
import r "chiib:render"

// end_frame validates container balance, runs the four-pass solver, and
// returns the first recorded error (if any). Build closure errors are
// the caller's; declaration errors surface here via the error bind.
end_frame :: proc(ctx: ^Context) -> Error {
	if len(ctx.open) > 0 {
		// under-pop: typed error + force-close. NOT an assert: an app
		// that early-returns mid-build is a recoverable declaration
		// error (fuzz seed 3 proved the old assert made recovery
		// unreachable in this dialect, where asserts never compile out)
		record_error(ctx, .Unbalanced)
		for len(ctx.open) > 0 { end(ctx) }
	}
	// Touch scrolling claims/steals a drag before area resolution so a
	// scroll gesture never also starts a text selection or child click.
	scroll_touch_arbitrate(ctx)
	// areas resolve before focus arbitration: a stolen grab must not
	// press-to-focus its claimant (slice 5)
	areas_resolve(ctx)
	area_frame_end(ctx)
	arbitrate_focus(ctx)
	scroll_arbitrate_wheel(ctx)
	resolve_ime(ctx)
	if ctx.ime_caret_req_key != 0 {
		if ctx.ime_key == ctx.ime_caret_req_key {
			ctx.ime_caret = ctx.ime_caret_req
		}
		ctx.ime_caret_req_key = 0
	}
	solve(ctx)
	scroll_record_extents(ctx)
	scroll_update_thumbs(ctx)
	subsurface_update_fit(ctx)
	// finite-size tripwire: non-finite solved geometry is a layout error,
	// paints nothing (matches Rust plan §2.3 contract).
	t := cur_tree(ctx)
	geom_ok := true
	for i in 0..<len(t.nodes) {
		s := t.sizes[i]
		rc := t.rects[i]
		if !is_finite(s.x) || !is_finite(s.y) || !is_finite(rc.x) || !is_finite(rc.y) || !is_finite(rc.w) || !is_finite(rc.h) {
			record_error(ctx, .Layout_Contract)
			geom_ok = false
		}
	}
	// walk only on finite geometry (non-finite records would poison
	// backends; Layout_Contract already bound above)
	if geom_ok {
		when CHIIB_INSPECT {
			emit_tok := profile_pass_begin(ctx, .Emit, "emit")
			emit_t0 := time.tick_now()
			walk(ctx)
			ctx.pass_timings.emit_us = u32(max(i64(time.tick_since(emit_t0)) / i64(time.Microsecond), 0))
			profile_span_end(ctx, emit_tok)
		} else {
			walk(ctx)
		}
	} else {
		r.cmdlist_reset(&ctx.cmds)
	}
	finish_events_frame(ctx)
	ctx.in_frame = false
	return ctx.first_error
}

is_finite :: proc(v: Px) -> bool {
	return v == v && v > -1e30 && v < 1e30
}

// Previous-frame readbacks. (Rect, false) on first declaration.
last_rect :: proc(ctx: ^Context, k: u64) -> (Rect, bool) {
	idx, ok := lookup_prev(ctx, k)
	if !ok { return {}, false }
	return prev_tree(ctx).rects[idx], true
}

last_size :: proc(ctx: ^Context, k: u64) -> (Vec2, bool) {
	idx, ok := lookup_prev(ctx, k)
	if !ok { return {}, false }
	return prev_tree(ctx).sizes[idx], true
}

last_content :: proc(ctx: ^Context, k: u64) -> (Vec2, bool) {
	idx, ok := lookup_prev(ctx, k)
	if !ok { return {}, false }
	return prev_tree(ctx).content[idx], true
}

lookup_prev :: proc(ctx: ^Context, k: u64) -> (i32, bool) {
	if k == 0 || len(ctx.keymap) == 0 { return -1, false }
	mask := u64(len(ctx.keymap) - 1)
	slot := (k ~ (k >> 29)) & mask
	pt := prev_tree(ctx)
	for probe in 0..<len(ctx.keymap) {
		e := &ctx.keymap[(slot + u64(probe)) & mask]
		if e.key == k {
			// prev buffer holds whichever index was current last frame:
			// prev_idx if the key was re-declared this frame, else cur_idx
			// (inserted last frame, not yet overwritten).
			cand := e.prev_idx
			if cand < 0 || int(cand) >= len(pt.nodes) || pt.nodes[cand].key != k {
				cand = e.cur_idx
			}
			if cand >= 0 && int(cand) < len(pt.nodes) && pt.nodes[cand].key == k {
				return cand, true
			}
			return -1, false
		}
		if e.key == 0 { return -1, false }
	}
	return -1, false
}

// node_count is a test/diagnostic helper.
node_count :: proc(ctx: ^Context) -> int { return len(cur_tree(ctx).nodes) }
root_rect :: proc(ctx: ^Context) -> Rect {
	t := cur_tree(ctx)
	r := find_root(t)
	if r < 0 { return {} }
	return t.rects[r]
}
rect_of :: proc(ctx: ^Context, idx: i32) -> Rect {
	return cur_tree(ctx).rects[idx]
}
node_size_of :: proc(ctx: ^Context, idx: i32) -> Vec2 {
	return cur_tree(ctx).sizes[idx]
}

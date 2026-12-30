package ui

// Horizontal virtualized list: windowed declaration over a large
// horizontal model with id-keyed measured widths, cumulative-offset rebuilds
// only on generation/feedback change, scroll anchoring by item id,
// ping-pong eviction of gone ids on model remap, DPI width rescale,
// wheel-peek window prediction, and optional snap-to-item settling.
//
// Usage (inside scroll_scope with axes = {.X} or flow = .Row):
//   if first, last, ok := ui.hlist_scope(ctx, &hl, &scroll, viewport_w, count, id_of, gen, est_w, user); ok {
//       for i in first..<last { declare item with key = ui.hlist_item_key(&hl, id_of(i, user)) }
//   }

HList_State :: struct {
	widths_map:     [dynamic]HList_WEntry, // open-addressing id -> width
	widths_mask:    u32,
	scratch_map:    [dynamic]HList_WEntry, // remap ping-pong scratch
	ids:            [dynamic]u64, // ids at last build (parallel to cum)
	cum:            [dynamic]f32, // cumulative offsets (count+1)
	built_gen:      u64,
	feedback_dirty: bool,
	anchor_id:      u64,
	anchor_delta:   f32,
	first, last:    i32, // window declared last frame (feedback source)
	widths_n:       int,
	total_w:        f32,
	count:          i32,
	scale_stamp:    f32,
	wrapper_key:    u64,
	content_offset: Px, // hlist content left relative to scroller content left
	last_frame:     u64, // ctx.frame_no when this hlist was last declared
}

HList_WEntry :: struct {
	key: u64,
	w:   f32,
	set: bool,
	_:   u32,
}

// hlist_item_key scopes an item id under the hlist wrapper key so two hlists
// with shared ids never collide in the keymap.
hlist_item_key :: proc(hl: ^HList_State, id: u64) -> u64 {
	return key_of(hl.wrapper_key, id)
}

@(private = "file")
hlist_width_find :: proc(hl: ^HList_State, id: u64) -> (f32, bool) {
	if len(hl.widths_map) == 0 { return 0, false }
	mask := u32(len(hl.widths_map) - 1)
	slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
	for probe in 0..<len(hl.widths_map) {
		e := &hl.widths_map[(slot + u32(probe)) & mask]
		if !e.set { return 0, false }
		if e.key == id { return e.w, true }
	}
	return 0, false
}

@(private = "file")
hlist_width_get :: proc(hl: ^HList_State, id: u64, est: f32) -> f32 {
	w, ok := hlist_width_find(hl, id)
	if ok { return w }
	return est
}

@(private = "file")
hlist_width_set :: proc(hl: ^HList_State, id: u64, w: f32) -> bool {
	if len(hl.widths_map) == 0 { hlist_map_init(hl, 1024) }
	if hl.widths_n * 10 >= len(hl.widths_map) * 7 {
		hlist_map_grow(hl)
	}
	mask := u32(len(hl.widths_map) - 1)
	slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
	for probe in 0..<len(hl.widths_map) {
		e := &hl.widths_map[(slot + u32(probe)) & mask]
		if !e.set {
			e.key = id
			e.w = w
			e.set = true
			hl.widths_n += 1
			return true
		}
		if e.key == id {
			d := e.w - w
			if d <= 0.01 && d >= -0.01 { return false }
			e.w = w
			return true
		}
	}
	return true
}

@(private = "file")
hlist_map_init :: proc(hl: ^HList_State, cap_pow2: int) {
	if hl.widths_map != nil { return }
	n := 16
	for n < cap_pow2 { n *= 2 }
	hl.widths_map = make([dynamic]HList_WEntry, n)
	hl.widths_mask = u32(n - 1)
}

@(private = "file")
hlist_map_grow :: proc(hl: ^HList_State) {
	old := hl.widths_map
	n := len(old) * 2
	nm := make([dynamic]HList_WEntry, n)
	mask := u32(n - 1)
	for e in old {
		if !e.set { continue }
		slot := u32(e.key * 0x9E3779B97F4A7C15 >> 32) & mask
		for probe in 0..<n {
			s := (slot + u32(probe)) & mask
			if !nm[s].set {
				nm[s] = e
				break
			}
		}
	}
	if len(hl.scratch_map) >= len(old) {
		delete(old)
	} else {
		delete(hl.scratch_map)
		hl.scratch_map = old
	}
	hl.widths_map = nm
	hl.widths_mask = mask
}

@(private = "file")
hlist_evict_gone :: proc(hl: ^HList_State, cnt: i32, id_of: proc(i: i32, user: rawptr) -> u64, user: rawptr) {
	if len(hl.widths_map) == 0 { return }
	if len(hl.scratch_map) != len(hl.widths_map) {
		if len(hl.scratch_map) > 0 { delete(hl.scratch_map) }
		hl.scratch_map = make([dynamic]HList_WEntry, len(hl.widths_map))
	}
	for &e in hl.scratch_map { e = {} }
	mask := u32(len(hl.scratch_map) - 1)
	new_n := 0
	for i in 0..<cnt {
		id := id_of(i, user)
		w, ok := hlist_width_find(hl, id)
		if !ok { continue }
		slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
		for probe in 0..<len(hl.scratch_map) {
			e := &hl.scratch_map[(slot + u32(probe)) & mask]
			if !e.set {
				e.key = id
				e.w = w
				e.set = true
				new_n += 1
				break
			}
			if e.key == id { break }
		}
	}
	tmp := hl.widths_map
	hl.widths_map = hl.scratch_map
	hl.scratch_map = tmp
	hl.widths_mask = u32(len(hl.widths_map) - 1)
	hl.widths_n = new_n
}

@(private = "file")
hlist_rescale :: proc(hl: ^HList_State, ratio: f32) {
	for &e in hl.widths_map {
		if e.set { e.w *= ratio }
	}
}

// hlist_begin computes the visible horizontal window and opens the shifted row.
// `id_of(i, user)` returns a stable nonzero item id for model index `i`.
hlist_begin :: proc(
	ctx: ^Context,
	hl: ^HList_State,
	scroll: ^Scroll_State,
	viewport_w: Px,
	count: i32,
	id_of: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	est_w: Px,
	user: rawptr = nil,
) -> (i32, i32) {
	cnt := count
	if cnt < 0 { cnt = 0 }
	if hl.wrapper_key == 0 {
		hl.wrapper_key = key_of(scroll.key, u64(uintptr(hl)))
	}
	// Apply last frame's solved widths before any rebuild/rescale.
	if hl.last_frame > 0 && hl.last_frame + 1 == ctx.frame_no && len(hl.ids) > 0 && hl.first < hl.last {
		pt := prev_tree(ctx)
		declared: i32 = 0
		window_n := hl.last - hl.first
		for i in hl.first..<hl.last {
			if int(i) >= len(hl.ids) { break }
			id := hl.ids[i]
			idx, ok := lookup_prev(ctx, hlist_item_key(hl, id))
			if !ok { idx, ok = lookup_prev(ctx, id) }
			if ok {
				w := f32(pt.sizes[idx].x)
				if w > 0 && hlist_width_set(hl, id, w) {
					hl.feedback_dirty = true
				}
				declared += 1
			}
		}
		if declared != window_n {
			record_error(ctx, .Row_Count)
		}
	}
	// Scale change rescales physical-px widths before rebuild.
	scale := ctx.scale
	if hl.scale_stamp == 0 {
		hl.scale_stamp = scale
	} else if hl.scale_stamp != scale {
		ratio := scale / hl.scale_stamp
		hl.scale_stamp = scale
		hlist_rescale(hl, ratio)
		hl.feedback_dirty = true
	}
	if pr, pok := last_rect(ctx, scroll.key); pok {
		if wr, wok := last_rect(ctx, hl.wrapper_key); wok {
			hl.content_offset = Px(f32(wr.x - pr.x) + f32(scroll.last_shift_x))
		}
	}

	model_changed := gen != hl.built_gen || i32(len(hl.ids)) != cnt
	need_rebuild := model_changed || hl.feedback_dirty || len(hl.cum) == 0
	if need_rebuild {
		if model_changed { hlist_evict_gone(hl, cnt, id_of, user) }
		hlist_cap_anchor(hl, scroll)
		hlist_rebuild_cum(hl, cnt, id_of, gen, est_w, user)
		hlist_apply_anchor(ctx, hl, scroll, viewport_w)
		hl.feedback_dirty = false
	}
	hl.count = cnt

	// Window from predicted view left (scroll + wheel peek - content offset).
	advance: f32 = 0
	if scan := wheel_peek(ctx, scroll.key, 0, Mods_Ctrl | Mods_Alt | Mods_Super); scan.claimed {
		advance = scan.dx
	}
	vis_w := f32(viewport_w)
	max_left := max(hl.total_w - vis_w, 0)
	view_left := clamp(f32(scroll.scroll_x) + advance - f32(hl.content_offset), 0, max_left)
	view_right := view_left + vis_w
	EDGE :: i32(2)
	first_vis := hlist_lower_bound_cum(hl, view_left)
	last_vis := hlist_upper_bound_cum(hl, view_right)
	first := max(first_vis - EDGE, 0)
	last := min(last_vis + EDGE, cnt)
	if first > cnt { first = cnt }
	if last < first { last = first }
	hl.first = first
	hl.last = last
	hl.last_frame = ctx.frame_no

	if first_vis >= 0 && first_vis < cnt && int(first_vis) < len(hl.ids) {
		hl.anchor_id = hl.ids[first_vis]
		hl.anchor_delta = (f32(scroll.scroll_x) - f32(hl.content_offset)) - hl.cum[first_vis]
	}

	// Open shifted row: pad_left = cum[first]; fill height so items solve on frame 1.
	row(ctx, Options{
		key    = hl.wrapper_key,
		pad    = {l = Px(hl.cum[first])},
		width  = sizing_fit(),
		height = sizing_fill(1),
	})
	return first, last
}

// hlist_end declares the tail spacer and closes the shifted row.
hlist_end :: proc(ctx: ^Context, hl: ^HList_State, scroll: ^Scroll_State) {
	tail := hl.total_w - hl.cum[hl.last]
	if tail > 0 {
		box(ctx, Options{width = sizing_fixed(Px(tail)), height = sizing_fixed(1), hit = .Ignore})
	}
	end(ctx)
}

// hlist_scope opens the horizontal virtualized window and closes it at block
// exit. Use `if first, last, ok := ui.hlist_scope(...); ok { ... }`.
@(deferred_in_out = hlist_scope_end)
hlist_scope :: proc(
	ctx: ^Context,
	hl: ^HList_State,
	scroll: ^Scroll_State,
	viewport_w: Px,
	count: i32,
	id_of: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	est_w: Px,
	user: rawptr = nil,
) -> (first: i32, last: i32, ok: bool) {
	first, last = hlist_begin(ctx, hl, scroll, viewport_w, count, id_of, gen, est_w, user)
	return first, last, true
}

hlist_scope_end :: proc(
	ctx: ^Context,
	hl: ^HList_State,
	scroll: ^Scroll_State,
	viewport_w: Px,
	count: i32,
	id_of: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	est_w: Px,
	user: rawptr,
	first: i32,
	last: i32,
	ok: bool,
) {
	hlist_end(ctx, hl, scroll)
}

@(private = "file")
hlist_cap_anchor :: proc(hl: ^HList_State, scroll: ^Scroll_State) {
	if len(hl.ids) == 0 { return }
	pos := f32(scroll.scroll_x) - f32(hl.content_offset)
	fv := hlist_lower_bound_cum(hl, pos)
	if fv >= 0 && int(fv) < len(hl.ids) {
		hl.anchor_id = hl.ids[fv]
		hl.anchor_delta = pos - hl.cum[fv]
	}
}

@(private = "file")
hlist_apply_anchor :: proc(ctx: ^Context, hl: ^HList_State, scroll: ^Scroll_State, viewport_w: Px) {
	old_x := scroll.scroll_x
	if hl.anchor_id != 0 {
		for i in 0..<len(hl.ids) {
			if hl.ids[i] == hl.anchor_id {
				scroll.scroll_x = Px(f32(hl.content_offset) + hl.cum[i] + hl.anchor_delta)
				break
			}
		}
	}
	if scroll.scroll_x < 0 { scroll.scroll_x = 0 }
	max_x := Px(hl.total_w) - viewport_w
	if max_x < 0 { max_x = 0 }
	if scroll.scroll_x > max_x { scroll.scroll_x = max_x }
	if scroll.scroll_x != old_x { wake_next_frame(ctx) }
}

@(private = "file")
hlist_rebuild_cum :: proc(hl: ^HList_State, count: i32, id_of: proc(i: i32, user: rawptr) -> u64, gen: u64, est_w: Px, user: rawptr) {
	clear(&hl.ids)
	clear(&hl.cum)
	append(&hl.cum, 0)
	total: f32 = 0
	for i in 0..<count {
		id := id_of(i, user)
		append(&hl.ids, id)
		w := hlist_width_get(hl, id, f32(est_w))
		total += w
		append(&hl.cum, total)
	}
	hl.total_w = total
	hl.built_gen = gen
}

@(private = "file")
hlist_lower_bound_cum :: proc(hl: ^HList_State, x: f32) -> i32 {
	if len(hl.cum) < 2 { return 0 }
	lo: i32 = 0
	hi := i32(len(hl.cum) - 1)
	for lo < hi {
		mid := (lo + hi) / 2
		if hl.cum[mid+1] <= x { lo = mid + 1 } else { hi = mid }
	}
	return lo
}

@(private = "file")
hlist_upper_bound_cum :: proc(hl: ^HList_State, x: f32) -> i32 {
	if len(hl.cum) < 2 { return 0 }
	lo: i32 = 0
	hi := i32(len(hl.cum) - 1)
	for lo < hi {
		mid := (lo + hi) / 2
		if hl.cum[mid] < x { lo = mid + 1 } else { hi = mid }
	}
	return lo
}

// hlist_reveal scrolls item `index` to the viewport left edge (cum math —
// works for never-declared items, same-frame).
hlist_reveal :: proc(hl: ^HList_State, scroll: ^Scroll_State, index: i32) {
	if hl == nil || scroll == nil { return }
	if index < 0 || index >= hl.count || int(index) >= len(hl.cum) { return }
	scroll.scroll_x = Px(f32(hl.content_offset) + hl.cum[index])
}

// hlist_snap_step settles `scroll.scroll_x` smoothly onto the nearest item
// boundary once touch drag, thumb drag, and fling have stopped. Returns the
// nearest item index (`0` when empty). Respects `ctx.motion_scale` and wakes
// next frame only while settling.
hlist_snap_step :: proc(
	ctx: ^Context,
	hl: ^HList_State,
	scroll: ^Scroll_State,
	half_life_ms: f32 = 55,
	eps: f32 = 0.5,
) -> i32 {
	if hl == nil || scroll == nil || hl.count <= 0 || len(hl.cum) < 2 { return 0 }
	pos := max(f32(scroll.scroll_x) - f32(hl.content_offset), 0)
	idx := min(hlist_lower_bound_cum(hl, pos), hl.count - 1)
	if idx + 1 < hl.count && int(idx + 1) < len(hl.cum) {
		if abs(pos - hl.cum[idx+1]) < abs(pos - hl.cum[idx]) {
			idx += 1
		}
	}
	// Do not fight active drags or fast flings.
	if scroll.touch_scroll_active || scroll.drag_x_active || abs(scroll.vx) > 40 {
		return idx
	}
	target_x := Px(f32(hl.content_offset) + hl.cum[idx])
	scale := ctx != nil ? ctx.motion_scale : 1.0
	if !(scale > 0) {
		scroll.scroll_x = target_x
		return idx
	}
	dt := ctx != nil ? f32(ctx.dt_ms) : 0
	next_x := Px(anim_step(f32(scroll.scroll_x), f32(target_x), half_life_ms * scale, eps, dt))
	scroll.scroll_x = next_x
	if next_x != target_x && ctx != nil {
		wake_next_frame(ctx)
	}
	return idx
}

// hlist_free releases app-side state storage (shutdown).
hlist_free :: proc(hl: ^HList_State) {
	delete(hl.widths_map)
	delete(hl.scratch_map)
	delete(hl.ids)
	delete(hl.cum)
}

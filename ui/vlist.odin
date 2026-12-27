package ui

// Virtualized list (plan §2.8): windowed declaration over a large
// model with id-keyed measured heights, cumulative-offset rebuilds
// only on generation/feedback change, scroll anchoring by row id,
// ping-pong eviction of gone ids on model remap, DPI height rescale,
// and hover-aware wheel-peek window prediction.
//
// Usage (inside scroll_begin..scroll_end):
//   first, last := ui.vlist_begin(ctx, &vl, &scroll, viewport_h, count, id_of, gen, est_h, user)
//   for i in first..<last { declare row with key = ui.vlist_row_key(&vl, id_of(i, user)) }
//   ui.vlist_end(ctx, &vl, &scroll)
// Row keys may be the raw ids (single-vlist compatibility) or
// vlist_row_key-scoped (collision-free across vlists sharing ids).
// Emitted-count mismatch is error-bound.

VList_State :: struct {
	heights_map:    [dynamic]VList_HEntry, // open-addressing id -> height
	heights_mask:   u32,
	scratch_map:    [dynamic]VList_HEntry, // remap ping-pong scratch
	ids:            [dynamic]u64, // ids at last build (parallel to cum)
	cum:            [dynamic]f32, // cumulative offsets (count+1)
	built_gen:      u64,
	feedback_dirty: bool,
	anchor_id:      u64,
	anchor_delta:   f32,
	first, last:    i32, // window declared last frame (feedback source)
	heights_n:      int,
	total_h:        f32,
	count:          i32,
	scale_stamp:    f32,
	wrapper_key:    u64,
	content_offset: Px, // vlist content top relative to scroller content top
	last_frame:     u64, // ctx.frame_no when this vlist was last declared
}

VList_HEntry :: struct {
	key: u64,
	h:   f32,
	set: bool,
	_:   u32,
}

// vlist_row_key scopes a row id under the vlist wrapper key so two vlists
// with shared ids never collide in the keymap.
vlist_row_key :: proc(vl: ^VList_State, id: u64) -> u64 {
	return key_of(vl.wrapper_key, id)
}

vlist_height_find :: proc(vl: ^VList_State, id: u64) -> (f32, bool) {
	if len(vl.heights_map) == 0 { return 0, false }
	mask := u32(len(vl.heights_map) - 1)
	slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
	for probe in 0..<len(vl.heights_map) {
		e := &vl.heights_map[(slot + u32(probe)) & mask]
		if !e.set { return 0, false }
		if e.key == id { return e.h, true }
	}
	return 0, false
}

vlist_height_get :: proc(vl: ^VList_State, id: u64, est: f32) -> f32 {
	h, ok := vlist_height_find(vl, id)
	if ok { return h }
	return est
}

vlist_height_set :: proc(vl: ^VList_State, id: u64, h: f32) -> bool {
	// returns true if changed (0.01 px epsilon suppresses float noise)
	if len(vl.heights_map) == 0 { vlist_map_init(vl, 1024) }
	if vl.heights_n * 10 >= len(vl.heights_map) * 7 {
		vlist_map_grow(vl)
	}
	mask := u32(len(vl.heights_map) - 1)
	slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
	for probe in 0..<len(vl.heights_map) {
		e := &vl.heights_map[(slot + u32(probe)) & mask]
		if !e.set {
			e.key = id
			e.h = h
			e.set = true
			vl.heights_n += 1
			return true
		}
		if e.key == id {
			d := e.h - h
			if d <= 0.01 && d >= -0.01 { return false }
			e.h = h
			return true
		}
	}
	return true
}

vlist_map_init :: proc(vl: ^VList_State, cap_pow2: int) {
	if vl.heights_map != nil { return }
	n := 16
	for n < cap_pow2 { n *= 2 }
	vl.heights_map = make([dynamic]VList_HEntry, n)
	vl.heights_mask = u32(n - 1)
}

vlist_map_grow :: proc(vl: ^VList_State) {
	old := vl.heights_map
	n := len(old) * 2
	nm := make([dynamic]VList_HEntry, n)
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
	// reuse the old table as the scratch (or keep the bigger scratch)
	if len(vl.scratch_map) >= len(old) {
		delete(old)
	} else {
		delete(vl.scratch_map)
		vl.scratch_map = old
	}
	vl.heights_map = nm
	vl.heights_mask = mask
}

// vlist_evict_gone remaps the height cache to the live ids, dropping ids
// gone from the model (ping-pong into scratch_map, zero steady-state alloc).
vlist_evict_gone :: proc(vl: ^VList_State, cnt: i32, id_of: proc(i: i32, user: rawptr) -> u64, user: rawptr) {
	if len(vl.heights_map) == 0 { return }
	if len(vl.scratch_map) != len(vl.heights_map) {
		if len(vl.scratch_map) > 0 { delete(vl.scratch_map) }
		vl.scratch_map = make([dynamic]VList_HEntry, len(vl.heights_map))
	}
	for &e in vl.scratch_map { e = {} }
	mask := u32(len(vl.scratch_map) - 1)
	new_n := 0
	for i in 0..<cnt {
		id := id_of(i, user)
		h, ok := vlist_height_find(vl, id)
		if !ok { continue }
		slot := u32(id * 0x9E3779B97F4A7C15 >> 32) & mask
		for probe in 0..<len(vl.scratch_map) {
			e := &vl.scratch_map[(slot + u32(probe)) & mask]
			if !e.set {
				e.key = id
				e.h = h
				e.set = true
				new_n += 1
				break
			}
			if e.key == id { break }
		}
	}
	tmp := vl.heights_map
	vl.heights_map = vl.scratch_map
	vl.scratch_map = tmp
	vl.heights_mask = u32(len(vl.heights_map) - 1)
	vl.heights_n = new_n
}

// vlist_rescale rescales every cached height when the DPI/zoom changes.
vlist_rescale :: proc(vl: ^VList_State, ratio: f32) {
	for &e in vl.heights_map {
		if e.set { e.h *= ratio }
	}
}

// vlist_begin computes the window and opens the shifted column.
// id_of(i, user) -> stable nonzero row id for model index i.
vlist_begin :: proc(ctx: ^Context, vl: ^VList_State, scroll: ^Scroll_State, viewport_h: Px, count: i32, id_of: proc(i: i32, user: rawptr) -> u64, gen: u64, est_h: Px, user: rawptr) -> (i32, i32) {
	cnt := count
	if cnt < 0 { cnt = 0 }
	if vl.wrapper_key == 0 {
		vl.wrapper_key = key_of(scroll.key, u64(uintptr(vl)))
	}
	// same-frame feedback: apply LAST frame's solved heights before any
	// rebuild/rescale (only when this vlist was declared on the immediately
	// preceding frame — otherwise prev_tree belongs to another view/tab).
	if vl.last_frame > 0 && vl.last_frame + 1 == ctx.frame_no && len(vl.ids) > 0 && vl.first < vl.last {
		pt := prev_tree(ctx)
		declared: i32 = 0
		window_n := vl.last - vl.first
		for i in vl.first..<vl.last {
			if int(i) >= len(vl.ids) { break }
			id := vl.ids[i]
			idx, ok := lookup_prev(ctx, vlist_row_key(vl, id))
			if !ok { idx, ok = lookup_prev(ctx, id) }
			if ok {
				h := f32(pt.sizes[idx].y)
				if h > 0 && vlist_height_set(vl, id, h) {
					vl.feedback_dirty = true
				}
				declared += 1
			}
		}
		if declared != window_n {
			record_error(ctx, .Row_Count)
		}
	}
	// scale change rescales physical-px heights before any rebuild
	scale := ctx.scale
	if vl.scale_stamp == 0 {
		vl.scale_stamp = scale
	} else if vl.scale_stamp != scale {
		ratio := scale / vl.scale_stamp
		vl.scale_stamp = scale
		vlist_rescale(vl, ratio)
		vl.feedback_dirty = true
	}
	// content offset: vlist wrapper top relative to the scroller content top
	// (previous frame's rects + the shift applied last frame)
	if pr, pok := last_rect(ctx, scroll.key); pok {
		if wr, wok := last_rect(ctx, vl.wrapper_key); wok {
			vl.content_offset = Px(f32(wr.y - pr.y) + f32(scroll.last_shift_y))
		}
	}

	model_changed := gen != vl.built_gen || i32(len(vl.ids)) != cnt
	need_rebuild := model_changed || vl.feedback_dirty || len(vl.cum) == 0
	if need_rebuild {
		if model_changed { vlist_evict_gone(vl, cnt, id_of, user) }
		// anchor capture BEFORE rebuild (id at current first-visible)
		cap_anchor(vl, scroll)
		rebuild_cum(vl, cnt, id_of, gen, est_h, user)
		apply_anchor(ctx, vl, scroll, viewport_h)
		vl.feedback_dirty = false
	}
	vl.count = cnt

	// window from predicted view top (scroll + wheel peek - content offset)
	advance: f32 = 0
	if scan := wheel_peek(ctx, scroll.key, 0, Mods_Ctrl | Mods_Alt | Mods_Super); scan.claimed {
		advance = scan.dy
	}
	vis_h := f32(viewport_h)
	max_top := max(vl.total_h - vis_h, 0)
	view_top := clamp(f32(scroll.scroll_y) + advance - f32(vl.content_offset), 0, max_top)
	view_bottom := view_top + vis_h
	EDGE :: i32(2)
	first_vis := lower_bound_cum(vl, view_top)
	last_vis := upper_bound_cum(vl, view_bottom)
	first := max(first_vis - EDGE, 0)
	last := min(last_vis + EDGE, cnt)
	if first > cnt { first = cnt }
	if last < first { last = first }
	vl.first = first
	vl.last = last
	vl.last_frame = ctx.frame_no

	// capture anchor for next rebuild (first visible row id + delta)
	if first_vis >= 0 && first_vis < cnt && int(first_vis) < len(vl.ids) {
		vl.anchor_id = vl.ids[first_vis]
		vl.anchor_delta = (f32(scroll.scroll_y) - f32(vl.content_offset)) - vl.cum[first_vis]
	}

	// open shifted column: pad_top = cum[first]; fill width so rows solve on frame 1
	column(ctx, Options{
		key = vl.wrapper_key,
		pad = {0, Px(vl.cum[first]), 0, 0},
		width = sizing_fill(1), height = sizing_fit(),
	})
	return first, last
}

// vlist_end declares the tail spacer and closes the shifted column.
vlist_end :: proc(ctx: ^Context, vl: ^VList_State, scroll: ^Scroll_State) {
	tail := vl.total_h - vl.cum[vl.last]
	if tail > 0 {
		box(ctx, Options{width = sizing_fixed(1), height = sizing_fixed(Px(tail)), hit = .Ignore})
	}
	end(ctx)
}

// vlist_scope opens the virtualized window and closes it at block exit.
// Use `if first, last, ok := ui.vlist_scope(...); ok { ... }`.
@(deferred_in_out=vlist_scope_end)
vlist_scope :: proc(
	ctx: ^Context,
	vl: ^VList_State,
	scroll: ^Scroll_State,
	viewport_h: Px,
	count: i32,
	id_of: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	est_h: Px,
	user: rawptr,
) -> (first: i32, last: i32, ok: bool) {
	first, last = vlist_begin(ctx, vl, scroll, viewport_h, count, id_of, gen, est_h, user)
	return first, last, true
}

vlist_scope_end :: proc(
	ctx: ^Context,
	vl: ^VList_State,
	scroll: ^Scroll_State,
	viewport_h: Px,
	count: i32,
	id_of: proc(i: i32, user: rawptr) -> u64,
	gen: u64,
	est_h: Px,
	user: rawptr,
	first: i32,
	last: i32,
	ok: bool,
) {
	vlist_end(ctx, vl, scroll)
}

lookup_cur :: proc(ctx: ^Context, k: u64) -> (i32, bool) {
	if k == 0 || len(ctx.keymap) == 0 { return -1, false }
	mask := u64(len(ctx.keymap) - 1)
	slot := (k ~ (k >> 29)) & mask
	ct := cur_tree(ctx)
	for probe in 0..<len(ctx.keymap) {
		e := &ctx.keymap[(slot + u64(probe)) & mask]
		if e.key == k {
			cand := e.cur_idx
			if e.gen_cur == u32(ctx.build_index) && cand >= 0 && int(cand) < len(ct.nodes) && ct.nodes[cand].key == k {
				return cand, true
			}
			return -1, false
		}
		if e.key == 0 { return -1, false }
	}
	return -1, false
}

cap_anchor :: proc(vl: ^VList_State, scroll: ^Scroll_State) {
	if len(vl.ids) == 0 { return }
	pos := f32(scroll.scroll_y) - f32(vl.content_offset)
	fv := lower_bound_cum(vl, pos)
	if fv >= 0 && int(fv) < len(vl.ids) {
		vl.anchor_id = vl.ids[fv]
		vl.anchor_delta = pos - vl.cum[fv]
	}
}

apply_anchor :: proc(ctx: ^Context, vl: ^VList_State, scroll: ^Scroll_State, viewport_h: Px) {
	old_y := scroll.scroll_y
	if vl.anchor_id != 0 {
		for i in 0..<len(vl.ids) {
			if vl.ids[i] == vl.anchor_id {
				scroll.scroll_y = Px(f32(vl.content_offset) + vl.cum[i] + vl.anchor_delta)
				break
			}
		}
	}
	if scroll.scroll_y < 0 { scroll.scroll_y = 0 }
	max_y := Px(vl.total_h) - viewport_h
	if max_y < 0 { max_y = 0 }
	if scroll.scroll_y > max_y { scroll.scroll_y = max_y }
	if scroll.scroll_y != old_y { wake_next_frame(ctx) }
}

rebuild_cum :: proc(vl: ^VList_State, count: i32, id_of: proc(i: i32, user: rawptr) -> u64, gen: u64, est_h: Px, user: rawptr) {
	clear(&vl.ids)
	clear(&vl.cum)
	append(&vl.cum, 0)
	total: f32 = 0
	for i in 0..<count {
		id := id_of(i, user)
		append(&vl.ids, id)
		h := vlist_height_get(vl, id, f32(est_h))
		total += h
		append(&vl.cum, total)
	}
	vl.total_h = total
	vl.built_gen = gen
}

lower_bound_cum :: proc(vl: ^VList_State, y: f32) -> i32 {
	// first index i with cum[i+1] > y (row containing y)
	lo: i32 = 0
	hi := i32(len(vl.cum) - 1)
	for lo < hi {
		mid := (lo + hi) / 2
		if vl.cum[mid+1] <= y { lo = mid + 1 } else { hi = mid }
	}
	return lo
}

upper_bound_cum :: proc(vl: ^VList_State, y: f32) -> i32 {
	// first index i with cum[i] >= y, clamped to count
	lo: i32 = 0
	hi := i32(len(vl.cum) - 1)
	for lo < hi {
		mid := (lo + hi) / 2
		if vl.cum[mid] < y { lo = mid + 1 } else { hi = mid }
	}
	return lo
}

// vlist_reveal scrolls row `index` to the viewport top (cum math —
// works for never-declared rows, same-frame; plan §2.8).
vlist_reveal :: proc(vl: ^VList_State, scroll: ^Scroll_State, index: i32) {
	if index < 0 || int(index) >= int(vl.count) || int(index) >= len(vl.cum) { return }
	scroll.scroll_y = Px(f32(vl.content_offset) + vl.cum[index])
}

// vlist_free releases app-side state storage (shutdown).
vlist_free :: proc(vl: ^VList_State) {
	delete(vl.heights_map)
	delete(vl.scratch_map)
	delete(vl.ids)
	delete(vl.cum)
}

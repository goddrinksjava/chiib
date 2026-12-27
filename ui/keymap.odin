package ui

// Generation-stamped open-addressing key map (plan §3).
// One probe resolves key -> (cur_idx, prev_idx) for last-frame queries.
// Duplicate keys anywhere in the frame zero-key the second declaration
// (counted, debug-asserted) — global uniqueness, never silent aliasing.
// Eviction is reuse-on-probe: entries dead >= 2 generations may be
// overwritten by a colliding insert; capacity >= 2x live keys.

keymap_init :: proc(ctx: ^Context, initial_cap_pow2 := 16) {
	ctx.keymap_cap_pow2 = initial_cap_pow2
	ctx.keymap = make([]Key_Entry, 1 << uint(initial_cap_pow2))
}

keymap_advance :: proc(ctx: ^Context) {
	ctx.keymap_cap_pow2 = ctx.keymap_cap_pow2 // growth handled on insert
}

// Returns (entry_index, existed_current_generation).
keymap_lookup :: proc(ctx: ^Context, k: u64) -> (int, bool, bool) {
	if len(ctx.keymap) == 0 || k == 0 { return -1, false, false }
	mask := u64(len(ctx.keymap) - 1)
	slot := (k ~ (k >> 29)) & mask
	for probe in 0..<len(ctx.keymap) {
		e := &ctx.keymap[(slot + u64(probe)) & mask]
		if e.key == k {
			return int((slot + u64(probe)) & mask), e.gen_cur == u32(ctx.build_index), true
		}
		if e.key == 0 { return -1, false, false }
	}
	return -1, false, false
}

// Inserts/updates cur_idx for k. Returns false if k is a duplicate this
// generation (caller zero-keys the declaration).
keymap_insert :: proc(ctx: ^Context, k: u64, cur_idx: i32) -> bool {
	if k == 0 { return true }
	if len(ctx.keymap) == 0 { keymap_init(ctx) }
	// O(1) growth check via maintained counter (the old full-table scan
	// per insert was O(n*cap) — measured quadratic in the perf gate)
	if ctx.keymap_used + 1 >= u64(len(ctx.keymap)) * 7 / 10 { keymap_grow(ctx) }
	mask := u64(len(ctx.keymap) - 1)
	slot := (k ~ (k >> 29)) & mask
	first_reusable := -1
	for probe in 0..<len(ctx.keymap) {
		s := (slot + u64(probe)) & mask
		e := &ctx.keymap[s]
		if e.key == k {
			if e.gen_cur == u32(ctx.build_index) { return false } // duplicate
			if u32(ctx.build_index) - e.gen_cur == 1 {
				e.prev_idx = e.cur_idx
				e.gen_prev = e.gen_cur
			} else {
				e.prev_idx = -1
				e.gen_prev = 0
			}
			e.cur_idx = cur_idx
			e.gen_cur = u32(ctx.build_index)
			return true
		}
		if e.key == 0 {
			// k is not present anywhere in the probe chain: insert at the
			// first dead slot seen, else here.
			if first_reusable >= 0 {
				r := &ctx.keymap[first_reusable]
				r.key = k
				r.prev_idx = -1
				r.gen_prev = 0
				r.cur_idx = cur_idx
				r.gen_cur = u32(ctx.build_index)
			} else {
				e.key = k
				e.prev_idx = -1
				e.gen_prev = 0
				e.cur_idx = cur_idx
				e.gen_cur = u32(ctx.build_index)
				ctx.keymap_used += 1
			}
			return true
		}
		if u32(ctx.build_index) - e.gen_cur >= 2 && first_reusable < 0 {
			first_reusable = int(s)
		}
	}
	if first_reusable >= 0 {
		r := &ctx.keymap[first_reusable]
		r.key = k
		r.prev_idx = -1
		r.gen_prev = 0
		r.cur_idx = cur_idx
		r.gen_cur = u32(ctx.build_index)
		return true
	}
	return false
}

keymap_grow :: proc(ctx: ^Context) {
	old := ctx.keymap
	bigger := make([]Key_Entry, len(old) * 2)
	ctx.keymap = bigger
	ctx.keymap_cap_pow2 += 1
	mask := u64(len(bigger) - 1)
	used: u64 = 0
	for e in old {
		if e.key == 0 { continue }
		if u32(ctx.build_index) - e.gen_cur >= 2 { continue }
		slot := (e.key ~ (e.key >> 29)) & mask
		for probe in 0..<len(bigger) {
			s := (slot + u64(probe)) & mask
			if bigger[s].key == 0 {
				bigger[s] = e
				used += 1
				break
			}
		}
	}
	ctx.keymap_used = used
	delete(old)
}

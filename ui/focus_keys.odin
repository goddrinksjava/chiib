package ui

// Focus arbitration, keyboard/chord/text/wheel/back input, tab navigation,
// IME preedit/caret ownership, and primary selection.

// --- focus arbitration ---

// set_focus writes the pending focus (last-writer-wins during build).
// The new focus takes effect on the next build (focus_id_prev); the change
// asks for a wake so the next frame shows it even without new input.
// Stamped: any write during build suppresses press-to-focus at end_frame.
set_focus :: proc(ctx: ^Context, k: u64) {
	if layout_mutation_blocked(ctx) { return }
	vis := k != 0 && !ctx.press_this_frame
	if ctx.focus_id != k || ctx.focus_visible != vis {
		ctx.focus_id = k
		ctx.focus_visible = vis
		wake_next_frame(ctx)
	}
	ctx.focus_written = true
	ctx.focus_write_decl = ctx.decl_counter
}

// focus_visible reports whether `key` holds the arbitrated focus AND should
// render a visible focus indicator (true after keyboard/semantic navigation,
// false after a pointer click — CSS `:focus-visible` semantics).
focus_visible :: proc(ctx: ^Context, key: u64) -> bool {
	return key != 0 && ctx.focus_id_prev == key && ctx.focus_visible_prev
}

// clear_focus_if drops the pending focus when `self` holds it and no widget
// claimed focus this build (last-writer-wins). Does not stamp focus_written:
// a press on a focusable box later in the build still wins press-to-focus.
clear_focus_if :: proc(ctx: ^Context, self: u64) {
	if layout_mutation_blocked(ctx) { return }
	if !ctx.focus_written && ctx.focus_id == self {
		ctx.focus_id = 0
		ctx.focus_visible = false
		wake_next_frame(ctx)
	}
}

focus_remember :: proc(ctx: ^Context) -> u64 {
	return ctx.focus_id
}

// focus_restore: conditional, opt-in (no stack, no auto-return). Writes
// `saved` back only if still declared-focusable this frame (so far) AND
// current focus is still the key the remembering widget owns.
focus_restore :: proc(ctx: ^Context, owner: u64, saved: u64) -> bool {
	if saved == 0 || ctx.focus_id != owner { return false }
	if !declared_focusable(ctx, saved) { return false }
	set_focus(ctx, saved)
	return true
}

// focus_in_subtree reports whether the pending focus is on a node
// inside the current tree's subtree rooted at `key`.
focus_in_subtree :: proc(ctx: ^Context, key: u64) -> bool {
	if key == 0 || ctx.focus_id == 0 { return false }
	t := cur_tree(ctx)
	root, ok := lookup_cur(ctx, key)
	if !ok { return false }
	end := t.ends[root]
	if end < 0 { end = root + 1 }
	if fidx, fok := lookup_cur(ctx, ctx.focus_id); fok {
		return fidx >= root && fidx < end
	}
	return false
}

// focus_restore_subtree restores `saved` when focus is empty or inside
// the widget's subtree (modal/palette close), provided `saved` is still
// declared, focusable, and not disabled. Temporary Inert_Keyboard is
// tolerated because the closing frame typically still wraps the
// background in push_inert(ctx, st.open).
focus_restore_subtree :: proc(ctx: ^Context, owner: u64, saved: u64) -> bool {
	if saved == 0 { return false }
	if ctx.focus_id != 0 && !focus_in_subtree(ctx, owner) { return false }
	t := cur_tree(ctx)
	idx, ok := lookup_cur(ctx, saved)
	if !ok || !node_flag(&t.nodes[idx], .Focusable) || node_flag(&t.nodes[idx], .Disabled) {
		return false
	}
	set_focus(ctx, saved)
	return true
}

declared_focusable :: proc(ctx: ^Context, k: u64) -> bool {
	t := cur_tree(ctx)
	idx, ok := lookup_cur(ctx, k)
	if !ok { return false }
	n := &t.nodes[idx]
	return node_flag(n, .Focusable) && !node_flag(n, .Disabled) && !node_flag(n, .Inert_Keyboard)
}

// focus_next: explicit programmatic delta over previous buffer focusables.
focus_next :: proc(ctx: ^Context, delta: i32) {
	nxt := tab_target(ctx, delta)
	if nxt != 0 { set_focus(ctx, nxt) }
}

tab_target :: proc(ctx: ^Context, delta: i32) -> u64 {
	pt := prev_tree(ctx)
	Tab_Cand :: struct {
		key:       u64,
		tab_index: i32,
	}
	cands := make([dynamic]Tab_Cand, 0, 16, frame_allocator(ctx))
	ti_cursor := 0
	ti_len := len(pt.tab_indices)
	any_custom := false
	for i in 0..<len(pt.nodes) {
		for ti_cursor < ti_len && pt.tab_indices[ti_cursor].node < i32(i) {
			ti_cursor += 1
		}
		ti: i32 = 0
		if ti_cursor < ti_len && pt.tab_indices[ti_cursor].node == i32(i) {
			ti = pt.tab_indices[ti_cursor].tab_index
		}
		n := &pt.nodes[i]
		if n.key == 0 || !node_flag(n, .Focusable) || node_flag(n, .No_Tab) || node_flag(n, .Disabled) || node_flag(n, .Inert_Keyboard) || node_flag(n, .Hidden) { continue }
		if ti != 0 { any_custom = true }
		append(&cands, Tab_Cand{key = n.key, tab_index = ti})
	}
	if len(cands) == 0 { return 0 }
	if any_custom {
		// Stable insertion sort by tab_index (preserves declaration order on ties).
		for i in 1..<len(cands) {
			v := cands[i]
			j := i - 1
			for j >= 0 && cands[j].tab_index > v.tab_index {
				cands[j + 1] = cands[j]
				j -= 1
			}
			cands[j + 1] = v
		}
	}
	cur := -1
	for i in 0..<len(cands) {
		if cands[i].key == ctx.focus_id { cur = i }
	}
	if cur < 0 {
		if delta < 0 { return cands[len(cands)-1].key }
		return cands[0].key
	}
	nxt := cur + int(delta)
	nxt = ((nxt % len(cands)) + len(cands)) % len(cands)
	return cands[nxt].key
}

// focus_is_text: typing predicate for document-level chord handlers.
// True when the arbitrated focus node carries the Text_Holder flag and
// is not keyboard-inert.
focus_is_text :: proc(ctx: ^Context, k: u64) -> bool {
	if k == 0 { return false }
	pt := prev_tree(ctx)
	idx, ok := lookup_prev(ctx, k)
	if !ok { return false }
	n := &pt.nodes[idx]
	return node_flag(n, .Text_Holder) && !node_flag(n, .Inert_Keyboard) && !node_flag(n, .Hidden)
}

// --- key tiers ---

mods_match :: proc(required, held: u32, exact: bool) -> bool {
	if exact { return required == held }
	return (required & held) == required
}

// chord_letter reads a letter from a text payload: ASCII letters lowercased,
// or C0 control bytes (\x01..\x1a) mapped back to a..z.
chord_letter :: proc(text: string) -> rune {
	if len(text) == 0 { return 0 }
	r, _ := utf8_decode_rune(text)
	if r >= 'a' && r <= 'z' { return r }
	if r >= 'A' && r <= 'Z' { return r + ('a' - 'A') }
	if r >= 0x01 && r <= 0x1a { return 'a' + (r - 1) }
	return 0
}

// key_letter returns the letter a key event stands for: its base rune when
// present (the user's layout), else the chord_letter of its text.
key_letter :: proc(base: rune, text: string) -> rune {
	if base != 0 { return base }
	return chord_letter(text)
}

// is_command_chord reports whether Alt/Super did not change what the key
// produces (text is its own base character): a shortcut, not typing.
is_command_chord :: proc(mods: u32, base: rune, text: string) -> bool {
	if mods & (Mods_Alt | Mods_Super) == 0 { return false }
	if base == 0 || len(text) == 0 { return false }
	r, size := utf8_decode_rune(text)
	if size != len(text) { return false }
	lower := base
	if lower >= 'A' && lower <= 'Z' { lower += 'a' - 'A' }
	tl := r
	if tl >= 'A' && tl <= 'Z' { tl += 'a' - 'A' }
	return lower == tl
}

// utf8_decode_rune decodes the first UTF-8 rune of `s` and its byte size.
@(private = "file")
utf8_decode_rune :: proc(s: string) -> (rune, int) {
	if len(s) == 0 { return 0, 0 }
	b0 := s[0]
	if b0 < 0x80 { return rune(b0), 1 }
	if b0 & 0xE0 == 0xC0 && len(s) >= 2 {
		return rune(b0 & 0x1F) << 6 | rune(s[1] & 0x3F), 2
	}
	if b0 & 0xF0 == 0xE0 && len(s) >= 3 {
		return rune(b0 & 0x0F) << 12 | rune(s[1] & 0x3F) << 6 | rune(s[2] & 0x3F), 3
	}
	if b0 & 0xF8 == 0xF0 && len(s) >= 4 {
		return rune(b0 & 0x07) << 18 | rune(s[1] & 0x3F) << 12 | rune(s[2] & 0x3F) << 6 | rune(s[3] & 0x3F), 4
	}
	return rune(b0), 1
}

find_key_event :: proc(ctx: ^Context, code: Key_Code, base: rune, mods: u32, exact: bool, skip_repeats: bool) -> int {
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind != .Key || ev.consumed { continue }
		if skip_repeats && ev.repeat { continue }
		if code != .Unknown && ev.code != code { continue }
		if base != 0 {
			eb := ev.base
			if eb == 0 { eb = key_letter(0, ev.text) }
			if eb != base { continue }
		}
		if !mods_match(mods, ev.mods, exact) { continue }
		return i
	}
	return -1
}

// consume_event marks `ev` consumed and applies the exhaustive wake rule:
// discrete user actions (Key, Text, Wheel) schedule one settle frame;
// continuous/lifecycle kinds do not. Adding a new Event_Kind fails to
// compile until its wake bucket is chosen here.
consume_event :: proc(ctx: ^Context, ev: ^Event) {
	ev.consumed = true
	switch ev.kind {
	case .Key, .Text, .Wheel, .Ime_Delete_Surrounding,
	     .Pointer_Cancel, .Back_Commit, .Back_Cancel, .Ime_Action:
		wake_next_frame(ctx)
	case .Press, .Release, .Move, .Relative_Move, .Focus_Gained, .Focus_Lost, .Key_Up,
	     .Ime_Preedit, .Pointer_Left, .Back_Progress:
	}
}

// back_progress peeks the latest predictive-back progress (0..1) and whether
// the gesture is active without consuming it (Bucket B: continuous progress
// never auto-wakes). State persists across frames until Back_Commit/Back_Cancel.
back_progress :: proc(ctx: ^Context) -> (progress: f32, active: bool) {
	if ctx == nil { return 0, false }
	return ctx.back_progress, ctx.back_active
}

// back_take consumes a pending predictive-back commit (Bucket A: wakes one
// settle frame) and reports whether a commit was taken.
back_take :: proc(ctx: ^Context) -> bool {
	if ctx == nil || inert_has(ctx, .Keyboard) { return false }
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind == .Back_Commit && !ev.consumed {
			consume_event(ctx, ev)
			ctx.back_active = false
			ctx.back_progress = 0
			return true
		}
	}
	return false
}

// back_cancelled consumes a pending predictive-back cancel (Bucket A:
// wakes one settle frame) and reports whether a cancel was taken.
back_cancelled :: proc(ctx: ^Context) -> bool {
	if ctx == nil || inert_has(ctx, .Keyboard) { return false }
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind == .Back_Cancel && !ev.consumed {
			consume_event(ctx, ev)
			ctx.back_active = false
			ctx.back_progress = 0
			return true
		}
	}
	return false
}

// ime_action_take consumes an IME action button edge for focused key `k`
// (focus-gated on previous-frame focus; Bucket A: wakes one settle frame).
ime_action_take :: proc(ctx: ^Context, k: u64) -> Ime_Action {
	if ctx == nil || inert_has(ctx, .Keyboard) { return .None }
	if k == 0 || ctx.focus_id_prev != k { return .None }
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind == .Ime_Action && !ev.consumed {
			action := ev.ime_action
			consume_event(ctx, ev)
			return action
		}
	}
	return .None
}

// key_press: focus-gated (effective focus_id_prev == key), mod-subset match,
// repeat-draining (one event per call; loop for held keys). Schedules
// wake_next_frame when consuming an event.
key_press :: proc(ctx: ^Context, k: u64, code: Key_Code, base: rune = 0, mods: u32 = 0) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	if k == 0 || ctx.focus_id_prev != k { return false }
	i := find_key_event(ctx, code, base, mods, false, false)
	if i < 0 { return false }
	consume_event(ctx, &ctx.events[i])
	return true
}

// key_press_exact is key_press with an exact modifier match (Ctrl+A/C/X/V
// must not swallow Ctrl+Shift+* app chords). Schedules wake_next_frame
// when consuming an event.
key_press_exact :: proc(ctx: ^Context, k: u64, code: Key_Code, base: rune = 0, mods: u32 = 0) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	if k == 0 || ctx.focus_id_prev != k { return false }
	i := find_key_event(ctx, code, base, mods, true, false)
	if i < 0 { return false }
	consume_event(ctx, &ctx.events[i])
	return true
}

// key_take: ungated, taken-skipping (first caller wins, by design for
// the documented key priority order: popup Escape before document consumers).
// Schedules wake_next_frame when consuming an event.
key_take :: proc(ctx: ^Context, code: Key_Code, base: rune, mods: u32) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	i := find_key_event(ctx, code, base, mods, false, false)
	if i < 0 { return false }
	consume_event(ctx, &ctx.events[i])
	return true
}

// key_take_exact is key_take with an exact modifier match. Schedules
// wake_next_frame when consuming an event.
key_take_exact :: proc(ctx: ^Context, code: Key_Code, base: rune, mods: u32) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	i := find_key_event(ctx, code, base, mods, true, false)
	if i < 0 { return false }
	consume_event(ctx, &ctx.events[i])
	return true
}

// key_peek: non-consuming snapshot (selection-clear peeks Escape only
// when no layer is active). Never schedules a wake.
key_peek :: proc(ctx: ^Context, code: Key_Code, base: rune, mods: u32) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	return find_key_event(ctx, code, base, mods, false, false) >= 0
}

// chord: document-level key handler. Excludes repeats; exact-mod match when spec
// asks; plain keys (no Ctrl/Alt/Super) are leftover-only (fire only
// when nothing held focus last frame). Schedules wake_next_frame when
// consuming an event.
chord :: proc(ctx: ^Context, spec: Chord_Spec) -> bool {
	if inert_has(ctx, .Keyboard) { return false }
	non_typing_named := (spec.code >= .F1 && spec.code <= .F24) || spec.code == .Insert || spec.code == .Menu
	plain := spec.mods & (Mods_Ctrl | Mods_Alt | Mods_Super) == 0 && !non_typing_named
	if plain && ctx.focus_active_last { return false }
	i := find_key_event(ctx, spec.code, spec.base, spec.mods, spec.exact_mods, true)
	if i < 0 { return false }
	consume_event(ctx, &ctx.events[i])
	return true
}

// text_take consumes the next typed-text event. key==0 = ungated
// (type-to-jump); key!=0 gates on effective focus (focus_id_prev).
// Schedules wake_next_frame when consuming an event.
text_take :: proc(ctx: ^Context, k: u64) -> (string, bool) {
	if inert_has(ctx, .Keyboard) { return "", false }
	if k != 0 && ctx.focus_id_prev != k { return "", false }
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind == .Text && !ev.consumed {
			consume_event(ctx, ev)
			return ev.text, true
		}
	}
	return "", false
}

// Wheel_Dir is the per-direction receive opt-in (Decl header bits 8-11).
Wheel_Dir :: enum u8 { Up, Down, Left, Right }
Wheel_Scan :: struct {
	dx, dy:   f32, // lines (x right, y down); consumed amount
	remaining: Vec2, // unconsumed remainder (0 in v1 full-claim model)
	claimed: bool,
	pixels:  bool, // dx/dy are physical pixels (wheel_pixels events)
}

// wheel_find returns the index of the first unconsumed Wheel event
// matching mods ((ev.mods & mask) == set), or -1. Direction recv is
// checked by the caller against the RECEIVER's declaration — claim
// resolution is build-time (scroll_end order), geometry pre-filtered
// by hovered(key) at the call site. Ctrl-wheel zoom exclusion is the
// scroll widget's mods policy, not core's.
wheel_find :: proc(ctx: ^Context, mods_set, mods_mask: u32) -> int {
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind != .Wheel || ev.consumed { continue }
		if (ev.mods & mods_mask) != mods_set { continue }
		return i
	}
	return -1
}

// wheel_take claims the first matching unconsumed wheel event for
// `key` (which must be hovered). Full-claim model: the receiver takes
// the whole event or declines by not calling (chaining = outer
// receivers call later in declaration order). Schedules wake_next_frame
// when claiming an event. Returns the scan.
wheel_take :: proc(ctx: ^Context, key: u64, mods_set, mods_mask: u32) -> Wheel_Scan {
	out: Wheel_Scan
	if inert_has(ctx, .Wheel) { return out }
	if key == 0 || !hovered(ctx, key) { return out }
	i := wheel_find(ctx, mods_set, mods_mask)
	if i < 0 { return out }
	consume_event(ctx, &ctx.events[i])
	out.dx = f32(ctx.events[i].delta.x)
	out.dy = f32(ctx.events[i].delta.y)
	out.claimed = true
	out.pixels = ctx.events[i].wheel_pixels
	return out
}

// wheel_peek is the non-consuming twin for scroller window prediction:
// sums every pending matching wheel event, gated on the scroller key's
// hover (wheel_hovered), with lines converted to physical pixels and
// Shift rotated to horizontal. `claimed` means at least one event matched.
wheel_peek :: proc(ctx: ^Context, key: u64, mods_set, mods_mask: u32) -> Wheel_Scan {
	out: Wheel_Scan
	if inert_has(ctx, .Wheel) { return out }
	if key != 0 && !wheel_hovered(ctx, key) { return out }
	lpx := wheel_line_px(ctx)
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind != .Wheel || ev.consumed { continue }
		if (ev.mods & mods_mask) != mods_set { continue }
		unit: f32 = ev.wheel_pixels ? 1.0 : lpx
		x := f32(ev.delta.x) * unit
		y := f32(ev.delta.y) * unit
		if ev.mods & Mods_Shift != 0 {
			out.dx += x + y
		} else {
			out.dx += x
			out.dy += y
		}
		out.claimed = true
	}
	if out.claimed { out.pixels = true }
	return out
}

focus_wants_arrows :: proc(ctx: ^Context, k: u64) -> bool {
	if k == 0 { return false }
	pt := prev_tree(ctx)
	idx, ok := lookup_prev(ctx, k)
	if !ok { return false }
	n := &pt.nodes[idx]
	if node_flag(n, .Inert_Keyboard) || node_flag(n, .Hidden) { return false }
	if node_flag(n, .Text_Holder) { return true }
	for d in pt.sem_decls {
		if d.node == idx {
			#partial switch d.role {
			case .Slider, .Radio, .Tab, .Table, .Tree, .List, .List_Item, .Menu, .Menu_Item:
				return true
			}
			return false
		}
	}
	return false
}

has_active_dialog :: proc(ctx: ^Context) -> bool {
	pt := prev_tree(ctx)
	for d in pt.sem_decls {
		if d.role != .Dialog && d.role != .Menu { continue }
		if d.node < 0 || int(d.node) >= len(pt.nodes) { continue }
		n := &pt.nodes[d.node]
		if node_flag(n, .Inert_Keyboard) || node_flag(n, .Hidden) { continue }
		return true
	}
	return false
}

// consume_tab_navigation runs in begin_frame against the PREVIOUS
// buffer: framework-consumed Tab/Backtab, and arrows when the previous
// focus is not a text holder, a semantic widget that owns arrow keys
// (slider, radio, tab, table, tree, list, menu), or an active dialog/menu
// overlay (which owns arrow keys at the popup tier).
consume_tab_navigation :: proc(ctx: ^Context) {
	dialog_open := has_active_dialog(ctx)
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind != .Key || ev.consumed || ev.repeat { continue }
		code := ev.code
		delta: i32 = 0
		is_tab := false
		if code == .Tab && ev.mods & Mods_Shift != 0 { code = .Backtab }
		if ev.mods & ~u32(Mods_Shift) != 0 { continue }
		#partial switch code {
		case .Tab: delta = 1; is_tab = true
		case .Backtab: delta = -1; is_tab = true
		case .Down, .Right:
			if ev.mods != 0 { continue }
			delta = 1
		case .Up, .Left:
			if ev.mods != 0 { continue }
			delta = -1
		case: continue
		}
		text_focus := ctx.focus_id_prev != 0 && focus_is_text(ctx, ctx.focus_id_prev)
		if !is_tab {
			// arrows: navigate only when previous focus does not own arrow keys
			// and no modal dialog/menu overlay is active.
			if dialog_open || text_focus || (ctx.focus_id_prev != 0 && focus_wants_arrows(ctx, ctx.focus_id_prev)) { continue }
		} else if code == .Tab && text_focus {
			// Tab belongs to the text holder (editor Insert mode inserts
			// it; Navigate mode calls focus_next itself). Backtab always
			// navigates out — Shift+Tab escaping an insert-mode editor
			// is the intended editor behavior.
			continue
		}
		ev.consumed = true
		nxt := tab_target(ctx, delta)
		if nxt != 0 {
			ctx.focus_id = nxt
			ctx.focus_visible = true
			ctx.focus_written = true
		}
	}
}


// --- frame-boundary arbitration (called from end_frame) ---

arbitrate_focus :: proc(ctx: ^Context) {
	t := cur_tree(ctx)
	// focusable+enabled declared set this frame (O(1) keymap lookup)
	declared :: proc(ctx: ^Context, t: ^Frame_Tree, k: u64) -> (ok: bool, inert_ptr: bool, inert_kbd: bool) {
		if idx, found := lookup_cur(ctx, k); found {
			n := &t.nodes[idx]
			if node_flag(n, .Focusable) && !node_flag(n, .Disabled) {
				return true, node_flag(n, .Inert_Pointer), node_flag(n, .Inert_Keyboard)
			}
		}
		return false, false, false
	}
	// 1. janitor: vanished or disabled focus -> 0 (temporarily inert
	// nodes preserve focus_id so closing an overlay restores focus)
	if ctx.focus_id != 0 {
		if ok, _, _ := declared(ctx, t, ctx.focus_id); !ok {
			ctx.focus_id = 0
			ctx.focus_visible = false
		}
	} else {
		ctx.focus_visible = false
	}
	// 2. press-to-focus (unless a widget wrote focus during build or the
	// claimant is pointer-inert). Pointer presses suppress :focus-visible.
	if !ctx.focus_written && ctx.press_this_frame {
		ctx.focus_visible = false
		if ctx.claimant_key != 0 {
			if ok, inert_ptr, _ := declared(ctx, t, ctx.claimant_key); ok && !inert_ptr {
				ctx.focus_id = ctx.claimant_key
			}
		}
	}
	// 3. unconsumed Escape clears non-text keyboard focus (:focus-visible dismissal).
	if !ctx.focus_written && ctx.focus_id != 0 && ctx.focus_visible && !focus_is_text(ctx, ctx.focus_id) {
		for ev in ctx.events {
			if ev.kind == .Key && ev.code == .Escape && !ev.consumed && ev.frame_seen == u32(ctx.frame_no) {
				ctx.focus_id = 0
				ctx.focus_visible = false
				break
			}
		}
	}
	if ctx.focus_id != ctx.focus_id_prev || ctx.focus_visible != ctx.focus_visible_prev {
		wake_next_frame(ctx)
	}
	ctx.focus_id_prev = ctx.focus_id
	ctx.focus_visible_prev = ctx.focus_visible
	focus_active := false
	if ctx.focus_id != 0 {
		if ok, _, inert_kbd := declared(ctx, t, ctx.focus_id); ok && !inert_kbd {
			focus_active = true
		}
	}
	ctx.focus_active_last = focus_active
}

// --- IME (tiers: press-seq claim > restore claim > none) ---

// ime_claim_press stamps a press gesture's claim (event seq); higher seq wins.
ime_claim_press :: proc(ctx: ^Context, k: u64, seq: u32) {
	if k == 0 { return }
	if seq == 0 { ime_claim(ctx, k); return }
	if ctx.ime_press_claim_key == 0 || seq > ctx.ime_press_claim_seq {
		ctx.ime_press_claim_key = k
		ctx.ime_press_claim_seq = seq
	}
}

// ime_claim stamps the focused widget's restore claim (seq 0): the current
// owner beats other restorers, otherwise the first claim in build order wins.
ime_claim :: proc(ctx: ^Context, k: u64) {
	if k == 0 { return }
	if ctx.ime_restore_claim_key == 0 {
		ctx.ime_restore_claim_key = k
	} else if k == ctx.ime_key && ctx.ime_restore_claim_key != ctx.ime_key {
		ctx.ime_restore_claim_key = k
	}
}

// ime_set_caret buffers a caret rectangle during build; end_frame commits it
// after resolve_ime when the key owns the seat.
ime_set_caret :: proc(ctx: ^Context, k: u64, r: Rect) {
	if k == 0 { return }
	ctx.ime_caret_req_key = k
	ctx.ime_caret_req = r
}

ime_owned_by :: proc(ctx: ^Context, k: u64) -> bool {
	return ctx.ime_key == k && k != 0
}

ime_preedit :: proc(ctx: ^Context) -> (string, i32, i32, bool) {
	if len(ctx.ime_preedit_text) == 0 { return "", 0, 0, false }
	return string(ctx.ime_preedit_text[:]), ctx.ime_preedit_begin, ctx.ime_preedit_end, true
}

// apply_ime_preedit_events folds queued Ime_Preedit events (latest
// wins; empty text clears) into Context preedit state at begin_frame.
apply_ime_preedit_events :: proc(ctx: ^Context) {
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.kind != .Ime_Preedit || ev.consumed { continue }
		consume_event(ctx, ev)
		clear(&ctx.ime_preedit_text)
		if ev.text != "" {
			for j in 0..<len(ev.text) { append(&ctx.ime_preedit_text, ev.text[j]) }
			ctx.ime_preedit_begin = ev.ime_cursor
			ctx.ime_preedit_end = ev.ime_cursor_end
		} else {
			ctx.ime_preedit_begin = 0
			ctx.ime_preedit_end = 0
		}
	}
}

// ime_unfocus marks a same-frame unfocus (blocks a restore claim) and clears
// the composition.
ime_unfocus :: proc(ctx: ^Context) {
	ctx.ime_unfocus_frame = ctx.build_index
	clear(&ctx.ime_preedit_text)
	ctx.ime_preedit_begin = 0
	ctx.ime_preedit_end = 0
}

resolve_ime :: proc(ctx: ^Context) {
	new_key: u64 = 0
	if ctx.ime_press_claim_key != 0 {
		new_key = ctx.ime_press_claim_key
	} else if ctx.ime_restore_claim_key != 0 && ctx.ime_unfocus_frame != ctx.build_index {
		new_key = ctx.ime_restore_claim_key
	}
	if new_key != ctx.ime_key {
		// owner change: composition/preedit and caret readback clear;
		// the blink restarts on the new owner
		clear(&ctx.ime_preedit_text)
		ctx.ime_preedit_begin = 0
		ctx.ime_preedit_end = 0
		ctx.caret_blink_stamp = ctx.now_ms
		ctx.ime_caret = {}
	}
	ctx.ime_key = new_key
}

// --- caret blink + primary selection ---

// caret_blink_restart restarts the caret blink phase at the frame's
// now_ms. Text widgets call it after any caret move or edit.
caret_blink_restart :: proc(ctx: ^Context) {
	ctx.caret_blink_stamp = ctx.now_ms
}

// caret_blink_on reports the blink phase: on for the first 530 ms of
// each 1060 ms cycle after the last restart. Schedules a wake at the next
// toggle so the caret blinks while idle.
caret_blink_on :: proc(ctx: ^Context) -> bool {
	d := ctx.now_ms - ctx.caret_blink_stamp
	if d < 0 { d = 0 }
	cell := d / 530
	next := ctx.caret_blink_stamp + (cell + 1) * 530
	wake(ctx, next)
	return cell % 2 == 0
}

// primary_set/get: process-local primary selection. A finished area drag
// publishes here; middle-press in the editor requests a paste
// (primary_paste_req).
primary_set :: proc(ctx: ^Context, text: string) {
	clear(&ctx.primary)
	for i in 0..<len(text) { append(&ctx.primary, text[i]) }
}

primary_get :: proc(ctx: ^Context) -> (string, bool) {
	if len(ctx.primary) == 0 { return "", false }
	return string(ctx.primary[:]), true
}


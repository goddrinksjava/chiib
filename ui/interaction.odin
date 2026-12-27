package ui

import "core:math"
import rr "chiib:render"

// Input arbitration (plan §2.6, normative). Discrete events are queued
// by the shell and preserved until consumed — a stalled render never
// drops a press/release/key/text (correctness invariant). Pointer
// movement is the one coalescible kind: latest position per pointer
// replaces the queued move in place.
//
// Pointer claimant resolution is central and pre-build: at begin_frame,
// each newly queued press resolves against previous-buffer geometry to
// the topmost (z, depth, preorder) clickable/.stop box. Widgets never
// race queries to win input; signal() is a pure snapshot, claim() is
// the explicit take, drag ownership IS claimant ownership.

Mods_Shift :: u32(1)
Mods_Ctrl :: u32(2)
Mods_Alt :: u32(4)
Mods_Super :: u32(8)

Key_Code :: enum u32 {
	Unknown,
	Tab,
	Backtab,
	Escape,
	Enter,
	Space,
	Backspace,
	Delete,
	Home,
	End,
	Page_Up,
	Page_Down,
	Left,
	Right,
	Up,
	Down,
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	F13, F14, F15, F16, F17, F18, F19, F20, F21, F22, F23, F24,
	Insert, Menu,
	Print_Screen, Pause, Scroll_Lock, Num_Lock, Caps_Lock,
}

Pointer_Kind :: enum u8 { Mouse, Touch, Pen }

Ime_Action :: enum u8 { None, Done, Go, Search, Send, Next }

Pointer_Sample :: struct {
	pos:      Vec2,
	pressure: f32,
	tilt_x:   f32,
	tilt_y:   f32,
	time_ns:  i64,
}

Event_Kind :: enum u8 {
	Press, Release, Move, Relative_Move, Key, Text, Wheel,
	Focus_Gained, Focus_Lost, Key_Up,
	Ime_Preedit, Ime_Delete_Surrounding, Pointer_Left,
	Pointer_Cancel, Back_Progress, Back_Commit, Back_Cancel, Ime_Action,
}

Button :: enum u8 { Left, Right, Middle, Back, Forward }

Event :: struct {
	kind:    Event_Kind,
	seq:     u32, // stamped at queue time (push_event)
	pos:     Vec2,
	button:  Button,
	code:    Key_Code,
	base:    rune, // platform base char for letter identity
	mods:    u32,
	repeat:  bool,
	text: string, // borrowed; shell owns until frame end
	ime_cursor: i32, // Ime_Preedit: begin byte offset within text (<0 = hidden)
	ime_cursor_end: i32, // Ime_Preedit: end byte offset (target clause)
	before_bytes: u32, // Ime_Delete_Surrounding: UTF-8 bytes before caret
	after_bytes: u32, // Ime_Delete_Surrounding: UTF-8 bytes after caret
	delta:   Vec2, // Wheel: scroll amounts in LINES (x right, y down)
	frame_seen: u32, // frame_no when first offered to widgets (event expiry)
	wheel_pixels: bool, // Wheel: delta is raw pixels instead of lines
	text_owned: bool, // Text bytes copied into Context-owned memory
	consumed: bool,
	resolved: bool, // claimant/release processing done (begin_frame)
	// Mobile/pointer extension fields (zero values stay mouse-compatible).
	pointer_id:   u32,
	pointer_kind: Pointer_Kind,
	pressure:     f32,
	tilt_x:       f32,
	tilt_y:       f32,
	back_progress: f32, // Back_Progress: 0..1
	ime_action:    Ime_Action,
	hist_off:      u32, // Pointer_Sample index in Context.pointer_history
	hist_len:      u16,
}

// Chord_Spec names a shortcut. exact_mods=false means required ⊆ held
// (mod-subset match). Plain keys (no Ctrl/Alt/Super) are leftover-only:
// they fire only when nothing held focus last frame.
Chord_Spec :: struct {
	code:       Key_Code,
	base:       rune,
	mods:       u32,
	exact_mods: bool,
}

Signal :: struct {
	left_clicked:   bool,
	right_pressed:  bool,
	middle_clicked: bool,
	double_clicked: bool,
	hovering:       bool,
	mouse_over:     bool,
	pressed:        bool, // pointer button currently held down on this claimant
	drop_hover:     bool, // accepted drop target under an incoming drag
	dragging:       bool,
	drag_started:   bool, // true on the single frame drag slop is crossed
	released:       bool,
	activated:      bool, // focus + Enter/Space this frame
	seq:            u32,
	press_pos:      Vec2,
	press_mods:     u32,
	origin:         Vec2,
	offset:         Vec2,
}

// Signal_Region is a manual hit region registered by signal_in: it defends
// the owner box's press/hover next frame with that box's priority.
Signal_Region :: struct {
	key:  u64,
	rect: Rect,
}

// Ix_State is the keyed interaction store: animation t-values and press
// currency per widget key. Forget-if-unqueried-one-frame lifetime: a
// key not queried during a frame is dropped at the next begin_frame
// (deterministic; conditional declaration restarts state intentionally).
Ix_State :: struct {
	key:     u64,
	seq:     u32,
	touched: u64,
}

ix_get :: proc(ctx: ^Context, k: u64) -> ^Ix_State {
	assert(k != 0, "ix_get with anonymous key")
	e, _ := store_get_or_insert(&ctx.ix_table, &ctx.ix, k, Ix_State{key = k, touched = ctx.frame_no})
	e.touched = ctx.frame_no
	return e
}

ix_sweep_forgotten :: proc(ctx: ^Context) {
	store_sweep_forgotten(&ctx.ix_table, &ctx.ix, ctx.frame_no)
}

// push_event queues a shell event. Caller (shell) between frames or
// during a stalled build; seq is stamped here, never by the caller.
push_event :: proc(ctx: ^Context, ev: Event) {
	e := ev
	ctx.next_seq += 1 // seqs start at 1; 0 is the none sentinel
	e.seq = ctx.next_seq
	if (e.kind == .Text || e.kind == .Ime_Preedit) && len(e.text) > 0 {
		// own the bytes: callers may free their buffer immediately
		if ctx.event_text_alloc.procedure == nil { ctx.event_text_alloc = context.allocator }
		cp := make([]u8, len(e.text), ctx.event_text_alloc)
		copy(cp, transmute([]u8)e.text)
		e.text = string(cp)
		e.text_owned = true
	}
	if e.kind == .Move {
		// coalesce: latest move for the same pointer replaces queued
		// unconsumed move in place (primary pointer id 0 = mouse/legacy)
		for i in 0..<len(ctx.events) {
			if ctx.events[i].kind == .Move && !ctx.events[i].consumed &&
			   ctx.events[i].pointer_id == e.pointer_id {
				e.seq = ctx.events[i].seq
				ctx.events[i] = e
				return
			}
		}
	} else if e.kind == .Relative_Move {
		// coalesce: sum relative deltas into any unconsumed Relative_Move
		for i in 0..<len(ctx.events) {
			if ctx.events[i].kind == .Relative_Move && !ctx.events[i].consumed {
				ctx.events[i].delta.x += e.delta.x
				ctx.events[i].delta.y += e.delta.y
				ctx.events[i].mods = e.mods
				return
			}
		}
	}
	append(&ctx.events, e)
}

// push_event_with_history queues an event with coalesced pointer samples
// (for batched MotionEvent history). Samples are copied into the Context's
// steady-state pointer_history buffer; the event references the slice by
// offset/length. History storage is reset once no queued event references it.
push_event_with_history :: proc(ctx: ^Context, ev: Event, history: []Pointer_Sample) {
	e := ev
	if len(history) > 0 {
		off := u32(len(ctx.pointer_history))
		n := min(len(history), int(max(u16)))
		for i in 0..<n { append(&ctx.pointer_history, history[i]) }
		e.hist_off = off
		e.hist_len = u16(n)
	}
	push_event(ctx, e)
}

// push_event_history is an alias for push_event_with_history.
push_event_history :: proc(ctx: ^Context, ev: Event, history: []Pointer_Sample) {
	push_event_with_history(ctx, ev, history)
}

pointer_history_cleanup :: proc(ctx: ^Context) {
	for ev in ctx.events {
		if !ev.consumed && ev.hist_len > 0 { return }
	}
	if len(ctx.pointer_history) > 0 { clear(&ctx.pointer_history) }
}

// event_history returns the coalesced pointer samples attached to `ev`
// (borrowed until the queued event is cleaned up; empty when none supplied).
event_history :: proc(ctx: ^Context, ev: Event) -> []Pointer_Sample {
	if ctx == nil || ev.hist_len == 0 { return nil }
	off := int(ev.hist_off)
	n := int(ev.hist_len)
	if off < 0 || n <= 0 || off + n > len(ctx.pointer_history) { return nil }
	return ctx.pointer_history[off:off+n]
}

free_owned_event_text :: proc(ctx: ^Context, ev: ^Event) {
	if ev.text_owned && ev.text != "" {
		delete(transmute([]u8)ev.text, ctx.event_text_alloc)
		ev.text = ""
		ev.text_owned = false
	}
}

// --- multi-pointer table helpers ---

@(private = "file")
pointer_slot_find :: proc(ctx: ^Context, id: u32) -> int {
	for i in 0..<MAX_POINTERS {
		if ctx.pointers[i].active && ctx.pointers[i].id == id { return i }
	}
	return -1
}

// active_pointer_count reports how many pointer slots are currently down.
active_pointer_count :: proc(ctx: ^Context) -> int {
	if ctx == nil { return 0 }
	n := 0
	for i in 0..<MAX_POINTERS {
		if ctx.pointers[i].active { n += 1 }
	}
	return n
}

@(private = "file")
pointer_slot_activate :: proc(ctx: ^Context, id: u32, kind: Pointer_Kind, pos: Vec2, pressure: f32) -> int {
	idx := pointer_slot_find(ctx, id)
	if idx < 0 {
		for i in 0..<MAX_POINTERS {
			if !ctx.pointers[i].active { idx = i; break }
		}
	}
	if idx < 0 { return -1 }
	p := &ctx.pointers[idx]
	p.id = id
	p.kind = kind
	p.pos = pos
	p.start_pos = pos
	p.pressure = pressure
	p.active = true
	return idx
}

@(private = "file")
pointer_slot_update :: proc(ctx: ^Context, id: u32, kind: Pointer_Kind, pos: Vec2, pressure: f32) {
	idx := pointer_slot_find(ctx, id)
	if idx < 0 { return }
	p := &ctx.pointers[idx]
	p.kind = kind
	p.pos = pos
	p.pressure = pressure
}

@(private = "file")
pointer_slot_deactivate :: proc(ctx: ^Context, id: u32) {
	idx := pointer_slot_find(ctx, id)
	if idx >= 0 { ctx.pointers[idx].active = false }
}

@(private = "file")
pointer_clear_all :: proc(ctx: ^Context) {
	for i in 0..<MAX_POINTERS { ctx.pointers[i] = {} }
	ctx.primary_pointer_active = false
	ctx.primary_pointer_id = 0
}

@(private = "file")
pointer_primary_released :: proc(ctx: ^Context) {
	pointer_slot_deactivate(ctx, ctx.primary_pointer_id)
	ctx.primary_pointer_active = false
	for i in 0..<MAX_POINTERS {
		if ctx.pointers[i].active {
			ctx.primary_pointer_id = ctx.pointers[i].id
			ctx.primary_pointer_active = true
			ctx.mouse = ctx.pointers[i].pos
			ctx.mouse_down |= {.Left}
			return
		}
	}
	ctx.primary_pointer_id = 0
}

// --- claimant resolution (begin_frame, previous buffer) ---

resolve_claimants :: proc(ctx: ^Context) {
	pt := prev_tree(ctx)
	for i in 0..<len(ctx.events) {
		ev := &ctx.events[i]
		if ev.consumed { continue }
		if ev.resolved { continue }
		if ev.kind == .Relative_Move {
			ctx.pointer_rel_delta.x += ev.delta.x
			ctx.pointer_rel_delta.y += ev.delta.y
			ctx.pointer_mods = ev.mods
			if ev.frame_seen == 0 {
				ev.frame_seen = u32(ctx.frame_no)
			}
			ev.consumed = true
			continue
		}
		if ev.kind == .Move || ev.kind == .Wheel {
			if ev.kind == .Move {
				ctx.pointer_mods = ev.mods
				is_primary_move := (ctx.primary_pointer_active && ev.pointer_id == ctx.primary_pointer_id) ||
					(!ctx.primary_pointer_active && ev.pointer_id == 0)
				if !is_primary_move {
					pointer_slot_update(ctx, ev.pointer_id, ev.pointer_kind, ev.pos, ev.pressure)
					if ev.frame_seen == 0 { ev.frame_seen = u32(ctx.frame_no) }
					continue
				}
				if ctx.primary_pointer_active {
					pointer_slot_update(ctx, ev.pointer_id, ev.pointer_kind, ev.pos, ev.pressure)
				}
			}
			ctx.mouse = ev.pos
			if ev.frame_seen == 0 {
				ev.frame_seen = u32(ctx.frame_no)
			}
			if ev.kind == .Move {
				if ev.pointer_kind == .Touch {
					ctx.hover_cleared = true
					ctx.pointer_hovered = false
				} else {
					ctx.hover_cleared = false
				}
				grab_update_drag(ctx)
			}
			continue
		}
		if ev.frame_seen == 0 {
			ev.frame_seen = u32(ctx.frame_no)
		}
		if ev.kind == .Back_Progress {
			ctx.back_progress = ev.back_progress
			ctx.back_active = true
			if ev.frame_seen == 0 { ev.frame_seen = u32(ctx.frame_no) }
			continue
		}
		if ev.kind == .Back_Commit || ev.kind == .Back_Cancel {
			ctx.back_active = false
			ctx.back_progress = 0
			if ev.frame_seen == 0 { ev.frame_seen = u32(ctx.frame_no) }
			continue
		}
		if ev.kind == .Pointer_Cancel {
			ev.resolved = true
			ctx.claimant_key = 0
			ctx.claimant_seq = 0
			ctx.claimant_node_prev = -1
			ctx.grab_active = false
			ctx.grab_dragged = false
			ctx.grab_drag_started = false
			ctx.mouse_down = {}
			ctx.released_this_frame = false
			ctx.release_seq = 0
			ctx.press_this_frame = false
			ctx.press_count_this = 0
			ctx.press_mods = 0
			ctx.pointer_cancel_this_frame = true
			ctx.hover_cleared = true
			ctx.pointer_hovered = false
			ctx.grab_suppressed_click = false
			pointer_clear_all(ctx)
			wake_next_frame(ctx)
			continue
		}
		if ev.kind == .Pointer_Left || ev.kind == .Focus_Lost {
			ctx.mouse_down = {}
			ctx.hover_cleared = true
			ctx.pointer_hovered = false
			if ctx.grab_active {
				ctx.grab_active = false
				ctx.released_this_frame = true
				ctx.release_seq = ctx.claimant_seq
				ctx.release_pos = ctx.mouse
				ctx.last_release_seq = ctx.claimant_seq
			}
			pointer_clear_all(ctx)
			if ev.kind == .Focus_Lost {
				clear(&ctx.ime_preedit_text)
				ctx.ime_preedit_begin = 0
				ctx.ime_preedit_end = 0
			}
			continue
		}
		if ev.kind == .Press {
			is_primary_press := !ctx.primary_pointer_active || ev.pointer_id == ctx.primary_pointer_id
			if !is_primary_press {
				ev.resolved = true
				_ = pointer_slot_activate(ctx, ev.pointer_id, ev.pointer_kind, ev.pos, ev.pressure)
				ctx.grab_suppressed_click = true
				continue
			}
			if !ctx.primary_pointer_active {
				ctx.primary_pointer_id = ev.pointer_id
				ctx.primary_pointer_active = true
			}
			_ = pointer_slot_activate(ctx, ev.pointer_id, ev.pointer_kind, ev.pos, ev.pressure)
			ctx.grab_suppressed_click = active_pointer_count(ctx) >= 2
			ev.resolved = true
			ctx.mouse = ev.pos
			ctx.press_this_frame = true
			ctx.press_pos = ev.pos
			ctx.press_button = ev.button
			ctx.press_mods = ev.mods
			ctx.press_pointer_kind = ev.pointer_kind
			if ev.pointer_kind == .Touch {
				ctx.hover_cleared = true
				ctx.pointer_hovered = false
			} else {
				ctx.hover_cleared = false
			}
			ctx.mouse_down |= {ev.button}
			// central click count: same button, close in space and time;
			// has_last_click makes now_ms == 0 work (no sentinel confusion)
			scale := ctx.scale
			dx := f32(ev.pos.x - ctx.last_click_pos.x)
			dy := f32(ev.pos.y - ctx.last_click_pos.y)
			slop := 4.0 * scale
			close := dx * dx + dy * dy <= slop * slop
			if ctx.has_last_click && ctx.last_click_button == ev.button && ctx.now_ms - ctx.last_click_ms <= 400 && close {
				ctx.click_count += 1
			} else {
				ctx.click_count = 1
			}
			ctx.has_last_click = true
			ctx.last_click_ms = ctx.now_ms
			ctx.last_click_pos = ev.pos
			ctx.last_click_button = ev.button
			ctx.press_count_this = ctx.click_count
			ctx.press_ms_last = ctx.now_ms
			if ctx.grab_active { continue }
			key, node_idx := hit_claimant(ctx, pt, ev.pos)
			if node_idx >= 0 {
				ctx.claimant_key = key
				ctx.claimant_seq = ev.seq
				ctx.claimant_node_prev = node_idx
				ctx.claimant_pos = ev.pos
				ctx.claimant_button = ev.button
				ctx.claimant_mods = ev.mods
				ctx.grab_active = true
				ctx.grab_dragged = false
				ctx.grab_origin = ev.pos
				ctx.grab_pos = ev.pos
				ctx.grab_pointer_kind = ev.pointer_kind
				st := ix_get(ctx, key)
				st.seq = ev.seq
			}
			continue
		}
		if ev.kind == .Release {
			is_primary_release := !ctx.primary_pointer_active || ev.pointer_id == ctx.primary_pointer_id
			if !is_primary_release {
				ev.resolved = true
				pointer_slot_deactivate(ctx, ev.pointer_id)
				continue
			}
			ev.resolved = true
			ctx.mouse = ev.pos
			ctx.mouse_down &= ~{ev.button}
			release_kind := ev.pointer_kind
			if ctx.grab_active && ctx.grab_pointer_kind == .Touch { release_kind = .Touch }
			if release_kind == .Touch {
				ctx.hover_cleared = true
				ctx.pointer_hovered = false
			} else if ev.pointer_kind != .Touch {
				ctx.hover_cleared = false
			}
			if ctx.grab_active {
				// release for a grab whose press we resolved: seqs pair by
				// button+order (shell numbers presses/releases in pairs)
				if ev.button == ctx.claimant_button {
					ctx.release_seq = ctx.claimant_seq
					ctx.release_pos = ev.pos
					ctx.released_this_frame = true
					ctx.grab_active = false
					ctx.last_release_seq = ctx.claimant_seq
				}
			}
			if ctx.primary_pointer_active { pointer_primary_released(ctx) }
			continue
		}
	}
}


// hit_claimant: topmost (z, depth, preorder-index) eligible box at pos
// in the previous tree. Eligible = clickable header bit or Hit_Stop.
hit_claimant :: proc(ctx: ^Context, pt: ^Frame_Tree, pos: Vec2) -> (u64, i32) {
	best_key: u64 = 0
	best_node: i32 = -1
	best_z: u32 = 0
	best_level: u32 = 0
	best_depth: i32 = -1
	i := 0
	for i < len(pt.nodes) {
		n := &pt.nodes[i]
		hdr := pt.decl[i].header
		hit_mode := Hit_Mode(u8((hdr >> 13) & 3))
		if hit_mode == .Ignore {
			// .Ignore excludes the entire subtree
			if pt.ends[i] > i32(i) {
				i = int(pt.ends[i])
				continue
			}
			i += 1
			continue
		}
		if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || n.key == 0 || hit_mode == .Pass {
			i += 1
			continue
		}
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hit_mode != .Stop {
			i += 1
			continue
		}
		if !inline_node_point_hit(pt, i32(i), pos) {
			i += 1
			continue
		}
		if !path_extra_hits(pt, i32(i), pos) { i += 1; continue }
		if node_clipped_at(pt, i32(i), pos, false) { i += 1; continue }
		depth := node_depth(pt, i32(i))
		z := u32(pt.zs[i])
		level := node_level(pt, i32(i))
		if best_node < 0 || z > best_z || (z == best_z && (level > best_level || (level == best_level && (depth > best_depth || (depth == best_depth && i32(i) > best_node))))) {
			best_key = n.key
			best_node = i32(i)
			best_z = z
			best_level = level
			best_depth = depth
		}
		i += 1
	}
	// Defended manual regions (signal_in) claim in their owner's priority.
	for reg in ctx.regions_prev {
		if reg.key == 0 { continue }
		if pos.x < reg.rect.x || pos.y < reg.rect.y || pos.x >= reg.rect.x + reg.rect.w || pos.y >= reg.rect.y + reg.rect.h { continue }
		ridx, rok := lookup_prev(ctx, reg.key)
		if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
		rn := &pt.nodes[ridx]
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) || rn.key == 0 { continue }
		rhdr := pt.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		z := u32(pt.zs[ridx])
		level := node_level(pt, ridx)
		depth := node_depth(pt, ridx)
		if best_node < 0 || z > best_z || (z == best_z && (level > best_level || (level == best_level && (depth > best_depth || (depth == best_depth && ridx > best_node))))) {
			best_key = rn.key
			best_node = ridx
			best_z = z
			best_level = level
			best_depth = depth
		}
	}
	return best_key, best_node
}

// point_in_polygon tests `pt` against a closed polygon in node-local
// points (origin is the node rect's xy). Even_Odd uses crossing parity;
// Nonzero uses the winding number. When `starts` is provided, each subpath
// closes against its own start index with no bridging edge between subpaths.
point_in_polygon :: proc(pt: Vec2, pts: []Vec2, origin: Vec2, rule: rr.Path_Fill_Rule, starts: []i32 = nil) -> bool {
	n := len(pts)
	if n < 3 { return false }
	px := f32(pt.x - origin.x)
	py := f32(pt.y - origin.y)
	eval_subpath :: proc(pts: []Vec2, s, e: int, px, py: f32, rule: rr.Path_Fill_Rule, inside: ^bool, winding: ^int) {
		if e - s < 3 { return }
		if rule == .Even_Odd {
			j := e - 1
			for i in s..<e {
				ax := f32(pts[i].x)
				ay := f32(pts[i].y)
				bx := f32(pts[j].x)
				by := f32(pts[j].y)
				if (ay > py) != (by > py) {
					xint := ax + (py - ay) * (bx - ax) / (by - ay)
					if px < xint { inside^ = !inside^ }
				}
				j = i
			}
			return
		}
		j := e - 1
		for i in s..<e {
			ax := f32(pts[i].x)
			ay := f32(pts[i].y)
			bx := f32(pts[j].x)
			by := f32(pts[j].y)
			if ay <= py {
				if by > py {
					cross := (bx - ax) * (py - ay) - (px - ax) * (by - ay)
					if cross > 0 { winding^ += 1 }
				}
			} else {
				if by <= py {
					cross := (bx - ax) * (py - ay) - (px - ax) * (by - ay)
					if cross < 0 { winding^ -= 1 }
				}
			}
			j = i
		}
	}
	inside := false
	winding := 0
	if len(starts) == 0 {
		eval_subpath(pts, 0, n, px, py, rule, &inside, &winding)
	} else {
		for si in 0..<len(starts) {
			s := clamp(int(starts[si]), 0, n)
			e := n
			if si + 1 < len(starts) { e = clamp(int(starts[si + 1]), s, n) }
			eval_subpath(pts, s, e, px, py, rule, &inside, &winding)
		}
	}
	return rule == .Even_Odd ? inside : winding != 0
}

node_level :: proc(t: ^Frame_Tree, idx: i32) -> u32 {
	return node_flag(&t.nodes[idx], .Level_Lift) ? 1 : 0
}

node_depth :: proc(t: ^Frame_Tree, idx: i32) -> i32 {
	d: i32 = 0
	cur := idx
	for cur >= 0 && t.nodes[cur].parent >= 0 {
		d += 1
		cur = t.nodes[cur].parent
	}
	return d
}

// pointer_drag_slop returns the drag threshold in physical px: 8 dp for
// touch and 4 dp for mouse/pen.
pointer_drag_slop :: proc(ctx: ^Context, kind: Pointer_Kind) -> f32 {
	scale := ctx.scale
	base: f32 = 4.0
	if kind == .Touch { base = 8.0 }
	return base * scale
}

// grab_update_drag latches the drag slop once the pointer travels past its
// kind's threshold from the press origin.
grab_update_drag :: proc(ctx: ^Context) {
	if !ctx.grab_active || ctx.grab_dragged { return }
	slop := pointer_drag_slop(ctx, ctx.grab_pointer_kind)
	dx := f32(ctx.mouse.x - ctx.grab_origin.x)
	dy := f32(ctx.mouse.y - ctx.grab_origin.y)
	if dx * dx + dy * dy >= slop * slop {
		ctx.grab_dragged = true
		ctx.grab_drag_started = true
	}
}

// box_hits reports whether `pos` (window-local physical px) hits `key`'s
// exposed surface in the last solved tree (previous frame during build,
// completed current frame between end_frame and the next begin_frame —
// e.g., shell on_app_event). Respects clip ancestors, path polygons,
// float stamp clips, z-occlusion (including clickable children), and
// Disabled/Inert_Pointer flags.
box_hits :: proc(ctx: ^Context, key: u64, pos: Vec2) -> bool {
	return box_hits_impl(ctx, key, pos, false)
}

// subtree_hits is box_hits for container regions (such as drop targets):
// non-floating descendants of `key` count as part of `key` rather than
// occluders, while external higher-priority boxes and floating overlays
// still occlude it.
subtree_hits :: proc(ctx: ^Context, key: u64, pos: Vec2) -> bool {
	return box_hits_impl(ctx, key, pos, true)
}

@(private = "file")
last_solved_node :: proc(ctx: ^Context, key: u64) -> (tree: ^Frame_Tree, idx: i32, regions: []Signal_Region, use_prev: bool, ok: bool) {
	if ctx == nil || key == 0 { return nil, -1, nil, false, false }
	use_prev = ctx.in_frame
	if use_prev {
		tree = prev_tree(ctx)
		idx, ok = lookup_prev(ctx, key)
		regions = ctx.regions_prev[:]
	} else {
		tree = cur_tree(ctx)
		idx, ok = lookup_cur(ctx, key)
		regions = ctx.regions_building[:]
	}
	return tree, idx, regions, use_prev, ok
}

@(private = "file")
box_hits_impl :: proc(ctx: ^Context, key: u64, pos: Vec2, skip_descendants: bool) -> bool {
	tree, idx, regions, use_prev, ok := last_solved_node(ctx, key)
	if !ok { return false }
	n := &tree.nodes[idx]
	if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { return false }
	return point_hits_prev_node(ctx, tree, idx, pos) && !press_shadowed_in(ctx, tree, idx, pos, regions, use_prev, skip_descendants)
}

// box_rect_contains tests whether `pos` (window-local physical px) falls
// inside `local_rect` relative to `key`'s last solved rect, without
// occlusion awareness (optional effective clip clamp when `clip` is true).
box_rect_contains :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	tree, idx, _, _, ok := last_solved_node(ctx, key)
	if !ok { return false }
	if node_flag(&tree.nodes[idx], .Hidden) { return false }
	r := tree.rects[idx]
	win_r := Rect{r.x + local_rect.x, r.y + local_rect.y, local_rect.w, local_rect.h}
	if clip {
		if c, has_c := prev_node_effective_clip(tree, idx); has_c {
			win_r = rect_intersect(win_r, c)
		}
	}
	return point_in_rect(pos, win_r)
}

@(private = "file")
box_rect_hits_impl :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip: bool, skip_descendants: bool) -> bool {
	tree, idx, regions, use_prev, ok := last_solved_node(ctx, key)
	if !ok { return false }
	n := &tree.nodes[idx]
	if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { return false }
	hdr := tree.decl[idx].header
	hit_mode := Hit_Mode((hdr >> 13) & 3)
	if hit_mode == .Ignore || hit_mode == .Pass { return false }
	r := tree.rects[idx]
	win_r := Rect{r.x + local_rect.x, r.y + local_rect.y, local_rect.w, local_rect.h}
	if clip {
		if c, has_c := prev_node_effective_clip(tree, idx); has_c {
			win_r = rect_intersect(win_r, c)
		}
	}
	if !point_in_rect(pos, win_r) { return false }
	return !press_shadowed_in(ctx, tree, idx, pos, regions, use_prev, skip_descendants)
}

// box_rect_hits tests `local_rect` relative to `key`'s last solved rect
// with surface occlusion (clickable children inside `key` occlude it).
box_rect_hits :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	return box_rect_hits_impl(ctx, key, local_rect, pos, clip, false)
}

// subtree_rect_hits tests `local_rect` relative to `key`'s last solved
// rect with subtree occlusion (non-floating children count as part of
// `key`; external higher-priority boxes and floating overlays occlude).
subtree_rect_hits :: proc(ctx: ^Context, key: u64, local_rect: Rect, pos: Vec2, clip := true) -> bool {
	return box_rect_hits_impl(ctx, key, local_rect, pos, clip, true)
}

// rect_hits tests a window-local physical-px `rect` at `pos` with
// occlusion awareness: rejects when any non-disabled, non-pointer-inert
// clickable/.Stop node (or signal_in region) with z > `z` covers `pos`.
// For window-local tests without occlusion, use point_in_rect(pos, rect).
rect_hits :: proc(ctx: ^Context, rect: Rect, pos: Vec2, z: u8 = 0) -> bool {
	if !point_in_rect(pos, rect) { return false }
	if ctx == nil { return true }
	use_prev := ctx.in_frame
	tree := use_prev ? prev_tree(ctx) : cur_tree(ctx)
	regions := use_prev ? ctx.regions_prev[:] : ctx.regions_building[:]
	for j in 0..<len(tree.nodes) {
		n := &tree.nodes[j]
		if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
		if tree.zs[j] <= z { continue }
		hdr := tree.decl[j].header
		hmode := Hit_Mode((hdr >> 13) & 3)
		if hmode == .Ignore || hmode == .Pass { continue }
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hmode != .Stop { continue }
		if point_hits_prev_node(ctx, tree, i32(j), pos) { return false }
	}
	for reg in regions {
		if reg.key == 0 { continue }
		if !point_in_rect(pos, reg.rect) { continue }
		ridx: i32
		rok: bool
		if use_prev {
			ridx, rok = lookup_prev(ctx, reg.key)
		} else {
			ridx, rok = lookup_cur(ctx, reg.key)
		}
		if !rok || ridx < 0 || int(ridx) >= len(tree.nodes) { continue }
		rn := &tree.nodes[ridx]
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
		if tree.zs[ridx] <= z { continue }
		rhdr := tree.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		return false
	}
	return true
}

@(private = "file")
path_extra_hits :: proc(pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	n := &pt.nodes[idx]
	if n.extra_idx < 0 || int(n.extra_idx) >= len(pt.extras) { return true }
	e := &pt.extras[n.extra_idx]
	if e.kind != .Path { return true }
	pe := &e.data.(Path_Extra)
	if pe.pts_off < 0 || pe.pts_cnt <= 0 || int(pe.pts_off) + int(pe.pts_cnt) > len(pt.path_pts) {
		return false
	}
	pts := pt.path_pts[int(pe.pts_off):int(pe.pts_off) + int(pe.pts_cnt)]
	starts: []i32
	if pe.starts_cnt > 0 && pe.starts_off >= 0 && int(pe.starts_off) + int(pe.starts_cnt) <= len(pt.path_starts) {
		starts = pt.path_starts[int(pe.starts_off):int(pe.starts_off) + int(pe.starts_cnt)]
	}
	rule := rr.Path_Fill_Rule(pe.packed & 3)
	r := pt.rects[idx]
	return point_in_polygon(pos, pts, Vec2{r.x, r.y}, rule, starts)
}

// node_clipped_at walks ancestor clips (respecting float stamp_clip).
// Returns true if `pos` is clipped out (or an ancestor has Hit_Mode.Ignore
// when `check_ignore` is true).
@(private = "file")
node_clipped_at :: proc(pt: ^Frame_Tree, idx: i32, pos: Vec2, check_ignore: bool) -> bool {
	n := &pt.nodes[idx]
	anc := n.parent
	if node_flag(n, .Floating) {
		pd := node_pos_decor(pt, idx)
		anc = pd != nil ? pd.stamp_clip : -1
	}
	for anc >= 0 && int(anc) < len(pt.nodes) {
		an := &pt.nodes[anc]
		if node_flag(an, .Floating) {
			pd := node_pos_decor(pt, anc)
			anc = pd != nil ? pd.stamp_clip : -1
			continue
		}
		ahdr := pt.decl[anc].header
		if check_ignore && Hit_Mode((ahdr >> 13) & 3) == .Ignore { return true }
		cmode := Clip_Mode((ahdr >> 15) & 3)
		if (cmode == .Local || cmode == .Bound) && !point_in_rect(pos, pt.rects[anc]) {
			return true
		}
		anc = an.parent
	}
	return false
}

// point_hits_prev_node answers whether `pos` hits a previous-frame node:
// rect, ancestor clips (float stamp_clip included), Hit_Mode (Ignore/Pass
// reject), and path polygon silhouette.
point_hits_prev_node :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	_ = ctx
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	n := &pt.nodes[idx]
	if n.key == 0 { return false }
	hdr := pt.decl[idx].header
	hit_mode := Hit_Mode((hdr >> 13) & 3)
	if hit_mode == .Ignore || hit_mode == .Pass { return false }
	if !inline_node_point_hit(pt, idx, pos) { return false }
	if !path_extra_hits(pt, idx, pos) { return false }
	return !node_clipped_at(pt, idx, pos, true)
}

@(private = "file")
node_priority_gt :: proc(pt: ^Frame_Tree, a, b: i32) -> bool {
	az := u32(pt.zs[a])
	bz := u32(pt.zs[b])
	if az != bz { return az > bz }
	al := node_level(pt, a)
	bl := node_level(pt, b)
	if al != bl { return al > bl }
	ad := node_depth(pt, a)
	bd := node_depth(pt, b)
	if ad != bd { return ad > bd }
	return a > b
}

// press_shadowed reports whether a clickable/Stop box, or a defended
// signal_in region, with higher (z, depth, preorder) covers `pos`.
// Uses an O(1) per-frame cache for the topmost hit node at `pos`.
press_shadowed :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	if !ctx.hover_top_valid || ctx.hover_top_pos != pos {
		top: i32 = -1
		for j in 0..<len(pt.nodes) {
			n := &pt.nodes[j]
			if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
			hdr := pt.decl[j].header
			hmode := Hit_Mode((hdr >> 13) & 3)
			if hmode == .Ignore || hmode == .Pass { continue }
			clickable := (hdr & (1 << 12)) != 0
			if !clickable && hmode != .Stop { continue }
			if top >= 0 && !node_priority_gt(pt, i32(j), top) { continue }
			if point_hits_prev_node(ctx, pt, i32(j), pos) { top = i32(j) }
		}
		for reg in ctx.regions_prev {
			if reg.key == 0 || !point_in_rect(pos, reg.rect) { continue }
			ridx, rok := lookup_prev(ctx, reg.key)
			if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
			rn := &pt.nodes[ridx]
			if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
			rhdr := pt.decl[ridx].header
			rhit := Hit_Mode((rhdr >> 13) & 3)
			if rhit == .Ignore || rhit == .Pass { continue }
			rclick := (rhdr & (1 << 12)) != 0
			if !rclick && rhit != .Stop { continue }
			if top < 0 || node_priority_gt(pt, ridx, top) { top = ridx }
		}
		ctx.hover_top_valid = true
		ctx.hover_top_pos = pos
		ctx.hover_top_node = top
	}
	top := ctx.hover_top_node
	return top >= 0 && top != idx && node_priority_gt(pt, top, idx)
}

@(private = "file")
press_shadowed_in :: proc(ctx: ^Context, pt: ^Frame_Tree, idx: i32, pos: Vec2, regions: []Signal_Region, use_prev: bool, skip_descendants: bool) -> bool {
	if idx < 0 || int(idx) >= len(pt.nodes) { return false }
	sub_end := pt.ends[idx]
	for j in 0..<len(pt.nodes) {
		if i32(j) == idx { continue }
		n := &pt.nodes[j]
		if skip_descendants && sub_end > idx && i32(j) > idx && i32(j) < sub_end && !node_flag(n, .Floating) { continue }
		if n.key == 0 || node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
		hdr := pt.decl[j].header
		hmode := Hit_Mode((hdr >> 13) & 3)
		if hmode == .Ignore || hmode == .Pass { continue }
		clickable := (hdr & (1 << 12)) != 0
		if !clickable && hmode != .Stop { continue }
		if !node_priority_gt(pt, i32(j), idx) { continue }
		if point_hits_prev_node(ctx, pt, i32(j), pos) { return true }
	}
	for reg in regions {
		if reg.key == 0 || reg.key == pt.nodes[idx].key { continue }
		if pos.x < reg.rect.x || pos.y < reg.rect.y || pos.x >= reg.rect.x + reg.rect.w || pos.y >= reg.rect.y + reg.rect.h { continue }
		ridx: i32
		rok: bool
		if use_prev {
			ridx, rok = lookup_prev(ctx, reg.key)
		} else {
			ridx, rok = lookup_cur(ctx, reg.key)
		}
		if !rok || ridx < 0 || int(ridx) >= len(pt.nodes) { continue }
		rn := &pt.nodes[ridx]
		if skip_descendants && sub_end > idx && ridx > idx && ridx < sub_end && !node_flag(rn, .Floating) { continue }
		if node_flag(rn, .Disabled) || node_flag(rn, .Inert_Pointer) || node_flag(rn, .Hidden) { continue }
		rhdr := pt.decl[ridx].header
		rhit := Hit_Mode((rhdr >> 13) & 3)
		if rhit == .Ignore || rhit == .Pass { continue }
		rclick := (rhdr & (1 << 12)) != 0
		if !rclick && rhit != .Stop { continue }
		if node_priority_gt(pt, ridx, idx) { return true }
	}
	return false
}

@(private = "file")
rect_intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

@(private = "file")
prev_node_effective_clip :: proc(pt: ^Frame_Tree, idx: i32) -> (Rect, bool) {
	have := false
	acc: Rect
	apply :: proc(acc: ^Rect, have: ^bool, r: Rect) {
		if !have^ {
			acc^ = r
			have^ = true
			return
		}
		acc^ = rect_intersect(acc^, r)
	}
	hdr := pt.decl[idx].header
	mode := Clip_Mode((hdr >> 15) & 3)
	if mode == .Local || mode == .Bound { apply(&acc, &have, pt.rects[idx]) }
	anc := pt.nodes[idx].parent
	if node_flag(&pt.nodes[idx], .Floating) {
		if pd := node_pos_decor(pt, idx); pd != nil { anc = pd.stamp_clip } else { anc = -1 }
	}
	for anc >= 0 && int(anc) < len(pt.nodes) {
		an := &pt.nodes[anc]
		if node_flag(an, .Floating) {
			if pd := node_pos_decor(pt, anc); pd != nil { anc = pd.stamp_clip; continue } else { break }
		}
		ahdr := pt.decl[anc].header
		cmode := Clip_Mode((ahdr >> 15) & 3)
		if cmode == .Local || cmode == .Bound { apply(&acc, &have, pt.rects[anc]) }
		anc = an.parent
	}
	return acc, have
}

// --- signals (pure snapshots) ---

// signal returns a non-consuming interaction snapshot for `k` against
// previous-frame geometry. Schedules wake_next_frame when any discrete
// action edge is true (left_clicked, middle_clicked, right_pressed,
// double_clicked, activated, released).
signal :: proc(ctx: ^Context, k: u64) -> Signal {
	return signal_impl(ctx, k, {}, false)
}

// signal_in is signal with the hover test replaced by a manual region (a
// widened grab), cut to the node's previous clip; a clickable owner's
// region defends the press next frame in the owner's priority. Schedules
// wake_next_frame on the same action edges as signal.
signal_in :: proc(ctx: ^Context, k: u64, region: Rect) -> Signal {
	return signal_impl(ctx, k, region, true)
}

signal_impl :: proc(ctx: ^Context, k: u64, region: Rect, use_region: bool) -> Signal {
	s: Signal
	s.drop_hover = k != 0 && ctx.drop_hover == k
	inert_ptr := inert_has(ctx, .Pointer)
	inert_kbd := inert_has(ctx, .Keyboard)
	if inert_ptr && inert_kbd { return s }
	idx, have_prev := lookup_prev(ctx, k)
	pt := prev_tree(ctx)
	if have_prev && node_flag(&pt.nodes[idx], .Hidden) { return s }
	grab_update_drag(ctx)
	is_claimant := !inert_ptr && ctx.claimant_key == k
	grab_by_other := ctx.grab_active && !is_claimant
	hot := false
	release_in_rect := false
	if have_prev && !inert_ptr {
		if use_region {
			rr := region
			if clip, has_clip := prev_node_effective_clip(pt, idx); has_clip {
				rr = rect_intersect(rr, clip)
			}
			if rr.w > 0 && rr.h > 0 {
				clickable := (pt.decl[idx].header & (1 << 12)) != 0
				if ci, cok := lookup_cur(ctx, k); cok {
					clickable = (cur_tree(ctx).decl[ci].header & (1 << 12)) != 0
				}
				if clickable {
					append(&ctx.regions_building, Signal_Region{key = k, rect = rr})
				}
				if ctx.mouse.x >= rr.x && ctx.mouse.y >= rr.y && ctx.mouse.x < rr.x + rr.w && ctx.mouse.y < rr.y + rr.h {
					hot = !press_shadowed(ctx, pt, idx, ctx.mouse)
				}
			}
		} else {
			hot = point_hits_prev_node(ctx, pt, idx, ctx.mouse) && !press_shadowed(ctx, pt, idx, ctx.mouse)
		}
		if frags := inline_frags_of(pt, idx); len(frags) > 0 {
			release_in_rect = false
			for f in frags {
				if point_in_rect(ctx.release_pos, f.rect) { release_in_rect = true; break }
			}
		} else {
			r := pt.rects[idx]
			release_in_rect = ctx.release_pos.x >= r.x && ctx.release_pos.y >= r.y &&
				ctx.release_pos.x < r.x + r.w && ctx.release_pos.y < r.y + r.h
		}
	}
	s.hovering = hot && !grab_by_other && !ctx.hover_cleared
	s.mouse_over = s.hovering
	if s.hovering { ctx.pointer_hovered = true }
	if is_claimant {
		s.seq = ctx.claimant_seq
		s.press_pos = ctx.claimant_pos
		s.press_mods = ctx.claimant_mods
		s.origin = ctx.grab_origin
		s.offset = Vec2{ctx.mouse.x - ctx.grab_origin.x, ctx.mouse.y - ctx.grab_origin.y}
		s.pressed = ctx.grab_active
		s.dragging = ctx.grab_active && ctx.grab_dragged
		s.drag_started = s.dragging && ctx.grab_drag_started
		if ctx.claimant_button == .Right && ctx.press_this_frame && ctx.press_button == .Right {
			s.right_pressed = true
		}
		if ctx.released_this_frame && ctx.release_seq == ctx.claimant_seq {
			s.released = true
			s.offset = Vec2{ctx.release_pos.x - ctx.grab_origin.x, ctx.release_pos.y - ctx.grab_origin.y}
			if ctx.claimant_button == .Left {
				s.left_clicked = !ctx.grab_dragged && release_in_rect && !ctx.grab_suppressed_click
			}
			if ctx.claimant_button == .Middle {
				s.middle_clicked = !ctx.grab_dragged && release_in_rect && !ctx.grab_suppressed_click
			}
			if s.left_clicked && ctx.click_count >= 2 {
				s.double_clicked = true
			}
		}
	} else if ctx.last_release_seq != 0 {
		// release frame after grab ended: claimant still set until next
		// press resolves; surface released/offset on the claimant key only
	}
	// activated: arbitrated focus (last frame) + unmodified Enter/Space press present
	if !inert_kbd && ctx.focus_id_prev == k && k != 0 {
		for ev in ctx.events {
			if ev.kind == .Key && !ev.consumed && !ev.repeat && ev.mods == 0 &&
			   (ev.code == .Enter || ev.code == .Space) {
				s.activated = true
				break
			}
		}
	}
	if s.left_clicked || s.middle_clicked || s.right_pressed || s.double_clicked || s.activated || s.released || s.drag_started {
		wake_next_frame(ctx)
	}
	return s
}

// claimant_key returns the current grab owner's key (0 = none). For
// routing clicks whose row left the window between press and release
// (scroll-then-click), where per-row signal queries can't see it.
claimant_key :: proc(ctx: ^Context) -> u64 { return ctx.claimant_key }

// claim is the explicit take: true iff key is (or just was) the claimant.
claim :: proc(ctx: ^Context, k: u64) -> bool {
	return ctx.claimant_key == k && k != 0
}

// drag_consume asserts claimant ownership each dragging frame and
// records the consumer for this frame: a selection area will not take
// a drag the claimant consumed (plan §2.6/areas). Widgets that move
// something under the pointer call it every dragging frame.
drag_consume :: proc(ctx: ^Context, k: u64) -> bool {
	ok := ctx.claimant_key == k && k != 0 && (ctx.grab_active || ctx.released_this_frame)
	assert(ok, "ui.drag_consume: key is not the drag claimant")
	ctx.drag_consumed_key = k
	return ok
}

// drag_source declares `key` as a pull-out drag source for the signal this
// frame. Once a left-button press on it moves past drag slop it consumes the
// gesture from selection areas, cancels the click/release path, and records
// `token` for take_drag_start once per press.
drag_source :: proc(ctx: ^Context, key: u64, sig: Signal, token: u64) {
	if ctx == nil || key == 0 || inert_has(ctx, .Pointer) { return }
	if !sig.dragging || ctx.claimant_key != key || ctx.claimant_button != .Left ||
	   !(.Left in ctx.mouse_down) {
		return
	}
	_ = drag_consume(ctx, key)
	ctx.grab_active = false
	ctx.grab_dragged = false
	ctx.grab_drag_started = false
	ctx.claimant_key = 0
	ctx.claimant_seq = 0
	ctx.claimant_node_prev = -1
	ctx.drag_start_token = token
	ctx.drag_start_pending = true
}

// take_drag_start returns the token recorded by drag_source this frame and
// clears it (one-shot). The caller resolves the token to the payloads for the
// shell's outgoing drag.
take_drag_start :: proc(ctx: ^Context) -> (token: u64, ok: bool) {
	if ctx == nil || !ctx.drag_start_pending { return 0, false }
	ctx.drag_start_pending = false
	return ctx.drag_start_token, true
}

// drop_target_at returns the key of the topmost DROP_TARGET box under `pos`
// (window-local physical px) from the last solved tree. Highest (z, level)
// wins, then the smallest area; absent and clipped/disabled boxes are skipped.
drop_target_at :: proc(ctx: ^Context, x, y: f32) -> (key: u64, ok: bool) {
	if ctx == nil { return 0, false }
	use_prev := ctx.in_frame
	tt := use_prev ? prev_tree(ctx) : cur_tree(ctx)
	pos := Vec2{Px(x), Px(y)}
	best: i32 = -1
	for i in 0..<len(tt.nodes) {
		n := &tt.nodes[i]
		if n.key == 0 || !node_flag(n, .Drop_Target) { continue }
		if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || node_flag(n, .Hidden) { continue }
		if !drop_target_contains(tt, i32(i), pos) { continue }
		if best < 0 || drop_target_priority(tt, i32(i), best) { best = i32(i) }
	}
	if best < 0 { return 0, false }
	return tt.nodes[best].key, true
}

@(private = "file")
drop_target_priority :: proc(tt: ^Frame_Tree, a, b: i32) -> bool {
	az := u32(tt.zs[a])
	bz := u32(tt.zs[b])
	if az != bz { return az > bz }
	al := node_level(tt, a)
	bl := node_level(tt, b)
	if al != bl { return al > bl }
	ar := tt.rects[a]
	br := tt.rects[b]
	return f32(ar.w) * f32(ar.h) < f32(br.w) * f32(br.h)
}

@(private = "file")
drop_target_contains :: proc(tt: ^Frame_Tree, idx: i32, pos: Vec2) -> bool {
	if idx < 0 || int(idx) >= len(tt.nodes) { return false }
	if !inline_node_point_hit(tt, idx, pos) { return false }
	if clip, has_clip := prev_node_effective_clip(tt, idx); has_clip {
		if !point_in_rect(pos, clip) { return false }
	}
	n := &tt.nodes[idx]
	if n.extra_idx >= 0 && int(n.extra_idx) < len(tt.extras) {
		e := &tt.extras[n.extra_idx]
		if e.kind == .Path {
			pe := &e.data.(Path_Extra)
			if pe.pts_off < 0 || pe.pts_cnt <= 0 || int(pe.pts_off) + int(pe.pts_cnt) > len(tt.path_pts) {
				return false
			}
			pts := tt.path_pts[int(pe.pts_off):int(pe.pts_off) + int(pe.pts_cnt)]
			starts: []i32
			if pe.starts_cnt > 0 && pe.starts_off >= 0 && int(pe.starts_off) + int(pe.starts_cnt) <= len(tt.path_starts) {
				starts = tt.path_starts[int(pe.starts_off):int(pe.starts_off) + int(pe.starts_cnt)]
			}
			r := tt.rects[idx]
			rule := rr.Path_Fill_Rule(pe.packed & 3)
			if !point_in_polygon(pos, pts, Vec2{r.x, r.y}, rule, starts) { return false }
		}
	}
	return true
}

hovered :: proc(ctx: ^Context, k: u64) -> bool {
	if inert_has(ctx, .Pointer) { return false }
	idx, ok := lookup_prev(ctx, k)
	if !ok { return false }
	if ctx.grab_active && ctx.claimant_key != k { return false }
	if ctx.hover_cleared { return false }
	pt := prev_tree(ctx)
	hit := point_hits_prev_node(ctx, pt, idx, ctx.mouse) && !press_shadowed(ctx, pt, idx, ctx.mouse)
	if hit { ctx.pointer_hovered = true }
	return hit
}

// hovered_in is grab-blind: point-in-rect against a manual region
// (drop-target highlighting under an active drag).
hovered_in :: proc(ctx: ^Context, r: Rect) -> bool {
	if inert_has(ctx, .Pointer) || ctx.hover_cleared { return false }
	return ctx.mouse.x >= r.x && ctx.mouse.y >= r.y &&
		ctx.mouse.x < r.x + r.w && ctx.mouse.y < r.y + r.h
}

press_inside :: proc(ctx: ^Context) -> bool {
	if inert_has(ctx, .Pointer) { return false }
	for ev in ctx.events {
		if ev.kind == .Press && ev.resolved { return ctx.claimant_key != 0 }
	}
	return false
}

// press_outside reports a press this frame whose claimant is not inside
// k's previous subtree (popup dismissal primitive). Schedules
// wake_next_frame when returning true.
press_outside :: proc(ctx: ^Context, k: u64) -> bool {
	if inert_has(ctx, .Pointer) { return false }
	if !ctx.press_this_frame { return false }
	idx, ok := lookup_prev(ctx, k)
	if !ok { return false } // popup opened this frame: never self-dismiss
	if ctx.claimant_key == 0 {
		wake_next_frame(ctx)
		return true // unclaimed press is outside
	}
	pt := prev_tree(ctx)
	if pt.ends[idx] < 0 {
		// leaf node: only its own previous node index is inside
		if ctx.claimant_node_prev != idx {
			wake_next_frame(ctx)
			return true
		}
		return false
	}
	if ctx.claimant_node_prev < idx || ctx.claimant_node_prev >= pt.ends[idx] {
		wake_next_frame(ctx)
		return true
	}
	return false
}

// --- focus arbitration ---

// set_focus writes the pending focus (last-writer-wins during build).
// The new focus takes effect on the next build (focus_id_prev); the change
// asks for a wake so the next frame shows it even without new input.
// Stamped: any write during build suppresses press-to-focus at end_frame.
set_focus :: proc(ctx: ^Context, k: u64) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.focus_id != k {
		ctx.focus_id = k
		wake_next_frame(ctx)
	}
	ctx.focus_written = true
	ctx.focus_write_decl = ctx.decl_counter
}

// clear_focus_if drops the pending focus when `self` holds it and no widget
// claimed focus this build (last-writer-wins). Does not stamp focus_written:
// a press on a focusable box later in the build still wins press-to-focus.
clear_focus_if :: proc(ctx: ^Context, self: u64) {
	if layout_mutation_blocked(ctx) { return }
	if !ctx.focus_written && ctx.focus_id == self {
		ctx.focus_id = 0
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
	keys := make([dynamic]u64, 0, 16, frame_allocator(ctx))
	for i in 0..<len(pt.nodes) {
		n := &pt.nodes[i]
		if n.key == 0 || !node_flag(n, .Focusable) || node_flag(n, .Disabled) || node_flag(n, .Inert_Keyboard) || node_flag(n, .Hidden) { continue }
		append(&keys, n.key)
	}
	if len(keys) == 0 { return 0 }
	cur := -1
	for i in 0..<len(keys) {
		if keys[i] == ctx.focus_id { cur = i }
	}
	if cur < 0 {
		if delta < 0 { return keys[len(keys)-1] }
		return keys[0]
	}
	nxt := cur + int(delta)
	nxt = ((nxt % len(keys)) + len(keys)) % len(keys)
	return keys[nxt]
}

// focus_is_text: typing predicate for document-tier chord handlers.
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
// the documented tier order: popup Escape before document consumers).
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

// chord: document tier. Excludes repeats; exact-mod match when spec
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
// scroll widget's mods policy (§2.8), not core's.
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

// consume_tab_navigation runs in begin_frame against the PREVIOUS
// buffer: framework-consumed Tab/Backtab, and arrows when the previous
// focus is not a text holder or a semantic widget that owns arrow keys
// (slider, radio, tab, table, tree, list, menu).
consume_tab_navigation :: proc(ctx: ^Context) {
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
			if text_focus || (ctx.focus_id_prev != 0 && focus_wants_arrows(ctx, ctx.focus_id_prev)) { continue }
		} else if code == .Tab && text_focus {
			// Tab belongs to the text holder (editor Insert mode inserts
			// it; Navigate mode calls focus_next itself). Backtab always
			// navigates out — Shift+Tab escaping an insert-mode editor
			// is the behavior plan §9 fixes.
			continue
		}
		ev.consumed = true
		nxt := tab_target(ctx, delta)
		if nxt != 0 {
			ctx.focus_id = nxt
			ctx.focus_written = true
		}
	}
}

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
		}
	}
	// 2. press-to-focus (unless a widget wrote focus during build or the
	// claimant is pointer-inert)
	if !ctx.focus_written && ctx.press_this_frame && ctx.claimant_key != 0 {
		if ok, inert_ptr, _ := declared(ctx, t, ctx.claimant_key); ok && !inert_ptr {
			ctx.focus_id = ctx.claimant_key
		}
	}
	if ctx.focus_id != ctx.focus_id_prev {
		wake_next_frame(ctx)
	}
	ctx.focus_id_prev = ctx.focus_id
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

// --- caret blink + primary selection (slice 5) ---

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

// primary_set/get: process-local primary selection (slice 9 backs it
// with data-device primary). A finished area drag publishes here;
// middle-press in the editor requests a paste (primary_paste_req).
primary_set :: proc(ctx: ^Context, text: string) {
	clear(&ctx.primary)
	for i in 0..<len(text) { append(&ctx.primary, text[i]) }
}

primary_get :: proc(ctx: ^Context) -> (string, bool) {
	if len(ctx.primary) == 0 { return "", false }
	return string(ctx.primary[:]), true
}

// end-of-frame event housekeeping: claimant state resets per frame
// (resolution re-runs for newly queued presses), moves are consumed
// silently, discrete unconsumed events persist (stall invariant).
finish_events_frame :: proc(ctx: ^Context) {
	// claimant identity persists across the release frame (signal must
	// still resolve during that build); cleared only after release surfaced
	// AND only if no new grab superseded it later in the same resolve pass
	// (fuzz seed 153: press->release->press in one stall batch)
	if ctx.released_this_frame && ctx.release_seq == ctx.claimant_seq {
		ctx.claimant_key = 0
		ctx.claimant_seq = 0
	}
	ctx.released_this_frame = false
	ctx.focus_written = false
	// compact: drop consumed (all kinds); drop resolved Press/Release
	// (their effects live in claimant state); EXPIRE Wheel events that
	// were offered in an earlier frame and never claimed — a declined
	// wheel must not replay when hover later becomes true (that was
	// the observed self-scroll: backlog of declined notches claiming
	// one per frame). Wheel queued during a stall (frame_seen==0 until
	// the resume frame) still gets its offering frame.
	w := 0
	for i in 0..<len(ctx.events) {
		ev := ctx.events[i]
		if ev.consumed { free_owned_event_text(ctx, &ev); continue }
		if ev.kind == .Move || ev.kind == .Pointer_Cancel || ev.kind == .Back_Progress {
			free_owned_event_text(ctx, &ev)
			continue
		}
		expiring := ev.kind == .Wheel || ev.kind == .Key || ev.kind == .Key_Up ||
		            ev.kind == .Text || ev.kind == .Focus_Gained || ev.kind == .Focus_Lost ||
		            ev.kind == .Pointer_Left || ev.kind == .Back_Commit ||
		            ev.kind == .Back_Cancel || ev.kind == .Ime_Action
		if expiring && ev.frame_seen != 0 && ev.frame_seen < u32(ctx.frame_no) {
			free_owned_event_text(ctx, &ev)
			continue
		}
		if (ev.kind == .Press || ev.kind == .Release) && ev.resolved {
			free_owned_event_text(ctx, &ev)
			continue
		}
		ctx.events[w] = ev
		w += 1
	}
	resize(&ctx.events, w)
}

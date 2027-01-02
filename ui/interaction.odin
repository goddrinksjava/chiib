package ui

import "core:math"
import rr "chiib:render"

// Input arbitration. Discrete events are queued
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

@(private = "package")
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
		#partial switch ev.kind {
		case .Move, .Relative_Move, .Wheel, .Press, .Release, .Key, .Key_Up:
			ctx.mods = ev.mods
		}
		if ev.kind == .Relative_Move {
			ctx.pointer_rel_delta.x += ev.delta.x
			ctx.pointer_rel_delta.y += ev.delta.y
			if ev.frame_seen == 0 {
				ev.frame_seen = u32(ctx.frame_no)
			}
			ev.consumed = true
			continue
		}
		if ev.kind == .Move || ev.kind == .Wheel {
			if ev.kind == .Move {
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
				ctx.mods = 0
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
		rel_pos := node_hit_pos(pt, idx, ctx.release_pos)
		if frags := inline_frags_of(pt, idx); len(frags) > 0 {
			release_in_rect = false
			for f in frags {
				if point_in_rect(rel_pos, f.rect) { release_in_rect = true; break }
			}
		} else {
			r := pt.rects[idx]
			release_in_rect = rel_pos.x >= r.x && rel_pos.y >= r.y &&
				rel_pos.x < r.x + r.w && rel_pos.y < r.y + r.h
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
	// activated: arbitrated focus (last frame) + unmodified Enter/Space press
	// arriving on THIS frame (`frame_seen == frame_no` prevents re-firing on
	// the settle frame while leaving the event unconsumed for text_input/wrappers).
	if !inert_kbd && ctx.focus_id_prev == k && k != 0 {
		for ev in ctx.events {
			if ev.kind == .Key && !ev.consumed && !ev.repeat && ev.mods == 0 &&
			   ev.frame_seen == u32(ctx.frame_no) &&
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
// a drag the claimant consumed. Widgets that move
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

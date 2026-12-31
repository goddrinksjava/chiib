package ui

import "core:mem"
import "core:time"
import "base:runtime"
import t "chiib:text"
import r "chiib:render"

// Measure_Proc is injected by the host/tests (mock text metrics) or
// points at the real text backend; layout never calls text directly.
Measure_Proc :: proc(text: string, font_size: Px, max_width: Px) -> Vec2

Layout_Proc :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
	pass: Layout_Pass, user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result

Layout_Pass :: enum { Width, Height, Place }
Space :: struct { avail: Vec2, forced: Vec2, has_forced_x: bool, has_forced_y: bool }
Layout_Result :: struct { size: Vec2, content: Vec2 }

// Draw_Proc runs during the walk for custom_draw nodes. `bounds` is in
// node-local px ({0, 0, w, h}) matching all ui.dl_* primitives; screen-space
// target coordinates are available on `dl.rect` when needed (e.g. Clip_Path).
Draw_Proc :: proc(dl: ^Draw_List, bounds: Rect, user: rawptr)

Error :: enum {
	None,
	Unbalanced,
	Duplicate_Key,
	Layout_Contract,
	Row_Count, // vlist emitted-count mismatch
	No_Font,
	Arena,
	Duplicate_Subsurface,
}

// MAX_POINTERS bounds the zero-allocation active-pointer table.
MAX_POINTERS :: 8

// Context_Extension_Slot is one opaque frame-local extension value. The core
// stores it without interpreting it; widgets use it for their own frame-local
// scope stacks. Cleared at begin_frame.
Context_Extension_Slot :: struct {
	id:  u64,
	ptr: rawptr,
}

// Pointer_Slot is one active pointer in the primary/secondary table.
Pointer_Slot :: struct {
	id:        u32,
	kind:      Pointer_Kind,
	pos:       Vec2,
	start_pos: Vec2,
	pressure:  f32,
	active:    bool,
}

// One window's worth of library state. Allocated by the shell/host;
// passed across the hot-reload boundary in host memory.
Context :: struct {
	// frame trees (double-buffered)
	trees:    [2]Frame_Tree,
	cur:      int, // 0/1 index into trees

	// frame-reset scratch arena (per-frame temporaries, zero steady-state alloc)
	frame_scratch: mem.Dynamic_Arena,
	key_saves: [dynamic]u64, // push_key saved scopes (structural per frame)

	// open-container stack (the only stack apps interact with)
	open: [dynamic]i32,
	open_last: [dynamic]i32, // last child per open frame, for append linking

	// key map (global per Context, generation-stamped)
	keymap: []Key_Entry,
	keymap_cap_pow2: int,
	keymap_used: u64, // live entries (O(1) growth check)

	// frame parameters (set by begin_frame; readable by apps)
	mouse:        Vec2,
	now_ms:       i64,
	scale:        f32, // DPI/UI scale factor (px / dp); normalized > 0 by init & begin_frame
	motion_scale: f32, // 1 = normal speed, <= 0 = animations disabled
	mods:         u32,
	avail:    Vec2,
	safe_insets: Insets,

	// injected text measurement (mock in tests, real text backend in hosts)
	measure_proc: Measure_Proc,
	measure_font_size: Px,

	// custom layout solver state
	layout_phase:        Layout_Phase,
	layout_active_node:  i32,
	layout_active_pass:  Layout_Pass,
	layout_active_kids:  []i32,
	layout_lctx:         ^Layout_Ctx,
	layout_depth:        [dynamic]i32,
	layout_memo:         [dynamic]Layout_Memo,
	layout_forced:       [dynamic]Layout_Forced,
	layout_placed:       [dynamic]bool,

	// error bind: first error of the frame wins, surfaced at end_frame
	first_error: Error,
	first_error_loc: runtime.Source_Code_Location,
	dup_count: u32,
	dup_first_loc: runtime.Source_Code_Location,
	dup_first_key: u64,

	// semantic stream: declarations live on the frame
	// tree; walk fills these capacity-retained streams
	sem_anon_ignored: u32,
	sem_anon_first_loc: runtime.Source_Code_Location,
	sem_anon_loc_set: bool,
	sem_entries: [dynamic]Sem_Entry,
	sem_strings: [dynamic]u8,
	sem_rects: [dynamic]Rect,
	sem_actions: [dynamic]Sem_Action,
	sem_stack: [dynamic]Sem_Stack_Entry,

	// watermarks (always compiled; asserted by the zero-alloc gate)
	alloc_count: u64,
	peak_nodes: i32,

	// open-frame saved ambient state lives on the stack entries below
	frame_stack: [dynamic]Open_Frame,
	build_index: u64,
	in_frame:    bool,

	// Opaque host/app context pointer (chiib:app sets this before build);
	// never interpreted by ui and not owned by the Context.
	host: rawptr,



	// --- interaction state ---
	events:            [dynamic]Event,
	event_text_alloc:  mem.Allocator, // allocator for owned event text copies
	pointer_history:   [dynamic]Pointer_Sample, // coalesced pointer samples
	next_seq:          u32,
	frame_no:          u64,
	decl_counter:      u64,
	ix:                [dynamic]Ix_State,

	claimant_key:      u64,
	claimant_seq:      u32,
	claimant_node_prev: i32,
	claimant_pos:      Vec2,
	claimant_button:   Button,
	claimant_mods:     u32,
	grab_active:       bool,
	grab_dragged:      bool, // movement passed the drag slop
	grab_drag_started: bool, // grab_dragged transitioned false->true this frame
	grab_origin:       Vec2,
	grab_pos:          Vec2,
	grab_pointer_kind: Pointer_Kind,
	press_pointer_kind: Pointer_Kind,
	pointer_cancel_this_frame: bool,
	hover_cleared:     bool, // no sticky hover after touch lift / pointer leave
	pointer_hovered:   bool, // previous/current hover for cancel wake decision
	back_progress:     f32, // latest predictive-back progress 0..1
	back_active:       bool, // predictive-back gesture active
	released_this_frame: bool,
	release_seq:       u32,
	release_pos:       Vec2,
	last_release_seq:  u32,
	// Multi-pointer table, primary pointer identity, and touch gestures.
	// long-press / tap-to-halt / multi-touch click suppression.
	pointers:               [MAX_POINTERS]Pointer_Slot,
	primary_pointer_id:     u32,
	primary_pointer_active: bool,
	grab_suppressed_click:  bool,

	focus_id:           u64,  // pending (build-time; arbitrated at end_frame)
	focus_id_prev:      u64,  // last arbitrated
	focus_visible:      bool, // pending :focus-visible (true for keyboard/a11y focus, false for pointer click)
	focus_visible_prev: bool, // last arbitrated :focus-visible
	focus_active_last:  bool,
	focus_written:     bool,
	focus_write_decl:  u64,

	// frame-local opaque extensions (widgets style scopes); reset per frame
	extensions:        [dynamic]Context_Extension_Slot,

	// build-time input suppression stack (push_inert / pop_inert)
	inert:               Input_Channels,
	inert_depth:         i32,
	inert_overflow:      i32,
	inert_stack:         [8]Input_Channels,
	// build-time semantic suppression stack (push_sem_hidden / pop_sem_hidden)
	sem_hidden:          bool,
	sem_hidden_depth:    i32,
	sem_hidden_overflow: i32,
	sem_hidden_stack:    [8]bool,
	// build-time tab-order suppression stack (push_tab_skip / pop_tab_skip)
	tab_skip:            bool,
	tab_skip_depth:      i32,
	tab_skip_overflow:   i32,
	tab_skip_stack:      [8]bool,
	// build-time tab-order priority stack (push_tab_order / pop_tab_order)
	tab_order:           i32,
	tab_order_depth:     i32,
	tab_order_overflow:  i32,
	tab_order_stack:     [8]i32,
	top_alpha:           f32,
	top_alpha_depth:   i32,
	top_alpha_overflow: i32,
	top_alpha_stack:   [4]f32,

	ime_key:           u64,
	ime_press_claim_key: u64,
	ime_press_claim_seq: u32,
	ime_restore_claim_key: u64,
	ime_unfocus_frame: u64, // build_index of the last unfocus
	ime_caret:         Rect,
	ime_caret_req_key: u64,
	ime_caret_req:     Rect,
	ime_preedit_text:  [dynamic]u8, // current platform preedit (owned)
	ime_preedit_begin: i32, // byte offset within ime_preedit_text (<0 = hidden)
	ime_preedit_end:   i32, // target clause end (begin == end = point/no clause)

	// real text backend (nil = mock measure_proc fallback, tests)
	text_cache:        ^t.Cache,
	default_font:      t.Font_Id, // ambient root font when Options.font == FONT_NONE

	// walk wire output + walk scratch (capacity-retained)
	cmds:             r.CmdList,
	walk_alpha:       [dynamic]f32,
	walk_clip:        [dynamic]i32,
	walk_outer_clip:  [dynamic]i32, // pre-own-clip: node's own shadow/decor uses this
	walk_xform:       [dynamic]r.Xform,
	walk_order:       [dynamic]i32,
	walk_frames:      [dynamic]Walk_Frame,
	xform_intern:     []i32, // open-addressing xform dedupe table (idx+1)
	xform_overflow:   u64, // watermark: transforms degraded past the cap
	glyph_dropped:    u64, // watermark: glyphs skipped on atlas exhaustion
	last_resolved_alpha: f32, // declaration-order alpha diff baseline
	anims:            [dynamic]Anim_Entry_Ex,
	anim_table:       []i32,
	springs:          [dynamic]Spring_Entry_Ex,
	spring_table:     []i32, // open-addressing anim index table (idx+1)
	ix_table:         []i32, // open-addressing ix index table (idx+1)
	clipboard:        [dynamic]u8,
	primary:          [dynamic]u8, // primary selection (process-local)
	clipboard_dirty:  bool, // one-shot: clipboard_set ran since last publish
	clipboard_paste_req: bool, // a widget asked the shell to read the clipboard
	primary_paste_req: bool,
	scroll_panels:    [dynamic]Scroll_Panel_Reg,
	mask_buf:         [dynamic]u8, // password mask scratch (build-time only)
	dt_ms:            i64,
	last_now_ms:      i64,
	wake_at_ms:       i64, // -1 = none
	cursor_shape:           Cursor_Shape,
	cursor_requested:       bool,
	pointer_lock_requested: bool,
	pointer_locked:         bool,
	pointer_rel_delta:      Vec2,
	tex_stale_count:  u64, // watermark: stale texture generations skipped
	// selection groups + areas
	select_group:     u32, // running group scalar; labels snapshot it
	area:             Area_State,
	area_spans_rec:   [dynamic][2]i32, // (node, end) per closed area, close order
	caret_blink_stamp: i64, // last caret_blink_restart (now_ms domain)
	drop_hover: u64, // accepted drop-target key under an incoming drag (0 = none)
	drag_start_token: u64, // token from drag_source, consumed by take_drag_start
	drag_start_pending: bool, // drag_source started this frame
	drag_consumed_key: u64, // this frame's drag_consume claimant (areas)
	press_this_frame: bool, // a Press resolved at this begin_frame
	press_count_this: u32, // click count of that press (1/2/3+ by timing)
	press_ms_last:    i64, // now_ms of the previous press (count clock)
	mouse_down:       bit_set[Button], // buttons currently held (all presses)
	press_pos:        Vec2, // latest press position this frame
	press_button:     Button,
	press_mods:       u32,
	last_click_ms:    i64,
	last_click_pos:   Vec2,
	last_click_button: Button,
	click_count:      u32,
	has_last_click:   bool,
	regions_prev:     [dynamic]Signal_Region,
	regions_building: [dynamic]Signal_Region,
	hover_top_valid:  bool,
	hover_top_node:   i32,
	hover_top_pos:    Vec2,

	// dev diagnostics & profiling state (unconditional fields for fixed hot ABI;
	// writes compile out when CHIIB_INSPECT is false)
	inspect_enabled:    bool,
	profile_enabled:    bool,
	profile_start_tick: time.Tick,
	profile_pause_us:   u32,
	profile_stack:      [dynamic]i32,
	pass_timings:       Pass_Timings_Us,
	last_pass_timings:  Pass_Timings_Us, // completed previous frame (for remote/paused readers)

	// Optional OS-agnostic external trace sink (e.g. Android ATrace / Perfetto).
	// Active even when CHIIB_INSPECT is false; single nil-pointer check when unset.
	trace_begin: proc(name: string, user: rawptr),
	trace_end:   proc(user: rawptr),
	trace_user:  rawptr,
}

Open_Frame :: struct {
	node:          i32,
	container_idx: i32,
	parent_key:    u64,
	// running scope state for subsequently declared children of this
	// frame; inherited from the parent frame at open, expires at end()
	alpha:       f32,
	base_alpha:  f32, // this node's own resolved alpha (at its declaration)
	disabled:    bool,
	// push/pop restore stacks (inline; pushes past depth 4 per container
	// are clamped + error-bound, never silent). Alpha and disabled pop
	// independently: pop_alpha never touches disabled and vice versa.
	alpha_depth: i32,
	dis_depth:   i32,
	alpha_overflow: i32, // saturated pushes past depth 4 (paired pops)
	dis_overflow:   i32,
	scope_alpha: [4]f32,
	scope_dis:   [4]bool,
	// selection group rides Context.select_group, saved/restored here
	saved_select_group: u32,
	// composable key scope: nearest keyed ancestor (updated by push_key)
	key_scope: u64,
	saved_key_saves: int,
	// resolved ambient text style for descendants
	font:       t.Font_Id,
	font_size:  Px,
	text_color: Packed_Color,
}

Key_Entry :: struct #align(8) {
	key:     u64,
	prev_idx: i32,
	cur_idx: i32,
	gen_cur: u32,
	gen_prev: u32,
	_:       u32,
}

// begin_frame swaps the double buffer, resets the new current, and
// stamps frame parameters. now_ms/scale are mandatory (asserted in dev).
begin_frame :: proc(ctx: ^Context, avail_size: Vec2, scale: f32, now_ms: i64) {
	ctx.cur = 1 - ctx.cur
	reset_tree(&ctx.trees[ctx.cur])
	profile_frame_reset(ctx)
	if ctx.frame_scratch.block_allocator.procedure != nil {
		mem.dynamic_arena_reset(&ctx.frame_scratch)
	}
	clear(&ctx.open)
	clear(&ctx.open_last)
	clear(&ctx.frame_stack)
	clear(&ctx.key_saves)
	ctx.select_group = 0
	ctx.avail = avail_size
	ctx.scale = scale > 0 ? scale : 1.0
	ctx.now_ms = now_ms
	ctx.first_error = .None
	ctx.first_error_loc = {}
	ctx.dup_count = 0
	ctx.dup_first_loc = {}
	ctx.dup_first_key = 0
	ctx.sem_anon_ignored = 0
	ctx.sem_anon_first_loc = {}
	ctx.sem_anon_loc_set = false
	ctx.build_index += 1
	ctx.in_frame = true
	ctx.released_this_frame = false
	ctx.grab_drag_started = false
	ctx.focus_written = false
	ctx.inert = {}
	ctx.inert_depth = 0
	ctx.inert_overflow = 0
	ctx.sem_hidden = false
	ctx.sem_hidden_depth = 0
	ctx.sem_hidden_overflow = 0
	ctx.tab_skip = false
	ctx.tab_skip_depth = 0
	ctx.tab_skip_overflow = 0
	ctx.tab_order = 0
	ctx.tab_order_depth = 0
	ctx.tab_order_overflow = 0
	ctx.top_alpha = 1.0
	ctx.top_alpha_depth = 0
	ctx.top_alpha_overflow = 0
	ctx.last_resolved_alpha = 1.0
	clear(&ctx.extensions)
	{
		old := ctx.regions_prev
		ctx.regions_prev = ctx.regions_building
		ctx.regions_building = old
		clear(&ctx.regions_building)
	}
	ctx.hover_top_valid = false
	ctx.hover_top_node = -1
	// dt: 0 first frame and after idle gaps >250ms (idle rule);
	// active frames clamp to 50ms max step.
	if ctx.frame_no == 0 {
		ctx.dt_ms = 0
	} else {
		gap := now_ms - ctx.last_now_ms
		if gap < 0 { gap = 0 }
		if gap > 250 {
			gap = 0
		} else if gap > 50 {
			gap = 50
		}
		ctx.dt_ms = gap
	}
	ctx.frame_no += 1
	ctx.last_now_ms = now_ms
	ctx.wake_at_ms = -1
	ctx.cursor_requested = false
	ctx.pointer_lock_requested = false
	ctx.pointer_rel_delta = {}
	ctx.drag_consumed_key = 0
	ctx.drag_start_pending = false
	ctx.drag_start_token = 0
	ctx.clipboard_paste_req = false
	ctx.primary_paste_req = false
	ctx.press_this_frame = false
	ctx.press_count_this = 0
	ctx.pointer_cancel_this_frame = false
	ctx.press_pointer_kind = .Mouse
	pointer_history_cleanup(ctx)
	ctx.area.handled_press = false
	clear(&ctx.area_spans_rec)
	clear(&ctx.scroll_panels)
	anim_sweep_forgotten(ctx)
	ctx.ime_press_claim_key = 0
	ctx.ime_press_claim_seq = 0
	ctx.ime_restore_claim_key = 0
	ctx.ime_caret_req_key = 0
	apply_ime_preedit_events(ctx)
	ctx.layout_phase = .Idle
	ctx.layout_active_node = -1
	ctx.layout_active_pass = .Width
	ctx.layout_active_kids = nil
	ctx.layout_lctx = nil
	keymap_advance(ctx)
	// central claimant resolution + framework tab navigation run
	// against the previous buffer, before any widget code
	ctx.focus_id = ctx.focus_id_prev
	ctx.focus_visible = ctx.focus_visible_prev
	// programmatic semantic actions consume the previous walk's entries
	// (Press synthesizes events) before claimant resolution runs
	apply_sem_actions(ctx)
	clear(&ctx.sem_entries)
	clear(&ctx.sem_strings)
	clear(&ctx.sem_rects)
	// previous frame's wire list is consumed by now (slot contract):
	// callers must finish with the list before the next begin_frame
	r.cmdlist_reset(&ctx.cmds)
	resolve_claimants(ctx)
	consume_tab_navigation(ctx)
	ix_sweep_forgotten(ctx)
}

cur_tree :: proc(ctx: ^Context) -> ^Frame_Tree { return &ctx.trees[ctx.cur] }
prev_tree :: proc(ctx: ^Context) -> ^Frame_Tree { return &ctx.trees[1 - ctx.cur] }

// default_measure is the safe mock used when a context has no host
// measure proc (ui.init installs it).
default_measure :: proc(text: string, font_size: Px, max_width: Px) -> Vec2 {
	w := Px(f32(len(text)) * f32(font_size) * 0.5)
	h := Px(f32(font_size) * 1.25)
	if max_width > 0 && w > max_width && max_width >= font_size {
		lines := max(int(w / max_width) + 1, 1)
		return {max_width, Px(f32(lines) * f32(h))}
	}
	return {w, h}
}

// init prepares a Context with safe defaults and an empty key map.
init :: proc(ctx: ^Context, allocator := context.allocator) {
	ctx.measure_proc = default_measure
	if ctx.measure_font_size <= 0 { ctx.measure_font_size = 16 }
	ctx.scale = 1.0
	ctx.motion_scale = 1.0
	mem.dynamic_arena_init(&ctx.frame_scratch, allocator)
	keymap_init(ctx)
}

// set_motion_scale sets the animation duration multiplier; negative and NaN
// values clamp to 0 (animations snap immediately and never wake).
set_motion_scale :: proc(ctx: ^Context, scale: f32) {
	if ctx == nil { return }
	s := scale
	if !(s > 0) { s = 0 }
	ctx.motion_scale = s
}

// effective_motion_scale returns the animation duration multiplier currently
// applied to `ctx` (0 = animations disabled).
effective_motion_scale :: proc(ctx: ^Context) -> f32 {
	if ctx == nil { return 0 }
	return ctx.motion_scale
}

// context_ext_get returns the opaque frame-local extension stored under id
// (nil when absent).
context_ext_get :: proc(ctx: ^Context, id: u64) -> rawptr {
	if ctx == nil || id == 0 { return nil }
	for s in ctx.extensions {
		if s.id == id { return s.ptr }
	}
	return nil
}

// context_ext_set stores an opaque frame-local extension under id. id must be
// nonzero; the table is cleared at begin_frame and does not own the pointer.
context_ext_set :: proc(ctx: ^Context, id: u64, ptr: rawptr) {
	if ctx == nil || id == 0 { return }
	for i in 0..<len(ctx.extensions) {
		if ctx.extensions[i].id == id {
			ctx.extensions[i].ptr = ptr
			return
		}
	}
	append(&ctx.extensions, Context_Extension_Slot{id = id, ptr = ptr})
}

// frame_allocator returns the frame-reset scratch allocator owned by
// the context (valid until the next begin_frame).
frame_allocator :: proc(ctx: ^Context) -> mem.Allocator {
	if ctx.frame_scratch.block_allocator.procedure == nil {
		mem.dynamic_arena_init(&ctx.frame_scratch, context.allocator)
	}
	return mem.dynamic_arena_allocator(&ctx.frame_scratch)
}

record_error :: proc(ctx: ^Context, e: Error, loc := #caller_location) {
	if ctx.first_error == .None {
		ctx.first_error = e
		ctx.first_error_loc = loc
	}
}

// key_of derives a child key from a parent key + seed value (FNV-1a mix).
key_of :: proc(parent_key: u64, seed: u64) -> u64 {
	h := parent_key ~ (seed * 0x9E3779B97F4A7C15)
	h ~= h >> 29
	h *= 0xBF58476D1CE4E5B9
	h ~= h >> 32
	if h == 0 { h = 0x9E3779B97F4A7C15 }
	return h
}

current_key_scope :: proc(ctx: ^Context) -> u64 {
	if len(ctx.frame_stack) == 0 { return 0 }
	return ctx.frame_stack[len(ctx.frame_stack)-1].key_scope
}

// frame_arena_used_bytes reports the scratch-arena bytes allocated by
// the current frame. The arena only resets at begin_frame, so this is
// also the frame's peak transient footprint.
frame_arena_used_bytes :: proc(ctx: ^Context) -> int {
	a := &ctx.frame_scratch
	if a.block_allocator.procedure == nil { return 0 }
	used := len(a.used_blocks) * a.block_size
	if a.current_block != nil { used += a.block_size - a.bytes_left }
	used += len(a.out_band_allocations) * a.out_band_size
	return used
}

// KEY_HASH_MASK keeps derived keys exactly representable as Luau/IEEE-754
// doubles, so numeric keys round-trip losslessly through dynamic-language
// bindings while retaining 53 bits of hash entropy.
KEY_HASH_MASK :: u64(0x001F_FFFF_FFFF_FFFF)

// key_from derives a key from an explicit base and string segments.
// A 0xFF separator after each segment makes ("a", "bc") distinct from
// ("ab", "c"). Results are masked to 53 bits (KEY_HASH_MASK) for exact
// round-tripping through Lua numbers.
key_from :: proc(base: u64, parts: ..string) -> u64 {
	h := base ~ 0xCBF29CE484222325
	for p in parts {
		for i in 0..<len(p) {
			h ~= u64(p[i])
			h *= 0x100000001B3
		}
		h ~= 0xFF
		h *= 0x100000001B3
	}
	h ~= h >> 29
	h *= 0xBF58476D1CE4E5B9
	h ~= h >> 32
	h &= KEY_HASH_MASK
	if h == 0 { h = 0x9E3779B97F4A7C15 & KEY_HASH_MASK }
	return h
}

// key_from_i derives a key from base, name, and a canonical decimal index.
key_from_i :: proc(base: u64, name: string, index: u64) -> u64 {
	buf: [24]u8
	v := index
	n := 0
	if v == 0 {
		buf[0] = '0'
		n = 1
	} else {
		tmp: [24]u8
		tn := 0
		for v > 0 {
			tmp[tn] = u8('0' + v % 10)
			tn += 1
			v /= 10
		}
		for i in 0..<tn { buf[i] = tmp[tn-1-i] }
		n = tn
	}
	return key_from(base, name, string(buf[:n]))
}

// key derives a key from the active key scope and name segments.
key :: proc(ctx: ^Context, parts: ..string) -> u64 {
	return key_from(current_key_scope(ctx), ..parts)
}

// key_i derives a key from the active key scope, a name, and an index.
key_i :: proc(ctx: ^Context, name: string, index: u64) -> u64 {
	return key_from_i(current_key_scope(ctx), name, index)
}

// push_key sets a derived scope for subsequently declared boxes in the
// open container; expires at end() or pop_key().
push_key :: proc(ctx: ^Context, parts: ..string) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	append(&ctx.key_saves, f.key_scope)
	f.key_scope = key_from(f.key_scope, ..parts)
}

// push_key_i is push_key with a numeric index segment.
push_key_i :: proc(ctx: ^Context, name: string, index: u64) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	append(&ctx.key_saves, f.key_scope)
	f.key_scope = key_from_i(f.key_scope, name, index)
}

// pop_key restores the scope saved by the matching push_key.
pop_key :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	if len(ctx.key_saves) <= f.saved_key_saves {
		record_error(ctx, .Unbalanced)
		return
	}
	f.key_scope = pop(&ctx.key_saves)
}


// key_scope pushes a derived key scope for lexical block lifetime.
@(deferred_in=key_scope_end)
key_scope :: proc(ctx: ^Context, parts: ..string) -> bool {
	push_key(ctx, ..parts)
	return true
}

key_scope_end :: proc(ctx: ^Context, _: ..string) { pop_key(ctx) }

// key_scope_i pushes a numeric-indexed key scope for lexical block lifetime.
@(deferred_in=key_scope_i_end)
key_scope_i :: proc(ctx: ^Context, name: string, index: u64) -> bool {
	push_key_i(ctx, name, index)
	return true
}

key_scope_i_end :: proc(ctx: ^Context, _: string, _: u64) { pop_key(ctx) }

// destroy_context frees all Context-owned dynamics (shutdown only).
// The text cache, if attached, is host-owned and not freed here.
destroy_context :: proc(ctx: ^Context) {
	for &tr in ctx.trees {
		delete(tr.nodes); delete(tr.bgs); delete(tr.decl); delete(tr.rects)
		delete(tr.sizes); delete(tr.content); delete(tr.ends); delete(tr.zs)
		delete(tr.extras); delete(tr.layouts); delete(tr.alpha_changes); delete(tr.tab_indices)
		delete(tr.walk_decor); delete(tr.pos_decor); delete(tr.containers); delete(tr.kid_scratch)
		delete(tr.path_pts); delete(tr.path_starts)
		delete(tr.text_spans); delete(tr.text_styles); delete(tr.text_marks); delete(tr.text_bytes)
		delete(tr.effects); delete(tr.grad_stops); delete(tr.custom_bytes)
		delete(tr.sem_decls); delete(tr.sem_bytes); delete(tr.subsurfaces)
		delete(tr.inline_frags)
		delete(tr.inline_ellipses)
		delete(tr.debug_nodes)
		delete(tr.profile_spans)
	}
	delete(ctx.profile_stack)
	delete(ctx.open); delete(ctx.open_last); delete(ctx.frame_stack); delete(ctx.key_saves); delete(ctx.extensions)
	for i in 0..<len(ctx.events) { free_owned_event_text(ctx, &ctx.events[i]) }
	delete(ctx.events); delete(ctx.pointer_history); delete(ctx.ix); delete(ctx.ix_table); delete(ctx.anims); delete(ctx.anim_table); delete(ctx.springs); delete(ctx.spring_table); delete(ctx.clipboard); delete(ctx.primary); delete(ctx.mask_buf); delete(ctx.scroll_panels); delete(ctx.ime_preedit_text)
	delete(ctx.regions_prev); delete(ctx.regions_building)
	delete(ctx.area_spans_rec); delete(ctx.area.text)
	delete(ctx.walk_alpha); delete(ctx.walk_clip); delete(ctx.walk_outer_clip); delete(ctx.walk_xform); delete(ctx.walk_order); delete(ctx.walk_frames); delete(ctx.xform_intern)
	delete(ctx.sem_entries); delete(ctx.sem_strings); delete(ctx.sem_rects); delete(ctx.sem_actions); delete(ctx.sem_stack)
	delete(ctx.layout_depth); delete(ctx.layout_memo); delete(ctx.layout_forced); delete(ctx.layout_placed)
	if ctx.keymap != nil { delete(ctx.keymap) }
	if ctx.frame_scratch.block_allocator.procedure != nil {
		mem.dynamic_arena_destroy(&ctx.frame_scratch)
	}
	r.cmdlist_free(&ctx.cmds)
}

// set_safe_insets records OS-reserved content insets in physical pixels
// (status bars, cutouts, navigation bars, live IME). Hosts call this before
// begin_frame (Bucket C lifecycle change); the UI stores the value.
set_safe_insets :: proc(ctx: ^Context, insets: Insets) {
	if ctx == nil { return }
	ctx.safe_insets = insets
}

// safe_insets returns the current OS-reserved content insets.
safe_insets :: proc(ctx: ^Context) -> Insets {
	if ctx == nil { return {} }
	return ctx.safe_insets
}

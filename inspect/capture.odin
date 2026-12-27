package inspect

// Strict-O(1) circular wrap-around LZ4-compressed frame & thumbnail capture
// rings and pointer-free binary frame serialization
// (docs/design/plan-diagnostics-inspector.md §§5, 5.1, 5.4).

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"
import sh "chiib:shell"

// Capture_Event_Flag summarizes discrete input events per slot so the timeline
// renders event ticks and jumps Prev/Next Event without decompressing blobs.
Capture_Event_Flag :: enum u8 {
	Has_Press,
	Has_Key,
	Has_Wheel,
	Has_Text,
}

// Capture_Thumb_Config configures opt-out keyframe thumbnail capture.
Capture_Thumb_Config :: struct {
	disabled:    bool, // false = capture keyframe thumbnails when capture is on
	every_ms:    i64,  // 0 = default 250; negative = no timed keyframes
	skip_events: bool, // false = also keyframe frames with discrete events
	max_side_px: i32,  // 0 = default 160 (preserve aspect, min 32)
	max_bytes:   int,  // 0 = default 4 MB separate thumbnail ceiling
}

// Capture_Config configures opt-in compressed frame capture.
Capture_Config :: struct {
	enabled:   bool, // false = capture OFF by default (zero ring memory until enabled)
	max_bytes: int,  // 0 -> default 32 MB hard ceiling
	window_ms: i64,  // 0 -> default 30_000 (30s; negative = bounded only by max_bytes)
	thumbs:    Capture_Thumb_Config,
}

// Capture_Slot_Meta is stored uncompressed per captured frame for O(1) timeline drawing.
Capture_Slot_Meta :: struct {
	frame_seq:   u64,
	now_ms:      i64,
	frame_dt_ms: f32,
	timings:     ui.Pass_Timings_Us,
	arena:       ui.Arena_Stats,
	wake:        ui.Wake_Reason,
	event_flags: bit_set[Capture_Event_Flag; u8],
	blob_off:    u32,
	blob_len:    u32,
	raw_len:     u32,
	has_thumb:   bool,
	thumb_w:     i32,
	thumb_h:     i32,
	thumb_off:   u32,
	thumb_len:   u32,
	thumb_raw:   u32,
}

// Decoded_Frame is a reusable buffer holding one decompressed frame for scrubbing/replay.
Decoded_Frame :: struct {
	frame_seq:       u64,
	now_ms:          i64,
	avail:           ui.Vec2,
	scale:           f32,
	wake:            ui.Wake_Reason,
	timings:         ui.Pass_Timings_Us,
	arena:           ui.Arena_Stats,
	focus_id:        u64,
	focus_id_prev:   u64,
	claimant_key:    u64,
	claimant_seq:    u32,
	alpha_atlas_gen: u64,
	color_atlas_gen: u64,
	glyphs_stale:    bool,
	tree:            ui.Frame_Tree,
	cmds:            r.CmdList,
	events:          [dynamic]ui.Event,
	pointer_history: [dynamic]ui.Pointer_Sample,
	state:           State_Snapshot,
	strings:         [dynamic]u8, // backing for rebased Event.text & Debug_Node_Info.loc.file_path
}

decoded_frame_destroy :: proc(d: ^Decoded_Frame) {
	if d == nil { return }
	tr := &d.tree
	delete(tr.nodes); delete(tr.bgs); delete(tr.decl); delete(tr.rects)
	delete(tr.sizes); delete(tr.content); delete(tr.ends); delete(tr.zs)
	delete(tr.walk_decor); delete(tr.pos_decor); delete(tr.containers)
	delete(tr.text_bytes); delete(tr.debug_nodes); delete(tr.profile_spans)
	r.cmdlist_free(&d.cmds)
	delete(d.events)
	delete(d.pointer_history)
	state_snapshot_destroy(&d.state)
	delete(d.strings)
	d^ = {}
}

// Circular_Byte_Ring is a strict-O(1) wrap-around byte ring (zero memmove).
Circular_Byte_Ring :: struct {
	buf:      []u8,
	tail_off: u32,
	wrap_end: u32, // high-water mark before last wrap (0 = no wrapped tail slack)
	used:     int,
}

// Frame_Capture owns the compressed frame ring, separate thumbnail ring, and
// preallocated encode/compress/decode scratch buffers.
Frame_Capture :: struct {
	allocator:       mem.Allocator,
	cfg:             Capture_Config,
	enabled:         bool,
	ring:            Circular_Byte_Ring,
	thumb_ring:      Circular_Byte_Ring,
	slots:           [dynamic]Capture_Slot_Meta, // oldest at [0], newest at [len-1]
	dropped_oversize: u64,
	thumb_skipped:   u64,
	last_thumb_ms:   i64,
	has_last_thumb:  bool,
	// Early event snapshot captured in on_frame_start before end_frame compaction:
	early_events:    [dynamic]ui.Event,
	early_hist:      [dynamic]ui.Pointer_Sample,
	early_text:      [dynamic]u8,
	early_flags:     bit_set[Capture_Event_Flag; u8],
	// Preallocated scratch (zero steady-state heap allocs after warm-up):
	raw_scratch:      [dynamic]u8,
	comp_scratch:     [dynamic]u8,
	decode_scratch:   [dynamic]u8,
	thumb_raw_buf:    [dynamic]u8,
	thumb_comp_buf:   [dynamic]u8,
	enc_dbg_scratch:  [dynamic]Enc_Debug_Node,
	enc_prof_scratch: [dynamic]Enc_Profile_Span,
	enc_evs_scratch:  [dynamic]Enc_Event,
	lz4:              LZ4_Scratch,
}

capture_ensure_ring :: proc(fc: ^Frame_Capture) {
	if fc == nil || len(fc.ring.buf) > 0 { return }
	al := fc.allocator
	if al.procedure == nil { al = context.allocator }
	cap_bytes := fc.cfg.max_bytes > 0 ? fc.cfg.max_bytes : 32 * 1024 * 1024
	fc.ring.buf = make([]u8, cap_bytes, al)
}

capture_set_enabled :: proc(fc: ^Frame_Capture, enabled: bool) {
	if fc == nil { return }
	fc.enabled = enabled
	if enabled {
		capture_ensure_ring(fc)
	}
}

capture_init :: proc(fc: ^Frame_Capture, cfg: Capture_Config = {}, allocator := context.allocator) {
	fc.allocator = allocator
	c := cfg
	if c.max_bytes <= 0 { c.max_bytes = 32 * 1024 * 1024 }
	if c.window_ms == 0 { c.window_ms = 30_000 }
	if c.thumbs.every_ms == 0 { c.thumbs.every_ms = 5_000 }
	if c.thumbs.max_side_px <= 0 { c.thumbs.max_side_px = 960 }
	if c.thumbs.max_bytes <= 0 { c.thumbs.max_bytes = 4 * 1024 * 1024 }
	fc.cfg = c
	fc.enabled = c.enabled
	// Lazy allocation: 0 bytes allocated until capture is enabled.
	if fc.enabled {
		capture_ensure_ring(fc)
	}
}

capture_destroy :: proc(fc: ^Frame_Capture) {
	if fc == nil { return }
	al := fc.allocator
	if al.procedure == nil { al = context.allocator }
	delete(fc.ring.buf, al)
	delete(fc.thumb_ring.buf, al)
	delete(fc.slots)
	delete(fc.early_events)
	delete(fc.early_hist)
	delete(fc.early_text)
	delete(fc.raw_scratch)
	delete(fc.comp_scratch)
	delete(fc.decode_scratch)
	delete(fc.thumb_raw_buf)
	delete(fc.thumb_comp_buf)
	delete(fc.enc_dbg_scratch)
	delete(fc.enc_prof_scratch)
	delete(fc.enc_evs_scratch)
	fc^ = {}
}

capture_clear :: proc(fc: ^Frame_Capture) {
	if fc == nil { return }
	clear(&fc.slots)
	fc.ring.tail_off = 0
	fc.ring.wrap_end = 0
	fc.ring.used = 0
	fc.thumb_ring.tail_off = 0
	fc.thumb_ring.wrap_end = 0
	fc.thumb_ring.used = 0
	fc.has_last_thumb = false
}

// capture_reconfigure updates the capture ring's byte ceiling and/or time window
// (clears existing slots only when the backing ring buffer is resized).
capture_reconfigure :: proc(fc: ^Frame_Capture, max_bytes: int, window_ms: i64) {
	if fc == nil { return }
	fc.cfg.window_ms = window_ms
	if max_bytes > 0 {
		fc.cfg.max_bytes = max_bytes
		if len(fc.ring.buf) > 0 && max_bytes != len(fc.ring.buf) {
			al := fc.allocator
			if al.procedure == nil { al = context.allocator }
			capture_clear(fc)
			delete(fc.ring.buf, al)
			fc.ring.buf = make([]u8, max_bytes, al)
		}
	}
}

// capture_snapshot_early_events snapshots `ctx.events` and `ctx.pointer_history`
// before `ui.end_frame` compacts/frees them.
capture_snapshot_early_events :: proc(fc: ^Frame_Capture, ctx: ^ui.Context) {
	if fc == nil || ctx == nil { return }
	clear(&fc.early_events)
	clear(&fc.early_hist)
	clear(&fc.early_text)
	fc.early_flags = {}
	for ev in ctx.events {
		e2 := ev
		if len(ev.text) > 0 {
			off := len(fc.early_text)
			for i in 0 ..< len(ev.text) { append(&fc.early_text, ev.text[i]) }
			// Temporarily pack (off, len) into text_owned=false header; encoder reads early_text.
			e2.text = ""
			e2.before_bytes = u32(off)
			e2.after_bytes = u32(len(ev.text))
		} else {
			e2.text = ""
		}
		if ev.hist_len > 0 && int(ev.hist_off) + int(ev.hist_len) <= len(ctx.pointer_history) {
			new_off := u32(len(fc.early_hist))
			append(&fc.early_hist, ..ctx.pointer_history[ev.hist_off : ev.hist_off + u32(ev.hist_len)])
			e2.hist_off = new_off
		} else {
			e2.hist_off = 0
			e2.hist_len = 0
		}
		e2.text_owned = false
		append(&fc.early_events, e2)
		#partial switch ev.kind {
		case .Press: fc.early_flags |= {.Has_Press}
		case .Key:   fc.early_flags |= {.Has_Key}
		case .Wheel: fc.early_flags |= {.Has_Wheel}
		case .Text:  fc.early_flags |= {.Has_Text}
		}
	}
}

// capture_should_request_thumb reports whether an upcoming app frame qualifies
// as a keyframe under `fc.cfg.thumbs`.
capture_should_request_thumb :: proc(fc: ^Frame_Capture, now_ms: i64) -> bool {
	if fc == nil || !fc.enabled || fc.cfg.thumbs.disabled || len(fc.thumb_ring.buf) == 0 { return false }
	if !fc.has_last_thumb { return true }
	if fc.cfg.thumbs.every_ms > 0 && (now_ms - fc.last_thumb_ms) >= fc.cfg.thumbs.every_ms {
		return true
	}
	if !fc.cfg.thumbs.skip_events && fc.early_flags != {} {
		return true
	}
	return false
}

// --- Binary serialization helpers (pointer-free) ----------------------------

CAPTURE_BLOB_MAGIC   :: u32(0x43484243) // "CHBC"
CAPTURE_BLOB_VERSION :: u32(1)

@(private = "file")
Blob_Header :: struct {
	magic:            u32,
	version:          u32,
	frame_seq:        u64,
	now_ms:           i64,
	avail:            ui.Vec2,
	scale:            f32,
	wake:             ui.Wake_Reason,
	timings:          ui.Pass_Timings_Us,
	arena:            ui.Arena_Stats,
	focus_id:         u64,
	focus_id_prev:    u64,
	claimant_key:     u64,
	claimant_seq:     u32,
	alpha_atlas_gen:  u64,
	color_atlas_gen:  u64,
	profile_overflow: u32,
	next_clip_gen:    u32,
	// Element counts:
	n_nodes, n_bgs, n_decl, n_rects, n_sizes, n_content, n_ends, n_zs: u32,
	n_walk_decor, n_pos_decor, n_containers, n_text_bytes: u32,
	n_debug_nodes, n_profile_spans: u32,
	n_cmds, n_clips, n_cmd_rects, n_glyphs, n_runs, n_images: u32,
	n_paths, n_path_pts, n_xforms, n_effects, n_grad_stops: u32,
	n_customs, n_custom_data, n_subsurfaces: u32,
	n_events, n_hist, n_state_nodes, n_state_strings, n_arena_strings: u32,
}

@(private = "file")
Enc_Debug_Node :: struct {
	node:     i32,
	name_off: i32,
	name_len: i32,
	file_off: i32,
	file_len: i32,
	line:     i32,
	column:   i32,
}

@(private = "file")
Enc_Profile_Span :: struct {
	parent:   i32,
	depth:    u16,
	pass:     ui.Profile_Pass,
	name_off: i32,
	name_len: i32,
	start_us: u32,
	dur_us:   u32,
	file_off: i32,
	file_len: i32,
	line:     i32,
}

@(private = "file")
Enc_Event :: struct {
	ev:       ui.Event,
	text_off: i32,
	text_len: i32,
}

@(private = "file")
buf_write_bytes :: proc(dst: ^[dynamic]u8, data: []u8) {
	if len(data) == 0 { return }
	append(dst, ..data)
}

@(private = "file")
buf_write_slice :: proc(dst: ^[dynamic]u8, s: []$T) {
	if len(s) == 0 { return }
	buf_write_bytes(dst, slice.to_bytes(s))
}

@(private = "file")
buf_read_slice :: proc(src: []u8, pos: ^int, count: u32, dst: ^[dynamic]$T) -> bool {
	clear(dst)
	if count == 0 { return true }
	nbytes := int(count) * size_of(T)
	if pos^ + nbytes > len(src) { return false }
	resize(dst, int(count))
	copy(slice.to_bytes(dst[:]), src[pos^ : pos^ + nbytes])
	pos^ += nbytes
	return true
}

@(private = "file")
arena_push_str :: proc(arena: ^[dynamic]u8, s: string) -> (i32, i32) {
	if len(s) == 0 { return -1, 0 }
	off := i32(len(arena))
	append(arena, ..transmute([]u8)s)
	return off, i32(len(s))
}

// capture_encode_frame encodes the pointer-free frame subset into `fc.raw_scratch`.
capture_encode_frame :: proc(
	fc: ^Frame_Capture,
	obs: sh.Frame_Observation,
	state: ^State_Snapshot,
	alpha_atlas_gen: u64 = 0,
	color_atlas_gen: u64 = 0,
) -> []u8 {
	clear(&fc.raw_scratch)
	ctx := obs.ctx
	tr := ui.cur_tree(ctx)
	cl := obs.cmds

	// Build temporary arena for debug/profile/event strings (reusing decode_scratch).
	str_arena := &fc.decode_scratch
	clear(str_arena)

	// Reuse persistent scratch arrays (zero temp_allocator growth per frame).
	clear(&fc.enc_dbg_scratch)
	last_fp := ""
	last_fo, last_fl := i32(-1), i32(0)
	for dn in tr.debug_nodes {
		nm := ui.debug_node_name(tr, dn)
		no, nl := arena_push_str(str_arena, nm)
		fo, fl := last_fo, last_fl
		if dn.loc.file_path != last_fp {
			last_fp = dn.loc.file_path
			fo, fl = arena_push_str(str_arena, last_fp)
			last_fo, last_fl = fo, fl
		}
		append(&fc.enc_dbg_scratch, Enc_Debug_Node{
			node = dn.node, name_off = no, name_len = nl,
			file_off = fo, file_len = fl, line = dn.loc.line, column = dn.loc.column,
		})
	}
	clear(&fc.enc_prof_scratch)
	for &sp in tr.profile_spans {
		nm := ui.profile_span_name(tr, &sp)
		no, nl := arena_push_str(str_arena, nm)
		fo, fl := last_fo, last_fl
		if sp.loc.file_path != last_fp {
			last_fp = sp.loc.file_path
			fo, fl = arena_push_str(str_arena, last_fp)
			last_fo, last_fl = fo, fl
		}
		append(&fc.enc_prof_scratch, Enc_Profile_Span{
			parent = sp.parent, depth = sp.depth, pass = sp.pass,
			name_off = no, name_len = nl, start_us = sp.start_us, dur_us = sp.dur_us,
			file_off = fo, file_len = fl, line = sp.loc.line,
		})
	}
	clear(&fc.enc_evs_scratch)
	for ev in fc.early_events {
		to, tl := i32(-1), i32(0)
		if ev.kind == .Text || ev.kind == .Ime_Preedit {
			if ev.after_bytes > 0 && int(ev.before_bytes) + int(ev.after_bytes) <= len(fc.early_text) {
				s := string(fc.early_text[ev.before_bytes : ev.before_bytes + ev.after_bytes])
				to, tl = arena_push_str(str_arena, s)
			}
		}
		clean := ev
		clean.text = ""
		clean.text_owned = false
		append(&fc.enc_evs_scratch, Enc_Event{ev = clean, text_off = to, text_len = tl})
	}
	enc_dbg := fc.enc_dbg_scratch[:]
	enc_prof := fc.enc_prof_scratch[:]
	enc_evs := fc.enc_evs_scratch[:]

	hdr := Blob_Header{
		magic            = CAPTURE_BLOB_MAGIC,
		version          = CAPTURE_BLOB_VERSION,
		frame_seq        = obs.frame_seq,
		now_ms           = obs.now_ms,
		avail            = ctx.avail,
		scale            = obs.scale,
		wake             = obs.wake,
		timings          = obs.timings,
		arena            = obs.arena,
		focus_id         = ctx.focus_id,
		focus_id_prev    = ctx.focus_id_prev,
		claimant_key     = ctx.claimant_key,
		claimant_seq     = ctx.claimant_seq,
		alpha_atlas_gen  = alpha_atlas_gen,
		color_atlas_gen  = color_atlas_gen,
		profile_overflow = tr.profile_overflow,
		next_clip_gen    = cl != nil ? cl.next_clip_gen : 0,
		n_nodes          = u32(len(tr.nodes)),
		n_bgs            = u32(len(tr.bgs)),
		n_decl           = u32(len(tr.decl)),
		n_rects          = u32(len(tr.rects)),
		n_sizes          = u32(len(tr.sizes)),
		n_content        = u32(len(tr.content)),
		n_ends           = u32(len(tr.ends)),
		n_zs             = u32(len(tr.zs)),
		n_walk_decor     = u32(len(tr.walk_decor)),
		n_pos_decor      = u32(len(tr.pos_decor)),
		n_containers     = u32(len(tr.containers)),
		n_text_bytes     = u32(len(tr.text_bytes)),
		n_debug_nodes    = u32(len(enc_dbg)),
		n_profile_spans  = u32(len(enc_prof)),
		n_cmds           = cl != nil ? u32(len(cl.cmds)) : 0,
		n_clips          = cl != nil ? u32(len(cl.clips)) : 0,
		n_cmd_rects      = cl != nil ? u32(len(cl.rects)) : 0,
		n_glyphs         = cl != nil ? u32(len(cl.glyphs)) : 0,
		n_runs           = cl != nil ? u32(len(cl.runs)) : 0,
		n_images         = cl != nil ? u32(len(cl.images)) : 0,
		n_paths          = cl != nil ? u32(len(cl.paths)) : 0,
		n_path_pts       = cl != nil ? u32(len(cl.path_pts)) : 0,
		n_xforms         = cl != nil ? u32(len(cl.xforms)) : 0,
		n_effects        = cl != nil ? u32(len(cl.effects)) : 0,
		n_grad_stops     = cl != nil ? u32(len(cl.grad_stops)) : 0,
		n_customs        = cl != nil ? u32(len(cl.customs)) : 0,
		n_custom_data    = cl != nil ? u32(len(cl.custom_data)) : 0,
		n_subsurfaces    = cl != nil ? u32(len(cl.subsurfaces)) : 0,
		n_events         = u32(len(enc_evs)),
		n_hist           = u32(len(fc.early_hist)),
		n_state_nodes    = state != nil ? u32(len(state.nodes)) : 0,
		n_state_strings  = state != nil ? u32(len(state.strings)) : 0,
		n_arena_strings  = u32(len(str_arena^)),
	}

	buf_write_bytes(&fc.raw_scratch, mem.ptr_to_bytes(&hdr))
	buf_write_slice(&fc.raw_scratch, tr.nodes[:])
	buf_write_slice(&fc.raw_scratch, tr.bgs[:])
	buf_write_slice(&fc.raw_scratch, tr.decl[:])
	buf_write_slice(&fc.raw_scratch, tr.rects[:])
	buf_write_slice(&fc.raw_scratch, tr.sizes[:])
	buf_write_slice(&fc.raw_scratch, tr.content[:])
	buf_write_slice(&fc.raw_scratch, tr.ends[:])
	buf_write_slice(&fc.raw_scratch, tr.zs[:])
	buf_write_slice(&fc.raw_scratch, tr.walk_decor[:])
	buf_write_slice(&fc.raw_scratch, tr.pos_decor[:])
	buf_write_slice(&fc.raw_scratch, tr.containers[:])
	buf_write_slice(&fc.raw_scratch, tr.text_bytes[:])
	buf_write_slice(&fc.raw_scratch, enc_dbg[:])
	buf_write_slice(&fc.raw_scratch, enc_prof[:])
	if cl != nil {
		buf_write_slice(&fc.raw_scratch, cl.cmds[:])
		buf_write_slice(&fc.raw_scratch, cl.clips[:])
		buf_write_slice(&fc.raw_scratch, cl.rects[:])
		buf_write_slice(&fc.raw_scratch, cl.glyphs[:])
		buf_write_slice(&fc.raw_scratch, cl.runs[:])
		buf_write_slice(&fc.raw_scratch, cl.images[:])
		buf_write_slice(&fc.raw_scratch, cl.paths[:])
		buf_write_slice(&fc.raw_scratch, cl.path_pts[:])
		buf_write_slice(&fc.raw_scratch, cl.xforms[:])
		buf_write_slice(&fc.raw_scratch, cl.effects[:])
		buf_write_slice(&fc.raw_scratch, cl.grad_stops[:])
		buf_write_slice(&fc.raw_scratch, cl.customs[:])
		buf_write_slice(&fc.raw_scratch, cl.custom_data[:])
		buf_write_slice(&fc.raw_scratch, cl.subsurfaces[:])
	}
	buf_write_slice(&fc.raw_scratch, enc_evs[:])
	buf_write_slice(&fc.raw_scratch, fc.early_hist[:])
	if state != nil {
		buf_write_slice(&fc.raw_scratch, state.nodes[:])
		buf_write_slice(&fc.raw_scratch, state.strings[:])
	}
	buf_write_slice(&fc.raw_scratch, str_arena[:])
	return fc.raw_scratch[:]
}

// --- Strict-O(1) circular ring allocation & eviction ------------------------

@(private = "file")
ranges_overlap :: proc(a_off, a_len, b_off, b_len: u32) -> bool {
	if a_len == 0 || b_len == 0 { return false }
	return a_off < b_off + b_len && b_off < a_off + a_len
}

// capture_push compresses and appends one frame to the circular ring.
// Returns true if stored (false if disabled or oversized > max_bytes).
capture_push :: proc(
	fc: ^Frame_Capture,
	obs: sh.Frame_Observation,
	state: ^State_Snapshot,
	alpha_atlas_gen: u64 = 0,
	color_atlas_gen: u64 = 0,
) -> bool {
	if fc == nil || !fc.enabled { return false }
	capture_ensure_ring(fc)
	if len(fc.ring.buf) == 0 { return false }

	raw := capture_encode_frame(fc, obs, state, alpha_atlas_gen, color_atlas_gen)
	bound := lz4_compress_bound(len(raw))
	if len(fc.comp_scratch) < bound { resize(&fc.comp_scratch, bound) }
	comp_len, ok := lz4_compress(raw, fc.comp_scratch[:bound], &fc.lz4)
	if !ok || comp_len > len(fc.ring.buf) {
		fc.dropped_oversize += 1
		return false
	}

	// Strict-O(1) circular wrap-to-0 (zero memmove).
	cap_u32 := u32(len(fc.ring.buf))
	need := u32(comp_len)
	if fc.ring.tail_off + need > cap_u32 {
		fc.ring.wrap_end = fc.ring.tail_off
		fc.ring.tail_off = 0
		// Evict any oldest slots sitting in the wrapped tail region >= wrap_end (none)
		// or overlapping [0 ..< need).
	}
	write_off := fc.ring.tail_off
	evict_n := 0
	for evict_n < len(fc.slots) {
		oldest := fc.slots[evict_n]
		overlaps := ranges_overlap(oldest.blob_off, oldest.blob_len, write_off, need)
		past_wrap := fc.ring.wrap_end > 0 && write_off == 0 && oldest.blob_off >= fc.ring.wrap_end
		expired := fc.cfg.window_ms > 0 && (obs.now_ms - oldest.now_ms) > fc.cfg.window_ms
		over_budget := fc.ring.used + comp_len > len(fc.ring.buf)
		if overlaps || past_wrap || expired || over_budget {
			fc.ring.used -= int(oldest.blob_len)
			if oldest.has_thumb {
				fc.thumb_ring.used -= int(oldest.thumb_len)
			}
			evict_n += 1
		} else {
			break
		}
	}
	if evict_n > 0 {
		remove_range(&fc.slots, 0, evict_n)
	}

	copy(fc.ring.buf[write_off : write_off + need], fc.comp_scratch[:comp_len])
	fc.ring.tail_off = write_off + need
	fc.ring.used += comp_len

	dt_ms: f32 = 0
	if len(fc.slots) > 0 {
		dt_ms = f32(max(obs.now_ms - fc.slots[len(fc.slots)-1].now_ms, 0))
	}
	append(&fc.slots, Capture_Slot_Meta{
		frame_seq   = obs.frame_seq,
		now_ms      = obs.now_ms,
		frame_dt_ms = dt_ms,
		timings     = obs.timings,
		arena       = obs.arena,
		wake        = obs.wake,
		event_flags = fc.early_flags,
		blob_off    = write_off,
		blob_len    = need,
		raw_len     = u32(len(raw)),
	})
	return true
}

// capture_attach_thumb LZ4-compresses `ready` into the separate circular
// thumbnail ring and links it to the matching slot by `ready.frame_seq`.
capture_attach_thumb :: proc(fc: ^Frame_Capture, ready: sh.Thumb_Ready) -> bool {
	if fc == nil || ready.desc.w <= 0 || ready.desc.h <= 0 || fc.cfg.thumbs.disabled {
		if fc != nil { fc.thumb_skipped += 1 }
		return false
	}
	if len(fc.thumb_ring.buf) == 0 {
		al := fc.allocator
		if al.procedure == nil { al = context.allocator }
		tcap := fc.cfg.thumbs.max_bytes > 0 ? fc.cfg.thumbs.max_bytes : 4 * 1024 * 1024
		fc.thumb_ring.buf = make([]u8, tcap, al)
	}
	slot_idx := -1
	for i := len(fc.slots) - 1; i >= 0; i -= 1 {
		if fc.slots[i].frame_seq == ready.frame_seq {
			slot_idx = i
			break
		}
	}
	if slot_idx < 0 { return false } // slot already evicted

	rgba8: []u8
	if ready.desc.format == .Rgba8_Srgb {
		rgba8 = ready.desc.pixels
	} else {
		// Fallback conversion if caller supplied Rgba32_Float.
		if ready.desc.format == .Rgba32_Float {
			f32s := slice.reinterpret([]f32, ready.desc.pixels)
			_, _, ok := sh.shell_downsample_rgba32f_to_srgb8(f32s, ready.desc.w, ready.desc.h, &fc.thumb_raw_buf, max(ready.desc.w, ready.desc.h))
			if !ok { fc.thumb_skipped += 1; return false }
			rgba8 = fc.thumb_raw_buf[:]
		} else {
			fc.thumb_skipped += 1
			return false
		}
	}

	bound := lz4_compress_bound(len(rgba8))
	if len(fc.thumb_comp_buf) < bound { resize(&fc.thumb_comp_buf, bound) }
	comp_len, ok := lz4_compress(rgba8, fc.thumb_comp_buf[:bound], &fc.lz4)
	if !ok || comp_len > len(fc.thumb_ring.buf) {
		fc.thumb_skipped += 1
		return false
	}

	cap_u32 := u32(len(fc.thumb_ring.buf))
	need := u32(comp_len)
	if fc.thumb_ring.tail_off + need > cap_u32 {
		fc.thumb_ring.wrap_end = fc.thumb_ring.tail_off
		fc.thumb_ring.tail_off = 0
	}
	write_off := fc.thumb_ring.tail_off

	// Clear thumb links on any older slots whose thumbnail bytes are overwritten or over budget.
	for &sl in fc.slots {
		if !sl.has_thumb { continue }
		overlaps := ranges_overlap(sl.thumb_off, sl.thumb_len, write_off, need)
		over_budget := fc.thumb_ring.used + comp_len > len(fc.thumb_ring.buf)
		if overlaps || over_budget {
			fc.thumb_ring.used -= int(sl.thumb_len)
			sl.has_thumb = false
			sl.thumb_off = 0
			sl.thumb_len = 0
			sl.thumb_raw = 0
		}
	}

	copy(fc.thumb_ring.buf[write_off : write_off + need], fc.thumb_comp_buf[:comp_len])
	fc.thumb_ring.tail_off = write_off + need
	fc.thumb_ring.used += comp_len

	sl := &fc.slots[slot_idx]
	sl.has_thumb = true
	sl.thumb_w = ready.desc.w
	sl.thumb_h = ready.desc.h
	sl.thumb_off = write_off
	sl.thumb_len = need
	sl.thumb_raw = u32(len(rgba8))
	fc.last_thumb_ms = sl.now_ms
	fc.has_last_thumb = true
	return true
}

// capture_decode_thumb decompresses slot `idx`'s thumbnail RGBA8 pixels into `out_rgba8`.
capture_decode_thumb :: proc(fc: ^Frame_Capture, idx: int, out_rgba8: ^[dynamic]u8) -> (w, h: i32, ok: bool) {
	if fc == nil || idx < 0 || idx >= len(fc.slots) { return 0, 0, false }
	sl := fc.slots[idx]
	if !sl.has_thumb || sl.thumb_raw == 0 { return 0, 0, false }
	resize(out_rgba8, int(sl.thumb_raw))
	src := fc.thumb_ring.buf[sl.thumb_off : sl.thumb_off + sl.thumb_len]
	written, dok := lz4_decompress(src, out_rgba8[:])
	if !dok || written != int(sl.thumb_raw) { return 0, 0, false }
	return sl.thumb_w, sl.thumb_h, true
}

// capture_decode_slot decompresses and decodes slot `idx` into `out` (reusing
// `out`'s backing arrays for zero steady-state allocations).
capture_decode_slot :: proc(
	fc: ^Frame_Capture,
	idx: int,
	out: ^Decoded_Frame,
	live_alpha_gen: u64 = 0,
	live_color_gen: u64 = 0,
) -> bool {
	if fc == nil || out == nil || idx < 0 || idx >= len(fc.slots) { return false }
	sl := fc.slots[idx]
	if int(sl.blob_off) + int(sl.blob_len) > len(fc.ring.buf) { return false }
	resize(&fc.decode_scratch, int(sl.raw_len))
	written, dok := lz4_decompress(fc.ring.buf[sl.blob_off : sl.blob_off + sl.blob_len], fc.decode_scratch[:])
	if !dok || written != int(sl.raw_len) { return false }

	raw := fc.decode_scratch[:written]
	if len(raw) < size_of(Blob_Header) { return false }
	hdr: Blob_Header
	mem.copy(&hdr, raw_data(raw), size_of(Blob_Header))
	if hdr.magic != CAPTURE_BLOB_MAGIC || hdr.version != CAPTURE_BLOB_VERSION { return false }

	pos := size_of(Blob_Header)
	out.frame_seq = hdr.frame_seq
	out.now_ms = hdr.now_ms
	out.avail = hdr.avail
	out.scale = hdr.scale
	out.wake = hdr.wake
	out.timings = hdr.timings
	out.arena = hdr.arena
	out.focus_id = hdr.focus_id
	out.focus_id_prev = hdr.focus_id_prev
	out.claimant_key = hdr.claimant_key
	out.claimant_seq = hdr.claimant_seq
	out.alpha_atlas_gen = hdr.alpha_atlas_gen
	out.color_atlas_gen = hdr.color_atlas_gen
	out.glyphs_stale = (live_alpha_gen != 0 && hdr.alpha_atlas_gen != live_alpha_gen) ||
		(live_color_gen != 0 && hdr.color_atlas_gen != live_color_gen)

	tr := &out.tree
	tr.profile_overflow = hdr.profile_overflow
	if !buf_read_slice(raw, &pos, hdr.n_nodes, &tr.nodes) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_bgs, &tr.bgs) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_decl, &tr.decl) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_rects, &tr.rects) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_sizes, &tr.sizes) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_content, &tr.content) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_ends, &tr.ends) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_zs, &tr.zs) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_walk_decor, &tr.walk_decor) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_pos_decor, &tr.pos_decor) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_containers, &tr.containers) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_text_bytes, &tr.text_bytes) { return false }

	if !buf_read_slice(raw, &pos, hdr.n_debug_nodes, &fc.enc_dbg_scratch) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_profile_spans, &fc.enc_prof_scratch) { return false }
	enc_dbg := fc.enc_dbg_scratch[:]
	enc_prof := fc.enc_prof_scratch[:]

	cl := &out.cmds
	cl.next_clip_gen = hdr.next_clip_gen
	if !buf_read_slice(raw, &pos, hdr.n_cmds, &cl.cmds) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_clips, &cl.clips) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_cmd_rects, &cl.rects) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_glyphs, &cl.glyphs) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_runs, &cl.runs) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_images, &cl.images) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_paths, &cl.paths) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_path_pts, &cl.path_pts) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_xforms, &cl.xforms) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_effects, &cl.effects) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_grad_stops, &cl.grad_stops) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_customs, &cl.customs) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_custom_data, &cl.custom_data) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_subsurfaces, &cl.subsurfaces) { return false }

	if !buf_read_slice(raw, &pos, hdr.n_events, &fc.enc_evs_scratch) { return false }
	enc_evs := fc.enc_evs_scratch[:]
	if !buf_read_slice(raw, &pos, hdr.n_hist, &out.pointer_history) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_state_nodes, &out.state.nodes) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_state_strings, &out.state.strings) { return false }
	if !buf_read_slice(raw, &pos, hdr.n_arena_strings, &out.strings) { return false }

	arena_slice :: proc(a: []u8, off, length: i32) -> string {
		if off < 0 || length <= 0 || int(off) + int(length) > len(a) { return "" }
		return string(a[off : off + length])
	}

	// Rebase debug_nodes & profile_spans against out.strings and tr.text_bytes.
	clear(&tr.debug_nodes)
	for dn in enc_dbg {
		nm := arena_slice(out.strings[:], dn.name_off, dn.name_len)
		fp := arena_slice(out.strings[:], dn.file_off, dn.file_len)
		append(&tr.debug_nodes, ui.Debug_Node_Info{
			node        = dn.node,
			static_name = nm,
			text_off    = -1,
			text_len    = 0,
			loc         = {file_path = fp, line = dn.line, column = dn.column},
		})
	}
	clear(&tr.profile_spans)
	for sp in enc_prof {
		nm := arena_slice(out.strings[:], sp.name_off, sp.name_len)
		fp := arena_slice(out.strings[:], sp.file_off, sp.file_len)
		noff := i32(-1)
		nlen := i32(0)
		if len(nm) > 0 {
			noff = i32(len(tr.text_bytes))
			nlen = i32(len(nm))
			for i in 0 ..< len(nm) { append(&tr.text_bytes, nm[i]) }
		}
		append(&tr.profile_spans, ui.Profile_Span{
			parent   = sp.parent,
			depth    = sp.depth,
			pass     = sp.pass,
			name_off = noff,
			name_len = nlen,
			start_us = sp.start_us,
			dur_us   = sp.dur_us,
			loc      = {file_path = fp, line = sp.line},
		})
	}

	clear(&out.events)
	for ee in enc_evs {
		ev := ee.ev
		if ee.text_len > 0 {
			ev.text = arena_slice(out.strings[:], ee.text_off, ee.text_len)
		}
		append(&out.events, ev)
	}
	return true
}

// capture_export_odin_test formats slots [lo..=hi] as a ready-to-paste headless
// `odin test` synthetic-input snippet into `allocator`.
capture_export_odin_test :: proc(fc: ^Frame_Capture, lo, hi: int, allocator := context.allocator) -> string {
	if fc == nil || len(fc.slots) == 0 { return "" }
	a := clamp(lo, 0, len(fc.slots) - 1)
	b := clamp(hi, a, len(fc.slots) - 1)
	sb := strings.builder_make(allocator)
	strings.write_string(&sb, "// Exported synthetic-input replay snippet\n")
	dec: Decoded_Frame
	defer decoded_frame_destroy(&dec)
	for i := a; i <= b; i += 1 {
		if !capture_decode_slot(fc, i, &dec) { continue }
		fmt.sbprintf(&sb, "// frame %d (now_ms=%d)\n", i, dec.now_ms)
		for ev in dec.events {
			fmt.sbprintf(&sb, "ui.push_event(&ctx, ui.Event{{kind = .%v, pos = {{%.1f, %.1f}}, button = .%v, code = .%v, mods = %d}})\n",
				ev.kind, f32(ev.pos.x), f32(ev.pos.y), ev.button, ev.code, ev.mods)
		}
		fmt.sbprintf(&sb, "ui.begin_frame(&ctx, {{%.1f, %.1f}}, %.2f, %d)\n", f32(dec.avail.x), f32(dec.avail.y), dec.scale, dec.now_ms)
		strings.write_string(&sb, "build(&ctx, &state)\n_ = ui.end_frame(&ctx)\n")
	}
	return strings.to_string(sb)
}

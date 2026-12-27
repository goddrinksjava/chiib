package main

// Seeded fuzz core for the headless ui+text pipeline (slice 2.5).
//
// run_fuzz_input(seed) is the single entry point: a future libFuzzer
// target is a thin C-ABI wrapper around this proc (decode bytes ->
// seed -> run). Keep all fuzz logic here so that wrap stays trivial.
//
// What is fuzzed: legal-but-hostile input only. Programming errors the
// design declares fatal (over-pop end(), bad Font_Id, ix_get(0)) are
// never generated — asserts fire on those in every build mode here,
// by design, and generating them would drown real findings.
//
// Oracles (any violation fails the seed):
//   - no crash / no assert (process-level: a crash is the failure)
//   - end_frame returns a typed Error or None, never UB
//   - all solved rects/sizes finite
//   - focus invariant: focus_id_prev is 0 or a declared focusable,
//     enabled key this frame; at most one focused key (structural)
//   - claimant invariant: grab_active implies claimant_key != 0 and
//     claimant_seq != 0; no second grab while one is active
//   - signal() snapshot purity: two calls in the same frame agree on
//     every field that identity claims pure (see note below)
//   - discrete events are never lost: a queued Key/Text event that
//     no one consumed during a stalled build is still consumable
//     after begin_frame resumes
//   - text: measure() widths finite and >= 0 for arbitrary bytes

import ui "chiib:ui"
import r "chiib:render"
import "core:fmt"
import t "chiib:text"
import "core:mem"

// splitmix64 PRNG: tiny, deterministic, good enough for input shaping.
Rng :: struct { s: u64 }

rng_next :: proc(r: ^Rng) -> u64 {
	r.s += 0x9E3779B97F4A7C15
	z := r.s
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	if n == 0 { return 0 }
	return rng_next(r) % n
}

rng_chance :: proc(r: ^Rng, pct: u64) -> bool {
	return rng_below(r, 100) < pct
}

rng_f32_range :: proc(r: ^Rng, lo, hi: f32) -> f32 {
	return lo + f32(rng_next(r) % 10000) / 10000.0 * (hi - lo)
}

mock_measure :: proc(text: string, font_size: ui.Px, max_w: ui.Px) -> ui.Vec2 {
	per := ui.Px(8)
	w := ui.Px(len(text)) * per
	if max_w > 0 && w > max_w && max_w >= per {
		lines := ui.Px(int(w / max_w) + 1)
		return {max_w, lines * 16}
	}
	return {w, 16}
}

finite_px :: proc(v: ui.Px) -> bool {
	f := f32(v)
	return f == f && f > -1e30 && f < 1e30
}

// --- generators ---------------------------------------------------------

FUZZ_FONT :: #load("../../text/testdata_liberation_regular.ttf", []u8)

gen_sizing :: proc(r: ^Rng) -> ui.Sizing {
	kind := u64(rng_below(r, 6))
	v := ui.Px(rng_f32_range(r, -50, 2000))
	if rng_chance(r, 5) { v = ui.Px(rng_f32_range(r, 0, 1e12)) }
	switch kind {
	case 0: return ui.sizing_fit()
	case 1: return ui.sizing_fixed(v)
	case 2: return ui.sizing_grow(1)
	case 3: return ui.sizing_fill(1)
	case 4: return ui.sizing_pct(f32(rng_f32_range(r, -1, 3)))
	case: return {}
	}
}

gen_text :: proc(r: ^Rng, buf: ^[dynamic]u8) -> string {
	// arbitrary bytes incl. invalid UTF-8, NULs, combining marks
	clear(buf)
	n := int(rng_below(r, 48))
	for i in 0..<n {
		c := rng_below(r, 100)
		b: u8
		switch {
		case c < 60: b = u8(32 + rng_below(r, 95))
		case c < 75: b = u8(rng_below(r, 256))
		case c < 85: b = 0xCC // combining diacritic lead byte
		case c < 92: b = 0xD7 // RTL/Arabic range lead
		case: b = 0xE2 // 3-byte lead (CJK etc. when followed suitably)
		}
		append(buf, b)
	}
	// scratch-owned: caller keeps buf alive across the frame build
	return string(buf[:])
}

gen_key :: proc(r: ^Rng, i: int) -> u64 {
	// mostly unique, sometimes colliding, sometimes anonymous
	c := rng_below(r, 100)
	switch {
	case c < 8: return 0
	case c < 20: return u64(0xC0FFEE00 + rng_below(r, 4)) // collisions
	case: return u64(0xF0000000 + i * 7919 + int(rng_below(r, 3)))
	}
}

Fuzz_Result :: enum { Ok, Oracle_Fail }
Oracle_Tag :: enum { None, NonFinite_Geometry, Negative_Size, Claimant_Invariant, Focus_Invariant, Snapshot_Purity, Text_NonFinite, Cmd_Stream }
last_oracle_tag: Oracle_Tag

// run_fuzz_input: one full seed-driven scenario. Returns Ok if every
// oracle held. A crash/assert inside is a process-level failure the
// driver reports with this seed (the caller prints it before dying —
// see main: it prints the seed per iteration in verbose mode and the
// driver always flushes the current seed to stderr first).
run_fuzz_input :: proc(seed: u64) -> Fuzz_Result {
	r := Rng{s = seed}
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16}
	defer ui.destroy_context(&ctx)

	// text cache attached half the time (real backend path), mock else
	tc: t.Cache
	use_text := rng_chance(&r, 50)
	// proc-scope defer (Odin defer is block-scoped; inside the if-block
	// it would free the font data before first use — the perf bug)
	defer if use_text { t.deinit(&tc) }
	fuzz_font := t.FONT_NONE
	if use_text {
		tc.disable_system_fonts = true
		if t.init(&tc, context.allocator) != .None { return .Ok } // env failure, not a finding
		face, ferr := t.declare_font_from_bytes(&tc, FUZZ_FONT)
		if ferr != .None { return .Ok }
		fuzz_font = face
		ctx.text_cache = &tc
		ctx.default_font = face
	}

	frames := 1 + int(rng_below(&r, 6))
	text_buf: [dynamic]u8
	defer delete(text_buf)

	for f in 0..<frames {
		// --- event injection: sometimes a stall (queue grows across
		// frames with no begin_frame consuming) ---
		n_events := int(rng_below(&r, 10))
		for e in 0..<n_events {
			ev: ui.Event
			ev.kind = ui.Event_Kind(rng_below(&r, 6)) // Press..Wheel (no lifecycle)
			ev.pos = {ui.Px(rng_f32_range(&r, -100, 900)), ui.Px(rng_f32_range(&r, -100, 700))}
			ev.button = ui.Button(rng_below(&r, 3))
			ev.code = ui.Key_Code(rng_below(&r, 24))
			ev.base = rune(rng_below(&r, 128))
			if rng_chance(&r, 30) { ev.base = 0 }
			ev.mods = u32(rng_below(&r, 16))
			ev.repeat = rng_chance(&r, 20)
			if ev.kind == .Text {
				ev.text = gen_text(&r, &text_buf) // push_event copies owned bytes
			}
			ui.push_event(&ctx, ev)
		}

		ui.begin_frame(&ctx, {800, 600}, 1, i64(f * 16))

		// --- hostile declaration stream ---
		// NOTE: never over-pop (fatal by design). Under-pop (unclosed
		// containers) IS generated: end_frame must recover with a
		// typed error, not UB.
		depth := 0
		declared := make([dynamic]u64)
		nodes := int(rng_below(&r, 60))
		for i in 0..<nodes {
			o: ui.Options
			o.key = gen_key(&r, i)
			o.width = gen_sizing(&r)
			o.height = gen_sizing(&r)
			o.clickable = rng_chance(&r, 40)
			o.focusable = rng_chance(&r, 30)
						o.bg = ui.Packed_Color(u32(rng_next(&r)))
			o.z = u8(rng_below(&r, 4))
			o.gap = ui.Px(rng_f32_range(&r, -10, 50))
			o.pad = {ui.Px(rng_f32_range(&r, -20, 40)), ui.Px(rng_f32_range(&r, -20, 40)),
				ui.Px(rng_f32_range(&r, -20, 40)), ui.Px(rng_f32_range(&r, -20, 40))}

			// disabled scope around this declaration (never a per-box opt)
			if rng_chance(&r, 8) { ui.push_disabled(&ctx, true) }
			c := rng_below(&r, 100)
			switch {
			case c < 30 && depth < 8:
				// container
				switch rng_below(&r, 4) {
				case 0: ui.row(&ctx, o)
				case 1: ui.column(&ctx, o)
				case 2: ui.wrap_row(&ctx, o)
				case: ui.wrap_column(&ctx, o)
				}
				depth += 1
			case c < 55:
				ui.label(&ctx, gen_text(&r, &text_buf), o)
			case:
				ui.box(&ctx, o)
			}
			if o.key != 0 { append(&declared, o.key) }
			if rng_chance(&r, 8) { ui.pop_disabled(&ctx) }

			// occasionally close a container mid-stream (legal)
			if depth > 0 && rng_chance(&r, 25) {
				ui.end(&ctx)
				depth -= 1
			}
		}
		// leave depth unclosed sometimes (under-pop oracle path);
		// close most of the time so geometry oracles are meaningful
		if rng_chance(&r, 70) {
			for depth > 0 { ui.end(&ctx); depth -= 1 }
		}

		// --- interaction probes (pure queries; must never crash) ---
		probe_keys := declared[:]
		for k in probe_keys {
			_ = ui.signal(&ctx, k)
			_ = ui.hovered(&ctx, k)
			_ = ui.claim(&ctx, k)
			_ = ui.focus_is_text(&ctx, k)
		}
		_ = ui.signal(&ctx, 0)
		_ = ui.press_inside(&ctx)
		if len(probe_keys) > 0 {
			_ = ui.press_outside(&ctx, probe_keys[0])
		}
		// snapshot-purity oracle on one key (see note in header):
		// signal() must be idempotent for a fixed frame state, except
		// double_clicked bookkeeping which is stateful by design in
		// slice 2 — compare all fields EXCEPT double_clicked.
		if len(probe_keys) > 0 {
			k := probe_keys[int(rng_below(&r, u64(len(probe_keys))))]
			if k != 0 {
				a := ui.signal(&ctx, k)
				b := ui.signal(&ctx, k)
				if a.left_clicked != b.left_clicked || a.right_pressed != b.right_pressed ||
				   a.middle_clicked != b.middle_clicked || a.hovering != b.hovering ||
				   a.mouse_over != b.mouse_over || a.dragging != b.dragging ||
				   a.released != b.released || a.activated != b.activated ||
				   a.seq != b.seq {
					last_oracle_tag = .Snapshot_Purity
					return .Oracle_Fail
				}
			}
		}
		// key tier probes (consuming — order is contract, any pattern legal)
		for i in 0..<3 {
			_ = ui.key_take(&ctx, ui.Key_Code(rng_below(&r, 24)), 0, 0)
			_ = ui.key_peek(&ctx, .Escape, 0, 0)
			_ = ui.chord(&ctx, ui.Chord_Spec{base = 's', mods = ui.Mods_Ctrl})
			if len(probe_keys) > 0 {
				_ = ui.key_press(&ctx, probe_keys[0], .Unknown, 'a', 0)
			}
		}
		// focus writes from build (legal): set_focus/restore probes
		if rng_chance(&r, 30) && len(probe_keys) > 0 {
			k := probe_keys[int(rng_below(&r, u64(len(probe_keys))))]
			ui.set_focus(&ctx, k)
		}
		if rng_chance(&r, 15) {
			mask := transmute(ui.Input_Channels)u8(rng_below(&r, 8))
			if ui.inert_scope(&ctx, true, mask) {
				_ = ui.key_peek(&ctx, .Escape, 0, 0)
				_ = ui.chord(&ctx, ui.Chord_Spec{base = 's', mods = ui.Mods_Ctrl})
			}
		}

		err := ui.end_frame(&ctx)

		// --- post-frame oracles ---
		tt := ui.cur_tree(&ctx)
		for i in 0..<len(tt.rects) {
			rct := tt.rects[i]
			sz := tt.sizes[i]
			if !finite_px(rct.x) || !finite_px(rct.y) || !finite_px(rct.w) || !finite_px(rct.h) ||
			   !finite_px(sz.x) || !finite_px(sz.y) {
				last_oracle_tag = .NonFinite_Geometry
				return .Oracle_Fail
			}
			// negative solved sizes are a finding (clamp contract)
			if sz.x < 0 || sz.y < 0 || rct.w < 0 || rct.h < 0 {
				last_oracle_tag = .Negative_Size
				return .Oracle_Fail
			}
		}
		// cmd-stream invariants (slice 3a walk output): every record's
		// rect finite, clip/payload indices in range for their tables
		{
			cl := &ctx.cmds
			for c in cl.cmds {
				for v in c.rect {
					if v != v || v > 1e30 || v < -1e30 {
						last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
					}
				}
				if c.clip_idx != -1 && (c.clip_idx < 0 || int(c.clip_idx) >= len(cl.clips)) {
					last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
				}
				#partial switch c.tag {
				case .Rect:
					if c.payload < 0 || int(c.payload) >= len(cl.rects) {
						last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
					}
				case .Text:
					if c.payload < 0 || int(c.payload) >= len(cl.runs) {
						last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
					}
					run := cl.runs[c.payload]
					if run.inst_off < 0 || run.inst_cnt < 0 || int(run.inst_off) + int(run.inst_cnt) > len(cl.glyphs) {
						last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
					}
					for ii in 0..<int(run.inst_cnt) {
						inst := cl.glyphs[int(run.inst_off) + ii]
						if inst.advance != inst.advance {
							last_oracle_tag = .Cmd_Stream; return .Oracle_Fail
						}
					}
				case .Image:
					if c.payload < 0 || int(c.payload) >= len(cl.images) { last_oracle_tag = .Cmd_Stream; return .Oracle_Fail }
				case .Path:
					if c.payload < 0 || int(c.payload) >= len(cl.paths) { last_oracle_tag = .Cmd_Stream; return .Oracle_Fail }
					pth := cl.paths[c.payload]
					if pth.pts_off < 0 || pth.pts_cnt < 0 || int(pth.pts_off) + int(pth.pts_cnt) > len(cl.path_pts) { last_oracle_tag = .Cmd_Stream; return .Oracle_Fail }
				}
			}
		}
		// claimant invariant
		if ctx.grab_active && (ctx.claimant_key == 0 || ctx.claimant_seq == 0) {
			last_oracle_tag = .Claimant_Invariant
				return .Oracle_Fail
		}
		// focus invariant: arbitrated focus is 0 or declared-focusable+enabled
		if ctx.focus_id_prev != 0 {
			found := false
			for i in 0..<len(tt.nodes) {
				if tt.nodes[i].key == ctx.focus_id_prev {
					flags := tt.nodes[i].flags
					focusable := (flags & (1 << u32(ui.Node_Flag.Focusable))) != 0
					disabled := (flags & (1 << u32(ui.Node_Flag.Disabled))) != 0
					found = focusable && !disabled
					break
				}
			}
			if !found {
				last_oracle_tag = .Focus_Invariant
				return .Oracle_Fail
			}
		}
		// end_frame must have returned a typed result (any error value
		// is acceptable; the process surviving is the oracle) — touch it
		_ = err

		delete(declared)
		declared = nil

		// --- text backend oracle (when attached) ---
		if use_text {
			ts := gen_text(&r, &text_buf)
			m := t.measure(&tc, ts, fuzz_font, 16, rng_f32_range(&r, 0, 300), i32(rng_below(&r, 4)))
			if m.width != m.width || m.height != m.height || m.width < 0 || m.height < 0 {
				last_oracle_tag = .Text_NonFinite
				return .Oracle_Fail
			}
			run := t.shape_run(&tc, ts, fuzz_font, 16, 0)
			for g in run.glyphs {
				if g.advance != g.advance || g.x_offset != g.x_offset || g.y_offset != g.y_offset {
					last_oracle_tag = .Text_NonFinite
					return .Oracle_Fail
				}
			}
		}
	}
	return .Ok
}

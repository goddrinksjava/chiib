package inspect

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import ui "chiib:ui"
import wdg "chiib:widgets"
import r "chiib:render"
import sh "chiib:shell"
import img "chiib:images"

@(test)
test_lz4_roundtrip_varied_inputs :: proc(tst: ^testing.T) {
	scratch: LZ4_Scratch

	// Empty input.
	{
		dst: [32]u8
		cw, ok := lz4_compress(nil, dst[:], &scratch)
		testing.expect(tst, ok && cw == 0, "empty compress")
		dw, dok := lz4_decompress(dst[:0], nil)
		testing.expect(tst, dok && dw == 0, "empty decompress")
	}

	// Highly compressible repetitive UI-like stream.
	{
		raw := make([]u8, 8192)
		defer delete(raw)
		for i in 0 ..< len(raw) {
			raw[i] = u8((i / 4) % 13)
		}
		comp := make([]u8, lz4_compress_bound(len(raw)))
		defer delete(comp)
		cw, ok := lz4_compress(raw, comp, &scratch)
		testing.expect(tst, ok && cw > 0 && cw < len(raw) / 2, "repetitive stream compresses well")
		dec := make([]u8, len(raw))
		defer delete(dec)
		dw, dok := lz4_decompress(comp[:cw], dec)
		testing.expect(tst, dok && dw == len(raw), "decompress matches size")
		for i in 0 ..< len(raw) {
			if dec[i] != raw[i] {
				testing.expectf(tst, false, "mismatch at byte %d", i)
				break
			}
		}
	}

	// Incompressible pseudo-random stream.
	{
		raw := make([]u8, 1024)
		defer delete(raw)
		x: u32 = 0x12345678
		for i in 0 ..< len(raw) {
			x = x * 1664525 + 1013904223
			raw[i] = u8(x >> 24)
		}
		comp := make([]u8, lz4_compress_bound(len(raw)))
		defer delete(comp)
		cw, ok := lz4_compress(raw, comp, &scratch)
		testing.expect(tst, ok && cw > 0, "incompressible compress succeeds")
		dec := make([]u8, len(raw))
		defer delete(dec)
		dw, dok := lz4_decompress(comp[:cw], dec)
		testing.expect(tst, dok && dw == len(raw), "incompressible roundtrip exact")
		for i in 0 ..< len(raw) {
			if dec[i] != raw[i] {
				testing.expectf(tst, false, "incompressible mismatch at %d", i)
				break
			}
		}
	}
}

@(test)
test_raddbg_state_viz_partial_customization_and_diff :: proc(tst: ^testing.T) {
	Order :: struct {
		id:     i32,
		symbol: string,
		secret: i32,
	}
	Order_Ring :: struct {
		buf:   [4]Order,
		head:  int,
		count: int,
	}
	App_State :: struct {
		score:      i32,
		flags:      u32            `inspect:"hex"`,
		tint:       ui.Packed_Color, // built-in chiib Color view!
		rect:       ui.Rect,         // built-in chiib Inline view!
		scratch:    [64]u8         `inspect:"omit"`,
		payload:    []u8           `inspect:"len"`,
		raw_handle: rawptr,          // must never be dereferenced -> .Fallback
		orders:     Order_Ring,
	}

	reg: State_Registry
	state_registry_init(&reg)
	defer state_registry_destroy(&reg)

	// Declarative Layer 2: show only id + symbol on Order (omits secret).
	registry_type_only(&reg, Order, {"id", "symbol"})

	// Procedural Layer 3: custom container projection for Order_Ring delegating back to default walker.
	registry_type_view(&reg, Order_Ring, proc(w: ^State_Writer, r: ^Order_Ring, _: rawptr) {
		buf: [32]u8
		state_summary(w, fmt.bprintf(buf[:], "%d / %d", r.count, len(r.buf)))
		for i in 0 ..< min(r.count, state_max_items(w)) {
			idx := (r.head + i) % len(r.buf)
			state_walk_index(w, i, &r.buf[idx])
		}
	})

	// Procedural Layer 3 partial struct override on App_State (recursion-guarded state_walk_fields_except + virtual row).
	registry_type_view(&reg, App_State, proc(w: ^State_Writer, s: ^App_State, _: rawptr) {
		state_walk_fields_except(w, s, {})
		buf: [32]u8
		state_virtual(w, "double_score", fmt.bprintf(buf[:], "%d", s.score * 2))
	}, nil, true)

	bytes := [?]u8{1, 2, 3, 4, 5}
	app := App_State{
		score      = 10,
		flags      = 0x2A,
		tint       = ui.pack_srgb8(0x3B, 0x82, 0xF6, 0xFF),
		rect       = {10, 20, 300, 40},
		payload    = bytes[:],
		raw_handle = rawptr(uintptr(0xDEADBEEF)),
		orders     = Order_Ring{
			buf   = {{id = 101, symbol = "AAPL", secret = 999}, {id = 102, symbol = "GOOG", secret = 888}, {}, {}},
			head  = 0,
			count = 2,
		},
	}
	h := registry_register_root(&reg, "app", &app)
	defer registry_unregister_root(&reg, h)

	s1, s2: State_Snapshot
	defer state_snapshot_destroy(&s1)
	defer state_snapshot_destroy(&s2)
	state_capture_all(&reg, &s1)

	found_hex, found_color, found_inline, found_omit, found_len, found_fallback, found_virtual, found_secret := false, false, false, false, false, false, false, false
	for &n in s1.nodes {
		k := state_node_key(&s1, &n)
		v := state_node_val(&s1, &n)
		if k == "flags" && v == "0x2A" { found_hex = true }
		if k == "tint" && n.kind == .Color && v == "#3B82F6FF" { found_color = true }
		if k == "rect" && .Inline in n.flags { found_inline = true }
		if k == "scratch" { found_omit = true }
		if k == "payload" && v == "[5 items]" { found_len = true }
		if k == "raw_handle" && .Fallback in n.flags && v == "0xDEADBEEF" { found_fallback = true }
		if k == "double_score" && .Virtual in n.flags && v == "20" { found_virtual = true }
		if k == "secret" { found_secret = true }
	}
	testing.expect(tst, found_hex, "struct tag hex")
	testing.expect(tst, found_color, "built-in chiib Packed_Color swatch")
	testing.expect(tst, found_inline, "built-in chiib Rect inline")
	testing.expect(tst, !found_omit, "struct tag omit hides scratch")
	testing.expect(tst, found_len, "struct tag len summary")
	testing.expect(tst, found_fallback, "rawptr safe fallback without deref")
	testing.expect(tst, found_virtual, "procedural view virtual row + recursion-guarded state_walk_fields_except")
	testing.expect(tst, !found_secret, "declarative type_only omits Order.secret")

	// Mutate nested order and verify hierarchical diff + collapsed-parent rollup.
	app.orders.buf[1].id = 202
	state_capture_all(&reg, &s2)
	diff: [dynamic]State_Diff_Kind
	defer delete(diff)
	state_snapshot_diff(&s2, &s1, &diff)
	testing.expect_value(tst, diff[0], State_Diff_Kind.Child_Changed) // root "app" rolled up!

	// Hot-reload DLL view cleanup removes DLL proc pointers while keeping declarative rules.
	state_registry_clear_dll_views(&reg)
	state_capture_all(&reg, &s2)
	has_virt_after_clear := false
	for &n in s2.nodes {
		if state_node_key(&s2, &n) == "double_score" { has_virt_after_clear = true }
	}
	testing.expect(tst, !has_virt_after_clear, "DLL procedural view cleared cleanly")
}

@(test)
test_circular_capture_ring_wrap_and_decode :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)
	ctx.inspect_enabled = true
	ctx.profile_enabled = true

	fc: Frame_Capture
	// Tight 6 KB ring to force wrap-around & eviction over 40 frames.
	capture_init(&fc, Capture_Config{enabled = true, max_bytes = 6 * 1024, window_ms = -1, thumbs = {max_bytes = 2 * 1024}})
	defer capture_destroy(&fc)

	for f in 0 ..< 40 {
		ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
		capture_snapshot_early_events(&fc, &ctx)
		ui.begin_frame(&ctx, {320, 200}, 1, i64(f * 16))
		ui.row(&ctx, {key = 0x5501, width = ui.sizing_fixed(320), height = ui.sizing_fixed(200), pad = {4, 4, 4, 4}})
		ui.debug_name_static(&ctx, "cap_root")
		_ = ui.box(&ctx, {key = 0x5502, width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)

		obs := sh.Frame_Observation{
			ctx       = &ctx,
			cmds      = &ctx.cmds,
			frame_seq = u64(f + 1),
			w         = 320,
			h         = 200,
			scale     = 1,
			now_ms    = i64(f * 16),
			wake      = .Input,
			timings   = ctx.pass_timings,
			arena     = ui.arena_stats(&ctx),
		}
		ok := capture_push(&fc, obs, nil, 1, 1)
		testing.expect(tst, ok, "capture_push succeeds")
		testing.expect(tst, fc.ring.used <= len(fc.ring.buf), "ring respects hard max_bytes ceiling")
	}

	// Verify newest slot decodes cleanly (including containers, CmdList, events, atlas staleness).
	testing.expect(tst, len(fc.slots) > 0, "slots retained after wrap")
	dec: Decoded_Frame
	defer decoded_frame_destroy(&dec)
	last_i := len(fc.slots) - 1
	testing.expect(tst, capture_decode_slot(&fc, last_i, &dec, 2, 1), "decode newest slot")
	testing.expect(tst, dec.glyphs_stale, "atlas gen mismatch flagged as glyphs_stale")
	testing.expect_value(tst, len(dec.tree.nodes), 2)
	testing.expect_value(tst, len(dec.tree.containers), 1)
	testing.expect(tst, len(dec.events) >= 1, "snapshotted key events preserved")
	testing.expect_value(tst, dec.events[0].code, ui.Key_Code.Enter)

	// Attach & decode a thumbnail on the newest slot.
	px: [16 * 16 * 4]u8
	for i in 0 ..< len(px) { px[i] = u8(i & 0xFF) }
	tok := capture_attach_thumb(&fc, sh.Thumb_Ready{
		frame_seq = dec.frame_seq,
		desc      = img.Tex_Desc{format = .Rgba8_Srgb, w = 16, h = 16, pixels = px[:]},
	})
	testing.expect(tst, tok, "attach thumbnail")
	out_px: [dynamic]u8
	defer delete(out_px)
	tw, th, dok := capture_decode_thumb(&fc, last_i, &out_px)
	testing.expect(tst, dok && tw == 16 && th == 16 && len(out_px) == len(px), "thumbnail LZ4 round-trip")

	// Export synthetic test snippet.
	snip := capture_export_odin_test(&fc, last_i, last_i)
	defer delete(snip)
	testing.expect(tst, strings.contains(snip, "ui.push_event"), "test snippet exported")
}

@(test)
test_timeline_scrubber_and_zero_alloc :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	samples: [20]Timeline_Sample
	vals: [20]f32
	for i in 0 ..< 20 {
		samples[i] = Timeline_Sample{
			now_ms      = i64(i * 16),
			frame_dt_ms = 16.0,
			events      = i == 5 || i == 15 ? {.Press} : {},
		}
		vals[i] = f32(i + 1)
	}
	tracks := [?]Timeline_Track{{label = "Total", values = vals[:]}}
	st: Timeline_State
	cur: i32 = 10
	TL_KEY :: u64(0x713E0001)

	for f in 0 ..< 3 {
		ui.begin_frame(&ctx, {400, 160}, 1, i64(f * 16))
		_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
		_ = ui.end_frame(&ctx)
	}

	// Focus during frame and step with Shift+Left to jump to previous event sample (index 5).
	ui.begin_frame(&ctx, {400, 160}, 1, 64)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	ui.set_focus(&ctx, TL_KEY)
	_ = ui.end_frame(&ctx)

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Left, mods = ui.Mods_Shift})
	ui.begin_frame(&ctx, {400, 160}, 1, 80)
	out := timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	testing.expect(tst, out.changed && cur == 5, "Shift+Left jumps to previous event sample")

	// Steady-state zero heap allocations.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	ui.begin_frame(&ctx, {400, 160}, 1, 96)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "timeline_scrubber steady allocs %d", track.total_allocation_count)
}

@(test)
test_timeline_continuous_subpixel_pan_zoom_and_ruler_scrub :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	samples: [40]Timeline_Sample
	vals: [40]f32
	for i in 0 ..< 40 {
		samples[i] = Timeline_Sample{now_ms = i64(i * 16), frame_dt_ms = 16.0}
		vals[i] = f32(1 + (i % 10))
	}
	tracks := [?]Timeline_Track{{label = "Total", values = vals[:]}}
	st: Timeline_State
	cur: i32 = 20
	TL_KEY :: u64(0x713E0002)

	for f in 0 ..< 3 {
		ui.begin_frame(&ctx, {400, 160}, 1, i64(f * 16))
		_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
		_ = ui.end_frame(&ctx)
	}

	// Zoom in deeply with mouse wheel around center (x=200) -> continuous f64 viewport shrinks.
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {200, 60}})
	for w in 0 ..< 6 {
		ui.push_event(&ctx, ui.Event{kind = .Wheel, pos = {200, 60}, delta = {0, -1}})
		_ = w
	}
	ui.begin_frame(&ctx, {400, 160}, 1, 64)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	testing.expect(tst, timeline_is_zoomed(&st, len(samples)), "wheel zooms timeline")
	span := st.view_hi_f - st.view_lo_f
	testing.expectf(tst, span < 20.0 && span >= 4.0, "zoomed span %.2f", span)

	// Sub-pixel pan: middle-drag by just 5px moves view_lo_f fractionally (no integer quantization stall!).
	lo_before := st.view_lo_f
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {200, 60}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {200, 60}, button = .Middle})
	ui.begin_frame(&ctx, {400, 160}, 1, 80)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {195, 60}})
	ui.begin_frame(&ctx, {400, 160}, 1, 96)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	delta_lo := st.view_lo_f - lo_before
	testing.expectf(tst, delta_lo > 0.05 && delta_lo < 1.0, "5px drag shifts view_lo_f sub-pixel smoothly (delta=%.3f)", delta_lo)

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {195, 60}, button = .Middle})
	ui.begin_frame(&ctx, {400, 160}, 1, 112)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)

	// Top ruler rail scrub while zoomed: immediate 0px-slop playhead move without panning viewport!
	lo_ruler := st.view_lo_f
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {320, 8}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {320, 8}, button = .Left})
	ui.begin_frame(&ctx, {400, 160}, 1, 128)
	out_r := timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	testing.expect(tst, out_r.scrub_started && out_r.scrubbing, "ruler press starts immediate scrub while zoomed")
	testing.expect(tst, st.view_lo_f == lo_ruler, "ruler scrub does not disturb zoomed viewport")

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {320, 8}, button = .Left})
	ui.begin_frame(&ctx, {400, 160}, 1, 144)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)

	// Steady-state zero heap allocations while zoomed (minimap active).
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	ui.begin_frame(&ctx, {400, 160}, 1, 160)
	_ = timeline_scrubber(&ctx, TL_KEY, &st, &cur, samples[:], tracks[:])
	_ = ui.end_frame(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "zoomed timeline_scrubber steady allocs %d", track.total_allocation_count)
}

@(test)
test_controller_hotkeys_freeze_and_all_tabs :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}

	ctrl: Controller
	inspect_init(
		&ctrl,
		Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}},
		hotkeys = Inspector_Hotkeys{
			toggle_inspector = {chord = ui.Chord_Spec{code = .F12, exact_mods = true}},
			toggle_freeze    = {chord = ui.Chord_Spec{base = 'f', mods = ui.Mods_Ctrl | ui.Mods_Shift, exact_mods = true}},
		},
	)
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)

	// Configured F12 opens inspector and is consumed (app receives nothing).
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Key, code = .F12})
	testing.expect(tst, ctrl.open, "F12 opens inspector")
	testing.expect_value(tst, len(s.ctx.events), 0)

	// Configured Ctrl+Shift+F freezes; subsequent events route exclusively to overlay_ctx, not app_ctx.
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Key, base = 'f', mods = ui.Mods_Ctrl | ui.Mods_Shift})
	testing.expect(tst, ctrl.frozen, "Ctrl+Shift+F freezes")
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Press, pos = {10, 10}, button = .Left})
	testing.expect_value(tst, len(s.ctx.events), 0)
	testing.expect_value(tst, len(ctrl.overlay_ctx.events), 1)

	// Render every tab cleanly in overlay_ctx.
	for tab in 0 ..< 7 {
		ctrl.active_tab = i32(tab)
		ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, i64(tab * 16))
		inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
		_ = ui.end_frame(&ctrl.overlay_ctx)
	}
}

@(test)
test_controller_default_hotkeys_follow_build_mode :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}

	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)

	// Dev builds default F12 on; release builds leave it unbound.
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Key, code = .F12})
	when ui.CHIIB_INSPECT {
		testing.expect(tst, ctrl.open, "dev build binds F12 by default")
		testing.expect_value(tst, len(s.ctx.events), 0)
	} else {
		testing.expect(tst, !ctrl.open, "release build leaves F12 unbound")
		testing.expect_value(tst, len(s.ctx.events), 1)
	}
}

@(test)
test_inspector_overlay_clicks_tab_pick_and_tree :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}
	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)
	ctrl.open = true

	// App tree with one named root and one box.
	s.ctx.inspect_enabled = true
	ui.begin_frame(&s.ctx, {800, 600}, 1, 0)
	ui.column(&s.ctx, ui.Options{key = 0xA1, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
	ui.debug_name_static(&s.ctx, "app_root")
	_ = ui.box(&s.ctx, ui.Options{key = 0xA2, width = ui.sizing_fixed(100), height = ui.sizing_fixed(40)})
	ui.end(&s.ctx)
	_ = ui.end_frame(&s.ctx)

	build_overlay :: proc(ctrl: ^Controller, s: ^sh.Shell, now: i64) {
		ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, now)
		inspector_build_overlay(ctrl, &ctrl.overlay_ctx, &s.ctx)
		_ = ui.end_frame(&ctrl.overlay_ctx)
	}
	find_rect :: proc(ctrl: ^Controller, key: u64) -> (ui.Rect, bool) {
		tr := ui.cur_tree(&ctrl.overlay_ctx)
		for i in 0 ..< len(tr.nodes) {
			if tr.nodes[i].key == key { return tr.rects[i], true }
		}
		return {}, false
	}
	click :: proc(ctrl: ^Controller, s: ^sh.Shell, pt: ui.Vec2, now: i64) {
		sh.shell_push_event(s, sh.Window_Key(1), ui.Event{kind = .Move, pos = pt})
		sh.shell_push_event(s, sh.Window_Key(1), ui.Event{kind = .Press, pos = pt, button = .Left})
		sh.shell_push_event(s, sh.Window_Key(1), ui.Event{kind = .Release, pos = pt, button = .Left})
		build_overlay(ctrl, s, now)
	}

	build_overlay(&ctrl, &s, 16)
	panel_key := u64(0x1A59EC70)

	// Click the Profile tab.
	tab_pt: ui.Vec2
	if r, ok := find_rect(&ctrl, ui.key_from_i(ui.key_from(panel_key, "tabs"), "tab", 2)); ok {
		tab_pt = {r.x + r.w * 0.5, r.y + r.h * 0.5}
		click(&ctrl, &s, tab_pt, 32)
	}
	testing.expect_value(tst, ctrl.active_tab, i32(2))

	// Click Pick button on the header.
	if r, ok := find_rect(&ctrl, ui.key_from(panel_key, "pick")); ok {
		click(&ctrl, &s, {r.x + r.w * 0.5, r.y + r.h * 0.5}, 48)
	}
	testing.expect(tst, ctrl.pick_armed, "pick button toggles pick mode")
	ctrl.pick_armed = false

	// Switch to Tree tab; the vlist needs one settle frame to learn the
	// scroll viewport width before rows get their solved width.
	ctrl.active_tab = 0
	build_overlay(&ctrl, &s, 64)
	build_overlay(&ctrl, &s, 72)
	row_rect, row_found := find_rect(&ctrl, ui.vlist_row_key(&ctrl.tree_state.vlist, 1))
	testing.expectf(tst, row_found, "tree row node found (wrapper_key=%x)", ctrl.tree_state.vlist.wrapper_key)
	if row_found {
		click(&ctrl, &s, {row_rect.x + row_rect.w * 0.5, row_rect.y + row_rect.h * 0.5}, 80)
	}
	testing.expect_value(tst, ctrl.pinned_node, i32(0))
	testing.expect_value(tst, ctrl.pinned_key, u64(0xA1))
}

@(test)
test_pick_hover_resets_and_capture_playback_replays :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}
	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{enabled = true, max_bytes = 128 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)
	ctrl.open = true

	// Push 3 distinct captured app frames.
	for f in 0 ..< 3 {
		ui.begin_frame(&s.ctx, {800, 600}, 1, i64(f * 32))
		ui.column(&s.ctx, ui.Options{key = 0xB1, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
		_ = ui.box(&s.ctx, ui.Options{key = u64(0xB10 + f), width = ui.sizing_fixed(ui.Px(50 + f * 20)), height = ui.sizing_fixed(40)})
		ui.end(&s.ctx)
		_ = ui.end_frame(&s.ctx)
		obs := sh.Frame_Observation{
			ctx = &s.ctx, cmds = &s.ctx.cmds, frame_seq = u64(f + 1),
			w = 800, h = 600, scale = 1, now_ms = i64(f * 32), wake = .Input,
		}
		testing.expect(tst, capture_push(&ctrl.capture, obs, nil, 1, 1), "capture_push ok")
	}

	// Pick hover must NOT trigger when pick_armed is false.
	ctrl.pick_armed = false
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Move, pos = {20, 20}})
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 100)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect_value(tst, ctrl.hover_node, i32(-1))

	// Arm Pick and hover over canvas -> hover_node resolves; disarm -> resets to -1.
	ctrl.pick_armed = true
	ui.push_event(&ctrl.overlay_ctx, ui.Event{kind = .Move, pos = {20, 20}})
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 116)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect(tst, ctrl.hover_node >= 0, "pick_armed resolves hover_node on canvas")

	ctrl.pick_armed = false
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 132)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect_value(tst, ctrl.hover_node, i32(-1))

	// Replay hook returns nil when live, and returns &ctrl.decoded.cmds when scrubbed.
	testing.expect(tst, s.frame_hook.overlay.replay_cmds(&s, sh.Window_Key(1), s.frame_hook.user) == nil, "live replay_cmds is nil")
	ctrl.scrub_index = 0
	ctrl.playing = true
	ctrl.play_speed = 1.0
	ctrl.last_step_ms = 200
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 200)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect(tst, s.frame_hook.overlay.replay_cmds(&s, sh.Window_Key(1), s.frame_hook.user) == &ctrl.decoded.cmds, "scrubbed replay_cmds returns decoded cmds")

	// Advance playback by 40ms -> moves from frame 0 to frame 1 (recorded delta = 32ms).
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 240)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect_value(tst, ctrl.scrub_index, i32(1))
	testing.expect_value(tst, ctrl.decoded_slot, i32(1))

	// Advance another 40ms -> reaches frame 2 and stops playing at end of ring.
	ui.begin_frame(&ctrl.overlay_ctx, {800, 600}, 1, 280)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect_value(tst, ctrl.scrub_index, i32(2))
	testing.expect(tst, !ctrl.playing, "playback stops at end of captured ring")
}

@(test)
test_inspector_interior_resize_handle_bounds :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}
	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)
	ctrl.open = true
	ctrl.panel_cfg.position = .Right
	ctrl.panel_cfg.size = 400

	ui.begin_frame(&ctrl.overlay_ctx, {1000, 600}, 1, 0)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)

	// Panel on Right (x = 600..1000): resize strip must lie strictly inside [600..606], never < 600.
	PANEL_KEY :: u64(0x1A59EC70)
	RESIZE_KEY := ui.key_from(PANEL_KEY, "resize")
	tr := ui.cur_tree(&ctrl.overlay_ctx)
	panel_rc, resize_rc: ui.Rect
	found_p, found_r: bool
	for i in 0 ..< len(tr.nodes) {
		if tr.nodes[i].key == PANEL_KEY { panel_rc = tr.rects[i]; found_p = true }
		if tr.nodes[i].key == RESIZE_KEY { resize_rc = tr.rects[i]; found_r = true }
	}
	testing.expect(tst, found_p && found_r, "panel and resize handle present")
	testing.expect(tst, resize_rc.x >= panel_rc.x && resize_rc.x + resize_rc.w <= panel_rc.x + panel_rc.w,
		"right-docked resize handle lies strictly inside panel interior")

	// Drag left from x=602 to x=500 -> panel widens to ~500px.
	ui.push_event(&ctrl.overlay_ctx, ui.Event{kind = .Move, pos = {602, 200}})
	ui.push_event(&ctrl.overlay_ctx, ui.Event{kind = .Press, pos = {602, 200}, button = .Left})
	ui.begin_frame(&ctrl.overlay_ctx, {1000, 600}, 1, 16)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)

	ui.push_event(&ctrl.overlay_ctx, ui.Event{kind = .Move, pos = {500, 200}})
	ui.begin_frame(&ctrl.overlay_ctx, {1000, 600}, 1, 32)
	inspector_build_overlay(&ctrl, &ctrl.overlay_ctx, &s.ctx)
	_ = ui.end_frame(&ctrl.overlay_ctx)
	testing.expect(tst, ctrl.panel_cfg.size == 500, "dragging interior handle resizes panel to 500px")
}

@(test)
test_extension_registration_log_ring_and_focus_jump :: proc(tst: ^testing.T) {
	ctrl: Controller
	inspect_init(&ctrl)
	defer inspect_destroy(&ctrl)

	Ext_State :: struct {
		focused_item:   u64,
		logs_seen:      int,
		settings_drawn: bool,
		tab_drawn:      bool,
		destroyed:      bool,
	}
	es: Ext_State
	EXT_ID :: u64(0x4E455401)

	inspect_register_extension(&ctrl, Extension{
		id        = EXT_ID,
		name      = "TestNet",
		user      = &es,
		owner_gen = 7,
		tab       = Extension_Tab{
			label   = "Net",
			tooltip = "Network",
			icon    = .Tab_Network,
			draw    = proc(ctx: ^ui.Context, key: u64, user: rawptr) {
				(cast(^Ext_State)user).tab_drawn = true
			},
			on_focus = proc(item_id: u64, user: rawptr) {
				(cast(^Ext_State)user).focused_item = item_id
			},
		},
		draw_settings = proc(ctx: ^ui.Context, key: u64, user: rawptr) {
			(cast(^Ext_State)user).settings_drawn = true
		},
		on_log = proc(line: ^wdg.Log_Line, user: rawptr) {
			(cast(^Ext_State)user).logs_seen += 1
		},
		on_destroy = proc(user: rawptr) {
			(cast(^Ext_State)user).destroyed = true
		},
	})

	// Push log via core:log adapter + explicit structured push with Log_Ref.
	ld: Logger_Data
	lgr := inspect_logger(&ld, &ctrl, "app")
	lgr.procedure(lgr.data, .Info, "[http] GET /users -> 200", lgr.options)
	inspect_log_push(&ctrl, .Warning, "http", "POST /orders -> 500", "body", wdg.Log_Ref{ext_id = EXT_ID, item_id = 42})

	lines, tags := log_ring_sync_ui(&ctrl.log_ring)
	testing.expect(tst, len(lines) == 2, "two log lines captured")
	testing.expect(tst, len(tags) == 1 && tags[0] == "http", "tag auto-discovered")
	testing.expect(tst, es.logs_seen == 2, "extension on_log observer received both entries")

	// Jumping from a Log_Ref opens inspector, switches to extension tab, and calls on_focus.
	ok_j := inspect_focus_extension_item(&ctrl, EXT_ID, 42)
	testing.expect(tst, ok_j && ctrl.open && ctrl.active_tab == BUILTIN_TAB_COUNT && es.focused_item == 42,
		"focus_extension_item switches tab and forwards item_id")

	// Owner-generation cleanup unregisters DLL extensions cleanly.
	inspect_unregister_extensions_owner(&ctrl, 7)
	testing.expect(tst, es.destroyed && len(ctrl.extensions) == 0 && ctrl.active_tab == 0,
		"owner_gen unregister calls on_destroy and clamps active_tab")
}

@(test)
test_hidden_remote_pick_intercepts_target_pointer :: proc(tst: ^testing.T) {
	s: sh.Shell
	ui.init(&s.ctx)
	defer {
		ui.destroy_context(&s.ctx)
		r.cmdlist_free(&s.single_present_cmds)
		delete(s.single_thumb_scratch)
	}
	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)
	inspect_attach(&ctrl, &s)
	// Hidden controller: no overlay panel, remote pick gate only.
	ctrl.open = false

	// Last completed app frame with a clickable box.
	s.ctx.inspect_enabled = true
	ui.begin_frame(&s.ctx, {400, 300}, 1, 0)
	ui.column(&s.ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
	box_idx := ui.box(&s.ctx, ui.Options{key = ui.key_from(0, "btn"), width = ui.sizing_fixed(200), height = ui.sizing_fixed(100), clickable = true})
	ui.end(&s.ctx)
	_ = ui.end_frame(&s.ctx)
	box_key := ui.cur_tree(&s.ctx).nodes[box_idx].key

	ctrl.pick_armed = true
	sh.shell_push_event(&s, sh.Window_Key(1), ui.Event{kind = .Press, pos = {50, 50}, button = .Left})
	testing.expect(tst, len(ctrl.overlay_ctx.events) > 0, "press routed to overlay gate")

	// The shell invokes the overlay build hook between overlay begin/end_frame.
	ui.begin_frame(&ctrl.overlay_ctx, {400, 300}, 1, 16)
	s.frame_hook.overlay.build(&s, sh.Window_Key(1), &ctrl.overlay_ctx, &s.ctx, s.frame_hook.user)
	_ = ui.end_frame(&ctrl.overlay_ctx)

	testing.expect(tst, !ctrl.pick_armed, "pick disarms after press")
	testing.expect_value(tst, ctrl.pick_serial, u64(1))
	testing.expect(tst, ctrl.pinned_node == box_idx, "picked node matches hit box")
	testing.expect_value(tst, ctrl.pinned_key, box_key)
	testing.expect_value(tst, len(ctrl.overlay_ctx.events), 0)
}

@(test)
test_workspace_panel_renders_all_tabs :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	ctrl: Controller
	inspect_init(&ctrl, Capture_Config{max_bytes = 64 * 1024, thumbs = {disabled = true}})
	defer inspect_destroy(&ctrl)

	view := Panel_View{
		state_hint = "No remote state.",
		capture_w = 400,
		capture_h = 300,
	}
	for tab in 0 ..< 7 {
		ctrl.active_tab = i32(tab)
		ui.begin_frame(&ctx, {900, 700}, 1, i64(tab * 16))
		inspect_build_workspace(&ctrl, &ctx, view)
		testing.expect_value(tst, ui.end_frame(&ctx), ui.Error.None)
	}
	// Settings panel in workspace mode as well.
	ctrl.settings_open = true
	ui.begin_frame(&ctx, {900, 700}, 1, 200)
	inspect_build_workspace(&ctrl, &ctx, view)
	testing.expect_value(tst, ui.end_frame(&ctx), ui.Error.None)
}

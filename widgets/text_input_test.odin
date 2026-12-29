package widgets

import "core:testing"
import txt "chiib:text"
import ui "chiib:ui"

TI_KEY :: u64(0x71E57)
TI_A :: u64(0x71E5700A)
TI_B :: u64(0x71E5700B)
TI_CARD :: u64(0x71E5700C)

ti_ctx :: proc() -> ui.Context {
	return ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
}

// one frame: queue events (callers push before), build field, end.
// focus_first writes pending focus DURING build (ui.begin_frame seeds
// pending from last arbitrated — external ui.set_focus would be clobbered).
ti_frame_full :: proc(ctx: ^ui.Context, st: ^Text_Input_State, field: ui.Options, topts: Text_Input_Opts, now: i64 = 0, focus_key: u64 = 0, style: Text_Input_Style = {}) -> Text_Input_Result {
	ui.begin_frame(ctx, {400, 100}, 1, now)
	if focus_key != 0 { ui.set_focus(ctx, focus_key) }
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
	res := text_input(ctx, TI_KEY, field, topts, st, style)
	ui.end(ctx)
	ui.end_frame(ctx)
	return res
}

ti_frame :: proc(ctx: ^ui.Context, st: ^Text_Input_State, topts: Text_Input_Opts, focus_key: u64 = 0, style: Text_Input_Style = {}) -> Text_Input_Result {
	return ti_frame_full(ctx, st, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}, topts, 0, focus_key, style)
}

type_text :: proc(ctx: ^ui.Context, s: string) {
	ui.push_event(ctx, ui.Event{kind = .Text, text = s})
}
key_ev :: proc(ctx: ^ui.Context, code: ui.Key_Code, mods: u32 = 0, base: rune = 0) {
	ui.push_event(ctx, ui.Event{kind = .Key, code = code, mods = mods, base = base})
}

ti_set_text :: proc(st: ^Text_Input_State, s: string) {
	for i in 0..<len(s) { append(&st.text, s[i]) }
}

ti_two_frame :: proc(ctx: ^ui.Context, st_a, st_b: ^Text_Input_State, opts: Text_Input_Opts, now: i64, focus_key: u64, style: Text_Input_Style = {}) {
	ui.begin_frame(ctx, {400, 120}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(120)})
	if focus_key != 0 { ui.set_focus(ctx, focus_key) }
	_ = text_input(ctx, TI_A, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}, opts, st_a, style)
	_ = text_input(ctx, TI_B, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}, opts, st_b, style)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

ti_card_frame :: proc(ctx: ^ui.Context, st: ^Text_Input_State, opts: Text_Input_Opts, now: i64, focus: bool, style: Text_Input_Style = {}) -> Text_Input_Result {
	ui.begin_frame(ctx, {400, 120}, 1, now)
	ui.column(ctx, ui.Options{
		key = TI_CARD, width = ui.sizing_fixed(220), height = ui.sizing_fixed(80),
		pad = ui.Inset{10, 10, 10, 10}, clickable = true, hit = .Stop,
	})
	if focus { ui.set_focus(ctx, TI_KEY) }
	res := text_input(ctx, TI_KEY, ui.Options{width = ui.sizing_fixed(180), height = ui.sizing_fixed(24), font_size = 16}, opts, st, style)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return res
}

inline_test_ctx :: proc(tst: ^testing.T) -> (ui.Context, ^txt.Cache, txt.Font_Id) {
	ctx := ti_ctx()
	c, face := txt.for_tests(context.allocator)
	cache := new(txt.Cache)
	cache^ = c
	ctx.text_cache = cache
	ctx.default_font = face
	return ctx, cache, face
}

inline_test_destroy :: proc(ctx: ^ui.Context, cache: ^txt.Cache) {
	txt.deinit(cache)
	free(cache)
	ui.destroy_context(ctx)
}

ti_has_caret :: proc(ctx: ^ui.Context, line_h: ui.Px) -> bool {
	tr := ui.cur_tree(ctx)
	for i in 0..<len(tr.nodes) {
		if tr.nodes[i].key == 0 && tr.sizes[i].x == 1 && tr.sizes[i].y == line_h {
			return true
		}
	}
	return false
}

@(private = "file")
Label_Info :: struct {
	text:  string,
	x, y:  ui.Px,
	color: ui.Packed_Color,
}

@(private = "file")
collect_labels :: proc(ctx: ^ui.Context) -> [dynamic]Label_Info {
	out := make([dynamic]Label_Info)
	tr := ui.cur_tree(ctx)
	for i in 0..<len(tr.nodes) {
		ei := tr.nodes[i].extra_idx
		if ei < 0 || int(ei) >= len(tr.extras) { continue }
		e := &tr.extras[ei]
		if e.kind != .Text { continue }
		te := &e.data.(ui.Text_Extra)
		append(&out, Label_Info{text = ui.extra_text(tr, te), x = tr.rects[i].x, y = tr.rects[i].y, color = te.color})
	}
	return out
}

@(test)
test_text_input_typing_and_edges :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()

	// focus + type "hello"
	_ = ti_frame(&ctx, &st, opts, TI_KEY) // focus arbitrates in
	type_text(&ctx, "hello")
	res := ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "hello", "typed text inserted")
	testing.expect(t, res.changed, "changed edge")

	// backspace x2 (repeat-draining loop consumes both in one frame? one per press event)
	key_ev(&ctx, .Backspace)
	key_ev(&ctx, .Backspace)
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "hel", "two backspaces")

	// Ctrl+A select all, type replaces
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'a')
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, st.anchor == 0 && st.head == 3, "ctrl+a selects all")
	type_text(&ctx, "go")
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "go", "typing replaces selection")

	// Enter: committed edge, NOT consumed (wrapper key_press still sees it)
	key_ev(&ctx, .Enter)
	res = ti_frame(&ctx, &st, opts)
	testing.expect(t, res.committed, "enter commits")
	testing.expect(t, ui.key_take(&ctx, .Enter, 0, 0), "enter left for wrapper")
}

@(test)
test_text_input_esc_unfocus_and_toggle :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	type_text(&ctx, "x")
	_ = ti_frame(&ctx, &st, opts)
	_ = ti_frame(&ctx, &st, opts, TI_KEY) // focused now

	// Escape with esc_unfocus=true: consumes + unfocuses
	key_ev(&ctx, .Escape)
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, ctx.focus_id_prev == 0, "esc unfocused (default)")
	testing.expect(t, !ui.key_take(&ctx, .Escape, 0, 0), "esc consumed by field tier")

	// esc_unfocus=false: Escape left alone, focus kept
	_ = ti_frame(&ctx, &st, opts, TI_KEY)
	opts2 := opts
	opts2.no_esc_unfocus = true
	_ = ti_frame(&ctx, &st, opts2)
	key_ev(&ctx, .Escape)
	res := ti_frame(&ctx, &st, opts2)
	testing.expect(t, !res.focus_lost, "no focus loss with esc_unfocus=false")
	testing.expect(t, ui.key_take(&ctx, .Escape, 0, 0), "esc left for wrapper")
}

@(test)
test_text_input_clipboard_and_password :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	_ = ti_frame(&ctx, &st, opts, TI_KEY)
	type_text(&ctx, "secret")
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "secret")

	// ctrl+a, ctrl+c, ctrl+x, ctrl+v round-trip
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'a')
	_ = ti_frame(&ctx, &st, opts)
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'c')
	_ = ti_frame(&ctx, &st, opts)
	got, ok := ui.clipboard_get(&ctx)
	testing.expect(t, ok && got == "secret", "copy to clipboard")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'x')
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, len(st.text) == 0, "cut empties")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'v')
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, ctx.clipboard_paste_req, "ctrl+v requests the shell clipboard read")
	testing.expect(t, len(st.text) == 0, "paste lands on the next frame")
	// the shell answers with the raw bytes as a Text event
	type_text(&ctx, "secret")
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "secret", "paste restores")

	// password mask: display text is bullets, state untouched
	pw := password_mask(&ctx, &st)
	testing.expect(t, len(pw) == 18, "6 bullets x 3 bytes (U+2022)")
	testing.expect(t, string(st.text[:]) == "secret", "state never masked")
}

@(test)
test_text_input_focus_lost_edge_once :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	_ = ti_frame(&ctx, &st, opts, TI_KEY)
	_ = ti_frame(&ctx, &st, opts, TI_KEY)
	testing.expect(t, st.was_focused)
	// focus elsewhere: takes effect on the next frame, then fires once
	_ = ti_frame(&ctx, &st, opts, 0xBEEF)
	res := ti_frame(&ctx, &st, opts, 0xBEEF)
	testing.expect(t, res.focus_lost, "focus_lost edge")
	res2 := ti_frame(&ctx, &st, opts, 0xBEEF)
	testing.expect(t, !res2.focus_lost, "edge fires exactly once")
}

@(test)
test_text_input_ime_preedit_state :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	for _ in 0..<3 { _ = ti_frame(&ctx, &st, opts, TI_KEY) }
	testing.expect(t, ui.ime_owned_by(&ctx, TI_KEY), "field owns the IME seat when focused")
	ui.push_event(&ctx, ui.Event{kind = .Ime_Preedit, text = "かな", ime_cursor = 3})
	_ = ti_frame(&ctx, &st, opts)
	txt, cur, _, active := ui.ime_preedit(&ctx)
	testing.expect(t, active && txt == "かな" && cur == 3, "preedit text + cursor from platform event")
	// owner change clears preedit
	_ = ti_frame(&ctx, &st, opts, 0xBEEF)
	_ = ti_frame(&ctx, &st, opts, 0xBEEF)
	_, _, _, active = ui.ime_preedit(&ctx)
	testing.expect(t, !active, "preedit clears on owner change")
}

@(test)
test_text_input_click_focus_next_frame :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts) // geometry for hit-testing

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	type_text(&ctx, "a")
	_ = ti_frame_full(&ctx, &st, field, opts, 16)
	testing.expect(t, ctx.focus_id == TI_KEY, "click sets pending focus")
	testing.expect(t, len(st.text) == 0, "typing waits for effective focus")
	testing.expect(t, ui.ime_owned_by(&ctx, TI_KEY), "press claims IME via its event seq")

	res := ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, res.focus_gained, "focus_gained edge on the effective frame")
	testing.expect(t, string(st.text[:]) == "a", "queued text is accepted once focused")
	testing.expect(t, res.changed, "changed edge on the effective frame")
	testing.expect(t, ctx.ime_key == TI_KEY, "IME claimed once focused")
	line_h := field_text_h(&ctx, field)
	caret_found := false
	tr := ui.cur_tree(&ctx)
	for i in 0..<len(tr.nodes) {
		if tr.nodes[i].key == 0 && tr.sizes[i].x == 1 && tr.sizes[i].y == line_h {
			caret_found = true
			break
		}
	}
	testing.expect(t, caret_found, "caret drawn once focused")
	testing.expect(t, st.last_caret_x == 8, "caret at the end of the inserted text")
}

@(test)
test_text_input_click_pad_offset_and_midpoint :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), pad = ui.Inset{l = 8}}
	ti_set_text(&st, "abcdef")
	_ = ti_frame_full(&ctx, &st, field, opts) // geometry for hit-testing

	// click at pad.l + default clip inset + 3 glyphs (8 + 10 + 24)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{42, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 16)
	testing.expect(t, st.anchor == 3 && st.head == 3, "pad.l and clip inset subtracted from click x (byte 3)")

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{42, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	// lx = 29 - 8 - 10 = 11: nearer byte 1 (8) than byte 2 (16)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{29, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, st.anchor == 1 && st.head == 1, "snaps to nearest glyph boundary (left of midpoint)")
}

@(test)
test_text_input_drag_selection_midpoint :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "abcdef")
	_ = ti_frame_full(&ctx, &st, field, opts) // geometry for hit-testing

	// default clip inset is 10; press at 10+10: midway between 8 (b=1) and 16 (b=2)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 16)
	testing.expect(t, st.anchor == 1 && st.head == 1, "press snaps to nearest boundary")
	// drag to 10+27: nearer byte 3 (24) than byte 4 (32)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{37, 10}})
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, st.anchor == 1 && st.head == 3, "drag selects the exact rune range")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{37, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
}

@(test)
test_text_input_shift_click_extends_selection :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "hello world")
	_ = ti_frame_full(&ctx, &st, field, opts) // geometry for hit-testing

	// click after "hello" (byte 5): default clip inset 10 + 5*8
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{50, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 16)
	testing.expect(t, st.anchor == 5 && st.head == 5, "plain click sets the caret")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{50, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	// shift-click at byte 10 extends the selection, keeping the anchor
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{90, 10}, button = .Left, mods = ui.Mods_Shift})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, st.anchor == 5 && st.head == 10, "shift+click extends selection")
}

@(test)
test_text_input_double_and_triple_click :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "hello world")
	_ = ti_frame_full(&ctx, &st, field, opts, 0) // geometry for hit-testing

	// click 1 inside "hello"
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 1000)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 1016)
	// click 2 within time and slop -> select the word
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 1032)
	testing.expect(t, st.anchor == 0 && st.head == 5, "double-click selects the word")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 1048)
	// click 3 -> select all
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 1064)
	testing.expect(t, st.anchor == 0 && st.head == 11, "triple-click selects all")
}

@(test)
test_text_input_vertical_centering :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{
		width = ui.sizing_fixed(200), height = ui.sizing_fixed(40), font_size = 16,
		pad = ui.Inset{l = 8, t = 4, r = 8, b = 6},
	}
	ti_set_text(&st, "abc")
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16)
	tr := ui.cur_tree(&ctx)
	fi := find_node_index(&ctx, TI_KEY)
	testing.expect(t, fi >= 0, "field node present")
	ti: i32 = -1
	for i in 0..<len(tr.nodes) {
		if tr.nodes[i].extra_idx < 0 { continue }
		e := &tr.extras[tr.nodes[i].extra_idx]
		if e.kind == .Text && ui.extra_text(tr, &e.data.(ui.Text_Extra)) == "abc" { ti = i32(i); break }
	}
	testing.expect(t, ti >= 0, "field text child present")
	if fi < 0 || ti < 0 { return }
	line_h := field_text_h(&ctx, field)
	inner_h := field.height.value - field.pad.t - field.pad.b
	line_y := (inner_h - line_h) * 0.5
	expected_y := tr.rects[fi].y + field.pad.t + line_y
	diff := f32(tr.rects[ti].y) - f32(expected_y)
	if diff < 0 { diff = -diff }
	testing.expectf(t, diff < 0.01, "text centered vertically (got %.2f expected %.2f)", f32(tr.rects[ti].y), f32(expected_y))
	testing.expect(t, tr.rects[ti].y > tr.rects[fi].y + field.pad.t, "text below the top padding when centered")

	// focused caret uses the same vertical line offset
	_ = ti_frame_full(&ctx, &st, field, opts, 32, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 48, TI_KEY)
	tr = ui.cur_tree(&ctx)
	fi = find_node_index(&ctx, TI_KEY)
	caret_found := false
	for i in 0..<len(tr.nodes) {
		if tr.nodes[i].key == 0 && tr.sizes[i].x == 1 && tr.sizes[i].y == line_h {
			caret_found = true
			cdiff := f32(tr.rects[i].y) - f32(expected_y)
			if cdiff < 0 { cdiff = -cdiff }
			testing.expectf(t, cdiff < 0.01, "caret at centered line offset (got %.2f)", f32(tr.rects[i].y))
			break
		}
	}
	testing.expect(t, caret_found, "caret drawn")
}

@(test)
test_text_input_click_outside_unfocuses_and_wakes :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, ctx.focus_id_prev == TI_KEY, "field focused")

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{390, 90}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, ctx.focus_id_prev == 0, "click outside clears focus")
	testing.expect(t, ctx.wake_at_ms == 48, "focus change wakes the next frame")
	res := ti_frame_full(&ctx, &st, field, opts, 64)
	testing.expect(t, res.focus_lost, "focus_lost fires on the next frame")
}

@(test)
test_text_input_click_modal_card_unfocuses :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	_ = ti_card_frame(&ctx, &st, opts, 0, false)
	_ = ti_card_frame(&ctx, &st, opts, 16, true)
	_ = ti_card_frame(&ctx, &st, opts, 32, false)
	testing.expect(t, ctx.focus_id_prev == TI_KEY, "field focused")
	ci := find_node_index(&ctx, TI_CARD)
	card := ui.cur_tree(&ctx).rects[ci]
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{card.x + card.w - 2, card.y + card.h - 2}, button = .Left})
	_ = ti_card_frame(&ctx, &st, opts, 48, false)
	testing.expect(t, ctx.focus_id_prev == 0, "modal card press unfocuses the field")
	testing.expect(t, ctx.wake_at_ms == 48, "unfocus wakes the next frame")
}

@(test)
test_text_input_click_transfers_focus_either_order :: proc(t: ^testing.T) {
	run :: proc(t: ^testing.T, first_is_a: bool) {
		ctx := ti_ctx()
		defer ui.destroy_context(&ctx)
		st_a, st_b: Text_Input_State
		defer delete(st_a.text)
		defer delete(st_b.text)
		opts := text_input_default()
		ti_two_frame(&ctx, &st_a, &st_b, opts, 0, 0)
		focused := first_is_a ? TI_A : TI_B
		target := first_is_a ? TI_B : TI_A
		ti_two_frame(&ctx, &st_a, &st_b, opts, 16, focused)
		ti_two_frame(&ctx, &st_a, &st_b, opts, 32, 0)
		testing.expect(t, ctx.focus_id_prev == focused, "first field focused")
		ti := find_node_index(&ctx, target)
		r := ui.cur_tree(&ctx).rects[ti]
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{r.x + 10, r.y + 10}, button = .Left})
		ti_two_frame(&ctx, &st_a, &st_b, opts, 48, 0)
		testing.expect(t, ctx.focus_id_prev == target, "click transfers focus to the other field")
		ti_two_frame(&ctx, &st_a, &st_b, opts, 64, 0)
		testing.expect(t, ctx.focus_id_prev == target, "new focus persists")
	}
	run(t, true)
	run(t, false)
}

@(test)
test_caret_blink_schedules_wake_and_field_blinks :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	line_h := field_text_h(&ctx, field)
	_ = ti_frame_full(&ctx, &st, field, opts, 0)

	// direct blink scheduling
	ctx.now_ms = 100
	ctx.wake_at_ms = -1
	ui.caret_blink_restart(&ctx)
	testing.expect(t, ui.caret_blink_on(&ctx), "first 530 ms on")
	testing.expect(t, ctx.wake_at_ms == 630, "wake at the next toggle")
	ctx.now_ms = 630
	ctx.wake_at_ms = -1
	testing.expect(t, !ui.caret_blink_on(&ctx), "second half off")
	testing.expect(t, ctx.wake_at_ms == 1160, "next toggle wake")
	ctx.now_ms = 1160
	ctx.wake_at_ms = -1
	testing.expect(t, ui.caret_blink_on(&ctx), "third half on")

	// focused field: caret drawn on the on phase, hidden on the off phase
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, ti_has_caret(&ctx, line_h), "caret drawn when focus arrives")
	_ = ti_frame_full(&ctx, &st, field, opts, 32 + 530)
	testing.expect(t, !ti_has_caret(&ctx, line_h), "caret hidden during the off phase")
	testing.expect(t, ctx.wake_at_ms == 32 + 1060, "field blink schedules the next toggle")
	_ = ti_frame_full(&ctx, &st, field, opts, 32 + 1060)
	testing.expect(t, ti_has_caret(&ctx, line_h), "caret returns on the next on phase")
}

@(test)
test_chords_pass_through_focused_text_input :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)

	// F5 is a non-typing ui.chord and fires while the input holds focus
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .F5})
	ui.begin_frame(&ctx, {400, 100}, 1, 48)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
	_ = text_input(&ctx, TI_KEY, field, opts, &st)
	testing.expect(t, ctx.focus_id_prev == TI_KEY, "field still has effective focus")
	testing.expect(t, ui.chord(&ctx, ui.Chord_Spec{code = .F5}), "F5 ui.chord passes through the focused input")
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)

	// Ctrl+Shift+C is not swallowed by the input's exact Ctrl+C handler
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Unknown, base = 'c', mods = ui.Mods_Ctrl | ui.Mods_Shift})
	ui.begin_frame(&ctx, {400, 100}, 1, 64)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
	_ = text_input(&ctx, TI_KEY, field, opts, &st)
	testing.expect(t, ctx.focus_id_prev == TI_KEY, "field still has effective focus")
	testing.expect(t, ui.chord(&ctx, ui.Chord_Spec{base = 'c', mods = ui.Mods_Ctrl | ui.Mods_Shift}), "Ctrl+Shift+C reaches the app ui.chord")
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
}

@(test)
test_text_input_arrival_order_edits :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	_ = ti_frame(&ctx, &st, opts, 0)
	_ = ti_frame(&ctx, &st, opts, TI_KEY)
	_ = ti_frame(&ctx, &st, opts)
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "ab"})
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "c"})
	_ = ti_frame(&ctx, &st, opts)
	testing.expect(t, string(st.text[:]) == "acb", "Text/Left/Text apply in arrival order")
}

@(test)
test_text_input_normalize_after_truncation :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	ti_set_text(&st, "hello")
	st.anchor = 5
	st.head = 5
	_ = ti_frame(&ctx, &st, opts, 0)
	// external truncation leaves offsets past the end
	resize(&st.text, 2)
	st.text[0] = 'h'
	st.text[1] = 'e'
	st.anchor = 4
	st.head = 5
	_ = ti_frame(&ctx, &st, opts, 16)
	testing.expect(t, st.anchor == 2 && st.head == 2, "normalize clamps offsets after external truncation")
	// mid-rune offset snaps down to a rune boundary
	clear(&st.text)
	append(&st.text, 0xC3, 0xA9) // U+00E9
	st.anchor = 1
	st.head = 1
	normalize(&st)
	testing.expect(t, st.head == 0 && st.anchor == 0, "normalize snaps mid-rune offsets down")
}

@(test)
test_text_input_word_delete_and_max_len_and_controls :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "foo bar")
	st.anchor = 7
	st.head = 7
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	key_ev(&ctx, .Backspace, ui.Mods_Ctrl)
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, string(st.text[:]) == "foo", "Ctrl+Backspace deletes the word and separator")
	// Ctrl+Delete from the space eats the separator and next word
	clear(&st.text)
	ti_set_text(&st, "foo bar")
	st.anchor = 3
	st.head = 3
	key_ev(&ctx, .Delete, ui.Mods_Ctrl)
	_ = ti_frame_full(&ctx, &st, field, opts, 64)
	testing.expect(t, string(st.text[:]) == "foo", "Ctrl+Delete deletes the following word")

	// max_len stops on a rune boundary
	clear(&st.text)
	st.anchor = 0
	st.head = 0
	opts_lim := opts
	opts_lim.max_len = 3
	type_text(&ctx, "aéx")
	_ = ti_frame_full(&ctx, &st, field, opts_lim, 80)
	testing.expect(t, string(st.text[:]) == "aé", "max_len truncates on a rune boundary")

	// control characters are stripped from inserted text
	clear(&st.text)
	st.anchor = 0
	st.head = 0
	type_text(&ctx, "ab\r\ncd\te\x7f")
	_ = ti_frame_full(&ctx, &st, field, opts, 96)
	testing.expect(t, string(st.text[:]) == "abcde", "control characters are filtered on insert")
}

@(test)
test_text_input_unfocused_selection_hidden_and_shrink_reclamp :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "hello")
	st.anchor = 0
	st.head = 3
	_ = ti_frame_full(&ctx, &st, field, opts, 0, 0, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 32, 0, style)
	tr := ui.cur_tree(&ctx)
	sel_boxes := 0
	for i in 0..<len(tr.nodes) { if tr.bgs[i] == style.sel_color { sel_boxes += 1 } }
	testing.expect(t, sel_boxes > 0, "focused selection highlight drawn")
	// focus elsewhere (takes effect next frame)
	_ = ti_frame_full(&ctx, &st, field, opts, 48, 0xBEEF, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 64, 0xBEEF, style)
	tr = ui.cur_tree(&ctx)
	sel_boxes = 0
	for i in 0..<len(tr.nodes) { if tr.bgs[i] == style.sel_color { sel_boxes += 1 } }
	testing.expect(t, sel_boxes == 0, "unfocused selection highlight hidden")

	// long text scrolled at the end, then shrunk: scroll_x reclamps
	clear(&st.text)
	for i in 0..<40 { append(&st.text, 'a') }
	st.anchor = 40
	st.head = 40
	_ = ti_frame_full(&ctx, &st, field, opts, 80, TI_KEY, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 96, TI_KEY, style)
	testing.expect(t, st.scroll_x > 0, "long text scrolled to keep the caret visible")
	resize(&st.text, 2)
	st.text[0] = 'h'
	st.text[1] = 'i'
	st.anchor = 2
	st.head = 2
	_ = ti_frame_full(&ctx, &st, field, opts, 112, TI_KEY, style)
	testing.expect(t, st.scroll_x == 0, "scroll_x reclamps after deletion")
}

@(test)
test_text_input_preedit_split_clause_and_advance :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	ti_set_text(&st, "abcd")
	st.anchor = 2
	st.head = 2
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	// inactive: one label with the whole text (single-run shaping)
	labels := collect_labels(&ctx)
	defer delete(labels)
	testing.expect(t, len(labels) == 1 && labels[0].text == "abcd", "inactive field shapes one full-text label")

	// active preedit: split prefix | preedit | suffix
	ui.push_event(&ctx, ui.Event{kind = .Ime_Preedit, text = "XY", ime_cursor = 0, ime_cursor_end = 1})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	labels2 := collect_labels(&ctx)
	defer delete(labels2)
	prefix_i, pre_i, suffix_i := -1, -1, -1
	for li in 0..<len(labels2) {
		switch labels2[li].text {
		case "ab": prefix_i = li
		case "XY": pre_i = li
		case "cd": suffix_i = li
		}
	}
	testing.expect(t, prefix_i >= 0 && pre_i >= 0 && suffix_i >= 0, "preedit active splits into three labels")
	if prefix_i >= 0 && pre_i >= 0 && suffix_i >= 0 {
		testing.expect(t, labels2[pre_i].x - labels2[prefix_i].x == 16, "preedit starts at prefix width")
		testing.expect(t, labels2[suffix_i].x - labels2[pre_i].x == 16, "suffix starts after preedit width")
	}
	testing.expect(t, st.last_caret_x == 32, "caret advances by preedit width")
	tr := ui.cur_tree(&ctx)
	clause_found := false
	clause_x: ui.Px
	for i in 0..<len(tr.nodes) {
		if tr.sizes[i].y == 2 && tr.sizes[i].x == 8 {
			clause_found = true
			clause_x = tr.rects[i].x
			break
		}
	}
	testing.expect(t, clause_found, "2 px solid target clause underline drawn for [begin..end]")
	dash_found := false
	overlap := false
	for i in 0..<len(tr.nodes) {
		if tr.sizes[i].y != 1 || tr.sizes[i].x <= 0 { continue }
		dash_found = true
		r := tr.rects[i]
		if r.x < clause_x + 8 && r.x + r.w > clause_x { overlap = true }
	}
	testing.expect(t, dash_found, "dashed composition underline drawn")
	testing.expect(t, !overlap, "dashes skip the target clause range")
	testing.expect(t, ui.key_take(&ctx, .Enter, 0, 0) == false, "no stray keys")
}

@(test)
test_text_input_placeholder_color_and_no_select :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	opts.placeholder = "hint"
	style.placeholder_color = ui.pack_srgb8(11, 22, 33, 255)
	_ = ti_frame(&ctx, &st, opts, 0, style)
	labels := collect_labels(&ctx)
	defer delete(labels)
	found := false
	for l in labels {
		if l.text == "hint" {
			found = true
			testing.expect(t, l.color == style.placeholder_color, "placeholder uses placeholder_color")
		}
	}
	testing.expect(t, found, "placeholder label declared")
	tr := ui.cur_tree(&ctx)
	for i in 0..<len(tr.nodes) {
		ei := tr.nodes[i].extra_idx
		if ei < 0 || int(ei) >= len(tr.extras) { continue }
		if tr.extras[ei].kind == .Text {
			testing.expect(t, ui.node_flag(&tr.nodes[i], .No_Select), "text_input internal labels opt out of selection")
		}
	}

	// typed text uses text_color, not placeholder_color
	ti_set_text(&st, "abc")
	style.text_color = ui.pack_srgb8(200, 201, 202, 255)
	_ = ti_frame(&ctx, &st, opts, 0, style)
	labels2 := collect_labels(&ctx)
	defer delete(labels2)
	found2 := false
	for l in labels2 {
		if l.text == "abc" {
			found2 = true
			testing.expect(t, l.color == style.text_color, "non-placeholder text keeps text_color")
		}
	}
	testing.expect(t, found2, "typed label declared")
}

@(test)
test_text_input_caret_blink_restarts_on_navigation :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "ab")
	st.head = 2
	st.anchor = 2
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, ctx.caret_blink_stamp == 32, "focus arrival restarts blink")
	key_ev(&ctx, .Left)
	_ = ti_frame_full(&ctx, &st, field, opts, 150)
	testing.expect(t, st.head == 1, "Left moved the caret")
	testing.expect(t, ctx.caret_blink_stamp == 150, "caret navigation restarts blink")
	key_ev(&ctx, .End)
	_ = ti_frame_full(&ctx, &st, field, opts, 300)
	testing.expect(t, ctx.caret_blink_stamp == 300, "End navigation restarts blink")
}

@(test)
test_text_input_word_delete_underscore_and_punctuation :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)

	// underscore is one word: Ctrl+Backspace eats the whole identifier
	clear(&st.text); ti_set_text(&st, "foo_bar baz")
	st.anchor = 7; st.head = 7
	key_ev(&ctx, .Backspace, ui.Mods_Ctrl)
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, string(st.text[:]) == " baz", "Ctrl+Backspace treats foo_bar as one word")

	// trailing whitespace after punctuation eats the punctuation run too
	clear(&st.text); ti_set_text(&st, "foo.   ")
	st.anchor = 7; st.head = 7
	key_ev(&ctx, .Backspace, ui.Mods_Ctrl)
	_ = ti_frame_full(&ctx, &st, field, opts, 64)
	testing.expect(t, string(st.text[:]) == "foo", "Ctrl+Backspace eats punctuation + trailing spaces")

	// Ctrl+Delete from whitespace eats the following punctuation run
	clear(&st.text); ti_set_text(&st, "foo ...")
	st.anchor = 3; st.head = 3
	key_ev(&ctx, .Delete, ui.Mods_Ctrl)
	_ = ti_frame_full(&ctx, &st, field, opts, 80)
	testing.expect(t, string(st.text[:]) == "foo", "Ctrl+Delete eats spaces + punctuation run")
}

@(test)
test_text_input_ime_delete_surrounding_clamps_bytes :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	// "aé" = 3 bytes; caret at end
	append(&st.text, 'a', 0xC3, 0xA9)
	st.anchor = 3; st.head = 3
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	ui.push_event(&ctx, ui.Event{kind = .Ime_Delete_Surrounding, before_bytes = 1})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	testing.expect(t, string(st.text[:]) == "a", "mid-rune byte length snaps to rune boundary")
	clear(&st.text); ti_set_text(&st, "abc")
	st.anchor = 1; st.head = 1
	ui.push_event(&ctx, ui.Event{kind = .Ime_Delete_Surrounding, before_bytes = 99, after_bytes = 99})
	_ = ti_frame_full(&ctx, &st, field, opts, 64)
	testing.expect(t, len(st.text) == 0, "byte bounds clamp to the text")
}

@(test)
test_ime_caret_committed_on_focus_arrival_frame :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	line_h := field_text_h(&ctx, field)
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	testing.expect(t, ctx.ime_key == 0, "no IME owner before effective focus")
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, ctx.ime_key == TI_KEY, "restore claim takes IME ownership on focus arrival")
	testing.expect(t, ctx.ime_caret.w == 1 && ctx.ime_caret.h == line_h, "caret rect committed after resolve_ime in the same frame")
}

@(test)
test_text_input_hover_border_and_caret_color :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "abc")
	st.anchor = 3
	st.head = 3
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	style.border = ui.pack_srgb8(10, 20, 30, 255)
	style.border_hover = ui.pack_srgb8(40, 50, 60, 255)
	style.focus_border = ui.pack_srgb8(70, 80, 90, 255)
	style.caret_color = ui.pack_srgb8(9, 8, 7, 255)
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}

	// Frame 1 supplies the hit geometry; frame 2 hovers the unfocused field.
	_ = ti_frame_full(&ctx, &st, field, opts, 0, 0, style)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{20, 10}})
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY, style)
	fi := find_node_index(&ctx, TI_KEY)
	testing.expect(t, fi >= 0)
	if fi >= 0 {
		wd := ui.node_walk_decor(ui.cur_tree(&ctx), fi)
		testing.expect(t, wd != nil && wd.border_color == style.border_hover, "hovered field uses border_hover")
	}

	// Frame 3 is focused (focus arbitrated from frame 2) and still hovered:
	// the focused border wins, and the caret uses caret_color.
	_ = ti_frame_full(&ctx, &st, field, opts, 32, 0, style)
	fi = find_node_index(&ctx, TI_KEY)
	if fi >= 0 {
		wd := ui.node_walk_decor(ui.cur_tree(&ctx), fi)
		testing.expect(t, wd != nil && wd.border_color == style.focus_border, "focused border beats hover border")
	}
	line_h := field_text_h(&ctx, field)
	tr := ui.cur_tree(&ctx)
	caret_col := ui.Packed_Color(0)
	for i in 0..<len(tr.nodes) {
		if tr.sizes[i].x == 1 && tr.sizes[i].y == line_h && tr.nodes[i].extra_idx < 0 {
			caret_col = tr.bgs[i]
		}
	}
	testing.expect(t, caret_col == style.caret_color, "caret uses caret_color")
}

@(test)
test_text_input_selection_text_color :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "abcdef")
	st.anchor = 1
	st.head = 4
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	style.sel_text_color = ui.pack_srgb8(11, 22, 33, 255)
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0, TI_KEY, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY, style)

	tr := ui.cur_tree(&ctx)
	found := false
	for i in 0..<len(tr.nodes) {
		ei := tr.nodes[i].extra_idx
		if ei < 0 || int(ei) >= len(tr.extras) || tr.extras[ei].kind != .Text { continue }
		te := &tr.extras[ei].data.(ui.Text_Extra)
		if ui.extra_text(tr, te) != "abcdef" { continue }
		found = true
		testing.expect(t, te.sel_text_color == style.sel_text_color, "internal label carries sel_text_color")
		testing.expect(t, te.sel_lo == 1 && te.sel_hi == 4, "selected glyph range set on internal label")
	}
	testing.expect(t, found, "text label found")
}

@(test)
test_text_input_custom_mask_glyph_and_hinting :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "secret")
	testing.expect(t, password_mask(&ctx, &st, '*') == "******", "one custom glyph per rune")
	testing.expect(t, len(password_mask(&ctx, &st, 'é')) == 12, "multi-byte mask glyph repeated per rune")
	testing.expect(t, mask_byte_of(&st, 2, 2) == 4, "display offset scales by mask glyph byte length")
	testing.expect(t, len(password_mask(&ctx, &st, 0)) == 18, "zero mask glyph falls back to U+2022")

	opts := text_input_default()
	style := text_input_style_default(&ctx)
	opts.password = true
	style.mask_glyph = '*'
	style.sel_text_color = ui.pack_srgb8(44, 55, 66, 255)
	st.anchor = 0
	st.head = 2
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0, TI_KEY, style)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY, style)

	tr := ui.cur_tree(&ctx)
	found := false
	for i in 0..<len(tr.nodes) {
		ei := tr.nodes[i].extra_idx
		if ei < 0 || int(ei) >= len(tr.extras) || tr.extras[ei].kind != .Text { continue }
		te := &tr.extras[ei].data.(ui.Text_Extra)
		if ui.extra_text(tr, te) != "******" { continue }
		found = true
		testing.expect(t, te.sel_lo == 0 && te.sel_hi == 2, "selection range maps through the custom mask glyph")
		testing.expect(t, te.sel_text_color == style.sel_text_color, "masked label keeps selection tint")
		testing.expect(t, te.style_idx >= 0 && int(te.style_idx) < len(tr.text_styles))
		if te.style_idx >= 0 && int(te.style_idx) < len(tr.text_styles) {
			testing.expect(t, tr.text_styles[te.style_idx].hinting == .Off, "mask glyphs draw unhinted")
		}
	}
	testing.expect(t, found, "masked label uses custom glyph")
}

@(test)
test_text_input_custom_mask_click_mapping_real_cache :: proc(t: ^testing.T) {
	ctx, cache, face := inline_test_ctx(t)
	defer inline_test_destroy(&ctx, cache)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "abcd")
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	opts.password = true
	style.mask_glyph = 'é'
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font = face, font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0, 0, style)
	fi := find_node_index(&ctx, TI_KEY)
	testing.expect(t, fi >= 0)
	if fi < 0 { return }
	r := ui.cur_tree(&ctx).rects[fi]
	// Two displayed glyphs = two 'é' runes; clicking past the midpoint of
	// the second glyph lands at real byte offset 2.
	run2 := txt.shape_run_params(cache, "éé", face, 16, txt.shape_params(0, false))
	// default clip inset is 10 logical px at scale 1
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{ui.Px(f32(r.x) + 10 + run2.width * 0.8), ui.Px(f32(r.y) + f32(r.h) * 0.5)}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 16, 0, style)
	testing.expectf(t, st.head == 2 && st.anchor == 2, "click maps through multi-byte mask glyphs (head %d)", st.head)
}

@(test)
test_text_input_clip_inset_configurable :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	ti_set_text(&st, "abc")
	opts := text_input_default()
	style := text_input_style_default(&ctx)
	field := ui.Options{
		width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16,
		pad = ui.Inset{l = 8, r = 6},
	}
	clip_rect :: proc(ctx: ^ui.Context) -> (ui.Rect, bool) {
		tr := ui.cur_tree(ctx)
		fi := find_node_index(ctx, TI_KEY)
		if fi < 0 { return {}, false }
		for i in 0..<len(tr.nodes) {
			if tr.nodes[i].parent == fi &&
			   ui.Clip_Mode((tr.decl[i].header >> 15) & 3) == .Local {
				return tr.rects[i], true
			}
		}
		return {}, false
	}
	close_to :: proc(a, b: f32) -> bool {
		d := a - b
		if d < 0 { d = -d }
		return d < 0.01
	}

	// nil = 10 logical px per side.
	_ = ti_frame_full(&ctx, &st, field, opts, 0, 0, style)
	cr, ok := clip_rect(&ctx)
	testing.expect(t, ok, "text clip window declared")
	if ok {
		testing.expect(t, close_to(f32(cr.x), 18), "default inset 10 after pad 8")
		testing.expect(t, close_to(f32(cr.w), 200 - 8 - 6 - 20), "default inset removes 10 per side")
		tr := ui.cur_tree(&ctx)
		fi := find_node_index(&ctx, TI_KEY)
		ci := i32(-1)
		for i in 0..<len(tr.nodes) {
			if tr.nodes[i].parent == fi && close_to(f32(tr.rects[i].x), 18) { ci = i32(i) }
		}
		label_parent_ok := false
		for i in 0..<len(tr.nodes) {
			if tr.nodes[i].extra_idx < 0 { continue }
			e := &tr.extras[tr.nodes[i].extra_idx]
			if e.kind == .Text && ui.extra_text(tr, &e.data.(ui.Text_Extra)) == "abc" &&
			   ci >= 0 && tr.nodes[i].parent == ci {
				label_parent_ok = true
			}
		}
		testing.expect(t, label_parent_ok, "text label lives inside the clip window")
	}

	// Explicit physical inset.
	style.clip_inset = ui.Px(4)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, 0, style)
	cr, ok = clip_rect(&ctx)
	if ok {
		testing.expect(t, close_to(f32(cr.x), 12), "custom inset 4 after pad 8")
		testing.expect(t, close_to(f32(cr.w), 200 - 8 - 6 - 8), "custom inset removes 4 per side")
	}

	// Explicit zero disables the inset (clip still stops at the content box).
	style.clip_inset = ui.Px(0)
	_ = ti_frame_full(&ctx, &st, field, opts, 32, 0, style)
	cr, ok = clip_rect(&ctx)
	if ok {
		testing.expect(t, close_to(f32(cr.x), 8), "zero inset starts at pad")
		testing.expect(t, close_to(f32(cr.w), 200 - 8 - 6), "zero inset keeps full inner width")
	}

	// Default scales with the context scale (2x -> 20 physical px).
	opts = text_input_default()
	ui.begin_frame(&ctx, {400, 100}, 2, 48)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
	_ = text_input(&ctx, TI_KEY, field, opts, &st)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	cr, ok = clip_rect(&ctx)
	if ok {
		testing.expect(t, close_to(f32(cr.x), 8 + 20), "default inset scales with ctx.scale")
	}
}


@(test)
test_focus_lost_releases_grab_and_clears_preedit :: proc(t: ^testing.T) {
	ctx := ti_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	field := ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24), font_size = 16}
	_ = ti_frame_full(&ctx, &st, field, opts, 0)
	_ = ti_frame_full(&ctx, &st, field, opts, 16, TI_KEY)
	_ = ti_frame_full(&ctx, &st, field, opts, 32)
	testing.expect(t, ui.ime_owned_by(&ctx, TI_KEY), "focused field owns IME")
	ui.push_event(&ctx, ui.Event{kind = .Ime_Preedit, text = "ka", ime_cursor = 2})
	_ = ti_frame_full(&ctx, &st, field, opts, 48)
	_, _, _, active := ui.ime_preedit(&ctx)
	testing.expect(t, active, "preedit active before focus loss")

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Left})
	_ = ti_frame_full(&ctx, &st, field, opts, 64)
	testing.expect(t, .Left in ctx.mouse_down, "press holds the button")

	ui.push_event(&ctx, ui.Event{kind = .Focus_Lost})
	ui.begin_frame(&ctx, {400, 100}, 1, 80)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(100)})
	_ = text_input(&ctx, TI_KEY, field, opts, &st)
	testing.expect(t, ctx.mouse_down == {}, "focus loss clears mouse_down")
	_, _, _, active2 := ui.ime_preedit(&ctx)
	testing.expect(t, !active2, "focus loss clears preedit")
	s := ui.signal(&ctx, TI_KEY)
	testing.expect(t, s.released, "focus loss releases the grab")
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
}

@(test)
test_text_input_leading_trailing_slots :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	TI :: u64(0x5EA8C401)
	CLR :: u64(0x5EA8C402)
	st: Text_Input_State
	defer delete(st.text)
	append(&st.text, 'h', 'i')
	st.head = 2
	st.anchor = 2

	Slot_Ctx :: struct {
		st:        ^Text_Input_State,
		clear_key: u64,
		cleared:   bool,
	}
	sctx := Slot_Ctx{st = &st, clear_key = CLR}

	draw_leading :: proc(ctx: ^ui.Context, user: rawptr) {
		ui.label(ctx, "Q", ui.Options{wrap = .None, hit = .Ignore})
	}
	draw_trailing :: proc(ctx: ^ui.Context, user: rawptr) {
		sc := cast(^Slot_Ctx)user
		if len(sc.st.text) == 0 { return }
		if ui.signal(ctx, sc.clear_key).left_clicked {
			clear(&sc.st.text)
			sc.st.anchor = 0
			sc.st.head = 0
			sc.cleared = true
		}
		ui.box(ctx, ui.Options{key = sc.clear_key, width = ui.sizing_fixed(18), height = ui.sizing_fixed(18), clickable = true})
	}

	frame :: proc(ctx: ^ui.Context, sc: ^Slot_Ctx, now: i64) {
		ui.begin_frame(ctx, {300, 80}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(80)})
		opts := text_input_default()
		opts.placeholder = "Filter…"
		opts.leading = draw_leading
		opts.trailing = draw_trailing
		opts.trailing_user = sc
		_ = text_input(ctx, TI, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(30)}, opts, sc.st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	frame(&ctx, &sctx, 0)
	frame(&ctx, &sctx, 16)
	cp := widget_center(&ctx, CLR)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = cp, button = .Left})
	frame(&ctx, &sctx, 32)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = cp, button = .Left})
	frame(&ctx, &sctx, 48)
	testing.expect(t, sctx.cleared && len(st.text) == 0, "trailing clear slot clicks inside text_input")
}

@(test)
test_text_input_on_filter :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	st: Text_Input_State
	defer text_input_state_destroy(&st)

	K :: u64(0xF1173001)
	max_dec := 2

	step :: proc(ctx: ^ui.Context, st: ^Text_Input_State, opts: Text_Input_Opts, now: i64) -> Text_Input_Result {
		ui.begin_frame(ctx, {300, 60}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(60)})
		res := text_input(ctx, K, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(30)}, opts, st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return res
	}

	dec_opts := Text_Input_Opts{on_filter = text_filter_decimal, filter_user = &max_dec}
	_ = step(&ctx, &st, dec_opts, 0)
	cp := widget_center(&ctx, K)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = cp, button = .Left})
	_ = step(&ctx, &st, dec_opts, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = cp, button = .Left})
	_ = step(&ctx, &st, dec_opts, 24)

	// Valid decimal accepted.
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "12.34"})
	r1 := step(&ctx, &st, dec_opts, 32)
	testing.expect(t, r1.changed && string(st.text[:]) == "12.34", "valid 2-decimal number accepted")

	// Extra decimal digit rejected and caret/changed rolled back.
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "5"})
	r2 := step(&ctx, &st, dec_opts, 48)
	testing.expect(t, !r2.changed && string(st.text[:]) == "12.34" && st.head == 5, "3rd decimal digit rejected")

	// Non-numeric rejected.
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "a"})
	r3 := step(&ctx, &st, dec_opts, 64)
	testing.expect(t, !r3.changed && string(st.text[:]) == "12.34", "letter rejected by decimal filter")

	// Uppercase transform mutates in place.
	clear(&st.text); st.head = 0; st.anchor = 0
	up_opts := Text_Input_Opts{on_filter = text_filter_uppercase}
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "abC9"})
	r4 := step(&ctx, &st, up_opts, 80)
	testing.expect(t, r4.changed && string(st.text[:]) == "ABC9", "uppercase filter transforms in place")
}

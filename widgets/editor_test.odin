package widgets

import "core:testing"
import "core:mem"
import ui "chiib:ui"
import buf "chiib:buffer"
import r "chiib:render"
import t "chiib:text"

ED_KEY :: u64(0xED175705)

typo_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

typo_te :: proc(ctx: ^ui.Context, key: u64) -> (^ui.Text_Extra, bool) {
	idx, ok := ui.lookup_cur(ctx, key)
	if !ok { return nil, false }
	tt := ui.cur_tree(ctx)
	n := &tt.nodes[idx]
	if n.extra_idx < 0 || int(n.extra_idx) >= len(tt.extras) { return nil, false }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return nil, false }
	return &e.data.(ui.Text_Extra), true
}


ed_ctx :: proc() -> ui.Context {
	c := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.keymap_init(&c)
	return c
}

ed_frame :: proc(ctx: ^ui.Context, st: ^Editor_State, eo: Editor_Style, focus: bool = false) -> Editor_Result {
	ui.begin_frame(ctx, {480, 320}, 1, 0)
	if focus { ui.set_focus(ctx, ED_KEY) }
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	res := editor(ctx, ED_KEY, ui.Options{width = ui.sizing_fixed(460), height = ui.sizing_fixed(300)}, eo, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return res
}

ed_text :: proc(st: ^Editor_State) -> bool {
	got := buf.document_text(&st.doc)
	defer delete(got)
	return got == "hello\nworld foo\nbar"
}

@(test)
test_editor_typing_and_ops :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello\nworld foo\nbar")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}

	_ = ed_frame(&ctx, &st, eo, true) // focus arbitrates in
	type_text(&ctx, "!")
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 20, "typed at caret (doc end)")

	// Home goes to line start; typing inserts there
	key_ev(&ctx, .Home)
	_ = ed_frame(&ctx, &st, eo)
	// caret was at end; Home -> line start of "bar" = 16
	testing.expect(t, st.doc.sel.head == 16, "home to line start")
	type_text(&ctx, "X")
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	defer delete(got)
	testing.expect(t, got == "hello\nworld foo\nXbar!", "insert at line start")

	// Ctrl+A selects all; Delete clears (via Backspace selection path)
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'a')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.doc.sel.anchor == 0 && st.doc.sel.head == buf.document_len(&st.doc), "ctrl+a")
	key_ev(&ctx, .Backspace)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 0, "backspace deletes selection")

	// undo restores, redo reapplies
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'z')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) > 0, "undo")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'y')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 0, "redo")
}

@(test)
test_editor_tab_modes_and_escape :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("ab")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}

	// Insert mode: Tab inserts a tab character
	_ = ed_frame(&ctx, &st, eo, true)
	key_ev(&ctx, .Tab)
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	testing.expect(t, got == "ab\t", "insert mode tab inserts")
	delete(got)

	// Escape never consumed by the editor
	key_ev(&ctx, .Escape)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, ui.key_take(&ctx, .Escape, 0, 0), "escape left for the app")

	// Navigate mode: Tab moves focus instead of inserting
	st.tab_mode = .Navigate
	len_before := buf.document_len(&st.doc)
	key_ev(&ctx, .Tab)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == len_before, "navigate mode: no insert")
	testing.expect(t, !ui.key_take(&ctx, .Tab, 0, 0), "tab consumed by editor nav")
}

@(test)
test_editor_read_only_and_clipboard :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("secret text")
	defer editor_state_destroy(&st)
	st.read_only = true
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo, true)

	type_text(&ctx, "X")
	key_ev(&ctx, .Backspace)
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	defer delete(got)
	testing.expect(t, got == "secret text", "read-only ignores edits")

	// copy still works read-only
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'a')
	_ = ed_frame(&ctx, &st, eo)
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'c')
	_ = ed_frame(&ctx, &st, eo)
	cb, ok := ui.clipboard_get(&ctx)
	testing.expect(t, ok && cb == "secret text", "copy works read-only")

	// cut does not
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'x')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 11, "cut ignored read-only")

	// paste does not
	ui.clipboard_set(&ctx, "P")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'v')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 11, "paste ignored read-only")
}

@(test)
test_editor_line_map_remeasures_changed_only :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("one\ntwo\nthree\nfour")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.lmap.stats.measured == 4, "first sync measures all")
	testing.expect(t, st.lmap.total == 4)

	// same version: nothing re-measures (stats stay at the last sync)
	stats_before := editor_layout_stats(&st)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, editor_layout_stats(&st) == stats_before, "same version does not resync")

	// edit one line: only it re-measures (hash diff)
	buf.edit_free(buf.document_replace(&st.doc, 4, 7, "TWO!!"))
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.lmap.stats.measured == 1, "only the changed line re-measures")
	testing.expect(t, st.lmap.total == 4)
	maxw := editor_max_line_width(&st)
	testing.expect(t, maxw > 0, "max width tracked")
}

@(test)
test_editor_wrap_rows :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("aaaa bbbb cccc dddd\neeee")
	defer editor_state_destroy(&st)
	testing.expect(t, st.wrap == .None, "editor_state_new defaults to .None")
	st.wrap = .Word
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.lmap.total >= 2, "wrapped: more rows than lines")
	testing.expect(t, editor_max_line_width(&st) == 0, "wrapped: no natural width")
	_ = ed_frame(&ctx, &st, eo, true)
	// vertical move in wrap mode stays in bounds
	key_ev(&ctx, .Up)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.doc.sel.head >= 0 && st.doc.sel.head <= buf.document_len(&st.doc))
}

@(test)
test_editor_wrap_modes_real_text :: proc(tst: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache

	// "alpha beta gamma" at 16px inside a narrow ~75px viewport:
	// - .None: 1 row, positive max width
	// - .Word: breaks cleanly at word boundaries ("alpha", "beta", "gamma")
	// - .Char: fills each row greedily, splitting mid-word
	st := editor_state_new("alpha beta gamma")
	defer editor_state_destroy(&st)
	eo := Editor_Style{font = face, pad_x = 4, pad_y = 4}
	run_frame :: proc(ctx: ^ui.Context, st: ^Editor_State, eo: Editor_Style) {
		ui.begin_frame(ctx, {80, 120}, 1, 0)
		_ = editor(ctx, 0xED9901, ui.Options{width = ui.sizing_fixed(80), height = ui.sizing_fixed(120), font = eo.font, font_size = 16}, eo, st)
		_ = ui.end_frame(ctx)
	}

	st.wrap = .None
	run_frame(&ctx, &st, eo)
	testing.expect(tst, st.lmap.total == 1, ".None keeps 1 row")
	testing.expect(tst, editor_max_line_width(&st) > 80, ".None tracks natural line width")

	st.wrap = .Word
	run_frame(&ctx, &st, eo)
	g_word := editor_geo(&ctx, ui.Options{font = face, font_size = 16}, eo, &st, 80, 120)
	rows_word := line_rows(&ctx, g_word, 0, "alpha beta gamma")
	defer delete(rows_word)
	testing.expect(tst, len(rows_word) == 3, ".Word wraps into 3 whole-word rows")
	if len(rows_word) == 3 {
		s := "alpha beta gamma"
		testing.expect(tst, s[rows_word[0].start:rows_word[0].vis_end] == "alpha", ".Word row 0")
		testing.expect(tst, s[rows_word[1].start:rows_word[1].vis_end] == "beta", ".Word row 1")
		testing.expect(tst, s[rows_word[2].start:rows_word[2].vis_end] == "gamma", ".Word row 2")
	}

	st.wrap = .Char
	run_frame(&ctx, &st, eo)
	g_char := editor_geo(&ctx, ui.Options{font = face, font_size = 16}, eo, &st, 80, 120)
	rows_char := line_rows(&ctx, g_char, 0, "alpha beta gamma")
	defer delete(rows_char)
	testing.expect(tst, len(rows_char) >= 2, ".Char wraps into >= 2 rows")
	if len(rows_char) >= 2 && len(rows_word) >= 1 {
		// .Char packs more characters onto row 0 than .Word's clean break after "alpha"
		testing.expect(tst, rows_char[0].vis_end > rows_word[0].vis_end, ".Char splits mid-word past .Word break")
	}
	testing.expect(tst, st.lmap.total == i32(len(rows_char)), "switching .Word -> .Char invalidates line map")
}

@(test)
test_editor_highlights_marks_version_gated :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello world hello")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)

	editor_set_marks(&st, []Editor_Mark{{lo = 0, hi = 5}, {lo = 12, hi = 17}})
	testing.expect(t, len(editor_marks(&st)) == 2, "marks live at their version")
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, len(editor_marks(&st)) == 2)

	// an edit moves the version: marks pause until re-set
	_ = buf.document_insert(&st.doc, "X", 0)
	testing.expect(t, len(editor_marks(&st)) == 0, "marks pause after edit (version gate)")
	_ = ed_frame(&ctx, &st, eo)

	editor_set_highlights(&st, []Editor_Highlight{{lo = 0, hi = 5, color = ui.pack_srgb8(255, 0, 0, 255)}})
	testing.expect(t, st.highlights_version == buf.document_version(&st.doc))
}

@(test)
test_editor_height_for :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("a\nb\nc")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	o := ui.Options{font_size = 16}
	_ = ed_frame(&ctx, &st, eo)
	h10 := editor_height_for(&ctx, &st, o, eo, 10)
	h2 := editor_height_for(&ctx, &st, o, eo, 2)
	testing.expect(t, h10 > h2, "height_for caps at max_rows")
	testing.expect(t, h2 > 0)
}

@(test)
test_find_searcher_contract :: proc(t: ^testing.T) {
	// case-insensitive, no overlap, whitespace aliasing
	matches := make([dynamic]ui.Find_Match)
	defer delete(matches)
	s := ui.find_new("one")
	defer ui.find_destroy(&s)
	ui.find_feed(&s, ui.find_piece_text(1, 0, "One two ONE one"), ui.collect_match, &matches)
	ui.find_finish(&s, ui.collect_match, &matches)
	testing.expect(t, len(matches) == 3, "case-insensitive matches")
	if len(matches) == 3 {
		testing.expect(t, matches[0].start.byte == 0 && matches[0].end.byte == 3)
		testing.expect(t, matches[1].start.byte == 8 && matches[1].end.byte == 11)
		testing.expect(t, matches[2].start.byte == 12 && matches[2].end.byte == 15)
	}

	clear(&matches)
	s2 := ui.find_new("aa")
	defer ui.find_destroy(&s2)
	ui.find_feed(&s2, ui.find_piece_text(1, 0, "aaaa"), ui.collect_match, &matches)
	ui.find_finish(&s2, ui.collect_match, &matches)
	testing.expect(t, len(matches) == 2, "matches do not overlap")

	clear(&matches)
	s3 := ui.find_new("abc def")
	defer ui.find_destroy(&s3)
	ui.find_feed(&s3, ui.find_piece_text(1, 0, "abc"), ui.collect_match, &matches)
	ui.find_feed(&s3, ui.find_piece_sep("\n"), ui.collect_match, &matches)
	ui.find_feed(&s3, ui.find_piece_text(2, 0, "def"), ui.collect_match, &matches)
	ui.find_finish(&s3, ui.collect_match, &matches)
	testing.expect(t, len(matches) == 1, "cross-source match through separator")
	if len(matches) == 1 {
		testing.expect(t, matches[0].start.src == 1 && matches[0].end.src == 2)
		testing.expect(t, matches[0].end.byte == 3)
	}

	clear(&matches)
	s4 := ui.find_new("abcdef")
	defer ui.find_destroy(&s4)
	ui.find_feed(&s4, ui.find_piece_text(1, 0, "abc"), ui.collect_match, &matches)
	ui.find_feed(&s4, ui.find_piece_break(), ui.collect_match, &matches)
	ui.find_feed(&s4, ui.find_piece_text(2, 0, "def"), ui.collect_match, &matches)
	ui.find_finish(&s4, ui.collect_match, &matches)
	testing.expect(t, len(matches) == 0, "break stops crossing")

	clear(&matches)
	s5 := ui.find_new("  abc  ")
	defer ui.find_destroy(&s5)
	ui.find_feed(&s5, ui.find_piece_text(1, 0, "say abc now"), ui.collect_match, &matches)
	ui.find_finish(&s5, ui.collect_match, &matches)
	testing.expect(t, len(matches) == 1 && matches[0].start.byte == 4, "query whitespace dropped")

	// in-document convenience
	d := buf.document_from_text("select x from t\nwhere x = 1\nselect y")
	defer buf.document_destroy(&d)
	clear(&matches)
	testing.expect(t, ui.find_in_document(&d, 7, "x", &matches))
	testing.expect(t, len(matches) == 2, "both x's found")
	if len(matches) == 2 {
		testing.expect(t, matches[0].start.src == 7)
	}
}

@(test)
test_area_fragments_and_selection :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	AREA :: u64(0xA12EA)
	L1 :: u64(0xA12E1)
	L2 :: u64(0xA12E2)
	LH :: u64(0xA12E3)
	activate :: proc(ctx: ^ui.Context) {
		ui.begin_frame(ctx, {480, 320}, 1, 0)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.selection_area_begin(ctx, ui.Options{key = AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		ui.label(ctx, "hello world", ui.Options{key = L1, font_size = 16, has_text_sep = true, text_sep = " "})
		ui.label(ctx, "hidden", ui.Options{key = LH, font_size = 16, no_select = true})
		ui.label(ctx, "foo bar", ui.Options{key = L2, font_size = 16})
		ui.selection_area_end(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	activate(&ctx)

	// fragments: NO_SELECT excluded, declaration order, sep as defined
	it := ui.text_fragments_begin(&ctx, AREA)
	f1, ok1 := ui.text_fragments_next(&ctx, &it)
	testing.expect(t, ok1 && f1.key == L1 && f1.text == "hello world" && f1.sep == " ", "first fragment")
	f2, ok2 := ui.text_fragments_next(&ctx, &it)
	testing.expect(t, ok2 && f2.key == L2 && f2.text == "foo bar" && f2.sep == ui.LINE_SEP, "second fragment")
	_, ok3 := ui.text_fragments_next(&ctx, &it)
	testing.expect(t, !ok3, "no more fragments (hidden excluded)")

	// programmatic select + text (needs a resolve pass: ui.area_select then
	// one frame activate so areas_resolve copies the text)
	ui.area_select(&ctx, AREA, {key = L1, byte = 0}, {key = L2, byte = 3})
	activate(&ctx)
	sel, has := ui.selection_text(&ctx)
	testing.expect(t, has && sel == "hello world foo", "cross-box selection text with separator")

	ui.selection_clear(&ctx)
	_, has2 := ui.selection_text(&ctx)
	testing.expect(t, !has2, "cleared")

	// find over the area crosses boxes through the separator
	matches := make([dynamic]ui.Find_Match)
	defer delete(matches)
	ui.find_in_area(&ctx, AREA, "world foo", &matches)
	testing.expect(t, len(matches) == 1, "find across fragments")
	if len(matches) == 1 {
		testing.expect(t, matches[0].start.src == L1 && matches[0].end.src == L2)
	}

	// ui.mark_text lands in the tree
	before := len(ui.cur_tree(&ctx).text_marks)
	ui.mark_text(&ctx, L1, 0, 5, {1, 0, 0, 1})
	_ = before
	testing.expect(t, len(ui.cur_tree(&ctx).text_marks) == before + 1, "mark recorded")
}

@(test)
test_area_drag_selects_and_copies :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	AREA :: u64(0xD12A6)
	L1 :: u64(0xD12A1)
	build :: proc(ctx: ^ui.Context) {
		ui.selection_area_begin(ctx, ui.Options{key = AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
		ui.label(ctx, "hello world", ui.Options{key = L1, font_size = 16})
		ui.selection_area_end(ctx)
	}
	activate2 :: proc(ctx: ^ui.Context) {
		ui.begin_frame(ctx, {480, 320}, 1, 0)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		build(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	activate2(&ctx) // first frame: geometry exists now

	// press on the label (unclaimed: label is not clickable)
	ui.push_event(&ctx, ui.Event{kind = .Press, button = .Left, pos = {20, 8}})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {60, 8}})
	activate2(&ctx)
	sel, has := ui.selection_text(&ctx)
	testing.expect(t, has && len(sel) > 0 && sel[0] == 'l', "drag selects from press point")

	// ctrl+c copies (no focus held)
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'c')
	activate2(&ctx)
	cb, ok := ui.clipboard_get(&ctx)
	testing.expect(t, ok && len(cb) == len(sel), "ctrl+c copies the selection")

	// escape drops (peeked, not consumed)
	key_ev(&ctx, .Escape)
	activate2(&ctx)
	_, has2 := ui.selection_text(&ctx)
	testing.expect(t, !has2, "escape drops selection")
	testing.expect(t, ui.key_take(&ctx, .Escape, 0, 0), "escape still available after peek-drop")
}

@(test)
test_editor_steady_state_zero_alloc :: proc(tst: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	for _ in 0..<4 { _ = ed_frame(&ctx, &st, eo, true) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	_ = ed_frame(&ctx, &st, eo, true)
	context.allocator = old
	testing.expect(tst, track.total_allocation_count == 0, "editor steady zero alloc")
}

ED_DATED :: proc(ctx: ^ui.Context, st: ^Editor_State, eo: Editor_Style, now: i64, focus: bool) -> Editor_Result {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	if focus { ui.set_focus(ctx, ED_KEY) }
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	res := editor(ctx, ED_KEY, ui.Options{width = ui.sizing_fixed(460), height = ui.sizing_fixed(300)}, eo, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return res
}

@(test)
test_editor_ctrl_shift_z_redo_and_navigate_tab_modifiers :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo, true)
	_ = ed_frame(&ctx, &st, eo)
	type_text(&ctx, "x")
	_ = ed_frame(&ctx, &st, eo)
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'z')
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, buf.document_len(&st.doc) == 0, "undo clears")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl | ui.Mods_Shift, 'z')
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	defer delete(got)
	testing.expect(t, got == "x", "Ctrl+Shift+Z redoes")

	// Ctrl+Tab and Alt+Tab pass through in Navigate mode
	st.tab_mode = .Navigate
	_ = ed_frame(&ctx, &st, eo, true)
	key_ev(&ctx, .Tab, ui.Mods_Ctrl)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, ui.key_take(&ctx, .Tab, 0, ui.Mods_Ctrl), "Ctrl+Tab reaches app chord")
	key_ev(&ctx, .Tab, ui.Mods_Alt)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, ui.key_take(&ctx, .Tab, 0, ui.Mods_Alt), "Alt+Tab reaches app chord")
	// plain Tab still navigates and is consumed
	key_ev(&ctx, .Tab)
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, !ui.key_take(&ctx, .Tab, 0, 0), "plain Tab consumed in Navigate mode")
}

@(test)
test_editor_reveal_uses_caret_w :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	text := "01234567890123456789012345678901234567890123456789"
	st := editor_state_new(text)
	defer editor_state_destroy(&st)
	eo := Editor_Style{caret_w = 20}
	_ = ed_frame(&ctx, &st, eo)
	g := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 120, 100)
	buf.document_set_selection(&st.doc, 20, 20)
	st.scroll.scroll_x = 0
	st.reveal = true
	editor_reveal(&ctx, &st, g, 120, 100, eo)
	// x = pad_x(8) + 20*8 = 168; margin = 4 + 20 = 24; visible 120
	testing.expectf(t, st.scroll.scroll_x == ui.Px(72), "reveal margin uses eo.caret_w (got %.2f)", f32(st.scroll.scroll_x))
}

@(test)
test_editor_ime_delete_surrounding_clamps_runes :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("aé") // 'a' + 2-byte 'é'
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo, true)
	_ = ed_frame(&ctx, &st, eo)
	ui.push_event(&ctx, ui.Event{kind = .Ime_Delete_Surrounding, before_bytes = 1})
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	defer delete(got)
	testing.expect(t, got == "a", "before_bytes stops on the preceding rune boundary")
}

@(test)
test_editor_click_outside_unfocuses_and_wakes :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ED_DATED(&ctx, &st, eo, 0, false)
	_ = ED_DATED(&ctx, &st, eo, 16, true)
	_ = ED_DATED(&ctx, &st, eo, 32, false)
	testing.expect(t, ctx.focus_id_prev == ED_KEY, "editor focused")

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{470, 310}, button = .Left})
	_ = ED_DATED(&ctx, &st, eo, 48, false)
	testing.expect(t, ctx.focus_id_prev == 0, "click outside clears focus")
	testing.expect(t, ctx.wake_at_ms == 48, "focus change wakes the next frame")
	res := ED_DATED(&ctx, &st, eo, 64, false)
	testing.expect(t, res.focus_lost, "focus_lost fires on the next frame")
}

ED_CARD :: u64(0xEDC4A2D)

ed_card_frame :: proc(ctx: ^ui.Context, st: ^Editor_State, eo: Editor_Style, now: i64, focus: bool) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{
		key = ED_CARD, width = ui.sizing_fixed(340), height = ui.sizing_fixed(180),
		pad = ui.Inset{10, 10, 10, 10}, clickable = true, hit = .Stop,
	})
	if focus { ui.set_focus(ctx, ED_KEY) }
	_ = editor(ctx, ED_KEY, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(120)}, eo, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_editor_click_modal_card_unfocuses :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	ed_card_frame(&ctx, &st, eo, 0, false)
	ed_card_frame(&ctx, &st, eo, 16, true)
	ed_card_frame(&ctx, &st, eo, 32, false)
	testing.expect(t, ctx.focus_id_prev == ED_KEY, "editor focused")
	ci := find_node_index(&ctx, ED_CARD)
	card := ui.cur_tree(&ctx).rects[ci]
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{card.x + card.w - 2, card.y + card.h - 2}, button = .Left})
	ed_card_frame(&ctx, &st, eo, 48, false)
	testing.expect(t, ctx.focus_id_prev == 0, "modal card press unfocuses the editor")
	testing.expect(t, ctx.wake_at_ms == 48, "unfocus wakes the next frame")
}

AREA_TI :: u64(0xA2EA001)
AREA_KEY :: u64(0xA2EA002)
AREA_LABEL :: u64(0xA2EA003)

area_with_field_frame :: proc(ctx: ^ui.Context, st: ^Text_Input_State, opts: Text_Input_Opts, now: i64, focus_field: bool) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	if focus_field { ui.set_focus(ctx, AREA_TI) }
	ui.selection_area_begin(ctx, ui.Options{key = AREA_KEY, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
	ui.label(ctx, "hello world", ui.Options{key = AREA_LABEL, font_size = 16})
	ui.selection_area_end(ctx)
	_ = text_input(ctx, AREA_TI, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(24)}, opts, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_area_click_unfocuses_text_input_so_ctrl_c_copies :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st: Text_Input_State
	defer delete(st.text)
	opts := text_input_default()
	area_with_field_frame(&ctx, &st, opts, 0, false)
	area_with_field_frame(&ctx, &st, opts, 16, true)
	area_with_field_frame(&ctx, &st, opts, 32, false)
	testing.expect(t, ctx.focus_id_prev == AREA_TI, "text field focused")
	li := find_node_index(&ctx, AREA_LABEL)
	rl := ui.cur_tree(&ctx).rects[li]
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{rl.x + 8, rl.y + rl.h * 0.5}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{rl.x + 80, rl.y + rl.h * 0.5}})
	area_with_field_frame(&ctx, &st, opts, 48, false)
	testing.expect(t, ctx.focus_id_prev == 0, "area press unfocuses the text field")
	sel, has := ui.selection_text(&ctx)
	testing.expect(t, has && len(sel) > 0, "area drag selected text")
	key_ev(&ctx, .Unknown, ui.Mods_Ctrl, 'c')
	area_with_field_frame(&ctx, &st, opts, 64, false)
	cb, ok := ui.clipboard_get(&ctx)
	testing.expect(t, ok && len(cb) > 0, "ctrl+c copies the area selection once unfocused")
	if ok { testing.expect(t, cb == sel, "clipboard matches the area selection") }
}

AR_R_OTHER :: u64(0xA2E1001)
AR_R_AREA :: u64(0xA2E1002)
AR_R_LABEL :: u64(0xA2E1003)

@(private = "file")
area_rightclick_frame :: proc(ctx: ^ui.Context, now: i64) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(ctx, ui.Options{key = AR_R_OTHER, width = ui.sizing_fixed(100), height = ui.sizing_fixed(30), clickable = true})
	ui.selection_area_begin(ctx, ui.Options{key = AR_R_AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
	ui.label(ctx, "hello world", ui.Options{key = AR_R_LABEL, font_size = 16})
	ui.selection_area_end(ctx)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_area_unclaimed_drag_after_right_click_uses_press_not_claimant :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	area_rightclick_frame(&ctx, 0)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{10, 10}, button = .Right})
	area_rightclick_frame(&ctx, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{10, 10}, button = .Right})
	area_rightclick_frame(&ctx, 32)
	li := find_node_index(&ctx, AR_R_LABEL)
	lr := ui.cur_tree(&ctx).rects[li]
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{lr.x + 20, lr.y + 8}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{lr.x + 60, lr.y + 8}})
	area_rightclick_frame(&ctx, 48)
	sel, has := ui.selection_text(&ctx)
	testing.expect(t, has && len(sel) > 0 && sel[0] == 'l', "unclaimed drag starts from the actual press point after a stale right click")
}

AR_O_AREA :: u64(0xA2E2001)
AR_O_LABEL :: u64(0xA2E2002)
AR_O_POPUP :: u64(0xA2E2003)

@(private = "file")
area_occluded_frame :: proc(ctx: ^ui.Context, now: i64) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.absolute(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.selection_area_begin(ctx, ui.Options{key = AR_O_AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
	ui.label(ctx, "hello world", ui.Options{key = AR_O_LABEL, font_size = 16})
	ui.selection_area_end(ctx)
	ui.box(ctx, ui.Options{key = AR_O_POPUP, width = ui.sizing_fixed(200), height = ui.sizing_fixed(60), clickable = true, z = 10, fixed_pos = {0, 0}})
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_area_ignores_item_occluded_by_popup :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	area_occluded_frame(&ctx, 0)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 8}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{60, 8}})
	area_occluded_frame(&ctx, 16)
	_, has := ui.selection_text(&ctx)
	testing.expect(t, !has, "popup-occluded area item never hijacks the drag")
}

AR_C_AREA :: u64(0xA2E3001)
AR_C_CLIP :: u64(0xA2E3002)
AR_C_LABEL :: u64(0xA2E3003)

@(private = "file")
area_clipped_frame :: proc(ctx: ^ui.Context, now: i64) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.selection_area_begin(ctx, ui.Options{key = AR_C_AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
	ui.column(ctx, ui.Options{key = AR_C_CLIP, width = ui.sizing_fixed(100), height = ui.sizing_fixed(8), clip = .Local})
	ui.label(ctx, "hello world", ui.Options{key = AR_C_LABEL, font_size = 16})
	ui.end(ctx)
	ui.selection_area_end(ctx)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_area_ignores_clipped_item :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	area_clipped_frame(&ctx, 0)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 12}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{60, 12}})
	area_clipped_frame(&ctx, 16)
	_, has := ui.selection_text(&ctx)
	testing.expect(t, !has, "clipped-out area item never hijacks the drag")
}

AR_S_AREA :: u64(0xA2E4001)
AR_S_COL :: u64(0xA2E4002)
AR_S_LABEL :: u64(0xA2E4003)

@(private = "file")
area_offscreen_row_frame :: proc(ctx: ^ui.Context, now: i64) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.selection_area_begin(ctx, ui.Options{key = AR_S_AREA, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60)})
	ui.column(ctx, ui.Options{key = AR_S_COL, width = ui.sizing_fixed(400), height = ui.sizing_fixed(60), pad = ui.Inset{t = 20}})
	ui.label(ctx, "hello world", ui.Options{key = AR_S_LABEL, font_size = 16})
	ui.end(ctx)
	ui.selection_area_end(ctx)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_area_single_line_drag_above_and_below_clamps :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	area_offscreen_row_frame(&ctx, 0)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 5}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{60, 5}})
	area_offscreen_row_frame(&ctx, 16)
	sel, has := ui.selection_text(&ctx)
	testing.expect(t, has && sel == "llo w", "drag above the single line keeps its horizontal byte offset")

	ui.selection_clear(&ctx)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 50}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{60, 50}})
	area_offscreen_row_frame(&ctx, 500)
	sel2, has2 := ui.selection_text(&ctx)
	testing.expect(t, has2 && sel2 == "llo w", "drag below the single line clamps to row 0")
}

@(test)
test_editor_now_zero_and_distant_clicks :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("hello world")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	_ = ed_frame(&ctx, &st, eo, true)
	_ = ed_frame(&ctx, &st, eo)
	// double-click at now_ms == 0 selects the word
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{24, 11}, button = .Left})
	_ = ed_frame(&ctx, &st, eo)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{24, 11}, button = .Left})
	_ = ed_frame(&ctx, &st, eo)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{24, 11}, button = .Left})
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.doc.sel.anchor == 0 && st.doc.sel.head == 5, "double click at now_ms == 0 selects the word")

	ctx2 := ed_ctx()
	defer ui.destroy_context(&ctx2)
	st2 := editor_state_new("hello world")
	defer editor_state_destroy(&st2)
	_ = ed_frame(&ctx2, &st2, eo)
	_ = ed_frame(&ctx2, &st2, eo, true)
	_ = ed_frame(&ctx2, &st2, eo)
	ui.push_event(&ctx2, ui.Event{kind = .Press, pos = ui.Vec2{12, 11}, button = .Left})
	_ = ed_frame(&ctx2, &st2, eo)
	ui.push_event(&ctx2, ui.Event{kind = .Release, pos = ui.Vec2{12, 11}, button = .Left})
	_ = ed_frame(&ctx2, &st2, eo)
	// far click within the double-click window is a single click
	ui.push_event(&ctx2, ui.Event{kind = .Press, pos = ui.Vec2{100, 11}, button = .Left})
	_ = ed_frame(&ctx2, &st2, eo)
	testing.expect(t, st2.doc.sel.anchor == st2.doc.sel.head, "distant click is a collapsed caret, not a double-click")
}

@(test)
test_editor_reveal_tall_selection_to_start :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	text := make([dynamic]u8)
	defer delete(text)
	for _ in 0..<30 {
		for c in "line\n" { append(&text, u8(c)) }
	}
	st := editor_state_new(string(text[:]))
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	_ = ed_frame(&ctx, &st, eo)
	buf.document_select_all(&st.doc)
	editor_reveal_selection(&st)
	st.scroll.scroll_y = 500
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, st.scroll.scroll_y == 0, "tall whole-selection reveal shows the selection start")
}

@(test)
test_editor_middle_paste_filters_and_pastes_once :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	_ = ed_frame(&ctx, &st, eo, true)
	_ = ed_frame(&ctx, &st, eo)
	ui.primary_set(&ctx, "a\x01b")
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{20, 10}, button = .Middle})
	_ = ed_frame(&ctx, &st, eo)
	got := buf.document_text(&st.doc)
	defer delete(got)
	testing.expect(t, got == "ab", "middle paste filters control bytes")
	testing.expect(t, !ctx.primary_paste_req, "local primary satisfied the paste without a shell request")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = ui.Vec2{20, 10}, button = .Middle})
	_ = ed_frame(&ctx, &st, eo)
	got2 := buf.document_text(&st.doc)
	defer delete(got2)
	testing.expect(t, got2 == "ab", "middle paste happens once")
}

@(test)
test_editor_right_click_focuses_without_moving_selection :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	st := editor_state_new("0123456789")
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	buf.document_set_selection(&st.doc, 3, 3)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = ui.Vec2{96, 11}, button = .Right})
	res := ed_frame(&ctx, &st, eo)
	testing.expect(t, res.pressed, "right press reports pressed")
	testing.expect(t, ctx.focus_id_prev == ED_KEY, "right press focuses the editor")
	testing.expect(t, st.doc.sel.anchor == 3 && st.doc.sel.head == 3, "right press does not move the selection")
}

@(test)
test_editor_scrollbar_thumb_cursor_is_arrow :: proc(t: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	text := make([dynamic]u8)
	defer delete(text)
	for _ in 0..<100 {
		for c in "line\n" { append(&text, u8(c)) }
	}
	st := editor_state_new(string(text[:]))
	defer editor_state_destroy(&st)
	eo := Editor_Style{}
	_ = ed_frame(&ctx, &st, eo)
	_ = ed_frame(&ctx, &st, eo)
	panel_key := ui.key_of(ED_KEY, 0x5C80711)
	thumb_key := ui.key_from(panel_key, "scroll_thumb_v")
	ti := find_node_index(&ctx, thumb_key)
	testing.expect(t, ti >= 0, "editor vertical thumb declared")
	if ti < 0 { return }
	r := ui.cur_tree(&ctx).rects[ti]
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = ui.Vec2{r.x + r.w * 0.5, r.y + r.h * 0.5}})
	_ = ed_frame(&ctx, &st, eo)
	testing.expect(t, ctx.cursor_requested && ctx.cursor_shape == .Arrow, "thumb resets the cursor to Arrow over the editor")
}

@(private = "file")
edr_frame :: proc(ctx: ^ui.Context, st: ^Editor_State, eo: Editor_Style, box_w: ui.Px = 460, box_h: ui.Px = 300, now: i64 = 0) {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	_ = editor(ctx, ED_KEY, ui.Options{width = ui.sizing_fixed(box_w), height = ui.sizing_fixed(box_h), font_size = 16}, eo, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_editor_shaped_tabs_geometry_and_tab_stop :: proc(tst: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face
	eo := Editor_Style{font = face, pad_x = 4, pad_y = 4}

	st := editor_state_new("a\tb")
	defer editor_state_destroy(&st)
	edr_frame(&ctx, &st, eo)
	g := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 460, 300)
	run4 := t.shape_run_params(&cache, "a\tb", face, 16, t.shape_params(0, true, 0, 4, false))
	run8 := t.shape_run_params(&cache, "a\tb", face, 16, t.shape_params(0, true, 0, 8, false))
	space := t.shape_run(&cache, " ", face, 16, 0).width
	stop4 := 4 * space
	stop8 := 8 * space

	// Direct shaped tab stops: caret x after the tab lands on the stop.
	cp0 := caret_pos_of(&ctx, &st, g, 0)
	cp1 := caret_pos_of(&ctx, &st, g, 1)
	cp2 := caret_pos_of(&ctx, &st, g, 2)
	testing.expectf(tst, typo_abs(cp0.x) < 0.001, "caret at line start")
	testing.expectf(tst, typo_abs(cp1.x - ui.run_caret_x(run4, 0, 1)) < 0.01, "caret after 'a'")
	testing.expectf(tst, typo_abs(cp2.x - stop4) < 0.05, "caret after tab at 4-column stop: %.3f vs %.3f", cp2.x, stop4)
	testing.expectf(tst, typo_abs(editor_max_line_width(&st) - run4.width) < 0.05,
		"line map width uses shaped tabs: %.3f vs %.3f", editor_max_line_width(&st), run4.width)

	// Click mapping through the same shaped row piece.
	click_x := ui.run_caret_x(run4, 0, 1) + (stop4 - ui.run_caret_x(run4, 0, 1)) * 0.75
	want_b := ui.run_byte_at_x(run4, 0, click_x, 3)
	got_b := row_target(&ctx, &st, g, 0, click_x)
	testing.expectf(tst, got_b == want_b, "row_target maps through shaped tab run: %d vs %d", got_b, want_b)
	got_off := offset_at(&ctx, &st, g, ui.Vec2{ui.Px(g.pad_x + ui.Px(click_x)), ui.Px(g.pad_y + 2)}, {})
	testing.expectf(tst, got_off == want_b, "offset_at matches row_target: %d vs %d", got_off, want_b)

	// Changing tab_stop invalidates and re-shapes the line geometry.
	st.tab_stop = 8
	edr_frame(&ctx, &st, eo)
	g8 := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 460, 300)
	cp8 := caret_pos_of(&ctx, &st, g8, 2)
	testing.expectf(tst, typo_abs(cp8.x - stop8) < 0.05, "caret after tab at 8-column stop: %.3f vs %.3f", cp8.x, stop8)
	testing.expectf(tst, typo_abs(editor_max_line_width(&st) - run8.width) < 0.05,
		"tab_stop change updates line map width")
	testing.expect(tst, typo_abs(run8.width - run4.width) > 0.5, "different tab stop widths")
}

@(test)
test_editor_show_tabs_toggle_and_selection_bands :: proc(tst: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face
	sel_col := ui.pack_srgb8(20, 40, 60, 200)
	eo := Editor_Style{font = face, pad_x = 4, pad_y = 4, selection = sel_col}

	st := editor_state_new("a\tb")
	defer editor_state_destroy(&st)
	edr_frame(&ctx, &st, eo)
	g0 := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 460, 300)
	run4 := t.shape_run_params(&cache, "a\tb", face, 16, t.shape_params(0, true, 0, 4, false))
	arrow_run := t.shape_run_params(&cache, "\t", face, 16, t.shape_params(0, true, 0, 4, true))
	space_gid := t.shape_run_params(&cache, " ", face, 16, t.shape_params()).glyphs[0].glyph_index
	arrow_gid := arrow_run.glyphs[0].glyph_index
	rows_before := editor_rows(&st)
	width_before := editor_max_line_width(&st)
	caret_before := caret_pos_of(&ctx, &st, g0, 2).x
	count_gid :: proc(ctx: ^ui.Context, gid: u32) -> int {
		n := 0
		for g in ctx.cmds.glyphs { if g.glyph_index == gid { n += 1 } }
		return n
	}
	testing.expectf(tst, count_gid(&ctx, arrow_gid) == 0 || arrow_gid == space_gid, "show_tabs off draws no arrow")
	// A second editor keeps its own visibility setting.
	st2 := editor_state_new("a\tb")
	defer editor_state_destroy(&st2)
	st2.show_tabs = false
	g2 := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st2, 460, 300)
	testing.expect(tst, !g2.show_tabs, "per-editor show_tabs defaults off")

	// Toggling show_tabs changes glyph identity but not geometry.
	st.show_tabs = true
	edr_frame(&ctx, &st, eo, 460, 300, 16)
	g1 := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 460, 300)
	testing.expect(tst, editor_rows(&st) == rows_before, "rows unchanged by show_tabs")
	testing.expectf(tst, typo_abs(editor_max_line_width(&st) - width_before) < 0.001, "width unchanged by show_tabs")
	testing.expectf(tst, typo_abs(caret_pos_of(&ctx, &st, g1, 2).x - caret_before) < 0.001, "caret geometry unchanged")
	if arrow_gid != space_gid {
		testing.expectf(tst, count_gid(&ctx, arrow_gid) == 1, "one tab arrow glyph drawn, got %d", count_gid(&ctx, arrow_gid))
	}
	row_key := ui.key_of(ui.key_of(ED_KEY, 0), 0)
	te, ok_te := typo_te(&ctx, row_key)
	testing.expect(tst, ok_te)
	if ok_te && te.style_idx >= 0 {
		style := ui.cur_tree(&ctx).text_styles[te.style_idx]
		testing.expect(tst, style.show_tabs && style.tab_columns == 4, "row label carries editor tab style")
	}
	r_false := shape_piece(&ctx, g0, "a\tb")
	r_true := shape_piece(&ctx, g1, "a\tb")
	testing.expect(tst, &r_false.glyphs[0] != &r_true.glyphs[0], "show_tabs shapes separate cache entries")
	testing.expectf(tst, typo_abs(r_false.width - r_true.width) < 0.001, "shaped tab widths match")

	// Selection band around a tab byte uses the tab-stop advance.
	buf.document_set_selection(&st.doc, 1, 2)
	edr_frame(&ctx, &st, eo, 460, 300, 32)
	ct := ui.cur_tree(&ctx)
	label_idx := find_node_index(&ctx, row_key)
	testing.expect(tst, label_idx >= 0)
	if label_idx >= 0 {
		lr := ct.rects[label_idx]
		tab_x0 := ui.run_caret_x(run4, 0, 1)
		tab_adv := ui.run_caret_x(run4, 0, 2) - tab_x0
		found := false
		for i in 0..<len(ct.nodes) {
			if i == int(label_idx) || ct.bgs[i] != sel_col { continue }
			br := ct.rects[i]
			if typo_abs((f32(br.x) - f32(lr.x)) - tab_x0) < 0.1 && typo_abs(f32(br.w) - tab_adv) < 0.1 {
				found = true
				break
			}
		}
		testing.expect(tst, found, "selection band spans the shaped tab advance")
	}

	// Wrapped rows and selection bands keep working with shaped tabs.
	st.wrap = .Word
	st.show_tabs = true
	wrap_text := "alpha\tbeta gamma\tdelta epsilon zeta"
	buf.document_set_text(&st.doc, wrap_text)
	buf.document_select_all(&st.doc)
	edr_frame(&ctx, &st, eo, 100, 200, 48)
	edr_frame(&ctx, &st, eo, 100, 200, 64)
	testing.expectf(tst, editor_rows(&st) > 2, "wrapped tabbed line spans rows: %d", editor_rows(&st))
	gw := editor_geo(&ctx, ui.Options{font_size = 16}, eo, &st, 100, 200)
	rows := line_rows(&ctx, gw, 0, wrap_text)
	defer delete(rows)
	testing.expectf(tst, len(rows) > 2, "line_rows segments wrapped tabbed line: %d", len(rows))
	has_tab_row := false
	prev_end: i32 = 0
	for er in rows {
		testing.expect(tst, er.start >= prev_end && er.vis_end >= er.start && er.sel_end >= er.vis_end, "row byte ranges ordered")
		prev_end = er.sel_end
		if er.sel_end > er.start && strings_contains_byte(wrap_text[int(er.start):int(er.sel_end)], '\t') {
			has_tab_row = true
		}
	}
	testing.expect(tst, has_tab_row, "wrapped row contains a shaped tab")
	ctw := ui.cur_tree(&ctx)
	sel_bands := 0
	for i in 0..<len(ctw.nodes) {
		if ctw.bgs[i] == sel_col { sel_bands += 1 }
	}
	testing.expectf(tst, sel_bands >= len(rows), "selection emits a band per wrapped row: %d vs %d", sel_bands, len(rows))
}

@(test)
test_editor_tab_mark_dim_spans_and_arrow_color :: proc(tst: ^testing.T) {
	ctx := ed_ctx()
	defer ui.destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face
	hl_color := ui.pack_srgb8(200, 40, 50, 255)
	mark_color := ui.pack_srgb8(112, 113, 114, 115)
	eo := Editor_Style{font = face, pad_x = 4, pad_y = 4, tab_mark = mark_color}

	st := editor_state_new("a\tb")
	defer editor_state_destroy(&st)
	st.show_tabs = true
	editor_set_highlights(&st, []Editor_Highlight{{lo = 0, hi = 3, color = hl_color}})
	edr_frame(&ctx, &st, eo)
	row_key := ui.key_of(ui.key_of(ED_KEY, 0), 0)
	te, ok_te := typo_te(&ctx, row_key)
	tt := ui.cur_tree(&ctx)
	testing.expect(tst, ok_te)
	if ok_te {
		testing.expectf(tst, te.spans_cnt == 3, "tab mark splits highlight into 3 spans: %d", te.spans_cnt)
		lo := int(te.spans_idx)
		if te.spans_cnt == 3 && lo >= 0 && lo + 3 <= len(tt.text_spans) {
			sp0 := tt.text_spans[lo]
			sp1 := tt.text_spans[lo + 1]
			sp2 := tt.text_spans[lo + 2]
			testing.expect(tst, sp0.start == 0 && sp0.end == 1 && sp0.color == hl_color, "before-tab highlight kept")
			testing.expect(tst, sp1.start == 1 && sp1.end == 2 && sp1.color == mark_color, "tab byte gets tab_mark color")
			testing.expect(tst, sp2.start == 2 && sp2.end == 3 && sp2.color == hl_color, "after-tab highlight kept")
		}
		testing.expect(tst, te.style_idx >= 0, "row label has editor tab style")
		if te.style_idx >= 0 {
			style := tt.text_styles[te.style_idx]
			testing.expect(tst, style.show_tabs && style.tab_columns == 4, "row style carries show_tabs/tab columns")
		}
	}
	arrow_run := t.shape_run_params(&cache, "\t", face, 16, t.shape_params(0, true, 0, 4, true))
	arrow_gid := arrow_run.glyphs[0].glyph_index
	space_gid := t.shape_run_params(&cache, " ", face, 16, t.shape_params()).glyphs[0].glyph_index
	if arrow_gid != space_gid {
		arrow_count := 0
		for g in ctx.cmds.glyphs { if g.glyph_index == arrow_gid { arrow_count += 1 } }
		testing.expectf(tst, arrow_count == 1, "tab arrow emitted with tab_mark spans, got %d", arrow_count)
		// The walk splits runs by color: highlight, tab_mark, highlight.
		testing.expectf(tst, len(ctx.cmds.runs) == 3, "three color runs, got %d", len(ctx.cmds.runs))
		if len(ctx.cmds.runs) == 3 {
			testing.expect(tst, ctx.cmds.runs[1].color == r.packed_srgb(u32(mark_color)), "middle run is tab_mark color")
			testing.expect(tst, ctx.cmds.runs[0].color == r.packed_srgb(u32(hl_color)), "first run is highlight color")
			testing.expect(tst, ctx.cmds.runs[2].color == r.packed_srgb(u32(hl_color)), "last run is highlight color")
		}
	}
}

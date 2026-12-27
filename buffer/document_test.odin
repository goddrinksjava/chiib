package buffer

import "core:testing"

typed :: proc(d: ^Document, s: string, now: u64) -> u64 {
	n := now
	for i in 0..<len(s) {
		_ = document_insert(d, s[i:i+1], n)
		n += 10
	}
	return n
}

text_is :: proc(d: ^Document, want: string) -> bool {
	got := document_text(d)
	defer delete(got)
	return got == want
}

@(test)
test_newlines_normalize_to_lf :: proc(t: ^testing.T) {
	d := document_from_text("x\r\ny\rz\n")
	defer document_destroy(&d)
	testing.expect(t, text_is(&d, "x\ny\nz\n"))
}

@(test)
test_typing_inserts_and_replaces_selection :: proc(t: ^testing.T) {
	d := document_from_text("hello world")
	defer document_destroy(&d)
	document_set_selection(&d, 0, 5)
	testing.expect(t, document_insert(&d, "HEY", 0))
	testing.expect(t, text_is(&d, "HEY world"))
	testing.expect(t, d.sel.anchor == 3 && d.sel.head == 3)
	testing.expect(t, document_insert(&d, "a\r\nb", 1))
	testing.expect(t, text_is(&d, "HEYa\nb world"), "CRLF -> LF")
	testing.expect(t, !document_insert(&d, "", 2), "nothing to insert, nothing selected")
}

@(test)
test_deletes_respect_graphemes_and_edges :: proc(t: ^testing.T) {
	d := document_from_text("a👨‍👩‍👧b")
	defer document_destroy(&d)
	document_move_doc_end(&d, false)
	testing.expect(t, document_delete_backward(&d, 0))
	testing.expect(t, text_is(&d, "a👨‍👩‍👧"))
	testing.expect(t, document_delete_backward(&d, 1000))
	testing.expect(t, text_is(&d, "a"), "the family goes as one")
	document_move_doc_start(&d, false)
	testing.expect(t, !document_delete_backward(&d, 0), "nothing before the start")
	testing.expect(t, document_delete_forward(&d, 0))
	testing.expect(t, text_is(&d, ""))
	testing.expect(t, !document_delete_forward(&d, 0))

	d2 := document_from_text("one two three")
	defer document_destroy(&d2)
	document_set_selection(&d2, 4, 7)
	testing.expect(t, document_delete_backward(&d2, 0), "a selection goes whole")
	testing.expect(t, text_is(&d2, "one  three"))
}

@(test)
test_word_deletes_and_line_moves :: proc(t: ^testing.T) {
	d := document_from_text("foo bar\nbaz qux")
	defer document_destroy(&d)
	document_set_selection(&d, 7, 7)
	testing.expect(t, document_delete_word_backward(&d, 0))
	testing.expect(t, text_is(&d, "foo\nbaz qux"), "the word and the space before it")
	document_move_line_end(&d, false)
	testing.expect(t, d.sel.head == 3)
	document_move_right(&d, false)
	document_move_line_end(&d, false)
	testing.expect(t, d.sel.head == document_len(&d))
	document_move_line_start(&d, true)
	sel := document_selected_text(&d)
	defer delete(sel)
	testing.expect(t, sel == "baz qux")
	document_move_left(&d, false)
	testing.expect(t, d.sel.anchor == 4 && d.sel.head == 4, "left collapses to the start")
	document_set_selection(&d, 4, 4)
	testing.expect(t, document_delete_word_backward(&d, 0), "at a line start it eats the newline")
	testing.expect(t, text_is(&d, "foobaz qux"))
}

@(test)
test_undo_redo_and_coalescing :: proc(t: ^testing.T) {
	d := document_new()
	defer document_destroy(&d)
	now := typed(&d, "hello", 0)
	_ = document_insert(&d, "\n", now)
	now = typed(&d, "world", now + 10)
	testing.expect(t, text_is(&d, "hello\nworld"))
	testing.expect(t, document_undo(&d))
	testing.expect(t, text_is(&d, "hello\n"), "the word is one step")
	testing.expect(t, document_undo(&d))
	testing.expect(t, text_is(&d, "hello"), "the newline is its own")
	testing.expect(t, document_undo(&d))
	testing.expect(t, text_is(&d, ""), "then the first word")
	testing.expect(t, !document_undo(&d))
	testing.expect(t, document_redo(&d))
	testing.expect(t, text_is(&d, "hello"))
	testing.expect(t, d.sel.head == 5)
	testing.expect(t, document_redo(&d) && document_redo(&d))
	testing.expect(t, text_is(&d, "hello\nworld"))
	testing.expect(t, !document_redo(&d))
	_ = document_undo(&d)
	_ = document_insert(&d, "X", now + 5000)
	testing.expect(t, !document_can_redo(&d), "a new edit forgets the redo stack")
}

@(test)
test_pause_or_move_ends_a_typing_group :: proc(t: ^testing.T) {
	d := document_new()
	defer document_destroy(&d)
	now := typed(&d, "ab", 0)
	typed(&d, "cd", now + 5000)
	_ = document_undo(&d)
	testing.expect(t, text_is(&d, "ab"), "a pause starts a new step")

	d2 := document_new()
	defer document_destroy(&d2)
	now2 := typed(&d2, "ab", 0)
	document_move_left(&d2, false)
	document_move_right(&d2, false)
	typed(&d2, "cd", now2)
	_ = document_undo(&d2)
	testing.expect(t, text_is(&d2, "ab"), "a cursor move breaks the group")

	d3 := document_from_text("abcdef")
	defer document_destroy(&d3)
	for i in 0..<3 { _ = document_delete_backward(&d3, u64(i * 10)) }
	testing.expect(t, text_is(&d3, "abc"))
	_ = document_undo(&d3)
	testing.expect(t, text_is(&d3, "abcdef"), "backspacing a run is one step")
}

@(test)
test_max_len_trims_at_rune_boundary :: proc(t: ^testing.T) {
	d := document_new()
	defer document_destroy(&d)
	d.max_len = 5
	testing.expect(t, document_insert(&d, "héllo wörld", 0))
	testing.expect(t, text_is(&d, "héll"), "h + é (2 bytes) + l + l = 5 bytes")
	snap := document_text(&d)
	defer delete(snap)
	_ = document_insert(&d, "zzz", 100)
	testing.expect(t, snap == "héll", "a snapshot keeps its text")
	testing.expect(t, document_len(&d) <= 5)
	document_select_all(&d)
	testing.expect(t, document_insert(&d, "ok", 200), "a selection frees room")
	testing.expect(t, text_is(&d, "ok"))
}

@(test)
test_lines_count_and_ranges :: proc(t: ^testing.T) {
	d := document_from_text("ab\n\ncd\n")
	defer document_destroy(&d)
	testing.expect(t, document_line_count(&d) == 4)
	texts := [4]string{}
	for i in 0..<4 {
		texts[i] = document_line_text(&d, i)
	}
	defer {
		for s in texts { delete(s) }
	}
	testing.expect(t, texts[0] == "ab" && texts[1] == "" && texts[2] == "cd" && texts[3] == "")
	h := document_line_hashes(&d)
	defer delete(h)
	testing.expect(t, len(h) == 4 && h[0] != h[2] && h[1] == h[3], "hashes follow the lines")

	d2 := document_from_text("ab\ncd")
	defer document_destroy(&d2)
	testing.expect(t, document_line_count(&d2) == 2)
	a0, b0 := document_line_range(&d2, 0)
	a1, b1 := document_line_range(&d2, 1)
	testing.expect(t, a0 == 0 && b0 == 2 && a1 == 3 && b1 == 5)
	testing.expect(t, document_line_of(&d2, 5) == 1)
	testing.expect(t, document_line_of(&d2, 2) == 0, "before the newline is still line 0")

	d3 := document_from_text("ab\ncd\n")
	defer document_destroy(&d3)
	testing.expect(t, document_line_count(&d3) == 3)
	testing.expect(t, document_line_of(&d3, 6) == 2, "the end sits on the empty last line")
	testing.expect(t, document_line_of(&d3, 5) == 1)
}

@(test)
test_word_steps_and_ranges :: proc(t: ^testing.T) {
	d := document_from_text("foo bar\nbaz")
	defer document_destroy(&d)
	testing.expect(t, document_word_left(&d, 7) == 4)
	testing.expect(t, document_word_right(&d, 3) == 7)
	testing.expect(t, document_word_right(&d, 7) == 8, "from a line end to the next line")
	testing.expect(t, document_word_left(&d, 8) == 7, "from a line start to the previous end")
	testing.expect(t, document_del_word_back(&d, 7) == 3)
	testing.expect(t, document_del_word_fwd(&d, 3) == 7)
	testing.expect(t, document_del_word_back(&d, 8) == 7, "joins the lines")
	testing.expect(t, document_del_word_fwd(&d, 7) == 8)
	testing.expect(t, document_word_left(&d, 0) == 0)
	testing.expect(t, document_word_right(&d, document_len(&d)) == document_len(&d))
	lo, hi := document_word_range(&d, 5)
	testing.expect(t, lo == 4 && hi == 7, "inside a word")
	lo2, hi2 := document_word_range(&d, 3)
	testing.expect(t, lo2 == 3 && hi2 == 4, "the space at a boundary")

	d2 := document_from_text("hello, big world\n\nend")
	defer document_destroy(&d2)
	w0, w1 := document_word_range(&d2, 2)
	testing.expect(t, w0 == 0 && w1 == 5, "inside a word")
	w2, w3 := document_word_range(&d2, 5)
	testing.expect(t, w2 == 5 && w3 == 6, "the comma at a boundary")
	w4, w5 := document_word_range(&d2, 16)
	testing.expect(t, w4 == 11 && w5 == 16, "the line's end: the last word")
	w6, w7 := document_word_range(&d2, 17)
	testing.expect(t, w6 == 17 && w7 == 17, "an empty line")
	l0, l1 := document_line_range_with_newline(&d2, 3)
	testing.expect(t, l0 == 0 && l1 == 17, "with its newline")

	d3 := document_from_text("año nuevo")
	defer document_destroy(&d3)
	n0, n1 := document_word_range(&d3, 1)
	testing.expect(t, n0 == 0 && n1 == 4, "multibyte letters stay in the word")
}

@(test)
test_grapheme_steps :: proc(t: ^testing.T) {
	d := document_from_text("a👨‍👩‍👧b")
	defer document_destroy(&d)
	fam_end := 1 + len("👨‍👩‍👧")
	testing.expect(t, grapheme_next(&d, 1) == fam_end)
	testing.expect(t, grapheme_prev(&d, fam_end) == 1)
	testing.expect(t, grapheme_prev(&d, 0) == 0)
	testing.expect(t, grapheme_next(&d, document_len(&d)) == document_len(&d))
	testing.expect(t, document_snap(&d, 3) == 1, "mid-char rounds down")
}

@(test)
test_large_text_chunks :: proc(t: ^testing.T) {
	// 50k lines spanning many chunks: lines, hashes, edits stay exact
	b := make([dynamic]u8, 0, 300000)
	defer delete(b)
	for i in 0..<50000 {
		append_string(&b, "select 12345 from t where x = 12345\n")
	}
	d := document_from_text(string(b[:]))
	defer document_destroy(&d)
	testing.expect(t, document_line_count(&d) == 50001)
	h := document_line_hashes(&d)
	defer delete(h)
	testing.expect(t, len(h) == 50001 && h[0] == h[49999])
	mid := document_line_start(&d, 25000)
	testing.expect(t, document_line_of(&d, mid) == 25000)
	// edit in the middle, lines after it keep their hashes
	edit_free(document_replace(&d, mid + 7, mid + 12, "99999"))
	h2 := document_line_hashes(&d)
	defer delete(h2)
	testing.expect(t, h2[0] == h[0] && h2[49999] == h[49999], "untouched lines keep their hash")
	got := document_slice(&d, mid + 7, mid + 12)
	defer delete(got)
	testing.expect(t, got == "99999")
}

@(test)
test_word_underscore_and_punct_delete :: proc(t: ^testing.T) {
	d := document_from_text("foo_bar baz")
	defer document_destroy(&d)
	a, b := document_word_range(&d, 2)
	testing.expect(t, a == 0 && b == 7, "snake_case foo_bar is one word")
	testing.expect(t, document_word_right(&d, 0) == 7, "word_right crosses underscore")
	testing.expect(t, document_word_left(&d, 7) == 0, "word_left crosses underscore")

	d2 := document_from_text("foo.   ")
	defer document_destroy(&d2)
	testing.expect(t, document_del_word_back(&d2, document_len(&d2)) == 3, "del_word_back deletes punct + trailing spaces")

	d3 := document_from_text("foo ...")
	defer document_destroy(&d3)
	testing.expect(t, document_del_word_fwd(&d3, 3) == 7, "del_word_fwd deletes spaces + following punct")
}

@(test)
test_fenwick_chunk_split_merge_invariants :: proc(t: ^testing.T) {
	// Build a multi-chunk document, delete across chunk boundaries leaving
	// head+tail > CHUNK_TARGET, and verify chunk bounds and Fenwick lookups.
	b := make([dynamic]u8, 0, CHUNK_TARGET * 6)
	defer delete(b)
	for i in 0..<(CHUNK_TARGET * 5) {
		append(&b, i % 40 == 39 ? u8('\n') : u8('a' + (i % 26)))
	}
	d := document_from_text(string(b[:]))
	defer document_destroy(&d)
	// Delete a small range spanning chunk 0 -> chunk 1 so head (~3500) + tail (~3500) > CHUNK_TARGET
	edit_free(document_replace(&d, 3500, 4500, ""))
	for c in d.chunks {
		testing.expect(t, len(c) <= CHUNK_TARGET * 3 / 2, "merged chunk after delete stays bounded")
	}
	// Verify Fenwick line lookups match exact byte scan
	lc := document_line_count(&d)
	for li in 0..<min(lc, 40) {
		s := document_line_start(&d, li)
		testing.expect(t, document_line_of(&d, s) == li, "Fenwick line_start / line_of roundtrip")
	}
	testing.expect(t, is_extended_pictographic(0x00A9), "© is extended pictographic")
	testing.expect(t, is_extended_pictographic(0x2122), "™ is extended pictographic")
}

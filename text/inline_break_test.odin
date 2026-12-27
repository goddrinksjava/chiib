package text

import "core:testing"

ib_test_cache :: proc(t: ^testing.T) -> (Cache, Font_Id) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	face, err := declare_font_from_bytes(&cache, test_font_bytes)
	testing.expect(t, err == .None)
	return cache, face
}

@(test)
test_break_inline_text_across_segments_and_atoms :: proc(t: ^testing.T) {
	cache, face := ib_test_cache(t)
	defer deinit(&cache)
	a := "Hel"
	b := "lo world"
	ra := shape_run(&cache, a, face, 16, 0)
	rb := shape_run(&cache, b, face, 16, 0)
	hello_w := shape_run(&cache, "Hello", face, 16, 0).width
	segs := []Inline_Segment{
		{kind = .Text, text = a, run = ra},
		{kind = .Text, text = b, run = rb},
	}
	res := break_inline(segs, 45)
	defer break_inline_free(&res, context.allocator)
	testing.expect(t, len(res.lines) == 2, "wraps before world using UAX14 across segments")
	if len(res.lines) == 2 {
		testing.expect(t, res.lines[0].frag_count == 2, "line 1 splits into both text segments")
		testing.expect(t, absf32(res.lines[0].width - hello_w) < 0.01, "line 1 width is Hello")
		testing.expect(t, res.frags[0].segment == 0 && res.frags[0].glyph_end == 3)
		testing.expect(t, res.frags[1].segment == 1 && res.frags[1].vis_glyph_end == 2)
	}

	atom_w: f32 = 30
	left := shape_run(&cache, "foo ", face, 16, 0)
	right := shape_run(&cache, " bar", face, 16, 0)
	segs2 := []Inline_Segment{
		{kind = .Text, text = "foo ", run = left},
		{kind = .Atom, width = atom_w},
		{kind = .Text, text = " bar", run = right},
	}
	line_w := left.width + atom_w + right.width
	res2 := break_inline(segs2, line_w * 0.6)
	defer break_inline_free(&res2, context.allocator)
	testing.expect(t, len(res2.lines) >= 2, "atom participates in wrapping")
	atom_found := false
	for f in res2.frags {
		if f.segment == 1 && absf32(f.width - atom_w) < 0.01 { atom_found = true }
	}
	testing.expect(t, atom_found, "atom emits its own fragment with explicit width")

	// A real U+FFFC in user text is ordinary bytes, not a sentinel.
	fffc := "a\uFFFCb"
	rf := shape_run(&cache, fffc, face, 16, 0)
	res3 := break_inline([]Inline_Segment{{kind = .Text, text = fffc, run = rf}}, 10000)
	defer break_inline_free(&res3, context.allocator)
	testing.expect(t, len(res3.lines) == 1 && len(res3.frags) == 1)
	if len(res3.frags) == 1 {
		testing.expect(t, res3.frags[0].byte_end == i32(len(fffc)), "real U+FFFC bytes preserved")
	}
}

@(test)
test_break_inline_hard_breaks_and_char_mode :: proc(t: ^testing.T) {
	cache, face := ib_test_cache(t)
	defer deinit(&cache)
	a := "a\n"
	ra := shape_run(&cache, a, face, 16, 0)
	b := "later"
	rb := shape_run(&cache, b, face, 16, 0)
	segs := []Inline_Segment{
		{kind = .Text, text = a, run = ra},
		{kind = .Atom, width = 12},
		{kind = .Text, text = b, run = rb},
	}
	res := break_inline(segs, 1000, .None)
	defer break_inline_free(&res, context.allocator)
	testing.expect(t, len(res.lines) == 2, "hard break splits text zone before atom")
	if len(res.lines) == 2 {
		testing.expect(t, res.lines[0].width > 0 && res.lines[1].width == 12 + rb.width, "line widths split at hard break")
	}

	long := "abcdefghij"
	rl := shape_run(&cache, long, face, 16, 0)
	char_w: f32 = 0
	for g in rl.glyphs { char_w += g.advance }
	rc := break_inline([]Inline_Segment{{kind = .Text, text = long, run = rl}}, char_w * 0.25, .Char)
	defer break_inline_free(&rc, context.allocator)
	testing.expect(t, len(rc.lines) >= 4, ".Char wraps on cluster boundaries")
}

@(test)
test_break_inline_max_lines_and_truncation_flag :: proc(t: ^testing.T) {
	cache, face := ib_test_cache(t)
	defer deinit(&cache)
	long := "one two three four five six seven"
	rl := shape_run(&cache, long, face, 16, 0)
	w := shape_run(&cache, "one two", face, 16, 0).width + 1
	one := break_inline([]Inline_Segment{{kind = .Text, text = long, run = rl}}, w, .Word, 1)
	defer break_inline_free(&one, context.allocator)
	testing.expect(t, len(one.lines) == 1 && one.lines[0].truncated, "max_lines=1 caps and marks truncated")
	all := break_inline([]Inline_Segment{{kind = .Text, text = long, run = rl}}, 10000, .Word, 1)
	defer break_inline_free(&all, context.allocator)
	testing.expect(t, len(all.lines) == 1 && !all.lines[0].truncated, "content fitting one line is not truncated")
	// atoms are never split by truncation
	segs := []Inline_Segment{
		{kind = .Text, text = "hi"},
		{kind = .Atom, width = 20},
		{kind = .Atom, width = 20},
	}
	two := break_inline(segs, 25, .Word, 1)
	defer break_inline_free(&two, context.allocator)
	testing.expect(t, len(two.lines) == 1 && two.lines[0].truncated, "atom overflow capped and marked truncated")
}

@(test)
test_break_inline_atom_punctuation_glue :: proc(t: ^testing.T) {
	cache, face := ib_test_cache(t)
	defer deinit(&cache)
	pre := shape_run(&cache, "hello ", face, 16, 0)
	dot := shape_run(&cache, ".", face, 16, 0)
	atom_w: f32 = 24
	// Width fits "hello " + atom, but NOT "hello " + atom + ".".
	// Closing punctuation after an atom must not orphan onto the next line.
	max_w := pre.width + atom_w + dot.width * 0.5
	segs := []Inline_Segment{
		{kind = .Text, text = "hello ", run = pre},
		{kind = .Atom, width = atom_w},
		{kind = .Text, text = ".", run = dot},
	}
	res := break_inline(segs, max_w, .Word)
	defer break_inline_free(&res, context.allocator)
	testing.expectf(t, len(res.lines) == 2, "expected 2 lines, got %d", len(res.lines))
	if len(res.lines) == 2 {
		testing.expect(t, res.lines[0].frag_count == 1 && res.frags[0].segment == 0, "line 1 holds only 'hello '")
		testing.expect(t, res.lines[1].frag_count == 2, "line 2 keeps atom and '.' together")
	}

	// Opening paren before atom + closing paren after atom stay glued as one unit.
	open := shape_run(&cache, "hi (", face, 16, 0)
	close := shape_run(&cache, ")", face, 16, 0)
	segs2 := []Inline_Segment{
		{kind = .Text, text = "hi (", run = open},
		{kind = .Atom, width = atom_w},
		{kind = .Text, text = ")", run = close},
	}
	// Width fits "hi (" + atom, but not the closing ")".
	res2 := break_inline(segs2, open.width + atom_w, .Word)
	defer break_inline_free(&res2, context.allocator)
	testing.expectf(t, len(res2.lines) == 2, "expected 2 lines for glued parens, got %d", len(res2.lines))
	if len(res2.lines) == 2 {
		// Line 2 must start with "(" + atom + ")"
		testing.expect(t, res2.lines[1].frag_count == 3, "line 2 keeps '(', atom, and ')' together")
	}
}

@(test)
test_break_inline_segment_padding :: proc(t: ^testing.T) {
	cache, face := ib_test_cache(t)
	defer deinit(&cache)
	run := shape_run(&cache, "code", face, 16, 0)
	segs := []Inline_Segment{
		{kind = .Text, text = "code", run = run, pad_left = 6, pad_right = 8},
	}
	res := break_inline(segs, 500, .Word)
	defer break_inline_free(&res, context.allocator)
	testing.expect(t, len(res.lines) == 1 && len(res.frags) == 1)
	if len(res.lines) == 1 && len(res.frags) == 1 {
		expected := run.width + 14
		testing.expectf(t, absf32(res.lines[0].width - expected) < 0.01, "line width includes segment padding: %.2f vs %.2f", res.lines[0].width, expected)
		testing.expect(t, res.frags[0].pad_left == 6 && res.frags[0].pad_right == 8)
	}
}

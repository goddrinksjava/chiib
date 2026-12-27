package widgets

// Shared fuzzy matcher for the palette and combo popups: every query
// rune matches in order somewhere in the text (Unicode-folded, query
// whitespace stripped, target trimmed), ranked by boundary/consecutive
// bonuses and gap penalties, with the matched byte ranges coalesced into
// ui.Text_Span highlights.

import ui "chiib:ui"
import unicode "core:unicode"
import uutf8 "core:unicode/utf8"

// Fuzzy_Match is the result of matching one query against one text.
Fuzzy_Match :: struct {
	score:   i32,
	matched: bool,
}

// fold_rune folds a rune for case-insensitive, diacritic-insensitive
// matching: Unicode lowercase/simple fold plus Latin diacritic stripping.
fold_rune :: proc(r: rune) -> rune {
	if r < 0x80 {
		return (r >= 'A' && r <= 'Z') ? r + 32 : r
	}
	c := unicode.to_lower(r)
	f := unicode.to_lower(unicode.simple_fold(c))
	if f < c { c = f }
	switch c {
	case 'à', 'á', 'â', 'ã', 'ä', 'å', 'ā', 'ă', 'ą': return 'a'
	case 'ç', 'ć', 'ĉ', 'ċ', 'č': return 'c'
	case 'ď', 'đ', 'ð': return 'd'
	case 'è', 'é', 'ê', 'ë', 'ē', 'ĕ', 'ė', 'ę', 'ě': return 'e'
	case 'ĝ', 'ğ', 'ġ', 'ģ': return 'g'
	case 'ĥ', 'ħ': return 'h'
	case 'ì', 'í', 'î', 'ï', 'ĩ', 'ī', 'ĭ', 'į', 'ı': return 'i'
	case 'ĵ': return 'j'
	case 'ķ': return 'k'
	case 'ĺ', 'ļ', 'ľ', 'ŀ', 'ł': return 'l'
	case 'ñ', 'ń', 'ņ', 'ň', 'ŋ': return 'n'
	case 'ò', 'ó', 'ô', 'õ', 'ö', 'ø', 'ō', 'ŏ', 'ő': return 'o'
	case 'ŕ', 'ŗ', 'ř': return 'r'
	case 'ś', 'ŝ', 'ş', 'š': return 's'
	case 'ţ', 'ť', 'ŧ': return 't'
	case 'ù', 'ú', 'û', 'ü', 'ũ', 'ū', 'ŭ', 'ů', 'ű', 'ų': return 'u'
	case 'ŵ': return 'w'
	case 'ý', 'ÿ', 'ŷ': return 'y'
	case 'ź', 'ż', 'ž': return 'z'
	case 'ß': return 's'
	}
	return c
}

decode_at :: proc(s: string, i: int) -> (rune, int) {
	if i >= len(s) { return 0, 0 }
	r, sz := uutf8.decode_rune(transmute([]u8)s[i:])
	if sz <= 0 { return rune(s[i]), 1 }
	return r, sz
}

// next_query_rune returns the next non-whitespace query rune and the
// position to continue from.
next_query_rune :: proc(query: string, pos: int) -> (rune, int, bool) {
	i := pos
	for i < len(query) {
		r, sz := decode_at(query, i)
		if sz <= 0 { sz = 1 }
		i += sz
		if unicode.is_white_space(r) { continue }
		return r, i, true
	}
	return 0, len(query), false
}

trim_bounds :: proc(s: string) -> (lo, hi: int) {
	lo = 0
	hi = len(s)
	for lo < hi {
		r, sz := decode_at(s, lo)
		if sz <= 0 { sz = 1 }
		if !unicode.is_white_space(r) { break }
		lo += sz
	}
	for hi > lo {
		p := hi - 1
		for p > lo && (s[p] & 0xC0) == 0x80 { p -= 1 }
		r, _ := decode_at(s, p)
		if !unicode.is_white_space(r) { break }
		hi = p
	}
	return lo, hi
}

is_word_start_text :: proc(text: string, byte_pos: int, cur, prev: rune, have_prev: bool) -> bool {
	if byte_pos == 0 || !have_prev { return true }
	switch prev {
	case ' ', '_', '-', '/', '.': return true
	}
	if prev >= 'a' && prev <= 'z' && cur >= 'A' && cur <= 'Z' { return true }
	return false
}

// folded_equal reports whether query (whitespace stripped) equals text
// (trimmed) under fold_rune.
folded_equal :: proc(query, text: string) -> bool {
	qr, qpos, qok := next_query_rune(query, 0)
	lo, hi := trim_bounds(text)
	i := lo
	for qok {
		if i >= hi { return false }
		c, cb := decode_at(text, i)
		if cb <= 0 { cb = 1 }
		if fold_rune(c) != fold_rune(qr) { return false }
		i += cb
		qr, qpos, qok = next_query_rune(query, qpos)
	}
	return i >= hi
}

// folded_prefix reports whether text (trimmed) begins with query
// (whitespace stripped) under fold_rune.
folded_prefix :: proc(query, text: string) -> bool {
	qr, qpos, qok := next_query_rune(query, 0)
	lo, hi := trim_bounds(text)
	i := lo
	for qok {
		if i >= hi { return false }
		c, cb := decode_at(text, i)
		if cb <= 0 { cb = 1 }
		if fold_rune(c) != fold_rune(qr) { return false }
		i += cb
		qr, qpos, qok = next_query_rune(query, qpos)
	}
	return true
}

// folded_text_equal compares two whole strings trimmed and folded,
// keeping interior whitespace (exact option matching).
folded_text_equal :: proc(a, b: string) -> bool {
	alo, ahi := trim_bounds(a)
	blo, bhi := trim_bounds(b)
	i, j := alo, blo
	for {
		if i >= ahi || j >= bhi { return i >= ahi && j >= bhi }
		ra, sa := decode_at(a, i)
		if sa <= 0 { sa = 1 }
		rb, sb := decode_at(b, j)
		if sb <= 0 { sb = 1 }
		if fold_rune(ra) != fold_rune(rb) { return false }
		i += sa
		j += sb
	}
}

// fuzzy_match matches query against text case- and diacritic-folded as
// a subsequence. Empty (or whitespace-only) query matches with score 0
// and appends nothing. Query whitespace is ignored; target whitespace
// at the edges is trimmed (spans stay absolute in the original text).
// prefix_bonus awards the prefix-match bonus (combo disables it for
// detail/keyword fields so only the label gets it). When spans is
// non-nil and the match succeeds, the matched byte ranges are coalesced
// (adjacent runes merge) and appended as sorted, non-overlapping spans
// colored `match_color`; on failure spans is left untouched. No
// allocation happens here beyond growth of caller-owned `spans`.
fuzzy_match :: proc(query, text: string, spans: ^[dynamic]ui.Text_Span = nil, match_color: ui.Packed_Color = 0, prefix_bonus := true) -> Fuzzy_Match {
	qr, qpos, qok := next_query_rune(query, 0)
	if !qok {
		return Fuzzy_Match{score = 0, matched = true}
	}
	old_span_len := 0
	if spans != nil { old_span_len = len(spans^) }

	qr_fold := fold_rune(qr)
	text_runes := 0
	leading_runes := 0
	skipped_runes := 0
	first_match := true
	last_match_end := -1
	open_start := -1
	have_prev := false
	prev_rune: rune
	score: i32 = 0
	tlo, thi := trim_bounds(text)

	for i := tlo; i < thi; {
		c, cb := decode_at(text, i)
		if cb <= 0 { cb = 1 }
		text_runes += 1
		if qok && fold_rune(c) == qr_fold {
			if first_match {
				score -= i32(min(leading_runes, 20))
				first_match = false
			} else if skipped_runes > 0 {
				score -= i32(skipped_runes) * 4
			}
			skipped_runes = 0
			score += 10
			if last_match_end == i {
				score += 25
			}
			if is_word_start_text(text, i, c, prev_rune, have_prev) {
				score += 40
			}
			if spans != nil {
				if open_start >= 0 && last_match_end == i {
					// contiguous: extend the open span implicitly
				} else {
					if open_start >= 0 {
						append(spans, ui.Text_Span{start = i32(open_start), end = i32(last_match_end), color = match_color})
					}
					open_start = i
				}
			}
			last_match_end = i + cb
			qr, qpos, qok = next_query_rune(query, qpos)
			if qok { qr_fold = fold_rune(qr) }
		} else {
			if first_match {
				leading_runes += 1
			} else {
				skipped_runes += 1
			}
		}
		prev_rune = c
		have_prev = true
		i += cb
	}

	if qok {
		if spans != nil { resize(spans, old_span_len) }
		return Fuzzy_Match{score = 0, matched = false}
	}
	if spans != nil && open_start >= 0 {
		append(spans, ui.Text_Span{start = i32(open_start), end = i32(last_match_end), color = match_color})
	}
	score -= i32(min(text_runes / 8, 10))
	if folded_equal(query, text) {
		score += 5000
	}
	if prefix_bonus && folded_prefix(query, text) {
		score += 800
	}
	return Fuzzy_Match{score = score, matched = true}
}

package ui

// Find: the streaming searcher over text fragments (plan §9, slice 5).
// Text arrives as pieces — a source's text verbatim, a separator as
// defined (it belongs to no source), a Break where nothing may cross.
// Matches report as (source, byte) spans, the points area_select and
// the editor's selection take, so a match may start in one text box
// and end in another.
//
// The shipped searcher is Substring: case-insensitive, whitespace
// aliased browser-style (any whitespace run in text or query is one
// space; the query's own surrounding whitespace is dropped), KMP
// automaton, matches never overlap. It keeps only the query, its
// failure table, and a ring of the last query-length positions —
// memory of the query's size, not the text's.

import "core:mem"
import "core:unicode"
import uutf8 "core:unicode/utf8"
import buf "chiib:buffer"

// Find_Pos is a point in a source's text: the source (a text box's
// key, an editor's key — whatever names it to the app) and a byte
// offset in it.
Find_Pos :: struct {
	src:  u64,
	byte: i32,
}

// Find_Match is a found span: [start, end) in (src, byte) points; the
// two may lie in different sources.
Find_Match :: struct {
	start: Find_Pos,
	end:   Find_Pos,
}

Find_Piece_Kind :: enum u8 { Text_Piece, Sep_Piece, Break_Piece }

// Find_Piece is one step of the text a searcher is fed.
Find_Piece :: struct {
	kind: Find_Piece_Kind,
	at:   Find_Pos, // Text_Piece: position of its first byte
	text: string, // Text_Piece / Sep_Piece payload
}

find_piece_text :: proc(src: u64, at_byte: i32, text: string) -> Find_Piece {
	return {kind = .Text_Piece, at = {src = src, byte = at_byte}, text = text}
}

find_piece_sep :: proc(sep: string) -> Find_Piece {
	return {kind = .Sep_Piece, text = sep}
}

find_piece_break :: proc() -> Find_Piece {
	return {kind = .Break_Piece}
}

// Find_Found reports one match (user-data-carrying proc, the Odin
// shape of Rust's dyn FnMut).
Find_Found :: proc(user: rawptr, m: Find_Match)

// Substring_Searcher is the default case-insensitive,
// whitespace-aliasing substring searcher (KMP). Feed pieces with
// find_feed; finish with find_finish. Free with find_destroy.
Substring_Searcher :: struct {
	query:    []rune, // normalized (folded, whitespace collapsed/trimmed)
	fail:     []int, // KMP failure table over query
	state:    int, // how many query runes match the stream tail
	ring_src: []u64, // ring of last query-len positions (src per slot)
	ring_ok:  []bool, // slot has a position (separators have none)
	ring_pos: []i32, // byte offset in src
	ring_len: []i32, // rune byte length at ring_pos
	seen:     int, // runes read since last reset (ring write cursor)
	in_space: bool,
	allocator: mem.Allocator,
}

// find_fold lowercases a rune when the mapping is one rune (the full
// mapping of a few letters is several; they keep themselves).
find_fold :: proc(c: rune) -> rune {
	lo := unicode.to_lower(c)
	if lo != 0 { return lo }
	return c
}

is_find_space :: proc(c: rune) -> bool {
	return unicode.is_white_space(c)
}

// find_new builds a searcher for `query` (normalized: trimmed,
// whitespace runs collapsed to one space, case-folded per rune).
find_new :: proc(query: string, allocator := context.allocator) -> Substring_Searcher {
	norm := make([dynamic]rune, 0, len(query), allocator)
	trimmed := trim_space(query)
	for i := 0; i < len(trimmed); {
		c, sz := uutf8.decode_rune(transmute([]u8)trimmed[i:])
		if sz == 0 { sz = 1 }
		i += sz
		if is_find_space(c) {
			if len(norm) == 0 || norm[len(norm)-1] != ' ' {
				append(&norm, ' ')
			}
		} else {
			append(&norm, find_fold(c))
		}
	}
	// leading space can't occur (trimmed), trailing can't either
	m := len(norm)
	fail := make([]int, m, allocator)
	k := 0
	for i in 1..<m {
		for k > 0 && norm[i] != norm[k] { k = fail[k-1] }
		if norm[i] == norm[k] { k += 1 }
		fail[i] = k
	}
	return Substring_Searcher{
		query = norm[:],
		fail = fail,
		ring_src = make([]u64, m, allocator),
		ring_ok = make([]bool, m, allocator),
		ring_pos = make([]i32, m, allocator),
		ring_len = make([]i32, m, allocator),
		allocator = allocator,
	}
}

trim_space :: proc(s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi {
		c, sz := uutf8.decode_rune(transmute([]u8)s[lo:])
		if !is_find_space(c) { break }
		lo += max(sz, 1)
	}
	for hi > lo {
		// walk back over tail bytes of the last rune
		p := hi - 1
		for p > lo && (s[p] & 0xC0) == 0x80 { p -= 1 }
		c, _ := uutf8.decode_rune(transmute([]u8)s[p:])
		if !is_find_space(c) { break }
		hi = p
	}
	return s[lo:hi]
}

// find_destroy frees the searcher's query/failure/ring storage.
find_destroy :: proc(s: ^Substring_Searcher) {
	if s.query != nil { delete(s.query, s.allocator) }
	if s.fail != nil { delete(s.fail, s.allocator) }
	if s.ring_src != nil { delete(s.ring_src, s.allocator) }
	if s.ring_ok != nil { delete(s.ring_ok, s.allocator) }
	if s.ring_pos != nil { delete(s.ring_pos, s.allocator) }
	if s.ring_len != nil { delete(s.ring_len, s.allocator) }
}

find_reset :: proc(s: ^Substring_Searcher) {
	s.state = 0
	s.seen = 0
	s.in_space = false
}

// find_feed consumes one piece, reporting matches through `found` in
// order as they complete.
find_feed :: proc(s: ^Substring_Searcher, piece: Find_Piece, found: Find_Found, user: rawptr) {
	switch piece.kind {
	case .Text_Piece:
		for i := 0; i < len(piece.text); {
			c, sz := uutf8.decode_rune(transmute([]u8)piece.text[i:])
			if sz == 0 { sz = 1 }
			find_push(s, c, true, piece.at.src, piece.at.byte + i32(i), i32(sz), found, user)
			i += sz
		}
	case .Sep_Piece:
		for i := 0; i < len(piece.text); {
			c, sz := uutf8.decode_rune(transmute([]u8)piece.text[i:])
			if sz == 0 { sz = 1 }
			find_push(s, c, false, 0, 0, 0, found, user)
			i += sz
		}
	case .Break_Piece:
		find_reset(s)
	}
}

// find_finish reports anything left (nothing — matches report eagerly)
// and forgets the stream tail.
find_finish :: proc(s: ^Substring_Searcher, found: Find_Found, user: rawptr) {
	_ = found
	_ = user
	find_reset(s)
}

find_push :: proc(s: ^Substring_Searcher, ch: rune, has_pos: bool, src: u64, pos: i32, rlen: i32, found: Find_Found, user: rawptr) {
	m := len(s.query)
	if m == 0 { return }
	c: rune
	if is_find_space(ch) {
		if s.in_space { return }
		s.in_space = true
		c = ' '
	} else {
		s.in_space = false
		c = find_fold(ch)
	}
	slot := s.seen % m
	s.ring_ok[slot] = has_pos
	s.ring_src[slot] = src
	s.ring_pos[slot] = pos
	s.ring_len[slot] = rlen
	s.seen += 1
	for s.state > 0 && s.query[s.state] != c {
		s.state = s.fail[s.state-1]
	}
	if s.query[s.state] == c { s.state += 1 }
	if s.state == m {
		// the match is the last m runes: start = first positioned,
		// end = last positioned (+ its rune length)
		first := s.seen - m
		have_start := false
		have_end := false
		start_pos: Find_Pos
		end_pos: Find_Pos
		for k in 0..<m {
			idx := (first + k) % m
			if !s.ring_ok[idx] { continue }
			if !have_start {
				start_pos = {src = s.ring_src[idx], byte = s.ring_pos[idx]}
				have_start = true
			}
			end_pos = {src = s.ring_src[idx], byte = s.ring_pos[idx] + s.ring_len[idx]}
			have_end = true
		}
		if have_start && have_end {
			found(user, Find_Match{start = start_pos, end = end_pos})
		}
		// matches do not overlap: start over after this one
		was_space := s.in_space
		find_reset(s)
		s.in_space = was_space
	}
}

// --- convenience drivers ---

// find_in_area searches an area's fragments (declaration order, each
// followed by its separator) and appends matches to `out`.
find_in_area :: proc(ctx: ^Context, area_key: u64, query: string, out: ^[dynamic]Find_Match, allocator := context.allocator) {
	s := find_new(query, allocator)
	defer find_destroy(&s)
	it := text_fragments_begin(ctx, area_key)
	has_prev := false
	prev: Text_Fragment
	for {
		frag, ok := text_fragments_next(ctx, &it)
		if !ok { break }
		if has_prev {
			find_feed(&s, find_piece_text(prev.key, 0, prev.text), collect_match, out)
			find_feed(&s, find_piece_sep(prev.sep), collect_match, out)
		}
		prev = frag
		has_prev = true
	}
	if has_prev {
		find_feed(&s, find_piece_text(prev.key, 0, prev.text), collect_match, out)
	}
	find_finish(&s, collect_match, out)
}

collect_match :: proc(user: rawptr, m: Find_Match) {
	out := cast(^[dynamic]Find_Match)user
	append(out, m)
}

// find_in_document searches a buffer document: lines fed in order
// with "\n" separators between them (whitespace aliasing makes a
// match cross lines). Matches are in document byte offsets under
// `src`. Returns false when the document has no lines (never — a
// document always has ≥1 line; kept for symmetry with callers).
find_in_document :: proc(d: ^buf.Document, src: u64, query: string, out: ^[dynamic]Find_Match, allocator := context.allocator) -> bool {
	s := find_new(query, allocator)
	defer find_destroy(&s)
	n := buf.document_line_count(d)
	for line in 0..<n {
		a, _ := buf.document_line_range(d, line)
		text := buf.document_line_text(d, line)
		find_feed(&s, find_piece_text(src, i32(a), text), collect_match, out)
		delete(text, d.allocator)
		if line + 1 < n {
			find_feed(&s, find_piece_sep("\n"), collect_match, out)
		}
	}
	find_finish(&s, collect_match, out)
	return true
}

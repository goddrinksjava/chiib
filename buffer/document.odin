package buffer

import "core:mem"
import "core:strings"
import "core:unicode"
import uutf8 "core:unicode/utf8"

// Document is the editor's text model: chunked storage with a line
// index, a version counter, a selection, and undo history. Offsets are
// UTF-8 byte offsets on rune boundaries; text is LF-normalized at its
// doors (insert, set_text). Pure Odin: no rendering or platform types;
// the editor widget (chiib:widgets) owns layout over this model.
//
// Storage is a chunk list (roughly 4 KiB chunks) with a Fenwick line
// index over per-line byte counts, so line lookups are O(log chunks)
// and edits touch one chunk plus O(log lines) index work. Every
// replace bumps version — the key layout caches are built on (line
// hashes + version together). grapheme_boundary moves by UAX #29
// cluster rules (core:unicode grapheme ranges, ZWJ joining, regional
// indicators); word steps split by Unicode word-segment classes.

Document :: struct {
	chunks:      [dynamic][]u8, // owned chunk buffers, in order
	// line index: per-chunk line counts + 1-indexed Fenwick trees over
	// chunk byte lengths and newline counts for O(log chunks) lookups.
	chunk_lines: [dynamic]Chunk_Lines, // parallel to chunks
	byte_bit:    [dynamic]int, // 1-indexed Fenwick over len(chunks[i])
	line_bit:    [dynamic]int, // 1-indexed Fenwick over chunk_lines[i].count
	total_lines: int, // total '\n' count across all chunks (lines = total_lines + 1)
	total_len:   int,
	version:     u64,
	sel:         Selection,
	history:     History,
	max_len:     int, // 0 = unbounded; insertion trims at a rune boundary
	allocator:   mem.Allocator,
}

Chunk_Lines :: struct {
	count:  i32, // newlines in this chunk
	first:  i32, // byte offset of first '\n' in chunk (-1 if none)
	// per-line start offsets within the chunk, lazily built when the
	// chunk is queried for its lines (line_starts, count+1 entries).
	starts: [dynamic]i32,
	built:  bool,
}

Selection :: struct {
	anchor: int, // fixed end (byte offset)
	head:   int, // caret end (byte offset)
}

Editor_Caret :: struct {
	anchor: int,
	head:   int,
}

// --- construction / teardown ---

document_new :: proc(allocator := context.allocator) -> Document {
	d := Document{allocator = allocator}
	d.chunks.allocator = allocator
	d.chunk_lines.allocator = allocator
	d.byte_bit.allocator = allocator
	d.line_bit.allocator = allocator
	d.history.undo.allocator = allocator
	d.history.redo.allocator = allocator
	return d
}

document_from_text :: proc(text: string, allocator := context.allocator) -> Document {
	d := document_new(allocator)
	document_set_text(&d, text)
	return d
}

document_destroy :: proc(d: ^Document) {
	for c in d.chunks { delete(c, d.allocator) }
	delete(d.chunks)
	for &cl in d.chunk_lines {
		if cl.starts != nil { delete(cl.starts) }
	}
	delete(d.chunk_lines)
	delete(d.byte_bit)
	delete(d.line_bit)
	history_destroy(d)
}

document_set_text :: proc(d: ^Document, text: string) {
	// replace whole content: history dropped, caret to the end
	for c in d.chunks { delete(c, d.allocator) }
	clear(&d.chunks)
	for &cl in d.chunk_lines {
		if cl.starts != nil { delete(cl.starts) }
	}
	clear(&d.chunk_lines)
	clear(&d.byte_bit)
	clear(&d.line_bit)
	d.total_lines = 0
	buf := normalize_newlines(text, d.allocator)
	defer delete(buf, d.allocator)
	d.total_len = 0
	d.version += 1
	keep := len(buf)
	if d.max_len > 0 && keep > d.max_len {
		keep = d.max_len
		for keep > 0 && keep < len(buf) && (buf[keep] & 0xC0) == 0x80 { keep -= 1 }
	}
	if keep > 0 {
		chunk_append(d, buf[:keep])
	}
	history_clear(d)
	d.sel = Selection{anchor = d.total_len, head = d.total_len}
}

document_len :: proc(d: ^Document) -> int { return d.total_len }
document_version :: proc(d: ^Document) -> u64 { return d.version }
document_selection :: proc(d: ^Document) -> Selection { return d.sel }

// document_text returns the whole text as a fresh string (caller frees
// with delete(s)).
document_text :: proc(d: ^Document) -> string {
	out := make([]u8, d.total_len, d.allocator)
	pos := 0
	for c in d.chunks {
		copy(out[pos:], c)
		pos += len(c)
	}
	return string(out)
}

// document_slice returns bytes [a, b) as a fresh string (caller frees).
document_slice :: proc(d: ^Document, a_in, b_in: int) -> string {
	return document_slice_alloc(d, a_in, b_in, d.allocator)
}

// document_slice_alloc is document_slice with an explicit allocator.
document_slice_alloc :: proc(d: ^Document, a_in, b_in: int, allocator: mem.Allocator) -> string {
	a := clamp(a_in, 0, d.total_len)
	b := clamp(b_in, a, d.total_len)
	if b <= a { return "" }
	out := make([]u8, b - a, allocator)
	written := 0
	ci := chunk_index_at(d, a)
	if ci < 0 { return string(out) }
	chunk_start := chunk_offset(d, ci)
	for ci < len(d.chunks) && chunk_start < b {
		c := d.chunks[ci]
		chunk_end := chunk_start + len(c)
		if chunk_end > a {
			lo := max(a, chunk_start) - chunk_start
			hi := min(b, chunk_end) - chunk_start
			copy(out[written:], c[lo:hi])
			written += hi - lo
		}
		chunk_start = chunk_end
		ci += 1
	}
	return string(out)
}

// document_selected_text returns the selection's text (caller frees).
document_selected_text :: proc(d: ^Document) -> string {
	lo, hi := selection_range(d.sel)
	return document_slice(d, lo, hi)
}

// normalize_newlines returns a fresh LF-normalized copy (caller frees):
// CRLF and lone CR become LF.
normalize_newlines :: proc(s: string, allocator := context.allocator) -> []u8 {
	out := make([dynamic]u8, 0, len(s), allocator)
	bytes := transmute([]u8)s
	i := 0
	for i < len(bytes) {
		b := bytes[i]
		if b == '\r' {
			append(&out, '\n')
			if i + 1 < len(bytes) && bytes[i+1] == '\n' { i += 1 }
		} else {
			append(&out, b)
		}
		i += 1
	}
	return out[:]
}

// dyn_insert inserts value at index idx in a dynamic array (shifting
// later elements right). Used for chunk-list splicing.
dyn_insert :: proc(arr: ^[dynamic]$E, idx: int, value: E) {
	reserve(arr, len(arr^) + 1)
	append(arr, value)
	for i := len(arr^) - 1; i > idx; i -= 1 {
		arr^[i] = arr^[i-1]
	}
	arr^[idx] = value
}

// --- chunks ---

CHUNK_TARGET :: 4096

chunk_append :: proc(d: ^Document, bytes: []u8) {
	// append bytes, splitting at rune boundaries into ~4 KiB chunks
	start := 0
	for start < len(bytes) {
		end := min(start + CHUNK_TARGET, len(bytes))
		// back off to a rune boundary (only mid-split points can split)
		for end > start && end < len(bytes) && (bytes[end] & 0xC0) == 0x80 {
			end -= 1
		}
		chunk := make([]u8, end - start, d.allocator)
		copy(chunk, bytes[start:end])
		append(&d.chunks, chunk)
		append(&d.chunk_lines, chunk_line_info(chunk, d.allocator))
		d.total_len += end - start
		start = end
	}
	bit_rebuild(d)
}

// --- Fenwick trees over chunk byte lengths and newline counts ---

bit_rebuild :: proc(d: ^Document) {
	n := len(d.chunks)
	resize(&d.byte_bit, n + 1)
	resize(&d.line_bit, n + 1)
	if n == 0 {
		d.byte_bit[0] = 0
		d.line_bit[0] = 0
		d.total_lines = 0
		return
	}
	mem.zero_slice(d.byte_bit[:])
	mem.zero_slice(d.line_bit[:])
	tot_l := 0
	for i in 1..=n {
		bl := len(d.chunks[i - 1])
		ll := int(d.chunk_lines[i - 1].count)
		tot_l += ll
		d.byte_bit[i] += bl
		d.line_bit[i] += ll
		j := i + (i & -i)
		if j <= n {
			d.byte_bit[j] += d.byte_bit[i]
			d.line_bit[j] += d.line_bit[i]
		}
	}
	d.total_lines = tot_l
}

bit_prefix :: proc(bit: []int, count: int) -> int {
	n := min(count, len(bit) - 1)
	s := 0
	for i := n; i > 0; i -= i & -i {
		s += bit[i]
	}
	return s
}

// bit_find_ge returns the smallest 0-based chunk index whose inclusive
// prefix sum is >= target (for target >= 1), together with the prefix
// sum strictly before that index.
bit_find_ge :: proc(bit: []int, target: int) -> (idx: int, prefix_before: int) {
	n := len(bit) - 1
	if n <= 0 { return 0, 0 }
	pos := 0
	acc := 0
	step := 1
	for (step << 1) <= n { step <<= 1 }
	for step > 0 {
		next := pos + step
		if next <= n && acc + bit[next] < target {
			pos = next
			acc += bit[next]
		}
		step >>= 1
	}
	return pos, acc
}

chunk_line_info :: proc(chunk: []u8, allocator: mem.Allocator) -> Chunk_Lines {
	cl := Chunk_Lines{first = -1}
	for i in 0..<len(chunk) {
		if chunk[i] == '\n' {
			if cl.first < 0 { cl.first = i32(i) }
			cl.count += 1
		}
	}
	return cl
}

chunk_ensure_starts :: proc(cl: ^Chunk_Lines, chunk: []u8, allocator: mem.Allocator) {
	if cl.built { return }
	if cl.starts == nil {
		cl.starts = make([dynamic]i32, 0, int(cl.count) + 1, allocator)
	}
	append(&cl.starts, 0)
	for i in 0..<len(chunk) {
		if chunk[i] == '\n' { append(&cl.starts, i32(i) + 1) }
	}
	cl.built = true
}

// chunk_index_at returns the chunk index containing byte offset off
// (off == total_len returns the last chunk, or -1 when empty). O(log C).
chunk_index_at :: proc(d: ^Document, off: int) -> int {
	if len(d.chunks) == 0 { return -1 }
	if off <= 0 { return 0 }
	if off >= d.total_len { return len(d.chunks) - 1 }
	idx, _ := bit_find_ge(d.byte_bit[:], off + 1)
	if idx >= len(d.chunks) { return len(d.chunks) - 1 }
	return idx
}

chunk_offset :: proc(d: ^Document, idx: int) -> int {
	if idx <= 0 { return 0 }
	return bit_prefix(d.byte_bit[:], idx)
}

// chunk_rebuild_line_info recomputes a chunk's line info after an edit.
chunk_rebuild_line_info :: proc(d: ^Document, idx: int) {
	cl := &d.chunk_lines[idx]
	if cl.starts != nil {
		delete(cl.starts)
		cl.starts = nil
	}
	fresh := chunk_line_info(d.chunks[idx], d.allocator)
	cl.count = fresh.count
	cl.first = fresh.first
	cl.built = false
}

// chunk_lines_replace frees the old entry's lazy starts, then stores
// fresh line info for chunk idx.
chunk_lines_replace :: proc(d: ^Document, idx: int, chunk: []u8) {
	cl := &d.chunk_lines[idx]
	if cl.starts != nil { delete(cl.starts) }
	d.chunk_lines[idx] = chunk_line_info(chunk, d.allocator)
}

// chunk_split_at splits chunk idx at local byte `at` into two chunks
// (both halves re-indexed). Requires 0 <= at <= len(chunk); a split at
// 0 or at the end is a no-op returning idx.
chunk_split_at :: proc(d: ^Document, idx: int, at: int) -> int {
	c := d.chunks[idx]
	if at <= 0 || at >= len(c) { return idx }
	left := make([]u8, at, d.allocator)
	copy(left, c[:at])
	right := make([]u8, len(c) - at, d.allocator)
	copy(right, c[at:])
	delete(c, d.allocator)
	d.chunks[idx] = left
	chunk_lines_replace(d, idx, left)
	dyn_insert(&d.chunks, idx + 1, right)
	dyn_insert(&d.chunk_lines, idx + 1, chunk_line_info(right, d.allocator))
	return idx
}

// chunk_merge_from merges chunk idx with idx+1 when their combined
// size fits the target (keeps chunk count bounded after deletions).
// Returns true if merged.
chunk_merge_from :: proc(d: ^Document, idx: int) -> bool {
	if idx < 0 || idx + 1 >= len(d.chunks) { return false }
	a := d.chunks[idx]
	b := d.chunks[idx+1]
	if len(a) + len(b) > CHUNK_TARGET { return false }
	merged := make([]u8, len(a) + len(b), d.allocator)
	copy(merged, a)
	copy(merged[len(a):], b)
	delete(a, d.allocator)
	delete(b, d.allocator)
	d.chunks[idx] = merged
	chunk_lines_replace(d, idx, merged)
	ordered_remove(&d.chunks, idx + 1)
	cl := d.chunk_lines[idx+1]
	if cl.starts != nil { delete(cl.starts) }
	ordered_remove(&d.chunk_lines, idx + 1)
	return true
}

// --- rune boundaries / grapheme steps ---

is_rune_boundary :: proc(d: ^Document, off: int) -> bool {
	if off < 0 || off > d.total_len { return false }
	if off == 0 || off == d.total_len { return true }
	idx := chunk_index_at(d, off)
	local := off - chunk_offset(d, idx)
	return (d.chunks[idx][local] & 0xC0) != 0x80
}

// snap rounds an offset down onto a rune boundary, clamped to the end.
document_snap :: proc(d: ^Document, off: int) -> int {
	o := clamp(off, 0, d.total_len)
	for o > 0 && !is_rune_boundary(d, o) { o -= 1 }
	return o
}

byte_at :: proc(d: ^Document, off: int) -> u8 {
	idx := chunk_index_at(d, off)
	if idx < 0 { return 0 }
	return d.chunks[idx][off - chunk_offset(d, idx)]
}

// decode_rune_at decodes the rune starting at off (off at a boundary).
// Returns (rune, size). Out-of-range returns (0, 0).
decode_rune_at :: proc(d: ^Document, off: int) -> (rune, int) {
	if off < 0 || off >= d.total_len { return 0, 0 }
	idx := chunk_index_at(d, off)
	local := off - chunk_offset(d, idx)
	chunk := d.chunks[idx]
	// a rune never straddles a chunk (splits back off to boundaries)
	r, sz := uutf8.decode_rune(chunk[local:])
	if sz == 0 { sz = 1 }
	return r, sz
}

prev_rune_boundary :: proc(d: ^Document, off: int) -> int {
	o := document_snap(d, off)
	if o == 0 { return 0 }
	// step back over continuation bytes to the lead byte
	o -= 1
	for o > 0 && (byte_at(d, o) & 0xC0) == 0x80 { o -= 1 }
	return o
}

next_rune_boundary :: proc(d: ^Document, off: int) -> int {
	o := document_snap(d, off)
	if o >= d.total_len { return d.total_len }
	_, sz := decode_rune_at(d, o)
	next := o + sz
	if next > d.total_len { next = d.total_len }
	return next
}

// grapheme_prev returns the start of the grapheme cluster ending at off.
grapheme_prev :: proc(d: ^Document, off: int) -> int {
	o := document_snap(d, off)
	if o == 0 { return 0 }
	// find the last rune start before o
	start := prev_rune_boundary(d, o)
	// walk back while the boundary is not a grapheme break
	for start > 0 && !is_grapheme_break(d, start) {
		start = prev_rune_boundary(d, start)
	}
	return start
}

// grapheme_next returns the end of the grapheme cluster starting at off.
grapheme_next :: proc(d: ^Document, off: int) -> int {
	o := document_snap(d, off)
	if o >= d.total_len { return d.total_len }
	nxt := next_rune_boundary(d, o)
	for nxt < d.total_len && !is_grapheme_break(d, nxt) {
		nxt = next_rune_boundary(d, nxt)
	}
	return nxt
}

// is_grapheme_break reports whether byte offset `at` (a rune boundary,
// 0 < at < len) is a UAX #29 grapheme break between the runes around it.
is_grapheme_break :: proc(d: ^Document, at: int) -> bool {
	if at <= 0 || at >= d.total_len { return true }
	prev_off := prev_rune_boundary(d, at)
	prev_r, _ := decode_rune_at(d, prev_off)
	next_r, _ := decode_rune_at(d, at)
	return grapheme_break_between(prev_r, next_r, d, at)
}

grapheme_break_between :: proc(prev_r, next_r: rune, d: ^Document, at: int) -> bool {
	// GB1/GB2 are structural (before first / after last: handled by caller)
	// GB3: no break CR x LF
	if prev_r == '\r' && next_r == '\n' { return false }
	// GB4/GB5: break after/before control, CR, LF
	if prev_r == '\n' || prev_r == '\r' { return true }
	if next_r == '\n' || next_r == '\r' { return true }
	if unicode.is_control(prev_r) { return true }
	if unicode.is_control(next_r) { return true }
	// GB6-8: Hangul syllable sequences (L/V/T/LV/LVT)
	if hangul_no_break(prev_r, next_r) { return false }
	// GB9: Extend, ZWJ x (no break before ZWJ/extend)
	if unicode.is_grapheme_extend(next_r) { return false }
	if next_r == '\u200D' { return false }
	// GB11: extended pictographic x ZWJ x extended pictographic —
	// approximate: no break after ZWJ when an extended pictographic
	// precedes the ZWJ cluster (look back skipping extend chars)
	if prev_r == '\u200D' && is_extended_pictographic(next_r) {
		// look back: ZWJ's cluster starts after skipping Extend runes
		off := prev_rune_boundary(d, at) // ZWJ offset
		for off > 0 {
			p := prev_rune_boundary(d, off)
			r, _ := decode_rune_at(d, p)
			if unicode.is_grapheme_extend(r) || r == '\u200D' {
				off = p
				continue
			}
			if is_extended_pictographic(r) { return false }
			break
		}
	}
	// GB12/13: regional indicators pair up (no break between pairs)
	if is_regional_indicator(prev_r) && is_regional_indicator(next_r) {
		// count consecutive RIs ending at at (inclusive of prev)
		count := 1
		off := prev_rune_boundary(d, at)
		for off > 0 {
			p := prev_rune_boundary(d, off)
			r, _ := decode_rune_at(d, p)
			if !is_regional_indicator(r) { break }
			count += 1
			off = p
		}
		// no break when an odd number of RIs precede (pair completes)
		return count % 2 == 0
	}
	return true
}

is_regional_indicator :: proc(r: rune) -> bool {
	return r >= 0x1F1E6 && r <= 0x1F1FF
}

is_extended_pictographic :: proc(r: rune) -> bool {
	// Extended_Pictographic coverage for ZWJ emoji sequences.
	return (r >= 0x1F000 && r <= 0x1FAFF) ||
		(r >= 0x2600 && r <= 0x27BF) ||
		(r >= 0x2300 && r <= 0x23FF) ||
		(r >= 0x25AA && r <= 0x25FE) ||
		(r >= 0x2B05 && r <= 0x2B07) ||
		r == 0x00A9 || r == 0x00AE ||
		r == 0x203C || r == 0x2049 ||
		r == 0x2122 || r == 0x2139 ||
		r == 0x2764 || r == 0x2B50 || r == 0x2B55 ||
		r == 0x3030 || r == 0x303D ||
		r == 0x3297 || r == 0x3299
}

Hangul_Class :: enum u8 { None, L, V, T, LV, LVT }

hangul_class :: proc(r: rune) -> Hangul_Class {
	if r >= 0x1100 && r <= 0x115F { return .L }
	if r >= 0xA960 && r <= 0xA97C { return .L }
	if r >= 0x1160 && r <= 0x11FF {
		// jungseong block: V is 0x1160..0x11A7, T is 0x11A8..0x11FF
		if r <= 0x11A7 { return .V }
		return .T
	}
	if r >= 0xD7B0 && r <= 0xD7C6 { return .V }
	if r >= 0xD7CB && r <= 0xD7FB { return .T }
	if r >= 0xAC00 && r <= 0xD7A3 {
		if (r - 0xAC00) % 28 == 0 { return .LV }
		return .LVT
	}
	return .None
}

hangul_no_break :: proc(a, b: rune) -> bool {
	ca := hangul_class(a)
	cb := hangul_class(b)
	if ca == .L && (cb == .L || cb == .V || cb == .LV || cb == .LVT) { return true }
	if (ca == .LV || ca == .V) && (cb == .V || cb == .T) { return true }
	if (ca == .LVT || ca == .T) && cb == .T { return true }
	return false
}

is_word_rune :: proc(r: rune) -> bool {
	return r == '_' || unicode.is_letter(r) || unicode.is_digit(r)
}

// word_left: start of the last word at or before off on its line; at a
// line start, the end of the line before (off - 1 in bytes of '\n').
document_word_left :: proc(d: ^Document, off: int) -> int {
	ls := document_line_start_of(d, off)
	if off <= ls {
		if off == 0 { return 0 }
		return off - 1
	}
	// scan the line segment [ls, off) for the last word start
	result := ls
	i := ls
	for i < off {
		r, sz := decode_rune_at(d, i)
		if is_word_rune(r) {
			result = i
			// consume the whole word run for the next segments
			for i < off {
				r2, sz2 := decode_rune_at(d, i)
				if !is_word_rune(r2) { break }
				i += sz2
			}
			continue
		}
		i += sz
	}
	return result
}

// word_right: end of the next word on the line; at a line end, the
// start of the line after.
document_word_right :: proc(d: ^Document, off: int) -> int {
	le := document_line_end_of(d, off)
	if off >= le {
		if off >= d.total_len { return d.total_len }
		return off + 1
	}
	i := off
	for i < le {
		r, sz := decode_rune_at(d, i)
		if is_word_rune(r) {
			// consume to word end
			for i < le {
				r2, sz2 := decode_rune_at(d, i)
				if !is_word_rune(r2) { break }
				i += sz2
			}
			return i
		}
		i += sz
	}
	return le
}

// word_range returns the word-boundary segment containing off: a word,
// a whitespace run, or a punctuation run (the double-click unit).
document_word_range :: proc(d: ^Document, off: int) -> (int, int) {
	o := document_snap(d, off)
	line := document_line_of(d, o)
	ls := document_line_start(d, line)
	le := document_line_end(d, line)
	if ls == le { return o, o }
	local := min(o, le)
	// segment class of the rune at local (or the last before line end)
	probe := local
	if probe >= le { probe = prev_rune_boundary(d, le) }
	cls := segment_class(d, probe)
	start := probe
	for start > ls {
		p := prev_rune_boundary(d, start)
		if segment_class(d, p) != cls { break }
		start = p
	}
	end := probe
	for end < le {
		n := next_rune_boundary(d, end)
		if segment_class(d, end) != cls { break }
		end = n
	}
	return start, end
}

Seg_Class :: enum u8 { Word, Space, Punct }

segment_class :: proc(d: ^Document, off: int) -> Seg_Class {
	r, _ := decode_rune_at(d, off)
	if unicode.is_white_space(r) { return .Space }
	if is_word_rune(r) { return .Word }
	return .Punct
}

// segment_start_back returns the start of the segment (maximal run of
// one class) ending at off, bounded below by ls.
segment_start_back :: proc(d: ^Document, off, ls: int) -> int {
	if off <= ls { return ls }
	cls := segment_class(d, prev_rune_boundary(d, off))
	i := off
	for i > ls {
		p := prev_rune_boundary(d, i)
		if segment_class(d, p) != cls { break }
		i = p
	}
	return i
}

// del_word_back: Ctrl+Backspace's low end. The segment ending at the
// caret goes, plus the whitespace run before it when it is a word or
// punctuation segment ("foo bar|" -> 3, eating " bar"; "foo |" -> 0).
document_del_word_back :: proc(d: ^Document, off: int) -> int {
	ls := document_line_start_of(d, off)
	if off <= ls {
		if off == 0 { return 0 }
		return off - 1
	}
	start := segment_start_back(d, off, ls)
	cls := segment_class(d, start)
	if cls == .Space {
		if start > ls {
			// a word or punctuation run before the whitespace goes with it
			if segment_class(d, prev_rune_boundary(d, start)) != .Space {
				return segment_start_back(d, start, ls)
			}
		}
		return start
	}
	// Word or punct: also take the whitespace run before it, if any.
	if start > ls {
		before := prev_rune_boundary(d, start)
		if segment_class(d, before) == .Space {
			return segment_start_back(d, start, ls)
		}
	}
	return start
}

// del_word_fwd: Ctrl+Delete's high end.
document_del_word_fwd :: proc(d: ^Document, off: int) -> int {
	le := document_line_end_of(d, off)
	if off >= le {
		if off >= d.total_len { return d.total_len }
		return off + 1
	}
	cls := segment_class(d, off)
	i := off
	for i < le {
		n := next_rune_boundary(d, i)
		if segment_class(d, i) != cls { break }
		i = n
	}
	if cls == .Space {
		// whitespace + following non-space segment (word or punctuation)
		if i < le {
			next_cls := segment_class(d, i)
			if next_cls != .Space {
				for i < le {
					n := next_rune_boundary(d, i)
					if segment_class(d, i) != next_cls { break }
					i = n
				}
			}
		}
	}
	return i
}

// --- lines ---

// document_line_count: one more than the number of '\n' (a trailing
// newline leaves an empty last line). O(1).
document_line_count :: proc(d: ^Document) -> int {
	return d.total_lines + 1
}

// document_line_start returns the offset line `line` starts at
// (line >= line_count -> the end). O(log C).
document_line_start :: proc(d: ^Document, line: int) -> int {
	if line <= 0 { return 0 }
	if line >= document_line_count(d) { return d.total_len }
	ci, lines_before := bit_find_ge(d.line_bit[:], line)
	if ci >= len(d.chunks) { return d.total_len }
	cl := &d.chunk_lines[ci]
	chunk_ensure_starts(cl, d.chunks[ci], d.allocator)
	remaining := line - lines_before
	return chunk_offset(d, ci) + int(cl.starts[remaining])
}

// document_each_line invokes cb(line_index, line_text, user) for every
// line in [start_line, end_line) by streaming directly across chunks in
// O(N) total time with a single reusable scratch buffer.
document_each_line :: proc(
	d: ^Document,
	start_line, end_line: int,
	cb: proc(line_idx: int, text: string, user: rawptr),
	user: rawptr,
) {
	lc := document_line_count(d)
	lo := clamp(start_line, 0, lc)
	hi := clamp(end_line, lo, lc)
	if hi <= lo { return }
	// Lazy-allocated only when a line spans multiple chunks (zero alloc on
	// the common single-chunk fast path).
	scratch: [dynamic]u8
	defer delete(scratch)
	off := document_line_start(d, lo)
	ci := chunk_index_at(d, off)
	local := ci >= 0 ? off - chunk_offset(d, ci) : 0
	line := lo
	for line < hi {
		clear(&scratch)
		for ci >= 0 && ci < len(d.chunks) {
			c := d.chunks[ci]
			nl := -1
			for i in local..<len(c) {
				if c[i] == '\n' { nl = i; break }
			}
			if nl >= 0 {
				if len(scratch) == 0 {
					// Fast zero-copy path: whole line lives inside one chunk.
					cb(line, string(c[local:nl]), user)
				} else {
					append(&scratch, ..c[local:nl])
					cb(line, string(scratch[:]), user)
				}
				local = nl + 1
				if local >= len(c) { ci += 1; local = 0 }
				line += 1
				break
			}
			append(&scratch, ..c[local:])
			ci += 1
			local = 0
		}
		if ci < 0 || ci >= len(d.chunks) {
			if line < hi {
				cb(line, string(scratch[:]), user)
				line += 1
			}
		}
	}
}

// document_line_end returns the offset line's text ends at (before \n).
document_line_end :: proc(d: ^Document, line: int) -> int {
	if line + 1 >= document_line_count(d) { return d.total_len }
	return document_line_start(d, line + 1) - 1
}

document_line_range :: proc(d: ^Document, line: int) -> (int, int) {
	return document_line_start(d, line), document_line_end(d, line)
}

// document_line_text returns a line's text (fresh string; caller frees).
document_line_text :: proc(d: ^Document, line: int) -> string {
	return document_line_text_alloc(d, line, d.allocator)
}

// document_line_text_alloc is document_line_text with an explicit allocator.
document_line_text_alloc :: proc(d: ^Document, line: int, allocator: mem.Allocator) -> string {
	a, b := document_line_range(d, line)
	return document_slice_alloc(d, a, b, allocator)
}

// document_line_of returns the line an offset is on.
document_line_of :: proc(d: ^Document, off: int) -> int {
	o := clamp(off, 0, d.total_len)
	if d.total_len == 0 { return 0 }
	if o == d.total_len && byte_at(d, o - 1) == '\n' {
		return document_line_count(d) - 1
	}
	// count newlines before o in O(log C) via line_bit
	idx := chunk_index_at(d, o)
	count := idx > 0 ? bit_prefix(d.line_bit[:], idx) : 0
	if idx >= 0 && idx < len(d.chunks) {
		local := o - chunk_offset(d, idx)
		c := d.chunks[idx]
		for i in 0..<local {
			if c[i] == '\n' { count += 1 }
		}
	}
	return count
}

document_line_start_of :: proc(d: ^Document, off: int) -> int {
	return document_line_start(d, document_line_of(d, off))
}

document_line_end_of :: proc(d: ^Document, off: int) -> int {
	return document_line_end(d, document_line_of(d, off))
}

// document_line_range_with_newline: the whole line including its \n.
document_line_range_with_newline :: proc(d: ^Document, off: int) -> (int, int) {
	line := document_line_of(d, off)
	a, b := document_line_range(d, line)
	if b < d.total_len { b += 1 }
	return a, b
}

// document_line_hashes: one FNV-1a hash per line (length folded in) —
// what a layout cache compares to find the lines an edit changed.
document_line_hashes :: proc(d: ^Document, allocator := context.allocator) -> []u64 {
	n := document_line_count(d)
	out := make([]u64, n, allocator)
	// single streaming pass over chunks (O(bytes), not O(lines * chunks))
	li := 0
	h: u64 = 0xcbf29ce484222325
	ln: u64 = 0
	for c in d.chunks {
		for b in c {
			if b == '\n' {
				h ~= (ln << 32) | (ln >> 32)
				out[li] = h
				li += 1
				h = 0xcbf29ce484222325
				ln = 0
			} else {
				h ~= u64(b)
				h *= 0x100000001b3
				ln += 1
			}
		}
	}
	if li < n {
		h ~= (ln << 32) | (ln >> 32)
		out[li] = h
	}
	return out
}

// --- edits ---

Edit :: struct {
	at:       int,
	deleted:  string, // owned (allocator)
	inserted: string, // owned (allocator)
}

// document_replace is the public raw replace: it clamps the selection
// and invalidates undo/redo (the replacement is not recorded).
document_replace :: proc(d: ^Document, a, b: int, with: string) -> Edit {
	e := replace_core(d, a, b, with)
	history_clear(d)
	return e
}

// replace_core performs the splice without touching history (used by
// document_apply and undo/redo which manage their own history records).
replace_core :: proc(d: ^Document, a, b: int, with: string) -> Edit {
	aa := clamp(a, 0, d.total_len)
	bb := clamp(b, aa, d.total_len)
	aa = document_snap(d, aa)
	bb = document_snap(d, bb)
	deleted := document_slice(d, aa, bb)

	// splice: rebuild the affected span between chunk boundaries.
	if aa == bb && len(with) == 0 {
		return Edit{at = aa, deleted = deleted, inserted = ""}
	}

	// delete [aa, bb)
	if bb > aa {
		document_delete_range_raw(d, aa, bb)
	}
	// insert `with` at aa
	if len(with) > 0 {
		document_insert_raw(d, aa, with)
	}
	d.version += 1
	// selection stays valid after a raw splice
	d.sel.anchor = document_snap(d, d.sel.anchor)
	d.sel.head = document_snap(d, d.sel.head)
	ins := make([]u8, len(with), d.allocator)
	if len(with) > 0 { copy(ins, with) }
	return Edit{at = aa, deleted = deleted, inserted = string(ins)}
}

document_delete_range_raw :: proc(d: ^Document, a, b: int) {
	// delete bytes [a, b) by rebuilding affected chunks
	changed := a
	_ = changed
	// find span of chunks [ci_a, ci_b]
	ci_a := chunk_index_at(d, a)
	if ci_a < 0 { return }
	ci_b := chunk_index_at(d, b - 1)
	if b == a { return }
	off_a := chunk_offset(d, ci_a)
	off_b := chunk_offset(d, ci_b)
	local_a := a - off_a
	local_b := b - off_b // end within ci_b (exclusive)

	// head of ci_a + tail of ci_b form the merged remainder chunk
	head := d.chunks[ci_a][:local_a]
	tail := d.chunks[ci_b][local_b:]
	merged := make([]u8, len(head) + len(tail), d.allocator)
	copy(merged, head)
	copy(merged[len(head):], tail)

	// free chunks ci_a..ci_b, drop their line infos
	for i in ci_a..=ci_b {
		delete(d.chunks[i], d.allocator)
		cl := &d.chunk_lines[i]
		if cl.starts != nil { delete(cl.starts) }
	}
	// remove the span, insert merged (if non-empty, or keep one empty
	// chunk when it was the only content? empty doc has zero chunks)
	for i := ci_b; i >= ci_a; i -= 1 {
		ordered_remove(&d.chunks, i)
		ordered_remove(&d.chunk_lines, i)
	}
	if len(merged) > 0 {
		if len(merged) <= CHUNK_TARGET * 3 / 2 {
			dyn_insert(&d.chunks, ci_a, merged)
			dyn_insert(&d.chunk_lines, ci_a, chunk_line_info(merged, d.allocator))
		} else {
			// Split oversized remainder at CHUNK_TARGET on a UTF-8 boundary.
			split := CHUNK_TARGET
			for split > 0 && split < len(merged) && (merged[split] & 0xC0) == 0x80 {
				split -= 1
			}
			left := make([]u8, split, d.allocator)
			copy(left, merged[:split])
			right := make([]u8, len(merged) - split, d.allocator)
			copy(right, merged[split:])
			delete(merged, d.allocator)
			dyn_insert(&d.chunks, ci_a, left)
			dyn_insert(&d.chunk_lines, ci_a, chunk_line_info(left, d.allocator))
			dyn_insert(&d.chunks, ci_a + 1, right)
			dyn_insert(&d.chunk_lines, ci_a + 1, chunk_line_info(right, d.allocator))
		}
	} else {
		delete(merged, d.allocator)
	}
	d.total_len -= (b - a)
	bit_rebuild(d)
}

document_insert_raw :: proc(d: ^Document, at: int, with: string) {
	if len(with) == 0 { return }
	bytes := transmute([]u8)with
	if len(d.chunks) == 0 || at >= d.total_len {
		// coalesce small EOF inserts into the trailing chunk
		if len(d.chunks) > 0 {
			last_idx := len(d.chunks) - 1
			last := d.chunks[last_idx]
			if len(last) + len(bytes) <= CHUNK_TARGET {
				grown := make([]u8, len(last) + len(bytes), d.allocator)
				copy(grown, last)
				copy(grown[len(last):], bytes)
				delete(last, d.allocator)
				d.chunks[last_idx] = grown
				chunk_lines_replace(d, last_idx, grown)
				d.total_len += len(bytes)
				bit_rebuild(d)
				return
			}
		}
		chunk_append(d, bytes)
		return
	}
	idx := chunk_index_at(d, at)
	local := at - chunk_offset(d, idx)
	orig_len := len(d.chunks[idx])
	chunk_split_at(d, idx, local)
	insert_at := local == 0 ? idx : idx + 1
	_ = orig_len
	// build new chunks for `with`
	start := 0
	ci := insert_at
	inserted := 0
	for start < len(bytes) {
		end := min(start + CHUNK_TARGET, len(bytes))
		for end > start && end < len(bytes) && (bytes[end] & 0xC0) == 0x80 {
			end -= 1
		}
		chunk := make([]u8, end - start, d.allocator)
		copy(chunk, bytes[start:end])
		dyn_insert(&d.chunks, ci, chunk)
		dyn_insert(&d.chunk_lines, ci, chunk_line_info(chunk, d.allocator))
		d.total_len += end - start
		ci += 1
		inserted += 1
		start = end
	}
	// merge neighbors if small (adjust right index if left merge shrank chunks)
	right_idx := insert_at + inserted - 1
	if insert_at > 0 && chunk_merge_from(d, insert_at - 1) {
		right_idx -= 1
	}
	if right_idx >= 0 && right_idx < len(d.chunks) {
		chunk_merge_from(d, right_idx)
	}
	bit_rebuild(d)
}

// document_apply replaces [a,b) with text and records undo (the
// Document-level edit entry point).
document_apply :: proc(d: ^Document, a, b: int, text: string, kind: Edit_Kind, now: u64) {
	before := d.sel
	end := a + len(text)
	edit := replace_core(d, a, b, text)
	d.sel = Selection{anchor = end, head = end}
	history_record(d, edit, before, d.sel, kind, now)
}

// --- selection ops (move_* never edit text) ---

selection_range :: proc(s: Selection) -> (int, int) {
	if s.anchor <= s.head { return s.anchor, s.head }
	return s.head, s.anchor
}

selection_is_empty :: proc(s: Selection) -> bool { return s.anchor == s.head }

document_set_selection :: proc(d: ^Document, anchor, head: int) {
	d.sel = Selection{anchor = document_snap(d, anchor), head = document_snap(d, head)}
	history_break_group(d)
}

document_select_all :: proc(d: ^Document) {
	document_set_selection(d, 0, d.total_len)
}

move_head :: proc(d: ^Document, to: int, select: bool) {
	head := document_snap(d, to)
	anchor := select ? d.sel.anchor : head
	d.sel = Selection{anchor = anchor, head = head}
	history_break_group(d)
}

document_move_left :: proc(d: ^Document, select: bool) {
	if !select && !selection_is_empty(d.sel) {
		lo, _ := selection_range(d.sel)
		move_head(d, lo, false)
	} else {
		move_head(d, grapheme_prev(d, d.sel.head), select)
	}
}

document_move_right :: proc(d: ^Document, select: bool) {
	if !select && !selection_is_empty(d.sel) {
		_, hi := selection_range(d.sel)
		move_head(d, hi, false)
	} else {
		move_head(d, grapheme_next(d, d.sel.head), select)
	}
}

document_move_word_left :: proc(d: ^Document, select: bool) {
	move_head(d, document_word_left(d, d.sel.head), select)
}

document_move_word_right :: proc(d: ^Document, select: bool) {
	move_head(d, document_word_right(d, d.sel.head), select)
}

document_move_line_start :: proc(d: ^Document, select: bool) {
	move_head(d, document_line_start_of(d, d.sel.head), select)
}

document_move_line_end :: proc(d: ^Document, select: bool) {
	move_head(d, document_line_end_of(d, d.sel.head), select)
}

document_move_doc_start :: proc(d: ^Document, select: bool) {
	move_head(d, 0, select)
}

document_move_doc_end :: proc(d: ^Document, select: bool) {
	move_head(d, d.total_len, select)
}

// document_move_to moves the head to an arbitrary offset (a click, or a
// vertical step the widget resolved).
document_move_to :: proc(d: ^Document, off: int, select: bool) {
	move_head(d, off, select)
}

// --- text edits ---

// document_insert types text over the selection (CRLF -> LF; trimmed
// to max_len at a rune boundary). Returns true when text changed.
document_insert :: proc(d: ^Document, text: string, now: u64) -> bool {
	norm := normalize_newlines(text, d.allocator)
	defer delete(norm, d.allocator)
	lo, hi := selection_range(d.sel)
	keep := len(norm)
	if d.max_len > 0 {
		room := d.max_len - (d.total_len - (hi - lo))
		if room < 0 { room = 0 }
		if room < keep {
			keep = room
			for keep > 0 && keep < len(norm) && (norm[keep] & 0xC0) == 0x80 {
				keep -= 1
			}
		}
	}
	ins := string(norm[:keep])
	if len(ins) == 0 && lo == hi { return false }
	kind := lo == hi ? Edit_Kind.Insert : Edit_Kind.Other
	document_apply(d, lo, hi, ins, kind, now)
	return true
}

document_delete_selection :: proc(d: ^Document, now: u64) -> bool {
	if selection_is_empty(d.sel) { return false }
	lo, hi := selection_range(d.sel)
	document_apply(d, lo, hi, "", .Other, now)
	return true
}

delete_to :: proc(d: ^Document, other: int, kind: Edit_Kind, now: u64) -> bool {
	if document_delete_selection(d, now) { return true }
	at := d.sel.head
	if other == at { return false }
	lo := min(other, at)
	hi := max(other, at)
	document_apply(d, lo, hi, "", kind, now)
	return true
}

document_delete_backward :: proc(d: ^Document, now: u64) -> bool {
	return delete_to(d, grapheme_prev(d, d.sel.head), .DeleteBack, now)
}

document_delete_forward :: proc(d: ^Document, now: u64) -> bool {
	return delete_to(d, grapheme_next(d, d.sel.head), .DeleteFwd, now)
}

document_delete_word_backward :: proc(d: ^Document, now: u64) -> bool {
	return delete_to(d, document_del_word_back(d, d.sel.head), .Other, now)
}

document_delete_word_forward :: proc(d: ^Document, now: u64) -> bool {
	return delete_to(d, document_del_word_fwd(d, d.sel.head), .Other, now)
}

document_undo :: proc(d: ^Document) -> bool {
	sel, ok := history_undo(d)
	if !ok { return false }
	d.sel = sel
	return true
}

document_redo :: proc(d: ^Document) -> bool {
	sel, ok := history_redo(d)
	if !ok { return false }
	d.sel = sel
	return true
}

document_can_undo :: proc(d: ^Document) -> bool { return len(d.history.undo) > 0 }
document_can_redo :: proc(d: ^Document) -> bool { return len(d.history.redo) > 0 }

// string_word_range returns the word-boundary segment of `text`
// containing byte off: a word run, a whitespace run, or a punctuation
// run (the double-click unit on plain strings — labels, area text).
// Pure-string twin of document_word_range for callers holding a
// string rather than a Document.
string_word_range :: proc(text: string, off: int) -> (int, int) {
	if len(text) == 0 { return 0, 0 }
	o := clamp(off, 0, len(text))
	// snap down to a rune boundary
	for o > 0 && o < len(text) && (text[o] & 0xC0) == 0x80 { o -= 1 }
	probe := o
	if probe >= len(text) {
		// last rune
		probe = len(text) - 1
		for probe > 0 && (text[probe] & 0xC0) == 0x80 { probe -= 1 }
	}
	cls := string_seg_class(text, probe)
	start := probe
	for start > 0 {
		p := start - 1
		for p > 0 && (text[p] & 0xC0) == 0x80 { p -= 1 }
		if string_seg_class(text, p) != cls { break }
		start = p
	}
	_, sz := uutf8.decode_rune(transmute([]u8)text[probe:])
	if sz == 0 { sz = 1 }
	end := probe + sz
	for end < len(text) {
		if string_seg_class(text, end) != cls { break }
		_, sz2 := uutf8.decode_rune(transmute([]u8)text[end:])
		if sz2 == 0 { sz2 = 1 }
		end += sz2
	}
	return start, end
}

string_seg_class :: proc(text: string, off: int) -> Seg_Class {
	r, _ := uutf8.decode_rune(transmute([]u8)text[off:])
	if unicode.is_white_space(r) { return .Space }
	if is_word_rune(r) { return .Word }
	return .Punct
}

// --- history ---

Edit_Kind :: enum u8 { Insert, DeleteBack, DeleteFwd, Other }

COALESCE_MS :: u64(1000)

Transaction :: struct {
	edits:  [dynamic]Edit,
	before: Selection,
	after:  Selection,
	at_ms:  u64,
	kind:   Edit_Kind,
}

History :: struct {
	undo: [dynamic]Transaction,
	redo: [dynamic]Transaction,
}

history_clear :: proc(d: ^Document) {
	for &t in d.history.undo { transaction_free(&t, d.allocator) }
	for &t in d.history.redo { transaction_free(&t, d.allocator) }
	clear(&d.history.undo)
	clear(&d.history.redo)
}

history_destroy :: proc(d: ^Document) {
	history_clear(d)
	delete(d.history.undo)
	delete(d.history.redo)
}

transaction_free :: proc(t: ^Transaction, allocator: mem.Allocator) {
	for e in t.edits {
		if e.deleted != "" { delete(e.deleted, allocator) }
		if e.inserted != "" { delete(e.inserted, allocator) }
	}
	delete(t.edits)
}

history_break_group :: proc(d: ^Document) {
	if len(d.history.undo) == 0 { return }
	d.history.undo[len(d.history.undo)-1].kind = .Other
}

history_record :: proc(d: ^Document, edit: Edit, before, after: Selection, kind: Edit_Kind, now: u64) {
	// a new edit forgets the redo stack
	for &t in d.history.redo { transaction_free(&t, d.allocator) }
	clear(&d.history.redo)
	if len(d.history.undo) > 0 {
		last := &d.history.undo[len(d.history.undo)-1]
		if kind != .Other && last.kind == kind && last.after == before &&
		   now >= last.at_ms && now - last.at_ms <= COALESCE_MS &&
		   edit_continues(last, edit, kind) {
			append(&last.edits, edit)
			last.after = after
			last.at_ms = now
			return
		}
	}
	edits := make([dynamic]Edit, 0, 1, d.allocator)
	append(&edits, edit)
	append(&d.history.undo, Transaction{edits = edits, before = before, after = after, at_ms = now, kind = kind})
}

edit_continues :: proc(last: ^Transaction, edit: Edit, kind: Edit_Kind) -> bool {
	if len(last.edits) == 0 { return false }
	le := last.edits[len(last.edits)-1]
	switch kind {
	case .Insert:
		return len(edit.deleted) == 0 &&
			edit.at == le.at + len(le.inserted) &&
			!strings.contains(edit.inserted, "\n") &&
			!strings.contains(le.inserted, "\n")
	case .DeleteBack:
		return len(edit.inserted) == 0 && edit.at + len(edit.deleted) == le.at
	case .DeleteFwd:
		return len(edit.inserted) == 0 && edit.at == le.at
	case .Other:
		return false
	}
	return false
}

// edit_free releases an Edit's owned strings (the edit is not recorded
// in history — undo/redo application and direct replace callers).
edit_free :: proc(e: Edit, allocator := context.allocator) {
	if e.deleted != "" { delete(e.deleted, allocator) }
	if e.inserted != "" { delete(e.inserted, allocator) }
}

history_undo :: proc(d: ^Document) -> (Selection, bool) {
	if len(d.history.undo) == 0 { return {}, false }
	t := pop(&d.history.undo)
	for i := len(t.edits) - 1; i >= 0; i -= 1 {
		e := t.edits[i]
		edit_free(replace_core(d, e.at, e.at + len(e.inserted), e.deleted), d.allocator)
	}
	before := t.before
	append(&d.history.redo, t)
	return before, true
}

history_redo :: proc(d: ^Document) -> (Selection, bool) {
	if len(d.history.redo) == 0 { return {}, false }
	t := pop(&d.history.redo)
	for e in t.edits {
		edit_free(replace_core(d, e.at, e.at + len(e.deleted), e.inserted), d.allocator)
	}
	after := t.after
	append(&d.history.undo, t)
	// break coalescing so a new edit after redo does not merge into it
	history_break_group(d)
	return after, true
}

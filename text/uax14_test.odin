package text

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@(private = "file")
collect_breaks :: proc(s: string, allocator := context.allocator) -> []int {
	out := make([dynamic]int, 0, 8, allocator)
	it := line_break_iter_init(s)
	for off, _, ok := line_break_next(&it); ok; off, _, ok = line_break_next(&it) {
		append(&out, off)
	}
	return out[:]
}

@(test)
test_uax14_curated_latin_and_cjk :: proc(t: ^testing.T) {
	// Latin spaces and hyphens
	{
		s := "hello world"
		br := collect_breaks(s)
		defer delete(br)
		testing.expect(t, len(br) == 2 && br[0] == 6 && br[1] == 11, "Latin word break after space")
	}
	{
		s := "foo-bar"
		br := collect_breaks(s)
		defer delete(br)
		testing.expect(t, len(br) == 2 && br[0] == 4 && br[1] == 7, "break allowed after hyphen")
	}
	// Non-breaking space prohibits break
	{
		s := "a\u00A0b"
		br := collect_breaks(s)
		defer delete(br)
		testing.expect(t, len(br) == 1 && br[0] == len(s), "NBSP prevents break")
	}
	// CJK ideographs break between characters, but kinsoku prohibits before 。 and after 「
	{
		s := "「日本語」です。"
		br := collect_breaks(s)
		defer delete(br)
		// Expected breakable segments:
		// "「日" | "本" | "語」" | "で" | "す。"
		expected := [?]string{"「日", "本", "語」", "で", "す。"}
		testing.expect(t, len(br) == len(expected), "CJK kinsoku segment count")
		prev := 0
		for i in 0..<min(len(br), len(expected)) {
			seg := s[prev:br[i]]
			testing.expect(t, seg == expected[i], "CJK kinsoku segment match")
			prev = br[i]
		}
	}
	// Mixed Latin + CJK breaks between Latin and CJK
	{
		s := "Hello世界"
		br := collect_breaks(s)
		defer delete(br)
		expected := [?]string{"Hello", "世", "界"}
		testing.expect(t, len(br) == len(expected), "mixed Latin+CJK breaks")
		prev := 0
		for i in 0..<min(len(br), len(expected)) {
			testing.expect(t, s[prev:br[i]] == expected[i], "mixed Latin+CJK segment")
			prev = br[i]
		}
	}
	// Numbers with separators stay together
	{
		s := "$1,000.50"
		br := collect_breaks(s)
		defer delete(br)
		testing.expect(t, len(br) == 1 && br[0] == len(s), "currency + number stays intact")
	}
	// Mandatory breaks: \r\n stays paired, \n splits
	{
		s := "a\r\nb\nc"
		it := line_break_iter_init(s)
		o1, k1, ok1 := line_break_next(&it)
		o2, k2, ok2 := line_break_next(&it)
		o3, k3, ok3 := line_break_next(&it)
		_, _, ok4 := line_break_next(&it)
		testing.expect(t, ok1 && o1 == 3 && k1 == .Mandatory, "CRLF mandatory break at 3")
		testing.expect(t, ok2 && o2 == 5 && k2 == .Mandatory, "LF mandatory break at 5")
		testing.expect(t, ok3 && o3 == 6 && k3 == .Mandatory, "EOT mandatory break at 6")
		testing.expect(t, !ok4, "iterator exhausted")
	}
}

// Full official Unicode 18.0.0 UAX #14 conformance sweep (19,376 cases) when the
// system UCD LineBreakTest.txt is installed on the host.
@(test)
test_uax14_unicode_conformance :: proc(t: ^testing.T) {
	data, err := os.read_entire_file("/usr/share/unicode/ucd/auxiliary/LineBreakTest.txt", context.allocator)
	if err != nil {
		// System UCD not installed on this host; curated tests above still ran.
		return
	}
	defer delete(data)

	content := string(data)
	cases := 0
	failures := 0
	buf := make([dynamic]u8, 0, 64)
	defer delete(buf)
	expected := make([dynamic]int, 0, 16)
	defer delete(expected)
	got := make([dynamic]int, 0, 16)
	defer delete(got)

	line_no := 0
	for line in strings.split_lines_iterator(&content) {
		line_no += 1
		trimmed := line
		if hash := strings.index_byte(trimmed, '#'); hash >= 0 {
			trimmed = trimmed[:hash]
		}
		trimmed = strings.trim_space(trimmed)
		if len(trimmed) == 0 { continue }

		clear(&buf)
		clear(&expected)
		clear(&got)

		// Format: [×|÷] HEX [×|÷] HEX ... ÷
		// Skip surrogate codepoints (0xD800..0xDFFF): invalid UTF-8 in Odin strings.
		has_surrogate := false
		parts := strings.fields(trimmed, context.temp_allocator)
		for p in parts {
			if p == "×" { continue }
			if p == "÷" {
				if len(buf) > 0 { append(&expected, len(buf)) }
				continue
			}
			cp, ok := strconv.parse_u64_of_base(p, 16)
			if !ok { continue }
			if cp >= 0xD800 && cp <= 0xDFFF {
				has_surrogate = true
				break
			}
			enc, n := utf8.encode_rune(rune(cp))
			for i in 0..<n { append(&buf, enc[i]) }
		}
		free_all(context.temp_allocator)
		if has_surrogate { continue }

		s := string(buf[:])
		it := line_break_iter_init(s)
		for off, _, ok := line_break_next(&it); ok; off, _, ok = line_break_next(&it) {
			append(&got, off)
		}

		cases += 1
		same := len(got) == len(expected)
		if same {
			for i in 0..<len(got) {
				if got[i] != expected[i] {
					same = false
					break
				}
			}
		}
		if !same {
			failures += 1
			if failures <= 10 {
				fmt.eprintf("UAX14 mismatch line %d: got=%v want=%v | %s\n", line_no, got[:], expected[:], line)
			}
		}
	}
	testing.expect(t, cases > 10000, "ran full Unicode LineBreakTest.txt suite")
	testing.expectf(t, failures == 0, "UAX #14 conformance failures: %d / %d", failures, cases)
}

@(test)
test_break_lines_word_hang_hard_and_fallback :: proc(t: ^testing.T) {
	cache, face := for_tests(context.allocator)
	defer deinit(&cache)

	// Word wrap does not split mid-word when a space opportunity precedes it,
	// and hangs the trailing break space so visual width <= max_width.
	s := "world hello"
	run := shape_run(&cache, s, face, 16, 0)
	w_world := shape_run(&cache, "world", face, 16, 0).width
	w_world_sp := shape_run(&cache, "world ", face, 16, 0).width
	// Pick max_width between "world" and "world " so "world" fits and the
	// trailing space hangs instead of pushing "world" to wrap mid-word.
	mid_w := (w_world + w_world_sp) * 0.5
	lines := break_lines(run, s, mid_w, .Word)
	defer delete(lines)
	testing.expect(t, len(lines) == 2, "word wrap splits into two lines")
	if len(lines) == 2 {
		testing.expect(t, s[lines[0].byte_start:lines[0].vis_byte_end] == "world", "line 0 visual text is 'world'")
		testing.expect(t, s[lines[0].byte_start:lines[0].byte_end] == "world ", "line 0 logical range owns trailing space")
		testing.expect(t, s[lines[1].byte_start:lines[1].vis_byte_end] == "hello", "line 1 starts cleanly at 'hello'")
		testing.expect(t, lines[0].width <= mid_w + 1e-3, "hanging space does not inflate visual width")
	}

	// Single overlong word falls back to cluster breaking without dropping bytes.
	long_word := "Internationalization"
	lw_run := shape_run(&cache, long_word, face, 16, 0)
	lw_lines := break_lines(lw_run, long_word, 48, .Word)
	defer delete(lw_lines)
	testing.expect(t, len(lw_lines) >= 3, "overlong word cluster-wraps across lines")
	prev := 0
	for ln in lw_lines {
		testing.expect(t, ln.byte_start == prev, "cluster fallback spans are contiguous")
		prev = ln.byte_end
	}
	testing.expect(t, prev == len(long_word), "cluster fallback covers entire word")

	// Mandatory newlines split in .Word, .Char, and .None (when max_lines != 1).
	ml := "one\ntwo\r\nthree"
	ml_run := shape_run(&cache, ml, face, 16, 0)
	for mode in ([3]Wrap_Mode{.Word, .Char, .None}) {
		ml_lines := break_lines(ml_run, ml, 1000, mode)
		defer delete(ml_lines)
		testing.expect(t, len(ml_lines) == 3, "hard breaks split into 3 lines")
		if len(ml_lines) == 3 {
			testing.expect(t, ml[ml_lines[0].byte_start:ml_lines[0].vis_byte_end] == "one", "hard line 0")
			testing.expect(t, ml[ml_lines[1].byte_start:ml_lines[1].vis_byte_end] == "two", "hard line 1")
			testing.expect(t, ml[ml_lines[2].byte_start:ml_lines[2].vis_byte_end] == "three", "hard line 2")
		}
	}

	// Synthetic shaped run for CJK + kinsoku (independent of installed CJK fonts):
	// "「日本語」です。" — 8 runes, 10px each; at max_width=25:
	//   "「日"(20) + "本"(10) = 30 > 25 -> break before 本!
	//   Wait: at max_width=35: "「日本"(30) + "語」"(20, kinsoku locks 語」 together!) = 50 > 35
	//   -> line 0 = "「日本", line 1 = "語」で"(30), line 2 = "す。"(20)!
	cjk := "「日本語」です。"
	cjk_glyphs := make([dynamic]Glyph, 0, 8)
	defer delete(cjk_glyphs)
	off := 0
	for off < len(cjk) {
		_, w := utf8.decode_rune_in_string(cjk[off:])
		append(&cjk_glyphs, Glyph{advance = 10, cluster = u32(off)})
		off += w
	}
	cjk_run := Shaped_Run{glyphs = cjk_glyphs[:], width = f32(len(cjk_glyphs)) * 10}
	cjk_lines := break_lines(cjk_run, cjk, 35, .Word)
	defer delete(cjk_lines)
	testing.expect(t, len(cjk_lines) == 3, "CJK kinsoku wraps into 3 lines at 35px")
	if len(cjk_lines) == 3 {
		testing.expect(t, cjk[cjk_lines[0].byte_start:cjk_lines[0].vis_byte_end] == "「日本", "CJK line 0")
		testing.expect(t, cjk[cjk_lines[1].byte_start:cjk_lines[1].vis_byte_end] == "語」で", "CJK line 1 keeps 語」 together")
		testing.expect(t, cjk[cjk_lines[2].byte_start:cjk_lines[2].vis_byte_end] == "す。", "CJK line 2 keeps す。 together")
	}
}

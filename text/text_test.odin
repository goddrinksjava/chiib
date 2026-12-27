package text

import "core:fmt"
import "core:mem"
import "core:testing"

// Embedded test faces (Liberation Sans + Cousine, OFL/Apache) — compiled
// in, never system fonts in unit tests (repo rule, plan §4).
test_font_bytes := #load("testdata_liberation_regular.ttf")
test_fallback_bytes := #load("testdata/fonts/Cousine-Regular.ttf")
test_arimo_regular_bytes := #load("testdata/fonts/Arimo-Regular.ttf")
test_arimo_bold_bytes := #load("testdata/fonts/Arimo-Bold.ttf")
test_arimo_italic_bytes := #load("testdata/fonts/Arimo-Italic.ttf")

@(test)
test_shape_and_rasterize :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	err := init(&cache, context.allocator)
	testing.expect(t, err == .None)
	defer deinit(&cache)

	font, ferr := declare_font_from_bytes(&cache, test_font_bytes)
	testing.expect(t, ferr == .None && font == Font_Id(1))

	run := shape_run(&cache, "Hello, Odin 123", font, 32, 0)
	testing.expect(t, len(run.glyphs) == 15, "expected 15 glyphs")
	testing.expect(t, run.width > 100, "expected positive advance sum")
	testing.expect(t, run.glyphs[0].face == Face_Id(1), "1-based concrete Face_Id")

	// cache hit: same key returns same run (no re-shape)
	run2 := shape_run(&cache, "Hello, Odin 123", font, 32, 0)
	testing.expect(t, len(run2.glyphs) == len(run.glyphs))
	testing.expect(t, run2.width == run.width)

	// letter-spacing changes the key (forgotten-key bug guard)
	run3 := shape_run(&cache, "Hello, Odin 123", font, 32, 2)
	testing.expect(t, run3.width > run.width + 10)

	// rasterize 'H' using concrete glyph Face_Id
	idx := run.glyphs[0].glyph_index
	entry, rerr := rasterize_glyph(&cache, run.glyphs[0].face, idx, 32, true)
	testing.expect(t, rerr == .None)
	testing.expect(t, entry.rect.w > 0 && entry.rect.h > 0)

	// metrics sane
	m := face_metrics(&cache, font, 32)
	testing.expect(t, m.ascent > 0 && m.descent > 0 && m.units_per_em > 0)
}

@(test)
test_measure_wrap :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	long := "The quick brown fox jumps over the lazy dog repeatedly"
	m := measure(&cache, long, face, 16, 120, 0)
	testing.expect(t, m.lines > 1, "expected wrapped lines")
	testing.expect(t, m.height >= f32(m.lines) * 10)

	capped := measure(&cache, long, face, 16, 120, 2)
	testing.expect(t, capped.lines == 2 && capped.trailer)
}


@(test)
test_recolor_never_reshapes :: proc(t: ^testing.T) {
	// span hash excludes color by construction (Span has no color field):
	// re-measuring the same geometry with a different tint intent must
	// hit the shaping cache. We assert the observable half: same key,
	// same run identity (same backing slice) across repeated calls.
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)
	a := shape_run(&cache, "Recolor me", face, 32, 0)
	b := shape_run(&cache, "Recolor me", face, 32, 0)
	testing.expect(t, &a.glyphs[0] == &b.glyphs[0], "cache hit: identical run storage")
	// geometry change (size) misses, as it must
	c := shape_run(&cache, "Recolor me", face, 33, 0)
	testing.expect(t, &c.glyphs[0] != &a.glyphs[0], "size change re-shapes")
}

// Pixel-content guards (slice-3 visual pass found the pen rasterizer
// shredding glyphs; dims-only assertions missed it):
//   'o' must have a transparent hole at its center
//   'H' must have ink at both stems and the crossbar, empty corners
@(test)
test_glyph_shapes_pixel_content :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	raster_of :: proc(cache: ^Cache, font: Font_Id, ch: string, size: f32) -> (Glyph_Entry, bool) {
		run := shape_run(cache, ch, font, size, 0)
		if len(run.glyphs) == 0 { return {}, false }
		e, err := rasterize_glyph(cache, run.glyphs[0].face, run.glyphs[0].glyph_index, size, true)
		return e, err == .None
	}
	alpha_at :: proc(cache: ^Cache, e: Glyph_Entry, x, y: i32) -> u8 {
		if x < 0 || y < 0 || x >= e.rect.w || y >= e.rect.h { return 0 }
		return cache.atlas_alpha[(e.rect.y+y)*cache.atlas_w + (e.rect.x+x)]
	}

	o, ok1 := raster_of(&cache, face, "o", 40)
	testing.expect(t, ok1)
	if ok1 {
		cx, cy := o.rect.w/2, o.rect.h/2
		testing.expect(t, alpha_at(&cache, o, cx, cy) < 40, "o center is hole (transparent)")
		testing.expect(t, alpha_at(&cache, o, 1, cy) > 150, "o left stem inked")
		testing.expect(t, alpha_at(&cache, o, cx, 1) > 150, "o top arc inked")
		// bearings sane: left small positive, top ~x-height at 40px (16..26)
		testing.expect(t, o.left >= 0 && o.left <= 4, "o left bearing small")
		testing.expect(t, o.top >= 16 && o.top <= 26, "o top bearing ~x-height")
	}

	h, ok2 := raster_of(&cache, face, "H", 40)
	testing.expect(t, ok2)
	if ok2 {
		testing.expect(t, alpha_at(&cache, h, 2, h.rect.h/2) > 150, "H left stem")
		testing.expect(t, alpha_at(&cache, h, h.rect.w-3, h.rect.h/2) > 150, "H right stem")
		testing.expect(t, alpha_at(&cache, h, h.rect.w/2, h.rect.h/2) > 150, "H crossbar")
		testing.expect(t, alpha_at(&cache, h, h.rect.w/2, 2) < 60, "H top-middle empty")
	}
}

// Glyph clusters are byte offsets into the source (the hb_glyph_info_t
// mirror had mask/cluster swapped until slice 5: every cluster read
// 0x80000000). Multibyte + combining cases pin the offsets.
@(test)
test_glyph_clusters_are_byte_offsets :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	run := shape_run(&cache, "select Hi", face, 16, 0)
	testing.expect(t, len(run.glyphs) == 9)
	for g, i in run.glyphs {
		testing.expect(t, int(g.cluster) == i, fmt.tprintf("cluster %d at glyph %d", g.cluster, i))
	}

	// multibyte: a(1B) Ω(2B) b -> clusters 0,1,3
	run2 := shape_run(&cache, "aΩb", face, 16, 0)
	if len(run2.glyphs) == 3 {
		testing.expect(t, run2.glyphs[0].cluster == 0)
		testing.expect(t, run2.glyphs[1].cluster == 1)
		testing.expect(t, run2.glyphs[2].cluster == 3)
	} else {
		testing.expect(t, false, "aΩb glyph count")
	}

	// combining: e + U+0301 + x shapes to 2 glyphs, clusters 0 and 3
	run3 := shape_run(&cache, "e\u0301x", face, 16, 0)
	if len(run3.glyphs) == 2 {
		testing.expect(t, run3.glyphs[0].cluster == 0)
		testing.expect(t, run3.glyphs[1].cluster == 3)
	} else {
		testing.expect(t, false, "combining glyph count")
	}
}

// Shaping advances must match FreeType TARGET_LIGHT hinted totals at
// the same size (probe-measured ground truth for this string/face):
// rasterization is hinted, so positioning by unhinted advances drifts
// up to ~1px/glyph at large sizes.
@(test)
test_font_px_step :: proc(t: ^testing.T) {
	targets := []f32{8, 13.3, 24, 24.1, 33.7, 48, 77.7, 96, 4, 256}
	for target in targets {
		stepped, squish := font_px_step(target)
		testing.expectf(t, squish >= 0 && squish < 0.25, "squish in [0, 0.25) for %v: %v", target, squish)
		back := stepped * (1 - squish)
		testing.expectf(t, absf32(back - target) < 1e-3, "stepped*(1-squish) ~= target (%v vs %v)", back, target)
		testing.expectf(t, stepped >= target - 1e-4, "stepped >= target for %v (%v)", target, stepped)
	}
	// clamped extremes
	s1, q1 := font_px_step(1)
	testing.expect(t, s1 == 4 && q1 == 0, "below-range clamps to 4")
	s2, q2 := font_px_step(1000)
	testing.expect(t, s2 == 256 && q2 == 0, "above-range clamps to 256")
	_, qn := font_px_step(transmute(f32)u32(0x7FC00000))
	testing.expect(t, qn == qn, "NaN input stays finite")

	// bounded distinct step count across [8, 96] (4 steps per octave)
	seen := make(map[f32]bool)
	defer delete(seen)
	i: f32 = 8.0
	for i <= 96.0 {
		s, _ := font_px_step(i)
		seen[s] = true
		i += 0.25
	}
	testing.expectf(t, len(seen) <= 20, "bounded distinct steps: %d", len(seen))
}

absf32 :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

@(test)
test_fit_prefix_and_break_lines :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	s := "Hello world"
	run := shape_run(&cache, s, face, 16, 0)
	be, w := fit_prefix(&cache, s, face, 16, 10000)
	testing.expect(t, be == len(s), "full string fits")
	testing.expect(t, absf32(w - run.width) < 1e-4, "full width matches run")
	be0, w0 := fit_prefix(&cache, s, face, 16, 0)
	testing.expect(t, be0 == 0 && w0 == 0, "zero width returns empty")

	// cluster-boundary truncation: fit exactly "Hel"
	w_hel := shape_run(&cache, "Hel", face, 16, 0).width
	be2, w2 := fit_prefix(&cache, s, face, 16, w_hel + 0.001)
	testing.expect(t, be2 == 3, fmt.tprintf("truncated at cluster boundary: %d", be2))
	testing.expect(t, absf32(w2 - w_hel) < 1e-3)

	// multibyte/combining cluster boundaries
	mb := "aΩb"
	run_mb := shape_run(&cache, mb, face, 16, 0)
	testing.expect(t, len(run_mb.glyphs) == 3)
	w_ao := run_mb.glyphs[0].advance + run_mb.glyphs[1].advance
	be3, _ := fit_prefix(&cache, mb, face, 16, w_ao + 0.001)
	testing.expect(t, be3 == 3, "multibyte cluster boundary is byte 3")
	comb := "e\u0301x"
	run_c := shape_run(&cache, comb, face, 16, 0)
	testing.expect(t, len(run_c.glyphs) == 2)
	be4, _ := fit_prefix(&cache, comb, face, 16, run_c.glyphs[0].advance + 0.001)
	testing.expect(t, be4 == 3, "combining mark stays with base cluster")

	// break_lines wraps identically to measure_run (both .Word and .Char)
	long := "The quick brown fox jumps over the lazy dog repeatedly"
	rl := shape_run(&cache, long, face, 16, 0)
	for mode in ([2]Wrap_Mode{.Word, .Char}) {
		lines := break_lines(rl, long, 120, mode)
		defer delete(lines)
		testing.expect(t, len(lines) > 1, "wrapped into multiple lines")
		m := measure_run(&cache, rl, long, face, 16, 120, 0, mode)
		testing.expect(t, int(m.lines) == len(lines), "line count matches measure_run")
		maxw: f32 = 0
		prev_byte := 0
		prev_glyph := 0
		for i in 0 ..< len(lines) {
			ln := lines[i]
			testing.expect(t, ln.byte_start == prev_byte && ln.glyph_start == prev_glyph, "ranges contiguous")
			testing.expect(t, ln.vis_byte_end >= ln.byte_start && ln.vis_byte_end <= ln.byte_end)
			testing.expect(t, ln.vis_glyph_end >= ln.glyph_start && ln.vis_glyph_end <= ln.glyph_end)
			prev_byte = ln.byte_end
			prev_glyph = ln.glyph_end
			if ln.width > maxw { maxw = ln.width }
			gw: f32 = 0
			for gi in ln.glyph_start ..< ln.vis_glyph_end { gw += rl.glyphs[gi].advance }
			testing.expectf(t, absf32(gw - ln.width) < 1e-3, "line width is visual glyph advance sum")
		}
		testing.expect(t, prev_byte == len(long), "byte ranges cover the string")
		testing.expect(t, prev_glyph == len(rl.glyphs), "glyph ranges cover the run")
		testing.expect(t, absf32(maxw - m.width) < 1e-3, "widest line matches measure_run width")
	}

	single := break_lines(shape_run(&cache, "Hi", face, 16, 0), "Hi", 1000)
	defer delete(single)
	testing.expect(t, len(single) == 1 && single[0].width == shape_run(&cache, "Hi", face, 16, 0).width)
}

@(test)
test_shape_from_tab_stops :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	space := shape_run(&cache, " ", face, 16, 0).width
	run := shape_run(&cache, "\tx", face, 16, 0)
	testing.expect(t, len(run.glyphs) == 2 && run.glyphs[0].cluster == 0 && run.glyphs[1].cluster == 1)
	testing.expectf(t, absf32(run.glyphs[0].advance - 4.0 * space) < 0.05, "tab from origin: %v vs %v", run.glyphs[0].advance, 4.0 * space)
	sum: f32 = 0
	for g in run.glyphs { sum += g.advance }
	testing.expectf(t, absf32(run.width - sum) < 0.01, "width is advance sum")

	// a piece one space along the row ends its tab on the same stop
	run2 := shape_from(&cache, "\tx", face, 16, 0, space)
	testing.expectf(t, absf32(run2.glyphs[0].advance - 3.0 * space) < 0.05, "tab from origin+space: %v vs %v", run2.glyphs[0].advance, 3.0 * space)
	testing.expect(t, absf32(run2.width - (3.0 * space + run2.glyphs[1].advance)) < 0.05)
	testing.expect(t, &run2.glyphs[0] != &run.glyphs[0], "different origin shapes apart")

	two := shape_run(&cache, "\t\t", face, 16, 0)
	testing.expectf(t, absf32(two.width - 8.0 * space) < 0.1, "two tabs reach two stops")

	// a piece without a tab ignores its origin and hits the same entry
	a := shape_from(&cache, "ab", face, 16, 0, 0)
	b := shape_from(&cache, "ab", face, 16, 0, 37)
	testing.expect(t, len(a.glyphs) > 0 && &a.glyphs[0] == &b.glyphs[0], "tab-free origin shares the cache")

	testing.expect(t, tab_columns(&cache) == DEFAULT_TAB_COLUMNS)
	set_tab_columns(&cache, 8)
	eight := shape_run(&cache, "\tx", face, 16, 0)
	testing.expectf(t, absf32(eight.glyphs[0].advance - 8.0 * space) < 0.1, "tab columns reshape")
	set_tab_columns(&cache, 0)
	testing.expect(t, tab_columns(&cache) == 1, "zero columns clamps to 1")
}

@(test)
test_shape_spans_geometry :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	base := shape_run(&cache, "AB", face, 16, 0)
	plain := shape_spans(&cache, "AB", face, 16, 0, nil)
	testing.expect(t, len(plain.glyphs) == len(base.glyphs) && &plain.glyphs[0] == &base.glyphs[0], "empty spans hit the plain run")

	spans := []Span{{start = 0, end = 1, font = face, size_px = 32}}
	run := shape_spans(&cache, "AB", face, 16, 0, spans)
	testing.expect(t, len(run.glyphs) == 2, fmt.tprintf("glyphs: %d", len(run.glyphs)))
	testing.expect(t, run.glyphs[0].cluster == 0 && run.glyphs[1].cluster == 1, "clusters rebase absolute")
	testing.expect(t, run.glyphs[0].size_px == 32 && run.glyphs[1].size_px == 16, "per-glyph sizes")
	sum: f32 = 0
	for g in run.glyphs { sum += g.advance }
	testing.expectf(t, absf32(run.width - sum) < 0.01, "composite width is advance sum")
	testing.expect(t, run.width > base.width, "larger span advances more")

	again := shape_spans(&cache, "AB", face, 16, 0, spans)
	testing.expect(t, &again.glyphs[0] == &run.glyphs[0], "geometry spans hit the cache")
	moved := []Span{{start = 0, end = 1, font = face, size_px = 24}}
	shape_spans(&cache, "AB", face, 16, 0, moved)
	run24 := shape_spans(&cache, "AB", face, 16, 0, moved)
	testing.expect(t, run24.glyphs[0].size_px == 24 && &run24.glyphs[0] != &run.glyphs[0], "geometry change re-shapes")
}

@(test)
test_hinted_advance_consistency :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)
	r34 := shape_run(&cache, "counter Increment 0123", face, 34, 0)
	testing.expect(t, r34.width > 356.0 && r34.width < 358.0, "34px hinted total ~357")
	r51 := shape_run(&cache, "counter Increment 0123", face, 51, 0)
	testing.expect(t, r51.width > 533.0 && r51.width < 535.0, "51px hinted total ~534")
}

@(test)
test_multiface_fallback_and_epoch_invalidation :: proc(t: ^testing.T) {
	// Deterministic multi-face fallback using two compiled-in faces
	// (no system fonts): Liberation Sans lacks U+A646 (Ꙇ); Cousine has it.
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)

	primary_face, perr := load_face_copy(&cache, test_font_bytes)
	testing.expect(t, perr == .None && primary_face == Face_Id(1))
	role := declare_font_from_face(&cache, primary_face)
	testing.expect(t, role == Font_Id(1))

	// 1. Before fallback face is loaded: U+A646 falls back to tofu (gid 0)
	// and records in miss_ring; control chars (\n) do not mark tofu or miss.
	s := "Hi \uA646!" // H(0) i(1) ' '(2) Ꙇ(3..6) !(6)
	run_tofu := shape_run(&cache, s, role, 16, 0)
	testing.expect(t, len(run_tofu.glyphs) == 5, "5 glyphs expected")
	if len(run_tofu.glyphs) == 5 {
		testing.expect(t, run_tofu.glyphs[0].glyph_index != 0 && run_tofu.glyphs[0].face == primary_face)
		testing.expect(t, run_tofu.glyphs[3].glyph_index == 0 && run_tofu.glyphs[3].cluster == 3, "uncovered U+A646 is tofu at byte 3")
		testing.expect(t, run_tofu.glyphs[4].glyph_index != 0 && run_tofu.glyphs[4].cluster == 6, "'!' stays on primary at byte 6")
	}
	testing.expect(t, miss_ring_has(&cache, '\uA646'), "uncovered codepoint recorded in miss_ring")

	// Control char '\n' must not enter miss_ring
	_ = shape_run(&cache, "a\nb", role, 16, 0)
	testing.expect(t, !miss_ring_has(&cache, '\n'), "newline skipped from miss_ring")

	// 2. Load second concrete face into pool -> face_epoch bumps, miss_ring
	// clears, and re-shaping the same cached string resolves U+A646 from
	// the newly loaded fallback face!
	fb_face, ferr := load_face_copy(&cache, test_fallback_bytes)
	testing.expect(t, ferr == .None && fb_face == Face_Id(2))
	testing.expect(t, !miss_ring_has(&cache, '\uA646'), "face load clears miss_ring")

	run_fb := shape_run(&cache, s, role, 16, 0)
	testing.expect(t, len(run_fb.glyphs) == 5)
	if len(run_fb.glyphs) == 5 {
		testing.expect(t, run_fb.glyphs[0].face == primary_face && run_fb.glyphs[0].glyph_index != 0)
		testing.expect(t, run_fb.glyphs[3].face == fb_face && run_fb.glyphs[3].glyph_index != 0, "U+A646 resolved from fallback face")
		testing.expect(t, run_fb.glyphs[3].cluster == 3, "fallback glyph keeps absolute byte cluster")
		testing.expect(t, run_fb.glyphs[4].face == primary_face && run_fb.glyphs[4].cluster == 6, "trailing primary glyph keeps cluster")
		// Rasterizing both primary and fallback glyphs succeeds
		e0, r0 := rasterize_glyph(&cache, run_fb.glyphs[0].face, run_fb.glyphs[0].glyph_index, 16, true)
		e3, r3 := rasterize_glyph(&cache, run_fb.glyphs[3].face, run_fb.glyphs[3].glyph_index, 16, true)
		testing.expect(t, r0 == .None && e0.rect.w > 0)
		testing.expect(t, r3 == .None && e3.rect.w > 0, "fallback glyph rasterizes")
		sum: f32 = 0
		for g in run_fb.glyphs { sum += g.advance }
		testing.expect(t, absf32(run_fb.width - sum) < 0.01, "run width matches advance sum")
	}
}

@(test)
test_fontconfig_role_and_cjk_fallback :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		cache: Cache
		testing.expect(t, init(&cache, context.allocator) == .None)
		defer deinit(&cache)
		if fc_ensure_config(&cache) == nil { return }

		body, berr := declare_font(&cache, Font_Spec{families = {"sans-serif"}, weight = 400})
		mono, merr := declare_font(&cache, Font_Spec{families = {"monospace"}, weight = 400})
		testing.expect(t, berr == .None && body != FONT_NONE, "sans-serif resolves")
		testing.expect(t, merr == .None && mono != FONT_NONE, "monospace resolves")

		// Unknown named family does not silently match a random font
		_, uerr := declare_font(&cache, Font_Spec{families = {"Chiib No Such Family 9981"}, weight = 400})
		testing.expect(t, uerr == .No_Face, "uninstalled named family returns .No_Face")

		// CJK fallback: if system has any font covering U+65E5 (日), shaping
		// mixed Japanese + Latin must produce non-zero glyphs for 日.
		if p, _, ok := fc_find_codepoint(&cache, "sans-serif", 400, .Upright, '日'); ok {
			delete(p, cache.arena)
			run := shape_run(&cache, "日本語 Hi", body, 16, 0)
			testing.expect(t, len(run.glyphs) >= 6, "mixed CJK + Latin shaped")
			if len(run.glyphs) > 0 {
				testing.expect(t, run.glyphs[0].glyph_index != 0, "CJK glyph resolved via Fontconfig fallback")
			}
		}
		// Sanity: system sans-serif (often upem=1000 like Noto Sans) must not
		// blow up advances or line height (regression: 32*64=2048 / 1000 = 2.048x).
		m_sys := face_metrics(&cache, body, 16)
		line_h := m_sys.ascent + m_sys.descent + m_sys.line_gap
		testing.expectf(t, line_h >= 12 && line_h <= 28, "system sans-serif 16px line_h sane: %v", line_h)
		r_sys := shape_run(&cache, "Hello", body, 16, 0)
		testing.expectf(t, r_sys.width >= 20 && r_sys.width <= 55, "system sans-serif 16px 'Hello' width sane: %v", r_sys.width)
	}
}

@(test)
test_non_2048_upem_advances_and_metrics :: proc(t: ^testing.T) {
	// Regression: hb_ft_font_create initializes hb_font scale to 32*64 = 2048.
	// On any font with units_per_EM != 2048 (e.g. Noto Sans upem=1000, CJK/OTF
	// upem=1000), dividing HB output by upem made advances and metrics 2.048x
	// too large. Patch a copy of the compiled-in face's head.unitsPerEm to 1000
	// and verify metrics + advances stay proportional to FT's own unhinted values.
	patched := make([]u8, len(test_font_bytes))
	defer delete(patched)
	copy(patched, test_font_bytes)
	num_tables := int(patched[4]) << 8 | int(patched[5])
	found_head := false
	for i in 0..<num_tables {
		off := 12 + i * 16
		if string(patched[off:off+4]) == "head" {
			table_off := int(patched[off+8]) << 24 | int(patched[off+9]) << 16 | int(patched[off+10]) << 8 | int(patched[off+11])
			// head.unitsPerEm is big-endian u16 at offset +18
			patched[table_off+18] = u8(1000 >> 8)
			patched[table_off+19] = u8(1000 & 0xFF)
			found_head = true
			break
		}
	}
	testing.expect(t, found_head, "located head table")

	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	font, err := declare_font_from_bytes(&cache, patched)
	testing.expect(t, err == .None)

	// With head.unitsPerEm halved (~2048 -> 1000), every glyph's design-unit
	// outline is ~2.048x larger in em-space, so at 16px FT gives ~2.048x the
	// 2048-upem advance. The bug squared that (4.19x instead of 2.048x)!
	// Check that shape_run agrees with FT's own hinted advance within 1px.
	run := shape_run(&cache, "MMMM", font, 16, 0)
	testing.expect(t, len(run.glyphs) == 4)
	entry := hb_face_entry(&cache, run.glyphs[0].face)
	adj := adj_face_for(&cache, entry, run.glyphs[0].face, 16)
	testing.expect(t, adj != nil)
	if adj != nil && len(run.glyphs) == 4 {
		rec := cast(^FT_FaceRec)(rawptr(adj))
		slot := cast(^FT_GlyphSlotRec)(rawptr(rec.glyph))
		testing.expect(t, FT_Load_Glyph(adj, run.glyphs[0].glyph_index, FT_LOAD_TARGET_LIGHT) == 0)
		ft_adv := f32(slot.advance.x) / 64.0
		testing.expectf(t, absf32(run.glyphs[0].advance - ft_adv) < 1.0,
			"non-2048 upem shaped advance (%v) must match FT advance (%v)", run.glyphs[0].advance, ft_adv)
	}
}

@(test)
test_atlas_grow_4096_and_reset :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)

	// Wide glyph (> 1024) must grow atlas to 2048 instead of failing immediately.
	r_wide, err_wide := atlas_alloc(&cache, 1500, 64, false)
	testing.expect(t, err_wide == .None && r_wide.w == 1500, "wide glyph grows atlas to 2048")
	testing.expect(t, cache.atlas_w == 2048, "atlas grew to 2048")

	// Fill past 2048x2048 -> must grow to 4096x4096.
	for _ in 0..<8 {
		_, e := atlas_alloc(&cache, 1000, 1000, false)
		testing.expect(t, e == .None, "filling past 2048 grows to 4096")
	}
	testing.expect(t, cache.atlas_w == 4096 && cache.atlas_h == 4096, "atlas grew to 4096")

	// Fill past 4096x4096 -> must clear-and-reset the alpha plane instead of permanent .Atlas_Full.
	gen_before := cache.atlas_gen
	for _ in 0..<20 {
		_, e := atlas_alloc(&cache, 1000, 1000, false)
		testing.expect(t, e == .None, "atlas resets cleanly instead of permanent .Atlas_Full")
	}
	testing.expect(t, cache.atlas_gen > gen_before, "atlas_gen bumped on reset")
}

@(test)
test_atlas_separate_alpha_color_cursors :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)

	ra, ea := atlas_alloc(&cache, 64, 64, false)
	rc, ec := atlas_alloc(&cache, 64, 64, true)
	testing.expect(t, ea == .None && ec == .None)
	testing.expect(t, ra.x == 0 && ra.y == 0, "first alpha glyph at (0,0)")
	testing.expect(t, rc.x == 0 && rc.y == 0, "first color glyph at (0,0) on its own cursor")
}

@(test)
test_size_px_quarter_quantization :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	font, err := declare_font_from_bytes(&cache, test_font_bytes)
	testing.expect(t, err == .None)

	r1 := shape_run(&cache, "Quantize", font, 14.01, 0)
	r2 := shape_run(&cache, "Quantize", font, 14.02, 0)
	testing.expect(t, len(cache.shaped) == 1, "14.01 and 14.02 share quantized shaping entry")
	testing.expect(t, &r1.glyphs[0] == &r2.glyphs[0], "same cached slice")

	if len(r1.glyphs) > 0 {
		g := r1.glyphs[0]
		_, e1 := rasterize_glyph(&cache, g.face, g.glyph_index, 14.01, true)
		_, e2 := rasterize_glyph(&cache, g.face, g.glyph_index, 14.02, true)
		testing.expect(t, e1 == .None && e2 == .None)
		testing.expect(t, len(cache.glyphs) == 1, "14.01 and 14.02 share quantized glyph entry")
	}
}

@(test)
test_declare_font_idempotent :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, ferr := load_face_copy(&cache, test_font_bytes)
	testing.expect(t, ferr == .None)

	spec := Font_Spec{families = {"MissingFamily"}, weight = 400, slant = .Upright}
	f1, e1 := declare_font(&cache, spec, face)
	f2, e2 := declare_font(&cache, spec, face)
	testing.expect(t, e1 == .None && e2 == .None)
	testing.expect(t, f1 == f2, "repeated declare_font returns identical Font_Id")
	testing.expect(t, len(cache.specs) == 1, "no duplicate Font_Role appended")
}

@(test)
test_wrap_none_hard_breaks_and_truncation :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	font, err := declare_font_from_bytes(&cache, test_font_bytes)
	testing.expect(t, err == .None)

	// wrap=.None with max_lines=0 preserves hard '\n' breaks
	run := shape_run(&cache, "ab\ncd", font, 16, 0)
	lines0 := break_lines(run, "ab\ncd", 200, .None, 0, context.allocator)
	defer delete(lines0)
	testing.expect(t, len(lines0) == 2, "wrap=.None max_lines=0 splits on hard newline")
	testing.expect(t, !lines0[0].truncated && !lines0[1].truncated)

	// wrap=.None with max_lines=1 stops at '\n' and marks truncated
	lines1 := break_lines(run, "ab\ncd", 200, .None, 1, context.allocator)
	defer delete(lines1)
	testing.expect(t, len(lines1) == 1 && lines1[0].vis_byte_end == 2 && lines1[0].truncated,
		"wrap=.None max_lines=1 stops at newline and marks truncated")

	// wrap=.None with max_lines=2 marks overflowing last line truncated
	run2 := shape_run(&cache, "a\nvery long overflowing line", font, 16, 0)
	lines2 := break_lines(run2, "a\nvery long overflowing line", 40, .None, 2, context.allocator)
	defer delete(lines2)
	testing.expect(t, len(lines2) == 2 && lines2[1].truncated,
		"wrap=.None max_lines=2 marks overflowing last line truncated")
}

@(test)
test_face_index_plumbing_and_disable_system_fonts :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)

	// System resolver is completely bypassed when disabled.
	_, _, ok_family := sys_font_match_role(&cache, "sans-serif", 400, .Upright)
	testing.expect(t, !ok_family, "disabled system fonts bypass role resolution")
	_, _, ok_cp := sys_font_fallback_codepoint(&cache, '日', "sans-serif", 400, .Upright)
	testing.expect(t, !ok_cp, "disabled system fonts bypass codepoint fallback")
	_, derr := declare_font(&cache, Font_Spec{families = {"sans-serif"}, weight = 400})
	testing.expect(t, derr == .No_Face, "declare_font without fallback returns No_Face when system fonts disabled")

	// face_index reaches FT_New_Memory_Face: collection index 0 loads, an
	// out-of-range face index is a typed bad-font-data failure.
	face0, e0 := load_face_copy(&cache, test_font_bytes, 0)
	testing.expect(t, e0 == .None && face0 != FACE_NONE, "face index 0 loads")
	if e0 == .None {
		entry := &cache.faces[int(face0) - 1]
		testing.expect(t, entry.face_index == 0, "Face_Entry records face_index")
	}
	_, e_bad := load_face_copy(&cache, test_font_bytes, 7)
	testing.expect(t, e_bad != .None, "out-of-range face_index rejected")
}

@(test)
test_trim_caches_resets_atlases_and_cold_shaped :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	font, ferr := declare_font_from_bytes(&cache, test_font_bytes)
	testing.expect(t, ferr == .None && font == Font_Id(1))

	// Shape at frame 0 (becomes cold once frame_no advances), rasterize a glyph.
	cold := "Cold trim"
	run := shape_run(&cache, cold, font, 24, 0)
	entry, rerr := rasterize_glyph(&cache, run.glyphs[0].face, run.glyphs[0].glyph_index, 24, true)
	testing.expect(t, rerr == .None && entry.rect.w > 0 && entry.rect.h > 0, "cold glyph rasterized")
	testing.expect(t, cache.atlas_cursor_x > 0 && len(cache.glyphs) > 0, "atlas populated")
	alpha_gen := cache.alpha_reset_gen
	color_gen := cache.color_reset_gen
	faces_before := len(cache.faces)
	specs_before := len(cache.specs)

	cache.frame_no = 10
	hot := "Hot trim"
	hot_run := shape_run(&cache, hot, font, 24, 0)
	testing.expect(t, len(hot_run.glyphs) > 0, "hot run shaped")

	trim_caches(&cache)
	testing.expect(t, cache.atlas_cursor_x == 0 && cache.atlas_cursor_y == 0, "alpha atlas cursor reset")
	testing.expect(t, cache.alpha_reset_gen == alpha_gen + 1 && cache.color_reset_gen == color_gen + 1, "both planes reset")
	testing.expect(t, len(cache.faces) == faces_before && len(cache.specs) == specs_before, "faces and font IDs preserved")
	testing.expect(t, len(cache.glyphs) == 0, "atlas glyph entries purged")
	// Hot run stays valid; cold run is reshaped on demand.
	hot_again := shape_run(&cache, hot, font, 24, 0)
	testing.expect(t, &hot_again.glyphs[0] == &hot_run.glyphs[0], "hot shaped entry retained")
	reshaped := shape_run(&cache, cold, font, 24, 0)
	testing.expect(t, len(reshaped.glyphs) > 0 && reshaped.width > 0, "cold run re-shapes after trim")
	entry2, rerr2 := rasterize_glyph(&cache, reshaped.glyphs[0].face, reshaped.glyphs[0].glyph_index, 24, true)
	testing.expect(t, rerr2 == .None && entry2.rect.w > 0, "glyph re-rasterizes after trim")
	trim_caches(nil)
}

@(test)
test_freetype_pixel_mode_constants :: proc(t: ^testing.T) {
	// FreeType ftimage.h: NONE=0, MONO=1, GRAY=2, GRAY2=3, GRAY4=4,
	// LCD=5, LCD_V=6, BGRA=7. Color emoji strikes arrive as BGRA; treating
	// mode 6 as BGRA rejects every color glyph and leaves blank advances.
	testing.expect(t, FT_PIXEL_MODE_MONO == 1, "MONO matches FreeType")
	testing.expect(t, FT_PIXEL_MODE_GRAY == 2, "GRAY matches FreeType")
	testing.expect(t, FT_PIXEL_MODE_BGRA == 7, "BGRA matches FreeType 2.13.3")
}

@(test)
test_color_face_codepoint_probe_guard :: proc(t: ^testing.T) {
	// Classification: visible glyphs probed; whitespace/control/format marks
	// may legitimately have empty coverage and are exempt.
	testing.expect(t, codepoint_needs_raster_probe('A'), "letter needs probe")
	testing.expect(t, codepoint_needs_raster_probe('\U0001F680'), "emoji needs probe")
	testing.expect(t, !codepoint_needs_raster_probe(' '), "space exempt")
	testing.expect(t, !codepoint_needs_raster_probe('\n'), "control exempt")
	testing.expect(t, !codepoint_needs_raster_probe('\uFE0F'), "variation selector exempt")

	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face_id, ferr := load_face_copy(&cache, test_font_bytes)
	testing.expect(t, ferr == .None)
	font := declare_font_from_face(&cache, face_id)
	run := shape_run(&cache, "A", font, 24, 0)
	testing.expect(t, len(run.glyphs) > 0)
	entry := hb_face_entry(&cache, face_id)
	if len(run.glyphs) > 0 {
		testing.expect(t, face_glyph_rasterizable(entry.ft_face, run.glyphs[0].glyph_index), "outline glyph probes rasterizable")
	}
	space_run := shape_run(&cache, " ", font, 24, 0)
	if testing.expect(t, len(space_run.glyphs) > 0, "space shaped") {
		testing.expect(t, !face_glyph_rasterizable(entry.ft_face, space_run.glyphs[0].glyph_index),
			"0x0 space coverage reports not rasterizable")
	}
}

@(test)
test_shape_params_hinting_spacing_and_tabs :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	// hinted vs unhinted are separate cache entries; defaults stay hinted.
	s := "counter Increment 0123"
	hinted := shape_run_params(&cache, s, face, 34, shape_params(0, true))
	unhinted := shape_run_params(&cache, s, face, 34, shape_params(0, false))
	def := shape_run(&cache, s, face, 34, 0)
	testing.expect(t, &def.glyphs[0] == &hinted.glyphs[0], "default run is hinted")
	testing.expect(t, &unhinted.glyphs[0] != &hinted.glyphs[0], "unhinted run has its own cache entry")
	testing.expect(t, absf32(hinted.width - unhinted.width) > 0.5, "hinted advances differ from unhinted")

	// letter spacing affects advances, width, and spans.
	base := shape_run_params(&cache, "AB", face, 16, shape_params())
	spaced := shape_run_params(&cache, "AB", face, 16, shape_params(2, true))
	testing.expect(t, len(base.glyphs) == 2 && len(spaced.glyphs) == 2)
	testing.expectf(t, absf32(spaced.width - (base.width + 4)) < 0.05, "letter spacing adds 2px per glyph: %v vs %v", spaced.width, base.width)
	testing.expectf(t, absf32((spaced.glyphs[0].advance - base.glyphs[0].advance) - 2) < 0.01, "glyph advance includes spacing")
	spans := []Span{{start = 0, end = 1, font = face, size_px = 24}}
	sp0 := shape_spans_slot_params(&cache, "AB", face, 16, shape_params(0, true), spans)
	sp2 := shape_spans_slot_params(&cache, "AB", face, 16, shape_params(2, true), spans)
	r0, _ := shaped_run_at(&cache, sp0)
	r2, _ := shaped_run_at(&cache, sp2)
	testing.expect(t, sp0 != sp2 && absf32(r2.width - (r0.width + 4)) < 0.05, "spans carry letter spacing and separate cache entries")

	// tabs: show_tabs reshapes tab-bearing runs to the face's arrow glyph
	// while preserving advances/clusters/width; tab-free runs share entries.
	space := shape_run_params(&cache, " ", face, 16, shape_params()).width
	tab_plain := shape_run_params(&cache, "\tx", face, 16, shape_params(0, true, 0, 0, false))
	tab_shown := shape_run_params(&cache, "\tx", face, 16, shape_params(0, true, 0, 0, true))
	testing.expect(t, len(tab_plain.glyphs) == 2 && len(tab_shown.glyphs) == 2)
	testing.expect(t, &tab_plain.glyphs[0] != &tab_shown.glyphs[0], "show_tabs reshapes tab-bearing run")
	testing.expect(t, tab_shown.glyphs[0].cluster == 0 && tab_shown.glyphs[1].cluster == 1, "tab clusters preserved")
	testing.expectf(t, absf32(tab_shown.glyphs[0].advance - 4 * space) < 0.05, "tab advance preserved")
	testing.expectf(t, absf32(tab_shown.width - tab_plain.width) < 0.001, "tab run width preserved")
	arrow := cache.impl.face_glyph_index(&cache, tab_plain.glyphs[0].face, 0x2192)
	if arrow != 0 {
		testing.expect(t, tab_shown.glyphs[0].glyph_index == arrow, "show_tabs swaps in the U+2192 glyph")
		testing.expect(t, tab_plain.glyphs[0].glyph_index != arrow, "plain tab keeps the space glyph")
	} else {
		testing.expect(t, tab_shown.glyphs[0].glyph_index == tab_plain.glyphs[0].glyph_index, "no arrow glyph falls back to space")
	}
	tab_free_a := shape_run_params(&cache, "ab", face, 16, shape_params(0, true, 0, 0, false))
	tab_free_b := shape_run_params(&cache, "ab", face, 16, shape_params(0, true, 37, 8, true))
	testing.expect(t, &tab_free_a.glyphs[0] == &tab_free_b.glyphs[0], "tab-free runs ignore origin/tab settings")

	// per-call tab column override changes the stop without mutating cache.
	eight := shape_run_params(&cache, "\tx", face, 16, shape_params(0, true, 0, 8, false))
	testing.expectf(t, absf32(eight.glyphs[0].advance - 8 * space) < 0.1, "per-call tab columns override stop: %v", eight.glyphs[0].advance)
	testing.expect(t, &eight.glyphs[0] != &tab_plain.glyphs[0], "tab column override has its own cache entry")
	testing.expect(t, tab_columns(&cache) == DEFAULT_TAB_COLUMNS, "per-call override leaves cache default")
}

@(test)
test_measure_run_explicit_line_height :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)

	long := "The quick brown fox jumps over the lazy dog repeatedly"
	run := shape_run(&cache, long, face, 16, 0)
	m_def := measure_run(&cache, run, long, face, 16, 120, 0, .Word)
	mt := face_metrics(&cache, face, 16)
	def_line_h := mt.ascent + mt.descent + mt.line_gap
	testing.expect(t, m_def.lines > 1, "wrapped into several lines")
	testing.expectf(t, absf32(m_def.height - f32(m_def.lines) * def_line_h) < 0.01, "default height uses face metrics")

	m_lh := measure_run(&cache, run, long, face, 16, 120, 0, .Word, 31.5)
	testing.expect(t, m_lh.lines == m_def.lines, "line height does not change line breaks")
	testing.expectf(t, absf32(m_lh.width - m_def.width) < 0.001, "line height does not change width")
	testing.expectf(t, absf32(m_lh.height - f32(m_lh.lines) * 31.5) < 0.01, "explicit line height sets block height")

	single := measure_run(&cache, run, long, face, 16, 0, 1, .None, 22)
	testing.expectf(t, absf32(single.height - 22) < 0.01, "single-line explicit line height")
}


// --- dynamic weight/slant role resolution ---

Test_Discover_Map :: struct {
	regular: Face_Id,
	bold:    Face_Id,
	italic:  Face_Id,
	ready:   bool,
}

test_discover_map: Test_Discover_Map

test_discover_family_proc :: proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (Face_Id, bool) {
	if !test_discover_map.ready || family != "Arimo" { return FACE_NONE, false }
	if slant == .Italic || slant == .Oblique { return test_discover_map.italic, true }
	if weight >= 600 { return test_discover_map.bold, true }
	return test_discover_map.regular, true
}

@(test)
test_resolve_font_weight_slant_interning_and_fallback :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, alloc) == .None)
	regular, e1 := load_face_copy(&cache, test_arimo_regular_bytes)
	bold_face, e2 := load_face_copy(&cache, test_arimo_bold_bytes)
	italic_face, e3 := load_face_copy(&cache, test_arimo_italic_bytes)
	testing.expect(t, e1 == .None && e2 == .None && e3 == .None)
	testing.expect(t, regular == Face_Id(1) && bold_face == Face_Id(2) && italic_face == Face_Id(3))
	test_discover_map = Test_Discover_Map{regular = regular, bold = bold_face, italic = italic_face, ready = true}
	defer {
		test_discover_map.ready = false
	}
	cache.impl.discover_family = test_discover_family_proc

	role, derr := declare_font(&cache, Font_Spec{families = {"Arimo"}, weight = 400, slant = .Upright})
	testing.expect(t, derr == .None && role == Font_Id(1))
	testing.expect(t, role_primary_face(&cache, role) == regular)
	testing.expect(t, len(cache.specs) == 1)
	testing.expect(t, len(cache.specs[0].families) == 1 && cache.specs[0].families[0] == "Arimo")

	// nil/nil is a no-op returning the original role, cache untouched.
	testing.expect(t, resolve_font(&cache, role) == role)
	testing.expect(t, len(cache.specs) == 1 && len(cache.resolve_cache) == 0)
	testing.expect(t, resolve_font(&cache, FONT_NONE, u16(700)) == FONT_NONE)

	// weight 700 derives a bold face role and shapes with the bold face.
	bold := resolve_font(&cache, role, u16(700))
	testing.expect(t, bold != role && int(bold) == 2)
	testing.expect(t, role_primary_face(&cache, bold) == bold_face)
	run_regular := shape_run(&cache, "Hello world", role, 16, 0)
	run_bold := shape_run(&cache, "Hello world", bold, 16, 0)
	testing.expect(t, len(run_bold.glyphs) > 0 && run_bold.glyphs[0].face == bold_face)
	testing.expectf(t, absf32(run_bold.width - run_regular.width) > 0.1, "bold advance differs (%v vs %v)", run_bold.width, run_regular.width)
	testing.expect(t, resolve_font(&cache, role, u16(700)) == bold, "repeat combo interns same role")
	testing.expect(t, len(cache.specs) == 2)

	// slant italic without weight override derives the italic face role.
	italic := resolve_font(&cache, role, nil, Font_Slant.Italic)
	testing.expect(t, italic != role && role_primary_face(&cache, italic) == italic_face)
	testing.expect(t, resolve_font(&cache, role, nil, Font_Slant.Italic) == italic)
	testing.expect(t, len(cache.specs) == 3)

	// weight 0 normalizes to 400 (inherits the role's regular weight).
	testing.expect(t, resolve_font(&cache, role, u16(0)) == role)
	testing.expect(t, resolve_font(&cache, bold, u16(0)) == role)

	// nil slant inherits; explicit Upright overrides an italic base role.
	italic_role, ierr := declare_font(&cache, Font_Spec{families = {"Arimo"}, weight = 400, slant = .Italic})
	testing.expect(t, ierr == .None && role_primary_face(&cache, italic_role) == italic_face)
	testing.expect(t, resolve_font(&cache, italic_role, nil, nil) == italic_role)
	upright := resolve_font(&cache, italic_role, nil, Maybe(Font_Slant)(Font_Slant.Upright))
	testing.expect(t, upright != italic_role && role_primary_face(&cache, upright) == regular,
		"explicit Upright is distinct from nil inherit")
	testing.expect(t, resolve_font(&cache, italic_role, nil, Font_Slant.Italic) == italic_role)

	// mixed override (bold + italic) resolves independently.
	bold_italic := resolve_font(&cache, role, u16(700), Font_Slant.Italic)
	testing.expect(t, bold_italic != bold && bold_italic != italic)
	testing.expect(t, role_primary_face(&cache, bold_italic) == italic_face,
		"test map gives italic precedence for slant override")

	// Unknown family falls back to the original role (never false metadata).
	unknown, uerr := declare_font(&cache, Font_Spec{families = {"No Such Family"}, weight = 400}, regular)
	testing.expect(t, uerr == .None && unknown != FONT_NONE)
	specs_before := len(cache.specs)
	testing.expect(t, resolve_font(&cache, unknown, u16(700), Font_Slant.Italic) == unknown)
	testing.expect(t, len(cache.specs) == specs_before, "fallback adds no derived role")
	testing.expect(t, resolve_font(&cache, unknown, u16(700), Font_Slant.Italic) == unknown)

	// Explicit-face role without families returns itself.
	explicit := declare_font_from_face(&cache, regular)
	specs_before = len(cache.specs)
	testing.expect(t, resolve_font(&cache, explicit, u16(700)) == explicit)
	testing.expect(t, resolve_font(&cache, explicit, nil, Font_Slant.Italic) == explicit)
	testing.expect(t, len(cache.specs) == specs_before)

	deinit(&cache)
	testing.expectf(t, len(track.allocation_map) == 0, "resolve_font cache leak: %d allocations", len(track.allocation_map))
}

// --- approximate single-character advances ---

@(test)
test_approx_width_and_glyphs :: proc(t: ^testing.T) {
	cache: Cache
	cache.disable_system_fonts = true
	testing.expect(t, init(&cache, context.allocator) == .None)
	defer deinit(&cache)
	face, _ := declare_font_from_bytes(&cache, test_font_bytes)
	mono, _ := declare_font_from_bytes(&cache, test_fallback_bytes)

	// ASCII: sum of single-character advances equals approx_width.
	sample := "hello world"
	want: f32 = 0
	for i in 0..<len(sample) {
		a, ok := approx_width(&cache, sample[i:i+1], face, 16)
		testing.expect(t, ok)
		want += a
	}
	got, ok := approx_width(&cache, sample, face, 16)
	testing.expect(t, ok && absf32(got - want) < 1e-3)
	empty_w, empty_ok := approx_width(&cache, "", face, 16)
	testing.expect(t, empty_ok && empty_w == 0)

	// Monospace: exact against real shaping for a no-context corpus, and
	// larger sizes get separate tables.
	mono_w, mono_ok := approx_width(&cache, "abc 123", mono, 16)
	testing.expect(t, mono_ok)
	shaped_mono := shape_run(&cache, "abc 123", mono, 16, 0)
	testing.expectf(t, absf32(mono_w - shaped_mono.width) < 0.01, "mono approx %v vs shaped %v", mono_w, shaped_mono.width)
	mono_big, mono_big_ok := approx_width(&cache, "abc 123", mono, 32)
	testing.expect(t, mono_big_ok && mono_big > mono_w * 1.5)

	// Tabs advance to the cache tab stops from cumulative width.
	space, space_ok := approx_width(&cache, " ", mono, 16)
	testing.expect(t, space_ok && space > 0)
	stop := 4 * space
	tab_w, tab_ok := approx_width(&cache, "ab\tc", mono, 16)
	testing.expectf(t, tab_ok && absf32(tab_w - (stop + space)) < 1e-3, "tab width %v vs %v", tab_w, stop + space)
	tab2_w, tab2_ok := approx_width(&cache, "\t\t", mono, 16)
	testing.expect(t, tab2_ok && absf32(tab2_w - 2 * stop) < 1e-3)
	set_tab_columns(&cache, 8)
	stop8 := 8 * space
	tab8_w, tab8_ok := approx_width(&cache, "ab\tc", mono, 16)
	testing.expectf(t, tab8_ok && absf32(tab8_w - (stop8 + space)) < 1e-3, "8-col tab width %v vs %v", tab8_w, stop8 + space)
	set_tab_columns(&cache, DEFAULT_TAB_COLUMNS)

	// approx_glyphs emits one glyph per rune, matches approx_width, and
	// clears its output on every call/refusal.
	out: [dynamic]Glyph
	defer delete(out)
	for _ in 0..<3 { append(&out, Glyph{}) }
	gw, gok := approx_glyphs(&cache, "ab\tc", mono, 16, &out)
	testing.expect(t, gok && absf32(gw - tab_w) < 1e-3)
	testing.expect(t, len(out) == 4)
	if len(out) == 4 {
		testing.expect(t, out[0].cluster == 0 && out[1].cluster == 1 && out[2].cluster == 2 && out[3].cluster == 3)
		sum: f32 = 0
		for g in out {
			sum += g.advance
			testing.expect(t, g.glyph_index == 0 && g.x_offset == 0 && g.y_offset == 0)
		}
		testing.expect(t, absf32(sum - gw) < 1e-3)
		testing.expectf(t, absf32(out[2].advance - 2 * space) < 1e-3, "tab glyph fills to stop")
	}

	// Zero-advance combining mark shares its base's cluster when the face
	// gives a lone mark zero advance.
	if mark_w, mark_ok := approx_width(&cache, "\u0301", face, 16); mark_ok && mark_w == 0 {
		marks: [dynamic]Glyph
		defer delete(marks)
		mw, mok := approx_glyphs(&cache, "e\u0301x", face, 16, &marks)
		mw2, _ := approx_width(&cache, "e\u0301x", face, 16)
		testing.expectf(t, mok && absf32(mw - mw2) < 1e-3, "combining width %v vs %v", mw, mw2)
		if mok && len(marks) == 3 {
			testing.expect(t, marks[0].cluster == 0 && marks[1].cluster == 0 && marks[2].cluster == 3,
				"zero-advance mark shares base cluster")
			testing.expect(t, marks[1].is_combining, "mark marked combining")
		}
	}

	// Control chars, uncovered/fallback codepoints refuse and clear output.
	ctl_w, ctl_ok := approx_width(&cache, "a\u0007b", face, 16)
	testing.expect(t, !ctl_ok && ctl_w == 0)
	_, ctl_g_ok := approx_glyphs(&cache, "a\u0007b", face, 16, &out)
	testing.expect(t, !ctl_g_ok && len(out) == 0, "refusal clears output")
	_, fb_ok := approx_width(&cache, "a\uA646b", face, 16)
	testing.expect(t, !fb_ok, "fallback/missing codepoint cannot be summed")
	_, fb_g_ok := approx_glyphs(&cache, "a\uA646b", face, 16, &out)
	testing.expect(t, !fb_g_ok && len(out) == 0)

	// Bounded table count: distinct sizes beyond the cap still compute
	// correctly without growing the table pool past APPROX_MAX_TABLES.
	for i in 0..<APPROX_MAX_TABLES + 8 {
		size := 10 + f32(i) * 0.25
		w, ok := approx_width(&cache, "i", face, size)
		testing.expectf(t, ok && w > 0, "uncapped size %v still sums", size)
	}
	testing.expect(t, len(cache.approx_tables) <= APPROX_MAX_TABLES)
}

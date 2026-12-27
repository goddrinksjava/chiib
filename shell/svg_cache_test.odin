#+build linux:default
package shell

import "core:mem"
import "core:testing"
import ui "chiib:ui"
import img "chiib:images"
import vk_backend "chiib:backends/vulkan"
import r "chiib:render"

SVG_CACHE_TEST_SQUARE :: `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><rect x="8" y="8" width="8" height="8" fill="#ff0000"/></svg>`

@(private = "file")
svg_test_bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

@(test)
test_svg_cache_zero_value_lazy_and_eligibility :: proc(tst: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	al := mem.tracking_allocator(&track)

	cache: Svg_Cache // zero value: valid and empty
	testing.expect(tst, cache.entries == nil && cache.total_bytes == 0, "zero cache has no map")
	sh: Shell
	sh.allocator = al
	sh.frame_clock = 7
	testing.expect(tst, svg_cache_trim(&cache, &sh) == 0, "trim on zero cache is a no-op")
	testing.expect(tst, svg_cache_evict_older(&cache, &sh, 100) == 0, "evict on zero cache is a no-op")
	testing.expect(tst, svg_cache_forget(&cache, &sh, 1) == 0, "forget on zero cache is a no-op")
	svg_cache_clear(&cache, &sh)
	svg_cache_destroy(&cache, &sh)
	testing.expect(tst, len(track.allocation_map) == 0, "zero cache operations allocate nothing")
	testing.expect(tst, len(track.bad_free_array) == 0)

	// One-frame eligibility: protected at current and previous frame,
	// evictable once not used in the immediately preceding frame.
	testing.expect(tst, !svg_cache_entry_eligible(1, 2), "frame 1 entry protected at frame 2")
	testing.expect(tst, !svg_cache_entry_eligible(2, 2), "current frame entry protected")
	testing.expect(tst, !svg_cache_entry_eligible(2, 3), "frame 2 entry protected at frame 3")
	testing.expect(tst, svg_cache_entry_eligible(1, 3), "frame 1 entry evictable at frame 3")
	testing.expect(tst, svg_cache_entry_eligible(3, 5), "older entry eligible")
}

@(private = "file")
svg_cache_test_begin :: proc(sh: ^Shell, frame: u64, now: i64, scale: f32 = 1) {
	sh.frame_clock = frame
	ui.begin_frame(&sh.ctx, {400, 200}, scale, now)
	ui.row(&sh.ctx, ui.Options{key = ui.key_from(0, "svg-cache-root"), width = ui.fill(), height = ui.fill()})
}

@(private = "file")
svg_cache_test_end :: proc(tst: ^testing.T, sh: ^Shell) {
	ui.end(&sh.ctx)
	testing.expect(tst, ui.end_frame(&sh.ctx) == .None, "frame builds cleanly")
}

@(private = "file")
svg_cache_test_init :: proc(sh: ^Shell) -> bool {
	sh.allocator = context.allocator
	if err := vk_backend.device_create(&sh.backend, context.allocator, false, true); err != .None {
		return false
	}
	ui.init(&sh.ctx, context.allocator)
	sh.ctx.measure_font_size = 16
	return true
}

@(private = "file")
svg_cache_test_shutdown :: proc(sh: ^Shell) {
	svg_cache_destroy(&sh.svg_cache, sh)
	vk_backend.backend_deinit(&sh.backend)
	ui.destroy_context(&sh.ctx)
}

@(test)
test_shell_svg_cache_keys_tint_trim_and_clear :: proc(tst: ^testing.T) {
	sh: Shell
	if !svg_cache_test_init(&sh) {
		testing.expect(tst, true, "no Vulkan ICD; skipped")
		return
	}
	defer svg_cache_test_shutdown(&sh)
	sh.frame_clock = 0
	testing.expect(tst, sh.svg_cache.entries == nil && sh.svg_cache.total_bytes == 0 && len(sh.backend.texs) == 0,
		"shell SVG cache starts with no map entries or textures")

	svg, serr := img.svg_parse(svg_test_bytes(SVG_CACHE_TEST_SQUARE))
	testing.expect(tst, serr == .None)
	if serr != .None { return }
	defer img.svg_destroy(&svg)
	svg2, serr2 := img.svg_parse(svg_test_bytes(SVG_CACHE_TEST_SQUARE))
	testing.expect(tst, serr2 == .None)
	if serr2 != .None { return }
	defer img.svg_destroy(&svg2)

	red := svg_paint_tint(r.Color{1, 0, 0, 1})
	green := svg_paint_tint(r.Color{0, 1, 0, 1})
	blue := svg_paint_tint(r.Color{0, 0, 1, 1})

	// Frame 1: scale 2, logical 12 -> 24 physical px. Same key with a
	// different tint is a cache hit; Color mode and another size are new
	// entries (3 total from 4 draws).
	svg_cache_test_begin(&sh, 1, 0, 2)
	_, e1 := shell_svg(&sh.ctx, &sh, &svg, 12, 12, red, ui.Options{key = ui.key_from(0, "svg-a")})
	_, e2 := shell_svg(&sh.ctx, &sh, &svg, 12, 12, green, ui.Options{key = ui.key_from(0, "svg-b")})
	_, e3 := shell_svg(&sh.ctx, &sh, &svg, 12, 12, svg_paint_original(), ui.Options{key = ui.key_from(0, "svg-c")})
	_, e4 := shell_svg(&sh.ctx, &sh, &svg, 8, 8, red, ui.Options{key = ui.key_from(0, "svg-d")})
	testing.expect(tst, e1 == .None && e2 == .None && e3 == .None && e4 == .None, "draws succeed")
	testing.expect(tst, len(sh.svg_cache.entries) == 3, "tint is not part of the cache key")
	key_mask_24 := Svg_Key{svg_id = svg.id, w_px = 24, h_px = 24, mode = .Mask}
	key_color_24 := Svg_Key{svg_id = svg.id, w_px = 24, h_px = 24, mode = .Color}
	key_mask_16 := Svg_Key{svg_id = svg.id, w_px = 16, h_px = 16, mode = .Mask}
	entry_mask_24, ok_m := sh.svg_cache.entries[key_mask_24]
	entry_color_24, ok_c := sh.svg_cache.entries[key_color_24]
	entry_mask_16, ok_s := sh.svg_cache.entries[key_mask_16]
	testing.expect(tst, ok_m && ok_c && ok_s, "keys separate by size and mode")
	testing.expect(tst, entry_mask_24.w_px == 24 && entry_mask_24.h_px == 24, "physical raster size")
	testing.expect(tst, sh.svg_cache.total_bytes == (24 * 24 + 24 * 24 + 16 * 16) * 4, "byte estimate accounted")
	svg_cache_test_end(tst, &sh)
	if len(sh.ctx.cmds.images) >= 2 {
		im0 := sh.ctx.cmds.images[0]
		im1 := sh.ctx.cmds.images[1]
		testing.expect(tst, im0.tex_idx == im1.tex_idx && im0.tex_gen == im1.tex_gen, "same cached texture reused")
		testing.expect(tst, im0.tint.r == 1 && im0.tint.g == 0 && im1.tint.r == 0 && im1.tint.g == 1,
			"tint applied at draw time")
	} else {
		testing.expect(tst, false, "expected image draw records")
	}

	// Frame 2 uses only the Mask 24 entry. Trim between frames (current
	// frame = frame_clock + 1 = 3) protects frame-2 entry and evicts the
	// two frame-1 entries.
	svg_cache_test_begin(&sh, 2, 16, 2)
	_, e5 := shell_svg(&sh.ctx, &sh, &svg, 12, 12, red, ui.Options{key = ui.key_from(0, "svg-e")})
	testing.expect(tst, e5 == .None)
	svg_cache_test_end(tst, &sh)
	testing.expect(tst, svg_cache_trim(&sh.svg_cache, &sh) == 2, "trim evicts entries not seen in last frame")
	testing.expect(tst, len(sh.svg_cache.entries) == 1, "entry used in last completed frame retained")
	testing.expect(tst, sh.svg_cache.total_bytes == 24 * 24 * 4, "evicted bytes removed")
	_, still_there := sh.svg_cache.entries[key_mask_24]
	testing.expect(tst, still_there)
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_mask_24.handle) != nil, "retained handle resolves")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_color_24.handle) == nil, "evicted Color handle gone")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_mask_16.handle) == nil, "evicted size handle gone")
	testing.expect(tst, len(sh.backend.retire_queue) == 0, "trim reclaims retired resources")

	// Frame 3 re-creates the evicted size transparently and forget/clear
	// remove only the requested identities.
	svg_cache_test_begin(&sh, 3, 32, 2)
	_, e6 := shell_svg(&sh.ctx, &sh, &svg, 8, 8, red, ui.Options{key = ui.key_from(0, "svg-f")})
	_, e7 := shell_svg(&sh.ctx, &sh, &svg2, 12, 12, blue, ui.Options{key = ui.key_from(0, "svg-g")})
	testing.expect(tst, e6 == .None && e7 == .None, "evicted key re-rasterizes and new SVG id caches separately")
	testing.expect(tst, len(sh.svg_cache.entries) == 3, "re-created + second SVG entries present")
	svg2_key := Svg_Key{svg_id = svg2.id, w_px = 24, h_px = 24, mode = .Mask}
	svg2_entry, svg2_ok := sh.svg_cache.entries[svg2_key]
	testing.expect(tst, svg2_ok)
	testing.expect(tst, svg_cache_forget(&sh.svg_cache, &sh, svg2.id) == 1, "forget removes one SVG identity")
	testing.expect(tst, len(sh.svg_cache.entries) == 2, "other SVG entries retained")
	if svg2_ok {
		testing.expect(tst, vk_backend.texture_resolve(&sh.backend, svg2_entry.handle) == nil, "forgotten handle unregistered")
	}
	svg_cache_test_end(tst, &sh)

	// Clear unregisters all entries and leaves the cache reusable.
	svg_cache_clear(&sh.svg_cache, &sh)
	testing.expect(tst, len(sh.svg_cache.entries) == 0 && sh.svg_cache.total_bytes == 0, "clear empties cache")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_mask_24.handle) == nil, "clear unregisters retained handle")
	svg_cache_test_begin(&sh, 4, 48, 2)
	_, e8 := shell_svg(&sh.ctx, &sh, &svg, 12, 12, red, ui.Options{key = ui.key_from(0, "svg-h")})
	testing.expect(tst, e8 == .None && len(sh.svg_cache.entries) == 1, "cleared cache remains reusable")
	svg_cache_test_end(tst, &sh)

	// Public shell trim hook trims text/tess caches and stale SVG entries.
	sh.frame_clock = 6
	shell_trim_caches(&sh)
	testing.expect(tst, len(sh.svg_cache.entries) == 0 && sh.svg_cache.total_bytes == 0,
		"shell_trim_caches evicts stale SVG entries")
	testing.expectf(tst, sh.backend.validation_errors == 0, "validation errors: %d", sh.backend.validation_errors)
}

@(test)
test_shell_svg_pressure_evicts_only_eligible_and_retries :: proc(tst: ^testing.T) {
	sh: Shell
	if !svg_cache_test_init(&sh) {
		testing.expect(tst, true, "no Vulkan ICD; skipped")
		return
	}
	defer svg_cache_test_shutdown(&sh)
	sh.frame_clock = 0

	if !vk_backend.texture_variable_count_enabled(&sh.backend) || sh.backend.tex_limit < 4 {
		testing.expect(tst, true, "device has no variable descriptor count pressure path; skipped")
		return
	}
	svg, serr := img.svg_parse(svg_test_bytes(SVG_CACHE_TEST_SQUARE))
	testing.expect(tst, serr == .None)
	if serr != .None { return }
	defer img.svg_destroy(&svg)
	paint := svg_paint_tint(r.Color{1, 1, 1, 1})

	// Fill the lazy capacity (2 -> 4 slots) with three 16/20/24px entries,
	// stamped frames 1, 2, 3.
	svg_cache_test_begin(&sh, 1, 0)
	_, e1 := shell_svg(&sh.ctx, &sh, &svg, 16, 16, paint, ui.Options{key = ui.key_from(0, "p-a")})
	testing.expect(tst, e1 == .None)
	svg_cache_test_end(tst, &sh)
	svg_cache_test_begin(&sh, 2, 16)
	_, e2 := shell_svg(&sh.ctx, &sh, &svg, 20, 20, paint, ui.Options{key = ui.key_from(0, "p-b")})
	testing.expect(tst, e2 == .None)
	svg_cache_test_end(tst, &sh)
	svg_cache_test_begin(&sh, 3, 32)
	_, e3 := shell_svg(&sh.ctx, &sh, &svg, 24, 24, paint, ui.Options{key = ui.key_from(0, "p-c")})
	testing.expect(tst, e3 == .None)
	svg_cache_test_end(tst, &sh)
	testing.expect(tst, len(sh.svg_cache.entries) == 3, "three entries fill user slots")

	key_a := Svg_Key{svg_id = svg.id, w_px = 16, h_px = 16, mode = .Mask}
	key_b := Svg_Key{svg_id = svg.id, w_px = 20, h_px = 20, mode = .Mask}
	key_c := Svg_Key{svg_id = svg.id, w_px = 24, h_px = 24, mode = .Mask}
	key_d := Svg_Key{svg_id = svg.id, w_px = 28, h_px = 28, mode = .Mask}
	entry_a, a_ok := sh.svg_cache.entries[key_a]
	entry_b, b_ok := sh.svg_cache.entries[key_b]
	entry_c, c_ok := sh.svg_cache.entries[key_c]
	testing.expect(tst, a_ok && b_ok && c_ok)
	if !(a_ok && b_ok && c_ok) { return }

	// Cap the registry at its current capacity; use B in frame 4 (current
	// frame protected) while C was used in frame 3 (previous frame
	// protected). D triggers Too_Large, evicts only A, reclaims its slot,
	// and succeeds on the retry.
	old_limit := sh.backend.tex_limit
	sh.backend.tex_limit = sh.backend.tex_capacity
	defer sh.backend.tex_limit = old_limit

	svg_cache_test_begin(&sh, 4, 48)
	_, eb := shell_svg(&sh.ctx, &sh, &svg, 20, 20, paint, ui.Options{key = ui.key_from(0, "p-b2")})
	testing.expect(tst, eb == .None, "current-frame reuse hits cache")
	_, ed := shell_svg(&sh.ctx, &sh, &svg, 28, 28, paint, ui.Options{key = ui.key_from(0, "p-d")})
	testing.expect(tst, ed == .None, "pressure eviction + retry registers new texture")
	svg_cache_test_end(tst, &sh)

	_, a_still := sh.svg_cache.entries[key_a]
	_, b_still := sh.svg_cache.entries[key_b]
	_, c_still := sh.svg_cache.entries[key_c]
	d_entry, d_ok := sh.svg_cache.entries[key_d]
	testing.expect(tst, !a_still, "only stale frame-1 entry evicted")
	testing.expect(tst, b_still && c_still && d_ok, "current/previous frame entries retained; new entry cached")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_a.handle) == nil, "evicted handle unregistered")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_b.handle) != nil, "current entry handle alive")
	testing.expect(tst, vk_backend.texture_resolve(&sh.backend, entry_c.handle) != nil, "previous-frame entry handle alive")
	if d_ok {
		testing.expect(tst, vk_backend.texture_resolve(&sh.backend, d_entry.handle) != nil, "new entry handle resolves")
	}
	testing.expect(tst, sh.svg_cache.total_bytes == (20 * 20 + 24 * 24 + 28 * 28) * 4, "total bytes reflects eviction + insert")
	testing.expect(tst, len(sh.backend.retire_queue) == 0, "pressure path reclaimed retired slot")
	testing.expectf(tst, sh.backend.validation_errors == 0, "validation errors: %d", sh.backend.validation_errors)
}

#+build linux:default
package images

import "core:mem"
import "core:testing"

svg_bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

SVG_TEST_SQUARE :: `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><rect x="8" y="8" width="8" height="8" fill="#ff0000"/></svg>`

SVG_TEST_WIDE :: `<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10" viewBox="0 0 20 10"><rect x="0" y="0" width="20" height="10" fill="#00ff00"/></svg>`

@(private = "file")
svg_px :: proc(desc: Tex_Desc, x, y: int) -> [4]u8 {
	i := (y * int(desc.w) + x) * 4
	return {desc.pixels[i], desc.pixels[i + 1], desc.pixels[i + 2], desc.pixels[i + 3]}
}

@(test)
test_svg_parse_size_garbage_and_ids :: proc(t: ^testing.T) {
	src := svg_bytes(SVG_TEST_SQUARE)
	svg, err := svg_parse(src)
	testing.expect(t, err == .None && svg.id != 0 && svg.handle != nil, "valid SVG parses")
	if err != .None { return }
	w, h := svg_size(&svg)
	testing.expect(t, w == 24 && h == 24, "intrinsic size read")
	svg2, err2 := svg_parse(src)
	testing.expect(t, err2 == .None && svg2.id != svg.id, "each parse gets a unique id")

	bad, berr := svg_parse(svg_bytes("not an svg"))
	testing.expect(t, berr == .Parse_Failed && bad.id == 0 && bad.handle == nil, "garbage rejected")
	empty, eerr := svg_parse(nil)
	testing.expect(t, eerr == .Parse_Failed, "empty input rejected")

	svg_destroy(&svg)
	testing.expect(t, svg.id == 0 && svg.handle == nil, "destroy resets fields")
	svg_destroy(&svg) // second destroy is nil-safe
	svg_destroy(&svg2)
	svg_destroy(nil)
}

@(test)
test_svg_mask_white_and_color_original :: proc(t: ^testing.T) {
	svg, err := svg_parse(svg_bytes(SVG_TEST_SQUARE))
	testing.expect(t, err == .None)
	if err != .None { return }
	defer svg_destroy(&svg)

	mask, merr := svg_rasterize(&svg, 24, 24, .Mask)
	testing.expect(t, merr == .None)
	if merr != .None { return }
	defer delete(mask.pixels)
	testing.expect(t, mask.w == 24 && mask.h == 24 && mask.premultiplied, "mask desc shape")
	testing.expect(t, mask.format == .Rgba8_Srgb && mask.trc == .Srgb && mask.primaries == .Bt709)
	testing.expect(t, svg_px(mask, 12, 12) == [4]u8{255, 255, 255, 255}, "mask center is premultiplied white")
	testing.expect(t, svg_px(mask, 0, 0) == [4]u8{0, 0, 0, 0}, "mask corner transparent")

	color, cerr := svg_rasterize(&svg, 24, 24, .Color)
	testing.expect(t, cerr == .None)
	if cerr != .None { return }
	defer delete(color.pixels)
	testing.expect(t, svg_px(color, 12, 12) == [4]u8{255, 0, 0, 255}, "color center keeps SVG red")
	testing.expect(t, svg_px(color, 0, 0) == [4]u8{0, 0, 0, 0}, "color corner transparent")
}

@(test)
test_svg_uniform_fit_center_and_zero_size :: proc(t: ^testing.T) {
	svg, err := svg_parse(svg_bytes(SVG_TEST_WIDE))
	testing.expect(t, err == .None)
	if err != .None { return }
	defer svg_destroy(&svg)

	// 20x10 SVG into a 20x20 square raster: scale 1, centered vertically
	// with 5px transparent bars top and bottom.
	desc, rerr := svg_rasterize(&svg, 20, 20, .Color)
	testing.expect(t, rerr == .None)
	if rerr != .None { return }
	defer delete(desc.pixels)
	testing.expect(t, desc.w == 20 && desc.h == 20)
	testing.expect(t, svg_px(desc, 10, 10) == [4]u8{0, 255, 0, 255}, "wide SVG fills centered band")
	testing.expect(t, svg_px(desc, 10, 2)[3] == 0 && svg_px(desc, 10, 17)[3] == 0, "letterbox stays transparent")

	bad, berr := svg_rasterize(&svg, 0, 10, .Mask)
	testing.expect(t, berr == .Size && bad.pixels == nil, "zero width rejected")
	bad2, berr2 := svg_rasterize(&svg, 10, -1, .Mask)
	testing.expect(t, berr2 == .Size && bad2.pixels == nil, "negative height rejected")
}

@(test)
test_svg_rasterize_caller_allocator :: proc(t: ^testing.T) {
	svg, err := svg_parse(svg_bytes(SVG_TEST_SQUARE))
	testing.expect(t, err == .None)
	if err != .None { return }
	defer svg_destroy(&svg)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	al := mem.tracking_allocator(&track)

	desc, rerr := svg_rasterize(&svg, 16, 16, .Mask, al)
	testing.expect(t, rerr == .None)
	if rerr != .None { return }
	testing.expect(t, len(track.allocation_map) == 1, "pixel buffer allocated from caller allocator")
	delete(desc.pixels, al)
	testing.expect(t, len(track.allocation_map) == 0, "caller free releases pixel buffer")
	testing.expect(t, len(track.bad_free_array) == 0)
}

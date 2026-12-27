package images

// SVG parse/rasterize seam: the public API is pure Odin and allocator-
// explicit; all ThorVG calls live in vector_ffi.odin. Parsing and rasterizing
// are synchronous and may be called off-frame by the app.

import "core:compress/deflate"
import "core:mem"
import "core:sync"

Svg_Mode :: enum u8 { Mask, Color }

Svg_Error :: enum { None, Parse_Failed, Size, Alloc_Failed, Unsupported }

// Svg is a parsed SVG tree. `id` is unique per successful parse and is used
// as the cache key namespace; `handle` is the opaque ThorVG handle.
Svg :: struct {
	id:     u64,
	handle: rawptr,
}

@(private = "file")
next_svg_id: u64 = 1

@(private = "file")
svg_next_id :: proc() -> u64 {
	return sync.atomic_add(&next_svg_id, u64(1))
}

// svg_parse parses SVG (or gzip-compressed SVGZ) bytes once. The returned
// handle is independent of `data` (ThorVG owns its parsed tree). Returns
// `.Unsupported` on targets without the vector shim.
svg_parse :: proc(data: []byte, allocator := context.allocator) -> (Svg, Svg_Error) {
	when !SVG_SUPPORTED {
		_ = data
		_ = allocator
		return {}, .Unsupported
	}
	if len(data) == 0 { return {}, .Parse_Failed }
	src := data
	gz_out: [dynamic]u8
	is_gzip := len(data) >= 2 && data[0] == 0x1f && data[1] == 0x8b
	if is_gzip {
		defer delete(gz_out)
		if err := deflate.decompress_gzip(&gz_out, data, allocator = allocator); err != nil {
			return {}, .Parse_Failed
		}
		src = gz_out[:]
		if len(src) == 0 { return {}, .Parse_Failed }
	}
	handle := svg_ffi_parse(src)
	if handle == nil { return {}, .Parse_Failed }
	return Svg{id = svg_next_id(), handle = handle}, .None
}

// svg_destroy releases a parsed SVG. Nil-safe; resets the handle fields.
svg_destroy :: proc(svg: ^Svg) {
	if svg == nil { return }
	if svg.handle != nil {
		svg_ffi_destroy(svg.handle)
	}
	svg.handle = nil
	svg.id = 0
}

// svg_size returns the intrinsic SVG size in SVG units (0,0 for an invalid
// handle).
svg_size :: proc(svg: ^Svg) -> (w, h: f32) {
	if svg == nil || svg.handle == nil { return 0, 0 }
	return svg_ffi_size(svg.handle)
}

// svg_rasterize rasterizes at `w_px` x `h_px` physical pixels with uniform
// fit + center, returning premultiplied RGBA8 pixels owned by the caller
// (free `desc.pixels` with the same allocator). Mask mode rewrites RGB to
// the alpha channel (premultiplied white for draw-time tinting); Color mode
// preserves the SVG's own sRGB colors.
svg_rasterize :: proc(
	svg: ^Svg,
	w_px, h_px: i32,
	mode: Svg_Mode,
	allocator := context.allocator,
) -> (Tex_Desc, Svg_Error) {
	if svg == nil || svg.handle == nil || svg.id == 0 { return {}, .Parse_Failed }
	if w_px <= 0 || h_px <= 0 { return {}, .Size }
	when !SVG_SUPPORTED { return {}, .Unsupported }
	total := i64(w_px) * i64(h_px) * 4
	if total <= 0 || total > i64(max(int)) { return {}, .Size }
	out := make([]byte, int(total), allocator)
	if out == nil { return {}, .Alloc_Failed }
	if !svg_ffi_render(svg.handle, out, w_px, h_px) {
		delete(out, allocator)
		return {}, .Alloc_Failed
	}
	if mode == .Mask {
		// premultiplied white: (a, a, a, a)
		for i := 0; i + 3 < len(out); i += 4 {
			a := out[i + 3]
			out[i + 0] = a
			out[i + 1] = a
			out[i + 2] = a
		}
	}
	return Tex_Desc{
		format = .Rgba8_Srgb,
		primaries = .Bt709,
		trc = .Srgb,
		premultiplied = true,
		w = w_px,
		h = h_px,
		pixels = out,
	}, .None
}

package images

// Synchronous decode: our code, caller's allocator, caller's
// thread budget. Pure-Odin decoders from core:image (PNG, JPEG, BMP,
// QOI, TGA); 8-bit 1..4-channel images expand to Rgba8_Srgb straight,
// 16-bit to Rgba16_Float. Unsupported formats or malformed inputs
// return a typed Decode_Failed — never silently approximated.
//
// Ownership: returned Tex_Desc.pixels is newly allocated from
// `allocator` and owned by the caller (free with delete). Decoded
// color-space chunks are not interpreted in v1: all decoded images are
// tagged sRGB/Bt709 unless the caller overrides primaries/trc on the
// returned desc before convert().

import "core:mem"
import "core:os"
import img "core:image"
import png "core:image/png"
import jpeg "core:image/jpeg"
import _ "core:image/bmp"
import _ "core:image/qoi"
import _ "core:image/tga"

@(private = "file")
image_to_tex_desc :: proc(im: ^img.Image, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	if im == nil { return {}, .Decode_Failed }
	if im.depth != 8 && im.depth != 16 { return {}, .Decode_Failed }
	if im.channels < 1 || im.channels > 4 { return {}, .Decode_Failed }
	if im.width <= 0 || im.height <= 0 { return {}, .Decode_Failed }
	w, h := i32(im.width), i32(im.height)
	sample_bytes := im.depth / 8
	need_src := int(im.width) * int(im.height) * im.channels * sample_bytes
	if len(im.pixels) < need_src { return {}, .Decode_Failed }
	if im.depth == 16 {
		// u16 samples -> RGBA16F texels (expand gray/gray+alpha/RGB to RGBA)
		src := (cast([^]u16)raw_data(im.pixels[:]))[:len(im.pixels) / 2]
		out := make([]byte, int(w) * int(h) * 8, allocator)
		if out == nil { return {}, .Alloc_Failed }
		n := int(w) * int(h)
		for i in 0..<n {
			si := i * im.channels
			r16, g16, b16, a16: u16
			switch im.channels {
			case 1: r16, g16, b16, a16 = src[si], src[si], src[si], 0xFFFF
			case 2: r16, g16, b16, a16 = src[si], src[si], src[si], src[si + 1]
			case 3: r16, g16, b16, a16 = src[si], src[si + 1], src[si + 2], 0xFFFF
			case 4: r16, g16, b16, a16 = src[si], src[si + 1], src[si + 2], src[si + 3]
			}
			vals := [4]u16{
				f32_to_half(f32(r16) / 65535.0),
				f32_to_half(f32(g16) / 65535.0),
				f32_to_half(f32(b16) / 65535.0),
				f32_to_half(f32(a16) / 65535.0),
			}
			for c in 0..<4 {
				out[i * 8 + c * 2] = u8(vals[c])
				out[i * 8 + c * 2 + 1] = u8(vals[c] >> 8)
			}
		}
		return Tex_Desc{format = .Rgba16_Float, primaries = .Bt709, trc = .Srgb,
			w = w, h = h, pixels = out}, .None
	}

	// 8-bit: expand gray, gray+alpha, or RGB to RGBA (straight alpha)
	need := int(w) * int(h) * 4
	out := make([]byte, need, allocator)
	if out == nil { return {}, .Alloc_Failed }
	n := int(w) * int(h)
	for i in 0..<n {
		si := i * im.channels
		di := i * 4
		switch im.channels {
		case 1:
			v := im.pixels[si]
			out[di], out[di + 1], out[di + 2], out[di + 3] = v, v, v, 255
		case 2:
			v := im.pixels[si]
			out[di], out[di + 1], out[di + 2], out[di + 3] = v, v, v, im.pixels[si + 1]
		case 3:
			out[di], out[di + 1], out[di + 2], out[di + 3] = im.pixels[si], im.pixels[si + 1], im.pixels[si + 2], 255
		case 4:
			out[di], out[di + 1], out[di + 2], out[di + 3] = im.pixels[si], im.pixels[si + 1], im.pixels[si + 2], im.pixels[si + 3]
		}
	}
	return Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb,
		w = w, h = h, pixels = out}, .None
}

// decode_png decodes PNG bytes into a newly allocated Tex_Desc (caller owns pixels).
decode_png :: proc(data: []byte, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	im, err := png.load_from_bytes(data, png.Options{}, allocator)
	if err != nil || im == nil { return {}, .Decode_Failed }
	defer img.destroy(im)
	return image_to_tex_desc(im, allocator)
}

// decode_png_file reads `path` and decodes PNG bytes; IO failure returns Decode_Failed.
decode_png_file :: proc(path: string, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil { return {}, .Decode_Failed }
	defer delete(data, allocator)
	return decode_png(data, allocator)
}

// decode_jpeg decodes JPEG bytes into a newly allocated Tex_Desc (caller owns pixels).
decode_jpeg :: proc(data: []byte, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	im, err := jpeg.load_from_bytes(data, img.Options{}, allocator)
	if err != nil || im == nil { return {}, .Decode_Failed }
	defer img.destroy(im)
	return image_to_tex_desc(im, allocator)
}

// decode_jpeg_file reads `path` and decodes JPEG bytes; IO failure returns Decode_Failed.
decode_jpeg_file :: proc(path: string, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil { return {}, .Decode_Failed }
	defer delete(data, allocator)
	return decode_jpeg(data, allocator)
}

// decode_bytes sniffs the image format (PNG, JPEG, BMP, QOI, TGA) from
// `data` and decodes into a newly allocated Tex_Desc (caller owns pixels).
decode_bytes :: proc(data: []byte, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	if len(data) == 0 { return {}, .Decode_Failed }
	when ODIN_PLATFORM_SUBTARGET == .Android {
		// Prefer the OS-maintained decoder for WebP/HEIF/AVIF and platform
		// PNG/JPEG, then fall back to the pure-Odin codecs.
		if td, aerr := decode_android_bytes(data, allocator); aerr == .None {
			return td, .None
		}
	}
	im, err := img.load_from_bytes(data, img.Options{}, allocator)
	if err != nil || im == nil { return {}, .Decode_Failed }
	defer img.destroy(im)
	return image_to_tex_desc(im, allocator)
}

// decode_file reads `path` and decodes using format sniffing; IO failure returns Decode_Failed.
decode_file :: proc(path: string, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil { return {}, .Decode_Failed }
	defer delete(data, allocator)
	return decode_bytes(data, allocator)
}

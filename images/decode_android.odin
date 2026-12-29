#+build linux:android
package images

// Android NDK AImageDecoder backend (API 30+) for WebP, HEIF, AVIF/HEIC
// where supported by the platform, and OS-maintained PNG/JPEG/BMP/GIF.
//
// INVARIANT (contained foreign/unsafe, AGENTS.md): all AImageDecoder calls
// live in this file; the decoder owns its encoded-input view only for the
// duration of the call, returns unpremultiplied sRGB RGBA8, and every
// allocated pixel buffer is owned by the caller's allocator or freed on
// every failure path before returning.

import "core:c"
import "core:mem"
import sysa "core:sys/android"

foreign import libjnigraphics "system:jnigraphics"

@(private = "file")
AImageDecoder :: struct {}
@(private = "file")
AImageDecoderHeaderInfo :: struct {}

@(private = "file")
ANDROID_IMAGE_DECODER_SUCCESS :: c.int(0)
@(private = "file")
ANDROID_IMAGE_DECODER_UNSUPPORTED_FORMAT :: c.int(-9)
@(private = "file")
ANDROID_BITMAP_FORMAT_RGBA_8888 :: c.int(1)
@(private = "file")
ADATASPACE_SRGB_VALUE :: i32(142671872)

@(default_calling_convention = "c")
foreign libjnigraphics {
	AImageDecoder_createFromBuffer :: proc(buffer: rawptr, length: c.size_t, out_decoder: ^^AImageDecoder) -> c.int ---
	AImageDecoder_delete :: proc(decoder: ^AImageDecoder) ---
	AImageDecoder_setAndroidBitmapFormat :: proc(decoder: ^AImageDecoder, format: c.int) -> c.int ---
	AImageDecoder_setUnpremultipliedRequired :: proc(decoder: ^AImageDecoder, unpremultiplied: bool) -> c.int ---
	AImageDecoder_setDataSpace :: proc(decoder: ^AImageDecoder, dataspace: i32) -> c.int ---
	AImageDecoder_getHeaderInfo :: proc(decoder: ^AImageDecoder) -> ^AImageDecoderHeaderInfo ---
	AImageDecoderHeaderInfo_getWidth :: proc(info: ^AImageDecoderHeaderInfo) -> i32 ---
	AImageDecoderHeaderInfo_getHeight :: proc(info: ^AImageDecoderHeaderInfo) -> i32 ---
	AImageDecoder_decodeImage :: proc(decoder: ^AImageDecoder, pixels: rawptr, stride: c.size_t, size: c.size_t) -> c.int ---
}

decode_android_bytes :: proc(data: []byte, allocator: mem.Allocator) -> (Tex_Desc, Tex_Error) {
	if len(data) == 0 { return {}, .Decode_Failed }
	decoder: ^AImageDecoder
	rc := AImageDecoder_createFromBuffer(raw_data(data), c.size_t(len(data)), &decoder)
	if rc != ANDROID_IMAGE_DECODER_SUCCESS || decoder == nil {
		return {}, rc == ANDROID_IMAGE_DECODER_UNSUPPORTED_FORMAT ? .Unsupported : .Decode_Failed
	}
	defer AImageDecoder_delete(decoder)

	if AImageDecoder_setAndroidBitmapFormat(decoder, ANDROID_BITMAP_FORMAT_RGBA_8888) != ANDROID_IMAGE_DECODER_SUCCESS {
		return {}, .Decode_Failed
	}
	if AImageDecoder_setUnpremultipliedRequired(decoder, true) != ANDROID_IMAGE_DECODER_SUCCESS {
		return {}, .Decode_Failed
	}
	// Normalize wide-gamut/HDR decodes to sRGB before tagging the Tex_Desc;
	// failure is non-fatal for ordinary sRGB images.
	_ = AImageDecoder_setDataSpace(decoder, ADATASPACE_SRGB_VALUE)

	info := AImageDecoder_getHeaderInfo(decoder)
	if info == nil { return {}, .Decode_Failed }
	w := AImageDecoderHeaderInfo_getWidth(info)
	h := AImageDecoderHeaderInfo_getHeight(info)
	if w <= 0 || h <= 0 { return {}, .Decode_Failed }
	stride64 := i64(w) * 4
	total64 := stride64 * i64(h)
	if total64 <= 0 || total64 > i64(max(int)) { return {}, .Too_Large }
	need := int(total64)
	out := make([]byte, need, allocator)
	if out == nil { return {}, .Alloc_Failed }
	rc = AImageDecoder_decodeImage(decoder, raw_data(out), c.size_t(stride64), c.size_t(need))
	if rc != ANDROID_IMAGE_DECODER_SUCCESS {
		delete(out, allocator)
		return {}, .Decode_Failed
	}
	return Tex_Desc{
		format = .Rgba8_Srgb,
		primaries = .Bt709,
		trc = .Srgb,
		w = w,
		h = h,
		pixels = out,
	}, .None
}

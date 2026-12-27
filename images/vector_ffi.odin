package images

// INVARIANT (contained unsafe/foreign): the only foreign surface for vector
// graphics (SVG + Lottie) is the ThorVG C-ABI shim in
// images/vector_shim/src/shim.cpp. Odin owns every RGBA8 output pixel buffer
// and the shim owns the opaque ThorVG handles; no C++ exception or ThorVG
// allocation crosses the boundary. On non-Linux-desktop targets the wrappers
// are safe `.Unsupported` stubs so `images` typechecks on Android without the
// archive.
//
// FFI declarations and calls live only in this file; pure API and tests stay
// in svg.odin / svg_test.odin / lottie.odin / lottie_test.odin.

VECTOR_SUPPORTED :: ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android
SVG_SUPPORTED :: VECTOR_SUPPORTED
LOTTIE_SUPPORTED :: VECTOR_SUPPORTED

when VECTOR_SUPPORTED {
	foreign import vector_shim {
		"chiib:images/vector_shim/lib/linux_amd64/libchiib_vector.a",
		"system:stdc++",
		"system:m",
	}

	@(default_calling_convention = "c")
	foreign vector_shim {
		chiib_svg_parse :: proc(data: [^]u8, len: u64) -> rawptr ---
		chiib_svg_size :: proc(handle: rawptr, out_w: ^f32, out_h: ^f32) ---
		chiib_svg_render :: proc(handle: rawptr, pixels: [^]u8, w, h: i32) -> i32 ---
		chiib_svg_destroy :: proc(handle: rawptr) ---

		chiib_lottie_parse :: proc(data: [^]u8, len: u64) -> rawptr ---
		chiib_lottie_info :: proc(
			handle: rawptr,
			out_w: ^f32,
			out_h: ^f32,
			out_total_frames: ^f32,
			out_duration_s: ^f32,
		) ---
		chiib_lottie_render :: proc(handle: rawptr, frame: f32, pixels: [^]u8, w, h: i32) -> i32 ---
		chiib_lottie_destroy :: proc(handle: rawptr) ---
	}

	svg_ffi_parse :: proc(data: []byte) -> rawptr {
		if len(data) == 0 { return nil }
		return chiib_svg_parse(raw_data(data), u64(len(data)))
	}

	svg_ffi_size :: proc(handle: rawptr) -> (w, h: f32) {
		if handle == nil { return 0, 0 }
		chiib_svg_size(handle, &w, &h)
		return
	}

	svg_ffi_render :: proc(handle: rawptr, pixels: []byte, w, h: i32) -> bool {
		if handle == nil || w <= 0 || h <= 0 || len(pixels) < int(w) * int(h) * 4 { return false }
		return chiib_svg_render(handle, raw_data(pixels), w, h) == 0
	}

	svg_ffi_destroy :: proc(handle: rawptr) {
		if handle != nil { chiib_svg_destroy(handle) }
	}

	lottie_ffi_parse :: proc(data: []byte) -> rawptr {
		if len(data) == 0 { return nil }
		return chiib_lottie_parse(raw_data(data), u64(len(data)))
	}

	lottie_ffi_info :: proc(handle: rawptr) -> (w, h, total_frames, duration_s: f32) {
		if handle == nil { return 0, 0, 0, 0 }
		chiib_lottie_info(handle, &w, &h, &total_frames, &duration_s)
		return
	}

	lottie_ffi_render :: proc(handle: rawptr, frame: f32, pixels: []byte, w, h: i32) -> bool {
		if handle == nil || w <= 0 || h <= 0 || len(pixels) < int(w) * int(h) * 4 { return false }
		return chiib_lottie_render(handle, frame, raw_data(pixels), w, h) == 0
	}

	lottie_ffi_destroy :: proc(handle: rawptr) {
		if handle != nil { chiib_lottie_destroy(handle) }
	}
} else {
	svg_ffi_parse :: proc(data: []byte) -> rawptr {
		_ = data
		return nil
	}

	svg_ffi_size :: proc(handle: rawptr) -> (w, h: f32) {
		_ = handle
		return 0, 0
	}

	svg_ffi_render :: proc(handle: rawptr, pixels: []byte, w, h: i32) -> bool {
		_ = handle
		_ = pixels
		_ = w
		_ = h
		return false
	}

	svg_ffi_destroy :: proc(handle: rawptr) {
		_ = handle
	}

	lottie_ffi_parse :: proc(data: []byte) -> rawptr {
		_ = data
		return nil
	}

	lottie_ffi_info :: proc(handle: rawptr) -> (w, h, total_frames, duration_s: f32) {
		_ = handle
		return 0, 0, 0, 0
	}

	lottie_ffi_render :: proc(handle: rawptr, frame: f32, pixels: []byte, w, h: i32) -> bool {
		_ = handle
		_ = frame
		_ = pixels
		_ = w
		_ = h
		return false
	}

	lottie_ffi_destroy :: proc(handle: rawptr) {
		_ = handle
	}
}

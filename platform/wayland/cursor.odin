package wayland

// Cursors via wp_cursor_shape_manager_v1 (compositor-rendered crisp
// cursors at any scale) with libwayland-cursor as the fallback
// (slice 9 wave 1). Failure to load a theme is
// cosmetic and never blocks input.
//
// INVARIANT (contained unsafe): foreign blocks confined to this file
// (libwayland-cursor symbols); no pointer ownership crosses the seam.

import "core:c"
import "core:math"
import "base:runtime"

wl_cursor :: struct {
	image_count: u32,
	images:      [^]^wl_cursor_image,
	name:        cstring,
}
wl_cursor_theme :: distinct struct{}
// wl_cursor_image layout (libwayland-cursor.so.0 ABI, cursor.h):
wl_cursor_image :: struct {
	width:     u32,
	height:    u32,
	hotspot_x: u32,
	hotspot_y: u32,
	delay:     u32,
}

foreign import wl_cursor_lib "libwayland-cursor.so.0"

@(default_calling_convention = "c")
foreign wl_cursor_lib {
	wl_cursor_theme_load :: proc(icon_theme: cstring, size: i32, shm: ^wl_shm) -> ^wl_cursor_theme ---
	wl_cursor_theme_get_cursor :: proc(theme: ^wl_cursor_theme, name: cstring) -> ^wl_cursor ---
	wl_cursor_image_get_buffer :: proc(image: ^wl_cursor_image) -> ^wl_buffer ---
	wl_cursor_frame :: proc(cursor: ^wl_cursor, time: u32) -> c.int ---
	wl_cursor_theme_destroy :: proc(theme: ^wl_cursor_theme) ---
}

// cursor_shape_v1_for maps ui.Cursor_Shape ordinals to
// wp_cursor_shape_device_v1.shape values (cursor-shape-v1.xml).
// Shape 9 (None) is hidden via wl_pointer.set_cursor(nil) instead.
cursor_shape_v1_for :: proc(shape: u8) -> u32 {
	// 0 Arrow, 1 Text, 2 Hand, 3 Grab, 4 Grabbing, 5 EW, 6 NS, 7 NESW, 8 NWSE, 9 None
	switch shape {
	case 1: return 9  // text
	case 2: return 4  // pointer
	case 3: return 16 // grab
	case 4: return 17 // grabbing
	case 5: return 26 // ew_resize
	case 6: return 27 // ns_resize
	case 7: return 28 // nesw_resize
	case 8: return 29 // nwse_resize
	case 9: return 1  // hidden by the caller; default shape value is valid
	case: return 1    // default
	}
}

// cursor_names_for returns the ordered theme-name fallbacks for a
// ui.Cursor_Shape ordinal: standard freedesktop/CSS names first, X11
// legacy aliases second. Adwaita ships "text"/"pointer"/"default" and
// has no "ibeam".
// (Platform-local ints mirror ui.Cursor_Shape order deliberately.)
cursor_names_for :: proc(shape: u8) -> (names: [3]cstring, count: int) {
	// 0 Arrow, 1 Text, 2 Hand, 3 Grab, 4 Grabbing, 5 EW, 6 NS, 7 NESW, 8 NWSE, 9 None
	switch shape {
	case 1: return {"text", "xterm", "ibeam"}, 3
	case 2: return {"pointer", "hand2", "hand1"}, 3
	case 3: return {"grab", "openhand", "hand1"}, 3
	case 4: return {"grabbing", "closedhand", "hand2"}, 3
	case 5: return {"ew-resize", "sb_h_double_arrow", "h_double_arrow"}, 3
	case 6: return {"ns-resize", "sb_v_double_arrow", "v_double_arrow"}, 3
	case 7: return {"nesw-resize", "fd_double_arrow", "top_right_corner"}, 3
	case 8: return {"nwse-resize", "bd_double_arrow", "top_left_corner"}, 3
	case: return {"default", "left_ptr", nil}, 2
	}
}

// cursor_name_for maps ui.Cursor_Shape ordinals to the primary theme name.
cursor_name_for :: proc(shape: u8) -> cstring {
	names, _ := cursor_names_for(shape)
	return names[0]
}

// cursor_buffer_scale picks the integer cursor buffer scale for a
// pointer surface scale (fractional, 0 = unknown) and the output scale.
cursor_buffer_scale :: proc(pointer_scale_f32: f32, output_scale: i32) -> i32 {
	out := max(output_scale, 1)
	if pointer_scale_f32 <= 0 {
		return out
	}
	s := i32(math.ceil(pointer_scale_f32))
	return max(max(s, out), 1)
}

// cursor_hotspot_scaled converts a buffer-pixel hotspot into surface-local
// logical coordinates for wl_pointer.set_cursor.
cursor_hotspot_scaled :: proc(hotspot: u32, scale: i32) -> i32 {
	if scale <= 0 { return i32(hotspot) }
	return i32(hotspot) / scale
}

// cursor_shape_setup creates the per-pointer cursor-shape device once the
// manager and pointer exist. Idempotent.
cursor_shape_setup :: proc(disp: ^Display) {
	if disp == nil { return }
	if disp.cursor_shape_dev == nil && disp.cursor_shape_mgr != nil && disp.pointer != nil {
		disp.cursor_shape_dev = wp_cursor_shape_manager_v1_get_pointer(disp.cursor_shape_mgr, disp.pointer)
	}
}

// apply_cursor sets the pointer cursor for `shape` (ui.Cursor_Shape
// ordinal). No-op when pointer or fallback theme is unavailable. Shape 9
// (None) hides the cursor. Clears Display.cursor_dirty and records the
// applied shape either way so the shell doesn't retry a cosmetic failure.
apply_cursor :: proc(disp: ^Display, shape: u8) {
	context = runtime.default_context()
	if disp == nil || disp.pointer == nil { return }
	disp.cursor_dirty = false
	disp.cursor_shape = shape
	if shape == 9 {
		wl_pointer_set_cursor(disp.pointer, disp.ptr_enter_serial, nil, 0, 0)
		return
	}
	if disp.cursor_shape_dev != nil {
		wp_cursor_shape_device_v1_set_shape(disp.cursor_shape_dev, disp.ptr_enter_serial, cursor_shape_v1_for(shape))
		return
	}
	if disp.shm == nil || disp.compositor == nil { return }
	ptr_scale := f32(disp.output_scale)
	if disp.pointer_focus != nil { ptr_scale = scale_f32(disp.pointer_focus) }
	scale := cursor_buffer_scale(ptr_scale, disp.output_scale)
	if disp.cursor_theme == nil || disp.cursor_theme_scale != scale {
		if disp.cursor_theme != nil {
			wl_cursor_theme_destroy(disp.cursor_theme)
			disp.cursor_theme = nil
		}
		disp.cursor_theme = wl_cursor_theme_load(nil, 24 * scale, disp.shm)
		if disp.cursor_theme == nil { return }
		disp.cursor_theme_scale = scale
	}
	names, count := cursor_names_for(shape)
	cur: ^wl_cursor = nil
	for i in 0..<count {
		cur = wl_cursor_theme_get_cursor(disp.cursor_theme, names[i])
		if cur != nil { break }
	}
	if cur == nil {
		cur = wl_cursor_theme_get_cursor(disp.cursor_theme, "default")
	}
	if cur == nil {
		cur = wl_cursor_theme_get_cursor(disp.cursor_theme, "left_ptr")
	}
	if cur == nil { return }
	frame := wl_cursor_frame(cur, 0)
	if frame < 0 || u32(frame) >= cur.image_count { return }
	img := cur.images[frame]
	if img == nil { return }
	buf := wl_cursor_image_get_buffer(img)
	if buf == nil { return }
	if disp.cursor_surface == nil {
		disp.cursor_surface = wl_compositor_create_surface(disp.compositor)
		if disp.cursor_surface == nil { return }
	}
	wl_surface_set_buffer_scale(disp.cursor_surface, scale)
	wl_surface_attach(disp.cursor_surface, buf, 0, 0)
	wl_surface_damage_buffer(disp.cursor_surface, 0, 0, i32(img.width), i32(img.height))
	wl_surface_commit(disp.cursor_surface)
	wl_pointer_set_cursor(disp.pointer, disp.ptr_enter_serial, disp.cursor_surface, cursor_hotspot_scaled(img.hotspot_x, scale), cursor_hotspot_scaled(img.hotspot_y, scale))
}

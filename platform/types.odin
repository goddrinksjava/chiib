package platform

// OS-neutral windowing, surface, input-vocabulary, and inset types shared
// by the shell, Vulkan backend, and OS platform packages. Pure safe Odin:
// no foreign declarations and no subpackage imports.

// Surface_Backend names the native windowing system behind a Native_Surface.
Surface_Backend :: enum u8 { None, Wayland, Android, Win32 }

// Native_Surface carries opaque platform handles for Vulkan surface creation.
// `display` is the wl_display on Wayland and nil on Android; `surface` is the
// wl_surface on Wayland or ANativeWindow on Android. The handles are borrowed
// and invalid after the owning window or subsurface is destroyed.
Native_Surface :: struct {
	backend: Surface_Backend,
	display: rawptr,
	surface: rawptr,
	// translucent reports that the native window's buffer format carries
	// per-pixel alpha (e.g. Android PixelFormat.TRANSLUCENT -> RGBA_8888).
	translucent: bool,
}

// Subsurface_Input_Mode selects whether a child surface receives OS input
// itself or passes it through to the parent window.
Subsurface_Input_Mode :: enum u8 {
	Pass_Through,
	Native,
}

// Subsurface_Error is the typed result of subsurface creation.
Subsurface_Error :: enum u8 { None, Unsupported, No_Alpha, Surface_Failed }

// Window_Backdrop names the window background treatment requested or applied.
Window_Backdrop :: enum u8 { Opaque, Transparent, Blur, Mica, Mica_Alt }

// Pointer_Kind distinguishes mouse, touch, and stylus input.
Pointer_Kind :: enum u8 { Mouse, Touch, Pen }

// Ime_Action names the software-keyboard action button edge.
Ime_Action :: enum u8 { None, Done, Go, Search, Send, Next }

// Safe_Insets is the OS-reserved content inset in physical pixels: status
// bars, cutouts, navigation bars, and the live IME region.
Safe_Insets :: struct {
	top:    f32,
	right:  f32,
	bottom: f32,
	left:   f32,
}

// Subsurface_Sync_Hooks is the narrow platform seam used by the Vulkan child
// surface target without importing an OS backend. Hooks are all optional;
// nil means the target treats the child as mapped and performs no geometry
// locking or viewport reset. `reset_viewport_source` runs with the geometry
// lock held and updates the platform's cached buffer extent.
Subsurface_Sync_Hooks :: struct {
	user:                  rawptr,
	is_mapped:             proc(user: rawptr) -> bool,
	lock_geom:             proc(user: rawptr),
	unlock_geom:           proc(user: rawptr),
	reset_viewport_source: proc(user: rawptr, w, h: i32),
	on_present_committed:  proc(user: rawptr),
}

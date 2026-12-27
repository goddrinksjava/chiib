package wayland

// Window-level backdrop (plan §7): ext-background-effect-v1 only.
// No legacy org_kde_kwin_blur_manager fallback. Optional globals
// degrade through typed capabilities; window_set_backdrop reports the
// effective applied mode.

import "base:runtime"
import "core:math"
import ui "chiib:ui"
import plat "chiib:platform"

EXT_BG_CAP_BLUR :: u32(1 << 0)

// Window_Backdrop names the window background treatment requested or
// effectively applied. Mica/Mica_Alt are Windows-only materials here and
// degrade to Blur (when supported) or Opaque on Wayland.
Window_Backdrop :: plat.Window_Backdrop

// Window_Backdrop_Desc requests a backdrop kind and, for blur, the
// surface-local regions to blur (empty = whole surface). Rect
// coordinates are surface-local logical units.
Window_Backdrop_Desc :: struct {
	kind:    Window_Backdrop,
	regions: []ui.Rect,
}

on_bg_capabilities :: proc "c" (data: rawptr, mgr: ^ext_background_effect_manager_v1, flags: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp != nil {
		disp.bg_effect_caps = flags
	}
}

bg_manager_listener := Background_Effect_Manager_Listener{on_bg_capabilities}

// window_backdrop_capabilities reports the backdrop modes this window
// can apply: Opaque and Transparent always; Blur when the compositor
// advertises ext-background-effect-v1 blur.
window_backdrop_capabilities :: proc(win: ^Window) -> bit_set[Window_Backdrop] {
	caps: bit_set[Window_Backdrop] = {.Opaque, .Transparent}
	if win != nil && win.disp != nil && win.disp.bg_effect_mgr != nil &&
		(win.disp.bg_effect_caps & EXT_BG_CAP_BLUR) != 0 {
		caps += {.Blur}
	}
	return caps
}

// window_set_backdrop applies the requested backdrop and returns the
// effective mode: Mica/Mica_Alt degrade to Blur (if supported) else
// Opaque; Blur degrades to Transparent when unsupported. The blur
// region and opaque-region state are committed with the next surface
// commit (marshal_pending_geometry).
window_set_backdrop :: proc(win: ^Window, desc: Window_Backdrop_Desc) -> Window_Backdrop {
	if win == nil { return .Opaque }
	caps := window_backdrop_capabilities(win)
	effective := desc.kind
	#partial switch desc.kind {
	case .Mica, .Mica_Alt:
		effective = .Blur in caps ? .Blur : .Opaque
	case .Blur:
		if .Blur not_in caps { effective = .Transparent }
	}
	win.backdrop_effective = effective
	win.opaque_dirty = true

	if effective == .Blur {
		if win.bg_effect == nil && win.disp.bg_effect_mgr != nil {
			win.bg_effect = ext_background_effect_manager_v1_get_background_effect(win.disp.bg_effect_mgr, win.surface)
		}
		if win.bg_effect != nil {
			if len(desc.regions) == 0 {
				ext_background_effect_surface_v1_set_blur_region(win.bg_effect, nil)
			} else if win.disp.compositor != nil {
				region := wl_compositor_create_region(win.disp.compositor)
				if region != nil {
					for r in desc.regions {
						wl_region_add(region, i32(r.x), i32(r.y), i32(r.w), i32(r.h))
					}
					// set_blur_region has copy semantics: destroy immediately
					ext_background_effect_surface_v1_set_blur_region(win.bg_effect, region)
					wl_region_destroy(region)
				}
			}
		}
	} else if win.bg_effect != nil {
		ext_background_effect_surface_v1_set_blur_region(win.bg_effect, nil)
		ext_background_effect_surface_v1_destroy(win.bg_effect)
		win.bg_effect = nil
	}
	return effective
}

// backdrop_marshal_pending flushes pending opaque-region state right
// before the commit that presents a buffer: full-surface opaque region
// when the effective backdrop is Opaque, empty (nil) otherwise.
backdrop_marshal_pending :: proc(win: ^Window) {
	if win == nil || !win.opaque_dirty { return }
	win.opaque_dirty = false
	if win.surface == nil || win.disp == nil || win.disp.compositor == nil { return }
	if win.backdrop_effective == .Opaque {
		region := wl_compositor_create_region(win.disp.compositor)
		if region != nil {
			wl_region_add(region, 0, 0, win.w, win.h)
			for hole in win.opaque_holes {
				wl_region_subtract(region, hole[0], hole[1], hole[2], hole[3])
			}
			wl_surface_set_opaque_region(win.surface, region)
			wl_region_destroy(region)
		}
	} else {
		wl_surface_set_opaque_region(win.surface, nil)
	}
}

backdrop_window_cleanup :: proc(win: ^Window) {
	if win != nil && win.bg_effect != nil {
		ext_background_effect_surface_v1_destroy(win.bg_effect)
		win.bg_effect = nil
	}
}

// window_set_opaque_holes replaces the window's cached underlay hole
// rects (surface-local logical coordinates). Marks the opaque region
// dirty only when the rects actually changed; capacity is retained so
// steady-state calls allocate nothing.
window_set_opaque_holes :: proc(win: ^Window, holes: [][4]i32) {
	if win == nil { return }
	same := len(win.opaque_holes) == len(holes)
	if same {
		for i in 0..<len(holes) {
			if win.opaque_holes[i] != holes[i] {
				same = false
				break
			}
		}
	}
	if same { return }
	resize(&win.opaque_holes, len(holes))
	for i in 0..<len(holes) { win.opaque_holes[i] = holes[i] }
	win.opaque_dirty = true
}

// opaque_hole_to_logical converts one physical-pixel underlay hole rect
// (x, y, w, h) into surface-local logical coordinates. Bounds round
// outward (floor origin, ceil far edge) so no physical pixel of the hole
// is left inside the opaque region at fractional scales.
opaque_hole_to_logical :: proc(rect: [4]f32, scale: f32) -> [4]i32 {
	s := scale
	if !(s > 0) || s != s { s = 1 }
	x0 := i32(math.floor_f32(rect[0] / s))
	y0 := i32(math.floor_f32(rect[1] / s))
	x1 := i32(math.ceil_f32((rect[0] + rect[2]) / s))
	y1 := i32(math.ceil_f32((rect[1] + rect[3]) / s))
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

package wayland

// Composited child surfaces (wl_subcompositor / wl_subsurface) with
// wp_viewporter cropping and fractional-scale alignment. INVARIANT:
// all Wayland proxy traffic stays in this platform module; subsurface
// geometry mutations are serialized by geom_mutex and coordinated with
// the parent frame commit through the desync<->sync handshake.

import "core:math"
import "core:sync"
import r "chiib:render"
import plat "chiib:platform"

// Subsurface_Input_Mode selects whether the child surface receives OS
// input itself or passes it through to the parent window.
Subsurface_Input_Mode :: plat.Subsurface_Input_Mode

// Subsurface_Error is the typed result of subsurface creation.
Subsurface_Error :: plat.Subsurface_Error

// Subsurface is one composited child surface attached to a Window.
Subsurface :: struct {
	parent:        ^Window,
	surface:       ^wl_surface,
	subsurface:    ^wl_subsurface,
	viewport:      ^wp_viewport,
	input_mode:    Subsurface_Input_Mode,
	opaque:        bool,
	mapped:        bool, // atomic; read by producer threads via sub_is_mapped
	geom_mutex:    sync.Mutex,
	pos_x, pos_y:  i32,
	dst_w, dst_h:  i32,
	src_x, src_y:  f32,
	src_w, src_h:  f32,
	src_active:    bool,
	layer:         r.Subsurface_Layer,
	z_order:       i32,
	buf_w, buf_h:  i32,
	visible:       bool,
	geom_sync_active: bool,
}

// Subsurface_Viewport is the pure viewport/placement result for one
// subsurface update (logical logical dest rect + physical buffer source).
Subsurface_Viewport :: struct {
	pos_x, pos_y: i32,
	dst_w, dst_h: i32,
	src_x, src_y: f32,
	src_w, src_h: f32,
	src_active:   bool,
	visible:      bool,
}

@(private = "file")
round_i32 :: proc(v: f32) -> i32 {
	if v >= 0 { return i32(math.floor_f32(v + 0.5)) }
	return i32(math.ceil_f32(v - 0.5))
}

// subsurface_compute_viewport intersects content_rect and clip_rect
// (physical pixels), maps the visible region to integer surface-local
// logical coordinates, and derives the wp_viewport source rectangle in
// buffer pixels strictly clamped to [0, buf_w] x [0, buf_h].
// Underlays expand outward via floor/ceil at fractional scales so any
// sub-logical-pixel fringe stays behind opaque surrounding UI.
subsurface_compute_viewport :: proc(content_rect, clip_rect: [4]f32, scale: f32, buf_w, buf_h: i32, is_underlay: bool) -> Subsurface_Viewport {
	out: Subsurface_Viewport
	s := scale
	if !(s > 0) || s != s { s = 1 }
	cw := content_rect[2]
	ch := content_rect[3]
	if !(cw > 0) || !(ch > 0) { return out }
	x0 := max(content_rect[0], clip_rect[0])
	y0 := max(content_rect[1], clip_rect[1])
	x1 := min(content_rect[0] + cw, clip_rect[0] + clip_rect[2])
	y1 := min(content_rect[1] + ch, clip_rect[1] + clip_rect[3])
	if !(x1 > x0) || !(y1 > y0) { return out }

	lx0, ly0, lx1, ly1: i32
	if is_underlay {
		lx0 = i32(math.floor_f32(x0 / s))
		ly0 = i32(math.floor_f32(y0 / s))
		lx1 = i32(math.ceil_f32(x1 / s))
		ly1 = i32(math.ceil_f32(y1 / s))
	} else {
		lx0 = round_i32(x0 / s)
		ly0 = round_i32(y0 / s)
		lx1 = round_i32(x1 / s)
		ly1 = round_i32(y1 / s)
		if lx1 <= lx0 { lx1 = lx0 + 1 }
		if ly1 <= ly0 { ly1 = ly0 + 1 }
	}
	out.pos_x = lx0
	out.pos_y = ly0
	out.dst_w = lx1 - lx0
	out.dst_h = ly1 - ly0
	out.visible = true
	if buf_w <= 0 || buf_h <= 0 {
		out.src_active = false
		return out
	}
	bx := f32(buf_w) / cw
	by := f32(buf_h) / ch
	phy_x0 := f32(lx0) * s
	phy_y0 := f32(ly0) * s
	phy_x1 := f32(lx1) * s
	phy_y1 := f32(ly1) * s
	sx := (phy_x0 - content_rect[0]) * bx
	sy := (phy_y0 - content_rect[1]) * by
	sw := (phy_x1 - phy_x0) * bx
	sh := (phy_y1 - phy_y0) * by
	sx0 := clamp(sx, 0, f32(buf_w))
	sy0 := clamp(sy, 0, f32(buf_h))
	sx1 := clamp(sx + sw, 0, f32(buf_w))
	sy1 := clamp(sy + sh, 0, f32(buf_h))
	if sx1 <= sx0 || sy1 <= sy0 {
		out.src_active = false
		return out
	}
	full := abs(sx0) < 0.001 && abs(sy0) < 0.001 &&
		abs((sx1 - sx0) - f32(buf_w)) < 0.001 && abs((sy1 - sy0) - f32(buf_h)) < 0.001
	if full {
		out.src_active = false
		return out
	}
	out.src_active = true
	out.src_x = sx0
	out.src_y = sy0
	out.src_w = sx1 - sx0
	out.src_h = sy1 - sy0
	return out
}

// sub_is_mapped reports whether the subsurface is currently visible to
// the compositor; safe to call from producer threads.
sub_is_mapped :: proc(sub: ^Subsurface) -> bool {
	if sub == nil { return false }
	return sync.atomic_load(&sub.mapped)
}

// subsurface_set_mapped atomically updates the mapped flag used by
// producer threads to skip presenting while hidden/tearing down.
subsurface_set_mapped :: proc(sub: ^Subsurface, mapped: bool) {
	if sub == nil { return }
	sync.atomic_store(&sub.mapped, mapped)
}

// subsurface_create creates a child surface under win with the requested
// input mode. Returns .Unsupported when wl_subcompositor or
// wp_viewporter is absent.
subsurface_create :: proc(win: ^Window, input_mode := Subsurface_Input_Mode.Pass_Through, opaque := true) -> (^Subsurface, Subsurface_Error) {
	if win == nil || win.disp == nil || win.surface == nil { return nil, .Surface_Failed }
	disp := win.disp
	if disp.subcompositor == nil || disp.viewporter == nil || disp.compositor == nil {
		return nil, .Unsupported
	}
	surface := wl_compositor_create_surface(disp.compositor)
	if surface == nil { return nil, .Surface_Failed }
	subsurface := wl_subcompositor_get_subsurface(disp.subcompositor, surface, win.surface)
	if subsurface == nil {
		wl_surface_destroy(surface)
		return nil, .Surface_Failed
	}
	viewport := wp_viewporter_get_viewport(disp.viewporter, surface)
	sub := new(Subsurface, disp.allocator)
	sub.parent = win
	sub.surface = surface
	sub.subsurface = subsurface
	sub.viewport = viewport
	sub.input_mode = input_mode
	sub.opaque = opaque
	sub.mapped = false
	if input_mode == .Pass_Through && disp.compositor != nil {
		region := wl_compositor_create_region(disp.compositor)
		if region != nil {
			wl_surface_set_input_region(surface, region)
			wl_region_destroy(region)
		}
	}
	wl_subsurface_set_desync(subsurface)
	return sub, .None
}

// subsurface_reset_viewport_source resets wp_viewport source to the
// unset (-1,-1,-1,-1) sentinel and clears cached source state.
// Caller must hold sub.geom_mutex; used before presenting a resized
// swapchain buffer so stale set_source cannot trigger OUT_OF_BUFFER.
subsurface_reset_viewport_source :: proc(sub: ^Subsurface) {
	if sub == nil { return }
	sub.src_active = false
	sub.src_x = 0; sub.src_y = 0; sub.src_w = 0; sub.src_h = 0
	if sub.viewport != nil {
		wp_viewport_set_source(sub.viewport, wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0))
	}
}

@(private = "file")
subsurface_send_opaque_region :: proc(sub: ^Subsurface, visible: bool) {
	if sub.surface == nil || sub.parent == nil || sub.parent.disp == nil { return }
	if sub.opaque && visible && sub.buf_w > 0 && sub.buf_h > 0 && sub.parent.disp.compositor != nil {
		region := wl_compositor_create_region(sub.parent.disp.compositor)
		if region != nil {
			wl_region_add(region, 0, 0, sub.buf_w, sub.buf_h)
			wl_surface_set_opaque_region(sub.surface, region)
			wl_region_destroy(region)
		}
	} else {
		wl_surface_set_opaque_region(sub.surface, nil)
	}
}

@(private = "file")
subsurface_normalize_hidden :: proc(vp: ^Subsurface_Viewport, visible: bool) {
	if !visible || !vp.visible {
		vp.visible = false
		vp.pos_x = 0; vp.pos_y = 0
		vp.dst_w = 0; vp.dst_h = 0
		vp.src_active = false
		vp.src_x = 0; vp.src_y = 0; vp.src_w = 0; vp.src_h = 0
	}
}

// subsurface_apply_placement sends the cached-field diffs to Wayland
// assuming geom_mutex is held and the sync state has been requested.
// Returns true when any of (pos, dst, src, layer, z_order, visible)
// changed and requests were issued.
subsurface_apply_placement :: proc(sub: ^Subsurface, content_rect, clip_rect: [4]f32, scale: f32, layer: r.Subsurface_Layer, z_order: i32, visible: bool) -> bool {
	if sub == nil { return false }
	vp := subsurface_compute_viewport(content_rect, clip_rect, scale, sub.buf_w, sub.buf_h, layer == .Underlay)
	subsurface_normalize_hidden(&vp, visible)
	changed := sub.pos_x != vp.pos_x || sub.pos_y != vp.pos_y ||
		sub.dst_w != vp.dst_w || sub.dst_h != vp.dst_h ||
		sub.src_active != vp.src_active ||
		sub.src_x != vp.src_x || sub.src_y != vp.src_y ||
		sub.src_w != vp.src_w || sub.src_h != vp.src_h ||
		sub.layer != layer || sub.z_order != z_order ||
		sub.visible != visible
	if !changed { return false }
	if sub.parent != nil && sub.parent.surface != nil && sub.subsurface != nil {
		if layer == .Underlay {
			wl_subsurface_place_below(sub.subsurface, sub.parent.surface)
		} else {
			wl_subsurface_place_above(sub.subsurface, sub.parent.surface)
		}
		if vp.visible {
			wl_subsurface_set_position(sub.subsurface, vp.pos_x, vp.pos_y)
		}
	}
	if sub.viewport != nil && vp.visible {
		if vp.dst_w > 0 && vp.dst_h > 0 {
			wp_viewport_set_destination(sub.viewport, vp.dst_w, vp.dst_h)
		}
		if vp.src_active && vp.src_w > 0 && vp.src_h > 0 {
			wp_viewport_set_source(sub.viewport,
				wl_fixed_from_double(f64(vp.src_x)), wl_fixed_from_double(f64(vp.src_y)),
				wl_fixed_from_double(f64(vp.src_w)), wl_fixed_from_double(f64(vp.src_h)))
		} else {
			wp_viewport_set_source(sub.viewport, wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0))
		}
	} else if sub.viewport != nil && !vp.visible {
		wp_viewport_set_source(sub.viewport, wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0), wl_fixed_from_double(-1.0))
	}
	subsurface_send_opaque_region(sub, vp.visible)
	if vp.visible {
		sync.atomic_store(&sub.mapped, true)
	} else {
		sync.atomic_store(&sub.mapped, false)
		if sub.surface != nil {
			wl_surface_attach(sub.surface, nil, 0, 0)
		}
	}
	sub.pos_x = vp.pos_x; sub.pos_y = vp.pos_y
	sub.dst_w = vp.dst_w; sub.dst_h = vp.dst_h
	sub.src_active = vp.src_active
	sub.src_x = vp.src_x; sub.src_y = vp.src_y
	sub.src_w = vp.src_w; sub.src_h = vp.src_h
	sub.layer = layer
	sub.z_order = z_order
	sub.visible = vp.visible
	return true
}

// subsurface_begin_geom_sync computes and applies one placement during
// the parent frame commit. When geometry changed it locks geom_mutex,
// switches the subsurface to sync, applies Wayland requests, commits
// the child surface, and keeps geom_mutex locked until
// subsurface_end_geom_sync. Returns false (and locks nothing) when the
// placement is unchanged.
subsurface_begin_geom_sync :: proc(sub: ^Subsurface, content_rect, clip_rect: [4]f32, scale: f32, layer: r.Subsurface_Layer, z_order: i32, visible: bool) -> bool {
	if sub == nil { return false }
	sync.mutex_lock(&sub.geom_mutex)
	vp := subsurface_compute_viewport(content_rect, clip_rect, scale, sub.buf_w, sub.buf_h, layer == .Underlay)
	subsurface_normalize_hidden(&vp, visible)
	changed := sub.pos_x != vp.pos_x || sub.pos_y != vp.pos_y ||
		sub.dst_w != vp.dst_w || sub.dst_h != vp.dst_h ||
		sub.src_active != vp.src_active ||
		sub.src_x != vp.src_x || sub.src_y != vp.src_y ||
		sub.src_w != vp.src_w || sub.src_h != vp.src_h ||
		sub.layer != layer || sub.z_order != z_order ||
		sub.visible != visible
	if !changed {
		sync.mutex_unlock(&sub.geom_mutex)
		return false
	}
	if sub.subsurface != nil { wl_subsurface_set_sync(sub.subsurface) }
	_ = subsurface_apply_placement(sub, content_rect, clip_rect, scale, layer, z_order, visible)
	if sub.surface != nil { wl_surface_commit(sub.surface) }
	sub.geom_sync_active = true
	return true
}

// subsurface_end_geom_sync switches a synchronized subsurface back to
// desync and releases geom_mutex. No-op if begin did not take the lock.
subsurface_end_geom_sync :: proc(sub: ^Subsurface) {
	if sub == nil || !sub.geom_sync_active { return }
	sub.geom_sync_active = false
	if sub.subsurface != nil { wl_subsurface_set_desync(sub.subsurface) }
	sync.mutex_unlock(&sub.geom_mutex)
}

// subsurface_destroy destroys the viewport, subsurface proxy and child
// surface. Must run after the Vulkan child target is detached and
// before the parent window is destroyed.
subsurface_destroy :: proc(sub: ^Subsurface) {
	if sub == nil { return }
	sync.atomic_store(&sub.mapped, false)
	if sub.viewport != nil { wp_viewport_destroy(sub.viewport); sub.viewport = nil }
	if sub.subsurface != nil { wl_subsurface_destroy(sub.subsurface); sub.subsurface = nil }
	if sub.surface != nil { wl_surface_destroy(sub.surface); sub.surface = nil }
	alloc := context.allocator
	if sub.parent != nil && sub.parent.disp != nil { alloc = sub.parent.disp.allocator }
	free(sub, alloc)
}

// subsurface_native_surface exposes the borrowed handles used by the
// Vulkan backend to create the child VkSurfaceKHR.
subsurface_native_surface :: proc(sub: ^Subsurface) -> plat.Native_Surface {
	if sub == nil || sub.parent == nil || sub.parent.disp == nil || sub.surface == nil { return {} }
	return plat.Native_Surface{backend = .Wayland, display = rawptr(sub.parent.disp.d), surface = rawptr(sub.surface)}
}

@(private = "file")
sub_hook_mapped :: proc(user: rawptr) -> bool {
	return sub_is_mapped(cast(^Subsurface)user)
}

@(private = "file")
sub_hook_lock :: proc(user: rawptr) {
	sub := cast(^Subsurface)user
	if sub != nil { sync.mutex_lock(&sub.geom_mutex) }
}

@(private = "file")
sub_hook_unlock :: proc(user: rawptr) {
	sub := cast(^Subsurface)user
	if sub != nil { sync.mutex_unlock(&sub.geom_mutex) }
}

@(private = "file")
sub_hook_reset_viewport :: proc(user: rawptr, w, h: i32) {
	sub := cast(^Subsurface)user
	if sub == nil { return }
	sub.buf_w = w
	sub.buf_h = h
	subsurface_reset_viewport_source(sub)
}

@(private = "file")
sub_hook_present_committed :: proc(user: rawptr) {
	_ = user
}

// subsurface_sync_hooks builds the platform-neutral hook table for one
// Wayland child surface (user points at the Subsurface).
subsurface_sync_hooks :: proc(sub: ^Subsurface) -> plat.Subsurface_Sync_Hooks {
	return plat.Subsurface_Sync_Hooks{
		user = rawptr(sub),
		is_mapped = sub_hook_mapped,
		lock_geom = sub_hook_lock,
		unlock_geom = sub_hook_unlock,
		reset_viewport_source = sub_hook_reset_viewport,
		on_present_committed = sub_hook_present_committed,
	}
}

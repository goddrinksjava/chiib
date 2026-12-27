package androidhost

// Pure SurfaceControl geometry mapping for Android composited subsurfaces.
// Maps render.Subsurface_Placement logical physical coordinates plus the
// parent's Vulkan preTransform rotation into SurfaceFlinger coordinates:
// z-order (negative underlay, positive overlay), source crop in child
// buffer pixels, destination rect in parent buffer coordinates, and the
// child buffer transform that cancels the parent pre-rotation.

import r "chiib:render"

// Subsurface_Geom is one subsurfaces's SurfaceFlinger transaction state.
// Rects are {left, top, right, bottom}; transform matches
// ANativeWindowTransform (0 identity, 4 rot90, 3 rot180, 7 rot270).
Subsurface_Geom :: struct {
	visible:   bool,
	z_order:   i32,
	src:       [4]i32,
	dst:       [4]i32,
	transform: i32,
}

@(private = "file")
round_nearest_i32 :: proc(v: f32) -> i32 {
	if v >= 0 { return i32(v + 0.5) }
	return i32(v - 0.5)
}

// map_subsurface_geom computes transaction geometry for one placement.
// `pre_rot` is the parent target's clockwise pre-rotation index (0..3);
// logical_w/logical_h are the upright UI extent; buf_w/buf_h are the
// child buffer dimensions used for the source crop. Underlay z is
// -(1 + z_order); Overlay z is +(1 + z_order). The destination rect is
// inverse-mapped into parent buffer coordinates (the swapchain extent is
// transposed for 90/270) and the child buffer transform is the inverse
// rotation so video content stays upright after the parent pre-rotation.
map_subsurface_geom :: proc(
	p: r.Subsurface_Placement,
	pre_rot: u32,
	logical_w, logical_h: i32,
	buf_w, buf_h: i32,
) -> Subsurface_Geom {
	out: Subsurface_Geom
	z := p.z_order
	if p.layer == .Underlay {
		out.z_order = -(1 + z)
	} else {
		out.z_order = 1 + z
	}
	switch pre_rot & 3 {
	case 1: out.transform = 7 // ROTATE_270 cancels parent ROTATE_90
	case 2: out.transform = 3 // ROTATE_180
	case 3: out.transform = 4 // ROTATE_90 cancels parent ROTATE_270
	case: out.transform = 0
	}
	if !p.visible || logical_w <= 0 || logical_h <= 0 { return out }
	cx := p.content_rect[0]
	cy := p.content_rect[1]
	cw := p.content_rect[2]
	ch := p.content_rect[3]
	if !(cw > 0) || !(ch > 0) { return out }
	x0 := max(cx, p.clip_rect[0])
	y0 := max(cy, p.clip_rect[1])
	x1 := min(cx + cw, p.clip_rect[0] + p.clip_rect[2])
	y1 := min(cy + ch, p.clip_rect[1] + p.clip_rect[3])
	if !(x1 > x0) || !(y1 > y0) { return out }
	// Source crop in child buffer pixels.
	sx0 := clamp((x0 - cx) / cw, 0, 1) * f32(buf_w)
	sy0 := clamp((y0 - cy) / ch, 0, 1) * f32(buf_h)
	sx1 := clamp((x1 - cx) / cw, 0, 1) * f32(buf_w)
	sy1 := clamp((y1 - cy) / ch, 0, 1) * f32(buf_h)
	out.src = {round_nearest_i32(sx0), round_nearest_i32(sy0), round_nearest_i32(sx1), round_nearest_i32(sy1)}
	// Destination intersection in logical display coordinates.
	lx0 := round_nearest_i32(x0)
	ly0 := round_nearest_i32(y0)
	lx1 := round_nearest_i32(x1)
	ly1 := round_nearest_i32(y1)
	if lx1 <= lx0 { lx1 = lx0 + 1 }
	if ly1 <= ly0 { ly1 = ly0 + 1 }
	W := logical_w
	H := logical_h
	switch pre_rot & 3 {
	case 0:
		out.dst = {lx0, ly0, lx1, ly1}
	case 1:
		// logical -> parent buffer: (bx, by) = (H - y, x)
		out.dst = {H - ly1, lx0, H - ly0, lx1}
	case 2:
		out.dst = {W - lx1, H - ly1, W - lx0, H - ly0}
	case 3:
		// logical -> parent buffer: (bx, by) = (y, W - x)
		out.dst = {ly0, W - lx1, ly1, W - lx0}
	}
	out.visible = out.src[2] > out.src[0] && out.src[3] > out.src[1] &&
		out.dst[2] > out.dst[0] && out.dst[3] > out.dst[1]
	return out
}

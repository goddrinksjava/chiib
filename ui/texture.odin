package ui

// Texture declaration (plan §2.5/§5): textures are a primitive, drawn
// exactly like any other record — uploaded raster, SVG raster, canvas
// target, or video frame behind one handle. Fit is resolved CPU-side
// in the walk into the payload's src rect; backends never re-fit.
//
// The {idx, gen} handle resolves in the shell's texture registry
// (slice 4); until then the app passes the natural size explicitly
// (stored in the extra) so fit math is exercised identically. A stale
// generation draws nothing and asserts in dev (§5).

import r "chiib:render"

Texture_Fit :: enum u8 { Fit, Native, Stretch }

// Texture_Id is the opaque wire handle for a registered texture: idx
// indexes the host registry, gen is the generation stamp (stale handles
// draw nothing).
Texture_Id :: struct {
	idx: u32,
	gen: u32,
}

// Texture_Params: tint (straight linear multiplier), fit, sampling.
Texture_Params :: struct {
	tint:    r.Color, // zero = transparent; start from texture_params_default()
	fit:     Texture_Fit,
	filter:  r.Filter_Mode,
	address: r.Address_Mode,
}

// texture_params_default returns the identity look (white tint).
texture_params_default :: proc() -> Texture_Params {
	return {tint = {1, 1, 1, 1}}
}

// texture declares a textured leaf. nat_w/nat_h are the texture's
// natural pixel size (registry resolution replaces this at slice 4).
// gen must match the registry generation for idx; mismatch at walk
// draws nothing (counted via backend tex_miss).
texture :: proc(ctx: ^Context, o: Options, idx: u32, gen: u32, nat_w, nat_h: Px, p: Texture_Params = {tint = {1, 1, 1, 1}}, loc := #caller_location) -> i32 {
	node := make_box(ctx, o, loc)
	if node < 0 { return node }
	t := cur_tree(ctx)
	extra_idx := i32(len(t.extras))
	entry := Extra_Entry{node = node, kind = .Texture}
	entry.data = Texture_Extra{
		idx = idx,
		gen = gen,
		tint = {p.tint.r, p.tint.g, p.tint.b, p.tint.a},
		packed = texture_pack(p),
		nat_w = nat_w,
		nat_h = nat_h,
	}
	append(&t.extras, entry)
	t.nodes[node].extra_idx = extra_idx
	return node
}

texture_pack :: proc(p: Texture_Params) -> u32 {
	// bits 0-1 fit, 2-3 filter, 4-5 address
	return u32(p.fit) | u32(p.filter) << 2 | u32(p.address) << 4
}

// texture_fit_rect resolves (dst_inset, src) for a fit mode given the
// node rect and natural size. Pure; unit-tested directly.
texture_fit_rect :: proc(dst: Rect, nat_w, nat_h: Px, fit: Texture_Fit) -> (Rect, Rect) {
	src := Rect{0, 0, nat_w, nat_h}
	if dst.w <= 0 || dst.h <= 0 {
		return {dst.x, dst.y, 0, 0}, src
	}
	switch fit {
	case .Stretch:
		return dst, src
	case .Native:
		// centered at natural size, clamped to box bounds with centered UV crop
		// so native images never spill past sibling UI without an explicit clip.
		if nat_w <= 0 || nat_h <= 0 { return {dst.x, dst.y, 0, 0}, src }
		w := min(nat_w, dst.w)
		h := min(nat_h, dst.h)
		dst_out := Rect{dst.x + (dst.w - w) / 2, dst.y + (dst.h - h) / 2, w, h}
		src_out := Rect{(nat_w - w) / 2, (nat_h - h) / 2, w, h}
		return dst_out, src_out
	case .Fit:
		// aspect-preserving contain, centered; letterbox stays empty
		if nat_w <= 0 || nat_h <= 0 { return {dst.x, dst.y, 0, 0}, src }
		sx := dst.w / nat_w
		sy := dst.h / nat_h
		s := min(sx, sy)
		w := nat_w * s
		h := nat_h * s
		return {dst.x + (dst.w - w) / 2, dst.y + (dst.h - h) / 2, w, h}, src
	}
	return dst, src
}

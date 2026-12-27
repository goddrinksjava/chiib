package software

// CPU rasterizer over render.Cmd (plan §8, slice 3b seam probe).
//
// The pixmap stores PREMULTIPLIED scene-linear f32 RGBA — the same
// values the GPU scene target holds (minus half quantization, which
// is a backend-internal precision choice, never a wire difference).
// Blends operate in premultiplied linear per §5/§8:
//
//	Over:         src is straight alpha; effective premult = C.rgb*C.a*k
//	Premult_Over: src rgb is already premultiplied; coverage k only
//	Additive:     dst += src_premult*k (alpha adds too)
//	Copy:         out = mix(dst, src_premult, k) — coverage as mask
//
// Coverage k is analytic by default (rect SDF, path scan area, glyph
// alpha, image bilinear); `.aliased` records use pixel-center tests.
//
// Layers: a record whose layer exceeds the current stack depth pushes
// a transparent pixmap; a smaller layer pops and composites down with
// Over. The stack is external scratch (Backend-owned, capacity kept).
//
// Failure policy: malformed records (payload/clip/tex indices out of
// range, unknown tags) are skipped and counted in Backend.errors —
// the backend never crashes the host on wire data (resource/bug
// containment, §8 slot contract: rasterization is synchronous).

import "base:intrinsics"
import "core:mem"
import "core:simd"
import r "chiib:render"
import img "chiib:images"

@(private = "package")
F32x4 :: #simd[4]f32

@(private = "package")
load_f32x4 :: #force_inline proc(px: []f32, di: int) -> F32x4 {
	return intrinsics.unaligned_load(cast(^F32x4)&px[di])
}

@(private = "package")
store_f32x4 :: #force_inline proc(px: []f32, di: int, v: F32x4) {
	intrinsics.unaligned_store(cast(^F32x4)&px[di], v)
}

// Tex_Resolver resolves a wire texture handle to its converted mip
// chain. Returns nil for stale/unknown handles (record then draws
// nothing — §5 generation discipline). Host (shell) supplies it.
Tex_Resolver :: proc(idx: u32, gen: u32, user: rawptr) -> ^img.Mip_Chain

// Glyph_Atlas is the text cache's RAM planes (host passes pointers;
// planes are stable across frames once allocated).
Glyph_Atlas :: struct {
	alpha:  []u8, // R8 coverage, atlas_w stride
	color:  []u8, // RGBA8 (straight) for color glyphs; may be nil
	w, h:   i32,
}

Backend :: struct {
	allocator: mem.Allocator,
	// layer stack scratch: pixmaps pushed/popped during render
	layers:     [dynamic]Pixmap,
	clip_cache: [dynamic]Clip_Compiled, // flushed per render (gen resets per frame)
	dirty:                   r.Dirty_Grid,
	hash_skip_disabled:      bool,
	partial_redraw_disabled: bool,
	frames_skipped:          u64,
	frames_partial:          u64,
	frames_full:             u64,
	clear_color:             r.Color,
	scissor_active:          bool,
	scissor:                 [4]i32, // [x0, y0, x1, y1]
	errors:    u64, // malformed records skipped (counted, §8)
	tex_miss:  u64, // records with unresolvable texture handles
	clip_miss: u64, // records with out-of-range clip indices
	custom_skipped: u64, // GPU-only custom shader records skipped (capability gate)
	// Cached 256-entry glyph contrast LUT for the last monochrome text color.
	glyph_lut_valid: bool,
	glyph_lut_color: r.Color,
	glyph_lut:       [256]f32,
}

// Pixmap is one premultiplied-linear RGBA f32 surface.
Pixmap :: struct {
	w, h: i32,
	px:   []f32, // w*h*4, premultiplied linear
}

pixmap_new :: proc(b: ^Backend, w, h: i32) -> Pixmap {
	assert(w > 0 && h > 0, "pixmap dims must be positive")
	return Pixmap{w = w, h = h, px = make([]f32, int(w) * int(h) * 4, b.allocator)}
}

pixmap_free :: proc(p: ^Pixmap, b: ^Backend) {
	if p.px != nil { delete(p.px, b.allocator) }
	p.px = nil
}

pixmap_clear :: proc(p: ^Pixmap, c: r.Color) {
	// c is premultiplied-linear (caller's responsibility)
	v := F32x4{c.r, c.g, c.b, c.a}
	n := len(p.px) / 4
	for i in 0 ..< n {
		store_f32x4(p.px, i * 4, v)
	}
}

pixmap_clear_rect :: proc(p: ^Pixmap, dr: r.Dirty_Rect, c: r.Color) {
	x0 := clamp(dr.x, 0, p.w)
	y0 := clamp(dr.y, 0, p.h)
	x1 := clamp(dr.x + dr.w, x0, p.w)
	y1 := clamp(dr.y + dr.h, y0, p.h)
	v := F32x4{c.r, c.g, c.b, c.a}
	for y in y0 ..< y1 {
		row := int(y * p.w)
		for x in x0 ..< x1 {
			store_f32x4(p.px, (row + int(x)) * 4, v)
		}
	}
}

clamp_bounds_scissor :: proc(b: ^Backend, target: ^Pixmap, xa, ya, xb, yb: i32) -> (i32, i32, i32, i32) {
	x0 := max(xa, 0)
	y0 := max(ya, 0)
	x1 := min(xb, target.w)
	y1 := min(yb, target.h)
	if b.scissor_active {
		x0 = max(x0, b.scissor[0])
		y0 = max(y0, b.scissor[1])
		x1 = min(x1, b.scissor[2])
		y1 = min(y1, b.scissor[3])
	}
	return x0, y0, x1, y1
}

dirty_invalidate :: proc(b: ^Backend) {
	r.dirty_grid_invalidate(&b.dirty)
}

backend_init :: proc(b: ^Backend, allocator: mem.Allocator) {
	b.allocator = allocator
}

backend_deinit :: proc(b: ^Backend) {
	// layers[0] aliases the caller's target pixmap (not owned): skip it.
	// Any deeper entries still present are owned scratch — freed here.
	for i in 1..<len(b.layers) { pixmap_free(&b.layers[i], b) }
	delete(b.layers)
	clip_cache_flush(b)
	delete(b.clip_cache)
	r.dirty_grid_deinit(&b.dirty)
}

// clip_cache_flush frees every compiled mask and empties the cache.
// Called at render entry (entries are per-CmdList-generation) and at
// deinit — without it masks leaked and the array grew unboundedly.
clip_cache_flush :: proc(b: ^Backend) {
	for cc in b.clip_cache {
		if cc.mask != nil { delete(cc.mask, b.allocator) }
	}
	clear(&b.clip_cache)
}

MAX_LAYERS :: 16

// level0_chain wraps a caller-owned linear premultiplied RGBA16F
// level-0 buffer as a 1-level Mip_Chain for the software resolver (no
// conversion or copy; the slice is borrowed until the render returns).
level0_chain :: proc(rgba16f: []byte, w, h: i32) -> img.Mip_Chain {
	return img.Mip_Chain{w = w, h = h, levels = 1, data = rgba16f}
}

// Render paints `cl` into `target` (premultiplied linear). Textures
// resolve through `resolve` (user passed through); glyph planes come
// from `atlas` (may be nil iff no text records exist). Synchronous:
// completes before return (§8 CPU slot contract).
render :: proc(b: ^Backend, target: ^Pixmap, cl: ^r.CmdList, atlas: Glyph_Atlas, resolve: Tex_Resolver, resolve_user: rawptr) {
	// per-render clip cache flush (clip generations reset per frame)
	clip_cache_flush(b)
	// layer stack: layers[0] aliases target (no copy); deeper entries
	// are owned scratch pixmaps at target dims
	clear(&b.layers)
	append(&b.layers, Pixmap{w = target.w, h = target.h, px = target.px})

	for ci in 0..<len(cl.cmds) {
		c := &cl.cmds[ci]
		// layer transitions (cap malformed layer values)
		want := int(c.layer)
		if want >= MAX_LAYERS {
			b.errors += 1
			want = MAX_LAYERS - 1
		}
		for len(b.layers) - 1 < want {
			append(&b.layers, pixmap_new(b, target.w, target.h))
			top := &b.layers[len(b.layers)-1]
			pixmap_clear(top, {})
		}
		for len(b.layers) - 1 > want {
			pop_composite(b)
		}
		top := &b.layers[len(b.layers)-1]
		paint_record(b, top, cl, c, atlas, resolve, resolve_user)
	}
	for len(b.layers) > 1 { pop_composite(b) }
}

// render_dirty_rects rasterizes a pre-evaluated Dirty_Outcome + dirty
// rects into `target`, commits `b.dirty`, and updates frame counters.
// Supports offscreen layers (c.layer > 0) scoped to each dirty rect so
// extra layers never force a full-frame redraw.
render_dirty_rects :: proc(
	b: ^Backend,
	target: ^Pixmap,
	cl: ^r.CmdList,
	atlas: Glyph_Atlas,
	resolve: Tex_Resolver,
	resolve_user: rawptr,
	outcome: r.Dirty_Outcome,
	dirty_rects: []r.Dirty_Rect,
) -> r.Dirty_Outcome {
	if outcome == .Skip && !b.hash_skip_disabled {
		b.frames_skipped += 1
		return .Skip
	}

	if outcome == .Partial && !b.partial_redraw_disabled && len(dirty_rects) > 0 {
		clip_cache_flush(b)

		prev_active := b.scissor_active
		prev_scissor := b.scissor
		defer {
			b.scissor_active = prev_active
			b.scissor = prev_scissor
		}

		for dr in dirty_rects {
			if dr.w <= 0 || dr.h <= 0 { continue }
			pixmap_clear_rect(target, dr, b.clear_color)
			clear(&b.layers)
			append(&b.layers, Pixmap{w = target.w, h = target.h, px = target.px})
			b.scissor_active = true
			b.scissor = {dr.x, dr.y, dr.x + dr.w, dr.y + dr.h}
			for ci in 0 ..< len(cl.cmds) {
				c := &cl.cmds[ci]
				want := int(c.layer)
				if want >= MAX_LAYERS {
					b.errors += 1
					want = MAX_LAYERS - 1
				}
				// Always close finished layers on downward transitions.
				for len(b.layers) - 1 > want {
					pop_composite_rect(b, dr)
				}
				aabb, ok := r.cmd_bounds(cl, c, target.w, target.h)
				if !ok || !r.cmd_intersects_rect(aabb, dr) {
					continue
				}
				// Lazily open higher layers only when a command actually hits `dr`.
				for len(b.layers) - 1 < want {
					append(&b.layers, pixmap_new(b, target.w, target.h))
					top := &b.layers[len(b.layers) - 1]
					pixmap_clear_rect(top, dr, {})
				}
				top := &b.layers[len(b.layers) - 1]
				paint_record(b, top, cl, c, atlas, resolve, resolve_user)
			}
			for len(b.layers) > 1 {
				pop_composite_rect(b, dr)
			}
		}

		r.dirty_grid_commit(&b.dirty, .Partial, dirty_rects)
		b.frames_partial += 1
		return .Partial
	}

	// Full redraw fallback.
	pixmap_clear(target, b.clear_color)
	render(b, target, cl, atlas, resolve, resolve_user)
	full_rect := [1]r.Dirty_Rect{{0, 0, target.w, target.h}}
	r.dirty_grid_commit(&b.dirty, .Full, full_rect[:])
	b.frames_full += 1
	return .Full
}

// render_cached_ex evaluates the backend's spatial Dirty_Grid against `cl`,
// rasterizes (skip / partial / full), commits, and returns both the
// effective outcome and the dirty rectangles updated.
render_cached_ex :: proc(
	b: ^Backend,
	target: ^Pixmap,
	cl: ^r.CmdList,
	atlas: Glyph_Atlas,
	resolve: Tex_Resolver,
	resolve_user: rawptr,
	atlas_epoch: u64 = 0,
	resolve_epoch: r.Dirty_Resolve_Epoch = nil,
) -> (outcome: r.Dirty_Outcome, rects: [r.DIRTY_MAX_RECTS]r.Dirty_Rect, rect_cnt: int) {
	eval_outcome, dirty_rects, dirty_cnt := r.dirty_grid_evaluate(
		&b.dirty, cl, target.w, target.h, r.color_hash(b.clear_color),
		atlas_epoch, resolve_epoch, resolve_user,
	)
	eff := render_dirty_rects(b, target, cl, atlas, resolve, resolve_user, eval_outcome, dirty_rects[:dirty_cnt])
	if eff == .Skip {
		return .Skip, {}, 0
	}
	if eff == .Full {
		rects[0] = {0, 0, target.w, target.h}
		return .Full, rects, 1
	}
	return .Partial, dirty_rects, dirty_cnt
}

// render_cached evaluates the backend's spatial Dirty_Grid against `cl`
// and either skips rasterization entirely (.Skip), clears and
// re-rasterizes only the dirty rectangles (.Partial), or clears and
// renders the full pixmap (.Full). Callers keep `target` persistent
// across frames (no manual pixmap_clear between frames).
render_cached :: proc(
	b: ^Backend,
	target: ^Pixmap,
	cl: ^r.CmdList,
	atlas: Glyph_Atlas,
	resolve: Tex_Resolver,
	resolve_user: rawptr,
	atlas_epoch: u64 = 0,
	resolve_epoch: r.Dirty_Resolve_Epoch = nil,
) -> r.Dirty_Outcome {
	outcome, _, _ := render_cached_ex(b, target, cl, atlas, resolve, resolve_user, atlas_epoch, resolve_epoch)
	return outcome
}

// pop_composite_rect composites only pixels inside `dr` from the top layer
// over the layer below (Over), then frees the top layer.
pop_composite_rect :: proc(b: ^Backend, dr: r.Dirty_Rect) {
	top := b.layers[len(b.layers) - 1]
	resize(&b.layers, len(b.layers) - 1)
	below := &b.layers[len(b.layers) - 1]
	x0 := clamp(dr.x, 0, below.w)
	y0 := clamp(dr.y, 0, below.h)
	x1 := clamp(dr.x + dr.w, x0, below.w)
	y1 := clamp(dr.y + dr.h, y0, below.h)
	for y in y0 ..< y1 {
		row := int(y * below.w)
		for x in x0 ..< x1 {
			di := (row + int(x)) * 4
			s := load_f32x4(top.px, di)
			sa := simd.extract(s, 3)
			if sa <= 0 { continue }
			ia := F32x4(1.0 - sa)
			store_f32x4(below.px, di, s + load_f32x4(below.px, di) * ia)
		}
	}
	pixmap_free(&top, b)
}

// pop_composite composites the top layer over the one below (Over).
pop_composite :: proc(b: ^Backend) {
	below := &b.layers[len(b.layers) - 2]
	pop_composite_rect(b, r.Dirty_Rect{0, 0, below.w, below.h})
}

// paint_span blends one premultiplied-linear source pixel into dst.
// src_rgb/src_a are premultiplied already (caller premultiplies
// straight colors); k is coverage in [0,1] (already clip-masked).
paint_span :: proc(dst: []f32, di: int, sr, sg, sb, sa: f32, blend: r.Blend_Mode, k: f32) {
	if k <= 0 { return }
	d := load_f32x4(dst, di)
	s := F32x4{sr, sg, sb, sa}
	kv := F32x4(k)
	switch blend {
	case .Over, .Premult_Over:
		store_f32x4(dst, di, s * kv + d * F32x4(1.0 - sa * k))
	case .Additive:
		store_f32x4(dst, di, d + s * kv)
	case .Copy:
		store_f32x4(dst, di, s * kv + d * F32x4(1.0 - k))
	case .Erase:
		store_f32x4(dst, di, d * F32x4(1.0 - k))
	}
}

// paint_straight is paint_span for straight-alpha sources (rect fills,
// tints): premultiplies C by C.a*k inside.
paint_straight :: proc(dst: []f32, di: int, c: r.Color, blend: r.Blend_Mode, k: f32) {
	if k <= 0 { return }
	if c.a <= 0 {
		// Copy and Erase still apply a zero-alpha source as a mask toward transparent
		if blend == .Copy || blend == .Erase { paint_span(dst, di, 0, 0, 0, 0, blend, k) }
		return
	}
	paint_span(dst, di, c.r * c.a, c.g * c.a, c.b * c.a, c.a, blend, k)
}

// composite_to_srgb8 performs the single display transfer (§5):
// un-premultiply, linear->sRGB encode, quantize. Output is straight
// RGBA8 rows (w*4 bytes per row, no padding).
composite_to_srgb8 :: proc(p: ^Pixmap, allocator: mem.Allocator) -> []u8 {
	out := make([]u8, int(p.w) * int(p.h) * 4, allocator)
	n := int(p.w) * int(p.h)
	zero := F32x4(0)
	one := F32x4(1)
	scale := F32x4(255.0)
	half := F32x4(0.5)
	for i in 0 ..< n {
		di := i * 4
		v := load_f32x4(p.px, di)
		a_ := simd.extract(v, 3)
		rgb := a_ > 0 ? simd.clamp(v * F32x4(1.0 / a_), zero, one) : zero
		enc := linear_to_srgb_simd(rgb) * scale + half
		out[di + 0] = u8(simd.extract(enc, 0))
		out[di + 1] = u8(simd.extract(enc, 1))
		out[di + 2] = u8(simd.extract(enc, 2))
		out[di + 3] = u8(clamp01(a_) * 255.0 + 0.5)
	}
	return out
}

// linear_to_srgb_simd encodes 4 linear [0, 1] channels to IEC 61966-2-1 sRGB
// using SIMD sqrt + 2 Newton iterations for cbrt(sqrt(x)), avoiding scalar pow().
// Maximum absolute error vs exact pow(x, 1/2.4) is < 1e-5 (0 LSB in u8).
linear_to_srgb_simd :: proc(x: F32x4) -> F32x4 {
	zero := F32x4(0)
	one := F32x4(1)
	thresh := F32x4(0.0031308)
	xc := simd.clamp(x, zero, one)
	// Protect sqrt/div from zero in the high branch (masked out by select).
	xh := simd.max(xc, thresh)
	t := simd.sqrt(xh) // x^(1/2)
	s := simd.sqrt(t)  // x^(1/4)
	// Solve y^3 = t via 2 Newton steps from y0 = 0.25 + 0.75*s -> y = x^(1/6).
	y := F32x4(0.25) + F32x4(0.75) * s
	two_thirds := F32x4(2.0 / 3.0)
	three := F32x4(3.0)
	y = y * two_thirds + t / (three * y * y)
	y = y * two_thirds + t / (three * y * y)
	// x^(5/12) = x^(1/4) * x^(1/6) = s * y.
	hi := F32x4(1.055) * (s * y) - F32x4(0.055)
	lo := F32x4(12.92) * xc
	mask := simd.lanes_le(xc, thresh)
	return simd.clamp(simd.select(mask, lo, hi), zero, one)
}

// composite_rect_to_bgra8_premult performs the single linear -> sRGB
// display transfer over `dr` directly into a Wayland WL_SHM_FORMAT_ARGB8888
// or WL_SHM_FORMAT_XRGB8888 (little-endian [B, G, R, A]) buffer using
// #simd[4]f32. Pixels outside `dr` are untouched; zero heap allocations.
composite_rect_to_bgra8_premult :: proc(
	p: ^Pixmap,
	dr: r.Dirty_Rect,
	dst: [^]u8,
	dst_stride: i32,
	opaque: bool,
) {
	if p == nil || dst == nil || p.w <= 0 || p.h <= 0 || dst_stride <= 0 { return }
	x0 := clamp(dr.x, 0, p.w)
	y0 := clamp(dr.y, 0, p.h)
	x1 := clamp(dr.x + dr.w, x0, p.w)
	y1 := clamp(dr.y + dr.h, y0, p.h)
	scale255 := F32x4(255.0)
	half := F32x4(0.5)
	zero := F32x4(0)
	one := F32x4(1)
	for y in y0 ..< y1 {
		src_row := int(y * p.w)
		dst_row := int(y) * int(dst_stride)
		if opaque {
			for x in x0 ..< x1 {
				v := load_f32x4(p.px, (src_row + int(x)) * 4)
				a_ := simd.extract(v, 3)
				di := dst_row + int(x) * 4
				if a_ <= 0 {
					dst[di + 0] = 0
					dst[di + 1] = 0
					dst[di + 2] = 0
					dst[di + 3] = 255
					continue
				}
				inv_a := a_ >= 1.0 ? f32(1.0) : (1.0 / a_)
				srgb := linear_to_srgb_simd(v * F32x4(inv_a))
				q := srgb * scale255 + half
				dst[di + 0] = u8(simd.extract(q, 2))
				dst[di + 1] = u8(simd.extract(q, 1))
				dst[di + 2] = u8(simd.extract(q, 0))
				dst[di + 3] = 255
			}
		} else {
			for x in x0 ..< x1 {
				v := load_f32x4(p.px, (src_row + int(x)) * 4)
				a_ := simd.extract(v, 3)
				di := dst_row + int(x) * 4
				if a_ <= 0 {
					dst[di + 0] = 0
					dst[di + 1] = 0
					dst[di + 2] = 0
					dst[di + 3] = 0
					continue
				}
				ca := clamp01(a_)
				inv_a := 1.0 / a_
				srgb := linear_to_srgb_simd(v * F32x4(inv_a))
				q := simd.clamp(srgb * F32x4(ca), zero, one) * scale255 + half
				dst[di + 0] = u8(simd.extract(q, 2))
				dst[di + 1] = u8(simd.extract(q, 1))
				dst[di + 2] = u8(simd.extract(q, 0))
				dst[di + 3] = u8(ca * 255.0 + 0.5)
			}
		}
	}
}

clamp01 :: proc(v: f32) -> f32 { return min(max(v, 0), 1) }

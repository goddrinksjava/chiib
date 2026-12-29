package render

import "core:math"

// The frozen dual-backend wire. Flat 32-byte
// tagged records + side tables; plain data only — no GPU handles, no
// platform types, no pointers into per-frame arenas except side-table
// ranges owned by the CmdList itself. Backends weld records into
// pipelines; the software backend consumes the identical stream
// (semantic conformance is exact at this boundary).
//
// Lifetime: a CmdList is one frame slot's output. Records and side
// tables are valid until the slot is reused (ownership: backend
// consumes synchronously or the shell holds the slot). Glyph runs
// reference the text shaping cache (persistent, generation-checked by
// the cache's LRU+grace discipline), never frame-arena memory.
//
// Size freeze: Cmd == 32 bytes, asserted in render_test. Adding fields
// requires a side table or an aux word — never a widening.

Cmd_Tag :: enum u8 {
	Rect,
	Text,
	Image,
	Path,
	Effect, // reserved tag
	Custom, // reserved tag
}

Blend_Mode :: enum u8 { Over, Premult_Over, Additive, Copy, Erase }

Coverage_Mode :: enum u8 { Analytic, Aliased }

// Cmd is one 32-byte wire record (header 16 + rect 16). Field roles
// by tag — colors and per-tag parameters live in side-table payloads,
// never inline, which is what makes 32 bytes possible:
//
//	Rect:  rect = bounds (px); payload = Rect_Payload index (fill
//	       color, radii, border, shadow). Always present.
//	Text:  rect = node bounds (px); payload = Glyph_Run index.
//	Image: rect = dst (px, fit-resolved by walk); payload =
//	       Image_Payload index.
//	Path:  rect = bounds (px); payload = Path_Payload index.
//
// Shared: clip_idx (semantic ClipEntry, -1 = window), layer (paint
// key sub-word; backend weld groups stably by (layer, tag-class)),
// blend + coverage. A nontrivial paint transform is
// indexed into CmdList.xforms via cmd_xform_idx(): FLAG_XFORM (flags
// bit 0) gates presence; the index packs xform_lo (byte) + flags
// bits 1..15 — 23 bits, effectively unbounded per frame. Identity
// records leave the flag clear (the overwhelming majority).
Cmd :: struct #align(8) {
	tag:      Cmd_Tag,
	blend:    Blend_Mode,
	coverage: Coverage_Mode,
	xform_lo: u8, // xform index low byte (valid iff FLAG_XFORM)
	clip_idx: i32, // -1 = none (window)
	layer:    u16,
	flags:    u16, // bit 0 FLAG_XFORM; bits 1..15 = xform index high bits
	payload:  i32, // side-table index, -1 = none (non-Rect tags)
	rect:     [4]f32, // x, y, w, h (px)
}

// FLAG_XFORM: cmd_xform_idx(c) is valid into CmdList.xforms.
FLAG_XFORM :: u16(1 << 0)
NO_XFORM :: i32(-1)

// cmd_xform_idx decodes the packed transform index (-1 = identity).
cmd_xform_idx :: proc(c: ^Cmd) -> i32 {
	if c.flags & FLAG_XFORM == 0 { return NO_XFORM }
	return i32(c.xform_lo) | i32(c.flags >> 1) << 8
}

// cmd_set_xform stamps a transform index (idx must fit 23 bits;
// callers intern — see ui walk). A negative index clears the flag.
cmd_set_xform :: proc(c: ^Cmd, idx: i32) {
	c.flags &= ~(u16(0x7FFF) << 1)
	if idx < 0 {
		c.flags &= ~FLAG_XFORM
		c.xform_lo = 0
		return
	}
	assert(idx < (1 << 23), "xform index must fit 23 bits")
	c.flags = (c.flags & ~FLAG_XFORM) | FLAG_XFORM | (u16(idx >> 8) << 1)
	c.xform_lo = u8(idx)
}


// NO_PAYLOAD: payload index meaning "fill from color only".
NO_PAYLOAD :: i32(-1)
NO_CLIP :: i32(-1)

// Rect_Payload carries fill + rounded-rect + border + shadow paint
// params (walk decor fills border/shadow and radii).
Rect_Payload :: struct {
	fill:     Color,
	radius_tl, radius_tr, radius_br, radius_bl: f32, // px, clamped by walk
	border_w: f32,
	border:   Color, // zero alpha = no border
	shadow_dx, shadow_dy, shadow_blur: f32,
	shadow:   Color, // zero alpha = no shadow
}

// Glyph_Inst is one placed glyph from a shaped run (backend weld
// instances these; the run itself stays in the text cache).
Glyph_Inst :: struct {
	glyph_index: u32, // face-relative (valid only with `face`)
	face:        u32, // text.Font_Id reinterpreted (wire is font-agnostic)
	atlas:       [4]i32, // x, y, w, h in the glyph atlas (0 = untextured)
	advance:     f32, // px at emission size
	offset:      [2]f32, // pen offset incl. bearing (px)
	cluster:     u32,
	is_color:    bool,
	_:           [3]u8,
}

Glyph_Run :: struct {
	// Index-range into CmdList.glyphs (never a slice: the side table
	// grows by reallocation during emission, and ranges stay valid)
	inst_off: i32,
	inst_cnt: i32,
	size_px:   f32,
	baseline:  f32, // px below run top (ascent at size)
	line_h:    f32,
	color:     Color, // run tint (straight linear)
}

// Image_Payload: texture handle {idx, gen} + sampling state. The
// texture's declared colorimetry rides the registry entry the handle
// resolves to; the wire never carries format data per record.
Image_Payload :: struct {
	tex_idx: u32,
	tex_gen: u32,
	src:     [4]f32, // src rect (px in texture space), fit-resolved by walk
	tint:    Color,
	filter:  Filter_Mode,
	address: Address_Mode,
	_:        [2]u32,
}

Filter_Mode :: enum u8 { Linear, Nearest }
Address_Mode :: enum u8 { Clamp_To_Edge, Repeat, Mirrored_Repeat }

Path_Fill_Rule :: enum u8 { Nonzero, Even_Odd }

// Path_Payload: flattened polygon (ui.flatten_path output, frame-arena
// copied into this side table at walk) + paint params.
Path_Payload :: struct {
	// Index-range into CmdList.path_pts (same realloc rule as Glyph_Run)
	pts_off:       i32,
	pts_cnt:       i32,
	fill:          Color, // zero alpha = no fill
	stroke:        Color, // zero alpha = no stroke
	stroke_width:  f32,
	cap:           Cap_Style,
	join:          Join_Style,
	rule:          Path_Fill_Rule,
	closed:        bool,
	_:             [3]u8,
}

Vec2_Like :: struct { x, y: f32 }

Effect_Kind :: enum u8 { Gradient, Backdrop_Blur }
Gradient_Kind :: enum u8 { Linear, Radial, Four_Corner }

// Gradient_Stop is one color stop. Colors are straight linear Rec.709;
// offsets are in [0, 1] and expected non-decreasing.
Gradient_Stop :: struct {
	offset: f32,
	color:  Color,
}

// Effect_Payload is the side-table payload for Cmd_Tag.Effect.
// p0/p1 are normalized rect-local [0, 1] gradient endpoints; a radial
// gradient uses p0 as center and p1.x as radius (3-4 corner fills use
// corners instead). stop_off/stop_cnt range into CmdList.grad_stops
// (backends clamp stop_cnt to <= 16). radius is the backdrop blur
// radius in px (radial gradients also mirror the radius here).
Effect_Payload :: struct {
	kind:     Effect_Kind,
	grad_kind: Gradient_Kind,
	radii:    [4]f32, // tl, tr, br, bl px
	radius:   f32, // blur radius px, or radial gradient radius
	p0:       [2]f32,
	p1:       [2]f32,
	tint:     Color, // backdrop blur tint (straight linear)
	stop_off:     i32,
	stop_cnt:     i32,
	corners:      [4]Color, // tl, tr, br, bl for Four_Corner
	noise_amount: f32,      // 0 = disabled; grain amplitude or sparkle alpha modulation
	noise_scale:  f32,      // pixel cell size (<= 0 defaults to 1 px)
	noise_phase:  f32,      // 0 = static grain/dither; non-zero = animated sparkle phase
}

// Custom_Payload is the side-table payload for Cmd_Tag.Custom.
// shader_id is a backend-registered id (0 invalid); data_off is
// 256-byte aligned into CmdList.custom_data and data_len is the user
// uniform blob's byte length (validation happens at backend bake).
Custom_Payload :: struct {
	shader_id: u32,
	data_off:  i32,
	data_len:  i32,
	flags:     u32,
}

Cap_Style :: enum u8 { Butt, Round, Square }
Join_Style :: enum u8 { Miter, Round, Bevel }

// ClipEntry is a semantic clip description — never a GPU handle.
// Generated (monotonic) so backends can cache compiled form by index.
Clip_Kind :: enum u8 { Rect, RRect, Path }

// ClipEntry layout is 48 bytes; the clip table lives in the CmdList.
ClipEntry :: struct #align(8) {
	kind:     Clip_Kind,
	_:        [3]u8,
	gen:      u32, // generation stamp (cache key for compiled clips)
	rect:     [4]f32, // x, y, w, h (px)
	radii:    [4]f32, // tl, tr, br, bl (RRect only)
	path_off: i32, // Path only: range into CmdList.path_pts
	path_cnt: i32,
}

// Subsurface_Id identifies a shell-owned child surface (0 = none).
Subsurface_Id :: distinct u32
INVALID_SUBSURFACE :: Subsurface_Id(0)

// Subsurface_Layer selects stacking relative to the main UI surface.
Subsurface_Layer :: enum u8 { Underlay, Overlay }

// Subsurface_Placement is the per-frame placement record emitted by the
// walk for each declared subsurface. Coordinates are physical pixels.
Subsurface_Placement :: struct {
	id:              Subsurface_Id,
	layer:           Subsurface_Layer,
	content_rect:    [4]f32, // unclipped box bounds (physical px)
	clip_rect:       [4]f32, // intersection of ancestor clips & window (physical px)
	radii:           [4]f32, // tl, tr, br, bl (physical px)
	z_order:         i32,    // walk emission order among sibling subsurfaces
	visible:         bool,   // false when clip_rect is empty
	has_non_aligned: bool,   // true if active paint xform has rotation/skew
}

// CmdList is one frame's wire output: records + side tables, owned by
// the producing Context's frame slot. `begin` resets lengths (capacity
// retained); backends consume synchronously before slot reuse.
CmdList :: struct {
	cmds:      [dynamic]Cmd,
	clips:     [dynamic]ClipEntry,
	rects:     [dynamic]Rect_Payload,
	glyphs:    [dynamic]Glyph_Inst,
	runs:      [dynamic]Glyph_Run,
	images:    [dynamic]Image_Payload,
	paths:     [dynamic]Path_Payload,
	path_pts:  [dynamic]Vec2_Like, // backing for Path_Payload.pts slices
	xforms:    [dynamic]Xform, // paint transforms (FLAG_XFORM records index here)
	effects:   [dynamic]Effect_Payload,
	grad_stops: [dynamic]Gradient_Stop,
	customs:   [dynamic]Custom_Payload,
	custom_data: [dynamic]u8, // 256-byte-aligned blobs for Custom_Payload
	subsurfaces: [dynamic]Subsurface_Placement,
	next_clip_gen: u32, // monotonic clip generation, survives cmdlist_reset
}

// Xform is the composed 2x3 paint transform (walk stack top, baked
// into aux at emission; rotation and squish are paint decor).
Xform :: struct { a, b, c, d, tx, ty: f32 }

xform_identity :: proc() -> Xform { return {1, 0, 0, 1, 0, 0} }

// compose returns parent ∘ child (child applied first).
xform_compose :: proc(parent, child: Xform) -> Xform {
	return {
		parent.a * child.a + parent.b * child.c,
		parent.a * child.b + parent.b * child.d,
		parent.c * child.a + parent.d * child.c,
		parent.c * child.b + parent.d * child.d,
		parent.a * child.tx + parent.b * child.ty + parent.tx,
		parent.c * child.tx + parent.d * child.ty + parent.ty,
	}
}

xform_translate :: proc(dx, dy: f32) -> Xform { return {1, 0, 0, 1, dx, dy} }

// xform_apply maps a point: (a*x + b*y + tx, c*x + d*y + ty).
xform_apply :: proc(x: Xform, px, py: f32) -> (f32, f32) {
	return x.a * px + x.b * py + x.tx, x.c * px + x.d * py + x.ty
}

xform_is_identity :: proc(x: Xform) -> bool {
	return x.a == 1 && x.b == 0 && x.c == 0 && x.d == 1 && x.tx == 0 && x.ty == 0
}

xform_equal :: proc(a, b: Xform) -> bool {
	return a.a == b.a && a.b == b.b && a.c == b.c && a.d == b.d && a.tx == b.tx && a.ty == b.ty
}

// xform_rotate_about: rotation (radians, y-down screen space) about
// a pivot point — the walk's per-node rotation decor.
xform_rotate_about :: proc(px, py, rad: f32) -> Xform {
	ci := cosf(rad)
	si := sinf(rad)
	return {
		a = ci, b = -si,
		c = si, d = ci,
		tx = px - (ci * px - si * py),
		ty = py - (si * px + ci * py),
	}
}

// xform_scale_about: uniform scale about a pivot (squish).
xform_scale_about :: proc(px, py, s: f32) -> Xform {
	return {a = s, b = 0, c = 0, d = s, tx = px * (1 - s), ty = py * (1 - s)}
}

cosf :: proc(v: f32) -> f32 { return math.cos(v) }
sinf :: proc(v: f32) -> f32 { return math.sin(v) }

// reset clears lengths, retaining capacity (steady-state zero-alloc).
cmdlist_reset :: proc(cl: ^CmdList) {
	clear(&cl.cmds)
	clear(&cl.clips)
	clear(&cl.rects)
	clear(&cl.glyphs)
	clear(&cl.runs)
	clear(&cl.images)
	clear(&cl.paths)
	clear(&cl.path_pts)
	clear(&cl.xforms)
	clear(&cl.effects)
	clear(&cl.grad_stops)
	clear(&cl.customs)
	clear(&cl.custom_data)
	clear(&cl.subsurfaces)
}

// cmdlist_free releases all backing (shutdown only).
cmdlist_free :: proc(cl: ^CmdList) {
	delete(cl.cmds)
	delete(cl.clips)
	delete(cl.rects)
	delete(cl.glyphs)
	delete(cl.runs)
	delete(cl.images)
	delete(cl.paths)
	delete(cl.path_pts)
	delete(cl.xforms)
	delete(cl.effects)
	delete(cl.grad_stops)
	delete(cl.customs)
	delete(cl.custom_data)
	delete(cl.subsurfaces)
}

// cmdlist_push_custom_data appends a user uniform blob to the 256-byte
// aligned custom_data stream, zero-padding the alignment gap. Returns
// the aligned byte offset and the blob length.
cmdlist_push_custom_data :: proc(cl: ^CmdList, data: []u8) -> (off: i32, length: i32) {
	rem := len(cl.custom_data) % 256
	if rem != 0 {
		resize(&cl.custom_data, len(cl.custom_data) + (256 - rem))
	}
	off = i32(len(cl.custom_data))
	append(&cl.custom_data, ..data)
	length = i32(len(data))
	return off, length
}

// push_clip appends a semantic clip, returning its index. The walk
// calls this only when the effective clip changes (stack rule:
// records carry the effective clip, never a chain).
cmdlist_push_clip :: proc(cl: ^CmdList, e: ClipEntry) -> i32 {
	idx := i32(len(cl.clips))
	e2 := e
	cl.next_clip_gen += 1
	e2.gen = cl.next_clip_gen // monotonic across frames; backend cache key
	append(&cl.clips, e2)
	return idx
}

// emit appends one record. Returns its index.
cmdlist_emit :: proc(cl: ^CmdList, c: Cmd) -> i32 {
	idx := i32(len(cl.cmds))
	append(&cl.cmds, c)
	return idx
}

// cmdlist_append appends all records and side tables from `src` onto `dst`,
// rebasing payload/clip/xform/range indices and preserving the 256-byte
// alignment of `custom_data` and monotonic `next_clip_gen` uniqueness.
// `dst` and `src` must not alias.
cmdlist_append :: proc(dst, src: ^CmdList) {
	if dst == nil || src == nil || len(src.cmds) == 0 && len(src.subsurfaces) == 0 { return }
	assert(dst != src, "cmdlist_append: dst and src must not alias")

	clip_base   := i32(len(dst.clips))
	rect_base   := i32(len(dst.rects))
	glyph_base  := i32(len(dst.glyphs))
	run_base    := i32(len(dst.runs))
	img_base    := i32(len(dst.images))
	path_base   := i32(len(dst.paths))
	pts_base    := i32(len(dst.path_pts))
	xform_base  := i32(len(dst.xforms))
	effect_base := i32(len(dst.effects))
	stop_base   := i32(len(dst.grad_stops))
	custom_base := i32(len(dst.customs))

	// Maintain 256-byte alignment for custom_data before appending src.custom_data.
	custom_data_base: i32 = 0
	if len(src.custom_data) > 0 {
		rem := len(dst.custom_data) % 256
		if rem != 0 {
			for _ in 0 ..< (256 - rem) { append(&dst.custom_data, u8(0)) }
		}
		custom_data_base = i32(len(dst.custom_data))
		append(&dst.custom_data, ..src.custom_data[:])
	}

	if len(src.rects) > 0      { append(&dst.rects, ..src.rects[:]) }
	if len(src.glyphs) > 0     { append(&dst.glyphs, ..src.glyphs[:]) }
	if len(src.images) > 0     { append(&dst.images, ..src.images[:]) }
	if len(src.path_pts) > 0   { append(&dst.path_pts, ..src.path_pts[:]) }
	if len(src.xforms) > 0     { append(&dst.xforms, ..src.xforms[:]) }
	if len(src.grad_stops) > 0 { append(&dst.grad_stops, ..src.grad_stops[:]) }
	if len(src.subsurfaces) > 0 { append(&dst.subsurfaces, ..src.subsurfaces[:]) }

	for r in src.runs {
		r2 := r
		if r2.inst_cnt > 0 { r2.inst_off += glyph_base }
		append(&dst.runs, r2)
	}
	for p in src.paths {
		p2 := p
		if p2.pts_cnt > 0 { p2.pts_off += pts_base }
		append(&dst.paths, p2)
	}
	for e in src.effects {
		e2 := e
		if e2.stop_cnt > 0 { e2.stop_off += stop_base }
		append(&dst.effects, e2)
	}
	for c in src.customs {
		c2 := c
		if c2.data_len > 0 { c2.data_off += custom_data_base }
		append(&dst.customs, c2)
	}
	for cl in src.clips {
		cl2 := cl
		if cl2.kind == .Path && cl2.path_cnt > 0 {
			cl2.path_off += pts_base
		}
		_ = cmdlist_push_clip(dst, cl2)
	}
	for c in src.cmds {
		c2 := c
		if c2.clip_idx >= 0 {
			c2.clip_idx += clip_base
		}
		if xf := cmd_xform_idx(&c2); xf != NO_XFORM {
			cmd_set_xform(&c2, xf + xform_base)
		}
		if c2.payload >= 0 {
			switch c2.tag {
			case .Rect:   c2.payload += rect_base
			case .Text:   c2.payload += run_base
			case .Image:  c2.payload += img_base
			case .Path:   c2.payload += path_base
			case .Effect: c2.payload += effect_base
			case .Custom: c2.payload += custom_base
			}
		}
		append(&dst.cmds, c2)
	}
}

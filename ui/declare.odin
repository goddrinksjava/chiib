package ui

import "base:runtime"
import t "chiib:text"

// Wrap_Mode controls soft line-wrapping for labels and editors.
// Zero value is .Word so labels wrap by default (opt-out with .None).
Wrap_Mode :: t.Wrap_Mode

// Text_Align selects horizontal or vertical text alignment inside its
// box. Zero value is Start.
Text_Align :: enum u8 { Start, Center, End }

// Inline_Align selects an atomic inline item's vertical alignment. Text_* and
// Baseline are relative to the line's shared text box; Line_* are relative to
// the final line box. Ignored outside inline atomic items.
Inline_Align :: enum u8 {
	Text_Center, // zero value: current centered behavior
	Baseline,    // bottom edge on the shared baseline
	Text_Top,
	Text_Bottom,
	Line_Top,
	Line_Center,
	Line_Bottom,
}

// Align2 pairs horizontal and vertical text alignment (zero = Start/Start).
Align2 :: struct {
	x: Text_Align,
	y: Text_Align,
}

// Hinting_Mode selects glyph hinting. Default and On hint; Off disables
// both hinted advance adjustment and hinted rasterization.
Hinting_Mode :: enum u8 { Default, Off, On }

// align_factor returns the leftover fraction for a text alignment.
align_factor :: proc(a: Text_Align) -> f32 {
	switch a {
	case .Start: return 0
	case .Center: return 0.5
	case .End: return 1
	}
	return 0
}

// Declaration API.
// Apps declare boxes; nothing is positioned until end_frame. All lengths
// are Px. Zero-value Options = fit/fit, transparent bg, no clip.

Sizing :: struct {
	kind:  Sizing_Kind,
	value: Px,
	min:   Px,
	max:   Px, // sentinel-normalized at declaration (Unset kind => +Inf)
}

// Grow_Base selects whether a growing box starts from its intrinsic content
// size (`.Content`, default — safe inside `.Fit` parents like cards and graph
// nodes) or from `0` (`.Zero` — equal-weight flex shares, scroll viewports,
// and wrapping columns).
Grow_Base :: enum u8 {
	Content = 0,
	Zero,
}

sizing_fit :: proc() -> Sizing { return {kind = .Fit, min = 0, max = inf_px()} }
sizing_fixed :: proc(px: Px) -> Sizing { return {kind = .Fixed, value = px, min = 0, max = inf_px()} }
sizing_grow :: proc(w: f32 = 1, base: Grow_Base = .Content) -> Sizing {
	return {kind = base == .Zero ? .Fill : .Grow, value = Px(w), min = 0, max = inf_px()}
}
sizing_fill :: proc(w: f32 = 1) -> Sizing { return {kind = .Fill, value = Px(w), min = 0, max = inf_px()} }
sizing_pct :: proc(frac: f32) -> Sizing { return {kind = .Pct, value = Px(frac), min = 0, max = inf_px()} }
inf_px :: proc() -> Px { return Px(3.4028235e38) }

// concise sizing shorthands
fixed :: proc(px: Px) -> Sizing { return sizing_fixed(px) }
fill :: proc(w: f32 = 1) -> Sizing { return sizing_fill(w) }
fit :: proc() -> Sizing { return sizing_fit() }
grow :: proc(w: f32 = 1, base: Grow_Base = .Content) -> Sizing { return sizing_grow(w, base) }
pct :: proc(frac: f32) -> Sizing { return sizing_pct(frac) }

Inset :: struct { l, t, r, b: Px }

pad_all :: proc(px: Px) -> Inset { return {px, px, px, px} }
pad_xy :: proc(x, y: Px) -> Inset { return {x, y, x, y} }

// concise packed-sRGB color shorthands
rgb :: proc(r, g, b: u8) -> Packed_Color { return pack_srgb8(r, g, b, 255) }
rgba :: proc(r, g, b, a: u8) -> Packed_Color { return pack_srgb8(r, g, b, a) }
hex :: proc(rgb_u32: u32, a: u8 = 255) -> Packed_Color {
	return pack_srgb8(u8(rgb_u32 >> 16), u8(rgb_u32 >> 8), u8(rgb_u32), a)
}

// Layer names the semantic UI stacking tiers. Higher layers paint and hit-test
// above lower layers regardless of declaration order. When an elevated layer
// (`!= .Base`) is declared inside an ancestor already at or above its base z
// (e.g. a Popover inside a Modal, or a nested Modal), `make_box` automatically
// lifts it above its parent while keeping non-Tooltip layers below `.Tooltip`.
Layer :: enum u8 {
	Base    = 0, // normal scene content (inherits parent z when z == 0)
	Raised  = 1, // sticky headers, sashes, local floating bars/legends
	Popover = 2, // menus, dropdowns, comboboxes, popovers
	Modal   = 3, // modal scrims, dialogs, command palettes
	Toast   = 4, // notifications & status banners
	Tooltip = 5, // hover tooltips, always above non-tooltip layers
	Overlay = 6, // top-most host/app overlays (above tooltips)
}

// layer_z packs a semantic `Layer` and optional local sub-order (`0..31`)
// into a single `u8` z-index.
layer_z :: proc(layer: Layer, sub_z: u8 = 0) -> u8 {
	return (u8(layer) << 5) | (sub_z & 31)
}

Options :: struct {
	key:    u64, // 0 = anonymous
	width:  Sizing,
	height: Sizing,
	bg:     Packed_Color,
	clip:   Clip_Mode,
	layer:  Layer, // semantic stacking tier (.Base = relative to parent via `z`)
	z:      u8,    // relative z offset above parent (.Base), or sub-order within `layer`
	isolate_z: bool, // opt-in stacking context: subtree paints/hits atomically at this box's (z, level)
	// container params (ignored on leaves)
	pad:    Inset,
	gap:    Px,
	gap_lines: Px,
	justify: Justify,
	cross:   Align_Self,
	align_content: Align_Content,
	align:   Align_Self, // per-kid override of parent cross (Inherit = use parent)
	layout:  Layout_Kind, // Overlay default; container procs set Flow
	shrink:  f32,
	overlap: Overlap, // main-axis lead/trail overlap
	sticky_top: Px, // valid when sticky_top_set
	sticky_bottom: Px,
	sticky_top_set: bool,
	sticky_bottom_set: bool,
	// text (Text_Extra via extras stream; measured by the real text
	// backend when Context.text_cache is set, mock otherwise)
	text:       string,
	wrap:       Wrap_Mode, // default .Word (opt-out with .None)
	max_lines:  int, // 0 = derive (.None or ellipsize -> 1, else unbounded)
	ellipsize:  bool, // draw the ellipsis trailer when truncated
	font:       t.Font_Id,
	font_size:  Px, // 0 = inherit ambient (mock: measure_font_size)
	text_color: Packed_Color, // glyph tint; 0 = default ink (walk resolves)
	underline:  bool, // general text decoration; additive over span underline
	inline_align: Inline_Align, // atomic inline item alignment; ignored outside inline
	// per-box typography (never inherited through container frames)
	letter_spacing: f32, // physical px added per glyph advance; 0 = none
	line_height:    Px, // physical px; 0 = face metrics default
	text_align:     Align2,
	hinting:        Hinting_Mode,
	weight:         Maybe(u16), // nil = inherit selected role's weight; 100..900 override
	slant:          Maybe(t.Font_Slant), // nil = inherit; explicit Upright/Italic/Oblique override
	// selection text painting: tint for glyphs inside the
	// node's selection range. 0 = keep text_color. The band fill is
	// sel_color (0 = no band). Range set via text_set_selection or by
	// area resolution — never an Options field (state, not style).
	sel_text_color: Packed_Color,
	sel_color:      Packed_Color,
	no_select:      bool, // excluded from selection areas/find fragments
	text_sep:       string, // separator after this box's text (has_text_sep)
	has_text_sep:   bool,
	spans:          []Text_Span, // color spans over text (copied at declaration)
	// interaction; disabled is scope state, never an option
	wheel:       bit_set[Wheel_Dir], // wheel receive directions (decl bits 8-11)
	clickable:   bool,
	focusable:   bool,
	tab_skip:    bool, // excluded from Tab / Shift+Tab traversal (still clickable/focusable)
	tab_index:   i32,  // Tab traversal priority: 0 = default declaration order; lower values visit first
	drop_target: bool, // accepts incoming drags: drop_target_at / Signal.drop_hover
	hit:         Hit_Mode,
	fixed_pos: Vec2, // .absolute container kids: offset from container pad origin (px)
	// paint: uniform corner radius px, 0 = square.
	radius: Px,
	// walk decor: per-corner radii override `radius` when
	// radii4_set; border/shadow paint only (layout/hit ignore them).
	radii4:      [4]Px, // tl, tr, br, bl
	radii4_set:  bool,
	border:      Packed_Color, // 0 = no border; width below
	border_w:    Px,
	shadow:      Packed_Color, // 0 = no shadow
	shadow_blur: Px,
	shadow_dy:   Px,
	shadow_dx:   Px,
	// paint transforms: never layout or hit geometry.
	rotation:          f32, // radians about rect center (y-down); 0 = none
	squish:            f32, // 0..1 shrink at paint (scale = 1 - squish); 0 = none
	squish_at:         Squish_At,
	paint_offset:      Vec2, // paint-only translation in physical px; {0,0} = none
	paint_offset_frac: Vec2, // paint-only translation as fraction of node solved size; {0,0} = none
	paint_scale:       f32, // paint-only uniform scale about squish_at; 0 = 1.0 (none), >0 clamped >= 0.01
	// anchored float: excluded from parent flow, placed
	// post-layout from the anchor key's solved rect (this frame).
	// Zero value (anchor == 0) = not a float.
	float: Float_Spec,
	// custom layout: non-nil forces layout = .Custom
	// and appends a Layout_Entry; the proc runs in the Width/Height/Place
	// passes with the capability-scoped measure/place callbacks.
	layout_proc: Layout_Proc,
	layout_user: rawptr,
	// custom draw: non-nil appends a Custom extra
	// whose proc runs during the walk; user is passed through verbatim.
	draw:      Draw_Proc,
	draw_user: rawptr,
	// semantic declaration: role != .None publishes an
	// entry for this box when it has a nonzero key (see sem.odin)
	sem:       Sem_Opts,
}

// float_spec builds the anchored-float declaration fields:
// anchor key + corner/edge + inward offsets.
// When `viewport` is true and `anchor == 0`, the float anchors to the
// window viewport rect `{0, 0, avail.x, avail.y}` with no clip.
Float_Spec :: struct {
	anchor:      u64,
	at:          Anchor_At,
	dx, dy:      Px,
	keep_inside: bool,
	viewport:    bool,
}

pack_decl_header :: proc(o: ^Options, w_kind, h_kind: Sizing_Kind, layout_kind: Layout_Kind) -> u32 {
	h: u32 = 0
	h |= u32(w_kind)
	h |= u32(h_kind) << 3
	// align_self/clip/hit/layout live in bits 6..20 (see node.odin).
	if o.clickable { h |= 1 << 12 }
	h |= u32(o.hit) << 13
	if o.align == .Stretch {
		h |= 1 << 20
	} else {
		h |= (u32(o.align) & 3) << 6
	}
	for d in o.wheel { h |= 1 << (8 + u32(d)) }
	h |= u32(o.clip) << 15
	h |= u32(layout_kind) << 17
	h |= (u32(o.inline_align) & 7) << 21
	return h
}

normalize_sizing :: proc(s: Sizing) -> Sizing {
	out := s
	if out.kind == .Unset { out.kind = .Fit }
	// max sentinel: helpers set +Inf; hand-zeroed max stays 0 ONLY when the
	// caller explicitly declared Fixed(0) semantics via sizing_fixed(0).
	// Unset-normalized zero max means unbounded.
	if s.kind == .Unset && out.max == 0 { out.max = inf_px() }
	return out
}

make_box :: proc(ctx: ^Context, o: Options, loc := #caller_location) -> i32 {
	if layout_mutation_blocked(ctx) { return -1 }
	t := cur_tree(ctx)
	parent: i32 = -1
	parent_key: u64 = 0
	if len(ctx.open) > 0 {
		parent = ctx.open[len(ctx.open)-1]
		parent_key = t.nodes[parent].key
	}
	k := o.key
	if k != 0 && !keymap_insert(ctx, k, i32(len(t.nodes))) {
		// global duplicate -> anonymous this frame (counted, asserted)
		ctx.dup_count += 1
		if ctx.dup_count == 1 {
			ctx.dup_first_loc = loc
			ctx.dup_first_key = k
		}
		record_error(ctx, .Duplicate_Key)
		k = 0
	}
	idx := i32(len(t.nodes))
	flags: u32 = 0
	if o.focusable { flags |= 1 << u32(Node_Flag.Focusable) }
	if o.drop_target { flags |= 1 << u32(Node_Flag.Drop_Target) }
	if o.no_select { flags |= 1 << u32(Node_Flag.No_Select) }
	if o.float.anchor != 0 || o.float.viewport { flags |= 1 << u32(Node_Flag.Floating) }
	if o.sticky_top_set || o.sticky_bottom_set {
		flags |= 1 << u32(Node_Flag.Sticky)
		flags |= 1 << u32(Node_Flag.Level_Lift)
	}
	if parent >= 0 && node_flag(&t.nodes[parent], .Level_Lift) {
		flags |= 1 << u32(Node_Flag.Level_Lift)
	}
	if o.ellipsize { flags |= 1 << u32(Node_Flag.Ellipsize) }
	if o.overlap.lead != 0 || o.overlap.trail != 0 { flags |= 1 << u32(Node_Flag.Has_Overlap) }
	if o.isolate_z {
		flags |= 1 << u32(Node_Flag.Isolate_Z)
		t.has_isolate_z = true
	}
	// decor allocation: sparse entries only when non-default (the
	// bare-box path pays nothing beyond the -1 index check). Both
	// streams append in lockstep under one decor_idx (shared index
	// space); presence is per-stream via flags.
	is_float := o.float.anchor != 0 || o.float.viewport
	has_walk_decor := o.radius != 0 || o.radii4_set || o.border != 0 || o.shadow != 0 ||
		o.rotation != 0 || o.squish != 0 ||
		o.paint_offset.x != 0 || o.paint_offset.y != 0 ||
		o.paint_offset_frac.x != 0 || o.paint_offset_frac.y != 0 ||
		o.paint_scale != 0
	has_pos_decor := is_float || o.fixed_pos.x != 0 || o.fixed_pos.y != 0 ||
		o.sticky_top_set || o.sticky_bottom_set || o.overlap.lead != 0 || o.overlap.trail != 0
	decor_idx: i32 = -1
	if has_walk_decor || has_pos_decor {
		decor_idx = i32(len(t.walk_decor))
		if has_walk_decor { flags |= 1 << u32(Node_Flag.Has_Walk_Decor) }
		if has_pos_decor { flags |= 1 << u32(Node_Flag.Has_Pos_Decor) }
		rad := o.radii4
		if !o.radii4_set { rad = {o.radius, o.radius, o.radius, o.radius} }
		append(&t.walk_decor, Walk_Decor_Entry{node = idx, data = Walk_Decor{
			border_color = o.border, border_w = o.border_w,
			radii = rad,
			shadow_color = o.shadow, shadow_blur = o.shadow_blur,
			shadow_dy = o.shadow_dy, shadow_dx = o.shadow_dx,
			rotation = o.rotation, squish = o.squish, squish_at = o.squish_at,
			paint_offset = o.paint_offset,
			paint_offset_frac = o.paint_offset_frac,
			paint_scale = o.paint_scale,
		}})
		append(&t.pos_decor, Pos_Decor_Entry{node = idx, data = Pos_Decor{
			fixed_pos = o.fixed_pos,
			anchor_key = o.float.anchor, anchor_at = o.float.at,
			anchor_dx = o.float.dx, anchor_dy = o.float.dy,
			keep_inside = o.float.keep_inside, is_float = is_float,
			stamp_clip = -1,
			sticky_top = o.sticky_top, sticky_bottom = o.sticky_bottom,
			sticky_top_set = o.sticky_top_set, sticky_bottom_set = o.sticky_bottom_set,
			overlap_lead = o.overlap.lead, overlap_trail = o.overlap.trail,
		}})
	}
	// resolved scope snapshot: disabled + inert from running scope,
	// alpha via sparse change-list diffed against the parent's resolved
	resolved_alpha := scope_alpha(ctx)
	resolved_disabled := scope_disabled(ctx)
	if resolved_disabled { flags |= 1 << u32(Node_Flag.Disabled) }
	resolved_inert := scope_inert(ctx)
	if .Pointer in resolved_inert { flags |= 1 << u32(Node_Flag.Inert_Pointer) }
	if .Keyboard in resolved_inert { flags |= 1 << u32(Node_Flag.Inert_Keyboard) }
	if .Wheel in resolved_inert { flags |= 1 << u32(Node_Flag.Inert_Wheel) }
	if scope_sem_hidden(ctx) { flags |= 1 << u32(Node_Flag.Sem_Hidden) }
	if o.tab_skip || scope_tab_skip(ctx) { flags |= 1 << u32(Node_Flag.No_Tab) }
	resolved_tab_index := o.tab_index != 0 ? o.tab_index : scope_tab_order(ctx)
	if o.focusable && resolved_tab_index != 0 {
		append(&t.tab_indices, Tab_Index_Entry{node = idx, tab_index = resolved_tab_index})
	}
	// sparse change-list: emit when resolved differs from the PREVIOUS
	// node's resolved (declaration order == preorder, so the walk
	// merge-scan applies absolutes in order — sibling restore after a
	// faded subtree is an ordinary transition, no frame restore needed)
	if resolved_alpha != ctx.last_resolved_alpha {
		append(&t.alpha_changes, Alpha_Change{node = idx, alpha = resolved_alpha})
		ctx.last_resolved_alpha = resolved_alpha
	}
	append(&t.nodes, Node{parent = parent, first = -1, next = -1, extra_idx = -1, key = k, flags = flags, decor_idx = decor_idx})
	ctx.decl_counter += 1
	append(&t.bgs, o.bg)
	o_ref := o
	w := normalize_sizing(o_ref.width)
	h := normalize_sizing(o_ref.height)
	layout_kind := o_ref.layout_proc != nil ? Layout_Kind.Custom : o_ref.layout
	append(&t.decl, Decl{
		header = pack_decl_header(&o_ref, w.kind, h.kind, layout_kind),
		w_value = w.value, w_min = w.min, w_max = w.max,
		h_value = h.value, h_min = h.min, h_max = h.max,
		shrink = o_ref.shrink,
	})
	append(&t.rects, Rect{})
	append(&t.sizes, Vec2{})
	append(&t.content, Vec2{})
	append(&t.ends, -1)
	parent_z := parent >= 0 ? t.zs[parent] : u8(0)
	z: u8
	if o.layer == .Base {
		z = u8(min(u16(parent_z) + u16(o.z), 255))
	} else {
		tier_z := layer_z(o.layer, o.z)
		if parent >= 0 && parent_z >= tier_z {
			cap_z := o.layer < .Tooltip ? layer_z(.Tooltip) - 1 : u8(255)
			lifted := u16(parent_z) + 1 + u16(o.z & 31)
			z = u8(min(lifted, u16(cap_z)))
		} else {
			z = tier_z
		}
	}
	append(&t.zs, z)
	// link into parent chain (append uses open-frame last_child)
	if parent >= 0 {
		lasts := &ctx.open_last
		if t.nodes[parent].first == -1 {
			t.nodes[parent].first = idx
		} else {
			t.nodes[lasts[len(lasts)-1]].next = idx
		}
		lasts[len(lasts)-1] = idx
	}
	if o.layout_proc != nil {
		append(&t.layouts, Layout_Entry{node = idx, layout_proc = o.layout_proc, user = o.layout_user})
	}
	if o.draw != nil {
		extra_idx := i32(len(t.extras))
		entry := Extra_Entry{node = idx, kind = .Custom}
		entry.data = Custom_Extra{draw = o.draw, user = o.draw_user}
		append(&t.extras, entry)
		t.nodes[idx].extra_idx = extra_idx
	}
	if i32(len(t.nodes)) > ctx.peak_nodes { ctx.peak_nodes = i32(len(t.nodes)) }
	if o.sem.role != .None {
		sem_decl_record(ctx, t, idx, o.sem, loc)
	}
	when CHIIB_INSPECT {
		if ctx.inspect_enabled {
			debug_nodes_upsert(t, Debug_Node_Info{node = idx, loc = loc})
		}
	}
	return idx
}

// box declares a leaf (never pushed). Nesting requires row/column/wrap_*
// (or box_begin for overlay stacks).
box :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return make_box(ctx, o, loc)
}

// custom_draw declares a box whose Draw_Proc runs during the walk.
custom_draw :: proc(ctx: ^Context, o: Options, draw: Draw_Proc, user: rawptr = nil, loc := #caller_location) -> i32 {
	oo := o
	oo.draw = draw
	oo.draw_user = user
	return make_box(ctx, oo, loc)
}

// custom_draw_val clones a small user value into the frame arena and
// calls custom_draw, so Draw_Proc never sees a dangling stack pointer.
custom_draw_val :: proc(ctx: ^Context, o: Options, draw: Draw_Proc, val: $T, loc := #caller_location) -> i32 {
	ptr := new(T, frame_allocator(ctx))
	ptr^ = val
	return custom_draw(ctx, o, draw, ptr, loc)
}

// row declares a horizontal flow container; close it with end().
row :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Flow_X, loc)
}

// column declares a vertical flow container; close it with end().
column :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Flow_Y, loc)
}

// wrap_row declares a wrapping horizontal flow container; close it with end().
wrap_row :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Wrap_X, loc)
}

// absolute declares an .absolute container: kids position at
// pad-origin + their fixed_pos (negative/overflow legal — panned
// canvases, editor surface, scroll thumb overlay).
absolute :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Absolute, loc)
}

// wrap_column declares a wrapping vertical flow container; close it with end().
wrap_column :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Wrap_Y, loc)
}

// overlay declares a stacked container (kids share the content box).
overlay :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Overlay, loc)
}

// inline opens a block-level inline formatting context (or an inline-level
// group when declared inside another inline container).
inline :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> i32 {
	return open_container(ctx, o, .Inline, loc)
}

// resolve_ambient_font resolves an explicit Font_Id override, falling back
// to the active open-frame ambient font, then ctx.default_font, then the
// first declared role in ctx.text_cache (when present).
resolve_ambient_font :: proc(ctx: ^Context, override: t.Font_Id) -> t.Font_Id {
	if override != t.FONT_NONE { return override }
	if len(ctx.frame_stack) > 0 {
		if f := ctx.frame_stack[len(ctx.frame_stack)-1].font; f != t.FONT_NONE {
			return f
		}
	}
	if ctx.default_font != t.FONT_NONE { return ctx.default_font }
	if ctx.text_cache != nil && len(ctx.text_cache.specs) > 0 {
		return t.Font_Id(1)
	}
	return t.FONT_NONE
}

// resolve_font resolves a weight/slant override on a declared role through
// the shared text cache (nil = inherit the role's declared value). Without a
// text cache the role is returned unchanged; FONT_NONE stays FONT_NONE.
resolve_font :: proc(
	ctx: ^Context,
	role: t.Font_Id,
	weight: Maybe(u16) = nil,
	slant: Maybe(t.Font_Slant) = nil,
) -> t.Font_Id {
	if role == t.FONT_NONE { return t.FONT_NONE }
	if ctx.text_cache == nil { return role }
	return t.resolve_font(ctx.text_cache, role, weight, slant)
}

strip_inline_box_options :: proc(o: Options) -> Options {
	oo := o
	oo.bg = 0
	oo.clip = .None
	oo.radius = 0
	oo.radii4 = {}
	oo.radii4_set = false
	oo.border = 0
	oo.border_w = 0
	oo.shadow = 0
	oo.shadow_blur = 0
	oo.shadow_dy = 0
	oo.shadow_dx = 0
	oo.rotation = 0
	oo.squish = 0
	oo.fixed_pos = {}
	oo.float = {}
	oo.overlap = {}
	oo.sticky_top_set = false
	oo.sticky_bottom_set = false
	oo.drop_target = false
	return oo
}

strip_inline_group_options :: proc(o: Options) -> Options {
	oo := o
	oo.clip = .None
	oo.shadow = 0
	oo.shadow_blur = 0
	oo.shadow_dy = 0
	oo.shadow_dx = 0
	oo.rotation = 0
	oo.squish = 0
	oo.fixed_pos = {}
	oo.float = {}
	oo.overlap = {}
	oo.sticky_top_set = false
	oo.sticky_bottom_set = false
	oo.drop_target = false
	return oo
}

is_parent_inline :: proc(ctx: ^Context) -> bool {
	if len(ctx.open) == 0 { return false }
	t := cur_tree(ctx)
	parent := ctx.open[len(ctx.open)-1]
	if parent < 0 || int(parent) >= len(t.decl) { return false }
	return decl_layout(t.decl[parent]) == .Inline
}

open_container :: proc(ctx: ^Context, o: Options, kind: Layout_Kind, loc := #caller_location) -> i32 {
	oo := o
	oo.layout = kind
	if kind == .Inline && is_parent_inline(ctx) {
		oo = strip_inline_group_options(oo)
		oo.gap = 0
		oo.gap_lines = 0
		oo.width = sizing_fit()
		oo.height = sizing_fit()
	}
	idx := make_box(ctx, oo, loc)
	if idx < 0 { return idx }
	tree := cur_tree(ctx)
	parent_key := tree.nodes[idx].key
	_ = parent_key
	// resolve ambient text style: inherit from parent frame, then apply
	// this container's non-zero overrides.
	font := resolve_ambient_font(ctx, oo.font)
	font_size: Px = ctx.measure_font_size
	text_color: Packed_Color = 0
	if len(ctx.frame_stack) > 0 {
		pf := &ctx.frame_stack[len(ctx.frame_stack)-1]
		font_size = pf.font_size
		text_color = pf.text_color
	}
	if oo.font_size != 0 { font_size = oo.font_size }
	if oo.text_color != 0 { text_color = oo.text_color }
	// key scope: nearest keyed ancestor, never reset by anonymous boxes
	scope: u64
	if len(ctx.frame_stack) > 0 {
		scope = ctx.frame_stack[len(ctx.frame_stack)-1].key_scope
	}
	if tree.nodes[idx].key != 0 { scope = tree.nodes[idx].key }
	cidx := i32(len(tree.containers))
	append(&ctx.frame_stack, Open_Frame{
		node = idx, container_idx = cidx, parent_key = parent_key,
		alpha = scope_alpha(ctx), base_alpha = scope_alpha(ctx),
		disabled = scope_disabled(ctx),
		saved_select_group = ctx.select_group,
		key_scope = scope,
		saved_key_saves = len(ctx.key_saves),
		font = font, font_size = font_size, text_color = text_color,
	})
	append(&ctx.open, idx)
	append(&ctx.open_last, -1)
	// container params tail (written now; child_count finalized at end)
	append(&tree.containers, Container_Entry{node = idx, params = Container_Params{
		pad_top = oo.pad.t, pad_left = oo.pad.l, pad_bottom = oo.pad.b, pad_right = oo.pad.r,
		gap = oo.gap, gap_lines = oo.gap_lines, justify = oo.justify, cross = oo.cross,
		align_content = oo.align_content, child_count = 0,
		wrap_mode = oo.wrap, text_align = oo.text_align,
		max_lines = text_max_lines(oo), ellipsize = oo.ellipsize,
	}})
	return idx
}

// Scoped container helpers: combined with block scoping they close
// their container on every exit path (return/continue/break).
@(deferred_in=end_scope)
row_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { row(ctx, o, loc); return true }
@(deferred_in=end_scope)
column_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { column(ctx, o, loc); return true }
@(deferred_in=end_scope)
overlay_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { overlay(ctx, o, loc); return true }
@(deferred_in=end_scope)
absolute_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { absolute(ctx, o, loc); return true }
@(deferred_in=end_scope)
wrap_row_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { wrap_row(ctx, o, loc); return true }
@(deferred_in=end_scope)
wrap_column_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { wrap_column(ctx, o, loc); return true }
@(deferred_in=end_scope)
inline_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool { inline(ctx, o, loc); return true }
@(deferred_in=end_scope_custom_layout)
custom_layout_scope :: proc(ctx: ^Context, o: Options, lp: Layout_Proc, user: rawptr = nil, loc := #caller_location) -> bool {
	custom_layout(ctx, o, lp, user, loc)
	return true
}
end_scope_custom_layout :: proc(ctx: ^Context, _: Options, _: Layout_Proc, _: rawptr, _: runtime.Source_Code_Location = {}) {
	end(ctx)
}

// custom_layout declares a container solved by `lp`: the
// proc receives Layout_Pass Width/Height/Place invocations and direct
// kids in declaration order. `user` is passed through verbatim.
custom_layout :: proc(ctx: ^Context, o: Options, lp: Layout_Proc, user: rawptr = nil, loc := #caller_location) -> i32 {
	oo := o
	oo.layout_proc = lp
	oo.layout_user = user
	return open_container(ctx, oo, .Custom, loc)
}

end_scope :: proc(ctx: ^Context, _: Options = {}, _: runtime.Source_Code_Location = {}) {
	end(ctx)
}

// label declares a text-bearing leaf and COPIES `text` into the frame
// tree (string copy policy): the caller may reuse or free its
// buffer immediately after the call. The copy lives in the current
// tree's text_bytes stream and is valid until that tree is reset at
// the second following begin_frame (previous-frame reads during the
// next frame's build see it intact). A ~14-byte copy costs ~2 ns;
// copy-by-default removes the dangling-pointer bug class. Layout
// measures via the real text backend when Context.text_cache is set,
// else the injected mock proc.
label :: proc(ctx: ^Context, text: string, o: Options = {}, loc := #caller_location) -> i32 {
	return label_impl(ctx, text, o, true, 0, false, loc)
}

// label_ref is the borrowed-label variant: `text` is NOT copied. The
// caller guarantees the bytes are immutable and stay alive until
// end_frame (string literals, app-model-owned strings, rope chunks).
// Anything else must use label (which copies). Misuse reads freed or
// mutated memory during measure/walk — the failure this split exists
// to make opt-in and explicit, not accidental.
label_ref :: proc(ctx: ^Context, text: string, o: Options = {}, loc := #caller_location) -> i32 {
	return label_impl(ctx, text, o, false, 0, false, loc)
}

text_max_lines :: proc(o: Options) -> u16 {
	if o.max_lines > 0 { return u16(o.max_lines) }
	if o.ellipsize { return 1 }
	return 0
}

// Label_Base is the resolved per-box text style after Open_Frame ambient
// inheritance, box overrides and the default-ink fallback.
Label_Base :: struct {
	font:       t.Font_Id,
	font_size:  Px,
	text_color: Packed_Color,
}

DEFAULT_TEXT_INK :: Packed_Color(0xFF000000) // opaque black, pack_srgb8(0, 0, 0, 255)

resolve_label_base :: proc(ctx: ^Context, o: Options) -> Label_Base {
	amb_size := ctx.measure_font_size
	amb_color: Packed_Color = 0
	if len(ctx.frame_stack) > 0 {
		f := &ctx.frame_stack[len(ctx.frame_stack)-1]
		amb_size = f.font_size
		amb_color = f.text_color
	}
	font := resolve_ambient_font(ctx, o.font)
	if o.weight != nil || o.slant != nil {
		font = resolve_font(ctx, font, o.weight, o.slant)
	}
	sz := o.font_size != 0 ? o.font_size : amb_size
	text_color := o.text_color != 0 ? o.text_color : amb_color
	if text_color == 0 { text_color = DEFAULT_TEXT_INK }
	return Label_Base{font = font, font_size = sz, text_color = text_color}
}

label_impl :: proc(ctx: ^Context, text: string, o: Options, copy_text: bool, tab_columns: u8 = 0, show_tabs := false, loc := #caller_location) -> i32 {
	oo := o
	oo.text = text
	if is_parent_inline(ctx) {
		oo = strip_inline_box_options(oo)
		oo.width = sizing_fit()
		oo.height = sizing_fit()
		oo.max_lines = 0
		oo.ellipsize = false
		oo.text_align = {}
	}
	if oo.width.kind == .Unset {
		oo.width.kind = .Fit
		if oo.width.max == 0 { oo.width.max = inf_px() }
	}
	if oo.height.kind == .Unset {
		oo.height.kind = .Fit
		if oo.height.max == 0 { oo.height.max = inf_px() }
	}
	idx := make_box(ctx, oo, loc)
	if idx < 0 { return idx }
	tree := cur_tree(ctx)
	extra_idx := i32(len(tree.extras))
	stored := text
	text_off: i32 = -1
	text_len: i32 = i32(len(text))
	if copy_text && len(text) > 0 {
		text_off = i32(len(tree.text_bytes))
		append(&tree.text_bytes, text)
		stored = ""
	} else if copy_text {
		// empty text: a zero-length range at the current end (valid)
		text_off = i32(len(tree.text_bytes))
		text_len = 0
	}
	// resolve ambient text style (Open_Frame inheritance, option override)
	base := resolve_label_base(ctx, oo)
	font := base.font
	sz := base.font_size
	text_color := base.text_color
	style := Text_Style{
		line_height = oo.line_height > 0 ? oo.line_height : 0,
		letter_spacing = oo.letter_spacing,
		text_align = oo.text_align,
		hinting = oo.hinting,
		tab_columns = tab_columns,
		show_tabs = show_tabs,
		underline = oo.underline,
	}
	style_idx: i32 = -1
	if style.line_height > 0 || style.letter_spacing != 0 || style.text_align != {} ||
	   style.hinting != .Default || style.tab_columns != 0 || style.show_tabs || style.underline {
		style_idx = i32(len(tree.text_styles))
		append(&tree.text_styles, style)
	}
	entry := Extra_Entry{node = idx, kind = .Text}
	te := Text_Extra{
		text = stored,
		text_off = text_off,
		text_len = text_len,
		style = i32(font),
		shaped = -1,
		style_idx = style_idx,
		packed = transmute(u32)f32(sz),
		max_lines = text_max_lines(oo),
		wrap_mode = oo.wrap,
		color = text_color,
		sel_group = ctx.select_group,
		sel_color = oo.sel_color,
		sel_text_color = oo.sel_text_color,
		spans_idx = -1,
	}
	if oo.has_text_sep {
		te.sep_off = i32(len(tree.text_bytes))
		te.sep_len = i32(len(oo.text_sep))
		append(&tree.text_bytes, oo.text_sep)
		tree.nodes[idx].flags |= 1 << u32(Node_Flag.Has_Text_Sep)
	}
	if len(oo.spans) > 0 {
		// spans are copied into the frame tree (caller slice may be
		// reused immediately — declaration copy contract)
		te.spans_idx = i32(len(tree.text_spans))
		te.spans_cnt = i32(len(oo.spans))
		for i in 0..<len(oo.spans) {
			sp := oo.spans[i]
			assert(sp.start >= 0 && sp.start <= sp.end && sp.end <= i32(len(text)), "text span outside text")
			if i > 0 {
				assert(sp.start >= oo.spans[i-1].end, "text spans must be sorted and apart")
			}
			append(&tree.text_spans, sp)
		}
	}
	entry.data = te
	append(&tree.extras, entry)
	tree.nodes[idx].extra_idx = extra_idx
	return idx
}

// end closes the current container. Over-pop: assert in dev, typed error
// + force-pop in release. Under-pop is caught at end_frame.
end :: proc(ctx: ^Context) {
	if len(ctx.open) == 0 {
		assert(false, "ui.end with no open container")
		record_error(ctx, .Unbalanced)
		return
	}
	t := cur_tree(ctx)
	idx := ctx.open[len(ctx.open)-1]
	t.ends[idx] = i32(len(t.nodes))
	// finalize child_count in O(1) using the container_idx saved at open_container
	{
		ei: i32 = -1
		if len(ctx.frame_stack) > 0 {
			ei = ctx.frame_stack[len(ctx.frame_stack)-1].container_idx
		}
		if ei < 0 || int(ei) >= len(t.containers) || t.containers[ei].node != idx {
			ei = container_entry_index(t, idx)
		}
		if ei >= 0 {
			n := t.nodes[idx].first
			cnt: i32 = 0
			for n != -1 { cnt += 1; n = t.nodes[n].next }
			t.containers[ei].params.child_count = cnt
		}
	}
	if len(ctx.frame_stack) > 0 {
		f := &ctx.frame_stack[len(ctx.frame_stack)-1]
		ctx.select_group = f.saved_select_group
		if len(ctx.key_saves) > f.saved_key_saves {
			resize(&ctx.key_saves, f.saved_key_saves)
		}
	}
	pop(&ctx.open)
	pop(&ctx.open_last)
	pop(&ctx.frame_stack)
}

// --- ambient scopes (alpha/disabled are declaration-time scope
// state on the open frame, never per-box options) ---

// scope_alpha returns the running resolved alpha for subsequently
// declared nodes (top-level alpha outside containers, 1.0 by default).
scope_alpha :: proc(ctx: ^Context) -> f32 {
	if len(ctx.frame_stack) == 0 {
		return ctx.top_alpha_depth > 0 ? ctx.top_alpha : 1.0
	}
	return ctx.frame_stack[len(ctx.frame_stack)-1].alpha
}

// scope_disabled returns the running resolved disabled state.
scope_disabled :: proc(ctx: ^Context) -> bool {
	if len(ctx.frame_stack) == 0 { return false }
	return ctx.frame_stack[len(ctx.frame_stack)-1].disabled
}

// push_alpha multiplies the running alpha for subsequently declared
// siblings in the current container (or top-level roots outside any
// container); expires at end() or pop_alpha(). k is clamped to [0,1].
push_alpha :: proc(ctx: ^Context, k: f32) {
	if layout_mutation_blocked(ctx) { return }
	v := k
	if !(v >= 0) { v = 0 } // reject NaN and negatives
	if v > 1 { v = 1 }
	if len(ctx.frame_stack) == 0 {
		if ctx.top_alpha_depth >= len(ctx.top_alpha_stack) {
			ctx.top_alpha_overflow += 1
			record_error(ctx, .Layout_Contract)
			return
		}
		cur := ctx.top_alpha_depth > 0 ? ctx.top_alpha : 1.0
		ctx.top_alpha_stack[ctx.top_alpha_depth] = cur
		ctx.top_alpha_depth += 1
		ctx.top_alpha = cur * v
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	if f.alpha_depth >= 4 {
		f.alpha_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	f.scope_alpha[f.alpha_depth] = f.alpha
	f.alpha_depth += 1
	f.alpha *= v
}

@(deferred_in=pop_alpha_scope)
alpha_scope :: proc(ctx: ^Context, k: f32) -> bool {
	push_alpha(ctx, k)
	return true
}

pop_alpha_scope :: proc(ctx: ^Context, _: f32) {
	pop_alpha(ctx)
}

// pop_alpha restores the running alpha to the last push_alpha value.
// Pop past the frame base: error-bound, no-op (programming error, but
// recovery must not trap — see end_frame under-pop rule).
pop_alpha :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		if ctx.top_alpha_overflow > 0 {
			ctx.top_alpha_overflow -= 1
			return
		}
		if ctx.top_alpha_depth <= 0 {
			record_error(ctx, .Unbalanced)
			return
		}
		ctx.top_alpha_depth -= 1
		ctx.top_alpha = ctx.top_alpha_stack[ctx.top_alpha_depth]
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	if f.alpha_overflow > 0 {
		f.alpha_overflow -= 1
		return
	}
	if f.alpha_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f.alpha_depth -= 1
	f.alpha = f.scope_alpha[f.alpha_depth]
}

// push_disabled sets the running disabled state for subsequently
// declared siblings (and subtrees). on=false re-enables within a
// disabled ancestor only if pushed inside it (nearest push wins).
push_disabled :: proc(ctx: ^Context, on: bool) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	if f.dis_depth >= 4 {
		f.dis_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	f.scope_dis[f.dis_depth] = f.disabled
	f.dis_depth += 1
	f.disabled = on
}

@(deferred_in=pop_disabled_scope)
disabled_scope :: proc(ctx: ^Context, on: bool) -> bool {
	push_disabled(ctx, on)
	return true
}

pop_disabled_scope :: proc(ctx: ^Context, _: bool) {
	pop_disabled(ctx)
}

pop_disabled :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if len(ctx.frame_stack) == 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f := &ctx.frame_stack[len(ctx.frame_stack)-1]
	if f.dis_overflow > 0 {
		f.dis_overflow -= 1
		return
	}
	if f.dis_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	f.dis_depth -= 1
	f.disabled = f.scope_dis[f.dis_depth]
}

// Input_Channel selects which input channels an inert scope suppresses.
Input_Channel :: enum u8 {
	Pointer,
	Keyboard,
	Wheel,
}

// Input_Channels is a bitset of suppressed input channels.
Input_Channels :: bit_set[Input_Channel; u8]

// INPUT_ALL suppresses every input channel (default for push_inert).
INPUT_ALL :: Input_Channels{.Pointer, .Keyboard, .Wheel}

// scope_inert returns the active suppressed input channels.
scope_inert :: proc(ctx: ^Context) -> Input_Channels {
	return ctx.inert
}

// inert_has reports whether `ch` is currently suppressed.
inert_has :: proc(ctx: ^Context, ch: Input_Channel) -> bool {
	return ch in ctx.inert
}

// push_inert suppresses (`on = true`) or re-enables (`on = false`) the
// selected input channels until the matching pop_inert(). Unlike
// push_disabled, inertness does not change widget visuals or semantic
// Disabled state, and works both before the root container and inside
// containers. Depth is capped at 8 (overflow is error-bound).
push_inert :: proc(ctx: ^Context, on: bool, channels: Input_Channels = INPUT_ALL) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.inert_depth >= len(ctx.inert_stack) {
		ctx.inert_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	ctx.inert_stack[ctx.inert_depth] = ctx.inert
	ctx.inert_depth += 1
	if on {
		ctx.inert |= channels
	} else {
		ctx.inert &= ~channels
	}
}

@(deferred_in=pop_inert_scope)
inert_scope :: proc(ctx: ^Context, on: bool, channels: Input_Channels = INPUT_ALL) -> bool {
	push_inert(ctx, on, channels)
	return true
}

pop_inert_scope :: proc(ctx: ^Context, _: bool, _: Input_Channels) {
	pop_inert(ctx)
}

// pop_inert restores the suppressed input channels to the state before
// the matching push_inert(). Pop past base is error-bound and a no-op.
pop_inert :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.inert_overflow > 0 {
		ctx.inert_overflow -= 1
		return
	}
	if ctx.inert_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	ctx.inert_depth -= 1
	ctx.inert = ctx.inert_stack[ctx.inert_depth]
}

// scope_sem_hidden reports whether subsequently declared nodes are hidden
// from the emitted semantic snapshot.
scope_sem_hidden :: proc(ctx: ^Context) -> bool {
	return ctx.sem_hidden
}

// push_sem_hidden suppresses (`on = true`) or restores (`on = false`)
// semantic emission for subsequently declared nodes until the matching
// pop_sem_hidden(). Unlike Hidden, nodes still lay out and paint normally.
// Depth is capped at 8 (overflow is error-bound).
push_sem_hidden :: proc(ctx: ^Context, on: bool) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.sem_hidden_depth >= len(ctx.sem_hidden_stack) {
		ctx.sem_hidden_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	ctx.sem_hidden_stack[ctx.sem_hidden_depth] = ctx.sem_hidden
	ctx.sem_hidden_depth += 1
	ctx.sem_hidden = on
}

// sem_hidden_scope hides (`on = true`) or reveals (`on = false`) nodes
// declared inside the lexical block from semantic output.
@(deferred_in=pop_sem_hidden_scope)
sem_hidden_scope :: proc(ctx: ^Context, on: bool) -> bool {
	push_sem_hidden(ctx, on)
	return true
}

pop_sem_hidden_scope :: proc(ctx: ^Context, _: bool) {
	pop_sem_hidden(ctx)
}

// pop_sem_hidden restores semantic visibility to the state before the
// matching push_sem_hidden(). Pop past base is error-bound and a no-op.
pop_sem_hidden :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.sem_hidden_overflow > 0 {
		ctx.sem_hidden_overflow -= 1
		return
	}
	if ctx.sem_hidden_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	ctx.sem_hidden_depth -= 1
	ctx.sem_hidden = ctx.sem_hidden_stack[ctx.sem_hidden_depth]
}

// scope_tab_skip reports whether subsequently declared focusable nodes are
// skipped during Tab / Shift+Tab focus traversal.
scope_tab_skip :: proc(ctx: ^Context) -> bool {
	return ctx.tab_skip
}

// push_tab_skip excludes (`on = true`) or includes (`on = false`) subsequently
// declared focusable nodes in Tab / Shift+Tab traversal until the matching
// pop_tab_skip(). Nodes remain clickable and programmatically focusable.
// Depth is capped at 8 (overflow is error-bound).
push_tab_skip :: proc(ctx: ^Context, on: bool) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.tab_skip_depth >= len(ctx.tab_skip_stack) {
		ctx.tab_skip_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	ctx.tab_skip_stack[ctx.tab_skip_depth] = ctx.tab_skip
	ctx.tab_skip_depth += 1
	ctx.tab_skip = on
}

// tab_skip_scope excludes (`on = true`) or re-includes (`on = false`) focusable
// nodes declared inside the lexical block from Tab / Shift+Tab focus traversal.
@(deferred_in=pop_tab_skip_scope)
tab_skip_scope :: proc(ctx: ^Context, on: bool) -> bool {
	push_tab_skip(ctx, on)
	return true
}

pop_tab_skip_scope :: proc(ctx: ^Context, _: bool) {
	pop_tab_skip(ctx)
}

// pop_tab_skip restores tab-traversal skipping to the state before the
// matching push_tab_skip(). Pop past base is error-bound and a no-op.
pop_tab_skip :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.tab_skip_overflow > 0 {
		ctx.tab_skip_overflow -= 1
		return
	}
	if ctx.tab_skip_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	ctx.tab_skip_depth -= 1
	ctx.tab_skip = ctx.tab_skip_stack[ctx.tab_skip_depth]
}

// scope_tab_order returns the active ambient tab-order priority (0 = default
// declaration order; negative values visit before 0, positive values after 0).
scope_tab_order :: proc(ctx: ^Context) -> i32 {
	return ctx.tab_order
}

// push_tab_order sets the ambient tab-order priority for subsequently declared
// focusable nodes until the matching pop_tab_order(). Lower values visit first;
// ties break by declaration order. Depth is capped at 8 (overflow is error-bound).
push_tab_order :: proc(ctx: ^Context, order: i32) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.tab_order_depth >= len(ctx.tab_order_stack) {
		ctx.tab_order_overflow += 1
		record_error(ctx, .Layout_Contract)
		return
	}
	ctx.tab_order_stack[ctx.tab_order_depth] = ctx.tab_order
	ctx.tab_order_depth += 1
	ctx.tab_order = order
}

// tab_order_scope sets the ambient tab-order priority for focusable nodes
// declared inside the lexical block. Lower values visit first; 0 restores
// default declaration order.
@(deferred_in=pop_tab_order_scope)
tab_order_scope :: proc(ctx: ^Context, order: i32) -> bool {
	push_tab_order(ctx, order)
	return true
}

pop_tab_order_scope :: proc(ctx: ^Context, _: i32) {
	pop_tab_order(ctx)
}

// pop_tab_order restores the tab-order priority to the state before the
// matching push_tab_order(). Pop past base is error-bound and a no-op.
pop_tab_order :: proc(ctx: ^Context) {
	if layout_mutation_blocked(ctx) { return }
	if ctx.tab_order_overflow > 0 {
		ctx.tab_order_overflow -= 1
		return
	}
	if ctx.tab_order_depth <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	ctx.tab_order_depth -= 1
	ctx.tab_order = ctx.tab_order_stack[ctx.tab_order_depth]
}

// Scope_Mark snapshots the declaration-time scope stack depths of a Context
// so an error boundary (e.g. a JS subtree or fallible sub-render) can cleanly
// unwind leaked containers, key scopes, alpha/disabled/inert pushes, and
// selection groups without corrupting the enclosing frame.
Scope_Mark :: struct {
	open_depth:           int,
	key_saves_len:        int,
	frame_key_scope:      u64,
	frame_alpha:          f32,
	frame_alpha_depth:    i32,
	frame_alpha_overflow: i32,
	frame_disabled:       bool,
	frame_dis_depth:      i32,
	frame_dis_overflow:   i32,
	top_alpha:            f32,
	top_alpha_depth:      i32,
	top_alpha_overflow:   i32,
	inert:                Input_Channels,
	inert_depth:          i32,
	inert_overflow:       i32,
	sem_hidden:           bool,
	sem_hidden_depth:     i32,
	sem_hidden_overflow:  i32,
	tab_skip:             bool,
	tab_skip_depth:       i32,
	tab_skip_overflow:    i32,
	tab_order:            i32,
	tab_order_depth:      i32,
	tab_order_overflow:   i32,
	select_group:         u32,
}

// scope_mark captures the current declaration-time scope depths for a later
// scope_unwind call within the same frame.
scope_mark :: proc(ctx: ^Context) -> Scope_Mark {
	m := Scope_Mark{
		open_depth          = len(ctx.open),
		key_saves_len       = len(ctx.key_saves),
		top_alpha           = ctx.top_alpha,
		top_alpha_depth     = ctx.top_alpha_depth,
		top_alpha_overflow  = ctx.top_alpha_overflow,
		inert               = ctx.inert,
		inert_depth         = ctx.inert_depth,
		inert_overflow      = ctx.inert_overflow,
		sem_hidden          = ctx.sem_hidden,
		sem_hidden_depth    = ctx.sem_hidden_depth,
		sem_hidden_overflow = ctx.sem_hidden_overflow,
		tab_skip            = ctx.tab_skip,
		tab_skip_depth      = ctx.tab_skip_depth,
		tab_skip_overflow   = ctx.tab_skip_overflow,
		tab_order           = ctx.tab_order,
		tab_order_depth     = ctx.tab_order_depth,
		tab_order_overflow  = ctx.tab_order_overflow,
		select_group        = ctx.select_group,
	}
	if len(ctx.frame_stack) > 0 {
		f := &ctx.frame_stack[len(ctx.frame_stack)-1]
		m.frame_key_scope = f.key_scope
		m.frame_alpha = f.alpha
		m.frame_alpha_depth = f.alpha_depth
		m.frame_alpha_overflow = f.alpha_overflow
		m.frame_disabled = f.disabled
		m.frame_dis_depth = f.dis_depth
		m.frame_dis_overflow = f.dis_overflow
	}
	return m
}

// scope_unwind closes any containers opened after `mark` and restores ambient
// key, alpha, disabled, inert, and selection-group scopes to their saved state.
// Returns the number of leaked containers closed. Must be called in the same
// frame as scope_mark.
scope_unwind :: proc(ctx: ^Context, mark: Scope_Mark) -> int {
	if layout_mutation_blocked(ctx) { return 0 }
	closed := 0
	for len(ctx.open) > mark.open_depth {
		end(ctx)
		closed += 1
	}
	if mark.open_depth > 0 && len(ctx.frame_stack) == mark.open_depth {
		f := &ctx.frame_stack[mark.open_depth-1]
		if len(ctx.key_saves) > mark.key_saves_len {
			resize(&ctx.key_saves, mark.key_saves_len)
		}
		f.key_scope = mark.frame_key_scope
		f.alpha = mark.frame_alpha
		f.alpha_depth = mark.frame_alpha_depth
		f.alpha_overflow = mark.frame_alpha_overflow
		f.disabled = mark.frame_disabled
		f.dis_depth = mark.frame_dis_depth
		f.dis_overflow = mark.frame_dis_overflow
	} else if mark.open_depth == 0 && len(ctx.key_saves) > mark.key_saves_len {
		resize(&ctx.key_saves, mark.key_saves_len)
	}
	ctx.top_alpha = mark.top_alpha
	ctx.top_alpha_depth = mark.top_alpha_depth
	ctx.top_alpha_overflow = mark.top_alpha_overflow
	ctx.inert = mark.inert
	ctx.inert_depth = mark.inert_depth
	ctx.inert_overflow = mark.inert_overflow
	ctx.sem_hidden = mark.sem_hidden
	ctx.sem_hidden_depth = mark.sem_hidden_depth
	ctx.sem_hidden_overflow = mark.sem_hidden_overflow
	ctx.tab_skip = mark.tab_skip
	ctx.tab_skip_depth = mark.tab_skip_depth
	ctx.tab_skip_overflow = mark.tab_skip_overflow
	ctx.tab_order = mark.tab_order
	ctx.tab_order_depth = mark.tab_order_depth
	ctx.tab_order_overflow = mark.tab_order_overflow
	ctx.select_group = mark.select_group
	return closed
}


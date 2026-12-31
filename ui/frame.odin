package ui

import r "chiib:render"
import t "chiib:text"

// One generation of the declaration output. Two instances live in every
// Context (double-buffered): the previous frame stays read-only during
// declaration, which is what makes last_rect/last_size/last_content and
// signal resolution exact with zero copies.
// Sparse per-node tab-order override (emitted only when non-zero on a focusable node).
Tab_Index_Entry :: struct {
	node:      i32,
	tab_index: i32,
}

Frame_Tree :: struct {
	nodes:    [dynamic]Node,
	bgs:      [dynamic]Packed_Color,
	decl:     [dynamic]Decl,
	rects:    [dynamic]Rect,
	sizes:    [dynamic]Vec2,
	content:  [dynamic]Vec2,
	ends:     [dynamic]i32,
	zs:       [dynamic]u8,
	extras:   [dynamic]Extra_Entry,   // sparse component extras
	layouts:  [dynamic]Layout_Entry,  // sparse custom-layout entries
	alpha_changes: [dynamic]Alpha_Change,
	tab_indices:   [dynamic]Tab_Index_Entry, // sparse non-zero tab_index overrides (sorted by node)
	walk_decor: [dynamic]Walk_Decor_Entry,
	pos_decor:  [dynamic]Pos_Decor_Entry,
	containers: [dynamic]Container_Entry,
	kid_scratch: [dynamic]i32, // bump arena for children_of; cleared per solve
	path_pts:  [dynamic]Vec2, // flattened path points (Path_Extra ranges)
	path_starts: [dynamic]i32, // subpath start indices (Path_Extra ranges)
	text_spans: [dynamic]Text_Span, // per-extra color spans (Text_Extra ranges)
	text_styles: [dynamic]Text_Style, // sparse per-box text style records
	text_marks: [dynamic]Text_Mark, // bands behind text (mark_text + areas)
	text_bytes: [dynamic]u8, // label() string copies (frame-arena; reset at swap)
	effects:    [dynamic]Effect_Record, // effect/gradient declarations (sparse)
	grad_stops: [dynamic]r.Gradient_Stop, // backing for Effect_Record stop ranges
	custom_bytes: [dynamic]u8, // backing for Custom_Shader_Extra ranges
	sem_decls: [dynamic]Sem_Decl_Entry, // sparse semantic declarations (walk emits)
	sem_bytes: [dynamic]u8, // backing for sem_decls string ranges
	subsurfaces: [dynamic]Subsurface_Decl_Entry, // sparse subsurface declarations (walk emits)
	inline_frags: [dynamic]Inline_Frag, // solved fragments for inline text/group nodes
	inline_ellipses: [dynamic]Inline_Ellipsis, // truncation ellipses for inline containers
	debug_nodes:   [dynamic]Debug_Node_Info, // sparse dev debug names/locations (CHIIB_INSPECT)
	profile_spans: [dynamic]Profile_Span,    // frame-local profile spans (CHIIB_INSPECT)
	profile_overflow: u32,                   // dropped spans past depth/count cap
	has_isolate_z: bool,                     // true iff any node in this tree sets .Isolate_Z
}

Container_Entry :: struct {
	node:   i32,
	params: Container_Params,
}

Alpha_Change :: struct {
	node:  i32,
	alpha: f32, // absolute resolved scope alpha
}

// Walk_Decor is the walk-pass half of a node's decor (border, per-
// corner radii, shadow, paint transform), sparse and indexed by the
// node's decor_idx. Walk-only fields: position/input never reads it.
Walk_Decor :: struct {
	border_color: Packed_Color, // 0 = no border
	border_w:     Px,
	radii:        [4]Px, // tl, tr, br, bl (uniform form fills all four)
	shadow_color: Packed_Color, // 0 = no shadow
	shadow_blur:  Px,
	shadow_dy:    Px,
	shadow_dx:    Px,
	rotation:          f32, // radians about rect center (y-down); 0 = none
	squish:            f32, // 0..1 shrink at paint (scale = 1 - squish); 0 = none
	squish_at:         Squish_At,
	paint_offset:      Vec2, // paint-only translation in physical px; {0,0} = none
	paint_offset_frac: Vec2, // paint-only translation as fraction of node solved size; {0,0} = none
	paint_scale:       f32, // paint-only uniform scale about squish_at; 0 = 1.0 (none), >0 clamped >= 0.01
}

// Pos_Decor is the position/input half (floats, fixed positions).
// Position writes stamp_clip for Bound-clipped floats (the one
// sanctioned post-declaration write).
Pos_Decor :: struct {
	fixed_pos:  Vec2, // .absolute kid offset (single source of truth)
	anchor_key: u64,
	anchor_at:  Anchor_At, // TopLeft/TopRight/BottomLeft/BottomRight/Above/Below/AboveEnd/BelowEnd
	anchor_dx:  Px,
	anchor_dy:  Px,
	keep_inside: bool,
	is_float:   bool,
	stamp_clip: i32, // written by position for Bound floats; -1 = none
	sticky_top: Px,
	sticky_bottom: Px,
	sticky_top_set: bool,
	sticky_bottom_set: bool,
	overlap_lead: Px,
	overlap_trail: Px,
}

// Squish_At names the pivot a squish scales about.
Squish_At :: enum u8 { Center, TopLeft, TopRight, BottomLeft, BottomRight }

// Anchor_At names the anchor corner/edge for a float.
// Corner forms are inward-positive from that corner; Above/Below
// (and End twins) place outside the anchor on that side.
Anchor_At :: enum u8 {
	TopLeft,
	TopRight,
	BottomLeft,
	BottomRight,
	Above,
	Below,
	AboveEnd,
	BelowEnd,
}
Walk_Decor_Entry :: struct { node: i32, data: Walk_Decor }
Pos_Decor_Entry :: struct { node: i32, data: Pos_Decor }

Extra_Kind :: enum u8 { None, Text, Texture, Path, Custom, Effect, Custom_Shader }
Extra_Entry :: struct { node: i32, kind: Extra_Kind, pad: [3]u8, data: Extra }
Extra :: union {
	Text_Extra,
	Texture_Extra,
	Path_Extra,
	Custom_Extra,
	Effect_Extra,
	Custom_Shader_Extra,
}
Text_Extra :: struct {
	// text storage: label() copies into the owning tree's text_bytes
	// stream (text_off >= 0, text_len bytes; `text` field unused then);
	// label_ref borrows (text_off == -1, `text` is the borrowed string).
	// A string header into a growing dynamic would dangle on realloc —
	// use ranges, not headers.
	text:       string,
	text_off:   i32,
	text_len:   i32,
	style:      i32,
	shaped:     i32,
	packed:     u32, // font-size bits (f32 reinterpreted)
	max_lines:  u16,
	wrap_mode:  Wrap_Mode,
	_:          u8,
	text_w:     Px,
	style_idx:  i32, // start into Frame_Tree.text_styles (-1 = defaults)
	sel_group:  u32, // selection group snapshot at declaration
	spans_idx:  i32, // start into Frame_Tree.text_spans (-1 = none)
	spans_cnt:  i32,
	sel_lo:     i32, // selection byte range for tint/bands (lo==hi = none)
	sel_hi:     i32,
	color:      Packed_Color, // glyph tint (packed sRGB8; decoded at walk)
	sel_color: Packed_Color, // selection band fill (0 = transparent band)
	sel_text_color: Packed_Color, // selected-glyph tint (0 = keep color)
	sep_off:    i32, // separator range in text_bytes (valid iff Has_Text_Sep)
	sep_len:    i32,
}

// extra_text resolves an extra's text from its owning tree (copied
// range or borrowed string). Callers pass the tree that owns the
// extra (current for this frame's extras, previous for last frame's).
extra_text :: proc(tt: ^Frame_Tree, te: ^Text_Extra) -> string {
	if te.text_off >= 0 {
		return string(tt.text_bytes[te.text_off:te.text_off + te.text_len])
	}
	return te.text
}

// extra_text_sep resolves a Text_Extra's declared separator from the
// tree's copied bytes (empty when the separator is unset).
extra_text_sep :: proc(tt: ^Frame_Tree, te: ^Text_Extra) -> string {
	if te.sep_len <= 0 { return "" }
	return string(tt.text_bytes[te.sep_off:te.sep_off + te.sep_len])
}

// node_walk_decor returns the node's Walk_Decor entry or nil.
node_walk_decor :: proc(tt: ^Frame_Tree, idx: i32) -> ^Walk_Decor {
	if !node_flag(&tt.nodes[idx], .Has_Walk_Decor) { return nil }
	di := tt.nodes[idx].decor_idx
	if di < 0 || int(di) >= len(tt.walk_decor) { return nil }
	return &tt.walk_decor[di].data
}

// node_pos_decor returns the node's Pos_Decor entry or nil.
node_pos_decor :: proc(tt: ^Frame_Tree, idx: i32) -> ^Pos_Decor {
	if !node_flag(&tt.nodes[idx], .Has_Pos_Decor) { return nil }
	di := tt.nodes[idx].decor_idx
	if di < 0 || int(di) >= len(tt.pos_decor) { return nil }
	return &tt.pos_decor[di].data
}

// node_fixed_pos returns the node's .Absolute offset ({0,0} when unset).
node_fixed_pos :: proc(tt: ^Frame_Tree, idx: i32) -> Vec2 {
	pd := node_pos_decor(tt, idx)
	if pd == nil { return {} }
	return pd.fixed_pos
}

// set_node_fixed_pos writes a node's .Absolute offset, creating the
// sparse decor pair when needed (post-build adjustment, e.g. scroll
// wheel offset compensation).
set_node_fixed_pos :: proc(tt: ^Frame_Tree, idx: i32, pos: Vec2) {
	n := &tt.nodes[idx]
	if n.decor_idx >= 0 && int(n.decor_idx) < len(tt.pos_decor) {
		tt.pos_decor[n.decor_idx].data.fixed_pos = pos
		n.flags |= 1 << u32(Node_Flag.Has_Pos_Decor)
		return
	}
	if pos == {} { return }
	di := i32(len(tt.walk_decor))
	n.decor_idx = di
	n.flags |= 1 << u32(Node_Flag.Has_Pos_Decor)
	append(&tt.walk_decor, Walk_Decor_Entry{node = idx})
	append(&tt.pos_decor, Pos_Decor_Entry{node = idx, data = Pos_Decor{fixed_pos = pos, stamp_clip = -1}})
}

// Text_Style is the sparse per-box text style record indexed by
// Text_Extra.style_idx; zero values are the defaults. tab_columns and
// show_tabs are internal editor overrides (not exposed on Options) so
// editor row labels shape the same tab glyphs as the line map.
Text_Style :: struct {
	line_height:    Px,
	letter_spacing: f32,
	text_align:     Align2,
	hinting:        Hinting_Mode,
	tab_columns:    u8,
	show_tabs:      bool,
	underline:      bool,
}

// Inline_Frag is one visual line fragment of a fragmented inline node
// (inline text run or nested inline group). Atomic inline boxes have no
// record: their Node.rect is exact. Text fragments carry line-visible byte/
// glyph ranges; group fragments carry only rect/baseline.
Inline_Frag :: struct {
	node:          i32,
	line:          i32,
	rect:          Rect,
	baseline:      Px, // offset from rect.y to the shared baseline
	text:          bool,
	byte_start:    i32,
	vis_byte_end:  i32,
	byte_end:      i32,
	glyph_start:   i32,
	vis_glyph_end: i32,
	glyph_end:     i32,
	width:         f32,
}

// Inline_Ellipsis is the truncation ellipsis drawn at the end of an inline
// container's last kept line. It is not part of any Text_Extra.
Inline_Ellipsis :: struct {
	node:           i32, // owning inline container
	line:           i32,
	rect:           Rect,
	baseline:       Px, // offset from rect.y
	font:           t.Font_Id,
	size:           Px,
	color:          Packed_Color,
	hinting:        Hinting_Mode,
	letter_spacing: f32,
	width:          f32,
	ascent:         f32,
	descent:        f32,
	line_h:         f32,
	shaped:         i32, // cached text.Cache shaped-run slot (-1 if unshaped)
}

// Text_Span styles a byte range of one text extra's text. Spans are
// sorted, non-overlapping (caller contract, asserted at declaration
// in dev); color is packed sRGB8, decoded to linear at the walk — the
// one conversion boundary. font/font_size override shaping geometry;
// font is a resolved role (Rich_Text derives weight/slant overrides via
// ui.resolve_font before attaching). weight/slant remain carried metadata
// for callers/diagnostics (0/nil = inherit box). A span matching the box
// style keeps the box's single shaped run, so color-only recolor never
// re-shapes.
Text_Span :: struct {
	start:     i32, // byte offset in the extra's text
	end:       i32,
	color:     Packed_Color,
	font:      t.Font_Id, // 0 = box font
	font_size: Px, // 0 = box size
	weight:    u16, // metadata: 0 = box weight
	slant:     Maybe(t.Font_Slant), // metadata: nil = box slant
	underline: bool,
}

// Text_Mark is a band painted behind a text node's bytes (a search
// match, an area selection's sibling marks). Node-indexed, appended
// during build (mark_text) or stamped by area resolution; the walk
// emits the band rects before the node's text record.
Text_Mark :: struct {
	node:  i32,
	lo:    i32,
	hi:    i32,
	color: [4]f32, // straight linear (render.Color space)
}
Texture_Extra :: struct {
	idx:    u32, // registry index (shell-owned texture table)
	gen:    u32, // generation stamp; stale handles draw nothing
	tint:   [4]f32, // straight linear tint multiplier (render.Color)
	packed: u32, // fit/align/filter/address flags (render wire enums)
	nat_w:  Px, // natural size px
	nat_h:  Px,
}
Path_Extra :: struct {
	// Flattened polygon points live in the frame tree's path-arena
	// stream (path_pts), never a per-extra dynamic: reset_tree must
	// reclaim everything with clear() alone (no per-extra frees).
	pts_off:    i32, // offset into Frame_Tree.path_pts
	pts_cnt:    i32,
	starts_off: i32, // offset into Frame_Tree.path_starts
	starts_cnt: i32,
	fill:       [4]f32, // straight linear
	stroke_color: [4]f32, // straight linear; a=0 = no stroke
	stroke_width: Px,
	packed:     u32, // rule+closed+cap+join flags (render wire enums)
}
Custom_Extra :: struct {
	draw: Draw_Proc,
	user: rawptr,
}
// Effect_Extra indexes the owning tree's effects stream (compact so the
// Extra union never widens past Text_Extra).
Effect_Extra :: struct {
	index: i32,
}
// Custom_Shader_Extra carries a custom shader id and a byte range
// into Frame_Tree.custom_bytes.
Custom_Shader_Extra :: struct {
	shader_id: u32,
	data_off:  i32,
	data_len:  i32,
}

Layout_Entry :: struct {
	node:        i32,
	layout_proc: Layout_Proc,
	user:        rawptr,
}

reset_tree :: proc(t: ^Frame_Tree) {
	clear(&t.nodes)
	clear(&t.bgs)
	clear(&t.decl)
	clear(&t.rects)
	clear(&t.sizes)
	clear(&t.content)
	clear(&t.ends)
	clear(&t.zs)
	clear(&t.extras)
	clear(&t.layouts)
	clear(&t.alpha_changes)
	clear(&t.tab_indices)
	clear(&t.walk_decor)
	clear(&t.pos_decor)
	clear(&t.containers)
	clear(&t.kid_scratch)
	clear(&t.path_pts)
	clear(&t.path_starts)
	clear(&t.text_spans)
	clear(&t.text_styles)
	clear(&t.text_marks)
	clear(&t.text_bytes)
	clear(&t.effects)
	clear(&t.grad_stops)
	clear(&t.custom_bytes)
	clear(&t.sem_decls)
	clear(&t.sem_bytes)
	clear(&t.subsurfaces)
	clear(&t.inline_frags)
	clear(&t.inline_ellipses)
	clear(&t.debug_nodes)
	clear(&t.profile_spans)
	t.profile_overflow = 0
	t.has_isolate_z = false
}

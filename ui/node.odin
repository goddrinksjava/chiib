package ui

// Entity core: exactly 32 bytes. Threading (parent/first/next), direct
// component indices, whole u64 identity key, resolved ambient flags.
// No app pointer, no packed enums (those live in Decl/solved streams),
// no per-kind payloads; rare data lives in component streams.
Node :: struct #align(8) {
	parent:    i32, // -1 = root
	first:     i32, // -1 = leaf
	next:      i32, // -1 = last sibling
	extra_idx: i32, // -1 = bare box (no paint primitive)
	key:       u64, // 0 = anonymous, never hit-testable
	flags:     u32, // bit_set below
	decor_idx: i32, // -1 = no decor
}

Node_Flag :: enum u32 {
	Floating,
	Focusable,
	Disabled, // resolved scope snapshot
	No_Select,
	Sticky,
	Level_Lift,
	Has_Walk_Decor,
	Has_Pos_Decor,
	Has_Overlap,
	Text_Holder, // text_input/editor outer box: focus_is_text + tab gating
	Has_Text_Sep, // Text_Extra.sep is set (vs the platform default)
	Ellipsize, // text truncation draws the ellipsis trailer
	Inert_Pointer, // suppressed pointer hit/focus (inert scope snapshot)
	Inert_Keyboard, // suppressed keyboard/tab/text (inert scope snapshot)
	Inert_Wheel, // suppressed wheel scrolling (inert scope snapshot)
	Has_Subsurface, // sparse Subsurface_Decl_Entry exists for this box
	Hidden, // resolved post-layout state: truncated inline overflow, never painted/hit/focused
	Drop_Target, // accepts incoming drags: drop_target_at / Signal.drop_hover
	Sem_Hidden, // suppressed from semantic output (sem_hidden scope snapshot)
	Isolate_Z, // stacking-context boundary: subtree paints/hits atomically at its own (z, level)
	No_Tab, // excluded from Tab / Shift+Tab focus traversal (tab_skip scope or Options.tab_skip)
}

node_flag :: proc(n: ^Node, f: Node_Flag) -> bool {
	return (n.flags & (1 << u32(f))) != 0
}

/*
Decl header layout (u32):
  bits 0..2   w_kind (Sizing_Kind)
  bits 3..5   h_kind
  bits 6..7   align_self (0 inherit, 1 start, 2 center, 3 end)
  bit  20     align_self = stretch (resolved at solve)
  bits 8..11  wheel_recv (up/down/left/right)
  bit  12     clickable
  bits 13..14 hit_mode
  bits 15..16 clip mode
  bits 17..19 layout kind
  bits 21..23 inline_align
  bits 24..31 spare (asserted zero in tests)
*/

Sizing_Kind :: enum u8 {
	Unset,
	Fit,
	Fixed,
	Grow,
	Fill,
	Pct,
}

Layout_Kind :: enum u8 {
	Overlay,
	Flow_X,
	Flow_Y,
	Wrap_X,
	Wrap_Y,
	Absolute,
	Custom,
	Inline,
}

Hit_Mode :: enum u8 {
	Auto,
	Stop,
	Pass,
	Ignore,
}

Clip_Mode :: enum u8 {
	None,
	Local,
	Bound,
}

Align_Self :: enum u8 {
	Inherit,
	Start,
	Center,
	End,
	Stretch, // container cross or per-kid override: pin Fit to inner cross
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Between,
	Around,
	Evenly,
}

Align_Content :: enum u8 {
	Start,
	Center,
	End,
	Between,
	Around,
	Evenly,
	Stretch,
}

// Overlap shifts a child before the flow cursor (lead) and gives back
// space after its extent (trail); negative values push the other way.
Overlap :: struct {
	lead, trail: Px,
}

// One Decl per box, 32 bytes. Header packs kinds+flags; values separate
// so measure never drags the header's hit/walk bits through cache.
Decl :: struct #align(8) {
	header:  u32,
	w_value: Px,
	w_min:   Px,
	w_max:   Px,
	h_value: Px,
	h_min:   Px,
	h_max:   Px,
	shrink:  f32,
}

// Container tail: pad/gap/justify live with containers only. Stored in a
// parallel sparse stream keyed by node index (containers are a minority
// in deep trees; leaves pay zero). child_count written at end().
Container_Params :: struct {
	pad_top, pad_left, pad_bottom, pad_right: Px,
	gap:          Px,
	gap_lines:    Px,
	justify:      Justify,
	cross:        Align_Self,
	align_content: Align_Content,
	child_count:   i32,
	wrap_mode:     Wrap_Mode,
	text_align:    Align2,
	max_lines:     u16,
	ellipsize:     bool,
	_:             u8,
}

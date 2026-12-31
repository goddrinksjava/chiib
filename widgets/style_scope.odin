package widgets

// Widget-layer style and theme scopes. Scopes are declaration-time only and
// never touch core boxes; they live in frame-arena nodes referenced from
// opaque per-frame Context extension slots and resolve widget defaults in the
// priority order: explicit widget parameters > nearest property scope >
// nearest theme scope > theme_dark().

import "base:runtime"
import "core:mem"
import t "chiib:text"
import ui "chiib:ui"

// Style_Overrides carries optional generic widget style properties. A nil
// field inherits from outer property scopes, the active theme, or the default
// theme.
Style_Overrides :: struct {
	font:            Maybe(t.Font_Id),
	font_size:       Maybe(ui.Px),
	text_color:      Maybe(ui.Packed_Color),
	weight:          Maybe(u16),
	slant:           Maybe(t.Font_Slant),
	letter_spacing:  Maybe(f32),
	line_height:     Maybe(ui.Px),
	hinting:         Maybe(ui.Hinting_Mode),
	selection_color: Maybe(ui.Packed_Color),
	selection_text_color: Maybe(ui.Packed_Color),
	background:      Maybe(ui.Packed_Color),
	border:          Maybe(ui.Packed_Color),
	border_w:        Maybe(ui.Px),
	radius:          Maybe(ui.Px),
	caret_color:     Maybe(ui.Packed_Color),
}

@(private = "file")
STYLE_PROP_EXT :: u64(0x5354594C455F0001)
@(private = "file")
STYLE_THEME_EXT :: u64(0x5354594C455F0002)
@(private = "file")
STYLE_EDITOR_EXT :: u64(0x5354594C455F0003)

@(private = "file")
Property_Node :: struct {
	parent:    ^Property_Node,
	overrides: Style_Overrides,
}

@(private = "file")
Theme_Node :: struct {
	parent: ^Theme_Node,
	theme:  ^Theme,
}

@(private = "file")
current_property_node :: proc(ctx: ^ui.Context) -> ^Property_Node {
	return cast(^Property_Node)ui.context_ext_get(ctx, STYLE_PROP_EXT)
}

@(private = "file")
current_theme_node :: proc(ctx: ^ui.Context) -> ^Theme_Node {
	return cast(^Theme_Node)ui.context_ext_get(ctx, STYLE_THEME_EXT)
}

@(private = "file")
default_theme_cached: Theme

@(init)
init_default_theme :: proc "contextless" () {
	context = {}
	default_theme_cached = theme_dark()
}

@(private = "file")
push_property_overrides :: proc(ctx: ^ui.Context, overrides: Style_Overrides) {
	parent := current_property_node(ctx)
	merged := parent != nil ? parent.overrides : Style_Overrides{}
	if v, ok := overrides.font.?; ok { merged.font = v }
	if v, ok := overrides.font_size.?; ok { merged.font_size = v }
	if v, ok := overrides.text_color.?; ok { merged.text_color = v }
	if v, ok := overrides.weight.?; ok { merged.weight = v }
	if v, ok := overrides.slant.?; ok { merged.slant = v }
	if v, ok := overrides.letter_spacing.?; ok { merged.letter_spacing = v }
	if v, ok := overrides.line_height.?; ok { merged.line_height = v }
	if v, ok := overrides.hinting.?; ok { merged.hinting = v }
	if v, ok := overrides.selection_color.?; ok { merged.selection_color = v }
	if v, ok := overrides.selection_text_color.?; ok { merged.selection_text_color = v }
	if v, ok := overrides.background.?; ok { merged.background = v }
	if v, ok := overrides.border.?; ok { merged.border = v }
	if v, ok := overrides.border_w.?; ok { merged.border_w = v }
	if v, ok := overrides.radius.?; ok { merged.radius = v }
	if v, ok := overrides.caret_color.?; ok { merged.caret_color = v }
	node := new(Property_Node, ui.frame_allocator(ctx))
	node^ = Property_Node{parent = parent, overrides = merged}
	ui.context_ext_set(ctx, STYLE_PROP_EXT, rawptr(node))
}

@(private = "file")
pop_property_overrides :: proc(ctx: ^ui.Context) {
	cur := current_property_node(ctx)
	if cur != nil { ui.context_ext_set(ctx, STYLE_PROP_EXT, rawptr(cur.parent)) }
}

// style_push pushes optional generic style overrides until a matching style_pop.
style_push :: proc(ctx: ^ui.Context, overrides: Style_Overrides) {
	push_property_overrides(ctx, overrides)
}

// style_pop restores the enclosing generic style override scope.
style_pop :: proc(ctx: ^ui.Context) {
	pop_property_overrides(ctx)
}

// style_scope applies optional generic style overrides to subsequent widget
// declarations in lexical scope. Deferred close restores the enclosing scope.
@(deferred_in=style_scope_end)
style_scope :: proc(ctx: ^ui.Context, overrides: Style_Overrides) -> bool {
	push_property_overrides(ctx, overrides)
	return true
}

style_scope_end :: proc(ctx: ^ui.Context, _: Style_Overrides) {
	pop_property_overrides(ctx)
}

// theme_push makes `theme` the active theme until a matching theme_pop.
theme_push :: proc(ctx: ^ui.Context, theme: ^Theme) {
	node := new(Theme_Node, ui.frame_allocator(ctx))
	node^ = Theme_Node{parent = current_theme_node(ctx), theme = theme}
	ui.context_ext_set(ctx, STYLE_THEME_EXT, rawptr(node))
}

// theme_pop restores the enclosing theme scope.
theme_pop :: proc(ctx: ^ui.Context) {
	cur := current_theme_node(ctx)
	if cur != nil { ui.context_ext_set(ctx, STYLE_THEME_EXT, rawptr(cur.parent)) }
}

// theme_scope makes `theme` the active theme for subsequent widget
// declarations in lexical scope. The pointer is borrowed for the scope's
// lifetime; nested themes restore structurally.
@(deferred_in=theme_scope_end)
theme_scope :: proc(ctx: ^ui.Context, theme: ^Theme) -> bool {
	theme_push(ctx, theme)
	return true
}

theme_scope_end :: proc(ctx: ^ui.Context, _: ^Theme) {
	theme_pop(ctx)
}

// theme_default returns the default dark theme.
theme_default :: proc() -> Theme {
	return theme_dark()
}

// current_theme returns the nearest active theme scope, or theme_default()
// when none is active.
current_theme :: proc(ctx: ^ui.Context) -> Theme {
	return current_theme_ptr(ctx)^
}

@(private)
current_theme_ptr :: proc(ctx: ^ui.Context) -> ^Theme {
	if n := current_theme_node(ctx); n != nil && n.theme != nil { return n.theme }
	return &default_theme_cached
}

@(private)
active_style_overrides :: proc(ctx: ^ui.Context) -> (Style_Overrides, bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides, true }
	return {}, false
}

// apply_scope_overrides applies active Style_Overrides fields onto any non-nil
// style field pointers in a single context_ext_get lookup.
@(private)
apply_scope_overrides :: proc(
	ctx: ^ui.Context,
	font: ^t.Font_Id = nil,
	font_size: ^ui.Px = nil,
	text_color: ^ui.Packed_Color = nil,
	bg: ^ui.Packed_Color = nil,
	border: ^ui.Packed_Color = nil,
	border_w: ^ui.Px = nil,
	radius: ^ui.Px = nil,
) {
	ov, ok := active_style_overrides(ctx)
	if !ok { return }
	if font != nil { if v, vok := ov.font.?; vok { font^ = v } }
	if font_size != nil { if v, vok := ov.font_size.?; vok { font_size^ = v } }
	if text_color != nil { if v, vok := ov.text_color.?; vok { text_color^ = v } }
	if bg != nil { if v, vok := ov.background.?; vok { bg^ = v } }
	if border != nil { if v, vok := ov.border.?; vok { border^ = v } }
	if border_w != nil { if v, vok := ov.border_w.?; vok { border_w^ = v } }
	if radius != nil { if v, vok := ov.radius.?; vok { radius^ = v } }
}

@(private = "file")
bytes_all_zero :: proc(b: []u8) -> bool {
	for x in b { if x != 0 { return false } }
	return true
}

@(private = "file")
merge_style_raw :: proc(dst, src: rawptr, ti: ^runtime.Type_Info) {
	base := runtime.type_info_base(ti)
	s, ok := base.variant.(^runtime.Type_Info_Struct)
	if !ok { return }
	d_bytes := ([^]u8)(dst)
	s_bytes := ([^]u8)(src)
	for i in 0 ..< int(s.field_count) {
		ft := s.types[i]
		off := s.offsets[i]
		sz := ft.size
		if sz <= 0 { continue }
		src_slice := s_bytes[off : off + uintptr(sz)]
		if bytes_all_zero(src_slice) { continue }
		fbase := runtime.type_info_base(ft)
		if _, is_struct := fbase.variant.(^runtime.Type_Info_Struct); is_struct {
			merge_style_raw(rawptr(&d_bytes[off]), rawptr(&s_bytes[off]), ft)
		} else {
			mem.copy(rawptr(&d_bytes[off]), rawptr(&s_bytes[off]), sz)
		}
	}
}

// merge_style merges non-zero fields of `explicit` over `def`, recursively
// for nested structs. Zero-overhead fast path when `explicit == {}`, and zero
// heap allocations.
@(private)
merge_style :: proc(explicit, def: $T) -> T {
	if explicit == {} { return def }
	out := def
	exp := explicit
	merge_style_raw(rawptr(&out), rawptr(&exp), type_info_of(T))
	return out
}

@(private)
widget_focused :: #force_inline proc(ctx: ^ui.Context, key: u64, disabled: bool) -> bool {
	return !disabled && !ui.inert_has(ctx, .Keyboard) && ui.focus_visible(ctx, key)
}

@(private)
anim_wake :: #force_inline proc(ctx: ^ui.Context, key: u64, target, half_life_ms, eps: f32) -> f32 {
	k := ui.anim(ctx, key, target, half_life_ms, eps)
	if k != target { ui.wake_next_frame(ctx) }
	return k
}

@(private)
anim_from_wake :: #force_inline proc(ctx: ^ui.Context, key: u64, from, target, half_life_ms, eps: f32) -> f32 {
	k := ui.anim_from(ctx, key, from, target, half_life_ms, eps)
	if k != target { ui.wake_next_frame(ctx) }
	return k
}

@(private = "file")
pop_color_scope_end :: proc(ctx: ^ui.Context, _: ui.Packed_Color) { pop_property_overrides(ctx) }
@(private = "file")
pop_px_scope_end :: proc(ctx: ^ui.Context, _: ui.Px) { pop_property_overrides(ctx) }
@(private = "file")
pop_font_scope_end :: proc(ctx: ^ui.Context, _: t.Font_Id) { pop_property_overrides(ctx) }
@(private = "file")
pop_u16_scope_end :: proc(ctx: ^ui.Context, _: u16) { pop_property_overrides(ctx) }
@(private = "file")
pop_slant_scope_end :: proc(ctx: ^ui.Context, _: t.Font_Slant) { pop_property_overrides(ctx) }
@(private = "file")
pop_f32_scope_end :: proc(ctx: ^ui.Context, _: f32) { pop_property_overrides(ctx) }
@(private = "file")
pop_hinting_scope_end :: proc(ctx: ^ui.Context, _: ui.Hinting_Mode) { pop_property_overrides(ctx) }

@(deferred_in=pop_font_scope_end)
text_font_scope :: proc(ctx: ^ui.Context, font: t.Font_Id) -> bool {
	push_property_overrides(ctx, Style_Overrides{font = font})
	return true
}

@(deferred_in=pop_px_scope_end)
text_size_scope :: proc(ctx: ^ui.Context, size: ui.Px) -> bool {
	push_property_overrides(ctx, Style_Overrides{font_size = size})
	return true
}

@(deferred_in=pop_color_scope_end)
text_color_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{text_color = color})
	return true
}

@(deferred_in=pop_u16_scope_end)
text_weight_scope :: proc(ctx: ^ui.Context, weight: u16) -> bool {
	push_property_overrides(ctx, Style_Overrides{weight = weight})
	return true
}

@(deferred_in=pop_slant_scope_end)
text_slant_scope :: proc(ctx: ^ui.Context, slant: t.Font_Slant) -> bool {
	push_property_overrides(ctx, Style_Overrides{slant = slant})
	return true
}

@(deferred_in=pop_px_scope_end)
line_height_scope :: proc(ctx: ^ui.Context, height: ui.Px) -> bool {
	push_property_overrides(ctx, Style_Overrides{line_height = height})
	return true
}

@(deferred_in=pop_f32_scope_end)
letter_spacing_scope :: proc(ctx: ^ui.Context, spacing: f32) -> bool {
	push_property_overrides(ctx, Style_Overrides{letter_spacing = spacing})
	return true
}

@(deferred_in=pop_hinting_scope_end)
hinting_scope :: proc(ctx: ^ui.Context, mode: ui.Hinting_Mode) -> bool {
	push_property_overrides(ctx, Style_Overrides{hinting = mode})
	return true
}

@(deferred_in=pop_color_scope_end)
selection_color_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{selection_color = color})
	return true
}

@(deferred_in=pop_color_scope_end)
selection_text_color_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{selection_text_color = color})
	return true
}

@(deferred_in=pop_color_scope_end)
background_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{background = color})
	return true
}

@(deferred_in=pop_color_scope_end)
border_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{border = color})
	return true
}

@(deferred_in=pop_px_scope_end)
border_width_scope :: proc(ctx: ^ui.Context, width: ui.Px) -> bool {
	push_property_overrides(ctx, Style_Overrides{border_w = width})
	return true
}

@(deferred_in=pop_px_scope_end)
radius_scope :: proc(ctx: ^ui.Context, radius: ui.Px) -> bool {
	push_property_overrides(ctx, Style_Overrides{radius = radius})
	return true
}

@(deferred_in=pop_color_scope_end)
caret_color_scope :: proc(ctx: ^ui.Context, color: ui.Packed_Color) -> bool {
	push_property_overrides(ctx, Style_Overrides{caret_color = color})
	return true
}

// --- public property getters (nearest property override, found=false if none) ---

style_scope_text_font :: proc(ctx: ^ui.Context) -> (v: t.Font_Id, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.font.? }
	return 0, false
}

style_scope_text_size :: proc(ctx: ^ui.Context) -> (v: ui.Px, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.font_size.? }
	return 0, false
}

style_scope_text_color :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.text_color.? }
	return 0, false
}

style_scope_text_weight :: proc(ctx: ^ui.Context) -> (v: u16, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.weight.? }
	return 0, false
}

style_scope_text_slant :: proc(ctx: ^ui.Context) -> (v: t.Font_Slant, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.slant.? }
	return .Upright, false
}

style_scope_letter_spacing :: proc(ctx: ^ui.Context) -> (v: f32, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.letter_spacing.? }
	return 0, false
}

style_scope_line_height :: proc(ctx: ^ui.Context) -> (v: ui.Px, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.line_height.? }
	return 0, false
}

style_scope_hinting :: proc(ctx: ^ui.Context) -> (v: ui.Hinting_Mode, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.hinting.? }
	return .Default, false
}

style_scope_selection_color :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.selection_color.? }
	return 0, false
}

style_scope_selection_text_color :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.selection_text_color.? }
	return 0, false
}

style_scope_background :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.background.? }
	return 0, false
}

style_scope_border :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.border.? }
	return 0, false
}

style_scope_border_width :: proc(ctx: ^ui.Context) -> (v: ui.Px, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.border_w.? }
	return 0, false
}

style_scope_radius :: proc(ctx: ^ui.Context) -> (v: ui.Px, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.radius.? }
	return 0, false
}

style_scope_caret_color :: proc(ctx: ^ui.Context) -> (v: ui.Packed_Color, found: bool) {
	if n := current_property_node(ctx); n != nil { return n.overrides.caret_color.? }
	return 0, false
}

// --- internal resolved helpers ---

@(private)
resolve_text_font :: proc(ctx: ^ui.Context, explicit: t.Font_Id, theme: ^Theme) -> t.Font_Id {
	if explicit != t.FONT_NONE { return explicit }
	if v, ok := style_scope_text_font(ctx); ok { return v }
	if theme != nil && theme.fonts.body != t.FONT_NONE { return theme.fonts.body }
	return t.FONT_NONE
}

@(private)
resolve_font_size :: proc(ctx: ^ui.Context, explicit: ui.Px, theme: ^Theme, fallback: ui.Px) -> ui.Px {
	if explicit != 0 { return explicit }
	if v, ok := style_scope_text_size(ctx); ok { return v }
	if fallback != 0 { return fallback }
	if theme != nil { return ui.dp(ctx, theme.text.body) }
	return ui.dp(ctx, 15)
}

@(private)
resolve_selection_color :: proc(ctx: ^ui.Context, explicit: ui.Packed_Color, theme: ^Theme) -> ui.Packed_Color {
	if explicit != 0 { return explicit }
	if v, ok := style_scope_selection_color(ctx); ok { return v }
	if theme != nil && theme.colors.selection != 0 { return theme.colors.selection }
	return 0
}

@(private)
resolve_selection_text_color :: proc(ctx: ^ui.Context, explicit: ui.Packed_Color, theme: ^Theme) -> ui.Packed_Color {
	if explicit != 0 { return explicit }
	if v, ok := style_scope_selection_text_color(ctx); ok { return v }
	if theme != nil && theme.colors.on_selection != 0 { return theme.colors.on_selection }
	return 0
}

@(private = "file")
Editor_Style_Node :: struct {
	parent: ^Editor_Style_Node,
	style:  Editor_Style,
}

@(private = "file")
current_editor_style_node :: proc(ctx: ^ui.Context) -> ^Editor_Style_Node {
	return cast(^Editor_Style_Node)ui.context_ext_get(ctx, STYLE_EDITOR_EXT)
}

// editor_style_push overrides the dedicated editor look until editor_style_pop.
editor_style_push :: proc(ctx: ^ui.Context, style: Editor_Style) {
	node := new(Editor_Style_Node, ui.frame_allocator(ctx))
	node^ = Editor_Style_Node{parent = current_editor_style_node(ctx), style = style}
	ui.context_ext_set(ctx, STYLE_EDITOR_EXT, rawptr(node))
}

// editor_style_pop restores the enclosing editor style scope.
editor_style_pop :: proc(ctx: ^ui.Context) {
	cur := current_editor_style_node(ctx)
	if cur != nil { ui.context_ext_set(ctx, STYLE_EDITOR_EXT, rawptr(cur.parent)) }
}

// editor_style_scope overrides the dedicated editor look for subsequent
// editor declarations in lexical scope. Non-zero fields override; zero fields
// inherit from outer editor scopes, the theme scope, or theme_dark(). Generic
// widget text/background/border/selection scopes are ignored by the editor.
@(deferred_in=editor_style_scope_end)
editor_style_scope :: proc(ctx: ^ui.Context, style: Editor_Style) -> bool {
	editor_style_push(ctx, style)
	return true
}

editor_style_scope_end :: proc(ctx: ^ui.Context, _: Editor_Style) {
	editor_style_pop(ctx)
}

@(private)
apply_editor_style_scope :: proc(ctx: ^ui.Context, out: ^Editor_Style) {
	chain: [32]^Editor_Style_Node
	n := 0
	for cur := current_editor_style_node(ctx); cur != nil && n < len(chain); cur = cur.parent {
		chain[n] = cur
		n += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		s := chain[i].style
		if s.font != t.FONT_NONE { out.font = s.font }
		if s.font_size != 0 { out.font_size = s.font_size }
		if s.plain_bg != 0 { out.plain_bg = s.plain_bg }
		if s.text_color != 0 { out.text_color = s.text_color }
		if s.selection != 0 { out.selection = s.selection }
		if s.mark != 0 { out.mark = s.mark }
		if s.selection_text != 0 { out.selection_text = s.selection_text }
		if s.tab_mark != 0 { out.tab_mark = s.tab_mark }
		if s.caret != 0 { out.caret = s.caret }
		if s.caret_w != 0 { out.caret_w = s.caret_w }
		if s.pad_x != 0 { out.pad_x = s.pad_x }
		if s.pad_y != 0 { out.pad_y = s.pad_y }
	}
}

// editor_style_scope_get returns the resolved editor look (explicit editor
// scope overrides over the active theme or theme_dark()).
editor_style_scope_get :: proc(ctx: ^ui.Context) -> Editor_Style {
	return editor_style_default(ctx)
}

// Style_Scope_Mark snapshots the active widget property, theme, and editor
// style scope chains for a later style_scope_unwind within the same frame.
Style_Scope_Mark :: struct {
	prop:   rawptr,
	theme:  rawptr,
	editor: rawptr,
}

// style_scope_mark captures the current widget style/theme/editor scope pointers.
style_scope_mark :: proc(ctx: ^ui.Context) -> Style_Scope_Mark {
	return {
		prop   = ui.context_ext_get(ctx, STYLE_PROP_EXT),
		theme  = ui.context_ext_get(ctx, STYLE_THEME_EXT),
		editor = ui.context_ext_get(ctx, STYLE_EDITOR_EXT),
	}
}

// style_scope_unwind restores widget property, theme, and editor style scopes
// to the state captured by `mark` within the same frame.
style_scope_unwind :: proc(ctx: ^ui.Context, mark: Style_Scope_Mark) {
	ui.context_ext_set(ctx, STYLE_PROP_EXT, mark.prop)
	ui.context_ext_set(ctx, STYLE_THEME_EXT, mark.theme)
	ui.context_ext_set(ctx, STYLE_EDITOR_EXT, mark.editor)
}

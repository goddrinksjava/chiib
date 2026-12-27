package ui

// App-owned rich text: a reusable byte buffer plus styled byte-range pieces.
// The object owns its storage; label_rich resolves piece overrides against
// the box's resolved base style, builds frame-arena Text_Span ranges and
// declares one label (copying text/spans into the frame tree), so the same
// Rich_Text can be reused or cleared next frame.

import "core:mem"
import t "chiib:text"

// Span_Style is the piece override vocabulary: zero values inherit the
// box's resolved style. weight 0 = inherit, 100..900 = override;
// slant nil = inherit, explicit Upright/Italic/Oblique = override.
Span_Style :: struct {
	color:     Packed_Color,        // 0 = inherit box text_color
	font:      t.Font_Id,          // FONT_NONE = inherit box font role
	font_size: Px,                 // 0 = inherit box font_size
	weight:    u16,                // 0 = inherit; 100..900 override
	slant:     Maybe(t.Font_Slant), // nil = inherit; explicit slant override
	underline: bool,               // additive over box underline
}

Rich_Piece :: struct {
	start: i32,
	end:   i32,
	style: Span_Style,
}

Rich_Text :: struct {
	text:      [dynamic]u8,
	pieces:    [dynamic]Rich_Piece,
	allocator: mem.Allocator,
}

rich_text_init :: proc(rt: ^Rich_Text, allocator := context.allocator) {
	rt^ = Rich_Text{allocator = allocator}
	rt.text.allocator = allocator
	rt.pieces.allocator = allocator
}

rich_text_destroy :: proc(rt: ^Rich_Text) {
	if rt == nil { return }
	delete(rt.text)
	delete(rt.pieces)
	rt^ = {}
}

rich_text_clear :: proc(rt: ^Rich_Text) {
	if rt == nil { return }
	clear(&rt.text)
	clear(&rt.pieces)
}

rich_text_add :: proc(rt: ^Rich_Text, text: string, style: Span_Style = {}) {
	if rt == nil || len(text) == 0 { return }
	if rt.allocator.procedure == nil { rich_text_init(rt) }
	start := i32(len(rt.text))
	for i in 0..<len(text) { append(&rt.text, text[i]) }
	end := i32(len(rt.text))
	append(&rt.pieces, Rich_Piece{start = start, end = end, style = style})
}

// label_rich declares one text box whose text is the concatenation of rt's
// pieces. Base font/size/color use the same resolution as label() (ambient
// inheritance, box weight/slant/size/color overrides, default ink). Each
// piece's effective style is resolved against that base: color/size/font
// overrides inherit the base when zero (font FONT_NONE), weight/slant
// overrides derive a concrete role through ui.resolve_font, and pieces that
// resolve equal to the base produce no span. Generated spans live in the
// frame arena and text/spans are copied by label_impl, so rt may be reused.
label_rich :: proc(ctx: ^Context, rt: ^Rich_Text, o: Options = {}) -> i32 {
	if rt == nil { return label(ctx, "", o) }
	base := resolve_label_base(ctx, o)
	spans := make([dynamic]Text_Span, 0, len(rt.pieces), frame_allocator(ctx))
	for piece in rt.pieces {
		assert(piece.start >= 0 && piece.start <= piece.end &&
			piece.end <= i32(len(rt.text)), "rich piece outside text")
		if piece.end <= piece.start { continue }
		style := piece.style
		color := style.color != 0 ? style.color : base.text_color
		sz := style.font_size != 0 ? style.font_size : base.font_size
		face := base.font
		if style.font != t.FONT_NONE {
			w := o.weight
			if style.weight != 0 { w = style.weight }
			sl := o.slant
			if style.slant != nil { sl = style.slant }
			face = style.font
			if w != nil || sl != nil {
				face = resolve_font(ctx, style.font, w, sl)
			}
		} else if style.weight != 0 || style.slant != nil {
			w: Maybe(u16) = style.weight != 0 ? style.weight : nil
			face = resolve_font(ctx, base.font, w, style.slant)
		}
		if color == base.text_color && sz == base.font_size && face == base.font &&
		   style.underline == o.underline { continue }
		append(&spans, Text_Span{
			start = piece.start,
			end = piece.end,
			color = color,
			font = face,
			font_size = sz,
			weight = style.weight,
			slant = style.slant,
			underline = style.underline,
		})
	}
	oo := o
	oo.text = ""
	oo.spans = spans[:]
	return label_impl(ctx, string(rt.text[:]), oo, true)
}

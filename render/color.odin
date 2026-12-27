package render

import "core:math"

// Scene color (plan §5): straight-alpha, scene-linear, Rec.709
// primaries, non-negative values. RGB is linear-light; A is coverage.
// Every record, tint, fill, stroke, and glyph color in the wire is in
// this space. Authoring is sRGB; decode happens once at construction
// (srgb()/srgb8()/packed_srgb()) — no sRGB-typed field exists past
// declaration. Blends operate in linear premultiplied space (§8):
// backend welds premultiply; `.over` on straight-alpha records
// un-premultiplies shader-side only. HDR values > 1.0 are legal.

Color :: struct { r, g, b, a: f32 }

color_transparent :: proc() -> Color { return {} }

color_solid :: proc(c: Color) -> Color { return c }

// srgb decodes one sRGB-encoded value (0..1) to linear via the IEC
// 61966-2-1 EOTF. Encoded inputs are clamped at zero (wide-gamut
// linear values are never clamped here). The one conversion boundary.
srgb_to_linear :: proc "contextless" (v: f32) -> f32 {
	if !(v > 0) { return 0 }
	if v <= 0.04045 { return v / 12.92 }
	return math.pow((v + 0.055) / 1.055, 2.4)
}

// linear_to_srgb encodes one linear value to sRGB (composite-side use
// and test oracles; backends do the final transfer in composite only).
// The breakpoint is 0.04045/12.92 computed (not the rounded 0.0031308
// of the spec tables): with the rounded constant, f32 rounding flips
// the branch for inputs at the seam and round-trip error jumps to
// ~0.06 (probe-verified); the computed value is bit-consistent.
linear_to_srgb :: proc(v: f32) -> f32 {
	if !(v > 0) { return 0 }
	if v <= 0.04045 / 12.92 { return v * 12.92 }
	return 1.055 * math.pow(v, 1.0 / 2.4) - 0.055
}

// srgb8_lut maps every 8-bit encoded code value to linear without a
// pow call on the hot CPU decode path.
srgb8_lut: [256]f32

@(init)
init_srgb8_lut :: proc "contextless" () {
	for i in 0..<256 {
		srgb8_lut[i] = srgb_to_linear(f32(i) / 255.0)
	}
}

// srgb constructs a straight-alpha linear Color from sRGB-encoded
// components (0..1), decoded at construction (§5 boundary rule).
srgb :: proc(r, g, b, a: f32) -> Color {
	return {srgb_to_linear(r), srgb_to_linear(g), srgb_to_linear(b), a}
}

// srgb8 constructs from 8-bit sRGB components (table-decoded).
srgb8 :: proc(r, g, b, a: u8) -> Color {
	return {srgb8_lut[r], srgb8_lut[g], srgb8_lut[b], f32(a) / 255.0}
}

// packed_srgb decodes the ui.Packed_Color layout (r|g<<8|b<<16|a<<24,
// zero = transparent) to linear. Walk-time conversion from the dense
// bgs stream; exact-zero stays exact-zero (alpha check is bit-exact).
packed_srgb :: proc(p: u32) -> Color {
	if p == 0 { return {} }
	return srgb8(u8(p), u8(p >> 8), u8(p >> 16), u8(p >> 24))
}

// premultiplied multiplies RGB by A (the weld's first step; records
// carry straight alpha, backends blend in premultiplied linear).
premultiplied :: proc(c: Color) -> Color {
	return {c.r * c.a, c.g * c.a, c.b * c.a, c.a}
}

// with_alpha scales coverage (alpha-scope resolution at emission).
with_alpha :: proc(c: Color, k: f32) -> Color {
	return {c.r, c.g, c.b, c.a * k}
}

// tint multiplies straight color by a tint color (texture tinting).
tint_mul :: proc(c, t: Color) -> Color {
	return {c.r * t.r, c.g * t.g, c.b * t.b, c.a * t.a}
}

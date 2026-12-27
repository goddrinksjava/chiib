package text

// Platform-neutral text contract (plan §4). No foreign calls, no OS types
// in this file. Glyph indices are face-relative and session-scoped: valid
// only paired with their Font_Id, never compared across backends, never
// persisted. Font_Id indexes a per-backend face table; re-resolution after
// restart/hot-reload goes by family/style/weight/source, never by index.

// Font_Id is a 1-based font role handle (0 = FONT_NONE, unset/inherit
// in ui). Roles resolve a family chain + weight/slant and fall back
// across concrete faces during shaping.
Font_Id :: distinct u32
FONT_NONE :: Font_Id(0)

// Face_Id is a 1-based concrete loaded face handle (0 = FACE_NONE).
// Glyph.glyph_index is valid only paired with its Glyph.face.
Face_Id :: distinct u32
FACE_NONE :: Face_Id(0)

Font_Slant :: enum u8 {
	Upright,
	Italic,
	Oblique,
}

// Font_Spec describes a font role: ordered family chain (named families
// or generics like "sans-serif", "monospace"), CSS weight (100..900;
// 0 = 400 regular), and slant.
Font_Spec :: struct {
	families: []string,
	weight:   u16,
	slant:    Font_Slant,
}

Face_Metrics :: struct {
	ascent:       f32, // px above baseline at queried size
	descent:      f32, // px below baseline (positive)
	line_gap:     f32,
	units_per_em: i32,
}

Glyph :: struct {
	face:         Face_Id,
	glyph_index:  u32, // face-relative; meaningful only with `face`
	advance:      f32, // logical px at shaped size
	x_offset:     f32,
	y_offset:     f32,
	cluster:      u32, // byte offset into source text
	size_px:      f32, // glyph's raster size (attributed segments differ)
	is_combining: bool,
}

// Shaped_Run is the backend output consumed above the seam. Runs are
// owned by the shaping Cache (persistent arena); callers borrow slices.
Shaped_Run :: struct {
	glyphs: []Glyph,
	width:  f32, // total advance, logical px
}

// Shape_Params carries per-call shaping options. Use shape_params for the
// defaults (hinted = true, cache tab columns); zero value is unhinted.
Shape_Params :: struct {
	letter_spacing: f32,
	hinted:         bool,
	origin_x:       f32,
	tab_columns:    u8, // 0 = cache.tab_columns
	show_tabs:      bool,
}

// shape_params builds shaping parameters with the default-on hinted behavior.
shape_params :: proc(
	letter_spacing: f32 = 0,
	hinted := true,
	origin_x: f32 = 0,
	tab_columns: u8 = 0,
	show_tabs := false,
) -> Shape_Params {
	return Shape_Params{
		letter_spacing = letter_spacing,
		hinted = hinted,
		origin_x = origin_x,
		tab_columns = tab_columns,
		show_tabs = show_tabs,
	}
}

// Wrap_Mode selects how text breaks across lines at a width limit.
// Zero value is Word so UI labels wrap by default (opt-out with None).
Wrap_Mode :: enum u8 {
	Word, // UAX #14 break opportunities, cluster fallback for overlong tokens
	Char, // greedy cluster breaking (never before combining marks)
	None, // no soft wrapping (mandatory breaks still apply when max_lines != 1)
}

// Break_Kind classifies a UAX #14 line-break boundary.
Break_Kind :: enum u8 {
	None,
	Allowed,
	Mandatory,
}

Measure_Result :: struct {
	width:   f32,
	height:  f32, // wrapped height at max_width (0 = unbounded single line)
	lines:   i32,
	trailer: bool, // hit max_lines and ellipsized
}

// Span breaks shaping ONLY (geometry-affecting fields). Color is
// deliberately absent: recoloring must never invalidate shaping (§4/§15 #15).
Span :: struct {
	start: u32, // byte range in source
	end:   u32,
	font:  Font_Id,
	size_px: f32,
}

// Error is the typed failure result for face/shape/raster operations.
// Environment failures (missing file, bad font data) are first-class
// results; programming errors (bad Font_Id) assert in dev.
Error :: enum {
	None,
	Io,
	Bad_Font_Data,
	No_Face,
	Out_Of_Memory,
	Atlas_Full,
}

// Backend proc set implemented per-OS (Linux: backend_harfbuzz.odin;
// Windows slice 10: backend_directwrite.odin).
Backend :: struct {
	init:               proc(cache: ^Cache) -> Error,
	deinit:             proc(cache: ^Cache),
	load_face:          proc(cache: ^Cache, data: []byte, face_index: i32) -> (Face_Id, Error),
	load_face_file:     proc(cache: ^Cache, path: string, face_index: i32) -> (Face_Id, Error),
	face_metrics:       proc(cache: ^Cache, face: Face_Id, size_px: f32) -> Face_Metrics,
	shape:              proc(cache: ^Cache, text: string, font: Font_Id, size_px: f32, letter_spacing: f32, hinted: bool) -> (Shaped_Run, bool),
	rasterize:          proc(cache: ^Cache, face: Face_Id, glyph_index: u32, size_px: f32, hinted: bool) -> (Glyph_Bitmap, Error),
	face_has_codepoint: proc(cache: ^Cache, face: Face_Id, cp: rune) -> bool,
	face_glyph_index:   proc(cache: ^Cache, face: Face_Id, cp: rune) -> u32,
	discover_family:    proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (Face_Id, bool),
	discover_codepoint: proc(cache: ^Cache, family_hint: string, weight: u16, slant: Font_Slant, cp: rune) -> (Face_Id, bool),
}

// Glyph_Bitmap is a CPU-owned raster (copied out of the backend slot at
// rasterize time). Alpha plane is coverage; color plane is RGBA for
// color glyphs (empty for monochrome).
Glyph_Bitmap :: struct {
	width, height: i32,
	pitch:         i32, // bytes per row (abs)
	left, top:     i32, // bearing offsets from pen origin
	alpha:         []u8,
	color:         []u8, // nil for non-color glyphs
}

// cache-key components for glyphs: (face, size_px, glyph_id, hinted).
glyph_cache_key :: proc(face: Face_Id, size_px: f32, glyph_id: u32, hinted: bool) -> u64 {
	h := u64(face) * 0x9E3779B97F4A7C15
	h ~= u64(bits_of(size_px)) * 0xBF58476D1CE4E5B9
	h ~= u64(glyph_id) * 0x94D049BB133111EB
	if hinted { h ~= 0x2545F4914F6CDD1D }
	h ~= h >> 29
	return h
}

bits_of :: proc(f: f32) -> u32 {
	return transmute(u32)f
}

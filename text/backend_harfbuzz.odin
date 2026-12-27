package text

// Linux text backend: HarfBuzz + FreeType over system shared libraries.
//
// INVARIANT (contained unsafe): all foreign calls and all struct mirrors
// of C layouts live in this file and backend_shared.odin only. Pure logic
// above the seam (wrap, caches, keys) never touches FFI. Struct mirrors
// follow upstream freetype.h field order/types exactly (verified against
// the 2.14 headers at slice-2 implementation time); any drift segfaults
// loudly in tests rather than silently corrupting — the slice-0 spike's
// guessed layout did exactly that, which is why these are copied, not
// invented. Flagged for user review per odin/AGENTS.md before adoption.

import "core:c"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import "base:runtime"

// --- FreeType mirrors (upstream fttypes.h/freetype.h/ftimage.h, exact) ---

FT_Library :: distinct rawptr
FT_Face :: distinct rawptr
FT_GlyphSlot :: distinct rawptr
FT_Error :: distinct i32
FT_Pos :: c.long
FT_Long :: c.long
FT_Int :: c.int
FT_UInt :: c.uint
FT_Short :: c.short
FT_UShort :: c.ushort
FT_Fixed :: c.long

FT_Generic :: struct { data: rawptr, finalizer: rawptr }
FT_ListRec :: struct { head: rawptr, tail: rawptr }
FT_Vector :: struct { x, y: FT_Pos }
FT_Matrix :: struct { xx, xy, yx, yy: FT_Fixed }
FT_BBox :: struct { xMin, yMin, xMax, yMax: FT_Pos }

// FreeType CPAL / COLR v1 mirrors (ftcolor.h; ABI-checked by
// scripts/verify-abi.c against 2.13.3 and host headers).
FT_Color :: struct { blue, green, red, alpha: u8 }
FT_Palette_Data :: struct {
	num_palettes:           u16,
	palette_name_ids:       ^u16,
	palette_flags:          ^u16,
	num_palette_entries:    u16,
	palette_entry_name_ids: ^u16,
}
FT_LayerIterator :: struct {
	num_layers: u32,
	layer:      u32,
	p:          ^u8,
}
FT_ColorIndex :: struct {
	palette_index: u16,
	alpha:         i16, // FT_F2Dot14
}
FT_ColorStopIterator :: struct {
	num_color_stops:    u32,
	current_color_stop: u32,
	p:                  ^u8,
	read_variable:      u8,
}
FT_ColorStop :: struct {
	stop_offset: FT_Fixed,
	color:       FT_ColorIndex,
}
FT_ColorLine :: struct {
	extend:              i32,
	color_stop_iterator: FT_ColorStopIterator,
}
FT_Affine23 :: struct {
	xx, xy, dx: FT_Fixed,
	yx, yy, dy: FT_Fixed,
}
FT_OpaquePaint :: struct {
	p:                     ^u8,
	insert_root_transform: u8,
}
FT_PaintColrLayers :: struct { layer_iterator: FT_LayerIterator }
FT_PaintSolid :: struct { color: FT_ColorIndex }
FT_PaintLinearGradient :: struct {
	colorline: FT_ColorLine,
	p0, p1, p2: FT_Vector,
}
FT_PaintRadialGradient :: struct {
	colorline: FT_ColorLine,
	c0:        FT_Vector,
	r0:        FT_Pos,
	c1:        FT_Vector,
	r1:        FT_Pos,
}
FT_PaintSweepGradient :: struct {
	colorline:   FT_ColorLine,
	center:      FT_Vector,
	start_angle: FT_Fixed,
	end_angle:   FT_Fixed,
}
FT_PaintGlyph :: struct {
	paint:   FT_OpaquePaint,
	glyphID: u32,
}
FT_PaintColrGlyph :: struct { glyphID: u32 }
FT_PaintTransform :: struct {
	paint:  FT_OpaquePaint,
	affine: FT_Affine23,
}
FT_PaintTranslate :: struct {
	paint: FT_OpaquePaint,
	dx, dy: FT_Fixed,
}
FT_PaintScale :: struct {
	paint:            FT_OpaquePaint,
	scale_x, scale_y: FT_Fixed,
	center_x, center_y: FT_Fixed,
}
FT_PaintRotate :: struct {
	paint:              FT_OpaquePaint,
	angle:              FT_Fixed,
	center_x, center_y: FT_Fixed,
}
FT_PaintSkew :: struct {
	paint:                        FT_OpaquePaint,
	x_skew_angle, y_skew_angle:   FT_Fixed,
	center_x, center_y:           FT_Fixed,
}
FT_PaintComposite :: struct {
	source_paint:   FT_OpaquePaint,
	composite_mode: i32,
	backdrop_paint: FT_OpaquePaint,
}
FT_COLR_Paint_Union :: struct #raw_union {
	colr_layers:     FT_PaintColrLayers,
	glyph:           FT_PaintGlyph,
	solid:           FT_PaintSolid,
	linear_gradient: FT_PaintLinearGradient,
	radial_gradient: FT_PaintRadialGradient,
	sweep_gradient:  FT_PaintSweepGradient,
	transform:       FT_PaintTransform,
	translate:       FT_PaintTranslate,
	scale:           FT_PaintScale,
	rotate:          FT_PaintRotate,
	skew:            FT_PaintSkew,
	composite:       FT_PaintComposite,
	colr_glyph:      FT_PaintColrGlyph,
}
FT_COLR_Paint :: struct {
	format: i32,
	u:      FT_COLR_Paint_Union,
}
FT_ClipBox :: struct {
	bottom_left, top_left, top_right, bottom_right: FT_Vector,
}
FT_Bitmap_Size :: struct {
	height: FT_Short,
	width:  FT_Short,
	size:   FT_Pos,
	x_ppem: FT_Pos,
	y_ppem: FT_Pos,
}
FT_Glyph_Metrics :: struct {
	width, height, horiBearingX, horiBearingY, horiAdvance,
	vertBearingX, vertBearingY, vertAdvance: FT_Pos,
}
FT_Bitmap :: struct {
	rows:          u32,
	width:         u32,
	pitch:         c.int,
	buffer:        [^]u8,
	num_grays:     u16,
	pixel_mode:    u8,
	palette_mode:  u8,
	palette:       rawptr,
}
FT_Outline :: struct {
	n_contours: i16,
	n_points:   i16,
	points:     rawptr,
	tags:       rawptr,
	contours:   rawptr,
	flags:      c.int,
}
FT_FaceRec :: struct {
	num_faces:           FT_Long,
	face_index:          FT_Long,
	face_flags:          FT_Long,
	style_flags:         FT_Long,
	num_glyphs:          FT_Long,
	family_name:         cstring,
	style_name:          cstring,
	num_fixed_sizes:     FT_Int,
	available_sizes:     rawptr,
	num_charmaps:        FT_Int,
	charmaps:            rawptr,
	generic:             FT_Generic,
	bbox:                FT_BBox,
	units_per_EM:        FT_UShort,
	ascender:            FT_Short,
	descender:           FT_Short,
	height:              FT_Short,
	max_advance_width:   FT_Short,
	max_advance_height:  FT_Short,
	underline_position:  FT_Short,
	underline_thickness: FT_Short,
	glyph:               FT_GlyphSlot,
	size:                rawptr,
	charmap:             rawptr,
	driver:              rawptr,
	memory:              rawptr,
	stream:              rawptr,
	sizes_list:          FT_ListRec,
	autohint:            FT_Generic,
	extensions:          rawptr,
	internal:            rawptr,
}
FT_GlyphSlotRec :: struct {
	library:            rawptr,
	face:               FT_Face,
	next:               FT_GlyphSlot,
	glyph_index:        FT_UInt,
	generic:            FT_Generic,
	metrics:            FT_Glyph_Metrics,
	linearHoriAdvance:  FT_Fixed,
	linearVertAdvance:  FT_Fixed,
	advance:            FT_Vector, // offset +128, FT_Pos c.long
	format:             u32,
	_:                  u32,
	bitmap:             FT_Bitmap, // offset +152
	bitmap_left:        FT_Int,
	bitmap_top:         FT_Int,
	outline:            FT_Outline,
	num_subglyphs:      FT_UInt,
	subglyphs:          rawptr,
	control_data:       rawptr,
	control_len:        c.long,
	lsb_delta:          FT_Pos,
	rsb_delta:          FT_Pos,
	other:              rawptr,
	internal:           rawptr,
}
// Android has no system FreeType/HarfBuzz; link-time resolution uses the
// bundled static archives via -L (or system: names on other targets). Desktop
// Linux keeps the distro sonames. The FFI declarations stay in this file.
when ODIN_PLATFORM_SUBTARGET == .Android {
	foreign import ft_lib "system:freetype"
} else {
	foreign import ft_lib "libfreetype.so.6"
}

@(default_calling_convention = "c")
foreign ft_lib {
	FT_Init_FreeType :: proc(library: ^FT_Library) -> FT_Error ---
	FT_New_Face :: proc(library: FT_Library, filepathname: cstring, face_index: i64, aface: ^FT_Face) -> FT_Error ---
	FT_New_Memory_Face :: proc(library: FT_Library, file_base: [^]u8, file_size: i64, face_index: i64, aface: ^FT_Face) -> FT_Error ---
	FT_Set_Pixel_Sizes :: proc(face: FT_Face, w, h: u32) -> FT_Error ---
	FT_Set_Char_Size :: proc(face: FT_Face, char_width, char_height: i64, hres, vres: u32) -> FT_Error ---
	FT_Select_Size :: proc(face: FT_Face, strike_index: c.int) -> FT_Error ---
	FT_Get_Char_Index :: proc(face: FT_Face, charcode: c.ulong) -> FT_UInt ---
	FT_Load_Glyph :: proc(face: FT_Face, glyph_index: u32, load_flags: i32) -> FT_Error ---
	FT_Render_Glyph :: proc(slot: FT_GlyphSlot, mode: i32) -> FT_Error ---
	FT_Done_Face :: proc(face: FT_Face) -> FT_Error ---
	FT_Done_FreeType :: proc(library: FT_Library) -> FT_Error ---
	FT_Property_Set :: proc(library: FT_Library, module_name: cstring, property_name: cstring, value: rawptr) -> FT_Error ---
	FT_Set_Transform :: proc(face: FT_Face, mat: ^FT_Matrix, delta: ^FT_Vector) ---
	FT_Palette_Data_Get :: proc(face: FT_Face, apalette: ^FT_Palette_Data) -> FT_Error ---
	FT_Palette_Select :: proc(face: FT_Face, palette_index: c.ushort, apalette: ^^FT_Color) -> FT_Error ---
	FT_Get_Color_Glyph_Paint :: proc(face: FT_Face, base_glyph: FT_UInt, root_transform: i32, paint: ^FT_OpaquePaint) -> u8 ---
	FT_Get_Color_Glyph_ClipBox :: proc(face: FT_Face, base_glyph: FT_UInt, clip_box: ^FT_ClipBox) -> u8 ---
	FT_Get_Paint :: proc(face: FT_Face, opaque_paint: FT_OpaquePaint, paint: ^FT_COLR_Paint) -> u8 ---
	FT_Get_Paint_Layers :: proc(face: FT_Face, iterator: ^FT_LayerIterator, paint: ^FT_OpaquePaint) -> u8 ---
	FT_Get_Colorline_Stops :: proc(face: FT_Face, color_stop: ^FT_ColorStop, iterator: ^FT_ColorStopIterator) -> u8 ---
}


// --- HarfBuzz mirrors ---

hb_buffer_t :: distinct rawptr
hb_font_t :: distinct rawptr
hb_face_t :: distinct rawptr
hb_font_funcs_t :: distinct rawptr
hb_draw_funcs_t :: distinct rawptr
hb_bool_t :: c.int
// 48 bytes: 3 public extents + 9 reserved hb_position_t (i32) fields
hb_font_extents_t :: struct {
	ascender:   c.int,
	descender:  c.int,
	line_gap:   c.int,
	reserved:   [9]c.int,
}
OT_H_ASCENDER :: u32('h')<<24 | u32('a')<<16 | u32('s')<<8 | u32('c') // HB_TAG('h','a','s','c'), hb-ot-metrics.h
OT_H_DESCENDER :: u32('h')<<24 | u32('d')<<16 | u32('s')<<8 | u32('c')
OT_H_LINE_GAP :: u32('h')<<24 | u32('l')<<16 | u32('g')<<8 | u32('p')
// Upstream hb-buffer.h order (verified against the installed header):
// codepoint, mask (private), cluster, var1, var2.
hb_glyph_info_t :: struct { codepoint, mask, cluster, var1, var2: u32 }
hb_glyph_position_t :: struct { x_advance, y_advance, x_offset, y_offset, var: i32 } // 20B in HB11

hb_draw_move_to_func_t :: #type proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, to_x, to_y: f32, user_data: rawptr)
hb_draw_line_to_func_t :: #type proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, to_x, to_y: f32, user_data: rawptr)
hb_draw_quadratic_to_func_t :: #type proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, control_x, control_y, to_x, to_y: f32, user_data: rawptr)
hb_draw_cubic_to_func_t :: #type proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, control1_x, control1_y, control2_x, control2_y, to_x, to_y: f32, user_data: rawptr)
hb_draw_close_path_func_t :: #type proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, user_data: rawptr)

when ODIN_PLATFORM_SUBTARGET == .Android {
	foreign import hb_lib "system:harfbuzz"
} else {
	foreign import hb_lib "libharfbuzz.so.0"
}

@(default_calling_convention = "c")
foreign hb_lib {
	hb_buffer_create :: proc() -> hb_buffer_t ---
	hb_buffer_destroy :: proc(buffer: hb_buffer_t) ---
	hb_buffer_add_utf8 :: proc(buffer: hb_buffer_t, text: cstring, text_length: i32, item_offset: u32, item_length: i32) ---
	hb_buffer_guess_segment_properties :: proc(buffer: hb_buffer_t) ---
	hb_buffer_get_length :: proc(buffer: hb_buffer_t) -> u32 ---
	hb_buffer_get_glyph_infos :: proc(buffer: hb_buffer_t, first: ^u32) -> [^]hb_glyph_info_t ---
	hb_buffer_get_glyph_positions :: proc(buffer: hb_buffer_t, first: ^u32) -> [^]hb_glyph_position_t ---
	hb_ft_font_create :: proc(ft_face: FT_Face, callbacks: rawptr) -> hb_font_t ---
	hb_font_destroy :: proc(font: hb_font_t) ---
	hb_shape :: proc(font: hb_font_t, buffer: hb_buffer_t, features: rawptr, num_features: u32) ---
	hb_font_set_ppem :: proc(font: hb_font_t, ppem_x, ppem_y: u32) ---
	hb_font_set_scale :: proc(font: hb_font_t, x_scale, y_scale: c.int) ---
	hb_ot_font_set_funcs :: proc(font: hb_font_t) ---
	hb_font_get_face :: proc(font: hb_font_t) -> hb_face_t ---
	hb_face_get_upem :: proc(face: hb_face_t) -> u32 ---
	hb_font_get_h_extents :: proc(font: hb_font_t, extents: ^hb_font_extents_t) -> hb_bool_t ---
	hb_draw_funcs_create :: proc() -> hb_draw_funcs_t ---
	hb_draw_funcs_destroy :: proc(ffuncs: hb_draw_funcs_t) ---
	hb_font_funcs_create :: proc() -> hb_font_funcs_t ---
	hb_font_funcs_destroy :: proc(ffuncs: hb_font_funcs_t) ---
	hb_font_set_funcs :: proc(font: hb_font_t, klass: hb_font_funcs_t, font_data: rawptr, destroy: rawptr) ---
	hb_font_funcs_set_draw_glyph_func :: proc(ffuncs: hb_font_funcs_t, func_: rawptr, user_data: rawptr, destroy: rawptr) ---
	hb_draw_funcs_set_move_to_func :: proc(ffuncs: hb_draw_funcs_t, func_: hb_draw_move_to_func_t, user_data: rawptr, destroy: rawptr) ---
	hb_draw_funcs_set_line_to_func :: proc(ffuncs: hb_draw_funcs_t, func_: hb_draw_line_to_func_t, user_data: rawptr, destroy: rawptr) ---
	hb_draw_funcs_set_quadratic_to_func :: proc(ffuncs: hb_draw_funcs_t, func_: hb_draw_quadratic_to_func_t, user_data: rawptr, destroy: rawptr) ---
	hb_draw_funcs_set_cubic_to_func :: proc(ffuncs: hb_draw_funcs_t, func_: hb_draw_cubic_to_func_t, user_data: rawptr, destroy: rawptr) ---
	hb_draw_funcs_set_close_path_func :: proc(ffuncs: hb_draw_funcs_t, func_: hb_draw_close_path_func_t, user_data: rawptr, destroy: rawptr) ---
	hb_font_draw_glyph :: proc(font: hb_font_t, glyph: u32, dfuncs: hb_draw_funcs_t, draw_data: rawptr) ---
	hb_ot_metrics_get_position :: proc(font: hb_font_t, metrics: u32, position: ^i32) -> hb_bool_t ---
}

// --- backend state ---

FT_FACE_FLAG_SCALABLE :: FT_Long(1 << 0)
FT_FACE_FLAG_FIXED_SIZES :: FT_Long(1 << 1)
FT_FACE_FLAG_COLOR :: FT_Long(1 << 14)

Face_Entry :: struct {
	ft_face:      FT_Face,
	hb_font:      hb_font_t,
	data:         []byte, // backing bytes for memory faces (nil for file faces)
	path:         string, // owned file path for file-backed faces
	face_index:   i32,
	units_per_em: i32,
	is_fixed:     bool,
	has_color:    bool,
	strike_ppem:  f32, // strike y_ppem when is_fixed
}

hb_init :: proc(cache: ^Cache) -> Error {
	if err := FT_Init_FreeType(&cache.ft_library); err != 0 { return .Out_Of_Memory }
	// Enable FreeType stem darkening (built for linear-light alpha blending;
	// off by default for legacy sRGB blenders).
	no_darken: u8 = 0
	_ = FT_Property_Set(cache.ft_library, "autofitter", "no-stem-darkening", &no_darken)
	_ = FT_Property_Set(cache.ft_library, "cff", "no-stem-darkening", &no_darken)
	cache.backend = .Harfbuzz
	return .None
}

hb_deinit :: proc(cache: ^Cache) {
	sys_font_deinit(cache)
	for &af in cache.adj_faces {
		if af.ft_face != nil { FT_Done_Face(af.ft_face) }
	}
	for &f in cache.faces {
		if f.hb_font != nil { hb_font_destroy(f.hb_font) }
		if f.ft_face != nil { FT_Done_Face(f.ft_face) }
	}
	if cache.ft_library != nil { FT_Done_FreeType(cache.ft_library) }
}

@(private = "file")
select_best_strike :: proc(face: FT_Face, size_px: f32) -> (strike_idx: i32, ppem: f32, ok: bool) {
	rec := cast(^FT_FaceRec)(rawptr(face))
	if rec == nil || rec.num_fixed_sizes <= 0 || rec.available_sizes == nil { return 0, 0, false }
	sizes := cast([^]FT_Bitmap_Size)rec.available_sizes
	n := int(rec.num_fixed_sizes)
	best := 0
	best_ppem: f32 = 0
	for i in 0..<n {
		s := sizes[i]
		p := f32(s.y_ppem) / 64.0
		if !(p > 0) { p = f32(s.height) }
		if i == 0 {
			best = 0
			best_ppem = p
			continue
		}
		if best_ppem < size_px {
			if p > best_ppem {
				best = i
				best_ppem = p
			}
		} else if p >= size_px && p < best_ppem {
			best = i
			best_ppem = p
		}
	}
	if FT_Select_Size(face, c.int(best)) != 0 { return 0, 0, false }
	return i32(best), best_ppem, true
}

@(private = "file")
hb_register_ft_face :: proc(cache: ^Cache, face: FT_Face, data: []byte, path: string, face_index: i32) -> (Face_Id, Error) {
	rec := cast(^FT_FaceRec)(rawptr(face))
	is_scalable := rec != nil && (rec.face_flags & FT_FACE_FLAG_SCALABLE) != 0
	is_fixed := rec != nil && !is_scalable && (rec.face_flags & FT_FACE_FLAG_FIXED_SIZES) != 0 && rec.num_fixed_sizes > 0
	has_color := rec != nil && (rec.face_flags & FT_FACE_FLAG_COLOR) != 0
	strike_ppem: f32 = 0
	if is_fixed {
		_, ppem, ok := select_best_strike(face, 32)
		if !ok {
			FT_Done_Face(face)
			return FACE_NONE, .Bad_Font_Data
		}
		strike_ppem = ppem
	} else {
		if err := FT_Set_Pixel_Sizes(face, 0, 32); err != 0 {
			FT_Done_Face(face)
			return FACE_NONE, .Bad_Font_Data
		}
	}
	hbf := hb_ft_font_create(face, nil)
	if hbf == nil {
		FT_Done_Face(face)
		return FACE_NONE, .Bad_Font_Data
	}
	if is_fixed {
		p := u32(max(strike_ppem, 1))
		hb_font_set_ppem(hbf, p, p)
	} else {
		// Switch scalable faces to HarfBuzz's native OpenType callbacks
		// with scale = upem so shaping, metrics, and outline draws are
		// strictly in font design units for every units_per_EM (1000,
		// 2048, etc.), independent of FT_Face's 32px pixel size.
		upem_u := max(hb_face_get_upem(hb_font_get_face(hbf)), 1)
		hb_ot_font_set_funcs(hbf)
		hb_font_set_scale(hbf, c.int(upem_u), c.int(upem_u))
	}
	upem := rec != nil ? i32(rec.units_per_EM) : 0
	append(&cache.faces, Face_Entry{
		ft_face = face, hb_font = hbf,
		data = data, path = path, face_index = face_index,
		units_per_em = upem,
		is_fixed = is_fixed, has_color = has_color, strike_ppem = strike_ppem,
	})
	return Face_Id(len(cache.faces)), .None
}

hb_load_face :: proc(cache: ^Cache, data: []byte, face_index: i32) -> (Face_Id, Error) {
	face: FT_Face
	if err := FT_New_Memory_Face(cache.ft_library, raw_data(data), i64(len(data)), i64(face_index), &face); err != 0 {
		return FACE_NONE, .Bad_Font_Data
	}
	return hb_register_ft_face(cache, face, data, "", face_index)
}

hb_load_face_file :: proc(cache: ^Cache, path: string, face_index: i32) -> (Face_Id, Error) {
	c_path := strings.clone_to_cstring(path, cache.arena)
	defer delete(c_path, cache.arena)
	face: FT_Face
	if err := FT_New_Face(cache.ft_library, c_path, i64(face_index), &face); err != 0 {
		return FACE_NONE, .Io
	}
	owned_path := strings.clone(path, cache.arena)
	id, err := hb_register_ft_face(cache, face, nil, owned_path, face_index)
	if err != .None {
		delete(owned_path, cache.arena)
		return FACE_NONE, err
	}
	return id, .None
}

hb_face_entry :: proc(cache: ^Cache, face_id: Face_Id) -> ^Face_Entry {
	assert(face_id != FACE_NONE && int(face_id) <= len(cache.faces), "bad Face_Id")
	return &cache.faces[int(face_id) - 1]
}

hb_face_metrics :: proc(cache: ^Cache, face_id: Face_Id, size_px: f32) -> Face_Metrics {
	entry := hb_face_entry(cache, face_id)
	if entry.is_fixed {
		return Face_Metrics{
			ascent = size_px * 0.82,
			descent = size_px * 0.18,
			line_gap = 0,
			units_per_em = i32(max(entry.strike_ppem, 1)),
		}
	}
	font := entry.hb_font
	upem_f := f32(max(hb_face_get_upem(hb_font_get_face(font)), 1))
	scale := size_px / upem_f
	asc_u, desc_u, gap_u: i32
	if hb_ot_metrics_get_position(font, OT_H_ASCENDER, &asc_u) != 0 &&
	   hb_ot_metrics_get_position(font, OT_H_DESCENDER, &desc_u) != 0 &&
	   hb_ot_metrics_get_position(font, OT_H_LINE_GAP, &gap_u) != 0 {
		return Face_Metrics{
			ascent = f32(asc_u) * scale, descent = -f32(desc_u) * scale,
			line_gap = f32(gap_u) * scale, units_per_em = i32(upem_f),
		}
	}
	ext: hb_font_extents_t
	if hb_font_get_h_extents(font, &ext) != 0 {
		return Face_Metrics{
			ascent = f32(ext.ascender) * scale,
			descent = -f32(ext.descender) * scale,
			line_gap = f32(ext.line_gap) * scale,
			units_per_em = i32(upem_f),
		}
	}
	return Face_Metrics{units_per_em = i32(upem_f)}
}

hb_face_glyph_index :: proc(cache: ^Cache, face_id: Face_Id, cp: rune) -> u32 {
	if face_id == FACE_NONE || int(face_id) > len(cache.faces) || cp <= 0 { return 0 }
	entry := &cache.faces[int(face_id) - 1]
	return u32(FT_Get_Char_Index(entry.ft_face, c.ulong(cp)))
}

hb_face_has_codepoint :: proc(cache: ^Cache, face_id: Face_Id, cp: rune) -> bool {
	return hb_face_glyph_index(cache, face_id, cp) != 0
}

hb_discover_family :: proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (Face_Id, bool) {
	path, idx, ok := sys_font_match_role(cache, family, weight, slant)
	if !ok { return FACE_NONE, false }
	defer delete(path, cache.arena)
	fid, err := load_face_file(cache, path, idx)
	if err != .None { return FACE_NONE, false }
	return fid, true
}

hb_discover_codepoint :: proc(cache: ^Cache, family_hint: string, weight: u16, slant: Font_Slant, cp: rune) -> (Face_Id, bool) {
	path, idx, ok := sys_font_fallback_codepoint(cache, cp, family_hint, weight, slant)
	if !ok { return FACE_NONE, false }
	defer delete(path, cache.arena)
	fid, err := load_face_file(cache, path, idx)
	if err != .None { return FACE_NONE, false }
	return fid, true
}

@(private = "file")
no_glyph_to_find :: proc(cp: rune) -> bool {
	if cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) { return true }
	if cp == 0x2028 || cp == 0x2029 { return true }
	return false
}

@(private = "file")
order_contains :: proc(order: []Face_Id, fid: Face_Id) -> bool {
	for f in order {
		if f == fid { return true }
	}
	return false
}

@(private = "file")
find_loaded_face_covering :: proc(cache: ^Cache, order: []Face_Id, cp: rune) -> (Face_Id, bool) {
	for i in 0..<len(cache.faces) {
		fid := Face_Id(i + 1)
		if order_contains(order, fid) { continue }
		if hb_face_has_codepoint(cache, fid, cp) {
			return fid, true
		}
	}
	return FACE_NONE, false
}

@(private = "file")
shape_rec :: proc(
	cache: ^Cache,
	family_hint: string,
	weight: u16,
	slant: Font_Slant,
	order: ^[64]Face_Id,
	order_n: ^int,
	oi: int,
	text_str: string,
	size_px: f32,
	letter_spacing: f32,
	hinted: bool,
	base_byte: u32,
	out: ^[dynamic]Glyph,
	had_tofu: ^bool,
) {
	if len(text_str) == 0 || oi >= order_n^ { return }
	face_id := order[oi]
	entry := hb_face_entry(cache, face_id)
	font := entry.hb_font

	buf := hb_buffer_create()
	defer hb_buffer_destroy(buf)
	cs := transmute(cstring)raw_data(text_str)
	hb_buffer_add_utf8(buf, cs, i32(len(text_str)), 0, i32(len(text_str)))
	hb_buffer_guess_segment_properties(buf)
	hb_shape(font, buf, nil, 0)
	n: u32 = 0
	infos := hb_buffer_get_glyph_infos(buf, &n)
	poss := hb_buffer_get_glyph_positions(buf, &n)
	if n == 0 { return }

	scale: f32
	if entry.is_fixed {
		// Fixed-size bitmap strikes: scale from strike ppem (hb_ft returns
		// 26.6 fixed advances when upem is 0, or strike units).
		ppem := entry.strike_ppem > 0 ? entry.strike_ppem : size_px
		scale = size_px / max(ppem, 1)
	} else {
		upem := f32(max(hb_face_get_upem(hb_font_get_face(font)), 1))
		scale = size_px / upem
	}

	fixed_adv :: proc(entry: ^Face_Entry, gid: u32, size_px: f32) -> f32 {
		_, ppem, ok := select_best_strike(entry.ft_face, size_px)
		if !ok || ppem <= 0 { return size_px }
		flags := entry.has_color ? FT_LOAD_COLOR : FT_LOAD_DEFAULT
		if FT_Load_Glyph(entry.ft_face, gid, flags) != 0 { return size_px }
		rec := cast(^FT_FaceRec)(rawptr(entry.ft_face))
		slot := cast(^FT_GlyphSlotRec)(rawptr(rec.glyph))
		if slot == nil || slot.advance.x <= 0 { return size_px }
		return (f32(slot.advance.x) / 64.0) * (size_px / ppem)
	}

	seg_start := len(out^)
	flush_hinted :: proc(cache: ^Cache, face_id: Face_Id, is_fixed, hinted: bool, size_px: f32, out: ^[dynamic]Glyph, seg_start: ^int) {
		if hinted && !is_fixed && len(out^) > seg_start^ {
			adjust_hinted_advances(cache, face_id, size_px, out^[seg_start^:])
		}
		seg_start^ = len(out^)
	}

	i := u32(0)
	for i < n {
		c0 := infos[i].cluster
		if infos[i].codepoint != 0 {
			adv: f32
			x_off: f32
			y_off: f32
			if entry.is_fixed {
				adv = fixed_adv(entry, infos[i].codepoint, size_px)
			} else {
				adv = f32(poss[i].x_advance) * scale
				x_off = f32(poss[i].x_offset) * scale
				y_off = f32(poss[i].y_offset) * scale
			}
			append(out, Glyph{
				face = face_id,
				glyph_index = infos[i].codepoint,
				advance = adv + letter_spacing,
				x_offset = x_off,
				y_offset = y_off,
				cluster = base_byte + c0,
				size_px = size_px,
				is_combining = i > 0 && infos[i].cluster == infos[i - 1].cluster,
			})
			i += 1
			continue
		}

		// .notdef cluster span [c0..c1): hand to next candidate face in
		// order, or pull from loaded pool / OS Fontconfig discovery.
		j := i
		for j < n && infos[j].codepoint == 0 {
			j += 1
			for j < n && infos[j].cluster == infos[j - 1].cluster {
				j += 1
			}
		}
		c1 := j < n ? infos[j].cluster : u32(len(text_str))
		if c1 < c0 { c1 = c0 }
		sub := text_str[c0:c1]
		cp, _ := utf8.decode_rune_in_string(sub)
		is_ctrl := no_glyph_to_find(cp)

		if oi + 1 == order_n^ && !is_ctrl && !miss_ring_has(cache, cp) && order_n^ < len(order^) {
			found := FACE_NONE
			if fid, ok := find_loaded_face_covering(cache, order[:order_n^], cp); ok {
				found = fid
			} else if cache.impl.discover_codepoint != nil {
				if fid, ok := cache.impl.discover_codepoint(cache, family_hint, weight, slant, cp); ok {
					if !order_contains(order[:order_n^], fid) && hb_face_has_codepoint(cache, fid, cp) {
						found = fid
					}
				}
			}
			if found != FACE_NONE {
				order[order_n^] = found
				order_n^ += 1
			} else {
				miss_ring_record(cache, cp)
			}
		}

		if oi + 1 < order_n^ && !is_ctrl && len(sub) > 0 {
			flush_hinted(cache, face_id, entry.is_fixed, hinted, size_px, out, &seg_start)
			shape_rec(cache, family_hint, weight, slant, order, order_n, oi + 1, sub, size_px, letter_spacing, hinted, base_byte + c0, out, had_tofu)
			seg_start = len(out^)
		} else {
			if !is_ctrl { had_tofu^ = true }
			for k := i; k < j; k += 1 {
				adv := entry.is_fixed ? size_px : f32(poss[k].x_advance) * scale
				append(out, Glyph{
					face = face_id,
					glyph_index = 0,
					advance = adv + letter_spacing,
					x_offset = 0,
					y_offset = 0,
					cluster = base_byte + infos[k].cluster,
					size_px = size_px,
					is_combining = k > 0 && infos[k].cluster == infos[k - 1].cluster,
				})
			}
		}
		i = j
	}
	flush_hinted(cache, face_id, entry.is_fixed, hinted, size_px, out, &seg_start)
}

impl_shape :: proc(cache: ^Cache, text_str: string, font_id: Font_Id, size_px: f32, letter_spacing: f32, hinted: bool) -> (Shaped_Run, bool) {
	assert(font_id != FONT_NONE && int(font_id) <= len(cache.specs), "bad Font_Id")
	if len(text_str) == 0 { return Shaped_Run{}, false }
	// Copy role metadata by value before shaping (cold discovery may append
	// to cache.faces, though cache.specs stays unchanged).
	role := &cache.specs[int(font_id) - 1]
	order: [64]Face_Id
	order_n := 0
	order[order_n] = role.primary
	order_n += 1
	for fb in role.chain {
		if order_n >= len(order) { break }
		if !order_contains(order[:order_n], fb) {
			order[order_n] = fb
			order_n += 1
		}
	}
	family_hint := role.family_hint
	weight := role.weight
	slant := role.slant

	tmp := make([dynamic]Glyph, 0, len(text_str))
	defer delete(tmp)
	had_tofu := false
	shape_rec(cache, family_hint, weight, slant, &order, &order_n, 0, text_str, size_px, letter_spacing, hinted, 0, &tmp, &had_tofu)

	glyphs := make([]Glyph, len(tmp), cache.arena)
	copy(glyphs, tmp[:])
	width: f32 = 0
	for g in glyphs { width += g.advance }
	return Shaped_Run{glyphs = glyphs, width = width}, had_tofu
}

// adj_face_for returns the single per-concrete-face FT face used for hinted
// advance reads (resized per call; bounded to one face per loaded face).
adj_face_for :: proc(cache: ^Cache, entry: ^Face_Entry, face_id: Face_Id, size_px: f32) -> FT_Face {
	if entry.is_fixed { return nil }
	face: FT_Face
	for &af in cache.adj_faces {
		if af.face == face_id {
			face = af.ft_face
			break
		}
	}
	if face == nil {
		if entry.data != nil {
			if FT_New_Memory_Face(cache.ft_library, raw_data(entry.data), i64(len(entry.data)), i64(entry.face_index), &face) != 0 {
				return nil
			}
		} else if len(entry.path) > 0 {
			c_path := strings.clone_to_cstring(entry.path, cache.arena)
			defer delete(c_path, cache.arena)
			if FT_New_Face(cache.ft_library, c_path, i64(entry.face_index), &face) != 0 {
				return nil
			}
		} else {
			return nil
		}
		append(&cache.adj_faces, Adj_Face{face = face_id, ft_face = face})
	}
	cs := i64(size_px * 64.0 + 0.5)
	if FT_Set_Char_Size(face, 0, cs, 72, 72) != 0 {
		return nil
	}
	return face
}

adjust_hinted_advances :: proc(cache: ^Cache, face_id: Face_Id, size_px: f32, glyphs: []Glyph) {
	if face_id == FACE_NONE || int(face_id) > len(cache.faces) { return }
	entry := &cache.faces[int(face_id) - 1]
	if entry.is_fixed { return }
	size_bits := bits_of(size_px)
	adj: FT_Face
	slot: ^FT_GlyphSlotRec
	for i in 0..<len(glyphs) {
		gid := glyphs[i].glyph_index
		k := (u64(face_id) << 48) ~ (u64(size_bits) << 20) ~ u64(gid)
		if delta, ok := cache.adv_deltas[k]; ok {
			glyphs[i].advance += delta
			continue
		}
		if adj == nil {
			adj = adj_face_for(cache, entry, face_id, size_px)
			if adj == nil { return }
			adj_rec := cast(^FT_FaceRec)(rawptr(adj))
			slot = cast(^FT_GlyphSlotRec)(rawptr(adj_rec.glyph))
			if slot == nil { return }
		}
		if FT_Load_Glyph(adj, gid, FT_LOAD_TARGET_LIGHT) != 0 { continue }
		hinted_adv := f32(slot.advance.x) / 64.0
		if FT_Load_Glyph(adj, gid, FT_LOAD_NO_HINTING) != 0 { continue }
		unhinted_adv := f32(slot.advance.x) / 64.0
		delta := hinted_adv - unhinted_adv
		if len(cache.adv_deltas) >= 4096 { clear(&cache.adv_deltas) }
		cache.adv_deltas[k] = delta
		glyphs[i].advance += delta
	}
}

// Pen-callback outline rasterizer: hb_font_draw_glyph feeds move/line/
// quad/cubic segments in FONT UNITS, y-UP. We flatten to subpaths,
// track the true bbox over every emitted point (curve extrema
// included), scan-fill even-odd at 4x supersampling, and emit rows
// TOP-DOWN (row 0 = top of glyph) with bearings in the FT convention:
// left = floor(min_x) from pen origin, top = ceil(max_y) from baseline.
// (Slice-2 first cut had three defects here — span fill painted one
// pixel column per span, bbox missed curve extrema, rows were
// bottom-up — all caught by the slice-3 visual pass; pixel-content
// tests now guard 'o'/'H' shapes structurally.)
raster_outline :: struct {
	min_x, min_y, max_x, max_y: f32,
	scale: f32, // font-units -> px (size_px / upem)
	pts: [dynamic][2]f32, // flattened, scaled, pen space (y-up)
	sub_start: [dynamic]i32, // subpath start indices into pts
	cx, cy: f32, // current point (unscaled pen space)
	sx0, sy0: f32, // current subpath start (unscaled)
}

rast_pt :: proc(r: ^raster_outline, x, y: f32) {
	sx := x * r.scale
	sy := y * r.scale
	append(&r.pts, [2]f32{sx, sy})
	if sx < r.min_x { r.min_x = sx }
	if sy < r.min_y { r.min_y = sy }
	if sx > r.max_x { r.max_x = sx }
	if sy > r.max_y { r.max_y = sy }
}

rast_move :: proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, x, y: f32, user_data: rawptr) {
	context = runtime.default_context()
	r := cast(^raster_outline)draw_data
	r.cx = x; r.cy = y
	r.sx0 = x; r.sy0 = y
	append(&r.sub_start, i32(len(r.pts)))
	rast_pt(r, x, y)
}
rast_line :: proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, x, y: f32, user_data: rawptr) {
	context = runtime.default_context()
	r := cast(^raster_outline)draw_data
	r.cx = x; r.cy = y
	rast_pt(r, x, y)
}
rast_quad :: proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, cx, cy, x, y: f32, user_data: rawptr) {
	context = runtime.default_context()
	r := cast(^raster_outline)draw_data
	for i in 1..=8 {
		t := f32(i) / 8.0
		mt := 1 - t
		px := mt*mt*r.cx + 2*mt*t*cx + t*t*x
		py := mt*mt*r.cy + 2*mt*t*cy + t*t*y
		rast_pt(r, px, py)
	}
	r.cx = x; r.cy = y
}
rast_cubic :: proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, c1x, c1y, c2x, c2y, x, y: f32, user_data: rawptr) {
	context = runtime.default_context()
	r := cast(^raster_outline)draw_data
	for i in 1..=12 {
		t := f32(i) / 12.0
		mt := 1 - t
		px := mt*mt*mt*r.cx + 3*mt*mt*t*c1x + 3*mt*t*t*c2x + t*t*t*x
		py := mt*mt*mt*r.cy + 3*mt*mt*t*c1y + 3*mt*t*t*c2y + t*t*t*y
		rast_pt(r, px, py)
	}
	r.cx = x; r.cy = y
}
rast_close :: proc "c" (dfuncs: hb_draw_funcs_t, draw_data: rawptr, st: rawptr, user_data: rawptr) {
	context = runtime.default_context()
	r := cast(^raster_outline)draw_data
	r.cx = r.sx0; r.cy = r.sy0
	rast_pt(r, r.sx0, r.sy0)
}


// --- hinted rasterization via the typed FT_GlyphSlotRec mirror ---
FT_LOAD_NO_SCALE :: i32(1 << 0)
FT_LOAD_NO_HINTING :: i32(2)
FT_LOAD_NO_BITMAP :: i32(1 << 3)
FT_LOAD_TARGET_LIGHT :: i32(1 << 16) // hintstyle=slight (system fontconfig peer)
FT_LOAD_COLOR :: i32(1 << 20)
FT_LOAD_DEFAULT :: i32(0)
FT_RENDER_NORMAL :: i32(0)
FT_PIXEL_MODE_MONO :: u8(1)
FT_PIXEL_MODE_GRAY :: u8(2)
FT_PIXEL_MODE_BGRA :: u8(7)

// FreeType ftcolor.h constants.
FT_COLOR_INCLUDE_ROOT_TRANSFORM :: i32(0)
FT_COLOR_NO_ROOT_TRANSFORM :: i32(1)
FT_COLR_PAINTFORMAT_COLR_LAYERS :: i32(1)
FT_COLR_PAINTFORMAT_SOLID :: i32(2)
FT_COLR_PAINTFORMAT_LINEAR_GRADIENT :: i32(4)
FT_COLR_PAINTFORMAT_RADIAL_GRADIENT :: i32(6)
FT_COLR_PAINTFORMAT_SWEEP_GRADIENT :: i32(8)
FT_COLR_PAINTFORMAT_GLYPH :: i32(10)
FT_COLR_PAINTFORMAT_COLR_GLYPH :: i32(11)
FT_COLR_PAINTFORMAT_TRANSFORM :: i32(12)
FT_COLR_PAINTFORMAT_TRANSLATE :: i32(14)
FT_COLR_PAINTFORMAT_SCALE :: i32(16)
FT_COLR_PAINTFORMAT_ROTATE :: i32(24)
FT_COLR_PAINTFORMAT_SKEW :: i32(28)
FT_COLR_PAINTFORMAT_COMPOSITE :: i32(32)
FT_COLR_PAINT_EXTEND_PAD :: i32(0)
FT_COLR_PAINT_EXTEND_REPEAT :: i32(1)
FT_COLR_PAINT_EXTEND_REFLECT :: i32(2)
FT_COLR_COMPOSITE_CLEAR :: i32(0)
FT_COLR_COMPOSITE_SRC :: i32(1)
FT_COLR_COMPOSITE_DEST :: i32(2)
FT_COLR_COMPOSITE_SRC_OVER :: i32(3)
FT_COLR_COMPOSITE_DEST_OVER :: i32(4)
FT_COLR_COMPOSITE_SRC_IN :: i32(5)
FT_COLR_COMPOSITE_DEST_IN :: i32(6)
FT_COLR_COMPOSITE_SRC_OUT :: i32(7)
FT_COLR_COMPOSITE_DEST_OUT :: i32(8)
FT_COLR_COMPOSITE_SRC_ATOP :: i32(9)
FT_COLR_COMPOSITE_DEST_ATOP :: i32(10)
FT_COLR_COMPOSITE_XOR :: i32(11)
FT_COLR_COMPOSITE_PLUS :: i32(12)
FT_COLR_COMPOSITE_SCREEN :: i32(13)
FT_COLR_COMPOSITE_OVERLAY :: i32(14)
FT_COLR_COMPOSITE_DARKEN :: i32(15)
FT_COLR_COMPOSITE_LIGHTEN :: i32(16)
FT_COLR_COMPOSITE_COLOR_DODGE :: i32(17)
FT_COLR_COMPOSITE_COLOR_BURN :: i32(18)
FT_COLR_COMPOSITE_HARD_LIGHT :: i32(19)
FT_COLR_COMPOSITE_SOFT_LIGHT :: i32(20)
FT_COLR_COMPOSITE_DIFFERENCE :: i32(21)
FT_COLR_COMPOSITE_EXCLUSION :: i32(22)
FT_COLR_COMPOSITE_MULTIPLY :: i32(23)
FT_COLR_COMPOSITE_HSL_HUE :: i32(24)
FT_COLR_COMPOSITE_HSL_SATURATION :: i32(25)
FT_COLR_COMPOSITE_HSL_COLOR :: i32(26)
FT_COLR_COMPOSITE_HSL_LUMINOSITY :: i32(27)

@(private = "file")
scale_glyph_bitmap :: proc(cache: ^Cache, src_alpha, src_color: []u8, sw, sh, dw, dh: i32) -> (alpha, color: []u8) {
	alpha = make([]u8, int(dw) * int(dh), cache.arena)
	if src_color != nil {
		color = make([]u8, int(dw) * int(dh) * 4, cache.arena)
	}
	sx_scale := f32(sw) / f32(dw)
	sy_scale := f32(sh) / f32(dh)
	for dy in 0..<int(dh) {
		y0 := int(math.floor(f32(dy) * sy_scale))
		y1 := int(math.ceil(f32(dy + 1) * sy_scale))
		if y0 < 0 { y0 = 0 }
		if y1 > int(sh) { y1 = int(sh) }
		if y1 <= y0 { y1 = min(y0 + 1, int(sh)) }
		for dx in 0..<int(dw) {
			x0 := int(math.floor(f32(dx) * sx_scale))
			x1 := int(math.ceil(f32(dx + 1) * sx_scale))
			if x0 < 0 { x0 = 0 }
			if x1 > int(sw) { x1 = int(sw) }
			if x1 <= x0 { x1 = min(x0 + 1, int(sw)) }
			if src_color != nil {
				// sources and destination are premultiplied sRGB bytes:
				// average channels and alpha independently
				sr, sg, sb, sa: u64
				cnt: u64
				for sy in y0..<y1 {
					for sx in x0..<x1 {
						si := (sy * int(sw) + sx) * 4
						sr += u64(src_color[si + 0])
						sg += u64(src_color[si + 1])
						sb += u64(src_color[si + 2])
						sa += u64(src_color[si + 3])
						cnt += 1
					}
				}
				if cnt > 0 {
					di := (dy * int(dw) + dx) * 4
					out_a := u8(sa / cnt)
					color[di + 0] = u8(min(sr / cnt, 255))
					color[di + 1] = u8(min(sg / cnt, 255))
					color[di + 2] = u8(min(sb / cnt, 255))
					color[di + 3] = out_a
					alpha[dy * int(dw) + dx] = out_a
				}
			} else {
				sa: u32
				cnt: u32
				for sy in y0..<y1 {
					for sx in x0..<x1 {
						sa += u32(src_alpha[sy * int(sw) + sx])
						cnt += 1
					}
				}
				if cnt > 0 {
					alpha[dy * int(dw) + dx] = u8(sa / cnt)
				}
			}
		}
	}
	return alpha, color
}

@(private = "file")
face_glyph_colrv1_probe :: proc(face: FT_Face, glyph_index: u32) -> bool {
	root := FT_OpaquePaint{}
	return FT_Get_Color_Glyph_Paint(face, glyph_index, FT_COLOR_INCLUDE_ROOT_TRANSFORM, &root) != 0
}

// face_glyph_rasterizable probes one glyph through the same FreeType
// load/render path the renderer uses and reports whether it produces
// non-empty coverage. A color face whose base glyph has no outline and no
// bitmap strike is accepted when it exposes a COLR v1 paint graph so
// fallback discovery can select it instead of skipping a blank advance.
face_glyph_rasterizable :: proc(face: FT_Face, glyph_index: u32) -> bool {
	rec := cast(^FT_FaceRec)(rawptr(face))
	if rec == nil || glyph_index == 0 { return false }
	is_scalable := (rec.face_flags & FT_FACE_FLAG_SCALABLE) != 0
	is_fixed := !is_scalable && (rec.face_flags & FT_FACE_FLAG_FIXED_SIZES) != 0 && rec.num_fixed_sizes > 0
	has_color := (rec.face_flags & FT_FACE_FLAG_COLOR) != 0
	if is_fixed {
		if _, _, ok := select_best_strike(face, 32); !ok { return false }
	} else {
		if FT_Set_Pixel_Sizes(face, 0, 32) != 0 { return false }
	}
	flags: i32
	if is_fixed {
		flags = has_color ? FT_LOAD_COLOR : FT_LOAD_DEFAULT
	} else {
		flags = FT_LOAD_TARGET_LIGHT
		if has_color { flags |= FT_LOAD_COLOR }
	}
	if FT_Load_Glyph(face, glyph_index, flags) == 0 {
		slot := cast(^FT_GlyphSlotRec)(rawptr(rec.glyph))
		if slot != nil && FT_Render_Glyph(FT_GlyphSlot(rawptr(slot)), FT_RENDER_NORMAL) == 0 {
			bm := slot.bitmap
			if bm.buffer != nil && bm.width > 0 && bm.rows > 0 &&
			   (bm.pixel_mode == FT_PIXEL_MODE_GRAY || bm.pixel_mode == FT_PIXEL_MODE_BGRA) {
				return true
			}
		}
	}
	return has_color && face_glyph_colrv1_probe(face, glyph_index)
}

@(private = "file")
ft_copy_slot_bitmap :: proc(cache: ^Cache, entry: ^Face_Entry, slot: ^FT_GlyphSlotRec, strike_ppem, size_px: f32) -> (Glyph_Bitmap, bool) {
	bm := slot.bitmap
	rows := int(bm.rows)
	width := int(bm.width)
	pitch_i := int(bm.pitch)
	if rows <= 0 || width <= 0 || rows > 512 || width > 512 { return {}, false }
	if bm.buffer == nil { return {}, false }
	// only GRAY and BGRA have the 1-byte/4-byte-per-pixel layouts
	// this copier reads; MONO/GRAY2/GRAY4/LCD are rejected so the pen
	// rasterizer handles them instead of over-reading the buffer
	pixel_mode := bm.pixel_mode
	if pixel_mode != FT_PIXEL_MODE_GRAY && pixel_mode != FT_PIXEL_MODE_BGRA {
		return {}, false
	}
	left := slot.bitmap_left
	top := slot.bitmap_top
	apitch := pitch_i < 0 ? -pitch_i : pitch_i
	flip := pitch_i < 0
	alpha := make([]u8, width * rows, cache.arena)
	var_color: []u8
	if pixel_mode == FT_PIXEL_MODE_BGRA {
		var_color = make([]u8, width * rows * 4, cache.arena)
	}
	for y in 0..<rows {
		sy := flip ? (rows - 1 - y) : y
		src_row := cast([^]u8)(rawptr(uintptr(rawptr(bm.buffer)) + uintptr(sy * apitch)))
		if pixel_mode == FT_PIXEL_MODE_BGRA {
			for x in 0..<width {
				b_, g_, r_, a_ := src_row[x*4+0], src_row[x*4+1], src_row[x*4+2], src_row[x*4+3]
				// FT_PIXEL_MODE_BGRA is premultiplied sRGB; keep the
				// premultiplied bytes (BGRA -> RGBA) so bilinear filtering
				// never bleeds transparent black into colour edges.
				di := (y*width + x) * 4
				var_color[di+0] = r_
				var_color[di+1] = g_
				var_color[di+2] = b_
				var_color[di+3] = a_
				alpha[y*width+x] = a_
			}
		} else {
			copy(alpha[y*width:(y+1)*width], src_row[:width])
		}
	}
	if entry.is_fixed && strike_ppem > 0 && math.abs(strike_ppem - size_px) > 0.5 {
		ratio := size_px / strike_ppem
		dw := max(i32(math.round(f32(width) * ratio)), 1)
		dh := max(i32(math.round(f32(rows) * ratio)), 1)
		s_alpha, s_color := scale_glyph_bitmap(cache, alpha, var_color, i32(width), i32(rows), dw, dh)
		delete(alpha, cache.arena)
		if var_color != nil { delete(var_color, cache.arena) }
		s_left := i32(math.round(f32(left) * ratio))
		s_top := i32(math.round(f32(top) * ratio))
		return Glyph_Bitmap{width = dw, height = dh, pitch = dw, left = s_left, top = s_top, alpha = s_alpha, color = s_color}, true
	}
	return Glyph_Bitmap{width = i32(width), height = i32(rows), pitch = i32(width), left = i32(left), top = i32(top), alpha = alpha, color = var_color}, true
}

// ft_rasterize renders `glyph_index` hinted (or unhinted) at size_px
// via FT_Set_Char_Size (or FT_Select_Size for fixed-strike color emoji
// fonts) + Load + Render, restoring the F=32 shaping size afterwards.
ft_rasterize :: proc(cache: ^Cache, entry: ^Face_Entry, glyph_index: u32, size_px: f32, hinted: bool) -> (Glyph_Bitmap, bool) {
	face := entry.ft_face
	strike_ppem: f32 = 0
	if entry.is_fixed {
		_, ppem, ok := select_best_strike(face, size_px)
		if !ok { return {}, false }
		strike_ppem = ppem
	} else {
		cs := i64(size_px * 64.0 + 0.5)
		if FT_Set_Char_Size(face, 0, cs, 72, 72) != 0 { return {}, false }
	}
	defer if !entry.is_fixed { FT_Set_Pixel_Sizes(face, 0, 32) } // restore shaping pin (F=32)

	flags: i32
	if entry.is_fixed {
		flags = entry.has_color ? FT_LOAD_COLOR : FT_LOAD_DEFAULT
	} else {
		flags = hinted ? FT_LOAD_TARGET_LIGHT : FT_LOAD_NO_HINTING
		if entry.has_color { flags |= FT_LOAD_COLOR }
	}
	if FT_Load_Glyph(face, glyph_index, flags) == 0 {
		face_rec := cast(^FT_FaceRec)(rawptr(face))
		slot := cast(^FT_GlyphSlotRec)(rawptr(face_rec.glyph))
		if slot != nil && FT_Render_Glyph(FT_GlyphSlot(rawptr(slot)), FT_RENDER_NORMAL) == 0 {
			if bm, ok := ft_copy_slot_bitmap(cache, entry, slot, strike_ppem, size_px); ok {
				return bm, true
			}
		}
	}
	if entry.has_color {
		root := FT_OpaquePaint{}
		if FT_Get_Color_Glyph_Paint(face, glyph_index, FT_COLOR_INCLUDE_ROOT_TRANSFORM, &root) != 0 {
			if bm, ok := colrv1_rasterize(cache, entry, glyph_index, size_px, root); ok {
				return bm, true
			}
		}
	}
	return {}, false
}

hb_rasterize :: proc(cache: ^Cache, face_id: Face_Id, glyph_index: u32, size_px: f32, hinted: bool) -> (Glyph_Bitmap, Error) {
	// hinted is accepted for cache-key parity; pen rasterization is
	// unhinted by construction (documented divergence, spec §4).
	entry := hb_face_entry(cache, face_id)
	font := entry.hb_font
	// primary: hinted FT render (crisp stems — the perceived-sharpness fix);
	// pen scan-fill remains the fallback when slot discovery fails.
	if bm, ok := ft_rasterize(cache, entry, glyph_index, size_px, hinted); ok {
		return bm, .None
	}
	if entry.is_fixed {
		return Glyph_Bitmap{}, .None
	}
	r := raster_outline{min_x = 1e9, min_y = 1e9, max_x = -1e9, max_y = -1e9, scale = size_px / f32(max(hb_face_get_upem(hb_font_get_face(font)), 1))}
	draw_funcs := hb_draw_funcs_create()
	defer hb_draw_funcs_destroy(draw_funcs)
	// pen callbacks receive the REGISTERED user_data (not draw_glyph's arg)
	hb_draw_funcs_set_move_to_func(draw_funcs, rast_move, &r, nil)
	hb_draw_funcs_set_line_to_func(draw_funcs, rast_line, &r, nil)
	hb_draw_funcs_set_quadratic_to_func(draw_funcs, rast_quad, &r, nil)
	hb_draw_funcs_set_cubic_to_func(draw_funcs, rast_cubic, &r, nil)
	hb_draw_funcs_set_close_path_func(draw_funcs, rast_close, &r, nil)
	// Zero emitted points means blank/invalid glyph.
	hb_font_draw_glyph(font, glyph_index, draw_funcs, &r)
	defer delete(r.pts)
	defer delete(r.sub_start)
	if len(r.pts) == 0 { return Glyph_Bitmap{}, .None }

	// integer pixel bounds (pen space, y-up): rows [ymin_f, ymax_f)
	ymin_f := int(floorf(r.min_y))
	ymax_f := int(ceilf(r.max_y))
	xmin_f := int(floorf(r.min_x))
	xmax_f := int(ceilf(r.max_x))
	w := xmax_f - xmin_f
	h := ymax_f - ymin_f
	if w <= 0 || h <= 0 { return Glyph_Bitmap{}, .None }

	SS :: 4
	acc := make([]u8, w*h*SS*SS, cache.arena)
	defer delete(acc)

	// edges per subpath (start..start) with close implicit by repeat pt
	xs := make([dynamic]f32, 0, 16)
	defer delete(xs)
	for yy in ymin_f..<ymax_f {
		// bitmap row (top-down) for this pen-y band:
		// pen rows iterate upward; acc row = (ymax_f-1-yy) after flip below
		for sy in 0..<SS {
			py := f32(yy) + (f32(sy) + 0.5) / SS
			clear(&xs)
			// gather crossings from every subpath segment
			for si in 0..<len(r.sub_start) {
				a_idx := int(r.sub_start[si])
				b_idx := si + 1 < len(r.sub_start) ? int(r.sub_start[si+1]) : len(r.pts)
				for i in a_idx..<b_idx - 1 {
					a := r.pts[i]
					b := r.pts[i+1]
					if (a[1] <= py && b[1] > py) || (b[1] <= py && a[1] > py) {
						t := (py - a[1]) / (b[1] - a[1])
						append(&xs, a[0] + t * (b[0] - a[0]))
					}
				}
			}
			for i in 1..<len(xs) {
				for j := i; j > 0 && xs[j] < xs[j-1]; j -= 1 { xs[j], xs[j-1] = xs[j-1], xs[j] }
			}
			// fill spans between crossing pairs at subpixel resolution
			for xi := 0; xi + 1 < len(xs); xi += 2 {
				xa := xs[xi]
				xb := xs[xi+1]
				sx0 := int(ceilf(xa * SS - 0.5 - f32(xmin_f) * SS))
				for sx := sx0; ; sx += 1 {
					cx := f32(xmin_f) + (f32(sx) + 0.5) / SS
					if cx >= xb { break }
					if cx < xa { continue }
					if sx < 0 || sx >= w * SS { continue }
					acc[((yy-ymin_f)*SS + sy) * (w*SS) + sx] = 255
				}
			}
		}
	}
	// downsample with vertical flip (pen y-up -> bitmap top-down)
	alpha := make([]u8, w*h, cache.arena)
	for yy in 0..<h {
		// yy is pen row from bottom (ymin_f + yy)
		dy := h - 1 - yy
		for x in 0..<w {
			sum: u32 = 0
			for sy in 0..<SS {
				for sx in 0..<SS {
					sum += u32(acc[((yy*SS+sy) * w + x) * SS + sx])
				}
			}
			alpha[dy*w + x] = u8(sum / (SS*SS))
		}
	}
	return Glyph_Bitmap{
		width = i32(w), height = i32(h), pitch = i32(w),
		left = i32(xmin_f), top = i32(ymax_f),
		alpha = alpha,
	}, .None
}

floorf :: proc(v: f32) -> f32 {
	i := int(v)
	if v < 0 && f32(i) != v { i -= 1 }
	return f32(i)
}

ceilf :: proc(v: f32) -> f32 {
	i := int(v)
	if v > 0 && f32(i) != v { i += 1 }
	return f32(i)
}

harfbuzz_backend :: proc() -> Backend {
	return Backend{
		init = hb_init, deinit = hb_deinit,
		load_face = hb_load_face, load_face_file = hb_load_face_file,
		face_metrics = hb_face_metrics, shape = impl_shape,
		rasterize = hb_rasterize,
		face_has_codepoint = hb_face_has_codepoint,
		face_glyph_index = hb_face_glyph_index,
		discover_family = hb_discover_family,
		discover_codepoint = hb_discover_codepoint,
	}
}

package text

import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Cache is the persistent text store: concrete face pool, role/spec
// table, shaping cache, glyph atlas, and OS font resolver. One per shell
// (shared across windows). Allocations come from the caller-supplied
// allocator (host-owned).
Cache :: struct {
	backend:     Backend_Kind,
	impl:        Backend,
	ft_library:  FT_Library,
	resolver_state:     rawptr, // FcConfig* on desktop, Android_Font_State* on Android
	resolver_init_tried: bool,
	disable_system_fonts: bool, // tests set true: never touch Fontconfig/OS fonts
	faces:       [dynamic]Face_Entry, // 1-based Face_Id -> faces[id - 1]
	specs:       [dynamic]Font_Role, // 1-based Font_Id -> specs[id - 1]
	face_epoch:  u64, // bumped on every concrete face load (invalidates cached tofu)
	miss_ring:   [64]rune, // codepoints proven uncovered by system fonts
	miss_len:    int,
	miss_next:   int,
	arena:       mem.Allocator,

	// shaping cache: full-keyed O(1) table + stable entry slots
	shaped:          [dynamic]Shaped_Entry,
	shaped_table:    []i32, // open addressing: slot -> entry index + 1
	shaped_free:     [dynamic]i32, // dead entry slot reuse list
	shaped_bytes:    int, // running byte sum of alive shaped entries
	shaped_cap_bytes: int, // 0 = uncapped

	frame_no: u64, // stamped by ui/shell each frame (eviction grace clock)
	tab_columns: u8, // tab stop width in space columns (0 value = default)

	// glyph atlas: row-packed R8 alpha plane + lazy RGBA color plane
	// with independent packing cursors and generation-tracked resets.
	atlas_alpha:     []u8,
	atlas_color:     []u8,
	atlas_w:         i32,
	atlas_h:         i32,
	atlas_cursor_x:  i32,
	atlas_cursor_y:  i32,
	atlas_row_h:     i32,
	color_cursor_x:  i32,
	color_cursor_y:  i32,
	color_row_h:     i32,
	atlas_gen:       u64,
	alpha_reset_gen: u64,
	color_reset_gen: u64,

	glyphs:       [dynamic]Glyph_Entry,
	glyph_table:  []i32, // open addressing: slot -> glyph entry index + 1
	adj_faces:    [dynamic]Adj_Face, // one hinting face per concrete face (bounded)
	adv_deltas:   map[u64]f32, // (face, size_bits, gid) -> (hinted - unhinted) advance delta
	metrics_memo: [dynamic]Metrics_Memo,
	resolve_cache: map[u64]Font_Id, // (role, weight, slant) -> derived Font_Id
	approx_tables: [dynamic]Approx_Table, // bounded per-(font,size) char advance memo
}

// Font_Role is one declared Font_Id: primary face, optional explicit
// fallback faces, and style hint for OS cold fallback discovery.
Font_Role :: struct {
	primary:     Face_Id,
	chain:       [dynamic]Face_Id,
	family_hint: string, // owned in cache.arena
	families:    []string, // declared family chain, owned strings in cache.arena
	weight:      u16,
	slant:       Font_Slant,
}

// Approx_Slot is one memoized single-character advance. known distinguishes
// "not measured yet" from a measured refusal (control, fallback, tofu).
Approx_Slot :: struct {
	known:   bool,
	ok:      bool,
	advance: f32,
}

// Approx_Table memoizes single-character advances for one (font, quantized
// size). ASCII stays inline; other runes use a bounded map. Table count and
// map size are capped so exotic size animation cannot grow the cache
// unboundedly; past the cap advances are computed uncached.
Approx_Table :: struct {
	font:      Font_Id,
	size_bits: u32,
	ascii:     [128]Approx_Slot,
	other:     map[rune]Approx_Slot,
}

APPROX_MAX_TABLES :: 64
APPROX_MAX_OTHER :: 4096

Backend_Kind :: enum { Harfbuzz, DirectWrite }

Shaped_Entry :: struct {
	alive:        bool,
	hash:         u64,
	font:         Font_Id,
	size_bits:    u32,
	spacing_bits: u32,
	origin_q:     i32, // row origin in 1/64 px (tabs only; 0 otherwise)
	tab_cols:     u8, // tab stop columns (tabs only; 0 otherwise)
	hinted:       bool, // hinted advance adjustment applied
	show_tabs:    bool, // tabs drawn as arrows (tabs only; false otherwise)
	had_tofu:     bool, // true if any non-control glyph fell back to gid 0
	epoch:        u64, // face_epoch when shaped (re-shapes on bump if had_tofu)
	text:         string, // owned copy in arena (full-key equality)
	spans:        []Span, // geometry spans copy (nil = plain run)
	run:          Shaped_Run,
	bytes:        int,
	touched:      u64,
}

DEFAULT_TAB_COLUMNS :: 4

Glyph_Entry :: struct {
	hash:      u64,
	face:      Face_Id,
	size_bits: u32,
	glyph_id:  u32,
	hinted:    bool,
	rect:      Atlas_Rect,
	left:      i32,
	top:       i32,
	color:     bool,
	touched:   u64,
}

Atlas_Rect :: struct { x, y, w, h: i32 }

init :: proc(cache: ^Cache, allocator: mem.Allocator, backend := Backend_Kind.Harfbuzz) -> Error {
	cache.arena = allocator
	cache.backend = backend
	cache.tab_columns = DEFAULT_TAB_COLUMNS
	cache.faces.allocator = allocator
	cache.specs.allocator = allocator
	cache.shaped.allocator = allocator
	cache.shaped_free.allocator = allocator
	cache.glyphs.allocator = allocator
	cache.adj_faces.allocator = allocator
	cache.adv_deltas.allocator = allocator
	cache.metrics_memo.allocator = allocator
	cache.resolve_cache.allocator = allocator
	cache.approx_tables.allocator = allocator
	switch backend {
	case .Harfbuzz: cache.impl = harfbuzz_backend()
	case .DirectWrite: return .Bad_Font_Data // Windows backend not implemented
	}
	return cache.impl.init(cache)
}

deinit :: proc(cache: ^Cache) {
	// backend teardown destroys FT faces/adj faces/library + Fontconfig
	// first: they reference the face backing bytes freed below
	if cache.impl.deinit != nil { cache.impl.deinit(cache) }
	for &e in cache.shaped {
		if e.alive {
			if e.run.glyphs != nil { delete(e.run.glyphs, cache.arena) }
			if e.text != "" { delete(e.text, cache.arena) }
			if e.spans != nil { delete(e.spans, cache.arena) }
		}
	}
	for &sp in cache.specs {
		delete(sp.chain)
		if sp.family_hint != "" { delete(sp.family_hint, cache.arena) }
		for fam in sp.families {
			if fam != "" { delete(fam, cache.arena) }
		}
		if sp.families != nil { delete(sp.families, cache.arena) }
	}
	for &tbl in cache.approx_tables {
		delete(tbl.other)
	}
	delete(cache.approx_tables)
	for &f in cache.faces {
		if f.data != nil { delete(f.data, cache.arena) }
		if f.path != "" { delete(f.path, cache.arena) }
	}
	delete(cache.specs)
	delete(cache.faces)
	delete(cache.shaped)
	if cache.shaped_table != nil { delete(cache.shaped_table) }
	delete(cache.shaped_free)
	delete(cache.glyphs)
	if cache.glyph_table != nil { delete(cache.glyph_table) }
	delete(cache.metrics_memo)
	delete(cache.adj_faces)
	delete(cache.adv_deltas)
	delete(cache.resolve_cache)
	if cache.atlas_alpha != nil { delete(cache.atlas_alpha, cache.arena) }
	if cache.atlas_color != nil { delete(cache.atlas_color, cache.arena) }
}

// bump_face_epoch advances face_epoch and clears negative codepoint misses
// whenever a new concrete face joins the pool.
bump_face_epoch :: proc(cache: ^Cache) {
	cache.face_epoch += 1
	cache.miss_len = 0
	cache.miss_next = 0
}

miss_ring_has :: proc(cache: ^Cache, cp: rune) -> bool {
	for i in 0..<cache.miss_len {
		if cache.miss_ring[i] == cp { return true }
	}
	return false
}

miss_ring_record :: proc(cache: ^Cache, cp: rune) {
	if miss_ring_has(cache, cp) { return }
	cache.miss_ring[cache.miss_next] = cp
	cache.miss_next = (cache.miss_next + 1) % len(cache.miss_ring)
	if cache.miss_len < len(cache.miss_ring) { cache.miss_len += 1 }
}

// load_face_copy copies font bytes into cache-owned memory and returns a
// 1-based concrete Face_Id (caller may free their slice).
load_face_copy :: proc(cache: ^Cache, data: []byte, face_index: i32 = 0) -> (Face_Id, Error) {
	owned := make([]byte, len(data), cache.arena)
	if owned == nil { return FACE_NONE, .Out_Of_Memory }
	copy(owned, data)
	id, err := cache.impl.load_face(cache, owned, face_index)
	if err != .None {
		delete(owned, cache.arena)
		return FACE_NONE, err
	}
	bump_face_epoch(cache)
	return id, .None
}

// load_face_file opens a file-backed font (deduplicated by path +
// face_index) and returns a 1-based concrete Face_Id.
load_face_file :: proc(cache: ^Cache, path: string, face_index: i32 = 0) -> (Face_Id, Error) {
	if len(path) == 0 { return FACE_NONE, .Io }
	for i in 0..<len(cache.faces) {
		f := &cache.faces[i]
		if f.path == path && f.face_index == face_index {
			return Face_Id(i + 1), .None
		}
	}
	id, err := cache.impl.load_face_file(cache, path, face_index)
	if err != .None { return FACE_NONE, err }
	bump_face_epoch(cache)
	return id, .None
}

families_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) {
		if a[i] != b[i] { return false }
	}
	return true
}

families_clone :: proc(cache: ^Cache, families: []string) -> []string {
	if len(families) == 0 { return nil }
	out := make([]string, len(families), cache.arena)
	for fam, i in families {
		if len(fam) > 0 { out[i] = strings.clone(fam, cache.arena) }
	}
	return out
}

families_free :: proc(cache: ^Cache, families: []string) {
	for fam in families {
		if fam != "" { delete(fam, cache.arena) }
	}
	if families != nil { delete(families, cache.arena) }
}

// declare_font_from_face registers a 1-based Font_Id role backed by
// explicit concrete faces (deterministic; zero OS font queries). `families`
// is the declared family chain retained for dynamic weight/slant resolution;
// explicit single-face roles may leave it nil.
declare_font_from_face :: proc(
	cache: ^Cache,
	primary: Face_Id,
	fallbacks: []Face_Id = nil,
	family_hint := "",
	weight: u16 = 400,
	slant := Font_Slant.Upright,
	families: []string = nil,
) -> Font_Id {
	assert(primary != FACE_NONE && int(primary) <= len(cache.faces), "bad primary Face_Id")
	role: Font_Role
	role.primary = primary
	role.chain.allocator = cache.arena
	for fb in fallbacks {
		if fb == FACE_NONE || fb == primary || int(fb) > len(cache.faces) { continue }
		dup := false
		for existing in role.chain {
			if existing == fb { dup = true; break }
		}
		if !dup { append(&role.chain, fb) }
	}
	if len(family_hint) > 0 {
		role.family_hint = strings.clone(family_hint, cache.arena)
	}
	role.families = families_clone(cache, families)
	role.weight = weight == 0 ? 400 : weight
	role.slant = slant
	// Idempotency: reuse an identical existing role instead of duplicating.
	for i in 0..<len(cache.specs) {
		ex := &cache.specs[i]
		if ex.primary == role.primary && ex.weight == role.weight && ex.slant == role.slant &&
		   ex.family_hint == role.family_hint && len(ex.chain) == len(role.chain) &&
		   families_equal(ex.families, role.families) {
			same := true
			for j in 0..<len(role.chain) {
				if ex.chain[j] != role.chain[j] { same = false; break }
			}
			if same {
				delete(role.chain)
				if role.family_hint != "" { delete(role.family_hint, cache.arena) }
				families_free(cache, role.families)
				return Font_Id(i + 1)
			}
		}
	}
	append(&cache.specs, role)
	return Font_Id(len(cache.specs))
}

// declare_font_from_bytes loads an in-memory face and declares a single-face
// role for it (convenience for embedded/test faces).
declare_font_from_bytes :: proc(cache: ^Cache, data: []byte, face_index: i32 = 0) -> (Font_Id, Error) {
	fid, err := load_face_copy(cache, data, face_index)
	if err != .None { return FONT_NONE, err }
	return declare_font_from_face(cache, fid), .None
}

// declare_font resolves a Font_Spec's family chain through the OS
// resolver into a 1-based Font_Id role. Falls back to `fallback_face`
// when no family in `spec.families` resolves.
declare_font :: proc(cache: ^Cache, spec: Font_Spec, fallback_face: Face_Id = FACE_NONE) -> (Font_Id, Error) {
	w := spec.weight == 0 ? u16(400) : spec.weight
	primary := FACE_NONE
	chain := make([dynamic]Face_Id, 0, len(spec.families), cache.arena)
	defer delete(chain)
	if cache.impl.discover_family != nil {
		for fam in spec.families {
			if len(fam) == 0 { continue }
			if fid, ok := cache.impl.discover_family(cache, fam, w, spec.slant); ok && fid != FACE_NONE {
				if primary == FACE_NONE {
					primary = fid
				} else if fid != primary {
					dup := false
					for existing in chain {
						if existing == fid { dup = true; break }
					}
					if !dup { append(&chain, fid) }
				}
			}
		}
	}
	if primary == FACE_NONE {
		if fallback_face == FACE_NONE { return FONT_NONE, .No_Face }
		primary = fallback_face
	}
	hint := ""
	for fam in spec.families {
		if len(fam) > 0 { hint = fam; break }
	}
	return declare_font_from_face(cache, primary, chain[:], hint, w, spec.slant, spec.families), .None
}

// resolve_font derives a font role for weight/slant overrides on a declared
// family role. `nil` inherits the role's declared value; weight 0 normalizes
// to 400. Derived roles are interned by (role, effective weight, effective
// slant); an unresolvable family or an explicit-face role falls back to the
// original role rather than creating metadata around the old face.
RESOLVE_CACHE_MAX :: 256

resolve_font :: proc(
	cache: ^Cache,
	role: Font_Id,
	weight: Maybe(u16) = nil,
	slant: Maybe(Font_Slant) = nil,
) -> Font_Id {
	if role == FONT_NONE { return FONT_NONE }
	assert(int(role) <= len(cache.specs), "bad Font_Id")
	w_override, has_w := weight.?
	s_override, has_s := slant.?
	if !has_w && !has_s { return role }
	base_weight := cache.specs[int(role)-1].weight
	base_slant := cache.specs[int(role)-1].slant
	eff_weight := base_weight
	if has_w { eff_weight = w_override == 0 ? 400 : w_override }
	eff_slant := has_s ? s_override : base_slant
	if eff_weight == base_weight && eff_slant == base_slant { return role }
	key := u64(role) | u64(eff_weight) << 32 | u64(u8(eff_slant)) << 48
	if cached, ok := cache.resolve_cache[key]; ok { return cached }
	derived := role
	families := cache.specs[int(role)-1].families
	hint := cache.specs[int(role)-1].family_hint
	if len(families) > 0 && cache.impl.discover_family != nil {
		primary := FACE_NONE
		chain := make([dynamic]Face_Id, 0, len(families), cache.arena)
		defer delete(chain)
		for fam in families {
			if len(fam) == 0 { continue }
			if fid, ok := cache.impl.discover_family(cache, fam, eff_weight, eff_slant); ok && fid != FACE_NONE {
				if primary == FACE_NONE {
					primary = fid
				} else if fid != primary {
					dup := false
					for existing in chain {
						if existing == fid { dup = true; break }
					}
					if !dup { append(&chain, fid) }
				}
			}
		}
		if primary != FACE_NONE {
			derived = declare_font_from_face(cache, primary, chain[:], hint, eff_weight, eff_slant, families)
		}
	}
	if len(cache.resolve_cache) < RESOLVE_CACHE_MAX {
		cache.resolve_cache[key] = derived
	}
	return derived
}

role_primary_face :: proc(cache: ^Cache, font: Font_Id) -> Face_Id {
	assert(font != FONT_NONE && int(font) <= len(cache.specs), "bad Font_Id")
	return cache.specs[int(font) - 1].primary
}

// --- approximate single-character advances (editor wrap/width fast path) ---

approx_table_for :: proc(cache: ^Cache, font: Font_Id, size_px: f32) -> ^Approx_Table {
	bits := bits_of(size_px)
	for &tbl in cache.approx_tables {
		if tbl.font == font && tbl.size_bits == bits { return &tbl }
	}
	if len(cache.approx_tables) >= APPROX_MAX_TABLES { return nil }
	tbl := Approx_Table{font = font, size_bits = bits}
	tbl.other.allocator = cache.arena
	append(&cache.approx_tables, tbl)
	return &cache.approx_tables[len(cache.approx_tables) - 1]
}

approx_measure_char :: proc(cache: ^Cache, font: Font_Id, size_px: f32, cp: rune) -> (f32, bool) {
	if cp < 0 || unicode.is_control(cp) { return 0, false }
	enc, n := utf8.encode_rune(cp)
	s := string(enc[:n])
	run := shape_run_params(cache, s, font, size_px, shape_params())
	if len(run.glyphs) == 0 { return 0, false }
	base_face := role_primary_face(cache, font)
	total: f32 = 0
	for g in run.glyphs {
		if g.glyph_index == 0 || g.face != base_face { return 0, false }
		total += g.advance
	}
	return total, true
}

approx_char_advance :: proc(
	cache: ^Cache,
	table: ^Approx_Table,
	font: Font_Id,
	size_px: f32,
	cp: rune,
) -> (f32, bool) {
	idx := int(cp)
	inline := cp >= 0 && idx < 128
	if inline {
		if table != nil && table.ascii[idx].known {
			slot := table.ascii[idx]
			return slot.advance, slot.ok
		}
	} else if table != nil {
		if slot, found := table.other[cp]; found {
			return slot.advance, slot.ok
		}
	}
	adv, ok := approx_measure_char(cache, font, size_px, cp)
	if table != nil {
		if inline {
			table.ascii[idx] = Approx_Slot{known = true, ok = ok, advance = adv}
		} else {
			_, exists := table.other[cp]
			if exists || len(table.other) < APPROX_MAX_OTHER {
				table.other[cp] = Approx_Slot{known = true, ok = ok, advance = adv}
			}
		}
	}
	return adv, ok
}

approx_tab_advance :: proc(
	cache: ^Cache,
	table: ^Approx_Table,
	font: Font_Id,
	size_px: f32,
	x: f32,
) -> f32 {
	space: f32 = 0
	if sp, ok := approx_char_advance(cache, table, font, size_px, ' '); ok { space = sp }
	if !(space > 0) { space = size_px * 0.5 }
	stop := space * f32(tab_columns(cache))
	if !(stop > 0) { stop = size_px * 0.5 }
	tab_to := (math.floor(x / stop + 1e-3) + 1) * stop
	return tab_to - x
}

// approx_width sums single-character advances, memoized per (font,
// quantized size). It ignores kerning/ligatures (exact for monospace, close
// for proportional faces); tabs advance to cache tab stops. Returns false
// when any non-tab character is a control, uncovered, tofu, or needs a
// fallback face. Callers use this only for letter_spacing 0 and default
// hinting; otherwise shape for real.
approx_width :: proc(
	cache: ^Cache,
	text_str: string,
	font: Font_Id,
	size_px: f32,
) -> (width: f32, ok: bool) {
	if cache == nil || font == FONT_NONE { return 0, false }
	assert(int(font) <= len(cache.specs), "bad Font_Id")
	if !(size_px > 0) { return 0, false }
	sz := quantize_size_px(size_px)
	table := approx_table_for(cache, font, sz)
	total: f32 = 0
	i := 0
	for i < len(text_str) {
		cp, n := utf8.decode_rune_in_string(text_str[i:])
		if n <= 0 { n = 1; cp = 0xFFFD }
		if cp == '\t' {
			total += approx_tab_advance(cache, table, font, sz, total)
		} else {
			adv, adv_ok := approx_char_advance(cache, table, font, sz, cp)
			if !adv_ok { return 0, false }
			total += adv
		}
		i += n
	}
	return total, true
}

// approx_glyphs builds a synthetic run for wrapping without shaping: one
// glyph per rune with face/cluster/advance/size populated (glyph_index and
// offsets are zero). A zero-advance character shares the previous cluster
// and is marked combining when it follows a base. `out` is always cleared
// first and cleared again on refusal; on false it makes no claim.
approx_glyphs :: proc(
	cache: ^Cache,
	text_str: string,
	font: Font_Id,
	size_px: f32,
	out: ^[dynamic]Glyph,
) -> (width: f32, ok: bool) {
	if out == nil { return 0, false }
	clear(out)
	if cache == nil || font == FONT_NONE { return 0, false }
	assert(int(font) <= len(cache.specs), "bad Font_Id")
	if !(size_px > 0) { return 0, false }
	sz := quantize_size_px(size_px)
	table := approx_table_for(cache, font, sz)
	face := role_primary_face(cache, font)
	total: f32 = 0
	prev_cluster: u32 = 0
	has_prev := false
	i := 0
	for i < len(text_str) {
		cp, n := utf8.decode_rune_in_string(text_str[i:])
		if n <= 0 { n = 1; cp = 0xFFFD }
		adv: f32 = 0
		if cp == '\t' {
			adv = approx_tab_advance(cache, table, font, sz, total)
		} else {
			a, adv_ok := approx_char_advance(cache, table, font, sz, cp)
			if !adv_ok {
				clear(out)
				return 0, false
			}
			adv = a
		}
		cluster := u32(i)
		combining := adv == 0 && has_prev
		if combining { cluster = prev_cluster }
		append(out, Glyph{
			face = face,
			glyph_index = 0,
			advance = adv,
			x_offset = 0,
			y_offset = 0,
			cluster = cluster,
			size_px = sz,
			is_combining = combining,
		})
		prev_cluster = cluster
		has_prev = true
		total += adv
		i += n
	}
	return total, true
}

// quantize_size_px snaps positive font sizes to 1/4 px steps so
// floating-point animations never thrash the glyph atlas or shaping cache.
quantize_size_px :: proc(size_px: f32) -> f32 {
	if !(size_px > 0) { return size_px }
	q := math.round(size_px * 4.0) * 0.25
	if q < 0.25 { q = 0.25 }
	return q
}

face_metrics_for_face :: proc(cache: ^Cache, face: Face_Id, size_px: f32) -> Face_Metrics {
	size_px := quantize_size_px(size_px)
	// per-(face,size) memo: measure() calls this per label; HB extents
	// queries are far too costly to repeat (perf gate: +60% solve time)
	for m in cache.metrics_memo {
		if m.face == face && m.size_px == size_px { return m.metrics }
	}
	m := cache.impl.face_metrics(cache, face, size_px)
	if len(cache.metrics_memo) < 256 {
		append(&cache.metrics_memo, Metrics_Memo{face = face, size_px = size_px, metrics = m})
	}
	return m
}

face_metrics :: proc(cache: ^Cache, font: Font_Id, size_px: f32) -> Face_Metrics {
	return face_metrics_for_face(cache, role_primary_face(cache, font), size_px)
}

Metrics_Memo :: struct { face: Face_Id, size_px: f32, metrics: Face_Metrics }

// Adj_Face is the per-concrete-face FT face used at shape time to read
// hinted advances (TARGET_LIGHT, matching system hintstyle=slight).
Adj_Face :: struct { face: Face_Id, ft_face: FT_Face }

// --- shaping table helpers ---

shaped_spans_equal :: proc(a, b: []Span) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) {
		if a[i] != b[i] { return false }
	}
	return true
}

shaped_entry_matches :: proc(e: ^Shaped_Entry, text_str: string, font: Font_Id, size_bits, spacing_bits: u32, origin_q: i32, tab_cols: u8, hinted, show_tabs: bool, spans: []Span) -> bool {
	if !e.alive { return false }
	if e.font != font || e.size_bits != size_bits || e.spacing_bits != spacing_bits { return false }
	if e.origin_q != origin_q || e.tab_cols != tab_cols { return false }
	if e.hinted != hinted || e.show_tabs != show_tabs { return false }
	if !shaped_spans_equal(e.spans, spans) { return false }
	return e.text == text_str
}

shaped_table_find_slot :: proc(cache: ^Cache, hash: u64, text_str: string, font: Font_Id, size_bits, spacing_bits: u32, origin_q: i32, tab_cols: u8, hinted, show_tabs: bool, spans: []Span) -> int {
	tbl := cache.shaped_table
	if len(tbl) == 0 { return -1 }
	mask := u64(len(tbl) - 1)
	slot := hash & mask
	for probe in 0..<len(tbl) {
		s := int((slot + u64(probe)) & mask)
		v := tbl[s]
		if v == 0 { return -1 }
		ei := int(v - 1)
		if ei < len(cache.shaped) && shaped_entry_matches(&cache.shaped[ei], text_str, font, size_bits, spacing_bits, origin_q, tab_cols, hinted, show_tabs, spans) {
			return s
		}
	}
	return -1
}

shaped_table_grow :: proc(cache: ^Cache) {
	old := cache.shaped_table
	new_cap := len(old) * 2
	if new_cap == 0 { new_cap = 64 }
	bigger := make([]i32, new_cap)
	cache.shaped_table = bigger
	mask := u64(new_cap - 1)
	for i in 0..<len(cache.shaped) {
		e := &cache.shaped[i]
		if !e.alive { continue }
		slot := e.hash & mask
		for probe in 0..<new_cap {
			s := int((slot + u64(probe)) & mask)
			if bigger[s] == 0 { bigger[s] = i32(i) + 1; break }
		}
	}
	if old != nil { delete(old) }
}

shaped_table_place :: proc(cache: ^Cache, entry_idx: int) {
	if len(cache.shaped_table) == 0 {
		cache.shaped_table = make([]i32, 64)
	}
	alive := len(cache.shaped) - len(cache.shaped_free)
	if (alive + 1) * 10 >= len(cache.shaped_table) * 7 {
		shaped_table_grow(cache)
	}
	e := &cache.shaped[entry_idx]
	mask := u64(len(cache.shaped_table) - 1)
	slot := e.hash & mask
	for probe in 0..<len(cache.shaped_table) {
		s := int((slot + u64(probe)) & mask)
		if cache.shaped_table[s] == 0 {
			cache.shaped_table[s] = i32(entry_idx) + 1
			return
		}
	}
}

shaped_table_erase :: proc(cache: ^Cache, entry_idx: int) {
	tbl := &cache.shaped_table
	if len(tbl^) == 0 { return }
	mask := u64(len(tbl^) - 1)
	h := cache.shaped[entry_idx].hash
	slot := h & mask
	s := -1
	for probe in 0..<len(tbl^) {
		cand := int((slot + u64(probe)) & mask)
		v := tbl^[cand]
		if v == 0 { break }
		if int(v - 1) == entry_idx { s = cand; break }
	}
	if s < 0 { return }
	tbl^[s] = 0
	j := (u64(s) + 1) & mask
	for tbl^[j] != 0 {
		v := tbl^[j]
		ei := int(v - 1)
		natural := cache.shaped[ei].hash & mask
		if ((u64(s) - natural) & mask) < ((j - natural) & mask) {
			tbl^[s] = v
			tbl^[j] = 0
			s = int(j)
		}
		j = (j + 1) & mask
	}
}

// tab_columns returns the current tab stop width in space columns.
tab_columns :: proc(cache: ^Cache) -> u8 {
	if cache.tab_columns == 0 { return DEFAULT_TAB_COLUMNS }
	return cache.tab_columns
}

// set_tab_columns sets the tab stop width; a width of 0 clamps to 1.
// Entries shaped with tabs carry the column count in their key, so a
// change re-shapes them while tab-free entries keep hitting.
set_tab_columns :: proc(cache: ^Cache, columns: u8) {
	c := columns
	if c < 1 { c = 1 }
	cache.tab_columns = c
}

text_has_tab :: proc(text_str: string) -> bool {
	return strings.index_byte(text_str, '\t') >= 0
}

spans_hash :: proc(spans: []Span) -> u64 {
	h: u64 = 1469598103934665603
	for sp in spans {
		h ~= u64(sp.start); h *= 1099511628211
		h ~= u64(sp.end); h *= 1099511628211
		h ~= u64(sp.font) * 0x9E3779B97F4A7C15
		h ~= u64(bits_of(sp.size_px)) * 0xBF58476D1CE4E5B9
	}
	return h
}

shape_key_with :: proc(text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32, origin_q: i32, tab_cols: u8, hinted, show_tabs: bool, span_hash: u64) -> u64 {
	h: u64 = 1469598103934665603
	for i in 0..<len(text_str) { h ~= u64(text_str[i]); h *= 1099511628211 }
	h ~= u64(font) * 0x9E3779B97F4A7C15
	h ~= u64(bits_of(size_px)) * 0xBF58476D1CE4E5B9
	h ~= u64(bits_of(letter_spacing)) * 0x94D049BB133111EB
	h ~= u64(u32(origin_q)) * 0x9E3779B97F4A7C15
	h ~= u64(tab_cols) * 0xBF58476D1CE4E5B9
	if hinted { h ~= 0x2545F4914F6CDD1D }
	if show_tabs { h ~= 0xC2B2AE3D27D4EB4F }
	h ~= span_hash
	h ~= h >> 29
	return h
}

// shape_text_maybe_tabs shapes a piece; tabs shape as spaces so clusters
// stay byte-aligned, then advance to the next tab stop from origin_x.
// show_tabs swaps each tab glyph for the face's U+2192 arrow when present,
// keeping the tab's advance and cluster.
shape_text_maybe_tabs :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params) -> (Shaped_Run, bool) {
	if !text_has_tab(text_str) {
		return cache.impl.shape(cache, text_str, font, size_px, params.letter_spacing, params.hinted)
	}
	buf: [256]u8
	spaced: []u8
	owns_spaced := false
	if len(text_str) <= len(buf) {
		spaced = buf[:len(text_str)]
	} else {
		spaced = make([]u8, len(text_str))
		owns_spaced = true
	}
	defer if owns_spaced { delete(spaced) }
	for i in 0..<len(text_str) {
		b := text_str[i]
		spaced[i] = b == '\t' ? ' ' : b
	}
	run, had_tofu := cache.impl.shape(cache, string(spaced), font, size_px, params.letter_spacing, params.hinted)
	cols := int(shape_effective_tab_columns(cache, params))
	x := params.origin_x
	total: f32 = 0
	for i in 0..<len(run.glyphs) {
		g := &run.glyphs[i]
		if int(g.cluster) < len(text_str) && text_str[g.cluster] == '\t' {
			cell := g.advance
			if !(cell > 0) { cell = size_px * 0.5 }
			stop := cell * f32(cols)
			if !(stop > 0) { stop = size_px * 0.5 }
			tab_to := (math.floor(x / stop + 1e-3) + 1) * stop
			g.advance = tab_to - x
			g.x_offset = 0
			g.y_offset = 0
			if params.show_tabs && cache.impl.face_glyph_index != nil {
				if arrow := cache.impl.face_glyph_index(cache, g.face, 0x2192); arrow != 0 {
					g.glyph_index = arrow
				}
			}
		}
		x += g.advance
		total += g.advance
	}
	run.width = total
	return run, had_tofu
}

shape_effective_tab_columns :: proc(cache: ^Cache, params: Shape_Params) -> u8 {
	if params.tab_columns > 0 { return params.tab_columns }
	return tab_columns(cache)
}

shape_store_entry :: proc(cache: ^Cache, h: u64, text_str: string, font: Font_Id, size_bits, spacing_bits: u32, origin_q: i32, tab_cols: u8, hinted, show_tabs: bool, spans: []Span, run: Shaped_Run, had_tofu: bool) -> i32 {
	text_copy := ""
	if len(text_str) > 0 {
		b := make([]u8, len(text_str), cache.arena)
		copy(b, transmute([]u8)text_str)
		text_copy = string(b)
	}
	spans_copy: []Span
	if len(spans) > 0 {
		spans_copy = make([]Span, len(spans), cache.arena)
		copy(spans_copy, spans)
	}
	idx: int
	if len(cache.shaped_free) > 0 {
		idx = int(pop(&cache.shaped_free))
	} else {
		idx = len(cache.shaped)
		append(&cache.shaped, Shaped_Entry{})
	}
	entry_bytes := len(text_str) + len(spans) * size_of(Span) + len(run.glyphs) * size_of(Glyph)
	cache.shaped[idx] = Shaped_Entry{
		alive = true, hash = h, font = font, size_bits = size_bits, spacing_bits = spacing_bits,
		origin_q = origin_q, tab_cols = tab_cols, hinted = hinted, show_tabs = show_tabs,
		had_tofu = had_tofu, epoch = cache.face_epoch,
		text = text_copy, spans = spans_copy, run = run,
		bytes = entry_bytes,
		touched = cache.frame_no,
	}
	cache.shaped_bytes += entry_bytes
	shaped_table_place(cache, idx)
	if cache.shaped_cap_bytes > 0 && cache.shaped_bytes > cache.shaped_cap_bytes { evict_shaped(cache) }
	return i32(idx)
}

shape_replace_run :: proc(cache: ^Cache, ei: int, run: Shaped_Run, had_tofu: bool) {
	e := &cache.shaped[ei]
	cache.shaped_bytes -= e.bytes
	if e.run.glyphs != nil { delete(e.run.glyphs, cache.arena) }
	e.run = run
	e.had_tofu = had_tofu
	e.epoch = cache.face_epoch
	e.bytes = len(e.text) + len(e.spans) * size_of(Span) + len(run.glyphs) * size_of(Glyph)
	cache.shaped_bytes += e.bytes
	e.touched = cache.frame_no
}

// shape_from_slot_params returns the cache slot of a cached Shaped_Run for
// a piece with per-call shaping parameters. Tab-free runs ignore origin
// and tab settings in the key; hinted always participates.
shape_from_slot_params :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params) -> i32 {
	size_px := quantize_size_px(size_px)
	size_bits := bits_of(size_px)
	spacing_bits := bits_of(params.letter_spacing)
	origin_q: i32 = 0
	tab_cols: u8 = 0
	show_tabs := false
	if text_has_tab(text_str) {
		tab_cols = shape_effective_tab_columns(cache, params)
		origin_q = i32(math.round(params.origin_x * 64))
		show_tabs = params.show_tabs
	}
	h := shape_key_with(text_str, font, size_px, params.letter_spacing, origin_q, tab_cols, params.hinted, show_tabs, 0)
	slot := shaped_table_find_slot(cache, h, text_str, font, size_bits, spacing_bits, origin_q, tab_cols, params.hinted, show_tabs, nil)
	if slot >= 0 {
		ei := int(cache.shaped_table[slot] - 1)
		e := &cache.shaped[ei]
		if e.had_tofu && e.epoch != cache.face_epoch {
			run, had_tofu := shape_text_maybe_tabs(cache, text_str, font, size_px, params)
			shape_replace_run(cache, ei, run, had_tofu)
			return i32(ei)
		}
		e.touched = cache.frame_no
		return i32(ei)
	}
	run, had_tofu := shape_text_maybe_tabs(cache, text_str, font, size_px, params)
	return shape_store_entry(cache, h, text_str, font, size_bits, spacing_bits, origin_q, tab_cols, params.hinted, show_tabs, nil, run, had_tofu)
}

// shape_from_slot returns the cache slot of a cached Shaped_Run for a
// piece starting `origin_x` along its row (tabs go to the row's stops).
shape_from_slot :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32, origin_x: f32) -> i32 {
	return shape_from_slot_params(cache, text_str, font, size_px, shape_params(letter_spacing, true, origin_x))
}

// shape_from_params shapes a piece with explicit shaping parameters.
shape_from_params :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params) -> Shaped_Run {
	slot := shape_from_slot_params(cache, text_str, font, size_px, params)
	run, _ := shaped_run_at(cache, slot)
	return run
}

// shape_from shapes `text_str` as a piece starting `origin_x` along its
// row: its tabs advance to the row's stops rather than the piece's.
shape_from :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32, origin_x: f32) -> Shaped_Run {
	return shape_from_params(cache, text_str, font, size_px, shape_params(letter_spacing, true, origin_x))
}

// shape_run_slot_params returns the cache slot of a cached Shaped_Run for
// text at origin zero; subsequent calls at the same parameters hit it.
shape_run_slot_params :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params) -> i32 {
	p := params
	p.origin_x = 0
	return shape_from_slot_params(cache, text_str, font, size_px, p)
}

// shape_run_slot returns the cache slot of a cached Shaped_Run (stable
// while alive). The slot can be reused across passes with shaped_run_at.
shape_run_slot :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32) -> i32 {
	return shape_from_slot_params(cache, text_str, font, size_px, shape_params(letter_spacing))
}

// shaped_run_at resolves a slot returned by shape_run_slot.
shaped_run_at :: proc(cache: ^Cache, slot: i32) -> (Shaped_Run, bool) {
	if slot < 0 || int(slot) >= len(cache.shaped) { return {}, false }
	e := &cache.shaped[slot]
	if !e.alive { return {}, false }
	e.touched = cache.frame_no
	return e.run, true
}

// shape_run_params returns a cached Shaped_Run for explicit shaping params.
shape_run_params :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params) -> Shaped_Run {
	slot := shape_run_slot_params(cache, text_str, font, size_px, params)
	run, _ := shaped_run_at(cache, slot)
	return run
}

// shape_run returns a cached Shaped_Run. Cache key excludes color
// (spans carry no color in this API — geometry-only by construction).
shape_run :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32) -> Shaped_Run {
	slot := shape_run_slot(cache, text_str, font, size_px, letter_spacing)
	run, _ := shaped_run_at(cache, slot)
	return run
}

shape_span_segment :: proc(cache: ^Cache, text_str: string, start, end: u32, font: Font_Id, size_px: f32, params: Shape_Params, pen_x: f32, glyphs: ^[dynamic]Glyph) -> (f32, bool) {
	if end <= start || int(start) >= len(text_str) { return 0, false }
	e := min(int(end), len(text_str))
	piece := text_str[int(start):e]
	p := params
	p.origin_x = pen_x
	seg_slot := shape_from_slot_params(cache, piece, font, size_px, p)
	seg, _ := shaped_run_at(cache, seg_slot)
	seg_tofu := seg_slot >= 0 && int(seg_slot) < len(cache.shaped) && cache.shaped[seg_slot].had_tofu
	for g in seg.glyphs {
		gg := g
		gg.cluster += start
		append(glyphs, gg)
	}
	return seg.width, seg_tofu
}

// shape_spans_slot_params caches attributed text with explicit shaping
// parameters: geometry spans shape their own segments (starting where the
// previous segment ended, so tabs keep the row's stops) and the
// concatenated run keeps absolute clusters and per-glyph size. Color is
// absent from Span, so recoloring hits.
shape_spans_slot_params :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, params: Shape_Params, spans: []Span) -> i32 {
	size_px := quantize_size_px(size_px)
	if len(spans) == 0 {
		return shape_from_slot_params(cache, text_str, font, size_px, params)
	}
	size_bits := bits_of(size_px)
	spacing_bits := bits_of(params.letter_spacing)
	origin_q: i32 = 0
	tab_cols: u8 = 0
	show_tabs := false
	if text_has_tab(text_str) {
		tab_cols = shape_effective_tab_columns(cache, params)
		origin_q = i32(math.round(params.origin_x * 64))
		show_tabs = params.show_tabs
	}
	h := shape_key_with(text_str, font, size_px, params.letter_spacing, origin_q, tab_cols, params.hinted, show_tabs, spans_hash(spans))
	slot := shaped_table_find_slot(cache, h, text_str, font, size_bits, spacing_bits, origin_q, tab_cols, params.hinted, show_tabs, spans)
	existing_ei := -1
	if slot >= 0 {
		ei := int(cache.shaped_table[slot] - 1)
		e := &cache.shaped[ei]
		if !e.had_tofu || e.epoch == cache.face_epoch {
			e.touched = cache.frame_no
			return i32(ei)
		}
		existing_ei = ei
	}
	glyphs: [dynamic]Glyph
	defer delete(glyphs)
	pen: f32 = params.origin_x
	had_tofu := false
	cur: u32 = 0
	text_len := u32(len(text_str))
	for sp in spans {
		if sp.start >= sp.end { continue }
		s := max(sp.start, cur)
		e := min(sp.end, text_len)
		if e <= s { continue }
		if s > cur {
			dw, dt := shape_span_segment(cache, text_str, cur, s, font, size_px, params, pen, &glyphs)
			pen += dw
			if dt { had_tofu = true }
		}
		dw, dt := shape_span_segment(cache, text_str, s, e, sp.font, sp.size_px, params, pen, &glyphs)
		pen += dw
		if dt { had_tofu = true }
		cur = e
	}
	if cur < text_len {
		dw, dt := shape_span_segment(cache, text_str, cur, text_len, font, size_px, params, pen, &glyphs)
		pen += dw
		if dt { had_tofu = true }
	}
	run_glyphs := make([]Glyph, len(glyphs), cache.arena)
	copy(run_glyphs, glyphs[:])
	run := Shaped_Run{glyphs = run_glyphs, width = pen - params.origin_x}
	if existing_ei >= 0 {
		shape_replace_run(cache, existing_ei, run, had_tofu)
		return i32(existing_ei)
	}
	return shape_store_entry(cache, h, text_str, font, size_bits, spacing_bits, origin_q, tab_cols, params.hinted, show_tabs, spans, run, had_tofu)
}

// shape_spans_slot caches attributed text with default shaping parameters.
shape_spans_slot :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32, spans: []Span) -> i32 {
	return shape_spans_slot_params(cache, text_str, font, size_px, shape_params(letter_spacing), spans)
}

shape_spans :: proc(cache: ^Cache, text_str: string, font: Font_Id, size_px: f32, letter_spacing: f32, spans: []Span) -> Shaped_Run {
	slot := shape_spans_slot(cache, text_str, font, size_px, letter_spacing, spans)
	run, _ := shaped_run_at(cache, slot)
	return run
}

@(private = "file")
free_shaped_entry :: proc(cache: ^Cache, idx: int) {
	e := &cache.shaped[idx]
	if e.run.glyphs != nil { delete(e.run.glyphs, cache.arena) }
	if e.text != "" { delete(e.text, cache.arena) }
	if e.spans != nil { delete(e.spans, cache.arena) }
	cache.shaped_bytes -= e.bytes
	shaped_table_erase(cache, idx)
	e.alive = false
	e.run = {}
	e.text = ""
	e.spans = nil
	e.bytes = 0
	e.touched = 0
	append(&cache.shaped_free, i32(idx))
}

evict_shaped :: proc(cache: ^Cache) {
	// LRU + frame grace: entries untouched for >= 2 frames may be freed;
	// slots are marked dead (not shifted) so live handles stay valid.
	if cache.shaped_bytes <= cache.shaped_cap_bytes { return }
	Cold_Item :: struct { idx: int, touched: u64 }
	cold_list := make([dynamic]Cold_Item, 0, len(cache.shaped))
	defer delete(cold_list)
	for i in 0..<len(cache.shaped) {
		e := &cache.shaped[i]
		if !e.alive || cache.frame_no - e.touched < 2 { continue }
		append(&cold_list, Cold_Item{idx = i, touched = e.touched})
	}
	if len(cold_list) == 0 { return }
	slice.sort_by(cold_list[:], proc(a, b: Cold_Item) -> bool {
		if a.touched != b.touched { return a.touched < b.touched }
		return a.idx < b.idx
	})
	for item in cold_list {
		if cache.shaped_bytes <= cache.shaped_cap_bytes { break }
		if cache.shaped[item.idx].alive { free_shaped_entry(cache, item.idx) }
	}
}

// trim_caches releases reconstructible text-cache memory under OS memory
// pressure: resets both glyph atlas planes (next frame re-rasterizes) and
// drops shaping entries untouched for at least two frames. Loaded faces,
// declared Font_Id roles, metrics, and the resolver stay intact.
trim_caches :: proc(cache: ^Cache) {
	if cache == nil { return }
	atlas_reset_plane(cache, false)
	atlas_reset_plane(cache, true)
	for i in 0..<len(cache.shaped) {
		e := &cache.shaped[i]
		if e.alive && cache.frame_no >= e.touched && cache.frame_no - e.touched >= 2 {
			free_shaped_entry(cache, i)
		}
	}
}

// --- glyph table helpers ---

glyph_entry_matches :: proc(e: ^Glyph_Entry, face: Face_Id, size_bits: u32, glyph_id: u32, hinted: bool) -> bool {
	return e.face == face && e.size_bits == size_bits && e.glyph_id == glyph_id && e.hinted == hinted
}

glyph_table_find_slot :: proc(cache: ^Cache, hash: u64, face: Face_Id, size_bits: u32, glyph_id: u32, hinted: bool) -> int {
	tbl := cache.glyph_table
	if len(tbl) == 0 { return -1 }
	mask := u64(len(tbl) - 1)
	slot := hash & mask
	for probe in 0..<len(tbl) {
		s := int((slot + u64(probe)) & mask)
		v := tbl[s]
		if v == 0 { return -1 }
		ei := int(v - 1)
		if ei < len(cache.glyphs) && glyph_entry_matches(&cache.glyphs[ei], face, size_bits, glyph_id, hinted) {
			return s
		}
	}
	return -1
}

glyph_table_grow :: proc(cache: ^Cache) {
	old := cache.glyph_table
	new_cap := len(old) * 2
	if new_cap == 0 { new_cap = 64 }
	bigger := make([]i32, new_cap)
	cache.glyph_table = bigger
	mask := u64(new_cap - 1)
	for i in 0..<len(cache.glyphs) {
		slot := cache.glyphs[i].hash & mask
		for probe in 0..<new_cap {
			s := int((slot + u64(probe)) & mask)
			if bigger[s] == 0 { bigger[s] = i32(i) + 1; break }
		}
	}
	if old != nil { delete(old) }
}

glyph_table_insert :: proc(cache: ^Cache, entry_idx: int) {
	if len(cache.glyph_table) == 0 { cache.glyph_table = make([]i32, 64) }
	if (len(cache.glyphs) + 1) * 10 >= len(cache.glyph_table) * 7 {
		glyph_table_grow(cache)
	}
	e := &cache.glyphs[entry_idx]
	mask := u64(len(cache.glyph_table) - 1)
	slot := e.hash & mask
	for probe in 0..<len(cache.glyph_table) {
		s := int((slot + u64(probe)) & mask)
		if cache.glyph_table[s] == 0 {
			cache.glyph_table[s] = i32(entry_idx) + 1
			return
		}
	}
}

free_bitmap :: proc(cache: ^Cache, bm: ^Glyph_Bitmap) {
	if bm.alpha != nil { delete(bm.alpha, cache.arena); bm.alpha = nil }
	if bm.color != nil { delete(bm.color, cache.arena); bm.color = nil }
}

rasterize_glyph :: proc(cache: ^Cache, face: Face_Id, glyph_index: u32, size_px: f32, hinted: bool) -> (Glyph_Entry, Error) {
	size_px := quantize_size_px(size_px)
	h := glyph_cache_key(face, size_px, glyph_index, hinted)
	size_bits := bits_of(size_px)
	slot := glyph_table_find_slot(cache, h, face, size_bits, glyph_index, hinted)
	if slot >= 0 {
		ei := int(cache.glyph_table[slot] - 1)
		cache.glyphs[ei].touched = cache.frame_no
		return cache.glyphs[ei], .None
	}
	bm, err := cache.impl.rasterize(cache, face, glyph_index, size_px, hinted)
	if err != .None {
		free_bitmap(cache, &bm)
		return {}, err
	}
	if bm.width <= 0 || bm.height <= 0 {
		// zero-width glyph (space etc): cache an empty entry
		is_color := bm.color != nil
		free_bitmap(cache, &bm)
		e := Glyph_Entry{
			hash = h, face = face, size_bits = size_bits, glyph_id = glyph_index,
			hinted = hinted, rect = {}, left = 0, top = 0, color = is_color, touched = cache.frame_no,
		}
		idx := len(cache.glyphs)
		append(&cache.glyphs, e)
		glyph_table_insert(cache, idx)
		return e, .None
	}
	if bm.color != nil && !ensure_color_plane(cache) {
		free_bitmap(cache, &bm)
		return {}, .Out_Of_Memory
	}
	rect, aerr := atlas_alloc(cache, bm.width, bm.height, bm.color != nil)
	if aerr != .None {
		free_bitmap(cache, &bm)
		return {}, aerr
	}
	copy_atlas(cache, rect, bm)
	is_color := bm.color != nil
	free_bitmap(cache, &bm)
	e := Glyph_Entry{
		hash = h, face = face, size_bits = size_bits, glyph_id = glyph_index,
		hinted = hinted, rect = rect, left = bm.left, top = bm.top, color = is_color, touched = cache.frame_no,
	}
	idx := len(cache.glyphs)
	append(&cache.glyphs, e)
	glyph_table_insert(cache, idx)
	return e, .None
}

ATLAS_MAX_DIM :: i32(4096)

init_atlas :: proc(cache: ^Cache) -> bool {
	if cache.atlas_alpha != nil { return true }
	cache.atlas_w = 1024
	cache.atlas_h = 1024
	cache.atlas_cursor_x = 0
	cache.atlas_cursor_y = 0
	cache.atlas_row_h = 0
	cache.color_cursor_x = 0
	cache.color_cursor_y = 0
	cache.color_row_h = 0
	cache.atlas_alpha = make([]u8, 1024 * 1024, cache.arena)
	if cache.atlas_alpha == nil {
		cache.atlas_w = 0; cache.atlas_h = 0
		return false
	}
	return true
}

// ensure_color_plane lazily allocates the RGBA plane on the first color
// glyph (monochrome apps never pay its memory).
ensure_color_plane :: proc(cache: ^Cache) -> bool {
	if cache.atlas_color != nil { return true }
	if !init_atlas(cache) { return false }
	cache.color_cursor_x = 0
	cache.color_cursor_y = 0
	cache.color_row_h = 0
	cache.atlas_color = make([]u8, int(cache.atlas_w) * int(cache.atlas_h) * 4, cache.arena)
	return cache.atlas_color != nil
}

atlas_grow :: proc(cache: ^Cache) -> bool {
	old_w, old_h := cache.atlas_w, cache.atlas_h
	if old_w >= ATLAS_MAX_DIM { return false }
	new_w := old_w * 2
	new_h := old_h * 2
	new_alpha := make([]u8, int(new_w) * int(new_h), cache.arena)
	if new_alpha == nil { return false }
	for y in 0..<int(old_h) {
		copy(new_alpha[y*int(new_w):y*int(new_w)+int(old_w)], cache.atlas_alpha[y*int(old_w):(y+1)*int(old_w)])
	}
	if cache.atlas_color != nil {
		new_color := make([]u8, int(new_w) * int(new_h) * 4, cache.arena)
		if new_color == nil {
			delete(new_alpha, cache.arena)
			return false
		}
		for y in 0..<int(old_h) {
			copy(new_color[y*int(new_w)*4:y*int(new_w)*4+int(old_w)*4],
			     cache.atlas_color[y*int(old_w)*4:(y+1)*int(old_w)*4])
		}
		delete(cache.atlas_color, cache.arena)
		cache.atlas_color = new_color
	}
	delete(cache.atlas_alpha, cache.arena)
	cache.atlas_alpha = new_alpha
	cache.atlas_w = new_w
	cache.atlas_h = new_h
	cache.atlas_gen += 1
	return true
}

// atlas_reset_plane clears one plane (alpha or color) at ATLAS_MAX_DIM,
// purges its glyph cache entries, rebuilds glyph_table, and bumps its
// reset generation so GPU backends re-upload cleanly.
atlas_reset_plane :: proc(cache: ^Cache, color: bool) {
	if color {
		if cache.atlas_color != nil { mem.zero_slice(cache.atlas_color) }
		cache.color_cursor_x = 0
		cache.color_cursor_y = 0
		cache.color_row_h = 0
		cache.color_reset_gen += 1
	} else {
		if cache.atlas_alpha != nil { mem.zero_slice(cache.atlas_alpha) }
		cache.atlas_cursor_x = 0
		cache.atlas_cursor_y = 0
		cache.atlas_row_h = 0
		cache.alpha_reset_gen += 1
	}
	// Compact cache.glyphs keeping entries belonging to the OTHER plane
	// (plus zero-area entries that occupy no atlas pixels).
	dst := 0
	for i in 0..<len(cache.glyphs) {
		e := cache.glyphs[i]
		if e.color == color && e.rect.w > 0 && e.rect.h > 0 { continue }
		cache.glyphs[dst] = e
		dst += 1
	}
	resize(&cache.glyphs, dst)
	if len(cache.glyph_table) > 0 {
		mem.zero_slice(cache.glyph_table)
		mask := u64(len(cache.glyph_table) - 1)
		for i in 0..<len(cache.glyphs) {
			slot := cache.glyphs[i].hash & mask
			for probe in 0..<len(cache.glyph_table) {
				s := int((slot + u64(probe)) & mask)
				if cache.glyph_table[s] == 0 {
					cache.glyph_table[s] = i32(i) + 1
					break
				}
			}
		}
	}
	cache.atlas_gen += 1
}

atlas_alloc :: proc(cache: ^Cache, w, h: i32, color: bool) -> (Atlas_Rect, Error) {
	if !init_atlas(cache) { return {}, .Out_Of_Memory }
	if w <= 0 || h <= 0 { return {}, .Bad_Font_Data }
	if w + 2 > ATLAS_MAX_DIM || h + 2 > ATLAS_MAX_DIM { return {}, .Atlas_Full }
	if color && cache.atlas_color == nil && !ensure_color_plane(cache) {
		return {}, .Out_Of_Memory
	}
	for w + 2 > cache.atlas_w || h + 2 > cache.atlas_h {
		if !atlas_grow(cache) { return {}, .Atlas_Full }
	}
	cx := color ? &cache.color_cursor_x : &cache.atlas_cursor_x
	cy := color ? &cache.color_cursor_y : &cache.atlas_cursor_y
	rh := color ? &cache.color_row_h : &cache.atlas_row_h
	// simple row packer with 2px gutters (independent per plane)
	if cx^ + w + 2 > cache.atlas_w {
		cx^ = 0
		cy^ += rh^ + 2
		rh^ = 0
	}
	if cy^ + h + 2 > cache.atlas_h {
		if !atlas_grow(cache) {
			atlas_reset_plane(cache, color)
		}
		if cx^ + w + 2 > cache.atlas_w {
			cx^ = 0
			cy^ += rh^ + 2
			rh^ = 0
		}
		if cy^ + h + 2 > cache.atlas_h {
			return {}, .Atlas_Full
		}
	}
	r := Atlas_Rect{x = cx^, y = cy^, w = w, h = h}
	cx^ += w + 2
	if h > rh^ { rh^ = h }
	return r, .None
}

copy_atlas :: proc(cache: ^Cache, r: Atlas_Rect, bm: Glyph_Bitmap) {
	if bm.width <= 0 || bm.height <= 0 { return }
	for y in 0..<int(r.h) {
		dst := int(r.y + i32(y)) * int(cache.atlas_w) + int(r.x)
		if bm.color != nil && cache.atlas_color != nil {
			src_c := y * int(r.w) * 4
			di := dst * 4
			copy(cache.atlas_color[di:di+int(r.w)*4], bm.color[src_c:src_c+int(r.w)*4])
		} else {
			src_a := y * int(bm.pitch)
			copy(cache.atlas_alpha[dst:dst+int(r.w)], bm.alpha[src_a:src_a+int(r.w)])
		}
	}
	cache.atlas_gen += 1
}

// measure returns wrapped widest-line width and height at max_width
// using the shared line breaker (mode defaults to UAX #14 .Word).
measure :: proc(
	cache: ^Cache,
	text_str: string,
	font: Font_Id,
	size_px: f32,
	max_width: f32,
	max_lines: i32,
	mode: Wrap_Mode = .Word,
) -> Measure_Result {
	run := shape_run(cache, text_str, font, size_px, 0)
	return measure_run(cache, run, text_str, font, size_px, max_width, max_lines, mode)
}

// measure_run measures an already-shaped run through break_lines_each
// (zero heap allocations; identical line-breaking rule to break_lines).
// An explicit positive line_height overrides the metrics-derived line
// height; 0 keeps the face's ascent + descent + line_gap.
measure_run :: proc(
	cache: ^Cache,
	run: Shaped_Run,
	text_str: string,
	font: Font_Id,
	size_px: f32,
	max_width: f32,
	max_lines: i32,
	mode: Wrap_Mode = .Word,
	line_height: f32 = 0,
) -> Measure_Result {
	m := face_metrics(cache, font, size_px)
	line_h := m.ascent + m.descent + m.line_gap
	if line_height > 0 { line_h = line_height }
	if len(text_str) == 0 && len(run.glyphs) == 0 {
		return {width = 0, height = line_h, lines = 0}
	}
	if mode == .None && max_lines == 1 {
		return {
			width   = run.width,
			height  = line_h,
			lines   = run.width > 0 ? 1 : 0,
			trailer = max_width > 0 && run.width > max_width,
		}
	}
	Acc :: struct {
		widest:  f32,
		lines:   i32,
		trailer: bool,
	}
	acc: Acc
	sink :: proc(span: Line_Span, user: rawptr) {
		a := cast(^Acc)user
		if span.width > a.widest { a.widest = span.width }
		a.lines += 1
		if span.truncated { a.trailer = true }
	}
	break_lines_each(run, text_str, max_width, max_lines, mode, sink, &acc)
	if acc.lines == 0 {
		return {width = 0, height = line_h, lines = 0}
	}
	return {
		width   = acc.widest,
		height  = f32(acc.lines) * line_h,
		lines   = acc.lines,
		trailer = acc.trailer,
	}
}

// frame_no is stamped by the shell/ui each frame (eviction grace clock).

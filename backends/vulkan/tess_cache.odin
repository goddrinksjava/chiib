package vk_backend

// Cross-frame tessellation cache: caches local-space Path_Vert slices
// keyed by content hash plus exact point/parameter verification.
// Translation-, color-, and clip-invariant (Path_Batch carries those
// per draw). Bounded by entry and vertex limits with frame-generation
// compaction.

import "core:mem"
import "core:slice"
import r "chiib:render"

TESS_CACHE_MAX_ENTRIES :: 4096
TESS_CACHE_MAX_VERTS :: 1_000_000

TESS_KIND_FILL :: u8(0)
TESS_KIND_STROKE :: u8(1)

Tess_Cache_Key :: struct {
	hash:          u64,
	pts_off:       u32,
	pts_len:       u32,
	kind:          u8,
	flags:         u8,
	stroke_w_bits: u32,
}

Tess_Cache_Entry :: struct {
	key:        Tess_Cache_Key,
	vert_off:   u32,
	vert_len:   u32,
	last_frame: u64,
}

Tess_Cache :: struct {
	allocator: mem.Allocator,
	entries:   [dynamic]Tess_Cache_Entry,
	buckets:   [dynamic]u32, // open-addressing, 0 = empty, idx + 1 = entry
	key_pts:   [dynamic]r.Vec2_Like,
	verts:     [dynamic]Path_Vert,
	hits:      u64,
	misses:    u64,
	evictions: u64,
}

// tess_cache_init binds `allocator` to a cache store; call before first
// use and before reuse after tess_cache_destroy.
tess_cache_init :: proc(c: ^Tess_Cache, allocator: mem.Allocator) {
	c.allocator = allocator
	c.entries.allocator = allocator
	c.buckets.allocator = allocator
	c.key_pts.allocator = allocator
	c.verts.allocator = allocator
}

// tess_cache_destroy frees all cache backing arrays.
tess_cache_destroy :: proc(c: ^Tess_Cache) {
	delete(c.entries)
	delete(c.buckets)
	delete(c.key_pts)
	delete(c.verts)
	c^ = Tess_Cache{}
}

@(private = "file")
tess_fnv_byte :: proc(h: ^u64, b: u8) {
	h^ ~= u64(b)
	h^ *= 0x100000001B3
}

// tess_cache_hash computes the FNV-1a 64-bit content hash over the
// tessellation kind, flags, stroke width bits, point count, and the
// raw point bytes.
tess_cache_hash :: proc(pts: []r.Vec2_Like, kind, flags: u8, stroke_w_bits: u32) -> u64 {
	h: u64 = 0xCBF29CE484222325
	tess_fnv_byte(&h, kind)
	tess_fnv_byte(&h, flags)
	tess_fnv_byte(&h, u8(stroke_w_bits & 0xFF))
	tess_fnv_byte(&h, u8((stroke_w_bits >> 8) & 0xFF))
	tess_fnv_byte(&h, u8((stroke_w_bits >> 16) & 0xFF))
	tess_fnv_byte(&h, u8((stroke_w_bits >> 24) & 0xFF))
	n := u32(len(pts))
	tess_fnv_byte(&h, u8(n & 0xFF))
	tess_fnv_byte(&h, u8((n >> 8) & 0xFF))
	tess_fnv_byte(&h, u8((n >> 16) & 0xFF))
	tess_fnv_byte(&h, u8((n >> 24) & 0xFF))
	for b in bytes_of(pts) {
		tess_fnv_byte(&h, b)
	}
	return h
}

@(private = "file")
tess_flags_pack :: proc(aliased, closed: bool, rule: r.Path_Fill_Rule, cap: r.Cap_Style, join: r.Join_Style) -> u8 {
	f: u8 = 0
	if aliased { f |= 1 << 0 }
	if closed { f |= 1 << 1 }
	f |= (u8(rule) & 1) << 2
	f |= (u8(cap) & 3) << 3
	f |= (u8(join) & 3) << 5
	return f
}

@(private = "file")
tess_cache_bucket_place :: proc(c: ^Tess_Cache, hash: u64, idx: int) {
	if len(c.buckets) == 0 { return }
	mask := u64(len(c.buckets) - 1)
	slot := hash & mask
	for probe in 0..<len(c.buckets) {
		s := int((slot + u64(probe)) & mask)
		if c.buckets[s] == 0 {
			c.buckets[s] = u32(idx) + 1
			return
		}
	}
}

@(private = "file")
tess_cache_rehash :: proc(c: ^Tess_Cache, want: int) {
	cap := 64
	for cap < want { cap *= 2 }
	resize(&c.buckets, cap)
	for i in 0..<cap { c.buckets[i] = 0 }
	for i in 0..<len(c.entries) {
		tess_cache_bucket_place(c, c.entries[i].key.hash, i)
	}
}

@(private = "file")
tess_cache_find :: proc(c: ^Tess_Cache, hash: u64, pts: []r.Vec2_Like,
	kind, flags: u8, stroke_w_bits: u32) -> int {
	if len(c.buckets) == 0 { return -1 }
	mask := u64(len(c.buckets) - 1)
	slot := hash & mask
	for probe in 0..<len(c.buckets) {
		s := int((slot + u64(probe)) & mask)
		v := c.buckets[s]
		if v == 0 { return -1 }
		idx := int(v - 1)
		if idx < 0 || idx >= len(c.entries) { continue }
		e := &c.entries[idx]
		if e.key.hash != hash || e.key.kind != kind || e.key.flags != flags ||
		   e.key.stroke_w_bits != stroke_w_bits || int(e.key.pts_len) != len(pts) {
			continue
		}
		off := int(e.key.pts_off)
		if off < 0 || off + len(pts) > len(c.key_pts) { continue }
		if slice.equal(c.key_pts[off:off + len(pts)], pts) {
			return idx
		}
	}
	return -1
}

@(private = "file")
tess_cache_compact :: proc(c: ^Tess_Cache, frame_serial: u64) {
	w := 0
	pts_w := 0
	vert_w := 0
	dropped := 0
	for i in 0..<len(c.entries) {
		e := c.entries[i]
		if e.last_frame != frame_serial {
			dropped += 1
			continue
		}
		plen := int(e.key.pts_len)
		pold := int(e.key.pts_off)
		for j in 0..<plen {
			c.key_pts[pts_w + j] = c.key_pts[pold + j]
		}
		e.key.pts_off = u32(pts_w)
		pts_w += plen
		vlen := int(e.vert_len)
		vold := int(e.vert_off)
		for j in 0..<vlen {
			c.verts[vert_w + j] = c.verts[vold + j]
		}
		e.vert_off = u32(vert_w)
		vert_w += vlen
		c.entries[w] = e
		w += 1
	}
	if dropped > 0 { c.evictions += u64(dropped) }
	resize(&c.entries, w)
	resize(&c.key_pts, pts_w)
	resize(&c.verts, vert_w)
	tess_cache_rehash(c, max(w * 2, 64))
}

Tess_Probe :: struct {
	hit:       bool,
	entry_idx: int,
	cacheable: bool,
	hash:      u64,
}

@(private = "file")
tess_cache_probe :: proc(c: ^Tess_Cache, pts: []r.Vec2_Like, kind, flags: u8,
	stroke_w_bits: u32, frame_serial: u64) -> Tess_Probe {
	hash := tess_cache_hash(pts, kind, flags, stroke_w_bits)
	idx := tess_cache_find(c, hash, pts, kind, flags, stroke_w_bits)
	if idx >= 0 {
		c.entries[idx].last_frame = frame_serial
		c.hits += 1
		return Tess_Probe{hit = true, entry_idx = idx, cacheable = true, hash = hash}
	}
	c.misses += 1
	if len(c.entries) >= TESS_CACHE_MAX_ENTRIES || len(c.verts) >= TESS_CACHE_MAX_VERTS {
		tess_cache_compact(c, frame_serial)
	}
	if len(c.entries) >= TESS_CACHE_MAX_ENTRIES || len(c.verts) >= TESS_CACHE_MAX_VERTS {
		return Tess_Probe{hit = false, entry_idx = -1, cacheable = false, hash = hash}
	}
	return Tess_Probe{hit = false, entry_idx = -1, cacheable = true, hash = hash}
}

@(private = "file")
tess_cache_commit :: proc(c: ^Tess_Cache, hash: u64, pts: []r.Vec2_Like, kind, flags: u8,
	stroke_w_bits: u32, frame_serial: u64, vert_off, vert_len: int) {
	pts_off := len(c.key_pts)
	append(&c.key_pts, ..pts)
	append(&c.entries, Tess_Cache_Entry{
		key = Tess_Cache_Key{
			hash = hash,
			pts_off = u32(pts_off),
			pts_len = u32(len(pts)),
			kind = kind,
			flags = flags,
			stroke_w_bits = stroke_w_bits,
		},
		vert_off = u32(vert_off),
		vert_len = u32(vert_len),
		last_frame = frame_serial,
	})
	idx := len(c.entries) - 1
	if len(c.buckets) == 0 || (len(c.entries) + 1) * 100 >= len(c.buckets) * 65 {
		tess_cache_rehash(c, max(len(c.buckets) * 2, 64))
	} else {
		tess_cache_bucket_place(c, hash, idx)
	}
}

@(private = "file")
tess_cache_copy_out :: proc(c: ^Tess_Cache, e: Tess_Cache_Entry, out_verts: ^[dynamic]Path_Vert) -> (first: u32, count: u32) {
	first = u32(len(out_verts))
	count = e.vert_len
	if e.vert_len > 0 {
		start := int(e.vert_off)
		append(out_verts, ..c.verts[start:start + int(e.vert_len)])
	}
	return first, count
}

// tess_cache_lookup_or_fill returns the (first, count) vertex range in
// out_verts for a fill, serving a cache hit or tessellating into the
// cache on miss. Bypasses caching when the cache is still over its
// limits after compaction.
tess_cache_lookup_or_fill :: proc(c: ^Tess_Cache, sc: ^Tess_Scratch, pts: []r.Vec2_Like,
	rule: r.Path_Fill_Rule, aliased: bool, frame_serial: u64,
	out_verts: ^[dynamic]Path_Vert) -> (first: u32, count: u32) {
	flags := tess_flags_pack(aliased, false, rule, .Butt, .Miter)
	pr := tess_cache_probe(c, pts, TESS_KIND_FILL, flags, 0, frame_serial)
	if pr.hit {
		return tess_cache_copy_out(c, c.entries[pr.entry_idx], out_verts)
	}
	first = u32(len(out_verts))
	if !pr.cacheable {
		tess_fill(out_verts, pts, rule, aliased, sc)
		return first, u32(len(out_verts)) - first
	}
	vert_start := len(c.verts)
	tess_fill(&c.verts, pts, rule, aliased, sc)
	vert_len := len(c.verts) - vert_start
	tess_cache_commit(c, pr.hash, pts, TESS_KIND_FILL, flags, 0, frame_serial, vert_start, vert_len)
	count = u32(vert_len)
	if vert_len > 0 {
		append(out_verts, ..c.verts[vert_start:vert_start + vert_len])
	}
	return first, count
}

// tess_cache_lookup_or_stroke returns the (first, count) vertex range
// in out_verts for a stroke, serving a cache hit or tessellating into
// the cache on miss. Bypasses caching when the cache is still over its
// limits after compaction.
tess_cache_lookup_or_stroke :: proc(c: ^Tess_Cache, sc: ^Tess_Scratch, pts: []r.Vec2_Like,
	closed: bool, width: f32, cap: r.Cap_Style, join: r.Join_Style, aliased: bool,
	frame_serial: u64, out_verts: ^[dynamic]Path_Vert) -> (first: u32, count: u32) {
	flags := tess_flags_pack(aliased, closed, .Nonzero, cap, join)
	w_bits := transmute(u32)width
	pr := tess_cache_probe(c, pts, TESS_KIND_STROKE, flags, w_bits, frame_serial)
	if pr.hit {
		return tess_cache_copy_out(c, c.entries[pr.entry_idx], out_verts)
	}
	first = u32(len(out_verts))
	if !pr.cacheable {
		tess_stroke(out_verts, pts, closed, width, cap, join, aliased, sc)
		return first, u32(len(out_verts)) - first
	}
	vert_start := len(c.verts)
	tess_stroke(&c.verts, pts, closed, width, cap, join, aliased, sc)
	vert_len := len(c.verts) - vert_start
	tess_cache_commit(c, pr.hash, pts, TESS_KIND_STROKE, flags, w_bits, frame_serial, vert_start, vert_len)
	count = u32(vert_len)
	if vert_len > 0 {
		append(out_verts, ..c.verts[vert_start:vert_start + vert_len])
	}
	return first, count
}

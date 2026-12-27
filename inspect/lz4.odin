package inspect

// Pure-Odin LZ4 block compressor and bounds-checked decompressor (zero C deps,
// zero steady-state heap allocations using a caller-retained LZ4_Scratch).

LZ4_HASH_LOG   :: 12
LZ4_HASH_SIZE  :: 1 << LZ4_HASH_LOG
LZ4_MIN_MATCH  :: 4
LZ4_MAX_DIST   :: 65535
LZ4_MFLIMIT    :: 12
LZ4_LAST_LITS  :: 5

// LZ4_Scratch holds the reusable hash table for zero-allocation compression.
LZ4_Scratch :: struct {
	table: [LZ4_HASH_SIZE]i32,
}

// lz4_compress_bound returns the worst-case compressed size for `src_len` bytes.
lz4_compress_bound :: proc(src_len: int) -> int {
	if src_len <= 0 { return 0 }
	return src_len + (src_len / 255) + 16
}

@(private = "file")
lz4_load_u32 :: #force_inline proc(b: []u8, i: int) -> u32 {
	return u32(b[i]) | (u32(b[i+1]) << 8) | (u32(b[i+2]) << 16) | (u32(b[i+3]) << 24)
}

@(private = "file")
lz4_hash :: #force_inline proc(v: u32) -> u32 {
	return (v * 2654435761) >> (32 - LZ4_HASH_LOG)
}

// lz4_compress compresses `src` into `dst` (which must have length >=
// lz4_compress_bound(len(src))) using `scratch`. Returns compressed byte count.
lz4_compress :: proc(src: []u8, dst: []u8, scratch: ^LZ4_Scratch) -> (written: int, ok: bool) {
	n := len(src)
	if n == 0 { return 0, true }
	if len(dst) < lz4_compress_bound(n) || scratch == nil { return 0, false }

	for i in 0 ..< LZ4_HASH_SIZE { scratch.table[i] = -1 }

	ip := 0
	anchor := 0
	op := 0
	mflimit := n - LZ4_MFLIMIT
	matchlimit := n - LZ4_LAST_LITS

	#no_bounds_check if n >= LZ4_MFLIMIT + 1 {
		scratch.table[lz4_hash(lz4_load_u32(src, 0))] = 0
		ip = 1
		for ip < mflimit {
			step := 1
			search_miss := 1 << 5
			ref := -1
			for ip < mflimit {
				h := lz4_hash(lz4_load_u32(src, ip))
				cand := int(scratch.table[h])
				scratch.table[h] = i32(ip)
				if cand >= 0 && ip - cand <= LZ4_MAX_DIST && lz4_load_u32(src, cand) == lz4_load_u32(src, ip) {
					ref = cand
					break
				}
				ip += step
				search_miss += 1
				step = search_miss >> 5
			}
			if ref < 0 || ip >= mflimit { break }

			// Emit literals [anchor ..< ip]
			lit_len := ip - anchor
			tok_pos := op
			op += 1
			if lit_len >= 15 {
				dst[tok_pos] = 0xF0
				rem := lit_len - 15
				for rem >= 255 {
					dst[op] = 255
					op += 1
					rem -= 255
				}
				dst[op] = u8(rem)
				op += 1
			} else {
				dst[tok_pos] = u8(lit_len << 4)
			}
			copy(dst[op : op + lit_len], src[anchor : anchor + lit_len])
			op += lit_len

			// Emit match offset (little-endian u16)
			off := u16(ip - ref)
			dst[op] = u8(off & 0xFF)
			dst[op + 1] = u8(off >> 8)
			op += 2

			// Extend match length (4-byte chunks, then tail bytes)
			ip += LZ4_MIN_MATCH
			ref += LZ4_MIN_MATCH
			ml_start := ip
			for ip + 4 <= matchlimit && lz4_load_u32(src, ip) == lz4_load_u32(src, ref) {
				ip += 4
				ref += 4
			}
			for ip < matchlimit && src[ip] == src[ref] {
				ip += 1
				ref += 1
			}
			match_extra := ip - ml_start
			if match_extra >= 15 {
				dst[tok_pos] |= 0x0F
				rem := match_extra - 15
				for rem >= 255 {
					dst[op] = 255
					op += 1
					rem -= 255
				}
				dst[op] = u8(rem)
				op += 1
			} else {
				dst[tok_pos] |= u8(match_extra)
			}

			anchor = ip
			if ip >= mflimit { break }
			scratch.table[lz4_hash(lz4_load_u32(src, ip - 2))] = i32(ip - 2)
		}
	}

	// Emit trailing literals [anchor ..< n]
	last_lits := n - anchor
	tok_pos := op
	op += 1
	if last_lits >= 15 {
		dst[tok_pos] = 0xF0
		rem := last_lits - 15
		for rem >= 255 {
			dst[op] = 255
			op += 1
			rem -= 255
		}
		dst[op] = u8(rem)
		op += 1
	} else {
		dst[tok_pos] = u8(last_lits << 4)
	}
	copy(dst[op : op + last_lits], src[anchor : n])
	op += last_lits
	return op, true
}

// lz4_decompress decompresses LZ4 block `src` into `dst` (sized to expected
// uncompressed length). Returns decoded byte count and ok=false on malformed input.
lz4_decompress :: proc(src: []u8, dst: []u8) -> (written: int, ok: bool) {
	if len(src) == 0 {
		return 0, len(dst) == 0
	}
	ip := 0
	op := 0
	sn := len(src)
	dn := len(dst)

	for ip < sn {
		tok := src[ip]
		ip += 1

		// Literal length
		lit_len := int(tok >> 4)
		if lit_len == 15 {
			for {
				if ip >= sn { return 0, false }
				b := int(src[ip])
				ip += 1
				lit_len += b
				if b != 255 { break }
			}
		}
		if ip + lit_len > sn || op + lit_len > dn { return 0, false }
		copy(dst[op : op + lit_len], src[ip : ip + lit_len])
		ip += lit_len
		op += lit_len
		if ip >= sn { break }

		// Match offset
		if ip + 2 > sn { return 0, false }
		off := int(src[ip]) | (int(src[ip + 1]) << 8)
		ip += 2
		if off == 0 || off > op { return 0, false }

		// Match length
		match_len := int(tok & 0x0F) + LZ4_MIN_MATCH
		if (tok & 0x0F) == 15 {
			for {
				if ip >= sn { return 0, false }
				b := int(src[ip])
				ip += 1
				match_len += b
				if b != 255 { break }
			}
		}
		if op + match_len > dn { return 0, false }

		// Byte-by-byte copy handles overlapping RLE matches (off < match_len).
		ref := op - off
		for _ in 0 ..< match_len {
			dst[op] = dst[ref]
			op += 1
			ref += 1
		}
	}
	return op, true
}

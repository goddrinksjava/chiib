package images

// Lottie parse/rasterize seam: accepts Lottie JSON and dotLottie (`.lottie`
// ZIP container) bytes. All ThorVG calls live in vector_ffi.odin; dotLottie
// ZIP unpacking runs in pure Odin using core:compress/deflate and
// core:encoding/json. Parsing and rasterizing are synchronous and
// allocator-explicit.

import "core:compress/deflate"
import "core:encoding/json"
import "core:math"
import "core:mem"
import "core:strings"
import "core:sync"

Lottie_Error :: enum { None, Parse_Failed, Size, Alloc_Failed, Unsupported }

// Lottie_Info holds immutable animation metadata queried once at parse time.
Lottie_Info :: struct {
	w:            f32,
	h:            f32,
	total_frames: f32,
	duration_s:   f32,
	fps:          f32,
}

// Lottie is a parsed Lottie animation. `id` is unique per successful parse;
// `handle` is the opaque ThorVG animation + software canvas handle.
Lottie :: struct {
	id:     u64,
	handle: rawptr,
	info:   Lottie_Info,
}

@(private = "file")
next_lottie_id: u64 = 1

@(private = "file")
lottie_next_id :: proc() -> u64 {
	return sync.atomic_add(&next_lottie_id, u64(1))
}

// lottie_parse parses Lottie JSON or dotLottie (`.lottie` ZIP) bytes once.
// When `data` is a `.lottie` archive and `animation_id` is non-empty, that
// animation is extracted; otherwise the first animation listed in
// `manifest.json` (or the first `animations/*.json` / `a/*.json` entry) is
// used. The returned handle is independent of `data`. Returns `.Unsupported`
// on targets without the vector shim.
lottie_parse :: proc(
	data: []byte,
	animation_id := "",
	allocator := context.allocator,
) -> (Lottie, Lottie_Error) {
	when !LOTTIE_SUPPORTED {
		_ = data
		_ = animation_id
		_ = allocator
		return {}, .Unsupported
	}
	if len(data) == 0 { return {}, .Parse_Failed }

	src := data
	extracted: []byte
	defer if extracted != nil { delete(extracted, allocator) }

	if is_zip_archive(data) {
		var_json, ok := extract_dotlottie_json(data, animation_id, allocator)
		if !ok || len(var_json) == 0 {
			if var_json != nil { delete(var_json, allocator) }
			return {}, .Parse_Failed
		}
		extracted = var_json
		src = extracted
	}

	handle := lottie_ffi_parse(src)
	if handle == nil { return {}, .Parse_Failed }

	w, h, total_frames, duration_s := lottie_ffi_info(handle)
	if !(w > 0) || !(h > 0) || !(total_frames > 0) {
		lottie_ffi_destroy(handle)
		return {}, .Parse_Failed
	}
	fps: f32 = 0
	if duration_s > 0 {
		fps = total_frames / duration_s
	}
	return Lottie{
		id = lottie_next_id(),
		handle = handle,
		info = Lottie_Info{
			w = w,
			h = h,
			total_frames = total_frames,
			duration_s = duration_s,
			fps = fps,
		},
	}, .None
}

// lottie_destroy releases a parsed Lottie animation. Nil-safe; resets fields.
lottie_destroy :: proc(anim: ^Lottie) {
	if anim == nil { return }
	if anim.handle != nil {
		lottie_ffi_destroy(anim.handle)
	}
	anim.handle = nil
	anim.id = 0
	anim.info = {}
}

// lottie_info returns the intrinsic dimensions, frame count, duration and fps
// of a parsed Lottie animation (zeroed for an invalid handle).
lottie_info :: proc(anim: ^Lottie) -> Lottie_Info {
	if anim == nil || anim.handle == nil { return {} }
	return anim.info
}

// lottie_frame_for_time maps an elapsed time in seconds to a frame number in
// `[0, info.total_frames)`. When `loop` is true, time wraps modulo duration;
// otherwise it clamps to `[0, max(0, total_frames - 1)]`.
lottie_frame_for_time :: proc(info: Lottie_Info, time_s: f32, loop := true) -> f32 {
	if !(info.total_frames > 0) || !(info.duration_s > 0) { return 0 }
	t := time_s
	if loop {
		t = math.mod(t, info.duration_s)
		if t < 0 { t += info.duration_s }
		f := (t / info.duration_s) * info.total_frames
		if f >= info.total_frames { f = 0 }
		return f
	}
	if t <= 0 { return 0 }
	if t >= info.duration_s {
		return max(f32(0), info.total_frames - 1)
	}
	return (t / info.duration_s) * info.total_frames
}

// lottie_rasterize_into rasterizes `frame` at `w_px` x `h_px` physical pixels
// with uniform fit + center directly into caller-owned `dst_rgba8`
// (`len(dst_rgba8) >= w_px * h_px * 4`), performing zero heap allocations.
// The returned `Tex_Desc` borrows `dst_rgba8`.
lottie_rasterize_into :: proc(
	anim: ^Lottie,
	frame: f32,
	w_px, h_px: i32,
	dst_rgba8: []byte,
) -> (Tex_Desc, Lottie_Error) {
	if anim == nil || anim.handle == nil || anim.id == 0 { return {}, .Parse_Failed }
	if w_px <= 0 || h_px <= 0 { return {}, .Size }
	when !LOTTIE_SUPPORTED { return {}, .Unsupported }
	total := i64(w_px) * i64(h_px) * 4
	if total <= 0 || total > i64(len(dst_rgba8)) { return {}, .Size }
	out := dst_rgba8[:int(total)]
	if !lottie_ffi_render(anim.handle, frame, out, w_px, h_px) {
		return {}, .Parse_Failed
	}
	return Tex_Desc{
		format = .Rgba8_Srgb,
		primaries = .Bt709,
		trc = .Srgb,
		premultiplied = true,
		w = w_px,
		h = h_px,
		pixels = out,
	}, .None
}

// lottie_rasterize allocates a premultiplied RGBA8 buffer from `allocator` and
// rasterizes `frame` at `w_px` x `h_px` physical pixels. Caller frees
// `desc.pixels` with the same allocator.
lottie_rasterize :: proc(
	anim: ^Lottie,
	frame: f32,
	w_px, h_px: i32,
	allocator := context.allocator,
) -> (Tex_Desc, Lottie_Error) {
	if anim == nil || anim.handle == nil || anim.id == 0 { return {}, .Parse_Failed }
	if w_px <= 0 || h_px <= 0 { return {}, .Size }
	when !LOTTIE_SUPPORTED { return {}, .Unsupported }
	total := i64(w_px) * i64(h_px) * 4
	if total <= 0 || total > i64(max(int)) { return {}, .Size }
	out := make([]byte, int(total), allocator)
	if out == nil { return {}, .Alloc_Failed }
	desc, err := lottie_rasterize_into(anim, frame, w_px, h_px, out)
	if err != .None {
		delete(out, allocator)
		return {}, err
	}
	return desc, .None
}

// ---- dotLottie (.lottie ZIP) extraction ----

@(private = "file")
MAX_DOTLOTTIE_UNCOMPRESSED :: 32 * 1024 * 1024

@(private = "file")
Zip_Entry :: struct {
	name:            string, // slice into zip `data`
	method:          u16,
	comp_size:       u32,
	uncomp_size:     u32,
	local_hdr_off:   u32,
}

@(private = "file")
is_zip_archive :: proc(data: []byte) -> bool {
	return len(data) >= 4 && data[0] == 0x50 && data[1] == 0x4b && data[2] == 0x03 && data[3] == 0x04
}

@(private = "file")
read_le16 :: proc(b: []byte, off: int) -> u16 {
	return u16(b[off]) | (u16(b[off + 1]) << 8)
}

@(private = "file")
read_le32 :: proc(b: []byte, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) | (u32(b[off + 2]) << 16) | (u32(b[off + 3]) << 24)
}

@(private = "file")
find_zip_eocd :: proc(data: []byte) -> (cd_off: int, cd_size: int, count: int, ok: bool) {
	if len(data) < 22 { return 0, 0, 0, false }
	min_off := max(0, len(data) - 22 - 65535)
	for pos := len(data) - 22; pos >= min_off; pos -= 1 {
		if read_le32(data, pos) == 0x06054b50 {
			comment_len := int(read_le16(data, pos + 20))
			if pos + 22 + comment_len == len(data) {
				entries := int(read_le16(data, pos + 10))
				size := int(read_le32(data, pos + 12))
				offset := int(read_le32(data, pos + 16))
				if offset >= 0 && size >= 0 && offset + size <= pos {
					return offset, size, entries, true
				}
			}
		}
	}
	return 0, 0, 0, false
}

@(private = "file")
parse_zip_entries :: proc(data: []byte, allocator: mem.Allocator) -> ([dynamic]Zip_Entry, bool) {
	cd_off, cd_size, count, ok := find_zip_eocd(data)
	if !ok { return nil, false }
	entries := make([dynamic]Zip_Entry, 0, min(count, 64), allocator)
	pos := cd_off
	end := cd_off + cd_size
	for i := 0; i < count && pos + 46 <= end; i += 1 {
		if read_le32(data, pos) != 0x02014b50 {
			delete(entries)
			return nil, false
		}
		method := read_le16(data, pos + 10)
		comp_size := read_le32(data, pos + 20)
		uncomp_size := read_le32(data, pos + 24)
		name_len := int(read_le16(data, pos + 28))
		extra_len := int(read_le16(data, pos + 30))
		comment_len := int(read_le16(data, pos + 32))
		local_off := read_le32(data, pos + 42)
		if pos + 46 + name_len + extra_len + comment_len > end {
			delete(entries)
			return nil, false
		}
		name := string(data[pos + 46 : pos + 46 + name_len])
		append(&entries, Zip_Entry{
			name = name,
			method = method,
			comp_size = comp_size,
			uncomp_size = uncomp_size,
			local_hdr_off = local_off,
		})
		pos += 46 + name_len + extra_len + comment_len
	}
	return entries, true
}

@(private = "file")
extract_zip_entry :: proc(data: []byte, e: Zip_Entry, allocator: mem.Allocator) -> ([]byte, bool) {
	if int(e.uncomp_size) > MAX_DOTLOTTIE_UNCOMPRESSED { return nil, false }
	loff := int(e.local_hdr_off)
	if loff < 0 || loff + 30 > len(data) { return nil, false }
	if read_le32(data, loff) != 0x04034b50 { return nil, false }
	name_len := int(read_le16(data, loff + 26))
	extra_len := int(read_le16(data, loff + 28))
	payload_off := loff + 30 + name_len + extra_len
	payload_end := payload_off + int(e.comp_size)
	if payload_off < 0 || payload_end > len(data) || payload_end < payload_off {
		return nil, false
	}
	payload := data[payload_off:payload_end]

	switch e.method {
	case 0: // Stored
		if len(payload) > MAX_DOTLOTTIE_UNCOMPRESSED { return nil, false }
		out := make([]byte, len(payload), allocator)
		if out == nil { return nil, false }
		copy(out, payload)
		return out, true
	case 8: // Deflate
		out_dyn: [dynamic]u8
		expected := int(e.uncomp_size)
		if expected <= 0 { expected = -1 }
		err := deflate.decompress_raw(&out_dyn, payload, expected, allocator = allocator)
		if err != nil {
			delete(out_dyn)
			return nil, false
		}
		if len(out_dyn) > MAX_DOTLOTTIE_UNCOMPRESSED {
			delete(out_dyn)
			return nil, false
		}
		return out_dyn[:], true
	}
	return nil, false
}

@(private = "file")
Dotlottie_Manifest :: struct {
	animations: []struct {
		id: string,
	},
}

@(private = "file")
find_entry :: proc(entries: []Zip_Entry, name: string) -> (Zip_Entry, bool) {
	for e in entries {
		if e.name == name { return e, true }
	}
	return {}, false
}

@(private = "file")
extract_dotlottie_json :: proc(
	data: []byte,
	animation_id: string,
	allocator: mem.Allocator,
) -> ([]byte, bool) {
	entries, ok := parse_zip_entries(data, allocator)
	if !ok { return nil, false }
	defer delete(entries)

	target_id := animation_id
	manifest_id_owned: string
	defer if len(manifest_id_owned) > 0 { delete(manifest_id_owned, allocator) }

	if target_id == "" {
		if me, found := find_entry(entries[:], "manifest.json"); found {
			if mbytes, mok := extract_zip_entry(data, me, allocator); mok {
				defer delete(mbytes, allocator)
				var_m: Dotlottie_Manifest
				if uerr := json.unmarshal(mbytes, &var_m, allocator = allocator); uerr == nil {
					defer {
						for a in var_m.animations { delete(a.id, allocator) }
						delete(var_m.animations, allocator)
					}
					if len(var_m.animations) > 0 && len(var_m.animations[0].id) > 0 {
						manifest_id_owned = strings.clone(var_m.animations[0].id, allocator)
						target_id = manifest_id_owned
					}
				}
			}
		}
	}

	if target_id != "" {
		// dotLottie v1 uses `animations/<id>.json`; v2 uses `a/<id>.json`.
		p1 := strings.concatenate({"animations/", target_id, ".json"}, allocator)
		defer delete(p1, allocator)
		if e, found := find_entry(entries[:], p1); found {
			return extract_zip_entry(data, e, allocator)
		}
		p2 := strings.concatenate({"a/", target_id, ".json"}, allocator)
		defer delete(p2, allocator)
		if e, found := find_entry(entries[:], p2); found {
			return extract_zip_entry(data, e, allocator)
		}
		return nil, false
	}

	// Fallback: first JSON under `animations/` or `a/`.
	for e in entries {
		if (strings.has_prefix(e.name, "animations/") || strings.has_prefix(e.name, "a/")) &&
		   strings.has_suffix(e.name, ".json") {
			return extract_zip_entry(data, e, allocator)
		}
	}
	return nil, false
}

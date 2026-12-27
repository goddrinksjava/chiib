#+build linux:default
package images

import "core:mem"
import "core:testing"

// Minimal valid 20x20, 10-frame, 10fps (1.0s) Lottie animation:
// a red 6x6 square that moves horizontally from x=4 (frame 0) to x=16 (frame 10).
LOTTIE_TEST_MOVING_SQUARE :: `{"v":"5.7.4","fr":10,"ip":0,"op":10,"w":20,"h":20,"nm":"move","ddd":0,"assets":[],"layers":[{"ddd":0,"ind":1,"ty":4,"nm":"sq","sr":1,"ks":{"o":{"a":0,"k":100},"r":{"a":0,"k":0},"p":{"a":1,"k":[{"t":0,"s":[4,10,0],"e":[16,10,0]},{"t":10,"s":[16,10,0]}]},"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]}},"ao":0,"shapes":[{"ty":"rc","d":1,"s":{"a":0,"k":[6,6]},"p":{"a":0,"k":[0,0]},"r":{"a":0,"k":0},"nm":"rect"},{"ty":"fl","c":{"a":0,"k":[1,0,0,1]},"o":{"a":0,"k":100},"r":1,"nm":"fill"}],"ip":0,"op":10,"st":0}]}`

// Minimal valid 20x20 solid green square animation (used as second animation in a dotLottie ZIP).
LOTTIE_TEST_GREEN_SQUARE :: `{"v":"5.7.4","fr":10,"ip":0,"op":10,"w":20,"h":20,"nm":"green","ddd":0,"assets":[],"layers":[{"ddd":0,"ind":1,"ty":4,"nm":"sq","sr":1,"ks":{"o":{"a":0,"k":100},"r":{"a":0,"k":0},"p":{"a":0,"k":[10,10,0]},"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]}},"ao":0,"shapes":[{"ty":"rc","d":1,"s":{"a":0,"k":[10,10]},"p":{"a":0,"k":[0,0]},"r":{"a":0,"k":0},"nm":"rect"},{"ty":"fl","c":{"a":0,"k":[0,1,0,1]},"o":{"a":0,"k":100},"r":1,"nm":"fill"}],"ip":0,"op":10,"st":0}]}`

@(private = "file")
lottie_px :: proc(desc: Tex_Desc, x, y: int) -> [4]u8 {
	i := (y * int(desc.w) + x) * 4
	return {desc.pixels[i], desc.pixels[i + 1], desc.pixels[i + 2], desc.pixels[i + 3]}
}

@(private = "file")
append_le16 :: proc(buf: ^[dynamic]u8, v: u16) {
	append(buf, u8(v & 0xff), u8((v >> 8) & 0xff))
}

@(private = "file")
append_le32 :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v & 0xff), u8((v >> 8) & 0xff), u8((v >> 16) & 0xff), u8((v >> 24) & 0xff))
}

@(private = "file")
Test_Zip_File :: struct {
	name: string,
	data: []byte,
}

// build_stored_zip builds a minimal valid ZIP archive using method 0 (Stored)
// for dotLottie tests.
@(private = "file")
build_stored_zip :: proc(files: []Test_Zip_File, allocator := context.allocator) -> []byte {
	out := make([dynamic]u8, allocator)
	offsets := make([]u32, len(files), allocator)
	defer delete(offsets, allocator)

	for f, i in files {
		offsets[i] = u32(len(out))
		append_le32(&out, 0x04034b50) // local file header sig
		append_le16(&out, 20)         // version needed
		append_le16(&out, 0)          // flags
		append_le16(&out, 0)          // method: stored
		append_le16(&out, 0)          // mod time
		append_le16(&out, 0)          // mod date
		append_le32(&out, 0)          // crc32 (unchecked by reader)
		append_le32(&out, u32(len(f.data)))
		append_le32(&out, u32(len(f.data)))
		append_le16(&out, u16(len(f.name)))
		append_le16(&out, 0)          // extra len
		append(&out, ..transmute([]u8)f.name)
		append(&out, ..f.data)
	}

	cd_off := u32(len(out))
	for f, i in files {
		append_le32(&out, 0x02014b50) // central dir header sig
		append_le16(&out, 20)         // version made by
		append_le16(&out, 20)         // version needed
		append_le16(&out, 0)          // flags
		append_le16(&out, 0)          // method: stored
		append_le16(&out, 0)          // mod time
		append_le16(&out, 0)          // mod date
		append_le32(&out, 0)          // crc32
		append_le32(&out, u32(len(f.data)))
		append_le32(&out, u32(len(f.data)))
		append_le16(&out, u16(len(f.name)))
		append_le16(&out, 0)          // extra len
		append_le16(&out, 0)          // comment len
		append_le16(&out, 0)          // disk start
		append_le16(&out, 0)          // internal attr
		append_le32(&out, 0)          // external attr
		append_le32(&out, offsets[i]) // local header offset
		append(&out, ..transmute([]u8)f.name)
	}
	cd_size := u32(len(out)) - cd_off

	append_le32(&out, 0x06054b50) // EOCD sig
	append_le16(&out, 0)          // disk number
	append_le16(&out, 0)          // cd start disk
	append_le16(&out, u16(len(files)))
	append_le16(&out, u16(len(files)))
	append_le32(&out, cd_size)
	append_le32(&out, cd_off)
	append_le16(&out, 0)          // comment len

	return out[:]
}

@(test)
test_lottie_parse_json_metadata_and_garbage :: proc(t: ^testing.T) {
	anim, err := lottie_parse(svg_bytes(LOTTIE_TEST_MOVING_SQUARE))
	testing.expect(t, err == .None && anim.id != 0 && anim.handle != nil, "valid Lottie JSON parses")
	if err != .None { return }
	defer lottie_destroy(&anim)

	info := lottie_info(&anim)
	testing.expect(t, info.w == 20 && info.h == 20, "intrinsic size read")
	testing.expect(t, info.total_frames == 10, "total frames read")
	testing.expect(t, info.duration_s > 0.9 && info.duration_s < 1.1, "duration read")
	testing.expect(t, info.fps > 9.5 && info.fps < 10.5, "fps computed")

	anim2, err2 := lottie_parse(svg_bytes(LOTTIE_TEST_MOVING_SQUARE))
	testing.expect(t, err2 == .None && anim2.id != anim.id, "unique ids per parse")
	lottie_destroy(&anim2)

	bad, berr := lottie_parse(svg_bytes("not a lottie"))
	testing.expect(t, berr == .Parse_Failed && bad.id == 0 && bad.handle == nil, "garbage rejected")
	empty, eerr := lottie_parse(nil)
	testing.expect(t, eerr == .Parse_Failed, "empty rejected")
	// Gzipped (.tgs) is intentionally not supported.
	tgs_magic := [4]u8{0x1f, 0x8b, 0x08, 0x00}
	_, terr := lottie_parse(tgs_magic[:])
	testing.expect(t, terr == .Parse_Failed, "gzip/.tgs rejected")
}

@(test)
test_lottie_animation_frames_move_and_zero_alloc_raster :: proc(t: ^testing.T) {
	anim, err := lottie_parse(svg_bytes(LOTTIE_TEST_MOVING_SQUARE))
	testing.expect(t, err == .None)
	if err != .None { return }
	defer lottie_destroy(&anim)

	// Pre-allocate pixel buffer and verify zero heap allocations during rasterize_into.
	buf := make([]byte, 20 * 20 * 4)
	defer delete(buf)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	prev_alloc := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer { context.allocator = prev_alloc }

	d0, e0 := lottie_rasterize_into(&anim, 0, 20, 20, buf)
	testing.expect(t, e0 == .None)
	testing.expect(t, lottie_px(d0, 4, 10) == [4]u8{255, 0, 0, 255}, "frame 0 red square at x=4")
	testing.expect(t, lottie_px(d0, 16, 10)[3] == 0, "frame 0 x=16 transparent")

	d9, e9 := lottie_rasterize_into(&anim, 9.9, 20, 20, buf)
	testing.expect(t, e9 == .None)
	testing.expect(t, lottie_px(d9, 16, 10) == [4]u8{255, 0, 0, 255}, "end frame red square moved to x=16")
	testing.expect(t, lottie_px(d9, 4, 10)[3] == 0, "end frame x=4 transparent")

	testing.expect(t, len(track.allocation_map) == 0 && track.total_allocation_count == 0, "zero Odin heap allocations in rasterize_into")
}

@(test)
test_lottie_dotlottie_zip_manifest_and_animation_id :: proc(t: ^testing.T) {
	manifest := `{"version":"1.0","animations":[{"id":"first"},{"id":"second"}]}`
	zip_bytes := build_stored_zip([]Test_Zip_File{
		{name = "manifest.json", data = svg_bytes(manifest)},
		{name = "animations/first.json", data = svg_bytes(LOTTIE_TEST_MOVING_SQUARE)},
		{name = "animations/second.json", data = svg_bytes(LOTTIE_TEST_GREEN_SQUARE)},
	})
	defer delete(zip_bytes)

	// Default picks manifest's first animation ("first" -> red moving square).
	a1, e1 := lottie_parse(zip_bytes)
	testing.expect(t, e1 == .None, "dotLottie default animation parses")
	if e1 != .None { return }
	defer lottie_destroy(&a1)

	d1, r1 := lottie_rasterize(&a1, 0, 20, 20)
	testing.expect(t, r1 == .None)
	if r1 == .None {
		defer delete(d1.pixels)
		testing.expect(t, lottie_px(d1, 4, 10) == [4]u8{255, 0, 0, 255}, "default animation is first (red)")
	}

	// Explicit animation_id selects "second" (green centered square).
	a2, e2 := lottie_parse(zip_bytes, "second")
	testing.expect(t, e2 == .None, "dotLottie explicit animation_id parses")
	if e2 != .None { return }
	defer lottie_destroy(&a2)

	d2, r2 := lottie_rasterize(&a2, 0, 20, 20)
	testing.expect(t, r2 == .None)
	if r2 == .None {
		defer delete(d2.pixels)
		testing.expect(t, lottie_px(d2, 10, 10) == [4]u8{0, 255, 0, 255}, "explicit animation_id is second (green)")
	}

	// Unknown animation_id fails cleanly.
	_, e3 := lottie_parse(zip_bytes, "does_not_exist")
	testing.expect(t, e3 == .Parse_Failed, "missing animation_id rejected")
}

@(test)
test_lottie_frame_for_time :: proc(t: ^testing.T) {
	info := Lottie_Info{w = 20, h = 20, total_frames = 30, duration_s = 1.0, fps = 30}
	testing.expect(t, lottie_frame_for_time(info, 0.0, true) == 0)
	testing.expect(t, lottie_frame_for_time(info, 0.5, true) == 15)
	testing.expect(t, lottie_frame_for_time(info, 1.5, true) == 15, "loop wraps")
	testing.expect(t, lottie_frame_for_time(info, 2.0, false) == 29, "non-loop clamps to last frame")
	testing.expect(t, lottie_frame_for_time(info, -0.5, false) == 0, "non-loop clamps negative to 0")
}

@(test)
test_convert_rgba8_srgb_premul_to_linear_into_parity :: proc(t: ^testing.T) {
	src := [16]u8{
		255, 0, 0, 255,     // opaque red
		0, 255, 0, 255,     // opaque green
		64, 32, 16, 128,    // premultiplied translucent
		0, 0, 0, 0,         // fully transparent
	}
	desc := Tex_Desc{
		format = .Rgba8_Srgb,
		primaries = .Bt709,
		trc = .Srgb,
		premultiplied = true,
		w = 2,
		h = 2,
		pixels = src[:],
	}
	ref, rerr := convert(desc, context.allocator)
	testing.expect(t, rerr == .None)
	defer delete(ref)

	dst := make([]byte, 2 * 2 * 8)
	defer delete(dst)
	cerr := convert_rgba8_srgb_premul_to_linear_into(src[:], dst, 2, 2)
	testing.expect(t, cerr == .None)
	testing.expect(t, len(ref) == len(dst))
	for i in 0..<len(ref) {
		testing.expect(t, ref[i] == dst[i], "byte-exact parity with convert()")
	}
}

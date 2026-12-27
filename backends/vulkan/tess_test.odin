package vk_backend

import "core:math"
import "core:mem"
import "core:testing"
import r "chiib:render"

@(test)
test_path_vert_layout :: proc(tst: ^testing.T) {
	testing.expect(tst, size_of(Path_Vert) == 12)
	testing.expect(tst, offset_of(Path_Vert, pos) == 0)
	testing.expect(tst, offset_of(Path_Vert, cov) == 8)
	testing.expect(tst, size_of(Path_Batch) == 64)
	testing.expect(tst, offset_of(Path_Batch, color) == 0)
	testing.expect(tst, offset_of(Path_Batch, clip0) == 16)
	testing.expect(tst, offset_of(Path_Batch, clip1) == 32)
	testing.expect(tst, offset_of(Path_Batch, ctype) == 48)
	testing.expect(tst, offset_of(Path_Batch, offset) == 52)
	testing.expect(tst, size_of(Path_Draw_Range) == 8)
}

@(test)
test_tess_fill_basics :: proc(tst: ^testing.T) {
	rect := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	tess_fill(&verts, rect, .Nonzero, true)
	testing.expect(tst, len(verts) == 6, "aliased quad is two triangles")
	for v in verts {
		testing.expect(tst, v.cov == 1)
	}
	clear(&verts)
	tess_fill(&verts, rect, .Nonzero, false)
	testing.expect(tst, len(verts) > 6, "analytic fill adds boundary fringes")
	for v in verts {
		testing.expect(tst, v.cov >= 0 && v.cov <= 1)
		testing.expect(tst, v.pos[0] == v.pos[0] && v.pos[1] == v.pos[1])
	}
	clear(&verts)
	tess_fill(&verts, rect[:2], .Nonzero, false)
	testing.expect(tst, len(verts) == 0, "degenerate <3 points emits nothing")
	clear(&verts)
	bowtie := []r.Vec2_Like{{0, 0}, {10, 10}, {10, 0}, {0, 10}}
	tess_fill(&verts, bowtie, .Even_Odd, true)
	testing.expect(tst, len(verts) > 0, "self-intersecting fill emits triangles")
	clear(&verts)
	tess_fill(&verts, bowtie, .Nonzero, true)
	testing.expect(tst, len(verts) > 0, "nonzero self-intersecting fill emits triangles")
}

@(test)
test_tess_fill_shapes_valid :: proc(tst: ^testing.T) {
	rect := []r.Vec2_Like{{0, 0}, {20, 0}, {20, 12}, {0, 12}}
	lshape := []r.Vec2_Like{{0, 0}, {38, 0}, {38, 16}, {16, 16}, {16, 38}, {0, 38}}
	bowtie := []r.Vec2_Like{{0, 0}, {10, 10}, {10, 0}, {0, 10}}
	shapes := [3][]r.Vec2_Like{rect, lshape, bowtie}
	aliased_values := [2]bool{true, false}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	for pts in shapes {
		for rule in r.Path_Fill_Rule {
			for aliased in aliased_values {
				clear(&verts)
				tess_fill(&verts, pts, rule, aliased)
				testing.expect(tst, len(verts) > 0, "shape emits vertices")
				for v in verts {
					testing.expect(tst, v.cov >= 0 && v.cov <= 1, "coverage in range")
					testing.expect(tst, v.pos[0] == v.pos[0] && v.pos[1] == v.pos[1], "no NaN")
				}
			}
		}
	}
}

@(test)
test_tess_stroke_basics :: proc(tst: ^testing.T) {
	line := []r.Vec2_Like{{0, 0}, {20, 0}}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	tess_stroke(&verts, line, false, 2, .Butt, .Miter, true)
	testing.expect(tst, len(verts) == 6, "aliased butt line is one quad")
	clear(&verts)
	tess_stroke(&verts, line, false, 2, .Butt, .Miter, false)
	testing.expect(tst, len(verts) > 6, "analytic stroke emits core + fringes + caps")
	clear(&verts)
	tess_stroke(&verts, line[:1], false, 2, .Butt, .Miter, false)
	testing.expect(tst, len(verts) == 0, "degenerate <2 points emits nothing")
	clear(&verts)
	tess_stroke(&verts, line, false, 0, .Butt, .Miter, false)
	testing.expect(tst, len(verts) == 0, "zero width emits nothing")
	// closed square: 4 segments + 4 joins
	clear(&verts)
	sq := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	tess_stroke(&verts, sq, true, 2, .Butt, .Miter, true)
	testing.expect(tst, len(verts) == 24, "aliased closed square shares miter vertices (4 quads)")
	// sub-pixel stroke keeps the clamped 1 px geometric width
	clear(&verts)
	tess_stroke(&verts, line, false, 0.5, .Butt, .Miter, false)
	testing.expect(tst, len(verts) > 0)
}

@(test)
test_tess_stroke_join_threshold :: proc(tst: ^testing.T) {
	// 28-step smooth arc: gentle per-step turns skip sub-quarter-pixel
	// outer joins, leaving only the 28 segment quads
	steps :: 28
	arc: [steps + 1]r.Vec2_Like
	PI :: f32(3.14159265358979)
	for i in 0..=steps {
		a := 0.2 + f32(i) / f32(steps) * 0.5 * PI
		arc[i] = r.Vec2_Like{math.cos(a) * 200, math.sin(a) * 200}
	}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	tess_stroke(&verts, arc[:], false, 2, .Butt, .Miter, true)
	testing.expect(tst, len(verts) == steps * 6, "smooth arc skips sub-quarter-pixel joins")
	clear(&verts)
	sq := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	tess_stroke(&verts, sq, true, 2, .Butt, .Miter, true)
	testing.expect(tst, len(verts) == 24, "90-degree miter corners share vertices")
}

@(test)
test_tess_fill_aa_ramp_and_concave_horizontal_normal :: proc(tst: ^testing.T) {
	rect := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	tess_fill(&verts, rect, .Nonzero, false)
	min_x, max_x, min_y, max_y: f32 = 1e9, -1e9, 1e9, -1e9
	have_zero, have_one: bool
	for v in verts {
		min_x = min(min_x, v.pos[0])
		max_x = max(max_x, v.pos[0])
		min_y = min(min_y, v.pos[1])
		max_y = max(max_y, v.pos[1])
		if v.cov == 0 { have_zero = true }
		if v.cov == 1 { have_one = true }
	}
	testing.expect(tst, min_x == -0.5 && max_x == 10.5 && min_y == -0.5 && max_y == 10.5, "fill AA ramps span +/-0.5 px around every edge")
	testing.expect(tst, have_zero && have_one, "fill ramp interpolates 1 -> 0 across the 1 px band")

	// concave L: horizontal notch edge y=16 has interior above, so its ramp
	// must fall on the downward/outside side (y 15.5 cov1 -> 16.5 cov0)
	lshape := []r.Vec2_Like{{0, 0}, {38, 0}, {38, 16}, {16, 16}, {16, 38}, {0, 38}}
	clear(&verts)
	tess_fill(&verts, lshape, .Nonzero, false)
	ramp_top, ramp_bottom := false, false
	for v in verts {
		if v.pos[1] == 15.5 && v.cov == 1 && v.pos[0] > 16 && v.pos[0] < 38 { ramp_top = true }
		if v.pos[1] == 16.5 && v.cov == 0 && v.pos[0] > 16 && v.pos[0] < 38 { ramp_bottom = true }
	}
	testing.expect(tst, ramp_top && ramp_bottom, "concave horizontal edge fringe points outward")
}

@(test)
test_tess_stroke_shared_join_area_no_double_blend :: proc(tst: ^testing.T) {
	tri_area :: proc(verts: []Path_Vert) -> f32 {
		area: f32
		for i := 0; i + 2 < len(verts); i += 3 {
			ax := verts[i + 1].pos[0] - verts[i].pos[0]
			ay := verts[i + 1].pos[1] - verts[i].pos[1]
			bx := verts[i + 2].pos[0] - verts[i].pos[0]
			by := verts[i + 2].pos[1] - verts[i].pos[1]
			area += abs(ax * by - ay * bx) * 0.5
		}
		return area
	}
	sq := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	verts: [dynamic]Path_Vert
	defer delete(verts)
	tess_stroke(&verts, sq, true, 2, .Butt, .Miter, true)
	// stroke ring width 2 around 10x10 square: 12^2 - 8^2 = 80
	testing.expectf(tst, math.abs(tri_area(verts[:]) - 80) < 1e-3, "aliased miter stroke area has no overlapped join (got %.3f)", tri_area(verts[:]))
	clear(&verts)
	tess_stroke(&verts, sq, true, 2, .Butt, .Miter, false)
	// analytic AA geometry spans +/-1.5 px: 13^2 - 7^2 = 120
	testing.expectf(tst, math.abs(tri_area(verts[:]) - 120) < 1e-3, "analytic miter stroke area has no overlapped fringes (got %.3f)", tri_area(verts[:]))
}

@(test)
test_tess_steady_state_zero_alloc :: proc(tst: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	sc: Tess_Scratch
	tess_scratch_init(&sc, ta)
	defer tess_scratch_destroy(&sc)
	verts: [dynamic]Path_Vert
	verts.allocator = ta
	defer delete(verts)

	fill := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	line := []r.Vec2_Like{{0, 0}, {5, 3}, {12, 1}, {20, 8}}
	tess_once :: proc(verts: ^[dynamic]Path_Vert, sc: ^Tess_Scratch, fill, line: []r.Vec2_Like) {
		clear(verts)
		tess_fill(verts, fill, .Even_Odd, false, sc)
		tess_stroke(verts, line, false, 2.5, .Round, .Round, false, sc)
	}
	for _ in 0..<3 { tess_once(&verts, &sc, fill, line) }

	before_allocs := track.total_allocation_count
	before_frees := track.total_free_count
	tess_once(&verts, &sc, fill, line)
	testing.expect(tst, track.total_allocation_count == before_allocs, "no allocations after warmup")
	testing.expect(tst, track.total_free_count == before_frees, "no frees after warmup")
}

@(test)
test_tess_cache_hit_identical :: proc(tst: ^testing.T) {
	c: Tess_Cache
	tess_cache_init(&c, context.allocator)
	defer tess_cache_destroy(&c)
	sc: Tess_Scratch
	tess_scratch_init(&sc, context.allocator)
	defer tess_scratch_destroy(&sc)
	a: [dynamic]Path_Vert
	b: [dynamic]Path_Vert
	defer delete(a)
	defer delete(b)

	pts := []r.Vec2_Like{{0, 0}, {20, 0}, {20, 10}, {0, 10}}
	f1, n1 := tess_cache_lookup_or_fill(&c, &sc, pts, .Nonzero, false, 1, &a)
	testing.expect(tst, f1 == 0 && n1 > 0 && c.misses == 1 && c.hits == 0, "cold fill miss")
	f2, n2 := tess_cache_lookup_or_fill(&c, &sc, pts, .Nonzero, false, 2, &b)
	testing.expect(tst, f2 == 0 && n2 == n1 && c.hits == 1 && c.misses == 1, "warm fill hit")
	testing.expect(tst, string(bytes_of(a[:])) == string(bytes_of(b[:])), "fill hit bit-identical")

	clear(&a)
	clear(&b)
	line := []r.Vec2_Like{{0, 0}, {10, 5}, {20, 0}}
	f3, n3 := tess_cache_lookup_or_stroke(&c, &sc, line, false, 2, .Round, .Miter, false, 3, &a)
	testing.expect(tst, f3 == 0 && n3 > 0 && c.misses == 2 && c.hits == 1, "cold stroke miss")
	f4, n4 := tess_cache_lookup_or_stroke(&c, &sc, line, false, 2, .Round, .Miter, false, 4, &b)
	testing.expect(tst, f4 == 0 && n4 == n3 && c.hits == 2 && c.misses == 2, "warm stroke hit")
	testing.expect(tst, string(bytes_of(a[:])) == string(bytes_of(b[:])), "stroke hit bit-identical")
}

@(test)
test_tess_cache_miss_on_any_input :: proc(tst: ^testing.T) {
	c: Tess_Cache
	tess_cache_init(&c, context.allocator)
	defer tess_cache_destroy(&c)
	sc: Tess_Scratch
	tess_scratch_init(&sc, context.allocator)
	defer tess_scratch_destroy(&sc)
	out: [dynamic]Path_Vert
	defer delete(out)

	fill :: proc(c: ^Tess_Cache, sc: ^Tess_Scratch, pts: []r.Vec2_Like, rule: r.Path_Fill_Rule,
		aliased: bool, out: ^[dynamic]Path_Vert) {
		_, _ = tess_cache_lookup_or_fill(c, sc, pts, rule, aliased, 1, out)
	}
	stroke :: proc(c: ^Tess_Cache, sc: ^Tess_Scratch, pts: []r.Vec2_Like, closed: bool, width: f32,
		cap: r.Cap_Style, join: r.Join_Style, aliased: bool, out: ^[dynamic]Path_Vert) {
		_, _ = tess_cache_lookup_or_stroke(c, sc, pts, closed, width, cap, join, aliased, 1, out)
	}

	pts := []r.Vec2_Like{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	pts2 := []r.Vec2_Like{{0, 0}, {12, 0}, {12, 10}, {0, 10}}
	fill(&c, &sc, pts, .Nonzero, false, &out)
	fill(&c, &sc, pts, .Nonzero, false, &out)
	testing.expect(tst, c.hits == 1 && c.misses == 1, "baseline fill hits")
	fill(&c, &sc, pts2, .Nonzero, false, &out)
	fill(&c, &sc, pts, .Even_Odd, false, &out)
	fill(&c, &sc, pts, .Nonzero, true, &out)
	testing.expect(tst, c.hits == 1 && c.misses == 4, "fill input change misses")

	line := []r.Vec2_Like{{0, 0}, {10, 5}, {20, 0}}
	line2 := []r.Vec2_Like{{0, 0}, {12, 5}, {20, 0}}
	stroke(&c, &sc, line, false, 2, .Butt, .Miter, false, &out)
	stroke(&c, &sc, line, false, 2, .Butt, .Miter, false, &out)
	testing.expect(tst, c.hits == 2 && c.misses == 5, "baseline stroke hits")
	stroke(&c, &sc, line2, false, 2, .Butt, .Miter, false, &out)
	stroke(&c, &sc, line, false, 3, .Butt, .Miter, false, &out)
	stroke(&c, &sc, line, false, 2, .Round, .Miter, false, &out)
	stroke(&c, &sc, line, false, 2, .Butt, .Round, false, &out)
	stroke(&c, &sc, line, true, 2, .Butt, .Miter, false, &out)
	stroke(&c, &sc, line, false, 2, .Butt, .Miter, true, &out)
	testing.expect(tst, c.hits == 2 && c.misses == 11, "stroke input change misses")
}

@(private = "file")
cache_test_square :: proc(x: f32) -> [4]r.Vec2_Like {
	return [4]r.Vec2_Like{{x, 0}, {x + 2, 0}, {x + 2, 2}, {x, 2}}
}

@(private = "file")
cache_test_fill_at :: proc(c: ^Tess_Cache, sc: ^Tess_Scratch, x: f32, frame: u64, out: ^[dynamic]Path_Vert) {
	p := cache_test_square(x)
	clear(out)
	_, _ = tess_cache_lookup_or_fill(c, sc, p[:], .Nonzero, true, frame, out)
}

@(test)
test_tess_cache_compaction :: proc(tst: ^testing.T) {
	c: Tess_Cache
	tess_cache_init(&c, context.allocator)
	defer tess_cache_destroy(&c)
	sc: Tess_Scratch
	tess_scratch_init(&sc, context.allocator)
	defer tess_scratch_destroy(&sc)
	out: [dynamic]Path_Vert
	defer delete(out)

	for i in 0..<TESS_CACHE_MAX_ENTRIES {
		cache_test_fill_at(&c, &sc, f32(i) * 4, 1, &out)
	}
	testing.expect(tst, len(c.entries) == TESS_CACHE_MAX_ENTRIES, "frame 1 fills cache")
	testing.expect(tst, c.evictions == 0)

	// frame 2's first path triggers compaction of all frame-1 entries
	p_surv := cache_test_square(1_000_000)
	clear(&out)
	f_s, n_s := tess_cache_lookup_or_fill(&c, &sc, p_surv[:], .Nonzero, true, 2, &out)
	testing.expect(tst, f_s == 0 && n_s > 0)
	testing.expect(tst, c.evictions == TESS_CACHE_MAX_ENTRIES, "stale frame-1 entries evicted")
	testing.expect(tst, len(c.entries) == 1, "current-frame entry retained")
	surv_verts := make([]Path_Vert, len(out), context.allocator)
	defer delete(surv_verts)
	copy(surv_verts, out[:])

	for i in 1..<TESS_CACHE_MAX_ENTRIES {
		cache_test_fill_at(&c, &sc, f32(i) * 4, 2, &out)
	}
	testing.expect(tst, len(c.entries) == TESS_CACHE_MAX_ENTRIES, "frame 2 reaches entry cap")
	testing.expect(tst, c.evictions == TESS_CACHE_MAX_ENTRIES)

	// at cap: compaction keeps all current-frame entries, so the over-cap
	// path bypasses caching but still tessellates into out_verts
	p_over := cache_test_square(2_000_000)
	clear(&out)
	before_misses := c.misses
	f_o, n_o := tess_cache_lookup_or_fill(&c, &sc, p_over[:], .Nonzero, true, 2, &out)
	testing.expect(tst, f_o == 0 && n_o > 0 && c.misses == before_misses + 1, "over-cap path tessellates")
	testing.expect(tst, len(c.entries) == TESS_CACHE_MAX_ENTRIES, "over-cap path not inserted")
	clear(&out)
	_, _ = tess_cache_lookup_or_fill(&c, &sc, p_over[:], .Nonzero, true, 2, &out)
	testing.expect(tst, c.misses == before_misses + 2, "bypassed path misses again")

	// survivor entry still resolves with intact vertices
	clear(&out)
	f_s2, n_s2 := tess_cache_lookup_or_fill(&c, &sc, p_surv[:], .Nonzero, true, 2, &out)
	testing.expect(tst, f_s2 == 0 && n_s2 == u32(len(surv_verts)), "survivor entry hit")
	testing.expect(tst, string(bytes_of(out[:])) == string(bytes_of(surv_verts)), "survivor vertices intact")
}

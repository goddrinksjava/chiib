package hot

import "core:mem"
import "core:testing"

@(test)
test_migrate_struct_fields_defaults_and_pointers :: proc(tst: ^testing.T) {
	dummy_fn :: proc() {}
	Old_State :: struct {
		count:   i32,
		ratio:   f32,
		removed: i32,
		cb:      proc(),
		ptr:     ^i32,
	}
	New_State :: struct {
		ratio:     f64, // widened
		count:     i64, // reordered + widened
		added_def: i32, // new field with non-zero default
		cb:        proc(),
		ptr:       ^i32,
	}

	x: i32 = 42
	old := Old_State{count = 17, ratio = 0.5, removed = 99, cb = dummy_fn, ptr = &x}
	dst := New_State{added_def = 777}
	stats: Migrate_Stats
	migrate_value(&dst, type_info_of(New_State), &old, type_info_of(Old_State), context.allocator, &stats)

	testing.expect_value(tst, dst.count, i64(17))
	testing.expect_value(tst, dst.ratio, f64(0.5))
	testing.expect_value(tst, dst.added_def, i32(777))
	testing.expect(tst, dst.cb == nil, "proc pointer reset to nil")
	testing.expect(tst, dst.ptr == nil, "raw pointer reset to nil")
	testing.expect(tst, stats.fields_reset >= 2, "reset pointers counted")
}

@(test)
test_migrate_enum_union_and_array :: proc(tst: ^testing.T) {
	Old_Mode :: enum u8 { Alpha, Beta, Deleted }
	New_Mode :: enum u8 { Beta, Gamma, Alpha }

	Tag_A :: struct { v: i32 }
	Tag_B :: struct { w: f32 }
	Old_U :: union { Tag_A, Tag_B }
	New_U :: union { Tag_B, Tag_A } // tag indices swapped

	Old_S :: struct {
		m_ok:  Old_Mode,
		m_del: Old_Mode,
		u:     Old_U,
		arr:   [3]i32,
	}
	New_S :: struct {
		m_ok:  New_Mode,
		m_del: New_Mode,
		u:     New_U,
		arr:   [5]i32,
	}

	old := Old_S{m_ok = .Alpha, m_del = .Deleted, u = Tag_A{v = 123}, arr = {1, 2, 3}}
	dst := New_S{m_del = .Gamma, arr = {9, 9, 9, 9, 9}}
	stats: Migrate_Stats
	migrate_value(&dst, type_info_of(New_S), &old, type_info_of(Old_S), context.allocator, &stats)

	testing.expect_value(tst, dst.m_ok, New_Mode.Alpha)
	testing.expect_value(tst, dst.m_del, New_Mode.Gamma)
	ta, ok := dst.u.(Tag_A)
	testing.expect(tst, ok, "union matched by variant name across tag swap")
	testing.expect_value(tst, ta.v, i32(123))
	testing.expect_value(tst, dst.arr, [5]i32{1, 2, 3, 9, 9})
}

@(test)
test_migrate_dynamic_array_and_map_zero_leaks :: proc(tst: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	Old_Item :: struct { id: i32, score: f32 }
	New_Item :: struct { id: i32, score: f64, label: i32 }

	Old_Box :: struct {
		items: [dynamic]Old_Item,
		tbl:   map[i32]Old_Item,
	}
	New_Box :: struct {
		items: [dynamic]New_Item,
		tbl:   map[i32]New_Item,
	}

	old := Old_Box{
		items = make([dynamic]Old_Item, alloc),
		tbl   = make(map[i32]Old_Item, 8, alloc),
	}
	append(&old.items, Old_Item{id = 1, score = 1.5}, Old_Item{id = 2, score = 2.5})
	old.tbl[10] = Old_Item{id = 10, score = 3.25}
	old.tbl[20] = Old_Item{id = 20, score = 4.75}

	dst: New_Box
	stats: Migrate_Stats
	migrate_value(&dst, type_info_of(New_Box), &old, type_info_of(Old_Box), alloc, &stats)
	defer delete(dst.items)
	defer delete(dst.tbl)

	testing.expect_value(tst, len(dst.items), 2)
	testing.expect_value(tst, dst.items[0].id, i32(1))
	testing.expect_value(tst, dst.items[0].score, f64(1.5))
	testing.expect_value(tst, dst.items[1].id, i32(2))
	testing.expect_value(tst, dst.items[1].score, f64(2.5))

	testing.expect_value(tst, len(dst.tbl), 2)
	v10, ok10 := dst.tbl[10]
	v20, ok20 := dst.tbl[20]
	testing.expect(tst, ok10 && v10.id == 10 && v10.score == 3.25, "map entry 10 migrated")
	testing.expect(tst, ok20 && v20.id == 20 && v20.score == 4.75, "map entry 20 migrated")

	delete(dst.items)
	dst.items = nil
	delete(dst.tbl)
	dst.tbl = nil
	testing.expect_value(tst, len(track.allocation_map), 0)
}

@(test)
test_migrate_rebinds_allocator_fields :: proc(tst: ^testing.T) {
	With_Alloc :: struct {
		alloc: mem.Allocator,
		val:   i32,
	}
	src := With_Alloc{alloc = context.temp_allocator, val = 99}
	dst: With_Alloc
	stats: Migrate_Stats
	migrate_value(&dst, type_info_of(With_Alloc), &src, type_info_of(With_Alloc), context.allocator, &stats)
	testing.expect_value(tst, dst.val, i32(99))
	testing.expect(tst, dst.alloc.procedure == context.allocator.procedure, "mem.Allocator rebound to host_alloc")
	testing.expect_value(tst, stats.fields_reset, u32(0))
}

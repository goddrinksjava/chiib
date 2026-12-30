package image_loader

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import img "chiib:images"
import ui "chiib:ui"

// 2x2 valid RGBA QOI image (42 bytes, zero external fixture dependency).
@(private = "file")
TINY_QOI := [?]u8{
	'q', 'o', 'i', 'f',
	0, 0, 0, 2, // width = 2
	0, 0, 0, 2, // height = 2
	4, 0,       // RGBA, sRGB
	0xFF, 255, 0, 0, 255,
	0xFF, 0, 255, 0, 255,
	0xFF, 0, 0, 255, 255,
	0xFF, 255, 255, 255, 255,
	0, 0, 0, 0, 0, 0, 0, 1,
}

@(private = "file")
Mock_Registry :: struct {
	next_idx:   u32,
	uploaded:   int,
	freed:      int,
	last_freed: ui.Texture_Id,
}

@(private = "file")
mock_upload :: proc(desc: img.Tex_Desc, user: rawptr) -> (ui.Texture_Id, img.Tex_Error) {
	reg := cast(^Mock_Registry)user
	reg.next_idx += 1
	reg.uploaded += 1
	return {idx = reg.next_idx, gen = 1}, .None
}

@(private = "file")
mock_free :: proc(id: ui.Texture_Id, user: rawptr) {
	reg := cast(^Mock_Registry)user
	reg.freed += 1
	reg.last_freed = id
}

@(private = "file")
Mock_Env :: struct {
	mu:       sync.Mutex,
	fetches:  int,
	delay_ms: int,
	disk:     map[string][]u8,
	threads:  [dynamic]^thread.Thread,
}

@(private = "file")
mock_env_destroy :: proc(env: ^Mock_Env) {
	for thr in env.threads {
		thread.join(thr)
		thread.destroy(thr)
	}
	delete(env.threads)
	for k, v in env.disk {
		delete(k)
		delete(v)
	}
	delete(env.disk)
}

@(private = "file")
Test_Run :: struct {
	fn:        proc(user: rawptr),
	user:      rawptr,
	allocator: mem.Allocator,
}

@(private = "file")
mock_enqueue :: proc(_: string, fn: proc(user: rawptr), job_user: rawptr, user: rawptr) -> bool {
	env := cast(^Mock_Env)user
	alloc := context.allocator
	tr := new(Test_Run, alloc)
	tr.fn = fn
	tr.user = job_user
	tr.allocator = alloc
	thr := thread.create(proc(t: ^thread.Thread) {
		r := cast(^Test_Run)t.data
		context.allocator = r.allocator
		r.fn(r.user)
		free(r, r.allocator)
	})
	thr.data = tr
	sync.mutex_lock(&env.mu)
	append(&env.threads, thr)
	sync.mutex_unlock(&env.mu)
	thread.start(thr)
	return true
}

@(private = "file")
mock_fetch :: proc(uri: string, allocator: mem.Allocator, user: rawptr) -> ([]u8, Load_Error) {
	env := cast(^Mock_Env)user
	sync.atomic_add(&env.fetches, 1)
	if env.delay_ms > 0 {
		time.sleep(time.Duration(env.delay_ms) * time.Millisecond)
	}
	if strings.contains(uri, "missing") {
		return nil, .HTTP_Status
	}
	if strings.contains(uri, "corrupt") {
		bad := make([]u8, 5, allocator)
		copy(bad, "hello")
		return bad, .None
	}
	out := make([]u8, len(TINY_QOI), allocator)
	copy(out, TINY_QOI[:])
	return out, .None
}

@(private = "file")
mock_disk_read :: proc(key: string, allocator: mem.Allocator, user: rawptr) -> ([]u8, bool) {
	env := cast(^Mock_Env)user
	sync.mutex_lock(&env.mu)
	defer sync.mutex_unlock(&env.mu)
	v, ok := env.disk[key]
	if !ok { return nil, false }
	out := make([]u8, len(v), allocator)
	copy(out, v)
	return out, true
}

@(private = "file")
mock_disk_write :: proc(key: string, data: []u8, user: rawptr) {
	env := cast(^Mock_Env)user
	sync.mutex_lock(&env.mu)
	defer sync.mutex_unlock(&env.mu)
	if old, ok := env.disk[key]; ok {
		delete(old)
	}
	cp := make([]u8, len(data))
	copy(cp, data)
	env.disk[strings.clone(key)] = cp
}

@(private = "file")
wait_for_upload :: proc(l: ^Loader, url: string, timeout_ms := 2000) -> Image_Result {
	deadline := time.tick_now()
	for time.duration_milliseconds(time.tick_since(deadline)) < f64(timeout_ms) {
		_ = loader_pump(l)
		res := loader_get(l, url)
		if res.status == .Ready || res.status == .Failed {
			return res
		}
		time.sleep(2 * time.Millisecond)
	}
	return loader_get(l, url)
}

@(test)
test_loader_dedup_wake_zero_alloc_and_scope :: proc(t: ^testing.T) {
	env: Mock_Env
	defer mock_env_destroy(&env)

	wakes: int = 0
	wake_cb :: proc(user: rawptr) { sync.atomic_add(cast(^int)user, 1) }

	reg: Mock_Registry
	l: Loader
	loader_init(&l, {
		fetch        = mock_fetch,
		fetch_user   = &env,
		enqueue      = mock_enqueue,
		enqueue_user = &env,
		wake         = wake_cb,
		wake_user    = &wakes,
		upload       = mock_upload,
		free_tex     = mock_free,
		upload_user  = &reg,
	})
	defer loader_destroy(&l)

	url := "mem://photo.qoi"
	for _ in 0..<5 {
		r := loader_get(&l, url)
		testing.expect_value(t, r.status, Image_Status.Loading)
	}

	res := wait_for_upload(&l, url)
	testing.expect_value(t, res.status, Image_Status.Ready)
	testing.expect_value(t, res.w, i32(2))
	testing.expect_value(t, res.h, i32(2))
	testing.expect_value(t, reg.uploaded, 1)
	testing.expect_value(t, sync.atomic_load(&env.fetches), 1)
	testing.expect(t, sync.atomic_load(&wakes) >= 1, "wake hook must fire on completion")

	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	fb_ready := false
	ui.begin_frame(&ctx, {200, 200}, 1, 100)
	if r, fb := async_image_scope(&ctx, &l, {key = ui.key_from(0, "img"), width = ui.fixed(64), height = ui.fixed(64)}, url); fb {
		fb_ready = true
	} else {
		testing.expect_value(t, r.status, Image_Status.Ready)
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, !fb_ready, "fallback skipped when Ready")

	// Steady-state cache hit allocates 0 bytes.
	ta: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ta, context.allocator)
	defer mem.tracking_allocator_destroy(&ta)
	old_alloc := context.allocator
	context.allocator = mem.tracking_allocator(&ta)
	for _ in 0..<10 {
		hit := loader_get(&l, url)
		testing.expect_value(t, hit.status, Image_Status.Ready)
	}
	context.allocator = old_alloc
	testing.expect_value(t, ta.total_allocation_count, 0)
}

@(test)
test_loader_disk_cache_lru_cancel_and_errors :: proc(t: ^testing.T) {
	env: Mock_Env
	defer mock_env_destroy(&env)

	// 1. Disk cache hit avoids fetch on second loader.
	reg1: Mock_Registry
	l1: Loader
	loader_init(&l1, {
		fetch        = mock_fetch,
		fetch_user   = &env,
		enqueue      = mock_enqueue,
		enqueue_user = &env,
		disk_read    = mock_disk_read,
		disk_write   = mock_disk_write,
		disk_user    = &env,
		upload       = mock_upload,
		free_tex     = mock_free,
		upload_user  = &reg1,
	})
	testing.expect_value(t, wait_for_upload(&l1, "mem://cached.qoi").status, Image_Status.Ready)
	testing.expect_value(t, sync.atomic_load(&env.fetches), 1)
	loader_destroy(&l1)

	reg2: Mock_Registry
	l2: Loader
	loader_init(&l2, {
		fetch            = mock_fetch,
		fetch_user       = &env,
		enqueue          = mock_enqueue,
		enqueue_user     = &env,
		disk_read        = mock_disk_read,
		disk_write       = mock_disk_write,
		disk_user        = &env,
		upload           = mock_upload,
		free_tex         = mock_free,
		upload_user      = &reg2,
		max_memory_bytes = 24, // 2x2 RGBA = 16 bytes -> 2nd image evicts 1st
	})
	defer loader_destroy(&l2)

	r_disk := wait_for_upload(&l2, "mem://cached.qoi")
	testing.expect_value(t, r_disk.status, Image_Status.Ready)
	testing.expect_value(t, sync.atomic_load(&env.fetches), 1) // served from disk!
	testing.expect_value(t, loader_stats(&l2).disk_hits, u64(1))

	// 2. LRU eviction frees 1st texture when 2nd uploads on a later frame.
	_ = loader_pump(&l2)
	r_b := wait_for_upload(&l2, "mem://other.qoi")
	testing.expect_value(t, r_b.status, Image_Status.Ready)
	testing.expect_value(t, reg2.freed, 1)
	testing.expect_value(t, reg2.last_freed, r_disk.tex)

	// 3. Error classification.
	rm := wait_for_upload(&l2, "mem://missing")
	testing.expect_value(t, rm.status, Image_Status.Failed)
	testing.expect_value(t, rm.err, Load_Error.HTTP_Status)

	rb := wait_for_upload(&l2, "mem://corrupt")
	testing.expect_value(t, rb.status, Image_Status.Failed)
	testing.expect_value(t, rb.err, Load_Error.Decode_Failed)

	// 4. Cancellation discards in-flight decode.
	env.delay_ms = 30
	prev_up := reg2.uploaded
	_ = loader_get(&l2, "mem://slow.qoi")
	loader_cancel(&l2, "mem://slow.qoi")
	time.sleep(70 * time.Millisecond)
	_ = loader_pump(&l2)
	testing.expect_value(t, reg2.uploaded, prev_up)
}

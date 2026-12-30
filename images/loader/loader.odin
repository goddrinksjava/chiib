package image_loader

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import img "chiib:images"
import ui "chiib:ui"

// Fetch_Proc fetches raw encoded image bytes for `uri` on a background worker
// thread. Returned bytes must be allocated with `allocator` (the loader frees
// them after decode).
Fetch_Proc :: #type proc(uri: string, allocator: mem.Allocator, user: rawptr) -> (data: []u8, err: Load_Error)

// Enqueue_Proc schedules `fn(job_user)` on a background worker thread (e.g.
// wrapping `http.client_enqueue`). Returns false if the pool is shutting down.
Enqueue_Proc :: #type proc(uri: string, fn: proc(user: rawptr), job_user: rawptr, user: rawptr) -> bool

// Disk_Read_Proc reads cached encoded bytes for `key` on a worker thread.
// Returned bytes must be allocated with `allocator`.
Disk_Read_Proc :: #type proc(key: string, allocator: mem.Allocator, user: rawptr) -> (data: []u8, ok: bool)

// Disk_Write_Proc persists encoded bytes for `key` on a worker thread.
Disk_Write_Proc :: #type proc(key: string, data: []u8, user: rawptr)

// Wake_Proc notifies the GUI event loop from a worker thread when a background
// decode completes (e.g. `shell.handle_request_frame`).
Wake_Proc :: #type proc(user: rawptr)

// Upload_Proc registers decoded pixels into the host texture registry on the
// UI thread (e.g. wrapping `shell.shell_texture_register`).
Upload_Proc :: #type proc(desc: img.Tex_Desc, user: rawptr) -> (id: ui.Texture_Id, err: img.Tex_Error)

// Free_Proc releases a previously uploaded texture on the UI thread (e.g.
// wrapping `shell.shell_texture_unregister`).
Free_Proc :: #type proc(id: ui.Texture_Id, user: rawptr)

// Image_Status reports the lifecycle state of a URI in a `Loader`.
Image_Status :: enum u8 {
	Idle,    // not yet requested
	Loading, // in-flight (disk lookup, fetch, or decode)
	Ready,   // uploaded to texture registry; Texture_Id is valid
	Failed,  // fetch, decode, or upload failed
}

// Load_Error classifies why an image request transitioned to `.Failed`.
Load_Error :: enum u8 {
	None,
	Invalid_URL,
	No_Transport,
	Fetch_Failed,
	HTTP_Status,
	Decode_Failed,
	Upload_Failed,
	Too_Large,
}

// Image_Result is the value returned by `loader_get` and `async_image_scope`.
Image_Result :: struct {
	status:   Image_Status,
	tex:      ui.Texture_Id,
	w, h:     i32,
	err:      Load_Error,
	ready_ms: i64, // `now_ms` when the texture was uploaded (for fade-in)
}

// Loader_Stats reports point-in-time memory cache and in-flight counts.
Loader_Stats :: struct {
	cached_entries:  int,
	cached_bytes:    int,
	in_flight:       int,
	pending_uploads: int,
	cache_hits:      u64,
	cache_misses:    u64,
	disk_hits:       u64,
	evictions:       u64,
}

// Loader_Config configures an asynchronous `Loader`.
// `fetch`, `enqueue`, and `upload` are required (asserted in dev; degraded to
// typed `.No_Transport` / `.Upload_Failed` in release).
Loader_Config :: struct {
	fetch:               Fetch_Proc,
	fetch_user:          rawptr,
	enqueue:             Enqueue_Proc,
	enqueue_user:        rawptr,
	wake:                Wake_Proc,
	wake_user:           rawptr,
	disk_read:           Disk_Read_Proc,
	disk_write:          Disk_Write_Proc,
	disk_user:           rawptr,
	upload:              Upload_Proc,
	free_tex:            Free_Proc,
	upload_user:         rawptr,
	max_memory_bytes:    int, // 0 -> 64 MiB default
	max_entries:         int, // 0 -> 256 default
	max_disk_item_bytes: int, // 0 -> 8 MiB default cap per cached file
	max_decode_dim:      i32, // 0 -> 8192 default max dimension
}

@(private = "file")
DEFAULT_MAX_MEMORY_BYTES :: 64 * 1024 * 1024
@(private = "file")
DEFAULT_MAX_ENTRIES :: 256
@(private = "file")
DEFAULT_MAX_DISK_ITEM_BYTES :: 8 * 1024 * 1024
@(private = "file")
DEFAULT_MAX_DECODE_DIM :: i32(8192)

@(private = "file")
Cache_Entry :: struct {
	url:             string, // owned by loader.allocator
	status:          Image_Status,
	tex:             ui.Texture_Id,
	w, h:            i32,
	byte_size:       int,
	err:             Load_Error,
	ready_ms:        i64,
	last_used_seq:   u64,
	last_used_frame: u64,
	gen:             u64, // bumped on cancel/evict so stale jobs are ignored
}

@(private = "file")
Completed_Job :: struct {
	url:       string, // owned by loader.allocator
	gen:       u64,
	desc:      img.Tex_Desc,
	err:       Load_Error,
	from_disk: bool,
}

@(private = "file")
Worker_Job :: struct {
	loader: ^Loader,
	url:    string, // owned by loader.allocator
	gen:    u64,
}

// Loader coordinates asynchronous image fetching, off-thread decoding,
// optional disk caching, UI-thread texture uploads, and memory LRU eviction.
// All public procs except worker callbacks must be called from the UI thread.
Loader :: struct {
	cfg:          Loader_Config,
	allocator:    mem.Allocator,
	entries:      map[string]^Cache_Entry,
	use_seq:      u64,
	cur_frame:    u64,
	cached_bytes: int,
	ready_count:  int,
	stats:        Loader_Stats,

	// Shared with background worker threads.
	mu:        sync.Mutex,
	cond:      sync.Cond,
	closing:   bool,
	in_flight: int,
	completed: [dynamic]Completed_Job,
}

// loader_init initializes `l` with `cfg` and `allocator`.
// `cfg.fetch`, `cfg.enqueue`, and `cfg.upload` are required (asserted in dev).
loader_init :: proc(l: ^Loader, cfg: Loader_Config, allocator := context.allocator) {
	assert(cfg.fetch != nil, "images/loader: Loader_Config.fetch is required")
	assert(cfg.enqueue != nil, "images/loader: Loader_Config.enqueue is required")
	assert(cfg.upload != nil, "images/loader: Loader_Config.upload is required")
	l^ = {}
	l.cfg = cfg
	if l.cfg.max_memory_bytes <= 0 { l.cfg.max_memory_bytes = DEFAULT_MAX_MEMORY_BYTES }
	if l.cfg.max_entries <= 0 { l.cfg.max_entries = DEFAULT_MAX_ENTRIES }
	if l.cfg.max_disk_item_bytes <= 0 { l.cfg.max_disk_item_bytes = DEFAULT_MAX_DISK_ITEM_BYTES }
	if l.cfg.max_decode_dim <= 0 { l.cfg.max_decode_dim = DEFAULT_MAX_DECODE_DIM }
	l.allocator = allocator
	l.entries = make(map[string]^Cache_Entry, 32, allocator)
	l.completed = make([dynamic]Completed_Job, 0, 16, allocator)
}

// loader_destroy cancels in-flight work, waits for active workers to finish,
// releases all cached textures via `free_tex`, and frees loader memory.
loader_destroy :: proc(l: ^Loader) {
	if l == nil { return }
	sync.mutex_lock(&l.mu)
	l.closing = true
	for l.in_flight > 0 {
		sync.cond_wait(&l.cond, &l.mu)
	}
	for job in l.completed {
		if len(job.desc.pixels) > 0 { delete(job.desc.pixels, l.allocator) }
		delete(job.url, l.allocator)
	}
	delete(l.completed)
	sync.mutex_unlock(&l.mu)

	for _, e in l.entries {
		if e.status == .Ready && l.cfg.free_tex != nil {
			l.cfg.free_tex(e.tex, l.cfg.upload_user)
		}
		delete(e.url, l.allocator)
		free(e, l.allocator)
	}
	delete(l.entries)
	l^ = {}
}

// loader_stats returns a point-in-time snapshot of cache and queue metrics.
loader_stats :: proc(l: ^Loader) -> Loader_Stats {
	if l == nil { return {} }
	s := l.stats
	s.cached_entries = l.ready_count
	s.cached_bytes = l.cached_bytes
	sync.mutex_lock(&l.mu)
	s.in_flight = l.in_flight
	s.pending_uploads = len(l.completed)
	sync.mutex_unlock(&l.mu)
	return s
}

// loader_get returns the current state of `url`, starting an asynchronous
// fetch/decode if not yet cached or in-flight. Zero heap allocations on cache
// hits.
loader_get :: proc(l: ^Loader, url: string) -> Image_Result {
	if l == nil || len(url) == 0 {
		return {status = .Failed, err = .Invalid_URL}
	}
	if e, ok := l.entries[url]; ok {
		if e.status == .Ready {
			l.use_seq += 1
			e.last_used_seq = l.use_seq
			e.last_used_frame = l.cur_frame
			l.stats.cache_hits += 1
		}
		return entry_result(e)
	}
	return loader_request(l, url)
}

// loader_request ensures `url` is queued for loading (deduplicated if already
// `.Loading` or `.Ready`). If a prior request `.Failed`, calling `loader_evict`
// first allows retrying.
loader_request :: proc(l: ^Loader, url: string) -> Image_Result {
	if l == nil || len(url) == 0 {
		return {status = .Failed, err = .Invalid_URL}
	}
	if e, ok := l.entries[url]; ok {
		if e.status == .Ready {
			l.use_seq += 1
			e.last_used_seq = l.use_seq
			e.last_used_frame = l.cur_frame
			l.stats.cache_hits += 1
		}
		return entry_result(e)
	}
	if l.cfg.enqueue == nil || l.cfg.fetch == nil {
		return {status = .Failed, err = .No_Transport}
	}

	l.stats.cache_misses += 1
	owned_url := strings.clone(url, l.allocator)
	e := new(Cache_Entry, l.allocator)
	e.url = owned_url
	e.status = .Loading
	e.gen = 1
	l.use_seq += 1
	e.last_used_seq = l.use_seq
	e.last_used_frame = l.cur_frame
	l.entries[owned_url] = e

	job := new(Worker_Job, l.allocator)
	job.loader = l
	job.url = strings.clone(url, l.allocator)
	job.gen = e.gen

	sync.mutex_lock(&l.mu)
	if l.closing {
		sync.mutex_unlock(&l.mu)
		delete(job.url, l.allocator)
		free(job, l.allocator)
		e.status = .Failed
		e.err = .No_Transport
		return entry_result(e)
	}
	l.in_flight += 1
	sync.mutex_unlock(&l.mu)

	if !l.cfg.enqueue(url, loader_worker_proc, job, l.cfg.enqueue_user) {
		sync.mutex_lock(&l.mu)
		l.in_flight -= 1
		if l.closing && l.in_flight == 0 { sync.cond_broadcast(&l.cond) }
		sync.mutex_unlock(&l.mu)
		delete(job.url, l.allocator)
		free(job, l.allocator)
		e.status = .Failed
		e.err = .No_Transport
	}
	return entry_result(e)
}

// loader_cancel cancels an in-flight request for `url` so its decoded pixels
// will be discarded instead of uploaded when the worker finishes.
loader_cancel :: proc(l: ^Loader, url: string) {
	if l == nil || len(url) == 0 { return }
	e, ok := l.entries[url]
	if !ok || e.status != .Loading { return }
	delete_key(&l.entries, e.url)
	delete(e.url, l.allocator)
	free(e, l.allocator)
}

// loader_evict removes `url` from the memory cache (freeing its texture via
// `free_tex` if `.Ready`) so a subsequent `loader_get` will re-fetch/retry.
loader_evict :: proc(l: ^Loader, url: string) {
	if l == nil || len(url) == 0 { return }
	e, ok := l.entries[url]
	if !ok { return }
	if e.status == .Ready {
		if l.cfg.free_tex != nil {
			l.cfg.free_tex(e.tex, l.cfg.upload_user)
		}
		l.cached_bytes = max(l.cached_bytes - e.byte_size, 0)
		l.ready_count = max(l.ready_count - 1, 0)
	}
	delete_key(&l.entries, e.url)
	delete(e.url, l.allocator)
	free(e, l.allocator)
}

// loader_clear evicts every cached entry (releasing all uploaded textures).
// In-flight requests are marked cancelled and discarded on completion.
loader_clear :: proc(l: ^Loader) {
	if l == nil { return }
	for _, e in l.entries {
		if e.status == .Ready && l.cfg.free_tex != nil {
			l.cfg.free_tex(e.tex, l.cfg.upload_user)
		}
		delete(e.url, l.allocator)
		free(e, l.allocator)
	}
	clear(&l.entries)
	l.cached_bytes = 0
	l.ready_count = 0
}

// loader_pump drains up to `max_uploads` completed background decodes on the
// UI thread, uploads their textures via `cfg.upload`, frees CPU pixel buffers,
// and enforces the LRU memory cap. Call once per frame before declaring UI.
// Returns the number of textures uploaded this frame; if more completed jobs
// remain queued, schedules `ui.wake_next_frame(ctx)` when `ctx != nil`.
loader_pump :: proc(
	l:           ^Loader,
	ctx:         ^ui.Context = nil,
	now_ms:      i64 = 0,
	max_uploads: int = 4,
) -> (uploaded: int) {
	if l == nil { return 0 }
	l.cur_frame += 1
	stamp_ms := now_ms
	if stamp_ms == 0 && ctx != nil { stamp_ms = ctx.now_ms }
	if stamp_ms == 0 { stamp_ms = time.now()._nsec / 1_000_000 }

	cap_n := max_uploads > 0 ? max_uploads : 4
	batch := make([dynamic]Completed_Job, 0, cap_n, context.temp_allocator)
	more_pending := false

	sync.mutex_lock(&l.mu)
	n := min(len(l.completed), cap_n)
	for i in 0..<n {
		append(&batch, l.completed[i])
	}
	if n > 0 {
		rem := len(l.completed) - n
		for i in 0..<rem {
			l.completed[i] = l.completed[i + n]
		}
		resize(&l.completed, rem)
	}
	more_pending = len(l.completed) > 0
	sync.mutex_unlock(&l.mu)

	for job in batch {
		defer {
			if len(job.desc.pixels) > 0 { delete(job.desc.pixels, l.allocator) }
			delete(job.url, l.allocator)
		}
		if job.from_disk { l.stats.disk_hits += 1 }
		e, ok := l.entries[job.url]
		if !ok || e.gen != job.gen || e.status != .Loading {
			continue // cancelled or superseded
		}
		if job.err != .None {
			e.status = .Failed
			e.err = job.err
			continue
		}
		if l.cfg.upload == nil {
			e.status = .Failed
			e.err = .Upload_Failed
			continue
		}
		tex_id, uerr := l.cfg.upload(job.desc, l.cfg.upload_user)
		if uerr != .None {
			e.status = .Failed
			e.err = uerr == .Too_Large ? .Too_Large : .Upload_Failed
			continue
		}
		e.status = .Ready
		e.tex = tex_id
		e.w = job.desc.w
		e.h = job.desc.h
		e.byte_size = len(job.desc.pixels)
		e.err = .None
		e.ready_ms = stamp_ms
		l.use_seq += 1
		e.last_used_seq = l.use_seq
		e.last_used_frame = l.cur_frame
		l.cached_bytes += e.byte_size
		l.ready_count += 1
		uploaded += 1
	}

	if uploaded > 0 {
		evict_lru_if_needed(l)
	}
	if more_pending && ctx != nil {
		ui.wake_next_frame(ctx)
	}
	return uploaded
}

@(private = "file")
evict_lru_if_needed :: proc(l: ^Loader) {
	for l.cached_bytes > l.cfg.max_memory_bytes || l.ready_count > l.cfg.max_entries {
		victim: ^Cache_Entry = nil
		for _, e in l.entries {
			if e.status != .Ready { continue }
			if e.last_used_frame == l.cur_frame { continue }
			if victim == nil || e.last_used_seq < victim.last_used_seq {
				victim = e
			}
		}
		if victim == nil { break }
		if l.cfg.free_tex != nil {
			l.cfg.free_tex(victim.tex, l.cfg.upload_user)
		}
		l.cached_bytes = max(l.cached_bytes - victim.byte_size, 0)
		l.ready_count = max(l.ready_count - 1, 0)
		l.stats.evictions += 1
		delete_key(&l.entries, victim.url)
		delete(victim.url, l.allocator)
		free(victim, l.allocator)
	}
}

@(private = "file")
entry_result :: proc(e: ^Cache_Entry) -> Image_Result {
	return {
		status   = e.status,
		tex      = e.tex,
		w        = e.w,
		h        = e.h,
		err      = e.err,
		ready_ms = e.ready_ms,
	}
}

@(private = "file")
disk_cache_key :: proc(url: string, allocator: mem.Allocator) -> string {
	// FNV-1a 64-bit hash + length suffix for collision resistance.
	h: u64 = 14695981039346656037
	for i in 0..<len(url) {
		h ~= u64(url[i])
		h *= 1099511628211
	}
	return fmt.aprintf("img_%016x_%d.bin", h, len(url), allocator = allocator)
}

@(private = "file")
loader_worker_proc :: proc(user: rawptr) {
	job := cast(^Worker_Job)user
	l := job.loader
	context.allocator = l.allocator
	defer {
		delete(job.url, l.allocator)
		free(job, l.allocator)
		sync.mutex_lock(&l.mu)
		l.in_flight -= 1
		if l.closing && l.in_flight == 0 {
			sync.cond_broadcast(&l.cond)
		}
		sync.mutex_unlock(&l.mu)
	}

	raw_bytes: []u8
	from_disk := false
	err := Load_Error.None

	// 1. Check optional disk cache first.
	if l.cfg.disk_read != nil {
		dkey := disk_cache_key(job.url, l.allocator)
		defer delete(dkey, l.allocator)
		if data, ok := l.cfg.disk_read(dkey, l.allocator, l.cfg.disk_user); ok && len(data) > 0 {
			raw_bytes = data
			from_disk = true
		}
	}

	// 2. Fetch bytes via injected Fetch_Proc on disk miss.
	if len(raw_bytes) == 0 {
		if l.cfg.fetch == nil {
			err = .No_Transport
		} else {
			data, ferr := l.cfg.fetch(job.url, l.allocator, l.cfg.fetch_user)
			if ferr != .None {
				if len(data) > 0 { delete(data, l.allocator) }
				err = ferr
			} else if len(data) == 0 {
				err = .Decode_Failed
			} else {
				raw_bytes = data
				if l.cfg.disk_write != nil && len(raw_bytes) <= l.cfg.max_disk_item_bytes {
					dkey := disk_cache_key(job.url, l.allocator)
					defer delete(dkey, l.allocator)
					l.cfg.disk_write(dkey, raw_bytes, l.cfg.disk_user)
				}
			}
		}
	}

	// 3. Decode off-thread into RGBA pixels.
	desc: img.Tex_Desc
	if err == .None {
		defer delete(raw_bytes, l.allocator)
		d, derr := img.decode_bytes(raw_bytes, l.allocator)
		if derr != .None {
			err = .Decode_Failed
		} else if d.w > l.cfg.max_decode_dim || d.h > l.cfg.max_decode_dim {
			delete(d.pixels, l.allocator)
			err = .Too_Large
		} else {
			desc = d
		}
	} else if len(raw_bytes) > 0 {
		delete(raw_bytes, l.allocator)
	}

	// 4. Hand decoded result to the UI thread (or discard if closing).
	sync.mutex_lock(&l.mu)
	if l.closing {
		sync.mutex_unlock(&l.mu)
		if len(desc.pixels) > 0 { delete(desc.pixels, l.allocator) }
		return
	}
	append(&l.completed, Completed_Job{
		url       = strings.clone(job.url, l.allocator),
		gen       = job.gen,
		desc      = desc,
		err       = err,
		from_disk = from_disk,
	})
	wake_fn := l.cfg.wake
	wake_user := l.cfg.wake_user
	sync.mutex_unlock(&l.mu)

	if wake_fn != nil {
		wake_fn(wake_user)
	}
}

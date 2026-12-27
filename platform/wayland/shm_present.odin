package wayland

// Double-buffered wl_shm presenter for the software rendering backend.
// Each window owns a heap-allocated Shm_Presenter (stable address for
// wl_buffer.release listeners). Pools are created from anonymous memfds
// and destroyed immediately after creating the wl_buffer; Wayland keeps
// the shared mapping alive until wl_buffer_destroy.

import "core:sys/linux"
import r "chiib:render"

SHM_FORMAT_ARGB8888 :: u32(0)
SHM_FORMAT_XRGB8888 :: u32(1)

Shm_Slot :: struct {
	buf:      ^wl_buffer,
	data:     [^]u8,
	size:     int,
	w, h:     i32,
	stride:   i32,
	busy:     bool,
	last_seq: u64,
}

Shm_Presenter :: struct {
	slots:     [2]Shm_Slot,
	w, h:      i32,
	opaque:    bool,
	last_slot: int,
}

@(private = "file")
shm_buffer_on_release :: proc "c" (data: rawptr, buffer: ^wl_buffer) {
	_ = buffer
	if data == nil { return }
	slot := cast(^Shm_Slot)data
	slot.busy = false
}

@(private = "file")
shm_buffer_listener := BufferListener{
	release = shm_buffer_on_release,
}

@(private = "file")
shm_slot_destroy :: proc(slot: ^Shm_Slot) {
	if slot.buf != nil {
		wl_buffer_destroy(slot.buf)
		slot.buf = nil
	}
	if slot.data != nil && slot.size > 0 {
		_ = linux.munmap(slot.data, uint(slot.size))
		slot.data = nil
	}
	slot^ = {}
}

@(private = "file")
shm_slot_alloc :: proc(disp: ^Display, slot: ^Shm_Slot, w, h: i32, opaque: bool) -> bool {
	if disp == nil || disp.shm == nil || w <= 0 || h <= 0 { return false }
	stride := w * 4
	size := i64(stride) * i64(h)
	if size <= 0 || size > i64(max(i32)) { return false }
	mem, merr := linux.memfd_create("chiib-shm-frame", {.CLOEXEC})
	if merr != .NONE { return false }
	if linux.ftruncate(mem, size) != .NONE {
		_ = close(i32(mem))
		return false
	}
	mapped, mmap_err := linux.mmap(0, uint(size), {.READ, .WRITE}, {.SHARED}, mem)
	if mmap_err != .NONE || mapped == nil {
		_ = close(i32(mem))
		return false
	}
	pool := wl_shm_create_pool(disp.shm, i32(mem), i32(size))
	_ = close(i32(mem))
	if pool == nil {
		_ = linux.munmap(mapped, uint(size))
		return false
	}
	fmt := SHM_FORMAT_XRGB8888 if opaque else SHM_FORMAT_ARGB8888
	buf := wl_shm_pool_create_buffer(pool, 0, w, h, stride, fmt)
	wl_shm_pool_destroy(pool)
	if buf == nil {
		_ = linux.munmap(mapped, uint(size))
		return false
	}
	slot^ = Shm_Slot{
		buf = buf,
		data = cast([^]u8)mapped,
		size = int(size),
		w = w,
		h = h,
		stride = stride,
		busy = false,
		last_seq = 0,
	}
	wl_proxy_add_listener(slot.buf, &shm_buffer_listener, slot)
	return true
}

shm_presenter_destroy :: proc(p: ^Shm_Presenter) {
	if p == nil { return }
	for i in 0 ..< len(p.slots) {
		shm_slot_destroy(&p.slots[i])
	}
	p.w = 0
	p.h = 0
	p.last_slot = 0
}

shm_presenter_ensure :: proc(p: ^Shm_Presenter, disp: ^Display, w, h: i32, opaque: bool) -> bool {
	if p == nil || disp == nil || disp.shm == nil || w <= 0 || h <= 0 { return false }
	if p.w == w && p.h == h && p.opaque == opaque && p.slots[0].buf != nil && p.slots[1].buf != nil {
		return true
	}
	shm_presenter_destroy(p)
	if !shm_slot_alloc(disp, &p.slots[0], w, h, opaque) {
		shm_presenter_destroy(p)
		return false
	}
	if !shm_slot_alloc(disp, &p.slots[1], w, h, opaque) {
		shm_presenter_destroy(p)
		return false
	}
	p.w = w
	p.h = h
	p.opaque = opaque
	p.last_slot = 0
	return true
}

// shm_presenter_acquire returns an idle SHM slot index for (w, h, opaque).
// Returns (-1, false) if allocation fails or both buffers are still busy
// with the compositor (caller retries once wl_buffer.release arrives).
shm_presenter_acquire :: proc(p: ^Shm_Presenter, disp: ^Display, w, h: i32, opaque: bool) -> (slot_idx: int, ok: bool) {
	if !shm_presenter_ensure(p, disp, w, h, opaque) {
		return -1, false
	}
	// Prefer the non-last slot first so double buffering alternates cleanly.
	first := (p.last_slot + 1) % len(p.slots)
	for off in 0 ..< len(p.slots) {
		idx := (first + off) % len(p.slots)
		if !p.slots[idx].busy {
			return idx, true
		}
	}
	return -1, false
}

// shm_presenter_commit attaches the populated slot buffer, marks damaged
// buffer regions, and commits the Wayland surface.
shm_presenter_commit :: proc(p: ^Shm_Presenter, win: ^Window, slot_idx: int, damage: []r.Dirty_Rect) {
	if p == nil || win == nil || win.surface == nil { return }
	if slot_idx < 0 || slot_idx >= len(p.slots) { return }
	slot := &p.slots[slot_idx]
	if slot.buf == nil { return }
	slot.busy = true
	p.last_slot = slot_idx
	wl_surface_attach(win.surface, slot.buf, 0, 0)
	for dr in damage {
		if dr.w <= 0 || dr.h <= 0 { continue }
		wl_surface_damage_buffer(win.surface, dr.x, dr.y, dr.w, dr.h)
	}
	wl_surface_commit(win.surface)
}

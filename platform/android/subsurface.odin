#+build linux:android
package androidhost

// Android composited subsurfaces via NDK ASurfaceControl +
// ASurfaceTransaction (API 29-34), dynamically bound from libandroid.so.
// Supports Underlay/Overlay z-order, logical geometry with parent
// pre-rotation compensation, visibility, and zero-copy AHardwareBuffer
// presentation with acquire-fence ownership transfer and completion-based
// buffer release.
//
// INVARIANT (contained unsafe): all ASurfaceControl/ASurfaceTransaction
// dynamic procs, AHardwareBuffer refcount calls, and completion callbacks
// live in this file. The completion callback carries only a heap
// Pending_Release (no Subsurface pointer), so late callbacks after destroy
// are safe; every buffer ref and fence fd has exactly one owner.

import "base:runtime"
import "core:dynlib"
import "core:sync"
import "core:sys/linux"
import r "chiib:render"
import plat "chiib:platform"
import sysa "core:sys/android"

ASurfaceControl :: struct {}
ASurfaceTransaction :: struct {}
ASurfaceTransactionStats :: struct {}

ASurface_OnComplete :: #type proc "c" (ctx: rawptr, stats: ^ASurfaceTransactionStats)
Buffer_Release_Proc :: #type proc "c" (user: rawptr)

ASurface_Api :: struct {
	library: rawptr,
	createFromWindow:       proc "c" (parent: rawptr, name: cstring) -> ^ASurfaceControl,
	create:                 proc "c" (parent: ^ASurfaceControl, name: cstring) -> ^ASurfaceControl,
	release_control:        proc "c" (sc: ^ASurfaceControl),
	tx_create:              proc "c" () -> ^ASurfaceTransaction,
	tx_delete:              proc "c" (tx: ^ASurfaceTransaction),
	tx_apply:               proc "c" (tx: ^ASurfaceTransaction),
	tx_reparent:            proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, parent: ^ASurfaceControl),
	tx_set_visibility:      proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, visibility: i8),
	tx_set_z_order:         proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, z: i32),
	tx_set_position:        proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, x, y: i32),
	tx_set_crop:            proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, crop: ^sysa.ARect),
	tx_set_geometry:        proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, src, dst: ^sysa.ARect, transform: i32),
	tx_set_buffer:          proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, buffer: ^sysa.AHardwareBuffer, fence_fd: i32),
	tx_set_buffer_transparency: proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, transparency: i8),
	tx_set_buffer_data_space:   proc "c" (tx: ^ASurfaceTransaction, sc: ^ASurfaceControl, data_space: i32),
	tx_set_on_complete:     proc "c" (tx: ^ASurfaceTransaction, ctx: rawptr, cb: ASurface_OnComplete),
}

@(private = "file")
g_api: ASurface_Api
@(private = "file")
g_api_ready: bool
@(private = "file")
g_api_mutex: sync.Mutex

Subsurface :: struct {
	api:         ^ASurface_Api,
	control:     ^ASurfaceControl,
	layer:       r.Subsurface_Layer,
	transparent: bool,
	mapped:      u32, // atomic
	mutex:       sync.Mutex,
	destroyed:   bool,
	current_ahb: ^sysa.AHardwareBuffer,
	current_release_user: rawptr,
	current_release_proc: Buffer_Release_Proc,
	cur_w:       i32,
	cur_h:       i32,
	last_geom:   Subsurface_Geom,
}

@(private = "file")
Pending_Release :: struct {
	ahb: ^sysa.AHardwareBuffer,
	release_user: rawptr,
	release_proc: Buffer_Release_Proc,
}

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, found := dynlib.symbol_address(lib, name)
	if !found { return false }
	field^ = cast(T)ptr
	return true
}

@(private = "file")
ensure_api :: proc() -> bool {
	sync.mutex_lock(&g_api_mutex)
	defer sync.mutex_unlock(&g_api_mutex)
	if g_api_ready { return true }
	lib, ok := dynlib.load_library("libandroid.so")
	if !ok { return false }
	next: ASurface_Api
	next.library = rawptr(lib)
	missing := ""
	if missing == "" && !resolve(&next.createFromWindow, lib, "ASurfaceControl_createFromWindow") { missing = "ASurfaceControl_createFromWindow" }
	if missing == "" && !resolve(&next.create, lib, "ASurfaceControl_create") { missing = "ASurfaceControl_create" }
	if missing == "" && !resolve(&next.release_control, lib, "ASurfaceControl_release") { missing = "ASurfaceControl_release" }
	if missing == "" && !resolve(&next.tx_create, lib, "ASurfaceTransaction_create") { missing = "ASurfaceTransaction_create" }
	if missing == "" && !resolve(&next.tx_delete, lib, "ASurfaceTransaction_delete") { missing = "ASurfaceTransaction_delete" }
	if missing == "" && !resolve(&next.tx_apply, lib, "ASurfaceTransaction_apply") { missing = "ASurfaceTransaction_apply" }
	if missing == "" && !resolve(&next.tx_reparent, lib, "ASurfaceTransaction_reparent") { missing = "ASurfaceTransaction_reparent" }
	if missing == "" && !resolve(&next.tx_set_visibility, lib, "ASurfaceTransaction_setVisibility") { missing = "ASurfaceTransaction_setVisibility" }
	if missing == "" && !resolve(&next.tx_set_z_order, lib, "ASurfaceTransaction_setZOrder") { missing = "ASurfaceTransaction_setZOrder" }
	if missing == "" && !resolve(&next.tx_set_position, lib, "ASurfaceTransaction_setPosition") { missing = "ASurfaceTransaction_setPosition" }
	if missing == "" && !resolve(&next.tx_set_crop, lib, "ASurfaceTransaction_setCrop") { missing = "ASurfaceTransaction_setCrop" }
	if missing == "" && !resolve(&next.tx_set_geometry, lib, "ASurfaceTransaction_setGeometry") { missing = "ASurfaceTransaction_setGeometry" }
	if missing == "" && !resolve(&next.tx_set_buffer, lib, "ASurfaceTransaction_setBuffer") { missing = "ASurfaceTransaction_setBuffer" }
	if missing == "" && !resolve(&next.tx_set_buffer_transparency, lib, "ASurfaceTransaction_setBufferTransparency") { missing = "ASurfaceTransaction_setBufferTransparency" }
	if missing == "" && !resolve(&next.tx_set_buffer_data_space, lib, "ASurfaceTransaction_setBufferDataSpace") { missing = "ASurfaceTransaction_setBufferDataSpace" }
	if missing == "" && !resolve(&next.tx_set_on_complete, lib, "ASurfaceTransaction_setOnComplete") { missing = "ASurfaceTransaction_setOnComplete" }
	if missing != "" {
		_ = dynlib.unload_library(lib)
		return false
	}
	g_api = next
	g_api_ready = true
	return true
}

@(private = "file")
on_complete :: proc "c" (ctx: rawptr, stats: ^ASurfaceTransactionStats) {
	_ = stats
	if ctx == nil { return }
	context = runtime.default_context()
	p := cast(^Pending_Release)ctx
	if p.ahb != nil {
		sysa.AHardwareBuffer_release(p.ahb)
		p.ahb = nil
	}
	if p.release_proc != nil {
		p.release_proc(p.release_user)
		p.release_proc = nil
		p.release_user = nil
	}
	free(p, context.allocator)
}

// subsurface_create creates an ASurfaceControl child of `parent_window`
// (ANativeWindow*). Returns .Unsupported when libandroid surface-control
// procs are unavailable and .Surface_Failed when creation fails.
subsurface_create :: proc(parent_window: rawptr, layer: r.Subsurface_Layer, transparent: bool) -> (^Subsurface, plat.Subsurface_Error) {
	if parent_window == nil { return nil, .Surface_Failed }
	if !ensure_api() { return nil, .Unsupported }
	control := g_api.createFromWindow(parent_window, cstring("chiib-subsurface"))
	if control == nil { return nil, .Surface_Failed }
	sub := new(Subsurface)
	if sub == nil {
		g_api.release_control(control)
		return nil, .Surface_Failed
	}
	sub^ = Subsurface{
		api = &g_api,
		control = control,
		layer = layer,
		transparent = transparent,
	}
	return sub, .None
}

// subsurface_destroy reparents the control to nil, hides it, applies the
// transaction, releases the control, and releases any retained buffer.
subsurface_destroy :: proc(sub: ^Subsurface) {
	if sub == nil { return }
	sync.mutex_lock(&sub.mutex)
	if sub.destroyed {
		sync.mutex_unlock(&sub.mutex)
		return
	}
	sub.destroyed = true
	sync.atomic_store(&sub.mapped, u32(0))
	if sub.api != nil && sub.control != nil {
		tx := sub.api.tx_create()
		if tx != nil {
			sub.api.tx_reparent(tx, sub.control, nil)
			sub.api.tx_set_visibility(tx, sub.control, 0)
			sub.api.tx_apply(tx)
			sub.api.tx_delete(tx)
		}
		sub.api.release_control(sub.control)
		sub.control = nil
	}
	if sub.current_ahb != nil {
		sysa.AHardwareBuffer_release(sub.current_ahb)
		sub.current_ahb = nil
	}
	if sub.current_release_proc != nil {
		sub.current_release_proc(sub.current_release_user)
		sub.current_release_proc = nil
		sub.current_release_user = nil
	}
	sync.mutex_unlock(&sub.mutex)
	free(sub)
}

// subsurface_set_mapped atomically records visibility for producer threads.
subsurface_set_mapped :: proc(sub: ^Subsurface, mapped: bool) {
	if sub == nil { return }
	sync.atomic_store(&sub.mapped, mapped ? u32(1) : u32(0))
}

// subsurface_is_mapped reports whether the subsurface is visible.
subsurface_is_mapped :: proc(sub: ^Subsurface) -> bool {
	if sub == nil { return false }
	return sync.atomic_load(&sub.mapped) != 0
}

// subsurface_buffer_dims returns the last presented hardware buffer size.
subsurface_buffer_dims :: proc(sub: ^Subsurface) -> (w, h: i32) {
	if sub == nil { return 0, 0 }
	sync.mutex_lock(&sub.mutex)
	w, h = sub.cur_w, sub.cur_h
	sync.mutex_unlock(&sub.mutex)
	return w, h
}

// Subsurface_Batch is one frame's atomic set of SurfaceControl updates.
Subsurface_Batch :: struct {
	active: bool,
	tx:     ^ASurfaceTransaction,
}

// subsurface_batch_begin begins an ASurfaceTransaction; active=false when
// no transaction could be created.
subsurface_batch_begin :: proc() -> Subsurface_Batch {
	if !ensure_api() { return {} }
	tx := g_api.tx_create()
	if tx == nil { return {} }
	return Subsurface_Batch{active = true, tx = tx}
}

// subsurface_batch_geometry adds one placement update to the batch.
subsurface_batch_geometry :: proc(
	batch: ^Subsurface_Batch,
	sub: ^Subsurface,
	p: r.Subsurface_Placement,
	pre_rot: u32,
	logical_w, logical_h: i32,
) {
	if batch == nil || !batch.active || sub == nil || sub.control == nil { return }
	sync.mutex_lock(&sub.mutex)
	if sub.destroyed {
		sync.mutex_unlock(&sub.mutex)
		return
	}
	geom := map_subsurface_geom(p, pre_rot, logical_w, logical_h, sub.cur_w, sub.cur_h)
	sub.last_geom = geom
	sync.mutex_unlock(&sub.mutex)
	api := sub.api
	api.tx_set_z_order(batch.tx, sub.control, geom.z_order)
	api.tx_set_buffer_transparency(batch.tx, sub.control, sub.transparent ? i8(1) : i8(2))
	if !geom.visible {
		api.tx_set_visibility(batch.tx, sub.control, 0)
		sync.atomic_store(&sub.mapped, u32(0))
		return
	}
	src := sysa.ARect{left = geom.src[0], top = geom.src[1], right = geom.src[2], bottom = geom.src[3]}
	dst := sysa.ARect{left = geom.dst[0], top = geom.dst[1], right = geom.dst[2], bottom = geom.dst[3]}
	api.tx_set_geometry(batch.tx, sub.control, &src, &dst, geom.transform)
	api.tx_set_visibility(batch.tx, sub.control, 1)
	sync.atomic_store(&sub.mapped, u32(1))
}

// subsurface_batch_hide adds a hide transaction for a subsurface absent
// from the current frame.
subsurface_batch_hide :: proc(batch: ^Subsurface_Batch, sub: ^Subsurface) {
	if batch == nil || !batch.active || sub == nil || sub.control == nil { return }
	sync.mutex_lock(&sub.mutex)
	destroyed := sub.destroyed
	sub.last_geom.visible = false
	sync.mutex_unlock(&sub.mutex)
	if destroyed { return }
	sub.api.tx_set_visibility(batch.tx, sub.control, 0)
	sync.atomic_store(&sub.mapped, u32(0))
}

// subsurface_batch_apply applies and deletes the batched transaction.
subsurface_batch_apply :: proc(batch: ^Subsurface_Batch) {
	if batch == nil || !batch.active { return }
	if batch.tx != nil { g_api.tx_apply(batch.tx); g_api.tx_delete(batch.tx) }
	batch.tx = nil
	batch.active = false
}

// subsurface_present_ahb presents one AHardwareBuffer on the surface
// control from any producer thread. On entry `fence_fd` ownership is
// transferred to this call (closed on failure; handed to
// ASurfaceTransaction_setBuffer on success). The new buffer gets a held
// ref; the previous buffer's ref is released when SurfaceFlinger signals
// transaction completion.
subsurface_present_ahb :: proc(
	sub: ^Subsurface,
	ahb: rawptr,
	fence_fd: i32,
	data_space: i32,
	release_user: rawptr = nil,
	release_proc: Buffer_Release_Proc = nil,
) -> bool {
	if sub == nil || ahb == nil { return false }
	sync.mutex_lock(&sub.mutex)
	if sub.destroyed || sub.control == nil || sub.api == nil {
		sync.mutex_unlock(&sub.mutex)
		if fence_fd >= 0 { _ = linux.close(linux.Fd(fence_fd)) }
		return false
	}
	buf := cast(^sysa.AHardwareBuffer)ahb
	desc: sysa.AHardwareBuffer_Desc
	sysa.AHardwareBuffer_describe(buf, &desc)
	sysa.AHardwareBuffer_acquire(buf)
	old := sub.current_ahb
	old_release_user := sub.current_release_user
	old_release_proc := sub.current_release_proc
	sub.current_ahb = buf
	sub.current_release_user = release_user
	sub.current_release_proc = release_proc
	sub.cur_w = i32(desc.width)
	sub.cur_h = i32(desc.height)
	api := sub.api
	tx := api.tx_create()
	if tx == nil {
		sub.current_ahb = old
		sub.current_release_user = old_release_user
		sub.current_release_proc = old_release_proc
		sysa.AHardwareBuffer_release(buf)
		sync.mutex_unlock(&sub.mutex)
		if fence_fd >= 0 { _ = linux.close(linux.Fd(fence_fd)) }
		return false
	}
	pending: ^Pending_Release
	orphan_ahb: ^sysa.AHardwareBuffer = nil
	orphan_user: rawptr = nil
	orphan_proc: Buffer_Release_Proc = nil
	if old != nil || old_release_proc != nil {
		pending = new(Pending_Release, runtime.default_context().allocator)
		if pending != nil {
			pending.ahb = old
			pending.release_user = old_release_user
			pending.release_proc = old_release_proc
		} else {
			// Allocation failed: there is no completion object to own the
			// old ref/token, so release them directly instead of leaking.
			orphan_ahb = old
			orphan_user = old_release_user
			orphan_proc = old_release_proc
		}
	}
	api.tx_set_buffer(tx, sub.control, buf, fence_fd)
	api.tx_set_buffer_data_space(tx, sub.control, data_space)
	api.tx_set_buffer_transparency(tx, sub.control, sub.transparent ? i8(1) : i8(2))
	if pending != nil {
		api.tx_set_on_complete(tx, rawptr(pending), on_complete)
	}
	api.tx_apply(tx)
	api.tx_delete(tx)
	sync.mutex_unlock(&sub.mutex)
	if orphan_ahb != nil { sysa.AHardwareBuffer_release(orphan_ahb) }
	if orphan_proc != nil { orphan_proc(orphan_user) }
	return true
}


#+build linux:android
package shell

// Android composited subsurface lifecycle, per-frame geometry sync via one
// batched ASurfaceTransaction, and direct AHardwareBuffer presentation.
// Mirrors the Wayland subsurface shell surface (create/destroy/presenter/
// geometry sync) while using SurfaceFlinger ASurfaceControls instead of
// child Vulkan swapchains.

import "core:fmt"
import r "chiib:render"
import plat "chiib:platform"
import and "chiib:platform/android"
import vk_backend "chiib:backends/vulkan"

// Subsurface_Desc configures a new composited child surface.
Subsurface_Desc :: struct {
	layer:       r.Subsurface_Layer,
	input_mode:  plat.Subsurface_Input_Mode,
	transparent: bool,
}

// Subsurface_Presenter is a lightweight handle for producer threads to
// present AHardwareBuffers directly on one subsurface; valid until
// shell_subsurface_destroy (callers stop producers first).
Subsurface_Presenter :: struct {
	sub: rawptr,
}

@(private = "file")
find_subsurface_entry :: proc(entry: ^Window_Entry, id: r.Subsurface_Id) -> ^Subsurface_Entry {
	if entry == nil { return nil }
	for i in 0..<len(entry.subsurfaces) {
		se := &entry.subsurfaces[i]
		if se.alive && se.id == id { return se }
	}
	return nil
}

// shell_subsurface_create creates an Android ASurfaceControl child under
// window `key`. Underlay requires a transparent or PRE_MULTIPLIED-capable
// main target and returns .No_Alpha otherwise (matching Wayland's contract).
shell_subsurface_create :: proc(s: ^Shell, key: Window_Key, desc := Subsurface_Desc{}) -> (r.Subsurface_Id, plat.Subsurface_Error) {
	if s == nil { return r.INVALID_SUBSURFACE, .Surface_Failed }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive || !entry.surface_attached || entry.native_surface.surface == nil {
		return r.INVALID_SUBSURFACE, .Surface_Failed
	}
	if desc.layer == .Underlay && !vk_backend.target_is_transparent(&s.backend, entry.target) &&
	   !vk_backend.target_supports_premultiplied(&s.backend, entry.target) {
		return r.INVALID_SUBSURFACE, .No_Alpha
	}
	sub, perr := and.subsurface_create(entry.native_surface.surface, desc.layer, desc.transparent)
	if perr != .None { return r.INVALID_SUBSURFACE, perr }
	s.next_subsurface_id += 1
	if s.next_subsurface_id == 0 { s.next_subsurface_id = 1 }
	id := r.Subsurface_Id(s.next_subsurface_id)
	append(&entry.subsurfaces, Subsurface_Entry{
		id = id,
		sub = rawptr(sub),
		target = vk_backend.INVALID_SUBSURFACE_TARGET,
		layer = desc.layer,
		alive = true,
	})
	entry.sched.dirty = true
	return id, .None
}

// shell_subsurface_destroy unlinks and destroys one Android subsurface.
// Callers must stop producer threads before destroying.
shell_subsurface_destroy :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id) {
	if s == nil { return }
	entry := find_window_entry(s, key)
	if entry == nil { return }
	for i in 0..<len(entry.subsurfaces) {
		se := &entry.subsurfaces[i]
		if !se.alive || se.id != id { continue }
		se.alive = false
		and.subsurface_set_mapped(cast(^and.Subsurface)se.sub, false)
		if se.sub != nil {
			and.subsurface_destroy(cast(^and.Subsurface)se.sub)
			se.sub = nil
		}
		ordered_remove(&entry.subsurfaces, i)
		entry.sched.dirty = true
		return
	}
}

// shell_subsurface_presenter returns a producer-thread presenter handle.
shell_subsurface_presenter :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id) -> (p: Subsurface_Presenter, ok: bool) {
	if s == nil { return {}, false }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return {}, false }
	se := find_subsurface_entry(entry, id)
	if se == nil || se.sub == nil { return {}, false }
	return Subsurface_Presenter{sub = se.sub}, true
}

// subsurface_presenter_present_ahb presents one AHardwareBuffer from a
// producer thread; takes ownership of acquire_fence_fd and, on success, of
// the optional release token (called when the buffer is replaced or the
// subsurface is destroyed).
subsurface_presenter_present_ahb :: proc(
	p: Subsurface_Presenter,
	ahb: rawptr,
	acquire_fence_fd: i32,
	data_space: i32,
	release_user: rawptr = nil,
	release_proc: and.Buffer_Release_Proc = nil,
) -> bool {
	if p.sub == nil { return false }
	return and.subsurface_present_ahb(cast(^and.Subsurface)p.sub, ahb, acquire_fence_fd, data_space, release_user, release_proc)
}

// subsurface_presenter_present is the Vulkan child-swapchain producer seam;
// Android uses direct AHardwareBuffer presentation instead.
subsurface_presenter_present :: proc(p: Subsurface_Presenter, produce: vk_backend.Subsurface_Produce_Proc, user: rawptr) -> bool {
	_ = p
	_ = produce
	_ = user
	return false
}

// shell_subsurface_present is the Android AHB-presentation convenience:
// UI-thread callers pass the buffer; producers use the presenter.
shell_subsurface_present_ahb :: proc(
	s: ^Shell,
	key: Window_Key,
	id: r.Subsurface_Id,
	ahb: rawptr,
	acquire_fence_fd: i32,
	data_space: i32,
	release_user: rawptr = nil,
	release_proc: and.Buffer_Release_Proc = nil,
) -> bool {
	if s == nil { return false }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	se := find_subsurface_entry(entry, id)
	if se == nil || se.sub == nil { return false }
	return and.subsurface_present_ahb(cast(^and.Subsurface)se.sub, ahb, acquire_fence_fd, data_space, release_user, release_proc)
}

// shell_subsurface_present is the Vulkan swapchain seam; unused on Android.
shell_subsurface_present :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id, produce: vk_backend.Subsurface_Produce_Proc, user: rawptr) -> bool {
	_ = s
	_ = key
	_ = id
	_ = produce
	_ = user
	return false
}

// start_subsurface_geometry_sync reconciles this frame's placements into
// one batched ASurfaceTransaction: z-order, source crop/destination with
// parent preTransform compensation, visibility, and hiding subsurfaces
// absent from the frame. Rising-edge non-aligned paint transforms warn.
start_subsurface_geometry_sync :: proc(s: ^Shell, entry: ^Window_Entry) {
	if s == nil || entry == nil { return }
	clear(&entry.hole_scratch)
	clear(&entry.sync_ids)
	for &se in entry.subsurfaces { se.seen_this_frame = false }
	if len(entry.subsurfaces) == 0 { return }
	pre_rot: u32 = 0
	logical_w := entry.surface_w
	logical_h := entry.surface_h
	if entry.target != vk_backend.INVALID_TARGET {
		idx := int(entry.target)
		if idx >= 0 && idx < len(s.backend.targets) {
			tg := &s.backend.targets[idx]
			if tg.alive {
				pre_rot = vk_backend.pre_rot_index(tg.pre_transform)
				if tg.logical_w > 0 && tg.logical_h > 0 {
					logical_w = tg.logical_w
					logical_h = tg.logical_h
				}
			}
		}
	}
	batch := and.subsurface_batch_begin()
	if !batch.active { return }
	for p in entry.ctx.cmds.subsurfaces {
		se := find_subsurface_entry(entry, p.id)
		if se == nil || se.sub == nil { continue }
		se.seen_this_frame = true
		if p.has_non_aligned {
			if !se.non_aligned_warned {
				shell_report(s, fmt.tprintf("subsurface %d has a non-aligned paint transform (no automatic fallback)", u32(p.id)))
				se.non_aligned_warned = true
			}
		} else {
			se.non_aligned_warned = false
		}
		and.subsurface_batch_geometry(&batch, cast(^and.Subsurface)se.sub, p, pre_rot, logical_w, logical_h)
	}
	for &se in entry.subsurfaces {
		if !se.alive || se.seen_this_frame || se.sub == nil { continue }
		se.non_aligned_warned = false
		and.subsurface_batch_hide(&batch, cast(^and.Subsurface)se.sub)
	}
	and.subsurface_batch_apply(&batch)
}

// end_subsurface_geometry_sync is a no-op on Android (the transaction was
// applied atomically in start_subsurface_geometry_sync).
end_subsurface_geometry_sync :: proc(s: ^Shell, entry: ^Window_Entry) {
	_ = s
	_ = entry
}

// shell_android_teardown_subsurfaces destroys every ASurfaceControl child
// and reparents it away before the parent ANativeWindow is released.
shell_android_teardown_subsurfaces :: proc(entry: ^Window_Entry) {
	if entry == nil { return }
	for i := len(entry.subsurfaces) - 1; i >= 0; i -= 1 {
		se := &entry.subsurfaces[i]
		if se.sub != nil {
			and.subsurface_set_mapped(cast(^and.Subsurface)se.sub, false)
			and.subsurface_destroy(cast(^and.Subsurface)se.sub)
			se.sub = nil
		}
		se.alive = false
	}
	clear(&entry.subsurfaces)
}

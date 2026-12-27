#+build linux:default
package shell

// Shell-owned subsurface lifecycle and per-frame placement sync.
// Lifecycle (create/destroy) and geometry handshakes run on the shell
// thread; producer threads present through Subsurface_Presenter.

import "core:fmt"
import r "chiib:render"
import plat "chiib:platform"
import pl "chiib:platform/wayland"
import vk_backend "chiib:backends/vulkan"

// Subsurface_Desc configures a new composited child surface. The zero
// value is an opaque Underlay with Pass_Through input; set transparent
// for premultiplied-alpha content.
Subsurface_Desc :: struct {
	layer:       r.Subsurface_Layer,
	input_mode:  plat.Subsurface_Input_Mode,
	transparent: bool,
}

// Subsurface_Presenter is a lightweight thread-safe handle for producer
// threads to present frames directly. Valid until the subsurface is
// destroyed; the caller must stop producers before shell_subsurface_destroy.
Subsurface_Presenter :: struct {
	backend: ^vk_backend.Backend,
	hooks:   plat.Subsurface_Sync_Hooks,
	target:  vk_backend.Subsurface_Target_Handle,
}

@(private = "file")
entry_win :: proc(e: ^Window_Entry) -> ^pl.Window { return cast(^pl.Window)e.win }

@(private = "file")
find_subsurface_entry :: proc(entry: ^Window_Entry, id: r.Subsurface_Id) -> ^Subsurface_Entry {
	if entry == nil { return nil }
	for i in 0..<len(entry.subsurfaces) {
		se := &entry.subsurfaces[i]
		if se.alive && se.id == id { return se }
	}
	return nil
}

// shell_subsurface_create creates a Wayland subsurface and its Vulkan
// child target under window `key`. Underlay requires a PRE_MULTIPLIED
// main target and returns .No_Alpha otherwise.
shell_subsurface_create :: proc(s: ^Shell, key: Window_Key, desc := Subsurface_Desc{}) -> (r.Subsurface_Id, plat.Subsurface_Error) {
	if s == nil || s.active_backend != .Vulkan { return r.INVALID_SUBSURFACE, .Surface_Failed }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive || entry.win == nil { return r.INVALID_SUBSURFACE, .Surface_Failed }
	win := entry_win(entry)
	if desc.layer == .Underlay && !vk_backend.target_is_transparent(&s.backend, entry.target) &&
	   !vk_backend.target_supports_premultiplied(&s.backend, entry.target) {
		return r.INVALID_SUBSURFACE, .No_Alpha
	}
	opaque := !desc.transparent
	sub, perr := pl.subsurface_create(win, desc.input_mode, opaque)
	if perr != .None { return r.INVALID_SUBSURFACE, perr }
	surf := pl.subsurface_native_surface(sub)
	hooks := pl.subsurface_sync_hooks(sub)
	target, verr := vk_backend.subsurface_target_attach(&s.backend, surf, hooks, opaque)
	if verr != .None {
		pl.subsurface_destroy(sub)
		return r.INVALID_SUBSURFACE, .Surface_Failed
	}
	s.next_subsurface_id += 1
	if s.next_subsurface_id == 0 { s.next_subsurface_id = 1 }
	id := r.Subsurface_Id(s.next_subsurface_id)
	append(&entry.subsurfaces, Subsurface_Entry{
		id = id,
		sub = rawptr(sub),
		target = target,
		hooks = hooks,
		layer = desc.layer,
		alive = true,
	})
	return id, .None
}

// shell_subsurface_destroy unmaps and destroys one subsurface: GPU
// target first, then the platform proxies. Callers must stop producer
// threads before destroying.
shell_subsurface_destroy :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id) {
	if s == nil { return }
	entry := find_window_entry(s, key)
	if entry == nil { return }
	for i in 0..<len(entry.subsurfaces) {
		se := &entry.subsurfaces[i]
		if !se.alive || se.id != id { continue }
		se.alive = false
		sub := cast(^pl.Subsurface)se.sub
		if sub != nil { pl.subsurface_set_mapped(sub, false) }
		vk_backend.subsurface_target_detach(&s.backend, se.target)
		if sub != nil {
			pl.subsurface_destroy(sub)
			se.sub = nil
		}
		se.target = vk_backend.INVALID_SUBSURFACE_TARGET
		ordered_remove(&entry.subsurfaces, i)
		entry.sched.dirty = true
		return
	}
}

// shell_subsurface_presenter returns a thread-safe presenter handle for
// producer threads; valid until shell_subsurface_destroy for that id.
shell_subsurface_presenter :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id) -> (p: Subsurface_Presenter, ok: bool) {
	if s == nil { return {}, false }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return {}, false }
	se := find_subsurface_entry(entry, id)
	if se == nil || se.sub == nil { return {}, false }
	return Subsurface_Presenter{backend = &s.backend, hooks = se.hooks, target = se.target}, true
}

// subsurface_presenter_present submits/presents one frame through a
// presenter handle. Safe to call from a producer thread at its own cadence.
subsurface_presenter_present :: proc(p: Subsurface_Presenter, produce: vk_backend.Subsurface_Produce_Proc, user: rawptr) -> bool {
	if p.backend == nil || p.target == vk_backend.INVALID_SUBSURFACE_TARGET { return false }
	return vk_backend.subsurface_target_present(p.backend, p.target, produce, user)
}

// shell_subsurface_present presents one frame on a subsurface by window
// key and id. Thread-safe delegation to the Vulkan child target, but
// workers should prefer a Subsurface_Presenter to avoid reading the
// shell window table off the main thread.
shell_subsurface_present :: proc(s: ^Shell, key: Window_Key, id: r.Subsurface_Id, produce: vk_backend.Subsurface_Produce_Proc, user: rawptr) -> bool {
	if s == nil { return false }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	se := find_subsurface_entry(entry, id)
	if se == nil || se.sub == nil { return false }
	return vk_backend.subsurface_target_present(&s.backend, se.target, produce, user)
}

// start_subsurface_geometry_sync reconciles the frame's subsurface
// placements: updates desired child extents, collects opaque-region
// hole rects, emits rising-edge non-aligned diagnostics, begins the
// Wayland desync<->sync handshake for changed geometry (holding the
// subsurface geometry locks until end_subsurface_geometry_sync), and
// hides live subsurfaces absent from the frame.
start_subsurface_geometry_sync :: proc(s: ^Shell, entry: ^Window_Entry) {
	if s == nil || entry == nil || entry.win == nil { return }
	win := entry_win(entry)
	clear(&entry.hole_scratch)
	clear(&entry.sync_ids)
	for &se in entry.subsurfaces { se.seen_this_frame = false }
	scale := pl.scale_f32(win)
	if !(scale > 0) { scale = 1 }
	placements := entry.ctx.cmds.subsurfaces
	for p in placements {
		se := find_subsurface_entry(entry, p.id)
		if se == nil || se.sub == nil { continue }
		sub := cast(^pl.Subsurface)se.sub
		se.seen_this_frame = true
		if p.has_non_aligned {
			if !se.non_aligned_warned {
				shell_report(s, fmt.tprintf("subsurface %d has a non-aligned paint transform (no automatic fallback)", u32(p.id)))
				se.non_aligned_warned = true
			}
		} else {
			se.non_aligned_warned = false
		}
		if p.visible {
			w := i32(p.content_rect[2] + 0.5)
			hh := i32(p.content_rect[3] + 0.5)
			if w < 1 { w = 1 }
			if hh < 1 { hh = 1 }
			vk_backend.subsurface_target_set_desired(&s.backend, se.target, w, hh)
			if p.layer == .Underlay {
				append(&entry.hole_scratch, pl.opaque_hole_to_logical(p.clip_rect, scale))
			}
		}
		if pl.subsurface_begin_geom_sync(sub, p.content_rect, p.clip_rect, scale, p.layer, p.z_order, p.visible) {
			append(&entry.sync_ids, se.id)
		}
	}
	zero: [4]f32
	for &se in entry.subsurfaces {
		if !se.alive || se.seen_this_frame || se.sub == nil { continue }
		se.non_aligned_warned = false
		sub := cast(^pl.Subsurface)se.sub
		if pl.subsurface_begin_geom_sync(sub, zero, zero, scale, se.layer, 0, false) {
			append(&entry.sync_ids, se.id)
		}
	}
	pl.window_set_opaque_holes(win, entry.hole_scratch[:])
}

// end_subsurface_geometry_sync switches synchronized subsurfaces back
// to desync and releases their geometry locks after the parent commit.
end_subsurface_geometry_sync :: proc(s: ^Shell, entry: ^Window_Entry) {
	_ = s
	if entry == nil { return }
	for id in entry.sync_ids {
		se := find_subsurface_entry(entry, id)
		if se != nil && se.sub != nil { pl.subsurface_end_geom_sync(cast(^pl.Subsurface)se.sub) }
	}
	clear(&entry.sync_ids)
}

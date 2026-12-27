package inspect

// Extensible inspector plugin API: allows external packages (e.g. chiib:http/inspect)
// and apps (including chiib-hot reloaded DLLs) to register custom tabs, Settings
// panel sections, log observers, and per-frame polling hooks.

import ui "chiib:ui"
import r "chiib:render"
import wdg "chiib:widgets"
import hot "chiib:hot"

// Extension_Icon_Proc draws a custom vector tab icon in node-local `rect`.
Extension_Icon_Proc :: #type proc(dl: ^ui.Draw_List, rect: ui.Rect, color: r.Color, active: bool, user: rawptr)

// Extension_Tab defines a custom tab rendered in the inspector's top tab bar.
Extension_Tab :: struct {
	label:     string,
	tooltip:   string,
	icon:      Icon_Kind, // used when draw_icon == nil
	draw_icon: Extension_Icon_Proc,
	draw:      proc(ctx: ^ui.Context, key: u64, user: rawptr),
	on_focus:  proc(item_id: u64, user: rawptr), // called on Log_Ref "Inspect →" jump
	badge:     proc(user: rawptr) -> (count: int, color: ui.Packed_Color),
}

// Extension plugs a custom panel, settings section, and/or log observer into Controller.
Extension :: struct {
	id:            u64, // stable non-zero identifier (also used by wdg.Log_Ref.ext_id)
	name:          string,
	user:          rawptr,
	tab:           Maybe(Extension_Tab),
	draw_settings: proc(ctx: ^ui.Context, key: u64, user: rawptr),
	on_log:        proc(line: ^wdg.Log_Line, user: rawptr),
	on_frame:      proc(now_ms: i64, user: rawptr),
	on_clear:      proc(user: rawptr),
	on_destroy:    proc(user: rawptr),
	owner_gen:     u64, // non-zero for chiib-hot DLL extensions (auto-cleaned on unload)
}

// BUILTIN_TAB_COUNT is the number of built-in Inspector_Tab entries before extension tabs.
BUILTIN_TAB_COUNT :: i32(7)

// inspect_register_extension registers `ext` on `ctrl`. If an extension with the
// same `ext.id` is already registered, the previous one is destroyed and replaced.
inspect_register_extension :: proc(ctrl: ^Controller, ext: Extension) {
	if ctrl == nil || ext.id == 0 { return }
	for &existing in ctrl.extensions {
		if existing.id == ext.id {
			if existing.on_destroy != nil {
				existing.on_destroy(existing.user)
			}
			existing = ext
			controller_mark_dirty(ctrl)
			return
		}
	}
	append(&ctrl.extensions, ext)
	controller_mark_dirty(ctrl)
}

// inspect_unregister_extension removes the extension with `id`, invoking `on_destroy`.
inspect_unregister_extension :: proc(ctrl: ^Controller, id: u64) {
	if ctrl == nil || id == 0 { return }
	for i := 0; i < len(ctrl.extensions); i += 1 {
		if ctrl.extensions[i].id == id {
			if ctrl.extensions[i].on_destroy != nil {
				ctrl.extensions[i].on_destroy(ctrl.extensions[i].user)
			}
			ordered_remove(&ctrl.extensions, i)
			clamp_active_tab(ctrl)
			controller_mark_dirty(ctrl)
			return
		}
	}
}

// inspect_unregister_extensions_owner removes all extensions belonging to `owner_gen`
// (used by chiib-hot before unloading a DLL slot so no stale proc pointers remain).
inspect_unregister_extensions_owner :: proc(ctrl: ^Controller, owner_gen: u64) {
	if ctrl == nil || owner_gen == 0 { return }
	i := 0
	removed := false
	for i < len(ctrl.extensions) {
		if ctrl.extensions[i].owner_gen == owner_gen {
			if ctrl.extensions[i].on_destroy != nil {
				ctrl.extensions[i].on_destroy(ctrl.extensions[i].user)
			}
			ordered_remove(&ctrl.extensions, i)
			removed = true
		} else {
			i += 1
		}
	}
	if removed {
		clamp_active_tab(ctrl)
		controller_mark_dirty(ctrl)
	}
}

// inspect_focus_extension_item switches the inspector to the tab owned by `ext_id`
// and invokes its `on_focus(item_id, user)` callback if present.
inspect_focus_extension_item :: proc(ctrl: ^Controller, ext_id, item_id: u64) -> bool {
	if ctrl == nil || ext_id == 0 { return false }
	tab_idx := BUILTIN_TAB_COUNT
	for &ext in ctrl.extensions {
		if tb, has_tab := ext.tab.?; has_tab {
			if ext.id == ext_id {
				ctrl.open = true
				ctrl.collapsed = false
				ctrl.settings_open = false
				ctrl.active_tab = tab_idx
				if tb.on_focus != nil {
					tb.on_focus(item_id, ext.user)
				}
				controller_mark_dirty(ctrl)
				return true
			}
			tab_idx += 1
		}
	}
	return false
}

// inspect_from_hot returns the host's live Inspector Controller when running inside
// chiib-hot, or nil in standalone builds.
inspect_from_hot :: proc() -> ^Controller {
	return cast(^Controller)hot.inspector()
}

@(private = "file")
clamp_active_tab :: proc(ctrl: ^Controller) {
	total := BUILTIN_TAB_COUNT
	for &ext in ctrl.extensions {
		if _, has_tab := ext.tab.?; has_tab { total += 1 }
	}
	if ctrl.active_tab >= total {
		ctrl.active_tab = 0
	}
}

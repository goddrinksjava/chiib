package bindings_widgets

// Typed `State_Store.user_state` accessors for standard `chiib:widgets` state.
// Stored generically inside `bindings.State_Store` so `chiib:bindings` itself
// never imports `chiib:widgets`.

import "core:mem"
import bind "chiib:bindings"
import wdg "chiib:widgets"

@(private = "file")
MOD_TEXT_INPUT   :: u64(0x574447_01)
@(private = "file")
MOD_COMBO        :: u64(0x574447_02)
@(private = "file")
MOD_MODAL        :: u64(0x574447_03)
@(private = "file")
MOD_NUMBER_INPUT :: u64(0x574447_04)
@(private = "file")
MOD_TREE         :: u64(0x574447_05)
@(private = "file")
MOD_TOOLTIP      :: u64(0x574447_06)
@(private = "file")
MOD_TOASTS       :: u64(0x574447_07)
@(private = "file")
MOD_MENU         :: u64(0x574447_08)
@(private = "file")
MOD_SPLIT        :: u64(0x574447_09)
@(private = "file")
MOD_MULTI_SELECT :: u64(0x574447_0A)
@(private = "file")
MOD_TABLE        :: u64(0x574447_0B)
@(private = "file")
MOD_SASH         :: u64(0x574447_0C)
@(private = "file")
MOD_GRAPH        :: u64(0x574447_0D)
@(private = "file")
MOD_DIFF_VIEWER  :: u64(0x574447_0E)
@(private = "file")
MOD_EDITOR       :: u64(0x574447_0F)
@(private = "file")
MOD_FLAME_GRAPH  :: u64(0x574447_10)
@(private = "file")
MOD_LOG_VIEW     :: u64(0x574447_11)
@(private = "file")
MOD_LOG_FILTER   :: u64(0x574447_12)
@(private = "file")
MOD_A2UI         :: u64(0x574447_13)

text_input_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Text_Input_State {
	return bind.user_state(s, MOD_TEXT_INPUT, key, wdg.Text_Input_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.text_input_state_destroy(cast(^wdg.Text_Input_State)ptr)
		free(ptr, al)
	})
}

combo_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Combo_State {
	return bind.user_state(s, MOD_COMBO, key, wdg.Combo_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.combo_state_destroy(cast(^wdg.Combo_State)ptr)
		free(ptr, al)
	})
}

modal_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Modal_State {
	return bind.user_state(s, MOD_MODAL, key, wdg.Modal_State)
}

number_input_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Number_Input_State {
	return bind.user_state(s, MOD_NUMBER_INPUT, key, wdg.Number_Input_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.number_input_state_destroy(cast(^wdg.Number_Input_State)ptr)
		free(ptr, al)
	})
}

tree_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Tree_State {
	return bind.user_state(s, MOD_TREE, key, wdg.Tree_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.tree_state_destroy(cast(^wdg.Tree_State)ptr)
		free(ptr, al)
	})
}

tooltip_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Tooltip_State {
	return bind.user_state(s, MOD_TOOLTIP, key, wdg.Tooltip_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.tooltip_destroy(cast(^wdg.Tooltip_State)ptr)
		free(ptr, al)
	})
}

toast_queue :: proc(s: ^bind.State_Store) -> ^wdg.Toast_Queue {
	return bind.user_state(s, MOD_TOASTS, 0, wdg.Toast_Queue, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.toast_queue_destroy(cast(^wdg.Toast_Queue)ptr)
		free(ptr, al)
	})
}

menu_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Menu_Anim {
	return bind.user_state(s, MOD_MENU, key, wdg.Menu_Anim)
}

split_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Split_State {
	return bind.user_state(s, MOD_SPLIT, key, wdg.Split_State)
}

multi_select_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Multi_Select_State {
	return bind.user_state(s, MOD_MULTI_SELECT, key, wdg.Multi_Select_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.multi_select_state_destroy(cast(^wdg.Multi_Select_State)ptr)
		free(ptr, al)
	})
}

table_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Table_State {
	ref := bind.State_Ref{module = MOD_TABLE, key = key}
	existed := ref in s.user_states
	st := bind.user_state(s, MOD_TABLE, key, wdg.Table_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.table_state_destroy(cast(^wdg.Table_State)ptr)
		free(ptr, al)
	})
	if !existed { wdg.table_state_init(st) }
	return st
}

sash_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Sash_State {
	return bind.user_state(s, MOD_SASH, key, wdg.Sash_State)
}

graph_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Graph_State {
	ref := bind.State_Ref{module = MOD_GRAPH, key = key}
	existed := ref in s.user_states
	st := bind.user_state(s, MOD_GRAPH, key, wdg.Graph_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.graph_state_destroy(cast(^wdg.Graph_State)ptr)
		free(ptr, al)
	})
	if !existed { wdg.graph_state_init(st) }
	return st
}

Diff_Viewer_Slot :: struct {
	st:       wdg.Diff_Viewer_State,
	old_hash: u64,
	new_hash: u64,
	seeded:   bool,
}

diff_viewer_state :: proc(s: ^bind.State_Store, key: u64) -> ^Diff_Viewer_Slot {
	slot, existed := bind.user_state_ex(s, MOD_DIFF_VIEWER, key, Diff_Viewer_Slot, proc(ptr: rawptr, al: mem.Allocator) {
		sl := cast(^Diff_Viewer_Slot)ptr
		wdg.diff_viewer_state_destroy(&sl.st)
		free(ptr, al)
	})
	if !existed { wdg.diff_viewer_state_init(&slot.st) }
	return slot
}

Editor_Slot :: struct {
	st:        wdg.Editor_State,
	init_hash: u64,
	seeded:    bool,
}

editor_state :: proc(s: ^bind.State_Store, key: u64) -> ^Editor_Slot {
	slot, existed := bind.user_state_ex(s, MOD_EDITOR, key, Editor_Slot, proc(ptr: rawptr, al: mem.Allocator) {
		sl := cast(^Editor_Slot)ptr
		wdg.editor_state_destroy(&sl.st)
		free(ptr, al)
	})
	if !existed { slot.st = wdg.editor_state_new("") }
	return slot
}

flame_graph_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Flame_Graph_State {
	return bind.user_state(s, MOD_FLAME_GRAPH, key, wdg.Flame_Graph_State)
}

log_view_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Log_View_State {
	st, existed := bind.user_state_ex(s, MOD_LOG_VIEW, key, wdg.Log_View_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.log_view_state_destroy(cast(^wdg.Log_View_State)ptr)
		free(ptr, al)
	})
	if !existed { wdg.log_view_state_init(st) }
	return st
}

log_filter_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.Log_Filter_State {
	st, existed := bind.user_state_ex(s, MOD_LOG_FILTER, key, wdg.Log_Filter_State, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.log_filter_state_destroy(cast(^wdg.Log_Filter_State)ptr)
		free(ptr, al)
	})
	if !existed { wdg.log_filter_state_init(st) }
	return st
}

a2ui_surface_state :: proc(s: ^bind.State_Store, key: u64) -> ^wdg.A2UI_Surface {
	st, existed := bind.user_state_ex(s, MOD_A2UI, key, wdg.A2UI_Surface, proc(ptr: rawptr, al: mem.Allocator) {
		wdg.a2ui_surface_destroy(cast(^wdg.A2UI_Surface)ptr)
		free(ptr, al)
	})
	if !existed { wdg.a2ui_surface_init(st, "luau") }
	return st
}

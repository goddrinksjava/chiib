package bindings_material3

// Typed `State_Store.user_state` accessors for `chiib:widgets/material3` state.
// Stored generically inside `bindings.State_Store` so `chiib:bindings` itself
// never imports `chiib:widgets/material3`.

import "core:mem"
import bind "chiib:bindings"
import m3 "chiib:widgets/material3"

@(private = "file")
MOD_M3_SEARCH   :: u64(0x4D33_01)
@(private = "file")
MOD_M3_SHEET    :: u64(0x4D33_02)
@(private = "file")
MOD_M3_SWIPE    :: u64(0x4D33_03)
@(private = "file")
MOD_M3_REFRESH  :: u64(0x4D33_04)
@(private = "file")
MOD_M3_SNACKBAR :: u64(0x4D33_05)

search_bar_state :: proc(s: ^bind.State_Store, key: u64) -> ^m3.Search_Bar_State {
	return bind.user_state(s, MOD_M3_SEARCH, key, m3.Search_Bar_State, proc(ptr: rawptr, al: mem.Allocator) {
		m3.search_bar_state_destroy(cast(^m3.Search_Bar_State)ptr)
		free(ptr, al)
	})
}

bottom_sheet_state :: proc(s: ^bind.State_Store, key: u64) -> ^m3.Bottom_Sheet_State {
	return bind.user_state(s, MOD_M3_SHEET, key, m3.Bottom_Sheet_State)
}

swipe_row_state :: proc(s: ^bind.State_Store, key: u64) -> ^m3.Swipe_Row_State {
	return bind.user_state(s, MOD_M3_SWIPE, key, m3.Swipe_Row_State)
}

pull_refresh_state :: proc(s: ^bind.State_Store, key: u64) -> ^m3.Pull_Refresh_State {
	return bind.user_state(s, MOD_M3_REFRESH, key, m3.Pull_Refresh_State)
}

snackbar_state :: proc(s: ^bind.State_Store) -> ^m3.Snackbar_State {
	return bind.user_state(s, MOD_M3_SNACKBAR, 0, m3.Snackbar_State, proc(ptr: rawptr, al: mem.Allocator) {
		m3.snackbar_destroy(cast(^m3.Snackbar_State)ptr)
		free(ptr, al)
	})
}

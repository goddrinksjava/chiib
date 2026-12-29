package bindings

import "core:mem"
import ui "chiib:ui"
import wdg "chiib:widgets"
import m3 "chiib:widgets/material3"

// State_Store owns per-key transient widget states and cached reflection
// descriptors for both dynamic VMs (Luau, JS) and C-FFI hosts (C#, Java
// Panama, Rust, Swift). Destroyed with `state_store_destroy`.
State_Store :: struct {
	allocator:     mem.Allocator,
	reflect:       Reflect_Cache,
	text_inputs:   map[u64]wdg.Text_Input_State,
	scrolls:       map[u64]ui.Scroll_State,
	combos:        map[u64]wdg.Combo_State,
	modals:        map[u64]wdg.Modal_State,
	number_inputs: map[u64]wdg.Number_Input_State,
	trees:         map[u64]wdg.Tree_State,
	tooltips:      map[u64]wdg.Tooltip_State,
	toasts:        wdg.Toast_Queue,
	menus:         map[u64]wdg.Menu_Anim,
	splits:        map[u64]wdg.Split_State,
	multi_selects: map[u64]wdg.Multi_Select_State,
	tables:        map[u64]wdg.Table_State,
	m3_search_bars: map[u64]m3.Search_Bar_State,
	m3_sheets:      map[u64]m3.Bottom_Sheet_State,
	m3_swipes:      map[u64]m3.Swipe_Row_State,
	m3_refresh:     map[u64]m3.Pull_Refresh_State,
	m3_snackbar:    m3.Snackbar_State,

	// Generic per-(module, key) state owned by third-party bindings.
	user_states: map[State_Ref]User_State,
}

// State_Ref identifies one third-party widget state slot.
State_Ref :: struct {
	module: u64,
	key:    u64,
}

// User_State owns one allocated user state slot freed by `destroy`.
User_State :: struct {
	ptr:     rawptr,
	destroy: proc(ptr: rawptr, allocator: mem.Allocator),
}

// state_store_init initializes `s` with `allocator`.
state_store_init :: proc(s: ^State_Store, allocator := context.allocator) {
	s.allocator = allocator
	reflect_cache_init(&s.reflect, allocator)
	s.text_inputs = make(map[u64]wdg.Text_Input_State, 8, allocator)
	s.scrolls = make(map[u64]ui.Scroll_State, 8, allocator)
	s.combos = make(map[u64]wdg.Combo_State, 8, allocator)
	s.modals = make(map[u64]wdg.Modal_State, 4, allocator)
	s.number_inputs = make(map[u64]wdg.Number_Input_State, 4, allocator)
	s.trees = make(map[u64]wdg.Tree_State, 4, allocator)
	s.tooltips = make(map[u64]wdg.Tooltip_State, 4, allocator)
	s.menus = make(map[u64]wdg.Menu_Anim, 4, allocator)
	s.splits = make(map[u64]wdg.Split_State, 4, allocator)
	s.multi_selects = make(map[u64]wdg.Multi_Select_State, 4, allocator)
	s.tables = make(map[u64]wdg.Table_State, 4, allocator)
	s.m3_search_bars = make(map[u64]m3.Search_Bar_State, 4, allocator)
	s.m3_sheets = make(map[u64]m3.Bottom_Sheet_State, 4, allocator)
	s.m3_swipes = make(map[u64]m3.Swipe_Row_State, 8, allocator)
	s.m3_refresh = make(map[u64]m3.Pull_Refresh_State, 4, allocator)
	s.user_states = make(map[State_Ref]User_State, 8, allocator)
}

// state_store_destroy frees every owned widget state and cached descriptor in `s`.
state_store_destroy :: proc(s: ^State_Store) {
	if s == nil { return }
	reflect_cache_destroy(&s.reflect)
	for _, &st in s.text_inputs { wdg.text_input_state_destroy(&st) }
	delete(s.text_inputs)
	delete(s.scrolls)
	for _, &st in s.combos { wdg.combo_state_destroy(&st) }
	delete(s.combos)
	delete(s.modals)
	for _, &st in s.number_inputs { wdg.number_input_state_destroy(&st) }
	delete(s.number_inputs)
	for _, &st in s.trees { wdg.tree_state_destroy(&st) }
	delete(s.trees)
	for _, &st in s.tooltips { wdg.tooltip_destroy(&st) }
	delete(s.tooltips)
	for _, &st in s.multi_selects { wdg.multi_select_state_destroy(&st) }
	delete(s.multi_selects)
	for _, &st in s.tables { wdg.table_state_destroy(&st) }
	delete(s.tables)
	for _, &st in s.m3_search_bars { m3.search_bar_state_destroy(&st) }
	delete(s.m3_search_bars)
	delete(s.m3_sheets)
	delete(s.m3_swipes)
	delete(s.m3_refresh)
	m3.snackbar_destroy(&s.m3_snackbar)
	delete(s.menus)
	delete(s.splits)
	wdg.toast_queue_destroy(&s.toasts)
	for _, us in s.user_states {
		if us.destroy != nil && us.ptr != nil { us.destroy(us.ptr, s.allocator) }
	}
	delete(s.user_states)
}

// user_state returns the persistent state of type `T` for `module`/`key`,
// allocating it on first use. `destroy` (optional) runs on state_store_destroy.
user_state :: proc(
	s: ^State_Store,
	module: u64,
	key: u64,
	$T: typeid,
	destroy: proc(ptr: rawptr, allocator: mem.Allocator) = nil,
) -> ^T {
	ref := State_Ref{module = module, key = key}
	if slot, ok := s.user_states[ref]; ok {
		return cast(^T)slot.ptr
	}
	ptr := new(T, s.allocator)
	ptr^ = {}
	d := destroy
	if d == nil {
		d = proc(ptr: rawptr, allocator: mem.Allocator) {
			free(ptr, allocator)
		}
	}
	s.user_states[ref] = User_State{ptr = rawptr(ptr), destroy = d}
	return ptr
}

// text_input_state returns the persistent state for `key`, creating it if absent.
text_input_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Text_Input_State {
	if _, ok := s.text_inputs[key]; !ok { s.text_inputs[key] = {} }
	return &s.text_inputs[key]
}

// scroll_state returns the persistent scroll state for `key`.
scroll_state :: proc(s: ^State_Store, key: u64) -> ^ui.Scroll_State {
	if _, ok := s.scrolls[key]; !ok { s.scrolls[key] = {} }
	return &s.scrolls[key]
}

// combo_state returns the persistent combobox state for `key`.
combo_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Combo_State {
	if _, ok := s.combos[key]; !ok { s.combos[key] = {} }
	return &s.combos[key]
}

// modal_state returns the persistent modal state for `key`.
modal_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Modal_State {
	if _, ok := s.modals[key]; !ok { s.modals[key] = {} }
	return &s.modals[key]
}

// number_input_state returns the persistent number-input state for `key`.
number_input_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Number_Input_State {
	if _, ok := s.number_inputs[key]; !ok { s.number_inputs[key] = {} }
	return &s.number_inputs[key]
}

// tree_state returns the persistent tree state for `key`.
tree_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Tree_State {
	if _, ok := s.trees[key]; !ok { s.trees[key] = {} }
	return &s.trees[key]
}

// tooltip_state returns the persistent tooltip state for `key`.
tooltip_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Tooltip_State {
	if _, ok := s.tooltips[key]; !ok { s.tooltips[key] = {} }
	return &s.tooltips[key]
}


// menu_state returns the persistent menu animation state for `key`.
menu_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Menu_Anim {
	if _, ok := s.menus[key]; !ok { s.menus[key] = {} }
	return &s.menus[key]
}

// split_state returns the persistent split-pane state for `key`.
split_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Split_State {
	if _, ok := s.splits[key]; !ok { s.splits[key] = {} }
	return &s.splits[key]
}

// multi_select_state returns the persistent multi-select state for `key`.
multi_select_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Multi_Select_State {
	if _, ok := s.multi_selects[key]; !ok { s.multi_selects[key] = {} }
	return &s.multi_selects[key]
}

// table_state returns the initialized persistent table state for `key`.
table_state :: proc(s: ^State_Store, key: u64) -> ^wdg.Table_State {
	if _, ok := s.tables[key]; !ok {
		s.tables[key] = {}
		wdg.table_state_init(&s.tables[key])
	}
	return &s.tables[key]
}

// material3_search_bar_state returns persistent Material 3 search bar state.
material3_search_bar_state :: proc(s: ^State_Store, key: u64) -> ^m3.Search_Bar_State {
	if _, ok := s.m3_search_bars[key]; !ok { s.m3_search_bars[key] = {} }
	return &s.m3_search_bars[key]
}

// material3_bottom_sheet_state returns persistent Material 3 bottom sheet state.
material3_bottom_sheet_state :: proc(s: ^State_Store, key: u64) -> ^m3.Bottom_Sheet_State {
	if _, ok := s.m3_sheets[key]; !ok { s.m3_sheets[key] = {} }
	return &s.m3_sheets[key]
}

// material3_swipe_row_state returns persistent Material 3 swipe row state.
material3_swipe_row_state :: proc(s: ^State_Store, key: u64) -> ^m3.Swipe_Row_State {
	if _, ok := s.m3_swipes[key]; !ok { s.m3_swipes[key] = {} }
	return &s.m3_swipes[key]
}

// material3_pull_refresh_state returns persistent Material 3 pull-to-refresh state.
material3_pull_refresh_state :: proc(s: ^State_Store, key: u64) -> ^m3.Pull_Refresh_State {
	if _, ok := s.m3_refresh[key]; !ok { s.m3_refresh[key] = {} }
	return &s.m3_refresh[key]
}

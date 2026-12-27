package bindings

import "core:mem"
import ui "chiib:ui"
import wdg "chiib:widgets"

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
	delete(s.tooltips)
	wdg.toast_queue_destroy(&s.toasts)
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

package bindings

import "core:mem"
import ui "chiib:ui"

// State_Store owns per-key transient widget states and cached reflection
// descriptors for both dynamic VMs (Luau, JS) and C-FFI hosts (C#, Java
// Panama, Rust, Swift). Widget libraries store their typed state slots via
// `user_state` so `chiib:bindings` stays decoupled from widget packages.
// Destroyed with `state_store_destroy`.
State_Store :: struct {
	allocator:   mem.Allocator,
	reflect:     Reflect_Cache,
	scrolls:     map[u64]ui.Scroll_State,
	user_states: map[State_Ref]User_State,
}

// State_Ref identifies one per-(module, key) widget state slot.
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
	s.scrolls = make(map[u64]ui.Scroll_State, 8, allocator)
	s.user_states = make(map[State_Ref]User_State, 16, allocator)
}

// state_store_destroy frees every owned widget state and cached descriptor in `s`.
state_store_destroy :: proc(s: ^State_Store) {
	if s == nil { return }
	reflect_cache_destroy(&s.reflect)
	delete(s.scrolls)
	for _, us in s.user_states {
		if us.destroy != nil && us.ptr != nil { us.destroy(us.ptr, s.allocator) }
	}
	delete(s.user_states)
}

// user_state_ex returns the persistent state of type `T` for `module`/`key`
// along with `existed` (false on first allocation so callers can run an
// initializer once). `destroy` (optional) runs on state_store_destroy.
user_state_ex :: proc(
	s: ^State_Store,
	module: u64,
	key: u64,
	$T: typeid,
	destroy: proc(ptr: rawptr, allocator: mem.Allocator) = nil,
) -> (st: ^T, existed: bool) {
	ref := State_Ref{module = module, key = key}
	if slot, ok := s.user_states[ref]; ok {
		return cast(^T)slot.ptr, true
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
	return ptr, false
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
	st, _ := user_state_ex(s, module, key, T, destroy)
	return st
}

// scroll_state returns the persistent scroll state for `key`.
scroll_state :: proc(s: ^State_Store, key: u64) -> ^ui.Scroll_State {
	if _, ok := s.scrolls[key]; !ok { s.scrolls[key] = {} }
	return &s.scrolls[key]
}

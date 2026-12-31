package capabilities

import "core:mem"
import "core:strings"
import "core:sync"
import plug "chiib:plugin"

// Connectivity_State describes live device network reachability.
Connectivity_State :: struct {
	network:   Network_Type,
	metered:   bool, // cellular or metered Wi-Fi
	validated: bool, // OS confirmed internet reachability
}

// Connectivity_Sub identifies a live connectivity subscription.
Connectivity_Sub :: distinct u64

// Connectivity_Proc is invoked on the caller/UI thread when connectivity changes.
Connectivity_Proc :: proc(state: Connectivity_State, user: rawptr)

@(private = "package")
Connectivity_Entry :: struct {
	id:   Connectivity_Sub,
	cb:   Connectivity_Proc,
	user: rawptr,
}

// connectivity_online reports whether `s` has an active network transport.
connectivity_online :: proc(s: Connectivity_State) -> bool {
	return s.network != .None && s.network != .Unknown
}

// connectivity returns the current `Connectivity_State`. When a live watcher
// is active (or state was injected in tests), returns the cached state without
// blocking; otherwise performs a one-shot query via platform hooks without
// starting a background watcher.
connectivity :: proc(h: ^Host) -> Connectivity_State {
	if h == nil { return {} }
	sync.mutex_lock(&h.conn_mu)
	has := h.conn_has_state || h.conn_watching
	cached := h.conn_state
	sync.mutex_unlock(&h.conn_mu)
	if has { return cached }

	if h.hooks.connectivity_query != nil {
		return h.hooks.connectivity_query(h.hooks.user)
	}
	if h.hooks.device_info != nil {
		d := h.hooks.device_info(h.hooks.user, context.temp_allocator)
		defer device_info_destroy(&d, context.temp_allocator)
		return Connectivity_State{
			network   = d.network,
			metered   = d.network == .Cellular,
			validated = d.network != .None && d.network != .Unknown,
		}
	}
	return {}
}

// connectivity_subscribe registers `cb` to be called on the UI/caller thread
// when connectivity changes, lazily starting the OS watcher on the first
// subscriber. Remove with `connectivity_unsubscribe`.
connectivity_subscribe :: proc(
	h: ^Host,
	cb: Connectivity_Proc,
	user: rawptr = nil,
) -> Connectivity_Sub {
	if h == nil || cb == nil { return 0 }
	start_watcher := false
	sync.mutex_lock(&h.conn_mu)
	id := h.conn_next_sub
	if id == 0 { id = 1 }
	h.conn_next_sub = id + 1
	append(&h.conn_subs, Connectivity_Entry{id = id, cb = cb, user = user})
	if !h.conn_watching && len(h.conn_subs) == 1 {
		h.conn_watching = true
		start_watcher = true
	}
	sync.mutex_unlock(&h.conn_mu)

	if start_watcher && h.hooks.connectivity_watch_start != nil {
		h.hooks.connectivity_watch_start(h.hooks.user, h)
	}
	return id
}

// connectivity_unsubscribe removes `sub` and automatically stops the OS
// connectivity watcher when the last subscriber is removed.
connectivity_unsubscribe :: proc(h: ^Host, sub: Connectivity_Sub) {
	if h == nil || sub == 0 { return }
	stop_watcher := false
	sync.mutex_lock(&h.conn_mu)
	for e, i in h.conn_subs {
		if e.id == sub {
			ordered_remove(&h.conn_subs, i)
			break
		}
	}
	if h.conn_watching && len(h.conn_subs) == 0 {
		h.conn_watching = false
		stop_watcher = true
	}
	sync.mutex_unlock(&h.conn_mu)

	if stop_watcher && h.hooks.connectivity_watch_stop != nil {
		h.hooks.connectivity_watch_stop(h.hooks.user, h)
	}
}

// connectivity_push updates the cached state from any thread (OS callback or
// background watcher), marks subscribers dirty if the state changed, and wakes
// the app loop via `h.on_wake`.
connectivity_push :: proc(h: ^Host, state: Connectivity_State) {
	if h == nil { return }
	changed := false
	wake: proc(user: rawptr)
	wake_user: rawptr
	sync.mutex_lock(&h.conn_mu)
	if !h.conn_has_state || h.conn_state != state {
		h.conn_state = state
		h.conn_has_state = true
		h.conn_dirty = true
		changed = true
	}
	wake = h.on_wake
	wake_user = h.wake_user
	sync.mutex_unlock(&h.conn_mu)

	if changed && wake != nil {
		wake(wake_user)
	}
}

// connectivity_inject sets `state` deterministically for headless tests and
// schedules subscriber delivery on the next `connectivity_poll`.
connectivity_inject :: proc(h: ^Host, state: Connectivity_State) {
	connectivity_push(h, state)
}

// connectivity_poll delivers any pending connectivity change to registered
// subscribers on the caller/UI thread. Steady-state zero allocation when no
// change occurred.
connectivity_poll :: proc(h: ^Host) {
	if h == nil { return }
	sync.mutex_lock(&h.conn_mu)
	if !h.conn_dirty || len(h.conn_subs) == 0 {
		h.conn_dirty = false
		sync.mutex_unlock(&h.conn_mu)
		return
	}
	h.conn_dirty = false
	state := h.conn_state
	n := len(h.conn_subs)
	// Copy active subscribers into a small stack buffer when <= 16 (common
	// case) to keep steady-state zero heap allocation while allowing callbacks
	// to subscribe/unsubscribe safely.
	stack_buf: [16]Connectivity_Entry
	entries: []Connectivity_Entry
	heap_buf: []Connectivity_Entry
	if n <= len(stack_buf) {
		copy(stack_buf[:n], h.conn_subs[:n])
		entries = stack_buf[:n]
	} else {
		heap_buf = make([]Connectivity_Entry, n, context.temp_allocator)
		copy(heap_buf, h.conn_subs[:n])
		entries = heap_buf
	}
	sync.mutex_unlock(&h.conn_mu)

	for e in entries {
		if e.cb != nil {
			e.cb(state, e.user)
		}
	}
}

@(private)
register_connectivity :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "connectivity", "status", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = args
		st := connectivity(cast(^Host)user)
		obj := make(map[string]plug.Value, 4, al)
		obj[strings.clone("network", al)]   = strings.clone(network_type_name(st.network), al)
		obj[strings.clone("online", al)]    = connectivity_online(st)
		obj[strings.clone("metered", al)]   = st.metered
		obj[strings.clone("validated", al)] = st.validated
		return obj, {}
	}, h)
}

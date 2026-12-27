package mobile

import "core:mem"
import "core:strings"
import ui "chiib:ui"

// Nav_Entry represents one route on a `Nav_Stack`.
Nav_Entry :: struct {
	route: string,
	id:    u64,
}

// Nav_Stack manages a mobile navigation back-stack with animated transitions
// and automatic Android predictive-back integration (`ui.back_progress` +
// `ui.back_take`).
Nav_Stack :: struct {
	allocator:       mem.Allocator,
	entries:         [dynamic]Nav_Entry,
	next_id:         u64,
	transition_t:    f32, // 0..1 animation progress
	transition_dir:  i8,  // +1 push, -1 pop, 0 idle
	last_step_ms:    i64,
}

// nav_stack_init initializes `ns` with an initial `root_route`.
nav_stack_init :: proc(ns: ^Nav_Stack, root_route: string, allocator := context.allocator) {
	ns^ = {}
	ns.allocator = allocator
	ns.entries = make([dynamic]Nav_Entry, 0, 8, allocator)
	ns.next_id = 1
	ns.transition_t = 1
	nav_push(ns, root_route)
	ns.transition_dir = 0
	ns.transition_t = 1
}

// nav_stack_destroy frees all route strings and the entry stack.
nav_stack_destroy :: proc(ns: ^Nav_Stack) {
	if ns == nil { return }
	for e in ns.entries { delete(e.route, ns.allocator) }
	delete(ns.entries)
	ns^ = {}
}

// nav_can_pop reports whether the stack has more than one route.
nav_can_pop :: proc(ns: ^Nav_Stack) -> bool {
	return ns != nil && len(ns.entries) > 1
}

// nav_current returns the active top route, or `("", 0)` if empty.
nav_current :: proc(ns: ^Nav_Stack) -> (string, u64) {
	if ns == nil || len(ns.entries) == 0 { return "", 0 }
	top := ns.entries[len(ns.entries)-1]
	return top.route, top.id
}

// nav_depth returns the number of routes currently on the stack.
nav_depth :: proc(ns: ^Nav_Stack) -> int {
	return ns != nil ? len(ns.entries) : 0
}

// nav_push pushes `route` onto the stack and starts a push transition.
nav_push :: proc(ns: ^Nav_Stack, route: string) -> u64 {
	id := ns.next_id
	ns.next_id += 1
	append(&ns.entries, Nav_Entry{route = strings.clone(route, ns.allocator), id = id})
	ns.transition_dir = 1
	ns.transition_t = 0
	return id
}

// nav_pop pops the top route if `nav_can_pop(ns)` is true.
nav_pop :: proc(ns: ^Nav_Stack) -> bool {
	if !nav_can_pop(ns) { return false }
	top := pop(&ns.entries)
	delete(top.route, ns.allocator)
	ns.transition_dir = -1
	ns.transition_t = 0
	return true
}

// nav_pop_to_root pops all routes above the root route.
nav_pop_to_root :: proc(ns: ^Nav_Stack) {
	for len(ns.entries) > 1 {
		top := pop(&ns.entries)
		delete(top.route, ns.allocator)
	}
	ns.transition_dir = -1
	ns.transition_t = 0
}

// nav_stack_step advances transition animation and consumes Android predictive
// back (`ui.back_take`) when `nav_can_pop(ns)` is true. Returns `(route,
// predictive_progress, popped)`. Schedules `ui.wake_next_frame` only while
// animating (0 Hz when settled).
nav_stack_step :: proc(ctx: ^ui.Context, ns: ^Nav_Stack) -> (route: string, back_prog: f32, popped: bool) {
	if ns == nil || len(ns.entries) == 0 { return "", 0, false }

	if nav_can_pop(ns) {
		p, active := ui.back_progress(ctx)
		if active { back_prog = p }
		if ui.back_take(ctx) {
			popped = nav_pop(ns)
			back_prog = 0
		}
	}

	if ns.transition_dir != 0 && ns.transition_t < 1 {
		dt: f32 = 0.016
		if ns.last_step_ms > 0 && ctx.now_ms > ns.last_step_ms {
			dt = min(f32(ctx.now_ms - ns.last_step_ms) / 1000.0, 0.05)
		}
		ns.transition_t = min(ns.transition_t + dt / 0.22, 1.0)
		if ns.transition_t >= 1.0 {
			ns.transition_dir = 0
		} else {
			ui.wake_next_frame(ctx)
		}
	}
	ns.last_step_ms = ctx.now_ms
	cur_route, _ := nav_current(ns)
	return cur_route, back_prog, popped
}

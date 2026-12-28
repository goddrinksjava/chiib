package luau

import "core:c"
import "core:mem"
import "core:strings"
import "core:time"
import remote "chiib:inspect/remote"

// Debug_Step_Mode selects how execution resumes from a Luau breakpoint.
Debug_Step_Mode :: enum c.int {
	Continue  = 0,
	Step_In   = 1,
	Step_Over = 2,
	Step_Out  = 3,
}

// debug_set_breakpoints sets the active line breakpoints for `source` (passing
// an empty slice clears breakpoints for `source`). Zero runtime overhead when
// all breakpoint sets are cleared and not stepping.
debug_set_breakpoints :: proc(rt: ^Runtime, source: string, lines: []i32) {
	if rt == nil || rt.L == nil || len(source) == 0 { return }
	csrc := strings.clone_to_cstring(source, context.temp_allocator)
	if len(lines) == 0 {
		c_debug_set_breakpoints(rt.L, csrc, nil, 0)
		return
	}
	clines := make([]c.int, len(lines), context.temp_allocator)
	for l, i in lines { clines[i] = c.int(l) }
	c_debug_set_breakpoints(rt.L, csrc, raw_data(clines), c.int(len(clines)))
}

// debug_resume continues execution from a paused breakpoint with `mode`.
debug_resume :: proc(rt: ^Runtime, mode: Debug_Step_Mode = .Continue) {
	if rt == nil || rt.L == nil { return }
	c_debug_resume(rt.L, c.int(mode))
}

// debug_is_paused reports whether the VM is paused at a breakpoint, along with
// the current source name and 1-based line number.
debug_is_paused :: proc(rt: ^Runtime, allocator := context.allocator) -> (paused: bool, source: string, line: i32) {
	if rt == nil || rt.L == nil { return false, "", 0 }
	buf: [256]u8
	ln: c.int = 0
	if c_debug_is_paused(rt.L, &buf[0], len(buf), &ln) == 0 {
		return false, "", 0
	}
	n := 0
	for n < len(buf) && buf[n] != 0 { n += 1 }
	return true, strings.clone(string(buf[:n]), allocator), i32(ln)
}

// debug_get_stack_json returns the current Luau call stack as a JSON array.
debug_get_stack_json :: proc(rt: ^Runtime, allocator := context.allocator) -> string {
	if rt == nil || rt.L == nil { return strings.clone("[]", allocator) }
	needed := c_debug_get_stack_json(rt.L, nil, 0)
	if needed == 0 { return strings.clone("[]", allocator) }
	buf := make([]u8, int(needed), allocator)
	_ = c_debug_get_stack_json(rt.L, raw_data(buf), needed)
	return string(buf)
}

// debug_get_locals_json returns local variables at stack `level` as a JSON array.
debug_get_locals_json :: proc(rt: ^Runtime, level: i32, allocator := context.allocator) -> string {
	if rt == nil || rt.L == nil { return strings.clone("[]", allocator) }
	needed := c_debug_get_locals_json(rt.L, c.int(level), nil, 0)
	if needed == 0 { return strings.clone("[]", allocator) }
	buf := make([]u8, int(needed), allocator)
	_ = c_debug_get_locals_json(rt.L, c.int(level), raw_data(buf), needed)
	return string(buf)
}

@(private = "file")
Remote_Debug_Bridge :: struct {
	rt:  ^Runtime,
	srv: ^remote.Server,
}

@(private = "file")
remote_debug_pause_cb :: proc "c" (L: ^Lua_State, user: rawptr) {
	context = odin_ctx_for_c(L)
	br := cast(^Remote_Debug_Bridge)user
	if br == nil || br.srv == nil {
		c_debug_resume(L, 0)
		return
	}
	_ = remote.server_poll(br.srv, br.rt.active_ctx)
	time.sleep(5 * time.Millisecond)
}

// debug_attach_remote wires `rt` to a `chiib:inspect/remote` `Server` so VS Code
// (`chiib-ctl dap`) can set breakpoints, pause, step, and inspect Luau stack
// frames and locals on desktop or Android. Caller keeps `bridge` alive until
// `server_stop` / `luau.destroy`.
debug_attach_remote :: proc(rt: ^Runtime, srv: ^remote.Server, bridge: ^rawptr) {
	if rt == nil || rt.L == nil || srv == nil { return }
	br := new(Remote_Debug_Bridge, rt.allocator)
	br^ = {rt = rt, srv = srv}
	if bridge != nil { bridge^ = br }

	c_debug_set_pause_cb(rt.L, remote_debug_pause_cb, br)
	remote.server_set_debugger(srv, remote.Debug_Hooks{
		user = br,
		set_breakpoints = proc(source: string, lines: []i32, user: rawptr) {
			b := cast(^Remote_Debug_Bridge)user
			debug_set_breakpoints(b.rt, source, lines)
		},
		resume = proc(mode: int, user: rawptr) {
			b := cast(^Remote_Debug_Bridge)user
			debug_resume(b.rt, Debug_Step_Mode(mode))
		},
		is_paused = proc(user: rawptr, al: mem.Allocator) -> (bool, string, i32) {
			b := cast(^Remote_Debug_Bridge)user
			return debug_is_paused(b.rt, al)
		},
		get_stack_json = proc(user: rawptr, al: mem.Allocator) -> string {
			b := cast(^Remote_Debug_Bridge)user
			return debug_get_stack_json(b.rt, al)
		},
		get_locals_json = proc(level: i32, user: rawptr, al: mem.Allocator) -> string {
			b := cast(^Remote_Debug_Bridge)user
			return debug_get_locals_json(b.rt, level, al)
		},
	})
}

// debug_detach_remote frees the bridge allocated by `debug_attach_remote`.
debug_detach_remote :: proc(rt: ^Runtime, srv: ^remote.Server, bridge: ^rawptr) {
	if rt != nil && rt.L != nil {
		c_debug_set_pause_cb(rt.L, nil, nil)
	}
	if srv != nil {
		remote.server_set_debugger(srv, {})
	}
	if bridge != nil && bridge^ != nil {
		if rt != nil {
			free(bridge^, rt.allocator)
		}
		bridge^ = nil
	}
}

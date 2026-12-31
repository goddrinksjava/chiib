package app

import "core:mem"
import "core:testing"
import sh "chiib:shell"
import ui "chiib:ui"

@(test)
test_app_services_and_state_roots :: proc(t: ^testing.T) {
	a: Context
	init(&a)
	defer shutdown(&a)

	testing.expect_value(t, service_get(&a, int), nil)
	value := 7
	testing.expect_value(t, service_set(&a, &value), &value)
	testing.expect_value(t, service_get(&a, int)^, 7)
	testing.expect_value(t, service_require(&a, int, "test")^, 7)
	testing.expect_value(t, service_get(&a, f32), nil)

	State :: struct { count: int }
	st := State{count = 3}
	_ = set_state(&a, &st)
	testing.expect_value(t, state(&a, State).count, 3)

	Root_Log :: struct {
		count: int,
		last:  string,
	}
	log: Root_Log
	on_state_root(&a, proc(a: ^Context, root: State_Root, user: rawptr) {
		_ = a
		l := cast(^Root_Log)user
		l.count += 1
		l.last = root.name
	}, &log)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.last, "app")

	extra := 11
	handle := state_register_root(&a, "extra", &extra)
	testing.expect(t, handle != 0)
	testing.expect_value(t, len(state_roots(&a)), 2)
	testing.expect_value(t, log.count, 2)
	testing.expect_value(t, log.last, "extra")
}

@(test)
test_app_deinit_is_lifo_and_idempotent :: proc(t: ^testing.T) {
	a: Context
	init(&a)

	Slot :: struct {
		seq:  ^[3]int,
		pos:  ^int,
		name: int,
	}
	record :: proc(a: ^Context, user: rawptr) {
		_ = a
		s := cast(^Slot)user
		s.seq[s.pos^] = s.name
		s.pos^ += 1
	}

	seq: [3]int
	pos := 0
	slots: [3]Slot
	for i in 0 ..< 3 {
		slots[i] = Slot{seq = &seq, pos = &pos, name = i + 1}
		on_deinit(&a, record, &slots[i])
	}
	shutdown(&a)
	testing.expect_value(t, seq[0], 3)
	testing.expect_value(t, seq[1], 2)
	testing.expect_value(t, seq[2], 1)
	shutdown(&a)
}

@(test)
test_app_shell_attach_hooks_and_shutdown :: proc(t: ^testing.T) {
	a: Context
	init(&a)
	defer shutdown(&a)
	s: sh.Shell

	attached := 0
	detached := 0
	on_shell_attach(&a, proc(a: ^Context, user: rawptr) {
		_ = a
		c := cast(^int)user
		c^ += 1
	}, &attached)
	on_shell_detach(&a, proc(a: ^Context, user: rawptr) {
		_ = a
		c := cast(^int)user
		c^ += 1
	}, &detached)

	bind_shell(&a, &s)
	testing.expect_value(t, attached, 1)
	testing.expect_value(t, a.shell, &s)
	testing.expect_value(t, s.frame_hook.user, rawptr(&a))

	unbind_shell(&a)
	testing.expect_value(t, detached, 1)
	testing.expect_value(t, a.shell, nil)

	// Shutdown while bound clears the app frame hook without running detach.
	detached = 0
	bind_shell(&a, &s)
	shutdown(&a)
	testing.expect_value(t, detached, 0)
	testing.expect_value(t, s.frame_hook.user, nil)
}

@(test)
test_app_hotkeys_compose_shell_hook :: proc(t: ^testing.T) {
	a: Context
	init(&a)
	defer shutdown(&a)
	s: sh.Shell
	bind_shell(&a, &s)

	hits := 0
	id := on_hotkey(
		&a,
		ui.Chord_Spec{code = .F12, exact_mods = true},
		proc(a: ^Context, s: ^sh.Shell, key: sh.Window_Key, user: rawptr) {
			_ = a; _ = s; _ = key
			c := cast(^int)user
			c^ += 1
		},
		&hits,
	)
	testing.expect(t, id != 0)
	testing.expect_value(t, len(s.frame_hook.hotkeys), 1)

	entry := a.hotkeys[0]
	s.frame_hook.on_hotkey(&s, sh.Window_Key(1), entry.action, s.frame_hook.user)
	testing.expect_value(t, hits, 1)

	testing.expect(t, remove_hotkey(&a, id))
	testing.expect_value(t, len(s.frame_hook.hotkeys), 0)
	testing.expect(t, !remove_hotkey(&a, id))
}

@(test)
test_app_deep_link_and_state_restoration :: proc(t: ^testing.T) {
	a: Context
	init(&a)
	defer shutdown(&a)

	got_uri: string
	on_deep_link(&a, proc(a: ^Context, uri: string, user: rawptr) {
		_ = a
		(cast(^string)user)^ = uri
	}, &got_uri)
	deep_link_trampoline("chiib://topic/42", &a)
	testing.expect_value(t, got_uri, "chiib://topic/42")

	saved_val: u32 = 12345
	restored_val: u32 = 0
	on_save_state(&a, proc(a: ^Context, user: rawptr, al: mem.Allocator) -> []u8 {
		_ = a
		v := (cast(^u32)user)^
		b := make([]u8, 4, al)
		b[0] = u8(v & 0xFF)
		b[1] = u8((v >> 8) & 0xFF)
		b[2] = u8((v >> 16) & 0xFF)
		b[3] = u8((v >> 24) & 0xFF)
		return b
	}, &saved_val)
	on_restore_state(&a, proc(a: ^Context, data: []u8, user: rawptr) {
		_ = a
		if len(data) == 4 {
			(cast(^u32)user)^ = u32(data[0]) | (u32(data[1]) << 8) | (u32(data[2]) << 16) | (u32(data[3]) << 24)
		}
	}, &restored_val)

	blob := save_state_trampoline(&a, context.temp_allocator)
	testing.expect_value(t, len(blob), 4)
	restore_state_trampoline(blob, &a)
	testing.expect_value(t, restored_val, u32(12345))
}

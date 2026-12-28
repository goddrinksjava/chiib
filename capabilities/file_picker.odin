package capabilities

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import plug "chiib:plugin"

// File_Pick_Result holds paths returned by `pick_files`.
File_Pick_Result :: struct {
	cancelled: bool,
	paths:     []string,
}

// file_pick_result_destroy frees owned path strings and slice.
file_pick_result_destroy :: proc(r: ^File_Pick_Result, allocator := context.allocator) {
	if r == nil { return }
	for p in r.paths { delete(p, allocator) }
	delete(r.paths, allocator)
	r^ = {}
}

// pick_files opens a user-approved file selection dialog.
pick_files :: proc(h: ^Host, multi := false, allocator := context.allocator) -> (File_Pick_Result, plug.Error) {
	if h != nil && h.hooks.pick_files != nil {
		return h.hooks.pick_files(h.hooks.user, multi, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		cmd := make([dynamic]string, 0, 4, context.temp_allocator)
		append(&cmd, "zenity", "--file-selection")
		if multi { append(&cmd, "--multiple", "--separator=\n") }
		st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err == nil {
			if st.exit_code != 0 { return File_Pick_Result{cancelled = true}, {} }
			lines := strings.split_lines(strings.trim_space(string(out)), context.temp_allocator)
			paths := make([]string, len(lines), allocator)
			for l, i in lines { paths[i] = strings.clone(l, allocator) }
			return File_Pick_Result{paths = paths}, {}
		}
	}
	return {}, plug.Error{kind = .Unsupported_Platform, message = "file_picker unavailable on this host"}
}

// save_file opens a user-approved save-file dialog.
save_file :: proc(h: ^Host, suggested_name := "", allocator := context.allocator) -> (string, bool, plug.Error) {
	if h != nil && h.hooks.save_file != nil {
		return h.hooks.save_file(h.hooks.user, suggested_name, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		cmd := make([dynamic]string, 0, 4, context.temp_allocator)
		append(&cmd, "zenity", "--file-selection", "--save")
		if len(suggested_name) > 0 {
			append(&cmd, fmt.tprintf("--filename=%s", suggested_name))
		}
		st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err == nil {
			if st.exit_code != 0 { return "", false, {} }
			return strings.clone(strings.trim_space(string(out)), allocator), true, {}
		}
	}
	return "", false, plug.Error{kind = .Unsupported_Platform, message = "save_file unavailable on this host"}
}

@(private)
register_file_picker :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "file_picker", "open", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		res, err := pick_files(cast(^Host)user, arg_bool(args, "multiple", false), al)
		if err.kind != .None { return nil, err }
		arr := make([]plug.Value, len(res.paths), al)
		for p, i in res.paths { arr[i] = p }
		delete(res.paths, al)
		obj := make(map[string]plug.Value, 2, al)
		obj[strings.clone("cancelled", al)] = res.cancelled
		obj[strings.clone("paths", al)] = arr
		return obj, {}
	}, h)
	plug.register_method(reg, "file_picker", "save", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		sug, _ := arg_str(args, "suggested_name")
		p, ok, err := save_file(cast(^Host)user, sug, al)
		if err.kind != .None { return nil, err }
		if !ok { return nil, {} }
		return p, {}
	}, h)
}

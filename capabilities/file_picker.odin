package capabilities

// Non-blocking file and directory picker (`Open_File`, `Save_File`,
// `Open_Directory`). Results arrive asynchronously via `pick_poll` /
// `pick_take` and wake the UI loop through `Host.on_wake`.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import plug "chiib:plugin"

// Pick_Kind selects the file/folder picker dialog mode.
Pick_Kind :: enum u8 {
	Open_File,
	Save_File,
	Open_Directory,
}

// Pick_Options configures an async file or folder picker request.
Pick_Options :: struct {
	multi:              bool,     // Open_File only
	mime_types:         []string, // e.g. {"image/*", "application/pdf"}; empty = "*/*"
	suggested_name:     string,   // Save_File only
	persist_permission: bool,     // auto-request takePersistableUriPermission on Android
}

// Pick_Request_Id uniquely identifies an in-flight picker request (0 = invalid).
Pick_Request_Id :: distinct u64

// Pick_Result carries the outcome of an async picker request. Always release
// with `pick_result_destroy`.
Pick_Result :: struct {
	id:        Pick_Request_Id,
	kind:      Pick_Kind,
	cancelled: bool,
	uris:      []string, // POSIX paths on desktop, content:// URIs on Android
	err:       plug.Error,
	allocator: mem.Allocator,
}

// pick_result_destroy frees owned URI strings and slice, then zeroes `r`.
pick_result_destroy :: proc(r: ^Pick_Result) {
	if r == nil { return }
	al := r.allocator.procedure != nil ? r.allocator : context.allocator
	for u in r.uris { delete(u, al) }
	delete(r.uris, al)
	r^ = {}
}

// pick_complete records a finished picker result on `h` and fires `h.on_wake`.
// Called by platform hooks (Android `nativeOnFilePickResult`, desktop worker
// threads, or unit tests). `uris` are deep-cloned into `h.allocator`.
pick_complete :: proc(h: ^Host, id: Pick_Request_Id, kind: Pick_Kind, cancelled: bool, uris: []string, err: plug.Error = {}) {
	if h == nil || id == 0 { return }
	al := h.allocator.procedure != nil ? h.allocator : context.allocator
	cloned: []string
	if len(uris) > 0 {
		cloned = make([]string, len(uris), al)
		for u, i in uris {
			cloned[i] = strings.clone(u, al)
		}
	}
	res := Pick_Result{
		id        = id,
		kind      = kind,
		cancelled = cancelled,
		uris      = cloned,
		err       = err,
		allocator = al,
	}
	sync.mutex_lock(&h.pick_mu)
	append(&h.pick_done, res)
	wake := h.on_wake
	wake_u := h.wake_user
	sync.mutex_unlock(&h.pick_mu)
	if wake != nil {
		wake(wake_u)
	}
}

@(private = "file")
Linux_Pick_Job :: struct {
	host:           ^Host,
	id:             Pick_Request_Id,
	kind:           Pick_Kind,
	multi:          bool,
	suggested_name: string,
}

@(private = "file")
linux_zenity_worker :: proc(t: ^thread.Thread) {
	job := cast(^Linux_Pick_Job)t.data
	h := job.host
	al := h.allocator
	defer {
		delete(job.suggested_name, al)
		free(job, al)
		thread.destroy(t)
	}

	cmd := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&cmd, "zenity", "--file-selection")
	switch job.kind {
	case .Open_File:
		if job.multi { append(&cmd, "--multiple", "--separator=\n") }
	case .Save_File:
		append(&cmd, "--save", "--confirm-overwrite")
		if len(job.suggested_name) > 0 {
			append(&cmd, fmt.tprintf("--filename=%s", job.suggested_name))
		}
	case .Open_Directory:
		append(&cmd, "--directory")
	}

	st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	if err != nil {
		pick_complete(h, job.id, job.kind, false, nil, {kind = .Unsupported_Platform, message = "zenity unavailable on this host"})
		return
	}
	if st.exit_code != 0 {
		pick_complete(h, job.id, job.kind, true, nil)
		return
	}
	trimmed := strings.trim_space(string(out))
	if len(trimmed) == 0 {
		pick_complete(h, job.id, job.kind, true, nil)
		return
	}
	lines := strings.split_lines(trimmed, context.temp_allocator)
	pick_complete(h, job.id, job.kind, false, lines)
}

@(private = "file")
launch_pick :: proc(h: ^Host, kind: Pick_Kind, opts: Pick_Options) -> (Pick_Request_Id, plug.Error) {
	if h == nil { return 0, {kind = .Failed, message = "no capability host"} }
	sync.mutex_lock(&h.pick_mu)
	id := h.pick_next_id
	h.pick_next_id += 1
	sync.mutex_unlock(&h.pick_mu)

	if h.hooks.pick_launch != nil {
		if err := h.hooks.pick_launch(h.hooks.user, h, id, kind, opts); err.kind != .None {
			return 0, err
		}
		return id, {}
	}

	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		al := h.allocator.procedure != nil ? h.allocator : context.allocator
		job := new(Linux_Pick_Job, al)
		job.host = h
		job.id = id
		job.kind = kind
		job.multi = opts.multi
		job.suggested_name = strings.clone(opts.suggested_name, al)
		thr := thread.create(linux_zenity_worker)
		if thr == nil {
			delete(job.suggested_name, al)
			free(job, al)
			return 0, {kind = .Failed, message = "failed to spawn picker thread"}
		}
		thr.data = job
		thread.start(thr)
		return id, {}
	}
	return 0, {kind = .Unsupported_Platform, message = "file_picker unavailable on this host"}
}

// pick_files_async opens a non-blocking OS file selection dialog (`Open_File`).
pick_files_async :: proc(h: ^Host, opts: Pick_Options = {}) -> (Pick_Request_Id, plug.Error) {
	return launch_pick(h, .Open_File, opts)
}

// save_file_async opens a non-blocking OS save-file dialog (`Save_File`).
save_file_async :: proc(h: ^Host, opts: Pick_Options = {}) -> (Pick_Request_Id, plug.Error) {
	return launch_pick(h, .Save_File, opts)
}

// pick_dir_async opens a non-blocking OS folder/tree picker (`Open_Directory`).
pick_dir_async :: proc(h: ^Host, opts: Pick_Options = {}) -> (Pick_Request_Id, plug.Error) {
	return launch_pick(h, .Open_Directory, opts)
}

// pick_poll pops the oldest completed picker result without blocking.
pick_poll :: proc(h: ^Host) -> (Pick_Result, bool) {
	if h == nil { return {}, false }
	sync.mutex_lock(&h.pick_mu)
	defer sync.mutex_unlock(&h.pick_mu)
	if len(h.pick_done) == 0 { return {}, false }
	r := h.pick_done[0]
	ordered_remove(&h.pick_done, 0)
	return r, true
}

// pick_take removes and returns the completed picker result for `id` without
// blocking.
pick_take :: proc(h: ^Host, id: Pick_Request_Id) -> (Pick_Result, bool) {
	if h == nil || id == 0 { return {}, false }
	sync.mutex_lock(&h.pick_mu)
	defer sync.mutex_unlock(&h.pick_mu)
	for r, i in h.pick_done {
		if r.id == id {
			ordered_remove(&h.pick_done, i)
			return r, true
		}
	}
	return {}, false
}

@(private)
register_file_picker :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "file_picker", "open_async", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		id, err := pick_files_async(cast(^Host)user, {
			multi              = arg_bool(args, "multiple", false),
			persist_permission = arg_bool(args, "persist_permission", false),
		})
		if err.kind != .None { return nil, err }
		return i64(id), {}
	}, h)
	plug.register_method(reg, "file_picker", "save_async", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		sug, _ := arg_str(args, "suggested_name")
		id, err := save_file_async(cast(^Host)user, {
			suggested_name     = sug,
			persist_permission = arg_bool(args, "persist_permission", false),
		})
		if err.kind != .None { return nil, err }
		return i64(id), {}
	}, h)
	plug.register_method(reg, "file_picker", "pick_dir_async", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		id, err := pick_dir_async(cast(^Host)user, {
			persist_permission = arg_bool(args, "persist_permission", false),
		})
		if err.kind != .None { return nil, err }
		return i64(id), {}
	}, h)
}

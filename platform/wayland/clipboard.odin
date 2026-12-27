package wayland

// Clipboard and primary selection over wl_data_device_manager and
// optional zwp_primary_selection_device_manager_v1 (plan §7).
// Distinct errors: Unsupported (protocol/device absent) vs
// Not_Available (no usable offer). Primary selection is never
// published empty. Reads run after the frame with a bounded 1 s
// clipboard / 5 s drag-and-drop poll; never mid-build.

import "core:mem"
import "core:time"
import "core:sys/linux"
import "core:sys/posix"
import "base:runtime"

Clipboard_Error :: enum u8 { None, Unsupported, Not_Available, Io_Error }

@(private)
Offer_Info :: struct {
	utf8:           bool, // text/plain;charset=utf-8 offered
	plain:          bool, // text/plain offered
	utf8_string:    bool, // UTF8_STRING offered
	legacy_text:    bool, // TEXT offered
	uri_list:       bool, // text/uri-list offered
	source_actions: u32,  // drag source dnd_action mask (v3)
	action:         u32,  // compositor-selected dnd_action (v3)
}

@(private)
Offer_Entry :: struct {
	proxy:   rawptr,
	info:    ^Offer_Info,
	primary: bool,
}

@(private)
Pending_Write :: struct {
	fd:       i32,
	data:     []u8,
	off:      int,
	deadline: time.Tick,
}

@(private)
Pending_Write_End :: enum u8 { Waiting, Done, Expired, Failed }

@(private)
PIPE_BUF :: 4096
PAYLOAD_WRITE_TIMEOUT :: 5 * time.Second
CLIPBOARD_READ_TIMEOUT_MS :: i32(1000)
DND_READ_TIMEOUT_MS :: i32(5000)

@(private)
Clip_Source :: struct {
	disp:    ^Display,
	data:    []u8,
	primary: bool,
	proxy:   rawptr,
}

// optional_protocols_setup binds seat-dependent optional devices
// (clipboard data devices, primary selection, text input) once the
// globals they need have arrived. Idempotent.
optional_protocols_setup :: proc(disp: ^Display) {
	if disp == nil { return }
	clipboard_setup(disp)
	ime_setup(disp)
	cursor_shape_setup(disp)
	relative_pointer_setup(disp)
	tablet_setup(disp)
}

@(private = "file")
clipboard_setup :: proc(disp: ^Display) {
	if disp.data_device == nil && disp.data_device_mgr != nil && disp.seat != nil {
		disp.data_device = wl_data_device_manager_get_data_device(disp.data_device_mgr, disp.seat)
		if disp.data_device != nil {
			wl_proxy_set_user_data(disp.data_device, disp)
			wl_proxy_add_listener(disp.data_device, &data_device_listener, disp)
		}
	}
	if disp.primary_device == nil && disp.primary_mgr != nil && disp.seat != nil {
		disp.primary_device = zwp_primary_selection_device_manager_v1_get_device(disp.primary_mgr, disp.seat)
		if disp.primary_device != nil {
			wl_proxy_set_user_data(disp.primary_device, disp)
			wl_proxy_add_listener(disp.primary_device, &primary_device_listener, disp)
		}
	}
}

clipboard_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	cleanup_tracked_offers(disp, nil)
	if disp.clip_offer != nil { wl_data_offer_destroy(disp.clip_offer) }
	if disp.clip_offer_info != nil { free(disp.clip_offer_info, disp.allocator) }
	disp.clip_offer = nil
	disp.clip_offer_info = nil
	if disp.primary_offer != nil { zwp_primary_selection_offer_v1_destroy(disp.primary_offer) }
	if disp.primary_offer_info != nil { free(disp.primary_offer_info, disp.allocator) }
	disp.primary_offer = nil
	disp.primary_offer_info = nil
	if disp.clip_source != nil { destroy_clip_source(disp, disp.clip_source); disp.clip_source = nil }
	if disp.primary_source != nil { destroy_clip_source(disp, disp.primary_source); disp.primary_source = nil }
	delete(disp.offers)
	if disp.data_device != nil { wl_proxy_destroy(disp.data_device); disp.data_device = nil }
	if disp.primary_device != nil { zwp_primary_selection_device_v1_destroy(disp.primary_device); disp.primary_device = nil }
}

@(private)
track_offer :: proc(disp: ^Display, proxy: rawptr, info: ^Offer_Info, primary: bool) {
	append(&disp.offers, Offer_Entry{proxy = proxy, info = info, primary = primary})
}

@(private)
take_offer :: proc(disp: ^Display, proxy: rawptr) -> ^Offer_Info {
	if disp == nil || proxy == nil { return nil }
	for i in 0..<len(disp.offers) {
		if disp.offers[i].proxy == proxy {
			info := disp.offers[i].info
			ordered_remove(&disp.offers, i)
			return info
		}
	}
	return nil
}

@(private)
destroy_offer_proxy :: proc(proxy: rawptr, primary: bool) {
	if proxy == nil { return }
	if primary {
		zwp_primary_selection_offer_v1_destroy(cast(^zwp_primary_selection_offer_v1)proxy)
	} else {
		wl_data_offer_destroy(cast(^wl_data_offer)proxy)
	}
}

// cleanup_tracked_offers destroys unadopted offers other than `keep`
// (offers entering libdecor chrome or ignored selections never leak).
@(private)
cleanup_tracked_offers :: proc(disp: ^Display, keep: rawptr) {
	if disp == nil { return }
	i := 0
	for i < len(disp.offers) {
		e := disp.offers[i]
		if e.proxy == keep || e.proxy == rawptr(disp.clip_offer) || e.proxy == rawptr(disp.drag_offer) || e.proxy == rawptr(disp.primary_offer) {
			i += 1
			continue
		}
		destroy_offer_proxy(e.proxy, e.primary)
		if e.info != nil { free(e.info, disp.allocator) }
		ordered_remove(&disp.offers, i)
	}
}

@(private = "file")
destroy_clip_source :: proc(disp: ^Display, cs: ^Clip_Source) {
	if cs.proxy != nil {
		if cs.primary {
			zwp_primary_selection_source_v1_destroy(cast(^zwp_primary_selection_source_v1)cs.proxy)
		} else {
			wl_data_source_destroy(cast(^wl_data_source)cs.proxy)
		}
	}
	if cs.data != nil { delete(cs.data, disp.allocator) }
	free(cs, disp.allocator)
}

// --- incoming offers --------------------------------------------------------

@(private = "file")
note_offer_mime :: proc(info: ^Offer_Info, mime: cstring) {
	if info == nil || mime == nil { return }
	if cstr_eq(mime, "text/plain;charset=utf-8") {
		info.utf8 = true
	} else if cstr_eq(mime, "text/plain") {
		info.plain = true
	} else if cstr_eq(mime, "UTF8_STRING") {
		info.utf8_string = true
	} else if cstr_eq(mime, "TEXT") {
		info.legacy_text = true
	} else if cstr_eq(mime, "text/uri-list") {
		info.uri_list = true
	}
}

on_data_offer_mime :: proc "c" (data: rawptr, offer: ^wl_data_offer, mime: cstring) {
	context = runtime.default_context()
	note_offer_mime(cast(^Offer_Info)data, mime)
}

on_data_offer_source_actions :: proc "c" (data: rawptr, offer: ^wl_data_offer, actions: u32) {
	context = runtime.default_context()
	info := cast(^Offer_Info)data
	if info != nil { info.source_actions = actions }
}

on_data_offer_action :: proc "c" (data: rawptr, offer: ^wl_data_offer, action: u32) {
	context = runtime.default_context()
	info := cast(^Offer_Info)data
	if info != nil { info.action = action }
}

data_offer_listener := Data_Offer_Listener{on_data_offer_mime, on_data_offer_source_actions, on_data_offer_action}

on_dd_data_offer :: proc "c" (data: rawptr, dev: ^wl_data_device, offer: ^wl_data_offer) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || offer == nil { return }
	info := new(Offer_Info, disp.allocator)
	wl_proxy_set_user_data(offer, info)
	wl_proxy_add_listener(offer, &data_offer_listener, info)
	track_offer(disp, rawptr(offer), info, false)
}

on_dd_selection :: proc "c" (data: rawptr, dev: ^wl_data_device, id: ^wl_data_offer) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	if disp.clip_offer != nil {
		wl_data_offer_destroy(disp.clip_offer)
		if disp.clip_offer_info != nil { free(disp.clip_offer_info, disp.allocator) }
		disp.clip_offer = nil
		disp.clip_offer_info = nil
	}
	if id != nil {
		disp.clip_offer = id
		info := take_offer(disp, rawptr(id))
		if info == nil { info = cast(^Offer_Info)wl_proxy_get_user_data(id) }
		disp.clip_offer_info = info
	}
	cleanup_tracked_offers(disp, rawptr(id))
}

// on_dd_enter/motion/leave/drop live in dnd.odin.
data_device_listener := Data_Device_Listener{
	on_dd_data_offer, on_dd_enter, on_dd_leave, on_dd_motion, on_dd_drop, on_dd_selection,
}

on_po_offer_mime :: proc "c" (data: rawptr, offer: ^zwp_primary_selection_offer_v1, mime: cstring) {
	context = runtime.default_context()
	note_offer_mime(cast(^Offer_Info)data, mime)
}

primary_offer_listener := Primary_Offer_Listener{on_po_offer_mime}

on_pd_data_offer :: proc "c" (data: rawptr, dev: ^zwp_primary_selection_device_v1, offer: ^zwp_primary_selection_offer_v1) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || offer == nil { return }
	info := new(Offer_Info, disp.allocator)
	wl_proxy_set_user_data(offer, info)
	wl_proxy_add_listener(offer, &primary_offer_listener, info)
	track_offer(disp, rawptr(offer), info, true)
}

on_pd_selection :: proc "c" (data: rawptr, dev: ^zwp_primary_selection_device_v1, id: ^zwp_primary_selection_offer_v1) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	if disp.primary_offer != nil {
		zwp_primary_selection_offer_v1_destroy(disp.primary_offer)
		if disp.primary_offer_info != nil { free(disp.primary_offer_info, disp.allocator) }
		disp.primary_offer = nil
		disp.primary_offer_info = nil
	}
	if id != nil {
		disp.primary_offer = id
		info := take_offer(disp, rawptr(id))
		if info == nil { info = cast(^Offer_Info)wl_proxy_get_user_data(id) }
		disp.primary_offer_info = info
	}
	cleanup_tracked_offers(disp, rawptr(id))
}

primary_device_listener := Primary_Device_Listener{on_pd_data_offer, on_pd_selection}

// --- outgoing sources -------------------------------------------------------

@(private)
write_pipe_progress :: proc(disp: ^Display, pw: ^Pending_Write) -> Pending_Write_End {
	for {
		if pw.off >= len(pw.data) { return .Done }
		end := min(len(pw.data), pw.off + PIPE_BUF)
		n, err := linux.write(linux.Fd(pw.fd), pw.data[pw.off:end])
		if n > 0 { pw.off += n }
		if err != .NONE {
			if err == .EINTR { continue }
			if err == .EAGAIN || err == .EWOULDBLOCK {
				if time.tick_diff(pw.deadline, time.tick_now()) >= 0 { return .Expired }
				return .Waiting
			}
			if err == .EPIPE { return .Done }
			return .Failed
		}
		if n <= 0 { return .Failed }
	}
}

@(private)
close_pending_write :: proc(disp: ^Display, pw: ^Pending_Write) {
	if pw.fd >= 0 { _ = close(pw.fd) }
	if pw.data != nil { delete(pw.data, disp.allocator) }
	pw.fd = -1
	pw.data = nil
}

// start_pipe_write starts non-blocking delivery of `data` to the reader fd: the
// first chunk goes out now, the rest is queued on the display's poll set.
@(private)
start_pipe_write :: proc(disp: ^Display, fd: i32, data: []u8) {
	if disp == nil { _ = close(fd); return }
	if fl, ferr := linux.fcntl_getfl(linux.Fd(fd), linux.F_GETFL); ferr == .NONE {
		_ = linux.fcntl_setfl(linux.Fd(fd), linux.F_SETFL, fl | {.NONBLOCK})
	}
	if len(data) == 0 { _ = close(fd); return }
	cp := make([]u8, len(data), disp.allocator)
	copy(cp, data)
	pw := Pending_Write{fd = fd, data = cp, off = 0, deadline = time.tick_add(time.tick_now(), PAYLOAD_WRITE_TIMEOUT)}
	switch write_pipe_progress(disp, &pw) {
	case .Done:
		close_pending_write(disp, &pw)
	case .Waiting:
		append(&disp.pending_writes, pw)
	case .Expired, .Failed:
		close_pending_write(disp, &pw)
	}
}

@(private)
service_pending_writes :: proc(disp: ^Display) {
	if disp == nil { return }
	i := 0
	for i < len(disp.pending_writes) {
		pw := &disp.pending_writes[i]
		if write_pipe_progress(disp, pw) == .Waiting {
			i += 1
			continue
		}
		close_pending_write(disp, pw)
		ordered_remove(&disp.pending_writes, i)
	}
}

@(private)
pending_write_timeout_ms :: proc(disp: ^Display) -> i32 {
	if disp == nil || len(disp.pending_writes) == 0 { return -1 }
	best := i32(-1)
	now := time.tick_now()
	for pw in disp.pending_writes {
		rem_f := time.duration_milliseconds(time.tick_diff(now, pw.deadline))
		rem := rem_f <= 0 ? i32(0) : i32(rem_f) + 1
		if best < 0 || rem < best { best = rem }
	}
	return best
}

on_data_source_target :: proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring) { _ = data; _ = src; _ = mime }
on_data_source_send :: proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring, fd: i32) {
	context = runtime.default_context()
	cs := cast(^Clip_Source)data
	if cs != nil && cs.disp != nil && cs.data != nil {
		start_pipe_write(cs.disp, fd, cs.data)
	} else {
		_ = close(fd)
	}
}
on_data_source_cancelled :: proc "c" (data: rawptr, src: ^wl_data_source) {
	context = runtime.default_context()
	cs := cast(^Clip_Source)data
	if cs == nil || cs.disp == nil { return }
	disp := cs.disp
	if disp.clip_source == cs { disp.clip_source = nil }
	destroy_clip_source(disp, cs)
}
on_data_source_drop_performed :: proc "c" (data: rawptr, src: ^wl_data_source) { _ = data; _ = src }
on_data_source_finished :: proc "c" (data: rawptr, src: ^wl_data_source) { _ = data; _ = src }
on_data_source_action :: proc "c" (data: rawptr, src: ^wl_data_source, action: u32) { _ = data; _ = src; _ = action }

data_source_listener := Data_Source_Listener{
	on_data_source_target, on_data_source_send, on_data_source_cancelled,
	on_data_source_drop_performed, on_data_source_finished, on_data_source_action,
}

on_primary_source_send :: proc "c" (data: rawptr, src: ^zwp_primary_selection_source_v1, mime: cstring, fd: i32) {
	context = runtime.default_context()
	cs := cast(^Clip_Source)data
	if cs != nil && cs.disp != nil && cs.data != nil {
		start_pipe_write(cs.disp, fd, cs.data)
	} else {
		_ = close(fd)
	}
}
on_primary_source_cancelled :: proc "c" (data: rawptr, src: ^zwp_primary_selection_source_v1) {
	context = runtime.default_context()
	cs := cast(^Clip_Source)data
	if cs == nil || cs.disp == nil { return }
	disp := cs.disp
	if disp.primary_source == cs { disp.primary_source = nil }
	destroy_clip_source(disp, cs)
}

primary_source_listener := Primary_Source_Listener{on_primary_source_send, on_primary_source_cancelled}

// offer_read_text runs the bounded pipe/poll receive for any data offer
// (selection or drag-and-drop). The poll set also pumps the display socket
// and pending source writes so a self-owned transfer completes without
// waiting on the peer. Returns an allocator-owned string on success; the
// caller frees non-empty results with the same allocator.
@(private)
offer_read_text :: proc(disp: ^Display, offer_proxy: rawptr, primary: bool, mime: cstring, allocator: mem.Allocator, timeout_ms: i32 = CLIPBOARD_READ_TIMEOUT_MS) -> (string, Clipboard_Error) {
	fds: [2]i32
	raw_fds: [2]linux.Fd
	if linux.pipe2(&raw_fds, {.CLOEXEC}) != .NONE { return "", .Io_Error }
	// non-blocking only on our read end: the peer receives a blocking write fd
	if fl, ferr := linux.fcntl_getfl(raw_fds[0], linux.F_GETFL); ferr == .NONE {
		_ = linux.fcntl_setfl(raw_fds[0], linux.F_SETFL, fl | {.NONBLOCK})
	}
	fds[0] = i32(raw_fds[0])
	fds[1] = i32(raw_fds[1])
	if primary {
		zwp_primary_selection_offer_v1_receive(cast(^zwp_primary_selection_offer_v1)offer_proxy, mime, fds[1])
	} else {
		wl_data_offer_receive(cast(^wl_data_offer)offer_proxy, mime, fds[1])
	}
	_ = close(fds[1])
	_ = wl_display_flush(disp.d)

	buf := make([dynamic]u8, allocator)
	start := time.tick_now()
	timed_out := false
	io_err := false
	for {
		elapsed := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
		rem := i32(timeout_ms - i32(elapsed))
		if rem <= 0 { timed_out = true; break }
		pfds: [16]Poll_Fd
		np := 0
		pfds[np] = Poll_Fd{fd = posix.FD(fds[0]), events = {.IN}}
		np += 1
		dfd := wl_display_get_fd(disp.d)
		want_out := false
		if frc := wl_display_flush(disp.d); frc < 0 {
			want_out = classify_flush(frc, posix.errno()) == .Would_Block
		}
		di := -1
		if dfd >= 0 {
			di = np
			events: posix.Poll_Event = {.IN}
			if want_out { events += {.OUT} }
			pfds[np] = Poll_Fd{fd = posix.FD(dfd), events = events}
			np += 1
		}
		for pw in disp.pending_writes {
			if np >= len(pfds) { break }
			pfds[np] = Poll_Fd{fd = posix.FD(pw.fd), events = {.OUT}}
			np += 1
		}
		n := poll(&pfds[0], posix.nfds_t(np), rem)
		if n < 0 {
			if classify_poll(n, posix.errno()) == .Interrupted { continue }
			io_err = true
			break
		}
		if n == 0 { timed_out = true; break }
		if di >= 0 && pfds[di].revents != {} {
			if pfds[di].revents & {.IN, .HUP} != {} {
				if wl_display_prepare_read(disp.d) == 0 {
					if wl_display_read_events(disp.d) < 0 { io_err = true; break }
				}
			}
			_ = wl_display_dispatch_pending(disp.d)
			if .OUT in pfds[di].revents {
				frc := wl_display_flush(disp.d)
				if classify_flush(frc, frc < 0 ? posix.errno() : .NONE) == .Error { io_err = true; break }
			}
		}
		service_pending_writes(disp)
		if pfds[0].revents & {.IN, .HUP, .ERR} == {} { continue }
		tmp: [4096]u8
		eof := false
		for {
			r, rerr := linux.read(linux.Fd(fds[0]), tmp[:])
			if r > 0 {
				append(&buf, ..tmp[:r])
			} else if r == 0 && rerr == .NONE {
				eof = true
				break
			} else if rerr == .EINTR {
				continue
			} else if rerr == .EAGAIN {
				break
			} else {
				io_err = true
				break
			}
		}
		if eof || io_err { break }
	}
	_ = close(fds[0])
	if timed_out || io_err {
		delete(buf)
		return "", .Io_Error
	}
	return string(buf[:]), .None
}

// --- public API -------------------------------------------------------------

// clipboard_read reads the current clipboard (or primary selection)
// into an allocator-owned string (free with that allocator). Returns
// Unsupported when the protocol/device is absent, Not_Available when
// no text/plain offer exists, and Io_Error when the transfer fails or
// exceeds the 1 s bound. Call after the frame, never mid-build.
clipboard_read :: proc(disp: ^Display, primary: bool, allocator: mem.Allocator) -> (string, Clipboard_Error) {
	if disp == nil { return "", .Unsupported }
	// Owned active selection: return our own bytes instead of opening a pipe
	// to ourselves.
	src := primary ? disp.primary_source : disp.clip_source
	if src != nil {
		out := make([]u8, len(src.data), allocator)
		copy(out, src.data)
		return string(out), .None
	}
	offer_proxy: rawptr
	info: ^Offer_Info
	if primary {
		if disp.primary_device == nil { return "", .Unsupported }
		offer_proxy = rawptr(disp.primary_offer)
		info = disp.primary_offer_info
	} else {
		if disp.data_device == nil { return "", .Unsupported }
		offer_proxy = rawptr(disp.clip_offer)
		info = disp.clip_offer_info
	}
	if offer_proxy == nil || info == nil { return "", .Not_Available }
	mime: cstring = nil
	if info.utf8 {
		mime = "text/plain;charset=utf-8"
	} else if info.utf8_string {
		mime = "UTF8_STRING"
	} else if info.plain {
		mime = "text/plain"
	} else if info.legacy_text {
		mime = "TEXT"
	} else {
		return "", .Not_Available
	}
	return offer_read_text(disp, offer_proxy, primary, mime, allocator)
}

// clipboard_write publishes `text` as the clipboard (or primary
// selection). Empty text on primary returns Not_Available (primary is
// never published empty). Returns Unsupported when the protocol/device
// is absent.
clipboard_write :: proc(disp: ^Display, text: string, primary: bool) -> Clipboard_Error {
	if disp == nil { return .Unsupported }
	if primary {
		if disp.primary_mgr == nil || disp.primary_device == nil { return .Unsupported }
		if len(text) == 0 { return .Not_Available }
	} else {
		if disp.data_device_mgr == nil || disp.data_device == nil { return .Unsupported }
	}

	cs := new(Clip_Source, disp.allocator)
	cs.disp = disp
	cs.primary = primary
	data := make([]u8, len(text), disp.allocator)
	copy(data, (transmute([]u8)text)[:len(text)])
	cs.data = data

	if primary {
		src := zwp_primary_selection_device_manager_v1_create_source(disp.primary_mgr)
		if src == nil { destroy_clip_source(disp, cs); return .Io_Error }
		cs.proxy = rawptr(src)
		wl_proxy_set_user_data(src, cs)
		wl_proxy_add_listener(src, &primary_source_listener, cs)
		zwp_primary_selection_source_v1_offer(src, "text/plain;charset=utf-8")
		zwp_primary_selection_source_v1_offer(src, "text/plain")
		old := disp.primary_source
		disp.primary_source = cs
		zwp_primary_selection_device_v1_set_selection(disp.primary_device, src, disp.last_input_serial)
		if old != nil { destroy_clip_source(disp, old) }
	} else {
		src := wl_data_device_manager_create_data_source(disp.data_device_mgr)
		if src == nil { destroy_clip_source(disp, cs); return .Io_Error }
		cs.proxy = rawptr(src)
		wl_proxy_set_user_data(src, cs)
		wl_proxy_add_listener(src, &data_source_listener, cs)
		wl_data_source_offer(src, "text/plain;charset=utf-8")
		wl_data_source_offer(src, "text/plain")
		old := disp.clip_source
		disp.clip_source = cs
		wl_data_device_set_selection(disp.data_device, src, disp.last_input_serial)
		if old != nil { destroy_clip_source(disp, old) }
	}
	_ = wl_display_flush(disp.d)
	return .None
}

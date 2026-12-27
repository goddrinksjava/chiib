package main

// video — desktop video player example using a 3-thread pipeline:
//   1. decode thread owns the FFmpeg Frame_Source: decodes video into a
//      3-slot reusable RGBA16F ring and audio into the PipeWire sink's
//      SPSC Sample_Ring (backpressure waits on a condvar with a 5 ms
//      timeout so pause/seek/close never hang).
//   2. PipeWire RT thread drains the ring and publishes playback clock.
//   3. UI/shell thread owns the streaming Vulkan texture, Media_Clock,
//      Timeline and HUD; video_texture_view schedules wake() at next PTS.
// The user is the visual/audio validator.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import ui "chiib:ui"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import video "chiib:video"
import ffmpeg "chiib:video/ffmpeg"
import img "chiib:images"
import a "chiib:audio"
import pw "chiib:audio/pipewire"

VIDEO_SLOTS :: 3

Slot_State :: enum u8 { Free, Writing, Queued, Consuming }

Video_Slot :: struct {
	rgba16f:     []byte, // w*h*8 linear premultiplied Rec.709 RGBA16F
	pts_ns:      i64,
	duration_ns: i64,
	sar_num:     i32,
	sar_den:     i32,
	w, h:        i32,
	serial:      u64,
	seq:         u64,
	primaries:   img.Primaries,
	trc:         img.Trc,
	yuv_matrix:  img.Yuv_Matrix,
	color_range: img.Color_Range,
	state:       Slot_State,
}

State :: struct {
	allocator: mem.Allocator,
	key:       sh.Window_Key,
	handle:    sh.Shell_Handle,

	// Decoder seam (owned exclusively by decode thread).
	source: video.Frame_Source,
	info:   video.Media_Info,

	// Audio sink (owned by PipeWire; interface accessed by UI/decode).
	sink:            ^pw.Sink,
	audio_iface:     a.Sink,
	audio_available: bool,

	// Shared decode/UI state protected by mutex (stop is atomic).
	mutex:            sync.Mutex,
	cond:             sync.Cond,
	stop_atomic:      u32,
	muted_atomic:     u32,
	slots:            [VIDEO_SLOTS]Video_Slot,
	want_seek_serial: u64,
	want_seek_ns:     i64,
	cur_serial:       u64,
	active_serial:    u64,
	next_seq:         u64,
	eof:              bool,
	decode_error:     video.Decode_Error,

	// UI-thread state.
	clock:          video.Media_Clock,
	timeline:       video.Timeline,
	stream_tex:     vk_backend.Tex_Handle,
	tex_valid:      bool,
	tex_w, tex_h:   i32,
	last_w, last_h: i32,
	last_primaries: img.Primaries,
	last_trc:       img.Trc,
	last_matrix:    img.Yuv_Matrix,
	last_range:     img.Color_Range,
	rebase_pending: bool,
	paused:         bool,
	muted:          bool,
	loop:           bool,

	// HUD strings (UI scratch buffers).
	line_time:   [96]u8,
	line_clock:  [96]u8,
	line_video:  [128]u8,
	line_stats:  [128]u8,
	line_error:  [128]u8,
	worker:      ^thread.Thread,
	closed:      bool,
}

audio_pos_proc :: proc(user: rawptr) -> (pos_ns: i64, valid: bool) {
	s := cast(^a.Sink)user
	if s == nil || s.vt == nil { return 0, false }
	sc := a.sink_clock(s^)
	if !sc.valid { return 0, false }
	return a.sink_position_ns(sc), true
}

slot_need_bytes :: proc(w, h: i32) -> int {
	if w <= 0 || h <= 0 { return 0 }
	return int(w) * int(h) * 8
}

// wait_decode_cond waits on the state condvar with a bounded timeout so
// stop/seek are noticed promptly while rings are full or at EOS.
@(private = "file")
wait_decode_cond :: proc(st: ^State) {
	sync.mutex_lock(&st.mutex)
	for sync.atomic_load(&st.stop_atomic) == 0 && st.want_seek_serial == st.cur_serial {
		_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 5 * time.Millisecond)
	}
	sync.mutex_unlock(&st.mutex)
}

// acquire_slot returns a Free slot marked Writing, or -1 when stopping or
// a seek request needs the decode thread.
@(private = "file")
acquire_video_slot :: proc(st: ^State) -> int {
	sync.mutex_lock(&st.mutex)
	defer sync.mutex_unlock(&st.mutex)
	for {
		if sync.atomic_load(&st.stop_atomic) != 0 { return -1 }
		if st.want_seek_serial != st.cur_serial { return -1 }
		for i in 0..<VIDEO_SLOTS {
			if st.slots[i].state == .Free {
				st.slots[i].state = .Writing
				return i
			}
		}
		_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 5 * time.Millisecond)
	}
}

@(private = "file")
count_queued_matching :: proc(st: ^State, serial: u64) -> int {
	n := 0
	for i in 0..<VIDEO_SLOTS {
		if st.slots[i].state == .Queued && st.slots[i].serial == serial && slot_need_bytes(st.slots[i].w, st.slots[i].h) > 0 && len(st.slots[i].rgba16f) == slot_need_bytes(st.slots[i].w, st.slots[i].h) {
			n += 1
		}
	}
	return n
}

decode_thread_proc :: proc(st: ^State) {
	for {
		if sync.atomic_load(&st.stop_atomic) != 0 { break }
		// Seek handshake: observe a newer seek serial, flush queued
		// slots, seek the decoder, then publish the completed serial.
		do_seek := false
		seek_target: i64
		seek_serial: u64
		sync.mutex_lock(&st.mutex)
		if st.want_seek_serial != st.cur_serial {
			do_seek = true
			seek_target = st.want_seek_ns
			seek_serial = st.want_seek_serial
			for i in 0..<VIDEO_SLOTS {
				if st.slots[i].state == .Queued { st.slots[i].state = .Free }
			}
		}
		sync.mutex_unlock(&st.mutex)
		if do_seek {
			err := st.source.vt.seek(st.source.user, seek_target)
			sync.mutex_lock(&st.mutex)
			st.cur_serial = seek_serial
			st.decode_error = err
			st.eof = err != .None
			sync.mutex_unlock(&st.mutex)
			sh.handle_request_frame(st.handle)
			continue
		}
		res, derr := st.source.vt.decode_step(st.source.user)
		if derr != .None {
			sync.mutex_lock(&st.mutex)
			st.decode_error = derr
			st.eof = true
			sync.mutex_unlock(&st.mutex)
			sh.handle_request_frame(st.handle)
			wait_decode_cond(st)
			continue
		}
		if res.kind == .Eof {
			sync.mutex_lock(&st.mutex)
			st.eof = true
			sync.mutex_unlock(&st.mutex)
			sh.handle_request_frame(st.handle)
			wait_decode_cond(st)
			continue
		}
		if res.kind == .Video {
			slot_idx := acquire_video_slot(st)
			if slot_idx < 0 { continue }
			slot := &st.slots[slot_idx]
			w := res.video.yuv.w
			h := res.video.yuv.h
			need := slot_need_bytes(w, h)
			if len(slot.rgba16f) != need {
				if slot.rgba16f != nil { delete(slot.rgba16f, st.allocator) }
				slot.rgba16f = make([]byte, need, st.allocator)
				if slot.rgba16f == nil {
					sync.mutex_lock(&st.mutex)
					slot.state = .Free
					st.decode_error = .Alloc_Failed
					st.eof = true
					sync.mutex_unlock(&st.mutex)
					sh.handle_request_frame(st.handle)
					continue
				}
			}
			cerr := img.convert_yuv_to_linear_into(res.video.yuv, slot.rgba16f)
			if cerr != .None {
				sync.mutex_lock(&st.mutex)
				slot.state = .Free
				st.decode_error = .Invalid_Data
				st.eof = true
				sync.mutex_unlock(&st.mutex)
				sh.handle_request_frame(st.handle)
				continue
			}
			sync.mutex_lock(&st.mutex)
			slot.pts_ns = res.video.pts_ns
			slot.duration_ns = res.video.duration_ns
			slot.sar_num = res.video.sar_num
			slot.sar_den = res.video.sar_den
			slot.w = w
			slot.h = h
			slot.primaries = res.video.yuv.primaries
			slot.trc = res.video.yuv.trc
			slot.yuv_matrix = res.video.yuv.yuv_matrix
			slot.color_range = res.video.yuv.color_range
			slot.serial = st.cur_serial
			st.next_seq += 1
			slot.seq = st.next_seq
			slot.state = .Queued
			was_empty := count_queued_matching(st, st.cur_serial) == 1
			sync.mutex_unlock(&st.mutex)
			if was_empty { sh.handle_request_frame(st.handle) }
			continue
		}
		// Audio: write into the sink's SPSC ring with bounded waits.
		if res.kind == .Audio {
			if !st.audio_available || st.sink == nil { continue }
			if sync.atomic_load(&st.muted_atomic) != 0 { continue }
			ch := int(res.audio.channels)
			if ch <= 0 { continue }
			samples := res.audio.samples_f32
			total_frames := len(samples) / ch
			written := 0
			for written < total_frames {
				if sync.atomic_load(&st.stop_atomic) != 0 { break }
				sync.mutex_lock(&st.mutex)
				if st.want_seek_serial != st.cur_serial {
					sync.mutex_unlock(&st.mutex)
					break
				}
				avail := a.sink_available_write_frames(st.audio_iface)
				if avail <= 0 {
					_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 5 * time.Millisecond)
					sync.mutex_unlock(&st.mutex)
					continue
				}
				sync.mutex_unlock(&st.mutex)
				n, werr := a.sink_write(st.audio_iface, samples[written * ch:])
				if werr != .None {
					break
				}
				if n <= 0 {
					time.sleep(time.Millisecond)
					continue
				}
				written += n
			}
		}
	}
}

// request_seek queues a seek handshake, resets the timeline, flushes the
// audio ring and pauses the clock until the first post-seek frame rebases.
request_seek :: proc(st: ^State, target_ns: i64) {
	target := target_ns
	if target < 0 { target = 0 }
	if st.info.duration_ns > 0 && target > st.info.duration_ns {
		target = st.info.duration_ns
	}
	sync.mutex_lock(&st.mutex)
	st.want_seek_serial += 1
	st.want_seek_ns = target
	st.active_serial = st.want_seek_serial
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
	video.timeline_reset(&st.timeline, false)
	st.rebase_pending = true
	if !st.paused { video.media_clock_pause(&st.clock) }
	if st.audio_available {
		_ = a.sink_flush(st.audio_iface)
	}
	sh.handle_request_frame(st.handle)
}

@(private = "file")
set_paused :: proc(st: ^State, paused: bool) {
	if st.paused == paused { return }
	st.paused = paused
	if paused {
		video.media_clock_pause(&st.clock)
		if st.audio_available && !st.muted { _ = a.sink_pause(st.audio_iface) }
	} else {
		if !st.rebase_pending { video.media_clock_resume(&st.clock) }
		if st.audio_available && !st.muted { _ = a.sink_resume(st.audio_iface) }
	}
}

@(private = "file")
set_muted :: proc(st: ^State, muted: bool) {
	if st.muted == muted { return }
	st.muted = muted
	sync.atomic_store(&st.muted_atomic, muted ? u32(1) : u32(0))
	if st.audio_available {
		if muted {
			_ = a.sink_flush(st.audio_iface)
			if !st.paused { _ = a.sink_pause(st.audio_iface) }
			video.media_clock_set_audio_active(&st.clock, false)
		} else {
			if !st.paused { _ = a.sink_resume(st.audio_iface) }
			video.media_clock_set_audio_active(&st.clock, true)
		}
	}
}

primaries_name :: proc(p: img.Primaries) -> string {
	switch p {
	case .Bt709: return "BT.709"
	case .Bt2020: return "BT.2020"
	case .P3: return "P3"
	case .Bt601_Ntsc: return "BT.601-NTSC"
	case .Bt601_Pal: return "BT.601-PAL"
	}
	return "?"
}

trc_name :: proc(trc: img.Trc) -> string {
	switch trc {
	case .Srgb: return "sRGB"
	case .Linear: return "Linear"
	case .Pq: return "PQ"
	case .Bt1886: return "BT.1886"
	case .Hlg: return "HLG"
	}
	return "?"
}

matrix_name :: proc(m: img.Yuv_Matrix) -> string {
	switch m {
	case .Bt709: return "BT.709"
	case .Bt601: return "BT.601"
	case .Bt2020_Ncl: return "BT.2020-NCL"
	}
	return "?"
}

range_name :: proc(r: img.Color_Range) -> string {
	return r == .Full ? "Full" : "Limited"
}

format_time :: proc(buf: []u8, raw_pts_ns, duration_ns: i64) -> string {
	pts_ns := raw_pts_ns
	if pts_ns < 0 { pts_ns = 0 }
	ms := pts_ns / 1_000_000
	secs := ms / 1000
	rem_ms := ms % 1000
	if duration_ns > 0 {
		dms := duration_ns / 1_000_000
		dsecs := dms / 1000
		drem := dms % 1000
		return fmt.bprintf(buf, "%02d:%02d.%03d / %02d:%02d.%03d", secs / 60, secs % 60, rem_ms, dsecs / 60, dsecs % 60, drem)
	}
	return fmt.bprintf(buf, "%02d:%02d.%03d / --:--.---", secs / 60, secs % 60, rem_ms)
}

@(private = "file")
Queued_Info :: struct {
	slot_idx:    int,
	pts_ns:      i64,
	duration_ns: i64,
	sar_num:     i32,
	sar_den:     i32,
	w, h:        i32,
	seq:         u64,
	primaries:   img.Primaries,
	trc:         img.Trc,
	yuv_matrix:  img.Yuv_Matrix,
	color_range: img.Color_Range,
}

multi_build :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, raw: rawptr) {
	st := cast(^State)raw
	// Keyboard controls.
	if ui.key_take(ctx, .Space, 0, 0) {
		set_paused(st, !st.paused)
		ui.wake_next_frame(ctx)
	}
	now_for_seek := st.timeline.has_current ? st.timeline.current_pts_ns : video.media_clock_now_ns(&st.clock)
	if ui.key_take(ctx, .Left, 0, 0) {
		request_seek(st, now_for_seek - 5_000_000_000)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Right, 0, 0) {
		request_seek(st, now_for_seek + 5_000_000_000)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Unknown, '0', 0) {
		request_seek(st, 0)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Unknown, 'm', 0) || ui.key_take(ctx, .Unknown, 'M', 0) {
		set_muted(st, !st.muted)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Unknown, 'l', 0) || ui.key_take(ctx, .Unknown, 'L', 0) {
		st.loop = !st.loop
		ui.wake_next_frame(ctx)
	}

	// Auto-loop once the final queued frame has been presented.
	if st.loop && !st.paused && !st.rebase_pending {
		sync.mutex_lock(&st.mutex)
		can_restart := st.eof && st.cur_serial == st.active_serial &&
			count_queued_matching(st, st.active_serial) == 0
		sync.mutex_unlock(&st.mutex)
		if can_restart { request_seek(st, 0) }
	}
	// Audio-only files have no video frame to trigger post-seek rebase.
	if !st.info.has_video && st.rebase_pending {
		sync.mutex_lock(&st.mutex)
		done := st.cur_serial == st.active_serial
		target := st.want_seek_ns
		sync.mutex_unlock(&st.mutex)
		if done {
			sink_pos: i64 = 0
			if st.audio_available && st.clock.audio_active && !st.muted {
				sc := a.sink_clock(st.audio_iface)
				if sc.valid { sink_pos = a.sink_position_ns(sc) }
			}
			video.media_clock_rebase(&st.clock, target, sink_pos)
			if !st.paused { video.media_clock_resume(&st.clock) }
			st.rebase_pending = false
		}
	}

	// Collect queued slots matching the active seek serial in FIFO order.
	pts_buf: [VIDEO_SLOTS]i64
	info_buf: [VIDEO_SLOTS]Queued_Info
	count := 0
	sync.mutex_lock(&st.mutex)
	for i in 0..<VIDEO_SLOTS {
		slot := &st.slots[i]
		if slot.state != .Queued || slot.serial != st.active_serial { continue }
		if slot_need_bytes(slot.w, slot.h) == 0 { continue }
		info_buf[count] = Queued_Info{
			slot_idx = i,
			pts_ns = slot.pts_ns,
			duration_ns = slot.duration_ns,
			sar_num = slot.sar_num,
			sar_den = slot.sar_den,
			w = slot.w,
			h = slot.h,
			seq = slot.seq,
			primaries = slot.primaries,
			trc = slot.trc,
			yuv_matrix = slot.yuv_matrix,
			color_range = slot.color_range,
		}
		count += 1
	}
	// Insertion sort by enqueue sequence (3 elements max).
	for i in 1..<count {
		key_info := info_buf[i]
		j := i - 1
		for j >= 0 && info_buf[j].seq > key_info.seq {
			info_buf[j + 1] = info_buf[j]
			j -= 1
		}
		info_buf[j + 1] = key_info
	}
	for i in 0..<count { pts_buf[i] = info_buf[i].pts_ns }
	eof_now := st.eof
	cur_serial_now := st.cur_serial
	sync.mutex_unlock(&st.mutex)

	now_ns := video.media_clock_now_ns(&st.clock)
	select_now := now_ns
	if st.rebase_pending && count > 0 {
		select_now = pts_buf[0]
	}
	decision := video.timeline_select(&st.timeline, select_now, pts_buf[:count])
	if decision.present_index >= 0 && count > 0 {
		pi := int(decision.present_index)
		if pi < count {
			selected_idx := info_buf[pi].slot_idx
			captured := false
			cap_pts: i64
			cap_w, cap_h: i32
			cap_sar_num, cap_sar_den: i32
			cap_primaries: img.Primaries
			cap_trc: img.Trc
			cap_matrix: img.Yuv_Matrix
			cap_range: img.Color_Range
			cap_buf: []byte
			sync.mutex_lock(&st.mutex)
			// dropped frames 0..<pi become free
			for i in 0..<pi {
				d := &st.slots[info_buf[i].slot_idx]
				if d.state == .Queued && d.serial == st.active_serial { d.state = .Free }
			}
			sel := &st.slots[selected_idx]
			if sel.state == .Queued && sel.serial == st.active_serial {
				sel.state = .Consuming
				captured = true
				cap_pts = sel.pts_ns
				cap_w = sel.w
				cap_h = sel.h
				cap_sar_num = sel.sar_num
				cap_sar_den = sel.sar_den
				cap_primaries = sel.primaries
				cap_trc = sel.trc
				cap_matrix = sel.yuv_matrix
				cap_range = sel.color_range
				cap_buf = sel.rgba16f
			}
			sync.mutex_unlock(&st.mutex)
			if captured {
				if st.rebase_pending {
					sink_pos: i64 = 0
					if st.audio_available && st.clock.audio_active && !st.muted {
						sc := a.sink_clock(st.audio_iface)
						if sc.valid { sink_pos = a.sink_position_ns(sc) }
					}
					video.media_clock_rebase(&st.clock, cap_pts, sink_pos)
					if !st.paused { video.media_clock_resume(&st.clock) }
					st.rebase_pending = false
					now_ns = cap_pts
				}
				// Recreate streaming texture if frame dimensions changed mid-stream.
				if st.tex_valid && (st.tex_w != cap_w || st.tex_h != cap_h) {
					sh.shell_texture_unregister(s, st.stream_tex)
					st.tex_valid = false
				}
				if !st.tex_valid && cap_w > 0 && cap_h > 0 {
					th, terr := sh.shell_texture_create_streaming(s, cap_w, cap_h)
					if terr == .None {
						st.stream_tex = th
						st.tex_w = cap_w
						st.tex_h = cap_h
						st.tex_valid = true
					}
				}
				if st.tex_valid {
					_ = sh.shell_texture_update_linear(s, st.stream_tex, cap_buf)
				}
				sync.mutex_lock(&st.mutex)
				sel2 := &st.slots[selected_idx]
				if sel2.state == .Consuming { sel2.state = .Free }
				sync.cond_broadcast(&st.cond)
				sync.mutex_unlock(&st.mutex)
				// Remember presented colorimetry for HUD.
				st.last_primaries = cap_primaries
				st.last_trc = cap_trc
				st.last_matrix = cap_matrix
				st.last_range = cap_range
				st.last_w = cap_w
				st.last_h = cap_h
			} else if pi > 0 {
				sync.cond_broadcast(&st.cond)
			}
		}
	}

	// HUD strings. The final VP9 frame is held to EOS (its PTS is 0.9 s
	// with 0.1 s duration; the container/audio tail reaches 1.008 s).
	queued_left := count
	if decision.present_index >= 0 { queued_left = count - (int(decision.present_index) + 1) }
	ended := eof_now && cur_serial_now == st.active_serial && !st.rebase_pending && queued_left == 0 && !st.loop
	playing := !st.paused && !ended
	clock_src := "Monotonic"
	if st.audio_available && !st.muted && st.clock.audio_active && !st.clock.audio_eos {
		sc := a.sink_clock(st.audio_iface)
		if sc.valid { clock_src = "PipeWire" }
	}
	state_word := st.paused ? "paused" : (ended ? "ended" : "playing")
	time_str := format_time(st.line_time[:], st.timeline.has_current ? st.timeline.current_pts_ns : now_ns, st.info.duration_ns)
	clock_line := fmt.bprintf(st.line_clock[:], "Clock: %s   PTS %s   %s%s", clock_src, time_str, state_word, st.muted ? " (muted)" : "")
	video_line: string
	if st.info.has_video {
		video_line = fmt.bprintf(st.line_video[:], "Texture (S5b)   %dx%d   %s %s %s %s", st.last_w, st.last_h,
			primaries_name(st.last_primaries), trc_name(st.last_trc), matrix_name(st.last_matrix), range_name(st.last_range))
	} else {
		video_line = fmt.bprintf(st.line_video[:], "Texture (S5b)   audio-only")
	}
	underruns := u64(0)
	if st.audio_available { underruns = a.sink_underrun_frames(st.audio_iface) }
	stats_line := fmt.bprintf(st.line_stats[:], "Dropped frames: %d   Audio underruns: %d frames   %s%s",
		st.timeline.dropped_frames, underruns, st.loop ? "loop" : "no-loop", st.info.has_audio ? "" : "   (no audio)")

	// UI declaration.
	root := ui.key_from(u64(key), "video_root")
	video_key := ui.key_from(root, "video_view")
	if ui.column_scope(ctx, ui.Options{
		key = root, width = ui.fill(), height = ui.fill(),
		bg = ui.rgb(18, 19, 23),
		pad = ui.pad_all(ui.dp(ctx, 8)), gap = ui.dp(ctx, 6),
	}) {
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "video_area"),
			width = ui.fill(1), height = ui.fill(1),
			bg = ui.rgb(0, 0, 0),
		}) {
			if st.info.has_video && st.tex_valid {
				nat_w, nat_h := video.display_dims(st.tex_w, st.tex_h, st.info.sar_num, st.info.sar_den)
				_ = video.video_texture_view(ctx, ui.Options{
					key = video_key, width = ui.fill(), height = ui.fill(),
				}, st.stream_tex.idx, st.stream_tex.gen, nat_w, nat_h,
					playing, now_ns, decision.next_due_ns, decision.has_next, ui.Texture_Fit.Fit)
			} else {
				ui.box(ctx, ui.Options{key = video_key, width = ui.fill(), height = ui.fill(), hit = .Ignore})
				ui.label(ctx, st.info.has_video ? "Preparing video..." : "No video stream", ui.Options{
					text_color = ui.rgb(160, 164, 176),
				})
			}
		} // video_area

		ui.label(ctx, clock_line, ui.Options{text_color = ui.rgb(225, 228, 236), font_size = ui.dp(ctx, 14)})
		ui.label(ctx, video_line, ui.Options{text_color = ui.rgb(170, 176, 190), font_size = ui.dp(ctx, 12)})
		ui.label(ctx, stats_line, ui.Options{text_color = ui.rgb(150, 156, 170), font_size = ui.dp(ctx, 12)})
		sync.mutex_lock(&st.mutex)
		err_now := st.decode_error
		sync.mutex_unlock(&st.mutex)
		if err_now != .None {
			err_line := fmt.bprintf(st.line_error[:], "Decode error: %v", err_now)
			ui.label(ctx, err_line, ui.Options{text_color = ui.rgb(240, 110, 110), font_size = ui.dp(ctx, 12)})
		}
	} // root
}

@(private = "file")
teardown :: proc(st: ^State, s: ^sh.Shell) {
	if st.closed { return }
	st.closed = true
	// 1. stop decode thread + broadcast condvar
	sync.atomic_store(&st.stop_atomic, u32(1))
	sync.mutex_lock(&st.mutex)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
	// 2. join decode thread
	if st.worker != nil {
		thread.join(st.worker)
		thread.destroy(st.worker)
		st.worker = nil
	}
	// 3. close audio sink
	if st.sink != nil {
		pw.sink_close(st.sink)
		st.sink = nil
		st.audio_available = false
	}
	// 4. close FFmpeg decoder
	if st.source.vt != nil && st.source.vt.close != nil && st.source.user != nil {
		st.source.vt.close(st.source.user)
		st.source = {}
	}
	// 5. unregister streaming texture and free ring slot buffers
	if st.tex_valid {
		sh.shell_texture_unregister(s, st.stream_tex)
		st.tex_valid = false
	}
	for i in 0..<VIDEO_SLOTS {
		if st.slots[i].rgba16f != nil {
			delete(st.slots[i].rgba16f, st.allocator)
			st.slots[i].rgba16f = nil
		}
	}
}

multi_close :: proc(s: ^sh.Shell, key: sh.Window_Key, raw: rawptr) -> sh.Close_Action {
	st := cast(^State)raw
	if key == st.key {
		teardown(st, s)
	}
	return .Close
}

main :: proc() {
	// CLI: video <file> [--muted] [--loop]
	path := ""
	muted_flag := false
	loop_flag := false
	args := os.args[1:]
	for arg in args {
		if arg == "--muted" {
			muted_flag = true
		} else if arg == "--loop" {
			loop_flag = true
		} else if len(arg) > 0 && arg[0] == '-' {
			fmt.eprintf("video: unknown option %s\n", arg)
			os.exit(2)
		} else if path == "" {
			path = arg
		}
	}
	if path == "" {
		fmt.eprintln("usage: video <file> [--muted] [--loop]")
		os.exit(2)
	}

	lib, lerr, diag := ffmpeg.load_library()
	if lerr != .None || lib == nil {
		fmt.eprintf("video: FFmpeg 9.x unavailable (%v): %s\n", lerr, diag)
		os.exit(1)
	}
	decoder, derr := ffmpeg.open(lib, path, ffmpeg.target_audio_default(), context.allocator)
	if derr != .None || decoder == nil {
		fmt.eprintf("video: could not open %s (%v)\n", path, derr)
		os.exit(1)
	}
	state: State
	state.allocator = context.allocator
	state.source = ffmpeg.as_frame_source(decoder)
	state.info = state.source.vt.info(state.source.user)
	state.muted = muted_flag
	state.loop = loop_flag
	sync.atomic_store(&state.muted_atomic, muted_flag ? u32(1) : u32(0))

	if state.info.has_audio {
		sink, serr := pw.sink_open(a.sink_config_default(), {}, context.allocator)
		if serr == .None && sink != nil {
			state.sink = sink
			state.audio_iface = pw.audio_sink(sink)
			state.audio_available = true
			if state.muted { _ = a.sink_pause(state.audio_iface) }
		} else {
			fmt.eprintf("video: PipeWire sink unavailable (%v); using monotonic clock\n", serr)
		}
	}
	video.media_clock_init(&state.clock, state.audio_available ? &state.audio_iface : nil, state.audio_available ? audio_pos_proc : nil)
	if state.audio_available && !state.muted {
		video.media_clock_set_audio_active(&state.clock, true)
	}
	state.rebase_pending = true

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("video: invalid --backend (expected auto|vulkan|software)")
		teardown(&state, nil)
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("video: shell init failed (%v)\n", err)
		teardown(&state, &s)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	key, werr := sh.shell_open_window(&s, "chiib video", "chiib-video", 960, 600, .Opaque)
	if werr != .None {
		fmt.eprintf("video: window failed (%v)\n", werr)
		teardown(&state, &s)
		os.exit(1)
	}
	state.key = key
	state.handle = sh.shell_handle(&s)

	// Preallocate video ring slots and streaming texture.
	if state.info.has_video && state.info.width > 0 && state.info.height > 0 {
		need := slot_need_bytes(state.info.width, state.info.height)
		for i in 0..<VIDEO_SLOTS {
			state.slots[i].rgba16f = make([]byte, need, context.allocator)
			state.slots[i].w = state.info.width
			state.slots[i].h = state.info.height
			if state.slots[i].rgba16f == nil {
				fmt.eprintln("video: out of memory allocating video ring")
				teardown(&state, &s)
				os.exit(1)
			}
		}
		th, terr := sh.shell_texture_create_streaming(&s, state.info.width, state.info.height)
		if terr != .None {
			fmt.eprintf("video: streaming texture create failed (%v)\n", terr)
			teardown(&state, &s)
			os.exit(1)
		}
		state.stream_tex = th
		state.tex_w = state.info.width
		state.tex_h = state.info.height
		state.tex_valid = true
		state.last_w = state.info.width
		state.last_h = state.info.height
		state.last_primaries = .Bt709
		state.last_trc = .Bt1886
		state.last_matrix = .Bt709
		state.last_range = .Limited
	}

	state.worker = thread.create_and_start_with_poly_data(&state, decode_thread_proc)
	if state.worker == nil {
		fmt.eprintln("video: failed to start decode thread")
		teardown(&state, &s)
		os.exit(1)
	}

	run_err := sh.shell_run_multi(&s, &state, multi_build, multi_close)
	teardown(&state, &s)
	if run_err != .None {
		fmt.eprintf("video: run failed (%v)\n", run_err)
		os.exit(1)
	}
}

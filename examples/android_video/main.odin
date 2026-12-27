#+build linux:android
package main

// android_video — Android hardware-accelerated video player using a 3-thread
// pipeline:
//   1. decode thread owns video.android Decoders (AMediaExtractor +
//      AMediaCodec: AHB AImageReader PRIVATE, or CPU ByteBuffer YUV) and
//      fills reusable frame slots; audio goes to the AAudio sink's ring.
//   2. AAudio RT callback drains the ring and publishes timestamps.
//   3. UI/Choreographer thread owns the streaming Vulkan texture,
//      Media_Clock, Timeline, overlay controls, HUD and modal; on_pause /
//      on_resume parks playback cleanly.
// The user is the visual/auditory validator.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"
import ui "chiib:ui"
import wdg "chiib:widgets"
import r "chiib:render"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import video "chiib:video"
import vandroid "chiib:video/android"
import img "chiib:images"
import a "chiib:audio"
import aaudio "chiib:audio/aaudio"
import and "chiib:platform/android"

VIDEO_SLOTS :: 6
AUDIO_MAX_LEAD_FRAMES :: 4800

Path_Mode :: enum u8 { Auto, Subsurface, Ahb_Texture, Cpu_Texture }
Display_Path :: enum u8 { Subsurface, Ahb_Texture, Cpu_Texture }

path_mode_name :: proc(m: Path_Mode) -> string {
	switch m {
	case .Auto: return "Auto"
	case .Subsurface: return "Subsurface"
	case .Ahb_Texture: return "AHB Texture"
	case .Cpu_Texture: return "CPU Texture"
	}
	return "?"
}

display_path_name :: proc(p: Display_Path) -> string {
	switch p {
	case .Subsurface: return "Subsurface (ASurfaceControl)"
	case .Ahb_Texture: return "AHB Zero-Copy Texture"
	case .Cpu_Texture: return "CPU Texture (YUV 4:2:0)"
	}
	return "?"
}
EXTERNAL_VIDEO_PATHS :: [2]string{
	"/storage/emulated/0/Android/data/org.chiib.video/files/test_video.mp4",
	"/storage/emulated/0/Android/data/org.chiib.video/files/test_video.webm",
}

Slot_State :: enum u8 { Free, Writing, Queued, Consuming }

Video_Slot :: struct {
	rgba16f:     []byte,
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
	is_ahb:      bool,
	ahb:         rawptr,
	ahb_image:   vandroid.Ahb_Image,
	ahb_fence_fd: i32,
	ahb_data_space: i32,
}

State :: struct {
	allocator: mem.Allocator,
	key:       sh.Window_Key,
	handle:    sh.Shell_Handle,

	source:      video.Frame_Source,
	source_cpu:  video.Frame_Source,
	source_ahb:  video.Frame_Source,
	cpu_decoder: ^vandroid.Decoder,
	ahb_decoder: ^vandroid.Decoder,
	cur_source_ahb: bool,
	desired_source_ahb: bool,
	ahb_decode_available: bool,
	info:        video.Media_Info,
	open_error:  video.Decode_Error,
	open_failed: bool,
	asset_used:  bool,

	path_mode:    Path_Mode,
	active_path:  Display_Path,
	applied_valid: bool,
	last_applied_mode: Path_Mode,
	sub_unavailable: bool,
	sub_id:       r.Subsurface_Id,
	sub_layer:    r.Subsurface_Layer,
	sub_presenter: sh.Subsurface_Presenter,
	sub_ok:       bool,
	sub_mutex:    sync.Mutex,
	sub_presenter_valid: bool,
	sub_fail_logged: bool,
	sub_failed:   bool,
	ahb_tex_failed: bool,
	tex_external: bool,
	ahb_tex_image: vandroid.Ahb_Image,
	need_path_wake: bool,

	sink:            ^aaudio.Sink,
	audio_iface:     a.Sink,
	audio_available: bool,
	silence:         []f32,

	mutex:            sync.Mutex,
	cond:             sync.Cond,
	stop_atomic:      u32,
	muted_atomic:     u32,
	paused_atomic:    u32,
	slots:            [VIDEO_SLOTS]Video_Slot,
	want_seek_serial: u64,
	want_seek_ns:     i64,
	cur_serial:       u64,
	active_serial:    u64,
	next_seq:         u64,
	audio_frames_written: u64,
	audio_play_base: u64,
	audio_eos_latched: bool,
	eof:              bool,
	decode_error:     video.Decode_Error,
	decode_paused:    bool,
	decode_one_after_seek: bool,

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
	lifecycle_auto_paused: bool,

	frame_count:     u64,
	last_logged_audio_ts: bool,
	logged_cpu_frame: bool,
	logged_ahb_frame: bool,
	logged_sub_frame: bool,
	decoded_video_frames: u64,
	decoded_audio_chunks: u64,
	log_build_tick: u64,

	line_time:  [96]u8,
	line_clock: [128]u8,
	line_video: [160]u8,
	line_stats: [160]u8,
	line_audio: [160]u8,
	line_caps:  [192]u8,
	line_error: [160]u8,
	modal:      wdg.Modal_State,

	worker: ^thread.Thread,
	closed: bool,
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

@(private = "file")
log_info :: proc(text: string) {
	buf: [256]u8
	n := min(len(text), len(buf) - 1)
	for i in 0..<n { buf[i] = text[i] }
	buf[n] = 0
	and.android_log_info(string(buf[:n]))
}

@(private = "file")
close_fence_fd :: proc(fd: i32) {
	if fd >= 0 { _ = linux.close(linux.Fd(fd)) }
}

@(private = "file")
Pending_Ahb_Release :: struct {
	image:    vandroid.Ahb_Image,
	fence_fd: i32,
}

@(private = "file")
slot_detach_ahb :: proc(slot: ^Video_Slot) -> Pending_Ahb_Release {
	out := Pending_Ahb_Release{image = slot.ahb_image, fence_fd = slot.ahb_fence_fd}
	slot.ahb_image = nil
	slot.ahb_fence_fd = -1
	slot.ahb = nil
	slot.is_ahb = false
	slot.ahb_data_space = 0
	return out
}

@(private = "file")
release_pending_ahb :: proc(r: Pending_Ahb_Release) {
	if r.fence_fd >= 0 { close_fence_fd(r.fence_fd) }
	if r.image != nil { vandroid.ahb_image_release(r.image) }
}

@(private = "file")
slot_release_ahb :: proc(slot: ^Video_Slot) {
	if slot == nil { return }
	release_pending_ahb(slot_detach_ahb(slot))
}

@(private = "file")
ahb_release_image_cb :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	vandroid.ahb_image_release(cast(vandroid.Ahb_Image)user)
}

@(private = "file")
ahb_retire_image_proc :: proc(user: rawptr) {
	vandroid.ahb_image_release(cast(vandroid.Ahb_Image)user)
}

@(private = "file")
release_ahb_texture :: proc(st: ^State, s: ^sh.Shell) {
	if st == nil || s == nil || !st.tex_valid { return }
	vk_backend.texture_unregister(&s.backend, st.stream_tex)
	if st.tex_external && st.ahb_tex_image != nil {
		vandroid.ahb_image_release(st.ahb_tex_image)
		st.ahb_tex_image = nil
	}
	st.tex_valid = false
	st.tex_external = false
}

@(private = "file")
wait_fence_fd :: proc(fd: i32, timeout_ms: i32 = 100) -> bool {
	if fd < 0 { return true }
	pfd := linux.Poll_Fd{fd = linux.Fd(fd), events = {.IN}}
	n, err := linux.poll([]linux.Poll_Fd{pfd}, timeout_ms)
	close_fence_fd(fd)
	if err != .NONE { return false }
	return n >= 0
}


@(private = "file")
wait_decode_cond :: proc(st: ^State) {
	sync.mutex_lock(&st.mutex)
	for sync.atomic_load(&st.stop_atomic) == 0 && st.want_seek_serial == st.cur_serial && !st.decode_paused {
		_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 5 * time.Millisecond)
	}
	sync.mutex_unlock(&st.mutex)
}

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
		slot := &st.slots[i]
		if slot.state != .Queued || slot.serial != serial { continue }
		if slot.is_ahb {
			if slot.ahb != nil { n += 1 }
			continue
		}
		need := slot_need_bytes(slot.w, slot.h)
		if need > 0 && len(slot.rgba16f) == need {
			n += 1
		}
	}
	return n
}

@(private = "file")
decode_thread_proc :: proc(st: ^State) {
	for {
		if sync.atomic_load(&st.stop_atomic) != 0 { break }
		// Park while paused unless a seek needs one post-seek preview frame.
		sync.mutex_lock(&st.mutex)
		for sync.atomic_load(&st.stop_atomic) == 0 && st.decode_paused &&
		      st.want_seek_serial == st.cur_serial && !st.decode_one_after_seek {
			_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 20 * time.Millisecond)
		}
		if sync.atomic_load(&st.stop_atomic) != 0 {
			sync.mutex_unlock(&st.mutex)
			break
		}
		do_seek := false
		seek_target: i64
		seek_serial: u64
		want_ahb_source := st.desired_source_ahb && st.ahb_decode_available
		released: [VIDEO_SLOTS]Pending_Ahb_Release
		released_count := 0
		if st.want_seek_serial != st.cur_serial {
			do_seek = true
			seek_target = st.want_seek_ns
			seek_serial = st.want_seek_serial
			for i in 0..<VIDEO_SLOTS {
				if st.slots[i].state == .Queued {
					released[released_count] = slot_detach_ahb(&st.slots[i])
					released_count += 1
					st.slots[i].state = .Free
				}
			}
		}
		sync.mutex_unlock(&st.mutex)
		for i in 0..<released_count { release_pending_ahb(released[i]) }
		if do_seek {
			if want_ahb_source != st.cur_source_ahb {
				if want_ahb_source && st.source_ahb.vt != nil {
					st.source = st.source_ahb
					st.cur_source_ahb = true
				} else if st.source_cpu.vt != nil {
					st.source = st.source_cpu
					st.cur_source_ahb = false
				}
			}
			err := st.source.vt.seek(st.source.user, seek_target)
			sync.mutex_lock(&st.mutex)
			st.cur_serial = seek_serial
			st.decode_error = err
			st.eof = err != .None
			if !st.info.has_video { st.decode_one_after_seek = false }
			sync.mutex_unlock(&st.mutex)
			sh.handle_request_frame(st.handle)
			continue
		}
		res, derr := st.source.vt.decode_step(st.source.user)
		if derr != .None {
			log_info(fmt.tprintf("player: decode step error %v", derr))
			sync.mutex_lock(&st.mutex)
			st.decode_error = derr
			st.eof = true
			st.decode_one_after_seek = false
			sync.mutex_unlock(&st.mutex)
			sh.handle_request_frame(st.handle)
			wait_decode_cond(st)
			continue
		}
		if res.kind == .Eof {
			sync.mutex_lock(&st.mutex)
			st.eof = true
			st.decode_one_after_seek = false
			sync.mutex_unlock(&st.mutex)
			log_info(fmt.tprintf("player: decode eof video=%d audio=%d", st.decoded_video_frames, st.decoded_audio_chunks))
			sh.handle_request_frame(st.handle)
			wait_decode_cond(st)
			continue
		}
		if res.kind == .Video {
			if st.cur_source_ahb {
				dec := cast(^vandroid.Decoder)st.source.user
				ahb_out, aok := vandroid.decoder_ahb_output(dec)
				if !aok {
					sync.mutex_lock(&st.mutex)
					st.decode_error = .Invalid_Data
					st.eof = true
					st.decode_one_after_seek = false
					sync.mutex_unlock(&st.mutex)
					sh.handle_request_frame(st.handle)
					continue
				}
				slot_idx := acquire_video_slot(st)
				if slot_idx < 0 {
					if ahb_out.image != nil { vandroid.ahb_image_release(ahb_out.image) }
					continue
				}
				slot := &st.slots[slot_idx]
				slot_release_ahb(slot)
				slot.is_ahb = true
				slot.ahb = ahb_out.ahb
				slot.ahb_image = ahb_out.image
				slot.ahb_fence_fd = -1
				if ahb_out.fence_fd >= 0 {
					dup_fd, derr := linux.dup(linux.Fd(ahb_out.fence_fd))
					if derr == .NONE { slot.ahb_fence_fd = i32(dup_fd) }
				}
				slot.ahb_data_space = ahb_out.data_space != 0 ? ahb_out.data_space : vandroid.android_data_space(ahb_out.color)
				sync.mutex_lock(&st.mutex)
				slot.pts_ns = res.video.pts_ns
				slot.duration_ns = res.video.duration_ns
				slot.sar_num = res.video.sar_num
				slot.sar_den = res.video.sar_den
				slot.w = ahb_out.w
				slot.h = ahb_out.h
				slot.primaries = ahb_out.color.primaries
				slot.trc = ahb_out.color.trc
				slot.yuv_matrix = ahb_out.color.yuv_matrix
				slot.color_range = ahb_out.color.color_range
				slot.serial = st.cur_serial
				st.next_seq += 1
				slot.seq = st.next_seq
				slot.state = .Queued
				was_empty := count_queued_matching(st, st.cur_serial) == 1
				st.decode_one_after_seek = false
				st.decoded_video_frames += 1
				sync.mutex_unlock(&st.mutex)
				if was_empty { sh.handle_request_frame(st.handle) }
				continue
			}
			slot_idx := acquire_video_slot(st)
			if slot_idx < 0 { continue }
			slot := &st.slots[slot_idx]
			slot_release_ahb(slot)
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
			st.decode_one_after_seek = false
			st.decoded_video_frames += 1
			sync.mutex_unlock(&st.mutex)
			if was_empty { sh.handle_request_frame(st.handle) }
			continue
		}
		// Audio chunk: write to AAudio ring with bounded waits; a pause
		// parks the writer until resume/seek/stop.
		if res.kind == .Audio {
			if !st.audio_available || st.sink == nil { continue }
			if sync.atomic_load(&st.paused_atomic) != 0 { continue }
			st.decoded_audio_chunks += 1
			ch := int(res.audio.channels)
			if ch <= 0 { continue }
			samples := res.audio.samples_f32
			total_frames := len(samples) / ch
			written := 0
			for written < total_frames {
				if sync.atomic_load(&st.stop_atomic) != 0 { break }
				sync.mutex_lock(&st.mutex)
				for sync.atomic_load(&st.stop_atomic) == 0 && st.decode_paused &&
				      st.want_seek_serial == st.cur_serial && !st.decode_one_after_seek {
					_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 20 * time.Millisecond)
				}
				if sync.atomic_load(&st.stop_atomic) != 0 {
					sync.mutex_unlock(&st.mutex)
					break
				}
				if st.want_seek_serial != st.cur_serial {
					sync.mutex_unlock(&st.mutex)
					break
				}
				// Keep the ring lead bounded (~100 ms) so audio stays the
				// master clock without starving video slot backpressure.
				lead := a.sample_ring_available_read_frames(&st.sink.ring)
				avail := a.sink_available_write_frames(st.audio_iface)
				if avail <= 0 || lead >= AUDIO_MAX_LEAD_FRAMES {
					_ = sync.cond_wait_with_timeout(&st.cond, &st.mutex, 5 * time.Millisecond)
					sync.mutex_unlock(&st.mutex)
					continue
				}
				muted := sync.atomic_load(&st.muted_atomic) != 0
				sync.mutex_unlock(&st.mutex)
				write_slice: []f32
				if muted {
					// Substitute equal-length silence so the ring frame
					// timeline stays aligned with media time while muted.
					write_slice = st.silence[:min(len(st.silence), (total_frames - written) * ch)]
				} else {
					write_slice = samples[written * ch:]
				}
				n, werr := a.sink_write(st.audio_iface, write_slice)
				if werr != .None { break }
				if n <= 0 {
					time.sleep(time.Millisecond)
					continue
				}
				written += n
				sync.mutex_lock(&st.mutex)
				st.audio_frames_written += u64(n)
				sync.mutex_unlock(&st.mutex)
			}
		}
	}
}

@(private = "file")
request_seek :: proc(st: ^State, target_ns: i64) {
	target := target_ns
	if target < 0 { target = 0 }
	if st.info.duration_ns > 0 && target > st.info.duration_ns { target = st.info.duration_ns }
	sync.mutex_lock(&st.mutex)
	st.want_seek_serial += 1
	st.want_seek_ns = target
	st.active_serial = st.want_seek_serial
	st.decode_one_after_seek = true
	st.audio_frames_written = 0
	st.audio_eos_latched = false
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
	video.timeline_reset(&st.timeline, false)
	st.rebase_pending = true
	if !st.paused { video.media_clock_pause(&st.clock) }
	if st.audio_available {
		_ = a.sink_flush(st.audio_iface)
		if sc := a.sink_clock(st.audio_iface); sc.valid { st.audio_play_base = sc.played_frames }
	}
	sh.handle_request_frame(st.handle)
	log_info(fmt.tprintf("player: seek -> %.3f s", f64(target) / 1_000_000_000.0))
}

@(private = "file")
set_paused :: proc(st: ^State, paused: bool) {
	if st.paused == paused { return }
	st.paused = paused
	sync.atomic_store(&st.paused_atomic, paused ? u32(1) : u32(0))
	if paused {
		video.media_clock_pause(&st.clock)
		if st.audio_available && !st.muted { _ = a.sink_pause(st.audio_iface) }
	} else {
		if !st.rebase_pending { video.media_clock_resume(&st.clock) }
		// Resume the sink even while muted (ring carries silence) so the
		// decode/audio pipeline stays drained.
		if st.audio_available { _ = a.sink_resume(st.audio_iface) }
	}
	sync.mutex_lock(&st.mutex)
	st.decode_paused = paused
	if paused { st.decode_one_after_seek = false }
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
	log_info(paused ? "player: paused (decode/audio parked)" : "player: playing")
}

@(private = "file")
set_muted :: proc(st: ^State, muted: bool) {
	if st.muted == muted { return }
	st.muted = muted
	sync.atomic_store(&st.muted_atomic, muted ? u32(1) : u32(0))
	if st.audio_available {
		if muted {
			// Sink keeps running with silence-substituted chunks; the clock
			// falls back to monotonic until unmuted.
			video.media_clock_set_audio_active(&st.clock, false)
		} else {
			if !st.eof { video.media_clock_set_audio_active(&st.clock, true) }
		}
	}
	log_info(muted ? "player: muted" : "player: unmuted")
}

@(private = "file")
lifecycle_pause :: proc(raw: rawptr) {
	st := cast(^State)raw
	if st == nil { return }
	log_info("player: lifecycle on_pause")
	if !st.paused {
		set_paused(st, true)
		st.lifecycle_auto_paused = true
	} else {
		st.lifecycle_auto_paused = false
	}
}

@(private = "file")
lifecycle_resume :: proc(raw: rawptr) {
	st := cast(^State)raw
	if st == nil { return }
	log_info("player: lifecycle on_resume")
	if st.lifecycle_auto_paused {
		st.lifecycle_auto_paused = false
		set_paused(st, false)
	}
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

@(private = "file")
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

@(private = "file")
trc_name :: proc(t: img.Trc) -> string {
	switch t {
	case .Srgb: return "sRGB"
	case .Linear: return "Linear"
	case .Pq: return "PQ"
	case .Bt1886: return "BT.1886"
	case .Hlg: return "HLG"
	}
	return "?"
}

@(private = "file")
matrix_name :: proc(m: img.Yuv_Matrix) -> string {
	switch m {
	case .Bt709: return "BT.709"
	case .Bt601: return "BT.601"
	case .Bt2020_Ncl: return "BT.2020-NCL"
	}
	return "?"
}

@(private = "file")
range_name :: proc(r: img.Color_Range) -> string {
	return r == .Full ? "Full" : "Limited"
}

@(private = "file")
open_media_source :: proc(ahb_mode: bool, allocator: mem.Allocator) -> (src: video.Frame_Source, dec: ^vandroid.Decoder, info: video.Media_Info, asset: bool, err: video.Decode_Error) {
	for path in EXTERNAL_VIDEO_PATHS {
		if f, oerr := os.open(path, os.O_RDONLY); oerr == nil {
			_ = os.close(f)
			d, derr := vandroid.open_file(path, vandroid.target_audio_default(), allocator, ahb_mode)
			if derr == .None && d != nil {
				src = vandroid.as_frame_source(d)
				dec = d
				info = src.vt.info(src.user)
				asset = false
				return src, dec, info, asset, .None
			}
			err = derr
		}
	}
	fd, fd_start, fd_length, ok := and.android_assets_open_fd("test_video.webm", allocator)
	if !ok { return {}, nil, {}, true, err != .None ? err : .Open_Failed }
	d, derr := vandroid.open_fd(fd, fd_start, fd_length, vandroid.target_audio_default(), allocator, ahb_mode)
	if derr != .None || d == nil {
		_ = linux.close(linux.Fd(fd))
		return {}, nil, {}, true, derr
	}
	src = vandroid.as_frame_source(d)
	dec = d
	info = src.vt.info(src.user)
	asset = true
	return src, dec, info, asset, .None
}

@(private = "file")
destroy_app_subsurface :: proc(st: ^State, s: ^sh.Shell) {
	if st == nil { return }
	sync.mutex_lock(&st.sub_mutex)
	st.sub_presenter_valid = false
	st.sub_presenter = {}
	sync.mutex_unlock(&st.sub_mutex)
	if st.sub_id != r.INVALID_SUBSURFACE {
		if s != nil { sh.shell_subsurface_destroy(s, st.key, st.sub_id) }
		log_info(fmt.tprintf("player: subsurface destroyed id=%d", u32(st.sub_id)))
		st.sub_id = r.INVALID_SUBSURFACE
	}
	st.sub_ok = false
}

@(private = "file")
ensure_app_subsurface :: proc(st: ^State, s: ^sh.Shell) -> bool {
	if st == nil || s == nil { return false }
	if st.sub_failed || st.sub_unavailable { return false }
	if st.sub_id != r.INVALID_SUBSURFACE {
		p, ok := sh.shell_subsurface_presenter(s, st.key, st.sub_id)
		if ok {
			sync.mutex_lock(&st.sub_mutex)
			st.sub_presenter = p
			st.sub_presenter_valid = true
			sync.mutex_unlock(&st.sub_mutex)
			st.sub_ok = true
			return true
		}
		// Surface was destroyed/recreated; drop stale id and create a new
		// ASurfaceControl under the fresh parent window.
		sync.mutex_lock(&st.sub_mutex)
		st.sub_presenter_valid = false
		st.sub_presenter = {}
		sync.mutex_unlock(&st.sub_mutex)
		st.sub_id = r.INVALID_SUBSURFACE
		st.sub_ok = false
	}
	layer := r.Subsurface_Layer.Underlay
	id, serr := sh.shell_subsurface_create(s, st.key, sh.Subsurface_Desc{layer = layer})
	if serr != .None && serr == .No_Alpha && st.path_mode == .Subsurface {
		// Emulator/opaque-surface fallback for the forced Subsurface mode:
		// exercise ASurfaceControl compositing as an Overlay layer.
		layer = .Overlay
		id, serr = sh.shell_subsurface_create(s, st.key, sh.Subsurface_Desc{layer = layer})
	}
	if serr != .None {
		st.sub_unavailable = true
		if !st.sub_fail_logged {
			st.sub_fail_logged = true
			log_info(fmt.tprintf("player: subsurface unavailable (%v)", serr))
		}
		return false
	}
	p, pok := sh.shell_subsurface_presenter(s, st.key, id)
	if !pok {
		sh.shell_subsurface_destroy(s, st.key, id)
		st.sub_unavailable = true
		return false
	}
	st.sub_id = id
	st.sub_layer = layer
	st.sub_ok = true
	st.sub_fail_logged = false
	sync.mutex_lock(&st.sub_mutex)
	st.sub_presenter = p
	st.sub_presenter_valid = true
	sync.mutex_unlock(&st.sub_mutex)
	log_info(fmt.tprintf("player: subsurface created id=%d layer=%s", u32(id), layer == .Underlay ? "Underlay" : "Overlay"))
	return true
}

@(private = "file")
apply_path_mode :: proc(st: ^State, s: ^sh.Shell) -> bool {
	if st == nil || s == nil { return false }
	mode_changed := !st.applied_valid || st.path_mode != st.last_applied_mode
	if mode_changed {
		st.last_applied_mode = st.path_mode
		st.sub_failed = false
		st.ahb_tex_failed = false
		st.sub_unavailable = false
		st.sub_fail_logged = false
	}
	ahb_decode := st.ahb_decode_available && st.ahb_decoder != nil
	ahb_vk := vk_backend.ahb_import_supported(&s.backend) && !st.ahb_tex_failed
	target := Display_Path.Cpu_Texture
	fallback_note := ""
	switch st.path_mode {
	case .Cpu_Texture:
		target = .Cpu_Texture
	case .Subsurface:
		if ahb_decode && ensure_app_subsurface(st, s) {
			target = .Subsurface
		} else {
			target = .Cpu_Texture
			fallback_note = "subsurface unavailable"
		}
	case .Ahb_Texture:
		if ahb_decode && ahb_vk {
			target = .Ahb_Texture
		} else {
			target = .Cpu_Texture
			fallback_note = "AHB texture unavailable"
		}
	case .Auto:
		if ahb_decode && ensure_app_subsurface(st, s) {
			target = .Subsurface
		} else if ahb_decode && ahb_vk {
			target = .Ahb_Texture
		} else {
			target = .Cpu_Texture
			if ahb_decode { fallback_note = "no subsurface alpha / AHB Vulkan" } else { fallback_note = "CPU decoder (no AHB mode)" }
		}
	}
	if target != .Subsurface && st.sub_id != r.INVALID_SUBSURFACE {
		destroy_app_subsurface(st, s)
	}
	if target != .Ahb_Texture && st.tex_valid && st.tex_external {
		release_ahb_texture(st, s)
	}
	changed := !st.applied_valid || target != st.active_path
	if !changed { return mode_changed }
	old_name := st.applied_valid ? display_path_name(st.active_path) : "none"
	st.active_path = target
	st.applied_valid = true
	desired_ahb := target != .Cpu_Texture && ahb_decode
	sync.mutex_lock(&st.mutex)
	st.desired_source_ahb = desired_ahb
	sync.mutex_unlock(&st.mutex)
	now := st.timeline.has_current ? st.timeline.current_pts_ns : video.media_clock_now_ns(&st.clock)
	if now < 0 { now = 0 }
	request_seek(st, now)
	if fallback_note != "" {
		log_info(fmt.tprintf("player: path req=%s active=%s (%s) [was %s]",
			path_mode_name(st.path_mode), display_path_name(target), fallback_note, old_name))
	} else {
		log_info(fmt.tprintf("player: path req=%s active=%s [was %s]",
			path_mode_name(st.path_mode), display_path_name(target), old_name))
	}
	return true
}

@(private = "file")
update_video_frame :: proc(st: ^State, s: ^sh.Shell) -> (video.Timeline_Decision, i64, bool, u64) {
	now_ns := video.media_clock_now_ns(&st.clock)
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
	// Insertion sort by enqueue sequence (at most 6).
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
	cur_serial_now := st.cur_serial
	eof_now := st.eof
	sync.mutex_unlock(&st.mutex)

	select_now := now_ns
	if st.rebase_pending && count > 0 { select_now = pts_buf[0] }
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
			cap_is_ahb: bool
			cap_ahb: rawptr
			cap_image: vandroid.Ahb_Image
			cap_fence: i32 = -1
			cap_ds: i32
			released: [VIDEO_SLOTS]Pending_Ahb_Release
			released_count := 0
			sync.mutex_lock(&st.mutex)
			for i in 0..<pi {
				d := &st.slots[info_buf[i].slot_idx]
				if d.state == .Queued && d.serial == st.active_serial {
					released[released_count] = slot_detach_ahb(d)
					released_count += 1
					d.state = .Free
				}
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
				cap_is_ahb = sel.is_ahb
				if sel.is_ahb {
					// Take ownership of the slot's AHB ref/fence for this
					// presentation; clear the slot so the final Free does not
					// double-release.
					cap_ahb = sel.ahb
					cap_image = sel.ahb_image
					cap_fence = sel.ahb_fence_fd
					cap_ds = sel.ahb_data_space
					sel.ahb = nil
					sel.ahb_image = nil
					sel.ahb_fence_fd = -1
					sel.is_ahb = false
					sel.ahb_data_space = 0
				}
			}
			sync.mutex_unlock(&st.mutex)
			for i in 0..<released_count { release_pending_ahb(released[i]) }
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
				path := st.active_path
				if path == .Subsurface {
					if !cap_is_ahb {
						if cap_fence >= 0 { close_fence_fd(cap_fence) }
					} else {
						presented := false
						sync.mutex_lock(&st.sub_mutex)
						if st.sub_presenter_valid && cap_image != nil {
							presented = sh.subsurface_presenter_present_ahb(st.sub_presenter, cap_ahb, cap_fence, cap_ds, cast(rawptr)cap_image, ahb_release_image_cb)
							cap_fence = -1 // consumed/closed by presenter
							if presented { cap_image = nil } // ownership moved to the presenter
						}
						sync.mutex_unlock(&st.sub_mutex)
						if !presented {
							if cap_fence >= 0 { close_fence_fd(cap_fence); cap_fence = -1 }
							st.sub_failed = true
							st.need_path_wake = true
							log_info("player: subsurface present failed; falling back")
						} else {
							if !st.logged_sub_frame {
								st.logged_sub_frame = true
								log_info(fmt.tprintf("player: first video frame %dx%d %s %s %s %s (Subsurface)%s",
									cap_w, cap_h, primaries_name(cap_primaries), trc_name(cap_trc),
									matrix_name(cap_matrix), range_name(cap_range),
									st.sub_layer == .Underlay ? " Underlay" : " Overlay"))
							}
							st.last_primaries = cap_primaries
							st.last_trc = cap_trc
							st.last_matrix = cap_matrix
							st.last_range = cap_range
							st.last_w = cap_w
							st.last_h = cap_h
						}
					}
					cap_ahb = nil
				} else if path == .Ahb_Texture {
					ok_tex := false
					if cap_is_ahb {
						if cap_fence >= 0 {
							_ = wait_fence_fd(cap_fence, 100)
							cap_fence = -1
						}
						if st.tex_valid && (!st.tex_external || st.tex_w != cap_w || st.tex_h != cap_h) {
							release_ahb_texture(st, s)
						}
						if !st.tex_valid {
							th, terr := vk_backend.texture_import_ahb(&s.backend, cap_ahb, cap_trc, cap_primaries)
							if terr == .None {
								st.stream_tex = th
								st.tex_w = cap_w
								st.tex_h = cap_h
								st.tex_valid = true
								st.tex_external = true
								ok_tex = true
								old_image := st.ahb_tex_image
								st.ahb_tex_image = cap_image
								cap_image = nil
								if old_image != nil { vandroid.ahb_image_release(old_image) }
							} else {
								log_info(fmt.tprintf("player: AHB texture import unavailable (%v)", terr))
							}
						} else {
							old_image := st.ahb_tex_image
							err := vk_backend.texture_update_ahb(&s.backend, st.stream_tex, cap_ahb,
								cast(rawptr)old_image, ahb_retire_image_proc)
							if err == .None {
								ok_tex = true
								st.ahb_tex_image = cap_image
								cap_image = nil
							} else {
								log_info(fmt.tprintf("player: AHB texture update failed (%v)", err))
							}
						}
					}
					if ok_tex {
						if !st.logged_ahb_frame {
							st.logged_ahb_frame = true
							log_info(fmt.tprintf("player: first video frame %dx%d %s %s %s %s (AHB Zero-Copy Texture)",
								cap_w, cap_h, primaries_name(cap_primaries), trc_name(cap_trc),
								matrix_name(cap_matrix), range_name(cap_range)))
						}
						st.last_primaries = cap_primaries
						st.last_trc = cap_trc
						st.last_matrix = cap_matrix
						st.last_range = cap_range
						st.last_w = cap_w
						st.last_h = cap_h
					} else {
						st.ahb_tex_failed = true
						st.need_path_wake = true
					}
					cap_ahb = nil
				} else {
					// CPU texture path consumes only YUV-converted slots.
					if cap_is_ahb {
						if cap_fence >= 0 { close_fence_fd(cap_fence); cap_fence = -1 }
						cap_ahb = nil
					} else {
						if st.tex_valid && (st.tex_external || st.tex_w != cap_w || st.tex_h != cap_h) {
							release_ahb_texture(st, s)
						}
						if !st.tex_valid && cap_w > 0 && cap_h > 0 {
							th, terr := vk_backend.texture_create_streaming(&s.backend, cap_w, cap_h)
							if terr == .None {
								st.stream_tex = th
								st.tex_w = cap_w
								st.tex_h = cap_h
								st.tex_valid = true
								st.tex_external = false
							} else {
								log_info("player: streaming texture create failed")
							}
						}
						if st.tex_valid {
							_ = vk_backend.texture_update_linear(&s.backend, st.stream_tex, cap_buf)
						}
						if !st.logged_cpu_frame {
							st.logged_cpu_frame = true
							log_info(fmt.tprintf("player: first video frame %dx%d %s %s %s %s (CPU Texture)",
								cap_w, cap_h, primaries_name(cap_primaries), trc_name(cap_trc),
								matrix_name(cap_matrix), range_name(cap_range)))
						}
						st.last_primaries = cap_primaries
						st.last_trc = cap_trc
						st.last_matrix = cap_matrix
						st.last_range = cap_range
						st.last_w = cap_w
						st.last_h = cap_h
					}
				}
				if cap_image != nil {
					vandroid.ahb_image_release(cap_image)
					cap_image = nil
				}
				if cap_fence >= 0 { close_fence_fd(cap_fence); cap_fence = -1 }
				sync.mutex_lock(&st.mutex)
				sel2 := &st.slots[selected_idx]
				if sel2.state == .Consuming { sel2.state = .Free }
				sync.cond_broadcast(&st.cond)
				sync.mutex_unlock(&st.mutex)
			} else if pi > 0 {
				sync.cond_broadcast(&st.cond)
			}
		}
	}
	return decision, now_ns, eof_now, cur_serial_now
}


build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	if st == nil { return }
	st.frame_count += 1
	st.log_build_tick += 1
	s := sh.shell_android_shell()
	if s == nil { return }
	// Hardware-key shortcuts (also used by emulator/adb validation).
	if ui.key_take(ctx, .Space, 0, 0) {
		set_paused(st, !st.paused)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Left, 0, 0) {
		seek_base := st.timeline.has_current ? st.timeline.current_pts_ns : video.media_clock_now_ns(&st.clock)
		request_seek(st, seek_base - 5_000_000_000)
		ui.wake_next_frame(ctx)
	}
	if ui.key_take(ctx, .Right, 0, 0) {
		seek_base := st.timeline.has_current ? st.timeline.current_pts_ns : video.media_clock_now_ns(&st.clock)
		request_seek(st, seek_base + 5_000_000_000)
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
		log_info(st.loop ? "player: loop on" : "player: loop off")
		ui.wake_next_frame(ctx)
	}
	theme := wdg.theme_dark()
	chip_st := wdg.chip_style_themed(ctx, &theme)
	ins := ui.safe_insets(ctx)
	root := ui.key_from(0, "android_video")
	root_pad := ui.Inset{
		l = ui.Px(ins.left) + ui.dp(ctx, 10),
		t = ui.Px(ins.top) + ui.dp(ctx, 8),
		r = ui.Px(ins.right) + ui.dp(ctx, 10),
		b = ui.Px(ins.bottom) + ui.dp(ctx, 8),
	}

	if !st.open_failed && st.info.has_video {
		if apply_path_mode(st, s) { ui.wake_next_frame(ctx) }
	}

	// Process the latest queued frame and update the presentation path.
	decision: video.Timeline_Decision
	now_ns: i64
	eof_now := false
	cur_serial_now := u64(0)
	if !st.open_failed && st.info.has_video {
		decision, now_ns, eof_now, cur_serial_now = update_video_frame(st, s)
		if st.need_path_wake {
			st.need_path_wake = false
			ui.wake_next_frame(ctx)
		}
		if st.active_path == .Subsurface && !st.paused && decision.has_next {
			ms := video.video_wake_delay_ms(now_ns, decision.next_due_ns)
			ui.wake(ctx, ctx.now_ms + ms)
		}
		// Hand the media clock from audio to monotonic fallback once every
		// written audio frame has been consumed from the sink ring (the
		// remaining stream-pipeline latency plays out on the monotonic
		// clock, matching the audible tail).
		if eof_now && cur_serial_now == st.active_serial && st.audio_available &&
		   !st.muted && st.clock.audio_active && !st.clock.audio_eos && !st.audio_eos_latched {
			sync.mutex_lock(&st.mutex)
			written := st.audio_frames_written
			sync.mutex_unlock(&st.mutex)
			sc := a.sink_clock(st.audio_iface)
			if sc.valid && written > 0 && sc.played_frames >= st.audio_play_base + written {
				video.media_clock_set_audio_eos(&st.clock)
				st.audio_eos_latched = true
				log_info("player: audio EOS -> monotonic clock fallback")
			}
		}
		// Auto-loop once all decoded video frames were presented.
		if st.loop && !st.paused && !st.rebase_pending && eof_now &&
		   cur_serial_now == st.active_serial {
			sync.mutex_lock(&st.mutex)
			queued_left := count_queued_matching(st, st.active_serial)
			sync.mutex_unlock(&st.mutex)
			if queued_left == 0 {
				request_seek(st, 0)
				ui.wake_next_frame(ctx)
			}
		}
	} else {
		now_ns = video.media_clock_now_ns(&st.clock)
	}

	if ui.inert_scope(ctx, st.modal.open) {
		if ui.column_scope(ctx, ui.Options{
			key = root, width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
			clip = .Bound,
			pad = root_pad, gap = ui.dp(ctx, 6),
			font = ctx.default_font,
			font_size = ui.dp(ctx, theme.text.body),
			text_color = theme.colors.on_surface,
		}) {
			// Header.
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), gap = ui.dp(ctx, 8), cross = .Center}) {
				ui.label(ctx, "chiib Android Video", ui.Options{
					width = ui.sizing_grow(1), font_size = ui.dp(ctx, theme.text.title),
					text_color = theme.colors.on_surface, wrap = .None, no_select = true,
				})
				frame_buf: [48]u8
				ui.label(ctx, fmt.bprintf(frame_buf[:], "frames %d", st.frame_count), ui.Options{
					font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
					wrap = .None, no_select = true,
				})
			}

			// Video area with composited overlay control card and rounded corners.
			sync.mutex_lock(&st.mutex)
			queued_for_status := count_queued_matching(st, st.active_serial)
			sync.mutex_unlock(&st.mutex)
			ended_for_status := eof_now && cur_serial_now == st.active_serial && !st.rebase_pending && queued_for_status == 0 && !st.loop
			video_key := ui.key_from(root, "video_area")
			video_radius := ui.dp(ctx, 18)
			if ui.overlay_scope(ctx, ui.Options{
				key = video_key, width = ui.fill(1), height = ui.fill(1),
				bg = 0,
				border = ui.pack_srgb8(255, 255, 255, 72), border_w = ui.dp(ctx, 1),
				radius = video_radius, clip = .Local,
			}) {
				// Vote video cadence on LTPO displays while actively playing, and
				// release to 0 Hz (no preference) when paused or ended.
				{
					hint: sh.Frame_Rate_Hint
					if !st.paused && !ended_for_status && st.info.fps_num > 0 && st.info.fps_den > 0 {
						hint = sh.Frame_Rate_Hint{
							hz = f32(st.info.fps_num) / f32(st.info.fps_den),
							fixed_source = true,
						}
					}
					sh.shell_set_frame_rate_hint(s, key, hint)
				}
				use_sub := st.active_path == .Subsurface && st.sub_ok && st.sub_id != r.INVALID_SUBSURFACE
				if use_sub {
					ui.box(ctx, ui.Options{width = ui.fill(), height = ui.fill(), bg = ui.rgb(0, 0, 0), hit = .Ignore})
					if st.info.width > 0 && st.info.height > 0 {
						nat_w, nat_h := video.display_dims(st.info.width, st.info.height, st.info.sar_num, st.info.sar_den)
						if ui.overlay_scope(ctx, ui.Options{
							key = ui.key_from(video_key, "subsurface_fit"),
							width = ui.fill(), height = ui.fill(),
							radius = 0,
						}) {
							ui.subsurface_fit(ctx, st.sub_id, nat_w, nat_h, ui.Subsurface_Opts{layer = st.sub_layer})
						}
					}
				}
				if st.open_failed || !st.info.has_video {
					msg := st.open_failed ? "Could not open media (libmediandk/video asset)" : "No video stream"
					if ui.column_scope(ctx, ui.Options{
						width = ui.fill(), height = ui.fill(),
						justify = .Center, cross = .Center,
					}) {
						ui.label(ctx, msg, ui.Options{
							font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
							no_select = true, wrap = .None,
						})
					}
				} else if use_sub {
					// SurfaceFlinger composites the AHardwareBuffer below this rounded
					// hole; the overlay controls/card/modal render above it.
				} else if st.tex_valid {
					ui.box(ctx, ui.Options{width = ui.fill(), height = ui.fill(), bg = ui.rgb(0, 0, 0), hit = .Ignore})
					playing := !st.paused && !ended_for_status
					nat_w, nat_h := video.display_dims(st.tex_w, st.tex_h, st.info.sar_num, st.info.sar_den)
					_ = video.video_texture_view(ctx, ui.Options{
						key = ui.key_from(video_key, "texture"), width = ui.fill(), height = ui.fill(),
					}, st.stream_tex.idx, st.stream_tex.gen, nat_w, nat_h,
						playing, now_ns, decision.next_due_ns, decision.has_next, ui.Texture_Fit.Fit)
				} else {
					if ui.column_scope(ctx, ui.Options{
						width = ui.fill(), height = ui.fill(),
						justify = .Center, cross = .Center,
					}) {
						ui.label(ctx, "Preparing video...", ui.Options{
							font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
							no_select = true, wrap = .None,
						})
					}
				}
				// Overlay control card anchored to the video area's bottom-left.
				control_key := ui.key_from(video_key, "controls")
				if ui.column_scope(ctx, ui.Options{
					key = control_key,
					width = ui.sizing_fit(), height = ui.sizing_fit(),
					bg = ui.pack_srgb8(0, 0, 0, 178),
					border = ui.pack_srgb8(255, 255, 255, 48), border_w = ui.dp(ctx, 1),
					radius = ui.dp(ctx, theme.shapes.radius_m),
					pad = ui.dp_inset(ctx, 8, 6, 8, 6),
					gap = ui.dp(ctx, 4),
					float = ui.Float_Spec{anchor = video_key, at = .BottomLeft,
						dx = ui.dp(ctx, 10), dy = ui.dp(ctx, 10), keep_inside = true},
					z = 3,
				}) {
					if ui.row_scope(ctx, ui.Options{gap = ui.dp(ctx, 4), cross = .Center}) {
						if wdg.chip(ctx, ui.key_from(control_key, "path_auto"), "Auto", st.path_mode == .Auto, chip_st) {
							st.path_mode = .Auto
							log_info("player: path request Auto")
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "path_sub"), "Subsurface", st.path_mode == .Subsurface, chip_st) {
							st.path_mode = .Subsurface
							log_info("player: path request Subsurface")
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "path_ahb"), "AHB Tex", st.path_mode == .Ahb_Texture, chip_st) {
							st.path_mode = .Ahb_Texture
							log_info("player: path request AHB Texture")
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "path_cpu"), "CPU", st.path_mode == .Cpu_Texture, chip_st) {
							st.path_mode = .Cpu_Texture
							log_info("player: path request CPU Texture")
							ui.wake_next_frame(ctx)
						}
					}
					if ui.row_scope(ctx, ui.Options{gap = ui.dp(ctx, 4), cross = .Center}) {
						if wdg.chip(ctx, ui.key_from(control_key, "play_pause"), st.paused ? "Play" : "Pause", st.paused, chip_st) {
							set_paused(st, !st.paused)
							ui.wake_next_frame(ctx)
						}
					}
					if ui.row_scope(ctx, ui.Options{gap = ui.dp(ctx, 4), cross = .Center}) {
						seek_base := st.timeline.has_current ? st.timeline.current_pts_ns : video.media_clock_now_ns(&st.clock)
						if wdg.chip(ctx, ui.key_from(control_key, "back5"), "-5 s", false, chip_st) {
							request_seek(st, seek_base - 5_000_000_000)
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "fwd5"), "+5 s", false, chip_st) {
							request_seek(st, seek_base + 5_000_000_000)
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "restart"), "Restart", false, chip_st) {
							request_seek(st, 0)
							ui.wake_next_frame(ctx)
						}
					}
					if ui.row_scope(ctx, ui.Options{gap = ui.dp(ctx, 4), cross = .Center}) {
						if wdg.chip(ctx, ui.key_from(control_key, "mute"), st.muted ? "Unmute" : "Mute", st.muted, chip_st) {
							set_muted(st, !st.muted)
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "loop"), "Loop", st.loop, chip_st) {
							st.loop = !st.loop
							log_info(st.loop ? "player: loop on" : "player: loop off")
							ui.wake_next_frame(ctx)
						}
						if wdg.chip(ctx, ui.key_from(control_key, "modal"), "Info", st.modal.open, chip_st) {
							st.modal.open = true
						}
					}
				} // control card
			} // video area

			// HUD lines.
			state_word := st.paused ? "paused" : (ended_for_status ? "ended" : "playing")
			clock_src := "Monotonic"
			if st.audio_available && !st.muted && st.clock.audio_active && !st.clock.audio_eos {
				sc := a.sink_clock(st.audio_iface)
				if sc.valid {
					clock_src = "AAudio"
					if !st.last_logged_audio_ts {
						st.last_logged_audio_ts = true
						log_info(fmt.tprintf("player: AAudio clock valid pos=%d ns lat=%d ns", a.sink_position_ns(sc), sc.latency_ns))
					}
				}
			}
			time_str := format_time(st.line_time[:], st.timeline.has_current ? st.timeline.current_pts_ns : now_ns, st.info.duration_ns)
			clock_line := fmt.bprintf(st.line_clock[:], "%s   PTS %s   %s%s%s", clock_src, time_str, state_word,
				st.muted ? " (muted)" : "", st.lifecycle_auto_paused ? " (lifecycle)" : "")
			video_line: string
			if st.info.has_video {
				video_line = fmt.bprintf(st.line_video[:], "%s   %dx%d   %s %s %s %s",
					display_path_name(st.active_path), st.last_w, st.last_h,
					primaries_name(st.last_primaries), trc_name(st.last_trc),
					matrix_name(st.last_matrix), range_name(st.last_range))
			} else {
				video_line = "audio-only"
			}
			caps_line := fmt.bprintf(st.line_caps[:], "Path req=%s active=%s | ahb_decode=%v ahb_vulkan=%v sub=%v",
				path_mode_name(st.path_mode), display_path_name(st.active_path),
				st.ahb_decode_available, vk_backend.ahb_import_supported(&s.backend), st.sub_ok)
			underruns := u64(0)
			if st.audio_available { underruns = a.sink_underrun_frames(st.audio_iface) }
			audio_desc := "unavailable"
			if st.audio_available {
				if st.sink != nil && aaudio.sink_low_latency(st.sink) {
					audio_desc = "AAudio 48k stereo (low latency)"
				} else {
					audio_desc = "AAudio 48k stereo (mixer)"
				}
			}
			audio_line := fmt.bprintf(st.line_audio[:], "Audio: %s   underruns %d frames   %s",
				audio_desc, underruns, st.info.has_audio ? "" : "(no audio)")
			stats_line := fmt.bprintf(st.line_stats[:], "Dropped frames: %d   %s   %s%s",
				st.timeline.dropped_frames, st.asset_used ? "asset" : "external file",
				st.loop ? "loop" : "no-loop", eof_now ? "   eof" : "")
			if st.log_build_tick == 1 || st.log_build_tick % 120 == 0 {
				log_info(fmt.tprintf("player: build #%d %s path=%s pts=%.3f vid=%d aud=%d eof=%v slots=%d",
					st.log_build_tick, state_word, display_path_name(st.active_path),
					f32(f64(st.timeline.has_current ? st.timeline.current_pts_ns : now_ns) / 1e9),
					st.decoded_video_frames, st.decoded_audio_chunks, eof_now, count_queued_matching(st, st.active_serial)))
			}

			ui.label(ctx, clock_line, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.body),
				text_color = theme.colors.on_surface, wrap = .None, no_select = true,
			})
			ui.label(ctx, video_line, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, wrap = .None, no_select = true,
			})
			ui.label(ctx, caps_line, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, wrap = .None, no_select = true,
			})
			ui.label(ctx, audio_line, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, wrap = .None, no_select = true,
			})
			ui.label(ctx, stats_line, ui.Options{
				width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
				text_color = theme.colors.on_surface_dim, wrap = .None, no_select = true,
			})
			sync.mutex_lock(&st.mutex)
			err_now := st.decode_error
			sync.mutex_unlock(&st.mutex)
			if st.open_failed || err_now != .None {
				err_line := st.open_failed ? "Open error: media decoder/asset unavailable" :
					fmt.bprintf(st.line_error[:], "Decode error: %v", err_now)
				ui.label(ctx, err_line, ui.Options{
					width = ui.fill(1), font_size = ui.dp(ctx, theme.text.caption),
					text_color = theme.colors.error, wrap = .None, no_select = true,
				})
			}
		}

		// Controls/info modal (floats over the video/root).
		modal_key := ui.key_from(root, "modal")
		close_clicked := false
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.modal, &modal_outcome, wdg.modal_style_themed(ctx, &theme)) {
			ui.label(ctx, "Playback", ui.Options{
				font_size = ui.dp(ctx, theme.text.title), text_color = theme.colors.on_surface,
				no_select = true,
			})
			ui.label(ctx, clock_line, ui.Options{
				font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
				no_select = true, wrap = .Word,
			})
			ui.label(ctx, video_line, ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				no_select = true, wrap = .Word,
			})
			ui.label(ctx, caps_line, ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				no_select = true, wrap = .Word,
			})
			ui.label(ctx, audio_line, ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				no_select = true, wrap = .Word,
			})
			ui.label(ctx, stats_line, ui.Options{
				font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_dim,
				no_select = true, wrap = .Word,
			})
			if wdg.chip(ctx, ui.key_from(modal_key, "close"), "Close", false, chip_st) {
				close_clicked = true
			}
		}
		if close_clicked || modal_outcome == .Dismissed {
			st.modal.open = false
			wdg.modal_close(ctx, modal_key, &st.modal)
			if modal_outcome == .Dismissed {
				log_info("player: modal dismissed")
			}
		}
	} // root
}

@(private = "file")
teardown :: proc(st: ^State) {
	if st.closed { return }
	st.closed = true
	sync.atomic_store(&st.stop_atomic, u32(1))
	sync.mutex_lock(&st.mutex)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
	if st.worker != nil {
		thread.join(st.worker)
		thread.destroy(st.worker)
		st.worker = nil
	}
	// Stop producer presentations before destroying the ASurfaceControl.
	if s := sh.shell_android_shell(); s != nil {
		destroy_app_subsurface(st, s)
		if st.tex_valid { release_ahb_texture(st, s) }
	}
	// Release all queued AHB images before closing the decoder readers.
	for i in 0..<VIDEO_SLOTS {
		slot_release_ahb(&st.slots[i])
		if st.slots[i].rgba16f != nil {
			delete(st.slots[i].rgba16f, st.allocator)
			st.slots[i].rgba16f = nil
		}
	}
	if st.sink != nil {
		aaudio.sink_close(st.sink)
		st.sink = nil
		st.audio_available = false
	}
	if st.source_cpu.vt != nil && st.source_cpu.vt.close != nil && st.source_cpu.user != nil {
		st.source_cpu.vt.close(st.source_cpu.user)
	}
	st.source_cpu = {}
	if st.source_ahb.vt != nil && st.source_ahb.vt.close != nil && st.source_ahb.user != nil {
		st.source_ahb.vt.close(st.source_ahb.user)
	}
	st.source_ahb = {}
	st.source = {}
	st.cpu_decoder = nil
	st.ahb_decoder = nil
	if st.silence != nil {
		delete(st.silence, st.allocator)
		st.silence = nil
	}
}

app_init :: proc(state_raw: rawptr) {
	st := cast(^State)state_raw
	if st == nil { return }
	// Reset all fields for a fresh activity instance.
	st^ = State{}
	st.allocator = context.allocator
	st.key = sh.shell_android_window_key()
	st.handle = sh.shell_handle(sh.shell_android_shell())
	if ss := sh.shell_android_shell(); ss != nil {
		log_info(fmt.tprintf("player: device caps ahb_import=%v", vk_backend.ahb_import_supported(&ss.backend)))
	}
	st.paused = false
	st.muted = false
	st.loop = false
	st.rebase_pending = true
	st.active_serial = 0
	st.cur_serial = 0
	st.want_seek_serial = 0
	st.modal = {}
	st.asset_used = false
	st.path_mode = .Auto
	st.active_path = .Cpu_Texture
	st.last_applied_mode = .Auto
	st.applied_valid = false
	st.sub_id = r.INVALID_SUBSURFACE
	st.sub_fail_logged = false
	for i in 0..<VIDEO_SLOTS {
		st.slots[i].ahb_fence_fd = -1
	}
	st.silence = make([]f32, AUDIO_MAX_LEAD_FRAMES * 2, st.allocator)

	// Open both a Phase-1 CPU YUV decoder and an opt-in AHB-output decoder;
	// the path selector switches between them (seek-resynced). The AHB
	// decoder automatically falls back to YUV if PRIVATE/AHB usage is
	// unsupported.
	cpu_src, cpu_dec, cpu_info, cpu_asset, cpu_err := open_media_source(false, st.allocator)
	cpu_opened := cpu_src.vt != nil
	if cpu_opened {
		st.source_cpu = cpu_src
		st.cpu_decoder = cpu_dec
		st.info = cpu_info
		st.asset_used = cpu_asset
		st.source = cpu_src
		st.cur_source_ahb = false
		log_info(fmt.tprintf("player: opened %s (CPU YUV, %dx%d dur=%.3fs)",
			cpu_asset ? "asset test_video.webm" : "external file", cpu_info.width, cpu_info.height,
			f64(cpu_info.duration_ns) / 1e9))
	} else {
		st.open_error = cpu_err
	}

	if st.info.has_video {
		ahb_src, ahb_dec, ahb_info, ahb_asset, ahb_err := open_media_source(true, st.allocator)
		if ahb_src.vt != nil && ahb_dec != nil && vandroid.decoder_ahb_active(ahb_dec) {
			st.source_ahb = ahb_src
			st.ahb_decoder = ahb_dec
			st.ahb_decode_available = true
			if !cpu_opened {
				st.info = ahb_info
				st.asset_used = ahb_asset
				st.source = ahb_src
				st.cur_source_ahb = true
				st.desired_source_ahb = true
			}
			log_info(fmt.tprintf("player: AHB decoder active (%dx%d), CPU fallback available=%v",
				ahb_info.width, ahb_info.height, cpu_opened))
		} else {
			if ahb_src.vt != nil && ahb_dec != nil {
				vandroid.decoder_close(ahb_dec)
			}
			log_info(fmt.tprintf("player: AHB decoder unavailable (%v); CPU YUV path only", ahb_err))
		}
	}
	if !cpu_opened && st.source.vt == nil {
		st.open_failed = true
		log_info(fmt.tprintf("player: media open failed (%v)", cpu_err))
	}
	st.desired_source_ahb = st.cur_source_ahb

	if st.info.has_audio {
		sink, serr := aaudio.sink_open(a.sink_config_default(), st.allocator)
		if serr == .None && sink != nil {
			st.sink = sink
			st.audio_iface = aaudio.audio_sink(sink)
			st.audio_available = true
			log_info(fmt.tprintf("player: AAudio sink opened (low_latency=%v)", aaudio.sink_low_latency(sink)))
		} else {
			log_info(fmt.tprintf("player: AAudio sink unavailable (%v)", serr))
		}
	}
	video.media_clock_init(&st.clock,
		st.audio_available ? &st.audio_iface : nil,
		st.audio_available ? audio_pos_proc : nil)
	if st.audio_available {
		video.media_clock_set_audio_active(&st.clock, true)
	}
	st.last_primaries = .Bt709
	st.last_trc = .Bt1886
	st.last_matrix = .Bt709
	st.last_range = .Limited

	if !st.open_failed && st.info.has_video && st.source.vt != nil {
		st.worker = thread.create_and_start_with_poly_data(st, decode_thread_proc)
		if st.worker == nil {
			log_info("player: failed to start decode thread")
			st.open_failed = true
		}
	}
	st.closed = false
}

@(private = "file")
on_surface_destroyed :: proc(raw: rawptr) {
	st := cast(^State)raw
	if st == nil { return }
	// Invalidate the presenter before the shell destroys child controls; a
	// concurrent decode-thread present is serialized by sub_mutex.
	sync.mutex_lock(&st.sub_mutex)
	st.sub_presenter_valid = false
	st.sub_presenter = {}
	sync.mutex_unlock(&st.sub_mutex)
	st.sub_id = r.INVALID_SUBSURFACE
	st.sub_ok = false
	st.sub_unavailable = false
	st.sub_fail_logged = false
	st.sub_failed = false
	st.ahb_tex_failed = false
	log_info("player: surface destroyed: subsurface presenter invalidated")
}

app_deinit :: proc(state_raw: rawptr) {
	st := cast(^State)state_raw
	if st == nil { return }
	teardown(st)
	st.allocator = {}
}

g_state: State

@(init)
android_video_register :: proc "contextless" () {
	sh.android_register_app_config(sh.Android_App_Config{
		build = build,
		init = app_init,
		deinit = app_deinit,
		on_pause = lifecycle_pause,
		on_resume = lifecycle_resume,
		on_surface_destroyed = on_surface_destroyed,
		state = &g_state,
	})
}

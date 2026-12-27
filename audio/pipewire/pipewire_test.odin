package pipewire

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import a "chiib:audio"

@(test)
test_abi_layout_matches_system_pipewire :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Spa_Fraction) == 8)
	testing.expect(t, offset_of(Spa_Fraction, num) == 0 && offset_of(Spa_Fraction, denom) == 4)
	testing.expect(t, size_of(Spa_Hook) == 48)
	testing.expect(t, offset_of(Spa_Hook, next) == 0 && offset_of(Spa_Hook, prev) == 8)
	testing.expect(t, offset_of(Spa_Hook, funcs) == 16 && offset_of(Spa_Hook, data) == 24)
	testing.expect(t, offset_of(Spa_Hook, removed) == 32 && offset_of(Spa_Hook, priv) == 40)
	testing.expect(t, size_of(Spa_Chunk) == 16)
	testing.expect(t, offset_of(Spa_Chunk, offset) == 0 && offset_of(Spa_Chunk, size) == 4)
	testing.expect(t, offset_of(Spa_Chunk, stride) == 8 && offset_of(Spa_Chunk, flags) == 12)
	testing.expect(t, size_of(Spa_Data) == 40)
	testing.expect(t, offset_of(Spa_Data, type) == 0 && offset_of(Spa_Data, flags) == 4)
	testing.expect(t, offset_of(Spa_Data, fd) == 8)
	testing.expect(t, offset_of(Spa_Data, mapoffset) == 16 && offset_of(Spa_Data, maxsize) == 20)
	testing.expect(t, offset_of(Spa_Data, data) == 24 && offset_of(Spa_Data, chunk) == 32)
	testing.expect(t, size_of(Spa_Buffer) == 24)
	testing.expect(t, offset_of(Spa_Buffer, n_metas) == 0 && offset_of(Spa_Buffer, n_datas) == 4)
	testing.expect(t, offset_of(Spa_Buffer, metas) == 8 && offset_of(Spa_Buffer, datas) == 16)
	testing.expect(t, size_of(Pw_Buffer) == 40)
	testing.expect(t, offset_of(Pw_Buffer, buffer) == 0 && offset_of(Pw_Buffer, user_data) == 8)
	testing.expect(t, offset_of(Pw_Buffer, size) == 16 && offset_of(Pw_Buffer, requested) == 24)
	testing.expect(t, offset_of(Pw_Buffer, time) == 32)
	testing.expect(t, size_of(Pw_Time) == 64)
	testing.expect(t, offset_of(Pw_Time, now) == 0 && offset_of(Pw_Time, rate) == 8)
	testing.expect(t, offset_of(Pw_Time, ticks) == 16 && offset_of(Pw_Time, delay) == 24)
	testing.expect(t, offset_of(Pw_Time, queued) == 32 && offset_of(Pw_Time, buffered) == 40)
	testing.expect(t, offset_of(Pw_Time, queued_buffers) == 48 && offset_of(Pw_Time, avail_buffers) == 52)
	testing.expect(t, offset_of(Pw_Time, size) == 56)
	testing.expect(t, size_of(Pw_Stream_Events) == 96)
	testing.expect(t, offset_of(Pw_Stream_Events, version) == 0)
	testing.expect(t, offset_of(Pw_Stream_Events, destroy) == 8)
	testing.expect(t, offset_of(Pw_Stream_Events, state_changed) == 16)
	testing.expect(t, offset_of(Pw_Stream_Events, control_info) == 24)
	testing.expect(t, offset_of(Pw_Stream_Events, io_changed) == 32)
	testing.expect(t, offset_of(Pw_Stream_Events, param_changed) == 40)
	testing.expect(t, offset_of(Pw_Stream_Events, add_buffer) == 48)
	testing.expect(t, offset_of(Pw_Stream_Events, remove_buffer) == 56)
	testing.expect(t, offset_of(Pw_Stream_Events, process) == 64)
	testing.expect(t, offset_of(Pw_Stream_Events, drained) == 72)
	testing.expect(t, offset_of(Pw_Stream_Events, command) == 80)
	testing.expect(t, offset_of(Pw_Stream_Events, trigger_done) == 88)
}

@(test)
test_spa_pod_golden_bytes :: proc(t: ^testing.T) {
	cfg := a.sink_config_default()
	buf: [256]u8
	pod, ok := build_audio_format_pod(cfg, buf[:])
	testing.expect(t, ok && len(pod) == AUDIO_FORMAT_POD_SIZE && len(pod) == 136)
	expected := []u8{
		0x80, 0x00, 0x00, 0x00, 0x0f, 0x00, 0x00, 0x00, 0x03, 0x00, 0x04, 0x00, 0x03, 0x00, 0x00, 0x00,
		0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00,
		0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x04, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00,
		0x1b, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x04, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x80, 0xbb, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x04, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00,
		0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	}
	match := len(expected) == len(pod)
	if match {
		for i in 0..<len(expected) {
			if pod[i] != expected[i] { match = false; break }
		}
	}
	testing.expect(t, match, "SPA POD bytes match spa_pod_builder golden")

	// invalid/short inputs are rejected
	_, short := build_audio_format_pod(cfg, buf[:64])
	testing.expect(t, !short)
	bad_rate := cfg
	bad_rate.sample_rate = 0
	_, ok_rate := build_audio_format_pod(bad_rate, buf[:])
	testing.expect(t, !ok_rate)
	bad_fmt := cfg
	bad_fmt.format = a.Sink_Format(99)
	_, ok_fmt := build_audio_format_pod(bad_fmt, buf[:])
	testing.expect(t, !ok_fmt)
}

@(test)
test_loader_discovery_errors_and_version :: proc(t: ^testing.T) {
	m, ok := parse_library_major("1.6.12")
	testing.expect(t, ok && m == 1)
	m0, ok0 := parse_library_major("0.3.65")
	testing.expect(t, ok0 && m0 == 0)
	_, bad := parse_library_major("")
	testing.expect(t, !bad)
	_, bad2 := parse_library_major("x.y")
	testing.expect(t, !bad2)

	_, err := try_load_candidate("/nonexistent/chiib/pipewire/libpipewire-0.3.so.0")
	testing.expect(t, err == .Missing_Library, "missing explicit candidate is typed")
	testing.expect(t, len(last_diag()) > 0 && last_diag() != "", "diagnostic names failure")

	// System library load if present; skipped honestly when absent.
	if _, syserr := try_load_candidate(LIB_SONAME); syserr == .Missing_Library {
		testing.expect(t, true, "libpipewire-0.3 not installed; skipped")
		return
	} else {
		testing.expect(t, syserr == .None, "system libpipewire loads")
		// ensure load_library publishes the same process-resident API
		api1, lerr, _ := load_library()
		testing.expect(t, lerr == .None && api1 != nil)
		api2, lerr2, _ := load_library()
		testing.expect(t, lerr2 == .None && api1 == api2, "cached process-resident API")
	}
}

@(test)
test_clock_interpolation_and_guards :: proc(t: ^testing.T) {
	tm := Pw_Time{
		now = 100_000_000,
		rate = Spa_Fraction{num = 1, denom = 48000},
		delay = 480, // 10 ms in 1/48000 s ticks
		buffered = 240, // 5 ms of frames
		size = 1024, // 21.333 ms quantum
	}
	// zero denom guard
	bad_denom := tm
	bad_denom.rate.denom = 0
	_, ok := compute_clock_position(48000, bad_denom, 48000, tm.now + 1_000_000, true, false)
	testing.expect(t, !ok, "zero denom returns valid=false")
	// now == 0 guard
	bad_now := tm
	bad_now.now = 0
	_, ok = compute_clock_position(48000, bad_now, 48000, 1_000_000, true, false)
	testing.expect(t, !ok, "now==0 returns valid=false")

	// 1 s played - 10 ms delay - 5 ms buffered = 985 ms base
	pos, v := compute_clock_position(48000, tm, 48000, tm.now + 5_000_000, true, false)
	testing.expect(t, v)
	testing.expect(t, pos == 990_000_000, "base + 5 ms interpolation")
	// not playing: no interpolation
	pos2, _ := compute_clock_position(48000, tm, 48000, tm.now + 5_000_000, false, false)
	testing.expect(t, pos2 == 985_000_000, "paused no interpolation")
	// underrunning: no interpolation
	pos3, _ := compute_clock_position(48000, tm, 48000, tm.now + 5_000_000, true, true)
	testing.expect(t, pos3 == 985_000_000, "underrun no interpolation")
	// interpolation clamps to quantum (~21.333 ms)
	pos4, _ := compute_clock_position(48000, tm, 48000, tm.now + 200_000_000, true, false)
	quantum := (i64(1024) * 1_000_000_000) / 48000
	testing.expect(t, pos4 == 985_000_000 + quantum, "interpolation clamped to quantum")
	// negative elapsed clamps to 0
	pos5, _ := compute_clock_position(48000, tm, 48000, tm.now - 10_000_000, true, false)
	testing.expect(t, pos5 == 985_000_000, "negative elapsed clamps to 0")
}

@(test)
test_rt_frames_requested :: proc(t: ^testing.T) {
	testing.expect(t, rt_frames_requested(256, 8192, 8) == 256)
	testing.expect(t, rt_frames_requested(0, 8192, 8) == 1024, "zero requested uses maxsize")
	testing.expect(t, rt_frames_requested(4096, 8192, 8) == 1024, "clamps to maxsize")
	testing.expect(t, rt_frames_requested(100, 8192, 0) == 0, "invalid stride")
}

@(test)
test_live_sink_smoke_if_daemon_present :: proc(t: ^testing.T) {
	xdg_buf: [512]u8
	xdg := os.get_env_buf(xdg_buf[:], "XDG_RUNTIME_DIR")
	if xdg == "" { testing.expect(t, true, "no XDG_RUNTIME_DIR; skipped"); return }
	sock_buf: [1024]u8
	sock_a := fmt.bprintf(sock_buf[:], "%s/pipewire-0", xdg)
	sock_dir_buf: [1024]u8
	sock_b := fmt.bprintf(sock_dir_buf[:], "%s/pipewire-0/socket", xdg)
	if !os.exists(sock_a) && !os.exists(sock_b) {
		testing.expect(t, true, "PipeWire daemon absent; live smoke skipped")
		return
	}
	s, err := sink_open(a.sink_config_default(), {}, context.allocator)
	if err == .Unavailable || err == .Version_Mismatch {
		testing.expect(t, true, "PipeWire unavailable in this session; live smoke skipped")
		return
	}
	testing.expect(t, err == .None && s != nil, "sink opens against live daemon")
	if s == nil { return }
	defer sink_close(s)
	iface := audio_sink(s)
	buf := make([]f32, 480 * 2)
	defer delete(buf)
	_, werr := a.sink_write(iface, buf)
	testing.expect(t, werr == .None, "write to ring")
	time.sleep(60 * time.Millisecond)
	clk := a.sink_clock(iface)
	_ = clk // valid only once the graph rolls; no hard timing assertion on loaded hosts
	testing.expect(t, a.sink_flush(iface) == .None)
	testing.expect(t, a.sink_pause(iface) == .None)
	testing.expect(t, a.sink_resume(iface) == .None)
	_ = a.sink_underrun_frames(iface)
}

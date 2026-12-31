package dev

// Android mobile benchmark runner: APK size breakdown, cold-start TTID/TTFD
// distributions, `dumpsys gfxinfo framestats` frame/jank distributions,
// `dumpsys meminfo` PSS/native/graphics memory, and optional Perfetto trace
// capture with native ATrace sections.

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

// Bench_Stats reports distribution metrics over a set of samples.
Bench_Stats :: struct {
	count: int `json:"count"`,
	min:   f64 `json:"min"`,
	p50:   f64 `json:"p50"`,
	p90:   f64 `json:"p90"`,
	p99:   f64 `json:"p99"`,
	max:   f64 `json:"max"`,
	iqr:   f64 `json:"iqr"`,
}

// Apk_Size_Report breaks down an APK zip's compressed byte sizes by category.
Apk_Size_Report :: struct {
	apk_path:         string `json:"apk_path"`,
	total_bytes:      u64    `json:"total_bytes"`,
	native_lib_bytes: u64    `json:"native_lib_bytes"`,
	dex_bytes:        u64    `json:"dex_bytes"`,
	assets_bytes:     u64    `json:"assets_bytes"`,
	res_bytes:        u64    `json:"res_bytes"`,
	arsc_bytes:       u64    `json:"arsc_bytes"`,
	other_bytes:      u64    `json:"other_bytes"`,
	entry_count:      int    `json:"entry_count"`,
}

// Gfxinfo_Report summarizes frame times and jank from `dumpsys gfxinfo framestats`.
Gfxinfo_Report :: struct {
	total_frames: int         `json:"total_frames"`,
	janky_frames: int         `json:"janky_frames"`,
	jank_pct:     f64         `json:"jank_pct"`,
	frame_ms:     Bench_Stats `json:"frame_ms"`,
}

// Meminfo_Report summarizes app memory footprint from `dumpsys meminfo`.
Meminfo_Report :: struct {
	total_pss_kb:   u64 `json:"total_pss_kb"`,
	native_heap_kb: u64 `json:"native_heap_kb"`,
	graphics_kb:    u64 `json:"graphics_kb"`,
}

// Android_Bench_Opts configures `run_android_bench`.
Android_Bench_Opts :: struct {
	app_dir:           string,
	apk_path:          string, // optional prebuilt APK (skips build when set)
	pkg:               string, // Android package name (auto-detected from manifest when empty)
	serial:            string, // ADB serial (auto-selected when single device attached)
	runs:              int,    // cold-start iterations (default 5, minimum 1)
	swipe_rounds:      int,    // scroll/fling rounds for gfxinfo (default 6)
	apk_only:          bool,   // only build/measure APK size (no device required)
	perfetto_out:      string, // optional host path for `.perfetto-trace` capture
	perfetto_ms:       int,    // Perfetto capture duration in ms (default 5000)
	abis:              []string,
	manifest_path:     string,
	res_dir:           string,
}

// Android_Bench_Report holds all benchmark metrics for one run.
Android_Bench_Report :: struct {
	ok:             bool            `json:"ok"`,
	pkg:            string          `json:"pkg"`,
	serial:         string          `json:"serial,omitempty"`,
	apk:            Apk_Size_Report `json:"apk"`,
	ttid_ms:        Bench_Stats     `json:"ttid_ms"`,
	ttfd_ms:        Bench_Stats     `json:"ttfd_ms"`,
	ttid_samples:   []f64           `json:"ttid_samples,omitempty"`,
	ttfd_samples:   []f64           `json:"ttfd_samples,omitempty"`,
	gfxinfo:        Gfxinfo_Report  `json:"gfxinfo"`,
	meminfo:        Meminfo_Report  `json:"meminfo"`,
	perfetto_trace: string          `json:"perfetto_trace,omitempty"`,
}

// android_bench_report_destroy frees heap allocations owned by `r`.
android_bench_report_destroy :: proc(r: ^Android_Bench_Report, allocator := context.allocator) {
	if r == nil { return }
	delete(r.pkg, allocator)
	delete(r.serial, allocator)
	delete(r.apk.apk_path, allocator)
	delete(r.ttid_samples, allocator)
	delete(r.ttfd_samples, allocator)
	delete(r.perfetto_trace, allocator)
	r^ = {}
}

@(private = "file")
percentile_sorted :: proc(sorted: []f64, p: f64) -> f64 {
	n := len(sorted)
	if n == 0 { return 0 }
	if n == 1 { return sorted[0] }
	idx := p * f64(n - 1)
	lo := int(math.floor(idx))
	hi := int(math.ceil(idx))
	if lo < 0 { lo = 0 }
	if hi >= n { hi = n - 1 }
	frac := idx - f64(lo)
	return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
}

// compute_bench_stats computes min, p50, p90, p99, max, and IQR over `samples`.
compute_bench_stats :: proc(samples: []f64) -> Bench_Stats {
	if len(samples) == 0 { return {} }
	cp := make([]f64, len(samples), context.temp_allocator)
	copy(cp, samples)
	slice.sort(cp)
	q25 := percentile_sorted(cp, 0.25)
	q75 := percentile_sorted(cp, 0.75)
	return Bench_Stats{
		count = len(cp),
		min   = cp[0],
		p50   = percentile_sorted(cp, 0.50),
		p90   = percentile_sorted(cp, 0.90),
		p99   = percentile_sorted(cp, 0.99),
		max   = cp[len(cp)-1],
		iqr   = q75 - q25,
	}
}

// analyze_apk_size parses an APK's zip central directory to report total and
// per-category compressed sizes without spawning external tools.
analyze_apk_size :: proc(apk_path: string, allocator := context.allocator) -> (Apk_Size_Report, bool) {
	data, err := os.read_entire_file_from_path(apk_path, context.temp_allocator)
	if err != nil || len(data) < 22 { return {}, false }

	rep := Apk_Size_Report{
		apk_path    = strings.clone(apk_path, allocator),
		total_bytes = u64(len(data)),
	}

	// Locate End of Central Directory (EOCD) signature 0x06054b50 from tail.
	eocd := -1
	min_off := max(0, len(data) - 65557)
	for i := len(data) - 22; i >= min_off; i -= 1 {
		if data[i] == 0x50 && data[i+1] == 0x4b && data[i+2] == 0x05 && data[i+3] == 0x06 {
			eocd = i
			break
		}
	}
	if eocd < 0 { return rep, true }

	cd_size, _ := endian.get_u32(data[eocd+12:eocd+16], .Little)
	cd_off, _ := endian.get_u32(data[eocd+16:eocd+20], .Little)
	if u64(cd_off) + u64(cd_size) > u64(len(data)) { return rep, true }

	pos := int(cd_off)
	end := pos + int(cd_size)
	for pos + 46 <= end {
		if data[pos] != 0x50 || data[pos+1] != 0x4b || data[pos+2] != 0x01 || data[pos+3] != 0x02 {
			break
		}
		comp_size, _ := endian.get_u32(data[pos+20:pos+24], .Little)
		name_len, _ := endian.get_u16(data[pos+28:pos+30], .Little)
		extra_len, _ := endian.get_u16(data[pos+30:pos+32], .Little)
		comment_len, _ := endian.get_u16(data[pos+32:pos+34], .Little)
		name_start := pos + 46
		name_end := name_start + int(name_len)
		if name_end > end { break }
		name := string(data[name_start:name_end])
		sz := u64(comp_size)
		rep.entry_count += 1
		switch {
		case strings.has_prefix(name, "lib/"):
			rep.native_lib_bytes += sz
		case strings.has_suffix(name, ".dex"):
			rep.dex_bytes += sz
		case strings.has_prefix(name, "assets/"):
			rep.assets_bytes += sz
		case strings.has_prefix(name, "res/"):
			rep.res_bytes += sz
		case name == "resources.arsc":
			rep.arsc_bytes += sz
		case:
			rep.other_bytes += sz
		}
		pos = name_end + int(extra_len) + int(comment_len)
	}
	return rep, true
}

// parse_am_start_time_ms extracts `TotalTime` and `WaitTime` (in milliseconds)
// from `adb shell am start-activity -W` output.
parse_am_start_time_ms :: proc(stdout: string) -> (total_ms: f64, wait_ms: f64, ok: bool) {
	found_total := false
	for raw_line in strings.split_lines(stdout, context.temp_allocator) {
		line := strings.trim_space(raw_line)
		if strings.has_prefix(line, "TotalTime:") {
			v := strings.trim_space(strings.trim_prefix(line, "TotalTime:"))
			if parsed, pok := strconv.parse_f64(v); pok {
				total_ms = parsed
				found_total = true
			}
		} else if strings.has_prefix(line, "WaitTime:") {
			v := strings.trim_space(strings.trim_prefix(line, "WaitTime:"))
			if parsed, pok := strconv.parse_f64(v); pok {
				wait_ms = parsed
			}
		}
	}
	return total_ms, wait_ms, found_total
}

// parse_ttfd_ms extracts the latest `[chiib/bench] ttfd_ms=<N>` value from
// Android logcat output.
parse_ttfd_ms :: proc(logcat: string) -> (ms: f64, ok: bool) {
	marker :: "[chiib/bench] ttfd_ms="
	for raw_line in strings.split_lines(logcat, context.temp_allocator) {
		idx := strings.index(raw_line, marker)
		if idx < 0 { continue }
		rest := strings.trim_space(raw_line[idx+len(marker):])
		// Stop at whitespace if trailing tokens exist.
		if sp := strings.index_any(rest, " \t\r"); sp >= 0 {
			rest = rest[:sp]
		}
		if v, pok := strconv.parse_f64(rest); pok {
			ms = v
			ok = true
		}
	}
	return ms, ok
}

// parse_gfxinfo_framestats parses `adb shell dumpsys gfxinfo <pkg> framestats`.
// Computes exact frame-time distribution from `---PROFILEDATA---` CSV rows
// (Flags == 0, `(FrameCompleted - IntendedVsync) / 1e6` ms), and also parses
// summary `Total frames rendered:` / `Janky frames:`.
parse_gfxinfo_framestats :: proc(stdout: string) -> (Gfxinfo_Report, bool) {
	rep: Gfxinfo_Report
	found := false
	in_csv := false
	samples := make([dynamic]f64, 0, 256, context.temp_allocator)
	p50_fb, p90_fb, p99_fb: f64

	for raw_line in strings.split_lines(stdout, context.temp_allocator) {
		line := strings.trim_space(raw_line)
		if line == "---PROFILEDATA---" {
			in_csv = !in_csv
			continue
		}
		if in_csv {
			if len(line) == 0 || strings.has_prefix(line, "Flags,") { continue }
			cols := strings.split(line, ",", context.temp_allocator)
			// Standard Android framestats CSV: col 0 = Flags, col 1 = IntendedVsync,
			// col 13 = FrameCompleted (nanoseconds).
			if len(cols) >= 14 {
				flags, fok := strconv.parse_i64(strings.trim_space(cols[0]))
				intended, iok := strconv.parse_i64(strings.trim_space(cols[1]))
				completed, cok := strconv.parse_i64(strings.trim_space(cols[13]))
				if fok && iok && cok && flags == 0 && completed > intended && intended > 0 {
					dur_ms := f64(completed - intended) / 1_000_000.0
					if dur_ms > 0 && dur_ms < 10_000.0 {
						append(&samples, dur_ms)
						found = true
					}
				}
			}
			continue
		}
		if strings.has_prefix(line, "Total frames rendered:") {
			v := strings.trim_space(strings.trim_prefix(line, "Total frames rendered:"))
			if n, nok := strconv.parse_int(v); nok {
				rep.total_frames = n
				found = true
			}
		} else if strings.has_prefix(line, "Janky frames:") {
			rest := strings.trim_space(strings.trim_prefix(line, "Janky frames:"))
			fields := strings.fields(rest, context.temp_allocator)
			if len(fields) >= 1 {
				if n, nok := strconv.parse_int(fields[0]); nok {
					rep.janky_frames = n
					found = true
				}
			}
		} else if strings.has_prefix(line, "50th percentile:") {
			v := strings.trim_suffix(strings.trim_space(strings.trim_prefix(line, "50th percentile:")), "ms")
			if x, xok := strconv.parse_f64(v); xok { p50_fb = x; found = true }
		} else if strings.has_prefix(line, "90th percentile:") {
			v := strings.trim_suffix(strings.trim_space(strings.trim_prefix(line, "90th percentile:")), "ms")
			if x, xok := strconv.parse_f64(v); xok { p90_fb = x; found = true }
		} else if strings.has_prefix(line, "99th percentile:") {
			v := strings.trim_suffix(strings.trim_space(strings.trim_prefix(line, "99th percentile:")), "ms")
			if x, xok := strconv.parse_f64(v); xok { p99_fb = x; found = true }
		}
	}

	if rep.total_frames > 0 {
		rep.jank_pct = (f64(rep.janky_frames) * 100.0) / f64(rep.total_frames)
	}
	if len(samples) > 0 {
		rep.frame_ms = compute_bench_stats(samples[:])
	} else if p50_fb > 0 || p90_fb > 0 || p99_fb > 0 {
		rep.frame_ms = Bench_Stats{
			count = rep.total_frames,
			p50   = p50_fb,
			p90   = p90_fb,
			p99   = p99_fb,
		}
	}
	return rep, found
}

// parse_meminfo parses `adb shell dumpsys meminfo <pkg>` for Total PSS,
// Native Heap PSS, and Graphics PSS (in kilobytes).
parse_meminfo :: proc(stdout: string) -> (Meminfo_Report, bool) {
	rep: Meminfo_Report
	found := false
	for raw_line in strings.split_lines(stdout, context.temp_allocator) {
		line := strings.trim_space(raw_line)
		if strings.has_prefix(line, "TOTAL PSS:") {
			rest := strings.trim_space(strings.trim_prefix(line, "TOTAL PSS:"))
			fields := strings.fields(rest, context.temp_allocator)
			if len(fields) >= 1 {
				if v, vok := strconv.parse_u64(fields[0]); vok {
					rep.total_pss_kb = v
					found = true
				}
			}
		} else if strings.has_prefix(line, "TOTAL") && rep.total_pss_kb == 0 {
			fields := strings.fields(line, context.temp_allocator)
			if len(fields) >= 2 && fields[0] == "TOTAL" {
				if v, vok := strconv.parse_u64(fields[1]); vok {
					rep.total_pss_kb = v
					found = true
				}
			}
		} else if strings.has_prefix(line, "Native Heap") {
			fields := strings.fields(line, context.temp_allocator)
			if len(fields) >= 3 {
				if v, vok := strconv.parse_u64(fields[2]); vok {
					rep.native_heap_kb = v
					found = true
				}
			}
		} else if strings.has_prefix(line, "Graphics:") {
			rest := strings.trim_space(strings.trim_prefix(line, "Graphics:"))
			fields := strings.fields(rest, context.temp_allocator)
			if len(fields) >= 1 {
				if v, vok := strconv.parse_u64(fields[0]); vok {
					rep.graphics_kb = v
					found = true
				}
			}
		}
	}
	return rep, found
}

// perfetto_config_text generates a Perfetto textproto configuration capturing
// native ATrace sections for `pkg` alongside Android gfx/view/sched/freq data.
perfetto_config_text :: proc(pkg: string, duration_ms := 5000, allocator := context.allocator) -> string {
	dur := duration_ms > 0 ? duration_ms : 5000
	return fmt.aprintf(
`buffers: {{ size_kb: 32768 fill_policy: RING_BUFFER }}
duration_ms: %d
data_sources: {{
  config: {{
    name: "linux.ftrace"
    ftrace_config: {{
      ftrace_events: "sched/sched_switch"
      ftrace_events: "sched/sched_waking"
      ftrace_events: "power/cpu_frequency"
      atrace_categories: "gfx"
      atrace_categories: "view"
      atrace_categories: "am"
      atrace_categories: "wm"
      atrace_categories: "hal"
      atrace_apps: "%s"
    }}
  }}
}}
data_sources: {{
  config: {{
    name: "android.surfaceflinger.frametimeline"
  }}
}}
`, dur, pkg, allocator = allocator)
}

@(private = "file")
adb_shell_exec :: proc(adb_bin, serial: string, args: []string, al := context.temp_allocator) -> (string, bool) {
	cmd := make([dynamic]string, 0, len(args) + 4, context.temp_allocator)
	append(&cmd, adb_bin)
	if len(serial) > 0 {
		append(&cmd, "-s", serial)
	}
	append(&cmd, "shell")
	for a in args { append(&cmd, a) }
	st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, al)
	if err != nil || st.exit_code != 0 { return "", false }
	return string(out), true
}

// adb_capture_perfetto records a Perfetto trace on `serial` for `pkg` and pulls
// it to `out_path` on the host.
adb_capture_perfetto :: proc(
	serial, pkg, out_path: string,
	duration_ms := 5000,
	allocator := context.allocator,
) -> (ok: bool, err_msg: string) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false, strings.clone("adb not found on PATH", allocator) }
	cfg_txt := perfetto_config_text(pkg, duration_ms, context.temp_allocator)
	remote_trace := "/data/misc/perfetto-traces/chiib_bench.perfetto-trace"

	// Push config to /data/local/tmp and run perfetto --txt.
	tmp_cfg := fmt.tprintf("/tmp/chiib_perfetto_%d.pbtxt", os.get_pid())
	if werr := os.write_entire_file(tmp_cfg, transmute([]u8)cfg_txt); werr != nil {
		return false, strings.clone("failed to write temp perfetto config", allocator)
	}
	defer os.remove(tmp_cfg)

	push_cmd := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&push_cmd, adb_bin)
	if len(serial) > 0 { append(&push_cmd, "-s", serial) }
	append(&push_cmd, "push", tmp_cfg, "/data/local/tmp/chiib_perfetto.pbtxt")
	pst, _, _, perr := os.process_exec(os.Process_Desc{command = push_cmd[:]}, context.temp_allocator)
	if perr != nil || pst.exit_code != 0 {
		return false, strings.clone("adb push perfetto config failed", allocator)
	}

	_, rok := adb_shell_exec(adb_bin, serial, {
		"perfetto", "--txt", "-c", "/data/local/tmp/chiib_perfetto.pbtxt", "-o", remote_trace,
	})
	if !rok {
		return false, strings.clone("adb shell perfetto failed (ensure device supports perfetto)", allocator)
	}

	pull_cmd := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&pull_cmd, adb_bin)
	if len(serial) > 0 { append(&pull_cmd, "-s", serial) }
	append(&pull_cmd, "pull", remote_trace, out_path)
	lst, _, lerr_b, lperr := os.process_exec(os.Process_Desc{command = pull_cmd[:]}, context.temp_allocator)
	if lperr != nil || lst.exit_code != 0 {
		return false, fmt.aprintf("adb pull perfetto trace failed: %s", strings.trim_space(string(lerr_b)), allocator = allocator)
	}
	return true, ""
}

// run_android_bench builds (or inspects) an Android APK and runs cold-start,
// frame-time/jank, memory, and optional Perfetto benchmarks on a connected
// device/emulator.
run_android_bench :: proc(
	opts: Android_Bench_Opts,
	allocator := context.allocator,
) -> (rep: Android_Bench_Report, ok: bool, err_msg: string) {
	apk_path := opts.apk_path
	if len(apk_path) == 0 {
		built, bok, berr := build_android_apk_native(Apk_Build_Opts{
			app_dir       = opts.app_dir,
			abis          = opts.abis,
			manifest_path = opts.manifest_path,
			res_dir       = opts.res_dir,
		}, context.temp_allocator)
		if !bok {
			return {}, false, strings.clone(berr, allocator)
		}
		apk_path = built
	}

	apk_rep, aok := analyze_apk_size(apk_path, allocator)
	if !aok {
		return {}, false, strings.clone("failed to analyze APK size", allocator)
	}
	rep.apk = apk_rep

	pkg := opts.pkg
	if len(pkg) == 0 {
		if mp, _, mok := find_manifest(opts.app_dir, context.temp_allocator); mok {
			if m, lok := load_manifest(mp, context.temp_allocator); lok && len(m.android.pkg) > 0 {
				pkg = m.android.pkg
			}
		}
	}
	if len(pkg) == 0 { pkg = "org.chiib.app" }
	rep.pkg = strings.clone(pkg, allocator)

	if opts.apk_only {
		rep.ok = true
		return rep, true, ""
	}

	adb_bin, has_adb := find_tool_binary("adb", context.temp_allocator)
	if !has_adb {
		android_bench_report_destroy(&rep, allocator)
		return {}, false, strings.clone("adb not found on PATH", allocator)
	}

	serial := opts.serial
	if len(serial) > 0 {
		rep.serial = strings.clone(serial, allocator)
	}

	// Install APK.
	inst_cmd := make([dynamic]string, 0, 6, context.temp_allocator)
	append(&inst_cmd, adb_bin)
	if len(serial) > 0 { append(&inst_cmd, "-s", serial) }
	append(&inst_cmd, "install", "-r", apk_path)
	ist, _, ierr_b, ierr := os.process_exec(os.Process_Desc{command = inst_cmd[:]}, context.temp_allocator)
	if ierr != nil || ist.exit_code != 0 {
		android_bench_report_destroy(&rep, allocator)
		return {}, false, fmt.aprintf("adb install failed: %s", strings.trim_space(string(ierr_b)), allocator = allocator)
	}

	runs := opts.runs > 0 ? opts.runs : 5
	ttid_list := make([dynamic]f64, 0, runs, allocator)
	ttfd_list := make([dynamic]f64, 0, runs, allocator)
	component := fmt.tprintf("%s/org.chiib.ChiibActivity", pkg)

	for _ in 0 ..< runs {
		_, _ = adb_shell_exec(adb_bin, serial, {"am", "force-stop", pkg})
		time.sleep(300 * time.Millisecond)

		// Clear logcat before launch so TTFD marker belongs to this run.
		clr := make([dynamic]string, 0, 5, context.temp_allocator)
		append(&clr, adb_bin)
		if len(serial) > 0 { append(&clr, "-s", serial) }
		append(&clr, "logcat", "-c")
		_, _, _, _ = os.process_exec(os.Process_Desc{command = clr[:]}, context.temp_allocator)

		if start_out, sok := adb_shell_exec(adb_bin, serial, {"am", "start-activity", "-W", "-n", component}); sok {
			if ttid, _, tok := parse_am_start_time_ms(start_out); tok {
				append(&ttid_list, ttid)
			}
		}

		// Poll briefly for the native first-frame TTFD logcat marker.
		for _ in 0 ..< 20 {
			if lc, lok := adb_logcat_read(serial, context.temp_allocator); lok {
				if ttfd, fok := parse_ttfd_ms(lc); fok {
					append(&ttfd_list, ttfd)
					break
				}
			}
			time.sleep(100 * time.Millisecond)
		}
	}

	rep.ttid_samples = ttid_list[:]
	rep.ttfd_samples = ttfd_list[:]
	rep.ttid_ms = compute_bench_stats(rep.ttid_samples)
	rep.ttfd_ms = compute_bench_stats(rep.ttfd_samples)

	// Warmup + scroll/fling workload for gfxinfo framestats.
	time.sleep(500 * time.Millisecond)
	_, _ = adb_shell_exec(adb_bin, serial, {"dumpsys", "gfxinfo", pkg, "reset"})
	swipes := opts.swipe_rounds > 0 ? opts.swipe_rounds : 6
	for _ in 0 ..< swipes {
		_, _ = adb_shell_exec(adb_bin, serial, {"input", "swipe", "500", "1400", "500", "400", "250"})
		time.sleep(350 * time.Millisecond)
		_, _ = adb_shell_exec(adb_bin, serial, {"input", "swipe", "500", "400", "500", "1400", "250"})
		time.sleep(350 * time.Millisecond)
	}
	if gfx_out, gok := adb_shell_exec(adb_bin, serial, {"dumpsys", "gfxinfo", pkg, "framestats"}); gok {
		if gr, pok := parse_gfxinfo_framestats(gfx_out); pok {
			rep.gfxinfo = gr
		}
	}

	// Memory footprint after warmup & scroll workload.
	if mem_out, mok := adb_shell_exec(adb_bin, serial, {"dumpsys", "meminfo", pkg}); mok {
		if mr, pok := parse_meminfo(mem_out); pok {
			rep.meminfo = mr
		}
	}

	// Optional Perfetto system trace.
	if len(opts.perfetto_out) > 0 {
		pok, perr := adb_capture_perfetto(serial, pkg, opts.perfetto_out, opts.perfetto_ms, context.temp_allocator)
		if !pok {
			android_bench_report_destroy(&rep, allocator)
			return {}, false, strings.clone(perr, allocator)
		}
		rep.perfetto_trace = strings.clone(opts.perfetto_out, allocator)
	}

	rep.ok = true
	return rep, true, ""
}

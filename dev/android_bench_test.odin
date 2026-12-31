package dev

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import remote "chiib:inspect/remote"

@(test)
test_bench_stats_distribution :: proc(t: ^testing.T) {
	samples := []f64{100, 120, 110, 140, 130}
	st := compute_bench_stats(samples)
	testing.expect_value(t, st.count, 5)
	testing.expect_value(t, st.min, 100.0)
	testing.expect_value(t, st.p50, 120.0)
	testing.expect_value(t, st.max, 140.0)
	testing.expect_value(t, st.iqr, 20.0)
	testing.expect(t, math.abs(st.p90 - 136.0) < 0.01)
}

@(test)
test_parse_am_start_and_ttfd_and_crashes :: proc(t: ^testing.T) {
	am_out := `Starting: Intent { cmp=org.chiib.demo/org.chiib.ChiibActivity }
Status: ok
LaunchState: COLD
Activity: org.chiib.demo/org.chiib.ChiibActivity
TotalTime: 412
WaitTime: 425
Complete
`
	total, wait, ok := parse_am_start_time_ms(am_out)
	testing.expect(t, ok)
	testing.expect_value(t, total, 412.0)
	testing.expect_value(t, wait, 425.0)

	lc := `12-31 12:00:00.100 I Chiib: [chiib/shell] first frame rendered
12-31 12:00:00.101 I Chiib: [chiib/bench] ttfd_ms=184.50
`
	ttfd, tok := parse_ttfd_ms(lc)
	testing.expect(t, tok)
	testing.expect_value(t, ttfd, 184.5)

	clean, msg := parse_logcat_crashes(lc, "org.chiib.demo")
	testing.expect(t, clean)
	testing.expect_value(t, msg, "")

	crash_lc := "12-31 12:00:01.000 E AndroidRuntime: FATAL EXCEPTION: main\n"
	clean2, msg2 := parse_logcat_crashes(crash_lc, "org.chiib.demo")
	defer delete(msg2)
	testing.expect(t, !clean2)
	testing.expect(t, strings.contains(msg2, "FATAL EXCEPTION"))
}

@(test)
test_parse_gfxinfo_and_meminfo :: proc(t: ^testing.T) {
	gfx := `Total frames rendered: 240
Janky frames: 6 (2.50%)
50th percentile: 6ms
90th percentile: 11ms
99th percentile: 15ms
---PROFILEDATA---
Flags,IntendedVsync,Vsync,OldestInputEvent,NewestInputEvent,HandleInputStart,AnimationStart,PerformTraversalsStart,DrawStart,SyncQueued,SyncStart,IssueDrawCommandsStart,SwapBuffers,FrameCompleted
0,1000000000,1000000000,0,0,0,0,0,0,0,0,0,0,1005000000
0,2000000000,2000000000,0,0,0,0,0,0,0,0,0,0,2008000000
0,3000000000,3000000000,0,0,0,0,0,0,0,0,0,0,3012000000
1,4000000000,4000000000,0,0,0,0,0,0,0,0,0,0,4099000000
---PROFILEDATA---
`
	gr, gok := parse_gfxinfo_framestats(gfx)
	testing.expect(t, gok)
	testing.expect_value(t, gr.total_frames, 240)
	testing.expect_value(t, gr.janky_frames, 6)
	testing.expect_value(t, gr.frame_ms.count, 3) // Flags=1 row skipped
	testing.expect_value(t, gr.frame_ms.min, 5.0)
	testing.expect_value(t, gr.frame_ms.p50, 8.0)
	testing.expect_value(t, gr.frame_ms.max, 12.0)

	mem_out := `
  Native Heap    18432    18000        0        0    32768    20000    12768
     Graphics:    12288
    TOTAL PSS:    45056            TOTAL RSS:    98304
`
	mr, mok := parse_meminfo(mem_out)
	testing.expect(t, mok)
	testing.expect_value(t, mr.total_pss_kb, u64(45056))
	testing.expect_value(t, mr.native_heap_kb, u64(18432))
	testing.expect_value(t, mr.graphics_kb, u64(12288))
}

@(test)
test_analyze_apk_size_zip_central_directory :: proc(t: ^testing.T) {
	// Build a minimal valid zip central directory + EOCD with 4 entries.
	append_cd_entry :: proc(buf: ^[dynamic]u8, name: string, comp_size: u32) {
		hdr: [46]u8
		hdr[0], hdr[1], hdr[2], hdr[3] = 0x50, 0x4b, 0x01, 0x02
		endian.put_u32(hdr[20:24], .Little, comp_size)
		endian.put_u16(hdr[28:30], .Little, u16(len(name)))
		for b in hdr { append(buf, b) }
		for b in transmute([]u8)name { append(buf, b) }
	}

	buf := make([dynamic]u8, 0, 512)
	defer delete(buf)
	cd_off := u32(len(buf))
	append_cd_entry(&buf, "lib/arm64-v8a/libchiib_app.so", 1_500_000)
	append_cd_entry(&buf, "classes.dex", 25_000)
	append_cd_entry(&buf, "assets/scripts/app.luau", 4_000)
	append_cd_entry(&buf, "resources.arsc", 3_000)
	cd_size := u32(len(buf)) - cd_off

	eocd: [22]u8
	eocd[0], eocd[1], eocd[2], eocd[3] = 0x50, 0x4b, 0x05, 0x06
	endian.put_u16(eocd[8:10], .Little, 4)
	endian.put_u16(eocd[10:12], .Little, 4)
	endian.put_u32(eocd[12:16], .Little, cd_size)
	endian.put_u32(eocd[16:20], .Little, cd_off)
	for b in eocd { append(&buf, b) }

	tmp := fmt.tprintf("/tmp/chiib_test_apk_%d.apk", os.get_pid())
	defer os.remove(tmp)
	testing.expect(t, os.write_entire_file(tmp, buf[:]) == nil)

	rep, ok := analyze_apk_size(tmp)
	defer delete(rep.apk_path)
	testing.expect(t, ok)
	testing.expect_value(t, rep.entry_count, 4)
	testing.expect_value(t, rep.native_lib_bytes, u64(1_500_000))
	testing.expect_value(t, rep.dex_bytes, u64(25_000))
	testing.expect_value(t, rep.assets_bytes, u64(4_000))
	testing.expect_value(t, rep.arsc_bytes, u64(3_000))
}

@(test)
test_android_test_find_node_and_perfetto_config :: proc(t: ^testing.T) {
	nodes := []remote.Tree_Node_Dto{
		{idx = 0, debug_name = "root", x = 0, y = 0, w = 400, h = 800},
		{idx = 1, debug_name = "save_btn", text = "Save Changes", x = 20, y = 100, w = 120, h = 44},
	}
	n, ok := android_test_find_node(nodes, "save_btn")
	testing.expect(t, ok && n.idx == 1)

	n2, ok2 := android_test_find_node(nodes, "Changes")
	testing.expect(t, ok2 && n2.idx == 1)

	cfg := perfetto_config_text("org.chiib.nia", 4000)
	defer delete(cfg)
	testing.expect(t, strings.contains(cfg, `atrace_apps: "org.chiib.nia"`))
	testing.expect(t, strings.contains(cfg, "duration_ms: 4000"))
}

package maint

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import bind "chiib:bindings"
import bind_m3 "chiib:bindings/material3"
import bind_wdg "chiib:bindings/widgets"

@(private = "file")
Cmd_Task :: struct {
	argv: []string,
}

@(private = "file")
run_cmd_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Cmd_Task)user
	return exec_cmd(t.argv)
}

@(private = "file")
Test_Pkg_Task :: struct {
	pkg:    string,
	tmpdir: string,
}

@(private = "file")
run_test_pkg_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Test_Pkg_Task)user
	safe, _ := strings.replace_all(t.pkg, "/", "_", context.temp_allocator)
	out_bin := fmt.tprintf("%s/test-%s.bin", t.tmpdir, safe)
	ok, out := exec_cmd({"odin", "test", t.pkg, "-collection:chiib=.", "-o:none", "-define:ODIN_TEST_THREADS=2", fmt.tprintf("-out:%s", out_bin)})
	if !ok {
		if strings.contains(out, "no procedures with @(test)") {
			delete(out)
			return true, ""
		}
		return false, out
	}
	if strings.contains(out, "[WARN ]") {
		warn_b := strings.builder_make(context.allocator)
		has_other := false
		has_png := false
		has_160 := false
		for line in strings.split_lines(out, context.temp_allocator) {
			if !strings.contains(line, "[WARN ]") { continue }
			strings.write_string(&warn_b, line)
			strings.write_byte(&warn_b, '\n')
			if strings.contains(line, "images.test_decode_png_fixture") {
				has_png = true
				if strings.contains(line, "160B/") { has_160 = true }
			} else {
				has_other = true
			}
		}
		delete(out)
		if has_png && has_160 && !has_other {
			strings.write_string(&warn_b, "[allow] images.test_decode_png_fixture known core:image/png 160B leak")
			return true, strings.to_string(warn_b)
		}
		fmt.sbprintf(&warn_b, "unexpected leak warning in package %s", t.pkg)
		return false, strings.to_string(warn_b)
	}
	delete(out)
	return true, ""
}

@(private = "file")
Fuzz_Task :: struct {
	tmpdir: string,
}

@(private = "file")
run_fuzz_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Fuzz_Task)user
	bin := fmt.tprintf("%s/chiib-fuzz", t.tmpdir)
	ok, out := exec_cmd({"odin", "build", "examples/fuzz", "-collection:chiib=.", "-o:none", fmt.tprintf("-out:%s", bin)})
	if !ok { return false, out }
	delete(out)
	st, stdout_b, stderr_b, perr := os.process_exec(os.Process_Desc{
		command = {bin, "-seed", "1", "-count", "500"},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		msg := len(stderr_b) > 0 ? string(stderr_b) : string(stdout_b)
		return false, strings.clone(msg)
	}
	return true, strings.clone(string(stdout_b))
}

@(private = "file")
Shaders_Task :: struct {
	tmpdir: string,
}

@(private = "file")
compare_spv_dir :: proc(src_dir, gen_dir: string) -> (bool, string) {
	f, err := os.open(src_dir)
	if err != nil { return true, "" }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return true, "" }
	for e in entries {
		if !strings.has_suffix(e.name, ".spv") { continue }
		a, aerr := os.read_entire_file_from_path(fmt.tprintf("%s/%s", src_dir, e.name), context.temp_allocator)
		b, berr := os.read_entire_file_from_path(fmt.tprintf("%s/%s", gen_dir, e.name), context.temp_allocator)
		if aerr != nil || berr != nil || string(a) != string(b) {
			return false, fmt.aprintf("shader drift: %s/%s", src_dir, e.name)
		}
	}
	return true, ""
}

@(private = "file")
run_shaders_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Shaders_Task)user
	shdir := fmt.tprintf("%s/shaders", t.tmpdir)
	_ = os.make_directory_all(shdir)
	ok, out := exec_cmd({"sh", "scripts/compile-vulkan-shaders.sh", shdir})
	if !ok { return false, out }
	delete(out)
	if ok1, m1 := compare_spv_dir("backends/vulkan/shaders", shdir); !ok1 { return false, m1 }
	if ok2, m2 := compare_spv_dir("examples/cad_viewport/shaders", fmt.tprintf("%s/cad_viewport", shdir)); !ok2 { return false, m2 }
	if ok3, m3 := compare_spv_dir("examples/effects/shaders", fmt.tprintf("%s/effects", shdir)); !ok3 { return false, m3 }
	return true, ""
}

@(private = "file")
Abi_Task :: struct {
	root:   string,
	tmpdir: string,
}

@(private = "file")
run_abi_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Abi_Task)user
	cmd := fmt.tprintf(`
if command -v cc >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1; then
  abi_cflags=""
  pkg-config --exists freetype2 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags freetype2 2>/dev/null)"
  pkg-config --exists harfbuzz 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags harfbuzz 2>/dev/null)"
  pkg-config --exists libpipewire-0.3 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags libpipewire-0.3 2>/dev/null)"
  [ -d /usr/include/ffmpeg ] && abi_cflags="$abi_cflags -I/usr/include/ffmpeg"
  cc -std=c11 -D_GNU_SOURCE $abi_cflags scripts/verify-abi.c -o "%s/verify-abi" && "%s/verify-abi"
  if [ -f "%s/.android-deps/include/freetype2/ft2build.h" ]; then
    cc -std=c11 -D_GNU_SOURCE -I"%s/.android-deps/include/freetype2" scripts/verify-abi.c -o "%s/verify-abi-ft213" && "%s/verify-abi-ft213"
  fi
else
  echo "skip: cc or pkg-config not installed"
fi`, t.tmpdir, t.tmpdir, t.root, t.root, t.tmpdir, t.tmpdir)
	return exec_cmd({"sh", "-eu", "-c", cmd})
}

@(private = "file")
scan_doc_links_dir :: proc(dir: string, missing: ^[dynamic]string) {
	f, err := os.open(dir)
	if err != nil { return }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return }
	for e in entries {
		full := fmt.tprintf("%s/%s", dir, e.name)
		if e.type == .Directory {
			scan_doc_links_dir(full, missing)
			continue
		}
		if !strings.has_suffix(e.name, ".odin") { continue }
		data, derr := os.read_entire_file_from_path(full, context.temp_allocator)
		if derr != nil { continue }
		s := string(data)
		needle := "docs/design/"
		for {
			idx := strings.index(s, needle)
			if idx < 0 { break }
			s = s[idx:]
			end := len(needle)
			for end < len(s) {
				c := s[end]
				ok_c := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
					(c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-'
				if !ok_c { break }
				end += 1
			}
			ref := s[:end]
			if strings.has_suffix(ref, ".md") && !os.exists(ref) {
				append(missing, strings.clone(ref, context.temp_allocator))
			}
			s = s[end:]
		}
	}
}

@(private = "file")
run_doc_links_task :: proc(_: rawptr) -> (bool, string) {
	dirs := []string{
		"ui", "widgets", "render", "text", "buffer", "images", "video", "audio",
		"platform", "shell", "hot", "dev", "backends", "examples", "tools",
	}
	missing := make([dynamic]string, 0, 4, context.temp_allocator)
	for d in dirs {
		if os.exists(d) { scan_doc_links_dir(d, &missing) }
	}
	if len(missing) == 0 { return true, "" }
	b := strings.builder_make(context.allocator)
	for m in missing {
		fmt.sbprintf(&b, "missing design doc: %s\n", m)
	}
	return false, strings.to_string(b)
}

// verify_luau_defs_sync checks that every proc and scope registered in
// `bind.register_widgets` and `bind.register_material3` has a declaration in
// `luau/chiib.d.luau`.
verify_luau_defs_sync :: proc(defs_path: string) -> (bool, string) {
	data, err := os.read_entire_file_from_path(defs_path, context.temp_allocator)
	if err != nil {
		return false, fmt.aprintf("could not read %s", defs_path)
	}
	src := string(data)

	reg: bind.Registry
	bind.registry_init(&reg, context.allocator)
	defer bind.registry_destroy(&reg)

	wmod := bind.register_module(&reg, "wdg")
	bind_wdg.register(wmod)
	mmod := bind.register_module(&reg, "material3")
	bind_m3.register(mmod)

	missing := strings.builder_make(context.allocator)
	count := 0
	check_mod := proc(mod: ^bind.Module, src: string, missing: ^strings.Builder, count: ^int) {
		for p in mod.procs {
			needle := fmt.tprintf("\t%s:", p.name)
			if !strings.contains(src, needle) {
				fmt.sbprintf(missing, "luau/chiib.d.luau missing %s.%s\n", mod.name, p.name)
				count^ += 1
			}
		}
		for sc in mod.scopes {
			needle := fmt.tprintf("\t%s:", sc.name)
			if !strings.contains(src, needle) {
				fmt.sbprintf(missing, "luau/chiib.d.luau missing %s.%s\n", mod.name, sc.name)
				count^ += 1
			}
		}
	}
	check_mod(wmod, src, &missing, &count)
	check_mod(mmod, src, &missing, &count)
	if count > 0 {
		return false, strings.to_string(missing)
	}
	strings.builder_destroy(&missing)
	return true, ""
}

@(private = "file")
build_canonical_api_json :: proc(allocator := context.allocator) -> (string, bool) {
	reg: bind.Registry
	bind.registry_init(&reg, context.allocator)
	defer bind.registry_destroy(&reg)

	wmod := bind.register_module(&reg, "wdg", "Standard desktop & cross-platform widgets.")
	bind_wdg.register(wmod)
	mmod := bind.register_module(&reg, "material3", "Material 3 design system widgets and scopes.")
	bind_m3.register(mmod)

	return bind.emit_registry_json(&reg, allocator)
}

verify_api_json_sync :: proc(json_path: string) -> (bool, string) {
	gen, ok := build_canonical_api_json(context.temp_allocator)
	if !ok { return false, strings.clone("failed to generate canonical api.json") }
	cur, rerr := os.read_entire_file_from_path(json_path, context.temp_allocator)
	if rerr != nil {
		return false, fmt.aprintf("missing %s (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", json_path)
	}
	if string(cur) != gen {
		return false, fmt.aprintf("%s drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", json_path)
	}
	return true, ""
}

cmd_sync_bindings :: proc(root: string, args: []string) -> int {
	_ = root
	check_only := false
	for a in args {
		if a == "--check" { check_only = true }
	}
	if check_only {
		ok, msg := verify_api_json_sync("bindings/api.json")
		if !ok {
			fmt.eprintln(msg)
			delete(msg)
			return 1
		}
		fmt.println("bindings/api.json: up to date")
		return 0
	}
	gen, ok := build_canonical_api_json(context.temp_allocator)
	if !ok {
		fmt.eprintln("maint sync-bindings: failed to generate api.json")
		return 1
	}
	if werr := os.write_entire_file("bindings/api.json", transmute([]u8)gen); werr != nil {
		fmt.eprintln("maint sync-bindings: failed to write bindings/api.json")
		return 1
	}
	fmt.printf("wrote bindings/api.json (%d bytes)\n", len(gen))
	return 0
}

@(private = "file")
run_luau_defs_task :: proc(_: rawptr) -> (bool, string) {
	if ok, msg := verify_luau_defs_sync("luau/chiib.d.luau"); !ok {
		return false, msg
	}
	return verify_api_json_sync("bindings/api.json")
}

cmd_sync_luau_defs :: proc(root: string, args: []string) -> int {
	_ = root
	check_only := false
	for a in args {
		if a == "--check" { check_only = true }
	}
	ok, msg := verify_luau_defs_sync("luau/chiib.d.luau")
	if !ok {
		fmt.eprint(msg)
		delete(msg)
		return 1
	}
	if !check_only && os.exists("editors/vscode") {
		if data, err := os.read_entire_file_from_path("luau/chiib.d.luau", context.temp_allocator); err == nil {
			_ = os.write_entire_file("editors/vscode/chiib.d.luau", data)
		}
	}
	fmt.println("luau/chiib.d.luau: all registered wdg & material3 bindings declared")
	return 0
}

cmd_check :: proc(root: string, args: []string) -> int {
	_ = args
	jobs_n := default_jobs()
	when ODIN_OS == .Linux {
		if !os.exists("images/vector_shim/lib/linux_amd64/libchiib_vector.a") {
			fmt.eprintln("missing images/vector_shim/lib/linux_amd64/libchiib_vector.a; run: sh scripts/build-vector-shim.sh")
			return 1
		}
	}

	tmpdir := fmt.tprintf("/tmp/chiib-maint-check-%d", os.get_pid())
	_ = os.make_directory_all(tmpdir)
	defer _ = os.remove_all(tmpdir)

	fmt.printf("== odin check (test-less) + odin test (JOBS=%d) ==\n", jobs_n)
	phase1 := make([dynamic]Job, 0, 48)
	defer delete(phase1)
	cmd_tasks := make([dynamic]Cmd_Task, 0, 64)
	defer delete(cmd_tasks)
	test_tasks := make([dynamic]Test_Pkg_Task, 0, 48)
	defer delete(test_tasks)

	check_pkgs := []string{"platform", "icons", "platform/mobile", "bindings/widgets", "bindings/material3"}
	for pkg in check_pkgs {
		argv := make([]string, 4, context.temp_allocator)
		argv[0] = "odin"; argv[1] = "check"; argv[2] = pkg; argv[3] = "-collection:chiib=."
		// Append -no-entry-point
		full_argv := make([]string, 5, context.temp_allocator)
		copy(full_argv, argv)
		full_argv[4] = "-no-entry-point"
		append(&cmd_tasks, Cmd_Task{argv = full_argv})
	}
	for _, i in check_pkgs {
		append(&phase1, Job{
			name = fmt.tprintf("check:%s", check_pkgs[i]),
			fn   = run_cmd_task,
			user = &cmd_tasks[i],
		})
	}

	base_tests := []string{
		"app", "logging", "ui", "widgets", "widgets/material3", "hot", "render",
		"text", "buffer", "images", "video", "audio", "audio/aaudio", "video/android",
		"platform/android", "backends/software", "http", "http/inspect",
		"icons/compiler", "plugin", "capabilities", "bindings", "storage", "luau", "luau/std",
	}
	for pkg in base_tests {
		append(&test_tasks, Test_Pkg_Task{pkg = pkg, tmpdir = tmpdir})
	}
	when ODIN_OS == .Linux {
		linux_tests := []string{
			"shell", "inspect", "inspect/remote", "dev", "platform/dbus",
			"platform/wayland", "backends/vulkan", "audio/pipewire", "video/ffmpeg",
		}
		for pkg in linux_tests {
			append(&test_tasks, Test_Pkg_Task{pkg = pkg, tmpdir = tmpdir})
		}
	}
	for &t in test_tasks {
		append(&phase1, Job{
			name = fmt.tprintf("test:%s", t.pkg),
			fn   = run_test_pkg_task,
			user = &t,
		})
	}

	ui_insp_argv := []string{
		"odin", "test", "ui", "-collection:chiib=.", "-o:none",
		"-define:CHIIB_INSPECT=true", fmt.tprintf("-out:%s/test-ui-inspect.bin", tmpdir),
	}
	ui_insp_task := Cmd_Task{argv = ui_insp_argv}
	append(&phase1, Job{name = "test:ui-inspect", fn = run_cmd_task, user = &ui_insp_task})

	if !run_jobs(phase1[:], jobs_n) { return 1 }

	fmt.printf("== examples build + fuzz + shaders + ABI + docs + defs (JOBS=%d) ==\n", jobs_n)
	phase2 := make([dynamic]Job, 0, 48)
	defer delete(phase2)
	p2_cmds := make([dynamic]Cmd_Task, 0, 48)
	defer delete(p2_cmds)

	fuzz_t := Fuzz_Task{tmpdir = tmpdir}
	shaders_t := Shaders_Task{tmpdir = tmpdir}
	abi_t := Abi_Task{root = root, tmpdir = tmpdir}
	append(&phase2, Job{name = "fuzz", fn = run_fuzz_task, user = &fuzz_t})
	append(&phase2, Job{name = "shaders", fn = run_shaders_task, user = &shaders_t})
	append(&phase2, Job{name = "abi", fn = run_abi_task, user = &abi_t})
	append(&phase2, Job{name = "doc-links", fn = run_doc_links_task})
	append(&phase2, Job{name = "luau-defs-sync", fn = run_luau_defs_task})

	examples := []string{
		"counter", "imageview", "settings", "editor", "graph", "cad_viewport",
		"dataview", "multiwindow", "workbench", "perf", "layout_bench", "effects",
		"subsurface", "video", "svg_demo", "inline_flow", "telemetry", "input_studio",
	}
	for ex in examples {
		argv := make([]string, 6, context.temp_allocator)
		argv[0] = "odin"; argv[1] = "build"; argv[2] = fmt.tprintf("examples/%s", ex)
		argv[3] = "-collection:chiib=."; argv[4] = "-o:none"
		argv[5] = fmt.tprintf("-out:%s/chiib-ex-%s", tmpdir, ex)
		append(&p2_cmds, Cmd_Task{argv = argv})
	}
	when ODIN_OS == .Linux {
		tools := []struct { name, path, extra: string }{
			{"tool:chiib-hot", "tools/chiib-hot", "-define:CHIIB_INSPECT=true"},
			{"tool:chiib", "tools/chiib", ""},
			{"tool:chiib-rpc", "tools/chiib-rpc", ""},
			{"tool:chiib-dap", "tools/chiib-dap", ""},
			{"tool:chiib-icons", "tools/chiib-icons", ""},
			{"tool:chiib-inspect", "tools/chiib-inspect", ""},
			{"tool:maint", "tools/maint", ""},
		}
		for tl in tools {
			if len(tl.extra) > 0 {
				argv := make([]string, 7, context.temp_allocator)
				argv[0] = "odin"; argv[1] = "build"; argv[2] = tl.path
				argv[3] = tl.extra; argv[4] = "-collection:chiib=."; argv[5] = "-o:none"
				argv[6] = fmt.tprintf("-out:%s/%s", tmpdir, filepath.base(tl.path))
				append(&p2_cmds, Cmd_Task{argv = argv})
			} else {
				argv := make([]string, 6, context.temp_allocator)
				argv[0] = "odin"; argv[1] = "build"; argv[2] = tl.path
				argv[3] = "-collection:chiib=."; argv[4] = "-o:none"
				argv[5] = fmt.tprintf("-out:%s/%s", tmpdir, filepath.base(tl.path))
				append(&p2_cmds, Cmd_Task{argv = argv})
			}
		}
		wb_argv := make([]string, 8, context.temp_allocator)
		wb_argv[0] = "odin"; wb_argv[1] = "build"; wb_argv[2] = "examples/workbench"
		wb_argv[3] = "-build-mode:dll"; wb_argv[4] = "-define:CHIIB_HOT=true"
		wb_argv[5] = "-collection:chiib=."; wb_argv[6] = "-o:none"
		wb_argv[7] = fmt.tprintf("-out:%s/workbench.so", tmpdir)
		append(&p2_cmds, Cmd_Task{argv = wb_argv})
	}

	idx := 0
	for ex in examples {
		append(&phase2, Job{name = fmt.tprintf("example:%s", ex), fn = run_cmd_task, user = &p2_cmds[idx]})
		idx += 1
	}
	when ODIN_OS == .Linux {
		tool_names := []string{
			"tool:chiib-hot", "tool:chiib", "tool:chiib-rpc", "tool:chiib-dap",
			"tool:chiib-icons", "tool:chiib-inspect", "tool:maint", "hot-dll:workbench",
		}
		for tn in tool_names {
			append(&phase2, Job{name = tn, fn = run_cmd_task, user = &p2_cmds[idx]})
			idx += 1
		}
	}

	if !run_jobs(phase2[:], jobs_n) { return 1 }
	fmt.println("check OK")
	return 0
}

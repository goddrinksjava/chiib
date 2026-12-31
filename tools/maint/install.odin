package maint

import "core:fmt"
import "core:os"
import "core:strings"

@(private = "file")
Tool_Build :: struct {
	name: string,
	argv: []string,
}

@(private = "file")
run_tool_build :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Tool_Build)user
	return exec_cmd(t.argv)
}

cmd_install_tools :: proc(root: string, args: []string) -> int {
	_ = root
	prefix := ""
	ver := ""
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--prefix":
			if i + 1 < len(args) { prefix = args[i + 1]; i += 1 }
		case "--version":
			if i + 1 < len(args) { ver = args[i + 1]; i += 1 }
		}
	}
	if len(prefix) == 0 {
		if env, ok := os.lookup_env("PREFIX", context.temp_allocator); ok && len(env) > 0 {
			prefix = env
		} else if home, hok := os.lookup_env("HOME", context.temp_allocator); hok && len(home) > 0 {
			prefix = fmt.tprintf("%s/.local", home)
		} else {
			prefix = ".local"
		}
	}
	if len(ver) == 0 {
		if env, ok := os.lookup_env("CHIIB_VERSION", context.temp_allocator); ok && len(env) > 0 {
			ver = env
		}
	}

	bindir := fmt.tprintf("%s/bin", prefix)
	_ = os.make_directory_all(bindir)

	ver_flag := len(ver) > 0 ? fmt.tprintf("-define:CHIIB_VERSION=%s", ver) : ""

	make_argv := proc(path, out_path, opt_flag: string, extra1, extra2: string) -> []string {
		a := make([dynamic]string, 0, 9, context.temp_allocator)
		append(&a, "odin", "build", path, "-collection:chiib=.")
		if len(extra1) > 0 { append(&a, extra1) }
		if len(extra2) > 0 { append(&a, extra2) }
		append(&a, opt_flag)
		if opt_flag == "-o:speed" { append(&a, "-use-separate-modules") }
		append(&a, fmt.tprintf("-out:%s", out_path))
		return a[:]
	}

	builds := [6]Tool_Build{
		{"chiib-hot", make_argv("tools/chiib-hot", fmt.tprintf("%s/chiib-hot", bindir), "-o:speed", "-define:CHIIB_INSPECT=true", "")},
		{"chiib", make_argv("tools/chiib", fmt.tprintf("%s/chiib", bindir), "-o:minimal", ver_flag, "")},
		{"chiib-rpc", make_argv("tools/chiib-rpc", fmt.tprintf("%s/chiib-rpc", bindir), "-o:minimal", ver_flag, "")},
		{"chiib-dap", make_argv("tools/chiib-dap", fmt.tprintf("%s/chiib-dap", bindir), "-o:minimal", ver_flag, "")},
		{"chiib-icons", make_argv("tools/chiib-icons", fmt.tprintf("%s/chiib-icons", bindir), "-o:speed", "", "")},
		{"chiib-inspect", make_argv("tools/chiib-inspect", fmt.tprintf("%s/chiib-inspect", bindir), "-o:speed", ver_flag, "")},
	}

	jobs := make([]Job, len(builds), context.temp_allocator)
	for &b, i in builds {
		fmt.printf("Installing %s -> %s/%s\n", b.name, bindir, b.name)
		jobs[i] = Job{name = b.name, fn = run_tool_build, user = &b}
	}
	if !run_jobs(jobs, default_jobs()) { return 1 }
	fmt.printf("Installed: %s/chiib, %s/chiib-rpc, %s/chiib-dap, %s/chiib-hot, %s/chiib-icons, %s/chiib-inspect\n",
		bindir, bindir, bindir, bindir, bindir, bindir)
	return 0
}

cmd_build_shims :: proc(root: string, args: []string) -> int {
	_ = root
	target := len(args) > 0 ? args[0] : "all"
	run_sh := proc(script: string, extra: ..string) -> bool {
		argv := make([dynamic]string, 0, 2 + len(extra), context.temp_allocator)
		append(&argv, "sh", script)
		for e in extra { append(&argv, e) }
		fmt.printf("== %s ==\n", script)
		ok, out := exec_cmd(argv[:])
		if len(strings.trim_space(out)) > 0 { fmt.println(strings.trim_right_space(out)) }
		delete(out)
		return ok
	}
	switch target {
	case "vector":
		return run_sh("scripts/build-vector-shim.sh") ? 0 : 1
	case "luau":
		return run_sh("scripts/build-luau-shim.sh") ? 0 : 1
	case "luau-analysis":
		return run_sh("scripts/build-luau-analysis-shim.sh") ? 0 : 1
	case "sqlite":
		return run_sh("scripts/build-sqlite.sh", "--linux") ? 0 : 1
	case "icu4x":
		return run_sh("scripts/build-icu4x.sh", "--linux") ? 0 : 1
	case "android-deps":
		return run_sh("scripts/build-android-deps.sh") ? 0 : 1
	case "all":
		if !run_sh("scripts/build-vector-shim.sh") { return 1 }
		if !run_sh("scripts/build-luau-shim.sh") { return 1 }
		if !run_sh("scripts/build-sqlite.sh", "--linux") { return 1 }
		if !run_sh("scripts/build-icu4x.sh", "--linux") { return 1 }
		return 0
	case:
		fmt.eprintf("maint build-shims: unknown target '%s' (expected vector|luau|luau-analysis|sqlite|icu4x|android-deps|all)\n", target)
		return 2
	}
}

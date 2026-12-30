package maint

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// validate_semver checks that `raw` (with optional leading `v`) is `X.Y.Z`.
validate_semver :: proc(raw: string) -> (clean: string, ok: bool) {
	v := strings.trim_space(raw)
	v = strings.trim_prefix(v, "v")
	parts := strings.split(v, ".", context.temp_allocator)
	if len(parts) != 3 { return "", false }
	for p in parts {
		if len(p) == 0 { return "", false }
		if _, pok := strconv.parse_int(p); !pok { return "", false }
	}
	return v, true
}

@(private = "file")
replace_in_file :: proc(path, old_ver, new_ver: string) -> (changed: bool, err_msg: string) {
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil {
		return false, fmt.tprintf("failed to read %s", path)
	}
	src := string(data)
	out, was_alloc := strings.replace_all(src, old_ver, new_ver, context.temp_allocator)
	_ = was_alloc
	if out == src { return false, "" }
	if werr := os.write_entire_file(path, transmute([]u8)out); werr != nil {
		return false, fmt.tprintf("failed to write %s", path)
	}
	return true, ""
}

cmd_release :: proc(root: string, args: []string) -> int {
	_ = root
	new_raw := ""
	do_commit := false
	do_tag := false
	for a in args {
		switch a {
		case "--commit": do_commit = true
		case "--tag":    do_tag = true; do_commit = true
		case:
			if len(new_raw) == 0 && !strings.has_prefix(a, "-") {
				new_raw = a
			}
		}
	}
	if len(new_raw) == 0 {
		fmt.eprintln("maint release: usage: release <X.Y.Z> [--commit] [--tag]")
		return 2
	}
	new_ver, vok := validate_semver(new_raw)
	if !vok {
		fmt.eprintf("maint release: invalid semver '%s' (expected X.Y.Z)\n", new_raw)
		return 2
	}
	cur_bytes, rerr := os.read_entire_file_from_path("VERSION", context.temp_allocator)
	if rerr != nil {
		fmt.eprintln("maint release: missing VERSION file at repo root")
		return 1
	}
	old_ver, ook := validate_semver(string(cur_bytes))
	if !ook {
		fmt.eprintln("maint release: invalid version in VERSION file")
		return 1
	}
	if old_ver == new_ver {
		fmt.printf("maint release: already at %s\n", new_ver)
		return 0
	}

	files := []string{
		"VERSION",
		"dev/manifest.odin",
		"dev/dev_test.odin",
		".github/workflows/release.yml",
		"editors/vscode/package.json",
		"editors/vscode/package-lock.json",
	}
	for f in files {
		if !os.exists(f) { continue }
		_, emsg := replace_in_file(f, old_ver, new_ver)
		if len(emsg) > 0 {
			fmt.eprintf("maint release: %s\n", emsg)
			return 1
		}
		fmt.printf("updated %s (%s -> %s)\n", f, old_ver, new_ver)
	}

	ok, out := exec_cmd({"odin", "test", "dev", "-collection:chiib=."})
	if !ok {
		fmt.eprintf("maint release: dev tests failed:\n%s\n", out)
		delete(out)
		return 1
	}
	delete(out)

	if do_commit {
		add_argv := make([dynamic]string, 0, len(files) + 2, context.temp_allocator)
		append(&add_argv, "git", "add")
		for f in files {
			if os.exists(f) { append(&add_argv, f) }
		}
		if aok, aout := exec_cmd(add_argv[:]); !aok {
			fmt.eprintf("maint release: git add failed:\n%s\n", aout)
			delete(aout)
			return 1
		}
		msg := fmt.tprintf("Release %s", new_ver)
		if cok, cout := exec_cmd({"git", "commit", "-m", msg}); !cok {
			fmt.eprintf("maint release: git commit failed:\n%s\n", cout)
			delete(cout)
			return 1
		}
		fmt.printf("committed: %s\n", msg)
	}
	if do_tag {
		tag := fmt.tprintf("v%s", new_ver)
		tmsg := fmt.tprintf("chiib %s", tag)
		if tok, tout := exec_cmd({"git", "tag", "-a", tag, "-m", tmsg}); !tok {
			fmt.eprintf("maint release: git tag failed:\n%s\n", tout)
			delete(tout)
			return 1
		}
		fmt.printf("tagged: %s (push with: git push origin master %s)\n", tag, tag)
	}
	return 0
}

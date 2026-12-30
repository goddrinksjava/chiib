package maint

// Repo-only maintainer task runner for chiib (never distributed in releases).
//
// Usage:
//   odin run tools/maint -collection:chiib=. -- <command> [args...]
//
// Commands:
//   check                       Run full repo gate (check, test, examples, fuzz, shaders, ABI, docs, luau defs)
//   install-tools [--prefix P] [--version V]
//                               Build and install chiib CLI & tools in parallel
//   release <ver> [--commit] [--tag]
//                               Bump VERSION and all versioned files, verify dev tests, optionally commit/tag
//   sync-luau-defs [--check]    Verify luau/chiib.d.luau covers all registered wdg/material3 bindings
//   build-shims [luau|luau-analysis|vector|android-deps|all]
//                               Build native C/C++ shims

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

usage :: proc() {
	fmt.eprintln(`chiib maintainer tool (repo-only)

Usage:
  odin run tools/maint -collection:chiib=. -- <command> [args...]

Commands:
  check                                   Run full check/test/examples/fuzz/shaders/ABI/docs gate
  install-tools [--prefix P] [--version V] Build & install chiib tools into <prefix>/bin
  release <version> [--commit] [--tag]    Bump version across repo, test dev, optionally commit/tag
  sync-luau-defs [--check]                Verify luau/chiib.d.luau matches registered bindings
  sync-bindings [--check]                 Generate or verify bindings/api.json canonical IR
  build-shims [target]                    Build native shims (luau|luau-analysis|vector|android-deps|all)`)
}

find_repo_root :: proc(allocator := context.allocator) -> (string, bool) {
	wd, err := os.get_working_directory(context.temp_allocator)
	if err != nil { return "", false }
	cur := wd
	for _ in 0 ..< 16 {
		if os.exists(fmt.tprintf("%s/ui/declare.odin", cur)) &&
		   os.exists(fmt.tprintf("%s/tools/maint/main.odin", cur)) {
			return strings.clone(cur, allocator), true
		}
		parent := filepath.dir(cur)
		if parent == cur || len(parent) == 0 { break }
		cur = parent
	}
	return "", false
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" {
		usage()
		os.exit(len(args) == 0 ? 2 : 0)
	}
	root, ok := find_repo_root(context.temp_allocator)
	if !ok {
		fmt.eprintln("maint: could not locate chiib repository root")
		os.exit(1)
	}
	_ = os.change_directory(root)

	code := 0
	switch args[0] {
	case "check":
		code = cmd_check(root, args[1:])
	case "install-tools":
		code = cmd_install_tools(root, args[1:])
	case "release":
		code = cmd_release(root, args[1:])
	case "sync-luau-defs":
		code = cmd_sync_luau_defs(root, args[1:])
	case "sync-bindings":
		code = cmd_sync_bindings(root, args[1:])
	case "build-shims":
		code = cmd_build_shims(root, args[1:])
	case:
		fmt.eprintf("maint: unknown command '%s'\n", args[0])
		usage()
		code = 2
	}
	os.exit(code)
}

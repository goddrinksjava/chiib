package dev

import "core:fmt"
import "core:os"
import "core:strings"

// Editor_Kind selects which editor `open_in_editor` targets.
Editor_Kind :: enum {
	Auto,
	VSCode,
	Zed,
}

// build_editor_command constructs the argv to open `file` at `line` in the
// user's editor (`$CHIIB_EDITOR`, VS Code `code --goto`, Zed `zed file:line`,
// or `$EDITOR`). Pure helper testable without launching an editor.
build_editor_command :: proc(
	file: string,
	line: int = 1,
	kind: Editor_Kind = .Auto,
	allocator := context.allocator,
) -> (argv: [dynamic]string, ok: bool) {
	if len(file) == 0 { return nil, false }
	ln := max(line, 1)
	loc := fmt.tprintf("%s:%d", file, ln)
	out := make([dynamic]string, 0, 4, allocator)

	// 1. Explicit CHIIB_EDITOR override (supports "code", "zed", or full binary path).
	if kind == .Auto {
		if ed, has := os.lookup_env("CHIIB_EDITOR", context.temp_allocator); has && len(ed) > 0 {
			if strings.contains(ed, "code") {
				append(&out, strings.clone(ed, allocator), strings.clone("--goto", allocator), strings.clone(loc, allocator))
				return out, true
			}
			append(&out, strings.clone(ed, allocator), strings.clone(loc, allocator))
			return out, true
		}
	}

	// 2. VS Code.
	if kind == .VSCode || kind == .Auto {
		if bin, found := find_tool_binary("code", context.temp_allocator); found {
			append(&out, strings.clone(bin, allocator), strings.clone("--goto", allocator), strings.clone(loc, allocator))
			return out, true
		}
		if kind == .VSCode {
			delete(out)
			return nil, false
		}
	}

	// 3. Zed.
	if kind == .Zed || kind == .Auto {
		if bin, found := find_tool_binary("zed", context.temp_allocator); found {
			append(&out, strings.clone(bin, allocator), strings.clone(loc, allocator))
			return out, true
		}
		if kind == .Zed {
			delete(out)
			return nil, false
		}
	}

	// 4. Fallback to $EDITOR.
	if ed, has := os.lookup_env("EDITOR", context.temp_allocator); has && len(ed) > 0 {
		append(&out, strings.clone(ed, allocator), strings.clone(file, allocator))
		return out, true
	}

	delete(out)
	return nil, false
}

// open_in_editor launches the user's editor at `file:line` (non-blocking).
open_in_editor :: proc(file: string, line: int = 1, kind: Editor_Kind = .Auto) -> bool {
	argv, ok := build_editor_command(file, line, kind, context.temp_allocator)
	if !ok || len(argv) == 0 { return false }
	_, err := os.process_start(os.Process_Desc{command = argv[:]})
	return err == nil
}

package dev

import "core:fmt"
import "core:os"
import "core:strings"

// Doctor_Status classifies one toolchain/environment health check.
Doctor_Status :: enum {
	Ok,
	Warn,
	Missing,
}

// Doctor_Check reports the status of one tool, SDK, or compiled archive.
Doctor_Check :: struct {
	name:   string        `json:"name"`,
	status: Doctor_Status `json:"status"`,
	detail: string        `json:"detail"`,
	hint:   string        `json:"hint,omitempty"`,
}

// doctor_destroy frees all strings in `checks` and deletes the dynamic array.
doctor_destroy :: proc(checks: ^[dynamic]Doctor_Check, allocator := context.allocator) {
	if checks == nil { return }
	for &c in checks {
		delete(c.name, allocator)
		delete(c.detail, allocator)
		delete(c.hint, allocator)
	}
	delete(checks^)
	checks^ = nil
}

@(private = "file")
check_bin :: proc(
	out: ^[dynamic]Doctor_Check,
	name: string,
	required: bool,
	hint: string,
	al := context.allocator,
) {
	if p, ok := find_tool_binary(name, al); ok {
		append(out, Doctor_Check{
			name   = strings.clone(name, al),
			status = .Ok,
			detail = p,
		})
	} else {
		append(out, Doctor_Check{
			name   = strings.clone(name, al),
			status = required ? .Missing : .Warn,
			detail = strings.clone("not found", al),
			hint   = strings.clone(hint, al),
		})
	}
}

@(private = "file")
check_env_dir :: proc(
	out: ^[dynamic]Doctor_Check,
	env_name: string,
	hint: string,
	al := context.allocator,
) {
	if v, ok := os.lookup_env(env_name, al); ok && len(v) > 0 && os.exists(v) {
		append(out, Doctor_Check{
			name   = strings.clone(env_name, al),
			status = .Ok,
			detail = v,
		})
	} else {
		if ok { delete(v, al) }
		append(out, Doctor_Check{
			name   = strings.clone(env_name, al),
			status = .Warn,
			detail = strings.clone("not set or missing", al),
			hint   = strings.clone(hint, al),
		})
	}
}

// run_doctor inspects the local developer environment for Odin, chiib tools,
// Luau shims, Android SDK/NDK, and IDE language servers (`ols`, `luau-lsp`).
run_doctor :: proc(allocator := context.allocator) -> [dynamic]Doctor_Check {
	out := make([dynamic]Doctor_Check, 0, 12, allocator)
	check_bin(&out, "odin", true, "Install Odin compiler and add to PATH", allocator)
	check_bin(&out, "chiib-hot", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-ctl", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-inspect", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "adb", false, "Install Android platform-tools for device/emulator deployment", allocator)
	check_env_dir(&out, "ODIN_ANDROID_NDK", "Set ODIN_ANDROID_NDK to Android NDK r30+ for APK builds", allocator)
	check_env_dir(&out, "ANDROID_SDK_ROOT", "Set ANDROID_SDK_ROOT (or ANDROID_HOME) for APK builds", allocator)
	check_bin(&out, "ols", false, "Install Odin Language Server (ols) for VS Code / Zed", allocator)
	check_bin(&out, "luau-lsp", false, "Install luau-lsp for --!strict Luau completion against luau/chiib.d.luau", allocator)

	if root, ok := find_chiib_root("", context.temp_allocator); ok {
		luau_lib := fmt.tprintf("%s/luau/shim/lib/linux_amd64/libchiib_luau.a", root)
		if os.exists(luau_lib) {
			append(&out, Doctor_Check{
				name   = strings.clone("libchiib_luau.a", allocator),
				status = .Ok,
				detail = strings.clone(luau_lib, allocator),
			})
		} else {
			append(&out, Doctor_Check{
				name   = strings.clone("libchiib_luau.a", allocator),
				status = .Warn,
				detail = strings.clone("not built", allocator),
				hint   = strings.clone("Run: sh scripts/build-luau-shim.sh", allocator),
			})
		}
	}
	return out
}

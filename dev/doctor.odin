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

// run_doctor inspects the local developer environment for Odin, chiib tools,
// Luau shims, Android SDK/NDK, and IDE language servers (`ols`, `luau-lsp`).
run_doctor :: proc(allocator := context.allocator) -> [dynamic]Doctor_Check {
	out := make([dynamic]Doctor_Check, 0, 12, allocator)
	check_bin(&out, "odin", true, "Install Odin compiler and add to PATH", allocator)
	check_bin(&out, "chiib", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-rpc", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-dap", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-hot", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "chiib-inspect", false, "Run: sh scripts/install-tools.sh", allocator)
	check_bin(&out, "adb", false, "Install Android platform-tools (Android Studio SDK Manager)", allocator)
	if sdk, ok := find_android_sdk(allocator); ok {
		append(&out, Doctor_Check{name = strings.clone("Android SDK", allocator), status = .Ok, detail = sdk})
	} else {
		append(&out, Doctor_Check{
			name   = strings.clone("Android SDK", allocator),
			status = .Warn,
			detail = strings.clone("not found", allocator),
			hint   = strings.clone("Install Android SDK via Android Studio (~/Android/Sdk) or set ANDROID_HOME", allocator),
		})
	}
	if ndk, ok := find_android_ndk(allocator); ok {
		append(&out, Doctor_Check{name = strings.clone("Android NDK", allocator), status = .Ok, detail = ndk})
	} else {
		append(&out, Doctor_Check{
			name   = strings.clone("Android NDK", allocator),
			status = .Warn,
			detail = strings.clone("not found", allocator),
			hint   = strings.clone("Install NDK (Side by side) in Android Studio SDK Manager", allocator),
		})
	}
	if jdk, ok := find_java_home(allocator); ok {
		append(&out, Doctor_Check{name = strings.clone("Java JDK (javac)", allocator), status = .Ok, detail = jdk})
	} else {
		append(&out, Doctor_Check{
			name   = strings.clone("Java JDK (javac)", allocator),
			status = .Warn,
			detail = strings.clone("not found", allocator),
			hint   = strings.clone("Install JDK 17/21 or set JAVA_HOME / chiib config --java-home <path>", allocator),
		})
	}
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

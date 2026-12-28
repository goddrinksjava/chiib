package dev

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// User_Config holds machine-local developer overrides stored at
// `$XDG_CONFIG_HOME/chiib/config.json` (or `~/.config/chiib/config.json`).
// Machine-specific paths live here rather than in `chiib.json`, which is
// committed to version control.
User_Config :: struct {
	android_sdk: string `json:"android_sdk,omitempty"`,
	android_ndk: string `json:"android_ndk,omitempty"`,
	java_home:   string `json:"java_home,omitempty"`,
}

// user_config_destroy frees all owned strings in `cfg`.
user_config_destroy :: proc(cfg: ^User_Config, allocator := context.allocator) {
	if cfg == nil { return }
	delete(cfg.android_sdk, allocator)
	delete(cfg.android_ndk, allocator)
	delete(cfg.java_home, allocator)
	cfg^ = {}
}

// user_config_path returns the path to the machine-local chiib config file.
user_config_path :: proc(allocator := context.allocator) -> (string, bool) {
	if xdg, ok := os.lookup_env("XDG_CONFIG_HOME", context.temp_allocator); ok && len(xdg) > 0 {
		return fmt.aprintf("%s/chiib/config.json", xdg, allocator = allocator), true
	}
	if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		return fmt.aprintf("%s/.config/chiib/config.json", home, allocator = allocator), true
	}
	return "", false
}

// load_user_config_from reads a `User_Config` JSON file from `path`.
// Returns an empty config when the file does not exist or cannot be parsed.
load_user_config_from :: proc(path: string, allocator := context.allocator) -> User_Config {
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil { return {} }
	raw: User_Config
	if uerr := json.unmarshal(data, &raw, allocator = context.temp_allocator); uerr != nil {
		return {}
	}
	return User_Config{
		android_sdk = strings.clone(strings.trim_space(raw.android_sdk), allocator),
		android_ndk = strings.clone(strings.trim_space(raw.android_ndk), allocator),
		java_home   = strings.clone(strings.trim_space(raw.java_home), allocator),
	}
}

// load_user_config reads the machine-local `User_Config` from the default path.
load_user_config :: proc(allocator := context.allocator) -> User_Config {
	p, ok := user_config_path(context.temp_allocator)
	if !ok { return {} }
	return load_user_config_from(p, allocator)
}

// save_user_config_to writes `cfg` as pretty JSON to `path`, creating parent
// directories as needed.
save_user_config_to :: proc(path: string, cfg: User_Config) -> bool {
	dir := filepath.dir(path)
	if len(dir) > 0 {
		_ = os.make_directory_all(dir)
	}
	b, merr := json.marshal(cfg, {pretty = true}, context.temp_allocator)
	if merr != nil { return false }
	out := fmt.tprintf("%s\n", string(b))
	return os.write_entire_file(path, transmute([]u8)out) == nil
}

// save_user_config writes `cfg` to the default machine-local config path.
save_user_config :: proc(cfg: User_Config) -> bool {
	p, ok := user_config_path(context.temp_allocator)
	if !ok { return false }
	return save_user_config_to(p, cfg)
}

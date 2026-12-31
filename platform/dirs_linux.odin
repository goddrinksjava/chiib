#+build linux:default
package platform

import "core:os"
import "core:path/filepath"

@(private = "file")
xdg_dir :: proc(env_key, home, fallback_rel, app_id: string, allocator := context.allocator) -> (string, bool) {
	if v, ok := os.lookup_env(env_key, context.temp_allocator); ok && len(v) > 0 && v[0] == '/' {
		p, err := filepath.join({v, app_id}, allocator)
		return p, err == nil
	}
	if len(home) == 0 { return "", false }
	p, err := filepath.join({home, fallback_rel, app_id}, allocator)
	return p, err == nil
}

// app_dirs resolves per-application data, cache, and config directories for
// `app_id` following XDG Base Directory conventions on Linux (or the active
// override from `set_app_dirs_override`). Directories are not created on disk.
app_dirs :: proc(app_id: string, allocator := context.allocator) -> (App_Dirs, bool) {
	if ov, ok := app_dirs_from_override(allocator); ok {
		return ov, true
	}
	if !validate_app_id(app_id) { return {}, false }
	home, _ := os.lookup_env("HOME", context.temp_allocator)
	data_dir, ok_data := xdg_dir("XDG_DATA_HOME", home, ".local/share", app_id, allocator)
	if !ok_data { return {}, false }
	cache_dir, ok_cache := xdg_dir("XDG_CACHE_HOME", home, ".cache", app_id, allocator)
	if !ok_cache {
		delete(data_dir, allocator)
		return {}, false
	}
	config_dir, ok_cfg := xdg_dir("XDG_CONFIG_HOME", home, ".config", app_id, allocator)
	if !ok_cfg {
		delete(data_dir, allocator)
		delete(cache_dir, allocator)
		return {}, false
	}
	return App_Dirs{
		data_dir   = data_dir,
		cache_dir  = cache_dir,
		config_dir = config_dir,
	}, true
}

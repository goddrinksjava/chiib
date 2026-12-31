#+build !linux
package platform

import "core:os"
import "core:path/filepath"

// app_dirs resolves per-application data, cache, and config directories for
// `app_id` (or the active override from `set_app_dirs_override`).
app_dirs :: proc(app_id: string, allocator := context.allocator) -> (App_Dirs, bool) {
	if ov, ok := app_dirs_from_override(allocator); ok {
		return ov, true
	}
	if !validate_app_id(app_id) { return {}, false }
	home, ok := os.lookup_env("HOME", context.temp_allocator)
	if !ok || len(home) == 0 { return {}, false }
	data_dir, e1 := filepath.join({home, ".local", "share", app_id}, allocator)
	cache_dir, e2 := filepath.join({home, ".cache", app_id}, allocator)
	config_dir, e3 := filepath.join({home, ".config", app_id}, allocator)
	if e1 != nil || e2 != nil || e3 != nil {
		delete(data_dir, allocator)
		delete(cache_dir, allocator)
		delete(config_dir, allocator)
		return {}, false
	}
	return App_Dirs{
		data_dir   = data_dir,
		cache_dir  = cache_dir,
		config_dir = config_dir,
	}, true
}

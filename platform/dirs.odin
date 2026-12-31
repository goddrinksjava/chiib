package platform

import "core:mem"
import "core:strings"
import "core:sync"

// App_Dirs holds OS-resolved per-application directory paths.
// All strings are owned by the allocator passed to `app_dirs` and freed by
// `app_dirs_destroy`.
App_Dirs :: struct {
	data_dir:   string, // persistent app-private data (databases, user files)
	cache_dir:  string, // evictable caches (decoded images, temp downloads)
	config_dir: string, // app configuration
}

@(private = "file")
g_dirs_mu: sync.Mutex

@(private = "file")
g_dirs_override: App_Dirs

@(private = "file")
g_dirs_has_override: bool

// validate_app_id reports whether `app_id` is a safe single path component
// (alphanumeric, '.', '_', '-', not "." or "..").
validate_app_id :: proc(app_id: string) -> bool {
	if len(app_id) == 0 || len(app_id) > 128 { return false }
	if app_id == "." || app_id == ".." { return false }
	for i in 0 ..< len(app_id) {
		c := app_id[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		      (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.'
		if !ok { return false }
	}
	return true
}

// set_app_dirs_override installs explicit app directories returned by
// `app_dirs`. Used by `platform/android` during activity startup (populated
// from `getFilesDir` / `getCacheDir` / `getNoBackupFilesDir`) and by tests.
// Pass empty strings to clear the override.
set_app_dirs_override :: proc(data_dir, cache_dir, config_dir: string) {
	sync.mutex_lock(&g_dirs_mu)
	defer sync.mutex_unlock(&g_dirs_mu)
	delete(g_dirs_override.data_dir)
	delete(g_dirs_override.cache_dir)
	delete(g_dirs_override.config_dir)
	g_dirs_override = {}
	if len(data_dir) == 0 && len(cache_dir) == 0 && len(config_dir) == 0 {
		g_dirs_has_override = false
		return
	}
	g_dirs_override.data_dir = strings.clone(data_dir)
	g_dirs_override.cache_dir = strings.clone(cache_dir)
	g_dirs_override.config_dir = strings.clone(config_dir)
	g_dirs_has_override = true
}

@(private = "package")
app_dirs_from_override :: proc(allocator: mem.Allocator) -> (App_Dirs, bool) {
	sync.mutex_lock(&g_dirs_mu)
	defer sync.mutex_unlock(&g_dirs_mu)
	if !g_dirs_has_override { return {}, false }
	return App_Dirs{
		data_dir   = strings.clone(g_dirs_override.data_dir, allocator),
		cache_dir  = strings.clone(g_dirs_override.cache_dir, allocator),
		config_dir = strings.clone(g_dirs_override.config_dir, allocator),
	}, true
}

// app_dirs_destroy frees all strings in `d` using `allocator` and zeroes `d`.
app_dirs_destroy :: proc(d: ^App_Dirs, allocator := context.allocator) {
	if d == nil { return }
	delete(d.data_dir, allocator)
	delete(d.cache_dir, allocator)
	delete(d.config_dir, allocator)
	d^ = {}
}

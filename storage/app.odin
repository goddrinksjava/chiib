package storage

// App-level sandboxed storage installer; registers a Store service and binds
// the "storage" plugin channel when a plugin.Registry service is installed.

import app "chiib:app"
import plug "chiib:plugin"

@(private = "file")
destroy_store :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	store := app.service_get(a, Store)
	if store == nil { return }
	al := a.allocator
	store_close(store)
	free(store, al)
}

// install opens a Store with `cfg` in the app allocator, registers it as the
// Store service, binds the "storage" plugin channel when plugin.install ran
// first, and schedules teardown on app shutdown. On open failure returns
// (nil, err) without disturbing an existing Store service.
install :: proc(a: ^app.Context, cfg: Config) -> (store: ^Store, err: Error) {
	if a == nil { return nil, .Invalid_Namespace }
	if existing := app.service_get(a, Store); existing != nil { return existing, .None }
	s := new(Store, a.allocator)
	if oerr := store_open(s, cfg, a.allocator); oerr != .None {
		free(s, a.allocator)
		return nil, oerr
	}
	app.service_set(a, s)
	if reg := plug.registry(a); reg != nil {
		register_plugin_methods(reg, s)
	}
	app.on_deinit(a, destroy_store)
	return s, .None
}

// store returns the installed Store service (nil when storage.install was not
// called).
store :: proc(a: ^app.Context) -> ^Store {
	return app.service_get(a, Store)
}

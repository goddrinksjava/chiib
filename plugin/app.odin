package plugin

// App-level plugin registry installer.

import app "chiib:app"

@(private = "file")
destroy_registry :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	reg := app.service_get(a, Registry)
	if reg == nil { return }
	al := a.allocator
	registry_destroy(reg)
	free(reg, al)
}

// install allocates and registers a Registry service on `a`, destroyed on app
// shutdown. Returns the existing service when already installed.
install :: proc(a: ^app.Context) -> ^Registry {
	if a == nil { return nil }
	if existing := app.service_get(a, Registry); existing != nil { return existing }
	reg := new(Registry, a.allocator)
	registry_init(reg, a.allocator)
	app.service_set(a, reg)
	app.on_deinit(a, destroy_registry)
	return reg
}

// registry returns the installed Registry service (nil when plugin.install was
// not called).
registry :: proc(a: ^app.Context) -> ^Registry {
	return app.service_get(a, Registry)
}

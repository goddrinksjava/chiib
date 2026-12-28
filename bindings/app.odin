package bindings

// App-context integration for the VM-agnostic binding registry. Third-party
// packages register their modules on this shared registry once; every
// installed VM runtime (chiib:luau today, future JS/TS runtimes) exposes those
// modules automatically.

import "core:mem"
import app "chiib:app"

@(private = "file")
destroy_service :: proc(a: ^app.Context, user: rawptr) {
	_ = a
	reg := cast(^Registry)user
	if reg == nil { return }
	alloc := reg.allocator
	registry_destroy(reg)
	free(reg, alloc)
}

// install creates and registers the app-wide binding Registry service (or
// returns the existing one). Call before installing a VM runtime; release
// teardown destroys every registered module.
install :: proc(a: ^app.Context) -> ^Registry {
	if a == nil { return nil }
	if existing := app.service_get(a, Registry); existing != nil { return existing }
	reg := new(Registry, a.allocator)
	registry_init(reg, a.allocator)
	app.service_set(a, reg)
	app.on_deinit(a, destroy_service, reg)
	return reg
}

// registry returns the app-wide binding Registry service, or nil when
// bindings.install has not run.
registry :: proc(a: ^app.Context) -> ^Registry {
	return app.service_get(a, Registry)
}

package capabilities

// App-level capability host installer; registers every standard capability
// channel on the app's plugin.Registry service when present.

import app "chiib:app"
import plug "chiib:plugin"

@(private = "file")
destroy_host :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	h := app.service_get(a, Host)
	if h == nil { return }
	al := a.allocator
	host_destroy(h)
	free(h, al)
}

// install allocates and registers a Host service on `a`, registers all
// standard capability channels on the plugin.Registry service (install
// plugin.install first), and schedules teardown on app shutdown.
install :: proc(a: ^app.Context, cfg: Host_Config = {}) -> ^Host {
	if a == nil { return nil }
	if existing := app.service_get(a, Host); existing != nil { return existing }
	h := new(Host, a.allocator)
	host_init(h, cfg, a.allocator)
	app.service_set(a, h)
	if reg := plug.registry(a); reg != nil {
		register_all(reg, h)
	}
	app.on_deinit(a, destroy_host)
	return h
}

// host returns the installed Host service (nil when capabilities.install was
// not called).
host :: proc(a: ^app.Context) -> ^Host {
	return app.service_get(a, Host)
}

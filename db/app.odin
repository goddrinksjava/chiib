package db

// App-level database worker installer; registers a `Worker` service wired to
// `app.wake` and schedules clean teardown on app shutdown.

import app "chiib:app"

@(private = "file")
wake_app :: proc(user: rawptr) {
	a := cast(^app.Context)user
	if a != nil {
		app.wake(a)
	}
}

@(private = "file")
destroy_worker :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	w := app.service_get(a, Worker)
	if w == nil { return }
	al := a.allocator
	worker_close(w)
	free(w, al)
}

// install opens a background `Worker` with `cfg` in the app allocator, defaults
// `cfg.on_wake` to `app.wake(a)`, registers it as the `Worker` service, and
// schedules teardown on app shutdown. On open failure returns `(nil, err)`
// without disturbing an existing `Worker` service.
install :: proc(a: ^app.Context, cfg: Worker_Config) -> (^Worker, Error) {
	if a == nil { return nil, .Misuse }
	if existing := app.service_get(a, Worker); existing != nil { return existing, .None }
	w := new(Worker, a.allocator)
	c := cfg
	if c.on_wake == nil {
		c.on_wake = wake_app
		c.wake_user = a
	}
	if err := worker_open(w, c, a.allocator); err != .None {
		free(w, a.allocator)
		return nil, err
	}
	app.service_set(a, w)
	app.on_deinit(a, destroy_worker)
	return w, .None
}

// worker returns the installed `Worker` service (nil when `db.install` was not
// called).
worker :: proc(a: ^app.Context) -> ^Worker {
	return app.service_get(a, Worker)
}

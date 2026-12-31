package i18n

// App-level i18n service installer; registers a `Bundle` service on
// `app.Context` with clean teardown on app shutdown.

import app "chiib:app"

// Catalog_Source pairs a BCP-47 locale tag with its Fluent (`.ftl`) source.
Catalog_Source :: struct {
	locale: string,
	ftl:    string,
}

// Config configures `i18n.install`.
Config :: struct {
	default_locale: string,          // empty -> "en"
	initial_locale: string,          // empty -> platform.system_locale()
	catalogs:       []Catalog_Source,
}

@(private = "file")
destroy_bundle :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	b := app.service_get(a, Bundle)
	if b == nil { return }
	al := a.allocator
	bundle_destroy(b)
	free(b, al)
}

// install initializes a `Bundle` in `a.allocator`, loads `cfg.catalogs`,
// registers it as the `Bundle` service, and schedules teardown on app shutdown.
install :: proc(a: ^app.Context, cfg: Config = {}) -> ^Bundle {
	if a == nil { return nil }
	if existing := app.service_get(a, Bundle); existing != nil { return existing }
	b := new(Bundle, a.allocator)
	def := len(cfg.default_locale) > 0 ? cfg.default_locale : "en"
	bundle_init(b, def, a.allocator)
	if len(cfg.initial_locale) > 0 {
		bundle_set_locale(b, cfg.initial_locale)
	}
	for c in cfg.catalogs {
		_ = bundle_add_ftl(b, c.locale, c.ftl)
	}
	app.service_set(a, b)
	app.on_deinit(a, destroy_bundle)
	return b
}

// bundle returns the installed `Bundle` service (nil when `i18n.install` was
// not called).
bundle :: proc(a: ^app.Context) -> ^Bundle {
	return app.service_get(a, Bundle)
}

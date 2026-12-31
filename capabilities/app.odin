package capabilities

// App-level capability host installer; registers every standard capability
// channel on the app's plugin.Registry service when present.

import app "chiib:app"
import plug "chiib:plugin"
import sh "chiib:shell"
import ui "chiib:ui"

@(private = "file")
wake_app :: proc(user: rawptr) {
	if a := cast(^app.Context)user; a != nil {
		app.wake(a)
	}
}

@(private = "file")
tick_host :: proc(a: ^app.Context, s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, now_ms: i64, user: rawptr) {
	_, _, _, _, _ = a, s, key, ctx, now_ms
	if h := cast(^Host)user; h != nil {
		connectivity_poll(h)
	}
}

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
	c := cfg
	def := default_hooks()
	if c.hooks.clipboard_get == nil { c.hooks.clipboard_get = def.clipboard_get }
	if c.hooks.clipboard_set == nil { c.hooks.clipboard_set = def.clipboard_set }
	if c.hooks.open_url == nil { c.hooks.open_url = def.open_url }
	if c.hooks.open_app_settings == nil { c.hooks.open_app_settings = def.open_app_settings }
	if c.hooks.share_text == nil { c.hooks.share_text = def.share_text }
	if c.hooks.start_activity == nil { c.hooks.start_activity = def.start_activity }
	if c.hooks.permission_check == nil { c.hooks.permission_check = def.permission_check }
	if c.hooks.permission_request == nil { c.hooks.permission_request = def.permission_request }
	if c.hooks.haptics_impact == nil { c.hooks.haptics_impact = def.haptics_impact }
	if c.hooks.haptics_vibrate == nil { c.hooks.haptics_vibrate = def.haptics_vibrate }
	if c.hooks.notification_show == nil { c.hooks.notification_show = def.notification_show }
	if c.hooks.notification_cancel == nil { c.hooks.notification_cancel = def.notification_cancel }
	if c.hooks.secure_get == nil { c.hooks.secure_get = def.secure_get }
	if c.hooks.secure_set == nil { c.hooks.secure_set = def.secure_set }
	if c.hooks.secure_delete == nil { c.hooks.secure_delete = def.secure_delete }
	if c.hooks.device_info == nil { c.hooks.device_info = def.device_info }
	if c.hooks.connectivity_query == nil { c.hooks.connectivity_query = def.connectivity_query }
	if c.hooks.connectivity_watch_start == nil { c.hooks.connectivity_watch_start = def.connectivity_watch_start }
	if c.hooks.connectivity_watch_stop == nil { c.hooks.connectivity_watch_stop = def.connectivity_watch_stop }
	if c.hooks.job_schedule == nil { c.hooks.job_schedule = def.job_schedule }
	if c.hooks.job_cancel == nil { c.hooks.job_cancel = def.job_cancel }
	if c.hooks.job_cancel_all == nil { c.hooks.job_cancel_all = def.job_cancel_all }
	if c.hooks.job_is_scheduled == nil { c.hooks.job_is_scheduled = def.job_is_scheduled }
	if c.hooks.pick_launch == nil { c.hooks.pick_launch = def.pick_launch }
	if c.hooks.uri_open_fd == nil { c.hooks.uri_open_fd = def.uri_open_fd }
	if c.hooks.uri_stat == nil { c.hooks.uri_stat = def.uri_stat }
	if c.hooks.uri_list_dir == nil { c.hooks.uri_list_dir = def.uri_list_dir }
	if c.hooks.uri_create_file == nil { c.hooks.uri_create_file = def.uri_create_file }
	if c.hooks.uri_create_dir == nil { c.hooks.uri_create_dir = def.uri_create_dir }
	if c.hooks.uri_delete == nil { c.hooks.uri_delete = def.uri_delete }
	if c.hooks.uri_persist_permission == nil { c.hooks.uri_persist_permission = def.uri_persist_permission }
	if c.on_wake == nil {
		c.on_wake = wake_app
		c.wake_user = a
	}
	host_init(h, c, a.allocator)
	app.service_set(a, h)
	if reg := plug.registry(a); reg != nil {
		register_all(reg, h)
	}
	app.on_tick(a, tick_host, h)
	app.on_deinit(a, destroy_host)
	return h
}

// host returns the installed Host service (nil when capabilities.install was
// not called).
host :: proc(a: ^app.Context) -> ^Host {
	return app.service_get(a, Host)
}

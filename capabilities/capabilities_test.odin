package capabilities

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

@(test)
test_clipboard_device_secure_storage_and_intents :: proc(t: ^testing.T) {
	Mock :: struct {
		clip:        string,
		last_intent: string,
	}
	mock: Mock
	defer delete(mock.clip)
	defer delete(mock.last_intent)

	sec_dir := fmt.tprintf("/tmp/chiib-capabilities-sec-%d", os.get_pid())
	defer _ = os.remove_all(sec_dir)

	h: Host
	host_init(&h, {
		app_version = "1.2.3",
		secure_dir  = sec_dir,
		hooks = {
			user = &mock,
			clipboard_get = proc(u: rawptr, al: mem.Allocator) -> (string, plug.Error) {
				m := cast(^Mock)u
				return strings.clone(m.clip, al), {}
			},
			clipboard_set = proc(u: rawptr, txt: string) -> plug.Error {
				m := cast(^Mock)u
				delete(m.clip)
				m.clip = strings.clone(txt)
				return {}
			},
		},
	})
	defer host_destroy(&h)

	reg: plug.Registry
	plug.registry_init(&reg)
	defer plug.registry_destroy(&reg)
	register_all(&reg, &h)

	// Clipboard through the Odin API and plugin.Registry.
	testing.expect_value(t, clipboard_set(&h, "hello chiib").kind, plug.Error_Kind.None)
	got_clip, cerr := clipboard_get(&h)
	defer delete(got_clip)
	testing.expect_value(t, cerr.kind, plug.Error_Kind.None)
	testing.expect_value(t, got_clip, "hello chiib")

	v_clip, perr := plug.call(&reg, nil, "clipboard", "get_text")
	defer plug.value_destroy(v_clip)
	testing.expect_value(t, perr.kind, plug.Error_Kind.None)
	if s, ok := plug.value_as_string(v_clip); ok {
		testing.expect_value(t, s, "hello chiib")
	} else {
		testing.fail(t)
	}

	// Device info.
	di := device_info(&h)
	defer device_info_destroy(&di)
	testing.expect_value(t, di.platform, plug.platform_name())
	testing.expect_value(t, di.app_version, "1.2.3")

	// Secure storage set / get / delete.
	testing.expect_value(t, secure_set(&h, "auth", "token", "secret-42").kind, plug.Error_Kind.None)
	sv, found, serr := secure_get(&h, "auth", "token")
	defer delete(sv)
	testing.expect(t, serr.kind == .None && found && sv == "secret-42")
	testing.expect_value(t, secure_delete(&h, "auth", "token").kind, plug.Error_Kind.None)
	sv2, found2, _ := secure_get(&h, "auth", "token")
	defer delete(sv2)
	testing.expect(t, !found2)

	// Android intent returns Unsupported_Platform when no Android bridge is wired.
	ierr := android_start_activity(&h, {action = "android.intent.action.VIEW", uri = "https://netflix.com/watch/123"})
	testing.expect_value(t, ierr.kind, plug.Error_Kind.Unsupported_Platform)
}

@(test)
test_permissions_and_gating :: proc(t: ^testing.T) {
	// Permission parsing & Android constant mapping.
	p1, ok1 := parse_permission("camera")
	testing.expect(t, ok1 && p1 == .Camera)
	testing.expect_value(t, android_permission_string(p1), "android.permission.CAMERA")

	p2, ok2 := parse_permission("android.permission.POST_NOTIFICATIONS")
	testing.expect(t, ok2 && p2 == .Notifications)
	testing.expect_value(t, android_permission_string(p2), "android.permission.POST_NOTIFICATIONS")

	// Denied permissions block camera capture, notifications, and location.
	Perm_Mock :: struct {
		allow: bool,
	}
	pm := Perm_Mock{allow = false}
	h: Host
	host_init(&h, {
		hooks = {
			user = &pm,
			permission_check = proc(u: rawptr, p: Permission) -> Permission_Status {
				return (cast(^Perm_Mock)u).allow ? .Granted : .Denied
			},
			notification_show = proc(u: rawptr, spec: Notification_Spec) -> plug.Error { return {} },
			camera_pick = proc(u: rawptr, capture: bool, al: mem.Allocator) -> (string, plug.Error) {
				return strings.clone("/tmp/photo.jpg", al), {}
			},
			location_get = proc(u: rawptr) -> (Location_Fix, plug.Error) {
				return Location_Fix{latitude = 37.77, longitude = -122.41, accuracy_m = 5}, {}
			},
		},
	})
	defer host_destroy(&h)

	testing.expect_value(t, notification_show(&h, {title = "Hi"}).kind, plug.Error_Kind.Permission_Denied)
	_, cerr := camera_pick_photo(&h, true)
	testing.expect_value(t, cerr.kind, plug.Error_Kind.Permission_Denied)
	_, lerr := location_get_current(&h)
	testing.expect_value(t, lerr.kind, plug.Error_Kind.Permission_Denied)

	// Once granted, all three succeed.
	pm.allow = true
	testing.expect_value(t, notification_show(&h, {title = "Hi"}).kind, plug.Error_Kind.None)
	photo, cerr2 := camera_pick_photo(&h, true)
	defer delete(photo)
	testing.expect(t, cerr2.kind == .None && photo == "/tmp/photo.jpg")
	fix, lerr2 := location_get_current(&h)
	testing.expect(t, lerr2.kind == .None && fix.latitude > 37.0)

	// Haptics is a safe no-op on desktop; biometrics returns Unsupported_Platform.
	testing.expect_value(t, haptics_impact(&h, .Medium).kind, plug.Error_Kind.None)
	_, berr := biometrics_authenticate(&h, "Unlock")
	testing.expect_value(t, berr.kind, plug.Error_Kind.Unsupported_Platform)
}

@(test)
test_luau_and_policy_integration :: proc(t: ^testing.T) {
	h: Host
	host_init(&h, {app_version = "2.0.0"})
	defer host_destroy(&h)

	reg: plug.Registry
	plug.registry_init(&reg)
	defer plug.registry_destroy(&reg)
	register_all(&reg, &h)

	testing.expect(t, plug.has_method(&reg, "device", "info"))
	testing.expect(t, plug.has_method(&reg, "android.intent", "start_activity"))
	testing.expect(t, plug.has_method(&reg, "ws", "connect"))
	testing.expect(t, plug.has_method(&reg, "lan", "tcp_probe"))

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {plugins = &reg, default_frame_budget_us = 200_000}))
	defer luau.destroy(&rt)

	src := `
local M = {}
function M.frame(state)
	assert(type(chiib.platform) == "string" and #chiib.platform > 0)
	assert(plugin.has("device", "info") == true)
	assert(plugin.has("nonexistent", "x") == false)

	local info, err = plugin.call("device", "info")
	assert(err == nil and info.app_version == "2.0.0")

	local aname, aerr = plugin.call("permissions", "android_name", "camera")
	assert(aerr == nil and aname == "android.permission.CAMERA")

	-- Android intent is allowed by policy here, returns unsupported_platform on desktop.
	local _, _, kind = plugin.call("android.intent", "start_activity", { action = "android.intent.action.VIEW", uri = "https://example.com" })
	assert(kind == "unsupported_platform")

	-- LAN is NOT in allowed_channels, so policy rejects it with policy_denied.
	local _, _, lkind = plugin.call("lan", "tcp_probe", { host = "127.0.0.1", port = 80 })
	assert(lkind == "policy_denied")
end
return M
`
	mod_id, lerr := luau.load_module(&rt, "capabilities_test.luau", src, {
		allowed_channels = {"device", "permissions", "android.intent"},
	})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1.0, 100)
	rerr := luau.render(&rt, &ctx, mod_id, .Return)
	testing.expect_value(t, rerr.kind, luau.Error_Kind.None)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

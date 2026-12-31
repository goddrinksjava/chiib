package storage

import "core:fmt"
import "core:os"
import "core:testing"
import app "chiib:app"
import plug "chiib:plugin"

@(test)
test_app_install_registers_plugin_channel_and_persists :: proc(t: ^testing.T) {
	root := fmt.tprintf("/tmp/chiib-storage-install-%d", os.get_pid())
	defer _ = os.remove_all(root)

	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)
	reg := plug.install(&a)
	s, err := install(&a, {root_dir = root, namespace = "app", quota_bytes = 4096})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, s != nil)
	testing.expect_value(t, store(&a), s)
	testing.expect(t, plug.has_method(reg, "storage", "file_write"))
	testing.expect(t, !plug.has_method(reg, "storage", "kv_set"))
	testing.expect_value(t, file_write(s, "k.txt", transmute([]u8)string("5")), Error.None)
	raw, rerr := file_read(s, "k.txt")
	defer delete(raw)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, string(raw), "5")
}

@(test)
test_policy_storage_namespace_isolation :: proc(t: ^testing.T) {
	root := fmt.tprintf("/tmp/chiib-storage-scope-%d", os.get_pid())
	defer _ = os.remove_all(root)
	base: Store
	testing.expect_value(t, store_open(&base, {root_dir = root, namespace = "app"}, context.allocator), Error.None)
	defer store_close(&base)
	reg: plug.Registry
	plug.registry_init(&reg)
	defer plug.registry_destroy(&reg)
	register_plugin_methods(&reg, &base)

	agent_pol := plug.Policy{allowed_channels = {"storage"}, storage_namespace = "agent", storage_quota_bytes = 4096}
	app_pol := plug.Policy{allowed_channels = {"storage"}, storage_namespace = "app"}

	set_args := make(map[string]plug.Value, 2, context.allocator)
	defer delete(set_args)
	set_args["path"] = "k.txt"
	set_args["data"] = "42"
	res, err := plug.call(&reg, &agent_pol, "storage", "file_write", set_args, context.allocator)
	testing.expect_value(t, err.kind, plug.Error_Kind.None)
	plug.value_destroy(res, context.allocator)

	res, err = plug.call(&reg, &agent_pol, "storage", "file_read", "k.txt", context.allocator)
	testing.expect_value(t, err.kind, plug.Error_Kind.None)
	v, vok := plug.value_as_string(res)
	testing.expect(t, vok)
	testing.expect_value(t, v, "42")
	plug.value_destroy(res, context.allocator)

	res, err = plug.call(&reg, &app_pol, "storage", "file_exists", "k.txt", context.allocator)
	testing.expect_value(t, err.kind, plug.Error_Kind.None)
	ex, _ := plug.value_as_bool(res)
	testing.expect(t, !ex, "app namespace does not see agent namespace file")
	plug.value_destroy(res, context.allocator)

	bad_pol := plug.Policy{allowed_channels = {"storage"}, storage_namespace = "../escape"}
	_, err = plug.call(&reg, &bad_pol, "storage", "file_read", "k.txt", context.allocator)
	testing.expect_value(t, err.kind, plug.Error_Kind.Policy_Denied)
}

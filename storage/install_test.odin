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
	testing.expect(t, plug.has_method(reg, "storage", "kv_set"))
	testing.expect_value(t, kv_set(s, "k", i64(5)), Error.None)
	v, ok := kv_get(s, "k")
	testing.expect(t, ok)
	iv, iok := plug.value_as_i64(v)
	testing.expect(t, iok)
	testing.expect_value(t, iv, i64(5))
	plug.value_destroy(v)
}

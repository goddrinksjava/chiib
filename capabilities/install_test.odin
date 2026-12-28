package capabilities

import "core:testing"
import app "chiib:app"
import plug "chiib:plugin"

@(test)
test_app_install_host_and_registers_channels :: proc(t: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	reg := plug.install(&a)
	h := install(&a, {app_version = "9.9.9"})
	testing.expect(t, h != nil)
	testing.expect_value(t, host(&a), h)
	testing.expect_value(t, h.app_version, "9.9.9")
	testing.expect(t, plug.has_method(reg, "device", "info"))
}

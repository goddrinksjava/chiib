package inspect_remote

import "core:testing"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"

@(test)
test_app_remote_install_starts_and_tears_down :: proc(t: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	State :: struct { count: int }
	st := State{count = 1}
	app.set_state(&a, &st)
	_ = logging.install(&a)
	_ = inspect.install(&a, {})

	srv := install(&a, {app_name = "install-test", port = 0, no_discovery = true})
	testing.expect(t, srv != nil)
	testing.expect_value(t, server(&a), srv)
	testing.expect(t, srv.port > 0)

	app.shutdown(&a)
	testing.expect_value(t, server(&a), nil)
}

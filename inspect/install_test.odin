package inspect

import "core:testing"
import app "chiib:app"
import logging "chiib:logging"
import sh "chiib:shell"

@(test)
test_app_install_mirrors_state_roots_and_tears_down :: proc(tst: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	State :: struct { count: int }
	st := State{count = 4}
	app.set_state(&a, &st)
	ring := logging.install(&a)

	ctrl := install(&a, {})
	testing.expect(tst, ctrl != nil)
	testing.expect_value(tst, controller(&a), ctrl)
	testing.expect_value(tst, ctrl.log_ring_external, ring)
	testing.expect_value(tst, len(ctrl.state_reg.roots), 1)

	extra := 9
	_ = state(&a, "extra", &extra)
	testing.expect_value(tst, len(ctrl.state_reg.roots), 2)

	s: sh.Shell
	app.bind_shell(&a, &s)
	testing.expect_value(tst, s.frame_hook.user, rawptr(&a))
	testing.expect(tst, s.frame_hook.overlay.get_ctx != nil)

	app.shutdown(&a)
	testing.expect_value(tst, controller(&a), nil)
	testing.expect_value(tst, s.frame_hook.user, nil)
}

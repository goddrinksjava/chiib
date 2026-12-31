package platform

import "core:strings"
import "core:testing"

@(test)
test_validate_app_id :: proc(t: ^testing.T) {
	testing.expect(t, validate_app_id("chiib_demo"))
	testing.expect(t, validate_app_id("org.chiib.nia-app"))
	testing.expect(t, !validate_app_id(""))
	testing.expect(t, !validate_app_id("."))
	testing.expect(t, !validate_app_id(".."))
	testing.expect(t, !validate_app_id("../escape"))
	testing.expect(t, !validate_app_id("a/b"))
	testing.expect(t, !validate_app_id("bad id"))
}

@(test)
test_app_dirs_override_and_linux_default :: proc(t: ^testing.T) {
	set_app_dirs_override("/data/app", "/cache/app", "/config/app")
	defer set_app_dirs_override("", "", "")

	d, ok := app_dirs("ignored")
	testing.expect(t, ok)
	defer app_dirs_destroy(&d)
	testing.expect_value(t, d.data_dir, "/data/app")
	testing.expect_value(t, d.cache_dir, "/cache/app")
	testing.expect_value(t, d.config_dir, "/config/app")

	// Clear override and verify real resolution on Linux.
	set_app_dirs_override("", "", "")
	d2, ok2 := app_dirs("chiib.test")
	testing.expect(t, ok2)
	defer app_dirs_destroy(&d2)
	testing.expect(t, strings.has_suffix(d2.data_dir, "/chiib.test"))
	testing.expect(t, strings.has_suffix(d2.cache_dir, "/chiib.test"))
	testing.expect(t, strings.has_suffix(d2.config_dir, "/chiib.test"))

	_, bad_ok := app_dirs("../nope")
	testing.expect(t, !bad_ok)
}

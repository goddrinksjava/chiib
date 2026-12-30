package maint

import "core:testing"

@(test)
test_validate_semver :: proc(t: ^testing.T) {
	v, ok := validate_semver("0.10.0")
	testing.expect(t, ok && v == "0.10.0")

	v2, ok2 := validate_semver("v1.2.3\n")
	testing.expect(t, ok2 && v2 == "1.2.3")

	_, bad1 := validate_semver("0.10")
	testing.expect(t, !bad1)

	_, bad2 := validate_semver("0.x.0")
	testing.expect(t, !bad2)
}

@(test)
test_luau_defs_sync :: proc(t: ^testing.T) {
	ok, msg := verify_luau_defs_sync("luau/chiib.d.luau")
	defer delete(msg)
	testing.expectf(t, ok, "luau/chiib.d.luau out of sync:\n%s", msg)
}

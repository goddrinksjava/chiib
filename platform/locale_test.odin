package platform

import "core:testing"

@(test)
test_locale_normalize_and_override :: proc(t: ^testing.T) {
	n1 := normalize_locale("en_US.UTF-8")
	defer delete(n1)
	testing.expect_value(t, n1, "en-US")

	n2 := normalize_locale("es_MX@euro")
	defer delete(n2)
	testing.expect_value(t, n2, "es-MX")

	n3 := normalize_locale("C")
	defer delete(n3)
	testing.expect_value(t, n3, "en")

	set_system_locale_override("ja_JP.UTF-8")
	defer set_system_locale_override("")
	loc := system_locale()
	defer delete(loc)
	testing.expect_value(t, loc, "ja-JP")
}

@(test)
test_local_time_os_resolution :: proc(t: ^testing.T) {
	// 2026-07-15 12:00:00 UTC
	lt, ok := local_time(1784116800)
	testing.expect(t, ok)
	testing.expect_value(t, lt.year, i32(2026))
	testing.expect_value(t, lt.month, u8(7))
	testing.expect(t, lt.day >= 14 && lt.day <= 16)
	testing.expect(t, lt.weekday <= 6)
}

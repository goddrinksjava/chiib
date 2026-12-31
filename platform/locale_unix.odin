#+build linux
package platform

import "core:sys/posix"

// local_time converts UTC Unix seconds `unix_secs` into wall-clock
// `Local_Time` using POSIX `localtime_r` (live `/usr/share/zoneinfo` on Linux
// and APEX `tzdata` on Android).
local_time :: proc(unix_secs: i64) -> (Local_Time, bool) {
	t := posix.time_t(unix_secs)
	tm: posix.tm
	if posix.localtime_r(&t, &tm) == nil {
		return {}, false
	}
	return Local_Time{
		year            = i32(tm.tm_year) + 1900,
		month           = u8(tm.tm_mon) + 1,
		day             = u8(tm.tm_mday),
		hour            = u8(tm.tm_hour),
		minute          = u8(tm.tm_min),
		second          = u8(tm.tm_sec),
		weekday         = u8(tm.tm_wday),
		utc_offset_secs = i32(tm.tm_gmtoff),
		is_dst          = tm.tm_isdst > 0,
	}, true
}

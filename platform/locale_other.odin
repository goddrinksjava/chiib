#+build !linux
package platform

import "core:time"

// local_time converts UTC Unix seconds `unix_secs` into UTC wall-clock
// `Local_Time` fallback on platforms without POSIX `localtime_r` wired yet.
local_time :: proc(unix_secs: i64) -> (Local_Time, bool) {
	t := time.unix(unix_secs, 0)
	y, m, d := time.date(t)
	h, min, sec := time.clock_from_time(t)
	wd := time.weekday(t)
	return Local_Time{
		year            = i32(y),
		month           = u8(m),
		day             = u8(d),
		hour            = u8(h),
		minute          = u8(min),
		second          = u8(sec),
		weekday         = u8(wd),
		utc_offset_secs = 0,
		is_dst          = false,
	}, true
}

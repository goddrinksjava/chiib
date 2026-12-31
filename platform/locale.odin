package platform

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"

// Local_Time holds a calendar wall-clock time resolved against the OS's live
// timezone and DST database (e.g. Linux `/usr/share/zoneinfo`, Android APEX
// `tzdata`, iOS/macOS/Windows OS tzdata).
Local_Time :: struct {
	year:            i32,  // full Gregorian year (e.g. 2026)
	month:           u8,   // 1..12
	day:             u8,   // 1..31
	hour:            u8,   // 0..23
	minute:          u8,   // 0..59
	second:          u8,   // 0..59
	weekday:         u8,   // 0 = Sunday .. 6 = Saturday
	utc_offset_secs: i32,  // local - UTC in seconds (includes live DST)
	is_dst:          bool,
}

@(private = "file")
g_locale_mu: sync.Mutex

@(private = "file")
g_locale_override: string

// set_system_locale_override installs an explicit BCP-47 locale tag returned
// by `system_locale` (used by `platform/android` on startup/config-change and
// by tests). Pass `""` to clear.
set_system_locale_override :: proc(tag: string) {
	sync.mutex_lock(&g_locale_mu)
	defer sync.mutex_unlock(&g_locale_mu)
	delete(g_locale_override)
	g_locale_override = len(tag) > 0 ? normalize_locale(tag) : ""
}

// normalize_locale converts POSIX or BCP-47 locale strings (e.g.
// `"en_US.UTF-8"`, `"es_MX@euro"`, `"C"`, `"POSIX"`) into a canonical BCP-47
// tag (`"en-US"`, `"es-MX"`, `"en"`).
normalize_locale :: proc(raw: string, allocator := context.allocator) -> string {
	s := strings.trim_space(raw)
	if len(s) == 0 { return strings.clone("en", allocator) }
	if dot := strings.index_byte(s, '.'); dot >= 0 { s = s[:dot] }
	if at := strings.index_byte(s, '@'); at >= 0 { s = s[:at] }
	if len(s) == 0 || s == "C" || s == "POSIX" {
		return strings.clone("en", allocator)
	}
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '_' {
			strings.write_byte(&b, '-')
		} else {
			strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}

// system_locale returns the OS's current BCP-47 locale tag (e.g. `"en-US"`),
// respecting any override installed via `set_system_locale_override`.
system_locale :: proc(allocator := context.allocator) -> string {
	sync.mutex_lock(&g_locale_mu)
	if len(g_locale_override) > 0 {
		out := strings.clone(g_locale_override, allocator)
		sync.mutex_unlock(&g_locale_mu)
		return out
	}
	sync.mutex_unlock(&g_locale_mu)

	for key in ([3]string{"LC_ALL", "LC_MESSAGES", "LANG"}) {
		if v, ok := os.lookup_env(key, context.temp_allocator); ok && len(v) > 0 {
			return normalize_locale(v, allocator)
		}
	}
	return strings.clone("en", allocator)
}

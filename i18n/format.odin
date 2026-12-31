package i18n

import "core:c"
import "core:fmt"
import "core:strings"
import plat "chiib:platform"

// Plural_Category is the CLDR cardinal plural category for a number in a locale.
Plural_Category :: enum u8 {
	Zero  = 0,
	One   = 1,
	Two   = 2,
	Few   = 3,
	Many  = 4,
	Other = 5,
}

// Date_Style selects the Gregorian date/time formatting style.
Date_Style :: enum u8 {
	Date_Short      = 0, // e.g. 12/31/26
	Date_Medium     = 1, // e.g. Dec 31, 2026
	Date_Long       = 2, // e.g. December 31, 2026
	Time_Short      = 3, // e.g. 11:45 AM
	DateTime_Medium = 4, // e.g. Dec 31, 2026, 11:45 AM
}

// plural_category_name returns the canonical CLDR/Fluent keyword for `cat`.
plural_category_name :: proc(cat: Plural_Category) -> string {
	switch cat {
	case .Zero:  return "zero"
	case .One:   return "one"
	case .Two:   return "two"
	case .Few:   return "few"
	case .Many:  return "many"
	case .Other: return "other"
	}
	return "other"
}

// is_rtl reports whether `locale` uses a right-to-left primary script/language.
is_rtl :: proc(locale: string) -> bool {
	if len(locale) < 2 { return false }
	lang := locale
	if sep := strings.index_any(locale, "-_"); sep >= 0 {
		lang = locale[:sep]
	}
	switch strings.to_lower(lang, context.temp_allocator) {
	case "ar", "he", "iw", "fa", "ur", "yi", "ps", "sd", "ug", "dv":
		return true
	}
	return false
}

// plural_category returns the CLDR cardinal plural category for `n` in `locale`.
plural_category :: proc(locale: string, n: i64) -> Plural_Category {
	ptr := len(locale) > 0 ? raw_data(locale) : nil
	raw := chiib_icu_plural_category(ptr, c.size_t(len(locale)), n)
	if raw > u8(Plural_Category.Other) { return .Other }
	return Plural_Category(raw)
}

// format_int formats `value` as a localized integer string in `locale`.
format_int :: proc(locale: string, value: i64, allocator := context.temp_allocator) -> string {
	buf: [128]u8
	ptr := len(locale) > 0 ? raw_data(locale) : nil
	n := chiib_icu_format_int(ptr, c.size_t(len(locale)), value, raw_data(buf[:]), c.size_t(len(buf)))
	if n > 0 && int(n) <= len(buf) {
		return strings.clone(string(buf[:n]), allocator)
	}
	return fmt.aprintf("%d", value, allocator = allocator)
}

// format_decimal formats `value` as a localized decimal string in `locale`.
// Pass `frac_digits < 0` for automatic precision or `>= 0` for fixed digits.
format_decimal :: proc(locale: string, value: f64, frac_digits: i32 = -1, allocator := context.temp_allocator) -> string {
	buf: [128]u8
	ptr := len(locale) > 0 ? raw_data(locale) : nil
	n := chiib_icu_format_decimal(ptr, c.size_t(len(locale)), value, frac_digits, raw_data(buf[:]), c.size_t(len(buf)))
	if n > 0 && int(n) <= len(buf) {
		return strings.clone(string(buf[:n]), allocator)
	}
	return fmt.aprintf("%v", value, allocator = allocator)
}

// format_local_time formats an OS-resolved Gregorian `plat.Local_Time` in
// `locale` using ICU4X.
format_local_time :: proc(locale: string, lt: plat.Local_Time, style: Date_Style = .Date_Medium, allocator := context.temp_allocator) -> string {
	buf: [256]u8
	ptr := len(locale) > 0 ? raw_data(locale) : nil
	n := chiib_icu_format_gregorian(
		ptr, c.size_t(len(locale)),
		lt.year, lt.month, lt.day, lt.hour, lt.minute, lt.second,
		u8(style),
		raw_data(buf[:]), c.size_t(len(buf)),
	)
	if n > 0 && int(n) <= len(buf) {
		return strings.clone(string(buf[:n]), allocator)
	}
	return fmt.aprintf("%04d-%02d-%02d", lt.year, lt.month, lt.day, allocator = allocator)
}

// format_unix resolves `unix_secs` against the OS's live timezone/DST database
// (`platform.local_time`) and formats the resulting wall-clock time in `locale`.
format_unix :: proc(locale: string, unix_secs: i64, style: Date_Style = .Date_Medium, allocator := context.temp_allocator) -> string {
	lt, ok := plat.local_time(unix_secs)
	if !ok {
		return fmt.aprintf("%d", unix_secs, allocator = allocator)
	}
	return format_local_time(locale, lt, style, allocator)
}

// Minimal C-ABI wrapper around ICU4X 2.0 (compiled CLDR data for full locale
// coverage: Gregorian date/time, decimal/integer numbers, and cardinal plurals).
//
// Invariant: No panics cross FFI; all string outputs write into caller-provided
// UTF-8 buffers and return the byte count written (or -1 on error / overflow).
// Timezone/DST resolution is intentionally performed by the host OS
// (`platform.local_time`) before calling `chiib_icu_format_gregorian`.

use core::slice;
use core::str;
use fixed_decimal::{Decimal, FloatPrecision};
use icu_calendar::{Date, Gregorian};
use icu_datetime::fieldsets;
use icu_datetime::input::{DateTime, Time};
use icu_datetime::FixedCalendarDateTimeFormatter;
use icu_decimal::DecimalFormatter;
use icu_locale::Locale;
use icu_plurals::{PluralCategory, PluralRules};
use writeable::Writeable;

fn parse_locale(ptr: *const u8, len: usize) -> Locale {
    if ptr.is_null() || len == 0 {
        return Locale::UNKNOWN;
    }
    let bytes = unsafe { slice::from_raw_parts(ptr, len) };
    if let Ok(s) = str::from_utf8(bytes) {
        if let Ok(loc) = s.parse::<Locale>() {
            return loc;
        }
    }
    Locale::UNKNOWN
}

fn write_out(s: &str, out_buf: *mut u8, out_cap: usize) -> i32 {
    if out_buf.is_null() || out_cap == 0 {
        return -1;
    }
    let b = s.as_bytes();
    if b.len() > out_cap {
        return -1;
    }
    unsafe {
        core::ptr::copy_nonoverlapping(b.as_ptr(), out_buf, b.len());
    }
    b.len() as i32
}

/// Returns CLDR cardinal plural category for `n` in `locale`:
/// 0 = Zero, 1 = One, 2 = Two, 3 = Few, 4 = Many, 5 = Other.
#[no_mangle]
pub extern "C" fn chiib_icu_plural_category(
    locale_ptr: *const u8,
    locale_len: usize,
    n: i64,
) -> u8 {
    let loc = parse_locale(locale_ptr, locale_len);
    let Ok(rules) = PluralRules::try_new_cardinal(loc.into()) else {
        return if n == 1 || n == -1 { 1 } else { 5 };
    };
    let dec = Decimal::from(n);
    match rules.category_for(&dec) {
        PluralCategory::Zero => 0,
        PluralCategory::One => 1,
        PluralCategory::Two => 2,
        PluralCategory::Few => 3,
        PluralCategory::Many => 4,
        PluralCategory::Other => 5,
    }
}

/// Formats `value` as a localized integer into `out_buf`.
#[no_mangle]
pub extern "C" fn chiib_icu_format_int(
    locale_ptr: *const u8,
    locale_len: usize,
    value: i64,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    let loc = parse_locale(locale_ptr, locale_len);
    let Ok(fmt) = DecimalFormatter::try_new(loc.into(), Default::default()) else {
        return -1;
    };
    let dec = Decimal::from(value);
    let formatted = fmt.format(&dec);
    let s = formatted.write_to_string();
    write_out(&s, out_buf, out_cap)
}

/// Formats `value` as a localized decimal number (`frac_digits < 0` = automatic
/// precision, `>= 0` = fixed fractional digits) into `out_buf`.
#[no_mangle]
pub extern "C" fn chiib_icu_format_decimal(
    locale_ptr: *const u8,
    locale_len: usize,
    value: f64,
    frac_digits: i32,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if !value.is_finite() {
        return -1;
    }
    let loc = parse_locale(locale_ptr, locale_len);
    let Ok(fmt) = DecimalFormatter::try_new(loc.into(), Default::default()) else {
        return -1;
    };
    let Ok(mut dec) = Decimal::try_from_f64(value, FloatPrecision::RoundTrip) else {
        return -1;
    };
    if frac_digits >= 0 {
        let p = -(frac_digits.min(12) as i16);
        dec.round(p);
        dec.pad_end(p);
    }
    let formatted = fmt.format(&dec);
    let s = formatted.write_to_string();
    write_out(&s, out_buf, out_cap)
}

/// Formats an OS-resolved local Gregorian date/time into `out_buf`.
/// `style`: 0=Date_Short, 1=Date_Medium, 2=Date_Long, 3=Time_Short, 4=DateTime_Medium.
#[no_mangle]
pub extern "C" fn chiib_icu_format_gregorian(
    locale_ptr: *const u8,
    locale_len: usize,
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,
    style: u8,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    let loc = parse_locale(locale_ptr, locale_len);
    let Ok(date) = Date::try_new_gregorian(year, month, day) else {
        return -1;
    };
    let Ok(time) = Time::try_new(hour, minute, second, 0) else {
        return -1;
    };
    let dt = DateTime { date, time };

    let formatted = match style {
        0 => {
            let Ok(f) = FixedCalendarDateTimeFormatter::<Gregorian, _>::try_new(
                loc.into(),
                fieldsets::YMD::short(),
            ) else {
                return -1;
            };
            f.format(&date).write_to_string().into_owned()
        }
        1 => {
            let Ok(f) = FixedCalendarDateTimeFormatter::<Gregorian, _>::try_new(
                loc.into(),
                fieldsets::YMD::medium(),
            ) else {
                return -1;
            };
            f.format(&date).write_to_string().into_owned()
        }
        2 => {
            let Ok(f) = FixedCalendarDateTimeFormatter::<Gregorian, _>::try_new(
                loc.into(),
                fieldsets::YMD::long(),
            ) else {
                return -1;
            };
            f.format(&date).write_to_string().into_owned()
        }
        3 => {
            let Ok(f) = FixedCalendarDateTimeFormatter::<Gregorian, _>::try_new(
                loc.into(),
                fieldsets::T::short(),
            ) else {
                return -1;
            };
            f.format(&time).write_to_string().into_owned()
        }
        _ => {
            let Ok(f) = FixedCalendarDateTimeFormatter::<Gregorian, _>::try_new(
                loc.into(),
                fieldsets::YMDT::medium(),
            ) else {
                return -1;
            };
            f.format(&dt).write_to_string().into_owned()
        }
    };
    write_out(&formatted, out_buf, out_cap)
}

package material3

// Material 3 Date Picker (calendar grid with month/year navigation) and
// Time Picker (hour/minute tiles with 12h/24h support).

import "core:fmt"
import ui "chiib:ui"

// Date_Value holds a Gregorian calendar date (month 1..12, day 1..31).
Date_Value :: struct {
	year:  i32,
	month: i32,
	day:   i32,
}

// Time_Value holds a 24-hour wall-clock time (hour 0..23, minute 0..59).
Time_Value :: struct {
	hour:   i32,
	minute: i32,
}

// date_is_leap_year reports whether `year` is a Gregorian leap year.
date_is_leap_year :: proc "contextless" (year: i32) -> bool {
	return (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
}

// date_days_in_month returns the number of days in `(year, month)` (month 1..12).
date_days_in_month :: proc "contextless" (year, month: i32) -> i32 {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12: return 31
	case 4, 6, 9, 11:           return 30
	case 2:                     return date_is_leap_year(year) ? 29 : 28
	}
	return 30
}

// date_weekday returns the day of week (0 = Sunday .. 6 = Saturday) for a
// valid Gregorian date using Sakamoto's algorithm.
date_weekday :: proc "contextless" (year, month, day: i32) -> i32 {
	t := [12]i32{0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4}
	y := year
	m := clamp(month, 1, 12)
	if m < 3 { y -= 1 }
	return (y + y / 4 - y / 100 + y / 400 + t[m - 1] + day) % 7
}

@(private = "file")
MONTH_NAMES := [12]string{
	"January", "February", "March", "April", "May", "June",
	"July", "August", "September", "October", "November", "December",
}

@(private = "file")
WEEKDAY_LETTERS := [7]string{"S", "M", "T", "W", "T", "F", "S"}

// date_picker declares a Material 3 calendar date picker card bound to
// `value^`. Optional `view_year`/`view_month` track the displayed month
// independently of `value^`. Returns true when the user picks a day.
date_picker :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^Date_Value,
	view_year: ^i32 = nil,
	view_month: ^i32 = nil,
	loc := #caller_location,
) -> (changed: bool) {
	if value == nil { return false }
	if value.year <= 0 { value.year = 2026 }
	value.month = clamp(value.month, 1, 12)
	max_d := date_days_in_month(value.year, value.month)
	value.day = clamp(value.day, 1, max_d)

	vy := value.year
	vm := value.month
	if view_year != nil {
		if view_year^ <= 0 { view_year^ = value.year }
		vy = view_year^
	}
	if view_month != nil {
		if view_month^ < 1 || view_month^ > 12 { view_month^ = value.month }
		vm = view_month^
	}

	scheme := current_scheme(ctx)
	sh := elevation_shadow(ctx, scheme, .Level3)

	if ui.column_scope(ctx, ui.Options{
		key         = key,
		width       = ui.fixed(ui.dp(ctx, 328)),
		height      = ui.fit(),
		bg          = scheme.surface_container_high,
		radius      = ui.dp(ctx, DEFAULT_SHAPES.extra_large),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad(ctx, 16),
		gap         = ui.dp(ctx, 10),
	}, loc) {
		// Header
		text(ctx, "SELECT DATE", .Label_Medium, {color = scheme.on_surface_variant})
		hdr := fmt.tprintf("%s %d, %d", MONTH_NAMES[value.month - 1], value.day, value.year)
		text(ctx, hdr, .Headline_Small, {color = scheme.on_surface})
		divider(ctx)

		// Month navigation row
		if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), cross = .Center}) {
			if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit()}) {
				mlbl := fmt.tprintf("%s %d", MONTH_NAMES[vm - 1], vy)
				text(ctx, mlbl, .Title_Small, {color = scheme.on_surface_variant})
			}
			if icon_button(ctx, ui.key_from(key, "prev_m"), .Standard, {icon = "‹", label = "Previous month", size_dp = 36}) {
				vm -= 1
				if vm < 1 { vm = 12; vy -= 1 }
				if view_year != nil { view_year^ = vy }
				if view_month != nil { view_month^ = vm }
				if view_year == nil && view_month == nil {
					value.year = vy
					value.month = vm
					value.day = min(value.day, date_days_in_month(vy, vm))
					changed = true
				}
			}
			if icon_button(ctx, ui.key_from(key, "next_m"), .Standard, {icon = "›", label = "Next month", size_dp = 36}) {
				vm += 1
				if vm > 12 { vm = 1; vy += 1 }
				if view_year != nil { view_year^ = vy }
				if view_month != nil { view_month^ = vm }
				if view_year == nil && view_month == nil {
					value.year = vy
					value.month = vm
					value.day = min(value.day, date_days_in_month(vy, vm))
					changed = true
				}
			}
		}

		// Weekday headers
		if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit()}) {
			for wd in WEEKDAY_LETTERS {
				if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fixed(ui.dp(ctx, 28)), justify = .Center, cross = .Center}) {
					text(ctx, wd, .Body_Small, {color = scheme.on_surface_variant})
				}
			}
		}

		// 6x7 day grid
		first_wd := date_weekday(vy, vm, 1)
		dim := date_days_in_month(vy, vm)
		for row_i in i32(0)..<6 {
			if row_i * 7 - first_wd >= dim { break }
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 40)), cross = .Center}) {
				for col_i in i32(0)..<7 {
					d := row_i * 7 + col_i - first_wd + 1
					if d < 1 || d > dim {
						ui.box(ctx, ui.Options{width = ui.grow(), height = ui.fill(), hit = .Ignore})
						continue
					}
					dkey := ui.key_from_i(key, "day", u64(d))
					is_sel := (value.year == vy && value.month == vm && value.day == d)
					sig := ui.signal(ctx, dkey)
					if sig.left_clicked || sig.activated {
						value.year = vy
						value.month = vm
						value.day = d
						changed = true
						is_sel = true
					}
					if sig.hovering { ui.cursor_request(ctx, .Hand) }
					ink := is_sel ? scheme.on_primary : scheme.on_surface
					base_bg := is_sel ? scheme.primary : ui.Packed_Color(0)
					bg := state_layer_bg(ctx, dkey, base_bg, ink, sig)

					if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fill(), justify = .Center, cross = .Center}) {
						cell := ui.row(ctx, ui.Options{
							key       = dkey,
							width     = ui.fixed(ui.dp(ctx, 36)),
							height    = ui.fixed(ui.dp(ctx, 36)),
							bg        = bg,
							radius    = ui.dp(ctx, 18),
							justify   = .Center,
							cross     = .Center,
							clickable = true,
							focusable = true,
						})
						ripple_attach(ctx, cell, dkey, ink, sig)
						text(ctx, fmt.tprintf("%d", d), .Body_Medium, {color = ink})
						ui.end(ctx)
					}
				}
			}
		}
		ui.debug_name_static(ctx, "material3.date_picker", loc = loc)
	}
	return changed
}

// time_picker declares a Material 3 time picker card bound to `value^`.
// Supports 12-hour (with AM/PM toggle) and 24-hour modes. Returns true when
// `value^` changes.
time_picker :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: ^Time_Value,
	use_24h := false,
	loc := #caller_location,
) -> (changed: bool) {
	if value == nil { return false }
	value.hour = clamp(value.hour, 0, 23)
	value.minute = clamp(value.minute, 0, 59)

	scheme := current_scheme(ctx)
	sh := elevation_shadow(ctx, scheme, .Level3)

	is_pm := value.hour >= 12
	disp_hour := value.hour
	if !use_24h {
		disp_hour = value.hour % 12
		if disp_hour == 0 { disp_hour = 12 }
	}

	if ui.column_scope(ctx, ui.Options{
		key         = key,
		width       = ui.fit(),
		height      = ui.fit(),
		bg          = scheme.surface_container_high,
		radius      = ui.dp(ctx, DEFAULT_SHAPES.extra_large),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad(ctx, 20),
		gap         = ui.dp(ctx, 14),
	}, loc) {
		text(ctx, "SELECT TIME", .Label_Medium, {color = scheme.on_surface_variant})

		if ui.row_scope(ctx, ui.Options{width = ui.fit(), height = ui.fit(), gap = ui.dp(ctx, 10), cross = .Center}) {
			// Hour tile + steppers
			if ui.column_scope(ctx, ui.Options{width = ui.fit(), height = ui.fit(), cross = .Center, gap = ui.dp(ctx, 4)}) {
				if icon_button(ctx, ui.key_from(key, "h_up"), .Standard, {icon = "▲", label = "Increase hour", size_dp = 32}) {
					value.hour = (value.hour + 1) % 24
					changed = true
				}
				if ui.row_scope(ctx, ui.Options{
					width   = ui.fixed(ui.dp(ctx, 84)),
					height  = ui.fixed(ui.dp(ctx, 72)),
					bg      = scheme.primary_container,
					radius  = ui.dp(ctx, DEFAULT_SHAPES.small),
					justify = .Center,
					cross   = .Center,
				}) {
					text(ctx, fmt.tprintf("%02d", disp_hour), .Display_Medium, {color = scheme.on_primary_container})
				}
				if icon_button(ctx, ui.key_from(key, "h_dn"), .Standard, {icon = "▼", label = "Decrease hour", size_dp = 32}) {
					value.hour = (value.hour + 23) % 24
					changed = true
				}
			}

			text(ctx, ":", .Display_Medium, {color = scheme.on_surface})

			// Minute tile + steppers
			if ui.column_scope(ctx, ui.Options{width = ui.fit(), height = ui.fit(), cross = .Center, gap = ui.dp(ctx, 4)}) {
				if icon_button(ctx, ui.key_from(key, "m_up"), .Standard, {icon = "▲", label = "Increase minute", size_dp = 32}) {
					value.minute = (value.minute + 1) % 60
					changed = true
				}
				if ui.row_scope(ctx, ui.Options{
					width   = ui.fixed(ui.dp(ctx, 84)),
					height  = ui.fixed(ui.dp(ctx, 72)),
					bg      = scheme.surface_container_highest,
					radius  = ui.dp(ctx, DEFAULT_SHAPES.small),
					justify = .Center,
					cross   = .Center,
				}) {
					text(ctx, fmt.tprintf("%02d", value.minute), .Display_Medium, {color = scheme.on_surface})
				}
				if icon_button(ctx, ui.key_from(key, "m_dn"), .Standard, {icon = "▼", label = "Decrease minute", size_dp = 32}) {
					value.minute = (value.minute + 59) % 60
					changed = true
				}
			}

			// AM / PM selector for 12-hour mode
			if !use_24h {
				if ui.column_scope(ctx, ui.Options{
					width    = ui.fixed(ui.dp(ctx, 52)),
					height   = ui.fixed(ui.dp(ctx, 72)),
					border   = scheme.outline,
					border_w = ui.dp(ctx, 1),
					radius   = ui.dp(ctx, DEFAULT_SHAPES.small),
					clip     = .Local,
				}) {
					am_key := ui.key_from(key, "am")
					pm_key := ui.key_from(key, "pm")
					if ui.signal(ctx, am_key).left_clicked && is_pm {
						value.hour -= 12
						changed = true
						is_pm = false
					}
					if ui.signal(ctx, pm_key).left_clicked && !is_pm {
						value.hour += 12
						changed = true
						is_pm = true
					}
					if ui.row_scope(ctx, ui.Options{
						key       = am_key,
						width     = ui.fill(),
						height    = ui.grow(),
						bg        = !is_pm ? scheme.tertiary_container : 0,
						justify   = .Center,
						cross     = .Center,
						clickable = true,
						focusable = true,
					}) {
						text(ctx, "AM", .Title_Small, {color = !is_pm ? scheme.on_tertiary_container : scheme.on_surface_variant})
					}
					divider(ctx)
					if ui.row_scope(ctx, ui.Options{
						key       = pm_key,
						width     = ui.fill(),
						height    = ui.grow(),
						bg        = is_pm ? scheme.tertiary_container : 0,
						justify   = .Center,
						cross     = .Center,
						clickable = true,
						focusable = true,
					}) {
						text(ctx, "PM", .Title_Small, {color = is_pm ? scheme.on_tertiary_container : scheme.on_surface_variant})
					}
				}
			}
		}
		ui.debug_name_static(ctx, "material3.time_picker", loc = loc)
	}
	return changed
}

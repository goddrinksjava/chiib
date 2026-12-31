package widgets

// Design tokens as semantic roles.
// A widget asks for a role, never a raw color; lengths are logical px
// (dp) scaled at style construction with ui.dp(ctx, ...). A different
// look is a different Theme and no widget changes.

import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"

// Colors are the color roles as packed sRGB8. `on_*` is drawn on that
// surface (text/icons). `chart_palette` holds 8 harmonious series colors
// derived from the theme for charts and data badges.
Colors :: struct {
	background:       ui.Packed_Color,
	surface:          ui.Packed_Color,
	surface_raised:   ui.Packed_Color,
	surface_hover:    ui.Packed_Color,
	surface_selected: ui.Packed_Color,
	field:            ui.Packed_Color,
	on_surface:       ui.Packed_Color,
	on_surface_dim:   ui.Packed_Color,
	on_surface_faint: ui.Packed_Color,
	accent:           ui.Packed_Color,
	on_accent:        ui.Packed_Color,
	selection:        ui.Packed_Color,
	on_selection:     ui.Packed_Color,
	border:           ui.Packed_Color,
	border_raised:    ui.Packed_Color,
	border_hover:     ui.Packed_Color,
	error:            ui.Packed_Color,
	ok:               ui.Packed_Color,
	warn:             ui.Packed_Color,
	info:             ui.Packed_Color,
	chart_palette:    [8]ui.Packed_Color,
}

// Overlay_Backdrop configures translucent frosted-glass styling for floating
// surfaces (palette, menu, combo dropdown, tooltip, modal, toast, chart
// legends). Set `blur_radius = 0` or `surface_alpha = 255` for opaque popups
// with zero backdrop-blur pass cost.
Overlay_Backdrop :: struct {
	blur_radius:   f32, // logical px (dp)
	surface_alpha: u8,  // 0..255 alpha applied to overlay surface bg when blur is active
	noise:         f32, // frosted-glass grain amplitude in [0, 1] (0 = off)
}

// Syntax is the highlighter's color roles.
Syntax :: struct {
	keyword:     ui.Packed_Color,
	string:      ui.Packed_Color,
	number:      ui.Packed_Color,
	constant:    ui.Packed_Color,
	comment:     ui.Packed_Color,
	function:    ui.Packed_Color,
	type_name:   ui.Packed_Color,
	operator:    ui.Packed_Color,
	punctuation: ui.Packed_Color,
	key:         ui.Packed_Color,
}

// Text_Scale is the text sizes in logical px.
Text_Scale :: struct {
	title:   f32,
	field:   f32,
	body:    f32,
	small:   f32,
	caption: f32,
}

// Shapes is the corner radii, stroke width, and input clip inset in logical px.
Shapes :: struct {
	radius_s: f32,
	radius_m: f32,
	radius_l: f32,
	border_w: f32,
	input_clip_inset: f32,
}

// Spacing is the spacing steps in logical px.
Spacing :: struct {
	xs: f32,
	s:  f32,
	m:  f32,
	l:  f32,
}

// Fonts names the font roles (FONT_NONE = inherit ambient default).
Fonts :: struct {
	body: t.Font_Id,
	mono: t.Font_Id,
}

// Titlebar_Side selects which end of a CSD titlebar holds window controls.
Titlebar_Side :: enum u8 {
	Right,
	Left,
}

// Titlebar_Button names a standard window control button in a CSD titlebar.
Titlebar_Button :: enum u8 {
	Minimize,
	Maximize,
	Close,
}

// Titlebar_Defaults configures the default CSD titlebar layout in a Theme.
// Lengths are logical px (dp).
Titlebar_Defaults :: struct {
	height:      f32,
	button_side: Titlebar_Side,
	buttons:     bit_set[Titlebar_Button],
}

// Theme is the design-token set: scale-independent lengths and role
// colors. Widgets scale lengths with ui.dp(ctx, ...) when they build
// their physical style structs.
Theme :: struct {
	colors:   Colors,
	syntax:   Syntax,
	fonts:    Fonts,
	text:     Text_Scale,
	shapes:   Shapes,
	spacing:  Spacing,
	titlebar: Titlebar_Defaults,
	overlay:  Overlay_Backdrop,
}

@(private = "file")
theme_base_metrics :: proc(fonts: Fonts) -> Theme {
	return Theme{
		fonts = fonts,
		text = Text_Scale{title = 18, field = 15, body = 15, small = 14, caption = 12},
		shapes = Shapes{radius_s = 4, radius_m = 6, radius_l = 10, border_w = 1, input_clip_inset = 10},
		spacing = Spacing{xs = 2, s = 6, m = 10, l = 16},
		titlebar = Titlebar_Defaults{
			height = 34,
			button_side = .Right,
			buttons = {.Minimize, .Maximize, .Close},
		},
		overlay = Overlay_Backdrop{
			blur_radius = 7,
			surface_alpha = 204,
			noise = 0.004,
		},
	}
}

// theme_dark returns the default dark theme (Catppuccin Mocha).
theme_dark :: proc(fonts: Fonts = {}) -> Theme {
	return theme_catppuccin_mocha(fonts)
}

// theme_light returns the default light theme (Catppuccin Latte).
theme_light :: proc(fonts: Fonts = {}) -> Theme {
	return theme_catppuccin_latte(fonts)
}

// theme_catppuccin_mocha returns the official Catppuccin Mocha palette.
theme_catppuccin_mocha :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(17, 17, 27, 255),   // Crust #11111B
		surface          = ui.pack_srgb8(24, 24, 37, 255),   // Mantle #181825
		surface_raised   = ui.pack_srgb8(30, 30, 46, 255),   // Base #1E1E2E
		surface_hover    = ui.pack_srgb8(49, 50, 68, 255),   // Surface0 #313244
		surface_selected = ui.pack_srgb8(46, 56, 82, 255),
		field            = ui.pack_srgb8(17, 17, 27, 255),   // Crust #11111B
		on_surface       = ui.pack_srgb8(205, 214, 244, 255), // Text #CDD6F4
		on_surface_dim   = ui.pack_srgb8(166, 173, 200, 255), // Subtext0 #A6ADC8
		on_surface_faint = ui.pack_srgb8(127, 132, 156, 255), // Overlay1 #7F849C
		accent           = ui.pack_srgb8(137, 180, 250, 255), // Blue #89B4FA
		on_accent        = ui.pack_srgb8(17, 17, 27, 255),
		selection        = ui.pack_srgb8(137, 180, 250, 96),
		on_selection     = ui.pack_srgb8(255, 255, 255, 255),
		border           = ui.pack_srgb8(69, 71, 90, 255),   // Surface1
		border_raised    = ui.pack_srgb8(88, 91, 112, 255),  // Surface2
		border_hover     = ui.pack_srgb8(137, 180, 250, 255), // Blue
		error            = ui.pack_srgb8(243, 139, 168, 255), // Red #F38BA8
		ok               = ui.pack_srgb8(166, 227, 161, 255), // Green #A6E3A1
		warn             = ui.pack_srgb8(249, 226, 175, 255), // Yellow #F9E2AF
		info             = ui.pack_srgb8(137, 220, 235, 255), // Sky #89DCEB
		chart_palette = {
			ui.pack_srgb8(137, 180, 250, 255), // Blue
			ui.pack_srgb8(166, 227, 161, 255), // Green
			ui.pack_srgb8(250, 179, 135, 255), // Peach
			ui.pack_srgb8(243, 139, 168, 255), // Red
			ui.pack_srgb8(203, 166, 247, 255), // Mauve
			ui.pack_srgb8(148, 226, 213, 255), // Teal
			ui.pack_srgb8(249, 226, 175, 255), // Yellow
			ui.pack_srgb8(245, 194, 231, 255), // Pink
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(203, 166, 247, 255), // Mauve
		string      = ui.pack_srgb8(166, 227, 161, 255), // Green
		number      = ui.pack_srgb8(250, 179, 135, 255), // Peach
		constant    = ui.pack_srgb8(250, 179, 135, 255),
		comment     = ui.pack_srgb8(108, 112, 134, 255), // Overlay0
		function    = ui.pack_srgb8(137, 180, 250, 255), // Blue
		type_name   = ui.pack_srgb8(249, 226, 175, 255), // Yellow
		operator    = ui.pack_srgb8(137, 220, 235, 255), // Sky
		punctuation = ui.pack_srgb8(147, 153, 178, 255), // Overlay2
		key         = ui.pack_srgb8(180, 190, 254, 255), // Lavender
	}
	return th
}

// theme_catppuccin_latte returns the official Catppuccin Latte light palette.
theme_catppuccin_latte :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(220, 224, 232, 255), // Crust #DCE0E8
		surface          = ui.pack_srgb8(239, 241, 245, 255), // Base #EFF1F5
		surface_raised   = ui.pack_srgb8(230, 233, 239, 255), // Mantle #E6E9EF
		surface_hover    = ui.pack_srgb8(204, 208, 218, 255), // Surface0 #CCD0DA
		surface_selected = ui.pack_srgb8(207, 221, 247, 255),
		field            = ui.pack_srgb8(255, 255, 255, 255),
		on_surface       = ui.pack_srgb8(76, 79, 105, 255),   // Text #4C4F69
		on_surface_dim   = ui.pack_srgb8(108, 111, 133, 255), // Subtext0 #6C6F85
		on_surface_faint = ui.pack_srgb8(140, 143, 161, 255), // Overlay1 #8C8FA1
		accent           = ui.pack_srgb8(30, 102, 245, 255),  // Blue #1E66F5
		on_accent        = ui.pack_srgb8(255, 255, 255, 255),
		selection        = ui.pack_srgb8(30, 102, 245, 72),
		on_selection     = ui.pack_srgb8(76, 79, 105, 255),
		border           = ui.pack_srgb8(188, 192, 204, 255), // Surface1
		border_raised    = ui.pack_srgb8(172, 176, 190, 255), // Surface2
		border_hover     = ui.pack_srgb8(30, 102, 245, 255),
		error            = ui.pack_srgb8(210, 15, 57, 255),   // Red #D20F39
		ok               = ui.pack_srgb8(64, 160, 43, 255),   // Green #40A02B
		warn             = ui.pack_srgb8(223, 142, 29, 255),  // Yellow #DF8E1D
		info             = ui.pack_srgb8(4, 165, 229, 255),   // Sky #04A5E5
		chart_palette = {
			ui.pack_srgb8(30, 102, 245, 255),  // Blue
			ui.pack_srgb8(64, 160, 43, 255),   // Green
			ui.pack_srgb8(254, 100, 11, 255),  // Peach
			ui.pack_srgb8(210, 15, 57, 255),   // Red
			ui.pack_srgb8(136, 57, 239, 255),  // Mauve
			ui.pack_srgb8(23, 146, 153, 255),  // Teal
			ui.pack_srgb8(223, 142, 29, 255),  // Yellow
			ui.pack_srgb8(234, 118, 203, 255), // Pink
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(136, 57, 239, 255),
		string      = ui.pack_srgb8(64, 160, 43, 255),
		number      = ui.pack_srgb8(254, 100, 11, 255),
		constant    = ui.pack_srgb8(254, 100, 11, 255),
		comment     = ui.pack_srgb8(156, 160, 176, 255),
		function    = ui.pack_srgb8(30, 102, 245, 255),
		type_name   = ui.pack_srgb8(223, 142, 29, 255),
		operator    = ui.pack_srgb8(4, 165, 229, 255),
		punctuation = ui.pack_srgb8(124, 127, 147, 255),
		key         = ui.pack_srgb8(114, 135, 253, 255),
	}
	return th
}

// theme_one_dark returns the One Dark palette.
theme_one_dark :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(30, 33, 39, 255),   // #1E2127
		surface          = ui.pack_srgb8(40, 44, 52, 255),   // #282C34
		surface_raised   = ui.pack_srgb8(50, 56, 66, 255),   // #323842
		surface_hover    = ui.pack_srgb8(58, 64, 75, 255),   // #3A404B
		surface_selected = ui.pack_srgb8(44, 62, 80, 255),
		field            = ui.pack_srgb8(27, 30, 36, 255),
		on_surface       = ui.pack_srgb8(171, 178, 191, 255), // #ABB2BF
		on_surface_dim   = ui.pack_srgb8(132, 139, 152, 255),
		on_surface_faint = ui.pack_srgb8(92, 99, 112, 255),   // #5C6370
		accent           = ui.pack_srgb8(97, 175, 239, 255),  // #61AFEF
		on_accent        = ui.pack_srgb8(30, 33, 39, 255),
		selection        = ui.pack_srgb8(97, 175, 239, 92),
		on_selection     = ui.pack_srgb8(255, 255, 255, 255),
		border           = ui.pack_srgb8(62, 68, 81, 255),    // #3E4451
		border_raised    = ui.pack_srgb8(76, 84, 99, 255),
		border_hover     = ui.pack_srgb8(97, 175, 239, 255),
		error            = ui.pack_srgb8(224, 108, 117, 255), // #E06C75
		ok               = ui.pack_srgb8(152, 195, 121, 255), // #98C379
		warn             = ui.pack_srgb8(229, 192, 123, 255), // #E5C07B
		info             = ui.pack_srgb8(86, 182, 194, 255),  // #56B6C2
		chart_palette = {
			ui.pack_srgb8(97, 175, 239, 255),  // Blue
			ui.pack_srgb8(152, 195, 121, 255), // Green
			ui.pack_srgb8(209, 154, 102, 255), // Orange
			ui.pack_srgb8(224, 108, 117, 255), // Red
			ui.pack_srgb8(198, 120, 221, 255), // Purple
			ui.pack_srgb8(86, 182, 194, 255),  // Cyan
			ui.pack_srgb8(229, 192, 123, 255), // Yellow
			ui.pack_srgb8(190, 80, 70, 255),   // Dark Red
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(198, 120, 221, 255),
		string      = ui.pack_srgb8(152, 195, 121, 255),
		number      = ui.pack_srgb8(209, 154, 102, 255),
		constant    = ui.pack_srgb8(209, 154, 102, 255),
		comment     = ui.pack_srgb8(92, 99, 112, 255),
		function    = ui.pack_srgb8(97, 175, 239, 255),
		type_name   = ui.pack_srgb8(229, 192, 123, 255),
		operator    = ui.pack_srgb8(86, 182, 194, 255),
		punctuation = ui.pack_srgb8(132, 139, 152, 255),
		key         = ui.pack_srgb8(224, 108, 117, 255),
	}
	return th
}

// theme_one_light returns the One Light palette.
theme_one_light :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(240, 240, 241, 255),
		surface          = ui.pack_srgb8(250, 250, 250, 255), // #FAFAFA
		surface_raised   = ui.pack_srgb8(234, 234, 235, 255),
		surface_hover    = ui.pack_srgb8(219, 219, 220, 255),
		surface_selected = ui.pack_srgb8(212, 228, 247, 255),
		field            = ui.pack_srgb8(255, 255, 255, 255),
		on_surface       = ui.pack_srgb8(56, 58, 66, 255),    // #383A42
		on_surface_dim   = ui.pack_srgb8(105, 108, 119, 255),
		on_surface_faint = ui.pack_srgb8(160, 161, 167, 255),
		accent           = ui.pack_srgb8(64, 120, 242, 255),  // #4078F2
		on_accent        = ui.pack_srgb8(255, 255, 255, 255),
		selection        = ui.pack_srgb8(64, 120, 242, 72),
		on_selection     = ui.pack_srgb8(56, 58, 66, 255),
		border           = ui.pack_srgb8(209, 209, 212, 255),
		border_raised    = ui.pack_srgb8(186, 186, 192, 255),
		border_hover     = ui.pack_srgb8(64, 120, 242, 255),
		error            = ui.pack_srgb8(228, 86, 73, 255),   // #E45649
		ok               = ui.pack_srgb8(80, 161, 79, 255),   // #50A14F
		warn             = ui.pack_srgb8(193, 132, 1, 255),   // #C18401
		info             = ui.pack_srgb8(1, 132, 188, 255),   // #0184BC
		chart_palette = {
			ui.pack_srgb8(64, 120, 242, 255),
			ui.pack_srgb8(80, 161, 79, 255),
			ui.pack_srgb8(152, 104, 1, 255),
			ui.pack_srgb8(228, 86, 73, 255),
			ui.pack_srgb8(166, 38, 164, 255),
			ui.pack_srgb8(1, 132, 188, 255),
			ui.pack_srgb8(193, 132, 1, 255),
			ui.pack_srgb8(202, 18, 67, 255),
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(166, 38, 164, 255),
		string      = ui.pack_srgb8(80, 161, 79, 255),
		number      = ui.pack_srgb8(152, 104, 1, 255),
		constant    = ui.pack_srgb8(152, 104, 1, 255),
		comment     = ui.pack_srgb8(160, 161, 167, 255),
		function    = ui.pack_srgb8(64, 120, 242, 255),
		type_name   = ui.pack_srgb8(193, 132, 1, 255),
		operator    = ui.pack_srgb8(1, 132, 188, 255),
		punctuation = ui.pack_srgb8(105, 108, 119, 255),
		key         = ui.pack_srgb8(228, 86, 73, 255),
	}
	return th
}

// theme_gruvbox_dark returns the Gruvbox Dark palette.
theme_gruvbox_dark :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(29, 32, 33, 255),    // bg0_h #1D2021
		surface          = ui.pack_srgb8(40, 40, 40, 255),    // bg0 #282828
		surface_raised   = ui.pack_srgb8(60, 56, 54, 255),    // bg1 #3C3836
		surface_hover    = ui.pack_srgb8(80, 73, 69, 255),    // bg2 #504945
		surface_selected = ui.pack_srgb8(62, 72, 66, 255),
		field            = ui.pack_srgb8(29, 32, 33, 255),
		on_surface       = ui.pack_srgb8(235, 219, 178, 255), // fg1 #EBDBB2
		on_surface_dim   = ui.pack_srgb8(189, 174, 147, 255), // fg3 #BDAE93
		on_surface_faint = ui.pack_srgb8(146, 131, 116, 255), // gray #928374
		accent           = ui.pack_srgb8(250, 189, 47, 255),  // yellow #FABD2F
		on_accent        = ui.pack_srgb8(29, 32, 33, 255),
		selection        = ui.pack_srgb8(250, 189, 47, 88),
		on_selection     = ui.pack_srgb8(251, 241, 199, 255),
		border           = ui.pack_srgb8(80, 73, 69, 255),    // bg2
		border_raised    = ui.pack_srgb8(102, 92, 84, 255),   // bg3
		border_hover     = ui.pack_srgb8(250, 189, 47, 255),
		error            = ui.pack_srgb8(251, 73, 52, 255),   // red #FB4934
		ok               = ui.pack_srgb8(184, 187, 38, 255),  // green #B8BB26
		warn             = ui.pack_srgb8(254, 128, 25, 255),  // orange #FE8019
		info             = ui.pack_srgb8(131, 165, 152, 255), // blue #83A598
		chart_palette = {
			ui.pack_srgb8(131, 165, 152, 255), // Blue
			ui.pack_srgb8(184, 187, 38, 255),  // Green
			ui.pack_srgb8(254, 128, 25, 255),  // Orange
			ui.pack_srgb8(251, 73, 52, 255),   // Red
			ui.pack_srgb8(211, 134, 155, 255), // Purple
			ui.pack_srgb8(142, 192, 124, 255), // Aqua
			ui.pack_srgb8(250, 189, 47, 255),  // Yellow
			ui.pack_srgb8(214, 93, 14, 255),   // Dark Orange
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(251, 73, 52, 255),
		string      = ui.pack_srgb8(184, 187, 38, 255),
		number      = ui.pack_srgb8(211, 134, 155, 255),
		constant    = ui.pack_srgb8(211, 134, 155, 255),
		comment     = ui.pack_srgb8(146, 131, 116, 255),
		function    = ui.pack_srgb8(250, 189, 47, 255),
		type_name   = ui.pack_srgb8(142, 192, 124, 255),
		operator    = ui.pack_srgb8(254, 128, 25, 255),
		punctuation = ui.pack_srgb8(189, 174, 147, 255),
		key         = ui.pack_srgb8(131, 165, 152, 255),
	}
	return th
}

// theme_gruvbox_light returns the Gruvbox Light palette.
theme_gruvbox_light :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(242, 229, 188, 255), // bg0_s #F2E5BC
		surface          = ui.pack_srgb8(251, 241, 199, 255), // bg0 #FBF1C7
		surface_raised   = ui.pack_srgb8(235, 219, 178, 255), // bg1 #EBDBB2
		surface_hover    = ui.pack_srgb8(213, 196, 161, 255), // bg2 #D5C4A1
		surface_selected = ui.pack_srgb8(213, 222, 200, 255),
		field            = ui.pack_srgb8(249, 245, 215, 255), // bg0_h #F9F5D7
		on_surface       = ui.pack_srgb8(60, 56, 54, 255),    // fg1 #3C3836
		on_surface_dim   = ui.pack_srgb8(102, 92, 84, 255),   // fg3 #665C54
		on_surface_faint = ui.pack_srgb8(146, 131, 116, 255), // gray #928374
		accent           = ui.pack_srgb8(181, 118, 20, 255),  // yellow #B57614
		on_accent        = ui.pack_srgb8(251, 241, 199, 255),
		selection        = ui.pack_srgb8(181, 118, 20, 72),
		on_selection     = ui.pack_srgb8(60, 56, 54, 255),
		border           = ui.pack_srgb8(213, 196, 161, 255), // bg2
		border_raised    = ui.pack_srgb8(189, 174, 147, 255), // bg3
		border_hover     = ui.pack_srgb8(181, 118, 20, 255),
		error            = ui.pack_srgb8(157, 0, 6, 255),     // red #9D0006
		ok               = ui.pack_srgb8(121, 116, 14, 255),  // green #79740E
		warn             = ui.pack_srgb8(175, 58, 3, 255),    // orange #AF3A03
		info             = ui.pack_srgb8(7, 102, 120, 255),   // blue #076678
		chart_palette = {
			ui.pack_srgb8(7, 102, 120, 255),
			ui.pack_srgb8(121, 116, 14, 255),
			ui.pack_srgb8(175, 58, 3, 255),
			ui.pack_srgb8(157, 0, 6, 255),
			ui.pack_srgb8(143, 63, 113, 255),
			ui.pack_srgb8(66, 123, 88, 255),
			ui.pack_srgb8(181, 118, 20, 255),
			ui.pack_srgb8(204, 36, 29, 255),
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(157, 0, 6, 255),
		string      = ui.pack_srgb8(121, 116, 14, 255),
		number      = ui.pack_srgb8(143, 63, 113, 255),
		constant    = ui.pack_srgb8(143, 63, 113, 255),
		comment     = ui.pack_srgb8(146, 131, 116, 255),
		function    = ui.pack_srgb8(181, 118, 20, 255),
		type_name   = ui.pack_srgb8(66, 123, 88, 255),
		operator    = ui.pack_srgb8(175, 58, 3, 255),
		punctuation = ui.pack_srgb8(102, 92, 84, 255),
		key         = ui.pack_srgb8(7, 102, 120, 255),
	}
	return th
}

// theme_ayu_dark returns the classic Ayu Dark palette.
theme_ayu_dark :: proc(fonts: Fonts = {}) -> Theme {
	th := theme_base_metrics(fonts)
	th.colors = Colors{
		background       = ui.pack_srgb8(13, 16, 22, 255),
		surface          = ui.pack_srgb8(31, 33, 39, 255),
		surface_raised   = ui.pack_srgb8(42, 45, 52, 255),
		surface_hover    = ui.pack_srgb8(43, 46, 53, 255),
		surface_selected = ui.pack_srgb8(36, 45, 56, 255),
		field            = ui.pack_srgb8(13, 16, 22, 255),
		on_surface       = ui.pack_srgb8(191, 189, 182, 255),
		on_surface_dim   = ui.pack_srgb8(138, 137, 134, 255),
		on_surface_faint = ui.pack_srgb8(112, 113, 114, 255),
		accent           = ui.pack_srgb8(90, 193, 254, 255),
		on_accent        = ui.pack_srgb8(11, 14, 20, 255),
		selection        = ui.pack_srgb8(90, 193, 254, 102),
		on_selection     = ui.pack_srgb8(255, 255, 255, 255),
		border           = ui.pack_srgb8(62, 64, 69, 255),
		border_raised    = ui.pack_srgb8(80, 83, 90, 255),
		border_hover     = ui.pack_srgb8(64, 159, 255, 255),
		error            = ui.pack_srgb8(239, 113, 119, 255),
		ok               = ui.pack_srgb8(170, 216, 76, 255),
		warn             = ui.pack_srgb8(254, 180, 84, 255),
		info             = ui.pack_srgb8(90, 193, 254, 255),
		chart_palette = {
			ui.pack_srgb8(90, 193, 254, 255),
			ui.pack_srgb8(170, 216, 76, 255),
			ui.pack_srgb8(255, 143, 64, 255),
			ui.pack_srgb8(239, 113, 119, 255),
			ui.pack_srgb8(210, 166, 255, 255),
			ui.pack_srgb8(57, 186, 230, 255),
			ui.pack_srgb8(254, 180, 84, 255),
			ui.pack_srgb8(242, 150, 104, 255),
		},
	}
	th.syntax = Syntax{
		keyword     = ui.pack_srgb8(255, 143, 64, 255),
		string      = ui.pack_srgb8(170, 217, 76, 255),
		number      = ui.pack_srgb8(210, 166, 255, 255),
		constant    = ui.pack_srgb8(210, 166, 255, 255),
		comment     = ui.pack_srgb8(110, 121, 133, 255),
		function    = ui.pack_srgb8(255, 180, 84, 255),
		type_name   = ui.pack_srgb8(89, 194, 255, 255),
		operator    = ui.pack_srgb8(242, 150, 104, 255),
		punctuation = ui.pack_srgb8(138, 137, 134, 255),
		key         = ui.pack_srgb8(57, 186, 230, 255),
	}
	return th
}

// overlay_surface_style resolves a floating overlay's background color and
// physical blur radius from `theme.overlay`. Returns blur == 0 when the theme
// requests opaque overlays (`blur_radius <= 0` or `surface_alpha == 255`).
overlay_surface_style :: proc(ctx: ^ui.Context, theme: ^Theme, base_bg: ui.Packed_Color) -> (bg: ui.Packed_Color, blur: ui.Px) {
	if theme.overlay.blur_radius > 0 && theme.overlay.surface_alpha > 0 && theme.overlay.surface_alpha < 255 {
		return with_alpha(base_bg, theme.overlay.surface_alpha), ui.dp(ctx, theme.overlay.blur_radius)
	}
	return base_bg, 0
}

// overlay_surface_noise returns the frosted-glass grain amplitude from
// `theme.overlay.noise` when blur is active, else 0.
overlay_surface_noise :: proc(theme: ^Theme) -> f32 {
	if theme == nil || theme.overlay.blur_radius <= 0 || theme.overlay.surface_alpha == 0 || theme.overlay.surface_alpha == 255 {
		return 0
	}
	return clamp(theme.overlay.noise, 0, 1)
}

// apply_overlay_backdrop attaches a Backdrop_Blur effect to an open overlay
// container when `blur_px > 0` and `bg` has alpha < 255. Callers pass
// `o.bg = overlay_blur_active(bg, blur_px) ? 0 : bg` when opening the container.
overlay_blur_active :: proc(bg: ui.Packed_Color, blur_px: ui.Px) -> bool {
	return blur_px > 0 && (u32(bg) >> 24) < 255
}

apply_overlay_backdrop :: proc(ctx: ^ui.Context, node: i32, bg: ui.Packed_Color, blur_px: ui.Px, noise: f32 = 0) {
	if !overlay_blur_active(bg, blur_px) { return }
	ui.attach_effect(ctx, node, ui.effect_blur(blur_px, r.packed_srgb(u32(bg)), clamp(noise, 0, 1)))
}

// with_alpha replaces a packed color's alpha byte, keeping its rgb.
with_alpha :: proc(c: ui.Packed_Color, a: u8) -> ui.Packed_Color {
	return ui.Packed_Color((u32(c) & 0x00FFFFFF) | (u32(a) << 24))
}

// popup_shadow returns the shadow of a popup floating over content:
// soft dark, a little below, with physical lengths scaled for ctx.
popup_shadow :: proc(ctx: ^ui.Context, theme: ^Theme) -> (color: ui.Packed_Color, blur: ui.Px, dy: ui.Px) {
	return ui.pack_srgb8(0, 0, 0, 89), ui.dp(ctx, 12), ui.dp(ctx, 4)
}

// toggle_style_themed returns the themed toggle switch look (physical
// lengths scaled for ctx).
toggle_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Toggle_Style {
	c := theme.colors
	return Toggle_Style{
		track_w = ui.dp(ctx, 34),
		track_h = ui.dp(ctx, 18),
		thumb_d = ui.dp(ctx, 14),
		gap = ui.dp(ctx, theme.spacing.s),
		track_off = c.surface_raised,
		track_on = c.accent,
		track_border = c.border_raised,
		thumb_bg = c.on_surface,
		label_color = c.on_surface,
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.body),
		half_life_ms = 70,
	}
}

toggle_style_default :: proc(ctx: ^ui.Context) -> Toggle_Style {
	theme := current_theme_ptr(ctx)
	st := toggle_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.label_color, bg = &st.track_off, border = &st.track_border)
	return st
}

// editor_style_themed returns the themed editor look (physical lengths
// scaled for ctx).
editor_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Editor_Style {
	return Editor_Style{
		font = theme.fonts.mono,
		font_size = ui.dp(ctx, theme.text.field),
		plain_bg = theme.colors.field,
		text_color = theme.colors.on_surface,
		selection = theme.colors.selection,
		mark = with_alpha(theme.colors.warn, 89),
		selection_text = theme.colors.on_selection,
		tab_mark = with_alpha(theme.colors.on_surface_faint, 115),
		caret = theme.colors.accent,
		caret_w = ui.dp(ctx, 1.5),
		pad_x = ui.dp(ctx, theme.spacing.m),
		pad_y = ui.dp(ctx, theme.spacing.s),
	}
}

// editor_style_default resolves the editor look from the dedicated editor
// style scope (innermost first), the active theme scope, or theme_dark().
editor_style_default :: proc(ctx: ^ui.Context) -> Editor_Style {
	theme := current_theme_ptr(ctx)
	st := editor_style_themed(ctx, theme)
	apply_editor_style_scope(ctx, &st)
	return st
}

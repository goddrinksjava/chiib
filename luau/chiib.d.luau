-- Type definitions for chiib:luau (compatible with luau-lsp and Luau.Analysis).
--!strict

export type Sizing = {
	kind: "fixed" | "fill" | "fit" | "grow" | "pct",
	value: number?,
	min: number?,
	max: number?,
}

export type Inset = number | { l: number?, t: number?, r: number?, b: number? }
export type PackedColor = number
--- Widget keys are u64 hashes (numbers); string hashing remains a legacy convenience.
export type Key = number | string
export type AlignSelf = "inherit" | "start" | "center" | "end" | "stretch"
export type Justify = "start" | "center" | "end" | "between" | "around" | "evenly"
export type AlignContent = "start" | "center" | "end" | "between" | "around" | "evenly" | "stretch"
export type TextAlign = "start" | "center" | "end"
export type Layer = "base" | "raised" | "popover" | "modal" | "toast" | "tooltip" | "overlay"

export type TextSpan = {
	start: number?,
	["end"]: number?,
	color: PackedColor?,
	font: number?,
	font_size: number?,
	weight: number?,
	slant: ("upright" | "italic" | "oblique")?,
	underline: boolean?,
}

export type Options = {
	key: Key?,
	width: (Sizing | number)?,
	height: (Sizing | number)?,
	bg: PackedColor?,
	clip: (boolean | "none" | "local" | "bound")?,
	layer: Layer?,
	z: number?,
	--- Optional inset padding inside the box.
	pad: Inset?,
	gap: number?,
	gap_lines: number?,
	justify: Justify?,
	cross: AlignSelf?,
	align: AlignSelf?,
	align_content: AlignContent?,
	layout: ("overlay" | "flow_x" | "flow_y" | "wrap_x" | "wrap_y" | "absolute" | "custom" | "inline")?,
	shrink: number?,
	overlap: { lead: number?, trail: number? }?,
	sticky_top: number?,
	sticky_bottom: number?,
	sticky_top_set: boolean?,
	sticky_bottom_set: boolean?,
	--- Text content measured and rendered for this box.
	text: string?,
	wrap: ("word" | "char" | "none")?,
	max_lines: number?,
	ellipsize: boolean?,
	font: number?,
	font_size: number?,
	text_color: PackedColor?,
	underline: boolean?,
	inline_align: ("text_center" | "baseline" | "text_top" | "text_bottom" | "line_top" | "line_center" | "line_bottom")?,
	letter_spacing: number?,
	line_height: number?,
	text_align: (TextAlign | { x: TextAlign?, y: TextAlign? })?,
	hinting: ("default" | "off" | "on")?,
	weight: number?,
	slant: ("upright" | "italic" | "oblique")?,
	sel_text_color: PackedColor?,
	sel_color: PackedColor?,
	no_select: boolean?,
	text_sep: string?,
	has_text_sep: boolean?,
	spans: { TextSpan }?,
	wheel: (string | { string })?,
	clickable: boolean?,
	focusable: boolean?,
	drop_target: boolean?,
	hit: ("auto" | "stop" | "pass" | "ignore")?,
	fixed_pos: { x: number?, y: number? }?,
	radius: number?,
	radii4: { number }?,
	border: PackedColor?,
	border_w: number?,
	shadow: PackedColor?,
	shadow_blur: number?,
	shadow_dy: number?,
	shadow_dx: number?,
	rotation: number?,
	squish: number?,
	squish_at: ("center" | "topleft" | "topright" | "bottomleft" | "bottomright")?,
	float: { anchor: (string | number)?, at: string?, dx: number?, dy: number?, keep_inside: boolean?, viewport: boolean? }?,
	sem: { role: string?, label: string?, value: string?, states: (string | { string })?, description: string? }?,
}

export type ScrollOptions = {
	width: (Sizing | number)?,
	height: (Sizing | number)?,
}

export type TextRole = "title" | "body" | "small" | "caption" | "field"

export type TextOptions = {
	size: number?,
	color: PackedColor?,
	weight: number?,
	role: TextRole?,
	key: Key?,
	width: (Sizing | number)?,
	height: (Sizing | number)?,
	wrap: ("word" | "char" | "none")?,
	max_lines: number?,
	ellipsize: boolean?,
	text_align: (TextAlign | { x: TextAlign?, y: TextAlign? })?,
}

export type BadgeTone = "neutral" | "accent" | "ok" | "warn" | "error" | "info"
export type ButtonVariant = "default" | "primary" | "secondary" | "ghost" | "danger"
export type ToastTone = "info" | "ok" | "warn" | "error"
export type TabVariant = "underline" | "segmented"
export type TextSlant = "upright" | "italic" | "oblique"

export type StyleOverrides = {
	font: number?,
	font_size: number?,
	text_color: PackedColor?,
	weight: number?,
	slant: TextSlant?,
	letter_spacing: number?,
	line_height: number?,
	hinting: ("default" | "off" | "on")?,
	selection_color: PackedColor?,
	selection_text_color: PackedColor?,
	background: PackedColor?,
	border: PackedColor?,
	border_w: number?,
	radius: number?,
	caret_color: PackedColor?,
}

export type ThemePreset =
	"dark" | "light" | "catppuccin_mocha" | "catppuccin_latte" |
	"one_dark" | "one_light" | "gruvbox_dark" | "gruvbox_light" | "ayu_dark"

export type Theme = {
	colors: { [string]: any }?,
	syntax: { [string]: any }?,
	fonts: { body: number?, mono: number? }?,
	--- Text size scale in logical px.
	text: { [string]: number }?,
	shapes: { [string]: number }?,
	spacing: { [string]: number }?,
	titlebar: { height: number?, button_side: ("right" | "left")?, buttons: { string }? }?,
	overlay: { blur_radius: number?, surface_alpha: number? }?,
	preset: (ThemePreset | "material3_dark" | "material3_light" | "m3_dark" | "m3_light")?,
	accent: PackedColor?,
}

declare ui: {
	--- Declares a vertical flow container; the optional callback runs inside its scope.
	column: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares a horizontal flow container; the optional callback runs inside its scope.
	row: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares a stacked container whose children share the content box.
	overlay: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares an absolutely-positioned container (use `fixed_pos` on children).
	absolute: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares a wrapping horizontal flow container.
	wrap_row: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares a wrapping vertical flow container.
	wrap_column: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Declares an inline-flow container for text and atomic inline items.
	inline: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	--- Opens a vertical flow container; close with ui.close.
	open_column: (opts: Options?) -> (),
	--- Opens a horizontal flow container; close with ui.close.
	open_row: (opts: Options?) -> (),
	--- Opens a stacked overlay container; close with ui.close.
	open_overlay: (opts: Options?) -> (),
	--- Opens an absolutely-positioned container; close with ui.close.
	open_absolute: (opts: Options?) -> (),
	--- Opens a wrapping horizontal container; close with ui.close.
	open_wrap_row: (opts: Options?) -> (),
	--- Opens a wrapping vertical container; close with ui.close.
	open_wrap_column: (opts: Options?) -> (),
	--- Opens an inline-flow container; close with ui.close.
	open_inline: (opts: Options?) -> (),
	--- Closes the innermost open container.
	close: () -> (),
	--- Declares a leaf box (never pushed/popped).
	box: (opts: Options?) -> (),
	--- Declares a plain text label box.
	label: (text: string, opts: Options?) -> (),
	--- Declares a flexible spacer box.
	spacer: (weight: number?) -> (),
	--- Declares a scrollable container around the callback body.
	scroll: ((key: Key, body: () -> ()) -> ()) & ((key: Key, opts: ScrollOptions, body: () -> ()) -> ()),
	--- Declares a virtualized vertical list; render_item receives 1-based indices.
	vlist: (key: Key, count: number, est_item_h_dp: number, render_item: (index: number) -> (), opts: Options?) -> (),
	--- Declares a virtualized grid; render_item receives 1-based indices.
	vgrid: (key: Key, count: number, cols: number, cell_h_dp: number, render_item: (index: number) -> (), opts: Options?) -> (),
	--- Declares an image box resolved through the host image resolver.
	image: (key: Key, src: string, opts: Options?) -> (),
	--- Prefixes widget keys declared inside the callback scope.
	key_scope: (name: string, body: () -> ()) -> (),
	--- Multiplies opacity for widgets declared inside the callback scope.
	alpha_scope: (alpha: number, body: () -> ()) -> (),
	--- Disables input and dims widgets inside the callback scope.
	disabled_scope: (disabled: boolean, body: () -> ()) -> (),
	--- Suppresses input channels (default all) for the callback scope.
	inert_scope: (on: boolean, channels_or_body: any, body: (() -> ())?) -> (),
	--- Groups labels into a selection group for callback scope.
	selection_group_scope: (group: number, body: (() -> ())?) -> (),
	--- Declares a browser-style selectable text area scoped to opts.key.
	selection_area_scope: ((opts: Options, body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()),
	--- Returns the current selection text and whether a selection exists.
	selection_text: () -> (string, boolean),
	--- Clears all selections.
	selection_clear: () -> (),
	--- Selects all text in a selection area identified by `area_key`.
	select_all: (area_key: Key) -> (),
	--- Sets the selection anchor/focus points inside a selection area.
	area_select: (area_key: Key, anchor: { key: (string | number), byte: number }, focus: { key: (string | number), byte: number }) -> (),
	--- Sets the selection byte range (`lo..hi`) on a text box.
	text_set_selection: (key: Key, lo: number, hi: number) -> (),
	--- Creates a fixed-size sizing constraint in dp.
	fixed: (dp: number) -> Sizing,
	--- Creates a fill-parent sizing constraint with optional weight.
	fill: (weight: number?) -> Sizing,
	--- Creates a content-sized constraint.
	fit: () -> Sizing,
	--- Creates a grow-to-fill constraint with optional weight.
	grow: (weight: number?) -> Sizing,
	--- Creates a percentage sizing constraint (0..1).
	pct: (fraction: number) -> Sizing,
	--- Optional inset padding inside the box.
	pad: (dp: number) -> Inset,
	--- Creates an inset with horizontal/vertical dp padding.
	pad_xy: (x: number, y: number) -> Inset,
	--- Packs 8-bit RGB channels into a color.
	rgb: (r: number, g: number, b: number) -> PackedColor,
	--- Packs 8-bit RGB + alpha channels into a color.
	rgba: (r: number, g: number, b: number, a: number) -> PackedColor,
	--- Packs a 0xRRGGBB hex color with optional alpha.
	hex: (rgb24: number, a: number?) -> PackedColor,
	--- Returns the current frame timestamp in milliseconds.
	now_ms: () -> number,
	--- Returns the current display scale factor.
	scale: () -> number,
	--- Returns the available logical width/height in dp.
	avail: () -> (number, number),
	--- Hashes a name into a widget key u64 (number) in the current key scope.
	key: (name: string) -> number,
	--- Derives a widget key from an explicit parent key base and name.
	key_from: (base: number, name: string) -> number,
	--- Smoothly animates a scalar toward `target` keyed by `key` (dp/half-life ms).
	anim: (key: (string | number), target: number, half_life_ms: number?, eps: number?) -> number,
	--- Animates from an explicit starting value toward `target`; returns the current value.
	anim_from: (key: (string | number), from: number, target: number, half_life_ms: number?, eps: number?) -> number,
	--- Schedules a frame wake at an absolute timestamp in milliseconds.
	wake: (at_ms: number) -> (),
	--- Schedules a frame wake after a delay in milliseconds.
	wake_after: (delay_ms: number) -> (),
	--- Requests another frame immediately.
	wake_next_frame: () -> (),
	--- Returns the frame delta time in milliseconds.
	dt_ms: () -> number,
	--- Copies text to the clipboard.
	clipboard_set: (text: string) -> (),
	--- Returns clipboard text and whether text was available.
	clipboard_get: () -> (string, boolean),
}

declare wdg: {
	--- Declares a button and returns true when clicked or activated.
	button: (key: Key, label: string, variant: ButtonVariant?, style: { [string]: any }?) -> boolean,
	--- Draws a named Lucide icon.
	icon: (name: string, size_dp: number?, color: PackedColor?) -> (),
	--- Declares an icon button; returns true when clicked.
	icon_button: (key: Key, icon_name: string, active_or_opts: (boolean | { [string]: any })?, opts: { [string]: any }?) -> boolean,
	--- Declares a checkbox; returns (value, changed).
	checkbox: (key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	--- Declares a toggle switch; returns (value, changed).
	toggle: ((key: Key, value: boolean) -> (boolean, boolean)) & ((key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean)),
	--- Declares a radio button; returns true when clicked.
	radio: (key: Key, label: string, selected: boolean, style: { [string]: any }?) -> boolean,
	--- Declares a toggle chip; returns true when clicked.
	chip: (key: Key, label: string, active: boolean, style: { [string]: any }?) -> boolean,
	--- Declares a slider; returns (value, changed).
	slider: (key: Key, value: number, min: number, max: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Declares a numeric input; returns (value, changed).
	number_input: (key: Key, value: number, opts: { [string]: any }?) -> (number, boolean),
	--- Declares a text input; returns (text, changed, committed).
	text_input: (key: Key, value: string, placeholder_or_opts: (string | { [string]: any })?) -> (string, boolean, boolean),
	--- Text size scale in logical px.
	text: (content: string, opts: (TextRole | { [string]: any })?) -> (),
	--- Declares a themed title text label.
	text_title: (content: string, opts: { [string]: any }?) -> (),
	--- Declares a themed body text label.
	text_body: (content: string, opts: { [string]: any }?) -> (),
	--- Declares a themed small text label.
	text_small: (content: string, opts: { [string]: any }?) -> (),
	--- Declares a themed caption text label.
	text_caption: (content: string, opts: { [string]: any }?) -> (),
	--- Declares a themed field text label.
	text_field: (content: string, opts: { [string]: any }?) -> (),
	--- Declares a compact status or count badge pill.
	badge: (content: string, tone_or_style: (BadgeTone | { [string]: any })?, style: { [string]: any }?) -> (),
	--- Draws a keyboard shortcut hint.
	kbd: (shortcut: string, style: { [string]: any }?) -> (),
	--- Declares a key/value settings row.
	kv_row: (key: Key, label: string, value: string, opts: { [string]: any }?) -> (),
	--- Declares a horizontal or vertical divider.
	divider: (vertical: boolean?, style: { [string]: any }?) -> (),
	--- Draws a progress bar at fraction 0..1.
	progress: ((fraction: number, style: { [string]: any }?) -> ()) & ((key: Key, fraction: number, style: { [string]: any }?) -> ()),
	--- Draws an animated spinner.
	spinner: (key: Key, size_dp: number?, style: { [string]: any }?) -> (),
	--- Declares a selectable list row; returns true when left-clicked.
	list_row: (key: Key, title_or_opts: (string | { [string]: any }), selected: boolean?, subtitle: string?) -> boolean,
	--- Declares a segmented button row; returns (selected 1-based, changed).
	segmented: (key: Key, items: { any }, selected: number, style: { [string]: any }?) -> (number, boolean),
	--- Declares a tab bar; returns (active 1-based, changed).
	tabs: (key: Key, items: { any }, active: number, variant: (TabVariant | { [string]: any })?, style: { [string]: any }?) -> (number, boolean),
	--- Declares a searchable combobox; returns (selected 1-based, changed).
	combo: (key: Key, options: { any }, selected: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Draws a sparkline chart from a numeric array.
	sparkline: (key: Key, values: { number }, opts: { [string]: any }?) -> (),
	--- Declares a card container around the callback body.
	card: ((body: () -> ()) -> ()) & ((key_or_style: any, body_or_style: any?) -> ()),
	--- Declares a toolbar container around the callback body.
	toolbar: ((body: () -> ()) -> ()) & ((key_or_style: any, body_or_style: any?) -> ()),
	--- Declares a status bar container around the callback body.
	status_bar: ((body: () -> ()) -> ()) & ((key_or_style: any, body_or_style: any?) -> ()),
	--- Declares a mobile-friendly bottom navigation bar; returns (active 1-based, changed).
	bottom_nav: (key: Key, items: { any }, active: number, safe_bottom_dp_or_style: any?, style: { [string]: any }?) -> (number, boolean),
	--- Draws a clickable breadcrumb trail; returns the clicked segment (1-based) or 0.
	breadcrumb: (key: Key, crumbs: { string }, style: { [string]: any }?) -> number,
	--- Declares a status banner; returns true when dismissed.
	banner: (key: Key, text: string, tone: ToastTone?, dismissible_or_style: any?, style: { [string]: any }?) -> boolean,
	--- Declares a collapsible section; returns current open state.
	collapsible: (key: Key, title: string, open: boolean, body: () -> (), style: { [string]: any }?) -> boolean,
	--- Declares a modal dialog; returns (open, dismissed).
	modal: (key: Key, open: boolean, body_or_style: any, style_or_body: any?) -> (boolean, boolean),
	--- Queues a toast notification.
	toast_push: (title: string, body: string?, tone: ToastTone?, ttl_ms: number?) -> (),
	--- Draws active toast notifications; returns the toast count.
	toasts: (key: Key?, style: { [string]: any }?) -> number,
	--- Dismisses a toast notification by id.
	toast_dismiss: (id: number) -> (),
	--- Draws a settings row label with an optional subtitle.
	settings_row_label: (title: string, subtitle: string?) -> (),
	--- Shows a tooltip anchored to another widget; returns true when visible.
	tooltip: (key: Key, anchor_key: Key, text: string, opts: { [string]: any }?) -> boolean,
	--- Declares an anchored popup menu; returns (status, chosen 1-based index).
	menu: (key: Key, anchor_key: Key, items: { any }, opts: { [string]: any }?) -> ("open" | "chosen" | "dismissed", number),
	--- Declares a multi-selection dropdown; returns (selected labels, changed).
	multi_select: (key: Key, options: { any }, selected: { string }, opts: { [string]: any }?) -> ({ string }, boolean),
	--- Declares a resizable split pane with primary and secondary callbacks.
	split_pane: (key: Key, axis: ("horizontal" | "vertical"), opts_or_primary: any, primary_or_secondary: any, secondary: (() -> ())?) -> (),
	--- Renders a virtualized tree; returns (selected_id, toggled_id, hovered_id).
	tree: (key: Key, nodes: { any }, style: { [string]: any }?) -> (number, number, number),
	--- Opens a collapsible tree branch; returns (open, show_children, clicked).
	tree_branch_begin: (key: Key, label: string, depth: number, open: boolean, selected_or_badge: any?, badge_or_style: any?, style: { [string]: any }?) -> (boolean, boolean, boolean),
	--- Closes a tree branch opened with `tree_branch_begin`.
	tree_branch_end: () -> (),
	--- Declares a tree leaf row; returns true when clicked.
	tree_leaf: (key: Key, label: string, depth: number, selected_or_trailing: any?, trailing_or_style: any?, style: { [string]: any }?) -> boolean,
	--- Declares a virtualized sortable table; returns (sort column 1-based, descending, activated row 1-based).
	table: (key: Key, columns: { any }, row_count: number, render_cell: ((row: number, col: number) -> ()), style: { [string]: any }?) -> (number, boolean, number),
	--- Draws a grouped bar chart.
	bar_chart: (key: Key, categories: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Draws a multi-series line chart.
	line_plot: (key: Key, series: { any }, opts: { [string]: any }?, style: { [string]: any }?) -> (),
	--- Draws a radar chart.
	radar_chart: (key: Key, axes: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Draws a donut chart.
	donut_chart: (key: Key, slices: { any }, opts: { [string]: any }?) -> (),
	--- Draws a multi-arc ring gauge with optional center title and subtitle.
	ring_gauge: (key: Key, arcs: { any }, center_title_or_style: any?, center_sub: string?, style: { [string]: any }?) -> (),
	--- Declares a splitter sash; returns (offset, changed, started, ended, hovering).
	sash: (key: Key, opts: { [string]: any }?) -> (boolean, number, boolean, boolean, boolean),
	--- Applies style overrides to widgets declared inside the callback scope.
	style_scope: (overrides_or_body: any, body: (() -> ())?) -> (),
	--- Applies a text font override (font id or "body"/"mono") to the callback scope.
	text_font_scope: (font: (number | "body" | "mono"), body: () -> ()) -> (),
	--- Applies a text size override in dp to the callback scope.
	text_size_scope: (size_dp: number, body: () -> ()) -> (),
	--- Applies a text color override to the callback scope.
	text_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies a font weight override to the callback scope.
	text_weight_scope: (weight: number, body: () -> ()) -> (),
	--- Applies a font slant override to the callback scope.
	text_slant_scope: (slant: TextSlant, body: () -> ()) -> (),
	--- Applies a line height override in dp to the callback scope.
	line_height_scope: (height_dp: number, body: () -> ()) -> (),
	--- Applies a letter spacing override in dp to the callback scope.
	letter_spacing_scope: (spacing: number, body: () -> ()) -> (),
	--- Applies a glyph hinting mode override to the callback scope.
	hinting_scope: (mode: ("default" | "off" | "on"), body: () -> ()) -> (),
	--- Applies a selection band color override to the callback scope.
	selection_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies a selected text color override to the callback scope.
	selection_text_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies a background color override to the callback scope.
	background_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies a border color override to the callback scope.
	border_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies a border width override in dp to the callback scope.
	border_width_scope: (width_dp: number, body: () -> ()) -> (),
	--- Applies a corner radius override in dp to the callback scope.
	radius_scope: (radius_dp: number, body: () -> ()) -> (),
	--- Applies a caret color override to the callback scope.
	caret_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Applies editor style overrides to the callback scope.
	editor_style_scope: (style: { [string]: any }, body: () -> ()) -> (),
	--- Applies a named or custom theme for the callback scope.
	theme_scope: (theme: (ThemePreset | "material3_dark" | "material3_light" | Theme), overrides_or_body: any?, body: (() -> ())?) -> (),
	--- Returns the active theme token table (colors/syntax/text/shapes/spacing/...).
	current_theme: () -> Theme,
}

declare mobile: {
	--- Wraps content in the current OS safe-area insets.
	safe_area: ((body: () -> ()) -> ()) & ((opts: { edges: (string | { string })?, key: Key?, bg: PackedColor? }, body: () -> ()) -> ()),
	--- Applies Material 3 dark/light with optional accent seed or a named/custom theme for the callback scope.
	theme_scope: (theme_or_mode: (ThemePreset | "material3_dark" | "material3_light" | Theme), accent_overrides_or_body: any?, body: (() -> ())?) -> (),
	--- Declares a mobile top app bar; returns (back, action 1-based).
	top_bar: (key: Key, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, actions: { string }?, bg: PackedColor? }?) -> (boolean, number),
	--- Declares a mobile bottom navigation bar; returns (active 1-based, changed).
	bottom_bar: (key: Key, items: { any }, active: number) -> (number, boolean),
	--- Declares a mobile navigation rail; returns (active 1-based, changed).
	nav_rail: (key: Key, items: { any }, active: number) -> (number, boolean),
	--- Steps mobile predictive-back handling; returns (route, depth, can_pop).
	nav_step: () -> (string, number, boolean),
	--- Pushes a route onto the mobile navigation stack.
	nav_push: (route: string) -> boolean,
	--- Pops the top route from the mobile navigation stack.
	nav_pop: () -> boolean,
	--- Declares a mobile floating action button; returns true when clicked.
	fab: (key: Key, opts: { icon: string?, label: string?, bg: PackedColor?, fg: PackedColor? }?) -> boolean,
	--- Declares a Material list tile; returns true when clicked.
	list_tile: (key: Key, opts: { title: string, subtitle: string?, leading_badge: string?, trailing_text: string?, selected: boolean?, show_divider: boolean? }) -> boolean,
	--- Declares a mobile search bar; returns (text, changed, submitted).
	search_bar: (key: Key, placeholder: string, value: string?) -> (string, boolean, boolean),
	--- Declares a filter chip; returns true when clicked.
	filter_chip: (key: Key, label: string, selected: boolean) -> boolean,
	--- Declares a segmented button row; returns (selected 1-based, changed).
	segmented: (key: Key, labels: { string }, selected: number) -> (number, boolean),
	--- Declares a wheel-style picker; returns (selected 1-based, changed).
	picker: (key: Key, options: { string }, selected: number, visible_rows: number?) -> (number, boolean),
	--- Declares a mobile dialog; returns open state.
	dialog: (key: Key, open: boolean, title: string, body: () -> (), width_dp: number?) -> boolean,
	--- Declares a modal bottom sheet; returns (open, dismissed).
	bottom_sheet: (key: Key, open: boolean, body: () -> ()) -> (boolean, boolean),
	--- Declares a mobile action sheet; returns (open, chosen 1-based, picked).
	action_sheet: (key: Key, open: boolean, title: string, items: { any }) -> (boolean, number, boolean),
	--- Declares an alert dialog; returns (open, outcome).
	alert_dialog: (key: Key, open: boolean, title: string, message: string, confirm: string?, cancel: string?, destructive: boolean?) -> (boolean, "none" | "confirmed" | "cancelled"),
	--- Declares a swipeable row; returns (row_clicked, action_clicked).
	swipe_row: (key: Key, title: string, action_label: string, subtitle: string?) -> (boolean, boolean),
	--- Wraps content in pull-to-refresh; returns true when triggered.
	pull_to_refresh: (key: Key, refreshing: boolean, body: () -> ()) -> boolean,
	--- Queues a snackbar message.
	snackbar_show: (message: string, action_label: string?, ttl_ms: number?) -> (),
	--- Draws the active snackbar; returns true when its action is clicked.
	snackbar: (key: Key?, bottom_offset_dp: number?) -> boolean,
}

export type PluginErrorKind =
	"none" | "unknown_channel" | "unknown_method" | "policy_denied" |
	"permission_denied" | "unsupported_platform" | "invalid_args" | "failed"

export type PermissionStatus = "granted" | "denied" | "permanently_denied" | "restricted" | "unsupported"

export type DeviceInfo = {
	platform: string,
	os_version: string,
	model: string,
	app_version: string,
	arch: string,
	network: "unknown" | "none" | "wifi" | "cellular" | "ethernet",
	battery_pct: number,
	charging: boolean,
	dark_mode: boolean,
}

-- Standard channels registered by `chiib:capabilities` (`capabilities.register_all`):
--   clipboard:      get_text(), set_text(text)
--   launcher:       open_url(url)
--   share:          text({ text, title? })
--   android.intent: start_activity({ action?, uri?, package?, component?, mime_type? })
--   device:         info() -> DeviceInfo
--   secure_storage: get({ namespace?, key }), set({ namespace?, key, value }), delete({ namespace?, key })
--   file_picker:    open({ multiple? }), save({ suggested_name? })
--   ws:             connect(url) -> id, send({ id, text }), recv({ id }), close({ id })
--   permissions:    check(perm) -> PermissionStatus, request(perm) -> PermissionStatus, android_name(perm) -> string
--   haptics:        impact("light"|"medium"|"heavy"|"selection"|"success"|"warning"|"error"), vibrate(ms)
--   notifications:  show({ id?, title, body, channel_id?, delay_ms? }), cancel(id)
--   biometrics:     can_authenticate() -> boolean, authenticate(reason) -> boolean
--   media:          play_audio(uri), stop_audio()
--   camera:         pick_photo({ capture? }) -> path
--   location:       get_current() -> { latitude, longitude, accuracy_m, altitude_m }
--   lan:            tcp_probe({ host, port }) -> boolean

--- Module loader for relative (`./`, `../`), root-relative, or `@namespace:path`
--- modules inside the current sandbox/namespace.
declare require: (path: string) -> any

declare plugin: {
	--- Calls a method on a capability channel under the sandbox policy.
	call: (channel: string, method: string, args: any?) -> (any, string?, PluginErrorKind?),
	--- Checks whether a capability channel/method is registered.
	has: (channel: string, method: string?) -> boolean,
}

declare json: {
	--- Encodes a Lua value to JSON.
	encode: (value: any) -> (string?, string?),
	--- Decodes JSON text into a Lua value.
	decode: (text: string) -> (any, string?),
}

export type HttpResponse = {
	status: number,
	ok: boolean,
	body: string,
}

export type HttpRequestOptions = {
	method: string?,
	url: string,
	headers: { [string]: string }?,
	body: string?,
}

declare http: {
	--- Performs an HTTP request (synchronous inside coroutines or callback-based).
	request: (opts: HttpRequestOptions, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	--- Performs an HTTP GET request.
	get: (url: string, opts_or_cb: any?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	--- Performs an HTTP POST request.
	post: (url: string, body: string, opts_or_cb: any?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
}

declare task: {
	--- Schedules a callback after a delay in milliseconds (state is preserved across reloads).
	delay: <T>(ms: number, fn: (state: T) -> ()) -> (),
	--- Runs a coroutine for yielding HTTP/task calls.
	spawn: (fn: (...any) -> (), ...any) -> thread,
}

--- Schema<T> carries its state type in a phantom field (`_value`) used only by
--- static analysis; runtime schema tables do not contain `_value`.
export type Schema<T = any> = { _kind: string, _value: T }

declare chiib: {
	--- Current host platform name.
	platform: "linux" | "android" | "macos" | "windows" | "unknown",
	--- Writes a log line to the runtime log callback/inspector.
	log: (message: string) -> (),
	--- Calls a host-registered Odin procedure by name.
	call: (proc_name: string, ...any) -> any,
	--- Typed state schema constructors for `chiib.schema.default`.
	schema: {
		--- Creates a number schema with an optional default.
		number: (default: number?) -> Schema<number>,
		--- Creates a string schema with an optional default.
		string: (default: string?) -> Schema<string>,
		--- Creates a boolean schema with an optional default.
		boolean: (default: boolean?) -> Schema<boolean>,
		--- Makes a schema nullable with an optional default (nil).
		nullable: <T>(inner: Schema<T>, default: T?) -> Schema<T?>,
		--- Creates an array schema with an optional default.
		array: <T>(elem: Schema<T>, default: { T }?) -> Schema<{ T }>,
		--- Creates an object schema from field schemas.
		object: (fields: { [string]: Schema<any> }) -> Schema<any>,
		--- Creates a union schema from alternative schemas.
		union: (
			<T>(Schema<T>) -> Schema<T>
		) & (
			<A, B>(Schema<A>, Schema<B>) -> Schema<A | B>
		) & (
			<A, B, C>(Schema<A>, Schema<B>, Schema<C>) -> Schema<A | B | C>
		) & (
			<A, B, C, D>(Schema<A>, Schema<B>, Schema<C>, Schema<D>) -> Schema<A | B | C | D>
		) & (
			(...Schema<any>) -> Schema<any>
		),
		--- Fills defaults from a schema into a value.
		default: <T>(schema: Schema<T>) -> T,
		--- Migrates an old value through a schema's defaults.
		migrate: <T>(schema: Schema<T>, old_value: any) -> T,
		--- Merges missing schema defaults into a value.
		merge_defaults: <T>(old_value: any, defaults: T) -> T,
	},
}

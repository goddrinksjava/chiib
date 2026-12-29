-- Type definitions for chiib:luau (compatible with luau-lsp and Luau.Analysis).
--!strict

export type Sizing = {
	kind: "fixed" | "fill" | "fit" | "grow" | "pct",
	value: number?,
	min: number?,
	max: number?,
}

export type Inset = { l: number?, t: number?, r: number?, b: number? }
export type PackedColor = number
--- Widget keys are u64 hashes created with ui.key(...) / ui.key_from(...).
export type Key = number
export type AlignSelf = "inherit" | "start" | "center" | "end" | "stretch"
export type Justify = "start" | "center" | "end" | "between" | "around" | "evenly"
export type AlignContent = "start" | "center" | "end" | "between" | "around" | "evenly" | "stretch"
export type TextAlign = "start" | "center" | "end"
export type Align2 = { x: TextAlign?, y: TextAlign? }
export type WheelDir = "up" | "down" | "left" | "right"
export type SemState = "focused" | "disabled" | "checked" | "expanded" | "selected" | "modal" | "read_only"
export type InputChannel = "pointer" | "keyboard" | "wheel"
export type SafeEdge = "left" | "top" | "right" | "bottom"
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
	clip: ("none" | "local" | "bound")?,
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
	text_align: Align2?,
	hinting: ("default" | "off" | "on")?,
	weight: number?,
	slant: ("upright" | "italic" | "oblique")?,
	sel_text_color: PackedColor?,
	sel_color: PackedColor?,
	no_select: boolean?,
	text_sep: string?,
	has_text_sep: boolean?,
	spans: { TextSpan }?,
	wheel: { WheelDir }?,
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
	float: { anchor: Key?, at: string?, dx: number?, dy: number?, keep_inside: boolean?, viewport: boolean? }?,
	sem: { role: string?, label: string?, value: string?, states: { SemState }?, description: string? }?,
}

export type ScrollOptions = {
	width: (Sizing | number)?,
	height: (Sizing | number)?,
}

export type TextRole = "title" | "body" | "small" | "caption" | "field"
export type TextSlant = "upright" | "italic" | "oblique"

export type TextOptions = {
	key: Key?,
	width: (Sizing | number)?,
	height: (Sizing | number)?,
	wrap: ("word" | "char" | "none")?,
	max_lines: number?,
	ellipsize: boolean?,
	text_align: Align2?,
	underline: boolean?,
	spans: { TextSpan }?,
	no_select: boolean?,
	hit: ("auto" | "stop" | "pass" | "ignore")?,
	sem: { role: string?, label: string?, value: string?, states: { SemState }?, description: string? }?,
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
}

export type IconButtonOpts = {
	active: boolean?,
	accent: PackedColor?,
	disabled: boolean?,
	size: number?,
	icon_pad: number?,
}

export type TextFilterFn = (old_text: string, proposed: string) -> boolean | string

export type TextInputOpts = {
	no_esc_unfocus: boolean?,
	password: boolean?,
	placeholder: string?,
	max_len: number?,
	on_filter: TextFilterFn?,
	slot_gap: number?,
}

export type ListRowOpts = {
	title: string,
	subtitle: string?,
	trailing_text: string?,
	selected: boolean?,
	disabled: boolean?,
}

export type TabItem = {
	label: string,
	badge: string?,
	disabled: boolean?,
}

export type SegmentedItem = {
	label: string,
	dot_color: PackedColor?,
	count: number?,
}

export type ComboOption = {
	label: string,
	detail: string?,
	keywords: { string }?,
}

export type MenuItem = {
	label: string,
	enabled: boolean?,
	selected: boolean?,
}

export type MultiSelectOption = {
	label: string,
	color: PackedColor?,
}

export type MultiSelectOpts = {
	all_label: string?,
	placeholder: string?,
	searchable: boolean?,
	max_height: number?,
	popup_width: number?,
}

export type SplitPaneOpts = {
	bar_w: number?,
	grab: number?,
	bg: PackedColor?,
	hot_bg: PackedColor?,
	half_life_ms: number?,
	min_a: number?,
	min_b: number?,
	open: boolean?,
	ratio: number?,
}

export type TableColumn = {
	title: string,
	width: number?,
	weight: number?,
	min_w: number?,
	align: TextAlign?,
	sortable: boolean?,
	resizable: boolean?,
}

export type TopBarAction = {
	icon: string,
}

export type BottomNavItem = {
	label: string,
	icon: string?,
	badge: number?,
}

export type MobileActionItem = {
	label: string,
	destructive: boolean?,
}

export type SafeAreaOpts = {
	edges: { SafeEdge }?,
	key: Key?,
	bg: PackedColor?,
}

export type BadgeTone = "neutral" | "accent" | "ok" | "warn" | "error" | "info"
export type ButtonVariant = "default" | "primary" | "secondary" | "ghost" | "danger"
export type ToastTone = "info" | "ok" | "warn" | "error"
export type TabVariant = "underline" | "segmented"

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

export type ThemeColors = {
	background: PackedColor,
	surface: PackedColor,
	surface_raised: PackedColor,
	surface_hover: PackedColor,
	surface_selected: PackedColor,
	field: PackedColor,
	on_surface: PackedColor,
	on_surface_dim: PackedColor,
	on_surface_faint: PackedColor,
	accent: PackedColor,
	on_accent: PackedColor,
	selection: PackedColor,
	on_selection: PackedColor,
	border: PackedColor,
	border_raised: PackedColor,
	border_hover: PackedColor,
	error: PackedColor,
	ok: PackedColor,
	warn: PackedColor,
	info: PackedColor,
	chart_palette: { PackedColor },
}

export type ThemeSyntax = {
	keyword: PackedColor,
	["string"]: PackedColor,
	number: PackedColor,
	constant: PackedColor,
	comment: PackedColor,
	["function"]: PackedColor,
	type_name: PackedColor,
	operator: PackedColor,
	punctuation: PackedColor,
	key: PackedColor,
}

export type ThemeFonts = {
	body: number,
	mono: number,
}

export type ThemeTextScale = {
	title: number,
	field: number,
	body: number,
	small: number,
	caption: number,
}

export type ThemeShapes = {
	radius_s: number,
	radius_m: number,
	radius_l: number,
	border_w: number,
	input_clip_inset: number,
}

export type ThemeSpacing = {
	xs: number,
	s: number,
	m: number,
	l: number,
}

export type ThemeTitlebar = {
	height: number,
	button_side: "right" | "left",
	buttons: { "minimize" | "maximize" | "close" }?,
}

export type ThemeOverlay = {
	blur_radius: number,
	surface_alpha: number,
}

export type Theme = {
	colors: ThemeColors,
	syntax: ThemeSyntax,
	fonts: ThemeFonts,
	--- Text size scale in logical px.
	text: ThemeTextScale,
	shapes: ThemeShapes,
	spacing: ThemeSpacing,
	titlebar: ThemeTitlebar,
	overlay: ThemeOverlay,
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
	inert_scope: ((on: boolean, body: () -> ()) -> ()) & ((on: boolean, channels: { InputChannel }, body: () -> ()) -> ()),
	--- Groups labels into a selection group for callback scope.
	selection_group_scope: (group: number, body: () -> ()) -> (),
	--- Declares a browser-style selectable text area scoped to opts.key.
	selection_area_scope: ((opts: Options, body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()),
	--- Returns the current selection text and whether a selection exists.
	selection_text: () -> (string, boolean),
	--- Clears all selections.
	selection_clear: () -> (),
	--- Selects all text in a selection area identified by `area_key`.
	select_all: (area_key: Key) -> (),
	--- Sets the selection anchor/focus points inside a selection area.
	area_select: (area_key: Key, anchor: { key: Key, byte: number }, focus: { key: Key, byte: number }) -> (),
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
	anim: (key: Key, target: number, half_life_ms: number?, eps: number?) -> number,
	--- Animates from an explicit starting value toward `target`; returns the current value.
	anim_from: (key: Key, from: number, target: number, half_life_ms: number?, eps: number?) -> number,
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
	icon_button: (key: Key, icon_name: string, opts: IconButtonOpts?) -> boolean,
	--- Declares a checkbox; returns (value, changed).
	checkbox: (key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	--- Declares a toggle switch; returns (value, changed).
	toggle: (key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	--- Declares a radio button; returns true when clicked.
	radio: (key: Key, label: string, selected: boolean, style: { [string]: any }?) -> boolean,
	--- Declares a toggle chip; returns true when clicked.
	chip: (key: Key, label: string, active: boolean, style: { [string]: any }?) -> boolean,
	--- Declares a slider; returns (value, changed).
	slider: (key: Key, value: number, min: number, max: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Declares a numeric input; returns (value, changed).
	number_input: (key: Key, value: number, opts: { [string]: any }?) -> (number, boolean),
	--- Declares a text input; returns (text, changed, committed).
	text_input: (key: Key, value: string, opts: TextInputOpts?) -> (string, boolean, boolean),
	--- Built-in text filter accepting ASCII digits only.
	filter_digits: (old_text: string, proposed: string) -> boolean,
	--- Built-in text filter accepting optional leading '-' and ASCII digits.
	filter_int: (old_text: string, proposed: string) -> boolean,
	--- Built-in text filter accepting decimals with optional max fractional digits.
	filter_decimal: (old_text: string, proposed: string, max_decimals: number?) -> boolean,
	--- Built-in text filter transforming ASCII lowercase letters to uppercase.
	filter_uppercase: (old_text: string, proposed: string) -> string,
	--- Declares a themed text label with an optional role and TextOptions.
	text: (content: string, role: TextRole?, opts: TextOptions?) -> (),
	--- Declares a themed title text label.
	text_title: (content: string, opts: TextOptions?) -> (),
	--- Declares a themed body text label.
	text_body: (content: string, opts: TextOptions?) -> (),
	--- Declares a themed small text label.
	text_small: (content: string, opts: TextOptions?) -> (),
	--- Declares a themed caption text label.
	text_caption: (content: string, opts: TextOptions?) -> (),
	--- Declares a themed field text label.
	text_field: (content: string, opts: TextOptions?) -> (),
	--- Declares a compact status or count badge pill.
	badge: (content: string, tone: BadgeTone?, style: { [string]: any }?) -> (),
	--- Draws a keyboard shortcut hint.
	kbd: (shortcut: string, style: { [string]: any }?) -> (),
	--- Declares a key/value settings row.
	kv_row: (key: Key, label: string, value: string, opts: { [string]: any }?) -> (),
	--- Declares a horizontal or vertical divider.
	divider: (vertical: boolean?, style: { [string]: any }?) -> (),
	--- Draws a progress bar at fraction 0..1.
	progress: (key: Key, fraction: number, style: { [string]: any }?) -> (),
	--- Draws an animated spinner.
	spinner: (key: Key, size_dp: number?, style: { [string]: any }?) -> (),
	--- Declares a selectable list row; returns true when left-clicked.
	list_row: (key: Key, opts: ListRowOpts) -> boolean,
	--- Declares a segmented button row; returns (selected 1-based, changed).
	segmented: (key: Key, items: { SegmentedItem }, selected: number, style: { [string]: any }?) -> (number, boolean),
	--- Declares a tab bar; returns (active 1-based, changed).
	tabs: (key: Key, items: { TabItem }, active: number, variant: TabVariant?, style: { [string]: any }?) -> (number, boolean),
	--- Declares a searchable combobox; returns (selected 1-based, changed).
	combo: (key: Key, options: { ComboOption }, selected: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Draws a sparkline chart from a numeric array.
	sparkline: (key: Key, values: { number }, opts: { [string]: any }?) -> (),
	--- Declares a card container around the callback body.
	card: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ()),
	--- Declares a toolbar container around the callback body.
	toolbar: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ()),
	--- Declares a status bar container around the callback body.
	status_bar: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ()),
	--- Declares a mobile-friendly bottom navigation bar; returns (active 1-based, changed).
	bottom_nav: (key: Key, items: { TabItem }, active: number, safe_bottom_dp: number?, style: { [string]: any }?) -> (number, boolean),
	--- Draws a clickable breadcrumb trail; returns the clicked segment (1-based) or 0.
	breadcrumb: (key: Key, crumbs: { string }, style: { [string]: any }?) -> number,
	--- Declares a status banner; returns true when dismissed.
	banner: (key: Key, text: string, tone: ToastTone?, dismissible: boolean?, style: { [string]: any }?) -> boolean,
	--- Declares a collapsible section; returns current open state.
	collapsible: (key: Key, title: string, open: boolean, body: () -> (), style: { [string]: any }?) -> boolean,
	--- Declares a modal dialog; returns (open, dismissed).
	modal: (key: Key, open: boolean, body: () -> (), style: { [string]: any }?) -> (boolean, boolean),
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
	menu: (key: Key, anchor_key: Key, items: { MenuItem }, opts: { [string]: any }?) -> ("open" | "chosen" | "dismissed", number),
	--- Declares a multi-selection dropdown; returns (selected labels, changed).
	multi_select: (key: Key, options: { MultiSelectOption }, selected: { string }, opts: MultiSelectOpts?) -> ({ string }, boolean),
	--- Declares a resizable split pane with primary and secondary callbacks.
	split_pane: (key: Key, axis: ("horizontal" | "vertical"), opts: SplitPaneOpts, primary: () -> (), secondary: (() -> ())?) -> (),
	--- Renders a virtualized tree; returns (selected_id, toggled_id, hovered_id).
	tree: (key: Key, nodes: { any }, style: { [string]: any }?) -> (number, number, number),
	--- Opens a collapsible tree branch; returns (open, show_children, clicked).
	tree_branch_begin: (key: Key, label: string, depth: number, open: boolean, selected: boolean?, badge: string?, style: { [string]: any }?) -> (boolean, boolean, boolean),
	--- Closes a tree branch opened with `tree_branch_begin`.
	tree_branch_end: () -> (),
	--- Declares a tree leaf row; returns true when clicked.
	tree_leaf: (key: Key, label: string, depth: number, selected: boolean?, trailing: string?, style: { [string]: any }?) -> boolean,
	--- Declares a virtualized sortable table; returns (sort column 1-based, descending, activated row 1-based).
	table: (key: Key, columns: { TableColumn }, row_count: number, render_cell: ((row: number, col: number) -> ()), style: { [string]: any }?) -> (number, boolean, number),
	--- Draws a grouped bar chart.
	bar_chart: (key: Key, categories: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Draws a multi-series line chart.
	line_plot: (key: Key, series: { any }, opts: { [string]: any }?, style: { [string]: any }?) -> (),
	--- Draws a radar chart.
	radar_chart: (key: Key, axes: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Draws a donut chart.
	donut_chart: (key: Key, slices: { any }, opts: { [string]: any }?) -> (),
	--- Draws a multi-arc ring gauge with optional center title and subtitle.
	ring_gauge: (key: Key, arcs: { any }, center_title: string?, center_sub: string?, style: { [string]: any }?) -> (),
	--- Declares a splitter sash; returns (offset, changed, started, ended, hovering).
	sash: (key: Key, opts: { [string]: any }?) -> (boolean, number, boolean, boolean, boolean),
	--- Applies style overrides to widgets declared inside the callback scope.
	style_scope: (overrides: StyleOverrides, body: () -> ()) -> (),
	--- Applies a text font id override to the callback scope.
	text_font_scope: (font: number, body: () -> ()) -> (),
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
	--- Returns the default dark theme (Catppuccin Mocha).
	theme_default: () -> Theme,
	--- Returns the Catppuccin Mocha dark theme; optional fonts override body/mono font ids.
	theme_dark: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Catppuccin Latte light theme; optional fonts override body/mono font ids.
	theme_light: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Catppuccin Mocha dark theme; optional fonts override body/mono font ids.
	theme_catppuccin_mocha: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Catppuccin Latte light theme; optional fonts override body/mono font ids.
	theme_catppuccin_latte: (fonts: ThemeFonts?) -> Theme,
	--- Returns the One Dark theme; optional fonts override body/mono font ids.
	theme_one_dark: (fonts: ThemeFonts?) -> Theme,
	--- Returns the One Light theme; optional fonts override body/mono font ids.
	theme_one_light: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Gruvbox Dark theme; optional fonts override body/mono font ids.
	theme_gruvbox_dark: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Gruvbox Light theme; optional fonts override body/mono font ids.
	theme_gruvbox_light: (fonts: ThemeFonts?) -> Theme,
	--- Returns the Ayu Dark theme; optional fonts override body/mono font ids.
	theme_ayu_dark: (fonts: ThemeFonts?) -> Theme,
	--- Pushes a theme for the callback scope; widgets declared inside use it.
	theme_scope: (theme: Theme, body: () -> ()) -> (),
	--- Returns a copy of the active theme token table.
	current_theme: () -> Theme,
}

export type ColorScheme = {
	primary: PackedColor,
	surface_tint: PackedColor,
	on_primary: PackedColor,
	primary_container: PackedColor,
	on_primary_container: PackedColor,
	secondary: PackedColor,
	on_secondary: PackedColor,
	secondary_container: PackedColor,
	on_secondary_container: PackedColor,
	tertiary: PackedColor,
	on_tertiary: PackedColor,
	tertiary_container: PackedColor,
	on_tertiary_container: PackedColor,
	error: PackedColor,
	on_error: PackedColor,
	error_container: PackedColor,
	on_error_container: PackedColor,
	background: PackedColor,
	on_background: PackedColor,
	surface: PackedColor,
	on_surface: PackedColor,
	surface_variant: PackedColor,
	on_surface_variant: PackedColor,
	outline: PackedColor,
	outline_variant: PackedColor,
	shadow: PackedColor,
	scrim: PackedColor,
	inverse_surface: PackedColor,
	inverse_on_surface: PackedColor,
	inverse_primary: PackedColor,
	primary_fixed: PackedColor,
	on_primary_fixed: PackedColor,
	primary_fixed_dim: PackedColor,
	on_primary_fixed_variant: PackedColor,
	secondary_fixed: PackedColor,
	on_secondary_fixed: PackedColor,
	secondary_fixed_dim: PackedColor,
	on_secondary_fixed_variant: PackedColor,
	tertiary_fixed: PackedColor,
	on_tertiary_fixed: PackedColor,
	tertiary_fixed_dim: PackedColor,
	on_tertiary_fixed_variant: PackedColor,
	surface_dim: PackedColor,
	surface_bright: PackedColor,
	surface_container_lowest: PackedColor,
	surface_container_low: PackedColor,
	surface_container: PackedColor,
	surface_container_high: PackedColor,
	surface_container_highest: PackedColor,
}

export type ColorOverrides = {
	primary: PackedColor?,
	surface_tint: PackedColor?,
	on_primary: PackedColor?,
	primary_container: PackedColor?,
	on_primary_container: PackedColor?,
	secondary: PackedColor?,
	on_secondary: PackedColor?,
	secondary_container: PackedColor?,
	on_secondary_container: PackedColor?,
	tertiary: PackedColor?,
	on_tertiary: PackedColor?,
	tertiary_container: PackedColor?,
	on_tertiary_container: PackedColor?,
	error: PackedColor?,
	on_error: PackedColor?,
	error_container: PackedColor?,
	on_error_container: PackedColor?,
	background: PackedColor?,
	on_background: PackedColor?,
	surface: PackedColor?,
	on_surface: PackedColor?,
	surface_variant: PackedColor?,
	on_surface_variant: PackedColor?,
	outline: PackedColor?,
	outline_variant: PackedColor?,
	shadow: PackedColor?,
	scrim: PackedColor?,
	inverse_surface: PackedColor?,
	inverse_on_surface: PackedColor?,
	inverse_primary: PackedColor?,
	primary_fixed: PackedColor?,
	on_primary_fixed: PackedColor?,
	primary_fixed_dim: PackedColor?,
	on_primary_fixed_variant: PackedColor?,
	secondary_fixed: PackedColor?,
	on_secondary_fixed: PackedColor?,
	secondary_fixed_dim: PackedColor?,
	on_secondary_fixed_variant: PackedColor?,
	tertiary_fixed: PackedColor?,
	on_tertiary_fixed: PackedColor?,
	tertiary_fixed_dim: PackedColor?,
	on_tertiary_fixed_variant: PackedColor?,
	surface_dim: PackedColor?,
	surface_bright: PackedColor?,
	surface_container_lowest: PackedColor?,
	surface_container_low: PackedColor?,
	surface_container: PackedColor?,
	surface_container_high: PackedColor?,
	surface_container_highest: PackedColor?,
}

export type SchemeVariant = "tonal_spot" | "vibrant" | "expressive" | "content" | "neutral" | "monochrome" | "fidelity" | "rainbow" | "fruit_salad"

export type SchemeOptions = {
	dark: boolean?,
	variant: SchemeVariant?,
	contrast: ("standard" | "medium" | "high")?,
}

export type SeedSchemeOptions = {
	seed: PackedColor,
	dark: boolean?,
	variant: SchemeVariant?,
	contrast: ("standard" | "medium" | "high")?,
}

export type Material3TypeRole =
	"display_large" | "display_medium" | "display_small" |
	"headline_large" | "headline_medium" | "headline_small" |
	"title_large" | "title_medium" | "title_small" |
	"body_large" | "body_medium" | "body_small" |
	"label_large" | "label_medium" | "label_small"

export type Material3ButtonVariant = "filled" | "tonal" | "outlined" | "text" | "elevated" | "danger"

declare material3: {
	--- Returns the baseline Material 3 color scheme for light/dark and contrast.
	default_scheme: (opts: SchemeOptions?) -> ColorScheme,
	--- Applies a complete Material 3 color scheme to the callback scope.
	theme_scope: (scheme: ColorScheme, body: () -> ()) -> (),
	--- Applies sparse color-role overrides to the active scheme for the callback scope.
	color_scope: (overrides: ColorOverrides, body: () -> ()) -> (),
	--- Returns the active Material 3 color scheme.
	current_scheme: () -> ColorScheme,
	--- Generates a Material 3 color scheme from a seed color and options.
	scheme_from_seed: (seed: PackedColor, opts: SchemeOptions?) -> ColorScheme,
	--- Applies a seed-generated scheme to the callback scope.
	seed_scope: (opts: SeedSchemeOptions, body: () -> ()) -> (),
	--- Declares a Material 3 text label.
	text: (content: string, role: Material3TypeRole?, opts: { [string]: any }?) -> (),
	--- Declares a Material 3 divider.
	divider: (vertical: boolean?) -> (),
	--- Declares a Material 3 badge.
	badge: (label: string, style: { [string]: any }?) -> (),
	--- Declares a Material 3 button; returns true when clicked.
	button: (key: Key, label: string, variant: Material3ButtonVariant?, opts: { height: number?, disabled: boolean? }?) -> boolean,
	--- Declares a Material 3 top app bar; returns (back, action 1-based).
	top_bar: (key: Key, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, actions: { TopBarAction }?, bg: PackedColor? }?) -> (boolean, number),
	--- Declares a Material 3 bottom navigation bar; returns (active 1-based, changed).
	bottom_bar: (key: Key, items: { BottomNavItem }, active: number) -> (number, boolean),
	--- Declares a Material 3 navigation rail; returns (active 1-based, changed).
	nav_rail: (key: Key, items: { BottomNavItem }, active: number) -> (number, boolean),
	--- Declares a Material 3 floating action button; returns true when clicked.
	fab: (key: Key, opts: { icon: string?, label: string?, bg: PackedColor?, fg: PackedColor? }?) -> boolean,
	--- Declares a Material 3 list tile; returns true when clicked.
	list_tile: (key: Key, opts: { title: string, subtitle: string?, leading_badge: string?, trailing_text: string?, selected: boolean?, show_divider: boolean? }) -> boolean,
	--- Declares a Material 3 search bar; returns (text, changed, submitted).
	search_bar: (key: Key, placeholder: string, value: string?) -> (string, boolean, boolean),
	--- Declares a Material 3 filter chip; returns true when clicked.
	filter_chip: (key: Key, label: string, selected: boolean) -> boolean,
	--- Declares a Material 3 segmented button row; returns (selected 1-based, changed).
	segmented: (key: Key, labels: { string }, selected: number) -> (number, boolean),
	--- Declares a Material 3 wheel-style picker; returns (selected 1-based, changed).
	picker: (key: Key, options: { string }, selected: number, visible_rows: number?) -> (number, boolean),
	--- Declares a Material 3 dialog; returns open state.
	dialog: (key: Key, open: boolean, title: string, body: () -> (), width_dp: number?) -> boolean,
	--- Declares a Material 3 modal bottom sheet; returns (open, dismissed).
	bottom_sheet: (key: Key, open: boolean, body: () -> ()) -> (boolean, boolean),
	--- Declares a Material 3 action sheet; returns (open, chosen 1-based, picked).
	action_sheet: (key: Key, open: boolean, title: string, items: { MobileActionItem }) -> (boolean, number, boolean),
	--- Declares a Material 3 alert dialog; returns (open, outcome).
	alert_dialog: (key: Key, open: boolean, title: string, message: string, confirm: string?, cancel: string?, destructive: boolean?) -> (boolean, "none" | "confirmed" | "cancelled"),
	--- Declares a swipeable row; returns (row_clicked, action_clicked).
	swipe_row: (key: Key, title: string, action_label: string, subtitle: string?) -> (boolean, boolean),
	--- Wraps content in pull-to-refresh; returns true when triggered.
	pull_to_refresh: (key: Key, refreshing: boolean, body: () -> ()) -> boolean,
	--- Queues a snackbar message.
	snackbar_show: (message: string, action_label: string?, ttl_ms: number?) -> (),
	--- Draws the active snackbar; returns true when its action is clicked.
	snackbar: (key: Key?, bottom_offset_dp: number?) -> boolean,
	--- Returns the Material 3 window width class ("compact" | "medium" | "expanded").
	window_size_class: () -> "compact" | "medium" | "expanded",
	--- Applies Material 3 typography overrides to the callback scope.
	typography_scope: (overrides: { [string]: { [string]: any } }, body: () -> ()) -> (),
	--- Applies Material 3 corner-radius shape overrides to the callback scope.
	shapes_scope: (shapes: { extra_small: number?, small: number?, medium: number?, large: number?, extra_large: number? }, body: () -> ()) -> (),
	--- Selects "standard" or "expressive" Material 3 spring motion for the scope.
	motion_scope: (scheme: "standard" | "expressive", body: () -> ()) -> (),
	--- Composable Material 3 button scope; returns true when clicked.
	button_scope: (key: Key, variant: Material3ButtonVariant?, opts: { [string]: any }?, body: () -> ()) -> boolean,
	--- Composable Material 3 card container; returns true when clickable and clicked.
	card: (key: Key, variant: ("elevated" | "filled" | "outlined")?, opts: { [string]: any }?, body: () -> ()) -> boolean,
	--- Composable Material 3 list tile scope; returns true when clicked.
	list_tile_scope: (key: Key, opts: { selected: boolean?, show_divider: boolean?, height_dp: number?, bg: PackedColor? }?, body: () -> ()) -> boolean,
	--- Composable Material 3 top bar scope (body holds trailing actions); returns back clicked.
	top_bar_scope: (key: Key, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, bg: PackedColor? }?, body: () -> ()) -> boolean,
	--- Declares a Material 3 icon button; returns true when clicked.
	icon_button: (key: Key, variant: ("standard" | "filled" | "tonal" | "outlined")?, opts: { icon: string?, label: string?, selected: boolean?, toggleable: boolean?, disabled: boolean?, size_dp: number? }?) -> boolean,
	--- Declares a Material 3 text field (outlined or filled); returns (text, changed, submitted).
	text_field: (key: Key, value: string, variant: ("outlined" | "filled")?, opts: { label: string?, placeholder: string?, supporting_text: string?, error_text: string?, prefix: string?, suffix: string?, obscure: boolean?, max_length: number?, on_filter: TextFilterFn?, disabled: boolean?, read_only: boolean? }?) -> (string, boolean, boolean),
	--- Declares a Material 3 switch; returns (value, changed).
	toggle: (key: Key, label: string, value: boolean) -> (boolean, boolean),
	--- Declares a Material 3 checkbox; returns (value, changed).
	checkbox: (key: Key, label: string, value: boolean, disabled: boolean?) -> (boolean, boolean),
	--- Declares a Material 3 tri-state checkbox; returns (state, changed).
	checkbox_tristate: (key: Key, label: string, state: "unchecked" | "checked" | "indeterminate", disabled: boolean?) -> ("unchecked" | "checked" | "indeterminate", boolean),
	--- Declares a Material 3 radio button; returns true when picked.
	radio: (key: Key, label: string, selected: boolean, disabled: boolean?) -> boolean,
	--- Declares a Material 3 slider; returns (value, changed).
	slider: (key: Key, value: number, opts: { min: number?, max: number?, steps: number?, disabled: boolean?, label: string? }?) -> (number, boolean),
	--- Declares a Material 3 two-thumb range slider; returns (lo, hi, changed).
	range_slider: (key: Key, lo: number, hi: number, opts: { min: number?, max: number?, steps: number?, disabled: boolean?, label: string? }?) -> (number, number, boolean),
	--- Declares a Material 3 linear progress indicator (value < 0 or omitted = indeterminate).
	progress_linear: (key: Key, value: number?) -> (),
	--- Declares a Material 3 circular progress indicator (value < 0 or omitted = indeterminate).
	progress_circular: (key: Key, value: number?, size_dp: number?, stroke_dp: number?) -> (),
	--- Declares a Material 3 assist chip; returns true when clicked.
	assist_chip: (key: Key, label: string, opts: { icon: string?, elevated: boolean?, disabled: boolean? }?) -> boolean,
	--- Declares a Material 3 suggestion chip; returns true when clicked.
	suggestion_chip: (key: Key, label: string, opts: { icon: string?, elevated: boolean?, disabled: boolean? }?) -> boolean,
	--- Declares a Material 3 input chip; returns (clicked, dismissed).
	input_chip: (key: Key, label: string, selected: boolean?, dismissible: boolean?, opts: { icon: string?, disabled: boolean? }?) -> (boolean, boolean),
	--- Declares a 6 dp Material 3 notification dot badge.
	badge_dot: (color: PackedColor?) -> (),
	--- Declares a Material 3 numeric count badge ("3", "99+").
	badge_count: (count: number, max_count: number?) -> (),
	--- Declares Material 3 primary or secondary tabs; returns (active 1-based, changed).
	tabs: (key: Key, items: { string | { label: string, icon: string? } }, active: number, variant: ("primary" | "secondary")?) -> (number, boolean),
	--- Declares a Material 3 standard or modal navigation drawer; returns (active 1-based, changed, open).
	nav_drawer: (key: Key, items: { { label: string, icon: string?, badge: string? } }, active: number, opts: { open: boolean?, variant: ("standard" | "modal")?, header: string?, width_dp: number? }?) -> (number, boolean, boolean),
	--- Declares a Material 3 dropdown menu; returns (picked 1-based or 0, open).
	menu: (key: Key, anchor: Key, open: boolean, items: { string | { label: string, icon: string?, trailing: string?, disabled: boolean?, divider_after: boolean? } }, min_width_dp: number?) -> (number, boolean),
	--- Declares a Material 3 plain or rich tooltip anchored to `anchor`.
	tooltip: (key: Key, anchor: Key, message: string, title: string?, variant: ("plain" | "rich")?) -> (),
	--- Declares a Material 3 date picker; returns ({ year, month, day }, changed).
	date_picker: (key: Key, value: { year: number, month: number, day: number }) -> ({ year: number, month: number, day: number }, boolean),
	--- Declares a Material 3 time picker; returns ({ hour, minute }, changed).
	time_picker: (key: Key, value: { hour: number, minute: number }, use_24h: boolean?) -> ({ hour: number, minute: number }, boolean),
	--- Built-in text filter accepting ASCII digits only.
	filter_digits: (old_text: string, proposed: string) -> boolean,
	--- Built-in text filter accepting optional leading '-' and ASCII digits.
	filter_int: (old_text: string, proposed: string) -> boolean,
	--- Built-in text filter accepting decimals with optional max fractional digits.
	filter_decimal: (old_text: string, proposed: string, max_decimals: number?) -> boolean,
	--- Built-in text filter transforming ASCII lowercase letters to uppercase.
	filter_uppercase: (old_text: string, proposed: string) -> string,
}

declare platform: {
	--- Wraps content in the current OS safe-area insets.
	safe_area: (opts: SafeAreaOpts, body: () -> ()) -> (),
	--- Steps mobile predictive-back handling; returns (route, depth, can_pop).
	nav_step: () -> (string, number, boolean),
	--- Pushes a route onto the navigation stack.
	nav_push: (route: string) -> boolean,
	--- Pops the top route from the navigation stack.
	nav_pop: () -> boolean,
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

export type HttpGetOpts = {
	headers: { [string]: string }?,
}

declare http: {
	--- Performs an HTTP request (synchronous inside coroutines or callback-based).
	request: (opts: HttpRequestOptions, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	--- Performs an HTTP GET request.
	get: (url: string, opts: HttpGetOpts?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	--- Performs an HTTP POST request.
	post: (url: string, body: string, opts: HttpGetOpts?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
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

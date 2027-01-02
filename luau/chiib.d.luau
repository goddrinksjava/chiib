-- Type definitions for chiib:luau (compatible with luau-lsp and Luau.Analysis).
--!strict

export type Sizing = {
	kind: "fixed" | "fill" | "fit" | "grow" | "pct",
	value: number?,
	min: number?,
	max: number?,
	base: ("content" | "zero")?,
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
	--- Exclude (true) or re-include (false) focusable descendants from Tab traversal.
	tab_skip_scope: (skip: boolean, body: () -> ()) -> (),
	--- Override Tab traversal priority for focusable descendants (0 = default declaration order).
	tab_order_scope: (order: number, body: () -> ()) -> (),
	--- True when key holds focus and should show a visible focus ring (:focus-visible).
	focus_visible: (key: Key) -> boolean,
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
	--- Creates a grow-to-fill constraint with optional weight and base ("content" default, or "zero").
	grow: (weight: number?, base: ("content" | "zero")?) -> Sizing,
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

-- BEGIN GENERATED: wdg
declare wdg: {
	--- Standard button.
	button: (key: Key, label: string, variant: ButtonVariant?, style: { [string]: any }?) -> boolean,
	--- Lucide vector icon.
	icon: (name: string, size_dp: number?, color: PackedColor?) -> (),
	--- Icon button.
	icon_button: (key: Key, icon_name: string, opts: IconButtonOpts?) -> boolean,
	--- Checkbox.
	checkbox: (key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	--- Toggle switch.
	toggle: (key: Key, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	--- Radio button.
	radio: (key: Key, label: string, selected: boolean, style: { [string]: any }?) -> boolean,
	--- Toggleable chip.
	chip: (key: Key, label: string, active: boolean, style: { [string]: any }?) -> boolean,
	--- Horizontal slider.
	slider: (key: Key, value: number, min: number, max: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Numeric stepper/input.
	number_input: (key: Key, value: number, opts: { [string]: any }?) -> (number, boolean),
	--- Text input with optional on_filter.
	text_input: (key: Key, value: string, opts: TextInputOpts?) -> (string, boolean, boolean),
	--- Built-in digits text filter.
	filter_digits: (old_text: string, proposed: string) -> boolean,
	--- Built-in integer text filter.
	filter_int: (old_text: string, proposed: string) -> boolean,
	--- Built-in decimal text filter.
	filter_decimal: (old_text: string, proposed: string, max_decimals: number?) -> boolean,
	--- Built-in uppercase text filter.
	filter_uppercase: (old_text: string, proposed: string) -> string,
	--- Themed text.
	text: (content: string, role: TextRole?, opts: TextOptions?) -> (),
	--- Status badge.
	badge: (content: string, tone: BadgeTone?, style: { [string]: any }?) -> (),
	--- Keyboard shortcut keycap.
	kbd: (shortcut: string, style: { [string]: any }?) -> (),
	--- Key-value display row.
	kv_row: (key: Key, label: string, value: string, opts: { [string]: any }?) -> (),
	--- Horizontal or vertical divider.
	divider: (vertical: boolean?, style: { [string]: any }?) -> (),
	--- Linear progress bar.
	progress: (key: Key, fraction: number, style: { [string]: any }?) -> (),
	--- Indeterminate spinner.
	spinner: (key: Key, size_dp: number?, style: { [string]: any }?) -> (),
	--- Selectable list row.
	list_row: (key: Key, opts: ListRowOpts) -> boolean,
	--- Segmented control.
	segmented: (key: Key, items: { SegmentedItem }, selected: number, style: { [string]: any }?) -> (number, boolean),
	--- Tab strip.
	tabs: (key: Key, items: { TabItem }, active: number, variant: TabVariant?, style: { [string]: any }?) -> (number, boolean),
	--- Searchable combobox.
	combo: (key: Key, options: { ComboOption }, selected: number, opts: { [string]: any }?, style: { [string]: any }?) -> (number, boolean),
	--- Inline sparkline chart.
	sparkline: (key: Key, values: { number }, opts: { [string]: any }?) -> (),
	--- Card container scope.
	card: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ),
	--- Toolbar scope.
	toolbar: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ),
	--- Collapsible disclosure scope.
	collapsible: (key: Key, title: string, open: boolean, body: () -> (), style: { [string]: any }?) -> boolean,
	--- Modal overlay scope.
	modal: (key: Key, open: boolean, body: () -> (), style: { [string]: any }?) -> (boolean, boolean),
	--- Enqueue a toast notification.
	toast_push: (title: string, body: string?, tone: ToastTone?, ttl_ms: number?) -> (),
	--- Render active toast queue.
	toasts: (key: Key?, style: { [string]: any }?) -> number,
	--- Push style overrides for body.
	style_scope: (overrides: StyleOverrides, body: () -> ()) -> (),
	--- Push font override for body.
	text_font_scope: (font: number, body: () -> ()) -> (),
	--- Push font size override for body.
	text_size_scope: (size_dp: number, body: () -> ()) -> (),
	--- Push text color override for body.
	text_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push font weight override for body.
	text_weight_scope: (weight: number, body: () -> ()) -> (),
	--- Push font slant override for body.
	text_slant_scope: (slant: TextSlant, body: () -> ()) -> (),
	--- Push line height override for body.
	line_height_scope: (height_dp: number, body: () -> ()) -> (),
	--- Push letter spacing override for body.
	letter_spacing_scope: (spacing: number, body: () -> ()) -> (),
	--- Push font hinting override for body.
	hinting_scope: (mode: ("default" | "off" | "on"), body: () -> ()) -> (),
	--- Push selection background color override.
	selection_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push selection text color override.
	selection_text_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push background color override.
	background_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push border color override.
	border_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push border width override.
	border_width_scope: (width_dp: number, body: () -> ()) -> (),
	--- Push corner radius override.
	radius_scope: (radius_dp: number, body: () -> ()) -> (),
	--- Push caret color override.
	caret_color_scope: (color: PackedColor, body: () -> ()) -> (),
	--- Push code editor style for body.
	editor_style_scope: (style: { [string]: any }, body: () -> ()) -> (),
	--- Default theme preset.
	theme_default: () -> Theme,
	--- Dark theme preset.
	theme_dark: (fonts: ThemeFonts?) -> Theme,
	--- Light theme preset.
	theme_light: (fonts: ThemeFonts?) -> Theme,
	--- Catppuccin Mocha theme preset.
	theme_catppuccin_mocha: (fonts: ThemeFonts?) -> Theme,
	--- Catppuccin Latte theme preset.
	theme_catppuccin_latte: (fonts: ThemeFonts?) -> Theme,
	--- One Dark theme preset.
	theme_one_dark: (fonts: ThemeFonts?) -> Theme,
	--- One Light theme preset.
	theme_one_light: (fonts: ThemeFonts?) -> Theme,
	--- Gruvbox Dark theme preset.
	theme_gruvbox_dark: (fonts: ThemeFonts?) -> Theme,
	--- Gruvbox Light theme preset.
	theme_gruvbox_light: (fonts: ThemeFonts?) -> Theme,
	--- Ayu Dark theme preset.
	theme_ayu_dark: (fonts: ThemeFonts?) -> Theme,
	--- Push a Theme table for body.
	theme_scope: (theme: Theme, body: () -> ()) -> (),
	--- Active Theme table.
	current_theme: () -> Theme,
	--- End a tree branch container.
	tree_branch_end: () -> (),
	--- Status bar container scope.
	status_bar: ((body: () -> ()) -> ()) & ((key: Key, body: () -> ()) -> ()) & ((key: Key, style: { [string]: any }, body: () -> ()) -> ),
	--- Bottom navigation bar.
	bottom_nav: (key: Key, items: { TabItem }, active: number, safe_bottom_dp: number?, style: { [string]: any }?) -> (number, boolean),
	--- Breadcrumb navigation trail.
	breadcrumb: (key: Key, crumbs: { string }, style: { [string]: any }?) -> number,
	--- Inline notification banner.
	banner: (key: Key, text: string, tone: ToastTone?, dismissible: boolean?, style: { [string]: any }?) -> boolean,
	--- Dismiss a toast by id.
	toast_dismiss: (id: number) -> (),
	--- Settings row title and subtitle.
	settings_row_label: (title: string, subtitle: string?) -> (),
	--- Title-role themed text.
	text_title: (content: string, opts: TextOptions?) -> (),
	--- Body-role themed text.
	text_body: (content: string, opts: TextOptions?) -> (),
	--- Small-role themed text.
	text_small: (content: string, opts: TextOptions?) -> (),
	--- Caption-role themed text.
	text_caption: (content: string, opts: TextOptions?) -> (),
	--- Field-role themed text.
	text_field: (content: string, opts: TextOptions?) -> (),
	--- Draggable resize sash.
	sash: (key: Key, opts: { [string]: any }?) -> (boolean, number, boolean, boolean, boolean),
	--- Hover tooltip anchored to a key.
	tooltip: (key: Key, anchor_key: Key, text: string, opts: { [string]: any }?) -> boolean,
	--- Popup menu anchored to a key.
	menu: (key: Key, anchor_key: Key, items: { MenuItem }, opts: { [string]: any }?) -> ("open" | "chosen" | "dismissed", number),
	--- Multi-select dropdown.
	multi_select: (key: Key, options: { MultiSelectOption }, selected: { string }, opts: MultiSelectOpts?) -> ({ string }, boolean),
	--- Resizable split pane scope.
	split_pane: (key: Key, axis: ("horizontal" | "vertical"), opts: SplitPaneOpts, primary: () -> (), secondary: (() -> ())?) -> (),
	--- Flat-list tree view.
	tree: (key: Key, nodes: { any }, style: { [string]: any }?) -> (number, number, number),
	--- Begin a collapsible tree branch.
	tree_branch_begin: (key: Key, label: string, depth: number, open: boolean, selected: boolean?, badge: string?, style: { [string]: any }?) -> (boolean, boolean, boolean),
	--- Tree leaf row.
	tree_leaf: (key: Key, label: string, depth: number, selected: boolean?, trailing: string?, style: { [string]: any }?) -> boolean,
	--- Virtualized data table.
	table: (key: Key, columns: { TableColumn }, row_count: number, render_cell: ((row: number, col: number) -> ()), style: { [string]: any }?) -> (number, boolean, number),
	--- Grouped or stacked bar chart.
	bar_chart: (key: Key, categories: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Multi-series line/area plot.
	line_plot: (key: Key, series: { any }, opts: { [string]: any }?, style: { [string]: any }?) -> (),
	--- Radar / spider chart.
	radar_chart: (key: Key, axes: { string }, series: { any }, opts: { [string]: any }?) -> (),
	--- Donut / pie chart.
	donut_chart: (key: Key, slices: { any }, opts: { [string]: any }?) -> (),
	--- Concentric ring gauge.
	ring_gauge: (key: Key, arcs: { any }, center_title: string?, center_sub: string?, style: { [string]: any }?) -> (),
	--- Interactive node-graph canvas scope; returns frame events.
	graph: (key: Key, opts: { [string]: any }?, body: () -> ()) -> { any },
	--- Node card scope inside wdg.graph; returns updated (x, y, visible).
	graph_node: (node_id: number, x: number, y: number, opts: { [string]: any }?, body: (() -> ())?) -> (number, number, boolean),
	--- Directed wire between two node ports inside wdg.graph.
	graph_edge: (edge_id: number, from_node: number, from_port: number, to_node: number, to_port: number, opts: { [string]: any }?) -> (),
	--- Auto-fitting backdrop group wrapping member node IDs.
	graph_group: (group_id: number, member_ids: { number }, opts: { [string]: any }?) -> (),
	--- Standalone opt-in minimap overlay for a graph.
	graph_minimap: (key: Key, graph_key: Key, opts: { [string]: any }?) -> (),
	--- Standalone opt-in camera controls pill for a graph.
	graph_controls: (key: Key, graph_key: Key, opts: { [string]: any }?) -> (),
	--- Floating frosted-glass overlay container above a graph canvas.
	graph_overlay: (key: Key, x: number, y: number, opts: { [string]: any }?, body: () -> ()) -> (),
	--- Schedule fitting the graph camera to all nodes.
	graph_fit: (graph_key: Key) -> (),
	--- Center the graph camera on node_id.
	graph_focus_node: (graph_key: Key, node_id: number) -> (),
	--- Clear all selected nodes and edges in a graph.
	graph_clear_selection: (graph_key: Key) -> (),
	--- Return array of currently selected node IDs.
	graph_selected_nodes: (graph_key: Key) -> { number },
	--- Compute cycle-safe layered DAG positions for nodes and edges.
	graph_auto_layout: (nodes: { any }, edges: { any }, opts: { [string]: any }?) -> { { x: number, y: number } },
	--- Virtualized unified or side-by-side line diff viewer.
	diff_viewer: (key: Key, old_text: string, new_text: string, opts: { [string]: any }?, style: { [string]: any }?) -> number,
	--- Multi-line code/text editor with selection, caret, and undo.
	editor: (key: Key, text: string, style: { [string]: any }?) -> (string, boolean),
	--- Interactive frame-profile flame graph over the previous frame tree.
	flame_graph: (key: Key, selected: number?, opts: { [string]: any }?, style: { [string]: any }?) -> (number, number, number),
	--- Virtualized read-only streaming log/code viewer.
	log_view: (key: Key, lines: { any }, show_line_numbers: boolean?, style: { [string]: any }?) -> number,
	--- Severity chips, tag pills, and search filter bar bound to a log_view key.
	log_filter_bar: (key: Key, view_key: Key, opts: { [string]: any }?, style: { [string]: any }?) -> boolean,
	--- Scrollable detail pane for the currently selected line of a log_view.
	log_detail_pane: (key: Key, view_key: Key, lines: { any }, opts: { [string]: any }?, style: { [string]: any }?) -> (boolean, boolean),
	--- Declarative Agent-to-UI (A2UI) surface renderer; returns frame actions.
	a2ui_surface: (key: Key, root_id: string, components: { any }) -> { any },
	--- chart_legend renders a frosted-glass legend pill box using Theme.overlay
backdrop blur. Zero steady-state allocations.
	chart_legend: (key: number, entries: []Legend_Entry, style: Chart_Style?, anchor_key: number?) -> (),
	--- checkbox_tri declares a tri-state checkbox bound to `state`. Activating
an unchecked or indeterminate box transitions it to .Checked; activating
a checked box transitions it to .Unchecked.
	checkbox_tri: (key: number, label: string, state: Check_State, style: Checkbox_Style?) -> (Check_State, boolean),
	--- diagnostics_panel renders a self-contained diagnostics overlay with no extra
custom children.
	diagnostics_panel: (key: number, opts: Diagnostics_Opts?, style: Diagnostics_Style?) -> (),
	--- kbd_chord formats `chord` into the frame arena and renders it with `kbd`.
	kbd_chord: (chord: Chord_Spec, style: Kbd_Style?) -> (),
	--- palette declares the open palette inside a keyed host container and
returns this frame's outcome. `key` names the palette body; `entries`
are the app's actions in Choose mode (ignored in Text mode). Focus is
pinned to the query field on open and restored to the invoker when
the closing fade finishes. Schedules wake_next_frame when emitting a
terminal outcome at k == 0.
	palette: (key: number, entries: []Palette_Entry, style: Palette_Style?) -> Palette_Outcome,
	--- titlebar declares a complete CSD titlebar with `title` and themed window
controls. Convenience wrapper over `titlebar_begin` / `titlebar_end`.
	titlebar: (key: number, title: string, active: boolean?, maximized: boolean?, style: Titlebar_Style?) -> Titlebar_Result,
}
-- END GENERATED: wdg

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

-- BEGIN GENERATED: material3
declare material3: {
	--- current_scaffold_kind returns the resolved `Nav_Chrome_Kind` of the enclosing
`adaptive_scaffold_scope` (defaults to `.Bottom_Bar` outside a scaffold).
	current_scaffold_kind: () -> Nav_Chrome_Kind,
	--- adaptive_scaffold_scope opens a responsive Material 3 navigation scaffold
that positions `adaptive_nav_scope` at the bottom on Compact viewports and
on the left (rail / permanent drawer) on Medium / Expanded viewports.
	adaptive_scaffold_scope: (key: number, opts: Adaptive_Scaffold_Opts?, body: () -> ()) -> (),
	--- adaptive_nav_scope opens the navigation container inside an
`adaptive_scaffold_scope`. Callers may declare any widgets inside
(typically `adaptive_nav_item_scope`, plus optional headers, dividers, or FABs).
	adaptive_nav_scope: (body: () -> ()) -> (),
	--- adaptive_content_scope opens the primary content pane inside an
`adaptive_scaffold_scope`.
	adaptive_content_scope: (body: () -> ()) -> (),
	--- adaptive_nav_item_scope opens one clickable navigation destination inside
`adaptive_nav_scope`, adapting its layout to the active chrome (vertical
item for Bottom_Bar/Nav_Rail, full-width stadium row for Permanent_Drawer).
Callers declare arbitrary child widgets (icons, badges, labels) inside.
Returns `(clicked, open)`.
	adaptive_nav_item_scope: (key: number, selected: boolean, label: string?, body: () -> ()) -> boolean,
	--- list_detail_two_pane reports whether the enclosing `list_detail_scope` is
currently showing both panes side by side.
	list_detail_two_pane: () -> boolean,
	--- list_detail_scope opens an adaptive list-detail container: side-by-side
two-pane on `.Expanded` viewports, single-pane on `.Compact`/`.Medium`.
	list_detail_scope: (key: number, has_detail: boolean, opts: List_Detail_Opts?, body: () -> ()) -> (),
	--- list_detail_list opens the list pane when visible (always in two-pane mode;
when `!has_detail` in single-pane mode).
	list_detail_list: (body: () -> ()) -> (),
	--- list_detail_detail opens the detail pane when visible (always in two-pane
mode; when `has_detail` in single-pane mode).
	list_detail_detail: (body: () -> ()) -> (),
	--- date_picker declares a Material 3 calendar date picker card bound to
`value^`. Optional `view_year`/`view_month` track the displayed month
independently of `value^`. Returns true when the user picks a day.
	date_picker: (key: number, value: Date_Value, view_year: number?, view_month: number?) -> (Date_Value, number, number, boolean),
	--- time_picker declares a Material 3 time picker card bound to `value^`.
Supports 12-hour (with AM/PM toggle) and 24-hour modes. Returns true when
`value^` changes.
	time_picker: (key: number, value: Time_Value, use_24h: boolean?) -> (Time_Value, boolean),
	--- list_tile_scope opens a composable Material 3 list row (with state layer,
sparkle ripple, and optional divider) for custom leading/body/trailing
children. Query `ui.signal(ctx, key).left_clicked` for tap detection.
	list_tile_scope: (key: number, opts: List_Tile_Scope_Opts?, body: () -> ()) -> (),
	--- shapes_scope pushes `shapes` for the lexical scope (`if m3.shapes_scope(...)`).
	shapes_scope: (shapes: Shapes, body: () -> ()) -> (),
	--- motion_scope pushes `scheme` for the lexical scope (`if m3.motion_scope(...)`).
	motion_scope: (scheme: Motion_Scheme, body: () -> ()) -> (),
	--- window_size_class returns the Material 3 width class for `ctx.avail.x`.
	window_size_class: () -> Window_Size_Class,
	--- checkbox declares a Material 3 checkbox bound to `checked^`; returns true on
the frame its value changes.
	checkbox: (key: number, label: string, checked: boolean, disabled: boolean?) -> (boolean, boolean),
	--- checkbox_tristate declares a Material 3 tri-state checkbox; clicking cycles
Unchecked/Indeterminate -> Checked -> Unchecked.
	checkbox_tristate: (key: number, label: string, state: Checkbox_State, disabled: boolean?) -> (Checkbox_State, boolean),
	--- radio declares a Material 3 radio button with spring-animated inner dot.
Returns true when clicked or activated while unselected.
	radio: (key: number, label: string, selected: boolean, disabled: boolean?) -> boolean,
	--- slider declares a Material 3 slider bound to `value^` in `[opts.min, opts.max]`.
Returns true on frames where `value^` changes via pointer drag or arrow keys.
	slider: (key: number, value: number, opts: Slider_Opts?) -> (number, boolean),
	--- range_slider declares a Material 3 two-thumb range slider bound to
`lo_val^..hi_val^` within `[opts.min, opts.max]`. Dragging grabs the nearer
thumb and clamps `lo_val^ <= hi_val^`. Returns true when either end changes.
	range_slider: (key: number, lo_val: number, hi_val: number, opts: Slider_Opts?) -> (number, number, boolean),
	--- current_scheme returns the active Material 3 color scheme. When no scope is
active it returns the default light scheme.
	current_scheme: () -> Color_Scheme,
	--- tooltip declares a Material 3 tooltip anchored to `anchor_key` whenever that
anchor is hovered or focused.
	tooltip: (key: number, anchor_key: number, message: string, title: string?, variant: Tooltip_Variant?) -> (),
	--- badge_dot declares a 6 dp Material 3 small notification dot badge (`error`
color by default).
	badge_dot: (color: number?) -> (),
	--- badge_count declares a Material 3 numeric count badge (`"3"`, `"99+"`) in
`error` / `on_error` roles. Does nothing when `count <= 0`.
	badge_count: (count: number, max_count: number?) -> (),
	--- toggle declares a Material 3 switch row bound to `value`; returns true on
the frame it is toggled by click or activation. The effective `value^`
updates immediately while thumb slide, thumb size, and track color animate
via M3 springs.
	toggle: (key: number, label: string, value: boolean) -> (boolean, boolean),
	--- Default Material 3 Color_Scheme.
	default_scheme: (opts: SchemeOptions?) -> ColorScheme,
	--- Push a Material 3 Color_Scheme for body.
	theme_scope: (scheme: ColorScheme, body: () -> ()) -> (),
	--- Override active Material 3 colors for body.
	color_scope: (overrides: ColorOverrides, body: () -> ()) -> (),
	--- Generate a Material 3 Color_Scheme from a seed color.
	scheme_from_seed: (seed: PackedColor, opts: SchemeOptions?) -> ColorScheme,
	--- Push a seed-generated Material 3 Color_Scheme for body.
	seed_scope: (opts: SeedSchemeOptions, body: () -> ()) -> (),
	--- Material 3 typography scope.
	typography_scope: (overrides: { [string]: { [string]: any } }, body: () -> ()) -> (),
	--- Material 3 typographic text.
	text: (content: string, role: Material3TypeRole?, opts: { [string]: any }?) -> (),
	--- Material 3 divider.
	divider: (vertical: boolean?) -> (),
	--- Material 3 badge.
	badge: (label: string, style: { [string]: any }?) -> (),
	--- Material 3 button.
	button: (key: Key, label: string, variant: Material3ButtonVariant?, opts: { height: number?, disabled: boolean? }?) -> boolean,
	--- Composable Material 3 button scope.
	button_scope: (key: Key, variant: Material3ButtonVariant?, opts: { [string]: any }?, body: () -> ()) -> boolean,
	--- Composable Material 3 card container.
	card: (key: Key, variant: ("elevated" | "filled" | "outlined")?, opts: { [string]: any }?, body: () -> ()) -> boolean,
	--- Material 3 top app bar.
	top_bar: (key: Key, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, actions: { TopBarAction }?, bg: PackedColor? }?) -> (boolean, number),
	--- Composable Material 3 top bar scope.
	top_bar_scope: (key: Key, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, bg: PackedColor? }?, body: () -> ()) -> boolean,
	--- Material 3 bottom navigation bar.
	bottom_bar: (key: Key, items: { BottomNavItem }, active: number) -> (number, boolean),
	--- Material 3 navigation rail.
	nav_rail: (key: Key, items: { BottomNavItem }, active: number) -> (number, boolean),
	--- Material 3 floating action button.
	fab: (key: Key, opts: { icon: string?, label: string?, bg: PackedColor?, fg: PackedColor? }?) -> boolean,
	--- Material 3 list tile.
	list_tile: (key: Key, opts: { title: string, subtitle: string?, leading_badge: string?, trailing_text: string?, selected: boolean?, show_divider: boolean? }) -> boolean,
	--- Material 3 search bar.
	search_bar: (key: Key, placeholder: string, value: string?) -> (string, boolean, boolean),
	--- Material 3 filter chip.
	filter_chip: (key: Key, label: string, selected: boolean) -> boolean,
	--- Material 3 segmented buttons.
	segmented: (key: Key, labels: { string }, selected: number) -> (number, boolean),
	--- Material 3 wheel picker.
	picker: (key: Key, options: { string }, selected: number, visible_rows: number?) -> (number, boolean),
	--- Material 3 dialog scope.
	dialog: (key: Key, open: boolean, title: string, body: () -> (), width_dp: number?) -> boolean,
	--- Material 3 bottom sheet scope.
	bottom_sheet: (key: Key, open: boolean, body: () -> ()) -> (boolean, boolean),
	--- Material 3 action sheet.
	action_sheet: (key: Key, open: boolean, title: string, items: { MobileActionItem }) -> (boolean, number, boolean),
	--- Material 3 alert dialog.
	alert_dialog: (key: Key, open: boolean, title: string, message: string, confirm: string?, cancel: string?, destructive: boolean?) -> (boolean, "none" | "confirmed" | "cancelled"),
	--- Material 3 swipe-to-reveal row.
	swipe_row: (key: Key, title: string, action_label: string, subtitle: string?) -> (boolean, boolean),
	--- Material 3 pull-to-refresh container.
	pull_to_refresh: (key: Key, refreshing: boolean, body: () -> ()) -> boolean,
	--- Queue a Material 3 snackbar message.
	snackbar_show: (message: string, action_label: string?, ttl_ms: number?) -> (),
	--- Render active Material 3 snackbar.
	snackbar: (key: Key?, bottom_offset_dp: number?) -> boolean,
	--- Material 3 icon button.
	icon_button: (key: Key, variant: ("standard" | "filled" | "tonal" | "outlined")?, opts: { icon: string?, label: string?, selected: boolean?, toggleable: boolean?, disabled: boolean?, size_dp: number? }?) -> boolean,
	--- Material 3 text field with on_filter.
	text_field: (key: Key, value: string, variant: ("outlined" | "filled")?, opts: { label: string?, placeholder: string?, supporting_text: string?, error_text: string?, prefix: string?, suffix: string?, obscure: boolean?, max_length: number?, on_filter: TextFilterFn?, disabled: boolean?, read_only: boolean? }?) -> (string, boolean, boolean),
	--- Material 3 linear progress indicator.
	progress_linear: (key: Key, value: number?) -> (),
	--- Material 3 circular progress indicator.
	progress_circular: (key: Key, value: number?, size_dp: number?, stroke_dp: number?) -> (),
	--- Material 3 assist chip.
	assist_chip: (key: Key, label: string, opts: { icon: string?, elevated: boolean?, disabled: boolean? }?) -> boolean,
	--- Material 3 suggestion chip.
	suggestion_chip: (key: Key, label: string, opts: { icon: string?, elevated: boolean?, disabled: boolean? }?) -> boolean,
	--- Material 3 input chip.
	input_chip: (key: Key, label: string, selected: boolean?, dismissible: boolean?, opts: { icon: string?, disabled: boolean? }?) -> (boolean, boolean),
	--- Material 3 tabs.
	tabs: (key: Key, items: { string | { label: string, icon: string? } }, active: number, variant: ("primary" | "secondary")?) -> (number, boolean),
	--- Material 3 navigation drawer.
	nav_drawer: (key: Key, items: { { label: string, icon: string?, badge: string? } }, active: number, opts: { open: boolean?, variant: ("standard" | "modal")?, header: string?, width_dp: number? }?) -> (number, boolean, boolean),
	--- Material 3 dropdown menu.
	menu: (key: Key, anchor: Key, open: boolean, items: { string | { label: string, icon: string?, trailing: string?, disabled: boolean?, divider_after: boolean? } }, min_width_dp: number?) -> (number, boolean),
	--- Built-in digits text filter.
	filter_digits: (old_text: string, proposed: string) -> boolean,
	--- Built-in integer text filter.
	filter_int: (old_text: string, proposed: string) -> boolean,
	--- Built-in decimal text filter.
	filter_decimal: (old_text: string, proposed: string, max_decimals: number?) -> boolean,
	--- Built-in uppercase text filter.
	filter_uppercase: (old_text: string, proposed: string) -> string,
}
-- END GENERATED: material3

declare platform: {
	--- Wraps content in the current OS safe-area insets.
	safe_area: (opts: SafeAreaOpts, body: () -> ()) -> (),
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

export type WsConnectOpts = {
	headers: { [string]: string }?,
	on_open: (() -> ())?,
	on_message: ((data: string, is_binary: boolean) -> ())?,
	on_close: (() -> ())?,
	on_error: ((err: string) -> ())?,
}

declare ws: {
	--- Opens a non-blocking WebSocket connection under the sandbox host policy; returns (handle, err).
	connect: (url: string, opts: WsConnectOpts?) -> (number?, string?),
	--- Sends a UTF-8 text frame on an open WebSocket; returns (ok, err).
	send: (id: number, text: string) -> (boolean, string?),
	--- Sends a binary frame on an open WebSocket; returns (ok, err).
	send_binary: (id: number, data: string) -> (boolean, string?),
	--- Closes an open WebSocket connection.
	close: (id: number) -> boolean,
	--- Reports whether a WebSocket handle is currently open.
	is_open: (id: number) -> boolean,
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

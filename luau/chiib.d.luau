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

export type Options = {
	key: string?,
	width: (Sizing | number)?,
	height: (Sizing | number)?,
	bg: PackedColor?,
	text_color: PackedColor?,
	font_size: number?,
	gap: number?,
	pad: Inset?,
	radius: number?,
	border: PackedColor?,
	border_w: number?,
	z: number?,
	clickable: boolean?,
	focusable: boolean?,
	clip: boolean?,
	justify: ("start" | "center" | "end" | "between" | "around" | "evenly")?,
	cross: ("start" | "center" | "end" | "stretch")?,
	layer: ("base" | "raised" | "popover" | "modal" | "toast" | "tooltip" | "overlay")?,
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
}

export type BadgeTone = "neutral" | "accent" | "ok" | "warn" | "error" | "info"

declare ui: {
	column: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	row: ((opts: Options, body: () -> ()) -> ()) & ((body: () -> ()) -> ()),
	open_column: (opts: Options?) -> (),
	open_row: (opts: Options?) -> (),
	close: () -> (),
	box: (opts: Options?) -> (),
	label: (text: string, opts: Options?) -> (),
	spacer: (weight: number?) -> (),
	scroll: ((key: string, body: () -> ()) -> ()) & ((key: string, opts: ScrollOptions, body: () -> ()) -> ()),
	vlist: (key: string, count: number, est_item_h_dp: number, render_item: (index: number) -> (), opts: Options?) -> (),
	vgrid: (key: string, count: number, cols: number, cell_h_dp: number, render_item: (index: number) -> (), opts: Options?) -> (),
	image: (key: string, src: string, opts: Options?) -> (),
	key_scope: (name: string, body: () -> ()) -> (),
	alpha_scope: (alpha: number, body: () -> ()) -> (),
	disabled_scope: (disabled: boolean, body: () -> ()) -> (),
	fixed: (dp: number) -> Sizing,
	fill: (weight: number?) -> Sizing,
	fit: () -> Sizing,
	grow: (weight: number?) -> Sizing,
	pct: (fraction: number) -> Sizing,
	pad: (dp: number) -> Inset,
	pad_xy: (x: number, y: number) -> Inset,
	rgb: (r: number, g: number, b: number) -> PackedColor,
	rgba: (r: number, g: number, b: number, a: number) -> PackedColor,
	hex: (rgb24: number, a: number?) -> PackedColor,
	now_ms: () -> number,
	scale: () -> number,
	avail: () -> (number, number),
}

export type ButtonVariant = "primary" | "secondary" | "ghost" | "danger"
export type ToastTone = "info" | "ok" | "warn" | "error"
export type TabVariant = "underline" | "segmented"

declare wdg: {
	button: (key: string, label: string, variant_or_style: (ButtonVariant | { [string]: any })?, style: { [string]: any }?) -> boolean,
	icon: (name: string, size_dp: number?, color: PackedColor?) -> (),
	icon_button: (key: string, icon_name: string, active: boolean?) -> boolean,
	checkbox: (key: string, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean),
	toggle: ((key: string, value: boolean) -> (boolean, boolean)) & ((key: string, label: string, value: boolean, style: { [string]: any }?) -> (boolean, boolean)),
	radio: (key: string, label: string, selected: boolean, style: { [string]: any }?) -> boolean,
	chip: (key: string, label: string, active: boolean, style: { [string]: any }?) -> boolean,
	slider: (key: string, value: number, min: number, max: number, opts: { [string]: any }?) -> (number, boolean),
	number_input: (key: string, value: number, opts: { [string]: any }?) -> (number, boolean),
	text_input: (key: string, value: string, placeholder_or_opts: (string | { [string]: any })?) -> (string, boolean, boolean),
	text: (content: string, opts: (TextRole | TextOptions)?) -> (),
	badge: (content: string, tone: BadgeTone?) -> (),
	kbd: (shortcut: string) -> (),
	kv_row: (key: string, label: string, value: string, opts: { [string]: any }?) -> (),
	divider: (vertical: boolean?) -> (),
	progress: ((fraction: number) -> ()) & ((key: string, fraction: number) -> ()),
	spinner: (key: string, size_dp: number?) -> (),
	list_row: (key: string, title_or_opts: (string | { [string]: any }), selected: boolean?, subtitle: string?) -> boolean,
	segmented: (key: string, items: { any }, selected: number) -> (number, boolean),
	tabs: (key: string, items: { any }, active: number, variant: TabVariant?) -> (number, boolean),
	combo: (key: string, options: { any }, selected: number, opts: { [string]: any }?) -> (number, boolean),
	sparkline: (key: string, values: { number }, opts: { [string]: any }?) -> (),
	card: ((body: () -> ()) -> ()) & ((key: string, body: () -> ()) -> ()),
	toolbar: ((body: () -> ()) -> ()) & ((key: string, body: () -> ()) -> ()),
	collapsible: (key: string, title: string, open: boolean, body: () -> ()) -> boolean,
	modal: (key: string, open: boolean, body: () -> ()) -> (boolean, boolean),
	toast_push: (title: string, body: string?, tone: ToastTone?, ttl_ms: number?) -> (),
	toasts: (key: string?) -> (),
}

declare mobile: {
	safe_area: (body: () -> ()) -> (),
	theme_scope: (mode: "dark" | "light", accent_or_body: any, body: (() -> ())?) -> (),
	top_bar: (key: string, title: string, opts: { subtitle: string?, show_back: boolean?, back_text: string?, actions: { string }?, bg: PackedColor? }?) -> (boolean, number),
	bottom_bar: (key: string, items: { any }, active: number) -> (number, boolean),
	nav_rail: (key: string, items: { any }, active: number) -> (number, boolean),
	nav_step: () -> (string, number, boolean),
	nav_push: (route: string) -> boolean,
	nav_pop: () -> boolean,
	fab: (key: string, opts: { icon: string?, label: string?, bg: PackedColor?, fg: PackedColor? }?) -> boolean,
	list_tile: (key: string, opts: { title: string, subtitle: string?, leading_badge: string?, trailing_text: string?, selected: boolean?, show_divider: boolean? }) -> boolean,
	search_bar: (key: string, placeholder: string, value: string?) -> (string, boolean, boolean),
	filter_chip: (key: string, label: string, selected: boolean) -> boolean,
	segmented: (key: string, labels: { string }, selected: number) -> (number, boolean),
	picker: (key: string, options: { string }, selected: number, visible_rows: number?) -> (number, boolean),
	dialog: (key: string, open: boolean, title: string, body: () -> (), width_dp: number?) -> boolean,
	bottom_sheet: (key: string, open: boolean, body: () -> ()) -> (boolean, boolean),
	action_sheet: (key: string, open: boolean, title: string, items: { any }) -> (boolean, number, boolean),
	alert_dialog: (key: string, open: boolean, title: string, message: string, confirm: string?, cancel: string?, destructive: boolean?) -> (boolean, "none" | "confirmed" | "cancelled"),
	swipe_row: (key: string, title: string, action_label: string, subtitle: string?) -> (boolean, boolean),
	pull_to_refresh: (key: string, refreshing: boolean, body: () -> ()) -> boolean,
	snackbar_show: (message: string, action_label: string?, ttl_ms: number?) -> (),
	snackbar: (key: string?, bottom_offset_dp: number?) -> boolean,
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
-- Module loader for relative (`./`, `../`), root-relative, or `@namespace:path`
-- modules inside the current sandbox/namespace.
declare require: (path: string) -> any

declare plugin: {
	call: (channel: string, method: string, args: any?) -> (any, string?, PluginErrorKind?),
	has: (channel: string, method: string?) -> boolean,
}

declare json: {
	encode: (value: any) -> (string?, string?),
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
	request: (opts: HttpRequestOptions, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	get: (url: string, opts_or_cb: any?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
	post: (url: string, body: string, opts_or_cb: any?, cb: ((res: HttpResponse?, err: string?) -> ())?) -> (HttpResponse?, string?),
}

declare task: {
	delay: <T>(ms: number, fn: (state: T) -> ()) -> (),
	spawn: (fn: (...any) -> (), ...any) -> thread,
}

-- Schema<T> carries its state type in a phantom field (`_value`) used only by
-- static analysis; runtime schema tables do not contain `_value`.
export type Schema<T = any> = { _kind: string, _value: T }

declare chiib: {
	platform: "linux" | "android" | "macos" | "windows" | "unknown",
	log: (message: string) -> (),
	call: (proc_name: string, ...any) -> any,
	schema: {
		number: (default: number?) -> Schema<number>,
		string: (default: string?) -> Schema<string>,
		boolean: (default: boolean?) -> Schema<boolean>,
		nullable: <T>(inner: Schema<T>, default: T?) -> Schema<T?>,
		array: <T>(elem: Schema<T>, default: { T }?) -> Schema<{ T }>,
		object: (fields: { [string]: Schema<any> }) -> Schema<any>,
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
		default: <T>(schema: Schema<T>) -> T,
		migrate: <T>(schema: Schema<T>, old_value: any) -> T,
		merge_defaults: <T>(old_value: any, defaults: T) -> T,
	},
}

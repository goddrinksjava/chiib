package androidhost

// Pure Android-host translation helpers and host registration vocabulary.
// No foreign calls, no NDK headers: this file compiles and unit-tests on
// every host. Android constants mirror the public Java / NDK integer values.

import "core:mem"
import ui "chiib:ui"

ANDROID_KEYCODE_UNKNOWN :: i32(0)
ANDROID_KEYCODE_HOME :: i32(3)
ANDROID_KEYCODE_BACK :: i32(4)
ANDROID_KEYCODE_DPAD_UP :: i32(19)
ANDROID_KEYCODE_DPAD_DOWN :: i32(20)
ANDROID_KEYCODE_DPAD_LEFT :: i32(21)
ANDROID_KEYCODE_DPAD_RIGHT :: i32(22)
ANDROID_KEYCODE_TAB :: i32(61)
ANDROID_KEYCODE_SPACE :: i32(62)
ANDROID_KEYCODE_ENTER :: i32(66)
ANDROID_KEYCODE_DEL :: i32(67)
ANDROID_KEYCODE_MENU :: i32(82)
ANDROID_KEYCODE_PAGE_UP :: i32(92)
ANDROID_KEYCODE_PAGE_DOWN :: i32(93)
ANDROID_KEYCODE_ESCAPE :: i32(111)
ANDROID_KEYCODE_FORWARD_DEL :: i32(112)
ANDROID_KEYCODE_MOVE_HOME :: i32(122)
ANDROID_KEYCODE_MOVE_END :: i32(123)

ANDROID_IME_ACTION_NONE :: i32(1)
ANDROID_IME_ACTION_GO :: i32(2)
ANDROID_IME_ACTION_SEARCH :: i32(3)
ANDROID_IME_ACTION_SEND :: i32(4)
ANDROID_IME_ACTION_NEXT :: i32(5)
ANDROID_IME_ACTION_DONE :: i32(6)
ANDROID_IME_ACTION_PREVIOUS :: i32(7)

ANDROID_TOOL_TYPE_UNKNOWN :: i32(0)
ANDROID_TOOL_TYPE_FINGER :: i32(1)
ANDROID_TOOL_TYPE_STYLUS :: i32(2)
ANDROID_TOOL_TYPE_MOUSE :: i32(3)
ANDROID_TOOL_TYPE_ERASER :: i32(4)

ANDROID_ACTION_DOWN :: i32(0)
ANDROID_ACTION_UP :: i32(1)
ANDROID_ACTION_MOVE :: i32(2)
ANDROID_ACTION_CANCEL :: i32(3)
ANDROID_ACTION_POINTER_DOWN :: i32(5)
ANDROID_ACTION_POINTER_UP :: i32(6)

// Android_Touch_Action is the primary-pointer motion action after folding
// ACTION_POINTER_DOWN/UP into Down/Up.
Android_Touch_Action :: enum u8 { None, Down, Move, Up, Cancel }

// android_keycode_to_ui maps an Android KeyEvent keycode to the UI key
// vocabulary; unmapped keys return .Unknown (printable hardware keys then
// travel as Text events).
android_keycode_to_ui :: proc(code: i32) -> ui.Key_Code {
	switch code {
	case ANDROID_KEYCODE_HOME, ANDROID_KEYCODE_MOVE_HOME: return .Home
	case ANDROID_KEYCODE_BACK, ANDROID_KEYCODE_ESCAPE: return .Escape
	case ANDROID_KEYCODE_DPAD_UP: return .Up
	case ANDROID_KEYCODE_DPAD_DOWN: return .Down
	case ANDROID_KEYCODE_DPAD_LEFT: return .Left
	case ANDROID_KEYCODE_DPAD_RIGHT: return .Right
	case ANDROID_KEYCODE_TAB: return .Tab
	case ANDROID_KEYCODE_SPACE: return .Space
	case ANDROID_KEYCODE_ENTER: return .Enter
	case ANDROID_KEYCODE_DEL: return .Backspace
	case ANDROID_KEYCODE_FORWARD_DEL: return .Delete
	case ANDROID_KEYCODE_MENU: return .Menu
	case ANDROID_KEYCODE_PAGE_UP: return .Page_Up
	case ANDROID_KEYCODE_PAGE_DOWN: return .Page_Down
	case ANDROID_KEYCODE_MOVE_END: return .End
	}
	return .Unknown
}

// android_ime_action_to_ui maps an EditorInfo IME_ACTION_* code to the UI
// IME action; unsupported/previous/none actions map to .None.
android_ime_action_to_ui :: proc(action: i32) -> ui.Ime_Action {
	switch action {
	case ANDROID_IME_ACTION_GO: return .Go
	case ANDROID_IME_ACTION_SEARCH: return .Search
	case ANDROID_IME_ACTION_SEND: return .Send
	case ANDROID_IME_ACTION_NEXT: return .Next
	case ANDROID_IME_ACTION_DONE: return .Done
	}
	return .None
}

// android_tool_type_to_pointer maps MotionEvent TOOL_TYPE_* values to the
// UI pointer kind: finger/unknown -> Touch, stylus/eraser -> Pen, mouse -> Mouse.
android_tool_type_to_pointer :: proc(tool_type: i32) -> ui.Pointer_Kind {
	switch tool_type {
	case ANDROID_TOOL_TYPE_STYLUS, ANDROID_TOOL_TYPE_ERASER: return .Pen
	case ANDROID_TOOL_TYPE_MOUSE: return .Mouse
	}
	return .Touch
}

// android_touch_action folds a MotionEvent masked action into a primary
// pointer action; unknown actions return .None.
android_touch_action :: proc(action: i32) -> Android_Touch_Action {
	switch action {
	case ANDROID_ACTION_DOWN, ANDROID_ACTION_POINTER_DOWN: return .Down
	case ANDROID_ACTION_MOVE: return .Move
	case ANDROID_ACTION_UP, ANDROID_ACTION_POINTER_UP: return .Up
	case ANDROID_ACTION_CANCEL: return .Cancel
	}
	return .None
}

// utf16_utf8_bytes returns the UTF-8 byte length of UTF-16 code units,
// pairing valid surrogates and replacing unpaired ones with U+FFFD.
utf16_utf8_bytes :: proc(units: []u16) -> int {
	n := 0
	i := 0
	for i < len(units) {
		u := units[i]
		i += 1
		cp: rune
		if u >= 0xD800 && u <= 0xDBFF && i < len(units) {
			lo := units[i]
			if lo >= 0xDC00 && lo <= 0xDFFF {
				cp = rune(0x10000 + (int(u - 0xD800) << 10) + int(lo - 0xDC00))
				i += 1
			} else {
				cp = 0xFFFD
			}
		} else if u >= 0xD800 && u <= 0xDFFF {
			cp = 0xFFFD
		} else {
			cp = rune(u)
		}
		if cp < 0x80 {
			n += 1
		} else if cp < 0x800 {
			n += 2
		} else if cp < 0x10000 {
			n += 3
		} else {
			n += 4
		}
	}
	return n
}

// utf16_prefix_utf8_bytes returns the UTF-8 byte length of the first
// `unit_count` UTF-16 code units (clamped to the slice).
utf16_prefix_utf8_bytes :: proc(units: []u16, unit_count: int) -> int {
	c := clamp(unit_count, 0, len(units))
	return utf16_utf8_bytes(units[:c])
}

// utf16_to_utf8 encodes UTF-16 code units into dst as UTF-8 and returns
// bytes written. If dst is too small it writes nothing and returns 0.
utf16_to_utf8 :: proc(units: []u16, dst: []u8) -> int {
	need := utf16_utf8_bytes(units)
	if need == 0 { return 0 }
	if len(dst) < need { return 0 }
	w := 0
	i := 0
	for i < len(units) {
		u := units[i]
		i += 1
		cp: rune
		if u >= 0xD800 && u <= 0xDBFF && i < len(units) {
			lo := units[i]
			if lo >= 0xDC00 && lo <= 0xDFFF {
				cp = rune(0x10000 + (int(u - 0xD800) << 10) + int(lo - 0xDC00))
				i += 1
			} else {
				cp = 0xFFFD
			}
		} else if u >= 0xD800 && u <= 0xDFFF {
			cp = 0xFFFD
		} else {
			cp = rune(u)
		}
		switch {
		case cp < 0x80:
			dst[w] = u8(cp)
			w += 1
		case cp < 0x800:
			dst[w] = u8(0xC0 | (cp >> 6))
			dst[w + 1] = u8(0x80 | (cp & 0x3F))
			w += 2
		case cp < 0x10000:
			dst[w] = u8(0xE0 | (cp >> 12))
			dst[w + 1] = u8(0x80 | ((cp >> 6) & 0x3F))
			dst[w + 2] = u8(0x80 | (cp & 0x3F))
			w += 3
		case:
			dst[w] = u8(0xF0 | (cp >> 18))
			dst[w + 1] = u8(0x80 | ((cp >> 12) & 0x3F))
			dst[w + 2] = u8(0x80 | ((cp >> 6) & 0x3F))
			dst[w + 3] = u8(0x80 | (cp & 0x3F))
			w += 4
		}
	}
	return w
}

@(private = "file")
decode_utf8_one :: proc(text: string, i: int) -> (cp: rune, size: int) {
	b := text[i]
	if b < 0x80 { return rune(b), 1 }
	if b & 0xE0 == 0xC0 && i + 1 < len(text) {
		return rune(b & 0x1F) << 6 | rune(text[i + 1] & 0x3F), 2
	}
	if b & 0xF0 == 0xE0 && i + 2 < len(text) {
		return rune(b & 0x0F) << 12 | rune(text[i + 1] & 0x3F) << 6 | rune(text[i + 2] & 0x3F), 3
	}
	if b & 0xF8 == 0xF0 && i + 3 < len(text) {
		return rune(b & 0x07) << 18 | rune(text[i + 1] & 0x3F) << 12 | rune(text[i + 2] & 0x3F) << 6 | rune(text[i + 3] & 0x3F), 4
	}
	return 0xFFFD, 1
}

// utf8_utf16_units returns the UTF-16 code unit count of a UTF-8 string
// (BMP runes count 1, supplementary runes count 2).
utf8_utf16_units :: proc(text: string) -> int {
	n := 0
	i := 0
	for i < len(text) {
		cp, sz := decode_utf8_one(text, i)
		i += sz
		if cp > 0xFFFF { n += 2 } else { n += 1 }
	}
	return n
}

// utf8_to_utf16 encodes UTF-8 text into UTF-16 code units and returns
// units written. If dst is too small it writes nothing and returns 0.
utf8_to_utf16 :: proc(text: string, dst: []u16) -> int {
	need := utf8_utf16_units(text)
	if need == 0 { return 0 }
	if len(dst) < need { return 0 }
	w := 0
	i := 0
	for i < len(text) {
		cp, sz := decode_utf8_one(text, i)
		i += sz
		if cp <= 0xFFFF {
			dst[w] = u16(cp)
			w += 1
		} else {
			v := u32(cp) - 0x10000
			dst[w] = u16(0xD800 + (v >> 10))
			dst[w + 1] = u16(0xDC00 + (v & 0x3FF))
			w += 2
		}
	}
	return w
}

// next_wake_delay_ms converts the shell wake state to the Java scheduler
// convention: 0 = frame now, >0 = delayed wakeup in ms, -1 = park (no
// callback armed).
next_wake_delay_ms :: proc(needs_frame: bool, wake_at_ms, now_ms: i64) -> i64 {
	if needs_frame { return 0 }
	if wake_at_ms < 0 { return -1 }
	d := wake_at_ms - now_ms
	if d > 0 { return d }
	return 0
}

// Build_Proc declares a frame for the registered Android app.
Build_Proc :: #type proc(ctx: ^ui.Context, state: rawptr)

// Lifecycle_Proc runs on the Android UI thread when the activity pauses or
// resumes; state is the app state passed to android_register_app.
Lifecycle_Proc :: #type proc(state: rawptr)

// Init_Proc initializes app-owned state once before the first frame.
Init_Proc :: #type proc(state: rawptr)

// Deinit_Proc releases app-owned state on host teardown.
Deinit_Proc :: #type proc(state: rawptr)

// MAX_SAVED_STATE_BYTES caps `onSaveInstanceState` payloads so apps never
// trigger Android's Binder TransactionTooLargeException.
MAX_SAVED_STATE_BYTES :: 64 * 1024

// Deep_Link_Proc receives a launch or onNewIntent URI string on the Android UI
// thread. `uri` is borrowed for the duration of the callback.
Deep_Link_Proc :: #type proc(uri: string, state: rawptr)

// Save_State_Proc serializes small transient UI state (<= 64 KB) synchronously
// during `onSaveInstanceState` using `allocator`. Return nil to skip saving.
Save_State_Proc :: #type proc(state: rawptr, allocator: mem.Allocator) -> []u8

// Restore_State_Proc restores transient UI state previously returned by
// `Save_State_Proc` after process death. `data` is borrowed for the callback.
Restore_State_Proc :: #type proc(data: []u8, state: rawptr)

// App holds the Odin callbacks registered by an Android example.
App :: struct {
	build:                    Build_Proc,
	init:                     Init_Proc,
	deinit:                   Deinit_Proc,
	on_pause:                 Lifecycle_Proc,
	on_resume:                Lifecycle_Proc,
	on_surface_destroyed:     Lifecycle_Proc,
	on_configuration_changed: Lifecycle_Proc,
	on_deep_link:             Deep_Link_Proc,
	on_save_state:            Save_State_Proc,
	on_restore_state:         Restore_State_Proc,
	state:                    rawptr,
	opaque_surface:           bool, // opt out of the default translucent main SurfaceView
}

@(private = "file")
g_app: App

// android_register_app registers the app callbacks driven by the thin Java
// host. Examples call it once from an @(init) procedure.
android_register_app :: proc "contextless" (
	build: Build_Proc, init: Init_Proc = nil, deinit: Deinit_Proc = nil,
	state: rawptr = nil, on_pause: Lifecycle_Proc = nil, on_resume: Lifecycle_Proc = nil,
	on_surface_destroyed: Lifecycle_Proc = nil, opaque_surface: bool = false,
	on_configuration_changed: Lifecycle_Proc = nil,
	on_deep_link: Deep_Link_Proc = nil,
	on_save_state: Save_State_Proc = nil,
	on_restore_state: Restore_State_Proc = nil,
) {
	g_app = App{
		build = build, init = init, deinit = deinit,
		on_pause = on_pause, on_resume = on_resume,
		on_surface_destroyed = on_surface_destroyed,
		on_configuration_changed = on_configuration_changed,
		on_deep_link = on_deep_link,
		on_save_state = on_save_state,
		on_restore_state = on_restore_state,
		state = state,
		opaque_surface = opaque_surface,
	}
}

// android_app returns the currently registered app callbacks.
android_app :: proc() -> App {
	return g_app
}

// android_surface_translucent reports whether the Java host should create
// the primary SurfaceView with PixelFormat.TRANSLUCENT. Translucent is the
// default (required for .Underlay hole-punching); apps that only use opaque
// content can register opaque_surface = true to avoid alpha compositing.
android_surface_translucent :: proc "contextless" () -> bool {
	return !g_app.opaque_surface
}

// Android_Host_Hooks is the callback table installed by chiib:shell's
// Android host into the JNI bridge (one process-wide host).
Android_Host_Hooks :: struct {
	user:              rawptr,
	create:            proc(user: rawptr) -> bool,
	surface_created:   proc(user: rawptr, native_window: rawptr, w, h: i32, density: f32),
	surface_changed:   proc(user: rawptr, native_window: rawptr, w, h: i32, density: f32),
	surface_redraw:    proc(user: rawptr),
	surface_destroyed: proc(user: rawptr),
	frame:             proc(user: rawptr, now_ms: i64),
	event:             proc(user: rawptr, ev: ui.Event, history: []ui.Pointer_Sample),
	insets:            proc(user: rawptr, top, right, bottom, left: f32),
	on_motion_scale:   proc(user: rawptr, scale: f32),
	resume:            proc(user: rawptr),
	pause:             proc(user: rawptr),
	stop:              proc(user: rawptr),
	destroy:           proc(user: rawptr),
	trim:              proc(user: rawptr, level: i32),
	configuration_changed: proc(user: rawptr),
	deep_link:             proc(user: rawptr, uri: string),
	save_state:            proc(user: rawptr, allocator: mem.Allocator) -> []u8,
	restore_state:         proc(user: rawptr, data: []u8),
	a11y_ctx:              proc(user: rawptr) -> ^ui.Context,
	wake:                  proc(user: rawptr),
}

@(private = "file")
g_hooks: Android_Host_Hooks

// android_set_host_hooks installs the shell host callback table.
android_set_host_hooks :: proc "contextless" (hooks: Android_Host_Hooks) {
	g_hooks = hooks
}

// android_hooks returns the currently installed shell host callbacks.
android_hooks :: proc "contextless" () -> ^Android_Host_Hooks {
	return &g_hooks
}

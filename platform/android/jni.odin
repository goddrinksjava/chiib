#+build linux:android
package androidhost

// Thin Java host <-> native JNI bridge.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all JNI function
// table calls, ANativeWindow handle ownership, logcat writes, and exported
// JNI entry points live in this file. Every entry point resets `context` to
// runtime.default_context() on the Android UI thread; host callbacks are
// invoked there only. Java-side surfaceDestroyed calls native synchronously
// so the Vulkan surface/swapchain dies before ANativeWindow is released.
// The Java method cache is created in nativeOnCreate and cleared in
// nativeOnDestroy; nil guards keep callbacks safe after teardown.

import "base:runtime"
import "core:c"
import "core:sync"
import "core:sys/linux"
import "core:strings"
import "core:unicode/utf8"
import sysa "core:sys/android"
import plat "chiib:platform"
import ui "chiib:ui"

@(private = "package")
g_env: ^sysa.JNIEnv

@(private = "package")
g_activity: sysa.jobject

@(private = "file")
g_class_loader: sysa.jobject

@(private = "package")
g_assets: ^sysa.AAssetManager

@(private = "file")
g_window: ^sysa.ANativeWindow

@(private = "file")
g_density: f32 = 1.0

@(private = "file")
g_mid_schedule_frame: sysa.jmethodID
g_mid_set_frame_rate: sysa.jmethodID

@(private = "file")
g_mid_show_keyboard: sysa.jmethodID

@(private = "file")
g_mid_set_clipboard: sysa.jmethodID

@(private = "file")
g_mid_get_clipboard: sysa.jmethodID

@(private = "file")
g_mid_update_ime_state: sysa.jmethodID

@(private = "file")
g_wake_fd: i32 = -1

@(private = "file")
g_wake_flag: u32

// android_request_frame_any_thread wakes the Android UI-thread looper from
// any thread without JNI attachment. Sets the atomic flag and writes one
// eventfd token; safe to call before create/after destroy (no-op write).
android_request_frame_any_thread :: proc() {
	sync.atomic_store_explicit(&g_wake_flag, u32(1), .Release)
	fd := g_wake_fd
	if fd < 0 { return }
	value := u64(1)
	bytes := transmute([8]u8)value
	_, _ = linux.write(linux.Fd(fd), bytes[:])
}

@(private = "file")
drain_wake_fd :: proc(fd: i32) {
	drain: [8]u8
	for {
		n, err := linux.read(linux.Fd(fd), drain[:])
		if n <= 0 || err == .EAGAIN || err == .EWOULDBLOCK { break }
		if err != .NONE { break }
	}
}

@(private = "file")
on_wake_fd :: proc "c" (fd: c.int, events: sysa.ALooperEvents, data: rawptr) -> c.int {
	context = runtime.default_context()
	_ = data
	_ = events
	// Runs on the main UI thread with a valid JNI context. Drain first and
	// atomically clear the wake flag afterwards; if a producer set the flag
	// while we were draining, drain once more so its token is not left
	// behind and its wake is delivered by the hook call below.
	if fd >= 0 {
		drain_wake_fd(i32(fd))
		for sync.atomic_exchange_explicit(&g_wake_flag, u32(0), .Acq_Rel) != 0 {
			drain_wake_fd(i32(fd))
		}
	}
	hooks := android_hooks()
	if hooks.wake != nil {
		hooks.wake(hooks.user)
	}
	return 1
}

@(private = "file")
jni_log_buffer := [1024]u8{}

@(private = "file")
jni_log :: proc(prio: sysa.android_LogPriority, msg: string) {
	n := min(len(msg), len(jni_log_buffer) - 1)
	for i in 0..<n { jni_log_buffer[i] = msg[i] }
	jni_log_buffer[n] = 0
	sysa.__android_log_write(prio, "Chiib", cstring(raw_data(jni_log_buffer[:])))
}

// android_log_info writes an informational line tagged "Chiib" to logcat.
android_log_info :: proc(msg: string) {
	jni_log(.INFO, msg)
}

// android_log_warn writes a warning line tagged "Chiib" to logcat.
android_log_warn :: proc(msg: string) {
	jni_log(.WARN, msg)
}

// android_log_error writes an error line tagged "Chiib" to logcat.
android_log_error :: proc(msg: string) {
	jni_log(.ERROR, msg)
}

@(private = "package")
jni_clear_exception :: proc(env: ^sysa.JNIEnv, what: string) {
	if env == nil { return }
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		env->ExceptionClear()
		buf: [256]u8
		p := copy(buf[:], "JNI exception: ")
		q := copy(buf[p:], what)
		android_log_error(string(buf[:p + q]))
	}
}

// jni_get_string_alloc converts a Java String via UTF-16 to UTF-8 bytes
// allocated with `allocator` (caller frees with the same allocator).
@(private = "package")
jni_get_string_alloc :: proc(env: ^sysa.JNIEnv, jstr: sysa.jstring, allocator := context.allocator) -> (text: string, ok: bool) {
	if jstr == nil { return "", true }
	n := int(env->GetStringLength(jstr))
	if n <= 0 { return "", true }
	chars := env->GetStringChars(jstr, nil)
	if chars == nil {
		jni_clear_exception(env, "GetStringChars")
		return "", false
	}
	defer env->ReleaseStringChars(jstr, chars)
	units := (cast([^]u16)chars)[:n]
	need := utf16_utf8_bytes(units)
	if need <= 0 { return "", true }
	buf := make([]u8, need, allocator)
	if buf == nil { return "", false }
	written := utf16_to_utf8(units, buf)
	if written != need {
		delete(buf, allocator)
		return "", false
	}
	return string(buf[:written]), true
}

@(private = "package")
jni_new_string :: proc(env: ^sysa.JNIEnv, text: string) -> sysa.jstring {
	if env == nil { return nil }
	units_count := utf8_utf16_units(text)
	if units_count == 0 {
		empty: u16
		s := env->NewString(&empty, 0)
		jni_clear_exception(env, "NewString(empty)")
		return s
	}
	units := make([]u16, units_count, context.allocator)
	defer delete(units, context.allocator)
	w := utf8_to_utf16(text, units)
	if w != units_count { return nil }
	s := env->NewString(raw_data(units), sysa.jsize(w))
	jni_clear_exception(env, "NewString")
	return s
}

@(private = "file")
jni_init_methods :: proc(env: ^sysa.JNIEnv, activity: sysa.jobject) -> bool {
	cls := env->GetObjectClass(activity)
	if cls == nil {
		jni_clear_exception(env, "GetObjectClass")
		return false
	}
	defer env->DeleteLocalRef(cls)
	g_mid_schedule_frame = env->GetMethodID(cls, "scheduleFrame", "(J)V")
	g_mid_set_frame_rate = env->GetMethodID(cls, "setFrameRate", "(FZ)V")
	g_mid_show_keyboard = env->GetMethodID(cls, "showKeyboard", "(Z)V")
	g_mid_set_clipboard = env->GetMethodID(cls, "setClipboardText", "(Ljava/lang/String;)V")
	g_mid_get_clipboard = env->GetMethodID(cls, "getClipboardText", "()Ljava/lang/String;")
	g_mid_update_ime_state = env->GetMethodID(cls, "updateImeState", "(Ljava/lang/String;II)V")
	jni_clear_exception(env, "GetMethodID")
	if g_mid_schedule_frame == nil || g_mid_set_frame_rate == nil || g_mid_show_keyboard == nil ||
	   g_mid_set_clipboard == nil || g_mid_get_clipboard == nil ||
	   g_mid_update_ime_state == nil {
		android_log_error("nativeOnCreate: missing ChiibActivity JNI methods")
		return false
	}
	return true
}

@(private = "file")
jni_file_dir_path :: proc(env: ^sysa.JNIEnv, activity: sysa.jobject, activity_cls: sysa.jclass, file_cls: sysa.jclass, get_abs_mid: sysa.jmethodID, method_name: cstring, allocator := context.temp_allocator) -> string {
	mid := env->GetMethodID(activity_cls, method_name, "()Ljava/io/File;")
	if mid == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "GetMethodID(dir)")
		return ""
	}
	file_obj := env->CallObjectMethodA(activity, mid, nil)
	if file_obj == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "CallObjectMethodA(dir)")
		if file_obj != nil { env->DeleteLocalRef(file_obj) }
		return ""
	}
	defer env->DeleteLocalRef(file_obj)
	_ = file_cls
	js := cast(sysa.jstring)env->CallObjectMethodA(file_obj, get_abs_mid, nil)
	if js == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "File.getAbsolutePath")
		if js != nil { env->DeleteLocalRef(js) }
		return ""
	}
	defer env->DeleteLocalRef(js)
	s, ok := jni_get_string_alloc(env, js, allocator)
	if !ok { return "" }
	return s
}

@(private = "package")
jni_init_app_dirs :: proc(env: ^sysa.JNIEnv, activity: sysa.jobject) {
	if env == nil || activity == nil { return }
	cls := env->GetObjectClass(activity)
	if cls == nil {
		jni_clear_exception(env, "GetObjectClass(app_dirs)")
		return
	}
	defer env->DeleteLocalRef(cls)
	file_cls := env->FindClass("java/io/File")
	if file_cls == nil {
		jni_clear_exception(env, "FindClass(java/io/File)")
		return
	}
	defer env->DeleteLocalRef(file_cls)
	get_abs_mid := env->GetMethodID(file_cls, "getAbsolutePath", "()Ljava/lang/String;")
	if get_abs_mid == nil {
		jni_clear_exception(env, "GetMethodID(getAbsolutePath)")
		return
	}
	data_dir := jni_file_dir_path(env, activity, cls, file_cls, get_abs_mid, "getFilesDir")
	cache_dir := jni_file_dir_path(env, activity, cls, file_cls, get_abs_mid, "getCacheDir")
	cfg_dir := jni_file_dir_path(env, activity, cls, file_cls, get_abs_mid, "getNoBackupFilesDir")
	if len(cfg_dir) == 0 { cfg_dir = data_dir }
	if len(data_dir) > 0 || len(cache_dir) > 0 || len(cfg_dir) > 0 {
		plat.set_app_dirs_override(data_dir, cache_dir, cfg_dir)
	}
}

@(private = "package")
jni_sync_system_locale :: proc(env: ^sysa.JNIEnv) {
	if env == nil { return }
	loc_cls := env->FindClass("java/util/Locale")
	if loc_cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "FindClass(Locale)")
		return
	}
	defer env->DeleteLocalRef(loc_cls)
	get_def := env->GetStaticMethodID(loc_cls, "getDefault", "()Ljava/util/Locale;")
	to_tag := env->GetMethodID(loc_cls, "toLanguageTag", "()Ljava/lang/String;")
	if get_def == nil || to_tag == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "GetMethodID(Locale)")
		return
	}
	loc_obj := env->CallStaticObjectMethodA(loc_cls, get_def, nil)
	if loc_obj == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "Locale.getDefault")
		if loc_obj != nil { env->DeleteLocalRef(loc_obj) }
		return
	}
	defer env->DeleteLocalRef(loc_obj)
	jtag := cast(sysa.jstring)env->CallObjectMethodA(loc_obj, to_tag, nil)
	if jtag == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "Locale.toLanguageTag")
		if jtag != nil { env->DeleteLocalRef(jtag) }
		return
	}
	defer env->DeleteLocalRef(jtag)
	if tag, ok := jni_get_string_alloc(env, jtag, context.temp_allocator); ok && len(tag) > 0 {
		plat.set_system_locale_override(tag)
	}
}

@(private = "file")
jni_emit_event :: proc(ev: ui.Event, history: []ui.Pointer_Sample = nil) {
	hooks := android_hooks()
	if hooks.event != nil {
		hooks.event(hooks.user, ev, history)
	}
}

// android_activity_schedule_frame asks the Java host to post (0), arm a
// delayed wakeup (>0), or park (<0, zero callbacks remain armed).
android_activity_schedule_frame :: proc(delay_ms: i64) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_schedule_frame == nil { return }
	args := [1]sysa.jvalue{{j = sysa.jlong(delay_ms)}}
	env->CallVoidMethodA(g_activity, g_mid_schedule_frame, raw_data(args[:]))
	jni_clear_exception(env, "scheduleFrame")
}

// android_activity_set_frame_rate votes a desired display refresh rate on
// Android 11+ (LTPO/VRR): hz < 0 -> active display rate, hz == 0 -> idle/no
// preference, hz > 0 -> explicit cadence (fixed_source = true for video).
android_activity_set_frame_rate :: proc(hz: f32, fixed_source: bool) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_set_frame_rate == nil { return }
	args := [2]sysa.jvalue{
		{f = sysa.jfloat(hz)},
		{z = fixed_source ? sysa.jboolean(1) : sysa.jboolean(0)},
	}
	env->CallVoidMethodA(g_activity, g_mid_set_frame_rate, raw_data(args[:]))
	jni_clear_exception(env, "setFrameRate")
}

// android_activity_show_keyboard shows or hides the software IME.
android_activity_show_keyboard :: proc(show: bool) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_show_keyboard == nil { return }
	args := [1]sysa.jvalue{{z = show ? sysa.jboolean(1) : sysa.jboolean(0)}}
	env->CallVoidMethodA(g_activity, g_mid_show_keyboard, raw_data(args[:]))
	jni_clear_exception(env, "showKeyboard")
}

// android_activity_update_ime_state mirrors focused text/selection into
// the Java InputConnection helper when known.
android_activity_update_ime_state :: proc(text: string, sel_start, sel_end: i32) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_update_ime_state == nil { return }
	js := jni_new_string(env, text)
	if js == nil { return }
	defer env->DeleteLocalRef(js)
	args := [3]sysa.jvalue{
		{l = js},
		{i = sysa.jint(sel_start)},
		{i = sysa.jint(sel_end)},
	}
	env->CallVoidMethodA(g_activity, g_mid_update_ime_state, raw_data(args[:]))
	jni_clear_exception(env, "updateImeState")
}

// android_activity_set_clipboard copies text to Android's ClipboardManager.
android_activity_set_clipboard :: proc(text: string) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_set_clipboard == nil { return }
	js := jni_new_string(env, text)
	if js == nil { return }
	defer env->DeleteLocalRef(js)
	args := [1]sysa.jvalue{{l = js}}
	env->CallVoidMethodA(g_activity, g_mid_set_clipboard, raw_data(args[:]))
	jni_clear_exception(env, "setClipboardText")
}

// android_activity_get_clipboard reads Android's ClipboardManager text.
// Returns an owned UTF-8 string allocated from `allocator`; the caller
// frees it with `delete(transmute([]u8) text, allocator)` when non-empty.
android_activity_get_clipboard :: proc(allocator := context.allocator) -> (text: string, ok: bool) {
	env := g_env
	if env == nil || g_activity == nil || g_mid_get_clipboard == nil { return "", false }
	js := cast(sysa.jstring)env->CallObjectMethodA(g_activity, g_mid_get_clipboard, nil)
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		env->ExceptionClear()
		android_log_error("getClipboardText failed")
		if js != nil { env->DeleteLocalRef(js) }
		return "", false
	}
	if js == nil { return "", true }
	text, ok = jni_get_string_alloc(env, js, allocator)
	env->DeleteLocalRef(js)
	return text, ok
}

// android_load_class resolves an app class through the cached Activity
// ClassLoader (so JNI on attached native threads finds app classes), falling
// back to FindClass. Returns a JNI local reference; caller clears exceptions.
android_load_class :: proc(env: ^sysa.JNIEnv, name: cstring) -> sysa.jclass {
	if env == nil { return nil }
	if g_class_loader != nil {
		loader_cls := env->FindClass("java/lang/ClassLoader")
		if loader_cls != nil && env->ExceptionCheck() == sysa.JNI_FALSE {
			mid := env->GetMethodID(loader_cls, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;")
			if mid != nil && env->ExceptionCheck() == sysa.JNI_FALSE {
				name_j := env->NewStringUTF(name)
				if name_j != nil && env->ExceptionCheck() == sysa.JNI_FALSE {
					args := [1]sysa.jvalue{{l = sysa.jobject(name_j)}}
					obj := env->CallObjectMethodA(g_class_loader, mid, raw_data(args[:]))
					if env->ExceptionCheck() == sysa.JNI_FALSE {
						env->DeleteLocalRef(name_j)
						env->DeleteLocalRef(loader_cls)
						return sysa.jclass(obj)
					}
					env->ExceptionClear()
				} else if env->ExceptionCheck() != sysa.JNI_FALSE {
					env->ExceptionClear()
				}
				if name_j != nil { env->DeleteLocalRef(name_j) }
			} else if env->ExceptionCheck() != sysa.JNI_FALSE {
				env->ExceptionClear()
			}
			env->DeleteLocalRef(loader_cls)
		} else if env->ExceptionCheck() != sysa.JNI_FALSE {
			env->ExceptionClear()
		}
	}
	return env->FindClass(name)
}

@(private = "file")
jni_on_create :: proc "c" (env: ^sysa.JNIEnv, activity: sysa.jobject, assets: sysa.jobject, density: f32) {
	context = runtime.default_context()
	g_env = env
	g_density = density
	g_assets = nil
	if assets != nil {
		g_assets = sysa.AAssetManager_fromJava(env, assets)
		jni_clear_exception(env, "AAssetManager_fromJava")
	}
	// Register the cross-thread wake eventfd on this UI thread's looper.
	if g_wake_fd < 0 {
		fd, ferr := linux.eventfd(0, {.NONBLOCK, .CLOEXEC})
		if ferr == .NONE && fd >= 0 {
			looper := sysa.ALooper_forThread()
			if looper != nil {
				sysa.ALooper_addFd(looper, c.int(fd), 0, {.INPUT}, on_wake_fd, nil)
				g_wake_fd = i32(fd)
				android_log_info("wake: eventfd registered on UI looper")
			} else {
				_ = linux.close(fd)
				android_log_warn("wake: ALooper_forThread returned nil")
			}
		} else {
			android_log_warn("wake: eventfd creation failed")
		}
	}
	if g_activity != nil {
		env->DeleteGlobalRef(g_activity)
		g_activity = nil
	}
	if activity == nil {
		android_log_error("nativeOnCreate: null activity")
		return
	}
	g_activity = env->NewGlobalRef(activity)
	if g_activity == nil {
		jni_clear_exception(env, "NewGlobalRef")
		android_log_error("nativeOnCreate: NewGlobalRef failed")
		return
	}
	if g_class_loader != nil { env->DeleteGlobalRef(g_class_loader); g_class_loader = nil }
	activity_cls := env->GetObjectClass(activity)
	if activity_cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "GetClassLoader")
		if activity_cls != nil { env->DeleteLocalRef(activity_cls) }
	} else {
		get_loader := env->GetMethodID(activity_cls, "getClassLoader", "()Ljava/lang/ClassLoader;")
		if get_loader != nil && env->ExceptionCheck() == sysa.JNI_FALSE {
			loader := env->CallObjectMethodA(activity, get_loader, nil)
			if loader != nil && env->ExceptionCheck() == sysa.JNI_FALSE {
				g_class_loader = env->NewGlobalRef(loader)
				env->DeleteLocalRef(loader)
			} else if env->ExceptionCheck() != sysa.JNI_FALSE {
				env->ExceptionClear()
			}
		} else if env->ExceptionCheck() != sysa.JNI_FALSE {
			env->ExceptionClear()
		}
		env->DeleteLocalRef(activity_cls)
	}
	ok := jni_init_methods(env, activity)
	jni_init_app_dirs(env, activity)
	jni_sync_system_locale(env)
	hooks := android_hooks()
	if hooks.create != nil {
		if !hooks.create(hooks.user) {
			android_log_error("nativeOnCreate: host create failed")
		}
	} else if ok {
		android_log_error("nativeOnCreate: no Android host hooks registered")
	}
}

@(export)

// android_assets_open_fd opens an uncompressed APK asset through
// AAssetManager and returns a caller-owned file descriptor plus byte
// range for AMediaExtractor/AMediaCodec. On non-Android or failure ok is
// false; the caller closes fd with linux.close when ok.
android_assets_open_fd :: proc(name: string, allocator := context.allocator) -> (fd: i32, start: i64, length: i64, ok: bool) {
	mgr := g_assets
	if mgr == nil || len(name) == 0 { return -1, 0, 0, false }
	cname, cerr := strings.clone_to_cstring(name, allocator)
	if cerr != nil { return -1, 0, 0, false }
	defer delete(cname, allocator)
	asset := sysa.AAssetManager_open(mgr, cname, .RANDOM)
	if asset == nil { return -1, 0, 0, false }
	defer sysa.AAsset_close(asset)
	out_fd := sysa.AAsset_openFileDescriptor64(asset, &start, &length)
	if out_fd < 0 { return -1, 0, 0, false }
	return i32(out_fd), start, length, true
}

// android_assets_available reports whether an asset manager was captured
// from the Java Activity during nativeOnCreate.
android_assets_available :: proc() -> bool { return g_assets != nil }

// android_native_window_translucent reports whether an ANativeWindow's
// current buffer format carries per-pixel alpha (PixelFormat.TRANSLUCENT
// surfaces map to RGBA_8888).
android_native_window_translucent :: proc(win: rawptr) -> bool {
	if win == nil { return false }
	return sysa.ANativeWindow_getFormat(cast(^sysa.ANativeWindow)win) == .R8G8B8A8_UNORM
}

JNI_OnLoad :: proc "c" (vm: ^sysa.JavaVM, reserved: rawptr) -> sysa.jint {
	context = runtime.default_context()
	_ = reserved
	sysa.jni_set_vm(vm)
	android_log_info("JNI_OnLoad")
	return sysa.JNI_VERSION_1_6
}

@(export)
Java_org_chiib_ChiibActivity_nativeSurfaceTranslucent :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass,
) -> sysa.jboolean {
	context = runtime.default_context()
	_ = env
	_ = clazz
	return android_surface_translucent() ? sysa.jboolean(1) : sysa.jboolean(0)
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnCreate :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, activity: sysa.jobject, assets: sysa.jobject, density: sysa.jfloat,
) {
	_ = clazz
	jni_on_create(env, activity, assets, f32(density))
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnMotionScale :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, scale: sysa.jfloat,
) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	s := f32(scale)
	if !(s >= 0) { s = 0 }
	hooks := android_hooks()
	if hooks.on_motion_scale != nil {
		hooks.on_motion_scale(hooks.user, s)
	}
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnSafeInsets :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, top, right, bottom, left: sysa.jfloat,
) {
	context = runtime.default_context()
	_ = clazz
	_ = env
	hooks := android_hooks()
	if hooks.insets != nil {
		hooks.insets(hooks.user, f32(top), f32(right), f32(bottom), f32(left))
	}
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnBackStarted :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	jni_emit_event(ui.Event{kind = .Back_Progress, back_progress = 0})
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnBackProgressed :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, progress: sysa.jfloat,
) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	p := f32(progress)
	if p < 0 { p = 0 }
	if p > 1 { p = 1 }
	jni_emit_event(ui.Event{kind = .Back_Progress, back_progress = p})
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnBackInvoked :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	jni_emit_event(ui.Event{kind = .Back_Commit})
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnBackCancelled :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	jni_emit_event(ui.Event{kind = .Back_Cancel})
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnFrame :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass, now_ms: sysa.jlong) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	hooks := android_hooks()
	if hooks.frame != nil {
		hooks.frame(hooks.user, i64(now_ms))
	}
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnResume :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	// Wallpaper/theme changes can arrive while paused; drop cached Monet colors.
	monet_invalidate()
	jni_sync_system_locale(env)
	hooks := android_hooks()
	if hooks.resume != nil { hooks.resume(hooks.user) }
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnConfigurationChanged :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	monet_invalidate()
	jni_sync_system_locale(env)
	hooks := android_hooks()
	if hooks.configuration_changed != nil { hooks.configuration_changed(hooks.user) }
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnPause :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	hooks := android_hooks()
	if hooks.pause != nil { hooks.pause(hooks.user) }
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnStop :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	hooks := android_hooks()
	if hooks.stop != nil { hooks.stop(hooks.user) }
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnDestroy :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = clazz
	hooks := android_hooks()
	if hooks.destroy != nil { hooks.destroy(hooks.user) }
	if g_wake_fd >= 0 {
		looper := sysa.ALooper_forThread()
		if looper != nil { sysa.ALooper_removeFd(looper, c.int(g_wake_fd)) }
		_ = linux.close(linux.Fd(g_wake_fd))
		g_wake_fd = -1
	}
	if g_window != nil {
		sysa.ANativeWindow_release(g_window)
		g_window = nil
	}
	if env != nil && g_activity != nil {
		env->DeleteGlobalRef(g_activity)
	}
	if env != nil && g_class_loader != nil {
		env->DeleteGlobalRef(g_class_loader)
	}
	g_activity = nil
	g_class_loader = nil
	g_assets = nil
	g_env = nil
	g_mid_schedule_frame = nil
	g_mid_set_frame_rate = nil
	g_mid_show_keyboard = nil
	g_mid_set_clipboard = nil
	g_mid_get_clipboard = nil
	g_mid_update_ime_state = nil
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnTrimMemory :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass, level: sysa.jint) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	hooks := android_hooks()
	if hooks.trim != nil { hooks.trim(hooks.user, i32(level)) }
}

@(export)
Java_org_chiib_ChiibView_nativeOnSurfaceCreated :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, surface: sysa.jobject,
) {
	context = runtime.default_context()
	_ = clazz
	g_env = env
	if surface == nil {
		android_log_error("surfaceCreated: null surface")
		return
	}
	win := sysa.ANativeWindow_fromSurface(env, surface)
	if win == nil {
		jni_clear_exception(env, "ANativeWindow_fromSurface")
		android_log_error("surfaceCreated: ANativeWindow_fromSurface failed")
		return
	}
	if g_window != nil { sysa.ANativeWindow_release(g_window) }
	g_window = win
	w := sysa.ANativeWindow_getWidth(win)
	h := sysa.ANativeWindow_getHeight(win)
	hooks := android_hooks()
	if hooks.surface_created != nil {
		hooks.surface_created(hooks.user, cast(rawptr)win, i32(w), i32(h), g_density)
	}
}

@(export)
Java_org_chiib_ChiibView_nativeOnSurfaceChanged :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, surface: sysa.jobject,
	width: sysa.jint, height: sysa.jint, density: sysa.jfloat,
) {
	context = runtime.default_context()
	_ = clazz
	g_env = env
	g_density = f32(density)
	if g_window == nil && surface != nil {
		win := sysa.ANativeWindow_fromSurface(env, surface)
		if win != nil { g_window = win }
	}
	if g_window == nil {
		android_log_error("surfaceChanged: no ANativeWindow")
		return
	}
	hooks := android_hooks()
	if hooks.surface_changed != nil {
		hooks.surface_changed(hooks.user, cast(rawptr)g_window, i32(width), i32(height), g_density)
	}
}

@(export)
Java_org_chiib_ChiibView_nativeOnSurfaceRedrawNeeded :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	hooks := android_hooks()
	if hooks.surface_redraw != nil { hooks.surface_redraw(hooks.user) }
}

@(export)
Java_org_chiib_ChiibView_nativeOnSurfaceDestroyed :: proc "c" (env: ^sysa.JNIEnv, clazz: sysa.jclass) {
	context = runtime.default_context()
	_ = clazz
	hooks := android_hooks()
	if hooks.surface_destroyed != nil { hooks.surface_destroyed(hooks.user) }
	if g_window != nil {
		sysa.ANativeWindow_release(g_window)
		g_window = nil
	}
	_ = env
}

@(export)
Java_org_chiib_ChiibView_nativeOnTouch :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass,
	action: sysa.jint, pointer_id: sysa.jint, tool_type: sysa.jint,
	x, y, pressure, tilt_x, tilt_y: sysa.jfloat, time_ns: sysa.jlong,
	hist_data: sysa.jfloatArray, hist_times: sysa.jlongArray,
) {
	context = runtime.default_context()
	_ = clazz
	_ = env
	act := android_touch_action(i32(action))
	ev := ui.Event{
		pos = {ui.Px(f32(x)), ui.Px(f32(y))},
		button = .Left,
		pointer_id = u32(pointer_id),
		pointer_kind = android_tool_type_to_pointer(i32(tool_type)),
		pressure = f32(pressure),
		tilt_x = f32(tilt_x),
		tilt_y = f32(tilt_y),
	}
	switch act {
	case .Down: ev.kind = .Press
	case .Move: ev.kind = .Move
	case .Up: ev.kind = .Release
	case .Cancel: ev.kind = .Pointer_Cancel
	case .None: return
	}
	_ = time_ns

	hist: [64]ui.Pointer_Sample
	hist_len := 0
	if hist_data != nil && hist_times != nil {
		n_floats := int(env->GetArrayLength(hist_data))
		n_times := int(env->GetArrayLength(hist_times))
		count := min(n_floats / 5, n_times)
		if count > 0 {
			fptr_raw := env->GetFloatArrayElements(hist_data, nil)
			tptr_raw := env->GetLongArrayElements(hist_times, nil)
			if fptr_raw != nil && tptr_raw != nil {
				fptr := cast([^]f32)fptr_raw
				tptr := cast([^]i64)tptr_raw
				c := min(count, len(hist))
				for i in 0..<c {
					off := i * 5
					hist[i] = ui.Pointer_Sample{
						pos = {ui.Px(fptr[off]), ui.Px(fptr[off + 1])},
						pressure = fptr[off + 2],
						tilt_x = fptr[off + 3],
						tilt_y = fptr[off + 4],
						time_ns = tptr[i],
					}
				}
				hist_len = c
			}
			if fptr_raw != nil { env->ReleaseFloatArrayElements(hist_data, fptr_raw, sysa.JNI_ABORT) }
			if tptr_raw != nil { env->ReleaseLongArrayElements(hist_times, tptr_raw, sysa.JNI_ABORT) }
		}
	}
	jni_emit_event(ev, hist[:hist_len])
}

@(export)
Java_org_chiib_ChiibView_nativeOnTouchPointers :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, data: sysa.jfloatArray,
) {
	context = runtime.default_context()
	_ = clazz
	if env == nil || data == nil { return }
	n_floats := int(env->GetArrayLength(data))
	count := n_floats / 5
	if count <= 0 { return }
	ptr_raw := env->GetFloatArrayElements(data, nil)
	if ptr_raw == nil { return }
	fptr := cast([^]f32)ptr_raw
	events: [16]ui.Event
	n := min(count, len(events))
	for i in 0..<n {
		off := i * 5
		id := i32(fptr[off + 0])
		tool := i32(fptr[off + 1])
		x := fptr[off + 2]
		y := fptr[off + 3]
		pressure := fptr[off + 4]
		events[i] = ui.Event{
			kind = .Move,
			pos = {ui.Px(x), ui.Px(y)},
			button = .Left,
			pointer_id = u32(id),
			pointer_kind = android_tool_type_to_pointer(tool),
			pressure = pressure,
		}
	}
	env->ReleaseFloatArrayElements(data, ptr_raw, sysa.JNI_ABORT)
	for i in 0..<n { jni_emit_event(events[i]) }
}

@(export)
Java_org_chiib_ChiibView_nativeOnCommitText :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, text_j: sysa.jstring,
) {
	context = runtime.default_context()
	_ = clazz
	text, ok := jni_get_string_alloc(env, text_j)
	if !ok { return }
	defer if len(text) > 0 { delete(transmute([]u8)text, context.allocator) }
	if len(text) == 0 { return }
	jni_emit_event(ui.Event{kind = .Ime_Preedit, text = "", ime_cursor = -1, ime_cursor_end = -1})
	jni_emit_event(ui.Event{kind = .Text, text = text})
}

@(export)
Java_org_chiib_ChiibView_nativeOnPreedit :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, text_j: sysa.jstring, cursor_byte: sysa.jint,
) {
	context = runtime.default_context()
	_ = clazz
	text, ok := jni_get_string_alloc(env, text_j)
	if !ok { return }
	defer if len(text) > 0 { delete(transmute([]u8)text, context.allocator) }
	if len(text) == 0 {
		jni_emit_event(ui.Event{kind = .Ime_Preedit, text = "", ime_cursor = -1, ime_cursor_end = -1})
		return
	}
	end := i32(cursor_byte)
	if end < 0 { end = i32(len(text)) }
	if end > i32(len(text)) { end = i32(len(text)) }
	jni_emit_event(ui.Event{
		kind = .Ime_Preedit, text = text, ime_cursor = 0, ime_cursor_end = end,
	})
}

@(export)
Java_org_chiib_ChiibView_nativeOnDeleteSurrounding :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, before_chars, after_chars: sysa.jint,
) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	if before_chars <= 0 && after_chars <= 0 {
		jni_emit_event(ui.Event{kind = .Key, code = .Backspace})
		return
	}
	jni_emit_event(ui.Event{
		kind = .Ime_Delete_Surrounding,
		before_bytes = u32(max(before_chars, 0)),
		after_bytes = u32(max(after_chars, 0)),
	})
}

@(export)
Java_org_chiib_ChiibView_nativeOnImeAction :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, action: sysa.jint,
) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	act := android_ime_action_to_ui(i32(action))
	if act != .None {
		jni_emit_event(ui.Event{kind = .Ime_Action, ime_action = act})
	}
}

@(export)
Java_org_chiib_ChiibView_nativeOnKeyEvent :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, key_code: sysa.jint, action: sysa.jint, unicode_char: sysa.jint,
) {
	context = runtime.default_context()
	_ = env
	_ = clazz
	code := android_keycode_to_ui(i32(key_code))
	ch := rune(unicode_char)
	if action == 1 { // ACTION_UP
		if code != .Unknown {
			jni_emit_event(ui.Event{kind = .Key_Up, code = code, base = ch})
		}
		return
	}
	if action != 0 { return } // ACTION_DOWN only
	if code != .Unknown {
		base := ch
		if code == .Space && base == 0 { base = ' ' }
		jni_emit_event(ui.Event{kind = .Key, code = code, base = base})
		if code != .Space { return }
	}
	if ch >= 0x20 && ch != 0x7F {
		enc, n := utf8.encode_rune(ch)
		jni_emit_event(ui.Event{kind = .Text, text = string(enc[:n])})
	}
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnDeepLink :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, juri: sysa.jstring,
) {
	context = runtime.default_context()
	_ = clazz
	if env == nil || juri == nil { return }
	uri, ok := jni_get_string_alloc(env, juri, context.temp_allocator)
	if !ok || len(uri) == 0 { return }
	hooks := android_hooks()
	if hooks.deep_link != nil {
		hooks.deep_link(hooks.user, uri)
	}
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnSaveState :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass,
) -> sysa.jbyteArray {
	context = runtime.default_context()
	_ = clazz
	if env == nil { return nil }
	hooks := android_hooks()
	if hooks.save_state == nil { return nil }
	data := hooks.save_state(hooks.user, context.temp_allocator)
	if len(data) == 0 { return nil }
	if len(data) > MAX_SAVED_STATE_BYTES {
		android_log_warn("nativeOnSaveState: payload exceeded 64 KB cap; dropped")
		return nil
	}
	arr := env->NewByteArray(sysa.jsize(len(data)))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "NewByteArray(save_state)")
		return nil
	}
	env->SetByteArrayRegion(arr, 0, sysa.jsize(len(data)), cast([^]sysa.jbyte)raw_data(data))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "SetByteArrayRegion(save_state)")
		env->DeleteLocalRef(arr)
		return nil
	}
	return arr
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnRestoreState :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, jdata: sysa.jbyteArray,
) {
	context = runtime.default_context()
	_ = clazz
	if env == nil || jdata == nil { return }
	n := int(env->GetArrayLength(jdata))
	if n <= 0 || n > MAX_SAVED_STATE_BYTES { return }
	buf := make([]u8, n, context.temp_allocator)
	env->GetByteArrayRegion(jdata, 0, sysa.jsize(n), cast([^]sysa.jbyte)raw_data(buf))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "GetByteArrayRegion(restore_state)")
		return
	}
	hooks := android_hooks()
	if hooks.restore_state != nil {
		hooks.restore_state(hooks.user, buf)
	}
}

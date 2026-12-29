#+build linux:android
package androidhost

// Android Monet Scheme_Source adapter. Reads the platform's system_* color
// resources through JNI and returns them as a Material 3 Color_Scheme.
//
// FFI / unsafe invariant (AGENTS.md): all JNI calls are confined to this file.
// The resolver attaches the calling thread via core:sys/android jni_env,
// clears every pending Java exception before returning, and owns no
// persistent Java references (PushLocalFrame/PopLocalFrame releases them).

import "core:sync"
import sysa "core:sys/android"
import ui "chiib:ui"
import m3 "chiib:widgets/material3"

@(private = "file")
Monet_Cache :: struct {
	mutex:      sync.Mutex,
	generation: u64,
	valid:      bool,
	dark:       bool,
	scheme:     m3.Color_Scheme,
}

@(private = "file")
monet_cache: Monet_Cache

@(private = "file")
monet_clear_exception :: proc(env: ^sysa.JNIEnv) -> bool {
	if env == nil { return false }
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		env->ExceptionClear()
		return true
	}
	return false
}

// monet_invalidate drops the cached Android dynamic scheme. Called on
// configuration changes and resume so a wallpaper/theme change is picked up
// on the next resolve_scheme call.
monet_invalidate :: proc "contextless" () {
	sync.mutex_lock(&monet_cache.mutex)
	monet_cache.generation += 1
	monet_cache.valid = false
	sync.mutex_unlock(&monet_cache.mutex)
}

// monet_resolution_generation returns a counter that increments whenever the
// platform dynamic palette is invalidated.
monet_resolution_generation :: proc() -> u64 {
	sync.mutex_lock(&monet_cache.mutex)
	defer sync.mutex_unlock(&monet_cache.mutex)
	return monet_cache.generation
}

@(private = "file")
monet_new_utf :: proc(env: ^sysa.JNIEnv, text: string) -> sysa.jstring {
	buf: [128]u8
	n := min(len(text), len(buf) - 1)
	for i in 0..<n { buf[i] = text[i] }
	buf[n] = 0
	s := env->NewStringUTF(cstring(raw_data(buf[:])))
	if monet_clear_exception(env) { return nil }
	return s
}

@(private = "file")
monet_packed_from_argb :: proc(argb: u32) -> ui.Packed_Color {
	r := (argb >> 16) & 0xFF
	g := (argb >> 8) & 0xFF
	b := argb & 0xFF
	a := (argb >> 24) & 0xFF
	return ui.Packed_Color(r | (g << 8) | (b << 16) | (a << 24))
}

@(private = "file")
monet_extract :: proc(dark: bool) -> (m3.Color_Scheme, bool) {
	env := sysa.jni_env()
	if env == nil { return {}, false }
	if env->PushLocalFrame(64) != 0 {
		monet_clear_exception(env)
		return {}, false
	}
	defer env->PopLocalFrame(nil)

	res_cls := env->FindClass("android/content/res/Resources")
	if res_cls == nil || monet_clear_exception(env) { return {}, false }
	get_system := env->GetStaticMethodID(res_cls, "getSystem", "()Landroid/content/res/Resources;")
	if get_system == nil || monet_clear_exception(env) { return {}, false }
	resources := env->CallStaticObjectMethodA(res_cls, get_system, nil)
	if resources == nil || monet_clear_exception(env) { return {}, false }

	get_identifier := env->GetMethodID(res_cls, "getIdentifier", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)I")
	get_color := env->GetMethodID(res_cls, "getColor", "(ILandroid/content/res/Resources$Theme;)I")
	if get_identifier == nil || get_color == nil || monet_clear_exception(env) {
		return {}, false
	}
	def_type := monet_new_utf(env, "color")
	def_pkg := monet_new_utf(env, "android")
	if def_type == nil || def_pkg == nil { return {}, false }

	names := MONET_LIGHT_RESOURCES
	if dark { names = MONET_DARK_RESOURCES }
	colors: [49]ui.Packed_Color
	for i in 0..<49 {
		name := monet_new_utf(env, names[i])
		if name == nil { return {}, false }
		id_args := [3]sysa.jvalue{
			{l = sysa.jobject(name)},
			{l = sysa.jobject(def_type)},
			{l = sysa.jobject(def_pkg)},
		}
		id := env->CallIntMethodA(resources, get_identifier, raw_data(id_args[:]))
		env->DeleteLocalRef(name)
		if monet_clear_exception(env) || id == 0 { return {}, false }
		color_args := [2]sysa.jvalue{
			{i = sysa.jint(id)},
			{l = nil},
		}
		argb := env->CallIntMethodA(resources, get_color, raw_data(color_args[:]))
		if monet_clear_exception(env) { return {}, false }
		colors[i] = monet_packed_from_argb(u32(argb))
	}
	return monet_scheme(colors), true
}

@(private = "file")
monet_resolve_proc :: proc(user: rawptr, opts: m3.Scheme_Options) -> (m3.Color_Scheme, bool) {
	_ = user
	// Platform Monet resources only provide the standard contrast family;
	// medium/high contrast fall back to exact seed generation.
	if opts.contrast != .Standard { return {}, false }
	sync.mutex_lock(&monet_cache.mutex)
	if monet_cache.valid && monet_cache.dark == opts.dark {
		scheme := monet_cache.scheme
		sync.mutex_unlock(&monet_cache.mutex)
		return scheme, true
	}
	gen := monet_cache.generation
	sync.mutex_unlock(&monet_cache.mutex)
	scheme, ok := monet_extract(opts.dark)
	if !ok { return {}, false }
	sync.mutex_lock(&monet_cache.mutex)
	if monet_cache.generation == gen {
		monet_cache.scheme = scheme
		monet_cache.dark = opts.dark
		monet_cache.valid = true
	}
	sync.mutex_unlock(&monet_cache.mutex)
	return scheme, true
}

@(private = "file")
monet_source_state: u8

// monet_scheme_source returns an app-owned Material 3 Scheme_Source backed by
// Android's system dynamic colors. Pass it to material3.resolve_scheme;
// configuration/resume changes invalidate the cache automatically.
monet_scheme_source :: proc "contextless" () -> m3.Scheme_Source {
	return m3.Scheme_Source{user = &monet_source_state, resolve = monet_resolve_proc}
}

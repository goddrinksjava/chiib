#+build linux:android
package androidhost

// JNI wrappers for static methods on `org.chiib.ChiibBridge`.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all JNI lookups and
// calls into `ChiibBridge` live here and run on the Android UI thread using
// `g_env` and `g_activity` established during `nativeOnCreate`. Local JNI
// references are deleted before return and Java exceptions are cleared.

import "core:mem"
import sysa "core:sys/android"

@(private = "file")
bridge_class :: proc(env: ^sysa.JNIEnv) -> sysa.jclass {
	if env == nil { return nil }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "LoadClass(ChiibBridge)")
		if cls != nil { env->DeleteLocalRef(cls) }
		return nil
	}
	return cls
}

@(private = "file")
jni_opt_string :: proc(env: ^sysa.JNIEnv, s: string) -> sysa.jstring {
	if len(s) == 0 { return nil }
	return jni_new_string(env, s)
}

// bridge_open_url launches `ACTION_VIEW` for `url` via `ChiibBridge.openUrl`.
bridge_open_url :: proc(url: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "openUrl", "(Landroid/app/Activity;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "openUrl"); return false }
	jurl := jni_new_string(env, url)
	defer if jurl != nil { env->DeleteLocalRef(jurl) }
	args := [2]sysa.jvalue{{l = g_activity}, {l = jurl}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "openUrl")
		return false
	}
	return ok
}

// bridge_open_app_settings opens Android's application details settings page.
bridge_open_app_settings :: proc() -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "openAppSettings", "(Landroid/app/Activity;)Z")
	if mid == nil { jni_clear_exception(env, "openAppSettings"); return false }
	args := [1]sysa.jvalue{{l = g_activity}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "openAppSettings")
		return false
	}
	return ok
}

// bridge_start_activity launches an Android Intent via `ChiibBridge.startActivity`.
bridge_start_activity :: proc(action, uri, pkg, component, mime: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "startActivity",
		"(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "startActivity"); return false }
	ja := jni_opt_string(env, action); defer if ja != nil { env->DeleteLocalRef(ja) }
	ju := jni_opt_string(env, uri);    defer if ju != nil { env->DeleteLocalRef(ju) }
	jp := jni_opt_string(env, pkg);    defer if jp != nil { env->DeleteLocalRef(jp) }
	jc := jni_opt_string(env, component); defer if jc != nil { env->DeleteLocalRef(jc) }
	jm := jni_opt_string(env, mime);   defer if jm != nil { env->DeleteLocalRef(jm) }
	args := [6]sysa.jvalue{{l = g_activity}, {l = ja}, {l = ju}, {l = jp}, {l = jc}, {l = jm}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "startActivity")
		return false
	}
	return ok
}

// bridge_share_text opens Android's share sheet via `ChiibBridge.shareText`.
bridge_share_text :: proc(text, title: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "shareText", "(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "shareText"); return false }
	jt := jni_new_string(env, text);    defer if jt != nil { env->DeleteLocalRef(jt) }
	jti := jni_opt_string(env, title);  defer if jti != nil { env->DeleteLocalRef(jti) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = jt}, {l = jti}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "shareText")
		return false
	}
	return ok
}

// bridge_haptic_impact triggers a predefined Android haptic effect.
bridge_haptic_impact :: proc(kind: i32) {
	env := g_env
	if env == nil || g_activity == nil { return }
	cls := bridge_class(env)
	if cls == nil { return }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "hapticImpact", "(Landroid/app/Activity;I)V")
	if mid == nil { jni_clear_exception(env, "hapticImpact"); return }
	args := [2]sysa.jvalue{{l = g_activity}, {i = sysa.jint(kind)}}
	env->CallStaticVoidMethodA(cls, mid, raw_data(args[:]))
	jni_clear_exception(env, "hapticImpact")
}

// bridge_haptic_vibrate vibrates for `ms` milliseconds.
bridge_haptic_vibrate :: proc(ms: i32) {
	env := g_env
	if env == nil || g_activity == nil { return }
	cls := bridge_class(env)
	if cls == nil { return }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "hapticVibrate", "(Landroid/app/Activity;I)V")
	if mid == nil { jni_clear_exception(env, "hapticVibrate"); return }
	args := [2]sysa.jvalue{{l = g_activity}, {i = sysa.jint(ms)}}
	env->CallStaticVoidMethodA(cls, mid, raw_data(args[:]))
	jni_clear_exception(env, "hapticVibrate")
}

// bridge_check_permission returns 0=Granted, 1=Denied, 2=Permanently_Denied.
bridge_check_permission :: proc(android_perm: string) -> i32 {
	env := g_env
	if env == nil || g_activity == nil || len(android_perm) == 0 { return 1 }
	cls := bridge_class(env)
	if cls == nil { return 1 }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "checkPermission", "(Landroid/app/Activity;Ljava/lang/String;)I")
	if mid == nil { jni_clear_exception(env, "checkPermission"); return 1 }
	jp := jni_new_string(env, android_perm)
	defer if jp != nil { env->DeleteLocalRef(jp) }
	args := [2]sysa.jvalue{{l = g_activity}, {l = jp}}
	res := i32(env->CallStaticIntMethodA(cls, mid, raw_data(args[:])))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "checkPermission")
		return 1
	}
	return res
}

// bridge_request_permission prompts the Android runtime permission dialog.
bridge_request_permission :: proc(android_perm: string, req_code: i32) {
	env := g_env
	if env == nil || g_activity == nil || len(android_perm) == 0 { return }
	cls := bridge_class(env)
	if cls == nil { return }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "requestPermission", "(Landroid/app/Activity;Ljava/lang/String;I)V")
	if mid == nil { jni_clear_exception(env, "requestPermission"); return }
	jp := jni_new_string(env, android_perm)
	defer if jp != nil { env->DeleteLocalRef(jp) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = jp}, {i = sysa.jint(req_code)}}
	env->CallStaticVoidMethodA(cls, mid, raw_data(args[:]))
	jni_clear_exception(env, "requestPermission")
}

// bridge_show_notification posts a local Android notification with optional
// channel, importance, tap deep-link PendingIntent, group, and delay.
bridge_show_notification :: proc(
	id: i32, title, body, channel_id, channel_name: string,
	importance: i32, deep_link, group_key: string, delay_ms: i64,
) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "showNotification",
		"(Landroid/app/Activity;ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;ILjava/lang/String;Ljava/lang/String;J)Z")
	if mid == nil { jni_clear_exception(env, "showNotification"); return false }
	jt := jni_new_string(env, title);          defer if jt != nil { env->DeleteLocalRef(jt) }
	jb := jni_new_string(env, body);           defer if jb != nil { env->DeleteLocalRef(jb) }
	jci := jni_opt_string(env, channel_id);    defer if jci != nil { env->DeleteLocalRef(jci) }
	jcn := jni_opt_string(env, channel_name);  defer if jcn != nil { env->DeleteLocalRef(jcn) }
	jdl := jni_opt_string(env, deep_link);     defer if jdl != nil { env->DeleteLocalRef(jdl) }
	jgk := jni_opt_string(env, group_key);     defer if jgk != nil { env->DeleteLocalRef(jgk) }
	args := [10]sysa.jvalue{
		{l = g_activity},
		{i = sysa.jint(id)},
		{l = jt},
		{l = jb},
		{l = jci},
		{l = jcn},
		{i = sysa.jint(importance)},
		{l = jdl},
		{l = jgk},
		{j = sysa.jlong(delay_ms)},
	}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "showNotification")
		return false
	}
	return ok
}

// bridge_cancel_notification cancels a posted notification by integer ID.
bridge_cancel_notification :: proc(id: i32) {
	env := g_env
	if env == nil || g_activity == nil { return }
	cls := bridge_class(env)
	if cls == nil { return }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "cancelNotification", "(Landroid/app/Activity;I)V")
	if mid == nil { jni_clear_exception(env, "cancelNotification"); return }
	args := [2]sysa.jvalue{{l = g_activity}, {i = sysa.jint(id)}}
	env->CallStaticVoidMethodA(cls, mid, raw_data(args[:]))
	jni_clear_exception(env, "cancelNotification")
}

// bridge_device_model returns the Android manufacturer + model string.
bridge_device_model :: proc(allocator := context.allocator) -> string {
	env := g_env
	if env == nil { return "" }
	cls := bridge_class(env)
	if cls == nil { return "" }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "getDeviceModel", "()Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "getDeviceModel"); return "" }
	js := cast(sysa.jstring)env->CallStaticObjectMethodA(cls, mid, nil)
	if js == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "getDeviceModel")
		if js != nil { env->DeleteLocalRef(js) }
		return ""
	}
	defer env->DeleteLocalRef(js)
	s, _ := jni_get_string_alloc(env, js, allocator)
	return s
}

// bridge_os_version returns `"Android <release> (API <sdk>)"`.
bridge_os_version :: proc(allocator := context.allocator) -> string {
	env := g_env
	if env == nil { return "" }
	cls := bridge_class(env)
	if cls == nil { return "" }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "getOsVersion", "()Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "getOsVersion"); return "" }
	js := cast(sysa.jstring)env->CallStaticObjectMethodA(cls, mid, nil)
	if js == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "getOsVersion")
		if js != nil { env->DeleteLocalRef(js) }
		return ""
	}
	defer env->DeleteLocalRef(js)
	s, _ := jni_get_string_alloc(env, js, allocator)
	return s
}

// bridge_battery_percent returns 0..100 or -1 when unavailable.
bridge_battery_percent :: proc() -> i32 {
	env := g_env
	if env == nil || g_activity == nil { return -1 }
	cls := bridge_class(env)
	if cls == nil { return -1 }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "getBatteryPercent", "(Landroid/app/Activity;)I")
	if mid == nil { jni_clear_exception(env, "getBatteryPercent"); return -1 }
	args := [1]sysa.jvalue{{l = g_activity}}
	v := i32(env->CallStaticIntMethodA(cls, mid, raw_data(args[:])))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "getBatteryPercent")
		return -1
	}
	return v
}

// bridge_is_charging reports whether the device is charging or full.
bridge_is_charging :: proc() -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "isCharging", "(Landroid/app/Activity;)Z")
	if mid == nil { jni_clear_exception(env, "isCharging"); return false }
	args := [1]sysa.jvalue{{l = g_activity}}
	v := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "isCharging")
		return false
	}
	return v
}

// bridge_network_type returns 0=unknown, 1=none, 2=wifi, 3=cellular, 4=ethernet.
bridge_network_type :: proc() -> i32 {
	env := g_env
	if env == nil || g_activity == nil { return 0 }
	cls := bridge_class(env)
	if cls == nil { return 0 }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "getNetworkType", "(Landroid/app/Activity;)I")
	if mid == nil { jni_clear_exception(env, "getNetworkType"); return 0 }
	args := [1]sysa.jvalue{{l = g_activity}}
	v := i32(env->CallStaticIntMethodA(cls, mid, raw_data(args[:])))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "getNetworkType")
		return 0
	}
	return v
}

// bridge_secure_set stores an AES-GCM encrypted value in Android KeyStore.
bridge_secure_set :: proc(ns, key, val: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "secureSet",
		"(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "secureSet"); return false }
	jn := jni_opt_string(env, ns);  defer if jn != nil { env->DeleteLocalRef(jn) }
	jk := jni_new_string(env, key); defer if jk != nil { env->DeleteLocalRef(jk) }
	jv := jni_new_string(env, val); defer if jv != nil { env->DeleteLocalRef(jv) }
	args := [4]sysa.jvalue{{l = g_activity}, {l = jn}, {l = jk}, {l = jv}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "secureSet")
		return false
	}
	return ok
}

// bridge_secure_get reads and decrypts a value from Android KeyStore.
bridge_secure_get :: proc(ns, key: string, allocator := context.allocator) -> (string, bool) {
	env := g_env
	if env == nil || g_activity == nil { return "", false }
	cls := bridge_class(env)
	if cls == nil { return "", false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "secureGet",
		"(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "secureGet"); return "", false }
	jn := jni_opt_string(env, ns);  defer if jn != nil { env->DeleteLocalRef(jn) }
	jk := jni_new_string(env, key); defer if jk != nil { env->DeleteLocalRef(jk) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = jn}, {l = jk}}
	js := cast(sysa.jstring)env->CallStaticObjectMethodA(cls, mid, raw_data(args[:]))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "secureGet")
		if js != nil { env->DeleteLocalRef(js) }
		return "", false
	}
	if js == nil { return "", false }
	defer env->DeleteLocalRef(js)
	return jni_get_string_alloc(env, js, allocator)
}

// bridge_secure_delete removes a key from Android KeyStore-backed prefs.
bridge_secure_delete :: proc(ns, key: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "secureDelete",
		"(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "secureDelete"); return false }
	jn := jni_opt_string(env, ns);  defer if jn != nil { env->DeleteLocalRef(jn) }
	jk := jni_new_string(env, key); defer if jk != nil { env->DeleteLocalRef(jk) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = jn}, {l = jk}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "secureDelete")
		return false
	}
	return ok
}

#+build linux:android
package androidhost

// JNI bridge for Android Storage Access Framework (`content://` document &
// tree URIs) and async `ChiibActivity.launchFilePicker` / `onActivityResult`.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all JNI calls into
// `ChiibBridge` SAF methods and `ChiibActivity.launchFilePicker` live here.
// `bridge_open_content_fd` returns a detached Linux `fd` owned by the caller.

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import sysa "core:sys/android"

// File_Pick_Callback receives async picker completions from
// `ChiibActivity.onActivityResult` on the Android UI thread.
File_Pick_Callback :: proc(user: rawptr, req_id: u64, kind: i32, cancelled: bool, uris: []string)

@(private = "file")
g_pick_cb: File_Pick_Callback

@(private = "file")
g_pick_user: rawptr

// android_set_file_pick_callback installs the receiver for async SAF picker
// completions.
android_set_file_pick_callback :: proc(cb: File_Pick_Callback, user: rawptr) {
	g_pick_cb = cb
	g_pick_user = user
}

@(export)
Java_org_chiib_ChiibActivity_nativeOnFilePickResult :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass,
	req_id: sysa.jlong, kind: sysa.jint, cancelled: sysa.jboolean, juris: sysa.jobjectArray,
) {
	context = runtime.default_context()
	_ = clazz
	if g_pick_cb == nil { return }
	uris: []string
	if env != nil && juris != nil && cancelled == 0 {
		n := int(env->GetArrayLength(juris))
		if n > 0 {
			arr := make([]string, n, context.temp_allocator)
			count := 0
			for i in 0 ..< n {
				js := cast(sysa.jstring)env->GetObjectArrayElement(juris, sysa.jsize(i))
				if js != nil {
					if s, ok := jni_get_string_alloc(env, js, context.temp_allocator); ok && len(s) > 0 {
						arr[count] = s
						count += 1
					}
					env->DeleteLocalRef(js)
				}
			}
			uris = arr[:count]
		}
	}
	g_pick_cb(g_pick_user, u64(req_id), i32(kind), cancelled != 0, uris)
}

// bridge_launch_file_picker triggers `ChiibActivity.launchFilePicker`.
bridge_launch_file_picker :: proc(
	req_id: u64, kind: i32, multi: bool,
	mime_types: []string, suggested_name: string, persist: bool,
) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := env->GetObjectClass(g_activity)
	if cls == nil { jni_clear_exception(env, "GetObjectClass(picker)"); return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetMethodID(cls, "launchFilePicker", "(JIZ[Ljava/lang/String;Ljava/lang/String;Z)Z")
	if mid == nil { jni_clear_exception(env, "GetMethodID(launchFilePicker)"); return false }

	jmimes: sysa.jobjectArray = nil
	if len(mime_types) > 0 {
		str_cls := env->FindClass("java/lang/String")
		if str_cls != nil {
			jmimes = env->NewObjectArray(sysa.jsize(len(mime_types)), str_cls, nil)
			if jmimes != nil {
				for m, i in mime_types {
					jm := jni_new_string(env, m)
					if jm != nil {
						env->SetObjectArrayElement(jmimes, sysa.jsize(i), jm)
						env->DeleteLocalRef(jm)
					}
				}
			}
			env->DeleteLocalRef(str_cls)
		}
	}
	defer if jmimes != nil { env->DeleteLocalRef(jmimes) }

	jsug := len(suggested_name) > 0 ? jni_new_string(env, suggested_name) : nil
	defer if jsug != nil { env->DeleteLocalRef(jsug) }

	args := [6]sysa.jvalue{
		{j = sysa.jlong(req_id)},
		{i = sysa.jint(kind)},
		{z = multi ? sysa.jboolean(1) : sysa.jboolean(0)},
		{l = jmimes},
		{l = jsug},
		{z = persist ? sysa.jboolean(1) : sysa.jboolean(0)},
	}
	ok := env->CallBooleanMethodA(g_activity, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "launchFilePicker")
		return false
	}
	return ok
}

// bridge_open_content_fd returns a detached Linux fd for `uri`, or -1 on error.
bridge_open_content_fd :: proc(uri, mode: string) -> i32 {
	env := g_env
	if env == nil || g_activity == nil { return -1 }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return -1 }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "openContentFd", "(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;)I")
	if mid == nil { jni_clear_exception(env, "openContentFd"); return -1 }
	ju := jni_new_string(env, uri);  defer if ju != nil { env->DeleteLocalRef(ju) }
	jm := jni_new_string(env, mode); defer if jm != nil { env->DeleteLocalRef(jm) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = ju}, {l = jm}}
	fd := i32(env->CallStaticIntMethodA(cls, mid, raw_data(args[:])))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "openContentFd")
		return -1
	}
	return fd
}

// Saf_Stat mirrors `capabilities.Uri_Stat` without importing `capabilities`.
Saf_Stat :: struct {
	display_name: string,
	mime_type:    string,
	size:         i64,
	is_dir:       bool,
}

// Saf_Entry mirrors `capabilities.Uri_Entry`.
Saf_Entry :: struct {
	uri:          string,
	display_name: string,
	mime_type:    string,
	size:         i64,
	is_dir:       bool,
}

@(private = "file")
jni_array_str :: proc(env: ^sysa.JNIEnv, arr: sysa.jobjectArray, idx: int, al: mem.Allocator) -> string {
	js := cast(sysa.jstring)env->GetObjectArrayElement(arr, sysa.jsize(idx))
	if js == nil { return "" }
	defer env->DeleteLocalRef(js)
	s, _ := jni_get_string_alloc(env, js, al)
	return s
}

// bridge_stat_uri queries display_name, mime_type, size, and is_dir for `uri`.
bridge_stat_uri :: proc(uri: string, allocator := context.allocator) -> (Saf_Stat, bool) {
	env := g_env
	if env == nil || g_activity == nil { return {}, false }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return {}, false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "statUri", "(Landroid/app/Activity;Ljava/lang/String;)[Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "statUri"); return {}, false }
	ju := jni_new_string(env, uri); defer if ju != nil { env->DeleteLocalRef(ju) }
	args := [2]sysa.jvalue{{l = g_activity}, {l = ju}}
	arr := cast(sysa.jobjectArray)env->CallStaticObjectMethodA(cls, mid, raw_data(args[:]))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "statUri")
		if arr != nil { env->DeleteLocalRef(arr) }
		return {}, false
	}
	defer env->DeleteLocalRef(arr)
	if int(env->GetArrayLength(arr)) < 4 { return {}, false }
	size_s := jni_array_str(env, arr, 2, context.temp_allocator)
	dir_s := jni_array_str(env, arr, 3, context.temp_allocator)
	sz, ok_sz := strconv.parse_i64(size_s)
	if !ok_sz { sz = -1 }
	return Saf_Stat{
		display_name = jni_array_str(env, arr, 0, allocator),
		mime_type    = jni_array_str(env, arr, 1, allocator),
		size         = sz,
		is_dir       = dir_s == "1",
	}, true
}

// bridge_list_tree lists direct children of an Android SAF tree/document URI.
bridge_list_tree :: proc(tree_uri: string, allocator := context.allocator) -> ([]Saf_Entry, bool) {
	env := g_env
	if env == nil || g_activity == nil { return nil, false }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return nil, false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "listTree", "(Landroid/app/Activity;Ljava/lang/String;)[Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "listTree"); return nil, false }
	ju := jni_new_string(env, tree_uri); defer if ju != nil { env->DeleteLocalRef(ju) }
	args := [2]sysa.jvalue{{l = g_activity}, {l = ju}}
	arr := cast(sysa.jobjectArray)env->CallStaticObjectMethodA(cls, mid, raw_data(args[:]))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "listTree")
		if arr != nil { env->DeleteLocalRef(arr) }
		return nil, false
	}
	defer env->DeleteLocalRef(arr)
	n := int(env->GetArrayLength(arr))
	count := n / 5
	out := make([]Saf_Entry, count, allocator)
	for i in 0 ..< count {
		base := i * 5
		size_s := jni_array_str(env, arr, base + 3, context.temp_allocator)
		dir_s := jni_array_str(env, arr, base + 4, context.temp_allocator)
		sz, ok_sz := strconv.parse_i64(size_s)
		if !ok_sz { sz = -1 }
		out[i] = Saf_Entry{
			uri          = jni_array_str(env, arr, base + 0, allocator),
			display_name = jni_array_str(env, arr, base + 1, allocator),
			mime_type    = jni_array_str(env, arr, base + 2, allocator),
			size         = sz,
			is_dir       = dir_s == "1",
		}
	}
	return out, true
}

// bridge_create_document creates a file or subdirectory inside a SAF tree URI.
bridge_create_document :: proc(tree_uri, name, mime_type: string, allocator := context.allocator) -> (string, bool) {
	env := g_env
	if env == nil || g_activity == nil { return "", false }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return "", false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "createDocument",
		"(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;")
	if mid == nil { jni_clear_exception(env, "createDocument"); return "", false }
	jt := jni_new_string(env, tree_uri);  defer if jt != nil { env->DeleteLocalRef(jt) }
	jn := jni_new_string(env, name);      defer if jn != nil { env->DeleteLocalRef(jn) }
	jm := jni_new_string(env, mime_type); defer if jm != nil { env->DeleteLocalRef(jm) }
	args := [4]sysa.jvalue{{l = g_activity}, {l = jt}, {l = jn}, {l = jm}}
	js := cast(sysa.jstring)env->CallStaticObjectMethodA(cls, mid, raw_data(args[:]))
	if js == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "createDocument")
		if js != nil { env->DeleteLocalRef(js) }
		return "", false
	}
	defer env->DeleteLocalRef(js)
	return jni_get_string_alloc(env, js, allocator)
}

// bridge_delete_document deletes a SAF document URI.
bridge_delete_document :: proc(uri: string) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "deleteDocument", "(Landroid/app/Activity;Ljava/lang/String;)Z")
	if mid == nil { jni_clear_exception(env, "deleteDocument"); return false }
	ju := jni_new_string(env, uri); defer if ju != nil { env->DeleteLocalRef(ju) }
	args := [2]sysa.jvalue{{l = g_activity}, {l = ju}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "deleteDocument")
		return false
	}
	return ok
}

// bridge_persist_uri_permission takes persistable read (and optionally write)
// permission on a SAF URI.
bridge_persist_uri_permission :: proc(uri: string, write: bool) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil { jni_clear_exception(env, "LoadClass(ChiibBridge)"); return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "persistUriPermission", "(Landroid/app/Activity;Ljava/lang/String;Z)Z")
	if mid == nil { jni_clear_exception(env, "persistUriPermission"); return false }
	ju := jni_new_string(env, uri); defer if ju != nil { env->DeleteLocalRef(ju) }
	args := [3]sysa.jvalue{{l = g_activity}, {l = ju}, {z = write ? sysa.jboolean(1) : sysa.jboolean(0)}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "persistUriPermission")
		return false
	}
	return ok
}

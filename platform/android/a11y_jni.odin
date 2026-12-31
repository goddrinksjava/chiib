#+build linux:android
package androidhost

// JNI exports for `ChiibView`'s `AccessibilityNodeProvider` bridge over `ui.sem`.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all exported JNI entry
// points run on the Android UI thread, reset `context` to
// `runtime.default_context()`, read the last walked `ui.Context` semantic
// snapshot via `hooks.a11y_ctx`, and queue actions on `ui.Context` followed by
// `android_activity_schedule_frame(0)`.

import "base:runtime"
import sysa "core:sys/android"
import ui "chiib:ui"

@(private = "file")
active_a11y_ctx :: proc() -> ^ui.Context {
	hooks := android_hooks()
	if hooks.a11y_ctx == nil { return nil }
	return hooks.a11y_ctx(hooks.user)
}

@(export)
Java_org_chiib_ChiibView_nativeA11yNodeCount :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass,
) -> sysa.jint {
	context = runtime.default_context()
	_, _ = env, clazz
	ctx := active_a11y_ctx()
	return sysa.jint(len(ui.sem_entries(ctx)))
}

@(export)
Java_org_chiib_ChiibView_nativeA11yChildren :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, parent_id: sysa.jint,
) -> sysa.jintArray {
	context = runtime.default_context()
	_ = clazz
	if env == nil { return nil }
	ctx := active_a11y_ctx()
	kids := a11y_children(ctx, i32(parent_id), context.temp_allocator)
	arr := env->NewIntArray(sysa.jsize(len(kids)))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "NewIntArray(a11y_children)")
		return nil
	}
	if len(kids) > 0 {
		env->SetIntArrayRegion(arr, 0, sysa.jsize(len(kids)), cast([^]sysa.jint)raw_data(kids))
		if env->ExceptionCheck() != sysa.JNI_FALSE {
			jni_clear_exception(env, "SetIntArrayRegion(a11y_children)")
			env->DeleteLocalRef(arr)
			return nil
		}
	}
	return arr
}

// Returns 7 ints: [parent_idx, role, states_u16, left, top, right, bottom].
@(export)
Java_org_chiib_ChiibView_nativeA11yNodeMeta :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, virtual_id: sysa.jint,
) -> sysa.jintArray {
	context = runtime.default_context()
	_ = clazz
	if env == nil || virtual_id < 0 { return nil }
	ctx := active_a11y_ctx()
	entries := ui.sem_entries(ctx)
	if int(virtual_id) >= len(entries) { return nil }
	e := entries[virtual_id]
	meta := [7]sysa.jint{
		sysa.jint(e.parent_idx),
		sysa.jint(u8(e.role)),
		sysa.jint(transmute(u16)e.states),
		sysa.jint(e.rect.x),
		sysa.jint(e.rect.y),
		sysa.jint(e.rect.x + e.rect.w),
		sysa.jint(e.rect.y + e.rect.h),
	}
	arr := env->NewIntArray(7)
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "NewIntArray(a11y_meta)")
		return nil
	}
	env->SetIntArrayRegion(arr, 0, 7, raw_data(meta[:]))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "SetIntArrayRegion(a11y_meta)")
		env->DeleteLocalRef(arr)
		return nil
	}
	return arr
}

// Returns String[3]: [label, value, description].
@(export)
Java_org_chiib_ChiibView_nativeA11yNodeStrings :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, virtual_id: sysa.jint,
) -> sysa.jobjectArray {
	context = runtime.default_context()
	_ = clazz
	if env == nil || virtual_id < 0 { return nil }
	ctx := active_a11y_ctx()
	entries := ui.sem_entries(ctx)
	if int(virtual_id) >= len(entries) { return nil }
	e := entries[virtual_id]

	str_cls := env->FindClass("java/lang/String")
	if str_cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "FindClass(String)")
		return nil
	}
	defer env->DeleteLocalRef(str_cls)

	arr := env->NewObjectArray(3, str_cls, nil)
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "NewObjectArray(a11y_strings)")
		return nil
	}
	vals := [3]string{
		ui.sem_label(ctx, e),
		ui.sem_value(ctx, e),
		ui.sem_description(ctx, e),
	}
	for s, i in vals {
		if len(s) == 0 { continue }
		js := jni_new_string(env, s)
		if js != nil {
			env->SetObjectArrayElement(arr, sysa.jsize(i), js)
			env->DeleteLocalRef(js)
		}
	}
	return arr
}

@(export)
Java_org_chiib_ChiibView_nativeA11yHitTest :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, x: sysa.jfloat, y: sysa.jfloat,
) -> sysa.jint {
	context = runtime.default_context()
	_, _ = env, clazz
	ctx := active_a11y_ctx()
	return sysa.jint(a11y_hit_test(ctx, f32(x), f32(y)))
}

@(export)
Java_org_chiib_ChiibView_nativeA11yPerformAction :: proc "c" (
	env: ^sysa.JNIEnv, clazz: sysa.jclass, virtual_id: sysa.jint, action: sysa.jint, jarg: sysa.jstring,
) -> sysa.jboolean {
	context = runtime.default_context()
	_ = clazz
	ctx := active_a11y_ctx()
	if ctx == nil { return 0 }
	arg_text := ""
	if env != nil && jarg != nil {
		if s, ok := jni_get_string_alloc(env, jarg, context.temp_allocator); ok {
			arg_text = s
		}
	}
	act := a11y_action_from_android(i32(action))
	if !a11y_perform_action(ctx, i32(virtual_id), act, arg_text) {
		return 0
	}
	android_activity_schedule_frame(0)
	return 1
}

#+build linux:android
package androidhost

// JNI bridge for Android live connectivity (`ConnectivityManager.NetworkCallback`)
// and persistent background jobs (`JobScheduler` + `ChiibJobService`).
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all JNI calls into
// `ChiibBridge` connectivity/job methods and `ChiibJobService` exported native
// entry points live here. `nativeRunBackgroundJob` executes on a dedicated
// Java worker thread and may run in a cold-started process with no `Activity`;
// it initializes `platform.app_dirs`, `g_assets`, and locale from the
// Application `Context` before dispatching into Odin.

import "base:runtime"
import "core:sync"
import sysa "core:sys/android"

// Connectivity_Callback receives packed connectivity snapshots from
// `ChiibBridge`'s `NetworkCallback` on an Android connectivity thread.
Connectivity_Callback :: proc(user: rawptr, net_type: i32, metered: bool, validated: bool)

// Bg_Job_Dispatcher executes a scheduled background job on a worker thread.
// Returns 0 = Success, 1 = Retry, 2 = Failure.
Bg_Job_Dispatcher :: proc(id: string, payload: string, cancelled: ^bool) -> i32

@(private = "file")
g_conn_mu: sync.Mutex
@(private = "file")
g_conn_cb: Connectivity_Callback
@(private = "file")
g_conn_user: rawptr

@(private = "file")
g_bg_mu: sync.Mutex
@(private = "file")
g_bg_dispatcher: Bg_Job_Dispatcher

@(private = "file")
Active_Job :: struct {
	job_id:    i32,
	cancelled: ^bool,
}

@(private = "file")
g_active_jobs_mu: sync.Mutex
@(private = "file")
g_active_jobs: [dynamic]Active_Job

// android_set_connectivity_callback installs the receiver for live
// `ConnectivityManager.NetworkCallback` events.
android_set_connectivity_callback :: proc(cb: Connectivity_Callback, user: rawptr) {
	sync.mutex_lock(&g_conn_mu)
	g_conn_cb = cb
	g_conn_user = user
	sync.mutex_unlock(&g_conn_mu)
}

// android_set_bg_job_dispatcher installs the process-wide dispatcher invoked
// by `ChiibJobService.onStartJob`.
android_set_bg_job_dispatcher :: proc "contextless" (fn: Bg_Job_Dispatcher) {
	sync.mutex_lock(&g_bg_mu)
	g_bg_dispatcher = fn
	sync.mutex_unlock(&g_bg_mu)
}

@(private = "file")
jobs_bridge_class :: proc(env: ^sysa.JNIEnv) -> sysa.jclass {
	if env == nil { return nil }
	cls := android_load_class(env, "org/chiib/ChiibBridge")
	if cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "LoadClass(ChiibBridge)")
		if cls != nil { env->DeleteLocalRef(cls) }
		return nil
	}
	return cls
}

@(export)
Java_org_chiib_ChiibBridge_nativeOnConnectivityChanged :: proc "c" (
	env: ^sysa.JNIEnv,
	cls: sysa.jclass,
	packed: sysa.jint,
) {
	context = runtime.default_context()
	_, _ = env, cls
	sync.mutex_lock(&g_conn_mu)
	cb := g_conn_cb
	user := g_conn_user
	sync.mutex_unlock(&g_conn_mu)
	if cb == nil { return }
	p := i32(packed)
	net_type := p & 0xF
	metered := (p & 16) != 0
	validated := (p & 32) != 0
	cb(user, net_type, metered, validated)
}

@(export)
Java_org_chiib_ChiibJobService_nativeRunBackgroundJob :: proc "c" (
	env: ^sysa.JNIEnv,
	cls: sysa.jclass,
	app_ctx: sysa.jobject,
	assets: sysa.jobject,
	jid: sysa.jstring,
	jpayload: sysa.jstring,
	job_id: sysa.jint,
) -> sysa.jint {
	context = runtime.default_context()
	_ = cls
	if env == nil { return 2 }

	// Cold-start headless initialization: make app_dirs, assets, and locale
	// available even when no ChiibActivity exists.
	if app_ctx != nil {
		jni_init_app_dirs(env, app_ctx)
	}
	if assets != nil && g_assets == nil {
		g_assets = sysa.AAssetManager_fromJava(env, assets)
	}
	jni_sync_system_locale(env)

	id, _ := jni_get_string_alloc(env, jid, context.allocator)
	defer delete(id)
	payload, _ := jni_get_string_alloc(env, jpayload, context.allocator)
	defer delete(payload)

	cancelled := new(bool)
	defer free(cancelled)
	sync.mutex_lock(&g_active_jobs_mu)
	append(&g_active_jobs, Active_Job{job_id = i32(job_id), cancelled = cancelled})
	sync.mutex_unlock(&g_active_jobs_mu)

	defer {
		sync.mutex_lock(&g_active_jobs_mu)
		for aj, i in g_active_jobs {
			if aj.cancelled == cancelled {
				unordered_remove(&g_active_jobs, i)
				break
			}
		}
		sync.mutex_unlock(&g_active_jobs_mu)
	}

	sync.mutex_lock(&g_bg_mu)
	disp := g_bg_dispatcher
	sync.mutex_unlock(&g_bg_mu)
	if disp == nil { return 2 }
	return sysa.jint(disp(id, payload, cancelled))
}

@(export)
Java_org_chiib_ChiibJobService_nativeCancelBackgroundJob :: proc "c" (
	env: ^sysa.JNIEnv,
	cls: sysa.jclass,
	job_id: sysa.jint,
) {
	context = runtime.default_context()
	_, _ = env, cls
	sync.mutex_lock(&g_active_jobs_mu)
	for aj in g_active_jobs {
		if aj.job_id == i32(job_id) && aj.cancelled != nil {
			sync.atomic_store_explicit(aj.cancelled, true, .Release)
		}
	}
	sync.mutex_unlock(&g_active_jobs_mu)
}

// bridge_query_connectivity performs a one-shot connectivity query via
// `ChiibBridge.queryConnectivity`.
bridge_query_connectivity :: proc() -> (net_type: i32, metered: bool, validated: bool) {
	env := g_env
	if env == nil || g_activity == nil { return 0, false, false }
	cls := jobs_bridge_class(env)
	if cls == nil { return 0, false, false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "queryConnectivity", "(Landroid/app/Activity;)I")
	if mid == nil { jni_clear_exception(env, "queryConnectivity"); return 0, false, false }
	args := [1]sysa.jvalue{{l = g_activity}}
	p := i32(env->CallStaticIntMethodA(cls, mid, raw_data(args[:])))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "queryConnectivity")
		return 0, false, false
	}
	return p & 0xF, (p & 16) != 0, (p & 32) != 0
}

// bridge_start_connectivity_watcher registers Android's `NetworkCallback`.
bridge_start_connectivity_watcher :: proc() -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := jobs_bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "startConnectivityWatcher", "(Landroid/app/Activity;)Z")
	if mid == nil { jni_clear_exception(env, "startConnectivityWatcher"); return false }
	args := [1]sysa.jvalue{{l = g_activity}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "startConnectivityWatcher")
		return false
	}
	return ok
}

// bridge_stop_connectivity_watcher unregisters Android's `NetworkCallback`.
bridge_stop_connectivity_watcher :: proc() {
	env := g_env
	if env == nil || g_activity == nil { return }
	cls := jobs_bridge_class(env)
	if cls == nil { return }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "stopConnectivityWatcher", "(Landroid/app/Activity;)V")
	if mid == nil { jni_clear_exception(env, "stopConnectivityWatcher"); return }
	args := [1]sysa.jvalue{{l = g_activity}}
	env->CallStaticVoidMethodA(cls, mid, raw_data(args[:]))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "stopConnectivityWatcher")
	}
}

// bridge_schedule_job schedules a persistent `JobScheduler` job via `ChiibBridge.scheduleJob`.
bridge_schedule_job :: proc(
	job_id: i32,
	id, payload: string,
	periodic_ms, initial_delay_ms: i64,
	network: i32,
	charging, battery_not_low, expedited, persisted, replace: bool,
	backoff_policy: i32,
	backoff_ms: i64,
) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := jobs_bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "scheduleJob",
		"(Landroid/app/Activity;ILjava/lang/String;Ljava/lang/String;JJIZZZZZIJ)Z")
	if mid == nil { jni_clear_exception(env, "scheduleJob"); return false }
	jid := jni_new_string(env, id)
	defer if jid != nil { env->DeleteLocalRef(jid) }
	jpay := jni_new_string(env, payload)
	defer if jpay != nil { env->DeleteLocalRef(jpay) }
	args := [14]sysa.jvalue{
		{l = g_activity},
		{i = sysa.jint(job_id)},
		{l = jid},
		{l = jpay},
		{j = sysa.jlong(periodic_ms)},
		{j = sysa.jlong(initial_delay_ms)},
		{i = sysa.jint(network)},
		{z = charging ? 1 : 0},
		{z = battery_not_low ? 1 : 0},
		{z = expedited ? 1 : 0},
		{z = persisted ? 1 : 0},
		{z = replace ? 1 : 0},
		{i = sysa.jint(backoff_policy)},
		{j = sysa.jlong(backoff_ms)},
	}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "scheduleJob")
		return false
	}
	return ok
}

// bridge_cancel_job cancels a single `JobScheduler` job by integer ID.
bridge_cancel_job :: proc(job_id: i32) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := jobs_bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "cancelJob", "(Landroid/app/Activity;I)Z")
	if mid == nil { jni_clear_exception(env, "cancelJob"); return false }
	args := [2]sysa.jvalue{{l = g_activity}, {i = sysa.jint(job_id)}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "cancelJob")
		return false
	}
	return ok
}

// bridge_cancel_all_jobs cancels every `JobScheduler` job owned by this app.
bridge_cancel_all_jobs :: proc() -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := jobs_bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "cancelAllJobs", "(Landroid/app/Activity;)Z")
	if mid == nil { jni_clear_exception(env, "cancelAllJobs"); return false }
	args := [1]sysa.jvalue{{l = g_activity}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "cancelAllJobs")
		return false
	}
	return ok
}

// bridge_is_job_scheduled reports whether `job_id` is pending in `JobScheduler`.
bridge_is_job_scheduled :: proc(job_id: i32) -> bool {
	env := g_env
	if env == nil || g_activity == nil { return false }
	cls := jobs_bridge_class(env)
	if cls == nil { return false }
	defer env->DeleteLocalRef(cls)
	mid := env->GetStaticMethodID(cls, "isJobScheduled", "(Landroid/app/Activity;I)Z")
	if mid == nil { jni_clear_exception(env, "isJobScheduled"); return false }
	args := [2]sysa.jvalue{{l = g_activity}, {i = sysa.jint(job_id)}}
	ok := env->CallStaticBooleanMethodA(cls, mid, raw_data(args[:])) != 0
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear_exception(env, "isJobScheduled")
		return false
	}
	return ok
}

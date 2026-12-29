#+build linux:android
package http

// Android TLS transport for https:// and wss:// connections.
//
// FFI / unsafe invariant (AGENTS.md): all JNI calls for TLS are confined to
// this file; Java-side cert/trust/SSLSocket handling lives in
// platform/android/java/org/chiib/ChiibTls.java. Every JNI local ref is
// released by a local frame, every pending Java exception is cleared and
// mapped to a typed Error, and exactly one global Conn ref is owned by each
// Tls_Conn and deleted by tls_close. Plain http:// still uses core:net.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:time"
import sysa "core:sys/android"
import and "chiib:platform/android"

@(private = "file")
Android_Tls_State :: struct {
	allocator:            mem.Allocator,
	insecure_skip_verify: bool,
	disable_system_roots: bool,
	ca_file:              string,
	ca_pem:               []u8,
	client_cert_file:     string,
	client_key_file:      string,
}

@(private = "file")
Tls_Conn :: struct {
	is_tls:    bool,
	sock:      net.TCP_Socket,
	java_conn: sysa.jobject,
	read_mid:  sysa.jmethodID,
	write_mid: sysa.jmethodID,
	close_mid: sysa.jmethodID,
	allocator: mem.Allocator,
}

@(private = "file")
jni_clear :: proc(env: ^sysa.JNIEnv) {
	if env != nil && env->ExceptionCheck() != sysa.JNI_FALSE {
		env->ExceptionClear()
	}
}

@(private = "file")
jstring_from_utf8 :: proc(env: ^sysa.JNIEnv, text: string) -> sysa.jstring {
	if len(text) == 0 { return nil }
	n := and.utf8_utf16_units(text)
	if n <= 0 { return nil }
	units := make([]u16, n, context.temp_allocator)
	and.utf8_to_utf16(text, units)
	s := env->NewString(cast(^sysa.jchar)raw_data(units), sysa.jsize(n))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		env->ExceptionClear()
		return nil
	}
	return s
}

@(private = "file")
jbyte_array_from_bytes :: proc(env: ^sysa.JNIEnv, data: []u8) -> sysa.jbyteArray {
	if len(data) == 0 { return nil }
	arr := env->NewByteArray(sysa.jsize(len(data)))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil
	}
	env->SetByteArrayRegion(arr, 0, sysa.jsize(len(data)), cast(^sysa.jbyte)raw_data(data))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil
	}
	return arr
}

@(private = "file")
jni_is_instance :: proc(env: ^sysa.JNIEnv, obj: sysa.jobject, class_name: cstring) -> bool {
	cls := env->FindClass(class_name)
	if cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return false
	}
	ok := env->IsInstanceOf(obj, cls) != sysa.JNI_FALSE
	env->DeleteLocalRef(cls)
	return ok
}

@(private = "file")
jni_exception_to_error :: proc(env: ^sysa.JNIEnv, ex: sysa.jthrowable, fallback: Error) -> Error {
	if ex == nil { return fallback }
	err := fallback
	if jni_is_instance(env, ex, "java/net/SocketTimeoutException") {
		err = .Timeout
	} else if jni_is_instance(env, ex, "javax/net/ssl/SSLException") ||
	          jni_is_instance(env, ex, "java/security/cert/CertificateException") {
		err = .Tls_Verify_Failed
	} else if jni_is_instance(env, ex, "java/net/UnknownHostException") {
		err = .Dns_Failed
	}
	return err
}

@(private = "file")
take_java_error :: proc(env: ^sysa.JNIEnv, fallback: Error) -> Error {
	if env == nil || env->ExceptionCheck() == sysa.JNI_FALSE { return fallback }
	ex := env->ExceptionOccurred()
	env->ExceptionClear()
	err := jni_exception_to_error(env, ex, fallback)
	if ex != nil { env->DeleteLocalRef(ex) }
	return err
}

@(private = "file")
tls_dial_plain :: proc(timings: ^Timings, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error) {
	t0 := time.tick_now()
	ep, ep_err := net.resolve_ip4(fmt.tprintf("%s:%d", host, port))
	if ep_err != nil {
		ep6, ep6_err := net.resolve_ip6(fmt.tprintf("[%s]:%d", host, port))
		if ep6_err != nil { return nil, timings^, .Dns_Failed }
		ep = ep6
	}
	t1 := time.tick_now()
	timings.dns_us = i64(time.duration_microseconds(time.tick_diff(t0, t1)))
	sock, derr := net.dial_tcp(ep)
	if derr != nil { return nil, timings^, .Connect_Failed }
	if timeout_ms > 0 {
		dur := time.Duration(timeout_ms) * time.Millisecond
		_ = net.set_option(sock, .Receive_Timeout, dur)
		_ = net.set_option(sock, .Send_Timeout, dur)
	}
	_ = net.set_option(sock, .TCP_Nodelay, true)
	tc := new(Tls_Conn)
	tc.allocator = context.allocator
	tc.sock = sock
	tc.is_tls = false
	t2 := time.tick_now()
	timings.connect_us = i64(time.duration_microseconds(time.tick_diff(t1, t2)))
	return Conn(tc), timings^, .None
}

@(private = "file")
tls_dial :: proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error) {
	st := cast(^Android_Tls_State)user
	want_tls := strings.equal_fold(scheme, "https") || strings.equal_fold(scheme, "wss")
	timings: Timings
	if !want_tls {
		return tls_dial_plain(&timings, host, port, timeout_ms)
	}
	if st == nil { return nil, timings, .Tls_Unavailable }
	t0 := time.tick_now()
	env := sysa.jni_env()
	if env == nil { return nil, timings, .Tls_Unavailable }
	if env->PushLocalFrame(16) != sysa.JNI_OK {
		jni_clear(env)
		return nil, timings, .Tls_Unavailable
	}
	defer env->PopLocalFrame(nil)

	cls := and.android_load_class(env, "org/chiib/ChiibTls")
	if cls == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil, timings, .Tls_Unavailable
	}
	mid := env->GetStaticMethodID(
		cls,
		"open",
		"(Ljava/lang/String;IZZLjava/lang/String;[BLjava/lang/String;Ljava/lang/String;)Lorg/chiib/ChiibTls$Conn;",
	)
	if mid == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil, timings, .Connect_Failed
	}
	host_j := jstring_from_utf8(env, host)
	ca_file_j: sysa.jstring
	cert_j: sysa.jstring
	key_j: sysa.jstring
	if len(st.ca_file) > 0 { ca_file_j = jstring_from_utf8(env, st.ca_file) }
	if len(st.client_cert_file) > 0 { cert_j = jstring_from_utf8(env, st.client_cert_file) }
	if len(st.client_key_file) > 0 { key_j = jstring_from_utf8(env, st.client_key_file) }
	ca_pem_j := jbyte_array_from_bytes(env, st.ca_pem)
	timeout32 := i32(0)
	if timeout_ms > 0 {
		timeout32 = timeout_ms > i64(max(i32)) ? max(i32) : i32(timeout_ms)
	}
	args := [9]sysa.jvalue{
		{l = sysa.jobject(host_j)},
		{i = sysa.jint(port)},
		{i = sysa.jint(timeout32)},
		{z = st.insecure_skip_verify ? sysa.jboolean(1) : sysa.jboolean(0)},
		{z = st.disable_system_roots ? sysa.jboolean(1) : sysa.jboolean(0)},
		{l = sysa.jobject(ca_file_j)},
		{l = sysa.jobject(ca_pem_j)},
		{l = sysa.jobject(cert_j)},
		{l = sysa.jobject(key_j)},
	}
	obj := env->CallStaticObjectMethodA(cls, mid, raw_data(args[:]))
	if obj == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		err := take_java_error(env, .Connect_Failed)
		return nil, timings, err
	}
	conn_cls := env->GetObjectClass(obj)
	read_mid := env->GetMethodID(conn_cls, "read", "([BII)I")
	write_mid := env->GetMethodID(conn_cls, "write", "([BII)V")
	close_mid := env->GetMethodID(conn_cls, "close", "()V")
	if read_mid == nil || write_mid == nil || close_mid == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil, timings, .Connect_Failed
	}
	gconn := env->NewGlobalRef(obj)
	if gconn == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return nil, timings, .Connect_Failed
	}
	tc := new(Tls_Conn)
	tc^ = Tls_Conn{
		is_tls = true,
		java_conn = gconn,
		read_mid = read_mid,
		write_mid = write_mid,
		close_mid = close_mid,
		allocator = context.allocator,
	}
	t1 := time.tick_now()
	timings.connect_us = i64(time.duration_microseconds(time.tick_diff(t0, t1)))
	return Conn(tc), timings, .None
}

@(private = "file")
tls_read :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
	_ = user
	_ = timeout_ms
	tc := cast(^Tls_Conn)conn
	if tc == nil { return 0, .Closed }
	if !tc.is_tls {
		n, rerr := net.recv_tcp(tc.sock, buf)
		if rerr != nil {
			return n, rerr == net.TCP_Recv_Error.Timeout ? .Timeout : .Read_Failed
		}
		return n, .None
	}
	if len(buf) == 0 { return 0, .None }
	env := sysa.jni_env()
	if env == nil { return 0, .Read_Failed }
	if env->PushLocalFrame(8) != sysa.JNI_OK {
		jni_clear(env)
		return 0, .Read_Failed
	}
	defer env->PopLocalFrame(nil)
	arr := env->NewByteArray(sysa.jsize(len(buf)))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return 0, .Read_Failed
	}
	args := [3]sysa.jvalue{
		{l = sysa.jobject(arr)},
		{i = 0},
		{i = sysa.jint(len(buf))},
	}
	n := env->CallIntMethodA(tc.java_conn, tc.read_mid, raw_data(args[:]))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		return 0, take_java_error(env, .Read_Failed)
	}
	if n < 0 { return 0, .Closed }
	if n > 0 {
		env->GetByteArrayRegion(arr, 0, n, cast(^sysa.jbyte)raw_data(buf))
		if env->ExceptionCheck() != sysa.JNI_FALSE {
			return 0, take_java_error(env, .Read_Failed)
		}
	}
	return int(n), .None
}

@(private = "file")
tls_write :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
	_ = user
	_ = timeout_ms
	tc := cast(^Tls_Conn)conn
	if tc == nil { return 0, .Closed }
	if !tc.is_tls {
		n, werr := net.send_tcp(tc.sock, buf)
		if werr != nil {
			return n, werr == net.TCP_Send_Error.Timeout ? .Timeout : .Write_Failed
		}
		return n, .None
	}
	if len(buf) == 0 { return 0, .None }
	env := sysa.jni_env()
	if env == nil { return 0, .Write_Failed }
	if env->PushLocalFrame(8) != sysa.JNI_OK {
		jni_clear(env)
		return 0, .Write_Failed
	}
	defer env->PopLocalFrame(nil)
	arr := env->NewByteArray(sysa.jsize(len(buf)))
	if arr == nil || env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return 0, .Write_Failed
	}
	env->SetByteArrayRegion(arr, 0, sysa.jsize(len(buf)), cast(^sysa.jbyte)raw_data(buf))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		jni_clear(env)
		return 0, .Write_Failed
	}
	args := [3]sysa.jvalue{
		{l = sysa.jobject(arr)},
		{i = 0},
		{i = sysa.jint(len(buf))},
	}
	env->CallVoidMethodA(tc.java_conn, tc.write_mid, raw_data(args[:]))
	if env->ExceptionCheck() != sysa.JNI_FALSE {
		return 0, take_java_error(env, .Write_Failed)
	}
	return len(buf), .None
}

@(private = "file")
tls_close :: proc(user: rawptr, conn: Conn) {
	_ = user
	tc := cast(^Tls_Conn)conn
	if tc == nil { return }
	if tc.is_tls {
		env := sysa.jni_env()
		if env != nil && tc.java_conn != nil {
			env->CallVoidMethodA(tc.java_conn, tc.close_mid, nil)
			jni_clear(env)
			env->DeleteGlobalRef(tc.java_conn)
		}
	} else {
		net.close(tc.sock)
	}
	free(tc, tc.allocator)
}

@(private = "file")
tls_destroy :: proc(user: rawptr) {
	st := cast(^Android_Tls_State)user
	if st == nil { return }
	al := st.allocator
	if len(st.ca_file) > 0 { delete(st.ca_file, al) }
	if len(st.ca_pem) > 0 { delete(st.ca_pem, al) }
	if len(st.client_cert_file) > 0 { delete(st.client_cert_file, al) }
	if len(st.client_key_file) > 0 { delete(st.client_key_file, al) }
	free(st, al)
}

// default_transport returns the Android TLS-capable transport configured with
// `cfg` (system roots + optional custom CA/mTLS + HTTPS hostname verification).
default_transport :: proc(cfg: Tls_Config = {}) -> Transport {
	al := context.allocator
	st := new(Android_Tls_State, al)
	st.allocator = al
	st.insecure_skip_verify = cfg.insecure_skip_verify
	st.disable_system_roots = cfg.disable_system_roots
	if len(cfg.ca_file) > 0 { st.ca_file = strings.clone(cfg.ca_file, al) }
	if len(cfg.ca_pem) > 0 {
		st.ca_pem = make([]u8, len(cfg.ca_pem), al)
		copy(st.ca_pem, cfg.ca_pem)
	}
	if len(cfg.client_cert_file) > 0 { st.client_cert_file = strings.clone(cfg.client_cert_file, al) }
	if len(cfg.client_key_file) > 0 { st.client_key_file = strings.clone(cfg.client_key_file, al) }
	return Transport{
		user = st,
		dial = tls_dial,
		read = tls_read,
		write = tls_write,
		close = tls_close,
		destroy = tls_destroy,
	}
}

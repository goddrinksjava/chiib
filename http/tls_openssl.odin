package http

// Linux OpenSSL TLS transport for https:// and wss:// connections.
//
// FFI / unsafe invariant:
// - Confined strictly to this file; pure HTTP/1.1 & WebSocket logic in the
//   rest of `chiib:http` contains zero `foreign` imports.
// - Links system OpenSSL (`libssl`, `libcrypto`) only when
//   `ODIN_OS == .Linux && #config(CHIIB_HTTP_TLS, true)`.
// - One shared `SSL_CTX` per `Tls_Transport_State` is configured once (system
//   root CAs + optional custom PEM/file CAs + optional mTLS cert/key + TLS 1.2+
//   minimum) and freed on `Transport.destroy`.
// - Every `SSL` handle is owned by a single `Tls_Conn`, enforces SNI and
//   hostname verification (`SSL_set1_host`) unless `insecure_skip_verify` is
//   explicitly enabled, and is freed on `tls_close` with the TCP socket.

import "core:c"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:time"

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android && #config(CHIIB_HTTP_TLS, true) {
	foreign import libssl    "system:ssl"
	foreign import libcrypto "system:crypto"

	SSL_CTX    :: struct {}
	SSL        :: struct {}
	SSL_METHOD :: struct {}
	BIO        :: struct {}
	X509       :: struct {}
	X509_STORE :: struct {}

	SSL_VERIFY_NONE              :: c.int(0)
	SSL_VERIFY_PEER              :: c.int(1)
	SSL_FILETYPE_PEM             :: c.int(1)
	SSL_CTRL_SET_TLSEXT_HOSTNAME :: c.int(55)
	SSL_CTRL_SET_MIN_PROTO_VER   :: c.int(123)
	TLSEXT_NAMETYPE_host_name    :: c.long(0)
	TLS1_2_VERSION               :: c.long(0x0303)

	@(default_calling_convention = "c")
	foreign libssl {
		TLS_client_method                :: proc() -> ^SSL_METHOD ---
		SSL_CTX_new                      :: proc(meth: ^SSL_METHOD) -> ^SSL_CTX ---
		SSL_CTX_free                     :: proc(ctx: ^SSL_CTX) ---
		SSL_CTX_set_default_verify_paths :: proc(ctx: ^SSL_CTX) -> c.int ---
		SSL_CTX_load_verify_locations    :: proc(ctx: ^SSL_CTX, ca_file, ca_path: cstring) -> c.int ---
		SSL_CTX_get_cert_store           :: proc(ctx: ^SSL_CTX) -> ^X509_STORE ---
		SSL_CTX_set_verify               :: proc(ctx: ^SSL_CTX, mode: c.int, cb: rawptr) ---
		SSL_CTX_ctrl                     :: proc(ctx: ^SSL_CTX, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
		SSL_CTX_use_certificate_file     :: proc(ctx: ^SSL_CTX, file: cstring, type: c.int) -> c.int ---
		SSL_CTX_use_PrivateKey_file      :: proc(ctx: ^SSL_CTX, file: cstring, type: c.int) -> c.int ---
		SSL_new                          :: proc(ctx: ^SSL_CTX) -> ^SSL ---
		SSL_free                         :: proc(ssl: ^SSL) ---
		SSL_set_fd                       :: proc(ssl: ^SSL, fd: c.int) -> c.int ---
		SSL_set1_host                    :: proc(ssl: ^SSL, hostname: cstring) -> c.int ---
		SSL_ctrl                         :: proc(ssl: ^SSL, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
		SSL_connect                      :: proc(ssl: ^SSL) -> c.int ---
		SSL_get_verify_result            :: proc(ssl: ^SSL) -> c.long ---
		SSL_read                         :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
		SSL_write                        :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
		SSL_shutdown                     :: proc(ssl: ^SSL) -> c.int ---
	}

	@(default_calling_convention = "c")
	foreign libcrypto {
		BIO_new_mem_buf    :: proc(buf: rawptr, len: c.int) -> ^BIO ---
		BIO_free           :: proc(a: ^BIO) -> c.int ---
		PEM_read_bio_X509  :: proc(bp: ^BIO, x: ^^X509, cb: rawptr, u: rawptr) -> ^X509 ---
		X509_free          :: proc(a: ^X509) ---
		X509_STORE_add_cert :: proc(ctx: ^X509_STORE, x: ^X509) -> c.int ---
	}

	@(private = "file")
	Tls_Transport_State :: struct {
		ssl_ctx:              ^SSL_CTX,
		insecure_skip_verify: bool,
	}

	@(private = "file")
	Tls_Conn :: struct {
		sock:   net.TCP_Socket,
		ssl:    ^SSL,
		is_tls: bool,
	}

	@(private = "file")
	build_ssl_ctx :: proc(cfg: Tls_Config) -> ^SSL_CTX {
		ctx := SSL_CTX_new(TLS_client_method())
		if ctx == nil { return nil }
		// Enforce TLS 1.2+ minimum.
		_ = SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VER, TLS1_2_VERSION, nil)

		if !cfg.disable_system_roots {
			_ = SSL_CTX_set_default_verify_paths(ctx)
		}
		if len(cfg.ca_file) > 0 {
			cf := strings.clone_to_cstring(cfg.ca_file, context.temp_allocator)
			_ = SSL_CTX_load_verify_locations(ctx, cf, nil)
		}
		if len(cfg.ca_pem) > 0 {
			store := SSL_CTX_get_cert_store(ctx)
			bio := BIO_new_mem_buf(raw_data(cfg.ca_pem), c.int(len(cfg.ca_pem)))
			if bio != nil {
				for {
					cert := PEM_read_bio_X509(bio, nil, nil, nil)
					if cert == nil { break }
					if store != nil { _ = X509_STORE_add_cert(store, cert) }
					X509_free(cert)
				}
				_ = BIO_free(bio)
			}
		}
		if len(cfg.client_cert_file) > 0 && len(cfg.client_key_file) > 0 {
			cert_c := strings.clone_to_cstring(cfg.client_cert_file, context.temp_allocator)
			key_c := strings.clone_to_cstring(cfg.client_key_file, context.temp_allocator)
			_ = SSL_CTX_use_certificate_file(ctx, cert_c, SSL_FILETYPE_PEM)
			_ = SSL_CTX_use_PrivateKey_file(ctx, key_c, SSL_FILETYPE_PEM)
		}
		if cfg.insecure_skip_verify {
			SSL_CTX_set_verify(ctx, SSL_VERIFY_NONE, nil)
		} else {
			SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, nil)
		}
		return ctx
	}

	@(private = "file")
	tls_dial :: proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error) {
		st := cast(^Tls_Transport_State)user
		want_tls := strings.equal_fold(scheme, "https") || strings.equal_fold(scheme, "wss")
		timings: Timings
		t0 := time.tick_now()
		ep, ep_err := net.resolve_ip4(fmt.tprintf("%s:%d", host, port))
		if ep_err != nil {
			ep6, ep6_err := net.resolve_ip6(fmt.tprintf("[%s]:%d", host, port))
			if ep6_err != nil { return nil, {}, .Dns_Failed }
			ep = ep6
		}
		t1 := time.tick_now()
		timings.dns_us = i64(time.duration_microseconds(time.tick_diff(t0, t1)))

		sock, derr := net.dial_tcp(ep)
		if derr != nil { return nil, timings, .Connect_Failed }

		if timeout_ms > 0 {
			dur := time.Duration(timeout_ms) * time.Millisecond
			_ = net.set_option(sock, .Receive_Timeout, dur)
			_ = net.set_option(sock, .Send_Timeout, dur)
		}
		_ = net.set_option(sock, .TCP_Nodelay, true)

		tc := new(Tls_Conn)
		tc.sock = sock
		tc.is_tls = want_tls

		if want_tls {
			if st == nil || st.ssl_ctx == nil {
				net.close(sock); free(tc)
				return nil, timings, .Tls_Unavailable
			}
			ssl := SSL_new(st.ssl_ctx)
			if ssl == nil {
				net.close(sock); free(tc)
				return nil, timings, .Connect_Failed
			}
			host_c := strings.clone_to_cstring(host, context.temp_allocator)
			// Set SNI and enforce RFC 6125 hostname verification against cert SAN/CN.
			_ = SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, TLSEXT_NAMETYPE_host_name, rawptr(host_c))
			if !st.insecure_skip_verify {
				_ = SSL_set1_host(ssl, host_c)
			}
			if SSL_set_fd(ssl, c.int(sock)) != 1 || SSL_connect(ssl) != 1 {
				verify_res := SSL_get_verify_result(ssl)
				SSL_free(ssl); net.close(sock); free(tc)
				return nil, timings, verify_res != 0 ? .Tls_Verify_Failed : .Connect_Failed
			}
			tc.ssl = ssl
		}

		t2 := time.tick_now()
		timings.connect_us = i64(time.duration_microseconds(time.tick_diff(t1, t2)))
		return Conn(tc), timings, .None
	}

	@(private = "file")
	tls_read :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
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
		n := SSL_read(tc.ssl, raw_data(buf), c.int(len(buf)))
		if n < 0 { return 0, .Read_Failed }
		return int(n), .None
	}

	@(private = "file")
	tls_write :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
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
		n := SSL_write(tc.ssl, raw_data(buf), c.int(len(buf)))
		if n <= 0 { return 0, .Write_Failed }
		return int(n), .None
	}

	@(private = "file")
	tls_close :: proc(user: rawptr, conn: Conn) {
		tc := cast(^Tls_Conn)conn
		if tc == nil { return }
		if tc.ssl != nil {
			_ = SSL_shutdown(tc.ssl)
			SSL_free(tc.ssl)
		}
		net.close(tc.sock)
		free(tc)
	}

	@(private = "file")
	tls_destroy :: proc(user: rawptr) {
		st := cast(^Tls_Transport_State)user
		if st == nil { return }
		if st.ssl_ctx != nil {
			SSL_CTX_free(st.ssl_ctx)
		}
		free(st)
	}

	// default_transport returns a TLS-capable transport configured with `cfg`.
	// Uses host OS trusted CA roots + TLS 1.2+ + SNI + hostname verification by default.
	default_transport :: proc(cfg: Tls_Config = {}) -> Transport {
		st := new(Tls_Transport_State)
		st.ssl_ctx = build_ssl_ctx(cfg)
		st.insecure_skip_verify = cfg.insecure_skip_verify
		return Transport{
			user    = st,
			dial    = tls_dial,
			read    = tls_read,
			write   = tls_write,
			close   = tls_close,
			destroy = tls_destroy,
		}
	}
} else when ODIN_PLATFORM_SUBTARGET != .Android {
	// default_transport falls back to plain TCP when TLS is disabled or unavailable.
	default_transport :: proc(cfg: Tls_Config = {}) -> Transport {
		return default_tcp_transport()
	}
}

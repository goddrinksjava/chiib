package main

// chiib-inspect — native DevTools Companion & Remote Inspector window.
//
// Embeds `chiib:dev` directly so developers get an Android-Studio-style
// Target Picker + Run/Stop/Reload bar alongside live Tree (with clickable
// `file:line` editor jump to VS Code / Zed), State, Logs, and Profile
// inspection for both desktop and Android targets — with zero manual
// port/token copying.
//
// Usage:
//   chiib-inspect [--app <dir>] [--session <id>] [--host <h> --port <p> --token <t>]
//   chiib-inspect --port 9229 --token <token> --cli tree.get

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import dev "chiib:dev"
import remote "chiib:inspect/remote"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

Viewer_State :: struct {
	// Direct connection overrides (optional; auto-discovery fills when unset).
	host:           string,
	port:           int,
	token:          string,
	explicit_conn:  bool,
	preferred_sess: string,

	// Dev orchestration state (`chiib:dev`).
	targets:         [dynamic]dev.Target,
	selected_target: i32,
	target_combo:    wdg.Combo_State,
	sessions:        [dynamic]dev.Session,
	selected_sess:   i32,
	sess_combo:      wdg.Combo_State,
	app_input:       wdg.Text_Input_State,
	managed:         dev.Managed_Process,
	dev_status:      string,
	last_disc_ms:    i64,

	// Remote inspector RPC state.
	client:         remote.Client,
	active_tab:     i32,
	auto_poll:      bool,
	last_poll_ms:   i64,
	selected_node:  i32,
	tree_search:    wdg.Text_Input_State,
	tree_scroll:    ui.Scroll_State,
	state_scroll:   ui.Scroll_State,
	logs_scroll:    ui.Scroll_State,
	profile_scroll: ui.Scroll_State,

	hello:   remote.Rpc_Response,
	tree:    remote.Rpc_Response,
	state:   remote.Rpc_Response,
	logs:    remote.Rpc_Response,
	profile: remote.Rpc_Response,
}

set_dev_status :: proc(st: ^Viewer_State, msg: string) {
	delete(st.dev_status)
	st.dev_status = strings.clone(msg)
}

viewer_destroy :: proc(st: ^Viewer_State) {
	dev.stop_app(&st.managed)
	dev.targets_destroy(&st.targets)
	dev.sessions_destroy(&st.sessions)
	delete(st.dev_status)
	remote.client_close(&st.client)
	remote.response_destroy(&st.hello)
	remote.response_destroy(&st.tree)
	remote.response_destroy(&st.state)
	remote.response_destroy(&st.logs)
	remote.response_destroy(&st.profile)
	wdg.text_input_state_destroy(&st.tree_search)
	wdg.text_input_state_destroy(&st.app_input)
	wdg.combo_state_destroy(&st.target_combo)
	wdg.combo_state_destroy(&st.sess_combo)
}

refresh_discovery :: proc(st: ^Viewer_State) {
	dev.targets_destroy(&st.targets)
	st.targets = dev.discover_targets()
	if int(st.selected_target) >= len(st.targets) {
		st.selected_target = 0
	}

	dev.sessions_destroy(&st.sessions)
	st.sessions = dev.discover_sessions()

	// If not explicitly pinned and not connected, auto-attach to a live Remote_Inspect session.
	if !st.explicit_conn && !st.client.connected {
		if s, ok := dev.resolve_session(st.sessions[:], st.preferred_sess, .Remote_Inspect); ok {
			st.host = s.host
			st.port = s.port
			st.token = s.token
			for cand, idx in st.sessions {
				if cand.id == s.id {
					st.selected_sess = i32(idx)
					break
				}
			}
		} else {
			// Fall back to first Remote_Inspect session when multiple exist.
			for cand, idx in st.sessions {
				if cand.kind == .Remote_Inspect {
					st.host = cand.host
					st.port = cand.port
					st.token = cand.token
					st.selected_sess = i32(idx)
					break
				}
			}
		}
	}
}

refresh_all :: proc(st: ^Viewer_State) {
	if !st.client.connected && st.port > 0 {
		h := len(st.host) > 0 ? st.host : "127.0.0.1"
		_ = remote.client_connect(&st.client, h, st.port, st.token)
	}
	if !st.client.connected { return }

	if r, ok := remote.client_call(&st.client, {method = "hello"}); ok {
		remote.response_destroy(&st.hello)
		st.hello = r
	}
	switch st.active_tab {
	case 0:
		if r, ok := remote.client_call(&st.client, {method = "tree.get"}); ok {
			remote.response_destroy(&st.tree)
			st.tree = r
		}
	case 1:
		if r, ok := remote.client_call(&st.client, {method = "state.get"}); ok {
			remote.response_destroy(&st.state)
			st.state = r
		}
	case 2:
		if r, ok := remote.client_call(&st.client, {method = "logs.query", limit = 250}); ok {
			remote.response_destroy(&st.logs)
			st.logs = r
		}
	case 3:
		if r, ok := remote.client_call(&st.client, {method = "profile.get"}); ok {
			remote.response_destroy(&st.profile)
			st.profile = r
		}
	}
}

handle_run_clicked :: proc(st: ^Viewer_State) {
	app_dir := strings.trim_space(string(st.app_input.text[:]))
	if len(app_dir) == 0 {
		set_dev_status(st, "Enter an app directory to run (e.g. examples/mobile_demo)")
		return
	}
	target_id := "desktop"
	target_abis: []string
	if st.selected_target >= 0 && int(st.selected_target) < len(st.targets) {
		target_id = st.targets[st.selected_target].id
		if len(st.targets[st.selected_target].abi) > 0 {
			target_abis = []string{st.targets[st.selected_target].abi}
		}
	}
	cfg := dev.Run_Config{
		app_dir   = app_dir,
		target_id = target_id,
		abis      = target_abis,
		inspect   = true,
	}
	if target_id != "desktop" {
		ok, err_msg := dev.run_android_app(cfg, context.temp_allocator)
		if !ok {
			set_dev_status(st, err_msg)
			return
		}
		st.host = "127.0.0.1"
		st.port = 9229
		set_dev_status(st, fmt.tprintf("Deployed %s to %s (forwarded :9229)", app_dir, target_id))
		return
	}

	dev.stop_app(&st.managed)
	proc_h, err_msg := dev.start_desktop_app(cfg, false)
	if len(err_msg) > 0 {
		set_dev_status(st, err_msg)
		delete(err_msg)
		return
	}
	st.managed = proc_h
	set_dev_status(st, fmt.tprintf("Running %s on desktop", app_dir))
}

handle_reload_clicked :: proc(st: ^Viewer_State) {
	refresh_discovery(st)
	if s, ok := dev.resolve_session(st.sessions[:], "", .Hot_Host); ok {
		rep, rok := dev.hot_ipc_call(s, "reload", "", "", context.temp_allocator)
		if rok {
			set_dev_status(st, fmt.tprintf("Hot reload: %s", string(rep)))
		} else {
			set_dev_status(st, "Hot reload IPC failed")
		}
		return
	}
	refresh_all(st)
	set_dev_status(st, "Refreshed inspector state (no chiib-hot host active)")
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^Viewer_State)state_raw
	if ctx.now_ms - st.last_disc_ms >= 2000 {
		st.last_disc_ms = ctx.now_ms
		refresh_discovery(st)
	}
	if st.auto_poll {
		if ctx.now_ms - st.last_poll_ms >= 500 {
			st.last_poll_ms = ctx.now_ms
			refresh_all(st)
		}
		ui.wake(ctx, st.last_poll_ms + 500)
	}

	root := ui.key_from(0, "chiib_inspect")
	if ui.column_scope(ctx, ui.Options{
		key    = root,
		width  = ui.fill(),
		height = ui.fill(),
		bg     = wdg.current_theme(ctx).colors.background,
	}) {
		// Row 1: Dev Launch & Target Bar (Android Studio / Flutter DevTools style).
		if wdg.toolbar_scope(ctx, ui.key(ctx, "dev_bar")) {
			// Target picker
			t_opts := make([]wdg.Combo_Option, len(st.targets), context.temp_allocator)
			for t, i in st.targets {
				t_opts[i] = {label = fmt.tprintf("%s (%s)", t.name, t.id), detail = t.state}
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 210)), height = ui.fit()}) {
				t_info := wdg.combo(ctx, ui.key(ctx, "target_cb"), {placeholder = "Select target..."}, t_opts, {}, &st.target_combo)
				if t_info.changed && t_info.choice.kind == .Option {
					st.selected_target = t_info.choice.index
				}
			}

			// App directory input
			_ = wdg.text_input(ctx, ui.key(ctx, "app_dir"), {width = ui.fixed(ui.dp(ctx, 210))}, {
				placeholder = "examples/mobile_demo",
			}, &st.app_input)

			if st.managed.running {
				if wdg.button(ctx, ui.key(ctx, "stop_btn"), "Stop", .Danger) {
					dev.stop_app(&st.managed)
					set_dev_status(st, "Stopped app")
				}
			} else {
				if wdg.button(ctx, ui.key(ctx, "run_btn"), "Run", .Primary) {
					handle_run_clicked(st)
				}
			}
			if wdg.button(ctx, ui.key(ctx, "reload_btn"), "Reload") {
				handle_reload_clicked(st)
			}

			ui.box(ctx, ui.Options{width = ui.grow()})

			// Live session picker
			s_opts := make([]wdg.Combo_Option, len(st.sessions), context.temp_allocator)
			for s, i in st.sessions {
				k_lbl := s.kind == .Hot_Host ? "hot" : "inspect"
				s_opts[i] = {
					label  = fmt.tprintf("%s (%s :%d)", s.app, k_lbl, s.port),
					detail = s.id,
				}
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 210)), height = ui.fit()}) {
				s_info := wdg.combo(ctx, ui.key(ctx, "sess_cb"), {placeholder = "Sessions..."}, s_opts, {}, &st.sess_combo)
				if s_info.changed && s_info.choice.kind == .Option && s_info.choice.index >= 0 && int(s_info.choice.index) < len(st.sessions) {
					st.selected_sess = s_info.choice.index
					sel := st.sessions[s_info.choice.index]
					if sel.kind == .Remote_Inspect {
						remote.client_close(&st.client)
						st.host = sel.host
						st.port = sel.port
						st.token = sel.token
						st.explicit_conn = false
						refresh_all(st)
					}
				}
			}
		}

		// Row 2: Inspector Connection & Controls Bar.
		if wdg.toolbar_scope(ctx, ui.key(ctx, "bar")) {
			if st.client.connected {
				wdg.badge(ctx, "CONNECTED", .Ok)
				h := st.hello.hello
				wdg.text(ctx, fmt.tprintf("%s (%s)  %.0fx%.0f @%.1fx  frame #%d",
					h.app, h.platform, h.width, h.height, h.scale, h.frame_no), .Caption)
			} else {
				wdg.badge(ctx, "DISCONNECTED", .Error)
				if st.port > 0 {
					wdg.text(ctx, fmt.tprintf("%s:%d", st.host, st.port), .Caption)
				} else {
					wdg.text(ctx, "Waiting for live chiib target...", .Caption)
				}
			}
			if len(st.dev_status) > 0 {
				wdg.text(ctx, fmt.tprintf("|  %s", st.dev_status), .Caption)
			}
			ui.box(ctx, ui.Options{width = ui.grow()})
			_ = wdg.toggle(ctx, ui.key(ctx, "auto"), "Auto", &st.auto_poll)
			if wdg.button(ctx, ui.key(ctx, "refresh"), "Refresh") {
				refresh_discovery(st)
				refresh_all(st)
			}
			frz_lbl := st.hello.hello.frozen ? "Unfreeze" : "Freeze"
			if wdg.button(ctx, ui.key(ctx, "freeze"), frz_lbl) {
				if st.client.connected {
					m := st.hello.hello.frozen ? "control.unfreeze" : "control.freeze"
					if r, ok := remote.client_call(&st.client, {method = m}); ok {
						st.hello.hello.frozen = r.frozen
						remote.response_destroy(&r)
					}
				}
			}
		}

		// Tab bar
		tab_items := []wdg.Tab_Item{
			{label = "Tree"},
			{label = "State"},
			{label = "Logs"},
			{label = "Profile"},
		}
		if wdg.tabs(ctx, ui.key(ctx, "tabs"), tab_items, &st.active_tab) {
			refresh_all(st)
		}

		// Tab body
		if ui.column_scope(ctx, ui.Options{
			key = ui.key(ctx, "body"), width = ui.fill(), height = ui.grow(),
			pad = ui.dp_pad(ctx, 10), gap = ui.dp(ctx, 8),
		}) {
			switch st.active_tab {
			case 0:
				_ = wdg.text_input(ctx, ui.key(ctx, "search"), {width = ui.fill()}, {placeholder = "Filter nodes by text or file..."}, &st.tree_search)
				query := strings.to_lower(string(st.tree_search.text[:]), context.temp_allocator)
				if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.grow(), gap = ui.dp(ctx, 10)}) {
					if ui.scroll_scope(ctx, {key = ui.key(ctx, "tree_sc"), width = ui.grow(2), height = ui.fill(), thumbs = {.Y}}, &st.tree_scroll) {
						for nd in st.tree.tree {
							if len(query) > 0 {
								t_lo := strings.to_lower(nd.text, context.temp_allocator)
								f_lo := strings.to_lower(nd.file, context.temp_allocator)
								if !strings.contains(t_lo, query) && !strings.contains(f_lo, query) { continue }
							}
							indent := ui.dp(ctx, f32(min(nd.depth, 16)) * 12)
							if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), pad = {l = indent}}) {
								title := len(nd.text) > 0 ? fmt.tprintf("[%d] \"%s\"", nd.idx, nd.text) : fmt.tprintf("[%d] Box (0x%x)", nd.idx, nd.key)
								sub := fmt.tprintf("%.0f,%.0f %.0fx%.0f  z=%d", nd.x, nd.y, nd.w, nd.h, nd.z)
								sig := wdg.list_row(ctx, ui.key_i(ctx, "n", u64(nd.idx)), {
									title         = title,
									trailing_text = sub,
									selected      = st.selected_node == nd.idx,
								})
								if sig.left_clicked { st.selected_node = nd.idx }
							}
						}
					}
					// Node details pane with clickable `file:line` jump to editor.
					if wdg.card_scope(ctx, ui.key(ctx, "detail")) {
						if ui.column_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 280)), height = ui.fill(), gap = ui.dp(ctx, 6)}) {
							wdg.text(ctx, "Node Details", .Title)
							if st.selected_node >= 0 && int(st.selected_node) < len(st.tree.tree) {
								sel := st.tree.tree[st.selected_node]
								wdg.kv_row(ctx, ui.key(ctx, "d_idx"), "idx", fmt.tprintf("%d (parent %d)", sel.idx, sel.parent))
								wdg.kv_row(ctx, ui.key(ctx, "d_key"), "key", fmt.tprintf("0x%x", sel.key))
								wdg.kv_row(ctx, ui.key(ctx, "d_rect"), "rect", fmt.tprintf("%.1f, %.1f  %.1fx%.1f", sel.x, sel.y, sel.w, sel.h))
								wdg.kv_row(ctx, ui.key(ctx, "d_z"), "z", fmt.tprintf("%d", sel.z))
								if len(sel.file) > 0 {
									wdg.kv_row(ctx, ui.key(ctx, "d_loc"), "loc", fmt.tprintf("%s:%d", sel.file, sel.line))
									if wdg.button(ctx, ui.key(ctx, "open_ed"), "Open in Editor", .Primary) {
										if dev.open_in_editor(sel.file, int(sel.line)) {
											set_dev_status(st, fmt.tprintf("Opened %s:%d", sel.file, sel.line))
										} else {
											set_dev_status(st, "No editor found (set CHIIB_EDITOR or install code/zed)")
										}
									}
								}
								if len(sel.text) > 0 {
									wdg.kv_row(ctx, ui.key(ctx, "d_txt"), "text", sel.text)
								}
							} else {
								wdg.text(ctx, "Select a node to inspect.", .Caption)
							}
						}
					}
				}

			case 1:
				if ui.scroll_scope(ctx, {key = ui.key(ctx, "st_sc"), width = ui.fill(), height = ui.fill(), thumbs = {.Y}}, &st.state_scroll) {
					if len(st.state.state) == 0 {
						wdg.text(ctx, "No remote app state registered.", .Caption)
					}
					for sn, i in st.state.state {
						indent := ui.dp(ctx, f32(min(sn.depth, 16)) * 14)
						if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), pad = {l = indent}}) {
							wdg.kv_row(ctx, ui.key_i(ctx, "st", u64(i)), sn.name, sn.value)
						}
					}
				}

			case 2:
				if ui.scroll_scope(ctx, {key = ui.key(ctx, "log_sc"), width = ui.fill(), height = ui.fill(), thumbs = {.Y}}, &st.logs_scroll) {
					if len(st.logs.logs) == 0 {
						wdg.text(ctx, "No logs captured yet.", .Caption)
					}
					for ln, i in st.logs.logs {
						if ui.row_scope(ctx, ui.Options{key = ui.key_i(ctx, "lg", u64(i)), width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
							tone := wdg.Badge_Tone.Neutral
							switch ln.level {
							case "info":  tone = .Info
							case "warn":  tone = .Warn
							case "error", "fatal": tone = .Error
							}
							wdg.badge(ctx, ln.level, tone)
							if len(ln.tag) > 0 { wdg.text(ctx, fmt.tprintf("[%s]", ln.tag), .Caption) }
							wdg.text(ctx, ln.text)
						}
					}
				}

			case 3:
				p := st.profile.profile
				if wdg.card_scope(ctx, ui.key(ctx, "prof_card")) {
					ui.column(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 4)})
					wdg.text(ctx, fmt.tprintf("Frame #%d Timings", p.frame_no), .Title)
					wdg.kv_row(ctx, ui.key(ctx, "p_b"), "build", fmt.tprintf("%d us", p.build_us))
					wdg.kv_row(ctx, ui.key(ctx, "p_l"), "layout", fmt.tprintf("%d us", p.layout_us))
					wdg.kv_row(ctx, ui.key(ctx, "p_w"), "walk", fmt.tprintf("%d us", p.walk_us))
					wdg.kv_row(ctx, ui.key(ctx, "p_r"), "render", fmt.tprintf("%d us", p.render_us))
					wdg.kv_row(ctx, ui.key(ctx, "p_t"), "total", fmt.tprintf("%d us", p.total_us))
					ui.end(ctx)
				}
				if ui.scroll_scope(ctx, {key = ui.key(ctx, "pr_sc"), width = ui.fill(), height = ui.grow(), thumbs = {.Y}}, &st.profile_scroll) {
					for sp, i in p.spans {
						wdg.kv_row(ctx, ui.key_i(ctx, "sp", u64(i)), sp.name, fmt.tprintf("%d us (+%d us)", sp.dur_us, sp.start_us))
					}
				}
			}
		}
	}
}

main :: proc() {
	host := "127.0.0.1"
	port := 0
	token := ""
	cli_method := ""
	app_init := ""
	pref_sess := ""
	explicit := false

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--host":
			if i + 1 < len(args) { i += 1; host = args[i]; explicit = true }
		case "--port":
			if i + 1 < len(args) { i += 1; if v, ok := strconv.parse_int(args[i]); ok { port = v; explicit = true } }
		case "--token":
			if i + 1 < len(args) { i += 1; token = args[i]; explicit = true }
		case "--app":
			if i + 1 < len(args) { i += 1; app_init = args[i] }
		case "--session":
			if i + 1 < len(args) { i += 1; pref_sess = args[i] }
		case "--cli":
			if i + 1 < len(args) { i += 1; cli_method = args[i] }
		}
	}

	// Auto-populate app_init from chiib.json when --app was not provided.
	if len(app_init) == 0 {
		if mp, pdir, found := dev.find_manifest("", context.temp_allocator); found {
			if m, mok := dev.load_manifest(mp, context.temp_allocator); mok {
				entry := len(m.entry) > 0 ? m.entry : "src"
				app_init = fmt.tprintf("%s/%s", pdir, entry)
			}
		}
		if len(app_init) == 0 { app_init = "examples/mobile_demo" }
	}

	// One-shot CLI mode for scripts, CI, or external tools/agents.
	if len(cli_method) > 0 {
		if port == 0 {
			sessions := dev.discover_sessions(context.temp_allocator)
			if s, ok := dev.resolve_session(sessions[:], pref_sess, .Remote_Inspect); ok {
				host = s.host
				port = s.port
				token = s.token
			} else {
				port = 9229
			}
		}
		c: remote.Client
		if !remote.client_connect(&c, host, port, token) {
			fmt.eprintf("chiib-inspect: failed to connect to %s:%d\n", host, port)
			os.exit(1)
		}
		defer remote.client_close(&c)
		raw, ok := remote.client_call_raw(&c, {method = cli_method})
		if !ok {
			fmt.eprintln("chiib-inspect: RPC call failed")
			os.exit(1)
		}
		defer delete(raw)
		fmt.println(string(raw))
		return
	}

	st := Viewer_State{
		host           = host,
		port           = port,
		token          = token,
		explicit_conn  = explicit,
		preferred_sess = pref_sess,
		auto_poll      = true,
		selected_node  = -1,
		selected_sess  = -1,
	}
	append(&st.app_input.text, ..transmute([]u8)app_init)
	defer viewer_destroy(&st)
	refresh_discovery(&st)
	refresh_all(&st)

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" { font_path = env }
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("chiib-inspect: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("chiib-inspect: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib DevTools Companion", "chiib-inspect", 1080, 680); err != .None {
		fmt.eprintf("chiib-inspect: window failed (%v)\n", err)
		os.exit(1)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("chiib-inspect: run failed (%v)\n", err)
		os.exit(1)
	}
}

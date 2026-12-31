# CLI tools

chiib ships six native developer tools, built and installed by `scripts/install-tools.sh` into `~/.local/bin` (or `$PREFIX/bin`):

| Tool | Role |
|---|---|
| `chiib` | Project, build, run, Luau push, debug preparation, and Android device workflow |
| `chiib-rpc` | Scriptable hot-reload host control and remote inspector queries |
| `chiib-dap` | Luau Debug Adapter Protocol bridge used by editors |
| `chiib-hot` | Desktop hot-reload host runtime (normally launched by `chiib run`) |
| `chiib-inspect` | Native DevTools Companion / Remote Inspector window |
| `chiib-icons` | SVG → zero-allocation `chiib:ui` draw-list icon code generator |

Run `--help` on any tool for its built-in usage. Commands return exit code `0` on success, `1` on failure, and `2` for usage errors unless noted below.

## `chiib`

Human-facing project CLI over `chiib:dev`. Global flags are accepted before or after the command; unknown options are rejected.

```text
chiib [global flags] <command> [args...]
```

### Project commands

```sh
chiib new <dir> [--lang odin|luau] [--platform desktop|mobile|both]
               [--name N] [--package P] [--no-vendor] [--json]
chiib manifest [<app_dir>] [--json]
chiib sync-types [<dir>] [--json]
chiib sync-scripts [<dir>] [--json]
chiib config [--android-sdk P] [--android-ndk P] [--java-home P] [--json]
chiib doctor [--json]
chiib open <file>[:<line>] [--editor code|zed]
chiib version [--json]
```

- `new` scaffolds `chiib.json` (with an explicit `lang`: `odin` or `luau`), `ols.json`, `.zed/tasks.json`, starter Odin/Luau sources, and optionally an editable `android/AndroidManifest.xml`. With vendoring enabled it runs `git submodule add` into `vendor/chiib`; pass `--no-vendor` to scaffold against an existing chiib checkout. Odin projects own state/UI in Odin; Luau projects use Luau-owned state/UI behind a thin Odin host.
- `manifest` resolves the nearest `chiib.json` and prints its effective fields (including the resolved app `lang`) or JSON with `--json`.
- `sync-types` writes `.chiib/chiib.d.luau` from the embedded type definitions used by `luau-lsp`.
- `sync-scripts` recursively writes/refreshes `src/scripts_bundle.odin` from `scripts/**/*.luau` (`chiib run` / `build-apk` / `debug` do this automatically).
- `config` reads or writes machine-local SDK/NDK/JDK overrides in `$XDG_CONFIG_HOME/chiib/config.json` (or `~/.config/chiib/config.json`). Passing empty values clears an override.
- `doctor` checks `odin`, chiib tools, Luau shims, Android SDK/NDK, JDK, `ols`, and `luau-lsp`. It exits `1` if a required tool is missing.
- `open` jumps to `file:line` in VS Code or Zed; set `CHIIB_EDITOR` or `--editor` to choose.

### Build and run

```sh
chiib run [<app_dir>] [--target <desktop|adb_serial>] [--hot|--no-hot]
          [--backend auto|vulkan|software] [--inspect] [--abi <list>] [--json]
chiib build-apk [<app_dir>] [--abi <arm64|x86_64|comma-list>] [--out path.apk] [--json]
chiib devtools [--app <dir>] [--session <id>] [--host h] [--port p] [--token t]
chiib debug [<app_dir>] [--target <desktop|adb_serial>] [--abi <abi>] [--inspect] [--json]
```

- `run` reads `lang`, `entry`, `hot`, `backend`, and `android.*` from `chiib.json` when `<app_dir>` is omitted. Desktop launches block until the app exits (except with `--json`, which starts the app in the background and prints its launch info including `pid`); Android builds, installs, and launches the APK. Pass `--inspect` to enable the remote inspector for a dev run (desktop standalone builds compile with `CHIIB_INSPECT=true`; Android APKs build with the same define, emit a `CHIIB_INSPECT {json}` record on logcat tag `Chiib` when the server starts, and forward the announced device port to a host loopback port, preferring `9229` or picking a free port when it is taken). Android `--json` includes the chosen host `port` when forwarding succeeds. Release builds without `--inspect` compile out inspector instrumentation and do not start the remote server. On desktop, Odin projects use `chiib-hot` when `hot` is true/detected; Luau projects never launch `chiib-hot` (their script reload path is `chiib reload`/`chiib push`).
- `stop` terminates a desktop process by `--pid` (e.g. the `pid` printed by `chiib run --json`), stops an Android app with `--target <serial>` (using `android.package`), or sends `quit` to a live `chiib-hot` host.
- `build-apk` uses `android.abis`, `android.package`, and `android/AndroidManifest.xml` from `chiib.json`, building a release APK through `scripts/build-android-apk.sh` (no inspector listener).
- `devtools` starts the native `chiib-inspect` window; `chiib-inspect --help` lists its direct connection flags. See [inspector.md](inspector.md) for companion vs in-app overlay capabilities and limitations.
- `debug` prepares an Odin debug binary for desktop LLDB or pushes/starts `lldb-server` on Android and prints the connection info.

### Luau push

```sh
chiib push [<file.luau>] [--watch] [--fresh] [--module <name>]
           [--session <id|pid|app>] [--host h] [--port p] [--token t] [--json]
chiib reload [<file.luau>] [--fresh] [--session <id|pid|app>] [--json]
```

`push` collects the full recursive scripts tree around `luau_entry` (or the explicit file's directory when no manifest exists) and sends it through the target's `script.reload` RPC using the live remote session. The target atomically rebuilds all modules in the `"app"` namespace; normally reload preserves entry state via `migrate`/`schema`/`init()` defaults, while `--fresh` discards entry state. `--module` overrides the entry module path. **Luau is never pushed or reloaded automatically**; `--watch` is an explicit opt-in continuous push loop over the whole scripts tree.

`reload` is the project-aware reload command used by the CLI and VS Code: it resolves the project's `lang` from `chiib.json` (or the `.luau` argument) and either swaps the live `chiib-hot` DLL for **odin** projects or performs a Luau `script.reload` push for **luau** projects. For Luau projects with no file argument it targets `luau_entry`; `--fresh` discards script state.

### Targets and Android devices

```sh
chiib devices [--json]
chiib sessions [--json]
chiib android pair <addr> <code> [--json]
chiib android connect <addr> [--json]
chiib android emulators [--json]
chiib android emulator <avd> [--json]
chiib android forward [--target <adb_serial>] [--port <host_port>] [--device-port <device_port>] [--json]
chiib android qr-start [--json]
chiib android mdns-find --service <name> [--json]
chiib android bench [<app_dir>] [--target <adb_serial>] [--runs N] [--apk-only] [--apk <path>] [--perfetto <out.perfetto-trace>] [--perfetto-ms N] [--json]
```

- `devices` lists the local desktop target plus ADB devices/emulators from `adb devices -l`.
- `sessions` lists live `chiib-hot` hosts and remote inspector targets discovered from local discovery files, host-side Android forward records, active `adb forward --list` entries, and the conventional forwarded `9229` fallback. Android sessions use IDs of the form `inspect:android:<serial>:<host_port>`.
- `android pair` / `android connect` wrap `adb pair` and `adb connect`.
- `android emulators` lists AVDs; `android emulator <avd>` launches one in the background.
- `android forward` discovers the device port and dev token from the newest `CHIIB_INSPECT` logcat record (or uses `--device-port P` explicitly) and writes a host-side forward record for session discovery. Without `--port` it reuses host `9229` when free or picks a free loopback port so multiple devices/apps can be forwarded; an explicit `--port P` binds that host port strictly. Without `--target` it uses the single connected Android device. JSON output reports both `port` (host) and `device_port`.
- `android qr-start` generates a service name, password, and `WIFI:T:ADB;...` pairing payload for the VS Code QR pairing panel. `android mdns-find --service <name>` looks up the corresponding `_adb-tls-pairing._tcp` endpoint (exit `1` when not yet advertised).
- `android bench` builds a release APK (or inspects `--apk <path>`), reports APK size breakdown by zip category (`--apk-only` stops here with no device required), installs on the target Android device, and measures multi-run cold-start TTID (`am start-activity -W`) and TTFD (`[chiib/bench] ttfd_ms=...`) distributions, `dumpsys gfxinfo framestats` frame-time/jank distributions during automated scroll swipes, `dumpsys meminfo` PSS/native/graphics memory, and an optional Perfetto trace (`--perfetto <out.perfetto-trace>`) capturing native `ATrace` sections from `ui.Context` (`Build`/`Measure`/`Solve`/`Emit`/`Render`/`Present`) alongside `gfx`/`view`/`sched`/`power/cpu_frequency`/`android.surfaceflinger.frametimeline`. Also available in VS Code as `chiib: Benchmark Android App`.

### Global flags

| Flag | Meaning |
|---|---|
| `--json` | JSON output and JSON error envelopes where the command supports them |
| `--target <desktop|adb_serial>` | Select deployment target |
| `--session <id|pid|app>` | Select live session by ID, PID, or app substring |
| `--host <h> --port <p> --token <t>` | Connect directly to a remote inspector |
| `--version` / `-v` | Print `chiib` version |
| `--help` / `-h` | Print usage |

Other flags are command-specific (`--lang`, `--platform`, `--name`, `--package`, `--no-vendor`, `--hot`, `--no-hot`, `--inspect`, `--backend`, `--abi`, `--out`, `--watch`, `--module`, `--editor`, `--app`, `--service`, `--password`, `--device-port`, `--android-sdk`, `--android-ndk`, `--java-home`).

## `chiib-rpc`

Protocol client for live sessions. Successful responses are JSON printed to stdout. With `--json`, failures print a JSON error envelope (`{"ok":false,"error":"..."}`) to stdout; without it, errors go to stderr. Both tools return `1` when the remote response reports `ok: false`.

```text
chiib-rpc [global flags] <command> [args...]
```

### Hot-reload host control (`chiib-hot`)

```sh
chiib-rpc hot reload [--so <path>] [--pid <pid> | --file <discovery.json> | --session <selector>]
chiib-rpc hot rollback
chiib-rpc hot reset-state
chiib-rpc hot wake
chiib-rpc hot info
chiib-rpc hot stats
chiib-rpc hot quit
chiib-rpc hot inspect <toggle|on|off|freeze|unfreeze|pick|capture>
```

`hot reload` rebuilds the target Odin app and swaps the DLL into the live `chiib-hot` host; `--so` allows swapping a prebuilt shared library. For project workflows use `chiib reload`, which detects Odin vs Luau and routes to DLL swap or Luau push. Discovery files live under `$XDG_RUNTIME_DIR` (or `/tmp`) as `chiib-hot-<pid>.json`.

### Remote inspector commands

These commands require a target running a remote inspector server (a dev run
built with `--inspect` / `-define:CHIIB_INSPECT=true`).

```sh
chiib-rpc snapshot [--limit N]
chiib-rpc hello
chiib-rpc tree
chiib-rpc state
chiib-rpc profile
chiib-rpc logs [--limit N] [--tag T]
chiib-rpc logs clear
chiib-rpc freeze
chiib-rpc unfreeze
chiib-rpc pick <x> <y>              # hit-test last completed frame
chiib-rpc pick begin|cancel|state   # direct pick from target app/phone
chiib-rpc capture start|stop|clear|info|config [--max-bytes N] [--window-ms N]
chiib-rpc capture frame <slot> --out frame.png [--max-side 640]
chiib-rpc input move|press|release <x> <y> | key <code> | text <s>
chiib-rpc ext list
chiib-rpc ext call <name> <cmd> [arg]
```

### Global flags

`--json`, `--session <id|pid|app>`, `--pid <pid>`, `--file <discovery.json>`, `--host <h> --port <p> --token <t>`, `--help`, `--version`.

## `chiib-dap`

Standard Debug Adapter Protocol server over stdin/stdout (Content-Length framed JSON), used by the VS Code Luau debugger and any DAP-capable editor. It connects to a live remote inspector target, forwards breakpoints, and supports stepping, stack traces, locals, and continue/disconnect.

```sh
chiib-dap [--target desktop|<adb_serial>] [--host h] [--port p] [--token t]
```

If no host/port is given it auto-discovers a live remote inspector session; with `--target <adb_serial>` it selects that device's forwarded session or discovers and forwards its `CHIIB_INSPECT` logcat port. `--help` prints usage; `--version` prints the toolchain version.

## `chiib-hot`

Desktop hot-reload host runtime. Normally invoked indirectly by `chiib run --hot` (or the generated app workflow); running it directly is useful when debugging the host itself.

```text
chiib-hot <app_pkg_dir | app.so> [--font <path>] [--software] [-- <extra odin flags>]
```

It owns the window, backend, and two DLL slots (current + previous-good), migrates `hot.keep` state on swap, and serves framed JSON IPC on loopback TCP with a per-session discovery file. `--software` selects the CPU backend; extra Odin compiler flags after `--` are passed through.

## `chiib-inspect`

Native DevTools Companion / Remote Inspector window with target picker,
attach/detach, Run/Stop/Reload controls, and the shared inspector workspace
(Tree, Box, Profile flame graph, Input, State, Logs, Capture/Replay, and remote
extension tabs). It attaches to `chiib:inspect/remote` targets (desktop dev
builds, chiib-hot hosts, and Android via `adb forward`). Picking can be done in
Tree or directly in the running app/phone via the Pick button; Capture records
on the target and renders frame previews in the companion. Attached external
apps show Detach instead of Run, and Stop only appears for apps the companion
launched itself. For headless/scripted inspection use `chiib-rpc` instead. See
[inspector.md](inspector.md) for the full capability matrix and extension model.

```text
chiib-inspect [--app <dir>] [--session <id>] [--host <h> --port <p> --token <t>]
              [--backend auto|vulkan|software]
chiib-inspect --help
chiib-inspect --version
```

## `chiib-icons`

Strict SVG → Odin code generator using `chiib:icons/compiler`. It validates unsupported SVG features explicitly rather than silently miscompiling them.

```text
chiib-icons --in <dir> --out <file.odin>
            [--pkg <name>] [--enum <name>] [--pick a,b,c]
            [--pick-file <path>] [--flatness <f32>] [--source <note>]
```

Defaults: `--pkg icons`, `--enum Icon`, `--flatness 0.12`. Output is a zero-allocation `ui.dl_*` draw-list table usable from `chiib:icons` or app code.

## Environment variables

| Variable | Used by | Purpose |
|---|---|---|
| `CHIIB_ROOT` | `chiib` | Explicit chiib checkout/vendored root when resolving `-collection:chiib=...` |
| `CHIIB_EDITOR` | `chiib open`, `chiib-inspect` | Editor override (`code`, `zed`, or a binary path) |
| `CHIIB_FONT` | `chiib-inspect` | Explicit fallback font path |
| `CHIIB_SHIMS_URL` | `chiib` | Override prebuilt native shim archive URL |
| `CHIIB_NO_SHIM_DOWNLOAD` | `chiib` | Disable automatic prebuilt shim downloads (build locally instead) |
| `XDG_CONFIG_HOME` | `chiib config` | Config directory override (`$XDG_CONFIG_HOME/chiib/config.json`) |
| `XDG_RUNTIME_DIR` | `chiib-hot` / session discovery | Discovery-file directory override (falls back to `/tmp`) |

## Related documentation

- [architecture.md](architecture.md) — package responsibilities and `chiib:dev` shared layer
- [inspector.md](inspector.md) — overlay vs remote inspector vs DevTools Companion, hotkeys, and dev/release gating
- [hot-reload.md](hot-reload.md) — `chiib-hot` DLL swap and failure contract
- [luau.md](luau.md) — Luau scripting, schema reload, and explicit push behavior
- [Extension README](../editors/vscode/README.md) — VS Code commands and settings


## Binding generation

`chiib bindings generate [<dir>] [--name <module>] [--out <file>]` scans an
Odin package and writes `bindings_gen.odin` registering its public API with
`chiib:bindings`. `@(private*)`, `@(init)`, `@(fini)`, `@(test)`, generic, and
foreign declarations are skipped; `// bind: skip`, `// bind: name=`, and
`// bind: doc=` directives override individual declarations. Non-1:1 Luau/TS
surfaces remain explicit via a hand-written `register_bindings` hook,
`Proc_Overrides`, or a raw `Handler` + `Proc_Spec`.

# DX & Tooling Overhaul (`chiib:dev`, `chiib-ctl`, `chiib-inspect`, IDE Integration)

Design for an IDE-grade developer experience across **Desktop** and **Android**,
supporting **Odin**, **Luau**, and **mixed Odin + Luau** chiib apps.

## Goals

1. **Single source of truth (`chiib:dev`):** All device discovery, session
   discovery, app launching, hot-reload dispatch, Android APK build/install/forward,
   Luau live-push, environment diagnostics, and editor jump logic live in one
   reusable Odin library package (`dev/`). Both the CLI (`tools/chiib-ctl`) and
   the native companion window (`tools/chiib-inspect`) call `chiib:dev` directly.
2. **Zero-ceremony discovery:** Running a chiib app (via `chiib-hot`, standalone
   desktop with `chiib:inspect/remote`, or Android over `adb`) automatically
   registers a live session. Developers never copy-paste ports or tokens by hand.
3. **Scriptable & IDE-friendly CLI (`tools/chiib-ctl`):** Preserves full
   backward compatibility with existing `chiib-hot` IPC commands while adding
   unified target/session management, `run`, `push` (Luau live push + watch),
   remote inspection (`tree`, `state`, `logs`, `profile`, `freeze`, `pick`),
   `open`, and `doctor` — with `--json` output for editors, CI, and agents.
4. **Native Companion Window (`tools/chiib-inspect`):** Upgrades the standalone
   PC inspector into a native DevTools companion with a Target Picker,
   Session Picker, ▶ Run / ■ Stop / ↻ Reload controls, and clickable `file:line`
   editor jumps from the UI tree.
5. **Ultra-thin IDE layer (`editors/vscode/` + `.zed/tasks.json`):** Thin editor
   glue (~200 LOC TypeScript for VS Code, plus ready-to-use Zed tasks) that
   delegates all orchestration to `chiib-ctl` / `chiib-inspect` and wires
   `luau/chiib.d.luau` into `luau-lsp`.

## Architecture

```
  VS Code (thin TS) / Zed tasks / Terminal / Agents
                       │
                       ▼  (CLI + --json)
                tools/chiib-ctl          tools/chiib-inspect (native UI)
                       │                            │
                       └────────────┬───────────────┘
                                    ▼
                             chiib:dev  (dev/)
                ┌───────────────────┼───────────────────┐
                ▼                   ▼                   ▼
         hot/ipc.odin      inspect/remote/       adb / odin / scripts
       (chiib-hot IPC)    (CINS JSON-RPC)     (desktop + Android runs)
```

## 1. `chiib:inspect/remote` Enhancements

- **Discovery files (`<runtime_dir>/chiib-inspect-<pid>.json`, mode `0600`):**
  - Mirrors `hot/ipc.odin` (`$XDG_RUNTIME_DIR`, fallback `/tmp`).
  - `Server_Config.no_discovery: bool` (default `false`, so discovery is written
    automatically when `server_start` succeeds and deleted on `server_stop`).
  - `Remote_Discovery` JSON: `{pid, port, token, app, platform}`.
  - `find_live_discoveries(allocator)` scans and prunes dead PIDs.
- **First-class `script.reload` RPC method:**
  - `Rpc_Request` adds `script_name: string` and `script_source: string`.
  - `Script_Reload_Handler :: proc(name, source: string, user: rawptr, allocator: mem.Allocator) -> (ok: bool, err: string)`.
  - `server_set_script_reloader(srv, fn, user)` lets any Luau-hosting app (desktop
    or Android) accept live script pushes from `chiib-ctl push <file.luau>`.

## 2. `chiib:dev` Package (`dev/`)

| File | Responsibility |
|---|---|
| `doc.odin` | Package contract, architecture overview, ownership rules |
| `manifest.odin` | `chiib.json` `Manifest` + `Android_Config` (`abis` list, `manifest` path), `find_manifest`, `load_manifest` (validated by `schemas/chiib.schema.json`) |
| `scaffold.odin` | `scaffold_project` generating `chiib.json`, editable `android/AndroidManifest.xml`, `ols.json`, `.zed/tasks.json`, and `desktop` / `mobile` / `hybrid` starters |
| `targets.odin` | `Target` (`Desktop`, `Android_Device`, `Android_Emulator`), `parse_adb_devices_output`, `discover_targets`, `adb_forward`, `adb_install_and_launch` |
| `sessions.odin` | Unified `Session` (`Hot_Host`, `Remote_Inspect`), `discover_sessions`, `resolve_session`, `hot_ipc_call`, `remote_rpc_call`, `push_luau_source` |
| `runner.odin` | `Run_Config`, `Managed_Process`, `detect_app_uses_hot`, `find_chiib_root`, `start_app`, `stop_app`, `build_and_run_android` |
| `editor.odin` | `open_in_editor(file, line)` (`$CHIIB_EDITOR`, `code --goto`, `zed`, `$EDITOR`) |
| `doctor.odin` | `Doctor_Check`, `run_doctor` checking `odin`, `chiib-hot`, `chiib-inspect`, `adb`, `ODIN_ANDROID_NDK`, `ANDROID_SDK_ROOT`, `javac`, `luau-lsp`, `ols`, `libchiib_luau.a` |
| `dev_test.odin` | Headless unit tests: `adb devices -l` parser, session discovery/resolution, hot-app detection, `script.reload` push end-to-end against a live `inspect/remote.Server`, `run_doctor` |

## 3. `tools/chiib-ctl` CLI Surface

Global flags: `--json`, `--target <id>`, `--session <id>`, `--pid <pid>`,
`--file <disc_path>`, `--host <h>`, `--port <p>`, `--token <t>`.

### Orchestration & Discovery
- `chiib-ctl new <dir> [--template desktop|mobile|hybrid] [--name N] [--package P]` — scaffold a new chiib project with `chiib.json`
- `chiib-ctl manifest [--json]` — inspect the resolved `chiib.json` manifest
- `chiib-ctl devices [--json]` — list desktop + connected Android targets
- `chiib-ctl sessions [--json]` — list live `chiib-hot` & `chiib-inspect` sessions
- `chiib-ctl run [<app_dir>] [--target <id>] [--hot] [--no-hot] [--backend <b|auto>] [--abi arm64,x86_64] [--inspect]` — reads `chiib.json` defaults when `<app_dir>` is omitted
- `chiib-ctl build-apk [<app_dir>] [--abi arm64,x86_64] [--out <path.apk>]` — packages an Android APK using `chiib.json` (`abis`, `manifest`, `min_sdk`, `target_sdk`, `version_code`, `version_name`) and the project's editable `AndroidManifest.xml`
- `chiib-ctl inspect [--app <dir>] [--session <id>]` — launch native `chiib-inspect` (auto-populates app dir from `chiib.json`)
- `chiib-ctl push [<file.luau>] [--module <name>] [--watch]` — live-push Luau source (reads `luau_entry` from `chiib.json` when omitted)
- `chiib-ctl open <file>[:<line>]` — open source location in VS Code / Zed
- `chiib-ctl doctor [--json]` — check toolchain and Android/Luau prerequisites

### Hot-Reload Host Commands (100% backward-compatible with legacy `chiib-ctl`)
- `chiib-ctl reload [--so <path>]`
- `chiib-ctl rollback`
- `chiib-ctl reset-state`
- `chiib-ctl info`
- `chiib-ctl stats`
- `chiib-ctl wake`
- `chiib-ctl quit`
- `chiib-ctl inspect-cmd <toggle|on|off|freeze|unfreeze|pick|capture>` (also accepted via legacy `inspect <subcmd>` when given a mode arg)

### Remote Inspector Queries (desktop or Android)
- `chiib-ctl hello [--json]`
- `chiib-ctl tree [--json]`
- `chiib-ctl state [--json]`
- `chiib-ctl logs [--limit <n>] [--tag <t>] [--json]`
- `chiib-ctl profile [--json]`
- `chiib-ctl freeze` / `chiib-ctl unfreeze`
- `chiib-ctl pick <x> <y> [--json]`

## 4. `tools/chiib-inspect` Native Companion Window

Embeds `chiib:dev` directly:
- **Dev Bar:** Target selector (`desktop` + ADB devices), App path input / `--app`,
  ▶ Run / ■ Stop / ↻ Reload buttons (spawns managed process or triggers hot
  reload), Session selector (auto-discovers live `chiib-inspect` sessions with
  zero manual port/token entry).
- **Inspector Tabs:** Tree (with clickable `file:line` jump via `dev.open_in_editor`),
  State, Logs, Profile, Auto-poll toggle, Freeze/Unfreeze.
- Keeps `--cli <method>` compatibility for scripts.

## 5. Ultra-thin IDE Integration

- **`editors/vscode/`:**
  - Strict project-scoped activation (`workspaceContains:chiib.json`, `workspaceContains:ui/declare.odin`, `onCommand:chiib.newProject`) and `chiib.isProject` context key so unrelated Odin/Luau workspaces stay clean.
  - Project scaffolding (`chiib: New Project`) via `chiib-ctl new`.
  - Status bar target picker (`chiib-ctl devices --json`).
  - Editor title & command palette actions: Run, Build APK, Reload, Push Luau, Open Companion Inspector, Doctor.
  - Auto-configures `luau-lsp.types.definitionFiles` with `luau/chiib.d.luau`.
- **`.zed/tasks.json`:**
  - Preconfigured Zed tasks calling `chiib-ctl` for Run (Hot), Reload, Push
    Luau, Open Inspector, and Doctor.

# chiib DevTools for VS Code

Focused VS Code integration wrapping the `chiib` CLI (`chiib`, `chiib-rpc`, `chiib-dap`, `chiib-inspect`).

## Features

- **Project-scoped activation:** Only activates in workspaces containing a `chiib.json` project manifest (or when invoking `chiib: New Project` / a chiib command).
- **Project scaffolding (`chiib: New Project`):** Create Odin or Luau projects (`--lang odin|luau`) with `desktop`, `mobile`, or `both` platforms plus `chiib.json`, `ols.json`, and `.zed/tasks.json`.
- **Target picker:** Switch between Desktop and connected Android devices/emulators; selection persists per workspace and refreshes as devices connect.
- **Run, Stop, Build APK, Reload:** Run and build through VS Code tasks with proper process handling; stop the active run from the status bar. The Reload status-bar command and `Ctrl/Cmd+Shift+F5` detect the project `lang` (`odin` vs `luau`) and call `chiib reload` for the right path: Odin hot DLL swap, or Luau script push (`luau_entry`/active `.luau` file).
- **DevTools Companion:** Launch the native `chiib-inspect` window from the editor. It renders the same inspector tabs/chrome as the in-app overlay (Tree, Box, Profile flame graph, Input, State, Logs, Capture/replay, and remote extension tabs like Network), with direct in-app pick, freeze, and capture controls. It attaches to remote-inspector dev targets (desktop or Android via ADB forwarding); attached external apps show Detach instead of Run. Release builds compile out inspector code/RPC listeners.
- **Pick from running app:** `chiib: Pick in Running App` arms `chiib-rpc pick begin`; click the desktop target or tap the Android device, then inspect the picked node in the companion. `chiib: Cancel App Pick` disarms.
- **CLI parity:** target selection, run/stop, hot reload, Luau push, device/emulator pairing, forward, build APK, doctor, and Luau type sync all map to `chiib` / `chiib-rpc` commands; new `chiib-rpc` subcommands expose snapshot, pick, capture, input injection, and extension calls headlessly.
- **Explicit Luau push:** Use `chiib: Push Luau File` to update a live Luau session. Automatic push on save is disabled by default; opt in with `chiib.pushLuauOnSave`.
- **Android helpers:** Wi-Fi pairing (code or QR), Wi-Fi connect, emulator launch, and port forwarding call the shared `chiib android ...` CLI so CLI and editor behavior stay aligned.
- **`luau-lsp` setup:** `chiib: Configure luau-lsp Definitions` runs `chiib sync-types` and wires `.chiib/chiib.d.luau`.

## Prerequisites

Install the native chiib tools into `~/.local/bin` (or onto your `PATH`), or let
the extension download the matching release tools into its extension storage
when prompted:

```sh
sh scripts/install-tools.sh
```

Set `chiib.cliPath` to point at a specific `chiib` binary, or `chiib.toolsDir` to
a directory containing the tools. Otherwise the extension prefers the
project-pinned tool version and its own managed version before `~/.local/bin`
and `PATH`.

## Build & Install Locally

```sh
cd editors/vscode
npm install
npm run compile
```

Then press `F5` in VS Code (Extension Development Host) or package with `npx @vscode/vsce package`.

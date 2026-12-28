# chiib DevTools for VS Code

Focused VS Code integration wrapping the `chiib` CLI (`chiib`, `chiib-rpc`, `chiib-dap`, `chiib-inspect`).

## Features

- **Project-scoped activation:** Only activates in chiib workspaces (`chiib.json`, `ols.json` referencing `"chiib"`, or the chiib repo itself).
- **Project scaffolding (`chiib: New Project`):** Create `desktop`, `mobile`, or `hybrid` projects with `chiib.json`, `ols.json`, and `.zed/tasks.json`.
- **Target picker:** Switch between Desktop and connected Android devices/emulators; selection persists per workspace and refreshes as devices connect.
- **Run, Stop, Build APK, Hot Reload:** Run and build through VS Code tasks with proper process handling; stop the active run from the status bar.
- **DevTools Companion:** Launch the native `chiib-inspect` window from the editor.
- **Explicit Luau push:** Use `chiib: Push Luau File` to update a live Luau session. Automatic push on save is disabled by default; opt in with `chiib.pushLuauOnSave`.
- **Android helpers:** Wi-Fi pairing (code or QR), Wi-Fi connect, emulator launch, and port forwarding call the shared `chiib android ...` CLI so CLI and editor behavior stay aligned.
- **`luau-lsp` setup:** `chiib: Configure luau-lsp Definitions` runs `chiib sync-types` and wires `.chiib/chiib.d.luau`.

## Prerequisites

Install the native chiib tools into `~/.local/bin` (or onto your `PATH`):

```sh
sh scripts/install-tools.sh
```

Set `chiib.cliPath` to point at a specific `chiib` binary, or `chiib.toolsDir` to a directory containing the tools.

## Build & Install Locally

```sh
cd editors/vscode
npm install
npm run compile
```

Then press `F5` in VS Code (Extension Development Host) or package with `npx @vscode/vsce package`.

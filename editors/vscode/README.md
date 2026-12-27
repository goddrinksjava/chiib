# chiib DevTools for VS Code

Ultra-thin VS Code extension wrapping `chiib-ctl` and `chiib-inspect`.

## Features

- **Project-Scoped Activation:** Only activates in real chiib workspaces (`chiib.json`, `ols.json` referencing `"chiib"`, or the chiib repo itself) — never clutters unrelated Odin or Luau repos.
- **Project Scaffolding (`chiib: New Project`):** Available from any empty window to scaffold `desktop`, `mobile`, or `hybrid` projects with `chiib.json`, `ols.json`, and `.zed/tasks.json`.
- **Status-bar Target Picker:** Switch between Desktop and connected Android devices/emulators (`chiib-ctl devices --json`).
- **One-click ▶ Run, ↻ Reload, Build APK, and 🔍 DevTools Companion:** Reads `chiib.json` (`entry`, `luau_entry`, `android.abis`, `android.permissions`) automatically.
- **Luau Live-Push:** Push `.luau` files (`chiib: Push Luau File`) or enable `chiib.autoPushLuauOnSave`.
- **`luau-lsp` Setup:** Run `chiib: Configure luau-lsp Definitions` to wire `luau/chiib.d.luau` into your workspace.

## Prerequisites

Install the native chiib tools into `~/.local/bin` (or onto your `PATH`):

```sh
sh scripts/install-tools.sh
```

## Build & Install Locally

```sh
cd editors/vscode
npm install
npm run compile
```

Then press `F5` in VS Code (Extension Development Host) or package with `npx @vscode/vsce package`.

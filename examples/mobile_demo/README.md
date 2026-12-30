# mobile_demo

Interactive Material 3 mobile widget showcase running on desktop (390×844) or Android:
- `chiib:widgets/material3`: Material 3 widgets (`top_bar`, `bottom_bar`, `list_tile`, `swipe_row`, `bottom_sheet`, `action_sheet`, `alert_dialog`, `picker`, `segmented_buttons`, `fab`, `snackbar`)
- `chiib:platform/mobile`: safe-area layout, paired with app-owned view state, `ui.transition_scope` / `ui.transition_layer`, and direct `ui.back_*` predictive-back handling
- `chiib:storage`: sandboxed atomic KV persistence
- `chiib:inspect/remote`: live remote inspector server on an ephemeral loopback port in dev builds (`CHIIB_INSPECT=true`)

Uses `chiib:app` installers for logging/storage/inspector/remote services (`docs/app.md`).

## Run

```sh
# desktop dev run with the remote inspector enabled:
chiib run examples/mobile_demo --inspect
# or directly:
odin run examples/mobile_demo -collection:chiib=. -define:CHIIB_INSPECT=true -o:none
```

Inspect live from another terminal:
```sh
chiib devtools
```

Building without `-define:CHIIB_INSPECT=true` (or `chiib build-apk`) omits the
remote inspector server. On Android use `chiib run examples/mobile_demo
--inspect --target <serial>`; there is no F12 overlay on the phone, so the
companion is the mobile inspection path (Tree/Box/Profile/Input/State/Logs,
Capture/Replay, and direct Pick by tapping the phone). Headless equivalents are
available under `chiib-rpc snapshot|pick|capture`. See
[../../docs/inspector.md](../../docs/inspector.md).

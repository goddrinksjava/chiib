# mobile_demo

Interactive Material 3 mobile widget showcase running on desktop (390×844) or Android:
- `chiib:widgets/mobile`: `top_bar`, `bottom_bar`, `Nav_Stack` with predictive back, `list_tile`, `swipe_row`, `bottom_sheet`, `action_sheet`, `alert_dialog`, `picker`, `segmented_buttons`, `fab`, `snackbar`
- `chiib:storage`: sandboxed atomic KV persistence
- `chiib:inspect/remote`: live remote inspector server on port `9229`

## Run

```sh
odin run examples/mobile_demo -collection:chiib=. -o:none
```

Inspect live from another terminal:
```sh
chiib-ctl inspect
```

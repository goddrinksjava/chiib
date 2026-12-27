# dataview

Virtualized 50,000-row table backed by flat arrays and `ui.vlist`. Only the visible rows are declared each frame, with keyboard navigation, auto-reveal, and click selection.

## Run

```sh
odin run examples/dataview -collection:chiib=. -o:none
```

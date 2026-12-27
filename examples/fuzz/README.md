# fuzz

Deterministic seeded fuzz driver for `chiib:ui`. Any crash or invariant failure prints the failing seed so it can be reproduced directly.

## Run

```sh
odin run examples/fuzz -collection:chiib=. -o:speed -- -seed 1 -count 2000
```

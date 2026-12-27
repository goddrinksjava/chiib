# perf

Per-pass performance benchmark measuring UI declaration and `end_frame` (layout + arbitration) separately on stress workloads with untimed warmup (>=200 iterations) and checksum guards against dead-code elimination.

## Run

```sh
odin run examples/perf -collection:chiib=. -o:speed
```

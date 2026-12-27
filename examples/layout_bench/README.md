# layout_bench

Data-layout microbenchmark comparing compact AoS, merge-scan ECS, and indexed hybrid node representations with untimed warmup and checksummed passes.

## Run

```sh
odin run examples/layout_bench -collection:chiib=. -o:speed
```

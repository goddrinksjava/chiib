package main

// Seeded fuzz driver for `chiib:ui`. Deterministic: the same seed range
// reproduces the exact same inputs. A crash or oracle failure prints the
// seed; re-run with `-seed N -count 1` to reproduce.
//
// Usage:
//   odin run examples/fuzz -collection:chiib=. [-o:speed] -- [-seed N] [-count N] [-v]

import "core:fmt"
import "core:os"
import "core:strconv"

main :: proc() {
	seed: u64 = 1
	count: u64 = 2000
	verbose := false
	args := os.args[1:]
	ai := 0
	for ai < len(args) {
		switch args[ai] {
		case "-seed":
			if ai + 1 < len(args) { seed = parse_u64(args[ai + 1]); ai += 1 }
		case "-count":
			if ai + 1 < len(args) { count = parse_u64(args[ai + 1]); ai += 1 }
		case "-v": verbose = true
		case: fmt.eprintf("fuzz: unknown arg %s\n", args[ai]); os.exit(2)
		}
		ai += 1
	}

	failures := 0
	i: u64 = 0
	for i < count {
		i += 1
		s := seed + i - 1
		if verbose { fmt.printf("seed %d\n", s) }
		// flush current seed BEFORE running: a crash mid-seed must be
		// attributable (stderr is unbuffered in Odin core)
		fmt.eprintf("seed %d\n", s)
		res := run_fuzz_input(s)
		if res != .Ok {
			fmt.eprintf("ORACLE FAIL seed=%d tag=%v (reproduce: -seed %d -count 1)\n", s, last_oracle_tag, s)
			failures += 1
			if failures >= 5 {
				fmt.eprintf("fuzz: stopping after 5 oracle failures\n")
				os.exit(1)
			}
		}
	}
	fmt.printf("fuzz: %d seeds ok, %d oracle failures\n", count - u64(failures), failures)
	if failures > 0 { os.exit(1) }
}

parse_u64 :: proc(s: string) -> u64 {
	v, ok := strconv.parse_u64(s)
	if !ok { fmt.eprintf("fuzz: bad number %s\n", s); os.exit(2) }
	return v
}

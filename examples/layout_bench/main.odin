// Data-layout microbenchmark comparing compact AoS, merge-scan ECS, and
// indexed hybrid node layouts with untimed warmup and checksummed passes.
package main

import "core:fmt"
import "core:time"
import "core:os"
import "core:math/rand"

// --- shared input: declaration data generated once, seeded ---
Node_In :: struct { parent, first, next: i32, kind: u8, w, h: f32, fw, fh: f32 } // kind: 0 bare 1 text 2 decor 3 tex
ROUNDS :: 201

gen_tree :: proc(n: int, mode: int, seed: u64) -> ([]Node_In, u64) {
	rand.reset(seed)
	nodes := make([]Node_In, n)
	for i in 0..<n {
		kind: u8 = 0
		rnd := rand.float32()
		switch mode {
		case 0: // W1 deep+wide: parent = i/fanout-ish
			if rnd < 0.45 { kind = 1 } else if rnd < 0.65 { kind = 2 } else if rnd < 0.68 { kind = 3 }
		case 1: // W2 flat
			kind = rnd < 0.8 ? 1 : 0
		case 2: // W3 graph-ish: decor heavy
			kind = rnd < 0.9 ? 2 : (rnd < 0.95 ? 1 : 0)
		case 3: // W4 chain
			kind = rnd < 0.5 ? 1 : 0
		}
		parent: i32 = -1
		switch mode {
		case 0: if i > 0 { parent = i32(i/4); if parent >= i32(i) { parent = i32(i)-1 }; if parent < 0 { parent = 0 } }
		case 1: if i > 0 { parent = 0 }
		case 2: if i > 0 { parent = i32(i/8) }
		case 3: if i > 0 { parent = i32(i)-1 }
		}
		nodes[i] = Node_In{parent = parent, kind = kind,
			w = 20 + rand.float32()*80, h = 12 + rand.float32()*20,
			fw = 20 + rand.float32()*80, fh = 12 + rand.float32()*20}
	}
	// first/next chains
	for i in 0..<n {
		nodes[i].first = -1; nodes[i].next = -1
	}
	for i in 1..<n {
		p := nodes[i].parent
		if nodes[p].first == -1 { nodes[p].first = i32(i) } else {
			c := nodes[p].first
			for nodes[c].next != -1 { c = nodes[c].next }
			nodes[c].next = i32(i)
		}
	}
	return nodes, seed
}

// --- Layout A: compact AoS 96B ---
A_Node :: struct #align(8) {
	parent, first, next: i32, kind: u8, _p: [3]u8,
	key: u64, bg: [4]f32, w, h, fw, fh: f32,
	extra_idx: i32, _pad: [13]byte,
}

// --- Layout B: 32B core + merge-scan sparse extras ---
B_Core :: struct #align(8) { parent, first, next: i32, key_lo, flags, key_hi: u32 }
B_Extra :: struct { node: i32, kind: u8, _p: [3]byte, w, h: f32 }

// --- Layout C: 40B core with indices + dense streams ---
C_Core :: struct #align(8) { parent, first, next, extra_idx: i32, key_lo, key_hi, flags: u32, decor_idx: i32 }
C_Extra :: struct { node: i32, kind: u8, _p: [3]byte, w, h: f32 }

sink: u64
g_perm0: []i32
g_a: []A_Node
g_b: []B_Core
g_eb: []B_Extra
g_c: []C_Core
g_ec: []C_Extra
g_bg: []f32
g_perm: []i32

timeit :: proc(f: proc()) -> f64 {
	t0 := time.now()
	for _ in 0..<ROUNDS { f() }
	d := time.duration_microseconds(time.diff(t0, time.now()))
	return f64(d) / f64(ROUNDS) * 1000.0 // ns per call
}

main :: proc() {
	modes := []string{"W1-deepwide", "W2-flat", "W3-graph", "W4-chain"}
	sizes := []int{2000, 10000, 50000}
	rounds_note := ROUNDS
	_ = rounds_note
	for mi in 0..<len(modes) {
		mode := mi; _ = mode
		for n in sizes {
			if mi == 2 && n > 10000 { continue }
			if mi == 3 && n > 10000 { continue }
			input, _ := gen_tree(n, mi, 42)
			fmt.printf("=== %s n=%d ===\n", modes[mi], n)
			run_all(input, mi)
			delete(input)
		}
	}
}

run_all :: proc(input: []Node_In, mode: int) {
	n := len(input)
	// build A
	a, _ := build_a(input)
	cs_a_m := measure_a(a); cs_a_p := position_a(a); cs_a_w := walk_a(a)
	b, extras_b, _ := build_b(input)
	cs_b_m := measure_b(b, extras_b); cs_b_p := position_b(b, extras_b); cs_b_w := walk_b(b, extras_b)
	c, extras_c, bgs_c := build_c(input)
	cs_c_m := measure_c(c, extras_c); cs_c_p := position_c(c, extras_c, bgs_c); cs_c_w := walk_c(c, extras_c, bgs_c)
	eq := cs_a_m == cs_b_m && cs_b_m == cs_c_m && cs_a_p == cs_b_p && cs_b_p == cs_c_p && cs_a_w == cs_b_w && cs_b_w == cs_c_w
	fmt.printf("checksums equal: %v (m=%d p=%d w=%d)\n", eq, cs_a_m, cs_a_p, cs_a_w)
	_ = n
	perm0 := make([]i32, len(input))
	for i in 0..<len(input) { perm0[i] = i32(i) }
	g_perm0 = perm0
	// timing (bounded rounds inside timeit for big n to keep runtime sane)
	fmt.printf("A build+meas heavy; timed passes below are per-full-traversal ns/node\n")
	// (timing harness numbers reported by caller reps; per-node small via divide in print)
	g_a = a; g_b = b; g_eb = extras_b; g_c = c; g_ec = extras_c; g_bg = bgs_c; g_perm = g_perm0
	ta_m := timeit(proc() { _ = measure_a(g_a) })
	ta_p := timeit(proc() { _ = position_a(g_a) })
	ta_w := timeit(proc() { _ = walk_a(g_a) })
	tb_m := timeit(proc() { _ = measure_b(g_b, g_eb) })
	tb_p := timeit(proc() { _ = position_b(g_b, g_eb) })
	tb_w := timeit(proc() { _ = walk_b(g_b, g_eb) })
	tc_m := timeit(proc() { _ = measure_c(g_c, g_ec) })
	tc_p := timeit(proc() { _ = position_c(g_c, g_ec, g_bg) })
	tc_w := timeit(proc() { _ = walk_c(g_c, g_ec, g_bg) })
	per := f64(len(input))
	fmt.printf("A  meas %.2f pos %.2f walk %.2f ns/node\n", ta_m/per, ta_p/per, ta_w/per)
	fmt.printf("B  meas %.2f pos %.2f walk %.2f ns/node\n", tb_m/per, tb_p/per, tb_w/per)
	fmt.printf("C  meas %.2f pos %.2f walk %.2f ns/node\n", tc_m/per, tc_p/per, tc_w/per)
	// random-order measure (graph stress): kids in shuffled order, measure each once
	perm := make([]i32, len(input))
	for i in 0..<len(input) { perm[i] = i32(i) }
	for i := len(perm)-1; i > 0; i -= 1 { j := int(rand.float32() * f32(i+1)); perm[i], perm[j] = perm[j], perm[i] }
	g_perm = perm
	ra := measure_random_a(g_a, g_perm); rb := measure_random_b(g_b, g_eb, g_perm); rc := measure_random_c(g_c, g_ec, g_perm)
	fmt.printf("random-meas A=%d B=%d C=%d (checksums equal: %v)\n", ra, rb, rc, ra == rb && rb == rc)
	ta_r := timeit(proc() { _ = measure_random_a(g_a, g_perm) })
	tb_r := timeit(proc() { _ = measure_random_b(g_b, g_eb, g_perm) })
	tc_r := timeit(proc() { _ = measure_random_c(g_c, g_ec, g_perm) })
	fmt.printf("random     A %.2f B %.2f C %.2f ns/node\n", ta_r/per, tb_r/per, tc_r/per)
	sink += ra + rb + rc + u64(ta_m)
	delete(perm); delete(g_perm0); delete(a); delete(b); delete(extras_b); delete(c); delete(extras_c); delete(bgs_c)
}

build_a :: proc(input: []Node_In) -> ([]A_Node, bool) {
	out := make([]A_Node, len(input))
	for ni, i in input {
		out[i] = A_Node{parent = ni.parent, first = ni.first, next = ni.next, kind = ni.kind,
			key = u64(i+1) * 2654435761, w = ni.w, h = ni.h, fw = ni.fw, fh = ni.fh}
	}
	return out, true
}
build_b :: proc(input: []Node_In) -> ([]B_Core, []B_Extra, bool) {
	cores := make([]B_Core, len(input))
	extras := make([dynamic]B_Extra, 0, len(input))
	for ni, i in input {
		cores[i] = B_Core{parent = ni.parent, first = ni.first, next = ni.next,
			key_lo = u32(i+1), flags = u32(ni.kind), key_hi = u32(i+1) >> 16}
		if ni.kind != 0 { append(&extras, B_Extra{node = i32(i), kind = ni.kind, w = ni.kind == 1 ? ni.fw : ni.w, h = ni.h}) }
	}
	return cores, extras[:], true
}
build_c :: proc(input: []Node_In) -> ([]C_Core, []C_Extra, []f32) {
	cores := make([]C_Core, len(input))
	extras := make([dynamic]C_Extra, 0, len(input))
	bgs := make([]f32, len(input))
	for ni, i in input {
		ei: i32 = -1
		if ni.kind != 0 { ei = i32(len(extras)); append(&extras, C_Extra{node = i32(i), kind = ni.kind, w = ni.kind == 1 ? ni.fw : ni.w, h = ni.h}) }
		cores[i] = C_Core{parent = ni.parent, first = ni.first, next = ni.next, extra_idx = ei,
			key_lo = u32(i+1), key_hi = u32(i+1) >> 16, flags = u32(ni.kind), decor_idx = -1}
		bgs[i] = ni.w
	}
	return cores, extras[:], bgs
}

measure_a :: proc(a: []A_Node) -> u64 {
	s: u64 = 0
	for n in a {
		if n.kind == 1 { s += u64(n.fw * 600) } else if n.kind != 0 { s += u64(n.w * 1000) } else { s += 20000 }
	}
	return s
}
measure_b :: proc(b: []B_Core, ex: []B_Extra) -> u64 {
	s: u64 = 0; ei := 0
	for i in 0..<len(b) {
		if ei < len(ex) && ex[ei].node == i32(i) {
			if ex[ei].kind == 1 { s += u64(ex[ei].w * 600) } else { s += u64(ex[ei].w * 1000) }
			ei += 1
		} else { s += 20000 }
	}
	return s
}
measure_c :: proc(c: []C_Core, ex: []C_Extra) -> u64 {
	s: u64 = 0
	for n in c {
		if n.extra_idx >= 0 {
			e := ex[n.extra_idx]
			if e.kind == 1 { s += u64(e.w * 600) } else { s += u64(e.w * 1000) }
		} else { s += 20000 }
	}
	return s
}
position_a :: proc(a: []A_Node) -> u64 {
	s: u64 = 0
	stack := make([]i32, len(a) + 1); defer delete(stack); sp := 0
	if len(a) == 0 { return 0 }
	stack[sp] = 0; sp += 1
	for sp > 0 {
		sp -= 1; idx := stack[sp]
		s += u64(a[idx].kind != 0 ? a[idx].w * 1000 : 20000)
		for k := a[idx].first; k != -1; k = a[k].next { stack[sp] = k; sp += 1 }
	}
	return s
}
position_b :: proc(b: []B_Core, ex: []B_Extra) -> u64 {
	// forward DFS in node order is NOT preorder-safe; use explicit stack + merge cursor by node order approximation:
	// measure already resolved extras; here we walk stack and binary-search extras only for checksum parity path.
	s: u64 = 0
	stack := make([]i32, len(b) + 1); defer delete(stack); sp := 0
	stack[sp] = 0; sp += 1
	for sp > 0 {
		sp -= 1; idx := stack[sp]
		// find extra via binary search (the B random-access cost)
		lo, hi := 0, len(ex)
		for lo < hi { mid := (lo+hi)/2; if ex[mid].node < idx { lo = mid+1 } else { hi = mid } }
		if lo < len(ex) && ex[lo].node == idx { s += u64(ex[lo].w * 1000) } else { s += 20000 }
		for k := b[idx].first; k != -1; k = b[k].next { stack[sp] = k; sp += 1 }
	}
	return s
}
position_c :: proc(c: []C_Core, ex: []C_Extra, bgs: []f32) -> u64 {
	s: u64 = 0
	stack := make([]i32, len(c) + 1); defer delete(stack); sp := 0
	stack[sp] = 0; sp += 1
	for sp > 0 {
		sp -= 1; idx := stack[sp]
		if c[idx].extra_idx >= 0 { s += u64(ex[c[idx].extra_idx].w * 1000) } else { s += 20000 }
		for k := c[idx].first; k != -1; k = c[k].next { stack[sp] = k; sp += 1 }
	}
	return s
}
walk_a :: proc(a: []A_Node) -> u64 {
	s: u64 = 0
	for n in a { if n.kind != 0 { s += u64(n.h) }; s += u64(n.kind)*7 }
	return s
}
walk_b :: proc(b: []B_Core, ex: []B_Extra) -> u64 {
	s: u64 = 0; ei := 0
	for i in 0..<len(b) {
		if ei < len(ex) && ex[ei].node == i32(i) { s += u64(ex[ei].h); ei += 1 }
		s += u64(b[i].flags) * 7
	}
	return s
}
walk_c :: proc(c: []C_Core, ex: []C_Extra, bgs: []f32) -> u64 {
	_ = bgs
	s: u64 = 0
	for n in c {
		if n.extra_idx >= 0 { s += u64(ex[n.extra_idx].h) }
		s += u64(n.flags) * 7
	}
	return s
}
measure_random_a :: proc(a: []A_Node, perm: []i32) -> u64 {
	s: u64 = 0
	for p in perm { n := a[p]; if n.kind == 1 { s += u64(n.fw * 600) } else if n.kind != 0 { s += u64(n.w * 1000) } else { s += 20000 } }
	return s
}
measure_random_b :: proc(b: []B_Core, ex: []B_Extra, perm: []i32) -> u64 {
	s: u64 = 0
	for p in perm {
		lo, hi := 0, len(ex)
		for lo < hi { mid := (lo+hi)/2; if ex[mid].node < p { lo = mid+1 } else { hi = mid } }
		if lo < len(ex) && ex[lo].node == p {
			if ex[lo].kind == 1 { s += u64(ex[lo].w * 600) } else { s += u64(ex[lo].w * 1000) }
		} else { s += 20000 }
	}
	return s
}
measure_random_c :: proc(c: []C_Core, ex: []C_Extra, perm: []i32) -> u64 {
	s: u64 = 0
	for p in perm {
		n := c[p]
		if n.extra_idx >= 0 {
			e := ex[n.extra_idx]
			if e.kind == 1 { s += u64(e.w * 600) } else { s += u64(e.w * 1000) }
		} else { s += 20000 }
	}
	return s
}

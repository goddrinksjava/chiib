package audio

// Lock-free single-producer / single-consumer frame ring. The producer
// (decode thread) owns write_idx and discard_until; the consumer (RT
// audio callback) owns read_idx. Counters are monotonic u64 frame
// counts; slot index is counter & mask over a power-of-two capacity.
//
// Flush protocol: producer stores discard_until = write_idx (release).
// The consumer advances read_idx = max(read_idx, discard_until) before
// reading, so neither counter gains a second writer — no lock is taken
// on the realtime path and flush is safe with RT_PROCESS callbacks.

import "core:mem"
import "core:sync"

// Sample_Ring is a lock-free interleaved f32 frame ring. Its zero value
// is uninitialized; call sample_ring_init before use.
Sample_Ring :: struct {
	buffer:         []f32,
	allocator:      mem.Allocator,
	channels:       i32,
	cap_frames:     int,
	mask:           u64,
	read_idx:       u64, // consumer-only writer
	write_idx:      u64, // producer-only writer
	discard_until:  u64, // producer publish for consumer flush
	underrun_frames: u64, // atomic sum of missing frames
}

// sample_ring_init allocates a ring with at least cap_frames frames
// (rounded up to the next power of two) and `channels` interleaved
// channels. Returns false on invalid arguments or allocation failure.
sample_ring_init :: proc(ring: ^Sample_Ring, cap_frames: int, channels: int, allocator := context.allocator) -> bool {
	if ring == nil || cap_frames <= 0 || channels <= 0 { return false }
	cap := 1
	for cap < cap_frames { cap <<= 1 }
	buf := make([]f32, cap * channels, allocator)
	if buf == nil { return false }
	ring^ = Sample_Ring{
		buffer = buf,
		allocator = allocator,
		channels = i32(channels),
		cap_frames = cap,
		mask = u64(cap - 1),
	}
	return true
}

// sample_ring_free releases the ring buffer and clears its state.
sample_ring_free :: proc(ring: ^Sample_Ring) {
	if ring == nil { return }
	if ring.buffer != nil { delete(ring.buffer, ring.allocator) }
	ring^ = Sample_Ring{}
}

// sample_ring_available_write_frames returns how many frames the
// producer can currently write without overwriting unread frames.
sample_ring_available_write_frames :: proc(ring: ^Sample_Ring) -> int {
	if ring == nil || ring.buffer == nil { return 0 }
	w := sync.atomic_load_explicit(&ring.write_idx, .Relaxed)
	r := sync.atomic_load_explicit(&ring.read_idx, .Acquire)
	if w < r { return 0 }
	used := w - r
	if used >= u64(ring.cap_frames) { return 0 }
	return ring.cap_frames - int(used)
}

// sample_ring_available_read_frames returns queued frames available to
// the consumer after applying any pending flush discard.
sample_ring_available_read_frames :: proc(ring: ^Sample_Ring) -> int {
	if ring == nil || ring.buffer == nil { return 0 }
	r := sync.atomic_load_explicit(&ring.read_idx, .Relaxed)
	d := sync.atomic_load_explicit(&ring.discard_until, .Acquire)
	if d > r { r = d }
	w := sync.atomic_load_explicit(&ring.write_idx, .Acquire)
	if w <= r { return 0 }
	n := w - r
	if n > u64(ring.cap_frames) { n = u64(ring.cap_frames) }
	return int(n)
}

// sample_ring_write writes as many interleaved frames from `samples_f32`
// as fit, returning frames written (partial write is normal backpressure,
// not an error) and .Unavailable for an uninitialized ring.
sample_ring_write :: proc(ring: ^Sample_Ring, samples_f32: []f32) -> (frames_written: int, err: Sink_Error) {
	if ring == nil || ring.buffer == nil || ring.channels <= 0 { return 0, .Unavailable }
	ch := int(ring.channels)
	requested := len(samples_f32) / ch
	if requested <= 0 { return 0, .None }
	w := sync.atomic_load_explicit(&ring.write_idx, .Relaxed)
	r := sync.atomic_load_explicit(&ring.read_idx, .Acquire)
	used := w >= r ? w - r : u64(ring.cap_frames)
	if used >= u64(ring.cap_frames) { return 0, .None }
	free := ring.cap_frames - int(used)
	n := min(requested, free)
	for f in 0..<n {
		slot := int((w + u64(f)) & ring.mask)
		src_base := f * ch
		dst_base := slot * ch
		for c in 0..<ch {
			ring.buffer[dst_base + c] = samples_f32[src_base + c]
		}
	}
	sync.atomic_store_explicit(&ring.write_idx, w + u64(n), .Release)
	return n, .None
}

// sample_ring_read_or_silence fills `out` (interleaved f32) from the
// ring, zero-filling any unavailable remainder and adding those missing
// frames to underrun_frames. Returns the number of real frames consumed.
sample_ring_read_or_silence :: proc "contextless" (ring: ^Sample_Ring, out: []f32) -> int {
	ch := ring != nil ? int(ring.channels) : 0
	if ring == nil || ring.buffer == nil || ch <= 0 {
		for i in 0..<len(out) { out[i] = 0 }
		return 0
	}
	requested := len(out) / ch
	if requested <= 0 {
		for i in 0..<len(out) { out[i] = 0 }
		return 0
	}
	// Consumer applies any pending producer flush to its own counter.
	d := sync.atomic_load_explicit(&ring.discard_until, .Acquire)
	r := sync.atomic_load_explicit(&ring.read_idx, .Relaxed)
	if d > r {
		r = d
		sync.atomic_store_explicit(&ring.read_idx, r, .Release)
	}
	w := sync.atomic_load_explicit(&ring.write_idx, .Acquire)
	avail := w > r ? w - r : 0
	n := requested
	if u64(n) > avail { n = int(avail) }
	for f in 0..<n {
		slot := int((r + u64(f)) & ring.mask)
		src_base := slot * ch
		dst_base := f * ch
		for c in 0..<ch {
			out[dst_base + c] = ring.buffer[src_base + c]
		}
	}
	if n > 0 {
		sync.atomic_store_explicit(&ring.read_idx, r + u64(n), .Release)
	}
	for i in n * ch..<len(out) { out[i] = 0 }
	missing := requested - n
	if missing > 0 {
		sync.atomic_add_explicit(&ring.underrun_frames, u64(missing), .Relaxed)
	}
	return n
}

// sample_ring_flush records a producer-side discard point at the current
// write cursor; the RT consumer skips all queued frames up to it on its
// next read. Lock-free and callable from any producer/UI thread.
sample_ring_flush :: proc(ring: ^Sample_Ring) {
	if ring == nil || ring.buffer == nil { return }
	w := sync.atomic_load_explicit(&ring.write_idx, .Relaxed)
	sync.atomic_store_explicit(&ring.discard_until, w, .Release)
}

// sample_ring_underrun_frames returns the cumulative missing-frame count.
sample_ring_underrun_frames :: proc(ring: ^Sample_Ring) -> u64 {
	if ring == nil { return 0 }
	return sync.atomic_load_explicit(&ring.underrun_frames, .Relaxed)
}

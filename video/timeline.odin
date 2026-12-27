package video

// Deterministic PTS pacing over queued future frames. Never performs
// catch-up seeking: late frames are dropped and counted.

// Timeline tracks the displayed PTS, dropped-frame metric, and EOS.
Timeline :: struct {
	has_current:   bool,
	current_pts_ns: i64,
	dropped_frames: u64,
	eos:           bool,
}

// Timeline_Decision is one selection result. present_index == -1 means
// keep displaying the current frame; next_due_ns/has_next describe the
// next queued presentation deadline (false when none remains).
Timeline_Decision :: struct {
	present_index: i32,
	drop_count:    u32,
	next_due_ns:   i64,
	has_next:      bool,
}

// timeline_select scans queued_pts (monotonic FIFO order) and picks the
// latest index k with queued_pts[k] <= now_ns, dropping 0..<k (counted
// in timeline.dropped_frames and drop_count). With no due frame it holds
// the current frame and reports queued_pts[0] as next_due_ns. With an
// empty queue and eos set it holds the last frame with has_next=false.
timeline_select :: proc(tl: ^Timeline, now_ns: i64, queued_pts: []i64) -> Timeline_Decision {
	if len(queued_pts) == 0 {
		return Timeline_Decision{present_index = -1, drop_count = 0, next_due_ns = 0, has_next = false}
	}
	k := -1
	for i in 0..<len(queued_pts) {
		if queued_pts[i] <= now_ns {
			k = i
		} else {
			break
		}
	}
	if k < 0 {
		return Timeline_Decision{present_index = -1, drop_count = 0, next_due_ns = queued_pts[0], has_next = true}
	}
	if k > 0 {
		tl.dropped_frames += u64(k)
	}
	tl.has_current = true
	tl.current_pts_ns = queued_pts[k]
	has_next := k + 1 < len(queued_pts)
	return Timeline_Decision{
		present_index = i32(k),
		drop_count = u32(k),
		next_due_ns = has_next ? queued_pts[k + 1] : 0,
		has_next = has_next,
	}
}

// timeline_reset clears playback position and EOS on seek; dropped
// statistics are kept unless reset_dropped is true.
timeline_reset :: proc(tl: ^Timeline, reset_dropped := false) {
	tl.has_current = false
	tl.current_pts_ns = 0
	tl.eos = false
	if reset_dropped { tl.dropped_frames = 0 }
}

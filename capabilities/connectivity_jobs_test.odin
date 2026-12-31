package capabilities

import "core:testing"
import plug "chiib:plugin"

@(test)
test_connectivity_lazy_watcher_and_delivery :: proc(t: ^testing.T) {
	State :: struct {
		starts:   int,
		stops:    int,
		wakes:    int,
		received: int,
		last:     Connectivity_State,
	}
	st: State

	h: Host
	host_init(&h, Host_Config{
		hooks = Host_Hooks{
			user = &st,
			connectivity_query = proc(u: rawptr) -> Connectivity_State {
				_ = u
				return Connectivity_State{network = .Ethernet, metered = false, validated = true}
			},
			connectivity_watch_start = proc(u: rawptr, host: ^Host) {
				_ = host
				(cast(^State)u).starts += 1
			},
			connectivity_watch_stop = proc(u: rawptr, host: ^Host) {
				_ = host
				(cast(^State)u).stops += 1
			},
		},
		on_wake = proc(u: rawptr) { (cast(^State)u).wakes += 1 },
		wake_user = &st,
	})
	defer host_destroy(&h)

	// One-shot query does NOT start the background watcher.
	q := connectivity(&h)
	testing.expect_value(t, q.network, Network_Type.Ethernet)
	testing.expect_value(t, st.starts, 0)
	testing.expect_value(t, st.stops, 0)

	// First subscriber lazily starts the watcher; second does not re-start.
	s1 := connectivity_subscribe(&h, proc(s: Connectivity_State, u: rawptr) {
		st := cast(^State)u
		st.received += 1
		st.last = s
	}, &st)
	testing.expect_value(t, st.starts, 1)

	s2 := connectivity_subscribe(&h, proc(s: Connectivity_State, u: rawptr) {
		_, _ = s, u
	}, &st)
	testing.expect_value(t, st.starts, 1)

	// Injecting a change wakes the app and delivers on connectivity_poll.
	connectivity_inject(&h, Connectivity_State{network = .Cellular, metered = true, validated = true})
	testing.expect_value(t, st.wakes, 1)
	testing.expect_value(t, st.received, 0)

	connectivity_poll(&h)
	testing.expect_value(t, st.received, 1)
	testing.expect_value(t, st.last.network, Network_Type.Cellular)
	testing.expect_value(t, st.last.metered, true)

	// Identical push is deduplicated (no wake, no redelivery).
	connectivity_inject(&h, Connectivity_State{network = .Cellular, metered = true, validated = true})
	testing.expect_value(t, st.wakes, 1)
	connectivity_poll(&h)
	testing.expect_value(t, st.received, 1)

	// Unsubscribing first keeps watcher alive; unsubscribing last stops it.
	connectivity_unsubscribe(&h, s1)
	testing.expect_value(t, st.stops, 0)
	connectivity_unsubscribe(&h, s2)
	testing.expect_value(t, st.stops, 1)
}

@(test)
test_jobs_desktop_unsupported_and_handler_dispatch :: proc(t: ^testing.T) {
	// Desktop host (no job hooks) returns .Unsupported_Platform.
	h: Host
	host_init(&h)
	defer host_destroy(&h)

	testing.expect_value(t, job_schedule(&h, {id = "sync"}).kind, plug.Error_Kind.Unsupported_Platform)
	testing.expect_value(t, job_cancel(&h, "sync").kind, plug.Error_Kind.Unsupported_Platform)
	testing.expect_value(t, job_cancel_all(&h).kind, plug.Error_Kind.Unsupported_Platform)
	_, err := job_is_scheduled(&h, "sync")
	testing.expect_value(t, err.kind, plug.Error_Kind.Unsupported_Platform)

	// Empty id fails validation before hitting platform hooks.
	testing.expect_value(t, job_schedule(&h, {}).kind, plug.Error_Kind.Invalid_Args)

	// Single global handler dispatches cleanly and sees cancellation flag.
	Seen :: struct {
		id:      string,
		payload: string,
		saw_cancel: bool,
	}
	seen: Seen
	job_set_handler(proc(ctx: Job_Context, u: rawptr) -> Job_Outcome {
		s := cast(^Seen)u
		s.id = ctx.id
		s.payload = ctx.payload
		s.saw_cancel = job_is_cancelled(ctx)
		if ctx.id == "retry_me" { return .Retry }
		return .Success
	}, &seen)
	defer job_set_handler(nil, nil)

	cancelled := false
	testing.expect_value(t, job_dispatch("sync_feed", `{"page":1}`, &cancelled), Job_Outcome.Success)
	testing.expect_value(t, seen.id, "sync_feed")
	testing.expect_value(t, seen.payload, `{"page":1}`)
	testing.expect_value(t, seen.saw_cancel, false)

	cancelled = true
	testing.expect_value(t, job_dispatch("retry_me", "", &cancelled), Job_Outcome.Retry)
	testing.expect_value(t, seen.saw_cancel, true)
}

package maint

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"

// Job_Fn executes one unit of work in the parallel pool and returns
// `(ok, output)` where `output` is printed on failure (or when non-empty).
Job_Fn :: proc(user: rawptr) -> (ok: bool, output: string)

Job :: struct {
	name:     string,
	fn:       Job_Fn,
	user:     rawptr,
	ok:       bool,
	output:   string,
	finished: bool,
}

Pool_State :: struct {
	jobs: []Job,
	next: int,
	mu:   sync.Mutex,
}

default_jobs :: proc() -> int {
	if env, ok := os.lookup_env("JOBS", context.temp_allocator); ok && len(env) > 0 {
		if n, pok := strconv.parse_int(strings.trim_space(env)); pok && n > 0 {
			return n
		}
	}
	n := 4
	if ok, out := exec_cmd({"nproc"}); ok {
		if parsed, pok := strconv.parse_int(strings.trim_space(out)); pok && parsed > 0 {
			n = parsed
		}
		delete(out)
	}
	if n > 6 { n = 6 }
	return n
}

@(private = "file")
pool_worker :: proc(t: ^thread.Thread) {
	ps := cast(^Pool_State)t.data
	for {
		sync.mutex_lock(&ps.mu)
		idx := ps.next
		if idx < len(ps.jobs) {
			ps.next += 1
		}
		sync.mutex_unlock(&ps.mu)
		if idx >= len(ps.jobs) { break }

		ok, out := ps.jobs[idx].fn(ps.jobs[idx].user)
		ps.jobs[idx].ok = ok
		ps.jobs[idx].output = out
		ps.jobs[idx].finished = true
		free_all(context.temp_allocator)
	}
}

// run_jobs executes `jobs` across `workers` threads, prints outputs in submission
// order, and returns true iff every job succeeded.
run_jobs :: proc(jobs: []Job, workers: int) -> bool {
	if len(jobs) == 0 { return true }
	w := min(max(workers, 1), len(jobs))
	ps := Pool_State{jobs = jobs}

	threads := make([dynamic]^thread.Thread, 0, w)
	defer delete(threads)
	for _ in 0 ..< w {
		th := thread.create(pool_worker)
		th.data = &ps
		thread.start(th)
		append(&threads, th)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}

	all_ok := true
	for &j in jobs {
		if !j.ok {
			fmt.eprintf("FAILED [%s]:\n%s\n", j.name, strings.trim_space(j.output))
			all_ok = false
		} else if len(strings.trim_space(j.output)) > 0 {
			fmt.println(strings.trim_right_space(j.output))
		}
		delete(j.output)
	}
	return all_ok
}

// exec_cmd runs `argv` and returns `(ok, combined_output)` allocated with `context.allocator`.
exec_cmd :: proc(argv: []string, env: []string = nil) -> (ok: bool, output: string) {
	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = argv,
		env     = env,
	}, context.temp_allocator)
	b := strings.builder_make(context.allocator)
	if perr != nil {
		fmt.sbprintf(&b, "exec %s failed: %v", len(argv) > 0 ? argv[0] : "", perr)
		return false, strings.to_string(b)
	}
	if len(out) > 0 { strings.write_bytes(&b, out) }
	if len(err_b) > 0 {
		if len(out) > 0 && out[len(out) - 1] != '\n' { strings.write_byte(&b, '\n') }
		strings.write_bytes(&b, err_b)
	}
	return st.exit_code == 0, strings.to_string(b)
}

package plugin

import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_value_clone_and_json :: proc(t: ^testing.T) {
	m := make(map[string]Value)
	m[strings.clone("count")] = i64(42)
	m[strings.clone("name")] = strings.clone("chiib")
	arr := make([]Value, 2)
	arr[0] = true
	arr[1] = f64(3.5)
	m[strings.clone("flags")] = arr
	defer value_destroy(m)

	cloned := value_clone(m)
	defer value_destroy(cloned)

	v_cnt, ok_cnt := value_map_get(cloned, "count")
	testing.expect(t, ok_cnt)
	iv, ok_i := value_as_i64(v_cnt)
	testing.expect(t, ok_i && iv == 42)

	js, ok_j := value_to_json(cloned)
	defer delete(js)
	testing.expect(t, ok_j && len(js) > 0)

	parsed, ok_p := value_from_json(transmute([]u8)js)
	defer value_destroy(parsed)
	testing.expect(t, ok_p)
	v_name, ok_n := value_map_get(parsed, "name")
	testing.expect(t, ok_n)
	s, ok_s := value_as_string(v_name)
	testing.expect(t, ok_s && s == "chiib")
}

@(test)
test_registry_call_and_policy :: proc(t: ^testing.T) {
	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)

	echo :: proc(args: Value, user: rawptr, allocator: mem.Allocator) -> (Value, Error) {
		return value_clone(args, allocator), {}
	}
	register_method(&reg, "echo", "say", echo)

	// Denied by zero-value policy.
	pol := Policy{}
	defer policy_destroy(&pol)
	_, err := call(&reg, &pol, "echo", "say", string("hi"))
	testing.expect_value(t, err.kind, Error_Kind.Policy_Denied)

	// Allowed by channel.method grant.
	pol.allowed_channels = {"echo.say"}
	res, err2 := call(&reg, &pol, "echo", "say", string("hi"))
	defer value_destroy(res)
	testing.expect_value(t, err2.kind, Error_Kind.None)
	s, ok := value_as_string(res)
	testing.expect(t, ok && s == "hi")

	// Unknown method still fails even when channel allowed.
	pol.allowed_channels = {"echo"}
	_, err3 := call(&reg, &pol, "echo", "nope")
	testing.expect_value(t, err3.kind, Error_Kind.Unknown_Method)

	// Approval callback with Allow_Always caches grant.
	approvals := 0
	pol2 := Policy{
		on_approval = proc(ch, m: string, args: Value, user: rawptr) -> Approval_Decision {
			cnt := (^int)(user)
			cnt^ += 1
			return .Allow_Always
		},
		approval_user = &approvals,
	}
	defer policy_destroy(&pol2)
	r1, e1 := call(&reg, &pol2, "echo", "say", i64(7))
	defer value_destroy(r1)
	testing.expect_value(t, e1.kind, Error_Kind.None)
	r2, e2 := call(&reg, &pol2, "echo", "say", i64(8))
	defer value_destroy(r2)
	testing.expect_value(t, e2.kind, Error_Kind.None)
	testing.expect_value(t, approvals, 1)
}

@(test)
test_policy_host_matching_and_events :: proc(t: ^testing.T) {
	pol := Policy{allowed_http_hosts = {"api.example.com", "*.trusted.org"}}
	testing.expect(t, policy_allows_host(&pol, "API.EXAMPLE.COM"))
	testing.expect(t, policy_allows_host(&pol, "sub.trusted.org"))
	testing.expect(t, !policy_allows_host(&pol, "trusted.org"))
	testing.expect(t, !policy_allows_host(&pol, "evil.com"))

	reg: Registry
	registry_init(&reg)
	defer registry_destroy(&reg)

	received: i64 = 0
	sub := subscribe(&reg, "sensor", proc(ch, ev: string, payload: Value, user: rawptr) {
		if v, ok := value_as_i64(payload); ok { (^i64)(user)^ += v }
	}, &received)

	emit_event(&reg, "sensor", "tick", i64(10))
	emit_event(&reg, "sensor", "tick", i64(5))
	unsubscribe(&reg, "sensor", sub)
	emit_event(&reg, "sensor", "tick", i64(100))
	testing.expect_value(t, received, i64(15))
}

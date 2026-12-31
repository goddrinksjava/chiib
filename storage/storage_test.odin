package storage

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import plug "chiib:plugin"

@(private = "file")
make_temp_root :: proc(tag: string) -> string {
	dir := fmt.aprintf("/tmp/chiib-storage-test-%s-%d", tag, time.now()._nsec)
	_ = os.make_directory_all(dir)
	return dir
}

@(test)
test_sandbox_path_traversal_and_quota :: proc(t: ^testing.T) {
	root := make_temp_root("sec")
	defer {
		_ = os.remove_all(root)
		delete(root)
	}

	// Bad namespace rejected.
	bad: Store
	testing.expect_value(t, store_open(&bad, {root_dir = root, namespace = "../evil"}), Error.Invalid_Namespace)

	s: Store
	testing.expect_value(t, store_open(&s, {root_dir = root, namespace = "mod1", quota_bytes = 64}), Error.None)
	defer store_close(&s)

	// Path traversal attacks must all fail with Invalid_Path.
	testing.expect_value(t, file_write(&s, "../escape.txt", transmute([]u8)string("x")), Error.Invalid_Path)
	testing.expect_value(t, file_write(&s, "/etc/passwd", transmute([]u8)string("x")), Error.Invalid_Path)
	testing.expect_value(t, file_write(&s, "a/../../b", transmute([]u8)string("x")), Error.Invalid_Path)

	// Valid nested file succeeds.
	testing.expect_value(t, file_write(&s, "notes/day1.txt", transmute([]u8)string("hello world")), Error.None)
	testing.expect(t, file_exists(&s, "notes/day1.txt"))
	got, rerr := file_read(&s, "notes/day1.txt")
	defer delete(got)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, string(got), "hello world")

	// Exceeding 64-byte quota fails cleanly without corrupting existing data.
	big := make([]u8, 100)
	defer delete(big)
	testing.expect_value(t, file_write(&s, "too_big.bin", big), Error.Quota_Exceeded)

	// Deleting frees quota.
	testing.expect_value(t, file_delete(&s, "notes/day1.txt"), Error.None)
	testing.expect(t, !file_exists(&s, "notes/day1.txt"))
	used, quota := store_usage(&s)
	testing.expect_value(t, used, u64(0))
	testing.expect_value(t, quota, u64(64))
}

@(test)
test_nested_directory_acl_rules :: proc(t: ^testing.T) {
	// 1. /foo allowed RW, /foo/bar denied; segment boundary respected.
	rules_deny_nested := []Path_Rule{
		{dir = "/foo", access = .Read_Write},
		{dir = "/foo/bar", access = .Deny},
	}
	testing.expect_value(t, check_access(rules_deny_nested, "foo/a.txt"), Access.Read_Write)
	testing.expect_value(t, check_access(rules_deny_nested, "foo/sub/a.txt"), Access.Read_Write)
	testing.expect_value(t, check_access(rules_deny_nested, "foo/bar/secret.txt"), Access.Deny)
	testing.expect_value(t, check_access(rules_deny_nested, "foo/bar/deep/x.txt"), Access.Deny)
	testing.expect_value(t, check_access(rules_deny_nested, "foobar/a.txt"), Access.Deny)
	testing.expect_value(t, check_access(rules_deny_nested, "other.txt"), Access.Deny)

	// 2. Inverse: /foo denied, /foo/bar allowed Read (and /foo/bar/out RW).
	rules_allow_nested := []Path_Rule{
		{dir = "foo", access = .Deny},
		{dir = "foo/bar", access = .Read},
		{dir = "foo/bar/out", access = .Read_Write},
	}
	testing.expect_value(t, check_access(rules_allow_nested, "foo/a.txt"), Access.Deny)
	testing.expect_value(t, check_access(rules_allow_nested, "foo/bar/in.txt"), Access.Read)
	testing.expect_value(t, check_access(rules_allow_nested, "foo/bar/out/res.txt"), Access.Read_Write)

	// 3. Enforce on real Store + file_list filtering.
	root := make_temp_root("acl")
	defer {
		_ = os.remove_all(root)
		delete(root)
	}
	s: Store
	testing.expect_value(t, store_open(&s, {root_dir = root, namespace = "app"}), Error.None)
	defer store_close(&s)

	testing.expect_value(t, file_write(&s, "foo/public.txt", transmute([]u8)string("ok")), Error.None)
	testing.expect_value(t, file_write(&s, "foo/bar/secret.txt", transmute([]u8)string("nope")), Error.None)
	testing.expect_value(t, file_write(&s, "other/x.txt", transmute([]u8)string("x")), Error.None)

	// Under rules_deny_nested: foo/public.txt RW, foo/bar/secret.txt denied.
	data, rerr := file_read(&s, "foo/public.txt", context.allocator, rules_deny_nested)
	defer delete(data)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, string(data), "ok")

	_, derr := file_read(&s, "foo/bar/secret.txt", context.allocator, rules_deny_nested)
	testing.expect_value(t, derr, Error.Access_Denied)
	testing.expect_value(t, file_write(&s, "foo/bar/new.txt", transmute([]u8)string("z"), rules_deny_nested), Error.Access_Denied)
	testing.expect(t, !file_exists(&s, "foo/bar/secret.txt", rules_deny_nested))

	// file_list hides denied subtrees.
	listed := file_list(&s, context.allocator, rules_deny_nested)
	defer {
		for p in listed { delete(p) }
		delete(listed)
	}
	testing.expect_value(t, len(listed), 1)
	if len(listed) == 1 {
		testing.expect_value(t, listed[0], "foo/public.txt")
	}

	// Read-only rule allows read, blocks write and delete.
	testing.expect_value(t, file_write(&s, "foo/bar/in.txt", transmute([]u8)string("ro"), rules_allow_nested), Error.Access_Denied)
	testing.expect_value(t, file_delete(&s, "foo/bar/secret.txt", rules_allow_nested), Error.Access_Denied)
	ro_data, ro_err := file_read(&s, "foo/bar/secret.txt", context.allocator, rules_allow_nested)
	defer delete(ro_data)
	testing.expect_value(t, ro_err, Error.None)
	testing.expect_value(t, string(ro_data), "nope")
}

@(test)
test_storage_plugin_bridge_and_policy_acls :: proc(t: ^testing.T) {
	root := make_temp_root("plug")
	defer {
		_ = os.remove_all(root)
		delete(root)
	}

	s: Store
	testing.expect_value(t, store_open(&s, {root_dir = root, namespace = "applet", quota_bytes = 2048}), Error.None)
	defer store_close(&s)

	reg: plug.Registry
	plug.registry_init(&reg)
	defer plug.registry_destroy(&reg)
	register_plugin_methods(&reg, &s)

	pol := plug.Policy{
		allowed_channels = {"storage"},
		storage_rules = {
			{dir = "mod_a", access = .Read_Write},
			{dir = "mod_a/private", access = .Deny},
		},
	}
	defer plug.policy_destroy(&pol)

	args := make(map[string]plug.Value)
	args[strings.clone("path")] = strings.clone("mod_a/hello.txt")
	args[strings.clone("data")] = strings.clone("hi from plugin")
	defer plug.value_destroy(args)

	r1, e1 := plug.call(&reg, &pol, "storage", "file_write", args)
	defer plug.value_destroy(r1)
	testing.expect_value(t, e1.kind, plug.Error_Kind.None)

	r2, e2 := plug.call(&reg, &pol, "storage", "file_read", string("mod_a/hello.txt"))
	defer plug.value_destroy(r2)
	testing.expect_value(t, e2.kind, plug.Error_Kind.None)
	gs, _ := plug.value_as_string(r2)
	testing.expect_value(t, gs, "hi from plugin")

	// Denied nested dir fails with Policy_Denied.
	denied_args := make(map[string]plug.Value)
	denied_args[strings.clone("path")] = strings.clone("mod_a/private/key.txt")
	denied_args[strings.clone("data")] = strings.clone("nope")
	defer plug.value_destroy(denied_args)

	_, e3 := plug.call(&reg, &pol, "storage", "file_write", denied_args)
	testing.expect_value(t, e3.kind, plug.Error_Kind.Policy_Denied)
}

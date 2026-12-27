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
test_kv_persistence_and_reopen :: proc(t: ^testing.T) {
	root := make_temp_root("kv")
	defer {
		_ = os.remove_all(root)
		delete(root)
	}

	s: Store
	testing.expect_value(t, store_open(&s, {root_dir = root, namespace = "app_one", quota_bytes = 4096}), Error.None)
	testing.expect_value(t, kv_set(&s, "theme", string("dark")), Error.None)
	testing.expect_value(t, kv_set(&s, "count", i64(99)), Error.None)
	store_close(&s)

	// Reopen and verify persisted data survived.
	s2: Store
	testing.expect_value(t, store_open(&s2, {root_dir = root, namespace = "app_one", quota_bytes = 4096}), Error.None)
	defer store_close(&s2)

	v1, ok1 := kv_get(&s2, "theme")
	defer plug.value_destroy(v1)
	testing.expect(t, ok1)
	str1, _ := plug.value_as_string(v1)
	testing.expect_value(t, str1, "dark")

	v2, ok2 := kv_get(&s2, "count")
	defer plug.value_destroy(v2)
	testing.expect(t, ok2)
	iv2, _ := plug.value_as_i64(v2)
	testing.expect_value(t, iv2, i64(99))

	testing.expect_value(t, kv_delete(&s2, "theme"), Error.None)
	_, ok3 := kv_get(&s2, "theme")
	testing.expect(t, !ok3)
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
	testing.expect_value(t, file_write(&s, "_kv.json", transmute([]u8)string("x")), Error.Invalid_Path)

	// Valid nested file succeeds.
	testing.expect_value(t, file_write(&s, "notes/day1.txt", transmute([]u8)string("hello world")), Error.None)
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
	used, quota := store_usage(&s)
	testing.expect_value(t, used, u64(0))
	testing.expect_value(t, quota, u64(64))
}

@(test)
test_storage_plugin_bridge :: proc(t: ^testing.T) {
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

	pol := plug.Policy{allowed_channels = {"storage"}}
	defer plug.policy_destroy(&pol)

	args := make(map[string]plug.Value)
	args[strings.clone("key")] = strings.clone("greeting")
	args[strings.clone("value")] = strings.clone("hi from plugin")
	defer plug.value_destroy(args)

	r1, e1 := plug.call(&reg, &pol, "storage", "kv_set", args)
	defer plug.value_destroy(r1)
	testing.expect_value(t, e1.kind, plug.Error_Kind.None)

	r2, e2 := plug.call(&reg, &pol, "storage", "kv_get", string("greeting"))
	defer plug.value_destroy(r2)
	testing.expect_value(t, e2.kind, plug.Error_Kind.None)
	gs, _ := plug.value_as_string(r2)
	testing.expect_value(t, gs, "hi from plugin")
}

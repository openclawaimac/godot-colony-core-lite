extends SceneTree
## Headless test runner for Colony Core.
## Usage:
##   godot --headless --path . --script res://tests/run_tests.gd [-- --suite=m1|m2|m3] [-- --filter=name]
##
## Prints one line per test and a final "RESULT: PASS N checks, 0 failures" or
## "RESULT: FAIL ..." line. Exit code is 0 only when at least one test ran and no
## assertion failed. Each test_* method runs on a fresh instance of its suite script.

const SUITES: Dictionary = {
	"m1": "res://tests/test_m1_core.gd",
	"m2": "res://tests/test_m2_logistics.gd",
	"m3": "res://tests/test_m3_pro.gd",
	"m4": "res://tests/test_m4_release.gd",
}

const SUITE_ORDER: Array[String] = ["m1", "m2", "m3", "m4"]

var _started: bool = false


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		_run()
	return false


func _run() -> void:
	var suite_filter: String = ""
	var name_filter: String = ""
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--suite="):
			suite_filter = arg.trim_prefix("--suite=").to_lower()
		elif arg.begins_with("--filter="):
			name_filter = arg.trim_prefix("--filter=")

	var total_tests: int = 0
	var total_asserts: int = 0
	var all_failures: Array[String] = []
	var t0: int = Time.get_ticks_msec()

	print("Colony Core tests (%s)" % [Engine.get_version_info()["string"]])

	for suite_key: String in SUITE_ORDER:
		if suite_filter != "" and suite_key != suite_filter:
			continue
		var path: String = String(SUITES[suite_key])
		if not FileAccess.file_exists(path):
			continue
		var script: GDScript = load(path)
		if script == null or not script.can_instantiate():
			all_failures.append("Could not load test script: " + path)
			continue

		var methods: Array[String] = []
		for m: Dictionary in script.get_script_method_list():
			var name: String = String(m["name"])
			if name.begins_with("test_") and not methods.has(name):
				if name_filter == "" or name.contains(name_filter):
					methods.append(name)
		methods.sort()

		print("-- %s (%d tests)" % [path.trim_prefix("res://tests/"), methods.size()])
		for mname: String in methods:
			var inst: RefCounted = script.new()
			inst.set("current_test", path.get_file().get_basename() + "." + mname)
			inst.call(mname)
			total_tests += 1
			var a_count: int = int(inst.get("assert_count"))
			var f_list: Array = inst.get("failures")
			total_asserts += a_count
			print("  %s %s (%d asserts)" % ["PASS" if f_list.is_empty() else "FAIL", mname, a_count])
			for fail_msg: Variant in f_list:
				all_failures.append(String(fail_msg))

	var elapsed: int = Time.get_ticks_msec() - t0
	print("== %d tests, %d asserts, %d failures (%d ms) ==" % [total_tests, total_asserts, all_failures.size(), elapsed])
	if all_failures.is_empty() and total_tests > 0:
		print("RESULT: PASS %d checks, 0 failures" % total_asserts)
	else:
		print("RESULT: FAIL %d checks, %d failures" % [total_asserts, all_failures.size()])
	for fail_msg: String in all_failures:
		printerr("  FAIL: " + fail_msg)

	quit(0 if all_failures.is_empty() and total_tests > 0 else 1)

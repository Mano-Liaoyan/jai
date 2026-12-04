// Tiny test harness. Compiled into bin/heartview_tests[.exe] by tests/build_tests.jai,
// together with every tests/test_<area>.jai and the headless src/ files.
//
// In a test file:
//     tests_<area> :: () {
//         check(1 + 1 == 2, "math works");
//         check_near(sqrt(2.0), 1.41421, 0.0001, "sqrt");
//     }
//
// The generated main imports Basic and Math, so test files may use both. Import
// any other standard module you need at the top of your own test file.
// TEST_PROJECT_DIR (generated, with a trailing slash) is the project folder,
// for tests that read files such as samples/patient_3vd.json. The test
// executable also runs with that folder as its working directory.

// Records a pass or a failure. On failure prints file:line and msg.
check :: (cond: bool, msg := "", loc := #caller_location) -> bool {
    harness.checks_run += 1;
    if cond return true;

    harness.checks_failed += 1;
    harness.area_failed    = true;
    print("  FAIL %:%: %\n", loc.fully_pathed_filename, loc.line_number, ifx msg.count then msg else "check failed");
    return false;
}

// Passes when |a - b| <= eps.
check_near :: (a: float, b: float, eps := 0.0001, msg := "", loc := #caller_location) -> bool {
    d := a - b;
    if d < 0 d = -d;
    ok := d <= eps;   // NaN never passes.
    if !ok {
        text := tprint("% (got %, expected %, eps %)", ifx msg.count then msg else "check_near failed", a, b, eps);
        return check(false, text, loc);
    }
    return check(true, msg, loc);
}

// ---- Used by the generated main; tests don't call these. ----

harness_parse_filter :: () -> string {
    args := get_command_line_arguments();
    for args {
        if it == "-filter" && it_index + 1 < args.count  return args[it_index + 1];
    }
    return "";
}

// Runs one area unless the filter (a substring of the area name) excludes it.
harness_run_area :: (area: string, proc: (), filter: string) {
    if filter.count && !harness_contains(area, filter) return;

    harness.areas_run  += 1;
    harness.area_failed = false;
    print("[%]\n", area);

    failed_before := harness.checks_failed;
    proc();
    reset_temporary_storage();

    if harness.area_failed {
        harness.areas_failed += 1;
        print("  % failed check(s)\n", harness.checks_failed - failed_before);
    }
}

// Prints the summary and returns the process exit code.
harness_finish :: (filter: string) -> s32 {
    if harness.areas_run == 0 {
        print("No test area matches filter \"%\".\n", filter);
        return 1;
    }
    print("\n% checks, % failed, in % area(s) (% failed).\n",
          harness.checks_run, harness.checks_failed, harness.areas_run, harness.areas_failed);
    if harness.checks_failed {
        print("TESTS FAILED\n");
        return 1;
    }
    print("ALL TESTS PASSED\n");
    return 0;
}

#scope_file

Harness_State :: struct {
    checks_run:    int;
    checks_failed: int;
    areas_run:     int;
    areas_failed:  int;
    area_failed:   bool;
}
harness: Harness_State;

harness_contains :: (s: string, sub: string) -> bool {
    if sub.count > s.count return false;
    for 0..s.count - sub.count {
        candidate: string = ---;
        candidate.data  = s.data + it;
        candidate.count = sub.count;
        if candidate == sub return true;
    }
    return false;
}

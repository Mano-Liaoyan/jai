// Test build metaprogram. Works from any working directory:
//
//   jai tests/build_tests.jai                     build bin/heartview_tests[.exe] and run every area
//   jai tests/build_tests.jai - -filter fhir      run only areas whose name contains "fhir"
//   jai tests/build_tests.jai - -norun            build only
//
// Discovery: every tests/test_<area>.jai must define `tests_<area> :: ()`. This
// metaprogram finds them and generates a main that calls each one, so adding a
// test file needs no registration.
//
// Loaded src files (headless only): src/case.jai, src/mesh.jai, every .jai under
// src/anatomy/, src/analysis/, src/fhir/ (when present), src/interact/picking.jai +
// camera.jai and src/ui/font_file.jai (when present). Never main.jai, src/render/, other
// src/ui/ or other src/interact/ files.
//
// The compiler process exits nonzero when the build fails or any check fails.

#import "Basic";
#import "Compiler";
#import "Process";
#import "File";
#import "File_Utilities";
#import "String";
#import "Sort";

TESTS_DIR   :: #filepath;   // .../heartview/tests/, with a trailing slash.
PROJECT_DIR :: #run path_strip_filename(trim_right(TESTS_DIR, "/\\"));   // .../heartview/, with a trailing slash.
EXE_NAME    :: "heartview_tests";
OUTPUT_DIR  :: "bin";
EXE_SUFFIX  :: #run ifx OS == .WINDOWS then ".exe" else "";

HEADLESS_SRC_FILES :: string.["src/case.jai", "src/mesh.jai", "src/interact/picking.jai", "src/interact/camera.jai", "src/ui/font_file.jai"];
HEADLESS_SRC_DIRS  :: string.["src/anatomy", "src/analysis", "src/fhir"];

build :: () {
    set_build_options_dc(.{do_output = false});

    args   := get_build_options().compile_time_command_line;
    no_run := array_find(args, "-norun");
    filter := "";
    for args  if it == "-filter" && it_index + 1 < args.count  filter = args[it_index + 1];

    // ---- Discover files ----
    src_files: [..] string;
    for HEADLESS_SRC_FILES {
        path := tprint("%1%2", PROJECT_DIR, it);
        if file_exists(path) array_add(*src_files, path);
    }
    for HEADLESS_SRC_DIRS {
        dir := tprint("%1%2", PROJECT_DIR, it);
        is_dir, ok := is_directory(dir);
        if !ok || !is_dir continue;
        found: [..] string;
        for file_list(dir, recursive = true)  if ends_with(it, ".jai")  array_add(*found, it);
        quick_sort(found, compare_strings);
        array_add(*src_files, ..found);
    }

    areas: [..] string;
    for file_list(TESTS_DIR) {
        name := path_filename(it);
        if !begins_with(name, "test_") || !ends_with(name, ".jai") continue;
        array_add(*areas, slice(name, 5, name.count - 5 - 4));
    }
    quick_sort(areas, compare_strings);

    // ---- Generated main ----
    builder: String_Builder;
    append(*builder, "#import \"Basic\";\n#import \"Math\";\n");
    print_to_builder(*builder, "TEST_PROJECT_DIR :: \"%\";\n", PROJECT_DIR);
    append(*builder, "main :: () {\n    filter := harness_parse_filter();\n");
    for areas  print_to_builder(*builder, "    harness_run_area(\"%1\", tests_%1, filter);\n", it);
    append(*builder, "    exit(harness_finish(filter));\n}\n");
    generated := builder_to_string(*builder);

    // ---- Workspace ----
    w := compiler_create_workspace(EXE_NAME);
    if !w {
        log_error("Workspace creation failed.");
        exit(1);
    }

    options := get_build_options(w);
    copy_commonly_propagated_fields(get_build_options(), *options);
    options.output_executable_name = EXE_NAME;
    options.output_path            = tprint("%1%2", PROJECT_DIR, OUTPUT_DIR);
    options.intermediate_path      = tprint("%.build/tests", PROJECT_DIR);
    make_directory_if_it_does_not_exist(options.output_path, recursive = true);
    make_directory_if_it_does_not_exist(options.intermediate_path, recursive = true);
    set_optimization(*options, .DEBUG);
    set_build_options(options, w);

    compiler_begin_intercept(w);
    add_build_string(generated, w);
    add_build_file(tprint("%harness.jai", TESTS_DIR), w);
    for src_files  add_build_file(it, w);
    for areas      add_build_file(tprint("%test_%.jai", TESTS_DIR, it), w);

    success := false;
    while true {
        message := compiler_wait_for_message();
        if message.kind == .COMPLETE {
            complete := cast(*Message_Complete) message;
            success = complete.error_code == .NONE;
            break;
        }
    }
    compiler_end_intercept(w);

    if !success {
        log_error("Test build failed.");
        exit(1);
    }

    print("Built %/% with % test area(s) and % src file(s).\n", OUTPUT_DIR, tprint("%1%2", EXE_NAME, EXE_SUFFIX), areas.count, src_files.count);
    if no_run return;

    exe := tprint("%1%2/%3%4", PROJECT_DIR, OUTPUT_DIR, EXE_NAME, EXE_SUFFIX);
    command: [..] string;
    array_add(*command, exe);
    if filter.count array_add(*command, "-filter", filter);

    result := run_command(..command, working_directory = PROJECT_DIR);
    if result.type != .EXITED || result.exit_code != 0 {
        log_error("Tests failed (exit code %).", result.exit_code);
        exit(1);
    }
}

#run build();

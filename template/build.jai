// Build metaprogram. Identical in every project: the executable is named
// after the project folder (projects/foo -> bin/foo.exe).
//
//   jai build.jai                   debug build   -> bin/<project>.exe
//   jai build.jai - -release        optimized build
//   jai build.jai - -run            build, then run the program
//
// Everything after the lone "-" is passed to this metaprogram, not the compiler.

#import "Basic";
#import "Compiler";
#import "Process";
#import "File";
#import "String";

PROJECT_DIR :: #filepath;   // This folder, with a trailing slash.
EXE_NAME    :: #run path_filename(trim_right(PROJECT_DIR, "/\\"));
OUTPUT_DIR  :: "bin";

build :: () {
    // This file is only a build script; don't produce an executable from it.
    set_build_options_dc(.{do_output = false});

    args    := get_build_options().compile_time_command_line;
    release := array_find(args, "-release");
    run     := array_find(args, "-run");

    w := compiler_create_workspace(EXE_NAME);
    if !w {
        log_error("Workspace creation failed.");
        return;
    }

    options := get_build_options(w);
    copy_commonly_propagated_fields(get_build_options(), *options);
    options.output_executable_name = EXE_NAME;
    options.output_path            = tprint("%1%2", PROJECT_DIR, OUTPUT_DIR);
    make_directory_if_it_does_not_exist(options.output_path);
    options.intermediate_path      = tprint("%.build", PROJECT_DIR);

    if release  set_optimization(*options, .OPTIMIZED);
    else        set_optimization(*options, .DEBUG);

    set_build_options(options, w);

    // Listen to compiler messages so we know whether the build succeeded.
    compiler_begin_intercept(w);
    add_build_file(tprint("%src/main.jai", PROJECT_DIR), w);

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

    if !success return;

    print("Built %/%.exe (%)\n", OUTPUT_DIR, EXE_NAME, ifx release then "release" else "debug");

    if run {
        exe := tprint("%1%2/%3.exe", PROJECT_DIR, OUTPUT_DIR, EXE_NAME);
        print("Running %\n\n", exe);
        run_command(exe);
    }
}

#run build();

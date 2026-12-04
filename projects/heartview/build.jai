// Build metaprogram for Windows and Linux. The executable is named after the project
// folder (projects/foo -> bin/foo.exe on Windows, bin/foo on Linux).
//
//   jai build.jai                   debug build   -> bin/<project>[.exe]
//   jai build.jai - -release        optimized build
//   jai build.jai - -run            build, then run the program
//   jai build.jai - -out NAME       write bin/NAME[.exe] instead (e.g. while bin/<project> is running)
//
// Everything after the lone "-" is passed to this metaprogram, not the compiler.
//
// heartview extras:
//   - Every shaders/*.hlsl is compiled to SPIR-V (vs_main / ps_main) with dxc: on Windows
//     the one that ships in modules/dxc_compiler, on Linux the `dxc` on PATH (Microsoft's
//     Linux release of DirectXShaderCompiler, or the Vulkan SDK's). The words are embedded in the executable as
//     constants SPIRV_<NAME>_VS / SPIRV_<NAME>_PS (no .spv files at runtime).
//     Compiled .spv files are cached in .build/shaders and reused while the contents
//     of the shaders and this script are unchanged (hash in .build/shaders/sources.hash).
//     A dxc error fails the build, with dxc's message shown. Subfolders of shaders/ hold
//     includes only (shaders/smaa/: the reference SMAA).
//   - SMAA's precomputed lookup textures, shaders/smaa/AreaTex.h and SearchTex.h from
//     the reference, are converted to constants SMAA_AREA_TEX / SMAA_SEARCH_TEX (their
//     bytes as a string) with _WIDTH and _HEIGHT.
//   - BUILD_DEBUG :: true/false is added to the program (validation layers etc.).
//   - No runtime libraries need copying: ImGui is linked statically, and Vulkan uses the
//     system loader (Windows: System32/vulkan-1.dll, newer than the one in modules/Vulkan;
//     Linux: libvulkan.so.1).

#import "Basic";
#import "Compiler";
#import "Process";
#import "File";
#import "File_Utilities";
#import "String";

PROJECT_DIR :: #filepath;   // This folder, with a trailing slash.
EXE_NAME    :: #run path_filename(trim_right(PROJECT_DIR, "/\\"));
OUTPUT_DIR  :: "bin";
EXE_SUFFIX  :: #run ifx OS == .WINDOWS then ".exe" else "";

build :: () {
    // This file is only a build script; don't produce an executable from it.
    set_build_options_dc(.{do_output = false});

    start_time := current_time_monotonic();

    args    := get_build_options().compile_time_command_line;
    release := array_find(args, "-release");
    run     := array_find(args, "-run");
    exe_name := EXE_NAME;
    for args  if it == "-out" && it_index + 1 < args.count  exe_name = args[it_index + 1];

    // Shaders first: if they don't compile there is no point compiling the program.
    shader_constants, shaders_ok := compile_shaders();
    if !shaders_ok {
        compiler_report("Shader compilation failed (dxc output above).");
        return;
    }

    smaa_constants, smaa_ok := convert_smaa_textures();
    if !smaa_ok {
        compiler_report("Converting the SMAA lookup textures failed (see above).");
        return;
    }

    w := compiler_create_workspace(exe_name);
    if !w {
        log_error("Workspace creation failed.");
        return;
    }

    options := get_build_options(w);
    copy_commonly_propagated_fields(get_build_options(), *options);
    options.output_executable_name = exe_name;
    options.output_path            = tprint("%1%2", PROJECT_DIR, OUTPUT_DIR);
    make_directory_if_it_does_not_exist(options.output_path);
    options.intermediate_path      = tprint("%.build", PROJECT_DIR);

    if release  set_optimization(*options, .OPTIMIZED);
    else        set_optimization(*options, .DEBUG);

    set_build_options(options, w);

    // Listen to compiler messages so we know whether the build succeeded.
    compiler_begin_intercept(w);
    add_build_file(tprint("%src/main.jai", PROJECT_DIR), w);
    add_build_string(tprint("BUILD_DEBUG :: %;\n", !release), w);
    add_build_string(shader_constants, w);
    add_build_string(smaa_constants, w);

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

    elapsed := to_float64_seconds(current_time_monotonic() - start_time);
    print("Built %/% (%) in % s\n", OUTPUT_DIR, tprint("%1%2", exe_name, EXE_SUFFIX), ifx release then "release" else "debug", formatFloat(elapsed, trailing_width = 2));

    if run {
        exe := tprint("%1%2/%3%4", PROJECT_DIR, OUTPUT_DIR, exe_name, EXE_SUFFIX);
        print("Running %\n\n", exe);
        run_command(exe);
    }
}

#scope_file

#import "Sort";

SHADER_DIR :: "shaders";

// The dxc to run; "" (with the error logged) when there is none.
find_dxc :: () -> string {
    #if OS == .WINDOWS {
        dxc := tprint("%/dxc_compiler/lib/dxc.exe", modules_dir());
        if file_exists(dxc) return dxc;
        log_error("dxc not found at %", dxc);
    } else {
        for split(to_string(getenv("PATH")), ":") {
            dxc := tprint("%/dxc", it);
            if it.count && file_exists(dxc) return dxc;
        }
        log_error("dxc not found on PATH. Install DirectXShaderCompiler (https://github.com/microsoft/DirectXShaderCompiler/releases, linux_dxc_*.tar.gz) or the Vulkan SDK, and put its bin/dxc on PATH.");
    }
    return "";
}

#if OS != .WINDOWS  #import "POSIX";

// Path of the Jai distribution's modules folder.
modules_dir :: () -> string {
    return tprint("%/modules", trim_right(compiler_get_base_path(), "/\\"));
}

Shader_Job :: struct {
    name:    string;   // file name without extension, e.g. "mesh"
    stage:   string;   // "vs" or "ps"
    source:  string;
    output:  string;
    process: Process;
    started: bool;
}

// Compiles every shaders/*.hlsl (vs_main and ps_main) in parallel with dxc, then returns
// Jai source that declares the SPIR-V words as constants.
compile_shaders :: () -> constants: string, ok: bool {
    dxc        := find_dxc();
    shader_dir := tprint("%1%2", PROJECT_DIR, SHADER_DIR);
    cache_dir  := tprint("%.build/shaders", PROJECT_DIR);
    make_directory_if_it_does_not_exist(tprint("%.build", PROJECT_DIR));
    make_directory_if_it_does_not_exist(cache_dir);

    if !dxc.count return "", false;

    // Any change to any shader source (including shared .hlsli includes) or to this
    // script invalidates every cached .spv. The key is a hash of the contents (file
    // modification times proved unreliable here: edited shaders were not recompiled).
    sources: [..] string;
    hash: u64 = 0xcbf29ce484222325;   // FNV-1a 64
    fnv :: (h: *u64, bytes: string) {
        for 0..bytes.count - 1 { h.* ^= bytes[it]; h.* *= 0x100000001b3; }
    }
    all_files: [..] string;
    for file_list(shader_dir) {
        if ends_with(it, ".hlsl") array_add(*sources, it);
    }
    for file_list(shader_dir, recursive = true) {
        if ends_with(it, ".hlsl") || ends_with(it, ".hlsli") array_add(*all_files, it);
    }
    array_add(*all_files, #file);
    quick_sort(sources, compare_strings);
    quick_sort(all_files, compare_strings);
    for all_files {
        text := read_entire_file(it);
        fnv(*hash, it);
        fnv(*hash, text);
    }
    stamp_path := tprint("%/sources.hash", cache_dir);
    stamp      := tprint("%", hash);
    old_stamp, stamp_ok := read_entire_file(stamp_path, log_errors = false);
    cache_valid := stamp_ok && old_stamp == stamp;
    file_delete(stamp_path);   // rewritten only after every shader compiled

    jobs: [..] Shader_Job;
    for source: sources {
        name := path_basename(source);
        for stage: string.["vs", "ps"] {
            job := array_add(*jobs);
            job.name   = name;
            job.stage  = stage;
            job.source = source;
            job.output = tprint("%/%.%.spv", cache_dir, name, stage);
        }
    }

    ok := true;
    for * jobs {
        exists := file_exists(it.output);
        if exists && cache_valid continue;   // cached

        it.started = create_process(*it.process,
            dxc, "-nologo", "-spirv", "-fvk-use-dx-layout", "-fspv-target-env=vulkan1.1", "-WX",
            "-T", tprint("%_6_0", it.stage), "-E", tprint("%_main", it.stage),
            "-Fo", it.output, it.source);
        if !it.started {
            log_error("Could not launch dxc for %", it.source);
            ok = false;
        }
    }

    for * jobs {
        if !it.started continue;
        got_result, result := get_process_result(*it.process);
        deinit(*it.process);
        if !got_result || result.type != .EXITED || result.exit_code != 0 {
            log_error("dxc failed: % (%_main)", it.source, it.stage);
            file_delete(it.output);   // never keep a stale or partial .spv around
            ok = false;
        }
    }
    if !ok return "", false;
    write_entire_file(stamp_path, stamp);

    builder: String_Builder;
    append(*builder, "// Generated by build.jai from shaders/*.hlsl.\n");
    for jobs {
        bytes, read_ok := read_entire_file(it.output);
        if !read_ok || bytes.count == 0 || bytes.count % 4 != 0 {
            log_error("Bad SPIR-V output %", it.output);
            return "", false;
        }
        words := cast(*u32) bytes.data;
        print_to_builder(*builder, "SPIRV_%_% :: u32.[", to_upper_copy(it.name), to_upper_copy(it.stage));
        for i: 0..bytes.count/4 - 1 {
            if i % 16 == 0 append(*builder, "\n   ");
            print_to_builder(*builder, " 0x%,", formatInt(words[i], base = 16, minimum_digits = 8));
        }
        append(*builder, "\n];\n");
    }
    return builder_to_string(*builder), true;
}

// SMAA lookup textures: the byte arrays of the reference's precomputed AreaTex.h (R8G8)
// and SearchTex.h (R8) in shaders/smaa/ become Jai string constants (\xNN escapes) with
// their sizes. The headers are read as data: their #define <PREFIX>_WIDTH / _HEIGHT and
// the 0xNN list of their one array, whose length must be width * height * channels.
// The result is cached in .build/smaa with a copy of each header and reused while the
// header is byte-for-byte the same (the conversion runs in the bytecode interpreter
// and takes about 0.7 s).
convert_smaa_textures :: () -> constants: string, ok: bool {
    Table :: struct { file: string; prefix: string; constant: string; channels: int; }
    TABLES :: Table.[
        .{"AreaTex.h",   "AREATEX",   "SMAA_AREA_TEX",   2},
        .{"SearchTex.h", "SEARCHTEX", "SMAA_SEARCH_TEX", 1},
    ];

    define :: (text: string, name: string) -> int, bool {
        found, _, rest := split_from_left(text, tprint("#define % ", name));
        if !found return 0, false;
        value, ok := parse_int(*rest);
        return value, ok;
    }
    is_hex :: (c: u8) -> bool {
        return (c >= #char "0" && c <= #char "9") || (c >= #char "a" && c <= #char "f") || (c >= #char "A" && c <= #char "F");
    }

    cache_dir := tprint("%.build/smaa", PROJECT_DIR);
    make_directory_if_it_does_not_exist(tprint("%.build", PROJECT_DIR));
    make_directory_if_it_does_not_exist(cache_dir);

    builder: String_Builder;
    append(*builder, "// Generated by build.jai from shaders/smaa/AreaTex.h and SearchTex.h.\n");
    for table: TABLES {
        path := tprint("%1%2/smaa/%3", PROJECT_DIR, SHADER_DIR, table.file);
        text, read_ok := read_entire_file(path);
        if !read_ok {
            log_error("Could not read %", path);
            return "", false;
        }

        cached_source_path := tprint("%/%", cache_dir, table.file);
        cached_output_path := tprint("%/%.jai", cache_dir, table.file);
        cached_source, source_ok := read_entire_file(cached_source_path, log_errors = false);
        cached_output, output_ok := read_entire_file(cached_output_path, log_errors = false);
        if source_ok && output_ok && cached_source.count == text.count && memcmp(cached_source.data, text.data, text.count) == 0 {
            append(*builder, cached_output);
            continue;
        }
        file_delete(cached_source_path);   // rewritten after the output

        width,  width_ok  := define(text, tprint("%_WIDTH", table.prefix));
        height, height_ok := define(text, tprint("%_HEIGHT", table.prefix));
        found_array, _, array := split_from_left(text, "[] = {");
        found_end, body := split_from_left(array, "}");
        if !width_ok || !height_ok || !found_array || !found_end {
            log_error("% has no %_WIDTH / %_HEIGHT or byte array", path, table.prefix, table.prefix);
            return "", false;
        }

        // Each byte is "0x" and two hex digits, normally followed by ", " (so the next
        // one is 6 characters on); anything else between them is separators.
        expected := width * height * table.channels;
        escaped  := alloc_string(expected * 4);
        count := 0;
        i := 0;
        while i + 3 < body.count {
            if body[i] != #char "0" || body[i + 1] != #char "x" { i += 1; continue; }
            if !is_hex(body[i + 2]) || !is_hex(body[i + 3]) || count == expected {
                log_error("% has a malformed byte or more than % bytes in its array (offset %)", path, expected, i);
                return "", false;
            }
            escaped[count * 4 + 0] = #char "\\";
            escaped[count * 4 + 1] = #char "x";
            escaped[count * 4 + 2] = body[i + 2];
            escaped[count * 4 + 3] = body[i + 3];
            count += 1;
            i += 6;
        }
        if count != expected {
            log_error("% has % bytes, expected % (% x % x %)", path, count, expected, width, height, table.channels);
            return "", false;
        }
        output := tprint("%1_WIDTH  :: %2;\n%1_HEIGHT :: %3;\n%1 :: \"%4\";\n", table.constant, width, height, escaped);
        append(*builder, output);
        if write_entire_file(cached_output_path, output)  write_entire_file(cached_source_path, text);
    }
    return builder_to_string(*builder), true;
}

#run build();

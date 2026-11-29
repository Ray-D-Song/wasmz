const std = @import("std");

fn linuxFullLtoEnabled(resolved: std.Build.ResolvedTarget) bool {
    const info = resolved.result;
    if (info.os.tag != .linux) return false;
    return info.cpu.arch == .x86_64 or info.cpu.arch == .aarch64;
}

fn applyLinuxFullLto(compile: *std.Build.Step.Compile, resolved: std.Build.ResolvedTarget, optimize: std.lang.Optimize) void {
    if (optimize == .debug) return;
    if (!linuxFullLtoEnabled(resolved)) return;
    compile.lto = .full;
}

fn resolveZigHeader(b: *std.Build) std.Build.LazyPath {
    const exe_dir = std.fs.path.dirname(b.graph.zig_exe).?;
    const direct = b.pathJoin(&.{ exe_dir, "lib", "zig.h" });
    if (std.Io.Dir.cwd().access(b.graph.io, direct, .{})) |_| {
        return .{ .cwd_relative = direct };
    } else |_| {}
    if (std.fs.path.dirname(exe_dir)) |parent_dir| {
        const parent = b.pathJoin(&.{ parent_dir, "lib", "zig.h" });
        if (std.Io.Dir.cwd().access(b.graph.io, parent, .{})) |_| {
            return .{ .cwd_relative = parent };
        } else |_| {}
    }
    @panic("unable to locate zig.h next to zig executable");
}

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    // Standard target options allow the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const profiling = b.option(bool, "profiling", "Enable call-phase profiling instrumentation") orelse false;

    // Build options module shared by wasmz (so that profiling.zig can query the flag).
    const build_options = b.addOptions();
    build_options.addOption(bool, "profiling", profiling);
    // It's also possible to define more custom flags to toggle optional features
    // of this build script using `b.option()`. All defined flags (including
    // target and optimize options) will be listed when running `zig build --help`
    // in this directory.

    // This creates a module, which represents a collection of source files alongside
    // some compilation options, such as optimization mode and linked system libraries.
    // Zig modules are the preferred way of making Zig code available to consumers.
    // addModule defines a module that we intend to make available for importing
    // to our consumers. We must give it a name because a Zig package can expose
    // multiple modules and consumers will need to be able to specify which
    // module they want to access.
    const zigrc_mod = b.addModule("zigrc", .{
        .root_source_file = b.path("src/libs/zigrc/root.zig"),
        .target = target,
    });

    const payload_mod_dep = b.createModule(.{
        .root_source_file = b.path("src/parser/payload.zig"),
        .target = target,
        .optimize = optimize,
    });
    const parser_mod_dep = b.createModule(.{
        .root_source_file = b.path("src/parser/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "payload", .module = payload_mod_dep },
        },
    });

    // core is the fundmental module of this package, containing the core data structures
    const core_mod = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "payload", .module = payload_mod_dep },
        },
    });

    const mod = b.addModule("wasmz", .{
        // The root source file is the "entry point" of this module. Users of
        // this module will only be able to access public declarations contained
        // in this file, which means that if you have declarations that you
        // intend to expose to consumers that were defined in other files part
        // of this module, you will have to make sure to re-export them from
        // the root file.
        .root_source_file = b.path("src/root.zig"),
        // Later on we'll use this module as the root module of a test executable
        // which requires us to specify a target.
        .target = target,
        .imports = &.{
            .{ .name = "zigrc", .module = zigrc_mod },
            .{ .name = "parser", .module = parser_mod_dep },
            .{ .name = "payload", .module = payload_mod_dep },
            .{ .name = "core", .module = core_mod },
            .{ .name = "build_options", .module = build_options.createModule() },
        },
    });

    const wasi_mod = b.createModule(.{
        .root_source_file = b.path("src/wasi/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "core", .module = core_mod },
            .{ .name = "wasmz", .module = mod },
            .{ .name = "build_options", .module = build_options.createModule() },
        },
    });

    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function. While we could add a main function
    // to the module defined above, it's sometimes preferable to split business
    // logic and the CLI into two separate modules.
    //
    // If your goal is to create a Zig library for others to use, consider if
    // it might benefit from also exposing a CLI tool. A parser library for a
    // data serialization format could also bundle a CLI syntax checker, for example.
    //
    // If instead your goal is to create an executable, consider if users might
    // be interested in also being able to embed the core functionality of your
    // program in their own executable in order to avoid the overhead involved in
    // subprocessing your CLI tool.
    //
    // If neither case applies to you, feel free to delete the declaration you
    // don't need and to put everything under a single module.

    const exe = b.addExecutable(.{
        .name = "wasmz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            // main.zig use @import("wasmz") to access the core functionality of the package, so we need to make
            // wasmz internal already has core/parser/payload/zigrc
            .imports = &.{
                .{ .name = "wasmz", .module = mod },
                .{ .name = "wasi", .module = wasi_mod },
                .{ .name = "build_options", .module = build_options.createModule() },
            },
            // strip when Release mode
            .strip = switch (optimize) {
                .fast, .safe, .small => true,
                else => false,
            },
            .unwind_tables = switch (optimize) {
                .fast, .small => .none,
                else => null,
            },
        }),
    });
    applyLinuxFullLto(exe, target, optimize);

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    b.installArtifact(exe);

    // This creates a top level step. Top level steps have a name and can be
    // invoked by name when running `zig build` (e.g. `zig build run`).
    // This will evaluate the `run` step rather than the default step.
    // For a top level step to actually do something, it must depend on other
    // steps (e.g. a Run step, as we will see in a moment).
    const run_step = b.step("run", "Run the app");

    // This creates a RunArtifact step in the build graph. A RunArtifact step
    // invokes an executable compiled by Zig. Steps will only be executed by the
    // runner if invoked directly by the user (in the case of top level steps)
    // or if another step depends on it, so it's up to you to define when and
    // how this Run step will be executed. In our case we want to run it when
    // the user runs `zig build run`, so we create a dependency link.
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // By making the run step depend on the default step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();

    // Creates an executable that will run `test` blocks from the provided module.
    // Here `mod` needs to define a target, which is why earlier we made sure to
    // set the releative field.
    const mod_tests = b.addTest(.{
        .root_module = mod,
    });

    // A run step that will run the test executable.
    const run_mod_tests = b.addRunArtifact(mod_tests);

    // Creates an executable that will run `test` blocks from the executable's
    // root module. Note that test executables only test one module at a time,
    // hence why we have to create two separate ones.
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    // A run step that will run the second test executable.
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // A top level step for running all tests. dependOn can be called multiple
    // times and since the two run steps do not depend on one another, this will
    // make the two of them run in parallel.
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);

    const parser_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/parser/tests/parser_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "parser", .module = parser_mod_dep },
                .{ .name = "payload", .module = payload_mod_dep },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(parser_tests).step);

    const helper_mod = b.createModule(.{
        .root_source_file = b.path("src/core/value/helper.zig"),
        .target = target,
        .optimize = optimize,
    });
    const helper_tests = b.addTest(.{
        .root_module = helper_mod,
    });
    test_step.dependOn(&b.addRunArtifact(helper_tests).step);

    const compiler_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/compiler/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
                .{ .name = "payload", .module = payload_mod_dep },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(compiler_tests).step);

    const gc_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/vm/gc/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "core", .module = core_mod },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(gc_tests).step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.

    // ── C API shared library (libwasmz) ──────────────────────────────────────
    //
    // Build with: zig build clib
    // Output:     zig-out/lib/libwasmz.{so,dylib,dll}
    //             zig-out/include/wasmz.h  (copied from include/wasmz.h)
    //
    // The C API is implemented in src/capi.zig and uses the libc allocator so
    // that callers can free error strings with the standard free().
    const clib = b.addLibrary(.{
        .name = "wasmz",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/capi.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "wasmz", .module = mod },
            },
            .link_libc = true,
        }),
    });
    b.installArtifact(clib);

    // Copy the public header to zig-out/include/wasmz.h
    const install_header = b.addInstallFile(
        b.path("include/wasmz.h"),
        "include/wasmz.h",
    );
    b.getInstallStep().dependOn(&install_header.step);

    const clib_step = b.step("clib", "Build the C shared library (libwasmz)");
    clib_step.dependOn(&b.addInstallArtifact(clib, .{}).step);
    clib_step.dependOn(&install_header.step);

    // Static-lib companion of `clib` — built so Apple Store-eligible iOS /
    // watchOS / tvOS apps can link wasmz in directly (no JIT, no dlopen).
    // Mirrors the wasm-benchmark project convention (`zwasm` exposes the
    // same `static-lib` step) so `scripts/build-wasmz.sh` can call it
    // without a special case.
    const clib_static = b.addLibrary(.{
        .name = "wasmz",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/capi.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "wasmz", .module = mod },
            },
            .link_libc = true,
        }),
    });

    const static_lib_step = b.step("static-lib", "Build the C static library (libwasmz.a)");
    static_lib_step.dependOn(&b.addInstallArtifact(clib_static, .{}).step);
    static_lib_step.dependOn(&install_header.step);

    // ── C API regression tests ──────────────────────────────────────────────
    //
    // Run with: zig build test-capi
    //
    // Driven from C rather than Zig so that the tests see the same ABI an
    // embedder does: the `wasmz_val_t` layout, the C host-function calling
    // convention, and handle teardown in arbitrary order.
    const capi_test_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    capi_test_mod.addCSourceFile(.{
        .file = b.path("tests/capi/main.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra" },
    });
    capi_test_mod.addIncludePath(b.path("include"));
    capi_test_mod.linkLibrary(clib_static);

    const capi_test = b.addExecutable(.{
        .name = "capi-test",
        .root_module = capi_test_mod,
    });

    const capi_test_step = b.step("test-capi", "Run the C API regression tests");
    capi_test_step.dependOn(&b.addRunArtifact(capi_test).step);
    test_step.dependOn(capi_test_step);

    // ── wasmz-as-WASI (self-hosted CLI) ─────────────────────────────────────
    //
    // Build with: zig build wasi
    // Output:     zig-out/wasi/wasmz.wasm
    //
    // Compiles the wasmz runtime itself to wasm32-wasi.  Runs as a CLI tool
    // under any WASI-compatible host (wasmtime, wasmer, Node.js WASI).
    const wasi_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const wasi_optimize: std.lang.Optimize = .small;
    const wasi_profiling = false;

    const wasi_build_options = b.addOptions();
    wasi_build_options.addOption(bool, "profiling", wasi_profiling);

    const wasi_zigrc_mod = b.createModule(.{
        .root_source_file = b.path("src/libs/zigrc/root.zig"),
        .target = wasi_target,
    });

    const wasi_payload_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/payload.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
    });
    const wasi_parser_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/root.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
        .imports = &.{
            .{ .name = "payload", .module = wasi_payload_mod },
        },
    });
    const wasi_core_mod = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
        .imports = &.{
            .{ .name = "payload", .module = wasi_payload_mod },
        },
    });
    const wasi_wasmz_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
        .imports = &.{
            .{ .name = "zigrc", .module = wasi_zigrc_mod },
            .{ .name = "parser", .module = wasi_parser_mod },
            .{ .name = "payload", .module = wasi_payload_mod },
            .{ .name = "core", .module = wasi_core_mod },
            .{ .name = "build_options", .module = wasi_build_options.createModule() },
        },
    });
    const wasi_wasi_mod = b.createModule(.{
        .root_source_file = b.path("src/wasi/root.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
        .imports = &.{
            .{ .name = "core", .module = wasi_core_mod },
            .{ .name = "wasmz", .module = wasi_wasmz_mod },
            .{ .name = "build_options", .module = wasi_build_options.createModule() },
        },
    });
    const wasi_exe = b.addExecutable(.{
        .name = "wasmz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = wasi_target,
            .optimize = wasi_optimize,
            .imports = &.{
                .{ .name = "wasmz", .module = wasi_wasmz_mod },
                .{ .name = "wasi", .module = wasi_wasi_mod },
                .{ .name = "build_options", .module = wasi_build_options.createModule() },
            },
            .strip = true,
        }),
    });
    wasi_exe.rdynamic = false;
    wasi_exe.wasi_exec_model = .command;
    wasi_exe.root_module.link_libc = true;

    const install_wasi = b.addInstallArtifact(wasi_exe, .{ .dest_dir = .{ .override = .{ .custom = "wasi" } } });
    const wasi_step = b.step("wasi", "Build wasmz as a wasm32-wasi CLI module");
    wasi_step.dependOn(&install_wasi.step);

    // ── wasmz-as-WASM (browser) ──────────────────────────────────────────────
    //
    // Build with: zig build wasm
    // Output:     zig-out/wasm/wasmz.wasm
    //
    // Compiles the wasmz runtime to wasm32-freestanding.  Exports C-style
    // functions callable from JavaScript.  No OS or filesystem dependencies.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_optimize: std.lang.Optimize = .small;
    const wasm_profiling = false;

    const wasm_build_options = b.addOptions();
    wasm_build_options.addOption(bool, "profiling", wasm_profiling);

    const wasm_zigrc_mod = b.createModule(.{
        .root_source_file = b.path("src/libs/zigrc/root.zig"),
        .target = wasm_target,
    });

    const wasm_payload_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/payload.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
    });
    const wasm_parser_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/root.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
        .imports = &.{
            .{ .name = "payload", .module = wasm_payload_mod },
        },
    });
    const wasm_core_mod = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
        .imports = &.{
            .{ .name = "payload", .module = wasm_payload_mod },
        },
    });
    const wasm_wasmz_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
        .imports = &.{
            .{ .name = "zigrc", .module = wasm_zigrc_mod },
            .{ .name = "parser", .module = wasm_parser_mod },
            .{ .name = "payload", .module = wasm_payload_mod },
            .{ .name = "core", .module = wasm_core_mod },
            .{ .name = "build_options", .module = wasm_build_options.createModule() },
        },
    });
    const wasm_wasm_exe = b.addExecutable(.{
        .name = "wasmz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasmz-wasm.zig"),
            .target = wasm_target,
            .optimize = wasm_optimize,
            .imports = &.{
                .{ .name = "wasmz", .module = wasm_wasmz_mod },
                .{ .name = "build_options", .module = wasm_build_options.createModule() },
            },
            .strip = true,
        }),
    });
    wasm_wasm_exe.rdynamic = true;
    wasm_wasm_exe.entry = .disabled;

    const install_wasm = b.addInstallArtifact(wasm_wasm_exe, .{ .dest_dir = .{ .override = .{ .custom = "wasm" } } });
    const wasm_step = b.step("wasm", "Build wasmz as a wasm32-freestanding browser module");
    wasm_step.dependOn(&install_wasm.step);

    // ── wasmz for ESP32-S3 (Xtensa LX7 via Zig C backend + ESP-IDF) ─────────
    //
    // Build with: zig build esp32s3
    // Output:     zig-out/esp32s3/src/wasmz.c
    //             zig-out/esp32s3/include/wasmz.h
    //             zig-out/esp32s3/include/zig.h
    //
    // Upstream LLVM lacks an Xtensa backend, so Zig emits freestanding C
    // (`-ofmt=c`) which the ESP-IDF toolchain (`xtensa-esp32s3-elf-gcc`) then
    // compiles and links into the ESP32-S3 firmware.
    const esp32s3_target = b.resolveTargetQuery(.{
        .cpu_arch = .xtensa,
        .os_tag = .freestanding,
        .abi = .none,
        .cpu_model = .{ .explicit = &std.Target.xtensa.cpu.esp32 },
        .ofmt = .c,
    });
    const esp32s3_optimize: std.lang.Optimize = .small;

    const esp32s3_build_options = b.addOptions();
    esp32s3_build_options.addOption(bool, "profiling", false);

    const esp32s3_zigrc_mod = b.createModule(.{
        .root_source_file = b.path("src/libs/zigrc/root.zig"),
        .target = esp32s3_target,
    });
    const esp32s3_payload_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/payload.zig"),
        .target = esp32s3_target,
        .optimize = esp32s3_optimize,
    });
    const esp32s3_parser_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/root.zig"),
        .target = esp32s3_target,
        .optimize = esp32s3_optimize,
        .imports = &.{
            .{ .name = "payload", .module = esp32s3_payload_mod },
        },
    });
    const esp32s3_core_mod = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = esp32s3_target,
        .optimize = esp32s3_optimize,
        .imports = &.{
            .{ .name = "payload", .module = esp32s3_payload_mod },
        },
    });
    const esp32s3_wasmz_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = esp32s3_target,
        .optimize = esp32s3_optimize,
        .single_threaded = true,
        .imports = &.{
            .{ .name = "zigrc", .module = esp32s3_zigrc_mod },
            .{ .name = "parser", .module = esp32s3_parser_mod },
            .{ .name = "payload", .module = esp32s3_payload_mod },
            .{ .name = "core", .module = esp32s3_core_mod },
            .{ .name = "build_options", .module = esp32s3_build_options.createModule() },
        },
    });
    const esp32s3_capi_obj = b.addObject(.{
        .name = "wasmz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/capi.zig"),
            .target = esp32s3_target,
            .optimize = esp32s3_optimize,
            .single_threaded = true,
            .strip = true,
            .unwind_tables = .none,
            .link_libc = false,
            .imports = &.{
                .{ .name = "wasmz", .module = esp32s3_wasmz_mod },
            },
        }),
    });

    const install_esp32s3_c = b.addInstallFileWithDir(
        esp32s3_capi_obj.getEmittedBin(),
        .{ .custom = "esp32s3/src" },
        "wasmz.c",
    );
    const install_esp32s3_h = b.addInstallFileWithDir(
        b.path("include/wasmz.h"),
        .{ .custom = "esp32s3/include" },
        "wasmz.h",
    );
    const install_esp32s3_zig_h = b.addInstallFileWithDir(
        resolveZigHeader(b),
        .{ .custom = "esp32s3/include" },
        "zig.h",
    );
    const esp32s3_step = b.step("esp32s3", "Emit freestanding C source (wasmz.c) + demo guest wasm for ESP32-S3");
    esp32s3_step.dependOn(&install_esp32s3_c.step);
    esp32s3_step.dependOn(&install_esp32s3_h.step);
    esp32s3_step.dependOn(&install_esp32s3_zig_h.step);

    // Compile the Zig hardware demo guest (`hw_demo.wasm`) into zig-out/esp32s3/
    const esp32s3_guest_sdk_mod = b.createModule(.{
        .root_source_file = b.path("ports/esp32s3/sdk/zig/wasmkit.zig"),
        .target = wasm_target,
        .optimize = .small,
    });
    const guest_examples = [_]struct { name: []const u8, src: []const u8 }{
        .{ .name = "hw_demo", .src = "ports/esp32s3/examples/hw_demo_zig/main.zig" },
        .{ .name = "lvgl_demo", .src = "ports/esp32s3/examples/lvgl_demo_zig/main.zig" },
    };
    for (guest_examples) |ex| {
        const guest_exe = b.addExecutable(.{
            .name = ex.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(ex.src),
                .target = wasm_target,
                .optimize = .small,
                .single_threaded = true,
                .strip = true,
                .imports = &.{
                    .{ .name = "wasmkit", .module = esp32s3_guest_sdk_mod },
                },
            }),
        });
        guest_exe.rdynamic = true;
        guest_exe.entry = .disabled;

        const install_guest = b.addInstallArtifact(guest_exe, .{
            .dest_dir = .{ .override = .{ .custom = "esp32s3" } },
        });
        esp32s3_step.dependOn(&install_guest.step);
    }

    // ── SQLite WASM fixture ───────────────────────────────────────────────────
    //
    // Build with: zig build sqlite-wasm
    // Output:     tests/sqlite/fixtures/sqlite_wasm/sqlite3.wasm
    //
    // Builds the SQLite 3.53 amalgamation + Zig wrapper as a wasm32-wasi reactor.
    // The resulting sqlite3.wasm is used by sqlite_test.zig integration tests.
    const sqlite_wasm_build = b.addSystemCommand(&.{
        "zig", "build",
    });
    sqlite_wasm_build.setCwd(b.path("tests/sqlite/fixtures/sqlite_wasm"));

    const sqlite_wasm_step = b.step("sqlite-wasm", "Build sqlite3.wasm fixture for integration tests");
    sqlite_wasm_step.dependOn(&sqlite_wasm_build.step);

    // ── SQLite integration tests ──────────────────────────────────────────────
    //
    // Requires sqlite3.wasm to be built first:  zig build sqlite-wasm
    // Then run:                                  zig build test-sqlite
    const sqlite_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/sqlite/sqlite_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "wasmz", .module = mod },
                .{ .name = "wasi", .module = wasi_mod },
            },
        }),
    });
    const run_sqlite_tests = b.addRunArtifact(sqlite_tests);
    const sqlite_test_step = b.step("test-sqlite", "Run SQLite WASM integration tests");
    sqlite_test_step.dependOn(&run_sqlite_tests.step);
}

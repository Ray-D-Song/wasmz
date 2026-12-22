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
    return std.Build.LazyPath.zig_lib.path(b, "zig.h");
}

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const profiling = b.option(bool, "profiling", "Enable call-phase profiling instrumentation") orelse false;

    // Build options module shared by wasmz (so that profiling.zig can query the flag).
    const build_options = b.addOptions();
    build_options.addOption(bool, "profiling", profiling);
    build_options.addOption(?[]const u8, "wasi_coverage", b.option([]const u8, "wasi-coverage", "Record executed Preview 2 operations in a test directory"));
    const build_options_mod = build_options.createModule();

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
        .root_source_file = b.path("src/root.zig"),
        // Later on we'll use this module as the root module of a test executable
        // which requires us to specify a target.
        .target = target,
        .imports = &.{
            .{ .name = "zigrc", .module = zigrc_mod },
            .{ .name = "parser", .module = parser_mod_dep },
            .{ .name = "payload", .module = payload_mod_dep },
            .{ .name = "core", .module = core_mod },
            .{ .name = "build_options", .module = build_options_mod },
        },
    });

    const wasi_mod = b.addModule("wasi", .{
        .root_source_file = b.path("src/wasi/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "core", .module = core_mod },
            .{ .name = "wasmz", .module = mod },
            .{ .name = "build_options", .module = build_options_mod },
        },
    });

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
                .{ .name = "build_options", .module = build_options_mod },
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

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
    const wasi_tests = b.addRunArtifact(b.addTest(.{ .root_module = wasi_mod }));
    test_step.dependOn(&wasi_tests.step);
    b.step("test-wasi", "Run WASI host tests").dependOn(&wasi_tests.step);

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

    const engine_lib = b.addLibrary(.{
        .name = "wasmz-engine",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/engine_lib.zig"),
            .strip = optimize != .debug,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "wasmz", .module = mod }},
        }),
    });
    const engine_static = b.addLibrary(.{ .name = "wasmz-engine", .linkage = .static, .root_module = engine_lib.root_module });
    b.step("engine-static", "Build the static engine without WASI").dependOn(&b.addInstallArtifact(engine_static, .{}).step);
    const host_lib = b.addLibrary(.{
        .name = "wasmz-wasi",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasi_lib.zig"),
            .strip = optimize != .debug,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{ .{ .name = "wasmz", .module = mod }, .{ .name = "wasi", .module = wasi_mod } },
        }),
    });
    linkSdk(host_lib, engine_lib, target.result.os.tag);

    if (target.result.os.tag == .macos) {
        engine_lib.install_name = "@rpath/libwasmz-engine.dylib";
        host_lib.install_name = "@rpath/libwasmz-wasi.dylib";
        host_lib.root_module.addRPathSpecial("@loader_path");
    } else if (target.result.os.tag != .windows) host_lib.root_module.addRPathSpecial("$ORIGIN");
    const engine_step = b.step("engine-lib", "Build the standalone engine");
    engine_step.dependOn(&b.addInstallArtifact(engine_lib, .{}).step);
    const host_step = b.step("wasi-lib", "Build the WASI host and engine");
    host_step.dependOn(engine_step);
    host_step.dependOn(&b.addInstallArtifact(host_lib, .{}).step);

    const headers = b.addTranslateC(.{ .root_source_file = b.path("include/wasmz.h"), .target = target, .optimize = optimize });
    const cli_shared = b.addExecutable(.{
        .name = "wasmz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/shared_main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = optimize != .debug,
            .imports = &.{ .{ .name = "wasmz", .module = mod }, .{ .name = "wasi", .module = wasi_mod }, .{ .name = "c", .module = headers.createModule() } },
        }),
    });
    linkSdk(cli_shared, host_lib, target.result.os.tag);
    linkSdk(cli_shared, engine_lib, target.result.os.tag);
    if (target.result.os.tag == .macos) cli_shared.root_module.addRPathSpecial("@executable_path/../lib") else if (target.result.os.tag != .windows) cli_shared.root_module.addRPathSpecial("$ORIGIN/../lib");
    const shared_step = b.step("cli-shared", "Build the dynamically linked CLI (use a separate prefix)");
    shared_step.dependOn(host_step);
    shared_step.dependOn(&b.addInstallArtifact(cli_shared, .{}).step);
    const sdk = b.step("sdk", "Install the dynamic CLI, libraries and headers");
    sdk.dependOn(shared_step);
    sdk.dependOn(&b.addInstallDirectory(.{ .source_dir = b.path("examples/sdk"), .install_dir = .prefix, .install_subdir = "examples" }).step);
    sdk.dependOn(&b.addInstallFile(b.path("LICENSE"), "LICENSE").step);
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
                .{ .name = "wasi", .module = wasi_mod },
            },
            .link_libc = true,
        }),
    });

    // Copy the public header to zig-out/include/wasmz.h
    const install_header = b.addInstallFile(
        b.path("include/wasmz.h"),
        "include/wasmz.h",
    );

    const clib_step = b.step("clib", "Build the C shared library (libwasmz)");
    clib_step.dependOn(&b.addInstallArtifact(clib, .{}).step);
    clib_step.dependOn(&install_header.step);
    sdk.dependOn(&install_header.step);

    for ([_][]const u8{ "wasmz_engine.h", "wasmz_wasi.h" }) |header| {
        const path = b.fmt("include/{s}", .{header});
        const install = b.addInstallFile(b.path(path), path);
        clib_step.dependOn(&install.step);
        install_header.step.dependOn(&install.step);
        (if (std.mem.eql(u8, header, "wasmz_engine.h")) engine_step else host_step).dependOn(&install.step);
    }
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
                .{ .name = "wasi", .module = wasi_mod },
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
    const wasi_build_options_mod = wasi_build_options.createModule();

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
            .{ .name = "build_options", .module = wasi_build_options_mod },
        },
    });
    const wasi_wasi_mod = b.createModule(.{
        .root_source_file = b.path("src/wasi/root.zig"),
        .target = wasi_target,
        .optimize = wasi_optimize,
        .imports = &.{
            .{ .name = "core", .module = wasi_core_mod },
            .{ .name = "wasmz", .module = wasi_wasmz_mod },
            .{ .name = "build_options", .module = wasi_build_options_mod },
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
                .{ .name = "build_options", .module = wasi_build_options_mod },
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

    const install_embed_c = b.addInstallFileWithDir(
        esp32s3_capi_obj.getEmittedBin(),
        .{ .custom = "embed/src" },
        "wasmz.c",
    );
    const install_embed_h = b.addInstallFileWithDir(
        b.path("include/wasmz.h"),
        .{ .custom = "embed/include" },
        "wasmz.h",
    );
    const install_embed_zig_h = b.addInstallFileWithDir(
        resolveZigHeader(b),
        .{ .custom = "embed/include" },
        "zig.h",
    );
    const embed_step = b.step("embed-c", "Emit freestanding C source (wasmz.c, wasmz.h, zig.h) for embedded targets");
    embed_step.dependOn(&install_embed_c.step);
    embed_step.dependOn(&install_embed_h.step);
    embed_step.dependOn(&install_embed_zig_h.step);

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
    const esp32s3_step = b.step("esp32s3", "Alias for embed-c (emits zig-out/esp32s3/{src,include})");
    for ([_][]const u8{ "wasmz_engine.h", "wasmz_wasi.h" }) |header| {
        const path = b.fmt("include/{s}", .{header});
        embed_step.dependOn(&b.addInstallFileWithDir(b.path(path), .{ .custom = "embed/include" }, header).step);
        esp32s3_step.dependOn(&b.addInstallFileWithDir(b.path(path), .{ .custom = "esp32s3/include" }, header).step);
    }
    esp32s3_step.dependOn(&install_esp32s3_c.step);
    esp32s3_step.dependOn(&install_esp32s3_h.step);
    esp32s3_step.dependOn(&install_esp32s3_zig_h.step);

    // ── SQLite WASM fixture ───────────────────────────────────────────────────
    //
    // Build with: zig build sqlite-wasm
    // Output:     tests/sqlite/fixtures/sqlite_wasm/sqlite3.wasm
    //
    // Builds the SQLite 3.53 amalgamation + Zig wrapper as a wasm32-wasi reactor.
    // The resulting sqlite3.wasm is used by sqlite_test.zig integration tests.
    const sqlite_wasm_build = b.addSystemCommand(&.{ b.graph.zig_exe, "build" });
    sqlite_wasm_build.setCwd(b.path("tests/sqlite/fixtures/sqlite_wasm"));

    const sqlite_wasm_step = b.step("sqlite-wasm", "Build sqlite3.wasm fixture for integration tests");
    sqlite_wasm_step.dependOn(&sqlite_wasm_build.step);

    // ── SQLite integration tests ──────────────────────────────────────────────
    //
    // Builds sqlite3.wasm first, then runs the integration tests.
    // Run with: zig build test-sqlite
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
    sqlite_tests.step.dependOn(sqlite_wasm_step);
}

// Linking a generated library by path implicitly embeds its cache directory.
fn linkSdk(client: *std.Build.Step.Compile, lib: *std.Build.Step.Compile, os: std.Target.Os.Tag) void {
    if (os == .linux or os == .macos) {
        client.root_module.addLibraryPath(lib.getEmittedBin().dirname());
        client.root_module.linkSystemLibrary(lib.name, .{ .use_pkg_config = .no, .preferred_link_mode = .dynamic });
    } else client.root_module.linkLibrary(lib);
    client.each_lib_rpath = false;
}

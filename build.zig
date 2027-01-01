const std = @import("std");

/// Add the Zig wrapper, translated QuickJS declarations, and C engine sources
/// to a module so both the library and tests use the same build configuration.
fn configureQuickJsModule(
    build_context: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Module {
    const translated_header = build_context.addTranslateC(.{
        .root_source_file = build_context.path("src/quickjs.h"),
        .target = target,
        .optimize = optimize,
    });
    translated_header.addIncludePath(build_context.path("src"));
    module.addImport("quickjs_c", translated_header.createModule());

    module.addCSourceFiles(.{
        .files = &.{
            "src/quickjs.c",
            "src/dtoa.c",
            "src/libregexp.c",
            "src/libunicode.c",
            "src/cutils.c",
        },
        .flags = &.{
            "-std=gnu11",
            "-fwrapv",
            "-D_GNU_SOURCE",
            "-DCONFIG_VERSION=\"2026-06-04\"",
        },
    });
    module.addIncludePath(build_context.path("src"));
    module.link_libc = true;
    return module;
}

/// Define the installable library and its test step.
pub fn build(build_context: *std.Build) void {
    const target = build_context.standardTargetOptions(.{});
    const optimize = build_context.standardOptimizeOption(.{});

    const public_module = build_context.addModule("quickjs", .{
        .root_source_file = build_context.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    _ = configureQuickJsModule(build_context, public_module, target, optimize);

    const library = build_context.addLibrary(.{
        .name = "quickjs",
        .linkage = .static,
        .root_module = public_module,
    });
    build_context.installArtifact(library);

    const test_module = build_context.createModule(.{
        .root_source_file = build_context.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    _ = configureQuickJsModule(build_context, test_module, target, optimize);

    const test_artifact = build_context.addTest(.{ .root_module = test_module });
    const run_tests = build_context.addRunArtifact(test_artifact);
    const test_step = build_context.step("test", "Run the Zig wrapper tests");
    test_step.dependOn(&run_tests.step);
}

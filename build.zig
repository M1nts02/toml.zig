const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const toml_module = b.addModule("toml", .{
        .root_source_file = b.path("src/toml.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lib = b.addLibrary(.{
        .linkage = .static,
        .name = "toml",
        .root_module = toml_module,
    });
    b.installArtifact(lib);

    const test_step = b.step("test", "Run library tests");

    const lib_tests = b.addTest(.{ .root_module = toml_module });
    const run_lib_tests = b.addRunArtifact(lib_tests);
    test_step.dependOn(&run_lib_tests.step);

    const integration_tests = b.createModule(.{
        .root_source_file = b.path("test/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration_tests.addImport("toml", toml_module);

    const tests = b.addTest(.{ .root_module = integration_tests });
    const run_tests = b.addRunArtifact(tests);
    test_step.dependOn(&run_tests.step);
}

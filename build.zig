const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "claude-status-bar",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    if (target.result.os.tag == .macos) {
        const objc_dep = b.dependency("objc", .{
            .target = target,
            .optimize = optimize,
        });
        exe.root_module.addImport("objc", objc_dep.module("objc"));

        exe.linkFramework("Cocoa");
        exe.linkFramework("Foundation");
        exe.linkSystemLibrary("objc");
    }

    exe.linkLibC();

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);

    const run_step = b.step("run", "Run the status bar app");
    run_step.dependOn(&run_cmd.step);
}

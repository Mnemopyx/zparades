//! A zparades example: a parametric sketch (a plate with a hole and a
//! lever, held by constraints), its length and angle driven by two
//! parameters, drawn in an SDL3 window where they can be changed live.
//!
//!     zig build run                  # from this folder
//!     zig build run -- w=80 a=45     # starting values
//!
//! SDL3 is this example's dependency only, not the library's.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zp = b.dependency("zparades", .{ .target = target, .optimize = optimize });
    // SDL is built for release whatever -Doptimize says: a Debug SDL is slow
    // and tells nothing about the example.
    const sdl3 = b.dependency("sdl3", .{ .target = target, .optimize = .ReleaseFast });
    const sdl_lib = sdl3.artifact("SDL3");
    const sdl_c = b.addTranslateC(.{ .root_source_file = b.path("sdl.h"), .target = target, .optimize = optimize });
    sdl_c.addIncludePath(sdl_lib.getEmittedIncludeTree());
    const sdl = sdl_c.createModule();
    sdl.linkLibrary(sdl_lib);

    const exe = b.addExecutable(.{
        .name = "sketch-sdl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zparades", .module = zp.module("zparades") },
                .{ .name = "zparades_sketch", .module = zp.module("zparades_sketch") },
                .{ .name = "sdl", .module = sdl },
            },
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the example").dependOn(&run.step);
}

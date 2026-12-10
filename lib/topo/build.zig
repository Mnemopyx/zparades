//! The topology library's build: its module (`graven_topo`), the OCCT it
//! links (a prebuilt archive per target named in the including build's
//! build.zig.zon, or an install prefix), the C shim over OCCT
//! (occt/occt_shim.h, .cpp), the OCCT backend and its test.
//!
//! The library lives inside Graven for now (the owner, 2026-12-07), so
//! this file is imported by Graven's build.zig and works on its builder;
//! paths are relative to `dir`. When the library moves to a repository of
//! its own this becomes that repository's build.zig. README.md lists what
//! it depends on.

const std = @import("std");

/// The library's folder, from the including build's root.
const dir = "lib/topo/";

fn here(b: *std.Build, sub: []const u8) std.Build.LazyPath {
    return b.path(b.fmt("{s}{s}", .{ dir, sub }));
}

/// The topology module itself: it needs nothing but Zig's standard
/// library (its curves are its own, `curve.zig`).
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.addModule("graven_topo", .{
        .root_source_file = here(b, "root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// The constraint library (`constraint/`, moved from Graven's
/// `lib/constraint`, 2026-12-10): unknowns, the least-change solver and its
/// analysis, dimensions, units and expressions, the geometry and every
/// constraint kind over it. Needs only `topo`.
pub fn constraintModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module) *std.Build.Module {
    return b.addModule("graven_constraint", .{
        .root_source_file = here(b, "constraint/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "graven_topo", .module = topo }},
    });
}

/// Parametric sketches (`sketch/`, moved from Graven's `lib/sketch`,
/// 2026-12-10): geometry held by constraints, solved together; composite
/// and library objects, fillets, pieces, wires and faces from a sketch.
pub fn sketchModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module, constraint: *std.Build.Module) *std.Build.Module {
    return b.addModule("graven_sketch", .{
        .root_source_file = here(b, "sketch/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "graven_topo", .module = topo },
            .{ .name = "graven_constraint", .module = constraint },
        },
    });
}

/// The shim's C API as a module (Zig 0.17 has no @cImport). A module that
/// imports it must link OCCT too (`linkOcct`).
pub fn shim(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.addTranslateC(.{
        .root_source_file = here(b, "occt/occt_shim.h"),
        .target = target,
        .optimize = optimize,
    }).createModule();
}

/// The OCCT backend (`occt/backend.zig`), over `shim_mod` and `topo`.
pub fn occtBackend(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, shim_mod: *std.Build.Module, topo: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = here(b, "occt/backend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "occt_shim", .module = shim_mod },
            .{ .name = "graven_topo", .module = topo },
        },
    });
}

/// Solids from 2D geometry over the generated direct bindings to OCCT
/// (`occt/solid.zig` over `occt/direct.zig`, no C shim). A module that
/// imports it must link OCCT (`linkOcct`).
pub fn solidModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = here(b, "occt/solid.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "graven_topo", .module = topo }},
    });
}

/// OCCT as a block's 3D engine (`occt/engine.zig`, `topo.block.Solids`),
/// over `solid`, the module `solidModule` made (one per program).
pub fn engineModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module, solid: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = here(b, "occt/engine.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "graven_topo", .module = topo },
            .{ .name = "occt_solid", .module = solid },
        },
    });
}

/// `zig build occt-bind`: regenerates occt/direct.zig and occt/direct.cpp
/// from occt/bind/spec.zig against every target's prebuilt OCCT (Linux and
/// Windows x86-64): their headers' syntax trees, record and vtable layouts
/// and archive symbols, read through zig c++ (occt/bind/gen.zig).
/// It needs both targets' OCCT archives, so it asks for them only with
/// `-Dbind` (`zig build occt-bind -Dbind`): other builds fetch only their own.
pub fn bindStep(b: *std.Build) void {
    const step = b.step("occt-bind", "Regenerate the direct OCCT bindings from lib/topo/occt/bind/spec.zig (with -Dbind)");
    const wanted = b.option(bool, "bind", "With occt-bind: fetch every target's OCCT and regenerate the direct bindings") orelse false;
    if (!wanted) {
        step.dependOn(&b.addFail("occt-bind needs every target's OCCT archive: run zig build occt-bind -Dbind").step);
        return;
    }
    const linux = b.lazyDependency("occt_x86_64_linux_gnu", .{});
    const windows = b.lazyDependency("occt_x86_64_windows_gnu", .{});
    if (linux == null or windows == null) return;
    const gen = b.addExecutable(.{ .name = "occt-bind", .root_module = b.createModule(.{
        .root_source_file = here(b, "occt/bind/gen.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    }) });
    const run = b.addRunArtifact(gen);
    run.addArg(b.graph.zig_exe);
    run.addDirectoryArg(here(b, "occt"));
    run.addArg(".zig-cache/occt-bind");
    run.addPrefixedDirectoryArg("linux=x86_64-linux-gnu.2.28=", linux.?.path(""));
    run.addPrefixedDirectoryArg("windows=x86_64-windows-gnu=", windows.?.path(""));
    run.has_side_effects = true;
    step.dependOn(&run.step);
}

/// The OCCT test (`occt/test.zig`): the shim's solids, STEP, meshes and
/// sweeps, and the OCCT backend's booleans checked against the library's
/// exact backend (`topo.exact`).
pub fn occtTest(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, occt: Occt, shim_mod: *std.Build.Module, topo: *std.Build.Module, backend: *std.Build.Module) *std.Build.Step.Compile {
    const mod = occtModule(b, target, optimize, occt, here(b, "occt/test.zig"), shim_mod);
    mod.addImport("graven_topo", topo);
    mod.addImport("occt_topo", backend);
    const solid = solidModule(b, target, optimize, topo);
    mod.addImport("occt_solid", solid);
    mod.addImport("occt_engine", engineModule(b, target, optimize, topo, solid));
    return b.addExecutable(.{ .name = "occt-bridge-test", .root_module = mod });
}

/// OCCT for this build: linked, missing (a step that fails, saying why and
/// what to do), or pending (its package is being fetched: Zig runs the
/// build script again once it is).
pub const OcctFound = union(enum) { ok: Occt, missing: *std.Build.Step, pending };

pub fn resolveOcct(b: *std.Build, target: std.Build.ResolvedTarget, prefix: ?[]const u8) OcctFound {
    const occt: Occt = if (prefix) |p| .{ .prefix = p } else blk: {
        const t = target.result;
        const name = b.fmt("occt_{s}_{s}_{s}", .{ @tagName(t.cpu.arch), @tagName(t.os.tag), @tagName(t.abi) });
        for (b.available_deps) |d| if (std.mem.eql(u8, d[0], name)) {
            break :blk .{ .dep = b.lazyDependency(name, .{}) orelse return .pending };
        };
        return .{ .missing = &b.addFail(b.fmt(
            "OCCT: there is no prebuilt OCCT for this target yet (no {s} in build.zig.zon). " ++
                "Build one with scripts/build-occt.sh and pass -Docct=<its prefix>.",
            .{name},
        )).step };
    };
    // A build is tied to the zig that made it: its C++ is Zig's libc++.
    if (occt.manifest(b)) |text| {
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, "zig=")) {
            const built = std.mem.trim(u8, line["zig=".len..], " \r");
            const running = @import("builtin").zig_version_string;
            if (!std.mem.eql(u8, built, running))
                return .{ .missing = &b.addFail(b.fmt("OCCT was built with zig {s}, but this is zig {s}: rebuild it with scripts/build-occt.sh", .{ built, running })).step };
        };
    }
    return .{ .ok = occt };
}

/// The OCCT build to link: an install prefix, or the fetched release archive.
pub const Occt = union(enum) {
    prefix: []const u8,
    dep: *std.Build.Dependency,

    pub fn path(o: Occt, b: *std.Build, sub: []const u8) std.Build.LazyPath {
        return switch (o) {
            .prefix => |p| .{ .cwd_relative = b.fmt("{s}/{s}", .{ p, sub }) },
            .dep => |d| d.path(sub),
        };
    }

    /// Its MANIFEST (written by scripts/build-occt.sh), or null.
    pub fn manifest(o: Occt, b: *std.Build) ?[]const u8 {
        const io = b.graph.io;
        return switch (o) {
            .prefix => |p| std.Io.Dir.cwd().readFileAlloc(io, b.fmt("{s}/MANIFEST", .{p}), b.allocator, .limited(4096)) catch null,
            .dep => |d| blk: {
                const root = d.builder.root;
                const sub = if (root.sub_path.len == 0) "MANIFEST" else b.fmt("{s}/MANIFEST", .{root.sub_path});
                break :blk root.root_dir.handle.readFileAlloc(io, sub, b.allocator, .limited(4096)) catch null;
            },
        };
    }
};

/// Static OCCT toolkits needed for planar faces, XDE and STEP output,
/// general pipes (TKOffset), fillets and chamfers (TKFillet, TKBool), and
/// glTF and OBJ output (TKDEGLTF, TKDEOBJ over TKRWMesh).
const occt_toolkits = [_][]const u8{
    "TKDEGLTF",   "TKDEOBJ",   "TKRWMesh",    "TKDESTEP",  "TKXCAF",     "TKVCAF",
    "TKV3d",      "TKService", "TKHLR",       "TKOffset",  "TKFillet",   "TKBool",
    "TKMesh",     "TKCAF",     "TKLCAF",      "TKCDF",     "TKXSBase",   "TKDE",
    "TKBO",       "TKPrim",    "TKShHealing", "TKTopAlgo", "TKGeomAlgo", "TKBRep",
    "TKGeomBase", "TKG3d",     "TKG2d",       "TKMath",    "TKernel",
};

/// `mod` linking the OCCT shim and OCCT's toolkits (C++), the same on every
/// target: static libraries in lib/, headers in include/opencascade
/// (scripts/build-occt.sh lays a Windows build out so too). The shim is
/// compiled with OCCT's own definitions: OCC_CONVERT_SIGNALS, which OCCT
/// sets for every non-MSVC build (without it the headers define
/// Standard_ErrorHandler::Callback inline, clashing with TKernel's at a
/// Windows link); OCCT_STATIC_BUILD, so its headers do not declare
/// dllimport on Windows; _USE_MATH_DEFINES for MinGW's M_PI; NOMINMAX.
/// OCCT's Windows code calls a few system libraries Linux has in libc.
pub fn linkOcct(b: *std.Build, mod: *std.Build.Module, occt: Occt) void {
    mod.link_libc = true;
    mod.link_libcpp = true;
    mod.addIncludePath(here(b, "occt"));
    mod.addIncludePath(occt.path(b, "include/opencascade"));
    mod.addCSourceFile(.{ .file = here(b, "occt/occt_shim.cpp"), .flags = &.{ "-std=c++17", "-DOCCT_STATIC_BUILD", "-DOCC_CONVERT_SIGNALS", "-D_USE_MATH_DEFINES", "-DNOMINMAX" } });
    // The direct bindings' C++ half (generated: the catch frame, thunks and
    // the static_asserts on every layout direct.zig assumes; offsets of
    // private fields need -fno-access-control).
    mod.addCSourceFile(.{ .file = here(b, "occt/direct.cpp"), .flags = &.{ "-std=c++17", "-DOCCT_STATIC_BUILD", "-DOCC_CONVERT_SIGNALS", "-D_USE_MATH_DEFINES", "-DNOMINMAX", "-Xclang", "-fno-access-control" } });
    for (occt_toolkits) |tk| mod.addObjectFile(occt.path(b, b.fmt("lib/lib{s}.a", .{tk})));
    if (mod.resolved_target.?.result.os.tag == .windows)
        for (occt_windows_libs) |lib| mod.linkSystemLibrary(lib, .{});
}

/// The Windows system libraries OCCT's toolkits call (adm/cmake/occt_csf.cmake).
const occt_windows_libs = [_][]const u8{ "advapi32", "user32", "gdi32", "shell32", "ws2_32", "psapi", "winmm", "ole32" };

/// A module rooted at `root` that links the OCCT shim and OCCT itself.
pub fn occtModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, occt: Occt, root: std.Build.LazyPath, shim_mod: *std.Build.Module) *std.Build.Module {
    const mod = b.createModule(.{
        .root_source_file = root,
        .target = target,
        .optimize = optimize,
    });
    mod.addImport("occt_shim", shim_mod);
    linkOcct(b, mod, occt);
    return mod;
}

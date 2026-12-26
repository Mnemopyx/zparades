//! zparades' build: its modules (`zparades_2d`, `zparades_constraint` and
//! `zparades_sketch` for the plane; `zparades`, the builder of solids; and
//! `zparades_occt`, which links OCCT), the OCCT it
//! links (a prebuilt archive per target named in build.zig.zon, or an
//! install prefix with `-Docct=<prefix>`), the generated direct bindings to
//! OCCT (occt/direct.zig, .cpp) and the tests.
//!
//! A package that depends on zparades gets the modules by name:
//!
//!     const zp = b.dependency("zparades", .{ .target = target, .optimize = optimize });
//!     exe.root_module.addImport("zparades", zp.module("zparades"));
//!     // OCCT comes with zparades_occt (its C++ and OCCT's toolkits are
//!     // linked into whatever imports it):
//!     if (zp.builder.modules.get("zparades_occt")) |occt| ... else
//!         step.dependOn(zp.builder.top_level_steps.get("occt").?.step);
//!
//! `zparades_occt` is missing while the target's OCCT archive is being
//! fetched (the build runs again once it is) and when the target has none;
//! the `occt` step then fails, saying why and what to do.
//!
//! A package that needs only 2D passes `.solids = false`: OCCT is then
//! neither fetched nor linked, and only the plane's modules and `zparades`
//! are made.

const std = @import("std");

/// A path under the library's sources (`src/`).
fn here(b: *std.Build, sub: []const u8) std.Build.LazyPath {
    return b.path(b.fmt("src/{s}", .{sub}));
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const occt_prefix = b.option([]const u8, "occt", "OCCT install prefix, instead of the prebuilt archive for the target");
    const solids = b.option(bool, "solids", "Make zparades_occt, fetching the target's OCCT (default); false for 2D alone") orelse true;
    const test_filter = b.option([]const u8, "test-filter", "Run only the tests whose names contain this");
    const filters: []const []const u8 = if (test_filter) |f| b.dupeStrings(&.{f}) else &.{};

    const gom = b.dependency("gom4z", .{ .target = target, .optimize = optimize }).module("gom4z");
    const plane = planeModule(b, target, optimize, gom);
    const constraint = constraintModule(b, target, optimize, plane, gom);
    const sketch = sketchModule(b, target, optimize, plane, constraint, gom);
    // Composite types (constraint/objects.zig) declare operations over a
    // sketch: the two modules import each other.
    constraint.addImport("zparades_sketch", sketch);
    const topo = module(b, target, optimize, plane);

    const test_step = b.step("test", "Run the library tests (2D, constraint, sketch, zparades)");
    const test_2d_step = b.step("test-2d", "Run the plane's tests alone (2D, constraint, sketch)");
    for ([_]*std.Build.Module{ plane, constraint, sketch }) |mod|
        test_2d_step.dependOn(&b.addRunArtifact(b.addTest(.{ .filters = filters, .root_module = mod })).step);
    test_step.dependOn(test_2d_step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .filters = filters, .root_module = topo })).step);

    bindStep(b);

    // OCCT: zparades_occt and its test, or a step saying why not.
    const occt_step = b.step("occt", "Check that OCCT resolves for the target (fails, saying why, when it does not)");
    const occt_test_step = b.step("occt-test", "Build and run the OCCT test (solids, STEP, meshes, the OCCT backend against the exact one)");
    if (!solids) {
        const off = &b.addFail("OCCT is left out of this build (solids is false)").step;
        occt_step.dependOn(off);
        occt_test_step.dependOn(off);
        return;
    }
    switch (resolveOcct(b, target, occt_prefix)) {
        .ok => |occt| {
            const backend = occtBackend(b, target, optimize, topo);
            linkOcct(b, backend, occt);
            scripts(b, target, optimize, topo, backend);
            const exe = occtTest(b, target, optimize, topo, backend);
            const install = b.addInstallArtifact(exe, .{});
            b.getInstallStep().dependOn(&install.step);
            if (target.result.os.tag == b.graph.host.result.os.tag and target.result.cpu.arch == b.graph.host.result.cpu.arch) {
                occt_test_step.dependOn(&b.addRunArtifact(exe).step);
            } else {
                // Another system's executable: built and installed (zig-out/bin), run there or under Wine.
                occt_test_step.dependOn(&install.step);
            }
        },
        .missing => |fail| {
            occt_step.dependOn(fail);
            occt_test_step.dependOn(fail);
        },
        .pending => {},
    }
}

/// The plane's geometry (`2d/`; a module of its own since 2026-12-23,
/// Mnemopyx): curves, wires, faces, exact booleans, planar operations, paths
/// built step by step, units. It needs nothing but Zig's standard library
/// and gom4z, and never the builder of solids or OCCT.
pub fn planeModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, gom: *std.Build.Module) *std.Build.Module {
    return b.addModule("zparades_2d", .{
        .root_source_file = here(b, "2d/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gom4z", .module = gom }},
    });
}

/// The builder of solids and remote calls (`block.zig`, `rpc.zig`), with
/// everything in `plane` named again.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, plane: *std.Build.Module) *std.Build.Module {
    return b.addModule("zparades", .{
        .root_source_file = here(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zparades_2d", .module = plane }},
    });
}

/// The constraint library (`constraint/`, moved from Graven's
/// `lib/constraint`, 2026-12-10): unknowns, the least-change solver and its
/// analysis, dimensions, units and expressions, the geometry and every
/// constraint kind over it. Needs only `plane` and gom4z.
pub fn constraintModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, plane: *std.Build.Module, gom: *std.Build.Module) *std.Build.Module {
    return b.addModule("zparades_constraint", .{
        .root_source_file = here(b, "constraint/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zparades_2d", .module = plane }, .{ .name = "gom4z", .module = gom } },
    });
}

/// Parametric sketches (`sketch/`, moved from Graven's `lib/sketch`,
/// 2026-12-10): geometry held by constraints, solved together; composite
/// and library objects, fillets, pieces, wires and faces from a sketch.
pub fn sketchModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, plane: *std.Build.Module, constraint: *std.Build.Module, gom: *std.Build.Module) *std.Build.Module {
    return b.addModule("zparades_sketch", .{
        .root_source_file = here(b, "sketch/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zparades_2d", .module = plane },
            .{ .name = "zparades_constraint", .module = constraint },
            .{ .name = "gom4z", .module = gom },
        },
    });
}

/// The library's OCCT side (`occt/backend.zig`: the 2D backend, the 3D
/// layer `solid`, the blocks' engine `Engine`), over the generated direct
/// bindings. `build` links OCCT into it (`linkOcct`), so whatever imports
/// it links OCCT too.
pub fn occtBackend(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module) *std.Build.Module {
    return b.addModule("zparades_occt", .{
        .root_source_file = here(b, "occt/backend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zparades", .module = topo }},
    });
}

/// Scripts in AssemblyScript (Mnemopyx, 2026-12-25), compiled and run by
/// Castle, fetched on first use: `zparades_script`, the host functions they
/// call (`script/host.zig`), and the `zparades` command. A package that has
/// scripts of its own compiled gives Castle the folder `src/script`, where
/// their library is.
fn scripts(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module, backend: *std.Build.Module) void {
    const castle = b.lazyDependency("castle", .{ .target = target, .optimize = optimize }) orelse return;
    // Missing while Castle's own packages are fetched.
    const wamr = castle.builder.modules.get("wamr") orelse return;
    const host = b.addModule("zparades_script", .{
        .root_source_file = here(b, "script/host.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wamr", .module = wamr },
            .{ .name = "zparades", .module = topo },
            .{ .name = "zparades_occt", .module = backend },
        },
    });
    const sketch = b.modules.get("zparades_sketch").?;
    const parts = b.addModule("zparades_parts", .{
        .root_source_file = here(b, "script/parts.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wamr", .module = wamr },
            .{ .name = "castle", .module = castle.module("castle") },
            .{ .name = "castle_wamr", .module = castle.module("castle_wamr") },
            .{ .name = "zparades", .module = topo },
            .{ .name = "zparades_sketch", .module = sketch },
            .{ .name = "zparades_script", .module = host },
            .{ .name = "zparades_occt", .module = backend },
        },
    });
    const exe = b.addExecutable(.{ .name = "zparades", .root_module = b.createModule(.{
        .root_source_file = here(b, "script/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "castle", .module = castle.module("castle") },
            .{ .name = "castle_wamr", .module = castle.module("castle_wamr") },
            .{ .name = "zparades_script", .module = host },
            .{ .name = "zparades_parts", .module = parts },
            .{ .name = "zparades_occt", .module = backend },
        },
    }) });
    const install = b.addInstallArtifact(exe, .{});
    b.getInstallStep().dependOn(&install.step);
    b.step("script", "Build the zparades command: scripts to STEP (zig-out/bin/zparades)").dependOn(&install.step);
    const examples = b.step("script-test", "Run the example scripts, and the tests of parts");
    examples.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "parts", .root_module = parts })).step);
    for ([_][]const u8{ "bracket", "plate", "parametric-plate", "hinge", "gridfinity", "composites" }) |name| {
        const run = b.addRunArtifact(exe);
        run.addFileArg(b.path(b.fmt("examples/script/{s}.ts", .{name})));
        examples.dependOn(&run.step);
    }
}

/// `zig build occt-bind`: regenerates occt/direct.zig and occt/direct.cpp
/// from occt/bind/spec.zig against every target's prebuilt OCCT (Linux and
/// Windows x86-64): their headers' syntax trees, record and vtable layouts
/// and archive symbols, read through zig c++ (occt/bind/gen.zig).
/// It needs both targets' OCCT archives, so it asks for them only with
/// `-Dbind` (`zig build occt-bind -Dbind`): other builds fetch only their own.
pub fn bindStep(b: *std.Build) void {
    const step = b.step("occt-bind", "Regenerate the direct OCCT bindings from src/occt/bind/spec.zig (with -Dbind)");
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

/// The OCCT test (`occt/test.zig`): solids, STEP, meshes and
/// sweeps, and the OCCT backend's booleans checked against the library's
/// exact backend (`topo.exact`).
pub fn occtTest(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, topo: *std.Build.Module, backend: *std.Build.Module) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = here(b, "occt/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zparades", .module = topo },
            .{ .name = "zparades_occt", .module = backend },
        },
    });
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

/// `mod` linking the direct bindings' C++ half and OCCT's toolkits (C++), the same on every
/// target: static libraries in lib/, headers in include/opencascade
/// (scripts/build-occt.sh lays a Windows build out so too). direct.cpp is
/// compiled with OCCT's own definitions: OCC_CONVERT_SIGNALS, which OCCT
/// sets for every non-MSVC build (without it the headers define
/// Standard_ErrorHandler::Callback inline, clashing with TKernel's at a
/// Windows link); OCCT_STATIC_BUILD, so its headers do not declare
/// dllimport on Windows; _USE_MATH_DEFINES for MinGW's M_PI; NOMINMAX.
/// OCCT's Windows code calls a few system libraries Linux has in libc.
pub fn linkOcct(b: *std.Build, mod: *std.Build.Module, occt: Occt) void {
    mod.link_libc = true;
    mod.link_libcpp = true;
    mod.addIncludePath(occt.path(b, "include/opencascade"));
    // The direct bindings' C++ half (generated: the catch frame, thunks and
    // the static_asserts on every layout direct.zig assumes; offsets of
    // private fields need -fno-access-control).
    // hooks.cpp, by hand: the classes OCCT calls back.
    for ([_][]const u8{ "occt/direct.cpp", "occt/hooks.cpp" }) |file|
        mod.addCSourceFile(.{ .file = here(b, file), .flags = &.{ "-std=c++17", "-DOCCT_STATIC_BUILD", "-DOCC_CONVERT_SIGNALS", "-D_USE_MATH_DEFINES", "-DNOMINMAX", "-Xclang", "-fno-access-control" } });
    for (occt_toolkits) |tk| mod.addObjectFile(occt.path(b, b.fmt("lib/lib{s}.a", .{tk})));
    if (mod.resolved_target.?.result.os.tag == .windows)
        for (occt_windows_libs) |lib| mod.linkSystemLibrary(lib, .{});
}

/// The Windows system libraries OCCT's toolkits call (adm/cmake/occt_csf.cmake).
const occt_windows_libs = [_][]const u8{ "advapi32", "user32", "gdi32", "shell32", "ws2_32", "psapi", "winmm", "ole32" };

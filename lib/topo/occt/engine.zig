//! OCCT as a block's 3D engine (`topo.block.Solids`): solids made by
//! `solid.zig` over the generated direct bindings. Each solid is an OCCT
//! shape held on the heap until the block releases it.
//!
//!     var eng: Engine = .{ .gpa = gpa };
//!     var b: topo.Block = .init(gpa, .{ .solids = eng.solids() });

const std = @import("std");
const topo = @import("graven_topo");
const solid = @import("solid.zig");
const read = solid.read;

const Allocator = std.mem.Allocator;
const Solids = topo.block.Solids;
const Solid = topo.block.Solid;
const Plane3 = topo.block.Plane;
const Face = topo.Face;
const Wire = topo.Wire;

pub const Engine = struct {
    gpa: Allocator,
    why: []const u8 = "",

    pub fn solids(e: *Engine) Solids {
        return .{
            .ctx = e,
            .kernel = "OCCT 8.0.1",
            .extrude = extrude,
            .cut = cut,
            .sweep = sweep,
            .volume = volume,
            .release = release,
            .why = whyOf,
            .fuse = fuse,
            .common = common,
            .translate = translate,
            .roundIn = roundIn,
            .section = section,
            .cutFaces = cutFaces,
            .compound = compound,
            .roundAt = roundAt,
            .valid = valid,
            .readStep = readStep,
        };
    }

    /// The shape behind a block's solid.
    pub fn shape(s: Solid) *solid.Shape {
        return @ptrCast(@alignCast(s.ptr));
    }

    /// A shape handed to the engine: a block's solid owning it.
    pub fn hold(e: *Engine, sh: solid.Shape) !Solid {
        var s = sh;
        const p = e.gpa.create(solid.Shape) catch |err| {
            s.deinit();
            return err;
        };
        p.* = s;
        return .{ .ptr = p };
    }

    fn of(ctx: ?*anyopaque) *Engine {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        e.why = "";
        return e;
    }

    fn noted(e: *Engine, err: anyerror) anyerror {
        e.why = solid.reason(err);
        return err;
    }

    fn readStep(ctx: ?*anyopaque, path: []const u8) anyerror!Solid {
        const e = of(ctx);
        const z = try e.gpa.dupeSentinel(u8, path, 0);
        defer e.gpa.free(z);
        const sh = solid.mesh.readStep(z) catch |err| return e.noted(err);
        return e.hold(sh);
    }

    fn plane(p: Plane3) solid.Plane {
        return .{ .o = p.o, .x = p.x, .n = p.n };
    }

    fn extrude(ctx: ?*anyopaque, faces: []const Face, z0: f64, z1: f64) anyerror!Solid {
        const e = of(ctx);
        if (faces.len == 0 or !(z1 > z0)) return error.Degenerate;
        var arena = std.heap.ArenaAllocator.init(e.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (faces.len == 1) {
            const sh = solid.extrudeFace(try read.runs(a, faces[0]), z0, z1) catch |err| return e.noted(err);
            return e.hold(sh);
        }
        // Several: one each, held as a compound.
        const parts = try a.alloc(solid.Shape, faces.len);
        var n: usize = 0;
        defer for (parts[0..n]) |*p| p.deinit();
        for (faces) |f| {
            parts[n] = solid.extrudeFace(try read.runs(a, f), z0, z1) catch |err| return e.noted(err);
            n += 1;
        }
        const ps = try a.alloc(*const solid.Shape, n);
        for (ps, parts[0..n]) |*p, *s| p.* = s;
        return e.hold(solid.compound(ps) catch |err| return e.noted(err));
    }

    fn cut(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.cut(shape(x), shape(y)) catch |err| return e.noted(err));
    }

    fn fuse(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.fuse(shape(x), shape(y)) catch |err| return e.noted(err));
    }

    fn common(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.common(shape(x), shape(y)) catch |err| return e.noted(err));
    }

    fn translate(ctx: ?*anyopaque, x: Solid, v: [3]f64) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.translate(shape(x), v) catch |err| return e.noted(err));
    }

    fn sweep(ctx: ?*anyopaque, profile: []const Face, spine: Wire) anyerror!Solid {
        const e = of(ctx);
        if (profile.len != 1) {
            e.why = "sweep takes one profile face";
            return error.Unsupported;
        }
        const ws = try read.runs(e.gpa, profile[0]);
        defer e.gpa.free(ws);
        return e.hold(solid.sweep(ws, spine.segments) catch |err| return e.noted(err));
    }

    fn roundIn(ctx: ?*anyopaque, x: Solid, lo: [3]f64, hi: [3]f64, size: f64, chamfer: bool) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.roundIn(shape(x), lo, hi, size, chamfer) catch |err| return e.noted(err));
    }

    fn roundAt(ctx: ?*anyopaque, x: Solid, z: f64, size: f64, chamfer: bool) anyerror!Solid {
        const e = of(ctx);
        return e.hold(solid.roundAt(shape(x), z, size, chamfer, null) catch |err| return e.noted(err));
    }

    fn section(ctx: ?*anyopaque, a: Allocator, x: Solid, p: Plane3) anyerror![]const Face {
        const e = of(ctx);
        const r = read.section(a, shape(x), plane(p)) catch |err| return e.noted(err);
        defer r.deinit(a);
        return read.topoFaces(a, r, &.{});
    }

    fn cutFaces(ctx: ?*anyopaque, x: Solid, p: Plane3, faces: []const Face, d0: f64, d1: f64) anyerror!Solid {
        const e = of(ctx);
        var arena = std.heap.ArenaAllocator.init(e.gpa);
        defer arena.deinit();
        const fs = try read.runsOf(arena.allocator(), faces, null);
        return e.hold(solid.cutFaces(shape(x), plane(p), fs, d0, d1) catch |err| return e.noted(err));
    }

    fn compound(ctx: ?*anyopaque, parts: []const Solid) anyerror!Solid {
        const e = of(ctx);
        const ps = try e.gpa.alloc(*const solid.Shape, parts.len);
        defer e.gpa.free(ps);
        for (parts, ps) |p, *q| q.* = shape(p);
        return e.hold(solid.compound(ps) catch |err| return e.noted(err));
    }

    fn valid(ctx: ?*anyopaque, x: Solid) anyerror!bool {
        const e = of(ctx);
        return shape(x).valid() catch |err| e.noted(err);
    }

    fn volume(ctx: ?*anyopaque, x: Solid) anyerror!f64 {
        const e = of(ctx);
        return shape(x).volume() catch |err| e.noted(err);
    }

    fn release(ctx: ?*anyopaque, s: Solid) void {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        const sh = shape(s);
        sh.deinit();
        e.gpa.destroy(sh);
    }

    fn whyOf(ctx: ?*anyopaque) []const u8 {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        return e.why;
    }
};

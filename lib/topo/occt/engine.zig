//! OCCT as a block's 3D engine (`topo.block.Solids`): solids made by
//! `solid.zig` over the generated direct bindings. Each solid is an OCCT
//! shape held on the heap until the block releases it.
//!
//!     var eng: Engine = .{ .gpa = gpa };
//!     var b: topo.Block = .init(gpa, .{ .solids = eng.solids() });

const std = @import("std");
const topo = @import("graven_topo");
const solid = @import("occt_solid");

const Allocator = std.mem.Allocator;
const Solids = topo.block.Solids;
const Solid = topo.block.Solid;
const Face = topo.Face;
const Wire = topo.Wire;
const Segment = topo.Segment;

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
        };
    }

    /// The shape behind a block's solid.
    pub fn shape(s: Solid) *solid.Shape {
        return @ptrCast(@alignCast(s.ptr));
    }

    fn hold(e: *Engine, sh: solid.Shape) !Solid {
        const p = try e.gpa.create(solid.Shape);
        p.* = sh;
        return .{ .ptr = p };
    }

    fn of(ctx: ?*anyopaque) *Engine {
        return @ptrCast(@alignCast(ctx.?));
    }

    /// A face's wires as segment runs: outer first, then holes.
    fn runs(a: Allocator, f: Face) ![]const []const Segment {
        const out = try a.alloc([]const Segment, 1 + f.holes.len);
        out[0] = f.outer.segments;
        for (f.holes, out[1..]) |h, *d| d.* = h.segments;
        return out;
    }

    fn noted(e: *Engine, err: anyerror) anyerror {
        // A builder not done says which; an OCCT exception has its message;
        // the library's own checks (degenerate, not closed) need no more.
        e.why = switch (err) {
            error.NotDone => solid.why,
            error.Degenerate, error.NotClosed, error.OutOfMemory => "",
            else => solid.exceptionMessage(),
        };
        return err;
    }

    fn extrude(ctx: ?*anyopaque, faces: []const Face, z0: f64, z1: f64) anyerror!Solid {
        const e = of(ctx);
        // One face for now: several need a fuse, which solid.zig has not yet.
        if (faces.len != 1) {
            e.why = "extrude takes one face so far";
            return error.Unsupported;
        }
        const ws = try runs(e.gpa, faces[0]);
        defer e.gpa.free(ws);
        const sh = solid.extrudeFace(ws, z0, z1) catch |err| return e.noted(err);
        return e.hold(sh);
    }

    fn cut(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        const e = of(ctx);
        const sh = solid.cut(shape(x), shape(y)) catch |err| return e.noted(err);
        return e.hold(sh);
    }

    fn sweep(ctx: ?*anyopaque, profile: []const Face, spine: Wire) anyerror!Solid {
        const e = of(ctx);
        if (profile.len != 1) {
            e.why = "sweep takes one profile face so far";
            return error.Unsupported;
        }
        const ws = try runs(e.gpa, profile[0]);
        defer e.gpa.free(ws);
        const sh = solid.sweep(ws, spine.segments) catch |err| return e.noted(err);
        return e.hold(sh);
    }

    fn volume(ctx: ?*anyopaque, s: Solid) anyerror!f64 {
        return shape(s).volume() catch |err| of(ctx).noted(err);
    }

    fn release(ctx: ?*anyopaque, s: Solid) void {
        const sh = shape(s);
        sh.deinit();
        of(ctx).gpa.destroy(sh);
    }

    fn whyOf(ctx: ?*anyopaque) []const u8 {
        return of(ctx).why;
    }
};

//! The topology library's OCCT side, over the generated direct bindings
//! (no C shim): the set operations on 2D faces through OCCT's booleans,
//! each result edge traced through OCCT's own history (BRepTools_History,
//! merged across the boolean and the merging of coplanar faces after it)
//! to the input edge it is a piece of, and named after it: the same key,
//! the part of the source between the piece's ends. Also the 3D layer
//! (`solid`: shapes, booleans, rounds, sweeps; `solid.mesh`, `solid.doc`:
//! meshes, STEP, glTF, OBJ), the blocks' 3D engine (`Engine`), sections,
//! 2D-into-3D cuts and projections on topology faces.

const std = @import("std");
const topo = @import("zparades");

pub const solid = @import("solid.zig");
pub const read = solid.read;
pub const mesh = solid.mesh;
pub const doc = solid.doc;
pub const projection = solid.projection;
pub const Engine = @import("engine.zig").Engine;
pub const ResultCache = @import("engine.zig").ResultCache;
pub const d = solid.d;

const Allocator = std.mem.Allocator;
const Face = topo.Face;
const Edge = topo.Edge;
const Wire = topo.Wire;
pub const Shape = solid.Shape;
pub const Plane = solid.Plane;

pub const backend: topo.Backend = .{ .run = run };

threadlocal var last: []const u8 = "";

/// What the last failure here meant (for a caller that reports it).
pub fn lastError() []const u8 {
    return last;
}

fn noted(err: anyerror) anyerror {
    last = solid.reason(err);
    return err;
}

fn run(_: ?*anyopaque, a: Allocator, op: topo.Op, x: []const Face, y: []const Face) topo.Error![]Face {
    var inputs: std.ArrayList(Edge) = .empty;
    const fx = try read.runsOf(a, x, &inputs);
    const fy = try read.runsOf(a, y, &inputs);
    const r = read.boolean(a, switch (op) {
        .fuse => .fuse,
        .cut => .cut,
        .common => .common,
    }, fx, fy) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            last = solid.reason(e);
            return error.Failed;
        },
    };
    defer r.deinit(a);
    return read.topoFaces(a, r, inputs.items);
}

/// The exact section of solid `s` by `plane`: its faces in the plane's
/// (u, v), lines and arcs kept whole (other curves as Béziers within
/// 1e-4 mm); none when the plane misses it.
pub fn section(a: Allocator, s: *const Shape, plane: Plane) topo.Error![]Face {
    const r = read.section(a, s, plane) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            last = solid.reason(e);
            return error.Failed;
        },
    };
    defer r.deinit(a);
    return read.topoFaces(a, r, &.{});
}

/// `faces`, drawn on `plane`, swept along its normal from `d0` to `d1`
/// (infinite: through all) and cut out of `s`: 2D geometry projected into
/// 3D as a cut. Deinit the result.
pub fn cutFaces(a: Allocator, s: *const Shape, plane: Plane, faces: []const Face, d0: f64, d1: f64) anyerror!Shape {
    const fs = try read.runsOf(a, faces, null);
    return solid.cutFaces(s, plane, fs, d0, d1) catch |e| noted(e);
}

/// How a projection goes on once it meets a shell.
pub const ProjectMode = projection.Mode;
pub const Projected = projection.Result;

/// `faces`, drawn on `plane`, projected into `solids` against its normal
/// as `mode` says (`depth` mm: a first-hit pocket's or the patch's; inf:
/// through the first piece; `raise`: built out, following the surface);
/// `chosen` (through: the solids it passes through; null: all). Deinit the
/// result with `a`.
pub fn project(a: Allocator, solids: []const *const Shape, chosen: ?[]const bool, plane: Plane, faces: []const Face, mode: ProjectMode, depth: f64, raise: bool) anyerror!Projected {
    const fs = try read.runsOf(a, faces, null);
    return projection.project(a, solids, chosen, plane, fs, mode, depth, raise) catch |e| noted(e);
}

/// A profile face swept along a spine wire in the plane (u to the right of
/// the spine's way, outward round a counter-clockwise one, v up), as a
/// solid (`solid.sweep`).
pub fn sweep(a: Allocator, profile: Face, spine: Wire) anyerror!Shape {
    const ws = try read.runs(a, profile);
    return solid.sweep(ws, spine.segments) catch |e| noted(e);
}

/// The shape behind a block's solid made by `Engine`.
pub fn shapeOf(s: topo.block.Solid) *Shape {
    return Engine.shape(s);
}

/// A shape moved to the heap (libc's allocator), for holders that keep it
/// past the call that made it: free with `freeHeap`.
pub fn toHeap(sh: Shape) Allocator.Error!*Shape {
    var s = sh;
    const p = std.heap.c_allocator.create(Shape) catch |e| {
        s.deinit();
        return e;
    };
    p.* = s;
    return p;
}

pub fn freeHeap(p: *Shape) void {
    p.deinit();
    std.heap.c_allocator.destroy(p);
}

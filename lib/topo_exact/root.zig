//! Graven's backend for the topology library (lib/topo): the set
//! operations on Graven's own exact 2D geometry, `geom.boolean`'s curve
//! booleans (exact sub-curves, arcs kept as arcs), traced so that each
//! result edge is named after the input edge it is a piece of. It stays in
//! Graven when the library moves out (the owner, 2026-12-07).

const std = @import("std");
const root = @import("graven_topo");
const geom = @import("graven_geom");
const boolean = geom.boolean;

const Allocator = std.mem.Allocator;
const Face = root.Face;
const Edge = root.Edge;
const Wire = root.Wire;
const Op = root.Op;
const Error = root.Error;

pub const backend: root.Backend = .{ .run = run };

fn run(_: ?*anyopaque, a: Allocator, op: Op, x: []const Face, y: []const Face) Error![]Face {
    // Both operands as outlines, remembering which edge each contour's
    // segment is.
    const ox = try root.outlineOf(a, x);
    const oy = try root.outlineOf(a, y);
    const names = [2][]const []const root.Name{ try namesOf(a, x), try namesOf(a, y) };
    const R = struct {
        fn fuse(_: *const anyopaque, in: []const bool) bool {
            return in[0] or in[1];
        }
        fn cut(_: *const anyopaque, in: []const bool) bool {
            return in[0] and !in[1];
        }
        fn common(_: *const anyopaque, in: []const bool) bool {
            return in[0] and in[1];
        }
    };
    const rule: boolean.Rule = .{ .ctx = undefined, .inside = switch (op) {
        .fuse => R.fuse,
        .cut => R.cut,
        .common => R.common,
    } };
    const t = boolean.combineTraced(a, &.{ ox, oy }, rule) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unjoined => error.Failed,
    };
    const wires = try a.alloc(Wire, t.outline.contours.len);
    for (t.outline.contours, t.sources, wires) |c, srcs, *w| {
        const es = try a.alloc(Edge, c.segments.len);
        for (c.segments, srcs, es) |s, src, *e| {
            const n = names[src.input][src.contour][src.segment];
            e.* = .{ .curve = s, .name = n.sub(src.t0, src.t1) };
        }
        w.* = .{ .edges = es };
    }
    return root.facesOf(a, wires);
}

/// Each contour's edges' names, in `outlineOf`'s order.
fn namesOf(a: Allocator, faces: []const Face) Allocator.Error![]const []const root.Name {
    var out: std.ArrayList([]const root.Name) = .empty;
    for (faces) |f| {
        try out.append(a, try wireNames(a, f.outer));
        for (f.holes) |h| try out.append(a, try wireNames(a, h));
    }
    return out.toOwnedSlice(a);
}

fn wireNames(a: Allocator, w: Wire) Allocator.Error![]const root.Name {
    const ns = try a.alloc(root.Name, w.edges.len);
    for (w.edges, ns) |e, *n| n.* = e.name;
    return ns;
}

test {
    _ = @import("tests.zig");
}

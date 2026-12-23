//! Graven's backend for the topology library (lib/zparades): the set
//! operations on Graven's own exact 2D geometry, `geom.boolean`'s curve
//! booleans (exact sub-curves, arcs kept as arcs), which carry names: each
//! result edge is named after the input edge it is a piece of. It moved
//! into the library with the rest of the exact 2D geometry (the owner,
//! 2026-12-10; it was to stay in Graven, 2026-12-07).

const std = @import("std");
const root = @import("root.zig");
const boolean = @import("boolean.zig");

const Allocator = std.mem.Allocator;
const Face = root.Face;
const Op = root.Op;
const Error = root.Error;

pub const backend: root.Backend = .{ .run = run };

fn run(_: ?*anyopaque, a: Allocator, op: Op, x: []const Face, y: []const Face) Error![]Face {
    // Both operands as outlines; their wires' names go through the boolean.
    const ox = try root.regionOf(a, x);
    const oy = try root.regionOf(a, y);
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
    const out = boolean.combine(a, &.{ ox, oy }, rule) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unjoined => error.Failed,
    };
    return root.facesOf(a, out.wires);
}

test {
    _ = @import("exact_tests.zig");
}

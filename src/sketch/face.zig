//! Named faces (Mnemopyx, 2026-12-20): a closed outline of a sketch that
//! something lies on (a panel, say), named by the curves bounding it, in
//! order, kept as pieces of them (`Face`, in `Sketch.named_faces`). An edit
//! that changes those curves is followed (`outline.followAll`: a corner
//! rounded, an edge trimmed). One that opens the outline, or takes an edge
//! away, is allowed: the face then has no outline (`outlineOf` is null)
//! until it closes again, by the same edges or, when just one outline of
//! the sketch still has some of them, by that one (`mend`).

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const pieces = @import("pieces.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Piece = pieces.Piece;

pub const FaceId = u32;

pub const Face = struct {
    /// What bounds it, in order round it.
    pieces: std.ArrayList(Piece) = .empty,
};

/// Names the face bounded by pieces `ps` (made lasting first:
/// `pieces.attach`), or finds the one so named already.
pub fn add(s: *Sketch, a: Allocator, ps: []const Piece) Allocator.Error!FaceId {
    for (s.named_faces.items, 0..) |f, i| {
        if (f.pieces.items.len != ps.len) continue;
        for (ps) |p| {
            for (f.pieces.items) |q| {
                if (q.eql(p)) break;
            } else break;
        } else return @intCast(i);
    }
    var f: Face = .{};
    try f.pieces.appendSlice(a, ps);
    try s.named_faces.append(a, f);
    return @intCast(s.named_faces.items.len - 1);
}

/// The outline of face `id` now: null when its pieces do not close into
/// just one. Allocated from `a`.
pub fn outlineOf(s: *const Sketch, a: Allocator, id: FaceId) Allocator.Error!?geom.Wire {
    if (id >= s.named_faces.items.len) return null;
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (s.named_faces.items[id].pieces.items) |p| {
        const n = segs.items.len;
        try pieces.appendSegments(s, a, p, &segs);
        // An edge that is gone.
        if (segs.items.len == n) return null;
    }
    const ch = try Sketch.chain(a, segs.items);
    if (ch.wires.len != 1 or ch.open != 0) return null;
    return ch.wires[0];
}

/// The curves outline `w` of the sketch (one of `Sketch.profiles`) runs
/// along, in order round it, each whole. Allocated from `a`.
pub fn edgesOf(s: *const Sketch, a: Allocator, w: geom.Wire) Allocator.Error![]Piece {
    const es = try s.edges(a);
    var out: std.ArrayList(Piece) = .empty;
    for (w.segments) |sg| {
        const q = sg.at(0.5);
        const g: GeomId = for (es) |e| {
            const p = e.curve.at(0.5);
            if (std.math.hypot(p.x - q.x, p.y - q.y) < pieces.eps) break @intCast(e.name.key);
        } else continue;
        for (out.items) |x| {
            if (x.geom == g) break;
        } else try out.append(a, .{ .geom = g });
    }
    return out.items;
}

/// Face `id`, whose outline is lost, takes the one outline of the sketch
/// that some of its edges still bound, if there is just one: whether it did.
pub fn mend(s: *Sketch, a: Allocator, id: FaceId) Allocator.Error!bool {
    if (id >= s.named_faces.items.len) return false;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const sa = arena.allocator();
    const f = &s.named_faces.items[id];
    var found: ?[]Piece = null;
    for ((try s.profiles(sa)).wires) |w| {
        const ps = try edgesOf(s, sa, w);
        const shares = for (ps) |p| {
            if (has(f.pieces.items, p.geom)) break true;
        } else false;
        if (!shares) continue;
        if (found != null) return false;
        found = ps;
    }
    const ps = found orelse return false;
    f.pieces.clearRetainingCapacity();
    try f.pieces.appendSlice(a, ps);
    return true;
}

fn has(ps: []const Piece, g: GeomId) bool {
    return for (ps) |p| {
        if (p.geom == g) break true;
    } else false;
}

const testing = std.testing;

fn box(s: *Sketch, a: Allocator, x: f64, w: f64) ![4]GeomId {
    const c = [_]Point{ .{ .x = x, .y = 0 }, .{ .x = x + w, .y = 0 }, .{ .x = x + w, .y = 10 }, .{ .x = x, .y = 10 } };
    var g: [4]GeomId = undefined;
    for (&g, 0..) |*o, i| o.* = try s.addSegment(a, c[i], c[(i + 1) % 4], false);
    return g;
}

test "a face named by its edges, one of two apart; opened, it has no outline until one it shares closes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Sketch = try .init(a);
    const l = try box(&s, a, 0, 20);
    _ = try box(&s, a, 50, 5);
    const wires = (try s.profiles(a)).wires;
    try testing.expectEqual(@as(usize, 2), wires.len);
    const ps = try edgesOf(&s, a, wires[0]);
    for (ps, l) |p, g| try testing.expectEqual(g, p.geom);
    const f = try add(&s, a, ps);
    try testing.expectEqual(f, try add(&s, a, ps));
    try testing.expectApproxEqAbs(@as(f64, 200), @abs((try outlineOf(&s, a, f)).?.signedArea()), 1e-9);
    // Its top taken away: no outline, nothing to mend it with.
    s.geometry.items[l[2]].removed = true;
    try testing.expect(try outlineOf(&s, a, f) == null);
    try testing.expect(!try mend(&s, a, f));
    // Two lines drawn in its place close it again: a gable.
    _ = try s.addSegment(a, .{ .x = 20, .y = 10 }, .{ .x = 10, .y = 20 }, false);
    _ = try s.addSegment(a, .{ .x = 10, .y = 20 }, .{ .x = 0, .y = 10 }, false);
    try testing.expect(try mend(&s, a, f));
    try testing.expectApproxEqAbs(@as(f64, 300), @abs((try outlineOf(&s, a, f)).?.signedArea()), 1e-9);
}

test "a corner of a named face rounded: the face goes round it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Sketch = try .init(a);
    const g = try box(&s, a, 0, 20);
    for (0..4) |i| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g[i], .role = .end }, .{ .geom = g[(i + 1) % 4], .role = .start } } } });
    const f = try add(&s, a, try edgesOf(&s, a, (try s.profiles(a)).wires[0]));
    _ = try root.fillet.add(&s, a, try root.fillet.cornerAt(&s, .{ .geom = g[0], .role = .end }), .fillet, 2, false);
    try testing.expect(s.named_faces.items[f].pieces.items.len == 5);
    try testing.expectApproxEqAbs(200 - (4 - std.math.pi), @abs((try outlineOf(&s, a, f)).?.signedArea()), 1e-6);
}

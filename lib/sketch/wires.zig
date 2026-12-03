//! Wires (the owner, 2026-11-30): a path of a sketch's curves measured
//! and marked in equal parts, a grid laid along the path. Its marks are
//! not points of the sketch: no unknowns, no constraints; they are where
//! a pointer snaps along the path, as a background grid's lines are, and
//! are drawn as ticks across it. They follow the path as it changes,
//! since only the pieces of curves it runs along and the count are kept
//! (`Wire`, in `Sketch.wires`); the marks are worked out from them each
//! time, by `geom.arclength`.
//!
//! A path's length is exact where its curves have a closed form (straight
//! segments, circles and circular arcs) and integrated where they do not
//! (Bézier curves, ellipses).

const std = @import("std");
const geom = @import("graven_geom");
const root = @import("root.zig");
const pieces = @import("pieces.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const arclength = geom.arclength;

/// A path marked in equal parts (`geometry.Wire`): its pieces, count,
/// longer marks and where they start.
pub const Wire = root.geometry.Wire;

pub const max_count: u32 = 10000;

/// A mark: where it is, the path's unit direction there, its index from
/// the path's start, whether it is a major one.
pub const Mark = struct { at: Point, dir: Point, index: u32, major: bool };

/// Lays a grid of `count` equal parts along the path pieces `ps` make
/// (made lasting first: `pieces.attach`); its index in `s.wires`.
pub fn add(s: *Sketch, a: Allocator, ps: []const pieces.Piece, count: u32) root.Error!u32 {
    if (ps.len == 0 or count > max_count) return error.WrongKind;
    var w: Wire = .{ .count = count };
    try w.pieces.appendSlice(a, ps);
    try s.wires.append(a, w);
    return @intCast(s.wires.items.len - 1);
}

/// Wire `i`, if it is there.
pub fn get(s: *const Sketch, i: u32) ?Wire {
    if (i >= s.wires.items.len or s.wires.items[i].removed) return null;
    return s.wires.items[i];
}

/// The segments pieces `ps` cover now, joined end to end into runs
/// (`Sketch.runs`), in `a`.
pub fn runsOf(s: *const Sketch, a: Allocator, ps: []const pieces.Piece) Allocator.Error![]Sketch.Run {
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (ps) |p| try pieces.appendSegments(s, a, p, &segs);
    return Sketch.runs(a, segs.items);
}

/// Whether pieces `ps` make one path (open or closed), end to end.
pub fn onePath(s: *const Sketch, a: Allocator, ps: []const pieces.Piece) Allocator.Error!bool {
    const rs = try runsOf(s, a, ps);
    return rs.len == 1;
}

/// The path pieces `ps` make, measured (its runs one after another: a
/// gap between two is not counted), in `a`; whether it closes.
pub fn measure(s: *const Sketch, a: Allocator, ps: []const pieces.Piece) Allocator.Error!struct { m: arclength.Measure, closed: bool } {
    const rs = try runsOf(s, a, ps);
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (rs) |r| try segs.appendSlice(a, r.segments);
    return .{ .m = try arclength.Measure.init(a, segs.items), .closed = rs.len == 1 and rs[0].closed };
}

/// The length of the path pieces `ps` make, mm.
pub fn length(s: *const Sketch, a: Allocator, ps: []const pieces.Piece) Allocator.Error!f64 {
    const r = try measure(s, a, ps);
    return r.m.length();
}

/// The marks of wire `w`, from `w.offset` along the path every part
/// length: along an open path those that fall on it (`count + 1` with no
/// offset, its ends included); round a closed one `count`, the offset
/// taken round it. A mark's index counts from the one at the offset (a
/// major one there). In `a`.
pub fn marks(s: *const Sketch, a: Allocator, w: Wire) Allocator.Error![]Mark {
    if (w.count == 0) return &.{};
    const r = try measure(s, a, w.pieces.items);
    const len = r.m.length();
    if (!(len > 0)) return &.{};
    const part = len / @as(f64, @floatFromInt(w.count));
    var out: std.ArrayList(Mark) = .empty;
    if (r.closed) {
        const off = @mod(w.offset, len);
        for (0..w.count) |i| {
            const at = @mod(off + part * @as(f64, @floatFromInt(i)), len);
            try out.append(a, mark(r.m, at, @intCast(i), w.major));
        }
    } else {
        // The first index k with offset + k·part on the path (from 0).
        const tol = len * 1e-12;
        const k0: i64 = @intFromFloat(@ceil((-w.offset - tol) / part));
        var k = k0;
        while (true) : (k += 1) {
            const at = w.offset + part * @as(f64, @floatFromInt(k));
            if (at > len + tol) break;
            var mk = mark(r.m, std.math.clamp(at, 0, len), @intCast(k - k0), w.major);
            mk.major = w.major > 0 and @mod(k, @as(i64, w.major)) == 0;
            try out.append(a, mk);
        }
    }
    return out.items;
}

fn mark(m: geom.arclength.Measure, at: f64, i: u32, major: u32) Mark {
    const p = m.at(at).?;
    return .{ .at = p.at, .dir = p.dir, .index = i, .major = major > 0 and i % major == 0 };
}

/// The length of one part of wire `w`, mm (its whole length when it has
/// no parts: a path measured only).
pub fn partLength(s: *const Sketch, a: Allocator, w: Wire) Allocator.Error!f64 {
    return (try length(s, a, w.pieces.items)) / @as(f64, @floatFromInt(@max(w.count, 1)));
}

/// A mark of a wire.
pub const Near = struct { wire: u32, mark: Mark };

/// The wire with a mark nearest `q` within `reach`, and that mark.
pub fn nearest(s: *const Sketch, a: Allocator, q: Point, reach: f64) Allocator.Error!?Near {
    var best: ?Near = null;
    var bd = reach;
    for (s.wires.items, 0..) |w, wi| {
        if (w.removed) continue;
        for (try marks(s, a, w)) |mk| {
            const d = std.math.hypot(mk.at.x - q.x, mk.at.y - q.y);
            if (d <= bd) {
                bd = d;
                best = .{ .wire = @intCast(wi), .mark = mk };
            }
        }
    }
    return best;
}

// Tests ----------------------------------------------------------------------

const testing = std.testing;

test "a wire along two sides of a square and an arc: equal parts, following the sketch" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const s1 = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 0 }, false);
    const s2 = try s.addSegment(a, .{ .x = 30, .y = 0 }, .{ .x = 30, .y = 30 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = s1, .role = .end }, .{ .geom = s2, .role = .start } } } });
    const w = try add(&s, a, &.{ .{ .geom = s2 }, .{ .geom = s1 } }, 6);
    try testing.expect(try onePath(&s, a, s.wires.items[w].pieces.items));
    const ms = try marks(&s, a, get(&s, w).?);
    try testing.expectEqual(@as(usize, 7), ms.len);
    // 60 mm in six: a mark every 10 mm, the corner one of them.
    var corner = false;
    for (ms) |mk| if (@abs(mk.at.x - 30) < 1e-9 and @abs(mk.at.y) < 1e-9) {
        corner = true;
    };
    try testing.expect(corner);
    try testing.expectApproxEqAbs(@as(f64, 10), try partLength(&s, a, get(&s, w).?), 1e-12);
    // The side lengthened: the marks follow.
    _ = try s.drag(a, testing.allocator, .{ .geom = s2, .role = .end }, .{ .x = 30, .y = 60 });
    try testing.expectApproxEqAbs(@as(f64, 15), try partLength(&s, a, get(&s, w).?), 1e-9);
    const near = (try nearest(&s, a, .{ .x = 30.1, .y = 15.1 }, 1)).?;
    try testing.expectEqual(w, near.wire);
    try testing.expectApproxEqAbs(@as(f64, 15), near.mark.at.y, 1e-9);
}

test "a closed wire: as many marks as parts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const c = try s.addCircle(a, .{ .x = 0, .y = 0 }, 10, false);
    const w = try add(&s, a, &.{.{ .geom = c }}, 12);
    s.wires.items[w].major = 3;
    const ms = try marks(&s, a, get(&s, w).?);
    try testing.expectEqual(@as(usize, 12), ms.len);
    try testing.expectApproxEqAbs(20 * std.math.pi, try length(&s, a, s.wires.items[w].pieces.items), 1e-9);
    var majors: usize = 0;
    for (ms) |mk| {
        if (mk.major) majors += 1;
        try testing.expectApproxEqAbs(@as(f64, 10), std.math.hypot(mk.at.x, mk.at.y), 1e-9);
    }
    try testing.expectEqual(@as(usize, 4), majors);
}

test "marks from an offset: along an open path, and round a closed one" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const sg = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 40, .y = 0 }, false);
    const w = try add(&s, a, &.{.{ .geom = sg }}, 4);
    s.wires.items[w].offset = 3;
    s.wires.items[w].major = 2;
    // Every 10 mm from 3: 3, 13, 23, 33.
    var ms = try marks(&s, a, s.wires.items[w]);
    try testing.expectEqual(@as(usize, 4), ms.len);
    try testing.expectApproxEqAbs(@as(f64, 3), ms[0].at.x, 1e-9);
    try testing.expect(ms[0].major and !ms[1].major and ms[2].major);
    // Back 4 mm: 6, 16, 26, 36; the one at -4 is off the path.
    s.wires.items[w].offset = -4;
    ms = try marks(&s, a, s.wires.items[w]);
    try testing.expectEqual(@as(usize, 4), ms.len);
    try testing.expectApproxEqAbs(@as(f64, 6), ms[0].at.x, 1e-9);
    try testing.expect(!ms[0].major and ms[1].major);
    // Round a circle (from its start at angle 0): a quarter turn on.
    const c = try s.addCircle(a, .{ .x = 0, .y = 0 }, 10, false);
    const wc = try add(&s, a, &.{.{ .geom = c }}, 2);
    s.wires.items[wc].offset = -15 * std.math.pi;
    ms = try marks(&s, a, s.wires.items[wc]);
    try testing.expectEqual(@as(usize, 2), ms.len);
    try testing.expectApproxEqAbs(@as(f64, 10), @abs(ms[0].at.y), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), ms[0].at.y + ms[1].at.y, 1e-9);
}

test "a path's length held: solved with the rest, open, closed and per part; a conflict named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A segment then a quarter arc then a Bézier, joined; the start held.
    const s1 = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 20, .y = 0 }, false);
    const ar = try s.addArc(a, .{ .x = 20, .y = 10 }, .{ .x = 20, .y = 0 }, .{ .x = 30, .y = 10 }, false);
    const bz = try s.addBezier(a, .{ .x = 30, .y = 10 }, .{ .x = 30, .y = 20 }, .{ .x = 40, .y = 30 }, .{ .x = 50, .y = 30 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = s1, .role = .end }, .{ .geom = ar, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = ar, .role = .end }, .{ .geom = bz, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .fixed = .{ .p = .{ .geom = s1, .role = .start }, .at = .{ .x = 0, .y = 0 } } } });
    const w = try add(&s, a, &.{ .{ .geom = s1 }, .{ .geom = ar }, .{ .geom = bz } }, 8);
    _ = try s.solve(testing.allocator);
    const before = try length(&s, a, s.wires.items[w].pieces.items);
    // Held to 80 mm: solved.
    const c = try s.addConstraint(a, .{ .kind = .{ .path_length = .{ .wire = w, .value = 80 } } });
    var res = try s.solve(testing.allocator);
    try testing.expect(res.solved);
    try testing.expect(@abs(before - 80) > 1);
    try testing.expectApproxEqAbs(@as(f64, 80), try length(&s, a, s.wires.items[w].pieces.items), 1e-6);
    // Per part: 12 mm parts, 8 of them.
    s.constraints.items[c].kind.path_length = .{ .wire = w, .value = 12, .per_part = true };
    res = try s.solve(testing.allocator);
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(@as(f64, 96), try length(&s, a, s.wires.items[w].pieces.items), 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 12), s.measure(s.constraints.items[c]).?, 1e-6);

    // A closed path: a circle held to 100 mm round.
    const ci = try s.addCircle(a, .{ .x = -40, .y = 0 }, 10, false);
    const wc = try add(&s, a, &.{.{ .geom = ci }}, 0);
    _ = try s.addConstraint(a, .{ .kind = .{ .path_length = .{ .wire = wc, .value = 100 } } });
    res = try s.solve(testing.allocator);
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(@as(f64, 100) / (2 * std.math.pi), s.vars.items[s.geometry.items[ci].kind.circle.r], 1e-9);
    // Its radius held too, otherwise: the two cannot both hold, and are named.
    _ = try s.addConstraint(a, .{ .kind = .{ .radius = .{ .g = ci, .value = 10 } } });
    res = try s.solve(testing.allocator);
    try testing.expect(!res.solved);
    const an = try s.analyse(testing.allocator, a);
    try testing.expect(an.conflicting.len >= 2);
}

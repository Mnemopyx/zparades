//! Paths kept as lists of pieces of curves (a tessellation's outline, a
//! divided path, a drawing's fills) through edits that change the curves
//! they run along (Mnemopyx, 2026-12-23). A corner rounded or cut has a new
//! curve between its edges; a curve trimmed in its middle is two; one run
//! on goes past the corner the path turned at. Each such edit says what it
//! did (`Change`), and every path takes it the same way (`follow`): a new
//! operation that changes curves says so here, not in each kind of path.
//!
//! The sketch's own paths are followed as the edit is made (`followAll`);
//! others (a document's fills) by whoever holds them, given the same
//! change (`fillet.Made.change`, `trim.Made.change`).
//!
//! Copies in a symmetry or an offset are not followed yet: a path along a
//! copy is not changed by what is done to its original.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const pieces = @import("pieces.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const PointRef = root.PointRef;
const Piece = pieces.Piece;
const List = std.ArrayList(Piece);
const eps = pieces.eps;

pub const Change = union(enum) {
    /// The corner at point `at`, where edges met, has curve `piece` across
    /// it, between end `a` of one and end `b` of the other.
    corner: struct {
        pub const _fields = .{ .piece = .{ .index_of = root.Geometry } };
        at: PointRef,
        a: PointRef,
        b: PointRef,
        piece: GeomId,
    },
    /// Curve `g` lost a piece: an end of it, all of it (it is removed), or
    /// its middle, `second` then its part after, with what was its end.
    cut: struct {
        pub const _fields = .{ .g = .{ .index_of = root.Geometry }, .second = .{ .index_of = root.Geometry } };
        g: GeomId,
        second: ?GeomId = null,
        /// It was closed: `second` runs on from its end round to its start.
        closed: bool = false,
    },
    /// End `end` was run on along its curve; it was where `was` is.
    run_on: struct { end: PointRef, was: PointRef },
    /// `to` has taken the place of `from`, which is as it was.
    replaced: Sketch.Replaced,
    /// `to` was made as `from` is, somewhere of its own: paths along `from`
    /// stay.
    copied: Sketch.Replaced,
};

/// What a path is round.
pub const Kind = enum {
    /// An area: open, it is closed again by the one curve that joins its
    /// loose ends, when there is one.
    area,
    /// A path that may be open.
    path,
};

/// Change `c`, made to `s`, followed by all of the sketch's own paths.
pub fn followAll(s: *Sketch, a: Allocator, c: Change) Allocator.Error!void {
    for (s.tilings.items) |*t| _ = try follow(s, a, &t.pieces, c, .area);
    for (s.wires.items) |*w| if (!w.removed) {
        _ = try follow(s, a, &w.pieces, c, .path);
    };
    for (s.named_faces.items) |*f| _ = try follow(s, a, &f.pieces, c, .area);
}

fn replace(list: *List, x: Sketch.Replaced) bool {
    var any = false;
    for (list.items) |*p| {
        for ([_]?*GeomId{ &p.geom, if (p.from) |*r| &r.geom else null, if (p.to) |*r| &r.geom else null }) |g| if (g) |y| if (y.* == x.from) {
            y.* = x.to;
            any = true;
        };
    }
    return any;
}

/// Path `list` (from `a`) after change `c` to `s`: whether it is another.
pub fn follow(s: *const Sketch, a: Allocator, list: *List, c: Change, kind: Kind) Allocator.Error!bool {
    var changed = switch (c) {
        .corner => |x| try corner(s, a, list, x),
        .cut => |x| try cut(s, a, list, x),
        .run_on => |x| runOn(list, x),
        .replaced => |x| replace(list, x),
        .copied => false,
    };
    // A corner is closed by its own piece.
    if (kind == .area and c != .corner and c != .replaced and c != .copied and try close(s, a, list)) changed = true;
    return changed;
}

fn same(x: PointRef, y: PointRef) bool {
    return std.meta.eql(x, y);
}

fn meets(p: Point, q: Point) bool {
    return std.math.hypot(p.x - q.x, p.y - q.y) < eps;
}

fn at(s: *const Sketch, r: PointRef, p: Point) bool {
    return meets(s.point(r) catch return false, p);
}

fn has(list: List, p: Piece) bool {
    return for (list.items) |q| {
        if (q.eql(p)) break true;
    } else false;
}

fn corner(s: *const Sketch, a: Allocator, list: *List, c: @FieldType(Change, "corner")) Allocator.Error!bool {
    const k = s.point(c.at) catch return false;
    var ia: ?usize = null;
    var ib: ?usize = null;
    var pa: Piece = undefined;
    var pb: Piece = undefined;
    for (list.items, 0..) |p, i| {
        if (upTo(s, p, c.a, k)) |q| {
            ia = i;
            pa = q;
        } else if (upTo(s, p, c.b, k)) |q| {
            ib = i;
            pb = q;
        }
    }
    const i = ia orelse return false;
    const j = ib orelse return false;
    if (has(list.*, .{ .geom = c.piece })) return false;
    list.items[i] = pa;
    list.items[j] = pb;
    // Between the two, where they are beside each other in the list.
    const lo = @min(i, j);
    const hi = @max(i, j);
    if (hi == lo + 1) try list.insert(a, hi, .{ .geom = c.piece }) else try list.append(a, .{ .geom = c.piece });
    return true;
}

/// Piece `p` ending at trimmed end `end`, if it ran along that edge to the
/// corner `k`.
fn upTo(s: *const Sketch, p: Piece, end: PointRef, k: Point) ?Piece {
    if (p.geom != end.geom or !p.part.isWhole()) return null;
    if (p.whole()) return p;
    var q = p;
    const from_there = at(s, p.from.?, k);
    const to_there = at(s, p.to.?, k);
    // Past the corner, where the edge went on: that part is gone.
    if (from_there and same(p.to.?, end) or to_there and same(p.from.?, end)) return null;
    if (from_there) q.from = end else if (to_there) q.to = end else if (!same(p.from.?, end) and !same(p.to.?, end)) return null;
    return q;
}

fn cut(s: *const Sketch, a: Allocator, list: *List, c: @FieldType(Change, "cut")) Allocator.Error!bool {
    if (s.geometry.items[c.g].removed) return false;
    var out: List = .empty;
    var changed = false;
    for (list.items) |p| {
        const n = out.items.len;
        if (p.geom != c.g or !p.part.isWhole()) {
            try out.append(a, p);
            continue;
        }
        if (p.whole()) {
            try out.append(a, p);
            if (c.second) |g2| try out.append(a, .{ .geom = g2 });
        } else if (c.closed) try halves(s, a, &out, p, c.second.?) else try left(s, a, &out, p, c.second);
        changed = changed or out.items.len != n + 1 or !out.items[n].eql(p);
    }
    if (changed) {
        list.deinit(a);
        list.* = out;
    } else out.deinit(a);
    return changed;
}

/// What is left of piece `p` of a curve that was cut. Its own ends are
/// never inside what was taken away (points held on a curve cut it), so
/// each is on the curve or on its `second` part.
fn left(s: *const Sketch, a: Allocator, out: *List, p: Piece, second: ?GeomId) Allocator.Error!void {
    const start: PointRef = .{ .geom = p.geom, .role = .start };
    const end: PointRef = .{ .geom = p.geom, .role = .end };
    var from = p.from.?;
    var to = p.to.?;
    if (second) |g2| {
        // What was the curve's end is the second's.
        const e2: PointRef = .{ .geom = g2, .role = .end };
        if (same(from, end)) from = e2;
        if (same(to, end)) to = e2;
        const s2: PointRef = .{ .geom = g2, .role = .start };
        const f2 = pieces.onCurve(s, g2, from) != null;
        const t2 = pieces.onCurve(s, g2, to) != null;
        if (f2 and t2) return some(s, a, out, g2, from, to);
        if (t2) {
            try some(s, a, out, p.geom, from, end);
            return some(s, a, out, g2, s2, to);
        }
        if (f2) {
            try some(s, a, out, g2, s2, from);
            return some(s, a, out, p.geom, to, end);
        }
    } else if (s.geometry.items[p.geom].kind == .arc or s.geometry.items[p.geom].kind == .ellipse) {
        // A circle opened: a piece that ran round through what is gone.
        const f = pieces.onCurve(s, p.geom, from);
        const t = pieces.onCurve(s, p.geom, to);
        if (f != null and t != null and f.? > t.?) {
            try some(s, a, out, p.geom, from, end);
            return some(s, a, out, p.geom, start, to);
        }
    }
    return some(s, a, out, p.geom, from, to);
}

/// Piece `p` of a closed curve now two arcs, its own and `g2`, each from
/// the other's end: counter-clockwise, as pieces of closed curves run.
fn halves(s: *const Sketch, a: Allocator, out: *List, p: Piece, g2: GeomId) Allocator.Error!void {
    const g = p.geom;
    const from = p.from.?;
    const to = p.to.?;
    const a0 = s.point(from) catch return;
    const a1 = s.point(to) catch return;
    // Where the two meet, it starts on the one after and ends on the one
    // before.
    const on1 = if (pieces.onCurve(s, g, from) != null and !at(s, .{ .geom = g, .role = .end }, a0)) g else g2;
    const on2 = if (pieces.onCurve(s, g, to) != null and !at(s, .{ .geom = g, .role = .start }, a1)) g else g2;
    const end: PointRef = .{ .geom = on1, .role = .end };
    const start: PointRef = .{ .geom = on2, .role = .start };
    if (on1 == on2) {
        const f = pieces.onCurve(s, on1, from) orelse 0;
        const t = pieces.onCurve(s, on2, to) orelse 0;
        if (f < t or at(s, start, a0) or at(s, end, a1)) return some(s, a, out, on1, from, to);
        // Round through all of the other.
        try some(s, a, out, on1, from, end);
        try out.append(a, .{ .geom = if (on1 == g) g2 else g });
        return some(s, a, out, on2, start, to);
    }
    try some(s, a, out, on1, from, end);
    return some(s, a, out, on2, start, to);
}

/// The piece of `g` between two points, if there is any of it.
fn some(s: *const Sketch, a: Allocator, out: *List, g: GeomId, from: PointRef, to: PointRef) Allocator.Error!void {
    if (at(s, to, s.point(from) catch return)) return;
    const whole = same(from, .{ .geom = g, .role = .start }) and same(to, .{ .geom = g, .role = .end });
    try out.append(a, if (whole) .{ .geom = g } else .{ .geom = g, .from = from, .to = to });
}

fn runOn(list: *List, c: @FieldType(Change, "run_on")) bool {
    var changed = false;
    for (list.items) |*p| {
        if (p.geom != c.end.geom or !p.part.isWhole()) continue;
        var from = p.from orelse PointRef{ .geom = p.geom, .role = .start };
        var to = p.to orelse PointRef{ .geom = p.geom, .role = .end };
        if (same(from, c.end)) from = c.was else if (same(to, c.end)) to = c.was else continue;
        p.from = from;
        p.to = to;
        changed = true;
    }
    return changed;
}

/// An area's path with one gap in it: closed by the curve that joins its
/// loose ends, when just one does.
fn close(s: *const Sketch, a: Allocator, list: *List) Allocator.Error!bool {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const sa = arena.allocator();
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (list.items) |p| try pieces.appendSegments(s, sa, p, &segs);
    // The ends that nothing goes on from.
    var loose: std.ArrayList(Point) = .empty;
    for (segs.items) |sg| for ([_]Point{ sg.start(), sg.end() }) |p| {
        for (loose.items, 0..) |q, i| {
            if (!meets(p, q)) continue;
            _ = loose.swapRemove(i);
            break;
        } else try loose.append(sa, p);
    };
    if (loose.items.len != 2) return false;
    var found: ?GeomId = null;
    for (s.geometry.items, 0..) |g, i| {
        if (g.removed or g.reference) continue;
        const id: GeomId = @intCast(i);
        const p = s.point(.{ .geom = id, .role = .start }) catch continue;
        const q = s.point(.{ .geom = id, .role = .end }) catch continue;
        const joins = meets(p, loose.items[0]) and meets(q, loose.items[1]) or meets(p, loose.items[1]) and meets(q, loose.items[0]);
        if (!joins or has(list.*, .{ .geom = id })) continue;
        if (found != null) return false;
        found = id;
    }
    try list.append(a, .{ .geom = found orelse return false });
    return true;
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;
const fillet = root.fillet;
const trim = root.trim;

const Bench = struct {
    arena: std.heap.ArenaAllocator,
    s: Sketch,
    sides: [4]GeomId,

    /// A rectangle, 0 to 20 by 0 to 10, its corners joined: bottom, right,
    /// top, left.
    fn init(b: *Bench) !void {
        try b.empty();
        errdefer b.arena.deinit();
        const al = b.a();
        const c = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 20, .y = 0 }, .{ .x = 20, .y = 10 }, .{ .x = 0, .y = 10 } };
        for (&b.sides, 0..) |*g, i| g.* = try b.s.addSegment(al, c[i], c[(i + 1) % 4], false);
        for (0..4) |i| _ = try b.s.addConstraint(al, .{ .kind = .{ .coincident = .{ .{ .geom = b.sides[i], .role = .end }, .{ .geom = b.sides[(i + 1) % 4], .role = .start } } } });
    }

    fn empty(b: *Bench) !void {
        b.arena = .init(testing.allocator);
        errdefer b.arena.deinit();
        b.s = try Sketch.init(b.a());
    }

    fn a(b: *Bench) Allocator {
        return b.arena.allocator();
    }

    /// The area at `q` tiled.
    fn tile(b: *Bench, q: Point) !GeomId {
        var ps: List = .empty;
        for ((try pieces.loopAround(&b.s, b.a(), q)).?) |f| try ps.append(b.a(), (try pieces.attach(&b.s, b.a(), f, true)).?);
        return root.tessellation.add(&b.s, b.a(), ps.items, q, 6, 2, false);
    }

    /// The area it fills now, solved; null when its outline is open.
    fn area(b: *Bench, t: GeomId) !?f64 {
        try testing.expect((try b.s.solve(b.a())).solved);
        const r = (try root.tessellation.area(&b.s, b.a(), b.s.geometry.items[t].kind.tessellation)) orelse return null;
        var sum: f64 = 0;
        for (r.wires) |w| sum += @abs(w.signedArea());
        return sum;
    }

    fn end(b: *Bench, i: usize) PointRef {
        return .{ .geom = b.sides[i], .role = .end };
    }
};

test "a tiled outline keeps its area through a fillet and a chamfer" {
    var b: Bench = undefined;
    try b.init();
    defer b.arena.deinit();
    const t = try b.tile(.{ .x = 5, .y = 4 });
    const w = try root.wires.add(&b.s, b.a(), &.{ .{ .geom = b.sides[0] }, .{ .geom = b.sides[1] } }, 4);
    try testing.expectApproxEqAbs(200, (try b.area(t)).?, 1e-6);
    _ = try fillet.add(&b.s, b.a(), try fillet.cornerAt(&b.s, b.end(0)), .fillet, 2, false);
    const round = 200 - (4 - std.math.pi);
    try testing.expectApproxEqAbs(round, (try b.area(t)).?, 1e-6);
    _ = try fillet.add(&b.s, b.a(), try fillet.cornerAt(&b.s, b.end(3)), .chamfer, 3, false);
    try testing.expectApproxEqAbs(round - 4.5, (try b.area(t)).?, 1e-6);
    // The divided path goes round the first, in order.
    const ps = b.s.wires.items[w].pieces.items;
    try testing.expectEqual(3, ps.len);
    try testing.expect(try root.wires.onePath(&b.s, b.a(), ps));
    try testing.expectApproxEqAbs(17 - 2 + 8 + std.math.pi, try root.wires.length(&b.s, b.a(), ps), 1e-6);
}

test "edges that cross, their corner filleted: the outline runs to the trimmed ends" {
    var b: Bench = undefined;
    try b.empty();
    defer b.arena.deinit();
    const al = b.a();
    const ends = [_][2]Point{ .{ .{ .x = -3, .y = 0 }, .{ .x = 23, .y = 0 } }, .{ .{ .x = 20, .y = -3 }, .{ .x = 20, .y = 13 } }, .{ .{ .x = 23, .y = 10 }, .{ .x = -3, .y = 10 } }, .{ .{ .x = 0, .y = 13 }, .{ .x = 0, .y = -3 } } };
    for (&b.sides, ends) |*g, e| g.* = try b.s.addSegment(al, e[0], e[1], false);
    const t = try b.tile(.{ .x = 5, .y = 4 });
    try testing.expectApproxEqAbs(200, (try b.area(t)).?, 1e-6);
    const c = try fillet.corner(&b.s, .{ .g = b.sides[0], .keep = .{ .x = 10, .y = 0 } }, .{ .g = b.sides[1], .keep = .{ .x = 20, .y = 5 } });
    _ = try fillet.add(&b.s, al, c, .chamfer, 2, false);
    try testing.expectApproxEqAbs(198, (try b.area(t)).?, 1e-6);
    // An end past a crossing trimmed off, and one run on: the same area.
    _ = try trim.trim(&b.s, al, b.sides[2], .{ .x = -2, .y = 10 });
    try testing.expectApproxEqAbs(198, (try b.area(t)).?, 1e-6);
}

test "a side of a tiled outline run on past its corner: the outline still turns there" {
    var b: Bench = undefined;
    try b.init();
    defer b.arena.deinit();
    const t = try b.tile(.{ .x = 5, .y = 4 });
    _ = try b.s.addSegment(b.a(), .{ .x = 30, .y = -5 }, .{ .x = 30, .y = 5 }, false);
    _ = try trim.extend(&b.s, b.a(), b.sides[0], .{ .x = 18, .y = 0 });
    try testing.expectApproxEqAbs(30, (try b.s.point(b.end(0))).x, 1e-7);
    try testing.expectApproxEqAbs(200, (try b.area(t)).?, 1e-6);
}

test "a corner cut out by trimming round a circle: open meanwhile, then closed by the arc left" {
    var b: Bench = undefined;
    try b.init();
    defer b.arena.deinit();
    const t = try b.tile(.{ .x = 5, .y = 4 });
    const c = try b.s.addCircle(b.a(), .{ .x = 20, .y = 10 }, 4, false);
    _ = try trim.trim(&b.s, b.a(), b.sides[2], .{ .x = 18, .y = 10 });
    _ = try trim.trim(&b.s, b.a(), b.sides[1], .{ .x = 20, .y = 8 });
    try testing.expectEqual(null, try b.area(t));
    _ = try trim.trim(&b.s, b.a(), c, .{ .x = 24, .y = 10 });
    try testing.expectApproxEqAbs(200 - 4 * std.math.pi, (try b.area(t)).?, 1e-6);
}

test "a side trimmed in its middle: both parts in the outline, closed by the arc between" {
    var b: Bench = undefined;
    try b.init();
    defer b.arena.deinit();
    const t = try b.tile(.{ .x = 2, .y = 4 });
    const c = try b.s.addCircle(b.a(), .{ .x = 10, .y = 10 }, 3, false);
    _ = try trim.trim(&b.s, b.a(), b.sides[2], .{ .x = 10, .y = 10 });
    _ = try trim.trim(&b.s, b.a(), c, .{ .x = 10, .y = 13 });
    try testing.expectApproxEqAbs(200 - 4.5 * std.math.pi, (try b.area(t)).?, 1e-6);
}

test "a piece on the far part of a curve cut in two goes with that part" {
    var b: Bench = undefined;
    try b.init();
    defer b.arena.deinit();
    // The top side cut by three uprights; the last bay tiled.
    for ([_]f64{ 5, 8, 14 }) |x| _ = try b.s.addSegment(b.a(), .{ .x = x, .y = 0 }, .{ .x = x, .y = 10 }, false);
    const t = try b.tile(.{ .x = 17, .y = 4 });
    try testing.expectApproxEqAbs(60, (try b.area(t)).?, 1e-6);
    const m = try trim.trim(&b.s, b.a(), b.sides[2], .{ .x = 6.5, .y = 10 });
    const o = b.s.tilings.items[b.s.geometry.items[t].kind.tessellation.outline];
    for (o.pieces.items) |p| if (p.geom == b.sides[2]) {
        // (The top runs from right to left: its near part is this bay's.)
        try testing.expect(!p.whole());
    };
    try testing.expect(m.second != null);
    try testing.expectApproxEqAbs(60, (try b.area(t)).?, 1e-6);
    // And the first bay's, on the second part.
    const t0 = try b.tile(.{ .x = 2, .y = 4 });
    try testing.expectApproxEqAbs(50, (try b.area(t0)).?, 1e-6);
}

test "a path round part of a circle follows it split" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sketch = try Sketch.init(a);
    const s = &sketch;
    const c = try s.addCircle(a, .{ .x = 50, .y = 0 }, 10, false);
    const p = try s.addPoint(a, .{ .x = 50, .y = 10 }, false);
    const q = try s.addPoint(a, .{ .x = 50, .y = -10 }, false);
    const top: PointRef = .{ .geom = p, .role = .point };
    const low: PointRef = .{ .geom = q, .role = .point };
    // From the top round by the left to the bottom, and back by the right.
    var l: List = .empty;
    try l.append(a, .{ .geom = c, .from = top, .to = low });
    var r: List = .empty;
    try r.append(a, .{ .geom = c, .from = low, .to = top });
    // Cut at the right, and so at the left.
    const m = try trim.split(s, a, c, .{ .x = 60, .y = 0 });
    for ([_]*List{ &l, &r }, [_]f64{ 40, 60 }) |list, x| {
        _ = try follow(s, a, list, m.change.?, .path);
        try testing.expectEqual(2, list.items.len);
        var segs: std.ArrayList(geom.Segment) = .empty;
        for (list.items) |k| try pieces.appendSegments(s, a, k, &segs);
        for (segs.items) |sg| for ([_]Point{ sg.start(), sg.end() }) |k| try testing.expect((k.x - 50) * (x - 50) > -1e-6);
    }
}

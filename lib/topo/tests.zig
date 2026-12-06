const std = @import("std");
const topo = @import("root.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Edge = topo.Edge;
const Wire = topo.Wire;
const Face = topo.Face;
const Name = topo.Name;
const Point = topo.Point;

fn p(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
}

/// A rectangle's wire, counter-clockwise from its lower left corner, its
/// sides named key, key + 1, key + 2, key + 3.
fn rect(a: Allocator, x0: f64, y0: f64, x1: f64, y1: f64, key: u64) !Wire {
    const es = try a.alloc(Edge, 4);
    es[0] = .line(p(x0, y0), p(x1, y0), .{ .key = key });
    es[1] = .line(p(x1, y0), p(x1, y1), .{ .key = key + 1 });
    es[2] = .line(p(x1, y1), p(x0, y1), .{ .key = key + 2 });
    es[3] = .line(p(x0, y1), p(x0, y0), .{ .key = key + 3 });
    return Wire.init(es);
}

fn circle(a: Allocator, c: Point, r: f64, key: u64) !Wire {
    var es: std.ArrayList(Edge) = .empty;
    try Edge.arc(a, &es, c, r, 0, 2 * std.math.pi, .{ .key = key });
    return Wire.init(es.items);
}

fn face(a: Allocator, w: Wire) !Face {
    return Face.init(a, w, &.{});
}

fn totalArea(fs: []const Face) f64 {
    var s: f64 = 0;
    for (fs) |f| s += f.area();
    return s;
}

test "topo: a wire joined end to end, closed, measured along its length and divided" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try rect(a, 0, 0, 4, 2, 10);
    try testing.expect(w.closed());
    try testing.expectApproxEqAbs(@as(f64, 12), w.length(), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 8), w.signedArea(), 1e-12);
    const vs = try w.vertices(a);
    try testing.expectEqual(@as(usize, 4), vs.len);
    try testing.expectEqual(@as(u64, 11), vs[1].edge.key);

    var m = try w.measure(a);
    defer m.deinit(a);
    // Six equal parts of 2: corners and the long sides' middles.
    const ps = try m.divide(a, 6);
    try testing.expectEqual(@as(usize, 7), ps.len);
    try testing.expectApproxEqAbs(@as(f64, 2), ps[1].at.x, 1e-9);
    try testing.expectEqual(@as(u64, 10), ps[1].name.key);
    try testing.expectApproxEqAbs(@as(f64, 4), ps[2].at.x, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 2), ps[3].at.y, 1e-9);
    try testing.expectEqual(@as(u64, 12), ps[4].name.key);

    // An edge that does not start where the last ended is refused.
    const bad = [_]Edge{ .line(p(0, 0), p(1, 0), .{ .key = 1 }), .line(p(2, 0), p(3, 0), .{ .key = 2 }) };
    try testing.expectError(error.NotJoined, Wire.init(&bad));
    // An open wire: two vertices more than... its edges plus one.
    const open = try Wire.init(bad[0..1]);
    try testing.expect(!open.closed());
    try testing.expectEqual(@as(usize, 2), (try open.vertices(a)).len);
}

test "topo: a circle's wire is four exact arcs, each named as its quarter, its length exact" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try circle(a, p(0, 0), 3, 7);
    try testing.expect(w.closed());
    try testing.expectEqual(@as(usize, 4), w.edges.len);
    try testing.expectApproxEqAbs(2 * std.math.pi * 3, w.length(), 1e-9);
    try testing.expectApproxEqAbs(std.math.pi * 9, w.signedArea(), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.25), w.edges[1].name.t0, 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 0.5), w.edges[1].name.t1, 1e-15);
}

test "topo: a face turns its wires (outer counter-clockwise, holes clockwise)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cw = try (try rect(a, 0, 0, 10, 10, 0)).reversed(a);
    const hole = try rect(a, 2, 2, 4, 4, 10);
    const f = try Face.init(a, cw, &.{hole});
    try testing.expect(f.outer.signedArea() > 0);
    try testing.expect(f.holes[0].signedArea() < 0);
    try testing.expectApproxEqAbs(@as(f64, 96), f.area(), 1e-12);
    // Turned twice (reversed, then turned back by the face): its names
    // run with their sources again; once, against them.
    try testing.expectEqual(@as(f64, 0), f.outer.edges[0].name.t0);
    try testing.expectEqual(@as(f64, 1), cw.edges[0].name.t0);
}

test "topo: fuse, cut and common keep exact areas, and every edge keeps its source's name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sq_a = try face(a, try rect(a, 0, 0, 4, 4, 100));
    const sq_b = try face(a, try rect(a, 2, 2, 6, 6, 200));
    const b = topo.exact;

    const fused = try b.fuse(a, &.{sq_a}, &.{sq_b});
    try testing.expectEqual(@as(usize, 1), fused.len);
    try testing.expectApproxEqAbs(@as(f64, 28), totalArea(fused), 1e-9);

    const cut = try b.cut(a, &.{sq_a}, &.{sq_b});
    try testing.expectApproxEqAbs(@as(f64, 12), totalArea(cut), 1e-9);

    const common = try b.common(a, &.{sq_a}, &.{sq_b});
    try testing.expectApproxEqAbs(@as(f64, 4), totalArea(common), 1e-9);

    // The overlap's sides: half of a's top (key 102) and right (101),
    // half of b's bottom (200) and left (203), each naming the half of its
    // source it is.
    var keys: [4]u64 = undefined;
    for (common[0].outer.edges, &keys) |e, *k| k.* = e.name.key;
    std.mem.sort(u64, &keys, {}, std.sort.asc(u64));
    try testing.expectEqualSlices(u64, &.{ 101, 102, 200, 203 }, &keys);
    for (common[0].outer.edges) |e| {
        try testing.expectApproxEqAbs(@as(f64, 0.5), @abs(e.name.t1 - e.name.t0), 1e-9);
        // The name's part of its source is where the edge is.
        const src: topo.Wire = if (e.name.key < 200) sq_a.outer else sq_b.outer;
        const whole = src.edges[@intCast(e.name.key % 100)];
        const at0 = whole.curve.at(e.name.t0);
        try testing.expectApproxEqAbs(at0.x, e.start().x, 1e-9);
        try testing.expectApproxEqAbs(at0.y, e.start().y, 1e-9);
    }
    // Every fused edge is named after one of the eight sides.
    for (fused[0].outer.edges) |e| try testing.expect((e.name.key >= 100 and e.name.key < 104) or (e.name.key >= 200 and e.name.key < 204));
}

test "topo: a circle cut from a square is a hole of exact arcs, named as parts of the circle" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sq = try face(a, try rect(a, 0, 0, 10, 10, 1));
    const disc = try face(a, try circle(a, p(5, 5), 2, 50));
    const r = try topo.exact.cut(a, &.{sq}, &.{disc});
    try testing.expectEqual(@as(usize, 1), r.len);
    try testing.expectEqual(@as(usize, 1), r[0].holes.len);
    try testing.expectApproxEqAbs(100 - std.math.pi * 4, r[0].area(), 1e-9);
    var covered: f64 = 0;
    for (r[0].holes[0].edges) |e| {
        try testing.expectEqual(@as(u64, 50), e.name.key);
        try testing.expect(e.curve == .conic);
        // A hole runs clockwise: against the circle as drawn.
        try testing.expect(e.name.t1 < e.name.t0);
        covered += e.name.t0 - e.name.t1;
    }
    try testing.expectApproxEqAbs(@as(f64, 1), covered, 1e-9);
}

test "topo: a circle across a square's edge is split there; its pieces sort along it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sq = try face(a, try rect(a, 0, 0, 10, 10, 1));
    const disc = try face(a, try circle(a, p(10, 5), 2, 50));
    const r = try topo.exact.fuse(a, &.{sq}, &.{disc});
    try testing.expectEqual(@as(usize, 1), r.len);
    try testing.expectApproxEqAbs(100 + std.math.pi * 2, r[0].area(), 1e-9);
    // The circle's part outside the square: from -90° round to 90°, the
    // quarters' names covering 0.75 to 1 and 0 to 0.25 of it.
    var covered: f64 = 0;
    for (r[0].outer.edges) |e| if (e.name.key == 50) {
        covered += e.name.t1 - e.name.t0;
    };
    try testing.expectApproxEqAbs(@as(f64, 0.5), covered, 1e-9);
    // The square's right side, split by the circle: two pieces of it,
    // below and above, named 0 to 0.3 and 0.7 to 1.
    var parts: std.ArrayList(Name) = .empty;
    for (r[0].outer.edges) |e| if (e.name.key == 2) try parts.append(a, e.name);
    try testing.expectEqual(@as(usize, 2), parts.items.len);
    std.mem.sort(Name, parts.items, {}, struct {
        fn lt(_: void, x: Name, y: Name) bool {
            return x.t0 < y.t0;
        }
    }.lt);
    try testing.expectApproxEqAbs(@as(f64, 0.3), parts.items[0].t1, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.7), parts.items[1].t0, 1e-9);
}

test "topo: a face from an enclosed wire, whichever way it runs; an open wire bounds none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cw = try (try circle(a, p(0, 0), 2, 1)).reversed(a);
    const f = try Face.fromWire(a, cw);
    try testing.expectApproxEqAbs(std.math.pi * 4, f.area(), 1e-9);
    const open = try Wire.init(cw.edges[0..3]);
    try testing.expectError(error.NotClosed, Face.fromWire(a, open));
}

test "topo: a rounded rectangle's wire: exact length and area, sides and corners named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try topo.roundRect(a, 0, 0, 41.5, 30, 4, 10);
    try testing.expect(w.closed());
    try testing.expectEqual(@as(usize, 8), w.edges.len);
    try testing.expectApproxEqAbs(2 * (33.5 + 22) + 2 * std.math.pi * 4, w.length(), 1e-9);
    try testing.expectApproxEqAbs(41.5 * 30 - (4 - std.math.pi) * 16, w.signedArea(), 1e-9);
    try testing.expectEqual(@as(u64, 14), w.edges[1].name.key);
    const sq = try topo.roundRect(a, 0, 0, 2, 2, 0, 0);
    try testing.expectEqual(@as(usize, 4), sq.edges.len);
}

//! Curves as straight pieces, close enough that the difference cannot be
//! seen: what draws a curve on a screen says how far a piece may stray from
//! it (`Within.tol`) and which part of it is in sight (`Within.box`), and
//! no number of pieces is set as a limit (Mnemopyx, 2026-12-30: the error
//! of a flattened curve is limited at the display's resolution). What is
//! out of sight is not refined, so a circle seen from very near costs no
//! more pieces than one seen whole.

const std = @import("std");
const curve = @import("curve.zig");

const Allocator = std.mem.Allocator;
const Box = curve.Box;
const Point = curve.Point;
const Segment = curve.Segment;

pub const Within = struct {
    /// The furthest a piece may stray from its curve.
    tol: f64,
    /// Only what may be in here need be so close: a piece elsewhere is
    /// drawn as its chord, which stays outside too. Null: all of it.
    box: ?Box = null,
};

/// Appends `seg`'s points after its start, its end exactly its own.
pub fn append(a: Allocator, pts: *std.ArrayList(Point), seg: Segment, w: Within) Allocator.Error!void {
    if (seg == .line) return pts.append(a, seg.line[1]);
    const g: Curve = .of(seg);
    if (!(w.tol > 0) or !(g.bend >= 0) or std.math.isInf(g.bend)) return pts.append(a, seg.end());
    // How many even pieces would do for all of it.
    const n = @ceil(@sqrt(g.bend / (8 * w.tol)));
    const all = w.box == null or n <= 64 or inside(seg.bounds(), w.box.?);
    if (all) {
        const k: usize = @max(g.least(), @as(usize, @intFromFloat(@min(n, 1 << 24))));
        for (1..k) |i| try pts.append(a, g.at(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(k))));
    } else try g.halve(a, pts, w.tol, w.box.?, 0, 1, seg.start(), seg.end());
    try pts.append(a, seg.end());
}

/// A run of segments, its start included.
pub fn run(a: Allocator, segs: []const Segment, w: Within) Allocator.Error![]const Point {
    var pts: std.ArrayList(Point) = .empty;
    if (segs.len == 0) return pts.items;
    try pts.append(a, segs[0].start());
    for (segs) |s| try append(a, &pts, s, w);
    return pts.items;
}

/// A closed wire, its first point not repeated at its end.
pub fn ring(a: Allocator, segs: []const Segment, w: Within) Allocator.Error![]const Point {
    var pts: std.ArrayList(Point) = .empty;
    for (segs) |s| try append(a, &pts, s, w);
    return pts.items;
}

/// Even pieces a whole circle of radius `r` needs.
pub fn sides(r: f64, tol: f64) usize {
    if (!(r > 0) or !(tol > 0)) return 8;
    return @max(8, @as(usize, @intFromFloat(@min(1 << 24, @ceil(std.math.pi / @sqrt(2 * tol / r))))));
}

/// A curve by its parameter, 0 to 1, and the most its second derivative
/// comes to: a piece of `h` of its parameter strays at most `bend h² / 8`
/// from its chord.
const Curve = struct {
    what: union(enum) { seg: Segment, arc: curve.Arc },
    bend: f64,

    fn of(s: Segment) Curve {
        return switch (s) {
            .line => .{ .what = .{ .seg = s }, .bend = 0 },
            .arc => |ar| ofArc(ar),
            .quad => |p| .{ .what = .{ .seg = s }, .bend = 2 * second(p[0], p[1], p[2]) },
            .cubic => |p| .{ .what = .{ .seg = s }, .bend = 6 * @max(second(p[0], p[1], p[2]), second(p[1], p[2], p[3])) },
            .conic => |c| if (c.w > 0 and c.w < 1 - 1e-9) blk: {
                // An ellipse's: even in its angle.
                const e = c.ellipse();
                break :blk ofArc(.{ .c = e.centre, .u = e.a, .v = e.b, .from = -e.half, .sweep = 2 * e.half, .ends = .{ c.p[0], c.p[2] } });
            } else blk: {
                // A parabola's or a hyperbola's: its second derivative's
                // bound from its weighted control points, as a quotient.
                const w = @max(c.w, 1);
                const d = @max(dist(c.p[0], c.p[1]), dist(c.p[1], c.p[2]));
                break :blk .{ .what = .{ .seg = s }, .bend = 4 * w * w * (second(c.p[0], c.p[1], c.p[2]) + 2 * (w - 1) * d + 4 * (w - 1) * w * d) };
            },
        };
    }

    fn ofArc(ar: curve.Arc) Curve {
        // The unit circle mapped by [u v]: no faster than the map's
        // largest stretch.
        const s = ar.u.x * ar.u.x + ar.u.y * ar.u.y + ar.v.x * ar.v.x + ar.v.y * ar.v.y;
        const d = ar.u.cross(ar.v);
        const r = @sqrt((s + @sqrt(@max(0, s * s - 4 * d * d))) / 2);
        return .{ .what = .{ .arc = ar }, .bend = r * ar.sweep * ar.sweep };
    }

    fn at(g: Curve, t: f64) Point {
        return switch (g.what) {
            inline else => |x| x.at(t),
        };
    }

    /// Never fewer: a round one keeps its shape when it is a speck.
    fn least(g: Curve) usize {
        return switch (g.what) {
            .seg => 1,
            .arc => |ar| @max(1, @as(usize, @intFromFloat(@ceil(@min(8, @abs(ar.sweep) / (std.math.pi / 4.0) - 1e-9))))),
        };
    }

    /// The points between `t0` and `t1`, halved until each piece is within
    /// `tol` or out of sight.
    fn halve(g: Curve, a: Allocator, pts: *std.ArrayList(Point), tol: f64, box: Box, t0: f64, t1: f64, p0: Point, p1: Point) Allocator.Error!void {
        const h = t1 - t0;
        const err = g.bend * h * h / 8;
        if (err <= tol or h < 1e-14) return;
        // All of it is within `err` of its chord.
        if (@max(p0.x, p1.x) + err < box.x0 or @min(p0.x, p1.x) - err > box.x1 or @max(p0.y, p1.y) + err < box.y0 or @min(p0.y, p1.y) - err > box.y1) return;
        const tm = (t0 + t1) / 2;
        const m = g.at(tm);
        try g.halve(a, pts, tol, box, t0, tm, p0, m);
        try pts.append(a, m);
        try g.halve(a, pts, tol, box, tm, t1, m, p1);
    }
};

fn second(a: Point, b: Point, c: Point) f64 {
    return std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
}

fn dist(a: Point, b: Point) f64 {
    return std.math.hypot(b.x - a.x, b.y - a.y);
}

fn inside(a: Box, b: Box) bool {
    return a.x0 >= b.x0 and a.y0 >= b.y0 and a.x1 <= b.x1 and a.y1 <= b.y1;
}

/// How far `q` is from the polyline `pts`.
fn offLine(pts: []const Point, q: Point) f64 {
    var best = std.math.inf(f64);
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const l2 = dx * dx + dy * dy;
        const t = if (l2 > 0) std.math.clamp(((q.x - a.x) * dx + (q.y - a.y) * dy) / l2, 0, 1) else 0;
        best = @min(best, std.math.hypot(q.x - a.x - t * dx, q.y - a.y - t * dy));
    }
    return best;
}

const samples = [_]Segment{
    .{ .arc = .circle(.{ .x = 3, .y = -2 }, 50, 0.3, 2 * std.math.pi) },
    .{ .arc = .ellipse(.{ .x = 0, .y = 0 }, .{ .x = 40, .y = 10 }, .{ .x = -2, .y = 9 }, 1, -4) },
    .{ .quad = .{ .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 70 }, .{ .x = 60, .y = -10 } } },
    .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 90, .y = 80 }, .{ .x = -40, .y = 80 }, .{ .x = 50, .y = 0 } } },
    .{ .conic = .{ .p = .{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } }, .w = @sqrt(0.5) } },
    .{ .conic = .{ .p = .{ .{ .x = 10, .y = 0 }, .{ .x = 12, .y = 14 }, .{ .x = 0, .y = 10 } }, .w = 1 } },
    .{ .conic = .{ .p = .{ .{ .x = 10, .y = 0 }, .{ .x = 12, .y = 14 }, .{ .x = 0, .y = 10 } }, .w = 3 } },
};

test "a curve's pieces stray no further than asked, whole" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (samples) |s| for ([_]f64{ 1, 0.05, 0.001 }) |tol| {
        const pts = try run(a, &.{s}, .{ .tol = tol });
        try std.testing.expect(pts[0].eql(s.start()) and pts[pts.len - 1].eql(s.end()));
        for (0..701) |i| try std.testing.expect(offLine(pts, s.at(@as(f64, @floatFromInt(i)) / 700)) <= tol * 1.0001);
    };
}

test "seen from very near: as close in sight, with few pieces" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (samples) |s| for ([_]f64{ 0.13, 0.5, 0.77 }) |t| {
        // A view 2000 pixels across, a tenth of a pixel, on a place of it.
        const c = s.at(t);
        for ([_]f64{ 1, 1e-2, 1e-4 }) |half| {
            const tol = half / 10000;
            const box: Box = .{ .x0 = c.x - half, .y0 = c.y - half, .x1 = c.x + half, .y1 = c.y + half };
            const pts = try run(a, &.{s}, .{ .tol = tol, .box = box });
            try std.testing.expect(pts.len < 1500);
            var seen: usize = 0;
            for (0..2001) |i| {
                const q = s.at(t + (@as(f64, @floatFromInt(i)) / 1000 - 1) * half / 200);
                if (q.x < box.x0 or q.x > box.x1 or q.y < box.y0 or q.y > box.y1) continue;
                seen += 1;
                try std.testing.expect(offLine(pts, q) <= tol * 1.001);
            }
            try std.testing.expect(seen > 5);
            // And nothing drawn in sight that is not the curve.
            for (pts) |q| if (q.x > box.x0 and q.x < box.x1 and q.y > box.y0 and q.y < box.y1) {
                try std.testing.expect(std.math.hypot(q.x - c.x, q.y - c.y) < 2 * half);
            };
        }
    };
}

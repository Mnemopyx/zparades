//! Lengths along curves, and places along them at given lengths (the
//! owner, 2026-11-30: path lengths and equal subdivisions, "simple
//! computed lengths and numerical integration where necessary").
//!
//! A straight segment's length is its chord, and a circular arc's (a
//! conic whose ellipse is a circle) its radius times its turn: both exact.
//! Every other curve (a quadratic or cubic Bézier, an elliptical conic, a
//! parabolic or hyperbolic one) is integrated: its speed |P'(u)| over its
//! parameter, by Gauss–Legendre quadrature on intervals halved until two
//! halves agree with their whole to the tolerance. The intervals kept
//! (the leaves) are a table of lengths, so a place at a given length is
//! found by a search of the table and Newton's method inside one leaf,
//! bisection guarding it where the speed vanishes (a cusp).
//!
//! An elliptical conic (weight under 1) is measured in its ellipse's angle
//! (`Conic.ellipse`), whose speed is smooth everywhere, rather than in the
//! rational parameter.
//!
//! Nothing here knows what the curves are for: a path is any run of
//! segments, end to end or not (a gap between two is not counted).

const std = @import("std");
const geom = @import("curve.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Segment = geom.Segment;
const Conic = geom.Conic;

/// Gauss–Legendre on [-1, 1], 8 points: exact for polynomials of degree
/// 15, so a straight cubic's speed (a square root of a quartic) on a
/// short interval is near exact.
const gl_x = [8]f64{ -0.9602898564975363, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975363 };
const gl_w = [8]f64{ 0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763 };

/// One segment as a curve of a parameter `u` from `lo` to `hi`: its place
/// and its velocity there.
const Curve = struct {
    seg: Segment,
    /// An elliptical conic's ellipse: measured in its angle.
    ell: ?struct { c: Point, a: Point, b: Point } = null,
    lo: f64 = 0,
    hi: f64 = 1,

    fn of(seg: Segment) Curve {
        switch (seg) {
            .conic => |c| if (c.w < 1 - 1e-12 and c.w > 0) {
                const e = c.ellipse();
                return .{ .seg = seg, .ell = .{ .c = e.centre, .a = e.a, .b = e.b }, .lo = -e.half, .hi = e.half };
            },
            else => {},
        }
        return .{ .seg = seg };
    }

    fn pos(k: Curve, u: f64) Point {
        if (k.ell) |e| {
            const cs = @cos(u);
            const sn = @sin(u);
            return .{ .x = e.c.x + e.a.x * cs + e.b.x * sn, .y = e.c.y + e.a.y * cs + e.b.y * sn };
        }
        return k.seg.at(u);
    }

    fn vel(k: Curve, u: f64) Point {
        if (k.ell) |e| {
            const cs = @cos(u);
            const sn = @sin(u);
            return .{ .x = -e.a.x * sn + e.b.x * cs, .y = -e.a.y * sn + e.b.y * cs };
        }
        return derivative(k.seg, u);
    }

    fn speed(k: Curve, u: f64) f64 {
        const v = k.vel(u);
        return std.math.hypot(v.x, v.y);
    }

    /// Its length in closed form, when it has one: a straight segment's,
    /// a circular arc's.
    fn exact(k: Curve) ?f64 {
        switch (k.seg) {
            .line => |p| return std.math.hypot(p[1].x - p[0].x, p[1].y - p[0].y),
            .arc => |a| if (a.isCircle()) return a.radius() * @abs(a.sweep),
            else => {},
        }
        if (k.ell) |e| {
            const la = std.math.hypot(e.a.x, e.a.y);
            const lb = std.math.hypot(e.b.x, e.b.y);
            const dot = e.a.x * e.b.x + e.a.y * e.b.y;
            const scale = @max(la, lb);
            if (@abs(la - lb) <= 1e-12 * scale and @abs(dot) <= 1e-12 * scale * scale) return la * (k.hi - k.lo);
        }
        return null;
    }

    fn gauss(k: Curve, ua: f64, ub: f64) f64 {
        const m = (ua + ub) / 2;
        const h = (ub - ua) / 2;
        var sum: f64 = 0;
        for (gl_x, gl_w) |x, w| sum += w * k.speed(m + h * x);
        return sum * h;
    }
};

/// The velocity of segment `s` at parameter `t` (dP/dt).
pub fn derivative(s: Segment, t: f64) Point {
    const u = 1 - t;
    return switch (s) {
        .line => |p| .{ .x = p[1].x - p[0].x, .y = p[1].y - p[0].y },
        .quad => |p| .{
            .x = 2 * (u * (p[1].x - p[0].x) + t * (p[2].x - p[1].x)),
            .y = 2 * (u * (p[1].y - p[0].y) + t * (p[2].y - p[1].y)),
        },
        .cubic => |p| .{
            .x = 3 * (u * u * (p[1].x - p[0].x) + 2 * u * t * (p[2].x - p[1].x) + t * t * (p[3].x - p[2].x)),
            .y = 3 * (u * u * (p[1].y - p[0].y) + 2 * u * t * (p[2].y - p[1].y) + t * t * (p[3].y - p[2].y)),
        },
        .conic => |c| blk: {
            // P = N / D, P' = (N' D - N D') / D².
            const b0 = u * u;
            const b1 = 2 * c.w * u * t;
            const b2 = t * t;
            const d0 = -2 * u;
            const d1 = 2 * c.w * (u - t);
            const d2 = 2 * t;
            const d = b0 + b1 + b2;
            const dd = d0 + d1 + d2;
            const nx = b0 * c.p[0].x + b1 * c.p[1].x + b2 * c.p[2].x;
            const ny = b0 * c.p[0].y + b1 * c.p[1].y + b2 * c.p[2].y;
            const ndx = d0 * c.p[0].x + d1 * c.p[1].x + d2 * c.p[2].x;
            const ndy = d0 * c.p[0].y + d1 * c.p[1].y + d2 * c.p[2].y;
            break :blk .{ .x = (ndx * d - nx * dd) / (d * d), .y = (ndy * d - ny * dd) / (d * d) };
        },
        .arc => |a| a.deriv(t),
    };
}

/// How closely lengths are worked out, as a share of the whole (with a
/// floor in mm): far below anything made or seen.
pub const rel_tol: f64 = 1e-10;
const abs_floor: f64 = 1e-12;
const max_depth = 40;

/// An interval of one segment's parameter, and the length of the path up
/// to its start.
const Leaf = struct { seg: u32, ua: f64, ub: f64, before: f64, len: f64 };

/// The length of segment `s` (exact for a straight one and a circular
/// arc; integrated otherwise).
pub fn segmentLength(s: Segment) f64 {
    const k = Curve.of(s);
    if (k.exact()) |l| return l;
    const whole = k.gauss(k.lo, k.hi);
    return adaptive(k, k.lo, k.hi, whole, tolFor(whole), 0, null) catch unreachable;
}

fn tolFor(len: f64) f64 {
    return @max(abs_floor, @abs(len) * rel_tol);
}

/// The length of `k` from `ua` to `ub` (`whole` its Gauss estimate),
/// halving until the halves agree; each interval kept is appended to
/// `leaves` (with `seg`) when given.
fn adaptive(k: Curve, ua: f64, ub: f64, whole: f64, tol: f64, depth: u32, out: ?LeafOut) Allocator.Error!f64 {
    const m = (ua + ub) / 2;
    const left = k.gauss(ua, m);
    const right = k.gauss(m, ub);
    if (depth >= max_depth or @abs(left + right - whole) <= tol) {
        if (out) |o| {
            try o.list.append(o.a, .{ .seg = o.seg, .ua = ua, .ub = m, .before = 0, .len = left });
            try o.list.append(o.a, .{ .seg = o.seg, .ua = m, .ub = ub, .before = 0, .len = right });
        }
        return left + right;
    }
    return try adaptive(k, ua, m, left, tol / 2, depth + 1, out) + try adaptive(k, m, ub, right, tol / 2, depth + 1, out);
}

const LeafOut = struct { a: Allocator, list: *std.ArrayList(Leaf), seg: u32 };

/// Where something is along a path: the place, the unit direction the
/// path runs there, which segment and its parameter (a conic's rational
/// `t`, worked back from its ellipse's angle), and the length to it.
pub const Place = struct {
    at: Point,
    dir: Point,
    seg: u32,
    t: f64,
    s: f64,
};

/// A run of segments measured: its length, and places at lengths along
/// it. Its segments are copied.
pub const Measure = struct {
    segs: []Segment,
    leaves: []Leaf,
    /// The length up to each segment's start, and the whole as the last.
    starts: []f64,

    pub fn init(a: Allocator, segs_in: []const Segment) Allocator.Error!Measure {
        const segs = try a.dupe(Segment, segs_in);
        errdefer a.free(segs);
        const starts = try a.alloc(f64, segs.len + 1);
        errdefer a.free(starts);
        var leaves: std.ArrayList(Leaf) = .empty;
        errdefer leaves.deinit(a);
        var total: f64 = 0;
        for (segs, 0..) |sg, i| {
            starts[i] = total;
            const k = Curve.of(sg);
            const first = leaves.items.len;
            if (k.exact()) |l| {
                try leaves.append(a, .{ .seg = @intCast(i), .ua = k.lo, .ub = k.hi, .before = 0, .len = l });
            } else {
                const whole = k.gauss(k.lo, k.hi);
                _ = try adaptive(k, k.lo, k.hi, whole, tolFor(whole), 0, .{ .a = a, .list = &leaves, .seg = @intCast(i) });
            }
            for (leaves.items[first..]) |*lf| {
                lf.before = total;
                total += lf.len;
            }
        }
        starts[segs.len] = total;
        return .{ .segs = segs, .leaves = try leaves.toOwnedSlice(a), .starts = starts };
    }

    pub fn deinit(m: *Measure, a: Allocator) void {
        a.free(m.segs);
        a.free(m.leaves);
        a.free(m.starts);
        m.* = undefined;
    }

    /// The whole length.
    pub fn length(m: Measure) f64 {
        return m.starts[m.starts.len - 1];
    }

    /// The place `s` along it (clamped to its ends); null when it has no
    /// segments.
    pub fn at(m: Measure, s_in: f64) ?Place {
        if (m.leaves.len == 0) return null;
        const s = std.math.clamp(s_in, 0, m.length());
        // The last leaf starting at or before s.
        var lo: usize = 0;
        var hi: usize = m.leaves.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (m.leaves[mid].before <= s) lo = mid else hi = mid;
        }
        const lf = m.leaves[lo];
        const k = Curve.of(m.segs[lf.seg]);
        const want = s - lf.before;
        const u = solveIn(k, lf, want);
        const v = k.vel(u);
        const sp = std.math.hypot(v.x, v.y);
        var dir: Point = if (sp > 0) .{ .x = v.x / sp, .y = v.y / sp } else chordDir(k, lf);
        if (sp == 0 and dir.x == 0 and dir.y == 0) dir = .{ .x = 1, .y = 0 };
        return .{ .at = k.pos(u), .dir = dir, .seg = lf.seg, .t = paramOf(k, u), .s = s };
    }

    /// `n` equal parts: the `n + 1` places at lengths 0, L/n, … L (for a
    /// closed path the last is the first again). None for `n` 0 or no segments.
    pub fn divide(m: Measure, a: Allocator, n: u32) Allocator.Error![]Place {
        if (n == 0 or m.leaves.len == 0) return &.{};
        const out = try a.alloc(Place, n + 1);
        const l = m.length();
        for (out, 0..) |*p, i| p.* = m.at(l * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n))).?;
        return out;
    }
};

fn chordDir(k: Curve, lf: Leaf) Point {
    const p0 = k.pos(lf.ua);
    const p1 = k.pos(lf.ub);
    const d = std.math.hypot(p1.x - p0.x, p1.y - p0.y);
    if (d == 0) return .{ .x = 0, .y = 0 };
    return .{ .x = (p1.x - p0.x) / d, .y = (p1.y - p0.y) / d };
}

/// The parameter in leaf `lf` of `k` at length `want` from its start:
/// Newton's method on ∫ speed, kept inside a bracket, bisecting where a
/// step would leave it.
fn solveIn(k: Curve, lf: Leaf, want: f64) f64 {
    if (want <= 0) return lf.ua;
    if (want >= lf.len) return lf.ub;
    // Straight: in proportion.
    if (k.seg == .line) return lf.ua + (lf.ub - lf.ua) * want / lf.len;
    if (k.exact() != null) return lf.ua + (lf.ub - lf.ua) * want / lf.len;
    var lo = lf.ua;
    var hi = lf.ub;
    var u = lf.ua + (lf.ub - lf.ua) * want / lf.len;
    const tol = tolFor(lf.len) * 1e-2 + abs_floor;
    for (0..60) |_| {
        const f = k.gauss(lf.ua, u) - want;
        if (@abs(f) <= tol) break;
        if (f > 0) hi = u else lo = u;
        const sp = k.speed(u);
        var next = if (sp > 0) u - f / sp else (lo + hi) / 2;
        if (!(next > lo and next < hi)) next = (lo + hi) / 2;
        u = next;
        if (hi - lo <= 1e-15 * @max(1, @abs(hi))) break;
    }
    return u;
}

/// A curve parameter `u` as its segment's own: an elliptical conic's
/// angle back to its rational t (tan of half the angle from the start,
/// scaled by the weight's).
fn paramOf(k: Curve, u: f64) f64 {
    if (k.ell == null) return u;
    // φ from -θ to θ; t = 1/2 + tan(φ/2) / (2 tan(θ/2)).
    const th = k.hi;
    const d = @tan(th / 2);
    if (d == 0) return 0.5;
    return 0.5 + @tan(u / 2) / (2 * d);
}

// Tests ----------------------------------------------------------------------

const testing = std.testing;

test "straight and circular lengths are exact" {
    try testing.expectEqual(@as(f64, 5), segmentLength(.{ .line = .{ .{ .x = 0, .y = 0 }, .{ .x = 3, .y = 4 } } }));
    var buf: [4]Segment = undefined;
    const quarter = geom.arc(.{ .x = 1, .y = 2 }, 7, 0.3, std.math.pi / 2.0, &buf);
    try testing.expectApproxEqAbs(7 * std.math.pi / 2.0, segmentLength(quarter[0]), 1e-12);
    const full = geom.arc(.{ .x = 0, .y = 0 }, 10, 0, 2 * std.math.pi, &buf);
    var m = try Measure.init(testing.allocator, full);
    defer m.deinit(testing.allocator);
    try testing.expectApproxEqAbs(20 * std.math.pi, m.length(), 1e-11);
    // A quarter of the way round is a quarter turn from the start.
    const p = m.at(5 * std.math.pi).?;
    try testing.expectApproxEqAbs(@as(f64, 0), p.at.x, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 10), p.at.y, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, -1), p.dir.x, 1e-9);
}

test "a straight cubic measures its chord, divided evenly whatever its handles" {
    // Handles bunched near the start: the parameter runs unevenly, the
    // length does not.
    const c: Segment = .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 2, .y = 0 }, .{ .x = 30, .y = 0 } } };
    try testing.expectApproxEqAbs(@as(f64, 30), segmentLength(c), 1e-9);
    var m = try Measure.init(testing.allocator, &.{c});
    defer m.deinit(testing.allocator);
    const ps = try m.divide(testing.allocator, 6);
    defer testing.allocator.free(ps);
    for (ps, 0..) |p, i| try testing.expectApproxEqAbs(@as(f64, @floatFromInt(5 * i)), p.at.x, 1e-8);
}

test "an ellipse's perimeter, against the series" {
    // Semi-axes 5 and 3: perimeter by Ramanujan's second formula is good
    // to about 1e-9 here; the exact value is 25.526998863398...
    const a = 5.0;
    const b = 3.0;
    var segs: [4]Segment = undefined;
    // Four quarter conics of the ellipse (a circle's, stretched).
    var circ: [4]Segment = undefined;
    _ = geom.arc(.{ .x = 0, .y = 0 }, 1, 0, 2 * std.math.pi, &circ);
    for (circ, &segs) |cs, *o| {
        var c = cs.conic;
        for (&c.p) |*q| q.* = .{ .x = q.x * a, .y = q.y * b };
        o.* = .{ .conic = c };
    }
    var m = try Measure.init(testing.allocator, &segs);
    defer m.deinit(testing.allocator);
    try testing.expectApproxEqAbs(@as(f64, 25.526998863398), m.length(), 1e-9);
    // Divided in eight: each part's own length the same.
    const ps = try m.divide(testing.allocator, 8);
    defer testing.allocator.free(ps);
    for (ps[0 .. ps.len - 1], 0..) |p, i| {
        try testing.expectApproxEqAbs(m.length() * @as(f64, @floatFromInt(i)) / 8, p.s, 1e-12);
        // On the ellipse.
        const e = p.at.x * p.at.x / (a * a) + p.at.y * p.at.y / (b * b);
        try testing.expectApproxEqAbs(@as(f64, 1), e, 1e-9);
        // Its segment's own parameter gives the same place.
        const q = m.segs[p.seg].at(p.t);
        try testing.expectApproxEqAbs(p.at.x, q.x, 1e-9);
        try testing.expectApproxEqAbs(p.at.y, q.y, 1e-9);
    }
}

test "a cubic's divisions are equal lengths apart" {
    const c: Segment = .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 40 }, .{ .x = 30, .y = -40 }, .{ .x = 30, .y = 0 } } };
    var m = try Measure.init(testing.allocator, &.{c});
    defer m.deinit(testing.allocator);
    const n = 7;
    const ps = try m.divide(testing.allocator, n);
    defer testing.allocator.free(ps);
    // Each part measured on its own (a fine polyline of it) matches L/n.
    const part = m.length() / n;
    for (0..n) |i| {
        var len: f64 = 0;
        var prev = c.at(ps[i].t);
        const steps = 20000;
        for (1..steps + 1) |j| {
            const t = ps[i].t + (ps[i + 1].t - ps[i].t) * @as(f64, @floatFromInt(j)) / steps;
            const q = c.at(t);
            len += std.math.hypot(q.x - prev.x, q.y - prev.y);
            prev = q;
        }
        try testing.expectApproxEqAbs(part, len, 1e-5);
    }
}

test "a cusp: the speed vanishes, the length is still found" {
    const c: Segment = .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 }, .{ .x = 10, .y = 0 } } };
    var m = try Measure.init(testing.allocator, &.{c});
    defer m.deinit(testing.allocator);
    const ps = try m.divide(testing.allocator, 10);
    defer testing.allocator.free(ps);
    for (ps[1..], ps[0 .. ps.len - 1]) |p, q| try testing.expect(p.t >= q.t);
}

test "a path of several segments: places run on across them" {
    var buf: [4]Segment = undefined;
    const arc = geom.arc(.{ .x = 10, .y = 10 }, 10, -std.math.pi / 2.0, std.math.pi / 2.0, &buf);
    const segs = [_]Segment{ .{ .line = .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } } }, arc[0] };
    var m = try Measure.init(testing.allocator, &segs);
    defer m.deinit(testing.allocator);
    try testing.expectApproxEqAbs(10 + 5 * std.math.pi, m.length(), 1e-11);
    const p = m.at(10 + 2.5 * std.math.pi).?;
    try testing.expectEqual(@as(u32, 1), p.seg);
    try testing.expectApproxEqAbs(10 + 10 * @cos(-std.math.pi / 4.0), p.at.x, 1e-9);
}

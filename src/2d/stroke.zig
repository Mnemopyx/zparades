//! Strokes: the area a pen of a given width covers along a path, as an
//! outline (a stroke font's centreline turned into an outline font's ink).
//!
//! A path comes as polylines (curves flattened to the drawing tolerance
//! first), each open or closed. Every piece of the stroke is a polygon
//! wound counter-clockwise: a rectangle along each segment, a join at each
//! corner on its outer side (miter, within the miter limit, else bevel;
//! round; bevel), and a cap at each open end (butt adds nothing; square a
//! half-width square; round a half disc). The pieces are merged into simple
//! loops by the nonzero rule (`fill.nonzero`), so overlaps where a path
//! crosses itself or turns sharply are one region. Round parts are polygons
//! within the tolerance of the true circle, their vertices on it.
//!
//! `strokePaths` keeps curves (the owner, 2026-12-04): a path of segments
//! stroked as curves, never polylines. A line's sides are lines; a circular
//! arc's are the concentric arcs (exact conics); round joins and caps are
//! circles (four exact conics). A Bézier's (or an elliptic arc's) sides,
//! which are no Bézier, are cubics fitted to points a half width along its
//! normals, cut in two where the fit strays past the tolerance. The pieces
//! are merged by the exact-curve booleans (`boolean.combine`), so the
//! stroke's outline is curves: lines, arcs and cubics.

const std = @import("std");
const root = @import("curve.zig");
const fill = @import("fill.zig");
const boolean = root.boolean;
const arclength = root.arclength;

const Allocator = std.mem.Allocator;
const Point = root.Point;
const Region = root.Region;
const Wire = root.Wire;
const Segment = root.Segment;
const Conic = root.Conic;

pub const Cap = enum { butt, round, square };
pub const Join = enum { miter, round, bevel };

pub const Style = struct {
    width: f64,
    cap: Cap = .butt,
    join: Join = .miter,
    /// The longest a miter may be, as a multiple of the width (SVG's
    /// stroke-miterlimit); past it the corner is bevelled.
    miter_limit: f64 = 4,
};

/// A polyline of a path: its points, and whether its end joins its start.
pub const Polyline = struct {
    pts: []const Point,
    closed: bool = false,
};

/// Polyline `line` cut into its dashes (`pattern`: lengths on and off in
/// turn, mm; an odd count repeats twice over; `offset` into it where the
/// line starts), each an open polyline appended to `out`. A dash of length
/// 0 is a point's worth of line (a dot, under a round or square cap). A
/// pattern with no length at all leaves the line whole.
pub fn dashed(a: Allocator, line: Polyline, pattern: []const f64, offset: f64, out: *std.ArrayList(Polyline)) Allocator.Error!void {
    var period: f64 = 0;
    for (pattern) |d| period += @max(0, d);
    const reps: usize = if (pattern.len % 2 == 1) 2 else 1;
    period *= @floatFromInt(reps);
    if (!(period > 0) or line.pts.len < 2) return out.append(a, line);
    const n = pattern.len * reps;
    // The points round, a closed line's first again at its end.
    var pts: std.ArrayList(Point) = .empty;
    try pts.appendSlice(a, line.pts);
    if (line.closed) try pts.append(a, line.pts[0]);
    // Where in the pattern the line starts.
    var k: usize = 0;
    var left = @mod(offset, period);
    while (left > 0) {
        const d = @max(0, pattern[k % pattern.len]);
        if (left < d) break;
        left -= d;
        k = (k + 1) % n;
    }
    var remain = @max(0, pattern[k % pattern.len]) - left;
    var on = k % 2 == 0;
    var cur: std.ArrayList(Point) = .empty;
    if (on) try cur.append(a, pts.items[0]);
    const dot = 1e-4;
    for (pts.items[0 .. pts.items.len - 1], pts.items[1..]) |p, q| {
        const len = std.math.hypot(q.x - p.x, q.y - p.y);
        if (!(len > 0)) continue;
        var t: f64 = 0;
        while (len - t > remain) {
            t += remain;
            const at: Point = .{ .x = p.x + (q.x - p.x) * t / len, .y = p.y + (q.y - p.y) * t / len };
            if (on) {
                try cur.append(a, at);
                if (cur.items.len == 1 or (cur.items.len == 2 and cur.items[0].x == at.x and cur.items[0].y == at.y)) {
                    // A dot: a point's worth of line along the path.
                    cur.items.len = 1;
                    try cur.append(a, .{ .x = at.x + (q.x - p.x) * dot / len, .y = at.y + (q.y - p.y) * dot / len });
                }
                try out.append(a, .{ .pts = try cur.toOwnedSlice(a) });
            } else {
                cur.clearRetainingCapacity();
                try cur.append(a, at);
            }
            on = !on;
            k = (k + 1) % n;
            remain = @max(0, pattern[k % pattern.len]);
        }
        remain -= len - t;
        if (on) try cur.append(a, q);
    }
    if (on and cur.items.len >= 2) try out.append(a, .{ .pts = try cur.toOwnedSlice(a) });
}

test "dashes: a 10 mm line in 2 on, 1 off is four dashes and a short one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(Polyline) = .empty;
    try dashed(a, .{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 0 }, .{ .x = 10, .y = 0 } } }, &.{ 2, 1 }, 0, &out);
    try std.testing.expectEqual(4, out.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 9), out.items[3].pts[0].x, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10), out.items[3].pts[out.items[3].pts.len - 1].x, 1e-9);
    // The second dash runs through the corner point at 4.
    try std.testing.expectEqual(3, out.items[1].pts.len);
    // Dots: 0 on, 1 off.
    out.clearRetainingCapacity();
    try dashed(a, .{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 3.5, .y = 0 } } }, &.{ 0, 1 }, 0, &out);
    try std.testing.expectEqual(4, out.items.len);
}

/// The stroke of `lines` in `style` as an outline of simple loops (outer
/// counter-clockwise, holes clockwise), round parts within `tol`.
pub fn stroke(a: Allocator, lines: []const Polyline, style: Style, tol: f64) Allocator.Error!Region {
    if (!(style.width > 0)) return Region.blank;
    var scratch: std.heap.ArenaAllocator = .init(a);
    defer scratch.deinit();
    const s = scratch.allocator();
    var polys: std.ArrayList([]const Point) = .empty;
    for (lines) |l| try pieces(s, &polys, l, style, tol);
    if (polys.items.len == 0) return Region.blank;
    const region = try fill.nonzero(s, polys.items, tol * 1e-3);
    return loopsOutline(a, region.loops);
}

/// Loops of points as an outline of line segments.
pub fn loopsOutline(a: Allocator, loops: []const []const Point) Allocator.Error!Region {
    var contours: std.ArrayList(Wire) = .empty;
    for (loops) |loop| {
        if (loop.len < 3) continue;
        const segs = try a.alloc(Segment, loop.len);
        for (segs, 0..) |*sg, i| sg.* = .{ .line = .{ loop[i], loop[(i + 1) % loop.len] } };
        try contours.append(a, .{ .segments = segs });
    }
    return .{ .wires = contours.items };
}

/// The stroke's pieces for one polyline, each counter-clockwise.
fn pieces(a: Allocator, out: *std.ArrayList([]const Point), l: Polyline, style: Style, tol: f64) Allocator.Error!void {
    const h = style.width / 2;
    // Repeated points dropped (a zero-length segment has no direction).
    var pts: std.ArrayList(Point) = .empty;
    for (l.pts) |p| {
        if (pts.items.len > 0 and near(pts.items[pts.items.len - 1], p, tol * 1e-3)) continue;
        try pts.append(a, p);
    }
    var closed = l.closed;
    while (closed and pts.items.len > 1 and near(pts.items[0], pts.items[pts.items.len - 1], tol * 1e-3)) _ = pts.pop();
    const p = pts.items;
    if (p.len == 0) return;
    if (p.len == 1) {
        // A dot: only a round or square cap shows it.
        switch (style.cap) {
            .butt => {},
            .round => try out.append(a, try disc(a, p[0], h, tol)),
            .square => try out.append(a, try ccw(a, &.{ .{ .x = p[0].x - h, .y = p[0].y - h }, .{ .x = p[0].x + h, .y = p[0].y - h }, .{ .x = p[0].x + h, .y = p[0].y + h }, .{ .x = p[0].x - h, .y = p[0].y + h } })),
        }
        return;
    }
    if (p.len == 2) closed = false;
    const n = p.len;
    const edges = if (closed) n else n - 1;
    for (0..edges) |i| {
        const a0 = p[i];
        const a1 = p[(i + 1) % n];
        const nn = normal(a0, a1);
        try out.append(a, try ccw(a, &.{ add(a0, nn, h), add(a1, nn, h), add(a1, nn, -h), add(a0, nn, -h) }));
    }
    // Joins: at every corner of a closed line, the inner corners of an
    // open one.
    const first: usize = if (closed) 0 else 1;
    const last: usize = if (closed) n else n - 1;
    for (first..last) |i| {
        const prev = p[(i + n - 1) % n];
        const v = p[i];
        const next = p[(i + 1) % n];
        try join(a, out, prev, v, next, h, style, tol);
    }
    if (!closed) {
        try cap(a, out, p[1], p[0], h, style.cap, tol);
        try cap(a, out, p[n - 2], p[n - 1], h, style.cap, tol);
    }
}

fn join(a: Allocator, out: *std.ArrayList([]const Point), prev: Point, v: Point, next: Point, h: f64, style: Style, tol: f64) Allocator.Error!void {
    const n0 = normal(prev, v);
    const n1 = normal(v, next);
    const turn = (Point{ .x = v.x - prev.x, .y = v.y - prev.y }).cross(.{ .x = next.x - v.x, .y = next.y - v.y });
    if (@abs(turn) < 1e-15 and n0.x * n1.x + n0.y * n1.y > 0) return; // straight on
    if (style.join == .round) {
        try out.append(a, try disc(a, v, h, tol));
        return;
    }
    // The outer side: right of travel for a left turn, left for a right.
    const side: f64 = if (turn > 0) -1 else 1;
    const pa = add(v, n0, side * h);
    const pb = add(v, n1, side * h);
    if (style.join == .miter) {
        // The miter's tip: where the two offset edges meet.
        const cos_t = std.math.clamp(n0.x * n1.x + n0.y * n1.y, -1, 1);
        const half = @sqrt((1 + cos_t) / 2); // cos of half the turn
        if (half > 1e-9 and 1 / half <= style.miter_limit) {
            const mx = n0.x + n1.x;
            const my = n0.y + n1.y;
            const ml = @sqrt(mx * mx + my * my);
            const tip: Point = .{ .x = v.x + side * h / half * mx / ml, .y = v.y + side * h / half * my / ml };
            try out.append(a, try ccw(a, &.{ v, pa, tip, pb }));
            return;
        }
    }
    try out.append(a, try ccw(a, &.{ v, pa, pb }));
}

fn cap(a: Allocator, out: *std.ArrayList([]const Point), from: Point, end: Point, h: f64, kind: Cap, tol: f64) Allocator.Error!void {
    switch (kind) {
        .butt => {},
        .round => try out.append(a, try disc(a, end, h, tol)),
        .square => {
            const nn = normal(from, end);
            const d: Point = .{ .x = nn.y * h, .y = -nn.x * h }; // along, outward
            const e2: Point = .{ .x = end.x + d.x, .y = end.y + d.y };
            try out.append(a, try ccw(a, &.{ add(end, nn, h), add(e2, nn, h), add(e2, nn, -h), add(end, nn, -h) }));
        },
    }
}

/// A disc of radius `r` about `c` as a polygon whose sides stray no more
/// than `tol` inside the circle.
fn disc(a: Allocator, c: Point, r: f64, tol: f64) Allocator.Error![]const Point {
    const step = 2 * std.math.acos(@max(0, 1 - @min(tol, r) / r));
    const k: usize = @max(8, @min(720, @as(usize, @intFromFloat(@ceil(2 * std.math.pi / @max(step, 1e-6))))));
    const pts = try a.alloc(Point, k);
    for (pts, 0..) |*q, i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(k));
        q.* = .{ .x = c.x + r * @cos(t), .y = c.y + r * @sin(t) };
    }
    return pts;
}

/// The unit normal to the left of travel from `p` to `q`.
fn normal(p: Point, q: Point) Point {
    const dx = q.x - p.x;
    const dy = q.y - p.y;
    const l = @sqrt(dx * dx + dy * dy);
    return .{ .x = -dy / l, .y = dx / l };
}

fn add(p: Point, d: Point, s: f64) Point {
    return .{ .x = p.x + d.x * s, .y = p.y + d.y * s };
}

fn near(p: Point, q: Point, eps: f64) bool {
    return @abs(p.x - q.x) <= eps and @abs(p.y - q.y) <= eps;
}

/// `pts` copied, wound counter-clockwise.
fn ccw(a: Allocator, pts: []const Point) Allocator.Error![]const Point {
    var s: f64 = 0;
    for (pts, 0..) |p, i| s += p.cross(pts[(i + 1) % pts.len]);
    const out = try a.alloc(Point, pts.len);
    if (s >= 0) @memcpy(out, pts) else for (pts, 0..) |p, i| {
        out[pts.len - 1 - i] = p;
    }
    return out;
}

fn area(o: Region) f64 {
    var s: f64 = 0;
    for (o.wires) |c| s += c.signedArea();
    return s;
}

test "a straight stroke with butt caps is its rectangle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = try stroke(a, &.{.{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } } }}, .{ .width = 2 }, 1e-3);
    try std.testing.expectApproxEqAbs(20, area(o), 1e-9);
    const b = o.bounds();
    try std.testing.expectApproxEqAbs(-1, b.y0, 1e-12);
    try std.testing.expectApproxEqAbs(10, b.x1, 1e-12);
}

test "caps: square adds a half width at each end, round a half disc" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const line: []const Polyline = &.{.{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } } }};
    const sq = try stroke(a, line, .{ .width = 2, .cap = .square }, 1e-3);
    try std.testing.expectApproxEqAbs(24, area(sq), 1e-9);
    const rd = try stroke(a, line, .{ .width = 2, .cap = .round }, 1e-4);
    try std.testing.expectApproxEqAbs(20 + std.math.pi, area(rd), 1e-3);
}

test "an L with a miter joint fills its corner square; bevel cuts it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l: []const Polyline = &.{.{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 } } }};
    const mi = try stroke(a, l, .{ .width = 2 }, 1e-3);
    // Two 10 × 2 bands overlapping in a 1 × 1 square, plus the corner's
    // missing 1 × 1 square: 40 - 1 + 1.
    try std.testing.expectApproxEqAbs(40, area(mi), 1e-9);
    const bv = try stroke(a, l, .{ .width = 2, .join = .bevel }, 1e-3);
    try std.testing.expectApproxEqAbs(39.5, area(bv), 1e-9);
}

test "a closed square stroked is a frame with a hole" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sq: []const Polyline = &.{.{ .pts = &.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } }, .closed = true }};
    const o = try stroke(a, sq, .{ .width = 2 }, 1e-3);
    try std.testing.expectEqual(2, o.wires.len);
    try std.testing.expectApproxEqAbs(12 * 12 - 8 * 8, area(o), 1e-9);
}

// Curves kept ---------------------------------------------------------------

/// A path of segments, each starting where the one before ends.
pub const Path = struct {
    segments: []const Segment,
    closed: bool = false,
};

/// The stroke of `paths` in `style`, its curves kept (see the file's
/// header): an outline of lines, arcs and cubics within `tol` of the true
/// stroke. Where the curve-exact way meets a case it does not take (a
/// curve bending tighter than the half width on its inner side, or pieces
/// the booleans cannot join), the paths are flattened and stroked as
/// polylines instead.
pub fn strokePaths(a: Allocator, paths: []const Path, style: Style, tol: f64) Allocator.Error!Region {
    if (!(style.width > 0)) return Region.blank;
    var scratch: std.heap.ArenaAllocator = .init(a);
    defer scratch.deinit();
    const s = scratch.allocator();
    var parts: std.ArrayList(Region) = .empty;
    const exact = blk: {
        for (paths) |pth| if (!try pathParts(s, &parts, pth, style, tol)) break :blk false;
        break :blk true;
    };
    if (exact) {
        if (parts.items.len == 0) return Region.blank;
        const R = struct {
            fn inside(_: *const anyopaque, in: []const bool) bool {
                for (in) |x| if (x) return true;
                return false;
            }
        };
        // All the paths' contours one outline, filled nonzero.
        var cs: std.ArrayList(Wire) = .empty;
        for (parts.items) |o| try cs.appendSlice(s, o.wires);
        const whole: Region = .{ .wires = cs.items };
        if (boolean.combineNonzero(a, &.{whole}, .{ .ctx = undefined, .inside = R.inside })) |o| {
            return o;
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        }
    }
    // As polylines.
    var lines: std.ArrayList(Polyline) = .empty;
    for (paths) |pth| try lines.append(s, .{ .pts = try flattenSegs(s, pth.segments, tol), .closed = pth.closed });
    return stroke(a, lines.items, style, tol);
}

/// `pth` cut into its dashes (as `dashed`, along the curves), each a path
/// of its own appended to `out`, its pieces exact sub-curves.
pub fn dashedPath(a: Allocator, pth: Path, pattern: []const f64, offset: f64, out: *std.ArrayList(Path)) Allocator.Error!void {
    var period: f64 = 0;
    for (pattern) |d| period += @max(0, d);
    const reps: usize = if (pattern.len % 2 == 1) 2 else 1;
    period *= @floatFromInt(reps);
    var segs: std.ArrayList(Segment) = .empty;
    try segs.appendSlice(a, pth.segments);
    if (pth.closed and segs.items.len > 0 and !segs.items[0].start().eql(segs.items[segs.items.len - 1].end()))
        try segs.append(a, .{ .line = .{ segs.items[segs.items.len - 1].end(), segs.items[0].start() } });
    if (!(period > 0) or segs.items.len == 0) return out.append(a, pth);
    var m = try arclength.Measure.init(a, segs.items);
    defer m.deinit(a);
    const total = m.length();
    const n = pattern.len * reps;
    var k: usize = 0;
    var pos: f64 = -@mod(offset, period);
    var on = true;
    while (pos < total) {
        const d = @max(0, pattern[k % pattern.len]);
        const end_ = pos + d;
        if (on and end_ >= 0) {
            const s0 = @max(0, pos);
            const s1 = @min(total, if (d > 0) end_ else s0 + 1e-4);
            if (s1 >= s0) try out.append(a, .{ .segments = try between(a, m, segs.items, s0, s1) });
        }
        pos = end_;
        on = !on;
        k = (k + 1) % n;
    }
}

/// The run of `segs` from length `s0` to `s1` along it, exact.
fn between(a: Allocator, m: arclength.Measure, segs: []const Segment, s0: f64, s1: f64) Allocator.Error![]const Segment {
    const p0 = m.at(s0).?;
    const p1 = m.at(s1).?;
    var list: std.ArrayList(Segment) = .empty;
    var i: usize = p0.seg;
    while (i <= p1.seg) : (i += 1) {
        const t0 = if (i == p0.seg) p0.t else 0;
        const t1 = if (i == p1.seg) p1.t else 1;
        if (t1 > t0 or (p0.seg == p1.seg)) try list.append(a, boolean.sub(segs[i], t0, @max(t0, t1)));
    }
    return list.items;
}

/// A run of segments as points (its start, then each segment's within `tol`).
fn flattenSegs(a: Allocator, segs: []const Segment, tol: f64) Allocator.Error![]const Point {
    var pts: std.ArrayList(Point) = .empty;
    if (segs.len == 0) return pts.items;
    try pts.append(a, segs[0].start());
    for (segs) |sg| switch (sg) {
        .line => |p| try pts.append(a, p[1]),
        else => {
            // Halved until each chord's middle is within `tol` of the curve's.
            try flatRange(a, &pts, sg, 0, 1, tol, 0);
        },
    };
    return pts.items;
}

fn flatRange(a: Allocator, pts: *std.ArrayList(Point), sg: Segment, t0: f64, t1: f64, tol: f64, depth: usize) Allocator.Error!void {
    const p0 = sg.at(t0);
    const p1 = sg.at(t1);
    const tm = (t0 + t1) / 2;
    const pm = sg.at(tm);
    const q1 = sg.at(t0 + (t1 - t0) / 4);
    const q3 = sg.at(t0 + 3 * (t1 - t0) / 4);
    const flat = distToChord(pm, p0, p1) <= tol and distToChord(q1, p0, p1) <= tol and distToChord(q3, p0, p1) <= tol;
    if (depth >= 16 or (flat and depth >= 1)) return pts.append(a, p1);
    try flatRange(a, pts, sg, t0, tm, tol, depth + 1);
    try flatRange(a, pts, sg, tm, t1, tol, depth + 1);
}

fn distToChord(p: Point, a0: Point, a1: Point) f64 {
    const dx = a1.x - a0.x;
    const dy = a1.y - a0.y;
    const l = @sqrt(dx * dx + dy * dy);
    if (l < 1e-15) return std.math.hypot(p.x - a0.x, p.y - a0.y);
    return @abs((p.x - a0.x) * dy - (p.y - a0.y) * dx) / l;
}

/// Whether segment `sg` has no extent.
fn degenerate(sg: Segment, eps: f64) bool {
    if (sg == .arc) return @abs(sg.arc.sweep) * sg.arc.radius() <= eps;
    const pts = sg.points();
    for (pts[1..]) |q| if (!near(q, pts[0], eps)) return false;
    return true;
}

/// The unit direction of `sg` at `t`, looking a little further in where
/// its velocity vanishes (a cubic's control point on its end).
fn dirAt(sg: Segment, t: f64) Point {
    var v = arclength.derivative(sg, t);
    var l = std.math.hypot(v.x, v.y);
    var tt = t;
    var k: usize = 0;
    while (l < 1e-12 and k < 6) : (k += 1) {
        tt = if (t > 0.5) tt - 1e-4 * std.math.pow(f64, 10, @floatFromInt(k)) else tt + 1e-4 * std.math.pow(f64, 10, @floatFromInt(k));
        tt = std.math.clamp(tt, 0, 1);
        v = arclength.derivative(sg, tt);
        l = std.math.hypot(v.x, v.y);
    }
    if (l < 1e-15) {
        const c = Point{ .x = sg.end().x - sg.start().x, .y = sg.end().y - sg.start().y };
        const cl = std.math.hypot(c.x, c.y);
        return if (cl > 0) .{ .x = c.x / cl, .y = c.y / cl } else .{ .x = 1, .y = 0 };
    }
    return .{ .x = v.x / l, .y = v.y / l };
}

fn leftOf(d: Point) Point {
    return .{ .x = -d.y, .y = d.x };
}

/// One path's outline as a pen draws it (nonzero): each side's offsets in
/// order, the outer side of each corner joined (round, miter, bevel), the
/// inner side through the corner, caps across the ends; an open path one
/// contour, a closed one two (its sides). False when the curve-exact way
/// does not take it.
fn pathParts(a: Allocator, out: *std.ArrayList(Region), pth: Path, style: Style, tol: f64) Allocator.Error!bool {
    const h = style.width / 2;
    const eps = tol * 1e-3;
    var segs: std.ArrayList(Segment) = .empty;
    for (pth.segments) |sg| if (!degenerate(sg, eps)) try segs.append(a, sg);
    var closed = pth.closed;
    if (closed and segs.items.len > 0 and !near(segs.items[0].start(), segs.items[segs.items.len - 1].end(), eps))
        try segs.append(a, .{ .line = .{ segs.items[segs.items.len - 1].end(), segs.items[0].start() } });
    const sg = segs.items;
    if (sg.len == 0) {
        if (pth.segments.len == 0) return true;
        const p = pth.segments[0].start();
        switch (style.cap) {
            .butt => {},
            .round => try out.append(a, try circleOutline(a, p, h)),
            .square => try out.append(a, try polyOutline(a, &.{ .{ .x = p.x - h, .y = p.y - h }, .{ .x = p.x + h, .y = p.y - h }, .{ .x = p.x + h, .y = p.y + h }, .{ .x = p.x - h, .y = p.y + h } })),
        }
        return true;
    }
    if (sg.len == 1 and sg[0] == .line) closed = false;
    const n = sg.len;
    // Each segment's sides, forward.
    const lefts = try a.alloc([]const Segment, n);
    const rights = try a.alloc([]const Segment, n);
    for (sg, lefts, rights) |x, *l, *r| {
        var ll: std.ArrayList(Segment) = .empty;
        var rr: std.ArrayList(Segment) = .empty;
        if (!try sides(a, x, h, tol, &ll, &rr)) return false;
        l.* = ll.items;
        r.* = rr.items;
    }
    // The left side forward, the right side back.
    var left: std.ArrayList(Segment) = .empty;
    var right: std.ArrayList(Segment) = .empty;
    for (0..n) |i| {
        if (i > 0) {
            try corner(a, &left, sg[i].start(), dirAt(sg[i - 1], 1), dirAt(sg[i], 0), h, style, 1);
            try corner(a, &right, sg[i].start(), dirAt(sg[i - 1], 1), dirAt(sg[i], 0), h, style, -1);
        }
        try left.appendSlice(a, lefts[i]);
        try right.appendSlice(a, rights[i]);
    }
    if (closed) {
        try corner(a, &left, sg[0].start(), dirAt(sg[n - 1], 1), dirAt(sg[0], 0), h, style, 1);
        try corner(a, &right, sg[0].start(), dirAt(sg[n - 1], 1), dirAt(sg[0], 0), h, style, -1);
        try out.append(a, try closedLoop(a, left.items, false));
        try out.append(a, try closedLoop(a, right.items, true));
        return true;
    }
    var all: std.ArrayList(Segment) = .empty;
    try all.appendSlice(a, left.items);
    try capCurve(a, &all, sg[n - 1].end(), dirAt(sg[n - 1], 1), h, style.cap);
    var k = right.items.len;
    while (k > 0) {
        k -= 1;
        try all.append(a, right.items[k].reversed());
    }
    const d0 = dirAt(sg[0], 0);
    try capCurve(a, &all, sg[0].start(), .{ .x = -d0.x, .y = -d0.y }, h, style.cap);
    try out.append(a, try closedLoop(a, all.items, false));
    return true;
}

/// `segs` (each meant to start where the last ended) as one closed
/// contour, gaps bridged by lines; `back`: travelled the other way.
fn closedLoop(a: Allocator, segs: []const Segment, back: bool) Allocator.Error!Region {
    var out: std.ArrayList(Segment) = .empty;
    if (back) {
        var i = segs.len;
        while (i > 0) {
            i -= 1;
            try out.append(a, segs[i].reversed());
        }
    } else try out.appendSlice(a, segs);
    var bridged: std.ArrayList(Segment) = .empty;
    for (out.items, 0..) |x, i| {
        try bridged.append(a, x);
        const next = out.items[(i + 1) % out.items.len].start();
        if (!x.end().eql(next)) try bridged.append(a, .{ .line = .{ x.end(), next } });
    }
    const cs = try a.alloc(Wire, 1);
    cs[0] = .{ .segments = bridged.items };
    return .{ .wires = cs };
}

/// The side `side` (1 left, -1 right) of the corner at `v` (travel `d0` in,
/// `d1` out), appended to `out`: the join when it is the outer side, else
/// through the corner itself.
fn corner(a: Allocator, out: *std.ArrayList(Segment), v: Point, d0: Point, d1: Point, h: f64, style: Style, side: f64) Allocator.Error!void {
    const turn = d0.cross(d1);
    const dot = d0.x * d1.x + d0.y * d1.y;
    const pa = add(v, leftOf(d0), side * h);
    const pb = add(v, leftOf(d1), side * h);
    if (@abs(turn) < 1e-9 and dot > 0) return; // smooth: the sides meet
    // The outer side: the left of a right turn, the right of a left.
    const outer = (turn < 0) == (side > 0);
    if (!outer) {
        try out.append(a, .{ .line = .{ pa, v } });
        try out.append(a, .{ .line = .{ v, pb } });
        return;
    }
    switch (style.join) {
        .round => try arcAbout(a, out, v, pa, pb, h),
        .miter => {
            const n0 = leftOf(d0);
            const n1 = leftOf(d1);
            const cos_t = std.math.clamp(n0.x * n1.x + n0.y * n1.y, -1, 1);
            const half = @sqrt((1 + cos_t) / 2);
            if (half > 1e-9 and 1 / half <= style.miter_limit) {
                const mx = n0.x + n1.x;
                const my = n0.y + n1.y;
                const ml = @sqrt(mx * mx + my * my);
                const tip: Point = .{ .x = v.x + side * h / half * mx / ml, .y = v.y + side * h / half * my / ml };
                try out.append(a, .{ .line = .{ pa, tip } });
                try out.append(a, .{ .line = .{ tip, pb } });
            } else try out.append(a, .{ .line = .{ pa, pb } });
        },
        .bevel => try out.append(a, .{ .line = .{ pa, pb } }),
    }
}

/// The short arc about `c` (radius `r`) from `p` to `q`, as exact conics
/// (two when it nears a half turn).
fn arcAbout(a: Allocator, out: *std.ArrayList(Segment), c: Point, p: Point, q: Point, r: f64) Allocator.Error!void {
    const u: Point = .{ .x = (p.x - c.x) / r, .y = (p.y - c.y) / r };
    const v: Point = .{ .x = (q.x - c.x) / r, .y = (q.y - c.y) / r };
    const ang = std.math.atan2(u.cross(v), u.x * v.x + u.y * v.y);
    if (@abs(ang) < 1e-12) return;
    if (@abs(ang) > 2.5) {
        // In two halves, through the middle of the turn.
        const ca = @cos(ang / 2);
        const sa = @sin(ang / 2);
        const m: Point = .{ .x = c.x + r * (u.x * ca - u.y * sa), .y = c.y + r * (u.x * sa + u.y * ca) };
        try arcAbout(a, out, c, p, m, r);
        return arcAbout(a, out, c, m, q, r);
    }
    const w = @cos(ang / 2);
    const mx = u.x + v.x;
    const my = u.y + v.y;
    const ml = @sqrt(mx * mx + my * my);
    const k = r / w;
    const ctl: Point = .{ .x = c.x + mx / ml * k, .y = c.y + my / ml * k };
    try out.append(a, .{ .conic = .{ .p = .{ p, ctl, q }, .w = w } });
}

/// The cap at end `e`, travel `d` running out of the path there: from its
/// left side's end round to its right side's.
fn capCurve(a: Allocator, out: *std.ArrayList(Segment), e: Point, d: Point, h: f64, kind: Cap) Allocator.Error!void {
    const nn = leftOf(d);
    const l = add(e, nn, h);
    const r = add(e, nn, -h);
    switch (kind) {
        .butt => try out.append(a, .{ .line = .{ l, r } }),
        .square => {
            const l2: Point = .{ .x = l.x + d.x * h, .y = l.y + d.y * h };
            const r2: Point = .{ .x = r.x + d.x * h, .y = r.y + d.y * h };
            try out.append(a, .{ .line = .{ l, l2 } });
            try out.append(a, .{ .line = .{ l2, r2 } });
            try out.append(a, .{ .line = .{ r2, r } });
        },
        .round => {
            const tip: Point = .{ .x = e.x + d.x * h, .y = e.y + d.y * h };
            try arcAbout(a, out, e, l, tip, h);
            try arcAbout(a, out, e, tip, r, h);
        },
    }
}

/// A closed polygon as an outline of lines.
fn polyOutline(a: Allocator, pts: []const Point) Allocator.Error!Region {
    const segs = try a.alloc(Segment, pts.len);
    for (segs, 0..) |*x, i| x.* = .{ .line = .{ pts[i], pts[(i + 1) % pts.len] } };
    const cs = try a.alloc(Wire, 1);
    cs[0] = .{ .segments = segs };
    return .{ .wires = cs };
}

/// A circle as four quarter arcs (exact conics), counter-clockwise.
fn circleOutline(a: Allocator, c: Point, r: f64) Allocator.Error!Region {
    const w = std.math.sqrt1_2;
    const e = [_]Point{ .{ .x = c.x + r, .y = c.y }, .{ .x = c.x, .y = c.y + r }, .{ .x = c.x - r, .y = c.y }, .{ .x = c.x, .y = c.y - r } };
    const k = [_]Point{ .{ .x = c.x + r, .y = c.y + r }, .{ .x = c.x - r, .y = c.y + r }, .{ .x = c.x - r, .y = c.y - r }, .{ .x = c.x + r, .y = c.y - r } };
    const segs = try a.alloc(Segment, 4);
    for (segs, 0..) |*x, i| x.* = .{ .conic = .{ .p = .{ e[i], k[i], e[(i + 1) % 4] }, .w = w } };
    const cs = try a.alloc(Wire, 1);
    cs[0] = .{ .segments = segs };
    return .{ .wires = cs };
}

/// Segment `sg`'s sides a half width `h` left and right, forward: false
/// when it bends tighter than `h` on its inner side.
fn sides(a: Allocator, sg: Segment, h: f64, tol: f64, l: *std.ArrayList(Segment), r: *std.ArrayList(Segment)) Allocator.Error!bool {
    switch (sg) {
        .line => |p| {
            const n = leftOf(dirAt(sg, 0));
            try l.append(a, .{ .line = .{ add(p[0], n, h), add(p[1], n, h) } });
            try r.append(a, .{ .line = .{ add(p[0], n, -h), add(p[1], n, -h) } });
            return true;
        },
        .arc => |ar| if (ar.isCircle()) {
            const rad = ar.radius();
            if (!(rad > h)) return false;
            const outer = scaleArc(ar, (rad + h) / rad);
            const inner = scaleArc(ar, (rad - h) / rad);
            // Turning left, its centre (and its inner side) is on its left.
            const left = ar.ccw();
            try l.append(a, .{ .arc = if (left) inner else outer });
            try r.append(a, .{ .arc = if (left) outer else inner });
            return true;
        },
        .conic => |c| if (circleOf(c)) |cr| {
            if (!(cr.r > h)) return false;
            const outer = scaleConic(c, cr.c, (cr.r + h) / cr.r);
            const inner = scaleConic(c, cr.c, (cr.r - h) / cr.r);
            try l.append(a, .{ .conic = if (cr.left) inner else outer });
            try r.append(a, .{ .conic = if (cr.left) outer else inner });
            return true;
        },
        else => {},
    }
    var spans: std.ArrayList([2]f64) = .empty;
    if (!try fitSpans(a, &spans, sg, 0, 1, h, tol, 0)) return false;
    for (spans.items) |sp| {
        try l.append(a, fitSide(sg, sp[0], sp[1], h).seg);
        try r.append(a, fitSide(sg, sp[0], sp[1], -h).seg);
    }
    return true;
}

const Circle = struct { c: Point, r: f64, left: bool };

/// The circle a conic is an arc of, if it is one (its control polygon's
/// legs equal, its weight the cosine of the half turn between them).
fn circleOf(c: Conic) ?Circle {
    if (!(c.w > 0 and c.w < 1)) return null;
    const p0 = c.p[0];
    const p1 = c.p[1];
    const p2 = c.p[2];
    const l0 = std.math.hypot(p1.x - p0.x, p1.y - p0.y);
    const l2 = std.math.hypot(p2.x - p1.x, p2.y - p1.y);
    const scale = @max(l0, l2);
    if (!(scale > 0) or @abs(l0 - l2) > 1e-9 * scale) return null;
    const ch = std.math.hypot(p2.x - p0.x, p2.y - p0.y);
    // The half chord over a leg is the cosine of the half turn.
    if (@abs(ch / 2 / l0 - c.w) > 1e-9) return null;
    const d0 = Point{ .x = (p1.x - p0.x) / l0, .y = (p1.y - p0.y) / l0 };
    const turn = d0.cross(.{ .x = p2.x - p1.x, .y = p2.y - p1.y });
    const left = turn > 0;
    // The centre: along the normal at the start, towards the turn.
    const sin_half = @sqrt(@max(0, 1 - c.w * c.w));
    if (!(sin_half > 0)) return null;
    const r = l0 * c.w / sin_half;
    const nn = leftOf(d0);
    const sgn: f64 = if (left) 1 else -1;
    return .{ .c = .{ .x = p0.x + nn.x * r * sgn, .y = p0.y + nn.y * r * sgn }, .r = r, .left = left };
}

fn scaleArc(ar: root.Arc, k: f64) root.Arc {
    var q = ar;
    q.u = .{ .x = ar.u.x * k, .y = ar.u.y * k };
    q.v = .{ .x = ar.v.x * k, .y = ar.v.y * k };
    for (&q.ends) |*p| p.* = .{ .x = ar.c.x + (p.x - ar.c.x) * k, .y = ar.c.y + (p.y - ar.c.y) * k };
    return q;
}

fn scaleConic(c: Conic, o: Point, k: f64) Conic {
    var q = c;
    for (&q.p) |*p| p.* = .{ .x = o.x + (p.x - o.x) * k, .y = o.y + (p.y - o.y) * k };
    return q;
}

/// The point a distance `d` left of `sg` at `t`.
fn offsetAt(sg: Segment, t: f64, d: f64) Point {
    return add(sg.at(t), leftOf(dirAt(sg, t)), d);
}

const Fit = struct { seg: Segment, err: f64 };

/// A cubic through `sg`'s offset by `d` at `t0` and `t1`, along its
/// direction there, its legs fitted to points between (least squares),
/// and how far it strays from them.
fn fitSide(sg: Segment, t0: f64, t1: f64, d: f64) Fit {
    const p0 = offsetAt(sg, t0, d);
    const p3 = offsetAt(sg, t1, d);
    const e0 = dirAt(sg, t0);
    const e1 = dirAt(sg, t1);
    const m = 8;
    var a11: f64 = 0;
    var a12: f64 = 0;
    var a22: f64 = 0;
    var b1: f64 = 0;
    var b2: f64 = 0;
    const dd = e0.x * e1.x + e0.y * e1.y;
    for (1..m) |i| {
        const u = @as(f64, @floatFromInt(i)) / m;
        const v = 1 - u;
        const B0 = v * v * v;
        const B1 = 3 * v * v * u;
        const B2 = 3 * v * u * u;
        const B3 = u * u * u;
        const o = offsetAt(sg, t0 + u * (t1 - t0), d);
        const rx = o.x - (B0 + B1) * p0.x - (B2 + B3) * p3.x;
        const ry = o.y - (B0 + B1) * p0.y - (B2 + B3) * p3.y;
        a11 += B1 * B1;
        a12 -= B1 * B2 * dd;
        a22 += B2 * B2;
        b1 += B1 * (e0.x * rx + e0.y * ry);
        b2 -= B2 * (e1.x * rx + e1.y * ry);
    }
    const chord = std.math.hypot(p3.x - p0.x, p3.y - p0.y);
    var al = chord / 3;
    var be = chord / 3;
    const det = a11 * a22 - a12 * a12;
    if (@abs(det) > 1e-12) {
        const x = (b1 * a22 - b2 * a12) / det;
        const y = (a11 * b2 - a12 * b1) / det;
        if (x > 0 and y > 0 and x < 4 * chord + 1e-9 and y < 4 * chord + 1e-9) {
            al = x;
            be = y;
        }
    }
    const cub: Segment = .{ .cubic = .{ p0, add(p0, e0, al), add(p3, e1, -be), p3 } };
    // Its distance from offset points between, each to its nearest place
    // on the cubic (a few Newton steps from the matching parameter).
    var err: f64 = 0;
    const k = 16;
    for (1..k) |i| {
        const uk = @as(f64, @floatFromInt(i)) / k;
        const o = offsetAt(sg, t0 + uk * (t1 - t0), d);
        var u = uk;
        for (0..4) |_| {
            const c = cub.at(u);
            const dv = arclength.derivative(cub, u);
            const den = dv.x * dv.x + dv.y * dv.y;
            if (!(den > 0)) break;
            u = std.math.clamp(u - ((c.x - o.x) * dv.x + (c.y - o.y) * dv.y) / den, 0, 1);
        }
        const c = cub.at(u);
        err = @max(err, std.math.hypot(c.x - o.x, c.y - o.y));
    }
    return .{ .seg = cub, .err = err };
}

/// Spans of `sg` whose sides fit within `tol`, each turning no more than
/// a quarter turn: false when the curve bends tighter than `h` somewhere.
fn fitSpans(a: Allocator, out: *std.ArrayList([2]f64), sg: Segment, t0: f64, t1: f64, h: f64, tol: f64, depth: usize) Allocator.Error!bool {
    // Bending tighter than the half width: the inner side would loop back.
    const k = 8;
    var turned: f64 = 0;
    var prev = dirAt(sg, t0);
    for (1..k + 1) |i| {
        const t = t0 + (t1 - t0) * @as(f64, @floatFromInt(i)) / k;
        const d = dirAt(sg, t);
        turned += @abs(std.math.atan2(prev.cross(d), prev.x * d.x + prev.y * d.y));
        prev = d;
        const tm = t - (t1 - t0) / (2 * k);
        if (curvature(sg, tm) * h >= 1) return false;
    }
    const fits = turned <= std.math.pi / 2.0 and fitSide(sg, t0, t1, h).err <= tol and fitSide(sg, t0, t1, -h).err <= tol;
    if (fits or depth >= 14) {
        try out.append(a, .{ t0, t1 });
        return true;
    }
    const tm = (t0 + t1) / 2;
    if (!try fitSpans(a, out, sg, t0, tm, h, tol, depth + 1)) return false;
    return fitSpans(a, out, sg, tm, t1, h, tol, depth + 1);
}

/// `sg`'s curvature at `t` (unsigned), from its velocity's change.
fn curvature(sg: Segment, t: f64) f64 {
    const e = 1e-5;
    const ta = @max(0, t - e);
    const tb = @min(1, t + e);
    const v = arclength.derivative(sg, t);
    const va = arclength.derivative(sg, ta);
    const vb = arclength.derivative(sg, tb);
    const acc: Point = .{ .x = (vb.x - va.x) / (tb - ta), .y = (vb.y - va.y) / (tb - ta) };
    const sp = std.math.hypot(v.x, v.y);
    if (!(sp > 1e-12)) return 0;
    return @abs(v.cross(acc)) / (sp * sp * sp);
}

test "curves kept: a circle stroked is two circles of arcs, its area exact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ring = try circleOutline(a, .{ .x = 0, .y = 0 }, 10);
    const o = try strokePaths(a, &.{.{ .segments = ring.wires[0].segments, .closed = true }}, .{ .width = 2 }, 0.002);
    try std.testing.expectEqual(2, o.wires.len);
    for (o.wires) |c| for (c.segments) |x| try std.testing.expect(x == .conic);
    try std.testing.expectApproxEqAbs(std.math.pi * (11 * 11 - 9 * 9), @abs(area(o)), 1e-9);
}

test "curves kept: a Bézier's stroke is cubics within the tolerance, lines exact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s: Segment = .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 20 }, .{ .x = 20, .y = -20 }, .{ .x = 30, .y = 0 } } };
    const o = try strokePaths(a, &.{.{ .segments = &.{ s, .{ .line = .{ .{ .x = 30, .y = 0 }, .{ .x = 40, .y = 0 } } } } }}, .{ .width = 1, .join = .round, .cap = .round }, 0.002);
    try std.testing.expectEqual(1, o.wires.len);
    var cubics: usize = 0;
    var lines_: usize = 0;
    for (o.wires[0].segments) |x| switch (x) {
        .cubic => cubics += 1,
        .line => lines_ += 1,
        else => {},
    };
    try std.testing.expect(cubics > 0 and cubics < 200);
    try std.testing.expect(lines_ <= 4);
    // Every point of the outline is a half width from the path (within the
    // tolerance): sampled along it.
    const ref = try flattenSegs(a, &.{ s, .{ .line = .{ .{ .x = 30, .y = 0 }, .{ .x = 40, .y = 0 } } } }, 1e-4);
    for (o.wires[0].segments) |x| for (0..9) |i| {
        const p = x.at(@as(f64, @floatFromInt(i)) / 8);
        var best: f64 = 1e9;
        for (ref[0 .. ref.len - 1], ref[1..]) |q0, q1| best = @min(best, segDist(p, q0, q1));
        try std.testing.expectApproxEqAbs(0.5, best, 0.003);
    };
}

fn segDist(p: Point, a0: Point, a1: Point) f64 {
    const dx = a1.x - a0.x;
    const dy = a1.y - a0.y;
    const l2 = dx * dx + dy * dy;
    const t = if (l2 > 0) std.math.clamp(((p.x - a0.x) * dx + (p.y - a0.y) * dy) / l2, 0, 1) else 0;
    return std.math.hypot(p.x - (a0.x + dx * t), p.y - (a0.y + dy * t));
}

fn testRect(a: Allocator, x0: f64, y0: f64, x1: f64, y1: f64) !Region {
    const segs = try a.alloc(Segment, 4);
    segs[0] = .{ .line = .{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 } } };
    segs[1] = .{ .line = .{ .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 } } };
    segs[2] = .{ .line = .{ .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } } };
    segs[3] = .{ .line = .{ .{ .x = x0, .y = y1 }, .{ .x = x0, .y = y0 } } };
    const cs = try a.alloc(Wire, 1);
    cs[0] = .{ .segments = segs };
    return .{ .wires = cs };
}

// Moved from boolean.zig with it into the topology library: it strokes.
test "lines shorter than the joining tolerance are merged: a dashed ring's fine stroke, its scale widened by an outline far off, still joins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The ring's centreline flattened as a figure's is (within 0.002 mm),
    // dashed and stroked with round caps and joins: thousands of lines a
    // few micrometres long, as the sketch panel sample's ring has.
    var buf: [4]Segment = undefined;
    const ring = root.arc(.{ .x = 57, .y = 15 }, 7, 0, 2 * std.math.pi, &buf);
    var pts: std.ArrayList(Point) = .empty;
    try pts.append(a, ring[0].start());
    for (ring) |sg| {
        const n: usize = 60;
        for (1..n + 1) |i| try pts.append(a, sg.at(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n))));
    }
    var lines: std.ArrayList(Polyline) = .empty;
    try dashed(a, .{ .pts = pts.items, .closed = true }, &.{ 1.2, 1.2 }, 0, &lines);
    const ink = try stroke(a, lines.items, .{ .width = 0.4, .cap = .round, .join = .round }, 0.002);
    var short: usize = 0;
    for (ink.wires) |c| for (c.segments) |sg| {
        if (@abs(sg.start().x - sg.end().x) + @abs(sg.start().y - sg.end().y) <= 1e-4) short += 1;
    };
    try std.testing.expect(short > 100);
    const border = try testRect(a, 0, 0, 70, 30);
    const far = try testRect(a, 82, 20, 83.5, 23);
    const R = struct {
        fn inside(_: *const anyopaque, in: []const bool) bool {
            return in[1] and !in[0];
        }
    };
    _ = try boolean.combine(a, &.{ border, ink, far }, .{ .ctx = undefined, .inside = R.inside });
}

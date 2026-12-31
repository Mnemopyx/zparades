//! Curves on a plane: points, affine transforms, segments (line,
//! quadratic and cubic Bézier, exact conic), contours and outlines, boxes.
//! The vocabulary every other part of the library (and Graven's
//! geometry, which re-exports it as `graven_geom`) is written in.
//!
//! Units are whatever the caller works in: font units for glyph outlines,
//! mm once placed. Coordinates are f64; y points up.

const std = @import("std");

/// Booleans of outlines: exact sub-curves, arcs kept as arcs, traced to
/// their sources.
pub const boolean = @import("boolean.zig");
/// Lengths along curves (exact where there is a closed form, integrated
/// otherwise) and places at lengths along a path: equal subdivisions.
pub const arclength = @import("arclength.zig");

pub const Point = struct {
    x: f64,
    y: f64,

    pub fn eql(a: Point, b: Point) bool {
        return a.x == b.x and a.y == b.y;
    }

    /// The z component of the cross product a x b.
    pub fn cross(a: Point, b: Point) f64 {
        return a.x * b.y - a.y * b.x;
    }
};

/// x' = a*x + c*y + e, y' = b*x + d*y + f.
pub const Affine = struct {
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 1,
    e: f64 = 0,
    f: f64 = 0,

    pub const identity: Affine = .{};

    pub fn scale(s: f64) Affine {
        return .{ .a = s, .d = s };
    }

    pub fn translate(x: f64, y: f64) Affine {
        return .{ .e = x, .f = y };
    }

    pub fn apply(m: Affine, p: Point) Point {
        return .{ .x = m.a * p.x + m.c * p.y + m.e, .y = m.b * p.x + m.d * p.y + m.f };
    }

    /// `m` first, then `n`.
    pub fn then(m: Affine, n: Affine) Affine {
        return .{
            .a = n.a * m.a + n.c * m.b,
            .b = n.b * m.a + n.d * m.b,
            .c = n.a * m.c + n.c * m.d,
            .d = n.b * m.c + n.d * m.d,
            .e = n.a * m.e + n.c * m.f + n.e,
            .f = n.b * m.e + n.d * m.f + n.f,
        };
    }

    /// True when the transform reverses orientation (a mirror).
    pub fn mirrors(m: Affine) bool {
        return m.a * m.d - m.b * m.c < 0;
    }

    pub fn det(m: Affine) f64 {
        return m.a * m.d - m.b * m.c;
    }

    /// The inverse, if it has one.
    pub fn inverse(m: Affine) ?Affine {
        const d = m.det();
        if (!(@abs(d) > 1e-12)) return null;
        const a = m.d / d;
        const b = -m.b / d;
        const c = -m.c / d;
        const dd = m.a / d;
        return .{ .a = a, .b = b, .c = c, .d = dd, .e = -(a * m.e + c * m.f), .f = -(b * m.e + dd * m.f) };
    }
};

/// An object's transform (the owner, 2026-11-29): not applied to its
/// geometry, which is kept as it was made, but a handful of numbers over
/// it, from which the matrix is made afresh whenever it is wanted. A
/// second rotation adds to `rotate`; nothing is turned twice, so no
/// precision is lost however often it is changed. Applied in a fixed
/// order about a pivot (the object's origin): scale, skew (along the
/// object's own axes, so a lean turns with it), rotate. Moving is the
/// object's own position, not part of this. An affine map keeps lines
/// lines and conics exact conics (a skewed circle is an exact ellipse).
pub const Transform = struct {
    /// Radians, counter-clockwise.
    rotate: f64 = 0,
    /// Radians: x leans by tan(skew_x) per unit of y, y by tan(skew_y)
    /// per unit of x.
    skew_x: f64 = 0,
    skew_y: f64 = 0,
    scale_x: f64 = 1,
    scale_y: f64 = 1,

    pub const identity: Transform = .{};

    pub fn isIdentity(t: Transform) bool {
        return t.rotate == 0 and t.skew_x == 0 and t.skew_y == 0 and t.scale_x == 1 and t.scale_y == 1;
    }

    /// The transform that is linear matrix `m` (its move ignored): any
    /// 2D matrix that does not flatten, a mirror included (a negative
    /// scale_y). Exact to rounding: `m` is rotate · skew_x · scale (its
    /// QR decomposition), skew_y left 0. Null for a flattening one.
    pub fn fromLinear(m: Affine) ?Transform {
        const sx = std.math.hypot(m.a, m.b);
        if (!(sx > 1e-12) or !(@abs(m.det()) > 1e-12)) return null;
        const th = std.math.atan2(m.b, m.a);
        const cs = m.a / sx;
        const sn = m.b / sx;
        const upper = cs * m.c + sn * m.d;
        const sy = -sn * m.c + cs * m.d;
        return .{ .rotate = th, .scale_x = sx, .scale_y = sy, .skew_x = std.math.atan(upper / sy) };
    }

    /// `t` and then matrix `m` (its move ignored), as one transform.
    pub fn then(t: Transform, m: Affine) ?Transform {
        return fromLinear(t.linear().then(m));
    }

    /// The matrix about the origin.
    pub fn linear(t: Transform) Affine {
        const s: Affine = .{ .a = t.scale_x, .d = t.scale_y };
        const k: Affine = .{ .c = @tan(t.skew_x), .b = @tan(t.skew_y) };
        const cs = @cos(t.rotate);
        const sn = @sin(t.rotate);
        const r: Affine = .{ .a = cs, .b = sn, .c = -sn, .d = cs };
        return s.then(k).then(r);
    }

    /// The matrix about `pivot`.
    pub fn about(t: Transform, pivot: Point) Affine {
        if (t.isIdentity()) return .identity;
        return Affine.translate(-pivot.x, -pivot.y).then(t.linear()).then(Affine.translate(pivot.x, pivot.y));
    }

    /// Whether it is one that can be used: finite, and not flattening
    /// the object to a line (a skew of 45° both ways, a scale of 0).
    pub fn valid(t: Transform) bool {
        inline for (.{ t.rotate, t.skew_x, t.skew_y, t.scale_x, t.scale_y }) |v| if (!std.math.isFinite(v)) return false;
        if (@abs(t.skew_x) >= std.math.pi / 2.0 - 1e-6 or @abs(t.skew_y) >= std.math.pi / 2.0 - 1e-6) return false;
        return @abs(t.linear().det()) > 1e-9;
    }

    /// Whether it keeps shapes' angles and proportions (a turn and a
    /// uniform scale): what constraints on curves can see through.
    pub fn similar(t: Transform) bool {
        return t.skew_x == 0 and t.skew_y == 0 and t.scale_x == t.scale_y;
    }
};

/// The bounds of `o` mapped by `m`, exactly (each segment's own).
pub fn mappedBounds(o: Region, m: Affine) Box {
    var b: Box = .empty;
    for (o.wires) |c| for (c.segments) |sg| {
        b = b.join(sg.transformed(m).bounds());
    };
    return b;
}

test "transform: kept as numbers, made afresh" {
    var t: Transform = .{};
    const p: Point = .{ .x = 3, .y = 1 };
    // A turn a thousand times by 0.36°: once, by 360°.
    for (0..1000) |_| t.rotate += std.math.tau / 1000.0;
    const q = t.about(.{ .x = 1, .y = 1 }).apply(p);
    try std.testing.expectApproxEqAbs(p.x, q.x, 1e-12);
    try std.testing.expectApproxEqAbs(p.y, q.y, 1e-12);
    // A skew along x leans x by y.
    const k: Transform = .{ .skew_x = std.math.pi / 4.0 };
    const s = k.about(.{ .x = 0, .y = 0 }).apply(.{ .x = 0, .y = 2 });
    try std.testing.expectApproxEqAbs(@as(f64, 2), s.x, 1e-12);
    try std.testing.expect(!(Transform{ .skew_x = std.math.pi / 4.0, .skew_y = std.math.pi / 4.0 }).valid());
    const inv = t.about(.{ .x = 5, .y = 0 }).then(k.about(.{ .x = 0, .y = 0 })).inverse().?;
    const back = inv.apply(k.about(.{ .x = 0, .y = 0 }).apply(t.about(.{ .x = 5, .y = 0 }).apply(p)));
    try std.testing.expectApproxEqAbs(p.x, back.x, 1e-9);
    // Any matrix, a mirror among them, is one exactly.
    const ms = [_]Affine{ .{ .a = -1 }, .{ .a = 0.3, .b = -2, .c = 1.7, .d = 0.4 }, .{ .a = 0, .b = 1, .c = 1, .d = 0 }, .{ .a = 2, .b = 0.5, .c = -0.25, .d = -3 } };
    for (ms) |mm| {
        const back_m = Transform.fromLinear(mm).?.linear();
        inline for (.{ "a", "b", "c", "d" }) |f| try std.testing.expectApproxEqAbs(@field(mm, f), @field(back_m, f), 1e-12);
    }
    try std.testing.expect(Transform.fromLinear(.{ .a = 1, .b = 2, .c = 2, .d = 4 }) == null);
}

/// An axis-aligned box. `empty` has no extent and unions as nothing.
pub const Box = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,

    pub const empty: Box = .{ .x0 = std.math.inf(f64), .y0 = std.math.inf(f64), .x1 = -std.math.inf(f64), .y1 = -std.math.inf(f64) };

    pub fn isEmpty(b: Box) bool {
        return b.x0 > b.x1 or b.y0 > b.y1;
    }

    pub fn addPoint(b: Box, p: Point) Box {
        return .{ .x0 = @min(b.x0, p.x), .y0 = @min(b.y0, p.y), .x1 = @max(b.x1, p.x), .y1 = @max(b.y1, p.y) };
    }

    pub fn join(a: Box, b: Box) Box {
        return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
    }

    pub fn width(b: Box) f64 {
        return if (b.isEmpty()) 0 else b.x1 - b.x0;
    }

    pub fn height(b: Box) f64 {
        return if (b.isEmpty()) 0 else b.y1 - b.y0;
    }
};

/// One segment of a contour. Quadratics stay native; nothing is raised to a
/// cubic or flattened.
/// A rational quadratic Bézier: control points `p` with the middle one
/// weighted `w` (the ends weigh 1). With 0 < w < 1 it is an arc of an
/// ellipse, exactly; when its control polygon is isosceles it is an arc of
/// a circle, with w the cosine of half the angle it turns through (see
/// `arc`). An affine transform maps it to another conic of the same weight,
/// so arcs stay exact through any placement.
pub const Conic = struct {
    p: [3]Point,
    w: f64,

    pub fn at(c: Conic, t: f64) Point {
        const u = 1 - t;
        const b0 = u * u;
        const b1 = 2 * c.w * u * t;
        const b2 = t * t;
        const d = b0 + b1 + b2;
        return .{
            .x = (b0 * c.p[0].x + b1 * c.p[1].x + b2 * c.p[2].x) / d,
            .y = (b0 * c.p[0].y + b1 * c.p[1].y + b2 * c.p[2].y) / d,
        };
    }

    /// The area between the curve and its chord, as a share of the
    /// triangle of its control points: 2/3 for a parabola (w = 1). Exact,
    /// from the circular arc of the same weight (areas keep their ratios
    /// under affine maps).
    pub fn segmentRatio(w: f64) f64 {
        if (@abs(1 - w) < 1e-12) return 2.0 / 3.0;
        if (w < 1) {
            const s = @sqrt(1 - w * w);
            if (s < 1e-3) return w * (2.0 / 3.0 + s * s / 5);
            return w * (std.math.acos(w) - w * s) / (s * s * s);
        }
        const s = @sqrt(w * w - 1);
        if (s < 1e-3) return w * (2.0 / 3.0 - s * s / 5);
        return w * (w * s - std.math.acosh(w)) / (s * s * s);
    }

    /// Its ellipse (0 < w < 1): the centre and two conjugate semi-diameters,
    /// `a` to the curve's midpoint and `b` parallel to its chord, so the
    /// curve is centre + a cos φ + b sin φ for φ from -θ to θ, where
    /// cos θ = w (θ is `half`).
    pub fn ellipse(c: Conic) struct { centre: Point, a: Point, b: Point, half: f64 } {
        const m: Point = .{ .x = (c.p[0].x + c.p[2].x) / 2, .y = (c.p[0].y + c.p[2].y) / 2 };
        const k = c.w * c.w / (1 - c.w * c.w);
        const centre: Point = .{ .x = m.x + (m.x - c.p[1].x) * k, .y = m.y + (m.y - c.p[1].y) * k };
        const mid = c.at(0.5);
        const s = @sqrt(1 - c.w * c.w);
        return .{
            .centre = centre,
            .a = .{ .x = mid.x - centre.x, .y = mid.y - centre.y },
            .b = .{ .x = (c.p[2].x - c.p[0].x) / (2 * s), .y = (c.p[2].y - c.p[0].y) / (2 * s) },
            .half = std.math.acos(c.w),
        };
    }
};

/// An arc of the circle about `centre` of radius `r`, from angle `from`
/// turning through `sweep` (radians, counter-clockwise when positive), as
/// exact conics, each turning through at most a quarter turn: up to four,
/// written to `out`. A full turn is four.
pub fn arc(centre: Point, r: f64, from: f64, sweep: f64, out: *[4]Segment) []Segment {
    const turn = @min(@abs(sweep), 2 * std.math.pi);
    const n: usize = @max(1, @min(4, @as(usize, @intFromFloat(@ceil(turn / (std.math.pi / 2.0) - 1e-9)))));
    const step = std.math.sign(sweep) * turn / @as(f64, @floatFromInt(n));
    const half = step / 2;
    const w = @cos(half);
    for (0..n) |k| {
        const a0 = from + step * @as(f64, @floatFromInt(k));
        const a1 = a0 + step;
        const am = a0 + half;
        const p0: Point = .{ .x = centre.x + r * @cos(a0), .y = centre.y + r * @sin(a0) };
        const p2: Point = .{ .x = centre.x + r * @cos(a1), .y = centre.y + r * @sin(a1) };
        // The tangents' meeting point, out along the middle direction.
        const d = r / w;
        const p1: Point = .{ .x = centre.x + d * @cos(am), .y = centre.y + d * @sin(am) };
        out[k] = .{ .conic = .{ .p = .{ p0, p1, p2 }, .w = w } };
    }
    return out[0..n];
}

/// An arc of the ellipse centre + u cos t + v sin t (u, v conjugate
/// semi-diameters; at right angles, its semi-axes), t from `from` through
/// `sweep`: the circle's arc as exact conics, mapped (an affine map keeps a
/// conic's weight), up to four into `out`.
pub fn ellipseArc(centre: Point, u: Point, v: Point, from: f64, sweep: f64, out: *[4]Segment) []Segment {
    const segs = arc(.{ .x = 0, .y = 0 }, 1, from, sweep, out);
    for (segs) |*sg| for (&sg.conic.p) |*q| {
        // Copied first: the result is written into `q` as it is made.
        const o = q.*;
        q.* = .{ .x = centre.x + u.x * o.x + v.x * o.y, .y = centre.y + u.y * o.x + v.y * o.y };
    };
    return segs;
}

/// An arc of an ellipse kept whole, as drawn (the owner, 2026-12-07:
/// edges keep how they were made, an arc is not split into quarter
/// conics): c + u cos θ + v sin θ for θ from `from` turning through
/// `sweep` (radians; counter-clockwise from u towards v when positive; at
/// most a full turn). `u` and `v` are conjugate semi-diameters, equal and
/// at right angles for a circle; an affine map maps them, so an arc stays
/// exact through any placement. `ends` are its ends as joined to its
/// neighbours (the formula's within rounding). Its parameter t runs
/// evenly in θ: θ = from + t sweep.
pub const Arc = struct {
    c: Point,
    u: Point,
    v: Point,
    from: f64,
    sweep: f64,
    ends: [2]Point,

    /// An arc of the circle about `c` of radius `r`.
    pub fn circle(c: Point, r: f64, from: f64, sweep: f64) Arc {
        return ellipse(c, .{ .x = r, .y = 0 }, .{ .x = 0, .y = r }, from, sweep);
    }

    /// An arc of the ellipse c + u cos θ + v sin θ.
    pub fn ellipse(c: Point, u: Point, v: Point, from: f64, sweep_in: f64) Arc {
        const sweep = std.math.clamp(sweep_in, -2 * std.math.pi, 2 * std.math.pi);
        var a: Arc = .{ .c = c, .u = u, .v = v, .from = from, .sweep = sweep, .ends = undefined };
        a.ends = .{ a.onCurve(from), a.onCurve(from + sweep) };
        if (@abs(@abs(sweep) - 2 * std.math.pi) < 1e-12) a.ends[1] = a.ends[0];
        return a;
    }

    /// The point at angle θ (on the whole ellipse).
    pub fn onCurve(a: Arc, th: f64) Point {
        const co = @cos(th);
        const si = @sin(th);
        return .{ .x = a.c.x + a.u.x * co + a.v.x * si, .y = a.c.y + a.u.y * co + a.v.y * si };
    }

    pub fn angle(a: Arc, t: f64) f64 {
        return a.from + t * a.sweep;
    }

    pub fn at(a: Arc, t: f64) Point {
        if (t == 0) return a.ends[0];
        if (t == 1) return a.ends[1];
        return a.onCurve(a.angle(t));
    }

    /// Its velocity d/dt at `t`.
    pub fn deriv(a: Arc, t: f64) Point {
        const th = a.angle(t);
        const co = @cos(th);
        const si = @sin(th);
        return .{ .x = (-a.u.x * si + a.v.x * co) * a.sweep, .y = (-a.u.y * si + a.v.y * co) * a.sweep };
    }

    /// Whether it is an arc of a circle (u and v equal and square).
    pub fn isCircle(a: Arc) bool {
        const lu = @sqrt(a.u.x * a.u.x + a.u.y * a.u.y);
        const lv = @sqrt(a.v.x * a.v.x + a.v.y * a.v.y);
        const dot = a.u.x * a.v.x + a.u.y * a.v.y;
        return @abs(lu - lv) <= 1e-12 * @max(lu, 1) and @abs(dot) <= 1e-12 * @max(lu * lv, 1);
    }

    /// Its radius, when it is an arc of a circle; else the larger of
    /// its semi-diameters' lengths.
    pub fn radius(a: Arc) f64 {
        return @max(@sqrt(a.u.x * a.u.x + a.u.y * a.u.y), @sqrt(a.v.x * a.v.x + a.v.y * a.v.y));
    }

    /// Whether it turns counter-clockwise (y up) as t grows.
    pub fn ccw(a: Arc) bool {
        return (a.u.cross(a.v) > 0) == (a.sweep > 0);
    }

    /// The part from `t0` to `t1` (`t1 < t0`: run the other way).
    pub fn sub(a: Arc, t0: f64, t1: f64) Arc {
        var r: Arc = .{ .c = a.c, .u = a.u, .v = a.v, .from = a.angle(t0), .sweep = (t1 - t0) * a.sweep, .ends = .{ a.at(t0), a.at(t1) } };
        _ = &r;
        return r;
    }

    pub fn reversed(a: Arc) Arc {
        return .{ .c = a.c, .u = a.u, .v = a.v, .from = a.from + a.sweep, .sweep = -a.sweep, .ends = .{ a.ends[1], a.ends[0] } };
    }

    pub fn transformed(a: Arc, m: Affine) Arc {
        const lin: Affine = .{ .a = m.a, .b = m.b, .c = m.c, .d = m.d };
        return .{ .c = m.apply(a.c), .u = lin.apply(a.u), .v = lin.apply(a.v), .from = a.from, .sweep = a.sweep, .ends = .{ m.apply(a.ends[0]), m.apply(a.ends[1]) } };
    }

    /// As exact conics, each turning through at most a quarter turn (one
    /// to four, into `out`), their outer ends exactly its `ends`.
    pub fn conics(a: Arc, out: *[4]Segment) []Segment {
        // A circle not mirrored is made as `arc` makes it, so a circle's
        // conics are the same, bit for bit, as they were before arcs were
        // kept whole.
        const segs = if (a.isCircle() and a.u.cross(a.v) > 0)
            arc(a.c, a.radius(), a.from + std.math.atan2(a.u.y, a.u.x), a.sweep, out)
        else
            ellipseArc(a.c, a.u, a.v, a.from, a.sweep, out);
        segs[0].conic.p[0] = a.ends[0];
        segs[segs.len - 1].conic.p[2] = a.ends[1];
        return segs;
    }

    /// The parameter of the point of its ellipse nearest the direction of
    /// `p` from its centre (exact for a point on it), within [0, 1] where
    /// that angle is on the arc; else the nearer end's.
    pub fn paramOf(a: Arc, p: Point) f64 {
        // p - c = u cos θ + v sin θ: solve for (cos θ, sin θ).
        const det = a.u.cross(a.v);
        if (det == 0 or a.sweep == 0) return 0;
        const d: Point = .{ .x = p.x - a.c.x, .y = p.y - a.c.y };
        const co = d.cross(a.v) / det;
        const si = a.u.cross(d) / det;
        return a.paramAt(std.math.atan2(si, co));
    }

    /// Angle θ as a parameter: θ moved by whole turns into the arc's
    /// range, then clamped to its nearer end.
    pub fn paramAt(a: Arc, th: f64) f64 {
        const tau = 2 * std.math.pi;
        var d = (th - a.from) * std.math.sign(a.sweep);
        d = d - tau * @floor(d / tau);
        const span = @abs(a.sweep);
        if (d <= span + 1e-12) return std.math.clamp(d / span, 0, 1);
        // Past its end: the nearer end.
        return if (d - span < tau - d) 1 else 0;
    }

    /// Steps to flatten it to within `tol` (chords' sagitta).
    pub fn steps(a: Arc, tol: f64) usize {
        // An ellipse is the unit circle mapped by [u v]: its chords stray
        // at most the map's largest stretch times the circle's sagitta.
        const r = if (a.isCircle()) a.radius() else @sqrt(a.u.x * a.u.x + a.u.y * a.u.y + a.v.x * a.v.x + a.v.y * a.v.y);
        if (r <= tol) return 1;
        // The sagitta is 2r sin²(step/4): as an arccosine of 1 less the
        // ratio, one under 1e-16 was lost and the count without end.
        const step = 4 * std.math.asin(@sqrt(tol / (2 * r)));
        return @intFromFloat(@max(1, @min(1 << 16, @ceil(@abs(a.sweep) / step))));
    }

    /// This arc's share of a closed wire's signed area (Green's theorem,
    /// closed form).
    pub fn areaTerm(a: Arc) f64 {
        const t0 = a.from;
        const t1 = a.from + a.sweep;
        const ds = @sin(t1) - @sin(t0);
        const dc = @cos(t1) - @cos(t0);
        return (a.c.x * (a.v.y * ds + a.u.y * dc) - a.c.y * (a.v.x * ds + a.u.x * dc) + a.u.cross(a.v) * a.sweep) / 2;
    }

    /// Its exact bounds.
    pub fn bounds(a: Arc) Box {
        var b = Box.empty.addPoint(a.ends[0]).addPoint(a.ends[1]);
        // x extremes where -u.x sin θ + v.x cos θ = 0, y likewise.
        for ([_]f64{ std.math.atan2(a.v.x, a.u.x), std.math.atan2(a.v.y, a.u.y) }) |th0| {
            for ([_]f64{ th0, th0 + std.math.pi }) |th| {
                const t = a.paramAt(th);
                if (t > 0 and t < 1) b = b.addPoint(a.onCurve(a.angle(t)));
            }
        }
        return b;
    }

    /// The parameters where it crosses height `y`, into `out`.
    pub fn rootsAtY(a: Arc, y: f64, out: *[3]f64) []f64 {
        // c.y + u.y cos θ + v.y sin θ = y: R cos(θ - φ) = y - c.y.
        const r = @sqrt(a.u.y * a.u.y + a.v.y * a.v.y);
        if (r == 0) return out[0..0];
        const k = (y - a.c.y) / r;
        if (k < -1 or k > 1) return out[0..0];
        const phi = std.math.atan2(a.v.y, a.u.y);
        const d = std.math.acos(k);
        var n: usize = 0;
        for ([_]f64{ phi + d, phi - d }) |th| {
            const tau = 2 * std.math.pi;
            var x = (th - a.from) * std.math.sign(a.sweep);
            x = x - tau * @floor(x / tau);
            const t = x / @abs(a.sweep);
            if (t >= 0 and t <= 1) {
                if (n == 1 and @abs(out[0] - t) < 1e-15) continue;
                out[n] = t;
                n += 1;
            }
        }
        return out[0..n];
    }
};

pub const Segment = union(enum) {
    line: [2]Point,
    quad: [3]Point,
    cubic: [4]Point,
    conic: Conic,
    arc: Arc,

    pub fn start(s: Segment) Point {
        return switch (s) {
            .conic => |c| c.p[0],
            .arc => |a| a.ends[0],
            inline else => |p| p[0],
        };
    }

    pub fn end(s: Segment) Point {
        return switch (s) {
            .conic => |c| c.p[2],
            .arc => |a| a.ends[1],
            inline else => |p| p[p.len - 1],
        };
    }

    /// The point at parameter `t` (0 at its start, 1 at its end).
    pub fn at(s: Segment, t: f64) Point {
        const u = 1 - t;
        return switch (s) {
            .line => |p| .{ .x = u * p[0].x + t * p[1].x, .y = u * p[0].y + t * p[1].y },
            .quad => |p| quadAt(p, t),
            .cubic => |p| cubicAt(p, t),
            .conic => |c| c.at(t),
            .arc => |a| a.at(t),
        };
    }

    /// Its control points (for a conic, without the weight; for an arc,
    /// only its ends: see `Arc`).
    pub fn points(s: *const Segment) []const Point {
        return switch (s.*) {
            .conic => |*c| &c.p,
            .arc => |*a| &a.ends,
            inline else => |*p| p,
        };
    }

    /// The same curve, travelled the other way.
    pub fn reversed(s: Segment) Segment {
        return switch (s) {
            .line => |p| .{ .line = .{ p[1], p[0] } },
            .quad => |p| .{ .quad = .{ p[2], p[1], p[0] } },
            .cubic => |p| .{ .cubic = .{ p[3], p[2], p[1], p[0] } },
            .conic => |c| .{ .conic = .{ .p = .{ c.p[2], c.p[1], c.p[0] }, .w = c.w } },
            .arc => |a| .{ .arc = a.reversed() },
        };
    }

    pub fn transformed(s: Segment, m: Affine) Segment {
        return switch (s) {
            .conic => |c| .{ .conic = .{ .p = .{ m.apply(c.p[0]), m.apply(c.p[1]), m.apply(c.p[2]) }, .w = c.w } },
            .arc => |a| .{ .arc = a.transformed(m) },
            inline else => |p, tag| blk: {
                var q = p;
                for (&q) |*v| v.* = m.apply(v.*);
                break :blk @unionInit(Segment, @tagName(tag), q);
            },
        };
    }

    /// This segment's share of a closed contour's signed area (Green's
    /// theorem, closed form): positive for counter-clockwise travel.
    pub fn areaTerm(s: Segment) f64 {
        return switch (s) {
            .line => |p| p[0].cross(p[1]) / 2,
            .quad => |p| (p[0].cross(p[1]) + p[1].cross(p[2])) / 3 + p[0].cross(p[2]) / 6,
            .cubic => |p| (6 * p[0].cross(p[1]) + 3 * p[0].cross(p[2]) + p[0].cross(p[3]) +
                3 * p[1].cross(p[2]) + 3 * p[1].cross(p[3]) + 6 * p[2].cross(p[3])) / 20,
            // The chord's share, and the area between curve and chord: a
            // fixed share of the control triangle's (signed).
            .conic => |c| blk: {
                const p = c.p;
                const tri = (p[0].cross(p[1]) + p[1].cross(p[2]) + p[2].cross(p[0])) / 2;
                break :blk p[0].cross(p[2]) / 2 + Conic.segmentRatio(c.w) * tri;
            },
            .arc => |a| a.areaTerm(),
        };
    }

    /// The exact bounds of the curve (not of its control points).
    pub fn bounds(s: Segment) Box {
        var b = Box.empty.addPoint(s.start()).addPoint(s.end());
        switch (s) {
            .line => {},
            .arc => |a| return a.bounds(),
            .quad => |p| {
                inline for (.{ "x", "y" }) |axis| {
                    const a = @field(p[0], axis);
                    const c = @field(p[1], axis);
                    const e = @field(p[2], axis);
                    const den = a - 2 * c + e;
                    if (den != 0) {
                        const t = (a - c) / den;
                        if (t > 0 and t < 1) b = b.addPoint(quadAt(p, t));
                    }
                }
            },
            .cubic => |p| {
                inline for (.{ "x", "y" }) |axis| {
                    // Roots of the derivative: qa*t^2 + qb*t + qc = 0.
                    const p0 = @field(p[0], axis);
                    const p1 = @field(p[1], axis);
                    const p2 = @field(p[2], axis);
                    const p3 = @field(p[3], axis);
                    const qa = -p0 + 3 * p1 - 3 * p2 + p3;
                    const qb = 2 * (p0 - 2 * p1 + p2);
                    const qc = p1 - p0;
                    var roots: [2]f64 = undefined;
                    var n: usize = 0;
                    if (qa == 0) {
                        if (qb != 0) {
                            roots[0] = -qc / qb;
                            n = 1;
                        }
                    } else {
                        const disc = qb * qb - 4 * qa * qc;
                        if (disc >= 0) {
                            const r = @sqrt(disc);
                            roots[0] = (-qb + r) / (2 * qa);
                            roots[1] = (-qb - r) / (2 * qa);
                            n = 2;
                        }
                    }
                    for (roots[0..n]) |t| {
                        if (t > 0 and t < 1) b = b.addPoint(cubicAt(p, t));
                    }
                }
            },
            .conic => |c| {
                inline for (.{ "x", "y" }) |axis| {
                    // x(t) = N(t) / D(t); its extremes are where
                    // N'D - ND' = 0, a quadratic (the cubic terms cancel).
                    const a = @field(c.p[0], axis);
                    const m = @field(c.p[1], axis);
                    const e = @field(c.p[2], axis);
                    const n0 = a;
                    const n1 = -2 * a + 2 * c.w * m;
                    const n2 = a - 2 * c.w * m + e;
                    const d0: f64 = 1;
                    const d1 = -2 + 2 * c.w;
                    const d2 = 2 - 2 * c.w;
                    const qa = n2 * d1 - n1 * d2;
                    const qb = 2 * (n2 * d0 - n0 * d2);
                    const qc = n1 * d0 - n0 * d1;
                    var roots: [2]f64 = undefined;
                    var n: usize = 0;
                    if (@abs(qa) < 1e-15 * (@abs(qb) + @abs(qc) + 1e-300)) {
                        if (qb != 0) {
                            roots[0] = -qc / qb;
                            n = 1;
                        }
                    } else {
                        const disc = qb * qb - 4 * qa * qc;
                        if (disc >= 0) {
                            const rt = @sqrt(disc);
                            roots[0] = (-qb + rt) / (2 * qa);
                            roots[1] = (-qb - rt) / (2 * qa);
                            n = 2;
                        }
                    }
                    for (roots[0..n]) |t| {
                        if (t > 0 and t < 1) b = b.addPoint(c.at(t));
                    }
                }
            },
        }
        return b;
    }
};

/// `s` as segments without arcs: an arc as its exact conics (`Arc.conics`,
/// into `buf`), anything else itself. For code that reads conics but not
/// yet arcs.
pub fn withoutArcs(s: *const Segment, buf: *[4]Segment) []const Segment {
    return switch (s.*) {
        .arc => |a| a.conics(buf),
        else => s[0..1],
    };
}

fn quadAt(p: [3]Point, t: f64) Point {
    const u = 1 - t;
    return .{
        .x = u * u * p[0].x + 2 * u * t * p[1].x + t * t * p[2].x,
        .y = u * u * p[0].y + 2 * u * t * p[1].y + t * t * p[2].y,
    };
}

/// Cubic Bézier `p` at `t` (0 its start, 1 its end).
pub fn cubicAt(p: [4]Point, t: f64) Point {
    const u = 1 - t;
    return .{
        .x = u * u * u * p[0].x + 3 * u * u * t * p[1].x + 3 * u * t * t * p[2].x + t * t * t * p[3].x,
        .y = u * u * u * p[0].y + 3 * u * u * t * p[1].y + 3 * u * t * t * p[2].y + t * t * t * p[3].y,
    };
}

/// Cubic Bézier `p`'s derivative at `t` (its tangent, as long as its
/// speed).
pub fn cubicDeriv(p: [4]Point, t: f64) Point {
    const u = 1 - t;
    const a = 3 * u * u;
    const b = 6 * u * t;
    const c = 3 * t * t;
    return .{
        .x = a * (p[1].x - p[0].x) + b * (p[2].x - p[1].x) + c * (p[3].x - p[2].x),
        .y = a * (p[1].y - p[0].y) + b * (p[2].y - p[1].y) + c * (p[3].y - p[2].y),
    };
}

/// The t (0 to 1) of the point of cubic Bézier `p` nearest `q`: the best
/// of 64 samples, then Newton's steps on (B(t) - q)·B'(t) = 0.
pub fn cubicNearest(p: [4]Point, q: Point) f64 {
    const n = 64;
    var best: f64 = 0;
    var bd = std.math.inf(f64);
    for (0..n + 1) |i| {
        const t = @as(f64, @floatFromInt(i)) / n;
        const b = cubicAt(p, t);
        const d = (b.x - q.x) * (b.x - q.x) + (b.y - q.y) * (b.y - q.y);
        if (d < bd) {
            bd = d;
            best = t;
        }
    }
    var t = best;
    for (0..8) |_| {
        const b = cubicAt(p, t);
        const d1 = cubicDeriv(p, t);
        // The second derivative.
        const u = 1 - t;
        const d2: Point = .{
            .x = 6 * u * (p[2].x - 2 * p[1].x + p[0].x) + 6 * t * (p[3].x - 2 * p[2].x + p[1].x),
            .y = 6 * u * (p[2].y - 2 * p[1].y + p[0].y) + 6 * t * (p[3].y - 2 * p[2].y + p[1].y),
        };
        const f = (b.x - q.x) * d1.x + (b.y - q.y) * d1.y;
        const df = d1.x * d1.x + d1.y * d1.y + (b.x - q.x) * d2.x + (b.y - q.y) * d2.y;
        if (!(@abs(df) > 1e-18)) break;
        const next = std.math.clamp(t - f / df, 0, 1);
        if (@abs(next - t) < 1e-14) {
            t = next;
            break;
        }
        t = next;
    }
    const bt = cubicAt(p, t);
    const dt = (bt.x - q.x) * (bt.x - q.x) + (bt.y - q.y) * (bt.y - q.y);
    return if (dt <= bd) t else best;
}

/// The part of cubic Bézier `p` from `t0` to `t1` (t0 < t1), itself a
/// cubic Bézier (de Casteljau's subdivision, twice).
pub fn cubicPart(p: [4]Point, t0: f64, t1: f64) [4]Point {
    const right = cubicSplit(p, t0)[1];
    if (!(t0 < 1)) return .{ p[3], p[3], p[3], p[3] };
    return cubicSplit(right, std.math.clamp((t1 - t0) / (1 - t0), 0, 1))[0];
}

/// Cubic Bézier `p` cut at `t` into two.
pub fn cubicSplit(p: [4]Point, t: f64) [2][4]Point {
    const L = struct {
        fn lerp(a: Point, b: Point, k: f64) Point {
            return .{ .x = a.x + (b.x - a.x) * k, .y = a.y + (b.y - a.y) * k };
        }
    };
    const a = L.lerp(p[0], p[1], t);
    const b = L.lerp(p[1], p[2], t);
    const c = L.lerp(p[2], p[3], t);
    const d = L.lerp(a, b, t);
    const e = L.lerp(b, c, t);
    const f = L.lerp(d, e, t);
    return .{ .{ p[0], a, d, f }, .{ f, e, c, p[3] } };
}

/// Paths: segments joined end to end, optionally named (`wire.zig`).
/// What used to be a contour is a closed wire.
pub const wire = @import("wire.zig");
pub const Wire = wire.Wire;
pub const Name = wire.Name;
pub const Edge = wire.Edge;
pub const Vertex = wire.Vertex;

/// How closed wires fill the plane: by winding (nonzero: a point is in
/// when the wires round it do not cancel out) or by crossings (even-odd).
pub const FillRule = enum { nonzero, evenodd };

/// Closed wires filled together under a fill rule: one glyph, rule, drawn
/// mark or face set (what was an outline before 2026-12-07). Outer
/// boundaries run counter-clockwise and holes clockwise wherever Graven
/// makes one, so both rules agree while wires do not overlap; `fill` says
/// which is meant where they do. The booleans read their inputs as their
/// function says (`boolean.combine` even-odd, `combineNonzero` nonzero),
/// and their results satisfy both.
pub const Region = struct {
    wires: []const Wire,
    fill: FillRule = .nonzero,

    pub const blank: Region = .{ .wires = &.{} };

    /// The signed area under the nonzero rule, valid while contours do not
    /// overlap (holes wound opposite to their outer contour).
    pub fn signedArea(o: Region) f64 {
        var a: f64 = 0;
        for (o.wires) |c| a += c.signedArea();
        return a;
    }

    pub fn bounds(o: Region) Box {
        var b = Box.empty;
        for (o.wires) |c| b = b.join(c.bounds());
        return b;
    }

    /// A copy with every point transformed, allocated from `gpa`.
    pub fn transformed(o: Region, gpa: std.mem.Allocator, m: Affine) !Region {
        const contours = try gpa.alloc(Wire, o.wires.len);
        for (o.wires, contours) |src, *dst| {
            const segs = try gpa.alloc(Segment, src.segments.len);
            for (src.segments, segs) |s, *d| d.* = s.transformed(m);
            dst.* = .{ .segments = segs, .names = src.names };
        }
        return .{ .wires = contours, .fill = o.fill };
    }
};

const testing = std.testing;

fn pt(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
}

test "areas of lines, quadratics and cubics are exact" {
    // Unit square, counter-clockwise.
    const square = [_]Segment{
        .{ .line = .{ pt(0, 0), pt(1, 0) } },
        .{ .line = .{ pt(1, 0), pt(1, 1) } },
        .{ .line = .{ pt(1, 1), pt(0, 1) } },
        .{ .line = .{ pt(0, 1), pt(0, 0) } },
    };
    try testing.expectEqual(@as(f64, 1), (Wire{ .segments = &square }).signedArea());

    // Arch over a base of 600 with control 600 high: 2/3 * 600 * 300.
    const arch_q = [_]Segment{
        .{ .line = .{ pt(50, 0), pt(650, 0) } },
        .{ .quad = .{ pt(650, 0), pt(350, 600), pt(50, 0) } },
    };
    try testing.expectEqual(@as(f64, 120000), (Wire{ .segments = &arch_q }).signedArea());

    // The same arch raised to a cubic gives the same area.
    const arch_c = [_]Segment{
        .{ .line = .{ pt(50, 0), pt(650, 0) } },
        .{ .cubic = .{ pt(650, 0), pt(450, 400), pt(250, 400), pt(50, 0) } },
    };
    try testing.expectEqual(@as(f64, 120000), (Wire{ .segments = &arch_c }).signedArea());
}

test "curve bounds use the curve's extremes, not its control points" {
    const q: Segment = .{ .quad = .{ pt(650, 0), pt(350, 600), pt(50, 0) } };
    const b = q.bounds();
    try testing.expectEqual(@as(f64, 300), b.y1); // apex at half the control height
    try testing.expectEqual(@as(f64, 50), b.x0);
    try testing.expectEqual(@as(f64, 650), b.x1);

    const c: Segment = .{ .cubic = .{ pt(650, 0), pt(450, 400), pt(250, 400), pt(50, 0) } };
    try testing.expectApproxEqAbs(@as(f64, 300), c.bounds().y1, 1e-9);
}

test "arcs are exact conics: a circle's area and bounds, kept through a transform" {
    var buf: [4]Segment = undefined;
    const circle = arc(pt(3, -2), 5, 0, 2 * std.math.pi, &buf);
    try testing.expectEqual(@as(usize, 4), circle.len);
    const c: Wire = .{ .segments = circle };
    try testing.expect(c.isClosed() or @abs(circle[3].end().x - circle[0].start().x) < 1e-12);
    try testing.expectApproxEqAbs(std.math.pi * 25, c.signedArea(), 1e-9);
    const b = c.bounds();
    try testing.expectApproxEqAbs(@as(f64, -2), b.x0, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 8), b.x1, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 3), b.y1, 1e-9);
    // Every point on it is on the circle, not near it.
    for (circle) |s| for (0..11) |k| {
        const q = s.at(@as(f64, @floatFromInt(k)) / 10);
        try testing.expectApproxEqAbs(@as(f64, 5), @sqrt((q.x - 3) * (q.x - 3) + (q.y + 2) * (q.y + 2)), 1e-12);
    };
    // Stretched to an ellipse, its area scales with the map.
    const m: Affine = .{ .a = 2, .d = 0.5, .b = 0, .c = 0 };
    var area: f64 = 0;
    for (circle) |s| area += s.transformed(m).areaTerm();
    try testing.expectApproxEqAbs(std.math.pi * 25, area, 1e-9);
    // A half circle turned clockwise: two pieces, negative area.
    var half_buf: [4]Segment = undefined;
    const half = arc(pt(0, 0), 1, std.math.pi, -std.math.pi, &half_buf);
    try testing.expectEqual(@as(usize, 2), half.len);
    var ha: f64 = 0;
    for (half) |s| ha += s.areaTerm();
    ha += (Segment{ .line = .{ half[1].end(), half[0].start() } }).areaTerm();
    try testing.expectApproxEqAbs(-std.math.pi / 2.0, ha, 1e-12);
    // The ellipse of a quarter: its centre and radii.
    const e = circle[0].conic.ellipse();
    try testing.expectApproxEqAbs(@as(f64, 3), e.centre.x, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -2), e.centre.y, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 5), @sqrt(e.a.x * e.a.x + e.a.y * e.a.y), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 5), @sqrt(e.b.x * e.b.x + e.b.y * e.b.y), 1e-12);
}

test "affine composition applies left to right" {
    const m = Affine.scale(2).then(Affine.translate(10, 0));
    const p = m.apply(pt(1, 1));
    try testing.expectEqual(@as(f64, 12), p.x);
    try testing.expectEqual(@as(f64, 2), p.y);
    try testing.expect(!m.mirrors());
    try testing.expect((Affine{ .a = -1 }).mirrors());
}

test {
    _ = boolean;
    _ = arclength;
}

test "an arc's pieces are counted to a tolerance far under what an f64 holds of its radius" {
    const a: Arc = .circle(.{ .x = 0, .y = 0 }, 50, 0, 2 * std.math.pi);
    try testing.expect(a.steps(1e-3) > 100);
    try testing.expect(a.steps(1e-18) >= a.steps(1e-9));
    _ = a.steps(1e-300);
}

//! Pieces of a sketch's curves (the owner, 2026-11-26): the part of a
//! segment, line, ray, circle or arc between two of its cuts, which are
//! its own ends, the points lying on it, and where other curves cross it.
//! A piece is chosen by where it is (`pieceAt`), or as one of the pieces
//! around an area (`loopAround`), a connected path closing it.
//!
//! What is chosen (`Found`) names its cuts as they are now: a point, or
//! a crossing with another curve. When a tool is applied to it (ink, a
//! fill), `attach` makes it lasting (`Piece`): a crossing becomes a point
//! held on both curves by constraints, and a point lying on the curve by
//! chance is held on it, so the piece follows the sketch as it changes.
//! A `Piece` names only geometry and points; what it covers is worked out
//! from them each time (`appendSegments`).

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Geometry = root.Geometry;
const PointRef = root.PointRef;
const Part = root.Part;
const PolarGrid = root.geometry.PolarGrid;
const last = root.geometry.last;

/// How near counts as on, mm.
pub const eps = 1e-6;

/// Part of a curve between two points on it (`geometry.Piece`).
pub const Piece = root.geometry.Piece;

/// Where a piece ends, as chosen: a point (a curve's own end, or a point
/// lying on it), or where another curve crosses it, near `at`.
pub const Cut = union(enum) {
    point: PointRef,
    cross: struct {
        pub const _fields = .{ .other = .{ .index_of = root.Geometry } };
        other: GeomId,
        other_part: Part = .{},
        at: Point,
    },
};

/// A piece as chosen: its curve, and its cuts in the curve's direction
/// (counter-clockwise round a circle or arc); whole when it has none.
pub const Found = struct {
    pub const _fields = .{ .geom = .{ .index_of = root.Geometry } };
    geom: GeomId,
    part: Part = .{},
    from: ?Cut = null,
    to: ?Cut = null,

    pub fn whole(f: Found) bool {
        return f.from == null or f.to == null;
    }
};

/// A curve as a carrier with a parameter: straight (from `p` along unit
/// `d`, between `t0` and `t1`, either maybe infinite) or round (about
/// `c`, radius `r`, angles from `a0` counter-clockwise, up to `sweep`;
/// a full turn for a circle).
const Carrier = union(enum) {
    straight: struct { p: Point, d: Point, t0: f64, t1: f64 },
    round: struct { c: Point, r: f64, a0: f64, sweep: f64, closed: bool },
    /// An ellipse, or an arc of it: c + u cos(a0 + t) + v sin(a0 + t), u
    /// and v its semi-axes (v a quarter turn counter-clockwise from u), t
    /// from 0 through `sweep`.
    oval: struct { c: Point, u: Point, v: Point, a0: f64, sweep: f64, closed: bool },
    /// A cubic Bézier curve, its control points `p`, t from 0 to 1.
    bez: struct { p: [4]Point },

    /// Round or oval: its parameter an angle.
    fn turns(k: Carrier) bool {
        return k == .round or k == .oval;
    }

    /// How far a round or oval one turns (straight: 0).
    fn sweepOf(k: Carrier) f64 {
        return switch (k) {
            .straight => 0,
            .round => |r| r.sweep,
            .oval => |o| o.sweep,
            .bez => 1,
        };
    }

    /// Point `q` in an oval's own frame, its semi-axes 1.
    fn unit(o: @FieldType(Carrier, "oval"), q: Point) Point {
        const d: Point = .{ .x = q.x - o.c.x, .y = q.y - o.c.y };
        return .{ .x = (d.x * o.u.x + d.y * o.u.y) / (o.u.x * o.u.x + o.u.y * o.u.y), .y = (d.x * o.v.x + d.y * o.v.y) / (o.v.x * o.v.x + o.v.y * o.v.y) };
    }

    /// Signed, roughly how far `q` is off it (round or oval; inside
    /// negative); straight: across it.
    fn side(k: Carrier, q: Point) f64 {
        return switch (k) {
            .straight => |st| (q.x - st.p.x) * st.d.y - (q.y - st.p.y) * st.d.x,
            .round => |r| std.math.hypot(q.x - r.c.x, q.y - r.c.y) - r.r,
            .oval => |o| blk: {
                const w = unit(o, q);
                break :blk (std.math.hypot(w.x, w.y) - 1) * @sqrt(std.math.hypot(o.u.x, o.u.y) * std.math.hypot(o.v.x, o.v.y));
            },
            // Across its tangent at the nearest point of it.
            .bez => |b| blk: {
                const t = geom.cubicNearest(b.p, q);
                const at_ = geom.cubicAt(b.p, t);
                const d = bezDir(b.p, t);
                break :blk (q.x - at_.x) * d.y - (q.y - at_.y) * d.x;
            },
        };
    }

    fn at(k: Carrier, t: f64) Point {
        return switch (k) {
            .straight => |s| .{ .x = s.p.x + s.d.x * t, .y = s.p.y + s.d.y * t },
            .round => |r| .{ .x = r.c.x + r.r * @cos(r.a0 + t), .y = r.c.y + r.r * @sin(r.a0 + t) },
            .oval => |o| .{ .x = o.c.x + o.u.x * @cos(o.a0 + t) + o.v.x * @sin(o.a0 + t), .y = o.c.y + o.u.y * @cos(o.a0 + t) + o.v.y * @sin(o.a0 + t) },
            .bez => |b| geom.cubicAt(b.p, t),
        };
    }

    /// The parameter of the point on it nearest `q` (its carrier's, not
    /// held to its range; round: in [0, 2π)).
    fn param(k: Carrier, q: Point) f64 {
        return switch (k) {
            .straight => |s| (q.x - s.p.x) * s.d.x + (q.y - s.p.y) * s.d.y,
            .round => |r| wrap(std.math.atan2(q.y - r.c.y, q.x - r.c.x) - r.a0),
            .oval => |o| wrap(root.ellipseParam(o.c, o.u, o.v, q) - o.a0),
            .bez => |b| geom.cubicNearest(b.p, q),
        };
    }

    /// The direction of travel at `t` (increasing t).
    fn tangent(k: Carrier, t: f64) Point {
        return switch (k) {
            .straight => |s| s.d,
            .round => |r| .{ .x = -@sin(r.a0 + t), .y = @cos(r.a0 + t) },
            .oval => |o| blk: {
                const x = -o.u.x * @sin(o.a0 + t) + o.v.x * @cos(o.a0 + t);
                const y = -o.u.y * @sin(o.a0 + t) + o.v.y * @cos(o.a0 + t);
                const l = std.math.hypot(x, y);
                break :blk .{ .x = x / l, .y = y / l };
            },
            .bez => |b| bezDir(b.p, t),
        };
    }

    /// Whether parameter `t` is within its range (`tol` mm).
    fn within(k: Carrier, t: f64, tol: f64) bool {
        return switch (k) {
            .straight => |s| t >= s.t0 - tol and t <= s.t1 + tol,
            .round => |r| r.closed or t <= r.sweep + tol / r.r or t >= 2 * std.math.pi - tol / r.r,
            .oval => |o| blk: {
                const rmin = @min(std.math.hypot(o.u.x, o.u.y), std.math.hypot(o.v.x, o.v.y));
                break :blk o.closed or t <= o.sweep + tol / rmin or t >= 2 * std.math.pi - tol / rmin;
            },
            // Its parameter is always on it.
            .bez => t >= -1e-9 and t <= 1 + 1e-9,
        };
    }

    /// How far `q` is from the carrier (the whole line or circle).
    fn off(k: Carrier, q: Point) f64 {
        return switch (k) {
            .straight => |s| @abs((q.x - s.p.x) * s.d.y - (q.y - s.p.y) * s.d.x),
            .round => |r| @abs(std.math.hypot(q.x - r.c.x, q.y - r.c.y) - r.r),
            .oval => @abs(k.side(q)),
            .bez => |b| blk: {
                const at_ = geom.cubicAt(b.p, geom.cubicNearest(b.p, q));
                break :blk std.math.hypot(q.x - at_.x, q.y - at_.y);
            },
        };
    }

    fn closed(k: Carrier) bool {
        return switch (k) {
            .straight => false,
            .round => |r| r.closed,
            .oval => |o| o.closed,
            .bez => false,
        };
    }

    /// The point of it (within its range) nearest `q`.
    fn nearest(k: Carrier, q: Point) Point {
        switch (k) {
            .straight => |st| return k.at(std.math.clamp(k.param(q), st.t0, st.t1)),
            .bez => return k.at(k.param(q)),
            .round, .oval => {
                const t = k.param(q);
                if (k.closed() or t <= k.sweepOf()) return k.at(t);
                // Past its end: the nearer end.
                const e0 = k.at(0);
                const e1 = k.at(k.sweepOf());
                return if (std.math.hypot(e0.x - q.x, e0.y - q.y) < std.math.hypot(e1.x - q.x, e1.y - q.y)) e0 else e1;
            },
        }
    }
};

/// A Bézier curve's direction of travel at `t`, unit (where its speed is
/// nought, at a handle drawn onto its end: along its chord).
fn bezDir(p: [4]Point, t: f64) Point {
    var d = geom.cubicDeriv(p, t);
    var l = std.math.hypot(d.x, d.y);
    if (!(l > 1e-12)) {
        d = geom.cubicDeriv(p, std.math.clamp(t, 1e-3, 1 - 1e-3));
        l = std.math.hypot(d.x, d.y);
    }
    if (!(l > 1e-12)) {
        d = .{ .x = p[3].x - p[0].x, .y = p[3].y - p[0].y };
        l = std.math.hypot(d.x, d.y);
    }
    if (!(l > 1e-12)) return .{ .x = 1, .y = 0 };
    return .{ .x = d.x / l, .y = d.y / l };
}

fn wrap(t: f64) f64 {
    const tau = 2 * std.math.pi;
    var x = @mod(t, tau);
    if (x < 0) x += tau;
    if (x >= tau) x -= tau;
    return x;
}

fn val(s: *const Sketch, p: root.Pt) Point {
    return .{ .x = s.vars.items[p.x], .y = s.vars.items[p.y] };
}

/// Curve `g` as a carrier; null for a point or what is not a curve.
fn carrier(s: *const Sketch, g: Geometry) ?Carrier {
    const inf = std.math.inf(f64);
    switch (g.kind) {
        .segment => |sg| {
            const a = val(s, sg.a);
            const b = val(s, sg.b);
            const len = std.math.hypot(b.x - a.x, b.y - a.y);
            if (!(len > eps)) return null;
            return .{ .straight = .{ .p = a, .d = .{ .x = (b.x - a.x) / len, .y = (b.y - a.y) / len }, .t0 = 0, .t1 = len } };
        },
        .line => |ln| {
            const th = s.vars.items[ln.theta];
            const rho = s.vars.items[ln.rho];
            return .{ .straight = .{ .p = .{ .x = rho * @cos(th), .y = rho * @sin(th) }, .d = .{ .x = -@sin(th), .y = @cos(th) }, .t0 = -inf, .t1 = inf } };
        },
        .ray => |ry| {
            const ang = s.vars.items[ry.angle];
            return .{ .straight = .{ .p = val(s, ry.o), .d = .{ .x = @cos(ang), .y = @sin(ang) }, .t0 = 0, .t1 = inf } };
        },
        .circle => |c| {
            const r = s.vars.items[c.r];
            if (!(r > eps)) return null;
            return .{ .round = .{ .c = val(s, c.c), .r = r, .a0 = 0, .sweep = 2 * std.math.pi, .closed = true } };
        },
        .arc => |ar| {
            const c = val(s, ar.c);
            const p0 = val(s, ar.a);
            const p1 = val(s, ar.b);
            const r = std.math.hypot(p0.x - c.x, p0.y - c.y);
            if (!(r > eps)) return null;
            const a0 = std.math.atan2(p0.y - c.y, p0.x - c.x);
            var sweep = wrap(std.math.atan2(p1.y - c.y, p1.x - c.x) - a0);
            if (sweep <= 0) sweep = 2 * std.math.pi;
            return .{ .round = .{ .c = c, .r = r, .a0 = a0, .sweep = sweep, .closed = false } };
        },
        .ellipse => |e| {
            const f = s.ellipseFrame(e);
            if (!(std.math.hypot(f.u.x, f.u.y) > eps) or !(std.math.hypot(f.v.x, f.v.y) > eps)) return null;
            return .{ .oval = .{ .c = f.c, .u = f.u, .v = f.v, .a0 = f.t0, .sweep = f.sweep, .closed = e.ends == null } };
        },
        .bezier => |bz| {
            const p = s.bezierPoints(bz);
            var span: f64 = 0;
            for (p[1..]) |q| span = @max(span, std.math.hypot(q.x - p[0].x, q.y - p[0].y));
            if (!(span > eps)) return null;
            return .{ .bez = .{ .p = p } };
        },
        // A macro's sections are not pieces yet (they have no IDs of
        // their own to choose).
        .point, .affine, .polar_grid, .tessellation => return null,
    }
}

/// A curve of the sketch: a geometry, or one of a macro's curves by its
/// index (a polar grid's ring or border).
pub const Curve = struct {
    pub const _fields = .{ .geom = .{ .index_of = root.Geometry } };
    geom: GeomId,
    part: Part = .{},
};

/// Curve `c` as a carrier; null when it is none (now).
fn curveCarrier(s: *const Sketch, c: Curve) ?Carrier {
    if (c.geom >= s.geometry.items.len) return null;
    const g = s.geometry.items[c.geom];
    if (g.removed or g.reference) return null;
    if (c.part.isWhole()) return if (isCurve(g)) carrier(s, g) else null;
    return switch (g.kind) {
        .polar_grid => |pg| gridCarrier(s, pg, c.part),
        else => null,
    };
}

/// A polar grid's ring (round, across its sweep, counter-clockwise from
/// its smaller angle) or border (straight, outwards from its smaller
/// radius).
fn gridCarrier(s: *const Sketch, pg: PolarGrid, part: Part) ?Carrier {
    const v = s.vars.items;
    const c = val(s, pg.c);
    switch (part.role) {
        .whole => return null,
        .ring => {
            const j = PolarGrid.index(part.k, pg.rings) orelse return null;
            const r = @abs(pg.radius(v, j));
            if (!(r > eps)) return null;
            if (pg.full(v)) return .{ .round = .{ .c = c, .r = r, .a0 = 0, .sweep = 2 * std.math.pi, .closed = true } };
            const sw = pg.sweep(v);
            if (!(@abs(sw) > 1e-12)) return null;
            return .{ .round = .{ .c = c, .r = r, .a0 = if (sw > 0) v[pg.t[0]] else v[pg.t[0]] + sw, .sweep = @abs(sw), .closed = false } };
        },
        .border => {
            const i = PolarGrid.index(part.k, pg.cols) orelse return null;
            const t = pg.angle(v, i);
            const d: Point = .{ .x = @cos(t), .y = @sin(t) };
            // A dial's tick runs in to its own inner ring.
            const r1 = pg.radius(v, pg.innerRing(i));
            const lo = @min(v[pg.r[0]], r1);
            const hi = @max(v[pg.r[0]], r1);
            if (!(hi - lo > eps)) return null;
            return .{ .straight = .{ .p = .{ .x = c.x + d.x * lo, .y = c.y + d.y * lo }, .d = d, .t0 = 0, .t1 = hi - lo } };
        },
    }
}

/// Index `i` of a run of `n`, the last as `last` (it stays the last).
fn runIndex(i: usize, n: u32) u32 {
    return if (i == n) last else @intCast(i);
}

/// Every curve of the sketch whose pieces can be chosen: its curves, and
/// each polar grid's rings and borders (one border where a full turn
/// closes). Allocated from `a`.
pub fn curves(s: *const Sketch, a: Allocator) Allocator.Error![]Curve {
    var out: std.ArrayList(Curve) = .empty;
    for (s.geometry.items, 0..) |g, gi| {
        const id: GeomId = @intCast(gi);
        if (isCurve(g)) {
            try out.append(a, .{ .geom = id });
            continue;
        }
        if (g.removed or g.reference) continue;
        switch (g.kind) {
            .polar_grid => |pg| {
                for (0..pg.rings + 1) |j| {
                    // A dial's labels' ring is where they sit, not a curve.
                    if (pg.dial != null and j == pg.rings) continue;
                    const c: Curve = .{ .geom = id, .part = .{ .role = .ring, .k = runIndex(j, pg.rings) } };
                    if (curveCarrier(s, c) != null) try out.append(a, c);
                }
                const nb: usize = if (pg.full(s.vars.items)) pg.cols else pg.cols + 1;
                for (0..nb) |i| {
                    const c: Curve = .{ .geom = id, .part = .{ .role = .border, .k = runIndex(i, pg.cols) } };
                    if (curveCarrier(s, c) != null) try out.append(a, c);
                }
            },
            else => {},
        }
    }
    return out.items;
}

/// The bind points along curve `c` of a macro (where its curves meet),
/// into `out`.
fn nodesOn(s: *const Sketch, a: Allocator, c: Curve, out: *std.ArrayList(PointRef)) Allocator.Error!void {
    const pg = switch (s.geometry.items[c.geom].kind) {
        .polar_grid => |x| x,
        else => return,
    };
    switch (c.part.role) {
        .whole => {},
        .ring => for (0..pg.cols + 1) |i| try out.append(a, .{ .geom = c.geom, .role = .node, .i = runIndex(i, pg.cols), .j = c.part.k }),
        .border => for (0..pg.rings + 1) |j| {
            // A dial's tick: the rings it reaches (from its outer one in
            // to its own inner end).
            if (pg.dial != null) {
                const v = s.vars.items;
                const i = PolarGrid.index(c.part.k, pg.cols) orelse return;
                const r0 = v[pg.r[0]];
                const r1 = pg.radius(v, pg.innerRing(i));
                const rj = pg.radius(v, @intCast(j));
                if (j == pg.rings or rj < @min(r0, r1) - eps or rj > @max(r0, r1) + eps) continue;
            }
            try out.append(a, .{ .geom = c.geom, .role = .node, .i = c.part.k, .j = runIndex(j, pg.rings) });
        },
    }
}

/// A curve near a place: where on it, and how far.
pub const Near = struct { curve: Curve, at: Point, d: f64 };

/// The curve of macro `g` nearest `q`, and how far (none: not a macro).
pub fn nearestPart(s: *const Sketch, a: Allocator, g: GeomId, q: Point) Allocator.Error!?Near {
    if (g >= s.geometry.items.len or s.geometry.items[g].kind != .polar_grid) return null;
    var best: ?Near = null;
    for (try curves(s, a)) |c| {
        if (c.geom != g) continue;
        const k = curveCarrier(s, c) orelse continue;
        const at = k.nearest(q);
        const d = std.math.hypot(at.x - q.x, at.y - q.y);
        if (best == null or d < best.?.d) best = .{ .curve = c, .at = at, .d = d };
    }
    return best;
}

/// The point of curve `g` nearest `q`; null when it is no curve.
pub fn nearestOn(s: *const Sketch, g: GeomId, q: Point) ?Point {
    return (curveCarrier(s, .{ .geom = g }) orelse return null).nearest(q);
}

/// Whether `g` is a curve whose pieces can be chosen.
fn isCurve(g: Geometry) bool {
    if (g.removed or g.reference) return false;
    return switch (g.kind) {
        .segment, .line, .ray, .circle, .arc, .ellipse, .bezier => true,
        else => false,
    };
}

/// Where two carriers meet (within both ranges), at most four points.
fn meet(a: Carrier, b: Carrier, out: *[4]Point) usize {
    var cand: [4]Point = undefined;
    var n: usize = 0;
    if (a == .bez or b == .bez) {
        n = meetBez(a, b, &cand);
    } else if (a == .oval or b == .oval) {
        n = meetOval(a, b, &cand);
    } else switch (a) {
        .straight => |sa| switch (b) {
            .straight => |sb| {
                const den = sa.d.x * sb.d.y - sa.d.y * sb.d.x;
                if (@abs(den) < 1e-12) return 0;
                const t = ((sb.p.x - sa.p.x) * sb.d.y - (sb.p.y - sa.p.y) * sb.d.x) / den;
                cand[0] = a.at(t);
                n = 1;
            },
            .round => |rb| n = lineCircle(sa.p, sa.d, rb.c, rb.r, cand[0..2]),
            .oval, .bez => unreachable,
        },
        .oval, .bez => unreachable,
        .round => |ra| switch (b) {
            .straight => |sb| n = lineCircle(sb.p, sb.d, ra.c, ra.r, cand[0..2]),
            .oval, .bez => unreachable,
            .round => |rb| {
                const dx = rb.c.x - ra.c.x;
                const dy = rb.c.y - ra.c.y;
                const d = std.math.hypot(dx, dy);
                if (d < eps or d > ra.r + rb.r + eps or d < @abs(ra.r - rb.r) - eps) return 0;
                const x = (d * d + ra.r * ra.r - rb.r * rb.r) / (2 * d);
                const h2 = ra.r * ra.r - x * x;
                const h = if (h2 > 0) @sqrt(h2) else 0;
                const mx = ra.c.x + dx * x / d;
                const my = ra.c.y + dy * x / d;
                cand[0] = .{ .x = mx - dy * h / d, .y = my + dx * h / d };
                n = 1;
                if (h > eps) {
                    cand[1] = .{ .x = mx + dy * h / d, .y = my - dx * h / d };
                    n = 2;
                }
            },
        },
    }
    var k: usize = 0;
    for (cand[0..n]) |p| {
        if (!a.within(a.param(p), eps) or !b.within(b.param(p), eps)) continue;
        out[k] = p;
        k += 1;
    }
    return k;
}

/// Where a Bézier curve meets another carrier: where the other's signed
/// distance changes sign along the curve (sampled, then halved down),
/// kept only where the point is on the other too (a Bézier's distance
/// changes sign past its ends as well). A touch without crossing is
/// missed.
fn meetBez(a: Carrier, b: Carrier, out: *[4]Point) usize {
    const along = if (a == .bez) a else b;
    const other = if (a == .bez) b else a;
    const steps = 128;
    var n: usize = 0;
    var t0: f64 = 0;
    var f0 = other.side(along.at(0));
    for (1..steps + 1) |i| {
        const t1 = @as(f64, @floatFromInt(i)) / steps;
        const f1 = other.side(along.at(t1));
        if ((f0 <= 0) != (f1 <= 0) and n < out.len) {
            var lo = t0;
            var hi = t1;
            var flo = f0;
            for (0..60) |_| {
                const mid = (lo + hi) / 2;
                const fm = other.side(along.at(mid));
                if ((fm <= 0) == (flo <= 0)) {
                    lo = mid;
                    flo = fm;
                } else hi = mid;
            }
            const p = along.at((lo + hi) / 2);
            if (other.off(p) < 1e-6) {
                out[n] = p;
                n += 1;
            }
        }
        t0 = t1;
        f0 = f1;
    }
    return n;
}

/// Where an oval meets another carrier (unbounded; `meet` holds them to
/// their ranges): a line exactly, in the oval's own frame where it is a
/// unit circle; a circle or another oval where one's signed distance off
/// the other changes sign along it (sampled, then halved down), so a
/// touch without crossing is missed.
fn meetOval(a: Carrier, b: Carrier, out: *[4]Point) usize {
    if (a == .straight or b == .straight) {
        const st = if (a == .straight) a.straight else b.straight;
        const o = if (a == .oval) a.oval else b.oval;
        const p = Carrier.unit(o, st.p);
        const q = Carrier.unit(o, .{ .x = st.p.x + st.d.x, .y = st.p.y + st.d.y });
        const dl = std.math.hypot(q.x - p.x, q.y - p.y);
        if (!(dl > 1e-15)) return 0;
        var local: [2]Point = undefined;
        const n = lineCircle(p, .{ .x = (q.x - p.x) / dl, .y = (q.y - p.y) / dl }, .{ .x = 0, .y = 0 }, 1, &local);
        for (local[0..n], 0..) |w, i| out[i] = .{ .x = o.c.x + o.u.x * w.x + o.v.x * w.y, .y = o.c.y + o.u.y * w.x + o.v.y * w.y };
        return n;
    }
    // Along the oval (b, or a when b is round), against the other.
    const along = if (b == .oval) b else a;
    const other = if (b == .oval) a else b;
    const steps = 360;
    var n: usize = 0;
    var t0: f64 = 0;
    var f0 = other.side(along.at(0));
    for (1..steps + 1) |i| {
        const t1 = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / steps;
        const f1 = other.side(along.at(t1));
        if ((f0 <= 0) != (f1 <= 0) and n < out.len) {
            var lo = t0;
            var hi = t1;
            var flo = f0;
            for (0..60) |_| {
                const mid = (lo + hi) / 2;
                const fm = other.side(along.at(mid));
                if ((fm <= 0) == (flo <= 0)) {
                    lo = mid;
                    flo = fm;
                } else hi = mid;
            }
            out[n] = along.at((lo + hi) / 2);
            n += 1;
        }
        t0 = t1;
        f0 = f1;
    }
    return n;
}

fn lineCircle(p: Point, d: Point, c: Point, r: f64, out: *[2]Point) usize {
    // |p + t d - c| = r, d a unit vector.
    const fx = p.x - c.x;
    const fy = p.y - c.y;
    const b = fx * d.x + fy * d.y;
    const cc = fx * fx + fy * fy - r * r;
    const disc = b * b - cc;
    if (disc < -eps * r) return 0;
    const sq = if (disc > 0) @sqrt(disc) else 0;
    out[0] = .{ .x = p.x + d.x * (-b - sq), .y = p.y + d.y * (-b - sq) };
    if (sq * sq < eps * eps) return 1;
    out[1] = .{ .x = p.x + d.x * (-b + sq), .y = p.y + d.y * (-b + sq) };
    return 2;
}

/// A cut on a curve: where, its parameter, and what it is.
pub const CutAt = struct { t: f64, at: Point, cut: Cut };

/// The points of a geometry that a curve can be cut at: a point, a
/// segment's or arc's ends, a ray's origin (not centres).
fn endsOf(g: Geometry, id: GeomId, buf: *[2]PointRef) []PointRef {
    switch (g.kind) {
        .point => {
            buf[0] = .{ .geom = id, .role = .point };
            return buf[0..1];
        },
        .segment, .arc => {
            buf[0] = .{ .geom = id, .role = .start };
            buf[1] = .{ .geom = id, .role = .end };
            return buf[0..2];
        },
        .bezier => {
            buf[0] = .{ .geom = id, .role = .start };
            buf[1] = .{ .geom = id, .role = .end };
            return buf[0..2];
        },
        .ellipse => |e| {
            if (e.ends == null) return buf[0..0];
            buf[0] = .{ .geom = id, .role = .start };
            buf[1] = .{ .geom = id, .role = .end };
            return buf[0..2];
        },
        .ray => {
            buf[0] = .{ .geom = id, .role = .origin };
            return buf[0..1];
        },
        else => return buf[0..0],
    }
}

/// Curve `g`'s cuts, in order along it: its own ends, the points on it,
/// the crossings of other curves (one cut where several meet, a point
/// before a crossing). Allocated from `a`.
pub fn cutsOn(s: *const Sketch, a: Allocator, g: GeomId) Allocator.Error![]CutAt {
    return cutsOnCurve(s, a, .{ .geom = g });
}

/// As `cutsOn`, for any curve (a macro's ring or border: its bind points
/// are its own cuts).
pub fn cutsOnCurve(s: *const Sketch, a: Allocator, cv: Curve) Allocator.Error![]CutAt {
    const g = cv.geom;
    if (g >= s.geometry.items.len) return &.{};
    const geo = s.geometry.items[g];
    const k = curveCarrier(s, cv) orelse return &.{};
    var list: std.ArrayList(CutAt) = .empty;
    // Its own ends first, so they win at the same place.
    var buf: [2]PointRef = undefined;
    var own: std.ArrayList(PointRef) = .empty;
    if (cv.part.isWhole()) try own.appendSlice(a, endsOf(geo, g, &buf)) else try nodesOn(s, a, cv, &own);
    for (own.items) |r| {
        const p = s.point(r) catch continue;
        var t = k.param(p);
        // An open round one's start read as a turn round.
        if (k.turns() and !k.closed() and t > k.sweepOf() and k.off(p) < eps and std.math.hypot(p.x - k.at(0).x, p.y - k.at(0).y) < eps) t = 0;
        try list.append(a, .{ .t = t, .at = p, .cut = .{ .point = r } });
    }
    if ((geo.kind == .arc or geo.kind == .ellipse or geo.kind == .bezier) and cv.part.isWhole() and list.items.len == 2) {
        list.items[0].t = 0;
        list.items[1].t = k.sweepOf();
    }
    try othersOn(s, a, g, k, &list);
    // In order along it, then one cut per place (the first: an end, a
    // point, before a crossing).
    const items = list.items;
    var order = try a.alloc(usize, items.len);
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, @as([]const CutAt, items), struct {
        fn lt(it: []const CutAt, x: usize, y: usize) bool {
            if (it[x].t != it[y].t) return it[x].t < it[y].t;
            return x < y;
        }
    }.lt);
    var out: std.ArrayList(CutAt) = .empty;
    for (order) |i| {
        const c = items[i];
        var dup = false;
        for (out.items) |*o| if (std.math.hypot(o.at.x - c.at.x, o.at.y - c.at.y) < eps) {
            dup = true;
            // A point wins over a crossing, whichever came first along it.
            if (o.cut == .cross and c.cut == .point) o.cut = c.cut;
        };
        if (!dup) try out.append(a, c);
    }
    _ = &order;
    return out.items;
}

/// Where the sketch's other curves and points lie on or cross carrier `k`
/// (curve `g`'s, or its line or circle run on past its ends), into `list`.
fn othersOn(s: *const Sketch, a: Allocator, g: GeomId, k: Carrier, list: *std.ArrayList(CutAt)) Allocator.Error!void {
    var buf: [2]PointRef = undefined;
    for (s.geometry.items, 0..) |o, oi| {
        if (oi == g or o.removed or o.reference) continue;
        for (endsOf(o, @intCast(oi), &buf)) |r| {
            const p = s.point(r) catch continue;
            if (k.off(p) > eps) continue;
            const t = k.param(p);
            if (!k.within(t, eps)) continue;
            try list.append(a, .{ .t = t, .at = p, .cut = .{ .point = r } });
        }
    }
    for (try curves(s, a)) |o| {
        // A macro's own curves meet at its bind points, cuts already.
        if (o.geom == g) continue;
        const ko = curveCarrier(s, o) orelse continue;
        var pts: [4]Point = undefined;
        for (pts[0..meet(k, ko, &pts)]) |p| try list.append(a, .{ .t = k.param(p), .at = p, .cut = .{ .cross = .{ .other = o.geom, .other_part = o.part, .at = p } } });
    }
}

/// The next place past an end of curve `g` (`from_end`: its end, else its
/// start) where another curve crosses it, or a point lies on it, were it
/// run on: a segment along its line, an arc round its circle or ellipse.
/// Null when nothing is met. `error.NotACurve` for what has no ends to
/// run on (a circle, a line, a Bézier curve: its shape past its ends is
/// not given).
pub fn beyond(s: *const Sketch, a: Allocator, g: GeomId, from_end: bool) Error!?CutAt {
    if (g >= s.geometry.items.len or !isCurve(s.geometry.items[g])) return error.NotACurve;
    const inf = std.math.inf(f64);
    const own = carrier(s, s.geometry.items[g]) orelse return error.NotACurve;
    if (own.closed()) return error.NotACurve;
    var k = own;
    switch (k) {
        .straight => |*st| {
            if (s.geometry.items[g].kind != .segment) return error.NotACurve;
            st.t0 = -inf;
            st.t1 = inf;
        },
        inline .round, .oval => |*r| r.closed = true,
        .bez => return error.NotACurve,
    }
    var list: std.ArrayList(CutAt) = .empty;
    try othersOn(s, a, g, k, &list);
    var best: ?CutAt = null;
    var best_d = inf;
    const tip = own.at(if (own == .straight and !from_end) 0 else if (own == .straight) own.straight.t1 else if (from_end) own.sweepOf() else 0);
    for (list.items) |c| {
        const d = switch (own) {
            .straight => |st| if (from_end) c.t - st.t1 else -c.t,
            else => if (c.t <= own.sweepOf()) -1 else if (from_end) c.t - own.sweepOf() else 2 * std.math.pi - c.t,
        };
        if (!(d > 0) or std.math.hypot(c.at.x - tip.x, c.at.y - tip.y) < eps) continue;
        // A point before a crossing at the same place.
        const same = if (best) |b| std.math.hypot(c.at.x - b.at.x, c.at.y - b.at.y) < eps else false;
        if (same and !(best.?.cut == .cross and c.cut == .point)) continue;
        if (same or d < best_d) {
            best = c;
            best_d = d;
        }
    }
    return best;
}

/// Curve `g`'s segments from `p0` to `p1`, both on it or on it run on
/// past its ends (what extending it would add).
pub fn runSegments(s: *const Sketch, a: Allocator, g: GeomId, p0: Point, p1: Point, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    if (g >= s.geometry.items.len) return;
    const k = carrier(s, s.geometry.items[g]) orelse return;
    try between(a, k, p0, p1, out);
}

pub const Error = Allocator.Error || error{ NotACurve, Unbounded };

/// The piece of curve `g` at `q` (near it): between the cuts either side.
/// Whole when the curve has no cut inside it (a circle with fewer than
/// two). `error.Unbounded` for the endless part of a line or ray. On a
/// macro, of its curve nearest `q`.
pub fn pieceAt(s: *const Sketch, a: Allocator, g: GeomId, q: Point) Error!Found {
    if (g < s.geometry.items.len and s.geometry.items[g].kind == .polar_grid) {
        const n = (try nearestPart(s, a, g, q)) orelse return error.NotACurve;
        return pieceOn(s, a, n.curve, q);
    }
    if (g >= s.geometry.items.len or !isCurve(s.geometry.items[g])) return error.NotACurve;
    return pieceOn(s, a, .{ .geom = g }, q);
}

/// The piece of curve `cv` at `q`.
pub fn pieceOn(s: *const Sketch, a: Allocator, cv: Curve, q: Point) Error!Found {
    const g = cv.geom;
    const k = curveCarrier(s, cv) orelse return error.NotACurve;
    const cuts = try cutsOnCurve(s, a, cv);
    const t = k.param(q);
    if (k.closed()) {
        if (cuts.len < 2) return .{ .geom = g, .part = cv.part };
        // The last cut at or before t, round.
        var i: usize = cuts.len - 1;
        for (cuts, 0..) |c, ci| {
            if (c.t <= t) i = ci;
        }
        const j = (i + 1) % cuts.len;
        return .{ .geom = g, .part = cv.part, .from = cuts[i].cut, .to = cuts[j].cut };
    }
    var lo: ?usize = null;
    var hi: ?usize = null;
    for (cuts, 0..) |c, ci| {
        if (c.t <= t) lo = ci;
        if (c.t > t and hi == null) hi = ci;
    }
    const l = lo orelse return error.Unbounded;
    const h = hi orelse return error.Unbounded;
    // A bounded curve cut nowhere inside: the whole of it.
    if (bounded(s, cv) and l == 0 and h == cuts.len - 1) return .{ .geom = g, .part = cv.part };
    return .{ .geom = g, .part = cv.part, .from = cuts[l].cut, .to = cuts[h].cut };
}

/// Whether curve `cv` has two ends (a segment, an arc, a macro's ring
/// short of a turn or border).
fn bounded(s: *const Sketch, cv: Curve) bool {
    if (!cv.part.isWhole()) return true;
    const kind = s.geometry.items[cv.geom].kind;
    return kind == .segment or kind == .arc or kind == .bezier or kind == .ellipse;
}

/// Where cut `c` is now.
pub fn cutPoint(s: *const Sketch, c: Cut) ?Point {
    return switch (c) {
        .point => |r| s.point(r) catch null,
        .cross => |x| x.at,
    };
}

/// The segments `f` covers, as chosen (for showing it).
pub fn foundSegments(s: *const Sketch, a: Allocator, f: Found, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    if (f.geom >= s.geometry.items.len) return;
    const cv: Curve = .{ .geom = f.geom, .part = f.part };
    if (f.whole()) return wholeSegments(s, a, cv, out);
    const p0 = cutPoint(s, f.from.?) orelse return;
    const p1 = cutPoint(s, f.to.?) orelse return;
    const k = curveCarrier(s, cv) orelse return;
    try between(a, k, p0, p1, out);
}

/// The segments of the whole of curve `cv` (none for a line or ray).
fn wholeSegments(s: *const Sketch, a: Allocator, cv: Curve, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    const g = s.geometry.items[cv.geom];
    if (cv.part.isWhole()) {
        if (g.kind == .line or g.kind == .ray) return;
        return s.appendSegments(a, g, out);
    }
    const k = curveCarrier(s, cv) orelse return;
    if (k.closed()) {
        const r = k.round;
        var buf: [4]geom.Segment = undefined;
        return out.appendSlice(a, geom.arc(r.c, r.r, r.a0, r.sweep, &buf));
    }
    // A macro's ring or border, end to end: its ends exactly its bind
    // points, so it chains with pieces ending there.
    const pg = g.kind.polar_grid;
    const v = s.vars.items;
    const ends: [2]PointRef = switch (cv.part.role) {
        .ring => .{ .{ .geom = cv.geom, .role = .node, .i = 0, .j = cv.part.k }, .{ .geom = cv.geom, .role = .node, .i = last, .j = cv.part.k } },
        else => blk: {
            // A dial's tick ends at its own inner ring.
            const inner: u32 = if (pg.dial != null) pg.innerRing(PolarGrid.index(cv.part.k, pg.cols) orelse 0) else last;
            break :blk .{ .{ .geom = cv.geom, .role = .node, .i = cv.part.k, .j = 0 }, .{ .geom = cv.geom, .role = .node, .i = cv.part.k, .j = inner } };
        },
    };
    // In the carrier's own direction (from its smaller angle or radius).
    const inner_r = if (cv.part.role == .border and pg.dial != null) pg.radius(v, pg.innerRing(PolarGrid.index(cv.part.k, pg.cols) orelse 0)) else v[pg.r[1]];
    const flip = if (cv.part.role == .ring) pg.sweep(v) < 0 else inner_r < v[pg.r[0]];
    const p0 = s.point(if (flip) ends[1] else ends[0]) catch return;
    const p1 = s.point(if (flip) ends[0] else ends[1]) catch return;
    try between(a, k, p0, p1, out);
}

/// The segments of carrier `k` from `p0` to `p1` (both on it): counter-
/// clockwise round a circle or arc (a full turn when they are one place).
fn between(a: Allocator, k: Carrier, p0: Point, p1: Point, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    switch (k) {
        .straight => try out.append(a, .{ .line = .{ p0, p1 } }),
        .round => |r| {
            const t0 = k.param(p0);
            var sweep = wrap(k.param(p1) - t0);
            if (sweep < 1e-12) sweep = 2 * std.math.pi;
            var buf: [4]geom.Segment = undefined;
            const segs = geom.arc(r.c, r.r, r.a0 + t0, sweep, &buf);
            const first = out.items.len;
            try out.appendSlice(a, segs);
            // Ends exactly at the points, so pieces chain.
            Sketch.setStart(&out.items[first], p0);
            Sketch.setEnd(&out.items[out.items.len - 1], p1);
        },
        .bez => |b| {
            var t0 = k.param(p0);
            var t1 = k.param(p1);
            var flip = false;
            if (t1 < t0) {
                std.mem.swap(f64, &t0, &t1);
                flip = true;
            }
            var part = geom.cubicPart(b.p, t0, t1);
            if (flip) part = .{ part[3], part[2], part[1], part[0] };
            // Ends exactly at the points, so pieces chain.
            part[0] = p0;
            part[3] = p1;
            try out.append(a, .{ .cubic = part });
        },
        .oval => |o| {
            const t0 = k.param(p0);
            var sweep = wrap(k.param(p1) - t0);
            if (sweep < 1e-12) sweep = 2 * std.math.pi;
            var buf: [4]geom.Segment = undefined;
            const segs = geom.ellipseArc(o.c, o.u, o.v, o.a0 + t0, sweep, &buf);
            const first = out.items.len;
            try out.appendSlice(a, segs);
            Sketch.setStart(&out.items[first], p0);
            Sketch.setEnd(&out.items[out.items.len - 1], p1);
        },
    }
}

/// The segments piece `p` covers now (none when its curve or points are
/// gone, or it is the endless part of a line or ray).
pub fn appendSegments(s: *const Sketch, a: Allocator, p: Piece, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    if (p.geom >= s.geometry.items.len) return;
    const g = s.geometry.items[p.geom];
    if (g.removed) return;
    const cv: Curve = .{ .geom = p.geom, .part = p.part };
    if (p.whole()) return wholeSegments(s, a, cv, out);
    if (p.from.?.geom >= s.geometry.items.len or s.geometry.items[p.from.?.geom].removed) return;
    if (p.to.?.geom >= s.geometry.items.len or s.geometry.items[p.to.?.geom].removed) return;
    const p0 = s.point(p.from.?) catch return;
    const p1 = s.point(p.to.?) catch return;
    const k = curveCarrier(s, cv) orelse return;
    try between(a, k, p0, p1, out);
}

/// How far along curve `g` point `r` is (its carrier's parameter, an open
/// arc's from its start); null when it is not on it.
pub fn onCurve(s: *const Sketch, g: GeomId, r: PointRef) ?f64 {
    const k = curveCarrier(s, .{ .geom = g }) orelse return null;
    const q = s.point(r) catch return null;
    const t = k.param(q);
    if (!(k.off(q) < eps) or !k.within(t, eps)) return null;
    // Just short of the start is the start.
    return if (k.turns() and !k.closed() and t > k.sweepOf() + 1e-9 and t > std.math.pi) 0 else t;
}

/// Whether point `r` is held on curve `c`: its own point, or a
/// constraint holds it there.
fn heldOn(s: *const Sketch, r: PointRef, c: Curve) bool {
    if (r.geom == c.geom) {
        if (c.part.isWhole()) return true;
        // A macro's bind point on its own ring or border.
        if (r.role == .node) switch (s.geometry.items[c.geom].kind) {
            .polar_grid => |pg| switch (c.part.role) {
                .ring => if (PolarGrid.index(r.j, pg.rings) == PolarGrid.index(c.part.k, pg.rings)) return true,
                .border => if (PolarGrid.index(r.i, pg.cols) == PolarGrid.index(c.part.k, pg.cols)) return true,
                .whole => {},
            },
            else => {},
        };
    }
    for (s.constraints.items) |k| switch (k.kind) {
        .point_on => |po| if (po.on == c.geom and std.meta.eql(po.part, c.part) and std.meta.eql(po.p, r)) return true,
        else => {},
    };
    return false;
}

/// A point (of kind point) at `at` held on both `g` and `other`, if one is.
fn crossingPoint(s: *const Sketch, g: Curve, other: Curve, at: Point) ?PointRef {
    for (s.geometry.items, 0..) |o, oi| {
        if (o.removed or o.kind != .point) continue;
        const r: PointRef = .{ .geom = @intCast(oi), .role = .point };
        const p = s.point(r) catch continue;
        if (std.math.hypot(p.x - at.x, p.y - at.y) > eps) continue;
        if (heldOn(s, r, g) and heldOn(s, r, other)) return r;
    }
    return null;
}

/// Cut `c` of curve `g` as a point held on it: a crossing becomes a
/// construction point held on both curves (one already there is used); a
/// point lying on the curve is held on it. With `make` off, nothing is
/// added: null when it would have to be.
fn attachCut(s: *Sketch, a: Allocator, g: Curve, c: Cut, make: bool) root.Error!?PointRef {
    switch (c) {
        .point => |r| {
            if (heldOn(s, r, g)) return r;
            if (!make) return null;
            _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = r, .on = g.geom, .part = g.part } } });
            return r;
        },
        .cross => |x| return attachCrossing(s, a, .{ .a = g.geom, .a_part = g.part, .b = x.other, .b_part = x.other_part, .at = x.at }, make),
    }
}

/// Where two curves cross: a place a constraint can name (the owner,
/// 2026-11-26), made a point when it does (`attachCrossing`).
pub const Crossing = struct {
    pub const _fields = .{ .a = .{ .index_of = root.Geometry }, .b = .{ .index_of = root.Geometry } };
    a: GeomId,
    a_part: Part = .{},
    b: GeomId,
    b_part: Part = .{},
    at: Point,
};

/// Crossing `x` as a point: a construction point held on both curves by
/// point-on constraints (one already there is used). With `make` off,
/// null when there is none yet.
pub fn attachCrossing(s: *Sketch, a: Allocator, x: Crossing, make: bool) root.Error!?PointRef {
    const ca: Curve = .{ .geom = x.a, .part = x.a_part };
    const cb: Curve = .{ .geom = x.b, .part = x.b_part };
    if (crossingPoint(s, ca, cb, x.at)) |r| return r;
    if (!make) return null;
    const id = try s.addPoint(a, x.at, true);
    const r: PointRef = .{ .geom = id, .role = .point };
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = r, .on = x.a, .part = x.a_part } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = r, .on = x.b, .part = x.b_part } } });
    return r;
}

/// The crossings of the sketch's curves within `radius` of `q`, nearest
/// first, at most `out.len`; places where a point already is (a curve's
/// end, a point on a curve) are left out: that point is the target.
pub fn crossingsNear(s: *const Sketch, q: Point, radius: f64, out: []Crossing) usize {
    var n: usize = 0;
    var dist: [64]f64 = undefined;
    const items = s.geometry.items;
    for (items, 0..) |ga, ia| {
        if (!isCurve(ga)) continue;
        const ka = carrier(s, ga) orelse continue;
        if (ka.off(q) > radius) continue;
        for (items[ia + 1 ..], ia + 1..) |gb, ib| {
            if (!isCurve(gb)) continue;
            const kb = carrier(s, gb) orelse continue;
            if (kb.off(q) > radius) continue;
            var pts: [4]Point = undefined;
            for (pts[0..meet(ka, kb, &pts)]) |p| {
                const d = std.math.hypot(p.x - q.x, p.y - q.y);
                if (d > radius) continue;
                if (pointAt(s, p)) continue;
                if (n >= out.len or n >= dist.len) {
                    if (n == 0 or d >= dist[n - 1]) continue;
                    n -= 1;
                }
                var k = n;
                while (k > 0 and dist[k - 1] > d) : (k -= 1) {
                    out[k] = out[k - 1];
                    dist[k] = dist[k - 1];
                }
                out[k] = .{ .a = @intCast(ia), .b = @intCast(ib), .at = p };
                dist[k] = d;
                n += 1;
            }
        }
    }
    return n;
}

/// Whether some point (a point, an end, an origin) is at `p`.
fn pointAt(s: *const Sketch, p: Point) bool {
    var buf: [2]PointRef = undefined;
    for (s.geometry.items, 0..) |g, gi| {
        if (g.removed) continue;
        for (endsOf(g, @intCast(gi), &buf)) |r| {
            const q = s.point(r) catch continue;
            if (std.math.hypot(p.x - q.x, p.y - q.y) < eps) return true;
        }
    }
    return false;
}

/// `f` made lasting: its cuts points held on its curve (see `attachCut`).
/// With `make` off, the piece only if nothing needs adding.
pub fn attach(s: *Sketch, a: Allocator, f: Found, make: bool) root.Error!?Piece {
    if (f.whole()) return .{ .geom = f.geom, .part = f.part };
    const cv: Curve = .{ .geom = f.geom, .part = f.part };
    const from = (try attachCut(s, a, cv, f.from.?, make)) orelse return null;
    const to = (try attachCut(s, a, cv, f.to.?, make)) orelse return null;
    return .{ .geom = f.geom, .part = f.part, .from = from, .to = to };
}

/// Every piece of the sketch's curves between their cuts, bounded ones
/// only (as found now).
const Edge = struct {
    f: Found,
    p0: Point,
    p1: Point,
    /// Directions leaving each end along it: at `p0` forward, at `p1`
    /// backward.
    d0: Point,
    d1: Point,
    n0: usize,
    n1: usize,
    k: Carrier,
    t0: f64,
    t1: f64,

    fn mid(e: Edge) Point {
        return e.k.at((e.t0 + e.t1) / 2);
    }

    /// Whether `q`, on or near its curve, is by this part of it.
    fn has(e: Edge, q: Point) bool {
        const t = e.k.param(q);
        return (t >= e.t0 and t < e.t1) or (e.k.closed() and t + 2 * std.math.pi >= e.t0 and t + 2 * std.math.pi < e.t1);
    }
};

fn edges(s: *const Sketch, a: Allocator, nodes: *std.ArrayList(Point), which: Which) Allocator.Error![]Edge {
    var out: std.ArrayList(Edge) = .empty;
    const node = struct {
        fn f(al: Allocator, ns: *std.ArrayList(Point), p: Point) Allocator.Error!usize {
            for (ns.items, 0..) |q, i| if (std.math.hypot(p.x - q.x, p.y - q.y) < eps) return i;
            try ns.append(al, p);
            return ns.items.len - 1;
        }
    }.f;
    for (try curves(s, a)) |cv| {
        if (!which.takes(s, cv)) continue;
        const k = curveCarrier(s, cv) orelse continue;
        const id = cv.geom;
        const cuts = try cutsOnCurve(s, a, cv);
        if (k.closed() and cuts.len < 2) {
            // A circle cut once or not at all: a loop of its own.
            const t0: f64 = if (cuts.len == 1) cuts[0].t else 0;
            const p = k.at(t0);
            const n = try node(a, nodes, p);
            try out.append(a, .{ .f = .{ .geom = id, .part = cv.part }, .p0 = p, .p1 = p, .d0 = k.tangent(t0), .d1 = neg(k.tangent(t0)), .n0 = n, .n1 = n, .k = k, .t0 = t0, .t1 = t0 + 2 * std.math.pi });
            continue;
        }
        const count = if (k.closed()) cuts.len else cuts.len -| 1;
        for (0..count) |i| {
            const c0 = cuts[i];
            const c1 = cuts[(i + 1) % cuts.len];
            var t1 = c1.t;
            if (k.closed() and t1 <= c0.t) t1 += 2 * std.math.pi;
            const whole_seg = bounded(s, cv) and cuts.len == 2;
            try out.append(a, .{
                .f = if (whole_seg) .{ .geom = id, .part = cv.part } else .{ .geom = id, .part = cv.part, .from = c0.cut, .to = c1.cut },
                .p0 = c0.at,
                .p1 = c1.at,
                .d0 = k.tangent(c0.t),
                .d1 = neg(k.tangent(t1)),
                .n0 = try node(a, nodes, c0.at),
                .n1 = try node(a, nodes, c1.at),
                .k = k,
                .t0 = c0.t,
                .t1 = t1,
            });
        }
    }
    return out.items;
}

fn neg(p: Point) Point {
    return .{ .x = -p.x, .y = -p.y };
}

/// The pieces of the smallest closed path of the sketch's curves round
/// `q` (the face it is in): a connected path, end to end, to fill. Null
/// when nothing closes round it.
pub fn loopAround(s: *const Sketch, a: Allocator, q: Point) Allocator.Error!?[]Found {
    var nodes: std.ArrayList(Point) = .empty;
    const es = try edges(s, a, &nodes, .all);
    const f = (try faceAround(a, es, q)) orelse return null;
    return f.found;
}

/// An area a fill or a tessellation may take at a place (the owner,
/// 2026-11-28): the face there, every curve cutting it, construction
/// included; or a closed path of curves joined end to end round it (a
/// polygon's sides, a circle), the curves inside it left aside.
pub const Area = struct {
    pub const Kind = enum { face, path };
    kind: Kind,
    /// Its boundary, end to end (`tileAreas`: that of its holes too).
    found: []Found,
    /// mm², enclosed.
    area: f64,
    /// The place asked about is in a hole of it (`tileAreas`).
    round: bool = false,
};

/// The areas round `q`, smallest first: the face it is in, then each
/// closed path round it (in each set of curves joined end to end, the
/// innermost one round `q`). A path the same as the face is given once,
/// as a path (its curves whole). Allocated from `a`.
pub fn areasAround(s: *const Sketch, a: Allocator, q: Point) Allocator.Error![]Area {
    return areasAroundOf(s, a, q, .all);
}

/// The same, of the curves that are not construction only (the fill
/// tool's: the owner, 2026-12-01, a click fills to the nearest path of
/// drawn geometry round it, construction lines crossing it ignored).
pub fn inkAreasAround(s: *const Sketch, a: Allocator, q: Point) Allocator.Error![]Area {
    return areasAroundOf(s, a, q, .drawn);
}

/// Which curves bound areas: every one, or those not construction.
const Which = enum {
    all,
    drawn,
    fn takes(w: Which, s: *const Sketch, cv: Curve) bool {
        return w == .all or !s.geometry.items[cv.geom].construction;
    }
};

/// The areas a pattern centred at `q` may fill, the one meant first
/// (Mnemopyx, 2026-12-27: its centre is within an enclosed face or space;
/// in an empty one, a hole, the fill starts outside of that and goes to
/// the next outline). Which spaces are empty is even-odd: inside one
/// outline is a face, inside two a hole, inside three a face again. The
/// outlines are of drawn curves; of construction too where none of those
/// is round `q`.
///
/// First the face, what is drawn in it left out of it (its holes); for a
/// hole, the face round it (`Area.round`), then the hole itself. Then each
/// closed path round `q`, smallest first, with all that is in it.
/// `joining`: for an area to be joined to others, so a hole is itself, not
/// what is round it. Empty: nothing encloses `q`. Allocated from `a`.
pub fn tileAreas(s: *const Sketch, a: Allocator, q: Point, joining: bool) Allocator.Error![]Area {
    const out = try tileAreasOf(s, a, q, .drawn, joining);
    return if (out.len > 0) out else tileAreasOf(s, a, q, .all, joining);
}

fn tileAreasOf(s: *const Sketch, a: Allocator, q: Point, which: Which, joining: bool) Allocator.Error![]Area {
    var nodes: std.ArrayList(Point) = .empty;
    const es = try edges(s, a, &nodes, which);
    const parts = try joined(a, es, nodes.items.len);
    // The face round q in each of them that has one, innermost first: apart
    // from each other, one is inside the next.
    const Round = struct { part: usize, face: Face };
    var rounds: std.ArrayList(Round) = .empty;
    for (parts, 0..) |p, i| if (try faceAround(a, p, q)) |f| try rounds.append(a, .{ .part = i, .face = f });
    if (rounds.items.len == 0) return &.{};
    std.mem.sort(Round, rounds.items, {}, struct {
        fn lt(_: void, x: Round, y: Round) bool {
            return x.face.area < y.face.area;
        }
    }.lt);
    const outsides = try a.alloc(?Face, parts.len);
    for (parts, outsides) |p, *o| o.* = try outside(a, p);
    var out: std.ArrayList(Area) = .empty;
    if (!joining and rounds.items.len % 2 == 0) {
        const r = rounds.items[1];
        var x = try lessHoles(a, r.face, r.part, parts, outsides);
        x.round = true;
        try out.append(a, x);
    }
    const own = rounds.items[0];
    try out.append(a, try lessHoles(a, own.face, own.part, parts, outsides));
    for (try areasAroundOf(s, a, q, which)) |x| {
        if (x.kind == .path and for (out.items) |o| {
            if (@abs(o.area - x.area) <= 1e-3 * @max(1, x.area)) break false;
        } else true) try out.append(a, x);
    }
    return out.items;
}

/// Edges `es` in the sets joined by their ends (of `n` nodes).
fn joined(a: Allocator, es: []const Edge, n: usize) Allocator.Error![]const []const Edge {
    const set = try a.alloc(usize, n);
    for (set, 0..) |*x, i| x.* = i;
    const top = struct {
        fn f(xs: []usize, i: usize) usize {
            var x = i;
            while (xs[x] != x) {
                xs[x] = xs[xs[x]];
                x = xs[x];
            }
            return x;
        }
    }.f;
    for (es) |e| set[top(set, e.n0)] = top(set, e.n1);
    const lists = try a.alloc(std.ArrayList(Edge), n);
    @memset(lists, .empty);
    for (es) |e| try lists[top(set, e.n0)].append(a, e);
    var out: std.ArrayList([]const Edge) = .empty;
    for (lists) |l| if (l.items.len > 0) try out.append(a, l.items);
    return out.items;
}

/// The outline round all of joined edges `es`; null when they close
/// nothing.
fn outside(a: Allocator, es: []const Edge) Allocator.Error!?Face {
    const been = try a.alloc([2]bool, es.len);
    @memset(been, .{ false, false });
    for (0..es.len) |i| for ([_]bool{ true, false }) |fwd| {
        if (been[i][@intFromBool(fwd)]) continue;
        const path = (try walk(a, es, i, fwd)) orelse continue;
        for (path) |h| been[h.e][@intFromBool(h.fwd)] = true;
        // The one way round that goes clockwise.
        const f = (try boundary(a, es, path)) orelse continue;
        if (f.area < 0) return .{ .found = f.found, .area = -f.area, .poly = f.poly };
    };
    return null;
}

/// Face `f`, of edges `parts[own]`, less what the others in it enclose.
fn lessHoles(a: Allocator, f: Face, own: usize, parts: []const []const Edge, outsides: []const ?Face) Allocator.Error!Area {
    var found: std.ArrayList(Found) = .empty;
    try found.appendSlice(a, f.found);
    var area = f.area;
    for (parts, outsides, 0..) |p, o, i| {
        const h = o orelse continue;
        const at = p[0].mid();
        if (i == own or !insidePoly(f.poly, at)) continue;
        // Inside another hole: a matter of its own.
        const deeper = for (outsides, 0..) |x, j| {
            if (j != i and j != own and x != null and x.?.area > h.area and insidePoly(x.?.poly, at) and insidePoly(f.poly, parts[j][0].mid())) break true;
        } else false;
        if (deeper) continue;
        try found.appendSlice(a, h.found);
        area -= h.area;
    }
    return .{ .kind = .face, .found = found.items, .area = area };
}

/// Whether the pieces `found`, end to end, close round an area (Fill's
/// test of a selection).
pub fn encloses(s: *const Sketch, a: Allocator, found: []const Found) Allocator.Error!bool {
    if (found.len == 0) return false;
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (found) |f| try foundSegments(s, a, f, &segs);
    if (segs.items.len == 0) return false;
    const ch = try Sketch.chain(a, segs.items);
    return ch.wires.len > 0 and ch.open == 0;
}

/// A piece that goes when another is taken away (`orphans`): from `p0` to
/// `p1`, `mid` on it between them. `image`: a copy's, which goes as its
/// original does.
pub const Taken = struct { f: Found, p0: Point, p1: Point, mid: Point, image: bool = false };

/// The piece of curve `g` at `q`, and the pieces joined to it, one to the
/// next, that are on a closed path now and would be on none without it: up
/// to where a path still closes. The piece itself alone when it is
/// construction or on no closed path. What was on none already stays, and
/// construction curves neither close a path nor go. Copies in a symmetry
/// go with their originals, which `may` says whether to take. In order
/// along each curve; empty when there is no piece there.
pub fn orphans(s: *const Sketch, a: Allocator, g: GeomId, q: Point, may: *const fn (*const Sketch, GeomId) bool) Allocator.Error![]Taken {
    var nodes: std.ArrayList(Point) = .empty;
    const es = try edges(s, a, &nodes, if (g < s.geometry.items.len and s.geometry.items[g].construction) .all else .drawn);
    const first = for (es, 0..) |e, i| {
        if (e.f.geom == g and e.has(q)) break i;
    } else return &.{};
    // The original each is a copy of; itself when it is none.
    const of = try a.alloc(usize, es.len);
    for (es, of, 0..) |e, *o, i| {
        const from = root.symmetry.originalAt(s, e.f.geom, e.mid());
        o.* = i;
        if (from.g != e.f.geom) for (es, 0..) |x, j| if (x.f.geom == from.g and x.has(from.at)) {
            o.* = j;
            break;
        };
    }
    const going = try a.alloc(bool, es.len);
    for (going, of) |*x, o| x.* = o == of[first];
    if (!s.geometry.items[g].construction) {
        const before = try onLoops(a, es, nodes.items.len, null);
        const after = try onLoops(a, es, nodes.items.len, going);
        // Only what goes with all its copies.
        const lost = try a.alloc(bool, es.len);
        for (lost, 0..) |*l, i| l.* = before[i] and !after[i] and !going[i] and may(s, es[of[i]].f.geom);
        for (es, of, 0..) |_, o, i| if (!lost[i]) {
            for (of, lost) |x, *l| if (x == o) {
                l.* = false;
            };
        };
        const reached = try a.alloc(bool, nodes.items.len);
        @memset(reached, false);
        for (es, going) |e, x| if (x) {
            reached[e.n0] = true;
            reached[e.n1] = true;
        };
        var more = true;
        while (more) {
            more = false;
            for (es, 0..) |e, i| {
                if (going[i] or !lost[i] or !(reached[e.n0] or reached[e.n1])) continue;
                for (es, of, going) |x, o, *w| if (o == of[i]) {
                    w.* = true;
                    reached[x.n0] = true;
                    reached[x.n1] = true;
                };
                more = true;
            }
        }
    }
    var out: std.ArrayList(Taken) = .empty;
    for (es, of, going, 0..) |e, o, x, i| if (x) try out.append(a, .{ .f = e.f, .p0 = e.p0, .p1 = e.p1, .mid = e.mid(), .image = o != i });
    return out.items;
}

/// Which of edges `es`, between `n` nodes, are on a closed path of those
/// not `gone`: those that are no bridge (Tarjan's, without recursion).
fn onLoops(a: Allocator, es: []const Edge, n: usize, gone: ?[]const bool) Allocator.Error![]bool {
    const out = try a.alloc(bool, es.len);
    for (out, 0..) |*o, i| o.* = gone == null or !gone.?[i];
    // Each node's edges, one after another.
    const starts = try a.alloc(usize, n + 1);
    @memset(starts, 0);
    for (es, out) |e, here| if (here and e.n0 != e.n1) {
        starts[e.n0 + 1] += 1;
        starts[e.n1 + 1] += 1;
    };
    for (1..n + 1) |i| starts[i] += starts[i - 1];
    const at = try a.dupe(usize, starts);
    const list = try a.alloc(usize, starts[n]);
    for (es, out, 0..) |e, here, i| if (here and e.n0 != e.n1) {
        for ([_]usize{ e.n0, e.n1 }) |v| {
            list[at[v]] = i;
            at[v] += 1;
        }
    };
    // When each node was come to (0: not yet), and the earliest that it
    // and what is past it lead back to.
    const seen = try a.alloc(usize, n);
    const low = try a.alloc(usize, n);
    @memset(seen, 0);
    @memcpy(at, starts);
    var clock: usize = 0;
    const Way = struct { v: usize, by: ?usize };
    var path: std.ArrayList(Way) = .empty;
    for (0..n) |v0| {
        if (seen[v0] != 0) continue;
        clock += 1;
        seen[v0] = clock;
        low[v0] = clock;
        try path.append(a, .{ .v = v0, .by = null });
        while (path.items.len > 0) {
            const w = path.items[path.items.len - 1];
            if (at[w.v] < starts[w.v + 1]) {
                const i = list[at[w.v]];
                at[w.v] += 1;
                if (w.by == i) continue;
                const u = if (es[i].n0 == w.v) es[i].n1 else es[i].n0;
                if (seen[u] != 0) {
                    low[w.v] = @min(low[w.v], seen[u]);
                } else {
                    clock += 1;
                    seen[u] = clock;
                    low[u] = clock;
                    try path.append(a, .{ .v = u, .by = i });
                }
            } else {
                _ = path.pop();
                const i = w.by orelse continue;
                const u = path.items[path.items.len - 1].v;
                low[u] = @min(low[u], low[w.v]);
                if (low[w.v] > seen[u]) out[i] = false;
            }
        }
    }
    return out;
}

/// What is on curve `g` at `p` that is not its own end, if anything.
pub fn otherAt(s: *const Sketch, a: Allocator, g: GeomId, p: Point) Allocator.Error!?Cut {
    const k = curveCarrier(s, .{ .geom = g }) orelse return null;
    var list: std.ArrayList(CutAt) = .empty;
    try othersOn(s, a, g, k, &list);
    var out: ?Cut = null;
    for (list.items) |c| if (std.math.hypot(c.at.x - p.x, c.at.y - p.y) < eps) {
        if (out == null or (out.? == .cross and c.cut == .point)) out = c.cut;
    };
    return out;
}

/// The chain through curve `g` (a double-click's, the owner, 2026-12-01):
/// the curves joined to it end to end, followed from each of its ends
/// while a joint has one way on, stopping where three or more curves
/// meet (a branch) or where the chain closes. Whole curves; construction
/// left out unless `g` is construction. Empty when `g` is not a curve.
pub fn chainFrom(s: *const Sketch, a: Allocator, g: GeomId) Allocator.Error![]Found {
    if (g >= s.geometry.items.len) return &.{};
    const which: Which = if (s.geometry.items[g].construction) .all else .drawn;
    var nodes: std.ArrayList(Point) = .empty;
    const ws = try wholeEdges(s, a, &nodes, which);
    const start = for (ws, 0..) |e, i| {
        if (e.f.geom == g and e.f.part.isWhole()) break i;
    } else return &.{};
    const used = try a.alloc(bool, ws.len);
    @memset(used, false);
    used[start] = true;
    var out: std.ArrayList(Found) = .empty;
    try out.append(a, ws[start].f);
    // Walk out from each end of the first curve.
    for ([_]usize{ ws[start].n0, ws[start].n1 }, 0..) |first, side| {
        if (side == 1 and ws[start].n0 == ws[start].n1) break; // a loop of its own
        var at = first;
        while (true) {
            var next: ?usize = null;
            var ways: usize = 0;
            for (ws, 0..) |e, i| {
                if (e.n0 != at and e.n1 != at) continue;
                ways += 1;
                if (!used[i]) next = i;
            }
            // `ways` counts every curve at the joint, the one arrived by
            // among them: two means one way on.
            if (ways != 2) break;
            const i = next orelse break; // closed: back at the start
            used[i] = true;
            try out.append(a, ws[i].f);
            at = if (ws[i].n0 == at) ws[i].n1 else ws[i].n0;
        }
    }
    return out.items;
}

fn areasAroundOf(s: *const Sketch, a: Allocator, q: Point, which: Which) Allocator.Error![]Area {
    var out: std.ArrayList(Area) = .empty;
    var nodes: std.ArrayList(Point) = .empty;
    const es = try edges(s, a, &nodes, which);
    // Whether the face has islands (curves inside it, not on its path):
    // then it differs from the path round it, which takes them in.
    var islands = false;
    if (try faceAround(a, es, q)) |f| {
        try out.append(a, .{ .kind = .face, .found = f.found, .area = f.area });
        for (es) |e| {
            if (for (f.found) |x| {
                if (std.meta.eql(x, e.f)) break true;
            } else false) continue;
            if (insidePoly(f.poly, e.k.at((e.t0 + e.t1) / 2))) {
                islands = true;
                break;
            }
        }
    }
    // Curves whole, joined only at their ends: each set joined end to end
    // on its own.
    var wnodes: std.ArrayList(Point) = .empty;
    const ws = try wholeEdges(s, a, &wnodes, which);
    const comp = try a.alloc(usize, wnodes.items.len);
    for (comp, 0..) |*c, i| c.* = i;
    const find = struct {
        fn f(cs: []usize, i: usize) usize {
            var x = i;
            while (cs[x] != x) x = cs[x];
            return x;
        }
    }.f;
    for (ws) |e| {
        const r0 = find(comp, e.n0);
        const r1 = find(comp, e.n1);
        if (r0 != r1) comp[r0] = r1;
    }
    var done: std.ArrayList(usize) = .empty;
    var sub: std.ArrayList(Edge) = .empty;
    for (ws) |e0| {
        const r = find(comp, e0.n0);
        if (std.mem.indexOfScalar(usize, done.items, r) != null) continue;
        try done.append(a, r);
        sub.clearRetainingCapacity();
        for (ws) |e| if (find(comp, e.n0) == r) try sub.append(a, e);
        const f = (try faceAround(a, sub.items, q)) orelse continue;
        // The same area as one already found: given once, as the path.
        var same = false;
        for (out.items) |*o| if (@abs(o.area - f.area) <= 1e-3 * @max(1, f.area) and !(o.kind == .face and islands)) {
            same = true;
            o.* = .{ .kind = .path, .found = f.found, .area = f.area };
        };
        if (!same) try out.append(a, .{ .kind = .path, .found = f.found, .area = f.area });
    }
    std.mem.sort(Area, out.items, {}, struct {
        fn lt(_: void, x: Area, y: Area) bool {
            return x.area < y.area;
        }
    }.lt);
    return out.items;
}

/// Every bounded curve whole, as an edge from its start to its end (a
/// closed one a loop of its own); lines and rays, having no ends, left
/// out.
fn wholeEdges(s: *const Sketch, a: Allocator, nodes: *std.ArrayList(Point), which: Which) Allocator.Error![]Edge {
    var out: std.ArrayList(Edge) = .empty;
    var loops: std.ArrayList(Edge) = .empty;
    for (try curves(s, a)) |cv| {
        if (!which.takes(s, cv)) continue;
        const k = curveCarrier(s, cv) orelse continue;
        const t0: f64 = switch (k) {
            .straight => |st| st.t0,
            else => 0,
        };
        const t1: f64 = switch (k) {
            .straight => |st| st.t1,
            else => if (k.closed()) 2 * std.math.pi else k.sweepOf(),
        };
        if (!std.math.isFinite(t0) or !std.math.isFinite(t1) or !(t1 > t0)) continue;
        const p0 = k.at(t0);
        const p1 = k.at(t1);
        // A closed one has no ends: a node of its own (given after the
        // rest), never joined to another curve's end lying where it starts.
        if (k.closed()) {
            try loops.append(a, .{ .f = .{ .geom = cv.geom, .part = cv.part }, .p0 = p0, .p1 = p1, .d0 = k.tangent(t0), .d1 = neg(k.tangent(t1)), .n0 = 0, .n1 = 0, .k = k, .t0 = t0, .t1 = t1 });
            continue;
        }
        const n0 = try nodeOf(a, nodes, p0);
        const n1 = try nodeOf(a, nodes, p1);
        try out.append(a, .{ .f = .{ .geom = cv.geom, .part = cv.part }, .p0 = p0, .p1 = p1, .d0 = k.tangent(t0), .d1 = neg(k.tangent(t1)), .n0 = n0, .n1 = n1, .k = k, .t0 = t0, .t1 = t1 });
    }
    for (loops.items) |*l| {
        try nodes.append(a, l.p0);
        l.n0 = nodes.items.len - 1;
        l.n1 = l.n0;
        try out.append(a, l.*);
    }
    return out.items;
}

fn nodeOf(a: Allocator, ns: *std.ArrayList(Point), p: Point) Allocator.Error!usize {
    for (ns.items, 0..) |q, i| if (std.math.hypot(p.x - q.x, p.y - q.y) < eps) return i;
    try ns.append(a, p);
    return ns.items.len - 1;
}

const Face = struct { found: []Found, area: f64, poly: []Point };

/// The face of edges `es` round `q`: the pieces of the smallest closed
/// path of them with `q` inside, and its area. A ray from `q` meets edges
/// in turn; round from each (q on its left, the leaving edge turning
/// most left at each node), the first path that goes anticlockwise and
/// holds `q` is the face (an island it meets first goes round the other
/// way, or does not hold q).
fn faceAround(a: Allocator, es: []const Edge, q: Point) Allocator.Error!?Face {
    if (es.len == 0) return null;
    // A ray from q (not along an axis, so it seldom grazes a corner).
    const rd: Point = .{ .x = @cos(0.1234567), .y = @sin(0.1234567) };
    const far = 1e7;
    const ray: Carrier = .{ .straight = .{ .p = q, .d = rd, .t0 = 0, .t1 = far } };
    const Hit = struct { e: usize, fwd: bool, s: f64 };
    var hits: std.ArrayList(Hit) = .empty;
    for (es, 0..) |e, ei| {
        var pts: [4]Point = undefined;
        const n = meet(ray, e.k, &pts);
        for (pts[0..n]) |p| {
            var t = e.k.param(p);
            if (e.k.turns() and t < e.t0 - 1e-12) t += 2 * std.math.pi;
            if (t < e.t0 - 1e-12 or t > e.t1 + 1e-12) continue;
            const sd = ray.param(p);
            if (sd <= eps) continue;
            const tg = e.k.tangent(t);
            try hits.append(a, .{ .e = ei, .fwd = rd.x * tg.y - rd.y * tg.x > 0, .s = sd });
        }
    }
    std.mem.sort(Hit, hits.items, {}, struct {
        fn lt(_: void, x: Hit, y: Hit) bool {
            return x.s < y.s;
        }
    }.lt);
    for (hits.items, 0..) |h, hi| {
        if (hi >= 64) break;
        if (try faceFrom(a, es, h.e, h.fwd, q)) |f| return f;
    }
    return null;
}

/// Round the path from edge `e0` (forward or not), turning most left at
/// each node: its pieces and area, when it goes anticlockwise and holds
/// `q`.
fn faceFrom(a: Allocator, es: []const Edge, e0: usize, f0: bool, q: Point) Allocator.Error!?Face {
    const path = (try walk(a, es, e0, f0)) orelse return null;
    const f = (try faceOf(a, es, path)) orelse return null;
    return if (insidePoly(f.poly, q)) f else null;
}

/// One edge of a path, and which way it is travelled.
const Step = struct { e: usize, fwd: bool };

/// An area its curves close: as a polygon, to test points against, and the
/// curves themselves in the order it goes round them, to draw it by.
pub const ClosedArea = struct { poly: []const Point, segments: []const geom.Segment };

/// The closed areas of the sketch's drawn curves (not construction), each
/// the polygon round one face, anticlockwise; of curves `bounds` marks
/// only (by geometry: `enclosed.curves`, for areas closed for certain). A
/// shape inside another, apart from it, is an area of its own over the
/// outer one's. Allocated from `a`.
pub fn closedAreas(s: *const Sketch, a: Allocator, bounds: []const bool) Allocator.Error![]const ClosedArea {
    var nodes: std.ArrayList(Point) = .empty;
    var es: std.ArrayList(Edge) = .empty;
    for (try edges(s, a, &nodes, .drawn)) |e| {
        if (e.f.geom < bounds.len and bounds[e.f.geom]) try es.append(a, e);
    }
    // Every edge is walked once each way: the faces, and outsides.
    const been = try a.alloc([2]bool, es.items.len);
    @memset(been, .{ false, false });
    var out: std.ArrayList(ClosedArea) = .empty;
    for (0..es.items.len) |i| for ([_]bool{ true, false }) |fwd| {
        if (been[i][@intFromBool(fwd)]) continue;
        been[i][@intFromBool(fwd)] = true;
        const path = (try walk(a, es.items, i, fwd)) orelse continue;
        for (path) |h| been[h.e][@intFromBool(h.fwd)] = true;
        if (try faceOf(a, es.items, path)) |f| try out.append(a, .{ .poly = f.poly, .segments = try around(a, es.items, path) });
    };
    return out.items;
}

/// Round from edge `e0` (forward or not), turning most left at each node,
/// back to it. Null when it never comes back.
fn walk(a: Allocator, es: []const Edge, e0: usize, f0: bool) Allocator.Error!?[]const Step {
    var path: std.ArrayList(Step) = .empty;
    var cur_e = e0;
    var cur_f = f0;
    var steps: usize = 0;
    while (steps < 4 * es.len + 4) : (steps += 1) {
        try path.append(a, .{ .e = cur_e, .fwd = cur_f });
        const e = es[cur_e];
        const v = if (cur_f) e.n1 else e.n0;
        // Arriving direction, reversed: the way back along it.
        const back = if (cur_f) e.d1 else e.d0;
        var pick: ?struct { e: usize, fwd: bool, ang: f64, bend: f64 } = null;
        for (es, 0..) |o, oi| {
            for ([_]bool{ true, false }) |fw| {
                const from = if (fw) o.n0 else o.n1;
                if (from != v) continue;
                const dout = if (fw) o.d0 else o.d1;
                const ccw = std.math.atan2(back.x * dout.y - back.y * dout.x, back.x * dout.x + back.y * dout.y);
                var cw = wrap(-ccw);
                // Straight back, read either side of a whole turn.
                if (cw > 2 * std.math.pi - 1e-7) cw = 0;
                const same = oi == cur_e and fw != cur_f;
                // Leaving the same way (tangent curves), the one bending
                // more to the left turns most left; leaving back the way
                // it came, only one bending to the right of the way back
                // turns at all (a cusp: its own way back, or one bending
                // left of it, is the last).
                const bend = leftBend(o.k, fw);
                const back_bend = -leftBend(e.k, cur_f);
                if (same or (cw < 1e-7 and !(bend < back_bend - 1e-12))) cw = 2 * std.math.pi;
                if (pick == null or cw < pick.?.ang - 1e-7 or (@abs(cw - pick.?.ang) <= 1e-7 and bend > pick.?.bend)) pick = .{ .e = oi, .fwd = fw, .ang = cw, .bend = bend };
            }
        }
        const nx = pick orelse break;
        cur_e = nx.e;
        cur_f = nx.fwd;
        if (cur_e == e0 and cur_f == f0) break;
    } else return null;
    if (!(cur_e == e0 and cur_f == f0)) return null;
    return path.items;
}

/// The face path `path` of edges `es` goes round: its pieces, its area
/// and its polygon. Null when it goes clockwise (the outside of it).
fn faceOf(a: Allocator, es: []const Edge, path: []const Step) Allocator.Error!?Face {
    const f = (try boundary(a, es, path)) orelse return null;
    // Travelled clockwise: the outside of what it went round.
    return if (f.area > 0) f else null;
}

/// What path `path` of edges `es` goes round, its area negative when it
/// goes clockwise. Null when it encloses nothing.
fn boundary(a: Allocator, es: []const Edge, path: []const Step) Allocator.Error!?Face {
    // Pieces travelled both ways (spurs) are not part of the boundary.
    var out: std.ArrayList(Found) = .empty;
    var poly: std.ArrayList(Point) = .empty;
    var area: f64 = 0;
    for (path) |h| {
        var twice = false;
        for (path) |o| if (o.e == h.e and o.fwd != h.fwd) {
            twice = true;
        };
        if (twice) continue;
        const e = es[h.e];
        // Its signed area (shoelace over a few steps along it), and the
        // path as a polygon, to test q against.
        // Round ones in steps of a 256th of a turn at most, so a curve
        // cut in pieces measures as it does whole.
        const n: usize = if (e.k.turns()) @max(4, @as(usize, @intFromFloat(@ceil(@abs(e.t1 - e.t0) / (2.0 * std.math.pi / 256.0))))) else if (e.k == .bez) @max(4, @as(usize, @intFromFloat(@ceil(@abs(e.t1 - e.t0) * 64)))) else 1;
        for (0..n) |i| {
            const fi: f64 = @floatFromInt(i);
            const fn_: f64 = @floatFromInt(n);
            const ta = if (h.fwd) e.t0 + (e.t1 - e.t0) * fi / fn_ else e.t1 - (e.t1 - e.t0) * fi / fn_;
            const tb = if (h.fwd) e.t0 + (e.t1 - e.t0) * (fi + 1) / fn_ else e.t1 - (e.t1 - e.t0) * (fi + 1) / fn_;
            const pa = e.k.at(ta);
            const pb = e.k.at(tb);
            area += (pa.x * pb.y - pb.x * pa.y) / 2;
            try poly.append(a, pa);
        }
        var dup = false;
        for (out.items) |o| if (std.meta.eql(o, e.f)) {
            dup = true;
        };
        if (!dup) try out.append(a, e.f);
    }
    if (area == 0 or out.items.len == 0) return null;
    return .{ .found = out.items, .area = area, .poly = poly.items };
}

/// The curves path `path` of edges `es` goes along, spurs left out.
fn around(a: Allocator, es: []const Edge, path: []const Step) Allocator.Error![]const geom.Segment {
    var out: std.ArrayList(geom.Segment) = .empty;
    for (path) |h| {
        const twice = for (path) |o| {
            if (o.e == h.e and o.fwd != h.fwd) break true;
        } else false;
        if (twice) continue;
        const e = es[h.e];
        const sweep = @min(2 * std.math.pi, e.t1 - e.t0);
        const seg: geom.Segment = switch (e.k) {
            .straight => .{ .line = .{ e.k.at(e.t0), e.k.at(e.t1) } },
            .round => |r| .{ .arc = .circle(r.c, r.r, r.a0 + e.t0, sweep) },
            .oval => |o| .{ .arc = .ellipse(o.c, o.u, o.v, o.a0 + e.t0, sweep) },
            .bez => |b| .{ .cubic = geom.cubicPart(b.p, e.t0, e.t1) },
        };
        try out.append(a, if (h.fwd) seg else seg.reversed());
    }
    return out.items;
}

/// How much carrier `k` bends to the left, travelled forward or not
/// (its curvature, signed; straight 0).
fn leftBend(k: Carrier, fwd: bool) f64 {
    const c: f64 = switch (k) {
        .straight => 0,
        .round => |r| 1 / r.r,
        .oval => |o| 1 / @sqrt(std.math.hypot(o.u.x, o.u.y) * std.math.hypot(o.v.x, o.v.y)),
        // Its turning over its length, as one bend.
        .bez => |b| blk: {
            const d0 = bezDir(b.p, 0);
            const d1 = bezDir(b.p, 1);
            const turn = std.math.atan2(d0.x * d1.y - d0.y * d1.x, d0.x * d1.x + d0.y * d1.y);
            var len: f64 = 0;
            for (0..16) |i| {
                const pa = geom.cubicAt(b.p, @as(f64, @floatFromInt(i)) / 16);
                const pb = geom.cubicAt(b.p, @as(f64, @floatFromInt(i + 1)) / 16);
                len += std.math.hypot(pb.x - pa.x, pb.y - pa.y);
            }
            break :blk if (len > 0) turn / len else 0;
        },
    };
    return if (fwd) c else -c;
}

/// Whether `q` is inside polygon `p` (even-odd).
fn insidePoly(p: []const Point, q: Point) bool {
    var in = false;
    var j = p.len -% 1;
    for (p, 0..) |pi, i| {
        defer j = i;
        if (p.len == 0) break;
        const pj = p[j];
        if ((pi.y > q.y) != (pj.y > q.y) and q.x < (pj.x - pi.x) * (q.y - pi.y) / (pj.y - pi.y) + pi.x) in = !in;
    }
    return in;
}

test "pieces: a segment cut by a crossing, attached, and a square's inside" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A square of four segments, a diagonal line across it.
    const sq = [4]GeomId{
        try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false),
        try s.addSegment(a, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, false),
        try s.addSegment(a, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 }, false),
        try s.addSegment(a, .{ .x = 0, .y = 10 }, .{ .x = 0, .y = 0 }, false),
    };
    const cut = try s.addSegment(a, .{ .x = 5, .y = -5 }, .{ .x = 5, .y = 15 }, true);
    // The bottom side, right of the crossing at x = 5.
    const f = try pieceAt(&s, a, sq[0], .{ .x = 8, .y = 0.01 });
    try testing.expect(!f.whole());
    try testing.expect(f.from.? == .cross);
    try testing.expectEqual(cut, f.from.?.cross.other);
    const n = s.geometry.items.len;
    const p = (try attach(&s, a, f, true)).?;
    try testing.expectEqual(n + 1, s.geometry.items.len);
    var segs: std.ArrayList(geom.Segment) = .empty;
    try appendSegments(&s, a, p, &segs);
    try testing.expectEqual(1, segs.items.len);
    try testing.expectApproxEqAbs(5, segs.items[0].start().x, 1e-9);
    try testing.expectApproxEqAbs(10, segs.items[0].end().x, 1e-9);
    // Attached again: the same point.
    const again = (try attach(&s, a, try pieceAt(&s, a, sq[0], .{ .x = 8, .y = 0 }), true)).?;
    try testing.expect(again.eql(p));
    // The right half of the square, round (7, 5): four pieces.
    const loop = (try loopAround(&s, a, .{ .x = 7, .y = 5 })).?;
    try testing.expectEqual(4, loop.len);
    // Outside everything: none.
    try testing.expect((try loopAround(&s, a, .{ .x = 30, .y = 5 })) == null);
}

test "pieces: two circles' lens" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const c1 = try s.addCircle(a, .{ .x = 0, .y = 0 }, 5, false);
    const c2 = try s.addCircle(a, .{ .x = 6, .y = 0 }, 5, false);
    const loop = (try loopAround(&s, a, .{ .x = 3, .y = 0 })).?;
    try testing.expectEqual(2, loop.len);
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (loop) |f| try foundSegments(&s, a, f, &segs);
    const ch = try Sketch.chain(a, segs.items);
    try testing.expectEqual(1, ch.wires.len);
    try testing.expectEqual(0, ch.open);
    _ = c1;
    _ = c2;
    // Inside one circle only: the crescent, also two pieces.
    const left = (try loopAround(&s, a, .{ .x = -3, .y = 0 })).?;
    try testing.expectEqual(2, left.len);
}

test "pieces: a crossing as a constraint target" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    _ = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 10 }, false);
    _ = try s.addSegment(a, .{ .x = 0, .y = 10 }, .{ .x = 10, .y = 0 }, false);
    var xs: [4]Crossing = undefined;
    const n = crossingsNear(&s, .{ .x = 5.2, .y = 5.1 }, 1, &xs);
    try testing.expectEqual(1, n);
    try testing.expectApproxEqAbs(5, xs[0].at.x, 1e-9);
    const r = (try attachCrossing(&s, a, xs[0], true)).?;
    // The point is there now: no longer offered as a crossing, and found again.
    try testing.expectEqual(0, crossingsNear(&s, .{ .x = 5.2, .y = 5.1 }, 1, &xs));
    try testing.expectEqual(r, (try attachCrossing(&s, a, .{ .a = 3, .b = 4, .at = .{ .x = 5, .y = 5 } }, false)).?);
    // Dragging an end: the point stays on both.
    _ = try s.drag(a, testing.allocator, .{ .geom = 3, .role = .end }, .{ .x = 10, .y = 14 });
    const p = try s.point(r);
    try testing.expect(std.math.hypot(p.x - 5, p.y - 5) > 0.1);
}

test "pieces: an ellipse cut by a segment and a circle, and the area they share" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const e = try s.addEllipse(a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 5, null, false);
    _ = try s.addSegment(a, .{ .x = -20, .y = 0 }, .{ .x = 20, .y = 0 }, false);
    _ = try s.addCircle(a, .{ .x = 10, .y = 0 }, 3, false);
    // Two crossings with the segment (its ends), two with the circle.
    const cuts = try cutsOn(&s, a, e);
    try testing.expectEqual(4, cuts.len);
    for (cuts) |c| {
        const k = carrier(&s, s.geometry.items[e]).?;
        try testing.expect(k.off(c.at) < 1e-6);
    }
    // Inside the ellipse and the circle, above the segment: three pieces
    // closing on themselves.
    const loop = (try loopAround(&s, a, .{ .x = 8.5, .y = 1 })).?;
    try testing.expectEqual(3, loop.len);
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (loop) |f| try foundSegments(&s, a, f, &segs);
    const ch = try Sketch.chain(a, segs.items);
    try testing.expectEqual(1, ch.wires.len);
    try testing.expectEqual(0, ch.open);
}

test "areas round a place: a regular polygon's face, its path and its circles, smallest first" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A hexagon, radius 10, with its construction circumcircle and
    // inscribed circle (as the polygon tool makes it).
    const refs = try @import("polygon.zig").addRegular(&s, a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 6, false);
    _ = try s.solve(testing.allocator);
    const hex: f64 = 6 * @sqrt(3.0) / 4.0 * 100.0;
    const inner_r = 10 * @cos(std.math.pi / 6.0);
    // Near the centre: inside the inscribed circle (a path of its own, and
    // the face), then the hexagon, then the circumcircle.
    const mid = try areasAround(&s, a, .{ .x = 1, .y = 1 });
    try testing.expectEqual(@as(usize, 3), mid.len);
    try testing.expectEqual(Area.Kind.path, mid[0].kind);
    try testing.expectApproxEqRel(std.math.pi * inner_r * inner_r, mid[0].area, 1e-2);
    try testing.expectApproxEqRel(hex, mid[1].area, 1e-6);
    try testing.expectEqual(@as(usize, 6), mid[1].found.len);
    for (mid[1].found) |f| try testing.expect(f.whole());
    try testing.expectApproxEqRel(std.math.pi * 100.0, mid[2].area, 1e-2);
    try testing.expectEqual(refs.circle, mid[2].found[0].geom);
    // By a corner, between the inscribed circle and the sides: the sliver
    // there first (a face), then the hexagon (its path).
    const corner = try areasAround(&s, a, .{ .x = 9.3, .y = 0 });
    try testing.expectEqual(@as(usize, 3), corner.len);
    try testing.expectEqual(Area.Kind.face, corner[0].kind);
    try testing.expectEqual(Area.Kind.path, corner[1].kind);
    try testing.expectApproxEqRel(hex, corner[1].area, 1e-6);
    try testing.expectApproxEqRel(std.math.pi * 100.0, corner[2].area, 1e-2);
    // A square with nothing in it: its face and its path are one.
    var sq = try Sketch.init(a);
    _ = try sq.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 0 }, false);
    _ = try sq.addSegment(a, .{ .x = 4, .y = 0 }, .{ .x = 4, .y = 4 }, false);
    _ = try sq.addSegment(a, .{ .x = 4, .y = 4 }, .{ .x = 0, .y = 4 }, false);
    _ = try sq.addSegment(a, .{ .x = 0, .y = 4 }, .{ .x = 0, .y = 0 }, false);
    const one = try areasAround(&sq, a, .{ .x = 1, .y = 1 });
    try testing.expectEqual(@as(usize, 1), one.len);
    try testing.expectEqual(Area.Kind.path, one[0].kind);
    // The face round a place with an island in it (a ring between the
    // circles, met first by the ray from inside it) is still found.
    var r = try Sketch.init(a);
    _ = try r.addCircle(a, .{ .x = 0, .y = 0 }, 10, false);
    _ = try r.addCircle(a, .{ .x = 3, .y = 0 }, 2, false);
    const ring = (try loopAround(&r, a, .{ .x = -5, .y = 0 })).?;
    try testing.expectEqual(@as(usize, 1), ring.len);
}

test "what a pattern centred at a place fills: a face less its holes, or what is round a hole" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pi = std.math.pi;
    var s = try Sketch.init(a);
    // A plate, a hole in it with a boss in that, and another hole, cut
    // across.
    const c = [_]Point{ .{ .x = -50, .y = -30 }, .{ .x = 50, .y = -30 }, .{ .x = 50, .y = 30 }, .{ .x = -50, .y = 30 } };
    for (c, 0..) |p, i| _ = try s.addSegment(a, p, c[(i + 1) % 4], false);
    const hole = try s.addCircle(a, .{ .x = -20, .y = 0 }, 10, false);
    const boss = try s.addCircle(a, .{ .x = -20, .y = 0 }, 4, false);
    _ = try s.addCircle(a, .{ .x = 25, .y = 0 }, 8, false);
    _ = try s.addSegment(a, .{ .x = 17, .y = 0 }, .{ .x = 33, .y = 0 }, false);
    // Construction bounds nothing here; an open line encloses nothing.
    _ = try s.addCircle(a, .{ .x = 0, .y = 22 }, 5, true);
    _ = try s.addSegment(a, .{ .x = 0, .y = -20 }, .{ .x = 5, .y = -20 }, false);
    const plate = 6000 - pi * (100 + 64);
    for ([_]struct { Point, bool, f64, bool }{
        .{ .{ .x = 0, .y = 22 }, false, plate, false },
        // In a hole, round its boss or in half of the other.
        .{ .{ .x = -20, .y = 7 }, false, plate, true },
        .{ .{ .x = 25, .y = 2 }, false, plate, true },
        .{ .{ .x = -20, .y = 1 }, false, pi * 16, false },
        // To be joined to others, a hole is itself.
        .{ .{ .x = -20, .y = 7 }, true, pi * (100 - 16), false },
    }) |x| {
        const got = try tileAreas(&s, a, x[0], x[1]);
        try testing.expectApproxEqRel(x[2], got[0].area, 1e-3);
        try testing.expectEqual(x[3], got[0].round);
        try testing.expect(try encloses(&s, a, got[0].found));
    }
    const in_hole = try tileAreas(&s, a, .{ .x = -20, .y = 7 }, false);
    // The hole itself next, less its boss; then the paths, whole.
    try testing.expectEqual(4, in_hole.len);
    try testing.expectEqual(2, in_hole[1].found.len);
    try testing.expectEqual(hole, in_hole[1].found[0].geom);
    try testing.expectEqual(boss, in_hole[1].found[1].geom);
    try testing.expectApproxEqRel(pi * 100, in_hole[2].area, 1e-3);
    try testing.expectApproxEqRel(6000, in_hole[3].area, 1e-3);
    try testing.expectEqual(0, (try tileAreas(&s, a, .{ .x = 80, .y = 0 }, false)).len);
}

test "drawn areas leave construction out; a chain stops at a branch" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A hexagon with its construction circles: near the centre, the
    // hexagon is the first area of drawn geometry.
    _ = try @import("polygon.zig").addRegular(&s, a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 6, false);
    _ = try s.solve(testing.allocator);
    const mid = try inkAreasAround(&s, a, .{ .x = 1, .y = 1 });
    try testing.expectEqual(@as(usize, 1), mid.len);
    try testing.expectApproxEqRel(6 * @sqrt(3.0) / 4.0 * 100.0, mid[0].area, 1e-6);
    // An open path of three segments, a fourth branching off its middle
    // joint, a fifth off by itself.
    var c = try Sketch.init(a);
    const g0 = try c.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 0 }, false);
    const g1 = try c.addSegment(a, .{ .x = 4, .y = 0 }, .{ .x = 4, .y = 4 }, false);
    const g2 = try c.addSegment(a, .{ .x = 4, .y = 4 }, .{ .x = 8, .y = 4 }, false);
    _ = try c.addSegment(a, .{ .x = 8, .y = 4 }, .{ .x = 8, .y = 8 }, false);
    _ = try c.addSegment(a, .{ .x = 8, .y = 4 }, .{ .x = 12, .y = 4 }, false);
    _ = try c.addSegment(a, .{ .x = 20, .y = 0 }, .{ .x = 24, .y = 0 }, false);
    // From the first: on to the branch at (8, 4), no further.
    const ch = try chainFrom(&c, a, g0);
    try testing.expectEqual(@as(usize, 3), ch.len);
    var seen: [3]bool = @splat(false);
    for (ch) |f| for ([_]GeomId{ g0, g1, g2 }, 0..) |g, i| {
        if (f.geom == g) seen[i] = true;
    };
    try testing.expect(seen[0] and seen[1] and seen[2]);
    // A closed square: the whole loop, from any side.
    var sq = try Sketch.init(a);
    const q0 = try sq.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 0 }, false);
    _ = try sq.addSegment(a, .{ .x = 4, .y = 0 }, .{ .x = 4, .y = 4 }, false);
    _ = try sq.addSegment(a, .{ .x = 4, .y = 4 }, .{ .x = 0, .y = 4 }, false);
    _ = try sq.addSegment(a, .{ .x = 0, .y = 4 }, .{ .x = 0, .y = 0 }, false);
    try testing.expectEqual(@as(usize, 4), (try chainFrom(&sq, a, q0)).len);
}

test "pieces: a Bézier curve cut by a segment, the area under it, a point held on it, pulled through a point" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // An arch from (0, 0) to (30, 0), its handles straight up.
    const g = try s.addBezier(a, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 20 }, .{ .x = 30, .y = 20 }, .{ .x = 30, .y = 0 }, false);
    // A segment across its base, joined to its ends; one across it.
    const base = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 0 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = .start }, .{ .geom = base, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = .end }, .{ .geom = base, .role = .end } } } });
    _ = try s.addSegment(a, .{ .x = -5, .y = 10 }, .{ .x = 35, .y = 10 }, false);
    _ = try s.solve(a);
    const cuts = try cutsOn(&s, a, g);
    // Its two ends, and two crossings at y = 10.
    try testing.expectEqual(4, cuts.len);
    for (cuts) |c| {
        const k = carrier(&s, s.geometry.items[g]).?;
        try testing.expect(k.off(c.at) < 1e-6);
    }
    // Under the cut line, above the base: the curve's two pieces, the
    // base and the cut segment's piece.
    const loop = (try loopAround(&s, a, .{ .x = 15, .y = 3 })).?;
    try testing.expectEqual(4, loop.len);
    var segs: std.ArrayList(geom.Segment) = .empty;
    for (loop) |f| try foundSegments(&s, a, f, &segs);
    const ch = try Sketch.chain(a, segs.items);
    try testing.expectEqual(1, ch.wires.len);
    try testing.expectEqual(0, ch.open);
    // A point held on it stays on it as a handle moves.
    const p = try s.addPoint(a, .{ .x = 15, .y = 15 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = .{ .geom = p, .role = .point }, .on = g } } });
    _ = try s.solve(a);
    {
        const k = carrier(&s, s.geometry.items[g]).?;
        try testing.expect(k.off(try s.point(.{ .geom = p, .role = .point })) < 1e-6);
    }
    // Pulled: its middle taken to y = 25, its ends where they were.
    _ = try s.pullBezier(a, a, g, 0.5, .{ .x = 15, .y = 25 });
    const bz = s.bezierPoints(s.geometry.items[g].kind.bezier);
    const mid = geom.cubicAt(bz, 0.5);
    try testing.expectApproxEqAbs(25, mid.y, 1e-6);
    try testing.expectApproxEqAbs(0, bz[0].x, 1e-9);
    try testing.expectApproxEqAbs(30, bz[3].x, 1e-9);
    const k = carrier(&s, s.geometry.items[g]).?;
    try testing.expect(k.off(try s.point(.{ .geom = p, .role = .point })) < 1e-6);
}

test "closed areas: cells side by side, a hole over its plate, what is open none" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const P = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 20, .y = 0 }, .{ .x = 20, .y = 10 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } };
    for (0..6) |i| _ = try s.addSegment(a, P[i], P[(i + 1) % 6], false);
    _ = try s.addSegment(a, P[1], P[4], false);
    _ = try s.addCircle(a, .{ .x = 5, .y = 5 }, 2, false);
    const loose = try s.addSegment(a, .{ .x = 40, .y = 0 }, .{ .x = 50, .y = 0 }, false);
    const all = try a.alloc(bool, s.geometry.items.len);
    @memset(all, true);
    const got = try closedAreas(&s, a, all);
    try testing.expectEqual(3, got.len);
    // Its curves go round it as its polygon does, end to end.
    for (got) |g| {
        for (g.segments, 0..) |sg, i| {
            const next = g.segments[(i + 1) % g.segments.len].start();
            try testing.expectApproxEqAbs(next.x, sg.end().x, 1e-9);
            try testing.expectApproxEqAbs(next.y, sg.end().y, 1e-9);
        }
        try testing.expect((geom.Region{ .wires = &.{.{ .segments = g.segments }} }).signedArea() > 0);
    }
    // Not of a curve that is not marked.
    all[loose] = false;
    all[3] = false;
    try testing.expectEqual(2, (try closedAreas(&s, a, all)).len);
}

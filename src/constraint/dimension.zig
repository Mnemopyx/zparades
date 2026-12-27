//! Dimensions as drawn, after drafting practice (ASME Y14.5, ISO 129):
//! a dimension line parallel to what it measures, ending in arrowheads at
//! extension lines that carry the measured features out to it. Driving
//! constraints and reference dimensions draw alike (a reference value in
//! parentheses is the caller's text).
//!
//! Where a dimension is drawn is its own (`Placement`): saved with it, so a
//! document reopens with each dimension where it was left (the owner,
//! 2026-11-24). `linear` turns the measured points and the placement into
//! the geometry to stroke, in the caller's units (mm); the sizes of
//! arrowheads, gaps and text (`Style`) are given in the same units, so a
//! caller drawing at a fixed size on screen divides its pixels by the zoom.

const std = @import("std");
const topo = @import("zparades_2d");
const geom = topo.curve;

const Point = geom.Point;

/// Where a dimension is drawn, relative to what it measures (so it moves
/// with it). Saved with the dimension.
pub const Placement = struct {
    /// How far the dimension line sits from the middle of the measured
    /// points, mm, along the measure's normal (`Measure.normal`). 0: through
    /// their middle (on the body, where the features are their own
    /// extension lines).
    offset: f64 = 0,
    /// Where the value sits along the line, mm from its middle (0: centred).
    text: f64 = 0,
    /// Arrows outside the extension lines, pointing in, as the user put
    /// them (they go outside by themselves when they do not fit).
    outside: bool = false,
    /// Not drawn.
    hidden: bool = false,
    /// A radius's or diameter's line: its direction from the centre,
    /// radians anticlockwise from +x (`radial`); null for its default (a
    /// circle's 45°, an arc's middle). For them `text` is the value's
    /// distance from the centre along it (0: its default place). An
    /// angle's (`angular`): the way to its value from the corner, from the
    /// middle of the angle measured, and `text` how far out it is.
    angle: ?f64 = null,
    /// A sigil's place (a constraint drawn as a mark, not a dimension:
    /// horizontal, vertical, tangent …): its centre's offset from its
    /// natural point of contact with the geometry it binds, mm in the
    /// sketch's frame, as the user moved it; null for its default place
    /// beside that point. It moves with the geometry.
    sigil: ?Offset = null,

    pub const Offset = struct { x: f64 = 0, y: f64 = 0 };

    pub fn eql(a: Placement, b: Placement) bool {
        return a.offset == b.offset and a.text == b.text and a.outside == b.outside and a.hidden == b.hidden and std.meta.eql(a.angle, b.angle) and std.meta.eql(a.sigil, b.sigil);
    }
};

/// What a linear dimension measures: the distance from `p0` to `p1` along
/// `dir` (a unit vector: the x axis for a horizontal distance, the line
/// between them for an aligned one). `normal` (a unit vector across `dir`)
/// is the side a positive offset moves the dimension line to.
pub const Measure = struct {
    p0: Point,
    p1: Point,
    dir: Point,
    normal: Point,
    /// A feature that is an edge rather than a point: how far it runs
    /// along `normal` (from, to; infinite for a line without end), its
    /// point then its middle. Its extension line starts at its end nearest
    /// the dimension line, and none is drawn when the line crosses it.
    extent: [2]?[2]f64 = .{ null, null },
};

/// Sizes, in the caller's units.
pub const Style = struct {
    /// The visible gap between a feature and its extension line's start.
    gap: f64,
    /// How far an extension line runs past the dimension line.
    overshoot: f64,
    /// An arrowhead's length and half its width (about 3:1).
    arrow: f64,
    arrow_half: f64,
    /// The value's width as drawn, and the room it wants on each side.
    text_width: f64,
    text_clear: f64,
    /// The value's height, for one that stands level whatever it measures.
    text_height: f64 = 0,

    /// Screen sizes (pixels) at `ppm` pixels per unit: the drafting sizes
    /// Graven draws with.
    pub fn screen(ppm: f64, text_width_px: f64) Style {
        return .{
            .gap = 3 / ppm,
            .overshoot = 4 / ppm,
            .arrow = 8 / ppm,
            .arrow_half = 2.7 / ppm,
            .text_width = text_width_px / ppm,
            .text_clear = 4 / ppm,
            .text_height = 9 / ppm,
        };
    }
};

pub const Arrow = struct {
    tip: Point,
    /// The two back corners.
    wings: [2]Point,
};

/// A dimension's geometry to stroke.
pub const Drawn = struct {
    /// Extension lines, from near each feature to just past the dimension
    /// line; null where the dimension line meets the feature itself.
    ext: [2]?[2]Point,
    /// The dimension line, end to end (past the arrows when they are
    /// outside).
    line: [2]Point,
    /// Where the dimension line meets each extension line.
    ends: [2]Point,
    /// None where the measured points coincide (an alignment).
    arrows: ?[2]Arrow,
    /// The middle of the value, on the line, and its reading direction
    /// (upright: rightwards, or upwards when vertical, y up).
    text_at: Point,
    text_dir: Point,
    outside: bool,
    /// The measured points coincide along `dir`.
    aligned: bool,
};

fn add(a: Point, b: Point) Point {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn sub(a: Point, b: Point) Point {
    return .{ .x = a.x - b.x, .y = a.y - b.y };
}

fn mul(a: Point, k: f64) Point {
    return .{ .x = a.x * k, .y = a.y * k };
}

fn dot(a: Point, b: Point) f64 {
    return a.x * b.x + a.y * b.y;
}

fn arrowAt(tip: Point, pointing: Point, normal: Point, st: Style) Arrow {
    const back = sub(tip, mul(pointing, st.arrow));
    return .{ .tip = tip, .wings = .{ add(back, mul(normal, st.arrow_half)), sub(back, mul(normal, st.arrow_half)) } };
}

/// A linear dimension's drafting geometry.
pub fn linear(m: Measure, place: Placement, st: Style) Drawn {
    const mid = mul(add(m.p0, m.p1), 0.5);
    // The dimension line's place across, and where it meets each feature's
    // extension.
    const c = dot(mid, m.normal) + place.offset;
    const q0 = add(m.p0, mul(m.normal, c - dot(m.p0, m.normal)));
    const q1 = add(m.p1, mul(m.normal, c - dot(m.p1, m.normal)));
    // An edge's nearest end to the line: where its extension line starts.
    var feat: [2]Point = .{ m.p0, m.p1 };
    for (&feat, m.extent) |*p, e| if (e) |r| {
        const at = std.math.clamp(c, @min(r[0], r[1]), @max(r[0], r[1]));
        p.* = add(p.*, mul(m.normal, at - dot(p.*, m.normal)));
    };
    var ext: [2]?[2]Point = .{ null, null };
    for (feat, [_]Point{ q0, q1 }, 0..) |p, q, i| {
        const d = c - dot(p, m.normal);
        if (@abs(d) <= st.gap) continue;
        const s: f64 = if (d > 0) 1 else -1;
        ext[i] = .{ add(p, mul(m.normal, s * st.gap)), add(q, mul(m.normal, s * st.overshoot)) };
    }
    const along = dot(sub(q1, q0), m.dir);
    const span = @abs(along);
    // The way from end 0 to end 1.
    const u: Point = if (along >= 0) m.dir else mul(m.dir, -1);
    // Upright: rightwards, or upwards when vertical.
    const text_dir: Point = if (m.dir.x > 1e-12 or (@abs(m.dir.x) <= 1e-12 and m.dir.y > 0)) m.dir else mul(m.dir, -1);
    const centre = mul(add(q0, q1), 0.5);
    const aligned = span < 1e-9;
    if (aligned) return .{ .ext = ext, .line = .{ q0, q1 }, .ends = .{ q0, q1 }, .arrows = null, .text_at = add(centre, mul(text_dir, place.text)), .text_dir = text_dir, .outside = false, .aligned = true };
    const room_arrows = 2 * st.arrow + st.text_clear;
    const outside = place.outside or span < room_arrows;
    var text_at = add(centre, mul(text_dir, place.text));
    // A value that does not fit between the arrows, not placed by hand:
    // past end 1, clear of its arrow.
    if (place.text == 0 and span < room_arrows + st.text_width + 2 * st.text_clear) {
        const past = (if (outside) 2 * st.arrow else 0) + st.text_clear + st.text_width / 2;
        text_at = add(q1, mul(u, past));
    }
    if (outside) {
        const stub = 2 * st.arrow;
        return .{
            .ext = ext,
            .line = .{ sub(q0, mul(u, stub)), add(q1, mul(u, stub)) },
            .ends = .{ q0, q1 },
            .arrows = .{ arrowAt(q0, u, m.normal, st), arrowAt(q1, mul(u, -1), m.normal, st) },
            .text_at = text_at,
            .text_dir = text_dir,
            .outside = true,
            .aligned = false,
        };
    }
    return .{
        .ext = ext,
        .line = .{ q0, q1 },
        .ends = .{ q0, q1 },
        .arrows = .{ arrowAt(q0, mul(u, -1), m.normal, st), arrowAt(q1, u, m.normal, st) },
        .text_at = text_at,
        .text_dir = text_dir,
        .outside = false,
        .aligned = false,
    };
}

/// The placement that puts a dimension's line through `at` (a drag of the
/// line): its offset there, the rest kept.
pub fn offsetThrough(m: Measure, place: Placement, at: Point) Placement {
    var p = place;
    const mid = mul(add(m.p0, m.p1), 0.5);
    p.offset = dot(sub(at, mid), m.normal);
    return p;
}

/// The placement that puts a dimension's value at `at` along its line (a
/// drag of the value; the line follows across).
pub fn textAt(m: Measure, place: Placement, at: Point) Placement {
    var p = offsetThrough(m, place, at);
    const mid = mul(add(m.p0, m.p1), 0.5);
    const text_dir: Point = if (m.dir.x > 1e-12 or (@abs(m.dir.x) <= 1e-12 and m.dir.y > 0)) m.dir else mul(m.dir, -1);
    p.text = dot(sub(at, mid), text_dir);
    return p;
}

/// `place` kept within `reach` (mm) of what it measures, so a dimension
/// reads as belonging to its features (the owner, 2026-11-24): its line no
/// further than `reach` beyond the farther feature across, its value no
/// further than `reach` beyond either end along.
pub fn withinReach(m: Measure, place: Placement, reach: f64) Placement {
    return withinReachOf(m, null, place, reach);
}

/// The corners of a box, least then most.
pub const Box = [2]Point;

/// `withinReach`, of all of a drawing as well (`box`: what it covers), so a
/// dimension of something inside can be put outside the whole (Mnemopyx,
/// 2026-12-27).
pub fn withinReachOf(m: Measure, box: ?Box, place: Placement, reach: f64) Placement {
    var p = place;
    const mid = mul(add(m.p0, m.p1), 0.5);
    const n0 = dot(sub(m.p0, mid), m.normal);
    const n1 = dot(sub(m.p1, mid), m.normal);
    var lo = @min(n0, n1);
    var hi = @max(n0, n1);
    const c = dot(mid, m.normal);
    for (m.extent) |e| if (e) |r| for (r) |v| if (std.math.isFinite(v)) {
        lo = @min(lo, v - c);
        hi = @max(hi, v - c);
    };
    if (box) |b| {
        lo = @min(lo, -support(b, mid, mul(m.normal, -1)));
        hi = @max(hi, support(b, mid, m.normal));
    }
    p.offset = std.math.clamp(p.offset, lo - reach, hi + reach);
    const half = @abs(dot(sub(m.p1, m.p0), m.dir)) / 2;
    p.text = std.math.clamp(p.text, -(half + reach), half + reach);
    return p;
}

/// How far box `b` goes from `at` the way `u` points.
fn support(b: Box, at: Point, u: Point) f64 {
    const far: Point = .{ .x = if (u.x > 0) b[1].x else b[0].x, .y = if (u.y > 0) b[1].y else b[0].y };
    return dot(sub(far, at), u);
}

/// What a radius or diameter measures: a circle (or an arc's circle).
pub const Round = struct {
    centre: Point,
    r: f64,
    /// Across the whole circle, through the centre (arrows at both ends);
    /// otherwise from the centre to the curve (one arrow).
    diameter: bool,
    /// The line's direction when its placement has none (radians).
    default_angle: f64,
    /// An arc's: where it starts and how far it sweeps anticlockwise
    /// (radians). A diameter whose far end misses the arc ends a little
    /// past the centre, with no arrow there (ISO 129-1).
    sweep: ?[2]f64 = null,

    /// Whether the curve passes the direction `a` (radians) from the centre.
    pub fn covers(m: Round, a: f64) bool {
        const sw = m.sweep orelse return true;
        const tau = 2 * std.math.pi;
        const d = @mod(a - sw[0], tau);
        return d <= sw[1] + 1e-9 or d >= tau - 1e-9;
    }
};

/// A radius's or diameter's geometry to stroke.
pub const RoundDrawn = struct {
    /// The dimension line, end to end: through the centre for a diameter,
    /// from it for a radius; past the curve as a leader under a value
    /// placed outside, and past the arrows when they are outside.
    line: [2]Point,
    /// Where the line meets the curve: end 1 on the line's direction,
    /// end 0 opposite (a diameter) or the centre (a radius).
    ends: [2]Point,
    /// An arrowhead on the curve at each end; a radius has none at the
    /// centre.
    arrows: [2]?Arrow,
    text_at: Point,
    text_dir: Point,
    /// The line's direction (unit), from the centre.
    dir: Point,
    outside: bool,
};

fn upright(u: Point) Point {
    return if (u.x > 1e-12 or (@abs(u.x) <= 1e-12 and u.y > 0)) u else mul(u, -1);
}

/// A radius or diameter after drafting practice (ISO 129-1): its line
/// through (or from) the centre at the placed angle, ending in arrowheads
/// on the curve; the value along it, upright, centred on the line when it
/// fits, else past the curve on the line carried out as a leader. Arrows
/// go outside, pointing in, when there is no room for them inside (or the
/// user put them there).
pub fn radial(m: Round, place: Placement, st: Style) RoundDrawn {
    const a = place.angle orelse m.default_angle;
    const u: Point = .{ .x = @cos(a), .y = @sin(a) };
    const r = @abs(m.r);
    const e1 = add(m.centre, mul(u, r));
    // A diameter across an arc that does not reach round to its other end:
    // one arrow, the line a little past the centre.
    const half = m.diameter and !m.covers(a + std.math.pi);
    const both = m.diameter and !half;
    const e0 = if (m.diameter) sub(m.centre, mul(u, r)) else m.centre;
    const span = if (both) 2 * r else r;
    const heads: f64 = if (both) 2 else 1;
    const room_arrows = heads * st.arrow + st.text_clear;
    const outside = place.outside or span < room_arrows;
    // Where the value sits, from the centre along u.
    var t = place.text;
    if (t == 0) {
        const fits = !outside and span >= room_arrows + st.text_width + 2 * st.text_clear;
        t = if (fits) (if (both) 0 else r / 2) else r + (if (outside) 2 * st.arrow else 0) + st.text_clear + st.text_width / 2;
    }
    const text_dir = upright(u);
    // The line runs on under a value placed past the curve, and past
    // outside arrows by a stub.
    var far = r;
    if (outside) far = r + 2 * st.arrow;
    if (t + st.text_width / 2 > far) far = t + st.text_width / 2;
    var near: f64 = if (both) -r else if (half) -@min(r / 2, 4 * st.arrow) else 0;
    if (both and outside) near = -r - 2 * st.arrow;
    if (both and t - st.text_width / 2 < near) near = t - st.text_width / 2;
    const nrm: Point = .{ .x = -u.y, .y = u.x };
    const arrows: [2]?Arrow = if (outside)
        .{ if (both) arrowAt(e0, u, nrm, st) else null, arrowAt(e1, mul(u, -1), nrm, st) }
    else
        .{ if (both) arrowAt(e0, mul(u, -1), nrm, st) else null, arrowAt(e1, u, nrm, st) };
    return .{
        .line = .{ add(m.centre, mul(u, near)), add(m.centre, mul(u, far)) },
        .ends = .{ e0, e1 },
        .arrows = arrows,
        .text_at = add(m.centre, mul(u, t)),
        .text_dir = text_dir,
        .dir = u,
        .outside = outside,
    };
}

/// The placement that puts a radius's or diameter's value at `at` (a drag
/// of it): the line turned to point there, the value that far out.
pub fn radialTextAt(m: Round, place: Placement, at: Point) Placement {
    var p = place;
    const v = sub(at, m.centre);
    const d = @sqrt(dot(v, v));
    if (d < 1e-9) return p;
    p.angle = std.math.atan2(v.y, v.x);
    p.text = d;
    return p;
}

/// `place` with a radius's or diameter's value no further than `reach`
/// (mm) beyond its curve.
pub fn radialWithinReach(m: Round, place: Placement, reach: f64) Placement {
    return radialWithinReachOf(m, null, place, reach);
}

/// `radialWithinReach`, of all of a drawing as well (`withinReachOf`).
pub fn radialWithinReachOf(m: Round, box: ?Box, place: Placement, reach: f64) Placement {
    var p = place;
    const a = place.angle orelse m.default_angle;
    const out = if (box) |b| support(b, m.centre, .{ .x = @cos(a), .y = @sin(a) }) else 0;
    p.text = @min(p.text, @max(@abs(m.r), out) + reach);
    return p;
}

/// What an angle measures: where its two lines meet, and the turn from one
/// to the other.
pub const Corner = struct {
    vertex: Point,
    /// The first line's direction (radians), and the turn anticlockwise
    /// from there to the second's, more than 0.
    from: f64,
    sweep: f64,
    /// How far each runs, from the vertex along its direction here (from,
    /// to; infinite for a line without end).
    runs: [2][2]f64,
    /// The lines are on the other side of the vertex: the angle is marked
    /// there, opposite, until it is placed.
    opposite: bool = false,

    fn middle(m: Corner) f64 {
        return m.from + m.sweep / 2;
    }
};

/// An angle's geometry to stroke.
pub const Angled = struct {
    /// Extension lines, carrying the lines measured out (or in) to the arc.
    ext: [2]?[2]Point,
    /// The dimension line: an arc about `centre`, from direction `from`
    /// anticlockwise through `sweep` (radians).
    centre: Point,
    r: f64,
    from: f64,
    sweep: f64,
    arrows: [2]Arrow,
    /// The middle of the value, which reads level.
    text_at: Point,

    /// How far `q` is from the arc.
    pub fn off(d: Angled, q: Point) f64 {
        const v = sub(q, d.centre);
        const tau = 2 * std.math.pi;
        if (@mod(std.math.atan2(v.y, v.x) - d.from, tau) <= d.sweep) return @abs(@sqrt(dot(v, v)) - d.r);
        const a = sub(q, d.at(0));
        const b = sub(q, d.at(1));
        return @sqrt(@min(dot(a, a), dot(b, b)));
    }

    /// The place `t` of the way (0 to 1) along the arc.
    pub fn at(d: Angled, t: f64) Point {
        return add(d.centre, polar(d.from + d.sweep * t, d.r));
    }
};

fn polar(a: f64, r: f64) Point {
    return .{ .x = r * @cos(a), .y = r * @sin(a) };
}

/// `a` as an angle from -π to π.
fn turned(a: f64) f64 {
    return std.math.atan2(@sin(a), @cos(a));
}

/// An angle after drafting practice (ISO 129-1): an arc about the corner
/// between extension lines that carry the two lines to it, arrowheads on
/// its ends, the value level just outside it. Placed on the other side of
/// the corner it is the angle opposite, which is the same; placed beside
/// either, the arc runs on to the value.
pub fn angular(m: Corner, place: Placement, st: Style) Angled {
    const t = turned(place.angle orelse if (m.opposite) std.math.pi else 0);
    // The one it is in or nearest to, and the value's turn from its middle.
    const across = m.sweep < std.math.pi and @abs(t) > std.math.pi / 2.0;
    const base = m.middle() + if (across) @as(f64, std.math.pi) else 0;
    const by = if (across) turned(t - std.math.pi) else t;
    var runs = m.runs;
    if (across) for (&runs, m.runs) |*r, x| {
        r.* = .{ -x[1], -x[0] };
    };
    const u = polar(m.middle() + t, 1);
    const clear = @abs(u.x) * st.text_width / 2 + @abs(u.y) * st.text_height / 2 + st.text_clear;
    var r = place.text - clear;
    var text_r = place.text;
    if (place.text == 0) {
        r = 3.25 * st.arrow;
        // Out to where both lines are, when they stop short of the corner.
        for (runs) |x| if (std.math.isFinite(x[0])) {
            r = @max(r, x[0]);
        };
        text_r = r + clear;
    } else r = @max(r, 1.25 * st.arrow);
    const half = m.sweep / 2;
    const ends = [2]f64{ base - half, base + half };
    const outside = place.outside or r * m.sweep < 2 * st.arrow + st.text_clear;
    const stub = if (outside) @min(2 * st.arrow / r, 0.5) else 0;
    const lo = @min(-half - stub, by);
    const hi = @max(half + stub, by);
    var out: Angled = .{ .ext = .{ null, null }, .centre = m.vertex, .r = r, .from = base + lo, .sweep = hi - lo, .arrows = undefined, .text_at = add(m.vertex, polar(m.middle() + t, text_r)) };
    // An arrowhead lies along the arc: turned to half its own length on.
    const lean = @min(st.arrow / (2 * r), 0.6);
    for (&out.arrows, ends, [2]f64{ -1, 1 }) |*w, a, way| {
        const points = if (outside) -way else way;
        const n = a - points * lean;
        const along: Point = .{ .x = -@sin(n) * points, .y = @cos(n) * points };
        w.* = arrowAt(add(m.vertex, polar(a, r)), along, polar(n, 1), st);
    }
    for (&out.ext, ends, runs) |*e, a, x| {
        if (r > x[1] + st.gap) {
            e.* = .{ add(m.vertex, polar(a, x[1] + st.gap)), add(m.vertex, polar(a, r + st.overshoot)) };
        } else if (r < x[0] - st.gap) {
            e.* = .{ add(m.vertex, polar(a, x[0] - st.gap)), add(m.vertex, polar(a, @max(r - st.overshoot, 0))) };
        }
    }
    return out;
}

/// The placement that puts an angle's value at `at` (a drag of it): the arc
/// just inside it, no further than `reach` beyond the lines measured or the
/// drawing (`box`).
pub fn angularTextAt(m: Corner, box: ?Box, place: Placement, at: Point, reach: f64) Placement {
    var p = place;
    const v = sub(at, m.vertex);
    const d = @sqrt(dot(v, v));
    if (d < 1e-9) return p;
    const a = std.math.atan2(v.y, v.x);
    p.angle = turned(a - m.middle());
    var far: f64 = 0;
    for (m.runs) |r| for (r) |x| if (std.math.isFinite(x)) {
        far = @max(far, @abs(x));
    };
    if (box) |b| far = @max(far, support(b, m.vertex, polar(a, 1)));
    p.text = @min(d, far + reach);
    return p;
}

const testing = std.testing;

test "within reach: the line and the value kept near the features" {
    const m: Measure = .{ .p0 = .{ .x = 0, .y = 0 }, .p1 = .{ .x = 40, .y = 10 }, .dir = .{ .x = 1, .y = 0 }, .normal = .{ .x = 0, .y = 1 } };
    // Mid (20, 5); features at -5 and +5 across, 20 each way along.
    const far = withinReach(m, .{ .offset = 100, .text = -100 }, 8);
    try testing.expectEqual(@as(f64, 13), far.offset);
    try testing.expectEqual(@as(f64, -28), far.text);
    const below = withinReach(m, .{ .offset = -100, .text = 3 }, 8);
    try testing.expectEqual(@as(f64, -13), below.offset);
    try testing.expectEqual(@as(f64, 3), below.text);
}

const test_style: Style = .{ .gap = 1, .overshoot = 2, .arrow = 3, .arrow_half = 1, .text_width = 10, .text_clear = 1 };

test "a dimension on the body: no extension lines, arrows inside" {
    // 0 to 40 along x, both at y 0.
    const m: Measure = .{ .p0 = .{ .x = 0, .y = 0 }, .p1 = .{ .x = 40, .y = 0 }, .dir = .{ .x = 1, .y = 0 }, .normal = .{ .x = 0, .y = 1 } };
    const d = linear(m, .{}, test_style);
    try testing.expect(d.ext[0] == null and d.ext[1] == null);
    try testing.expect(!d.outside);
    const a = d.arrows.?;
    try testing.expectEqual(@as(f64, 0), a[0].tip.x);
    try testing.expectEqual(@as(f64, 3), a[0].wings[0].x);
    try testing.expectEqual(@as(f64, 37), a[1].wings[0].x);
    try testing.expectEqual(@as(f64, 20), d.text_at.x);
}

test "moved off the body: extension lines from a gap to past the line" {
    // Points at heights 0 and 10; the line 25 above their middle (5): at 30.
    const m: Measure = .{ .p0 = .{ .x = 0, .y = 0 }, .p1 = .{ .x = 40, .y = 10 }, .dir = .{ .x = 1, .y = 0 }, .normal = .{ .x = 0, .y = 1 } };
    const d = linear(m, .{ .offset = 25 }, test_style);
    try testing.expectEqual(@as(f64, 30), d.line[0].y);
    const e0 = d.ext[0].?;
    try testing.expectEqual(@as(f64, 1), e0[0].y);
    try testing.expectEqual(@as(f64, 32), e0[1].y);
    try testing.expectEqual(@as(f64, 11), d.ext[1].?[0].y);
    // Dragging the line to 50 sets the offset that puts it there.
    const p = offsetThrough(m, .{ .offset = 25 }, .{ .x = 7, .y = 50 });
    try testing.expectEqual(@as(f64, 45), p.offset);
    // Below them instead: the extension lines run down.
    const below = linear(m, .{ .offset = -20 }, test_style);
    try testing.expectEqual(@as(f64, -1), below.ext[0].?[0].y);
    try testing.expectEqual(@as(f64, -17), below.ext[0].?[1].y);
}

test "too tight: arrows outside pointing in, the value past them" {
    const m: Measure = .{ .p0 = .{ .x = 0, .y = 0 }, .p1 = .{ .x = 0, .y = 5 }, .dir = .{ .x = 0, .y = 1 }, .normal = .{ .x = -1, .y = 0 } };
    const d = linear(m, .{}, test_style);
    try testing.expect(d.outside);
    const a = d.arrows.?;
    // The arrow at end 0 points up (in), its back below it.
    try testing.expectEqual(@as(f64, -3), a[0].wings[0].y);
    try testing.expectEqual(@as(f64, -6), d.line[0].y);
    try testing.expectEqual(@as(f64, 11), d.line[1].y);
    // Upright: reads upwards; the value past end 1.
    try testing.expectEqual(@as(f64, 1), d.text_dir.y);
    try testing.expectEqual(@as(f64, 5 + 6 + 1 + 5), d.text_at.y);
}

test "edges: the extension line from the nearer end, none where the line crosses" {
    // Two vertical edges, x 0 (y 0 to 20) and x 40 (y 5 to 15); the line
    // at y 30: from each top. At y 10: across both, no extension lines.
    const m: Measure = .{ .p0 = .{ .x = 0, .y = 10 }, .p1 = .{ .x = 40, .y = 10 }, .dir = .{ .x = 1, .y = 0 }, .normal = .{ .x = 0, .y = 1 }, .extent = .{ .{ 0, 20 }, .{ 5, 15 } } };
    const d = linear(m, .{ .offset = 20 }, test_style);
    try testing.expectEqual(@as(f64, 21), d.ext[0].?[0].y);
    try testing.expectEqual(@as(f64, 16), d.ext[1].?[0].y);
    const on = linear(m, .{}, test_style);
    try testing.expect(on.ext[0] == null and on.ext[1] == null);
    // An infinite line: never one.
    var inf = m;
    inf.extent[1] = .{ -std.math.inf(f64), std.math.inf(f64) };
    try testing.expect(linear(inf, .{ .offset = 50 }, test_style).ext[1] == null);
}

test "a diameter: through the centre, arrows on the circle pointing out" {
    const m: Round = .{ .centre = .{ .x = 0, .y = 0 }, .r = 20, .diameter = true, .default_angle = 0 };
    const d = radial(m, .{}, test_style);
    try testing.expect(!d.outside);
    try testing.expectEqual(@as(f64, -20), d.ends[0].x);
    try testing.expectEqual(@as(f64, 20), d.ends[1].x);
    // Arrow at end 1 points out (+x): its wings behind the tip.
    try testing.expectEqual(@as(f64, 17), d.arrows[1].?.wings[0].x);
    try testing.expectEqual(@as(f64, -17), d.arrows[0].?.wings[0].x);
    // The value centred on the line.
    try testing.expectEqual(@as(f64, 0), d.text_at.x);
    try testing.expectEqual(@as(f64, -20), d.line[0].x);
    try testing.expectEqual(@as(f64, 20), d.line[1].x);
}

test "a small diameter: arrows outside pointing in, the value past them" {
    const m: Round = .{ .centre = .{ .x = 0, .y = 0 }, .r = 2, .diameter = true, .default_angle = 0 };
    const d = radial(m, .{}, test_style);
    try testing.expect(d.outside);
    // At end 1 (x 2) pointing in: wings beyond it.
    try testing.expectEqual(@as(f64, 5), d.arrows[1].?.wings[0].x);
    try testing.expectEqual(@as(f64, -5), d.arrows[0].?.wings[0].x);
    try testing.expectEqual(@as(f64, 2 + 6 + 1 + 5), d.text_at.x);
    // The line runs under the value.
    try testing.expectEqual(@as(f64, 2 + 6 + 1 + 10), d.line[1].x);
}

test "a radius: one arrow, the value halfway; dragged, the line turns" {
    const m: Round = .{ .centre = .{ .x = 10, .y = 0 }, .r = 20, .diameter = false, .default_angle = 0 };
    const d = radial(m, .{}, test_style);
    try testing.expect(d.arrows[0] == null);
    try testing.expectEqual(@as(f64, 10), d.line[0].x);
    try testing.expectEqual(@as(f64, 20), d.text_at.x);
    // The value dragged up past the curve: the line points up, carried out
    // under it.
    const p = radialTextAt(m, .{}, .{ .x = 10, .y = 30 });
    try testing.expectApproxEqAbs(std.math.pi / 2.0, p.angle.?, 1e-12);
    try testing.expectEqual(@as(f64, 30), p.text);
    const up = radial(m, p, test_style);
    try testing.expectApproxEqAbs(@as(f64, 35), up.line[1].y, 1e-12);
    try testing.expectEqual(@as(f64, 25), radialWithinReach(m, p, 5).text);
}

test "an arc's diameter: one arrow, past the centre, when the far side has no arc" {
    // The upper half of a circle of radius 20.
    const m: Round = .{ .centre = .{ .x = 0, .y = 0 }, .r = 20, .diameter = true, .default_angle = std.math.pi / 2.0, .sweep = .{ 0, std.math.pi } };
    const d = radial(m, .{}, test_style);
    try testing.expect(d.arrows[0] == null and d.arrows[1] != null);
    try testing.expectApproxEqAbs(@as(f64, -10), d.line[0].y, 1e-12);
    // Turned to lie along its ends: both on the arc, both arrows.
    const across = radial(m, .{ .angle = 0 }, test_style);
    try testing.expect(across.arrows[0] != null);
}

test "an angle: its arc between extension lines, opposite, and beside" {
    const st: Style = .{ .gap = 0.1, .overshoot = 0.2, .arrow = 0.5, .arrow_half = 0.2, .text_width = 2, .text_clear = 0.2, .text_height = 0.5 };
    // A right angle at the origin, its lines 4 and 10 long.
    const m: Corner = .{ .vertex = .{ .x = 0, .y = 0 }, .from = 0, .sweep = std.math.pi / 2.0, .runs = .{ .{ 0, 4 }, .{ 0, 10 } } };
    const d = angular(m, angularTextAt(m, null, .{}, .{ .x = 6, .y = 6 }, 5), st);
    try testing.expectApproxEqAbs(6, d.text_at.x, 1e-9);
    try testing.expectApproxEqAbs(6, d.text_at.y, 1e-9);
    // The arc is inside the value, past the short line, which is carried on.
    try testing.expect(d.r > 6 and d.r < 8.3);
    try testing.expectApproxEqAbs(4.1, d.ext[0].?[0].x, 1e-9);
    try testing.expectApproxEqAbs(d.r + 0.2, d.ext[0].?[1].x, 1e-9);
    try testing.expect(d.ext[1] == null);
    try testing.expectApproxEqAbs(std.math.pi / 2.0, d.sweep, 1e-9);
    try testing.expectApproxEqAbs(0, d.off(d.at(0.3)), 1e-9);
    // Opposite: both carried through the corner.
    const o = angular(m, angularTextAt(m, null, .{}, .{ .x = -3, .y = -3 }, 5), st);
    try testing.expectApproxEqAbs(-3, o.text_at.x, 1e-9);
    try testing.expect(o.at(0.5).x < 0 and o.at(0.5).y < 0);
    try testing.expect(o.ext[0].?[1].x < 0 and o.ext[1].?[1].y < 0);
    try testing.expectApproxEqAbs(std.math.pi / 2.0, o.sweep, 1e-9);
    // Beside it: the arc goes on to the value.
    const b = angular(m, angularTextAt(m, null, .{}, .{ .x = -1, .y = 6 }, 5), st);
    try testing.expect(b.sweep > std.math.pi / 2.0);
    try testing.expectApproxEqAbs(0, b.from, 1e-9);
    // No further than it reaches.
    try testing.expectApproxEqAbs(15, angularTextAt(m, null, .{}, .{ .x = 99, .y = 0 }, 5).text, 1e-9);
}

test "a dimension of something inside a drawing goes outside the whole, and no further than its reach" {
    const m: Measure = .{ .p0 = .{ .x = 4, .y = 5 }, .p1 = .{ .x = 6, .y = 5 }, .dir = .{ .x = 1, .y = 0 }, .normal = .{ .x = 0, .y = 1 }, .extent = .{ .{ 4, 6 }, .{ 4, 6 } } };
    const box: Box = .{ .{ .x = -10, .y = -20 }, .{ .x = 30, .y = 40 } };
    try testing.expectApproxEqAbs(35 + 3, withinReachOf(m, box, .{ .offset = 99 }, 3).offset, 1e-9);
    try testing.expectApproxEqAbs(-25 - 3, withinReachOf(m, box, .{ .offset = -99 }, 3).offset, 1e-9);
    try testing.expectApproxEqAbs(1 + 3, withinReach(m, .{ .offset = 99 }, 3).offset, 1e-9);
    const r: Round = .{ .centre = .{ .x = 0, .y = 0 }, .r = 2, .diameter = false, .default_angle = 0 };
    try testing.expectApproxEqAbs(33, radialWithinReachOf(r, box, .{ .text = 99 }, 3).text, 1e-9);
}

//! Constraints on basic geometry (decided 2026-11-24, the owner: they act
//! on points, edges, intersections and distances, never on whatever
//! containers use them): points, segments, circles, arcs, infinite lines and
//! rays over plain unknowns, and the constraints between them, each one or
//! two residuals that are zero when it holds. Sketches keep their geometry
//! here; a document's containers hand theirs (corners as points, edges as
//! segments) the same way.

const std = @import("std");
const topo = @import("zparades_2d");
const geom = topo.curve;
const dual = @import("dual.zig");
const solve = @import("solve.zig");
const dimension = @import("dimension.zig");

const Point = geom.Point;
const D = dual.D;
const V = dual.V;

pub const Error = error{ NoSuchGeometry, NoSuchPoint, WrongKind, NotSimilar };
const group_ = @import("group.zig");

pub const VarId = u32;
pub const GeomId = u32;
pub const ConstraintId = u32;
/// A group (`group.zig`); `no_group`: in none.
pub const GroupId = u32;
pub const no_group: GroupId = std.math.maxInt(u32);

/// A point's two unknowns.
pub const Pt = struct {
    pub const _fields = .{ .x = .{ .index_of = f64 }, .y = .{ .index_of = f64 } };
    x: VarId,
    y: VarId,
};

/// A coordinate that is a constant plus multiples of unknowns (at most
/// two): where an edge of a box lies, its origin less a fraction of its
/// size; a coordinate no unknown moves is its constant alone.
pub const Affine = struct {
    c: f64 = 0,
    vars: [2]VarId = .{ 0, 0 },
    k: [2]f64 = .{ 0, 0 },

    pub fn at(a: Affine, vars: []const f64) f64 {
        return a.c + a.k[0] * vars[a.vars[0]] + a.k[1] * vars[a.vars[1]];
    }
};

pub const Ellipse = struct {
    c: Pt,
    major: Pt,
    minor: Pt,
    ends: ?[2]Pt = null,
};

/// A cubic Bézier curve (the owner, 2026-11-29): from `a` to `b`, its
/// shape from two control points, `c1` (the start's handle: the curve
/// leaves `a` toward it, its tangent there 3 (c1 - a)) and `c2` (the end's
/// handle: it arrives at `b` from it, its tangent there 3 (b - c2)). All
/// four are ordinary points (roles `start`, `control1`, `control2`,
/// `end`), constrained like any other.
pub const Bezier = struct {
    a: Pt,
    c1: Pt,
    c2: Pt,
    b: Pt,
};

/// Part of curve `geom` from point `from` to point `to` (both lying on
/// it): along a straight one, either way; round a circle, counter-clockwise
/// from `from`. Without ends, the whole curve. (A sketch's pieces,
/// `sketch.pieces`: named here so a path's length can be constrained.)
pub const Piece = struct {
    pub const _fields = .{ .geom = .{ .index_of = Geometry } };
    geom: GeomId,
    /// Which of its curves (a macro's: indexed, `Part`).
    part: Part = .{},
    from: ?PointRef = null,
    to: ?PointRef = null,

    pub fn whole(p: Piece) bool {
        return p.from == null or p.to == null;
    }

    pub fn eql(a: Piece, b: Piece) bool {
        return std.meta.eql(a, b);
    }
};

/// A path of pieces of curves (the owner, 2026-11-30: a "wire"), joined
/// end to end, marked in `count` equal parts (none: 0), every `major`th
/// mark drawn longer (0: none). Its length can be constrained
/// (`Constraint.path_length`); its marks are not points (`sketch.wires`).
pub const Wire = struct {
    pieces: std.ArrayList(Piece) = .empty,
    count: u32 = 10,
    major: u32 = 0,
    /// Where the marks start, mm along the path from its start (either
    /// way; round a closed path, as far round): marks fall every part
    /// length from there, as many as fit on an open path.
    offset: f64 = 0,
    /// Taken away: kept so the others' indices hold.
    removed: bool = false,
};

pub const Geometry = struct {
    pub const _fields = .{ .group = .{ .index_of = group_.Group } };
    kind: union(enum) {
        point: Pt,
        /// A point placed by unknowns that are not its own: each
        /// coordinate an `Affine` of them (a corner or edge of a box whose
        /// unknowns are its origin and size). Referred to as `.point`.
        affine: struct { x: Affine, y: Affine },
        segment: struct { a: Pt, b: Pt },
        circle: struct {
            pub const _fields = .{ .r = .{ .index_of = f64 } };
            c: Pt,
            r: VarId,
        },
        /// Counter-clockwise from `a` to `b` about `c`; its radius is
        /// |a - c|, and an internal equation keeps |b - c| the same. How
        /// it was drawn (`by`) is how it is shown and edited (the owner,
        /// 2026-12-02): see `Arc`.
        arc: Arc,
        /// An ellipse (the owner, 2026-11-28): about `c`, its semi-axes
        /// from `c` to `major` and to `minor` (points of it, roles `major`
        /// and `minor`; an internal equation keeps them at right angles;
        /// `major` names the first axis, whichever is longer). With `ends`,
        /// an arc of it, counter-clockwise from the first to the second
        /// (roles `start`, `end`; internal equations keep them on it).
        ellipse: Ellipse,
        /// A cubic Bézier curve: see `Bezier`.
        bezier: Bezier,
        /// Infinite: the points p with n·p = rho, n = (cos theta, sin theta).
        line: struct {
            pub const _fields = .{ .theta = .{ .index_of = f64 }, .rho = .{ .index_of = f64 } };
            theta: VarId,
            rho: VarId,
        },
        /// From `o` in direction (cos angle, sin angle), without end.
        ray: struct {
            pub const _fields = .{ .angle = .{ .index_of = f64 } };
            o: Pt,
            angle: VarId,
        },
        /// A macro (see `PolarGrid`): its driving geometry as unknowns,
        /// its counts as properties.
        polar_grid: PolarGrid,
        /// A macro (see `Tessellation`): an area filled with tiles.
        tessellation: Tessellation,
    },
    /// Construction geometry guides and is constrained like any other, but
    /// is never output. Infinite lines and rays are always construction.
    construction: bool = false,
    /// The sketch's origin and axes: fixed, never output or removed.
    reference: bool = false,
    /// Removed: kept in place so IDs hold, its unknowns fixed, ignored.
    removed: bool = false,
    /// Construction geometry that is output all the same while this
    /// parameter's value is not 0 (empty: never). Whatever uses the sketch
    /// sets the parameter: a homing bump drawn as construction, made
    /// physical on the keys that ask for it.
    physical_when: []const u8 = "",
    /// The innermost group holding it (`group.zig`), or none.
    group: GroupId = no_group,

    /// A fill's lines (a tessellation's): no edge of the sketch, and no
    /// guide either, so what is or is not construction passes it by
    /// (Mnemopyx, 2026-12-27). It is kept with `construction` on.
    pub fn isFill(g: Geometry) bool {
        return g.kind == .tessellation;
    }

    /// Construction geometry that guides, drawn as such.
    pub fn guides(g: Geometry) bool {
        return g.construction and !g.isFill();
    }
};

/// How an arc was drawn, which is how it is shown and edited (the owner,
/// 2026-12-02: "the way the geometry is drawn is also how the geometry is
/// shown and edited"). The same circle's piece in each; what differs is
/// which of its points are its handles:
/// * `centre`: about its centre, from its start to its end; its centre,
///   start and end are its points.
/// * `three_points`: from its start to its end through a third point of
///   it (`through`, role `through`, held on it by an internal equation);
///   its start, through point and end are its points, its centre only
///   follows from them.
/// * `tangent`: leaving the end of another curve along it, to its end
///   (the join and the tangency are ordinary constraints); its start and
///   end are its points.
pub const ArcBy = enum { centre, three_points, tangent };

/// An arc (see `Geometry.kind.arc`, `ArcBy`).
pub const Arc = struct {
    c: Pt,
    a: Pt,
    b: Pt,
    by: ArcBy = .centre,
    /// A three-point arc's third point: on it, between its ends as drawn.
    through: ?Pt = null,
};

/// A point of a geometry: a point itself, a segment's or arc's start or
/// end, a circle's or arc's centre, a ray's origin; a macro's bind point
/// (`node`: a polar grid's `i`th angle, `j`th radius, either `last` for
/// the last, which stays the last whatever its count).
pub const PointRef = struct {
    pub const _fields = .{ .geom = .{ .index_of = Geometry } };
    geom: GeomId,
    role: enum { point, start, end, centre, origin, node, major, minor, control1, control2, through } = .point,
    i: u32 = 0,
    j: u32 = 0,
};

/// A bind point's index meaning the last, whatever the count.
pub const last: u32 = std.math.maxInt(u32);

/// Which curve of a geometry is meant (the owner, 2026-11-28: indexed
/// curve references): the geometry itself (`whole`), or one of a macro's
/// curves by its index, as a bind point is: a polar grid's `k`th ring (an
/// arc or circle at its `k`th radius, across its sweep) or `k`th border (a
/// radial line at its `k`th angle, from its first radius to its second);
/// `last` for the last, which stays the last.
pub const Part = struct {
    role: enum { whole, ring, border } = .whole,
    k: u32 = 0,

    pub fn isWhole(p: Part) bool {
        return p.role == .whole;
    }
};

/// A polar grid, a macro object (the owner, 2026-11-27): held by its
/// driving geometry alone, a centre `c`, two radii `r` and two angles `t`
/// (radians), and by its counts, which are properties, not geometry. Its
/// sections run from angle `t[0]` to `t[1]` (`cols` of them; all the way
/// round when they are a turn apart) and from radius `r[0]` to `r[1]`
/// (`rings`); neither pair has an order, and a radius may be 0 (an inner
/// one over 0 leaves room, a switch stem's say). Changing a count moves no
/// unknown: only how many sections are drawn, and which bind points there
/// are, change. Its bind points (`PointRef.node`) are where its radial
/// borders meet its rings: computed from its unknowns, so the solver sees
/// them as it sees any point.
pub const PolarGrid = struct {
    pub const _fields = .{ .r = .{ .index_of = f64 }, .t = .{ .index_of = f64 } };
    c: Pt,
    r: [2]VarId,
    t: [2]VarId,
    cols: u32 = 1,
    rings: u32 = 1,
    /// A dial (`Dial`): this grid's borders are its ticks.
    dial: ?Dial = null,

    /// A dial, a polar grid's style (the owner, 2026-11-28: dials, the
    /// clock face first): its borders are ticks, from its outer radius
    /// `r[0]` in to `r[1]` (a large tick) or to `small` (a small one),
    /// large ones every `per + 1` borders (`per` small ticks between two
    /// large: the ratio is a property, as the counts are), so `cols` is
    /// the large count times `per + 1`. Its four radii are its rings
    /// (`rings` is 3): 0 the outer, 1 the large ticks' inner ends, 2 the
    /// small ticks', 3 where its labels sit (`label`), each an unknown,
    /// in no order.
    pub const Dial = struct {
        pub const _fields = .{ .small = .{ .index_of = f64 }, .label = .{ .index_of = f64 } };
        per: u32 = 0,
        small: VarId,
        label: VarId,
    };

    /// A dial's rings: its radii's unknowns, outer first.
    pub fn dialRadius(g: PolarGrid, j: u32) VarId {
        const d = g.dial.?;
        return switch (j) {
            0 => g.r[0],
            1 => g.r[1],
            2 => d.small,
            else => d.label,
        };
    }

    /// Whether border `i` is a large tick (every border of a grid is).
    pub fn large(g: PolarGrid, i: u32) bool {
        const d = g.dial orelse return true;
        return i % (d.per + 1) == 0;
    }

    /// A dial's large ticks (its intervals: as many as ticks all the way
    /// round, one fewer short of it).
    pub fn largeCount(g: PolarGrid) u32 {
        const d = g.dial orelse return g.cols;
        return g.cols / (d.per + 1);
    }

    /// The ring border `i` runs in to from ring 0 (a grid's: its last;
    /// a dial's tick: 1 large, 2 small).
    pub fn innerRing(g: PolarGrid, i: u32) u32 {
        if (g.dial == null) return g.rings;
        return if (g.large(i)) 1 else 2;
    }

    /// Index `k` of a run of `n`, `last` read as `n`; null when past it.
    pub fn index(k: u32, n: u32) ?u32 {
        if (k == last) return n;
        return if (k <= n) k else null;
    }

    /// Whether it has bind point (i, j).
    pub fn has(g: PolarGrid, i: u32, j: u32) bool {
        return index(i, g.cols) != null and index(j, g.rings) != null;
    }

    /// Its whole sweep (radians, signed: from t[0] to t[1]).
    pub fn sweep(g: PolarGrid, vars: []const f64) f64 {
        return vars[g.t[1]] - vars[g.t[0]];
    }

    /// Whether it goes all the way round (its last border its first).
    pub fn full(g: PolarGrid, vars: []const f64) bool {
        return @abs(@abs(g.sweep(vars)) - 2 * std.math.pi) < 1e-9;
    }

    /// Its `i`th border's angle, `j`th ring's radius (indices in range).
    pub fn angle(g: PolarGrid, vars: []const f64, i: u32) f64 {
        const f = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(@max(g.cols, 1)));
        return vars[g.t[0]] + (vars[g.t[1]] - vars[g.t[0]]) * f;
    }

    pub fn radius(g: PolarGrid, vars: []const f64, j: u32) f64 {
        if (g.dial != null) return vars[g.dialRadius(j)];
        const f = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(@max(g.rings, 1)));
        return vars[g.r[0]] + (vars[g.r[1]] - vars[g.r[0]]) * f;
    }

    /// Where bind point (i, j) is now.
    pub fn node(g: PolarGrid, vars: []const f64, i: u32, j: u32) Error!Point {
        const ii = index(i, g.cols) orelse return error.NoSuchPoint;
        const jj = index(j, g.rings) orelse return error.NoSuchPoint;
        const r = g.radius(vars, jj);
        const t = g.angle(vars, ii);
        return .{ .x = vars[g.c.x] + r * @cos(t), .y = vars[g.c.y] + r * @sin(t) };
    }

    /// Whether it has curve `p` (a ring or border within its counts; a
    /// ring at radius 0 is no curve, but is kept as an index).
    pub fn hasPart(g: PolarGrid, p: Part) bool {
        return switch (p.role) {
            .whole => false,
            .ring => index(p.k, g.rings) != null,
            .border => index(p.k, g.cols) != null,
        };
    }

    /// Its unknowns.
    pub fn unknowns(g: PolarGrid, buf: *[8]VarId) []VarId {
        buf[0..6].* = .{ g.c.x, g.c.y, g.r[0], g.r[1], g.t[0], g.t[1] };
        const d = g.dial orelse return buf[0..6];
        buf[6] = d.small;
        buf[7] = d.label;
        return buf[0..8];
    }
};

/// A tessellation, a macro object (the owner, 2026-11-28): an area of
/// the sketch filled with tiles sharing their vertices (`geom.tessellate`).
/// Held by its driving values alone: a tile's centre `c` (the pattern's
/// offset, dragged or constrained like any point), the spacing of tile
/// centres, the pattern's turn and the margin kept clear inside the area,
/// all unknowns; its tile's sides and whether only whole tiles are kept
/// are properties. The area is a closed path of the sketch's own curves
/// (`outline`: its index in `Sketch.tilings`), followed as they change.
/// Its tiles are never stored: they are worked out from these.
pub const Tessellation = struct {
    pub const _fields = .{ .spacing = .{ .index_of = f64 }, .angle = .{ .index_of = f64 }, .margin = .{ .index_of = f64 } };
    c: Pt,
    spacing: VarId,
    angle: VarId,
    margin: VarId,
    /// 3, 4 or 6.
    sides: u32 = 6,
    /// Whole tiles only (else those crossing the edge are cut to it).
    whole: bool = false,
    outline: u32 = 0,
    /// A grid fill (the owner, 2026-11-29): its tiles' corners inside the
    /// area are points (`PointRef.node`, named by `nodeRef`), drawn,
    /// bindable, and a grid's points where stamps are put.
    grid: bool = false,
    /// Kept clear between tiles, mm (`geom.tessellate.Options.gap`); not
    /// for a grid fill, whose corners are shared.
    gap: f64 = 0,

    pub fn unknowns(t: Tessellation) [5]VarId {
        return .{ t.c.x, t.c.y, t.spacing, t.angle, t.margin };
    }

    /// Lattice indices are kept unsigned in a bind point's (i, j), offset
    /// by this; `j` also holds the corner `k` (`j = (j' + bias) * 4 + k`).
    pub const node_bias: i64 = 1 << 20;

    /// The bind point (`.node`'s i and j) of corner `k` at lattice point
    /// (i, j) of the pattern (`geom.tessellate.Node`).
    pub fn nodeRef(i: i64, j: i64, k: u8) [2]u32 {
        return .{ @intCast(i + node_bias), @intCast((j + node_bias) * 4 + k) };
    }

    /// The pattern's lattice point and corner a bind point's (i, j) names.
    pub fn nodeOf(i: u32, j: u32) struct { i: i64, j: i64, k: u8 } {
        return .{ .i = @as(i64, i) - node_bias, .j = @divFloor(@as(i64, j), 4) - node_bias, .k = @intCast(j % 4) };
    }

    /// The corner's place for a spacing of 1 and no turn, from the tile
    /// centred at `c`: null when the tile has no such corner.
    pub fn nodeLocal(t: Tessellation, i: u32, j: u32) ?Point {
        const ti = topo.tessellate.tilingFor(t.sides) orelse return null;
        const n = nodeOf(i, j);
        if (n.k >= ti.vertices.len) return null;
        const fi: f64 = @floatFromInt(n.i);
        const fj: f64 = @floatFromInt(n.j);
        const v = ti.vertices[n.k];
        return .{ .x = fi * ti.u.x + fj * ti.v.x + v.x, .y = fi * ti.u.y + fj * ti.v.y + v.y };
    }

    /// Where bind point (i, j) is now (wherever the area is).
    pub fn node(t: Tessellation, vars: []const f64, i: u32, j: u32) Error!Point {
        const q = t.nodeLocal(i, j) orelse return error.NoSuchPoint;
        const sp = vars[t.spacing];
        const a = vars[t.angle];
        const c = @cos(a) * sp;
        const sn = @sin(a) * sp;
        return .{ .x = vars[t.c.x] + c * q.x - sn * q.y, .y = vars[t.c.y] + sn * q.x + c * q.y };
    }
};

/// A distance that can be held equal to another: between two points (straight,
/// or along x or y), or from a point to a straight geometry. Never
/// negative, whatever the order of its ends.
pub const Span = union(enum) {
    points: [2]PointRef,
    x: [2]PointRef,
    y: [2]PointRef,
    to_line: struct {
        pub const _fields = .{ .line = .{ .index_of = Geometry } };
        p: PointRef,
        line: GeomId,
    },
};

/// What a set (`Member`) holds alike.
pub const Relation = enum {
    /// Running the same way.
    parallel,
    /// One length, or one radius.
    equal,
    /// One angle between two straight geometries.
    angle,
    /// Each at right angles to the set's leader: such a set always has one.
    perpendicular,

    pub fn needsLeader(r: Relation) bool {
        return r == .perpendicular;
    }
};

/// What is a set's member: a geometry; the angle from one straight geometry's
/// direction to another's; or a span (a side measured to a corner that is
/// no longer its end).
pub const Who = union(enum) {
    geom: GeomId,
    angle: struct {
        pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
        a: GeomId,
        b: GeomId,
    },
    span: Span,

    pub fn names(w: Who, g: GeomId) bool {
        return switch (w) {
            .geom => |x| x == g,
            .angle => |x| x.a == g or x.b == g,
            .span => |x| spanRefers(x, g),
        };
    }

    fn asSpan(w: Who) ?Span {
        return switch (w) {
            .geom => |g| .{ .points = .{ .{ .geom = g, .role = .start }, .{ .geom = g, .role = .end } } },
            .span => |s| s,
            .angle => null,
        };
    }
};

/// One member of a set of things held alike (Mnemopyx, 2026-12-24): each
/// member is a constraint of its own, so its mark is where it was put and
/// taking it out leaves the rest alike. With no leader any of them leads:
/// all are alike to each other. With one, the others follow it and never
/// drive it ("Followers can't drive leader."; `sketch/solve.zig`).
pub const Member = struct {
    set: u32,
    rel: Relation,
    who: Who,
    leads: bool = false,

    /// What holds `m` to `head`, another of its set: an ordinary constraint.
    pub fn to(m: Member, head: Member) ?Constraint {
        const kind: @FieldType(Constraint, "kind") = switch (m.rel) {
            .parallel => .{ .parallel = .{ .a = one(head.who) orelse return null, .b = one(m.who) orelse return null } },
            .perpendicular => .{ .perpendicular = .{ .a = one(head.who) orelse return null, .b = one(m.who) orelse return null } },
            .equal => if (head.who == .geom and m.who == .geom)
                .{ .equal = .{ .a = head.who.geom, .b = m.who.geom } }
            else
                .{ .equal_distance = .{ .a = head.who.asSpan() orelse return null, .b = m.who.asSpan() orelse return null } },
            .angle => if (head.who == .angle and m.who == .angle)
                .{ .equal_angle = .{ .a = head.who.angle.a, .b = head.who.angle.b, .c = m.who.angle.a, .d = m.who.angle.b } }
            else
                return null,
        };
        return .{ .kind = kind };
    }

    fn one(w: Who) ?GeomId {
        return if (w == .geom) w.geom else null;
    }
};

/// A straight thing, or two points whose join is meant.
pub const Linear = union(enum) {
    geom: GeomId,
    points: [2]PointRef,
};

pub const Constraint = struct {
    pub const _fields = .{ .group = .{ .index_of = group_.Group } };
    kind: union(enum) {
        coincident: [2]PointRef,
        horizontal: Linear,
        vertical: Linear,
        /// On a line, segment (or its line), ray (or its line), circle or arc
        /// (or its circle).
        point_on: struct {
            pub const _fields = .{ .on = .{ .index_of = Geometry } };
            p: PointRef,
            on: GeomId,
            part: Part = .{},
        },
        fixed: struct { p: PointRef, at: Point },
        distance: struct { a: PointRef, b: PointRef, value: f64 },
        /// How far apart two points are across (along x), and up (along
        /// y). A distance is never negative and has no start or end (the
        /// owner, 2026-11-24): which of the two lies to the right (or
        /// above) is kept as it was when the constraint was made (`side`,
        /// set by `Sketch.addConstraint`), not by the value's sign.
        distance_x: struct { a: PointRef, b: PointRef, value: f64, side: f64 = 1 },
        distance_y: struct { a: PointRef, b: PointRef, value: f64, side: f64 = 1 },
        /// From a point to a straight geometry, on the side it was on when
        /// the constraint was made (`side`, set by `addConstraint`).
        line_distance: struct {
            pub const _fields = .{ .line = .{ .index_of = Geometry } };
            p: PointRef,
            line: GeomId,
            value: f64,
            side: f64 = 1,
        },
        radius: struct {
            pub const _fields = .{ .g = .{ .index_of = Geometry } };
            g: GeomId,
            value: f64,
        },
        /// A circle's or arc's diameter: twice its radius.
        diameter: struct {
            pub const _fields = .{ .g = .{ .index_of = Geometry } };
            g: GeomId,
            value: f64,
        },
        /// From `a`'s direction to `b`'s, counter-clockwise.
        angle: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
            value: f64,
        },
        /// Two straight geometries.
        parallel: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
        },
        perpendicular: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
        },
        /// A straight geometry and a circle or arc, or two circles or arcs,
        /// touching: on the side, and (for two round ones) outside or
        /// inside each other, as they were when it was made (set by
        /// `addConstraint`).
        tangent: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
            side: f64 = 1,
            internal: bool = false,
        },
        /// Two segments of one length, or two circles or arcs of one radius.
        equal: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
        },
        /// Two angles equal: from `a`'s direction to `b`'s, as from `c`'s
        /// to `d`'s (straight geometries; a polygon's corners). No value:
        /// what they come to follows from the rest (a closed polygon's
        /// interior angles sum to (n - 2)·180°).
        equal_angle: struct {
            pub const _fields = .{ .a = .{ .index_of = Geometry }, .b = .{ .index_of = Geometry }, .c = .{ .index_of = Geometry }, .d = .{ .index_of = Geometry } };
            a: GeomId,
            b: GeomId,
            c: GeomId,
            d: GeomId,
        },
        /// Two distances equal (a gutter as wide as another), or (`value`
        /// not 0) one longer than the other by `value`: `a` the longer
        /// when `side` is 1, `b` when it is -1 (never a negative value).
        /// Each a span between two points, along x or y or straight, or
        /// from a point to a straight geometry.
        equal_distance: struct { a: Span, b: Span, value: f64 = 0, side: f64 = 1 },
        /// The join from `from` to `to` at right angles to a straight
        /// geometry (`line`): an arc's radius to its end, normal to the side
        /// it joins there, which makes them tangent at that shared end
        /// without a tangency's double root (the owner's round-rect,
        /// 2026-11-28).
        normal: struct {
            pub const _fields = .{ .line = .{ .index_of = Geometry } };
            from: PointRef,
            to: PointRef,
            line: GeomId,
        },
        /// The direction from `a` to `b`, counter-clockwise from the x
        /// axis (radians): an arc's start or end angle about its centre
        /// (the owner's parameterized arcs, 2026-11-28). Held within a half
        /// turn either way, so it has one root.
        direction: struct { a: PointRef, b: PointRef, value: f64 },
        /// `p` and `q` mirrored about a straight geometry (`line`), or
        /// about a point (`point`): one of them.
        symmetric: struct {
            pub const _fields = .{ .line = .{ .index_of = Geometry } };
            p: PointRef,
            q: PointRef,
            line: ?GeomId = null,
            point: ?PointRef = null,
        },
        /// A path's length (the owner, 2026-11-30): wire `wire`'s
        /// (`Store.wires`), `value` mm; or (`per_part`) `value` its part
        /// length, so the whole is that times its count of parts.
        path_length: struct { wire: u32, value: f64, per_part: bool = false },
        /// Where two curves' ends meet (`a`, `b`: each a start or end), the
        /// angle the path turns through there, counter-clockwise from going
        /// on straight (radians): 0 a smooth join, the two leaving the
        /// joint along one tangent (the owner, 2026-12-01). Each end's
        /// direction is its curve's tangent there: along a segment, an
        /// arc's tangent, towards a Bézier's handle. Held within a half
        /// turn either way, so it has one root.
        joint_angle: struct { a: PointRef, b: PointRef, value: f64 = 0 },
        /// One of a set held alike.
        member: Member,
    },
    name: []const u8 = "",
    /// Driving: it sets the geometry. Reference (a dimension only): it
    /// reports what the geometry measures, and takes no part in solving.
    driving: bool = true,
    /// For a dimension: an expression of the sketch's parameters that sets
    /// its value (mm, or degrees for an angle) each time it is solved;
    /// empty for a plain value.
    expr: []const u8 = "",
    /// Where its dimension is drawn (a dimension only): saved with it, so
    /// it reopens where it was left.
    place: dimension.Placement = .{},
    /// The innermost group holding all the geometry it names
    /// (`group.zig`), or none: kept there by the group code.
    group: GroupId = no_group,

    /// Whether it has a value (a dimension).
    pub fn isDimension(c: Constraint) bool {
        return switch (c.kind) {
            .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter, .angle, .path_length, .joint_angle => true,
            else => false,
        };
    }
};

/// How an image in a symmetry (`Sketch.symmetries`) is made from its
/// original: reflected across an axis, if it has one, then turned about a
/// centre, if it has one. Both are geometry of the sketch, by unknowns.
pub const ImageOf = struct {
    pub const _fields = .{};
    /// The original's own coordinates to the sketch's.
    mat: geom.Affine = .identity,
    centre: ?Pt = null,
    axis: Axis = .none,
    cos: f64 = 1,
    sin: f64 = 0,
    /// Put somewhere of its own instead (a linked copy's, the sketch
    /// module's `linked.zig`).
    put: ?Put = null,

    /// Turned by `angle` (and always by `turn`) about the original's point
    /// `o`, which goes to (`x`, `y`).
    pub const Put = struct {
        pub const _fields = .{ .x = .{ .index_of = f64 }, .y = .{ .index_of = f64 }, .angle = .{ .index_of = f64 } };
        o: Pt,
        /// `o`'s own coordinates to the sketch's.
        mat: geom.Affine = .identity,
        x: VarId,
        y: VarId,
        angle: VarId,
        turn: f64 = 0,
    };

    /// Through the centre when there is one (`angle` needs one), else
    /// where it lies.
    pub const Axis = union(enum) {
        none,
        /// At this angle from the x axis (radians).
        angle: f64,
        points: [2]Pt,
        line: struct {
            pub const _fields = .{ .theta = .{ .index_of = f64 }, .rho = .{ .index_of = f64 } };
            theta: VarId,
            rho: VarId,
        },
        ray: struct {
            pub const _fields = .{ .angle = .{ .index_of = f64 } };
            o: Pt,
            angle: VarId,
        },
    };
};

/// A var that follows others (an image's): not an unknown of a solve, but
/// worked out from its original's wherever it is read (`Local.get`), so
/// whatever holds an image holds its original.
pub const Follow = struct {
    /// Which `ImageOf`, or (`joint_x`, `joint_y`, `grown`) which `Joint`.
    by: u32,
    /// The original's point, or (`.radius`) its radius in `x`.
    src: Pt,
    what: enum { x, y, radius, joint_x, joint_y, grown },
};

/// Where two curves of an offset meet, or one of them ends
/// (`Sketch.offsets`): `d` to the left of the originals, as they are run.
pub const Joint = struct {
    pub const _fields = .{ .d = .{ .index_of = f64 } };
    d: VarId,
    /// How many times that: a second parallel is twice as far, and so on.
    times: f64 = 1,
    /// The curve run up to it, and the one run on from it.
    in: ?Side = null,
    out: ?Side = null,
    /// The curves go on into each other there, neither cutting the other.
    smooth: bool = false,

    pub const Side = struct {
        pub const _fields = .{};
        /// The original's own coordinates to the sketch's.
        mat: geom.Affine = .identity,
        of: union(enum) {
            /// A line's ends, in the order run.
            line: [2]Pt,
            /// An arc's centre and its end there; `turn` 1 run
            /// counter-clockwise, -1 the other way.
            arc: struct {
                pub const _fields = .{};
                c: Pt,
                p: Pt,
                turn: f64,
            },
        },
    };
};

/// Geometry over unknowns, as a solve sees it: the values, which are fixed,
/// and the geometry referring to them.
pub const Store = struct {
    vars: []const f64,
    fixed: []const bool,
    geometry: []const Geometry,
    /// Its groups, for their transforms (`group.Group.mat`), when any
    /// has one; empty when none does.
    groups: []const group_.Group = &.{},
    /// Its paths (`Wire`), for constraints on their lengths.
    wires: []const Wire = &.{},
    /// Per var: what it follows, if anything (shorter than `vars`, or
    /// empty: the rest follow nothing), by `images`.
    follow: []const ?Follow = &.{},
    images: []const ImageOf = &.{},
    joints: []const Joint = &.{},

    /// Whether var `id` follows others (an image's).
    pub fn follows(s: Store, id: VarId) bool {
        return id < s.follow.len and s.follow[id] != null;
    }

    /// Group `id`'s members' own coordinates to the sketch's.
    pub fn gmat(s: Store, id: GroupId) geom.Affine {
        if (s.groups.len == 0 or id == no_group or id >= s.groups.len) return .identity;
        return s.groups[id].mat;
    }

    /// Geometry `g`'s own coordinates to the sketch's.
    pub fn geomMat(s: Store, g: GeomId) geom.Affine {
        if (s.groups.len == 0 or g >= s.geometry.len) return .identity;
        return s.gmat(s.geometry[g].group);
    }

    /// The unknowns of point `r`.
    pub fn pointOf(s: Store, r: PointRef) Error!Pt {
        if (r.geom >= s.geometry.len or s.geometry[r.geom].removed) return error.NoSuchGeometry;
        return switch (s.geometry[r.geom].kind) {
            .point => |p| if (r.role == .point) p else error.NoSuchPoint,
            // No unknowns of its own: see `point` and `Local.ref`.
            .affine => error.NoSuchPoint,
            .segment => |sg| switch (r.role) {
                .start => sg.a,
                .end => sg.b,
                else => error.NoSuchPoint,
            },
            .circle => |c| if (r.role == .centre) c.c else error.NoSuchPoint,
            .arc => |a| switch (r.role) {
                .start => a.a,
                .end => a.b,
                .centre => a.c,
                .through => a.through orelse error.NoSuchPoint,
                else => error.NoSuchPoint,
            },
            .ellipse => |e| switch (r.role) {
                .centre => e.c,
                .major => e.major,
                .minor => e.minor,
                .start => if (e.ends) |en| en[0] else error.NoSuchPoint,
                .end => if (e.ends) |en| en[1] else error.NoSuchPoint,
                else => error.NoSuchPoint,
            },
            .bezier => |bz| switch (r.role) {
                .start => bz.a,
                .control1 => bz.c1,
                .control2 => bz.c2,
                .end => bz.b,
                else => error.NoSuchPoint,
            },
            .ray => |ry| if (r.role == .origin) ry.o else error.NoSuchPoint,
            .line => error.NoSuchPoint,
            // Its bind points have no unknowns of their own: see `point`.
            .polar_grid => |pg| if (r.role == .centre) pg.c else error.NoSuchPoint,
            .tessellation => |t| if (r.role == .centre) t.c else error.NoSuchPoint,
        };
    }

    /// Where point `r` is now, in the sketch (its group's transform
    /// applied).
    pub fn point(s: Store, r: PointRef) Error!Point {
        const q = try s.localPoint(r);
        if (s.groups.len == 0) return q;
        return s.geomMat(r.geom).apply(q);
    }

    /// Where point `r` is now in its own coordinates (before its group's
    /// transform).
    pub fn localPoint(s: Store, r: PointRef) Error!Point {
        if (r.geom < s.geometry.len and !s.geometry[r.geom].removed) switch (s.geometry[r.geom].kind) {
            .affine => |af| return if (r.role == .point) .{ .x = af.x.at(s.vars), .y = af.y.at(s.vars) } else error.NoSuchPoint,
            .polar_grid => |pg| if (r.role == .node) return pg.node(s.vars, r.i, r.j),
            .tessellation => |t| if (r.role == .node) return t.node(s.vars, r.i, r.j),
            else => {},
        };
        const p = try s.pointOf(r);
        return .{ .x = s.vars[p.x], .y = s.vars[p.y] };
    }

    /// Whether `c` names a bind point its macro no longer has (its count
    /// was lowered): it is kept, flagged, and left out of solving.
    pub fn abandoned(s: Store, c: Constraint) bool {
        // A path that is gone, or has a curve gone.
        if (c.kind == .path_length) {
            const w = s.wire(c.kind.path_length.wire) orelse return true;
            for (w.pieces.items) |p| {
                if (p.geom >= s.geometry.len or s.geometry[p.geom].removed) return true;
                for ([_]?PointRef{ p.from, p.to }) |r| if (r) |q| if (q.geom >= s.geometry.len or s.geometry[q.geom].removed) return true;
            }
            return w.pieces.items.len == 0;
        }
        var buf: [4]Ref = undefined;
        for (refs(c, &buf)) |r| switch (r) {
            .point => |p| if (p.role == .node) {
                if (p.geom >= s.geometry.len or s.geometry[p.geom].removed) return true;
                switch (s.geometry[p.geom].kind) {
                    .polar_grid => |pg| if (!pg.has(p.i, p.j)) return true,
                    // Its lattice runs on past the area: a corner is
                    // always somewhere (outside the area, a problem the
                    // sketch reports, not the solver).
                    .tessellation => |t| if (t.nodeLocal(p.i, p.j) == null) return true,
                    else => return true,
                }
            },
            .geom => {},
        };
        // A curve of a macro its counts no longer have.
        if (c.kind == .point_on and !c.kind.point_on.part.isWhole()) {
            const po = c.kind.point_on;
            if (po.on >= s.geometry.len or s.geometry[po.on].removed) return true;
            switch (s.geometry[po.on].kind) {
                .polar_grid => |pg| if (!pg.hasPart(po.part)) return true,
                else => return true,
            }
        }
        return false;
    }

    /// Wire `i`, if it is there.
    pub fn wire(s: Store, i: u32) ?Wire {
        if (i >= s.wires.len or s.wires[i].removed) return null;
        return s.wires[i];
    }

    /// The length of wire `w`'s path now, mm.
    pub fn pathLength(s: Store, w: Wire) Error!f64 {
        var sum: f64 = 0;
        for (w.pieces.items) |p| {
            var l: Local = .{ .s = s };
            sum += (try l.pieceLength(p)).v;
        }
        return sum;
    }

    /// A path-length constraint's row: its pieces' lengths summed (each
    /// a dual over its own unknowns), less what it is held to.
    fn pathLengthRow(s: Store, c: Constraint, ci: u32, out: *solve.Rows) !void {
        const pl = c.kind.path_length;
        const w = s.wire(pl.wire) orelse return;
        const want = if (pl.per_part) pl.value * @as(f64, @floatFromInt(@max(w.count, 1))) else pl.value;
        for (w.pieces.items, 0..) |p, k| {
            var l: Local = .{ .s = s };
            var d = try l.pieceLength(p);
            if (k == 0) {
                d = d.sub(D.c(want));
                try out.add(.{ .index = ci }, d, l.used());
            } else try out.addToLast(d, l.used());
        }
    }

    /// The rows a solve takes (`solve.Rows`): each arc's own equation
    /// (internal), then each driving constraint's residuals, owned by its
    /// index in `constraints`.
    pub fn rows(s: Store, constraints: []const Constraint, out: *solve.Rows) !void {
        for (s.geometry, 0..) |g, gi| if (!g.removed) switch (g.kind) {
            // An image's shape is its original's: nothing of its own.
            .arc => |ar| if (!s.follows(ar.a.x)) {
                var l: Local = .{ .s = s };
                const d = l.arcResidual(ar);
                try out.add(.{ .kind = solve.Owner.internal, .index = @intCast(gi) }, d, l.used());
                // A three-point arc's third point on it.
                if (ar.through) |m| {
                    var lm: Local = .{ .s = s };
                    const cc = lm.p(ar.c);
                    const dm = lm.p(m).sub(cc).len().sub(lm.p(ar.a).sub(cc).len());
                    try out.add(.{ .kind = solve.Owner.internal, .index = @intCast(gi) }, dm, lm.used());
                }
            },
            .ellipse => |e| if (!s.follows(e.c.x)) {
                // Its axes at right angles; an arc's ends on it.
                {
                    var l: Local = .{ .s = s };
                    const cc = l.p(e.c);
                    const u = l.p(e.major).sub(cc);
                    const v = l.p(e.minor).sub(cc);
                    // The cosine of the angle between them: free of scale.
                    const d = u.dot(v).div(u.len().mul(v.len()));
                    try out.add(.{ .kind = solve.Owner.internal, .index = @intCast(gi) }, d, l.used());
                }
                if (e.ends) |en| for (en) |q| {
                    var l: Local = .{ .s = s };
                    const d = l.onEllipse(l.p(q), e);
                    try out.add(.{ .kind = solve.Owner.internal, .index = @intCast(gi) }, d, l.used());
                };
            },
            else => {},
        };
        // Each set's head: its leader, else its first member; the others
        // are held to it.
        var heads: std.AutoHashMapUnmanaged(u32, u32) = .empty;
        for (constraints, 0..) |c, ci| if (c.kind == .member and c.driving) {
            const e = try heads.getOrPut(out.a, c.kind.member.set);
            if (!e.found_existing or c.kind.member.leads) e.value_ptr.* = @intCast(ci);
        };
        for (constraints, 0..) |c_in, ci| {
            var c = c_in;
            if (c.driving and c.kind == .member) {
                const h = heads.get(c.kind.member.set).?;
                if (h == ci) continue;
                c = c_in.kind.member.to(constraints[h].kind.member) orelse continue;
            }
            // A reference dimension only reports; one on a bind point a
            // count took away holds nothing until it is back (a problem
            // to fix: `abandoned`).
            if (!c.driving or s.abandoned(c)) continue;
            if (c.kind == .path_length) {
                try s.pathLengthRow(c, @intCast(ci), out);
                continue;
            }
            var l: Local = .{ .s = s };
            var res: [2]D = undefined;
            // One a transform makes meaningless (a radius across a skew):
            // left out, and flagged by the sketch.
            const k = l.residuals(c, &res) catch |e| switch (e) {
                error.NotSimilar => continue,
                else => return e,
            };
            for (res[0..k]) |d| try out.add(.{ .index = @intCast(ci) }, d, l.used());
        }
    }
};

/// Something a constraint names: a point of a geometry, or a geometry as a
/// whole (a curve, a line).
pub const Ref = union(enum) {
    point: PointRef,
    geom: GeomId,
};

/// The primitives constraint `c` names, in its own order (at most 4), into
/// `buf`: what Properties lists for it.
pub fn refs(c: Constraint, buf: *[4]Ref) []const Ref {
    var n: usize = 0;
    const add = struct {
        fn f(b: *[4]Ref, k: *usize, r: Ref) void {
            if (k.* < b.len) {
                b[k.*] = r;
                k.* += 1;
            }
        }
    }.f;
    switch (c.kind) {
        .coincident => |ps| {
            add(buf, &n, .{ .point = ps[0] });
            add(buf, &n, .{ .point = ps[1] });
        },
        .horizontal, .vertical => |l| switch (l) {
            .geom => |g| add(buf, &n, .{ .geom = g }),
            .points => |ps| {
                add(buf, &n, .{ .point = ps[0] });
                add(buf, &n, .{ .point = ps[1] });
            },
        },
        .point_on => |po| {
            add(buf, &n, .{ .point = po.p });
            add(buf, &n, .{ .geom = po.on });
        },
        .fixed => |f| add(buf, &n, .{ .point = f.p }),
        inline .distance, .distance_x, .distance_y => |d| {
            add(buf, &n, .{ .point = d.a });
            add(buf, &n, .{ .point = d.b });
        },
        .line_distance => |d| {
            add(buf, &n, .{ .point = d.p });
            add(buf, &n, .{ .geom = d.line });
        },
        inline .radius, .diameter => |r| add(buf, &n, .{ .geom = r.g }),
        inline .angle, .parallel, .perpendicular, .tangent, .equal => |an| {
            add(buf, &n, .{ .geom = an.a });
            add(buf, &n, .{ .geom = an.b });
        },
        .member => |mb| switch (mb.who) {
            .geom => |g| add(buf, &n, .{ .geom = g }),
            .angle => |an| {
                add(buf, &n, .{ .geom = an.a });
                add(buf, &n, .{ .geom = an.b });
            },
            .span => |sp| switch (sp) {
                inline .points, .x, .y => |ps| for (ps) |p| add(buf, &n, .{ .point = p }),
                .to_line => |t| {
                    add(buf, &n, .{ .point = t.p });
                    add(buf, &n, .{ .geom = t.line });
                },
            },
        },
        .equal_angle => |e| for ([_]GeomId{ e.a, e.b, e.c, e.d }) |g| add(buf, &n, .{ .geom = g }),
        .equal_distance => |e| for ([2]Span{ e.a, e.b }) |sp| switch (sp) {
            .points, .x, .y => |ps| {
                add(buf, &n, .{ .point = ps[0] });
                add(buf, &n, .{ .point = ps[1] });
            },
            .to_line => |t| {
                add(buf, &n, .{ .point = t.p });
                add(buf, &n, .{ .geom = t.line });
            },
        },
        .direction => |d| {
            add(buf, &n, .{ .point = d.a });
            add(buf, &n, .{ .point = d.b });
        },
        .joint_angle => |j| {
            add(buf, &n, .{ .point = j.a });
            add(buf, &n, .{ .point = j.b });
            add(buf, &n, .{ .geom = j.a.geom });
            add(buf, &n, .{ .geom = j.b.geom });
        },
        .normal => |nm| {
            add(buf, &n, .{ .point = nm.from });
            add(buf, &n, .{ .point = nm.to });
            add(buf, &n, .{ .geom = nm.line });
        },
        .symmetric => |sy| {
            add(buf, &n, .{ .point = sy.p });
            add(buf, &n, .{ .point = sy.q });
            if (sy.line) |l| add(buf, &n, .{ .geom = l });
            if (sy.point) |q| add(buf, &n, .{ .point = q });
        },
        // Its path's curves are the wire's (`Store.wires`), not its own.
        .path_length => {},
    }
    return buf[0..n];
}

/// Puts `map(g)` for every geometry `c` names (`map` returns null for
/// geometry that has no counterpart: then `c` is left part-changed and
/// false is returned).
pub fn mapGeoms(c: *Constraint, ctx: anytype, comptime map: fn (@TypeOf(ctx), GeomId) ?GeomId) bool {
    const M = struct {
        fn g(x: *GeomId, cx: @TypeOf(ctx)) bool {
            x.* = map(cx, x.*) orelse return false;
            return true;
        }
        fn p(x: *PointRef, cx: @TypeOf(ctx)) bool {
            return g(&x.geom, cx);
        }
        fn lin(l: *Linear, cx: @TypeOf(ctx)) bool {
            return switch (l.*) {
                .geom => |*x| g(x, cx),
                .points => |*ps| p(&ps[0], cx) and p(&ps[1], cx),
            };
        }
        fn span(sp: *Span, cx: @TypeOf(ctx)) bool {
            return switch (sp.*) {
                inline .points, .x, .y => |*ps| p(&ps[0], cx) and p(&ps[1], cx),
                .to_line => |*t| p(&t.p, cx) and g(&t.line, cx),
            };
        }
    };
    return switch (c.kind) {
        .coincident => |*ps| M.p(&ps[0], ctx) and M.p(&ps[1], ctx),
        .horizontal, .vertical => |*l| M.lin(l, ctx),
        .point_on => |*po| M.p(&po.p, ctx) and M.g(&po.on, ctx),
        .fixed => |*f| M.p(&f.p, ctx),
        inline .distance, .distance_x, .distance_y => |*d| M.p(&d.a, ctx) and M.p(&d.b, ctx),
        .line_distance => |*d| M.p(&d.p, ctx) and M.g(&d.line, ctx),
        inline .radius, .diameter => |*r| M.g(&r.g, ctx),
        .member => |*mb| switch (mb.who) {
            .geom => |*g| M.g(g, ctx),
            .angle => |*an| M.g(&an.a, ctx) and M.g(&an.b, ctx),
            .span => |*sp| M.span(sp, ctx),
        },
        inline .angle, .parallel, .perpendicular, .tangent, .equal => |*an| M.g(&an.a, ctx) and M.g(&an.b, ctx),
        .equal_angle => |*e| M.g(&e.a, ctx) and M.g(&e.b, ctx) and M.g(&e.c, ctx) and M.g(&e.d, ctx),
        .equal_distance => |*e| M.span(&e.a, ctx) and M.span(&e.b, ctx),
        .direction => |*d| M.p(&d.a, ctx) and M.p(&d.b, ctx),
        .joint_angle => |*j| M.p(&j.a, ctx) and M.p(&j.b, ctx),
        .normal => |*nm| M.p(&nm.from, ctx) and M.p(&nm.to, ctx) and M.g(&nm.line, ctx),
        .symmetric => |*sy| M.p(&sy.p, ctx) and M.p(&sy.q, ctx) and
            (if (sy.line) |*l| M.g(l, ctx) else true) and
            (if (sy.point) |*q| M.p(q, ctx) else true),
        // Its wire's pieces are mapped with the wire.
        .path_length => true,
    };
}

/// Every point constraint `c` names, by pointer (at most 8), into `buf`:
/// for rewriting them in place (a macro's bind points renumbered).
pub fn pointRefs(c: *Constraint, buf: *[8]*PointRef) []*PointRef {
    var n: usize = 0;
    const P = struct {
        fn add(b: *[8]*PointRef, k: *usize, r: *PointRef) void {
            if (k.* < b.len) {
                b[k.*] = r;
                k.* += 1;
            }
        }
        fn lin(b: *[8]*PointRef, k: *usize, l: *Linear) void {
            switch (l.*) {
                .geom => {},
                .points => |*ps| {
                    add(b, k, &ps[0]);
                    add(b, k, &ps[1]);
                },
            }
        }
        fn span(b: *[8]*PointRef, k: *usize, sp: *Span) void {
            switch (sp.*) {
                inline .points, .x, .y => |*ps| {
                    add(b, k, &ps[0]);
                    add(b, k, &ps[1]);
                },
                .to_line => |*t| add(b, k, &t.p),
            }
        }
    };
    switch (c.kind) {
        .coincident => |*ps| {
            P.add(buf, &n, &ps[0]);
            P.add(buf, &n, &ps[1]);
        },
        .horizontal, .vertical => |*l| P.lin(buf, &n, l),
        .point_on => |*po| P.add(buf, &n, &po.p),
        .fixed => |*f| P.add(buf, &n, &f.p),
        inline .distance, .distance_x, .distance_y => |*d| {
            P.add(buf, &n, &d.a);
            P.add(buf, &n, &d.b);
        },
        .line_distance => |*d| P.add(buf, &n, &d.p),
        .member => |*mb| if (mb.who == .span) P.span(buf, &n, &mb.who.span),
        .radius, .diameter, .angle, .parallel, .perpendicular, .tangent, .equal, .equal_angle => {},
        .equal_distance => |*e| {
            P.span(buf, &n, &e.a);
            P.span(buf, &n, &e.b);
        },
        .direction => |*d| {
            P.add(buf, &n, &d.a);
            P.add(buf, &n, &d.b);
        },
        .joint_angle => |*j| {
            P.add(buf, &n, &j.a);
            P.add(buf, &n, &j.b);
        },
        .normal => |*nm| {
            P.add(buf, &n, &nm.from);
            P.add(buf, &n, &nm.to);
        },
        .symmetric => |*sy| {
            P.add(buf, &n, &sy.p);
            P.add(buf, &n, &sy.q);
            if (sy.point) |*q| P.add(buf, &n, q);
        },
        .path_length => {},
    }
    return buf[0..n];
}

/// Whether constraint `c` is measured against the sketch's own axes:
/// level, upright, held at a place, a distance along x or y, a direction
/// from the x axis. Such a constraint relates what it names to the frame
/// outside every group (the owner, 2026-11-30: a polygon's side made
/// horizontal turns the polygon), so it is never an object's own and is
/// evaluated in the sketch's frame (`Groups.userHome`).
pub fn axisBound(c: Constraint) bool {
    return switch (c.kind) {
        .horizontal, .vertical, .fixed, .distance_x, .distance_y, .direction => true,
        .equal_distance => |e| spanAxis(e.a) or spanAxis(e.b),
        else => false,
    };
}

fn spanAxis(sp: Span) bool {
    return switch (sp) {
        .x, .y => true,
        else => false,
    };
}

/// Whether constraint `c` refers to geometry `g`.
pub fn refersTo(c: Constraint, g: GeomId) bool {
    const lin = struct {
        fn f(l: Linear, gg: GeomId) bool {
            return switch (l) {
                .geom => |x| x == gg,
                .points => |ps| ps[0].geom == gg or ps[1].geom == gg,
            };
        }
    }.f;
    return switch (c.kind) {
        .coincident => |ps| ps[0].geom == g or ps[1].geom == g,
        .horizontal, .vertical => |l| lin(l, g),
        .point_on => |po| po.p.geom == g or po.on == g,
        .fixed => |f| f.p.geom == g,
        inline .distance, .distance_x, .distance_y => |d| d.a.geom == g or d.b.geom == g,
        .line_distance => |d| d.p.geom == g or d.line == g,
        inline .radius, .diameter => |r| r.g == g,
        .member => |mb| mb.who.names(g),
        inline .angle, .parallel, .perpendicular, .tangent, .equal => |an| an.a == g or an.b == g,
        .equal_angle => |e| e.a == g or e.b == g or e.c == g or e.d == g,
        .equal_distance => |e| spanRefers(e.a, g) or spanRefers(e.b, g),
        .direction => |d| d.a.geom == g or d.b.geom == g,
        .joint_angle => |j| j.a.geom == g or j.b.geom == g,
        .normal => |nm| nm.from.geom == g or nm.to.geom == g or nm.line == g,
        .symmetric => |sy| sy.p.geom == g or sy.q.geom == g or (sy.line != null and sy.line.? == g) or (sy.point != null and sy.point.?.geom == g),
        .path_length => false,
    };
}

/// Panels of Gauss–Legendre nodes a curve's length is integrated over
/// (fixed, so the sum's derivatives are exact for it): 16 × 8 nodes,
/// near 1e-12 of the length on a smooth curve.
const quad_panels: f64 = 16;
const gl_x = [8]f64{ -0.9602898564975363, -0.7966664774136267, -0.5255324099163290, -0.1834346424956498, 0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975363 };
const gl_w = [8]f64{ 0.1012285362903763, 0.2223810344533745, 0.3137066458778873, 0.3626837833783620, 0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763 };

/// The turn counter-clockwise from `a`'s direction to `b`'s, in (0, 2π]
/// (none at all: a whole turn).
fn turnCcw(a: V, b: V) D {
    var t = D.atan2(a.cross(b), a.dot(b));
    if (t.v <= 1e-12) t = t.add(D.c(2 * std.math.pi));
    return t;
}

/// Where `d` (from an ellipse's centre) is round it, as the angle φ of
/// c + u cos φ + v sin φ (u, v its semi-axes, at right angles).
fn ellipseAngle(d: V, u: V, v: V) D {
    return D.atan2(d.dot(v).div(v.dot(v)), d.dot(u).div(u.dot(u)));
}

/// A length whatever the order of its ends.
fn absD(d: D) D {
    return if (d.v < 0) d.scale(-1) else d;
}

fn spanRefers(sp: Span, g: GeomId) bool {
    return switch (sp) {
        .points, .x, .y => |ps| ps[0].geom == g or ps[1].geom == g,
        .to_line => |t| t.p.geom == g or t.line == g,
    };
}

/// One constraint's residuals as duals over its own unknowns (at most
/// `dual.n` of them), for its exact Jacobian row.
pub const Local = struct {
    pub const _fields = .{ .map_var = .{ .index_of = f64 }, .scale_var = .{ .index_of = f64 }, .geo_id = .{ .index_of = Geometry } };
    s: Store,
    ids: [dual.n]VarId = undefined,
    count: usize = 0,
    /// While a constraint across transformed groups is evaluated: its
    /// points' x unknowns, each with the matrix from its own coordinates
    /// to the frame the constraint is evaluated in, and radii with their
    /// scale (`setFrame`).
    nmap: usize = 0,
    map_var: [24]VarId = undefined,
    map_m: [24]geom.Affine = undefined,
    nscale: usize = 0,
    scale_var: [4]VarId = undefined,
    scale_k: [4]f64 = undefined,
    /// Geometry whose bind points `ref` maps itself (no unknowns of its
    /// own), with their matrices.
    ngeo: usize = 0,
    geo_id: [4]GeomId = undefined,
    geo_m: [4]geom.Affine = undefined,

    /// Var `id` as a dual: seeded when it is an unknown, constant when fixed.
    pub fn get(l: *Local, id: VarId) D {
        if (l.s.follows(id)) return l.followed(l.s.follow[id].?);
        const v = l.s.vars[id];
        if (l.s.fixed[id]) return D.c(v);
        for (l.ids[0..l.count], 0..) |x, i| if (x == id) return D.seed(v, i);
        // More than a row has room for (images of images of images): taken
        // as it is for this step.
        if (l.count == dual.n) return D.c(v);
        l.ids[l.count] = id;
        l.count += 1;
        return D.seed(v, l.count - 1);
    }

    /// What a var that follows others is now (`Follow`).
    fn followed(l: *Local, f: Follow) D {
        switch (f.what) {
            .joint_x => return l.joint(l.s.joints[f.by]).x,
            .joint_y => return l.joint(l.s.joints[f.by]).y,
            .grown => {
                // A circle, run counter-clockwise: its left is inside.
                const j = l.s.joints[f.by];
                const m = if (j.in) |x| x.mat else geom.Affine.identity;
                return l.get(f.src.x).scale(@sqrt(@abs(m.a * m.d - m.b * m.c))).sub(l.get(j.d).scale(j.times));
            },
            else => {},
        }
        const im = l.s.images[f.by];
        const m = im.mat;
        if (f.what == .radius) return l.get(f.src.x).scale(@sqrt(@abs(m.a * m.d - m.b * m.c)));
        const src: V = .{ .x = l.get(f.src.x), .y = l.get(f.src.y) };
        var q = if (isIdentity(m)) src else mapV(m, src);
        if (im.put) |u| {
            const own: V = .{ .x = l.get(u.o.x), .y = l.get(u.o.y) };
            const d = q.sub(if (isIdentity(u.mat)) own else mapV(u.mat, own));
            const t = l.get(u.angle).add(D.c(u.turn));
            return if (f.what == .x)
                l.get(u.x).add(d.x.mul(t.cos())).sub(d.y.mul(t.sin()))
            else
                l.get(u.y).add(d.x.mul(t.sin())).add(d.y.mul(t.cos()));
        }
        const c: ?V = if (im.centre) |cp| .{ .x = l.get(cp.x), .y = l.get(cp.y) } else null;
        // Across the axis: back by twice how far it is off it.
        const N = struct { n: V, d: D };
        const across: ?N = switch (im.axis) {
            .none => null,
            .angle => |t| blk: {
                const n: V = .{ .x = D.c(-@sin(t)), .y = D.c(@cos(t)) };
                break :blk .{ .n = n, .d = q.sub(c orelse break :blk null).dot(n) };
            },
            .points => |ps| blk: {
                const a: V = .{ .x = l.get(ps[0].x), .y = l.get(ps[0].y) };
                const b: V = .{ .x = l.get(ps[1].x), .y = l.get(ps[1].y) };
                const u = b.sub(a);
                const len = u.len();
                if (!(len.v > 0)) break :blk null;
                const n: V = .{ .x = D.c(0).sub(u.y).div(len), .y = u.x.div(len) };
                break :blk .{ .n = n, .d = q.sub(c orelse a).dot(n) };
            },
            .line => |ln| blk: {
                const th = l.get(ln.theta);
                const n: V = .{ .x = th.cos(), .y = th.sin() };
                break :blk .{ .n = n, .d = if (c) |cc| q.sub(cc).dot(n) else q.dot(n).sub(l.get(ln.rho)) };
            },
            .ray => |ry| blk: {
                const t = l.get(ry.angle);
                const n: V = .{ .x = D.c(0).sub(t.sin()), .y = t.cos() };
                const o: V = .{ .x = l.get(ry.o.x), .y = l.get(ry.o.y) };
                break :blk .{ .n = n, .d = q.sub(c orelse o).dot(n) };
            },
        };
        if (across) |x| {
            const k = x.d.scale(2);
            q = .{ .x = q.x.sub(x.n.x.mul(k)), .y = q.y.sub(x.n.y.mul(k)) };
        }
        if (c) |cc| {
            const r = q.sub(cc);
            q = .{ .x = cc.x.add(r.x.scale(im.cos)).sub(r.y.scale(im.sin)), .y = cc.y.add(r.x.scale(im.sin)).add(r.y.scale(im.cos)) };
        }
        return if (f.what == .x) q.x else q.y;
    }

    /// The vars this row's duals are over.
    pub fn used(l: *const Local) []const VarId {
        return l.ids[0..l.count];
    }

    pub fn p(l: *Local, q: Pt) V {
        const v: V = .{ .x = l.get(q.x), .y = l.get(q.y) };
        for (l.map_var[0..l.nmap], l.map_m[0..l.nmap]) |x, m| if (x == q.x) return mapV(m, v);
        return v;
    }

    /// The offset's joint `j`: where the parallels to the two curves that
    /// meet there cross; at an end, or where they run on smoothly, straight
    /// off it.
    fn joint(l: *Local, j: Joint) V {
        const R = struct {
            p: V,
            /// The way it runs there, and its left.
            t: V,
            n: V,
            /// An arc's centre, and its radius offset.
            c: ?V = null,
            r: D = D.c(0),

            fn on(l2: *Local, x: Joint.Side, end: usize, d: D) @This() {
                const V2 = struct {
                    fn at(l3: *Local, m: geom.Affine, q: Pt) V {
                        const v: V = .{ .x = l3.get(q.x), .y = l3.get(q.y) };
                        return if (isIdentity(m)) v else mapV(m, v);
                    }
                };
                switch (x.of) {
                    .line => |ps| {
                        const a = V2.at(l2, x.mat, ps[0]);
                        const b = V2.at(l2, x.mat, ps[1]);
                        const t = b.sub(a).unit();
                        return .{ .p = if (end == 1) b else a, .t = t, .n = .{ .x = D.c(0).sub(t.y), .y = t.x } };
                    },
                    .arc => |q| {
                        const c = V2.at(l2, x.mat, q.c);
                        const e = V2.at(l2, x.mat, q.p);
                        const o = e.sub(c);
                        const r = o.len();
                        const u: V = .{ .x = o.x.div(r).scale(q.turn), .y = o.y.div(r).scale(q.turn) };
                        return .{ .p = e, .t = .{ .x = D.c(0).sub(u.y), .y = u.x }, .n = .{ .x = D.c(0).sub(u.x), .y = D.c(0).sub(u.y) }, .c = c, .r = r.sub(d.scale(q.turn)) };
                    },
                }
            }
        };
        const M = struct {
            fn along(o: V, u: V, k: D) V {
                return .{ .x = o.x.add(u.x.mul(k)), .y = o.y.add(u.y.mul(k)) };
            }
            /// The nearer of `m ± u·√h2` to `q`; `m` when they miss.
            fn nearer(m: V, u: V, h2: D, q: V) V {
                if (!(h2.v > 1e-18)) return m;
                const h = h2.sqrt();
                const side = (q.x.v - m.x.v) * u.x.v + (q.y.v - m.y.v) * u.y.v;
                return along(m, u, if (side < 0) h.scale(-1) else h);
            }
        };
        const d = l.get(j.d).scale(j.times);
        const in: ?R = if (j.in) |x| R.on(l, x, 1, d) else null;
        const out: ?R = if (j.out) |x| R.on(l, x, 0, d) else null;
        const a = in orelse {
            const b = out.?;
            return M.along(b.p, b.n, d);
        };
        const b = out orelse return M.along(a.p, a.n, d);
        const k = a.n.dot(b.n).add(D.c(1));
        if (!(k.v > 1e-9)) return M.along(a.p, a.n, d);
        const dk = d.div(k);
        const q = M.along(M.along(a.p, a.n, dk), b.n, dk);
        if (j.smooth or (a.c == null and b.c == null)) return q;
        if (a.c != null and b.c != null) {
            const w = b.c.?.sub(a.c.?);
            const far = w.len();
            if (!(far.v > 1e-12)) return q;
            const u = w.unit();
            const e = a.r.mul(a.r).sub(b.r.mul(b.r)).add(far.mul(far)).div(far.scale(2));
            return M.nearer(M.along(a.c.?, u, e), .{ .x = D.c(0).sub(u.y), .y = u.x }, a.r.mul(a.r).sub(e.mul(e)), q);
        }
        const ln = if (a.c == null) a else b;
        const ar = if (a.c == null) b else a;
        const o = M.along(ln.p, ln.n, d);
        const w = ar.c.?.sub(o);
        const e = w.dot(ln.t);
        const off = w.dot(ln.n);
        return M.nearer(M.along(o, ln.t, e), ln.t, ar.r.mul(ar.r).sub(off.mul(off)), q);
    }

    fn mapV(m: geom.Affine, v: V) V {
        return .{
            .x = v.x.scale(m.a).add(v.y.scale(m.c)).add(D.c(m.e)),
            .y = v.x.scale(m.b).add(v.y.scale(m.d)).add(D.c(m.f)),
        };
    }

    /// A radius var as seen in the constraint's frame (scaled by a
    /// similarity's factor).
    fn radius(l: *Local, id: VarId) D {
        const d = l.get(id);
        for (l.scale_var[0..l.nscale], l.scale_k[0..l.nscale]) |x, k| if (x == id) return d.scale(k);
        return d;
    }

    fn similar(m: geom.Affine) bool {
        // Columns of one length, at right angles.
        const la = m.a * m.a + m.b * m.b;
        const lc = m.c * m.c + m.d * m.d;
        return @abs(la - lc) <= 1e-12 * @max(la, 1) and @abs(m.a * m.c + m.b * m.d) <= 1e-12 * @max(la, 1);
    }

    fn isIdentity(m: geom.Affine) bool {
        return m.a == 1 and m.b == 0 and m.c == 0 and m.d == 1 and m.e == 0 and m.f == 0;
    }

    /// Sets up the frame constraint `c` is evaluated in, when it names
    /// geometry in transformed groups (the owner, 2026-11-29: a group's
    /// own constraints act before its transform, one across to the
    /// outside after it). Its frame is its own group's, where every
    /// geometry it names is mapped to; but a curve under a skew or an
    /// uneven scale is no longer a circle there, so a constraint that
    /// survives any affine map (coincidence, incidence, tangency,
    /// parallels) is then evaluated in that curve's own frame instead, and
    /// one that does not (a radius, a distance to it) is NotSimilar.
    pub fn setFrame(l: *Local, c: Constraint) Error!void {
        l.nmap = 0;
        l.nscale = 0;
        l.ngeo = 0;
        if (l.s.groups.len == 0) return;
        var buf: [4]Ref = undefined;
        const rs = refs(c, &buf);
        const mc = l.s.gmat(c.group);
        var frame = mc;
        var round_group: ?GroupId = null;
        const inv_c = mc.inverse() orelse return error.NotSimilar;
        for (rs) |r| switch (r) {
            .geom => |g| {
                if (g >= l.s.geometry.len) continue;
                const gg = l.s.geometry[g];
                const t = l.s.gmat(gg.group).then(inv_c);
                if (isIdentity(t) or similar(t)) continue;
                switch (gg.kind) {
                    .circle, .arc, .ellipse => {
                        if (round_group) |rg| if (rg != gg.group) return error.NotSimilar;
                        round_group = gg.group;
                    },
                    else => {},
                }
            },
            .point => {},
        };
        if (round_group) |rg| {
            switch (c.kind) {
                .coincident, .point_on, .tangent, .parallel => {},
                else => return error.NotSimilar,
            }
            frame = l.s.gmat(rg);
        }
        const inv = frame.inverse() orelse return error.NotSimilar;
        for (rs) |r| {
            const g = switch (r) {
                .geom => |g| g,
                .point => |pr| pr.geom,
            };
            if (g >= l.s.geometry.len) continue;
            const gg = l.s.geometry[g];
            const t = l.s.gmat(gg.group).then(inv);
            if (isIdentity(t)) continue;
            switch (gg.kind) {
                .point => |q| l.addMap(q, t),
                .segment => |sg| {
                    l.addMap(sg.a, t);
                    l.addMap(sg.b, t);
                },
                .circle => |ci| {
                    l.addMap(ci.c, t);
                    if (!similar(t)) return error.NotSimilar;
                    if (l.nscale < l.scale_var.len) {
                        l.scale_var[l.nscale] = ci.r;
                        l.scale_k[l.nscale] = @sqrt(@abs(t.det()));
                        l.nscale += 1;
                    }
                },
                .arc => |ar| {
                    l.addMap(ar.c, t);
                    l.addMap(ar.a, t);
                    l.addMap(ar.b, t);
                    if (ar.through) |m| l.addMap(m, t);
                },
                .bezier => |bz| {
                    l.addMap(bz.a, t);
                    l.addMap(bz.c1, t);
                    l.addMap(bz.c2, t);
                    l.addMap(bz.b, t);
                },
                .ellipse => |e| {
                    l.addMap(e.c, t);
                    l.addMap(e.major, t);
                    l.addMap(e.minor, t);
                    if (e.ends) |en| {
                        l.addMap(en[0], t);
                        l.addMap(en[1], t);
                    }
                },
                .affine => if (l.ngeo < l.geo_id.len) {
                    l.geo_id[l.ngeo] = g;
                    l.geo_m[l.ngeo] = t;
                    l.ngeo += 1;
                },
                // Lines by angle and offset, macros by their angles:
                // not mapped yet.
                .line, .ray, .polar_grid, .tessellation => return error.NotSimilar,
            }
        }
    }

    fn addMap(l: *Local, q: Pt, m: geom.Affine) void {
        for (l.map_var[0..l.nmap]) |x| if (x == q.x) return;
        if (l.nmap == l.map_var.len) return;
        l.map_var[l.nmap] = q.x;
        l.map_m[l.nmap] = m;
        l.nmap += 1;
    }

    pub fn ref(l: *Local, r: PointRef) Error!V {
        if (r.geom < l.s.geometry.len and !l.s.geometry[r.geom].removed) switch (l.s.geometry[r.geom].kind) {
            .affine => |af| {
                if (r.role != .point) return error.NoSuchPoint;
                const v: V = .{ .x = l.coord(af.x), .y = l.coord(af.y) };
                for (l.geo_id[0..l.ngeo], l.geo_m[0..l.ngeo]) |g, m| if (g == r.geom) return mapV(m, v);
                return v;
            },
            .polar_grid => |pg| if (r.role == .node) {
                // c + r_j (cos t_i, sin t_i), each interpolated between
                // the grid's two.
                const ii = PolarGrid.index(r.i, pg.cols) orelse return error.NoSuchPoint;
                const jj = PolarGrid.index(r.j, pg.rings) orelse return error.NoSuchPoint;
                const fi = @as(f64, @floatFromInt(ii)) / @as(f64, @floatFromInt(@max(pg.cols, 1)));
                const t0 = l.get(pg.t[0]);
                const rad = l.ringRadius(pg, jj);
                const t = t0.add(l.get(pg.t[1]).sub(t0).scale(fi));
                const c = l.p(pg.c);
                return .{ .x = c.x.add(rad.mul(t.cos())), .y = c.y.add(rad.mul(t.sin())) };
            },
            // c + spacing · R(angle) · q, q the corner in the lattice.
            .tessellation => |ts| if (r.role == .node) {
                const q = ts.nodeLocal(r.i, r.j) orelse return error.NoSuchPoint;
                const sp = l.get(ts.spacing);
                const a = l.get(ts.angle);
                const c = l.p(ts.c);
                const cs = a.cos().mul(sp);
                const sn = a.sin().mul(sp);
                return .{ .x = c.x.add(cs.scale(q.x)).sub(sn.scale(q.y)), .y = c.y.add(sn.scale(q.x)).add(cs.scale(q.y)) };
            },
            else => {},
        };
        return l.p(try l.s.pointOf(r));
    }

    /// Ring `j`'s radius (in range) of polar grid `pg`, as a dual: a
    /// dial's own unknown, a grid's between its two.
    fn ringRadius(l: *Local, pg: PolarGrid, j: u32) D {
        if (pg.dial != null) return l.get(pg.dialRadius(j));
        const fj = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(@max(pg.rings, 1)));
        const r0 = l.get(pg.r[0]);
        return r0.add(l.get(pg.r[1]).sub(r0).scale(fj));
    }

    /// How far point `r` is off curve `part` of macro `g`: a ring's
    /// radius from it, or its distance across a border's line.
    fn onPart(l: *Local, r: PointRef, g: Geometry, part: Part) Error!D {
        const pg = switch (g.kind) {
            .polar_grid => |x| x,
            else => return error.WrongKind,
        };
        const q = (try l.ref(r)).sub(l.p(pg.c));
        switch (part.role) {
            .whole => return error.WrongKind,
            .ring => {
                const jj = PolarGrid.index(part.k, pg.rings) orelse return error.NoSuchGeometry;
                return q.len().sub(l.ringRadius(pg, jj));
            },
            .border => {
                const ii = PolarGrid.index(part.k, pg.cols) orelse return error.NoSuchGeometry;
                const fi = @as(f64, @floatFromInt(ii)) / @as(f64, @floatFromInt(@max(pg.cols, 1)));
                const t0 = l.get(pg.t[0]);
                const t = t0.add(l.get(pg.t[1]).sub(t0).scale(fi));
                // Across the border's direction (cos t, sin t).
                return q.x.mul(t.sin()).sub(q.y.mul(t.cos()));
            },
        }
    }

    /// An affine coordinate as a dual over its unknowns.
    pub fn coord(l: *Local, a: Affine) D {
        var d = D.c(a.c);
        for (a.vars, a.k) |v, k| if (k != 0) {
            d = d.add(l.get(v).scale(k));
        };
        return d;
    }

    pub fn geo(l: *Local, g: GeomId) Error!Geometry {
        if (g >= l.s.geometry.len or l.s.geometry[g].removed) return error.NoSuchGeometry;
        return l.s.geometry[g];
    }

    /// The unit direction of a straight geometry.
    /// The way a curve leaves its end `r` (a start or end), into the
    /// curve: along a segment, along an arc's tangent, towards a Bézier's
    /// handle. Not unit length.
    pub fn endDirection(l: *Local, r: PointRef) Error!V {
        const start = switch (r.role) {
            .start => true,
            .end => false,
            else => return error.WrongKind,
        };
        return switch ((try l.geo(r.geom)).kind) {
            .segment => |sg| if (start) l.p(sg.b).sub(l.p(sg.a)) else l.p(sg.a).sub(l.p(sg.b)),
            .bezier => |bz| if (start) l.p(bz.c1).sub(l.p(bz.a)) else l.p(bz.c2).sub(l.p(bz.b)),
            // Anticlockwise from a to b: a quarter turn on from the radius
            // at the start, back from it at the end.
            .arc => |ar| blk: {
                const c = l.p(ar.c);
                const q = (if (start) l.p(ar.a) else l.p(ar.b)).sub(c);
                break :blk if (start) V{ .x = q.y.scale(-1), .y = q.x } else V{ .x = q.y, .y = q.x.scale(-1) };
            },
            else => error.WrongKind,
        };
    }

    pub fn direction(l: *Local, g: GeomId) Error!V {
        return switch ((try l.geo(g)).kind) {
            .segment => |sg| l.p(sg.b).sub(l.p(sg.a)).unit(),
            .line => |ln| blk: {
                const th = l.get(ln.theta);
                break :blk .{ .x = th.sin().scale(-1), .y = th.cos() };
            },
            .ray => |r| blk: {
                const an = l.get(r.angle);
                break :blk .{ .x = an.cos(), .y = an.sin() };
            },
            else => error.WrongKind,
        };
    }

    /// The signed distance from point `r` to straight geometry `g`,
    /// positive to its left.
    pub fn signedDistance(l: *Local, r: PointRef, g: GeomId) Error!D {
        const q = try l.ref(r);
        return switch ((try l.geo(g)).kind) {
            .segment => |sg| blk: {
                const a = l.p(sg.a);
                const d = l.p(sg.b).sub(a);
                break :blk d.cross(q.sub(a)).div(d.len());
            },
            .line => |ln| blk: {
                const th = l.get(ln.theta);
                // n·q - rho, with n to the line direction's right: negate.
                break :blk th.cos().mul(q.x).add(th.sin().mul(q.y)).sub(l.get(ln.rho)).scale(-1);
            },
            .ray => |ry| blk: {
                const an = l.get(ry.angle);
                const d: V = .{ .x = an.cos(), .y = an.sin() };
                break :blk d.cross(q.sub(l.p(ry.o)));
            },
            else => error.WrongKind,
        };
    }

    pub fn isRound(l: *Local, g: GeomId) bool {
        const geo_ = l.geo(g) catch return false;
        return geo_.kind == .circle or geo_.kind == .arc;
    }

    /// A circle's or arc's centre and radius.
    pub fn round(l: *Local, g: GeomId) Error!struct { c: V, r: D } {
        return switch ((try l.geo(g)).kind) {
            .circle => |ci| .{ .c = l.p(ci.c), .r = l.radius(ci.r) },
            .arc => |ar| blk: {
                const c = l.p(ar.c);
                break :blk .{ .c = c, .r = l.p(ar.a).sub(c).len() };
            },
            else => error.WrongKind,
        };
    }

    pub fn segLength(l: *Local, g: GeomId) Error!D {
        return switch ((try l.geo(g)).kind) {
            .segment => |sg| l.p(sg.b).sub(l.p(sg.a)).len(),
            else => error.WrongKind,
        };
    }

    pub fn horizontalOrVertical(l: *Local, lin: Linear, vertical: bool) Error!D {
        switch (lin) {
            .points => |ps| {
                const a = try l.ref(ps[0]);
                const b = try l.ref(ps[1]);
                return if (vertical) b.x.sub(a.x) else b.y.sub(a.y);
            },
            .geom => |g| return switch ((try l.geo(g)).kind) {
                // Its ends as mapped into the constraint's frame (a group's
                // transform), as any point is.
                .segment => |sg| blk: {
                    const a = l.p(sg.a);
                    const b = l.p(sg.b);
                    break :blk if (vertical) b.x.sub(a.x) else b.y.sub(a.y);
                },
                // A horizontal line's normal is vertical: cos theta = 0.
                .line => |ln| if (vertical) l.get(ln.theta).sin() else l.get(ln.theta).cos(),
                .ray => |r| if (vertical) l.get(r.angle).cos() else l.get(r.angle).sin(),
                else => error.WrongKind,
            },
        }
    }

    /// A span's length (a point's distance from a line: unsigned).
    pub fn span(l: *Local, sp: Span) Error!D {
        return switch (sp) {
            .points => |ps| (try l.ref(ps[1])).sub(try l.ref(ps[0])).len(),
            .x => |ps| absD((try l.ref(ps[1])).x.sub((try l.ref(ps[0])).x)),
            .y => |ps| absD((try l.ref(ps[1])).y.sub((try l.ref(ps[0])).y)),
            .to_line => |t| absD(try l.signedDistance(t.p, t.line)),
        };
    }

    /// The constraint's residuals into `out`; how many (1 or 2).
    pub fn residuals(l: *Local, c: Constraint, out: *[2]D) Error!usize {
        // A path's length: its value alone here (a solve sums its pieces'
        // rows: `Store.pathLengthRow`).
        if (c.kind == .path_length) {
            const pl = c.kind.path_length;
            const w = l.s.wire(pl.wire) orelse return error.NoSuchGeometry;
            const want = if (pl.per_part) pl.value * @as(f64, @floatFromInt(@max(w.count, 1))) else pl.value;
            out[0] = D.c((try l.s.pathLength(w)) - want);
            return 1;
        }
        // On its own a member holds nothing (`Store.rows` holds it to its
        // set's head); measured, so what it names is checked.
        if (c.kind == .member) {
            const self: Constraint = c.kind.member.to(c.kind.member) orelse return error.WrongKind;
            _ = try l.residuals(self, out);
            return 0;
        }
        try l.setFrame(c);
        switch (c.kind) {
            .member => unreachable,
            .coincident => |ps| {
                const a = try l.ref(ps[0]);
                const b = try l.ref(ps[1]);
                out[0] = b.x.sub(a.x);
                out[1] = b.y.sub(a.y);
                return 2;
            },
            .horizontal => |lin| out[0] = try l.horizontalOrVertical(lin, false),
            .vertical => |lin| out[0] = try l.horizontalOrVertical(lin, true),
            .point_on => |po| {
                const g = try l.geo(po.on);
                if (!po.part.isWhole()) {
                    out[0] = try l.onPart(po.p, g, po.part);
                    return 1;
                }
                out[0] = switch (g.kind) {
                    .segment, .line, .ray => try l.signedDistance(po.p, po.on),
                    .circle => |ci| (try l.ref(po.p)).sub(l.p(ci.c)).len().sub(l.radius(ci.r)),
                    .arc => |ar| blk: {
                        const cc = l.p(ar.c);
                        break :blk (try l.ref(po.p)).sub(cc).len().sub(l.p(ar.a).sub(cc).len());
                    },
                    .ellipse => |e| l.onEllipse(try l.ref(po.p), e),
                    .bezier => |bz| l.onBezier(try l.ref(po.p), bz),
                    .point, .affine, .polar_grid, .tessellation => return error.WrongKind,
                };
            },
            .fixed => |f| {
                const q = try l.ref(f.p);
                out[0] = q.x.sub(D.c(f.at.x));
                out[1] = q.y.sub(D.c(f.at.y));
                return 2;
            },
            .distance => |d| out[0] = (try l.ref(d.b)).sub(try l.ref(d.a)).len().sub(D.c(d.value)),
            .distance_x => |d| out[0] = (try l.ref(d.b)).x.sub((try l.ref(d.a)).x).scale(d.side).sub(D.c(d.value)),
            .distance_y => |d| out[0] = (try l.ref(d.b)).y.sub((try l.ref(d.a)).y).scale(d.side).sub(D.c(d.value)),
            .line_distance => |d| out[0] = (try l.signedDistance(d.p, d.line)).scale(d.side).sub(D.c(d.value)),
            .radius => |r| out[0] = switch ((try l.geo(r.g)).kind) {
                .circle => |ci| l.radius(ci.r).sub(D.c(r.value)),
                .arc => |ar| l.p(ar.a).sub(l.p(ar.c)).len().sub(D.c(r.value)),
                else => return error.WrongKind,
            },
            .diameter => |r| out[0] = switch ((try l.geo(r.g)).kind) {
                .circle => |ci| l.radius(ci.r).scale(2).sub(D.c(r.value)),
                .arc => |ar| l.p(ar.a).sub(l.p(ar.c)).len().scale(2).sub(D.c(r.value)),
                else => return error.WrongKind,
            },
            .angle => |an| {
                // sin(phi - value), phi the angle from a to b.
                const da = try l.direction(an.a);
                const db = try l.direction(an.b);
                out[0] = da.cross(db).scale(@cos(an.value)).sub(da.dot(db).scale(@sin(an.value)));
            },
            .parallel => |pa| out[0] = (try l.direction(pa.a)).cross(try l.direction(pa.b)),
            .perpendicular => |pa| out[0] = (try l.direction(pa.a)).dot(try l.direction(pa.b)),
            .tangent => |t| {
                if (l.isRound(t.a) and l.isRound(t.b)) {
                    // Two round ones: centres apart by the radii's sum, or
                    // (one inside the other) their difference.
                    const ca = try l.round(t.a);
                    const cb = try l.round(t.b);
                    const d = ca.c.sub(cb.c).len();
                    out[0] = if (t.internal) d.sub(ca.r.sub(cb.r).scale(t.side)) else d.sub(ca.r.add(cb.r));
                } else {
                    // The centre as far from the line as the radius (in
                    // either order: `addConstraint` puts the line first).
                    const line, const rnd = if (l.isRound(t.a)) .{ t.b, t.a } else .{ t.a, t.b };
                    const cb = try l.round(rnd);
                    out[0] = (try l.signedDistance(.{ .geom = rnd, .role = .centre }, line)).scale(t.side).sub(cb.r);
                }
            },
            .equal => |e| {
                if (l.isRound(e.a) and l.isRound(e.b)) {
                    out[0] = (try l.round(e.a)).r.sub((try l.round(e.b)).r);
                } else out[0] = (try l.segLength(e.a)).sub(try l.segLength(e.b));
            },
            .equal_distance => |e| out[0] = (try l.span(e.a)).sub(try l.span(e.b)).scale(e.side).sub(D.c(e.value)),
            .equal_angle => |e| {
                // sin(phi1 - phi2), each phi from its first direction to
                // its second (unit directions).
                const da = try l.direction(e.a);
                const db = try l.direction(e.b);
                const dc = try l.direction(e.c);
                const dd = try l.direction(e.d);
                out[0] = da.cross(db).mul(dc.dot(dd)).sub(da.dot(db).mul(dc.cross(dd)));
            },
            .direction => |d| {
                const v = (try l.ref(d.b)).sub(try l.ref(d.a));
                const phi = D.atan2(v.y, v.x);
                // Its difference from the value, within a half turn.
                var k = d.value;
                while (phi.v - k > std.math.pi) k += 2 * std.math.pi;
                while (k - phi.v > std.math.pi) k -= 2 * std.math.pi;
                out[0] = phi.sub(D.c(k));
            },
            .joint_angle => |j| {
                // Coming in along a's end, going out along b's.
                const da = try l.endDirection(j.a);
                const u: V = .{ .x = da.x.scale(-1), .y = da.y.scale(-1) };
                const db = try l.endDirection(j.b);
                const phi = D.atan2(u.cross(db), u.dot(db));
                var k = j.value;
                while (phi.v - k > std.math.pi) k += 2 * std.math.pi;
                while (k - phi.v > std.math.pi) k -= 2 * std.math.pi;
                out[0] = phi.sub(D.c(k));
            },
            .normal => |nm| out[0] = (try l.ref(nm.to)).sub(try l.ref(nm.from)).dot(try l.direction(nm.line)),
            .path_length => unreachable,
            .symmetric => |sy| {
                const pp = try l.ref(sy.p);
                const q = try l.ref(sy.q);
                if (sy.line) |ln| {
                    // The midpoint on the line, and the join across it.
                    const d = try l.direction(ln);
                    const mid: V = .{ .x = pp.x.add(q.x).scale(0.5), .y = pp.y.add(q.y).scale(0.5) };
                    const o: V = switch ((try l.geo(ln)).kind) {
                        .segment => |sg| l.p(sg.a),
                        .ray => |ry| l.p(ry.o),
                        .line => |li| blk: {
                            const th = l.get(li.theta);
                            const rho = l.get(li.rho);
                            break :blk .{ .x = th.cos().mul(rho), .y = th.sin().mul(rho) };
                        },
                        else => return error.WrongKind,
                    };
                    out[0] = d.cross(mid.sub(o));
                    out[1] = d.dot(q.sub(pp));
                    return 2;
                }
                const m = try l.ref(sy.point orelse return error.WrongKind);
                out[0] = pp.x.add(q.x).sub(m.x.scale(2));
                out[1] = pp.y.add(q.y).sub(m.y.scale(2));
                return 2;
            },
        }
        return 1;
    }

    /// An arc's own equation: its end on its circle.
    /// How far `q` is off ellipse `e`, roughly in its units: with U and V
    /// its coordinates along the semi-axes as shares of them, sqrt(U² +
    /// V²) - 1, scaled by the semi-axes' geometric mean.
    /// How far `q` is off Bézier curve `bz`, signed (left of it
    /// positive): measured from the nearest point of it, B(t*), across its
    /// tangent there. t* is found from the values alone and held: at the
    /// nearest point the distance does not change with t to first order,
    /// so the derivatives are right (the envelope theorem).
    pub fn onBezier(l: *Local, q: V, bz: Bezier) D {
        const p0 = l.p(bz.a);
        const p1 = l.p(bz.c1);
        const p2 = l.p(bz.c2);
        const p3 = l.p(bz.b);
        const P = geom.Point;
        const ctl = [4]P{ .{ .x = p0.x.v, .y = p0.y.v }, .{ .x = p1.x.v, .y = p1.y.v }, .{ .x = p2.x.v, .y = p2.y.v }, .{ .x = p3.x.v, .y = p3.y.v } };
        const t = geom.cubicNearest(ctl, .{ .x = q.x.v, .y = q.y.v });
        const u = 1 - t;
        const w = [4]f64{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t };
        const dw = [4]f64{ -3 * u * u, 3 * u * u - 6 * u * t, 6 * u * t - 3 * t * t, 3 * t * t };
        const ps = [4]V{ p0, p1, p2, p3 };
        var b: V = .{ .x = D.c(0), .y = D.c(0) };
        var d: V = .{ .x = D.c(0), .y = D.c(0) };
        for (ps, w, dw) |pp, k, dk| {
            b = .{ .x = b.x.add(pp.x.mul(D.c(k))), .y = b.y.add(pp.y.mul(D.c(k))) };
            d = .{ .x = d.x.add(pp.x.mul(D.c(dk))), .y = d.y.add(pp.y.mul(D.c(dk))) };
        }
        // A tangent of no length (a handle on its end): its chord.
        if (!(d.x.v * d.x.v + d.y.v * d.y.v > 1e-24)) d = p3.sub(p0);
        if (!(d.x.v * d.x.v + d.y.v * d.y.v > 1e-24)) return q.sub(p0).len();
        return d.unit().cross(q.sub(b));
    }

    pub fn onEllipse(l: *Local, q: V, e: Ellipse) D {
        const cc = l.p(e.c);
        const ma = l.p(e.major).sub(cc);
        const mi = l.p(e.minor).sub(cc);
        const d = q.sub(cc);
        const a2 = ma.dot(ma);
        const b2 = mi.dot(mi);
        const u = d.dot(ma).div(a2);
        const v = d.dot(mi).div(b2);
        return u.mul(u).add(v.mul(v)).sqrt().sub(D.c(1)).mul(a2.mul(b2).sqrt().sqrt());
    }

    /// The length of piece `p` as a dual over its unknowns: exact for a
    /// segment, circle and arc (radius times turn); an ellipse integrated
    /// in its angle at fixed Gauss–Legendre nodes, so its derivatives are
    /// those of the sum; a Bézier the same in its parameter, a piece's
    /// ends' parameters found from the values and held.
    pub fn pieceLength(l: *Local, pc: Piece) Error!D {
        if (!pc.part.isWhole()) return error.WrongKind;
        const g = try l.geo(pc.geom);
        const ends: ?[2]V = if (pc.whole()) null else .{ try l.ref(pc.from.?), try l.ref(pc.to.?) };
        switch (g.kind) {
            .segment => |sg| {
                const e = ends orelse .{ l.p(sg.a), l.p(sg.b) };
                return e[1].sub(e[0]).len();
            },
            .circle => |ci| {
                const r = l.get(ci.r);
                const e = ends orelse return r.scale(2 * std.math.pi);
                const cc = l.p(ci.c);
                return r.mul(turnCcw(e[0].sub(cc), e[1].sub(cc)));
            },
            .arc => |ar| {
                const cc = l.p(ar.c);
                const r = l.p(ar.a).sub(cc).len();
                const e = ends orelse .{ l.p(ar.a), l.p(ar.b) };
                return r.mul(turnCcw(e[0].sub(cc), e[1].sub(cc)));
            },
            .ellipse => |el| {
                const cc = l.p(el.c);
                const u = l.p(el.major).sub(cc);
                const v = l.p(el.minor).sub(cc);
                var lo = D.c(0);
                var sweep = D.c(2 * std.math.pi);
                const e: ?[2]V = ends orelse if (el.ends) |en| .{ l.p(en[0]), l.p(en[1]) } else null;
                if (e) |pq| {
                    lo = ellipseAngle(pq[0].sub(cc), u, v);
                    sweep = ellipseAngle(pq[1].sub(cc), u, v).sub(lo);
                    if (sweep.v <= 1e-12) sweep = sweep.add(D.c(2 * std.math.pi));
                }
                // ∫ |-u sin φ + v cos φ| dφ, φ = lo + sweep·s.
                var sum = D.c(0);
                for (0..@as(usize, @intFromFloat(quad_panels))) |k| for (gl_x, gl_w) |x, w| {
                    const s = (@as(f64, @floatFromInt(k)) + (x + 1) / 2) / quad_panels;
                    const ph = lo.add(sweep.scale(s));
                    const cs = ph.cos();
                    const sn = ph.sin();
                    const dx = v.x.mul(cs).sub(u.x.mul(sn));
                    const dy = v.y.mul(cs).sub(u.y.mul(sn));
                    sum = sum.add(dx.mul(dx).add(dy.mul(dy)).sqrt().scale(w / 2));
                };
                return sum.mul(sweep).scale(1.0 / quad_panels);
            },
            .bezier => |bz| {
                const ps = [4]V{ l.p(bz.a), l.p(bz.c1), l.p(bz.c2), l.p(bz.b) };
                var t0: f64 = 0;
                var t1: f64 = 1;
                if (ends) |e| {
                    const P = geom.Point;
                    const ctl = [4]P{ .{ .x = ps[0].x.v, .y = ps[0].y.v }, .{ .x = ps[1].x.v, .y = ps[1].y.v }, .{ .x = ps[2].x.v, .y = ps[2].y.v }, .{ .x = ps[3].x.v, .y = ps[3].y.v } };
                    t0 = geom.cubicNearest(ctl, .{ .x = e[0].x.v, .y = e[0].y.v });
                    t1 = geom.cubicNearest(ctl, .{ .x = e[1].x.v, .y = e[1].y.v });
                    if (t1 < t0) std.mem.swap(f64, &t0, &t1);
                }
                var sum = D.c(0);
                for (0..@as(usize, @intFromFloat(quad_panels))) |k| for (gl_x, gl_w) |x, w| {
                    const t = t0 + (t1 - t0) * (@as(f64, @floatFromInt(k)) + (x + 1) / 2) / quad_panels;
                    const u = 1 - t;
                    const dw = [4]f64{ -3 * u * u, 3 * u * u - 6 * u * t, 6 * u * t - 3 * t * t, 3 * t * t };
                    var dx = D.c(0);
                    var dy = D.c(0);
                    for (ps, dw) |pp, dk| {
                        dx = dx.add(pp.x.scale(dk));
                        dy = dy.add(pp.y.scale(dk));
                    }
                    sum = sum.add(dx.mul(dx).add(dy.mul(dy)).sqrt().scale(w / 2));
                };
                return sum.scale((t1 - t0) / quad_panels);
            },
            else => return error.WrongKind,
        }
    }

    pub fn arcResidual(l: *Local, ar: Arc) D {
        const cc = l.p(ar.c);
        return l.p(ar.b).sub(cc).len().sub(l.p(ar.a).sub(cc).len());
    }
};

const testing = std.testing;

test "two gutters held equal: a distance between edges, and an equal distance" {
    // Four points along x: edges of three columns, say. A gap of 5 between
    // the first two; the gap between the last two held equal to it.
    var vars = [_]f64{ 0, 0, 5, 0, 20, 0, 22, 0 };
    const fixed = [_]bool{ true, true, false, true, true, true, false, true };
    const geo = [_]Geometry{
        .{ .kind = .{ .point = .{ .x = 0, .y = 1 } } },
        .{ .kind = .{ .point = .{ .x = 2, .y = 3 } } },
        .{ .kind = .{ .point = .{ .x = 4, .y = 5 } } },
        .{ .kind = .{ .point = .{ .x = 6, .y = 7 } } },
    };
    const pts = [_]PointRef{ .{ .geom = 0 }, .{ .geom = 1 }, .{ .geom = 2 }, .{ .geom = 3 } };
    const cons = [_]Constraint{
        .{ .kind = .{ .distance_x = .{ .a = pts[0], .b = pts[1], .value = 6 } } },
        .{ .kind = .{ .equal_distance = .{ .a = .{ .x = .{ pts[0], pts[1] } }, .b = .{ .x = .{ pts[2], pts[3] } } } } },
    };
    const Ctx = struct {
        st: Store,
        cs: []const Constraint,
        pub fn rows(c: @This(), out: *solve.Rows) !void {
            try c.st.rows(c.cs, out);
        }
    };
    const res = try solve.solve(testing.allocator, .{ .vars = &vars, .fixed = &fixed }, Ctx{ .st = .{ .vars = &vars, .fixed = &fixed, .geometry = &geo }, .cs = &cons });
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(@as(f64, 6), vars[2], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 26), vars[6], 1e-9);
}

test "boxes by their origin and size: edges as affine points, sizes giving less" {
    // Box A at 0, 10 wide (fixed); box B's origin at its left (var 0) and
    // its width (var 1), 20 at 4 wide. Its left kept 5 right of A's right,
    // and its width equal to A's: it moves, then grows.
    var vars = [_]f64{ 20, 4 };
    const fixed = [_]bool{ false, false };
    const give = [_]f64{ 1, 1e-3 };
    const geo = [_]Geometry{
        .{ .kind = .{ .affine = .{ .x = .{ .c = 0 }, .y = .{} } } },
        .{ .kind = .{ .affine = .{ .x = .{ .c = 10 }, .y = .{} } } },
        .{ .kind = .{ .affine = .{ .x = .{ .vars = .{ 0, 1 }, .k = .{ 1, 0 } }, .y = .{} } } },
        .{ .kind = .{ .affine = .{ .x = .{ .vars = .{ 0, 1 }, .k = .{ 1, 1 } }, .y = .{} } } },
    };
    const pt = [_]PointRef{ .{ .geom = 0 }, .{ .geom = 1 }, .{ .geom = 2 }, .{ .geom = 3 } };
    const cons = [_]Constraint{
        .{ .kind = .{ .distance_x = .{ .a = pt[1], .b = pt[2], .value = 5 } } },
        .{ .kind = .{ .equal_distance = .{ .a = .{ .x = .{ pt[2], pt[3] } }, .b = .{ .x = .{ pt[0], pt[1] } } } } },
    };
    const Ctx = struct {
        st: Store,
        cs: []const Constraint,
        pub fn rows(c: @This(), out: *solve.Rows) !void {
            try c.st.rows(c.cs, out);
        }
    };
    const st: Store = .{ .vars = &vars, .fixed = &fixed, .geometry = &geo };
    const res = try solve.solve(testing.allocator, .{ .vars = &vars, .fixed = &fixed, .give = &give }, Ctx{ .st = st, .cs = &cons });
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(@as(f64, 15), vars[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 10), vars[1], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 25), (try st.point(pt[3])).x, 1e-9);
}

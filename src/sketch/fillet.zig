//! Fillets and chamfers (the owner, 2026-12-04; FreeCAD 1.0's Sketcher
//! Fillet and Chamfer, with its constraint-preserving corner).
//!
//! A corner is where two straight edges meet, or would meet if they went
//! on. Rounding it (a fillet: an arc tangent to both) or cutting it (a
//! chamfer: a line across it, as far along each) trims each edge back
//! from the corner and puts the arc or line between them, its ends joined
//! to theirs (and, a fillet, tangent there).
//!
//! Nothing the user specified is lost: the old corner stays, as a
//! construction point held on both edges (where they would extend to
//! meet), and every constraint and dimension that held the corner, or an
//! edge's end there, is moved onto that point. A length dimension on an
//! edge (between its ends) still measures to the corner; two edges held
//! equal still are, measured to it. Only a smooth join at the corner
//! (a joint angle) has no meaning once the corner is cut, and is dropped
//! (`Made.dropped`).
//!
//! The arc or line and the corner point are one library object (types
//! `fillet` and `chamfer`): its parameter `r` (the arc's radius) or
//! `distance` (from the corner to each end of the line) shows in
//! Properties and is applied as any library object's is. Explode keeps
//! everything, ordinary. Refused only where there is no such corner:
//! edges that are not straight, edges parallel, or a size that would
//! trim an edge away entirely.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const outline = @import("outline.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Constraint = root.Constraint;
const PointRef = root.PointRef;
const GroupId = root.GroupId;
const Role = @FieldType(PointRef, "role");

pub const Error = root.Error || root.group.Error || error{ NotStraight, Parallel, TooLarge, NotACorner };

pub const fillet_type = "fillet";
pub const chamfer_type = "chamfer";

/// Rounded (an arc) or cut (a line).
pub const Kind = enum { fillet, chamfer };

/// An edge, and a point on the side of the corner it keeps (a click on
/// it, or its far end).
pub const Edge = struct {
    pub const _fields = .{ .g = .{ .index_of = root.Geometry } };
    g: GeomId,
    keep: Point,
};

/// A corner between two straight edges: where their lines meet (`k`),
/// and for each edge (`a`, `b`) the end trimmed (`end`), the way from the
/// corner along the part kept (`u`, unit) and how far that part reaches
/// (`reach`: to its far end).
pub const Corner = struct {
    k: Point,
    a: Side,
    b: Side,

    pub const Side = struct {
        pub const _fields = .{ .g = .{ .index_of = root.Geometry } };
        g: GeomId,
        end: Role,
        u: Point,
        reach: f64,
    };

    /// Half the angle between the edges at the corner (radians).
    pub fn half(c: Corner) f64 {
        const d = std.math.clamp(c.a.u.x * c.b.u.x + c.a.u.y * c.b.u.y, -1, 1);
        return std.math.acos(d) / 2;
    }

    /// How far from the corner along each edge a fillet of radius `r`
    /// (or a chamfer of distance `r`) touches it.
    pub fn trim(c: Corner, kind: Kind, r: f64) f64 {
        return switch (kind) {
            .fillet => r / @tan(c.half()),
            .chamfer => r,
        };
    }

    /// The largest size that leaves each edge some length.
    pub fn maxSize(c: Corner, kind: Kind) f64 {
        const reach = @min(c.a.reach, c.b.reach);
        return switch (kind) {
            .fillet => reach * @tan(c.half()),
            .chamfer => reach,
        };
    }

    /// The size whose arc (fillet) or line (chamfer) passes the corner's
    /// bisector as far from the corner as `p` is: what a pointer at `p`
    /// asks for. Never more than `maxSize` (a little under it).
    pub fn sizeThrough(c: Corner, kind: Kind, p: Point) f64 {
        const d = std.math.hypot(p.x - c.k.x, p.y - c.k.y);
        const h = c.half();
        const s = @sin(h);
        const v = switch (kind) {
            // The arc's middle is r / sin h - r from the corner.
            .fillet => d * s / (1 - s),
            // The line's middle is d cos h from the corner.
            .chamfer => d / @max(@cos(h), 1e-9),
        };
        return std.math.clamp(v, 0, c.maxSize(kind) * 0.999);
    }

    /// A good size to start with: a fifth of the shorter edge's reach.
    pub fn startSize(c: Corner, kind: Kind) f64 {
        return c.maxSize(kind) * 0.2;
    }
};

fn sub(p: Point, q: Point) Point {
    return .{ .x = p.x - q.x, .y = p.y - q.y };
}

fn along(p: Point, u: Point, t: f64) Point {
    return .{ .x = p.x + u.x * t, .y = p.y + u.y * t };
}

fn dot(p: Point, q: Point) f64 {
    return p.x * q.x + p.y * q.y;
}

fn cross(p: Point, q: Point) f64 {
    return p.x * q.y - p.y * q.x;
}

/// A straight edge's ends, in the sketch's frame.
fn ends(s: *const Sketch, g: GeomId) Error![2]Point {
    if (g >= s.geometry.items.len or s.geometry.items[g].removed) return error.NoSuchGeometry;
    if (s.geometry.items[g].kind != .segment) return error.NotStraight;
    return .{ try s.point(.{ .geom = g, .role = .start }), try s.point(.{ .geom = g, .role = .end }) };
}

/// The corner between edges `ea` and `eb`, each keeping the side of the
/// corner its `keep` point is on.
pub fn corner(s: *const Sketch, ea: Edge, eb: Edge) Error!Corner {
    if (ea.g == eb.g) return error.NotACorner;
    const pa = try ends(s, ea.g);
    const pb = try ends(s, eb.g);
    const da = sub(pa[1], pa[0]);
    const db = sub(pb[1], pb[0]);
    const la = std.math.hypot(da.x, da.y);
    const lb = std.math.hypot(db.x, db.y);
    if (!(la > 1e-12) or !(lb > 1e-12)) return error.NotStraight;
    const den = cross(da, db);
    if (@abs(den) < 1e-9 * la * lb) return error.Parallel;
    // pa0 + da t = pb0 + db u.
    const t = cross(sub(pb[0], pa[0]), db) / den;
    const k = along(pa[0], da, t);
    return .{ .k = k, .a = side(ea, pa, da, la, k), .b = side(eb, pb, db, lb, k) };
}

fn side(e: Edge, p: [2]Point, d: Point, l: f64, k: Point) Corner.Side {
    var u: Point = .{ .x = d.x / l, .y = d.y / l };
    // The kept side: where `keep` is, else (on the corner) where the edge's
    // farther end is.
    var w = dot(sub(e.keep, k), u);
    if (@abs(w) < 1e-9 * l) {
        const w0 = dot(sub(p[0], k), u);
        const w1 = dot(sub(p[1], k), u);
        w = if (@abs(w0) > @abs(w1)) w0 else w1;
    }
    if (w < 0) u = .{ .x = -u.x, .y = -u.y };
    const w0 = dot(sub(p[0], k), u);
    const w1 = dot(sub(p[1], k), u);
    // The end nearer the corner, along the kept way, is trimmed.
    return .{ .g = e.g, .end = if (w0 < w1) .start else .end, .u = u, .reach = @max(w0, w1) };
}

/// Where the ends of two straight edges meet at point `p`'s place (a
/// point clicked at a corner): their corner, each keeping its far side.
/// `NotACorner` unless exactly two edges' ends are there.
pub fn cornerAt(s: *const Sketch, p: PointRef) Error!Corner {
    const at = try s.point(p);
    var found: [2]GeomId = undefined;
    var n: usize = 0;
    const tol = 1e-6;
    for (s.geometry.items, 0..) |g, i| {
        if (g.removed or g.reference or g.kind != .segment) continue;
        for ([_]Role{ .start, .end }) |role| {
            const q = s.point(.{ .geom = @intCast(i), .role = role }) catch continue;
            if (std.math.hypot(q.x - at.x, q.y - at.y) > tol) continue;
            if (n == 2) return error.NotACorner;
            found[n] = @intCast(i);
            n += 1;
        }
    }
    if (n != 2 or found[0] == found[1]) return error.NotACorner;
    const fa = try ends(s, found[0]);
    const fb = try ends(s, found[1]);
    const far = struct {
        fn f(e: [2]Point, c: Point) Point {
            return if (std.math.hypot(e[0].x - c.x, e[0].y - c.y) > std.math.hypot(e[1].x - c.x, e[1].y - c.y)) e[0] else e[1];
        }
    }.f;
    return corner(s, .{ .g = found[0], .keep = far(fa, at) }, .{ .g = found[1], .keep = far(fb, at) });
}

/// What a fillet or chamfer made: its object, and how many constraints at
/// the corner were dropped as meaningless once it is cut (smooth joins);
/// and what became of the corner, for paths that turned there (the
/// sketch's own have followed it).
pub const Made = struct {
    pub const _fields = .{ .object = .{ .index_of = root.group.Group } };
    object: GroupId,
    dropped: usize,
    change: outline.Change,
};

/// Rounds (`fillet`, radius `size`) or cuts (`chamfer`, `size` from the
/// corner along each edge) corner `c`, keeping the corner (see the file's
/// comment). Its arc or line is construction when `construction`.
pub fn add(s: *Sketch, a: Allocator, c: Corner, kind: Kind, size: f64, construction: bool) Error!Made {
    if (!(size > 0) or !std.math.isFinite(size)) return error.TooLarge;
    const t = c.trim(kind, size);
    if (!(t < c.a.reach) or !(t < c.b.reach)) return error.TooLarge;
    const ta = along(c.k, c.a.u, t);
    const tb = along(c.k, c.b.u, t);
    const ra: PointRef = .{ .geom = c.a.g, .role = c.a.end };
    const rb: PointRef = .{ .geom = c.b.g, .role = c.b.end };
    // The corner, kept.
    const k = try s.addPoint(a, c.k, true);
    const kr: PointRef = .{ .geom = k, .role = .point };
    // The arc or line, from the first edge's touch to the second's (an
    // arc counter-clockwise, so it may run from either).
    var piece: GeomId = undefined;
    var at_a: Role = .start;
    var at_b: Role = .end;
    switch (kind) {
        .fillet => {
            const h = c.half();
            var bis: Point = .{ .x = c.a.u.x + c.b.u.x, .y = c.a.u.y + c.b.u.y };
            const bl = std.math.hypot(bis.x, bis.y);
            bis = .{ .x = bis.x / bl, .y = bis.y / bl };
            const centre = along(c.k, bis, size / @sin(h));
            if (cross(sub(ta, centre), sub(tb, centre)) > 0) {
                piece = try s.addArc(a, centre, ta, tb, construction);
            } else {
                piece = try s.addArc(a, centre, tb, ta, construction);
                at_a = .end;
                at_b = .start;
            }
        },
        .chamfer => piece = try s.addSegment(a, ta, tb, construction),
    }
    const pa: PointRef = .{ .geom = piece, .role = at_a };
    const pb: PointRef = .{ .geom = piece, .role = at_b };

    // The corner's constraints, moved onto the kept corner.
    var moved: std.ArrayList(Constraint) = .empty;
    defer moved.deinit(a);
    var dropped: usize = 0;
    var i: usize = s.constraints.items.len;
    while (i > 0) {
        i -= 1;
        var cn = s.constraints.items[i];
        var touched = false;
        var buf: [8]*PointRef = undefined;
        for (root.geometry.pointRefs(&cn, &buf)) |r| {
            if (sameRef(r.*, ra) or sameRef(r.*, rb)) {
                r.* = kr;
                touched = true;
            }
        }
        // Edges held equal: still, each measured to the corner.
        if (cn.kind == .equal) {
            const e = cn.kind.equal;
            if (e.a == c.a.g or e.a == c.b.g or e.b == c.a.g or e.b == c.b.g) {
                if (spanOf(s, c, e.a, kr)) |sa| if (spanOf(s, c, e.b, kr)) |sb| {
                    cn.kind = .{ .equal_distance = .{ .a = sa, .b = sb } };
                    touched = true;
                };
            }
        }
        if (cn.kind == .member and cn.kind.member.rel == .equal and cn.kind.member.who == .geom) {
            const g = cn.kind.member.who.geom;
            if (g == c.a.g or g == c.b.g) if (spanOf(s, c, g, kr)) |sp| {
                cn.kind.member.who = .{ .span = sp };
                touched = true;
            };
        }
        if (!touched) continue;
        s.dropConstraint(@intCast(i));
        switch (cn.kind) {
            // The two ends' own join: the corner on both edges holds it.
            .coincident => |ps| if (sameRef(ps[0], ps[1])) continue,
            // A smooth join at a corner that is no longer there.
            .joint_angle => {
                dropped += 1;
                continue;
            },
            else => {},
        }
        try moved.append(a, cn);
    }
    // Library objects' parameters measured at the corner, likewise.
    for (s.groups.list.items) |*g| {
        if (g.removed) continue;
        for (g.paramList()) |*p| {
            var buf: [8]*PointRef = undefined;
            for (root.geometry.pointRefs(&p.measure, &buf)) |r| {
                if (sameRef(r.*, ra) or sameRef(r.*, rb)) r.* = kr;
            }
        }
    }

    // The edges trimmed back to where the arc or line touches them.
    try setPoint(s, ra, ta);
    try setPoint(s, rb, tb);

    // Re-added in their first order (made against the corner where it
    // is, so every side and placement holds as it was).
    var j: usize = moved.items.len;
    while (j > 0) {
        j -= 1;
        _ = try s.addConstraint(a, moved.items[j]);
    }
    // The corner on both edges, where they would extend to meet.
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = kr, .on = c.a.g } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = kr, .on = c.b.g } } });
    // The arc or line joined to each edge's trimmed end.
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ ra, pa } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ rb, pb } } });
    const centre: PointRef = .{ .geom = piece, .role = .centre };
    switch (kind) {
        // Tangent where it joins each: its radius there at right angles
        // to the edge (no tangency's double root).
        .fillet => {
            _ = try s.addConstraint(a, .{ .kind = .{ .normal = .{ .from = centre, .to = pa, .line = c.a.g } } });
            _ = try s.addConstraint(a, .{ .kind = .{ .normal = .{ .from = centre, .to = pb, .line = c.b.g } } });
        },
        // As far from the corner along each.
        .chamfer => _ = try s.addConstraint(a, .{ .kind = .{ .equal_distance = .{ .a = .{ .points = .{ kr, pa } }, .b = .{ .points = .{ kr, pb } } } } }),
    }

    var ids = [_]GeomId{ piece, k };
    const id = try s.makeGroup(a, &ids, &.{}, .library, true);
    try s.groups.setTypeName(a, id, if (kind == .fillet) fillet_type else chamfer_type);
    try s.groups.setProp(a, id, "construction", if (construction) 1 else 0);
    switch (kind) {
        .fillet => _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .radius = .{ .g = piece, .value = 0 } } }),
        .chamfer => _ = try s.groups.addParam(a, id, "distance", .length, .{ .kind = .{ .distance = .{ .a = kr, .b = pa, .value = 0 } } }),
    }
    const change: outline.Change = .{ .corner = .{ .at = kr, .a = ra, .b = rb, .piece = piece } };
    try outline.followAll(s, a, change);
    return .{ .object = id, .dropped = dropped, .change = change };
}

fn sameRef(x: PointRef, y: PointRef) bool {
    return x.geom == y.geom and x.role == y.role and x.i == y.i and x.j == y.j;
}

/// Segment `g`'s length as a span: one of the corner's edges from its
/// kept end to the corner `kr`, another its two ends. Null for a curve.
fn spanOf(s: *const Sketch, c: Corner, g: GeomId, kr: PointRef) ?root.Span {
    if (g >= s.geometry.items.len or s.geometry.items[g].kind != .segment) return null;
    const other = struct {
        fn f(r: Role) Role {
            return if (r == .start) .end else .start;
        }
    }.f;
    if (g == c.a.g) return .{ .points = .{ .{ .geom = g, .role = other(c.a.end) }, kr } };
    if (g == c.b.g) return .{ .points = .{ .{ .geom = g, .role = other(c.b.end) }, kr } };
    return .{ .points = .{ .{ .geom = g, .role = .start }, .{ .geom = g, .role = .end } } };
}

/// Puts point `r` at `p` (the sketch's frame), through its group's
/// transform.
fn setPoint(s: *Sketch, r: PointRef, p: Point) Error!void {
    const v = try s.pointOf(r);
    const m = s.store().geomMat(r.geom);
    const q = (m.inverse() orelse return error.WrongKind).apply(p);
    s.vars.items[v.x] = q.x;
    s.vars.items[v.y] = q.y;
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

/// An L of two segments joined at (10, 0), its corner fixed by a
/// distance from the origin, its legs' lengths dimensioned.
fn testL(s: *Sketch, gpa: Allocator) !struct { a: GeomId, b: GeomId } {
    const a = try s.addSegment(gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const b = try s.addSegment(gpa, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 8 }, false);
    _ = try s.addConstraint(gpa, .{ .kind = .{ .coincident = .{ .{ .geom = a, .role = .end }, .{ .geom = b, .role = .start } } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .coincident = .{ .{ .geom = a, .role = .start }, .{ .geom = root.origin } } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .horizontal = .{ .geom = a } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .vertical = .{ .geom = b } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .distance = .{ .a = .{ .geom = a, .role = .start }, .b = .{ .geom = a, .role = .end }, .value = 10 } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .distance = .{ .a = .{ .geom = b, .role = .start }, .b = .{ .geom = b, .role = .end }, .value = 8 } } });
    _ = try s.solve(gpa);
    return .{ .a = a, .b = b };
}

fn near(p: Point, x: f64, y: f64) !void {
    try testing.expectApproxEqAbs(x, p.x, 1e-7);
    try testing.expectApproxEqAbs(y, p.y, 1e-7);
}

test "a fillet: edges trimmed, an arc tangent to both, the corner and its dimensions kept" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const l = try testL(&s, gpa);
    const before = try s.analyse(gpa, arena.allocator());
    const c = try cornerAt(&s, .{ .geom = l.a, .role = .end });
    try near(c.k, 10, 0);
    const m = try add(&s, gpa, c, .fillet, 2, false);
    try testing.expectEqual(@as(usize, 0), m.dropped);
    const res = try s.solve(gpa);
    try testing.expect(res.solved);
    try near(try s.point(.{ .geom = l.a, .role = .end }), 8, 0);
    try near(try s.point(.{ .geom = l.b, .role = .start }), 10, 2);
    // The legs still measure 10 and 8 to the kept corner.
    try near(try s.point(.{ .geom = l.b, .role = .end }), 10, 8);
    const an = try s.analyse(gpa, arena.allocator());
    try testing.expectEqual(@as(usize, 0), an.conflicting.len);
    try testing.expectEqual(@as(usize, 0), an.redundant.len);
    // One freedom more: the fillet's radius.
    try testing.expectEqual(before.dof + 1, an.dof);
    const obj = try root.library.object(&s, m.object);
    try testing.expectEqualStrings(fillet_type, obj.typeName());
    try testing.expectApproxEqAbs(@as(f64, 2), try root.library.value(&s, m.object, 0), 1e-9);
    // Applied: the radius changes, the corner holds.
    try root.library.apply(&s, gpa, gpa, m.object, 0, 3);
    try near(try s.point(.{ .geom = l.a, .role = .end }), 7, 0);
    try near(try s.point(.{ .geom = l.b, .role = .end }), 10, 8);
}

test "a chamfer: a line as far along each edge, edges held equal stay equal to the corner" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const a = try s.addSegment(gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const b = try s.addSegment(gpa, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, false);
    _ = try s.addConstraint(gpa, .{ .kind = .{ .coincident = .{ .{ .geom = a, .role = .end }, .{ .geom = b, .role = .start } } } });
    _ = try s.addConstraint(gpa, .{ .kind = .{ .equal = .{ .a = a, .b = b } } });
    _ = try s.solve(gpa);
    // By its edges, clicked on the sides kept.
    const c = try corner(&s, .{ .g = a, .keep = .{ .x = 3, .y = 0 } }, .{ .g = b, .keep = .{ .x = 10, .y = 6 } });
    const m = try add(&s, gpa, c, .chamfer, 2.5, false);
    _ = try s.solve(gpa);
    try near(try s.point(.{ .geom = a, .role = .end }), 7.5, 0);
    try near(try s.point(.{ .geom = b, .role = .start }), 10, 2.5);
    const an = try s.analyse(gpa, arena.allocator());
    try testing.expectEqual(@as(usize, 0), an.conflicting.len);
    try testing.expectApproxEqAbs(@as(f64, 2.5), try root.library.value(&s, m.object, 0), 1e-7);
    // The equal edges, now spans to the corner: drag one end, the other follows.
    _ = try s.drag(gpa, gpa, .{ .geom = b, .role = .end }, .{ .x = 10, .y = 14 });
    const obj = try root.library.object(&s, m.object);
    const k = try s.point(.{ .geom = obj.geometry.items[1], .role = .point });
    const pa = try s.point(.{ .geom = a, .role = .start });
    const pb = try s.point(.{ .geom = b, .role = .end });
    try testing.expectApproxEqAbs(std.math.hypot(pa.x - k.x, pa.y - k.y), std.math.hypot(pb.x - k.x, pb.y - k.y), 1e-7);
}

test "a corner refused: parallel edges, a size past an edge's end, three edges at a point" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const a = try s.addSegment(gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const b = try s.addSegment(gpa, .{ .x = 0, .y = 5 }, .{ .x = 10, .y = 5 }, false);
    try testing.expectError(error.Parallel, corner(&s, .{ .g = a, .keep = .{ .x = 1, .y = 0 } }, .{ .g = b, .keep = .{ .x = 1, .y = 5 } }));
    const c = try s.addSegment(gpa, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 3 }, false);
    const k = try cornerAt(&s, .{ .geom = c, .role = .start });
    try testing.expectError(error.TooLarge, add(&s, gpa, k, .fillet, 5, false));
    _ = try s.addSegment(gpa, .{ .x = 10, .y = 0 }, .{ .x = 20, .y = 3 }, false);
    try testing.expectError(error.NotACorner, cornerAt(&s, .{ .geom = c, .role = .start }));
}

//! Parametric sketches: 2D geometry held by constraints, in the manner of
//! FreeCAD's Sketcher, solved together.
//!
//! A sketch's unknowns are plain numbers (`vars`): the coordinates of its
//! points, circles' radii, infinite lines' angle and offset, rays' angles.
//! Geometry refers to them; constraints are equations between them, each
//! one or two residuals that are zero when it holds. `solve` moves the
//! unknowns the least it can to make every residual zero (so what is left
//! free stays where it was drawn), and `analyse` reports what is left free
//! (degrees of freedom), whether the sketch is fully constrained, and which
//! constraints are redundant or conflict.
//!
//! Every sketch has three reference geometries to constrain against: its
//! origin point and its horizontal and vertical axes. They are fixed, never
//! output, and never removed. Infinite lines and rays are construction
//! geometry only. Coordinates are mm, angles radians, y up.
//!
//! A sketch knows nothing of what uses it (tiles, panels).

const std = @import("std");
const topo = @import("zparades_2d");
pub const geom = @import("geom.zig");
pub const constraint = @import("zparades_constraint");
pub const dual = constraint.dual;
pub const solver = @import("solve.zig");
pub const expr = constraint.expr;
/// Arrays (polar and rectangular) as plain geometry and constraints.
pub const arrays = @import("arrays.zig");
pub const polygon = @import("polygon.zig");
pub const caption = @import("caption.zig");
pub const connector = @import("connector.zig");
/// Polygons and arrays as composite objects (sealed groups).
pub const composite = @import("composite.zig");
/// Library objects with parameters (round-rect …): measured, applied,
/// exploded through one generic interface.
pub const library = @import("library.zig");
pub const objectOrigin = @import("origin.zig");
/// Fillets and chamfers: corners rounded or cut, the corner kept.
pub const fillet = @import("fillet.zig");
/// Linked copies: reflected, or turned about a centre.
pub const symmetry = @import("symmetry.zig");
pub const guide = @import("guide.zig");
pub const offset = @import("offset.zig");
/// Copies with their inner constraints, moved, turned or reflected, and
/// what joins them to what they land on.
pub const copying = @import("copying.zig");
/// Groups' linked copies.
pub const linked = @import("linked.zig");
/// What is copied, to be pasted.
pub const clips = @import("clips.zig");
/// Curves trimmed back to their crossings, and extended to the next.
pub const trim = @import("trim.zig");
/// Sets of things held alike, with a leader or without.
pub const sets = @import("sets.zig");
/// Paths followed through edits to the curves they run along.
pub const outline = @import("outline.zig");
/// Pieces of curves between their cuts (ends, points on them, crossings),
/// chosen for ink and fills.
pub const pieces = @import("pieces.zig");
/// Which curves bound an area for certain (held joins).
pub const enclosed = @import("enclosed.zig");
/// Tessellations: areas filled with tiles, macro objects.
pub const tessellation = @import("tessellation.zig");
/// Paths marked in equal parts: grids along paths (wires).
pub const wires = @import("wires.zig");
pub const face = @import("face.zig");
pub const from_path = @import("from_path.zig");
/// Sketches written as programs: steps recorded, lazy references, one
/// check at the end (`Block`).
pub const block = @import("block.zig");
pub const Block = block.Block;
const wires_ = wires;

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Box = geom.Box;
const D = dual.D;
const V = dual.V;

pub const geometry = constraint.geometry;
pub const VarId = geometry.VarId;
pub const GeomId = geometry.GeomId;
pub const ConstraintId = geometry.ConstraintId;
pub const Pt = geometry.Pt;
pub const Geometry = geometry.Geometry;
pub const PointRef = geometry.PointRef;
pub const Part = geometry.Part;
pub const Span = geometry.Span;
pub const Linear = geometry.Linear;
pub const Constraint = geometry.Constraint;
pub const Local = geometry.Local;
pub const refersTo = geometry.refersTo;
pub const Ref = geometry.Ref;
pub const refs = geometry.refs;
/// Groups and composite objects over its geometry and constraints.
pub const group = constraint.group;
pub const GroupId = group.GroupId;

/// A named parameter: an expression (often a plain number) other
/// expressions may use by name.
pub const Param = struct {
    name: []const u8,
    expr: []const u8,
};

pub const Error = Allocator.Error || error{ NoSuchGeometry, NoSuchPoint, WrongKind, NotConstruction, NoSuchConstraint, BadName, NoSuchParameter, Negative, NotSimilar, Canceled };

pub const origin: GeomId = 0;
pub const h_axis: GeomId = 1;
pub const v_axis: GeomId = 2;

/// A polar grid's sections as drawn, from its values: each ring (an arc
/// from its first border to its last, or a circle when they are a turn
/// apart; none at radius 0), then each radial border from its first ring
/// to its last. Also its outline while it is being placed.
pub fn polarGridShape(a: Allocator, c: Point, r: [2]f64, t: [2]f64, cols: u32, rings: u32, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    var buf: [4]geom.Segment = undefined;
    const sweep = t[1] - t[0];
    const full = @abs(@abs(sweep) - 2 * std.math.pi) < 1e-9;
    const nr = @max(rings, 1);
    const nc = @max(cols, 1);
    for (0..nr + 1) |j| {
        const rj = r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(nr));
        if (!(rj > 1e-9)) continue;
        if (full) {
            try out.appendSlice(a, geom.arc(c, rj, 0, 2 * std.math.pi, &buf));
        } else if (@abs(sweep) > 1e-12) {
            // geom.arc runs counter-clockwise: from the smaller angle.
            try out.appendSlice(a, geom.arc(c, rj, if (sweep > 0) t[0] else t[0] + sweep, @abs(sweep), &buf));
        }
    }
    const n: u32 = if (full) nc else nc + 1;
    if (@abs(r[1] - r[0]) > 1e-9) for (0..n) |i| {
        const ti = t[0] + sweep * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(nc));
        const d: Point = .{ .x = @cos(ti), .y = @sin(ti) };
        try out.append(a, .{ .line = .{ .{ .x = c.x + r[0] * d.x, .y = c.y + r[0] * d.y }, .{ .x = c.x + r[1] * d.x, .y = c.y + r[1] * d.y } } });
    };
}

/// A dial's ticks as drawn, from its values (radii outer, large inner,
/// small inner, labels): its outer ring (an arc across its sweep, or a
/// circle), then each tick, large every `per + 1`th. Its labels' ring is
/// not drawn (its bind points show where they sit). Also its outline while
/// it is being placed.
pub fn dialShape(a: Allocator, c: Point, radii: [4]f64, t: [2]f64, large: u32, per: u32, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    var buf: [4]geom.Segment = undefined;
    const sweep = t[1] - t[0];
    const full = @abs(@abs(sweep) - 2 * std.math.pi) < 1e-9;
    if (radii[0] > 1e-9) {
        if (full) {
            try out.appendSlice(a, geom.arc(c, radii[0], 0, 2 * std.math.pi, &buf));
        } else if (@abs(sweep) > 1e-12) {
            try out.appendSlice(a, geom.arc(c, radii[0], if (sweep > 0) t[0] else t[0] + sweep, @abs(sweep), &buf));
        }
    }
    const nc = @max(large, 1) * (per + 1);
    const n: u32 = if (full) nc else nc + 1;
    for (0..n) |i| {
        const ti = t[0] + sweep * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(nc));
        const d: Point = .{ .x = @cos(ti), .y = @sin(ti) };
        const r1 = if (i % (per + 1) == 0) radii[1] else radii[2];
        if (@abs(r1 - radii[0]) < 1e-9) continue;
        try out.append(a, .{ .line = .{ .{ .x = c.x + radii[0] * d.x, .y = c.y + radii[0] * d.y }, .{ .x = c.x + r1 * d.x, .y = c.y + r1 * d.y } } });
    }
}

/// A sketch's data, unmanaged: whoever holds it passes the allocator its
/// lists live in (`a`), and scratch space for solving (`gpa`).
pub const Sketch = struct {
    vars: std.ArrayList(f64) = .empty,
    /// Per var: fixed (the reference geometry's), not an unknown.
    fixed: std.ArrayList(bool) = .empty,
    geometry: std.ArrayList(Geometry) = .empty,
    constraints: std.ArrayList(Constraint) = .empty,
    params: std.ArrayList(Param) = .empty,
    /// Its connections: logical objects over its geometry and
    /// constraints (`connector.zig`).
    connectors: std.ArrayList(@import("connector.zig").Connector) = .empty,
    /// Its groups and composite objects (`lib/zparades/constraint/group.zig`): each
    /// geometry and constraint names its innermost group, and each group
    /// lists its members, rebuilt from those (`rebuildGroups`) on reading.
    groups: group.Groups = .{},
    /// The areas its tessellations fill (`Geometry.tessellation.outline`
    /// indexes it): each a closed path of its curves, as pieces.
    tilings: std.ArrayList(tessellation.Outline) = .empty,
    /// Paths marked in equal parts (`wires.zig`): grids along paths.
    wires: std.ArrayList(wires_.Wire) = .empty,
    /// Its named faces (`face.zig`): what lies on one (a panel, say) names
    /// it by its index here.
    named_faces: std.ArrayList(face.Face) = .empty,
    /// Its pictures' names and images (`library.addPicture`): by name a
    /// piece's sheet row gives a picture its image (a reference column of
    /// that name); `image` the document's image (its ID) shown otherwise.
    picture_links: std.ArrayList(PictureLink) = .empty,

    /// Its symmetries (`symmetry.zig`): what is copied, and about what.
    symmetries: std.ArrayList(symmetry.Symmetry) = .empty,
    /// Its offsets (`offset.zig`): which curves have parallels.
    offsets: std.ArrayList(offset.Offset) = .empty,
    /// What images' vars follow (`geometry.Follow`), made again from
    /// `symmetries` and `offsets` (`symmetry.link`), never saved.
    follow: std.ArrayList(?geometry.Follow) = .empty,
    image_ops: std.ArrayList(geometry.ImageOf) = .empty,
    joints: std.ArrayList(geometry.Joint) = .empty,

    /// Values its expressions take from outside it: dotted names
    /// (`sheet.row.column`, a sheet's cell) with the value the document
    /// gave each when it last looked (`Model.syncSketchCells`). Made
    /// again, never saved.
    outside: std.ArrayList(OutsideValue) = .empty,

    /// Geometry others have taken the place of (`composite.replaceObject`),
    /// for whoever holds paths along it (a document's strokes and fills) to
    /// follow and clear.
    replaced: std.ArrayList(Replaced) = .empty,

    /// What the last solve has to say: what gave, or why it was refused.
    last: solver.Report = .{},
    /// Ends its solves early when it says so (`error.Canceled`), the sketch
    /// left part way: set on a copy that is dropped when stopped.
    stop: ?solver.Stop = null,

    pub const _fields = .{ .last = .unsaved, .stop = .unsaved, .outside = .unsaved, .replaced = .unsaved, .follow = .unsaved, .image_ops = .unsaved, .joints = .unsaved };

    pub const PictureLink = struct {
        pub const _fields = .{ .group = .{ .index_of = group.Group } };
        group: GroupId,
        name: []const u8 = "",
        image: u128 = 0,
    };
    pub const Replaced = struct {
        pub const _fields = .{ .from = .{ .index_of = Geometry }, .to = .{ .index_of = Geometry } };
        from: GeomId,
        to: GeomId,
    };
    pub const OutsideValue = struct { name: []const u8, value: f64 };

    /// The dotted names its parameters' and dimensions' expressions use
    /// (each once, in order of first use), slices of their texts.
    pub fn outsideNames(s: *const Sketch, a: Allocator) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        errdefer out.deinit(a);
        for (s.params.items) |p| try dottedNames(a, &out, p.expr);
        for (s.constraints.items) |c| try dottedNames(a, &out, c.expr);
        for (s.geometry.items) |g| try dottedNames(a, &out, g.physical_when);
        return out.toOwnedSlice(a);
    }

    fn dottedNames(a: Allocator, out: *std.ArrayList([]const u8), text: []const u8) Allocator.Error!void {
        var i: usize = 0;
        while (i < text.len) {
            const c = text[i];
            if (std.ascii.isDigit(c)) {
                // A number (its '.' and exponent are not a name's).
                while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '.')) i += 1;
                continue;
            }
            if (!(std.ascii.isAlphabetic(c) or c == '_')) {
                i += 1;
                continue;
            }
            const start = i;
            while (i < text.len and expr.nameChar(text, i)) i += 1;
            const name = text[start..i];
            if (std.mem.indexOfScalar(u8, name, '.') == null) continue;
            for (out.items) |n| {
                if (std.mem.eql(u8, n, name)) break;
            } else try out.append(a, name);
        }
    }

    /// The value outside name `name` was given, if any.
    pub fn outsideValue(s: *const Sketch, name: []const u8) ?f64 {
        for (s.outside.items) |o| if (std.mem.eql(u8, o.name, name)) return if (std.math.isNan(o.value)) null else o.value;
        return null;
    }

    /// Picture `g`'s link, if it has one.
    pub fn pictureLink(s: *const Sketch, g: GroupId) ?*PictureLink {
        for (s.picture_links.items) |*l| if (l.group == g) return l;
        return null;
    }

    pub fn init(a: Allocator) Error!Sketch {
        var s: Sketch = .{};
        errdefer s.deinit(a);
        const o = try s.pt(a, .{ .x = 0, .y = 0 }, true);
        try s.geometry.append(a, .{ .kind = .{ .point = o }, .construction = true, .reference = true });
        try s.geometry.append(a, .{ .kind = .{ .line = .{ .theta = try s.newVar(a, std.math.pi / 2.0, true), .rho = try s.newVar(a, 0, true) } }, .construction = true, .reference = true });
        try s.geometry.append(a, .{ .kind = .{ .line = .{ .theta = try s.newVar(a, 0, true), .rho = try s.newVar(a, 0, true) } }, .construction = true, .reference = true });
        return s;
    }

    pub fn deinit(s: *Sketch, a: Allocator) void {
        s.vars.deinit(a);
        s.fixed.deinit(a);
        s.geometry.deinit(a);
        s.constraints.deinit(a);
        s.params.deinit(a);
        for (s.connectors.items) |*c| c.path.deinit(a);
        s.connectors.deinit(a);
        s.groups.deinit(a);
        for (s.tilings.items) |*t| t.pieces.deinit(a);
        s.tilings.deinit(a);
        for (s.wires.items) |*w| w.pieces.deinit(a);
        s.wires.deinit(a);
        for (s.named_faces.items) |*f| f.pieces.deinit(a);
        s.named_faces.deinit(a);
        for (s.symmetries.items) |*y| y.deinit(a);
        s.symmetries.deinit(a);
        for (s.offsets.items) |*y| y.deinit(a);
        s.offsets.deinit(a);
        s.joints.deinit(a);
        s.follow.deinit(a);
        s.image_ops.deinit(a);
        s.replaced.deinit(a);
        s.picture_links.deinit(a);
        s.outside.deinit(a);
    }

    /// A copy in `a`, sharing nothing with this one (constraint names
    /// included).
    pub fn clone(s: *const Sketch, a: Allocator) Allocator.Error!Sketch {
        var c: Sketch = .{ .stop = s.stop };
        try c.vars.appendSlice(a, s.vars.items);
        try c.fixed.appendSlice(a, s.fixed.items);
        try c.geometry.appendSlice(a, s.geometry.items);
        try c.constraints.appendSlice(a, s.constraints.items);
        for (c.constraints.items) |*k| {
            k.name = try a.dupe(u8, k.name);
            k.expr = try a.dupe(u8, k.expr);
        }
        for (s.params.items) |p| try c.params.append(a, .{ .name = try a.dupe(u8, p.name), .expr = try a.dupe(u8, p.expr) });
        for (s.outside.items) |o| try c.outside.append(a, .{ .name = try a.dupe(u8, o.name), .value = o.value });
        for (c.geometry.items) |*g| g.physical_when = try a.dupe(u8, g.physical_when);
        for (s.connectors.items) |k| {
            var copy = k;
            copy.path = .empty;
            try copy.path.appendSlice(a, k.path.items);
            try c.connectors.append(a, copy);
        }
        c.groups = try s.groups.clone(a);
        for (s.tilings.items) |t| {
            var copy: tessellation.Outline = .{};
            try copy.pieces.appendSlice(a, t.pieces.items);
            try c.tilings.append(a, copy);
        }
        for (s.wires.items) |w| {
            var copy = w;
            copy.pieces = .empty;
            try copy.pieces.appendSlice(a, w.pieces.items);
            try c.wires.append(a, copy);
        }
        for (s.named_faces.items) |f| {
            var copy = f;
            copy.pieces = .empty;
            try copy.pieces.appendSlice(a, f.pieces.items);
            try c.named_faces.append(a, copy);
        }
        for (s.symmetries.items) |y| try c.symmetries.append(a, try y.clone(a));
        for (s.offsets.items) |y| try c.offsets.append(a, try y.clone(a));
        try c.joints.appendSlice(a, s.joints.items);
        try c.follow.appendSlice(a, s.follow.items);
        try c.image_ops.appendSlice(a, s.image_ops.items);
        try c.replaced.appendSlice(a, s.replaced.items);
        for (s.picture_links.items) |l| try c.picture_links.append(a, .{ .group = l.group, .name = try a.dupe(u8, l.name), .image = l.image });
        return c;
    }

    pub fn newVar(s: *Sketch, a: Allocator, v: f64, fixed: bool) Allocator.Error!VarId {
        try s.vars.append(a, v);
        try s.fixed.append(a, fixed);
        return @intCast(s.vars.items.len - 1);
    }

    pub fn pt(s: *Sketch, a: Allocator, p: Point, fixed: bool) Allocator.Error!Pt {
        return .{ .x = try s.newVar(a, p.x, fixed), .y = try s.newVar(a, p.y, fixed) };
    }

    pub fn add(s: *Sketch, a: Allocator, g: Geometry) Allocator.Error!GeomId {
        try s.geometry.append(a, g);
        return @intCast(s.geometry.items.len - 1);
    }

    pub fn addPoint(s: *Sketch, a: Allocator, at: Point, construction: bool) Error!GeomId {
        return s.add(a, .{ .kind = .{ .point = try s.pt(a, at, false) }, .construction = construction });
    }

    pub fn addSegment(s: *Sketch, a: Allocator, p0: Point, p1: Point, construction: bool) Error!GeomId {
        return s.add(a, .{ .kind = .{ .segment = .{ .a = try s.pt(a, p0, false), .b = try s.pt(a, p1, false) } }, .construction = construction });
    }

    pub fn addCircle(s: *Sketch, a: Allocator, c: Point, r: f64, construction: bool) Error!GeomId {
        return s.add(a, .{ .kind = .{ .circle = .{ .c = try s.pt(a, c, false), .r = try s.newVar(a, r, false) } }, .construction = construction });
    }

    /// An arc about `c`, counter-clockwise from `p0` to the point at `p1`'s
    /// angle on the circle through `p0`.
    pub fn addArc(s: *Sketch, a: Allocator, c: Point, p0: Point, p1: Point, construction: bool) Error!GeomId {
        return s.addArcBy(a, c, p0, p1, .centre, null, construction);
    }

    /// An arc drawn `by` one of the ways arcs are drawn (`geometry.ArcBy`):
    /// about `c`, counter-clockwise from `p0` to `p1`'s angle; a
    /// three-point arc passes through `through` too (onto its circle).
    pub fn addArcBy(s: *Sketch, a: Allocator, c: Point, p0: Point, p1: Point, by: geometry.ArcBy, through: ?Point, construction: bool) Error!GeomId {
        const r = @sqrt((p0.x - c.x) * (p0.x - c.x) + (p0.y - c.y) * (p0.y - c.y));
        const t = std.math.atan2(p1.y - c.y, p1.x - c.x);
        const end: Point = .{ .x = c.x + r * @cos(t), .y = c.y + r * @sin(t) };
        const m: ?Pt = if (by == .three_points) blk: {
            const q = through orelse return error.WrongKind;
            const tm = std.math.atan2(q.y - c.y, q.x - c.x);
            break :blk try s.pt(a, .{ .x = c.x + r * @cos(tm), .y = c.y + r * @sin(tm) }, false);
        } else null;
        return s.add(a, .{ .kind = .{ .arc = .{ .c = try s.pt(a, c, false), .a = try s.pt(a, p0, false), .b = try s.pt(a, end, false), .by = by, .through = m } }, .construction = construction });
    }

    /// An ellipse about `c`, its first semi-axis out to `major`, its
    /// second `b` long a quarter turn on (counter-clockwise); with `ends`
    /// (values of t, as `ellipseParam` gives them), the arc of it
    /// counter-clockwise from the first to the second.
    pub fn addEllipse(s: *Sketch, a: Allocator, c: Point, major: Point, b: f64, ends: ?[2]f64, construction: bool) Error!GeomId {
        const u: Point = .{ .x = major.x - c.x, .y = major.y - c.y };
        const len = @sqrt(u.x * u.x + u.y * u.y);
        if (!(len > 0) or !(b > 0)) return error.WrongKind;
        const v: Point = .{ .x = -u.y / len * b, .y = u.x / len * b };
        const on = struct {
            fn f(cc: Point, uu: Point, vv: Point, t: f64) Point {
                return .{ .x = cc.x + uu.x * @cos(t) + vv.x * @sin(t), .y = cc.y + uu.y * @cos(t) + vv.y * @sin(t) };
            }
        }.f;
        var e: geometry.Ellipse = .{ .c = try s.pt(a, c, false), .major = try s.pt(a, major, false), .minor = try s.pt(a, .{ .x = c.x + v.x, .y = c.y + v.y }, false) };
        if (ends) |t| e.ends = .{ try s.pt(a, on(c, u, v, t[0]), false), try s.pt(a, on(c, u, v, t[1]), false) };
        return s.add(a, .{ .kind = .{ .ellipse = e }, .construction = construction });
    }

    /// A cubic Bézier curve from `p0` to `p3`, its handles `c1` (the
    /// start's) and `c2` (the end's).
    pub fn addBezier(s: *Sketch, a: Allocator, p0: Point, c1: Point, c2: Point, p3: Point, construction: bool) Error!GeomId {
        return s.add(a, .{ .kind = .{ .bezier = .{ .a = try s.pt(a, p0, false), .c1 = try s.pt(a, c1, false), .c2 = try s.pt(a, c2, false), .b = try s.pt(a, p3, false) } }, .construction = construction });
    }

    /// Bézier curve `bz`'s four points as they are now.
    pub fn bezierPoints(s: *const Sketch, bz: geometry.Bezier) [4]Point {
        return .{ s.val(bz.a), s.val(bz.c1), s.val(bz.c2), s.val(bz.b) };
    }

    /// Pulls Bézier curve `g` so that its point at `t` goes to `to` (the
    /// owner, 2026-11-29: a point along the path pulled, the curve made to
    /// pass through it): its ends stay; its handles move, as little as
    /// will do it (the least change: each by its basis weight over the sum
    /// of their squares), then the constraints are solved with them held
    /// there (as a drag holds a point), and let go. Near an end, where a
    /// handle barely moves the curve, the change is bounded.
    pub fn pullBezier(s: *Sketch, a: Allocator, gpa: Allocator, g: GeomId, t_in: f64, to: Point) Error!solver.Result {
        const geo = try s.get(g);
        const bz = switch (geo.kind) {
            .bezier => |b| b,
            else => return error.WrongKind,
        };
        const t = std.math.clamp(t_in, 0.02, 0.98);
        const p = s.bezierPoints(bz);
        const now = geom.cubicAt(p, t);
        const d: Point = .{ .x = to.x - now.x, .y = to.y - now.y };
        const u = 1 - t;
        const w1 = 3 * u * u * t;
        const w2 = 3 * u * t * t;
        const k = w1 * w1 + w2 * w2;
        const n0 = s.constraints.items.len;
        const Fix = struct {
            fn at(sk: *Sketch, al: Allocator, id: GeomId, role: @FieldType(PointRef, "role"), q: Point) !void {
                try sk.constraints.append(al, .{ .kind = .{ .fixed = .{ .p = .{ .geom = id, .role = role }, .at = q } } });
            }
        };
        try Fix.at(s, a, g, .start, p[0]);
        try Fix.at(s, a, g, .end, p[3]);
        try Fix.at(s, a, g, .control1, .{ .x = p[1].x + d.x * w1 / k, .y = p[1].y + d.y * w1 / k });
        try Fix.at(s, a, g, .control2, .{ .x = p[2].x + d.x * w2 / k, .y = p[2].y + d.y * w2 / k });
        _ = try solver.solve(s, gpa);
        s.constraints.shrinkRetainingCapacity(n0);
        return s.solve(gpa);
    }

    /// An infinite line through `through` at `angle` to the horizontal:
    /// construction, always.
    pub fn addLine(s: *Sketch, a: Allocator, through: Point, angle: f64) Error!GeomId {
        const theta = angle + std.math.pi / 2.0;
        const rho = @cos(theta) * through.x + @sin(theta) * through.y;
        return s.add(a, .{ .kind = .{ .line = .{ .theta = try s.newVar(a, theta, false), .rho = try s.newVar(a, rho, false) } }, .construction = true });
    }

    /// A ray from `o` at `angle`: construction, always.
    pub fn addRay(s: *Sketch, a: Allocator, o: Point, angle: f64) Error!GeomId {
        return s.add(a, .{ .kind = .{ .ray = .{ .o = try s.pt(a, o, false), .angle = try s.newVar(a, angle, false) } }, .construction = true });
    }

    /// A polar grid (`geometry.PolarGrid`, a macro object's geometry):
    /// about `c`, from radius `r0` to `r1` and angle `t0` to `t1`
    /// (radians), `cols` sections round and `rings` out. Construction
    /// unless `construction` is false.
    pub fn addPolarGrid(s: *Sketch, a: Allocator, c: Point, r0: f64, r1: f64, t0: f64, t1: f64, cols: u32, rings: u32, construction: bool) Error!GeomId {
        if (cols == 0 or rings == 0) return error.WrongKind;
        return s.add(a, .{ .kind = .{ .polar_grid = .{
            .c = try s.pt(a, c, false),
            .r = .{ try s.newVar(a, @max(r0, 0), false), try s.newVar(a, @max(r1, 0), false) },
            .t = .{ try s.newVar(a, t0, false), try s.newVar(a, t1, false) },
            .cols = cols,
            .rings = rings,
        } }, .construction = construction });
    }

    /// A dial (`geometry.PolarGrid.Dial`, a polar grid's style): about
    /// `c`, its ticks from radius `radii[0]` in to `radii[1]` (large) or
    /// `radii[2]` (small), its labels at `radii[3]`, from angle `t0` to
    /// `t1` (radians), `large` large ticks' intervals with `per` small
    /// ticks between two large. Construction unless `construction` is
    /// false.
    pub fn addDial(s: *Sketch, a: Allocator, c: Point, radii: [4]f64, t0: f64, t1: f64, large: u32, per: u32, construction: bool) Error!GeomId {
        if (large == 0) return error.WrongKind;
        var v: [4]VarId = undefined;
        for (radii, &v) |r, *o| o.* = try s.newVar(a, @max(r, 0), false);
        return s.add(a, .{ .kind = .{ .polar_grid = .{
            .c = try s.pt(a, c, false),
            .r = .{ v[0], v[1] },
            .t = .{ try s.newVar(a, t0, false), try s.newVar(a, t1, false) },
            .cols = large * (per + 1),
            .rings = 3,
            .dial = .{ .per = per, .small = v[2], .label = v[3] },
        } }, .construction = construction });
    }

    /// Removes geometry `g` and every constraint on it. Its ID stays
    /// taken; its unknowns are fixed, so they count for nothing.
    pub fn removeGeometry(s: *Sketch, g: GeomId) Error!void {
        const geo = try s.get(g);
        if (geo.reference) return error.WrongKind;
        geo.removed = true;
        var buf: [10]VarId = undefined;
        for (s.varsOf(geo.*, &buf)) |v| s.fixed.items[v] = true;
        var i: usize = s.constraints.items.len;
        while (i > 0) {
            i -= 1;
            if (refersTo(s.constraints.items[i], g)) s.dropConstraint(@intCast(i));
        }
        sets.tidy(s);
    }

    /// The unknowns of a geometry, in `buf`.
    pub fn varsOf(_: *const Sketch, g: Geometry, buf: *[10]VarId) []VarId {
        const list: []const VarId = switch (g.kind) {
            .point => |p| &.{ p.x, p.y },
            // Placed by others' unknowns (a document's boxes), never a
            // sketch's own.
            .affine => &.{},
            .segment => |sg| &.{ sg.a.x, sg.a.y, sg.b.x, sg.b.y },
            .circle => |c| &.{ c.c.x, c.c.y, c.r },
            .arc => |ar| if (ar.through) |m| &.{ ar.c.x, ar.c.y, ar.a.x, ar.a.y, ar.b.x, ar.b.y, m.x, m.y } else &.{ ar.c.x, ar.c.y, ar.a.x, ar.a.y, ar.b.x, ar.b.y },
            .ellipse => |e| if (e.ends) |en| &.{ e.c.x, e.c.y, e.major.x, e.major.y, e.minor.x, e.minor.y, en[0].x, en[0].y, en[1].x, en[1].y } else &.{ e.c.x, e.c.y, e.major.x, e.major.y, e.minor.x, e.minor.y },
            .bezier => |bz| &.{ bz.a.x, bz.a.y, bz.c1.x, bz.c1.y, bz.c2.x, bz.c2.y, bz.b.x, bz.b.y },
            .line => |ln| &.{ ln.theta, ln.rho },
            .ray => |ry| &.{ ry.o.x, ry.o.y, ry.angle },
            .polar_grid => |pg| return pg.unknowns(buf[0..8]),
            .tessellation => |t| &.{ t.c.x, t.c.y, t.spacing, t.angle, t.margin },
        };
        @memcpy(buf[0..list.len], list);
        return buf[0..list.len];
    }

    /// Moves point `r` towards `to` as far as its constraints let it: the
    /// sketch is solved with the point held at `to`, then without, so it
    /// settles back onto what its constraints allow, the least way.
    pub fn drag(s: *Sketch, a: Allocator, gpa: Allocator, r: PointRef, to: Point) Error!solver.Result {
        return s.dragAll(a, gpa, &.{.{ .p = r, .to = to }});
    }

    pub const Hold = struct { p: PointRef, to: Point };

    /// Moves points `holds` towards their places together, as `drag`
    /// moves one.
    pub fn dragAll(s: *Sketch, a: Allocator, gpa: Allocator, holds: []const Hold) Error!solver.Result {
        const n0 = s.constraints.items.len;
        defer s.constraints.shrinkRetainingCapacity(n0);
        // An image is dragged by its original, moved to match, so its axis
        // and centre stay (one with its original dragged too follows it).
        const own = try gpa.dupe(Hold, holds);
        defer gpa.free(own);
        // A linked copy dragged goes there itself: its group stays as it is.
        const kept = try gpa.dupe(bool, s.fixed.items);
        defer gpa.free(kept);
        errdefer @memcpy(s.fixed.items, kept);
        for (own) |h| if (linked.of(s, h.p.geom)) |y| linked.hold(s, y, own);
        for (own, 0..) |*h, i| {
            _ = try s.point(h.p);
            var led = false;
            while (symmetry.original(s, h.p, h.to)) |o| {
                h.* = .{ .p = o.p, .to = o.to };
                led = true;
            }
            const twice = led and for (own, 0..) |q, j| {
                if (j != i and (j < i or symmetry.original(s, q.p, q.to) == null) and std.meta.eql(q.p, h.p)) break true;
            } else false;
            // A parallel's distance goes with it; its originals stay.
            const whole = for (own, 0..) |q, j| {
                if (j != i and q.p.geom == h.p.geom) break true;
            } else false;
            // (Its original dragged too, it follows that.)
            if (offset.originalOf(s, h.p.geom)) |o| if (for (own) |q| {
                if (q.p.geom == o) break true;
            } else false) continue;
            if (offset.lead(s, h.p, h.to, whole)) continue;
            if (!twice) try s.constraints.append(a, .{ .kind = .{ .fixed = .{ .p = h.p, .at = h.to } } });
        }
        library.holdUntouched(s, a, own) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        _ = try solver.solve(s, gpa);
        @memcpy(s.fixed.items, kept);
        s.constraints.shrinkRetainingCapacity(n0);
        return s.solve(gpa);
    }

    /// Moves straight segment `g` by `by` as far as its constraints let
    /// it (both its ends held there for a solve, then let go): a side
    /// dragged out or in.
    pub fn dragSegment(s: *Sketch, a: Allocator, gpa: Allocator, g: GeomId, by: Point) Error!solver.Result {
        const geo = try s.get(g);
        if (geo.kind != .segment) return error.WrongKind;
        const ra: PointRef = .{ .geom = g, .role = .start };
        const rb: PointRef = .{ .geom = g, .role = .end };
        const pa = try s.point(ra);
        const pb = try s.point(rb);
        return s.dragAll(a, gpa, &.{
            .{ .p = ra, .to = .{ .x = pa.x + by.x, .y = pa.y + by.y } },
            .{ .p = rb, .to = .{ .x = pb.x + by.x, .y = pb.y + by.y } },
        });
    }

    pub fn hasGuides(s: *const Sketch) bool {
        for (s.symmetries.items) |y| if (!y.removed and y.guide != null) return true;
        return false;
    }

    /// Geometry `gs` moved by `by` together, as far as its constraints let
    /// it (a selected path dragged as a unit, the owner, 2026-12-01): every
    /// point defining each held at its place moved, in one solve. A point
    /// shared or joined by a constraint moves once.
    pub fn dragGeoms(s: *Sketch, a: Allocator, gpa: Allocator, gs: []const GeomId, by: Point) Error!solver.Result {
        var holds: std.ArrayList(Hold) = .empty;
        const roles = [_]@FieldType(PointRef, "role"){ .point, .start, .end, .centre, .origin, .through, .control1, .control2, .major, .minor };
        for (gs) |g| {
            _ = try s.get(g);
            for (roles) |role| {
                const r: PointRef = .{ .geom = g, .role = role };
                _ = s.store().pointOf(r) catch continue;
                const p = try s.point(r);
                try holds.append(a, .{ .p = r, .to = .{ .x = p.x + by.x, .y = p.y + by.y } });
            }
        }
        if (holds.items.len == 0) return error.WrongKind;
        return s.dragAll(a, gpa, holds.items);
    }

    /// Sets geometry `g` to construction or not (infinite lines and rays
    /// stay construction).
    /// Makes construction geometry `g` output while parameter `param` is
    /// not 0 (empty: never). Not for infinite lines and rays.
    pub fn setPhysicalWhen(s: *Sketch, a: Allocator, g: GeomId, param: []const u8) Error!void {
        const geo = try s.get(g);
        if (geo.reference or geo.kind == .line or geo.kind == .ray) return error.WrongKind;
        if (param.len > 0 and !expr.validName(param)) return error.BadName;
        geo.physical_when = try a.dupe(u8, param);
    }

    /// Whether geometry `g` is output: neither construction (unless its
    /// parameter switches it on) nor reference, nor removed.
    pub fn isOutput(s: *const Sketch, g: Geometry) bool {
        if (g.reference or g.removed or g.kind == .line or g.kind == .ray) return false;
        if (!g.construction) return true;
        if (g.physical_when.len == 0) return false;
        const v = s.paramValue(g.physical_when) catch return false;
        return v != 0;
    }

    pub fn setConstruction(s: *Sketch, g: GeomId, on: bool) Error!void {
        const geo = try s.get(g);
        if (geo.reference) return error.WrongKind;
        if (!on and (geo.kind == .line or geo.kind == .ray)) return error.NotConstruction;
        geo.construction = on;
    }

    fn get(s: *Sketch, g: GeomId) Error!*Geometry {
        if (g >= s.geometry.items.len or s.geometry.items[g].removed) return error.NoSuchGeometry;
        return &s.geometry.items[g];
    }

    /// The sketch as a solve sees it.
    pub fn store(s: *const Sketch) geometry.Store {
        return .{ .vars = s.vars.items, .fixed = s.fixed.items, .geometry = s.geometry.items, .groups = if (s.groups.transformed) s.groups.list.items else &.{}, .wires = s.wires.items, .follow = s.follow.items, .images = s.image_ops.items, .joints = s.joints.items };
    }

    /// Images put where their originals are now (their vars follow them).
    pub fn refreshImages(s: *Sketch) void {
        for (s.follow.items, 0..) |f, i| if (f != null) {
            var l: Local = .{ .s = s.store() };
            s.vars.items[i] = l.get(@intCast(i)).v;
        };
    }

    /// The unknowns of point `r`.
    pub fn pointOf(s: *const Sketch, r: PointRef) Error!Pt {
        return s.store().pointOf(r);
    }

    /// Where point `r` is now.
    pub fn point(s: *const Sketch, r: PointRef) Error!Point {
        return s.store().point(r);
    }

    /// Adds a constraint, checking what it refers to. A distance to a line
    /// keeps to the side the point is on now.
    pub fn addConstraint(s: *Sketch, a: Allocator, c_in: Constraint) Error!ConstraintId {
        var c = c_in;
        try s.checkConstraint(c);
        switch (c.kind) {
            // No distance is negative (the owner, 2026-11-24): the side
            // the points lie on is kept as they are now.
            inline .distance_x, .distance_y => |*d, k| {
                const pa = try s.point(d.a);
                const pb = try s.point(d.b);
                const run = if (k == .distance_x) pb.x - pa.x else pb.y - pa.y;
                d.side = if (run < 0) -1 else 1;
                d.value = @abs(d.value);
            },
            inline .distance, .radius, .diameter => |*d| d.value = @abs(d.value),
            .line_distance => |*ld| {
                ld.value = @abs(ld.value);
                var local: Local = .{ .s = s.store() };
                const d = try local.signedDistance(ld.p, ld.line);
                ld.side = if (d.v < 0) -1 else 1;
            },
            .tangent => |*t| {
                var local: Local = .{ .s = s.store() };
                // The straight one first.
                if (local.isRound(t.a) and !local.isRound(t.b)) std.mem.swap(GeomId, &t.a, &t.b);
                if (local.isRound(t.a)) {
                    const ca = try local.round(t.a);
                    const cb = try local.round(t.b);
                    const d = ca.c.sub(cb.c).len().v;
                    t.internal = d < @max(ca.r.v, cb.r.v);
                    t.side = if (ca.r.v >= cb.r.v) 1 else -1;
                } else {
                    const d = try local.signedDistance(.{ .geom = t.b, .role = .centre }, t.a);
                    t.side = if (d.v < 0) -1 else 1;
                }
            },
            else => {},
        }
        c.group = group.none;
        try s.constraints.append(a, c);
        const id: ConstraintId = @intCast(s.constraints.items.len - 1);
        try s.groups.constraintAdded(a, s.geometry.items, s.constraints.items, id);
        return id;
    }

    pub fn removeConstraint(s: *Sketch, id: ConstraintId) Error!void {
        if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        s.dropConstraint(id);
        sets.tidy(s);
    }

    /// Several at once, by the indices they have now: a set left with one
    /// member goes only when all of them are off.
    pub fn removeConstraints(s: *Sketch, ids: []const ConstraintId) Error!void {
        for (ids) |id| if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        var i: ConstraintId = @intCast(s.constraints.items.len);
        while (i > 0) {
            i -= 1;
            if (std.mem.indexOfScalar(ConstraintId, ids, i) != null) s.dropConstraint(i);
        }
        sets.tidy(s);
    }

    /// Takes constraint `id` out of the list and out of its group.
    pub fn dropConstraint(s: *Sketch, id: ConstraintId) void {
        s.groups.constraintRemoved(s.constraints.items[id].group, id);
        _ = s.constraints.orderedRemove(id);
    }

    /// Its groups' member lists, made again from its geometry's and
    /// constraints' groups (after reading a file).
    pub fn rebuildGroups(s: *Sketch, a: Allocator) Allocator.Error!void {
        try s.groups.rebuild(a, s.geometry.items, s.constraints.items);
        try symmetry.link(s, a);
    }

    /// Makes a group (a composite object when `kind` is not plain and
    /// `sealed`) of geometry `geoms` and groups `groups`, all directly in
    /// one group or none.
    pub fn makeGroup(s: *Sketch, a: Allocator, geoms: []const GeomId, groups: []const GroupId, kind: group.Kind, sealed: bool) group.Error!GroupId {
        return s.groups.make(a, s.geometry.items, s.constraints.items, geoms, groups, kind, sealed);
    }

    /// Removes group `id`; its members join its parent.
    pub fn ungroup(s: *Sketch, a: Allocator, id: GroupId) group.Error!void {
        return s.groups.ungroup(a, s.geometry.items, s.constraints.items, id);
    }

    /// Sets a dimension's value (distance, radius, angle).
    /// Sets a dimension's value: a distance or radius is never negative.
    pub fn setValue(s: *Sketch, id: ConstraintId, value: f64) Error!void {
        if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        if (value < 0 and s.constraints.items[id].kind != .angle and s.constraints.items[id].kind != .joint_angle) return error.Negative;
        switch (s.constraints.items[id].kind) {
            inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter, .angle, .path_length, .joint_angle => |*d| d.value = value,
            else => return error.WrongKind,
        }
    }

    /// Where a dimension is drawn (placement only: nothing moves).
    pub fn setPlace(s: *Sketch, id: ConstraintId, place: constraint.dimension.Placement) Error!void {
        if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        s.constraints.items[id].place = place;
    }

    /// Makes a dimension driving or reference.
    pub fn setDriving(s: *Sketch, id: ConstraintId, on: bool) Error!void {
        if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        const c = &s.constraints.items[id];
        if (!c.isDimension()) return error.WrongKind;
        c.driving = on;
    }

    /// Sets a dimension's expression (empty for a plain value), copied into
    /// `a`. An expression that does not evaluate is kept, and leaves the
    /// value as it was (see `exprError`).
    pub fn setExpr(s: *Sketch, a: Allocator, id: ConstraintId, text: []const u8) Error!void {
        if (id >= s.constraints.items.len) return error.NoSuchConstraint;
        const c = &s.constraints.items[id];
        if (!c.isDimension()) return error.WrongKind;
        c.expr = try a.dupe(u8, std.mem.trim(u8, text, " "));
    }

    /// Adds parameter `name`, or changes its expression.
    pub fn setParam(s: *Sketch, a: Allocator, name: []const u8, text: []const u8) Error!void {
        if (!expr.validName(name)) return error.BadName;
        const t = try a.dupe(u8, std.mem.trim(u8, text, " "));
        for (s.params.items) |*p| if (std.mem.eql(u8, p.name, name)) {
            p.expr = t;
            return;
        };
        try s.params.append(a, .{ .name = try a.dupe(u8, name), .expr = t });
    }

    pub fn removeParam(s: *Sketch, name: []const u8) Error!void {
        for (s.params.items, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) {
            _ = s.params.orderedRemove(i);
            return;
        };
        return error.NoSuchParameter;
    }

    /// The value of expression `text` with this sketch's parameters.
    pub fn evalExpr(s: *const Sketch, text: []const u8) expr.Error!f64 {
        var buf: [16 * 1024]u8 = undefined;
        var bfa: std.heap.BufferFirstAllocator = .init(&buf, std.heap.page_allocator);
        var l: Live = .init(s, bfa.allocator());
        defer l.deinit();
        return l.eval(text);
    }

    /// A parameter's value.
    pub fn paramValue(s: *const Sketch, name: []const u8) expr.Error!f64 {
        for (s.params.items) |p| if (std.mem.eql(u8, p.name, name)) return s.evalExpr(name);
        return s.outsideValue(name) orelse error.UnknownName;
    }

    /// What is wrong with constraint `id`'s expression, if it has one.
    pub fn exprError(s: *const Sketch, id: ConstraintId) ?expr.Error {
        const c = s.constraints.items[id];
        if (c.expr.len == 0) return null;
        const v = s.evalExpr(c.expr) catch |e| return e;
        // A distance or radius that comes out negative is out of its
        // domain: no distance is negative.
        if (v < 0 and c.kind != .angle and c.kind != .joint_angle) return error.Domain;
        return null;
    }

    /// An older sketch's signed horizontal and vertical distances (a
    /// negative value, or an expression that comes out negative, before
    /// 2026-11-24) as distances that are never negative, their side kept.
    pub fn upgradeSigns(s: *Sketch, a: Allocator) Allocator.Error!void {
        for (s.constraints.items) |*c| switch (c.kind) {
            inline .distance_x, .distance_y => |*d| {
                const neg_expr = c.expr.len > 0 and if (s.evalExpr(c.expr)) |v| v < 0 else |_| false;
                if (!neg_expr and d.value >= 0) continue;
                d.value = @abs(d.value);
                d.side = -d.side;
                if (neg_expr) {
                    // "-w / 2" as "w / 2"; otherwise its negation.
                    const want = -(s.evalExpr(c.expr) catch unreachable);
                    const stripped = std.mem.trimStart(u8, c.expr, " ");
                    const rest = std.mem.trimStart(u8, stripped[1..], " ");
                    if (stripped[0] == '-' and rest.len > 0 and if (s.evalExpr(rest)) |v| @abs(v - want) < 1e-9 else |_| false) {
                        c.expr = try a.dupe(u8, rest);
                    } else c.expr = try std.fmt.allocPrint(a, "-({s})", .{c.expr});
                }
            },
            else => {},
        };
    }

    /// Sets each driving dimension with an expression to its value (angles
    /// from degrees).
    pub fn applyExpressions(s: *Sketch) void {
        // Together: each parameter is worked out once.
        var buf: [16 * 1024]u8 = undefined;
        var bfa: std.heap.BufferFirstAllocator = .init(&buf, std.heap.page_allocator);
        var l: Live = .init(s, bfa.allocator());
        defer l.deinit();
        for (s.constraints.items) |*c| {
            if (c.expr.len == 0 or !c.driving) continue;
            const v = l.eval(c.expr) catch continue;
            if (v < 0 and c.kind != .angle and c.kind != .joint_angle) continue;
            switch (c.kind) {
                inline .angle, .joint_angle => |*an| an.value = v * std.math.pi / 180,
                inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter => |*d| d.value = v,
                else => {},
            }
        }
    }

    /// What a dimension measures now (mm, or radians for an angle), whatever
    /// its value says.
    pub fn measure(s: *const Sketch, c: Constraint) ?f64 {
        var l: Local = .{ .s = s.store() };
        var zero = c;
        switch (zero.kind) {
            .angle => |an| {
                const da = l.direction(an.a) catch return null;
                const db = l.direction(an.b) catch return null;
                return std.math.atan2(da.cross(db).v, da.dot(db).v);
            },
            inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter => |*d| d.value = 0,
            // The turn at the joint, within a half turn of going on straight.
            .joint_angle => |*j| j.value = 0,
            // Its whole length, or (per part) a part's.
            .path_length => |pl| {
                const w = l.s.wire(pl.wire) orelse return null;
                const len = l.s.pathLength(w) catch return null;
                return if (pl.per_part) len / @as(f64, @floatFromInt(@max(w.count, 1))) else len;
            },
            else => return null,
        }
        var out: [2]D = undefined;
        _ = l.residuals(zero, &out) catch return null;
        return out[0].v;
    }

    /// Sets each reference dimension's value to what it measures.
    pub fn updateReferences(s: *Sketch) void {
        for (s.constraints.items) |*c| {
            if (c.driving) continue;
            const v = s.measure(c.*) orelse continue;
            switch (c.kind) {
                // An angle between lines holds modulo a half turn: of the
                // two readings, the one nearer the value it had (so an
                // interior angle stays interior).
                .angle => |*d| {
                    var x = v;
                    while (x - d.value > std.math.pi / 2.0) x -= std.math.pi;
                    while (d.value - x > std.math.pi / 2.0) x += std.math.pi;
                    d.value = x;
                },
                inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter, .path_length => |*d| d.value = @abs(v),
                .joint_angle => |*j| j.value = v,
                else => {},
            }
        }
    }

    pub fn checkConstraint(s: *Sketch, c: Constraint) Error!void {
        // Evaluating it checks every reference and kind.
        var local: Local = .{ .s = s.store() };
        var out: [2]D = undefined;
        _ = try local.residuals(c, &out);
    }

    /// Solves the sketch in place (see `solver.solve`), with scratch
    /// space from `gpa`.
    pub fn solve(s: *Sketch, gpa: Allocator) Error!solver.Result {
        s.applyExpressions();
        const res = try solver.solveHolding(s, gpa);
        s.last.solved = res.solved;
        s.updateReferences();
        return res;
    }

    /// What is left free, and what is redundant or conflicts (see
    /// `solver.analyse`), allocated from `out`.
    pub fn analyse(s: *Sketch, gpa: Allocator, out: Allocator) Error!solver.Analysis {
        return solver.analyse(s, gpa, out);
    }

    /// The geometry that is output: every geometry that is neither
    /// construction nor reference, as exact segments (arcs and circles as
    /// conics), allocated from `a`. Points draw nothing.
    pub fn physical(s: *const Sketch, a: Allocator) Allocator.Error![]geom.Segment {
        var out: std.ArrayList(geom.Segment) = .empty;
        for (s.geometry.items) |g| {
            if (!s.isOutput(g)) continue;
            try s.appendSegments(a, g, &out);
        }
        return out.items;
    }

    /// The output geometry joined end to end into closed contours (pieces
    /// turned round as they need to be), and how many pieces were left that
    /// close no contour. Allocated from `a`.
    pub fn profiles(s: *const Sketch, a: Allocator) Allocator.Error!Chained {
        return chain(a, try s.physical(a));
    }

    /// The output geometry as named edges (`topo`): each geometry's
    /// segments named by its ID, each its share of the geometry in order
    /// (a circle's four quarters 0 to 0.25, 0.25 to 0.5 …). Allocated from
    /// `a`.
    pub fn edges(s: *const Sketch, a: Allocator) Allocator.Error![]topo.Edge {
        var out: std.ArrayList(topo.Edge) = .empty;
        var segs: std.ArrayList(geom.Segment) = .empty;
        defer segs.deinit(a);
        for (s.geometry.items, 0..) |g, id| {
            if (!s.isOutput(g)) continue;
            segs.clearRetainingCapacity();
            try s.appendSegments(a, g, &segs);
            const n: f64 = @floatFromInt(segs.items.len);
            for (segs.items, 0..) |sg, k| {
                const f: f64 = @floatFromInt(k);
                try out.append(a, .{ .curve = sg, .name = .{ .key = id, .t0 = f / n, .t1 = (f + 1) / n } });
            }
        }
        return out.toOwnedSlice(a);
    }

    /// Its profiles as faces (`topo`): the output geometry joined into
    /// closed wires, filled even-odd as `profiles` is, every edge named
    /// after the sketch geometry it is (`edges`), so a face's edges can be
    /// told by what they were drawn as, not by where they come in a list.
    /// Allocated from `a`.
    pub fn faces(s: *const Sketch, a: Allocator) topo.Error![]topo.Face {
        const ch = try topo.closedWires(a, try s.edges(a), 1e-9);
        return topo.facesEvenOdd(a, ch.wires);
    }

    /// Geometry `ids` (removed and unbounded ones left out) as exact
    /// segments, allocated from `a`.
    pub fn segmentsOf(s: *const Sketch, a: Allocator, ids: []const GeomId) Allocator.Error![]geom.Segment {
        var out: std.ArrayList(geom.Segment) = .empty;
        for (ids) |id| {
            if (id >= s.geometry.items.len or s.geometry.items[id].removed) continue;
            try s.appendSegments(a, s.geometry.items[id], &out);
        }
        return out.items;
    }

    /// Segments joined end to end into closed contours (see `profiles`).
    pub const Chained = struct { wires: []geom.Wire, open: usize };

    /// `segs` joined end to end into closed contours (pieces turned round
    /// as they need to be), and how many parts were left that close no
    /// contour. Allocated from `a`.
    pub fn chain(a: Allocator, segs: []const geom.Segment) Allocator.Error!Chained {
        const used = try a.alloc(bool, segs.len);
        @memset(used, false);
        const near = struct {
            fn f(p: Point, q: Point) bool {
                return @abs(p.x - q.x) < 1e-9 and @abs(p.y - q.y) < 1e-9;
            }
        }.f;
        var contours: std.ArrayList(geom.Wire) = .empty;
        var open: usize = 0;
        for (segs, 0..) |first, i| {
            if (used[i]) continue;
            used[i] = true;
            var parts: std.ArrayList(geom.Segment) = .empty;
            try parts.append(a, first);
            var closed = near(first.end(), first.start());
            while (!closed) {
                const end = parts.items[parts.items.len - 1].end();
                const next = for (segs, 0..) |sg, k| {
                    if (used[k]) continue;
                    if (near(sg.start(), end)) break .{ k, sg };
                    if (near(sg.end(), end)) break .{ k, sg.reversed() };
                } else null;
                const nx = next orelse break;
                used[nx[0]] = true;
                try parts.append(a, nx[1]);
                closed = near(nx[1].end(), parts.items[0].start());
            }
            if (!closed) {
                open += parts.items.len;
                continue;
            }
            // Exactly closed: each piece starts where the last ended.
            for (parts.items[1..], 1..) |*sg, k| setStart(sg, parts.items[k - 1].end());
            setEnd(&parts.items[parts.items.len - 1], parts.items[0].start());
            try contours.append(a, .{ .segments = parts.items });
        }
        return .{ .wires = contours.items, .open = open };
    }

    /// A run of segments joined end to end, to be stroked as one path.
    pub const Run = struct { segments: []geom.Segment, closed: bool };

    /// `segs` joined end to end into runs to be stroked as single paths, so
    /// a pen's joins fall at their corners and its caps only at their true
    /// ends: a run goes on through a point where exactly two parts meet
    /// and stops where one, three or more do; what closes on itself is a
    /// closed run. Pieces are turned round as they need to be. Allocated
    /// from `a`.
    pub fn runs(a: Allocator, segs: []const geom.Segment) Allocator.Error![]Run {
        const near = struct {
            fn f(p: Point, q: Point) bool {
                return @abs(p.x - q.x) < 1e-9 and @abs(p.y - q.y) < 1e-9;
            }
        }.f;
        const degree = struct {
            fn f(all: []const geom.Segment, p: Point) usize {
                var n: usize = 0;
                for (all) |sg| {
                    if (near(sg.start(), p)) n += 1;
                    if (near(sg.end(), p)) n += 1;
                }
                return n;
            }
        }.f;
        const used = try a.alloc(bool, segs.len);
        @memset(used, false);
        var out: std.ArrayList(Run) = .empty;
        // First the runs with ends (from a point that is not mid-run), then
        // what is left: loops.
        for ([_]bool{ false, true }) |loops| for (segs, 0..) |sg, i| {
            if (used[i]) continue;
            var first = sg;
            if (!loops) {
                if (degree(segs, sg.start()) != 2) {} else if (degree(segs, sg.end()) != 2) first = sg.reversed() else continue;
            }
            used[i] = true;
            var parts: std.ArrayList(geom.Segment) = .empty;
            try parts.append(a, first);
            var closed = near(first.end(), first.start());
            while (!closed) {
                const end = parts.items[parts.items.len - 1].end();
                if (degree(segs, end) != 2) break;
                const next = for (segs, 0..) |cand, k| {
                    if (used[k]) continue;
                    if (near(cand.start(), end)) break .{ k, cand };
                    if (near(cand.end(), end)) break .{ k, cand.reversed() };
                } else null;
                const nx = next orelse break;
                used[nx[0]] = true;
                try parts.append(a, nx[1]);
                closed = near(nx[1].end(), parts.items[0].start());
            }
            for (parts.items[1..], 1..) |*p, k| setStart(p, parts.items[k - 1].end());
            if (closed) setEnd(&parts.items[parts.items.len - 1], parts.items[0].start());
            try out.append(a, .{ .segments = parts.items, .closed = closed });
        };
        return out.items;
    }

    pub fn setStart(sg: *geom.Segment, p: Point) void {
        switch (sg.*) {
            .conic => |*c| c.p[0] = p,
            .arc => |*a| a.ends[0] = p,
            inline else => |*q| q[0] = p,
        }
    }

    pub fn setEnd(sg: *geom.Segment, p: Point) void {
        switch (sg.*) {
            .conic => |*c| c.p[2] = p,
            .arc => |*a| a.ends[1] = p,
            inline else => |*q| q[q.len - 1] = p,
        }
    }

    /// The first output geometry of `s` (a sketch solved from `drawn`, its
    /// geometry in the same order) that has turned over against the sketch
    /// as drawn: a segment running backwards (its sides crossed, as a
    /// rounded rectangle's are when its corner radius is over half a side),
    /// or an arc whose sweep went round the other way. A sketch solved
    /// inside out: its shape is not the one drawn. Null when none has.
    pub fn turnedOver(s: *const Sketch, drawn: *const Sketch) ?GeomId {
        const n = @min(s.geometry.items.len, drawn.geometry.items.len);
        for (s.geometry.items[0..n], drawn.geometry.items[0..n], 0..) |g, d, i| {
            if (!s.isOutput(g)) continue;
            switch (g.kind) {
                .segment => |sg| {
                    const dg = switch (d.kind) {
                        .segment => |x| x,
                        else => continue,
                    };
                    const p0 = s.val(sg.a);
                    const p1 = s.val(sg.b);
                    const q0 = drawn.val(dg.a);
                    const q1 = drawn.val(dg.b);
                    const dot = (p1.x - p0.x) * (q1.x - q0.x) + (p1.y - p0.y) * (q1.y - q0.y);
                    const ls = std.math.hypot(p1.x - p0.x, p1.y - p0.y);
                    const ld = std.math.hypot(q1.x - q0.x, q1.y - q0.y);
                    if (ls > 1e-9 and ld > 1e-9 and dot < -1e-9 * ls * ld) return @intCast(i);
                },
                .arc => |ar| {
                    const da = switch (d.kind) {
                        .arc => |x| x,
                        else => continue,
                    };
                    const sweep = struct {
                        fn f(sk: *const Sketch, c: Pt, a0: Pt, b0: Pt) f64 {
                            const cc = sk.val(c);
                            const p = sk.val(a0);
                            const q = sk.val(b0);
                            var w = std.math.atan2(q.y - cc.y, q.x - cc.x) - std.math.atan2(p.y - cc.y, p.x - cc.x);
                            if (w <= 0) w += 2 * std.math.pi;
                            return w;
                        }
                    }.f;
                    if (@abs(sweep(s, ar.c, ar.a, ar.b) - sweep(drawn, da.c, da.a, da.b)) > std.math.pi) return @intCast(i);
                },
                else => {},
            }
        }
        return null;
    }

    /// Ellipse `e` as centre + u cos t + v sin t (u, v its semi-axes),
    /// and the range of t it covers: all of it, or counter-clockwise from
    /// its start to its end.
    pub fn ellipseFrame(s: *const Sketch, e: geometry.Ellipse) struct { c: Point, u: Point, v: Point, t0: f64, sweep: f64 } {
        const c = s.val(e.c);
        const m = s.val(e.major);
        const n = s.val(e.minor);
        var u: Point = .{ .x = m.x - c.x, .y = m.y - c.y };
        var v: Point = .{ .x = n.x - c.x, .y = n.y - c.y };
        // Counter-clockwise: v a quarter turn on from u.
        if (u.x * v.y - u.y * v.x < 0) v = .{ .x = -v.x, .y = -v.y };
        if (!(u.x * u.x + u.y * u.y > 0)) u = .{ .x = 1e-9, .y = 0 };
        if (!(v.x * v.x + v.y * v.y > 0)) v = .{ .x = -u.y, .y = u.x };
        const en = e.ends orelse return .{ .c = c, .u = u, .v = v, .t0 = 0, .sweep = 2 * std.math.pi };
        const t0 = ellipseParam(c, u, v, s.val(en[0]));
        var sweep = ellipseParam(c, u, v, s.val(en[1])) - t0;
        if (sweep <= 0) sweep += 2 * std.math.pi;
        return .{ .c = c, .u = u, .v = v, .t0 = t0, .sweep = sweep };
    }

    pub fn val(s: *const Sketch, p: Pt) Point {
        return .{ .x = s.vars.items[p.x], .y = s.vars.items[p.y] };
    }

    /// Geometry `g`'s curves in the sketch: made in its own coordinates,
    /// then mapped by its group's transform (exactly: a circle under a
    /// skew is an exact ellipse, its conics mapped).
    pub fn appendSegments(s: *const Sketch, a: Allocator, g: Geometry, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
        const from = out.items.len;
        try s.appendLocalSegments(a, g, out);
        if (!s.groups.transformed) return;
        const m = s.groups.matrix(g.group);
        for (out.items[from..]) |*sg| sg.* = sg.transformed(m);
    }

    /// Geometry `g`'s curves in its own coordinates (its group's
    /// transform left out).
    pub fn appendLocalSegments(s: *const Sketch, a: Allocator, g: Geometry, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
        switch (g.kind) {
            .segment => |sg| try out.append(a, .{ .line = .{ s.val(sg.a), s.val(sg.b) } }),
            .circle => |c| try out.append(a, .{ .arc = .circle(s.val(c.c), s.vars.items[c.r], 0, 2 * std.math.pi) }),
            .arc => |ar| {
                const c = s.val(ar.c);
                const p0 = s.val(ar.a);
                const p1 = s.val(ar.b);
                const a0 = std.math.atan2(p0.y - c.y, p0.x - c.x);
                var sweep = std.math.atan2(p1.y - c.y, p1.x - c.x) - a0;
                if (sweep <= 0) sweep += 2 * std.math.pi;
                const r = @sqrt((p0.x - c.x) * (p0.x - c.x) + (p0.y - c.y) * (p0.y - c.y));
                var arc: geom.Arc = .circle(c, r, a0, sweep);
                // Its ends exactly on its end points.
                arc.ends = .{ p0, p1 };
                try out.append(a, .{ .arc = arc });
            },
            .ellipse => |e| {
                const k = s.ellipseFrame(e);
                var arc: geom.Arc = .ellipse(k.c, k.u, k.v, k.t0, k.sweep);
                // Its ends exactly on its end points.
                if (e.ends) |en| arc.ends = .{ s.val(en[0]), s.val(en[1]) };
                try out.append(a, .{ .arc = arc });
            },
            .bezier => |bz| try out.append(a, .{ .cubic = s.bezierPoints(bz) }),
            .polar_grid => |pg| try s.polarGridSegments(a, pg, out),
            .tessellation => |t| try tessellation.appendEdges(s, a, t, out),
            .point, .affine, .line, .ray => {},
        }
    }

    /// A polar grid's sections as drawn (`polarGridShape`).
    pub fn polarGridSegments(s: *const Sketch, a: Allocator, pg: geometry.PolarGrid, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
        const v = s.vars.items;
        if (pg.dial) |d| return dialShape(a, s.val(pg.c), .{ v[pg.r[0]], v[pg.r[1]], v[d.small], v[d.label] }, .{ v[pg.t[0]], v[pg.t[1]] }, pg.largeCount(), d.per, out);
        try polarGridShape(a, s.val(pg.c), .{ v[pg.r[0]], v[pg.r[1]] }, .{ v[pg.t[0]], v[pg.t[1]] }, pg.cols, pg.rings, out);
    }

    /// The sketch's box: all its geometry, construction and guides as much
    /// as what is output (Mnemopyx, 2026-12-30: "construction and guide
    /// geometry counts as geometry"). A symmetry guide counts with its
    /// edge. What has no end counts where it matters: a ray at its origin,
    /// a line at its place nearest the middle of the rest (with only lines,
    /// round where a horizontal and a vertical one cross). At least
    /// `min_size` mm each way; null for a sketch with no geometry of its own.
    pub fn box(s: *const Sketch, a: Allocator) Allocator.Error!?Box {
        const min_size = 10.0;
        var b = Box.empty;
        var any = false;
        for (s.geometry.items) |g| {
            if (g.reference or g.removed) continue;
            any = true;
            switch (g.kind) {
                .point => |p| b = b.addPoint(s.val(p)),
                .ray => |r| b = b.addPoint(s.val(r.o)),
                .affine, .line => {},
                else => {
                    var out: std.ArrayList(geom.Segment) = .empty;
                    defer out.deinit(a);
                    try s.appendSegments(a, g, &out);
                    for (out.items) |seg| b = b.join(seg.bounds());
                },
            }
        }
        if (!any) return null;
        for (s.symmetries.items) |*y| if (!y.removed) if (guide.frame(s, y)) |f| {
            b = b.join(f.box());
        };
        if (b.isEmpty()) {
            const tol = 1e-12;
            for (s.geometry.items) |g| {
                if (g.reference or g.removed or g.kind != .line) continue;
                const th = s.vars.items[g.kind.line.theta];
                if (@abs(@cos(th)) > tol) continue; // not horizontal
                const y = s.vars.items[g.kind.line.rho] / @sin(th);
                for (s.geometry.items) |g2| {
                    if (g2.reference or g2.removed or g2.kind != .line) continue;
                    const t2 = s.vars.items[g2.kind.line.theta];
                    if (@abs(@sin(t2)) > tol) continue; // not vertical
                    b = b.addPoint(.{ .x = s.vars.items[g2.kind.line.rho] / @cos(t2), .y = y });
                }
            }
            if (b.isEmpty()) b = b.addPoint(.{ .x = 0, .y = 0 });
        }
        const mid: Point = .{ .x = (b.x0 + b.x1) / 2, .y = (b.y0 + b.y1) / 2 };
        for (s.geometry.items) |g| {
            if (g.reference or g.removed or g.kind != .line) continue;
            const n: Point = .{ .x = @cos(s.vars.items[g.kind.line.theta]), .y = @sin(s.vars.items[g.kind.line.theta]) };
            const off = s.vars.items[g.kind.line.rho] - (n.x * mid.x + n.y * mid.y);
            b = b.addPoint(.{ .x = mid.x + off * n.x, .y = mid.y + off * n.y });
        }
        if (b.width() < min_size) {
            const m = (b.x0 + b.x1) / 2;
            b.x0 = @min(b.x0, m - min_size / 2);
            b.x1 = @max(b.x1, m + min_size / 2);
        }
        if (b.height() < min_size) {
            const m = (b.y0 + b.y1) / 2;
            b.y0 = @min(b.y0, m - min_size / 2);
            b.y1 = @max(b.y1, m + min_size / 2);
        }
        return b;
    }
};

test {
    _ = dual;
    _ = solver;
    _ = expr;
    _ = @import("tests.zig");
    _ = @import("origin.zig");
    _ = @import("block.zig");
    _ = arrays;
    _ = polygon;
    _ = caption;
    _ = connector;
    _ = composite;
    _ = library;
    _ = fillet;
    _ = outline;
    _ = trim;
    _ = sets;
    _ = symmetry;
    _ = copying;
    _ = linked;
    _ = clips;
    _ = guide;
    _ = offset;
    _ = pieces;
    _ = enclosed;
    _ = tessellation;
    _ = wires;
    _ = face;
    _ = from_path;
}

/// Where `q` is round the ellipse centre + u cos t + v sin t (u, v at
/// right angles): its t (the eccentric anomaly).
pub fn ellipseParam(c: Point, u: Point, v: Point, q: Point) f64 {
    const d: Point = .{ .x = q.x - c.x, .y = q.y - c.y };
    const x = (d.x * u.x + d.y * u.y) / (u.x * u.x + u.y * u.y);
    const y = (d.x * v.x + d.y * v.y) / (v.x * v.x + v.y * v.y);
    return std.math.atan2(y, x);
}

/// A sketch's parameters and expressions being worked out (`expr.reader`):
/// each parameter once, when first named.
const Live = struct {
    s: *const Sketch,
    a: Allocator,
    params: []State = &.{},
    /// Texts the values above hold: the reader's go with its next call.
    kept: std.ArrayList([]const u8) = .empty,

    const State = union(enum) { todo, working, done: expr.Error!expr.Value };

    fn init(s: *const Sketch, a: Allocator) Live {
        return .{ .s = s, .a = a };
    }

    fn deinit(l: *Live) void {
        for (l.kept.items) |t| l.a.free(t);
        l.kept.deinit(l.a);
        l.a.free(l.params);
    }

    fn names(l: *Live) expr.Names {
        return .{ .ctx = l, .get = get };
    }

    fn get(ctx: *anyopaque, name: []const u8) expr.Error!?expr.Value {
        const l: *Live = @ptrCast(@alignCast(ctx));
        for (l.s.params.items, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return try l.param(i, p.expr);
        // A named dimension: what it measures now (a reference
        // dimension's value follows the geometry, external geometry's
        // too), mm or degrees.
        if (name.len > 0) for (l.s.constraints.items) |c| if (c.isDimension() and std.mem.eql(u8, c.name, name)) {
            const v = l.s.measure(c) orelse return null;
            return switch (c.kind) {
                .angle, .joint_angle => .{ .ang = v * 180 / std.math.pi },
                else => .{ .len = v },
            };
        };
        return if (l.s.outsideValue(name)) |v| .{ .num = v } else null;
    }

    /// Parameter `i`'s value, its text `text`.
    fn param(l: *Live, i: usize, text: []const u8) expr.Error!expr.Value {
        if (l.params.len == 0) {
            l.params = l.a.alloc(State, l.s.params.items.len) catch return error.Domain;
            @memset(l.params, .todo);
        }
        switch (l.params[i]) {
            .done => |v| return v,
            .working => return error.Cycle,
            .todo => {},
        }
        l.params[i] = .working;
        var v = expr.value(text, l.names());
        if (v) |x| switch (x) {
            .text => |t| v = if (l.keep(t)) |k| .{ .text = k } else |_| error.Domain,
            else => {},
        } else |_| {}
        l.params[i] = .{ .done = v };
        return v;
    }

    fn keep(l: *Live, text: []const u8) Allocator.Error![]const u8 {
        const t = try l.a.dupe(u8, text);
        errdefer l.a.free(t);
        try l.kept.append(l.a, t);
        return t;
    }

    fn eval(l: *Live, text: []const u8) expr.Error!f64 {
        return expr.number(try expr.value(text, l.names()));
    }
};

test "sketch: parameters and dimensions take units (2in, 90°): worked in mm and degrees" {
    constraint.test_reader.use();
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Sketch = .{};
    try s.setParam(a, "w", "1in + 2mm");
    try s.setParam(a, "turn", "45deg * 2");
    try t.expectApproxEqAbs(27.4, try s.paramValue("w"), 1e-9);
    try t.expectApproxEqAbs(90, try s.paramValue("turn"), 1e-9);
    try t.expectApproxEqAbs(54.8, try s.evalExpr("w * 2"), 1e-9);
}

test "sketch: a named dimension is a value expressions use (what it measures), with plain numbers" {
    constraint.test_reader.use();
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Sketch = .{};
    try s.setParam(a, "w", "1in + 2");
    try t.expectApproxEqAbs(27.4, try s.paramValue("w"), 1e-9);
    const p = try s.addPoint(a, .{ .x = 0, .y = 0 }, false);
    const q = try s.addPoint(a, .{ .x = 30, .y = 40 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = p }, .b = .{ .geom = q }, .value = 50 } }, .driving = false, .name = "span" });
    try s.setParam(a, "half", "span / 2 + 1mm");
    try t.expectApproxEqAbs(26, try s.paramValue("half"), 1e-9);
}

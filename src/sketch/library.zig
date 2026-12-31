//! Library objects with parameters (the owner, 2026-11-28; blueprint
//! "Library objects with parameters"). One tool or one library call makes
//! one object: a sealed group (`lib/zparades/constraint/group.zig`) of kind
//! `library`, its type named by a string (`round-rect`), holding its
//! geometry and the constraints of its contract, and a list of parameters.
//!
//! A parameter is not a constraint: it is a measurement over the object's
//! own geometry, written as a dimension (`group.Param.measure`). Read
//! (`value`), it measures the geometry as it is now. Applied (`apply`), it
//! holds that dimension at the value for one solve, the object's other
//! parameters held where they are, then lets go, as a drag holds a point:
//! the geometry moves the least it can, the contract keeps the shape, and
//! afterwards the object is as free to be dragged as before. A size the
//! user wants held is an ordinary dimension; a value one of those will not
//! let a parameter take is refused (`error.Conflict`), the geometry as it
//! was.
//!
//! Everything here works on any library object through the generic
//! interface (its parameters, its group), knowing nothing of its type, so
//! a type an older Graven does not know can still be measured, applied,
//! dragged and exploded. Only the builders (`addRoundRect`) know a type.
//!
//! Explode (`explode`) removes the object level and its parameters
//! entirely: its geometry and constraints stay, ordinary and editable,
//! every distance and angle as it was.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Constraint = root.Constraint;
const PointRef = root.PointRef;
const group = root.group;
const GroupId = group.GroupId;
const Param = group.Param;

pub const Error = root.Error || group.Error || error{ NotAnObject, Conflict };

/// A library object's group, or `NotAnObject`.
pub fn object(s: *const Sketch, id: GroupId) Error!*group.Group {
    const g = try s.groups.get(id);
    if (g.kind != .library) return error.NotAnObject;
    return g;
}

/// Whether group `id` is a library object.
pub fn isObject(s: *const Sketch, id: GroupId) bool {
    _ = object(s, id) catch return false;
    return true;
}

/// What dimension `c` measures now: a length (never negative) in mm, or
/// an angle in radians. Null when it names geometry no longer there.
pub fn measure(s: *const Sketch, c: Constraint) ?f64 {
    // A direction: from the x axis, counter-clockwise, in [0, 2 pi).
    if (c.kind == .direction) {
        const d = c.kind.direction;
        const p = s.point(d.a) catch return null;
        const q = s.point(d.b) catch return null;
        const t = std.math.atan2(q.y - p.y, q.x - p.x);
        // Just under zero (a solved 0 degrees) reads as 0, not 360.
        if (t < 0 and t > -1e-9) return 0;
        return if (t < 0) t + 2 * std.math.pi else t;
    }
    const v = s.measure(c) orelse return null;
    return switch (c.kind) {
        .angle => v,
        else => @abs(v),
    };
}

/// Parameter `pid` of object `id`, as the geometry measures it now.
pub fn value(s: *const Sketch, id: GroupId, pid: u32) Error!f64 {
    const g = try object(s, id);
    const p = g.param(pid) orelse return error.NoSuchParameter;
    return measure(s, p.measure) orelse error.NoSuchGeometry;
}

/// The sides of object `id` (segments) now run backwards against the
/// values `before`, into `buf`.
pub fn reversedSides(s: *const Sketch, id: GroupId, before: []const f64, buf: []GeomId) []GeomId {
    const g = object(s, id) catch return buf[0..0];
    if (g.geometry.items.len < 2) return buf[0..0];
    const v = s.vars.items;
    var n: usize = 0;
    for (g.geometry.items) |m| switch (s.geometry.items[m].kind) {
        .segment => |sg| {
            const nx = v[sg.b.x] - v[sg.a.x];
            const ny = v[sg.b.y] - v[sg.a.y];
            const ox = before[sg.b.x] - before[sg.a.x];
            const oy = before[sg.b.y] - before[sg.a.y];
            const ol = @sqrt(ox * ox + oy * oy);
            if (ol > 0 and (nx * ox + ny * oy) / ol < -1e-7 and n < buf.len) {
                buf[n] = m;
                n += 1;
            }
        },
        else => {},
    };
    return buf[0..n];
}

/// Whether a side (segment) of object `id` has (next to) no length: a
/// round-rect whose height is twice its radius is not one its constraints
/// can hold (its sides' directions are gone).
pub fn sideOfNoLength(s: *const Sketch, id: GroupId) bool {
    const g = object(s, id) catch return false;
    if (g.geometry.items.len < 2) return false;
    const v = s.vars.items;
    for (g.geometry.items) |m| switch (s.geometry.items[m].kind) {
        .segment => |sg| {
            const dx = v[sg.b.x] - v[sg.a.x];
            const dy = v[sg.b.y] - v[sg.a.y];
            if (dx * dx + dy * dy < 1e-8) return true;
        },
        else => {},
    };
    return false;
}

/// `held` for other modules (the sketch's held solve).
pub fn heldAt(s: *const Sketch, c: Constraint, v: f64) Constraint {
    return held(s, c, v);
}

/// Whether object `id` is turned inside out against the values `before`
/// (`turnedOver`), or, a round-rect, has a corner turned the other way (its
/// arc's sweep across a half turn): not the object (Mnemopyx 2026-12-21: a
/// round-rect is by definition convex).
pub fn turnedOverSince(s: *const Sketch, id: GroupId, before: []const f64) bool {
    const g = object(s, id) catch return false;
    if (g.geometry.items.len < 2) return false;
    if (turnedOver(s, g, before)) return true;
    if (!std.mem.eql(u8, g.typeName(), round_rect)) return false;
    const v = s.vars.items;
    for (g.geometry.items) |m| switch (s.geometry.items[m].kind) {
        .arc => |ar| {
            const sw = struct {
                fn f(x: []const f64, r: anytype) f64 {
                    const ax = x[r.a.x] - x[r.c.x];
                    const ay = x[r.a.y] - x[r.c.y];
                    const bx = x[r.b.x] - x[r.c.x];
                    const by = x[r.b.y] - x[r.c.y];
                    var t = std.math.atan2(ax * by - ay * bx, ax * bx + ay * by);
                    if (t < 0) t += 2 * std.math.pi;
                    return t;
                }
            }.f;
            if ((sw(before, ar) < std.math.pi) != (sw(v, ar) < std.math.pi)) return true;
        },
        else => {},
    };
    return false;
}

/// Dimension `c` held at `v`: a driving constraint for one solve, on the
/// side its points are on now (a distance to a line has one).
fn held(s: *const Sketch, c: Constraint, v: f64) Constraint {
    var k = c;
    k.driving = true;
    k.expr = "";
    // Held in its object's own coordinates (before its transform): the
    // group its parameter measures in.
    switch (k.kind) {
        .angle => |*d| d.value = v,
        // (But a direction, which is measured as drawn, from the sketch's x
        // axis: a slot turned spun at every solve.)
        .direction => |*d| {
            d.value = v;
            k.group = group.none;
        },
        .line_distance => |*d| {
            d.value = @abs(v);
            d.side = 1;
            const now = s.measure(k) orelse 0;
            d.side = if (now < 0) -1 else 1;
        },
        inline .distance_x, .distance_y => |*d| {
            d.value = @abs(v);
            d.side = 1;
            const now = s.measure(k) orelse 0;
            d.side = if (now < 0) -1 else 1;
        },
        inline .distance, .radius, .diameter => |*d| d.value = @abs(v),
        else => {},
    }
    return k;
}

/// Applies parameter `pid` of object `id` at `v` (mm, or radians): the
/// object's geometry changed the least it can to measure that, its other
/// parameters held as they are, for one solve; nothing is held after.
/// When the sketch's constraints will not let it (a dimension the user
/// placed holds that size), `error.Conflict` and nothing changes.
/// `a` is the sketch's allocator, `gpa` scratch.
pub fn apply(s: *Sketch, a: Allocator, gpa: Allocator, id: GroupId, pid: u32, v: f64) Error!void {
    const g = try object(s, id);
    const p = g.param(pid) orelse return error.NoSuchParameter;
    if (!std.math.isFinite(v)) return error.WrongKind;
    if (p.dimension == .length and !(v > 0)) return error.Negative;
    const saved = try gpa.dupe(f64, s.vars.items);
    defer gpa.free(saved);
    const n0 = s.constraints.items.len;
    defer s.constraints.shrinkRetainingCapacity(n0);
    for (g.paramList()) |q| {
        if (q.id == pid) continue;
        const now = measure(s, q.measure) orelse continue;
        try s.constraints.append(a, held(s, q.measure, now));
    }
    try s.constraints.append(a, held(s, p.measure, v));
    // A curve's own object (a circle, an arc, an ellipse) keeps its
    // centre where it is: turned or resized about it.
    if (g.geometry.items.len == 1) {
        const c: PointRef = .{ .geom = g.geometry.items[0], .role = .centre };
        if (s.point(c)) |at| try s.constraints.append(a, .{ .kind = .{ .fixed = .{ .p = c, .at = at } } }) else |_| {}
    }
    const res = try root.solver.solve(s, gpa);
    s.constraints.shrinkRetainingCapacity(n0);
    if (!res.solved or turnedOver(s, g, saved)) {
        @memcpy(s.vars.items, saved);
        return error.Conflict;
    }
    _ = try s.solve(gpa);
}

/// Whether any of object `g`'s sides now runs the other way from how it
/// ran with the values `before`: a shape turned inside out to take a
/// value (a corner rounder than its sides are long) is not the object.
fn turnedOver(s: *const Sketch, g: *const group.Group, before: []const f64) bool {
    const v = s.vars.items;
    for (g.geometry.items) |m| switch (s.geometry.items[m].kind) {
        .segment => |sg| {
            const nx = v[sg.b.x] - v[sg.a.x];
            const ny = v[sg.b.y] - v[sg.a.y];
            const ox = before[sg.b.x] - before[sg.a.x];
            const oy = before[sg.b.y] - before[sg.a.y];
            // Along the old direction, past nothing by more than a hair (a
            // side shrunk to nothing, as a round-rect's is at the height of
            // its corners, is not turned over).
            const ol = @sqrt(ox * ox + oy * oy);
            if (ol > 0 and (nx * ox + ny * oy) / ol < -1e-7) return true;
        },
        else => {},
    };
    return false;
}

/// Explodes object `id`: the object level and its parameters go; its
/// geometry and constraints stay where they are, ordinary (editable,
/// removable one by one), every value as it was.
pub fn explode(s: *Sketch, a: Allocator, id: GroupId) Error!void {
    // A symmetry's copies or an offset's parallels, unlinked
    // (`symmetry.sync` lets them go).
    const kind = (try s.groups.get(id)).kind;
    if (kind == .linked) return apart(root.linked.explode(s, a, id));
    if (kind != .symmetry and kind != .offset and kind != .plain) _ = try object(s, id);
    try apart(root.linked.letGo(s, a, id));
    // Turned or sized as a whole: its geometry put where it is drawn.
    if (!std.meta.eql(s.groups.matrix(id), geom.Affine.identity)) return apart(root.linked.settle(s, a, id));
    try s.ungroup(a, id);
}

fn apart(r: root.composite.Error!void) Error!void {
    return r catch |e| switch (e) {
        error.TooFewBindPoints => error.Conflict,
        else => |x| x,
    };
}

// Transforms ---------------------------------------------------------------------

/// Sets object `id`'s transform (the owner, 2026-11-29): any 2D matrix
/// over its geometry as it is, about its centre (its box's, taken the
/// first time it is given one). Its own constraints and parameters act on
/// its geometry before the transform; constraints from it to anything
/// outside see it transformed. Nothing of its geometry changes, so a
/// transform changed again and again loses nothing.
///
/// Its shape is its own: when something outside holds it (a side held
/// level, an edge to a line) so that the transform could only be met by
/// reshaping or turning back its geometry, nothing changes and it is a
/// Conflict.
pub fn setTransform(s: *Sketch, a: Allocator, gpa: Allocator, id: GroupId, xf: geom.Transform) Error!void {
    const g = try s.groups.get(id);
    if (!xf.valid()) return error.Conflict;
    // A symmetry's copies stand where their originals put them; and
    // copies of a circle skewed are not circles.
    // Nor do parallels to a skewed one stay parallel.
    if (g.kind == .symmetry or g.kind == .guide or g.kind == .offset or g.kind == .linked or (!xf.similar() and (root.symmetry.copies(s, id) or root.offset.follows(s, id)))) return error.Conflict;
    const old_xf = g.xf;
    const old_frame = g.frame;
    const old_shift = g.shift;
    // About the object's middle as it is now (its geometry may have moved
    // since it was last transformed), its drawing kept.
    s.groups.reanchor(id, try pivotOf(s, a, id)) catch return error.Conflict;
    const pivot: ?Point = null;
    const before = try shapeOf(s, a, id);
    defer a.free(before);
    const vars = try a.dupe(f64, s.vars.items);
    defer a.free(vars);
    s.groups.setTransform(id, xf, pivot) catch return error.Conflict;
    // Solved with the object's own unknowns held: what is joined to it
    // from outside follows it, never the reverse.
    var held_vars: std.ArrayList(root.geometry.VarId) = .empty;
    defer held_vars.deinit(a);
    {
        var ids: std.ArrayList(GeomId) = .empty;
        defer ids.deinit(a);
        s.groups.internalGeometry(a, id, &ids) catch return error.Conflict;
        var buf: [10]root.geometry.VarId = undefined;
        for (ids.items) |gi| for (s.varsOf(s.geometry.items[gi], &buf)) |v| if (!s.fixed.items[v]) {
            try held_vars.append(a, v);
            s.fixed.items[v] = true;
        };
    }
    const res = s.solve(gpa) catch null;
    for (held_vars.items) |v| s.fixed.items[v] = false;
    const after = try shapeOf(s, a, id);
    defer a.free(after);
    const same = before.len == after.len and for (before, after) |p, q| {
        if (@abs(p.x - q.x) > 1e-7 or @abs(p.y - q.y) > 1e-7) break false;
    } else true;
    const solved = if (res) |r| r.solved else false;
    if (!same or !solved) {
        @memcpy(s.vars.items[0..vars.len], vars);
        const gg = try s.groups.get(id);
        gg.frame = old_frame;
        gg.shift = old_shift;
        s.groups.setTransform(id, old_xf, null) catch {};
        return error.Conflict;
    }
}

/// Chooses the point object `id` turns about (null: its middle). Its
/// drawing is unchanged; the next transform turns about it.
pub fn setPivot(s: *Sketch, id: GroupId, r: ?root.geometry.PointRef) Error!void {
    if (r) |ref| _ = try s.point(ref);
    const g = try s.groups.get(id);
    g.pivot = r;
}

/// Object `id`'s geometry in its own coordinates, up to a move: each
/// curve's ends less the first's start.
fn shapeOf(s: *const Sketch, a: Allocator, id: GroupId) Error![]Point {
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    s.groups.internalGeometry(a, id, &ids) catch return error.Conflict;
    var segs: std.ArrayList(geom.Segment) = .empty;
    defer segs.deinit(a);
    for (ids.items) |gi| try s.appendLocalSegments(a, s.geometry.items[gi], &segs);
    const out = try a.alloc(Point, segs.items.len * 2);
    if (segs.items.len == 0) return out;
    const o = segs.items[0].start();
    for (segs.items, 0..) |sg, i| {
        const p = sg.start();
        const q = sg.end();
        out[2 * i] = .{ .x = p.x - o.x, .y = p.y - o.y };
        out[2 * i + 1] = .{ .x = q.x - o.x, .y = q.y - o.y };
    }
    return out;
}

/// What object `id` turns about, in its own coordinates: the point chosen
/// for it (`setPivot`), else its box's centre, as they are now
/// (`setTransform` moves the pivot there, the drawing kept).
pub fn pivotOf(s: *const Sketch, a: Allocator, id: GroupId) Error!Point {
    const g = try s.groups.get(id);
    // A point chosen: where it is now, in the object's own coordinates.
    if (g.pivot) |r| chosen: {
        const p = s.point(r) catch break :chosen;
        const inv = s.groups.matrix(id).inverse() orelse break :chosen;
        return inv.apply(p);
    }
    var segs: std.ArrayList(geom.Segment) = .empty;
    defer segs.deinit(a);
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    s.groups.internalGeometry(a, id, &ids) catch return error.Conflict;
    var b: geom.Box = .empty;
    for (ids.items) |gi| {
        segs.clearRetainingCapacity();
        try s.appendLocalSegments(a, s.geometry.items[gi], &segs);
        for (segs.items) |sg| b = b.join(sg.bounds());
        switch (s.geometry.items[gi].kind) {
            .point => |q| {
                const v = s.val(q);
                b = b.addPoint(v);
            },
            else => {},
        }
    }
    if (b.isEmpty()) return .{ .x = g.frame.x, .y = g.frame.y };
    return .{ .x = (b.x0 + b.x1) / 2, .y = (b.y0 + b.y1) / 2 };
}

// Round-rect --------------------------------------------------------------------

/// How a round-rect is placed (the owner, 2026-11-28): about a centre, a
/// point of it that stays in its middle (mirror symmetry), from that to a
/// corner; or by two opposite corners.
pub const RoundRectVariant = enum { centre, corners };

pub const round_rect = "round-rect";

/// Its members, in the order made: the four sides and corner arcs round
/// counter-clockwise from the bottom side (its first), then (about a
/// centre) the centre point, or (from a corner) that corner.
pub const RoundRect = struct {
    pub const bottom = 0;
    pub const right = 2;
    pub const top = 4;
    pub const left = 6;
    /// The corner arcs: after the bottom, right, top and left sides.
    pub const arcs = [4]u32{ bottom_right, top_right, top_left, bottom_left };
    pub const bottom_right = 1;
    pub const top_right = 3;
    pub const top_left = 5;
    pub const bottom_left = 7;
    pub const centre = 8;
    /// Drawn from a corner (`Group.corner`): that corner.
    pub const corner = 8;
};

/// The box a round-rect's two clicks give: `p0` its centre and `p1` a
/// corner, or two opposite corners.
pub fn roundRectBox(variant: RoundRectVariant, p0: Point, p1: Point) geom.Box {
    return switch (variant) {
        .centre => blk: {
            const dx = @abs(p1.x - p0.x);
            const dy = @abs(p1.y - p0.y);
            break :blk .{ .x0 = p0.x - dx, .x1 = p0.x + dx, .y0 = p0.y - dy, .y1 = p0.y + dy };
        },
        .corners => .{ .x0 = @min(p0.x, p1.x), .x1 = @max(p0.x, p1.x), .y0 = @min(p0.y, p1.y), .y1 = @max(p0.y, p1.y) },
    };
}

/// The radius a new round-rect's corners start at: a fifth of its shorter
/// side.
pub fn startRadius(b: geom.Box) f64 {
    return @min(b.width(), b.height()) / 5;
}

/// A round-rect's outline in box `b` with corner radius `r`, for drawing
/// it while it is placed.
pub fn roundRectShape(a: Allocator, b: geom.Box, r_in: f64, out: *std.ArrayList(geom.Segment)) Allocator.Error!void {
    const r = std.math.clamp(r_in, 0, @min(b.width(), b.height()) / 2);
    const x0 = b.x0;
    const x1 = b.x1;
    const y0 = b.y0;
    const y1 = b.y1;
    const pi = std.math.pi;
    var buf: [4]geom.Segment = undefined;
    try out.append(a, .{ .line = .{ .{ .x = x0 + r, .y = y0 }, .{ .x = x1 - r, .y = y0 } } });
    try out.appendSlice(a, geom.arc(.{ .x = x1 - r, .y = y0 + r }, r, -pi / 2.0, pi / 2.0, &buf));
    try out.append(a, .{ .line = .{ .{ .x = x1, .y = y0 + r }, .{ .x = x1, .y = y1 - r } } });
    try out.appendSlice(a, geom.arc(.{ .x = x1 - r, .y = y1 - r }, r, 0, pi / 2.0, &buf));
    try out.append(a, .{ .line = .{ .{ .x = x1 - r, .y = y1 }, .{ .x = x0 + r, .y = y1 } } });
    try out.appendSlice(a, geom.arc(.{ .x = x0 + r, .y = y1 - r }, r, pi / 2.0, pi / 2.0, &buf));
    try out.append(a, .{ .line = .{ .{ .x = x0, .y = y1 - r }, .{ .x = x0, .y = y0 + r } } });
    try out.appendSlice(a, geom.arc(.{ .x = x0 + r, .y = y0 + r }, r, pi, pi / 2.0, &buf));
}

/// Adds a round-rect (the owner, 2026-11-28) in box `b`, corner radius `r`
/// (0: `startRadius`), about a centre point or not (`variant`): four sides
/// and four corner arcs as one library object. Its contract: each arc
/// joined to the sides either side of it and tangent to them (its
/// radius normal to each at their shared end), the arcs'
/// radii equal, three corners square (the fourth follows); about a centre,
/// the centre midway between opposite sides' ends. Its parameters `w`
/// (side to side), `h` (bottom to top) and `r` (corner radius). Held
/// level by its bottom side parallel to the sketch's x axis: a constraint
/// outside the object, removable to turn it.
pub fn addRoundRect(s: *Sketch, a: Allocator, variant: RoundRectVariant, b: geom.Box, r_in: f64, construction: bool) Error!GroupId {
    return addRoundRectFrom(s, a, variant, b, r_in, construction, null);
}

/// `corner`: the corner it is drawn from, its origin, kept as a
/// construction point where its two sides would meet.
pub fn addRoundRectFrom(s: *Sketch, a: Allocator, variant: RoundRectVariant, b: geom.Box, r_in: f64, construction: bool, corner: ?group.Corner) Error!GroupId {
    if (!(b.width() > 0) or !(b.height() > 0)) return error.WrongKind;
    const r = if (r_in > 0) @min(r_in, @min(b.width(), b.height()) / 2) else startRadius(b);
    if (!(r > 0)) return error.WrongKind;
    const x0 = b.x0;
    const x1 = b.x1;
    const y0 = b.y0;
    const y1 = b.y1;
    const first = s.geometry.items.len;
    _ = try s.addSegment(a, .{ .x = x0 + r, .y = y0 }, .{ .x = x1 - r, .y = y0 }, construction);
    _ = try s.addArc(a, .{ .x = x1 - r, .y = y0 + r }, .{ .x = x1 - r, .y = y0 }, .{ .x = x1, .y = y0 + r }, construction);
    _ = try s.addSegment(a, .{ .x = x1, .y = y0 + r }, .{ .x = x1, .y = y1 - r }, construction);
    _ = try s.addArc(a, .{ .x = x1 - r, .y = y1 - r }, .{ .x = x1, .y = y1 - r }, .{ .x = x1 - r, .y = y1 }, construction);
    _ = try s.addSegment(a, .{ .x = x1 - r, .y = y1 }, .{ .x = x0 + r, .y = y1 }, construction);
    _ = try s.addArc(a, .{ .x = x0 + r, .y = y1 - r }, .{ .x = x0 + r, .y = y1 }, .{ .x = x0, .y = y1 - r }, construction);
    _ = try s.addSegment(a, .{ .x = x0, .y = y1 - r }, .{ .x = x0, .y = y0 + r }, construction);
    _ = try s.addArc(a, .{ .x = x0 + r, .y = y0 + r }, .{ .x = x0, .y = y0 + r }, .{ .x = x0 + r, .y = y0 }, construction);
    if (variant == .centre) _ = try s.addPoint(a, .{ .x = (x0 + x1) / 2, .y = (y0 + y1) / 2 }, true);
    const from = if (variant == .corners) corner else null;
    if (from) |c| _ = try s.addPoint(a, .{
        .x = if (c == .bottom_left or c == .top_left) x0 else x1,
        .y = if (c == .bottom_left or c == .bottom_right) y0 else y1,
    }, true);
    const at = struct {
        fn f(base: usize, k: u32) GeomId {
            return @intCast(base + k);
        }
    }.f;
    for (0..4) |i| {
        const side = at(first, @intCast(2 * i));
        const arc = at(first, @intCast(2 * i + 1));
        const next = at(first, @intCast((2 * i + 2) % 8));
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = side, .role = .end }, .{ .geom = arc, .role = .start } } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = arc, .role = .end }, .{ .geom = next, .role = .start } } } });
        // Tangent where they join: the arc's radius to each end normal
        // to the side there.
        _ = try s.addConstraint(a, .{ .kind = .{ .normal = .{ .from = .{ .geom = arc, .role = .centre }, .to = .{ .geom = arc, .role = .start }, .line = side } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .normal = .{ .from = .{ .geom = arc, .role = .centre }, .to = .{ .geom = arc, .role = .end }, .line = next } } });
    }
    const arcs = RoundRect.arcs;
    for (arcs[1..]) |k| _ = try s.addConstraint(a, .{ .kind = .{ .equal = .{ .a = at(first, arcs[0]), .b = at(first, k) } } });
    // Three corners square; the fourth follows from them (stated, it
    // would be redundant).
    for (0..3) |i| _ = try s.addConstraint(a, .{ .kind = .{ .perpendicular = .{ .a = at(first, @intCast(2 * i)), .b = at(first, @intCast(2 * i + 2)) } } });
    if (variant == .centre) {
        // The centre midway between the bottom side's start and the top
        // side's: with the sides square and the corners equal, in the
        // middle of the whole, which is mirrored about it.
        _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{
            .p = .{ .geom = at(first, RoundRect.bottom), .role = .start },
            .q = .{ .geom = at(first, RoundRect.top), .role = .start },
            .point = .{ .geom = at(first, RoundRect.centre), .role = .point },
        } } });
    }
    if (from) |c| for ([_]u32{
        if (c == .bottom_left or c == .top_left) RoundRect.left else RoundRect.right,
        if (c == .bottom_left or c == .bottom_right) RoundRect.bottom else RoundRect.top,
    }) |side| {
        _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = .{ .geom = at(first, RoundRect.corner), .role = .point }, .on = at(first, side) } } });
    };
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    for (first..s.geometry.items.len) |g| try ids.append(a, @intCast(g));
    const id = try s.makeGroup(a, ids.items, &.{}, .library, true);
    try s.groups.setTypeName(a, id, round_rect);
    s.groups.list.items[id].corner = from;
    try s.groups.setProp(a, id, "construction", if (construction) 1 else 0);
    _ = try s.groups.addParam(a, id, "w", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = at(first, RoundRect.right), .role = .start }, .line = at(first, RoundRect.left), .value = 0 } } });
    _ = try s.groups.addParam(a, id, "h", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = at(first, RoundRect.top), .role = .start }, .line = at(first, RoundRect.bottom), .value = 0 } } });
    _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .radius = .{ .g = at(first, arcs[0]), .value = 0 } } });
    // Level: outside the object (it names the sketch's axis), so it can
    // be removed to turn it.
    _ = try s.addConstraint(a, .{ .kind = .{ .parallel = .{ .a = at(first, RoundRect.bottom), .b = root.h_axis } } });
    return id;
}

/// For a drag of points `holds`: each library object they are in keeps
/// the parameters that measure none of the dragged geometry (the owner,
/// 2026-11-29: a round-rect's side dragged out changes its width only,
/// its height and corners kept). Appended to the sketch's constraints for
/// the drag's solve; the caller takes them off.
pub fn holdUntouched(s: *Sketch, a: Allocator, holds: []const Sketch.Hold) Error!void {
    var done: [8]GroupId = undefined;
    var nd: usize = 0;
    for (holds) |h| {
        if (h.p.geom >= s.geometry.items.len) continue;
        const at = s.groups.objectOf(s.geometry.items[h.p.geom].group);
        if (at == group.none or !isObject(s, at)) continue;
        if (std.mem.indexOfScalar(GroupId, done[0..nd], at) != null) continue;
        if (nd < done.len) {
            done[nd] = at;
            nd += 1;
        }
        const g = try object(s, at);
        for (g.paramList()) |q| {
            const touched = for (holds) |o| {
                if (root.refersTo(q.measure, o.p.geom)) break true;
            } else false;
            if (touched) continue;
            const now = measure(s, q.measure) orelse continue;
            try s.constraints.append(a, held(s, q.measure, now));
        }
    }
}

/// A parameter a drag of point `p` of object `id` sets (the owner,
/// 2026-11-29: a round-rect's corner radius changes when the centre of a
/// corner arc is dragged), and the value that brings `p` nearest `to`
/// (sketch coordinates): its corner and sides stay. Null: the point
/// drags as any point does.
pub fn dragParam(s: *const Sketch, id: GroupId, p: PointRef, to: Point) ?struct { param: u32, value: f64 } {
    const g = object(s, id) catch return null;
    if (!std.mem.eql(u8, g.typeName(), round_rect)) return null;
    if (p.role != .centre) return null;
    const items = g.geometry.items;
    if (items.len < 8) return null;
    const first = items[0];
    const is_arc = for (RoundRect.arcs) |k| {
        if (p.geom == first + k) break true;
    } else false;
    if (!is_arc) return null;
    const pr = g.paramNamed("r") orelse return null;
    const c = s.point(p) catch return null;
    const a = s.point(.{ .geom = p.geom, .role = .start }) catch return null;
    const b = s.point(.{ .geom = p.geom, .role = .end }) catch return null;
    // The corner the arc rounds: c + (a - c) + (b - c); the centre slides
    // along the diagonal from it, r along each side.
    const u: Point = .{ .x = a.x + b.x - 2 * c.x, .y = a.y + b.y - 2 * c.y };
    const k: Point = .{ .x = c.x + u.x, .y = c.y + u.y };
    const uu = u.x * u.x + u.y * u.y;
    if (!(uu > 0)) return null;
    const r_now = measure(s, pr.measure) orelse return null;
    // u is r (sketch scale) times the diagonal's unit pair: t of it.
    const t = ((k.x - to.x) * u.x + (k.y - to.y) * u.y) / uu;
    var r = t * r_now;
    // No larger than half the shorter side, nor nothing.
    var most = std.math.inf(f64);
    for ([_][]const u8{ "w", "h" }) |n| if (g.paramNamed(n)) |q| {
        if (measure(s, q.measure)) |v| most = @min(most, v / 2);
    };
    r = @max(@min(r, most * 0.999), r_now * 0.001 + 1e-3);
    return .{ .param = pr.id, .value = r };
}

// Rectangle ---------------------------------------------------------------------

pub const rect_type = "rect";

/// A plain rectangle's members: its sides in order, then (about a centre)
/// its centre point.
pub const Rect = struct {
    pub const bottom = 0;
    pub const right = 1;
    pub const top = 2;
    pub const left = 3;
    pub const centre = 4;
};

/// Adds a rectangle as a library object (the owner, 2026-11-28): four
/// sides joined end to end, three corners square (the fourth follows);
/// about a centre (variant `centre`), a centre point midway between
/// opposite corners, so it is mirrored about it. Parameters `w` and `h`.
/// Held level by a `parallel` to the sketch's x axis outside the object,
/// as a round-rect is. Box `b` as `roundRectBox` gives it.
pub fn addRect(s: *Sketch, a: Allocator, variant: RoundRectVariant, b: geom.Box, construction: bool) Error!GroupId {
    if (!(b.width() > 0) or !(b.height() > 0)) return error.WrongKind;
    const first = s.geometry.items.len;
    const c = [4]Point{ .{ .x = b.x0, .y = b.y0 }, .{ .x = b.x1, .y = b.y0 }, .{ .x = b.x1, .y = b.y1 }, .{ .x = b.x0, .y = b.y1 } };
    for (0..4) |i| _ = try s.addSegment(a, c[i], c[(i + 1) % 4], construction);
    if (variant == .centre) _ = try s.addPoint(a, .{ .x = (b.x0 + b.x1) / 2, .y = (b.y0 + b.y1) / 2 }, true);
    const at = struct {
        fn f(base: usize, k: u32) GeomId {
            return @intCast(base + k);
        }
    }.f;
    for (0..4) |i| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = at(first, @intCast(i)), .role = .end }, .{ .geom = at(first, @intCast((i + 1) % 4)), .role = .start } } } });
    for (0..3) |i| _ = try s.addConstraint(a, .{ .kind = .{ .perpendicular = .{ .a = at(first, @intCast(i)), .b = at(first, @intCast(i + 1)) } } });
    if (variant == .centre) {
        // Midway between opposite corners (the bottom's start and the
        // top's): with the corners square, the middle of the whole.
        _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{
            .p = .{ .geom = at(first, Rect.bottom), .role = .start },
            .q = .{ .geom = at(first, Rect.top), .role = .start },
            .point = .{ .geom = at(first, Rect.centre), .role = .point },
        } } });
    }
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    for (first..s.geometry.items.len) |g| try ids.append(a, @intCast(g));
    const id = try s.makeGroup(a, ids.items, &.{}, .library, true);
    try s.groups.setTypeName(a, id, rect_type);
    try s.groups.setProp(a, id, "construction", if (construction) 1 else 0);
    _ = try s.groups.addParam(a, id, "w", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = at(first, Rect.right), .role = .start }, .line = at(first, Rect.left), .value = 0 } } });
    _ = try s.groups.addParam(a, id, "h", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = at(first, Rect.top), .role = .start }, .line = at(first, Rect.bottom), .value = 0 } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .parallel = .{ .a = at(first, Rect.bottom), .b = root.h_axis } } });
    return id;
}

// Picture ------------------------------------------------------------------------

pub const picture_type = "picture";

/// A picture's members (the owner, 2026-12-05: a picture is placed by its
/// frame, geometry constraints and transforms act on): its frame (the
/// image's whole extent, its corners the image's corners: bottom-left is
/// the image's bottom-left) as four sides, a diagonal across it that keeps
/// its proportions, its window (the area shown, which clips it) as four
/// sides, and the window's centre. All construction: nothing of it is ink.
pub const Picture = struct {
    pub const bottom = 0;
    pub const right = 1;
    pub const top = 2;
    pub const left = 3;
    pub const diagonal = 4;
    pub const window_bottom = 5;
    pub const window_right = 6;
    pub const window_top = 7;
    pub const window_left = 8;
    pub const centre = 9;
    pub const count = 10;
};

/// How a picture's frame is held to its window: by the user's own
/// constraints (`free`), or one of the quick starts, each only
/// constraints added (centred on the window, square to it, and the frame
/// just covering it, just inside it, or the window's size, its
/// proportions let go).
pub const Fit = enum(u8) { free, cover, contain, stretch };

/// The frame box that fits `w` with an image of proportions `aspect`
/// (width over height) as `fit` says.
pub fn fitBox(w: geom.Box, aspect: f64, fit: Fit) geom.Box {
    const ww = w.width();
    const wh = w.height();
    const wa = ww / wh;
    const r = if (aspect > 0) aspect else 1;
    const by_height = switch (fit) {
        .cover => r > wa,
        .contain, .free => r <= wa,
        .stretch => return w,
    };
    const fw = if (by_height) wh * r else ww;
    const fh = if (by_height) wh else ww / r;
    const cx = (w.x0 + w.x1) / 2;
    const cy = (w.y0 + w.y1) / 2;
    return .{ .x0 = cx - fw / 2, .x1 = cx + fw / 2, .y0 = cy - fh / 2, .y1 = cy + fh / 2 };
}

fn four(s: *Sketch, a: Allocator, b: geom.Box) Error!GeomId {
    const first: GeomId = @intCast(s.geometry.items.len);
    const c = [4]Point{ .{ .x = b.x0, .y = b.y0 }, .{ .x = b.x1, .y = b.y0 }, .{ .x = b.x1, .y = b.y1 }, .{ .x = b.x0, .y = b.y1 } };
    for (0..4) |i| _ = try s.addSegment(a, c[i], c[(i + 1) % 4], true);
    return first;
}

fn squareUp(s: *Sketch, a: Allocator, first: GeomId) Error!void {
    for (0..4) |i| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = first + @as(GeomId, @intCast(i)), .role = .end }, .{ .geom = first + @as(GeomId, @intCast((i + 1) % 4)), .role = .start } } } });
    for (0..3) |i| _ = try s.addConstraint(a, .{ .kind = .{ .perpendicular = .{ .a = first + @as(GeomId, @intCast(i)), .b = first + @as(GeomId, @intCast(i + 1)) } } });
}

/// Adds a picture as a library object: its window `window`, its frame
/// fitted to it as `fit` says for an image of proportions `aspect` (width
/// over height). Its frame keeps those proportions by an angle (the
/// diagonal's from the bottom), an ordinary constraint the user may
/// delete; `fit`'s constraints are ordinary ones too. The window is the
/// user's to constrain (to a piece's outline, say). Properties: `fit`,
/// `aspect`. Parameters `w` and `h`: the window's size.
pub fn addPicture(s: *Sketch, a: Allocator, window: geom.Box, aspect: f64, fit: Fit) Error!GroupId {
    if (!(window.width() > 0) or !(window.height() > 0)) return error.WrongKind;
    const r = if (aspect > 0 and std.math.isFinite(aspect)) aspect else 1;
    const first: GeomId = @intCast(s.geometry.items.len);
    const fb = fitBox(window, r, fit);
    _ = try four(s, a, fb);
    _ = try s.addSegment(a, .{ .x = fb.x0, .y = fb.y0 }, .{ .x = fb.x1, .y = fb.y1 }, true);
    _ = try four(s, a, window);
    _ = try s.addPoint(a, .{ .x = (window.x0 + window.x1) / 2, .y = (window.y0 + window.y1) / 2 }, true);
    try squareUp(s, a, first + Picture.bottom);
    try squareUp(s, a, first + Picture.window_bottom);
    const d = first + Picture.diagonal;
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = d, .role = .start }, .{ .geom = first + Picture.bottom, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = d, .role = .end }, .{ .geom = first + Picture.top, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{
        .p = .{ .geom = first + Picture.window_bottom, .role = .start },
        .q = .{ .geom = first + Picture.window_top, .role = .start },
        .point = .{ .geom = first + Picture.centre, .role = .point },
    } } });
    var ids: [Picture.count]GeomId = undefined;
    for (&ids, 0..) |*g, i| g.* = first + @as(GeomId, @intCast(i));
    const id = try s.makeGroup(a, &ids, &.{}, .library, true);
    try s.groups.setTypeName(a, id, picture_type);
    try s.groups.setProp(a, id, "construction", 1);
    try s.groups.setProp(a, id, "aspect", r);
    try s.groups.setProp(a, id, "fit", @floatFromInt(@backingInt(fit)));
    _ = try s.groups.addParam(a, id, "w", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = first + Picture.window_right, .role = .start }, .line = first + Picture.window_left, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "h", .length, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = first + Picture.window_top, .role = .start }, .line = first + Picture.window_bottom, .value = 0 } } });
    // Its proportions: the diagonal's angle from the bottom.
    if (fit != .stretch) _ = try s.addConstraint(a, .{ .kind = .{ .angle = .{ .a = first + Picture.bottom, .b = d, .value = std.math.atan2(1, r) } } });
    try addFit(s, a, first, fit, r, window.width() / window.height());
    return id;
}

fn widthSpan(first: GeomId, window: bool) root.geometry.Span {
    const o: GeomId = if (window) Picture.window_bottom else 0;
    return .{ .to_line = .{ .p = .{ .geom = first + o + Picture.right, .role = .start }, .line = first + o + Picture.left } };
}

fn heightSpan(first: GeomId, window: bool) root.geometry.Span {
    const o: GeomId = if (window) Picture.window_bottom else 0;
    return .{ .to_line = .{ .p = .{ .geom = first + o + Picture.top, .role = .start }, .line = first + o + Picture.bottom } };
}

/// Whether a frame fitted as `fit` meets its window across its height
/// (else across its width), for an image `aspect` wide and a window
/// `window_aspect` wide.
fn byHeight(fit: Fit, aspect: f64, window_aspect: f64) bool {
    return if (fit == .cover) aspect > window_aspect else aspect <= window_aspect;
}

fn addFit(s: *Sketch, a: Allocator, first: GeomId, fit: Fit, aspect: f64, window_aspect: f64) Error!void {
    if (fit == .free) return;
    _ = try s.addConstraint(a, .{ .kind = .{ .parallel = .{ .a = first + Picture.bottom, .b = first + Picture.window_bottom } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{
        .p = .{ .geom = first + Picture.bottom, .role = .start },
        .q = .{ .geom = first + Picture.top, .role = .start },
        .point = .{ .geom = first + Picture.centre, .role = .point },
    } } });
    if (fit == .stretch) {
        _ = try s.addConstraint(a, .{ .kind = .{ .equal_distance = .{ .a = widthSpan(first, false), .b = widthSpan(first, true) } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .equal_distance = .{ .a = heightSpan(first, false), .b = heightSpan(first, true) } } });
        return;
    }
    const h = byHeight(fit, aspect, window_aspect);
    _ = try s.addConstraint(a, .{ .kind = .{ .equal_distance = .{ .a = if (h) heightSpan(first, false) else widthSpan(first, false), .b = if (h) heightSpan(first, true) else widthSpan(first, true) } } });
}

/// Picture `id` held to its window as `fit` says: the constraints of its
/// proportions and of its old fit taken away, those of `fit` added.
pub fn setFit(s: *Sketch, a: Allocator, id: GroupId, fit: Fit) Error!void {
    const first = pictureFirst(s, id) orelse return error.NotAnObject;
    const g = try s.groups.get(id);
    const aspect = g.prop("aspect") orelse 1;
    const fw = widthSpan(first, false);
    const fh = heightSpan(first, false);
    var ci: usize = s.constraints.items.len;
    while (ci > 0) {
        ci -= 1;
        const drop = switch (s.constraints.items[ci].kind) {
            .angle => |an| an.a == first + Picture.bottom and an.b == first + Picture.diagonal,
            .parallel => |pa| pa.a == first + Picture.bottom and pa.b == first + Picture.window_bottom,
            .symmetric => |sy| sy.p.geom == first + Picture.bottom,
            .equal_distance => |ed| std.meta.eql(ed.a, fw) or std.meta.eql(ed.a, fh),
            else => false,
        };
        if (drop) s.dropConstraint(@intCast(ci));
    }
    try s.groups.setProp(a, id, "fit", @floatFromInt(@backingInt(fit)));
    if (fit != .stretch) _ = try s.addConstraint(a, .{ .kind = .{ .angle = .{ .a = first + Picture.bottom, .b = first + Picture.diagonal, .value = std.math.atan2(1, aspect) } } });
    const shp = pictureShape(s, id) orelse return error.NotAnObject;
    const ww = std.math.hypot(shp.window[1].x - shp.window[0].x, shp.window[1].y - shp.window[0].y);
    const wh = std.math.hypot(shp.window[3].x - shp.window[0].x, shp.window[3].y - shp.window[0].y);
    try addFit(s, a, first, fit, aspect, if (wh > 0) ww / wh else 1);
}

/// A picture's first member (its frame's bottom), or null when it is not
/// a picture or has lost members.
pub fn pictureFirst(s: *const Sketch, id: GroupId) ?GeomId {
    const g = s.groups.get(id) catch return null;
    if (g.kind != .library or !std.mem.eql(u8, g.typeName(), picture_type)) return null;
    var first: ?GeomId = null;
    var n: usize = 0;
    for (s.geometry.items, 0..) |ge, i| if (ge.group == id) {
        if (first == null) first = @intCast(i);
        n += 1;
    };
    if (n != Picture.count) return null;
    return first;
}

/// The pictures in `s`, by group.
pub fn pictures(s: *const Sketch, a: Allocator) Allocator.Error![]GroupId {
    var out: std.ArrayList(GroupId) = .empty;
    for (s.groups.list.items, 0..) |g, i| {
        if (g.removed or g.kind != .library or !std.mem.eql(u8, g.typeName(), picture_type)) continue;
        try out.append(a, @intCast(i));
    }
    return out.items;
}

/// Picture `id` set for an image of proportions `aspect` and a window
/// `window_aspect` wide: its proportions' angle and which way its fit's
/// constraint meets the window (cover and contain). Its constraints are
/// found by kind among its own; ones the user deleted stay deleted.
/// Whether anything changed.
pub fn refitPicture(s: *Sketch, id: GroupId, aspect: f64, window_aspect: f64) bool {
    const first = pictureFirst(s, id) orelse return false;
    const g = s.groups.get(id) catch return false;
    const fit: Fit = std.enums.fromInt(Fit, @as(u8, @intFromFloat(g.prop("fit") orelse 0))) orelse .free;
    var changed = false;
    for (s.constraints.items) |*c| switch (c.kind) {
        .angle => |*an| if (an.a == first + Picture.bottom and an.b == first + Picture.diagonal) {
            const v = std.math.atan2(1, aspect);
            if (@abs(an.value - v) > 1e-12) {
                an.value = v;
                changed = true;
            }
        },
        .equal_distance => |*ed| if (fit == .cover or fit == .contain) {
            const fw = widthSpan(first, false);
            const fh = heightSpan(first, false);
            if (!(std.meta.eql(ed.a, fw) or std.meta.eql(ed.a, fh))) continue;
            const h = byHeight(fit, aspect, window_aspect);
            const want = if (h) fh else fw;
            if (!std.meta.eql(ed.a, want)) {
                ed.a = want;
                ed.b = if (h) heightSpan(first, true) else widthSpan(first, true);
                changed = true;
            }
        },
        else => {},
    };
    if (changed and !g.object.isNull()) {
        const r = root.group.objects.reg();
        if (r.fieldOf(g.object.obj().?, "aspect")) |f| _ = r.setNumber(f.ptr, f.type, aspect);
    }
    return changed;
}

/// A solved picture's frame corners (the image's bottom-left, bottom-right
/// and top-left) and window corners, in the sketch's coordinates.
pub const PictureShape = struct {
    bl: Point,
    br: Point,
    tl: Point,
    window: [4]Point,

    /// The map from the sketch's mm to the image's square (u right, v
    /// down): the frame's top-left is (0, 0), its bottom-right (1, 1).
    pub fn uv(p: PictureShape) ?geom.Affine {
        // P = tl + u (br - bl) + v (bl - tl): invert that.
        const fwd: geom.Affine = .{ .a = p.br.x - p.bl.x, .b = p.br.y - p.bl.y, .c = p.bl.x - p.tl.x, .d = p.bl.y - p.tl.y, .e = p.tl.x, .f = p.tl.y };
        return fwd.inverse();
    }
};

/// Where picture `id` lies, solved.
pub fn pictureShape(s: *const Sketch, id: GroupId) ?PictureShape {
    const first = pictureFirst(s, id) orelse return null;
    const P = struct {
        fn at(sk: *const Sketch, g: GeomId, role: @FieldType(PointRef, "role")) ?Point {
            return sk.point(.{ .geom = g, .role = role }) catch null;
        }
    };
    var w: [4]Point = undefined;
    for (&w, 0..) |*q, i| q.* = P.at(s, first + Picture.window_bottom + @as(GeomId, @intCast(i)), .start) orelse return null;
    return .{
        .bl = P.at(s, first + Picture.bottom, .start) orelse return null,
        .br = P.at(s, first + Picture.bottom, .end) orelse return null,
        .tl = P.at(s, first + Picture.top, .end) orelse return null,
        .window = w,
    };
}

test "a picture covers, fits inside or stretches to its window, its proportions kept" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Fit{ .cover, .contain, .stretch }) |fit| {
        var s = try Sketch.init(a);
        const id = try addPicture(&s, a, .{ .x0 = 0, .y0 = 0, .x1 = 40, .y1 = 20 }, 1, fit);
        // The window held where it is, as a piece's outline would hold it.
        const w0 = pictureFirst(&s, id).? + Picture.window_bottom;
        _ = try s.addConstraint(a, .{ .kind = .{ .fixed = .{ .p = .{ .geom = w0, .role = .start }, .at = .{ .x = 0, .y = 0 } } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .fixed = .{ .p = .{ .geom = w0 + 2, .role = .start }, .at = .{ .x = 40, .y = 20 } } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .parallel = .{ .a = w0, .b = root.h_axis } } });
        _ = try s.solve(std.testing.allocator);
        const p = pictureShape(&s, id).?;
        const fw = p.br.x - p.bl.x;
        const fh = p.tl.y - p.bl.y;
        switch (fit) {
            .cover => {
                try std.testing.expectApproxEqAbs(40, fw, 1e-6);
                try std.testing.expectApproxEqAbs(40, fh, 1e-6);
            },
            .contain => {
                try std.testing.expectApproxEqAbs(20, fw, 1e-6);
                try std.testing.expectApproxEqAbs(20, fh, 1e-6);
            },
            else => {
                try std.testing.expectApproxEqAbs(40, fw, 1e-6);
                try std.testing.expectApproxEqAbs(20, fh, 1e-6);
            },
        }
        try std.testing.expectApproxEqAbs(20, (p.bl.x + p.br.x) / 2, 1e-6);
        // A wide image: cover now meets the window across its height.
        if (fit == .cover) {
            try std.testing.expect(refitPicture(&s, id, 4, 2));
            const res = try s.solve(std.testing.allocator);
            const q = pictureShape(&s, id).?;
            try std.testing.expect(res.solved);
            try std.testing.expectApproxEqAbs(20, q.tl.y - q.bl.y, 1e-6);
            try std.testing.expectApproxEqAbs(80, q.br.x - q.bl.x, 1e-6);
            const m = q.uv().?;
            const o = m.apply(q.tl);
            try std.testing.expectApproxEqAbs(0, o.x, 1e-9);
            try std.testing.expectApproxEqAbs(0, o.y, 1e-9);
        }
    }
}

// Arc ---------------------------------------------------------------------------

pub const arc_type = "arc";
pub const arc3_type = "3-point arc";
pub const tangent_arc_type = "tangent arc";

/// An arc's object type, by how it was drawn.
pub fn arcType(by: root.geometry.ArcBy) []const u8 {
    return switch (by) {
        .centre => arc_type,
        .three_points => arc3_type,
        .tangent => tangent_arc_type,
    };
}

/// Adds an arc as a library object (the owner, 2026-11-28: parameterized
/// arcs): about `c`, counter-clockwise from `p0` to `p1`'s angle. It has
/// no contract beyond its own (its ends on one circle); its parameters `r`
/// (its radius), `start` and `end` (its ends' directions from its centre,
/// counter-clockwise from the x axis).
/// Returns its geometry; its object is that geometry's group.
pub fn addArc(s: *Sketch, a: Allocator, c: Point, p0: Point, p1: Point, construction: bool) Error!GeomId {
    return addArcBy(s, a, c, p0, p1, .centre, null, construction);
}

/// An arc as a library object, drawn `by` one of the ways arcs are drawn
/// (the owner, 2026-12-02: a three-point arc stays one, its three points
/// its handles; it is not a centre-point arc once drawn). Its type names
/// the way (`arcType`); its parameters are the same.
pub fn addArcBy(s: *Sketch, a: Allocator, c: Point, p0: Point, p1: Point, by: root.geometry.ArcBy, through: ?Point, construction: bool) Error!GeomId {
    const g = try s.addArcBy(a, c, p0, p1, by, through, construction);
    const id = try s.makeGroup(a, &.{g}, &.{}, .library, true);
    try s.groups.setTypeName(a, id, arcType(by));
    _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .radius = .{ .g = g, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "start", .angle, .{ .kind = .{ .direction = .{ .a = .{ .geom = g, .role = .centre }, .b = .{ .geom = g, .role = .start }, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "end", .angle, .{ .kind = .{ .direction = .{ .a = .{ .geom = g, .role = .centre }, .b = .{ .geom = g, .role = .end }, .value = 0 } } });
    return g;
}

/// The arc tangent at `p` to direction `t` (a unit vector, the way it
/// leaves `p`) that ends at `q`: its centre and its ends counter-clockwise
/// (`from_p`: it runs from `p`, else to it). Null when `q` is on the line.
pub fn tangentArc(p: Point, t: Point, q: Point) ?struct { c: Point, a: Point, b: Point, from_p: bool } {
    const n: Point = .{ .x = -t.y, .y = t.x };
    const dx = q.x - p.x;
    const dy = q.y - p.y;
    const along = n.x * dx + n.y * dy;
    if (@abs(along) < 1e-9 * @max(1, @sqrt(dx * dx + dy * dy))) return null;
    const rho = (dx * dx + dy * dy) / (2 * along);
    const c: Point = .{ .x = p.x + n.x * rho, .y = p.y + n.y * rho };
    // Turning left (centre to its left): counter-clockwise from p.
    return if (rho > 0) .{ .c = c, .a = p, .b = q, .from_p = true } else .{ .c = c, .a = q, .b = p, .from_p = false };
}

pub const circle_type = "circle";

/// A circle about `c` of radius `r` as a library object: the circle
/// itself, no contract; its parameter `r` (its radius). Its centre is a
/// point, placed and constrained as any other (the owner, 2026-11-28).
pub fn addCircle(s: *Sketch, a: Allocator, c: Point, r: f64, construction: bool) Error!GeomId {
    const g = try s.addCircle(a, c, r, construction);
    const id = try s.makeGroup(a, &.{g}, &.{}, .library, true);
    try s.groups.setTypeName(a, id, circle_type);
    _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .radius = .{ .g = g, .value = 0 } } });
    return g;
}

/// The circle through `p` and `q` that is tangent at `p` to a curve whose
/// normal there is `n` (a unit vector, either way): its centre and radius.
/// Null when `q` is on the tangent line (the circle would be infinite) or
/// is `p`.
pub fn tangentCircle(p: Point, n: Point, q: Point) ?struct { c: Point, r: f64 } {
    const dx = q.x - p.x;
    const dy = q.y - p.y;
    const along = n.x * dx + n.y * dy;
    if (@abs(along) < 1e-9 * @max(1, @sqrt(dx * dx + dy * dy))) return null;
    const rho = (dx * dx + dy * dy) / (2 * along);
    return .{ .c = .{ .x = p.x + n.x * rho, .y = p.y + n.y * rho }, .r = @abs(rho) };
}

pub const ellipse_type = "ellipse";
pub const ellipse_arc_type = "elliptical arc";

/// Adds an ellipse (with `ends`, an elliptical arc) as a library object
/// (the owner, 2026-11-28): no contract beyond its own; parameters `a` and
/// `b` (its semi-axes: from its centre to its `major` and `minor` points),
/// `angle` (its first axis's direction), and for an arc `start` and `end`
/// (its ends' directions from its centre). See `Sketch.addEllipse`.
pub fn addEllipse(s: *Sketch, a: Allocator, c: Point, major: Point, b: f64, ends: ?[2]f64, construction: bool) Error!GeomId {
    const g = try s.addEllipse(a, c, major, b, ends, construction);
    const id = try s.makeGroup(a, &.{g}, &.{}, .library, true);
    try s.groups.setTypeName(a, id, if (ends == null) ellipse_type else ellipse_arc_type);
    const centre: PointRef = .{ .geom = g, .role = .centre };
    _ = try s.groups.addParam(a, id, "a", .length, .{ .kind = .{ .distance = .{ .a = centre, .b = .{ .geom = g, .role = .major }, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "b", .length, .{ .kind = .{ .distance = .{ .a = centre, .b = .{ .geom = g, .role = .minor }, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "angle", .angle, .{ .kind = .{ .direction = .{ .a = centre, .b = .{ .geom = g, .role = .major }, .value = 0 } } });
    if (ends != null) {
        _ = try s.groups.addParam(a, id, "start", .angle, .{ .kind = .{ .direction = .{ .a = centre, .b = .{ .geom = g, .role = .start }, .value = 0 } } });
        _ = try s.groups.addParam(a, id, "end", .angle, .{ .kind = .{ .direction = .{ .a = centre, .b = .{ .geom = g, .role = .end }, .value = 0 } } });
    }
    return g;
}

// Slots -------------------------------------------------------------------------

pub const slot_type = "slot";
pub const arc_slot_type = "arc slot";
pub const arc_slot_flat_type = "arc slot, flat ends";

/// A slot's members (the owner, 2026-12-04, as FreeCAD's): its first end's
/// semicircle, the side from it to the second's, the second end's
/// semicircle, the side back; counter-clockwise round it.
pub const Slot = struct {
    pub const first = 0;
    pub const side = 1;
    pub const second = 2;
    pub const back = 3;
};

/// Curves' ends `joins` joined, each pair smoothly.
fn joinSmooth(s: *Sketch, a: Allocator, joins: []const [2]PointRef) Error!void {
    for (joins) |j| {
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ j[0], j[1] } } });
        // Smooth there: the two leave the joint along one tangent (no
        // tangency's double root).
        _ = try s.addConstraint(a, .{ .kind = .{ .joint_angle = .{ .a = j[0], .b = j[1], .value = 0 } } });
    }
}

fn memberRef(first: usize, k: u32, role: @FieldType(PointRef, "role")) PointRef {
    return .{ .geom = @intCast(first + k), .role = role };
}

/// The radius a slot's third click gives: how far `p` is from the join of
/// its ends' centres `c0` and `c1` (from the nearer centre, past either
/// end), at least a hundredth of its length.
pub fn slotRadius(c0: Point, c1: Point, p: Point) f64 {
    const dx = c1.x - c0.x;
    const dy = c1.y - c0.y;
    const ll = dx * dx + dy * dy;
    const t = if (ll > 0) std.math.clamp(((p.x - c0.x) * dx + (p.y - c0.y) * dy) / ll, 0, 1) else 0;
    const q: Point = .{ .x = c0.x + dx * t, .y = c0.y + dy * t };
    return @max(std.math.hypot(p.x - q.x, p.y - q.y), @sqrt(ll) * 0.01);
}

/// Adds a slot (the owner, 2026-12-04; FreeCAD's Slot): its ends'
/// semicircles about `c0` and `c1`, radius `r`, joined by two sides, as
/// one library object. Its contract: each semicircle joined to the sides
/// either side of it, smoothly (one tangent at each joint), the two of one
/// radius. Its parameters `length` (centre to centre), `r` and `angle`
/// (the direction from the first centre to the second). Level or not is
/// the caller's: a constraint outside the object.
pub fn addSlot(s: *Sketch, a: Allocator, c0: Point, c1: Point, r: f64, construction: bool) Error!GroupId {
    const dx = c1.x - c0.x;
    const dy = c1.y - c0.y;
    const l = std.math.hypot(dx, dy);
    if (!(l > 1e-9) or !(r > 0)) return error.WrongKind;
    // Across it, to the left of the way from c0 to c1.
    const n: Point = .{ .x = -dy / l * r, .y = dx / l * r };
    const at = struct {
        fn f(c: Point, k: f64, v: Point) Point {
            return .{ .x = c.x + k * v.x, .y = c.y + k * v.y };
        }
    }.f;
    const first = s.geometry.items.len;
    // Round the first end counter-clockwise, from its left to its right.
    _ = try s.addArc(a, c0, at(c0, 1, n), at(c0, -1, n), construction);
    _ = try s.addSegment(a, at(c0, -1, n), at(c1, -1, n), construction);
    _ = try s.addArc(a, c1, at(c1, -1, n), at(c1, 1, n), construction);
    _ = try s.addSegment(a, at(c1, 1, n), at(c0, 1, n), construction);
    try joinSmooth(s, a, &.{
        .{ memberRef(first, Slot.first, .end), memberRef(first, Slot.side, .start) },
        .{ memberRef(first, Slot.side, .end), memberRef(first, Slot.second, .start) },
        .{ memberRef(first, Slot.second, .end), memberRef(first, Slot.back, .start) },
        .{ memberRef(first, Slot.back, .end), memberRef(first, Slot.first, .start) },
    });
    const g0: GeomId = @intCast(first + Slot.first);
    const g1: GeomId = @intCast(first + Slot.second);
    _ = try s.addConstraint(a, .{ .kind = .{ .equal = .{ .a = g0, .b = g1 } } });
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    for (first..s.geometry.items.len) |g| try ids.append(a, @intCast(g));
    const id = try s.makeGroup(a, ids.items, &.{}, .library, true);
    try s.groups.setTypeName(a, id, slot_type);
    try s.groups.setProp(a, id, "construction", if (construction) 1 else 0);
    const p0 = memberRef(first, Slot.first, .centre);
    const p1 = memberRef(first, Slot.second, .centre);
    _ = try s.groups.addParam(a, id, "length", .length, .{ .kind = .{ .distance = .{ .a = p0, .b = p1, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .radius = .{ .g = g0, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "angle", .angle, .{ .kind = .{ .direction = .{ .a = p0, .b = p1, .value = 0 } } });
    return id;
}

/// How an arc slot's ends are made (FreeCAD's Arc slot): round (a
/// semicircle across each end) or flat (a radial line).
pub const ArcSlotEnds = enum { round, flat };

/// An arc slot's members: its outer arc, the end across from it to the
/// inner (a semicircle or a line), the inner arc, the start across back;
/// flat, then its ends' middles (construction points).
pub const ArcSlot = struct {
    pub const outer = 0;
    pub const finish = 1;
    pub const inner = 2;
    pub const start = 3;
    /// Flat ends: the middles of the start and end.
    pub const start_mid = 4;
    pub const end_mid = 5;
};

/// Adds an arc slot (the owner, 2026-12-04; FreeCAD's Arc slot): about
/// `c`, along the arc of radius `r` counter-clockwise from angle `t0` to
/// `t1` (radians), `w` wide (`ends` round: a semicircle across each end;
/// flat: a line), as one library object. Its contract: the outer and
/// inner arcs concentric, the ends joined to them (round: smoothly, one
/// tangent at each joint; flat: on lines through the centre). Its
/// parameters `r` (centre to the middle of an end), `width`, `start` and
/// `end` (the ends' middles' directions from the centre).
pub fn addArcSlot(s: *Sketch, a: Allocator, ends: ArcSlotEnds, c: Point, r: f64, t0: f64, t1: f64, w: f64, construction: bool) Error!GroupId {
    if (!(r > 0) or !(w > 0) or !(w < 2 * r)) return error.WrongKind;
    const h = w / 2;
    const pol = struct {
        fn f(o: Point, rad: f64, t: f64) Point {
            return .{ .x = o.x + rad * @cos(t), .y = o.y + rad * @sin(t) };
        }
    }.f;
    const m0 = pol(c, r, t0);
    const m1 = pol(c, r, t1);
    const first = s.geometry.items.len;
    _ = try s.addArc(a, c, pol(c, r + h, t0), pol(c, r + h, t1), construction);
    switch (ends) {
        // Round the end from outside in, bulging on past it.
        .round => _ = try s.addArc(a, m1, pol(c, r + h, t1), pol(c, r - h, t1), construction),
        .flat => _ = try s.addSegment(a, pol(c, r + h, t1), pol(c, r - h, t1), construction),
    }
    _ = try s.addArc(a, c, pol(c, r - h, t0), pol(c, r - h, t1), construction);
    switch (ends) {
        .round => _ = try s.addArc(a, m0, pol(c, r - h, t0), pol(c, r + h, t0), construction),
        .flat => _ = try s.addSegment(a, pol(c, r - h, t0), pol(c, r + h, t0), construction),
    }
    const outer = memberRef(first, ArcSlot.outer, .centre);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ memberRef(first, ArcSlot.inner, .centre), outer } } });
    const joins = [_][2]PointRef{
        .{ memberRef(first, ArcSlot.outer, .end), memberRef(first, ArcSlot.finish, .start) },
        .{ memberRef(first, ArcSlot.finish, .end), memberRef(first, ArcSlot.inner, .end) },
        .{ memberRef(first, ArcSlot.inner, .start), memberRef(first, ArcSlot.start, .start) },
        .{ memberRef(first, ArcSlot.start, .end), memberRef(first, ArcSlot.outer, .start) },
    };
    var mid0 = memberRef(first, ArcSlot.start, .centre);
    var mid1 = memberRef(first, ArcSlot.finish, .centre);
    switch (ends) {
        .round => try joinSmooth(s, a, &joins),
        .flat => {
            for (joins) |j| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ j[0], j[1] } } });
            // Each end on a line through the centre.
            for ([_]u32{ ArcSlot.finish, ArcSlot.start }) |k| _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = outer, .on = @intCast(first + k) } } });
            // Its middles, to measure from and snap to.
            _ = try s.addPoint(a, m0, true);
            _ = try s.addPoint(a, m1, true);
            mid0 = memberRef(first, ArcSlot.start_mid, .point);
            mid1 = memberRef(first, ArcSlot.end_mid, .point);
            _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{ .p = memberRef(first, ArcSlot.start, .start), .q = memberRef(first, ArcSlot.start, .end), .point = mid0 } } });
            _ = try s.addConstraint(a, .{ .kind = .{ .symmetric = .{ .p = memberRef(first, ArcSlot.finish, .start), .q = memberRef(first, ArcSlot.finish, .end), .point = mid1 } } });
        },
    }
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    for (first..s.geometry.items.len) |g| try ids.append(a, @intCast(g));
    const id = try s.makeGroup(a, ids.items, &.{}, .library, true);
    try s.groups.setTypeName(a, id, if (ends == .round) arc_slot_type else arc_slot_flat_type);
    try s.groups.setProp(a, id, "construction", if (construction) 1 else 0);
    _ = try s.groups.addParam(a, id, "r", .length, .{ .kind = .{ .distance = .{ .a = outer, .b = mid0, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "width", .length, switch (ends) {
        .round => .{ .kind = .{ .diameter = .{ .g = @intCast(first + ArcSlot.start), .value = 0 } } },
        .flat => .{ .kind = .{ .distance = .{ .a = memberRef(first, ArcSlot.start, .start), .b = memberRef(first, ArcSlot.start, .end), .value = 0 } } },
    });
    _ = try s.groups.addParam(a, id, "start", .angle, .{ .kind = .{ .direction = .{ .a = outer, .b = mid0, .value = 0 } } });
    _ = try s.groups.addParam(a, id, "end", .angle, .{ .kind = .{ .direction = .{ .a = outer, .b = mid1, .value = 0 } } });
    return id;
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

fn param(s: *const Sketch, id: GroupId, name: []const u8) !u32 {
    const g = try object(s, id);
    return (g.paramNamed(name) orelse return error.NoSuchParameter).id;
}

test "a round-rect: its contract leaves position, size and corner free; parameters measure, apply, follow a drag" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_]RoundRectVariant{ .corners, .centre }) |variant| {
        var s = try Sketch.init(gpa);
        defer s.deinit(gpa);
        const b = roundRectBox(variant, .{ .x = 10, .y = 5 }, .{ .x = 50, .y = 25 });
        const id = try addRoundRect(&s, gpa, variant, b, 0, false);
        _ = try s.solve(gpa);
        const an = try s.analyse(gpa, arena.allocator());
        // Free: x, y, w, h, r (its turn held by the level constraint).
        try testing.expectEqual(@as(usize, 5), an.dof);
        try testing.expectEqual(@as(usize, 0), an.redundant.len);
        try testing.expectEqual(@as(usize, 0), an.conflicting.len);
        // The level constraint is outside the object; its own inside.
        const g = try object(&s, id);
        try testing.expectEqualStrings(round_rect, g.typeName());
        try testing.expectEqual(group.none, s.constraints.items[s.constraints.items.len - 1].group);
        try testing.expectEqual(id, s.constraints.items[0].group);
        const w = try param(&s, id, "w");
        const h = try param(&s, id, "h");
        const r = try param(&s, id, "r");
        try testing.expectApproxEqAbs(b.width(), try value(&s, id, w), 1e-9);
        try testing.expectApproxEqAbs(b.height(), try value(&s, id, h), 1e-9);
        try testing.expectApproxEqAbs(b.height() / 5, try value(&s, id, r), 1e-9);
        // Applied: the others held.
        try apply(&s, gpa, gpa, id, w, 60);
        try testing.expectApproxEqAbs(60, try value(&s, id, w), 1e-6);
        try testing.expectApproxEqAbs(b.height(), try value(&s, id, h), 1e-6);
        try apply(&s, gpa, gpa, id, r, 3);
        try testing.expectApproxEqAbs(3, try value(&s, id, r), 1e-6);
        try testing.expectApproxEqAbs(60, try value(&s, id, w), 1e-6);
        // Not held after: a corner dragged out resizes it, the contract kept.
        const corner: PointRef = .{ .geom = @intCast(3 + RoundRect.right), .role = .start };
        const at = try s.point(corner);
        _ = try s.drag(gpa, gpa, corner, .{ .x = at.x + 8, .y = at.y });
        try testing.expect(try value(&s, id, w) > 60.5);
        const r1 = try value(&s, id, r);
        for (RoundRect.arcs) |k| {
            const ar = s.geometry.items[3 + k].kind.arc;
            const c = s.val(ar.c);
            const p = s.val(ar.a);
            try testing.expectApproxEqAbs(r1, std.math.hypot(p.x - c.x, p.y - c.y), 1e-6);
        }
        // A corner too round for its sides is refused, nothing changed.
        const before = try value(&s, id, h);
        try testing.expectError(error.Conflict, apply(&s, gpa, gpa, id, r, 100));
        try testing.expectApproxEqAbs(before, try value(&s, id, h), 1e-9);
    }
}

test "a round-rect about its centre stays centred when sized" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addRoundRect(&s, gpa, .centre, roundRectBox(.centre, .{ .x = 0, .y = 0 }, .{ .x = 20, .y = 10 }), 0, false);
    _ = try s.solve(gpa);
    // The centre held where it is, as the user would hold it.
    const c: PointRef = .{ .geom = 3 + RoundRect.centre, .role = .point };
    _ = try s.addConstraint(gpa, .{ .kind = .{ .coincident = .{ c, .{ .geom = root.origin, .role = .point } } } });
    _ = try s.solve(gpa);
    try apply(&s, gpa, gpa, id, try param(&s, id, "w"), 70);
    const right = s.val(s.geometry.items[3 + RoundRect.right].kind.segment.a);
    const left = s.val(s.geometry.items[3 + RoundRect.left].kind.segment.a);
    try testing.expectApproxEqAbs(35, right.x, 1e-6);
    try testing.expectApproxEqAbs(-35, left.x, 1e-6);
}

test "a dimension the user placed wins over a parameter; explode leaves ordinary geometry" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addRoundRect(&s, gpa, .corners, .{ .x0 = 0, .y0 = 0, .x1 = 40, .y1 = 20 }, 4, false);
    _ = try s.solve(gpa);
    const w = try param(&s, id, "w");
    // Its width pinned by an ordinary dimension, outside the object's
    // contract (it names only its members, but is the user's).
    const g = try object(&s, id);
    const pin = try s.addConstraint(gpa, held(&s, g.param(w).?.measure, 40));
    // The user's, so outside the object: not part of its contract.
    try testing.expectEqual(group.none, s.constraints.items[pin].group);
    try testing.expect(!root.composite.sealedConstraint(&s, pin));
    _ = try s.solve(gpa);
    try testing.expectError(error.Conflict, apply(&s, gpa, gpa, id, w, 55));
    try testing.expectApproxEqAbs(40, try value(&s, id, w), 1e-9);
    // Its height still applies.
    try apply(&s, gpa, gpa, id, try param(&s, id, "h"), 30);
    try testing.expectApproxEqAbs(30, try value(&s, id, try param(&s, id, "h")), 1e-6);
    try s.removeConstraint(pin);
    // Exploded: no object, no parameters; the contract stays, ordinary.
    const n = s.constraints.items.len;
    try explode(&s, gpa, id);
    try testing.expectError(error.NoSuchGroup, s.groups.get(id));
    try testing.expectEqual(n, s.constraints.items.len);
    for (s.constraints.items) |c| try testing.expectEqual(group.none, c.group);
    for (s.geometry.items) |x| try testing.expectEqual(group.none, x.group);
    try testing.expect(root.composite.objectOf(&s, 3) == null);
    // Free of the old contract: one corner's radius alone may change now.
    try s.removeConstraint(0);
    _ = try s.solve(gpa);
}

test "an object of a type this Graven does not know is still measured and applied through its parameters" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const seg = try s.addSegment(gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const id = try s.makeGroup(gpa, &.{seg}, &.{}, .library, true);
    try s.groups.setTypeName(gpa, id, "some-future-thing");
    const len = try s.groups.addParam(gpa, id, "len", .length, .{ .kind = .{ .distance = .{ .a = .{ .geom = seg, .role = .start }, .b = .{ .geom = seg, .role = .end }, .value = 0 } } });
    try testing.expectError(error.NameTaken, s.groups.addParam(gpa, id, "len", .length, .{ .kind = .{ .radius = .{ .g = seg, .value = 0 } } }));
    try testing.expectApproxEqAbs(10, try value(&s, id, len), 1e-9);
    try apply(&s, gpa, gpa, id, len, 25);
    try testing.expectApproxEqAbs(25, try value(&s, id, len), 1e-6);
    // A copy (as undo keeps) has the same parameters, the same IDs.
    var c = try s.clone(gpa);
    defer {
        c.deinit(gpa);
    }
    try testing.expectApproxEqAbs(25, try value(&c, id, len), 1e-6);
}

test "a three-point arc stays one: its third point a handle on it, its end dragged" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    // Through (10, 0), (0, 10) and (-10, 0): about the origin.
    const g = try addArcBy(&s, gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = -10, .y = 0 }, .three_points, .{ .x = 0, .y = 10 }, false);
    _ = try s.solve(gpa);
    try testing.expectEqualStrings(arc3_type, (try object(&s, s.geometry.items[g].group)).typeName());
    const m: PointRef = .{ .geom = g, .role = .through };
    try testing.expectApproxEqAbs(10, (try s.point(m)).y, 1e-9);
    // Its end dragged: the arc still passes through its third point.
    _ = try s.drag(gpa, gpa, .{ .geom = g, .role = .end }, .{ .x = -14, .y = 2 });
    const c = try s.point(.{ .geom = g, .role = .centre });
    const a = try s.point(.{ .geom = g, .role = .start });
    const q = try s.point(m);
    try testing.expectApproxEqAbs(std.math.hypot(a.x - c.x, a.y - c.y), std.math.hypot(q.x - c.x, q.y - c.y), 1e-6);
    // Its third point dragged: the arc follows it.
    _ = try s.drag(gpa, gpa, m, .{ .x = 0, .y = 14 });
    const c2 = try s.point(.{ .geom = g, .role = .centre });
    const q2 = try s.point(m);
    const a2 = try s.point(.{ .geom = g, .role = .start });
    try testing.expectApproxEqAbs(std.math.hypot(a2.x - c2.x, a2.y - c2.y), std.math.hypot(q2.x - c2.x, q2.y - c2.y), 1e-6);
    try testing.expect(q2.y > 12);
    // A copy (as undo keeps) is a three-point arc still.
    var cp = try s.clone(gpa);
    defer cp.deinit(gpa);
    try testing.expectEqual(root.geometry.ArcBy.three_points, cp.geometry.items[g].kind.arc.by);
}

test "an arc as a library object: radius, start and end applied one at a time, a user dimension outside it" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const g = try addArc(&s, gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 0, .y = 10 }, false);
    _ = try s.solve(gpa);
    const id = s.geometry.items[g].group;
    try testing.expectEqualStrings(arc_type, (try object(&s, id)).typeName());
    const r = try param(&s, id, "r");
    const start = try param(&s, id, "start");
    const end = try param(&s, id, "end");
    try testing.expectApproxEqAbs(10, try value(&s, id, r), 1e-9);
    try testing.expectApproxEqAbs(0, try value(&s, id, start), 1e-9);
    try testing.expectApproxEqAbs(std.math.pi / 2.0, try value(&s, id, end), 1e-9);
    // The end swung round to 200 degrees, past a half turn: start and
    // radius held.
    try apply(&s, gpa, gpa, id, end, std.math.degreesToRadians(200));
    try testing.expectApproxEqAbs(std.math.degreesToRadians(200), try value(&s, id, end), 1e-6);
    try testing.expectApproxEqAbs(0, try value(&s, id, start), 1e-6);
    try testing.expectApproxEqAbs(10, try value(&s, id, r), 1e-6);
    try apply(&s, gpa, gpa, id, r, 4);
    try testing.expectApproxEqAbs(4, try value(&s, id, r), 1e-6);
    try testing.expectApproxEqAbs(std.math.degreesToRadians(200), try value(&s, id, end), 1e-6);
    // A radius dimension the user puts on it is the user's, not its own.
    const dim = try s.addConstraint(gpa, .{ .kind = .{ .radius = .{ .g = g, .value = 4 } } });
    try testing.expect(!root.composite.sealedConstraint(&s, dim));
    try testing.expect(!root.composite.sealsConstraint(&s, s.constraints.items[dim]));
    try testing.expectError(error.Conflict, apply(&s, gpa, gpa, id, r, 6));
    // It stays so when another object is made beside it.
    _ = try addRect(&s, gpa, .corners, .{ .x0 = 40, .y0 = 0, .x1 = 60, .y1 = 10 }, false);
    try testing.expect(!root.composite.sealedConstraint(&s, dim));
}

test "a tangent arc leaves a line's end along it, turning either way" {
    const left = tangentArc(.{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 10, .y = 10 }).?;
    try testing.expect(left.from_p);
    try testing.expectApproxEqAbs(0, left.c.x, 1e-9);
    try testing.expectApproxEqAbs(10, left.c.y, 1e-9);
    const right = tangentArc(.{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 10, .y = -10 }).?;
    try testing.expect(!right.from_p);
    try testing.expectApproxEqAbs(-10, right.c.y, 1e-9);
    try testing.expect(tangentArc(.{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 5, .y = 0 }) == null);
}

test "a circle as a library object: its radius applied, its centre left free" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const g = try addCircle(&s, gpa, .{ .x = 3, .y = 4 }, 5, false);
    _ = try s.solve(gpa);
    const id = s.geometry.items[g].group;
    try testing.expectEqualStrings(circle_type, (try object(&s, id)).typeName());
    const r = try param(&s, id, "r");
    try testing.expectApproxEqAbs(5, try value(&s, id, r), 1e-9);
    try apply(&s, gpa, gpa, id, r, 8);
    try testing.expectApproxEqAbs(8, try value(&s, id, r), 1e-6);
    const an = try s.analyse(gpa, arena.allocator());
    try testing.expectEqual(@as(usize, 3), an.dof);
    try explode(&s, gpa, id);
    try testing.expectEqual(group.none, s.geometry.items[g].group);
}

test "a circle tangent at a point and through another" {
    const c = tangentCircle(.{ .x = 0, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 10, .y = 10 }).?;
    try testing.expectApproxEqAbs(0, c.c.x, 1e-9);
    try testing.expectApproxEqAbs(10, c.c.y, 1e-9);
    try testing.expectApproxEqAbs(10, c.r, 1e-9);
    // The normal the other way: the same circle.
    const d = tangentCircle(.{ .x = 0, .y = 0 }, .{ .x = 0, .y = -1 }, .{ .x = 10, .y = 10 }).?;
    try testing.expectApproxEqAbs(10, d.c.y, 1e-9);
    try testing.expect(tangentCircle(.{ .x = 0, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 5, .y = 0 }) == null);
}

test "a rectangle: by corners or about its centre, its size free and applied, its centre mirrored" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_]RoundRectVariant{ .corners, .centre }) |variant| {
        var s = try Sketch.init(gpa);
        defer s.deinit(gpa);
        const id = try addRect(&s, gpa, variant, roundRectBox(variant, .{ .x = 10, .y = 5 }, .{ .x = 50, .y = 25 }), false);
        _ = try s.solve(gpa);
        const an = try s.analyse(gpa, arena.allocator());
        // Free: x, y, w, h (its turn held by the level constraint).
        try testing.expectEqual(@as(usize, 4), an.dof);
        try testing.expectEqual(@as(usize, 0), an.redundant.len);
        try testing.expectEqualStrings(rect_type, (try object(&s, id)).typeName());
        const w = try param(&s, id, "w");
        const h = try param(&s, id, "h");
        try testing.expectApproxEqAbs(@as(f64, if (variant == .centre) 80 else 40), try value(&s, id, w), 1e-9);
        try apply(&s, gpa, gpa, id, w, 30);
        try testing.expectApproxEqAbs(30, try value(&s, id, w), 1e-6);
        try testing.expectApproxEqAbs(@as(f64, if (variant == .centre) 40 else 20), try value(&s, id, h), 1e-6);
        if (variant == .centre) {
            // Still centred where it was.
            const g = (try object(&s, id)).geometry.items[Rect.centre];
            const c = try s.point(.{ .geom = g, .role = .point });
            try testing.expectApproxEqAbs(10, c.x, 1e-6);
            try testing.expectApproxEqAbs(5, c.y, 1e-6);
            const p = try s.point(.{ .geom = (try object(&s, id)).geometry.items[Rect.bottom], .role = .start });
            try testing.expectApproxEqAbs(-5, p.x, 1e-6);
        }
    }
}

test "an ellipse as a library object: its axes and turn applied, five freedoms; an arc of one, seven" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const g = try addEllipse(&s, gpa, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 4, null, false);
    _ = try s.solve(gpa);
    const id = s.geometry.items[g].group;
    try testing.expectEqualStrings(ellipse_type, (try object(&s, id)).typeName());
    try testing.expectEqual(@as(usize, 5), (try s.analyse(gpa, arena.allocator())).dof);
    const pa = try param(&s, id, "a");
    const pb = try param(&s, id, "b");
    const pt = try param(&s, id, "angle");
    try testing.expectApproxEqAbs(10, try value(&s, id, pa), 1e-9);
    try testing.expectApproxEqAbs(4, try value(&s, id, pb), 1e-9);
    try apply(&s, gpa, gpa, id, pt, std.math.degreesToRadians(30));
    try testing.expectApproxEqAbs(std.math.degreesToRadians(30), try value(&s, id, pt), 1e-6);
    try testing.expectApproxEqAbs(10, try value(&s, id, pa), 1e-6);
    try testing.expectApproxEqAbs(4, try value(&s, id, pb), 1e-6);
    {
        // Drawn where it is: one arc, its end on it, turned.
        var segs: std.ArrayList(geom.Segment) = .empty;
        defer segs.deinit(gpa);
        try s.appendSegments(gpa, s.geometry.items[g], &segs);
        const e = s.geometry.items[g].kind.ellipse;
        for (segs.items) |sg| {
            var l: root.geometry.Local = .{ .s = s.store() };
            const q = sg.end();
            try testing.expectApproxEqAbs(0, l.onEllipse(.{ .x = .c(q.x), .y = .c(q.y) }, e).v, 1e-6);
        }
    }
    try apply(&s, gpa, gpa, id, pb, 6);
    try testing.expectApproxEqAbs(6, try value(&s, id, pb), 1e-6);
    try testing.expectApproxEqAbs(std.math.degreesToRadians(30), try value(&s, id, pt), 1e-6);

    // An arc: from t = 0 to a half turn; its ends stay on it as it grows.
    const h = try addEllipse(&s, gpa, .{ .x = 40, .y = 0 }, .{ .x = 50, .y = 0 }, 5, .{ 0, std.math.pi }, false);
    _ = try s.solve(gpa);
    try testing.expectEqual(@as(usize, 12), (try s.analyse(gpa, arena.allocator())).dof);
    const ha = s.geometry.items[h].group;
    try testing.expectEqualStrings(ellipse_arc_type, (try object(&s, ha)).typeName());
    try apply(&s, gpa, gpa, ha, try param(&s, ha, "a"), 15);
    const e = s.geometry.items[h].kind.ellipse;
    for (e.ends.?) |q| {
        var l: root.geometry.Local = .{ .s = s.store() };
        try testing.expectApproxEqAbs(0, l.onEllipse(l.p(q), e).v, 1e-6);
    }
    var segs: std.ArrayList(geom.Segment) = .empty;
    defer segs.deinit(gpa);
    try s.appendSegments(gpa, s.geometry.items[h], &segs);
    try testing.expectEqual(@as(usize, 1), segs.items.len);
    try testing.expect(segs.items[0] == .arc);
}

test "transforms over an object's geometry: its own constraints before, outside ones after" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    // A circle skewed 30° and squashed: an exact ellipse; r still 10.
    const c = try addCircle(&s, gpa, .{ .x = -30, .y = 0 }, 10, false);
    const oc = s.geometry.items[c].group;
    try setTransform(&s, gpa, gpa, oc, .{ .skew_x = std.math.degreesToRadians(30), .scale_y = 0.7 });
    const line = try s.addSegment(gpa, .{ .x = -55, .y = -14 }, .{ .x = -5, .y = -12 }, false);
    _ = try s.addConstraint(gpa, .{ .kind = .{ .tangent = .{ .a = line, .b = c } } });
    try testing.expect((try s.solve(gpa)).solved);
    const pr = (try object(&s, oc)).paramNamed("r").?.id;
    try apply(&s, gpa, gpa, oc, pr, 10);
    try testing.expectApproxEqAbs(10, try value(&s, oc, pr), 1e-6);
    {
        // The line touches the curve as drawn: its conics, mapped.
        var segs: std.ArrayList(geom.Segment) = .empty;
        defer segs.deinit(gpa);
        try s.appendSegments(gpa, s.geometry.items[c], &segs);
        const p0 = try s.point(.{ .geom = line, .role = .start });
        const p1 = try s.point(.{ .geom = line, .role = .end });
        const d: Point = .{ .x = p1.x - p0.x, .y = p1.y - p0.y };
        const len = @sqrt(d.x * d.x + d.y * d.y);
        var least: f64 = std.math.inf(f64);
        var most: f64 = -std.math.inf(f64);
        for (segs.items) |sg| for (0..513) |i| {
            const q = sg.at(@as(f64, @floatFromInt(i)) / 512.0);
            const off = ((q.x - p0.x) * d.y - (q.y - p0.y) * d.x) / len;
            least = @min(least, off);
            most = @max(most, off);
        };
        // All on one side, touching.
        try testing.expect(@min(@abs(least), @abs(most)) < 1e-3);
        try testing.expect(least > -1e-3 or most < 1e-3);
    }
    {
        // Turned again after its centre moved in its own coordinates (r
        // applied, the line held tangent): about its centre as it is now,
        // which stays where it is drawn.
        const at = try s.point(.{ .geom = c, .role = .centre });
        try setTransform(&s, gpa, gpa, oc, .{ .rotate = 1, .skew_x = std.math.degreesToRadians(30), .scale_y = 0.7 });
        const now = try s.point(.{ .geom = c, .role = .centre });
        try testing.expectApproxEqAbs(at.x, now.x, 1e-9);
        try testing.expectApproxEqAbs(at.y, now.y, 1e-9);
    }
    // A rectangle turned 30°, a line's end held to its corner after the
    // turn; the rectangle stays 30 × 20 in its own coordinates.
    const orr = try addRect(&s, gpa, .corners, .{ .x0 = 10, .y0 = -10, .x1 = 40, .y1 = 10 }, false);
    var k = s.constraints.items.len;
    const bottom = (try object(&s, orr)).geometry.items[Rect.bottom];
    while (k > 0) {
        k -= 1;
        const ck = s.constraints.items[k].kind;
        if (ck == .parallel and (ck.parallel.a == bottom or ck.parallel.b == bottom)) {
            try s.removeConstraint(@intCast(k));
            break;
        }
    }
    try setTransform(&s, gpa, gpa, orr, .{ .rotate = std.math.degreesToRadians(30) });
    const top = (try object(&s, orr)).geometry.items[Rect.top];
    const lead = try s.addSegment(gpa, .{ .x = 60, .y = 25 }, .{ .x = 45, .y = 15 }, false);
    _ = try s.addConstraint(gpa, .{ .kind = .{ .coincident = .{ .{ .geom = lead, .role = .end }, .{ .geom = top, .role = .start } } } });
    try testing.expect((try s.solve(gpa)).solved);
    const e = try s.point(.{ .geom = lead, .role = .end });
    const corner = try s.point(.{ .geom = top, .role = .start });
    try testing.expectApproxEqAbs(corner.x, e.x, 1e-9);
    try testing.expectApproxEqAbs(corner.y, e.y, 1e-9);
    // Free, the rectangle's own size gives a little too (least change);
    // its shape is its own: still square-cornered.
    const w = (try object(&s, orr)).paramNamed("w").?.id;
    const w0 = try value(&s, orr, w);
    // Turned again and again (the lead's end follows): its size does not
    // drift.
    for (0..100) |i| try setTransform(&s, gpa, gpa, orr, .{ .rotate = std.math.degreesToRadians(30 + @as(f64, @floatFromInt(i))) });
    try testing.expectApproxEqAbs(w0, try value(&s, orr, w), 1e-12);
    const e2 = try s.point(.{ .geom = lead, .role = .end });
    const corner2 = try s.point(.{ .geom = top, .role = .start });
    try testing.expectApproxEqAbs(corner2.x, e2.x, 1e-9);
    try testing.expectApproxEqAbs(corner2.y, e2.y, 1e-9);
}

test "a round-rect's corner arc's centre dragged sets its radius, the sides staying" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addRoundRect(&s, gpa, .corners, .{ .x0 = 0, .y0 = 0, .x1 = 40, .y1 = 30 }, 6, false);
    _ = try s.solve(gpa);
    const first = (try object(&s, id)).geometry.items[0];
    // The top right corner's arc: its centre (34, 24) to (30, 21).
    const p: PointRef = .{ .geom = first + RoundRect.arcs[1], .role = .centre };
    const d = dragParam(&s, id, p, .{ .x = 30, .y = 21 }).?;
    try testing.expectApproxEqAbs(9.5, d.value, 1e-9);
    try apply(&s, gpa, gpa, id, d.param, d.value);
    const c = try s.point(p);
    try testing.expectApproxEqAbs(30.5, c.x, 1e-6);
    try testing.expectApproxEqAbs(20.5, c.y, 1e-6);
    // The right side stays at 40.
    try testing.expectApproxEqAbs(40, (try s.point(.{ .geom = first + RoundRect.right, .role = .start })).x, 1e-6);
    // Not a corner's centre: none.
    try testing.expect(dragParam(&s, id, .{ .geom = first + RoundRect.right, .role = .start }, .{ .x = 50, .y = 10 }) == null);
}

test "a round-rect's side dragged out changes its width only" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addRoundRect(&s, gpa, .corners, .{ .x0 = 0, .y0 = 0, .x1 = 40, .y1 = 30 }, 6, false);
    _ = try s.solve(gpa);
    const first = (try object(&s, id)).geometry.items[0];
    _ = try s.dragSegment(gpa, gpa, first + RoundRect.right, .{ .x = 8, .y = 0 });
    try testing.expectApproxEqAbs(48, try value(&s, id, try param(&s, id, "w")), 1e-6);
    try testing.expectApproxEqAbs(30, try value(&s, id, try param(&s, id, "h")), 1e-6);
    try testing.expectApproxEqAbs(6, try value(&s, id, try param(&s, id, "r")), 1e-6);
    // The left side stays.
    try testing.expectApproxEqAbs(0, (try s.point(.{ .geom = first + RoundRect.left, .role = .start })).x, 1e-6);
}

test "a slot: centres, radius and turn free; parameters measure and apply, the ends kept tangent" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addSlot(&s, gpa, .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 10 }, 4, false);
    _ = try s.solve(gpa);
    const an = try s.analyse(gpa, arena.allocator());
    try testing.expectEqual(@as(usize, 5), an.dof);
    try testing.expectEqual(@as(usize, 0), an.redundant.len);
    try testing.expectEqual(@as(usize, 0), an.conflicting.len);
    try testing.expectEqualStrings(slot_type, (try object(&s, id)).typeName());
    const len = try param(&s, id, "length");
    const r = try param(&s, id, "r");
    const ang = try param(&s, id, "angle");
    try testing.expectApproxEqAbs(@sqrt(1000.0), try value(&s, id, len), 1e-9);
    try testing.expectApproxEqAbs(4, try value(&s, id, r), 1e-9);
    try apply(&s, gpa, gpa, id, r, 6);
    try testing.expectApproxEqAbs(6, try value(&s, id, r), 1e-6);
    try testing.expectApproxEqAbs(@sqrt(1000.0), try value(&s, id, len), 1e-6);
    try apply(&s, gpa, gpa, id, ang, 0);
    try testing.expectApproxEqAbs(0, try value(&s, id, ang), 1e-6);
    // Still a slot: its sides parallel to the join of the centres, r away.
    const g0: GeomId = 3;
    const c0 = try s.point(.{ .geom = g0 + Slot.first, .role = .centre });
    const st = try s.point(.{ .geom = g0 + Slot.side, .role = .start });
    const en = try s.point(.{ .geom = g0 + Slot.side, .role = .end });
    try testing.expectApproxEqAbs(st.y, en.y, 1e-6);
    try testing.expectApproxEqAbs(6, @abs(c0.y - st.y), 1e-6);
}

test "an arc slot, round or flat ends: centre, radius, width and ends free; parameters apply" {
    const gpa = testing.allocator;
    for ([_]ArcSlotEnds{ .round, .flat }) |ends| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var s = try Sketch.init(gpa);
        defer s.deinit(gpa);
        const id = try addArcSlot(&s, gpa, ends, .{ .x = 5, .y = 5 }, 20, 0.3, 2.0, 6, false);
        _ = try s.solve(gpa);
        const an = try s.analyse(gpa, arena.allocator());
        try testing.expectEqual(@as(usize, 6), an.dof);
        try testing.expectEqual(@as(usize, 0), an.redundant.len);
        try testing.expectEqual(@as(usize, 0), an.conflicting.len);
        const r = try param(&s, id, "r");
        const w = try param(&s, id, "width");
        const t1 = try param(&s, id, "end");
        try testing.expectApproxEqAbs(20, try value(&s, id, r), 1e-9);
        try testing.expectApproxEqAbs(6, try value(&s, id, w), 1e-9);
        try testing.expectApproxEqAbs(2.0, try value(&s, id, t1), 1e-9);
        try apply(&s, gpa, gpa, id, w, 10);
        try testing.expectApproxEqAbs(10, try value(&s, id, w), 1e-6);
        try testing.expectApproxEqAbs(20, try value(&s, id, r), 1e-6);
        try apply(&s, gpa, gpa, id, t1, 2.5);
        try testing.expectApproxEqAbs(2.5, try value(&s, id, t1), 1e-6);
        try testing.expectApproxEqAbs(10, try value(&s, id, w), 1e-6);
        // The outer arc 25 from the centre, the inner 15.
        const g0: GeomId = 3;
        const c = try s.point(.{ .geom = g0 + ArcSlot.outer, .role = .centre });
        const o = try s.point(.{ .geom = g0 + ArcSlot.outer, .role = .end });
        const i = try s.point(.{ .geom = g0 + ArcSlot.inner, .role = .end });
        try testing.expectApproxEqAbs(25, std.math.hypot(o.x - c.x, o.y - c.y), 1e-6);
        try testing.expectApproxEqAbs(15, std.math.hypot(i.x - c.x, i.y - c.y), 1e-6);
    }
}

test "a round-rect's height set by a dimension keeps its radius; too small for its corners, refused" {
    const gpa = testing.allocator;
    var s = try Sketch.init(gpa);
    defer s.deinit(gpa);
    const id = try addRoundRect(&s, gpa, .corners, .{ .x0 = 0, .y0 = 0, .x1 = 40, .y1 = 30 }, 6, false);
    _ = try s.solve(gpa);
    const first = (try object(&s, id)).geometry.items[0];
    const ci: root.ConstraintId = @intCast(s.constraints.items.len);
    _ = try s.addConstraint(gpa, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = first + RoundRect.top, .role = .start }, .line = first + RoundRect.bottom, .value = 20 } } });
    var res = try s.solve(gpa);
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(20, try value(&s, id, try param(&s, id, "h")), 1e-6);
    try testing.expectApproxEqAbs(40, try value(&s, id, try param(&s, id, "w")), 1e-6);
    try testing.expectApproxEqAbs(6, try value(&s, id, try param(&s, id, "r")), 1e-6);
    // The height is what was asked: nothing gave to fit.
    try testing.expectEqual(@as(usize, 0), s.last.gave_n);
    // Below twice the radius: the radius gives (and the solve holds no
    // corner turned the other way), or the value is refused.
    try s.setValue(ci, 8);
    res = try s.solve(gpa);
    // Its sides would have no length (a slot, not a round-rect): refused,
    // nothing moved, its radius kept.
    try testing.expect(!res.solved);
    try testing.expect(s.last.no_room);
    try testing.expectApproxEqAbs(20, try value(&s, id, try param(&s, id, "h")), 1e-6);
    try testing.expectApproxEqAbs(6, try value(&s, id, try param(&s, id, "r")), 1e-6);
    // 14: room for its corners, the radius kept.
    try s.setValue(ci, 14);
    res = try s.solve(gpa);
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(6, try value(&s, id, try param(&s, id, "r")), 1e-6);
}

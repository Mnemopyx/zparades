//! Symmetry (Mnemopyx, 2026-12-23): geometry reflected across a line,
//! turned n times about a centre, or both (one sector drawn, reflected
//! within each turn, as a snowflake is), the copies linked to their
//! originals.
//!
//! What is copied stays as it was drawn, ordinary geometry (the
//! `members`). Its copies (`images`) are real geometry too, each with an
//! ID of its own, so they are picked, snapped to, trimmed, inked, filled
//! and constrained as any other is; but they add no unknowns. Each of a
//! copy's coordinates follows its original's (`geometry.Follow`), worked
//! out from it, the axis and the centre wherever a solve reads it. So a
//! copy is its original's image exactly, always; a constraint put on a
//! copy holds the original; a copy dragged drags its original; and many
//! copies cost a solve no more than one.
//!
//! The copies are a macro object (`group.Kind.symmetry`), its properties
//! `copies`, `mirrored` and `angle` (where it is reflected, when no line
//! says). Setting them keeps the copies there still are, with what holds
//! them. Exploded, the copies stay where they are, ordinary and no longer
//! linked.
//!
//! A curve that is its own image (a line on the axis, a circle about the
//! centre) gets no copy lying on it, which would be cut twice; moved off,
//! it gets one at the next edit.
//!
//! `sync` brings the copies in step with their originals after an edit: a
//! member removed takes its copies with it, a circle trimmed to an arc
//! makes arcs of them. Whoever edits a sketch calls it (Graven's
//! `applySketchEdit`).

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const Geometry = root.Geometry;
const GeomId = root.GeomId;
const GroupId = root.GroupId;
const PointRef = root.PointRef;
const Pt = root.Pt;
const VarId = root.VarId;
const ImageOf = root.geometry.ImageOf;
const Follow = root.geometry.Follow;

pub const Error = composite.Error || error{NothingToCopy};

pub const max_copies = 360;

/// A copy: geometry `g`, of member `of`, after `turn` turns, reflected
/// first when `flip`.
pub const Image = struct {
    pub const _fields = .{ .g = .{ .index_of = Geometry }, .of = .{ .index_of = Geometry } };
    g: GeomId,
    of: GeomId,
    turn: u32,
    flip: bool,
};

/// A copy that is not made: of member `of`, after `turn` turns.
pub const Without = struct {
    pub const _fields = .{ .of = .{ .index_of = Geometry } };
    of: GeomId,
    turn: u32,
    flip: bool,
};

pub const Symmetry = struct {
    pub const _fields = .{ .line = .{ .index_of = Geometry }, .members = .{ .index_of = Geometry }, .whole = .{ .index_of = Geometry }, .single = .{ .index_of = Geometry }, .guide = .{ .index_of = Geometry }, .group = .{ .index_of = root.group.Group } };
    /// The point it is turned about, if it is.
    centre: ?PointRef = null,
    /// The line it is reflected across (with a centre: its direction, the
    /// axis through the centre). None: the object's `angle`.
    line: ?GeomId = null,
    members: std.ArrayList(GeomId) = .empty,
    /// A guide's (`guide.zig`): what is symmetric about its centre by
    /// itself, so has no copies.
    whole: std.ArrayList(GeomId) = .empty,
    /// A guide's: copies let go from their originals (`guide.unlink`),
    /// which still go where it goes; and which copies those were, and those
    /// removed, so that they are not made again.
    single: std.ArrayList(GeomId) = .empty,
    without: std.ArrayList(Without) = .empty,
    images: std.ArrayList(Image) = .empty,
    /// The guide this is the drawing of: its line, from the centre to the
    /// middle of its first section's side. `line` is none; `angle` is from
    /// it.
    guide: ?GeomId = null,
    /// A linked copy of a group (`linked.zig`): `members` are the group's,
    /// each with one image, at a place of the copy's own.
    linked: ?root.linked.Place = null,
    /// The object its copies are, with its properties.
    group: GroupId,
    removed: bool = false,

    pub fn deinit(y: *Symmetry, a: Allocator) void {
        y.members.deinit(a);
        y.whole.deinit(a);
        y.single.deinit(a);
        y.without.deinit(a);
        y.images.deinit(a);
    }

    pub fn clone(y: Symmetry, a: Allocator) Allocator.Error!Symmetry {
        var c = y;
        c.members = .empty;
        c.images = .empty;
        c.whole = .empty;
        c.single = .empty;
        c.without = .empty;
        try c.single.appendSlice(a, y.single.items);
        try c.without.appendSlice(a, y.without.items);
        try c.members.appendSlice(a, y.members.items);
        try c.whole.appendSlice(a, y.whole.items);
        try c.images.appendSlice(a, y.images.items);
        return c;
    }
};

/// What makes a symmetry: about what, how often, whether reflected.
pub const Spec = struct {
    pub const _fields = .{ .line = .{ .index_of = Geometry } };
    centre: ?PointRef = null,
    line: ?GeomId = null,
    /// Radians from the x axis, when `line` is none.
    angle: f64 = 0,
    copies: u32 = 1,
    mirrored: bool = false,
};

/// Whether geometry `g` can be copied: a point or a curve with a shape of
/// its own, not the axes, infinite lines, arrays' or dials' grids.
pub fn canCopy(s: *const Sketch, g: GeomId) bool {
    if (g >= s.geometry.items.len) return false;
    const geo = s.geometry.items[g];
    if (geo.removed or geo.reference) return false;
    return switch (geo.kind) {
        .point, .segment, .circle, .arc, .ellipse, .bezier => true,
        else => false,
    };
}

/// Whether `g` can be a line to reflect across.
pub fn canReflect(s: *const Sketch, g: GeomId) bool {
    if (g >= s.geometry.items.len or s.geometry.items[g].removed) return false;
    return switch (s.geometry.items[g].kind) {
        .segment, .line, .ray => true,
        else => false,
    };
}

/// Copies geometry `gs` as `spec` says (the axis, the centre and what
/// can't be copied passed over). Added to a symmetry already made the
/// same way, when there is one, whose object is returned; else a new one.
pub fn add(s: *Sketch, a: Allocator, gs: []const GeomId, spec: Spec) Error!GroupId {
    if (spec.copies < 1 or spec.copies > max_copies or (spec.copies == 1 and !spec.mirrored)) return error.WrongKind;
    if (spec.copies > 1 and spec.centre == null) return error.NoSuchPoint;
    if (spec.mirrored and spec.line == null and spec.centre == null) return error.NoSuchGeometry;
    if (spec.centre) |c| _ = try s.pointOf(c);
    if (spec.line) |l| if (!canReflect(s, l)) return error.WrongKind;
    const same: ?usize = for (s.symmetries.items, 0..) |y, i| {
        if (y.removed or y.guide != null or y.linked != null or !std.meta.eql(y.centre, spec.centre) or !std.meta.eql(y.line, spec.line)) continue;
        const p = props(s, y) orelse continue;
        if (p.copies == spec.copies and p.mirrored == spec.mirrored and (y.line != null or !p.mirrored or p.angle == spec.angle)) break i;
    } else null;
    var members: std.ArrayList(GeomId) = .empty;
    defer members.deinit(a);
    for (gs) |g| {
        if (!canCopy(s, g) or (spec.line != null and spec.line.? == g)) continue;
        if (spec.centre) |c| if (c.geom == g and s.geometry.items[g].kind == .point) continue;
        if (std.mem.indexOfScalar(GeomId, members.items, g) != null) continue;
        if (same) |i| {
            const y = s.symmetries.items[i];
            if (std.mem.indexOfScalar(GeomId, y.members.items, g) != null or imageIn(y, g) != null) continue;
        }
        try members.append(a, g);
    }
    if (members.items.len == 0) return error.NothingToCopy;
    if (same) |i| {
        const y = &s.symmetries.items[i];
        try y.members.appendSlice(a, members.items);
        const id = y.group;
        try sync(s, a);
        return id;
    }
    // Its object: made round its first copy, the rest added by `sync`.
    const start = firstCopy(s, spec, members.items) orelse return error.NothingToCopy;
    const first = try blank(s, a, start.of);
    var ids = [_]GeomId{first};
    const id = try s.makeGroup(a, &ids, &.{}, .symmetry, true);
    try s.groups.setProp(a, id, "copies", @floatFromInt(spec.copies));
    try s.groups.setProp(a, id, "mirrored", if (spec.mirrored) 1 else 0);
    try s.groups.setProp(a, id, "angle", spec.angle);
    var y: Symmetry = .{ .centre = spec.centre, .line = spec.line, .group = id };
    try y.members.appendSlice(a, members.items);
    try y.images.append(a, .{ .g = first, .of = start.of, .turn = start.turn, .flip = start.flip });
    try s.symmetries.append(a, y);
    try sync(s, a);
    return id;
}

/// The first copy of `members` that is not one of them over again.
fn firstCopy(s: *const Sketch, spec: Spec, members: []const GeomId) ?struct { of: GeomId, turn: u32, flip: bool } {
    const y: Symmetry = .{ .centre = spec.centre, .line = spec.line, .group = root.group.none };
    const p: Props = .{ .copies = spec.copies, .mirrored = spec.mirrored, .angle = spec.angle };
    for (members) |m| {
        const mine = shape(s, m, null);
        for ([_]struct { turn: u32, flip: bool }{ .{ .turn = 0, .flip = true }, .{ .turn = 1, .flip = false } }) |o| {
            if ((o.flip and !p.mirrored) or o.turn >= p.copies) continue;
            if (!mine.same(shape(s, m, opOf(s, y, p, o.turn, o.flip, s.groups.matrix(s.geometry.items[m].group)) orelse continue))) return .{ .of = m, .turn = o.turn, .flip = o.flip };
        }
    }
    return null;
}

/// Where the points that make a curve are, to tell two apart.
pub const Shape = struct {
    p: [5]Point = undefined,
    n: usize = 0,
    /// A circle's.
    r: f64 = 0,
    kind: enum { point, circle, either_way, bezier, ordered, axis } = .ordered,

    pub fn same(x: Shape, y: Shape) bool {
        if (x.n != y.n or x.kind != y.kind or @abs(x.r - y.r) > 1e-7) return false;
        if (x.eql(y, false)) return true;
        return switch (x.kind) {
            .ordered, .circle, .point => false,
            .either_way, .bezier => x.eql(y, true),
            // An axis through a centre: the same turned half round.
            .axis => near2(x.p[0], y.p[0]) and near2(x.p[1], .{ .x = 2 * y.p[0].x - y.p[1].x, .y = 2 * y.p[0].y - y.p[1].y }),
        };
    }

    fn eql(x: Shape, y: Shape, back: bool) bool {
        for (0..x.n) |i| if (!near2(x.p[i], y.p[if (back) x.n - 1 - i else i])) return false;
        return true;
    }

    fn near2(p: Point, q: Point) bool {
        return std.math.hypot(p.x - q.x, p.y - q.y) < 1e-7;
    }
};

/// The shape of `g`, or of its copy made by `im`.
pub fn shape(s: *const Sketch, g: GeomId, im: ?ImageOf) Shape {
    const geo = s.geometry.items[g];
    var out: Shape = .{};
    const flip = if (im) |i| i.axis != .none else false;
    const list: []const Pt = switch (geo.kind) {
        .point => |p| &.{p},
        .segment => |x| &.{ x.a, x.b },
        .circle => |x| &.{x.c},
        .arc => |x| if (flip) &.{ x.c, x.b, x.a } else &.{ x.c, x.a, x.b },
        .ellipse => |x| if (x.ends) |e| (if (flip) &.{ x.c, e[1], e[0] } else &.{ x.c, e[0], e[1] }) else &.{ x.c, x.major },
        .bezier => |x| &.{ x.a, x.c1, x.c2, x.b },
        else => &.{},
    };
    out.kind = switch (geo.kind) {
        .point => .point,
        .circle => .circle,
        .segment => .either_way,
        .bezier => .bezier,
        .ellipse => |x| if (x.ends == null) .axis else .ordered,
        else => .ordered,
    };
    if (geo.kind == .circle) {
        const m = s.groups.matrix(geo.group);
        out.r = s.vars.items[geo.kind.circle.r] * std.math.hypot(m.a, m.b);
    }
    const st = s.store();
    for (list) |q| {
        const v = s.val(q);
        out.p[out.n] = if (im) |i| apply(st, i, v) else s.groups.matrix(geo.group).apply(v);
        out.n += 1;
    }
    return out;
}

pub const Props = struct { copies: u32, mirrored: bool, angle: f64 };

pub fn props(s: *const Sketch, y: Symmetry) ?Props {
    const g = s.groups.get(y.group) catch return null;
    if (g.kind != .symmetry and g.kind != .guide and g.kind != .linked) return null;
    const turned = (g.prop("rotary") orelse 1) != 0;
    return .{ .copies = if (turned) @intFromFloat(@max(1, g.prop("copies") orelse 1)) else 1, .mirrored = (g.prop("mirrored") orelse 0) != 0, .angle = g.prop("angle") orelse 0 };
}

/// The symmetry whose copies object `id` is.
pub fn ofGroup(s: *const Sketch, id: GroupId) ?*const Symmetry {
    for (s.symmetries.items) |*y| if (!y.removed and y.group == id) return y;
    return null;
}

/// Whether anything of object `id` is copied by a symmetry.
pub fn copies(s: *const Sketch, id: GroupId) bool {
    for (s.symmetries.items) |y| if (!y.removed) for (y.members.items) |g| {
        if (g < s.geometry.items.len and s.groups.within(s.geometry.items[g].group, id)) return true;
    };
    return false;
}

/// Where the copies of symmetry `id` meet their originals, each other or
/// anything else there: the constraints that hold them so, each once, none
/// that says what another does (in `scratch`). A point that meets its own
/// reflection is on the line; one that meets its own turn, at the centre.
pub fn seams(s: *const Sketch, scratch: Allocator, id: GroupId) Allocator.Error![]const root.Constraint {
    var out: std.ArrayList(root.Constraint) = .empty;
    const y = ofGroup(s, id) orelse return out.items;
    if (y.linked != null) return out.items;
    const Spot = struct { p: PointRef, at: Point };
    var spots: std.ArrayList(Spot) = .empty;
    for (s.geometry.items, 0..) |g, i| {
        // (The line reflected across meets everything on it.)
        if (g.removed or g.reference or imageIn(y.*, @intCast(i)) != null or (y.line != null and y.line.? == i)) continue;
        var buf: [3]PointRef = undefined;
        for (root.copying.pointsOf(s, @intCast(i), &buf)) |p| try spots.append(scratch, .{ .p = p, .at = s.point(p) catch continue });
    }
    std.mem.sort(Spot, spots.items, {}, struct {
        fn less(_: void, x: Spot, z: Spot) bool {
            return x.at.x < z.at.x;
        }
    }.less);
    // Points joined already are one.
    const up = try scratch.alloc(u32, spots.items.len);
    for (up, 0..) |*u, i| u.* = @intCast(i);
    const T = struct {
        fn top(l: []const u32, i: u32) u32 {
            var x = i;
            while (l[x] != x) x = l[x];
            return x;
        }
        fn at(l: []const Spot, p: PointRef) ?u32 {
            for (l, 0..) |x, i| if (std.meta.eql(x.p, p)) return @intCast(i);
            return null;
        }
    };
    for (s.constraints.items) |c| if (c.driving and c.kind == .coincident) {
        const i = T.at(spots.items, c.kind.coincident[0]) orelse continue;
        const j = T.at(spots.items, c.kind.coincident[1]) orelse continue;
        up[T.top(up, i)] = T.top(up, j);
    };
    var done: std.AutoHashMapUnmanaged([2]u32, void) = .empty;
    for (y.images.items) |im| {
        var buf: [3]PointRef = undefined;
        for (root.copying.pointsOf(s, im.g, &buf)) |p| {
            const q = s.point(p) catch continue;
            const from = original(s, p, q) orelse continue;
            const own = T.at(spots.items, from.p) orelse continue;
            // The first at or after it.
            var lo: usize = 0;
            var hi: usize = spots.items.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (spots.items[mid].at.x < q.x - root.copying.near) lo = mid + 1 else hi = mid;
            }
            while (lo < spots.items.len and spots.items[lo].at.x <= q.x + root.copying.near) : (lo += 1) {
                const x = spots.items[lo];
                if (std.math.hypot(x.at.x - q.x, x.at.y - q.y) > root.copying.near) continue;
                const mine = T.top(up, own);
                const other = T.top(up, @intCast(lo));
                const middle: ?u32 = if (y.centre) |c| (if (T.at(spots.items, c)) |i| T.top(up, i) else null) else null;
                const e = try done.getOrPut(scratch, .{ @min(mine, other), @max(mine, other) });
                if (e.found_existing) continue;
                if (other != mine and other != middle) {
                    try out.append(scratch, .{ .kind = .{ .coincident = .{ p, x.p } } });
                    continue;
                }
                // Itself: only on what it is copied about.
                if (im.flip and im.turn == 0) {
                    const l = y.line orelse continue;
                    if (!held(s, from.p, l)) try out.append(scratch, .{ .kind = .{ .point_on = .{ .p = from.p, .on = l } } });
                } else if (!im.flip) if (y.centre) |c| {
                    if (mine == middle) continue;
                    if (middle) |i| up[mine] = i;
                    try out.append(scratch, .{ .kind = .{ .coincident = .{ from.p, c } } });
                };
            }
        }
    }
    return out.items;
}

fn held(s: *const Sketch, p: PointRef, l: GeomId) bool {
    for (s.constraints.items) |c| if (c.driving) switch (c.kind) {
        .point_on => |x| if (x.on == l and std.meta.eql(x.p, p)) return true,
        .coincident => |ps| for (0..2) |i| if (std.meta.eql(ps[i], p) and ps[1 - i].geom == l) return true,
        else => {},
    };
    return false;
}

/// Sets property `name` of symmetry object `id`: `copies` (with a centre),
/// `mirrored`, `angle` (radians).
pub fn setProp(s: *Sketch, a: Allocator, id: GroupId, name: []const u8, value: f64) composite.Error!void {
    const y = ofGroup(s, id) orelse return error.NotAnObject;
    if (y.guide != null) return root.guide.setProp(s, a, id, name, value);
    var p = props(s, y.*) orelse return error.NotAnObject;
    if (!std.math.isFinite(value)) return error.WrongKind;
    if (std.mem.eql(u8, name, "copies")) {
        if (!(value >= 1) or value > max_copies or (value > 1 and y.centre == null)) return error.WrongKind;
        p.copies = @intFromFloat(@round(value));
    } else if (std.mem.eql(u8, name, "mirrored")) {
        p.mirrored = value != 0;
        if (p.mirrored and y.line == null and y.centre == null) return error.WrongKind;
    } else if (std.mem.eql(u8, name, "angle")) {
        p.angle = value;
    } else return error.WrongKind;
    if (p.copies == 1 and !p.mirrored) return error.WrongKind;
    try s.groups.setProp(a, id, name, if (std.mem.eql(u8, name, "copies")) @floatFromInt(p.copies) else value);
    try sync(s, a);
}

/// Geometry `g2`, cut from member `g`, is copied wherever `g` is.
pub fn also(s: *Sketch, a: Allocator, g: GeomId, g2: GeomId) Allocator.Error!void {
    for (s.symmetries.items) |*y| if (!y.removed) for ([_]*std.ArrayList(GeomId){ &y.members, &y.whole, &y.single }) |list| {
        if (std.mem.indexOfScalar(GeomId, list.items, g) == null) continue;
        if (std.mem.indexOfScalar(GeomId, list.items, g2) == null) try list.append(a, g2);
    };
}

/// An object was made again (`composite.setProp`), geometry `old` now
/// `made`: where any of it was copied, all of the new is.
pub fn followRemap(s: *Sketch, a: Allocator, old: []const GeomId, made: []const GeomId, remap: *const composite.Remap) Allocator.Error!void {
    for (s.symmetries.items) |*y| {
        if (y.removed) continue;
        var any = false;
        for (y.members.items) |*m| if (std.mem.indexOfScalar(GeomId, old, m.*) != null) {
            any = true;
            const to = remap.get(m.*) orelse continue;
            for (y.images.items) |*im| if (im.of == m.*) {
                im.of = to;
            };
            m.* = to;
        };
        for (y.whole.items) |g| if (std.mem.indexOfScalar(GeomId, old, g) != null) {
            var k: usize = 0;
            while (k < y.whole.items.len) {
                if (std.mem.indexOfScalar(GeomId, old, y.whole.items[k]) != null) _ = y.whole.orderedRemove(k) else k += 1;
            }
            for (made) |n| if (canCopy(s, n) and s.geometry.items[n].kind != .point) try y.whole.append(a, n);
            break;
        };
        if (y.line) |l| y.line = remap.get(l) orelse l;
        if (y.centre) |*c| c.geom = remap.get(c.geom) orelse c.geom;
        if (!any) continue;
        for (made) |g| if (canCopy(s, g) and std.mem.indexOfScalar(GeomId, y.members.items, g) == null) try y.members.append(a, g);
    }
}

fn imageIn(y: Symmetry, g: GeomId) ?Image {
    for (y.images.items) |im| if (im.g == g) return im;
    return null;
}

/// The symmetry and copy geometry `g` is, if it is one.
fn find(s: *const Sketch, g: GeomId) ?struct { y: *const Symmetry, im: Image } {
    for (s.symmetries.items) |*y| if (!y.removed) if (imageIn(y.*, g)) |im| return .{ .y = y, .im = im };
    return null;
}

/// The copy of `p`'s original that stands at `to`: the original's point,
/// and where it must go. Null when `p` is no copy's.
pub fn original(s: *const Sketch, p: PointRef, to: Point) ?struct { p: PointRef, to: Point } {
    const f = find(s, p.geom) orelse return null;
    // (A linked copy has a place of its own to go to.)
    if (f.y.linked != null) return null;
    var o = p;
    o.geom = f.im.of;
    if (f.im.flip and swaps(s.geometry.items[p.geom])) o.role = switch (p.role) {
        .start => .end,
        .end => .start,
        else => p.role,
    };
    return .{ .p = o, .to = (matrix(s, f.y.*, f.im.turn, f.im.flip).inverse() orelse return null).apply(to) };
}

/// Curve `g` and a place on it, by its original (through copies of
/// copies); itself when it is no copy.
pub fn originalAt(s: *const Sketch, g: GeomId, q: Point) struct { g: GeomId, at: Point } {
    var out: struct { g: GeomId, at: Point } = .{ .g = g, .at = q };
    while (find(s, out.g)) |f| {
        const m = matrix(s, f.y.*, f.im.turn, f.im.flip).inverse() orelse break;
        out = .{ .g = f.im.of, .at = m.apply(out.at) };
    }
    return .{ .g = out.g, .at = out.at };
}

/// Whether a reflection swaps its ends: it runs counter-clockwise.
fn swaps(g: Geometry) bool {
    return g.kind == .arc or g.kind == .ellipse;
}

/// The map from an original to its copy, as things are now.
pub fn matrix(s: *const Sketch, y: Symmetry, turn: u32, flip: bool) geom.Affine {
    const im = op(s, y, turn, flip, .identity) orelse return .identity;
    const st = s.store();
    const o = apply(st, im, .{ .x = 0, .y = 0 });
    const x = apply(st, im, .{ .x = 1, .y = 0 });
    const z = apply(st, im, .{ .x = 0, .y = 1 });
    return .{ .a = x.x - o.x, .b = x.y - o.y, .c = z.x - o.x, .d = z.y - o.y, .e = o.x, .f = o.y };
}

/// Point `p` through `im`, plainly.
fn apply(st: root.geometry.Store, im: ImageOf, p: Point) Point {
    const v = struct {
        fn f(x: root.geometry.Store, q: Pt) Point {
            return .{ .x = x.vars[q.x], .y = x.vars[q.y] };
        }
    }.f;
    var q = im.mat.apply(p);
    if (im.put) |u| {
        const o = u.mat.apply(v(st, u.o));
        const t = st.vars[u.angle] + u.turn;
        const d: Point = .{ .x = q.x - o.x, .y = q.y - o.y };
        return .{ .x = st.vars[u.x] + d.x * @cos(t) - d.y * @sin(t), .y = st.vars[u.y] + d.x * @sin(t) + d.y * @cos(t) };
    }
    const c: ?Point = if (im.centre) |cp| v(st, cp) else null;
    // The axis: a point of it, and its direction.
    const Ax = struct { o: Point, t: f64 };
    const ax: ?Ax = switch (im.axis) {
        .none => null,
        .angle => |t| if (c) |cc| .{ .o = cc, .t = t } else null,
        .points => |ps| blk: {
            const p0 = v(st, ps[0]);
            const p1 = v(st, ps[1]);
            break :blk .{ .o = c orelse p0, .t = std.math.atan2(p1.y - p0.y, p1.x - p0.x) };
        },
        .line => |ln| blk: {
            const th = st.vars[ln.theta];
            const r = st.vars[ln.rho];
            break :blk .{ .o = c orelse .{ .x = r * @cos(th), .y = r * @sin(th) }, .t = th + std.math.pi / 2.0 };
        },
        .ray => |r| .{ .o = c orelse v(st, r.o), .t = st.vars[r.angle] },
    };
    if (ax) |x| {
        const d = -(q.x - x.o.x) * @sin(x.t) + (q.y - x.o.y) * @cos(x.t);
        q = .{ .x = q.x + 2 * d * @sin(x.t), .y = q.y - 2 * d * @cos(x.t) };
    }
    if (c) |cc| {
        const r: Point = .{ .x = q.x - cc.x, .y = q.y - cc.y };
        q = .{ .x = cc.x + r.x * im.cos - r.y * im.sin, .y = cc.y + r.x * im.sin + r.y * im.cos };
    }
    return q;
}

/// How the copy after `turn` turns is made; null when the axis or centre
/// is gone.
pub fn op(s: *const Sketch, y: Symmetry, turn: u32, flip: bool, mat: geom.Affine) ?ImageOf {
    return opOf(s, y, props(s, y) orelse return null, turn, flip, mat);
}

fn opOf(s: *const Sketch, y: Symmetry, p: Props, turn: u32, flip: bool, mat: geom.Affine) ?ImageOf {
    var im: ImageOf = .{ .mat = mat };
    if (y.linked) |l| {
        im.put = root.linked.put(s, l) orelse return null;
        return im;
    }
    if (y.centre) |c| im.centre = s.pointOf(c) catch return null;
    if (p.copies > 1) {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(turn)) / @as(f64, @floatFromInt(p.copies));
        im.cos = @cos(t);
        im.sin = @sin(t);
        // Quarter turns exactly.
        if (turn * 4 % p.copies == 0) {
            im.cos = @round(im.cos);
            im.sin = @round(im.sin);
        }
    }
    if (flip) if (y.guide) |l| {
        // Across the guide's line, then turned twice what the mirror is off
        // it: across the mirror, which so turns with the guide.
        if (l >= s.geometry.items.len or s.geometry.items[l].removed) return null;
        const sg = switch (s.geometry.items[l].kind) {
            .segment => |sg| sg,
            else => return null,
        };
        im.axis = .{ .points = .{ sg.a, sg.b } };
        if (p.angle != 0) {
            const c2 = @cos(2 * p.angle);
            const s2 = @sin(2 * p.angle);
            const was = im;
            im.cos = was.cos * c2 - was.sin * s2;
            im.sin = was.sin * c2 + was.cos * s2;
        }
        return im;
    };
    if (flip) im.axis = if (y.line) |l| blk: {
        if (l >= s.geometry.items.len or s.geometry.items[l].removed) return null;
        break :blk switch (s.geometry.items[l].kind) {
            .segment => |sg| .{ .points = .{ sg.a, sg.b } },
            .line => |ln| .{ .line = .{ .theta = ln.theta, .rho = ln.rho } },
            .ray => |r| .{ .ray = .{ .o = r.o, .angle = r.angle } },
            else => return null,
        };
    } else .{ .angle = p.angle };
    return im;
}

/// New geometry like `of`, its vars its own, fixed (they follow).
pub fn blank(s: *Sketch, a: Allocator, of: GeomId) Allocator.Error!GeomId {
    var g = s.geometry.items[of];
    g.kind = try blankKind(s, a, g);
    g.group = root.group.none;
    g.physical_when = try a.dupe(u8, g.physical_when);
    return s.add(a, g);
}

pub fn blankKind(s: *Sketch, a: Allocator, g: Geometry) Allocator.Error!@FieldType(Geometry, "kind") {
    const N = struct {
        fn pt(sk: *Sketch, al: Allocator, p: Pt) Allocator.Error!Pt {
            return sk.pt(al, sk.val(p), true);
        }
    };
    return switch (g.kind) {
        .point => |p| .{ .point = try N.pt(s, a, p) },
        .segment => |x| .{ .segment = .{ .a = try N.pt(s, a, x.a), .b = try N.pt(s, a, x.b) } },
        .circle => |x| .{ .circle = .{ .c = try N.pt(s, a, x.c), .r = try s.newVar(a, s.vars.items[x.r], true) } },
        .arc => |x| .{ .arc = .{ .c = try N.pt(s, a, x.c), .a = try N.pt(s, a, x.a), .b = try N.pt(s, a, x.b), .by = x.by, .through = if (x.through) |t| try N.pt(s, a, t) else null } },
        .ellipse => |x| .{ .ellipse = .{ .c = try N.pt(s, a, x.c), .major = try N.pt(s, a, x.major), .minor = try N.pt(s, a, x.minor), .ends = if (x.ends) |e| .{ try N.pt(s, a, e[0]), try N.pt(s, a, e[1]) } else null } },
        .bezier => |x| .{ .bezier = .{ .a = try N.pt(s, a, x.a), .c1 = try N.pt(s, a, x.c1), .c2 = try N.pt(s, a, x.c2), .b = try N.pt(s, a, x.b) } },
        else => g.kind,
    };
}

/// Whether two geometries have the same unknowns to give each other.
pub fn alike(x: Geometry, y: Geometry) bool {
    if (std.meta.activeTag(x.kind) != std.meta.activeTag(y.kind)) return false;
    return switch (x.kind) {
        .arc => |p| (p.through == null) == (y.kind.arc.through == null),
        .ellipse => |p| (p.ends == null) == (y.kind.ellipse.ends == null),
        else => true,
    };
}

/// Brings every symmetry's copies in step with their originals and their
/// properties (see the file's comment). One whose object was exploded, or
/// whose line or centre is gone, lets its copies go, ordinary geometry
/// where they are; one with nothing left to copy goes.
/// Parallels (`offset.zig`) with them: either may be of the other.
pub fn sync(s: *Sketch, a: Allocator) composite.Error!void {
    if (s.symmetries.items.len == 0 and s.offsets.items.len == 0) return;
    try root.offset.tidy(s, a);
    try tidy(s, a);
    try root.offset.tidy(s, a);
    try link(s, a);
}

fn tidy(s: *Sketch, a: Allocator) composite.Error!void {
    for (0..s.symmetries.items.len) |yi| {
        var y = s.symmetries.items[yi];
        if (y.removed) continue;
        if (y.linked != null) {
            try root.linked.tidy(s, a, &s.symmetries.items[yi]);
            continue;
        }
        defer s.symmetries.items[yi] = y;
        var k: usize = 0;
        while (k < y.members.items.len) {
            if (canCopy(s, y.members.items[k])) k += 1 else _ = y.members.orderedRemove(k);
        }
        k = 0;
        while (k < y.whole.items.len) {
            if (canCopy(s, y.whole.items[k])) k += 1 else _ = y.whole.orderedRemove(k);
        }
        k = 0;
        while (k < y.single.items.len) {
            if (canCopy(s, y.single.items[k])) k += 1 else _ = y.single.orderedRemove(k);
        }
        const grouped = props(s, y) != null;
        const able = grouped and op(s, y, 0, props(s, y).?.mirrored, .identity) != null;
        const alone = y.members.items.len == 0 and y.guide == null;
        if (!able or alone) {
            for (y.images.items) |im| {
                const g = &s.geometry.items[im.g];
                if (g.removed) continue;
                if (alone) {
                    try s.removeGeometry(im.g);
                    continue;
                }
                var buf: [10]VarId = undefined;
                for (s.varsOf(g.*, &buf)) |v| s.fixed.items[v] = false;
            }
            if (grouped) {
                if (alone) try s.groups.remove(a, y.group) else try s.ungroup(a, y.group);
            }
            y.removed = true;
            continue;
        }
        const p = props(s, y).?;
        // Copies no longer wanted (fewer turns, a member gone), or gone.
        k = 0;
        while (k < y.images.items.len) {
            const im = y.images.items[k];
            // One removed by itself is not made again.
            if (y.guide != null and s.geometry.items[im.g].removed and std.mem.indexOfScalar(GeomId, y.members.items, im.of) != null)
                try y.without.append(a, .{ .of = im.of, .turn = im.turn, .flip = im.flip });
            const wanted = std.mem.indexOfScalar(GeomId, y.members.items, im.of) != null and im.turn < p.copies and (!im.flip or p.mirrored) and !s.geometry.items[im.g].removed;
            if (wanted) {
                k += 1;
                continue;
            }
            if (!s.geometry.items[im.g].removed) try s.removeGeometry(im.g);
            const list = &(try s.groups.get(y.group)).geometry;
            if (std.mem.indexOfScalar(GeomId, list.items, im.g)) |i| _ = list.orderedRemove(i);
            s.geometry.items[im.g].group = root.group.none;
            _ = y.images.orderedRemove(k);
        }
        for (y.members.items) |m| for (0..p.copies) |t| for ([_]bool{ false, true }) |flip| {
            if ((t == 0 and !flip) or (flip and !p.mirrored)) continue;
            const turn: u32 = @intCast(t);
            const have: ?GeomId = for (y.images.items) |im| {
                if (im.of == m and im.turn == turn and im.flip == flip) break im.g;
            } else null;
            const g = have orelse blk: {
                if (for (y.without.items) |w| {
                    if (w.of == m and w.turn == turn and w.flip == flip) break true;
                } else false) continue;
                // Not over the original, or over another copy of it.
                const mat = s.groups.matrix(s.geometry.items[m].group);
                const it = shape(s, m, op(s, y, turn, flip, mat) orelse continue);
                if (it.same(shape(s, m, null))) continue;
                const over = for (y.images.items) |im| {
                    if (im.of == m and it.same(shape(s, m, op(s, y, im.turn, im.flip, mat) orelse continue))) break true;
                } else false;
                if (over or (y.guide != null and taken(s, it, m))) continue;
                const n = try blank(s, a, m);
                try s.groups.addGeometry(a, s.geometry.items, n, y.group);
                try y.images.append(a, .{ .g = n, .of = m, .turn = turn, .flip = flip });
                break :blk n;
            };
            const from = s.geometry.items[m];
            if (!alike(s.geometry.items[g], from)) s.geometry.items[g].kind = try blankKind(s, a, from);
            const to = &s.geometry.items[g];
            to.construction = from.construction;
            if (!std.mem.eql(u8, to.physical_when, from.physical_when)) to.physical_when = try a.dupe(u8, from.physical_when);
        };
    }
}

/// Whether geometry like `m` is where a copy of it, `it`, would lie: in a
/// guide what is there already is not drawn over.
pub fn taken(s: *const Sketch, it: Shape, m: GeomId) bool {
    for (s.geometry.items, 0..) |g, i| {
        if (g.removed or i == m or g.construction != s.geometry.items[m].construction or !canCopy(s, @intCast(i))) continue;
        if (it.same(shape(s, @intCast(i), null))) return true;
    }
    return false;
}

/// Makes the table of what images' vars follow (`Sketch.follow`,
/// `image_ops`) again, and puts them there: after `sync`, or reading a
/// file.
pub fn link(s: *Sketch, a: Allocator) Allocator.Error!void {
    s.follow.clearRetainingCapacity();
    s.image_ops.clearRetainingCapacity();
    s.joints.clearRetainingCapacity();
    const any = for (s.symmetries.items) |y| {
        if (!y.removed) break true;
    } else for (s.offsets.items) |y| {
        if (!y.removed) break true;
    } else false;
    if (!any) return;
    try s.follow.appendNTimes(a, null, s.vars.items.len);
    for (s.symmetries.items) |y| {
        if (y.removed) continue;
        for (y.images.items) |im| {
            if (im.g >= s.geometry.items.len or im.of >= s.geometry.items.len) continue;
            const to = s.geometry.items[im.g];
            const from = s.geometry.items[im.of];
            if (to.removed or from.removed or !alike(to, from)) continue;
            const o = op(s, y, im.turn, im.flip, s.groups.matrix(from.group)) orelse continue;
            const by: u32 = @intCast(s.image_ops.items.len);
            try s.image_ops.append(a, o);
            const L = struct {
                s: *Sketch,
                by: u32,

                fn pt(l: @This(), t: Pt, f: Pt) void {
                    l.put(t.x, .{ .by = l.by, .src = f, .what = .x });
                    l.put(t.y, .{ .by = l.by, .src = f, .what = .y });
                }

                fn put(l: @This(), v: VarId, f: Follow) void {
                    l.s.follow.items[v] = f;
                    l.s.fixed.items[v] = true;
                }
            };
            const l: L = .{ .s = s, .by = by };
            switch (to.kind) {
                .point => |x| l.pt(x, from.kind.point),
                .segment => |x| {
                    l.pt(x.a, from.kind.segment.a);
                    l.pt(x.b, from.kind.segment.b);
                },
                .circle => |x| {
                    l.pt(x.c, from.kind.circle.c);
                    l.put(x.r, .{ .by = by, .src = .{ .x = from.kind.circle.r, .y = from.kind.circle.r }, .what = .radius });
                },
                .arc => |x| {
                    const f = from.kind.arc;
                    l.pt(x.c, f.c);
                    l.pt(x.a, if (im.flip) f.b else f.a);
                    l.pt(x.b, if (im.flip) f.a else f.b);
                    if (x.through) |t| l.pt(t, f.through.?);
                },
                .ellipse => |x| {
                    const f = from.kind.ellipse;
                    l.pt(x.c, f.c);
                    l.pt(x.major, f.major);
                    l.pt(x.minor, f.minor);
                    if (x.ends) |e| {
                        l.pt(e[0], f.ends.?[if (im.flip) 1 else 0]);
                        l.pt(e[1], f.ends.?[if (im.flip) 0 else 1]);
                    }
                },
                .bezier => |x| {
                    const f = from.kind.bezier;
                    l.pt(x.a, f.a);
                    l.pt(x.c1, f.c1);
                    l.pt(x.c2, f.c2);
                    l.pt(x.b, f.b);
                },
                else => {},
            }
        }
    }
    s.refreshImages();
    try root.offset.link(s, a);
    s.refreshImages();
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

test "symmetry: where copies meet, each seam is held once" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Half an arch, its foot apart and its top on the line: reflected.
    {
        var s = try Sketch.init(a);
        const axis = try s.addSegment(a, .{ .x = 0, .y = -10 }, .{ .x = 0, .y = 20 }, true);
        const g = try s.addSegment(a, .{ .x = 0, .y = 10 }, .{ .x = 8, .y = 4 }, false);
        const id = try add(&s, a, &.{g}, .{ .line = axis, .mirrored = true });
        const list = try seams(&s, a, id);
        try testing.expectEqual(1, list.len);
        try testing.expect(list[0].kind == .point_on);
        _ = try s.addConstraint(a, list[0]);
        try testing.expectEqual(0, (try s.analyse(a, a)).redundant.len);
        try testing.expectEqual(0, (try seams(&s, a, id)).len);
    }
    // A sixth of a hexagon: closed by one.
    {
        var s = try Sketch.init(a);
        const c = try s.addPoint(a, .{ .x = 0, .y = 0 }, true);
        const g = try s.addSegment(a, .{ .x = 10, .y = 0 }, .{ .x = 5, .y = 5 * @sqrt(3.0) }, false);
        const h = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 3, .y = 0 }, false);
        const id = try add(&s, a, &.{ g, h }, .{ .centre = .{ .geom = c, .role = .point }, .copies = 6 });
        const list = try seams(&s, a, id);
        try testing.expectEqual(2, list.len);
        const before = (try s.analyse(a, a)).dof;
        for (list) |k| _ = try s.addConstraint(a, k);
        const an = try s.analyse(a, a);
        try testing.expect(an.solved);
        try testing.expectEqual(before - 4, an.dof);
    }
}

fn near(p: Point, x: f64, y: f64) !void {
    try testing.expectApproxEqAbs(x, p.x, 1e-7);
    try testing.expectApproxEqAbs(y, p.y, 1e-7);
}

fn at(s: *const Sketch, g: GeomId, role: @FieldType(PointRef, "role")) !Point {
    return s.point(.{ .geom = g, .role = role });
}

/// The copy of `of` after `turn` turns.
fn copyOf(s: *const Sketch, id: GroupId, of: GeomId, turn: u32, flip: bool) !GeomId {
    for ((ofGroup(s, id) orelse return error.TestUnexpectedResult).images.items) |im| if (im.of == of and im.turn == turn and im.flip == flip) return im.g;
    return error.TestUnexpectedResult;
}

test "mirror: the copy adds no freedom, a dimension on it holds the original, a drag of it drags the original" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const axis = try s.addSegment(a, .{ .x = 0, .y = -10 }, .{ .x = 0, .y = 10 }, true);
    const g = try s.addSegment(a, .{ .x = 5, .y = 0 }, .{ .x = 12, .y = 4 }, false);
    const r = try s.addArc(a, .{ .x = 5, .y = 5 }, .{ .x = 9, .y = 5 }, .{ .x = 5, .y = 9 }, false);
    _ = try s.solve(a);
    const free = (try s.analyse(a, a)).dof;
    const id = try add(&s, a, &.{ g, r, axis }, .{ .line = axis, .mirrored = true });
    const m = try copyOf(&s, id, g, 0, true);
    const n = try copyOf(&s, id, r, 0, true);
    try near(try at(&s, m, .start), -5, 0);
    try near(try at(&s, m, .end), -12, 4);
    // Counter-clockwise still: its ends change places.
    try near(try at(&s, n, .start), -5, 9);
    try near(try at(&s, n, .end), -9, 5);
    try testing.expectEqual(free, (try s.analyse(a, a)).dof);
    // A dimension on the copy.
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = m, .role = .start }, .b = .{ .geom = m, .role = .end }, .value = 10 } } });
    const res = try s.solve(a);
    try testing.expect(res.solved);
    const p = try at(&s, g, .start);
    const q = try at(&s, g, .end);
    try testing.expectApproxEqAbs(10, std.math.hypot(q.x - p.x, q.y - p.y), 1e-7);
    const an = try s.analyse(a, a);
    try testing.expectEqual(free - 1, an.dof);
    try testing.expectEqual(0, an.redundant.len);
    // The copy dragged: its original matches it, the axis stays.
    _ = try s.drag(a, a, .{ .geom = n, .role = .centre }, .{ .x = -7, .y = 8 });
    try near(try at(&s, r, .centre), 7, 8);
    try near(try at(&s, axis, .start), 0, -10);
    // The axis moved: the copy goes, the original stays.
    _ = try s.dragSegment(a, a, axis, .{ .x = 1, .y = 0 });
    try near(try at(&s, r, .centre), 7, 8);
    try near(try at(&s, n, .centre), -5, 8);
}

test "a snowflake: one half sector, reflected and turned six times, closed across its axes; counts changed; exploded" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const t = std.math.pi / 6.0;
    const g = try s.addSegment(a, .{ .x = 10, .y = 0 }, .{ .x = 8 * @cos(t), .y = 8 * @sin(t) }, false);
    // Its first end on the x axis, where it is reflected.
    _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = .{ .geom = g, .role = .start }, .on = 1 } } });
    const id = try add(&s, a, &.{g}, .{ .centre = .{ .geom = root.origin }, .copies = 6, .mirrored = true });
    // Its other end on the next axis: where it meets its own copy.
    const next = try copyOf(&s, id, g, 1, true);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = .end }, .{ .geom = next, .role = .end } } } });
    try testing.expect((try s.solve(a)).solved);
    const count = struct {
        fn f(sk: *const Sketch) usize {
            var n: usize = 0;
            for (sk.geometry.items) |x| if (!x.removed and x.kind == .segment) {
                n += 1;
            };
            return n;
        }
    }.f;
    try testing.expectEqual(12, count(&s));
    const ch = try s.profiles(a);
    try testing.expectEqual(1, ch.wires.len);
    try testing.expectEqual(0, ch.open);
    const enclosing = try root.enclosed.curves(&s, a);
    try testing.expect(enclosing[g] and enclosing[next]);
    // The tip pulled out by a copy: all of them.
    const two = try copyOf(&s, id, g, 2, false);
    const c120 = @cos(4 * t);
    const s120 = @sin(4 * t);
    _ = try s.drag(a, a, .{ .geom = two, .role = .start }, .{ .x = 14 * c120, .y = 14 * s120 });
    try near(try at(&s, g, .start), 14, 0);
    // Eight: the copies there still are keep their IDs.
    try setProp(&s, a, id, "copies", 8);
    try testing.expectEqual(16, count(&s));
    try testing.expectEqual(two, try copyOf(&s, id, g, 2, false));
    try near(try at(&s, two, .start), 0, 14);
    try setProp(&s, a, id, "mirrored", 0);
    try testing.expectEqual(8, count(&s));
    // Exploded: ordinary, where they are.
    try s.ungroup(a, id);
    try sync(&s, a);
    try testing.expectEqual(8, count(&s));
    _ = try s.drag(a, a, .{ .geom = two, .role = .start }, .{ .x = 1, .y = 20 });
    try near(try at(&s, two, .start), 1, 20);
    try near(try at(&s, g, .start), 14, 0);
}

test "copies follow what becomes of their originals: a circle trimmed by its copy, one cut in two, one removed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const c = try s.addCircle(a, .{ .x = 10, .y = 0 }, 3, false);
    const l = try s.addSegment(a, .{ .x = 5, .y = 0 }, .{ .x = 15, .y = 0 }, false);
    const id = try add(&s, a, &.{ c, l }, .{ .line = 2, .mirrored = true });
    const c2 = try copyOf(&s, id, c, 0, true);
    // The copy's top half.
    _ = try root.trim.trim(&s, a, c2, .{ .x = -10, .y = 3 });
    try sync(&s, a);
    try testing.expect(s.geometry.items[c].kind == .arc);
    try testing.expect(s.geometry.items[c2].kind == .arc);
    try testing.expect((try s.solve(a)).solved);
    try near(try at(&s, c2, .start), -13, 0);
    try near(try at(&s, c2, .end), -7, 0);
    // The line's middle: its other part is copied too.
    const m = try root.trim.trim(&s, a, l, .{ .x = 10, .y = 0 });
    try sync(&s, a);
    const tail = try copyOf(&s, id, m.second.?, 0, true);
    try testing.expect((try s.solve(a)).solved);
    try near(try at(&s, tail, .start), -13, 0);
    // Added to the same symmetry, not to a second.
    const x = try s.addPoint(a, .{ .x = 4, .y = 4 }, false);
    try testing.expectEqual(id, try add(&s, a, &.{ x, c }, .{ .line = 2, .mirrored = true }));
    try near(try at(&s, try copyOf(&s, id, x, 0, true), .point), -4, 4);
    // Removed: its copy goes with it.
    try s.removeGeometry(c);
    try sync(&s, a);
    try testing.expect(s.geometry.items[c2].removed);
    try testing.expect((try s.solve(a)).solved);
}

test "what is its own image is not copied over itself, until it is moved off" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const stem = try s.addSegment(a, .{ .x = 0, .y = 2 }, .{ .x = 0, .y = 9 }, false);
    const hub = try s.addCircle(a, .{ .x = 0, .y = 0 }, 1, false);
    const bar = try s.addSegment(a, .{ .x = -20, .y = 0 }, .{ .x = 20, .y = 0 }, false);
    try testing.expectError(error.NothingToCopy, add(&s, a, &.{ stem, hub }, .{ .line = 2, .mirrored = true }));
    const id = try add(&s, a, &.{ stem, hub, bar }, .{ .centre = .{ .geom = 0, .role = .point }, .copies = 4, .mirrored = true, .angle = std.math.pi / 2.0 });
    const n = struct {
        fn f(sk: *const Sketch, o: GroupId, g: GeomId) usize {
            var k: usize = 0;
            for (ofGroup(sk, o).?.images.items) |im| if (im.of == g) {
                k += 1;
            };
            return k;
        }
    }.f;
    try testing.expectEqual(3, n(&s, id, stem));
    try testing.expectEqual(0, n(&s, id, hub));
    try testing.expectEqual(1, n(&s, id, bar));
    _ = try s.drag(a, a, .{ .geom = stem, .role = .end }, .{ .x = 1, .y = 9 });
    try sync(&s, a);
    try testing.expectEqual(7, n(&s, id, stem));
}

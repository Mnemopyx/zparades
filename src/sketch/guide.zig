//! A guide for symmetric drawing (Mnemopyx, 2026-12-29: "a construction
//! guide tool that moves with its created geometry"): a centre, a number of
//! sections round it, and how far out it reaches. What is begun inside one
//! is copied into its other sections, linked; a shape about its centre is
//! held to the symmetry instead.
//!
//! It is one construction line and a `symmetry.Symmetry`. The line runs
//! from the centre to the middle of the first section's side: its length is
//! the short radius, its direction where the sections start. So a guide is
//! picked, snapped to, constrained, dimensioned and dragged as any line is.
//! The object of that line has the copies too, and the properties:
//!
//! | | |
//! |---|---|
//! | `copies` | its sections, 1 up |
//! | `rotary` | whether what is drawn is turned into each (1) |
//! | `mirrored` | whether it is reflected, across a line through the centre |
//! | `angle` | that line's, from the guide's own (radians) |
//! | `on` | whether it takes what is drawn (1) |
//!
//! Rotary and mirrored are chosen apart (Mnemopyx: "There is rotary
//! symmetry and then there is mirrored symmetry").
//!
//! A drawing never moves its guide while that can be helped, and a guide
//! that moves or turns takes its drawing along: `Hold`, round each edit.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");
const symmetry = @import("symmetry.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const GroupId = root.GroupId;
const VarId = root.VarId;
const Symmetry = symmetry.Symmetry;
const pi = std.math.pi;

pub const Error = composite.Error;

pub const max_sections = symmetry.max_copies;

pub const Spec = struct {
    sections: u32 = 4,
    rotary: bool = true,
    mirrored: bool = false,
    angle: f64 = 0,
};

/// A guide about `c`, the middle of its first section's side at `to`: its
/// line.
pub fn add(s: *Sketch, a: Allocator, c: Point, to: Point, spec: Spec) Error!GeomId {
    if (spec.sections < 1 or spec.sections > max_sections or !(std.math.hypot(to.x - c.x, to.y - c.y) > 1e-9)) return error.WrongKind;
    const line = try s.addSegment(a, c, to, true);
    const id = try s.makeGroup(a, &.{line}, &.{}, .guide, false);
    try s.groups.setProp(a, id, "copies", @floatFromInt(spec.sections));
    try s.groups.setProp(a, id, "rotary", if (spec.rotary) 1 else 0);
    try s.groups.setProp(a, id, "mirrored", if (spec.mirrored) 1 else 0);
    try s.groups.setProp(a, id, "angle", spec.angle);
    try s.groups.setProp(a, id, "on", 1);
    try s.symmetries.append(a, .{ .centre = .{ .geom = line, .role = .start }, .guide = line, .group = id });
    return line;
}

/// The guide object `id` is, if it is one.
pub fn ofGroup(s: *const Sketch, id: GroupId) ?*const Symmetry {
    const y = symmetry.ofGroup(s, id) orelse return null;
    return if (y.guide != null) y else null;
}

/// The guide whose line `g` is.
pub fn ofLine(s: *const Sketch, g: GeomId) ?*const Symmetry {
    for (s.symmetries.items) |*y| if (!y.removed and y.guide == g) return y;
    return null;
}

/// The guide curve or point `g` was drawn in, or copied by.
pub fn ofDrawing(s: *const Sketch, g: GeomId) ?*const Symmetry {
    for (s.symmetries.items) |*y| {
        if (y.removed or y.guide == null) continue;
        if (holds(y, g)) return y;
        for (y.images.items) |im| if (im.g == g) return y;
    }
    return null;
}

fn holds(y: *const Symmetry, g: GeomId) bool {
    for ([_][]const GeomId{ y.members.items, y.whole.items, y.single.items }) |list| if (std.mem.indexOfScalar(GeomId, list, g) != null) return true;
    return false;
}

/// Where a guide is and what it does.
pub const Frame = struct {
    c: Point,
    /// Where its first section's side is: how far, and which way.
    r: f64,
    dir: f64,
    sections: u32,
    rotary: bool,
    mirrored: bool,
    /// The mirror line's, from `dir`.
    angle: f64,
    on: bool,

    /// How often what is drawn is turned.
    pub fn turns(f: Frame) u32 {
        return if (f.rotary) f.sections else 1;
    }

    /// Whether its edge is a circle: one or two sections have no corners.
    pub fn round(f: Frame) bool {
        return f.turns() < 3;
    }

    /// Whether `p` is inside.
    pub fn contains(f: Frame, p: Point) bool {
        const d = std.math.hypot(p.x - f.c.x, p.y - f.c.y);
        if (f.round() or d == 0) return d <= f.r + 1e-9;
        const each = 2 * pi / @as(f64, @floatFromInt(f.turns()));
        const t = std.math.atan2(p.y - f.c.y, p.x - f.c.x) - f.dir;
        return d * @cos(t - @round(t / each) * each) <= f.r + 1e-9;
    }

    /// Corner `i`, counter-clockwise, from the first section's further end.
    pub fn corner(f: Frame, i: usize) Point {
        const n: f64 = @floatFromInt(f.turns());
        const far = if (f.round()) f.r else f.r / @cos(pi / n);
        return f.at(far, f.dir + (2 * @as(f64, @floatFromInt(i)) + 1) * pi / n);
    }

    /// The box its edge is in.
    pub fn box(f: Frame) geom.Box {
        if (f.round()) return .{ .x0 = f.c.x - f.r, .y0 = f.c.y - f.r, .x1 = f.c.x + f.r, .y1 = f.c.y + f.r };
        var b: geom.Box = .empty;
        for (0..f.turns()) |i| b = b.addPoint(f.corner(i));
        return b;
    }

    pub fn at(f: Frame, d: f64, t: f64) Point {
        return .{ .x = f.c.x + d * @cos(t), .y = f.c.y + d * @sin(t) };
    }

    /// How far its edge is, going out at angle `t`.
    pub fn reach(f: Frame, t: f64) f64 {
        if (f.round()) return f.r;
        const each = 2 * pi / @as(f64, @floatFromInt(f.turns()));
        const u = t - f.dir;
        return f.r / @cos(u - @round(u / each) * each);
    }

    /// Which of the parts that repeat `p` is in: numbers that are the same
    /// for places in the same one.
    pub fn part(f: Frame, p: Point) i64 {
        const n: f64 = @floatFromInt(f.turns());
        const t = std.math.atan2(p.y - f.c.y, p.x - f.c.x) - f.dir;
        const w = if (f.mirrored) (t - f.angle) / (pi / n) else if (n > 1) t / (2 * pi / n) + 0.5 else 0;
        const count: i64 = @intFromFloat(if (f.mirrored) 2 * n else n);
        return @mod(@as(i64, @intFromFloat(@floor(w))), count);
    }
};

/// Guide `y` as it is now; null: its line is gone.
pub fn frame(s: *const Sketch, y: *const Symmetry) ?Frame {
    const line = y.guide orelse return null;
    const c = s.point(.{ .geom = line, .role = .start }) catch return null;
    const e = s.point(.{ .geom = line, .role = .end }) catch return null;
    const g = s.groups.get(y.group) catch return null;
    return .{
        .c = c,
        .r = std.math.hypot(e.x - c.x, e.y - c.y),
        .dir = std.math.atan2(e.y - c.y, e.x - c.x),
        .sections = @intFromFloat(@max(1, g.prop("copies") orelse 1)),
        .rotary = (g.prop("rotary") orelse 1) != 0,
        .mirrored = (g.prop("mirrored") orelse 0) != 0,
        .angle = g.prop("angle") orelse 0,
        .on = (g.prop("on") orelse 1) != 0,
    };
}

/// The guide that takes what is begun at `p`: the smallest there that is
/// on.
pub fn at(s: *const Sketch, p: Point) ?*const Symmetry {
    var best: ?*const Symmetry = null;
    var r = std.math.inf(f64);
    for (s.symmetries.items) |*y| {
        if (y.removed) continue;
        const f = frame(s, y) orelse continue;
        if (!f.on or !f.contains(p) or f.r >= r) continue;
        best = y;
        r = f.r;
    }
    return best;
}

/// Sets a guide's property (see the file's comment), or its `radius` or
/// `direction` (radians).
pub fn setProp(s: *Sketch, a: Allocator, id: GroupId, name: []const u8, value: f64) Error!void {
    const y = ofGroup(s, id) orelse return error.NotAnObject;
    const f = frame(s, y) orelse return error.NotAnObject;
    if (!std.math.isFinite(value)) return error.WrongKind;
    const eq = std.mem.eql;
    if (eq(u8, name, "radius") or eq(u8, name, "direction")) {
        const r = if (eq(u8, name, "radius")) value else f.r;
        if (!(r > 1e-9)) return error.WrongKind;
        const e = f.at(r, if (eq(u8, name, "direction")) value else f.dir);
        const b = s.geometry.items[y.guide.?].kind.segment.b;
        s.vars.items[b.x] = e.x;
        s.vars.items[b.y] = e.y;
        return symmetry.sync(s, a);
    }
    var v = value;
    if (eq(u8, name, "copies")) {
        v = @round(value);
        if (!(v >= 1) or v > max_sections) return error.WrongKind;
    } else if (eq(u8, name, "rotary") or eq(u8, name, "mirrored") or eq(u8, name, "on")) {
        v = if (value != 0) 1 else 0;
    } else if (!eq(u8, name, "angle")) return error.WrongKind;
    try s.groups.setProp(a, id, name, v);
    try symmetry.sync(s, a);
}

/// Geometry `gs`, just drawn, given to guide `id`: copied into its other
/// sections, or, `whole`, symmetric as it is.
pub fn take(s: *Sketch, a: Allocator, id: GroupId, gs: []const GeomId, whole: bool) Error!void {
    const found = ofGroup(s, id) orelse return error.NotAnObject;
    const y = &s.symmetries.items[(@intFromPtr(found) - @intFromPtr(s.symmetries.items.ptr)) / @sizeOf(Symmetry)];
    for (gs) |g| {
        if (!symmetry.canCopy(s, g) or g == y.guide.? or ofDrawing(s, g) != null) continue;
        try (if (whole) &y.whole else &y.members).append(a, g);
    }
    try symmetry.sync(s, a);
}

/// Copy `g` let go from its original: ordinary geometry, that its guide
/// still takes along. False: it is no guide's copy.
pub fn unlink(s: *Sketch, a: Allocator, g: GeomId) Error!bool {
    for (s.symmetries.items) |*y| {
        if (y.removed or y.guide == null) continue;
        const k = for (y.images.items, 0..) |im, i| {
            if (im.g == g) break i;
        } else continue;
        const im = y.images.orderedRemove(k);
        try y.without.append(a, .{ .of = im.of, .turn = im.turn, .flip = im.flip });
        try y.single.append(a, g);
        const list = &(try s.groups.get(y.group)).geometry;
        if (std.mem.indexOfScalar(GeomId, list.items, g)) |i| _ = list.orderedRemove(i);
        s.geometry.items[g].group = root.group.none;
        var buf: [10]VarId = undefined;
        for (s.varsOf(s.geometry.items[g], &buf)) |v| s.fixed.items[v] = false;
        try symmetry.sync(s, a);
        return true;
    }
    return false;
}

/// Whether `g`, symmetric by itself when it was drawn, no longer is as its
/// guide `y` now asks (its sections, its mirror).
pub fn misfit(s: *const Sketch, y: *const Symmetry, g: GeomId) bool {
    return std.mem.indexOfScalar(GeomId, y.whole.items, g) != null and !lands(s, y, g, y.whole.items);
}

/// Whether curves `gs` together are their own image in guide `y`: each
/// turned, and reflected, lies on one of them.
pub fn fits(s: *const Sketch, y: *const Symmetry, gs: []const GeomId) bool {
    for (gs) |g| if (!lands(s, y, g, gs)) return false;
    return true;
}

/// The turn, and the reflection, all of a guide's are made of.
const steps = [_]struct { turn: u32, flip: bool }{ .{ .turn = 1, .flip = false }, .{ .turn = 0, .flip = true } };

/// Whether `g`, turned once, and reflected, lies on one of `gs`.
fn lands(s: *const Sketch, y: *const Symmetry, g: GeomId, gs: []const GeomId) bool {
    const p = symmetry.props(s, y.*) orelse return false;
    for (steps) |o| {
        if (if (o.flip) !p.mirrored else p.copies < 2) continue;
        const it = image(s, y, g, o.turn, o.flip) orelse return false;
        for (gs) |h| {
            if (it.same(symmetry.shape(s, h, null))) break;
        } else return false;
    }
    return true;
}

/// Of what guide `y` holds symmetric by itself, the one that `g` is after
/// `turn` turns, reflected first when `flip`.
pub fn twin(s: *const Sketch, y: *const Symmetry, g: GeomId, turn: u32, flip: bool) ?GeomId {
    const it = image(s, y, g, turn, flip) orelse return null;
    for (y.whole.items) |h| if (it.same(symmetry.shape(s, h, null))) return h;
    return null;
}

fn image(s: *const Sketch, y: *const Symmetry, g: GeomId, turn: u32, flip: bool) ?symmetry.Shape {
    return symmetry.shape(s, g, symmetry.op(s, y.*, turn, flip, s.groups.matrix(s.geometry.items[g].group)) orelse return null);
}

/// Round an edit of a sketch with guides (`begin`, the edit, `end`): they
/// are kept still through it, unless it moves one itself or can't be done
/// otherwise; one that moved or turned takes its drawing along.
pub const Hold = struct {
    arena: std.heap.ArenaAllocator,
    before: []const f64 = &.{},
    /// How many geometries there were.
    n: usize = 0,
    frames: []const Was = &.{},
    pinned: []const VarId = &.{},

    const Was = struct { y: usize, c: Point, dir: f64 };

    /// `moves`: geometry the edit is there to move.
    pub fn begin(s: *Sketch, gpa: Allocator, moves: []const GeomId) Allocator.Error!Hold {
        var h: Hold = .{ .arena = .init(gpa) };
        errdefer h.arena.deinit();
        const a = h.arena.allocator();
        var frames: std.ArrayList(Was) = .empty;
        for (s.symmetries.items, 0..) |*y, i| if (!y.removed and y.guide != null) {
            const f = frame(s, y) orelse continue;
            try frames.append(a, .{ .y = i, .c = f.c, .dir = f.dir });
        };
        if (frames.items.len == 0) return h;
        h.frames = frames.items;
        h.before = try a.dupe(f64, s.vars.items);
        h.n = s.geometry.items.len;
        h.pinned = try pin(s, a, moves);
        return h;
    }

    fn pin(s: *Sketch, a: Allocator, but: []const GeomId) Allocator.Error![]const VarId {
        var out: std.ArrayList(VarId) = .empty;
        for (s.symmetries.items) |y| {
            const g = if (y.removed) continue else y.guide orelse continue;
            if (std.mem.indexOfScalar(GeomId, but, g) != null or s.geometry.items[g].removed) continue;
            var buf: [10]VarId = undefined;
            for (s.varsOf(s.geometry.items[g], &buf)) |v| if (!s.fixed.items[v]) {
                s.fixed.items[v] = true;
                try out.append(a, v);
            };
        }
        return out.items;
    }

    fn unpin(s: *Sketch, vars: []const VarId) void {
        for (vars) |v| s.fixed.items[v] = false;
        // (One removed meanwhile keeps its unknowns out of it.)
        for (s.geometry.items) |g| if (g.removed) {
            var buf: [10]VarId = undefined;
            for (s.varsOf(g, &buf)) |v| s.fixed.items[v] = true;
        };
    }

    /// The edit failed, or is of no more interest.
    pub fn drop(h: *Hold, s: *Sketch) void {
        if (h.pinned.len > 0) unpin(s, h.pinned);
        h.pinned = &.{};
        h.arena.deinit();
    }

    /// The edit done and solved: what follows from it (`drop` after).
    pub fn end(h: *Hold, s: *Sketch, sa: Allocator, gpa: Allocator) root.Error!void {
        if (h.frames.len == 0) return;
        const a = h.arena.allocator();
        if (h.pinned.len > 0) {
            unpin(s, h.pinned);
            h.pinned = &.{};
            if (!s.last.solved) _ = try s.solve(gpa);
        }
        var any = false;
        for (h.frames) |w| {
            const y = &s.symmetries.items[w.y];
            if (y.removed) continue;
            const f = frame(s, y) orelse continue;
            const turn = std.math.atan2(@sin(f.dir - w.dir), @cos(f.dir - w.dir));
            if (std.math.hypot(f.c.x - w.c.x, f.c.y - w.c.y) < 1e-9 and @abs(turn) < 1e-11) continue;
            any = true;
            const gs = try h.drawing(s, a, y);
            for (gs) |g| {
                var buf: [10]VarId = undefined;
                for (s.varsOf(s.geometry.items[g], &buf)) |v| s.vars.items[v] = h.before[v];
            }
            const c = @cos(turn);
            const sn = @sin(turn);
            composite.mapGeometry(s, gs, .{ .a = c, .b = sn, .c = -sn, .d = c, .e = f.c.x - (c * w.c.x - sn * w.c.y), .f = f.c.y - (sn * w.c.x + c * w.c.y) });
            if (@abs(turn) > 1e-11) turnLevels(s, y.guide.?, gs);
        }
        if (!any) return;
        try symmetry.link(s, sa);
        const held = try pin(s, a, &.{});
        const res = try s.solve(gpa);
        unpin(s, held);
        if (!res.solved) _ = try s.solve(gpa);
    }

    /// All that goes with guide `y`: what was drawn in it, each object
    /// whole.
    fn drawing(h: *const Hold, s: *const Sketch, a: Allocator, y: *const Symmetry) Allocator.Error![]const GeomId {
        var out: std.ArrayList(GeomId) = .empty;
        for ([_][]const GeomId{ y.members.items, y.whole.items, y.single.items }) |list| for (list) |m| {
            var of: std.ArrayList(GeomId) = .empty;
            const o = s.groups.objectOf(s.geometry.items[m].group);
            if (o != root.group.none and symmetry.ofGroup(s, o) == null)
                s.groups.internalGeometry(a, o, &of) catch {};
            try of.append(a, m);
            for (of.items) |g| {
                const geo = s.geometry.items[g];
                if (g >= h.n or geo.removed or geo.reference or std.mem.indexOfScalar(GeomId, out.items, g) != null) continue;
                try out.append(a, g);
            }
        };
        return out.items;
    }
};

/// Lines of `gs` held level or upright: held the same way to guide line
/// `l`, which has turned, as they have.
fn turnLevels(s: *Sketch, l: GeomId, gs: []const GeomId) void {
    for (s.constraints.items) |*c| {
        const g: GeomId = switch (c.kind) {
            .horizontal, .vertical => |x| switch (x) {
                .geom => |g| g,
                else => continue,
            },
            inline .parallel, .perpendicular => |x| if (axis(x.a)) x.b else if (axis(x.b)) x.a else continue,
            else => continue,
        };
        if (std.mem.indexOfScalar(GeomId, gs, g) == null) continue;
        const now = s.measure(.{ .kind = .{ .angle = .{ .a = l, .b = g, .value = 0 } } }) orelse continue;
        const quarters = now / (pi / 2.0);
        c.kind = if (@abs(quarters - @round(quarters)) > 1e-6)
            .{ .angle = .{ .a = l, .b = g, .value = now } }
        else if (@mod(@round(quarters), 2) == 0) .{ .parallel = .{ .a = g, .b = l } } else .{ .perpendicular = .{ .a = g, .b = l } };
    }
}

fn axis(g: GeomId) bool {
    return g == root.h_axis or g == root.v_axis;
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

fn near(p: Point, x: f64, y: f64) !void {
    try testing.expectApproxEqAbs(x, p.x, 1e-6);
    try testing.expectApproxEqAbs(y, p.y, 1e-6);
}

fn ofLine2(s: *Sketch, l: GeomId) *Symmetry {
    for (s.symmetries.items) |*y| if (y.guide == l) return y;
    unreachable;
}

fn imagesOf(s: *const Sketch, y: *const Symmetry, g: GeomId) usize {
    var n: usize = 0;
    for (y.images.items) |im| if (im.of == g and !s.geometry.items[im.g].removed) {
        n += 1;
    };
    return n;
}

test "an 80 mm fan grill: a square round-rect as it is, a hole on its corner's centre four times" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const l = try add(&s, a, .{ .x = 0, .y = 0 }, .{ .x = 40, .y = 0 }, .{ .sections = 4 });
    const id = s.geometry.items[l].group;
    // Center to flat: its corners are out at 56.6.
    const f = frame(&s, ofLine(&s, l).?).?;
    try testing.expect(f.contains(.{ .x = 39.9, .y = 39.9 }) and !f.contains(.{ .x = 40.1, .y = 0 }));
    try near(f.corner(0), 40, 40);

    const rr = try root.library.addRoundRect(&s, a, .centre, .{ .x0 = -40, .y0 = -40, .x1 = 40, .y1 = 40 }, 4.25, false);
    const first = (try s.groups.get(rr)).geometry.items[0];
    var gs: [8]GeomId = undefined;
    for (&gs, 0..) |*g, i| g.* = first + @as(GeomId, @intCast(i));
    try testing.expect(fits(&s, ofLine(&s, l).?, &gs));
    try take(&s, a, id, &gs, true);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = first + root.library.RoundRect.centre, .role = .point }, .{ .geom = l, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .equal = .{ .a = first, .b = first + 2 } } });
    const hole = try s.addCircle(a, .{ .x = 35.75, .y = 35.75 }, 2.15, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = hole, .role = .centre }, .{ .geom = first + 3, .role = .centre } } } });
    try take(&s, a, id, &.{hole}, false);
    try testing.expect((try s.solve(a)).solved);
    try testing.expectEqual(@as(usize, 3), ofLine(&s, l).?.images.items.len);
    try near(try s.point(.{ .geom = ofLine(&s, l).?.images.items[0].g, .role = .centre }), -35.75, 35.75);

    // Moved and turned, the drawing goes along, the level side held to the
    // guide now.
    var h = try Hold.begin(&s, a, &.{l});
    _ = try s.dragAll(a, a, &.{ .{ .p = .{ .geom = l, .role = .start }, .to = .{ .x = 10, .y = 5 } }, .{ .p = .{ .geom = l, .role = .end }, .to = .{ .x = 10 + 40 * @cos(0.3), .y = 5 + 40 * @sin(0.3) } } });
    try h.end(&s, a, a);
    h.drop(&s);
    try testing.expect(s.last.solved);
    try testing.expectEqual(@as(usize, 0), (try s.analyse(a, a)).conflicting.len);
    try near(try s.point(.{ .geom = hole, .role = .centre }), 10 + 35.75 * (@cos(0.3) - @sin(0.3)), 5 + 35.75 * (@sin(0.3) + @cos(0.3)));
    try testing.expect(fits(&s, ofLine(&s, l).?, &gs));
    try testing.expectEqual(@as(usize, 3), ofLine(&s, l).?.images.items.len);

    // Deleted, all of it stays, ordinary.
    try composite.removeObject(&s, a, id);
    try symmetry.sync(&s, a);
    var circles: usize = 0;
    for (s.geometry.items) |g| if (!g.removed and g.kind == .circle) {
        circles += 1;
        try testing.expect(!s.fixed.items[g.kind.circle.r]);
    };
    try testing.expectEqual(@as(usize, 4), circles);
    try testing.expect(s.geometry.items[l].removed);
}

test "a drawing does not move its guide; what lands on what is there is not drawn twice" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const l = try add(&s, a, .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 0 }, .{ .sections = 6 });
    const id = s.geometry.items[l].group;
    // A hexagon's sides, given as if not known to be one.
    var gs: [6]GeomId = undefined;
    for (&gs, 0..) |*g, i| {
        const t = @as(f64, @floatFromInt(i)) * pi / 3;
        g.* = try s.addSegment(a, .{ .x = 10 * @cos(t), .y = 10 * @sin(t) }, .{ .x = 10 * @cos(t + pi / 3.0), .y = 10 * @sin(t + pi / 3.0) }, false);
    }
    try take(&s, a, id, &gs, false);
    try testing.expectEqual(@as(usize, 0), ofLine(&s, l).?.images.items.len);
    // A line from the centre is a spoke.
    const spoke = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 8, .y = 1 }, false);
    try take(&s, a, id, &.{spoke}, false);
    try testing.expectEqual(@as(usize, 5), imagesOf(&s, ofLine(&s, l).?, spoke));
    // Joined to the centre and dimensioned, it is the spoke that gives.
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = spoke, .role = .start }, .{ .geom = l, .role = .start } } } });
    var h = try Hold.begin(&s, a, &.{});
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = l, .role = .start }, .b = .{ .geom = spoke, .role = .end }, .value = 20 } } });
    _ = try s.solve(a);
    try h.end(&s, a, a);
    h.drop(&s);
    try near(try s.point(.{ .geom = l, .role = .start }), 0, 0);
    try testing.expect(s.last.solved);
    // One let go moves by itself, and is not made again; nor is one removed.
    const y1 = ofLine(&s, l).?;
    const free = y1.images.items[0].g;
    try testing.expect(try unlink(&s, a, free));
    try s.removeGeometry(ofLine(&s, l).?.images.items[0].g);
    try symmetry.sync(&s, a);
    try testing.expectEqual(@as(usize, 3), imagesOf(&s, ofLine(&s, l).?, spoke));
    try testing.expect(!s.fixed.items[s.geometry.items[free].kind.segment.b.x] and ofDrawing(&s, free) != null);
    try s.removeGeometry(free);
    ofLine2(&s, l).without.clearRetainingCapacity();
    try symmetry.sync(&s, a);
    // Fewer sections: fewer copies.
    try setProp(&s, a, id, "copies", 3);
    try testing.expectEqual(@as(usize, 2), imagesOf(&s, ofLine(&s, l).?, spoke));
    // Mirrored only, across the guide's own line.
    try setProp(&s, a, id, "rotary", 0);
    try testing.expectEqual(@as(usize, 0), imagesOf(&s, ofLine(&s, l).?, spoke));
    try setProp(&s, a, id, "mirrored", 1);
    try testing.expectEqual(@as(usize, 1), imagesOf(&s, ofLine(&s, l).?, spoke));
    const e = try s.point(.{ .geom = spoke, .role = .end });
    const im = for (ofLine(&s, l).?.images.items) |x| {
        if (x.of == spoke) break x.g;
    } else unreachable;
    try near(try s.point(.{ .geom = im, .role = .end }), e.x, -e.y);
    // Across a line a quarter turn from it.
    try setProp(&s, a, id, "angle", pi / 2.0);
    _ = try s.solve(a);
    try near(try s.point(.{ .geom = im, .role = .end }), -e.x, e.y);
}

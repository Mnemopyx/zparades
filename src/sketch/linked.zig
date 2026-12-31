//! Linked copies of a group (Mnemopyx, 2026-12-31: "Copy and paste that
//! composite maintains the link to the original. Exploding the geometry of
//! the copy replaces it with the copied elements from the composite").
//!
//! A linked copy has its group's shape and a place and turn of its own:
//! three unknowns. Its geometry is a symmetry's images (`symmetry.zig`),
//! one of each of the group's elements, following them by the same means
//! (`geometry.ImageOf.put`): changed, added to or taken from, the group
//! takes its copies with it. Where the group is and how it is turned as a
//! whole are its own.
//!
//! What holds a copy moves the copy, then turns it; its group is changed
//! only by what can be met no other way (`solve.zig`), a dimension put on a
//! side of the copy, say. A copy dragged goes there itself.
//!
//! A copy of a copy is another copy of the group. When the group goes, its
//! first copy is made a group in its place, and the rest copies of that.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");
const symmetry = @import("symmetry.zig");
const copying = @import("copying.zig");

const Allocator = std.mem.Allocator;
const Affine = geom.Affine;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const GroupId = root.GroupId;
const PointRef = root.PointRef;
const VarId = root.VarId;
const Symmetry = symmetry.Symmetry;
const Error = composite.Error;

/// Which group a copy is of, and where the copy is.
pub const Place = struct {
    pub const _fields = .{ .of = .{ .index_of = root.group.Group }, .x = .{ .index_of = f64 }, .y = .{ .index_of = f64 }, .angle = .{ .index_of = f64 } };
    of: GroupId,
    /// The group's point whose copy is at (`x`, `y`).
    anchor: PointRef,
    x: VarId,
    y: VarId,
    /// Radians, from the group's own turn.
    angle: VarId,
};

/// Where to put a copy: how the group as it is goes there.
pub const Spot = struct { anchor: PointRef, at: geom.Point, angle: f64 };

/// The linked copy geometry `g` is of, if any.
pub fn of(s: *const Sketch, g: GeomId) ?*const Symmetry {
    for (s.symmetries.items) |*y| if (!y.removed and y.linked != null) for (y.images.items) |im| if (im.g == g) return y;
    return null;
}

pub fn ofGroup(s: *const Sketch, id: GroupId) ?*const Symmetry {
    const y = symmetry.ofGroup(s, id) orelse return null;
    return if (y.linked != null) y else null;
}

/// Whether group `id` can have linked copies: one the user made, all of it
/// geometry that can follow.
pub fn can(s: *const Sketch, a: Allocator, id: GroupId) Allocator.Error!bool {
    if (id >= s.groups.list.items.len) return false;
    const g = s.groups.list.items[id];
    if (g.removed or g.kind != .plain or !g.sealed or !turnOnly(s.groups.matrix(id))) return false;
    var all: std.ArrayList(GeomId) = .empty;
    defer all.deinit(a);
    s.groups.internalGeometry(a, id, &all) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else false;
    var any = false;
    for (all.items) |x| {
        if (s.geometry.items[x].removed) continue;
        if (!symmetry.canCopy(s, x)) return false;
        any = true;
    }
    return any;
}

fn turnOnly(m: Affine) bool {
    return m.det() > 0 and @abs(m.a - m.d) < 1e-9 and @abs(m.b + m.c) < 1e-9;
}

fn angleOf(m: Affine) f64 {
    return std.math.atan2(m.b, m.a);
}

fn firstPoint(s: *const Sketch, g: GeomId) PointRef {
    return .{ .geom = g, .role = switch (s.geometry.items[g].kind) {
        .point => .point,
        .circle, .arc, .ellipse => .centre,
        else => .start,
    } };
}

/// Where group or linked copy `id` is, as a copy's place: its group, and
/// the spot. What a copy of it is made from.
pub fn spotOf(s: *const Sketch, a: Allocator, id: GroupId) Error!struct { of: GroupId, spot: Spot } {
    if (ofGroup(s, id)) |y| {
        const l = y.linked.?;
        const v = s.vars.items;
        return .{ .of = l.of, .spot = .{ .anchor = l.anchor, .at = .{ .x = v[l.x], .y = v[l.y] }, .angle = v[l.angle] } };
    }
    if (!try can(s, a, id)) return error.WrongKind;
    var all: std.ArrayList(GeomId) = .empty;
    defer all.deinit(a);
    try s.groups.internalGeometry(a, id, &all);
    for (all.items) |g| if (symmetry.canCopy(s, g)) {
        const r = firstPoint(s, g);
        return .{ .of = id, .spot = .{ .anchor = r, .at = try s.point(r), .angle = angleOf(s.groups.matrix(id)) } };
    };
    return error.NotAnObject;
}

/// Makes a linked copy of group `id` at `spot`. The caller syncs.
pub fn add(s: *Sketch, a: Allocator, id: GroupId, spot: Spot) Error!GroupId {
    if (!try can(s, a, id)) return error.WrongKind;
    _ = try s.pointOf(spot.anchor);
    const first = try symmetry.blank(s, a, spot.anchor.geom);
    var ids = [_]GeomId{first};
    const made = try s.makeGroup(a, &ids, &.{}, .linked, true);
    var y: Symmetry = .{ .group = made, .linked = .{
        .of = id,
        .anchor = spot.anchor,
        .x = try s.newVar(a, spot.at.x, false),
        .y = try s.newVar(a, spot.at.y, false),
        .angle = try s.newVar(a, spot.angle, false),
    } };
    try y.members.append(a, spot.anchor.geom);
    try y.images.append(a, .{ .g = first, .of = spot.anchor.geom, .turn = 0, .flip = false });
    try s.symmetries.append(a, y);
    return made;
}

/// Object `id`, a separate copy of group `link.of` as it stands, made a
/// linked copy of it: `pairs` says which of its geometry is of which of the
/// group's. What holds it from outside holds it still.
pub fn join(s: *Sketch, a: Allocator, id: GroupId, group: GroupId, spot: Spot, remap: *composite.Remap, pairs: []const [2]GeomId) Error!GroupId {
    const made = try add(s, a, group, spot);
    try symmetry.sync(s, a);
    const y = ofGroup(s, made) orelse return error.NotAnObject;
    for (pairs) |p| try remap.pairs.append(a, .{ .from = p[1], .to = for (y.images.items) |im| {
        if (im.of == p[0]) break im.g;
    } else null });
    try composite.replaceObject(s, a, id, remap);
    return made;
}

/// How a copy's images are put (`geometry.ImageOf`); null when its group or
/// anchor is gone.
pub fn put(s: *const Sketch, l: Place) ?root.geometry.ImageOf.Put {
    const o = s.pointOf(l.anchor) catch return null;
    return .{
        .o = o,
        .mat = s.groups.matrix(s.geometry.items[l.anchor.geom].group),
        .x = l.x,
        .y = l.y,
        .angle = l.angle,
        // How the group is turned as a whole is its own.
        .turn = -angleOf(s.groups.matrix(l.of)),
    };
}

/// Copy `y` in step with its group: `symmetry.sync`'s part for it.
pub fn tidy(s: *Sketch, a: Allocator, y: *Symmetry) Error!void {
    const l = &y.linked.?;
    const here = !s.groups.list.items[y.group].removed;
    var members: std.ArrayList(GeomId) = .empty;
    defer members.deinit(a);
    if (here and !s.groups.list.items[l.of].removed) {
        var all: std.ArrayList(GeomId) = .empty;
        defer all.deinit(a);
        try s.groups.internalGeometry(a, l.of, &all);
        for (all.items) |g| if (symmetry.canCopy(s, g)) try members.append(a, g);
    }
    if (members.items.len == 0) {
        // Its group emptied, or it itself gone.
        for (y.images.items) |im| if (!s.geometry.items[im.g].removed) try s.removeGeometry(im.g);
        if (here) try s.groups.remove(a, y.group);
        for ([_]VarId{ l.x, l.y, l.angle }) |v| s.fixed.items[v] = true;
        y.removed = true;
        return;
    }
    // Placed by another point when that one is gone: where it is still.
    if (std.mem.indexOfScalar(GeomId, members.items, l.anchor.geom) == null) {
        const next = firstPoint(s, members.items[0]);
        // (What is removed keeps its place.)
        const was = s.geometry.items[l.anchor.geom].removed;
        s.geometry.items[l.anchor.geom].removed = false;
        const to = symmetry.matrix(s, y.*, 0, false).apply(try s.point(next));
        s.geometry.items[l.anchor.geom].removed = was;
        l.anchor = next;
        s.vars.items[l.x] = to.x;
        s.vars.items[l.y] = to.y;
    }
    y.members.clearRetainingCapacity();
    try y.members.appendSlice(a, members.items);
    var k: usize = 0;
    while (k < y.images.items.len) {
        const im = y.images.items[k];
        if (std.mem.indexOfScalar(GeomId, members.items, im.of) != null and !s.geometry.items[im.g].removed) {
            k += 1;
            continue;
        }
        if (!s.geometry.items[im.g].removed) try s.removeGeometry(im.g);
        const list = &(try s.groups.get(y.group)).geometry;
        if (std.mem.indexOfScalar(GeomId, list.items, im.g)) |i| _ = list.orderedRemove(i);
        s.geometry.items[im.g].group = root.group.none;
        _ = y.images.orderedRemove(k);
    }
    for (members.items) |m| {
        const g = for (y.images.items) |im| {
            if (im.of == m) break im.g;
        } else blk: {
            const n = try symmetry.blank(s, a, m);
            try s.groups.addGeometry(a, s.geometry.items, n, y.group);
            try y.images.append(a, .{ .g = n, .of = m, .turn = 0, .flip = false });
            break :blk n;
        };
        const from = s.geometry.items[m];
        if (!symmetry.alike(s.geometry.items[g], from)) s.geometry.items[g].kind = try symmetry.blankKind(s, a, from);
        const to = &s.geometry.items[g];
        to.construction = from.construction;
        if (!std.mem.eql(u8, to.physical_when, from.physical_when)) to.physical_when = try a.dupe(u8, from.physical_when);
    }
}

/// Linked copy `id` replaced by copies of its group's elements, with what
/// holds them together: as a group (`grouped`), or each by itself.
pub fn separate(s: *Sketch, a: Allocator, scratch: Allocator, id: GroupId, grouped: bool) Error!copying.Copied {
    const y = ofGroup(s, id) orelse return error.NotAnObject;
    const l = y.linked.?;
    var all: std.ArrayList(GeomId) = .empty;
    try s.groups.internalGeometry(scratch, l.of, &all);
    const images = try scratch.dupe(symmetry.Image, y.images.items);
    const by = symmetry.matrix(s, y.*, 0, false);
    const made = copying.addApart(s, a, scratch, s, all.items, by, if (grouped) root.group.none else l.of) catch |e| return notEmpty(e);
    var remap: composite.Remap = .{};
    for (images) |im| try remap.pairs.append(scratch, .{ .from = im.g, .to = made.get(im.of) });
    try composite.replaceObject(s, a, id, &remap);
    // (Its unknowns with it.)
    try symmetry.sync(s, a);
    return made;
}

fn notEmpty(e: copying.Error) Error {
    return switch (e) {
        error.NothingToCopy => error.NotAnObject,
        else => |x| x,
    };
}

/// Linked copy `id` exploded: the elements of its group copied in its
/// place.
pub fn explode(s: *Sketch, a: Allocator, id: GroupId) Error!void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    _ = try separate(s, a, arena.allocator(), id, false);
}

/// Object `id`, transformed as a whole, taken apart: its geometry ordinary
/// where it is drawn.
pub fn settle(s: *Sketch, a: Allocator, id: GroupId) Error!void {
    const m = s.groups.matrix(id);
    // (Stretched, a circle is no circle: nothing to make of it.)
    if (!similar(m)) return error.NotSimilar;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const scratch = arena.allocator();
    var all: std.ArrayList(GeomId) = .empty;
    try s.groups.internalGeometry(scratch, id, &all);
    const made = copying.addApart(s, a, scratch, s, all.items, .identity, id) catch |e| return notEmpty(e);
    var remap: composite.Remap = .{};
    for (all.items) |g| try remap.pairs.append(scratch, .{ .from = g, .to = made.get(g) });
    try composite.replaceObject(s, a, id, &remap);
}

fn similar(m: Affine) bool {
    const p = m.a * m.a + m.b * m.b;
    return @abs(p - (m.c * m.c + m.d * m.d)) < 1e-9 * p and @abs(m.a * m.c + m.b * m.d) < 1e-9 * p;
}

/// Group `id` is about to go (removed, or taken apart): the first of its
/// linked copies is made a group in its place, the rest copies of that.
/// The same for a group in it. Copies inside it go with it.
pub fn letGo(s: *Sketch, a: Allocator, id: GroupId) Error!void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const scratch = arena.allocator();
    while (true) {
        const first = for (s.symmetries.items) |y| {
            if (y.removed or y.linked == null) continue;
            if (s.groups.within(y.linked.?.of, id) and !s.groups.within(y.group, id)) break y;
        } else return;
        const was = first.linked.?.of;
        const turned = s.vars.items[first.linked.?.angle];
        const made = try separate(s, a, scratch, first.group, true);
        const now = s.geometry.items[made.get(first.linked.?.anchor.geom) orelse return error.NotAnObject].group;
        const next = s.groups.objectOf(now);
        for (s.symmetries.items) |*y| if (!y.removed) if (y.linked) |*l| if (l.of == was) {
            l.of = next;
            l.anchor.geom = made.get(l.anchor.geom) orelse return error.NotAnObject;
            // As it was turned, from the new one as it is turned.
            s.vars.items[l.angle] += angleOf(s.groups.matrix(next)) - turned;
            for (y.images.items) |*im| im.of = made.get(im.of) orelse im.of;
        };
        try symmetry.sync(s, a);
    }
}

/// Sets where linked copy `id` is: `x`, `y` (its anchor's), `angle`
/// (radians).
pub fn setProp(s: *Sketch, a: Allocator, id: GroupId, name: []const u8, value: f64) Error!void {
    _ = a;
    const l = (ofGroup(s, id) orelse return error.NotAnObject).linked.?;
    if (!std.math.isFinite(value)) return error.WrongKind;
    const v = if (std.mem.eql(u8, name, "x")) l.x else if (std.mem.eql(u8, name, "y")) l.y else if (std.mem.eql(u8, name, "angle")) l.angle else return error.NoSuchProperty;
    s.vars.items[v] = value;
    s.refreshImages();
}

// Solving -----------------------------------------------------------------------

/// Whether driving constraint `c` holds a linked copy's geometry.
pub fn holds(s: *const Sketch, c: root.Constraint) bool {
    for (s.symmetries.items) |y| if (!y.removed and y.linked != null) for (y.images.items) |im| if (root.refersTo(c, im.g)) return true;
    return false;
}

pub fn anyHeld(s: *const Sketch, all: []const root.Constraint) bool {
    const any = for (s.symmetries.items) |y| {
        if (!y.removed and y.linked != null) break true;
    } else false;
    if (!any) return false;
    for (all) |c| if (c.driving and holds(s, c)) return true;
    return false;
}

/// What may change to hold linked copies: where they are; their turn too;
/// anything but their groups too.
pub const Stage = enum { moved, turned, others };

/// Everything `stage` does not change fixed, over `fixed`.
pub fn keep(s: *Sketch, fixed: []const bool, stage: Stage) void {
    if (stage == .others) @memcpy(s.fixed.items, fixed) else @memset(s.fixed.items, true);
    for (s.symmetries.items) |y| if (!y.removed) if (y.linked) |l| {
        if (stage == .others) {
            still(s, y);
            continue;
        }
        for ([_]VarId{ l.x, l.y }) |v| s.fixed.items[v] = fixed[v];
        if (stage == .turned) s.fixed.items[l.angle] = fixed[l.angle];
    };
}

fn still(s: *Sketch, y: Symmetry) void {
    var buf: [10]VarId = undefined;
    for (y.members.items) |g| for (s.varsOf(s.geometry.items[g], &buf)) |v| {
        s.fixed.items[v] = true;
    };
}

/// Copy `y` dragged by `holds`: its group kept as it is, unless it is
/// dragged too.
pub fn hold(s: *Sketch, y: *const Symmetry, dragged: []const Sketch.Hold) void {
    for (dragged) |h| if (std.mem.indexOfScalar(GeomId, y.members.items, h.p.geom) != null) return;
    still(s, y.*);
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

const Fixture = struct {
    s: Sketch,
    /// A level line and a circle about its end, 10 long and 2 round.
    line: GeomId,
    circle: GeomId,
    group: GroupId,

    fn init(a: Allocator) !Fixture {
        var s = try Sketch.init(a);
        const l = try s.addSegment(a, .{ .x = 5, .y = 5 }, .{ .x = 15, .y = 5 }, false);
        const c = try s.addCircle(a, .{ .x = 15, .y = 5 }, 2, false);
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = l, .role = .end }, .{ .geom = c, .role = .centre } } } });
        _ = try s.addConstraint(a, .{ .kind = .{ .horizontal = .{ .geom = l } } });
        const id = try composite.groupElements(&s, a, &.{ l, c });
        return .{ .s = s, .line = l, .circle = c, .group = id };
    }

    fn copy(f: *Fixture, a: Allocator, x: f64, y: f64, t: f64) !GroupId {
        const id = try add(&f.s, a, f.group, .{ .anchor = .{ .geom = f.line, .role = .start }, .at = .{ .x = x, .y = y }, .angle = t });
        try symmetry.sync(&f.s, a);
        try testing.expect((try f.s.solve(a)).solved);
        return id;
    }

    fn image(f: *const Fixture, id: GroupId, g: GeomId) !GeomId {
        for ((ofGroup(&f.s, id) orelse return error.TestUnexpectedResult).images.items) |im| if (im.of == g) return im.g;
        return error.TestUnexpectedResult;
    }

    fn at(f: *const Fixture, g: GeomId, role: @FieldType(PointRef, "role"), x: f64, y: f64) !void {
        const p = try f.s.point(.{ .geom = g, .role = role });
        try testing.expectApproxEqAbs(x, p.x, 1e-6);
        try testing.expectApproxEqAbs(y, p.y, 1e-6);
    }
};

test "linked: a copy has its group's shape, a place and turn of its own, three freedoms" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = try .init(a);
    const free = (try f.s.analyse(a, a)).dof;
    const id = try f.copy(a, 30, 0, std.math.pi / 2.0);
    try testing.expectEqual(free + 3, (try f.s.analyse(a, a)).dof);
    const line = try f.image(id, f.line);
    try f.at(line, .end, 30, 10);
    // The group longer: the copy too, where it was.
    try testing.expect((try f.s.drag(a, a, .{ .geom = f.circle, .role = .centre }, .{ .x = 25, .y = 5 })).solved);
    const p = try f.s.point(.{ .geom = f.line, .role = .start });
    const q = try f.s.point(.{ .geom = f.line, .role = .end });
    try f.at(line, .start, 30, 0);
    try f.at(line, .end, 30, q.x - p.x);
    // An element more: in the copy too.
    const n = try f.s.addPoint(a, .{ .x = p.x + 1, .y = p.y }, false);
    try f.s.groups.addGeometry(a, f.s.geometry.items, n, f.group);
    try symmetry.sync(&f.s, a);
    try f.at(try f.image(id, n), .point, 30, 1);
    // The group turned as a whole: the copy is not.
    try root.library.setTransform(&f.s, a, a, f.group, .{ .rotate = 30 });
    try symmetry.sync(&f.s, a);
    try f.at(line, .end, 30, q.x - p.x);
}

test "linked: joined to something, the copy goes there, its group unchanged; dragged, it moves; a dimension on it sizes both" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = try .init(a);
    const id = try f.copy(a, 30, 0, 0.4);
    const line = try f.image(id, f.line);
    const loose = try f.s.addPoint(a, .{ .x = 50, .y = 20 }, false);
    const held = try f.s.addConstraint(a, .{ .kind = .{ .fixed = .{ .p = .{ .geom = loose, .role = .point }, .at = .{ .x = 50, .y = 20 } } } });
    _ = try f.s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = line, .role = .start }, .{ .geom = loose, .role = .point } } } });
    try testing.expect((try f.s.solve(a)).solved);
    try f.at(line, .start, 50, 20);
    try f.at(line, .end, 50 + 10 * @cos(0.4), 20 + 10 * @sin(0.4));
    try f.at(f.line, .start, 5, 5);
    // Let go, the point goes where the copy is dragged.
    try f.s.removeConstraint(held);
    try testing.expect((try f.s.drag(a, a, .{ .geom = line, .role = .start }, .{ .x = 0, .y = 40 })).solved);
    try f.at(line, .start, 0, 40);
    try f.at(loose, .point, 0, 40);
    try f.at(f.line, .end, 15, 5);
    _ = try f.s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = line, .role = .start }, .b = .{ .geom = line, .role = .end }, .value = 12 } } });
    try testing.expect((try f.s.solve(a)).solved);
    const p = try f.s.point(.{ .geom = f.line, .role = .start });
    try f.at(f.line, .end, p.x + 12, p.y);
}

test "linked: exploded, it is the group's elements copied, with their constraints and what held it; the group is as it was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = try .init(a);
    const id = try f.copy(a, 30, 0, std.math.pi / 2.0);
    const line = try f.image(id, f.line);
    const far = try f.s.addSegment(a, .{ .x = 30, .y = 0 }, .{ .x = 60, .y = 0 }, false);
    _ = try f.s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = line, .role = .start }, .{ .geom = far, .role = .start } } } });
    const n = f.s.geometry.items.len;
    try root.library.explode(&f.s, a, id);
    try symmetry.sync(&f.s, a);
    try testing.expect((try f.s.solve(a)).solved);
    try testing.expectEqual(n + 2, f.s.geometry.items.len);
    const l2: GeomId = @intCast(n);
    try testing.expect(composite.objectOf(&f.s, l2) == null);
    try f.at(l2, .start, 30, 0);
    try f.at(l2, .end, 30, 10);
    var joined = false;
    var upright = false;
    for (f.s.constraints.items) |c| switch (c.kind) {
        .coincident => |ps| if (ps[0].geom == l2 and ps[1].geom == far) {
            joined = true;
        },
        .vertical => |x| if (x.geom == l2) {
            upright = true;
        },
        else => {},
    };
    try testing.expect(joined and upright);
    // Its own now.
    try testing.expect((try f.s.drag(a, a, .{ .geom = l2, .role = .end }, .{ .x = 30, .y = 20 })).solved);
    try f.at(f.line, .end, 15, 5);
}

test "linked: its group gone, the first copy is the group of the rest" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ true, false }) |removed| {
        var f: Fixture = try .init(a);
        const one = try f.copy(a, 30, 0, 0.3);
        const two = try f.copy(a, 0, 30, 1.2);
        const line = try f.image(two, f.line);
        if (removed) try composite.removeObject(&f.s, a, f.group) else try root.library.explode(&f.s, a, f.group);
        try symmetry.sync(&f.s, a);
        try testing.expect((try f.s.solve(a)).solved);
        try testing.expect(ofGroup(&f.s, one) == null);
        const y = ofGroup(&f.s, two) orelse return error.TestUnexpectedResult;
        try f.at(line, .end, 10 * @cos(1.2), 30 + 10 * @sin(1.2));
        const g = y.members.items[0];
        try f.at(g, .start, 30, 0);
        try f.at(g, .end, 30 + 10 * @cos(0.3), 10 * @sin(0.3));
        // The rest follow it.
        try testing.expect((try f.s.drag(a, a, .{ .geom = g, .role = .end }, .{ .x = 50, .y = 0 })).solved);
        const p = try f.s.point(.{ .geom = g, .role = .start });
        const q = try f.s.point(.{ .geom = g, .role = .end });
        const u = try f.s.point(.{ .geom = line, .role = .start });
        const w = try f.s.point(.{ .geom = line, .role = .end });
        try testing.expectApproxEqAbs(std.math.hypot(q.x - p.x, q.y - p.y), std.math.hypot(w.x - u.x, w.y - u.y), 1e-6);
    }
}

test "linked: a group turned as a whole, taken apart, stays where it is drawn" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = try .init(a);
    try root.library.setTransform(&f.s, a, a, f.group, .{ .rotate = 90, .scale_x = 2, .scale_y = 2 });
    const p = try f.s.point(.{ .geom = f.line, .role = .start });
    const q = try f.s.point(.{ .geom = f.line, .role = .end });
    const n: GeomId = @intCast(f.s.geometry.items.len);
    try root.library.explode(&f.s, a, f.group);
    try testing.expect((try f.s.solve(a)).solved);
    try f.at(n, .start, p.x, p.y);
    try f.at(n, .end, q.x, q.y);
}

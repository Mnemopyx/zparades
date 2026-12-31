//! What was copied, kept until it is pasted (Mnemopyx, 2026-12-31): the
//! elements chosen, in a small sketch of their own, by `copying.zig`, so
//! that what is pasted is as it was when copied whatever became of it. The
//! names its expressions use come with it, to tell whether they still mean
//! the same where it is pasted.
//!
//! A group is pasted into its own sketch as a linked copy (`linked.zig`),
//! while it is there; anywhere else, and anything else, as elements that
//! follow nothing.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");
const copying = @import("copying.zig");
const linked = @import("linked.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const GroupId = root.GroupId;

pub const Error = copying.Error;

/// Which geometry of the clip is which of the sketch it was copied from.
pub const From = struct {
    pub const _fields = .{ .g = .{ .index_of = root.Geometry } };
    g: GeomId,
    was: GeomId,
};

/// A group in the clip, or a linked copy of one: what to link its paste to.
pub const Link = struct {
    pub const _fields = .{ .group = .{ .index_of = root.group.Group } };
    group: GroupId,
    of: GroupId,
    anchor: root.PointRef,
    at: geom.Point,
    angle: f64,
    from: []const From = &.{},
};

pub const Clip = struct {
    sketch: Sketch,
    /// What is put where it is pasted.
    base: geom.Point,
    from: []const From = &.{},
    links: []const Link = &.{},
    /// The values its sketch's expressions take from outside it
    /// (`Sketch.outside`, which is never saved).
    outside_values: []const Sketch.OutsideValue = &.{},
    /// Constraints left behind: to what was not copied, or to the sheet.
    outside: u32 = 0,

    /// Whether it says anything of the sheet's own directions, which a turn
    /// would change.
    pub fn directed(c: *const Clip) bool {
        for (c.sketch.constraints.items) |k| if (k.driving and k.group == root.group.none) switch (k.kind) {
            .horizontal, .vertical, .distance_x, .distance_y => return true,
            else => {},
        };
        return false;
    }

    /// All of it, in `a`.
    pub fn clone(c: *const Clip, a: Allocator) Allocator.Error!Clip {
        var out = c.*;
        out.sketch = try c.sketch.clone(a);
        out.from = try a.dupe(From, c.from);
        const links = try a.dupe(Link, c.links);
        for (links) |*l| l.from = try a.dupe(From, l.from);
        out.links = links;
        const values = try a.dupe(Sketch.OutsideValue, c.outside_values);
        for (values) |*v| v.name = try a.dupe(u8, v.name);
        out.outside_values = values;
        return out;
    }

    /// Every element of it, by its geometry (in `a`).
    pub fn geometries(c: *const Clip, a: Allocator) Allocator.Error![]const GeomId {
        var out: std.ArrayList(GeomId) = .empty;
        for (0..c.sketch.geometry.items.len) |g| if (copying.canCopy(&c.sketch, @intCast(g))) try out.append(a, @intCast(g));
        return out.items;
    }
};

/// Geometry `gs` of `s`, objects whole, copied into a clip (all of it in
/// `a`), to be pasted by `base`.
pub fn take(a: Allocator, scratch: Allocator, s: *const Sketch, gs: []const GeomId, base: geom.Point) Error!Clip {
    var out: Clip = .{ .sketch = try .init(a), .base = base };
    for (s.params.items) |p| try out.sketch.params.append(a, .{ .name = try a.dupe(u8, p.name), .expr = try a.dupe(u8, p.expr) });
    const values = try a.alloc(Sketch.OutsideValue, s.outside.items.len);
    for (s.outside.items, values) |v, *to| to.* = .{ .name = try a.dupe(u8, v.name), .value = v.value };
    out.outside_values = values;
    try out.sketch.outside.appendSlice(a, values);

    const Mine = struct { group: GroupId, of: GroupId, spot: linked.Spot, from: []const From };
    var groups: std.ArrayList(Mine) = .empty;
    var seen: std.ArrayList(GroupId) = .empty;
    var wanted: std.ArrayList(GeomId) = .empty;
    // Linked copies are taken as the elements they stand for.
    var src = try s.clone(scratch);
    for (gs) |g| {
        if (!copying.canCopy(s, g)) continue;
        const o = composite.objectOf(s, g) orelse {
            try wanted.append(scratch, g);
            continue;
        };
        if (std.mem.indexOfScalar(GroupId, seen.items, o) != null) continue;
        try seen.append(scratch, o);
        const spot = linked.spotOf(s, scratch, o) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try wanted.append(scratch, g);
                continue;
            },
        };
        var from: std.ArrayList(From) = .empty;
        var of: std.ArrayList(GeomId) = .empty;
        try s.groups.internalGeometry(scratch, spot.of, &of);
        const made: ?copying.Copied = if (linked.ofGroup(s, o) != null) try linked.separate(&src, scratch, scratch, o, true) else null;
        for (of.items) |x| if (copying.canCopy(s, x)) try from.append(scratch, .{ .g = if (made) |m| m.get(x) orelse continue else x, .was = x });
        if (from.items.len == 0) continue;
        try wanted.append(scratch, from.items[0].g);
        try groups.append(scratch, .{ .group = src.groups.objectOf(src.geometry.items[from.items[0].g].group), .of = spot.of, .spot = spot.spot, .from = from.items });
    }
    const c = try copying.add(&out.sketch, a, scratch, &src, wanted.items, .identity);
    out.outside = c.report.outside;
    var from: std.ArrayList(From) = .empty;
    for (c.map, 0..) |to, g| if (to) |x| try from.append(a, .{ .g = x, .was = for (groups.items) |m| {
        // (A linked copy's strokes are its own images'.)
        if (for (m.from) |f| {
            if (f.g == g) break f.was;
        } else null) |was| break was;
    } else @intCast(g) });
    out.from = from.items;
    const links = try a.alloc(Link, groups.items.len);
    for (groups.items, links) |m, *l| {
        const f = try a.alloc(From, m.from.len);
        for (m.from, f) |x, *y| y.* = .{ .g = c.get(x.g).?, .was = x.was };
        l.* = .{ .group = out.sketch.groups.objectOf(out.sketch.geometry.items[f[0].g].group), .of = m.of, .anchor = m.spot.anchor, .at = m.spot.at, .angle = m.spot.angle, .from = f };
    }
    out.links = links;
    try out.sketch.groups.rebuild(a, out.sketch.geometry.items, out.sketch.constraints.items);
    return out;
}

pub const Pasted = struct {
    /// What was made of what, but for linked copies' (in `scratch`).
    pairs: []const From,
    /// Geometry of what was pasted, one of each element.
    first: GeomId,
    linked: u32 = 0,
};

/// The clip put into `s`, its base at `at`, turned by `turn` (radians)
/// about it. `own`: `s` is where it was copied, so its groups' pastes are
/// linked. The caller solves; `s` is synced.
pub fn paste(s: *Sketch, a: Allocator, scratch: Allocator, c: *const Clip, at: geom.Point, turn: f64, own: bool) Error!Pasted {
    const by = placed(c.base, at, turn);
    // (Read back from a file, its sketch has only what is saved.)
    var src = try c.sketch.clone(scratch);
    src.outside.clearRetainingCapacity();
    try src.outside.appendSlice(scratch, c.outside_values);
    try src.groups.rebuild(scratch, src.geometry.items, src.constraints.items);
    const made = try copying.add(s, a, scratch, &src, try c.geometries(scratch), by);
    var out: Pasted = .{ .pairs = &.{}, .first = undefined };
    const linked_ones = try scratch.alloc(bool, c.sketch.geometry.items.len);
    @memset(linked_ones, false);
    var first: ?GeomId = null;
    if (own) for (c.links) |l| {
        if (!try linked.can(s, a, l.of)) continue;
        if (l.anchor.geom >= s.geometry.items.len or s.geometry.items[l.anchor.geom].removed or !s.groups.within(s.geometry.items[l.anchor.geom].group, l.of)) continue;
        const pairs = try scratch.alloc([2]GeomId, l.from.len);
        for (l.from, pairs) |f, *p| {
            p.* = .{ f.was, made.get(f.g).? };
            linked_ones[f.g] = true;
        }
        const old = s.groups.objectOf(s.geometry.items[pairs[0][1]].group);
        var remap: composite.Remap = .{};
        const id = try linked.join(s, a, old, l.of, .{ .anchor = l.anchor, .at = by.apply(l.at), .angle = l.angle + turn }, &remap, pairs);
        first = first orelse (try s.groups.get(id)).geometry.items[0];
        out.linked += 1;
    };
    try root.symmetry.sync(s, a);
    var pairs: std.ArrayList(From) = .empty;
    for (c.from) |f| if (!linked_ones[f.g]) {
        const g = made.get(f.g) orelse continue;
        first = first orelse g;
        try pairs.append(scratch, .{ .g = g, .was = f.was });
    };
    out.first = first orelse return error.NothingToCopy;
    out.pairs = pairs.items;
    return out;
}

/// `base` taken to `at`, all turned by `turn` about it; quarters exactly.
fn placed(base: geom.Point, at: geom.Point, turn: f64) geom.Affine {
    const q = turn / (std.math.pi / 2.0);
    const whole = @abs(q - @round(q)) < 1e-9;
    const k = if (whole) @cos(@round(q) * std.math.pi / 2.0) else @cos(turn);
    const n = if (whole) @sin(@round(q) * std.math.pi / 2.0) else @sin(turn);
    const cs = if (whole) @round(k) else k;
    const sn = if (whole) @round(n) else n;
    return .{ .a = cs, .b = sn, .c = -sn, .d = cs, .e = at.x - (cs * base.x - sn * base.y), .f = at.y - (sn * base.x + cs * base.y) };
}

const testing = std.testing;

test "clips: elements are pasted by themselves, a group linked in its own sketch, not in another" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const l = try s.addSegment(a, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const m = try s.addSegment(a, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 6 }, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = l, .role = .end }, .{ .geom = m, .role = .start } } } });
    const n = try s.addCircle(a, .{ .x = 10, .y = 6 }, 1, false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = m, .role = .end }, .{ .geom = n, .role = .centre } } } });
    const g = try composite.groupElements(&s, a, &.{ l, m });
    const c = try take(a, a, &s, &.{ l, n }, .{ .x = 0, .y = 0 });
    try testing.expectEqual(1, c.links.len);
    try testing.expectEqual(0, c.outside);
    const p = try paste(&s, a, a, &c, .{ .x = 50, .y = 0 }, std.math.pi / 2.0, true);
    try testing.expect((try s.solve(a)).solved);
    try testing.expectEqual(1, p.linked);
    try testing.expectEqual(1, p.pairs.len);
    const id = composite.objectOf(&s, p.first).?;
    try testing.expectEqual(g, linked.ofGroup(&s, id).?.linked.?.of);
    const circle = p.pairs[0].g;
    try testing.expectEqual(n, p.pairs[0].was);
    const at = try s.point(.{ .geom = circle, .role = .centre });
    try testing.expectApproxEqAbs(44, at.x, 1e-6);
    try testing.expectApproxEqAbs(10, at.y, 1e-6);
    // The join between them came along.
    try testing.expectEqual(6, blk: {
        var free: usize = 0;
        for (s.constraints.items) |k| if (k.kind == .coincident) {
            free += 1;
        };
        break :blk free + 3;
    });
    // The copy copied: another of the same group.
    const c2 = try take(a, a, &s, &.{p.first}, .{ .x = 50, .y = 0 });
    const p2 = try paste(&s, a, a, &c2, .{ .x = 80, .y = 0 }, 0, true);
    try testing.expect((try s.solve(a)).solved);
    const y2 = linked.ofGroup(&s, composite.objectOf(&s, p2.first).?).?;
    try testing.expectEqual(g, y2.linked.?.of);
    const e = try s.point(.{ .geom = for (y2.images.items) |im| {
        if (im.of == m) break im.g;
    } else unreachable, .role = .end });
    try testing.expectApproxEqAbs(74, e.x, 1e-6);
    try testing.expectApproxEqAbs(10, e.y, 1e-6);
    // Elsewhere, or its group gone: a group by itself.
    var t = try Sketch.init(a);
    const q = try paste(&t, a, a, &c2, .{ .x = 0, .y = 0 }, 0, false);
    try testing.expectEqual(0, q.linked);
    try testing.expect(t.groups.list.items[composite.objectOf(&t, q.first).?].kind == .plain);
    try composite.removeObject(&s, a, y2.linked.?.of);
    const r = try paste(&s, a, a, &c2, .{ .x = 0, .y = 90 }, 0, true);
    try testing.expectEqual(0, r.linked);
}

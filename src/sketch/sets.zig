//! Sets of things held alike (Mnemopyx, 2026-12-24): parallel, of one size,
//! of one angle, each to the others; or each to one of them, the set's
//! leader, which its followers never drive (`solve.zig`, `led`). Each member
//! is a constraint of its own (`geometry.Member`), so there is nothing else
//! to keep: a set is its members, and a leader taken away leaves the rest
//! alike to each other.

const std = @import("std");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const Constraint = root.Constraint;
const ConstraintId = root.ConstraintId;
const GeomId = root.GeomId;
const Error = root.Error;

pub const Relation = root.geometry.Relation;
pub const Who = root.geometry.Who;
pub const Member = root.geometry.Member;

/// Set `set`'s leader among `cons`, if it has one.
pub fn leaderOf(cons: []const Constraint, set: u32) ?ConstraintId {
    for (cons, 0..) |c, i| if (c.kind == .member and c.driving and c.kind.member.set == set and c.kind.member.leads) return @intCast(i);
    return null;
}

pub fn anyLed(cons: []const Constraint) bool {
    for (cons) |c| if (c.kind == .member and c.driving and c.kind.member.leads) return true;
    return false;
}

pub fn sizeOf(cons: []const Constraint, set: u32) usize {
    var n: usize = 0;
    for (cons) |c| n += @intFromBool(c.kind == .member and c.kind.member.set == set);
    return n;
}

/// Whether constraints `a` and `b` are members of one set.
pub fn together(cons: []const Constraint, a: ConstraintId, b: ConstraintId) bool {
    return cons[a].kind == .member and cons[b].kind == .member and cons[a].kind.member.set == cons[b].kind.member.set;
}

/// After a member is gone. Sets of one member hold nothing: gone too. What
/// was perpendicular to a leader taken away is still parallel to the rest.
pub fn tidy(s: *Sketch) void {
    for (s.constraints.items) |*c| if (c.kind == .member and c.kind.member.rel.needsLeader()) {
        const set = c.kind.member.set;
        const led = for (s.constraints.items) |x| {
            if (x.kind == .member and x.kind.member.set == set and x.kind.member.leads) break true;
        } else false;
        if (!led) c.kind.member.rel = .parallel;
    };
    var i: usize = s.constraints.items.len;
    while (i > 0) {
        i -= 1;
        const c = s.constraints.items[i];
        if (c.kind == .member and sizeOf(s.constraints.items, c.kind.member.set) < 2) s.dropConstraint(@intCast(i));
    }
}

fn newSet(s: *const Sketch) u32 {
    var n: u32 = 0;
    for (s.constraints.items) |c| if (c.kind == .member) {
        n = @max(n, c.kind.member.set + 1);
    };
    return n;
}

/// Two members of pair `c`, when it says `rel` of two things (a pair of the
/// user's own, not an object's).
fn pairOf(c: Constraint, rel: Relation) ?[2]Who {
    if (!c.driving or c.group != root.group.none) return null;
    return switch (c.kind) {
        .parallel => |p| if (rel == .parallel) .{ .{ .geom = p.a }, .{ .geom = p.b } } else null,
        .equal => |p| if (rel == .equal) .{ .{ .geom = p.a }, .{ .geom = p.b } } else null,
        .equal_angle => |p| if (rel == .angle) .{ .{ .angle = .{ .a = p.a, .b = p.b } }, .{ .angle = .{ .a = p.c, .b = p.d } } } else null,
        else => null,
    };
}

fn has(list: []const Who, w: Who) bool {
    for (list) |x| if (std.meta.eql(x, w)) return true;
    return false;
}

/// Holds `whos` alike by `rel`, in one set with whatever any of them was
/// alike to already (being alike carries over); `leader` (an index into
/// `whos`), when given, leads it. Else a leader there already goes on
/// leading. Things perpendicular to different leaders stay in their sets.
pub fn relate(s: *Sketch, a: Allocator, rel: Relation, whos: []const Who, leader: ?u32) Error!void {
    if (whos.len < 2 or (rel.needsLeader() and leader == null)) return error.WrongKind;
    // Each checked against the first (the leader, of perpendiculars), so
    // nothing changes when one does not fit.
    const lead_who: ?Who = if (leader) |k| whos[k] else null;
    const head: Member = .{ .set = 0, .rel = rel, .who = lead_who orelse whos[0] };
    for (whos) |w| try s.checkConstraint((Member{ .set = 0, .rel = rel, .who = w }).to(head) orelse return error.WrongKind);

    var all: std.ArrayList(Who) = .empty;
    defer all.deinit(a);
    for (whos) |w| if (!has(all.items, w)) try all.append(a, w);
    if (all.items.len < 2) return error.WrongKind;

    var set: ?u32 = null;
    if (rel.needsLeader()) {
        for (s.constraints.items) |c| if (c.kind == .member) {
            const m = c.kind.member;
            if (m.rel == rel and m.leads and std.meta.eql(m.who, lead_who.?)) set = m.set;
        };
    } else {
        // Pairs that share one with these are folded in, theirs too.
        var again = true;
        while (again) {
            again = false;
            var i: usize = s.constraints.items.len;
            while (i > 0) {
                i -= 1;
                const c = s.constraints.items[i];
                if (pairOf(c, rel)) |p| {
                    if (!has(all.items, p[0]) and !has(all.items, p[1])) continue;
                    for (p) |w| if (!has(all.items, w)) try all.append(a, w);
                    s.dropConstraint(@intCast(i));
                    again = true;
                } else if (c.kind == .member and c.kind.member.rel == rel and has(all.items, c.kind.member.who)) {
                    const from = c.kind.member.set;
                    if (set != null and set.? == from) continue;
                    if (set == null) set = from;
                    const led_already = leaderOf(s.constraints.items, set.?) != null and set.? != from;
                    for (s.constraints.items) |*x| if (x.kind == .member and x.kind.member.set == from) {
                        x.kind.member.set = set.?;
                        if (led_already) x.kind.member.leads = false;
                        if (!has(all.items, x.kind.member.who)) try all.append(a, x.kind.member.who);
                    };
                    again = true;
                }
            }
        }
    }
    const id = set orelse newSet(s);
    next: for (all.items) |w| {
        for (s.constraints.items) |c| if (c.kind == .member and c.kind.member.set == id and std.meta.eql(c.kind.member.who, w)) continue :next;
        _ = try s.addConstraint(a, .{ .kind = .{ .member = .{ .set = id, .rel = rel, .who = w } } });
    }
    if (lead_who) |w| for (s.constraints.items) |*c| if (c.kind == .member and c.kind.member.set == id) {
        c.kind.member.leads = std.meta.eql(c.kind.member.who, w);
    };
    unlockFollowers(s);
}

/// A follower's own dimension of what its leader decides can only report:
/// made so, or the two would contradict each other.
fn unlockFollowers(s: *Sketch) void {
    if (!anyLed(s.constraints.items)) return;
    for (s.constraints.items) |*c| if (c.driving and c.isDimension() and followed(s, c.*)) {
        c.driving = false;
    };
}

/// Member `id` made its set's leader, or (`on` false) the set left with
/// none. Of perpendiculars only the leader is known to the others: it cannot
/// be handed on or given up.
pub fn lead(s: *Sketch, id: ConstraintId, on: bool) Error!void {
    if (id >= s.constraints.items.len) return error.NoSuchConstraint;
    const c = s.constraints.items[id];
    if (c.kind != .member or c.kind.member.rel.needsLeader()) return error.WrongKind;
    for (s.constraints.items, 0..) |*x, i| if (x.kind == .member and x.kind.member.set == c.kind.member.set) {
        x.kind.member.leads = on and i == id;
    };
    unlockFollowers(s);
}

/// Whether size, direction or angle dimension `c` measures what a follower
/// takes from its leader: so it can only report.
pub fn followed(s: *const Sketch, c: Constraint) bool {
    for (s.constraints.items) |x| {
        if (x.kind != .member or !x.driving) continue;
        const m = x.kind.member;
        if (m.leads or leaderOf(s.constraints.items, m.set) == null) continue;
        const same = switch (c.kind) {
            .distance => |d| m.rel == .equal and switch (m.who) {
                .geom => |g| d.a.geom == g and d.b.geom == g and d.a.role != d.b.role,
                .span => |sp| sp == .points and ((std.meta.eql(sp.points[0], d.a) and std.meta.eql(sp.points[1], d.b)) or (std.meta.eql(sp.points[0], d.b) and std.meta.eql(sp.points[1], d.a))),
                .angle => false,
            },
            inline .radius, .diameter => |r| m.rel == .equal and m.who == .geom and m.who.geom == r.g,
            .angle => |an| switch (m.who) {
                .angle => |w| (w.a == an.a and w.b == an.b) or (w.a == an.b and w.b == an.a),
                .geom => |g| m.rel != .equal and (an.a == g or an.b == g) and (an.a == root.h_axis or an.b == root.h_axis or an.a == root.v_axis or an.b == root.v_axis),
                .span => false,
            },
            else => false,
        };
        if (same) return true;
    }
    return false;
}

const testing = std.testing;

fn seg(s: *Sketch, a: Allocator, x0: f64, y0: f64, x1: f64, y1: f64) !GeomId {
    return s.addSegment(a, .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 }, false);
}

fn len(s: *const Sketch, g: GeomId) f64 {
    const p = s.point(.{ .geom = g, .role = .start }) catch unreachable;
    const q = s.point(.{ .geom = g, .role = .end }) catch unreachable;
    return std.math.hypot(q.x - p.x, q.y - p.y);
}

fn turn(s: *const Sketch, g: GeomId) f64 {
    const p = s.point(.{ .geom = g, .role = .start }) catch unreachable;
    const q = s.point(.{ .geom = g, .role = .end }) catch unreachable;
    return std.math.atan2(q.y - p.y, q.x - p.x);
}

test "a set: all alike to each other, any leads, one taken out leaves the rest" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    const g = [_]GeomId{ try seg(&s, a, 0, 0, 10, 0), try seg(&s, a, 0, 5, 12, 5), try seg(&s, a, 0, 10, 14, 10) };
    // A pair first, folded in when a third joins.
    _ = try s.addConstraint(a, .{ .kind = .{ .equal = .{ .a = g[0], .b = g[1] } } });
    try relate(&s, a, .equal, &.{ .{ .geom = g[1] }, .{ .geom = g[2] } }, null);
    try testing.expectEqual(3, s.constraints.items.len);
    try testing.expect((try s.solve(a)).solved);
    try testing.expectApproxEqAbs(len(&s, g[0]), len(&s, g[2]), 1e-6);
    // A size on any of them is all of theirs.
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = g[2], .role = .start }, .b = .{ .geom = g[2], .role = .end }, .value = 20 } } });
    try testing.expect((try s.solve(a)).solved);
    for (g) |x| try testing.expectApproxEqAbs(20, len(&s, x), 1e-6);
    // The first gone, the other two are still alike.
    try s.removeGeometry(g[0]);
    try testing.expectEqual(2, sizeOf(s.constraints.items, 0));
    try s.removeGeometry(g[1]);
    try testing.expectEqual(0, sizeOf(s.constraints.items, 0));
}

test "a leader: its followers go with it, and pulling at one never moves it" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    const g = [_]GeomId{ try seg(&s, a, 0, 0, 10, 1), try seg(&s, a, 0, 5, 12, 5), try seg(&s, a, 0, 10, 14, 11) };
    const whos = [_]Who{ .{ .geom = g[0] }, .{ .geom = g[1] }, .{ .geom = g[2] } };
    try relate(&s, a, .parallel, &whos, 1);
    try relate(&s, a, .equal, &whos, 1);
    try testing.expect((try s.solve(a)).solved);
    // Made, the leader stayed as it was.
    try testing.expectApproxEqAbs(0, turn(&s, g[1]), 1e-9);
    try testing.expectApproxEqAbs(12, len(&s, g[1]), 1e-9);
    try testing.expectApproxEqAbs(12, len(&s, g[2]), 1e-6);
    // A follower's end pulled well away: it keeps to the leader.
    _ = try s.drag(a, a, .{ .geom = g[2], .role = .end }, .{ .x = 25, .y = 30 });
    try testing.expectApproxEqAbs(0, turn(&s, g[1]), 1e-9);
    try testing.expectApproxEqAbs(12, len(&s, g[1]), 1e-9);
    try testing.expectApproxEqAbs(0, @sin(turn(&s, g[2])), 1e-6);
    try testing.expectApproxEqAbs(12, len(&s, g[2]), 1e-6);
    // The leader's end pulled: all of them go with it.
    _ = try s.drag(a, a, .{ .geom = g[1], .role = .end }, .{ .x = 0, .y = 25 });
    try testing.expectApproxEqAbs(20, len(&s, g[1]), 1e-6);
    for (g) |x| {
        try testing.expectApproxEqAbs(20, len(&s, x), 1e-6);
        try testing.expectApproxEqAbs(0, @sin(turn(&s, x) - std.math.pi / 2.0), 1e-6);
    }
    // A size on a follower does not move the leader: it cannot hold.
    const d: Constraint = .{ .kind = .{ .distance = .{ .a = .{ .geom = g[0], .role = .start }, .b = .{ .geom = g[0], .role = .end }, .value = 33 } } };
    try testing.expect(followed(&s, d));
    _ = try s.addConstraint(a, d);
    try testing.expect(!(try s.solve(a)).solved);
    try testing.expectApproxEqAbs(20, len(&s, g[1]), 1e-6);
}

test "a leader joined to its followers, one following in another set, and perpendiculars" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    // A corner: the follower starts where the leader ends.
    const lead_ = try seg(&s, a, 0, 0, 10, 0);
    const up = try seg(&s, a, 10, 0, 11, 8);
    const far = try seg(&s, a, 20, 0, 21, 9);
    const along = try seg(&s, a, 0, 20, 9, 22);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = lead_, .role = .end }, .{ .geom = up, .role = .start } } } });
    try relate(&s, a, .perpendicular, &.{ .{ .geom = lead_ }, .{ .geom = up }, .{ .geom = far } }, 0);
    // `up`, a follower there, leads in length; `along` leads the first's direction.
    try relate(&s, a, .equal, &.{ .{ .geom = up }, .{ .geom = far } }, 0);
    try relate(&s, a, .parallel, &.{ .{ .geom = along }, .{ .geom = lead_ } }, 0);
    const way = turn(&s, along);
    try testing.expect((try s.solve(a)).solved);
    try testing.expectApproxEqAbs(way, turn(&s, along), 1e-9);
    try testing.expectApproxEqAbs(way, turn(&s, lead_), 1e-6);
    try testing.expectApproxEqAbs(0, @cos(turn(&s, up) - way), 1e-6);
    try testing.expectApproxEqAbs(0, @cos(turn(&s, far) - way), 1e-6);
    try testing.expectApproxEqAbs(len(&s, up), len(&s, far), 1e-6);
    try testing.expectError(error.WrongKind, relate(&s, a, .perpendicular, &.{ .{ .geom = up }, .{ .geom = far } }, null));
}

test "angles alike, and the leader handed on and given up" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    const g = [_]GeomId{ try seg(&s, a, 0, 0, 10, 0), try seg(&s, a, 0, 0, 7, 7), try seg(&s, a, 20, 0, 30, 0), try seg(&s, a, 20, 0, 29, 5) };
    try relate(&s, a, .angle, &.{ .{ .angle = .{ .a = g[0], .b = g[1] } }, .{ .angle = .{ .a = g[2], .b = g[3] } } }, 1);
    const was = turn(&s, g[3]) - turn(&s, g[2]);
    try testing.expect((try s.solve(a)).solved);
    try testing.expectApproxEqAbs(was, turn(&s, g[3]) - turn(&s, g[2]), 1e-9);
    try testing.expectApproxEqAbs(was, turn(&s, g[1]) - turn(&s, g[0]), 1e-6);
    const n = s.constraints.items.len;
    try lead(&s, @intCast(n - 2), true);
    try testing.expectEqual(@as(?ConstraintId, @intCast(n - 2)), leaderOf(s.constraints.items, 0));
    try lead(&s, @intCast(n - 2), false);
    try testing.expect(!anyLed(s.constraints.items));
}

test "a perpendicular set's leader taken away: the rest stay parallel; two of them taken off at once" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    var g: [4]GeomId = undefined;
    g[0] = try seg(&s, a, 0, 0, 40, 1);
    for (g[1..], 1..) |*x, i| {
        const at: f64 = @floatFromInt(10 * i);
        x.* = try seg(&s, a, at, 5, at + 1, 30);
    }
    try relate(&s, a, .perpendicular, &.{ .{ .geom = g[0] }, .{ .geom = g[1] }, .{ .geom = g[2] }, .{ .geom = g[3] } }, 0);
    const leader = leaderOf(s.constraints.items, 0).?;
    try s.removeConstraint(leader);
    try testing.expectEqual(3, s.constraints.items.len);
    for (s.constraints.items) |c| try testing.expectEqual(Relation.parallel, c.kind.member.rel);
    try s.removeConstraints(&.{ 0, 2 });
    try testing.expectEqual(0, s.constraints.items.len);
}

test "a follower with its own locked length: unlocked as the leader is made, or joined, and it follows" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    const p = try seg(&s, a, 0, 0, 30, 0);
    const q = try seg(&s, a, 0, 10, 50, 10);
    const r = try seg(&s, a, 0, 20, 70, 20);
    for ([_]GeomId{ p, q, r }, [_]f64{ 30, 50, 70 }) |g, v| _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = v } } });
    try relate(&s, a, .equal, &.{ .{ .geom = p }, .{ .geom = q } }, null);
    // A group: both still locked, for the sketch to flag.
    try testing.expect(s.constraints.items[0].driving and s.constraints.items[1].driving);
    const member: ConstraintId = for (s.constraints.items, 0..) |c, i| {
        if (c.kind == .member and c.kind.member.who.geom == p) break @intCast(i);
    } else unreachable;
    try lead(&s, member, true);
    try testing.expect(s.constraints.items[0].driving and !s.constraints.items[1].driving);
    _ = try s.solve(a);
    try testing.expectApproxEqAbs(30, len(&s, p), 1e-9);
    try testing.expectApproxEqAbs(30, len(&s, q), 1e-9);
    // One joining what is led follows too.
    try relate(&s, a, .equal, &.{ .{ .geom = q }, .{ .geom = r } }, null);
    try testing.expect(!s.constraints.items[2].driving);
    _ = try s.solve(a);
    try testing.expectApproxEqAbs(30, len(&s, p), 1e-9);
    try testing.expectApproxEqAbs(30, len(&s, r), 1e-9);
}

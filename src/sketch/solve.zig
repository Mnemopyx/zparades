//! Solving a sketch and analysing what holds it, on the generic constraint
//! library (`zparades_constraint`): the sketch's vars are its unknowns, each
//! arc's own equation and each driving constraint's residuals its rows.
//! Solved, points held together by coincident constraints are given exactly
//! the same coordinates (a fixed one's, if any), so what they join closes
//! exactly.

const std = @import("std");
const root = @import("root.zig");
const cs = @import("zparades_constraint");
const sets = @import("sets.zig");
const origin = @import("origin.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const ConstraintId = root.ConstraintId;

pub const Result = cs.solve.Result;
pub const Stop = cs.solve.Stop;

pub const Analysis = struct {
    pub const _fields = .{ .redundant = .{ .index_of = root.Constraint }, .conflicting = .{ .index_of = root.Constraint }, .free = .{ .index_of = root.Geometry } };
    /// Degrees of freedom left.
    dof: usize,
    solved: bool,
    /// Solved, with nothing free and nothing conflicting.
    fully_constrained: bool,
    /// Constraints that add nothing (all or part of them) to those before.
    redundant: []const ConstraintId,
    /// Constraints that cannot all hold together.
    conflicting: []const ConstraintId,
    /// Geometry with any freedom left.
    free: []const GeomId,
};

/// The sketch's rows: each arc's own equation, then each driving
/// constraint's residuals, in order.
const Rows = struct {
    s: *Sketch,

    pub fn rows(ctx: Rows, out: *cs.solve.Rows) !void {
        try ctx.s.store().rows(ctx.s.constraints.items, out);
    }

    fn list(ctx: Rows) []const root.Constraint {
        return ctx.s.constraints.items;
    }
};

fn problem(s: *Sketch) cs.solve.Problem {
    return .{ .vars = s.vars.items, .fixed = s.fixed.items, .stop = s.stop };
}

/// One solve of `rows`, the origins of objects holding their places more
/// strongly than other points (`origin.zig`).
fn once(s: *Sketch, gpa: Allocator, rows: anytype) !Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const origins = try origin.all(s, a);
    if (origins.len == 0) return cs.solve.solve(gpa, problem(s), rows);
    const before = try a.dupe(f64, s.vars.items);
    var p = problem(s);
    p.give = try origin.gives(s, a, origins);
    const res = try cs.solve.solve(gpa, p, rows);
    if (!res.solved) return res;
    // An origin that gave only a trifle, others having done the rest, did
    // not have to move at all: exactly where it was, the rest solved to it.
    const moved = try a.dupe(f64, s.vars.items);
    const fixed = try a.dupe(bool, s.fixed.items);
    defer @memcpy(s.fixed.items, fixed);
    if (!origin.settle(s, origins, before)) return res;
    const still = try cs.solve.solve(gpa, p, rows);
    if (still.solved) return .{ .solved = true, .residual = still.residual, .iterations = res.iterations + still.iterations };
    @memcpy(s.vars.items, moved);
    return res;
}

/// Solves `rows` over sketch `s`, its images then put where their
/// originals are.
fn run(s: *Sketch, gpa: Allocator, r: anytype) !Result {
    const res = if (root.linked.anyHeld(s, r.list())) try linked(s, gpa, r.list()) else try plainly(s, gpa, r);
    s.refreshImages();
    return res;
}

fn plainly(s: *Sketch, gpa: Allocator, r: anytype) !Result {
    return if (sets.anyLed(r.list())) led(s, gpa, r.list()) else once(s, gpa, r);
}

/// With linked copies (`linked.zig`) that something holds: first all but
/// what holds them, so that each group is as its own constraints have it;
/// then what does by moving the copies, then turning them too, then moving
/// what they are held to; only when none of that is enough does a group
/// change with its copy (a dimension put on the copy).
fn linked(s: *Sketch, gpa: Allocator, all: []const root.Constraint) !Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const now = try a.dupe(root.Constraint, all);
    for (now) |*c| if (c.driving and root.linked.holds(s, c.*)) {
        c.driving = false;
    };
    _ = try plainly(s, gpa, RowsWith{ .s = s, .all = now });
    s.refreshImages();
    const fixed = try a.dupe(bool, s.fixed.items);
    defer @memcpy(s.fixed.items, fixed);
    const from = try a.dupe(f64, s.vars.items);
    for ([_]root.linked.Stage{ .moved, .turned, .others }) |stage| {
        root.linked.keep(s, fixed, stage);
        const res = try plainly(s, gpa, RowsWith{ .s = s, .all = all });
        if (res.solved) return res;
        @memcpy(s.vars.items, from);
    }
    @memcpy(s.fixed.items, fixed);
    return plainly(s, gpa, RowsWith{ .s = s, .all = all });
}

/// With sets that have a leader ("Followers can't drive leader.",
/// Mnemopyx, 2026-12-24): first all but what their followers are held by, so
/// each leader comes to where everything else has it, whatever pulls at a
/// follower; then the followers to it, the leader kept still. When that
/// cannot be, the leader may be carried along, but what its followers take
/// from it (its direction, its length) stays. A leader that follows in
/// another set waits for that one.
fn led(s: *Sketch, gpa: Allocator, all: []const root.Constraint) !Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const now = try a.alloc(root.Constraint, all.len);
    @memcpy(now, all);
    // The leaders, by constraint; their sets not on yet.
    var waiting: std.ArrayList(u32) = .empty;
    for (all, now, 0..) |c, *x, i| if (c.kind == .member and c.driving) {
        if (sets.leaderOf(all, c.kind.member.set) == null) continue;
        x.driving = false;
        if (c.kind.member.leads) try waiting.append(a, @intCast(i));
    };
    var res = try once(s, gpa, RowsWith{ .s = s, .all = now });
    const fixed = try a.dupe(bool, s.fixed.items);
    defer @memcpy(s.fixed.items, fixed);
    var held: std.ArrayList(root.Constraint) = .empty;
    while (waiting.items.len > 0) {
        // Those that follow in no set still waiting; all of them when they
        // wait on one another.
        var ready: std.ArrayList(u32) = .empty;
        var i: usize = 0;
        while (i < waiting.items.len) {
            if (follows(all, waiting.items, waiting.items[i])) {
                i += 1;
            } else try ready.append(a, waiting.orderedRemove(i));
        }
        if (ready.items.len == 0) {
            try ready.appendSlice(a, waiting.items);
            waiting.clearRetainingCapacity();
        }
        for (ready.items) |k| {
            const set = all[k].kind.member.set;
            for (all, now) |c, *x| if (c.kind == .member and c.kind.member.set == set) {
                x.driving = c.driving;
            };
            if (keeps(s, all[k].kind.member)) |c| try held.append(a, c);
        }
        const from = try a.dupe(f64, s.vars.items);
        for (ready.items) |k| for (s.geometry.items, 0..) |g, gi| {
            if (!all[k].kind.member.who.names(@intCast(gi))) continue;
            var buf: [10]root.VarId = undefined;
            for (s.varsOf(g, &buf)) |v| s.fixed.items[v] = true;
        };
        res = try once(s, gpa, RowsWith{ .s = s, .all = now });
        @memcpy(s.fixed.items, fixed);
        if (res.solved) continue;
        const still = try a.dupe(f64, s.vars.items);
        @memcpy(s.vars.items, from);
        const both = try std.mem.concat(a, root.Constraint, &.{ now, held.items });
        const carried = try once(s, gpa, RowsWith{ .s = s, .all = both });
        if (carried.solved) res = carried else @memcpy(s.vars.items, still);
    }
    return res;
}

/// Whether leader `k` follows in a set another of `waiting` leads.
fn follows(all: []const root.Constraint, waiting: []const u32, k: u32) bool {
    for (waiting) |w| {
        if (w == k) continue;
        for (all) |c| if (c.kind == .member and c.driving and !c.kind.member.leads and c.kind.member.set == all[w].kind.member.set and std.meta.eql(c.kind.member.who, all[k].kind.member.who)) return true;
    }
    return false;
}

/// What leader `m` gives its followers, held as it is now.
fn keeps(s: *Sketch, m: root.geometry.Member) ?root.Constraint {
    var c: root.Constraint = switch (m.who) {
        .geom => |g| switch (m.rel) {
            .parallel, .perpendicular => .{ .kind = .{ .angle = .{ .a = root.h_axis, .b = g, .value = 0 } } },
            else => switch (s.geometry.items[g].kind) {
                .circle, .arc => .{ .kind = .{ .radius = .{ .g = g, .value = 0 } } },
                else => .{ .kind = .{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = 0 } } },
            },
        },
        .angle => |an| .{ .kind = .{ .angle = .{ .a = an.a, .b = an.b, .value = 0 } } },
        .span => |sp| switch (sp) {
            .points => |ps| .{ .kind = .{ .distance = .{ .a = ps[0], .b = ps[1], .value = 0 } } },
            else => return null,
        },
    };
    const v = s.measure(c) orelse return null;
    switch (c.kind) {
        inline .angle, .radius, .distance => |*d| d.value = v,
        else => unreachable,
    }
    return c;
}

/// A sketch's rows with extra constraints after its own (holds for one
/// solve): an extra one is owned by its index past the sketch's.
const RowsWith = struct {
    s: *Sketch,
    all: []const root.Constraint,

    pub fn rows(ctx: RowsWith, out: *cs.solve.Rows) !void {
        try ctx.s.store().rows(ctx.all, out);
    }

    fn list(ctx: RowsWith) []const root.Constraint {
        return ctx.all;
    }
};

/// A library object's parameter that gave in the last `solveHolding`: so
/// it can be said (Mnemopyx 2026-12-21: report what gave).
pub const Gave = struct { object: root.GroupId, param: u32 };

/// What the last `solveHolding` of a sketch has to say (`Sketch.last`):
/// kept with the sketch, so sketches are solved on several threads at once.
pub const Report = struct {
    /// What gave (the first few), and how many.
    gave: [8]Gave = @splat(.{ .object = 0, .param = 0 }),
    gave_n: usize = 0,
    /// Refused for turning an object inside out (its values put back).
    turned_over: bool = false,
    /// Refused for leaving an object's side no length (a round-rect's
    /// height down to twice its radius: the shape its own constraints
    /// describe is gone; its values put back).
    no_room: bool = false,
    /// Whether everything holds.
    solved: bool = true,

    pub fn whatGave(r: *const Report) []const Gave {
        return r.gave[0..r.gave_n];
    }
};

/// Solves the sketch as `solve` does, with every library object's
/// parameters held where they are as soft values (Mnemopyx 2026-12-21: a
/// round-rect's corner radius is a value nonetheless; it changes only when
/// there is no other way). The constraints are required; the holds give,
/// one at a time and only those that conflict, sizes before radii; then
/// nothing moves that need not. A solve that turns an object inside out (a
/// round-rect's side reversed or a corner flipped) is refused: its values
/// are put back and it reads as not solved.
pub fn solveHolding(s: *Sketch, gpa: Allocator) root.Error!Result {
    s.last = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lib = root.library;
    const Hold = struct { c: root.Constraint, object: root.GroupId, param: u32, keep: u8, m: root.Constraint, v: f64, limit: bool = false };
    var holds: std.ArrayList(Hold) = .empty;
    var dropped: std.ArrayList(Hold) = .empty;
    var objects: std.ArrayList(root.GroupId) = .empty;
    for (s.groups.list.items, 0..) |g, gi| {
        if (g.removed or g.kind != .library) continue;
        const id: root.GroupId = @intCast(gi);
        try objects.append(a, id);
        for (g.paramList()) |q| {
            const now = lib.measure(s, q.measure) orelse continue;
            // A radius keeps longest.
            const keep: u8 = switch (q.measure.kind) {
                .radius, .diameter => 1,
                else => 0,
            };
            try holds.append(a, .{ .c = lib.heldAt(s, q.measure, now), .object = id, .param = q.id, .keep = keep, .m = q.measure, .v = now });
        }
    }
    if (holds.items.len == 0) return solve(s, gpa);
    const saved = try a.dupe(f64, s.vars.items);
    const n0 = s.constraints.items.len;
    var res: Result = undefined;
    while (true) {
        const all = try a.alloc(root.Constraint, n0 + holds.items.len);
        @memcpy(all[0..n0], s.constraints.items);
        for (holds.items, all[n0..]) |h, *c| c.* = h.c;
        res = run(s, gpa, RowsWith{ .s = s, .all = all }) catch |e| return @as(root.Error, @errorCast(e));
        if (res.solved or holds.items.len == 0) break;
        // Which holds stand in the way: of those, the readiest gives.
        @memcpy(s.vars.items, saved);
        var an_arena: std.heap.ArenaAllocator = .init(gpa);
        defer an_arena.deinit();
        const an = cs.solve.analyse(gpa, an_arena.allocator(), problem(s), RowsWith{ .s = s, .all = all }) catch |e| return @as(root.Error, @errorCast(e));
        // Those in the way, readiest first: the first whose giving alone
        // lets it solve gives; when none alone does, the readiest gives and
        // the rest are tried again.
        var cands: std.ArrayList(usize) = .empty;
        for (an.conflicting) |o| {
            if (o.kind == cs.solve.Owner.internal or o.index < n0) continue;
            const i = o.index - n0;
            if (i < holds.items.len and std.mem.indexOfScalar(usize, cands.items, i) == null) try cands.append(a, i);
        }
        // None in the way by rank (a limit, not a dependency: a height
        // under twice the radius): any of them may be.
        const limit = cands.items.len == 0;
        if (limit) for (0..holds.items.len) |i| try cands.append(a, i);
        std.mem.sort(usize, cands.items, holds.items, struct {
            fn lt(hs: []const Hold, x: usize, y: usize) bool {
                return hs[x].keep < hs[y].keep;
            }
        }.lt);
        var pick: ?usize = null;
        for (cands.items) |i| {
            const without = try a.alloc(root.Constraint, n0 + holds.items.len - 1);
            @memcpy(without[0..n0], s.constraints.items);
            var k: usize = n0;
            for (holds.items, 0..) |h, j| if (j != i) {
                without[k] = h.c;
                k += 1;
            };
            const r = run(s, gpa, RowsWith{ .s = s, .all = without }) catch |e| return @as(root.Error, @errorCast(e));
            // Solved only by turning an object inside out is not solved.
            const ok = r.solved and !turnedAny(s, objects.items, saved);
            @memcpy(s.vars.items, saved);
            if (ok) {
                pick = i;
                break;
            }
        }
        if (pick == null and cands.items.len > 0) pick = cands.items[0];
        if (pick) |i| {
            // Said only when it gave at a limit: one a constraint sets
            // outright (the height a new dimension gives) is what was asked.
            if (limit and s.last.gave_n < s.last.gave.len) {
                s.last.gave[s.last.gave_n] = .{ .object = holds.items[i].object, .param = holds.items[i].param };
                s.last.gave_n += 1;
            }
            var d = holds.orderedRemove(i);
            d.limit = limit;
            try dropped.append(a, d);
        } else {
            // None of them in particular: solved as before, without holds.
            res = run(s, gpa, Rows{ .s = s }) catch |e| return @as(root.Error, @errorCast(e));
            break;
        }
    }
    // Turned inside out (a side run backwards past its length; Mnemopyx
    // 2026-12-21: a round-rect is by definition convex): the new values are
    // walked to in steps, each from the last, and a side that goes past
    // nothing at a step is held at (next to) nothing from there on, so the
    // shape changes continuously: a radius shrinks with a height it no
    // longer fits in, rather than a side turning over.
    var stops: std.ArrayList(root.Constraint) = .empty;
    if (res.solved and turnedAny(s, objects.items, saved)) {
        @memcpy(s.vars.items, saved);
        const from = try a.alloc(?f64, n0);
        for (s.constraints.items, from) |c, *f| f.* = if (c.driving and c.isDimension()) lib.measure(s, c) else null;
        const prev = try a.dupe(f64, saved);
        const steps = 16;
        step: for (1..steps + 1) |k| {
            const t = @as(f64, @floatFromInt(k)) / steps;
            var round: usize = 0;
            while (round < 4) : (round += 1) {
                const all = try a.alloc(root.Constraint, n0 + holds.items.len + stops.items.len);
                for (s.constraints.items, all[0..n0], from) |c, *x, f| {
                    x.* = c;
                    const v0 = f orelse continue;
                    switch (x.kind) {
                        inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter, .angle, .path_length, .joint_angle => |*d| {
                            const v1 = d.value;
                            d.value = v0 + (v1 - v0) * t;
                        },
                        else => {},
                    }
                }
                for (holds.items, all[n0 .. n0 + holds.items.len]) |h, *c| c.* = h.c;
                @memcpy(all[n0 + holds.items.len ..], stops.items);
                res = run(s, gpa, RowsWith{ .s = s, .all = all }) catch |e| return @as(root.Error, @errorCast(e));
                if (!res.solved) break :step;
                // A side gone past nothing at this step: held at (next to)
                // nothing from here on, the step taken again.
                var added = false;
                for (objects.items) |id| {
                    var buf: [16]root.GeomId = undefined;
                    for (lib.reversedSides(s, id, saved, &buf)) |g| {
                        // Next to nothing rather than nothing: a side of no
                        // length has no direction for its corners to meet.
                        const c: root.Constraint = .{ .kind = .{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = 1e-6 } } };
                        const have = for (stops.items) |x| {
                            if (std.meta.eql(x.kind, c.kind)) break true;
                        } else false;
                        if (!have) {
                            try stops.append(a, c);
                            added = true;
                        }
                    }
                }
                if (!added) break;
                @memcpy(s.vars.items, prev);
            }
            @memcpy(prev, s.vars.items);
        }
    }
    // Each that gave gives no more than it must: moved back toward its
    // value as far as the rest still allow (a radius shrinks only to what
    // the new height leaves room for), found by halving.
    // Only those that gave at a limit: one that a constraint sets outright
    // has nowhere to go back to.
    if (res.solved and !turnedAny(s, objects.items, saved)) for (dropped.items) |d| {
        if (!d.limit) continue;
        const now = lib.measure(s, d.m) orelse continue;
        if (@abs(now - d.v) < 1e-9) continue;
        const best = try a.dupe(f64, s.vars.items);
        var lo: f64 = 0;
        var hi: f64 = 1;
        for (0..36) |_| {
            const mid = (lo + hi) / 2;
            const all = try a.alloc(root.Constraint, n0 + holds.items.len + stops.items.len + 1);
            @memcpy(all[0..n0], s.constraints.items);
            for (holds.items, all[n0 .. n0 + holds.items.len]) |h, *c| c.* = h.c;
            @memcpy(all[n0 + holds.items.len .. all.len - 1], stops.items);
            all[all.len - 1] = lib.heldAt(s, d.m, now + (d.v - now) * mid);
            @memcpy(s.vars.items, best);
            const r = run(s, gpa, RowsWith{ .s = s, .all = all }) catch |e| return @as(root.Error, @errorCast(e));
            if (r.solved and !turnedAny(s, objects.items, saved)) {
                lo = mid;
                @memcpy(best, s.vars.items);
            } else hi = mid;
        }
        @memcpy(s.vars.items, best);
        if (lo > 0) {
            var h = d;
            h.c = lib.heldAt(s, d.m, now + (d.v - now) * lo);
            try holds.append(a, h);
        }
    };
    if (res.solved) {
        for (objects.items) |id| if (lib.sideOfNoLength(s, id)) {
            @memcpy(s.vars.items, saved);
            s.last.no_room = true;
            s.last.gave_n = 0;
            return .{ .solved = false, .residual = res.residual, .iterations = res.iterations };
        };
        for (objects.items) |id| if (lib.turnedOverSince(s, id, saved)) {
            @memcpy(s.vars.items, saved);
            s.last.turned_over = true;
            s.last.gave_n = 0;
            return .{ .solved = false, .residual = res.residual, .iterations = res.iterations };
        };
        try joinCoincident(s, gpa);
    }
    return res;
}

fn turnedAny(s: *const Sketch, objects: []const root.GroupId, before: []const f64) bool {
    for (objects) |id| if (root.library.turnedOverSince(s, id, before)) return true;
    return false;
}

/// Solves the sketch: changes its unknowns the least it can to make every
/// residual zero. Not solved (with the least residual it found) when the
/// constraints cannot all hold.
pub fn solve(s: *Sketch, gpa: Allocator) root.Error!Result {
    const res = run(s, gpa, Rows{ .s = s }) catch |e| return @as(root.Error, @errorCast(e));
    if (res.solved) try joinCoincident(s, gpa);
    return res;
}

fn joinCoincident(s: *Sketch, gpa: Allocator) root.Error!void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Union-find over points, by their x var.
    const parent = try a.alloc(u32, s.vars.items.len);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    const ys = try a.alloc(u32, s.vars.items.len);
    const find = struct {
        fn f(par: []u32, i: u32) u32 {
            var r = i;
            while (par[r] != r) r = par[r];
            return r;
        }
    }.f;
    var any = false;
    for (s.constraints.items) |c| switch (c.kind) {
        .coincident => |ps| {
            // Points in frames of their own (an object's transform
            // between them) share no coordinates: not joined.
            if (s.groups.transformed) {
                const st = s.store();
                if (!std.meta.eql(st.geomMat(ps[0].geom), st.geomMat(ps[1].geom))) continue;
            }
            // A bind point (no unknowns of its own) is not joined.
            const p = s.pointOf(ps[0]) catch continue;
            const q = s.pointOf(ps[1]) catch continue;
            ys[p.x] = p.y;
            ys[q.x] = q.y;
            var rp = find(parent, p.x);
            var rq = find(parent, q.x);
            if (rp == rq) continue;
            // A fixed point leads its group.
            if (s.fixed.items[rq]) std.mem.swap(u32, &rp, &rq);
            parent[rq] = rp;
            any = true;
        },
        else => {},
    };
    if (!any) return;
    for (s.constraints.items) |c| switch (c.kind) {
        .coincident => |ps| for (ps) |r| {
            const p = s.pointOf(r) catch continue;
            const lead = find(parent, p.x);
            if (lead == p.x or s.fixed.items[p.x]) continue;
            s.vars.items[p.x] = s.vars.items[lead];
            s.vars.items[p.y] = s.vars.items[ys[lead]];
        },
        else => {},
    };
    s.refreshImages();
}

/// What holds the sketch as it stands (solve it first): degrees of
/// freedom, redundant and conflicting constraints, free geometry.
/// Allocated from `out`.
pub fn analyse(s: *Sketch, gpa: Allocator, out: Allocator) root.Error!Analysis {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const an = cs.solve.analyse(gpa, arena.allocator(), problem(s), Rows{ .s = s }) catch |e| return @as(root.Error, @errorCast(e));
    const ids = struct {
        fn f(al: Allocator, os: []const cs.solve.Owner) ![]ConstraintId {
            const r = try al.alloc(ConstraintId, os.len);
            for (os, r) |o, *x| x.* = o.index;
            return r;
        }
    }.f;
    const free_var = an.free;
    var free: std.ArrayList(GeomId) = .empty;
    for (s.geometry.items, 0..) |g, gi| {
        if (g.reference or g.removed) continue;
        var ubuf: [8]root.VarId = undefined;
        const any = switch (g.kind) {
            .point => |p| free_var[p.x] or free_var[p.y],
            .affine => false,
            .segment => |sg| free_var[sg.a.x] or free_var[sg.a.y] or free_var[sg.b.x] or free_var[sg.b.y],
            .circle => |ci| free_var[ci.c.x] or free_var[ci.c.y] or free_var[ci.r],
            .arc => |ar| free_var[ar.c.x] or free_var[ar.c.y] or free_var[ar.a.x] or free_var[ar.a.y] or free_var[ar.b.x] or free_var[ar.b.y] or (if (ar.through) |m| free_var[m.x] or free_var[m.y] else false),
            .ellipse, .bezier => blk: {
                var vb: [10]root.VarId = undefined;
                for (s.varsOf(g, &vb)) |v| {
                    if (free_var[v]) break :blk true;
                }
                break :blk false;
            },
            .line => |ln| free_var[ln.theta] or free_var[ln.rho],
            .ray => |ry| free_var[ry.o.x] or free_var[ry.o.y] or free_var[ry.angle],
            .polar_grid => |pg| for (pg.unknowns(&ubuf)) |v| {
                if (free_var[v]) break true;
            } else false,
            .tessellation => |t| for (t.unknowns()) |v| {
                if (free_var[v]) break true;
            } else false,
        };
        if (any) try free.append(out, @intCast(gi));
    }
    // An image is as free as its original, a parallel as its distance or
    // its original; twice over, as either may be of the other.
    const add = struct {
        fn f(o: anytype, list: *std.ArrayList(GeomId), g: GeomId) !void {
            if (std.mem.indexOfScalar(GeomId, list.items, g) == null) try list.append(o, g);
        }
    }.f;
    for (0..2) |_| {
        for (s.symmetries.items) |y| if (!y.removed) for (y.images.items) |im| {
            if (std.mem.indexOfScalar(GeomId, free.items, im.of) != null or (if (y.linked) |l| free_var[l.x] or free_var[l.y] or free_var[l.angle] else false)) try add(out, &free, im.g);
        };
        for (s.offsets.items) |y| if (!y.removed) for (y.members.items) |m| {
            if (free_var[y.distance] or std.mem.indexOfScalar(GeomId, free.items, m.of) != null) try add(out, &free, m.g);
        };
    }
    return .{
        .dof = an.dof,
        .solved = an.solved,
        .fully_constrained = an.fully_constrained,
        .redundant = try ids(out, an.redundant),
        .conflicting = try ids(out, an.conflicting),
        .free = free.items,
    };
}

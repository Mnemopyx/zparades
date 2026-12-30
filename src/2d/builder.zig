//! Building paths step by step, keeping how each edge was drawn (the
//! owner, 2026-12-07): a line to a point, an arc by its centre, through a
//! point, or tangent to the edge before it, a cubic by its handles. Every
//! number a step takes is a `Value`: a constant, or a reference to an
//! expression the caller keeps (a sheet cell, a parameter), resolved only
//! when the path is evaluated. So a `Path` is the driving data, never
//! reduced to its curves: change a referenced value and evaluate again,
//! and the same edges, with the same names, follow it.
//!
//!     var b: Builder = .init(a, 100);
//!     const p = try b.moveTo(.at(0, 0)).lineTo(.at(20, 0))
//!         .tangentArcTo(.at(20, 10)).lineTo(.at(0, 10))
//!         .tangentArcTo(.at(0, 0)).close().path();
//!     const w = try p.wire(a, resolver);
//!
//! Errors are sticky: the first one a step meets is kept, later steps do
//! nothing, and `path` returns it. Edge `i` of the result is named
//! `key + i` (the builder's key, then the step that drew it), whole.
//! Consecutive steps share their vertex (the edge starts where the last
//! ended); `moveTo` starts a new run and is allowed only first: a wire is
//! one connected path. Constraints between edges are recorded as data
//! (`constrain`) for a solver behind the caller's interface; evaluating
//! does not apply them.

const std = @import("std");
const curve = @import("curve.zig");
const wire_ = @import("wire.zig");

const Allocator = std.mem.Allocator;
const Point = curve.Point;
const Segment = curve.Segment;
const Arc = curve.Arc;
const Wire = wire_.Wire;
const Name = wire_.Name;

/// An expression the caller keeps, by its ID (the library never reads it:
/// `Resolver` gives its value).
pub const ExprId = enum(u32) { _ };

/// A number a step is driven by: a constant (in the caller's units), or an
/// expression's value, looked up when the path is evaluated.
pub const Value = union(enum) {
    num: f64,
    expr: ExprId,

    pub fn of(x: f64) Value {
        return .{ .num = x };
    }

    pub fn ref(id: ExprId) Value {
        return .{ .expr = id };
    }

    pub fn get(v: Value, r: Resolver) Error!f64 {
        return switch (v) {
            .num => |x| x,
            .expr => |id| r.value(id) orelse error.Unresolved,
        };
    }
};

/// A point of two values.
pub const At = struct {
    x: Value,
    y: Value,

    pub fn at(x: f64, y: f64) At {
        return .{ .x = .of(x), .y = .of(y) };
    }

    pub fn get(p: At, r: Resolver) Error!Point {
        return .{ .x = try p.x.get(r), .y = try p.y.get(r) };
    }
};

/// How expressions get their values: the caller's lookup (null: it has
/// none, or it failed to evaluate).
pub const Resolver = struct {
    ctx: ?*const anyopaque = null,
    lookup: ?*const fn (ctx: ?*const anyopaque, id: ExprId) ?f64 = null,

    /// No expressions: constants only.
    pub const none: Resolver = .{};

    pub fn value(r: Resolver, id: ExprId) ?f64 {
        const f = r.lookup orelse return null;
        return f(r.ctx, id);
    }
};

/// Which way an arc by its centre turns.
pub const Turn = enum { ccw, cw };

/// One step of a path: how its edge is drawn, from where the last ended.
pub const Step = union(enum) {
    /// Where the path starts (first only; draws nothing).
    move: At,
    /// A straight edge to a point.
    line: At,
    /// An arc about `centre`, its radius from the current point, turning
    /// the way `turn` says until it reaches the direction of `to` from the
    /// centre (its end is there, at that radius).
    arc_centre: struct { centre: At, to: At, turn: Turn },
    /// The arc of the circle through the current point, `through` and `to`.
    arc_three: struct { through: At, to: At },
    /// An arc leaving tangent to the edge before it, ending at `to`.
    arc_tangent: At,
    /// A cubic Bézier by its two handles and its end.
    cubic: struct { c1: At, c2: At, to: At },
    /// A straight edge back to the start, if not already there.
    close,
};

/// A constraint recorded between edges (by step index), for the caller's
/// solver; evaluating a path neither checks nor applies them.
pub const Constraint = union(enum) {
    tangent: [2]u32,
    perpendicular: [2]u32,
    parallel: [2]u32,
    equal_length: [2]u32,
    horizontal: u32,
    vertical: u32,
    length: struct { edge: u32, value: Value },
    radius: struct { edge: u32, value: Value },
};

pub const Error = Allocator.Error || error{
    /// A step came before `moveTo`, or `moveTo` came after the first step.
    NoStart,
    /// An expression the resolver could not give.
    Unresolved,
    /// A step cannot be drawn (three points in a line, a radius of nothing,
    /// a tangent arc after nothing, …).
    Degenerate,
};

/// The driving data of a path: its steps and recorded constraints, named
/// from `key`.
pub const Path = struct {
    key: u64,
    steps: []const Step,
    constraints: []const Constraint = &.{},

    /// Step `i`'s edge name (`key + i`, whole); `move` draws none.
    pub fn nameOf(p: Path, i: usize) Name {
        return .{ .key = p.key + i };
    }

    /// The path drawn from its values now: one edge per drawing step,
    /// arcs whole, named after their steps.
    pub fn wire(p: Path, a: Allocator, r: Resolver) Error!Wire {
        var segs: std.ArrayList(Segment) = .empty;
        var names: std.ArrayList(Name) = .empty;
        if (p.steps.len == 0) return .empty;
        if (p.steps[0] != .move) return error.NoStart;
        const start = try p.steps[0].move.get(r);
        var at = start;
        for (p.steps[1..], 1..) |st, i| {
            const s: Segment = switch (st) {
                .move => return error.NoStart,
                .line => |to| .{ .line = .{ at, try to.get(r) } },
                .close => if (at.eql(start)) continue else .{ .line = .{ at, start } },
                .cubic => |c| .{ .cubic = .{ at, try c.c1.get(r), try c.c2.get(r), try c.to.get(r) } },
                .arc_centre => |c| .{ .arc = try arcCentre(at, try c.centre.get(r), try c.to.get(r), c.turn) },
                .arc_three => |c| .{ .arc = try arcThree(at, try c.through.get(r), try c.to.get(r)) },
                .arc_tangent => |to| blk: {
                    if (segs.items.len == 0) return error.Degenerate;
                    const d = endDir(segs.items[segs.items.len - 1]);
                    break :blk .{ .arc = try arcTangent(at, d, try to.get(r)) };
                },
            };
            try segs.append(a, s);
            try names.append(a, p.nameOf(i));
            at = s.end();
        }
        // A path that comes back to its start closes exactly there.
        if (segs.items.len > 0 and near(at, start)) setEnd(&segs.items[segs.items.len - 1], start);
        return .{ .segments = segs.items, .names = names.items };
    }
};

/// Builds a `Path` step by step (see the file's comment).
pub const Builder = struct {
    a: Allocator,
    key: u64,
    steps: std.ArrayList(Step) = .empty,
    constraints: std.ArrayList(Constraint) = .empty,
    err: ?Error = null,

    pub fn init(a: Allocator, key: u64) Builder {
        return .{ .a = a, .key = key };
    }

    pub fn deinit(b: *Builder) void {
        b.steps.deinit(b.a);
        b.constraints.deinit(b.a);
    }

    fn add(b: *Builder, s: Step) *Builder {
        if (b.err != null) return b;
        if ((s == .move) != (b.steps.items.len == 0)) {
            b.err = error.NoStart;
            return b;
        }
        b.steps.append(b.a, s) catch |e| {
            b.err = e;
        };
        return b;
    }

    /// The index the next step will have (for constraints on it).
    pub fn next(b: *const Builder) u32 {
        return @intCast(b.steps.items.len);
    }

    /// The index of the last step (the edge just drawn).
    pub fn last(b: *const Builder) u32 {
        return @intCast(b.steps.items.len -| 1);
    }

    pub fn moveTo(b: *Builder, p: At) *Builder {
        return b.add(.{ .move = p });
    }

    pub fn lineTo(b: *Builder, p: At) *Builder {
        return b.add(.{ .line = p });
    }

    pub fn arcCentre(b: *Builder, centre: At, to: At, turn: Turn) *Builder {
        return b.add(.{ .arc_centre = .{ .centre = centre, .to = to, .turn = turn } });
    }

    pub fn arcThrough(b: *Builder, through: At, to: At) *Builder {
        return b.add(.{ .arc_three = .{ .through = through, .to = to } });
    }

    pub fn tangentArcTo(b: *Builder, to: At) *Builder {
        return b.add(.{ .arc_tangent = to });
    }

    pub fn cubicTo(b: *Builder, c1: At, c2: At, to: At) *Builder {
        return b.add(.{ .cubic = .{ .c1 = c1, .c2 = c2, .to = to } });
    }

    pub fn close(b: *Builder) *Builder {
        return b.add(.close);
    }

    /// Records a constraint (by step indices; see `Constraint`).
    pub fn constrain(b: *Builder, c: Constraint) *Builder {
        if (b.err != null) return b;
        b.constraints.append(b.a, c) catch |e| {
            b.err = e;
        };
        return b;
    }

    /// The path built, or the first error a step met. Its slices are the
    /// builder's own (valid until `deinit`).
    pub fn path(b: *const Builder) Error!Path {
        if (b.err) |e| return e;
        return .{ .key = b.key, .steps = b.steps.items, .constraints = b.constraints.items };
    }
};

fn near(p: Point, q: Point) bool {
    const s = @max(1.0, @max(@abs(p.x), @abs(p.y)));
    return @abs(p.x - q.x) + @abs(p.y - q.y) <= 1e-9 * s;
}

fn setEnd(s: *Segment, p: Point) void {
    switch (s.*) {
        .conic => |*c| c.p[2] = p,
        .arc => |*ar| ar.ends[1] = p,
        inline else => |*q| q[q.len - 1] = p,
    }
}

/// The unit direction a segment arrives at its end in.
fn endDir(s: Segment) Point {
    var d: Point = switch (s) {
        .arc => |ar| ar.deriv(1),
        .line => |q| .{ .x = q[1].x - q[0].x, .y = q[1].y - q[0].y },
        .quad => |q| .{ .x = q[2].x - q[1].x, .y = q[2].y - q[1].y },
        .cubic => |q| if (q[3].eql(q[2])) Point{ .x = q[3].x - q[1].x, .y = q[3].y - q[1].y } else Point{ .x = q[3].x - q[2].x, .y = q[3].y - q[2].y },
        .conic => |c| .{ .x = c.p[2].x - c.p[1].x, .y = c.p[2].y - c.p[1].y },
    };
    const l = std.math.hypot(d.x, d.y);
    if (l > 0) d = .{ .x = d.x / l, .y = d.y / l };
    return d;
}

fn arcCentre(p0: Point, c: Point, to: Point, turn: Turn) Error!Arc {
    const r = std.math.hypot(p0.x - c.x, p0.y - c.y);
    if (!(r > 0)) return error.Degenerate;
    const a0 = std.math.atan2(p0.y - c.y, p0.x - c.x);
    const a1 = std.math.atan2(to.y - c.y, to.x - c.x);
    const tau = 2 * std.math.pi;
    var sweep = a1 - a0;
    if (turn == .ccw) {
        sweep = sweep - tau * @floor(sweep / tau);
        if (sweep == 0) sweep = tau;
    } else {
        sweep = sweep - tau * @ceil(sweep / tau);
        if (sweep == 0) sweep = -tau;
    }
    var arc: Arc = .circle(c, r, a0, sweep);
    arc.ends[0] = p0;
    return arc;
}

fn arcThree(p0: Point, q: Point, p1: Point) Error!Arc {
    // The circumcentre.
    const d = 2 * (p0.x * (q.y - p1.y) + q.x * (p1.y - p0.y) + p1.x * (p0.y - q.y));
    if (@abs(d) < 1e-12 * @max(1.0, std.math.hypot(p1.x - p0.x, p1.y - p0.y))) return error.Degenerate;
    const s0 = p0.x * p0.x + p0.y * p0.y;
    const sq = q.x * q.x + q.y * q.y;
    const s1 = p1.x * p1.x + p1.y * p1.y;
    const c: Point = .{
        .x = (s0 * (q.y - p1.y) + sq * (p1.y - p0.y) + s1 * (p0.y - q.y)) / d,
        .y = (s0 * (p1.x - q.x) + sq * (p0.x - p1.x) + s1 * (q.x - p0.x)) / d,
    };
    // Counter-clockwise when the three turn left.
    const left = (q.x - p0.x) * (p1.y - p0.y) - (q.y - p0.y) * (p1.x - p0.x) > 0;
    var arc = try arcCentre(p0, c, p1, if (left) .ccw else .cw);
    arc.ends[1] = p1;
    return arc;
}

fn arcTangent(p0: Point, dir: Point, p1: Point) Error!Arc {
    // The centre is along the normal at p0: p0 + n r, |p1 - centre| = r.
    const n: Point = .{ .x = -dir.y, .y = dir.x };
    const w: Point = .{ .x = p1.x - p0.x, .y = p1.y - p0.y };
    const wn = w.x * n.x + w.y * n.y;
    if (@abs(wn) < 1e-12 * @max(1.0, std.math.hypot(w.x, w.y))) return error.Degenerate;
    const r = (w.x * w.x + w.y * w.y) / (2 * wn); // signed: > 0 turns left
    const c: Point = .{ .x = p0.x + n.x * r, .y = p0.y + n.y * r };
    var arc = try arcCentre(p0, c, p1, if (r > 0) .ccw else .cw);
    arc.ends[1] = p1;
    return arc;
}

const testing = std.testing;

test "builder: a slot of lines and tangent arcs, closed, every edge named after its step" {
    var b: Builder = .init(testing.allocator, 100);
    defer b.deinit();
    const p = try b.moveTo(.at(0, 0)).lineTo(.at(20, 0)).tangentArcTo(.at(20, 10))
        .lineTo(.at(0, 10)).tangentArcTo(.at(0, 0)).close().path();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const w = try p.wire(arena.allocator(), .none);
    // Close adds nothing: the path is back at its start.
    try testing.expectEqual(@as(usize, 4), w.len());
    try testing.expect(w.isClosed());
    try testing.expect(w.segments[1] == .arc and w.segments[3] == .arc);
    try testing.expectApproxEqAbs(@as(f64, 200 + std.math.pi * 25), w.signedArea(), 1e-9);
    try testing.expectEqual(@as(u64, 102), w.name(1).key);
    try testing.expectEqual(@as(u64, 104), w.name(3).key);
}

test "builder: values by reference follow the expression; the path is kept, not its curves" {
    const Cells = struct {
        w: f64,
        fn lookup(ctx: ?*const anyopaque, id: ExprId) ?f64 {
            const c: *const @This() = @ptrCast(@alignCast(ctx.?));
            return if (@backingInt(id) == 7) c.w else null;
        }
    };
    var cells: Cells = .{ .w = 10 };
    const r: Resolver = .{ .ctx = &cells, .lookup = Cells.lookup };
    const width: Value = .ref(@fromBackingInt(@intCast(7)));
    var b: Builder = .init(testing.allocator, 0);
    defer b.deinit();
    const p = try b.moveTo(.at(0, 0)).lineTo(.{ .x = width, .y = .of(0) })
        .lineTo(.{ .x = width, .y = .of(5) }).lineTo(.at(0, 5)).close()
        .constrain(.{ .horizontal = 1 }).path();
    try testing.expectEqual(@as(usize, 1), p.constraints.len);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectApproxEqAbs(@as(f64, 50), (try p.wire(a, r)).signedArea(), 1e-12);
    cells.w = 30;
    const w2 = try p.wire(a, r);
    try testing.expectApproxEqAbs(@as(f64, 150), w2.signedArea(), 1e-12);
    try testing.expectEqual(@as(u64, 1), w2.name(0).key);
    // Unresolved: refused, not guessed.
    try testing.expectError(error.Unresolved, p.wire(a, .none));
}

test "builder: arcs by centre and through three points, kept whole; errors are sticky" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: Builder = .init(a, 0);
    const p = try b.moveTo(.at(10, 0)).arcCentre(.at(0, 0), .at(-10, 0), .ccw)
        .arcThrough(.at(0, -10), .at(10, 0)).path();
    const w = try p.wire(a, .none);
    try testing.expectEqual(@as(usize, 2), w.len());
    try testing.expect(w.isClosed());
    try testing.expectApproxEqAbs(std.math.pi * 100, w.signedArea(), 1e-9);
    try testing.expectApproxEqAbs(2 * std.math.pi * 10, w.length(), 1e-9);
    // A cw arc by its centre goes the other way round.
    var b2: Builder = .init(a, 0);
    const w2 = try (try b2.moveTo(.at(10, 0)).arcCentre(.at(0, 0), .at(0, 10), .cw).path()).wire(a, .none);
    try testing.expectApproxEqAbs(-1.5 * std.math.pi, w2.segments[0].arc.sweep, 1e-12);
    // A step before moveTo: kept as the error, the rest ignored.
    var b3: Builder = .init(a, 0);
    try testing.expectError(error.NoStart, b3.lineTo(.at(1, 1)).moveTo(.at(0, 0)).path());
    // Three points in a line make no arc.
    var b4: Builder = .init(a, 0);
    try testing.expectError(error.Degenerate, (try b4.moveTo(.at(0, 0)).arcThrough(.at(1, 0), .at(2, 0)).path()).wire(a, .none));
}

//! Sketch blocks: a parametric sketch written as a program (Mnemopyx,
//! 2026-12-10: block-based construction, the human-friendly way to make
//! geometry). Each call records a step and returns a lazy reference to
//! what it makes, typed by kind, so no statement needs a `try`; `try
//! b.end()` makes the sketch from the steps, solves it, and reports the
//! first failure with the step and, when given (`b.at(@src())`), the source
//! line that recorded it.
//!
//! Every number is a native expression (zliveval (`zparades.zliveval`), Mnemopyx
//! 2026-12-11: no formula strings) built with the block's expression
//! builder `b.ex`: parameters are named representations, `p.value()` reads
//! one when evaluated, `p.assign(e)` gives one a value, and the builder's
//! operations (`e.div`, `e.sqrt` …) combine them. A parameter no assignment
//! gives a value is an input, set with `b.set`:
//!
//!     var b: Block = .init(gpa);          // in place: parameters point at b.ex
//!     defer b.deinit();
//!     const e = &b.ex;
//!     const w = e.length("w");          // typed: the block is strict
//!     const h = e.length("h");
//!     b.set(w, 60);
//!     h.assign(e.div(w.value(), 2));
//!     const plate = b.rectangle(.origin, w.value(), h.value());
//!     _ = b.circle(.xy(e.div(w.value(), 2), e.div(h.value(), 2)), e.div(h.value(), 4));
//!     const lever = b.line(plate.corner(.top_right), h.value(), e.deg(30));
//!     _ = b.circle(lever.end(), e.div(h.value(), 6));
//!     try b.end();                         // error.Failed: b.failure() says where
//!
//! Changing inputs is a block too (Mnemopyx, 2026-12-10): after `end`,
//! `set` records a change and nothing else. Whatever reads the sketch
//! (`physical`, `where`, `value`, `sync`) first applies the changes recorded
//! since, together: the expressions recomputed (only the instructions that
//! depend on a changed input: `zliveval.Program`), every dimension given
//! its new value, the sketch solved once. A change the sketch cannot take is
//! undone as a whole (`rejected` says why) and the sketch stays as it was.
//! So a display that draws from the block never solves by hand:
//!
//!     b.set(w, 80);
//!     b.set(a, -20);
//!     const segs = try b.physical(arena);  // solved for both, once
//!
//! Each step adds its geometry with the constraints that make it what it
//! says (a rectangle's corners joined, its sides level and upright, its
//! width and height driven), placed first where its expressions put it, so
//! the solver starts from the answer. The sketch underneath (`b.sketch`) is
//! an ordinary `Sketch`; its dimensions hold plain values here (the
//! sketch's own text expressions remain for Graven's existing sketches).

const std = @import("std");
const topo = @import("zparades");
const root = @import("root.zig");
const geom = @import("geom.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Point = geom.Point;

pub const zliveval = topo.zliveval;
pub const Expr = zliveval.Expr;
pub const Param = zliveval.Param;

/// A step's place in its block's program.
pub const StepId = enum(u32) { _ };

/// A point a step refers to: the sketch's origin, a place given by two
/// expressions (from the origin), or a point of what an earlier step made.
pub const Pt = union(enum) {
    origin,
    place: [2]Expr,
    of: struct { step: StepId, role: Role },

    pub fn xy(x: Expr, y: Expr) Pt {
        return .{ .place = .{ x, y } };
    }
};

/// The named points of what steps make.
pub const Role = enum { start, end, centre, bottom_left, bottom_right, top_right, top_left };

/// A rectangle, upright, by its bottom-left corner, width and height.
pub const Rect = struct {
    step: StepId,
    pub fn corner(r: Rect, which: enum { bottom_left, bottom_right, top_right, top_left }) Pt {
        return .{ .of = .{ .step = r.step, .role = switch (which) {
            inline else => |w| @field(Role, @tagName(w)),
        } } };
    }
};

/// A straight segment from a point, by its length and its angle (degrees,
/// counter-clockwise from the horizontal).
pub const Line = struct {
    step: StepId,
    pub fn start(l: Line) Pt {
        return .{ .of = .{ .step = l.step, .role = .start } };
    }
    pub fn end(l: Line) Pt {
        return .{ .of = .{ .step = l.step, .role = .end } };
    }
};

/// A circle by its centre and radius.
pub const Circle = struct {
    step: StepId,
    pub fn centre(c: Circle) Pt {
        return .{ .of = .{ .step = c.step, .role = .centre } };
    }
};

/// One recorded step: plain data (expressions as nodes of `ex`, points by
/// step).
pub const Step = union(enum) {
    rectangle: struct { corner: Pt, width: Expr, height: Expr },
    line: struct { from: Pt, length: Expr, angle: Expr },
    circle: struct { centre: Pt, radius: Expr },
};

/// Why a block failed: the step (none: the parameters), where it was
/// recorded, and the error.
pub const Failure = struct {
    step: ?StepId,
    src: ?std.builtin.SourceLocation,
    err: anyerror,

    pub fn format(f: Failure, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (f.step) |s| try w.print("step {d}", .{@intFromEnum(s)}) else try w.writeAll("parameters");
        if (f.src) |s| try w.print(" at {s}:{d}", .{ s.file, s.line });
        try w.print(": {s}", .{@errorName(f.err)});
    }
};

/// A value a dimension can take: a number; an error value is the change's
/// (or the step's) failure.
fn number(v: zliveval.Value) !f64 {
    return switch (v) {
        .err => |e| switch (e) {
            .div0 => error.DivisionByZero,
            .value => error.WrongValue,
            .num => error.NotFinite,
            .ref, .na => error.WrongValue,
        },
        else => v.number() orelse error.TypeMismatch,
    };
}

pub const Block = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    /// The block's expressions: parameters, assignments, every number its
    /// steps take. A block must stay where it was made once a parameter is
    /// named (parameters point at it).
    ex: zliveval.Builder,
    /// The sketch the steps make (empty until `end`).
    sketch: Sketch,
    steps: std.ArrayList(Step) = .empty,
    srcs: std.ArrayList(?std.builtin.SourceLocation) = .empty,
    /// Per step, the geometry it made (filled by `end`).
    made: std.ArrayList([4]GeomId) = .empty,
    /// The driving dimensions and the expressions that give their values.
    dims: std.ArrayList(Dim) = .empty,
    fail: ?Failure = null,
    next_src: ?std.builtin.SourceLocation = null,
    /// Whether the last solve held every constraint.
    solved: bool = false,
    /// Whether `end` has made the sketch (after it, `set` records changes).
    built: bool = false,
    /// The inputs' first values (given before `end`).
    inputs: std.ArrayList(Input) = .empty,
    /// Input changes recorded since the sketch was last solved.
    pending: std.ArrayList(Input) = .empty,
    /// The expressions lowered (at `end`): the values the sketch is solved
    /// for. A change recomputes only what depends on the inputs it changed.
    program: ?zliveval.Program = null,
    /// Why the last change block was undone (null: it was taken).
    rejected: ?anyerror = null,
    /// Counts the solves that changed the sketch: a display redraws when it moves.
    generation: u64 = 0,

    const Input = struct { p: zliveval.ParamId, v: f64 };
    const Dim = struct { id: root.ConstraintId, e: Expr, angle: bool };

    pub fn init(gpa: Allocator) Block {
        var b: Block = .{ .gpa = gpa, .arena = .init(gpa), .ex = .init(gpa), .sketch = undefined };
        // Geometry is strict: types pinned when built (lengths, angles).
        b.ex.policy = .strict;
        b.sketch = Sketch.init(b.arena.allocator()) catch |e| blk: {
            b.fail = .{ .step = null, .src = null, .err = e };
            break :blk undefined;
        };
        return b;
    }

    pub fn deinit(b: *Block) void {
        if (b.program) |*p| p.deinit();
        b.ex.deinit();
        b.arena.deinit();
    }

    fn ar(b: *Block) Allocator {
        return b.arena.allocator();
    }

    /// The first failure, if any.
    pub fn failure(b: *const Block) ?Failure {
        return b.fail;
    }

    /// The next step records this source line (for `failure`).
    pub fn at(b: *Block, src: std.builtin.SourceLocation) *Block {
        b.next_src = src;
        return b;
    }

    fn fails(b: *Block, step: ?StepId, src: ?std.builtin.SourceLocation, e: anyerror) void {
        if (b.fail == null) b.fail = .{ .step = step, .src = src, .err = e };
    }

    /// Gives input `p` value `v`. Before `end`, the value the sketch is
    /// first made with; after it, a change recorded, applied (with the
    /// others recorded since) when the sketch is next read.
    pub fn set(b: *Block, p: Param, v: f64) void {
        const list = if (b.built) &b.pending else &b.inputs;
        for (list.items) |*in| if (in.p == p.id) {
            in.v = v;
            return;
        };
        list.append(b.ar(), .{ .p = p.id, .v = v }) catch |e| b.fails(null, null, e);
    }

    /// Gives every driving dimension its expression's value.
    fn applyValues(b: *Block) !void {
        const p = &b.program.?;
        for (b.dims.items) |d| {
            const x = try number(p.get(d.e) orelse return error.Unassigned);
            try b.sketch.setValue(d.id, if (d.angle) std.math.degreesToRadians(x) else x);
        }
    }

    /// Applies the changes recorded since the last read, and solves again
    /// if any of them changed an input. A change block the sketch cannot
    /// take (an expression out of its domain, a dimension it cannot have, a
    /// sketch that does not solve) is undone whole: `rejected` says why, and
    /// error.Failed is returned.
    pub fn sync(b: *Block) error{Failed}!void {
        if (b.fail != null) return error.Failed;
        if (!b.built or b.pending.items.len == 0) return;
        defer b.pending.clearRetainingCapacity();
        const p = &b.program.?;
        // The inputs' values before the change, to undo it.
        var old: std.ArrayList(f64) = .empty;
        defer old.deinit(b.gpa);
        for (b.pending.items) |c| old.append(b.gpa, p.num(b.ex.paramOf(c.p)) orelse 0) catch |e| return b.failAll(e);
        b.rejected = null;
        const err: ?anyerror = blk: {
            var changed = false;
            for (b.pending.items, old.items) |c, was| {
                if (c.v != was) changed = true;
                p.set(b.ex.paramOf(c.p), c.v) catch |e| break :blk e;
            }
            if (!changed) return;
            // Only what reads the changed inputs runs (it may be nothing:
            // an input a dimension takes as it is).
            p.last_ran = 0;
            if (p.pending()) p.run() catch |e| break :blk e;
            b.applyValues() catch |e| break :blk e;
            const res = b.sketch.solve(b.gpa) catch |e| break :blk e;
            if (!res.solved) break :blk error.NotSolved;
            break :blk null;
        };
        if (err) |e| {
            // Undone whole: the inputs as they were, recomputed, solved again.
            b.rejected = e;
            for (b.pending.items, old.items) |c, v| p.set(b.ex.paramOf(c.p), v) catch {};
            p.run() catch {};
            b.applyValues() catch {};
            _ = b.sketch.solve(b.gpa) catch {};
            b.solved = true;
            return error.Failed;
        }
        b.solved = true;
        b.generation += 1;
    }

    fn failAll(b: *Block, e: anyerror) error{Failed} {
        b.fails(null, null, e);
        return error.Failed;
    }

    /// The sketch's output geometry (see `Sketch.physical`), after applying
    /// any recorded changes; a rejected change leaves it as it was.
    pub fn physical(b: *Block, a: Allocator) Allocator.Error![]geom.Segment {
        b.sync() catch {};
        return b.sketch.physical(a);
    }

    /// A parameter's or an expression's value now (changes recorded since
    /// are applied first); null before `end` or if it has none.
    pub fn value(b: *Block, x: anytype) ?f64 {
        b.sync() catch {};
        const p = b.program orelse return null;
        return switch (@TypeOf(x)) {
            Param => p.num(x),
            Expr => p.num(x),
            else => @compileError("a parameter or an expression"),
        };
    }

    fn record(b: *Block, s: Step) StepId {
        const id: StepId = @enumFromInt(b.steps.items.len);
        const src = b.next_src;
        b.next_src = null;
        if (b.fail != null) return id;
        b.steps.append(b.ar(), s) catch |e| return b.failed(id, src, e);
        b.srcs.append(b.ar(), src) catch |e| return b.failed(id, src, e);
        return id;
    }

    fn failed(b: *Block, id: StepId, src: ?std.builtin.SourceLocation, e: anyerror) StepId {
        b.fails(id, src, e);
        return id;
    }

    /// Each takes expressions, parameters or plain numbers.
    pub fn rectangle(b: *Block, corner: Pt, width: anytype, height: anytype) Rect {
        const w = b.ex.expr(width);
        const h = b.ex.expr(height);
        return .{ .step = b.record(.{ .rectangle = .{ .corner = corner, .width = w, .height = h } }) };
    }

    pub fn line(b: *Block, from: Pt, length: anytype, angle_deg: anytype) Line {
        const l = b.ex.expr(length);
        const g = b.ex.expr(angle_deg);
        return .{ .step = b.record(.{ .line = .{ .from = from, .length = l, .angle = g } }) };
    }

    pub fn circle(b: *Block, centre: Pt, radius: anytype) Circle {
        const r = b.ex.expr(radius);
        return .{ .step = b.record(.{ .circle = .{ .centre = centre, .radius = r } }) };
    }

    /// Makes the sketch from the steps and solves it; error.Failed when the
    /// expressions do not evaluate, a step could not be made or the sketch
    /// does not solve (`failure`). After that, ends a change block: applies
    /// the changes recorded since (`sync`).
    pub fn end(b: *Block) error{Failed}!void {
        if (b.fail != null) return error.Failed;
        if (b.built) return b.sync();
        b.built = true;
        if (b.ex.failure()) |e| return b.failAll(e);
        var given: std.ArrayList(struct { Param, f64 }) = .empty;
        defer given.deinit(b.gpa);
        for (b.inputs.items) |in| given.append(b.gpa, .{ b.ex.paramOf(in.p), in.v }) catch |e| return b.failAll(e);
        b.program = b.ex.evaluate(b.gpa, given.items) catch |e| return b.failAll(e);
        for (b.steps.items, 0..) |s, i| {
            const id: StepId = @enumFromInt(i);
            const g = b.make(s) catch |e| {
                b.fails(id, b.srcs.items[i], e);
                return error.Failed;
            };
            b.made.append(b.ar(), g) catch |e| {
                b.fails(id, b.srcs.items[i], e);
                return error.Failed;
            };
        }
        return b.solve();
    }

    fn solve(b: *Block) error{Failed}!void {
        if (b.fail != null) return error.Failed;
        const res = b.sketch.solve(b.gpa) catch |e| {
            b.fails(null, null, e);
            return error.Failed;
        };
        b.solved = res.solved;
        if (!res.solved) return error.Failed;
        b.generation += 1;
    }

    fn eval(b: *Block, e: Expr) !f64 {
        return number(b.program.?.get(e) orelse return error.Unassigned);
    }

    /// Where point `p` is now (after `end`), or null if it names nothing.
    pub fn where(b: *Block, p: Pt) ?Point {
        b.sync() catch {};
        return (b.point(p) catch return null).at;
    }

    /// Where a point is now, and the sketch point it is (null: a free place).
    fn point(b: *Block, p: Pt) !struct { at: Point, ref: ?root.PointRef } {
        return switch (p) {
            .origin => .{ .at = .{ .x = 0, .y = 0 }, .ref = .{ .geom = root.origin } },
            .place => |t| .{ .at = .{ .x = try b.eval(t[0]), .y = try b.eval(t[1]) }, .ref = null },
            .of => |o| blk: {
                const i = @intFromEnum(o.step);
                if (i >= b.made.items.len) return error.LaterStep;
                const g = b.made.items[i];
                const ref: root.PointRef = switch (o.role) {
                    .start => .{ .geom = g[0], .role = .start },
                    .end => .{ .geom = g[0], .role = .end },
                    .centre => .{ .geom = g[0], .role = .centre },
                    // A rectangle's sides: bottom, right, top, left.
                    .bottom_left => .{ .geom = g[0], .role = .start },
                    .bottom_right => .{ .geom = g[1], .role = .start },
                    .top_right => .{ .geom = g[2], .role = .start },
                    .top_left => .{ .geom = g[3], .role = .start },
                };
                break :blk .{ .at = try b.sketch.point(ref), .ref = ref };
            },
        };
    }

    /// Holds sketch point `q` at `p`: joined to the point it names, or at
    /// its place from the origin.
    fn hold(b: *Block, q: root.PointRef, p: Pt) !void {
        const s = &b.sketch;
        const a = b.ar();
        switch (p) {
            .place => |t| {
                try b.dim(.{ .distance_x = .{ .a = .{ .geom = root.origin }, .b = q, .value = 0 } }, t[0], false);
                try b.dim(.{ .distance_y = .{ .a = .{ .geom = root.origin }, .b = q, .value = 0 } }, t[1], false);
            },
            else => _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ q, (try b.point(p)).ref.? } } }),
        }
    }

    /// A driving dimension whose value is expression `e` (degrees when an
    /// angle), given that value now.
    fn dim(b: *Block, kind: @FieldType(root.Constraint, "kind"), e: Expr, angle: bool) !void {
        const id = try b.sketch.addConstraint(b.ar(), .{ .kind = kind });
        try b.dims.append(b.ar(), .{ .id = id, .e = e, .angle = angle });
        const x = try b.eval(e);
        try b.sketch.setValue(id, if (angle) std.math.degreesToRadians(x) else x);
    }

    /// The types a step's expressions must have: lengths, and an angle for
    /// a line's direction (a structural mismatch fails the step).
    fn check(b: *Block, step: Step) !void {
        const T = zliveval.Type;
        const want = struct {
            fn pt(bb: *Block, p: Pt) !void {
                if (p == .place) for (p.place) |e| try one(bb, e, .len);
            }
            fn one(bb: *Block, e: Expr, t: T) !void {
                if (bb.ex.typeOf(e) != t) return error.TypeMismatch;
            }
        };
        switch (step) {
            .rectangle => |r| {
                try want.pt(b, r.corner);
                try want.one(b, r.width, .len);
                try want.one(b, r.height, .len);
            },
            .line => |l| {
                try want.pt(b, l.from);
                try want.one(b, l.length, .len);
                try want.one(b, l.angle, .ang);
            },
            .circle => |c| {
                try want.pt(b, c.centre);
                try want.one(b, c.radius, .len);
            },
        }
    }

    fn make(b: *Block, step: Step) ![4]GeomId {
        try b.check(step);
        const s = &b.sketch;
        const a = b.ar();
        const none: GeomId = root.origin;
        switch (step) {
            .rectangle => |r| {
                const p0 = (try b.point(r.corner)).at;
                const w = try b.eval(r.width);
                const h = try b.eval(r.height);
                const c = [4]Point{ p0, .{ .x = p0.x + w, .y = p0.y }, .{ .x = p0.x + w, .y = p0.y + h }, .{ .x = p0.x, .y = p0.y + h } };
                var sides: [4]GeomId = undefined;
                for (&sides, 0..) |*g, i| g.* = try s.addSegment(a, c[i], c[(i + 1) % 4], false);
                for (0..4) |i| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = sides[i], .role = .end }, .{ .geom = sides[(i + 1) % 4], .role = .start } } } });
                _ = try s.addConstraint(a, .{ .kind = .{ .horizontal = .{ .geom = sides[0] } } });
                _ = try s.addConstraint(a, .{ .kind = .{ .horizontal = .{ .geom = sides[2] } } });
                _ = try s.addConstraint(a, .{ .kind = .{ .vertical = .{ .geom = sides[1] } } });
                _ = try s.addConstraint(a, .{ .kind = .{ .vertical = .{ .geom = sides[3] } } });
                try b.hold(.{ .geom = sides[0], .role = .start }, r.corner);
                try b.dim(.{ .distance_x = .{ .a = .{ .geom = sides[0], .role = .start }, .b = .{ .geom = sides[0], .role = .end }, .value = w } }, r.width, false);
                try b.dim(.{ .distance_y = .{ .a = .{ .geom = sides[1], .role = .start }, .b = .{ .geom = sides[1], .role = .end }, .value = h } }, r.height, false);
                return sides;
            },
            .line => |l| {
                const p0 = (try b.point(l.from)).at;
                const len = try b.eval(l.length);
                const ang = std.math.degreesToRadians(try b.eval(l.angle));
                const p1: Point = .{ .x = p0.x + len * @cos(ang), .y = p0.y + len * @sin(ang) };
                const g = try s.addSegment(a, p0, p1, false);
                try b.hold(.{ .geom = g, .role = .start }, l.from);
                try b.dim(.{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = len } }, l.length, false);
                try b.dim(.{ .angle = .{ .a = root.h_axis, .b = g, .value = ang } }, l.angle, true);
                return .{ g, none, none, none };
            },
            .circle => |cs| {
                const c = (try b.point(cs.centre)).at;
                const r = try b.eval(cs.radius);
                const g = try s.addCircle(a, c, r, false);
                try b.hold(.{ .geom = g, .role = .centre }, cs.centre);
                try b.dim(.{ .radius = .{ .g = g, .value = r } }, cs.radius, false);
                return .{ g, none, none, none };
            },
        }
    }
};

test "block: a plate, a hole and a lever, driven by parameters" {
    const ga = std.testing.allocator;
    var b: Block = .init(ga);
    defer b.deinit();
    const e = &b.ex;
    const w = e.length("w");
    const a = e.angle("a");
    const h = e.length("h");
    b.set(w, 60);
    b.set(a, 30);
    h.assign(e.div(w.value(), 2));
    const plate = b.rectangle(.origin, w, h);
    const hole = b.circle(.xy(e.div(w.value(), 2), e.div(h.value(), 2)), e.div(h.value(), 4));
    const lever = b.line(plate.corner(.top_right), h, a);
    _ = b.circle(lever.end(), e.div(h.value(), 6));
    try b.end();
    var tip = b.where(lever.end()).?;
    try std.testing.expectApproxEqAbs(60 + 30 * @cos(std.math.pi / 6.0), tip.x, 1e-9);
    try std.testing.expectApproxEqAbs(30 + 30 * @sin(std.math.pi / 6.0), tip.y, 1e-9);
    // A change block: nothing moves until the sketch is read.
    const gen = b.generation;
    b.set(w, 100);
    b.set(a, -20);
    try std.testing.expectEqual(gen, b.generation);
    tip = b.where(lever.end()).?;
    try std.testing.expectEqual(gen + 1, b.generation);
    try std.testing.expectApproxEqAbs(100 + 50 * @cos(std.math.degreesToRadians(-20.0)), tip.x, 1e-9);
    try std.testing.expectApproxEqAbs(50 + 50 * @sin(std.math.degreesToRadians(-20.0)), tip.y, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 50), b.value(h).?, 1e-12);
    const c = b.where(hole.centre()).?;
    try std.testing.expectApproxEqAbs(@as(f64, 50), c.x, 1e-9);
    var arena: std.heap.ArenaAllocator = .init(ga);
    defer arena.deinit();
    try std.testing.expectEqual(@as(usize, 0), (try b.sketch.analyse(ga, arena.allocator())).dof);
    // Setting what it already is solves nothing; a change it cannot take
    // (a negative width) is undone whole.
    b.set(w, 100);
    _ = b.where(lever.end());
    try std.testing.expectEqual(gen + 1, b.generation);
    b.set(w, -70);
    b.set(a, 10);
    try std.testing.expectError(error.Failed, b.end());
    try std.testing.expectEqual(error.Negative, b.rejected.?);
    try std.testing.expectApproxEqAbs(@as(f64, 100), b.value(w).?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 50), b.where(hole.centre()).?.x, 1e-9);
    tip = b.where(lever.end()).?;
    try std.testing.expectApproxEqAbs(50 + 50 * @sin(std.math.degreesToRadians(-20.0)), tip.y, 1e-9);
    // The angle alone: no expression reads it (nothing recomputed), its
    // dimension still takes it.
    b.set(a, 0);
    tip = b.where(lever.end()).?;
    try std.testing.expectEqual(@as(usize, 0), b.program.?.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 50), tip.y, 1e-9);
}

test "block: a failure names its step and line" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const e = &b.ex;
    const w = e.length("w");
    b.set(w, 60);
    _ = b.rectangle(.origin, w, e.div(w.value(), 2));
    _ = b.at(@src()).circle(.xy(w.value(), e.len(0)), e.neg(w.value()));
    try std.testing.expectError(error.Failed, b.end());
    const f = b.failure().?;
    try std.testing.expectEqual(@as(u32, 1), @intFromEnum(f.step.?));
    try std.testing.expect(f.src != null);
    try std.testing.expectEqual(error.Negative, f.err);
}

test "block: an input never given fails the parameters" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const r = b.ex.length("r");
    _ = b.circle(.origin, r);
    try std.testing.expectError(error.Failed, b.end());
    try std.testing.expectEqual(@as(?StepId, null), b.failure().?.step);
    try std.testing.expectEqual(error.Unassigned, b.failure().?.err);
}

test "block: a length where an angle is needed fails its step" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const e = &b.ex;
    const w = e.length("w");
    b.set(w, 60);
    _ = b.line(.origin, w, e.deg(30));
    _ = b.at(@src()).line(.origin, w, w);
    try std.testing.expectError(error.Failed, b.end());
    try std.testing.expectEqual(@as(u32, 1), @intFromEnum(b.failure().?.step.?));
    try std.testing.expectEqual(error.TypeMismatch, b.failure().?.err);
}

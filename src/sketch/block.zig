//! Sketch blocks: a parametric sketch written as a program (Mnemopyx,
//! 2026-12-10: block-based construction, the human-friendly way to make
//! geometry). Each call records a step and returns a lazy reference to
//! what it makes, typed by kind, so no statement needs a `try`; `try
//! b.end()` makes the sketch from the steps, solves it, and reports the
//! first failure with the step and, when given (`b.at(@src())`), the source
//! line that recorded it.
//!
//! Numbers are lengths (`Length`, mm) and angles (`Angle`, degrees): plain
//! ones (`.{ .mm = 5 }`, `.{ .deg = 30 }`), inputs, named and set with
//! `b.set`, and ones worked out from others by a Zig function
//! (`b.lengthOf`, `b.angleOf`; Mnemopyx, 2026-12-23), which is given mm and
//! degrees and gives them back. A length where an angle is needed does not
//! compile:
//!
//!     var b: Block = .init(gpa);
//!     defer b.deinit();
//!     const w = b.length("w");
//!     b.set(w, 60);
//!     const h = b.lengthOf(.{w}, half);    // fn half(w: f64) f64 { return w / 2; }
//!     const plate = b.rectangle(.origin, w, h);
//!     _ = b.circle(.xy(h, b.lengthOf(.{h}, half)), b.lengthOf(.{h}, quarter));
//!     const lever = b.line(plate.corner(.top_right), h, .{ .deg = 30 });
//!     _ = b.circle(lever.end(), .{ .mm = 5 });
//!     try b.end();                         // error.Failed: b.failure() says where
//!
//! Changing inputs is a block too (Mnemopyx, 2026-12-10): after `end`,
//! `set` records a change and nothing else. Whatever reads the sketch
//! (`physical`, `where`, `value`, `sync`) first applies the changes recorded
//! since, together: the numbers worked out again (only those that depend on
//! a changed input), every dimension given its new value, the sketch solved
//! once. A change the sketch cannot take is
//! undone as a whole (`rejected` says why) and the sketch stays as it was.
//! So a display that draws from the block never solves by hand:
//!
//!     b.set(w, 80);
//!     b.set(a, -20);
//!     const segs = try b.physical(arena);  // solved for both, once
//!
//! Each step adds its geometry with the constraints that make it what it
//! says (a rectangle's corners joined, its sides level and upright, its
//! width and height driven), placed first where its numbers put it, so
//! the solver starts from the answer. The sketch underneath (`b.sketch`) is
//! an ordinary `Sketch`; its dimensions hold plain values here.

const std = @import("std");
const root = @import("root.zig");
const geom = @import("geom.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Point = geom.Point;

/// A number of the block's: an input, or worked out from others.
pub const NumberId = enum(u32) { _ };

/// A length: millimetres, or one of the block's numbers.
pub const Length = union(enum) { mm: f64, of: NumberId };

/// An angle: degrees, or one of the block's numbers.
pub const Angle = union(enum) { deg: f64, of: NumberId };

/// A step's place in its block's program.
pub const StepId = enum(u32) { _ };

/// A point a step refers to: the sketch's origin, a place given by two
/// lengths (from the origin), or a point of what an earlier step made.
pub const Pt = union(enum) {
    origin,
    place: [2]Length,
    of: struct { step: StepId, role: Role },

    pub fn xy(x: Length, y: Length) Pt {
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

/// One recorded step: plain data.
pub const Step = union(enum) {
    rectangle: struct { corner: Pt, width: Length, height: Length },
    line: struct { from: Pt, length: Length, angle: Angle },
    circle: struct { centre: Pt, radius: Length },
};

/// Why a block failed: the step (none: the numbers), where it was
/// recorded, and the error.
pub const Failure = struct {
    step: ?StepId,
    src: ?std.builtin.SourceLocation,
    err: anyerror,

    pub fn format(f: Failure, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (f.step) |s| try w.print("step {d}", .{@backingInt(s)}) else try w.writeAll("numbers");
        if (f.src) |s| try w.print(" at {s}:{d}", .{ s.file, s.line });
        try w.print(": {s}", .{@errorName(f.err)});
    }
};

/// An input, or a function of numbers made before it: so in this order
/// each finds its arguments worked out.
const Number = struct {
    name: []const u8 = "",
    of: ?struct { args: []const NumberId, f: *const fn (args: []const f64) f64 } = null,
    /// Its value now (an input: null until given one).
    now: ?f64 = null,
    /// Changed since what reads it was worked out.
    changed: bool = false,
};

pub const Block = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    numbers: std.ArrayList(Number) = .empty,
    /// The sketch the steps make (empty until `end`).
    sketch: Sketch,
    steps: std.ArrayList(Step) = .empty,
    srcs: std.ArrayList(?std.builtin.SourceLocation) = .empty,
    /// Per step, the geometry it made (filled by `end`).
    made: std.ArrayList([4]GeomId) = .empty,
    /// The driving dimensions and what gives their values.
    dims: std.ArrayList(Dim) = .empty,
    fail: ?Failure = null,
    next_src: ?std.builtin.SourceLocation = null,
    /// Whether the last solve held every constraint.
    solved: bool = false,
    /// Whether `end` has made the sketch (after it, `set` records changes).
    built: bool = false,
    /// Input changes recorded since the sketch was last solved.
    pending: std.ArrayList(Input) = .empty,
    /// Functions the last change ran.
    last_ran: usize = 0,
    /// Why the last change block was undone (null: it was taken).
    rejected: ?anyerror = null,
    /// Counts the solves that changed the sketch: a display redraws when it moves.
    generation: u64 = 0,

    const Input = struct { n: NumberId, v: f64 };
    const Dim = struct { id: root.ConstraintId, n: union(enum) { length: Length, angle: Angle } };

    pub fn init(gpa: Allocator) Block {
        var b: Block = .{ .gpa = gpa, .arena = .init(gpa), .sketch = undefined };
        b.sketch = Sketch.init(b.arena.allocator()) catch |e| blk: {
            b.fail = .{ .step = null, .src = null, .err = e };
            break :blk undefined;
        };
        return b;
    }

    pub fn deinit(b: *Block) void {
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

    /// A length named `name`, given its value with `set`.
    pub fn length(b: *Block, name: []const u8) Length {
        return .{ .of = b.number(.{ .name = name }) };
    }

    /// An angle named `name`, given its value with `set`.
    pub fn angle(b: *Block, name: []const u8) Angle {
        return .{ .of = b.number(.{ .name = name }) };
    }

    /// The length `f` works out from `args`, a tuple of lengths and angles
    /// (`f` takes and gives `f64`s: mm and degrees). It runs again when one
    /// of them changes, so it must depend on nothing else.
    pub fn lengthOf(b: *Block, args: anytype, comptime f: anytype) Length {
        return .{ .of = b.function(args, f) };
    }

    /// The angle `f` works out from `args`: see `lengthOf`.
    pub fn angleOf(b: *Block, args: anytype, comptime f: anytype) Angle {
        return .{ .of = b.function(args, f) };
    }

    fn function(b: *Block, args: anytype, comptime f: anytype) NumberId {
        const n = args.len;
        const Call = struct {
            fn call(xs: []const f64) f64 {
                var t: @Tuple(&@as([n]type, @splat(f64))) = undefined;
                inline for (0..n) |i| t[i] = xs[i];
                return @call(.auto, f, t);
            }
        };
        const ids = b.ar().alloc(NumberId, n) catch |e| {
            b.fails(null, null, e);
            return @fromBackingInt(@intCast(0));
        };
        inline for (0..n) |i| ids[i] = switch (args[i]) {
            .of => |id| id,
            inline else => |x| b.number(.{ .now = x }),
        };
        return b.number(.{ .of = .{ .args = ids, .f = Call.call } });
    }

    fn number(b: *Block, n: Number) NumberId {
        const id: NumberId = @fromBackingInt(@intCast(b.numbers.items.len));
        b.numbers.append(b.ar(), n) catch |e| b.fails(null, null, e);
        return id;
    }

    /// Gives input `n` (a length or an angle) value `v`, in mm or degrees.
    /// Before `end`, the value the sketch is first made with; after it, a
    /// change recorded, applied (with the others recorded since) when the
    /// sketch is next read.
    pub fn set(b: *Block, n: anytype, v: f64) void {
        if (b.fail != null) return;
        const id = switch (n) {
            .of => |id| id,
            else => return b.fails(null, null, error.NotAnInput),
        };
        const x = &b.numbers.items[@backingInt(id)];
        if (x.of != null) return b.fails(null, null, error.NotAnInput);
        if (!b.built) {
            x.now = v;
            return;
        }
        for (b.pending.items) |*in| if (in.n == id) {
            in.v = v;
            return;
        };
        b.pending.append(b.ar(), .{ .n = id, .v = v }) catch |e| b.fails(null, null, e);
    }

    /// Works out the numbers with no value yet, or that read a changed one.
    fn work(b: *Block) !void {
        b.last_ran = 0;
        defer for (b.numbers.items) |*x| {
            x.changed = false;
        };
        var args: std.ArrayList(f64) = .empty;
        defer args.deinit(b.gpa);
        for (b.numbers.items) |*x| {
            const of = x.of orelse {
                if (!std.math.isFinite(x.now orelse return error.Unassigned)) return error.NotFinite;
                continue;
            };
            var stale = x.now == null;
            args.clearRetainingCapacity();
            for (of.args) |id| {
                const y = b.numbers.items[@backingInt(id)];
                stale = stale or y.changed;
                try args.append(b.gpa, y.now.?);
            }
            if (!stale) continue;
            const v = of.f(args.items);
            b.last_ran += 1;
            if (!std.math.isFinite(v)) return error.NotFinite;
            x.changed = v != x.now;
            x.now = v;
        }
    }

    /// Gives every driving dimension its value.
    fn applyValues(b: *Block) !void {
        for (b.dims.items) |d| try b.sketch.setValue(d.id, switch (d.n) {
            .length => |x| try b.eval(x),
            .angle => |x| std.math.degreesToRadians(try b.eval(x)),
        });
    }

    /// Applies the changes recorded since the last read, and solves again
    /// if any of them changed an input. A change block the sketch cannot
    /// take (a function that gives no number, a dimension it cannot have, a
    /// sketch that does not solve) is undone whole: `rejected` says why, and
    /// error.Failed is returned.
    pub fn sync(b: *Block) error{Failed}!void {
        if (b.fail != null) return error.Failed;
        if (!b.built or b.pending.items.len == 0) return;
        defer b.pending.clearRetainingCapacity();
        // Every number before the change, to undo it.
        const old = b.gpa.alloc(?f64, b.numbers.items.len) catch |e| return b.failAll(e);
        defer b.gpa.free(old);
        for (b.numbers.items, old) |x, *o| o.* = x.now;
        b.rejected = null;
        const err: ?anyerror = blk: {
            var changed = false;
            for (b.pending.items) |c| {
                const x = &b.numbers.items[@backingInt(c.n)];
                x.changed = c.v != x.now;
                x.now = c.v;
                changed = changed or x.changed;
            }
            if (!changed) return;
            b.work() catch |e| break :blk e;
            b.applyValues() catch |e| break :blk e;
            const res = b.sketch.solve(b.gpa) catch |e| break :blk e;
            if (!res.solved) break :blk error.NotSolved;
            break :blk null;
        };
        if (err) |e| {
            // Undone whole, and solved again.
            b.rejected = e;
            for (b.numbers.items, old) |*x, o| x.now = o;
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

    /// A length's or an angle's value now, in mm or degrees (changes
    /// recorded since are applied first); null if it has none yet.
    pub fn value(b: *Block, x: anytype) ?f64 {
        b.sync() catch {};
        return b.eval(x) catch null;
    }

    fn record(b: *Block, s: Step) StepId {
        const id: StepId = @fromBackingInt(@intCast(b.steps.items.len));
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

    pub fn rectangle(b: *Block, corner: Pt, width: Length, height: Length) Rect {
        return .{ .step = b.record(.{ .rectangle = .{ .corner = corner, .width = width, .height = height } }) };
    }

    pub fn line(b: *Block, from: Pt, long: Length, direction: Angle) Line {
        return .{ .step = b.record(.{ .line = .{ .from = from, .length = long, .angle = direction } }) };
    }

    pub fn circle(b: *Block, centre: Pt, radius: Length) Circle {
        return .{ .step = b.record(.{ .circle = .{ .centre = centre, .radius = radius } }) };
    }

    /// Makes the sketch from the steps and solves it; error.Failed when a
    /// number has no value, a step could not be made or the sketch does not
    /// solve (`failure`). After that, ends a change block: applies
    /// the changes recorded since (`sync`).
    pub fn end(b: *Block) error{Failed}!void {
        if (b.fail != null) return error.Failed;
        if (b.built) return b.sync();
        b.built = true;
        b.work() catch |e| return b.failAll(e);
        for (b.steps.items, 0..) |s, i| {
            const id: StepId = @fromBackingInt(@intCast(i));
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

    /// A length in mm, an angle in degrees.
    fn eval(b: *const Block, x: anytype) !f64 {
        return switch (x) {
            .of => |id| b.numbers.items[@backingInt(id)].now orelse error.Unassigned,
            inline else => |v| if (std.math.isFinite(v)) v else error.NotFinite,
        };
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
                const i = @backingInt(o.step);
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
                try b.dim(.{ .distance_x = .{ .a = .{ .geom = root.origin }, .b = q, .value = 0 } }, .{ .length = t[0] });
                try b.dim(.{ .distance_y = .{ .a = .{ .geom = root.origin }, .b = q, .value = 0 } }, .{ .length = t[1] });
            },
            else => _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ q, (try b.point(p)).ref.? } } }),
        }
    }

    /// A driving dimension whose value is `n`, given that value now.
    fn dim(b: *Block, kind: @FieldType(root.Constraint, "kind"), n: @FieldType(Dim, "n")) !void {
        const id = try b.sketch.addConstraint(b.ar(), .{ .kind = kind });
        try b.dims.append(b.ar(), .{ .id = id, .n = n });
        try b.sketch.setValue(id, switch (n) {
            .length => |x| try b.eval(x),
            .angle => |x| std.math.degreesToRadians(try b.eval(x)),
        });
    }

    fn make(b: *Block, step: Step) ![4]GeomId {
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
                try b.dim(.{ .distance_x = .{ .a = .{ .geom = sides[0], .role = .start }, .b = .{ .geom = sides[0], .role = .end }, .value = w } }, .{ .length = r.width });
                try b.dim(.{ .distance_y = .{ .a = .{ .geom = sides[1], .role = .start }, .b = .{ .geom = sides[1], .role = .end }, .value = h } }, .{ .length = r.height });
                return sides;
            },
            .line => |l| {
                const p0 = (try b.point(l.from)).at;
                const len = try b.eval(l.length);
                const ang = std.math.degreesToRadians(try b.eval(l.angle));
                const p1: Point = .{ .x = p0.x + len * @cos(ang), .y = p0.y + len * @sin(ang) };
                const g = try s.addSegment(a, p0, p1, false);
                try b.hold(.{ .geom = g, .role = .start }, l.from);
                try b.dim(.{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = len } }, .{ .length = l.length });
                try b.dim(.{ .angle = .{ .a = root.h_axis, .b = g, .value = ang } }, .{ .angle = l.angle });
                return .{ g, none, none, none };
            },
            .circle => |cs| {
                const c = (try b.point(cs.centre)).at;
                const r = try b.eval(cs.radius);
                const g = try s.addCircle(a, c, r, false);
                try b.hold(.{ .geom = g, .role = .centre }, cs.centre);
                try b.dim(.{ .radius = .{ .g = g, .value = r } }, .{ .length = cs.radius });
                return .{ g, none, none, none };
            },
        }
    }
};

test "block: a plate, a hole and a lever, driven by parameters" {
    const ga = std.testing.allocator;
    var b: Block = .init(ga);
    defer b.deinit();
    const w = b.length("w");
    const a = b.angle("a");
    b.set(w, 60);
    b.set(a, 30);
    const h = b.lengthOf(.{w}, over(2));
    const plate = b.rectangle(.origin, w, h);
    const hole = b.circle(.xy(b.lengthOf(.{w}, over(2)), b.lengthOf(.{h}, over(2))), b.lengthOf(.{h}, over(4)));
    const lever = b.line(plate.corner(.top_right), h, a);
    _ = b.circle(lever.end(), b.lengthOf(.{h}, over(6)));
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
    // The angle alone: no function reads it (none runs), its
    // dimension still takes it.
    b.set(a, 0);
    tip = b.where(lever.end()).?;
    try std.testing.expectEqual(@as(usize, 0), b.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 50), tip.y, 1e-9);
}

test "block: a failure names its step and line" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const w = b.length("w");
    b.set(w, 60);
    _ = b.rectangle(.origin, w, b.lengthOf(.{w}, over(2)));
    _ = b.at(@src()).circle(.xy(w, .{ .mm = 0 }), b.lengthOf(.{w}, over(-1)));
    try std.testing.expectError(error.Failed, b.end());
    const f = b.failure().?;
    try std.testing.expectEqual(@as(u32, 1), @backingInt(f.step.?));
    try std.testing.expect(f.src != null);
    try std.testing.expectEqual(error.Negative, f.err);
}

test "block: an input never given fails the numbers" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const r = b.length("r");
    _ = b.circle(.origin, r);
    try std.testing.expectError(error.Failed, b.end());
    try std.testing.expectEqual(@as(?StepId, null), b.failure().?.step);
    try std.testing.expectEqual(error.Unassigned, b.failure().?.err);
}

test "block: a function of a length and an angle; one that gives no number is undone" {
    var b: Block = .init(std.testing.allocator);
    defer b.deinit();
    const w = b.length("w");
    const a = b.angle("a");
    b.set(w, 60);
    b.set(a, 30);
    const f = struct {
        fn rise(x: f64, deg: f64) f64 {
            return x * @tan(std.math.degreesToRadians(deg));
        }
        fn slope(x: f64, y: f64) f64 {
            return std.math.radiansToDegrees(std.math.atan2(y, x));
        }
        fn root(x: f64) f64 {
            return @sqrt(x - 10);
        }
    };
    const h = b.lengthOf(.{ w, a }, f.rise);
    const l = b.line(.origin, b.lengthOf(.{w}, f.root), b.angleOf(.{ w, h }, f.slope));
    try b.end();
    const p = b.where(l.end()).?;
    try std.testing.expectApproxEqAbs(@sqrt(50.0) * @cos(std.math.pi / 6.0), p.x, 1e-9);
    b.set(w, 5);
    try std.testing.expectError(error.Failed, b.end());
    try std.testing.expectEqual(error.NotFinite, b.rejected.?);
    try std.testing.expectEqual(60, b.value(w).?);
    b.set(w, 26);
    try std.testing.expectApproxEqAbs(4 * @sin(std.math.pi / 6.0), b.where(l.end()).?.y, 1e-9);
    try std.testing.expectEqual(3, b.last_ran);
}

/// Division by `n`.
fn over(comptime n: f64) fn (f64) f64 {
    return struct {
        fn f(x: f64) f64 {
            return x / n;
        }
    }.f;
}

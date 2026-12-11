//! zliveval: live values, live evaluation (named by the owner,
//! 2026-12-11). Native runtime expressions for Zig: no formula strings. A `Builder` constructs an expression graph; nothing is computed
//! while it is built.
//!
//! A parameter is a representation of a named value, not a live one:
//! `b.param("a")` names it (untyped), `b.length("w")`, `b.angle("a")`,
//! `b.number("n")` name it with a type; `a.value()` is the expression "a's
//! value, when evaluated", and `a.assign(e)` records that evaluating gives
//! `a` the value of `e`. Operations are the builder's: `b.add(x, y)`,
//! `b.sqrt(x)`, `b.atan2(y, x)` …, each taking expressions, parameters or
//! plain numbers; `b.len(5)`, `b.deg(30)`, `b.text("3")`, `b.boolean(true)`
//! are typed literals.
//!
//!     var b: Builder = .init(gpa);
//!     defer b.deinit();
//!     const w = b.length("w");                // given when evaluated (an input)
//!     const h = b.length("h");
//!     h.assign(b.div(w.value(), 2));          // a length over a number: a length
//!     var v = try b.evaluate(gpa, &.{.{ w, 60 }});
//!     defer v.deinit();
//!     v.num(h)                                // 30
//!
//! Everything happens at run time: formulas and parameters can be added
//! or edited while a program runs (`p.reassign(e)`, `p.unassign()`, new
//! nodes, new parameters). A `Program` lowers the graph to a flat bytecode
//! (one instruction per operation, one copy per assignment, each writing a
//! slot) and keeps, per slot, the instructions that read it. `lower` again
//! after an edit lowers only what was added or changed. `set` an input and
//! `run`: the instructions reached from what changed are ordered by what
//! they read (a cycle refused) and executed by one labeled-switch loop;
//! everything else keeps the value in its slot. A parameter no assignment
//! gives a value is an input: its value comes with `set` (or `evaluate`),
//! or lowering what reads it fails (`error.Unassigned`).
//!
//! Types (the owner, 2026-12-11). Every node's type is inferred as it is
//! built: number, length, angle, boolean, text, or `any` (not known until a
//! value arrives: an untyped parameter). Two kinds of trouble:
//!
//! - structural: a mismatch no value could fix (a length plus an angle, a
//!   length where an angle is needed). The node's type is `invalid`; a
//!   formula of that type is refused where it is assigned (`reassign`
//!   returns error.TypeMismatch and nothing changes; `assign`, in building
//!   code, keeps it as the builder's failure), like a cycle.
//! - by value: a division by zero, text that is not a number, a square
//!   root of a negative. These are error values carried through the slots
//!   (`#DIV/0!`, `#VALUE!`, `#NUM!`), never failures of a run; whatever
//!   reads one gets it.
//!
//! An operation whose operand types are known when lowered becomes a typed
//! opcode, plain arithmetic with no dispatch inside its handler; one with
//! an operand of type `any` becomes a generic opcode, which dispatches on
//! the values' tags at run time (and coerces: text "3" is 3, true is 1).
//! The builder's policy says which a front end gets: `strict` (geometry:
//! types pinned, `any` refused) or `lenient` (sheets: `any` allowed, a
//! number takes a unit where one is needed, coercions). Angles are degrees
//! (`sin`, `cos`, `tan` take them; `asin`, `acos`, `atan`, `atan2` give
//! them); lengths are the caller's unit.
//!
//! Building never fails: an allocation failure is kept and returned by
//! `evaluate` (and `failure`), so no statement needs a `try`. The graph is
//! plain data (nodes by index, parameters by name), so a program can be
//! saved and replayed as it is. It depends on `std` only: zliveval is
//! to become a library of its own (zparades re-exports it as `zliveval`).

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const NodeId = enum(u32) { _ };
pub const ParamId = enum(u32) { _ };

/// An expression: a node of its builder's graph.
pub const Expr = struct { id: NodeId };

pub const Unary = enum { neg, sqrt, abs, sin, cos, tan, asin, acos, atan, exp, ln, floor, ceil, round, not };
pub const Binary = enum { add, sub, mul, div, pow, min, max, atan2, mod, eq, ne, lt, le, gt, ge, @"and", @"or" };
/// Reductions over a list (a sheet's range): text and booleans in it are
/// skipped (as a spreadsheet does), error values passed on.
pub const Reduce = enum { sum, product, min, max, average, count };

/// A node's type, as inferred when built. `any`: known only from the value
/// (an untyped parameter, or an operation on one); `invalid`: a structural
/// mismatch.
pub const Type = enum(u8) { num, len, ang, bool, text, any, invalid };

/// A value's tag at run time.
pub const Tag = enum(u8) { num, len, ang, bool, text, err };

/// Error values, carried through slots like any other value.
pub const ErrorValue = enum(u8) {
    /// A division (or remainder) by zero, an average of nothing: `#DIV/0!`.
    div0,
    /// An operand of the wrong kind (text that is not a number, a length
    /// plus an angle found at run time): `#VALUE!`.
    value,
    /// A result that is not a finite number (a square root of a negative,
    /// an overflow): `#NUM!`.
    num,

    pub fn label(e: ErrorValue) []const u8 {
        return switch (e) {
            .div0 => "#DIV/0!",
            .value => "#VALUE!",
            .num => "#NUM!",
        };
    }
};

/// A value read out of a program (text borrowed from the program).
pub const Value = union(Tag) {
    num: f64,
    len: f64,
    ang: f64,
    bool: bool,
    text: []const u8,
    err: ErrorValue,

    /// The number it holds (a number, a length or an angle), if any.
    pub fn number(v: Value) ?f64 {
        return switch (v) {
            .num, .len, .ang => |x| x,
            else => null,
        };
    }
};

pub const Node = union(enum) {
    num: f64,
    len: f64,
    ang: f64,
    bool: bool,
    /// A text literal: an index into the builder's texts.
    text: u32,
    /// The parameter's value when evaluated.
    param: ParamId,
    unary: struct { op: Unary, x: NodeId },
    binary: struct { op: Binary, x: NodeId, y: NodeId },
    /// `a` if `c` holds, else `b` (a spreadsheet's IF).
    select: struct { c: NodeId, a: NodeId, b: NodeId },
    /// A reduction over `lists[start..][0..len]`.
    reduce: struct { op: Reduce, start: u32, len: u32 },
};

pub const Error = Allocator.Error || error{
    /// A parameter that is read has no assignment and was given no value.
    Unassigned,
    /// Assignments that read each other round in a circle.
    Cycle,
    /// A parameter assigned twice (in building code), or set when an
    /// assignment gives it its value.
    Reassigned,
    /// A structural type mismatch (see the file's notes).
    TypeMismatch,
};

/// A front end's typing policy.
pub const Policy = enum {
    /// Types pinned when built: `any` refused, units exact (geometry).
    strict,
    /// `any` allowed (generic opcodes), a plain number takes the unit
    /// where one is needed, text and booleans coerced to numbers (sheets).
    lenient,
};

/// A named parameter of a builder: a representation, never a live value.
pub const Param = struct {
    b: *Builder,
    id: ParamId,

    /// The expression "this parameter's value", read when evaluated.
    pub fn value(p: Param) Expr {
        return p.b.node(.{ .param = p.id });
    }

    /// Records that evaluating gives this parameter the value of `e` (an
    /// expression or a number). Building code: a second assignment, one
    /// that would read itself, or one of the wrong type is kept as the
    /// builder's failure.
    pub fn assign(p: Param, e: anytype) void {
        const x = p.b.expr(e);
        if (p.b.assignmentOf(p.id) != null) return p.b.fail(error.Reassigned);
        p.b.assignTo(p.id, x.id) catch |err| p.b.fail(err);
    }

    /// Replaces (or makes) this parameter's assignment, at run time: a
    /// formula edited. error.Cycle if `e` reads it, error.TypeMismatch if
    /// `e`'s type is invalid or not the parameter's; then nothing changed
    /// (the refused formula's nodes are cleared at the next `lower`).
    pub fn reassign(p: Param, e: anytype) Error!void {
        const x = p.b.expr(e);
        if (p.b.err) |err| return err;
        return p.b.assignTo(p.id, x.id);
    }

    /// Drops this parameter's assignment: it becomes an input, keeping the
    /// value it last had.
    pub fn unassign(p: Param) Error!void {
        const i = @intFromEnum(p.id);
        if (i >= p.b.assigned.items.len or p.b.assigned.items[i] == null) return;
        try p.b.edits.append(p.b.gpa, p.id);
        p.b.assigned.items[i] = null;
    }

    pub fn name(p: Param) []const u8 {
        return p.b.names.items[@intFromEnum(p.id)];
    }

    /// The parameter's declared type (`any`: untyped).
    pub fn typ(p: Param) Type {
        const i = @intFromEnum(p.id);
        return if (i < p.b.ptypes.items.len) p.b.ptypes.items[i] else .invalid;
    }
};

pub const Builder = struct {
    gpa: Allocator,
    policy: Policy = .lenient,
    nodes: std.ArrayList(Node) = .empty,
    /// Per node, its type (inferred when built).
    types: std.ArrayList(Type) = .empty,
    /// The operands of reductions.
    lists: std.ArrayList(NodeId) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    /// Per parameter, its declared type.
    ptypes: std.ArrayList(Type) = .empty,
    /// Per parameter, the expression assigned to it (null: an input).
    assigned: std.ArrayList(?NodeId) = .empty,
    /// The parameters whose assignment changed, in order (`Program.lower`
    /// reads on from where it was).
    edits: std.ArrayList(ParamId) = .empty,
    /// Formulas refused by `reassign` (their nodes are garbage).
    refused: std.ArrayList(NodeId) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    err: ?Error = null,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        for (b.names.items) |n| b.gpa.free(n);
        for (b.texts.items) |t| b.gpa.free(t);
        inline for (.{ &b.names, &b.nodes, &b.types, &b.lists, &b.ptypes, &b.assigned, &b.edits, &b.refused, &b.texts }) |l| l.deinit(b.gpa);
    }

    /// The first failure met while building, if any.
    pub fn failure(b: *const Builder) ?Error {
        return b.err;
    }

    fn fail(b: *Builder, e: Error) void {
        if (b.err == null) b.err = e;
    }

    /// The parameter named `name` (the same one each time it is named),
    /// untyped unless named with a type before.
    pub fn param(b: *Builder, name: []const u8) Param {
        return b.typed(name, .any);
    }

    /// The parameter named `name`, of type `t` (naming it again with
    /// another type is a failure).
    pub fn typed(b: *Builder, name: []const u8, t: Type) Param {
        for (b.names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) {
            if (t != .any and b.ptypes.items[i] != t) {
                if (b.ptypes.items[i] == .any) b.ptypes.items[i] = t else b.fail(error.TypeMismatch);
            }
            return .{ .b = b, .id = @enumFromInt(i) };
        };
        const id: ParamId = @enumFromInt(b.names.items.len);
        const copy = b.gpa.dupe(u8, name) catch |e| {
            b.fail(e);
            return .{ .b = b, .id = id };
        };
        b.names.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.ptypes.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.assigned.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.names.appendAssumeCapacity(copy);
        b.ptypes.appendAssumeCapacity(t);
        b.assigned.appendAssumeCapacity(null);
        return .{ .b = b, .id = id };
    }

    fn failParam(b: *Builder, copy: []u8, id: ParamId, e: Error) Param {
        b.gpa.free(copy);
        b.fail(e);
        return .{ .b = b, .id = id };
    }

    pub fn length(b: *Builder, name: []const u8) Param {
        return b.typed(name, .len);
    }
    pub fn angle(b: *Builder, name: []const u8) Param {
        return b.typed(name, .ang);
    }
    pub fn number(b: *Builder, name: []const u8) Param {
        return b.typed(name, .num);
    }

    /// The parameter `id` (as a saved program names it).
    pub fn paramOf(b: *Builder, id: ParamId) Param {
        return .{ .b = b, .id = id };
    }

    /// An expression's type.
    pub fn typeOf(b: *const Builder, e: Expr) Type {
        return b.typeAt(e.id);
    }

    fn typeAt(b: *const Builder, x: NodeId) Type {
        const i = @intFromEnum(x);
        return if (i < b.types.items.len) b.types.items[i] else .invalid;
    }

    fn node(b: *Builder, n: Node) Expr {
        const id: NodeId = @enumFromInt(b.nodes.items.len);
        b.types.ensureUnusedCapacity(b.gpa, 1) catch |e| {
            b.fail(e);
            return .{ .id = id };
        };
        b.nodes.append(b.gpa, n) catch |e| {
            b.fail(e);
            return .{ .id = id };
        };
        b.types.appendAssumeCapacity(b.infer(n));
        return .{ .id = id };
    }

    fn infer(b: *const Builder, n: Node) Type {
        return switch (n) {
            .num => .num,
            .len => .len,
            .ang => .ang,
            .bool => .bool,
            .text => .text,
            .param => |p| blk: {
                const i = @intFromEnum(p);
                const t = if (i < b.ptypes.items.len) b.ptypes.items[i] else .invalid;
                break :blk if (t == .any and b.policy == .strict) .invalid else t;
            },
            .unary => |u| staticRule(b.policy, .{ .unary = u.op }, b.typeAt(u.x), .num),
            .binary => |o| staticRule(b.policy, .{ .binary = o.op }, b.typeAt(o.x), b.typeAt(o.y)),
            .select => |s| staticSelect(b.policy, b.typeAt(s.c), b.typeAt(s.a), b.typeAt(s.b)),
            .reduce => |r| blk: {
                var acc: ReduceAcc = .{};
                for (b.lists.items[r.start..][0..r.len]) |x| acc.add(b.policy, r.op, b.typeAt(x));
                break :blk acc.result(r.op);
            },
        };
    }

    /// An expression from an expression, a parameter, a number or a bool.
    pub fn expr(b: *Builder, x: anytype) Expr {
        const T = @TypeOf(x);
        if (T == Expr) return x;
        if (T == Param) return x.value();
        return switch (@typeInfo(T)) {
            .comptime_int, .int => b.node(.{ .num = @floatFromInt(x) }),
            .comptime_float, .float => b.node(.{ .num = @floatCast(x) }),
            .bool => b.node(.{ .bool = x }),
            else => @compileError("an expression, a parameter or a number, not " ++ @typeName(T)),
        };
    }

    pub fn num(b: *Builder, x: f64) Expr {
        return b.node(.{ .num = x });
    }
    /// A length (the caller's unit).
    pub fn len(b: *Builder, x: f64) Expr {
        return b.node(.{ .len = x });
    }
    /// An angle in degrees.
    pub fn deg(b: *Builder, x: f64) Expr {
        return b.node(.{ .ang = x });
    }
    pub fn boolean(b: *Builder, x: bool) Expr {
        return b.node(.{ .bool = x });
    }
    pub fn text(b: *Builder, s: []const u8) Expr {
        const i: u32 = @intCast(b.texts.items.len);
        const copy = b.gpa.dupe(u8, s) catch |e| {
            b.fail(e);
            return .{ .id = @enumFromInt(b.nodes.items.len) };
        };
        b.texts.append(b.gpa, copy) catch |e| {
            b.gpa.free(copy);
            b.fail(e);
            return .{ .id = @enumFromInt(b.nodes.items.len) };
        };
        return b.node(.{ .text = i });
    }

    fn un(b: *Builder, op: Unary, x: anytype) Expr {
        return b.node(.{ .unary = .{ .op = op, .x = b.expr(x).id } });
    }
    fn bin(b: *Builder, op: Binary, x: anytype, y: anytype) Expr {
        const ex = b.expr(x);
        const ey = b.expr(y);
        return b.node(.{ .binary = .{ .op = op, .x = ex.id, .y = ey.id } });
    }

    pub fn add(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.add, x, y);
    }
    pub fn sub(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.sub, x, y);
    }
    pub fn mul(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.mul, x, y);
    }
    pub fn div(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.div, x, y);
    }
    pub fn pow(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.pow, x, y);
    }
    pub fn min(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.min, x, y);
    }
    pub fn max(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.max, x, y);
    }
    /// The remainder of x / y, with the sign of y.
    pub fn mod(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.mod, x, y);
    }
    /// The angle (degrees) of the direction (x, y).
    pub fn atan2(b: *Builder, y: anytype, x: anytype) Expr {
        return b.bin(.atan2, y, x);
    }
    pub fn neg(b: *Builder, x: anytype) Expr {
        return b.un(.neg, x);
    }
    pub fn sqrt(b: *Builder, x: anytype) Expr {
        return b.un(.sqrt, x);
    }
    pub fn abs(b: *Builder, x: anytype) Expr {
        return b.un(.abs, x);
    }
    pub fn sin(b: *Builder, a: anytype) Expr {
        return b.un(.sin, a);
    }
    pub fn cos(b: *Builder, a: anytype) Expr {
        return b.un(.cos, a);
    }
    pub fn tan(b: *Builder, a: anytype) Expr {
        return b.un(.tan, a);
    }
    pub fn asin(b: *Builder, x: anytype) Expr {
        return b.un(.asin, x);
    }
    pub fn acos(b: *Builder, x: anytype) Expr {
        return b.un(.acos, x);
    }
    pub fn atan(b: *Builder, x: anytype) Expr {
        return b.un(.atan, x);
    }
    pub fn exp(b: *Builder, x: anytype) Expr {
        return b.un(.exp, x);
    }
    pub fn ln(b: *Builder, x: anytype) Expr {
        return b.un(.ln, x);
    }
    pub fn floor(b: *Builder, x: anytype) Expr {
        return b.un(.floor, x);
    }
    pub fn ceil(b: *Builder, x: anytype) Expr {
        return b.un(.ceil, x);
    }
    pub fn round(b: *Builder, x: anytype) Expr {
        return b.un(.round, x);
    }

    // Comparisons and logic: booleans. Text compares with text (case
    // ignored); kinds that differ are unequal (and unordered: `#VALUE!`).
    pub fn eq(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.eq, x, y);
    }
    pub fn ne(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.ne, x, y);
    }
    pub fn lt(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.lt, x, y);
    }
    pub fn le(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.le, x, y);
    }
    pub fn gt(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.gt, x, y);
    }
    pub fn ge(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.ge, x, y);
    }
    pub fn and_(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.@"and", x, y);
    }
    pub fn or_(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.@"or", x, y);
    }
    pub fn not(b: *Builder, x: anytype) Expr {
        return b.un(.not, x);
    }

    /// `a` if `c` holds, else `b` (a spreadsheet's IF).
    pub fn cond(b: *Builder, c: anytype, a: anytype, e: anytype) Expr {
        const xc = b.expr(c);
        const xa = b.expr(a);
        const xb = b.expr(e);
        return b.node(.{ .select = .{ .c = xc.id, .a = xa.id, .b = xb.id } });
    }

    /// A reduction over `items` (a sheet's range, its cells' values).
    pub fn reduce(b: *Builder, op: Reduce, items: []const Expr) Expr {
        const start: u32 = @intCast(b.lists.items.len);
        b.lists.ensureUnusedCapacity(b.gpa, items.len) catch |e| {
            b.fail(e);
            return .{ .id = @enumFromInt(b.nodes.items.len) };
        };
        for (items) |x| b.lists.appendAssumeCapacity(x.id);
        return b.node(.{ .reduce = .{ .op = op, .start = start, .len = @intCast(items.len) } });
    }
    pub fn sum(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.sum, items);
    }
    pub fn product(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.product, items);
    }
    pub fn minOf(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.min, items);
    }
    pub fn maxOf(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.max, items);
    }
    pub fn average(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.average, items);
    }
    pub fn count(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.count, items);
    }

    /// The nodes a node reads (its operands).
    pub fn operandsOf(b: *const Builder, n: NodeId, buf: *[3]NodeId) []const NodeId {
        return switch (b.nodes.items[@intFromEnum(n)]) {
            .unary => |u| blk: {
                buf[0] = u.x;
                break :blk buf[0..1];
            },
            .binary => |o| blk: {
                buf.* = .{ o.x, o.y, o.y };
                break :blk buf[0..2];
            },
            .select => |s| blk: {
                buf.* = .{ s.c, s.a, s.b };
                break :blk buf[0..3];
            },
            .reduce => |r| b.lists.items[r.start..][0..r.len],
            else => buf[0..0],
        };
    }

    /// The assignment to `p`, if there is one.
    pub fn assignmentOf(b: *const Builder, p: ParamId) ?NodeId {
        const i = @intFromEnum(p);
        return if (i < b.assigned.items.len) b.assigned.items[i] else null;
    }

    /// Whether `p` is an input (no assignment gives it its value).
    pub fn isInput(b: *const Builder, p: Param) bool {
        return b.assignmentOf(p.id) == null;
    }

    fn assignTo(b: *Builder, p: ParamId, x: NodeId) Error!void {
        b.check(p, x) catch |e| {
            if (e != error.OutOfMemory) b.refused.append(b.gpa, x) catch {};
            return e;
        };
        try b.edits.append(b.gpa, p);
        b.assigned.items[@intFromEnum(p)] = x;
    }

    fn check(b: *Builder, p: ParamId, x: NodeId) Error!void {
        const want = b.ptypes.items[@intFromEnum(p)];
        const got = b.typeAt(x);
        if (got == .invalid) return error.TypeMismatch;
        if (want != .any and got != .any and got != want and
            !(b.policy == .lenient and got == .num and (want == .len or want == .ang))) return error.TypeMismatch;
        if (try b.reads(x, p)) return error.Cycle;
    }

    /// Whether node `x` reads parameter `p`, directly or through the
    /// assignments of the parameters it reads.
    fn reads(b: *Builder, x: NodeId, p: ParamId) Allocator.Error!bool {
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(b.gpa, b.nodes.items.len);
        defer seen.deinit(b.gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(b.gpa);
        try stack.append(b.gpa, x);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |n| {
            const i = @intFromEnum(n);
            if (seen.isSet(i)) continue;
            seen.set(i);
            switch (b.nodes.items[i]) {
                .param => |q| {
                    if (q == p) return true;
                    if (b.assignmentOf(q)) |y| try stack.append(b.gpa, y);
                },
                else => try stack.appendSlice(b.gpa, b.operandsOf(n, &buf)),
            }
        }
        return false;
    }

    /// Lowers the graph into a new program, gives it `inputs` and runs it
    /// once. The program keeps `a` (`Program.deinit`).
    pub fn evaluate(b: *const Builder, a: Allocator, inputs: []const struct { Param, f64 }) Error!Program {
        if (b.err) |e| return e;
        var p: Program = .init(a);
        errdefer p.deinit();
        for (inputs) |in| {
            if (b.assignmentOf(in[0].id) != null) return error.Reassigned;
            try p.set(in[0], in[1]);
        }
        try p.lower(b);
        try p.runAll();
        return p;
    }
};

// ---------------------------------------------------------------- typing

const OpKind = union(enum) { unary: Unary, binary: Binary };
const Class = enum { arith, compare, logic };

fn classOf(k: OpKind) Class {
    return switch (k) {
        .unary => |u| if (u == .not) .logic else .arith,
        .binary => |o| switch (o) {
            .eq, .ne, .lt, .le, .gt, .ge => .compare,
            .@"and", .@"or" => .logic,
            else => .arith,
        },
    };
}

fn numeric(t: Type) bool {
    return t == .num or t == .len or t == .ang;
}

/// The type of an operation on operands of types `a` and `b` (`b` unused
/// for a unary one), or `invalid`. Exact rules; `loose` (lenient) lets a
/// plain number take a unit where one is needed.
fn rule(op: OpKind, a: Type, b: Type, loose: bool) Type {
    switch (classOf(op)) {
        .logic => {
            const ok = struct {
                fn f(t: Type, l: bool) bool {
                    return t == .bool or (l and numeric(t));
                }
            }.f;
            return if (ok(a, loose) and (op == .unary or ok(b, loose))) .bool else .invalid;
        },
        .compare => {
            const o = op.binary;
            const unit_mix = numeric(a) and numeric(b) and (a == .num or b == .num);
            if (o == .eq or o == .ne) return if (a == b or loose) .bool else .invalid;
            if (a == b and (numeric(a) or a == .text)) return .bool;
            return if (loose and unit_mix) .bool else .invalid;
        },
        .arith => {},
    }
    if (!numeric(a) or (op == .binary and !numeric(b))) return .invalid;
    switch (op) {
        .unary => |u| return switch (u) {
            .neg, .abs, .floor, .ceil, .round => a,
            .sqrt, .exp, .ln => if (a == .num) .num else .invalid,
            .sin, .cos, .tan => if (a == .ang or (loose and a == .num)) .num else .invalid,
            .asin, .acos, .atan => if (a == .num) .ang else .invalid,
            .not => unreachable,
        },
        .binary => |o| switch (o) {
            .add, .sub, .min, .max, .mod => {
                if (a == b) return a;
                if (loose and a == .num) return b;
                if (loose and b == .num) return a;
                return .invalid;
            },
            .mul => {
                if (a == .num) return b;
                if (b == .num) return a;
                return .invalid;
            },
            .div => {
                if (b == .num) return a;
                if (a == b) return .num;
                return .invalid;
            },
            .pow => return if (a == .num and b == .num) .num else .invalid,
            .atan2 => {
                if (a == b and a != .ang) return .ang;
                if (loose and (a == .num or b == .num) and a != .ang and b != .ang) return .ang;
                return .invalid;
            },
            else => unreachable,
        },
    }
}

/// A node's type when built: `invalid` propagates; `any` makes the result
/// `any` (a generic opcode) when lenient, `invalid` when strict; text and
/// booleans in arithmetic are numbers only to a lenient front end, at run
/// time (`any`).
fn staticRule(policy: Policy, op: OpKind, a: Type, b_in: Type) Type {
    const b = if (op == .unary) Type.num else b_in;
    if (a == .invalid or b == .invalid) return .invalid;
    const loose = policy == .lenient;
    if (a == .any or b == .any) return if (loose) .any else .invalid;
    const t = rule(op, a, b, loose);
    if (t == .invalid and loose and classOf(op) == .arith and (!numeric(a) or !numeric(b))) return .any;
    return t;
}

fn staticSelect(policy: Policy, c: Type, a: Type, b: Type) Type {
    if (c == .invalid or a == .invalid or b == .invalid) return .invalid;
    const loose = policy == .lenient;
    if (c != .bool and !(loose and (c == .any or numeric(c)))) return .invalid;
    if (a == .any or b == .any) return if (loose) .any else .invalid;
    if (a == b) return a;
    if (loose and numeric(a) and numeric(b)) {
        if (a == .num) return b;
        if (b == .num) return a;
    }
    // Branches of different kinds: the value says (lenient only).
    return if (loose) .any else .invalid;
}

const ReduceAcc = struct {
    unit: ?Type = null,
    bad: bool = false,
    any: bool = false,

    fn add(r: *ReduceAcc, policy: Policy, op: Reduce, t: Type) void {
        const loose = policy == .lenient;
        switch (t) {
            .invalid => r.bad = true,
            .any => if (loose) {
                r.any = true;
            } else {
                r.bad = true;
            },
            // Skipped by the reduction, as a spreadsheet's range does.
            .text, .bool => if (!loose) {
                r.bad = true;
            },
            .num, .len, .ang => if (op != .count) {
                if (op == .product and t != .num) {
                    r.bad = true;
                } else if (t != .num or !loose) {
                    if (r.unit) |u| {
                        if (u != t) r.bad = true;
                    } else r.unit = t;
                }
            },
        }
    }

    fn result(r: ReduceAcc, op: Reduce) Type {
        if (r.bad) return .invalid;
        if (op == .count) return .num;
        if (r.any) return .any;
        return r.unit orelse .num;
    }
};

// ---------------------------------------------------------------- bytecode

/// One slot's value at run time: a tag, a number (a boolean as 0 or 1),
/// and for text its index in the program's texts, for an error its kind.
pub const Slot = struct { n: f64 = 0, tag: Tag = .num, aux: u32 = 0 };

/// One instruction: `slots[dst] = op(slots[x], slots[y])`; a select reads
/// `x` (the condition), `y`, `z`; a reduction the slots `args[x..][0..y]`.
/// A typed op expects operands tagged `tx`, `ty` and writes `t`.
pub const Inst = struct { op: Op, t: Tag = .num, tx: Tag = .num, ty: Tag = .num, dst: u32, x: u32, y: u32, z: u32 = 0 };

const n_unary = std.meta.fieldNames(Unary).len;
const n_binary = std.meta.fieldNames(Binary).len;
const n_typed = n_unary + n_binary;
const op_copy = 2 * n_typed;
const op_select = op_copy + 1;
const op_reduce = op_select + 1;

/// The bytecode's operations: the typed ones (plain arithmetic: their
/// operands' types known), the generic ones (`g_…`: dispatch on the
/// values' tags), `copy` (an assignment), `select`, the reductions.
pub const Op = blk: {
    const u = std.meta.fieldNames(Unary);
    const bi = std.meta.fieldNames(Binary);
    const r = std.meta.fieldNames(Reduce);
    const total = op_reduce + r.len;
    var names: [total][]const u8 = undefined;
    var values: [total]u8 = undefined;
    for (u, 0..) |f, i| names[i] = f;
    for (bi, 0..) |f, i| names[u.len + i] = f;
    for (u, 0..) |f, i| names[n_typed + i] = "g_" ++ f;
    for (bi, 0..) |f, i| names[n_typed + u.len + i] = "g_" ++ f;
    names[op_copy] = "copy";
    names[op_select] = "select";
    for (r, 0..) |f, i| names[op_reduce + i] = "r_" ++ f;
    for (&values, 0..) |*v, i| v.* = i;
    break :blk @Enum(u8, .exhaustive, &names, &values);
};

/// Whether an opcode is a typed one (no dispatch inside).
pub fn isTyped(op: Op) bool {
    return @intFromEnum(op) < n_typed;
}
/// Whether an opcode is a generic one (dispatch on tags).
pub fn isGeneric(op: Op) bool {
    const k = @intFromEnum(op);
    return k >= n_typed and k < op_copy;
}

fn opFor(k: OpKind, generic_op: bool) Op {
    const base: usize = switch (k) {
        .unary => |u| @intFromEnum(u),
        .binary => |o| n_unary + @as(usize, @intFromEnum(o)),
    };
    return @enumFromInt(base + if (generic_op) n_typed else 0);
}

fn kindOf(comptime k: usize) OpKind {
    const j = k % n_typed;
    return if (j < n_unary) .{ .unary = @enumFromInt(j) } else .{ .binary = @enumFromInt(j - n_unary) };
}

fn tagOf(t: Type) Tag {
    return switch (t) {
        .num => .num,
        .len => .len,
        .ang => .ang,
        .bool => .bool,
        .text => .text,
        .any, .invalid => .err,
    };
}

/// Tags a typed op works on (numbers; booleans as 0 and 1).
fn plain(t: Tag) bool {
    return t == .num or t == .len or t == .ang or t == .bool;
}

/// A builder's graph lowered to bytecode, all at run time (the owner,
/// 2026-12-11: users enter formulas and parameters while it runs).
///
/// Each node and each parameter has a slot; an operation node is an
/// instruction writing its slot, an assignment a `copy` into its
/// parameter's slot, a parameter read the parameter's slot itself. Every
/// slot keeps its value until an instruction that writes it runs again.
/// Per slot, the program keeps the instructions that read it: that is the
/// whole dependency structure, kept up to date as instructions are added,
/// edited or cleared, never recomputed as a whole.
///
/// `lower(b)` lowers what the builder gained or changed since the last
/// call (new nodes, new parameters, edited assignments) and clears what an
/// edit left stale; `set` gives an input a value. Both mark where a change
/// starts. `run` follows the readers from there, orders the instructions
/// it reaches by what they read (a cycle refused) and executes them in one
/// labeled-switch loop (`continue :dispatch`: each operation's handler
/// jumps straight to the next one's). Only those run.
///
/// Quickening: a generic op whose operands turn out plain (numbers,
/// lengths, angles, booleans) rewrites itself in place into the typed op
/// for those tags; a typed op that meets other tags (a cell that became
/// text) rewrites itself back.
///
/// Clearing: an edited or dropped formula's nodes, and a refused one's,
/// are cleared when nothing reads them any more (instructions taken out of
/// the reader lists, so they never run again), unless kept (`keep`); one
/// used again by a later formula is lowered again. When cleared
/// instructions are more than half the code, the code is compacted.
pub const Program = struct {
    gpa: Allocator,
    code: std.ArrayList(Inst) = .empty,
    /// Per instruction, whether it is in use.
    live: std.ArrayList(bool) = .empty,
    slots: std.ArrayList(Slot) = .empty,
    /// Per slot, the instructions reading it.
    readers: std.ArrayList(std.ArrayList(u32)) = .empty,
    /// The operand slots of reductions.
    args: std.ArrayList(u32) = .empty,
    /// Text values (literals copied from the builder, values set).
    texts: std.ArrayList([]const u8) = .empty,
    /// Per node lowered: its slot, its instruction, whether it was
    /// cleared, whether it is kept.
    node_slot: std.ArrayList(u32) = .empty,
    node_inst: std.ArrayList(?u32) = .empty,
    node_dead: std.ArrayList(bool) = .empty,
    pinned: std.ArrayList(bool) = .empty,
    /// Per parameter, its slot, whether it has a value, its copy and the
    /// node it copies.
    param_slot: std.ArrayList(?u32) = .empty,
    known: std.ArrayList(bool) = .empty,
    copy: std.ArrayList(?u32) = .empty,
    copy_src: std.ArrayList(?NodeId) = .empty,
    /// How much of the builder's edit and refusal logs has been lowered.
    edits_seen: usize = 0,
    refused_seen: usize = 0,
    /// Instructions not in use, waiting for compaction.
    dead: usize = 0,
    /// Instructions to run from at the next `run`.
    roots: std.ArrayList(u32) = .empty,
    /// Scratch for `run`: marks per instruction, the order, the walk.
    mark: std.ArrayList(u32) = .empty,
    epoch: u32 = 0,
    order: std.ArrayList(u32) = .empty,
    walk: std.ArrayList(struct { k: u32, i: u32 }) = .empty,
    /// Counters (for measurement and tests): instructions the last run
    /// executed, ops quickened and fallen back, nodes cleared.
    last_ran: usize = 0,
    quickened: usize = 0,
    deopts: usize = 0,
    cleared: usize = 0,

    pub fn init(gpa: Allocator) Program {
        return .{ .gpa = gpa };
    }

    pub fn deinit(p: *Program) void {
        const a = p.gpa;
        for (p.readers.items) |*r| r.deinit(a);
        for (p.texts.items) |t| a.free(t);
        inline for (.{ &p.code, &p.live, &p.slots, &p.readers, &p.args, &p.texts, &p.node_slot, &p.node_inst, &p.node_dead, &p.pinned, &p.param_slot, &p.known, &p.copy, &p.copy_src, &p.roots, &p.mark, &p.order, &p.walk }) |l| l.deinit(a);
    }

    /// Instructions in use.
    pub fn size(p: *const Program) usize {
        return p.code.items.len - p.dead;
    }

    fn newSlot(p: *Program, v: Slot) Allocator.Error!u32 {
        const s: u32 = @intCast(p.slots.items.len);
        try p.readers.ensureUnusedCapacity(p.gpa, 1);
        try p.slots.append(p.gpa, v);
        p.readers.appendAssumeCapacity(.empty);
        return s;
    }

    /// Parameter `i`'s slot, made when first needed.
    fn paramSlot(p: *Program, i: usize) Allocator.Error!u32 {
        while (p.param_slot.items.len <= i) {
            try p.param_slot.append(p.gpa, null);
            try p.known.append(p.gpa, false);
            try p.copy.append(p.gpa, null);
            try p.copy_src.append(p.gpa, null);
        }
        if (p.param_slot.items[i]) |s| return s;
        const s = try p.newSlot(.{});
        p.param_slot.items[i] = s;
        return s;
    }

    /// The slots instruction `in` reads.
    fn operands(p: *const Program, in: Inst, buf: *[3]u32) []const u32 {
        const k = @intFromEnum(in.op);
        if (k >= op_reduce) return p.args.items[in.x..][0..in.y];
        buf.* = .{ in.x, in.y, in.z };
        if (k == op_select) return buf[0..3];
        if (k == op_copy) return buf[0..1];
        return if ((k % n_typed) < n_unary) buf[0..1] else buf[0..2];
    }

    fn addInst(p: *Program, in: Inst) Allocator.Error!u32 {
        const k: u32 = @intCast(p.code.items.len);
        try p.code.append(p.gpa, in);
        try p.live.append(p.gpa, true);
        try p.mark.append(p.gpa, 0);
        var buf: [3]u32 = undefined;
        for (p.operands(in, &buf)) |s| try p.readers.items[s].append(p.gpa, k);
        try p.roots.append(p.gpa, k);
        return k;
    }

    /// Takes instruction `k` out of the reader lists of what it reads.
    fn unhook(p: *Program, k: u32) void {
        var buf: [3]u32 = undefined;
        for (p.operands(p.code.items[k], &buf)) |s| {
            const r = &p.readers.items[s];
            for (r.items, 0..) |x, i| if (x == k) {
                _ = r.swapRemove(i);
                break;
            };
        }
    }

    fn kill(p: *Program, k: u32) void {
        p.unhook(k);
        p.live.items[k] = false;
        p.dead += 1;
    }

    /// Keeps expression `e` computed even if an edit leaves nothing else
    /// reading it (an expression the caller reads, shared with a formula
    /// that is edited).
    pub fn keep(p: *Program, e: Expr) Allocator.Error!void {
        const i = @intFromEnum(e.id);
        while (p.pinned.items.len <= i) try p.pinned.append(p.gpa, false);
        p.pinned.items[i] = true;
    }

    /// Lowers what `b` gained or changed since the last call: new nodes
    /// (each an instruction, typed or generic by its operands' types, or a
    /// slot), then edited assignments (each a copy made, re-pointed or
    /// dropped), then clears what the edits and refusals left stale. What it
    /// adds or edits runs at the next `run`. A node of invalid type lowers
    /// to a `#VALUE!` slot (no formula can be assigned it).
    /// error.Unassigned if a new node reads an input with no value.
    pub fn lower(p: *Program, b: *const Builder) Error!void {
        if (b.err) |e| return e;
        const first = p.node_slot.items.len;
        if (b.names.items.len > 0) _ = try p.paramSlot(b.names.items.len - 1);
        while (p.pinned.items.len < b.nodes.items.len) try p.pinned.append(p.gpa, false);
        for (b.nodes.items[first..], b.types.items[first..], first..) |n, t, i| {
            const s: u32 = if (t == .invalid)
                try p.newSlot(errSlot(.value))
            else switch (n) {
                .num => |x| try p.newSlot(.{ .n = x, .tag = .num }),
                .len => |x| try p.newSlot(.{ .n = x, .tag = .len }),
                .ang => |x| try p.newSlot(.{ .n = x, .tag = .ang }),
                .bool => |x| try p.newSlot(.{ .n = if (x) 1 else 0, .tag = .bool }),
                .text => |ti| blk: {
                    const copy = try p.gpa.dupe(u8, b.texts.items[ti]);
                    p.texts.append(p.gpa, copy) catch |e| {
                        p.gpa.free(copy);
                        return e;
                    };
                    break :blk try p.newSlot(.{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) });
                },
                .param => |q| try p.paramSlot(@intFromEnum(q)),
                else => try p.newSlot(.{}),
            };
            try p.node_slot.append(p.gpa, s);
            try p.node_inst.append(p.gpa, null);
            try p.node_dead.append(p.gpa, false);
            if (t != .invalid) try p.emit(b, @intCast(i));
        }
        var stale: std.ArrayList(NodeId) = .empty;
        defer stale.deinit(p.gpa);
        for (b.edits.items[p.edits_seen..]) |q| {
            const i = @intFromEnum(q);
            const dst = try p.paramSlot(i);
            const src = b.assignmentOf(q);
            if (p.copy_src.items[i]) |old| try stale.append(p.gpa, old);
            if (p.copy.items[i]) |k| {
                if (p.live.items[k]) p.unhook(k);
                if (src) |x| {
                    try p.ensure(b, x);
                    const from = p.node_slot.items[@intFromEnum(x)];
                    p.code.items[k].x = from;
                    try p.readers.items[from].append(p.gpa, k);
                    if (!p.live.items[k]) {
                        p.live.items[k] = true;
                        p.dead -= 1;
                    }
                    try p.roots.append(p.gpa, k);
                } else if (p.live.items[k]) {
                    // Now an input: it keeps the value it last had.
                    p.live.items[k] = false;
                    p.dead += 1;
                    p.known.items[i] = true;
                }
            } else if (src) |x| {
                try p.ensure(b, x);
                const from = p.node_slot.items[@intFromEnum(x)];
                p.copy.items[i] = try p.addInst(.{ .op = .copy, .dst = dst, .x = from, .y = from });
            }
            p.copy_src.items[i] = src;
        }
        p.edits_seen = b.edits.items.len;
        try stale.appendSlice(p.gpa, b.refused.items[p.refused_seen..]);
        p.refused_seen = b.refused.items.len;
        try p.clear(b, stale.items);
        if (p.dead > 16 and 2 * p.dead > p.code.items.len) try p.compact();
        // Every input the new nodes read has a value.
        for (b.nodes.items[first..]) |n| switch (n) {
            .param => |q| {
                const i = @intFromEnum(q);
                if (b.assignmentOf(q) == null and !p.known.items[i]) return error.Unassigned;
            },
            else => {},
        };
    }

    /// The instruction for operation node `n` (its slot made, its
    /// operands lowered): typed when every operand's type is known and
    /// plain, else generic.
    fn emit(p: *Program, b: *const Builder, n: u32) Error!void {
        const t = b.types.items[n];
        const dst = p.node_slot.items[n];
        var buf: [3]NodeId = undefined;
        for (b.operandsOf(@enumFromInt(n), &buf)) |x| try p.ensure(b, x);
        const k: ?u32 = switch (b.nodes.items[n]) {
            .unary => |u| try p.addInst(p.arith(b, .{ .unary = u.op }, t, dst, u.x, u.x)),
            .binary => |o| try p.addInst(p.arith(b, .{ .binary = o.op }, t, dst, o.x, o.y)),
            .select => |s| try p.addInst(.{ .op = .select, .dst = dst, .x = p.slotOf(s.c), .y = p.slotOf(s.a), .z = p.slotOf(s.b) }),
            .reduce => |r| blk: {
                const start: u32 = @intCast(p.args.items.len);
                for (b.lists.items[r.start..][0..r.len]) |x| try p.args.append(p.gpa, p.slotOf(x));
                break :blk try p.addInst(.{ .op = @enumFromInt(op_reduce + @as(usize, @intFromEnum(r.op))), .dst = dst, .x = start, .y = r.len });
            },
            else => null,
        };
        p.node_inst.items[n] = k;
        p.node_dead.items[n] = false;
    }

    fn slotOf(p: *const Program, x: NodeId) u32 {
        return p.node_slot.items[@intFromEnum(x)];
    }

    fn arith(p: *const Program, b: *const Builder, k: OpKind, t: Type, dst: u32, x: NodeId, y: NodeId) Inst {
        const tx = tagOf(b.typeAt(x));
        const ty = tagOf(b.typeAt(y));
        const typed_op = t != .any and plain(tx) and plain(ty);
        return .{ .op = opFor(k, !typed_op), .t = tagOf(t), .tx = tx, .ty = ty, .dst = dst, .x = p.slotOf(x), .y = p.slotOf(y) };
    }

    /// Lowers node `x` again if it was cleared (a formula uses it again).
    fn ensure(p: *Program, b: *const Builder, x: NodeId) Error!void {
        const i = @intFromEnum(x);
        if (!p.node_dead.items[i]) return;
        try p.emit(b, i);
    }

    /// Clears the operation nodes under `from` (formulas an edit replaced,
    /// dropped or refused) that nothing reads any more, highest first, so
    /// a node is cleared before the nodes it reads are looked at.
    fn clear(p: *Program, b: *const Builder, from: []const NodeId) Error!void {
        if (from.len == 0) return;
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(p.gpa, b.nodes.items.len);
        defer seen.deinit(p.gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(p.gpa);
        var under: std.ArrayList(u32) = .empty;
        defer under.deinit(p.gpa);
        try stack.appendSlice(p.gpa, from);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |n| {
            const i = @intFromEnum(n);
            if (seen.isSet(i)) continue;
            seen.set(i);
            if (p.node_inst.items[i] == null or p.node_dead.items[i]) continue;
            try under.append(p.gpa, i);
            try stack.appendSlice(p.gpa, b.operandsOf(n, &buf));
        }
        std.mem.sort(u32, under.items, {}, std.sort.desc(u32));
        for (under.items) |i| {
            if (p.pinned.items[i]) continue;
            if (p.readers.items[p.node_slot.items[i]].items.len != 0) continue;
            p.kill(p.node_inst.items[i].?);
            p.node_dead.items[i] = true;
            p.cleared += 1;
        }
    }

    /// Drops the instructions not in use from the code, renumbering the
    /// rest.
    pub fn compact(p: *Program) Allocator.Error!void {
        const old = p.code.items.len;
        const map = try p.gpa.alloc(u32, old);
        defer p.gpa.free(map);
        var j: u32 = 0;
        for (0..old) |k| {
            if (!p.live.items[k]) {
                map[k] = std.math.maxInt(u32);
                continue;
            }
            map[k] = j;
            p.code.items[j] = p.code.items[k];
            j += 1;
        }
        p.code.shrinkRetainingCapacity(j);
        p.live.shrinkRetainingCapacity(j);
        @memset(p.live.items, true);
        p.mark.shrinkRetainingCapacity(j);
        @memset(p.mark.items, 0);
        p.epoch = 0;
        for (p.readers.items) |r| for (r.items) |*k| {
            k.* = map[k.*];
        };
        for (p.node_inst.items) |*k| if (k.*) |v| {
            k.* = if (map[v] == std.math.maxInt(u32)) null else map[v];
        };
        for (p.copy.items, p.copy_src.items) |*k, *src| if (k.*) |v| {
            if (map[v] == std.math.maxInt(u32)) {
                k.* = null;
                src.* = null;
            } else k.* = map[v];
        };
        var w: usize = 0;
        for (p.roots.items) |k| if (map[k] != std.math.maxInt(u32)) {
            p.roots.items[w] = map[k];
            w += 1;
        };
        p.roots.shrinkRetainingCapacity(w);
        p.dead = 0;
    }

    /// Gives input `param` the number `v`, of the parameter's type (a
    /// plain number if untyped); what reads it runs at the next `run`
    /// (nothing, if it is what it has). error.Reassigned if an assignment
    /// gives it its value.
    pub fn set(p: *Program, param: Param, v: f64) Error!void {
        const t: Tag = switch (param.typ()) {
            .len => .len,
            .ang => .ang,
            else => .num,
        };
        return p.put(param, .{ .n = v, .tag = t });
    }

    /// Gives input `param` value `v` (text copied). error.TypeMismatch if
    /// the parameter is typed and `v` is not of its type.
    pub fn setValue(p: *Program, param: Param, v: Value) Error!void {
        const want = param.typ();
        if (want != .any and want != .invalid and tagOf(want) != std.meta.activeTag(v)) return error.TypeMismatch;
        return switch (v) {
            .num, .len, .ang => |x| p.put(param, .{ .n = x, .tag = std.meta.activeTag(v) }),
            .bool => |x| p.put(param, .{ .n = if (x) 1 else 0, .tag = .bool }),
            .err => |e| p.put(param, errSlot(e)),
            .text => |s| {
                const copy = try p.gpa.dupe(u8, s);
                p.texts.append(p.gpa, copy) catch |e| {
                    p.gpa.free(copy);
                    return e;
                };
                return p.put(param, .{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) });
            },
        };
    }

    fn put(p: *Program, param: Param, v: Slot) Error!void {
        const i = @intFromEnum(param.id);
        const s = try p.paramSlot(i);
        if (p.copy.items[i]) |k| if (p.live.items[k]) return error.Reassigned;
        const old = p.slots.items[s];
        if (p.known.items[i] and old.tag == v.tag and old.n == v.n and old.aux == v.aux and v.tag != .text) return;
        p.slots.items[s] = v;
        p.known.items[i] = true;
        try p.roots.appendSlice(p.gpa, p.readers.items[s].items);
    }

    /// Whether anything waits to run.
    pub fn pending(p: *const Program) bool {
        return p.roots.items.len > 0;
    }

    /// Runs what the changes since the last run reach: the instructions
    /// following from the roots through their readers, ordered by what
    /// they read (depth first: a reader finishes before what it reads, so
    /// the order reversed puts every instruction after its operands). A
    /// value out of its domain is an error value, not a failure; only a
    /// cycle (or no memory) fails a run.
    pub fn run(p: *Program) Error!void {
        defer p.roots.clearRetainingCapacity();
        p.order.clearRetainingCapacity();
        p.walk.clearRetainingCapacity();
        p.epoch +%= 1;
        if (p.epoch == 0 or p.epoch > std.math.maxInt(u32) / 2 - 1) {
            @memset(p.mark.items, 0);
            p.epoch = 1;
        }
        const gray = 2 * p.epoch;
        const black = gray + 1;
        const mark = p.mark.items;
        for (p.roots.items) |root| {
            if (!p.live.items[root] or mark[root] == black) continue;
            if (mark[root] == gray) return error.Cycle;
            mark[root] = gray;
            try p.walk.append(p.gpa, .{ .k = root, .i = 0 });
            while (p.walk.items.len > 0) {
                const top = &p.walk.items[p.walk.items.len - 1];
                const rs = p.readers.items[p.code.items[top.k].dst].items;
                if (top.i < rs.len) {
                    const r = rs[top.i];
                    top.i += 1;
                    if (mark[r] == gray) return error.Cycle;
                    if (mark[r] != black) {
                        mark[r] = gray;
                        try p.walk.append(p.gpa, .{ .k = r, .i = 0 });
                    }
                } else {
                    mark[top.k] = black;
                    try p.order.append(p.gpa, top.k);
                    _ = p.walk.pop();
                }
            }
        }
        std.mem.reverse(u32, p.order.items);
        p.last_ran = p.order.items.len;
        p.exec(p.order.items);
    }

    /// Runs every instruction in use.
    pub fn runAll(p: *Program) Error!void {
        p.roots.clearRetainingCapacity();
        for (p.live.items, 0..) |l, k| if (l) try p.roots.append(p.gpa, @intCast(k));
        return p.run();
    }

    /// The dispatch loop: one handler per operation (`inline else`), each
    /// ending in a jump straight to the next instruction's handler. A typed
    /// handler is arithmetic on the numbers (an error value read is passed
    /// on; other tags than it expects: it falls back to generic, rewriting
    /// itself); a generic one dispatches on the tags (`generic`), and
    /// quickens itself when its operands were plain.
    fn exec(p: *Program, list: []const u32) void {
        if (list.len == 0) return;
        const s = p.slots.items;
        const code = p.code.items;
        const texts = p.texts.items;
        const args = p.args.items;
        var pc: usize = 0;
        var in = code[list[0]];
        dispatch: switch (in.op) {
            inline else => |op| {
                const k = comptime @intFromEnum(op);
                const at = list[pc];
                s[in.dst] = if (comptime k == op_copy)
                    s[in.x]
                else if (comptime k == op_select)
                    select(s[in.x], s[in.y], s[in.z])
                else if (comptime k >= op_reduce)
                    reduceOp(comptime @as(Reduce, @enumFromInt(k - op_reduce)), s, args[in.x..][0..in.y])
                else if (comptime k < n_typed) typed: {
                    const kind = comptime kindOf(k);
                    const x = s[in.x];
                    const y = s[in.y];
                    if (x.tag == in.tx and (kind == .unary or y.tag == in.ty))
                        break :typed finish(compute(kind, x.n, y.n), in.t);
                    if (x.tag == .err) break :typed x;
                    if (kind == .binary and y.tag == .err) break :typed y;
                    // Other tags than it was made for: back to generic.
                    code[at].op = @enumFromInt(k + n_typed);
                    p.deopts += 1;
                    break :typed generic(kind, x, y, texts);
                } else gen: {
                    const kind = comptime kindOf(k);
                    const x = s[in.x];
                    const y = s[in.y];
                    const r = generic(kind, x, y, texts);
                    if (quickable(kind, x.tag, y.tag, r.tag)) {
                        code[at].op = @enumFromInt(k - n_typed);
                        code[at].t = r.tag;
                        code[at].tx = x.tag;
                        code[at].ty = y.tag;
                        p.quickened += 1;
                    }
                    break :gen r;
                };
                pc += 1;
                if (pc == list.len) return;
                in = code[list[pc]];
                continue :dispatch in.op;
            },
        }
    }

    /// A parameter's value (null: none yet).
    pub fn of(p: *const Program, param: Param) ?Value {
        const i = @intFromEnum(param.id);
        if (i >= p.param_slot.items.len) return null;
        return p.read(p.param_slot.items[i] orelse return null);
    }

    /// An expression's value (null: not lowered yet).
    pub fn get(p: *const Program, e: Expr) ?Value {
        const i = @intFromEnum(e.id);
        return if (i < p.node_slot.items.len) p.read(p.node_slot.items[i]) else null;
    }

    /// The number a parameter or an expression holds now (null: none, or
    /// not a number: text, a boolean, an error value).
    pub fn num(p: *const Program, x: anytype) ?f64 {
        const v = switch (@TypeOf(x)) {
            Param => p.of(x),
            Expr => p.get(x),
            else => @compileError("a parameter or an expression"),
        } orelse return null;
        return v.number();
    }

    fn read(p: *const Program, s: u32) Value {
        const v = p.slots.items[s];
        return switch (v.tag) {
            .num => .{ .num = v.n },
            .len => .{ .len = v.n },
            .ang => .{ .ang = v.n },
            .bool => .{ .bool = v.n != 0 },
            .text => .{ .text = p.texts.items[v.aux] },
            .err => .{ .err = @enumFromInt(v.aux) },
        };
    }
};

fn errSlot(e: ErrorValue) Slot {
    return .{ .tag = .err, .aux = @intFromEnum(e) };
}

fn finish(r: Fault!f64, t: Tag) Slot {
    const x = r catch |e| return errSlot(switch (e) {
        error.DivZero => .div0,
        error.Num => .num,
    });
    if (!std.math.isFinite(x)) return errSlot(.num);
    return .{ .n = x, .tag = t };
}

/// Whether a generic op that just gave `r` from operands tagged `x`, `y`
/// can become the typed op for those tags: plain operands, a value (not an
/// error) as result, and for a comparison or logic both of one kind.
fn quickable(comptime k: OpKind, x: Tag, y: Tag, r: Tag) bool {
    if (r == .err or !plain(x)) return false;
    if (k == .unary) return true;
    if (!plain(y)) return false;
    return classOf(k) == .arith or x == y;
}

/// The truth of a value (null: text, not a truth).
fn truth(v: Slot) ?bool {
    return switch (v.tag) {
        .num, .len, .ang, .bool => v.n != 0,
        else => null,
    };
}

/// A generic operation: error values passed on; arithmetic coerces text
/// and booleans to numbers (text that is not one: `#VALUE!`) and takes the
/// result's type by the lenient rules on the values' own tags (no rule:
/// `#VALUE!`); comparisons compare text with text, numbers with numbers of
/// a unit, other kinds as unequal; logic takes numbers as truths.
fn generic(comptime k: OpKind, x: Slot, y_in: Slot, texts: []const []const u8) Slot {
    const y = if (k == .unary) x else y_in;
    if (x.tag == .err) return x;
    if (y.tag == .err) return y;
    switch (comptime classOf(k)) {
        .logic => {
            const a = truth(x) orelse return errSlot(.value);
            const b = truth(y) orelse return errSlot(.value);
            return finish(compute(k, @floatFromInt(@intFromBool(a)), @floatFromInt(@intFromBool(b))), .bool);
        },
        .compare => {
            const o = k.binary;
            const ord: std.math.Order = blk: {
                if (x.tag == .text and y.tag == .text) break :blk std.ascii.orderIgnoreCase(texts[x.aux], texts[y.aux]);
                const same = x.tag == y.tag or (x.tag == .num and plain(y.tag) and y.tag != .bool) or (y.tag == .num and plain(x.tag) and x.tag != .bool);
                if (!same) return switch (o) {
                    .eq => .{ .n = 0, .tag = .bool },
                    .ne => .{ .n = 1, .tag = .bool },
                    else => errSlot(.value),
                };
                break :blk std.math.order(x.n, y.n);
            };
            const r = switch (o) {
                .eq => ord == .eq,
                .ne => ord != .eq,
                .lt => ord == .lt,
                .le => ord != .gt,
                .gt => ord == .gt,
                .ge => ord != .lt,
                else => unreachable,
            };
            return .{ .n = @floatFromInt(@intFromBool(r)), .tag = .bool };
        },
        .arith => {
            const a = coerce(x, texts) orelse return errSlot(.value);
            const b = coerce(y, texts) orelse return errSlot(.value);
            const t = rule(k, @enumFromInt(@intFromEnum(a.tag)), @enumFromInt(@intFromEnum(b.tag)), true);
            if (t == .invalid) return errSlot(.value);
            return finish(compute(k, a.n, b.n), tagOf(t));
        },
    }
}

fn coerce(v: Slot, texts: []const []const u8) ?Slot {
    return switch (v.tag) {
        .num, .len, .ang, .err => v,
        .bool => .{ .n = v.n, .tag = .num },
        .text => .{ .n = std.fmt.parseFloat(f64, std.mem.trim(u8, texts[v.aux], " \t")) catch return null, .tag = .num },
    };
}

fn select(c: Slot, a: Slot, b: Slot) Slot {
    if (c.tag == .err) return c;
    const t = truth(c) orelse return errSlot(.value);
    return if (t) a else b;
}

/// A reduction: numbers, lengths or angles (one unit; a plain number goes
/// with any), text and booleans skipped, the first error value passed on.
fn reduceOp(comptime r: Reduce, s: []const Slot, items: []const u32) Slot {
    var acc: f64 = switch (r) {
        .product => 1,
        .min => std.math.inf(f64),
        .max => -std.math.inf(f64),
        else => 0,
    };
    var unit: ?Tag = null;
    var n: usize = 0;
    for (items) |i| {
        const v = s[i];
        switch (v.tag) {
            .err => return v,
            .text, .bool => continue,
            else => {},
        }
        if (v.tag != .num) {
            if (unit) |u| {
                if (u != v.tag) return errSlot(.value);
            } else unit = v.tag;
        }
        n += 1;
        switch (r) {
            .sum, .average => acc += v.n,
            .product => acc *= v.n,
            .min => acc = @min(acc, v.n),
            .max => acc = @max(acc, v.n),
            .count => {},
        }
    }
    const tag = unit orelse .num;
    return switch (r) {
        .count => .{ .n = @floatFromInt(n), .tag = .num },
        .product => if (unit != null) errSlot(.value) else if (n == 0) .{ .n = 0, .tag = .num } else finish(acc, .num),
        .average => if (n == 0) errSlot(.div0) else finish(acc / @as(f64, @floatFromInt(n)), tag),
        .min, .max => if (n == 0) .{ .n = 0, .tag = tag } else finish(acc, tag),
        .sum => finish(acc, tag),
    };
}

const Fault = error{ DivZero, Num };

inline fn compute(comptime k: OpKind, x: f64, y: f64) Fault!f64 {
    return switch (k) {
        .unary => |u| unary(u, x),
        .binary => |o| binary(o, x, y),
    };
}

const rad_per_deg = std.math.pi / 180.0;

fn b2f(b: bool) f64 {
    return if (b) 1 else 0;
}

pub fn unary(op: Unary, x: f64) Fault!f64 {
    return switch (op) {
        .neg => -x,
        .sqrt => if (x < 0) error.Num else @sqrt(x),
        .abs => @abs(x),
        .sin => @sin(x * rad_per_deg),
        .cos => @cos(x * rad_per_deg),
        .tan => @tan(x * rad_per_deg),
        .asin => if (@abs(x) > 1) error.Num else std.math.asin(x) / rad_per_deg,
        .acos => if (@abs(x) > 1) error.Num else std.math.acos(x) / rad_per_deg,
        .atan => std.math.atan(x) / rad_per_deg,
        .exp => @exp(x),
        .ln => if (x <= 0) error.Num else @log(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .round => @round(x),
        .not => b2f(x == 0),
    };
}

pub fn binary(op: Binary, x: f64, y: f64) Fault!f64 {
    return switch (op) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => if (y == 0) error.DivZero else x / y,
        .pow => std.math.pow(f64, x, y),
        .min => @min(x, y),
        .max => @max(x, y),
        .atan2 => std.math.atan2(x, y) / rad_per_deg,
        .mod => if (y == 0) error.DivZero else @mod(x, y),
        .eq => b2f(x == y),
        .ne => b2f(x != y),
        .lt => b2f(x < y),
        .le => b2f(x <= y),
        .gt => b2f(x > y),
        .ge => b2f(x >= y),
        .@"and" => b2f(x != 0 and y != 0),
        .@"or" => b2f(x != 0 or y != 0),
    };
}

test "zliveval: parameters, assignments in any order, inputs" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const w = b.param("w");
    const h = b.param("h");
    const d = b.param("d");
    // Recorded before what it reads is assigned: evaluation orders them.
    d.assign(b.sqrt(b.add(b.mul(w.value(), w.value()), b.mul(h.value(), h.value()))));
    h.assign(b.div(w.value(), 2));
    try std.testing.expect(b.isInput(w));
    try std.testing.expect(!b.isInput(h));
    var v = try b.evaluate(ga, &.{.{ w, 60 }});
    defer v.deinit();
    try std.testing.expectEqual(@as(f64, 30), v.num(h).?);
    try std.testing.expectApproxEqAbs(@sqrt(60.0 * 60.0 + 30.0 * 30.0), v.num(d).?, 1e-12);
    // The same name is the same parameter.
    try std.testing.expectEqual(w.id, b.param("w").id);
    // Degrees.
    const a = b.param("a");
    a.assign(b.atan2(h.value(), w.value()));
    var v2 = try b.evaluate(ga, &.{.{ w, 1 }});
    defer v2.deinit();
    try std.testing.expectApproxEqAbs(std.math.atan2(@as(f64, 0.5), 1) / rad_per_deg, v2.num(a).?, 1e-12);
}

test "zliveval: what evaluation refuses, and error values" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const x = b.param("x");
    const y = b.param("y");
    x.assign(b.add(y.value(), 1));
    // An input never given.
    try std.testing.expectError(error.Unassigned, b.evaluate(ga, &.{}));
    // A cycle, refused where it is assigned.
    y.assign(b.mul(x.value(), 2));
    try std.testing.expectEqual(error.Cycle, b.failure().?);
    // Out of its domain: an error value, passed on, not a failure.
    var c: Builder = .init(ga);
    defer c.deinit();
    const r = c.param("r");
    const s = c.param("s");
    const t = c.param("t");
    s.assign(c.sqrt(r.value()));
    t.assign(c.add(s.value(), 1));
    var v = try c.evaluate(ga, &.{.{ r, -4 }});
    defer v.deinit();
    try std.testing.expectEqual(Value{ .err = .num }, v.of(t).?);
    try v.set(r, 16);
    try v.run();
    try std.testing.expectEqual(@as(f64, 5), v.num(t).?);
    // Assigned twice: kept, and returned by evaluate.
    s.assign(1);
    try std.testing.expectEqual(error.Reassigned, c.failure().?);
}

test "zliveval: a change recomputes only what depends on it" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    b.policy = .strict;
    const w = b.length("w");
    const a = b.angle("a");
    const h = b.length("h");
    const x = b.length("x");
    const y = b.length("y");
    h.assign(b.div(w.value(), 2)); // div, copy: on w
    x.assign(b.mul(h.value(), b.cos(a.value()))); // cos, mul, copy
    y.assign(b.mul(h.value(), b.sin(a.value()))); // sin, mul, copy
    const area = b.mul(w.value(), b.div(h.value(), b.len(1))); // div, mul: on w
    try std.testing.expect(b.failure() == null);
    try std.testing.expectEqual(Type.len, b.typeOf(area));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(w, 60);
    try p.set(a, 0);
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 10), p.code.items.len);
    // Every operand's type was known: typed opcodes only.
    for (p.code.items) |in| try std.testing.expect(isTyped(in.op) or in.op == .copy);
    try std.testing.expectEqual(Value{ .len = 30 }, p.of(x).?);
    try std.testing.expectEqual(@as(f64, 1800), p.num(area).?);
    // a changed: cos, sin, both muls and copies.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 6), p.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 30), p.num(y).?, 1e-12);
    // Set to what it is: nothing runs.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 0), p.last_ran);
    // w changed: all but the cosine and sine of a.
    try p.set(w, 100);
    try p.run();
    try std.testing.expectEqual(@as(usize, 8), p.last_ran);
    try std.testing.expectEqual(@as(f64, 5000), p.num(area).?);
    try std.testing.expectError(error.Reassigned, p.set(h, 1));
}

test "zliveval: formulas and parameters added and edited at run time" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const w = b.param("w");
    const h = b.param("h");
    h.assign(b.div(w.value(), 2));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(w, 60);
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(f64, 30), p.num(h).?);
    // A new parameter and a formula over it, entered while running: only
    // the new instructions run.
    const d = b.param("d");
    try d.reassign(b.mul(h.value(), 3));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 2), p.last_ran);
    try std.testing.expectEqual(@as(f64, 90), p.num(d).?);
    // h's formula edited: h and what reads it, d, run again.
    try h.reassign(b.sub(w.value(), 10));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 50), p.num(h).?);
    try std.testing.expectEqual(@as(f64, 150), p.num(d).?);
    // Changing w runs the new formula, h, d: the old w / 2 was cleared.
    try p.set(w, 20);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 30), p.num(d).?);
    // A formula reading itself is refused, nothing changed.
    try std.testing.expectError(error.Cycle, h.reassign(b.add(d.value(), 1)));
    try std.testing.expect(b.err == null);
    // h becomes an input, keeping its value; then given a new one.
    try h.unassign();
    try p.lower(&b);
    try std.testing.expectEqual(@as(f64, 10), p.num(h).?);
    try p.set(h, 7);
    try p.run();
    // d's mul and copy only: the refused formula's d + 1 was cleared.
    try std.testing.expectEqual(@as(usize, 2), p.last_ran);
    try std.testing.expectEqual(@as(f64, 21), p.num(d).?);
}

test "zliveval: types, structural mismatches and generic dispatch" {
    const ga = std.testing.allocator;
    // Strict (geometry): a length plus an angle is refused where it is
    // assigned, nothing changed; so is an untyped parameter.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const w = g.length("w");
    const a = g.angle("a");
    const l = g.length("l");
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.add(w.value(), a.value())));
    try std.testing.expectError(error.TypeMismatch, l.reassign(g.add(w.value(), a.value())));
    try std.testing.expectError(error.TypeMismatch, l.reassign(a.value()));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.param("free").value()));
    try std.testing.expectEqual(Type.ang, g.typeOf(g.atan2(w.value(), l.value())));
    try std.testing.expectEqual(Type.num, g.typeOf(g.div(w.value(), l.value())));
    try l.reassign(g.mul(w.value(), g.cos(a.value())));
    try std.testing.expect(g.failure() == null);

    // Lenient (sheets): untyped cells, generic opcodes, coercions, error
    // values carried on.
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    const c1 = s.param("C1");
    b1.assign(s.mul(a1.value(), 2));
    c1.assign(s.div(10, b1.value()));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.setValue(a1, .{ .text = " 3" });
    try p.lower(&s);
    for (p.code.items) |in| try std.testing.expect(!isTyped(in.op));
    try p.run();
    try std.testing.expectEqual(@as(f64, 6), p.num(b1).?);
    try p.setValue(a1, .{ .bool = true });
    try p.run();
    try std.testing.expectEqual(@as(f64, 5), p.num(c1).?);
    try p.setValue(a1, .{ .text = "three" });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .value }, p.of(c1).?);
    try p.setValue(a1, .{ .num = 0 });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .div0 }, p.of(c1).?);
    try std.testing.expectEqualStrings("#DIV/0!", p.of(c1).?.err.label());
    try p.set(a1, 2.5);
    try p.run();
    try std.testing.expectEqual(@as(f64, 2), p.num(c1).?);
    // A length meets an angle at run time: #VALUE!, not a failure.
    try p.setValue(a1, .{ .ang = 30 });
    const d1 = s.param("D1");
    try d1.reassign(s.add(a1.value(), s.len(1)));
    try p.lower(&s);
    try p.run();
    try std.testing.expectEqual(Value{ .err = .value }, p.of(d1).?);
    // A typed cell refuses a value of another type.
    const e1 = s.length("E1");
    try std.testing.expectError(error.TypeMismatch, p.setValue(e1, .{ .text = "x" }));
}

test "zliveval: comparisons, logic and IF" {
    const ga = std.testing.allocator;
    // Strict: a length compared with a length, the smaller chosen; typed.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const w = g.length("w");
    const c = g.length("c");
    c.assign(g.cond(g.lt(w.value(), g.len(50)), w.value(), g.len(50)));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.lt(w.value(), g.deg(5))));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.cond(g.boolean(true), w.value(), g.deg(5))));
    var p = try g.evaluate(ga, &.{.{ w, 30 }});
    defer p.deinit();
    try std.testing.expectEqual(Value{ .len = 30 }, p.of(c).?);
    try p.set(w, 80);
    try p.run();
    try std.testing.expectEqual(Value{ .len = 50 }, p.of(c).?);

    // Lenient: IF with text, text compared, logic.
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    const c1 = s.param("C1");
    const d1 = s.param("D1");
    b1.assign(s.cond(s.gt(a1.value(), 3), s.text("big"), s.text("small")));
    c1.assign(s.and_(s.ge(a1.value(), 1), s.not(s.eq(a1.value(), 2))));
    d1.assign(s.eq(s.text("Yes"), s.text("yes")));
    var q: Program = .init(ga);
    defer q.deinit();
    try q.set(a1, 5);
    try q.lower(&s);
    try q.run();
    try std.testing.expectEqualStrings("big", q.of(b1).?.text);
    try std.testing.expectEqual(Value{ .bool = true }, q.of(c1).?);
    try std.testing.expectEqual(Value{ .bool = true }, q.of(d1).?);
    try q.set(a1, 2);
    try q.run();
    try std.testing.expectEqualStrings("small", q.of(b1).?.text);
    try std.testing.expectEqual(Value{ .bool = false }, q.of(c1).?);
    // Text against a number: unequal; ordered: #VALUE!.
    try q.setValue(a1, .{ .text = "x" });
    try q.run();
    try std.testing.expectEqual(Value{ .err = .value }, q.of(b1).?);
    try std.testing.expectEqual(Value{ .bool = false }, q.get(s.eq(a1.value(), 1)) orelse Value{ .bool = false });
}

test "zliveval: ranges" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    var cells: [4]Param = undefined;
    var vals: [4]Expr = undefined;
    for (&cells, &vals, 0..) |*c, *v, i| {
        var name: [2]u8 = .{ 'A', '1' + @as(u8, @intCast(i)) };
        c.* = s.param(&name);
        v.* = c.value();
    }
    const total = s.param("B1");
    const avg = s.param("B2");
    const n = s.param("B3");
    total.assign(s.sum(&vals));
    avg.assign(s.average(&vals));
    n.assign(s.count(&vals));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(cells[0], 1);
    try p.set(cells[1], 2);
    try p.setValue(cells[2], .{ .text = "note" });
    try p.setValue(cells[3], .{ .bool = true });
    try p.lower(&s);
    try p.run();
    // Text and booleans in a range are skipped.
    try std.testing.expectEqual(@as(f64, 3), p.num(total).?);
    try std.testing.expectEqual(@as(f64, 1.5), p.num(avg).?);
    try std.testing.expectEqual(@as(f64, 2), p.num(n).?);
    // One cell changed: the three reductions only (and their copies).
    try p.set(cells[3], 4);
    try p.run();
    try std.testing.expectEqual(@as(usize, 6), p.last_ran);
    try std.testing.expectEqual(@as(f64, 7), p.num(total).?);
    // An error value in the range is passed on.
    try p.setValue(cells[2], .{ .err = .div0 });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .div0 }, p.of(total).?);

    // Strict: lengths sum to a length; a length and an angle do not.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const a = g.length("a");
    const b = g.length("b");
    try std.testing.expectEqual(Type.len, g.typeOf(g.sum(&.{ a.value(), b.value(), g.len(1) })));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.sum(&.{ a.value(), g.deg(1) })));
}

test "zliveval: quickening, and falling back" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    b1.assign(s.mul(a1.value(), 2));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(a1, 3);
    try p.lower(&s);
    const k = p.node_inst.items[@intFromEnum(s.assignmentOf(b1.id).?)].?;
    try std.testing.expect(isGeneric(p.code.items[k].op));
    try p.run();
    // Its operands were numbers: it rewrote itself into the typed op.
    try std.testing.expect(isTyped(p.code.items[k].op));
    try std.testing.expectEqual(@as(usize, 1), p.quickened);
    try p.set(a1, 4);
    try p.run();
    try std.testing.expectEqual(@as(f64, 8), p.num(b1).?);
    // The cell becomes text: back to generic, coerced.
    try p.setValue(a1, .{ .text = "5" });
    try p.run();
    try std.testing.expect(isGeneric(p.code.items[k].op));
    try std.testing.expectEqual(@as(usize, 1), p.deopts);
    try std.testing.expectEqual(@as(f64, 10), p.num(b1).?);
}

test "zliveval: stale instructions cleared, revived, compacted" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    const a = s.param("a");
    const b = s.param("b");
    const first = s.add(s.mul(a.value(), 2), 1);
    b.assign(first);
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(a, 1);
    try p.lower(&s);
    try p.run();
    const start = p.size();
    // A formula edited many times: the code stays the size of one.
    for (0..40) |i| {
        try b.reassign(s.add(s.mul(a.value(), 3), @as(f64, @floatFromInt(i))));
        try p.lower(&s);
        try p.run();
    }
    try std.testing.expectEqual(start, p.size());
    try std.testing.expect(p.code.items.len < 40);
    try std.testing.expectEqual(@as(f64, 42), p.num(b).?);
    try p.set(a, 2);
    try p.run();
    try std.testing.expectEqual(@as(usize, 3), p.last_ran);
    try std.testing.expectEqual(@as(f64, 45), p.num(b).?);
    // The first formula used again: lowered again.
    try b.reassign(first);
    try p.lower(&s);
    try p.run();
    try std.testing.expectEqual(@as(f64, 5), p.num(b).?);
    try p.set(a, 10);
    try p.run();
    try std.testing.expectEqual(@as(f64, 21), p.num(b).?);
    // A kept expression is not cleared with the formula that used it.
    const shared = s.mul(a.value(), 7);
    try b.reassign(s.add(shared, 0));
    try p.lower(&s);
    try p.keep(shared);
    try b.reassign(a.value());
    try p.lower(&s);
    try p.set(a, 1);
    try p.run();
    try std.testing.expectEqual(@as(f64, 7), p.num(shared).?);
}

/// Formula text, a source format lowered into the graph (`text.parse`).
pub const text = @import("text.zig");

test {
    _ = text;
}

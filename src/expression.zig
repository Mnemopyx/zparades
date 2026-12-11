//! zparades' native expressions (the owner, 2026-12-11): no formula
//! strings. A `Builder` constructs an expression graph; nothing is computed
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
//! saved and replayed as it is. This file depends on `std` only: runtime
//! expression evaluation is to become a library of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const NodeId = enum(u32) { _ };
pub const ParamId = enum(u32) { _ };

/// An expression: a node of its builder's graph.
pub const Expr = struct { id: NodeId };

pub const Unary = enum { neg, sqrt, abs, sin, cos, tan, asin, acos, atan, exp, ln, floor, ceil, round };
pub const Binary = enum { add, sub, mul, div, pow, min, max, atan2, mod };

/// A node's type, as inferred when built. `any`: known only from the value
/// (an untyped parameter, or an operation on one); `invalid`: a structural
/// mismatch.
pub const Type = enum(u8) { num, len, ang, bool, text, any, invalid };

/// A value's tag at run time.
pub const Tag = enum(u8) { num, len, ang, bool, text, err };

/// Error values, carried through slots like any other value.
pub const ErrorValue = enum(u8) {
    /// A division (or remainder) by zero: `#DIV/0!`.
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
    /// `e`'s type is invalid or not the parameter's; then nothing changed.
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
    names: std.ArrayList([]const u8) = .empty,
    /// Per parameter, its declared type.
    ptypes: std.ArrayList(Type) = .empty,
    /// Per parameter, the expression assigned to it (null: an input).
    assigned: std.ArrayList(?NodeId) = .empty,
    /// The parameters whose assignment changed, in order (`Program.lower`
    /// reads on from where it was).
    edits: std.ArrayList(ParamId) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    err: ?Error = null,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        for (b.names.items) |n| b.gpa.free(n);
        for (b.texts.items) |t| b.gpa.free(t);
        inline for (.{ &b.names, &b.nodes, &b.types, &b.ptypes, &b.assigned, &b.edits, &b.texts }) |l| l.deinit(b.gpa);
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
        const i = @intFromEnum(e.id);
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

    fn typeAt(b: *const Builder, x: NodeId) Type {
        const i = @intFromEnum(x);
        return if (i < b.types.items.len) b.types.items[i] else .invalid;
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
        const want = b.ptypes.items[@intFromEnum(p)];
        const got = b.typeAt(x);
        if (got == .invalid) return error.TypeMismatch;
        if (want != .any and got != .any and got != want and
            !(b.policy == .lenient and got == .num and (want == .len or want == .ang))) return error.TypeMismatch;
        if (try b.reads(x, p)) return error.Cycle;
        try b.edits.append(b.gpa, p);
        b.assigned.items[@intFromEnum(p)] = x;
    }

    /// Whether node `x` reads parameter `p`, directly or through the
    /// assignments of the parameters it reads.
    fn reads(b: *Builder, x: NodeId, p: ParamId) Allocator.Error!bool {
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(b.gpa, b.nodes.items.len);
        defer seen.deinit(b.gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(b.gpa);
        try stack.append(b.gpa, x);
        while (stack.pop()) |n| {
            const i = @intFromEnum(n);
            if (seen.isSet(i)) continue;
            seen.set(i);
            switch (b.nodes.items[i]) {
                .param => |q| {
                    if (q == p) return true;
                    if (b.assignmentOf(q)) |y| try stack.append(b.gpa, y);
                },
                .unary => |u| try stack.append(b.gpa, u.x),
                .binary => |o| {
                    try stack.append(b.gpa, o.x);
                    try stack.append(b.gpa, o.y);
                },
                else => {},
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

fn numeric(t: Type) bool {
    return t == .num or t == .len or t == .ang;
}

/// The type of an operation on operands of types `a` and `b` (`b` unused
/// for a unary one), or `invalid`. Exact rules first; `loose` (lenient)
/// lets a plain number take a unit where one is needed.
fn rule(op: OpKind, a: Type, b: Type, loose: bool) Type {
    switch (op) {
        .unary => |u| return switch (u) {
            .neg, .abs, .floor, .ceil, .round => a,
            .sqrt, .exp, .ln => if (a == .num) .num else .invalid,
            .sin, .cos, .tan => if (a == .ang or (loose and a == .num)) .num else .invalid,
            .asin, .acos, .atan => if (a == .num) .ang else .invalid,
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
        },
    }
}

/// A node's type when built: `invalid` propagates; `any` makes the result
/// `any` (a generic opcode) when lenient, `invalid` when strict; text and
/// booleans are numbers only to a lenient front end, at run time.
fn staticRule(policy: Policy, op: OpKind, a: Type, b_in: Type) Type {
    const b = if (op == .unary) Type.num else b_in;
    if (a == .invalid or b == .invalid) return .invalid;
    const loose = policy == .lenient;
    if (a == .any or b == .any or !numeric(a) or !numeric(b)) return if (loose) .any else .invalid;
    return rule(op, a, b, loose);
}

// ---------------------------------------------------------------- bytecode

/// One slot's value at run time: a tag, a number (a boolean as 0 or 1),
/// and for text its index in the program's texts, for an error its kind.
pub const Slot = struct { n: f64 = 0, tag: Tag = .num, aux: u32 = 0 };

/// One instruction: `slots[dst] = op(slots[x], slots[y])` (`y` unused by a
/// unary op or a copy). A typed op writes a value of tag `t`.
pub const Inst = struct { op: Op, t: Tag, dst: u32, x: u32, y: u32 };

const n_unary = std.meta.fieldNames(Unary).len;
const n_binary = std.meta.fieldNames(Binary).len;
const n_typed = n_unary + n_binary;

/// The bytecode's operations: the typed ones (plain arithmetic: their
/// operands' types were known when lowered), the generic ones (`g_…`:
/// dispatch on the values' tags), then `copy` (an assignment).
pub const Op = blk: {
    const u = std.meta.fieldNames(Unary);
    const bi = std.meta.fieldNames(Binary);
    const total = 2 * (u.len + bi.len) + 1;
    var names: [total][]const u8 = undefined;
    var values: [total]u8 = undefined;
    for (u, 0..) |f, i| names[i] = f;
    for (bi, 0..) |f, i| names[u.len + i] = f;
    for (u, 0..) |f, i| names[n_typed + i] = "g_" ++ f;
    for (bi, 0..) |f, i| names[n_typed + u.len + i] = "g_" ++ f;
    names[total - 1] = "copy";
    for (&values, 0..) |*v, i| v.* = i;
    break :blk @Enum(u8, .exhaustive, &names, &values);
};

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

/// A builder's graph lowered to bytecode, all at run time (the owner,
/// 2026-12-11: users enter formulas and parameters while it runs).
///
/// Each node and each parameter has a slot; an operation node is an
/// instruction writing its slot, an assignment a `copy` into its
/// parameter's slot, a parameter read the parameter's slot itself. Every
/// slot keeps its value until an instruction that writes it runs again.
/// Per slot, the program keeps the instructions that read it: that is the
/// whole dependency structure, kept up to date as instructions are added
/// or edited, never recomputed as a whole.
///
/// `lower(b)` lowers what the builder gained or changed since the last
/// call (new nodes, new parameters, edited assignments); `set` gives an
/// input a value. Both mark where a change starts. `run` follows the
/// readers from there, orders the instructions it reaches by what they
/// read (a cycle refused) and executes them in one labeled-switch loop
/// (`continue :dispatch`: each operation's handler jumps straight to the
/// next one's). Only those run.
pub const Program = struct {
    gpa: Allocator,
    code: std.ArrayList(Inst) = .empty,
    /// Per instruction, whether it is in use (an assignment dropped leaves
    /// its copy unused).
    live: std.ArrayList(bool) = .empty,
    slots: std.ArrayList(Slot) = .empty,
    /// Per slot, the instructions reading it.
    readers: std.ArrayList(std.ArrayList(u32)) = .empty,
    /// Text values (literals copied from the builder, values set).
    texts: std.ArrayList([]const u8) = .empty,
    /// Per node lowered, its slot.
    node_slot: std.ArrayList(u32) = .empty,
    /// Per parameter, its slot, whether it has a value, and its copy.
    param_slot: std.ArrayList(?u32) = .empty,
    known: std.ArrayList(bool) = .empty,
    copy: std.ArrayList(?u32) = .empty,
    /// How much of the builder's edit log has been lowered.
    edits_seen: usize = 0,
    /// Instructions to run from at the next `run`.
    roots: std.ArrayList(u32) = .empty,
    /// Scratch for `run`: marks per instruction, the order, the walk.
    mark: std.ArrayList(u32) = .empty,
    epoch: u32 = 0,
    order: std.ArrayList(u32) = .empty,
    walk: std.ArrayList(struct { k: u32, i: u32 }) = .empty,
    /// The instructions the last run executed (for measurement and tests).
    last_ran: usize = 0,

    pub fn init(gpa: Allocator) Program {
        return .{ .gpa = gpa };
    }

    pub fn deinit(p: *Program) void {
        const a = p.gpa;
        for (p.readers.items) |*r| r.deinit(a);
        for (p.texts.items) |t| a.free(t);
        inline for (.{ &p.code, &p.live, &p.slots, &p.readers, &p.texts, &p.node_slot, &p.param_slot, &p.known, &p.copy, &p.roots, &p.mark, &p.order, &p.walk }) |l| l.deinit(a);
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
        }
        if (p.param_slot.items[i]) |s| return s;
        const s = try p.newSlot(.{});
        p.param_slot.items[i] = s;
        return s;
    }

    fn addInst(p: *Program, in: Inst) Allocator.Error!u32 {
        const k: u32 = @intCast(p.code.items.len);
        try p.code.append(p.gpa, in);
        try p.live.append(p.gpa, true);
        try p.mark.append(p.gpa, 0);
        try p.readers.items[in.x].append(p.gpa, k);
        if (in.y != in.x) try p.readers.items[in.y].append(p.gpa, k);
        try p.roots.append(p.gpa, k);
        return k;
    }

    fn unread(p: *Program, slot: u32, k: u32) void {
        const r = &p.readers.items[slot];
        for (r.items, 0..) |x, i| if (x == k) {
            _ = r.swapRemove(i);
            return;
        };
    }

    /// Lowers what `b` gained or changed since the last call: new nodes
    /// (each an instruction, typed or generic by its operands' types, or a
    /// slot), then edited assignments (each a copy made, re-pointed or
    /// dropped). What it adds or edits runs at the next `run`. A node of
    /// invalid type lowers to a `#VALUE!` slot (no formula can be assigned
    /// it). error.Unassigned if a new node reads an input with no value.
    pub fn lower(p: *Program, b: *const Builder) Error!void {
        if (b.err) |e| return e;
        const first = p.node_slot.items.len;
        if (b.names.items.len > 0) _ = try p.paramSlot(b.names.items.len - 1);
        for (b.nodes.items[first..], b.types.items[first..]) |n, t| {
            const s: u32 = if (t == .invalid)
                try p.newSlot(errSlot(.value))
            else switch (n) {
                .num => |x| try p.newSlot(.{ .n = x, .tag = .num }),
                .len => |x| try p.newSlot(.{ .n = x, .tag = .len }),
                .ang => |x| try p.newSlot(.{ .n = x, .tag = .ang }),
                .bool => |x| try p.newSlot(.{ .n = if (x) 1 else 0, .tag = .bool }),
                .text => |i| blk: {
                    const copy = try p.gpa.dupe(u8, b.texts.items[i]);
                    p.texts.append(p.gpa, copy) catch |e| {
                        p.gpa.free(copy);
                        return e;
                    };
                    break :blk try p.newSlot(.{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) });
                },
                .param => |q| try p.paramSlot(@intFromEnum(q)),
                .unary => |u| blk: {
                    const s = try p.newSlot(.{});
                    const x = p.node_slot.items[@intFromEnum(u.x)];
                    _ = try p.addInst(.{ .op = opFor(.{ .unary = u.op }, t == .any), .t = tagOf(t), .dst = s, .x = x, .y = x });
                    break :blk s;
                },
                .binary => |o| blk: {
                    const s = try p.newSlot(.{});
                    _ = try p.addInst(.{ .op = opFor(.{ .binary = o.op }, t == .any), .t = tagOf(t), .dst = s, .x = p.node_slot.items[@intFromEnum(o.x)], .y = p.node_slot.items[@intFromEnum(o.y)] });
                    break :blk s;
                },
            };
            try p.node_slot.append(p.gpa, s);
        }
        for (b.edits.items[p.edits_seen..]) |q| {
            const i = @intFromEnum(q);
            const dst = try p.paramSlot(i);
            const src = b.assignmentOf(q);
            if (p.copy.items[i]) |k| {
                p.unread(p.code.items[k].x, k);
                if (src) |x| {
                    const from = p.node_slot.items[@intFromEnum(x)];
                    p.code.items[k].x = from;
                    p.code.items[k].y = from;
                    try p.readers.items[from].append(p.gpa, k);
                    p.live.items[k] = true;
                    try p.roots.append(p.gpa, k);
                } else {
                    // Now an input: it keeps the value it last had.
                    p.live.items[k] = false;
                    p.known.items[i] = true;
                }
            } else if (src) |x| {
                const from = p.node_slot.items[@intFromEnum(x)];
                p.copy.items[i] = try p.addInst(.{ .op = .copy, .t = .num, .dst = dst, .x = from, .y = from });
            }
        }
        p.edits_seen = b.edits.items.len;
        // Every input the new nodes read has a value.
        for (b.nodes.items[first..]) |n| switch (n) {
            .param => |q| {
                const i = @intFromEnum(q);
                if (b.assignmentOf(q) == null and !p.known.items[i]) return error.Unassigned;
            },
            else => {},
        };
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
    /// on); a generic one dispatches on the tags (`generic`).
    fn exec(p: *Program, list: []const u32) void {
        if (list.len == 0) return;
        const s = p.slots.items;
        const code = p.code.items;
        const texts = p.texts.items;
        var pc: usize = 0;
        var in = code[list[0]];
        dispatch: switch (in.op) {
            inline else => |op| {
                const k = @intFromEnum(op);
                const x = s[in.x];
                s[in.dst] = if (op == .copy)
                    x
                else if (k < n_typed) typed: {
                    if (x.tag == .err) break :typed x;
                    const y = s[in.y];
                    if (y.tag == .err) break :typed y;
                    break :typed finish(compute(comptime kindOf(k), x.n, y.n), in.t);
                } else generic(comptime kindOf(k), x, s[in.y], texts);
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

/// A generic operation: error values passed on, text and booleans coerced
/// to numbers (text that is not one: `#VALUE!`), the result's type by the
/// lenient rules on the values' own tags (no rule: `#VALUE!`).
fn generic(comptime k: OpKind, x: Slot, y_in: Slot, texts: []const []const u8) Slot {
    const y = if (k == .unary) Slot{} else y_in;
    const a = coerce(x, texts) orelse return errSlot(.value);
    if (a.tag == .err) return a;
    const b = coerce(y, texts) orelse return errSlot(.value);
    if (b.tag == .err) return b;
    const t = rule(k, @enumFromInt(@intFromEnum(a.tag)), @enumFromInt(@intFromEnum(b.tag)), true);
    if (t == .invalid) return errSlot(.value);
    return finish(compute(k, a.n, b.n), tagOf(t));
}

fn coerce(v: Slot, texts: []const []const u8) ?Slot {
    return switch (v.tag) {
        .num, .len, .ang, .err => v,
        .bool => .{ .n = v.n, .tag = .num },
        .text => .{ .n = std.fmt.parseFloat(f64, std.mem.trim(u8, texts[v.aux], " \t")) catch return null, .tag = .num },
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
    };
}

test "expressions: parameters, assignments in any order, inputs" {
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

test "expressions: what evaluation refuses, and error values" {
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

test "expressions: a change recomputes only what depends on it" {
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
    for (p.code.items) |in| try std.testing.expect(@intFromEnum(in.op) < n_typed or in.op == .copy);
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

test "expressions: formulas and parameters added and edited at run time" {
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
    // Changing w runs the new formula, h, d (and the old w / 2, which
    // still reads w: dead, kept until compaction).
    try p.set(w, 20);
    try p.run();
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
    // d's mul and copy, and the refused formula's d + 1 (built, so lowered;
    // nothing reads it: garbage until compaction).
    try std.testing.expectEqual(@as(usize, 3), p.last_ran);
    try std.testing.expectEqual(@as(f64, 21), p.num(d).?);
}

test "expressions: types, structural mismatches and generic dispatch" {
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
    try p.run();
    for (p.code.items) |in| try std.testing.expect(@intFromEnum(in.op) >= n_typed);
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

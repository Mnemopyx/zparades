//! zparades' native expressions (the owner, 2026-12-11): no formula
//! strings. A `Builder` constructs an expression graph; nothing is computed
//! while it is built.
//!
//! A parameter is a representation of a named value, not a live one:
//! `b.param("a")` names it, `a.value()` is the expression "a's value, when
//! evaluated", and `a.assign(e)` records that evaluating gives `a` the
//! value of `e`. Operations are the builder's: `b.add(x, y)`, `b.sqrt(x)`,
//! `b.atan2(y, x)` …, each taking expressions or plain numbers.
//!
//!     var b: Builder = .init(gpa);
//!     defer b.deinit();
//!     const w = b.param("w");                 // given when evaluated (an input)
//!     const h = b.param("h");
//!     const d = b.param("d");
//!     h.assign(b.div(w.value(), 2));
//!     d.assign(b.sqrt(b.add(b.mul(w.value(), w.value()), b.mul(h.value(), h.value()))));
//!     var v = try b.evaluate(gpa, &.{.{ w, 60 }});
//!     defer v.deinit(gpa);
//!     v.of(d)                                 // 67.08…
//!
//! Evaluation orders the assignments by what they read (whatever order
//! they were recorded in), refuses a cycle, and runs each node's eval
//! function once, children first. A parameter no assignment gives a value
//! is an input: its value comes with `evaluate`, or evaluation fails
//! (`error.Unassigned`). Angles are degrees (`sin`, `cos`, `tan` take them;
//! `asin`, `acos`, `atan`, `atan2` give them); lengths are the caller's unit.
//!
//! Building never fails: an allocation failure is kept and returned by
//! `evaluate` (and `failure`), so no statement needs a `try`. The graph is
//! plain data (nodes by index, parameters by name), so a block's program
//! can be saved and replayed as it is.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const NodeId = enum(u32) { _ };
pub const ParamId = enum(u32) { _ };

/// An expression: a node of its builder's graph.
pub const Expr = struct { id: NodeId };

pub const Unary = enum { neg, sqrt, abs, sin, cos, tan, asin, acos, atan, exp, ln, floor, ceil, round };
pub const Binary = enum { add, sub, mul, div, pow, min, max, atan2, mod };

pub const Node = union(enum) {
    num: f64,
    /// The parameter's value when evaluated.
    param: ParamId,
    unary: struct { op: Unary, x: NodeId },
    binary: struct { op: Binary, x: NodeId, y: NodeId },
};

/// An assignment recorded: evaluating gives `param` the value of `value`.
pub const Assignment = struct { param: ParamId, value: NodeId };

pub const Error = Allocator.Error || error{
    /// A parameter that is read has no assignment and was given no value.
    Unassigned,
    /// Assignments that read each other round in a circle.
    Cycle,
    /// A parameter assigned twice.
    Reassigned,
    /// An operation outside its domain (a square root of a negative, a
    /// division by zero …), or a value that is not finite.
    Domain,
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
    /// expression or a number).
    pub fn assign(p: Param, e: anytype) void {
        const x = p.b.expr(e);
        for (p.b.assignments.items) |a| if (a.param == p.id) return p.b.fail(error.Reassigned);
        p.b.assignments.append(p.b.gpa, .{ .param = p.id, .value = x.id }) catch |err| p.b.fail(err);
    }

    pub fn name(p: Param) []const u8 {
        return p.b.names.items[@intFromEnum(p.id)];
    }
};

pub const Builder = struct {
    gpa: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    assignments: std.ArrayList(Assignment) = .empty,
    err: ?Error = null,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        for (b.names.items) |n| b.gpa.free(n);
        b.names.deinit(b.gpa);
        b.nodes.deinit(b.gpa);
        b.assignments.deinit(b.gpa);
    }

    /// The first failure met while building, if any.
    pub fn failure(b: *const Builder) ?Error {
        return b.err;
    }

    fn fail(b: *Builder, e: Error) void {
        if (b.err == null) b.err = e;
    }

    /// The parameter named `name` (the same one each time it is named).
    pub fn param(b: *Builder, name: []const u8) Param {
        for (b.names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) return .{ .b = b, .id = @enumFromInt(i) };
        const id: ParamId = @enumFromInt(b.names.items.len);
        const copy = b.gpa.dupe(u8, name) catch |e| {
            b.fail(e);
            return .{ .b = b, .id = id };
        };
        b.names.append(b.gpa, copy) catch |e| {
            b.gpa.free(copy);
            b.fail(e);
        };
        return .{ .b = b, .id = id };
    }

    /// The parameter `id` (as a block's saved program names it).
    pub fn paramOf(b: *Builder, id: ParamId) Param {
        return .{ .b = b, .id = id };
    }

    fn node(b: *Builder, n: Node) Expr {
        const id: NodeId = @enumFromInt(b.nodes.items.len);
        b.nodes.append(b.gpa, n) catch |e| b.fail(e);
        return .{ .id = id };
    }

    /// An expression from an expression or a number.
    pub fn expr(b: *Builder, x: anytype) Expr {
        const T = @TypeOf(x);
        if (T == Expr) return x;
        if (T == Param) return x.value();
        return switch (@typeInfo(T)) {
            .comptime_int, .int => b.node(.{ .num = @floatFromInt(x) }),
            .comptime_float, .float => b.node(.{ .num = @floatCast(x) }),
            else => @compileError("an expression, a parameter or a number, not " ++ @typeName(T)),
        };
    }

    pub fn num(b: *Builder, x: f64) Expr {
        return b.node(.{ .num = x });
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
    pub fn sin(b: *Builder, deg: anytype) Expr {
        return b.un(.sin, deg);
    }
    pub fn cos(b: *Builder, deg: anytype) Expr {
        return b.un(.cos, deg);
    }
    pub fn tan(b: *Builder, deg: anytype) Expr {
        return b.un(.tan, deg);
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
        for (b.assignments.items) |a| if (a.param == p) return a.value;
        return null;
    }

    /// Whether `p` is an input (no assignment gives it its value).
    pub fn isInput(b: *const Builder, p: Param) bool {
        return b.assignmentOf(p.id) == null;
    }

    /// Evaluates the graph: the inputs given their values, every
    /// assignment run once, in the order of what it reads, then every
    /// expression built (each node once, what it reads first). The values are
    /// allocated from `a` (`Values.deinit`).
    pub fn evaluate(b: *const Builder, a: Allocator, inputs: []const struct { Param, f64 }) Error!Values {
        if (b.err) |e| return e;
        var v: Values = .{
            .params = try a.alloc(?f64, b.names.items.len),
            .nodes = try a.alloc(?f64, b.nodes.items.len),
        };
        errdefer v.deinit(a);
        @memset(v.params, null);
        @memset(v.nodes, null);
        for (inputs) |in| {
            if (b.assignmentOf(in[0].id) != null) return error.Reassigned;
            v.params[@intFromEnum(in[0].id)] = in[1];
        }
        // Each assignment once: a parameter's value is asked for, its
        // assignment run first (depth first; on the path: a cycle).
        const state = try a.alloc(State, b.names.items.len);
        defer a.free(state);
        @memset(state, .todo);
        var ev: Eval = .{ .b = b, .v = &v, .state = state };
        for (b.assignments.items) |as| _ = try ev.param(as.param);
        // Then every other node, so each expression built has its value.
        for (0..b.nodes.items.len) |i| _ = try ev.node(@enumFromInt(i));
        return v;
    }
};

/// The values of an evaluation: per parameter and per node.
pub const Values = struct {
    params: []?f64,
    nodes: []?f64,

    pub fn deinit(v: *Values, a: Allocator) void {
        a.free(v.params);
        a.free(v.nodes);
    }

    /// A parameter's value (null: neither assigned nor given).
    pub fn of(v: Values, p: Param) ?f64 {
        const i = @intFromEnum(p.id);
        return if (i < v.params.len) v.params[i] else null;
    }

    /// An expression's value.
    pub fn get(v: Values, e: Expr) ?f64 {
        const i = @intFromEnum(e.id);
        return if (i < v.nodes.len) v.nodes[i] else null;
    }
};

const State = enum(u2) { todo, running, done };

const Eval = struct {
    b: *const Builder,
    v: *Values,
    state: []State,

    fn param(ev: *Eval, p: ParamId) Error!f64 {
        const i = @intFromEnum(p);
        if (ev.v.params[i]) |x| if (ev.state[i] != .running) return x;
        const at = ev.b.assignmentOf(p) orelse return error.Unassigned;
        switch (ev.state[i]) {
            .running => return error.Cycle,
            .done => return ev.v.params[i].?,
            .todo => {},
        }
        ev.state[i] = .running;
        const x = try ev.node(at);
        ev.v.params[i] = x;
        ev.state[i] = .done;
        return x;
    }

    /// A node's value: its children first, then its own eval function; each
    /// node computed once per evaluation.
    fn node(ev: *Eval, id: NodeId) Error!f64 {
        const i = @intFromEnum(id);
        if (ev.v.nodes[i]) |x| return x;
        const x = switch (ev.b.nodes.items[i]) {
            .num => |n| n,
            .param => |p| try ev.param(p),
            .unary => |u| try unary(u.op, try ev.node(u.x)),
            .binary => |o| try binary(o.op, try ev.node(o.x), try ev.node(o.y)),
        };
        if (!std.math.isFinite(x)) return error.Domain;
        ev.v.nodes[i] = x;
        return x;
    }
};

const rad_per_deg = std.math.pi / 180.0;

pub fn unary(op: Unary, x: f64) Error!f64 {
    return switch (op) {
        .neg => -x,
        .sqrt => if (x < 0) error.Domain else @sqrt(x),
        .abs => @abs(x),
        .sin => @sin(x * rad_per_deg),
        .cos => @cos(x * rad_per_deg),
        .tan => @tan(x * rad_per_deg),
        .asin => if (@abs(x) > 1) error.Domain else std.math.asin(x) / rad_per_deg,
        .acos => if (@abs(x) > 1) error.Domain else std.math.acos(x) / rad_per_deg,
        .atan => std.math.atan(x) / rad_per_deg,
        .exp => @exp(x),
        .ln => if (x <= 0) error.Domain else @log(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .round => @round(x),
    };
}

pub fn binary(op: Binary, x: f64, y: f64) Error!f64 {
    return switch (op) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => if (y == 0) error.Domain else x / y,
        .pow => std.math.pow(f64, x, y),
        .min => @min(x, y),
        .max => @max(x, y),
        .atan2 => std.math.atan2(x, y) / rad_per_deg,
        .mod => if (y == 0) error.Domain else @mod(x, y),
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
    defer v.deinit(ga);
    try std.testing.expectEqual(@as(f64, 30), v.of(h).?);
    try std.testing.expectApproxEqAbs(@sqrt(60.0 * 60.0 + 30.0 * 30.0), v.of(d).?, 1e-12);
    // The same name is the same parameter.
    try std.testing.expectEqual(w.id, b.param("w").id);
    // Degrees.
    const a = b.param("a");
    a.assign(b.atan2(h.value(), w.value()));
    var v2 = try b.evaluate(ga, &.{.{ w, 1 }});
    defer v2.deinit(ga);
    try std.testing.expectApproxEqAbs(std.math.atan2(@as(f64, 0.5), 1) / rad_per_deg, v2.of(a).?, 1e-12);
}

test "expressions: what evaluation refuses" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const x = b.param("x");
    const y = b.param("y");
    x.assign(b.add(y.value(), 1));
    // An input never given.
    try std.testing.expectError(error.Unassigned, b.evaluate(ga, &.{}));
    // A cycle.
    y.assign(b.mul(x.value(), 2));
    try std.testing.expectError(error.Cycle, b.evaluate(ga, &.{}));
    // A domain.
    var c: Builder = .init(ga);
    defer c.deinit();
    const r = c.param("r");
    const s = c.param("s");
    s.assign(c.sqrt(r.value()));
    try std.testing.expectError(error.Domain, c.evaluate(ga, &.{.{ r, -4 }}));
    // Assigned twice: kept, and returned by evaluate.
    s.assign(1);
    try std.testing.expectEqual(error.Reassigned, c.failure().?);
}

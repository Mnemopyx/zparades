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
//! Evaluation compiles the graph to a flat bytecode (`Program`), ordered
//! by what each instruction reads (assignments in whatever order they were
//! recorded), a cycle refused, and runs it in one labeled-switch loop. A
//! compiled program keeps per input the instructions that depend on it, so
//! after `set` its `run` recomputes only those. A parameter no assignment gives a value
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

    /// Compiles the graph (`Program.compile`) and runs it once for
    /// `inputs`. The program is allocated from `a` (`Program.deinit`).
    pub fn evaluate(b: *const Builder, a: Allocator, inputs: []const struct { Param, f64 }) Error!Program {
        var p = try Program.compile(b, a, inputs);
        errdefer p.deinit(a);
        try p.runAll();
        return p;
    }
};

/// One instruction: `slots[dst] = op(slots[x], slots[y])` (`y` unused by a
/// unary op). Instructions are stored in an order where every slot is
/// written before it is read.
pub const Inst = struct { op: Op, dst: u32, x: u32, y: u32 };

/// The bytecode's operations: the unary ones, then the binary ones.
pub const Op = blk: {
    const u = std.meta.fieldNames(Unary);
    const bi = std.meta.fieldNames(Binary);
    var names: [u.len + bi.len][]const u8 = undefined;
    var values: [u.len + bi.len]u8 = undefined;
    for (u, 0..) |f, i| names[i] = f;
    for (bi, 0..) |f, i| names[u.len + i] = f;
    for (&values, 0..) |*v, i| v.* = i;
    break :blk @Enum(u8, .exhaustive, &names, &values);
};

const n_unary = std.meta.fieldNames(Unary).len;

fn opOf(n: Node) Op {
    return switch (n) {
        .unary => |u| @enumFromInt(@intFromEnum(u.op)),
        .binary => |o| @enumFromInt(n_unary + @as(usize, @intFromEnum(o.op))),
        else => unreachable,
    };
}

/// A builder's graph compiled (the owner, 2026-12-11): a flat bytecode,
/// ordered so each instruction's operands are computed before it, run by
/// one labeled-switch loop (`continue :dispatch`: each operation's handler
/// jumps straight to the next one's). Each node has a slot; a number's
/// slot is filled when compiled, a parameter read shares the slot of what
/// gives the parameter its value (its assignment's expression, or the
/// input's own slot), so assignments cost nothing at run time.
///
/// Dependency analysis is done once, when compiled: per input, the
/// instructions that read it, directly or through others. `set` marks an
/// input changed; `run` recomputes only the instructions that depend on the
/// inputs changed since, in program order. Every builder source format
/// (the builder's calls, and later text or a saved program) is lowered to
/// the same graph and so to this bytecode.
pub const Program = struct {
    code: []Inst,
    /// The values: one slot per node, then one per parameter (an input's).
    slots: []f64,
    /// Per node, its slot (a parameter read: the parameter's).
    node_slot: []u32,
    /// Per parameter, its slot (null: never resolved).
    param_slot: []?u32,
    /// Per parameter, whether it is an input.
    input: []bool,
    /// Per input parameter, the instructions depending on it (sorted),
    /// as ranges into `dep_list`.
    dep_start: []u32,
    dep_list: []u32,
    /// Inputs changed since the last run.
    changed: std.DynamicBitSetUnmanaged,
    /// Scratch: the instructions to run.
    dirty: std.DynamicBitSetUnmanaged,
    todo: []u32,
    /// The instructions the last run executed (for measurement and tests).
    last_ran: usize = 0,

    pub fn deinit(p: *Program, a: Allocator) void {
        a.free(p.code);
        a.free(p.slots);
        a.free(p.node_slot);
        a.free(p.param_slot);
        a.free(p.input);
        a.free(p.dep_start);
        a.free(p.dep_list);
        p.changed.deinit(a);
        p.dirty.deinit(a);
        a.free(p.todo);
    }

    /// Lowers `b`'s graph: every node reached (each expression built gets
    /// its value), ordered by what it reads; assignments resolved by
    /// sharing slots, a cycle refused. `inputs` gives the inputs their
    /// first values; one that is read and not given is error.Unassigned.
    pub fn compile(b: *const Builder, a: Allocator, inputs: []const struct { Param, f64 }) Error!Program {
        if (b.err) |e| return e;
        const nn = b.nodes.items.len;
        const np = b.names.items.len;
        var code: std.ArrayList(Inst) = .empty;
        errdefer code.deinit(a);
        const slots = try a.alloc(f64, nn + np);
        errdefer a.free(slots);
        @memset(slots, 0);
        const node_slot = try a.alloc(u32, nn);
        errdefer a.free(node_slot);
        const param_slot = try a.alloc(?u32, np);
        errdefer a.free(param_slot);
        @memset(param_slot, null);
        const input = try a.alloc(bool, np);
        errdefer a.free(input);
        for (input, 0..) |*in, i| in.* = b.assignmentOf(@enumFromInt(i)) == null;
        var given = try std.DynamicBitSetUnmanaged.initEmpty(a, np);
        defer given.deinit(a);
        for (inputs) |in| {
            const i = @intFromEnum(in[0].id);
            if (!input[i]) return error.Reassigned;
            slots[nn + i] = in[1];
            given.set(i);
        }
        // Depth first from every node: children (and the assignments of
        // the parameters read) first, so the code is in dependency order.
        const done = try a.alloc(bool, nn);
        defer a.free(done);
        @memset(done, false);
        const state = try a.alloc(State, np);
        defer a.free(state);
        @memset(state, .todo);
        var lw: Lower = .{ .b = b, .a = a, .code = &code, .slots = slots, .node_slot = node_slot, .param_slot = param_slot, .input = input, .given = &given, .done = done, .state = state };
        for (b.assignments.items) |as| _ = try lw.param(as.param);
        for (0..nn) |i| _ = try lw.node(@enumFromInt(i));

        // Dependency analysis: who reads each slot, then per input every
        // instruction reached from its slot.
        const insts = code.items;
        var readers: std.ArrayList(std.ArrayList(u32)) = .empty;
        defer {
            for (readers.items) |*r| r.deinit(a);
            readers.deinit(a);
        }
        try readers.appendNTimes(a, .empty, slots.len);
        for (insts, 0..) |in, k| {
            try readers.items[in.x].append(a, @intCast(k));
            if (@intFromEnum(in.op) >= n_unary and in.y != in.x)
                try readers.items[in.y].append(a, @intCast(k));
        }
        var dep_start = try a.alloc(u32, np + 1);
        errdefer a.free(dep_start);
        var dep_list: std.ArrayList(u32) = .empty;
        errdefer dep_list.deinit(a);
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(a, insts.len);
        defer seen.deinit(a);
        var stack: std.ArrayList(u32) = .empty;
        defer stack.deinit(a);
        for (0..np) |i| {
            dep_start[i] = @intCast(dep_list.items.len);
            if (!input[i]) continue;
            seen.unsetAll();
            stack.clearRetainingCapacity();
            for (readers.items[nn + i].items) |k| try stack.append(a, k);
            const from = dep_list.items.len;
            while (stack.pop()) |k| {
                if (seen.isSet(k)) continue;
                seen.set(k);
                try dep_list.append(a, k);
                for (readers.items[insts[k].dst].items) |r| try stack.append(a, r);
            }
            std.mem.sort(u32, dep_list.items[from..], {}, std.sort.asc(u32));
        }
        dep_start[np] = @intCast(dep_list.items.len);

        var changed = try std.DynamicBitSetUnmanaged.initEmpty(a, np);
        errdefer changed.deinit(a);
        var dirty = try std.DynamicBitSetUnmanaged.initEmpty(a, insts.len);
        errdefer dirty.deinit(a);
        const todo = try a.alloc(u32, insts.len);
        errdefer a.free(todo);
        const code_s = try code.toOwnedSlice(a);
        errdefer a.free(code_s);
        return .{
            .code = code_s,
            .slots = slots,
            .node_slot = node_slot,
            .param_slot = param_slot,
            .input = input,
            .dep_start = dep_start,
            .dep_list = try dep_list.toOwnedSlice(a),
            .changed = changed,
            .dirty = dirty,
            .todo = todo,
        };
    }

    /// Gives input `p` value `v`, to take effect at the next `run` (only
    /// what depends on it is recomputed). error.Reassigned if `p` is
    /// assigned, not an input.
    pub fn set(p: *Program, param: Param, v: f64) error{Reassigned}!void {
        const i = @intFromEnum(param.id);
        if (i >= p.input.len or !p.input[i]) return error.Reassigned;
        const s = p.param_slot[i] orelse @as(u32, @intCast(p.node_slot.len + i));
        if (p.slots[s] == v) return;
        p.slots[s] = v;
        p.changed.set(i);
    }

    /// Recomputes the instructions that depend on the inputs changed since
    /// the last run, in program order.
    pub fn run(p: *Program) Error!void {
        var n: usize = 0;
        var it = p.changed.iterator(.{});
        if (it.next()) |first| {
            p.dirty.unsetAll();
            var i: ?usize = first;
            while (i) |k| : (i = it.next()) {
                for (p.dep_list[p.dep_start[k]..p.dep_start[k + 1]]) |d| p.dirty.set(d);
            }
            var d = p.dirty.iterator(.{});
            while (d.next()) |k| : (n += 1) p.todo[n] = @intCast(k);
        }
        p.changed.unsetAll();
        p.last_ran = n;
        return p.exec(p.todo[0..n]);
    }

    /// Runs every instruction.
    pub fn runAll(p: *Program) Error!void {
        for (p.todo, 0..) |*t, k| t.* = @intCast(k);
        p.changed.unsetAll();
        p.last_ran = p.code.len;
        return p.exec(p.todo);
    }

    /// The dispatch loop: one handler per operation (`inline else`), each
    /// ending in a jump straight to the next instruction's handler.
    fn exec(p: *Program, list: []const u32) Error!void {
        if (list.len == 0) return;
        const s = p.slots;
        const code = p.code;
        var pc: usize = 0;
        var in = code[list[0]];
        const nu = n_unary;
        dispatch: switch (in.op) {
            inline else => |op| {
                const k = @intFromEnum(op);
                const r = if (k < nu)
                    try @call(.always_inline, unary, .{ @as(Unary, @enumFromInt(k)), s[in.x] })
                else
                    try @call(.always_inline, binary, .{ @as(Binary, @enumFromInt(k - nu)), s[in.x], s[in.y] });
                if (!std.math.isFinite(r)) return error.Domain;
                s[in.dst] = r;
                pc += 1;
                if (pc == list.len) return;
                in = code[list[pc]];
                continue :dispatch in.op;
            },
        }
    }

    /// A parameter's value (null: never read nor given).
    pub fn of(p: Program, param: Param) ?f64 {
        const i = @intFromEnum(param.id);
        if (i >= p.param_slot.len) return null;
        return p.slots[p.param_slot[i] orelse return null];
    }

    /// An expression's value (null: built after the program was compiled).
    pub fn get(p: Program, e: Expr) ?f64 {
        const i = @intFromEnum(e.id);
        return if (i < p.node_slot.len) p.slots[p.node_slot[i]] else null;
    }
};

const State = enum(u2) { todo, running, done };

/// The lowering: nodes into instructions, children first.
const Lower = struct {
    b: *const Builder,
    a: Allocator,
    code: *std.ArrayList(Inst),
    slots: []f64,
    node_slot: []u32,
    param_slot: []?u32,
    input: []bool,
    given: *std.DynamicBitSetUnmanaged,
    done: []bool,
    state: []State,

    /// The slot holding parameter `p`'s value.
    fn param(lw: *Lower, p: ParamId) Error!u32 {
        const i = @intFromEnum(p);
        switch (lw.state[i]) {
            .running => return error.Cycle,
            .done => return lw.param_slot[i].?,
            .todo => {},
        }
        lw.state[i] = .running;
        const s: u32 = if (lw.input[i]) blk: {
            if (!lw.given.isSet(i)) return error.Unassigned;
            break :blk @intCast(lw.node_slot.len + i);
        } else try lw.node(lw.b.assignmentOf(p).?);
        lw.param_slot[i] = s;
        lw.state[i] = .done;
        return s;
    }

    /// The slot holding node `id`'s value, its instruction emitted.
    fn node(lw: *Lower, id: NodeId) Error!u32 {
        const i = @intFromEnum(id);
        if (lw.done[i]) return lw.node_slot[i];
        const n = lw.b.nodes.items[i];
        const s: u32 = switch (n) {
            .num => |x| blk: {
                lw.slots[i] = x;
                break :blk @intCast(i);
            },
            .param => |p| try lw.param(p),
            .unary => |u| blk: {
                const x = try lw.node(u.x);
                try lw.code.append(lw.a, .{ .op = opOf(n), .dst = @intCast(i), .x = x, .y = x });
                break :blk @intCast(i);
            },
            .binary => |o| blk: {
                const x = try lw.node(o.x);
                const y = try lw.node(o.y);
                try lw.code.append(lw.a, .{ .op = opOf(n), .dst = @intCast(i), .x = x, .y = y });
                break :blk @intCast(i);
            },
        };
        lw.node_slot[i] = s;
        lw.done[i] = true;
        return s;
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

test "expressions: a change recomputes only what depends on it" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const w = b.param("w");
    const a = b.param("a");
    const h = b.param("h");
    const x = b.param("x");
    const y = b.param("y");
    h.assign(b.div(w.value(), 2)); // 1 instruction, on w
    x.assign(b.mul(h.value(), b.cos(a.value()))); // 2, on w and a
    y.assign(b.mul(h.value(), b.sin(a.value()))); // 2, on w and a
    const area = b.mul(w.value(), h.value()); // 1, on w
    var p = try Program.compile(&b, ga, &.{ .{ w, 60 }, .{ a, 0 } });
    defer p.deinit(ga);
    try p.runAll();
    try std.testing.expectEqual(@as(usize, 6), p.code.len);
    try std.testing.expectEqual(@as(f64, 30), p.of(x).?);
    try std.testing.expectEqual(@as(f64, 1800), p.get(area).?);
    // a changed: its four instructions only.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 30), p.of(y).?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0), p.of(x).?, 1e-12);
    // Set to what it is: nothing runs.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 0), p.last_ran);
    // w changed: all but the cosine and sine of a.
    try p.set(w, 100);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 5000), p.get(area).?);
    try std.testing.expectError(error.Reassigned, p.set(h, 1));
}

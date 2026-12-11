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
//!     defer v.deinit();
//!     v.of(d)                                 // 67.08…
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
//! or lowering what reads it fails (`error.Unassigned`). Values are `f64`
//! for now; other types (text, booleans, errors, ranges for sheets) are to
//! come. Angles are degrees (`sin`, `cos`, `tan` take them; `asin`, `acos`,
//! `atan`, `atan2` give them); lengths are the caller's unit.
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
    /// expression or a number). Building code: a second assignment, or one
    /// that would read itself, is kept as the builder's failure.
    pub fn assign(p: Param, e: anytype) void {
        const x = p.b.expr(e);
        if (p.b.assignmentOf(p.id) != null) return p.b.fail(error.Reassigned);
        p.b.assignTo(p.id, x.id) catch |err| p.b.fail(err);
    }

    /// Replaces (or makes) this parameter's assignment, at run time: a
    /// formula edited. error.Cycle (nothing changed) if `e` reads it.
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
};

pub const Builder = struct {
    gpa: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    /// Per parameter, the expression assigned to it (null: an input).
    assigned: std.ArrayList(?NodeId) = .empty,
    /// The parameters whose assignment changed, in order (`Program.lower`
    /// reads on from where it was).
    edits: std.ArrayList(ParamId) = .empty,
    err: ?Error = null,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        for (b.names.items) |n| b.gpa.free(n);
        b.names.deinit(b.gpa);
        b.nodes.deinit(b.gpa);
        b.assigned.deinit(b.gpa);
        b.edits.deinit(b.gpa);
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
        b.assigned.append(b.gpa, null) catch |e| {
            b.gpa.free(copy);
            b.fail(e);
            return .{ .b = b, .id = id };
        };
        b.names.append(b.gpa, copy) catch |e| {
            b.gpa.free(copy);
            _ = b.assigned.pop();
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
        const i = @intFromEnum(p);
        return if (i < b.assigned.items.len) b.assigned.items[i] else null;
    }

    /// Whether `p` is an input (no assignment gives it its value).
    pub fn isInput(b: *const Builder, p: Param) bool {
        return b.assignmentOf(p.id) == null;
    }

    fn assignTo(b: *Builder, p: ParamId, x: NodeId) Error!void {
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
                .num => {},
                .param => |q| {
                    if (q == p) return true;
                    if (b.assignmentOf(q)) |y| try stack.append(b.gpa, y);
                },
                .unary => |u| try stack.append(b.gpa, u.x),
                .binary => |o| {
                    try stack.append(b.gpa, o.x);
                    try stack.append(b.gpa, o.y);
                },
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

/// One instruction: `slots[dst] = op(slots[x], slots[y])` (`y` unused by a
/// unary op or a copy).
pub const Inst = struct { op: Op, dst: u32, x: u32, y: u32 };

const n_unary = std.meta.fieldNames(Unary).len;
const n_binary = std.meta.fieldNames(Binary).len;

/// The bytecode's operations: the unary ones, the binary ones, then `copy`
/// (an assignment: a parameter's slot given an expression's value).
pub const Op = blk: {
    const u = std.meta.fieldNames(Unary);
    const bi = std.meta.fieldNames(Binary);
    var names: [u.len + bi.len + 1][]const u8 = undefined;
    var values: [u.len + bi.len + 1]u8 = undefined;
    for (u, 0..) |f, i| names[i] = f;
    for (bi, 0..) |f, i| names[u.len + i] = f;
    names[u.len + bi.len] = "copy";
    for (&values, 0..) |*v, i| v.* = i;
    break :blk @Enum(u8, .exhaustive, &names, &values);
};

fn opOf(n: Node) Op {
    return switch (n) {
        .unary => |u| @enumFromInt(@intFromEnum(u.op)),
        .binary => |o| @enumFromInt(n_unary + @as(usize, @intFromEnum(o.op))),
        else => unreachable,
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
    slots: std.ArrayList(f64) = .empty,
    /// Per slot, the instructions reading it.
    readers: std.ArrayList(std.ArrayList(u32)) = .empty,
    /// Per node lowered, its slot.
    node_slot: std.ArrayList(u32) = .empty,
    /// Per parameter, its slot, whether it has a value, and its copy.
    param_slot: std.ArrayList(?u32) = .empty,
    known: std.ArrayList(bool) = .empty,
    copy: std.ArrayList(?u32) = .empty,
    /// How much of the builder has been lowered.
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
        inline for (.{ &p.code, &p.live, &p.slots, &p.readers, &p.node_slot, &p.param_slot, &p.known, &p.copy, &p.roots, &p.mark, &p.order, &p.walk }) |l| l.deinit(a);
    }

    fn newSlot(p: *Program, v: f64) Allocator.Error!u32 {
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
        const s = try p.newSlot(0);
        p.param_slot.items[i] = s;
        return s;
    }

    fn addInst(p: *Program, in: Inst) Allocator.Error!u32 {
        const k: u32 = @intCast(p.code.items.len);
        try p.code.append(p.gpa, in);
        try p.live.append(p.gpa, true);
        try p.mark.append(p.gpa, 0);
        try p.readers.items[in.x].append(p.gpa, k);
        if (isBinary(in.op) and in.y != in.x) try p.readers.items[in.y].append(p.gpa, k);
        try p.roots.append(p.gpa, k);
        return k;
    }

    fn isBinary(op: Op) bool {
        const k = @intFromEnum(op);
        return k >= n_unary and k < n_unary + n_binary;
    }

    fn unread(p: *Program, slot: u32, k: u32) void {
        const r = &p.readers.items[slot];
        for (r.items, 0..) |x, i| if (x == k) {
            _ = r.swapRemove(i);
            return;
        };
    }

    /// Lowers what `b` gained or changed since the last call: new nodes
    /// (each an instruction, or a slot), then edited assignments (each a
    /// copy made, re-pointed or dropped). What it adds or edits runs at the
    /// next `run`. error.Unassigned if a new node reads an input with no
    /// value.
    pub fn lower(p: *Program, b: *const Builder) Error!void {
        if (b.err) |e| return e;
        const first = p.node_slot.items.len;
        if (b.names.items.len > 0) _ = try p.paramSlot(b.names.items.len - 1);
        for (b.nodes.items[first..], first..) |n, i| {
            const s: u32 = switch (n) {
                .num => |x| try p.newSlot(x),
                .param => |q| try p.paramSlot(@intFromEnum(q)),
                .unary => |u| blk: {
                    const s = try p.newSlot(0);
                    const x = p.node_slot.items[@intFromEnum(u.x)];
                    _ = try p.addInst(.{ .op = opOf(n), .dst = s, .x = x, .y = x });
                    break :blk s;
                },
                .binary => |o| blk: {
                    const s = try p.newSlot(0);
                    _ = try p.addInst(.{ .op = opOf(n), .dst = s, .x = p.node_slot.items[@intFromEnum(o.x)], .y = p.node_slot.items[@intFromEnum(o.y)] });
                    break :blk s;
                },
            };
            _ = i;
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
                p.copy.items[i] = try p.addInst(.{ .op = .copy, .dst = dst, .x = from, .y = from });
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

    /// Gives input `param` value `v`; what reads it runs at the next `run`
    /// (nothing, if `v` is what it has). error.Reassigned if an assignment
    /// gives it its value.
    pub fn set(p: *Program, param: Param, v: f64) Error!void {
        const i = @intFromEnum(param.id);
        const s = try p.paramSlot(i);
        if (p.copy.items[i]) |k| if (p.live.items[k]) return error.Reassigned;
        if (p.known.items[i] and p.slots.items[s] == v) return;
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
    /// the order reversed puts every instruction after its operands).
    pub fn run(p: *Program) Error!void {
        defer p.roots.clearRetainingCapacity();
        p.order.clearRetainingCapacity();
        p.epoch +%= 1;
        if (p.epoch == 0) {
            @memset(p.mark.items, 0);
            p.epoch = 1;
        }
        const gray = 2 * p.epoch;
        const black = gray + 1;
        // (epochs wrap after 2^31 runs: the marks are cleared above.)
        if (gray < 2) unreachable;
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
                    if (mark[r] == gray) {
                        p.walk.clearRetainingCapacity();
                        return error.Cycle;
                    }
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
        p.exec(p.order.items) catch |e| {
            // Not done: all of it runs again next time.
            p.roots.clearRetainingCapacity();
            try p.roots.appendSlice(p.gpa, p.order.items);
            return e;
        };
    }

    /// Runs every instruction in use.
    pub fn runAll(p: *Program) Error!void {
        p.roots.clearRetainingCapacity();
        for (p.live.items, 0..) |l, k| if (l) try p.roots.append(p.gpa, @intCast(k));
        return p.run();
    }

    /// The dispatch loop: one handler per operation (`inline else`), each
    /// ending in a jump straight to the next instruction's handler.
    fn exec(p: *Program, list: []const u32) Error!void {
        if (list.len == 0) return;
        const s = p.slots.items;
        const code = p.code.items;
        var pc: usize = 0;
        var in = code[list[0]];
        dispatch: switch (in.op) {
            inline else => |op| {
                const k = @intFromEnum(op);
                const r = if (k < n_unary)
                    try @call(.always_inline, unary, .{ @as(Unary, @enumFromInt(k)), s[in.x] })
                else if (k < n_unary + n_binary)
                    try @call(.always_inline, binary, .{ @as(Binary, @enumFromInt(k - n_unary)), s[in.x], s[in.y] })
                else
                    s[in.x];
                if (!std.math.isFinite(r)) return error.Domain;
                s[in.dst] = r;
                pc += 1;
                if (pc == list.len) return;
                in = code[list[pc]];
                continue :dispatch in.op;
            },
        }
    }

    /// A parameter's value (null: none yet).
    pub fn of(p: *const Program, param: Param) ?f64 {
        const i = @intFromEnum(param.id);
        if (i >= p.param_slot.items.len) return null;
        return p.slots.items[p.param_slot.items[i] orelse return null];
    }

    /// An expression's value (null: not lowered yet).
    pub fn get(p: *const Program, e: Expr) ?f64 {
        const i = @intFromEnum(e.id);
        return if (i < p.node_slot.items.len) p.slots.items[p.node_slot.items[i]] else null;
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
    defer v.deinit();
    try std.testing.expectEqual(@as(f64, 30), v.of(h).?);
    try std.testing.expectApproxEqAbs(@sqrt(60.0 * 60.0 + 30.0 * 30.0), v.of(d).?, 1e-12);
    // The same name is the same parameter.
    try std.testing.expectEqual(w.id, b.param("w").id);
    // Degrees.
    const a = b.param("a");
    a.assign(b.atan2(h.value(), w.value()));
    var v2 = try b.evaluate(ga, &.{.{ w, 1 }});
    defer v2.deinit();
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
    h.assign(b.div(w.value(), 2)); // div, copy: on w
    x.assign(b.mul(h.value(), b.cos(a.value()))); // cos, mul, copy
    y.assign(b.mul(h.value(), b.sin(a.value()))); // sin, mul, copy
    const area = b.mul(w.value(), h.value()); // mul: on w
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(w, 60);
    try p.set(a, 0);
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 9), p.code.items.len);
    try std.testing.expectEqual(@as(usize, 9), p.last_ran);
    try std.testing.expectEqual(@as(f64, 30), p.of(x).?);
    try std.testing.expectEqual(@as(f64, 1800), p.get(area).?);
    // a changed: cos, sin, both muls and copies.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 6), p.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 30), p.of(y).?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0), p.of(x).?, 1e-12);
    // Set to what it is: nothing runs.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 0), p.last_ran);
    // w changed: all but the cosine and sine of a.
    try p.set(w, 100);
    try p.run();
    try std.testing.expectEqual(@as(usize, 7), p.last_ran);
    try std.testing.expectEqual(@as(f64, 5000), p.get(area).?);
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
    try std.testing.expectEqual(@as(f64, 30), p.of(h).?);
    // A new parameter and a formula over it, entered while running: only
    // the new instructions run.
    const d = b.param("d");
    try d.reassign(b.mul(h.value(), 3));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 2), p.last_ran);
    try std.testing.expectEqual(@as(f64, 90), p.of(d).?);
    // h's formula edited: h and what reads it, d, run again.
    try h.reassign(b.sub(w.value(), 10));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 50), p.of(h).?);
    try std.testing.expectEqual(@as(f64, 150), p.of(d).?);
    // w no longer reaches the old formula's node: changing w runs the new
    // one, h, d (the old w / 2 still reads w: dead, kept until compaction).
    try p.set(w, 20);
    try p.run();
    try std.testing.expectEqual(@as(f64, 30), p.of(d).?);
    // A formula reading itself is refused, nothing changed.
    try std.testing.expectError(error.Cycle, h.reassign(b.add(d.value(), 1)));
    try std.testing.expect(b.err == null);
    // h becomes an input, keeping its value; then given a new one.
    try h.unassign();
    try p.lower(&b);
    try std.testing.expectEqual(@as(f64, 10), p.of(h).?);
    try p.set(h, 7);
    try p.run();
    // d's mul and copy, and the refused formula's d + 1 (built, so lowered;
    // nothing reads it: garbage until compaction).
    try std.testing.expectEqual(@as(usize, 3), p.last_ran);
    try std.testing.expectEqual(@as(f64, 21), p.of(d).?);
}

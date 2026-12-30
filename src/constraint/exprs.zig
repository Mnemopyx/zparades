//! A table of expressions held by ID (the owner, 2026-12-07: "an
//! expression type that may eventually hold the evaluation and reference
//! graph"). Each entry has a name (or none), its text (`expr.zig`'s
//! syntax), and its references, resolved when the text is set: to another
//! entry by its ID, or to something outside the table (a sheet's cell, an
//! object's parameter) by the handle the caller's `Outside.find` gives.
//! Names are looked up once, then held by ID; a reference that would close
//! a cycle is refused when it is made, so evaluation never meets one.
//!
//! Evaluation is pulled: `value(id)` evaluates what it needs, memoised for
//! one revision of the caller's data (`rev`), so a change anywhere (a cell
//! edited) is seen on the next revision without a dependency walk.
//! `dependents` answers the other way (what would change), for showing it.
//! `resolver` serves the topology builder's values (`topo.builder.Value`).

const std = @import("std");
const expr = @import("expr.zig");
const topo = @import("zparades_2d");

const Allocator = std.mem.Allocator;
pub const ExprId = topo.builder.ExprId;

pub const Error = expr.Error || Allocator.Error || error{
    /// No entry has that ID.
    NoSuchExpr,
    /// Another entry has that name.
    NameTaken,
};

/// What a name in a text refers to.
pub const Ref = union(enum) {
    entry: ExprId,
    /// The caller's handle for something outside the table.
    outside: u32,
};

/// Values from outside the table: `find` turns a name (`fasteners.M3.d`:
/// names may be dotted) into a handle once, `value` gives its value now.
pub const Outside = struct {
    ctx: ?*const anyopaque = null,
    find: ?*const fn (ctx: ?*const anyopaque, name: []const u8) ?u32 = null,
    value: ?*const fn (ctx: ?*const anyopaque, handle: u32) ?f64 = null,

    pub const none: Outside = .{};
};

pub const Entry = struct {
    name: []const u8 = "",
    text: []const u8,
    /// Each name in the text, with what it refers to.
    names: []const []const u8 = &.{},
    refs: []const Ref = &.{},
    removed: bool = false,
};

pub const Table = struct {
    entries: std.ArrayList(Entry) = .empty,
    /// The memo: each entry's value at revision `memo_rev`.
    memo: std.ArrayList(?f64) = .empty,
    memo_rev: u64 = std.math.maxInt(u64),

    pub fn deinit(t: *Table, a: Allocator) void {
        for (t.entries.items) |e| {
            a.free(e.name);
            freeResolved(a, e);
        }
        t.entries.deinit(a);
        t.memo.deinit(a);
    }

    /// Adds an entry (`name` empty: unnamed), its references resolved.
    pub fn add(t: *Table, a: Allocator, name: []const u8, text: []const u8, out: Outside) Error!ExprId {
        if (name.len > 0) {
            if (!expr.validName(name)) return error.Syntax;
            if (t.find(name) != null) return error.NameTaken;
        }
        const id: ExprId = @fromBackingInt(@intCast(t.entries.items.len));
        var e: Entry = .{ .name = try a.dupe(u8, name), .text = "" };
        errdefer a.free(e.name);
        try t.resolve(a, &e, id, text, out);
        errdefer freeResolved(a, e);
        try t.entries.append(a, e);
        t.memo_rev = std.math.maxInt(u64);
        return id;
    }

    /// Sets entry `id`'s text, its references resolved again (refused,
    /// and the entry left as it was, if a name is unknown or would close a
    /// cycle).
    pub fn set(t: *Table, a: Allocator, id: ExprId, text: []const u8, out: Outside) Error!void {
        const e = t.get(id) orelse return error.NoSuchExpr;
        var n = e.*;
        try t.resolve(a, &n, id, text, out);
        freeResolved(a, e.*);
        e.* = n;
        t.memo_rev = std.math.maxInt(u64);
    }

    pub fn get(t: *Table, id: ExprId) ?*Entry {
        const i = @backingInt(id);
        if (i >= t.entries.items.len or t.entries.items[i].removed) return null;
        return &t.entries.items[i];
    }

    /// The entry named `name`.
    pub fn find(t: *const Table, name: []const u8) ?ExprId {
        for (t.entries.items, 0..) |e, i| {
            if (!e.removed and e.name.len > 0 and std.mem.eql(u8, e.name, name)) return @fromBackingInt(@intCast(i));
        }
        return null;
    }

    fn freeResolved(a: Allocator, e: Entry) void {
        a.free(e.text);
        a.free(e.names);
        a.free(e.refs);
    }

    /// Gives `e` its own copy of `text_in` (trimmed), the names in it
    /// (slices of that copy) and what each refers to; `e` is left as it
    /// was when refused.
    fn resolve(t: *Table, a: Allocator, e: *Entry, self: ExprId, text_in: []const u8, out: Outside) Error!void {
        const text = try a.dupe(u8, std.mem.trim(u8, text_in, " "));
        errdefer a.free(text);
        var names: std.ArrayList([]const u8) = .empty;
        errdefer names.deinit(a);
        try namesIn(a, text, &names);
        const refs = try a.alloc(Ref, names.items.len);
        errdefer a.free(refs);
        for (names.items, refs) |nm, *r| {
            if (t.find(nm)) |id| {
                if (id == self or t.reaches(id, self)) return error.Cycle;
                r.* = .{ .entry = id };
            } else if (out.find) |f| {
                r.* = .{ .outside = f(out.ctx, nm) orelse return error.UnknownName };
            } else return error.UnknownName;
        }
        // The text must read (its names are known now).
        _ = expr.eval(text, .{ .ctx = undefined, .get = struct {
            fn g(_: *const anyopaque, _: []const u8, _: u8) expr.Error!?f64 {
                return 1;
            }
        }.g }) catch |err| switch (err) {
            error.Domain => {},
            else => return err,
        };
        e.text = text;
        e.names = try names.toOwnedSlice(a);
        e.refs = refs;
    }

    /// Whether entry `from` depends on `to`, directly or through others.
    pub fn reaches(t: *const Table, from: ExprId, to: ExprId) bool {
        const i = @backingInt(from);
        if (i >= t.entries.items.len) return false;
        for (t.entries.items[i].refs) |r| switch (r) {
            .entry => |id| if (id == to or t.reaches(id, to)) return true,
            .outside => {},
        };
        return false;
    }

    /// The entries that use `id`, directly or through others (what would
    /// change with it), into `out`.
    pub fn dependents(t: *const Table, a: Allocator, id: ExprId, out: *std.ArrayList(ExprId)) Allocator.Error!void {
        for (t.entries.items, 0..) |e, i| {
            const me: ExprId = @fromBackingInt(@intCast(i));
            if (!e.removed and me != id and t.reaches(me, id)) try out.append(a, me);
        }
    }

    /// Entry `id`'s value at revision `rev` of the caller's data.
    pub fn value(t: *Table, a: Allocator, id: ExprId, out: Outside, rev: u64) Error!f64 {
        if (t.memo_rev != rev or t.memo.items.len != t.entries.items.len) {
            try t.memo.resize(a, t.entries.items.len);
            @memset(t.memo.items, null);
            t.memo_rev = rev;
        }
        const i = @backingInt(id);
        if (i >= t.entries.items.len or t.entries.items[i].removed) return error.NoSuchExpr;
        if (t.memo.items[i]) |v| return v;
        const Ctx = struct {
            t: *Table,
            a: Allocator,
            e: Entry,
            out: Outside,
            rev: u64,
            fn g(c: *const anyopaque, name: []const u8, _: u8) expr.Error!?f64 {
                const x: *const @This() = @ptrCast(@alignCast(c));
                for (x.e.names, x.e.refs) |n, r| if (std.mem.eql(u8, n, name)) return switch (r) {
                    .entry => |d| x.t.value(x.a, d, x.out, x.rev) catch |err| switch (err) {
                        error.OutOfMemory, error.NoSuchExpr, error.NameTaken => error.UnknownName,
                        else => |ee| ee,
                    },
                    .outside => |h| (if (x.out.value) |f| f(x.out.ctx, h) else null) orelse error.UnknownName,
                };
                return null;
            }
        };
        const ctx: Ctx = .{ .t = t, .a = a, .e = t.entries.items[i], .out = out, .rev = rev };
        const v = try expr.eval(ctx.e.text, .{ .ctx = &ctx, .get = Ctx.g });
        t.memo.items[i] = v;
        return v;
    }

    /// The topology builder's values from this table at revision `rev`
    /// (an expression that fails to evaluate is unresolved). `r` lives as
    /// long as the resolver is used.
    pub fn resolver(r: *const Resolving) topo.builder.Resolver {
        return .{ .ctx = r, .lookup = Resolving.lookup };
    }
};

/// What `Table.resolver` serves from.
pub const Resolving = struct {
    t: *Table,
    a: Allocator,
    out: Outside = .none,
    rev: u64 = 0,

    fn lookup(ctx: ?*const anyopaque, id: ExprId) ?f64 {
        const r: *const Resolving = @ptrCast(@alignCast(ctx.?));
        return r.t.value(r.a, id, r.out, r.rev) catch null;
    }
};

/// The names a text uses (not functions' names), each once, in order.
fn namesIn(a: Allocator, s: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (std.ascii.isDigit(c) or (c == '.' and i + 1 < s.len and std.ascii.isDigit(s[i + 1]))) {
            // A number, its exponent too.
            while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == '.')) i += 1;
            if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
                i += 1;
                if (i < s.len and (s[i] == '-' or s[i] == '+')) i += 1;
                while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
            }
            continue;
        }
        if (std.ascii.isAlphabetic(c) or c == '_') {
            const start = i;
            while (i < s.len and expr.nameChar(s, i)) i += 1;
            const name = s[start..i];
            var j = i;
            while (j < s.len and s[j] == ' ') j += 1;
            const call = j < s.len and s[j] == '(';
            if (!call) {
                for (out.items) |n| {
                    if (std.mem.eql(u8, n, name)) break;
                } else try out.append(a, name);
            }
            continue;
        }
        i += 1;
    }
}

const testing = std.testing;

test "exprs: entries by name and ID, pulled and memoised per revision, cycles refused" {
    @import("test_reader.zig").use();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Outside: one sheet cell, `bolts.M3.d`.
    const Cells = struct {
        d: f64 = 3,
        fn find(_: ?*const anyopaque, name: []const u8) ?u32 {
            return if (std.mem.eql(u8, name, "bolts.M3.d")) 0 else null;
        }
        fn value(ctx: ?*const anyopaque, h: u32) ?f64 {
            const c: *const @This() = @ptrCast(@alignCast(ctx.?));
            return if (h == 0) c.d else null;
        }
    };
    var cells: Cells = .{};
    const out: Outside = .{ .ctx = &cells, .find = Cells.find, .value = Cells.value };
    var t: Table = .{};
    const clear = try t.add(a, "clear", "bolts.M3.d + 0.4", out);
    const hole = try t.add(a, "", "2 * clear", out);
    try testing.expectApproxEqAbs(@as(f64, 6.8), try t.value(a, hole, out, 1), 1e-12);
    // The cell changes: seen at the next revision, not before.
    cells.d = 4;
    try testing.expectApproxEqAbs(@as(f64, 6.8), try t.value(a, hole, out, 1), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 8.8), try t.value(a, hole, out, 2), 1e-12);
    // What would change with `clear`.
    var deps: std.ArrayList(ExprId) = .empty;
    try t.dependents(a, clear, &deps);
    try testing.expectEqualSlices(ExprId, &.{hole}, deps.items);
    // A cycle is refused, and the entry kept as it was.
    const w = try t.add(a, "w", "10", out);
    _ = try t.add(a, "h", "w / 2", out);
    try testing.expectError(error.Cycle, t.set(a, w, "h + 1", out));
    try testing.expectError(error.Cycle, t.set(a, w, "w", out));
    try testing.expectEqualStrings("10", t.get(w).?.text);
    try testing.expectError(error.UnknownName, t.add(a, "", "nobody * 2", out));
    try testing.expectError(error.NameTaken, t.add(a, "w", "1", out));
}

test "exprs: the topology builder's values come from the table" {
    @import("test_reader.zig").use();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Table = .{};
    const width = try t.add(a, "width", "20", .none);
    const half = try t.add(a, "", "width / 2", .none);
    var rs: Resolving = .{ .t = &t, .a = a, .rev = 1 };
    var b: topo.Builder = .init(a, 0);
    const p = try b.moveTo(.at(0, 0)).lineTo(.{ .x = .ref(width), .y = .of(0) })
        .lineTo(.{ .x = .ref(width), .y = .ref(half) }).lineTo(.{ .x = .of(0), .y = .ref(half) }).close().path();
    try testing.expectApproxEqAbs(@as(f64, 200), (try p.wire(a, Table.resolver(&rs))).signedArea(), 1e-12);
    try t.set(a, width, "30", .none);
    rs.rev = 2;
    try testing.expectApproxEqAbs(@as(f64, 450), (try p.wire(a, Table.resolver(&rs))).signedArea(), 1e-12);
}

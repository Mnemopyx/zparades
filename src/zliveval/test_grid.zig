//! A small grid provider for zliveval's tests: rows and columns are
//! tracks with IDs, a cell's reference is its row's and column's IDs (so a
//! cell follows its tracks when rows are inserted or deleted), a range's
//! is an interned pair of corner cells. Addresses are A1-style, `$` kept.
//! What Graven's `lib/core` does at scale, at its simplest.

const std = @import("std");
const live = @import("root.zig");

const Allocator = std.mem.Allocator;
const Ref = live.Ref;
const RefFlags = live.RefFlags;

const range_bit: u64 = 1 << 63;

pub const Grid = struct {
    gpa: Allocator,
    rows: std.ArrayList(u32) = .empty,
    cols: std.ArrayList(u32) = .empty,
    next_track: u32 = 1,
    values: std.AutoHashMapUnmanaged(Ref, live.Value) = .empty,
    ranges: std.ArrayList([2]Ref) = .empty,
    watched: std.AutoHashMapUnmanaged(Ref, void) = .empty,
    /// What formulas wrote back.
    written: std.AutoHashMapUnmanaged(Ref, f64) = .empty,

    pub fn init(gpa: Allocator, n_rows: usize, n_cols: usize) Allocator.Error!Grid {
        var g: Grid = .{ .gpa = gpa };
        for (0..n_rows) |_| try g.rows.append(gpa, g.newTrack());
        for (0..n_cols) |_| try g.cols.append(gpa, g.newTrack());
        return g;
    }

    pub fn deinit(g: *Grid) void {
        g.rows.deinit(g.gpa);
        g.cols.deinit(g.gpa);
        g.values.deinit(g.gpa);
        g.ranges.deinit(g.gpa);
        g.watched.deinit(g.gpa);
        g.written.deinit(g.gpa);
    }

    fn newTrack(g: *Grid) u32 {
        g.next_track += 1;
        return g.next_track;
    }

    pub fn provider(g: *Grid) live.Provider {
        return .{ .ctx = g, .vt = &vt };
    }

    pub fn cell(g: *const Grid, row: usize, col: usize) Ref {
        return cellRef(g.rows.items[row], g.cols.items[col]);
    }

    fn cellRef(row_id: u32, col_id: u32) Ref {
        return @enumFromInt((@as(u64, row_id) << 32) | col_id);
    }

    pub fn set(g: *Grid, row: usize, col: usize, v: f64) Allocator.Error!Ref {
        const r = g.cell(row, col);
        try g.values.put(g.gpa, r, .{ .num = v });
        return r;
    }

    pub fn insertRow(g: *Grid, at: usize) Allocator.Error!void {
        try g.rows.insert(g.gpa, at, g.newTrack());
    }

    pub fn deleteRow(g: *Grid, at: usize) void {
        _ = g.rows.orderedRemove(at);
    }

    /// A cell's position now (null: a track of it is gone).
    fn pos(g: *const Grid, r: Ref) ?[2]usize {
        const x = @intFromEnum(r);
        const rid: u32 = @intCast(x >> 32);
        const cid: u32 = @truncate(x);
        const ri = std.mem.indexOfScalar(u32, g.rows.items, rid) orelse return null;
        const ci = std.mem.indexOfScalar(u32, g.cols.items, cid) orelse return null;
        return .{ ri, ci };
    }

    fn isRangeRef(r: Ref) bool {
        return @intFromEnum(r) & range_bit != 0;
    }

    fn rangeRef(g: *Grid, a: Ref, b: Ref) Allocator.Error!Ref {
        for (g.ranges.items, 0..) |rr, i| if (rr[0] == a and rr[1] == b) return @enumFromInt(range_bit | i);
        try g.ranges.append(g.gpa, .{ a, b });
        return @enumFromInt(range_bit | (g.ranges.items.len - 1));
    }

    /// A range's corners' positions now, ordered (null: gone).
    fn box(g: *const Grid, r: Ref) ?[4]usize {
        const c = g.ranges.items[@intCast(@intFromEnum(r) & ~range_bit)];
        const a = g.pos(c[0]) orelse return null;
        const b = g.pos(c[1]) orelse return null;
        return .{ @min(a[0], b[0]), @min(a[1], b[1]), @max(a[0], b[0]), @max(a[1], b[1]) };
    }

    fn ctxOf(ctx: *anyopaque) *Grid {
        return @ptrCast(@alignCast(ctx));
    }

    const vt: live.Provider.VTable = .{
        .resolve = resolve,
        .print = print,
        .typeOf = typeOf,
        .read = read,
        .write = write,
        .isRange = isRange,
        .extent = extent,
        .items = items,
        .covering = covering,
        .step = step,
        .watch = watch,
    };

    /// `$A$1`-style: letters, digits, either part with `$`.
    fn address(g: *const Grid, s: []const u8, at: *usize, abs_col: *bool, abs_row: *bool) ?Ref {
        var i = at.*;
        abs_col.* = i < s.len and s[i] == '$';
        if (abs_col.*) i += 1;
        var col: usize = 0;
        const c0 = i;
        while (i < s.len and std.ascii.isUpper(s[i])) : (i += 1) col = col * 26 + (s[i] - 'A' + 1);
        if (i == c0) return null;
        abs_row.* = i < s.len and s[i] == '$';
        if (abs_row.*) i += 1;
        var row: usize = 0;
        const r0 = i;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) row = row * 10 + (s[i] - '0');
        if (i == r0 or row == 0) return null;
        // Not part of a longer name.
        if (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_' or s[i] == '(')) return null;
        if (row > g.rows.items.len or col > g.cols.items.len) return null;
        at.* = i;
        return g.cell(row - 1, col - 1);
    }

    fn resolve(ctx: *anyopaque, s: []const u8) ?live.Provider.Found {
        const g = ctxOf(ctx);
        var i: usize = 0;
        var fl: [4]bool = @splat(false);
        const a = g.address(s, &i, &fl[0], &fl[1]) orelse return null;
        if (i < s.len and s[i] == ':') {
            var j = i + 1;
            if (g.address(s, &j, &fl[2], &fl[3])) |b| {
                const r = g.rangeRef(a, b) catch return null;
                return .{ .ref = r, .len = j, .flags = .{ .abs_col = fl[0], .abs_row = fl[1], .abs_col2 = fl[2], .abs_row2 = fl[3] } };
            }
        }
        return .{ .ref = a, .len = i, .flags = .{ .abs_col = fl[0], .abs_row = fl[1] } };
    }

    fn printCell(g: *const Grid, r: Ref, abs_col: bool, abs_row: bool, out: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void {
        const p = g.pos(r) orelse return out.appendSlice(gpa, "#REF!");
        if (abs_col) try out.append(gpa, '$');
        var letters: [8]u8 = undefined;
        var n: usize = 0;
        var c = p[1] + 1;
        while (c > 0) : (c = (c - 1) / 26) {
            letters[n] = @intCast('A' + (c - 1) % 26);
            n += 1;
        }
        while (n > 0) {
            n -= 1;
            try out.append(gpa, letters[n]);
        }
        if (abs_row) try out.append(gpa, '$');
        try out.print(gpa, "{d}", .{p[0] + 1});
    }

    fn print(ctx: *anyopaque, r: Ref, f: RefFlags, out: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void {
        const g = ctxOf(ctx);
        if (!isRangeRef(r)) return g.printCell(r, f.abs_col, f.abs_row, out, gpa);
        const c = g.ranges.items[@intCast(@intFromEnum(r) & ~range_bit)];
        if (g.box(r) == null) return out.appendSlice(gpa, "#REF!");
        try g.printCell(c[0], f.abs_col, f.abs_row, out, gpa);
        try out.append(gpa, ':');
        try g.printCell(c[1], f.abs_col2, f.abs_row2, out, gpa);
    }

    fn typeOf(_: *anyopaque, _: Ref) live.Type {
        return .any;
    }

    fn read(ctx: *anyopaque, r: Ref) live.Value {
        const g = ctxOf(ctx);
        if (g.pos(r) == null) return .{ .err = .ref };
        return g.values.get(r) orelse .{ .num = 0 };
    }

    fn write(ctx: *anyopaque, r: Ref, v: live.Value) void {
        const g = ctxOf(ctx);
        g.written.put(g.gpa, r, v.number() orelse std.math.nan(f64)) catch {};
    }

    fn isRange(_: *anyopaque, r: Ref) bool {
        return isRangeRef(r);
    }

    fn extent(ctx: *anyopaque, r: Ref) ?live.Extent {
        const g = ctxOf(ctx);
        if (!isRangeRef(r)) return if (g.pos(r) != null) .{ .origin = r, .rows = 1, .cols = 1 } else null;
        const b = g.box(r) orelse return null;
        return .{ .origin = g.cell(b[0], b[1]), .rows = @intCast(b[2] - b[0] + 1), .cols = @intCast(b[3] - b[1] + 1) };
    }

    fn items(ctx: *anyopaque, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void {
        const g = ctxOf(ctx);
        const b = g.box(r) orelse return;
        for (b[0]..b[2] + 1) |ri| for (b[1]..b[3] + 1) |ci| {
            try out.append(gpa, g.cell(ri, ci));
        };
    }

    fn covering(ctx: *anyopaque, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void {
        const g = ctxOf(ctx);
        const p = g.pos(r) orelse return;
        var it = g.watched.keyIterator();
        while (it.next()) |rr| {
            const b = g.box(rr.*) orelse continue;
            if (p[0] >= b[0] and p[0] <= b[2] and p[1] >= b[1] and p[1] <= b[3]) try out.append(gpa, rr.*);
        }
    }

    fn step(ctx: *anyopaque, r: Ref, rows: i64, cols: i64) ?Ref {
        const g = ctxOf(ctx);
        const p = g.pos(r) orelse return null;
        const ri = @as(i64, @intCast(p[0])) + rows;
        const ci = @as(i64, @intCast(p[1])) + cols;
        if (ri < 0 or ci < 0 or ri >= g.rows.items.len or ci >= g.cols.items.len) return null;
        return g.cell(@intCast(ri), @intCast(ci));
    }

    fn watch(ctx: *anyopaque, r: Ref, on: bool) Allocator.Error!void {
        const g = ctxOf(ctx);
        if (on) try g.watched.put(g.gpa, r, {}) else _ = g.watched.remove(r);
    }
};

test "an expression saved on its own and read into another builder" {
    const gpa = std.testing.allocator;
    var b: live.Builder = .init(gpa);
    defer b.deinit();
    const r1: live.Ref = @enumFromInt(7);
    const r2: live.Ref = @enumFromInt(9);
    const e = b.add(b.add(b.mul(b.refValue(r1, .{ .abs_col = true }), 2.0), b.param("k").value()), b.sum(&.{b.range(r2, .{})}));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try b.saveExpr(gpa, e, &out);
    var c: live.Builder = .init(gpa);
    defer c.deinit();
    _ = c.param("other");
    const f = try c.loadExpr(out.items);
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(gpa);
    try c.saveExpr(gpa, f, &again);
    try std.testing.expectEqualSlices(u8, out.items, again.items);
    try std.testing.expect(c.ref_params.get(r1) != null);
}

test "references in a saved expression rewritten in place" {
    const gpa = std.testing.allocator;
    var b: live.Builder = .init(gpa);
    defer b.deinit();
    const r1: live.Ref = @enumFromInt(7);
    const r2: live.Ref = @enumFromInt(9);
    const e = b.add(b.add(b.mul(b.refValue(r1, .{}), 2.0), b.param("k").value()), b.sum(&.{b.range(r2, .{})}));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try b.saveExpr(gpa, e, &out);
    const Map = struct {
        fn f(_: void, r: live.Ref) ?live.Ref {
            return switch (@intFromEnum(r)) {
                7 => @enumFromInt(11),
                9 => @enumFromInt(12),
                else => null,
            };
        }
    };
    try std.testing.expectEqual(@as(usize, 2), try live.Builder.mapExprRefs(out.items, {}, Map.f));
    var c: live.Builder = .init(gpa);
    defer c.deinit();
    _ = try c.loadExpr(out.items);
    try std.testing.expect(c.ref_params.get(@enumFromInt(11)) != null);
    try std.testing.expect(c.ref_params.get(r1) == null);
}

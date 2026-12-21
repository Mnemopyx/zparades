//! Expressions for dimensions and parameters, as text: parsed by
//! zliveval's formula text front end (`zliveval.text`) into its graph and
//! evaluated there (2026-12-11; this file's own interpreter is gone).
//! Numbers, names, + - * / ^, comparisons, IF, the functions zliveval's
//! text knows (sqrt, abs, min, max, sin, cos, tan in degrees …). Lengths
//! are mm and angles degrees, as the sketch keeps them.

const std = @import("std");
const live = @import("zparades").zliveval;

pub const Error = error{ Syntax, UnknownName, Cycle, Domain };

/// Looks a name up: its value, or null when there is none.
pub const Lookup = struct {
    ctx: *const anyopaque,
    get: *const fn (ctx: *const anyopaque, name: []const u8, depth: u8) Error!?f64,
    depth: u8 = 0,
};

/// The value of `text`, its names' values from `lookup`.
pub fn eval(text: []const u8, lookup: Lookup) Error!f64 {
    var buf: [16 * 1024]u8 = undefined;
    var bfa: std.heap.BufferFirstAllocator = .init(&buf, std.heap.page_allocator);
    const a = bfa.allocator();
    var b: live.Builder = .init(a);
    defer b.deinit();
    const Ctx = struct {
        lookup: Lookup,
        err: ?Error = null,
        fn find(ctx: *anyopaque, bb: *live.Builder, name: []const u8) live.text.Error!?live.Expr {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            const v = c.lookup.get(c.lookup.ctx, name, c.lookup.depth) catch |e| {
                c.err = e;
                return error.UnknownName;
            };
            return if (v) |x| bb.num(x) else null;
        }
    };
    var ctx: Ctx = .{ .lookup = lookup };
    const e = live.text.parse(&b, text, .{ .ctx = &ctx, .find = Ctx.find, .unit = @import("zparades").litUnit }, null) catch |err| {
        if (ctx.err) |le| return le;
        return mapError(err);
    };
    var p = b.evaluate(a, &.{}) catch |err| return mapError(err);
    defer p.deinit();
    return number(p.get(e) orelse return error.Domain);
}

/// A value as a dimension's number: a boolean as 1 or 0; text or an error
/// value is out of the domain.
pub fn number(v: live.Value) Error!f64 {
    return switch (v) {
        .num, .len, .ang => |x| x,
        .bool => |t| if (t) 1 else 0,
        else => error.Domain,
    };
}

pub fn mapError(err: live.text.Error) Error {
    return switch (err) {
        error.Syntax => error.Syntax,
        error.UnknownName, error.Unassigned => error.UnknownName,
        error.Cycle => error.Cycle,
        else => error.Domain,
    };
}

/// Whether `text` is a plain number (no names or operators but a sign).
pub fn isNumber(text: []const u8) bool {
    _ = std.fmt.parseFloat(f64, std.mem.trim(u8, text, " ")) catch return false;
    return true;
}

/// Whether `name` is a valid parameter name: a letter or underscore, then
/// letters, digits or underscores; not a function's name.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    for (functions) |f| if (std.mem.eql(u8, f, name)) return false;
    return true;
}

/// Whether `s[i]` continues a name: a letter, digit or underscore, or a
/// '.' followed by a letter or underscore (dotted names such as
/// `sheet.row.column` reach outside values).
pub fn nameChar(s: []const u8, i: usize) bool {
    const c = s[i];
    if (std.ascii.isAlphanumeric(c) or c == '_') return true;
    return c == '.' and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '_');
}

const functions = [_][]const u8{ "sqrt", "abs", "min", "max", "sin", "cos", "tan" };

test "expressions evaluate with names, precedence and functions" {
    const Ctx = struct {
        fn get(_: *const anyopaque, name: []const u8, _: u8) Error!?f64 {
            if (std.mem.eql(u8, name, "w")) return 19.05;
            if (std.mem.eql(u8, name, "r")) return 1;
            return null;
        }
    };
    const l: Lookup = .{ .ctx = undefined, .get = Ctx.get };
    try std.testing.expectApproxEqAbs(@as(f64, 19.05 / 2.0 - 2.0), try eval("w / 2 - 2*r", l), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, -7), try eval("-(3 + 4)", l), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), try eval("sin(30)", l), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 512), try eval("2^3^2", l), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 3), try eval("max(r, 3)", l), 1e-12);
    try std.testing.expectError(error.UnknownName, eval("h + 1", l));
    try std.testing.expectError(error.Syntax, eval("w +", l));
    try std.testing.expectError(error.Domain, eval("w / 0", l));
    try std.testing.expect(validName("key_width2"));
    try std.testing.expect(!validName("2w"));
    try std.testing.expect(!validName("sqrt"));
}

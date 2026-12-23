//! Expressions for dimensions and parameters, as text. zparades holds the
//! texts and the names in them, and gives a plain number its value; any
//! other text is worked out by whoever uses the library, who sets `reader`
//! (Mnemopyx, 2026-12-23: Graven compiles them with Castle and hands
//! zparades the values). On its own, zparades drives dimensions with Zig
//! functions (`zparades_sketch.Block`), not text.
//!
//! Lengths are mm and angles degrees, as the sketch keeps them.

const std = @import("std");

pub const Error = error{ Syntax, UnknownName, Cycle, Domain };

/// What an expression, or a name in one, gives.
pub const Value = union(enum) {
    num: f64,
    /// Millimetres.
    len: f64,
    /// Degrees.
    ang: f64,
    bool: bool,
    /// Good until the reader's next call.
    text: []const u8,
    /// A value that is an error: other expressions may still handle it.
    err: Fault,
};

pub const Fault = enum { div0, value, num, ref, na };

/// What the names in a text mean: `get` gives a name's value, or null when
/// it is nothing. It may call the reader again, for another text.
pub const Names = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, name: []const u8) Error!?Value,
};

/// Works out texts. `eval` may be called on any thread.
pub const Reader = struct {
    ctx: ?*anyopaque = null,
    eval: *const fn (ctx: ?*anyopaque, text: []const u8, names: Names) Error!Value,
};

/// The program's. Set it before any text is evaluated; without one, a text
/// that is not a plain number is `error.Syntax`.
pub var reader: ?Reader = null;

/// The value of `text`, its names' from `names`.
pub fn value(text: []const u8, names: Names) Error!Value {
    if (plain(text)) |x| return .{ .num = x };
    const r = reader orelse return error.Syntax;
    return r.eval(r.ctx, text, names);
}

/// Looks a name up: its value, or null when there is none.
pub const Lookup = struct {
    ctx: *const anyopaque,
    get: *const fn (ctx: *const anyopaque, name: []const u8, depth: u8) Error!?f64,
    depth: u8 = 0,
};

/// The number `text` gives, its names plain numbers from `lookup`.
pub fn eval(text: []const u8, lookup: Lookup) Error!f64 {
    const Ctx = struct {
        l: Lookup,
        fn get(ctx: *anyopaque, name: []const u8) Error!?Value {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            return if (try c.l.get(c.l.ctx, name, c.l.depth)) |x| .{ .num = x } else null;
        }
    };
    var ctx: Ctx = .{ .l = lookup };
    return number(try value(text, .{ .ctx = &ctx, .get = Ctx.get }));
}

/// A value as a dimension's number: a truth as 1 or 0; a text, an error
/// value and what is not finite are out of the domain.
pub fn number(v: Value) Error!f64 {
    return switch (v) {
        .num, .len, .ang => |x| if (std.math.isFinite(x)) x else error.Domain,
        .bool => |t| if (t) 1 else 0,
        .text, .err => error.Domain,
    };
}

/// The number `text` is, if it is one written plainly (`-12.5`, `1e3`).
fn plain(text: []const u8) ?f64 {
    const t = std.mem.trim(u8, text, " ");
    for (t) |c| switch (c) {
        '0'...'9', '.', '-', '+', 'e', 'E' => {},
        else => return null,
    };
    return std.fmt.parseFloat(f64, t) catch null;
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
    // On its own: plain numbers only.
    reader = null;
    try std.testing.expectEqual(-12.5, try eval(" -12.5 ", l));
    try std.testing.expectError(error.Syntax, eval("w / 2", l));
    @import("test_reader.zig").use();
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

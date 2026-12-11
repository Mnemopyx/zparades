//! Formula text: one of zliveval's source formats (the owner, 2026-12-11:
//! many source formats lower into the one graph). Text is parsed straight
//! into a `Builder`'s graph; nothing is evaluated while parsing.
//!
//! The syntax is spreadsheet-like (an optional leading `=`):
//!
//!     numbers       3, 2.5, 1e-3          text "big" ("" for a quote)
//!     names         w, key_width, Sheet.row.col (dotted: the caller's)
//!     booleans      TRUE, FALSE
//!     arithmetic    + - * / ^ (right-associative), unary - and +
//!     comparisons   = == <> != < <= > >=   (lower than arithmetic)
//!     functions     sqrt abs sin cos tan asin acos atan exp ln floor ceil
//!                   round not (one argument); atan2 pow mod (two); min max
//!                   (two, or a range: any number); if (three); and or (two
//!                   or more); sum product average count (any number)
//!     ranges        from:to as a function's argument, where the caller
//!                   resolves ranges (`Names.range`): SUM(t.a.x:t.d.x)
//!
//! Function names are case-insensitive. Angles are degrees. A name is the
//! caller's to resolve (`Names.find`: an expression, usually a
//! parameter's value, or null for none: error.UnknownName).

const std = @import("std");
const live = @import("root.zig");

const Builder = live.Builder;
const Expr = live.Expr;

pub const Error = live.Error || error{
    /// Text that is not a formula (where: `Parser.at`).
    Syntax,
    /// A name the caller does not know, or a function that does not exist
    /// (or not with that many arguments).
    UnknownName,
};

/// Resolves a name to an expression (null: unknown).
pub const Names = struct {
    ctx: *anyopaque,
    find: *const fn (ctx: *anyopaque, b: *Builder, name: []const u8) Error!?Expr,
    /// A range `from:to` in a function's arguments (`SUM(a.x:a.z)`): the
    /// expressions it covers, in order (the slice the caller's, read at
    /// once), or null for no such range (error.UnknownName). Without one,
    /// ranges are a syntax error.
    range: ?*const fn (ctx: *anyopaque, b: *Builder, from: []const u8, to: []const u8) Error!?[]const Expr = null,
};

/// Parses `source` into `b`'s graph. On error.Syntax, `at` (if given) is
/// the byte offset where the text stopped making sense.
pub fn parse(b: *Builder, source: []const u8, names: Names, at: ?*usize) Error!Expr {
    var p: Parser = .{ .b = b, .s = source, .names = names };
    p.space();
    if (p.i < p.s.len and p.s[p.i] == '=') p.i += 1;
    const e = p.compare() catch |err| {
        if (at) |a| a.* = p.i;
        return err;
    };
    p.space();
    if (p.i != p.s.len) {
        if (at) |a| a.* = p.i;
        return error.Syntax;
    }
    if (b.failure()) |err| return err;
    return e;
}

/// Whether `s[i]` continues a name: a letter, digit or underscore, or a
/// '.' followed by a letter or underscore (dotted names).
pub fn nameChar(s: []const u8, i: usize) bool {
    const c = s[i];
    if (std.ascii.isAlphanumeric(c) or c == '_') return true;
    return c == '.' and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '_');
}

/// The function names (a name the caller gives a parameter must not be
/// one of them).
pub const functions = [_][]const u8{
    "sqrt", "abs",  "sin",     "cos",   "tan",     "asin", "acos", "atan", "exp", "ln",  "floor", "ceil", "round", "not",
    "atan2", "pow", "mod",     "min",   "max",     "if",   "and",  "or",   "sum", "product", "average", "count",
};

pub fn isFunction(name: []const u8) bool {
    for (functions) |f| if (std.ascii.eqlIgnoreCase(f, name)) return true;
    return false;
}

const Parser = struct {
    b: *Builder,
    s: []const u8,
    i: usize = 0,
    names: Names,

    fn space(p: *Parser) void {
        while (p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == '\t')) p.i += 1;
    }

    fn eat(p: *Parser, tok: []const u8) bool {
        p.space();
        if (std.mem.startsWith(u8, p.s[p.i..], tok)) {
            p.i += tok.len;
            return true;
        }
        return false;
    }

    fn compare(p: *Parser) Error!Expr {
        const x = try p.sum();
        // Longest first.
        const ops = [_]struct { []const u8, live.Binary }{
            .{ "<=", .le }, .{ ">=", .ge }, .{ "<>", .ne }, .{ "!=", .ne }, .{ "==", .eq },
            .{ "<", .lt },  .{ ">", .gt },  .{ "=", .eq },
        };
        for (ops) |o| if (p.eat(o[0])) {
            const y = try p.sum();
            return switch (o[1]) {
                .le => p.b.le(x, y),
                .ge => p.b.ge(x, y),
                .ne => p.b.ne(x, y),
                .eq => p.b.eq(x, y),
                .lt => p.b.lt(x, y),
                .gt => p.b.gt(x, y),
                else => unreachable,
            };
        };
        return x;
    }

    fn sum(p: *Parser) Error!Expr {
        var x = try p.product();
        while (true) {
            if (p.eat("+")) {
                x = p.b.add(x, try p.product());
            } else if (p.eat("-")) {
                x = p.b.sub(x, try p.product());
            } else return x;
        }
    }

    fn product(p: *Parser) Error!Expr {
        var x = try p.power();
        while (true) {
            if (p.eat("*")) {
                x = p.b.mul(x, try p.power());
            } else if (p.eat("/")) {
                x = p.b.div(x, try p.power());
            } else return x;
        }
    }

    fn power(p: *Parser) Error!Expr {
        const x = try p.unary();
        if (p.eat("^")) return p.b.pow(x, try p.power());
        return x;
    }

    fn unary(p: *Parser) Error!Expr {
        if (p.eat("-")) return p.b.neg(try p.unary());
        if (p.eat("+")) return p.unary();
        return p.atom();
    }

    fn atom(p: *Parser) Error!Expr {
        p.space();
        if (p.eat("(")) {
            const x = try p.compare();
            if (!p.eat(")")) return error.Syntax;
            return x;
        }
        if (p.i >= p.s.len) return error.Syntax;
        const c = p.s[p.i];
        if (std.ascii.isDigit(c) or c == '.') {
            const start = p.i;
            while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.')) p.i += 1;
            if (p.i < p.s.len and (p.s[p.i] == 'e' or p.s[p.i] == 'E')) {
                p.i += 1;
                if (p.i < p.s.len and (p.s[p.i] == '-' or p.s[p.i] == '+')) p.i += 1;
                while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
            }
            const v = std.fmt.parseFloat(f64, p.s[start..p.i]) catch return error.Syntax;
            return p.b.num(v);
        }
        if (c == '"') return p.string();
        if (std.ascii.isAlphabetic(c) or c == '_') {
            const start = p.i;
            while (p.i < p.s.len and nameChar(p.s, p.i)) p.i += 1;
            const name = p.s[start..p.i];
            if (p.eat("(")) return p.call(name);
            if (std.ascii.eqlIgnoreCase(name, "true")) return p.b.boolean(true);
            if (std.ascii.eqlIgnoreCase(name, "false")) return p.b.boolean(false);
            return (try p.names.find(p.names.ctx, p.b, name)) orelse error.UnknownName;
        }
        return error.Syntax;
    }

    fn string(p: *Parser) Error!Expr {
        p.i += 1;
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(p.b.gpa);
        while (true) {
            if (p.i >= p.s.len) return error.Syntax;
            const c = p.s[p.i];
            p.i += 1;
            if (c == '"') {
                if (p.i < p.s.len and p.s[p.i] == '"') {
                    p.i += 1;
                } else break;
            }
            try buf.append(p.b.gpa, c);
        }
        return p.b.text(buf.items);
    }

    /// A range argument `name:name` (then the next is ',' ';' or ')'), its
    /// items; else null, nothing read.
    fn rangeArg(p: *Parser) Error!?[]const Expr {
        const range = p.names.range orelse return null;
        const start = p.i;
        p.space();
        const a = p.word() orelse {
            p.i = start;
            return null;
        };
        p.space();
        if (!p.eat(":")) {
            p.i = start;
            return null;
        }
        p.space();
        const z = p.word() orelse return error.Syntax;
        return (try range(p.names.ctx, p.b, a, z)) orelse error.UnknownName;
    }

    fn word(p: *Parser) ?[]const u8 {
        if (p.i >= p.s.len or !(std.ascii.isAlphabetic(p.s[p.i]) or p.s[p.i] == '_')) return null;
        const start = p.i;
        while (p.i < p.s.len and nameChar(p.s, p.i)) p.i += 1;
        return p.s[start..p.i];
    }

    fn call(p: *Parser, name: []const u8) Error!Expr {
        var args: std.ArrayList(Expr) = .empty;
        defer args.deinit(p.b.gpa);
        if (!p.eat(")")) {
            while (true) {
                if (try p.rangeArg()) |items| {
                    try args.appendSlice(p.b.gpa, items);
                } else try args.append(p.b.gpa, try p.compare());
                if (p.eat(")")) break;
                if (!p.eat(",") and !p.eat(";")) return error.Syntax;
            }
        }
        const a = args.items;
        const b = p.b;
        const is = struct {
            fn f(n: []const u8, want: []const u8) bool {
                return std.ascii.eqlIgnoreCase(n, want);
            }
        }.f;
        if (a.len == 1) {
            const unaries = [_]struct { []const u8, live.Unary }{
                .{ "sqrt", .sqrt }, .{ "abs", .abs }, .{ "sin", .sin },     .{ "cos", .cos },     .{ "tan", .tan },
                .{ "asin", .asin }, .{ "acos", .acos }, .{ "atan", .atan }, .{ "exp", .exp },     .{ "ln", .ln },
                .{ "floor", .floor }, .{ "ceil", .ceil }, .{ "round", .round }, .{ "not", .not },
            };
            for (unaries) |u| if (is(name, u[0])) return switch (u[1]) {
                inline else => |op| @field(Builder, @tagName(op))(b, a[0]),
            };
        }
        if (a.len == 2) {
            if (is(name, "atan2")) return b.atan2(a[0], a[1]);
            if (is(name, "pow")) return b.pow(a[0], a[1]);
            if (is(name, "mod")) return b.mod(a[0], a[1]);
            if (is(name, "min")) return b.min(a[0], a[1]);
            if (is(name, "max")) return b.max(a[0], a[1]);
        }
        if (a.len == 3 and is(name, "if")) return b.cond(a[0], a[1], a[2]);
        if (a.len >= 2 and (is(name, "and") or is(name, "or"))) {
            var x = a[0];
            for (a[1..]) |y| x = if (is(name, "and")) b.and_(x, y) else b.or_(x, y);
            return x;
        }
        const reductions = [_]struct { []const u8, live.Reduce }{
            .{ "sum", .sum }, .{ "product", .product }, .{ "average", .average }, .{ "count", .count }, .{ "min", .min }, .{ "max", .max },
        };
        if (a.len >= 1) for (reductions) |r| if (is(name, r[0])) return b.reduce(r[1], a);
        return error.UnknownName;
    }
};

test "zliveval: formula text" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const Ctx = struct {
        fn find(_: *anyopaque, bb: *Builder, name: []const u8) Error!?Expr {
            if (std.mem.eql(u8, name, "w")) return bb.param("w").value();
            if (std.mem.eql(u8, name, "Sheet.M3.Clearance")) return bb.num(3.4);
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: Names = .{ .ctx = &dummy, .find = Ctx.find };
    const w = b.param("w");
    const exprs = [_]struct { []const u8, live.Value }{
        .{ "w / 2 - 2*1", .{ .num = 7.525 } },
        .{ "=-(3 + 4)", .{ .num = -7 } },
        .{ "sin(30)", .{ .num = 0.5 } },
        .{ "2^3^2", .{ .num = 512 } },
        .{ "MAX(w, 3)", .{ .num = 19.05 } },
        .{ "Sheet.M3.Clearance * 12", .{ .num = 3.4 * 12.0 } },
        .{ "IF(w > 10, \"wide\", \"narrow\")", .{ .text = "wide" } },
        .{ "and(w >= 1, not(w = 2), TRUE)", .{ .bool = true } },
        .{ "sum(1, 2, w)", .{ .num = 22.05 } },
        .{ "average(2; 4)", .{ .num = 3 } },
        .{ "1 + 2 = 3", .{ .bool = true } },
        .{ "\"say \"\"hi\"\"\"", .{ .text = "say \"hi\"" } },
    };
    var es: [exprs.len]Expr = undefined;
    for (exprs, 0..) |x, i| es[i] = try parse(&b, x[0], names, null);
    var p = try b.evaluate(ga, &.{.{ w, 19.05 }});
    defer p.deinit();
    for (exprs, es) |x, e| {
        const v = p.get(e).?;
        switch (x[1]) {
            .num => |n| try std.testing.expectApproxEqAbs(n, v.num, 1e-9),
            .text => |t| try std.testing.expectEqualStrings(t, v.text),
            else => try std.testing.expectEqual(x[1], v),
        }
    }
    var at: usize = 0;
    try std.testing.expectError(error.Syntax, parse(&b, "w +", names, &at));
    try std.testing.expectEqual(@as(usize, 3), at);
    try std.testing.expectError(error.UnknownName, parse(&b, "h + 1", names, null));
    try std.testing.expectError(error.UnknownName, parse(&b, "frob(1)", names, null));
}

test "zliveval: ranges in formula text" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const Ctx = struct {
        items: [3]Expr = undefined,
        fn find(_: *anyopaque, bb: *Builder, n: []const u8) Error!?Expr {
            if (std.mem.eql(u8, n, "k")) return bb.num(10);
            return null;
        }
        fn range(ctx: *anyopaque, bb: *Builder, from: []const u8, to: []const u8) Error!?[]const Expr {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            if (!std.mem.eql(u8, from, "a") or !std.mem.eql(u8, to, "c")) return null;
            for (&c.items, 0..) |*e, i| e.* = bb.num(@floatFromInt(i + 1));
            return &c.items;
        }
    };
    var ctx: Ctx = .{};
    const names: Names = .{ .ctx = &ctx, .find = Ctx.find, .range = Ctx.range };
    const e1 = try parse(&b, "=SUM(a:c) + k", names, null);
    const e2 = try parse(&b, "max(a : c; 2)", names, null);
    const e3 = try parse(&b, "count(a:c)", names, null);
    var p = try b.evaluate(ga, &.{});
    defer p.deinit();
    try std.testing.expectEqual(@as(f64, 16), p.get(e1).?.num);
    try std.testing.expectEqual(@as(f64, 3), p.get(e2).?.num);
    try std.testing.expectEqual(@as(f64, 3), p.get(e3).?.num);
    try std.testing.expectError(error.UnknownName, parse(&b, "sum(a:z)", names, null));
}

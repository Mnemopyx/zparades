//! A small reader of expressions (`expr.reader`) for zparades' own tests:
//! numbers with a unit, names, `+ - * / ^`, brackets and the functions of
//! `expr.zig`. Programs bring their own.

const std = @import("std");
const expr = @import("expr.zig");
const gu = @import("gom4z").units;

const Error = expr.Error;
const Value = expr.Value;

pub fn use() void {
    expr.reader = .{ .eval = eval };
}

fn eval(_: ?*anyopaque, text: []const u8, names: expr.Names) Error!Value {
    var p: Parser = .{ .s = text, .names = names };
    const v = try p.sum();
    return if (p.peek() == null) .{ .num = v } else error.Syntax;
}

const Parser = struct {
    s: []const u8,
    i: usize = 0,
    names: expr.Names,

    fn peek(p: *Parser) ?u8 {
        while (p.i < p.s.len and p.s[p.i] == ' ') p.i += 1;
        return if (p.i < p.s.len) p.s[p.i] else null;
    }

    fn eat(p: *Parser, c: u8) bool {
        if (p.peek() != c) return false;
        p.i += 1;
        return true;
    }

    fn sum(p: *Parser) Error!f64 {
        var x = try p.product();
        while (true) {
            if (p.eat('+')) x += try p.product() else if (p.eat('-')) x -= try p.product() else return x;
        }
    }

    fn product(p: *Parser) Error!f64 {
        var x = try p.sign();
        while (true) {
            if (p.eat('*')) x *= try p.sign() else if (p.eat('/')) x /= try p.sign() else return x;
        }
    }

    fn sign(p: *Parser) Error!f64 {
        if (p.eat('-')) return -(try p.sign());
        const x = try p.one();
        return if (p.eat('^')) std.math.pow(f64, x, try p.sign()) else x;
    }

    fn one(p: *Parser) Error!f64 {
        if (p.eat('(')) {
            const x = try p.sum();
            return if (p.eat(')')) x else error.Syntax;
        }
        const c = p.peek() orelse return error.Syntax;
        const start = p.i;
        if (std.ascii.isDigit(c) or c == '.') {
            while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.')) p.i += 1;
            const x = std.fmt.parseFloat(f64, p.s[start..p.i]) catch return error.Syntax;
            const from = p.i;
            while (p.i < p.s.len and std.ascii.isAlphabetic(p.s[p.i])) p.i += 1;
            if (p.i == from) return x;
            const u = gu.bySymbol(p.s[from..p.i]) catch return error.UnknownName;
            return gu.Quantity.of(x, u).in(if (u.implements(.length)) gu.mm else gu.deg) catch error.Domain;
        }
        while (p.i < p.s.len and expr.nameChar(p.s, p.i)) p.i += 1;
        const name = p.s[start..p.i];
        if (name.len == 0) return error.Syntax;
        if (!p.eat('(')) return expr.number(try p.names.get(p.names.ctx, name) orelse return error.UnknownName);
        const x = try p.sum();
        const is = struct {
            fn f(n: []const u8, w: []const u8) bool {
                return std.mem.eql(u8, n, w);
            }
        }.f;
        const y = if (p.eat(',')) try p.sum() else x;
        if (!p.eat(')')) return error.Syntax;
        const rad = x * std.math.pi / 180;
        if (is(name, "min")) return @min(x, y);
        if (is(name, "max")) return @max(x, y);
        if (is(name, "sqrt")) return @sqrt(x);
        if (is(name, "abs")) return @abs(x);
        if (is(name, "sin")) return @sin(rad);
        if (is(name, "cos")) return @cos(rad);
        if (is(name, "tan")) return @tan(rad);
        return error.UnknownName;
    }
};

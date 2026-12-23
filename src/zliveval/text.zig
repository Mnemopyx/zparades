//! Formula text: one of zliveval's source formats (Mnemopyx, 2026-12-11:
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
//!     references    with a provider on the builder (`Builder.provider`):
//!                   whatever it recognises (A1, $B$2, A1:C9, B:D …),
//!                   read as references by ID (`Builder.refValue`,
//!                   `Builder.range`), never as names
//!     lookups       INDEX(range, row[, col]), OFFSET(cell, rows, cols),
//!                   INDIRECT(text): cells found at run time
//!
//! Function names are case-insensitive. Angles are degrees. A name is the
//! caller's to resolve (`Names.find`: an expression, usually a
//! parameter's value, or null for none: error.UnknownName).
//!
//! `print` writes a graph back as formula text: references as their
//! provider prints them now (current addresses, `$` as written). Formula
//! text is then only a way to enter and show a formula; what is kept is
//! the graph, references by ID (Mnemopyx, 2026-12-12).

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
    /// The unit written `symbol` right after a number (`2in`, `30°`,
    /// `5 mm`), or null for none (error.UnknownName). Without one, a
    /// number takes no unit.
    unit: ?*const fn (symbol: []const u8) ?live.LitUnit = null,
};

/// Whether `s[i]` may stand in a unit's symbol: a letter, `°`, `µ`, `μ`,
/// `′`, `″` (their UTF-8 bytes) or a `/` or digit after the first (`mm/min`,
/// `mm2`).
fn unitChar(s: []const u8, i: usize, first: bool) bool {
    const c = s[i];
    if (std.ascii.isAlphabetic(c) or c >= 0x80) return true;
    return !first and (std.ascii.isDigit(c) or c == '/');
}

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
    "index", "offset", "indirect", "sumproduct",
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
            if (p.names.unit) |unit| {
                // A unit after it, spaced or not (`2in`, `5 mm`).
                var j = p.i;
                while (j < p.s.len and p.s[j] == ' ') j += 1;
                var k = j;
                while (k < p.s.len and unitChar(p.s, k, k == j)) k += 1;
                if (k > j and !(k < p.s.len and p.s[k] == '(')) {
                    if (unit(p.s[j..k])) |u| {
                        p.i = k;
                        return p.b.lenIn(v, u);
                    }
                    // Written right after the number: a unit or nothing.
                    if (j == p.i) return error.UnknownName;
                }
            }
            return p.b.num(v);
        }
        if (c == '"') return p.string();
        if (p.b.provider) |pv| if (std.ascii.isAlphabetic(c) or c == '$') {
            // A function call, TRUE or FALSE come before references.
            var j = p.i;
            while (j < p.s.len and nameChar(p.s, j)) j += 1;
            var k = j;
            while (k < p.s.len and (p.s[k] == ' ' or p.s[k] == '\t')) k += 1;
            const w = p.s[p.i..j];
            const call_or_word = (k < p.s.len and p.s[k] == '(') or std.ascii.eqlIgnoreCase(w, "true") or std.ascii.eqlIgnoreCase(w, "false");
            if (!call_or_word) if (pv.resolve(p.s[p.i..])) |f| {
                p.i += f.len;
                return if (pv.isRange(f.ref)) p.b.range(f.ref, f.flags) else p.b.refValue(f.ref, f.flags);
            };
        };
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
                if (p.b.provider != null) {
                    try args.append(p.b.gpa, try p.compare());
                } else if (try p.rangeArg()) |items| {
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
            // Of a range or an array: a reduction, as with more arguments
            // (Excel: one number, not element by element).
            if (!b.arrayish(a[0].id) and !b.arrayish(a[1].id)) {
                if (is(name, "min")) return b.min(a[0], a[1]);
                if (is(name, "max")) return b.max(a[0], a[1]);
            }
        }
        if (a.len == 3 and is(name, "if")) return b.cond(a[0], a[1], a[2]);
        if (a.len == 2 and is(name, "index")) return b.index(a[0], a[1], null);
        if (a.len == 3 and is(name, "index")) return b.index(a[0], a[1], a[2]);
        if (a.len == 3 and is(name, "offset")) return b.offset(a[0], a[1], a[2]);
        if (a.len == 1 and is(name, "indirect")) return b.indirect(a[0]);
        if (a.len >= 2 and (is(name, "and") or is(name, "or"))) {
            var x = a[0];
            for (a[1..]) |y| x = if (is(name, "and")) b.and_(x, y) else b.or_(x, y);
            return x;
        }
        const reductions = [_]struct { []const u8, live.Reduce }{
            .{ "sum", .sum }, .{ "product", .product }, .{ "average", .average }, .{ "count", .count }, .{ "min", .min }, .{ "max", .max },
        };
        if (a.len >= 1) for (reductions) |r| if (is(name, r[0])) return b.reduce(r[1], a);
        if (a.len >= 1 and is(name, "sumproduct")) {
            // The sum of the arrays' products, element by element.
            var x = a[0];
            for (a[1..]) |y| x = b.mul(x, y);
            return b.reduce(.sum, &.{x});
        }
        return error.UnknownName;
    }
};

// ---------------------------------------------------------------- print

/// Writes `e` as formula text (no leading `=`): operators by precedence,
/// functions in capitals, references as the builder's provider prints
/// them now. Lengths and angles are written as their numbers.
pub fn print(b: *const Builder, e: Expr, out: *std.ArrayList(u8), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    return printAt(b, e.id, 0, out, gpa);
}

/// Precedence: comparisons 1, + - 2, * / 3, ^ 4, unary minus 5, atoms 6.
fn printAt(b: *const Builder, n: live.NodeId, outer: u8, out: *std.ArrayList(u8), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    const node: live.Node = switch (b.nodes.items[@intFromEnum(n)]) {
        // An element-wise operation prints as the operation it applies.
        .elem => |e| switch (e.k) {
            .unary => .{ .unary = .{ .op = @enumFromInt(e.op), .x = e.x } },
            .binary => .{ .binary = .{ .op = @enumFromInt(e.op), .x = e.x, .y = e.y } },
            .select => .{ .select = .{ .c = e.x, .a = e.y, .b = e.z } },
        },
        else => |nd| nd,
    };
    switch (node) {
        .num => |x| try out.print(gpa, "{d}", .{x}),
        .len, .ang => |x| if (b.lit_units.get(n)) |u|
            try out.print(gpa, "{d}{s}", .{ @round(x / u.base * 1e12) / 1e12, u.symbol })
        else
            try out.print(gpa, "{d}", .{x}),
        .bool => |x| try out.appendSlice(gpa, if (x) "TRUE" else "FALSE"),
        .text => |ti| {
            try out.append(gpa, '"');
            for (b.texts.items[ti]) |ch| {
                if (ch == '"') try out.append(gpa, '"');
                try out.append(gpa, ch);
            }
            try out.append(gpa, '"');
        },
        .param => |q| if (b.refOf(q)) |r| {
            if (b.provider) |pv| try pv.print(r, b.flagsOf(n), out, gpa) else try out.appendSlice(gpa, "#REF!");
        } else try out.appendSlice(gpa, b.names.items[@intFromEnum(q)]),
        .range => |r| if (b.provider) |pv| try pv.print(r, b.flagsOf(n), out, gpa) else try out.appendSlice(gpa, "#REF!"),
        .unary => |u| switch (u.op) {
            .neg => {
                if (outer > 5) try out.append(gpa, '(');
                try out.append(gpa, '-');
                try printAt(b, u.x, 5, out, gpa);
                if (outer > 5) try out.append(gpa, ')');
            },
            else => try call(b, upperName(u.op), &.{u.x}, out, gpa),
        },
        .binary => |o| {
            const infix: ?struct { []const u8, u8, bool } = switch (o.op) {
                .eq => .{ "=", 1, false },
                .ne => .{ "<>", 1, false },
                .lt => .{ "<", 1, false },
                .le => .{ "<=", 1, false },
                .gt => .{ ">", 1, false },
                .ge => .{ ">=", 1, false },
                .add => .{ "+", 2, false },
                .sub => .{ "-", 2, false },
                .mul => .{ "*", 3, false },
                .div => .{ "/", 3, false },
                .pow => .{ "^", 4, true },
                else => null,
            };
            if (infix) |f| {
                const prec = f[1];
                if (outer > prec) try out.append(gpa, '(');
                // Left-associative: the right operand binds tighter; `^`
                // is right-associative; comparisons do not chain.
                try printAt(b, o.x, if (f[2] or prec == 1) prec + 1 else prec, out, gpa);
                try out.appendSlice(gpa, f[0]);
                try printAt(b, o.y, if (f[2]) prec else prec + 1, out, gpa);
                if (outer > prec) try out.append(gpa, ')');
            } else try call(b, upperName(o.op), &.{ o.x, o.y }, out, gpa);
        },
        .select => |sl| try call(b, "IF", &.{ sl.c, sl.a, sl.b }, out, gpa),
        .reduce => |r| if (r.op == .spill) try printAt(b, b.lists.items[r.start], outer, out, gpa) else try call(b, switch (r.op) {
            .sum => "SUM",
            .product => "PRODUCT",
            .min => "MIN",
            .max => "MAX",
            .average => "AVERAGE",
            .count => "COUNT",
            .spill => unreachable,
        }, b.lists.items[r.start..][0..r.len], out, gpa),
        .elem => unreachable,
        .lookup => |l| switch (l.kind) {
            .index => {
                // INDEX's first argument: the range node, read from the
                // reference it holds.
                try out.appendSlice(gpa, "INDEX(");
                try printRef(b, l.base, b.flagsOf(n), out, gpa);
                try out.appendSlice(gpa, ", ");
                try printAt(b, l.a, 0, out, gpa);
                if (l.n == 3) {
                    try out.appendSlice(gpa, ", ");
                    try printAt(b, l.c, 0, out, gpa);
                }
                try out.append(gpa, ')');
            },
            .offset => {
                try out.appendSlice(gpa, "OFFSET(");
                try printRef(b, l.base, b.flagsOf(n), out, gpa);
                try out.appendSlice(gpa, ", ");
                try printAt(b, l.a, 0, out, gpa);
                try out.appendSlice(gpa, ", ");
                try printAt(b, l.c, 0, out, gpa);
                try out.append(gpa, ')');
            },
            .indirect => try call(b, "INDIRECT", &.{l.a}, out, gpa),
        },
    }
}

fn printRef(b: *const Builder, r: ?live.Ref, f: live.RefFlags, out: *std.ArrayList(u8), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    const pv = b.provider orelse return out.appendSlice(gpa, "#REF!");
    try pv.print(r orelse return out.appendSlice(gpa, "#REF!"), f, out, gpa);
}

fn call(b: *const Builder, name: []const u8, args: []const live.NodeId, out: *std.ArrayList(u8), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    try out.appendSlice(gpa, name);
    try out.append(gpa, '(');
    for (args, 0..) |x, i| {
        if (i > 0) try out.appendSlice(gpa, ", ");
        try printAt(b, x, 0, out, gpa);
    }
    try out.append(gpa, ')');
}

fn upperName(v: anytype) []const u8 {
    return switch (v) {
        inline else => |t| comptime upper(@tagName(t)),
    };
}

fn upper(comptime s: []const u8) []const u8 {
    comptime {
        var buf: [s.len]u8 = undefined;
        for (s, 0..) |ch, i| buf[i] = std.ascii.toUpper(ch);
        const final = buf;
        return &final;
    }
}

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

test "zliveval: numbers with units keep them for display" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const Ctx = struct {
        fn find(_: *anyopaque, _: *Builder, _: []const u8) Error!?Expr {
            return null;
        }
        fn unit(sym: []const u8) ?live.LitUnit {
            if (std.mem.eql(u8, sym, "in")) return .{ .symbol = "in", .base = 25.4 };
            if (std.mem.eql(u8, sym, "mm")) return .{ .symbol = "mm", .base = 1 };
            if (std.mem.eql(u8, sym, "°")) return .{ .symbol = "°", .base = 1, .angle = true };
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: Names = .{ .ctx = &dummy, .find = Ctx.find, .unit = Ctx.unit };
    const sum = try parse(&b, "=2in + 3 mm", names, null);
    const twice = try parse(&b, "2 * (1in - 1mm)", names, null);
    const ratio = try parse(&b, "1in / 1mm", names, null);
    const turn = try parse(&b, "-30°", names, null);
    try std.testing.expectEqualStrings("in", b.unitOf(sum).?.symbol);
    try std.testing.expectEqualStrings("in", b.unitOf(twice).?.symbol);
    try std.testing.expect(b.unitOf(ratio) == null);
    try std.testing.expectEqualStrings("°", b.unitOf(turn).?.symbol);
    var p = try b.evaluate(ga, &.{});
    defer p.deinit();
    try std.testing.expectApproxEqAbs(53.8, p.get(sum).?.len, 1e-9);
    try std.testing.expectApproxEqAbs(25.4, p.get(ratio).?.num, 1e-9);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    try print(&b, sum, &out, ga);
    try std.testing.expectEqualStrings("2in+3mm", out.items);
    try std.testing.expectError(error.UnknownName, parse(&b, "2furlong", names, null));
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

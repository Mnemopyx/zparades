//! Sketches for scripts: the host's half of `Sketch`, `Path`, `Line`, … in
//! `zparades.ts`. What a script draws goes into a zparades sketch, roughly;
//! the rules its `hold()` gives are that sketch's constraints, and the
//! solver moves what was drawn no more than they ask.
//!
//! A sketch is solved when something reads it: `placed`, a `$derived` of its
//! object, runs `hold()` between `hold` and `solve` here, so gom4z runs it
//! again when a value it read has changed, and whatever reads a place, a
//! size or a face depends on it. A solve that fails leaves the sketch as it
//! last held.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sk = @import("zparades_sketch");
const topo = @import("zparades");
const castle_wamr = @import("castle_wamr");
const host = @import("zparades_script");
const gom4z = castle_wamr.gom.gom4z;
const objects = sk.group.objects;
const Gom = castle_wamr.gom.Gom;
const Status = host.Status;
const OutU32 = host.OutU32;
const OutF64 = host.OutF64;

/// In the order of `zparades.ts`'s `Rule`.
pub const Kind = enum(u32) {
    fix,
    join,
    on,
    level,
    upright,
    parallel,
    perpendicular,
    distance,
    distance_x,
    distance_y,
    distance_to,
    radius,
    angle,
    direction,
    tangent,
    equal,
    symmetric,
    /// A composite's (`a` its group) parameter (`c`) at a value.
    size,

    fn shown(k: Kind) []const u8 {
        return switch (k) {
            .distance_x => "distanceX",
            .distance_y => "distanceY",
            .distance_to => "distance",
            else => @tagName(k),
        };
    }
    fn unit(k: Kind) []const u8 {
        return switch (k) {
            .distance, .distance_x, .distance_y, .distance_to, .radius => "mm",
            .angle, .direction => "°",
            else => "",
        };
    }
};

/// A point (`role` 1 its start, 2 its end, 3 its centre, 4 itself, a
/// composite's point) or all (0) of what was drawn.
const Ref = struct {
    geom: u32 = 0,
    role: u32 = 0,

    fn point(r: Ref) sk.PointRef {
        return .{ .geom = r.geom, .role = switch (r.role) {
            1 => .start,
            2 => .end,
            4 => .point,
            else => .centre,
        } };
    }
};

const Rule = struct {
    kind: Kind,
    a: Ref,
    b: Ref = .{},
    c: u32 = 0,
    v: [2]f64 = .{ 0, 0 },

    fn like(x: Rule, y: Rule) bool {
        return x.kind == y.kind and std.meta.eql(x.a, y.a) and std.meta.eql(x.b, y.b) and x.c == y.c;
    }
};

pub const Drawing = struct {
    /// The script's `Sketch` object.
    object: u32,
    s: sk.Sketch,
    /// Of each geometry, the script's object that names it, or 0.
    who: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    /// Of each composite, the script's object that is it.
    objects: std.AutoHashMapUnmanaged(sk.GroupId, u32) = .empty,
    /// The rules it is held by, the last of its constraints.
    rules: std.ArrayList(Rule) = .empty,
    /// Those `hold()` is giving.
    next: std.ArrayList(Rule) = .empty,
    holding: bool = false,
    /// How often it was solved: `placed`'s value.
    solved: u32 = 0,
    /// Why it was not, the last time.
    why: []const u8 = "",

    /// What it was before the `hold()` that is giving its rules changed a
    /// composite's count, which makes that again.
    before: ?struct { s: sk.Sketch, rules: std.ArrayList(Rule), who: std.AutoHashMapUnmanaged(u32, u32) } = null,

    fn restore(d: *Drawing) void {
        const b = d.before orelse return;
        d.s = b.s;
        d.rules = b.rules;
        d.who = b.who;
        d.before = null;
    }

    /// The composite something is in, with the script's object that is it.
    fn objectOf(d: *const Drawing, geom: u32) ?struct { group: sk.GroupId, who: u32 } {
        const g = d.s.geometry.items[geom].group;
        return .{ .group = g, .who = d.objects.get(g) orelse return null };
    }

    /// Its `hold()` is over, should it have stopped part way; why is kept.
    fn stopped(d: *Drawing) void {
        if (!d.holding) return;
        d.holding = false;
        d.restore();
        const h = host.current.?;
        d.why = current.?.arena.allocator().dupe(u8, if (h.err_len > 0) h.err[0..h.err_len] else "its hold() stopped") catch "";
    }
};

pub const Sketches = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    gom: ?*Gom = null,
    all: std.ArrayList(*Drawing) = .empty,

    pub fn init(gpa: Allocator) Sketches {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }
    pub fn deinit(s: *Sketches) void {
        s.arena.deinit();
    }

    /// Reading something of the program stopped.
    pub fn stopped(s: *Sketches) void {
        for (s.all.items) |d| d.stopped();
    }

    /// The name of the field of the sketch's object that holds it.
    fn name(s: *const Sketches, d: *const Drawing, geom: u32) ?[]const u8 {
        const g = s.gom orelse return null;
        const who = d.who.get(geom) orelse return null;
        return fieldOf(g, d.object, who);
    }

    fn describe(s: *const Sketches, d: *const Drawing, w: *std.Io.Writer, r: Ref) std.Io.Writer.Error!void {
        if (d.objectOf(r.geom)) |o| {
            try s.describeObject(d, w, o.group);
            const members = d.s.groups.get(o.group) catch return;
            const k: u32 = @intCast(std.mem.indexOfScalar(sk.GeomId, members.geometry.items, r.geom) orelse return);
            const n = called(members, k);
            try w.print(".{f}", .{Camel{ .s = n }});
            // Which, of several.
            var before: u32 = 0;
            var all: u32 = 0;
            for (0..members.geometry.items.len) |i| if (std.mem.eql(u8, called(members, @intCast(i)), n)) {
                if (i < k) before += 1;
                all += 1;
            };
            if (all > 1) try w.print("({d})", .{before});
        } else try w.writeAll(s.name(d, r.geom) orelse switch (d.s.geometry.items[r.geom].kind) {
            .circle => "a circle",
            .arc => "an arc",
            .point => "a point",
            else => "a line",
        });
        try w.writeAll(switch (r.role) {
            1 => ".start",
            2 => ".end",
            3 => ".centre",
            else => "",
        });
    }

    fn describeObject(s: *const Sketches, d: *const Drawing, w: *std.Io.Writer, g: sk.GroupId) std.Io.Writer.Error!void {
        const named = if (s.gom) |m| fieldOf(m, d.object, d.objects.get(g) orelse 0) else null;
        if (named) |n| return w.writeAll(n);
        const o = (d.s.groups.get(g) catch return).object.obj() orelse return;
        try w.print("a {s}", .{objects.reg().get(o.type).?.name});
    }

    fn describeRule(s: *const Sketches, d: *const Drawing, w: *std.Io.Writer, r: Rule) std.Io.Writer.Error!void {
        if (r.kind == .size) {
            const p = parameter(d, r) orelse return;
            try s.describeObject(d, w, r.a.geom);
            return w.print(".{s} = {d}{s}", .{ p.name, rounded(r.v[0]), if (p.dimension == .angle) "°" else " mm" });
        }
        try w.print("{s}(", .{r.kind.shown()});
        try s.describe(d, w, r.a);
        if (r.b.geom != 0) {
            try w.writeAll(", ");
            try s.describe(d, w, r.b);
        }
        if (r.c != 0) {
            try w.writeAll(", ");
            try s.describe(d, w, .{ .geom = r.c });
        }
        if (r.kind == .fix) try w.print(", {d:.4}, {d:.4}", .{ rounded(r.v[0]), rounded(r.v[1]) });
        if (r.kind.unit().len > 0) try w.print(", {d}{s}{s}", .{ rounded(r.v[0]), if (r.kind.unit()[0] == 'm') " " else "", r.kind.unit() });
        try w.writeAll(")");
    }

    /// What its rules leave free to move, by name; whether there is any.
    /// Unnamed things are counted.
    pub fn loose(s: *Sketches, object: u32, w: *std.Io.Writer) !bool {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const d = for (s.all.items) |d| {
            if (d.object == object) break d;
        } else return false;
        const an = try d.s.analyse(s.gpa, arena.allocator());
        if (an.dof == 0) return false;
        var n: usize = 0;
        var unnamed: usize = 0;
        var seen: std.ArrayList(sk.GroupId) = .empty;
        for (d.s.geometry.items, 0..) |g, i| {
            if (g.removed or std.mem.indexOfScalar(sk.GeomId, an.free, @intCast(i)) == null) continue;
            // A composite is named once, whatever of it is free.
            if (d.objectOf(@intCast(i))) |o| {
                if (std.mem.indexOfScalar(sk.GroupId, seen.items, o.group) != null) continue;
                try seen.append(arena.allocator(), o.group);
                if (n > 0) try w.writeAll(", ");
                try s.describeObject(d, w, o.group);
                n += 1;
            } else if (s.name(d, @intCast(i))) |x| {
                try w.print("{s}{s}", .{ if (n > 0) ", " else "", x });
                n += 1;
            } else unnamed += 1;
        }
        if (unnamed > 0) try w.print("{s}{d} without a name", .{ if (n > 0) ", " else "", unnamed });
        return true;
    }
};

/// What a composite calls its `k`th member.
fn called(g: *const sk.group.Group, k: u32) []const u8 {
    const o = g.object.obj() orelse return "";
    return gom4z.methods.callOn(objects.reg(), o, objects.Composite, .called, .{k}) catch "";
}

/// `bottom_right` as scripts have it: `bottomRight`.
const Camel = struct {
    s: []const u8,
    pub fn format(c: Camel, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (c.s, 0..) |x, i| {
            if (x == '_') continue;
            try w.writeByte(if (i > 0 and c.s[i - 1] == '_') std.ascii.toUpper(x) else x);
        }
    }
    fn is(c: Camel, other: []const u8) bool {
        var buf: [64]u8 = undefined;
        return std.mem.eql(u8, std.fmt.bufPrint(&buf, "{f}", .{c}) catch return false, other);
    }
};

fn parameter(d: *const Drawing, r: Rule) ?*const sk.group.Param {
    return (d.s.groups.get(r.a.geom) catch return null).param(r.c);
}

fn rounded(v: f64) f64 {
    return @round(v * 1e4) / 1e4;
}

/// The name of the field of `object` (by its address) whose value is the
/// object at `value`.
pub fn fieldOf(g: *Gom, object: u32, value: u32) ?[]const u8 {
    const o = g.at(object) orelse return null;
    for (g.fields) |*f| {
        if (f.holds != .object or f.role == .derived or g.field(o, f.name) != f) continue;
        const at = g.cx.rt.r.fieldOf(o, f.name) orelse continue;
        if (@as(*align(1) const u32, @ptrCast(at.ptr)).* == value) return f.name;
    }
    return null;
}

/// Where the running script draws.
pub var current: ?*Sketches = null;

fn fail(comptime fmt: []const u8, args: anytype) Status {
    return host.current.?.fail(fmt, args);
}

fn drawing(id: u32) ?*Drawing {
    const s = current orelse return null;
    return if (id == 0 or id > s.all.items.len) null else s.all.items[id - 1];
}

fn hNew(object: u32, out: OutU32) Status {
    const s = current orelse return fail("a sketch: not in this program", .{});
    // Its fields may have drawn in it before it was given its number.
    for (s.all.items, 1..) |d, i| if (d.object == object) {
        out.p.* = @intCast(i);
        return .ok;
    };
    const a = s.arena.allocator();
    const d = a.create(Drawing) catch return .full;
    d.* = .{ .object = object, .s = sk.Sketch.init(a) catch return .full };
    s.all.append(a, d) catch return .full;
    out.p.* = @intCast(s.all.items.len);
    return .ok;
}

/// Something drawn after it was solved would move what others have read.
fn open(id: u32) ?*Drawing {
    const d = drawing(id) orelse {
        _ = fail("not in a sketch", .{});
        return null;
    };
    if (d.solved == 0 and !d.holding) return d;
    _ = fail("a sketch is drawn once, in its fields", .{});
    return null;
}

fn drew(d: *Drawing, geom: sk.Error!u32, who: u32, out: OutU32) Status {
    const g = geom catch |e| return fail("drawing: {t}", .{e});
    if (who != 0) d.who.put(current.?.arena.allocator(), g, who) catch return .full;
    out.p.* = g;
    return .ok;
}

fn hLine(id: u32, who: u32, x0: f64, y0: f64, x1: f64, y1: f64, out: OutU32) Status {
    const d = open(id) orelse return .failed;
    if (std.math.hypot(x1 - x0, y1 - y0) < 1e-9) return fail("a line from ({d}, {d}) to the same place", .{ x0, y0 });
    return drew(d, d.s.addSegment(current.?.arena.allocator(), .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 }, false), who, out);
}
fn hArc(id: u32, who: u32, cx: f64, cy: f64, x0: f64, y0: f64, x1: f64, y1: f64, out: OutU32) Status {
    const d = open(id) orelse return .failed;
    return drew(d, d.s.addArc(current.?.arena.allocator(), .{ .x = cx, .y = cy }, .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 }, false), who, out);
}
fn hCircle(id: u32, who: u32, cx: f64, cy: f64, r: f64, out: OutU32) Status {
    const d = open(id) orelse return .failed;
    if (!(r > 0)) return fail("a circle of radius {d}", .{r});
    return drew(d, d.s.addCircle(current.?.arena.allocator(), .{ .x = cx, .y = cy }, r, false), who, out);
}

/// A place, no part of an outline.
fn hPointAt(id: u32, who: u32, x: f64, y: f64, out: OutU32) Status {
    const d = open(id) orelse return .failed;
    return drew(d, d.s.addPoint(current.?.arena.allocator(), .{ .x = x, .y = y }, true), who, out);
}

/// Two ends that are one point, whatever the rules say.
fn hJoin(id: u32, a: u32, a_role: u32, b: u32, b_role: u32) Status {
    const d = open(id) orelse return .failed;
    const pair: [2]sk.PointRef = .{ (Ref{ .geom = a, .role = a_role }).point(), (Ref{ .geom = b, .role = b_role }).point() };
    _ = d.s.addConstraint(current.?.arena.allocator(), .{ .kind = .{ .coincident = pair } }) catch |e| return fail("join: {t}", .{e});
    return .ok;
}

/// Drawn to measure from, no part of the outline.
/// Moves nothing, so `hold()` may say it too, each time.
fn hGuide(id: u32, geom: u32) Status {
    const d = drawing(id) orelse return fail("not in a sketch", .{});
    if (!d.holding and d.solved > 0) return fail("a guide is made so in its sketch's fields or hold()", .{});
    d.s.setConstruction(geom, true) catch |e| return fail("guide: {t}", .{e});
    return .ok;
}

fn hHold(id: u32) Status {
    const d = drawing(id) orelse return fail("not a sketch", .{});
    d.next.clearRetainingCapacity();
    d.holding = true;
    host.current.?.err_len = 0;
    return .ok;
}

fn hRule(id: u32, kind: u32, a: u32, a_role: u32, b: u32, b_role: u32, c: u32, v: f64, w: f64) Status {
    const d = drawing(id) orelse return fail("a rule for what is in no sketch", .{});
    var k = std.enums.fromInt(Kind, kind) orelse return .failed;
    // No way apart is no direction to move in, which the solver needs.
    if (k == .distance and v == 0) k = .join;
    const r: Rule = .{ .kind = k, .a = .{ .geom = a, .role = a_role }, .b = .{ .geom = b, .role = b_role }, .c = c, .v = .{ v, w } };
    if (!d.holding) return fail("{s}: rules are given in the sketch's hold()", .{k.shown()});
    if (!std.math.isFinite(v) or !std.math.isFinite(w)) return fail("{s}: {d} is no size", .{ k.shown(), v });
    switch (k) {
        .distance, .distance_x, .distance_y, .distance_to, .radius => if (v < 0) return fail("{s}: a size below 0 ({d} mm)", .{ k.shown(), v }),
        else => {},
    }
    d.next.append(current.?.arena.allocator(), r) catch return .full;
    return .ok;
}

/// A composite of the class called `name`, drawn from the numbers it asks
/// for (`objects.Composite.draw`): any that says how it is drawn.
fn hObject(id: u32, who: u32, name: host.Buf, at: host.F64s, out: OutU32) Status {
    const d = open(id) orelse return .failed;
    const a = current.?.arena.allocator();
    const r = objects.reg();
    const class = objects.drawable(name.s) orelse return fail("no composite called {s} is drawn from numbers", .{name.s});
    var nums: [16]f64 = undefined;
    if (at.s.len > nums.len) return fail("{s}: too many numbers", .{name.s});
    for (at.s, nums[0..at.s.len]) |x, *y| y.* = x;
    const o = r.create(a, class) catch return .full;
    defer r.destroy(a, o);
    const g = gom4z.methods.callOn(r, o, objects.Composite, .draw, .{ &d.s, a, nums[0..at.s.len] }) catch |e| return switch (e) {
        error.WrongKind => fail("{s}: cannot be drawn with these numbers", .{name.s}),
        else => fail("{s}: {t}", .{ name.s, e }),
    };
    d.objects.put(a, g, who) catch return .full;
    out.p.* = g;
    return .ok;
}

fn group(d: *Drawing, g: u32) ?*sk.group.Group {
    if (d.objects.contains(g)) return d.s.groups.get(g) catch null;
    _ = fail("a composite that no sketch has drawn", .{});
    return null;
}

/// The `i`th of a composite's members that it calls `name`.
fn hPart(id: u32, g: u32, name: host.Buf, i: u32, out: OutU32) Status {
    const d = drawing(id) orelse return fail("a composite that is in no sketch", .{});
    const of = group(d, g) orelse return .failed;
    var n: u32 = 0;
    for (of.geometry.items, 0..) |m, k| {
        if (!(Camel{ .s = called(of, @intCast(k)) }).is(name.s)) continue;
        if (n == i) {
            out.p.* = m;
            return .ok;
        }
        n += 1;
    }
    var buf: [80]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    current.?.describeObject(d, &w, g) catch {};
    if (n == 0) return fail("{s} has no {s}", .{ w.buffered(), name.s });
    return fail("{s} has no {s}({d}): they are 0 to {d}", .{ w.buffered(), name.s, @as(i32, @bitCast(i)), n - 1 });
}

/// No longer held level: what is outside a composite and holds a part of it
/// along the sketch's x axis goes.
fn hTurning(id: u32, g: u32) Status {
    const d = open(id) orelse return .failed;
    _ = group(d, g) orelse return .failed;
    var i = d.s.constraints.items.len;
    while (i > 0) {
        i -= 1;
        switch (d.s.constraints.items[i].kind) {
            .parallel => |p| if (p.b == sk.h_axis and d.s.geometry.items[p.a].group == g)
                d.s.removeConstraint(@intCast(i)) catch |e| return fail("turning: {t}", .{e}),
            else => {},
        }
    }
    return .ok;
}

/// A composite's parameter or count, by name, in its sketch's `hold()`:
/// held at `v` (mm, degrees), or made again with that count.
fn hSize(id: u32, g: u32, name: host.Buf, v: f64) Status {
    const d = drawing(id) orelse return fail("a rule for what is in no sketch", .{});
    const of = group(d, g) orelse return .failed;
    if (!d.holding) return fail("{s}: rules are given in the sketch's hold()", .{name.s});
    if (!std.math.isFinite(v)) return fail("{s}: {d} is no size", .{ name.s, v });
    if (of.paramNamed(name.s)) |p| {
        if (p.dimension != .angle and v <= 0) {
            var buf: [80]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            current.?.describeObject(d, &w, g) catch {};
            return fail("{s}.{s}: a size of {d} mm", .{ w.buffered(), name.s, rounded(v) });
        }
        d.next.append(current.?.arena.allocator(), .{ .kind = .size, .a = .{ .geom = g }, .c = p.id, .v = .{ v, 0 } }) catch return .full;
        return .ok;
    }
    const now = of.prop(name.s) orelse return fail("it has no {s}", .{name.s});
    if (now == v) return .ok;
    return recount(d, g, name.s, v) catch |e| switch (e) {
        error.WrongKind => fail("{s}: {d} cannot be made", .{ name.s, v }),
        else => fail("{s}: {t}", .{ name.s, e }),
    };
}

fn recount(d: *Drawing, g: sk.GroupId, name: []const u8, v: f64) !Status {
    const s = current.?;
    const a = s.arena.allocator();
    if (d.before == null) d.before = .{ .s = try d.s.clone(a), .rules = try d.rules.clone(a), .who = try d.who.clone(a) };
    // It is made again with what holds its parts, which its rules are not:
    // they come after.
    try drop(s, d, d.s.constraints.items.len - d.rules.items.len);
    d.rules.clearRetainingCapacity();
    var remap: sk.composite.Remap = .{};
    try sk.composite.setProp(&d.s, a, g, name, v, &remap);
    for (d.next.items) |*r| {
        if (r.kind == .size) continue;
        for ([_]*u32{ &r.a.geom, &r.b.geom, &r.c }) |x| if (x.* != 0) {
            x.* = remap.get(x.*) orelse return fail("{s} is given after a rule for a part that goes with it", .{name});
        };
    }
    return .ok;
}

/// What a composite's parameter (mm, degrees) or count is.
fn hValue(id: u32, g: u32, name: host.Buf, out: OutF64) Status {
    // While its rules are given, a count is what they last said.
    if (drawing(id)) |d| if (d.holding) if ((group(d, g) orelse return .failed).prop(name.s)) |v| {
        out.p.* = v;
        return .ok;
    };
    const d = placed(id) orelse return .failed;
    const of = group(d, g) orelse return .failed;
    if (of.paramNamed(name.s)) |p| {
        const v = sk.library.measure(&d.s, p.measure) orelse return fail("{s}: nothing to measure", .{name.s});
        out.p.* = if (p.dimension == .angle) std.math.radiansToDegrees(v) else v;
    } else out.p.* = of.prop(name.s) orelse return fail("it has no {s}", .{name.s});
    return .ok;
}

/// The middle of an array's cell.
fn hCell(id: u32, g: u32, column: u32, row: u32, x: OutF64, y: OutF64) Status {
    const d = placed(id) orelse return .failed;
    const of = group(d, g) orelse return .failed;
    const p = gom4z.methods.callOn(objects.reg(), of.object.obj().?, objects.Composite, .cell, .{ &d.s, of.geometry.items, column, row }) catch |e| return switch (e) {
        error.NoMethod => fail("it has no cells", .{}),
        error.NoSuchGeometry => fail("it has no cell {d}, {d}", .{ @as(i32, @bitCast(column)), @as(i32, @bitCast(row)) }),
        else => fail("cell: {t}", .{e}),
    };
    x.p.* = p.x;
    y.p.* = p.y;
    return .ok;
}

/// The region a composite bounds.
fn hObjectFace(id: u32, g: u32, out: OutU32) Status {
    const d = placed(id) orelse return .failed;
    const of = group(d, g) orelse return .failed;
    return faceOf(d, of.geometry.items, out) catch |e| fail("its face: {t}", .{e});
}

/// The edges round it.
fn hObjectWire(id: u32, g: u32, out: OutU32) Status {
    const d = placed(id) orelse return .failed;
    const of = group(d, g) orelse return .failed;
    const h = host.current.?;
    const edges = d.s.edges(h.session.arena.allocator()) catch return .full;
    const ch = (closed(d, of.geometry.items, edges) catch |e| return fail("its wire: {t}", .{e})) orelse return .failed;
    if (ch.len != 1) return fail("it is not one closed wire", .{});
    out.p.* = topo.rpc.Session.narrow(h.session.putWire(ch[0]) catch return .full) orelse return .full;
    return .ok;
}

fn constraint(d: *const Drawing, r: Rule) @FieldType(sk.Constraint, "kind") {
    if (r.kind == .size) {
        const x = parameter(d, r).?;
        return sk.library.heldAt(&d.s, x.measure, if (x.dimension == .angle) std.math.degreesToRadians(r.v[0]) else r.v[0]).kind;
    }
    const p = r.a.point();
    const q = r.b.point();
    const turn = std.math.degreesToRadians(r.v[0]);
    return switch (r.kind) {
        .fix => .{ .fixed = .{ .p = p, .at = .{ .x = r.v[0], .y = r.v[1] } } },
        .join => .{ .coincident = .{ p, q } },
        .on => .{ .point_on = .{ .p = p, .on = r.b.geom } },
        .level => .{ .horizontal = if (r.a.role == 0) .{ .geom = r.a.geom } else .{ .points = .{ p, q } } },
        .upright => .{ .vertical = if (r.a.role == 0) .{ .geom = r.a.geom } else .{ .points = .{ p, q } } },
        .parallel => .{ .parallel = .{ .a = r.a.geom, .b = r.b.geom } },
        .perpendicular => .{ .perpendicular = .{ .a = r.a.geom, .b = r.b.geom } },
        .distance => .{ .distance = .{ .a = p, .b = q, .value = r.v[0] } },
        .distance_x => .{ .distance_x = .{ .a = p, .b = q, .value = r.v[0] } },
        .distance_y => .{ .distance_y = .{ .a = p, .b = q, .value = r.v[0] } },
        .distance_to => .{ .line_distance = .{ .p = p, .line = r.b.geom, .value = r.v[0] } },
        .radius => .{ .radius = .{ .g = r.a.geom, .value = r.v[0] } },
        .angle => .{ .angle = .{ .a = r.a.geom, .b = r.b.geom, .value = turn } },
        .direction => .{ .direction = .{ .a = .{ .geom = r.a.geom, .role = .start }, .b = .{ .geom = r.a.geom, .role = .end }, .value = turn } },
        .tangent => .{ .tangent = .{ .a = r.a.geom, .b = r.b.geom } },
        .equal => .{ .equal = .{ .a = r.a.geom, .b = r.b.geom } },
        .symmetric => .{ .symmetric = .{ .p = p, .q = q, .line = r.c } },
        .size => unreachable,
    };
}

/// Gives a constraint its rule's value, `t` of the way from another's.
fn give(c: *sk.Constraint, from: Rule, to: Rule, t: f64) void {
    var v: [2]f64 = undefined;
    for (&v, from.v, to.v) |*x, a, b| x.* = if (t == 1) b else a + (b - a) * t;
    switch (c.kind) {
        .fixed => |*x| x.at = .{ .x = v[0], .y = v[1] },
        inline .angle, .direction => |*x| x.value = std.math.degreesToRadians(v[0]),
        inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter => |*x| x.value = v[0],
        else => {},
    }
}

/// How many steps a change is made in at first: a turn of a quarter or more
/// at once can end as another shape that holds the same rules.
fn stepsFor(d: *const Drawing, from: []const Rule, to: []const Rule) usize {
    var most: f64 = 0;
    for (from, to) |a, b| switch (a.kind) {
        .angle, .direction => most = @max(most, @abs(a.v[0] - b.v[0])),
        .size => if (parameter(d, a).?.dimension == .angle) {
            most = @max(most, @abs(a.v[0] - b.v[0]));
        },
        else => {},
    };
    return @max(1, @as(usize, @intFromFloat(@min(@ceil(most / 15), 48))));
}

fn hSolve(id: u32, out: OutU32) Status {
    const d = drawing(id) orelse return fail("not a sketch", .{});
    d.holding = false;
    const st = solve(current.?, d, out) catch |e| fail("{t}", .{e});
    if (st == .ok) d.before = null else d.restore();
    const h = host.current.?;
    d.why = if (st == .ok) "" else current.?.arena.allocator().dupe(u8, h.err[0..h.err_len]) catch "";
    return st;
}

fn solve(s: *Sketches, d: *Drawing, out: OutU32) !Status {
    const a = s.arena.allocator();
    const was = try s.gpa.dupe(f64, d.s.vars.items);
    defer s.gpa.free(was);
    const joins = d.s.constraints.items.len - d.rules.items.len;
    const same = d.solved > 0 and d.rules.items.len == d.next.items.len and for (d.rules.items, d.next.items) |x, y| {
        if (!x.like(y)) break false;
    } else true;
    if (!same) {
        // Which side each thing is on is taken from where it is now.
        const old = try s.gpa.dupe(sk.Constraint, d.s.constraints.items[joins..]);
        defer s.gpa.free(old);
        try drop(s, d, joins);
        for (d.next.items) |r| _ = d.s.addConstraint(a, .{ .kind = constraint(d, r) }) catch |e| {
            var buf: [160]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            s.describeRule(d, &w, r) catch {};
            try drop(s, d, joins);
            for (old) |c| _ = try d.s.addConstraint(a, c);
            return fail("{s} cannot be a rule ({t})", .{ w.buffered(), e });
        };
        if ((try d.s.solve(s.gpa)).solved) return done(d, a, out);
        const st = try refused(s, d);
        @memcpy(d.s.vars.items, was);
        try drop(s, d, joins);
        for (old) |c| _ = try d.s.addConstraint(a, c);
        return st;
    }
    const cs = d.s.constraints.items[joins..];
    var steps = stepsFor(d, d.rules.items, d.next.items);
    for (0..2) |_| {
        const fine = for (1..steps + 1) |i| {
            const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
            for (cs, d.rules.items, d.next.items) |*c, x, y| give(c, x, y, t);
            if (!(try d.s.solve(s.gpa)).solved) break false;
        } else true;
        if (fine) return done(d, a, out);
        // Again from where it was, in smaller steps.
        @memcpy(d.s.vars.items, was);
        steps *= 8;
    }
    for (cs, d.next.items) |*c, y| give(c, y, y, 1);
    const st = try refused(s, d);
    for (cs, d.rules.items) |*c, x| give(c, x, x, 1);
    @memcpy(d.s.vars.items, was);
    return st;
}

fn drop(s: *Sketches, d: *Drawing, joins: usize) !void {
    const n = d.s.constraints.items.len;
    if (n == joins) return;
    const ids = try s.gpa.alloc(sk.ConstraintId, n - joins);
    defer s.gpa.free(ids);
    for (ids, joins..) |*x, i| x.* = @intCast(i);
    try d.s.removeConstraints(ids);
}

fn done(d: *Drawing, a: Allocator, out: OutU32) !Status {
    d.rules.clearRetainingCapacity();
    try d.rules.appendSlice(a, d.next.items);
    d.solved += 1;
    out.p.* = d.solved;
    return .ok;
}

/// Which of its rules cannot hold.
fn refused(s: *Sketches, d: *Drawing) !Status {
    var arena: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena.deinit();
    var buf: [200]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const joins = d.s.constraints.items.len - d.next.items.len;
    const an = try d.s.analyse(s.gpa, arena.allocator());
    var n: usize = 0;
    for (an.conflicting) |o| {
        const i: usize = o;
        if (i < joins or i - joins >= d.next.items.len) continue;
        if (n > 0) w.writeAll(", ") catch {};
        s.describeRule(d, &w, d.next.items[i - joins]) catch {};
        n += 1;
    }
    const of = if (s.gom) |g| if (g.at(d.object)) |o| className(g, o) else "sketch" else "sketch";
    if (n == 0) return fail("{s}: its rules were not brought to hold", .{of});
    return fail("{s}: these rules cannot all hold: {s}", .{ of, w.buffered() });
}

pub fn className(g: *const Gom, o: anytype) []const u8 {
    return for (g.classes) |k| {
        if (k.type == o.type) break k.name;
    } else "?";
}

/// The sketch as solved for its parameters now, whoever asks depending on it.
fn placed(id: u32) ?*Drawing {
    const d = drawing(id) orelse {
        _ = fail("not in a sketch", .{});
        return null;
    };
    const g = current.?.gom orelse return null;
    const o = g.at(d.object) orelse return null;
    // A hold() that was stopped is one no more.
    if (d.holding and !g.working(o, "placed")) d.stopped();
    if (d.holding) {
        _ = fail("while its rules are being given, a sketch has no places or sizes to read", .{});
        return null;
    }
    _ = g.readFor(o, "placed") catch {
        d.stopped();
        if (d.why.len > 0) _ = fail("{s}", .{d.why}) else _ = fail("the sketch is not solved", .{});
        return null;
    };
    return d;
}

fn hPoint(id: u32, geom: u32, role: u32, x: OutF64, y: OutF64) Status {
    const d = placed(id) orelse return .failed;
    const p = d.s.point((Ref{ .geom = geom, .role = role }).point()) catch |e| return fail("point: {t}", .{e});
    x.p.* = p.x;
    y.p.* = p.y;
    return .ok;
}

fn hRadius(id: u32, geom: u32, out: OutF64) Status {
    const d = placed(id) orelse return .failed;
    out.p.* = d.s.measure(.{ .kind = .{ .radius = .{ .g = geom, .value = 0 } } }) orelse return fail("no radius", .{});
    return .ok;
}

/// The region within all that was drawn (what lies inside it cut out).
fn hFace(id: u32, out: OutU32) Status {
    const d = placed(id) orelse return .failed;
    return faceOf(d, null, out) catch |e| fail("the sketch's face: {t}", .{e});
}

/// Within these only. Theirs are the ids at `ids`, in the script's memory.
fn hFaceOf(id: u32, ids: host.U32s, out: OutU32) Status {
    const d = placed(id) orelse return .failed;
    return faceOf(d, ids.s, out) catch |e| fail("the outline's face: {t}", .{e});
}

fn faceOf(d: *Drawing, ids: ?[]align(1) const u32, out: OutU32) !Status {
    const h = host.current.?;
    const a = h.session.arena.allocator();
    const wires = try closed(d, ids, try d.s.edges(a)) orelse return .failed;
    const faces = try topo.facesEvenOdd(a, wires);
    const n = topo.rpc.Session.narrow(try h.session.putFaces(faces)) orelse return .full;
    out.p.* = n;
    return .ok;
}

/// The closed wires of the drawing's edges, of those among `ids` where they
/// are given; null: they are none, and why was told.
fn closed(d: *Drawing, ids: ?[]align(1) const u32, all: []topo.Edge) !?[]const topo.Wire {
    var edges = all;
    if (ids) |some| {
        var n: usize = 0;
        for (edges) |e| {
            const mine = for (some) |i| {
                if (e.name.key == i) break true;
            } else false;
            if (!mine) continue;
            edges[n] = e;
            n += 1;
        }
        edges = edges[0..n];
    }
    if (crossing(edges)) |two| {
        var buf: [120]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        current.?.describe(d, &w, .{ .geom = two[0] }) catch {};
        w.writeAll(" and ") catch {};
        current.?.describe(d, &w, .{ .geom = two[1] }) catch {};
        _ = fail("the outline crosses itself: {s}", .{w.buffered()});
        return null;
    }
    const ch = try topo.closedWires(host.current.?.session.arena.allocator(), edges, 1e-6);
    if (ch.wires.len > 0) return ch.wires;
    _ = fail("nothing drawn is closed", .{});
    return null;
}

/// Two of the drawing's things that cross, not only touch, as near as
/// short lines tell.
fn crossing(edges: []const topo.Edge) ?[2]u32 {
    const P = topo.Point;
    const cross = struct {
        fn side(a: P, b: P, c: P) f64 {
            const s = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
            return if (@abs(s) < 1e-6 * std.math.hypot(b.x - a.x, b.y - a.y)) 0 else s;
        }
    }.side;
    for (edges, 0..) |e, i| for (edges[i + 1 ..]) |f| {
        if (e.name.key == f.name.key) continue;
        const n: usize = if (e.curve == .line) 1 else 16;
        const m: usize = if (f.curve == .line) 1 else 16;
        for (0..n) |k| for (0..m) |l| {
            const a = part(e.curve, k, n);
            const b = part(f.curve, l, m);
            if (cross(a[0], a[1], b[0]) * cross(a[0], a[1], b[1]) < 0 and cross(b[0], b[1], a[0]) * cross(b[0], b[1], a[1]) < 0)
                return .{ @intCast(e.name.key), @intCast(f.name.key) };
        };
    };
    return null;
}
fn part(s: topo.Segment, k: usize, n: usize) [2]topo.Point {
    const m: f64 = @floatFromInt(n);
    return .{ s.at(@as(f64, @floatFromInt(k)) / m), s.at(@as(f64, @floatFromInt(k + 1)) / m) };
}

var natives = [_]host.NativeSymbol{
    host.sym("sketch_new", hNew, "(ii)i"),
    host.sym("draw_line", hLine, "(iiFFFFi)i"),
    host.sym("draw_arc", hArc, "(iiFFFFFFi)i"),
    host.sym("draw_circle", hCircle, "(iiFFFi)i"),
    host.sym("draw_point", hPointAt, "(iiFFi)i"),
    host.sym("sketch_join", hJoin, "(iiiii)i"),
    host.sym("sketch_guide", hGuide, "(ii)i"),
    host.sym("sketch_hold", hHold, "(i)i"),
    host.sym("sketch_rule", hRule, "(iiiiiiiFF)i"),
    host.sym("sketch_solve", hSolve, "(ii)i"),
    host.sym("sketch_point", hPoint, "(iiiii)i"),
    host.sym("sketch_radius", hRadius, "(iii)i"),
    host.sym("sketch_face", hFace, "(ii)i"),
    host.sym("sketch_face_of", hFaceOf, "(iiii)i"),
    host.sym("draw_object", hObject, "(iiiiiii)i"),
    host.sym("object_part", hPart, "(iiiiii)i"),
    host.sym("object_turning", hTurning, "(ii)i"),
    host.sym("object_size", hSize, "(iiiiF)i"),
    host.sym("object_value", hValue, "(iiiii)i"),
    host.sym("object_cell", hCell, "(iiiiii)i"),
    host.sym("object_face", hObjectFace, "(iii)i"),
    host.sym("object_wire", hObjectWire, "(iii)i"),
};

/// With WAMR, beside the rest of module "zparades".
pub fn register() bool {
    return host.registerThese("zparades", &natives);
}

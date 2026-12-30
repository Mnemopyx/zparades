//! Offsets (Mnemopyx, 2026-12-23): curves parallel to others, a distance
//! off them: a border inside an outline, a clearance round it.
//!
//! What is offset is a run of lines and arcs end to end (`Path`, `run`),
//! open or closed, or a circle; each gets its parallel, corners kept sharp
//! (the parallels run on, or back, to where they cross). As a symmetry's
//! copies (`symmetry.zig`), the parallels are real geometry that follows
//! its originals exactly and adds no unknowns of its own: their ends are
//! worked out from the curves that meet there (`geometry.Joint`).
//!
//! The distance is the one unknown an offset adds (`Offset.distance`,
//! positive to the left of the run). Dragging a parallel changes it;
//! typing it sets it; a dimension from a curve to its parallel, or a
//! parallel's radius, holds it, as any dimension does.
//!
//! There may be several (`copies`; Mnemopyx, 2026-12-23: used
//! stylistically), each the distance on from the last: concentric
//! outlines. No more are made than fit: they stop before one in which a
//! line or arc would vanish.
//!
//! The parallels are a macro object (`group.Kind.offset`). A member
//! removed takes its parallel with it; exploded, they stay where they are,
//! ordinary, their corners joined.
//!
//! Bézier curves and ellipses have no parallels of their own kind: a run
//! stops at them. An offset so far that a side would vanish is refused.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const GroupId = root.GroupId;
const PointRef = root.PointRef;
const Pt = root.Pt;
const VarId = root.VarId;
const Joint = root.geometry.Joint;
const Role = @FieldType(PointRef, "role");

/// The most parallels one offset has.
pub const max_copies = 100;

pub const Error = composite.Error || error{ TooFar, NotACurve };

/// A curve of a run, and whether it is run from its end to its start.
pub const Step = struct {
    pub const _fields = .{ .g = .{ .index_of = root.Geometry } };
    g: GeomId,
    back: bool = false,
};

/// A curve offset (`of`) and its parallel (`g`), the `ring`th from it.
pub const Member = struct {
    pub const _fields = .{ .g = .{ .index_of = root.Geometry }, .of = .{ .index_of = root.Geometry } };
    g: GeomId,
    of: GeomId,
    back: bool,
    ring: u32 = 1,
};

pub const Offset = struct {
    pub const _fields = .{ .distance = .{ .index_of = f64 }, .group = .{ .index_of = root.group.Group } };
    /// In the order run, the nearest parallels first.
    members: std.ArrayList(Member) = .empty,
    /// How far to the left of the run, mm.
    distance: VarId,
    group: GroupId,
    removed: bool = false,

    pub fn deinit(y: *Offset, a: Allocator) void {
        y.members.deinit(a);
    }

    pub fn clone(y: Offset, a: Allocator) Allocator.Error!Offset {
        var c = y;
        c.members = .empty;
        try c.members.appendSlice(a, y.members.items);
        return c;
    }
};

/// Whether `g` has a parallel of its own kind.
pub fn canOffset(s: *const Sketch, g: GeomId) bool {
    if (g >= s.geometry.items.len) return false;
    const geo = s.geometry.items[g];
    if (geo.removed or geo.reference) return false;
    const m = s.groups.matrix(geo.group);
    return switch (geo.kind) {
        .segment => true,
        .circle, .arc => @abs(m.a * m.c + m.b * m.d) < 1e-9 and @abs(m.a * m.a + m.b * m.b - m.c * m.c - m.d * m.d) < 1e-9,
        else => false,
    };
}

fn endOf(s: *const Sketch, x: Step, last: bool) ?Point {
    return s.point(.{ .geom = x.g, .role = if (x.back != last) .end else .start }) catch null;
}

fn meets(p: Point, q: Point) bool {
    return std.math.hypot(p.x - q.x, p.y - q.y) < 1e-6;
}

/// The run curve `g` is part of: on from each of its ends to the one
/// other line or arc that ends there, as long as there is just one (of
/// `only`, when given), construction with construction. From `a`.
pub fn run(s: *const Sketch, a: Allocator, g: GeomId, only: ?[]const GeomId) Error![]Step {
    if (!canOffset(s, g)) return error.NotACurve;
    var out: std.ArrayList(Step) = .empty;
    try out.append(a, .{ .g = g });
    if (s.geometry.items[g].kind == .circle) return out.items;
    if (!try grow(s, a, &out, only, true)) _ = try grow(s, a, &out, only, false);
    return out.items;
}

/// Runs `out` on from its end (or its start); true when it closes.
fn grow(s: *const Sketch, a: Allocator, out: *std.ArrayList(Step), only: ?[]const GeomId, on: bool) Error!bool {
    const cons = s.geometry.items[out.items[0].g].construction;
    while (true) {
        const tip = out.items[if (on) out.items.len - 1 else 0];
        const p = endOf(s, tip, on) orelse return false;
        if (out.items.len > 1) if (endOf(s, out.items[if (on) 0 else out.items.len - 1], !on)) |q| if (meets(p, q)) return true;
        var next: ?Step = null;
        for (s.geometry.items, 0..) |geo, gi| {
            const id: GeomId = @intCast(gi);
            if (geo.construction != cons or geo.kind == .circle or !canOffset(s, id)) continue;
            if (only) |l| if (std.mem.indexOfScalar(GeomId, l, id) == null) continue;
            const had = for (out.items) |x| {
                if (x.g == id) break true;
            } else false;
            if (had) continue;
            // Run on from the end that is there.
            const back: bool = if (meets(endOf(s, .{ .g = id }, !on) orelse continue, p)) false else if (meets(endOf(s, .{ .g = id }, on) orelse continue, p)) true else continue;
            if (next != null) return false;
            next = .{ .g = id, .back = back };
        }
        if (on) try out.append(a, next orelse return false) else try out.insert(a, 0, next orelse return false);
    }
}

/// How far point `q` is to the left of run `path` (of the curve of it
/// nearest, as if that went on), so that an offset of it goes through `q`.
pub fn reach(s: *const Sketch, path: []const Step, q: Point) f64 {
    var best = std.math.inf(f64);
    var out: f64 = 0;
    for (path) |x| {
        const c = curveOf(s, x) orelse continue;
        const off: f64, const d: f64 = switch (c) {
            .line => |l| blk: {
                const ux = l[1].x - l[0].x;
                const uy = l[1].y - l[0].y;
                const n = std.math.hypot(ux, uy);
                if (!(n > 1e-12)) continue;
                const t = ((q.x - l[0].x) * ux + (q.y - l[0].y) * uy) / n;
                const e = ((q.y - l[0].y) * ux - (q.x - l[0].x) * uy) / n;
                break :blk .{ std.math.hypot(e, @max(0, @max(-t, t - n))), e };
            },
            .arc => |ar| blk: {
                const e = (ar.r - std.math.hypot(q.x - ar.c.x, q.y - ar.c.y)) * ar.turn;
                if (ar.a) |p0| {
                    // Within its sweep, counter-clockwise from `a` to `b`.
                    const t0 = std.math.atan2(p0.y - ar.c.y, p0.x - ar.c.x);
                    const w = @mod(std.math.atan2(ar.b.?.y - ar.c.y, ar.b.?.x - ar.c.x) - t0, 2 * std.math.pi);
                    if (@mod(std.math.atan2(q.y - ar.c.y, q.x - ar.c.x) - t0, 2 * std.math.pi) > w)
                        break :blk .{ @min(std.math.hypot(q.x - p0.x, q.y - p0.y), std.math.hypot(q.x - ar.b.?.x, q.y - ar.b.?.y)), e };
                }
                break :blk .{ @abs(e), e };
            },
        };
        // At a corner two are as near: the one it is squarer off.
        if (off < best - 1e-9 or (off < best + 1e-9 and @abs(d) > @abs(out))) {
            best = @min(best, off);
            out = d;
        }
    }
    return out;
}

const Curve = union(enum) {
    /// In the order run.
    line: [2]Point,
    /// Its ends counter-clockwise (none: a circle), `turn` as run.
    arc: struct { c: Point, r: f64, a: ?Point = null, b: ?Point = null, turn: f64 },
};

fn turnOf(s: *const Sketch, x: Step) f64 {
    const m = s.groups.matrix(s.geometry.items[x.g].group);
    const k: f64 = if (m.a * m.d - m.b * m.c < 0) -1 else 1;
    return if (x.back) -k else k;
}

fn curveOf(s: *const Sketch, x: Step) ?Curve {
    const m = s.groups.matrix(s.geometry.items[x.g].group);
    const w = struct {
        fn f(sk: *const Sketch, mt: geom.Affine, p: Pt) Point {
            return mt.apply(sk.val(p));
        }
    }.f;
    switch (s.geometry.items[x.g].kind) {
        .segment => |l| {
            const a = w(s, m, l.a);
            const b = w(s, m, l.b);
            return .{ .line = if (x.back) .{ b, a } else .{ a, b } };
        },
        .arc => |r| {
            const c = w(s, m, r.c);
            const p = w(s, m, r.a);
            const q = w(s, m, r.b);
            const over = m.a * m.d - m.b * m.c < 0;
            return .{ .arc = .{ .c = c, .r = std.math.hypot(p.x - c.x, p.y - c.y), .a = if (over) q else p, .b = if (over) p else q, .turn = turnOf(s, x) } };
        },
        .circle => |r| return .{ .arc = .{ .c = w(s, m, r.c), .r = s.vars.items[r.r] * @sqrt(@abs(m.a * m.d - m.b * m.c)), .turn = 1 } },
        else => return null,
    }
}

/// Offsets run `path` by `distance` to its left (to its right, less than
/// 0), `copies` times or as many as fit (`copiesOf`). Returns the object
/// its parallels are. Refused, nothing made, when not one does: a side
/// would vanish.
pub fn add(s: *Sketch, a: Allocator, path: []const Step, distance: f64, copies: u32) Error!GroupId {
    if (copies < 1 or copies > max_copies) return error.WrongKind;
    if (path.len == 0) return error.NotACurve;
    if (!std.math.isFinite(distance) or @abs(distance) < 1e-9) return error.TooFar;
    for (path) |x| if (!canOffset(s, x.g)) return error.NotACurve;
    const id = try make(s, a, path, distance, copies);
    try root.symmetry.sync(s, a);
    if (!try keepFitting(s, a, id)) {
        // As it was.
        try composite.removeObject(s, a, id);
        try root.symmetry.sync(s, a);
        return error.TooFar;
    }
    return id;
}

fn make(s: *Sketch, a: Allocator, path: []const Step, distance: f64, copies: u32) composite.Error!GroupId {
    const d = try s.newVar(a, distance, false);
    var y: Offset = .{ .distance = d, .group = root.group.none };
    errdefer y.deinit(a);
    var ids: std.ArrayList(GeomId) = .empty;
    defer ids.deinit(a);
    for (path) |x| {
        const g = try blank(s, a, x.g);
        try ids.append(a, g);
        try y.members.append(a, .{ .g = g, .of = x.g, .back = x.back });
    }
    y.group = try s.makeGroup(a, ids.items, &.{}, .offset, true);
    try s.groups.setProp(a, y.group, "copies", @floatFromInt(copies));
    try s.offsets.append(a, y);
    return y.group;
}

/// Offsets curves `gs`, just drawn, as they are drawn (Mnemopyx,
/// 2026-12-23: a mode of the drawing tools): `copies` parallels `distance`
/// to the left of each as it runs (inside a closed run; to the right, or
/// outside, less than 0). One that goes on from a run offset alike joins
/// it, on the side that run's parallels are (`either`), or only when that
/// is this side. Parallels too tight for a turn are made all the same:
/// `tight` says which.
pub fn cover(s: *Sketch, a: Allocator, gs: []const GeomId, distance: f64, copies: u32, either: bool) composite.Error!void {
    if (copies < 1 or copies > max_copies or !std.math.isFinite(distance) or @abs(distance) < 1e-9) return error.WrongKind;
    // Runs of what is drawn so, not of whatever else it meets.
    var only: std.ArrayList(GeomId) = .empty;
    defer only.deinit(a);
    try only.appendSlice(a, gs);
    for (s.offsets.items) |y| if (alike(s, y, distance, copies)) for (y.members.items) |m| {
        if (m.ring == 1) try only.append(a, m.of);
    };
    for (gs) |g| {
        if (!canOffset(s, g) or originalOf(s, g) != null) continue;
        const path = run(s, a, g, only.items) catch |e| switch (e) {
            error.NotACurve, error.TooFar => continue,
            else => |x| return x,
        };
        const closed = s.geometry.items[g].kind == .circle or (path.len > 1 and meets(endOf(s, path[0], false).?, endOf(s, path[path.len - 1], true).?));
        if (closed and area(s, path) < 0) reverse(path);
        var into: ?usize = null;
        // The side they go on, of `path` as it runs now.
        var left: ?bool = if (either) null else distance > 0;
        for (s.offsets.items, 0..) |y, yi| {
            if (!alike(s, y, distance, copies)) continue;
            const turned = within(y, path) orelse continue;
            const on_left = (s.vars.items[y.distance] > 0) != turned;
            if (left != null and left.? != on_left) continue;
            left = on_left;
            if (into == null) {
                into = yi;
                if (turned) {
                    reverse(path);
                    left = !on_left;
                }
            } else {
                // Two runs joined: one offset of them all.
                try composite.removeObject(s, a, y.group);
                try root.symmetry.sync(s, a);
            }
        }
        const yi = into orelse {
            _ = try make(s, a, path, distance, copies);
            try root.symmetry.sync(s, a);
            continue;
        };
        const y = &s.offsets.items[yi];
        var members: std.ArrayList(Member) = .empty;
        for (1..copies + 1) |ring| for (path) |x| {
            const had = for (y.members.items) |m| {
                if (m.of == x.g and m.ring == ring) break m;
            } else null;
            if (had) |m| {
                try members.append(a, m);
                continue;
            }
            const n = try blank(s, a, x.g);
            try s.groups.addGeometry(a, s.geometry.items, n, y.group);
            try members.append(a, .{ .g = n, .of = x.g, .back = x.back, .ring = @intCast(ring) });
        };
        y.members.deinit(a);
        y.members = members;
        try root.symmetry.sync(s, a);
    }
}

fn alike(s: *const Sketch, y: Offset, distance: f64, copies: u32) bool {
    return !y.removed and copiesOf(s, y.group) == copies and @abs(distanceOf(s, y) - @abs(distance)) < 1e-9;
}

/// Whether offset `y` is of curves of `path` alone, and then whether it
/// runs the other way.
fn within(y: Offset, path: []const Step) ?bool {
    var turned: ?bool = null;
    for (y.members.items) |m| if (m.ring == 1) {
        turned = for (path) |x| {
            if (x.g == m.of) break x.back != m.back;
        } else return null;
    };
    return turned;
}

fn reverse(path: []Step) void {
    std.mem.reverse(Step, path);
    for (path) |*x| x.back = !x.back;
}

/// Twice the area closed run `path` goes round, counter-clockwise more
/// than 0.
fn area(s: *const Sketch, path: []const Step) f64 {
    var out: f64 = 0;
    for (path) |x| switch (curveOf(s, x) orelse continue) {
        .line => |l| out += l[0].x * l[1].y - l[1].x * l[0].y,
        .arc => |r| {
            const p = r.a orelse return 1;
            const w = sweep(r.c, p, r.b.?);
            const q = r.b.?;
            out += r.turn * (p.x * q.y - q.x * p.y + r.r * r.r * (w - @sin(w)));
        },
    };
    return out;
}

/// Per geometry, whether it is a parallel with no room where it is: its
/// original turns too tightly for it, so that it has vanished and come out
/// the other way round. From `a`; empty when there are no offsets.
pub fn tight(s: *const Sketch, a: Allocator) Allocator.Error![]const bool {
    if (s.offsets.items.len == 0) return &.{};
    const out = try a.alloc(bool, s.geometry.items.len);
    @memset(out, false);
    for (s.offsets.items) |y| if (!y.removed) for (y.members.items) |m| {
        out[m.g] = !fitsOne(s, y, m);
    };
    // Its copies by symmetry with it.
    for (s.symmetries.items) |y| if (!y.removed) for (y.images.items) |im| if (out[im.of]) {
        out[im.g] = true;
    };
    return out;
}

/// Leaves offset object `id` as many parallels as fit; false when none
/// does.
fn keepFitting(s: *Sketch, a: Allocator, id: GroupId) composite.Error!bool {
    const n = fitting(s, ofGroup(s, id).?.*);
    if (n == 0) return false;
    if (n < copiesOf(s, id)) {
        try s.groups.setProp(a, id, "copies", @floatFromInt(n));
        try root.symmetry.sync(s, a);
    }
    return true;
}

/// How many parallels offset object `id` has.
pub fn copiesOf(s: *const Sketch, id: GroupId) u32 {
    const g = s.groups.get(id) catch return 1;
    return @intFromFloat(@max(1, g.prop("copies") orelse 1));
}

/// Whether all of `y`'s parallels fit.
pub fn fits(s: *const Sketch, y: Offset) bool {
    return fitting(s, y) >= copiesOf(s, y.group);
}

/// How many of `y`'s parallels, from the nearest, run the way their
/// originals do, nothing in them having vanished: a line turned back, a
/// radius gone, an arc gone round.
pub fn fitting(s: *const Sketch, y: Offset) u32 {
    var n = copiesOf(s, y.group);
    for (y.members.items) |m| if (m.ring <= n and !fitsOne(s, y, m)) {
        n = m.ring - 1;
    };
    return n;
}

fn fitsOne(s: *const Sketch, y: Offset, m: Member) bool {
    {
        const o = curveOf(s, .{ .g = m.of, .back = m.back }) orelse return true;
        const p = curveOf(s, .{ .g = m.g, .back = m.back }) orelse return true;
        switch (o) {
            .line => |l| {
                const q = p.line;
                if (!((l[1].x - l[0].x) * (q[1].x - q[0].x) + (l[1].y - l[0].y) * (q[1].y - q[0].y) > 1e-9)) return false;
            },
            .arc => |r| {
                const want = r.r - r.turn * s.vars.items[y.distance] * @as(f64, @floatFromInt(m.ring));
                if (!(want > 1e-9)) return false;
                const q = p.arc;
                if (r.a == null) return true;
                // Its ends on the radius it should have (they met), and
                // its sweep not wrapped.
                for ([_]Point{ q.a.?, q.b.? }) |e| if (@abs(std.math.hypot(e.x - q.c.x, e.y - q.c.y) - want) > 1e-6 * @max(1, want)) return false;
                if (@abs(sweep(q.c, q.a.?, q.b.?) - sweep(r.c, r.a.?, r.b.?)) > std.math.pi) return false;
            },
        }
    }
    return true;
}

fn sweep(c: Point, p: Point, q: Point) f64 {
    return @mod(std.math.atan2(q.y - c.y, q.x - c.x) - std.math.atan2(p.y - c.y, p.x - c.x), 2 * std.math.pi);
}

/// The offset whose parallels object `id` is.
pub fn ofGroup(s: *const Sketch, id: GroupId) ?*const Offset {
    for (s.offsets.items) |*y| if (!y.removed and y.group == id) return y;
    return null;
}

/// How far offset `y` is off, whichever side, mm.
pub fn distanceOf(s: *const Sketch, y: Offset) f64 {
    return @abs(s.vars.items[y.distance]);
}

/// Whether anything of object `id` has a parallel.
pub fn follows(s: *const Sketch, id: GroupId) bool {
    for (s.offsets.items) |y| if (!y.removed) for (y.members.items) |m| {
        if (m.of < s.geometry.items.len and s.groups.within(s.geometry.items[m.of].group, id)) return true;
    };
    return false;
}

/// Sets property `name` of offset object `id`: `distance` (mm, on the side
/// it is now), `side` (any value: over to the other), `copies`: with no
/// more parallels than fit; or `to` (mm to the left of the run), as far
/// that way as they all fit.
pub fn setProp(s: *Sketch, a: Allocator, id: GroupId, name: []const u8, value: f64) composite.Error!void {
    const y = (ofGroup(s, id) orelse return error.NotAnObject).*;
    if (std.mem.eql(u8, name, "copies")) {
        if (!(value >= 1) or value > max_copies) return error.WrongKind;
        const had = copiesOf(s, id);
        const all_fit = fits(s, y);
        try s.groups.setProp(a, id, "copies", @round(value));
        try root.symmetry.sync(s, a);
        if (all_fit and !try keepFitting(s, a, id)) {
            try s.groups.setProp(a, id, "copies", @floatFromInt(had));
            try root.symmetry.sync(s, a);
            return error.WrongKind;
        }
        return;
    }
    const v = &s.vars.items[y.distance];
    const was = v.*;
    // Drawn too tight (`cover`): changed as it is asked to be.
    const fitted = fits(s, y);
    if (std.mem.eql(u8, name, "distance")) {
        if (!std.math.isFinite(value) or !(value > 1e-9)) return error.WrongKind;
        v.* = std.math.copysign(value, was);
    } else if (std.mem.eql(u8, name, "to")) {
        if (!std.math.isFinite(value) or @abs(value) < 1e-9) return error.WrongKind;
        v.* = value;
        s.refreshImages();
        if (fitted and !fits(s, y)) {
            var good = was;
            var bad = value;
            for (0..40) |_| {
                v.* = (good + bad) / 2;
                s.refreshImages();
                if (fits(s, y)) good = v.* else bad = v.*;
            }
            v.* = good;
        }
        return root.symmetry.sync(s, a);
    } else if (std.mem.eql(u8, name, "side")) {
        v.* = -was;
    } else return error.WrongKind;
    try root.symmetry.sync(s, a);
    if (fitted and !try keepFitting(s, a, id)) {
        s.vars.items[y.distance] = was;
        s.refreshImages();
        return error.WrongKind;
    }
}

/// The curve that `g` is the parallel of.
pub fn originalOf(s: *const Sketch, g: GeomId) ?GeomId {
    for (s.offsets.items) |y| if (!y.removed) for (y.members.items) |m| {
        if (m.g == g) return m.of;
    };
    return null;
}

/// Which parallel of its original `g` is, from the nearest (1).
pub fn ringOf(y: Offset, g: GeomId) u32 {
    for (y.members.items) |m| if (m.g == g) return m.ring;
    return 1;
}

/// The run offset `y` is of. From `a`.
pub fn pathOf(y: Offset, a: Allocator) Allocator.Error![]Step {
    var out: std.ArrayList(Step) = .empty;
    for (y.members.items) |m| if (m.ring == 1) try out.append(a, .{ .g = m.of, .back = m.back });
    return out.items;
}

/// Point `p`, when it is a parallel's, led to `to`: the distance set so
/// that it goes there as nearly as it can (a side moved whole, `whole`:
/// as far as it is moved across itself). False when it is no parallel's
/// (or a centre, which is its original's).
pub fn lead(s: *Sketch, p: PointRef, to: Point, whole: bool) bool {
    for (s.offsets.items) |y| if (!y.removed) for (y.members.items) |m| if (m.g == p.geom) {
        const v = &s.vars.items[y.distance];
        const from = s.point(p) catch return false;
        // Which way it moves as the distance grows.
        const h = 1e-4;
        const fitted = fits(s, y);
        const was = v.*;
        v.* = was + h;
        var l: root.geometry.Local = .{ .s = s.store() };
        const r = s.pointOf(p) catch {
            v.* = was;
            return false;
        };
        var mx = (l.get(r.x).v - from.x) / h;
        var my = (l.get(r.y).v - from.y) / h;
        if (whole) if (curveOf(s, .{ .g = m.g })) |c| if (c == .line) {
            const ux = c.line[1].x - c.line[0].x;
            const uy = c.line[1].y - c.line[0].y;
            const n = std.math.hypot(ux, uy);
            const k = (my * ux - mx * uy) / n;
            mx = -uy / n * k;
            my = ux / n * k;
        };
        const k = mx * mx + my * my;
        v.* = if (k > 1e-12) was + ((to.x - from.x) * mx + (to.y - from.y) * my) / k else was;
        // Not past where a side vanishes.
        s.refreshImages();
        if (fitted and !fits(s, y)) {
            v.* = was;
            s.refreshImages();
        }
        return true;
    };
    return false;
}

/// Geometry `g2`, cut from `g` (its far part), has a parallel wherever `g`
/// has.
pub fn also(s: *Sketch, a: Allocator, g: GeomId, g2: GeomId) composite.Error!void {
    for (s.offsets.items) |*y| {
        if (y.removed) continue;
        var i: usize = 0;
        while (i < y.members.items.len) : (i += 1) {
            const m = y.members.items[i];
            if (m.of != g) continue;
            const n = try blank(s, a, g2);
            try s.groups.addGeometry(a, s.geometry.items, n, y.group);
            try y.members.insert(a, if (m.back) i else i + 1, .{ .g = n, .of = g2, .back = m.back, .ring = m.ring });
            i += 1;
        }
    }
}

/// An object made again: its curves offset are the new ones that stand for
/// them.
pub fn followRemap(s: *Sketch, remap: *const composite.Remap) void {
    for (s.offsets.items) |*y| if (!y.removed) for (y.members.items) |*m| {
        m.of = remap.get(m.of) orelse m.of;
    };
}

/// The parallel that member `i`'s runs on into, when their originals meet.
pub fn joined(s: *const Sketch, y: Offset, i: usize) ?Member {
    const all = y.members.items;
    const x = all[i];
    // The next of its ring, round to the ring's first.
    const j = if (i + 1 < all.len and all[i + 1].ring == x.ring) i + 1 else firstOf(y, i);
    if (j == i) return null;
    const z = all[j];
    const p = endOf(s, .{ .g = x.of, .back = x.back }, true) orelse return null;
    const q = endOf(s, .{ .g = z.of, .back = z.back }, false) orelse return null;
    return if (meets(p, q)) z else null;
}

fn firstOf(y: Offset, i: usize) usize {
    var j = i;
    while (j > 0 and y.members.items[j - 1].ring == y.members.items[i].ring) j -= 1;
    return j;
}

/// The one of its ring before member `i`, round to the ring's last.
fn before(y: Offset, i: usize) usize {
    if (i > firstOf(y, i)) return i - 1;
    var j = i;
    while (j + 1 < y.members.items.len and y.members.items[j + 1].ring == y.members.items[i].ring) j += 1;
    return j;
}

/// New geometry of `of`'s kind, its vars fixed (they follow).
fn blank(s: *Sketch, a: Allocator, of: GeomId) Allocator.Error!GeomId {
    const g = s.geometry.items[of];
    return s.add(a, .{ .kind = try blankKind(s, a, g), .construction = g.construction, .physical_when = try a.dupe(u8, g.physical_when) });
}

fn blankKind(s: *Sketch, a: Allocator, g: root.Geometry) Allocator.Error!@FieldType(root.Geometry, "kind") {
    return switch (g.kind) {
        .segment => |x| .{ .segment = .{ .a = try s.pt(a, s.val(x.a), true), .b = try s.pt(a, s.val(x.b), true) } },
        .circle => |x| .{ .circle = .{ .c = try s.pt(a, s.val(x.c), true), .r = try s.newVar(a, s.vars.items[x.r], true) } },
        .arc => |x| .{ .arc = .{ .c = try s.pt(a, s.val(x.c), true), .a = try s.pt(a, s.val(x.a), true), .b = try s.pt(a, s.val(x.b), true) } },
        else => g.kind,
    };
}

/// Brings every offset in step with what an edit did to its originals:
/// parallels of what is gone go; a circle trimmed gets an arc; one
/// exploded lets its parallels go, ordinary, joined at their corners.
/// `symmetry.sync` calls it, then links.
pub fn tidy(s: *Sketch, a: Allocator) composite.Error!void {
    for (0..s.offsets.items.len) |yi| {
        var y = s.offsets.items[yi];
        if (y.removed) continue;
        defer s.offsets.items[yi] = y;
        const grouped = if (s.groups.get(y.group)) |g| g.kind == .offset else |_| false;
        // An unknown no longer, once it is nothing's.
        defer if (y.removed) {
            s.fixed.items[y.distance] = true;
        };
        if (!grouped) {
            y.removed = true;
            for (y.members.items, 0..) |m, i| {
                if (s.geometry.items[m.g].removed) continue;
                var buf: [10]VarId = undefined;
                for (s.varsOf(s.geometry.items[m.g], &buf)) |v| s.fixed.items[v] = false;
                const next = joined(s, y, i) orelse continue;
                if (s.geometry.items[next.g].removed) continue;
                _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = m.g, .role = if (m.back) .start else .end }, .{ .geom = next.g, .role = if (next.back) .end else .start } } } });
            }
            continue;
        }
        var k: usize = 0;
        while (k < y.members.items.len) {
            const m = y.members.items[k];
            if (m.ring <= copiesOf(s, y.group) and canOffset(s, m.of) and !s.geometry.items[m.g].removed) {
                k += 1;
                continue;
            }
            if (!s.geometry.items[m.g].removed) try s.removeGeometry(m.g);
            const list = &(try s.groups.get(y.group)).geometry;
            if (std.mem.indexOfScalar(GeomId, list.items, m.g)) |i| _ = list.orderedRemove(i);
            s.geometry.items[m.g].group = root.group.none;
            _ = y.members.orderedRemove(k);
        }
        if (y.members.items.len == 0) {
            try s.groups.remove(a, y.group);
            y.removed = true;
            continue;
        }
        // Parallels further on, as many as there should be.
        var ring = y.members.items[y.members.items.len - 1].ring + 1;
        const run_len = for (y.members.items, 0..) |m, i| {
            if (m.ring != y.members.items[0].ring) break i;
        } else y.members.items.len;
        while (ring <= copiesOf(s, y.group)) : (ring += 1) for (0..run_len) |i| {
            const m = y.members.items[i];
            const g = try blank(s, a, m.of);
            try s.groups.addGeometry(a, s.geometry.items, g, y.group);
            try y.members.append(a, .{ .g = g, .of = m.of, .back = m.back, .ring = ring });
        };
        for (y.members.items) |m| {
            const from = s.geometry.items[m.of];
            if (std.meta.activeTag(from.kind) != std.meta.activeTag(s.geometry.items[m.g].kind)) s.geometry.items[m.g].kind = try blankKind(s, a, from);
            s.geometry.items[m.g].construction = from.construction;
        }
    }
}

/// What the parallels' vars follow, added to the symmetries' (from
/// `symmetry.link`, which starts the table).
pub fn link(s: *Sketch, a: Allocator) Allocator.Error!void {
    for (s.offsets.items) |y| {
        if (y.removed) continue;
        const L = struct {
            fn put(sk: *Sketch, v: VarId, f: root.geometry.Follow) void {
                sk.follow.items[v] = f;
                sk.fixed.items[v] = true;
            }
            fn side(sk: *const Sketch, m: Member, last: bool) Joint.Side {
                const g = sk.geometry.items[m.of];
                return .{ .mat = sk.groups.matrix(g.group), .of = switch (g.kind) {
                    .segment => |x| .{ .line = if (m.back) .{ x.b, x.a } else .{ x.a, x.b } },
                    .arc => |x| .{ .arc = .{ .c = x.c, .p = if (m.back != last) x.b else x.a, .turn = turnOf(sk, .{ .g = m.of, .back = m.back }) } },
                    else => unreachable,
                } };
            }
            fn way(sk: *const Sketch, m: Member, last: bool) ?Point {
                const c = curveOf(sk, .{ .g = m.of, .back = m.back }) orelse return null;
                const v: Point = switch (c) {
                    .line => |l| .{ .x = l[1].x - l[0].x, .y = l[1].y - l[0].y },
                    .arc => |r| blk: {
                        const p = endOf(sk, .{ .g = m.of, .back = m.back }, last) orelse return null;
                        break :blk .{ .x = -(p.y - r.c.y) * r.turn, .y = (p.x - r.c.x) * r.turn };
                    },
                };
                const n = std.math.hypot(v.x, v.y);
                return if (n > 0) .{ .x = v.x / n, .y = v.y / n } else null;
            }
        };
        for (y.members.items, 0..) |m, i| {
            const times: f64 = @floatFromInt(m.ring);
            const by: u32 = @intCast(s.joints.items.len);
            const from = s.geometry.items[m.of];
            const to = s.geometry.items[m.g];
            const mat = s.groups.matrix(from.group);
            if (from.kind == .circle or from.kind == .arc) {
                const op: u32 = @intCast(s.image_ops.items.len);
                try s.image_ops.append(a, .{ .mat = mat });
                const src = if (from.kind == .circle) from.kind.circle.c else from.kind.arc.c;
                const c = if (to.kind == .circle) to.kind.circle.c else to.kind.arc.c;
                L.put(s, c.x, .{ .by = op, .src = src, .what = .x });
                L.put(s, c.y, .{ .by = op, .src = src, .what = .y });
            }
            if (from.kind == .circle) {
                const r = from.kind.circle;
                try s.joints.append(a, .{ .d = y.distance, .times = times, .in = .{ .mat = mat, .of = .{ .arc = .{ .c = r.c, .p = r.c, .turn = 1 } } } });
                L.put(s, to.kind.circle.r, .{ .by = by, .src = .{ .x = r.r, .y = r.r }, .what = .grown });
                continue;
            }
            // Its start, as run, and its end.
            for ([_]bool{ false, true }) |last| {
                const j: u32 = @intCast(s.joints.items.len);
                const other: ?Member = if (last) joined(s, y, i) else if (joined(s, y, before(y, i)) != null) y.members.items[before(y, i)] else null;
                const mine = L.side(s, m, last);
                const its: ?Joint.Side = if (other) |o| L.side(s, o, !last) else null;
                var smooth = false;
                if (other) |o| if (L.way(s, m, last)) |t| if (L.way(s, o, !last)) |u| {
                    smooth = @abs(t.x * u.y - t.y * u.x) < 1e-5 and t.x * u.x + t.y * u.y > 0;
                };
                try s.joints.append(a, .{ .d = y.distance, .times = times, .in = if (last) mine else its, .out = if (last) its else mine, .smooth = smooth });
                const at_b = last != m.back;
                const p = switch (to.kind) {
                    .segment => |x| if (at_b) x.b else x.a,
                    .arc => |x| if (at_b) x.b else x.a,
                    else => unreachable,
                };
                L.put(s, p.x, .{ .by = j, .src = p, .what = .joint_x });
                L.put(s, p.y, .{ .by = j, .src = p, .what = .joint_y });
            }
        }
    }
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

fn near(p: Point, x: f64, y: f64) !void {
    try testing.expectApproxEqAbs(x, p.x, 1e-6);
    try testing.expectApproxEqAbs(y, p.y, 1e-6);
}

fn at(s: *const Sketch, g: GeomId, role: Role) !Point {
    return s.point(.{ .geom = g, .role = role });
}

fn parallel(s: *const Sketch, id: GroupId, of: GeomId) !GeomId {
    for ((ofGroup(s, id) orelse return error.TestUnexpectedResult).members.items) |m| if (m.of == of) return m.g;
    return error.TestUnexpectedResult;
}

test "an outline offset inwards: corners sharp, one unknown added, held by a dimension, led by a drag" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const P = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 40, .y = 0 }, .{ .x = 40, .y = 30 }, .{ .x = 0, .y = 30 } };
    var g: [4]GeomId = undefined;
    for (0..4) |i| g[i] = try s.addSegment(a, P[i], P[(i + 1) % 4], false);
    for (0..4) |i| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g[i], .role = .end }, .{ .geom = g[(i + 1) % 4], .role = .start } } } });
    _ = try s.solve(a);
    const free = (try s.analyse(a, a)).dof;
    const path = try run(&s, a, g[1], null);
    try testing.expectEqual(4, path.len);
    const d = reach(&s, path, .{ .x = 5, .y = 15 });
    try testing.expectApproxEqAbs(5, d, 1e-9);
    try testing.expectError(error.TooFar, add(&s, a, path, 16, 1));
    try testing.expectEqual(free, (try s.analyse(a, a)).dof);
    const id = try add(&s, a, path, d, 1);
    const bottom = try parallel(&s, id, g[0]);
    const right = try parallel(&s, id, g[1]);
    try near(try at(&s, bottom, .start), 5, 5);
    try near(try at(&s, bottom, .end), 35, 5);
    try testing.expectEqual(free + 1, (try s.analyse(a, a)).dof);
    try testing.expectEqual(2, (try s.profiles(a)).wires.len);
    // Led by its side, the outline as it was.
    _ = try s.dragSegment(a, a, right, .{ .x = -2, .y = 1 });
    try near(try at(&s, bottom, .start), 7, 7);
    try near(try at(&s, g[1], .start), 40, 0);
    // A dimension between a side and its parallel holds it.
    const dim = try s.addConstraint(a, .{ .kind = .{ .line_distance = .{ .p = .{ .geom = bottom, .role = .start }, .line = g[0], .value = 4 } } });
    try testing.expect((try s.solve(a)).solved);
    const an = try s.analyse(a, a);
    try testing.expectEqual(free, an.dof);
    try testing.expectEqual(0, an.redundant.len);
    try near(try at(&s, right, .end), 36, 26);
    try near(try at(&s, g[2], .start), 40, 30);
    // A corner of the outline moved: the parallels go with it.
    _ = try s.drag(a, a, .{ .geom = g[1], .role = .end }, .{ .x = 50, .y = 40 });
    try testing.expect((try s.solve(a)).solved);
    try testing.expectApproxEqAbs(4, distanceOf(&s, ofGroup(&s, id).?.*), 1e-6);
    try s.removeConstraint(dim);
    // Exploded: its corners still joined.
    try s.ungroup(a, id);
    try root.symmetry.sync(&s, a);
    _ = try s.drag(a, a, .{ .geom = bottom, .role = .end }, .{ .x = 30, .y = 9 });
    try near(try at(&s, right, .start), 30, 9);
}

test "lines and arcs offset: a slot's smooth joins, arcs cut by lines and by arcs, a circle" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A slot, 20 long and 10 across.
    const l0 = try s.addSegment(a, .{ .x = 0, .y = -5 }, .{ .x = 20, .y = -5 }, false);
    const r1 = try s.addArc(a, .{ .x = 20, .y = 0 }, .{ .x = 20, .y = -5 }, .{ .x = 20, .y = 5 }, false);
    _ = try s.addSegment(a, .{ .x = 0, .y = 5 }, .{ .x = 20, .y = 5 }, false);
    _ = try s.addArc(a, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 5 }, .{ .x = 0, .y = -5 }, false);
    const slot = try run(&s, a, l0, null);
    try testing.expectEqual(4, slot.len);
    // Outside, 2 off.
    const id = try add(&s, a, slot, reach(&s, slot, .{ .x = 10, .y = -7 }), 1);
    const q = try parallel(&s, id, r1);
    try near(try at(&s, q, .start), 20, -7);
    try near(try at(&s, q, .end), 20, 7);
    // A half disc, its line cut by its arc, inside.
    const l2 = try s.addSegment(a, .{ .x = 90, .y = 0 }, .{ .x = 110, .y = 0 }, false);
    const r2 = try s.addArc(a, .{ .x = 100, .y = 0 }, .{ .x = 110, .y = 0 }, .{ .x = 90, .y = 0 }, false);
    const half = try run(&s, a, r2, null);
    const id2 = try add(&s, a, half, reach(&s, half, .{ .x = 100, .y = 3 }), 1);
    const w = @sqrt(49.0 - 9.0);
    try near(try at(&s, try parallel(&s, id2, l2), .end), 100 + w, 3);
    try near(try at(&s, try parallel(&s, id2, r2), .end), 100 - w, 3);
    try testing.expectError(error.TooFar, add(&s, a, half, 6, 1));
    // A lens of two arcs.
    const u = try s.addArc(a, .{ .x = 200, .y = -6 }, .{ .x = 208, .y = 0 }, .{ .x = 192, .y = 0 }, false);
    _ = try s.addArc(a, .{ .x = 200, .y = 6 }, .{ .x = 192, .y = 0 }, .{ .x = 208, .y = 0 }, false);
    const lens = try run(&s, a, u, null);
    const id3 = try add(&s, a, lens, 1, 1);
    try near(try at(&s, try parallel(&s, id3, u), .start), 200 + @sqrt(81.0 - 36.0), 0);
    // A circle, grown; its parallel's radius held holds the distance.
    const c = try s.addCircle(a, .{ .x = 0, .y = 50 }, 4, false);
    const id4 = try add(&s, a, try run(&s, a, c, null), -3, 1);
    const big = try parallel(&s, id4, c);
    _ = try s.addConstraint(a, .{ .kind = .{ .fixed = .{ .p = .{ .geom = c, .role = .centre }, .at = .{ .x = 1, .y = 50 } } } });
    try testing.expect((try s.solve(a)).solved);
    try testing.expectApproxEqAbs(7, s.vars.items[s.geometry.items[big].kind.circle.r], 1e-7);
    try near(try at(&s, big, .centre), 1, 50);
    try testing.expect((try s.profiles(a)).open == 0);
    // Trimmed, a side of the slot splits and its parallel with it.
    const x0 = try s.addSegment(a, .{ .x = 8, .y = -20 }, .{ .x = 8, .y = 0 }, false);
    const x1 = try s.addSegment(a, .{ .x = 12, .y = -20 }, .{ .x = 12, .y = 0 }, false);
    _ = .{ x0, x1 };
    const m = try root.trim.trim(&s, a, l0, .{ .x = 10, .y = -5 });
    try root.symmetry.sync(&s, a);
    try near(try at(&s, try parallel(&s, id, m.second.?), .start), 12, -7);
    try near(try at(&s, try parallel(&s, id, l0), .end), 8, -7);
}

test "a parallel mirrored, and a mirrored run given a parallel: all follow" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const g = try s.addSegment(a, .{ .x = 0, .y = 10 }, .{ .x = 10, .y = 10 }, false);
    const h = try s.addArc(a, .{ .x = 10, .y = 5 }, .{ .x = 15, .y = 5 }, .{ .x = 10, .y = 10 }, false);
    // Mirrored across the y axis, the whole run then offset outwards.
    _ = try root.symmetry.add(&s, a, &.{ g, h }, .{ .line = 2, .mirrored = true });
    const path = try run(&s, a, g, null);
    try testing.expectEqual(4, path.len);
    const id = try add(&s, a, path, reach(&s, path, .{ .x = 5, .y = 12 }), 1);
    const over = try parallel(&s, id, h);
    try near(try at(&s, over, .start), 17, 5);
    // And that parallel mirrored across the x axis.
    const down = try root.symmetry.add(&s, a, &.{over}, .{ .line = 1, .mirrored = true });
    const low = root.symmetry.ofGroup(&s, down).?.images.items[0].g;
    try near(try at(&s, low, .end), 17, -5);
    _ = try s.drag(a, a, .{ .geom = h, .role = .start }, .{ .x = 18, .y = 5 });
    try root.symmetry.sync(&s, a);
    const p = try at(&s, h, .start);
    const c = try at(&s, h, .centre);
    const q = try at(&s, low, .end);
    const r = std.math.hypot(p.x - c.x, p.y - c.y);
    try near(q, c.x + (p.x - c.x) * (r + 2) / r, -(c.y + (p.y - c.y) * (r + 2) / r));
    // The copy goes with what it is of.
    try s.removeGeometry(h);
    try root.symmetry.sync(&s, a);
    try testing.expect(s.geometry.items[over].removed and s.geometry.items[low].removed);
    try testing.expect((try s.solve(a)).solved);
}

test "several parallels, evenly spaced: as many as fit, more or fewer after, the inner dragged" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const P = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 40, .y = 0 }, .{ .x = 40, .y = 30 }, .{ .x = 0, .y = 30 } };
    var g: [4]GeomId = undefined;
    for (0..4) |i| g[i] = try s.addSegment(a, P[i], P[(i + 1) % 4], false);
    const path = try run(&s, a, g[0], null);
    // Inwards, 4 apart: three fit in 30.
    const id = try add(&s, a, path, 4, 6);
    try testing.expectEqual(3, copiesOf(&s, id));
    const y = struct {
        fn f(sk: *const Sketch, o: GroupId) Offset {
            return ofGroup(sk, o).?.*;
        }
    }.f;
    try testing.expectEqual(12, y(&s, id).members.items.len);
    const third = for (y(&s, id).members.items) |m| {
        if (m.of == g[0] and m.ring == 3) break m.g;
    } else unreachable;
    try near(try at(&s, third, .start), 12, 12);
    try near(try at(&s, third, .end), 28, 12);
    try testing.expectEqual(4, (try s.profiles(a)).wires.len);
    // Closer, and more of them: those there keep their IDs.
    try setProp(&s, a, id, "distance", 2);
    try setProp(&s, a, id, "copies", 5);
    try near(try at(&s, third, .start), 6, 6);
    try testing.expectEqual(20, y(&s, id).members.items.len);
    // The third led: all move, evenly, no further than all fit.
    _ = try s.dragSegment(a, a, third, .{ .x = 0, .y = 1.5 });
    try testing.expectApproxEqAbs(2.5, distanceOf(&s, y(&s, id)), 1e-6);
    try setProp(&s, a, id, "to", 9);
    try testing.expectApproxEqAbs(3, distanceOf(&s, y(&s, id)), 1e-6);
    try testing.expectEqual(5, copiesOf(&s, id));
    // Further off: fewer fit; outside, any number.
    try setProp(&s, a, id, "distance", 7);
    try testing.expectEqual(2, copiesOf(&s, id));
    try setProp(&s, a, id, "side", 0);
    try setProp(&s, a, id, "copies", 9);
    try testing.expectEqual(9, copiesOf(&s, id));
    try testing.expect((try s.solve(a)).solved);
    try testing.expectEqual(0, (try s.analyse(a, a)).redundant.len);
}

test "offset as it is drawn: a run goes on, a turn too tight is told, closed it is one, both sides" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const before_it = try s.addSegment(a, .{ .x = -20, .y = 0 }, .{ .x = 0, .y = 0 }, false);
    const live = struct {
        fn f(sk: *const Sketch) usize {
            var n: usize = 0;
            for (sk.offsets.items) |y| if (!y.removed) {
                n += 1;
            };
            return n;
        }
        fn any(b: []const bool) bool {
            return std.mem.indexOfScalar(bool, b, true) != null;
        }
    };
    const P = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 30, .y = 0 }, .{ .x = 30, .y = 30 }, .{ .x = 0, .y = 30 }, .{ .x = 0, .y = 0 } };
    var g: [4]GeomId = undefined;
    for (0..4) |i| {
        g[i] = try s.addSegment(a, P[i], P[i + 1], false);
        try cover(&s, a, &.{g[i]}, 3, 2, true);
        try testing.expectEqual(1, live.f(&s));
        try testing.expect(!live.any(try tight(&s, a)));
    }
    // Not what was there before.
    const y = s.offsets.items[0];
    try testing.expectEqual(8, y.members.items.len);
    for (y.members.items) |m| try testing.expect(m.of != before_it);
    for (y.members.items) |m| if (m.of == g[0] and m.ring == 2) try near(try at(&s, m.g, .start), 6, 6);
    // Clockwise, inside still; both sides, two offsets.
    const Q = [_]Point{ .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 9 }, .{ .x = 120, .y = 9 }, .{ .x = 120, .y = 0 } };
    var h: [4]GeomId = undefined;
    for (0..4) |i| h[i] = try s.addSegment(a, Q[i], Q[(i + 1) % 4], false);
    try cover(&s, a, &h, 2, 1, false);
    try cover(&s, a, &h, -2, 1, false);
    try testing.expectEqual(3, live.f(&s));
    try near(try at(&s, try parallel(&s, s.offsets.items[1].group, h[0]), .start), 102, 2);
    try near(try at(&s, try parallel(&s, s.offsets.items[2].group, h[0]), .start), 98, -2);
    // A step shorter than its turns need, drawn on from a run.
    const u = try s.addSegment(a, .{ .x = 200, .y = 0 }, .{ .x = 220, .y = 0 }, false);
    try cover(&s, a, &.{u}, 5, 1, true);
    const v = try s.addSegment(a, .{ .x = 220, .y = 0 }, .{ .x = 220, .y = 4 }, false);
    try cover(&s, a, &.{v}, 5, 1, true);
    const w = try s.addSegment(a, .{ .x = 220, .y = 4 }, .{ .x = 200, .y = 4 }, false);
    try cover(&s, a, &.{w}, 5, 1, true);
    try testing.expectEqual(4, live.f(&s));
    const id = s.offsets.items[3].group;
    const no = try tight(&s, a);
    try testing.expect(no[try parallel(&s, id, v)]);
    try testing.expect(!no[try parallel(&s, id, u)]);
    // Given room, it is none.
    _ = try s.dragSegment(a, a, w, .{ .x = 0, .y = 20 });
    _ = try s.drag(a, a, .{ .geom = v, .role = .end }, .{ .x = 220, .y = 24 });
    try testing.expect(!live.any(try tight(&s, a)));
}

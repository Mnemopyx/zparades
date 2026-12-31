//! Copies of geometry with what holds it together (Mnemopyx, 2026-12-31:
//! "Copy and paste should share code with copying transforms"): chosen
//! geometry, its objects whole, and the constraints among it, put through a
//! move, a turn or a reflection, into the same sketch or another.
//!
//! What is made is a thing of its own, following nothing. What a constraint
//! says of a direction of the sheet can't hold on a copy turned by other
//! than quarters: lines that were level or upright are held parallel or
//! square to each other instead. A constraint to anything not copied (the
//! axes too) is left out. Both are counted (`Report`), to be told.
//!
//! An object keeps its members' own coordinates and is turned by its
//! transform, so a rectangle turned is a rectangle still.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const composite = @import("composite.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const Geometry = root.Geometry;
const GeomId = root.GeomId;
const PointRef = root.PointRef;
const GroupId = root.GroupId;
const Constraint = root.Constraint;
const VarId = root.VarId;
const geometry = root.geometry;
const none = root.group.none;

pub const Error = composite.Error || error{NothingToCopy};

pub const Report = struct {
    /// Constraints left out: they reached something not copied, or held a
    /// place on the sheet.
    outside: u32 = 0,
    /// Left out: of a direction the copy no longer has.
    turned: u32 = 0,
};

pub const Copied = struct {
    /// Per geometry of the source: its copy.
    map: []const ?GeomId,
    /// Per geometry of the source: its ends changed places (a
    /// counter-clockwise curve reflected).
    swapped: []const bool,
    report: Report,

    pub fn get(c: Copied, g: GeomId) ?GeomId {
        return if (g < c.map.len) c.map[g] else null;
    }

    pub fn point(c: Copied, p: PointRef) ?PointRef {
        var q = p;
        q.geom = c.get(p.geom) orelse return null;
        if (c.swapped[p.geom]) q.role = swap(p.role);
        return q;
    }

    /// The copies' geometry, in the originals' order (in `a`).
    pub fn geometries(c: Copied, a: Allocator) Allocator.Error![]const GeomId {
        var out: std.ArrayList(GeomId) = .empty;
        for (c.map) |g| if (g) |x| try out.append(a, x);
        return out.items;
    }
};

const Role = @FieldType(geometry.PointRef, "role");

fn swap(r: Role) Role {
    return switch (r) {
        .start => .end,
        .end => .start,
        else => r,
    };
}

/// Whether `g` is anything to copy: not the axes, nor removed.
pub fn canCopy(s: *const Sketch, g: GeomId) bool {
    return g < s.geometry.items.len and !s.geometry.items[g].removed and !s.geometry.items[g].reference;
}

/// Copies geometry `gs` of `from` into `s` through `by`, which moves, turns
/// or reflects and keeps sizes. `from` may be `s`. The map is in `scratch`.
/// Nothing is solved: what is made holds already. Whoever keeps the sketch
/// calls `symmetry.sync` after, as after any edit.
pub fn add(s: *Sketch, a: Allocator, scratch: Allocator, from: *const Sketch, gs: []const GeomId, by: geom.Affine) Error!Copied {
    return addApart(s, a, scratch, from, gs, by, none);
}

/// `add`, object `apart` of `from` not copied as one: what is in it is, as
/// ordinary geometry and objects.
pub fn addApart(s: *Sketch, a: Allocator, scratch: Allocator, from: *const Sketch, gs: []const GeomId, by: geom.Affine, apart: GroupId) Error!Copied {
    if (!rigid(by)) return error.WrongKind;
    const elsewhere = from != s;
    // The source as it is, when it is also where the copies go.
    const src = if (elsewhere) from else blk: {
        const c = try scratch.create(Sketch);
        c.* = try from.clone(scratch);
        break :blk c;
    };
    const geos = src.geometry.items;
    const groups = src.groups.list.items;
    const flip = by.det() < 0;
    const move = plain(by);
    var m: Maps = .{
        .geoms = try scratch.alloc(?u32, geos.len),
        .vars = try scratch.alloc(?u32, src.vars.items.len),
        .groups = try scratch.alloc(?u32, groups.len),
        .swapped = try scratch.alloc(bool, geos.len),
    };
    inline for (.{ m.geoms, m.vars, m.groups }) |l| @memset(l, null);
    @memset(m.swapped, false);

    // What goes: a place held for each until all are known.
    for (gs) |g| {
        if (!canCopy(src, g)) continue;
        const o = composite.objectOf(src, g) orelse {
            m.geoms[g] = 0;
            continue;
        };
        if (loose(groups[o].kind)) {
            m.geoms[g] = 0;
            continue;
        }
        var all: std.ArrayList(GeomId) = .empty;
        try src.groups.internalGeometry(scratch, o, &all);
        for (all.items) |x| if (canCopy(src, x)) {
            m.geoms[x] = 0;
        };
    }
    // A fill goes with all of its outline or not at all; and neither it nor
    // a dial has a mirror image.
    for (geos, m.geoms) |g, *to| if (to.* != null) switch (g.kind) {
        .tessellation => |t| if (flip or !m.pieces(src.tilings.items[t.outline].pieces.items)) {
            to.* = null;
        },
        .polar_grid => if (flip) {
            to.* = null;
        },
        else => {},
    };
    const first: GeomId = @intCast(s.geometry.items.len);
    var next = first;
    for (m.geoms) |*to| if (to.* != null) {
        to.* = next;
        next += 1;
    };
    if (next == first) return error.NothingToCopy;

    // The groups all of whose geometry goes. Reflected, an object is not
    // one of its kind any more: its geometry goes alone.
    var n_groups: u32 = @intCast(s.groups.list.items.len);
    for (groups, m.groups, 0..) |g, *to, i| {
        if (g.removed or i == apart or loose(g.kind) or (flip and g.kind != .plain)) continue;
        var all: std.ArrayList(GeomId) = .empty;
        try src.groups.internalGeometry(scratch, @intCast(i), &all);
        var any = false;
        const whole = for (all.items) |x| {
            if (geos[x].removed) continue;
            if (m.geoms[x] == null) break false;
            any = true;
        } else true;
        if (!whole or !any) continue;
        to.* = n_groups;
        n_groups += 1;
    }
    // Counter-clockwise curves run the other way reflected.
    if (flip) for (geos, m.geoms, m.swapped) |g, to, *sw| {
        sw.* = to != null and (g.kind == .arc or g.kind == .ellipse);
    };

    for (geos, m.geoms, m.swapped) |g, to, sw| {
        if (to == null) continue;
        const home = m.home(src, g.group);
        var buf: [10]VarId = undefined;
        for (src.varsOf(g, &buf)) |v| if (m.vars[v] == null) {
            m.vars[v] = try s.newVar(a, src.vars.items[v], src.fixed.items[v] and home != none);
        };
        var n = g;
        if (n.kind == .tessellation) {
            var o: root.tessellation.Outline = .{};
            for (src.tilings.items[g.kind.tessellation.outline].pieces.items) |p| try o.pieces.append(a, m.of(p).?);
            n.kind.tessellation.outline = @intCast(s.tilings.items.len);
            try s.tilings.append(a, o);
        }
        if (!m.refs(&n.kind)) unreachable;
        if (sw) switch (n.kind) {
            .arc => |*x| std.mem.swap(root.Pt, &x.a, &x.b),
            .ellipse => |*x| if (x.ends) |*e| std.mem.swap(root.Pt, &e[0], &e[1]),
            else => {},
        };
        n.physical_when = try a.dupe(u8, g.physical_when);
        n.group = none;
        const id = try s.add(a, n);
        std.debug.assert(id == to.?);
        if (home == none) {
            // Out of what stays behind, as it was drawn there.
            composite.mapGeometry(s, &.{id}, src.groups.matrix(g.group).then(by));
        } else {
            // In its own coordinates, moved with its object's frame.
            if (move) composite.mapGeometry(s, &.{id}, by);
            s.geometry.items[id].group = home;
        }
    }

    for (groups, m.groups, 0..) |g, to, i| {
        if (to == null) continue;
        var n = try one(g, a);
        n.parent = m.home(src, g.parent);
        n.pivot = if (g.pivot) |p| m.of(p) else null;
        for (n.paramList()) |*p| _ = m.refs(&p.measure.kind);
        if (move) {
            n.frame.x += by.e;
            n.frame.y += by.f;
        }
        if (n.parent == none and (!move or g.parent != none)) {
            // Turned whole, its members as they are.
            const f: geom.Point = .{ .x = n.frame.x, .y = n.frame.y };
            const whole = if (move) Affine.translate(-by.e, -by.f).then(src.groups.matrix(@intCast(i))).then(by) else src.groups.matrix(@intCast(i)).then(by);
            const at = whole.apply(f);
            n.xf = geom.Transform.fromLinear(whole) orelse return error.WrongKind;
            // (Exactly itself, so that what sees through a turn does.)
            if (@abs(n.xf.scale_x - n.xf.scale_y) < 1e-12) n.xf.scale_y = n.xf.scale_x;
            if (@abs(n.xf.skew_x) < 1e-12) n.xf.skew_x = 0;
            n.shift = .{ .x = at.x - f.x, .y = at.y - f.y };
        }
        try s.groups.list.append(a, n);
    }
    try s.groups.rebuild(a, s.geometry.items, s.constraints.items);

    for (src.picture_links.items) |l| if (l.group < groups.len) if (m.groups[l.group]) |to| {
        try s.picture_links.append(a, .{ .group = to, .name = try a.dupe(u8, l.name), .image = l.image });
    };
    // Paths marked in parts, when all of the path goes.
    const wire_to = try scratch.alloc(?u32, src.wires.items.len);
    for (src.wires.items, wire_to) |w, *to| {
        to.* = null;
        if (flip or w.removed or w.pieces.items.len == 0 or !m.pieces(w.pieces.items)) continue;
        var n = w;
        n.pieces = .empty;
        for (w.pieces.items) |p| try n.pieces.append(a, m.of(p).?);
        to.* = @intCast(s.wires.items.len);
        try s.wires.append(a, n);
    }

    var c: Constraints = .{ .s = s, .a = a, .src = src, .m = &m, .by = by, .wires = wire_to, .elsewhere = elsewhere };
    try c.copy(scratch);
    root.sets.tidy(s);
    return .{ .map = m.geoms, .swapped = m.swapped, .report = c.report };
}

const Affine = geom.Affine;

fn rigid(m: Affine) bool {
    const e = 1e-9;
    return @abs(m.a * m.a + m.b * m.b - 1) < e and @abs(m.c * m.c + m.d * m.d - 1) < e and @abs(m.a * m.c + m.b * m.d) < e;
}

/// Whether `m` only moves.
fn plain(m: Affine) bool {
    return @abs(m.a - 1) < 1e-12 and @abs(m.d - 1) < 1e-12 and @abs(m.b) < 1e-12 and @abs(m.c) < 1e-12;
}

/// Objects that are how their geometry follows something else, or is made
/// from it: what is copied of one is ordinary geometry.
fn loose(k: root.group.Kind) bool {
    return switch (k) {
        .symmetry, .offset, .guide, .linked, .external, .connection, .caption => true,
        else => false,
    };
}

/// A copy of group `g` alone, its object its own, its member lists empty.
fn one(g: root.group.Group, a: Allocator) Allocator.Error!root.group.Group {
    var list = [1]root.group.Group{g};
    list[0].geometry = .empty;
    list[0].constraints = .empty;
    list[0].children = .empty;
    var it: root.group.Groups = .{};
    it.list.items = &list;
    var c = try it.clone(a);
    const n = c.list.items[0];
    c.list.items.len = 0;
    c.list.deinit(a);
    return n;
}

/// What became of the source's lists' items.
const Maps = struct {
    geoms: []?u32,
    vars: []?u32,
    groups: []?u32,
    /// Its ends change places: a counter-clockwise curve reflected.
    swapped: []bool,

    /// The copy of the innermost group about `g` that goes.
    fn home(m: *const Maps, src: *const Sketch, g: GroupId) GroupId {
        if (g == none or g >= m.groups.len) return none;
        if (m.groups[g]) |to| return to;
        return if (src.groups.list.items[g].removed) none else m.home(src, src.groups.parentOf(g));
    }

    fn pieces(m: *const Maps, ps: []const geometry.Piece) bool {
        for (ps) |p| if (m.of(p) == null) return false;
        return true;
    }

    /// `x` naming the copies, or null when it names something not copied.
    fn of(m: *const Maps, x: anytype) ?@TypeOf(x) {
        var q = x;
        return if (m.refs(&q)) q else null;
    }

    /// Everything `p` names by index (its types say which fields do:
    /// `_fields`, `index_of`) made to name its copy; false when one was
    /// not copied (`p` is then half done).
    fn refs(m: *const Maps, p: anytype) bool {
        const T = @typeInfo(@TypeOf(p)).pointer.child;
        switch (@typeInfo(T)) {
            .@"struct" => {
                if (T == geometry.PointRef and p.geom < m.swapped.len and m.swapped[p.geom]) p.role = swap(p.role);
                inline for (comptime std.meta.fieldNames(T)) |f| {
                    if (comptime target(T, f)) |To| {
                        if (!m.index(To, &@field(p, f))) return false;
                    } else if (!m.refs(&@field(p, f))) return false;
                }
                return true;
            },
            .@"union" => switch (p.*) {
                // (Linear's and Who's: a bare geometry.)
                inline else => |*x, tag| return if (comptime @TypeOf(x.*) == GeomId and std.mem.eql(u8, @tagName(tag), "geom")) m.index(Geometry, x) else m.refs(x),
            },
            .optional => return if (p.*) |*x| m.refs(x) else true,
            .array => {
                for (p) |*x| if (!m.refs(x)) return false;
                return true;
            },
            else => return true,
        }
    }

    fn index(m: *const Maps, comptime To: type, p: anytype) bool {
        switch (@typeInfo(@typeInfo(@TypeOf(p)).pointer.child)) {
            .optional => return if (p.*) |*x| m.index(To, x) else true,
            .array => {
                for (p) |*x| if (!m.index(To, x)) return false;
                return true;
            },
            else => {},
        }
        const list = switch (To) {
            f64 => m.vars,
            Geometry => m.geoms,
            else => m.groups,
        };
        if (p.* >= list.len) return To != f64 and To != Geometry;
        p.* = list[p.*] orelse return false;
        return true;
    }

    fn target(comptime T: type, comptime name: []const u8) ?type {
        if (!@hasDecl(T, "_fields") or !@hasField(@TypeOf(T._fields), name)) return null;
        const f = @field(T._fields, name);
        return if (@TypeOf(f) != @TypeOf(.enum_literal) and @hasField(@TypeOf(f), "index_of")) f.index_of else null;
    }
};

/// The source's constraints, made to hold the copies.
const Constraints = struct {
    s: *Sketch,
    a: Allocator,
    src: *const Sketch,
    m: *const Maps,
    by: Affine,
    wires: []const ?u32,
    elsewhere: bool,
    report: Report = .{},
    /// A line that was level or upright, which the rest are held to.
    lead: ?struct { g: GeomId, upright: bool, alone: bool = true } = null,

    fn copy(c: *Constraints, scratch: Allocator) Error!void {
        var next: u32 = 0;
        for (c.s.constraints.items) |k| if (k.kind == .member) {
            next = @max(next, k.kind.member.set + 1);
        };
        var sets: std.AutoHashMapUnmanaged(u32, u32) = .empty;
        for (c.src.constraints.items) |k| {
            var n = k;
            // What it held is all left where it was: nothing of it is lost.
            if (!c.touches(k)) continue;
            if (n.kind == .path_length) {
                n.kind.path_length.wire = (if (k.kind.path_length.wire < c.wires.len) c.wires[k.kind.path_length.wire] else null) orelse {
                    c.report.outside += 1;
                    continue;
                };
            } else if (!c.m.refs(&n.kind)) {
                c.report.outside += 1;
                continue;
            }
            if (n.kind == .member) {
                const e = try sets.getOrPut(scratch, n.kind.member.set);
                if (!e.found_existing) {
                    e.value_ptr.* = next;
                    next += 1;
                }
                n.kind.member.set = e.value_ptr.*;
            }
            // Names are the originals' own.
            n.name = "";
            n.expr = if (k.expr.len > 0 and (!c.elsewhere or means(c.s, c.src, k.expr))) try c.a.dupe(u8, k.expr) else "";
            if (!plain(c.by)) n.place.sigil = null;
            const home = if (k.group < c.m.groups.len) c.m.groups[k.group] else null;
            if (home) |h| {
                // An object's own, in its own coordinates: as it was.
                n.group = h;
                try c.s.constraints.append(c.a, n);
                const id: root.ConstraintId = @intCast(c.s.constraints.items.len - 1);
                try c.s.groups.list.items[h].constraints.append(c.a, id);
                continue;
            }
            // One in a group left behind, turned as a whole.
            const by = c.src.groups.matrix(k.group).then(c.by);
            if (!plain(by)) {
                if (!c.scaled(&n, by)) {
                    c.report.turned += 1;
                    continue;
                }
                if (!c.turn(&n, k, by)) continue;
            }
            if (n.kind == .fixed) {
                c.report.outside += 1;
                continue;
            }
            _ = c.s.addConstraint(c.a, n) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => c.report.outside += 1,
            };
        }
        if (c.lead) |l| if (l.alone) {
            c.report.turned += 1;
        };
    }

    /// Whether `k` holds anything that was copied.
    fn touches(c: *const Constraints, k: Constraint) bool {
        if (k.kind == .path_length) {
            const w = k.kind.path_length.wire;
            if (w >= c.src.wires.items.len) return false;
            for (c.src.wires.items[w].pieces.items) |p| if (c.m.geoms[p.geom] != null) return true;
            return false;
        }
        for (c.m.geoms, 0..) |to, g| if (to != null and geometry.refersTo(k, @intCast(g))) return true;
        return false;
    }

    /// `n`, the copy of `k`, said of the copy as it now stands; false when
    /// that can't be (counted).
    fn turn(c: *Constraints, n: *Constraint, k: Constraint, by: Affine) bool {
        const across = @abs(by.b) < 1e-9;
        const quarter = across or @abs(by.a) < 1e-9;
        const over = quarter and !across;
        const flip = by.det() < 0;
        switch (k.kind) {
            .horizontal, .vertical => {
                const l = if (n.kind == .horizontal) n.kind.horizontal else n.kind.vertical;
                const upright = (k.kind == .vertical);
                if (quarter) {
                    n.kind = if (upright != over) .{ .vertical = l } else .{ .horizontal = l };
                    return true;
                }
                if (l == .geom) {
                    if (c.lead) |*lead| {
                        lead.alone = false;
                        n.kind = if (lead.upright == upright) .{ .parallel = .{ .a = lead.g, .b = l.geom } } else .{ .perpendicular = .{ .a = lead.g, .b = l.geom } };
                        return true;
                    }
                    c.lead = .{ .g = l.geom, .upright = upright };
                    return false;
                }
            },
            .distance_x, .distance_y => {
                const D = struct { a: PointRef, b: PointRef, value: f64 };
                const d: D = switch (n.kind) {
                    inline .distance_x, .distance_y => |x| .{ .a = x.a, .b = x.b, .value = x.value },
                    else => unreachable,
                };
                if (quarter) {
                    const x = (k.kind == .distance_x) != over;
                    n.kind = if (x) .{ .distance_x = .{ .a = d.a, .b = d.b, .value = d.value } } else .{ .distance_y = .{ .a = d.a, .b = d.b, .value = d.value } };
                    return true;
                }
                // Between two points level with each other, simply how far
                // apart they are.
                if (level(c.s, by, d.a, d.b, k.kind == .distance_x)) {
                    n.kind = .{ .distance = .{ .a = d.a, .b = d.b, .value = d.value } };
                    return true;
                }
            },
            .equal_distance => {
                const e = &n.kind.equal_distance;
                if (span(c.s, by, &e.a, quarter, over) and span(c.s, by, &e.b, quarter, over)) return true;
            },
            .direction => {
                const d = &n.kind.direction;
                const x: geom.Point = .{ .x = @cos(d.value), .y = @sin(d.value) };
                const t = std.math.atan2(by.b * x.x + by.d * x.y, by.a * x.x + by.c * x.y);
                // Said by an expression, it can't be said turned.
                if (n.expr.len == 0) {
                    d.value = t;
                    return true;
                }
            },
            .angle => {
                if (!flip) return true;
                n.kind.angle.value = -n.kind.angle.value;
                if (n.expr.len == 0) return true;
            },
            .joint_angle => {
                if (!flip) return true;
                n.kind.joint_angle.value = -n.kind.joint_angle.value;
                if (n.expr.len == 0) return true;
            },
            else => return true,
        }
        c.report.turned += 1;
        return false;
    }

    /// `n`'s measure at the size `by` gives it; false when it can't be said
    /// so (an expression's).
    fn scaled(_: *const Constraints, n: *Constraint, by: Affine) bool {
        const k = @sqrt(@abs(by.det()));
        if (@abs(k - 1) < 1e-9) return true;
        switch (n.kind) {
            inline .distance, .distance_x, .distance_y, .line_distance, .radius, .diameter, .path_length => |*d| {
                if (n.expr.len > 0) return false;
                d.value *= k;
            },
            else => {},
        }
        return true;
    }

    /// Whether the originals of copies `p` and `q` stand level (`x`) or one
    /// over the other: their copies' join lies along the turned axis.
    fn level(s: *const Sketch, by: Affine, p: PointRef, q: PointRef, x: bool) bool {
        const u = s.point(p) catch return false;
        const v = s.point(q) catch return false;
        const back = by.inverse() orelse return false;
        const uo = back.apply(u);
        const vo = back.apply(v);
        return @abs(if (x) uo.y - vo.y else uo.x - vo.x) < 1e-9 * @max(1, std.math.hypot(uo.x - vo.x, uo.y - vo.y));
    }

    fn span(s: *const Sketch, by: Affine, sp: *geometry.Span, quarter: bool, over: bool) bool {
        const ps, const x = switch (sp.*) {
            .x => |ps| .{ ps, true },
            .y => |ps| .{ ps, false },
            else => return true,
        };
        if (quarter) {
            sp.* = if (x != over) .{ .x = ps } else .{ .y = ps };
            return true;
        }
        if (!level(s, by, ps[0], ps[1], x)) return false;
        sp.* = .{ .points = ps };
        return true;
    }
};

/// Whether expression `text` says in `s` what it says in `from`.
fn means(s: *const Sketch, from: *const Sketch, text: []const u8) bool {
    const x = s.evalExpr(text) catch return false;
    const y = from.evalExpr(text) catch return false;
    return @abs(x - y) <= 1e-9 * @max(1, @abs(y));
}

// Joining --------------------------------------------------------------------

/// Two points in one place that nothing joins yet.
pub const Join = struct { a: PointRef, b: PointRef };

/// How near two points are to be in one place, mm.
pub const near = 1e-6;

/// The points of `g` that copies are joined by: its ends, its centre.
pub fn pointsOf(s: *const Sketch, g: GeomId, buf: *[3]PointRef) []const PointRef {
    const geo = s.geometry.items[g];
    if (geo.removed) return &.{};
    const roles: []const Role = switch (geo.kind) {
        .point => &.{.point},
        .segment, .bezier => &.{ .start, .end },
        .circle => &.{.centre},
        .arc => &.{ .start, .end, .centre },
        .ellipse => |e| if (e.ends == null) &.{.centre} else &.{ .start, .end, .centre },
        .ray => &.{.origin},
        else => &.{},
    };
    for (roles, 0..) |r, i| buf[i] = .{ .geom = g, .role = r };
    return buf[0..roles.len];
}

/// Where the copies meet what was there or each other: the coincidences
/// that would join every one, no more than are needed (in `scratch`).
/// `made` lists the geometry of each copy. What only meets within one copy
/// is left alone, as its original has it.
pub fn joins(s: *const Sketch, scratch: Allocator, made: []const []const GeomId) Allocator.Error![]const Join {
    const Spot = struct { p: PointRef, at: geom.Point, copy: u32 };
    const old = std.math.maxInt(u32);
    const copy = try scratch.alloc(u32, s.geometry.items.len);
    @memset(copy, old);
    for (made, 0..) |gs, i| for (gs) |g| {
        copy[g] = @intCast(i);
    };
    var spots: std.ArrayList(Spot) = .empty;
    for (copy, 0..) |c, g| {
        var buf: [3]PointRef = undefined;
        for (pointsOf(s, @intCast(g), &buf)) |p| try spots.append(scratch, .{ .p = p, .at = s.point(p) catch continue, .copy = c });
    }
    std.mem.sort(Spot, spots.items, {}, struct {
        fn less(_: void, x: Spot, y: Spot) bool {
            if (x.at.x != y.at.x) return x.at.x < y.at.x;
            return x.p.geom < y.p.geom;
        }
    }.less);
    // What is joined already.
    var tree: Joined = .{ .up = try scratch.alloc(u32, spots.items.len) };
    for (tree.up, 0..) |*u, i| u.* = @intCast(i);
    var index: std.AutoHashMapUnmanaged(PointRef, u32) = .empty;
    for (spots.items, 0..) |x, i| try index.put(scratch, x.p, @intCast(i));
    for (s.constraints.items) |c| if (c.kind == .coincident and c.driving) {
        const x = index.get(c.kind.coincident[0]) orelse continue;
        const y = index.get(c.kind.coincident[1]) orelse continue;
        tree.join(x, y);
    };
    var out: std.ArrayList(Join) = .empty;
    // To what was there first, so that copies are joined to that rather
    // than through one another.
    for ([_]bool{ true, false }) |to_old| for (spots.items, 0..) |x, i| {
        var j = i + 1;
        while (j < spots.items.len and spots.items[j].at.x - x.at.x <= near) : (j += 1) {
            const y = spots.items[j];
            if (x.copy == y.copy or (x.copy == old or y.copy == old) != to_old) continue;
            if (std.math.hypot(x.at.x - y.at.x, x.at.y - y.at.y) > near) continue;
            if (tree.find(@intCast(i)) == tree.find(@intCast(j))) continue;
            tree.join(@intCast(i), @intCast(j));
            try out.append(scratch, if (y.copy == old) .{ .a = x.p, .b = y.p } else .{ .a = y.p, .b = x.p });
        }
    };
    return out.items;
}

const Joined = struct {
    up: []u32,

    fn find(t: *Joined, i: u32) u32 {
        var x = i;
        while (t.up[x] != x) {
            t.up[x] = t.up[t.up[x]];
            x = t.up[x];
        }
        return x;
    }

    fn join(t: *Joined, i: u32, j: u32) void {
        t.up[t.find(i)] = t.find(j);
    }
};

/// Takes away each copied curve that lies on one already there, which
/// would be cut twice; how many. An object's are its own, and kept.
pub fn dropDoubles(s: *Sketch, made: []const GeomId) Error!u32 {
    var n: u32 = 0;
    for (made) |g| {
        const geo = s.geometry.items[g];
        if (geo.removed or geo.kind == .point or !root.symmetry.canCopy(s, g) or composite.objectOf(s, g) != null) continue;
        if (!root.symmetry.taken(s, root.symmetry.shape(s, g, null), g)) continue;
        try s.removeGeometry(g);
        n += 1;
    }
    return n;
}

// Tests ----------------------------------------------------------------------

const testing = std.testing;

fn pt(x: f64, y: f64) geom.Point {
    return .{ .x = x, .y = y };
}

fn turnAbout(c: geom.Point, t: f64) Affine {
    return (geom.Transform{ .rotate = t }).about(c);
}

fn rectangle(s: *Sketch, a: Allocator, w: f64, h: f64) ![4]GeomId {
    const p = [4]geom.Point{ pt(10, 10), pt(10 + w, 10), pt(10 + w, 10 + h), pt(10, 10 + h) };
    var g: [4]GeomId = undefined;
    for (&g, 0..) |*x, i| x.* = try s.addSegment(a, p[i], p[(i + 1) % 4], false);
    for (0..4) |i| {
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g[i], .role = .end }, .{ .geom = g[(i + 1) % 4], .role = .start } } } });
        _ = try s.addConstraint(a, .{ .kind = if (i % 2 == 0) .{ .horizontal = .{ .geom = g[i] } } else .{ .vertical = .{ .geom = g[i] } } });
    }
    _ = try s.addConstraint(a, .{ .kind = .{ .distance_x = .{ .a = .{ .geom = g[0], .role = .start }, .b = .{ .geom = g[0], .role = .end }, .value = w } }, .name = "w" });
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = .{ .geom = g[1], .role = .start }, .b = .{ .geom = g[1], .role = .end }, .value = h } }, .name = "h" });
    return g;
}

test "copy: a rectangle moved and turned keeps its size and shape by its own constraints" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Affine{ .translate(50, 5), turnAbout(pt(0, 0), 0.6), turnAbout(pt(0, 0), std.math.pi / 2.0), .{ .a = -1 } }, 0..) |by, k| {
        var s = try Sketch.init(a);
        const g = try rectangle(&s, a, 20, 8);
        _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g[0], .role = .start }, .{ .geom = try s.addPoint(a, pt(10, 10), false) } } } });
        const before = s.constraints.items.len;
        const c = try add(&s, a, a, &s, &g, by);
        // The point is not copied, so neither is what holds to it.
        try testing.expectEqual(1, c.report.outside);
        try testing.expectEqual(0, c.report.turned);
        // (Of four level or upright lines, one is what the rest follow.)
        try testing.expectEqual(before - 1 - @as(usize, @intFromBool(k == 1)), s.constraints.items.len - before);
        const r = try s.solve(testing.allocator);
        try testing.expect(r.solved);
        const want = by.apply(pt(30, 18));
        const at = try s.point(.{ .geom = c.get(g[1]).?, .role = .end });
        try testing.expectApproxEqAbs(want.x, at.x, 1e-9);
        try testing.expectApproxEqAbs(want.y, at.y, 1e-9);
        // Pulled at a corner, it moves whole and stays 20 by 8; the
        // original stays.
        _ = try s.drag(a, testing.allocator, .{ .geom = c.get(g[1]).?, .role = .end }, pt(want.x + 3, want.y + 7));
        const p0 = try s.point(.{ .geom = c.get(g[0]).?, .role = .start });
        const p1 = try s.point(.{ .geom = c.get(g[1]).?, .role = .start });
        const p2 = try s.point(.{ .geom = c.get(g[1]).?, .role = .end });
        try testing.expectApproxEqAbs(20, std.math.hypot(p1.x - p0.x, p1.y - p0.y), 1e-6);
        try testing.expectApproxEqAbs(8, std.math.hypot(p2.x - p1.x, p2.y - p1.y), 1e-6);
        try testing.expectApproxEqAbs(std.math.hypot(20.0, 8.0), std.math.hypot(p2.x - p0.x, p2.y - p0.y), 1e-6);
        try testing.expectApproxEqAbs(30, (try s.point(.{ .geom = g[1], .role = .end })).x, 1e-9);
    }
}

test "copy: an arc reflected runs counter-clockwise still, joined at the same places" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const l = try s.addSegment(a, pt(5, 0), pt(10, 0), false);
    const r = try s.addArc(a, pt(10, 5), pt(10, 0), pt(15, 5), false);
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = l, .role = .end }, .{ .geom = r, .role = .start } } } });
    _ = try s.addConstraint(a, .{ .kind = .{ .tangent = .{ .a = l, .b = r } } });
    const c = try add(&s, a, a, &s, &.{ l, r }, .{ .a = -1 });
    const e = try s.point(.{ .geom = c.get(r).?, .role = .end });
    const b = try s.point(.{ .geom = c.get(r).?, .role = .start });
    try testing.expectApproxEqAbs(-10, e.x, 1e-12);
    try testing.expectApproxEqAbs(-15, b.x, 1e-12);
    const res = try s.solve(testing.allocator);
    try testing.expect(res.solved);
    try testing.expectApproxEqAbs(-15, (try s.point(.{ .geom = c.get(r).?, .role = .start })).x, 1e-9);
}

test "copy: objects are copied whole and stay objects, moved, turned, and into another sketch; reflected, their shape is kept" {
    const L = root.library;
    const box: geom.Box = .{ .x0 = 20, .y0 = 3, .x1 = 40, .y1 = 15 };
    for (0..9) |kind| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var s = try Sketch.init(a);
        const o: GroupId = switch (kind) {
            0 => composite.objectOf(&s, try L.addCircle(&s, a, pt(20, 0), 4, false)).?,
            1 => try L.addRect(&s, a, .corners, box, false),
            2 => try L.addRoundRect(&s, a, .centre, box, 2, false),
            3 => try L.addSlot(&s, a, pt(10, 0), pt(20, 5), 3, false),
            4 => try composite.addPolygon(&s, a, pt(10, 0), pt(17, 7), 5, false),
            5 => try composite.addRect(&s, a, box, 3, 2),
            6 => try composite.addPolarGrid(&s, a, pt(50, 0), 5, 15, 0.3, 2.0, 4, 2),
            7 => composite.objectOf(&s, try L.addArc(&s, a, pt(5, 5), pt(9, 5), pt(5, 9), false)).?,
            else => try L.addArcSlot(&s, a, .round, pt(0, 0), 20, 0.2, 1.5, 4, false),
        };
        _ = try s.solve(testing.allocator);
        var gs: std.ArrayList(GeomId) = .empty;
        try s.groups.internalGeometry(a, o, &gs);
        const free = (try s.analyse(testing.allocator, a)).dof;
        for ([_]Affine{ .translate(1, 2), turnAbout(pt(0, 0), 1), .{ .a = -1 } }, 0..) |by, how| {
            if (how == 2 and kind == 6) continue;
            for ([_]bool{ false, true }) |elsewhere| {
                var t = if (elsewhere) try Sketch.init(a) else try s.clone(a);
                const c = try add(&t, a, a, if (elsewhere) &s else &t, gs.items[0..if (how == 2) gs.items.len else 1], by);
                if (how != 2) {
                    const g = composite.objectOf(&t, c.get(gs.items[0]).?).?;
                    try testing.expectEqual((try s.groups.get(o)).kind, (try t.groups.get(g)).kind);
                    try testing.expectEqual((try s.groups.get(o)).paramList().len, (try t.groups.get(g)).paramList().len);
                }
                errdefer std.debug.print("object {d}, way {d}, elsewhere {}: {any}\n", .{ kind, how, elsewhere, c.report });
                try testing.expect((try t.solve(testing.allocator)).solved);
                for (gs.items) |x| {
                    var buf: [3]PointRef = undefined;
                    for (pointsOf(&s, x, &buf)) |p| {
                        const want = by.apply(try s.point(p));
                        const at = try t.point(c.point(p).?);
                        try testing.expectApproxEqAbs(want.x, at.x, 1e-9);
                        try testing.expectApproxEqAbs(want.y, at.y, 1e-9);
                    }
                }
                // As free as the original was (and to turn, once level
                // sides are level no more).
                const now = (try t.analyse(testing.allocator, a)).dof - if (elsewhere) 0 else free;
                try testing.expect(now >= free and now <= free + 1);
            }
        }
    }
}

test "copy: a section turned round an axis closes at every seam, each joined once" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    // A sixth of a ring: a chord out and a chord back.
    const n = 6;
    const step = 2 * std.math.pi / @as(f64, n);
    const p = pt(20, 0);
    const q = pt(28 * @cos(step / 2), 28 * @sin(step / 2));
    const r = turnAbout(pt(0, 0), step).apply(p);
    const g = [2]GeomId{ try s.addSegment(a, p, q, false), try s.addSegment(a, q, r, false) };
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ .{ .geom = g[0], .role = .end }, .{ .geom = g[1], .role = .start } } } });
    var made: [n - 1][]const GeomId = undefined;
    for (&made, 1..) |*to, k| {
        const c = try add(&s, a, a, &s, &g, turnAbout(pt(0, 0), step * @as(f64, @floatFromInt(k))));
        to.* = try a.dupe(GeomId, &.{ c.get(g[0]).?, c.get(g[1]).? });
    }
    const js = try joins(&s, a, &made);
    try testing.expectEqual(n, js.len);
    for (js) |j| _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ j.a, j.b } } });
    try testing.expectEqual(0, (try joins(&s, a, &made)).len);
    try testing.expect((try s.solve(testing.allocator)).solved);
    // One seam pulled stays closed.
    _ = try s.drag(a, testing.allocator, .{ .geom = made[2][0], .role = .start }, pt(-25, 1));
    const x = try s.point(.{ .geom = made[2][0], .role = .start });
    const y = try s.point(.{ .geom = made[1][1], .role = .end });
    try testing.expectApproxEqAbs(x.x, y.x, 1e-6);
    try testing.expectApproxEqAbs(x.y, y.y, 1e-6);
}

test "copy: an edge landing on another is not there twice; sets are sets of their own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const g = try rectangle(&s, a, 20, 8);
    try root.sets.relate(&s, a, .equal, &.{ .{ .geom = g[1] }, .{ .geom = g[3] } }, null);
    const c = try add(&s, a, a, &s, &g, .translate(20, 0));
    var sets: [8]bool = @splat(false);
    for (s.constraints.items) |k| if (k.kind == .member) {
        sets[k.kind.member.set] = true;
    };
    try testing.expectEqualSlices(bool, &.{ true, true, false }, sets[0..3]);
    const made = [4]GeomId{ c.get(g[0]).?, c.get(g[1]).?, c.get(g[2]).?, c.get(g[3]).? };
    try testing.expectEqual(1, try dropDoubles(&s, &made));
    try testing.expect(s.geometry.items[made[3]].removed);
    try testing.expectEqual(2, (try joins(&s, a, &.{&made})).len);
}

test "copy: a slot turned stays where it was turned to" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    const o = try root.library.addSlot(&s, a, pt(10, 0), pt(20, 5), 3, false);
    try root.library.setTransform(&s, a, testing.allocator, o, .{ .rotate = 1 });
    const p = try s.point(.{ .geom = 3, .role = .start });
    _ = try s.solve(testing.allocator);
    const q = try s.point(.{ .geom = 3, .role = .start });
    try testing.expectApproxEqAbs(p.x, q.x, 1e-9);
    try testing.expectApproxEqAbs(p.y, q.y, 1e-9);
}

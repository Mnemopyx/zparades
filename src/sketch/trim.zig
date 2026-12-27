//! Trim and extend (Mnemopyx, 2026-12-23): the piece of a curve between
//! two of its crossings taken away, and a curve run on to the next curve
//! it meets.
//!
//! What was specified is kept, as a fillet keeps its corner. An end that
//! moves leaves behind whatever was measured or held there: another
//! curve's end joined to it now lies on the curve instead (a rectangle's
//! side still ends in line with the trimmed one), and takes over its
//! dimensions; with nothing joined there, a construction point on the
//! curve stands in for the old end when something was measured to it. The
//! new end is held on what it was cut at. A curve cut in its middle
//! becomes two, in line (or about one centre, of one radius) with each
//! other. A constraint that would only repeat what already holds is not
//! added.
//!
//! A curve split (2026-12-24) is cut at one place with nothing taken away:
//! two that meet there, in line (or about one centre, or joined smooth), so
//! its shape is held until those constraints are taken off. A closed one is
//! cut where it was asked and straight across from there.
//!
//! What has no meaning once an end is gone is dropped and counted
//! (`Made.dropped`): a smooth join there, or anything on the trimmed end
//! of a Bézier curve, whose shape does not run on past it.
//!
//! A curve of an object (a rectangle, a circle about its centre) is cut as
//! ordinary geometry: the object is exploded first (its geometry and
//! constraints stay), and `Made.exploded` says so.

const std = @import("std");
const geom = @import("geom.zig");
const root = @import("root.zig");
const pieces = @import("pieces.zig");
const outline = @import("outline.zig");
const composite = @import("composite.zig");

const Allocator = std.mem.Allocator;
const Point = geom.Point;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const Constraint = root.Constraint;
const PointRef = root.PointRef;
const Role = @FieldType(PointRef, "role");
const Cut = pieces.Cut;

pub const Error = root.Error || root.group.Error || pieces.Error || error{ Locked, NothingAhead, AtEnd };

/// What a trim or an extension left: the curve (null: all of it was taken
/// away), the second one when it was cut in its middle, how many
/// constraints were dropped as meaningless, whether an object was exploded
/// for it, and what became of the curve, for paths that ran along it (the
/// sketch's own have followed it).
pub const Made = struct {
    pub const _fields = .{ .geom = .{ .index_of = root.Geometry }, .second = .{ .index_of = root.Geometry } };
    geom: ?GeomId = null,
    second: ?GeomId = null,
    dropped: usize = 0,
    exploded: bool = false,
    change: ?outline.Change = null,
};

/// Whether curve `g` can be trimmed or extended: `error.Locked` for
/// external geometry, a macro's curves (an array's rings, a dial's ticks)
/// and geometry under a transform.
pub fn check(s: *const Sketch, g: GeomId) Error!void {
    if (g >= s.geometry.items.len or s.geometry.items[g].removed) return error.NoSuchGeometry;
    const geo = s.geometry.items[g];
    if (geo.reference) return error.Locked;
    switch (geo.kind) {
        .segment, .circle, .arc, .ellipse, .bezier => {},
        .polar_grid, .tessellation => return error.Locked,
        else => return error.NotACurve,
    }
    if (composite.objectOf(s, g)) |o| if ((try s.groups.get(o)).kind == .external) return error.Locked;
    if (!std.meta.eql(s.groups.matrix(geo.group), geom.Affine.identity)) return error.Locked;
}

/// The piece of curve `g` at `q` that a trim there takes away.
pub fn target(s: *const Sketch, a: Allocator, g: GeomId, q: Point) Error!pieces.Found {
    try check(s, root.symmetry.originalAt(s, g, q).g);
    return pieces.pieceAt(s, a, g, q);
}

/// The end of curve `g` an extension from `q` runs on (the nearer one),
/// where it is now, and what it reaches. `NothingAhead` when it meets
/// nothing.
pub const Reach = struct { role: Role, from: Point, to: pieces.CutAt };

pub fn reach(s: *const Sketch, a: Allocator, g: GeomId, q: Point) Error!Reach {
    try check(s, root.symmetry.originalAt(s, g, q).g);
    const p0 = s.point(.{ .geom = g, .role = .start }) catch return error.NotACurve;
    const p1 = s.point(.{ .geom = g, .role = .end }) catch return error.NotACurve;
    const at_end = dist(q, p1) <= dist(q, p0);
    const c = (try pieces.beyond(s, a, g, at_end)) orelse return error.NothingAhead;
    return .{ .role = if (at_end) .end else .start, .from = if (at_end) p1 else p0, .to = c };
}

/// Takes away the piece of curve `g` at `q`, between its cuts either side
/// (its ends, points on it, other curves' crossings); all of it when
/// nothing cuts it.
pub fn trim(s: *Sketch, a: Allocator, g: GeomId, q: Point) Error!Made {
    // A copy in a symmetry is trimmed by its original.
    const o = root.symmetry.originalAt(s, g, q);
    if (o.g != g) return trim(s, a, o.g, o.at);
    const f = try target(s, a, g, q);
    if (f.whole()) return takeOut(s, a, g, null, null);
    const p0 = pieces.cutPoint(s, f.from.?) orelse return error.NoSuchPoint;
    const p1 = pieces.cutPoint(s, f.to.?) orelse return error.NoSuchPoint;
    return takeOut(s, a, g, .{ p0, p1 }, .{ .now = .{ f.from.?, f.to.? } });
}

/// The piece a trim of curve `g` at `q` takes away, then those that go
/// with it (`trimWithOrphans`). Copies among them, for showing.
pub fn orphans(s: *const Sketch, a: Allocator, g: GeomId, q: Point) Error![]pieces.Taken {
    try check(s, root.symmetry.originalAt(s, g, q).g);
    return pieces.orphans(s, a, g, q, mayTrim);
}

fn mayTrim(s: *const Sketch, g: GeomId) bool {
    check(s, g) catch return false;
    return true;
}

/// Trims, and takes away with the piece those joined to it that it leaves
/// on no closed path (Mnemopyx, 2026-12-27), following them to where a path
/// still closes. What becomes of each curve is added to `changes`; the
/// `Made` is of the curve asked for, `dropped` and `exploded` of all.
pub fn trimWithOrphans(s: *Sketch, a: Allocator, g: GeomId, q: Point, changes: *std.ArrayList(outline.Change)) Error!Made {
    const o = root.symmetry.originalAt(s, g, q);
    // Each run of pieces next to each other on a curve goes as one, so
    // nothing is kept at a place between two that go.
    const Run = struct { g: GeomId, p0: Point, p1: Point, whole: bool };
    var runs: std.ArrayList(Run) = .empty;
    var i: usize = 0;
    const all = try orphans(s, a, g, q);
    while (i < all.len) {
        const h = all[i].f.geom;
        const start = runs.items.len;
        while (i < all.len and all[i].f.geom == h) : (i += 1) {
            const t = all[i];
            if (t.image) continue;
            if (runs.items.len > start) {
                const r = &runs.items[runs.items.len - 1];
                if (dist(r.p1, t.p0) < pieces.eps) {
                    r.p1 = t.p1;
                    continue;
                }
            }
            try runs.append(a, .{ .g = h, .p0 = t.p0, .p1 = t.p1, .whole = t.f.whole() });
        }
        // Round a closed curve, the last goes on into the first.
        const on = runs.items[start..];
        if (on.len > 1 and dist(on[on.len - 1].p1, on[0].p0) < pieces.eps) {
            on[0].p0 = on[on.len - 1].p0;
            _ = runs.pop();
        }
        if (on.len == 1 and dist(on[0].p0, on[0].p1) < pieces.eps) on[0].whole = true;
    }
    if (runs.items.len == 0) {
        const made = try trim(s, a, g, q);
        if (made.change) |c| try changes.append(a, c);
        return made;
    }
    var made: Made = .{};
    var ends: std.ArrayList(PointRef) = .empty;
    var part: GeomId = 0;
    for (runs.items, 0..) |r, n| {
        // Cut in its middle before, the rest of it is the second part.
        if (n == 0 or runs.items[n - 1].g != r.g) part = r.g;
        const m = try takeOut(s, a, part, if (r.whole) null else .{ r.p0, r.p1 }, .{ .later = &ends });
        if (m.change) |c| try changes.append(a, c);
        made.dropped += m.dropped;
        made.exploded = made.exploded or m.exploded;
        if (r.g == o.g) {
            if (part == r.g) made.geom = m.geom;
            made.second = m.second orelse made.second;
            made.change = m.change;
        }
        part = m.second orelse part;
    }
    // Held on what is there once all of them, and their copies, are gone.
    if (runs.items.len > 1) root.symmetry.sync(s, a) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    for (ends.items) |e| {
        if (s.geometry.items[e.geom].removed) continue;
        if (try pieces.otherAt(s, a, e.geom, try s.point(e))) |c| try hold(s, a, e, c);
    }
    return made;
}

/// What a new end is held on: what cut it, at once, or left to be seen to
/// later.
const Holding = union(enum) {
    now: [2]Cut,
    later: *std.ArrayList(PointRef),

    fn end(h: Holding, s: *Sketch, a: Allocator, e: PointRef, which: u1) Error!void {
        switch (h) {
            .now => |cuts| try hold(s, a, e, cuts[which]),
            .later => |l| try l.append(a, e),
        }
    }
};

/// Takes away curve `g` between places `ps` on it (null: all of it), each
/// new end held as `holding` says.
fn takeOut(s: *Sketch, a: Allocator, g: GeomId, ps: ?[2]Point, holding: ?Holding) Error!Made {
    var made: Made = .{};
    try free(s, a, g, &made);
    const e0: PointRef = .{ .geom = g, .role = .start };
    const e1: PointRef = .{ .geom = g, .role = .end };
    const closed = s.pointOf(e0) == error.NoSuchPoint;
    const at_start = !closed and ps != null and dist(ps.?[0], try s.point(e0)) < pieces.eps;
    const at_end = !closed and ps != null and dist(ps.?[1], try s.point(e1)) < pieces.eps;
    if (ps == null or (at_start and at_end)) {
        try s.removeGeometry(g);
        return followed(s, a, made, .{ .cut = .{ .g = g } });
    }
    made.geom = g;
    const p0, const p1 = ps.?;
    const h = holding.?;
    if (closed) {
        // Opened: what is left runs from the piece's far cut round to its
        // near one.
        try open(s, a, g, p1, p0);
        try h.end(s, a, e0, 1);
        try h.end(s, a, e1, 0);
    } else if (at_start) {
        _ = try moveEnd(s, a, e0, p1, &made);
        try h.end(s, a, e0, 1);
    } else if (at_end) {
        _ = try moveEnd(s, a, e1, p0, &made);
        try h.end(s, a, e1, 0);
    } else {
        const g2 = try cutOut(s, a, g, p0, p1, &made);
        made.second = g2;
        try h.end(s, a, e1, 0);
        try h.end(s, a, .{ .geom = g2, .role = .start }, 1);
        try copied(s, a, g, g2);
    }
    return followed(s, a, made, .{ .cut = .{ .g = g, .second = made.second } });
}

/// What was copied with curve `g` (reflected, turned, offset) is with its
/// second part `g2` too.
fn copied(s: *Sketch, a: Allocator, g: GeomId, g2: GeomId) Error!void {
    try root.symmetry.also(s, a, g, g2);
    root.offset.also(s, a, g, g2) catch |e| switch (e) {
        error.NotAnObject, error.TooFewBindPoints => return error.NoSuchGroup,
        else => |x| return x,
    };
}

/// Where a split of curve `g` at `q` cuts it: the place on it nearest `q`,
/// and for a closed one, straight across from there. `AtEnd` at its ends.
pub fn places(s: *const Sketch, g: GeomId, q: Point) Error!struct { at: Point, across: ?Point = null } {
    const o = root.symmetry.originalAt(s, g, q);
    try check(s, o.g);
    const p = pieces.nearestOn(s, g, q) orelse return error.NotACurve;
    const e0 = s.point(.{ .geom = g, .role = .start }) catch {
        const c = try s.point(.{ .geom = g, .role = .centre });
        return .{ .at = p, .across = .{ .x = 2 * c.x - p.x, .y = 2 * c.y - p.y } };
    };
    const e1 = try s.point(.{ .geom = g, .role = .end });
    if (dist(p, e0) < pieces.eps or dist(p, e1) < pieces.eps) return error.AtEnd;
    return .{ .at = p };
}

/// Cuts curve `g` in two at `q`, the two joined and its shape held. On a
/// point already there, or where another curve crosses, the cut is held to
/// it; else it is free to move along the curve.
pub fn split(s: *Sketch, a: Allocator, g: GeomId, q: Point) Error!Made {
    const o = root.symmetry.originalAt(s, g, q);
    if (o.g != g) return split(s, a, o.g, o.at);
    const p = try places(s, g, q);
    const cut = try cutThere(s, a, g, p.at);
    const cut_across = if (p.across) |x| try cutThere(s, a, g, x) else null;
    var made: Made = .{ .geom = g };
    try free(s, a, g, &made);
    const g2 = if (p.across) |x| try halve(s, a, g, p.at, x) else try cutOut(s, a, g, p.at, p.at, &made);
    made.second = g2;
    if (cut) |c| try hold(s, a, if (p.across == null) .{ .geom = g, .role = .end } else .{ .geom = g, .role = .start }, c);
    if (cut_across) |c| try hold(s, a, .{ .geom = g, .role = .end }, c);
    try copied(s, a, g, g2);
    return followed(s, a, made, .{ .cut = .{ .g = g, .second = g2, .closed = p.across != null } });
}

/// What is on curve `g` at `p` already, if anything.
fn cutThere(s: *const Sketch, a: Allocator, g: GeomId, p: Point) Error!?Cut {
    for (try pieces.cutsOn(s, a, g)) |c| if (dist(c.at, p) < pieces.eps) return c.cut;
    return null;
}

/// Closed curve `g` made two arcs of itself: `g` from `p0` counter-clockwise
/// to `p1`, and the one returned from there back round.
fn halve(s: *Sketch, a: Allocator, g: GeomId, p0: Point, p1: Point) Error!GeomId {
    const geo = s.geometry.items[g];
    try open(s, a, g, p0, p1);
    const g2 = switch (geo.kind) {
        .circle => |c| try s.addArc(a, s.val(c.c), p1, p0, geo.construction),
        .ellipse => |el| try ellipseLike(s, a, el, p1, p0, geo.construction),
        else => return error.WrongKind,
    };
    s.geometry.items[g2].physical_when = try a.dupe(u8, geo.physical_when);
    try addNew(s, a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = .end }, .{ .geom = g2, .role = .start } } } });
    try addNew(s, a, .{ .kind = .{ .coincident = .{ .{ .geom = g2, .role = .end }, .{ .geom = g, .role = .start } } } });
    // Arcs that share both ends are of one circle when they join smooth;
    // one centre would say more than is left to say.
    if (geo.kind == .circle) try addNew(s, a, .{ .kind = .{ .joint_angle = .{ .a = .{ .geom = g, .role = .end }, .b = .{ .geom = g2, .role = .start } } } }) else try oneEllipse(s, a, g, g2);
    return g2;
}

/// An arc of ellipse `el` from `p0` to `p1`.
fn ellipseLike(s: *Sketch, a: Allocator, el: anytype, p0: Point, p1: Point, construction: bool) Error!GeomId {
    const v = s.val(el.minor);
    const c = s.val(el.c);
    const n = try s.addEllipse(a, c, s.val(el.major), dist(c, v), .{ 0, 1 }, construction);
    const en = s.geometry.items[n].kind.ellipse;
    const pairs = [_]struct { root.Pt, Point }{ .{ en.minor, v }, .{ en.ends.?[0], p0 }, .{ en.ends.?[1], p1 } };
    for (pairs) |x| {
        s.vars.items[x[0].x] = x[1].x;
        s.vars.items[x[0].y] = x[1].y;
    }
    return n;
}

/// Ellipses (or arcs of them) `g` and `g2` held as one.
fn oneEllipse(s: *Sketch, a: Allocator, g: GeomId, g2: GeomId) Error!void {
    for ([_]Role{ .centre, .major }) |r| try addNew(s, a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = r }, .{ .geom = g2, .role = r } } } });
    for ([_]Role{ .minor, .major }) |r| try addNew(s, a, .{ .kind = .{ .equal_distance = .{ .a = semi(g, r), .b = semi(g2, r) } } });
    // Joined at an end of the long axis, its length is said already and
    // only which way it runs is left.
    const corner: PointRef = .{ .geom = g, .role = .minor };
    try addNew(s, a, .{ .kind = .{ .equal_distance = .{ .a = .{ .points = .{ .{ .geom = g, .role = .major }, corner } }, .b = .{ .points = .{ .{ .geom = g2, .role = .major }, corner } } } } });
}

fn semi(g: GeomId, r: Role) root.Span {
    return .{ .points = .{ .{ .geom = g, .role = .centre }, .{ .geom = g, .role = r } } };
}

fn followed(s: *Sketch, a: Allocator, made: Made, c: outline.Change) Error!Made {
    try outline.followAll(s, a, c);
    var out = made;
    out.change = c;
    return out;
}

/// Runs the end of curve `g` nearer `q` on to the next curve it meets.
pub fn extend(s: *Sketch, a: Allocator, g: GeomId, q: Point) Error!Made {
    const o = root.symmetry.originalAt(s, g, q);
    if (o.g != g) return extend(s, a, o.g, o.at);
    const r = try reach(s, a, g, q);
    var made: Made = .{ .geom = g };
    try free(s, a, g, &made);
    const e: PointRef = .{ .geom = g, .role = r.role };
    const was = try moveEnd(s, a, e, r.to.at, &made);
    try hold(s, a, e, r.to.cut);
    return if (was) |k| followed(s, a, made, .{ .run_on = .{ .end = e, .was = k } }) else made;
}

fn dist(p: Point, q: Point) f64 {
    return std.math.hypot(p.x - q.x, p.y - q.y);
}

fn same(x: PointRef, y: PointRef) bool {
    return x.geom == y.geom and x.role == y.role and x.i == y.i and x.j == y.j;
}

/// Curve `g` made ordinary: every object holding it exploded.
fn free(s: *Sketch, a: Allocator, g: GeomId, made: *Made) Error!void {
    while (composite.objectOf(s, g)) |o| {
        try s.ungroup(a, o);
        made.exploded = true;
    }
    // One of an offset's parallels: they are let go.
    if (made.exploded and s.offsets.items.len > 0) root.symmetry.sync(s, a) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
}

/// Adds constraint `c` unless what holds already makes it so (then it
/// would only be flagged as redundant). Everything is at its place when
/// this is called, so nothing moves.
fn addNew(s: *Sketch, a: Allocator, c: Constraint) Error!void {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const before = try s.analyse(arena.allocator(), arena.allocator());
    const id = try s.addConstraint(a, c);
    const after = try s.analyse(arena.allocator(), arena.allocator());
    if (after.redundant.len + after.conflicting.len > before.redundant.len + before.conflicting.len) try s.removeConstraint(id);
}

/// Holds end `e`, now at cut `c`, on what cut it: joined to a point, or
/// on the curve that crosses there.
fn hold(s: *Sketch, a: Allocator, e: PointRef, c: Cut) Error!void {
    switch (c) {
        .point => |r| {
            // Joined, it is on the curve by that alone.
            var i: usize = s.constraints.items.len;
            while (i > 0) {
                i -= 1;
                switch (s.constraints.items[i].kind) {
                    .point_on => |po| if (po.on == e.geom and same(po.p, r)) s.dropConstraint(@intCast(i)),
                    else => {},
                }
            }
            try addNew(s, a, .{ .kind = .{ .coincident = .{ e, r } } });
        },
        .cross => |x| try addNew(s, a, .{ .kind = .{ .point_on = .{ .p = e, .on = x.other, .part = x.other_part } } }),
    }
}

/// Puts point `r` at `p`.
fn setPoint(s: *Sketch, r: PointRef, p: Point) Error!void {
    const v = try s.pointOf(r);
    s.vars.items[v.x] = p.x;
    s.vars.items[v.y] = p.y;
}

/// Whether curve `g` goes on past its ends in a way that is known (a
/// segment's line, an arc's circle), so a point can be held on it there.
fn runsOn(s: *const Sketch, g: GeomId) bool {
    return s.geometry.items[g].kind != .bezier;
}

/// Moves end `e` of its curve along it to `to`, what was held at the old
/// end staying there (see the file's comment): the point that is there now,
/// if there is one.
fn moveEnd(s: *Sketch, a: Allocator, e: PointRef, to: Point, made: *Made) Error!?PointRef {
    const g = e.geom;
    plainArc(s, a, g) catch |err| return err;
    const old = try s.point(e);
    const other: PointRef = .{ .geom = g, .role = if (e.role == .start) .end else .start };
    // What is taken off the old end, to be put back on its stand-in.
    var moved: std.ArrayList(Constraint) = .empty;
    defer moved.deinit(a);
    var joined: ?PointRef = null;
    var measured = false;
    const is_segment = s.geometry.items[g].kind == .segment;
    var i: usize = s.constraints.items.len;
    while (i > 0) {
        i -= 1;
        var c = s.constraints.items[i];
        var buf: [8]*PointRef = undefined;
        var touches = false;
        for (root.geometry.pointRefs(&c, &buf)) |r| touches = touches or same(r.*, e) or (!runsOn(s, g) and r.geom == g and (r.role == .control1 or r.role == .control2));
        const equal_length = is_segment and sizes(c, g);
        if (!touches and !equal_length) continue;
        s.dropConstraint(@intCast(i));
        switch (c.kind) {
            .coincident => |ps| {
                const p = if (same(ps[0], e)) ps[1] else ps[0];
                if (p.geom == g) continue;
                if (joined == null) {
                    joined = p;
                    continue;
                }
            },
            // On another curve there: the new end is held elsewhere.
            .point_on => |po| if (same(po.p, e)) continue,
            .joint_angle => {
                made.dropped += 1;
                continue;
            },
            else => measured = true,
        }
        if (!runsOn(s, g)) {
            if (c.kind != .coincident) made.dropped += 1;
            continue;
        }
        try moved.append(a, c);
    }
    try setEnd(s, e, to);
    if (!runsOn(s, g)) return null;
    // Objects' parameters measured to the old end count as measured too.
    for (s.groups.list.items) |*grp| if (!grp.removed) for (grp.paramList()) |*p| {
        var buf: [8]*PointRef = undefined;
        for (root.geometry.pointRefs(&p.measure, &buf)) |r| measured = measured or same(r.*, e);
    };
    if (joined == null and !measured) return null;
    const k: PointRef = joined orelse .{ .geom = try s.addPoint(a, old, true), .role = .point };
    for (s.groups.list.items) |*grp| if (!grp.removed) for (grp.paramList()) |*p| {
        var buf: [8]*PointRef = undefined;
        for (root.geometry.pointRefs(&p.measure, &buf)) |r| if (same(r.*, e)) {
            r.* = k;
        };
    };
    try addNew(s, a, .{ .kind = .{ .point_on = .{ .p = k, .on = g } } });
    try putBack(s, a, moved.items, e, k, g, .{ .points = .{ other, k } });
    return k;
}

/// Whether `c` holds segment `g`'s own length equal to others'.
fn sizes(c: Constraint, g: GeomId) bool {
    return switch (c.kind) {
        .equal => |e| e.a == g or e.b == g,
        .member => |m| m.rel == .equal and m.who == .geom and m.who.geom == g,
        else => false,
    };
}

/// Constraints `moved` (last first) added again, point `e` now `k`, and
/// segment `g`'s length now `span`.
fn putBack(s: *Sketch, a: Allocator, moved: []const Constraint, e: PointRef, k: PointRef, g: GeomId, span: root.Span) Error!void {
    var j: usize = moved.len;
    while (j > 0) {
        j -= 1;
        var c = moved[j];
        if (c.kind == .equal) {
            const eq = c.kind.equal;
            const h = if (eq.a == g) eq.b else eq.a;
            c.kind = .{ .equal_distance = .{ .a = span, .b = .{ .points = .{ .{ .geom = h, .role = .start }, .{ .geom = h, .role = .end } } } } };
        }
        if (c.kind == .member and sizes(c, g)) c.kind.member.who = .{ .span = span };
        var buf: [8]*PointRef = undefined;
        for (root.geometry.pointRefs(&c, &buf)) |r| if (same(r.*, e)) {
            r.* = k;
        };
        _ = try s.addConstraint(a, c);
    }
}

/// End `e` put at `to`, on its curve (or it run on): a Bézier curve's
/// handles shortened with it, so what is left keeps its shape.
fn setEnd(s: *Sketch, e: PointRef, to: Point) Error!void {
    switch (s.geometry.items[e.geom].kind) {
        .bezier => |bz| {
            const p = s.bezierPoints(bz);
            const t = geom.cubicNearest(p, to);
            const q = if (e.role == .start) geom.cubicPart(p, t, 1) else geom.cubicPart(p, 0, t);
            for ([4]root.Pt{ bz.a, bz.c1, bz.c2, bz.b }, q) |v, w| {
                s.vars.items[v.x] = w.x;
                s.vars.items[v.y] = w.y;
            }
        },
        else => try setPoint(s, e, to),
    }
}

/// Arc `g` shown by its centre and ends from now on: how it was drawn (a
/// point it passes through, a tangent start) may not be on what is left.
/// A third point something holds stays, as a construction point on it.
fn plainArc(s: *Sketch, a: Allocator, g: GeomId) Error!void {
    const arc = switch (s.geometry.items[g].kind) {
        .arc => |x| x,
        else => return,
    };
    const th = arc.through orelse {
        s.geometry.items[g].kind.arc.by = .centre;
        return;
    };
    const r: PointRef = .{ .geom = g, .role = .through };
    const at = try s.point(r);
    var k: ?PointRef = null;
    for (0..s.constraints.items.len) |i| {
        var buf: [8]*PointRef = undefined;
        for (root.geometry.pointRefs(&s.constraints.items[i], &buf)) |x| if (same(x.*, r)) {
            if (k == null) k = .{ .geom = try s.addPoint(a, at, true), .role = .point };
            x.* = k.?;
        };
    }
    const kind = &s.geometry.items[g].kind.arc;
    kind.by = .centre;
    kind.through = null;
    s.fixed.items[th.x] = true;
    s.fixed.items[th.y] = true;
    if (k) |p| _ = try s.addConstraint(a, .{ .kind = .{ .point_on = .{ .p = p, .on = g } } });
}

/// Circle or ellipse `g` opened into an arc of itself, counter-clockwise
/// from `p0` to `p1`: the same geometry, so all that holds it still does.
fn open(s: *Sketch, a: Allocator, g: GeomId, p0: Point, p1: Point) Error!void {
    const pa = try s.pt(a, p0, false);
    const pb = try s.pt(a, p1, false);
    const geo = &s.geometry.items[g];
    switch (geo.kind) {
        .circle => |c| {
            s.fixed.items[c.r] = true;
            geo.kind = .{ .arc = .{ .c = c.c, .a = pa, .b = pb } };
        },
        .ellipse => |*e| e.ends = .{ pa, pb },
        else => return error.WrongKind,
    }
}

/// Curve `g` cut into two at `p0` and `p1`, what is between them gone: `g`
/// keeps its start, and the curve returned has its end and all that was
/// held there. With `p0` and `p1` one place, nothing is between them, and the
/// two are joined there.
fn cutOut(s: *Sketch, a: Allocator, g: GeomId, p0: Point, p1: Point, made: *Made) Error!GeomId {
    try plainArc(s, a, g);
    const geo = s.geometry.items[g];
    const e: PointRef = .{ .geom = g, .role = .end };
    const end = try s.point(e);
    var tail: [4]Point = undefined;
    const g2 = switch (geo.kind) {
        .segment => try s.addSegment(a, p1, end, geo.construction),
        .arc => |arc| try s.addArc(a, s.val(arc.c), p1, end, geo.construction),
        .ellipse => |el| try ellipseLike(s, a, el, p1, end, geo.construction),
        .bezier => |bz| blk: {
            const p = s.bezierPoints(bz);
            tail = geom.cubicPart(p, geom.cubicNearest(p, p1), 1);
            break :blk try s.addBezier(a, tail[0], tail[1], tail[2], tail[3], geo.construction);
        },
        else => return error.WrongKind,
    };
    s.geometry.items[g2].physical_when = try a.dupe(u8, geo.physical_when);
    const e2: PointRef = .{ .geom = g2, .role = .end };
    // The end's constraints go with it; a length is from end to end still.
    var moved: std.ArrayList(Constraint) = .empty;
    defer moved.deinit(a);
    var i: usize = s.constraints.items.len;
    while (i > 0) {
        i -= 1;
        var c = s.constraints.items[i];
        var buf: [8]*PointRef = undefined;
        var touches = false;
        var handle = false;
        for (root.geometry.pointRefs(&c, &buf)) |r| {
            touches = touches or same(r.*, e);
            handle = handle or (r.geom == g and (r.role == .control1 or r.role == .control2));
        }
        const equal_length = geo.kind == .segment and sizes(c, g);
        if (handle) {
            s.dropConstraint(@intCast(i));
            made.dropped += 1;
        } else if (touches or equal_length) {
            s.dropConstraint(@intCast(i));
            try moved.append(a, c);
        }
    }
    // What is held on it past the cut is on the second part.
    const joined = dist(p0, p1) < pieces.eps;
    if (joined) for (s.constraints.items) |*c| switch (c.kind) {
        .point_on => |*po| if (po.on == g and po.p.geom != g2 and po.part.isWhole()) {
            const at = s.point(po.p) catch continue;
            if (pieces.onCurve(s, g2, po.p) != null and dist(at, p1) > pieces.eps) po.on = g2;
        },
        else => {},
    };
    try setEnd(s, e, p0);
    // The two in line, or about one centre at one radius.
    const s2: PointRef = .{ .geom = g2, .role = .start };
    if (joined) try addNew(s, a, .{ .kind = .{ .coincident = .{ e, s2 } } });
    switch (geo.kind) {
        .segment => {
            try addNew(s, a, .{ .kind = .{ .point_on = .{ .p = s2, .on = g } } });
            try addNew(s, a, .{ .kind = .{ .point_on = .{ .p = e2, .on = g } } });
        },
        .arc => {
            try addNew(s, a, .{ .kind = .{ .coincident = .{ .{ .geom = g, .role = .centre }, .{ .geom = g2, .role = .centre } } } });
            try addNew(s, a, .{ .kind = .{ .equal = .{ .a = g, .b = g2 } } });
        },
        .ellipse => try oneEllipse(s, a, g, g2),
        .bezier => if (joined) try addNew(s, a, .{ .kind = .{ .joint_angle = .{ .a = e, .b = s2 } } }),
        else => {},
    }
    try putBack(s, a, moved.items, e, e2, g, .{ .points = .{ .{ .geom = g, .role = .start }, e2 } });
    return g2;
}

// Tests -------------------------------------------------------------------------

const testing = std.testing;

fn near(p: Point, x: f64, y: f64) !void {
    try testing.expectApproxEqAbs(x, p.x, 1e-7);
    try testing.expectApproxEqAbs(y, p.y, 1e-7);
}

const Bench = struct {
    arena: std.heap.ArenaAllocator,
    s: Sketch,

    fn init() !Bench {
        var b: Bench = .{ .arena = .init(testing.allocator), .s = undefined };
        b.s = try Sketch.init(b.arena.allocator());
        return b;
    }

    fn a(b: *Bench) Allocator {
        return b.arena.allocator();
    }

    /// Solved, nothing redundant or conflicting, and the freedom left.
    fn dof(b: *Bench) !usize {
        const r = try b.s.solve(b.a());
        try testing.expect(r.solved);
        const an = try b.s.analyse(b.a(), b.a());
        try testing.expectEqual(0, an.conflicting.len);
        try testing.expectEqual(0, an.redundant.len);
        return an.dof;
    }

    fn end(b: *Bench, g: GeomId, role: Role) !Point {
        return b.s.point(.{ .geom = g, .role = role });
    }
};

test "trim a segment's end: held on the curve that cut it, its length still measured to where it ended" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const g = try s.addSegment(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const h = try s.addSegment(b.a(), .{ .x = 6, .y = -3 }, .{ .x = 6, .y = 3 }, false);
    _ = try s.addConstraint(b.a(), .{ .kind = .{ .horizontal = .{ .geom = g } } });
    _ = try s.addConstraint(b.a(), .{ .kind = .{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = 10 } } });
    const m = try trim(s, b.a(), g, .{ .x = 8, .y = 0 });
    try testing.expectEqual(g, m.geom.?);
    try testing.expectEqual(null, m.second);
    try near(try b.end(g, .end), 6, 0);
    // g: 4 - 1 level, its end on h: 2; the old end on it, 10 away: 0; h: 4.
    try testing.expectEqual(6, try b.dof());
    // The crossing curve carries the end with it.
    _ = try s.drag(b.a(), b.a(), .{ .geom = h, .role = .start }, .{ .x = 5, .y = -3 });
    const e = try b.end(g, .end);
    const h0 = try b.end(h, .start);
    const h1 = try b.end(h, .end);
    try testing.expectApproxEqAbs(0, (h1.x - h0.x) * (e.y - h0.y) - (h1.y - h0.y) * (e.x - h0.x), 1e-6);
}

test "trim a rectangle's corner: the object exploded, the joined side still in line and its width kept" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const o = try root.library.addRect(s, b.a(), .corners, .{ .x0 = 0, .y0 = 0, .x1 = 20, .y1 = 10 }, false);
    const before = try b.dof();
    const members = try b.a().dupe(GeomId, (try s.groups.get(o)).geometry.items);
    const c = try s.addCircle(b.a(), .{ .x = 20, .y = 10 }, 4, false);
    // The bottom... the side along y = 10, near its right end.
    const top = for (members) |g| {
        if (s.geometry.items[g].kind != .segment) continue;
        const p = try b.end(g, .start);
        const q = try b.end(g, .end);
        if (@abs(p.y - 10) < 1e-9 and @abs(q.y - 10) < 1e-9) break g;
    } else return error.TestUnexpectedResult;
    const m = try trim(s, b.a(), top, .{ .x = 18, .y = 10 });
    try testing.expect(m.exploded);
    // As free as before, and the circle.
    try testing.expectEqual(before + 3, try b.dof());
    const p = try b.end(top, .start);
    const q = try b.end(top, .end);
    try testing.expectApproxEqAbs(16, @max(p.x, q.x), 1e-7);
    // And the piece of the circle inside, cut at both sides, goes.
    const m2 = try trim(s, b.a(), c, .{ .x = 20 - 4 * @sqrt(0.5), .y = 10 - 4 * @sqrt(0.5) });
    try testing.expectEqual(c, m2.geom.?);
    try testing.expect(s.geometry.items[c].kind == .arc);
    _ = try b.dof();
}

test "trim a segment's middle: two in line, the length over both" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const g = try s.addSegment(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const twin = try s.addSegment(b.a(), .{ .x = 0, .y = 8 }, .{ .x = 10, .y = 8 }, false);
    const c = try s.addCircle(b.a(), .{ .x = 5, .y = 0 }, 2, false);
    _ = try s.addConstraint(b.a(), .{ .kind = .{ .equal = .{ .a = g, .b = twin } } });
    const m = try trim(s, b.a(), g, .{ .x = 5, .y = 0 });
    const g2 = m.second.?;
    try near(try b.end(g, .end), 3, 0);
    try near(try b.end(g2, .start), 7, 0);
    try near(try b.end(g2, .end), 10, 0);
    // The line's 4, twin's 4 - 1, the circle's 3: cut ends add none.
    try testing.expectEqual(10, try b.dof());
    // And the circle's top half goes, between the two ends that touch it.
    _ = try trim(s, b.a(), c, .{ .x = 5, .y = 2 });
    try near(try b.end(c, .start), 3, 0);
    try near(try b.end(c, .end), 7, 0);
    try testing.expectEqual(10, try b.dof());
}

test "trim arcs, an ellipse and a Bezier curve; an uncut curve goes whole" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    // A half circle cut in its middle by a slot of two lines.
    const g = try s.addArc(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = -10, .y = 0 }, false);
    _ = try s.addSegment(b.a(), .{ .x = -2, .y = 5 }, .{ .x = -2, .y = 15 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 2, .y = 5 }, .{ .x = 2, .y = 15 }, false);
    const free0 = try b.dof();
    const m = try trim(s, b.a(), g, .{ .x = 0, .y = 10 });
    try near(try b.end(g, .end), 2, @sqrt(96.0));
    try near(try b.end(m.second.?, .start), -2, @sqrt(96.0));
    try testing.expectEqual(free0, try b.dof());
    // An ellipse, opened, then its arc cut in two.
    const e = try s.addEllipse(b.a(), .{ .x = 100, .y = 0 }, .{ .x = 110, .y = 0 }, 5, null, false);
    _ = try s.addSegment(b.a(), .{ .x = 100, .y = -9 }, .{ .x = 100, .y = 9 }, false);
    const free1 = try b.dof();
    _ = try trim(s, b.a(), e, .{ .x = 90, .y = 0 });
    try near(try b.end(e, .start), 100, -5);
    try near(try b.end(e, .end), 100, 5);
    try testing.expectEqual(free1, try b.dof());
    _ = try s.addSegment(b.a(), .{ .x = 100, .y = -2 }, .{ .x = 120, .y = -2 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 100, .y = 2 }, .{ .x = 120, .y = 2 }, false);
    const free2 = try b.dof();
    const m2 = try trim(s, b.a(), e, .{ .x = 110, .y = 0 });
    try testing.expect(m2.second != null);
    try testing.expectEqual(free2, try b.dof());
    // A Bézier curve keeps the shape of what is left.
    const z = try s.addBezier(b.a(), .{ .x = 200, .y = 0 }, .{ .x = 210, .y = 20 }, .{ .x = 220, .y = -20 }, .{ .x = 230, .y = 0 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 215, .y = -9 }, .{ .x = 215, .y = 9 }, false);
    const was = geom.cubicAt(s.bezierPoints(s.geometry.items[z].kind.bezier), 0.25);
    _ = try trim(s, b.a(), z, .{ .x = 225, .y = -5 });
    try near(try b.end(z, .end), 215, 0);
    try near(geom.cubicAt(s.bezierPoints(s.geometry.items[z].kind.bezier), 0.5), was.x, was.y);
    _ = try b.dof();
    // Alone, a curve goes whole.
    const lone = try s.addBezier(b.a(), .{ .x = 300, .y = 0 }, .{ .x = 310, .y = 20 }, .{ .x = 320, .y = -20 }, .{ .x = 330, .y = 0 }, false);
    const m3 = try trim(s, b.a(), lone, .{ .x = 315, .y = 0 });
    try testing.expectEqual(null, m3.geom);
    try testing.expect(s.geometry.items[lone].removed);
}

test "extend a segment and an arc to the next curve, and nothing ahead" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const g = try s.addSegment(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 5, .y = 0 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 8, .y = -5 }, .{ .x = 8, .y = 5 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 12, .y = -5 }, .{ .x = 12, .y = 5 }, false);
    const free0 = try b.dof();
    _ = try extend(s, b.a(), g, .{ .x = 4, .y = 0 });
    try near(try b.end(g, .end), 8, 0);
    try testing.expectEqual(free0 - 1, try b.dof());
    // On again, to the next: no point left behind, nothing measured there.
    const n = s.geometry.items.len;
    _ = try extend(s, b.a(), g, .{ .x = 7, .y = 0 });
    try near(try b.end(g, .end), 12, 0);
    try testing.expectEqual(n, s.geometry.items.len);
    try testing.expectEqual(free0 - 1, try b.dof());
    try testing.expectError(error.NothingAhead, extend(s, b.a(), g, .{ .x = 1, .y = 0 }));
    // An arc backwards round its circle.
    const r = try s.addArc(b.a(), .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 10 }, .{ .x = 90, .y = 0 }, false);
    _ = try s.addSegment(b.a(), .{ .x = 105, .y = 0 }, .{ .x = 115, .y = 0 }, false);
    _ = try extend(s, b.a(), r, .{ .x = 100, .y = 10 });
    try near(try b.end(r, .start), 110, 0);
    _ = try b.dof();
}

/// Curve `g` split at `q`: what holds the sketch held still, nothing over,
/// the cut free along the curve (`free_cuts` of them).
fn splits(b: *Bench, g: GeomId, q: Point, free_cuts: usize) !GeomId {
    const was = try b.dof();
    const m = try split(&b.s, b.a(), g, q);
    try testing.expectEqual(g, m.geom.?);
    try testing.expectEqual(was + free_cuts, try b.dof());
    return m.second.?;
}

test "split a segment: two in line, its length over both, what is on it with its own part" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const g = try s.addSegment(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, false);
    const p = try s.addPoint(b.a(), .{ .x = 8, .y = 0 }, false);
    const on = try s.addConstraint(b.a(), .{ .kind = .{ .point_on = .{ .p = .{ .geom = p, .role = .point }, .on = g } } });
    const len = try s.addConstraint(b.a(), .{ .kind = .{ .distance = .{ .a = .{ .geom = g, .role = .start }, .b = .{ .geom = g, .role = .end }, .value = 10 } } });
    const g2 = try splits(&b, g, .{ .x = 4, .y = 0.3 }, 1);
    try near(try b.end(g, .end), 4, 0);
    try near(try b.end(g2, .start), 4, 0);
    try near(try b.end(g2, .end), 10, 0);
    try testing.expectEqual(g2, s.constraints.items[on].kind.point_on.on);
    var found = false;
    for (s.constraints.items) |c| if (c.kind == .distance) {
        found = c.kind.distance.b.geom == g2;
    };
    try testing.expect(found);
    _ = len;
    try testing.expectError(error.AtEnd, split(s, b.a(), g, .{ .x = -1, .y = 0 }));
    // At a crossing, or at a point there, it is held to it.
    _ = try s.addSegment(b.a(), .{ .x = 6, .y = -3 }, .{ .x = 6, .y = 3 }, false);
    const g3 = try splits(&b, g2, .{ .x = 6, .y = 0 }, 0);
    _ = try splits(&b, g3, .{ .x = 8, .y = 0 }, 0);
}

test "split an arc, a circle, an ellipse and a Bezier curve: the same shape, in parts" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const g = try s.addArc(b.a(), .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = -10, .y = 0 }, false);
    const g2 = try splits(&b, g, .{ .x = 0, .y = 9 }, 1);
    try near(try b.end(g, .end), 0, 10);
    try near(try b.end(g2, .end), -10, 0);
    // A circle: there, and straight across; each half again in two.
    const c = try s.addCircle(b.a(), .{ .x = 50, .y = 0 }, 10, false);
    const c2 = try splits(&b, c, .{ .x = 61, .y = 0 }, 2);
    try near(try b.end(c, .start), 60, 0);
    try near(try b.end(c, .end), 40, 0);
    try near(try b.end(c2, .start), 40, 0);
    try near(try b.end(c2, .end), 60, 0);
    _ = try splits(&b, c2, .{ .x = 50, .y = -10 }, 1);
    // An ellipse the same, and its arc.
    const e = try s.addEllipse(b.a(), .{ .x = 100, .y = 0 }, .{ .x = 110, .y = 0 }, 5, null, false);
    _ = try splits(&b, e, .{ .x = 100, .y = 6 }, 2);
    try near(try b.end(e, .start), 100, 5);
    try near(try b.end(e, .end), 100, -5);
    _ = try splits(&b, e, .{ .x = 90, .y = 0 }, 1);
    // A Bézier curve: the same shape, joined smooth.
    const z = try s.addBezier(b.a(), .{ .x = 200, .y = 0 }, .{ .x = 210, .y = 20 }, .{ .x = 220, .y = -20 }, .{ .x = 230, .y = 0 }, false);
    const m = try split(s, b.a(), z, .{ .x = 215, .y = 0 });
    try near(try b.end(z, .end), 215, 0);
    var smooth = false;
    for (s.constraints.items) |k| if (k.kind == .joint_angle and k.kind.joint_angle.a.geom == z) {
        smooth = true;
    };
    try testing.expect(smooth);
    _ = try b.dof();
    try near(try b.end(m.second.?, .end), 230, 0);
}

test "split a rectangle's side: the object exploded, its shape held" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const s = &b.s;
    const o = try root.library.addRect(s, b.a(), .corners, .{ .x0 = 0, .y0 = 0, .x1 = 20, .y1 = 10 }, false);
    const side = (try s.groups.get(o)).geometry.items[0];
    const m = try split(s, b.a(), side, .{ .x = 5, .y = 0 });
    try testing.expect(m.exploded);
    _ = try b.dof();
}

/// How many curves there are, and how many of them have an end that
/// nothing else is at (each such end).
fn leftover(b: *Bench) ![2]usize {
    var n: [2]usize = .{ 0, 0 };
    for (b.s.geometry.items, 0..) |g, i| {
        if (g.removed or g.construction or g.kind == .point) continue;
        n[0] += 1;
        for ([_]Role{ .start, .end }) |r| {
            const p = b.s.point(.{ .geom = @intCast(i), .role = r }) catch continue;
            if (try pieces.otherAt(&b.s, b.a(), @intCast(i), p) == null) n[1] += 1;
        }
    }
    return n;
}

fn line(b: *Bench, x0: f64, y0: f64, x1: f64, y1: f64) !GeomId {
    return b.s.addSegment(b.a(), .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 }, false);
}

fn trimAll(b: *Bench, g: GeomId, x: f64, y: f64) !Made {
    var changes: std.ArrayList(outline.Change) = .empty;
    const m = try trimWithOrphans(&b.s, b.a(), g, .{ .x = x, .y = y }, &changes);
    _ = try b.dof();
    return m;
}

test "trim with what it orphans: a chain up to where a path still closes" {
    var b = try Bench.init();
    defer b.arena.deinit();
    // A square, a bump of three lines on its right side, and a line out
    // from the bump's corner, on no closed path before.
    const right = try line(&b, 10, 0, 10, 10);
    _ = try line(&b, 0, 0, 10, 0);
    _ = try line(&b, 10, 10, 0, 10);
    _ = try line(&b, 0, 10, 0, 0);
    const p = try line(&b, 10, 7, 15, 7);
    const q = try line(&b, 15, 7, 15, 3);
    const r = try line(&b, 15, 3, 10, 3);
    const out = try line(&b, 15, 7, 20, 9);
    try testing.expectEqual(3, (try orphans(&b.s, b.a(), q, .{ .x = 15, .y = 5 })).len);
    _ = try trimAll(&b, q, 15, 5);
    for ([_]GeomId{ p, q, r }) |g| try testing.expect(b.s.geometry.items[g].removed);
    try testing.expect(!b.s.geometry.items[out].removed);
    try testing.expect(!b.s.geometry.items[right].removed);
    try near(try b.end(right, .start), 10, 0);
    try near(try b.end(right, .end), 10, 10);
    try testing.expectEqual([2]usize{ 5, 2 }, try leftover(&b));
    // On no closed path: it goes alone.
    try testing.expectEqual(1, (try orphans(&b.s, b.a(), out, .{ .x = 17, .y = 7.8 })).len);
    // A side of the square: all of it.
    _ = try trimAll(&b, right, 10, 5);
    try testing.expectEqual([2]usize{ 1, 2 }, try leftover(&b));
}

test "trim with what it orphans: parts of curves, those that overshoot left" {
    var b = try Bench.init();
    defer b.arena.deinit();
    // Lines crossing at the corners of two rooms, each running on past.
    const top = try line(&b, -2, 10, 22, 10);
    const bottom = try line(&b, -2, 0, 22, 0);
    const left = try line(&b, 0, -2, 0, 12);
    const wall = try line(&b, 10, -2, 10, 12);
    const right = try line(&b, 20, -2, 20, 12);
    // The right room's far side: its floor and ceiling go too.
    _ = try trimAll(&b, right, 20, 5);
    try testing.expect(!b.s.geometry.items[right].removed);
    try near(try b.end(top, .end), 10, 10);
    try near(try b.end(bottom, .end), 10, 0);
    try near(try b.end(right, .end), 20, 0);
    // What ran on past the far corners is there still, and the left room.
    try testing.expectEqual(8, (try leftover(&b))[0]);
    try testing.expectEqual(4, (try orphans(&b.s, b.a(), left, .{ .x = 0, .y = 5 })).len);
    // The wall between is shared: taken from the left room now, all goes.
    _ = try trimAll(&b, wall, 10, 5);
    for ([_]GeomId{ top, bottom, left, wall }) |g| if (!b.s.geometry.items[g].removed) {
        const e = try b.end(g, .start);
        const f = try b.end(g, .end);
        try testing.expect(dist(e, f) < 3);
    };
}

test "trim with what it orphans: round curves, and what two circles share" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const c = try b.s.addCircle(b.a(), .{ .x = 0, .y = 0 }, 5, false);
    const d = try b.s.addCircle(b.a(), .{ .x = 6, .y = 0 }, 5, false);
    // The first's far side: what is left of it, inside the second, still
    // closes with that.
    try testing.expectEqual(1, (try orphans(&b.s, b.a(), c, .{ .x = -5, .y = 0 })).len);
    _ = try trimAll(&b, c, -5, 0);
    try testing.expectEqual([2]usize{ 2, 0 }, try leftover(&b));
    // Then the lens's own arc goes alone, and the circle after it whole.
    _ = try trimAll(&b, c, 5, 0);
    try testing.expect(b.s.geometry.items[c].removed);
    _ = try trimAll(&b, d, 11, 0);
    try testing.expectEqual([2]usize{ 0, 0 }, try leftover(&b));
}

test "trim with what it orphans: a construction line closes nothing, and a dimensioned one goes clean" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const x = try line(&b, 0, 0, 10, 0);
    const y = try line(&b, 10, 0, 5, 8);
    const z = try line(&b, 5, 8, 0, 0);
    const k = try b.s.addSegment(b.a(), .{ .x = 5, .y = -3 }, .{ .x = 5, .y = 12 }, true);
    _ = try b.s.addConstraint(b.a(), .{ .kind = .{ .distance = .{ .a = .{ .geom = x, .role = .start }, .b = .{ .geom = x, .role = .end }, .value = 10 } } });
    _ = try b.s.addConstraint(b.a(), .{ .kind = .{ .coincident = .{ .{ .geom = x, .role = .end }, .{ .geom = y, .role = .start } } } });
    // x is cut by the construction line; both its halves go.
    _ = try trimAll(&b, y, 7.5, 4);
    for ([_]GeomId{ x, y, z }) |g| try testing.expect(b.s.geometry.items[g].removed);
    try testing.expect(!b.s.geometry.items[k].removed);
    var points: usize = 0;
    for (b.s.geometry.items) |g| if (!g.removed and g.kind == .point) {
        points += 1;
    };
    var fresh = try Bench.init();
    defer fresh.arena.deinit();
    for (fresh.s.geometry.items) |g| if (!g.removed and g.kind == .point) {
        points -= 1;
    };
    try testing.expectEqual(0, points);
    // The construction line alone.
    try testing.expectEqual(1, (try orphans(&b.s, b.a(), k, .{ .x = 5, .y = 4 })).len);
}

test "trim with what it orphans: copies in a symmetry go with their originals" {
    var b = try Bench.init();
    defer b.arena.deinit();
    const u = try line(&b, 2, 0, 6, 4);
    const v = try line(&b, 6, 4, 2, 8);
    const ax = try line(&b, 0, -5, 0, 15);
    b.s.geometry.items[ax].construction = true;
    const j = try line(&b, -2, 0, 2, 0);
    const l = try line(&b, -2, 8, 2, 8);
    _ = try root.symmetry.add(&b.s, b.a(), &.{ u, v }, .{ .line = ax, .copies = 1, .mirrored = true });
    const before = try leftover(&b);
    try testing.expectEqual([2]usize{ 6, 0 }, before);
    // (The axis cuts the lines across it in two.)
    try testing.expectEqual(8, (try orphans(&b.s, b.a(), u, .{ .x = 4, .y = 2 })).len);
    _ = try trimAll(&b, u, 4, 2);
    for ([_]GeomId{ u, v, j, l }) |g| try testing.expect(b.s.geometry.items[g].removed);
    try testing.expectEqual(0, (try leftover(&b))[0]);
}

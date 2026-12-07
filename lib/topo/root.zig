//! Topology (the owner, 2026-12-06: "a common 2D API that adopts the
//! concepts of Vertex, Edge, Wire and Face", with backends for OCCT and
//! Graven's own geometry; design in the blueprint, "Geometry API for
//! extensions"). The words and their meaning are OCCT's:
//!
//! * an **Edge** is one curve between two ends: a line, a quadratic or
//!   cubic Bézier, or a conic (an arc of a circle or ellipse, exact);
//! * a **Vertex** is where edges end;
//! * a **Wire** is edges joined end to end, each starting where the one
//!   before it ends: a 1D path on a 2D plane (the owner, 2026-12-06), open
//!   or closed, with no fill and no branches, measured along its length;
//! * a **Face** is a closed outer Wire with closed hole Wires inside it,
//!   filled: outer counter-clockwise, holes clockwise (y up).
//!
//! Every edge carries a `Name`: what it was made from, never where it sits
//! in a list. Operations (`fuse`, `cut`, `common`, the owner's choice of
//! OCCT's names) carry names through, so a piece of an edge split by a
//! boolean keeps its source's key with the part of the source it covers;
//! a reference held by name survives an edit or fails visibly, never
//! moving to whatever now sits at the same index (the blueprint's "Stable
//! identity through the backends").
//!
//! Plain data, no objects: an operation takes slices and an allocator and
//! returns new slices. Backends are chosen per operation (`Backend`) and
//! live outside this file: OCCT's in `occt/backend.zig` (part of this
//! library), Graven's exact 2D geometry in Graven (`lib/topo_exact`). Units
//! are the caller's (mm in documents); y points up.
//!
//! This folder is a library of its own inside Graven (the owner,
//! 2026-12-07), gathered so it can later move to a repository of its own:
//! README.md lists what it depends on.

const std = @import("std");
/// The curves everything here is made of (Graven's `geom` re-exports
/// them): points, segments, contours, outlines, boxes, arc lengths and the
/// exact booleans.
pub const curve = @import("curve.zig");
const geom = curve;

const Allocator = std.mem.Allocator;
pub const Point = geom.Point;
pub const Segment = geom.Segment;

/// What an edge was made from: the caller's `key` for the curve it came
/// from (a sketch geometry's ID and part, a glyph's contour, anything that
/// names it stably), and the part of that curve it covers, from parameter
/// `t0` to `t1` of the curve as first named (0 to 1: all of it; `t0 > t1`:
/// it runs against it). Pieces of one curve sort along it by `t0`.
pub const Name = struct {
    key: u64,
    t0: f64 = 0,
    t1: f64 = 1,

    /// No name: made by an operation from nothing the caller named.
    pub const none: Name = .{ .key = std.math.maxInt(u64) };

    /// The name of the part of this edge between its own parameters
    /// `from` and `to`: the same key, the matching part of its source.
    pub fn sub(n: Name, from: f64, to: f64) Name {
        const d = n.t1 - n.t0;
        return .{ .key = n.key, .t0 = n.t0 + from * d, .t1 = n.t0 + to * d };
    }

    pub fn sameKey(a: Name, b: Name) bool {
        return a.key == b.key;
    }

    /// Whether it covers the whole of its source (either way round).
    pub fn whole(n: Name) bool {
        return @min(n.t0, n.t1) == 0 and @max(n.t0, n.t1) == 1;
    }
};

/// A point where edges end, named by the edge that starts there.
pub const Vertex = struct {
    at: Point,
    /// The edge leaving it (in its wire), whose start it is.
    edge: Name,
};

/// One curve from its start to its end, named.
pub const Edge = struct {
    curve: Segment,
    name: Name,

    pub fn line(p0: Point, p1: Point, name: Name) Edge {
        return .{ .curve = .{ .line = .{ p0, p1 } }, .name = name };
    }

    pub fn cubic(p0: Point, c1: Point, c2: Point, p3: Point, name: Name) Edge {
        return .{ .curve = .{ .cubic = .{ p0, c1, c2, p3 } }, .name = name };
    }

    /// An arc of the circle about `c` of radius `r`, from angle `from`
    /// turning through `sweep` (radians, counter-clockwise when positive):
    /// one to four exact conics (one at most a quarter turn), each named as
    /// its share of the arc, appended to `out`. A full circle is `sweep`
    /// 2π.
    pub fn arc(a: Allocator, out: *std.ArrayList(Edge), c: Point, r: f64, from: f64, sweep: f64, name: Name) Allocator.Error!void {
        var buf: [4]Segment = undefined;
        try appendShared(a, out, geom.arc(c, r, from, sweep, &buf), name);
    }

    /// An arc of the ellipse c + u cos t + v sin t, t from `from` through
    /// `sweep`, as `arc`.
    pub fn ellipseArc(a: Allocator, out: *std.ArrayList(Edge), c: Point, u: Point, v: Point, from: f64, sweep: f64, name: Name) Allocator.Error!void {
        var buf: [4]Segment = undefined;
        try appendShared(a, out, geom.ellipseArc(c, u, v, from, sweep, &buf), name);
    }

    fn appendShared(a: Allocator, out: *std.ArrayList(Edge), segs: []const Segment, name: Name) Allocator.Error!void {
        const n: f64 = @floatFromInt(segs.len);
        for (segs, 0..) |s, i| {
            const k: f64 = @floatFromInt(i);
            try out.append(a, .{ .curve = s, .name = name.sub(k / n, (k + 1) / n) });
        }
    }

    pub fn start(e: Edge) Point {
        return e.curve.start();
    }

    pub fn end(e: Edge) Point {
        return e.curve.end();
    }

    /// The same curve run the other way, its name too.
    pub fn reversed(e: Edge) Edge {
        return .{ .curve = e.curve.reversed(), .name = .{ .key = e.name.key, .t0 = e.name.t1, .t1 = e.name.t0 } };
    }

    pub fn length(e: Edge) f64 {
        return geom.arclength.segmentLength(e.curve);
    }
};

/// How near two ends must be to join (relative to the wire's size).
pub const join_tol: f64 = 1e-9;

pub const Error = Allocator.Error || error{
    /// An edge does not start where the one before it ends.
    NotJoined,
    /// A face's wire is open.
    NotClosed,
    /// A backend's operation failed (the curves met in a way it cannot
    /// resolve).
    Failed,
};

/// Edges joined end to end (see the file's comment). Made by `init`,
/// which checks the joins.
pub const Wire = struct {
    edges: []const Edge,

    /// A wire of `edges` as given (not copied), each starting where the
    /// one before it ends (within `join_tol` of the wire's size).
    pub fn init(edges: []const Edge) Error!Wire {
        const tol = tolFor(edges);
        for (edges[0..edges.len -| 1], edges[@min(1, edges.len)..]) |e0, e1| {
            if (!near(e0.end(), e1.start(), tol)) return error.NotJoined;
        }
        return .{ .edges = edges };
    }

    /// Whether its last edge ends where its first starts.
    pub fn closed(w: Wire) bool {
        if (w.edges.len == 0) return false;
        return near(w.edges[w.edges.len - 1].end(), w.edges[0].start(), tolFor(w.edges));
    }

    /// Its vertices in order: each edge's start, and for an open wire the
    /// last edge's end too (named by that edge).
    pub fn vertices(w: Wire, a: Allocator) Allocator.Error![]Vertex {
        if (w.edges.len == 0) return &.{};
        const open = !w.closed();
        const out = try a.alloc(Vertex, w.edges.len + @intFromBool(open));
        for (w.edges, 0..) |e, i| out[i] = .{ .at = e.start(), .edge = e.name };
        if (open) out[w.edges.len] = .{ .at = w.edges[w.edges.len - 1].end(), .edge = w.edges[w.edges.len - 1].name };
        return out;
    }

    /// Its curves, for `geom`.
    pub fn segments(w: Wire, a: Allocator) Allocator.Error![]Segment {
        const out = try a.alloc(Segment, w.edges.len);
        for (w.edges, out) |e, *s| s.* = e.curve;
        return out;
    }

    /// Run the other way: edges reversed, in the opposite order.
    pub fn reversed(w: Wire, a: Allocator) Allocator.Error!Wire {
        const out = try a.alloc(Edge, w.edges.len);
        for (w.edges, 0..) |e, i| out[w.edges.len - 1 - i] = e.reversed();
        return .{ .edges = out };
    }

    /// The signed area it encloses (counter-clockwise positive), as a
    /// closed wire (an open one as if closed by a straight line).
    pub fn signedArea(w: Wire) f64 {
        var s: f64 = 0;
        for (w.edges) |e| s += e.curve.areaTerm();
        if (w.edges.len > 0 and !w.closed()) {
            const close: Segment = .{ .line = .{ w.edges[w.edges.len - 1].end(), w.edges[0].start() } };
            s += close.areaTerm();
        }
        return s;
    }

    /// Its length along its curves: exact for lines and arcs of circles,
    /// integrated for Béziers and ellipses (`geom.arclength`).
    pub fn length(w: Wire) f64 {
        var l: f64 = 0;
        for (w.edges) |e| l += e.length();
        return l;
    }

    /// Measured along its length, for places at lengths along it
    /// (`Measure.at`) and equal parts (`Measure.divide`). Free with
    /// `Measure.deinit`.
    pub fn measure(w: Wire, a: Allocator) Allocator.Error!Measure {
        const segs = try w.segments(a);
        defer a.free(segs);
        return .{ .m = try geom.arclength.Measure.init(a, segs), .wire = w };
    }
};

/// A wire measured along its length (`Wire.measure`).
pub const Measure = struct {
    m: geom.arclength.Measure,
    wire: Wire,

    /// A place along a wire: where, its unit direction there, the edge it
    /// is on (by index and by name) and that edge's parameter there, and
    /// its length along the wire from its start.
    pub const Place = struct { at: Point, dir: Point, edge: u32, name: Name, t: f64, s: f64 };

    pub fn deinit(m: *Measure, a: Allocator) void {
        m.m.deinit(a);
    }

    pub fn length(m: Measure) f64 {
        return m.m.length();
    }

    /// The place `s` along it from its start (clamped to its ends).
    pub fn at(m: Measure, s: f64) ?Place {
        const p = m.m.at(s) orelse return null;
        return m.place(p);
    }

    /// `n` equal parts: the `n + 1` places at lengths 0, L/n, … L (on a
    /// closed wire the last is the first again).
    pub fn divide(m: Measure, a: Allocator, n: u32) Allocator.Error![]Place {
        const ps = try m.m.divide(a, n);
        defer a.free(ps);
        const out = try a.alloc(Place, ps.len);
        for (ps, out) |p, *o| o.* = m.place(p);
        return out;
    }

    fn place(m: Measure, p: geom.arclength.Place) Place {
        return .{ .at = p.at, .dir = p.dir, .edge = p.seg, .name = m.wire.edges[p.seg].name, .t = p.t, .s = p.s };
    }
};

/// A closed outer wire and closed hole wires inside it, filled.
pub const Face = struct {
    outer: Wire,
    holes: []const Wire = &.{},

    /// A face of these wires, each closed, the outer turned
    /// counter-clockwise and the holes clockwise (copied where turned).
    pub fn init(a: Allocator, outer: Wire, holes: []const Wire) Error!Face {
        if (!outer.closed()) return error.NotClosed;
        const o = if (outer.signedArea() < 0) try outer.reversed(a) else outer;
        const hs = try a.alloc(Wire, holes.len);
        for (holes, hs) |h, *d| {
            if (!h.closed()) return error.NotClosed;
            d.* = if (h.signedArea() > 0) try h.reversed(a) else h;
        }
        return .{ .outer = o, .holes = hs };
    }

    /// The face an enclosed wire bounds (the owner, 2026-12-06): any
    /// closed wire, whichever way it runs (turned counter-clockwise; an
    /// open one is refused). Holes come from `init` or `facesEvenOdd`.
    pub fn fromWire(a: Allocator, w: Wire) Error!Face {
        return init(a, w, &.{});
    }

    /// Its area: the outer's less its holes'.
    pub fn area(f: Face) f64 {
        var s = f.outer.signedArea();
        for (f.holes) |h| s += h.signedArea();
        return s;
    }

    /// Its wires as `geom` contours (outer first).
    pub fn outline(f: Face, a: Allocator) Allocator.Error!geom.Outline {
        const cs = try a.alloc(geom.Contour, 1 + f.holes.len);
        cs[0] = .{ .segments = try f.outer.segments(a) };
        for (f.holes, cs[1..]) |h, *c| c.* = .{ .segments = try h.segments(a) };
        return .{ .contours = cs };
    }

    /// Every edge, outer wire first.
    pub fn edges(f: Face, a: Allocator) Allocator.Error![]Edge {
        var out: std.ArrayList(Edge) = .empty;
        try out.appendSlice(a, f.outer.edges);
        for (f.holes) |h| try out.appendSlice(a, h.edges);
        return out.toOwnedSlice(a);
    }
};

/// A rounded rectangle `w` x `h` about (cx, cy), corner radius `r` (0:
/// square corners), as a closed wire counter-clockwise from the bottom
/// side: its sides named key .. key + 3 (bottom, right, top, left), its
/// corners key + 4 .. key + 7 (bottom right round to bottom left). Lines
/// and exact quarter arcs, joined exactly.
pub fn roundRect(a: Allocator, cx: f64, cy: f64, w: f64, h: f64, r_in: f64, key: u64) Error!Wire {
    const r = std.math.clamp(r_in, 0, @min(w, h) / 2);
    const pi = std.math.pi;
    const x0 = cx - w / 2;
    const x1 = cx + w / 2;
    const y0 = cy - h / 2;
    const y1 = cy + h / 2;
    var es: std.ArrayList(Edge) = .empty;
    const sides = [4][2]Point{
        .{ .{ .x = x0 + r, .y = y0 }, .{ .x = x1 - r, .y = y0 } },
        .{ .{ .x = x1, .y = y0 + r }, .{ .x = x1, .y = y1 - r } },
        .{ .{ .x = x1 - r, .y = y1 }, .{ .x = x0 + r, .y = y1 } },
        .{ .{ .x = x0, .y = y1 - r }, .{ .x = x0, .y = y0 + r } },
    };
    const centres = [4]Point{ .{ .x = x1 - r, .y = y0 + r }, .{ .x = x1 - r, .y = y1 - r }, .{ .x = x0 + r, .y = y1 - r }, .{ .x = x0 + r, .y = y0 + r } };
    for (0..4) |i| {
        if (!sides[i][0].eql(sides[i][1])) try es.append(a, .line(sides[i][0], sides[i][1], .{ .key = key + i }));
        if (r > 0) try Edge.arc(a, &es, centres[i], r, -pi / 2.0 + pi / 2.0 * @as(f64, @floatFromInt(i)), pi / 2.0, .{ .key = key + 4 + i });
    }
    const e = es.items;
    for (e[1..], 1..) |*x, k| setEnds(&x.curve, e[k - 1].end(), x.end());
    setEnds(&e[e.len - 1].curve, e[e.len - 1].start(), e[0].start());
    return Wire.init(e);
}

/// Faces as one `geom` outline (every wire a contour; filled even-odd
/// while the faces do not overlap).
pub fn outlineOf(a: Allocator, faces: []const Face) Allocator.Error!geom.Outline {
    var cs: std.ArrayList(geom.Contour) = .empty;
    for (faces) |f| {
        const o = try f.outline(a);
        try cs.appendSlice(a, o.contours);
    }
    return .{ .contours = try cs.toOwnedSlice(a) };
}

/// Closed wires sorted into faces: a counter-clockwise wire is an outer,
/// a clockwise one a hole of the smallest outer holding it (even-odd
/// regions, as `geom.boolean` returns them). A hole no outer holds is
/// dropped.
pub fn facesOf(a: Allocator, wires: []const Wire) Error![]Face {
    var outers: std.ArrayList(u32) = .empty;
    defer outers.deinit(a);
    for (wires, 0..) |w, i| if (w.signedArea() > 0) try outers.append(a, @intCast(i));
    const holes = try a.alloc(std.ArrayList(Wire), outers.items.len);
    defer a.free(holes);
    for (holes) |*h| h.* = .empty;
    for (wires) |w| {
        if (w.signedArea() > 0 or w.edges.len == 0) continue;
        const p = inner(w);
        var best: ?usize = null;
        var best_area: f64 = std.math.inf(f64);
        for (outers.items, 0..) |oi, k| {
            const o = wires[oi];
            const ar = o.signedArea();
            if (ar >= best_area) continue;
            const segs = try o.segments(a);
            defer a.free(segs);
            if (geom.boolean.contains(.{ .contours = &.{.{ .segments = segs }} }, p)) {
                best = k;
                best_area = ar;
            }
        }
        if (best) |k| try holes[k].append(a, w);
    }
    const out = try a.alloc(Face, outers.items.len);
    for (outers.items, out, holes) |oi, *f, *h| f.* = .{ .outer = wires[oi], .holes = try h.toOwnedSlice(a) };
    return out;
}

/// Loose edges joined end to end into closed wires (edges turned round,
/// names and all, as they need to be; ends within `tol` join, and are made
/// to meet exactly), and how many edges closed no wire.
pub const Chained = struct { wires: []Wire, open: usize };

pub fn closedWires(a: Allocator, edges: []const Edge, tol: f64) Allocator.Error!Chained {
    const used = try a.alloc(bool, edges.len);
    defer a.free(used);
    @memset(used, false);
    var wires: std.ArrayList(Wire) = .empty;
    var open: usize = 0;
    for (edges, 0..) |first, i| {
        if (used[i]) continue;
        used[i] = true;
        var parts: std.ArrayList(Edge) = .empty;
        try parts.append(a, first);
        var done = near(first.end(), first.start(), tol);
        while (!done) {
            const at = parts.items[parts.items.len - 1].end();
            const next = for (edges, 0..) |e, k| {
                if (used[k]) continue;
                if (near(e.start(), at, tol)) break .{ k, e };
                if (near(e.end(), at, tol)) break .{ k, e.reversed() };
            } else null;
            const nx = next orelse break;
            used[nx[0]] = true;
            try parts.append(a, nx[1]);
            done = near(nx[1].end(), parts.items[0].start(), tol);
        }
        if (!done) {
            open += parts.items.len;
            parts.deinit(a);
            continue;
        }
        // Exactly closed: each starts where the last ended.
        const es = parts.items;
        for (es[1..], 1..) |*e, k| setEnds(&e.curve, es[k - 1].end(), e.end());
        setEnds(&es[es.len - 1].curve, es[es.len - 1].start(), es[0].start());
        try wires.append(a, .{ .edges = es });
    }
    return .{ .wires = try wires.toOwnedSlice(a), .open = open };
}

/// Closed wires that do not cross, filled even-odd (as a sketch's
/// profiles are): a wire inside an even number of others bounds a face, one
/// inside an odd number a hole in the face of the wire just outside it.
/// Wires are turned (copied) so outers run counter-clockwise and holes
/// clockwise; then `facesOf`.
pub fn facesEvenOdd(a: Allocator, wires: []const Wire) Error![]Face {
    const outlines = try a.alloc(geom.Outline, wires.len);
    defer a.free(outlines);
    for (wires, outlines) |w, *o| {
        const cs = try a.alloc(geom.Contour, 1);
        cs[0] = .{ .segments = try w.segments(a) };
        o.* = .{ .contours = cs };
    }
    defer for (outlines) |o| {
        a.free(o.contours[0].segments);
        a.free(o.contours);
    };
    const turned = try a.alloc(Wire, wires.len);
    defer a.free(turned);
    for (wires, 0..) |w, i| {
        if (w.edges.len == 0) {
            turned[i] = w;
            continue;
        }
        const p = inner(w);
        var depth: usize = 0;
        for (outlines, 0..) |o, j| {
            if (i != j and geom.boolean.contains(o, p)) depth += 1;
        }
        const ccw = w.signedArea() > 0;
        turned[i] = if ((depth % 2 == 0) != ccw) try w.reversed(a) else w;
    }
    return facesOf(a, turned);
}

/// Moves a segment's ends to `p0` and `p1` (control points kept).
pub fn setEnds(s: *Segment, p0: Point, p1: Point) void {
    switch (s.*) {
        .conic => |*c| {
            c.p[0] = p0;
            c.p[2] = p1;
        },
        inline else => |*q| {
            q[0] = p0;
            q[q.len - 1] = p1;
        },
    }
}

/// The parameter of the point of `s` nearest `p` (sampled, then refined
/// by Newton's method on the squared distance): where a piece's end lies
/// on the curve it was cut from.
pub fn paramOf(s: Segment, p: Point) f64 {
    const n = 64;
    var best: f64 = 0;
    var best_d = std.math.inf(f64);
    for (0..n + 1) |i| {
        const t = @as(f64, @floatFromInt(i)) / n;
        const q = s.at(t);
        const d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y);
        if (d < best_d) {
            best_d = d;
            best = t;
        }
    }
    const f = struct {
        fn g(seg: Segment, q: Point, x: f64) f64 {
            const a = seg.at(std.math.clamp(x, 0, 1));
            return (a.x - q.x) * (a.x - q.x) + (a.y - q.y) * (a.y - q.y);
        }
    }.g;
    var t = best;
    const h = 1e-6;
    for (0..30) |_| {
        const d1 = (f(s, p, t + h) - f(s, p, t - h)) / (2 * h);
        const d2 = (f(s, p, t + h) - 2 * f(s, p, t) + f(s, p, t - h)) / (h * h);
        if (d2 <= 0) break;
        const next = std.math.clamp(t - d1 / d2, 0, 1);
        if (@abs(next - t) < 1e-14) break;
        t = next;
    }
    return t;
}

/// A point of a wire's curve (the middle of its first edge): for
/// containment between wires that do not cross.
fn inner(w: Wire) Point {
    return w.edges[0].curve.at(0.5);
}

fn tolFor(edges: []const Edge) f64 {
    var b = geom.Box.empty;
    for (edges) |e| b = b.addPoint(e.start()).addPoint(e.end());
    return join_tol * @max(1.0, @max(b.width(), b.height()));
}

fn near(p: Point, q: Point, tol: f64) bool {
    return @abs(p.x - q.x) + @abs(p.y - q.y) <= tol;
}

/// Which way two operands combine (OCCT's and build123d's names, the
/// owner's choice).
pub const Op = enum {
    /// Everything either covers.
    fuse,
    /// The first with the second taken out of it.
    cut,
    /// What both cover.
    common,
};

/// A backend: the set operations over faces. Results are new faces whose
/// edges carry the names of the input edges they came from (a piece of
/// one keeps its key, its `t0`/`t1` the part it covers).
pub const Backend = struct {
    ctx: ?*anyopaque = null,
    run: *const fn (ctx: ?*anyopaque, a: Allocator, op: Op, x: []const Face, y: []const Face) Error![]Face,

    pub fn fuse(b: Backend, a: Allocator, x: []const Face, y: []const Face) Error![]Face {
        return b.run(b.ctx, a, .fuse, x, y);
    }

    pub fn cut(b: Backend, a: Allocator, x: []const Face, y: []const Face) Error![]Face {
        return b.run(b.ctx, a, .cut, x, y);
    }

    pub fn common(b: Backend, a: Allocator, x: []const Face, y: []const Face) Error![]Face {
        return b.run(b.ctx, a, .common, x, y);
    }
};

test {
    _ = curve;
    _ = @import("tests.zig");
}

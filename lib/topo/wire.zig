//! Names, edges and wires: the one path type of the library (the owner,
//! 2026-12-07: Graven's contours and the topology's wires become the same
//! thing). A `Wire` is segments joined end to end, each optionally named
//! by what it was made from; a closed one bounds a region. An `Edge` is a
//! view of one of its segments with its name.

const std = @import("std");
const curve = @import("curve.zig");
const arclength = @import("arclength.zig");

const Allocator = std.mem.Allocator;
const Point = curve.Point;
const Segment = curve.Segment;
const Box = curve.Box;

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

    /// The same part, run the other way.
    pub fn reversed(n: Name) Name {
        return .{ .key = n.key, .t0 = n.t1, .t1 = n.t0 };
    }

    pub fn sameKey(a: Name, b: Name) bool {
        return a.key == b.key;
    }

    pub fn isNone(n: Name) bool {
        return n.key == none.key;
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
    name: Name = .none,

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
        try appendShared(a, out, curve.arc(c, r, from, sweep, &buf), name);
    }

    /// An arc of the ellipse c + u cos t + v sin t, t from `from` through
    /// `sweep`, as `arc`.
    pub fn ellipseArc(a: Allocator, out: *std.ArrayList(Edge), c: Point, u: Point, v: Point, from: f64, sweep: f64, name: Name) Allocator.Error!void {
        var buf: [4]Segment = undefined;
        try appendShared(a, out, curve.ellipseArc(c, u, v, from, sweep, &buf), name);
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
        return .{ .curve = e.curve.reversed(), .name = e.name.reversed() };
    }

    pub fn length(e: Edge) f64 {
        return arclength.segmentLength(e.curve);
    }
};

/// How near two ends must be to join (relative to the wire's size).
pub const join_tol: f64 = 1e-9;

/// Segments joined end to end, each starting where the one before it
/// ends: a 1D path on a 2D plane (the owner, 2026-12-06), open or closed,
/// with no fill and no branches, measured along its length. `names`, when
/// there, names each segment (`Name`); a wire without them has unnamed
/// edges. A closed wire bounds a region: counter-clockwise (y up) it is an
/// outer boundary, clockwise a hole.
pub const Wire = struct {
    segments: []const Segment,
    names: ?[]const Name = null,

    pub const empty: Wire = .{ .segments = &.{} };

    /// A wire of `edges` (copied into segments and names), each starting
    /// where the one before it ends (within `join_tol` of the wire's size).
    pub fn init(a: Allocator, es: []const Edge) (Allocator.Error || error{NotJoined})!Wire {
        const tol = tolFor(es);
        for (es[0..es.len -| 1], es[@min(1, es.len)..]) |e0, e1| {
            if (!near(e0.end(), e1.start(), tol)) return error.NotJoined;
        }
        const segs = try a.alloc(Segment, es.len);
        const names = try a.alloc(Name, es.len);
        for (es, segs, names) |e, *s, *n| {
            s.* = e.curve;
            n.* = e.name;
        }
        return .{ .segments = segs, .names = names };
    }

    /// How many edges (segments) it has.
    pub fn len(w: Wire) usize {
        return w.segments.len;
    }

    /// Segment `i`'s name (`Name.none` on an unnamed wire).
    pub fn name(w: Wire, i: usize) Name {
        const ns = w.names orelse return .none;
        return ns[i];
    }

    /// Edge `i`: its segment with its name.
    pub fn edge(w: Wire, i: usize) Edge {
        return .{ .curve = w.segments[i], .name = w.name(i) };
    }

    /// Its edges, copied.
    pub fn edges(w: Wire, a: Allocator) Allocator.Error![]Edge {
        const out = try a.alloc(Edge, w.segments.len);
        for (out, 0..) |*e, i| e.* = w.edge(i);
        return out;
    }

    pub fn start(w: Wire) Point {
        return w.segments[0].start();
    }

    pub fn end(w: Wire) Point {
        return w.segments[w.segments.len - 1].end();
    }

    /// The sum of its segments' area terms: its signed area (counter-
    /// clockwise positive) when closed. See `enclosedArea` for an open one.
    pub fn signedArea(w: Wire) f64 {
        var s: f64 = 0;
        for (w.segments) |sg| s += sg.areaTerm();
        return s;
    }

    /// The signed area it encloses, an open wire as if closed by a
    /// straight line.
    pub fn enclosedArea(w: Wire) f64 {
        var s = w.signedArea();
        if (w.segments.len > 0 and !w.closed()) {
            const close: Segment = .{ .line = .{ w.end(), w.start() } };
            s += close.areaTerm();
        }
        return s;
    }

    pub fn bounds(w: Wire) Box {
        var b = Box.empty;
        for (w.segments) |s| b = b.join(s.bounds());
        return b;
    }

    /// Whether every segment starts exactly where the one before it ends,
    /// and the last ends exactly on the first's start.
    pub fn isClosed(w: Wire) bool {
        if (w.segments.len == 0) return false;
        for (w.segments[1..], 0..) |s, i| {
            if (!s.start().eql(w.segments[i].end())) return false;
        }
        return w.end().eql(w.start());
    }

    /// Whether its last edge ends where its first starts (within
    /// `join_tol` of its size).
    pub fn closed(w: Wire) bool {
        if (w.segments.len == 0) return false;
        return near(w.end(), w.start(), tolForSegs(w.segments));
    }

    /// Its vertices in order: each edge's start, and for an open wire the
    /// last edge's end too (named by that edge).
    pub fn vertices(w: Wire, a: Allocator) Allocator.Error![]Vertex {
        if (w.segments.len == 0) return &.{};
        const open = !w.closed();
        const out = try a.alloc(Vertex, w.segments.len + @intFromBool(open));
        for (w.segments, 0..) |s, i| out[i] = .{ .at = s.start(), .edge = w.name(i) };
        if (open) out[w.segments.len] = .{ .at = w.end(), .edge = w.name(w.segments.len - 1) };
        return out;
    }

    /// Run the other way: segments reversed, in the opposite order (names
    /// too).
    pub fn reversed(w: Wire, a: Allocator) Allocator.Error!Wire {
        const n = w.segments.len;
        const segs = try a.alloc(Segment, n);
        for (w.segments, 0..) |s, i| segs[n - 1 - i] = s.reversed();
        const names: ?[]Name = if (w.names) |ns| blk: {
            const out = try a.alloc(Name, n);
            for (ns, 0..) |nm, i| out[n - 1 - i] = nm.reversed();
            break :blk out;
        } else null;
        return .{ .segments = segs, .names = names };
    }

    /// Its length along its curves: exact for lines and arcs of circles,
    /// integrated for Béziers and ellipses (`arclength`).
    pub fn length(w: Wire) f64 {
        var l: f64 = 0;
        for (w.segments) |s| l += arclength.segmentLength(s);
        return l;
    }

    /// Measured along its length, for places at lengths along it
    /// (`Measure.at`) and equal parts (`Measure.divide`). Free with
    /// `Measure.deinit`.
    pub fn measure(w: Wire, a: Allocator) Allocator.Error!Measure {
        return .{ .m = try arclength.Measure.init(a, w.segments), .wire = w };
    }

    /// A point of its curve (the middle of its first edge): for
    /// containment between wires that do not cross.
    pub fn inner(w: Wire) Point {
        return w.segments[0].at(0.5);
    }
};

/// A wire measured along its length (`Wire.measure`).
pub const Measure = struct {
    m: arclength.Measure,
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

    fn place(m: Measure, p: arclength.Place) Place {
        return .{ .at = p.at, .dir = p.dir, .edge = p.seg, .name = m.wire.name(p.seg), .t = p.t, .s = p.s };
    }
};

pub fn tolFor(edges: []const Edge) f64 {
    var b = Box.empty;
    for (edges) |e| b = b.addPoint(e.start()).addPoint(e.end());
    return join_tol * @max(1.0, @max(b.width(), b.height()));
}

fn tolForSegs(segs: []const Segment) f64 {
    var b = Box.empty;
    for (segs) |s| b = b.addPoint(s.start()).addPoint(s.end());
    return join_tol * @max(1.0, @max(b.width(), b.height()));
}

pub fn near(p: Point, q: Point, tol: f64) bool {
    return @abs(p.x - q.x) + @abs(p.y - q.y) <= tol;
}

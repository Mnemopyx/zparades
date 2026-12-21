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
//! library), the exact one over this library's own curve booleans in
//! `exact.zig` (2026-12-10; was Graven's `lib/topo_exact`). Units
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

pub const wire = curve.wire;
/// Paths built step by step, keeping how each edge was drawn and the
/// values (constants or expression references) driving it.
pub const builder = @import("builder.zig");
pub const Builder = builder.Builder;
/// Planar operations on the curves (moved from Graven's `lib/geom`,
/// 2026-12-10, the owner: the library holds the exact 2D geometry):
/// overlap removal, triangulation, growing outlines, simplification to a
/// tolerance, bounded-bend routes, polyline paths, strokes as outlines,
/// wraps round points, trimming open paths, tessellations.
pub const fill = @import("fill.zig");
pub const earcut = @import("earcut.zig");
pub const grow = @import("grow.zig");
pub const simplify = @import("simplify.zig");
pub const dubins = @import("dubins.zig");
pub const path = @import("path.zig");
pub const stroke = @import("stroke.zig");
pub const wrap = @import("wrap.zig");
pub const trim = @import("trim.zig");
pub const tessellate = @import("tessellate.zig");
/// The exact backend: `Backend` over `boolean.zig`'s curve booleans
/// (was Graven's `lib/topo_exact`).
pub const exact = @import("exact.zig");
/// Geometry built as a program of operations, run as a whole (the
/// library's builder: lazy typed references, one `try` at the end).
pub const block = @import("block.zig");
pub const Block = block.Block;
/// Typed units (mm and degrees as base), every unit STEP carries.
pub const units = @import("units.zig");
/// Native expressions (no formula strings): a builder of an expression
/// graph over named parameters, evaluated in dependency order.
/// Runtime expressions (zliveval: live values, live evaluation).
pub const zliveval = @import("zliveval");

/// A unit written after a number in an expression (`2in`, `30°`): its
/// symbol and its size in working units (mm, degrees), from gom4z's
/// units; null for one that is no length or angle. Hand it to zliveval's
/// parser (`text.Names.unit`).
pub fn litUnit(sym: []const u8) ?zliveval.LitUnit {
    const gu = units.gu;
    const u = gu.bySymbol(sym) catch return null;
    if (u.implements(.length)) return .{ .symbol = u.symbol(), .base = gu.Quantity.of(1, u).in(gu.mm) catch return null };
    if (u.implements(.angle)) return .{ .symbol = u.symbol(), .base = gu.Quantity.of(1, u).in(gu.deg) catch return null, .angle = true };
    return null;
}
/// Remote calls (MCP, extensions): wrappers generated from `block.api`,
/// handles, domains checked per interface and client.
pub const rpc = @import("rpc.zig");
pub const Name = wire.Name;
pub const Vertex = wire.Vertex;
pub const Edge = wire.Edge;
pub const Wire = wire.Wire;
pub const Measure = wire.Measure;
pub const join_tol = wire.join_tol;
const near = wire.near;

pub const Error = Allocator.Error || error{
    /// An edge does not start where the one before it ends.
    NotJoined,
    /// A face's wire is open.
    NotClosed,
    /// A backend's operation failed (the curves met in a way it cannot
    /// resolve).
    Failed,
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

    /// Its wires as one region (outer first).
    pub fn region(f: Face, a: Allocator) Allocator.Error!geom.Region {
        const cs = try a.alloc(geom.Wire, 1 + f.holes.len);
        cs[0] = f.outer;
        @memcpy(cs[1..], f.holes);
        return .{ .wires = cs };
    }

    /// Every edge, outer wire first.
    pub fn edges(f: Face, a: Allocator) Allocator.Error![]Edge {
        var out: std.ArrayList(Edge) = .empty;
        for (0..f.outer.len()) |i| try out.append(a, f.outer.edge(i));
        for (f.holes) |h| for (0..h.len()) |i| try out.append(a, h.edge(i));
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
        if (r > 0) try es.append(a, Edge.arc(centres[i], r, -pi / 2.0 + pi / 2.0 * @as(f64, @floatFromInt(i)), pi / 2.0, .{ .key = key + 4 + i }));
    }
    const e = es.items;
    for (e[1..], 1..) |*x, k| setEnds(&x.curve, e[k - 1].end(), x.end());
    setEnds(&e[e.len - 1].curve, e[e.len - 1].start(), e[0].start());
    return Wire.init(a, e) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotJoined => unreachable,
    };
}

/// Faces as one region (every wire of every face; filled even-odd
/// while the faces do not overlap).
pub fn regionOf(a: Allocator, faces: []const Face) Allocator.Error!geom.Region {
    var cs: std.ArrayList(geom.Wire) = .empty;
    for (faces) |f| {
        const o = try f.region(a);
        try cs.appendSlice(a, o.wires);
    }
    return .{ .wires = try cs.toOwnedSlice(a) };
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
        if (w.signedArea() > 0 or w.len() == 0) continue;
        const p = w.inner();
        var best: ?usize = null;
        var best_area: f64 = std.math.inf(f64);
        for (outers.items, 0..) |oi, k| {
            const o = wires[oi];
            const ar = o.signedArea();
            if (ar >= best_area) continue;
            if (geom.boolean.contains(.{ .wires = &.{o} }, p)) {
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
        try wires.append(a, Wire.init(a, es) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotJoined => unreachable,
        });
        parts.deinit(a);
    }
    return .{ .wires = try wires.toOwnedSlice(a), .open = open };
}

/// Closed wires that do not cross, filled even-odd (as a sketch's
/// profiles are): a wire inside an even number of others bounds a face, one
/// inside an odd number a hole in the face of the wire just outside it.
/// Wires are turned (copied) so outers run counter-clockwise and holes
/// clockwise; then `facesOf`.
pub fn facesEvenOdd(a: Allocator, wires: []const Wire) Error![]Face {
    const turned = try a.alloc(Wire, wires.len);
    defer a.free(turned);
    for (wires, 0..) |w, i| {
        if (w.len() == 0) {
            turned[i] = w;
            continue;
        }
        const p = w.inner();
        var depth: usize = 0;
        for (wires, 0..) |o, j| {
            if (i != j and geom.boolean.contains(.{ .wires = &.{o} }, p)) depth += 1;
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
        .arc => |*a| a.ends = .{ p0, p1 },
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
    _ = builder;
    _ = fill;
    _ = earcut;
    _ = grow;
    _ = simplify;
    _ = dubins;
    _ = path;
    _ = stroke;
    _ = wrap;
    _ = trim;
    _ = tessellate;
    _ = exact;
    _ = block;
    _ = units;
    _ = rpc;
    _ = @import("tests.zig");
}

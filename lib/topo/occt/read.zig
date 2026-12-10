//! Shapes read back as the library's 2D geometry: the faces of a shape
//! lying in z = 0 as wires of segments (lines, Béziers, exact conics,
//! arcs of circles and ellipses kept whole), each edge traced to the
//! input edge it came from where a history says so; the set operations on
//! 2D faces through OCCT's booleans; a solid's section by a plane.

const std = @import("std");
const topo = @import("graven_topo");
const solid = @import("solid.zig");
const d = solid.d;

const Allocator = std.mem.Allocator;
const Segment = topo.curve.Segment;
const Point = topo.curve.Point;
const Shape = solid.Shape;
const Error = solid.Error || Allocator.Error || error{
    /// A result edge is a curve of a kind 2D faces do not hold.
    UnsupportedCurve,
};

/// Faces as read: every edge, wire by wire, as it runs; the wires of each
/// face, its outer first. Allocated with the allocator given; free with
/// `deinit`.
pub const Faces2d = struct {
    segs: []Segment,
    /// Per segment: the input edge it came from, or -1.
    src: []i64,
    /// The first segment of each wire.
    wire_first: []usize,
    /// The first wire of each face (its outer).
    face_first: []usize,

    pub fn deinit(f: Faces2d, a: Allocator) void {
        a.free(f.segs);
        a.free(f.src);
        a.free(f.wire_first);
        a.free(f.face_first);
    }
};

fn pt(p: d.gp_Pnt) Point {
    return .{ .x = p.coord.x, .y = p.coord.y };
}

fn isKind(h: anytype, name: [*:0]const u8) d.Error!bool {
    const p = h.ptr orelse return false;
    return @as(*const d.Standard_Transient, @ptrCast(p)).isKind(name);
}

/// An edge's curve between its ends as segments, in the direction it runs;
/// false when it is a curve of another kind.
fn edgeSegments(a: Allocator, e: *const d.TopoDS_Edge, out: *std.ArrayList(Segment)) Error!bool {
    var f: f64 = 0;
    var l: f64 = 0;
    var c = try d.BRep_Tool.Curve(e, &f, &l);
    defer c.release();
    if (c.isNull()) return false;
    while (try isKind(c, "Geom_TrimmedCurve")) {
        const basis = try c.down(d.Geom_TrimmedCurve).get().BasisCurve();
        c.release();
        c = basis;
    }
    const rev = try solid.shapeOf(e).Orientation() == .REVERSED;
    const circle = try isKind(c, "Geom_Circle");
    if (circle or try isKind(c, "Geom_Ellipse")) {
        var ra: f64 = undefined;
        var rb: f64 = undefined;
        if (circle) {
            ra = try c.down(d.Geom_Circle).get().Radius();
            rb = ra;
        } else {
            const el = c.down(d.Geom_Ellipse).get();
            ra = try el.MajorRadius();
            rb = try el.MinorRadius();
        }
        const ax = try c.down(d.Geom_Conic).get().Position();
        const xd = ax.vxdir.coord;
        const yd = ax.vydir.coord;
        const pa = pt(try c.get().Value(f));
        const pb = pt(try c.get().Value(l));
        var arc: topo.curve.Arc = .{
            .c = .{ .x = ax.axis.loc.coord.x, .y = ax.axis.loc.coord.y },
            .u = .{ .x = xd.x * ra, .y = xd.y * ra },
            .v = .{ .x = yd.x * rb, .y = yd.y * rb },
            .from = f,
            .sweep = l - f,
            .ends = .{ pa, pb },
        };
        if (rev) {
            arc.from = l;
            arc.sweep = f - l;
            arc.ends = .{ pb, pa };
        }
        try out.append(a, .{ .arc = arc });
        return true;
    }
    const before = out.items.len;
    if (try isKind(c, "Geom_Line")) {
        try out.append(a, .{ .line = .{ pt(try c.get().Value(f)), pt(try c.get().Value(l)) } });
    } else {
        var bs: d.Handle(d.Geom_BSplineCurve) = .{};
        defer bs.release();
        if (try isKind(c, "Geom_BezierCurve")) {
            var copy = try c.get().as(d.Geom_Geometry).Copy();
            defer copy.release();
            const bz = copy.down(d.Geom_BezierCurve);
            try bz.get().Segment(f, l);
            bs = try d.GeomConvert.CurveToBSplineCurve(bz.as(d.Geom_Curve), .TgtThetaOver2);
        } else if (try isKind(c, "Geom_BSplineCurve")) {
            const copy = try c.get().as(d.Geom_Geometry).Copy();
            bs = copy.down(d.Geom_BSplineCurve).*;
            try bs.get().Segment(f, l, 1e-9);
        } else return false;
        var conv: d.GeomConvert_BSplineCurveToBezierCurve = undefined;
        try conv.init(&bs);
        defer conv.deinit();
        const n_arcs = try conv.NbArcs();
        var i: c_int = 1;
        while (i <= n_arcs) : (i += 1) {
            var arc = try conv.Arc(i);
            defer arc.release();
            const bz = arc.get();
            const n = try bz.NbPoles();
            const rational = try bz.IsRational();
            var p: [4]Point = undefined;
            var k: c_int = 1;
            while (k <= n and k <= 4) : (k += 1) p[@intCast(k - 1)] = pt((try bz.Pole(k)).*);
            const sg: Segment = switch (n) {
                2 => .{ .line = .{ p[0], p[1] } },
                3 => if (rational) .{ .conic = .{ .p = .{ p[0], p[1], p[2] }, .w = try bz.Weight(2) / @sqrt(try bz.Weight(1) * try bz.Weight(3)) } } else .{ .quad = .{ p[0], p[1], p[2] } },
                4 => if (rational) {
                    out.shrinkRetainingCapacity(before);
                    return false;
                } else .{ .cubic = .{ p[0], p[1], p[2], p[3] } },
                else => {
                    out.shrinkRetainingCapacity(before);
                    return false;
                },
            };
            try out.append(a, sg);
        }
    }
    if (rev) {
        const mine = out.items[before..];
        std.mem.reverse(Segment, mine);
        for (mine) |*sg| sg.* = reversed(sg.*);
    }
    return true;
}

fn reversed(s: Segment) Segment {
    return switch (s) {
        .line => |p| .{ .line = .{ p[1], p[0] } },
        .quad => |p| .{ .quad = .{ p[2], p[1], p[0] } },
        .cubic => |p| .{ .cubic = .{ p[3], p[2], p[1], p[0] } },
        .conic => |k| .{ .conic = .{ .p = .{ k.p[2], k.p[1], k.p[0] }, .w = k.w } },
        .arc => |ar| .{ .arc = .{ .c = ar.c, .u = ar.u, .v = ar.v, .from = ar.from + ar.sweep, .sweep = -ar.sweep, .ends = .{ ar.ends[1], ar.ends[0] } } },
    };
}

/// An edge as segments, any curve: those `edgeSegments` does not take (a
/// B-spline of high degree, an offset curve) approximated by cubics first,
/// within 1e-4 mm.
fn edgeSegmentsAny(a: Allocator, e: *const d.TopoDS_Edge, out: *std.ArrayList(Segment)) Error!bool {
    if (try edgeSegments(a, e, out)) return true;
    var f: f64 = 0;
    var l: f64 = 0;
    var c = try d.BRep_Tool.Curve(e, &f, &l);
    defer c.release();
    if (c.isNull()) return false;
    var tc = try d.Geom_TrimmedCurve.new(&c, f, l, true, true);
    defer tc.release();
    var ap: d.GeomConvert_ApproxCurve = undefined;
    try ap.init(tc.as(d.Geom_Curve), 1e-4, .C1, 200, 3);
    defer ap.deinit();
    if (!try ap.HasResult()) return false;
    var bs = try ap.Curve();
    defer bs.release();
    var me: d.BRepBuilderAPI_MakeEdge = undefined;
    try me.initCurve(bs.as(d.Geom_Curve));
    defer me.deinit();
    var ae = (try me.Edge()).clone();
    defer ae.deinit();
    try ae.as(d.TopoDS_Shape).setOrientation(try solid.shapeOf(e).Orientation());
    return edgeSegments(a, &ae, out);
}

/// A shape's faces (in the z = 0 plane): outer wire first, then holes, each
/// edge's source from `src` (by `srcs`' map index) or -1.
pub fn facesOf(a: Allocator, shape: *const d.TopoDS_Shape, map: ?*const solid.ShapeMap, srcs: []const i64) Error!Faces2d {
    var segs: std.ArrayList(Segment) = .empty;
    errdefer segs.deinit(a);
    var src: std.ArrayList(i64) = .empty;
    errdefer src.deinit(a);
    var wire_first: std.ArrayList(usize) = .empty;
    errdefer wire_first.deinit(a);
    var face_first: std.ArrayList(usize) = .empty;
    errdefer face_first.deinit(a);

    var fx: solid.Explorer = undefined;
    try fx.init(shape, .FACE);
    defer fx.deinit();
    var st = false;
    while (try fx.next(&st)) |fs| {
        const face = solid.asFace(fs);
        try face_first.append(a, wire_first.items.len);
        var outer = try d.BRepTools.OuterWire(face);
        defer outer.deinit();
        var wires: std.ArrayList(d.TopoDS_Wire) = .empty;
        defer {
            for (wires.items) |*w| w.deinit();
            wires.deinit(a);
        }
        try wires.append(a, outer.clone());
        var wx: solid.Explorer = undefined;
        try wx.init(fs, .WIRE);
        defer wx.deinit();
        var st2 = false;
        while (try wx.next(&st2)) |w| if (!try w.IsSame(solid.shapeOf(&outer))) try wires.append(a, solid.asWire(w).clone());
        for (wires.items) |*w| {
            try wire_first.append(a, segs.items.len);
            var ex: d.BRepTools_WireExplorer = undefined;
            try ex.init(w, face);
            defer ex.deinit();
            while (try ex.More()) : (try ex.Next()) {
                const e = try ex.Current();
                if (try d.BRep_Tool.Degenerated(e)) continue;
                const before = segs.items.len;
                if (!try edgeSegmentsAny(a, e, &segs)) return error.UnsupportedCurve;
                var s: i64 = -1;
                if (map) |m| {
                    const k = try m.index(solid.shapeOf(e));
                    if (k > 0 and k <= srcs.len) s = srcs[k - 1];
                }
                for (before..segs.items.len) |_| try src.append(a, s);
            }
        }
    }
    return .{
        .segs = try segs.toOwnedSlice(a),
        .src = try src.toOwnedSlice(a),
        .wire_first = try wire_first.toOwnedSlice(a),
        .face_first = try face_first.toOwnedSlice(a),
    };
}

pub const Op = enum { fuse, cut, common };

/// x fused with y, x with y cut out of it, or what they share: 2D faces on
/// z = 0 (each its wires as `solid.faceAsGiven` takes them: outer
/// counter-clockwise, holes clockwise). Coplanar faces are merged after
/// (edges kept), the history of both steps merged so that each result
/// edge is traced to the input edge it is a piece of: input edges are
/// counted through x then y, face by face, wire by wire, segment by
/// segment.
pub fn boolean(a: Allocator, op: Op, x: []const []const []const Segment, y: []const []const []const Segment) Error!Faces2d {
    var inputs: std.ArrayList(d.TopoDS_Edge) = .empty;
    defer {
        for (inputs.items) |*e| e.deinit();
        inputs.deinit(a);
    }
    var cx: solid.Compound = undefined;
    try cx.init();
    var sx = blk: {
        errdefer cx.deinit();
        for (x) |f| {
            var face = try solid.faceAsGiven(.{}, f, &inputs, a);
            defer face.deinit();
            try cx.add(solid.shapeOf(&face));
        }
        break :blk cx.finish();
    };
    defer sx.deinit();
    var cy: solid.Compound = undefined;
    try cy.init();
    var sy = blk: {
        errdefer cy.deinit();
        for (y) |f| {
            var face = try solid.faceAsGiven(.{}, f, &inputs, a);
            defer face.deinit();
            try cy.add(solid.shapeOf(&face));
        }
        break :blk cy.finish();
    };
    defer sy.deinit();

    var pr: solid.Progress = undefined;
    try pr.init();
    defer pr.deinit();
    var hist: d.Handle(d.BRepTools_History) = .{};
    defer hist.release();
    var made: Shape = undefined;
    switch (op) {
        .fuse => {
            var alg: d.BRepAlgoAPI_Fuse = undefined;
            try alg.initPair(&sx.s, &sy.s, &pr.r);
            defer alg.deinit();
            made = try solid.madeBy(&alg, "2D fuse");
            hist = try alg.as(d.BRepAlgoAPI_BuilderAlgo).History();
        },
        .cut => {
            var alg: d.BRepAlgoAPI_Cut = undefined;
            try alg.init(&sx.s, &sy.s, &pr.r);
            defer alg.deinit();
            made = try solid.madeBy(&alg, "2D cut");
            hist = try alg.as(d.BRepAlgoAPI_BuilderAlgo).History();
        },
        .common => {
            var alg: d.BRepAlgoAPI_Common = undefined;
            try alg.init(&sx.s, &sy.s, &pr.r);
            defer alg.deinit();
            made = try solid.madeBy(&alg, "2D common");
            hist = try alg.as(d.BRepAlgoAPI_BuilderAlgo).History();
        },
    }
    defer made.deinit();
    // Faces split by the operation merged again; edges left as they are.
    var u: d.ShapeUpgrade_UnifySameDomain = undefined;
    try u.init(&made.s, false, true, false);
    defer u.deinit();
    try u.Build();
    const shape = try u.Shape();
    if (hist.isNull()) return error.NotDone;
    try hist.get().Merge(try u.History());

    // Each result edge's source: an input edge it was modified from, or the
    // input edge itself where it came through untouched.
    var map: solid.ShapeMap = undefined;
    try map.init();
    defer map.deinit();
    var srcs: std.ArrayList(i64) = .empty;
    defer srcs.deinit(a);
    const Bind = struct {
        map: *solid.ShapeMap,
        srcs: *std.ArrayList(i64),
        a: Allocator,
        i: i64,
        fn bind(b: *const @This(), s: *const d.TopoDS_Shape) Error!void {
            const k = try b.map.add(s);
            while (b.srcs.items.len < k) try b.srcs.append(b.a, -1);
            b.srcs.items[k - 1] = b.i;
        }
    };
    for (inputs.items, 0..) |*e, i| {
        const es = solid.shapeOf(e);
        if (try hist.get().IsRemoved(es)) continue;
        const b: Bind = .{ .map = &map, .srcs = &srcs, .a = a, .i = @intCast(i) };
        const mods = try hist.get().Modified(es);
        if (mods.asConst(d.NCollection_BaseList).Extent() == 0) {
            try b.bind(es);
            continue;
        }
        try solid.eachInList(mods, &b, Bind.bind);
    }
    return facesOf(a, shape, &map, srcs.items);
}

/// The exact section of a solid by a plane: the faces where the plane cuts
/// it, in the plane's own (u, v). Lines, circles and ellipses come through
/// whole; other curves (a fillet's) as Béziers within 1e-4 mm. No faces
/// when the plane misses it.
pub fn section(a: Allocator, s: *const Shape, plane: solid.Plane) Error!Faces2d {
    const bb = (try s.box()) orelse return error.Degenerate;
    const r = solid.norm3(.{ bb[3] - bb[0], bb[4] - bb[1], bb[5] - bb[2] }) + 1;
    // A face on the plane wider than the solid, centred on the solid's
    // middle seen on it (the plane's own origin may lie far off), its
    // common with the solid.
    const f = plane.frame(0);
    const mid = [3]f64{ (bb[0] + bb[3]) / 2, (bb[1] + bb[4]) / 2, (bb[2] + bb[5]) / 2 };
    const rel = solid.add3(mid, solid.scale3(f.o, -1));
    const cu = solid.dot3(rel, f.x);
    const cv = solid.dot3(rel, f.y);
    const P = struct {
        fn p(x: f64, y: f64) Point {
            return .{ .x = x, .y = y };
        }
    };
    const rect = [_]Segment{
        .{ .line = .{ P.p(cu - 2 * r, cv - 2 * r), P.p(cu + 2 * r, cv - 2 * r) } },
        .{ .line = .{ P.p(cu + 2 * r, cv - 2 * r), P.p(cu + 2 * r, cv + 2 * r) } },
        .{ .line = .{ P.p(cu + 2 * r, cv + 2 * r), P.p(cu - 2 * r, cv + 2 * r) } },
        .{ .line = .{ P.p(cu - 2 * r, cv + 2 * r), P.p(cu - 2 * r, cv - 2 * r) } },
    };
    var big = try solid.faceAsGiven(f, &.{&rect}, null, undefined);
    defer big.deinit();
    var bigs: Shape = .{ .s = solid.shapeOf(&big).clone() };
    defer bigs.deinit();
    var cut = try solid.common(s, &bigs);
    defer cut.deinit();
    var merged = try solid.unify(&cut, true, true);
    defer merged.deinit();
    // Into the plane's own coordinates: z = 0.
    var t = d.gp_Trsf.init();
    try t.SetTransformation(&try plane.ax3());
    var local = try solid.transform(&merged, &t);
    defer local.deinit();
    return facesOf(a, &local.s, null, &.{});
}

// ---------------------------------------------------------------- topology faces

const Face = topo.Face;
const Edge = topo.Edge;
const Wire = topo.Wire;

/// A face's wires as segment runs: outer first, then holes.
pub fn runs(a: Allocator, f: Face) Allocator.Error![]const []const Segment {
    const out = try a.alloc([]const Segment, 1 + f.holes.len);
    out[0] = f.outer.segments;
    for (f.holes, out[1..]) |h, *o| o.* = h.segments;
    return out;
}

/// Faces as runs (`runs`), and every input edge in their order if wanted.
pub fn runsOf(a: Allocator, faces: []const Face, edges: ?*std.ArrayList(Edge)) Allocator.Error![]const []const []const Segment {
    const out = try a.alloc([]const []const Segment, faces.len);
    for (faces, out) |f, *o| {
        o.* = try runs(a, f);
        if (edges) |es| for ([_][]const Wire{ &.{f.outer}, f.holes }) |ws| for (ws) |w| {
            for (0..w.len()) |k| try es.append(a, w.edge(k));
        };
    }
    return out;
}

/// Faces read as topology faces, each edge named after the input edge it
/// came from (`inputs`, by `r.src`), else unnamed.
pub fn topoFaces(a: Allocator, r: Faces2d, inputs: []const Edge) (Allocator.Error || error{Failed})![]Face {
    const wires = try a.alloc(Wire, r.wire_first.len);
    for (wires, 0..) |*w, wi| {
        const lo = r.wire_first[wi];
        const hi = if (wi + 1 < r.wire_first.len) r.wire_first[wi + 1] else r.segs.len;
        const es = try a.alloc(Edge, hi - lo);
        for (es, r.segs[lo..hi], r.src[lo..hi]) |*e, s, src| {
            e.* = .{ .curve = s, .name = if (src < 0 or src >= inputs.len) topo.Name.none else named(inputs[@intCast(src)], s) };
        }
        // Joined exactly (OCCT's ends agree within its tolerance).
        for (es[1..], 1..) |*e, k| topo.setEnds(&e.curve, es[k - 1].end(), e.end());
        if (es.len > 0) topo.setEnds(&es[es.len - 1].curve, es[es.len - 1].start(), es[0].start());
        w.* = Wire.init(a, es) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotJoined => return error.Failed,
        };
    }
    const out = try a.alloc(Face, r.face_first.len);
    for (out, 0..) |*f, fi| {
        const lo = r.face_first[fi];
        const hi = if (fi + 1 < r.face_first.len) r.face_first[fi + 1] else wires.len;
        f.* = Face.init(a, wires[lo], wires[lo + 1 .. hi]) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.Failed,
        };
    }
    return out;
}

/// A piece's name: its source's key, the part of the source between the
/// piece's ends (their parameters on the source's curve).
fn named(src: Edge, piece: Segment) topo.Name {
    if (src.curve == .arc and piece == .arc and src.curve.arc.sweep != 0) {
        // A piece of an arc: where it starts on it, and its share of the
        // sweep (OCCT's angles run the same way as the source's, offset);
        // round a full circle the start is ambiguous, so the share decides.
        const sa = src.curve.arc;
        var t0 = sa.paramOf(piece.start());
        var t1 = t0 + piece.arc.sweep / sa.sweep;
        if (t1 < -1e-9) {
            t0 += 1;
            t1 += 1;
        } else if (t1 > 1 + 1e-9) {
            t0 -= 1;
            t1 -= 1;
        }
        return src.name.sub(t0, t1);
    }
    return src.name.sub(topo.paramOf(src.curve, piece.start()), topo.paramOf(src.curve, piece.end()));
}

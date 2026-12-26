//! Solids from 2D geometry through the generated direct bindings to OCCT 8
//! (direct.zig): no C shim in between. Curves are the library's own
//! (`zparades` segments: lines, quadratic and cubic Béziers, exact conics,
//! arcs of ellipses kept whole), placed in a plane in 3D, made into wires and
//! faces, and from faces: extrusions, cuts (pockets) and sweeps.
//!
//! A module that imports this one must link OCCT (`linkOcct` in build.zig,
//! which also compiles direct.cpp).

const std = @import("std");
const topo = @import("zparades");
pub const d = @import("direct.zig");

const geom = topo.curve;
const Segment = geom.Segment;
const Point = geom.Point;

pub const Error = d.Error || error{
    /// An OCCT builder said it was not done (what failed: `why`).
    NotDone,
    /// A curve of zero length or a zero sweep.
    Degenerate,
    /// A face's boundary does not close.
    NotClosed,
};

/// What failed last on this thread: an OCCT exception's message, or which
/// builder was not done.
pub threadlocal var why: []const u8 = "";

fn notDone(what: []const u8) Error {
    why = what;
    return error.NotDone;
}

/// The message of an OCCT exception just caught.
pub fn exceptionMessage() []const u8 {
    return d.rt.message();
}

/// What a failure just returned means, if there is more to say than its
/// name: which builder was not done, or an OCCT exception's message (the
/// library's own checks and allocation failures: nothing).
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.NotDone => why,
        error.Degenerate, error.NotClosed, error.OutOfMemory, error.NoEdgesInBox, error.Unsupported, error.UnsupportedCurve, error.BadFile => "",
        else => exceptionMessage(),
    };
}

/// A solid (or any shape) OCCT made; `deinit` when done.
pub const Shape = struct {
    s: d.TopoDS_Shape,

    pub fn deinit(sh: *Shape) void {
        sh.s.deinit();
    }

    pub fn clone(sh: *const Shape) Shape {
        return .{ .s = sh.s.clone() };
    }

    /// Whether OCCT's checker finds it valid.
    pub fn valid(sh: *const Shape) Error!bool {
        var an: d.BRepCheck_Analyzer = undefined;
        try an.init(&sh.s, true, false, false);
        defer an.deinit();
        return an.IsValid();
    }

    /// Whether it holds a solid.
    pub fn hasSolid(sh: *const Shape) Error!bool {
        if (try sh.s.IsNull()) return false;
        var x: Explorer = undefined;
        try x.init(&sh.s, .SOLID);
        defer x.deinit();
        var started = false;
        return (try x.next(&started)) != null;
    }

    /// Its bounding box: x0, y0, z0, x1, y1, z1 (null when empty).
    pub fn box(sh: *const Shape) Error!?[6]f64 {
        var bb = d.Bnd_Box.init();
        try d.BRepBndLib.Add(&sh.s, &bb, true);
        if (bb.IsVoid()) return null;
        var r: [6]f64 = undefined;
        try bb.Get(&r[0], &r[1], &r[2], &r[3], &r[4], &r[5]);
        return r;
    }

    /// Its volume (OCCT's mass properties, unit density).
    pub fn volume(sh: *const Shape) Error!f64 {
        var props: d.GProp_GProps = undefined;
        try props.init();
        defer props.deinit();
        try d.BRepGProp.VolumeProperties(&sh.s, &props, false, false, false);
        return props.Mass();
    }
};

/// A plane in 3D that 2D points are placed in: o + x·xdir + y·ydir.
pub const Frame = struct {
    o: [3]f64 = .{ 0, 0, 0 },
    x: [3]f64 = .{ 1, 0, 0 },
    y: [3]f64 = .{ 0, 1, 0 },

    /// The plane z = h.
    pub fn atZ(h: f64) Frame {
        return .{ .o = .{ 0, 0, h } };
    }

    pub fn at(f: Frame, p: Point) d.gp_Pnt {
        return pnt(f.o[0] + p.x * f.x[0] + p.y * f.y[0], f.o[1] + p.x * f.x[1] + p.y * f.y[1], f.o[2] + p.x * f.x[2] + p.y * f.y[2]);
    }

    fn dir(f: Frame, v: Point) [3]f64 {
        return .{ v.x * f.x[0] + v.y * f.y[0], v.x * f.x[1] + v.y * f.y[1], v.x * f.x[2] + v.y * f.y[2] };
    }

    fn normal(f: Frame) [3]f64 {
        return .{ f.x[1] * f.y[2] - f.x[2] * f.y[1], f.x[2] * f.y[0] - f.x[0] * f.y[2], f.x[0] * f.y[1] - f.x[1] * f.y[0] };
    }
};

fn pnt(x: f64, y: f64, z: f64) d.gp_Pnt {
    return .{ .coord = .{ .x = x, .y = y, .z = z } };
}

fn gpDir(v: [3]f64) Error!d.gp_Dir {
    return d.gp_Dir.init(v[0], v[1], v[2]);
}

/// OCCT makes what it shares between documents and STEP files (its
/// application, controllers, static parameters) without a lock of its own:
/// held for those moments, never for the work.
pub const setup = struct {
    var mutex: std.atomic.Mutex = .unlocked;

    pub fn lock() void {
        while (!mutex.tryLock()) std.Thread.yield() catch {};
    }
    pub fn unlock() void {
        mutex.unlock();
    }
};

/// A progress range for OCCT calls that take one (none is reported).
pub const Progress = struct {
    r: d.Message_ProgressRange,
    pub fn init(p: *Progress) Error!void {
        try p.r.init();
    }
    pub fn deinit(p: *Progress) void {
        p.r.deinit();
    }
};

/// Faces named by the operation that made them, carried through every
/// builder below while set (`names.zig`; the blocks' engine sets it).
pub const names = @import("names.zig");
pub threadlocal var tracker: ?*names.Tracker = null;

/// What the next extrusion or sweep (`prism`, `revolve`) names: its base
/// face's edges drawn from these runs in this frame, its caps or not.
const Pending = struct { f: Frame, runs: []const []const Segment, bottom: bool, top: bool };
threadlocal var pending: ?Pending = null;

/// The shape a builder made, copied out (the builder can then go); the
/// tracker's names moved through it.
pub fn madeBy(builder: anytype, what: []const u8) Error!Shape {
    if (!try builder.as(d.BRepBuilderAPI_Command).IsDone()) return notDone(what);
    const out: Shape = .{ .s = (try builder.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
    if (tracker) |t| t.step(builder.as(d.BRepBuilderAPI_MakeShape));
    return out;
}

/// A shape known to be an edge, face or wire seen as one (TopoDS::Edge and
/// the rest: the same object, the type checked by OCCT's callers).
pub fn asEdge(s: *const d.TopoDS_Shape) *const d.TopoDS_Edge {
    return @ptrCast(s);
}
pub fn asFace(s: *const d.TopoDS_Shape) *const d.TopoDS_Face {
    return @ptrCast(s);
}
pub fn asWire(s: *const d.TopoDS_Shape) *const d.TopoDS_Wire {
    return @ptrCast(s);
}
pub fn shapeOf(x: anytype) *const d.TopoDS_Shape {
    return @ptrCast(x);
}

/// TopExp_Explorer over the sub-shapes of one kind.
pub const Explorer = struct {
    e: d.TopExp_Explorer,

    pub fn init(x: *Explorer, of: *const d.TopoDS_Shape, kind: d.TopAbs_ShapeEnum) Error!void {
        try x.e.init(of, kind, .SHAPE);
    }
    pub fn deinit(x: *Explorer) void {
        x.e.deinit();
    }
    /// The next sub-shape, or null at the end.
    pub fn next(x: *Explorer, started: *bool) Error!?*const d.TopoDS_Shape {
        if (started.*) try x.e.Next() else started.* = true;
        if (!x.e.More()) return null;
        return x.e.Current();
    }
};

/// A shape's sub-shapes of one kind, numbered from 1 as OCCT maps them
/// (TopExp::MapShapes: each once, whatever its orientation).
pub const ShapeMap = struct {
    m: d.IndexedMapOfShape,

    pub fn init(x: *ShapeMap) Error!void {
        try x.m.init();
    }
    pub fn of(x: *ShapeMap, s: *const d.TopoDS_Shape, kind: d.TopAbs_ShapeEnum) Error!void {
        try x.m.init();
        try d.TopExp.MapShapes(s, kind, &x.m);
    }
    pub fn deinit(x: *ShapeMap) void {
        x.m.deinit();
    }
    pub fn count(x: *const ShapeMap) usize {
        return @intCast(x.m.asConst(d.NCollection_BaseMap).Extent());
    }
    /// The k-th (from 1).
    pub fn get(x: *const ShapeMap, k: usize) Error!*const d.TopoDS_Shape {
        return x.m.FindKey(@intCast(k));
    }
    /// Its number (from 1), or 0 when not there.
    pub fn index(x: *const ShapeMap, s: *const d.TopoDS_Shape) Error!usize {
        return @intCast(try x.m.FindIndex(s));
    }
    /// Its number (from 1), added if new.
    pub fn add(x: *ShapeMap, s: *const d.TopoDS_Shape) Error!usize {
        return @intCast(try x.m.Add(s));
    }
};

/// An OCCT list of shapes, built from Zig.
pub const ShapeList = struct {
    l: d.ListOfShape,

    pub fn init(x: *ShapeList) Error!void {
        try x.l.init();
    }
    pub fn deinit(x: *ShapeList) void {
        x.l.deinit();
    }
    pub fn append(x: *ShapeList, s: *const d.TopoDS_Shape) Error!void {
        _ = try x.l.Append(s);
    }
};

/// Every shape in an OCCT list, in order.
pub fn eachInList(l: *const d.ListOfShape, ctx: anytype, f: anytype) !void {
    var it: d.ListOfShapeIterator = undefined;
    it.init(l.asConst(d.NCollection_BaseList));
    defer it.deinit();
    while (it.More()) : (it.Next()) try f(ctx, it.Value());
}

/// A compound builder.
pub const Compound = struct {
    c: d.TopoDS_Compound,
    b: d.BRep_Builder,
    /// `finish` has handed the compound on (`deinit` then does nothing).
    done: bool = false,

    pub fn init(x: *Compound) Error!void {
        x.done = false;
        try x.b.init();
        x.c = std.mem.zeroes(d.TopoDS_Compound);
        try x.b.as(d.TopoDS_Builder).MakeCompound(&x.c);
    }
    pub fn add(x: *Compound, s: *const d.TopoDS_Shape) Error!void {
        try x.b.as(d.TopoDS_Builder).Add(x.c.as(d.TopoDS_Shape), s);
    }
    /// The compound made; the builder is done with.
    pub fn finish(x: *Compound) Shape {
        x.b.deinit();
        x.done = true;
        return .{ .s = @as(*d.TopoDS_Shape, @ptrCast(&x.c)).* };
    }
    pub fn deinit(x: *Compound) void {
        if (x.done) return;
        x.done = true;
        x.b.deinit();
        x.c.deinit();
    }
};

/// An edge for one segment, in `f`.
fn edge(f: Frame, s: Segment, mw: *d.BRepBuilderAPI_MakeWire) Error!void {
    var me: d.BRepBuilderAPI_MakeEdge = undefined;
    switch (s) {
        .line => |p| {
            if (p[0].x == p[1].x and p[0].y == p[1].y) return error.Degenerate;
            const a = f.at(p[0]);
            const b = f.at(p[1]);
            try me.init(&a, &b);
        },
        .quad, .cubic, .conic => {
            var buf: [4]Point = undefined;
            const pts: []const Point = switch (s) {
                .quad => |p| blk: {
                    @memcpy(buf[0..3], &p);
                    break :blk buf[0..3];
                },
                .cubic => |p| blk: {
                    @memcpy(buf[0..4], &p);
                    break :blk buf[0..4];
                },
                .conic => |k| blk: {
                    @memcpy(buf[0..3], &k.p);
                    break :blk buf[0..3];
                },
                else => unreachable,
            };
            var degenerate = true;
            for (pts[1..]) |p| if (p.x != pts[0].x or p.y != pts[0].y) {
                degenerate = false;
            };
            if (degenerate) return error.Degenerate;
            var poles: d.Array1OfPnt = undefined;
            try poles.init(1, @intCast(pts.len));
            defer poles.deinit();
            for (pts, 1..) |p, k| {
                const g = f.at(p);
                try poles.SetValue(@intCast(k), &g);
            }
            var curve = if (s == .conic) blk: {
                var weights: d.Array1OfReal = undefined;
                try weights.init(1, 3);
                defer weights.deinit();
                const one: f64 = 1;
                try weights.SetValue(1, &one);
                try weights.SetValue(2, &s.conic.w);
                try weights.SetValue(3, &one);
                break :blk try d.Geom_BezierCurve.newRational(&poles, &weights);
            } else try d.Geom_BezierCurve.new(&poles);
            defer curve.release();
            try me.initCurve(curve.as(d.Geom_Curve));
        },
        .arc => |a| {
            var h = try arcCurve(f, a);
            defer h.curve.release();
            try me.initCurveRange(&h.curve, h.t0, h.t1);
        },
    }
    defer me.deinit();
    if (!try me.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("edge");
    try mw.Add(try me.Edge());
    if (!try mw.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("the edges do not join");
}

const ArcCurve = struct { curve: d.Handle(d.Geom_Curve), t0: f64, t1: f64 };

/// An arc of an ellipse (c + u cos t + v sin t) as OCCT's circle or ellipse
/// on its principal axes, run the way the arc runs, and the parameters of
/// its ends.
fn arcCurve(f: Frame, a0: geom.Arc) Error!ArcCurve {
    var a = a0;
    // A negative sweep: the same points in the same order as
    // c + u cos t + (-v) sin t from -from by -sweep.
    if (a.sweep < 0) {
        a.v = .{ .x = -a.v.x, .y = -a.v.y };
        a.from = -a.from;
        a.sweep = -a.sweep;
    }
    if (!(a.sweep > 0)) return error.Degenerate;
    const ux = a.u.x;
    const uy = a.u.y;
    const vx = a.v.x;
    const vy = a.v.y;
    const cross = ux * vy - uy * vx;
    if (@abs(cross) < 1e-300) return error.Degenerate;
    // Principal axes: c + A cos(t - t0) + B sin(t - t0).
    const uu = ux * ux + uy * uy;
    const vv = vx * vx + vy * vy;
    const uv = ux * vx + uy * vy;
    var t0 = 0.5 * std.math.atan2(2 * uv, uu - vv);
    var ax = ux * @cos(t0) + vx * @sin(t0);
    var ay = uy * @cos(t0) + vy * @sin(t0);
    var bx = -ux * @sin(t0) + vx * @cos(t0);
    var by = -uy * @sin(t0) + vy * @cos(t0);
    var la = std.math.hypot(ax, ay);
    var lb = std.math.hypot(bx, by);
    if (lb > la) {
        t0 += std.math.pi / 2.0;
        const nax = bx;
        const nay = by;
        bx = -ax;
        by = -ay;
        ax = nax;
        ay = nay;
        std.mem.swap(f64, &la, &lb);
    }
    // The curve's own normal: the frame's, or against it when v turns
    // clockwise from u.
    var n = f.normal();
    if (cross < 0) n = .{ -n[0], -n[1], -n[2] };
    const centre = f.at(a.c);
    const nd = try gpDir(n);
    const xd = try gpDir(f.dir(.{ .x = ax, .y = ay }));
    const axes = try d.gp_Ax2.init(&centre, &nd, &xd);
    var curve: d.Handle(d.Geom_Curve) = if (@abs(la - lb) <= 1e-12 * @max(1.0, la)) blk: {
        var c = try d.Geom_Circle.new(&axes, la);
        defer c.release();
        break :blk c.as(d.Geom_Curve).clone();
    } else blk: {
        var e = try d.Geom_Ellipse.new(&axes, la, lb);
        defer e.release();
        break :blk e.as(d.Geom_Curve).clone();
    };
    errdefer curve.release();
    // Within the curve's period, the start first.
    var s = a.from - t0;
    const tau = 2 * std.math.pi;
    s -= @floor(s / tau) * tau;
    return .{ .curve = curve, .t0 = s, .t1 = s + a.sweep };
}

/// A wire of `segs` placed in `f` (closed unless `open_ok`).
pub fn wire(f: Frame, segs: []const Segment, open_ok: bool) Error!d.TopoDS_Wire {
    return wireEdges(f, segs, open_ok, null, undefined);
}

/// `wire`, each edge as the wire holds it appended to `edges` (if given).
pub fn wireEdges(f: Frame, segs: []const Segment, open_ok: bool, edges_out: ?*std.ArrayList(d.TopoDS_Edge), a: std.mem.Allocator) Error!d.TopoDS_Wire {
    var mw: d.BRepBuilderAPI_MakeWire = undefined;
    try mw.init();
    defer mw.deinit();
    for (segs) |s| {
        try edge(f, s, &mw);
        if (edges_out) |eo| eo.append(a, (try mw.Edge()).clone()) catch return error.OutOfMemory;
    }
    const w = try mw.Wire();
    if (!open_ok and !try w.asConst(d.TopoDS_Shape).isClosed()) return error.NotClosed;
    return w.clone();
}

/// The planar face in `f` that `wires[0]` bounds, the rest its holes (their
/// directions are fixed from containment).
pub fn face(f: Frame, wires: []const []const Segment) Error!d.TopoDS_Face {
    if (wires.len == 0) return error.Degenerate;
    var outer = try wire(f, wires[0], false);
    defer outer.deinit();
    const o = f.at(.{ .x = 0, .y = 0 });
    const nd = try gpDir(f.normal());
    const pln = try d.gp_Pln.init(&o, &nd);
    var mf: d.BRepBuilderAPI_MakeFace = undefined;
    try mf.init(&pln, &outer, true);
    defer mf.deinit();
    for (wires[1..]) |h| {
        var hole = try wire(f, h, false);
        defer hole.deinit();
        try mf.Add(&hole);
    }
    if (!try mf.asConst(d.BRepBuilderAPI_Command).IsDone()) return notDone("face");
    var fix: d.ShapeFix_Face = undefined;
    try fix.init(try mf.Face());
    defer fix.deinit();
    _ = try fix.FixOrientation();
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    _ = try fix.Perform(&pr.r);
    return fix.Face();
}

/// The face `wires` bound (outer first, then holes) swept up from z0 to z1.
pub fn extrude(wires: []const []const Segment, z0: f64, z1: f64) Error!Shape {
    if (!(z1 > z0)) return error.Degenerate;
    var base = try face(Frame.atZ(z0), wires);
    defer base.deinit();
    const v: d.gp_Vec = .{ .coord = .{ .x = 0, .y = 0, .z = z1 - z0 } };
    var mk: d.BRepPrimAPI_MakePrism = undefined;
    try mk.init(base.asConst(d.TopoDS_Shape), &v, false, true);
    defer mk.deinit();
    if (!try mk.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("extrusion");
    if (tracker) |t| t.made(mk.as(d.BRepPrimAPI_MakeSweep), base.asConst(d.TopoDS_Shape), Frame.atZ(z0), wires, true, true);
    return .{ .s = (try mk.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
}

/// One face swept from z0 up to z1, its wires already sorted: `wires[0]`
/// its outer boundary counter-clockwise, the rest its holes clockwise, none
/// crossing (no containment tests or repairs: the fast path, for faces from
/// exact 2D booleans).
pub fn extrudeFace(wires: []const []const Segment, z0: f64, z1: f64) Error!Shape {
    if (!(z1 > z0) or wires.len == 0) return error.Degenerate;
    const f = Frame.atZ(z0);
    var outer = try wire(f, wires[0], false);
    defer outer.deinit();
    const o = f.at(.{ .x = 0, .y = 0 });
    const up = try gpDir(.{ 0, 0, 1 });
    const pln = try d.gp_Pln.init(&o, &up);
    var mf: d.BRepBuilderAPI_MakeFace = undefined;
    try mf.init(&pln, &outer, true);
    defer mf.deinit();
    for (wires[1..]) |h| {
        var hole = try wire(f, h, false);
        defer hole.deinit();
        try mf.Add(&hole);
    }
    if (!try mf.asConst(d.BRepBuilderAPI_Command).IsDone()) return notDone("face");
    const v: d.gp_Vec = .{ .coord = .{ .x = 0, .y = 0, .z = z1 - z0 } };
    var mk: d.BRepPrimAPI_MakePrism = undefined;
    const base = (try mf.Face()).asConst(d.TopoDS_Shape);
    try mk.init(base, &v, false, true);
    defer mk.deinit();
    if (!try mk.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("extrusion");
    if (tracker) |t| t.made(mk.as(d.BRepPrimAPI_MakeSweep), base, f, wires, true, true);
    return .{ .s = (try mk.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
}

/// a with b cut out of it.
pub fn cut(a: *const Shape, b: *const Shape) Error!Shape {
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    var op: d.BRepAlgoAPI_Cut = undefined;
    try op.init(&a.s, &b.s, &pr.r);
    defer op.deinit();
    return madeBy(&op, "cut");
}

/// The overlap of a and b.
pub fn common(a: *const Shape, b: *const Shape) Error!Shape {
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    var op: d.BRepAlgoAPI_Common = undefined;
    try op.init(&a.s, &b.s, &pr.r);
    defer op.deinit();
    return madeBy(&op, "common");
}

/// a and b joined.
pub fn fuse(a: *const Shape, b: *const Shape) Error!Shape {
    return fuseAll(&.{ a, b });
}

/// All of them joined into one (they may overlap): one general fuse, the
/// first as its argument, the rest as tools.
pub fn fuseAll(shapes: []const *const Shape) Error!Shape {
    if (shapes.len == 0) return error.Degenerate;
    if (shapes.len == 1) return shapes[0].clone();
    var args: ShapeList = undefined;
    try args.init();
    defer args.deinit();
    var tools: ShapeList = undefined;
    try tools.init();
    defer tools.deinit();
    try args.append(&shapes[0].s);
    for (shapes[1..]) |x| try tools.append(&x.s);
    var op: d.BRepAlgoAPI_Fuse = undefined;
    try op.init();
    defer op.deinit();
    try op.as(d.BRepAlgoAPI_BuilderAlgo).SetArguments(&args.l);
    try op.as(d.BRepAlgoAPI_BooleanOperation).SetTools(&tools.l);
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    try op.as(d.BRepBuilderAPI_MakeShape).Build(&pr.r);
    return madeBy(&op, "fuse");
}

/// All of them gathered into one compound, unjoined (they must not
/// overlap); the inputs are kept.
pub fn compound(shapes: []const *const Shape) Error!Shape {
    var c: Compound = undefined;
    try c.init();
    errdefer c.deinit();
    for (shapes) |x| try c.add(&x.s);
    return c.finish();
}

/// A copy of s moved by `t`.
pub fn transform(s: *const Shape, t: *const d.gp_Trsf) Error!Shape {
    var op: d.BRepBuilderAPI_Transform = undefined;
    try op.init(&s.s, t, true, false);
    defer op.deinit();
    return madeBy(&op, "transform");
}

/// A copy of s moved by v.
pub fn translate(s: *const Shape, v: [3]f64) Error!Shape {
    var t = d.gp_Trsf.init();
    t.SetTranslation(&vec(v));
    return transform(s, &t);
}

/// Faces lying in one surface merged, and edges in one curve (OCCT's
/// ShapeUpgrade_UnifySameDomain).
pub fn unify(s: *const Shape, unify_edges: bool, unify_faces: bool) Error!Shape {
    var u: d.ShapeUpgrade_UnifySameDomain = undefined;
    try u.init(&s.s, unify_edges, unify_faces, false);
    defer u.deinit();
    try u.Build();
    const out: Shape = .{ .s = (try u.Shape()).clone() };
    if (tracker) |t| if (u.History()) |h| {
        if (!h.isNull()) t.stepHistory(h.get());
    } else |_| {};
    return out;
}

pub fn vec(v: [3]f64) d.gp_Vec {
    return .{ .coord = .{ .x = v[0], .y = v[1], .z = v[2] } };
}

/// A prism: `base` swept along v.
pub fn prism(base: *const d.TopoDS_Shape, v: [3]f64) Error!Shape {
    var op: d.BRepPrimAPI_MakePrism = undefined;
    try op.init(base, &vec(v), false, true);
    defer op.deinit();
    const out = try madeBy(&op, "extrusion");
    if (tracker) |t| if (pending) |p| t.made(op.as(d.BRepPrimAPI_MakeSweep), base, p.f, p.runs, p.bottom, p.top);
    return out;
}

/// The face of `wires` in `f` as given: `wires[0]` its outer boundary,
/// counter-clockwise about f's normal, the rest its holes, clockwise (no
/// repairs, so its edges stay those made). `edges`, if given, gets each
/// edge as the wire holds it, wire by wire.
pub fn faceAsGiven(f: Frame, wires: []const []const Segment, edges_out: ?*std.ArrayList(d.TopoDS_Edge), a: std.mem.Allocator) Error!d.TopoDS_Face {
    if (wires.len == 0) return error.Degenerate;
    var outer = try wireEdges(f, wires[0], false, edges_out, a);
    defer outer.deinit();
    const o = f.at(.{ .x = 0, .y = 0 });
    const nd = try gpDir(f.normal());
    const pln = try d.gp_Pln.init(&o, &nd);
    var mf: d.BRepBuilderAPI_MakeFace = undefined;
    try mf.init(&pln, &outer, true);
    defer mf.deinit();
    for (wires[1..]) |h| {
        var hole = try wireEdges(f, h, false, edges_out, a);
        defer hole.deinit();
        try mf.Add(&hole);
    }
    if (!try mf.asConst(d.BRepBuilderAPI_Command).IsDone()) return notDone("face");
    return (try mf.Face()).clone();
}

/// A plane in space: its origin, its x direction (u in it) and its normal;
/// v = normal × u. 2D geometry on it is drawn in (u, v).
pub const Plane = struct {
    o: [3]f64,
    x: [3]f64,
    n: [3]f64,

    pub const xy: Plane = .{ .o = .{ 0, 0, 0 }, .x = .{ 1, 0, 0 }, .n = .{ 0, 0, 1 } };

    /// Its frame, moved `along` its normal.
    pub fn frame(p: Plane, along: f64) Frame {
        const n = unit(p.n);
        const x = unit(p.x);
        return .{ .o = add3(p.o, scale3(n, along)), .x = x, .y = cross3(n, x) };
    }

    pub fn ax3(p: Plane) Error!d.gp_Ax3 {
        const o = pnt(p.o[0], p.o[1], p.o[2]);
        return d.gp_Ax3.init(&o, &try gpDir(p.n), &try gpDir(p.x));
    }
};

pub fn unit(v: [3]f64) [3]f64 {
    const l = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (l == 0) return v;
    return .{ v[0] / l, v[1] / l, v[2] / l };
}
pub fn add3(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
pub fn scale3(a: [3]f64, k: f64) [3]f64 {
    return .{ a[0] * k, a[1] * k, a[2] * k };
}
pub fn cross3(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
pub fn dot3(a: [3]f64, b: [3]f64) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
pub fn norm3(a: [3]f64) f64 {
    return @sqrt(dot3(a, a));
}

/// How far a solid reaches from the origin, for sweeps that go "through all".
fn reach(sh: *const Shape, from: [3]f64) Error!f64 {
    const b = (try sh.box()) orelse return 1;
    const ext = norm3(.{ b[3] - b[0], b[4] - b[1], b[5] - b[2] });
    return ext + norm3(from) + norm3(.{ b[0], b[1], b[2] }) + 1;
}

/// Faces drawn on `plane`, swept along its normal from distance d0 to d1
/// (d1 > d0; either may be infinite: as far as the solid reaches) and cut
/// out of `s`: a pocket, a window or an engraving projected along the
/// plane's normal. Each face: its wires as `faceAsGiven` takes them.
pub fn cutFaces(s: *const Shape, plane: Plane, faces: []const []const []const Segment, d0: f64, d1: f64) Error!Shape {
    if (faces.len == 0) return error.Degenerate;
    if (!(d1 > d0)) return error.Degenerate;
    const r = try reach(s, plane.o);
    const a = if (std.math.isFinite(d0)) d0 else -r;
    const b = if (std.math.isFinite(d1)) d1 else r;
    const n = unit(plane.n);
    var tools: Compound = undefined;
    try tools.init();
    defer tools.deinit();
    for (faces) |f| {
        var face_ = try faceAsGiven(plane.frame(a), f, null, undefined);
        defer face_.deinit();
        var p = try prism(shapeOf(&face_), scale3(n, b - a));
        defer p.deinit();
        try tools.add(&p.s);
    }
    var all = tools.finish();
    defer all.deinit();
    return cut(s, &all);
}

// Holes and rods: what is round about a line in space, with no sketch of
// it (Mnemopyx, 2026-12-26: sketches give profiles and positions, and
// operations on solids make the shape).

pub const Ray = topo.block.Ray;
pub const Hole = topo.block.Hole;

/// How far along `ray` the furthest corner of the box round `s` is.
fn reachAlong(s: *const Shape, ray: Ray, back: bool) Error!f64 {
    const b = (try s.box()) orelse return 1;
    const u = scale3(unit(ray.d), if (back) -1 else 1);
    var far: f64 = 0;
    for (0..8) |i| {
        const p: [3]f64 = .{ b[if (i & 1 == 0) 0 else 3], b[if (i & 2 == 0) 1 else 4], b[if (i & 4 == 0) 2 else 5] };
        far = @max(far, dot3(add3(p, scale3(ray.o, -1)), u));
    }
    return far + 1;
}

/// What is within `profile` turned all the way round `ray`: its points are
/// (from the line, along it), anticlockwise, the first and last on the line.
fn turned(ray: Ray, profile: []const Point) Error!Shape {
    if (!(norm3(ray.d) > 0)) return error.Degenerate;
    const u = unit(ray.d);
    // Any direction across it.
    const least: [3]f64 = if (@abs(u[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    const f: Frame = .{ .o = ray.o, .x = unit(cross3(u, least)), .y = u };
    var segs: [8]Segment = undefined;
    for (profile, 0..) |p, i| segs[i] = .{ .line = .{ p, profile[(i + 1) % profile.len] } };
    var prof = try faceAsGiven(f, &.{segs[0..profile.len]}, null, undefined);
    defer prof.deinit();
    const ax: d.gp_Ax1 = .{ .loc = pnt(ray.o[0], ray.o[1], ray.o[2]), .vdir = try gpDir(u) };
    var op: d.BRepPrimAPI_MakeRevol = undefined;
    try op.init(shapeOf(&prof), &ax, 2 * std.math.pi, false);
    defer op.deinit();
    return madeBy(&op, "turning a profile about a line");
}

/// A round bar from the start of `ray`, `length` along it.
pub fn rod(ray: Ray, diameter: f64, length: f64) Error!Shape {
    if (!(diameter > 0)) return notDone("a rod needs a diameter");
    if (!(length > 0)) return notDone("a rod needs a length");
    const r = diameter / 2;
    return turned(ray, &.{ .{ .x = 0, .y = 0 }, .{ .x = r, .y = 0 }, .{ .x = r, .y = length }, .{ .x = 0, .y = length } });
}

/// `s` with a hole along each of `rays`, all the same. A ray starts where
/// its hole does: what the solid has before that stays.
pub fn bore(s: *const Shape, rays: []const Ray, h: Hole) Error!Shape {
    const through = h.depth == 0;
    if (rays.len == 0) return notDone("no place for a hole");
    const spot = h.diameter == 0 and h.cut == .countersink;
    if (!(h.diameter > 0) and !spot) return notDone("a hole needs a diameter");
    if (!(h.depth >= 0)) return notDone("a hole's depth is below 0");
    if (spot and (h.both or h.point != 0)) return notDone("a countersink alone goes one way, to its own point");
    if (h.both and (!through or h.cut != .none)) return notDone("a hole that is not the same all the way through needs to know where it starts and which way it goes");
    if (!through and h.point != 0 and !(h.point > 0 and h.point < std.math.pi)) return notDone("a drill's point is between 0 and 180 degrees");
    const r = h.diameter / 2;
    // From the line out and along: what the wide part at its start is.
    const wide = h.cut_diameter / 2;
    const deep = switch (h.cut) {
        .none => 0,
        .counterbore => h.cut_depth,
        .countersink => if (h.cut_angle > 0 and h.cut_angle < std.math.pi) (wide - r) / @tan(h.cut_angle / 2) else return notDone("a countersink's angle is between 0 and 180 degrees"),
    };
    if (h.cut != .none) {
        if (!(wide > r)) return notDone("a counterbore or countersink is wider than its hole");
        if (!(deep > 0)) return notDone("a counterbore needs a depth");
        if (!through and !spot and !(deep < h.depth)) return notDone("a counterbore or countersink is not as deep as its hole");
    }
    const whole = try s.volume();
    // Several solids side by side (a compound) are cut as one: a boolean
    // takes no argument whose own parts touch.
    var made = if (try several(s)) try inOne(s) else s.clone();
    errdefer made.deinit();
    // Holes that keep clear of each other are cut at once.
    const once = clear(rays, 2 * @max(r, wide));
    var tools: Compound = undefined;
    try tools.init();
    defer tools.deinit();
    for (rays) |ray| {
        var from: f64 = 0;
        const to = if (spot) (if (through) deep else @min(deep, h.depth)) else if (through) try reachAlong(s, ray, false) else h.depth;
        if (h.both) from = -try reachAlong(s, ray, true);
        if (through and !spot and !(to > @max(deep, 1) + 1e-6)) return notDone("a hole goes away from the solid");
        var pts: [7]Point = undefined;
        var n: usize = 0;
        const add = struct {
            fn f(all: *[7]Point, k: *usize, x: f64, y: f64) void {
                all[k.*] = .{ .x = x, .y = y };
                k.* += 1;
            }
        }.f;
        add(&pts, &n, 0, from);
        if (h.cut != .none) add(&pts, &n, wide, 0);
        if (h.cut == .counterbore) add(&pts, &n, wide, deep);
        if (!spot) {
            add(&pts, &n, r, if (h.cut == .none) from else deep);
            add(&pts, &n, r, to);
        } else if (to < deep) add(&pts, &n, wide * (1 - to / deep), to);
        add(&pts, &n, 0, if (!through and h.point > 0) to + r / @tan(h.point / 2) else to);
        var tool = try turned(ray, pts[0..n]);
        defer tool.deinit();
        if (once) {
            try tools.add(&tool.s);
        } else {
            const next = try cut(&made, &tool);
            made.deinit();
            made = next;
        }
    }
    if (once) {
        var all = tools.finish();
        defer all.deinit();
        const next = try cut(&made, &all);
        made.deinit();
        made = next;
    }
    if (whole - try made.volume() < 1e-9 * whole) return notDone("the hole meets nothing of the solid");
    return made;
}

/// Whether `s` holds more than one solid.
fn several(s: *const Shape) Error!bool {
    var x: Explorer = undefined;
    try x.init(&s.s, .SOLID);
    defer x.deinit();
    var st = false;
    var n: usize = 0;
    while (try x.next(&st)) |_| n += 1;
    return n > 1;
}

/// Whether holes `width` across along `rays`, all one way, keep clear of
/// each other.
fn clear(rays: []const Ray, width: f64) bool {
    for (rays, 0..) |a, i| for (rays[i + 1 ..]) |b| {
        const u = unit(a.d);
        if (norm3(cross3(u, unit(b.d))) > 1e-9) return false;
        if (norm3(cross3(add3(b.o, scale3(a.o, -1)), u)) < width + 1e-6) return false;
    };
    return true;
}

/// A copy of `s` turned about `ray`, anticlockwise seen from where it points.
pub fn turn(s: *const Shape, ray: Ray, angle: f64) Error!Shape {
    if (!(norm3(ray.d) > 0)) return error.Degenerate;
    const u = unit(ray.d);
    const least: [3]f64 = if (@abs(u[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    const x = unit(cross3(u, least));
    const y = cross3(u, x);
    const now: Plane = .{ .o = ray.o, .x = x, .n = u };
    const then: Plane = .{ .o = ray.o, .x = add3(scale3(x, @cos(angle)), scale3(y, @sin(angle))), .n = u };
    // Into the frame it has now, and out of the one it gets.
    var into = d.gp_Trsf.init();
    try into.SetTransformation(&try now.ax3());
    var t = d.gp_Trsf.init();
    try t.SetTransformation(&try then.ax3());
    try t.Invert();
    try t.Multiply(&into);
    return transform(s, &t);
}

/// A solid's edges, numbered from 0 as `fillet` and `chamfer` take them:
/// each one's ends and middle point (along its parameter), for picking.
pub const EdgeInfo = struct {
    a: [3]f64 = .{ 0, 0, 0 },
    b: [3]f64 = .{ 0, 0, 0 },
    mid: [3]f64 = .{ 0, 0, 0 },
    /// A sphere's pole and the like: no points.
    degenerate: bool = false,
};

fn p3(p: d.gp_Pnt) [3]f64 {
    return .{ p.coord.x, p.coord.y, p.coord.z };
}

pub fn edgeInfo(e: *const d.TopoDS_Edge) Error!EdgeInfo {
    if (try d.BRep_Tool.Degenerated(e)) return .{ .degenerate = true };
    var cv: d.BRepAdaptor_Curve = undefined;
    try cv.init(e);
    defer cv.deinit();
    const c = cv.asConst(d.Adaptor3d_Curve);
    const t0 = try c.FirstParameter();
    const t1 = try c.LastParameter();
    return .{ .a = p3(try c.Value(t0)), .b = p3(try c.Value(t1)), .mid = p3(try c.Value(0.5 * (t0 + t1))) };
}

pub fn edges(a: std.mem.Allocator, s: *const Shape) (Error || std.mem.Allocator.Error)![]EdgeInfo {
    var m: ShapeMap = undefined;
    try m.of(&s.s, .EDGE);
    defer m.deinit();
    const out = try a.alloc(EdgeInfo, m.count());
    errdefer a.free(out);
    for (out, 1..) |*o, k| o.* = try edgeInfo(asEdge(try m.get(k)));
    return out;
}

/// A copy of s with these edges (`edges`' numbers) rounded to `size` mm, or
/// bevelled `size` mm back along both faces.
pub fn round(s: *const Shape, ids: []const u32, size: f64, chamfer: bool) Error!Shape {
    if (!(size > 0)) return error.Degenerate;
    if (ids.len == 0) return error.Degenerate;
    var m: ShapeMap = undefined;
    try m.of(&s.s, .EDGE);
    defer m.deinit();
    var picked: [256]*const d.TopoDS_Edge = undefined;
    if (ids.len > picked.len) return notDone("too many edges at once");
    for (ids, 0..) |id, k| {
        if (id >= m.count()) return notDone("an edge that is not the solid's");
        picked[k] = asEdge(try m.get(id + 1));
    }
    return roundEdges(s, picked[0..ids.len], size, chamfer);
}

fn roundEdges(s: *const Shape, es: []const *const d.TopoDS_Edge, size: f64, chamfer: bool) Error!Shape {
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    if (chamfer) {
        var mk: d.BRepFilletAPI_MakeChamfer = undefined;
        try mk.init(&s.s);
        defer mk.deinit();
        for (es) |e| try mk.Add(size, e);
        try mk.as(d.BRepBuilderAPI_MakeShape).Build(&pr.r);
        return madeBy(&mk, "chamfer (too large for the faces beside it?)");
    }
    var mk: d.BRepFilletAPI_MakeFillet = undefined;
    try mk.init(&s.s, .Rational);
    defer mk.deinit();
    for (es) |e| try mk.Add(size, e);
    try mk.as(d.BRepBuilderAPI_MakeShape).Build(&pr.r);
    return madeBy(&mk, "fillet (too large a radius for the faces beside it?)");
}

/// Every edge of these faces of s rounded (`round`), each once; seams and
/// degenerate edges left out.
pub fn roundFaces(s: *const Shape, faces: []const *const d.TopoDS_Shape, size: f64, chamfer: bool) Error!Shape {
    const A = std.heap.page_allocator;
    // Edges held by s's own map: an explorer's current edge does not outlive
    // its step.
    var em: ShapeMap = undefined;
    try em.of(&s.s, .EDGE);
    defer em.deinit();
    const seen = A.alloc(bool, em.count() + 1) catch return error.OutOfMemory;
    defer A.free(seen);
    @memset(seen, false);
    var picked: std.ArrayList(*const d.TopoDS_Edge) = .empty;
    defer picked.deinit(A);
    for (faces) |fc| {
        var x: Explorer = undefined;
        try x.init(fc, .EDGE);
        defer x.deinit();
        var st = false;
        while (try x.next(&st)) |e| {
            const ed = asEdge(e);
            if (try d.BRep_Tool.Degenerated(ed) or try d.BRep_Tool.IsClosed(ed, asFace(fc))) continue;
            const i = try em.index(e);
            if (i == 0 or seen[i]) continue;
            seen[i] = true;
            picked.append(A, asEdge(try em.get(i))) catch return error.OutOfMemory;
        }
    }
    if (picked.items.len == 0) return error.Degenerate;
    return roundEdges(s, picked.items, size, chamfer);
}

/// Every edge wholly inside the box lo..hi rounded (`round`); none there:
/// error.NoEdgesInBox.
pub fn roundIn(s: *const Shape, lo: [3]f64, hi: [3]f64, size: f64, chamfer: bool) (Error || error{NoEdgesInBox})!Shape {
    var m: ShapeMap = undefined;
    try m.of(&s.s, .EDGE);
    defer m.deinit();
    var picked: std.ArrayList(*const d.TopoDS_Edge) = .empty;
    defer picked.deinit(std.heap.page_allocator);
    const tol = 1e-6;
    for (1..m.count() + 1) |k| {
        const e = asEdge(try m.get(k));
        const info = try edgeInfo(e);
        if (info.degenerate) continue;
        var inside = true;
        for ([_][3]f64{ info.a, info.b, info.mid }) |p| {
            for (0..3) |i| inside = inside and p[i] >= lo[i] - tol and p[i] <= hi[i] + tol;
        }
        if (inside) picked.append(std.heap.page_allocator, e) catch return error.OutOfMemory;
    }
    if (picked.items.len == 0) return error.NoEdgesInBox;
    return roundEdges(s, picked.items, size, chamfer);
}

/// Every straight edge of s along `dir` (either way) that two faces meet at
/// rounded (`round`), seams left out; none: error.NoEdgesAlong.
pub fn roundAlong(s: *const Shape, dir: [3]f64, size: f64, chamfer: bool) (Error || error{NoEdgesAlong})!Shape {
    const A = std.heap.page_allocator;
    var em: ShapeMap = undefined;
    try em.of(&s.s, .EDGE);
    defer em.deinit();
    const seen = A.alloc(bool, em.count() + 1) catch return error.OutOfMemory;
    defer A.free(seen);
    @memset(seen, false);
    var picked: std.ArrayList(*const d.TopoDS_Edge) = .empty;
    defer picked.deinit(A);
    var fx: Explorer = undefined;
    try fx.init(&s.s, .FACE);
    defer fx.deinit();
    var fst = false;
    while (try fx.next(&fst)) |fc| {
        var x: Explorer = undefined;
        try x.init(fc, .EDGE);
        defer x.deinit();
        var st = false;
        while (try x.next(&st)) |e| {
            const i = try em.index(e);
            if (i == 0 or seen[i]) continue;
            seen[i] = true;
            if (try d.BRep_Tool.Degenerated(asEdge(e)) or try d.BRep_Tool.IsClosed(asEdge(e), asFace(fc))) continue;
            const own = asEdge(try em.get(i));
            const info = try edgeInfo(own);
            var long: f64 = 0;
            var off: [2]f64 = @splat(0);
            // How far each end's and the middle's way there is off the axis.
            for ([_][3]f64{ info.b, info.mid }, &off) |p, *o| {
                const v = [3]f64{ p[0] - info.a[0], p[1] - info.a[1], p[2] - info.a[2] };
                const along = v[0] * dir[0] + v[1] * dir[1] + v[2] * dir[2];
                long = @max(long, @abs(along));
                for (v, dir) |q, u| o.* = @max(o.*, @abs(q - along * u));
            }
            if (long > 1e-6 and off[0] < 1e-6 and off[1] < 1e-6) picked.append(A, own) catch return error.OutOfMemory;
        }
    }
    if (picked.items.len == 0) return error.NoEdgesAlong;
    return roundEdges(s, picked.items, size, chamfer);
}

/// A copy of s: several solids joined and their shared faces merged, so
/// faces and edges run whole; one solid's coplanar faces merged too.
fn inOne(s: *const Shape) Error!Shape {
    const A = std.heap.page_allocator;
    var parts: std.ArrayList(Shape) = .empty;
    defer {
        for (parts.items) |*p| p.deinit();
        parts.deinit(A);
    }
    {
        var x: Explorer = undefined;
        try x.init(&s.s, .SOLID);
        defer x.deinit();
        var st = false;
        while (try x.next(&st)) |sol| parts.append(A, .{ .s = sol.clone() }) catch return error.OutOfMemory;
    }
    var joined: Shape = if (parts.items.len > 1) blk: {
        var ptrs: std.ArrayList(*const Shape) = .empty;
        defer ptrs.deinit(A);
        for (parts.items) |*p| ptrs.append(A, p) catch return error.OutOfMemory;
        break :blk try fuseAll(ptrs.items);
    } else s.clone();
    defer joined.deinit();
    return unify(&joined, true, true);
}

/// A copy of s (its pieces joined into one first, if several) with every
/// edge lying in the plane at height z filleted (radius `size` mm) or
/// chamfered: Part Design's rounding of a face's edges. Where they will not
/// all round (a recess or hole in the face shallower than the size), only
/// the face's outline (its outer wire) is. `n_rounded`: how many edges;
/// none lie there: s unchanged.
pub fn roundAt(s: *const Shape, z: f64, size: f64, chamfer: bool, n_rounded: ?*usize) Error!Shape {
    if (n_rounded) |n| n.* = 0;
    if (!(size > 0)) return error.Degenerate;
    const A = std.heap.page_allocator;
    var shape = try inOne(s);
    defer shape.deinit();

    var m: ShapeMap = undefined;
    try m.of(&shape.s, .EDGE);
    defer m.deinit();
    var picked: std.ArrayList(*const d.TopoDS_Edge) = .empty;
    defer picked.deinit(A);
    const tol = 1e-6;
    for (1..m.count() + 1) |k| {
        const e = asEdge(try m.get(k));
        const info = try edgeInfo(e);
        if (info.degenerate) continue;
        if (@abs(info.a[2] - z) < tol and @abs(info.b[2] - z) < tol and @abs(info.mid[2] - z) < tol)
            picked.append(A, e) catch return error.OutOfMemory;
    }
    if (picked.items.len == 0) return s.clone();
    if (roundEdges(&shape, picked.items, size, chamfer)) |made| {
        if (n_rounded) |n| n.* = picked.items.len;
        return made;
    } else |_| {}
    // Only the outline: the outer wires' edges of the plane faces at z.
    var outer: std.ArrayList(d.TopoDS_Edge) = .empty;
    defer {
        for (outer.items) |*e| e.deinit();
        outer.deinit(A);
    }
    var fx: Explorer = undefined;
    try fx.init(&shape.s, .FACE);
    defer fx.deinit();
    var st = false;
    while (try fx.next(&st)) |fs| {
        const f = asFace(fs);
        var sf: d.BRepAdaptor_Surface = undefined;
        try sf.init(f, true);
        defer sf.deinit();
        if (try sf.asConst(d.Adaptor3d_Surface).GetType() != .Plane) continue;
        const pl = try sf.asConst(d.Adaptor3d_Surface).Plane();
        const ax = pl.myPosition.axis;
        if (@abs(@abs(ax.vdir.coord.z) - 1) > 1e-9 or @abs(ax.loc.coord.z - z) > tol) continue;
        var ow = try d.BRepTools.OuterWire(f);
        defer ow.deinit();
        var ex: Explorer = undefined;
        try ex.init(shapeOf(&ow), .EDGE);
        defer ex.deinit();
        var st2 = false;
        while (try ex.next(&st2)) |e| outer.append(A, asEdge(e).clone()) catch return error.OutOfMemory;
    }
    if (outer.items.len > 0 and outer.items.len < picked.items.len) {
        var ptrs: std.ArrayList(*const d.TopoDS_Edge) = .empty;
        defer ptrs.deinit(A);
        for (outer.items) |*e| ptrs.append(A, e) catch return error.OutOfMemory;
        if (roundEdges(&shape, ptrs.items, size, chamfer)) |made| {
            if (n_rounded) |n| n.* = outer.items.len;
            return made;
        } else |_| {}
    }
    return notDone(if (chamfer) "the chamfer (too large for the faces beside it?)" else "the fillet (too large a radius for the faces beside it?)");
}

/// A pocket: the face `wires` bound, `depth` deep, cut down into `body` from
/// its top at z = top.
pub fn pocket(body: *const Shape, wires: []const []const Segment, top: f64, depth: f64) Error!Shape {
    var tool = try extrude(wires, top - depth, top + 1e-3 * @max(1.0, depth));
    defer tool.deinit();
    return cut(body, &tool);
}

/// A profile swept along a spine in the plane z = 0 (a Gridfinity bin's
/// wall, a frame's moulding): the profile's (u, v) set in the plane across
/// the spine's start, u to the right of travel (outward round a
/// counter-clockwise spine) and v up, then carried along the spine, kept
/// upright. A spine of lines and circular arcs (joined tangentially for a
/// clean solid) sweeps exactly: a prism per line, a revolution per arc,
/// fused and their coplanar faces merged. Any other (Béziers, elliptical
/// arcs) goes through OCCT's general pipe, binormal z; its profile's holes
/// are swept too and cut out. Profile: `profile[0]` its outer wire
/// (counter-clockwise), the rest holes (clockwise).
pub fn sweep(profile: []const []const Segment, spine: []const Segment) Error!Shape {
    if (spine.len == 0 or profile.len == 0) return error.Degenerate;
    for (spine) |sg| if (!circularOrLine(sg)) return pipeSweep(profile, spine);
    const A = std.heap.page_allocator;
    var pieces: std.ArrayList(Shape) = .empty;
    defer {
        for (pieces.items) |*p| p.deinit();
        pieces.deinit(A);
    }
    const open = !spine[0].start().eql(spine[spine.len - 1].end());
    defer pending = null;
    for (spine, 0..) |sg, si| {
        const p0 = sg.start();
        const t = startDir(sg);
        const len = std.math.hypot(t.x, t.y);
        if (len < 1e-12) return error.Degenerate;
        const f: Frame = .{ .o = .{ p0.x, p0.y, 0 }, .x = .{ t.y / len, -t.x / len, 0 }, .y = .{ 0, 0, 1 } };
        var prof = try face(f, profile);
        defer prof.deinit();
        pending = .{ .f = f, .runs = profile, .bottom = open and si == 0, .top = open and si == spine.len - 1 };
        const piece: Shape = switch (sg) {
            .line => |l| try prism(shapeOf(&prof), .{ l[1].x - l[0].x, l[1].y - l[0].y, 0 }),
            .arc => |ar| blk: {
                // About its centre, through its sweep, the way it turns.
                const cross = ar.u.x * ar.v.y - ar.u.y * ar.v.x;
                const side: f64 = if ((cross > 0) == (ar.sweep > 0)) 1 else -1;
                break :blk try revolve(shapeOf(&prof), .{ ar.c.x, ar.c.y, 0 }, side, @abs(ar.sweep));
            },
            .conic => |k| blk: {
                // Its centre where the normals at its ends meet; its turn
                // twice the angle whose cosine is its weight.
                const a = k.p[0];
                const c = k.p[1];
                const b = k.p[2];
                const la = std.math.hypot(c.x - a.x, c.y - a.y);
                const half = std.math.acos(k.w);
                const r = la / @tan(half);
                const tx = c.x - a.x;
                const ty = c.y - a.y;
                const cross = tx * (b.y - c.y) - ty * (b.x - c.x);
                const side: f64 = if (cross > 0) 1 else -1;
                const nl = std.math.hypot(tx, ty);
                const centre = [3]f64{ a.x - ty / nl * side * r, a.y + tx / nl * side * r, 0 };
                break :blk try revolve(shapeOf(&prof), centre, side, 2 * half);
            },
            else => unreachable,
        };
        pieces.append(A, piece) catch return error.OutOfMemory;
    }
    var ptrs: std.ArrayList(*const Shape) = .empty;
    defer ptrs.deinit(A);
    for (pieces.items) |*p| ptrs.append(A, p) catch return error.OutOfMemory;
    var joined = try fuseAll(ptrs.items);
    defer joined.deinit();
    return unify(&joined, true, true);
}

/// A line, a circular arc kept whole, or a rational quadratic that is one
/// (its control triangle isosceles).
fn circularOrLine(sg: Segment) bool {
    return switch (sg) {
        .line => true,
        .arc => |a| blk: {
            const lu = std.math.hypot(a.u.x, a.u.y);
            const lv = std.math.hypot(a.v.x, a.v.y);
            const dot = a.u.x * a.v.x + a.u.y * a.v.y;
            break :blk @abs(lu - lv) <= 1e-12 * @max(1.0, lu) and @abs(dot) <= 1e-12 * @max(1.0, lu * lv);
        },
        .conic => |k| blk: {
            if (!(k.w > 0 and k.w < 1)) break :blk false;
            const la = std.math.hypot(k.p[1].x - k.p[0].x, k.p[1].y - k.p[0].y);
            const lb = std.math.hypot(k.p[2].x - k.p[1].x, k.p[2].y - k.p[1].y);
            break :blk @abs(la - lb) <= 1e-9 * @max(1.0, la);
        },
        else => false,
    };
}

/// `base` turned `angle` radians about the vertical axis through `centre`
/// (side: +1 anticlockwise seen from above, -1 clockwise).
fn revolve(base: *const d.TopoDS_Shape, centre: [3]f64, side: f64, angle: f64) Error!Shape {
    const ax: d.gp_Ax1 = .{ .loc = pnt(centre[0], centre[1], centre[2]), .vdir = try gpDir(.{ 0, 0, side }) };
    var op: d.BRepPrimAPI_MakeRevol = undefined;
    try op.init(base, &ax, angle, false);
    defer op.deinit();
    const out = try madeBy(&op, "revolution");
    if (tracker) |t| if (pending) |p| t.made(op.as(d.BRepPrimAPI_MakeSweep), base, p.f, p.runs, p.bottom, p.top);
    return out;
}

/// The general pipe: each of the profile's wires swept along the spine as
/// a solid of its own, the holes' cut from the outer's.
fn pipeSweep(profile: []const []const Segment, spine: []const Segment) Error!Shape {
    var path = try wire(.{}, spine, true);
    defer path.deinit();
    const p0 = spine[0].start();
    const t = startDir(spine[0]);
    const len = std.math.hypot(t.x, t.y);
    if (len < 1e-12) return error.Degenerate;
    const f: Frame = .{ .o = .{ p0.x, p0.y, 0 }, .x = .{ t.y / len, -t.x / len, 0 }, .y = .{ 0, 0, 1 } };
    const open = !spine[0].start().eql(spine[spine.len - 1].end());
    var shape = try pipe(&path, f, profile[0], profile, open);
    errdefer shape.deinit();
    for (profile[1..]) |h| {
        var hole = try pipe(&path, f, h, profile, false);
        defer hole.deinit();
        const next = try cut(&shape, &hole);
        shape.deinit();
        shape = next;
    }
    return shape;
}

fn pipe(path: *const d.TopoDS_Wire, f: Frame, segs: []const Segment, runs: []const []const Segment, caps: bool) Error!Shape {
    var w = try wire(f, segs, false);
    defer w.deinit();
    var ps: d.BRepOffsetAPI_MakePipeShell = undefined;
    try ps.init(path);
    defer ps.deinit();
    const up = try gpDir(.{ 0, 0, 1 });
    try ps.SetModeBinormal(&up);
    try ps.Add(w.asConst(d.TopoDS_Shape), false, false);
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    try ps.Build(&pr.r);
    if (!try ps.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("sweep");
    if (!try ps.MakeSolid()) return notDone("sweep: making a solid");
    if (tracker) |t| t.made(ps.as(d.BRepPrimAPI_MakeSweep), w.asConst(d.TopoDS_Shape), f, runs, caps, caps);
    return .{ .s = (try ps.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
}

/// The direction a segment leaves its start.
fn startDir(s: Segment) Point {
    switch (s) {
        .arc => |a| {
            const k: f64 = if (a.sweep > 0) 1 else -1;
            const t = a.from;
            return .{ .x = k * (-a.u.x * @sin(t) + a.v.x * @cos(t)), .y = k * (-a.u.y * @sin(t) + a.v.y * @cos(t)) };
        },
        else => {
            var buf: [4]Point = undefined;
            const pts: []const Point = switch (s) {
                .line => |p| blk: {
                    @memcpy(buf[0..2], &p);
                    break :blk buf[0..2];
                },
                .quad => |p| blk: {
                    @memcpy(buf[0..3], &p);
                    break :blk buf[0..3];
                },
                .cubic => |p| blk: {
                    @memcpy(buf[0..4], &p);
                    break :blk buf[0..4];
                },
                .conic => |k| blk: {
                    @memcpy(buf[0..3], &k.p);
                    break :blk buf[0..3];
                },
                .arc => unreachable,
            };
            for (pts[1..]) |p| {
                const v: Point = .{ .x = p.x - pts[0].x, .y = p.y - pts[0].y };
                if (std.math.hypot(v.x, v.y) > 1e-9) return v;
            }
            return .{ .x = 0, .y = 0 };
        },
    }
}

/// Reading shapes back as 2D faces, 2D booleans, sections.
pub const read = @import("read.zig");
/// Meshes, face descriptions, STEP reading.
pub const mesh = @import("mesh.zig");
/// Documents of named, coloured parts: STEP, glTF, OBJ.
pub const doc = @import("doc.zig");
/// Projection of 2D faces into solids.
pub const projection = @import("project.zig");

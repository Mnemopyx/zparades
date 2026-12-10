//! Solids from 2D geometry through the generated direct bindings to OCCT 8
//! (direct.zig): no C shim in between. Curves are the library's own
//! (`graven_topo` segments: lines, quadratic and cubic Béziers, exact conics,
//! arcs of ellipses kept whole), placed in a plane in 3D, made into wires and
//! faces, and from faces: extrusions, cuts (pockets) and sweeps.
//!
//! A module that imports this one must link OCCT (`linkOcct` in build.zig,
//! which also compiles direct.cpp).

const std = @import("std");
const topo = @import("graven_topo");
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

/// A solid (or any shape) OCCT made; `deinit` when done.
pub const Shape = struct {
    s: d.TopoDS_Shape,

    pub fn deinit(sh: *Shape) void {
        sh.s.deinit();
    }

    pub fn clone(sh: *const Shape) Shape {
        return .{ .s = sh.s.clone() };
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

    fn at(f: Frame, p: Point) d.gp_Pnt {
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

/// A progress range for OCCT calls that take one (none is reported).
const Progress = struct {
    r: d.Message_ProgressRange,
    fn init(p: *Progress) Error!void {
        try p.r.init();
    }
    fn deinit(p: *Progress) void {
        p.r.deinit();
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
    var mw: d.BRepBuilderAPI_MakeWire = undefined;
    try mw.init();
    defer mw.deinit();
    for (segs) |s| try edge(f, s, &mw);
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
    var prism: d.BRepPrimAPI_MakePrism = undefined;
    try prism.init(base.asConst(d.TopoDS_Shape), &v, false, true);
    defer prism.deinit();
    if (!try prism.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("extrusion");
    return .{ .s = (try prism.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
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
    var prism: d.BRepPrimAPI_MakePrism = undefined;
    try prism.init((try mf.Face()).asConst(d.TopoDS_Shape), &v, false, true);
    defer prism.deinit();
    if (!try prism.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("extrusion");
    return .{ .s = (try prism.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
}

/// a with b cut out of it.
pub fn cut(a: *const Shape, b: *const Shape) Error!Shape {
    var pr: Progress = undefined;
    try pr.init();
    defer pr.deinit();
    var op: d.BRepAlgoAPI_Cut = undefined;
    try op.init(&a.s, &b.s, &pr.r);
    defer op.deinit();
    if (!try op.as(d.BRepBuilderAPI_Command).IsDone()) return notDone("cut");
    return .{ .s = (try op.as(d.BRepBuilderAPI_MakeShape).Shape()).clone() };
}

/// A pocket: the face `wires` bound, `depth` deep, cut down into `body` from
/// its top at z = top.
pub fn pocket(body: *const Shape, wires: []const []const Segment, top: f64, depth: f64) Error!Shape {
    var tool = try extrude(wires, top - depth, top + 1e-3 * @max(1.0, depth));
    defer tool.deinit();
    return cut(body, &tool);
}

/// A profile swept along a spine in the plane z = 0: the profile's (u, v)
/// set in the plane across the spine's start, u to the right of travel and
/// v up, then carried along the spine, kept upright (OCCT's general pipe,
/// binormal z). Holes in the profile are swept too and cut out.
pub fn sweep(profile: []const []const Segment, spine: []const Segment) Error!Shape {
    if (spine.len == 0 or profile.len == 0) return error.Degenerate;
    var path = try wire(.{}, spine, true);
    defer path.deinit();
    const p0 = spine[0].start();
    const t = startDir(spine[0]);
    const len = std.math.hypot(t.x, t.y);
    if (len < 1e-12) return error.Degenerate;
    const f: Frame = .{ .o = .{ p0.x, p0.y, 0 }, .x = .{ t.y / len, -t.x / len, 0 }, .y = .{ 0, 0, 1 } };
    var shape = try pipe(&path, f, profile[0]);
    errdefer shape.deinit();
    for (profile[1..]) |h| {
        var hole = try pipe(&path, f, h);
        defer hole.deinit();
        const next = try cut(&shape, &hole);
        shape.deinit();
        shape = next;
    }
    return shape;
}

fn pipe(path: *const d.TopoDS_Wire, f: Frame, segs: []const Segment) Error!Shape {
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

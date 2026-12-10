//! Projection of 2D faces into several solids (decided 2026-12-08): each
//! face, drawn on a plane, travels against the plane's normal (as light
//! through the sketch from its front) until it meets a solid's shell; then
//! by mode it pockets, cuts through, cuts one wall, or follows the surface.

const std = @import("std");
const solid = @import("solid.zig");
const topo = @import("graven_topo");
const d = solid.d;

const Allocator = std.mem.Allocator;
const Shape = solid.Shape;
const Segment = topo.curve.Segment;
pub const Error = solid.Error || Allocator.Error;

pub const Mode = enum {
    /// A pocket from where it first meets a shell, `depth` deep along its
    /// travel (infinite: through that first piece).
    first_hit,
    /// On through every chosen solid, cut out, until it meets one not chosen.
    through,
    /// Through the first two shells it crosses only (one wall).
    single_wall,
    /// At the first shell it turns to the surface's normal: the contact patch
    /// thickened `depth` along it, pocketed (or built out, `raise`).
    follow,
};

pub const Result = struct {
    /// Each solid after.
    out: []Shape,
    /// What was cut out of each (or built onto it), null where nothing.
    kept: []?Shape,

    pub fn deinit(r: Result, a: Allocator) void {
        for (r.out) |*s| s.deinit();
        for (r.kept) |*k| if (k.*) |*s| s.deinit();
        a.free(r.out);
        a.free(r.kept);
    }
};

const Piece = struct { solid: usize, shape: Shape, dist: f64 };

fn tryBool(comptime op: enum { cut, common, fuse }, a: *const Shape, b: *const Shape) ?Shape {
    return switch (op) {
        .cut => solid.cut(a, b),
        .common => solid.common(a, b),
        .fuse => solid.fuse(a, b),
    } catch null;
}

/// Adds s's solids to the compound kept in `into`.
fn addKept(into: *?Shape, s: *const Shape) Error!void {
    if (!try s.hasSolid()) return;
    var c: solid.Compound = undefined;
    try c.init();
    errdefer c.deinit();
    if (into.*) |*old| {
        var x: solid.Explorer = undefined;
        try x.init(&old.s, .SOLID);
        defer x.deinit();
        var st = false;
        while (try x.next(&st)) |p| try c.add(p);
    }
    var x: solid.Explorer = undefined;
    try x.init(&s.s, .SOLID);
    defer x.deinit();
    var st = false;
    while (try x.next(&st)) |p| try c.add(p);
    if (into.*) |*old| old.deinit();
    into.* = c.finish();
}

fn replace(slot: *Shape, with: ?Shape) void {
    const w = with orelse return;
    slot.deinit();
    slot.* = w;
}

/// `faces` (each its wires as `solid.faceAsGiven` takes them), drawn on
/// `plane`, projected into `solids` as `mode` says; `chosen` (through: the
/// solids it passes through; null: all). Each face is cast on its own.
pub fn project(a: Allocator, solids: []const *const Shape, chosen: ?[]const bool, plane: solid.Plane, faces: []const []const []const Segment, mode: Mode, depth: f64, raise: bool) Error!Result {
    if (solids.len == 0 or faces.len == 0) return error.Degenerate;
    var bb: ?[6]f64 = null;
    for (solids) |s| if (try s.box()) |b| {
        bb = if (bb) |o| .{ @min(o[0], b[0]), @min(o[1], b[1]), @min(o[2], b[2]), @max(o[3], b[3]), @max(o[4], b[4]), @max(o[5], b[5]) } else b;
    };
    const box = bb orelse return error.Degenerate;
    const reach = solid.norm3(.{ box[3] - box[0], box[4] - box[1], box[5] - box[2] }) + solid.norm3(plane.o) + solid.norm3(.{ box[0], box[1], box[2] }) + 1;
    const nrm = solid.unit(plane.n);
    const travel = solid.scale3(nrm, -1);

    const cur = try a.alloc(Shape, solids.len);
    var n_cur: usize = 0;
    errdefer for (cur[0..n_cur]) |*s| s.deinit();
    for (solids, cur) |s, *c| {
        c.* = s.clone();
        n_cur += 1;
    }
    const keep = try a.alloc(?Shape, solids.len);
    @memset(keep, null);
    errdefer for (keep) |*k| if (k.*) |*s| s.deinit();

    var pr: solid.Progress = undefined;
    try pr.init();
    defer pr.deinit();
    for (faces) |fw| {
        var f2 = try solid.faceAsGiven(plane.frame(0), fw, null, undefined);
        defer f2.deinit();
        var face: Shape = .{ .s = solid.shapeOf(&f2).clone() };
        defer face.deinit();
        var prism = try solid.prism(&face.s, solid.scale3(travel, reach));
        defer prism.deinit();
        // Where it meets each solid: the common's connected pieces, each with
        // its distance from the face.
        var pieces: std.ArrayList(Piece) = .empty;
        defer {
            for (pieces.items) |*p| p.shape.deinit();
            pieces.deinit(a);
        }
        for (cur, 0..) |*c, i| {
            var common = tryBool(.common, c, &prism) orelse continue;
            defer common.deinit();
            var x: solid.Explorer = undefined;
            try x.init(&common.s, .SOLID);
            defer x.deinit();
            var st = false;
            while (try x.next(&st)) |p| {
                var dss: d.BRepExtrema_DistShapeShape = undefined;
                try dss.init(&face.s, p, .MIN, .Grad, &pr.r);
                defer dss.deinit();
                if (!try dss.IsDone()) continue;
                try pieces.append(a, .{ .solid = i, .shape = .{ .s = p.clone() }, .dist = try dss.Value() });
            }
        }
        if (pieces.items.len == 0) continue;
        var first: usize = 0;
        for (pieces.items, 0..) |p, k| if (p.dist < pieces.items[first].dist) {
            first = k;
        };
        const p0 = &pieces.items[first];
        switch (mode) {
            .single_wall => {
                replace(&cur[p0.solid], tryBool(.cut, &cur[p0.solid], &p0.shape));
                try addKept(&keep[p0.solid], &p0.shape);
            },
            .first_hit => {
                if (!std.math.isFinite(depth)) {
                    replace(&cur[p0.solid], tryBool(.cut, &cur[p0.solid], &p0.shape));
                    try addKept(&keep[p0.solid], &p0.shape);
                    continue;
                }
                if (!(depth > 0)) return error.Degenerate;
                // The face moved to the contact, swept `depth` on.
                var at = try solid.translate(&face, solid.scale3(travel, p0.dist));
                defer at.deinit();
                var slab = try solid.prism(&at.s, solid.scale3(travel, depth));
                defer slab.deinit();
                for (cur, 0..) |*c, i| {
                    var gone = tryBool(.common, c, &slab) orelse continue;
                    defer gone.deinit();
                    if (!try gone.hasSolid()) continue;
                    try addKept(&keep[i], &gone);
                    replace(c, tryBool(.cut, c, &slab));
                }
            },
            .through => {
                // On until a solid not chosen stops it.
                var stop = reach;
                for (pieces.items) |p| if (chosen) |ch| {
                    if (!ch[p.solid] and p.dist < stop) stop = p.dist;
                };
                if (!(stop > 1e-9)) continue;
                var tool = try solid.prism(&face.s, solid.scale3(travel, stop));
                defer tool.deinit();
                for (cur, 0..) |*c, i| {
                    if (chosen) |ch| if (!ch[i]) continue;
                    var gone = tryBool(.common, c, &tool) orelse continue;
                    defer gone.deinit();
                    if (!try gone.hasSolid()) continue;
                    try addKept(&keep[i], &gone);
                    replace(c, tryBool(.cut, c, &tool));
                }
            },
            .follow => {
                if (!(depth > 0) or !std.math.isFinite(depth)) return error.Degenerate;
                // The contact patch: the first piece's faces on the solid's own
                // surface (not on the sweep's sides) that face the sketch.
                var on_prism: d.BRepClass3d_SolidClassifier = undefined;
                try on_prism.init(&prism.s);
                defer on_prism.deinit();
                var patch: solid.Compound = undefined;
                try patch.init();
                var patch_s = blk: {
                    errdefer patch.deinit();
                    var nfaces: usize = 0;
                    var x: solid.Explorer = undefined;
                    try x.init(&p0.shape.s, .FACE);
                    defer x.deinit();
                    var st = false;
                    while (try x.next(&st)) |pfs| {
                        const pf = solid.asFace(pfs);
                        var gf: d.BRepGProp_Face = undefined;
                        try gf.init(pf, false);
                        defer gf.deinit();
                        var b: [4]f64 = undefined;
                        try gf.Bounds(&b[0], &b[1], &b[2], &b[3]);
                        var ptn: d.gp_Pnt = undefined;
                        var nv: d.gp_Vec = undefined;
                        try gf.Normal((b[0] + b[1]) / 2, (b[2] + b[3]) / 2, &ptn, &nv);
                        const nvv = [3]f64{ nv.coord.x, nv.coord.y, nv.coord.z };
                        const mag = solid.norm3(nvv);
                        // A point inside the face (the middle of its parameter
                        // range may fall in a hole): its area's centre.
                        var gp: d.GProp_GProps = undefined;
                        try gp.init();
                        defer gp.deinit();
                        try d.BRepGProp.SurfaceProperties(pfs, &gp, false, false);
                        try on_prism.Perform(&try gp.CentreOfMass(), 1e-6);
                        if (try on_prism.asConst(d.BRepClass3d_SClassifier).State() == .ON) {
                            if (mag > 0 and @abs(solid.dot3(solid.scale3(nvv, 1 / mag), nrm)) < 1e-6) continue;
                        }
                        if (mag == 0 or solid.dot3(solid.scale3(nvv, 1 / mag), nrm) <= 1e-6) continue;
                        try patch.add(pfs);
                        nfaces += 1;
                    }
                    if (nfaces == 0) {
                        patch.deinit();
                        break :blk null;
                    }
                    break :blk patch.finish();
                };
                var ps = patch_s orelse continue;
                defer ps.deinit();
                patch_s = null;
                var sew = try d.BRepBuilderAPI_Sewing.new(1e-6, true, true, true, false);
                defer sew.release();
                try sew.get().Add(&ps.s);
                try sew.get().Perform(&pr.r);
                var thick: d.BRepOffsetAPI_MakeThickSolid = undefined;
                try thick.init();
                defer thick.deinit();
                try thick.MakeThickSolidBySimple(try sew.get().SewedShape(), if (raise) depth else -depth);
                var tool = try solid.madeBy(&thick, "thickening the contact patch");
                defer tool.deinit();
                // Thickened outward it comes inside out: turned right.
                if (try tool.volume() < 0) try tool.s.Reverse();
                try addKept(&keep[p0.solid], &tool);
                const next = if (raise) tryBool(.fuse, &cur[p0.solid], &tool) else tryBool(.cut, &cur[p0.solid], &tool);
                if (next == null) {
                    solid.why = "applying the patch";
                    return error.NotDone;
                }
                replace(&cur[p0.solid], next);
            },
        }
    }
    return .{ .out = cur, .kept = keep };
}

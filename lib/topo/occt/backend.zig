//! The topology library's OCCT backend: the set operations on 2D faces through
//! OCCT's booleans (`os_faces2d_boolean`), each result edge traced through
//! OCCT's own history (BRepTools_History, merged across the boolean and
//! the merging of coplanar faces after it) to the input edge it is a piece
//! of, and named after it: the same key, the part of the source between
//! the piece's ends.

const std = @import("std");
const c = @import("occt_shim");
const topo = @import("graven_topo");
const geom = topo.curve;

const Allocator = std.mem.Allocator;
const Face = topo.Face;
const Edge = topo.Edge;
const Wire = topo.Wire;

pub const backend: topo.Backend = .{ .run = run };

/// The shim's last error, after a failure (for a caller that reports it).
pub fn lastError() []const u8 {
    return std.mem.span(c.os_last_error());
}

/// A wire's segments as the shim takes them, one for one (an arc whole,
/// `OS_ARC`).
pub fn toSegs(a: Allocator, w: Wire) Allocator.Error![]c.os_segment {
    const out = try a.alloc(c.os_segment, w.segments.len);
    for (w.segments, out) |sg, *o| o.* = toSeg(sg);
    return out;
}

/// One segment as the shim takes it.
pub fn toSeg(s: geom.Segment) c.os_segment {
    var o: c.os_segment = .{ .kind = 0, .pts = @splat(0), .w = 0, .arc = @splat(0) };
    var buf: [4]geom.Point = undefined;
    const pts: []const geom.Point = switch (s) {
        .line => |p| blk: {
            o.kind = c.OS_LINE;
            @memcpy(buf[0..2], &p);
            break :blk buf[0..2];
        },
        .quad => |p| blk: {
            o.kind = c.OS_QUAD;
            @memcpy(buf[0..3], &p);
            break :blk buf[0..3];
        },
        .cubic => |p| blk: {
            o.kind = c.OS_CUBIC;
            @memcpy(buf[0..4], &p);
            break :blk buf[0..4];
        },
        .conic => |k| blk: {
            o.kind = c.OS_CONIC;
            o.w = k.w;
            @memcpy(buf[0..3], &k.p);
            break :blk buf[0..3];
        },
        .arc => |ar| blk: {
            o.kind = c.OS_ARC;
            o.arc = .{ ar.c.x, ar.c.y, ar.u.x, ar.u.y, ar.v.x, ar.v.y, ar.from, ar.sweep };
            @memcpy(buf[0..2], &ar.ends);
            break :blk buf[0..2];
        },
    };
    for (pts, 0..) |q, k| {
        o.pts[2 * k] = q.x;
        o.pts[2 * k + 1] = q.y;
    }
    return o;
}

fn fromSeg(o: c.os_segment) ?geom.Segment {
    const P = struct {
        fn at(x: c.os_segment, k: usize) geom.Point {
            return .{ .x = x.pts[2 * k], .y = x.pts[2 * k + 1] };
        }
    };
    return switch (o.kind) {
        c.OS_LINE => .{ .line = .{ P.at(o, 0), P.at(o, 1) } },
        c.OS_QUAD => .{ .quad = .{ P.at(o, 0), P.at(o, 1), P.at(o, 2) } },
        c.OS_CUBIC => .{ .cubic = .{ P.at(o, 0), P.at(o, 1), P.at(o, 2), P.at(o, 3) } },
        c.OS_CONIC => .{ .conic = .{ .p = .{ P.at(o, 0), P.at(o, 1), P.at(o, 2) }, .w = o.w } },
        c.OS_ARC => .{ .arc = .{
            .c = .{ .x = o.arc[0], .y = o.arc[1] },
            .u = .{ .x = o.arc[2], .y = o.arc[3] },
            .v = .{ .x = o.arc[4], .y = o.arc[5] },
            .from = o.arc[6],
            .sweep = o.arc[7],
            .ends = .{ P.at(o, 0), P.at(o, 1) },
        } },
        else => null,
    };
}

/// Faces as the shim takes them, and every input edge in its order.
fn toFaces(a: Allocator, faces: []const Face, edges: *std.ArrayList(Edge)) Allocator.Error![]c.os_face2d {
    const out = try a.alloc(c.os_face2d, faces.len);
    for (faces, out) |f, *o| {
        const ws = try a.alloc(c.os_contour, 1 + f.holes.len);
        for (ws, 0..) |*w, i| {
            const wire = if (i == 0) f.outer else f.holes[i - 1];
            const segs = try toSegs(a, wire);
            for (0..wire.len()) |k| try edges.append(a, wire.edge(k));
            w.* = .{ .segs = segs.ptr, .count = segs.len };
        }
        o.* = .{ .wires = ws.ptr, .n_wires = ws.len };
    }
    return out;
}

fn run(_: ?*anyopaque, a: Allocator, op: topo.Op, x: []const Face, y: []const Face) topo.Error![]Face {
    var inputs: std.ArrayList(Edge) = .empty;
    const fx = try toFaces(a, x, &inputs);
    const fy = try toFaces(a, y, &inputs);
    var r: c.os_faces2d = undefined;
    const code: c_int = switch (op) {
        .fuse => c.OS_FUSE,
        .cut => c.OS_CUT,
        .common => c.OS_COMMON,
    };
    if (c.os_faces2d_boolean(code, fx.ptr, fx.len, fy.ptr, fy.len, &r) != c.OS_OK) return error.Failed;
    defer c.os_faces2d_free(&r);

    return facesFrom(a, r, inputs.items);
}

/// The shim's faces as topology faces, each edge named after the input
/// edge it came from (`inputs`, by the shim's `src`), else unnamed.
fn facesFrom(a: Allocator, r: c.os_faces2d, inputs: []const Edge) topo.Error![]Face {
    const segs = r.segs[0..r.n_segs];
    const srcs = r.src[0..r.n_segs];
    const wire_first = r.wire_first[0..r.n_wires];
    const face_first = r.face_first[0..r.n_faces];
    const wires = try a.alloc(Wire, r.n_wires);
    for (wires, 0..) |*w, wi| {
        const lo = wire_first[wi];
        const hi = if (wi + 1 < wire_first.len) wire_first[wi + 1] else segs.len;
        const es = try a.alloc(Edge, hi - lo);
        for (es, segs[lo..hi], srcs[lo..hi]) |*e, s, src| {
            const curve = fromSeg(s) orelse return error.Failed;
            e.* = .{ .curve = curve, .name = if (src < 0) topo.Name.none else named(inputs[@intCast(src)], curve) };
        }
        // Joined exactly (OCCT's ends agree within its tolerance).
        for (es[1..], 1..) |*e, k| topo.setEnds(&e.curve, es[k - 1].end(), e.end());
        if (es.len > 0) topo.setEnds(&es[es.len - 1].curve, es[es.len - 1].start(), es[0].start());
        w.* = Wire.init(a, es) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotJoined => unreachable,
        };
    }
    const out = try a.alloc(Face, r.n_faces);
    for (out, 0..) |*f, fi| {
        const lo = face_first[fi];
        const hi = if (fi + 1 < face_first.len) face_first[fi + 1] else wires.len;
        f.* = try Face.init(a, wires[lo], wires[lo + 1 .. hi]);
    }
    return out;
}

/// A plane in space: its origin, its x direction (u in it) and its normal
/// (v = normal × u). Its 2D geometry is drawn in (u, v).
pub const Plane = struct {
    o: [3]f64,
    x: [3]f64,
    n: [3]f64,

    pub const xy: Plane = .{ .o = .{ 0, 0, 0 }, .x = .{ 1, 0, 0 }, .n = .{ 0, 0, 1 } };

    fn c_(p: Plane) c.os_plane {
        return .{ .o = p.o, .x = p.x, .n = p.n };
    }
};

/// The exact section of solid `s` by `plane`: its faces in the plane's
/// (u, v), lines and arcs kept whole (other curves as Béziers within
/// 1e-4 mm); none when the plane misses it.
pub fn section(a: Allocator, s: *const c.os_solid, plane: Plane) topo.Error![]Face {
    var r: c.os_faces2d = undefined;
    const pl = plane.c_();
    if (c.os_solid_section(s, &pl, &r) != c.OS_OK) return error.Failed;
    defer c.os_faces2d_free(&r);
    return facesFrom(a, r, &.{});
}

/// `faces`, drawn on `plane`, swept along its normal from `d0` to `d1`
/// (infinite: through all) and cut out of `s`: 2D geometry projected into
/// 3D as a cut. Free the result with `c.os_solid_free`.
pub fn cutFaces(a: Allocator, s: *const c.os_solid, plane: Plane, faces: []const Face, d0: f64, d1: f64) topo.Error!*c.os_solid {
    var ignored: std.ArrayList(Edge) = .empty;
    const fs = try toFaces(a, faces, &ignored);
    const pl = plane.c_();
    var out: ?*c.os_solid = null;
    if (c.os_solid_cut_faces(s, &pl, fs.ptr, fs.len, d0, d1, &out) != c.OS_OK) return error.Failed;
    return out.?;
}

/// How a projection goes on once it meets a shell (`c.os_solids_project`).
pub const ProjectMode = enum(c_int) { first_hit = 0, through = 1, single_wall = 2, follow = 3 };
pub const Projected = struct {
    /// Each solid after (free each with `c.os_solid_free`).
    out: []*c.os_solid,
    /// What was cut out of each (or built onto it), null where nothing.
    kept: []?*c.os_solid,
};

/// `faces`, drawn on `plane`, projected into `solids` against its normal
/// as `mode` says (`depth` mm: a first-hit pocket's or the patch's; inf:
/// through the first piece; `raise`: built out, following the surface);
/// `chosen` (through: the solids it passes through; null: all).
pub fn project(a: Allocator, solids: []const *c.os_solid, chosen: ?[]const bool, plane: Plane, faces: []const Face, mode: ProjectMode, depth: f64, raise: bool) topo.Error!Projected {
    var ignored: std.ArrayList(Edge) = .empty;
    const fs = try toFaces(a, faces, &ignored);
    const pl = plane.c_();
    const ch: ?[]c_int = if (chosen) |cs| blk: {
        const v = try a.alloc(c_int, cs.len);
        for (v, cs) |*d, b| d.* = @intFromBool(b);
        break :blk v;
    } else null;
    const out = try a.alloc(?*c.os_solid, solids.len);
    const kept = try a.alloc(?*c.os_solid, solids.len);
    const how: c.os_project = .{ .mode = @intFromEnum(mode), .depth = depth, .raise = @intFromBool(raise) };
    if (c.os_solids_project(@ptrCast(solids.ptr), if (ch) |v| v.ptr else null, solids.len, &pl, fs.ptr, fs.len, &how, out.ptr, kept.ptr) != c.OS_OK) return error.Failed;
    const res = try a.alloc(*c.os_solid, solids.len);
    for (res, out) |*d, o| d.* = o.?;
    return .{ .out = res, .kept = kept };
}

/// A piece's name: its source's key, the part of the source between the
/// piece's ends (their parameters on the source's curve).
fn named(src: Edge, piece: geom.Segment) topo.Name {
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

/// A profile face swept along a spine wire in the plane (`os_solid_sweep`:
/// u to the right of the spine's way, outward round a counter-clockwise
/// one, v up), as a solid. Lines and circular arcs, joined tangentially;
/// anything else is refused (`lastError` says why). Free with
/// `c.os_solid_free`.
pub fn sweep(a: Allocator, profile: Face, spine: Wire) topo.Error!*c.os_solid {
    var ignored: std.ArrayList(Edge) = .empty;
    const pf = try toFaces(a, &.{profile}, &ignored);
    const segs = try toSegs(a, spine);
    const sp: c.os_contour = .{ .segs = segs.ptr, .count = segs.len };
    var out: ?*c.os_solid = null;
    if (c.os_solid_sweep(&pf[0], &sp, &out) != c.OS_OK) return error.Failed;
    return out.?;
}

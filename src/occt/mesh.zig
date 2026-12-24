//! Shapes for drawing and picking: OCCT's mesher (BRepMesh) into triangles
//! and feature edges, a shape's faces described (surface kind, area,
//! centroid, normal, boundary polylines), and STEP files read in.

const std = @import("std");
const solid = @import("solid.zig");
const d = solid.d;

const Allocator = std.mem.Allocator;
const Shape = solid.Shape;
pub const Error = solid.Error || Allocator.Error || error{
    /// The file could not be read, or held no shape.
    BadFile,
};

var silenced = std.atomic.Value(bool).init(false);

/// Libraries never write to the console: OCCT's default stdout printer
/// dropped, once.
pub fn silence() void {
    if (silenced.swap(true, .acq_rel)) return;
    const m = d.Message.DefaultMessenger() catch return;
    const t = d.Message_PrinterOStream.get_type_descriptor() catch return;
    if (m.ptr) |p| _ = p.RemovePrinters(t) catch {};
}

/// A shape's surface as triangles: `xyz` 3 floats a vertex, `idx` 3 a
/// triangle, each face's wound with its outward side counter-clockwise;
/// `edges` 2 vertex indices a segment: every edge where faces meet at a
/// crease (not tangent within 20°), each once, seams left out.
pub const Mesh = struct {
    xyz: []f32,
    idx: []u32,
    edges: []u32,

    pub fn deinit(m: Mesh, a: Allocator) void {
        a.free(m.xyz);
        a.free(m.idx);
        a.free(m.edges);
    }
};

/// `s` meshed within `deflection` mm and `angle` radians of its exact
/// surface.
pub fn mesh(a: Allocator, s: *const Shape, deflection: f64, angle: f64) Error!Mesh {
    silence();
    var mesher: d.BRepMesh_IncrementalMesh = undefined;
    try mesher.init(&s.s, deflection, false, angle, true);
    defer mesher.deinit();
    if (!try mesher.as(d.BRepMesh_DiscretRoot).IsDone()) {
        solid.why = "meshing";
        return error.NotDone;
    }
    // Edges where faces meet tangentially (a curve's facets) marked smooth,
    // so only creases are drawn as lines.
    try d.BRepLib.EncodeRegularity(&s.s, 0.3490658503988659);
    var edge_faces: d.IndexedDataMapOfShapeListOfShape = undefined;
    try edge_faces.init();
    defer edge_faces.deinit();
    try d.TopExp.MapShapesAndAncestors(&s.s, .EDGE, .FACE, &edge_faces);
    var all_edges: solid.ShapeMap = undefined;
    try all_edges.of(&s.s, .EDGE);
    defer all_edges.deinit();
    const done = try a.alloc(bool, all_edges.count() + 1);
    defer a.free(done);
    @memset(done, false);

    var xyz: std.ArrayList(f32) = .empty;
    errdefer xyz.deinit(a);
    var idx: std.ArrayList(u32) = .empty;
    errdefer idx.deinit(a);
    var edges: std.ArrayList(u32) = .empty;
    errdefer edges.deinit(a);

    var fx: solid.Explorer = undefined;
    try fx.init(&s.s, .FACE);
    defer fx.deinit();
    var st = false;
    while (try fx.next(&st)) |fs| {
        const face = solid.asFace(fs);
        var loc: d.TopLoc_Location = undefined;
        loc.init();
        defer loc.deinit();
        const tri_h = try d.BRep_Tool.Triangulation(face, &loc, 0);
        const tri = tri_h.ptr orelse continue;
        const tr = try loc.Transformation();
        const base: u32 = @intCast(xyz.items.len / 3);
        const nn = try tri.NbNodes();
        var i: c_int = 1;
        while (i <= nn) : (i += 1) {
            const p = apply(tr, try tri.Node(i));
            try xyz.appendSlice(a, &.{ @floatCast(p[0]), @floatCast(p[1]), @floatCast(p[2]) });
        }
        const reversed = try fs.Orientation() == .REVERSED;
        const nt = try tri.NbTriangles();
        i = 1;
        while (i <= nt) : (i += 1) {
            const t = (try tri.Triangle(i)).myNodes;
            const b: c_int = if (reversed) t[2] else t[1];
            const c: c_int = if (reversed) t[1] else t[2];
            try idx.appendSlice(a, &.{ base + @as(u32, @intCast(t[0] - 1)), base + @as(u32, @intCast(b - 1)), base + @as(u32, @intCast(c - 1)) });
        }
        var ex: solid.Explorer = undefined;
        try ex.init(fs, .EDGE);
        defer ex.deinit();
        var st2 = false;
        while (try ex.next(&st2)) |es| {
            const edge = solid.asEdge(es);
            if (try d.BRep_Tool.Degenerated(edge) or try d.BRep_Tool.IsClosed(edge, face)) continue;
            const k = try edge_faces.FindIndex(es);
            if (k > 0) {
                const fl = try edge_faces.FindFromIndex(k);
                if (fl.asConst(d.NCollection_BaseList).Extent() == 2) {
                    const f1 = solid.asFace(try fl.First());
                    const f2 = solid.asFace(try fl.Last());
                    if (try d.BRep_Tool.HasContinuity(edge, f1, f2) and try d.BRep_Tool.Continuity(edge, f1, f2) != .C0) continue;
                }
            }
            const ei = try all_edges.index(es);
            if (ei == 0 or done[ei]) continue;
            done[ei] = true;
            const pol = (try d.BRep_Tool.PolygonOnTriangulation(edge, tri_h, &loc)).ptr orelse continue;
            const n = try pol.NbNodes();
            var j: c_int = 1;
            while (j < n) : (j += 1) {
                try edges.append(a, base + @as(u32, @intCast(try pol.Node(j) - 1)));
                try edges.append(a, base + @as(u32, @intCast(try pol.Node(j + 1) - 1)));
            }
        }
    }
    return .{ .xyz = try xyz.toOwnedSlice(a), .idx = try idx.toOwnedSlice(a), .edges = try edges.toOwnedSlice(a) };
}

/// p moved by t (gp_Trsf::Transforms: scale · matrix · p + translation).
fn apply(t: *const d.gp_Trsf, p: d.gp_Pnt) [3]f64 {
    const m = t.matrix.myMat;
    const v = [3]f64{ p.coord.x, p.coord.y, p.coord.z };
    var out: [3]f64 = undefined;
    for (0..3) |r| out[r] = t.scale * (m[r][0] * v[0] + m[r][1] * v[1] + m[r][2] * v[2]);
    return .{ out[0] + t.loc.x, out[1] + t.loc.y, out[2] + t.loc.z };
}

pub const Surface = enum { plane, cylinder, cone, sphere, torus, bspline, other };

/// One face of a shape, for picking and projecting.
pub const FaceInfo = struct {
    surface: Surface,
    area: f64,
    centroid: [3]f64,
    /// Outward, at the middle of its parameter range (zero if undefined).
    normal: [3]f64,
    /// Its boundary edges as polylines, in `Faces.polys`.
    first_poly: usize,
    n_polys: usize,
};

pub const Faces = struct {
    faces: []FaceInfo,
    /// Each polyline: its first point and count in `pts`.
    polys: [][2]usize,
    pts: [][3]f64,

    pub fn deinit(f: Faces, a: Allocator) void {
        a.free(f.faces);
        a.free(f.polys);
        a.free(f.pts);
    }
};

fn p3(p: d.gp_Pnt) [3]f64 {
    return .{ p.coord.x, p.coord.y, p.coord.z };
}

/// A shape's faces: surface kind, area, centroid and normal, and their
/// boundary edges as polylines within `deflection` mm of the exact curves.
pub fn faces(a: Allocator, s: *const Shape, deflection: f64) Error!Faces {
    silence();
    var infos: std.ArrayList(FaceInfo) = .empty;
    errdefer infos.deinit(a);
    var polys: std.ArrayList([2]usize) = .empty;
    errdefer polys.deinit(a);
    var pts: std.ArrayList([3]f64) = .empty;
    errdefer pts.deinit(a);

    var fx: solid.Explorer = undefined;
    try fx.init(&s.s, .FACE);
    defer fx.deinit();
    var st = false;
    while (try fx.next(&st)) |fs| {
        const face = solid.asFace(fs);
        var surf: d.BRepAdaptor_Surface = undefined;
        try surf.init(face, true);
        defer surf.deinit();
        var fi: FaceInfo = .{ .surface = switch (try surf.asConst(d.Adaptor3d_Surface).GetType()) {
            .Plane => .plane,
            .Cylinder => .cylinder,
            .Cone => .cone,
            .Sphere => .sphere,
            .Torus => .torus,
            .BSplineSurface, .BezierSurface => .bspline,
            else => .other,
        }, .area = 0, .centroid = .{ 0, 0, 0 }, .normal = .{ 0, 0, 0 }, .first_poly = polys.items.len, .n_polys = 0 };
        var props: d.GProp_GProps = undefined;
        try props.init();
        defer props.deinit();
        try d.BRepGProp.SurfaceProperties(fs, &props, false, false);
        fi.area = try props.Mass();
        fi.centroid = p3(try props.CentreOfMass());
        var uv: [4]f64 = undefined;
        try d.BRepTools.UVBounds(face, &uv[0], &uv[1], &uv[2], &uv[3]);
        var sl: d.BRepLProp_SLProps = undefined;
        try sl.init(&surf, (uv[0] + uv[1]) / 2, (uv[2] + uv[3]) / 2, 1, 1e-7);
        defer sl.deinit();
        if (try sl.IsNormalDefined()) {
            const n = (try sl.Normal()).coord;
            const k: f64 = if (try fs.Orientation() == .REVERSED) -1 else 1;
            fi.normal = .{ k * n.x, k * n.y, k * n.z };
        }
        var ex: solid.Explorer = undefined;
        try ex.init(fs, .EDGE);
        defer ex.deinit();
        var st2 = false;
        while (try ex.next(&st2)) |es| {
            const edge = solid.asEdge(es);
            if (try d.BRep_Tool.Degenerated(edge)) continue;
            var curve: d.BRepAdaptor_Curve = undefined;
            try curve.init(edge);
            defer curve.deinit();
            const c = curve.asConst(d.Adaptor3d_Curve);
            const first = pts.items.len;
            if (try c.GetType() == .Line) {
                try pts.append(a, p3(try c.Value(try c.FirstParameter())));
                try pts.append(a, p3(try c.Value(try c.LastParameter())));
            } else {
                var q: d.GCPnts_QuasiUniformDeflection = undefined;
                try q.init(c, deflection, .C1);
                defer q.deinit();
                if (!try q.IsDone()) continue;
                const n = try q.NbPoints();
                var i: c_int = 1;
                while (i <= n) : (i += 1) try pts.append(a, p3(try q.Value(i)));
            }
            const n = pts.items.len - first;
            if (n >= 2) try polys.append(a, .{ first, n }) else pts.shrinkRetainingCapacity(first);
        }
        fi.n_polys = polys.items.len - fi.first_poly;
        try infos.append(a, fi);
    }
    return .{ .faces = try infos.toOwnedSlice(a), .polys = try polys.toOwnedSlice(a), .pts = try pts.toOwnedSlice(a) };
}

/// The shape a STEP file holds (every root, as one compound), its length
/// unit converted to mm.
pub fn readStep(path: [:0]const u8) Error!Shape {
    silence();
    var r: d.STEPControl_Reader = undefined;
    {
        solid.setup.lock();
        defer solid.setup.unlock();
        try r.init();
        _ = try d.Interface_Static.SetCVal("xstep.cascade.unit", "MM");
    }
    defer r.deinit();
    const x = r.as(d.XSControl_Reader);
    if (try x.ReadFile(path.ptr) != .RetDone) return error.BadFile;
    var pr: solid.Progress = undefined;
    try pr.init();
    defer pr.deinit();
    if (try x.TransferRoots(&pr.r) == 0) return error.BadFile;
    var s = try x.OneShape();
    if (try s.IsNull()) {
        s.deinit();
        return error.BadFile;
    }
    return .{ .s = s };
}

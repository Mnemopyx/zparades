const std = @import("std");
const c = @import("occt_shim");
const topo = @import("graven_topo");
const occt_topo = @import("occt_topo");
const solid = @import("occt_solid");
const engine = @import("occt_engine");

fn line(x0: f64, y0: f64, x1: f64, y1: f64) c.os_segment {
    return .{ .kind = c.OS_LINE, .pts = .{ x0, y0, x1, y1, 0, 0, 0, 0 }, .w = 0, .arc = @splat(0) };
}

/// A square from (x0, y0), `side` across, counter-clockwise.
fn square(x0: f64, y0: f64, side: f64) [4]c.os_segment {
    const x1 = x0 + side;
    const y1 = y0 + side;
    return .{ line(x0, y0, x1, y0), line(x1, y0, x1, y1), line(x1, y1, x0, y1), line(x0, y1, x0, y0) };
}

/// A circle as four exact conic quarter arcs.
fn circle(cx: f64, cy: f64, r: f64) [4]c.os_segment {
    const w = @sqrt(0.5); // cos 45 degrees: a quarter turn
    const p = [5][2]f64{ .{ cx + r, cy }, .{ cx, cy + r }, .{ cx - r, cy }, .{ cx, cy - r }, .{ cx + r, cy } };
    const k = [4][2]f64{ .{ cx + r, cy + r }, .{ cx - r, cy + r }, .{ cx - r, cy - r }, .{ cx + r, cy - r } };
    var out: [4]c.os_segment = undefined;
    for (0..4) |i| out[i] = .{ .kind = c.OS_CONIC, .pts = .{ p[i][0], p[i][1], k[i][0], k[i][1], p[i + 1][0], p[i + 1][1], 0, 0 }, .w = w, .arc = @splat(0) };
    return out;
}

fn contour(segs: []const c.os_segment) c.os_contour {
    return .{ .segs = segs.ptr, .count = segs.len };
}

fn extrude(contours: []const c.os_contour, z0: f64, z1: f64) !*c.os_solid {
    var s: ?*c.os_solid = null;
    try check(c.os_solid_extrude(contours.ptr, contours.len, z0, z1, &s));
    return s.?;
}

/// Its volume, checked against `expected` and for validity.
fn expectSolid(name: []const u8, s: *const c.os_solid, expected: f64) !void {
    var v: f64 = 0;
    var valid: c_int = 0;
    try check(c.os_solid_props(s, &v, &valid));
    std.debug.print("{s}: volume {d:.9} (expected {d:.9}, diff {e}), valid {d}\n", .{ name, v, expected, v - expected, valid });
    if (@abs(v - expected) > 1e-6) return error.VolumeMismatch;
    if (valid != 1) return error.InvalidSolid;
}

/// Colour FDM in miniature: a plate with an exact round hole, and an "O"
/// legend inlaid in its top, cut out of the plate, so the two solids fill
/// the part exactly and do not overlap; and even-odd nesting three deep.
fn solids(d: *c.os_doc) !void {
    const pi: f64 = std.math.pi;
    // The plate: 20 x 10 x 2 with a hole of radius 2.
    const plate = [_]c.os_segment{ line(0, 0, 20, 0), line(20, 0, 20, 10), line(20, 10, 0, 10), line(0, 10, 0, 0) };
    const hole = circle(5, 5, 2);
    const body = try extrude(&.{ contour(&plate), contour(&hole) }, 0, 2);
    defer c.os_solid_free(body);
    const body_v = (200 - pi * 4) * 2;
    try expectSolid("plate", body, body_v);

    // The legend: an "O", a 4 mm square with a 2 mm counter, 0.6 mm deep.
    const o_out = square(12, 3, 4);
    const o_in = square(13, 4, 2);
    const legend = try extrude(&.{ contour(&o_out), contour(&o_in) }, 1.4, 2);
    defer c.os_solid_free(legend);
    try expectSolid("legend", legend, 12 * 0.6);

    // The plate with the legend cut out: together they are the plate.
    var cut: ?*c.os_solid = null;
    try check(c.os_solid_cut(body, legend, &cut));
    defer c.os_solid_free(cut);
    try expectSolid("plate less legend", cut.?, body_v - 12 * 0.6);
    var overlap: ?*c.os_solid = null;
    try check(c.os_solid_common(cut.?, legend, &overlap));
    defer c.os_solid_free(overlap);
    var ov: f64 = 0;
    try check(c.os_solid_props(overlap.?, &ov, null));
    std.debug.print("overlap: volume {e}\n", .{ov});
    if (@abs(ov) > 1e-9) return error.SolidsOverlap;

    // Three deep: an outline, a hole in it, an island in the hole.
    const a = square(0, 20, 10);
    const b = square(2, 22, 6);
    const isl = square(4, 24, 2);
    const nested = try extrude(&.{ contour(&isl), contour(&a), contour(&b) }, 0, 1);
    defer c.os_solid_free(nested);
    try expectSolid("outline, hole, island", nested, 100 - 36 + 4);

    // Bad sweep: refused.
    if (c.os_solid_extrude(&[_]c.os_contour{contour(&plate)}, 1, 2, 2, null) == c.OS_OK) return error.ExpectedFailure;

    try check(c.os_doc_add_solid(d, "plate (white)", &[3]f64{ 1, 1, 1 }, cut.?));
    try check(c.os_doc_add_solid(d, "legend (gold)", &[3]f64{ 0.85, 0.65, 0.13 }, legend));
}

fn check(rc: c_int) !void {
    if (rc != c.OS_OK) {
        std.debug.print("shim error: {s}\n", .{std.mem.span(c.os_last_error())});
        return error.Occt;
    }
}

fn addFace(doc: *c.os_doc, name: [*:0]const u8, rgb: [3]f64, contours: []const c.os_contour, expected: f64) !void {
    var area: f64 = 0;
    try check(c.os_doc_add_face(doc, name, &rgb, contours.ptr, contours.len, &area));
    std.debug.print("{s}: area {d:.9} (expected {d:.9}, diff {e})\n", .{ name, area, expected, area - expected });
    if (@abs(area - expected) > 1e-7) return error.AreaMismatch;
}

/// A 10 x 10 x 2 block meshed: two triangles a face, each wound with its
/// outside counter-clockwise (its normal pointing out of the block).
fn meshed() !void {
    const sq = [_]c.os_segment{ line(0, 0, 10, 0), line(10, 0, 10, 10), line(10, 10, 0, 10), line(0, 10, 0, 0) };
    const block = try extrude(&.{contour(&sq)}, 0, 2);
    defer c.os_solid_free(block);
    var m: c.os_mesh = undefined;
    try check(c.os_solid_mesh(block, 0.01, 0.3, &m));
    defer c.os_mesh_free(&m);
    if (m.n_tris != 12) return error.WrongTriangleCount;
    for (0..m.n_tris) |t| {
        var p: [3][3]f64 = undefined;
        for (0..3) |k| {
            const v = m.idx[3 * t + k];
            p[k] = .{ m.xyz[3 * v], m.xyz[3 * v + 1], m.xyz[3 * v + 2] };
        }
        const e1 = [3]f64{ p[1][0] - p[0][0], p[1][1] - p[0][1], p[1][2] - p[0][2] };
        const e2 = [3]f64{ p[2][0] - p[0][0], p[2][1] - p[0][1], p[2][2] - p[0][2] };
        const n = [3]f64{ e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0] };
        // Outward: away from the block's middle (5, 5, 1).
        const mid = [3]f64{ (p[0][0] + p[1][0] + p[2][0]) / 3 - 5, (p[0][1] + p[1][1] + p[2][1]) / 3 - 5, (p[0][2] + p[1][2] + p[2][2]) / 3 - 1 };
        if (n[0] * mid[0] + n[1] * mid[1] + n[2] * mid[2] <= 0) return error.InwardTriangle;
    }
    std.debug.print("block meshed: {d} triangles, all facing out\n", .{m.n_tris});
}

pub fn main() !void {
    try direct();
    try blocks();
    try topoBackends();
    try sweeps();
    try sections();
    try projections();
    try meshed();
    var doc: ?*c.os_doc = null;
    try check(c.os_doc_new(&doc));
    defer c.os_doc_free(doc);
    const d = doc.?;

    // 10 x 10 square with a 4 x 4 hole; the hole runs the same direction on purpose.
    const outer = [_]c.os_segment{ line(0, 0, 10, 0), line(10, 0, 10, 10), line(10, 10, 0, 10), line(0, 10, 0, 0) };
    const hole = [_]c.os_segment{ line(3, 3, 7, 3), line(7, 3, 7, 7), line(7, 7, 3, 7), line(3, 7, 3, 3) };
    try addFace(d, "white: square with hole", .{ 1, 1, 1 }, &.{
        .{ .segs = &outer, .count = outer.len },
        .{ .segs = &hole, .count = hole.len },
    }, 84.0);

    // Cubic "D": exact area 48.
    const dshape = [_]c.os_segment{
        .{ .kind = c.OS_CUBIC, .pts = .{ 0, 0, 8, 0, 8, 10, 0, 10 }, .w = 0, .arc = @splat(0) },
        line(0, 10, 0, 0),
    };
    try addFace(d, "gold: cubic D", .{ 0.85, 0.65, 0.13 }, &.{.{ .segs = &dshape, .count = dshape.len }}, 48.0);

    // Quadratic arch: exact area 100/3.
    const arch = [_]c.os_segment{
        .{ .kind = c.OS_QUAD, .pts = .{ 0, 0, 5, 10, 10, 0, 0, 0 }, .w = 0, .arc = @splat(0) },
        line(10, 0, 0, 0),
    };
    try addFace(d, "blue: quadratic arch", .{ 0.2, 0.4, 0.8 }, &.{.{ .segs = &arch, .count = arch.len }}, 100.0 / 3.0);

    // Error path: a zero-length edge must come back as an error, not a crash.
    const bad = [_]c.os_segment{line(1, 1, 1, 1)};
    const rc = c.os_doc_add_face(d, "bad", &[3]f64{ 0, 0, 0 }, &[_]c.os_contour{.{ .segs = &bad, .count = 1 }}, 1, null);
    std.debug.print("degenerate input -> rc={d}, message: {s}\n", .{ rc, std.mem.span(c.os_last_error()) });
    if (rc == c.OS_OK) return error.ExpectedFailure;

    try check(c.os_doc_write_step(d, "legend_test.step"));
    std.debug.print("wrote legend_test.step\n", .{});

    // Solids, in a document of their own.
    var sdoc: ?*c.os_doc = null;
    try check(c.os_doc_new(&sdoc));
    defer c.os_doc_free(sdoc);
    try solids(sdoc.?);
    try check(c.os_doc_write_step(sdoc.?, "fdm_test.step"));
    std.debug.print("wrote fdm_test.step\n", .{});
    // The same parts for other programs, named and coloured.
    try check(c.os_doc_write_gltf(sdoc.?, "fdm_test.glb", 0.05, 1));
    try check(c.os_doc_write_gltf(sdoc.?, "fdm_test.gltf", 0.05, 0));
    try check(c.os_doc_write_obj(sdoc.?, "fdm_test.obj", 0.05));
    inline for (.{ "fdm_test.glb", "fdm_test.gltf", "fdm_test.bin", "fdm_test.obj", "fdm_test.mtl" }) |f| {
        const st = std.Io.Dir.cwd().statFile(std.Options.debug_io, f, .{}) catch {
            std.debug.print("{s}: not written\n", .{f});
            return error.NotWritten;
        };
        if (st.size == 0) return error.NotWritten;
        std.debug.print("wrote {s} ({d} bytes)\n", .{ f, st.size });
    }
    try pipes();
    try rounded();
}

/// Sweeps along spines only OCCT's general pipe takes: a Bezier S-curve
/// (open) and a closed ellipse made of conics, a 2 x 3 profile centred on
/// the spine, so the volume is its area times the spine's length.
fn pipes() !void {
    const prof = [_]c.os_segment{ line(-1, 0, 1, 0), line(1, 0, 1, 3), line(1, 3, -1, 3), line(-1, 3, -1, 0) };
    const pw = [_]c.os_contour{contour(&prof)};
    const pf: c.os_face2d = .{ .wires = &pw, .n_wires = 1 };
    const s_curve = [_]c.os_segment{.{ .kind = c.OS_CUBIC, .pts = .{ 0, 0, 20, 0, 20, 20, 40, 20 }, .w = 0, .arc = @splat(0) }};
    var len: f64 = 0;
    {
        const n = 20000;
        var prev = [2]f64{ 0, 0 };
        for (1..n + 1) |i| {
            const t: f64 = @as(f64, @floatFromInt(i)) / n;
            const u = 1 - t;
            const x = 3 * u * u * t * 20 + 3 * u * t * t * 20 + t * t * t * 40;
            const y = 3 * u * t * t * 20 + t * t * t * 20;
            len += std.math.hypot(x - prev[0], y - prev[1]);
            prev = .{ x, y };
        }
    }
    var s: ?*c.os_solid = null;
    try check(c.os_solid_sweep(&pf, &contour(&s_curve), &s));
    defer c.os_solid_free(s);
    try expectNear("sweep along a Bezier", s.?, 6 * len, 1e-3);

    // An ellipse 30 x 20 as four conic quarters (weight 1/sqrt 2).
    const w = std.math.sqrt1_2;
    const ell = [_]c.os_segment{
        .{ .kind = c.OS_CONIC, .pts = .{ 15, 0, 15, 10, 0, 10, 0, 0 }, .w = w, .arc = @splat(0) },
        .{ .kind = c.OS_CONIC, .pts = .{ 0, 10, -15, 10, -15, 0, 0, 0 }, .w = w, .arc = @splat(0) },
        .{ .kind = c.OS_CONIC, .pts = .{ -15, 0, -15, -10, 0, -10, 0, 0 }, .w = w, .arc = @splat(0) },
        .{ .kind = c.OS_CONIC, .pts = .{ 0, -10, 15, -10, 15, 0, 0, 0 }, .w = w, .arc = @splat(0) },
    };
    // Ramanujan's perimeter of an ellipse, a 15, b 10.
    const a_: f64 = 15;
    const b_: f64 = 10;
    const h = (a_ - b_) * (a_ - b_) / ((a_ + b_) * (a_ + b_));
    const perim = std.math.pi * (a_ + b_) * (1 + 3 * h / (10 + std.math.sqrt(4 - 3 * h)));
    var e: ?*c.os_solid = null;
    try check(c.os_solid_sweep(&pf, &contour(&ell), &e));
    defer c.os_solid_free(e);
    try expectNear("sweep round an ellipse", e.?, 6 * perim, 1e-3);
}

/// Its volume within `rel` of `expected`, and valid.
fn expectNear(name: []const u8, s: *const c.os_solid, expected: f64, rel: f64) !void {
    var v: f64 = 0;
    var valid: c_int = 0;
    try check(c.os_solid_props(s, &v, &valid));
    std.debug.print("{s}: volume {d:.6} (expected {d:.6}, rel {e}), valid {d}\n", .{ name, v, expected, (v - expected) / expected, valid });
    if (@abs(v - expected) > rel * expected) return error.VolumeMismatch;
    if (valid != 1) return error.InvalidSolid;
}

/// A 10 x 10 x 2 block's four upright edges filleted (r 1) and chamfered
/// (1), picked from os_solid_edges as the edges that run up.
fn rounded() !void {
    const sq = [_]c.os_segment{ line(0, 0, 10, 0), line(10, 0, 10, 10), line(10, 10, 0, 10), line(0, 10, 0, 0) };
    const block = try extrude(&.{contour(&sq)}, 0, 2);
    defer c.os_solid_free(block);
    var info: [*c]c.os_edge_info = undefined;
    var n: usize = 0;
    try check(c.os_solid_edges(block, &info, &n));
    defer c.os_mem_free(info);
    var up: [4]c_uint = undefined;
    var k: usize = 0;
    for (0..n) |i| {
        const ed = info[i];
        if (@abs(ed.a[0] - ed.b[0]) < 1e-9 and @abs(ed.a[1] - ed.b[1]) < 1e-9 and k < 4) {
            up[k] = @intCast(i);
            k += 1;
        }
    }
    if (n != 12 or k != 4) return error.WrongEdges;
    var f: ?*c.os_solid = null;
    try check(c.os_solid_fillet(block, &up, 4, 1, &f));
    defer c.os_solid_free(f);
    try expectSolid("block filleted", f.?, 200 - 4 * (1 - std.math.pi / 4.0) * 2);
    var ch: ?*c.os_solid = null;
    try check(c.os_solid_chamfer(block, &up, 4, 1, &ch));
    defer c.os_solid_free(ch);
    try expectSolid("block chamfered", ch.?, 200 - 4 * 0.5 * 2);
    // Too large: refused, not a crash.
    var big: ?*c.os_solid = null;
    if (c.os_solid_fillet(block, &up, 4, 6, &big) == c.OS_OK) {
        c.os_solid_free(big);
        return error.ExpectedFailure;
    }
    std.debug.print("fillet too large -> {s}\n", .{std.mem.span(c.os_last_error())});
}

// lib/topo's two backends, Graven's exact geometry and OCCT, on the same
// faces: the same areas, and every result edge named after its source.

fn tp(x: f64, y: f64) topo.Point {
    return .{ .x = x, .y = y };
}

fn tRect(a: std.mem.Allocator, x0: f64, y0: f64, x1: f64, y1: f64, key: u64) !topo.Face {
    const es = try a.alloc(topo.Edge, 4);
    es[0] = .line(tp(x0, y0), tp(x1, y0), .{ .key = key });
    es[1] = .line(tp(x1, y0), tp(x1, y1), .{ .key = key + 1 });
    es[2] = .line(tp(x1, y1), tp(x0, y1), .{ .key = key + 2 });
    es[3] = .line(tp(x0, y1), tp(x0, y0), .{ .key = key + 3 });
    return topo.Face.init(a, try topo.Wire.init(a, es), &.{});
}

fn tCircle(a: std.mem.Allocator, cx: f64, cy: f64, r: f64, key: u64) !topo.Face {
    var es: std.ArrayList(topo.Edge) = .empty;
    try es.append(a, topo.Edge.arc(tp(cx, cy), r, 0, 2 * std.math.pi, .{ .key = key }));
    return topo.Face.init(a, try topo.Wire.init(a, es.items), &.{});
}

fn facesArea(fs: []const topo.Face) f64 {
    var s: f64 = 0;
    for (fs) |f| s += f.area();
    return s;
}

/// Each key's covered share (|t1 - t0| summed), over every edge.
fn coverage(a: std.mem.Allocator, fs: []const topo.Face) !std.AutoArrayHashMapUnmanaged(u64, f64) {
    var m: std.AutoArrayHashMapUnmanaged(u64, f64) = .empty;
    for (fs) |f| for (try f.edges(a)) |e| {
        const g = try m.getOrPut(a, e.name.key);
        if (!g.found_existing) g.value_ptr.* = 0;
        g.value_ptr.* += @abs(e.name.t1 - e.name.t0);
    };
    return m;
}

fn topoBackends() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sq_a = try tRect(a, 0, 0, 4, 4, 100);
    const sq_b = try tRect(a, 2, 2, 6, 6, 200);
    const plate = try tRect(a, 0, 0, 10, 10, 1);
    const disc_in = try tCircle(a, 5, 5, 2, 50);
    const disc_edge = try tCircle(a, 10, 5, 2, 60);
    const Case = struct { name: []const u8, op: topo.Op, x: topo.Face, y: topo.Face, area: f64 };
    const cases = [_]Case{
        .{ .name = "squares fused", .op = .fuse, .x = sq_a, .y = sq_b, .area = 28 },
        .{ .name = "squares cut", .op = .cut, .x = sq_a, .y = sq_b, .area = 12 },
        .{ .name = "squares common", .op = .common, .x = sq_a, .y = sq_b, .area = 4 },
        .{ .name = "disc cut from plate", .op = .cut, .x = plate, .y = disc_in, .area = 100 - std.math.pi * 4 },
        .{ .name = "disc fused across edge", .op = .fuse, .x = plate, .y = disc_edge, .area = 100 + std.math.pi * 2 },
    };
    for (cases) |cs| {
        var got: [2][]topo.Face = undefined;
        for ([_]topo.Backend{ topo.exact.backend, occt_topo.backend }, 0..) |be, i| {
            got[i] = be.run(be.ctx, a, cs.op, &.{cs.x}, &.{cs.y}) catch |e| {
                std.debug.print("topo {s}: backend {d} failed: {s} {s}\n", .{ cs.name, i, @errorName(e), if (i == 1) occt_topo.lastError() else "" });
                return e;
            };
        }
        const ae = facesArea(got[0]);
        const ao = facesArea(got[1]);
        std.debug.print("topo {s}: area exact {d:.9}, OCCT {d:.9} (expected {d:.9}); faces {d}/{d}\n", .{ cs.name, ae, ao, cs.area, got[0].len, got[1].len });
        if (@abs(ae - cs.area) > 1e-6 or @abs(ao - cs.area) > 1e-6 or got[0].len != got[1].len) return error.TopoMismatch;
        // The circles come back as arcs, kept whole, from both.
        for (got) |fs| for (fs) |f| for (try f.edges(a)) |e| {
            if ((e.name.key == 50 or e.name.key == 60) and e.curve != .arc) return error.TopoArcLost;
        };
        // Every key covers as much of its source in both.
        var ce = try coverage(a, got[0]);
        var co = try coverage(a, got[1]);
        if (ce.count() != co.count()) return error.TopoNames;
        for (ce.keys(), ce.values()) |k, v| {
            const w = co.get(k) orelse return error.TopoNames;
            if (k == topo.Name.none.key) return error.TopoUnnamed;
            if (@abs(v - w) > 1e-6) {
                std.debug.print("  key {d}: exact covers {d:.9}, OCCT {d:.9}\n", .{ k, v, w });
                return error.TopoNames;
            }
        }
    }
}

// Sweeps: a profile along a spine of lines and arcs (Pappus: a profile's
// area times the length of the path its centroid takes), then a
// Gridfinity-style bin base (its stepped chamfer swept round a rounded
// rectangle, the inside filled) with a wall and cavity on it.

/// A rounded rectangle `w` x `h` about (cx, cy), corner radius `r`, as a
/// wire of lines and quarter arcs, counter-clockwise.
fn roundRect(a: std.mem.Allocator, cx: f64, cy: f64, w: f64, h: f64, r: f64) !topo.Wire {
    var es: std.ArrayList(topo.Edge) = .empty;
    const x0 = cx - w / 2 + r;
    const x1 = cx + w / 2 - r;
    const y0 = cy - h / 2 + r;
    const y1 = cy + h / 2 - r;
    const pi: f64 = std.math.pi;
    try es.append(a, .line(tp(x0, cy - h / 2), tp(x1, cy - h / 2), .{ .key = 1 }));
    try es.append(a, topo.Edge.arc(tp(x1, y0), r, -pi / 2, pi / 2, .{ .key = 2 }));
    try es.append(a, .line(tp(cx + w / 2, y0), tp(cx + w / 2, y1), .{ .key = 3 }));
    try es.append(a, topo.Edge.arc(tp(x1, y1), r, 0, pi / 2, .{ .key = 4 }));
    try es.append(a, .line(tp(x1, cy + h / 2), tp(x0, cy + h / 2), .{ .key = 5 }));
    try es.append(a, topo.Edge.arc(tp(x0, y1), r, pi / 2, pi / 2, .{ .key = 6 }));
    try es.append(a, .line(tp(cx - w / 2, y1), tp(cx - w / 2, y0), .{ .key = 7 }));
    try es.append(a, topo.Edge.arc(tp(x0, y0), r, pi, pi / 2, .{ .key = 8 }));
    // The arcs' ends computed from angles: joined exactly.
    for (es.items[1..], 1..) |*e, k| topo.setEnds(&e.curve, es.items[k - 1].end(), e.end());
    topo.setEnds(&es.items[es.items.len - 1].curve, es.items[es.items.len - 1].start(), es.items[0].start());
    return topo.Wire.init(a, es.items);
}

fn polygonFace(a: std.mem.Allocator, pts: []const topo.Point) !topo.Face {
    const es = try a.alloc(topo.Edge, pts.len);
    for (es, 0..) |*e, i| e.* = .line(pts[i], pts[(i + 1) % pts.len], .{ .key = 900 + i });
    return topo.Face.fromWire(a, try topo.Wire.init(a, es));
}

fn contourOf(a: std.mem.Allocator, w: topo.Wire) !c.os_contour {
    const segs = try occt_topo.toSegs(a, w);
    return .{ .segs = segs.ptr, .count = segs.len };
}

fn sweeps() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A 2 x 3 profile, u 0 to 2 outward, round a circle of radius 10:
    // its centroid at radius 11.
    const prof = try polygonFace(a, &.{ tp(0, 0), tp(2, 0), tp(2, 3), tp(0, 3) });
    var ring: std.ArrayList(topo.Edge) = .empty;
    try ring.append(a, topo.Edge.arc(tp(0, 0), 10, 0, 2 * std.math.pi, .{ .key = 1 }));
    const s1 = occt_topo.sweep(a, prof, try topo.Wire.init(a, ring.items)) catch |e| {
        std.debug.print("sweep: {s}\n", .{occt_topo.lastError()});
        return e;
    };
    defer c.os_solid_free(s1);
    try expectSolid("sweep round a circle", s1, 6 * 2 * std.math.pi * 11);
    // Round a rounded rectangle 41.5 square, r 4: its centroid's path the
    // straight sides plus a circle of radius 5.
    const rr = try roundRect(a, 0, 0, 41.5, 41.5, 4);
    const s2 = try occt_topo.sweep(a, prof, rr);
    defer c.os_solid_free(s2);
    try expectSolid("sweep round a rounded rectangle", s2, 6 * (4 * 33.5 + 2 * std.math.pi * 5));
    // Clockwise, the same profile sweeps inward: centroid at radius 3.
    const s3 = try occt_topo.sweep(a, prof, try rr.reversed(a));
    defer c.os_solid_free(s3);
    try expectSolid("sweep inward (clockwise spine)", s3, 6 * (4 * 33.5 + 2 * std.math.pi * 3));

    // A Gridfinity-style 1 x 1 bin, 3 units high: the base's foot a
    // rounded rectangle 35.6 square (r 0.8); its stepped chamfer (0.8 at
    // 45 degrees, 1.8 upright, 2.15 at 45 degrees) swept round it, so its
    // top is 41.5 square, r 3.75; the inside filled; a wall to 21 mm with a
    // cavity 1.2 in from it, floor at 5.95.
    const foot = try roundRect(a, 0, 0, 35.6, 35.6, 0.8);
    const chamfer = try polygonFace(a, &.{ tp(0, 0), tp(0.8, 0.8), tp(0.8, 2.6), tp(2.95, 4.75), tp(0, 4.75) });
    const base_ring = try occt_topo.sweep(a, chamfer, foot);
    defer c.os_solid_free(base_ring);
    const core = try extrude(&.{try contourOf(a, foot)}, 0, 4.75);
    defer c.os_solid_free(core);
    const top = try roundRect(a, 0, 0, 41.5, 41.5, 3.75);
    const wall = try extrude(&.{try contourOf(a, top)}, 4.75, 21);
    defer c.os_solid_free(wall);
    const inner = try roundRect(a, 0, 0, 41.5 - 2.4, 41.5 - 2.4, 3.75 - 1.2);
    const cavity = try extrude(&.{try contourOf(a, inner)}, 5.95, 22);
    defer c.os_solid_free(cavity);
    var joined: ?*c.os_solid = null;
    try check(c.os_solid_fuse(&[_]*const c.os_solid{ base_ring, core, wall }, 3, &joined));
    defer c.os_solid_free(joined);
    var bin: ?*c.os_solid = null;
    try check(c.os_solid_cut(joined, cavity, &bin));
    defer c.os_solid_free(bin);
    var v: f64 = 0;
    var valid: c_int = 0;
    try check(c.os_solid_props(bin, &v, &valid));
    std.debug.print("gridfinity-style bin: volume {d:.3} mm3, valid {d}\n", .{ v, valid });
    if (valid != 1) return error.Invalid;
    // GRAVEN_SWEEP_OBJ=file: the bin's mesh written there, to look at.
    if (std.c.getenv("GRAVEN_SWEEP_OBJ")) |path| {
        var m: c.os_mesh = undefined;
        try check(c.os_solid_mesh(bin, 0.02, 0.2, &m));
        defer c.os_mesh_free(&m);
        var out: std.ArrayList(u8) = .empty;
        for (0..m.n_verts) |i| try out.print(a, "v {d} {d} {d}\n", .{ m.xyz[3 * i], m.xyz[3 * i + 1], m.xyz[3 * i + 2] });
        for (0..m.n_tris) |i| try out.print(a, "f {d} {d} {d}\n", .{ m.idx[3 * i] + 1, m.idx[3 * i + 1] + 1, m.idx[3 * i + 2] + 1 });
        for (0..m.n_edges) |i| try out.print(a, "l {d} {d}\n", .{ m.edges[2 * i] + 1, m.edges[2 * i + 1] + 1 });
        const f = std.c.fopen(path, "wb") orelse return error.Write;
        _ = std.c.fwrite(out.items.ptr, 1, out.items.len, f);
        _ = std.c.fclose(f);
    }
}

/// Exact sections and 2D faces cut into a solid along a plane's normal
/// (the owner, 2026-12-08): a block 20 x 10 x 5 about the origin (z from
/// 0), a hole r 2 down through it at (5, -2.5).
fn sections() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const outline = [_]c.os_segment{ line(-10, -5, 10, -5), line(10, -5, 10, 5), line(10, 5, -10, 5), line(-10, 5, -10, -5) };
    // The hole one whole arc (OCCT's own circle, so its sections are too).
    const hole = [_]c.os_segment{.{ .kind = c.OS_ARC, .pts = .{ 7, -2.5, 7, -2.5, 0, 0, 0, 0 }, .w = 0, .arc = .{ 5, -2.5, 2, 0, 0, 2, 0, 2 * std.math.pi } }};
    const block = try extrude(&.{ contour(&outline), contour(&hole) }, 0, 5);
    defer c.os_solid_free(block);
    // Across y at the hole's centre, looking along +y (x across, z up):
    // two rectangles, 20 x 5 less the hole's 4.
    const front: occt_topo.Plane = .{ .o = .{ 0, -2.5, 0 }, .x = .{ 1, 0, 0 }, .n = .{ 0, -1, 0 } };
    const fs = try occt_topo.section(a, block, front);
    var area: f64 = 0;
    for (fs) |f| area += @abs(f.area());
    std.debug.print("section across y: {d} faces, area {d:.6} (80)\n", .{ fs.len, area });
    if (fs.len != 2 or @abs(area - 80) > 1e-6) return error.Section;
    // Level at z 2.5: the block's outline with the hole, the hole an arc.
    const level: occt_topo.Plane = .{ .o = .{ 0, 0, 2.5 }, .x = .{ 1, 0, 0 }, .n = .{ 0, 0, 1 } };
    const ls = try occt_topo.section(a, block, level);
    if (ls.len != 1 or ls[0].holes.len != 1) return error.Section;
    const arcs = for (ls[0].holes[0].segments) |sg| {
        if (sg != .arc) break false;
    } else true;
    const larea = @abs(ls[0].area());
    std.debug.print("section level: {d} hole, arcs whole {}, area {d:.6} ({d:.6})\n", .{ ls[0].holes.len, arcs, larea, 200 - std.math.pi * 4 });
    if (!arcs or @abs(larea - (200 - std.math.pi * 4)) > 1e-6) return error.Section;
    // A circle r 1.5 drawn on a plane square to x, at y 2.5, z 2.5, swept
    // through all and cut out: a hole along x, 20 long.
    const side: occt_topo.Plane = .{ .o = .{ 0, 2.5, 2.5 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const ring = try topo.Wire.init(a, &.{topo.Edge.arc(.{ .x = 0, .y = 0 }, 1.5, 0, 2 * std.math.pi, .{ .key = 1 })});
    const disc = try topo.Face.fromWire(a, ring);
    const bored = try occt_topo.cutFaces(a, block, side, &.{disc}, -std.math.inf(f64), std.math.inf(f64));
    defer c.os_solid_free(bored);
    try expectSolid("2D circle cut through along x", bored, 5 * (200 - std.math.pi * 4) - 20 * std.math.pi * 2.25);
    // Only 3 deep from the plane at x 7 inward (d -3 .. 0 along +x).
    const end: occt_topo.Plane = .{ .o = .{ 10, 2.5, 2.5 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const blind = try occt_topo.cutFaces(a, block, end, &.{disc}, -3, 1);
    defer c.os_solid_free(blind);
    try expectSolid("2D circle cut 3 deep from the end", blind, 5 * (200 - std.math.pi * 4) - 3 * std.math.pi * 2.25);
    // The bored block's section across x at 0: the bore a hole in it.
    const across: occt_topo.Plane = .{ .o = .{ 0, 0, 0 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const xs = try occt_topo.section(a, bored, across);
    if (xs.len != 1 or xs[0].holes.len != 1) return error.Section;
    std.debug.print("section of the bored block across x: area {d:.6} ({d:.6})\n", .{ @abs(xs[0].area()), 50 - std.math.pi * 2.25 });
    if (@abs(@abs(xs[0].area()) - (50 - std.math.pi * 2.25)) > 1e-6) return error.Section;
}

fn volumeOf(s: *const c.os_solid) !f64 {
    var v: f64 = 0;
    var valid: c_int = 0;
    try check(c.os_solid_props(s, &v, &valid));
    if (valid != 1) return error.InvalidSolid;
    return v;
}

/// Projection modes (the owner, 2026-12-08): a hollow box (20 cube about
/// x and y 0, z 0 to 20, walls 2) and a block behind it (x -30 to -20); a
/// disc r 2 drawn on a plane at x 15 facing +x, cast toward -x.
fn projections() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pi = std.math.pi;
    const sq = [_]c.os_segment{ line(-10, -10, 10, -10), line(10, -10, 10, 10), line(10, 10, -10, 10), line(-10, 10, -10, -10) };
    const outer = try extrude(&.{contour(&sq)}, 0, 20);
    defer c.os_solid_free(outer);
    const isq = [_]c.os_segment{ line(-8, -8, 8, -8), line(8, -8, 8, 8), line(8, 8, -8, 8), line(-8, 8, -8, -8) };
    const cav = try extrude(&.{contour(&isq)}, 2, 18);
    defer c.os_solid_free(cav);
    var box: ?*c.os_solid = null;
    try check(c.os_solid_cut(outer, cav, &box));
    defer c.os_solid_free(box);
    const bsq = [_]c.os_segment{ line(-30, -10, -20, -10), line(-20, -10, -20, 10), line(-20, 10, -30, 10), line(-30, 10, -30, -10) };
    const back = try extrude(&.{contour(&bsq)}, 0, 20);
    defer c.os_solid_free(back);
    const plane: occt_topo.Plane = .{ .o = .{ 15, 0, 10 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const ring = try topo.Wire.init(a, &.{topo.Edge.arc(.{ .x = 0, .y = 0 }, 2, 0, 2 * pi, .{ .key = 1 })});
    const disc = try topo.Face.fromWire(a, ring);
    const solids_ = [_]*c.os_solid{ box.?, back };
    const v0 = [2]f64{ try volumeOf(box.?), try volumeOf(back) };
    const disc_area = pi * 4;
    const Case = struct { name: []const u8, mode: occt_topo.ProjectMode, depth: f64 = std.math.inf(f64), raise: bool = false, chosen: ?[]const bool = null, dv: [2]f64 };
    const cases = [_]Case{
        .{ .name = "single wall", .mode = .single_wall, .dv = .{ -disc_area * 2, 0 } },
        .{ .name = "through the box, stopped by the block", .mode = .through, .chosen = &.{ true, false }, .dv = .{ -disc_area * 4, 0 } },
        .{ .name = "through both", .mode = .through, .dv = .{ -disc_area * 4, -disc_area * 10 } },
        .{ .name = "first hit, 1 deep", .mode = .first_hit, .depth = 1, .dv = .{ -disc_area, 0 } },
        .{ .name = "first hit, through its piece", .mode = .first_hit, .dv = .{ -disc_area * 2, 0 } },
        .{ .name = "follow the surface, pocket 1", .mode = .follow, .depth = 1, .dv = .{ -disc_area, 0 } },
        .{ .name = "follow the surface, built out 1", .mode = .follow, .depth = 1, .raise = true, .dv = .{ disc_area, 0 } },
    };
    for (cases) |k| {
        const r = try occt_topo.project(a, &solids_, k.chosen, plane, &.{disc}, k.mode, k.depth, k.raise);
        defer for (r.out, r.kept) |o, kp| {
            c.os_solid_free(o);
            if (kp) |x| c.os_solid_free(x);
        };
        for (0..2) |i| {
            const v = try volumeOf(r.out[i]);
            const kv: f64 = if (r.kept[i]) |x| try volumeOf(x) else 0;
            std.debug.print("project, {s}: solid {d} changed {d:.6} (expected {d:.6}), kept {d:.6}\n", .{ k.name, i, v - v0[i], k.dv[i], kv });
            if (@abs(v - v0[i] - k.dv[i]) > 1e-5) return error.VolumeMismatch;
            if (@abs(kv - @abs(k.dv[i])) > 1e-5) return error.VolumeMismatch;
        }
    }
    // Onto a curve: a cylinder r 10 upright at the origin, the disc
    // following its surface 1 deep: about the disc's area, a little more
    // (the patch is bent round, and the pocket widens inward less).
    const cyl_c = [_]c.os_segment{.{ .kind = c.OS_ARC, .pts = .{ 10, 0, 10, 0, 0, 0, 0, 0 }, .w = 0, .arc = .{ 0, 0, 10, 0, 0, 10, 0, 2 * pi } }};
    const cyl = try extrude(&.{contour(&cyl_c)}, 0, 20);
    defer c.os_solid_free(cyl);
    const r = try occt_topo.project(a, &.{cyl}, null, plane, &.{disc}, .follow, 1, false);
    const cv = try volumeOf(r.out[0]);
    const removed = try volumeOf(cyl) - cv;
    std.debug.print("project onto a cylinder, following it 1 deep: removed {d:.4} (flat {d:.4})\n", .{ removed, disc_area });
    if (!(removed > disc_area * 0.8 and removed < disc_area * 1.2)) return error.VolumeMismatch;
    c.os_solid_free(r.out[0]);
    if (r.kept[0]) |x| c.os_solid_free(x);
}


/// The generated direct bindings (occt/solid.zig over occt/direct.zig, no
/// shim): vtable slots, an exception through the catch frame, then
/// extrusions, a pocket and sweeps, each checked against the shim's solid
/// for the same curves (and exact volumes where there are any).
fn direct() !void {
    const g = topo.curve;
    const d = solid.d;
    const bad = d.rt.checkSlots();
    std.debug.print("direct: vtable slots wrong: {d}\n", .{bad});
    if (bad != 0) return error.VtableSlots;
    if (d.gp_Dir.init(0, 0, 0)) |_| return error.ExpectedFailure else |e| {
        std.debug.print("direct: gp_Dir(0, 0, 0) -> error.{s} ({s})\n", .{ @errorName(e), solid.exceptionMessage() });
        if (e != error.Standard_ConstructionError) return error.WrongError;
    }

    const pi = std.math.pi;
    const P = g.Point;
    const L = struct {
        fn l(x0: f64, y0: f64, x1: f64, y1: f64) g.Segment {
            return .{ .line = .{ P{ .x = x0, .y = y0 }, P{ .x = x1, .y = y1 } } };
        }
    }.l;
    // The plate of `solids`: 20 x 10 x 2 with a round hole of radius 2,
    // here one whole arc (the shim: four conics).
    const plate = [_]g.Segment{ L(0, 0, 20, 0), L(20, 0, 20, 10), L(20, 10, 0, 10), L(0, 10, 0, 0) };
    const hole = [_]g.Segment{.{ .arc = g.Arc.circle(.{ .x = 5, .y = 5 }, 2, 0, 2 * pi) }};
    var body = try solid.extrude(&.{ &plate, &hole }, 0, 2);
    defer body.deinit();
    const body_v = (200 - pi * 4) * 2;
    try near("direct: plate with a hole", try body.volume(), body_v, 1e-9);
    const sp = [_]c.os_segment{ line(0, 0, 20, 0), line(20, 0, 20, 10), line(20, 10, 0, 10), line(0, 10, 0, 0) };
    const sh = circle(5, 5, 2);
    const shim_body = try extrude(&.{ contour(&sp), contour(&sh) }, 0, 2);
    defer c.os_solid_free(shim_body);
    var shim_v: f64 = 0;
    var valid: c_int = 0;
    try check(c.os_solid_props(shim_body, &shim_v, &valid));
    try near("direct vs shim: plate", try body.volume(), shim_v, 1e-9);

    // A pocket 1 deep: a cubic "D" (area 48 / 4 = 12, scaled by half) and a
    // reversed elliptic arc closing a half-ellipse (area pi * 3 * 1.5 / 2).
    const dshape = [_]g.Segment{ .{ .cubic = .{ P{ .x = 12, .y = 2 }, P{ .x = 16, .y = 2 }, P{ .x = 16, .y = 7 }, P{ .x = 12, .y = 7 } } }, L(12, 7, 12, 2) };
    var pocketed = try solid.pocket(&body, &.{&dshape}, 2, 1);
    defer pocketed.deinit();
    try near("direct: pocket (cubic D, 1 deep)", try pocketed.volume(), body_v - 12, 1e-6);
    const half = [_]g.Segment{ .{ .arc = g.Arc.ellipse(.{ .x = 15, .y = 9 }, .{ .x = -3, .y = 0 }, .{ .x = 0, .y = 0.8 }, 0, -pi) }, L(18, 9, 12, 9) };
    var pocketed2 = try solid.pocket(&pocketed, &.{&half}, 2, 0.5);
    defer pocketed2.deinit();
    try near("direct: pocket (reversed elliptic arc, 0.5 deep)", try pocketed2.volume(), body_v - 12 - 0.5 * pi * 3 * 0.8 / 2.0, 1e-6);

    // Sweeps, as `pipes`: a 2 x 3 profile along a Bezier S-curve, and round
    // an ellipse 30 x 20 (here one arc), against the shim's.
    const prof = [_]g.Segment{ L(-1, 0, 1, 0), L(1, 0, 1, 3), L(1, 3, -1, 3), L(-1, 3, -1, 0) };
    const s_curve = [_]g.Segment{.{ .cubic = .{ P{ .x = 0, .y = 0 }, P{ .x = 20, .y = 0 }, P{ .x = 20, .y = 20 }, P{ .x = 40, .y = 20 } } }};
    var sw = try solid.sweep(&.{&prof}, &s_curve);
    defer sw.deinit();
    const sprof = [_]c.os_segment{ line(-1, 0, 1, 0), line(1, 0, 1, 3), line(1, 3, -1, 3), line(-1, 3, -1, 0) };
    const pw = [_]c.os_contour{contour(&sprof)};
    const pf: c.os_face2d = .{ .wires = &pw, .n_wires = 1 };
    const shim_curve = [_]c.os_segment{.{ .kind = c.OS_CUBIC, .pts = .{ 0, 0, 20, 0, 20, 20, 40, 20 }, .w = 0, .arc = @splat(0) }};
    var ss: ?*c.os_solid = null;
    try check(c.os_solid_sweep(&pf, &contour(&shim_curve), &ss));
    defer c.os_solid_free(ss);
    try check(c.os_solid_props(ss.?, &shim_v, &valid));
    try near("direct vs shim: sweep along a Bezier", try sw.volume(), shim_v, 1e-6);

    const ell = [_]g.Segment{.{ .arc = g.Arc.ellipse(.{ .x = 0, .y = 0 }, .{ .x = 15, .y = 0 }, .{ .x = 0, .y = 10 }, 0, 2 * pi) }};
    var se = try solid.sweep(&.{&prof}, &ell);
    defer se.deinit();
    const a_: f64 = 15;
    const b_: f64 = 10;
    const h = (a_ - b_) * (a_ - b_) / ((a_ + b_) * (a_ + b_));
    const perim = pi * (a_ + b_) * (1 + 3 * h / (10 + std.math.sqrt(4 - 3 * h)));
    try near("direct: sweep round an ellipse", try se.volume(), 6 * perim, 1e-3);

    // A profile with a hole swept along a line: a prism (6 - pi * 0.25) x 10.
    const ring = [_]g.Segment{.{ .arc = g.Arc.circle(.{ .x = 0, .y = 1.5 }, 0.5, 0, 2 * pi) }};
    var sl = try solid.sweep(&.{ &prof, &ring }, &.{L(0, 0, 10, 0)});
    defer sl.deinit();
    try near("direct: sweep with a hole along a line", try sl.volume(), (6 - pi * 0.25) * 10, 1e-6);

    // Errors come back as errors.
    const open = [_]g.Segment{ L(0, 0, 1, 0), L(1, 0, 1, 1) };
    if (solid.extrude(&.{&open}, 0, 1)) |s0| {
        var s1 = s0;
        s1.deinit();
        return error.ExpectedFailure;
    } else |e| std.debug.print("direct: an open outline -> error.{s}\n", .{@errorName(e)});
}

fn near(name: []const u8, v: f64, expected: f64, rel: f64) !void {
    const r = (v - expected) / @max(1.0, @abs(expected));
    std.debug.print("{s}: volume {d:.9} (expected {d:.9}, rel {e})\n", .{ name, v, expected, r });
    if (@abs(r) > rel) return error.VolumeMismatch;
}

/// A block (topo.Block) run on OCCT (occt/engine.zig): a 20 x 10 plate less
/// a round hole of radius 2, cut in 2D on the exact geometry, extruded 2,
/// then a 4 x 4 x 1 pocket cut from it as a solid; volumes exact. A block
/// that fails in 3D names its operation and the kernel's reason.
fn blocks() !void {
    const gpa = std.heap.page_allocator;
    const g = topo.curve;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var eng: engine.Engine = .{ .gpa = gpa };
    var b: topo.Block = .init(gpa, .{ .solids = eng.solids() });
    defer b.deinit();
    const plate = b.face(b.wire(try topo.roundRect(a, 10, 5, 20, 10, 0, 100)), &.{});
    const hole = b.face(b.wire(.{ .segments = &.{.{ .arc = g.Arc.circle(.{ .x = 5, .y = 5 }, 2, 0, 2 * std.math.pi) }} }), &.{});
    const body = b.extrude(b.cut(plate, hole), .of(0), .of(2));
    const tool = b.extrude(b.face(b.wire(try topo.roundRect(a, 14, 5, 4, 4, 0, 200)), &.{}), .of(1), .of(3));
    const done = b.at(@src()).cutSolid(body, tool);
    b.end() catch |e| {
        std.debug.print("block: {f}\n", .{b.failure().?});
        return e;
    };
    const v = try eng.solids().volumeOf(b.get(done));
    const want = (200 - 4 * std.math.pi) * 2 - 16;
    std.debug.print("block on OCCT ({s}): plate less hole, extruded, pocketed: volume {d:.9} (exact {d:.9}), {d} ops\n", .{ b.kernel(), v, want, b.program().len });
    if (@abs(v - want) > 1e-6) return error.VolumeMismatch;

    var bad: topo.Block = .init(gpa, .{ .solids = eng.solids() });
    defer bad.deinit();
    const f = bad.face(bad.wire(try topo.roundRect(a, 0, 0, 4, 4, 0, 300)), &.{});
    _ = bad.at(@src()).extrude(f, .of(2), .of(2));
    if (bad.end()) |_| return error.ExpectedFailure else |_| std.debug.print("block failure: {f}\n", .{bad.failure().?});

    // The same functions called remotely: a session on an interface that
    // exposes solids, granted them; handles in, a handle out.
    const rpc = topo.rpc;
    var sess: rpc.Session = .init(gpa, .{ .name = "test", .exposes = .full }, .full, .{ .solids = eng.solids() });
    defer sess.deinit();
    const w = try sess.putWire(try topo.roundRect(a, 0, 0, 10, 10, 0, 400));
    const fh = try sess.call("geom.face", &.{ .{ .handle = w }, .{ .handles = &.{} } });
    const sh = try sess.call("solids.extrude", &.{ .{ .handle = fh }, .{ .num = 0 }, .{ .num = 3 } });
    const rv = try eng.solids().volumeOf(try sess.solid(sh));
    std.debug.print("remote extrude through rpc: volume {d:.9} (300)\n", .{rv});
    if (@abs(rv - 300) > 1e-9) return error.VolumeMismatch;

    // The same through the shim's engine (Wasm extensions' solids): a box
    // with its top edges filleted, a refusal with the engine's reason, and
    // one with the operation's own.
    var shim: occt_topo.ShimSolids = .{ .gpa = gpa };
    var ss: rpc.Session = .init(gpa, .{ .name = "wasm", .exposes = .full }, .full, .{ .solids = shim.solids() });
    defer ss.deinit();
    const sw = try ss.putWire(try topo.roundRect(a, 0, 0, 10, 10, 0, 500));
    const sf = try ss.call("geom.face", &.{ .{ .handle = sw }, .{ .handles = &.{} } });
    const sb = try ss.call("solids.extrude", &.{ .{ .handle = sf }, .{ .num = 0 }, .{ .word = "10 mm" } });
    const top = try ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = -6 }, .{ .num = -6 }, .{ .num = 9.9 }, .{ .num = 6 }, .{ .num = 6 }, .{ .num = 10.1 }, .{ .num = 1 } });
    const tv = (try ss.callAny("solids.volume", &.{.{ .handle = top }})).num;
    // Each top edge loses (1 - π/4) mm² along its 10 mm, the corners less.
    std.debug.print("shim engine through rpc: top edges filleted, volume {d:.6} (box 1000)\n", .{tv});
    if (!(tv < 1000 and tv > 1000 - 4 * 10 * (1 - std.math.pi / 4.0) - 1e-6)) return error.VolumeMismatch;
    // A block as Graven's fabrication plans will be: two faces extruded as
    // one, a compound with a third solid, its top edges at z = 4 filleted.
    {
        var fb: topo.Block = .init(gpa, .{ .solids = shim.solids() });
        defer fb.deinit();
        const two = fb.fuse(fb.face(fb.wire(try topo.roundRect(a, 0, 0, 10, 10, 0, 600)), &.{}), fb.face(fb.wire(try topo.roundRect(a, 20, 0, 10, 10, 0, 700)), &.{}));
        const lower = fb.extrude(two, .of(0), .of(4));
        const cap = fb.extrude(fb.face(fb.wire(try topo.roundRect(a, 40, 0, 10, 10, 0, 800)), &.{}), .of(0), .of(4));
        const whole = fb.roundAt(fb.compound(&.{ lower, cap }), .of(4), .of(0.5), false);
        fb.end() catch |e| {
            std.debug.print("fab block: {f}\n", .{fb.failure().?});
            return e;
        };
        const fv = try shim.solids().volumeOf(fb.get(whole));
        std.debug.print("fab-like block (shim engine): 3 faces extruded, compound, top edges filleted: volume {d:.6} (square 1200)\n", .{fv});
        if (!(fv < 1200 and fv > 1200 - 3 * 40 * 0.25 * (1 - std.math.pi / 4.0) - 1e-6)) return error.VolumeMismatch;
    }
    // Optional operations, as graven-fab skips a face or a rounding that
    // fails and goes on: a flat extrusion left out of the compound, a
    // rounding too large giving its solid back unchanged.
    {
        var fb: topo.Block = .init(gpa, .{ .solids = shim.solids() });
        defer fb.deinit();
        const sq = fb.face(fb.wire(try topo.roundRect(a, 0, 0, 10, 10, 0, 900)), &.{});
        const good = fb.optional().extrude(sq, .of(0), .of(4));
        const flat = fb.optional().extrude(sq, .of(2), .of(2));
        const both = fb.compound(&.{ good, flat });
        const kept = fb.at(@src()).optional().roundAt(both, .of(4), .of(30), false);
        try fb.end();
        const kv = try shim.solids().volumeOf(fb.get(kept));
        std.debug.print("optional ops: {d} skipped ({f}; {f}), volume {d:.6} (400), flat present: {}\n", .{ fb.skips().len, fb.skips()[0], fb.skips()[1], kv, fb.has(flat) });
        if (fb.skips().len != 2 or fb.has(flat) or @abs(kv - 400) > 1e-6) return error.OptionalMismatch;
    }

    var mb: [200]u8 = undefined;
    if (ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = 50 }, .{ .num = 50 }, .{ .num = 50 }, .{ .num = 60 }, .{ .num = 60 }, .{ .num = 60 }, .{ .num = 1 } })) |_| return error.ExpectedFailure else |e| std.debug.print("shim refusal: {s}: {s}\n", .{ @errorName(e), ss.message(&mb) });
    if (ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = -6 }, .{ .num = -6 }, .{ .num = 9.9 }, .{ .num = 6 }, .{ .num = 6 }, .{ .num = 10.1 }, .{ .num = 30 } })) |_| return error.ExpectedFailure else |e| std.debug.print("shim refusal: {s}: {s}\n", .{ @errorName(e), ss.message(&mb) });
}

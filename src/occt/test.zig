//! `zig build occt-test`: the topology library's OCCT side, all through the
//! generated direct bindings: solids, STEP, glTF and OBJ, meshes, sweeps,
//! fillets and chamfers, sections, 2D-into-3D cuts, projections, blocks on
//! the OCCT engine, and the OCCT 2D backend's booleans checked against the
//! library's exact geometry.

const std = @import("std");
const topo = @import("zparades");
const zparades_occt = @import("zparades_occt");
const solid = zparades_occt.solid;
const engine = zparades_occt;

const g = topo.curve;
const Seg = g.Segment;
const Shape = solid.Shape;

fn pt(x: f64, y: f64) g.Point {
    return .{ .x = x, .y = y };
}

fn line(x0: f64, y0: f64, x1: f64, y1: f64) Seg {
    return .{ .line = .{ pt(x0, y0), pt(x1, y1) } };
}

/// A square from (x0, y0), `side` across, counter-clockwise.
fn square(x0: f64, y0: f64, side: f64) [4]Seg {
    const x1 = x0 + side;
    const y1 = y0 + side;
    return .{ line(x0, y0, x1, y0), line(x1, y0, x1, y1), line(x1, y1, x0, y1), line(x0, y1, x0, y0) };
}

/// A circle as four exact conic quarter arcs.
fn circle(cx: f64, cy: f64, r: f64) [4]Seg {
    const w = @sqrt(0.5); // cos 45 degrees: a quarter turn
    const p = [5][2]f64{ .{ cx + r, cy }, .{ cx, cy + r }, .{ cx - r, cy }, .{ cx, cy - r }, .{ cx + r, cy } };
    const k = [4][2]f64{ .{ cx + r, cy + r }, .{ cx - r, cy + r }, .{ cx - r, cy - r }, .{ cx + r, cy - r } };
    var out: [4]Seg = undefined;
    for (0..4) |i| out[i] = .{ .conic = .{ .p = .{ pt(p[i][0], p[i][1]), pt(k[i][0], k[i][1]), pt(p[i + 1][0], p[i + 1][1]) }, .w = w } };
    return out;
}

/// The face `wires` bound (outer first, then holes) swept up.
fn extrude(wires: []const []const Seg, z0: f64, z1: f64) !Shape {
    return solid.extrude(wires, z0, z1) catch |e| {
        std.debug.print("extrude: {s} ({s})\n", .{ @errorName(e), solid.reason(e) });
        return e;
    };
}

/// Its volume, checked against `expected` and for validity.
fn expectSolid(name: []const u8, s: *const Shape, expected: f64) !void {
    const v = try s.volume();
    const valid = try s.valid();
    std.debug.print("{s}: volume {d:.9} (expected {d:.9}, diff {e}), valid {}\n", .{ name, v, expected, v - expected, valid });
    if (@abs(v - expected) > 1e-6) return error.VolumeMismatch;
    if (!valid) return error.InvalidSolid;
}

/// Colour FDM in miniature: a plate with an exact round hole, and an "O"
/// legend inlaid in its top, cut out of the plate, so the two solids fill
/// the part exactly and do not overlap; and nesting three deep.
fn solids(doc: *solid.doc.Doc) !void {
    const pi: f64 = std.math.pi;
    // The plate: 20 x 10 x 2 with a hole of radius 2.
    const plate_w = [_]Seg{ line(0, 0, 20, 0), line(20, 0, 20, 10), line(20, 10, 0, 10), line(0, 10, 0, 0) };
    const hole = circle(5, 5, 2);
    var body = try extrude(&.{ &plate_w, &hole }, 0, 2);
    defer body.deinit();
    const body_v = (200 - pi * 4) * 2;
    try expectSolid("plate", &body, body_v);

    // The legend: an "O", a 4 mm square with a 2 mm counter, 0.6 mm deep.
    const o_out = square(12, 3, 4);
    const o_in = square(13, 4, 2);
    var legend = try extrude(&.{ &o_out, &o_in }, 1.4, 2);
    defer legend.deinit();
    try expectSolid("legend", &legend, 12 * 0.6);

    // The plate with the legend cut out: together they are the plate.
    var cut = try solid.cut(&body, &legend);
    defer cut.deinit();
    try expectSolid("plate less legend", &cut, body_v - 12 * 0.6);
    var overlap = try solid.common(&cut, &legend);
    defer overlap.deinit();
    const ov = try overlap.volume();
    std.debug.print("overlap: volume {e}\n", .{ov});
    if (@abs(ov) > 1e-9) return error.SolidsOverlap;

    // Three deep: an outline with a hole, an island in the hole, fused.
    const a = square(0, 20, 10);
    const b = square(2, 22, 6);
    const isl = square(4, 24, 2);
    var ring = try extrude(&.{ &a, &b }, 0, 1);
    defer ring.deinit();
    var island = try extrude(&.{&isl}, 0, 1);
    defer island.deinit();
    var nested = try solid.fuse(&ring, &island);
    defer nested.deinit();
    try expectSolid("outline, hole, island", &nested, 100 - 36 + 4);

    // Bad sweep: refused.
    if (solid.extrude(&.{&plate_w}, 2, 2)) |x| {
        var y = x;
        y.deinit();
        return error.ExpectedFailure;
    } else |_| {}

    try doc.addSolid("plate (white)", .{ 1, 1, 1 }, &cut);
    try doc.addSolid("legend (gold)", .{ 0.85, 0.65, 0.13 }, &legend);
}

fn addFace(doc: *solid.doc.Doc, name: [:0]const u8, rgb: [3]f64, wires: []const []const Seg, expected: f64) !void {
    const area = try doc.addFace(name, rgb, wires);
    std.debug.print("{s}: area {d:.9} (expected {d:.9}, diff {e})\n", .{ name, area, expected, area - expected });
    if (@abs(area - expected) > 1e-7) return error.AreaMismatch;
}

/// A 10 x 10 x 2 block meshed: two triangles a face, each wound with its
/// outside counter-clockwise (its normal pointing out of the block).
fn meshed() !void {
    const gpa = std.heap.page_allocator;
    const sq = square(0, 0, 10);
    var block = try extrude(&.{&sq}, 0, 2);
    defer block.deinit();
    const m = try solid.mesh.mesh(gpa, &block, 0.01, 0.3);
    defer m.deinit(gpa);
    const n_tris = m.idx.len / 3;
    if (n_tris != 12) return error.WrongTriangleCount;
    for (0..n_tris) |t| {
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
    std.debug.print("block meshed: {d} triangles, {d} crease segments, all facing out\n", .{ n_tris, m.edges.len / 2 });
    if (m.edges.len / 2 != 12) return error.WrongEdgeCount;
}

/// A plate with square holes, two of them touching at a corner when
/// `touching`, as a STEP file's bytes (free them).
fn plateStep(gpa: std.mem.Allocator, touching: bool, stop: ?solid.doc.Stop) ![]u8 {
    var plate = try solid.extrude(&.{&square(0, 0, 20)}, 0, 2);
    defer plate.deinit();
    for ([_]f64{ 2, if (touching) 6 else 8 }) |at| {
        var hole = try solid.extrude(&.{&square(at, at, 4)}, -1, 3);
        defer hole.deinit();
        const less = try solid.cut(&plate, &hole);
        plate.deinit();
        plate = less;
    }
    var doc: solid.doc.Doc = undefined;
    try doc.init();
    defer doc.deinit();
    try doc.addSolid("plate", .{ 1, 1, 1 }, &plate);
    if (try doc.sharesVertices(null) != touching) return error.SharedVertexMissed;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try doc.writeStep(&out.writer, stop);
    return out.toOwnedSlice();
}

/// A STEP file is whole or, when told to stop at any of the times it asks,
/// not there; touching holes are seen, so their vertex is parted.
fn stepWriting() !void {
    const gpa = std.heap.page_allocator;
    const Asked = struct {
        left: usize = std.math.maxInt(usize),
        times: usize = 0,
        fn asked(ctx: *anyopaque) bool {
            const a: *@This() = @ptrCast(@alignCast(ctx));
            a.times += 1;
            if (a.left == 0) return true;
            a.left -= 1;
            return false;
        }
    };
    for ([_]bool{ false, true }) |touching| {
        var never: Asked = .{};
        const whole = try plateStep(gpa, touching, .{ .ctx = &never, .asked = Asked.asked });
        defer gpa.free(whole);
        if (!std.mem.startsWith(u8, whole, "ISO-10303-21;") or !std.mem.endsWith(u8, std.mem.trimEnd(u8, whole, "\n"), "END-ISO-10303-21;")) return error.NotWhole;
        for (0..never.times) |k| {
            var at: Asked = .{ .left = k };
            if (plateStep(gpa, touching, .{ .ctx = &at, .asked = Asked.asked })) |bytes| {
                gpa.free(bytes);
                return error.NotStopped;
            } else |err| if (err != error.Canceled) return err;
        }
        std.debug.print("STEP, holes {s}: {d} bytes, asked {d} times, stopped at each\n", .{ if (touching) "touching" else "apart", whole.len, never.times });
    }
}

var io: std.Io = undefined;

pub fn main(init: std.process.Init) !void {
    io = init.io;
    try stepWriting();
    try direct();
    try topoBackends();
    try sweeps();
    try sections();
    try projections();
    try meshed();
    var doc: solid.doc.Doc = undefined;
    try doc.init();
    defer doc.deinit();

    // 10 x 10 square with a 4 x 4 hole; the hole runs the same direction on purpose.
    const outer = square(0, 0, 10);
    const hole = square(3, 3, 4);
    try addFace(&doc, "white: square with hole", .{ 1, 1, 1 }, &.{ &outer, &hole }, 84.0);

    // Cubic "D": exact area 48.
    const dshape = [_]Seg{ .{ .cubic = .{ pt(0, 0), pt(8, 0), pt(8, 10), pt(0, 10) } }, line(0, 10, 0, 0) };
    try addFace(&doc, "gold: cubic D", .{ 0.85, 0.65, 0.13 }, &.{&dshape}, 48.0);

    // Quadratic arch: exact area 100/3.
    const arch = [_]Seg{ .{ .quad = .{ pt(0, 0), pt(5, 10), pt(10, 0) } }, line(10, 0, 0, 0) };
    try addFace(&doc, "blue: quadratic arch", .{ 0.2, 0.4, 0.8 }, &.{&arch}, 100.0 / 3.0);

    // Error path: a zero-length edge must come back as an error, not a crash.
    const bad = [_]Seg{line(1, 1, 1, 1)};
    if (doc.addFace("bad", .{ 0, 0, 0 }, &.{&bad})) |_| return error.ExpectedFailure else |e| std.debug.print("degenerate input -> error.{s} ({s})\n", .{ @errorName(e), solid.reason(e) });

    _ = try doc.saveStep(io, "legend_test.step", null);
    std.debug.print("wrote legend_test.step\n", .{});

    // Solids, in a document of their own.
    var sdoc: solid.doc.Doc = undefined;
    try sdoc.init();
    defer sdoc.deinit();
    try solids(&sdoc);
    _ = try sdoc.saveStep(io, "fdm_test.step", null);
    std.debug.print("wrote fdm_test.step\n", .{});
    // Read back: the same two solids.
    {
        var back = try solid.mesh.readStep("fdm_test.step");
        defer back.deinit();
        const v = try back.volume();
        const want = (200 - std.math.pi * 4) * 2;
        std.debug.print("fdm_test.step read back: volume {d:.6} ({d:.6})\n", .{ v, want });
        if (@abs(v - want) > 1e-4) return error.VolumeMismatch;
        const fs = try solid.mesh.faces(std.heap.page_allocator, &back, 0.05);
        defer fs.deinit(std.heap.page_allocator);
        std.debug.print("  {d} faces, {d} boundary polylines\n", .{ fs.faces.len, fs.polys.len });
        if (fs.faces.len == 0) return error.NoFaces;
    }
    // The same parts for other programs, named and coloured.
    try sdoc.writeGltf("fdm_test.glb", 0.05, true, "zparades");
    try sdoc.writeGltf("fdm_test.gltf", 0.05, false, "zparades");
    try sdoc.writeObj("fdm_test.obj", 0.05);
    inline for (.{ "fdm_test.glb", "fdm_test.gltf", "fdm_test.bin", "fdm_test.obj", "fdm_test.mtl" }) |f| {
        const st = std.Io.Dir.cwd().statFile(std.Options.debug_io, f, .{}) catch {
            std.debug.print("{s}: not written\n", .{f});
            return error.NotWritten;
        };
        if (st.size == 0) return error.NotWritten;
        std.debug.print("wrote {s} ({d} bytes)\n", .{ f, st.size });
    }
    // Blocks after fdm_test.step is written: one reads it as external geometry.
    try blocks();
    try pipes();
    try rounded();
}

/// Sweeps along spines only OCCT's general pipe takes: a Bezier S-curve
/// (open) and a closed ellipse made of conics, a 2 x 3 profile centred on
/// the spine, so the volume is its area times the spine's length.
fn pipes() !void {
    const prof = [_]Seg{ line(-1, 0, 1, 0), line(1, 0, 1, 3), line(1, 3, -1, 3), line(-1, 3, -1, 0) };
    const s_curve = [_]Seg{.{ .cubic = .{ pt(0, 0), pt(20, 0), pt(20, 20), pt(40, 20) } }};
    const len = sCurveLength();
    var s = try solid.sweep(&.{&prof}, &s_curve);
    defer s.deinit();
    try expectNear("sweep along a Bezier", &s, 6 * len, 1e-3);

    // An ellipse 30 x 20 as four conic quarters (weight 1/sqrt 2).
    const w = std.math.sqrt1_2;
    const C = struct {
        fn c(x0: f64, y0: f64, x1: f64, y1: f64, x2: f64, y2: f64, ww: f64) Seg {
            return .{ .conic = .{ .p = .{ pt(x0, y0), pt(x1, y1), pt(x2, y2) }, .w = ww } };
        }
    }.c;
    const ell = [_]Seg{ C(15, 0, 15, 10, 0, 10, w), C(0, 10, -15, 10, -15, 0, w), C(-15, 0, -15, -10, 0, -10, w), C(0, -10, 15, -10, 15, 0, w) };
    // Ramanujan's perimeter of an ellipse, a 15, b 10.
    const a_: f64 = 15;
    const b_: f64 = 10;
    const h = (a_ - b_) * (a_ - b_) / ((a_ + b_) * (a_ + b_));
    const perim = std.math.pi * (a_ + b_) * (1 + 3 * h / (10 + std.math.sqrt(4 - 3 * h)));
    var e = try solid.sweep(&.{&prof}, &ell);
    defer e.deinit();
    try expectNear("sweep round an ellipse", &e, 6 * perim, 1e-3);
}

/// The length of the Bezier (0, 0) (20, 0) (20, 20) (40, 20), summed.
fn sCurveLength() f64 {
    var len: f64 = 0;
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
    return len;
}

/// Its volume within `rel` of `expected`, and valid.
fn expectNear(name: []const u8, s: *const Shape, expected: f64, rel: f64) !void {
    const v = try s.volume();
    const valid = try s.valid();
    std.debug.print("{s}: volume {d:.6} (expected {d:.6}, rel {e}), valid {}\n", .{ name, v, expected, (v - expected) / expected, valid });
    if (@abs(v - expected) > rel * expected) return error.VolumeMismatch;
    if (!valid) return error.InvalidSolid;
}

/// A 10 x 10 x 2 block's four upright edges filleted (r 1) and chamfered
/// (1), picked from `solid.edges` as the edges that run up; then its top
/// edges by box and by plane.
fn rounded() !void {
    const gpa = std.heap.page_allocator;
    const sq = square(0, 0, 10);
    var block = try extrude(&.{&sq}, 0, 2);
    defer block.deinit();
    const info = try solid.edges(gpa, &block);
    defer gpa.free(info);
    var up: [4]u32 = undefined;
    var k: usize = 0;
    for (info, 0..) |ed, i| {
        if (@abs(ed.a[0] - ed.b[0]) < 1e-9 and @abs(ed.a[1] - ed.b[1]) < 1e-9 and k < 4) {
            up[k] = @intCast(i);
            k += 1;
        }
    }
    if (info.len != 12 or k != 4) return error.WrongEdges;
    var f = try solid.round(&block, &up, 1, false);
    defer f.deinit();
    try expectSolid("block filleted", &f, 200 - 4 * (1 - std.math.pi / 4.0) * 2);
    var ch = try solid.round(&block, &up, 1, true);
    defer ch.deinit();
    try expectSolid("block chamfered", &ch, 200 - 4 * 0.5 * 2);
    // Too large: refused, not a crash.
    if (solid.round(&block, &up, 6, false)) |x| {
        var y = x;
        y.deinit();
        return error.ExpectedFailure;
    } else |e| std.debug.print("fillet too large -> error.{s} ({s})\n", .{ @errorName(e), solid.reason(e) });
    // The top face's edges: chamfered 0.5 by plane, filleted 0.5 by box.
    var n: usize = 0;
    var top = try solid.roundAt(&block, 2, 0.5, true, &n);
    defer top.deinit();
    std.debug.print("round at z 2: {d} edges\n", .{n});
    if (n != 4) return error.WrongEdges;
    // The chamfer's section (0.125 mm²) along its centroid's path round
    // the top (mitred at the corners).
    try expectSolid("top edges chamfered", &top, 200 - 0.125 * 4 * (10 - 1.0 / 3.0));
    var tb = try solid.roundIn(&block, .{ -1, -1, 1.9 }, .{ 11, 11, 2.1 }, 0.5, false);
    defer tb.deinit();
    const tv = try tb.volume();
    std.debug.print("top edges filleted by box: volume {d:.6}\n", .{tv});
    if (!(tv < 200 and tv > 200 - 4 * 10 * 0.25 * (1 - std.math.pi / 4.0) - 1e-6)) return error.VolumeMismatch;
    if (solid.roundIn(&block, .{ 50, 50, 50 }, .{ 60, 60, 60 }, 0.5, false)) |x| {
        var y = x;
        y.deinit();
        return error.ExpectedFailure;
    } else |e| if (e != error.NoEdgesInBox) return e;
}

// zparades' two backends, its exact geometry and OCCT, on the same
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
        const slot = try m.getOrPut(a, e.name.key);
        if (!slot.found_existing) slot.value_ptr.* = 0;
        slot.value_ptr.* += @abs(e.name.t1 - e.name.t0);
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
        for ([_]topo.Backend{ topo.exact.backend, zparades_occt.backend }, 0..) |be, i| {
            got[i] = be.run(be.ctx, a, cs.op, &.{cs.x}, &.{cs.y}) catch |e| {
                std.debug.print("topo {s}: backend {d} failed: {s} {s}\n", .{ cs.name, i, @errorName(e), if (i == 1) zparades_occt.lastError() else "" });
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

fn runsOf(w: topo.Wire) []const Seg {
    return w.segments;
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
    var s1 = zparades_occt.sweep(a, prof, try topo.Wire.init(a, ring.items)) catch |e| {
        std.debug.print("sweep: {s}\n", .{zparades_occt.lastError()});
        return e;
    };
    defer s1.deinit();
    try expectSolid("sweep round a circle", &s1, 6 * 2 * std.math.pi * 11);
    // Round a rounded rectangle 41.5 square, r 4: its centroid's path the
    // straight sides plus a circle of radius 5.
    const rr = try roundRect(a, 0, 0, 41.5, 41.5, 4);
    var s2 = try zparades_occt.sweep(a, prof, rr);
    defer s2.deinit();
    try expectSolid("sweep round a rounded rectangle", &s2, 6 * (4 * 33.5 + 2 * std.math.pi * 5));
    // Clockwise, the same profile sweeps inward: centroid at radius 3.
    var s3 = try zparades_occt.sweep(a, prof, try rr.reversed(a));
    defer s3.deinit();
    try expectSolid("sweep inward (clockwise spine)", &s3, 6 * (4 * 33.5 + 2 * std.math.pi * 3));

    // A Gridfinity-style 1 x 1 bin, 3 units high: the base's foot a
    // rounded rectangle 35.6 square (r 0.8); its stepped chamfer (0.8 at
    // 45 degrees, 1.8 upright, 2.15 at 45 degrees) swept round it, so its
    // top is 41.5 square, r 3.75; the inside filled; a wall to 21 mm with a
    // cavity 1.2 in from it, floor at 5.95.
    const foot = try roundRect(a, 0, 0, 35.6, 35.6, 0.8);
    const chamfer = try polygonFace(a, &.{ tp(0, 0), tp(0.8, 0.8), tp(0.8, 2.6), tp(2.95, 4.75), tp(0, 4.75) });
    var base_ring = try zparades_occt.sweep(a, chamfer, foot);
    defer base_ring.deinit();
    var core = try extrude(&.{runsOf(foot)}, 0, 4.75);
    defer core.deinit();
    const top = try roundRect(a, 0, 0, 41.5, 41.5, 3.75);
    var wall = try extrude(&.{runsOf(top)}, 4.75, 21);
    defer wall.deinit();
    const inner = try roundRect(a, 0, 0, 41.5 - 2.4, 41.5 - 2.4, 3.75 - 1.2);
    var cavity = try extrude(&.{runsOf(inner)}, 5.95, 22);
    defer cavity.deinit();
    var joined = try solid.fuseAll(&.{ &base_ring, &core, &wall });
    defer joined.deinit();
    var bin = try solid.cut(&joined, &cavity);
    defer bin.deinit();
    const v = try bin.volume();
    const valid = try bin.valid();
    std.debug.print("gridfinity-style bin: volume {d:.3} mm3, valid {}\n", .{ v, valid });
    if (!valid) return error.Invalid;
    // GRAVEN_SWEEP_OBJ=file: the bin's mesh written there, to look at.
    if (std.c.getenv("GRAVEN_SWEEP_OBJ")) |path| {
        const m = try solid.mesh.mesh(a, &bin, 0.02, 0.2);
        var out: std.ArrayList(u8) = .empty;
        for (0..m.xyz.len / 3) |i| try out.print(a, "v {d} {d} {d}\n", .{ m.xyz[3 * i], m.xyz[3 * i + 1], m.xyz[3 * i + 2] });
        for (0..m.idx.len / 3) |i| try out.print(a, "f {d} {d} {d}\n", .{ m.idx[3 * i] + 1, m.idx[3 * i + 1] + 1, m.idx[3 * i + 2] + 1 });
        for (0..m.edges.len / 2) |i| try out.print(a, "l {d} {d}\n", .{ m.edges[2 * i] + 1, m.edges[2 * i + 1] + 1 });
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
    const outline = [_]Seg{ line(-10, -5, 10, -5), line(10, -5, 10, 5), line(10, 5, -10, 5), line(-10, 5, -10, -5) };
    // The hole one whole arc (OCCT's own circle, so its sections are too).
    const hole = [_]Seg{.{ .arc = g.Arc.circle(pt(5, -2.5), 2, 0, 2 * std.math.pi) }};
    var block_ = try extrude(&.{ &outline, &hole }, 0, 5);
    defer block_.deinit();
    const block = &block_;
    // Across y at the hole's centre, looking along +y (x across, z up):
    // two rectangles, 20 x 5 less the hole's 4.
    const front: zparades_occt.Plane = .{ .o = .{ 0, -2.5, 0 }, .x = .{ 1, 0, 0 }, .n = .{ 0, -1, 0 } };
    const fs = try zparades_occt.section(a, block, front);
    var area: f64 = 0;
    for (fs) |f| area += @abs(f.area());
    std.debug.print("section across y: {d} faces, area {d:.6} (80)\n", .{ fs.len, area });
    if (fs.len != 2 or @abs(area - 80) > 1e-6) return error.Section;
    // Level at z 2.5: the block's outline with the hole, the hole an arc.
    const level: zparades_occt.Plane = .{ .o = .{ 0, 0, 2.5 }, .x = .{ 1, 0, 0 }, .n = .{ 0, 0, 1 } };
    const ls = try zparades_occt.section(a, block, level);
    if (ls.len != 1 or ls[0].holes.len != 1) return error.Section;
    const arcs = for (ls[0].holes[0].segments) |sg| {
        if (sg != .arc) break false;
    } else true;
    const larea = @abs(ls[0].area());
    std.debug.print("section level: {d} hole, arcs whole {}, area {d:.6} ({d:.6})\n", .{ ls[0].holes.len, arcs, larea, 200 - std.math.pi * 4 });
    if (!arcs or @abs(larea - (200 - std.math.pi * 4)) > 1e-6) return error.Section;
    // A circle r 1.5 drawn on a plane square to x, at y 2.5, z 2.5, swept
    // through all and cut out: a hole along x, 20 long.
    const side: zparades_occt.Plane = .{ .o = .{ 0, 2.5, 2.5 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const ring = try topo.Wire.init(a, &.{topo.Edge.arc(.{ .x = 0, .y = 0 }, 1.5, 0, 2 * std.math.pi, .{ .key = 1 })});
    const disc = try topo.Face.fromWire(a, ring);
    var bored_ = try zparades_occt.cutFaces(a, block, side, &.{disc}, -std.math.inf(f64), std.math.inf(f64));
    defer bored_.deinit();
    const bored = &bored_;
    try expectSolid("2D circle cut through along x", bored, 5 * (200 - std.math.pi * 4) - 20 * std.math.pi * 2.25);
    // Only 3 deep from the plane at x 7 inward (d -3 .. 0 along +x).
    const end: zparades_occt.Plane = .{ .o = .{ 10, 2.5, 2.5 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    var blind = try zparades_occt.cutFaces(a, block, end, &.{disc}, -3, 1);
    defer blind.deinit();
    try expectSolid("2D circle cut 3 deep from the end", &blind, 5 * (200 - std.math.pi * 4) - 3 * std.math.pi * 2.25);
    // The bored block's section across x at 0: the bore a hole in it.
    const across: zparades_occt.Plane = .{ .o = .{ 0, 0, 0 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const xs = try zparades_occt.section(a, bored, across);
    if (xs.len != 1 or xs[0].holes.len != 1) return error.Section;
    std.debug.print("section of the bored block across x: area {d:.6} ({d:.6})\n", .{ @abs(xs[0].area()), 50 - std.math.pi * 2.25 });
    if (@abs(@abs(xs[0].area()) - (50 - std.math.pi * 2.25)) > 1e-6) return error.Section;
}

fn volumeOf(s: *const Shape) !f64 {
    if (!try s.valid()) return error.InvalidSolid;
    return s.volume();
}

/// Projection modes (the owner, 2026-12-08): a hollow box (20 cube about
/// x and y 0, z 0 to 20, walls 2) and a block behind it (x -30 to -20); a
/// disc r 2 drawn on a plane at x 15 facing +x, cast toward -x.
fn projections() !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pi = std.math.pi;
    const sq = square(-10, -10, 20);
    var outer = try extrude(&.{&sq}, 0, 20);
    defer outer.deinit();
    const isq = square(-8, -8, 16);
    var cav = try extrude(&.{&isq}, 2, 18);
    defer cav.deinit();
    var box = try solid.cut(&outer, &cav);
    defer box.deinit();
    const bsq = [_]Seg{ line(-30, -10, -20, -10), line(-20, -10, -20, 10), line(-20, 10, -30, 10), line(-30, 10, -30, -10) };
    var back = try extrude(&.{&bsq}, 0, 20);
    defer back.deinit();
    const plane: zparades_occt.Plane = .{ .o = .{ 15, 0, 10 }, .x = .{ 0, 1, 0 }, .n = .{ 1, 0, 0 } };
    const ring = try topo.Wire.init(a, &.{topo.Edge.arc(.{ .x = 0, .y = 0 }, 2, 0, 2 * pi, .{ .key = 1 })});
    const disc = try topo.Face.fromWire(a, ring);
    const solids_ = [_]*const Shape{ &box, &back };
    const v0 = [2]f64{ try volumeOf(&box), try volumeOf(&back) };
    const disc_area = pi * 4;
    const Case = struct { name: []const u8, mode: zparades_occt.ProjectMode, depth: f64 = std.math.inf(f64), raise: bool = false, chosen: ?[]const bool = null, dv: [2]f64 };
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
        const r = try zparades_occt.project(a, &solids_, k.chosen, plane, &.{disc}, k.mode, k.depth, k.raise);
        defer r.deinit(a);
        for (0..2) |i| {
            const v = try volumeOf(&r.out[i]);
            const kv: f64 = if (r.kept[i]) |*x| try volumeOf(x) else 0;
            std.debug.print("project, {s}: solid {d} changed {d:.6} (expected {d:.6}), kept {d:.6}\n", .{ k.name, i, v - v0[i], k.dv[i], kv });
            if (@abs(v - v0[i] - k.dv[i]) > 1e-5) return error.VolumeMismatch;
            if (@abs(kv - @abs(k.dv[i])) > 1e-5) return error.VolumeMismatch;
        }
    }
    // Onto a curve: a cylinder r 10 upright at the origin, the disc
    // following its surface 1 deep: about the disc's area, a little more
    // (the patch is bent round, and the pocket widens inward less).
    const cyl_c = [_]Seg{.{ .arc = g.Arc.circle(pt(0, 0), 10, 0, 2 * pi) }};
    var cyl = try extrude(&.{&cyl_c}, 0, 20);
    defer cyl.deinit();
    const r = try zparades_occt.project(a, &.{&cyl}, null, plane, &.{disc}, .follow, 1, false);
    defer r.deinit(a);
    const cv = try volumeOf(&r.out[0]);
    const removed = try volumeOf(&cyl) - cv;
    std.debug.print("project onto a cylinder, following it 1 deep: removed {d:.4} (flat {d:.4})\n", .{ removed, disc_area });
    if (!(removed > disc_area * 0.8 and removed < disc_area * 1.2)) return error.VolumeMismatch;
}

/// The generated direct bindings (occt/solid.zig over occt/direct.zig, no
/// shim): vtable slots, an exception through the catch frame, then
/// extrusions, a pocket and sweeps, checked against exact volumes.
/// for the same curves (and exact volumes where there are any).
fn direct() !void {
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
    // here one whole arc.
    const plate = [_]g.Segment{ L(0, 0, 20, 0), L(20, 0, 20, 10), L(20, 10, 0, 10), L(0, 10, 0, 0) };
    const hole = [_]g.Segment{.{ .arc = g.Arc.circle(.{ .x = 5, .y = 5 }, 2, 0, 2 * pi) }};
    var body = try solid.extrude(&.{ &plate, &hole }, 0, 2);
    defer body.deinit();
    const body_v = (200 - pi * 4) * 2;
    try near("direct: plate with a hole", try body.volume(), body_v, 1e-9);
    // The same hole as four exact conics.
    const sh = circle(5, 5, 2);
    var conic_body = try extrude(&.{ &plate, &sh }, 0, 2);
    defer conic_body.deinit();
    try near("direct: plate, hole as conics", try conic_body.volume(), try body.volume(), 1e-9);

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
    // an ellipse 30 x 20 (here one arc), and a hole along a line.
    const prof = [_]g.Segment{ L(-1, 0, 1, 0), L(1, 0, 1, 3), L(1, 3, -1, 3), L(-1, 3, -1, 0) };
    const s_curve = [_]g.Segment{.{ .cubic = .{ P{ .x = 0, .y = 0 }, P{ .x = 20, .y = 0 }, P{ .x = 20, .y = 20 }, P{ .x = 40, .y = 20 } } }};
    var sw = try solid.sweep(&.{&prof}, &s_curve);
    defer sw.deinit();
    try near("direct: sweep along a Bezier", try sw.volume(), 6 * sCurveLength(), 1e-3);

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

    // Results kept by input hash (`ResultCache`): the same program run
    // again takes its three solids from the cache; a changed depth runs
    // the extrusion it changes and what follows from it.
    {
        var rc: engine.ResultCache = .{ .gpa = gpa };
        defer rc.deinit();
        var volumes: [3]f64 = undefined;
        for (0..3) |run| {
            var cb: topo.Block = .init(gpa, .{ .solids = eng.solids(), .cache = rc.cache() });
            defer cb.deinit();
            const top: f64 = if (run == 2) 1.5 else 3;
            // The second run's operations stand one further on: kept
            // results are found by hash, not place.
            if (run == 1) _ = cb.wire(try topo.roundRect(a, 0, 0, 1, 1, 0, 50));
            const p2 = cb.face(cb.wire(try topo.roundRect(a, 10, 5, 20, 10, 0, 100)), &.{});
            const h2 = cb.face(cb.wire(.{ .segments = &.{.{ .arc = g.Arc.circle(.{ .x = 5, .y = 5 }, 2, 0, 2 * std.math.pi) }} }), &.{});
            const body2 = cb.extrude(cb.cut(p2, h2), .of(0), .of(2));
            const tool2 = cb.extrude(cb.face(cb.wire(try topo.roundRect(a, 14, 5, 4, 4, 0, 200)), &.{}), .of(1), .of(top));
            const done2 = cb.cutSolid(body2, tool2);
            try cb.end();
            volumes[run] = try eng.solids().volumeOf(cb.get(done2));
            // Its faces' names, taken from the cache, are this block's.
            for (try cb.faceNames(a, done2)) |fnm| if (fnm) |nm| if (cb.index.get(nm.op) == null) return error.NameNotPlaced;
        }
        std.debug.print("block results cached: {d} hits, {d} misses, {d} kept; volumes {d:.6} {d:.6} {d:.6}\n", .{ rc.hits, rc.misses, rc.count(), volumes[0], volumes[1], volumes[2] });
        if (rc.hits != 4 or rc.misses != 5) return error.CacheMismatch;
        if (@abs(volumes[0] - want) > 1e-6 or @abs(volumes[1] - want) > 1e-6) return error.VolumeMismatch;
        if (@abs(volumes[2] - ((200 - 4 * std.math.pi) * 2 - 8)) > 1e-6) return error.VolumeMismatch;
    }

    // Faces by the operation and role that made them, through a cut and a
    // rounding: a plate 20 x 10 x 2 (sides keyed 100..103), a boss 6 x 4
    // cut 1 deep into its top (sides 200..203), then every edge of the
    // plate's top rounded by name (its outline and the recess's rim).
    {
        var nb: topo.Block = .init(gpa, .{ .solids = eng.solids() });
        defer nb.deinit();
        const plate_s = nb.extrude(nb.face(nb.wire(try topo.roundRect(a, 10, 5, 20, 10, 0, 100)), &.{}), .of(0), .of(2));
        const boss = nb.extrude(nb.face(nb.wire(try topo.roundRect(a, 10, 5, 6, 4, 0, 200)), &.{}), .of(1), .of(3));
        const recessed = nb.cutSolid(plate_s, boss);
        const rounded_s = nb.at(@src()).roundFaces(recessed, &.{.{ .op = plate_s.id, .role = .top }}, .of(0.5), false);
        nb.end() catch |e| {
            std.debug.print("names block: {f}\n", .{nb.failure().?});
            return e;
        };
        const Count = struct {
            fn of(ns: []const ?topo.block.FaceName, op: topo.block.OpId) [4]usize {
                var c: [4]usize = .{ 0, 0, 0, 0 }; // bottom, top, sides, unnamed
                for (ns) |n| {
                    const x = n orelse {
                        c[3] += 1;
                        continue;
                    };
                    if (x.op != op) continue;
                    switch (x.role) {
                        .bottom => c[0] += 1,
                        .top => c[1] += 1,
                        .side => c[2] += 1,
                        .file_face => {},
                    }
                }
                return c;
            }
        };
        const cn = try nb.faceNames(a, recessed);
        const cp = Count.of(cn, plate_s.id);
        const cb = Count.of(cn, boss.id);
        std.debug.print("names after the cut: {d} faces; plate bottom {d}, top {d}, sides {d}; boss sides {d}, bottom {d}; unnamed {d}\n", .{ cn.len, cp[0], cp[1], cp[2], cb[2], cb[0], cp[3] });
        if (cn.len != 11 or cp[0] != 1 or cp[1] != 1 or cp[2] != 4 or cb[2] != 4 or cb[0] != 1 or cp[3] != 0) return error.FaceNames;
        const rn = try nb.faceNames(a, rounded_s);
        const rp = Count.of(rn, plate_s.id);
        const rb = Count.of(rn, boss.id);
        const rv = try eng.solids().volumeOf(nb.get(rounded_s));
        const base = 400 - 24;
        std.debug.print("names after rounding the plate's top: {d} faces; plate bottom {d}, top {d}, sides {d}; boss sides {d}; new (unnamed) {d}; volume {d:.6} (unrounded {d})\n", .{ rn.len, rp[0], rp[1], rp[2], rb[2], rp[3], rv, base });
        if (rp[1] != 1 or rp[2] != 4 or rb[2] != 4 or rp[3] != 8) return error.FaceNames;
        if (!(rv < base and rv > base - (60 + 20) * 0.25)) return error.VolumeMismatch;
        // A reference to a face the solid lacks.
        var nb2: topo.Block = .init(gpa, .{ .solids = eng.solids() });
        defer nb2.deinit();
        const p2 = nb2.extrude(nb2.face(nb2.wire(try topo.roundRect(a, 0, 0, 4, 4, 0, 300)), &.{}), .of(0), .of(1));
        _ = nb2.roundFaces(p2, &.{.{ .op = p2.id, .role = .{ .side = 999 } }}, .of(0.2), false);
        if (nb2.end()) |_| return error.ExpectedFailure else |_| std.debug.print("names: {f}\n", .{nb2.failure().?});
    }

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

    // As Wasm extensions call it: a box with its top edges filleted, a
    // refusal with the engine's reason, and one with the operation's own.
    var eng2 = eng;
    var ss: rpc.Session = .init(gpa, .{ .name = "wasm", .exposes = .full }, .full, .{ .solids = eng2.solids() });
    defer ss.deinit();
    const sw = try ss.putWire(try topo.roundRect(a, 0, 0, 10, 10, 0, 500));
    const sf = try ss.call("geom.face", &.{ .{ .handle = sw }, .{ .handles = &.{} } });
    const sb = try ss.call("solids.extrude", &.{ .{ .handle = sf }, .{ .num = 0 }, .{ .word = "10 mm" } });
    const top = try ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = -6 }, .{ .num = -6 }, .{ .num = 9.9 }, .{ .num = 6 }, .{ .num = 6 }, .{ .num = 10.1 }, .{ .num = 1 } });
    const tv = (try ss.callAny("solids.volume", &.{.{ .handle = top }})).num;
    // Each top edge loses (1 - π/4) mm² along its 10 mm, the corners less.
    std.debug.print("engine through rpc: top edges filleted, volume {d:.6} (box 1000)\n", .{tv});
    if (!(tv < 1000 and tv > 1000 - 4 * 10 * (1 - std.math.pi / 4.0) - 1e-6)) return error.VolumeMismatch;
    // A block as an app's fabrication plans might be: two faces extruded as
    // one, a compound with a third solid, its top edges at z = 4 filleted.
    {
        var fb: topo.Block = .init(gpa, .{ .solids = eng2.solids() });
        defer fb.deinit();
        const two = fb.fuse(fb.face(fb.wire(try topo.roundRect(a, 0, 0, 10, 10, 0, 600)), &.{}), fb.face(fb.wire(try topo.roundRect(a, 20, 0, 10, 10, 0, 700)), &.{}));
        const lower = fb.extrude(two, .of(0), .of(4));
        const cap = fb.extrude(fb.face(fb.wire(try topo.roundRect(a, 40, 0, 10, 10, 0, 800)), &.{}), .of(0), .of(4));
        const whole = fb.roundAt(fb.compound(&.{ lower, cap }), .of(4), .of(0.5), false);
        fb.end() catch |e| {
            std.debug.print("fab block: {f}\n", .{fb.failure().?});
            return e;
        };
        const fv = try eng2.solids().volumeOf(fb.get(whole));
        std.debug.print("fab-like block: 3 faces extruded, compound, top edges filleted: volume {d:.6} (square 1200)\n", .{fv});
        if (!(fv < 1200 and fv > 1200 - 3 * 40 * 0.25 * (1 - std.math.pi / 4.0) - 1e-6)) return error.VolumeMismatch;
    }
    // Holes as a recorded step. A plate with two round holes made with it
    // (one through, one blind), as a part made of prisms has them: the
    // through one countersunk and the blind one given its drill point by
    // countersinks alone, then a whole hole with a counterbore.
    {
        var fb: topo.Block = .init(gpa, .{ .solids = eng2.solids() });
        defer fb.deinit();
        const pi = std.math.pi;
        const outer = fb.wire(try topo.roundRect(a, 0, 0, 40, 20, 0, 950));
        const through = fb.wire((try tCircle(a, -12, 0, 2, 960)).outer);
        const blind = fb.wire((try tCircle(a, 0, 0, 2, 970)).outer);
        // Two slabs, one on the other, held unjoined.
        const drilled = fb.compound(&.{
            fb.extrude(fb.face(outer, &.{through}), .of(0), .of(4)),
            fb.extrude(fb.face(outer, &.{ through, blind }), .of(4), .of(10)),
        });
        const sunk = fb.hole(drilled, &.{.{ .o = .{ -12, 0, 10 }, .d = .{ 0, 0, -1 } }}, .{ .diameter = .of(0), .cut = .countersink, .cut_diameter = .of(8), .cut_angle = .of(pi / 2.0) });
        const pointed = fb.hole(sunk, &.{.{ .o = .{ 0, 0, 4 }, .d = .{ 0, 0, -1 } }}, .{ .diameter = .of(0), .cut = .countersink, .cut_diameter = .of(4), .cut_angle = .of(pi / 2.0) });
        // Cut off before its point, under where the last hole comes through: nothing of it is left.
        const short = fb.hole(pointed, &.{.{ .o = .{ 12, 0, 0 }, .d = .{ 0, 0, 1 } }}, .{ .diameter = .of(0), .depth = .of(1), .cut = .countersink, .cut_diameter = .of(4), .cut_angle = .of(pi / 2.0) });
        const bored = fb.hole(short, &.{.{ .o = .{ 12, 0, 10 }, .d = .{ 0, 0, -1 } }}, .{ .diameter = .of(4), .cut = .counterbore, .cut_diameter = .of(8), .cut_depth = .of(3) });
        fb.end() catch |e| {
            std.debug.print("holes: {f}\n", .{fb.failure().?});
            return e;
        };
        const hv = try eng2.solids().volumeOf(fb.get(bored));
        // The cone from 4 to 2 over 2 mm less the bore's cylinder there; the
        // drill's cone; the bore and its counterbore.
        const left = 8000.0 - pi * 4.0 * 10.0 - pi * 4.0 * 6.0 - (pi * 2.0 / 3.0 * (16.0 + 8.0 + 4.0) - pi * 4.0 * 2.0) - pi * 4.0 * 2.0 / 3.0 - (pi * 4.0 * 7.0 + pi * 16.0 * 3.0);
        std.debug.print("holes recorded: volume {d:.6} ({d:.6})\n", .{ hv, left });
        if (@abs(hv - left) > 1e-6) return error.VolumeMismatch;
    }
    // Optional operations, as an app might skip a face or a rounding that
    // fails and goes on: a flat extrusion left out of the compound, a
    // rounding too large giving its solid back unchanged.
    {
        var fb: topo.Block = .init(gpa, .{ .solids = eng2.solids() });
        defer fb.deinit();
        const sq = fb.face(fb.wire(try topo.roundRect(a, 0, 0, 10, 10, 0, 900)), &.{});
        const good = fb.optional().extrude(sq, .of(0), .of(4));
        const flat = fb.optional().extrude(sq, .of(2), .of(2));
        const both = fb.compound(&.{ good, flat });
        const kept = fb.at(@src()).optional().roundAt(both, .of(4), .of(30), false);
        try fb.end();
        const kv = try eng2.solids().volumeOf(fb.get(kept));
        std.debug.print("optional ops: {d} skipped ({f}; {f}), volume {d:.6} (400), flat present: {}\n", .{ fb.skips().len, fb.skips()[0], fb.skips()[1], kv, fb.has(flat) });
        if (fb.skips().len != 2 or fb.has(flat) or @abs(kv - 400) > 1e-6) return error.OptionalMismatch;
    }

    // External geometry: a STEP file read in a block, checked by its
    // SHA-256; the same block with a stale hash refused.
    {
        const Disk = struct {
            fn read(_: ?*anyopaque, ar: std.mem.Allocator, p: []const u8) anyerror![]const u8 {
                return std.Io.Dir.cwd().readFileAlloc(std.Options.debug_io, p, ar, .limited(64 << 20));
            }
        };
        // The STEP file written above (two solids, the second a plate with a hole).
        const file = "fdm_test.step";
        const bytes = try Disk.read(null, a, file);
        var xb: topo.Block = .init(gpa, .{ .solids = eng.solids(), .files = .{ .read = Disk.read } });
        defer xb.deinit();
        const cap = xb.step(file, topo.block.sha256Of(bytes));
        try xb.end();
        const cv = try eng.solids().volumeOf(xb.get(cap));
        std.debug.print("step in a block: {s}, volume {d:.3} mm3\n", .{ file, cv });
        if (@abs(cv - (200 - std.math.pi * 4) * 2) > 1e-3) return error.VolumeMismatch;
        var stale: topo.Block = .init(gpa, .{ .solids = eng.solids(), .files = .{ .read = Disk.read } });
        defer stale.deinit();
        _ = stale.step(file, @splat(0));
        if (stale.end()) |_| return error.ExpectedFailure else |_| std.debug.print("step, stale hash: {f}\n", .{stale.failure().?});
    }

    var mb: [200]u8 = undefined;
    if (ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = 50 }, .{ .num = 50 }, .{ .num = 50 }, .{ .num = 60 }, .{ .num = 60 }, .{ .num = 60 }, .{ .num = 1 } })) |_| return error.ExpectedFailure else |e| std.debug.print("refusal: {s}: {s}\n", .{ @errorName(e), ss.message(&mb) });
    if (ss.call("solids.fillet_in", &.{ .{ .handle = sb }, .{ .num = -6 }, .{ .num = -6 }, .{ .num = 9.9 }, .{ .num = 6 }, .{ .num = 6 }, .{ .num = 10.1 }, .{ .num = 30 } })) |_| return error.ExpectedFailure else |e| std.debug.print("refusal: {s}: {s}\n", .{ @errorName(e), ss.message(&mb) });
}

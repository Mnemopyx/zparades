//! Faces named by the operation and role that made them (`topo.block.
//! FaceName`), carried through later operations by OCCT's own history.
//!
//! A `Tracker` holds named faces. While one is set as `solid.tracker`,
//! every builder `solid.zig` runs reports to it: a builder's Modified and
//! IsDeleted (booleans, transforms, fillets) and a history's (merging of
//! faces in one surface) move each name onto the faces its face became,
//! and extrusions and sweeps name the faces they make (caps: bottom and
//! top; sides: the 2D edge swept, by its `Name`). Faces a fillet makes stay
//! unnamed. Naming never fails an operation: a step that cannot be traced
//! loses names, nothing else.

const std = @import("std");
const topo = @import("graven_topo");
const solid = @import("solid.zig");
const d = solid.d;

const Allocator = std.mem.Allocator;
const Segment = topo.curve.Segment;
pub const FaceName = topo.block.FaceName;
pub const OpId = topo.block.OpId;

pub const Named = struct { face: d.TopoDS_Shape, name: FaceName };

pub const Tracker = struct {
    a: Allocator,
    faces: std.ArrayList(Named) = .empty,
    /// The operation new faces are named after (null: they stay unnamed).
    op: ?OpId = null,
    /// The profile's 2D edges' names, run by run as its wires are given,
    /// for the next extrusion or sweep.
    edge_names: ?[]const []const topo.Name = null,

    pub fn deinit(t: *Tracker) void {
        for (t.faces.items) |*n| n.face.deinit();
        t.faces.deinit(t.a);
    }

    /// Names `face` (a copy is kept).
    pub fn add(t: *Tracker, face: *const d.TopoDS_Shape, name: FaceName) void {
        t.faces.append(t.a, .{ .face = face.clone(), .name = name }) catch {};
    }

    /// The named faces of another solid, carried into this operation.
    pub fn addAll(t: *Tracker, from: []const Named) void {
        for (from) |n| t.add(&n.face, n.name);
    }

    /// Each named face moved onto what `mk` made of it: dropped if it
    /// deleted it, onto its modified faces if any, kept as it is otherwise.
    pub fn step(t: *Tracker, mk: *d.BRepBuilderAPI_MakeShape) void {
        t.remap(mk, struct {
            fn deleted(m: *d.BRepBuilderAPI_MakeShape, f: *const d.TopoDS_Shape) bool {
                return m.IsDeleted(f) catch true;
            }
            fn modified(m: *d.BRepBuilderAPI_MakeShape, f: *const d.TopoDS_Shape) ?*const d.ListOfShape {
                return m.Modified(f) catch null;
            }
        });
    }

    /// The same through a history (ShapeUpgrade_UnifySameDomain's).
    pub fn stepHistory(t: *Tracker, h: *const d.BRepTools_History) void {
        t.remap(h, struct {
            fn deleted(m: *const d.BRepTools_History, f: *const d.TopoDS_Shape) bool {
                return m.IsRemoved(f) catch true;
            }
            fn modified(m: *const d.BRepTools_History, f: *const d.TopoDS_Shape) ?*const d.ListOfShape {
                return m.Modified(f) catch null;
            }
        });
    }

    fn remap(t: *Tracker, src: anytype, comptime H: type) void {
        var out: std.ArrayList(Named) = .empty;
        for (t.faces.items) |*n| {
            defer n.face.deinit();
            if (H.deleted(src, &n.face)) continue;
            const l = H.modified(src, &n.face) orelse continue;
            if (l.asConst(d.NCollection_BaseList).Extent() == 0) {
                out.append(t.a, .{ .face = n.face.clone(), .name = n.name }) catch {};
                continue;
            }
            const Ctx = struct { t: *Tracker, out: *std.ArrayList(Named), name: FaceName };
            solid.eachInList(l, Ctx{ .t = t, .out = &out, .name = n.name }, struct {
                fn f(c: Ctx, s: *const d.TopoDS_Shape) !void {
                    if (try s.ShapeType() != .FACE) return;
                    c.out.append(c.t.a, .{ .face = s.clone(), .name = c.name }) catch {};
                }
            }.f) catch {};
        }
        t.faces.deinit(t.a);
        t.faces = out;
    }

    /// The faces an extrusion or sweep `mk` made from the face `base`
    /// (its wires drawn in `f` from `runs`, the edges' names
    /// `edge_names`): each side after the 2D edge it was swept from, and
    /// its caps as bottom and top where asked.
    pub fn made(t: *Tracker, mk: *d.BRepPrimAPI_MakeSweep, base: *const d.TopoDS_Shape, f: solid.Frame, runs: []const []const Segment, bottom: bool, top: bool) void {
        const op = t.op orelse return;
        if (bottom) if (mk.FirstShape()) |s0| {
            var s = s0;
            defer s.deinit();
            t.addFaces(&s, .{ .op = op, .role = .bottom });
        } else |_| {};
        if (top) if (mk.LastShape()) |s0| {
            var s = s0;
            defer s.deinit();
            t.addFaces(&s, .{ .op = op, .role = .top });
        } else |_| {};
        const names = t.edge_names orelse return;
        var x: solid.Explorer = undefined;
        x.init(base, .EDGE) catch return;
        defer x.deinit();
        var st = false;
        const ms = mk.as(d.BRepBuilderAPI_MakeShape);
        while (x.next(&st) catch null) |e| {
            const name = sourceOf(solid.asEdge(e), f, runs, names) orelse continue;
            const l = ms.Generated(e) catch continue;
            const Ctx = struct { t: *Tracker, name: FaceName };
            solid.eachInList(l, Ctx{ .t = t, .name = .{ .op = op, .role = .{ .side = name } } }, struct {
                fn g(c: Ctx, s: *const d.TopoDS_Shape) !void {
                    if (try s.ShapeType() == .FACE) c.t.add(s, c.name);
                }
            }.g) catch {};
        }
    }

    fn addFaces(t: *Tracker, s: *const d.TopoDS_Shape, name: FaceName) void {
        var x: solid.Explorer = undefined;
        x.init(s, .FACE) catch return;
        defer x.deinit();
        var st = false;
        while (x.next(&st) catch null) |fc| t.add(fc, name);
    }

    /// Only the named faces `result` has, each once (the first name kept
    /// where two came onto one face).
    pub fn keepOnly(t: *Tracker, result: *const d.TopoDS_Shape) void {
        var m: solid.ShapeMap = undefined;
        m.of(result, .FACE) catch {
            t.deinit();
            t.faces = .empty;
            return;
        };
        defer m.deinit();
        const seen = t.a.alloc(bool, m.count() + 1) catch return;
        defer t.a.free(seen);
        @memset(seen, false);
        var out: std.ArrayList(Named) = .empty;
        for (t.faces.items) |*n| {
            const i = m.index(&n.face) catch 0;
            if (i == 0 or seen[i]) {
                n.face.deinit();
                continue;
            }
            seen[i] = true;
            out.append(t.a, n.*) catch n.face.deinit();
        }
        t.faces.deinit(t.a);
        t.faces = out;
    }

    /// The names handed over (the tracker is left empty).
    pub fn take(t: *Tracker) []Named {
        const s = t.faces.toOwnedSlice(t.a) catch return &.{};
        return s;
    }
};

/// The 2D edge `e` was made from: the segment of `runs` (drawn in `f`)
/// whose ends and middle lie nearest it.
fn sourceOf(e: *const d.TopoDS_Edge, f: solid.Frame, runs: []const []const Segment, names: []const []const topo.Name) ?topo.Name {
    const info = solid.edgeInfo(e) catch return null;
    if (info.degenerate) return null;
    var best: ?topo.Name = null;
    var best_d: f64 = std.math.inf(f64);
    for (runs, 0..) |run, ri| {
        if (ri >= names.len) break;
        for (run, 0..) |sg, si| {
            if (si >= names[ri].len) break;
            const p0 = f.at(sg.start());
            const p1 = f.at(sg.end());
            const pm = f.at(sg.at(0.5));
            const dm = dist(pm, info.mid);
            const de = @min(dist(p0, info.a) + dist(p1, info.b), dist(p0, info.b) + dist(p1, info.a));
            // Its ends decide (a curve's parameter middle may differ from
            // OCCT's); its middle only between edges with the same ends.
            if (de > 1e-4) continue;
            const dd = de + 1e-3 * dm;
            if (dd < best_d) {
                best_d = dd;
                best = names[ri][si];
            }
        }
    }
    return best;
}

fn dist(p: d.gp_Pnt, q: [3]f64) f64 {
    return solid.norm3(.{ p.coord.x - q[0], p.coord.y - q[1], p.coord.z - q[2] });
}

/// A shape's faces, in the engine's order (TopExp's map), each with its
/// name from `named` or null.
pub fn faceNames(a: Allocator, s: *const d.TopoDS_Shape, named: []const Named) ![]const ?FaceName {
    var m: solid.ShapeMap = undefined;
    try m.of(s, .FACE);
    defer m.deinit();
    const out = try a.alloc(?FaceName, m.count());
    @memset(out, null);
    for (named) |*n| {
        const i = try m.index(&n.face);
        if (i > 0 and out[i - 1] == null) out[i - 1] = n.name;
    }
    return out;
}

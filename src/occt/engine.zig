//! OCCT as a block's 3D engine (`topo.block.Solids`): solids made by
//! `solid.zig` over the generated direct bindings. Each solid is an OCCT
//! shape held on the heap until the block releases it.
//!
//!     var eng: Engine = .{ .gpa = gpa };
//!     var b: topo.Block = .init(gpa, .{ .solids = eng.solids() });

const std = @import("std");
const topo = @import("zparades");
const solid = @import("solid.zig");
const read = solid.read;
const names = solid.names;

const Allocator = std.mem.Allocator;
const Solids = topo.block.Solids;
const Solid = topo.block.Solid;
const Plane3 = topo.block.Plane;
const Face = topo.Face;
const FaceName = topo.block.FaceName;
const FaceRef = topo.block.FaceRef;
const OpId = topo.block.OpId;
const Wire = topo.Wire;

/// A block's solid: its shape and its named faces.
const Held = struct { shape: solid.Shape, names: []names.Named = &.{} };

pub const Engine = struct {
    gpa: Allocator,
    why: []const u8 = "",
    /// The operation running (`tag`): what new faces are named after.
    op: ?OpId = null,

    pub fn solids(e: *Engine) Solids {
        return .{
            .ctx = e,
            .kernel = "OCCT 8.0.1",
            .extrude = extrude,
            .cut = cut,
            .sweep = sweep,
            .volume = volume,
            .release = release,
            .why = whyOf,
            .fuse = fuse,
            .common = common,
            .translate = translate,
            .roundIn = roundIn,
            .roundAlong = roundAlong,
            .section = section,
            .cutFaces = cutFaces,
            .hole = hole,
            .rod = rod,
            .turn = turn,
            .compound = compound,
            .roundAt = roundAt,
            .valid = valid,
            .readStep = readStep,
            .tag = tag,
            .faceNames = faceNames,
            .roundFaces = roundFaces,
        };
    }

    fn held(s: Solid) *Held {
        return @ptrCast(@alignCast(s.ptr));
    }

    /// The shape behind a block's solid.
    pub fn shape(s: Solid) *solid.Shape {
        return &held(s).shape;
    }

    /// A shape handed to the engine: a block's solid owning it (no names).
    pub fn hold(e: *Engine, sh: solid.Shape) !Solid {
        return e.holdNamed(sh, &.{});
    }

    fn holdNamed(e: *Engine, sh: solid.Shape, ns: []names.Named) !Solid {
        var s = sh;
        const p = e.gpa.create(Held) catch |err| {
            s.deinit();
            freeNames(e.gpa, ns);
            return err;
        };
        p.* = .{ .shape = s, .names = ns };
        return .{ .ptr = p };
    }

    fn freeNames(a: Allocator, ns: []names.Named) void {
        for (ns) |*n| n.face.deinit();
        a.free(ns);
    }

    /// A block's solid taken out of the engine: its shape, now the
    /// caller's (its names dropped).
    pub fn take(e: *Engine, s: Solid) solid.Shape {
        const h = held(s);
        const sh = h.shape;
        freeNames(e.gpa, h.names);
        e.gpa.destroy(h);
        return sh;
    }

    /// A tracker for an operation on `inputs`, their names carried in; set
    /// it as `solid.tracker` while the operation runs.
    fn track(e: *Engine, inputs: []const Solid) names.Tracker {
        var t: names.Tracker = .{ .a = e.gpa, .op = e.op };
        for (inputs) |x| t.addAll(held(x).names);
        return t;
    }

    /// The operation's result held, with the names that reached it.
    fn keep(e: *Engine, t: *names.Tracker, sh: solid.Shape) !Solid {
        t.keepOnly(&sh.s);
        return e.holdNamed(sh, t.take());
    }

    fn tag(ctx: ?*anyopaque, op: OpId) void {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        e.op = op;
    }

    fn faceNames(ctx: ?*anyopaque, a: Allocator, s: Solid) anyerror![]const ?FaceName {
        const e = of(ctx);
        return names.faceNames(a, &shape(s).s, held(s).names) catch |err| e.noted(err);
    }

    fn roundFaces(ctx: ?*anyopaque, x: Solid, refs: []const FaceRef, size: f64, chamfer: bool) anyerror!Solid {
        const e = of(ctx);
        var picked: std.ArrayList(*const solid.d.TopoDS_Shape) = .empty;
        defer picked.deinit(e.gpa);
        for (refs) |r| {
            var any = false;
            for (held(x).names) |*n| if (r.matches(n.name)) {
                any = true;
                try picked.append(e.gpa, &n.face);
            };
            if (!any) {
                e.why = "no face of the solid has that name";
                return error.NoSuchFace;
            }
        }
        var t = e.track(&.{x});
        defer t.deinit();
        solid.tracker = &t;
        defer solid.tracker = null;
        const sh = solid.roundFaces(shape(x), picked.items, size, chamfer) catch |err| return e.noted(err);
        return e.keep(&t, sh);
    }

    fn of(ctx: ?*anyopaque) *Engine {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        e.why = "";
        return e;
    }

    fn noted(e: *Engine, err: anyerror) anyerror {
        e.why = solid.reason(err);
        return err;
    }

    fn readStep(ctx: ?*anyopaque, path: []const u8) anyerror!Solid {
        const e = of(ctx);
        const z = try e.gpa.dupeSentinel(u8, path, 0);
        defer e.gpa.free(z);
        const sh = solid.mesh.readStep(z) catch |err| return e.noted(err);
        // Its faces named by their place in the file's shape.
        var t: names.Tracker = .{ .a = e.gpa, .op = e.op };
        defer t.deinit();
        if (e.op) |op| {
            var m: solid.ShapeMap = undefined;
            m.of(&sh.s, .FACE) catch return e.hold(sh);
            defer m.deinit();
            for (1..m.count() + 1) |i| t.add(m.get(i) catch continue, .{ .op = op, .role = .{ .file_face = @intCast(i - 1) } });
        }
        return e.keep(&t, sh);
    }

    fn plane(p: Plane3) solid.Plane {
        return .{ .o = p.o, .x = p.x, .n = p.n };
    }

    /// `f(args)` run with a tracker over `inputs`' names, its result held
    /// with the names that reach it.
    fn tracked(e: *Engine, inputs: []const Solid, edge_names: ?[]const []const topo.Name, f: anytype, args: anytype) anyerror!Solid {
        var t = e.track(inputs);
        defer t.deinit();
        t.edge_names = edge_names;
        solid.tracker = &t;
        defer solid.tracker = null;
        const sh = @call(.auto, f, args) catch |err| return e.noted(err);
        return e.keep(&t, sh);
    }

    /// A face's edges' names, wire by wire as `read.runs` gives its wires.
    fn edgeNames(a: Allocator, f: Face) ![]const []const topo.Name {
        const out = try a.alloc([]const topo.Name, 1 + f.holes.len);
        for (out, 0..) |*o, i| {
            const w = if (i == 0) f.outer else f.holes[i - 1];
            const ns = try a.alloc(topo.Name, w.len());
            for (ns, 0..) |*n, k| n.* = w.edge(k).name;
            o.* = ns;
        }
        return out;
    }

    fn extrude(ctx: ?*anyopaque, faces: []const Face, z0: f64, z1: f64) anyerror!Solid {
        const e = of(ctx);
        if (faces.len == 0 or !(z1 > z0)) return error.Degenerate;
        var arena = std.heap.ArenaAllocator.init(e.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (faces.len == 1) return e.tracked(&.{}, try edgeNames(a, faces[0]), solid.extrudeFace, .{ try read.runs(a, faces[0]), z0, z1 });
        // Several: one each, held as a compound.
        var t = e.track(&.{});
        defer t.deinit();
        solid.tracker = &t;
        defer solid.tracker = null;
        const parts = try a.alloc(solid.Shape, faces.len);
        var n: usize = 0;
        defer for (parts[0..n]) |*p| p.deinit();
        for (faces) |f| {
            t.edge_names = try edgeNames(a, f);
            parts[n] = solid.extrudeFace(try read.runs(a, f), z0, z1) catch |err| return e.noted(err);
            n += 1;
        }
        const ps = try a.alloc(*const solid.Shape, n);
        for (ps, parts[0..n]) |*p, *s| p.* = s;
        const sh = solid.compound(ps) catch |err| return e.noted(err);
        return e.keep(&t, sh);
    }

    fn cut(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        return of(ctx).tracked(&.{ x, y }, null, solid.cut, .{ shape(x), shape(y) });
    }

    fn fuse(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        return of(ctx).tracked(&.{ x, y }, null, solid.fuse, .{ shape(x), shape(y) });
    }

    fn common(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        return of(ctx).tracked(&.{ x, y }, null, solid.common, .{ shape(x), shape(y) });
    }

    fn translate(ctx: ?*anyopaque, x: Solid, v: [3]f64) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.translate, .{ shape(x), v });
    }

    fn sweep(ctx: ?*anyopaque, profile: []const Face, spine: Wire) anyerror!Solid {
        const e = of(ctx);
        if (profile.len != 1) {
            e.why = "sweep takes one profile face";
            return error.Unsupported;
        }
        var arena = std.heap.ArenaAllocator.init(e.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        return e.tracked(&.{}, try edgeNames(a, profile[0]), solid.sweep, .{ try read.runs(a, profile[0]), spine.segments });
    }

    fn roundIn(ctx: ?*anyopaque, x: Solid, lo: [3]f64, hi: [3]f64, size: f64, chamfer: bool) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.roundIn, .{ shape(x), lo, hi, size, chamfer });
    }

    fn roundAlong(ctx: ?*anyopaque, x: Solid, dir: [3]f64, size: f64, chamfer: bool) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.roundAlong, .{ shape(x), dir, size, chamfer });
    }

    fn roundAt(ctx: ?*anyopaque, x: Solid, z: f64, size: f64, chamfer: bool) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.roundAt, .{ shape(x), z, size, chamfer, @as(?*usize, null) });
    }

    fn section(ctx: ?*anyopaque, a: Allocator, x: Solid, p: Plane3) anyerror![]const Face {
        const e = of(ctx);
        const r = read.section(a, shape(x), plane(p)) catch |err| return e.noted(err);
        defer r.deinit(a);
        return read.topoFaces(a, r, &.{});
    }

    fn cutFaces(ctx: ?*anyopaque, x: Solid, p: Plane3, faces: []const Face, d0: f64, d1: f64) anyerror!Solid {
        const e = of(ctx);
        var arena = std.heap.ArenaAllocator.init(e.gpa);
        defer arena.deinit();
        const fs = try read.runsOf(arena.allocator(), faces, null);
        return e.tracked(&.{x}, null, solid.cutFaces, .{ shape(x), plane(p), fs, d0, d1 });
    }

    fn hole(ctx: ?*anyopaque, x: Solid, rays: []const topo.block.Ray, h: topo.block.Hole) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.bore, .{ shape(x), rays, h });
    }

    fn rod(ctx: ?*anyopaque, ray: topo.block.Ray, diameter: f64, length: f64) anyerror!Solid {
        return of(ctx).tracked(&.{}, null, solid.rod, .{ ray, diameter, length });
    }

    fn turn(ctx: ?*anyopaque, x: Solid, ray: topo.block.Ray, angle: f64) anyerror!Solid {
        return of(ctx).tracked(&.{x}, null, solid.turn, .{ shape(x), ray, angle });
    }

    fn compound(ctx: ?*anyopaque, parts: []const Solid) anyerror!Solid {
        const e = of(ctx);
        const ps = try e.gpa.alloc(*const solid.Shape, parts.len);
        defer e.gpa.free(ps);
        for (parts, ps) |p, *q| q.* = shape(p);
        return e.tracked(parts, null, solid.compound, .{ps});
    }

    fn valid(ctx: ?*anyopaque, x: Solid) anyerror!bool {
        const e = of(ctx);
        return shape(x).valid() catch |err| e.noted(err);
    }

    fn volume(ctx: ?*anyopaque, x: Solid) anyerror!f64 {
        const e = of(ctx);
        return shape(x).volume() catch |err| e.noted(err);
    }

    fn release(ctx: ?*anyopaque, s: Solid) void {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        var sh = e.take(s);
        sh.deinit();
    }

    fn whyOf(ctx: ?*anyopaque) []const u8 {
        const e: *Engine = @ptrCast(@alignCast(ctx.?));
        return e.why;
    }
};

/// Solids kept between blocks by their operations' input hashes
/// (`topo.block.Cache`): a block given `cache()` takes a kept solid (its
/// shape, shared with OCCT's handles, and its named faces, each placed
/// under the operation of its maker's hash in that block) instead of
/// running the operation again. The least recently used are dropped past
/// `max`. Its allocator must be the engines' it serves: a solid it gives is
/// theirs to release. Safe to share between threads.
pub const ResultCache = struct {
    gpa: Allocator,
    max: usize = 8192,
    map: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    tick: u64 = 0,
    lock: std.atomic.Mutex = .unlocked,
    hits: u64 = 0,
    misses: u64 = 0,

    /// A face's name held by its making operation's input hash.
    const Kept = struct { face: solid.d.TopoDS_Shape, op: u64, role: topo.block.Role };
    const Entry = struct { shape: solid.Shape, names: []Kept, used: u64 };

    pub fn cache(rc: *ResultCache) topo.block.Cache {
        return .{ .ctx = rc, .get = get, .put = put };
    }

    pub fn deinit(rc: *ResultCache) void {
        var it = rc.map.valueIterator();
        while (it.next()) |en| freeEntry(rc.gpa, en);
        rc.map.deinit(rc.gpa);
        rc.* = .{ .gpa = rc.gpa, .max = rc.max };
    }

    /// How many solids it keeps.
    pub fn count(rc: *ResultCache) usize {
        rc.hold();
        defer rc.lock.unlock();
        return rc.map.count();
    }

    fn hold(rc: *ResultCache) void {
        while (!rc.lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn of(ctx: ?*anyopaque) *ResultCache {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn get(ctx: ?*anyopaque, hash: u64, ops: topo.block.Ops) ?Solid {
        const rc = of(ctx);
        rc.hold();
        defer rc.lock.unlock();
        const en = rc.map.getPtr(hash) orelse {
            rc.misses += 1;
            return null;
        };
        const ns = rc.gpa.alloc(names.Named, en.names.len) catch return null;
        for (ns, en.names) |*d, n| {
            const id = ops.idOf(n.op) orelse {
                rc.gpa.free(ns);
                rc.misses += 1;
                return null;
            };
            d.* = .{ .face = n.face.clone(), .name = .{ .op = id, .role = n.role } };
        }
        const p = rc.gpa.create(Held) catch {
            Engine.freeNames(rc.gpa, ns);
            return null;
        };
        p.* = .{ .shape = en.shape.clone(), .names = ns };
        rc.tick += 1;
        en.used = rc.tick;
        rc.hits += 1;
        return .{ .ptr = p };
    }

    fn put(ctx: ?*anyopaque, hash: u64, s: Solid, ops: topo.block.Ops) void {
        const rc = of(ctx);
        rc.hold();
        defer rc.lock.unlock();
        if (rc.map.contains(hash)) return;
        const h = Engine.held(s);
        const ks = rc.gpa.alloc(Kept, h.names.len) catch return;
        for (ks, h.names, 0..) |*d, n, i| {
            const oh = ops.hashOf(n.name.op) orelse {
                for (ks[0..i]) |*k| k.face.deinit();
                rc.gpa.free(ks);
                return;
            };
            d.* = .{ .face = n.face.clone(), .op = oh, .role = n.name.role };
        }
        if (rc.map.count() >= rc.max) rc.dropOldest();
        rc.tick += 1;
        var en: Entry = .{ .shape = h.shape.clone(), .names = ks, .used = rc.tick };
        rc.map.put(rc.gpa, hash, en) catch freeEntry(rc.gpa, &en);
    }

    fn dropOldest(rc: *ResultCache) void {
        var oldest: ?u64 = null;
        var at: u64 = std.math.maxInt(u64);
        var it = rc.map.iterator();
        while (it.next()) |e| if (e.value_ptr.used < at) {
            at = e.value_ptr.used;
            oldest = e.key_ptr.*;
        };
        if (oldest) |k| if (rc.map.fetchRemove(k)) |kv| {
            var en = kv.value;
            freeEntry(rc.gpa, &en);
        };
    }

    fn freeEntry(gpa: Allocator, en: *Entry) void {
        for (en.names) |*k| k.face.deinit();
        gpa.free(en.names);
        en.shape.deinit();
    }
};

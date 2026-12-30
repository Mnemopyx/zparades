//! Blocks: geometry built as a program of operations, run as a whole (the
//! owner, 2026-12-10: the library's interface is Zig, and its builder is
//! block-oriented). Each call records an operation and returns a lazy
//! reference to its result, typed by what it makes, so no statement needs a
//! `try`; `try b.end()` runs what is left and reports the first failure, with
//! the operation that failed and, when given, the source line that recorded
//! it. `b.eval(ref)` runs the block up to a reference when a value is needed
//! before the end (a block of one operation behaves as if interpreted).
//!
//!     var eng: zparades_occt.Engine = .{ .gpa = gpa };   // occt/engine.zig, via module zparades_occt
//!     var b: Block = .init(gpa, .{ .solids = eng.solids() });
//!     defer b.deinit();
//!     const plate = b.face(b.wire(try topo.roundRect(a, 0, 0, 60, 40, 4, 100)), &.{});
//!     const hole = b.face(b.at(@src()).wire(circle), &.{});
//!     const body = b.extrude(b.cut(plate, hole), .of(0), .of(3));
//!     try b.end();                      // error.Failed: b.failure() says where
//!     const v = try eng.solids().volumeOf(b.get(body));
//!
//! The recorded operations are the saved action program for geometry (the
//! owner, 2026-12-10, "Record actions as the save format"), so an operation
//! is plain data: a stable `OpId` (never reused, so edits and rewrites keep
//! references), a kind with a version, its arguments as numbers or
//! expression references and other operations' IDs, never pointers or
//! kernel objects. Running it gives each operation an input hash (its kind,
//! version, resolved arguments and the hashes of what it refers to), the key
//! for caching results on replay.
//!
//! 2D runs on the library's own exact geometry (or another `Backend`); 3D
//! runs through `Solids`, an engine the caller passes (OCCT's:
//! `zparades_occt.Engine`, in `occt/engine.zig`), so a block that only does 2D links no kernel.

const std = @import("std");
const root = @import("root.zig");
const builder = root.builder;
const exact = root.exact;
const units = root.units;

const Allocator = std.mem.Allocator;
const Wire = root.Wire;
const Face = root.Face;
const Backend = root.Backend;
const Value = builder.Value;
const Resolver = builder.Resolver;
const Path = builder.Path;

/// An operation's identity in its block's program: stable across edits,
/// never reused.
pub const OpId = enum(u32) { _ };

/// What an operation makes.
pub const Kind = enum { wire, faces, solid };

/// A lazy reference to the result of an operation that makes `kind`.
pub fn Ref(comptime kind: Kind) type {
    return struct {
        pub const made = kind;
        id: OpId,
        /// The block it belongs to (a reference used in another block fails
        /// there).
        block: u32,
    };
}

/// A solid an engine made, held by the engine (`Solids.release`).
pub const Solid = struct { ptr: *anyopaque };

/// The 3D engine a block's solid operations run on (OCCT's is
/// `zparades_occt.Engine`, in `occt/engine.zig`). Every call may fail with an error of the engine's;
/// `why` then says more, if it can.
pub const Solids = struct {
    ctx: ?*anyopaque = null,
    /// The kernel and its version, recorded on the block (results are the
    /// same for the same inputs on the same kernel).
    kernel: []const u8,
    /// `faces` swept straight up from z0 to z1 (z1 > z0): one solid (a
    /// compound of one per face when there are several).
    extrude: *const fn (ctx: ?*anyopaque, faces: []const Face, z0: f64, z1: f64) anyerror!Solid,
    /// `x` with `y` cut out of it.
    cut: *const fn (ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid,
    /// `profile` (in the plane across the spine's start: u to the right of
    /// travel, v up) carried along `spine` in z = 0.
    sweep: *const fn (ctx: ?*anyopaque, profile: []const Face, spine: Wire) anyerror!Solid,
    volume: *const fn (ctx: ?*anyopaque, s: Solid) anyerror!f64,
    release: *const fn (ctx: ?*anyopaque, s: Solid) void,
    why: *const fn (ctx: ?*anyopaque) []const u8,
    // What an engine may lack (null: `error.Unsupported`).
    /// `x` and `y` joined.
    fuse: ?*const fn (ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid = null,
    /// What `x` and `y` share.
    common: ?*const fn (ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid = null,
    /// A moved copy.
    translate: ?*const fn (ctx: ?*anyopaque, s: Solid, d: [3]f64) anyerror!Solid = null,
    /// A copy with every edge lying wholly in the box `lo`..`hi` rounded
    /// to radius `size`, or bevelled `size` back (`chamfer`).
    roundIn: ?*const fn (ctx: ?*anyopaque, s: Solid, lo: [3]f64, hi: [3]f64, size: f64, chamfer: bool) anyerror!Solid = null,
    /// A copy with every straight edge along the unit vector `dir` that two
    /// faces meet at rounded, or bevelled (`chamfer`); none: an error.
    roundAlong: ?*const fn (ctx: ?*anyopaque, s: Solid, dir: [3]f64, size: f64, chamfer: bool) anyerror!Solid = null,
    /// The exact section by a plane: faces in the plane's (u, v).
    section: ?*const fn (ctx: ?*anyopaque, a: Allocator, s: Solid, plane: Plane) anyerror![]const Face = null,
    /// Faces drawn on a plane swept along its normal from d0 to d1 and cut
    /// out of the solid.
    cutFaces: ?*const fn (ctx: ?*anyopaque, s: Solid, plane: Plane, faces: []const Face, d0: f64, d1: f64) anyerror!Solid = null,
    /// A copy with a hole along each of `rays`.
    hole: ?*const fn (ctx: ?*anyopaque, s: Solid, rays: []const Ray, h: Hole) anyerror!Solid = null,
    /// A round bar from the start of `ray`, `length` along it.
    rod: ?*const fn (ctx: ?*anyopaque, ray: Ray, diameter: f64, length: f64) anyerror!Solid = null,
    /// A copy turned about `ray` by `angle` radians.
    turn: ?*const fn (ctx: ?*anyopaque, s: Solid, ray: Ray, angle: f64) anyerror!Solid = null,
    /// The parts as one solid, unjoined (a compound); the parts are kept.
    compound: ?*const fn (ctx: ?*anyopaque, parts: []const Solid) anyerror!Solid = null,
    /// A copy with every edge lying in the plane z rounded to radius
    /// `size`, or bevelled `size` back (`chamfer`); none there: an error.
    roundAt: ?*const fn (ctx: ?*anyopaque, s: Solid, z: f64, size: f64, chamfer: bool) anyerror!Solid = null,
    /// The shape a STEP file at `path` holds (every root as one solid, in
    /// mm: the file's own length unit converted).
    readStep: ?*const fn (ctx: ?*anyopaque, path: []const u8) anyerror!Solid = null,
    // Faces by provenance (the owner, 2026-12-10: references to topology
    // by operation and role, so they survive edits and replay).
    /// The operation the next solid made is for: the engine names each
    /// face it makes after it (`FaceName`) and carries the names through
    /// later operations (booleans, rounds) by the kernel's history. A
    /// block calls this before running each operation.
    tag: ?*const fn (ctx: ?*anyopaque, op: OpId) void = null,
    /// Each face of `s`, in the engine's order: its name, or null (a face
    /// no named operation made, or one history lost).
    faceNames: ?*const fn (ctx: ?*anyopaque, a: Allocator, s: Solid) anyerror![]const ?FaceName = null,
    /// A copy with every edge of the faces matching `refs` rounded to
    /// radius `size`, or bevelled (`chamfer`); a reference matching no face
    /// of `s`: `error.NoSuchFace`.
    roundFaces: ?*const fn (ctx: ?*anyopaque, s: Solid, refs: []const FaceRef, size: f64, chamfer: bool) anyerror!Solid = null,
    /// Whether the kernel's checker finds the solid valid.
    valid: ?*const fn (ctx: ?*anyopaque, s: Solid) anyerror!bool = null,

    pub fn volumeOf(e: Solids, s: Solid) anyerror!f64 {
        return e.volume(e.ctx, s);
    }
};

/// A plane in space: its origin, its x direction and its normal (u along
/// x, v along normal × x).
pub const Plane = struct {
    o: [3]f64,
    x: [3]f64,
    n: [3]f64,
};

/// A place in space and the way on from it (of any length but 0).
pub const Ray = struct { o: [3]f64, d: [3]f64 };

/// A hole's options, divided as FreeCAD's Hole has them: how wide, how
/// deep and with what end, and what is cut where it starts (Mnemopyx,
/// 2026-12-26). Threads and clearances are not there yet.
pub const Hole = HoleOf(f64);

/// With numbers of type `N`: plain ones, or a block's (`Value`).
pub fn HoleOf(comptime N: type) type {
    const zero: N = if (N == f64) 0 else .of(0);
    return struct {
        /// 0: no hole but the countersink, down to its point or `depth`.
        diameter: N,
        /// Where its full width ends; 0: through all that is ahead of it.
        depth: N = zero,
        /// Through all that is behind where it starts too.
        both: bool = false,
        /// The angle of the point a drill leaves beyond its depth; 0: flat.
        point: N = zero,
        cut: HoleCut = .none,
        cut_diameter: N = zero,
        /// A counterbore's; a countersink's follows from its angle.
        cut_depth: N = zero,
        cut_angle: N = zero,
    };
}

pub const HoleCut = enum { none, counterbore, countersink };

/// Which face an operation made, by what made it: an extrusion's or a
/// sweep's caps, or the side swept from a 2D edge (named by the edge's
/// `Name`: its key, and the part of that source it came from), or a STEP
/// file's face by its index in the file.
pub const Role = union(enum) {
    /// Extrusion: the face at z0; sweep: at the spine's start.
    bottom,
    /// Extrusion: at z1; sweep: at the spine's end.
    top,
    /// The face swept from the 2D edge of that name.
    side: root.Name,
    /// A STEP file's face, by index.
    file_face: u32,
};

/// A face's name, as an engine gives it: the operation that made it and
/// its role there. Plain data, so stable across replays and edits (an
/// operation's ID never changes).
pub const FaceName = struct { op: OpId, role: Role };

/// A reference to faces, as callers and saved programs hold one: by the
/// making operation and role; a side by its source edge's key alone, so it
/// matches every piece of that edge (an edit that splits the edge keeps
/// the reference).
pub const FaceRef = struct {
    op: OpId,
    role: RefRole,

    pub const RefRole = union(enum) { bottom, top, side: u64, file_face: u32 };

    pub fn matches(r: FaceRef, n: FaceName) bool {
        if (r.op != n.op) return false;
        return switch (r.role) {
            .bottom => n.role == .bottom,
            .top => n.role == .top,
            .side => |k| n.role == .side and n.role.side.key == k,
            .file_face => |i| n.role == .file_face and n.role.file_face == i,
        };
    }

    /// As text, for remote callers: "op:top", "op:bottom", "op:side:key",
    /// "op:face:i".
    pub fn parse(t: []const u8) ?FaceRef {
        var it = std.mem.splitScalar(u8, t, ':');
        const op = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
        const role = it.next() orelse return null;
        const rest = it.next();
        const r: RefRole = if (std.mem.eql(u8, role, "top")) .top else if (std.mem.eql(u8, role, "bottom")) .bottom else if (std.mem.eql(u8, role, "side"))
            .{ .side = std.fmt.parseInt(u64, rest orelse return null, 10) catch return null }
        else if (std.mem.eql(u8, role, "face"))
            .{ .file_face = std.fmt.parseInt(u32, rest orelse return null, 10) catch return null }
        else
            return null;
        if (it.next() != null or ((r == .top or r == .bottom) and rest != null)) return null;
        return .{ .op = @fromBackingInt(@intCast(op)), .role = r };
    }
};

/// A number unique within the caller's session (a path's key, which its
/// edges' names carry): host-filled.
pub const Key = struct { n: u64 };

/// Files a block reads (external geometry), as the caller grants them: the
/// library does no file access of its own.
pub const Files = struct {
    ctx: ?*anyopaque = null,
    /// The bytes of the file at `path` (allocated from `a`).
    read: *const fn (ctx: ?*anyopaque, a: Allocator, path: []const u8) anyerror![]const u8,
};

/// A file's SHA-256, as an external-geometry operation records it.
pub fn sha256Of(bytes: []const u8) [32]u8 {
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

/// Solids kept between blocks by their operations' input hashes (the
/// owner, 2026-12-10: "running it gives each operation an input hash … the
/// key for caching results on replay"): a solid operation whose input hash
/// is kept is not run again, wherever it stands in the program. The faces
/// a solid carries are named after the operations that made them
/// (`FaceName`), so a cache keeps each name by its operation's input hash
/// (`Ops.hashOf`) and gives it back under the operation of that hash in
/// the block asking (`Ops.idOf`); a name it cannot place there is a miss.
/// The cache belongs to the engine that makes its solids (OCCT's:
/// `zparades_occt.ResultCache`).
pub const Cache = struct {
    ctx: ?*anyopaque = null,
    /// The solid kept under `hash`, as a new solid the block holds (and
    /// releases), its faces' names placed by `ops`; null: none.
    get: *const fn (ctx: ?*anyopaque, hash: u64, ops: Ops) ?Solid,
    /// `s` (still the block's) kept under `hash`, as the cache's own copy,
    /// its faces' names held by their operations' hashes (`ops`).
    put: *const fn (ctx: ?*anyopaque, hash: u64, s: Solid, ops: Ops) void,
};

/// A block's operations by input hash, for a cache placing face names.
pub const Ops = struct {
    block: *const Block,
    /// The operation running, not yet among the block's results.
    current: OpId,
    current_hash: u64,

    /// The input hash of operation `id` (run, or running).
    pub fn hashOf(o: Ops, id: OpId) ?u64 {
        if (id == o.current) return o.current_hash;
        const i = o.block.index.get(id) orelse return null;
        if (i >= o.block.done.items.len) return null;
        return o.block.done.items[i].hash;
    }

    /// The operation of input hash `h` (run, or running; the latest of
    /// several alike).
    pub fn idOf(o: Ops, h: u64) ?OpId {
        if (h == o.current_hash) return o.current;
        return o.block.by_hash.get(h);
    }
};

/// What a block runs with.
pub const Context = struct {
    /// Values for the expressions operations refer to.
    resolver: Resolver = .none,
    /// 2D booleans: the library's exact geometry unless another is given.
    backend: Backend = exact.backend,
    /// 3D: none, so a solid operation fails (`error.NoSolids`).
    solids: ?Solids = null,
    /// Files: none, so external geometry fails (`error.NoFiles`).
    files: ?Files = null,
    /// Results kept from earlier runs: none, so every operation runs.
    cache: ?Cache = null,
    /// Asked before each operation; true ends the run (`error.Canceled`),
    /// which a later `end` or `eval` takes up where it was.
    stop: ?root.Stop = null,
};

/// One recorded operation: plain data.
pub const Op = struct {
    id: OpId,
    args: Args,
    /// Where it was recorded, if the caller said (`at(@src())`).
    src: ?std.builtin.SourceLocation = null,
    /// Its failure skips it rather than stopping the block (`optional()`).
    optional: bool = false,

    pub fn kind(op: Op) OpKind {
        return op.args;
    }

    /// What its kind means, by version: a change in meaning bumps it.
    pub fn version(op: Op) u16 {
        return switch (op.args) {
            inline else => |_, k| versions.get(k),
        };
    }
};

pub const OpKind = std.meta.Tag(Args);

const versions: std.EnumArray(OpKind, u16) = .initFill(1);

/// Every operation's arguments: numbers (constants or expression
/// references), paths as their steps, and other operations' IDs.
pub const Args = union(enum) {
    /// A path drawn from its steps (wire).
    path: Path,
    /// A fixed wire given whole (wire).
    wire: Wire,
    /// A face: a closed outer wire and closed holes inside it (faces).
    face: struct { outer: OpId, holes: []const OpId },
    /// 2D booleans of faces (faces).
    fuse: [2]OpId,
    cut: [2]OpId,
    common: [2]OpId,
    /// Faces swept up from z0 to z1 (solid).
    extrude: struct { faces: OpId, z0: Value, z1: Value },
    /// A solid with another cut out of it (solid).
    cut_solid: [2]OpId,
    /// A profile carried along a spine (solid).
    sweep: struct { profile: OpId, spine: OpId },
    /// Solids as one, unjoined (solid).
    compound: []const OpId,
    /// A solid with a hole along each of some lines (solid).
    hole: struct { solid: OpId, rays: []const Ray, hole: HoleOf(Value) },
    /// A solid's edges in the plane z rounded or bevelled (solid).
    round_at: struct { solid: OpId, z: Value, size: Value, chamfer: bool },
    /// A solid's edges on the faces a reference names rounded or bevelled
    /// (solid).
    round_faces: struct { solid: OpId, faces: []const FaceRef, size: Value, chamfer: bool },
    /// External geometry: a STEP file by path and the SHA-256 of what it
    /// held when recorded (solid). A file changed since fails
    /// (`error.FileChanged`) rather than giving other geometry silently.
    step: struct { path: []const u8, sha256: [32]u8 },

    fn makes(args: Args) Kind {
        return switch (args) {
            .path, .wire => .wire,
            .face, .fuse, .cut, .common => .faces,
            .extrude, .cut_solid, .sweep, .compound, .hole, .round_at, .round_faces, .step => .solid,
        };
    }
};

/// Where and why a block stopped.
pub const Failure = struct {
    /// The operation that failed (null: a reference from another block, or
    /// memory, while recording).
    op: ?OpId,
    kind: ?OpKind,
    src: ?std.builtin.SourceLocation,
    err: anyerror,
    /// The engine's word on it, if any.
    why: []const u8 = "",

    pub fn format(f: Failure, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s}", .{@errorName(f.err)});
        if (f.kind) |k| try w.print(" in {s}", .{@tagName(k)});
        if (f.op) |id| try w.print(" (op {d})", .{@backingInt(id)});
        if (f.src) |s| try w.print(" at {s}:{d}", .{ s.file, s.line });
        if (f.why.len > 0) try w.print(": {s}", .{f.why});
    }
};

const Value_ = union(Kind) {
    wire: Wire,
    faces: []const Face,
    solid: Solid,
};

const Done = struct {
    value: Value_,
    hash: u64,
    /// An optional operation that failed and has nothing to give.
    absent: bool = false,
    /// The value is an input's, given back unchanged (an optional
    /// operation that failed): the input's to release, not this one's.
    shared: bool = false,
};

var next_block = std.atomic.Value(u32).init(1);

pub const Block = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    ctx: Context,
    id: u32,
    ops: std.ArrayList(Op) = .empty,
    /// Each operation's place in `ops`, by ID.
    index: std.AutoHashMapUnmanaged(OpId, u32) = .empty,
    next_id: u32 = 0,
    /// Results of the operations run so far (`ops[0..done.items.len]`).
    done: std.ArrayList(Done) = .empty,
    /// The operations run so far by input hash (`Ops.idOf`), with a cache.
    by_hash: std.AutoHashMapUnmanaged(u64, OpId) = .empty,
    failed: ?Failure = null,
    /// Optional operations that failed, in order (`optional()`).
    skipped: std.ArrayList(Failure) = .empty,
    src: ?std.builtin.SourceLocation = null,
    opt: bool = false,

    pub const Error = Allocator.Error || error{
        /// An operation failed: `failure()` says which, where and why.
        Failed,
        /// Told to stop (`Context.stop`).
        Canceled,
    };

    pub fn init(gpa: Allocator, ctx: Context) Block {
        return .{ .gpa = gpa, .arena = .init(gpa), .ctx = ctx, .id = next_block.fetchAdd(1, .monotonic) };
    }

    pub fn deinit(b: *Block) void {
        if (b.ctx.solids) |e| for (b.done.items) |d| if (!d.absent and !d.shared) switch (d.value) {
            .solid => |s| e.release(e.ctx, s),
            else => {},
        };
        b.done.deinit(b.gpa);
        b.by_hash.deinit(b.gpa);
        b.skipped.deinit(b.gpa);
        b.ops.deinit(b.gpa);
        b.index.deinit(b.gpa);
        b.arena.deinit();
    }

    /// The program as recorded.
    pub fn program(b: *const Block) []const Op {
        return b.ops.items;
    }

    /// The first failure, once recording or running has met one.
    pub fn failure(b: *const Block) ?Failure {
        return b.failed;
    }

    /// The kernel the block's solids come from ("" without one).
    pub fn kernel(b: *const Block) []const u8 {
        return if (b.ctx.solids) |e| e.kernel else "";
    }

    /// Makes the next operation recorded optional: if it fails when run, the
    /// block goes on. An operation that changes a solid (round_at,
    /// cut_solid) then gives that solid unchanged; one that makes a solid
    /// anew (extrude, sweep) gives nothing, which a compound leaves out and
    /// any other operation refuses (`error.Absent`). Each such failure is in
    /// `skips()`: `b.optional().roundAt(body, .of(4), .of(1), false)`.
    pub fn optional(b: *Block) *Block {
        b.opt = true;
        return b;
    }

    /// The optional operations that failed and were skipped, in order.
    pub fn skips(b: *const Block) []const Failure {
        return b.skipped.items;
    }

    /// Whether `r` gave something (false: an optional operation that failed
    /// with nothing to give back).
    pub fn has(b: *const Block, r: anytype) bool {
        const i = b.index.get(r.id) orelse return false;
        return i < b.done.items.len and !b.done.items[i].absent;
    }

    /// Names the source line of the next operation recorded:
    /// `b.at(@src()).extrude(...)`.
    pub fn at(b: *Block, src: std.builtin.SourceLocation) *Block {
        b.src = src;
        return b;
    }

    // ---- recording: no errors here; the first is kept for `end` ----

    fn record(b: *Block, comptime k: Kind, args: Args) Ref(k) {
        const id: OpId = @fromBackingInt(@intCast(b.next_id));
        b.next_id += 1;
        const src = b.src;
        b.src = null;
        const opt = b.opt;
        b.opt = false;
        const r: Ref(k) = .{ .id = id, .block = b.id };
        if (b.failed != null) return r;
        b.index.put(b.gpa, id, @intCast(b.ops.items.len)) catch |e| return b.fail(r, null, src, e);
        b.ops.append(b.gpa, .{ .id = id, .args = args, .src = src, .optional = opt }) catch |e| {
            _ = b.index.remove(id);
            return b.fail(r, null, src, e);
        };
        return r;
    }

    fn fail(b: *Block, r: anytype, k: ?OpKind, src: ?std.builtin.SourceLocation, e: anyerror) @TypeOf(r) {
        if (b.failed == null) b.failed = .{ .op = null, .kind = k, .src = src, .err = e };
        return r;
    }

    /// The ID of `r`, checked to be this block's (else recorded as the
    /// block's failure).
    fn own(b: *Block, r: anytype) OpId {
        if (r.block != b.id and b.failed == null)
            b.failed = .{ .op = null, .kind = null, .src = b.src, .err = error.ForeignRef };
        return r.id;
    }

    /// A path drawn from a builder's steps (copied).
    pub fn path(b: *Block, p: Path) Ref(.wire) {
        const a = b.arena.allocator();
        const steps = a.dupe(builder.Step, p.steps) catch |e| return b.fail(Ref(.wire){ .id = undefined, .block = b.id }, .path, b.src, e);
        const cs = a.dupe(builder.Constraint, p.constraints) catch |e| return b.fail(Ref(.wire){ .id = undefined, .block = b.id }, .path, b.src, e);
        return b.record(.wire, .{ .path = .{ .key = p.key, .steps = steps, .constraints = cs } });
    }

    /// A fixed wire (copied).
    pub fn wire(b: *Block, w: Wire) Ref(.wire) {
        const a = b.arena.allocator();
        const segs = a.dupe(root.Segment, w.segments) catch |e| return b.fail(Ref(.wire){ .id = undefined, .block = b.id }, .wire, b.src, e);
        const names = if (w.names) |n| a.dupe(root.Name, n) catch |e| return b.fail(Ref(.wire){ .id = undefined, .block = b.id }, .wire, b.src, e) else null;
        return b.record(.wire, .{ .wire = .{ .segments = segs, .names = names } });
    }

    /// The face `outer` bounds, less `holes`.
    pub fn face(b: *Block, outer: Ref(.wire), holes: []const Ref(.wire)) Ref(.faces) {
        const ids = b.arena.allocator().alloc(OpId, holes.len) catch |e| return b.fail(Ref(.faces){ .id = undefined, .block = b.id }, .face, b.src, e);
        for (holes, ids) |h, *d| d.* = b.own(h);
        return b.record(.faces, .{ .face = .{ .outer = b.own(outer), .holes = ids } });
    }

    pub fn fuse(b: *Block, x: Ref(.faces), y: Ref(.faces)) Ref(.faces) {
        return b.record(.faces, .{ .fuse = .{ b.own(x), b.own(y) } });
    }

    pub fn cut(b: *Block, x: Ref(.faces), y: Ref(.faces)) Ref(.faces) {
        return b.record(.faces, .{ .cut = .{ b.own(x), b.own(y) } });
    }

    pub fn common(b: *Block, x: Ref(.faces), y: Ref(.faces)) Ref(.faces) {
        return b.record(.faces, .{ .common = .{ b.own(x), b.own(y) } });
    }

    /// `faces` swept straight up from z0 to z1.
    pub fn extrude(b: *Block, faces: Ref(.faces), z0: Value, z1: Value) Ref(.solid) {
        return b.record(.solid, .{ .extrude = .{ .faces = b.own(faces), .z0 = z0, .z1 = z1 } });
    }

    /// Solid `x` with `y` cut out of it.
    pub fn cutSolid(b: *Block, x: Ref(.solid), y: Ref(.solid)) Ref(.solid) {
        return b.record(.solid, .{ .cut_solid = .{ b.own(x), b.own(y) } });
    }

    /// `profile` carried along `spine`.
    pub fn sweep(b: *Block, profile: Ref(.faces), spine: Ref(.wire)) Ref(.solid) {
        return b.record(.solid, .{ .sweep = .{ .profile = b.own(profile), .spine = b.own(spine) } });
    }

    /// The solids `parts` as one, unjoined (a compound).
    pub fn compound(b: *Block, parts: []const Ref(.solid)) Ref(.solid) {
        const ids = b.arena.allocator().alloc(OpId, parts.len) catch |e| return b.fail(Ref(.solid){ .id = undefined, .block = b.id }, .compound, b.src, e);
        for (parts, ids) |p, *d| d.* = b.own(p);
        return b.record(.solid, .{ .compound = ids });
    }

    /// Solid `s` with a hole along each of `rays`, all the same: each
    /// starts where its ray does and goes its way.
    pub fn hole(b: *Block, s: Ref(.solid), rays: []const Ray, h: HoleOf(Value)) Ref(.solid) {
        const rs = b.arena.allocator().dupe(Ray, rays) catch |e| return b.fail(Ref(.solid){ .id = undefined, .block = b.id }, .hole, b.src, e);
        return b.record(.solid, .{ .hole = .{ .solid = b.own(s), .rays = rs, .hole = h } });
    }

    /// Solid `s` with every edge lying in the plane z rounded to radius
    /// `size`, or bevelled `size` back (`chamfer`).
    pub fn roundAt(b: *Block, s: Ref(.solid), z: Value, size: Value, chamfer: bool) Ref(.solid) {
        return b.record(.solid, .{ .round_at = .{ .solid = b.own(s), .z = z, .size = size, .chamfer = chamfer } });
    }

    /// Solid `s` with every edge of the faces `faces` name rounded to radius
    /// `size`, or bevelled (`chamfer`): `b.roundFaces(body, &.{.{ .op =
    /// pad.id, .role = .top }}, .of(1), false)` (the pad's top, wherever
    /// later operations left it).
    pub fn roundFaces(b: *Block, s: Ref(.solid), faces: []const FaceRef, size: Value, chamfer: bool) Ref(.solid) {
        const fs = b.arena.allocator().dupe(FaceRef, faces) catch |e| return b.fail(Ref(.solid){ .id = undefined, .block = b.id }, .round_faces, b.src, e);
        return b.record(.solid, .{ .round_faces = .{ .solid = b.own(s), .faces = fs, .size = size, .chamfer = chamfer } });
    }

    /// The names of the faces of `r`'s solid, once run (null where none).
    pub fn faceNames(b: *Block, a: Allocator, r: Ref(.solid)) anyerror![]const ?FaceName {
        const eng = b.ctx.solids orelse return error.NoSolids;
        return (eng.faceNames orelse return error.Unsupported)(eng.ctx, a, b.get(r));
    }

    /// External geometry: the STEP file at `file` (copied), which held
    /// `sha256` (`sha256Of` its bytes) when the caller chose it. The block
    /// reads it through `Context.files` and checks it is the same.
    pub fn step(b: *Block, file: []const u8, sha256: [32]u8) Ref(.solid) {
        const p = b.arena.allocator().dupe(u8, file) catch |e| return b.fail(Ref(.solid){ .id = undefined, .block = b.id }, .step, b.src, e);
        return b.record(.solid, .{ .step = .{ .path = p, .sha256 = sha256 } });
    }

    // ---- running ----

    /// Runs every operation not yet run.
    pub fn end(b: *Block) Error!void {
        try b.runTo(b.ops.items.len);
    }

    /// Runs the block as far as `r` (no further) and gives its result.
    pub fn eval(b: *Block, r: anytype) Error!Result(@TypeOf(r).made) {
        if (b.failed != null) return error.Failed;
        const i = b.index.get(b.own(r)) orelse return error.Failed;
        try b.runTo(i + 1);
        return b.get(r);
    }

    /// The result of `r`, once run (`end` or `eval`); the block keeps it.
    pub fn get(b: *const Block, r: anytype) Result(@TypeOf(r).made) {
        const i = b.index.get(r.id).?;
        return @field(b.done.items[i].value, @tagName(@TypeOf(r).made));
    }

    /// The input hash of `r`'s operation, once run.
    pub fn hashOf(b: *const Block, r: anytype) u64 {
        return b.done.items[b.index.get(r.id).?].hash;
    }

    fn runTo(b: *Block, n: usize) Error!void {
        if (b.failed != null) return error.Failed;
        while (b.done.items.len < n) {
            try root.Stop.check(b.ctx.stop);
            const op = b.ops.items[b.done.items.len];
            if (b.ctx.solids) |eng| if (eng.tag) |tag| tag(eng.ctx, op.id);
            const d = b.run(op) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                const f: Failure = .{
                    .op = op.id,
                    .kind = op.kind(),
                    .src = op.src,
                    .err = e,
                    .why = if (b.ctx.solids != null and op.args.makes() == .solid) try b.arena.allocator().dupe(u8, b.ctx.solids.?.why(b.ctx.solids.?.ctx)) else "",
                };
                if (!op.optional or e == error.Absent) {
                    b.failed = f;
                    return error.Failed;
                }
                try b.skipped.append(b.gpa, f);
                try b.done.append(b.gpa, b.fallback(op));
                continue;
            };
            try b.done.append(b.gpa, d);
            if (b.ctx.cache != null) try b.by_hash.put(b.gpa, d.hash, op.id);
        }
    }

    /// An input's result (`error.Absent`: a skipped optional operation's
    /// nothing).
    fn input(b: *const Block, id: OpId) error{Absent}!Done {
        const d = b.inputMaybe(id);
        return if (d.absent) error.Absent else d;
    }

    fn inputMaybe(b: *const Block, id: OpId) Done {
        return b.done.items[b.index.get(id).?];
    }

    /// What a skipped optional operation gives: the solid it changes, as
    /// it was, or nothing.
    fn fallback(b: *const Block, op: Op) Done {
        const from: ?OpId = switch (op.args) {
            .round_at => |ra| ra.solid,
            .round_faces => |rf| rf.solid,
            .hole => |ho| ho.solid,
            .cut_solid => |xy| xy[0],
            else => null,
        };
        if (from) |id| {
            const d = b.inputMaybe(id);
            return .{ .value = d.value, .hash = d.hash, .absent = d.absent, .shared = true };
        }
        return .{ .value = undefined, .hash = 0, .absent = true };
    }

    fn run(b: *Block, op: Op) anyerror!Done {
        const a = b.arena.allocator();
        const r = b.ctx.resolver;
        var ih: std.hash.Wyhash = .init(0);
        const h = &ih;
        // A solid taken from the cache (`Cache`), not made here.
        var hit = false;
        h.update(@tagName(op.kind()));
        h.update(std.mem.asBytes(&op.version()));
        const value: Value_ = switch (op.args) {
            .path => |p| blk: {
                const w = try p.wire(a, r);
                hashWire(h, w, p.key);
                break :blk .{ .wire = w };
            },
            .wire => |w| blk: {
                hashWire(h, w, 0);
                break :blk .{ .wire = w };
            },
            .face => |f| blk: {
                const outer = try b.input(f.outer);
                hashIn(h, outer);
                const hs = try a.alloc(Wire, f.holes.len);
                for (f.holes, hs) |id, *d| {
                    const in = try b.input(id);
                    hashIn(h, in);
                    d.* = in.value.wire;
                }
                break :blk .{ .faces = try ops.face(a, outer.value.wire, hs) };
            },
            inline .fuse, .cut, .common => |xy, k| blk: {
                const x = try b.input(xy[0]);
                const y = try b.input(xy[1]);
                hashIn(h, x);
                hashIn(h, y);
                const op2: root.Op = @field(root.Op, @tagName(k));
                break :blk .{ .faces = try ops.boolean(b.ctx.backend, a, op2, x.value.faces, y.value.faces) };
            },
            .extrude => |e| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const f = try b.input(e.faces);
                hashIn(h, f);
                const z0 = try e.z0.get(r);
                const z1 = try e.z1.get(r);
                h.update(std.mem.asBytes(&z0));
                h.update(std.mem.asBytes(&z1));
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.extrude(eng, f.value.faces, z0, z1) };
            },
            .cut_solid => |xy| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const x = try b.input(xy[0]);
                const y = try b.input(xy[1]);
                hashIn(h, x);
                hashIn(h, y);
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.cutSolid(eng, x.value.solid, y.value.solid) };
            },
            .sweep => |s| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const p = try b.input(s.profile);
                const sp = try b.input(s.spine);
                hashIn(h, p);
                hashIn(h, sp);
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.sweep(eng, p.value.faces, sp.value.wire) };
            },
            .compound => |ids| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                // Parts a skipped optional operation left out are left out.
                var parts: std.ArrayList(Solid) = .empty;
                for (ids) |id| {
                    const in = b.inputMaybe(id);
                    if (in.absent) continue;
                    hashIn(h, in);
                    try parts.append(a, in.value.solid);
                }
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.compound(eng, parts.items) };
            },
            .step => |st| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const files = b.ctx.files orelse return error.NoFiles;
                const bytes = try files.read(files.ctx, a, st.path);
                if (!std.mem.eql(u8, &sha256Of(bytes), &st.sha256)) return error.FileChanged;
                h.update(&st.sha256);
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.readStep(eng, st.path) };
            },
            .hole => |ho| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const in = try b.input(ho.solid);
                hashIn(h, in);
                for (ho.rays) |ray| h.update(std.mem.asBytes(&ray));
                var hole_: Hole = .{ .diameter = 0, .both = ho.hole.both, .cut = ho.hole.cut };
                inline for (.{ "diameter", "depth", "point", "cut_diameter", "cut_depth", "cut_angle" }) |f| {
                    @field(hole_, f) = try @field(ho.hole, f).get(r);
                    h.update(std.mem.asBytes(&@field(hole_, f)));
                }
                h.update(&.{ @intFromBool(hole_.both), @backingInt(hole_.cut) });
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try (eng.hole orelse return error.Unsupported)(eng.ctx, in.value.solid, ho.rays, hole_) };
            },
            .round_faces => |rf| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const in = try b.input(rf.solid);
                hashIn(h, in);
                for (rf.faces) |f| h.update(std.mem.asBytes(&f));
                const size = try rf.size.get(r);
                h.update(std.mem.asBytes(&size));
                h.update(&.{@intFromBool(rf.chamfer)});
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.roundFaces(eng, in.value.solid, rf.faces, size, rf.chamfer) };
            },
            .round_at => |ra| blk: {
                const eng = b.ctx.solids orelse return error.NoSolids;
                const in = try b.input(ra.solid);
                hashIn(h, in);
                const z = try ra.z.get(r);
                const size = try ra.size.get(r);
                h.update(std.mem.asBytes(&z));
                h.update(std.mem.asBytes(&size));
                h.update(&.{@intFromBool(ra.chamfer)});
                if (b.cached(h, op.id)) |kept| {
                    hit = true;
                    break :blk .{ .solid = kept };
                }
                break :blk .{ .solid = try ops.roundAt(eng, in.value.solid, z, size, ra.chamfer) };
            },
        };
        const key = blk: {
            var hc = ih;
            break :blk hc.final();
        };
        if (value == .solid and !hit) if (b.ctx.cache) |c| c.put(c.ctx, key, value.solid, .{ .block = b, .current = op.id, .current_hash = key });
        return .{ .value = value, .hash = key };
    }

    /// The solid kept under the input hash `h` gives so far, for
    /// operation `id`, if any.
    fn cached(b: *const Block, h: *const std.hash.Wyhash, id: OpId) ?Solid {
        const c = b.ctx.cache orelse return null;
        var hc = h.*;
        return c.get(c.ctx, hc.final(), .{ .block = b, .current = id, .current_hash = hc.final() });
    }
};

/// The functions behind the operations, for direct calls (the owner,
/// 2026-12-10: Zig calls the function behind an action directly, fast and
/// type-checked; a block records the operation and runs the same function;
/// MCP and extensions reach it through wrappers, like remote calls). Each
/// runs now, on values, and records nothing: the caller owns the result
/// (a solid until `Solids.release`).
pub const ops = struct {
    /// The face `outer` bounds, less `holes` (each closed).
    pub fn face(a: Allocator, outer: Wire, holes: []const Wire) root.Error![]const Face {
        const fs = try a.alloc(Face, 1);
        fs[0] = try Face.init(a, outer, holes);
        return fs;
    }

    /// A 2D boolean of faces on `backend` (the exact one: `exact.backend`).
    pub fn boolean(backend: Backend, a: Allocator, op: root.Op, x: []const Face, y: []const Face) root.Error![]const Face {
        return backend.run(backend.ctx, a, op, x, y);
    }

    pub fn extrude(eng: Solids, faces: []const Face, z0: f64, z1: f64) anyerror!Solid {
        return eng.extrude(eng.ctx, faces, z0, z1);
    }

    pub fn cutSolid(eng: Solids, x: Solid, y: Solid) anyerror!Solid {
        return eng.cut(eng.ctx, x, y);
    }

    pub fn sweep(eng: Solids, profile: []const Face, spine: Wire) anyerror!Solid {
        return eng.sweep(eng.ctx, profile, spine);
    }

    /// A rounded rectangle's wire about (cx, cy).
    pub fn roundRect(a: Allocator, key: Key, cx: f64, cy: f64, w: f64, h: f64, r: f64) (root.Error || error{Degenerate})!Wire {
        if (!(w > 0 and h > 0)) return error.Degenerate;
        return root.roundRect(a, cx, cy, w, h, r, key.n);
    }

    /// A face of n points (x, y pairs), its edges named by index.
    pub fn polygon(a: Allocator, pts: []const f64) (root.Error || error{Degenerate})![]const Face {
        const n = pts.len / 2;
        if (n < 3 or pts.len % 2 != 0) return error.Degenerate;
        const es = try a.alloc(root.Edge, n);
        for (es, 0..) |*e, i| {
            const j = (i + 1) % n;
            e.* = .line(.{ .x = pts[2 * i], .y = pts[2 * i + 1] }, .{ .x = pts[2 * j], .y = pts[2 * j + 1] }, .{ .key = i });
        }
        const fs = try a.alloc(Face, 1);
        fs[0] = try Face.fromWire(a, try Wire.init(a, es));
        return fs;
    }

    /// A path drawn step by step (the builder's), its edges named by step
    /// under `key`.
    pub fn pathNew(a: Allocator, key: Key) Allocator.Error!*builder.Builder {
        const b = try a.create(builder.Builder);
        b.* = .init(a, key.n << 16);
        return b;
    }
    pub fn pathMove(p: *builder.Builder, x: f64, y: f64) void {
        _ = p.moveTo(.at(x, y));
    }
    pub fn pathLine(p: *builder.Builder, x: f64, y: f64) void {
        _ = p.lineTo(.at(x, y));
    }
    pub fn pathArcCentre(p: *builder.Builder, cx: f64, cy: f64, x: f64, y: f64, turn: builder.Turn) void {
        _ = p.arcCentre(.at(cx, cy), .at(x, y), turn);
    }
    pub fn pathArcThrough(p: *builder.Builder, tx: f64, ty: f64, x: f64, y: f64) void {
        _ = p.arcThrough(.at(tx, ty), .at(x, y));
    }
    pub fn pathTangentArc(p: *builder.Builder, x: f64, y: f64) void {
        _ = p.tangentArcTo(.at(x, y));
    }
    pub fn pathCubic(p: *builder.Builder, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64) void {
        _ = p.cubicTo(.at(x1, y1), .at(x2, y2), .at(x, y));
    }
    pub fn pathClose(p: *builder.Builder) void {
        _ = p.close();
    }
    /// The wire drawn (the path's first error, if a step met one).
    pub fn pathWire(a: Allocator, p: *builder.Builder) anyerror!Wire {
        return (try p.path()).wire(a, .none);
    }

    /// How many faces.
    pub fn facesCount(faces: []const Face) f64 {
        return @floatFromInt(faces.len);
    }
    /// Their area, mm².
    pub fn area(faces: []const Face) f64 {
        var t: f64 = 0;
        for (faces) |f| t += @abs(f.area());
        return t;
    }

    pub fn fuseSolids(eng: Solids, x: Solid, y: Solid) anyerror!Solid {
        return (eng.fuse orelse return error.Unsupported)(eng.ctx, x, y);
    }
    pub fn commonSolids(eng: Solids, x: Solid, y: Solid) anyerror!Solid {
        return (eng.common orelse return error.Unsupported)(eng.ctx, x, y);
    }
    pub fn translate(eng: Solids, s: Solid, dx: f64, dy: f64, dz: f64) anyerror!Solid {
        return (eng.translate orelse return error.Unsupported)(eng.ctx, s, .{ dx, dy, dz });
    }
    pub fn filletIn(eng: Solids, s: Solid, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, r: f64) anyerror!Solid {
        return roundBox(eng, s, .{ x0, y0, z0 }, .{ x1, y1, z1 }, r, false);
    }
    pub fn chamferIn(eng: Solids, s: Solid, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, d: f64) anyerror!Solid {
        return roundBox(eng, s, .{ x0, y0, z0 }, .{ x1, y1, z1 }, d, true);
    }
    fn roundBox(eng: Solids, s: Solid, p: [3]f64, q: [3]f64, size: f64, chamfer: bool) anyerror!Solid {
        if (!(size > 0)) return error.Degenerate;
        const f = eng.roundIn orelse return error.Unsupported;
        var lo: [3]f64 = undefined;
        var hi: [3]f64 = undefined;
        for (0..3) |k| {
            lo[k] = @min(p[k], q[k]);
            hi[k] = @max(p[k], q[k]);
        }
        return f(eng.ctx, s, lo, hi, size, chamfer);
    }
    pub fn filletAlong(eng: Solids, s: Solid, dx: f64, dy: f64, dz: f64, r: f64) anyerror!Solid {
        return roundLine(eng, s, .{ dx, dy, dz }, r, false);
    }
    pub fn chamferAlong(eng: Solids, s: Solid, dx: f64, dy: f64, dz: f64, d: f64) anyerror!Solid {
        return roundLine(eng, s, .{ dx, dy, dz }, d, true);
    }
    fn roundLine(eng: Solids, s: Solid, dir: [3]f64, size: f64, chamfer: bool) anyerror!Solid {
        const long = std.math.sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
        if (!(size > 0) or !(long > 0)) return error.Degenerate;
        const f = eng.roundAlong orelse return error.Unsupported;
        return f(eng.ctx, s, .{ dir[0] / long, dir[1] / long, dir[2] / long }, size, chamfer);
    }
    pub fn section(eng: Solids, a: Allocator, s: Solid, plane: Plane) anyerror![]const Face {
        return (eng.section orelse return error.Unsupported)(eng.ctx, a, s, plane);
    }
    pub fn cutFaces(eng: Solids, s: Solid, plane: Plane, faces: []const Face, d0: f64, d1: f64) anyerror!Solid {
        if (!(d1 > d0)) return error.Degenerate;
        return (eng.cutFaces orelse return error.Unsupported)(eng.ctx, s, plane, faces, d0, d1);
    }
    fn rayAt(ns: []const f64) error{Degenerate}!Ray {
        if (ns.len != 6 or !(ns[3] * ns[3] + ns[4] * ns[4] + ns[5] * ns[5] > 0)) return error.Degenerate;
        return .{ .o = ns[0..3].*, .d = ns[3..6].* };
    }
    pub fn hole(eng: Solids, a: Allocator, s: Solid, rays: []const f64, diameter: f64, depth: f64, both: bool, point: f64, cut_: HoleCut, cut_diameter: f64, cut_depth: f64, cut_angle: f64) anyerror!Solid {
        if (rays.len % 6 != 0) return error.Degenerate;
        const rs = try a.alloc(Ray, rays.len / 6);
        for (rs, 0..) |*r, i| r.* = try rayAt(rays[6 * i ..][0..6]);
        return (eng.hole orelse return error.Unsupported)(eng.ctx, s, rs, .{ .diameter = diameter, .depth = depth, .both = both, .point = point, .cut = cut_, .cut_diameter = cut_diameter, .cut_depth = cut_depth, .cut_angle = cut_angle });
    }
    pub fn rod(eng: Solids, ray: []const f64, diameter: f64, length: f64) anyerror!Solid {
        return (eng.rod orelse return error.Unsupported)(eng.ctx, try rayAt(ray), diameter, length);
    }
    pub fn turnSolid(eng: Solids, s: Solid, ray: []const f64, angle: f64) anyerror!Solid {
        return (eng.turn orelse return error.Unsupported)(eng.ctx, s, try rayAt(ray), angle);
    }
    pub fn compound(eng: Solids, parts: []const Solid) anyerror!Solid {
        return (eng.compound orelse return error.Unsupported)(eng.ctx, parts);
    }
    pub fn roundAt(eng: Solids, s: Solid, z: f64, size: f64, chamfer: bool) anyerror!Solid {
        if (!(size > 0)) return error.Degenerate;
        return (eng.roundAt orelse return error.Unsupported)(eng.ctx, s, z, size, chamfer);
    }
    pub fn roundFaces(eng: Solids, s: Solid, faces: []const FaceRef, size: f64, chamfer: bool) anyerror!Solid {
        if (!(size > 0)) return error.Degenerate;
        return (eng.roundFaces orelse return error.Unsupported)(eng.ctx, s, faces, size, chamfer);
    }
    /// The shape a STEP file holds, in mm (no check of its contents: the
    /// block's `step` operation checks them against what was recorded).
    pub fn readStep(eng: Solids, path: []const u8) anyerror!Solid {
        return (eng.readStep orelse return error.Unsupported)(eng.ctx, path);
    }
    /// 1 if the kernel's checker finds the solid valid, else 0.
    pub fn valid(eng: Solids, s: Solid) anyerror!f64 {
        return @floatFromInt(@intFromBool(try (eng.valid orelse return error.Unsupported)(eng.ctx, s)));
    }
    pub fn volume(eng: Solids, s: Solid) anyerror!f64 {
        return eng.volume(eng.ctx, s);
    }
};

/// API and protection domains (the owner, 2026-12-10): native functions
/// are grouped, and a caller from outside (MCP, an extension) is granted
/// domains, never single functions. Zig code calls `ops` directly and is not
/// checked; wrappers for outside callers are generated from `api`.
pub const Domain = enum {
    /// Planar geometry: faces and 2D booleans (no kernel, no files).
    geometry_2d,
    /// Solids through the 3D engine.
    solids,
    /// Reading files the host resolves (external geometry).
    files,
};

/// One parameter of a bound function, as outside callers see it.
pub const Param = struct {
    name: []const u8,
    description: []const u8 = "",
    /// For a number: what it measures. Natively it is in base units (mm,
    /// degrees); a remote caller may give it in any unit of its dimension
    /// (every unit STEP carries: `units`).
    dimension: ?units.Dimension = null,
};

/// A binding (the owner, 2026-12-10): a native function, positional as it
/// is, given an external name and a name for each of its sequential
/// parameters as outside callers see them (those the host fills, an
/// allocator, the 2D backend, the 3D engine, are not named). Remote
/// wrappers, MCP tool definitions and their schemas are generated from it.
pub const Binding = struct {
    /// The external name (MCP's rules: A-Z a-z 0-9 _ - ., at most 128).
    name: []const u8,
    /// The native function's name in `ops`.
    native: []const u8,
    func: type,
    domain: Domain,
    title: []const u8,
    description: []const u8,
    params: []const Param,
};

/// Whether a parameter of type `T` is filled by the host, never by a caller.
pub fn hostFilled(comptime T: type) bool {
    return T == Allocator or T == Backend or T == Solids or T == Key;
}

/// Binds `ops.<native>` (checked at compile time: one `Param` per
/// parameter the host does not fill, and a valid external name).
pub fn bind(comptime native: []const u8, comptime b: struct {
    name: []const u8,
    domain: Domain,
    title: []const u8,
    description: []const u8,
    params: []const Param,
}) Binding {
    @setEvalBranchQuota(10_000);
    const f = @field(ops, native);
    comptime var n = 0;
    inline for (@typeInfo(@TypeOf(f)).@"fn".param_types) |t| {
        if (!hostFilled(t.?)) n += 1;
    }
    if (n != b.params.len) @compileError(b.name ++ ": a name is wanted for each parameter a caller gives");
    if (b.name.len == 0 or b.name.len > 128) @compileError(b.name ++ ": an external name is 1 to 128 characters");
    for (b.name) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.'))
        @compileError(b.name ++ ": an external name holds only A-Z a-z 0-9 _ - .");
    return .{
        .name = b.name,
        .native = native,
        .func = struct {
            pub const f_ = f;
        },
        .domain = b.domain,
        .title = b.title,
        .description = b.description,
        .params = b.params,
    };
}

/// Every function in `ops`, bound. A function with no binding fails the
/// tests (`test "block: every op is bound"`), so none is reachable from
/// outside without a domain.
pub const api = [_]Binding{
    bind("face", .{
        .name = "geom.face",
        .domain = .geometry_2d,
        .title = "Face from wires",
        .description = "The face a closed outer wire bounds, less closed hole wires inside it.",
        .params = &.{
            .{ .name = "outer", .description = "The outer wire (closed)." },
            .{ .name = "holes", .description = "Wires of holes inside it (closed); may be empty." },
        },
    }),
    bind("boolean", .{
        .name = "geom.boolean",
        .domain = .geometry_2d,
        .title = "2D boolean of faces",
        .description = "Fuse, cut or common of two sets of faces, exact (arcs kept as arcs, edges keep their source names).",
        .params = &.{
            .{ .name = "op", .description = "fuse, cut or common." },
            .{ .name = "a", .description = "The first faces." },
            .{ .name = "b", .description = "The second faces (cut: taken away from the first)." },
        },
    }),
    bind("extrude", .{
        .name = "solids.extrude",
        .domain = .solids,
        .title = "Extrude faces",
        .description = "A solid: faces swept straight up from z0 to z1.",
        .params = &.{
            .{ .name = "faces", .description = "The faces (one so far)." },
            .{ .name = "z0", .description = "Bottom.", .dimension = .length },
            .{ .name = "z1", .description = "Top, above the bottom.", .dimension = .length },
        },
    }),
    bind("cutSolid", .{
        .name = "solids.cut",
        .domain = .solids,
        .title = "Cut a solid",
        .description = "A solid with another cut out of it.",
        .params = &.{
            .{ .name = "solid", .description = "The solid cut." },
            .{ .name = "tool", .description = "The solid taken away." },
        },
    }),
    bind("sweep", .{
        .name = "solids.sweep",
        .domain = .solids,
        .title = "Sweep a profile",
        .description = "A solid: a profile face carried along a spine wire in z = 0, held square to it (u to the right of travel, v up).",
        .params = &.{
            .{ .name = "profile", .description = "The profile (one face)." },
            .{ .name = "spine", .description = "The spine wire." },
        },
    }),
    bind("roundRect", .{
        .name = "geom.round_rect",
        .domain = .geometry_2d,
        .title = "Rounded rectangle",
        .description = "A rounded rectangle's wire about a centre.",
        .params = &.{
            .{ .name = "cx", .description = "Centre x.", .dimension = .length },
            .{ .name = "cy", .description = "Centre y.", .dimension = .length },
            .{ .name = "w", .description = "Width, above 0.", .dimension = .length },
            .{ .name = "h", .description = "Height, above 0.", .dimension = .length },
            .{ .name = "r", .description = "Corner radius.", .dimension = .length },
        },
    }),
    bind("polygon", .{
        .name = "geom.polygon",
        .domain = .geometry_2d,
        .title = "Polygon face",
        .description = "The face of a closed polygon.",
        .params = &.{
            .{ .name = "points", .description = "Its corners as x, y pairs (mm), three or more." },
        },
    }),
    bind("pathNew", .{
        .name = "geom.path_new",
        .domain = .geometry_2d,
        .title = "New path",
        .description = "A path to draw step by step; its wire comes from geom.path_wire.",
        .params = &.{},
    }),
    bind("pathMove", .{
        .name = "geom.path_move",
        .domain = .geometry_2d,
        .title = "Path: start",
        .description = "Where the path starts.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "x", .description = "x.", .dimension = .length },
            .{ .name = "y", .description = "y.", .dimension = .length },
        },
    }),
    bind("pathLine", .{
        .name = "geom.path_line",
        .domain = .geometry_2d,
        .title = "Path: line",
        .description = "A line to a point.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "x", .description = "x.", .dimension = .length },
            .{ .name = "y", .description = "y.", .dimension = .length },
        },
    }),
    bind("pathArcCentre", .{
        .name = "geom.path_arc_centre",
        .domain = .geometry_2d,
        .title = "Path: arc about a centre",
        .description = "An arc about a centre to a point.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "cx", .description = "Centre x.", .dimension = .length },
            .{ .name = "cy", .description = "Centre y.", .dimension = .length },
            .{ .name = "x", .description = "End x.", .dimension = .length },
            .{ .name = "y", .description = "End y.", .dimension = .length },
            .{ .name = "turn", .description = "ccw or cw." },
        },
    }),
    bind("pathArcThrough", .{
        .name = "geom.path_arc_through",
        .domain = .geometry_2d,
        .title = "Path: arc through a point",
        .description = "An arc through a point to another.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "tx", .description = "Through x.", .dimension = .length },
            .{ .name = "ty", .description = "Through y.", .dimension = .length },
            .{ .name = "x", .description = "End x.", .dimension = .length },
            .{ .name = "y", .description = "End y.", .dimension = .length },
        },
    }),
    bind("pathTangentArc", .{
        .name = "geom.path_tangent_arc",
        .domain = .geometry_2d,
        .title = "Path: tangent arc",
        .description = "An arc on from the last edge, tangent to it, to a point.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "x", .description = "End x.", .dimension = .length },
            .{ .name = "y", .description = "End y.", .dimension = .length },
        },
    }),
    bind("pathCubic", .{
        .name = "geom.path_cubic",
        .domain = .geometry_2d,
        .title = "Path: cubic Bezier",
        .description = "A cubic Bezier by its two control points to a point.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
            .{ .name = "x1", .description = "First control x.", .dimension = .length },
            .{ .name = "y1", .description = "First control y.", .dimension = .length },
            .{ .name = "x2", .description = "Second control x.", .dimension = .length },
            .{ .name = "y2", .description = "Second control y.", .dimension = .length },
            .{ .name = "x", .description = "End x.", .dimension = .length },
            .{ .name = "y", .description = "End y.", .dimension = .length },
        },
    }),
    bind("pathClose", .{
        .name = "geom.path_close",
        .domain = .geometry_2d,
        .title = "Path: close",
        .description = "A line back to the start.",
        .params = &.{
            .{ .name = "path", .description = "The path." },
        },
    }),
    bind("pathWire", .{
        .name = "geom.path_wire",
        .domain = .geometry_2d,
        .title = "Path's wire",
        .description = "The wire the path drew, its edges named by step (fails with the first step's error, if one met one).",
        .params = &.{
            .{ .name = "path", .description = "The path." },
        },
    }),
    bind("facesCount", .{
        .name = "geom.faces_count",
        .domain = .geometry_2d,
        .title = "Count faces",
        .description = "How many faces.",
        .params = &.{
            .{ .name = "faces", .description = "The faces." },
        },
    }),
    bind("area", .{
        .name = "geom.area",
        .domain = .geometry_2d,
        .title = "Area",
        .description = "The faces' area, mm2.",
        .params = &.{
            .{ .name = "faces", .description = "The faces." },
        },
    }),
    bind("fuseSolids", .{
        .name = "solids.fuse",
        .domain = .solids,
        .title = "Fuse solids",
        .description = "Two solids joined.",
        .params = &.{
            .{ .name = "a", .description = "The first solid." },
            .{ .name = "b", .description = "The second solid." },
        },
    }),
    bind("commonSolids", .{
        .name = "solids.common",
        .domain = .solids,
        .title = "Common of solids",
        .description = "What two solids share.",
        .params = &.{
            .{ .name = "a", .description = "The first solid." },
            .{ .name = "b", .description = "The second solid." },
        },
    }),
    bind("translate", .{
        .name = "solids.translate",
        .domain = .solids,
        .title = "Move a solid",
        .description = "A moved copy of a solid.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "dx", .description = "Along x.", .dimension = .length },
            .{ .name = "dy", .description = "Along y.", .dimension = .length },
            .{ .name = "dz", .description = "Along z.", .dimension = .length },
        },
    }),
    bind("filletIn", .{
        .name = "solids.fillet_in",
        .domain = .solids,
        .title = "Fillet edges in a box",
        .description = "A copy with every edge lying wholly in a box rounded (none there: fails).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "x0", .description = "Box corner x.", .dimension = .length },
            .{ .name = "y0", .description = "Box corner y.", .dimension = .length },
            .{ .name = "z0", .description = "Box corner z.", .dimension = .length },
            .{ .name = "x1", .description = "Other corner x.", .dimension = .length },
            .{ .name = "y1", .description = "Other corner y.", .dimension = .length },
            .{ .name = "z1", .description = "Other corner z.", .dimension = .length },
            .{ .name = "r", .description = "Radius, above 0.", .dimension = .length },
        },
    }),
    bind("chamferIn", .{
        .name = "solids.chamfer_in",
        .domain = .solids,
        .title = "Chamfer edges in a box",
        .description = "A copy with every edge lying wholly in a box bevelled (none there: fails).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "x0", .description = "Box corner x.", .dimension = .length },
            .{ .name = "y0", .description = "Box corner y.", .dimension = .length },
            .{ .name = "z0", .description = "Box corner z.", .dimension = .length },
            .{ .name = "x1", .description = "Other corner x.", .dimension = .length },
            .{ .name = "y1", .description = "Other corner y.", .dimension = .length },
            .{ .name = "z1", .description = "Other corner z.", .dimension = .length },
            .{ .name = "d", .description = "Distance back, above 0.", .dimension = .length },
        },
    }),
    bind("filletAlong", .{
        .name = "solids.fillet_along",
        .domain = .solids,
        .title = "Fillet edges along a direction",
        .description = "A copy with every straight edge along a direction that two faces meet at rounded (none: fails).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "dx", .description = "The direction's x." },
            .{ .name = "dy", .description = "Its y." },
            .{ .name = "dz", .description = "Its z." },
            .{ .name = "r", .description = "Radius, above 0.", .dimension = .length },
        },
    }),
    bind("chamferAlong", .{
        .name = "solids.chamfer_along",
        .domain = .solids,
        .title = "Chamfer edges along a direction",
        .description = "A copy with every straight edge along a direction that two faces meet at bevelled (none: fails).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "dx", .description = "The direction's x." },
            .{ .name = "dy", .description = "Its y." },
            .{ .name = "dz", .description = "Its z." },
            .{ .name = "d", .description = "Distance back, above 0.", .dimension = .length },
        },
    }),
    bind("section", .{
        .name = "solids.section",
        .domain = .solids,
        .title = "Section",
        .description = "The exact section of a solid by a plane, as faces in the plane's u, v.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "plane", .description = "Origin, x direction and normal: 9 numbers." },
        },
    }),
    bind("cutFaces", .{
        .name = "solids.cut_faces",
        .domain = .solids,
        .title = "Cut faces into a solid",
        .description = "Faces drawn on a plane, swept along its normal from d0 to d1, cut out of a solid.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "plane", .description = "Origin, x direction and normal: 9 numbers." },
            .{ .name = "faces", .description = "The faces, in the plane's u, v." },
            .{ .name = "d0", .description = "Start along the normal.", .dimension = .length },
            .{ .name = "d1", .description = "End along the normal, beyond the start.", .dimension = .length },
        },
    }),
    bind("hole", .{
        .name = "solids.hole",
        .domain = .solids,
        .title = "Holes in a solid",
        .description = "A copy with a hole along each of some lines, all the same: plain, or with a counterbore or countersink where it starts.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "rays", .description = "Where each starts and its direction: 6 numbers a hole." },
            .{ .name = "diameter", .description = "How wide.", .dimension = .length },
            .{ .name = "depth", .description = "How far its full width goes; 0: through all.", .dimension = .length },
            .{ .name = "both", .description = "true: through what is behind where it starts too." },
            .{ .name = "point", .description = "The angle of the point a drill leaves beyond the depth, radians; 0: flat." },
            .{ .name = "cut", .description = "What it has where it starts." },
            .{ .name = "cut_diameter", .description = "How wide that is; 0 for none.", .dimension = .length },
            .{ .name = "cut_depth", .description = "How deep a counterbore is.", .dimension = .length },
            .{ .name = "cut_angle", .description = "A countersink's whole angle, radians." },
        },
    }),
    bind("rod", .{
        .name = "solids.rod",
        .domain = .solids,
        .title = "Rod",
        .description = "A round bar along a line.",
        .params = &.{
            .{ .name = "ray", .description = "Where it starts and its direction: 6 numbers." },
            .{ .name = "diameter", .description = "How wide.", .dimension = .length },
            .{ .name = "length", .description = "How long.", .dimension = .length },
        },
    }),
    bind("turnSolid", .{
        .name = "solids.turn",
        .domain = .solids,
        .title = "Turn a solid",
        .description = "A copy turned about a line, anticlockwise seen from where it points.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "ray", .description = "A place on the line and its direction: 6 numbers." },
            .{ .name = "angle", .description = "How far, radians." },
        },
    }),
    bind("compound", .{
        .name = "solids.compound",
        .domain = .solids,
        .title = "Compound of solids",
        .description = "Solids held as one, unjoined.",
        .params = &.{
            .{ .name = "parts", .description = "The solids." },
        },
    }),
    bind("roundAt", .{
        .name = "solids.round_at",
        .domain = .solids,
        .title = "Round edges in a plane",
        .description = "A copy with every edge lying in the plane z rounded or bevelled (none there: fails).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "z", .description = "The plane's height.", .dimension = .length },
            .{ .name = "size", .description = "Radius, or distance back for a chamfer; above 0.", .dimension = .length },
            .{ .name = "chamfer", .description = "true: bevel; false: round." },
        },
    }),
    bind("roundFaces", .{
        .name = "solids.round_faces",
        .domain = .solids,
        .title = "Round a face's edges",
        .description = "A copy with every edge of the named faces rounded or bevelled. Faces are named by the operation that made them and their role: \"op:top\", \"op:bottom\", \"op:side:key\" (swept from the 2D edge with that key), \"op:face:i\" (a STEP file's).",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
            .{ .name = "faces", .description = "The faces, by name." },
            .{ .name = "size", .description = "Radius, or distance back for a chamfer; above 0.", .dimension = .length },
            .{ .name = "chamfer", .description = "true: bevel; false: round." },
        },
    }),
    bind("readStep", .{
        .name = "solids.read_step",
        .domain = .files,
        .title = "Read a STEP file",
        .description = "The shape a STEP file holds, as one solid in mm (its own length unit converted).",
        .params = &.{
            .{ .name = "path", .description = "The file's path, as the host resolves it." },
        },
    }),
    bind("valid", .{
        .name = "solids.valid",
        .domain = .solids,
        .title = "Check a solid",
        .description = "1 if the kernel's checker finds the solid valid, else 0.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
        },
    }),
    bind("volume", .{
        .name = "solids.volume",
        .domain = .solids,
        .title = "Volume",
        .description = "A solid's volume, mm3.",
        .params = &.{
            .{ .name = "solid", .description = "The solid." },
        },
    }),
};

/// The binding of `ops.<native>` (null: not offered outside).
pub fn bindingOf(comptime native: []const u8) ?Binding {
    @setEvalBranchQuota(100_000);
    inline for (api) |b| if (comptime std.mem.eql(u8, b.native, native)) return b;
    return null;
}

/// What a reference to an operation making `k` gives once run.
pub fn Result(comptime k: Kind) type {
    return switch (k) {
        .wire => Wire,
        .faces => []const Face,
        .solid => Solid,
    };
}

fn hashIn(h: *std.hash.Wyhash, d: Done) void {
    h.update(std.mem.asBytes(&d.hash));
}

/// A wire's geometry, as drawn now (its resolved values), and its names.
fn hashWire(h: *std.hash.Wyhash, w: Wire, key: u64) void {
    h.update(std.mem.asBytes(&key));
    for (w.segments) |s| {
        h.update(@tagName(s));
        switch (s) {
            inline else => |p| h.update(std.mem.asBytes(&p)),
        }
    }
    // Names field by field: no padding read.
    if (w.names) |ns| for (ns) |n| {
        h.update(std.mem.asBytes(&n.key));
        h.update(std.mem.asBytes(&n.t0));
        h.update(std.mem.asBytes(&n.t1));
    };
}

const testing = std.testing;

fn square(b: *Block, a: Allocator, x: f64, y: f64, s: f64, key: u64) !Ref(.wire) {
    return b.wire(try root.roundRect(a, x, y, s, s, 0, key));
}

test "block: 2D ops recorded without try, run at the end; a plate less a hole" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: Block = .init(testing.allocator, .{});
    defer b.deinit();
    const plate = b.face(try square(&b, a, 0, 0, 10, 100), &.{});
    const hole = b.face(try square(&b, a, 0, 0, 4, 200), &.{});
    const holed = b.cut(plate, hole);
    try testing.expectEqual(0, b.done.items.len); // nothing run yet
    try b.end();
    var area: f64 = 0;
    for (b.get(holed)) |f| area += f.area();
    try testing.expectApproxEqAbs(84, area, 1e-9);
    try testing.expectEqual(5, b.program().len);
}

test "block: eval runs only as far as asked; the hash follows the inputs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: Block = .init(testing.allocator, .{});
    defer b.deinit();
    const sq = try square(&b, a, 0, 0, 10, 100);
    const f = b.face(sq, &.{});
    const g = b.face(try square(&b, a, 0, 0, 12, 100), &.{});
    const faces = try b.eval(f);
    try testing.expectApproxEqAbs(100, faces[0].area(), 1e-9);
    try testing.expectEqual(2, b.done.items.len);
    try b.end();
    try testing.expect(b.hashOf(f) != b.hashOf(g));
}

test "block: a failure names its operation and source line; later ops do nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: Block = .init(testing.allocator, .{}); // no 3D engine
    defer b.deinit();
    const f = b.face(try square(&b, a, 0, 0, 10, 100), &.{});
    const s = b.at(@src()).extrude(f, .of(0), .of(3));
    _ = b.cutSolid(s, s);
    try testing.expectError(error.Failed, b.end());
    const why = b.failure().?;
    try testing.expectEqual(error.NoSolids, why.err);
    try testing.expectEqual(OpKind.extrude, why.kind.?);
    try testing.expect(std.mem.endsWith(u8, why.src.?.file, "block.zig"));
    try testing.expectEqual(2, b.done.items.len);
}

test "block: an open wire's face fails at its op; a reference from another block is refused" {
    var b: Block = .init(testing.allocator, .{});
    defer b.deinit();
    const open = b.wire(.{ .segments = &.{.{ .line = .{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 } } }} });
    _ = b.face(open, &.{});
    try testing.expectError(error.Failed, b.end());
    try testing.expectEqual(error.NotClosed, b.failure().?.err);

    var c: Block = .init(testing.allocator, .{});
    defer c.deinit();
    _ = c.face(open, &.{});
    try testing.expectError(error.Failed, c.end());
    try testing.expectEqual(error.ForeignRef, c.failure().?.err);
}

test "block: a direct call and a block run the same function, with the same result" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try root.roundRect(a, 0, 0, 10, 10, 2, 100);
    const small = try root.roundRect(a, 0, 0, 4, 4, 0, 200);
    const direct = try ops.boolean(exact.backend, a, .cut, try ops.face(a, big, &.{}), try ops.face(a, small, &.{}));
    var b: Block = .init(testing.allocator, .{});
    defer b.deinit();
    const r = b.cut(b.face(b.wire(big), &.{}), b.face(b.wire(small), &.{}));
    try b.end();
    var x: f64 = 0;
    var y: f64 = 0;
    for (direct) |f| x += f.area();
    for (b.get(r)) |f| y += f.area();
    try testing.expectEqual(x, y);
}

test "block: every op is bound" {
    inline for (comptime std.meta.declarations(ops)) |name| {
        try testing.expect(bindingOf(name) != null);
    }
    try testing.expectEqual(Domain.solids, bindingOf("extrude").?.domain);
}

/// A stand-in 3D engine for the tests: a solid is only its faces' names,
/// made and carried as an engine with the kernel's history would.
const NameEngine = struct {
    gpa: Allocator,
    op: OpId = @fromBackingInt(@intCast(0)),
    made: std.ArrayList(*std.ArrayList(?FaceName)) = .empty,

    fn solids(e: *NameEngine) Solids {
        return .{ .ctx = e, .kernel = "names only", .extrude = extrude, .cut = cut, .sweep = sweep, .volume = volume, .release = release, .why = why, .tag = tag, .faceNames = faceNames, .roundFaces = roundFaces };
    }
    fn of(ctx: ?*anyopaque) *NameEngine {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn new(e: *NameEngine) !*std.ArrayList(?FaceName) {
        const l = try e.gpa.create(std.ArrayList(?FaceName));
        l.* = .empty;
        try e.made.append(e.gpa, l);
        return l;
    }
    fn list(s: Solid) *std.ArrayList(?FaceName) {
        return @ptrCast(@alignCast(s.ptr));
    }
    fn tag(ctx: ?*anyopaque, op: OpId) void {
        of(ctx).op = op;
    }
    fn extrude(ctx: ?*anyopaque, faces: []const Face, _: f64, _: f64) anyerror!Solid {
        const e = of(ctx);
        const l = try e.new();
        try l.append(e.gpa, .{ .op = e.op, .role = .bottom });
        try l.append(e.gpa, .{ .op = e.op, .role = .top });
        for (faces) |f| for ([_][]const Wire{ &.{f.outer}, f.holes }) |ws| for (ws) |w| for (w.segments, 0..) |_, i| {
            const n: root.Name = if (w.names) |ns| ns[i] else .none;
            try l.append(e.gpa, if (n.isNone()) null else .{ .op = e.op, .role = .{ .side = n } });
        };
        return .{ .ptr = l };
    }
    fn cut(ctx: ?*anyopaque, x: Solid, y: Solid) anyerror!Solid {
        // The body's faces, then the tool's (its walls now the body's).
        const e = of(ctx);
        const l = try e.new();
        try l.appendSlice(e.gpa, list(x).items);
        try l.appendSlice(e.gpa, list(y).items);
        return .{ .ptr = l };
    }
    fn sweep(_: ?*anyopaque, _: []const Face, _: Wire) anyerror!Solid {
        return error.Unsupported;
    }
    fn roundFaces(ctx: ?*anyopaque, s: Solid, refs: []const FaceRef, _: f64, _: bool) anyerror!Solid {
        const e = of(ctx);
        for (refs) |r| {
            for (list(s).items) |n| {
                if (n != null and r.matches(n.?)) break;
            } else return error.NoSuchFace;
        }
        const l = try e.new();
        try l.appendSlice(e.gpa, list(s).items);
        return .{ .ptr = l };
    }
    fn faceNames(_: ?*anyopaque, a: Allocator, s: Solid) anyerror![]const ?FaceName {
        return a.dupe(?FaceName, list(s).items);
    }
    fn volume(_: ?*anyopaque, _: Solid) anyerror!f64 {
        return 0;
    }
    fn release(_: ?*anyopaque, _: Solid) void {}
    fn why(_: ?*anyopaque) []const u8 {
        return "";
    }
    fn deinit(e: *NameEngine) void {
        for (e.made.items) |l| {
            l.deinit(e.gpa);
            e.gpa.destroy(l);
        }
        e.made.deinit(e.gpa);
    }
};

test "block: faces named by the operation and role that made them, referred to through later operations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var eng: NameEngine = .{ .gpa = testing.allocator };
    defer eng.deinit();
    var b: Block = .init(testing.allocator, .{ .solids = eng.solids() });
    defer b.deinit();
    const plate = b.extrude(b.face(b.wire(try root.roundRect(a, 0, 0, 20, 10, 0, 100)), &.{}), .of(0), .of(3));
    const boss = b.extrude(b.face(b.wire(try root.roundRect(a, 0, 0, 4, 4, 0, 200)), &.{}), .of(1), .of(4));
    const cut = b.cutSolid(plate, boss);
    const side_key = (try root.roundRect(a, 0, 0, 20, 10, 0, 100)).names.?[0].key;
    const rounded = b.roundFaces(cut, &.{ .{ .op = plate.id, .role = .top }, .{ .op = plate.id, .role = .{ .side = side_key } } }, .of(0.5), false);
    try b.end();
    const names = try b.faceNames(a, rounded);
    // The plate's caps and four sides, the boss's: by op and role.
    try testing.expectEqual(12, names.len);
    try testing.expectEqual(FaceName{ .op = plate.id, .role = .top }, names[1].?);
    try testing.expectEqual(boss.id, names[7].?.op);
    try testing.expectEqual(FaceRef.parse("0:side:7"), FaceRef{ .op = @fromBackingInt(@intCast(0)), .role = .{ .side = 7 } });
    try testing.expectEqual(null, FaceRef.parse("0:top:1"));

    // A reference to a face no operation made: refused at its op.
    var c: Block = .init(testing.allocator, .{ .solids = eng.solids() });
    defer c.deinit();
    const p2 = c.extrude(c.face(c.wire(try root.roundRect(a, 0, 0, 20, 10, 0, 100)), &.{}), .of(0), .of(3));
    _ = c.roundFaces(p2, &.{.{ .op = p2.id, .role = .{ .side = 12345 } }}, .of(0.5), false);
    try testing.expectError(error.Failed, c.end());
    try testing.expectEqual(error.NoSuchFace, c.failure().?.err);
}

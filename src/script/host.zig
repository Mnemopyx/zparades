//! Geometry for scripts and extensions compiled to Wasm (from Graven's
//! bridge/occt/wasm_geom.zig, 2026-12-25): host functions in import module
//! "zparades", which `zparades.ts` makes classes of. Each is a thin adapter onto the library's remote calls (`topo.rpc`, the
//! owner, 2026-12-10): the call goes to the bound function of the same
//! name in `topo.block.api` (`face` → `geom.face`, `extrude` →
//! `solids.extrude`), through the "wasm" interface's session, which holds
//! the values, checks the script's granted domains and the handles,
//! and fills the host's parameters (the 3D engine: OCCT through the
//! direct bindings, `zparades_occt.Engine`). A module holds `u32` handles (`rpc.Session.
//! narrow`: an index and a generation, so a handle used after `release` is
//! refused, not taken for another shape). Every call returns a status
//! (`Status`); results go through out-pointers in the module's memory,
//! checked against its bounds. Freeing the host frees everything the
//! module left in its table.
//!
//!   round_rect(cx, cy, w, h, r, *wire)      a rounded rectangle's wire
//!   path_new(*path)                         a path drawn step by step
//!                                           through zparades' builder:
//!   path_move(path, x, y)                     its start
//!   path_line(path, x, y)                     a line to a point
//!   path_arc_centre(path, cx, cy, x, y, cw)   an arc about a centre to a
//!                                             point (cw 0: anticlockwise)
//!   path_arc_through(path, tx, ty, x, y)      an arc through a point
//!   path_tangent_arc(path, x, y)              an arc on from the last edge
//!   path_cubic(path, x1, y1, x2, y2, x, y)    a cubic Bézier
//!   path_close(path)                          a line back to the start
//!   path_wire(path, *wire)                    the wire drawn (the path's
//!                                             first error, if a step met
//!                                             one); edges named by step
//!   polygon(*pts, n, *face)                 a face of n points (x, y pairs)
//!   face(wire, *face)                       the face an enclosed wire bounds
//!   sweep(face, wire, *solid)               a profile swept along a wire
//!   extrude(face, z0, z1, *solid)           a face swept straight up
//!   fuse / cut / common(a, b, *solid)       set operations on solids
//!   translate(solid, dx, dy, dz, *solid)    a moved copy
//!   fillet_in(solid, x0, y0, z0, x1, y1, z1, r, *solid)
//!                                           a copy with every edge lying
//!                                           wholly in that box rounded to
//!                                           radius r (none there: failed)
//!   chamfer_in(solid, x0, y0, z0, x1, y1, z1, d, *solid)
//!                                           the same, bevelled d back
//!   fillet_along / chamfer_along(solid, dx, dy, dz, size, *solid)
//!                                           the same for every straight edge
//!                                           along a direction
//!   round_at(solid, z, size, chamfer, *solid)
//!                                           the same for every edge at a height
//!   faces_boolean(a, b, op, *faces)         2D faces fused (0), cut (1) or
//!                                           what they have in common (2)
//!   section(solid, *plane, *faces)          the exact section by a plane
//!                                           (plane: 9 numbers, origin,
//!                                           x direction, normal): faces in
//!                                           the plane's (u, v)
//!   faces_count(faces, *u32)                how many
//!   area(face or faces, *f64)               area, mm²
//!   cut_faces(solid, *plane, face or faces, d0, d1, *solid)
//!                                           2D faces drawn on the plane
//!                                           swept along its normal from d0
//!                                           to d1 (infinite: through all)
//!                                           and cut out of the solid
//!   hole(solid, *rays, n, *sizes, 6, cut, both, *solid)
//!                                           a hole along each ray (6 numbers:
//!                                           a place and a direction); sizes:
//!                                           diameter, depth (0: through),
//!                                           point angle, then the diameter,
//!                                           depth and angle of what is cut
//!                                           where it starts (cut 1: a
//!                                           counterbore, 2: a countersink)
//!   rod(*ray, 6, diameter, length, *solid)  a round bar
//!   turn(solid, *ray, 6, angle, *solid)     a copy turned about a line
//!   volume(solid, *f64)                     its volume, mm³
//!   release(handle)                         done with it
//!   result(solid)                           what the script made, given to
//!                                           the host (no longer the module's)
//!   error(*buf, len) -> len                 the last failure's message
//!   log(*text, len)                         a line for whoever runs it

const std = @import("std");
const c = @import("wamr");
const topo = @import("zparades");
pub const zparades_occt = @import("zparades_occt");
const rpc = topo.rpc;

/// An OCCT solid, as `Host.take` hands one over.
pub const Solid = zparades_occt.Shape;

const Allocator = std.mem.Allocator;
const Arg = rpc.Arg;

pub const Status = enum(i32) {
    ok = 0,
    /// Not a handle the table holds (never made, released, or 0).
    bad_handle = 1,
    /// A handle of another kind (a wire where a face was wanted).
    wrong_kind = 2,
    /// The geometry could not be made (`error` says why).
    failed = 3,
    /// A pointer outside the module's memory.
    bad_pointer = 4,
    /// The table is full (`max_handles`).
    full = 5,
    /// The script was not granted the function's domain (`error` names
    /// it).
    not_granted = 6,
};

/// The script library, `zparades.ts`: what a script imports from "zparades".
pub const library = @embedFile("zparades.ts");

pub const max_handles = 1 << 16;

/// The remote interface scripts call through, and what it offers.
pub const interface: rpc.Interface = .{ .name = "wasm", .exposes = .initMany(&.{ .geometry_2d, .solids }) };

/// One module's shapes, and what it gave back.
pub const Host = struct {
    gpa: Allocator,
    engine: *zparades_occt.Engine,
    session: rpc.Session,
    /// The solid the script handed over with `result`, the host's to free.
    result: ?*Solid = null,
    err: [256]u8 = undefined,
    err_len: usize = 0,

    /// A module's host, granted `granted` (of what `interface` exposes).
    pub fn init(gpa: Allocator, granted: rpc.Domains) Allocator.Error!Host {
        const e = try gpa.create(zparades_occt.Engine);
        e.* = .{ .gpa = gpa };
        return .{ .gpa = gpa, .engine = e, .session = .init(gpa, interface, granted, .{ .solids = e.solids() }) };
    }

    pub fn deinit(h: *Host) void {
        h.session.deinit();
        if (h.result) |r| zparades_occt.freeHeap(r);
        h.gpa.destroy(h.engine);
        h.* = undefined;
    }

    /// The solid handed over, now the caller's (null if none).
    pub fn take(h: *Host) ?*Solid {
        defer h.result = null;
        return h.result;
    }

    /// Shapes the module still holds.
    pub fn live(h: *const Host) usize {
        return h.session.live();
    }

    pub fn fail(h: *Host, comptime fmt: []const u8, args: anytype) Status {
        const m = std.fmt.bufPrint(&h.err, fmt, args) catch h.err[0..];
        h.err_len = m.len;
        return .failed;
    }
};

/// The host the module's calls go to: set by whoever calls into it.
pub var current: ?*Host = null;

fn host() *Host {
    return current.?;
}

// Out-pointers and arrays in the module's memory, as host parameters.
pub const OutU32 = struct { p: *align(1) u32 };
pub const OutF64 = struct { p: *align(1) f64 };
pub const F64s = struct { s: []align(1) const f64 };
pub const U32s = struct { s: []align(1) const u32 };
pub const Buf = struct { s: []u8 };

/// A module's handle as the session's.
pub fn hd(x: u32) Arg {
    return .{ .handle = host().session.widen(x) };
}

/// Numbers from the module's memory, copied (aligned) into the session.
fn nums(p: F64s) error{OutOfMemory}!Arg {
    const ns = try host().session.arena.allocator().alloc(f64, p.s.len);
    for (ns, p.s) |*d, v| d.* = v;
    return .{ .nums = ns };
}

/// The status for a remote call's error, its message kept for `error`.
fn statusOf(name: []const u8, err: rpc.Error) Status {
    const h = host();
    return switch (err) {
        error.BadHandle => .bad_handle,
        error.WrongKind => .wrong_kind,
        error.NotGranted, error.NotExposed => blk: {
            _ = h.fail("{s}: not granted", .{name});
            break :blk .not_granted;
        },
        error.Failed => blk: {
            var buf: [200]u8 = undefined;
            break :blk h.fail("{s}", .{h.session.message(&buf)});
        },
        else => h.fail("{s}: {s}", .{ name, @errorName(err) }),
    };
}

fn call(comptime name: []const u8, args: []const Arg) rpc.Error!rpc.Result {
    return host().session.callAny(name, args);
}

/// A call whose result is a new handle, written to `out`.
pub fn toHandle(comptime name: []const u8, args: []const Arg, out: OutU32) Status {
    const r = call(name, args) catch |e| return statusOf(name, e);
    const n = rpc.Session.narrow(r.handle) orelse {
        host().session.release(r.handle) catch {};
        return .full;
    };
    out.p.* = n;
    return .ok;
}

/// A call that changes what a handle holds (a path's step).
fn toNone(comptime name: []const u8, args: []const Arg) Status {
    _ = call(name, args) catch |e| return statusOf(name, e);
    return .ok;
}

fn toNum(comptime name: []const u8, args: []const Arg) rpc.Error!f64 {
    return (try call(name, args)).num;
}

fn hRoundRect(cx: f64, cy: f64, w: f64, h: f64, r: f64, out: OutU32) Status {
    return toHandle("geom.round_rect", &.{ .{ .num = cx }, .{ .num = cy }, .{ .num = w }, .{ .num = h }, .{ .num = r } }, out);
}

fn hPathNew(out: OutU32) Status {
    return toHandle("geom.path_new", &.{}, out);
}
fn hPathMove(ph: u32, x: f64, y: f64) Status {
    return toNone("geom.path_move", &.{ hd(ph), .{ .num = x }, .{ .num = y } });
}
fn hPathLine(ph: u32, x: f64, y: f64) Status {
    return toNone("geom.path_line", &.{ hd(ph), .{ .num = x }, .{ .num = y } });
}
fn hPathArcCentre(ph: u32, cx: f64, cy: f64, x: f64, y: f64, cw: u32) Status {
    return toNone("geom.path_arc_centre", &.{ hd(ph), .{ .num = cx }, .{ .num = cy }, .{ .num = x }, .{ .num = y }, .{ .word = if (cw != 0) "cw" else "ccw" } });
}
fn hPathArcThrough(ph: u32, tx: f64, ty: f64, x: f64, y: f64) Status {
    return toNone("geom.path_arc_through", &.{ hd(ph), .{ .num = tx }, .{ .num = ty }, .{ .num = x }, .{ .num = y } });
}
fn hPathTangentArc(ph: u32, x: f64, y: f64) Status {
    return toNone("geom.path_tangent_arc", &.{ hd(ph), .{ .num = x }, .{ .num = y } });
}
fn hPathCubic(ph: u32, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64) Status {
    return toNone("geom.path_cubic", &.{ hd(ph), .{ .num = x1 }, .{ .num = y1 }, .{ .num = x2 }, .{ .num = y2 }, .{ .num = x }, .{ .num = y } });
}
fn hPathClose(ph: u32) Status {
    return toNone("geom.path_close", &.{hd(ph)});
}
fn hPathWire(ph: u32, out: OutU32) Status {
    return toHandle("geom.path_wire", &.{hd(ph)}, out);
}

fn hPolygon(pts: F64s, out: OutU32) Status {
    const a = nums(pts) catch return .failed;
    return toHandle("geom.polygon", &.{a}, out);
}

fn hFace(wh: u32, out: OutU32) Status {
    return toHandle("geom.face", &.{ hd(wh), .{ .handles = &.{} } }, out);
}

fn hSweep(fh: u32, wh: u32, out: OutU32) Status {
    return toHandle("solids.sweep", &.{ hd(fh), hd(wh) }, out);
}

fn hExtrude(fh: u32, z0: f64, z1: f64, out: OutU32) Status {
    return toHandle("solids.extrude", &.{ hd(fh), .{ .num = z0 }, .{ .num = z1 } }, out);
}

fn hFuse(a: u32, b: u32, out: OutU32) Status {
    return toHandle("solids.fuse", &.{ hd(a), hd(b) }, out);
}
fn hCut(a: u32, b: u32, out: OutU32) Status {
    return toHandle("solids.cut", &.{ hd(a), hd(b) }, out);
}
fn hCommon(a: u32, b: u32, out: OutU32) Status {
    return toHandle("solids.common", &.{ hd(a), hd(b) }, out);
}

fn hTranslate(sh: u32, dx: f64, dy: f64, dz: f64, out: OutU32) Status {
    return toHandle("solids.translate", &.{ hd(sh), .{ .num = dx }, .{ .num = dy }, .{ .num = dz } }, out);
}

fn hFilletIn(sh: u32, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, r: f64, out: OutU32) Status {
    return toHandle("solids.fillet_in", &.{ hd(sh), .{ .num = x0 }, .{ .num = y0 }, .{ .num = z0 }, .{ .num = x1 }, .{ .num = y1 }, .{ .num = z1 }, .{ .num = r } }, out);
}
fn hChamferIn(sh: u32, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, d: f64, out: OutU32) Status {
    return toHandle("solids.chamfer_in", &.{ hd(sh), .{ .num = x0 }, .{ .num = y0 }, .{ .num = z0 }, .{ .num = x1 }, .{ .num = y1 }, .{ .num = z1 }, .{ .num = d } }, out);
}

fn hFilletAlong(sh: u32, dx: f64, dy: f64, dz: f64, r: f64, out: OutU32) Status {
    return toHandle("solids.fillet_along", &.{ hd(sh), .{ .num = dx }, .{ .num = dy }, .{ .num = dz }, .{ .num = r } }, out);
}
fn hChamferAlong(sh: u32, dx: f64, dy: f64, dz: f64, d: f64, out: OutU32) Status {
    return toHandle("solids.chamfer_along", &.{ hd(sh), .{ .num = dx }, .{ .num = dy }, .{ .num = dz }, .{ .num = d } }, out);
}

fn hRoundAt(sh: u32, z: f64, size: f64, chamfer: u32, out: OutU32) Status {
    return toHandle("solids.round_at", &.{ hd(sh), .{ .num = z }, .{ .num = size }, .{ .word = if (chamfer != 0) "true" else "false" } }, out);
}

fn hFacesBoolean(a: u32, b: u32, op: u32, out: OutU32) Status {
    const word: []const u8 = switch (op) {
        0 => "fuse",
        1 => "cut",
        else => "common",
    };
    return toHandle("geom.boolean", &.{ .{ .word = word }, hd(a), hd(b) }, out);
}

fn hSection(sh: u32, p: F64s, out: OutU32) Status {
    if (p.s.len != 9) return host().fail("section: a plane is 9 numbers", .{});
    const pl = nums(p) catch return .failed;
    return toHandle("solids.section", &.{ hd(sh), pl }, out);
}

fn hFacesCount(fh: u32, out: OutU32) Status {
    const n = toNum("geom.faces_count", &.{hd(fh)}) catch |e| return statusOf("faces_count", e);
    out.p.* = @intFromFloat(n);
    return .ok;
}

fn hArea(fh: u32, out: OutF64) Status {
    out.p.* = toNum("geom.area", &.{hd(fh)}) catch |e| return statusOf("area", e);
    return .ok;
}

fn hCutFaces(sh: u32, p: F64s, fh: u32, d0: f64, d1: f64, out: OutU32) Status {
    if (p.s.len != 9) return host().fail("cut_faces: a plane is 9 numbers", .{});
    const pl = nums(p) catch return .failed;
    return toHandle("solids.cut_faces", &.{ hd(sh), pl, hd(fh), .{ .num = d0 }, .{ .num = d1 } }, out);
}

fn hHole(sh: u32, rays: F64s, sizes: F64s, cut: u32, both: u32, out: OutU32) Status {
    const z = sizes.s;
    if (z.len != 6) return host().fail("hole: its sizes are 6 numbers", .{});
    const word: []const u8 = switch (cut) {
        0 => "none",
        1 => "counterbore",
        else => "countersink",
    };
    const at = nums(rays) catch return .failed;
    return toHandle("solids.hole", &.{ hd(sh), at, .{ .num = z[0] }, .{ .num = z[1] }, .{ .word = if (both != 0) "true" else "false" }, .{ .num = z[2] }, .{ .word = word }, .{ .num = z[3] }, .{ .num = z[4] }, .{ .num = z[5] } }, out);
}

fn hRod(ray: F64s, diameter: f64, length: f64, out: OutU32) Status {
    return toHandle("solids.rod", &.{ nums(ray) catch return .failed, .{ .num = diameter }, .{ .num = length } }, out);
}

fn hTurn(sh: u32, ray: F64s, angle: f64, out: OutU32) Status {
    return toHandle("solids.turn", &.{ hd(sh), nums(ray) catch return .failed, .{ .num = angle } }, out);
}

fn hVolume(sh: u32, out: OutF64) Status {
    out.p.* = toNum("solids.volume", &.{hd(sh)}) catch |e| return statusOf("volume", e);
    return .ok;
}

fn hRelease(h: u32) Status {
    host().session.release(host().session.widen(h)) catch |e| return statusOf("release", e);
    return .ok;
}

fn hResult(sh: u32) Status {
    const h = host();
    const s = h.session.takeSolid(h.session.widen(sh)) catch |e| return statusOf("result", e);
    if (h.result) |r| zparades_occt.freeHeap(r);
    // Out of the engine's hands (its allocator) onto the heap the host frees.
    const moved = h.engine.take(s);
    h.result = zparades_occt.toHeap(moved) catch return h.fail("result: out of memory", .{});
    return .ok;
}

/// Where a script's `log` goes: the program's to set.
pub var log: *const fn (text: []const u8) void = toStderr;

fn toStderr(text: []const u8) void {
    std.debug.print("{s}\n", .{text});
}

fn hLog(text: Buf) void {
    log(text.s);
}

fn hError(buf: Buf) i32 {
    const h = host();
    const n = @min(buf.s.len, h.err_len);
    @memcpy(buf.s[0..n], h.err[0..n]);
    return @intCast(n);
}

/// A host function as a WAMR raw native: 64-bit argument slots in, the result in the first. An
/// out-pointer is one slot, checked for its size; an array or buffer two
/// (pointer, count). A pointer outside the module's memory: `bad_pointer`.
pub fn rawThunk(comptime f: anytype) *const anyopaque {
    const P = @typeInfo(@TypeOf(f)).@"fn".param_types;
    const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    const T = struct {
        fn call(e: c.wasm_exec_env_t, args: [*]u64) callconv(.c) void {
            const mi = c.wasm_runtime_get_module_inst(e);
            var vals: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
            comptime var slot = 0;
            inline for (P, 0..) |pt, i| {
                switch (pt.?) {
                    u32 => {
                        vals[i] = @truncate(args[slot]);
                        slot += 1;
                    },
                    f64 => {
                        vals[i] = @bitCast(args[slot]);
                        slot += 1;
                    },
                    OutU32, OutF64 => {
                        const off: u32 = @truncate(args[slot]);
                        slot += 1;
                        const size = if (pt.? == OutU32) 4 else 8;
                        const p = native(mi, off, size) orelse return bad(args);
                        vals[i] = .{ .p = @ptrCast(p) };
                    },
                    F64s, U32s, Buf => {
                        const off: u32 = @truncate(args[slot]);
                        const n: u32 = @truncate(args[slot + 1]);
                        slot += 2;
                        const each: u64 = if (pt.? == F64s) 8 else if (pt.? == U32s) 4 else 1;
                        const size = each * n;
                        if (size > std.math.maxInt(u32)) return bad(args);
                        const p = native(mi, off, @intCast(size)) orelse return bad(args);
                        vals[i] = .{ .s = @ptrCast(p[0..@intCast(size)]) };
                    },
                    else => @compileError("host function parameter type"),
                }
            }
            const r = @call(.auto, f, vals);
            switch (R) {
                Status => args[0] = @as(u32, @bitCast(@backingInt(r))),
                i32 => args[0] = @as(u32, @bitCast(r)),
                void => {},
                else => @compileError("host function result type"),
            }
        }

        fn native(mi: c.wasm_module_inst_t, off: u32, size: u32) ?[*]u8 {
            if (!c.wasm_runtime_validate_app_addr(mi, off, size)) return null;
            return @ptrCast(c.wasm_runtime_addr_app_to_native(mi, off) orelse return null);
        }

        fn bad(args: [*]u64) void {
            if (R == Status) args[0] = @backingInt(Status.bad_pointer);
        }
    };
    return @ptrCast(&T.call);
}

pub const NativeSymbol = c.NativeSymbol;
pub fn sym(comptime name: [:0]const u8, comptime f: anytype, comptime sig: [:0]const u8) c.NativeSymbol {
    return .{ .symbol = name.ptr, .func_ptr = @constCast(rawThunk(f)), .signature = sig.ptr, .attachment = null };
}

var natives = [_]c.NativeSymbol{
    sym("round_rect", hRoundRect, "(FFFFFi)i"),
    sym("path_new", hPathNew, "(i)i"),
    sym("path_move", hPathMove, "(iFF)i"),
    sym("path_line", hPathLine, "(iFF)i"),
    sym("path_arc_centre", hPathArcCentre, "(iFFFFi)i"),
    sym("path_arc_through", hPathArcThrough, "(iFFFF)i"),
    sym("path_tangent_arc", hPathTangentArc, "(iFF)i"),
    sym("path_cubic", hPathCubic, "(iFFFFFF)i"),
    sym("path_close", hPathClose, "(i)i"),
    sym("path_wire", hPathWire, "(ii)i"),
    sym("polygon", hPolygon, "(iii)i"),
    sym("face", hFace, "(ii)i"),
    sym("sweep", hSweep, "(iii)i"),
    sym("extrude", hExtrude, "(iFFi)i"),
    sym("fuse", hFuse, "(iii)i"),
    sym("cut", hCut, "(iii)i"),
    sym("common", hCommon, "(iii)i"),
    sym("translate", hTranslate, "(iFFFi)i"),
    sym("fillet_in", hFilletIn, "(iFFFFFFFi)i"),
    sym("chamfer_in", hChamferIn, "(iFFFFFFFi)i"),
    sym("fillet_along", hFilletAlong, "(iFFFFi)i"),
    sym("chamfer_along", hChamferAlong, "(iFFFFi)i"),
    sym("round_at", hRoundAt, "(iFFii)i"),
    sym("faces_boolean", hFacesBoolean, "(iiii)i"),
    sym("section", hSection, "(iiii)i"),
    sym("faces_count", hFacesCount, "(ii)i"),
    sym("area", hArea, "(ii)i"),
    sym("cut_faces", hCutFaces, "(iiiiFFi)i"),
    sym("hole", hHole, "(iiiiiiii)i"),
    sym("rod", hRod, "(iiFFi)i"),
    sym("turn", hTurn, "(iiiFi)i"),
    sym("volume", hVolume, "(ii)i"),
    sym("release", hRelease, "(i)i"),
    sym("result", hResult, "(i)i"),
    sym("error", hError, "(ii)i"),
    sym("log", hLog, "(ii)"),
};

/// Registers import module "zparades" with WAMR (once, after it starts).
pub fn register() bool {
    return registerAs("zparades");
}

/// The same functions as another import module, for a program whose modules
/// know them by that name.
pub fn registerAs(module: [:0]const u8) bool {
    return c.wasm_runtime_register_natives_raw(module.ptr, &natives, natives.len);
}

/// More functions, of `sym`, beside them.
pub fn registerThese(module: [:0]const u8, more: []NativeSymbol) bool {
    return c.wasm_runtime_register_natives_raw(module.ptr, more.ptr, @intCast(more.len));
}

//! Remote calls into the library (the owner, 2026-12-10): Zig calls the
//! functions behind operations directly (`block.ops`, unchecked); MCP clients
//! and extensions call them through wrappers, which this file generates at
//! compile time from `block.api`, so a wrapper cannot drift from its
//! function. Values stay on the host in a handle table (index plus
//! generation, so a released or stale handle is refused); a caller passes
//! handles, numbers and words, and gets a handle back.
//!
//! Domains are checked here and only here: every remote interface uses the
//! same domains (`block.Domain`), declares which it exposes at all
//! (`Interface`), and each client session is granted some of those.
//!
//!     const wasm: Interface = .{ .name = "wasm", .exposes = .initMany(&.{ .geometry_2d, .solids }) };
//!     var s: Session = .init(gpa, wasm, .initOne(.geometry_2d), .{});
//!     const w = try s.putWire(outline);
//!     const f = try s.call("face", &.{ .{ .handle = w }, .{ .handles = &.{} } });

const std = @import("std");
const root = @import("root.zig");
const block = @import("block.zig");

const Allocator = std.mem.Allocator;
const Wire = root.Wire;
const Face = root.Face;
const Solid = block.Solid;
const Solids = block.Solids;
const Domain = block.Domain;
pub const Domains = std.EnumSet(Domain);

/// A remote interface: its name and the domains it offers at all.
pub const Interface = struct {
    name: []const u8,
    exposes: Domains,
};

/// A value on the host, by handle: index in the low 32 bits, generation in
/// the high.
pub const Handle = u64;

/// One argument of a remote call.
pub const Arg = union(enum) {
    handle: Handle,
    handles: []const Handle,
    num: f64,
    /// An enum's value by name (`"cut"` for a boolean's operation).
    word: []const u8,
};

pub const Error = Allocator.Error || error{
    /// No function of that name is offered.
    UnknownFunction,
    /// The interface does not expose the function's domain.
    NotExposed,
    /// The client was not granted the function's domain.
    NotGranted,
    /// Wrong number or kind of arguments.
    BadArgs,
    /// A handle released, never made, or of the wrong kind.
    BadHandle,
    /// A solid function with no 3D engine.
    NoSolids,
    /// The function itself failed: `Session.why` says how.
    Failed,
};

const Value = union(enum) {
    wire: Wire,
    faces: []const Face,
    solid: Solid,
};

const Slot = struct { gen: u32 = 0, value: ?Value = null };

pub const Session = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    interface: Interface,
    granted: Domains,
    ctx: block.Context,
    slots: std.ArrayList(Slot) = .empty,
    free: std.ArrayList(u32) = .empty,
    /// The last failure's error, for `Failed`.
    why: ?anyerror = null,

    /// A client's session on `interface`, granted `granted` (only what the
    /// interface exposes counts).
    pub fn init(gpa: Allocator, interface: Interface, granted: Domains, ctx: block.Context) Session {
        return .{ .gpa = gpa, .arena = .init(gpa), .interface = interface, .granted = granted.intersectWith(interface.exposes), .ctx = ctx };
    }

    pub fn deinit(s: *Session) void {
        for (s.slots.items) |sl| if (sl.value) |v| s.drop(v);
        s.slots.deinit(s.gpa);
        s.free.deinit(s.gpa);
        s.arena.deinit();
    }

    fn drop(s: *Session, v: Value) void {
        switch (v) {
            .solid => |x| if (s.ctx.solids) |e| e.release(e.ctx, x),
            else => {},
        }
    }

    fn put(s: *Session, v: Value) Allocator.Error!Handle {
        const i: u32 = if (s.free.pop()) |i| i else blk: {
            try s.slots.append(s.gpa, .{});
            break :blk @intCast(s.slots.items.len - 1);
        };
        const sl = &s.slots.items[i];
        sl.gen +%= 1;
        sl.value = v;
        return (@as(u64, sl.gen) << 32) | i;
    }

    fn lookup(s: *const Session, h: Handle) Error!Value {
        const i: u32 = @truncate(h);
        const gen: u32 = @intCast(h >> 32);
        if (i >= s.slots.items.len) return error.BadHandle;
        const sl = s.slots.items[i];
        if (sl.gen != gen) return error.BadHandle;
        return sl.value orelse error.BadHandle;
    }

    /// Brings a wire in from the caller (copied).
    pub fn putWire(s: *Session, w: Wire) Allocator.Error!Handle {
        const a = s.arena.allocator();
        const segs = try a.dupe(root.Segment, w.segments);
        const names = if (w.names) |n| try a.dupe(root.Name, n) else null;
        return s.put(.{ .wire = .{ .segments = segs, .names = names } });
    }

    /// Releases a handle (a solid's kernel object with it).
    pub fn release(s: *Session, h: Handle) Error!void {
        const v = try s.lookup(h);
        s.drop(v);
        const i: u32 = @truncate(h);
        s.slots.items[i].value = null;
        try s.free.append(s.gpa, i);
    }

    /// The faces behind a handle (for reading results back).
    pub fn faces(s: *const Session, h: Handle) Error![]const Face {
        return switch (try s.lookup(h)) {
            .faces => |f| f,
            else => error.BadHandle,
        };
    }

    pub fn solid(s: *const Session, h: Handle) Error!Solid {
        return switch (try s.lookup(h)) {
            .solid => |x| x,
            else => error.BadHandle,
        };
    }

    /// Calls the function `name` offered in `block.api` with `args`,
    /// checking its domain first; its result becomes a new handle.
    pub fn call(s: *Session, name: []const u8, args: []const Arg) Error!Handle {
        inline for (block.api) |e| {
            if (std.mem.eql(u8, e.name, name)) {
                if (!s.interface.exposes.contains(e.domain)) return error.NotExposed;
                if (!s.granted.contains(e.domain)) return error.NotGranted;
                return s.invoke(e.func.f, args);
            }
        }
        return error.UnknownFunction;
    }

    /// The generated wrapper: each parameter filled from the session (an
    /// allocator, the backend, the 3D engine) or from the next argument by
    /// its type; the result stored as a handle.
    fn invoke(s: *Session, comptime f: anytype, args: []const Arg) Error!Handle {
        const F = @TypeOf(f);
        const params = @typeInfo(F).@"fn".param_types;
        var tuple: std.meta.ArgsTuple(F) = undefined;
        var next: usize = 0;
        inline for (params, 0..) |p, i| {
            const T = p.?;
            tuple[i] = switch (T) {
                Allocator => s.arena.allocator(),
                root.Backend => s.ctx.backend,
                Solids => s.ctx.solids orelse return error.NoSolids,
                else => blk: {
                    if (next >= args.len) return error.BadArgs;
                    defer next += 1;
                    break :blk try s.from(T, args[next]);
                },
            };
        }
        if (next != args.len) return error.BadArgs;
        const out = @call(.auto, f, tuple) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            s.why = err;
            return error.Failed;
        };
        return s.put(switch (@TypeOf(out)) {
            Wire => .{ .wire = out },
            []const Face => .{ .faces = out },
            Solid => .{ .solid = out },
            else => @compileError("no handle for " ++ @typeName(@TypeOf(out))),
        });
    }

    fn from(s: *Session, comptime T: type, arg: Arg) Error!T {
        switch (T) {
            f64 => return switch (arg) {
                .num => |n| n,
                else => error.BadArgs,
            },
            Wire, []const Face, Solid => {
                const h = switch (arg) {
                    .handle => |h| h,
                    else => return error.BadArgs,
                };
                const v = try s.lookup(h);
                return switch (T) {
                    Wire => if (v == .wire) v.wire else error.BadHandle,
                    []const Face => if (v == .faces) v.faces else error.BadHandle,
                    Solid => if (v == .solid) v.solid else error.BadHandle,
                    else => unreachable,
                };
            },
            []const Wire => {
                const hs = switch (arg) {
                    .handles => |hs| hs,
                    else => return error.BadArgs,
                };
                const ws = try s.arena.allocator().alloc(Wire, hs.len);
                for (hs, ws) |h, *w| w.* = switch (try s.lookup(h)) {
                    .wire => |x| x,
                    else => return error.BadHandle,
                };
                return ws;
            },
            else => switch (@typeInfo(T)) {
                .@"enum" => return switch (arg) {
                    .word => |w| std.meta.stringToEnum(T, w) orelse error.BadArgs,
                    else => error.BadArgs,
                },
                else => @compileError("no remote argument for " ++ @typeName(T)),
            },
        }
    }
};

const testing = std.testing;

test "rpc: a face and a cut by name through handles, as the native calls give" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const iface: Interface = .{ .name = "test", .exposes = .initMany(&.{ .geometry_2d, .solids }) };
    var s: Session = .init(testing.allocator, iface, .initOne(.geometry_2d), .{});
    defer s.deinit();
    const big = try s.putWire(try root.roundRect(a, 0, 0, 10, 10, 0, 100));
    const small = try s.putWire(try root.roundRect(a, 0, 0, 4, 4, 0, 200));
    const fb = try s.call("face", &.{ .{ .handle = big }, .{ .handles = &.{} } });
    const fs = try s.call("face", &.{ .{ .handle = small }, .{ .handles = &.{} } });
    const cut = try s.call("boolean", &.{ .{ .word = "cut" }, .{ .handle = fb }, .{ .handle = fs } });
    var area: f64 = 0;
    for (try s.faces(cut)) |f| area += f.area();
    try testing.expectApproxEqAbs(84, area, 1e-9);
}

test "rpc: domains not granted or not exposed are refused; stale handles too" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const only2d: Interface = .{ .name = "mcp", .exposes = .initOne(.geometry_2d) };
    // Granted solids, but the interface does not expose them: not counted.
    var s: Session = .init(testing.allocator, only2d, .full, .{});
    defer s.deinit();
    const w = try s.putWire(try root.roundRect(a, 0, 0, 10, 10, 0, 100));
    const f = try s.call("face", &.{ .{ .handle = w }, .{ .handles = &.{} } });
    try testing.expectError(error.NotExposed, s.call("extrude", &.{ .{ .handle = f }, .{ .num = 0 }, .{ .num = 1 } }));

    const both: Interface = .{ .name = "wasm", .exposes = .full };
    var t: Session = .init(testing.allocator, both, .initOne(.geometry_2d), .{});
    defer t.deinit();
    const w2 = try t.putWire(try root.roundRect(a, 0, 0, 10, 10, 0, 100));
    const f2 = try t.call("face", &.{ .{ .handle = w2 }, .{ .handles = &.{} } });
    try testing.expectError(error.NotGranted, t.call("extrude", &.{ .{ .handle = f2 }, .{ .num = 0 }, .{ .num = 1 } }));
    try testing.expectError(error.UnknownFunction, t.call("format_disk", &.{}));
    try testing.expectError(error.BadArgs, t.call("face", &.{.{ .num = 1 }}));
    try t.release(w2);
    try testing.expectError(error.BadHandle, t.call("face", &.{ .{ .handle = w2 }, .{ .handles = &.{} } }));
    // An open wire: the function fails, and says why.
    const open = try t.putWire(.{ .segments = &.{.{ .line = .{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 } } }} });
    try testing.expectError(error.Failed, t.call("face", &.{ .{ .handle = open }, .{ .handles = &.{} } }));
    try testing.expectEqual(error.NotClosed, t.why.?);
}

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
//!     const f = try s.call("geom.face", &.{ .{ .handle = w }, .{ .handles = &.{} } });

const std = @import("std");
const root = @import("root.zig");
const block = @import("block.zig");
const units = @import("units.zig");
const builder = @import("builder.zig");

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
    /// Several numbers (a polygon's points, a plane's nine).
    nums: []const f64,
    /// An enum's value by name (`"cut"` for a boolean's operation), or a
    /// number with its unit (`"3 mm"`, `"0.125in"`, `"90°"`: any unit STEP
    /// carries; a bare number is in base units, mm or degrees).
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
    /// A handle released or never made.
    BadHandle,
    /// A handle to a value of another kind (a wire where faces were wanted).
    WrongKind,
    /// A solid function with no 3D engine.
    NoSolids,
    /// The function itself failed: `Session.why` says how.
    Failed,
};

const Value = union(enum) {
    wire: Wire,
    faces: []const Face,
    solid: Solid,
    /// A path being drawn (the builder's), changed by the path_ calls.
    path: *builder.Builder,
};

/// What a call gives back: a new handle, a number, or nothing (a call that
/// changes the value a handle holds, as a path's steps do).
pub const Result = union(enum) {
    handle: Handle,
    num: f64,
    none,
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
    /// The last key given (`block.Key`).
    keys: u64 = 0,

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
            .path => |b| b.deinit(),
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
        // Never a generation whose low 16 bits are 0, so no 32-bit handle
        // (`narrow`) is ever 0.
        if (sl.gen & 0xffff == 0) sl.gen +%= 1;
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
            else => error.WrongKind,
        };
    }

    /// Takes a solid out of the table, no longer the client's (its handle
    /// goes stale; the caller now owns the solid).
    pub fn takeSolid(s: *Session, h: Handle) Error!Solid {
        const x = try s.solid(h);
        const i: u32 = @truncate(h);
        s.slots.items[i].value = null;
        try s.free.append(s.gpa, i);
        return x;
    }

    /// How many values the client holds.
    pub fn live(s: *const Session) usize {
        var n: usize = 0;
        for (s.slots.items) |sl| n += @intFromBool(sl.value != null);
        return n;
    }

    /// A handle in 32 bits, for clients with 32-bit handles (Wasm): the
    /// index in the low 16 bits, the generation's low 16 in the high; null
    /// past 65536 slots.
    pub fn narrow(h: Handle) ?u32 {
        const i: u32 = @truncate(h);
        if (i >= 1 << 16) return null;
        return i | (@as(u32, @truncate(h >> 32)) << 16);
    }

    /// The handle a 32-bit one stands for (one that matches no live value's
    /// generation is refused when used).
    pub fn widen(s: *const Session, h: u32) Handle {
        const i = h & 0xffff;
        const g: u32 = h >> 16;
        const full: u32 = if (i < s.slots.items.len) s.slots.items[i].gen else 0;
        // A generation whose low 16 bits differ never matches.
        const gen = if (full & 0xffff == g) full else full +% 1;
        return (@as(u64, gen) << 32) | i;
    }

    /// Why the last call failed, as text: its error, and the engine's own
    /// words when a 3D call failed.
    pub fn message(s: *const Session, buf: []u8) []const u8 {
        const e = s.why orelse return "";
        const extra = if (s.ctx.solids) |x| x.why(x.ctx) else "";
        if (e == error.Failed and extra.len > 0) return extra;
        return (if (extra.len > 0)
            std.fmt.bufPrint(buf, "{s} ({s})", .{ @errorName(e), extra })
        else
            std.fmt.bufPrint(buf, "{s}", .{@errorName(e)})) catch @errorName(e);
    }

    /// Calls the function `name` offered in `block.api` with `args`,
    /// checking its domain first; its result becomes a new handle.
    pub fn call(s: *Session, name: []const u8, args: []const Arg) Error!Handle {
        return switch (try s.callAny(name, args)) {
            .handle => |h| h,
            else => error.BadArgs,
        };
    }

    /// `call` for any function: its result a handle, a number or nothing.
    pub fn callAny(s: *Session, name: []const u8, args: []const Arg) Error!Result {
        inline for (block.api) |e| {
            if (std.mem.eql(u8, e.name, name)) {
                if (!s.interface.exposes.contains(e.domain)) return error.NotExposed;
                if (!s.granted.contains(e.domain)) return error.NotGranted;
                return s.invoke(e, args);
            }
        }
        return error.UnknownFunction;
    }

    /// Calls `name` with arguments by name, as a JSON object (an MCP
    /// `tools/call`'s `arguments`): handles as their text (`handleText`),
    /// lists of them as arrays, numbers as numbers or strings with a unit,
    /// enum values as strings.
    pub fn callJson(s: *Session, name: []const u8, args: std.json.Value) Error!Result {
        const obj = switch (args) {
            .object => |o| o,
            else => return error.BadArgs,
        };
        inline for (block.api) |e| {
            if (std.mem.eql(u8, e.name, name)) {
                var list: [e.params.len]Arg = undefined;
                inline for (e.params, 0..) |p, i| {
                    const v = obj.get(p.name) orelse return error.BadArgs;
                    list[i] = try s.argOfJson(v);
                }
                if (obj.count() != e.params.len) return error.BadArgs;
                return s.callAny(name, &list);
            }
        }
        return error.UnknownFunction;
    }

    fn argOfJson(s: *Session, v: std.json.Value) Error!Arg {
        return switch (v) {
            .integer => |n| .{ .num = @floatFromInt(n) },
            .float => |x| .{ .num = x },
            .bool => |x| .{ .num = @floatFromInt(@intFromBool(x)) },
            .string => |t| if (parseHandle(t)) |h| .{ .handle = h } else .{ .word = t },
            .array => |arr| if (arr.items.len > 0 and arr.items[0] != .string) blk: {
                const ns = try s.arena.allocator().alloc(f64, arr.items.len);
                for (arr.items, ns) |item, *n| n.* = switch (item) {
                    .integer => |k| @floatFromInt(k),
                    .float => |x| x,
                    else => return error.BadArgs,
                };
                break :blk .{ .nums = ns };
            } else blk: {
                const hs = try s.arena.allocator().alloc(Handle, arr.items.len);
                for (arr.items, hs) |item, *h| h.* = switch (item) {
                    .string => |t| parseHandle(t) orelse return error.BadArgs,
                    else => return error.BadArgs,
                };
                break :blk .{ .handles = hs };
            },
            else => error.BadArgs,
        };
    }

    /// The generated wrapper: each parameter filled from the session (an
    /// allocator, the backend, the 3D engine) or from the next argument by
    /// its type; the result stored as a handle.
    fn invoke(s: *Session, comptime e: block.Binding, args: []const Arg) Error!Result {
        const f = e.func.f_;
        const F = @TypeOf(f);
        const params = @typeInfo(F).@"fn".param_types;
        var tuple: std.meta.ArgsTuple(F) = undefined;
        if (args.len != e.params.len) return error.BadArgs;
        comptime var next: usize = 0;
        inline for (params, 0..) |p, i| {
            const T = p.?;
            if (comptime block.hostFilled(T)) {
                tuple[i] = switch (T) {
                    Allocator => s.arena.allocator(),
                    root.Backend => s.ctx.backend,
                    Solids => s.ctx.solids orelse return error.NoSolids,
                    block.Key => blk: {
                        s.keys += 1;
                        break :blk .{ .n = s.keys };
                    },
                    else => unreachable,
                };
            } else {
                tuple[i] = try s.from(T, e.params[next].dimension, args[next]);
                next += 1;
            }
        }
        const R = @typeInfo(F).@"fn".return_type.?;
        const out = if (@typeInfo(R) == .error_union) @call(.auto, f, tuple) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            s.why = err;
            return error.Failed;
        } else @call(.auto, f, tuple);
        return switch (@TypeOf(out)) {
            void => .none,
            f64 => .{ .num = out },
            else => .{ .handle = try s.put(switch (@TypeOf(out)) {
                Wire => .{ .wire = out },
                []const Face => .{ .faces = out },
                Solid => .{ .solid = out },
                *builder.Builder => .{ .path = out },
                else => @compileError("no handle for " ++ @typeName(@TypeOf(out))),
            }) },
        };
    }

    fn from(s: *Session, comptime T: type, comptime dim: ?units.Dimension, arg: Arg) Error!T {
        switch (T) {
            f64 => return switch (arg) {
                .num => |n| n,
                .word => |w| blk: {
                    const d = dim orelse return error.BadArgs;
                    const base: units.Unit = if (d == .length) .mm else .deg;
                    const q = units.Quantity.parse(w, base) orelse return error.BadArgs;
                    if (q.needsReference() or q.unit == .u) return error.BadArgs;
                    break :blk q.resolve(null) orelse error.BadArgs;
                },
                else => error.BadArgs,
            },
            Wire, []const Face, Solid, *builder.Builder => {
                const h = switch (arg) {
                    .handle => |h| h,
                    else => return error.BadArgs,
                };
                const v = try s.lookup(h);
                return switch (T) {
                    Wire => if (v == .wire) v.wire else error.WrongKind,
                    []const Face => if (v == .faces) v.faces else error.WrongKind,
                    Solid => if (v == .solid) v.solid else error.WrongKind,
                    *builder.Builder => if (v == .path) v.path else error.WrongKind,
                    else => unreachable,
                };
            },
            []const block.FaceRef => {
                const w = switch (arg) {
                    .word => |w| w,
                    else => return error.BadArgs,
                };
                var list: std.ArrayList(block.FaceRef) = .empty;
                var it = std.mem.splitScalar(u8, w, ',');
                while (it.next()) |t| try list.append(s.arena.allocator(), block.FaceRef.parse(std.mem.trim(u8, t, " ")) orelse return error.BadArgs);
                return list.items;
            },
            []const u8 => return switch (arg) {
                .word => |w| w,
                else => error.BadArgs,
            },
            []const f64 => return switch (arg) {
                .nums => |ns| ns,
                else => error.BadArgs,
            },
            block.Plane => {
                const ns = switch (arg) {
                    .nums => |ns| ns,
                    else => return error.BadArgs,
                };
                if (ns.len != 9) return error.BadArgs;
                return .{ .o = ns[0..3].*, .x = ns[3..6].*, .n = ns[6..9].* };
            },
            []const Solid => {
                const hs = switch (arg) {
                    .handles => |hs| hs,
                    else => return error.BadArgs,
                };
                const xs = try s.arena.allocator().alloc(Solid, hs.len);
                for (hs, xs) |h, *x| x.* = switch (try s.lookup(h)) {
                    .solid => |v| v,
                    else => return error.WrongKind,
                };
                return xs;
            },
            bool => return switch (arg) {
                .num => |n| n != 0,
                .word => |w| if (std.mem.eql(u8, w, "true")) true else if (std.mem.eql(u8, w, "false")) false else error.BadArgs,
                else => error.BadArgs,
            },
            []const Wire => {
                const hs = switch (arg) {
                    .handles => |hs| hs,
                    else => return error.BadArgs,
                };
                const ws = try s.arena.allocator().alloc(Wire, hs.len);
                for (hs, ws) |h, *w| w.* = switch (try s.lookup(h)) {
                    .wire => |x| x,
                    else => return error.WrongKind,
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

/// A handle as text for remote callers that speak JSON ("h" then 16 hex
/// digits). Not yet opaque or tied to a grant: MCP's own handles get
/// those (blueprint, "Remote calls").
pub fn handleText(buf: *[17]u8, h: Handle) []const u8 {
    return std.fmt.bufPrint(buf, "h{x:0>16}", .{h}) catch unreachable;
}

fn parseHandle(t: []const u8) ?Handle {
    if (t.len != 17 or t[0] != 'h') return null;
    return std.fmt.parseInt(u64, t[1..], 16) catch null;
}

/// The MCP tool definitions (`tools/list`'s `tools`) of what `session` may
/// call: each binding whose domain is exposed and granted, in the order of
/// `block.api`, its input schema from its parameters' types and names.
pub fn writeTools(session: *const Session, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.writeByte('[');
    var first = true;
    inline for (block.api) |e| {
        if (session.interface.exposes.contains(e.domain) and session.granted.contains(e.domain)) {
            if (!first) try w.writeByte(',');
            first = false;
            try writeTool(e, w);
        }
    }
    try w.writeByte(']');
}

fn writeTool(comptime e: block.Binding, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.writeAll("{\"name\":");
    try std.json.Stringify.encodeJsonString(e.name, .{}, w);
    try w.writeAll(",\"title\":");
    try std.json.Stringify.encodeJsonString(e.title, .{}, w);
    try w.writeAll(",\"description\":");
    try std.json.Stringify.encodeJsonString(e.description, .{}, w);
    try w.writeAll(",\"inputSchema\":{\"type\":\"object\",\"properties\":{");
    const types = @typeInfo(@TypeOf(e.func.f_)).@"fn".param_types;
    comptime var next = 0;
    inline for (types) |t| {
        if (comptime block.hostFilled(t.?)) continue;
        const p = e.params[next];
        if (next > 0) try w.writeByte(',');
        next += 1;
        try std.json.Stringify.encodeJsonString(p.name, .{}, w);
        try w.writeAll(":{");
        try writeSchema(t.?, p.dimension, w);
        try w.writeAll(",\"description\":");
        try std.json.Stringify.encodeJsonString(p.description, .{}, w);
        try w.writeByte('}');
    }
    try w.writeAll("},\"required\":[");
    inline for (e.params, 0..) |p, i| {
        if (i > 0) try w.writeByte(',');
        try std.json.Stringify.encodeJsonString(p.name, .{}, w);
    }
    try w.writeAll("],\"additionalProperties\":false}}");
}

fn writeSchema(comptime T: type, comptime dim: ?units.Dimension, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const handle = "\"type\":\"string\",\"pattern\":\"^h[0-9a-f]{16}$\"";
    switch (T) {
        Wire, []const Face, Solid, *builder.Builder => try w.writeAll(handle),
        []const f64 => try w.writeAll("\"type\":\"array\",\"items\":{\"type\":\"number\"}"),
        block.Plane => try w.writeAll("\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":9,\"maxItems\":9"),
        []const Wire, []const Solid => try w.writeAll("\"type\":\"array\",\"items\":{" ++ handle ++ "}"),
        bool => try w.writeAll("\"type\":\"boolean\""),
        []const u8 => try w.writeAll("\"type\":\"string\""),
        []const block.FaceRef => try w.writeAll("\"type\":\"string\",\"pattern\":\"^[0-9]+:(top|bottom|side:[0-9]+|face:[0-9]+)(, *[0-9]+:(top|bottom|side:[0-9]+|face:[0-9]+))*$\""),
        f64 => try w.writeAll(if (dim == null)
            "\"type\":\"number\""
        else if (dim.? == .length)
            "\"type\":[\"number\",\"string\"],\"$comment\":\"mm, or a number with any length unit a STEP file may carry (m, cm, mm, µm, in, ft, mil, …)\""
        else
            "\"type\":[\"number\",\"string\"],\"$comment\":\"degrees, or a number with rad, mrad, µrad or °\""),
        else => switch (@typeInfo(T)) {
            .@"enum" => {
                try w.writeAll("\"type\":\"string\",\"enum\":[");
                inline for (comptime std.meta.fieldNames(T), 0..) |nm, i| {
                    if (i > 0) try w.writeByte(',');
                    try w.writeAll("\"" ++ nm ++ "\"");
                }
                try w.writeByte(']');
            },
            else => @compileError("no schema for " ++ @typeName(T)),
        },
    }
}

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
    const fb = try s.call("geom.face", &.{ .{ .handle = big }, .{ .handles = &.{} } });
    const fs = try s.call("geom.face", &.{ .{ .handle = small }, .{ .handles = &.{} } });
    const cut = try s.call("geom.boolean", &.{ .{ .word = "cut" }, .{ .handle = fb }, .{ .handle = fs } });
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
    const f = try s.call("geom.face", &.{ .{ .handle = w }, .{ .handles = &.{} } });
    try testing.expectError(error.NotExposed, s.call("solids.extrude", &.{ .{ .handle = f }, .{ .num = 0 }, .{ .num = 1 } }));

    const both: Interface = .{ .name = "wasm", .exposes = .full };
    var t: Session = .init(testing.allocator, both, .initOne(.geometry_2d), .{});
    defer t.deinit();
    const w2 = try t.putWire(try root.roundRect(a, 0, 0, 10, 10, 0, 100));
    const f2 = try t.call("geom.face", &.{ .{ .handle = w2 }, .{ .handles = &.{} } });
    try testing.expectError(error.NotGranted, t.call("solids.extrude", &.{ .{ .handle = f2 }, .{ .num = 0 }, .{ .num = 1 } }));
    try testing.expectError(error.UnknownFunction, t.call("format_disk", &.{}));
    try testing.expectError(error.BadArgs, t.call("geom.face", &.{.{ .num = 1 }}));
    try t.release(w2);
    try testing.expectError(error.BadHandle, t.call("geom.face", &.{ .{ .handle = w2 }, .{ .handles = &.{} } }));
    // An open wire: the function fails, and says why.
    const open = try t.putWire(.{ .segments = &.{.{ .line = .{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 } } }} });
    try testing.expectError(error.Failed, t.call("geom.face", &.{ .{ .handle = open }, .{ .handles = &.{} } }));
    try testing.expectEqual(error.NotClosed, t.why.?);
}

test "rpc: arguments by name as JSON, lengths with units; tool definitions for what is granted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Session = .init(testing.allocator, .{ .name = "mcp", .exposes = .full }, .initOne(.geometry_2d), .{});
    defer s.deinit();
    const big = try s.putWire(try root.roundRect(a, 0, 0, 10, 10, 0, 100));
    var hb: [17]u8 = undefined;
    const text = try std.fmt.allocPrint(a, "{{\"outer\":\"{s}\",\"holes\":[]}}", .{handleText(&hb, big)});
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    const f = (try s.callJson("geom.face", parsed)).handle;
    try testing.expectApproxEqAbs(100, (try s.faces(f))[0].area(), 1e-9);

    // Tools: only geometry_2d's, with their schemas.
    var out: std.Io.Writer.Allocating = .init(a);
    try writeTools(&s, &out.writer);
    const tools = try std.json.parseFromSliceLeaky(std.json.Value, a, out.written(), .{});
    try testing.expectEqual(15, tools.array.items.len);
    try testing.expectEqualStrings("geom.boolean", tools.array.items[1].object.get("name").?.string);
    const op = tools.array.items[1].object.get("inputSchema").?.object.get("properties").?.object.get("op").?;
    try testing.expectEqual(3, op.object.get("enum").?.array.items.len);

    // A length in inches through a solid session's wrapper: units read.
    var t: Session = .init(testing.allocator, .{ .name = "x", .exposes = .full }, .full, .{});
    defer t.deinit();
    try testing.expectError(error.NoSolids, t.call("solids.extrude", &.{ .{ .handle = 0 }, .{ .num = 0 }, .{ .word = "1in" } }));
}

test "rpc: a path drawn step by step, its wire a face; a polygon; numbers back; 32-bit handles" {
    var s: Session = .init(testing.allocator, .{ .name = "t", .exposes = .full }, .initOne(.geometry_2d), .{});
    defer s.deinit();
    const p = try s.call("geom.path_new", &.{});
    for ([_]struct { []const u8, []const Arg }{
        .{ "geom.path_move", &.{ .{ .handle = p }, .{ .num = 0 }, .{ .num = 0 } } },
        .{ "geom.path_line", &.{ .{ .handle = p }, .{ .num = 10 }, .{ .num = 0 } } },
        .{ "geom.path_line", &.{ .{ .handle = p }, .{ .num = 10 }, .{ .num = 10 } } },
        .{ "geom.path_arc_centre", &.{ .{ .handle = p }, .{ .num = 5 }, .{ .num = 10 }, .{ .num = 0 }, .{ .num = 10 }, .{ .word = "ccw" } } },
        .{ "geom.path_close", &.{.{ .handle = p }} },
    }) |c| try testing.expectEqual(Result.none, try s.callAny(c[0], c[1]));
    const w = try s.call("geom.path_wire", &.{.{ .handle = p }});
    const f = try s.call("geom.face", &.{ .{ .handle = w }, .{ .handles = &.{} } });
    const area = try s.callAny("geom.area", &.{.{ .handle = f }});
    try testing.expectApproxEqAbs(100 + 12.5 * std.math.pi, area.num, 1e-9);
    try testing.expectError(error.WrongKind, s.callAny("geom.area", &.{.{ .handle = p }}));

    const tri = try s.call("geom.polygon", &.{.{ .nums = &.{ 0, 0, 4, 0, 4, 3 } }});
    try testing.expectApproxEqAbs(6, (try s.callAny("geom.area", &.{.{ .handle = tri }})).num, 1e-12);
    try testing.expectEqual(1, (try s.callAny("geom.faces_count", &.{.{ .handle = tri }})).num);
    try testing.expectError(error.NotGranted, s.callAny("solids.volume", &.{.{ .handle = tri }}));

    const n = Session.narrow(tri).?;
    try testing.expectEqual(tri, s.widen(n));
    try s.release(tri);
    try testing.expectError(error.BadHandle, s.callAny("geom.area", &.{.{ .handle = s.widen(n) }}));
    try testing.expectEqual(3, s.live());
}

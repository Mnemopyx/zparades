//! Parts that follow their parameters: a script's class that extends `Part`
//! (`zparades.ts`), made, its `$prop` fields set by name ("outline.width"),
//! and the solids that are made of them. A change that cannot be made keeps
//! the new values and flags the solids it reaches, which stay as they last
//! were (Mnemopyx, 2026-12-25: keep and flag).

const std = @import("std");
const Allocator = std.mem.Allocator;
const castle = @import("castle");
const castle_wamr = @import("castle_wamr");
const gom4z = castle_wamr.gom.gom4z;
const host = @import("zparades_script");
const occt = @import("zparades_occt");
const sketches = @import("sketches.zig");
const Running = castle_wamr.Running;
const Gom = castle_wamr.gom.Gom;
const Writer = std.Io.Writer;

const part_class = "~lib/zparades/Part";
const solid_class = "~lib/zparades/Solid";
const sketch_class = "~lib/zparades/Sketch";

/// The classes of a program that can be made as a part; the caller's.
pub fn classes(a: Allocator, of: castle.Description) Allocator.Error![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    errdefer out.deinit(a);
    for (of.classes, 0..) |k, i| if (k.made and extends(of, @intCast(i), part_class)) try out.append(a, @intCast(i));
    return out.toOwnedSlice(a);
}

fn extends(of: castle.Description, class: u32, name: []const u8) bool {
    var i: ?u32 = class;
    while (i) |k| : (i = of.classes[k].parent) if (std.mem.eql(u8, of.classes[k].full_name, name)) return true;
    return false;
}

/// One of a part's solids.
pub const Shape = struct {
    /// The field it is.
    name: []const u8,
    /// As it last could be made; null: it never could. Good until the next
    /// `update`, `end`.
    solid: ?*const occt.Shape = null,
    /// It is not what the parameters now say, and this is why.
    why: ?[]const u8 = null,
};

/// A running script and the part it makes. It must not move.
pub const Part = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    r: *Running,
    host: *host.Host,
    sketches: sketches.Sketches,
    of: castle.Description,
    object: gom4z.Obj,
    shapes: []Shape,
    /// What the program writes while it is asked for something.
    said: Writer.Allocating,

    /// Runs what Castle made of a script, and makes class `class` of it; its
    /// functions are registered, and `h` is `host.current`. Null: it could
    /// not be, and why is told.
    pub fn start(p: *Part, gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, class: u32, h: *host.Host, out: *Writer) !bool {
        p.* = .{ .gpa = gpa, .arena = .init(gpa), .r = undefined, .host = h, .sketches = .init(gpa), .of = of, .object = undefined, .shapes = &.{}, .said = .init(gpa) };
        sketches.current = &p.sketches;
        errdefer p.free();
        p.r = try Running.start(gpa, io, wasm, of, out) orelse {
            p.free();
            return false;
        };
        errdefer p.r.end();
        p.sketches.gom = &p.r.gom;
        p.object = p.r.gom.create(class) catch |e| {
            if (e != error.Stopped) return e;
            try p.r.stopped();
            p.end();
            return false;
        };
        try p.findShapes(class);
        // Drawn with the values it was written with, so what it becomes does
        // not depend on which are asked for first.
        for (0..p.r.gom.objects.count()) |i| _ = try p.solved(p.r.gom.objects.values()[i]);
        return true;
    }

    pub fn end(p: *Part) void {
        p.r.end();
        p.free();
    }
    fn free(p: *Part) void {
        sketches.current = null;
        p.sketches.deinit();
        p.said.deinit();
        p.arena.deinit();
    }

    fn findShapes(p: *Part, class: u32) !void {
        const a = p.arena.allocator();
        var out: std.ArrayList(Shape) = .empty;
        var i: ?u32 = class;
        while (i) |k| : (i = p.of.classes[k].parent) for (p.of.classes[k].fields) |f| {
            if (f.role != .derived or f.type != .object or !std.mem.eql(u8, f.type.object, solid_class)) continue;
            const name = try a.dupe(u8, f.name);
            if (std.mem.eql(u8, name, "solid")) {
                p.shapes = try a.dupe(Shape, &.{.{ .name = name }});
                return;
            }
            try out.append(a, .{ .name = name });
        };
        p.shapes = out.items;
    }

    /// A field by its path from the part: "thick", "outline.width".
    pub fn field(p: *Part, path: []const u8) ?struct { gom4z.Obj, *const Gom.Field } {
        const g = &p.r.gom;
        var o = p.object;
        var names = std.mem.splitScalar(u8, path, '.');
        while (names.next()) |name| {
            const f = g.field(o, name) orelse return null;
            if (names.peek() == null) return .{ o, f };
            if (f.holds != .ref) return null;
            const v = g.cx.read(o, name) catch return null;
            o = std.mem.bytesToValue(gom4z.RefSlot, v.bytes).get() orelse return null;
        }
        return null;
    }

    /// Several changed as one: between these nothing is worked out.
    pub fn begin(p: *Part) void {
        p.r.world.cx.txns.begin();
    }
    pub fn commit(p: *Part) void {
        p.r.world.cx.txns.end();
    }

    pub const SetError = error{ NoSuchParameter, NotAParameter } || castle_wamr.gom.Error;

    /// A parameter given a value as text: "80mm", "0.25in", "3". Out of its
    /// limits it stays as it was.
    pub fn set(p: *Part, path: []const u8, text: []const u8) SetError!void {
        const o, const f = p.field(path) orelse return error.NoSuchParameter;
        if (f.role != .prop) return error.NotAParameter;
        return p.r.gom.set(o, f, text);
    }

    /// Every parameter by its path, with its value and limits, a line each.
    pub fn describe(p: *Part, w: *Writer) !void {
        try p.describeIn(p.object, "", 0, w);
    }
    fn describeIn(p: *Part, o: gom4z.Obj, before: []const u8, deep: usize, w: *Writer) !void {
        // Parts can refer to each other in a ring.
        if (deep > 8) return;
        const g = &p.r.gom;
        for (g.fields) |*f| {
            if (g.field(o, f.name) != f) continue;
            if (f.role == .prop) {
                try w.print("  {s}{s} = ", .{ before, f.name });
                try g.show(o, f, w);
                if (f.min != null or f.max != null) {
                    try w.writeAll("  (");
                    try f.limits(w);
                    try w.writeByte(')');
                }
                try w.writeByte('\n');
            } else if (f.holds == .ref and f.role == .plain) {
                const v = try g.cx.read(o, f.name);
                const to = std.mem.bytesToValue(gom4z.RefSlot, v.bytes).get() orelse continue;
                const path = try std.fmt.allocPrint(p.arena.allocator(), "{s}{s}.", .{ before, f.name });
                try p.describeIn(to, path, deep + 1, w);
            }
        }
    }

    /// Brings every solid up to date; whether they all are.
    pub fn update(p: *Part) !bool {
        var fine = true;
        for (p.shapes) |*s| {
            s.why = try p.read(p.object, s.name);
            if (s.why != null) fine = false;
            const v = p.r.world.cx.last(p.object, s.name) orelse continue;
            s.solid = p.solidAt(std.mem.bytesToValue(u32, v.bytes));
        }
        return fine;
    }

    /// The host's solid that the script's `Solid` at `address` stands for.
    fn solidAt(p: *Part, address: u32) ?*const occt.Shape {
        const h = p.r.word(address) orelse return null;
        const s = p.host.session.solid(p.host.session.widen(h)) catch return null;
        return occt.Engine.shape(s);
    }

    /// Reads a field; null, or why it could not be.
    fn read(p: *Part, o: gom4z.Obj, name: []const u8) !?[]const u8 {
        const outer = p.r.call.out;
        p.said.clearRetainingCapacity();
        p.host.err_len = 0;
        p.r.call.out = &p.said.writer;
        defer p.r.call.out = outer;
        _ = p.r.gom.cx.read(o, name) catch |e| {
            if (e == error.OutOfMemory) return e;
            p.sketches.stopped();
            try p.r.stopped();
            var why = std.mem.trimEnd(u8, p.said.written(), "\n");
            // What it needs may have been tried, and have told of it, first.
            if (std.mem.lastIndexOf(u8, why, "Stopped: ")) |at| why = why[at + "Stopped: ".len ..];
            // Where in the library it was says nothing to whoever wrote the part.
            if (std.mem.lastIndexOf(u8, why, " (~lib/")) |at| why = why[0..at];
            return try p.arena.allocator().dupe(u8, if (why.len > 0) why else @errorName(e));
        };
        return null;
    }

    /// Solves `o` if it is a sketch; null, or why it could not be.
    fn solved(p: *Part, o: gom4z.Obj) !?[]const u8 {
        const g = &p.r.gom;
        const f = g.field(o, "placed") orelse return null;
        if (f.role != .derived) return null;
        const k = for (g.classes, 0..) |k, i| {
            if (k.type == o.type) break i;
        } else return null;
        if (!extends(p.of, @intCast(k), sketch_class)) return null;
        return p.read(o, "placed");
    }

    /// What each sketch's rules leave free to move, a line for each.
    pub fn loose(p: *Part, w: *Writer) !void {
        for (p.r.gom.objects.values()) |o| {
            if (p.r.gom.field(o, "placed") == null) continue;
            var line: Writer.Allocating = .init(p.gpa);
            defer line.deinit();
            const address = p.r.gom.addressOf(o) orelse continue;
            if (!try p.sketches.loose(address, &line.writer)) continue;
            try w.print("{s}: its rules leave these free to move: {s}\n", .{ sketches.className(&p.r.gom, o), line.written() });
        }
    }
};

/// The functions of `zparades.ts`, with WAMR.
pub fn register() bool {
    return host.register() and sketches.register();
}

test {
    _ = @import("parts_test.zig");
}

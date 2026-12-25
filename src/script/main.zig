//! `zparades`: a script in AssemblyScript, over `zparades.ts`, to a file of
//! what it makes. Castle compiles it, WAMR runs it, and its shapes are
//! OCCT's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const castle = @import("castle");
const castle_wamr = @import("castle_wamr");
const host = @import("zparades_script");
const parts = @import("zparades_parts");
const occt = @import("zparades_occt");
const Writer = std.Io.Writer;

const help =
    \\zparades: a part from a script.
    \\
    \\  zparades <part.ts> -o <part.step>   runs the script and writes what it
    \\                                      gives to `result`
    \\  zparades <part.ts>                  only tells its size
    \\  zparades <part.ts> [name=value …] …
    \\                                      a script that exports a class extending
    \\                                      Part: its parameters set first, as
    \\                                      thick=0.25in or outline.width=80mm
    \\
    \\      -o <file>            .step or .stp (exact), .glb, .gltf or .obj (a mesh);
    \\                           again for another
    \\      --deflection <mm>    how far a mesh may be off (0.05)
    \\      --parameters         lists the parameters, with their limits
    \\      --class <Name>       that part, where it exports several
    \\
    \\A script is AssemblyScript, or GravenScript, which is that with units and
    \\more (for now called so; Castle's README has it). Its shapes come from "zparades":
    \\
    \\  import { Wire, result } from "zparades";
    \\  result(Wire.roundRect(40, 30, 5).face().extrude(0, 10));
    \\
    \\What `import` names with a dot before it is found from the script's
    \\folder. Lengths are in mm: plain numbers, or numbers with a unit, as
    \\60 * mm and convert<mm>(2 * inch), all of these from "gom4z".
    \\
;

const Format = enum {
    step,
    stp,
    glb,
    gltf,
    obj,

    fn of(path: []const u8) ?Format {
        const end = std.fs.path.extension(path);
        var buf: [8]u8 = undefined;
        if (end.len < 2 or end.len > buf.len) return null;
        return std.meta.stringToEnum(Format, std.ascii.lowerString(&buf, end[1..]));
    }
};

const Asked = struct {
    script: ?[]const u8 = null,
    to: std.ArrayList([:0]const u8) = .empty,
    deflection: f64 = 0.05,
    values: std.ArrayList([]const u8) = .empty,
    class: ?[]const u8 = null,
    parameters: bool = false,
};

/// A solid to be written, by name.
const Named = struct { name: []const u8, solid: *const occt.Shape };

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var buf: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(init.io, &buf);
    const out = &writer.interface;
    const fine = try run(a, init.gpa, init.io, args[1..], out);
    try out.flush();
    return @intFromBool(!fine);
}

fn refused(out: *Writer, comptime why: []const u8, args: anytype) Writer.Error!bool {
    try out.print("zparades: " ++ why ++ "\n", args);
    return false;
}

fn run(a: Allocator, gpa: Allocator, io: std.Io, args: []const [:0]const u8, out: *Writer) !bool {
    var asked: Asked = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const flag = std.meta.stringToEnum(enum { @"-o", @"--deflection", @"--class", @"--parameters", @"-h", @"--help" }, arg) orelse {
            if (std.mem.startsWith(u8, arg, "-")) return refused(out, "{s}: not an option", .{arg});
            if (std.mem.indexOfScalar(u8, arg, '=') != null) {
                try asked.values.append(a, arg);
                continue;
            }
            if (asked.script != null) return refused(out, "{s}: one script at a time", .{arg});
            asked.script = arg;
            continue;
        };
        if (flag == .@"-h" or flag == .@"--help") {
            try out.writeAll(help);
            return true;
        }
        if (flag == .@"--parameters") {
            asked.parameters = true;
            continue;
        }
        i += 1;
        if (i == args.len) return refused(out, "{s}: of what?", .{arg});
        if (flag == .@"--class") {
            asked.class = args[i];
            continue;
        }
        if (flag == .@"-o") {
            if (Format.of(args[i]) == null) return refused(out, "{s}: not .step, .glb, .gltf or .obj", .{args[i]});
            try asked.to.append(a, args[i]);
        } else {
            asked.deflection = std.fmt.parseFloat(f64, args[i]) catch 0;
            if (!(asked.deflection > 0)) return refused(out, "{s}: not a length", .{args[i]});
        }
    }
    const script = asked.script orelse {
        try out.writeAll(help);
        return args.len == 0;
    };
    return made(a, gpa, io, script, asked, out);
}

/// Tells the solids' sizes, and writes them where asked.
fn give(a: Allocator, io: std.Io, asked: Asked, solids: []const Named, out: *Writer) !bool {
    var doc: occt.doc.Doc = undefined;
    try doc.init();
    defer doc.deinit();
    for (solids) |x| {
        if (solids.len > 1) try out.print("{s}: ", .{x.name});
        const box = try x.solid.box() orelse return refused(out, "{s} is empty", .{x.name});
        try out.print("{d:.2} × {d:.2} × {d:.2} mm, {d:.1} mm³\n", .{ box[3] - box[0], box[4] - box[1], box[5] - box[2], try x.solid.volume() });
        if (!try x.solid.valid()) try out.writeAll("Its surface is not sound: other programs may refuse it.\n");
        if (asked.to.items.len > 0) try doc.addSolid(try std.fmt.allocPrintSentinel(a, "{s}", .{x.name}, 0), .{ 0.7, 0.72, 0.75 }, x.solid);
    }
    for (asked.to.items) |to| {
        _ = switch (Format.of(to).?) {
            .step, .stp => if (doc.saveStep(io, to, null)) |_| {} else |e| e,
            .glb => doc.writeGltf(to, asked.deflection, true, "zparades"),
            .gltf => doc.writeGltf(to, asked.deflection, false, "zparades"),
            .obj => doc.writeObj(to, asked.deflection),
        } catch |e| return refused(out, "{s}: {t}", .{ to, e });
    }
    return true;
}

/// The script's other files: from its folder, and the library.
const Files = struct {
    io: std.Io,
    folder: []const u8,

    fn read(context: ?*anyopaque, a: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
        const f: *const Files = @ptrCast(@alignCast(context.?));
        if (std.mem.eql(u8, path, "~lib/zparades.ts")) return host.library;
        const whole = try std.fs.path.join(a, &.{ f.folder, path });
        return std.Io.Dir.cwd().readFileAlloc(f.io, whole, a, .unlimited) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => null,
        };
    }
};

/// Where `log` writes.
var said: *Writer = undefined;

fn say(text: []const u8) void {
    said.print("{s}\n", .{text}) catch {};
}

/// Runs the script, and gives what it makes; false: something could not be
/// done, and why is told.
fn made(a: Allocator, gpa: Allocator, io: std.Io, script: []const u8, asked: Asked, out: *Writer) !bool {
    const text = std.Io.Dir.cwd().readFileAlloc(io, script, a, .unlimited) catch |e| return refused(out, "{s}: {t}", .{ script, e });
    var files: Files = .{ .io = io, .folder = std.fs.path.dirname(script) orelse "." };
    var program = try castle.compile(gpa, text, .{
        .name = std.fs.path.basename(script),
        .reader = .{ .context = &files, .read = Files.read },
        .optimize = true,
    });
    defer program.deinit();
    try program.tell(out);
    const wasm = program.wasm orelse return false;

    if (!castle_wamr.start() or !parts.register()) return error.NoEngine;
    var h: host.Host = try .init(gpa, host.interface.exposes);
    defer h.deinit();
    host.current = &h;
    defer host.current = null;
    said = out;
    host.log = say;
    const stem = std.fs.path.stem(script);

    const classes = try parts.classes(a, program.gom);
    if (classes.len == 0) {
        if (asked.values.items.len > 0 or asked.class != null or asked.parameters) return refused(out, "{s}: it exports no class extending Part, so it has no parameters", .{script});
        if (!try castle_wamr.run(gpa, io, wasm, program.gom, out)) return false;
        const solid = h.take() orelse return refused(out, "the script gives nothing to `result`, and exports no class extending Part", .{});
        defer occt.freeHeap(solid);
        return give(a, io, asked, &.{.{ .name = stem, .solid = solid }}, out);
    }
    const class = for (classes) |k| {
        if (asked.class) |name| if (!std.mem.eql(u8, name, program.gom.classes[k].name)) continue;
        break k;
    } else return refused(out, "{s}: no part {s}", .{ script, asked.class.? });
    if (asked.class == null and classes.len > 1) return refused(out, "it exports several parts ({s}, {s}): which, with --class?", .{ program.gom.classes[classes[0]].name, program.gom.classes[classes[1]].name });

    var p: parts.Part = undefined;
    if (!try p.start(gpa, io, wasm, program.gom, class, &h, out)) return false;
    defer p.end();
    if (!try set(&p, asked.values.items, out)) return false;
    if (asked.parameters) {
        try p.describe(out);
        if (asked.to.items.len == 0) return true;
    }
    if (p.shapes.len == 0) return refused(out, "{s}: it has no $derived field that is a Solid", .{program.gom.classes[class].name});
    if (!try p.update()) {
        for (p.shapes) |x| if (x.why) |why| {
            _ = try refused(out, "{s}: {s}", .{ x.name, why });
        };
        return false;
    }
    try p.loose(out);
    const solids = try a.alloc(Named, p.shapes.len);
    for (solids, p.shapes) |*to, x| to.* = .{ .name = if (p.shapes.len == 1) stem else x.name, .solid = x.solid orelse return error.Unexpected };
    return give(a, io, asked, solids, out);
}

fn set(p: *parts.Part, values: []const []const u8, out: *Writer) !bool {
    p.begin();
    defer p.commit();
    for (values) |x| {
        const at = std.mem.indexOfScalar(u8, x, '=').?;
        const name = x[0..at];
        p.set(name, x[at + 1 ..]) catch |e| switch (e) {
            error.NoSuchParameter, error.NotAParameter => {
                _ = try refused(out, "{s}: no such parameter. There are:", .{name});
                try p.describe(out);
                return false;
            },
            error.OutOfRange => {
                try out.print("zparades: {s}: not in ", .{x});
                try p.field(name).?[1].limits(out);
                try out.writeByte('\n');
                return false;
            },
            error.DimensionMismatch, error.UnknownUnit, error.BadNumber => return refused(out, "{s}: not a value for {s}", .{ x, name }),
            else => return refused(out, "{s}: {t}", .{ x, e }),
        };
    }
    return true;
}

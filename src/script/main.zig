//! `zparades`: a script in AssemblyScript, over `zparades.ts`, to a file of
//! what it makes. Castle compiles it, WAMR runs it, and its shapes are
//! OCCT's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const castle = @import("castle");
const castle_wamr = @import("castle_wamr");
const host = @import("zparades_script");
const occt = @import("zparades_occt");
const Writer = std.Io.Writer;

const help =
    \\zparades: a part from a script.
    \\
    \\  zparades <part.ts> -o <part.step>   runs the script and writes what it
    \\                                      gives to `result`
    \\  zparades <part.ts>                  only tells its size
    \\
    \\      -o <file>            .step or .stp (exact), .glb, .gltf or .obj (a mesh);
    \\                           again for another
    \\      --deflection <mm>    how far a mesh may be off (0.05)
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
};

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
        const flag = std.meta.stringToEnum(enum { @"-o", @"--deflection", @"-h", @"--help" }, arg) orelse {
            if (std.mem.startsWith(u8, arg, "-")) return refused(out, "{s}: not an option", .{arg});
            if (asked.script != null) return refused(out, "{s}: one script at a time", .{arg});
            asked.script = arg;
            continue;
        };
        if (flag == .@"-h" or flag == .@"--help") {
            try out.writeAll(help);
            return true;
        }
        i += 1;
        if (i == args.len) return refused(out, "{s}: of what?", .{arg});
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
    const part = try made(a, gpa, io, script, out) orelse return false;
    defer occt.freeHeap(part);

    const box = try part.box() orelse return refused(out, "the result is empty", .{});
    try out.print("{d:.2} × {d:.2} × {d:.2} mm, {d:.1} mm³\n", .{ box[3] - box[0], box[4] - box[1], box[5] - box[2], try part.volume() });
    if (!try part.valid()) try out.writeAll("Its surface is not sound: other programs may refuse it.\n");
    if (asked.to.items.len == 0) return true;

    var doc: occt.doc.Doc = undefined;
    try doc.init();
    defer doc.deinit();
    try doc.addSolid(try std.fmt.allocPrintSentinel(a, "{s}", .{std.fs.path.stem(script)}, 0), .{ 0.7, 0.72, 0.75 }, part);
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

/// Runs the script. What it gave to `result`, the caller's; null: nothing,
/// and why is told.
fn made(a: Allocator, gpa: Allocator, io: std.Io, script: []const u8, out: *Writer) !?*host.Solid {
    const text = std.Io.Dir.cwd().readFileAlloc(io, script, a, .unlimited) catch |e| {
        _ = try refused(out, "{s}: {t}", .{ script, e });
        return null;
    };
    var files: Files = .{ .io = io, .folder = std.fs.path.dirname(script) orelse "." };
    var program = try castle.compile(gpa, text, .{
        .name = std.fs.path.basename(script),
        .reader = .{ .context = &files, .read = Files.read },
        .optimize = true,
    });
    defer program.deinit();
    try program.tell(out);
    const wasm = program.wasm orelse return null;

    if (!castle_wamr.start() or !host.register()) return error.NoEngine;
    var h: host.Host = try .init(gpa, host.interface.exposes);
    defer h.deinit();
    host.current = &h;
    defer host.current = null;
    said = out;
    host.log = say;
    if (!try castle_wamr.run(gpa, io, wasm, program.gom, out)) return null;
    return h.take() orelse {
        _ = try refused(out, "the script gives nothing to `result`", .{});
        return null;
    };
}

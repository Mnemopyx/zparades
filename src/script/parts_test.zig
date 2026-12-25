//! Parts from scripts, changed and read as a program that shows them does.

const std = @import("std");
const castle = @import("castle");
const castle_wamr = @import("castle_wamr");
const host = @import("zparades_script");
const parts = @import("parts.zig");
const testing = std.testing;

fn library(_: ?*anyopaque, _: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error!?[]const u8 {
    return if (std.mem.eql(u8, path, "~lib/zparades.ts")) host.library else null;
}

/// A script's only part, running.
const Trial = struct {
    out: std.Io.Writer.Allocating,
    made: castle.Compiled,
    h: host.Host,
    p: parts.Part,

    fn start(t: *Trial, source: []const u8) !void {
        const gpa = testing.allocator;
        t.out = .init(gpa);
        t.made = try castle.compile(gpa, source, .{ .reader = .{ .context = null, .read = library }, .optimize = true });
        try t.made.tell(&t.out.writer);
        errdefer std.debug.print("{s}\n", .{t.out.written()});
        if (!castle_wamr.start() or !parts.register()) return error.NoEngine;
        t.h = try .init(gpa, host.interface.exposes);
        host.current = &t.h;
        const all = try parts.classes(gpa, t.made.gom);
        defer gpa.free(all);
        if (!try t.p.start(gpa, testing.io, t.made.wasm orelse return error.NotCompiled, t.made.gom, all[0], &t.h, &t.out.writer)) return error.NotStarted;
    }
    fn end(t: *Trial) void {
        t.p.end();
        host.current = null;
        t.h.deinit();
        t.made.deinit();
        t.out.deinit();
    }
    fn set(t: *Trial, values: []const [2][]const u8) !void {
        t.p.begin();
        defer t.p.commit();
        for (values) |v| try t.p.set(v[0], v[1]);
    }
    fn expect(t: *Trial, volume: f64, why: ?[]const u8) !void {
        const ok = try t.p.update();
        const s = t.p.shapes[0];
        if (why == null) if (s.why) |w| std.debug.print("{s}\n", .{w});
        try testing.expectEqual(why == null, ok);
        if (why) |w| try testing.expectEqualStrings(w, s.why.?);
        try testing.expectApproxEqAbs(volume, try s.solid.?.volume(), 1e-3);
    }
};

const imports =
    \\import { $prop, $derived, mm, deg, Length, Angle } from "gom4z";
    \\import { Arc, Axis, Circle, Line, Outline, Part, Path, Point, Sketch, Solid, direction, distance, equal, fix, length, level, on, radius, symmetric, tangent, upright } from "zparades";
    \\
;

const plate = imports ++
    \\@gom class Profile extends Sketch {
    \\  width: Length = $prop(60 * mm); bore: Length = $prop(8 * mm);
    \\  bottom: Line = new Line(); right: Line = new Line(); top: Line = new Line(); left: Line = new Line();
    \\  edge: Outline = this.path(0, 0).lineTo(60, 1, this.bottom).lineTo(61, 40, this.right).lineTo(0, 39, this.top).close(this.left);
    \\  hole: Circle = this.circle(20, 20, 4);
    \\  hold(): void {
    \\    fix(this.bottom.start, 0, 0); level(this.bottom); level(this.top); upright(this.left); upright(this.right);
    \\    length(this.bottom, this.width); length(this.right, 40 * mm);
    \\    radius(this.hole, this.bore / 2);
    \\    distance(this.hole.centre, this.left, 20 * mm); distance(this.hole.centre, this.bottom, 20 * mm);
    \\    if (this.width == 13 * mm) length(this.top, 14 * mm);
    \\  }
    \\}
    \\@gom export class Plate extends Part {
    \\  outline: Profile = new Profile(); thick: Length = $prop(5 * mm); round: Length = $prop(4 * mm);
    \\  solid: Solid = $derived(this.outline.face.extrude(this.thick).edges(Axis.Z).fillet(this.round));
    \\}
;

fn plateVolume(width: f64, thick: f64, round: f64) f64 {
    return thick * (width * 40 - std.math.pi * 16 - (4 - std.math.pi) * round * round);
}

test "a part follows its parameters, and keeps what it was where it cannot" {
    var t: Trial = undefined;
    try t.start(plate);
    defer t.end();
    try t.expect(plateVolume(60, 5, 4), null);
    const d = t.p.sketches.all.items[0];
    try testing.expectEqual(1, d.solved);

    // Only what depends on it is worked out again.
    try t.set(&.{.{ "thick", "1in" }});
    try t.expect(plateVolume(60, 25.4, 4), null);
    try testing.expectEqual(1, d.solved);
    try t.set(&.{ .{ "outline.width", "80mm" }, .{ "thick", "5 mm" } }); // a bare 5 would be inches now
    try t.expect(plateVolume(80, 5, 4), null);
    try testing.expectEqual(2, d.solved);

    // The solid fails.
    try t.set(&.{.{ "round", "30 mm" }});
    try t.expect(plateVolume(80, 5, 4), "fillet failed: fillet (too large a radius for the faces beside it?)");
    // Its value is kept.
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try t.p.describe(&text.writer);
    try testing.expectEqualStrings(
        \\  outline.width = 80 mm
        \\  outline.bore = 8 mm
        \\  thick = 5 mm
        \\  round = 30 mm
        \\
    , text.written());
    try t.set(&.{.{ "round", "2" }});
    try t.expect(plateVolume(80, 5, 2), null);

    // The outline fails.
    try t.set(&.{.{ "outline.bore", "50" }});
    try t.expect(plateVolume(80, 5, 2), "the outline crosses itself: bottom and hole");
    // The rules fail, and then hold from where they last did.
    try t.set(&.{ .{ "outline.bore", "8" }, .{ "outline.width", "13" } });
    try t.expect(plateVolume(80, 5, 2), "Profile: these rules cannot all hold: distance(top.start, top.end, 14 mm), upright(left), upright(right), distance(bottom.start, bottom.end, 13 mm)");
    try t.set(&.{.{ "outline.width", "70" }});
    try t.expect(plateVolume(70, 5, 2), null);

    // Refused before anything is worked out.
    try testing.expectError(error.NoSuchParameter, t.set(&.{.{ "width", "3" }}));
    try testing.expectError(error.NotAParameter, t.set(&.{.{ "outline.hole", "3" }}));
    try testing.expectError(error.DimensionMismatch, t.set(&.{.{ "round", "3 deg" }}));
    try t.expect(plateVolume(70, 5, 2), null);
}

test "a path that two go on from, and arcs either way" {
    var t: Trial = undefined;
    try t.start(imports ++
        \\@gom export class Both extends Part {
        \\  solid: Solid = $derived(this.make());
        \\  make(): Solid {
        \\    const start = Path.new(0, 0).lineTo(10, 0);
        \\    const square = start.lineTo(10, 10).lineTo(0, 10).close();
        \\    const round = start.arcAbout(5, 0, 0, 0, true).close();
        \\    return square.extrude(1) + round.extrude(0 * mm, 2 * mm);
        \\  }
        \\}
    );
    defer t.end();
    // The square, and half a disc of radius 5 below it.
    try t.expect(100 + 2 * std.math.pi * 12.5, null);
}

test "rules on arcs, between points, and turned a long way at once" {
    var t: Trial = undefined;
    try t.start(imports ++
        \\@gom class Slot extends Sketch {
        \\  long: Length = $prop(20 * mm); wide: Length = $prop(6 * mm); turn: Angle = $prop(0 * deg);
        \\  a: Line = new Line(); b: Line = new Line(); p: Arc = new Arc(); q: Arc = new Arc(); mid: Line = new Line();
        \\  edge: Outline = this.path(0, -3).lineTo(20, -3, this.a).arcAbout(20, 0, 20, 3, false, this.p)
        \\    .lineTo(0, 3, this.b).arcAbout(0, 0, 0, -3, false, this.q).close();
        \\  axis: Path = this.path(0, 0).lineTo(20, 0, this.mid);
        \\  hold(): void {
        \\    this.mid.guide();
        \\    fix(this.mid.start, 0, 0); direction(this.mid, this.turn); length(this.mid, this.long);
        \\    on(this.q.centre, this.mid); distance(this.q.centre, this.mid.start, 0); distance(this.p.centre, this.mid.end, 0);
        \\    radius(this.p, this.wide / 2); equal(this.p, this.q);
        \\    tangent(this.a, this.p); tangent(this.a, this.q); tangent(this.b, this.p); tangent(this.b, this.q);
        \\  }
        \\}
        \\@gom export class Bar extends Part {
        \\  slot: Slot = new Slot(); tip: Length = $derived(this.slot.mid.end.y);
        \\  solid: Solid = $derived(this.slot.face.extrude(1));
        \\}
    );
    defer t.end();
    const area = 20 * 6 + std.math.pi * 9;
    try t.expect(area, null);
    for ([_][]const u8{ "170", "-175", "90" }) |turn| {
        try t.set(&.{.{ "slot.turn", turn }});
        try t.expect(area, null);
    }
    const tip = try t.p.r.gom.rt.read(t.p.object, "tip");
    try testing.expectApproxEqAbs(20, std.mem.bytesToValue(f64, tip.bytes), 1e-6);
}

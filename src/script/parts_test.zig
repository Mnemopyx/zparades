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
    \\@reflect class Profile extends Sketch {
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
    \\@reflect export class Plate extends Part {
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
        \\@reflect export class Both extends Part {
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
        \\@reflect class Slot extends Sketch {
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
        \\@reflect export class Bar extends Part {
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
    const tip = try t.p.r.gom.cx.read(t.p.object, "tip");
    try testing.expectApproxEqAbs(20, std.mem.bytesToValue(f64, tip.bytes), 1e-6);
}

const composites =
    \\import { $prop, $derived, mm, deg, Length, Angle } from "gom4z";
    \\import { Circle, Composite, Line, Part, PolarArray, Rect, RectArray, RegularPolygon, RoundRect, Sketch, Slot, Solid, cells, columns, direction, distance, fix, length, level, on, radius, sides, size } from "zparades";
    \\
;

test "a composite's sizes, sides and counts follow, and a change that cannot be made leaves it" {
    var t: Trial = undefined;
    try t.start(composites ++
        \\@reflect class Flat extends Sketch {
        \\  w: Length = $prop(40 * mm); r: Length = $prop(3 * mm); n: i32 = $prop(6); across: Length = $prop(10 * mm);
        \\  edge: RoundRect = this.roundRect(1, 2, 30, 22, 2);
        \\  nut: RegularPolygon = this.polygon(0, 0, 6, 6);
        \\  hold(): void {
        \\    size(this.edge, this.w, 20 * mm); radius(this.edge, this.r); fix(this.edge.centre, 0, 0);
        \\    sides(this.nut, this.n); fix(this.nut.centre, 0, 0); level(this.nut.side(0));
        \\    radius(this.nut.within, this.across / 2);
        \\    if (this.w == 50 * mm) length(this.edge.top, 30 * mm);
        \\    if (this.w == 60 * mm) radius(this.edge.topLeft, 5 * mm);
        \\  }
        \\}
        \\@reflect export class Nut extends Part {
        \\  flat: Flat = new Flat();
        \\  solid: Solid = $derived(this.flat.edge.extrude(1) - this.flat.nut.extrude(1));
        \\  corner: Length = $derived(this.flat.edge.topLeft.centre.x);
        \\  sides: i32 = $derived(this.flat.nut.sides);
        \\}
    );
    defer t.end();
    const flat = struct {
        fn f(w: f64, r: f64, n: f64, across: f64) f64 {
            return w * 20 - (4 - std.math.pi) * r * r - n * across * across / 4 * @tan(std.math.pi / n);
        }
    }.f;
    try t.expect(flat(40, 3, 6, 10), null);
    const corner = try t.p.r.gom.cx.read(t.p.object, "corner");
    try testing.expectApproxEqAbs(-17, std.mem.bytesToValue(f64, corner.bytes), 1e-6);

    // Made again with another count, more and fewer, and with new sizes.
    try t.set(&.{.{ "flat.n", "8" }});
    try t.expect(flat(40, 3, 8, 10), null);
    try t.set(&.{ .{ "flat.n", "3" }, .{ "flat.w", "44" }, .{ "flat.across", "8" } });
    try t.expect(flat(44, 3, 3, 8), null);
    const n = try t.p.r.gom.cx.read(t.p.object, "sides");
    try testing.expectEqual(3, std.mem.bytesToValue(i32, n.bytes));

    // No such polygon; then one whose other rules cannot hold. It is still
    // the one with three sides.
    try t.set(&.{.{ "flat.n", "2" }});
    try t.expect(flat(44, 3, 3, 8), "sides: 2 cannot be made");
    try t.set(&.{ .{ "flat.n", "5" }, .{ "flat.w", "50" } });
    try t.expect(flat(44, 3, 3, 8), "Flat: these rules cannot all hold: distance(edge.top.start, edge.top.end, 30 mm), edge.w = 50 mm, edge.h = 20 mm, edge.r = 3 mm");
    const left = t.p.sketches.all.items[0];
    try testing.expectEqual(3, for (left.s.groups.list.items) |g| {
        if (g.prop("sides")) |x| break x;
    } else 0);
    try t.set(&.{.{ "flat.w", "60" }});
    try t.expect(flat(44, 3, 3, 8), "Flat: these rules cannot all hold: radius(edge.topLeft, 5 mm), edge.r = 3 mm");
    try t.set(&.{.{ "flat.w", "44" }});
    try t.expect(flat(44, 3, 5, 8), null);

    // Corners rounder than its sides are long.
    try t.set(&.{.{ "flat.r", "11" }});
    try t.expect(flat(44, 3, 5, 8), "Flat: these rules cannot all hold: edge.r = 11 mm");
    try t.set(&.{.{ "flat.r", "10" }});
    try t.expect(flat(44, 3, 5, 8), "Flat: these rules cannot all hold: edge.r = 10 mm");
    try t.set(&.{.{ "flat.r", "0" }});
    try t.expect(flat(44, 3, 5, 8), "edge.r: a size of 0 mm");
    try t.set(&.{.{ "flat.r", "9.9" }});
    try t.expect(flat(44, 9.9, 5, 8), null);
}

test "slots, turned rectangles, arrays, and any composite by its name" {
    var t: Trial = undefined;
    try t.start(composites ++
        \\@reflect class All extends Sketch {
        \\  turn: Angle = $prop(0 * deg); n: i32 = $prop(4);
        \\  bar: Rect = this.rect(0, 0, 10, 2).turning();
        \\  grip: Slot = this.slot(20, 0, 30, 0, 2);
        \\  bow: Composite = this.object("ArcSlot", [60, 0, 10, 0, Math.PI / 2, 2]);
        \\  grid: RectArray = this.rectArray(0, 40, 30, 20, 3, 2);
        \\  ring: PolarArray = this.polarArray(0, 100, 10, 4);
        \\  hold(): void {
        \\    size(this.bar, 10 * mm, 2 * mm); fix(this.bar.centre, 0, 0); direction(this.bar.bottom, this.turn);
        \\    fix(this.grip.start, 20, 0); length(this.grip, 10); radius(this.grip, 2); direction(this.grip, this.turn);
        \\    fix(this.bow.arc("outer").centre, 60, 0);
        \\    size(this.bow, "r", 10); size(this.bow, "width", 2); size(this.bow, "start", 0 * deg); size(this.bow, "end", 90 * deg);
        \\    cells(this.grid, this.n, 2); size(this.grid, 40, 20); fix(this.grid.topLeft, 0, 50);
        \\    columns(this.ring, this.n); fix(this.ring.centre, 0, 100); length(this.ring.ray(0), 10); direction(this.ring.ray(0), 90);
        \\  }
        \\}
        \\@reflect export class Everything extends Part {
        \\  all: All = new All();
        \\  solid: Solid = $derived(this.all.bar.extrude(1) + this.all.grip.extrude(1) + this.all.bow.extrude(1));
        \\  gridX: Length = $derived(this.all.grid.cell(this.all.n - 1, 1).x);
        \\  gridY: Length = $derived(this.all.grid.cell(0, 1).y);
        \\  ringX: Length = $derived(this.all.ring.ray(1).end.x);
        \\  ringY: Length = $derived(this.all.ring.cell(0).y);
        \\}
    );
    defer t.end();
    const pi = std.math.pi;
    const area = 20 + (40 + 4 * pi) + (10 * pi / 2.0 * 2 + pi);
    for ([_][]const u8{ "0", "170", "90" }) |turn| {
        try t.set(&.{.{ "all.turn", turn }});
        try t.expect(area, null);
    }
    const read = struct {
        fn f(x: *Trial, name: []const u8) !f64 {
            return std.mem.bytesToValue(f64, (try x.p.r.gom.cx.read(x.p.object, name)).bytes);
        }
    }.f;
    for ([_][]const u8{ "4", "5", "2" }, [_]f64{ 4, 5, 2 }) |n, v| {
        try t.set(&.{.{ "all.n", n }});
        try t.expect(area, null);
        try testing.expectApproxEqAbs(40 - 20 / v, try read(&t, "gridX"), 1e-6);
        try testing.expectApproxEqAbs(35, try read(&t, "gridY"), 1e-6);
        try testing.expectApproxEqAbs(10 * @sin(2 * pi / v), try read(&t, "ringX"), 1e-6);
        try testing.expectApproxEqAbs(100 + 5 * @cos(pi / v), try read(&t, "ringY"), 1e-6);
    }
}

test "what a composite leaves free, and what it has not, is said by name" {
    var t: Trial = undefined;
    try t.start(composites ++
        \\@reflect class Loose extends Sketch {
        \\  edge: Rect = this.rect(0, 0, 10, 2); part: i32 = $prop(0);
        \\  hold(): void {
        \\    size(this.edge, 10, 2);
        \\    if (this.part == 1) fix(this.edge.line("lid").start, 0, 0);
        \\    if (this.part == 2) size(this.edge, "r", 3);
        \\  }
        \\}
        \\@reflect export class P extends Part { flat: Loose = new Loose(); solid: Solid = $derived(this.flat.edge.extrude(1)); }
    );
    defer t.end();
    try t.expect(20, null);
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try testing.expect(try t.p.sketches.loose(t.p.sketches.all.items[0].object, &text.writer));
    try testing.expectEqualStrings("edge", text.written());
    try t.set(&.{.{ "flat.part", "1" }});
    try t.expect(20, "edge has no lid");
    try t.set(&.{.{ "flat.part", "2" }});
    try t.expect(20, "it has no r");
}

/// A block 40 × 30 × 20 with its corner at the origin, and what is done to it.
fn holed(comptime done: []const u8) []const u8 {
    return
    \\import { $prop, $derived, mm, deg, Length } from "gom4z";
    \\import { Hole, Part, Point, Ray, Rect, Sketch, Solid, fix } from "zparades";
    \\@reflect class Base extends Sketch {
    \\  edge: Rect = this.rect(20, 15, 40, 30); at: Point = this.point(9, 9);
    \\  hold(): void { fix(this.edge.bottomLeft, 0, 0); fix(this.edge.topRight, 40, 30); fix(this.at, 10, 12); }
    \\}
    \\@reflect export class Block extends Part {
    \\  base: Base = new Base(); d: Length = $prop(6 * mm); deep: Length = $prop(8 * mm); wide: Length = $prop(10 * mm);
    \\  solid: Solid = $derived(this.go());
    \\  go(): Solid { const s = this.base.edge.extrude(20 * mm), at = this.base.at; return
++ " " ++ done ++ "; } }";
}

/// What is left of the block; `taken` in pi mm³.
fn blockLess(taken: f64) f64 {
    return 24000 - std.math.pi * taken;
}

fn expectHoled(comptime done: []const u8, taken: f64) !void {
    var t: Trial = undefined;
    try t.start(holed(done));
    defer t.end();
    try t.expect(blockLess(taken), null);
}

test "holes take what they should" {
    const tan = std.math.tan(std.math.degreesToRadians(59.0));
    // Through, from a sketch's point, a place on the top, the bottom, a side.
    try expectHoled("s.hole(at, Hole.through(this.d))", 9 * 20);
    try expectHoled("s.hole(at.down(20 * mm), Hole.through(this.d))", 9 * 20);
    try expectHoled("s.hole(at.up(), Hole.through(this.d))", 9 * 20);
    try expectHoled("s.hole(new Ray(0, 15, 10, 1, 0, 0), Hole.through(this.d))", 9 * 40);
    // From the middle of it, only what is ahead.
    try expectHoled("s.hole(at.down(15 * mm), Hole.through(this.d))", 9 * 15);
    // Blind, with a flat end and a drill's: its point is beyond its depth.
    try expectHoled("s.hole(at.down(20 * mm), Hole.blind(this.d, this.deep))", 9 * 8);
    try expectHoled("s.hole(at.down(20 * mm), Hole.blind(this.d, this.deep).point())", 9 * 8 + 3.0 * 3.0 / tan);
    try expectHoled("s.hole(at.down(20 * mm), Hole.blind(this.d, this.deep).point(90 * deg))", 9 * 8 + 9);
    // Wider where it starts.
    try expectHoled("s.hole(at.down(20 * mm), Hole.through(this.d).counterbore(this.wide, 4 * mm))", 25 * 4 + 9 * 16);
    try expectHoled("s.hole(at.up(), Hole.blind(this.d, this.deep).counterbore(this.wide, 4 * mm))", 25 * 4 + 9 * 4);
    // A cone 10 wide to 6 wide at 90 degrees is 2 deep.
    try expectHoled("s.hole(at.down(20 * mm), Hole.through(this.d).countersink(this.wide))", (25.0 + 15 + 9) * 2.0 / 3.0 + 9 * 18);
    // Looser, and several: apart, and across each other.
    try expectHoled("s.hole(at.down(20 * mm), Hole.through(this.d).loose(1 * mm))", 16 * 20);
    try expectHoled("s.hole([at.up(), new Ray(30, 12, 20, 0, 0, -1)], Hole.through(this.d))", 2 * 9 * 20);
    // Two that cross at right angles share Steinmetz's solid, 16 r³ / 3.
    try expectHoled("s.hole([at.up(), new Ray(0, 12, 10, 1, 0, 0)], Hole.through(this.d))", 9 * 20 + 9 * 40 - 16 * 27.0 / 3 / std.math.pi);
    // A rod put back in.
    try expectHoled("s.hole(at, Hole.through(this.d)) + Solid.rod(at.up(5 * mm), this.d, 10 * mm)", 9 * 10);
}

test "a solid turns about any line" {
    // End for end about a line through its middle: where it was.
    try expectHoled("s & s.turned(new Ray(20, 15, 10, 0, 1, 0), 180 * deg)", 0);
    // A quarter about an edge along y, from under it: off it but for the edge, then back.
    try expectHoled("s & s.turned(new Ray(0, 0, 0, 0, 1, 0), 90 * deg).turned(new Ray(0, 0, 0, 0, 1, 0), -90 * deg)", 0);
    // Anticlockwise seen from where it points: about x, y goes to z.
    try expectHoled("s & s.turned(new Ray(0, 0, 0, 1, 0, 0), 90 * deg).moved(0, 20, 0)", 24000.0 / std.math.pi - 40.0 * 20 * 20 / std.math.pi);
}

test "a hole that cannot be made says why, and the part keeps what it was" {
    var t: Trial = undefined;
    try t.start(holed("s.hole(at.down(20 * mm), Hole.blind(this.d, this.deep).counterbore(this.wide, 4 * mm))"));
    defer t.end();
    const was = blockLess(25 * 4 + 9 * 4);
    try t.expect(was, null);
    try t.set(&.{.{ "wide", "5 mm" }});
    try t.expect(was, "a counterbore or countersink is wider than its hole");
    try t.set(&.{ .{ "wide", "10 mm" }, .{ "deep", "3 mm" } });
    try t.expect(was, "a counterbore or countersink is not as deep as its hole");
    try t.set(&.{ .{ "d", "0 mm" }, .{ "deep", "8 mm" } });
    try t.expect(was, "a hole needs a diameter");
    try t.set(&.{.{ "d", "6 mm" }});
    try t.expect(was, null);
}

fn expectNoHole(comptime done: []const u8, why: []const u8) !void {
    var t: Trial = undefined;
    try t.start(holed(done));
    defer t.end();
    try testing.expect(!try t.p.update());
    try testing.expectEqualStrings(why, t.p.shapes[0].why.?);
}

test "holes that go nowhere" {
    try expectNoHole("s.hole(at.up(20 * mm), Hole.through(this.d))", "a hole goes away from the solid");
    try expectNoHole("s.hole(new Ray(80, 0, 20, 0, 0, -1), Hole.through(this.d))", "the hole meets nothing of the solid");
    try expectNoHole("s.hole(at, Hole.blind(this.d, this.deep))", "a hole that is not the same all the way through needs to know where it starts and which way it goes");
}

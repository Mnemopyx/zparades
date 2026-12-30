//! An object's origin: the point it was begun from (Mnemopyx, 2026-12-30:
//! "Each object that is defined first by its center has its object origin
//! at that center point").
//!
//! An origin holds its place more strongly than any other point: a
//! dimension from it to a point of the object, or to anything else that can
//! give, moves that and leaves the origin where it is. It is a preference,
//! not a lock: where only the origin can give (a dimension between two
//! circles' centres), it moves, two origins sharing it as two plain points
//! do.
//!
//! It goes by origin, not by centre ("Not centers. Origins that happen to
//! be centers."): a round-rect's corner arcs, a fillet's arc, a circle drawn
//! through three places have centres that hold no more than another point.
//! What is drawn from a corner has its origin there (Mnemopyx, the same
//! day: "the initial corner of a drawn object becomes its origin"):
//! `Group.corner`. A line, or a slot, drawn from an end has none here.

const std = @import("std");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const PointRef = root.PointRef;
const library = root.library;

/// How much an origin gives, against 1 for every other unknown.
const give = 1e-4;

/// The origin of object `id`, if it has one.
pub fn of(s: *const Sketch, id: root.GroupId) ?PointRef {
    if (id >= s.groups.list.items.len) return null;
    const g = &s.groups.list.items[id];
    if (g.removed or g.through) return null;
    const m = g.geometry.items;
    const member: struct { u32, @FieldType(PointRef, "role") } = switch (g.kind) {
        .regular_polygon, .polar_grid, .dial, .tessellation => .{ 0, .centre },
        .polar_array => .{ 0, .point },
        .guide => .{ 0, .start },
        .library => blk: {
            const t = g.typeName();
            for ([_][]const u8{ library.circle_type, library.arc_type, library.ellipse_type, library.ellipse_arc_type, library.arc_slot_type, library.arc_slot_flat_type }) |n| if (std.mem.eql(u8, t, n)) break :blk .{ 0, .centre };
            // (The same member, a centre or a corner.)
            if (std.mem.eql(u8, t, library.round_rect)) break :blk .{ library.RoundRect.centre, .point };
            // (A side begins at each corner.)
            if (std.mem.eql(u8, t, library.rect_type)) break :blk if (g.corner) |c| .{ @backingInt(c), .start } else .{ library.Rect.centre, .point };
            return null;
        },
        // (Its borders across run down from the top.)
        .rect_array => blk: {
            const r = (root.composite.arrayRefs(s, id) catch return null).rect;
            break :blk switch (g.corner orelse return null) {
                .bottom_left => .{ index(m, r.left), .end },
                .bottom_right => .{ index(m, r.right), .end },
                .top_right => .{ index(m, r.right), .start },
                .top_left => .{ index(m, r.left), .start },
            };
        },
        else => return null,
    };
    // (A rectangle by its corners, which first not known, has no such member.)
    if (member[0] >= m.len) return null;
    const r: PointRef = .{ .geom = m[member[0]], .role = member[1] };
    const geo = s.geometry.items[r.geom];
    if (geo.removed or vars(s, r) == null) return null;
    return r;
}

fn index(m: []const u32, g: u32) u32 {
    return @intCast(std.mem.indexOfScalar(u32, m, g).?);
}

/// The unknowns of `r`, a point that is its geometry's own.
fn vars(s: *const Sketch, r: PointRef) ?root.geometry.Pt {
    return switch (s.geometry.items[r.geom].kind) {
        .point => |p| if (r.role == .point) p else null,
        .segment => |x| if (r.role == .start) x.a else if (r.role == .end) x.b else null,
        .circle => |x| if (r.role == .centre) x.c else null,
        .arc => |x| if (r.role == .centre) x.c else null,
        .ellipse => |x| if (r.role == .centre) x.c else null,
        .polar_grid => |x| if (r.role == .centre) x.c else null,
        .tessellation => |x| if (r.role == .centre) x.c else null,
        else => null,
    };
}

/// The unknowns of every origin in the sketch, those free to move.
pub fn all(s: *const Sketch, a: Allocator) Allocator.Error![]root.geometry.Pt {
    var out: std.ArrayList(root.geometry.Pt) = .empty;
    for (0..s.groups.list.items.len) |id| {
        const p = vars(s, of(s, @intCast(id)) orelse continue).?;
        if (!s.fixed.items[p.x] or !s.fixed.items[p.y]) try out.append(a, p);
    }
    // A circle on its own (a script's), said by its centre and radius.
    for (s.geometry.items) |g| if (!g.removed and !g.reference and g.kind == .circle and g.group == root.group.none) try out.append(a, g.kind.circle.c);
    return out.items;
}

/// Each unknown's give, origins' being next to nothing.
pub fn gives(s: *const Sketch, a: Allocator, origins: []const root.geometry.Pt) Allocator.Error![]f64 {
    const g = try a.alloc(f64, s.vars.items.len);
    @memset(g, 1);
    for (origins) |p| {
        g[p.x] = give;
        g[p.y] = give;
    }
    return g;
}

/// Puts back each origin that moved only the trifle its give let it, from
/// where it was in `before`, and keeps it still (`s.fixed`). Whether any.
pub fn settle(s: *Sketch, origins: []const root.geometry.Pt, before: []const f64) bool {
    var most: f64 = 0;
    for (before, s.vars.items) |x, y| most = @max(most, @abs(y - x));
    var any = false;
    for (origins) |p| {
        const d = std.math.hypot(s.vars.items[p.x] - before[p.x], s.vars.items[p.y] - before[p.y]);
        if (d == 0 or d > most * give * 20) continue;
        for ([_]root.VarId{ p.x, p.y }) |v| {
            s.vars.items[v] = before[v];
            s.fixed.items[v] = true;
        }
        any = true;
    }
    return any;
}

const testing = std.testing;
const Point = root.geom.Point;

fn dim(s: *Sketch, a: Allocator, p: PointRef, q: PointRef, v: f64) !void {
    _ = try s.addConstraint(a, .{ .kind = .{ .distance = .{ .a = p, .b = q, .value = v } } });
    try testing.expect((try s.solve(a)).solved);
}

fn at(s: *const Sketch, r: PointRef, want: Point) !void {
    const p = try s.point(r);
    try testing.expectApproxEqAbs(want.x, p.x, 1e-9);
    try testing.expectApproxEqAbs(want.y, p.y, 1e-9);
}

test "an origin stays: a dimension from it moves the other point, wherever each is named" {
    const a = testing.allocator;
    const o: Point = .{ .x = 12, .y = 7 };
    // A polygon's centre to its corner: the corner goes, either way round.
    for ([_]bool{ false, true }) |turned| {
        var s = try Sketch.init(a);
        defer s.deinit(a);
        const id = try root.composite.addPolygon(&s, a, o, .{ .x = 22, .y = 7 }, 6, false);
        const c = of(&s, id).?;
        const corner: PointRef = .{ .geom = s.groups.list.items[id].geometry.items[1], .role = .start };
        try dim(&s, a, if (turned) corner else c, if (turned) c else corner, 16);
        try at(&s, c, o);
        try at(&s, corner, .{ .x = 28, .y = 7 });
    }
    // A round-rect about its centre, to a side's end; a guide's line; a
    // circle's centre to a point beside it.
    {
        var s = try Sketch.init(a);
        defer s.deinit(a);
        const id = try library.addRoundRect(&s, a, .centre, .{ .x0 = 2, .y0 = 2, .x1 = 22, .y1 = 12 }, 2, false);
        const c = of(&s, id).?;
        try dim(&s, a, c, .{ .geom = s.groups.list.items[id].geometry.items[library.RoundRect.right], .role = .start }, 14);
        try at(&s, c, o);
    }
    {
        var s = try Sketch.init(a);
        defer s.deinit(a);
        const line = try root.guide.add(&s, a, o, .{ .x = 42, .y = 7 }, .{});
        try dim(&s, a, .{ .geom = line, .role = .start }, .{ .geom = line, .role = .end }, 40);
        try at(&s, .{ .geom = line, .role = .start }, o);
        try at(&s, .{ .geom = line, .role = .end }, .{ .x = 52, .y = 7 });
        const g = try library.addCircle(&s, a, .{ .x = 100, .y = 0 }, 5, false);
        const p = try s.addPoint(a, .{ .x = 110, .y = 0 }, false);
        try dim(&s, a, .{ .geom = p }, .{ .geom = g, .role = .centre }, 25);
        try at(&s, .{ .geom = g, .role = .centre }, .{ .x = 100, .y = 0 });
        try at(&s, .{ .geom = p }, .{ .x = 125, .y = 0 });
    }
}

test "an origin is no lock: between two, or to something fixed, it moves; one no centre was begun from is any point" {
    const a = testing.allocator;
    var s = try Sketch.init(a);
    defer s.deinit(a);
    const g = try library.addCircle(&s, a, .{ .x = 10, .y = 0 }, 5, false);
    const h = try library.addCircle(&s, a, .{ .x = 30, .y = 0 }, 5, false);
    const c: PointRef = .{ .geom = g, .role = .centre };
    const d: PointRef = .{ .geom = h, .role = .centre };
    try dim(&s, a, c, d, 30);
    try at(&s, c, .{ .x = 5, .y = 0 });
    try at(&s, d, .{ .x = 35, .y = 0 });
    // Both radii kept.
    try testing.expectApproxEqAbs(5, s.vars.items[s.geometry.items[g].kind.circle.r], 1e-9);
    // From the sketch's own origin, which is fixed.
    try dim(&s, a, .{ .geom = root.origin }, c, 20);
    try at(&s, c, .{ .x = 20, .y = 0 });
    try at(&s, d, .{ .x = 50, .y = 0 });
    // Drawn through places on it: shared with the point.
    const k = try library.addCircle(&s, a, .{ .x = 0, .y = 50 }, 5, false);
    s.groups.list.items[s.geometry.items[k].group].through = true;
    try testing.expect(of(&s, s.geometry.items[k].group) == null);
    // Also in a copy, which is what a tool works on.
    var copy = try s.clone(a);
    defer copy.deinit(a);
    try testing.expect(of(&copy, copy.geometry.items[k].group) == null);
    const p = try s.addPoint(a, .{ .x = 10, .y = 50 }, false);
    try dim(&s, a, .{ .geom = k, .role = .centre }, .{ .geom = p }, 20);
    try at(&s, .{ .geom = k, .role = .centre }, .{ .x = -5, .y = 50 });
    // A round-rect by its corners, which came first not known, has none.
    const r = try library.addRoundRect(&s, a, .corners, .{ .x0 = 100, .y0 = 0, .x1 = 120, .y1 = 10 }, 2, false);
    try testing.expect(of(&s, r) == null);
}

test "drawn from a corner, that is the origin: a new size goes the other way" {
    const a = testing.allocator;
    const b: root.geom.Box = .{ .x0 = 10, .y0 = 5, .x1 = 40, .y1 = 25 };
    for (std.enums.values(root.group.Corner)) |c| for (0..3) |which| {
        var s = try Sketch.init(a);
        defer s.deinit(a);
        const id = switch (which) {
            0 => try library.addRect(&s, a, .corners, b, false),
            1 => try library.addRoundRectFrom(&s, a, .corners, b, 3, false, c),
            else => try root.composite.addRect(&s, a, b, 3, 2),
        };
        s.groups.list.items[id].corner = c;
        const o = of(&s, id).?;
        const left = c == .bottom_left or c == .top_left;
        const low = c == .bottom_left or c == .bottom_right;
        const want: Point = .{ .x = if (left) b.x0 else b.x1, .y = if (low) b.y0 else b.y1 };
        try at(&s, o, want);
        // Its far side, held 50 off.
        const m = s.groups.list.items[id].geometry.items;
        const far = switch (which) {
            0 => m[if (left) library.Rect.right else library.Rect.left],
            1 => m[if (left) library.RoundRect.right else library.RoundRect.left],
            else => m[if (left) 3 else 0],
        };
        _ = try s.addConstraint(a, .{ .kind = .{ .line_distance = .{ .p = o, .line = far, .value = 50 } } });
        try testing.expect((try s.solve(a)).solved);
        try at(&s, o, want);
        const p = try s.point(.{ .geom = far, .role = .start });
        try testing.expectApproxEqAbs(if (left) want.x + 50 else want.x - 50, p.x, 1e-6);
        if (which == 2) continue;
        // Its height, as Properties sets it.
        try library.apply(&s, a, a, id, s.groups.list.items[id].paramNamed("h").?.id, 60);
        try at(&s, o, want);
    };
}

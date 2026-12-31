//! What of a shape a window shows: a screen's part of a drawing many times
//! its size. Clipped here in doubles, before anything becomes a pixel, so
//! what a renderer is given is near its screen, where an f32 still holds a
//! place well (Mnemopyx, 2026-12-31: "convert and filter, then send what is
//! actually viewable to be rendered").

const std = @import("std");
const curve = @import("curve.zig");

const Allocator = std.mem.Allocator;
const Box = curve.Box;
const Point = curve.Point;

/// The part of the line from `a` to `b` in `w`, as how far along it it
/// comes in and goes out (0 to 1); null when none of it is.
pub fn part(a: Point, b: Point, w: Box) ?[2]f64 {
    var t: [2]f64 = .{ 0, 1 };
    for ([_][4]f64{ .{ a.x, b.x - a.x, w.x0, w.x1 }, .{ a.y, b.y - a.y, w.y0, w.y1 } }) |s| {
        if (s[1] == 0) {
            if (s[0] < s[2] or s[0] > s[3]) return null;
            continue;
        }
        const t0 = (s[2] - s[0]) / s[1];
        const t1 = (s[3] - s[0]) / s[1];
        t = .{ @max(t[0], @min(t0, t1)), @min(t[1], @max(t0, t1)) };
    }
    return if (t[0] <= t[1]) t else null;
}

pub fn along(a: Point, b: Point, t: f64) Point {
    if (t <= 0) return a;
    if (t >= 1) return b;
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

pub const Runs = struct {
    /// All of it is in the window: drawn as it is.
    whole: bool = false,
    /// Else the runs of it that are, each open.
    runs: []const []const Point = &.{},
};

/// What of a polyline (`closed`: its last point joined to its first) is in
/// `w`: each run cut where it crosses the window's edge.
pub fn runs(a: Allocator, pts: []const Point, closed: bool, w: Box) Allocator.Error!Runs {
    if (pts.len < 2) return .{};
    var own: Box = .empty;
    for (pts) |p| own = own.addPoint(p);
    if (own.x0 >= w.x0 and own.y0 >= w.y0 and own.x1 <= w.x1 and own.y1 <= w.y1) return .{ .whole = true };
    if (!(own.x0 <= w.x1 and own.x1 >= w.x0 and own.y0 <= w.y1 and own.y1 >= w.y0)) return .{};
    const n = pts.len;
    // A closed one from a point outside, so that no run goes past its start.
    const from = if (closed) for (pts, 0..) |p, i| {
        if (!within(p, w)) break i;
    } else 0 else 0;
    var out: std.ArrayList([]const Point) = .empty;
    var now: std.ArrayList(Point) = .empty;
    for (0..if (closed) n else n - 1) |k| {
        const p = pts[(from + k) % n];
        const q = pts[(from + k + 1) % n];
        const t = part(p, q, w) orelse {
            if (now.items.len > 1) try out.append(a, try now.toOwnedSlice(a));
            now.clearRetainingCapacity();
            continue;
        };
        if (now.items.len == 0 or t[0] > 0) {
            if (now.items.len > 1) try out.append(a, try now.toOwnedSlice(a));
            now.clearRetainingCapacity();
            try now.append(a, along(p, q, t[0]));
        }
        try now.append(a, along(p, q, t[1]));
        if (t[1] < 1) {
            try out.append(a, try now.toOwnedSlice(a));
            now.clearRetainingCapacity();
        }
    }
    if (now.items.len > 1) try out.append(a, now.items);
    return .{ .runs = out.items };
}

pub fn within(p: Point, w: Box) bool {
    return p.x >= w.x0 and p.x <= w.x1 and p.y >= w.y0 and p.y <= w.y1;
}

/// The part of convex polygon `pts` in `w`: a convex polygon, empty when
/// none of it is.
pub fn convex(a: Allocator, pts: []const Point, w: Box) Allocator.Error![]const Point {
    var from = try std.ArrayList(Point).initCapacity(a, pts.len + 4);
    from.appendSliceAssumeCapacity(pts);
    for (0..4) |side| {
        var to = try std.ArrayList(Point).initCapacity(a, from.items.len + 1);
        for (from.items, 0..) |q, i| {
            const p = from.items[(i + from.items.len - 1) % from.items.len];
            const dp = depth(p, side, w);
            const dq = depth(q, side, w);
            if ((dp < 0) != (dq < 0)) {
                var x = along(p, q, dp / (dp - dq));
                // Exactly on the edge.
                switch (side) {
                    0 => x.x = w.x0,
                    1 => x.x = w.x1,
                    2 => x.y = w.y0,
                    else => x.y = w.y1,
                }
                try to.append(a, x);
            }
            if (dq >= 0) try to.append(a, q);
        }
        from = to;
        if (from.items.len < 3) return &.{};
    }
    return from.items;
}

/// How far in from the window's `side` `p` is.
fn depth(p: Point, side: usize, w: Box) f64 {
    return switch (side) {
        0 => p.x - w.x0,
        1 => w.x1 - p.x,
        2 => p.y - w.y0,
        else => w.y1 - p.y,
    };
}

test "a line's part in a window, and a polyline's runs" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const w: Box = .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 };
    try std.testing.expectEqual(null, part(.{ .x = -5, .y = 8 }, .{ .x = 2, .y = 20 }, w));
    const t = part(.{ .x = -1e14, .y = 5 }, .{ .x = 1e14, .y = 5 }, w).?;
    try std.testing.expect(t[0] <= t[1]);
    // In, out over the right, back in.
    const z = [_]Point{ .{ .x = 5, .y = 2 }, .{ .x = 20, .y = 2 }, .{ .x = 20, .y = 6 }, .{ .x = 5, .y = 6 }, .{ .x = 5, .y = 5 } };
    const open = try runs(a, &z, false, w);
    try std.testing.expectEqual(2, open.runs.len);
    try std.testing.expectEqualDeep(&[_]Point{ .{ .x = 5, .y = 2 }, .{ .x = 10, .y = 2 } }, open.runs[0]);
    try std.testing.expectEqual(3, open.runs[1].len);
    // Closed, it goes round its start in one run.
    const ring = try runs(a, &z, true, w);
    try std.testing.expectEqual(1, ring.runs.len);
    try std.testing.expectEqual(5, ring.runs[0].len);
    try std.testing.expect((try runs(a, z[4..] ++ z[3..4], false, w)).whole);
    // Off it altogether, though its box is not.
    try std.testing.expectEqual(0, (try runs(a, &.{ .{ .x = -9, .y = 5 }, .{ .x = 5, .y = 30 } }, false, w)).runs.len);
}

test "a convex polygon's part in a window" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const w: Box = .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 };
    // Round all of it, from a million million away.
    const big = [_]Point{ .{ .x = -1e12, .y = -1e12 }, .{ .x = 1e12, .y = -1e12 }, .{ .x = 0, .y = 1e12 } };
    const all = try convex(a, &big, w);
    var s: f64 = 0;
    for (all, 0..) |p, i| s += p.cross(all[(i + 1) % all.len]) / 2;
    try std.testing.expectApproxEqAbs(100, s, 1e-9);
    try std.testing.expectEqual(0, (try convex(a, &.{ .{ .x = 11, .y = 0 }, .{ .x = 30, .y = 0 }, .{ .x = 20, .y = 9 } }, w)).len);
}

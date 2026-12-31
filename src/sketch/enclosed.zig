//! Which curves of a sketch bound an area for certain (the owner,
//! 2026-11-29: guaranteed path-enclosed regions get a path colour, as
//! eligible for fill and containment): those on a closed path whose
//! joins are held by constraints, not ends that only happen to meet. A
//! full circle or ellipse is closed on its own; open curves join where
//! their ends are coincident, or where a point held on a curve (an end,
//! or a crossing's point) splits it. A curve is enclosing when a piece of
//! it lies on a cycle of that graph (no bridge). Macro objects' curves,
//! infinite lines and rays take no part.

const std = @import("std");
const Allocator = std.mem.Allocator;
const root = @import("root.zig");
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const PointRef = root.PointRef;

/// Per geometry: whether it bounds an area for certain. Caller frees.
pub fn curves(s: *const Sketch, a: Allocator) Allocator.Error![]bool {
    const n = s.geometry.items.len;
    const out = try a.alloc(bool, n);
    @memset(out, false);
    var arena_state: std.heap.ArenaAllocator = .init(a);
    defer arena_state.deinit();
    const ar = arena_state.allocator();

    // Nodes: every point ref met, merged across coincident constraints.
    var ids: std.AutoHashMapUnmanaged(PointRef, u32) = .empty;
    var parent: std.ArrayList(u32) = .empty;
    const Uf = struct {
        fn find(p: []u32, x: u32) u32 {
            var r = x;
            while (p[r] != r) r = p[r];
            var y = x;
            while (p[y] != r) {
                const nx = p[y];
                p[y] = r;
                y = nx;
            }
            return r;
        }
    };
    const node = struct {
        fn of(al: Allocator, m: *std.AutoHashMapUnmanaged(PointRef, u32), par: *std.ArrayList(u32), r: PointRef) Allocator.Error!u32 {
            const gop = try m.getOrPut(al, r);
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(par.items.len);
                try par.append(al, @intCast(par.items.len));
            }
            return gop.value_ptr.*;
        }
    }.of;

    const Ends = struct { a: PointRef, b: PointRef };
    const ends = try ar.alloc(?Ends, n);
    for (s.geometry.items, 0..) |g, gi| {
        ends[gi] = null;
        if (g.removed or g.reference or gi < 3) continue;
        const id: GeomId = @intCast(gi);
        switch (g.kind) {
            .circle => out[gi] = true,
            .ellipse => |e| if (e.ends == null) {
                out[gi] = true;
            } else {
                ends[gi] = .{ .a = .{ .geom = id, .role = .start }, .b = .{ .geom = id, .role = .end } };
            },
            .segment, .arc, .bezier => ends[gi] = .{ .a = .{ .geom = id, .role = .start }, .b = .{ .geom = id, .role = .end } },
            else => {},
        }
        if (ends[gi]) |e| {
            _ = try node(ar, &ids, &parent, e.a);
            _ = try node(ar, &ids, &parent, e.b);
        }
    }
    // Points held on curves, by curve.
    var on: std.ArrayList(struct {
        pub const _fields = .{ .curve = .{ .index_of = root.Geometry } };
        curve: GeomId,
        p: PointRef,
    }) = .empty;
    for (s.constraints.items) |c| switch (c.kind) {
        .coincident => |pq| {
            const x = try node(ar, &ids, &parent, pq[0]);
            const y = try node(ar, &ids, &parent, pq[1]);
            const rx = Uf.find(parent.items, x);
            const ry = Uf.find(parent.items, y);
            if (rx != ry) parent.items[rx] = ry;
        },
        .point_on => |po| if (po.on < n and ends[po.on] != null and po.part.isWhole()) {
            _ = try node(ar, &ids, &parent, po.p);
            try on.append(ar, .{ .curve = po.on, .p = po.p });
        },
        else => {},
    };

    // A symmetry's originals and copies join where their ends meet (on its
    // axis, from one turn to the next): what holds one holds them all.
    for (s.symmetries.items) |y| {
        if (y.removed) continue;
        var met: std.ArrayList(struct { p: @import("geom.zig").Point, n: u32 }) = .empty;
        for (0..y.members.items.len + y.images.items.len) |i| {
            // A linked copy is one apart from its group.
            if (y.linked != null and i < y.members.items.len) continue;
            const g = if (i < y.members.items.len) y.members.items[i] else y.images.items[i - y.members.items.len].g;
            if (g >= n) continue;
            const e = ends[g] orelse continue;
            for ([_]PointRef{ e.a, e.b }) |r| {
                const p = s.point(r) catch continue;
                const x = try node(ar, &ids, &parent, r);
                for (met.items) |m| {
                    if (std.math.hypot(m.p.x - p.x, m.p.y - p.y) >= 1e-7) continue;
                    const rx = Uf.find(parent.items, x);
                    const ry = Uf.find(parent.items, m.n);
                    if (rx != ry) parent.items[rx] = ry;
                    break;
                } else try met.append(ar, .{ .p = p, .n = x });
            }
        }
    }

    // An offset's parallels join where their originals do.
    for (s.offsets.items) |y| if (!y.removed) for (y.members.items, 0..) |m, i| {
        const next = root.offset.joined(s, y, i) orelse continue;
        const x = try node(ar, &ids, &parent, .{ .geom = m.g, .role = if (m.back) .start else .end });
        const z = try node(ar, &ids, &parent, .{ .geom = next.g, .role = if (next.back) .end else .start });
        const rx = Uf.find(parent.items, x);
        const rz = Uf.find(parent.items, z);
        if (rx != rz) parent.items[rx] = rz;
    };

    // Edges: each open curve, split at the points held on it (ordered by
    // distance from its start).
    const Edge = struct { u: u32, v: u32, curve: GeomId };
    var edges: std.ArrayList(Edge) = .empty;
    var stops: std.ArrayList(struct { d: f64, n: u32 }) = .empty;
    for (ends, 0..) |maybe, gi| {
        const e = maybe orelse continue;
        stops.clearRetainingCapacity();
        const p0 = s.point(e.a) catch continue;
        for (on.items) |h| if (h.curve == gi) {
            const q = s.point(h.p) catch continue;
            try stops.append(ar, .{ .d = std.math.hypot(q.x - p0.x, q.y - p0.y), .n = Uf.find(parent.items, ids.get(h.p).?) });
        };
        std.mem.sort(@TypeOf(stops.items[0]), stops.items, {}, struct {
            fn lt(_: void, x: @TypeOf(stops.items[0]), y: @TypeOf(stops.items[0])) bool {
                return x.d < y.d;
            }
        }.lt);
        var prev = Uf.find(parent.items, ids.get(e.a).?);
        for (stops.items) |st| {
            try edges.append(ar, .{ .u = prev, .v = st.n, .curve = @intCast(gi) });
            prev = st.n;
        }
        try edges.append(ar, .{ .u = prev, .v = Uf.find(parent.items, ids.get(e.b).?), .curve = @intCast(gi) });
    }

    // Bridges (Tarjan, iterative): an edge on no cycle.
    const nn = parent.items.len;
    var adj = try ar.alloc(std.ArrayList(u32), nn);
    for (adj) |*l| l.* = .empty;
    for (edges.items, 0..) |e, ei| {
        if (e.u == e.v) {
            out[e.curve] = true; // a loop on its own
            continue;
        }
        try adj[e.u].append(ar, @intCast(ei));
        try adj[e.v].append(ar, @intCast(ei));
    }
    const disc = try ar.alloc(u32, nn);
    const low = try ar.alloc(u32, nn);
    @memset(disc, 0);
    var time: u32 = 0;
    const Frame = struct { v: u32, via: ?u32, k: usize };
    var stack: std.ArrayList(Frame) = .empty;
    for (0..nn) |start| {
        if (disc[start] != 0 or adj[start].items.len == 0) continue;
        time += 1;
        disc[start] = time;
        low[start] = time;
        try stack.append(ar, .{ .v = @intCast(start), .via = null, .k = 0 });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.k < adj[top.v].items.len) {
                const ei = adj[top.v].items[top.k];
                top.k += 1;
                if (top.via != null and top.via.? == ei) continue;
                const e = edges.items[ei];
                const w = if (e.u == top.v) e.v else e.u;
                if (disc[w] == 0) {
                    time += 1;
                    disc[w] = time;
                    low[w] = time;
                    try stack.append(ar, .{ .v = w, .via = ei, .k = 0 });
                } else {
                    // An edge back to a node met already: on a cycle.
                    low[top.v] = @min(low[top.v], disc[w]);
                    out[e.curve] = true;
                }
            } else {
                const done = stack.pop().?;
                if (stack.items.len > 0) {
                    const up = stack.items[stack.items.len - 1].v;
                    low[up] = @min(low[up], low[done.v]);
                    // Not a bridge: the edge in lies on a cycle.
                    if (low[done.v] <= disc[up]) out[edges.items[done.via.?].curve] = true;
                }
            }
        }
    }
    return out;
}

test "a closed polyline encloses, a stub off it does not" {
    const t = std.testing;
    var s: Sketch = try .init(t.allocator);
    defer s.deinit(t.allocator);
    const P = @import("geom.zig").Point;
    const pts = [_]P{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } };
    var g: [4]GeomId = undefined;
    for (0..4) |i| g[i] = try s.addSegment(t.allocator, pts[i], pts[(i + 1) % 4], false);
    for (0..3) |i| _ = try s.addConstraint(t.allocator, .{ .kind = .{ .coincident = .{ .{ .geom = g[i], .role = .end }, .{ .geom = g[i + 1], .role = .start } } } });
    var r = try curves(&s, t.allocator);
    try t.expect(!r[g[0]]);
    t.allocator.free(r);
    _ = try s.addConstraint(t.allocator, .{ .kind = .{ .coincident = .{ .{ .geom = g[3], .role = .end }, .{ .geom = g[0], .role = .start } } } });
    const stub = try s.addSegment(t.allocator, .{ .x = 5, .y = 0 }, .{ .x = 5, .y = -5 }, false);
    _ = try s.addConstraint(t.allocator, .{ .kind = .{ .point_on = .{ .p = .{ .geom = stub, .role = .start }, .on = g[0] } } });
    r = try curves(&s, t.allocator);
    defer t.allocator.free(r);
    for (g) |x| try t.expect(r[x]);
    try t.expect(!r[stub]);
}

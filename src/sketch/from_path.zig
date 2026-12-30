//! A topology builder's path (`topo.builder.Path`) drawn into a sketch
//! (the owner, 2026-12-07: edges keep how they were drawn, values stay
//! driving). Each drawing step becomes one curve, drawn the way the step
//! says (a line a segment, an arc by its centre, three points or a tangent
//! an arc of that kind, a cubic a Bézier); consecutive curves are held
//! together at their shared ends, a tangent arc smooth where it leaves the
//! curve before it. The constraints the builder recorded become the
//! sketch's own, so its solver holds them, and a value given as an
//! expression keeps its text (the caller's `Texts`) as its dimension's
//! expression: changing what it names changes the sketch on its next solve.

const std = @import("std");
const topo = @import("zparades_2d");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Sketch = root.Sketch;
const GeomId = root.GeomId;
const geometry = root.geometry;
const PointRef = geometry.PointRef;
const builder = topo.builder;

/// The text an expression is written as in the sketch (its parameter's
/// name, or the expression itself), for dimensions driven by it.
pub const Texts = struct {
    ctx: ?*const anyopaque = null,
    text: ?*const fn (ctx: ?*const anyopaque, id: builder.ExprId) ?[]const u8 = null,

    pub const none: Texts = .{};

    fn of(t: Texts, v: builder.Value) []const u8 {
        return switch (v) {
            .num => "",
            .expr => |id| if (t.text) |f| f(t.ctx, id) orelse "" else "",
        };
    }
};

pub const Error = root.Error || builder.Error;

/// Draws `path` into `s` (its lists in `a`), its values from `r` now;
/// `scratch` for working space. Returns each step's curve (null for the
/// start and a close that drew nothing), in `scratch`. Does not solve.
pub fn addPath(s: *Sketch, a: Allocator, scratch: Allocator, path: builder.Path, r: builder.Resolver, texts: Texts) Error![]?GeomId {
    var arena: std.heap.ArenaAllocator = .init(scratch);
    defer arena.deinit();
    const w = try path.wire(arena.allocator(), r);
    const by_step = try scratch.alloc(?GeomId, path.steps.len);
    errdefer scratch.free(by_step);
    @memset(by_step, null);
    const n = w.segments.len;
    const starts = try arena.allocator().alloc(PointRef, n);
    const ends = try arena.allocator().alloc(PointRef, n);
    for (w.segments, 0..) |seg, k| {
        const step = w.names.?[k].key - path.key;
        const g: GeomId = switch (seg) {
            .line => |q| try s.addSegment(a, q[0], q[1], false),
            .cubic => |q| try s.addBezier(a, q[0], q[1], q[2], q[3], false),
            .arc => |ar| blk: {
                if (!ar.isCircle()) return error.WrongKind;
                const by: geometry.ArcBy = switch (path.steps[step]) {
                    .arc_three => .three_points,
                    .arc_tangent => .tangent,
                    else => .centre,
                };
                const through: ?topo.Point = if (by == .three_points) try path.steps[step].arc_three.through.get(r) else null;
                // A sketch's arc runs anticlockwise from its start.
                const p0, const p1 = if (ar.ccw()) .{ ar.ends[0], ar.ends[1] } else .{ ar.ends[1], ar.ends[0] };
                break :blk try s.addArcBy(a, ar.c, p0, p1, by, through, false);
            },
            else => return error.WrongKind,
        };
        const flip = seg == .arc and !seg.arc.ccw();
        starts[k] = .{ .geom = g, .role = if (flip) .end else .start };
        ends[k] = .{ .geom = g, .role = if (flip) .start else .end };
        by_step[step] = g;
    }
    // Joined end to start, and round to the first when it comes back.
    for (1..n) |k| try join(s, a, ends[k - 1], starts[k], path.steps[w.names.?[k].key - path.key] == .arc_tangent);
    if (n > 1 and w.segments[n - 1].end().eql(w.segments[0].start())) try join(s, a, ends[n - 1], starts[0], false);

    for (path.constraints) |c| {
        const kind: @FieldType(geometry.Constraint, "kind") = switch (c) {
            .horizontal => |i| .{ .horizontal = .{ .geom = try curve(by_step, i) } },
            .vertical => |i| .{ .vertical = .{ .geom = try curve(by_step, i) } },
            .parallel => |p| .{ .parallel = .{ .a = try curve(by_step, p[0]), .b = try curve(by_step, p[1]) } },
            .perpendicular => |p| .{ .perpendicular = .{ .a = try curve(by_step, p[0]), .b = try curve(by_step, p[1]) } },
            .equal_length => |p| .{ .equal = .{ .a = try curve(by_step, p[0]), .b = try curve(by_step, p[1]) } },
            .tangent => |p| blk: {
                // Two curves meeting end to start: a smooth joint (a
                // tangency there would be a double root).
                const k0 = indexOf(by_step, w, path, p[0]) orelse return error.NoSuchGeometry;
                const k1 = indexOf(by_step, w, path, p[1]) orelse return error.NoSuchGeometry;
                if (k1 == k0 + 1) break :blk .{ .joint_angle = .{ .a = ends[k0], .b = starts[k1] } };
                if (k0 == k1 + 1) break :blk .{ .joint_angle = .{ .a = ends[k1], .b = starts[k0] } };
                break :blk .{ .tangent = .{ .a = by_step[p[0]].?, .b = by_step[p[1]].? } };
            },
            .length => |l| .{ .distance = .{ .a = .{ .geom = try curve(by_step, l.edge), .role = .start }, .b = .{ .geom = try curve(by_step, l.edge), .role = .end }, .value = try l.value.get(r) } },
            .radius => |l| .{ .radius = .{ .g = try curve(by_step, l.edge), .value = try l.value.get(r) } },
        };
        const text = switch (c) {
            .length => |l| texts.of(l.value),
            .radius => |l| texts.of(l.value),
            else => "",
        };
        _ = try s.addConstraint(a, .{ .kind = kind, .expr = try a.dupe(u8, text) });
    }
    return by_step;
}

fn curve(by_step: []const ?GeomId, step: u32) error{NoSuchGeometry}!GeomId {
    if (step >= by_step.len) return error.NoSuchGeometry;
    return by_step[step] orelse error.NoSuchGeometry;
}

fn indexOf(by_step: []const ?GeomId, w: topo.Wire, path: builder.Path, step: u32) ?usize {
    if (step >= by_step.len or by_step[step] == null) return null;
    for (w.names.?, 0..) |nm, k| if (nm.key - path.key == step) return k;
    return null;
}

fn join(s: *Sketch, a: Allocator, p: PointRef, q: PointRef, smooth: bool) Error!void {
    _ = try s.addConstraint(a, .{ .kind = .{ .coincident = .{ p, q } } });
    if (smooth) _ = try s.addConstraint(a, .{ .kind = .{ .joint_angle = .{ .a = p, .b = q } } });
}

test "from path: a builder's path drawn into a sketch, its recorded constraints and expressions held by the solver" {
    @import("zparades_constraint").test_reader.use();
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Sketch.init(a);
    try s.setParam(a, "w", "20");
    // A slot: across, a half circle up, back, a half circle down; its
    // width the expression `w`.
    var b: topo.Builder = .init(a, 100);
    const w_id: builder.ExprId = @fromBackingInt(@intCast(0));
    _ = b.moveTo(.at(0, 0)).lineTo(.{ .x = .ref(w_id), .y = .of(0) });
    const bottom = b.last();
    _ = b.tangentArcTo(.{ .x = .ref(w_id), .y = .of(10) });
    _ = b.lineTo(.at(0, 10));
    _ = b.tangentArcTo(.at(0, 0));
    _ = b.constrain(.{ .horizontal = bottom });
    _ = b.constrain(.{ .length = .{ .edge = bottom, .value = .ref(w_id) } });
    const Vals = struct {
        fn lookup(_: ?*const anyopaque, _: builder.ExprId) ?f64 {
            return 20;
        }
        fn text(_: ?*const anyopaque, _: builder.ExprId) ?[]const u8 {
            return "w";
        }
    };
    const path = try b.path();
    const geoms = try addPath(&s, a, t.allocator, path, .{ .lookup = Vals.lookup }, .{ .text = Vals.text });
    defer t.allocator.free(geoms);
    try t.expect(geoms[0] == null);
    for (geoms[1..]) |g| try t.expect(g != null);
    try t.expectEqual(geometry.ArcBy.tangent, s.geometry.items[geoms[2].?].kind.arc.by);
    _ = try s.solve(t.allocator);
    const st = s.store();
    const p0 = try st.point(.{ .geom = geoms[1].?, .role = .start });
    const p1 = try st.point(.{ .geom = geoms[1].?, .role = .end });
    try t.expectApproxEqAbs(20, p1.x - p0.x, 1e-9);
    // The parameter changes: the bottom follows, the slot stays joined.
    try s.setParam(a, "w", "30");
    _ = try s.solve(t.allocator);
    const q0 = try s.store().point(.{ .geom = geoms[1].?, .role = .start });
    const q1 = try s.store().point(.{ .geom = geoms[1].?, .role = .end });
    try t.expectApproxEqAbs(30, @abs(q1.x - q0.x), 1e-6);
    try t.expectApproxEqAbs(q0.y, q1.y, 1e-9);
    const arc_start = try s.store().point(.{ .geom = geoms[2].?, .role = .start });
    try t.expectApproxEqAbs(q1.x, arc_start.x, 1e-6);
}

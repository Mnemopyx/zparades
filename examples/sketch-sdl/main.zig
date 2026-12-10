//! A parametric sketch driven live: a plate with a hole and a lever.
//!
//! The sketch is held by constraints only (coincident corners, horizontal
//! and vertical sides, distances, an angle, radii), and its dimensions are
//! expressions over two parameters:
//!
//!     w   the plate's width (mm)          Left / Right, or w=<mm> to start
//!     a   the lever's angle (degrees)     Up / Down, a drag of the lever's tip, or a=<deg>
//!     h = w / 2                           the plate's height and the lever's length
//!
//! The hole sits at the plate's middle with radius h / 4; the lever starts
//! at the plate's top-right corner, h long, at a to the horizontal, with a
//! round boss of radius h / 6 at its tip. Each change sets a parameter and
//! solves the sketch again; the window draws what the sketch outputs.
//! R resets, Escape quits.

const std = @import("std");
const zp = @import("zparades");
const sk = @import("zparades_sketch");
const c = @import("sdl");

const Point = zp.Point;
const Sketch = sk.Sketch;

/// The sketch and what the window needs of it.
const Model = struct {
    arena: std.heap.ArenaAllocator,
    s: Sketch,
    w: f64,
    a: f64,
    /// The lever: from the plate's top-right corner.
    lever: sk.GeomId,
    solved: bool = false,
    dof: usize = 0,

    fn init(gpa: std.mem.Allocator, w: f64, a: f64) !Model {
        var m: Model = .{ .arena = .init(gpa), .s = undefined, .w = w, .a = a, .lever = 0 };
        const ar = m.arena.allocator();
        m.s = try Sketch.init(ar);
        const s = &m.s;

        // Drawn roughly, as a person would; the constraints put it right.
        const b = try s.addSegment(ar, pt(0.5, -0.4), pt(58, 0.6), false);
        const r = try s.addSegment(ar, pt(58.4, 0.2), pt(59.6, 31), false);
        const t = try s.addSegment(ar, pt(59.2, 29.5), pt(0.3, 30.4), false);
        const l = try s.addSegment(ar, pt(-0.6, 30.1), pt(0.2, 0.7), false);
        const sides = [4]sk.GeomId{ b, r, t, l };
        for (0..4) |i| _ = try s.addConstraint(ar, .{ .kind = .{ .coincident = .{ end(sides[i]), start(sides[(i + 1) % 4]) } } });
        _ = try s.addConstraint(ar, .{ .kind = .{ .horizontal = .{ .geom = b } } });
        _ = try s.addConstraint(ar, .{ .kind = .{ .horizontal = .{ .geom = t } } });
        _ = try s.addConstraint(ar, .{ .kind = .{ .vertical = .{ .geom = r } } });
        _ = try s.addConstraint(ar, .{ .kind = .{ .vertical = .{ .geom = l } } });
        _ = try s.addConstraint(ar, .{ .kind = .{ .coincident = .{ start(b), .{ .geom = sk.origin } } } });

        // The parameters, and the dimensions as expressions over them.
        try m.setParams();
        try s.setParam(ar, "h", "w / 2");
        try dim(s, ar, .{ .distance_x = .{ .a = start(b), .b = end(b), .value = w } }, "w");
        try dim(s, ar, .{ .distance_y = .{ .a = start(r), .b = end(r), .value = w / 2 } }, "h");

        // The hole: at the middle, a quarter of the height in radius.
        const hole = try s.addCircle(ar, pt(29, 16), 7, false);
        try dim(s, ar, .{ .distance_x = .{ .a = .{ .geom = sk.origin }, .b = centre(hole), .value = w / 2 } }, "w / 2");
        try dim(s, ar, .{ .distance_y = .{ .a = .{ .geom = sk.origin }, .b = centre(hole), .value = w / 4 } }, "h / 2");
        try dim(s, ar, .{ .radius = .{ .g = hole, .value = w / 8 } }, "h / 4");

        // The lever: from the top-right corner, h long, at angle a.
        const lever = try s.addSegment(ar, pt(60, 30), pt(84, 46), false);
        _ = try s.addConstraint(ar, .{ .kind = .{ .coincident = .{ start(lever), end(r) } } });
        try dim(s, ar, .{ .distance = .{ .a = start(lever), .b = end(lever), .value = w / 2 } }, "h");
        try dim(s, ar, .{ .angle = .{ .a = sk.h_axis, .b = lever, .value = std.math.degreesToRadians(a) } }, "a");
        m.lever = lever;

        // A boss at its tip.
        const boss = try s.addCircle(ar, pt(85, 47), 4, false);
        _ = try s.addConstraint(ar, .{ .kind = .{ .coincident = .{ centre(boss), end(lever) } } });
        try dim(s, ar, .{ .radius = .{ .g = boss, .value = w / 12 } }, "h / 6");

        try m.solve(gpa);
        return m;
    }

    fn deinit(m: *Model) void {
        m.arena.deinit();
    }

    fn setParams(m: *Model) !void {
        const ar = m.arena.allocator();
        var buf: [32]u8 = undefined;
        try m.s.setParam(ar, "w", try std.mem.print(&buf, "{d}", .{m.w}));
        try m.s.setParam(ar, "a", try std.mem.print(&buf, "{d}", .{m.a}));
    }

    /// Sets the parameters and solves again; a value the sketch cannot take
    /// is refused, the last good one kept.
    fn drive(m: *Model, gpa: std.mem.Allocator, w: f64, a: f64) !void {
        const was = .{ m.w, m.a };
        m.w = std.math.clamp(w, 10, 400);
        m.a = @mod(a + 180, 360) - 180;
        try m.setParams();
        try m.solve(gpa);
        if (!m.solved) {
            m.w, m.a = was;
            try m.setParams();
            try m.solve(gpa);
        }
    }

    fn solve(m: *Model, gpa: std.mem.Allocator) !void {
        const res = try m.s.solve(gpa);
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const an = try m.s.analyse(gpa, scratch.allocator());
        m.solved = res.solved;
        m.dof = an.dof;
    }

    fn corner(m: *const Model) Point {
        return m.s.point(start(m.lever)) catch .{ .x = 0, .y = 0 };
    }
};

fn pt(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
}
fn start(g: sk.GeomId) sk.PointRef {
    return .{ .geom = g, .role = .start };
}
fn end(g: sk.GeomId) sk.PointRef {
    return .{ .geom = g, .role = .end };
}
fn centre(g: sk.GeomId) sk.PointRef {
    return .{ .geom = g, .role = .centre };
}

/// A driving dimension whose value is the expression `text`.
fn dim(s: *Sketch, a: std.mem.Allocator, kind: @FieldType(sk.Constraint, "kind"), expression: []const u8) !void {
    const id = try s.addConstraint(a, .{ .kind = kind });
    try s.setExpr(a, id, expression);
}

const Frame = struct { min: Point, max: Point };

/// Sketch millimetres to window pixels: y up in the sketch, down on screen.
const View = struct {
    scale: f64,
    ox: f64,
    oy: f64,

    fn fit(box: Frame, w: f64, h: f64, top: f64) View {
        const margin = 60.0;
        const bw = @max(box.max.x - box.min.x, 1);
        const bh = @max(box.max.y - box.min.y, 1);
        const scale = @min((w - 2 * margin) / bw, (h - top - 2 * margin) / bh);
        return .{
            .scale = scale,
            .ox = w / 2 - (box.min.x + box.max.x) / 2 * scale,
            .oy = top + (h - top) / 2 + (box.min.y + box.max.y) / 2 * scale,
        };
    }
    fn to(v: View, p: Point) c.SDL_FPoint {
        return .{ .x = @floatCast(v.ox + p.x * v.scale), .y = @floatCast(v.oy - p.y * v.scale) };
    }
    fn from(v: View, x: f64, y: f64) Point {
        return .{ .x = (x - v.ox) / v.scale, .y = (v.oy - y) / v.scale };
    }
};

/// The frame the view is fitted to: the plate and the lever at their
/// largest reach for width `w`. The view keeps its scale while the sketch
/// fits, so a change of width shows as one.
fn frameOf(w: f64) Frame {
    const h = w / 2;
    const reach = h + h / 6;
    return .{ .min = pt(-reach * 0.2, -reach), .max = pt(w + reach, h + reach) };
}

fn drawSketch(gpa: std.mem.Allocator, ren: *c.SDL_Renderer, m: *const Model, v: View) !void {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const segs = try m.s.physical(scratch.allocator());
    var pts: std.ArrayList(c.SDL_FPoint) = .empty;
    for (segs) |seg| {
        pts.clearRetainingCapacity();
        const n: usize = if (seg == .line) 1 else 48;
        for (0..n + 1) |i| try pts.append(scratch.allocator(), v.to(seg.at(@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)))));
        // A 2 px line: the polyline and its copies a pixel aside.
        for ([_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |d| {
            for (pts.items) |*p| {
                p.x += d[0];
                p.y += d[1];
            }
            _ = c.SDL_RenderLines(ren, pts.items.ptr, @intCast(pts.items.len));
            for (pts.items) |*p| {
                p.x -= d[0];
                p.y -= d[1];
            }
        }
    }
}

fn text(ren: *c.SDL_Renderer, x: f32, y: f32, scale: f32, comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const s = std.mem.printSentinel(&buf, fmt, args, 0) catch return;
    _ = c.SDL_SetRenderScale(ren, scale, scale);
    _ = c.SDL_RenderDebugText(ren, x / scale, y / scale, s.ptr);
    _ = c.SDL_SetRenderScale(ren, 1, 1);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var w: f64 = 60;
    var a: f64 = 30;
    var shot: ?[:0]const u8 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "w=")) w = try std.fmt.parseFloat(f64, arg[2..]);
        if (std.mem.startsWith(u8, arg, "a=")) a = try std.fmt.parseFloat(f64, arg[2..]);
        // shot=<file.bmp>: draw one frame into that file and quit.
        if (std.mem.startsWith(u8, arg, "shot=")) shot = arg[5..];
    }

    var m = try Model.init(gpa, w, a);
    defer m.deinit();

    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.SdlInit;
    defer c.SDL_Quit();
    var win: ?*c.SDL_Window = null;
    var ren: ?*c.SDL_Renderer = null;
    if (!c.SDL_CreateWindowAndRenderer("zparades: a parametric sketch", 1200, 800, c.SDL_WINDOW_RESIZABLE | c.SDL_WINDOW_HIGH_PIXEL_DENSITY, &win, &ren)) return error.SdlWindow;
    defer c.SDL_DestroyWindow(win);
    defer c.SDL_DestroyRenderer(ren);
    _ = c.SDL_SetRenderVSync(ren, 1);

    var dragging = false;
    // The width the view is fitted for: grows when the sketch outgrows it.
    var fit_w = @max(m.w, 60) * 1.6;
    var running = true;
    while (running) {
        var ow: c_int = 0;
        var oh: c_int = 0;
        _ = c.SDL_GetCurrentRenderOutputSize(ren, &ow, &oh);
        const density: f64 = c.SDL_GetWindowPixelDensity(win);
        const top = 90 * density;
        if (m.w > fit_w or m.w < fit_w / 4) fit_w = m.w * 1.6;
        const v = View.fit(frameOf(fit_w), @floatFromInt(ow), @floatFromInt(oh), top);

        var ev: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&ev)) {
            switch (ev.type) {
                c.SDL_EVENT_QUIT => running = false,
                c.SDL_EVENT_KEY_DOWN => {
                    const fine = (ev.key.mod & c.SDL_KMOD_SHIFT) != 0;
                    const dw: f64 = if (fine) 0.5 else 5;
                    const da: f64 = if (fine) 1 else 5;
                    switch (ev.key.key) {
                        c.SDLK_ESCAPE, c.SDLK_Q => running = false,
                        c.SDLK_LEFT => try m.drive(gpa, m.w - dw, m.a),
                        c.SDLK_RIGHT => try m.drive(gpa, m.w + dw, m.a),
                        c.SDLK_UP => try m.drive(gpa, m.w, m.a + da),
                        c.SDLK_DOWN => try m.drive(gpa, m.w, m.a - da),
                        c.SDLK_R => try m.drive(gpa, 60, 30),
                        else => {},
                    }
                },
                c.SDL_EVENT_MOUSE_BUTTON_DOWN => dragging = true,
                c.SDL_EVENT_MOUSE_BUTTON_UP => dragging = false,
                c.SDL_EVENT_MOUSE_MOTION => if (dragging) {
                    // The lever turns to point at the pointer: a sets the angle.
                    const p = v.from(ev.motion.x * density, ev.motion.y * density);
                    const o = m.corner();
                    try m.drive(gpa, m.w, std.math.radiansToDegrees(std.math.atan2(p.y - o.y, p.x - o.x)));
                },
                else => {},
            }
        }

        _ = c.SDL_SetRenderDrawColor(ren, 246, 244, 238, 255);
        _ = c.SDL_RenderClear(ren);
        // The sketch's origin and axes, faint.
        _ = c.SDL_SetRenderDrawColor(ren, 205, 200, 190, 255);
        const o = v.to(pt(0, 0));
        _ = c.SDL_RenderLine(ren, 0, o.y, @floatFromInt(ow), o.y);
        _ = c.SDL_RenderLine(ren, o.x, @floatCast(top), o.x, @floatFromInt(oh));
        _ = c.SDL_SetRenderDrawColor(ren, 40, 70, 130, 255);
        try drawSketch(gpa, ren.?, &m, v);

        const ts: f32 = @floatCast(2 * density);
        _ = c.SDL_SetRenderDrawColor(ren, 30, 30, 30, 255);
        text(ren.?, @floatCast(20 * density), @floatCast(18 * density), ts, "w = {d:.1} mm   a = {d:.1} deg   h = w / 2 = {d:.2} mm", .{ m.w, m.a, m.w / 2 });
        _ = c.SDL_SetRenderDrawColor(ren, 110, 110, 110, 255);
        text(ren.?, @floatCast(20 * density), @floatCast(48 * density), ts, "Left/Right: w   Up/Down or drag: a   Shift: finer   R: reset", .{});
        if (m.solved) {
            _ = c.SDL_SetRenderDrawColor(ren, 40, 130, 60, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "solved, {d} degrees of freedom left", .{m.dof});
        } else {
            _ = c.SDL_SetRenderDrawColor(ren, 180, 40, 40, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "not solved", .{});
        }
        // The two parameters beside what they drive.
        _ = c.SDL_SetRenderDrawColor(ren, 160, 90, 30, 255);
        const below = v.to(pt(m.w / 2, 0));
        text(ren.?, below.x - @as(f32, @floatCast(40 * density)), below.y + @as(f32, @floatCast(16 * density)), ts, "w {d:.1}", .{m.w});
        // The angle: from the horizontal through the corner to the lever.
        const cp = v.to(m.corner());
        const rr: f32 = @floatCast(m.w / 6 * v.scale);
        _ = c.SDL_RenderLine(ren, cp.x, cp.y, cp.x + rr * 1.3, cp.y);
        var arc: [33]c.SDL_FPoint = undefined;
        for (&arc, 0..) |*q, i| {
            const th = std.math.degreesToRadians(m.a) * @as(f64, @floatFromInt(i)) / 32;
            q.* = .{ .x = cp.x + rr * @as(f32, @floatCast(@cos(th))), .y = cp.y - rr * @as(f32, @floatCast(@sin(th))) };
        }
        _ = c.SDL_RenderLines(ren, &arc, arc.len);
        const mid = std.math.degreesToRadians(m.a / 2);
        const lx = cp.x + (rr + @as(f32, @floatCast(14 * density))) * @as(f32, @floatCast(@cos(mid)));
        const ly = cp.y - (rr + @as(f32, @floatCast(14 * density))) * @as(f32, @floatCast(@sin(mid))) - @as(f32, @floatCast(8 * density));
        text(ren.?, lx, ly, ts, "a {d:.1}", .{m.a});

        if (shot) |path| {
            const surf = c.SDL_RenderReadPixels(ren, null) orelse return error.SdlRead;
            defer c.SDL_DestroySurface(surf);
            if (!c.SDL_SaveBMP(surf, path.ptr)) return error.SdlSave;
            running = false;
        }
        _ = c.SDL_RenderPresent(ren);
    }
}

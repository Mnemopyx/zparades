//! A parametric sketch driven live: a plate with a hole and a lever.
//!
//! The sketch is written as a block (`zparades_sketch.Block`): a few steps,
//! each returning a reference the next can use, no `try` until `end`. Each
//! step adds the constraints that make it what it says (coincident corners,
//! level and upright sides, distances, an angle, radii), and every
//! dimension is an expression over two parameters:
//!
//!     w   the plate's width (mm)          Left / Right, or w=<mm> to start
//!     a   the lever's angle (degrees)     Up / Down, a drag of the lever's tip, or a=<deg>
//!     h = w / 2                           the plate's height and the lever's length
//!
//! The hole sits at the plate's middle with radius h / 4; the lever starts
//! at the plate's top-right corner, h long, at a to the horizontal, with a
//! round boss of radius h / 6 at its tip. A key or a drag only records a
//! parameter change in the block; drawing reads the block, which applies the
//! changes and solves again only when a parameter changed.
//! R resets, Escape quits.

const std = @import("std");
const zp = @import("zparades");
const sk = @import("zparades_sketch");
const c = @import("sdl");

const Point = zp.Point;

/// The sketch, written as a block, and what the window needs of it.
const Model = struct {
    b: sk.Block,
    lever: sk.block.Line,
    /// Degrees of freedom left, as of `seen`, the block's generation.
    dof: usize = 0,
    seen: u64 = std.math.maxInt(u64),

    fn init(gpa: std.mem.Allocator, w0: f64, a0: f64) !Model {
        var m: Model = .{ .b = .init(gpa), .lever = undefined };
        const b = &m.b;

        // The parameters: every dimension below is an expression over them.
        m.drive(w0, a0);
        b.param("h", "w / 2");

        // A plate, a hole at its middle, and a lever from its top-right
        // corner with a boss at its tip.
        const plate = b.rectangle(.origin, "w", "h");
        _ = b.circle(.xy("w / 2", "h / 2"), "h / 4");
        m.lever = b.line(plate.corner(.top_right), "h", "a");
        _ = b.circle(m.lever.end(), "h / 6");

        b.end() catch |e| {
            if (b.failure()) |f| std.debug.print("the sketch failed: {f}\n", .{f});
            return e;
        };
        return m;
    }

    fn deinit(m: *Model) void {
        m.b.deinit();
    }

    /// The parameters as the sketch has them (any change recorded since is
    /// applied, and the sketch solved, when they are read).
    fn w(m: *Model) f64 {
        return m.b.value("w") orelse 0;
    }
    fn a(m: *Model) f64 {
        return m.b.value("a") orelse 0;
    }

    /// Records a change of the parameters; nothing is solved here. Whatever
    /// draws or reads the sketch next applies it (a change the sketch cannot
    /// take is undone by the block, the last good values kept).
    fn drive(m: *Model, w_: f64, a_: f64) void {
        var bw: [32]u8 = undefined;
        var ba: [32]u8 = undefined;
        m.b.set("w", std.fmt.bufPrint(&bw, "{d}", .{std.math.clamp(w_, 10, 400)}) catch unreachable);
        m.b.set("a", std.fmt.bufPrint(&ba, "{d}", .{@mod(a_ + 180, 360) - 180}) catch unreachable);
    }

    /// Degrees of freedom left, analysed again when the sketch has moved.
    fn freedom(m: *Model, gpa: std.mem.Allocator) usize {
        m.b.sync() catch {};
        if (m.seen != m.b.generation) {
            var scratch: std.heap.ArenaAllocator = .init(gpa);
            defer scratch.deinit();
            m.dof = if (m.b.sketch.analyse(gpa, scratch.allocator())) |an| an.dof else |_| 0;
            m.seen = m.b.generation;
        }
        return m.dof;
    }

    fn corner(m: *Model) Point {
        return m.b.where(m.lever.start()) orelse pt(0, 0);
    }
};

fn pt(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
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

fn drawSketch(gpa: std.mem.Allocator, ren: *c.SDL_Renderer, m: *Model, v: View) !void {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const segs = try m.b.physical(scratch.allocator());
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
    var w0: f64 = 60;
    var a0: f64 = 30;
    var shot: ?[:0]const u8 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "w=")) w0 = try std.fmt.parseFloat(f64, arg[2..]);
        if (std.mem.startsWith(u8, arg, "a=")) a0 = try std.fmt.parseFloat(f64, arg[2..]);
        // shot=<file.bmp>: draw one frame into that file and quit.
        if (std.mem.startsWith(u8, arg, "shot=")) shot = arg[5..];
    }

    var m = try Model.init(gpa, w0, a0);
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
    var fit_w = @max(m.w(), 60) * 1.6;
    var running = true;
    while (running) {
        var ow: c_int = 0;
        var oh: c_int = 0;
        _ = c.SDL_GetCurrentRenderOutputSize(ren, &ow, &oh);
        const density: f64 = c.SDL_GetWindowPixelDensity(win);
        const top = 90 * density;
        // Reading the parameters applies what was changed since the last frame.
        const w = m.w();
        const a = m.a();
        if (w > fit_w or w < fit_w / 4) fit_w = w * 1.6;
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
                        c.SDLK_LEFT => m.drive(m.w() - dw, m.a()),
                        c.SDLK_RIGHT => m.drive(m.w() + dw, m.a()),
                        c.SDLK_UP => m.drive(m.w(), m.a() + da),
                        c.SDLK_DOWN => m.drive(m.w(), m.a() - da),
                        c.SDLK_R => m.drive(60, 30),
                        else => {},
                    }
                },
                c.SDL_EVENT_MOUSE_BUTTON_DOWN => dragging = true,
                c.SDL_EVENT_MOUSE_BUTTON_UP => dragging = false,
                c.SDL_EVENT_MOUSE_MOTION => if (dragging) {
                    // The lever turns to point at the pointer: a sets the angle.
                    const p = v.from(ev.motion.x * density, ev.motion.y * density);
                    const o = m.corner();
                    m.drive(m.w(), std.math.radiansToDegrees(std.math.atan2(p.y - o.y, p.x - o.x)));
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
        text(ren.?, @floatCast(20 * density), @floatCast(18 * density), ts, "w = {d:.1} mm   a = {d:.1} deg   h = w / 2 = {d:.2} mm", .{ w, a, w / 2 });
        _ = c.SDL_SetRenderDrawColor(ren, 110, 110, 110, 255);
        text(ren.?, @floatCast(20 * density), @floatCast(48 * density), ts, "Left/Right: w   Up/Down or drag: a   Shift: finer   R: reset", .{});
        if (m.b.rejected == null) {
            _ = c.SDL_SetRenderDrawColor(ren, 40, 130, 60, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "solved, {d} degrees of freedom left", .{m.freedom(gpa)});
        } else {
            _ = c.SDL_SetRenderDrawColor(ren, 180, 40, 40, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "change undone: {s}", .{@errorName(m.b.rejected.?)});
        }
        // The two parameters beside what they drive.
        _ = c.SDL_SetRenderDrawColor(ren, 160, 90, 30, 255);
        const below = v.to(pt(w / 2, 0));
        text(ren.?, below.x - @as(f32, @floatCast(40 * density)), below.y + @as(f32, @floatCast(16 * density)), ts, "w {d:.1}", .{w});
        // The angle: from the horizontal through the corner to the lever.
        const cp = v.to(m.corner());
        const rr: f32 = @floatCast(w / 6 * v.scale);
        _ = c.SDL_RenderLine(ren, cp.x, cp.y, cp.x + rr * 1.3, cp.y);
        var arc: [33]c.SDL_FPoint = undefined;
        for (&arc, 0..) |*q, i| {
            const th = std.math.degreesToRadians(a) * @as(f64, @floatFromInt(i)) / 32;
            q.* = .{ .x = cp.x + rr * @as(f32, @floatCast(@cos(th))), .y = cp.y - rr * @as(f32, @floatCast(@sin(th))) };
        }
        _ = c.SDL_RenderLines(ren, &arc, arc.len);
        const mid = std.math.degreesToRadians(a / 2);
        const lx = cp.x + (rr + @as(f32, @floatCast(14 * density))) * @as(f32, @floatCast(@cos(mid)));
        const ly = cp.y - (rr + @as(f32, @floatCast(14 * density))) * @as(f32, @floatCast(@sin(mid))) - @as(f32, @floatCast(8 * density));
        text(ren.?, lx, ly, ts, "a {d:.1}", .{a});

        if (shot) |path| {
            const surf = c.SDL_RenderReadPixels(ren, null) orelse return error.SdlRead;
            defer c.SDL_DestroySurface(surf);
            if (!c.SDL_SaveBMP(surf, path.ptr)) return error.SdlSave;
            running = false;
        }
        _ = c.SDL_RenderPresent(ren);
    }
}

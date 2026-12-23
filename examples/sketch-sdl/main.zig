//! A parametric sketch driven live: a plate with a hole and a lever.
//!
//! The sketch is written as a block (`zparades_sketch.Block`): a few steps,
//! each returning a reference the next can use, no `try` until `end`. Each
//! step adds the constraints that make it what it says (coincident corners,
//! level and upright sides, distances, an angle, radii), and every
//! dimension is one of two inputs or a Zig function of them:
//!
//!     w   the plate's width (mm)          Left / Right, or w=<mm> to start
//!     a   the lever's angle (degrees)     Up / Down, a drag of the lever's tip, or a=<deg>
//!     h, a function: w / 2               the plate's height and the lever's length
//!
//! The hole sits at the plate's middle with radius h / 4; the lever starts
//! at the plate's top-right corner, h long, at a to the horizontal, with a
//! round boss of radius h / 6 at its tip.
//!
//! Two threads. The example keeps the thread it started on: it makes the
//! block, then hands the display a thread of its own (`Display.start`
//! returns once the window is open). From then on the example shows
//! snapshots of its model (`show`), waits for the changes the person asks
//! for (`next`: a key or a drag; a newer request replaces one not yet
//! taken), records each in the block, whose next read applies it and solves
//! again only if a parameter changed, and may tell the display to shut down
//! (`shutdown`; a `shot=` run does once its frame is saved). The display
//! draws the latest snapshot every frame, never waiting on the example.
//! (SDL's video runs off the main thread on Linux and Windows; macOS would
//! need the two the other way round.)

const std = @import("std");
const zp = @import("zparades");
const sk = @import("zparades_sketch");
const c = @import("sdl");

const Point = zp.Point;

/// Division by `n`.
fn over(comptime n: f64) fn (f64) f64 {
    return struct {
        fn f(x: f64) f64 {
            return x / n;
        }
    }.f;
}

/// The sketch, written as a block, and what the window needs of it.
const Model = struct {
    b: sk.Block,
    lever: sk.block.Line,
    /// The inputs (their values come with `set`).
    width: sk.block.Length,
    angle: sk.block.Angle,
    /// Degrees of freedom left, as of `seen`, the block's generation.
    dof: usize = 0,
    seen: u64 = std.math.maxInt(u64),

    fn init(m: *Model, gpa: std.mem.Allocator, w0: f64, a0: f64) !void {
        m.* = .{ .b = .init(gpa), .lever = undefined, .width = undefined, .angle = undefined };
        const b = &m.b;

        // The parameters: w and a are inputs, h is worked out from
        // w, and the other dimensions from h.
        const w = b.length("w");
        const a = b.angle("a");
        m.width = w;
        m.angle = a;
        m.drive(w0, a0);
        const h = b.lengthOf(.{w}, over(2));

        // A plate, a hole at its middle, and a lever from its top-right
        // corner with a boss at its tip.
        const plate = b.rectangle(.origin, w, h);
        _ = b.circle(.xy(h, b.lengthOf(.{h}, over(2))), b.lengthOf(.{h}, over(4)));
        m.lever = b.line(plate.corner(.top_right), h, a);
        _ = b.circle(m.lever.end(), b.lengthOf(.{h}, over(6)));

        b.end() catch |err| {
            if (b.failure()) |f| std.debug.print("the sketch failed: {f}\n", .{f});
            b.deinit();
            return err;
        };
    }

    fn deinit(m: *Model) void {
        m.b.deinit();
    }

    /// The parameters as the sketch has them (any change recorded since is
    /// applied, and the sketch solved, when they are read).
    fn widthNow(m: *Model) f64 {
        return m.b.value(m.width) orelse 0;
    }
    fn angleNow(m: *Model) f64 {
        return m.b.value(m.angle) orelse 0;
    }

    /// Records a change of the inputs; nothing is solved here. Whatever
    /// draws or reads the sketch next applies it (a change the sketch cannot
    /// take is undone by the block, the last good values kept).
    fn drive(m: *Model, w_: f64, a_: f64) void {
        m.b.set(m.width, std.math.clamp(w_, 10, 400));
        m.b.set(m.angle, @mod(a_ + 180, 360) - 180);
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

fn drawSketch(gpa: std.mem.Allocator, ren: *c.SDL_Renderer, segs: []const zp.Segment, v: View) !void {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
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

/// What the example last made, for the display to draw.
const Snapshot = struct {
    /// The sketch's output geometry (owned by the display's allocator).
    segs: []zp.Segment = &.{},
    w: f64 = 0,
    a: f64 = 0,
    corner: Point = .{ .x = 0, .y = 0 },
    dof: usize = 0,
    /// Functions the last change ran, of the block's.
    ran: usize = 0,
    code: usize = 0,
    rejected: ?anyerror = null,
    generation: u64 = 0,
};

fn functions(b: *const sk.Block) usize {
    var n: usize = 0;
    for (b.numbers.items) |x| n += @intFromBool(x.of != null);
    return n;
}

/// The display: a thread of its own, handed what to show at start-up. The
/// example keeps the thread it started on; it shows snapshots of its model
/// (`show`), takes the changes the person asks for (`next`), and may tell
/// the display to shut down (`shutdown`). The display draws the latest
/// snapshot every frame and never waits on the example.
const Display = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    thread: ?std.Thread = null,
    // Display to example.
    ready: bool = false,
    failed: ?anyerror = null,
    want: ?[2]f64 = null,
    closed: bool = false,
    // Example to display.
    snap: Snapshot = .{},
    stop: bool = false,
    shot: ?[:0]const u8 = null,

    fn lock(d: *Display) void {
        d.mutex.lockUncancelable(d.io);
    }
    fn unlock(d: *Display) void {
        d.mutex.unlock(d.io);
    }

    /// The handoff: starts the display thread and waits until its window is
    /// open (or could not be).
    fn start(d: *Display) !void {
        d.thread = try std.Thread.spawn(.{}, run, .{d});
        d.lock();
        defer d.unlock();
        while (!d.ready and d.failed == null) d.cond.waitUncancelable(d.io, &d.mutex);
        if (d.failed) |e| return e;
    }

    /// Tells the display to close, and waits until it has.
    fn shutdown(d: *Display) void {
        const t = d.thread orelse return;
        d.lock();
        d.stop = true;
        d.unlock();
        t.join();
        d.thread = null;
        d.gpa.free(d.snap.segs);
    }

    /// Hands the display a snapshot of the model.
    fn show(d: *Display, m: *Model) !void {
        var scratch: std.heap.ArenaAllocator = .init(d.gpa);
        defer scratch.deinit();
        const segs = try d.gpa.dupe(zp.Segment, try m.b.physical(scratch.allocator()));
        const snap: Snapshot = .{
            .segs = segs,
            .w = m.widthNow(),
            .a = m.angleNow(),
            .corner = m.corner(),
            .dof = m.freedom(d.gpa),
            .ran = m.b.last_ran,
            .code = functions(&m.b),
            .rejected = m.b.rejected,
            .generation = m.b.generation,
        };
        d.lock();
        const old = d.snap.segs;
        d.snap = snap;
        d.unlock();
        d.gpa.free(old);
    }

    /// Waits for the next change the person asks for (w, a); null once the
    /// window is closed. A newer request replaces one not yet taken, so a
    /// fast drag never queues stale solves.
    fn next(d: *Display) ?[2]f64 {
        d.lock();
        defer d.unlock();
        while (d.want == null and !d.closed) d.cond.waitUncancelable(d.io, &d.mutex);
        if (d.closed) return null;
        defer d.want = null;
        return d.want;
    }

    /// Asks the display to save its next frame as a BMP, and waits for it.
    fn screenshot(d: *Display, path: [:0]const u8) void {
        d.lock();
        defer d.unlock();
        d.shot = path;
        while (d.shot != null and !d.closed) d.cond.waitUncancelable(d.io, &d.mutex);
    }

    fn fail(d: *Display, e: anyerror) void {
        d.lock();
        d.failed = e;
        d.closed = true;
        d.cond.broadcast(d.io);
        d.unlock();
    }

    /// The display thread.
    fn run(d: *Display) void {
        d.loop() catch |e| d.fail(e);
        d.lock();
        d.closed = true;
        d.cond.broadcast(d.io);
        d.unlock();
    }

    fn loop(d: *Display) !void {
        const gpa = d.gpa;
        if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.SdlInit;
        defer c.SDL_Quit();
        var win: ?*c.SDL_Window = null;
        var ren: ?*c.SDL_Renderer = null;
        if (!c.SDL_CreateWindowAndRenderer("zparades: a parametric sketch", 1200, 800, c.SDL_WINDOW_RESIZABLE | c.SDL_WINDOW_HIGH_PIXEL_DENSITY, &win, &ren)) return error.SdlWindow;
        defer c.SDL_DestroyWindow(win);
        defer c.SDL_DestroyRenderer(ren);
        _ = c.SDL_SetRenderVSync(ren, 1);
        d.lock();
        d.ready = true;
        d.cond.broadcast(d.io);
        d.unlock();

        var frame: std.heap.ArenaAllocator = .init(gpa);
        defer frame.deinit();
        var dragging = false;
        var fit_w: f64 = 0;
        var seen: u64 = 0;
        // What the display asked for last: the next key or drag goes on from it.
        var target: [2]f64 = .{ 0, 0 };
        var running = true;
        while (running) {
            _ = frame.reset(.retain_capacity);
            d.lock();
            const stop = d.stop;
            var snap = d.snap;
            const shot = d.shot;
            d.unlock();
            if (stop) break;
            if (snap.generation == 0) {
                // Nothing to show yet.
                std.Io.sleep(d.io, .fromMilliseconds(5), .awake) catch {};
                continue;
            }
            d.lock();
            snap.segs = try frame.allocator().dupe(zp.Segment, d.snap.segs);
            d.unlock();
            // A new snapshot: go on from what the model has (a change it
            // undid included).
            if (snap.generation != seen) {
                if (seen == 0 or snap.rejected != null) target = .{ snap.w, snap.a };
                if (seen == 0) fit_w = @max(snap.w, 60) * 1.6;
                seen = snap.generation;
            }

            var ow: c_int = 0;
            var oh: c_int = 0;
            _ = c.SDL_GetCurrentRenderOutputSize(ren, &ow, &oh);
            const density: f64 = c.SDL_GetWindowPixelDensity(win);
            const top = 90 * density;
            const w = snap.w;
            const a = snap.a;
            if (w > fit_w or w < fit_w / 4) fit_w = w * 1.6;
            const v = View.fit(frameOf(fit_w), @floatFromInt(ow), @floatFromInt(oh), top);

            const asked = target;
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
                            c.SDLK_LEFT => target[0] -= dw,
                            c.SDLK_RIGHT => target[0] += dw,
                            c.SDLK_UP => target[1] += da,
                            c.SDLK_DOWN => target[1] -= da,
                            c.SDLK_R => target = .{ 60, 30 },
                            else => {},
                        }
                    },
                    c.SDL_EVENT_MOUSE_BUTTON_DOWN => dragging = true,
                    c.SDL_EVENT_MOUSE_BUTTON_UP => dragging = false,
                    c.SDL_EVENT_MOUSE_MOTION => if (dragging) {
                        // The lever turns to point at the pointer: a sets the angle.
                        const p = v.from(ev.motion.x * density, ev.motion.y * density);
                        const o = snap.corner;
                        target[1] = std.math.radiansToDegrees(std.math.atan2(p.y - o.y, p.x - o.x));
                    },
                    else => {},
                }
            }

            // One request per frame at most.
            if (target[0] != asked[0] or target[1] != asked[1]) {
                target = .{ std.math.clamp(target[0], 10, 400), @mod(target[1] + 180, 360) - 180 };
                d.lock();
                d.want = target;
                d.cond.broadcast(d.io);
                d.unlock();
            }
            if (!running) break;

            _ = c.SDL_SetRenderDrawColor(ren, 246, 244, 238, 255);
            _ = c.SDL_RenderClear(ren);
            // The sketch's origin and axes, faint.
            _ = c.SDL_SetRenderDrawColor(ren, 205, 200, 190, 255);
            const o = v.to(pt(0, 0));
            _ = c.SDL_RenderLine(ren, 0, o.y, @floatFromInt(ow), o.y);
            _ = c.SDL_RenderLine(ren, o.x, @floatCast(top), o.x, @floatFromInt(oh));
            _ = c.SDL_SetRenderDrawColor(ren, 40, 70, 130, 255);
            try drawSketch(gpa, ren.?, snap.segs, v);

            const ts: f32 = @floatCast(2 * density);
            _ = c.SDL_SetRenderDrawColor(ren, 30, 30, 30, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(18 * density), ts, "w = {d:.1} mm   a = {d:.1} deg   h = w / 2 = {d:.2} mm", .{ w, a, w / 2 });
            _ = c.SDL_SetRenderDrawColor(ren, 110, 110, 110, 255);
            text(ren.?, @floatCast(20 * density), @floatCast(48 * density), ts, "Left/Right: w   Up/Down or drag: a   Shift: finer   R: reset", .{});
            if (snap.rejected == null) {
                _ = c.SDL_SetRenderDrawColor(ren, 40, 130, 60, 255);
                text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "solved, {d} degrees of freedom left; {d} of {d} functions run", .{ snap.dof, snap.ran, snap.code });
            } else {
                _ = c.SDL_SetRenderDrawColor(ren, 180, 40, 40, 255);
                text(ren.?, @floatCast(20 * density), @floatCast(68 * density), ts, "change undone: {s}", .{@errorName(snap.rejected.?)});
            }
            // The two parameters beside what they drive.
            _ = c.SDL_SetRenderDrawColor(ren, 160, 90, 30, 255);
            const below = v.to(pt(w / 2, 0));
            text(ren.?, below.x - @as(f32, @floatCast(40 * density)), below.y + @as(f32, @floatCast(16 * density)), ts, "w {d:.1}", .{w});
            // The angle: from the horizontal through the corner to the lever.
            const cp = v.to(snap.corner);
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
                d.lock();
                d.shot = null;
                d.cond.broadcast(d.io);
                d.unlock();
            }
            _ = c.SDL_RenderPresent(ren);
        }
    }
};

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
        // shot=<file.bmp>: show the sketch, save one frame there, and quit.
        if (std.mem.startsWith(u8, arg, "shot=")) shot = arg[5..];
    }

    // The example: this thread, from start to end. Its model first.
    var m: Model = undefined;
    try m.init(gpa, w0, a0);
    defer m.deinit();

    // The handoff: the display starts on a thread of its own.
    var display: Display = .{ .io = init.io, .gpa = gpa };
    try display.start();
    defer display.shutdown();
    try display.show(&m);

    if (shot) |path| {
        // Done once the frame is saved: the example shuts the display down.
        display.screenshot(path);
        return;
    }
    // Each change the person asks for: recorded in the block; showing the
    // model reads it, which applies the change and solves again.
    while (display.next()) |want| {
        m.drive(want[0], want[1]);
        try display.show(&m);
    }
}

//! The Zig side of hooks.cpp: what OCCT calls back while it works. Work
//! that takes long asks whether to go on (Mnemopyx, 2026-12-23: long work
//! checks for cancellation), and a file's bytes go where Zig puts them.

const std = @import("std");
const solid = @import("solid.zig");
const rt = @import("rt.zig");
const d = solid.d;

extern fn zparades_occt_asking(ret: *?*anyopaque, asked: *const fn (?*anyopaque) callconv(.c) bool, ctx: ?*anyopaque) callconv(.c) void;
extern fn zparades_occt_asking_start(ret: *d.Message_ProgressRange, p: *const ?*anyopaque) callconv(.c) void;
extern fn zparades_occt_asking_end(p: *?*anyopaque) callconv(.c) void;
extern fn zparades_occt_step_healing(w: *d.STEPCAFControl_Writer, bits: u32) callconv(.c) void;
extern fn zparades_occt_step_write(w: *d.STEPCAFControl_Writer, taken: *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) bool, ctx: ?*anyopaque) callconv(.c) c_int;

pub const Stop = @import("zparades").Stop;

/// A progress range that asks a `Stop` wherever OCCT looks whether its user
/// broke off. It stays where it is while in use.
pub const Asking = struct {
    stop: ?Stop,
    /// It was told to stop: what the work gave is not to be used.
    stopped: bool = false,
    indicator: ?*anyopaque = null,
    range: d.Message_ProgressRange = undefined,

    pub fn init(k: *Asking, stop: ?Stop) solid.Error!void {
        k.* = .{ .stop = stop };
        try rt.guard(void, &zparades_occt_asking, .{ &k.indicator, &asked, @as(?*anyopaque, k) });
        errdefer zparades_occt_asking_end(&k.indicator);
        try rt.guard(void, &zparades_occt_asking_start, .{ &k.range, &k.indicator });
    }

    pub fn deinit(k: *Asking) void {
        k.range.deinit();
        zparades_occt_asking_end(&k.indicator);
    }

    fn asked(ctx: ?*anyopaque) callconv(.c) bool {
        const k: *Asking = @ptrCast(@alignCast(ctx));
        if (!k.stopped) if (k.stop) |s| if (s.asked(s.ctx)) {
            k.stopped = true;
        };
        return k.stopped;
    }
};

/// What STEP shapes are put through as they are written
/// (`ShapeProcess::Operation`'s bits; OCCT's own choice is both).
pub const Healing = packed struct(u32) {
    /// Left-handed faces turned right-handed.
    direct_faces: bool = true,
    _: u16 = 0,
    /// A vertex that two wires of one face share made two.
    split_common_vertex: bool = true,
    _2: u14 = 0,
};

pub fn setHealing(w: *d.STEPCAFControl_Writer, h: Healing) solid.Error!void {
    return rt.guard(void, &zparades_occt_step_healing, .{ w, @as(u32, @bitCast(h)) });
}

/// What `w` has been given, as a STEP file's bytes, into `out`, asking
/// `stop` as they go.
pub fn writeStep(w: *d.STEPCAFControl_Writer, out: *std.Io.Writer, stop: ?Stop) (solid.Error || error{ WriteFailed, Canceled })!void {
    const Taking = struct {
        out: *std.Io.Writer,
        stop: ?Stop,
        err: ?error{ WriteFailed, Canceled } = null,

        fn taken(ctx: ?*anyopaque, bytes: [*]const u8, n: usize) callconv(.c) bool {
            const t: *@This() = @ptrCast(@alignCast(ctx));
            if (t.err != null) return false;
            t.err = err: {
                Stop.check(t.stop) catch |e| break :err e;
                t.out.writeAll(bytes[0..n]) catch |e| break :err e;
                return true;
            };
            return false;
        }
    };
    var t: Taking = .{ .out = out, .stop = stop };
    const st = try rt.guard(c_int, &zparades_occt_step_write, .{ w, &Taking.taken, @as(?*anyopaque, &t) });
    if (t.err) |e| return e;
    if (st != @backingInt(d.IFSelect_ReturnStatus.RetDone)) return error.WriteFailed;
}

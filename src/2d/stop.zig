//! Whether long work is to go on: asked by whatever loops for long, given
//! by whoever wants its result.

const std = @import("std");

/// Asked as work goes, on each pass of its loops: true ends it with
/// `error.Canceled` (Mnemopyx, 2026-12-23: long work checks for
/// cancellation). Any thread may work; `asked` is called on that one.
pub const Stop = struct {
    ctx: *anyopaque,
    asked: *const fn (ctx: *anyopaque) bool,

    pub fn check(s: ?Stop) error{Canceled}!void {
        if (s) |x| if (x.asked(x.ctx)) return error.Canceled;
    }

    /// A hook of the running program: JSON holds none. Written as null,
    /// and one given is refused.
    pub fn jsonStringify(_: Stop, jw: anytype) !void {
        try jw.write(null);
    }

    pub fn jsonParse(_: std.mem.Allocator, _: anytype, _: std.json.ParseOptions) !Stop {
        return error.UnexpectedToken;
    }
};

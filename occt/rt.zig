//! The runtime under the generated direct bindings (direct.zig): the catch
//! frame's Zig side, `Handle(T)` (OCCT's intrusive reference count, done
//! here), casts to bases, and calls through vtable slots. Hand-written;
//! direct.zig is generated.

const std = @import("std");
const d = @import("direct.zig");

extern fn zparades_occt_try(f: *const fn (?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) callconv(.c) c_int;
extern fn zparades_occt_message() callconv(.c) [*:0]const u8;
extern fn zparades_occt_check_slots() callconv(.c) c_int;

/// The message of the last exception caught on this thread.
pub fn message() []const u8 {
    return std.mem.span(zparades_occt_message());
}

/// How many vtable slots direct.zig calls through are wrong (0; checked
/// against the compiler's own member pointers).
pub fn checkSlots() c_int {
    return zparades_occt_check_slots();
}

/// Calls f(args...) inside the C++ catch frame: what it throws comes back
/// as an error. The only Zig frame between the catch and the throw is the
/// one here, which owns nothing.
pub fn guard(comptime R: type, f: anytype, args: anytype) d.Error!R {
    const Ctx = struct {
        f: @TypeOf(f),
        args: @TypeOf(args),
        ret: R = undefined,
        fn run(p: ?*anyopaque) callconv(.c) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            c.ret = @call(.auto, c.f, c.args);
        }
    };
    var ctx: Ctx = .{ .f = f, .args = args };
    const code = zparades_occt_try(Ctx.run, &ctx);
    if (code != 0) return d.errors[@intCast(code - 1)];
    return ctx.ret;
}

/// The function in an object's vtable slot (its vtable pointer is at 0:
/// every class with virtuals here has it there).
pub fn virtualFn(comptime F: type, self: anytype, slot: usize) F {
    const vptr: *const [*]const F = @ptrCast(@alignCast(self));
    return vptr.*[slot];
}

fn isBase(comptime T: type, comptime B: type) bool {
    comptime var X = T;
    inline while (true) {
        if (X == B) return true;
        if (!@hasDecl(X, "Base")) return false;
        X = X.Base;
    }
}

/// T as its base B (bases are at offset 0: the generator checks).
pub fn upcast(comptime B: type, self: anytype) *B {
    comptime if (!isBase(@typeInfo(@TypeOf(self)).pointer.child, B)) @compileError(@typeName(B) ++ " is not a base");
    return @ptrCast(self);
}

pub fn upcastConst(comptime B: type, self: anytype) *const B {
    comptime if (!isBase(@typeInfo(@TypeOf(self)).pointer.child, B)) @compileError(@typeName(B) ++ " is not a base");
    return @ptrCast(self);
}

fn count(p: *anyopaque) *std.atomic.Value(c_int) {
    return @ptrFromInt(@intFromPtr(p) + d.refcount_offset);
}

/// `opencascade::handle<T>`: one pointer to a Standard_Transient, counted.
pub fn Handle(comptime T: type) type {
    return extern struct {
        ptr: ?*T = null,
        const Self = @This();
        pub const Target = T;

        /// A new handle on p (counted).
        pub fn adopt(p: *T) Self {
            _ = count(p).fetchAdd(1, .monotonic);
            return .{ .ptr = p };
        }

        pub fn clone(h: Self) Self {
            if (h.ptr) |p| _ = count(p).fetchAdd(1, .monotonic);
            return h;
        }

        /// Drops this handle; the last one deletes the object (Delete(),
        /// through its vtable).
        pub fn release(h: *Self) void {
            const p = h.ptr orelse return;
            h.ptr = null;
            if (count(p).fetchSub(1, .release) == 1) {
                _ = count(p).load(.acquire);
                const del = virtualFn(*const fn (*anyopaque) callconv(.c) void, p, d.delete_slot);
                del(p);
            }
        }

        pub fn get(h: Self) *T {
            return h.ptr.?;
        }

        /// This handle seen as a handle on a derived class B, unchecked: only
        /// after `isKind` (or OCCT's own guarantee) says it is one.
        pub fn down(h: *const Self, comptime B: type) *const Handle(B) {
            comptime if (!isBase(B, T)) @compileError(@typeName(T) ++ " is not a base of " ++ @typeName(B));
            return @ptrCast(h);
        }

        pub fn isNull(h: Self) bool {
            return h.ptr == null;
        }

        /// This handle seen as a handle on a base (the same pointer: no count
        /// change), for parameters such as `const Handle(Geom_Curve) &`.
        pub fn as(h: *const Self, comptime B: type) *const Handle(B) {
            comptime if (!isBase(T, B)) @compileError(@typeName(B) ++ " is not a base");
            return @ptrCast(h);
        }
    };
}

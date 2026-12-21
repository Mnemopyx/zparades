//! Composite types as classes of the Graven Object Model (gom4z), stage B
//! of the geometry model (Mnemopyx, 2026-12-20: "I only approve composite
//! as having types because we now ship a type schema"). A composite (a
//! sealed group of a kind, `group.zig`) holds one object whose class is
//! its type: `RegularPolygon`, `PolarArray`, a library object's type …,
//! each extending `Composite`. Its construction properties are that
//! class's own typed fields (`sides: u32`, `sweep: f64`, `whole: bool`),
//! read and set by name through the type table (`Group.prop`,
//! `Groups.setProp`), so code that does not know a type (an older Graven
//! reading a newer file, whose class gom4z defines from the file's type
//! schema) still reads and changes its parameters: "All composite types
//! are unknown except to their build routine."
//!
//! The objects are made in one registry, the host's (`registry`): Graven
//! sets it to the registry its documents are saved through, before any
//! sketch is made; without one, zparades makes its own.

const std = @import("std");
const gom = @import("gom4z");

const Allocator = std.mem.Allocator;

/// The base of every composite type: what all have.
pub const Composite = struct {
    pub const _class = .{ .scope = "zparades" };
    /// Its geometry construction (drawn as such, never inked).
    construction: bool = false,
};

/// A group made by hand, given a property (none of its own).
pub const Plain = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

pub const RegularPolygon = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    sides: u32 = 0,
};

pub const RectArray = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rows: u32 = 0,
};

pub const PolarArray = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rings: u32 = 0,
    /// Radians.
    sweep: f64 = 0,
};

pub const PolarGrid = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rings: u32 = 0,
};

pub const Dial = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    large: u32 = 0,
    small: u32 = 0,
    clockwise: bool = false,
};

pub const Tessellation = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    sides: u32 = 0,
    whole: bool = false,
    grid: bool = false,
    gap: f64 = 0,
};

pub const Connection = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

pub const Caption = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

/// A library object (`group.Kind.library`): its type still named by
/// `Group.type_name` too, until each library type is a class of its own.
pub const LibraryObject = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

/// A picture slot (`library.picture_type`).
pub const Picture = struct {
    pub const _class = .{ .scope = "zparades", .extends = LibraryObject };
    /// The image's width over its height.
    aspect: f64 = 1,
    /// How the image fits (`library.Fit`).
    fit: u8 = 0,
};

/// Geometry brought in from outside (a 3D reference's edges).
pub const External = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    /// The 3D reference's ID.
    reference: u64 = 0,
    face: u32 = 0,
};

pub const classes = .{ Composite, Plain, RegularPolygon, RectArray, PolarArray, PolarGrid, Dial, Tessellation, Connection, Caption, LibraryObject, Picture, External };

/// The registry composite objects are made in (the host's).
pub var registry: ?*gom.Registry = null;
var own: gom.Registry = .{ .track = false };
var lock: std.atomic.Mutex = .unlocked;

/// The registry in use, every composite class in it.
pub fn reg() *gom.Registry {
    if (registry) |r| return r;
    while (!lock.tryLock()) std.atomic.spinLoopHint();
    defer lock.unlock();
    if (registry == null) {
        register(&own) catch @panic("out of memory making the composite types");
        registry = &own;
    }
    return registry.?;
}

/// Puts every composite class in `r` (once, before objects are made: the
/// host calls this when it sets `registry`).
pub fn register(r: *gom.Registry) Allocator.Error!void {
    inline for (classes) |C| _ = r.class(std.heap.page_allocator, C) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => @panic("composite class refused"),
    };
}

pub fn classId(comptime C: type) gom.TypeId {
    return reg().idOf(C).?;
}

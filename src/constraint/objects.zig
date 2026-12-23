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
// The sketch module imports this one; this one names the sketch types its
// operations work on (the two import each other).
const sk = @import("zparades_sketch");

/// Operations every composite type may implement (gom4z methods, Mnemopyx
/// 2026-12-21: composites first): the per-type parts of making a composite
/// again when a parameter changes (`composite.setProp`), the shared work
/// around them staying in `composite.zig`.
const Sketch = sk.Sketch;
const GeomId = sk.GeomId;
const Placement = sk.composite.Placement;
const OpError = sk.composite.Error;

const Allocator = std.mem.Allocator;

/// The base of every composite type: what all have.
pub const Composite = struct {
    pub const _class = .{ .scope = "zparades", .generics = .{ "validate", "placement", "build" } };
    /// Its geometry construction (drawn as such, never inked).
    construction: bool = false,
    /// Its parameters (`w`, `h`, `r` …), in the order shown: each a
    /// measurement over its own geometry, read and applied by name in any
    /// Graven, whether it knows the type or not (`library.value`,
    /// `library.apply`).
    params: std.ArrayList(@import("group.zig").Param) = .empty,
    /// The ID the next parameter added takes (IDs are never reused).
    next_param: u32 = 0,

    /// Whether its parameters make an object (a polygon of 2 sides does
    /// not): asked after a parameter is set, before it is made again.
    pub fn validate(self: *const Composite) bool {
        _ = self;
        return true;
    }

    /// Where it sits, read from its members (in the order it made them).
    pub const placement = fn (self: *const Composite, s: *const Sketch, members: []const GeomId) OpError!Placement;

    /// Makes its members at `where`, from its parameters, adding them to
    /// the sketch after its last geometry (the caller adopts them). A type
    /// without one (known only from a file) can't be made again: its
    /// count parameters are read-only.
    pub const build = fn (self: *const Composite, s: *Sketch, a: Allocator, where: Placement) OpError!void;
};

/// A group made by hand, given a property (none of its own).
pub const Plain = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

pub const RegularPolygon = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    sides: u32 = 0,

    pub fn validate(self: *const RegularPolygon) bool {
        return self.sides >= 3;
    }

    /// Its centre and first corner (members: the circle through the
    /// corners, then the sides).
    pub fn placement(self: *const RegularPolygon, s: *const Sketch, m: []const GeomId) OpError!Placement {
        _ = self;
        if (m.len < 2) return error.NotAnObject;
        return .{ .polygon = .{ .c = try s.point(.{ .geom = m[0], .role = .centre }), .corner = try s.point(.{ .geom = m[1], .role = .start }) } };
    }

    pub fn build(self: *const RegularPolygon, s: *Sketch, a: Allocator, where: Placement) OpError!void {
        const p = where.polygon;
        _ = try sk.polygon.addRegular(s, a, p.c, p.corner, self.sides, gom.methods.base(self, Composite).construction);
    }
};

pub const RectArray = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rows: u32 = 0,

    pub fn validate(self: *const RectArray) bool {
        return self.columns >= 1 and self.rows >= 1;
    }

    /// Its box, from its first and last column lines.
    pub fn placement(self: *const RectArray, s: *const Sketch, m: []const GeomId) OpError!Placement {
        if (m.len < self.columns + 1) return error.NotAnObject;
        const tl = try s.point(.{ .geom = m[0], .role = .start });
        const br = try s.point(.{ .geom = m[self.columns], .role = .end });
        return .{ .rect = .{ .x0 = @min(tl.x, br.x), .x1 = @max(tl.x, br.x), .y0 = @min(tl.y, br.y), .y1 = @max(tl.y, br.y) } };
    }

    pub fn build(self: *const RectArray, s: *Sketch, a: Allocator, where: Placement) OpError!void {
        _ = try sk.arrays.addRect(s, a, where.rect, self.columns, self.rows);
    }
};

pub const PolarArray = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rings: u32 = 0,
    /// Radians.
    sweep: f64 = 0,

    pub fn validate(self: *const PolarArray) bool {
        return self.columns >= 1 and self.rings >= 1 and self.sweep > 0;
    }

    /// Its centre, outer radius and first angle (members: the centre,
    /// then the first ray).
    pub fn placement(self: *const PolarArray, s: *const Sketch, m: []const GeomId) OpError!Placement {
        _ = self;
        if (m.len < 2) return error.NotAnObject;
        const c = try s.point(.{ .geom = m[0] });
        const e = try s.point(.{ .geom = m[1], .role = .end });
        return .{ .polar = .{ .c = c, .r = std.math.hypot(e.x - c.x, e.y - c.y), .first = std.math.atan2(e.y - c.y, e.x - c.x) } };
    }

    pub fn build(self: *const PolarArray, s: *Sketch, a: Allocator, where: Placement) OpError!void {
        const p = where.polar;
        _ = try sk.arrays.addPolar(s, a, p.c, p.r, p.first, self.sweep, self.columns, self.rings);
    }
};

/// A polar grid's or a dial's place: its one member, the grid.
fn gridPlacement(s: *const Sketch, m: []const GeomId) OpError!Placement {
    if (m.len < 1) return error.NotAnObject;
    const pg = switch (s.geometry.items[m[0]].kind) {
        .polar_grid => |x| x,
        else => return error.NotAnObject,
    };
    const v = s.vars.items;
    return .{ .grid = .{ .c = .{ .x = v[pg.c.x], .y = v[pg.c.y] }, .r = @max(v[pg.r[0]], v[pg.r[1]]), .first = v[pg.t[0]] } };
}

pub const PolarGrid = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    columns: u32 = 0,
    rings: u32 = 0,

    /// (Its counts change in place, `composite.setCount`: it is never made
    /// again, so it has no `build`.)
    pub fn placement(self: *const PolarGrid, s: *const Sketch, m: []const GeomId) OpError!Placement {
        _ = self;
        return gridPlacement(s, m);
    }
};

pub const Dial = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    large: u32 = 0,
    small: u32 = 0,
    clockwise: bool = false,

    pub fn placement(self: *const Dial, s: *const Sketch, m: []const GeomId) OpError!Placement {
        _ = self;
        return gridPlacement(s, m);
    }
};

/// The copies of a symmetry (`symmetry.zig`, whose record holds what is
/// copied and about what).
pub const Symmetry = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    /// How many times it stands round its centre, the original one of them.
    copies: u32 = 1,
    /// Reflected too (within each turn, when it has a centre).
    mirrored: bool = false,
    /// Where it is reflected, from the x axis (radians), when no line says.
    angle: f64 = 0,

    pub fn validate(self: *const Symmetry) bool {
        return self.copies >= 1 and self.copies <= 360 and (self.copies > 1 or self.mirrored);
    }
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

/// A library object (`group.Kind.library`): made by one tool or one
/// library call. Each library type is a class extending this one; its
/// `library_name` is the name the tools and older files use
/// (`Group.typeName`). A type this zparades does not know (a newer
/// file's, or a name given at run time) is a class too, defined when met
/// (`libraryClass`).
pub const LibraryObject = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

fn Library(comptime class_name: []const u8, comptime name: []const u8) type {
    return struct {
        pub const _class = .{ .scope = "zparades", .name = class_name, .extends = LibraryObject };
        pub const library_name = name;
    };
}

pub const Rect = Library("Rect", "rect");
pub const RoundRect = Library("RoundRect", "round-rect");
pub const Circle = Library("Circle", "circle");
pub const Arc = Library("Arc", "arc");
pub const Arc3 = Library("ThreePointArc", "3-point arc");
pub const TangentArc = Library("TangentArc", "tangent arc");
pub const Ellipse = Library("Ellipse", "ellipse");
pub const EllipticalArc = Library("EllipticalArc", "elliptical arc");
pub const Slot = Library("Slot", "slot");
pub const ArcSlot = Library("ArcSlot", "arc slot");
pub const ArcSlotFlat = Library("ArcSlotFlatEnds", "arc slot, flat ends");
pub const Fillet = Library("Fillet", "fillet");
pub const Chamfer = Library("Chamfer", "chamfer");

/// A picture slot (`library.picture_type`).
pub const Picture = struct {
    pub const _class = .{ .scope = "zparades", .extends = LibraryObject };
    pub const library_name = "picture";
    /// The image's width over its height.
    aspect: f64 = 1,
    /// How the image fits (`library.Fit`).
    fit: u8 = 0,
};

const library_classes = .{ Rect, RoundRect, Circle, Arc, Arc3, TangentArc, Ellipse, EllipticalArc, Slot, ArcSlot, ArcSlotFlat, Fillet, Chamfer, Picture };

/// The class of library type `name`: a known one's, or one defined now
/// (extending `LibraryObject`, named `name`, no fields of its own) for a
/// type this zparades does not know.
pub fn libraryClass(name: []const u8) Allocator.Error!gom.TypeId {
    const r = reg();
    inline for (library_classes) |C| if (std.mem.eql(u8, C.library_name, name)) return classId(C);
    while (!lock.tryLock()) std.atomic.spinLoopHint();
    defer lock.unlock();
    const scope = r.lookup(.none, "zparades").?;
    if (r.lookup(scope, name)) |t| return t;
    const kept = try std.heap.page_allocator.dupe(u8, name);
    return r.defineClass(std.heap.page_allocator, kept, scope, classId(LibraryObject), &.{}, 0, .@"1") catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => @panic("library class refused"),
    };
}

/// The library type name of class `t` (`""`: not a library type).
pub fn libraryName(t: gom.TypeId) []const u8 {
    const r = reg();
    if (!r.isA(t, classId(LibraryObject)) or t == classId(LibraryObject)) return "";
    inline for (library_classes) |C| if (t == classId(C)) return C.library_name;
    return r.get(t).?.name;
}

/// Geometry brought in from outside (a 3D reference's edges).
pub const External = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    /// The 3D reference's ID.
    reference: u64 = 0,
    face: u32 = 0,
};

/// Curves a distance off others (`offset.zig`, whose record holds which,
/// and the unknown that is the distance).
pub const Offset = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    /// How many parallels, each the distance on from the last.
    copies: u32 = 1,

    pub fn validate(self: *const Offset) bool {
        return self.copies >= 1 and self.copies <= 100;
    }
};

pub const classes = .{ Composite, Plain, RegularPolygon, RectArray, PolarArray, PolarGrid, Dial, Tessellation, Connection, Caption, LibraryObject, External, Symmetry, Offset } ++ library_classes;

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


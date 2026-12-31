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
const DrawError = OpError || sk.library.Error;

const Allocator = std.mem.Allocator;

/// The base of every composite type: what all have.
pub const Composite = struct {
    pub const _class = .{ .scope = "zparades", .generics = .{ "validate", "placement", "build", "draw", "called", "cell" } };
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

    /// Makes a new one in the sketch, as an object, from the numbers its
    /// class says (mm, radians and counts), for a caller that knows only
    /// its name: a script. `self` is of its class, and otherwise unused. A
    /// type without one is made of other geometry (a fillet, a symmetry).
    pub const draw = fn (self: *const Composite, s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId;

    /// What its `member`th member is called ("bottom"; every side of a
    /// polygon is a "side"), or "".
    pub const called = fn (self: *const Composite, member: u32) []const u8;

    /// The middle of one of its cells, from its members.
    pub const cell = fn (self: *const Composite, s: *const Sketch, members: []const GeomId, column: u32, row: u32) OpError!sk.geom.Point;
};

/// `at` as exactly `n` numbers.
fn numbers(comptime n: usize, at: []const f64) OpError!*const [n]f64 {
    if (at.len != n) return error.WrongKind;
    for (at) |v| if (!std.math.isFinite(v)) return error.WrongKind;
    return at[0..n];
}
fn count(v: f64) OpError!u32 {
    if (!(v >= 1 and v <= 10_000)) return error.WrongKind;
    return @intFromFloat(@round(v));
}
fn middle(c: anytype, column: u32, row: u32, columns: u32, rows: u32) sk.geom.Point {
    const i = (@as(f64, @floatFromInt(column)) + 0.5);
    const j = (@as(f64, @floatFromInt(row)) + 0.5);
    switch (c) {
        // Rows from the top, as they are made.
        .rect => |b| return .{ .x = b.x0 + b.width() * i / @as(f64, @floatFromInt(columns)), .y = b.y1 - b.height() * j / @as(f64, @floatFromInt(rows)) },
        // Columns clockwise from the first border, rings outwards.
        .polar => |p| {
            const t = p.first - p.step * i;
            const r = p.r * j / @as(f64, @floatFromInt(rows));
            return .{ .x = p.c.x + r * @cos(t), .y = p.c.y + r * @sin(t) };
        },
    }
}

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

    /// Its centre, a corner, and how many sides.
    pub fn draw(self: *const RegularPolygon, s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        _ = self;
        const n = try numbers(5, at);
        return sk.composite.addPolygon(s, a, .{ .x = n[0], .y = n[1] }, .{ .x = n[2], .y = n[3] }, try count(n[4]), false);
    }

    /// The circles through its corners and touching its sides, and those.
    pub fn called(self: *const RegularPolygon, member: u32) []const u8 {
        return if (member == 0) "around" else if (member <= self.sides) "side" else if (member == self.sides + 1) "within" else "";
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

    /// Its middle, width, height, columns and rows.
    pub fn draw(self: *const RectArray, s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        _ = self;
        const n = try numbers(6, at);
        return sk.composite.addRect(s, a, try box(n[0..4]), try count(n[4]), try count(n[5]));
    }

    /// The lines beside its columns, left to right, and its rows, downwards.
    pub fn called(self: *const RectArray, member: u32) []const u8 {
        return if (member <= self.columns) "column" else if (member <= self.columns + 1 + self.rows) "row" else "";
    }

    pub fn cell(self: *const RectArray, s: *const Sketch, m: []const GeomId, column: u32, row: u32) OpError!sk.geom.Point {
        if (m.len < self.columns + self.rows + 2 or column >= self.columns or row >= self.rows) return error.NoSuchGeometry;
        return middle(try sk.arrays.cells(s, .{ .rect = .{ .left = m[0], .right = m[self.columns], .top = m[self.columns + 1], .bottom = m[self.columns + 1 + self.rows] } }), column, row, self.columns, self.rows);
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

    /// Its centre, radius, the angle it starts at, how far round it goes
    /// (clockwise), columns and rings.
    pub fn draw(self: *const PolarArray, s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        _ = self;
        const n = try numbers(7, at);
        return sk.composite.addPolar(s, a, .{ .x = n[0], .y = n[1] }, n[2], n[3], n[4], try count(n[5]), try count(n[6]));
    }

    /// How many rays it has: one more than its columns where it does not go
    /// all the way round.
    fn rays(self: *const PolarArray) u32 {
        return if (self.sweep >= 2 * std.math.pi - 1e-9) self.columns else self.columns + 1;
    }

    /// The point in its middle, the rays beside its columns, clockwise, and
    /// its rings, outwards (with the points that mark them on the first ray).
    pub fn called(self: *const PolarArray, member: u32) []const u8 {
        const n = self.rays();
        if (member == 0) return "centre";
        if (member <= n) return "ray";
        const k = member - n - 1;
        if (n > self.columns) return if (k < self.rings) "ring" else "";
        return if (k > 2 * (self.rings - 1)) "" else if (k % 2 == 0) "ring" else "mark";
    }

    pub fn cell(self: *const PolarArray, s: *const Sketch, m: []const GeomId, column: u32, row: u32) OpError!sk.geom.Point {
        const n = self.rays();
        if (m.len < n + 2 or column >= self.columns or row >= self.rings) return error.NoSuchGeometry;
        return middle(try sk.arrays.cells(s, .{ .polar = .{ .centre = m[0], .first = m[1], .second = m[1 + (1 % n)], .outer = m[m.len - 1] } }), column, row, self.columns, self.rings);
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

/// A guide for symmetric drawing (`guide.zig`): its line, and the copies of
/// what is drawn in it.
pub const Guide = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
    /// Its sections.
    copies: u32 = 4,
    /// What is drawn is turned into each section.
    rotary: bool = true,
    /// What is drawn is reflected, across a line `angle` (radians) from the
    /// guide's own.
    mirrored: bool = false,
    angle: f64 = 0,
    /// It takes what is drawn in it.
    on: bool = true,

    pub fn validate(self: *const Guide) bool {
        return self.copies >= 1 and self.copies <= 360;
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

/// One a script may draw from numbers (`draw`), its members called as
/// `library.zig` numbers them (`Members`).
fn Drawn(comptime class_name: []const u8, comptime name: []const u8, comptime Members: type, comptime make: fn (*Sketch, Allocator, []const f64) DrawError!sk.GroupId) type {
    return struct {
        pub const _class = .{ .scope = "zparades", .name = class_name, .extends = LibraryObject };
        pub const library_name = name;

        pub fn draw(self: *const @This(), s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
            _ = self;
            return make(s, a, at);
        }
        pub fn called(self: *const @This(), member: u32) []const u8 {
            _ = self;
            inline for (@typeInfo(Members).@"struct".decl_names) |n| if (@TypeOf(@field(Members, n)) == comptime_int and @field(Members, n) == member) return n;
            return "";
        }
    };
}

/// A box of a middle, width and height.
fn box(n: *const [4]f64) OpError!sk.geom.Box {
    if (!(n[2] > 0) or !(n[3] > 0)) return error.WrongKind;
    return .{ .x0 = n[0] - n[2] / 2, .y0 = n[1] - n[3] / 2, .x1 = n[0] + n[2] / 2, .y1 = n[1] + n[3] / 2 };
}

const library = sk.library;

/// Its middle, width and height.
pub const Rect = Drawn("Rect", "rect", library.Rect, struct {
    fn f(s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        return library.addRect(s, a, .centre, try box(try numbers(4, at)), false);
    }
}.f);
/// Its middle, width, height and corners' radius.
pub const RoundRect = Drawn("RoundRect", "round-rect", library.RoundRect, struct {
    fn f(s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        const n = try numbers(5, at);
        return library.addRoundRect(s, a, .centre, try box(n[0..4]), n[4], false);
    }
}.f);
pub const Circle = Library("Circle", "circle");
pub const Arc = Library("Arc", "arc");
pub const Arc3 = Library("ThreePointArc", "3-point arc");
pub const TangentArc = Library("TangentArc", "tangent arc");
pub const Ellipse = Library("Ellipse", "ellipse");
pub const EllipticalArc = Library("EllipticalArc", "elliptical arc");
/// Its ends' centres and radius.
pub const Slot = Drawn("Slot", "slot", library.Slot, struct {
    fn f(s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
        const n = try numbers(5, at);
        return library.addSlot(s, a, .{ .x = n[0], .y = n[1] }, .{ .x = n[2], .y = n[3] }, n[4], false);
    }
}.f);
fn arcSlot(comptime ends: library.ArcSlotEnds) fn (*Sketch, Allocator, []const f64) DrawError!sk.GroupId {
    return struct {
        fn f(s: *Sketch, a: Allocator, at: []const f64) DrawError!sk.GroupId {
            const n = try numbers(6, at);
            return library.addArcSlot(s, a, ends, .{ .x = n[0], .y = n[1] }, n[2], n[3], n[4], n[5], false);
        }
    }.f;
}
/// Its centre, radius, the angles it starts and ends at (anticlockwise),
/// and width.
pub const ArcSlot = Drawn("ArcSlot", "arc slot", library.ArcSlot, arcSlot(.round));
pub const ArcSlotFlat = Drawn("ArcSlotFlatEnds", "arc slot, flat ends", library.ArcSlot, arcSlot(.flat));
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
    return r.define(std.heap.page_allocator, &.{ .name = name, .scope = .{ .id = scope }, .kind = .{ .class = .{ .parent = .{ .id = classId(LibraryObject) } } } }) catch |e| switch (e) {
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

/// A linked copy of a group: where it is, is the sketch's
/// (`Symmetry.linked`).
pub const LinkedCopy = struct {
    pub const _class = .{ .scope = "zparades", .extends = Composite };
};

pub const classes = .{ Composite, Plain, RegularPolygon, RectArray, PolarArray, PolarGrid, Dial, Tessellation, Connection, Caption, LibraryObject, External, Symmetry, Offset, Guide, LinkedCopy } ++ library_classes;

/// The class called `name` that says how it is drawn from numbers.
pub fn drawable(name: []const u8) ?gom.TypeId {
    const r = reg();
    const t = r.lookup(r.lookup(.none, "zparades").?, name) orelse return null;
    if (!r.isA(t, classId(Composite)) or !gom.methods.respondsTo(r, t, Composite, .draw)) return null;
    return t;
}

/// The registry composite objects are made in: the host's, set before any
/// is made, with `classes` in its table (`gom.StaticWith`); else their own.
pub var registry: ?*gom.Registry = null;
/// Every composite class, in a table made at compile time.
const Types = gom.Static(classes);
var own: gom.Registry = .{ .base = &Types.table, .track = false };
var lock: std.atomic.Mutex = .unlocked;

/// The registry in use, every composite class in it.
pub fn reg() *gom.Registry {
    return registry orelse &own;
}

pub fn classId(comptime C: type) gom.TypeId {
    return reg().idOf(C).?;
}

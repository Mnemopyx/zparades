//! Groups: a tree over geometry and constraints (the owner, 2026-11-26).
//!
//! A group holds geometry, constraints and other groups. A composite
//! object (a regular polygon, an array, a connection, a caption) is a
//! sealed group of a kind, with that kind's construction properties: its
//! members are internal, edited only through those properties and the
//! transforms they leave free. Deconstructing it opens the group (its
//! members editable, still together); regrouping seals it again;
//! ungrouping removes the group, its members joining its parent.
//!
//! Grouping is two-way, and quick either way (the owner, 2026-11-26):
//!
//! - a group lists its own geometry, constraints and child groups;
//! - each geometry and each constraint names the innermost group holding
//!   it (`Geometry.group`, `Constraint.group`), so its peers are that
//!   group's members and its other groups are found up the parents.
//!
//! The groups form a tree: a primitive is in one innermost group and in
//! that group's ancestors, never in two groups side by side. A constraint
//! is in the innermost group holding all the geometry it names (the
//! reference geometry, the origin and axes, is in none), so one between a
//! member and anything outside belongs to the level outside: an external
//! constraint, editable there.
//!
//! Only the primitives' side is saved: a group's member lists are rebuilt
//! from it (`rebuild`), so the two directions cannot disagree in a file.
//! Every change goes through this file, which keeps both.
//!
//! Members stay in their sketch's one solve: sealing is an editing rule,
//! not a solve of its own (the owner, 2026-11-26).

const std = @import("std");
const geometry = @import("geometry.zig");
const gom = @import("gom4z");
pub const objects = @import("objects.zig");
const units = @import("zparades_2d").units;
const topo = @import("zparades_2d");
const geom = topo.curve;

const Allocator = std.mem.Allocator;
const Geometry = geometry.Geometry;
const Constraint = geometry.Constraint;
const GeomId = geometry.GeomId;
const ConstraintId = geometry.ConstraintId;

pub const GroupId = geometry.GroupId;
pub const none = geometry.no_group;

/// What a group was made as.
pub const Kind = enum {
    /// Grouped by hand (or a composite whose shape no longer holds).
    plain,
    regular_polygon,
    rect_array,
    polar_array,
    /// A polar grid, a macro object: one `geometry.PolarGrid`, its counts
    /// properties (`columns`, `rings`).
    polar_grid,
    /// A dial, a polar grid's style: one `geometry.PolarGrid` with its
    /// `dial` set, its properties `large`, `small`, `clockwise`.
    dial,
    /// A tessellation, a macro object: one `geometry.Tessellation`, its
    /// tile's sides and `whole` properties.
    tessellation,
    connection,
    caption,
    /// A library object (the owner, 2026-11-28): made by one tool or one
    /// library call, its type its object's class (`Group.typeName`: so an
    /// older Graven that does not know the type still loads it), its size
    /// and shape read and set through its parameters (`Group.params`).
    library,
    /// The copies of a symmetry (Mnemopyx, 2026-12-23; the sketch module's
    /// `symmetry.zig`): reflected across a line, turned about a centre, or
    /// both; each following its original, which is not a member. A macro
    /// object: its count and whether it reflects are properties.
    symmetry,
    /// Curves parallel to others, a distance off them (the sketch module's
    /// `offset.zig`), each following its original, which is not a member.
    /// A macro object: its distance is an unknown of the sketch.
    offset,
    /// Geometry brought in from outside the sketch (the owner, 2026-12-01:
    /// a 3D reference's edges or faces projected into it): fixed curves,
    /// to constrain to, ink or trace, never moved; its properties name
    /// where it came from (a 3D reference's ID, `reference`, and its face,
    /// `face`), so it can be brought in again when that changes.
    external,
    /// A guide for symmetric drawing (`guide.zig`): its line, and the
    /// copies of what is drawn in it.
    guide,
    /// A linked copy of a group (Mnemopyx, 2026-12-31; the sketch module's
    /// `linked.zig`): each of its geometry follows the group's, at a place
    /// and turn of its own. A macro object.
    linked,
};

/// A library object's parameter (the owner, 2026-11-28): not a
/// constraint, but a measurement. Read, it measures the object's geometry
/// as it is now; applied, it holds that measurement at a value for one
/// solve, then lets go, so the object stays free to be dragged. Its
/// contract (equal radii, tangency, perpendicular sides …) is its own
/// constraints'.
pub const Param = struct {
    /// Unique within its object, never reused: what outside references
    /// hold once they have found it by name.
    id: u32,
    /// Short, for reference: `w`, `h`, `r`.
    name: []const u8,
    /// What it is: a length or an angle.
    dimension: units.Dimension = .length,
    /// What it measures: a dimension over the object's own points and
    /// edges (a distance from a point to a side, a radius, an angle), its
    /// value unused.
    measure: Constraint,
};

/// A construction property as older files held it (a name and a value):
/// read into the group's object (`Group._upgrade`).
pub const Prop = struct {
    name: []const u8,
    value: f64,
};

/// What its transforms are relative to: an origin and a direction
/// (radians from the x axis). A plain group's is its own; a composite's
/// comes from its geometry (its centre, its first corner), and this is
/// unused.
pub const Frame = struct {
    x: f64 = 0,
    y: f64 = 0,
    angle: f64 = 0,
};

/// A box's corners, counter-clockwise from the lower left, as its sides
/// begin.
pub const Corner = enum(u8) {
    bottom_left,
    bottom_right,
    top_right,
    top_left,

    /// The one at `p`, `q` being the opposite one.
    pub fn at(p: geom.Point, q: geom.Point) Corner {
        return if (p.y <= q.y) (if (p.x <= q.x) .bottom_left else .bottom_right) else if (p.x <= q.x) .top_left else .top_right;
    }
};

pub const Group = struct {
    parent: GroupId = none,
    kind: Kind = .plain,
    /// An object (members not editable) rather than an open group.
    sealed: bool = false,
    /// Ungrouped: kept so IDs hold, holding nothing.
    removed: bool = false,
    /// Its type and construction properties (sides, columns, rings, sweep
    /// …): an object of a class extending `objects.Composite`
    /// (`objects.zig`), made when a property is first set. Null: none.
    object: gom.Ref(objects.Composite) = .{},
    /// Parameters as older files held them, on the group: moved onto its
    /// object on reading (`_upgrade`); always empty after.
    legacy_params: std.ArrayList(Param) = .empty,
    frame: Frame = .{},
    /// Its transform (the owner, 2026-11-29): rotate, skew, scale (any 2D
    /// matrix) about its frame's origin, over its members as they are:
    /// they keep their own coordinates, and its own constraints act on
    /// those (before the transform); a constraint from a member to
    /// anything outside sees the member transformed.
    xf: geom.Transform = .{},
    /// A move after the transform, kept so that the pivot can follow its
    /// members (`Groups.reanchor`) with the drawing unchanged.
    shift: geom.Point = .{ .x = 0, .y = 0 },
    /// The point it turns about (the owner, 2026-11-29: its middle unless
    /// another point is chosen): any point of the sketch, its own or
    /// another's, followed as it moves. Null: its middle.
    pivot: ?geometry.PointRef = null,
    /// Drawn by places on it (a circle's diameter or three points, an
    /// ellipse's axis), not about its centre: its centre is only where
    /// they put it, and not its origin (the sketch module's `origin.zig`).
    through: bool = false,
    /// Drawn from one of its corners, which is then its origin (Mnemopyx,
    /// 2026-12-30: "the initial corner of a drawn object becomes its
    /// origin"). Null: about its centre, or not known.
    corner: ?Corner = null,
    /// Its own members (not those of its child groups). Rebuilt from the
    /// primitives, never saved.
    geometry: std.ArrayList(GeomId) = .empty,
    constraints: std.ArrayList(ConstraintId) = .empty,
    children: std.ArrayList(GroupId) = .empty,
    /// Its members' own coordinates to the sketch's: its transform, then
    /// its parents'. Made again from `xf` (`Groups.updateMatrices`).
    mat: geom.Affine = .{},

    pub const _fields = .{ .geometry = .unsaved, .constraints = .unsaved, .children = .unsaved, .mat = .unsaved, .legacy_params = .{ .was = "params" } };

    /// Its object's base part (`objects.Composite`): its parameters and
    /// what every composite has. Null without an object.
    pub fn base(g: *const Group) ?*objects.Composite {
        if (g.object.isNull()) return null;
        return objects.reg().partAs(objects.Composite, g.object.obj().?);
    }

    /// Its parameters, in the order shown (none without an object).
    pub fn paramList(g: *const Group) []Param {
        return if (g.base()) |b| b.params.items else &.{};
    }

    /// Its object, made as its kind's class if it has none.
    pub fn ensureObject(g: *Group, a: Allocator) Allocator.Error!*objects.Composite {
        if (g.object.isNull()) g.object = .of(objects.reg().create(a, g.classFor()) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        });
        return g.base().?;
    }

    /// An older file's `props` (names and values) into an object of its
    /// kind's class.
    pub fn _upgrade(g: *Group, old: *const gom.serial.Old) !void {
        // Parameters, once on the group: now on its object.
        if (g.legacy_params.items.len > 0) {
            const b = try g.ensureObject(old.data);
            b.params = g.legacy_params;
            var next: u32 = 0;
            for (b.params.items) |p| next = @max(next, p.id + 1);
            if (old.get("next_param")) |n| if (n == .integer) {
                next = @max(next, @as(u32, @intCast(@max(0, n.integer))));
            };
            b.next_param = next;
            g.legacy_params = .empty;
        }
        // A library object's type, once a name beside it: now its class.
        if (old.get("type_name")) |n| if (n == .string and n.string.len > 0) try g.setLibraryClass(old.data, n.string);
        const v = old.get("props") orelse return;
        if (v != .array) return;
        for (v.array.items) |item| {
            if (item != .object) continue;
            const n = item.object.get("name") orelse continue;
            const x = item.object.get("value") orelse continue;
            if (n != .string) continue;
            const value: f64 = switch (x) {
                .float => |f| f,
                .integer => |i| @floatFromInt(i),
                else => continue,
            };
            g.putProp(old.data, n.string, value) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            };
        }
    }

    /// The class its object is (or would be) of: its kind's.
    pub fn classFor(g: *const Group) gom.TypeId {
        const o = objects;
        return switch (g.kind) {
            .plain => o.classId(o.Plain),
            .regular_polygon => o.classId(o.RegularPolygon),
            .rect_array => o.classId(o.RectArray),
            .polar_array => o.classId(o.PolarArray),
            .polar_grid => o.classId(o.PolarGrid),
            .dial => o.classId(o.Dial),
            .tessellation => o.classId(o.Tessellation),
            .connection => o.classId(o.Connection),
            .caption => o.classId(o.Caption),
            .library => if (!g.object.isNull() and objects.reg().isA(g.object.obj().?.type, o.classId(o.LibraryObject))) g.object.obj().?.type else o.classId(o.LibraryObject),
            .external => o.classId(o.External),
            .symmetry => o.classId(o.Symmetry),
            .offset => o.classId(o.Offset),
            .guide => o.classId(o.Guide),
            .linked => o.classId(o.LinkedCopy),
        };
    }

    /// Sets construction property `name`, making its object if it has
    /// none, or making it again as its kind's class (its fields carried
    /// over by name) when its kind has changed since.
    pub fn putProp(g: *Group, a: Allocator, name: []const u8, value: f64) (Allocator.Error || error{NoSuchProperty})!void {
        const r = objects.reg();
        if (g.object.isNull()) {
            g.object = .of(r.create(a, g.classFor()) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => unreachable,
            });
        } else if (r.fieldOf(g.object.obj().?, name) == null) {
            try g.recast(a);
        }
        const f = r.fieldOf(g.object.obj().?, name) orelse return error.NoSuchProperty;
        if (!r.setNumber(f.ptr, f.type, value)) return error.NoSuchProperty;
    }

    /// A library object's type name (`round-rect`): its class's
    /// (`objects.libraryName`); empty for other kinds.
    pub fn typeName(g: *const Group) []const u8 {
        if (g.object.isNull()) return "";
        return objects.libraryName(g.object.obj().?.type);
    }

    /// Makes it a library object of type `name` (its object of that class,
    /// what it had carried over).
    pub fn setLibraryClass(g: *Group, a: Allocator, name: []const u8) Allocator.Error!void {
        const t = try objects.libraryClass(name);
        if (g.object.isNull()) {
            g.object = .of(objects.reg().create(a, t) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => unreachable,
            });
        } else try g.recastTo(a, t);
    }

    /// Its object made again as its kind's class, the fields both have
    /// carried over by name.
    fn recast(g: *Group, a: Allocator) Allocator.Error!void {
        try g.recastTo(a, g.classFor());
    }

    fn recastTo(g: *Group, a: Allocator, t: gom.TypeId) Allocator.Error!void {
        const r = objects.reg();
        if (g.object.isNull() or g.object.obj().?.type == t) return;
        const n = r.create(a, t) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };
        const old = g.object.obj().?;
        var at = old.type;
        while (at != .none) {
            const c = r.get(at).?.type.class;
            for (r.get(c.part).?.type.@"struct".fields) |f| {
                const from = r.fieldOf(old, f.name) orelse continue;
                const to = r.fieldOf(n, f.name) orelse continue;
                if (r.number(from.ptr, from.type)) |x| _ = r.setNumber(to.ptr, to.type, x);
            }
            at = c.parent;
        }
        // The parameters move over (the list, not a copy).
        const ob = r.partAs(objects.Composite, old).?;
        const nb = r.partAs(objects.Composite, n).?;
        nb.params = ob.params;
        nb.next_param = ob.next_param;
        ob.params = .empty;
        r.destroy(a, old);
        g.object = .of(n);
    }

    /// Its own transform's matrix (its parents' left out).
    pub fn own(g: *const Group) geom.Affine {
        return g.xf.about(.{ .x = g.frame.x, .y = g.frame.y }).then(geom.Affine.translate(g.shift.x, g.shift.y));
    }

    /// A construction property's value, if it has it.
    pub fn prop(g: *const Group, name: []const u8) ?f64 {
        if (g.object.isNull()) return null;
        const r = objects.reg();
        const f = r.fieldOf(g.object.obj().?, name) orelse return null;
        return r.number(f.ptr, f.type);
    }

    /// A parameter by its ID.
    pub fn param(g: *const Group, id: u32) ?*const Param {
        for (g.paramList()) |*p| if (p.id == id) return p;
        return null;
    }

    /// A parameter by its name (to be held by its ID after).
    pub fn paramNamed(g: *const Group, name: []const u8) ?*const Param {
        for (g.paramList()) |*p| if (std.mem.eql(u8, p.name, name)) return p;
        return null;
    }
};

pub const Error = Allocator.Error || error{ NoSuchGroup, NotSiblings, Sealed, NameTaken, NoSuchProperty };

pub const Groups = struct {
    list: std.ArrayList(Group) = .empty,
    /// Whether any group has a transform (none: every matrix is the
    /// identity, and solving skips mapping).
    transformed: bool = false,

    pub const _fields = .{ .transformed = .unsaved };

    /// Each group's `mat` made again from the transforms.
    pub fn updateMatrices(gs: *Groups) void {
        gs.transformed = false;
        for (gs.list.items) |g| if (!g.removed and (!g.xf.isIdentity() or g.shift.x != 0 or g.shift.y != 0)) {
            gs.transformed = true;
        };
        for (gs.list.items, 0..) |*g, i| g.mat = gs.chain(@intCast(i));
    }

    fn chain(gs: *const Groups, id: GroupId) geom.Affine {
        var m: geom.Affine = .identity;
        var at = id;
        var guard: usize = 0;
        while (at != none and at < gs.list.items.len and guard < 64) : (guard += 1) {
            const g = &gs.list.items[at];
            if (!g.removed) m = m.then(g.own());
            at = g.parent;
        }
        return m;
    }

    /// Group `id`'s members' coordinates to the sketch's.
    pub fn matrix(gs: *const Groups, id: GroupId) geom.Affine {
        if (!gs.transformed or id == none or id >= gs.list.items.len) return .identity;
        return gs.list.items[id].mat;
    }

    /// Sets group `id`'s transform; its frame's origin (the pivot) to
    /// `pivot` (its members' coordinates) when given.
    pub fn setTransform(gs: *Groups, id: GroupId, xf: geom.Transform, pivot: ?geom.Point) Error!void {
        const g = try gs.get(id);
        if (pivot) |p| {
            g.frame.x = p.x;
            g.frame.y = p.y;
        }
        g.xf = xf;
        gs.updateMatrices();
    }

    /// Moves group `id`'s pivot to `pivot` (its members' coordinates),
    /// its drawing unchanged: the difference the transform makes there
    /// goes into its shift.
    pub fn reanchor(gs: *Groups, id: GroupId, pivot: geom.Point) Error!void {
        const g = try gs.get(id);
        const m = g.xf.linear();
        const d: geom.Point = .{ .x = pivot.x - g.frame.x, .y = pivot.y - g.frame.y };
        const md = m.apply(d);
        g.shift.x += md.x - d.x;
        g.shift.y += md.y - d.y;
        g.frame.x = pivot.x;
        g.frame.y = pivot.y;
        gs.updateMatrices();
    }

    pub fn deinit(gs: *Groups, a: Allocator) void {
        for (gs.list.items) |*g| freeGroup(g, a);
        gs.list.deinit(a);
    }

    fn freeGroup(g: *Group, a: Allocator) void {
        if (g.base()) |b| {
            for (b.params.items) |p| a.free(p.name);
            b.params.deinit(a);
        }
        if (!g.object.isNull()) objects.reg().destroy(a, g.object.obj().?);
        g.object = .{};
        for (g.legacy_params.items) |p| a.free(p.name);
        g.legacy_params.deinit(a);
        g.geometry.deinit(a);
        g.constraints.deinit(a);
        g.children.deinit(a);
    }

    /// A copy in `a`, sharing nothing with this one.
    pub fn clone(gs: *const Groups, a: Allocator) Allocator.Error!Groups {
        var c: Groups = .{ .transformed = gs.transformed };
        errdefer c.deinit(a);
        for (gs.list.items) |g| {
            // (All of it, but for what it owns, copied below.)
            var plain = g;
            plain.object = .{};
            plain.legacy_params = .empty;
            plain.geometry = .empty;
            plain.constraints = .empty;
            plain.children = .empty;
            try c.list.append(a, plain);
            const at = &c.list.items[c.list.items.len - 1];
            if (!g.object.isNull()) at.object = .of(objects.reg().clone(a, g.object.obj().?) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => unreachable,
            });
            if (at.base()) |b| {
                // The clone shares the original's list: a list of its own.
                const src = b.params.items;
                b.params = .empty;
                for (src) |p| {
                    var q = p;
                    q.name = try a.dupe(u8, p.name);
                    try b.params.append(a, q);
                }
            }
            try at.geometry.appendSlice(a, g.geometry.items);
            try at.constraints.appendSlice(a, g.constraints.items);
            try at.children.appendSlice(a, g.children.items);
        }
        return c;
    }

    pub fn get(gs: *const Groups, id: GroupId) Error!*Group {
        if (id == none or id >= gs.list.items.len or gs.list.items[id].removed) return error.NoSuchGroup;
        return &gs.list.items[id];
    }

    /// The group directly holding group `id` (`none` at the top).
    pub fn parentOf(gs: *const Groups, id: GroupId) GroupId {
        if (id == none or id >= gs.list.items.len) return none;
        return gs.list.items[id].parent;
    }

    /// Whether group `inner` is `outer` or inside it.
    pub fn within(gs: *const Groups, inner: GroupId, outer: GroupId) bool {
        if (outer == none) return true;
        var at = inner;
        while (at != none) : (at = gs.parentOf(at)) if (at == outer) return true;
        return false;
    }

    /// The outermost sealed group holding group `id`, or `id` itself when
    /// sealed and in none (`none` when nothing round it is sealed): the
    /// object a click on its member chooses.
    pub fn objectOf(gs: *const Groups, id: GroupId) GroupId {
        var found: GroupId = none;
        var at = id;
        while (at != none) : (at = gs.parentOf(at)) {
            if (gs.list.items[at].sealed) found = at;
        }
        return found;
    }

    fn depth(gs: *const Groups, id: GroupId) usize {
        var n: usize = 0;
        var at = id;
        while (at != none) : (at = gs.parentOf(at)) n += 1;
        return n;
    }

    /// The innermost group holding both `x` and `y`.
    pub fn common(gs: *const Groups, x: GroupId, y: GroupId) GroupId {
        var a_ = x;
        var b_ = y;
        var da = gs.depth(a_);
        var db = gs.depth(b_);
        while (da > db) : (da -= 1) a_ = gs.parentOf(a_);
        while (db > da) : (db -= 1) b_ = gs.parentOf(b_);
        while (a_ != b_) {
            a_ = gs.parentOf(a_);
            b_ = gs.parentOf(b_);
        }
        return a_;
    }

    /// The group constraint `c` belongs in: the innermost holding all the
    /// geometry it names.
    pub fn home(gs: *const Groups, geo: []const Geometry, c: Constraint) GroupId {
        // A set reaches past any one object.
        if (c.kind == .member) return none;
        var buf: [4]geometry.Ref = undefined;
        const rs = geometry.refs(c, &buf);
        if (rs.len == 0) return none;
        var at: GroupId = groupOfRef(geo, rs[0]);
        for (rs[1..]) |r| at = gs.common(at, groupOfRef(geo, r));
        return at;
    }

    fn groupOfRef(geo: []const Geometry, r: geometry.Ref) GroupId {
        const g = switch (r) {
            .point => |p| p.geom,
            .geom => |g| g,
        };
        return if (g < geo.len) geo[g].group else none;
    }

    fn listOf(gs: *Groups, id: GroupId) ?*Group {
        return if (id == none or id >= gs.list.items.len) null else &gs.list.items[id];
    }

    fn take(list: anytype, v: anytype) void {
        for (list.items, 0..) |x, i| if (x == v) {
            _ = list.orderedRemove(i);
            return;
        };
    }

    /// Makes a group of geometry `geoms` and groups `groups`, all directly
    /// in one group (or none), as a child of it. Constraints there that
    /// now name only the new group's geometry move into it. Returns its ID.
    pub fn make(gs: *Groups, a: Allocator, geo: []Geometry, cons: []Constraint, geoms: []const GeomId, groups: []const GroupId, kind: Kind, sealed: bool) Error!GroupId {
        var parent: ?GroupId = null;
        for (geoms) |g| {
            const p = geo[g].group;
            if (parent) |q| {
                if (q != p) return error.NotSiblings;
            } else parent = p;
        }
        for (groups) |g| {
            _ = try gs.get(g);
            const p = gs.parentOf(g);
            if (parent) |q| {
                if (q != p) return error.NotSiblings;
            } else parent = p;
        }
        const up = parent orelse none;
        const id: GroupId = @intCast(gs.list.items.len);
        try gs.list.append(a, .{ .parent = up, .kind = kind, .sealed = sealed });
        if (gs.listOf(up)) |p| try p.children.append(a, id);
        const me = &gs.list.items[id];
        for (geoms) |g| {
            if (gs.listOf(up)) |p| take(&p.geometry, g);
            geo[g].group = id;
            try me.geometry.append(a, g);
        }
        for (groups) |g| {
            if (gs.listOf(up)) |p| take(&p.children, g);
            gs.list.items[g].parent = id;
            try me.children.append(a, g);
        }
        // Constraints at the parent's level that are now wholly inside. One
        // on another group's geometry alone (a dimension the user put on a
        // library object, `userHome`) stays; on a child's, it comes along
        // at this level, not into the child.
        for (cons, 0..) |*c, ci| if (c.group == up) {
            var h = gs.home(geo, c.*);
            while (h != none and h != id) h = gs.parentOf(h);
            if (h == id) {
                if (gs.listOf(up)) |p| take(&p.constraints, @as(ConstraintId, @intCast(ci)));
                c.group = id;
                try gs.list.items[id].constraints.append(a, @intCast(ci));
            }
        };
        return id;
    }

    /// Puts geometry `geoms` (wherever they are) directly in group `id`,
    /// and every constraint naming them where it now belongs: how a
    /// composite object is filled again when rebuilt.
    pub fn adopt(gs: *Groups, a: Allocator, geo: []Geometry, cons: []Constraint, id: GroupId, geoms: []const GeomId) Error!void {
        _ = try gs.get(id);
        for (geoms) |g| {
            if (gs.listOf(geo[g].group)) |p| take(&p.geometry, g);
            geo[g].group = id;
            try gs.list.items[id].geometry.append(a, g);
        }
        for (cons, 0..) |*c, ci| {
            var touches = false;
            for (geoms) |g| if (geometry.refersTo(c.*, g)) {
                touches = true;
                break;
            };
            if (!touches) continue;
            const h = gs.home(geo, c.*);
            if (h == c.group) continue;
            if (gs.listOf(c.group)) |p| take(&p.constraints, @as(ConstraintId, @intCast(ci)));
            c.group = h;
            if (gs.listOf(h)) |p| try p.constraints.append(a, @intCast(ci));
        }
    }

    /// Takes group `id`'s own geometry out of it, into no group (before
    /// it is removed and made again).
    pub fn release(gs: *Groups, geo: []Geometry, id: GroupId) Error!void {
        const g = try gs.get(id);
        for (g.geometry.items) |m| geo[m].group = none;
        g.geometry.clearRetainingCapacity();
    }

    /// Removes group `id`: its geometry, constraints and groups join its
    /// parent. Its ID stays taken.
    pub fn ungroup(gs: *Groups, a: Allocator, geo: []Geometry, cons: []Constraint, id: GroupId) Error!void {
        const g = try gs.get(id);
        const up = g.parent;
        for (g.geometry.items) |m| {
            geo[m].group = up;
            if (gs.listOf(up)) |p| try p.geometry.append(a, m);
        }
        for (g.constraints.items) |m| {
            cons[m].group = up;
            if (gs.listOf(up)) |p| try p.constraints.append(a, m);
        }
        for (g.children.items) |m| {
            gs.list.items[m].parent = up;
            if (gs.listOf(up)) |p| try p.children.append(a, m);
        }
        if (gs.listOf(up)) |p| take(&p.children, id);
        const at = &gs.list.items[id];
        freeGroup(at, a);
        at.* = .{ .parent = none, .removed = true };
    }

    /// Removes group `id` and every group inside it (their geometry is
    /// the caller's to remove). Their IDs stay taken.
    pub fn remove(gs: *Groups, a: Allocator, id: GroupId) Error!void {
        const g = try gs.get(id);
        if (gs.listOf(g.parent)) |p| take(&p.children, id);
        gs.drop(a, id);
    }

    fn drop(gs: *Groups, a: Allocator, id: GroupId) void {
        const kids = gs.list.items[id].children.items;
        for (kids) |c| gs.drop(a, c);
        const at = &gs.list.items[id];
        freeGroup(at, a);
        at.* = .{ .parent = none, .removed = true };
    }

    /// Deconstructs object `id`: its members become editable, still
    /// together; its kind and properties are kept as what it was made as.
    pub fn open(gs: *Groups, id: GroupId) Error!void {
        (try gs.get(id)).sealed = false;
    }

    /// Seals group `id` again: as its kind when `holds` (its kind's
    /// constraints all still hold: the caller checks), else as an object
    /// of no kind (the owner, 2026-11-26).
    pub fn seal(gs: *Groups, id: GroupId, holds: bool) Error!void {
        const g = try gs.get(id);
        g.sealed = true;
        if (!holds) g.kind = .plain;
    }

    pub fn setProp(gs: *Groups, a: Allocator, id: GroupId, name: []const u8, value: f64) Error!void {
        const g = try gs.get(id);
        try g.putProp(a, name, value);
    }

    /// Names library object `id`'s type.
    pub fn setTypeName(gs: *Groups, a: Allocator, id: GroupId, name: []const u8) Error!void {
        try (try gs.get(id)).setLibraryClass(a, name);
    }

    /// Adds a parameter to group `id`, measuring `measure` (a dimension
    /// over its geometry); returns its ID.
    pub fn addParam(gs: *Groups, a: Allocator, id: GroupId, name: []const u8, dimension: units.Dimension, measure: Constraint) Error!u32 {
        const g = try gs.get(id);
        if (g.paramNamed(name) != null) return error.NameTaken;
        const b = try g.ensureObject(a);
        const pid = b.next_param;
        // It measures the object as it is in its own coordinates (before
        // its transform).
        var mc = measure;
        mc.group = id;
        try b.params.append(a, .{ .id = pid, .name = try a.dupe(u8, name), .dimension = dimension, .measure = mc });
        b.next_param += 1;
        return pid;
    }

    /// Geometry `g` was added inside group `id` (a builder's, for one).
    pub fn addGeometry(gs: *Groups, a: Allocator, geo: []Geometry, g: GeomId, id: GroupId) Error!void {
        if (id != none) _ = try gs.get(id);
        if (gs.listOf(geo[g].group)) |p| take(&p.geometry, g);
        geo[g].group = id;
        if (gs.listOf(id)) |p| try p.geometry.append(a, g);
    }

    /// Where a constraint the user adds belongs: its `home`, but outside
    /// any library object round it. A library object's group holds only
    /// its contract (the constraints made with it); a dimension the user
    /// puts on it (pinning its width) is the user's, at the level outside,
    /// editable there and kept when it is exploded.
    /// One measured against the sketch's axes (`geometry.axisBound`:
    /// horizontal, vertical, fixed, along x or y) names the frame outside
    /// every group, so it belongs there, whatever object its geometry is
    /// in: a polygon's side made horizontal is the user's, not the
    /// polygon's contract, and it turns the polygon.
    pub fn userHome(gs: *const Groups, geo: []const Geometry, c: Constraint) GroupId {
        if (geometry.axisBound(c)) return none;
        var h = gs.home(geo, c);
        while (h != none and h < gs.list.items.len and gs.list.items[h].kind == .library) h = gs.parentOf(h);
        return h;
    }

    /// Constraint `c`, just added (the last), is put where it belongs
    /// (`userHome`: a builder's contract is moved into its object when the
    /// object is made).
    pub fn constraintAdded(gs: *Groups, a: Allocator, geo: []const Geometry, cons: []Constraint, c: ConstraintId) Allocator.Error!void {
        const h = gs.userHome(geo, cons[c]);
        cons[c].group = h;
        if (gs.listOf(h)) |p| try p.constraints.append(a, c);
    }

    /// Constraint `c` (in group `in`) is about to be removed from the
    /// list, so the IDs after it come down by one.
    pub fn constraintRemoved(gs: *Groups, in: GroupId, c: ConstraintId) void {
        if (gs.listOf(in)) |p| take(&p.constraints, c);
        for (gs.list.items) |*g| for (g.constraints.items) |*k| {
            if (k.* > c) k.* -= 1;
        };
    }

    /// The member lists, made again from the primitives' groups and the
    /// groups' parents (after reading a file).
    pub fn rebuild(gs: *Groups, a: Allocator, geo: []Geometry, cons: []Constraint) Allocator.Error!void {
        for (gs.list.items) |*g| {
            g.geometry.clearRetainingCapacity();
            g.constraints.clearRetainingCapacity();
            g.children.clearRetainingCapacity();
        }
        const n = gs.list.items.len;
        for (gs.list.items, 0..) |g, i| {
            if (g.removed) continue;
            if (g.parent != none and g.parent < n) try gs.list.items[g.parent].children.append(a, @intCast(i));
        }
        // Parameters measure in their object's own coordinates.
        for (gs.list.items, 0..) |*g, i| for (g.paramList()) |*p| {
            p.measure.group = @intCast(i);
        };
        for (geo, 0..) |*g, i| {
            if (g.group == none) continue;
            if (g.group >= n or gs.list.items[g.group].removed) {
                g.group = none;
                continue;
            }
            try gs.list.items[g.group].geometry.append(a, @intCast(i));
        }
        for (cons, 0..) |*c, i| {
            if (c.group == none) continue;
            if (c.group >= n or gs.list.items[c.group].removed) {
                c.group = none;
                continue;
            }
            try gs.list.items[c.group].constraints.append(a, @intCast(i));
        }
        gs.updateMatrices();
    }

    /// Everything inside group `id`, its child groups' too.
    pub fn internalGeometry(gs: *const Groups, a: Allocator, id: GroupId, out: *std.ArrayList(GeomId)) Error!void {
        const g = try gs.get(id);
        try out.appendSlice(a, g.geometry.items);
        for (g.children.items) |c| try gs.internalGeometry(a, c, out);
    }

    pub fn internalConstraints(gs: *const Groups, a: Allocator, id: GroupId, out: *std.ArrayList(ConstraintId)) Error!void {
        const g = try gs.get(id);
        try out.appendSlice(a, g.constraints.items);
        for (g.children.items) |c| try gs.internalConstraints(a, c, out);
    }
};

// Tests ----------------------------------------------------------------------

const testing = std.testing;

fn pointAt(v: u32) Geometry {
    return .{ .kind = .{ .point = .{ .x = v, .y = v + 1 } } };
}

fn coincident(p: GeomId, q: GeomId) Constraint {
    return .{ .kind = .{ .coincident = .{ .{ .geom = p }, .{ .geom = q } } } };
}

test "grouping is two-way: a group lists its members, a member names its group" {
    const a = testing.allocator;
    var geo = [_]Geometry{ pointAt(0), pointAt(2), pointAt(4), pointAt(6) };
    var cons = [_]Constraint{ coincident(0, 1), coincident(1, 2), coincident(2, 3) };
    var gs: Groups = .{};
    defer gs.deinit(a);
    const g = try gs.make(a, &geo, &cons, &.{ 0, 1, 2 }, &.{}, .regular_polygon, true);
    try testing.expectEqual(g, geo[1].group);
    try testing.expectEqual(none, geo[3].group);
    try testing.expectEqualSlices(GeomId, &.{ 0, 1, 2 }, (try gs.get(g)).geometry.items);
    // Wholly inside: internal; reaching out to point 3: external, outside.
    try testing.expectEqualSlices(ConstraintId, &.{ 0, 1 }, (try gs.get(g)).constraints.items);
    try testing.expectEqual(none, cons[2].group);
    try testing.expectEqual(g, gs.objectOf(geo[0].group));
}

test "nested groups: a constraint lives in the innermost group holding its geometry" {
    const a = testing.allocator;
    var geo = [_]Geometry{ pointAt(0), pointAt(2), pointAt(4), pointAt(6) };
    var cons = [_]Constraint{ coincident(0, 1), coincident(1, 2), coincident(2, 3) };
    var gs: Groups = .{};
    defer gs.deinit(a);
    const inner = try gs.make(a, &geo, &cons, &.{ 0, 1 }, &.{}, .connection, true);
    const outer = try gs.make(a, &geo, &cons, &.{2}, &.{inner}, .caption, true);
    try testing.expectEqual(inner, cons[0].group);
    try testing.expectEqual(outer, cons[1].group);
    try testing.expectEqual(none, cons[2].group);
    try testing.expectEqual(outer, gs.parentOf(inner));
    try testing.expect(gs.within(inner, outer));
    // A click on the inner member chooses the outer object.
    try testing.expectEqual(outer, gs.objectOf(geo[0].group));
    var all: std.ArrayList(GeomId) = .empty;
    defer all.deinit(a);
    try gs.internalGeometry(a, outer, &all);
    try testing.expectEqual(@as(usize, 3), all.items.len);
    // Members of different groups cannot be grouped together.
    try testing.expectError(error.NotSiblings, gs.make(a, &geo, &cons, &.{ 0, 3 }, &.{}, .plain, false));
}

test "deconstruct, regroup, ungroup" {
    const a = testing.allocator;
    var geo = [_]Geometry{ pointAt(0), pointAt(2), pointAt(4) };
    var cons = [_]Constraint{coincident(0, 1)};
    var gs: Groups = .{};
    defer gs.deinit(a);
    const g = try gs.make(a, &geo, &cons, &.{ 0, 1 }, &.{}, .regular_polygon, true);
    try gs.setProp(a, g, "sides", 5);
    try gs.open(g);
    try testing.expect(!(try gs.get(g)).sealed);
    try testing.expectEqual(@as(?f64, 5), (try gs.get(g)).prop("sides"));
    // Its shape no longer holds: an object of no kind.
    try gs.seal(g, false);
    try testing.expectEqual(Kind.plain, (try gs.get(g)).kind);
    try gs.ungroup(a, &geo, &cons, g);
    try testing.expectEqual(none, geo[0].group);
    try testing.expectEqual(none, cons[0].group);
    try testing.expectError(error.NoSuchGroup, gs.get(g));
}

test "removing a constraint keeps the groups' constraint IDs right; rebuild from the primitives" {
    const a = testing.allocator;
    var geo = [_]Geometry{ pointAt(0), pointAt(2), pointAt(4), pointAt(6) };
    var cons_list: std.ArrayList(Constraint) = .empty;
    defer cons_list.deinit(a);
    try cons_list.appendSlice(a, &.{ coincident(2, 3), coincident(0, 1), coincident(1, 0) });
    var gs: Groups = .{};
    defer gs.deinit(a);
    const g = try gs.make(a, &geo, cons_list.items, &.{ 0, 1 }, &.{}, .plain, false);
    try testing.expectEqualSlices(ConstraintId, &.{ 1, 2 }, (try gs.get(g)).constraints.items);
    gs.constraintRemoved(cons_list.items[0].group, 0);
    _ = cons_list.orderedRemove(0);
    try testing.expectEqualSlices(ConstraintId, &.{ 0, 1 }, (try gs.get(g)).constraints.items);
    try cons_list.append(a, coincident(0, 1));
    try gs.constraintAdded(a, &geo, cons_list.items, 2);
    try testing.expectEqualSlices(ConstraintId, &.{ 0, 1, 2 }, (try gs.get(g)).constraints.items);
    // As read from a file: the lists made again from the primitives.
    var copy = try gs.clone(a);
    defer copy.deinit(a);
    for (copy.list.items) |*x| {
        x.geometry.clearRetainingCapacity();
        x.constraints.clearRetainingCapacity();
    }
    try copy.rebuild(a, &geo, cons_list.items);
    try testing.expectEqualSlices(GeomId, &.{ 0, 1 }, (try copy.get(g)).geometry.items);
    try testing.expectEqualSlices(ConstraintId, &.{ 0, 1, 2 }, (try copy.get(g)).constraints.items);
}

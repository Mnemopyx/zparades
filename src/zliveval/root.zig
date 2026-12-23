//! zliveval: live values, live evaluation (named by Mnemopyx,
//! 2026-12-11). Native runtime expressions for Zig: no formula strings. A `Builder` constructs an expression graph; nothing is computed
//! while it is built.
//!
//! A parameter is a representation of a named value, not a live one:
//! `b.param("a")` names it (untyped), `b.length("w")`, `b.angle("a")`,
//! `b.number("n")` name it with a type; `a.value()` is the expression "a's
//! value, when evaluated", and `a.assign(e)` records that evaluating gives
//! `a` the value of `e`. Operations are the builder's: `b.add(x, y)`,
//! `b.sqrt(x)`, `b.atan2(y, x)` …, each taking expressions, parameters or
//! plain numbers; `b.len(5)`, `b.deg(30)`, `b.text("3")`, `b.boolean(true)`
//! are typed literals.
//!
//!     var b: Builder = .init(gpa);
//!     defer b.deinit();
//!     const w = b.length("w");                // given when evaluated (an input)
//!     const h = b.length("h");
//!     h.assign(b.div(w.value(), 2));          // a length over a number: a length
//!     var v = try b.evaluate(gpa, &.{.{ w, 60 }});
//!     defer v.deinit();
//!     v.num(h)                                // 30
//!
//! Everything happens at run time: formulas and parameters can be added
//! or edited while a program runs (`p.reassign(e)`, `p.unassign()`, new
//! nodes, new parameters). A `Program` lowers the graph to a flat bytecode
//! (one instruction per operation, one copy per assignment, each writing a
//! slot) and keeps, per slot, the instructions that read it. `lower` again
//! after an edit lowers only what was added or changed. `set` an input and
//! `run`: the instructions reached from what changed are ordered by what
//! they read (a cycle refused) and executed by one labeled-switch loop;
//! everything else keeps the value in its slot. A parameter no assignment
//! gives a value is an input: its value comes with `set` (or `evaluate`),
//! or lowering what reads it fails (`error.Unassigned`).
//!
//! Types (Mnemopyx, 2026-12-11). Every node's type is inferred as it is
//! built: number, length, angle, boolean, text, or `any` (not known until a
//! value arrives: an untyped parameter). Two kinds of trouble:
//!
//! - structural: a mismatch no value could fix (a length plus an angle, a
//!   length where an angle is needed). The node's type is `invalid`; a
//!   formula of that type is refused where it is assigned (`reassign`
//!   returns error.TypeMismatch and nothing changes; `assign`, in building
//!   code, keeps it as the builder's failure), like a cycle.
//! - by value: a division by zero, text that is not a number, a square
//!   root of a negative. These are error values carried through the slots
//!   (`#DIV/0!`, `#VALUE!`, `#NUM!`), never failures of a run; whatever
//!   reads one gets it.
//!
//! An operation whose operand types are known when lowered becomes a typed
//! opcode, plain arithmetic with no dispatch inside its handler; one with
//! an operand of type `any` becomes a generic opcode, which dispatches on
//! the values' tags at run time (and coerces: text "3" is 3, true is 1).
//! The builder's policy says which a front end gets: `strict` (geometry:
//! types pinned, `any` refused) or `lenient` (sheets: `any` allowed, a
//! number takes a unit where one is needed, coercions). Angles are degrees
//! (`sin`, `cos`, `tan` take them; `asin`, `acos`, `atan`, `atan2` give
//! them); lengths are the caller's unit.
//!
//! Building never fails: an allocation failure is kept and returned by
//! `evaluate` (and `failure`), so no statement needs a `try`. The graph is
//! plain data (nodes by index, parameters by name), so a program can be
//! saved and replayed as it is. It depends on `std` only: zliveval is
//! to become a library of its own (zparades re-exports it as `zliveval`).

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const NodeId = enum(u32) { _ };
pub const ParamId = enum(u32) { _ };

/// An expression: a node of its builder's graph.
pub const Expr = struct { id: NodeId };

/// A reference to something a provider holds (Mnemopyx, 2026-12-12: a
/// sheet's cell, a range, a whole row or column), opaque to zliveval: the
/// provider gives it meaning. A reference names the thing, never its
/// position, so it stays valid while the thing moves.
pub const Ref = enum(u64) { _ };

/// How a reference was written: which parts stay put when a formula is
/// copied (`$`). Only copying and printing read them. A range's second
/// corner has its own.
pub const RefFlags = packed struct(u8) {
    abs_col: bool = false,
    abs_row: bool = false,
    abs_col2: bool = false,
    abs_row2: bool = false,
    /// Written by names (a sheet's row and column names), not an address:
    /// printed by the names it has now.
    named: bool = false,
    _: u3 = 0,
};

/// A range's shape now: its first cell, its rows and columns.
pub const Extent = struct { origin: Ref, rows: u32, cols: u32 };

/// The functions that find a cell at run time, by position or by text.
pub const Lookup = enum { index, offset, indirect };

/// A reference provider (Mnemopyx, 2026-12-12): what gives references
/// meaning. zliveval knows nothing of grids, sheets or positions; a
/// client (Graven's `lib/core`) registers one and zliveval calls it to
/// parse and print references, to read and write the values of the things
/// they name, to learn their types, to expand ranges, to step by position,
/// and to learn which ranges hold a changed cell. The client depends on
/// zliveval, never the reverse.
pub const Provider = struct {
    ctx: *anyopaque,
    vt: *const VTable,

    /// A reference found at the start of some text: how many bytes it took
    /// and how it was written.
    pub const Found = struct { ref: Ref, len: usize, flags: RefFlags = .{} };

    pub const VTable = struct {
        /// The reference the text at the start of `s` names (the longest
        /// that does), or null: not a reference.
        resolve: *const fn (ctx: *anyopaque, s: []const u8) ?Found,
        /// A reference's text now (its current address or name).
        print: *const fn (ctx: *anyopaque, r: Ref, f: RefFlags, out: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void,
        /// What its values are (`any`: known only from the value).
        typeOf: *const fn (ctx: *anyopaque, r: Ref) Type,
        /// The value it holds now (text borrowed for the call). A reference
        /// to something gone: `#REF!`.
        read: *const fn (ctx: *anyopaque, r: Ref) Value,
        /// A formula's new value for the thing it gives a value (null: the
        /// provider keeps none).
        write: ?*const fn (ctx: *anyopaque, r: Ref, v: Value) void = null,
        /// Whether it is a range (several cells, or a whole row or column).
        isRange: *const fn (ctx: *anyopaque, r: Ref) bool,
        /// A range's shape now (a single cell: itself, 1 × 1); null: gone.
        extent: *const fn (ctx: *anyopaque, r: Ref) ?Extent,
        /// The cells a range covers now, row by row, appended to `out`
        /// (cells with nothing in them may be left out).
        items: *const fn (ctx: *anyopaque, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void,
        /// The ranges zliveval watches (`watch`) that hold cell `r` now,
        /// appended to `out`.
        covering: *const fn (ctx: *anyopaque, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void,
        /// The cell `rows` down and `cols` across from `r`, by position now
        /// (made if need be); null: off the grid.
        step: *const fn (ctx: *anyopaque, r: Ref, rows: i64, cols: i64) ?Ref,
        /// zliveval starts (`on`) or stops reading range `r`: `covering`
        /// reports only watched ranges.
        watch: *const fn (ctx: *anyopaque, r: Ref, on: bool) Allocator.Error!void,
        /// The unit the value it holds is shown in (a formula's that keeps
        /// one: `Builder.unitOf`), if any.
        unitOf: ?*const fn (ctx: *anyopaque, r: Ref) ?LitUnit = null,
    };

    pub fn resolve(p: Provider, s: []const u8) ?Found {
        return p.vt.resolve(p.ctx, s);
    }
    pub fn print(p: Provider, r: Ref, f: RefFlags, out: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void {
        return p.vt.print(p.ctx, r, f, out, gpa);
    }
    pub fn typeOf(p: Provider, r: Ref) Type {
        return p.vt.typeOf(p.ctx, r);
    }
    pub fn read(p: Provider, r: Ref) Value {
        return p.vt.read(p.ctx, r);
    }
    pub fn isRange(p: Provider, r: Ref) bool {
        return p.vt.isRange(p.ctx, r);
    }
    pub fn extent(p: Provider, r: Ref) ?Extent {
        return p.vt.extent(p.ctx, r);
    }
    pub fn items(p: Provider, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void {
        return p.vt.items(p.ctx, r, out, gpa);
    }
    pub fn covering(p: Provider, r: Ref, out: *std.ArrayList(Ref), gpa: Allocator) Allocator.Error!void {
        return p.vt.covering(p.ctx, r, out, gpa);
    }
    pub fn step(p: Provider, r: Ref, rows: i64, cols: i64) ?Ref {
        return p.vt.step(p.ctx, r, rows, cols);
    }
    pub fn watch(p: Provider, r: Ref, on: bool) Allocator.Error!void {
        return p.vt.watch(p.ctx, r, on);
    }
    pub fn unitOf(p: Provider, r: Ref) ?LitUnit {
        const f = p.vt.unitOf orelse return null;
        return f(p.ctx, r);
    }
};

pub const Unary = enum { neg, sqrt, abs, sin, cos, tan, asin, acos, atan, exp, ln, floor, ceil, round, not };
pub const Binary = enum { add, sub, mul, div, pow, min, max, atan2, mod, eq, ne, lt, le, gt, ge, @"and", @"or" };
/// Reductions over a list (a sheet's range): text and booleans in it are
/// skipped (as a spreadsheet does), error values passed on.
/// `spill`: an array by itself (a cell's formula `=A1:A3*2`), its first
/// element its value, the whole kept for its cell's neighbours
/// (`Program.spillOf`).
pub const Reduce = enum { sum, product, min, max, average, count, spill };

/// A unit written after a number in formula text (`2in`, `30°`,
/// Mnemopyx 2026-12-21: values keep the unit they were given, for
/// display; the arithmetic stays in working units, mm and degrees). The
/// host names its units (`text.Names.unit`).
pub const LitUnit = struct {
    /// How the host writes it (the host's, static).
    symbol: []const u8,
    /// One of it in working units (mm, degrees).
    base: f64,
    /// An angle's unit (else a length's).
    angle: bool = false,
};

/// A node's type, as inferred when built. `any`: known only from the value
/// (an untyped parameter, or an operation on one); `invalid`: a structural
/// mismatch.
pub const Type = enum(u8) { num, len, ang, bool, text, any, invalid };

/// A value's tag at run time.
pub const Tag = enum(u8) { num, len, ang, bool, text, err };

/// Error values, carried through slots like any other value.
pub const ErrorValue = enum(u8) {
    /// A division (or remainder) by zero, an average of nothing: `#DIV/0!`.
    div0,
    /// An operand of the wrong kind (text that is not a number, a length
    /// plus an angle found at run time): `#VALUE!`.
    value,
    /// A result that is not a finite number (a square root of a negative,
    /// an overflow): `#NUM!`.
    num,
    /// A reference to a cell that is gone (deleted), or a lookup that
    /// lands off the grid or outside its range: `#REF!`.
    ref,
    /// An array element past the end of a shorter array it was paired
    /// with (broadcasting, as a spreadsheet does): `#N/A`.
    na,

    pub fn label(e: ErrorValue) []const u8 {
        return switch (e) {
            .div0 => "#DIV/0!",
            .value => "#VALUE!",
            .num => "#NUM!",
            .ref => "#REF!",
            .na => "#N/A",
        };
    }
};

/// A value read out of a program (text borrowed from the program).
pub const Value = union(Tag) {
    num: f64,
    len: f64,
    ang: f64,
    bool: bool,
    text: []const u8,
    err: ErrorValue,

    /// The number it holds (a number, a length or an angle), if any.
    pub fn number(v: Value) ?f64 {
        return switch (v) {
            .num, .len, .ang => |x| x,
            else => null,
        };
    }
};

pub const Node = union(enum) {
    num: f64,
    len: f64,
    ang: f64,
    bool: bool,
    /// A text literal: an index into the builder's texts.
    text: u32,
    /// The parameter's value when evaluated.
    param: ParamId,
    unary: struct { op: Unary, x: NodeId },
    binary: struct { op: Binary, x: NodeId, y: NodeId },
    /// `a` if `c` holds, else `b` (a spreadsheet's IF).
    select: struct { c: NodeId, a: NodeId, b: NodeId },
    /// A reduction over `lists[start..][0..len]` (an item may be a range).
    reduce: struct { op: Reduce, start: u32, len: u32 },
    /// A provider's range: a reduction's item, or INDEX's first argument.
    /// Read as a value by itself it is `#VALUE!`.
    range: Ref,
    /// A cell found at run time through the provider: `INDEX(base, a, c)`
    /// (a range), `OFFSET(base, a, c)` (a cell), `INDIRECT(a)` (text). `n`:
    /// the arguments written (INDEX's column may be left out: `c` is `a`).
    lookup: struct { kind: Lookup, base: ?Ref, a: NodeId, c: NodeId, n: u8 },
    /// An operation element by element (an array formula's `B2:B4*C2:C4`):
    /// made instead of `unary`, `binary` or `select` when an operand is a
    /// range or another such node. Its operands' arrays pair up by
    /// position; a single row, column or value is repeated (broadcast);
    /// cells past a shorter array's end are `#N/A`. A reduction's item;
    /// read as a value by itself it is `#VALUE!` (no spilling yet).
    elem: Elem,
};

pub const ElemKind = enum(u8) { unary, binary, select };
/// `op`: a `Unary` or `Binary` (unused for a select); operands `x`
/// (a select's condition), `y`, `z` as the kind has them.
pub const Elem = struct { k: ElemKind, op: u8, x: NodeId, y: NodeId, z: NodeId };

pub const Error = Allocator.Error || error{
    /// A parameter that is read has no assignment and was given no value.
    Unassigned,
    /// Assignments that read each other round in a circle.
    Cycle,
    /// A parameter assigned twice (in building code), or set when an
    /// assignment gives it its value.
    Reassigned,
    /// A structural type mismatch (see the file's notes).
    TypeMismatch,
};

/// A front end's typing policy.
pub const Policy = enum {
    /// Types pinned when built: `any` refused, units exact (geometry).
    strict,
    /// `any` allowed (generic opcodes), a plain number takes the unit
    /// where one is needed, text and booleans coerced to numbers (sheets).
    lenient,
};

/// A named parameter of a builder: a representation, never a live value.
pub const Param = struct {
    b: *Builder,
    id: ParamId,

    /// The expression "this parameter's value", read when evaluated.
    pub fn value(p: Param) Expr {
        return p.b.node(.{ .param = p.id });
    }

    /// Records that evaluating gives this parameter the value of `e` (an
    /// expression or a number). Building code: a second assignment, one
    /// that would read itself, or one of the wrong type is kept as the
    /// builder's failure.
    pub fn assign(p: Param, e: anytype) void {
        const x = p.b.expr(e);
        if (p.b.assignmentOf(p.id) != null) return p.b.fail(error.Reassigned);
        p.b.assignTo(p.id, x.id) catch |err| p.b.fail(err);
    }

    /// Replaces (or makes) this parameter's assignment, at run time: a
    /// formula edited. error.Cycle if `e` reads it, error.TypeMismatch if
    /// `e`'s type is invalid or not the parameter's; then nothing changed
    /// (the refused formula's nodes are cleared at the next `lower`).
    pub fn reassign(p: Param, e: anytype) Error!void {
        const x = p.b.expr(e);
        if (p.b.err) |err| return err;
        return p.b.assignTo(p.id, x.id);
    }

    /// Drops this parameter's assignment: it becomes an input, keeping the
    /// value it last had.
    pub fn unassign(p: Param) Error!void {
        const i = @backingInt(p.id);
        if (i >= p.b.assigned.items.len or p.b.assigned.items[i] == null) return;
        try p.b.edits.append(p.b.gpa, p.id);
        p.b.assigned.items[i] = null;
    }

    pub fn name(p: Param) []const u8 {
        return p.b.names.items[@backingInt(p.id)];
    }

    /// The parameter's declared type (`any`: untyped).
    pub fn typ(p: Param) Type {
        const i = @backingInt(p.id);
        return if (i < p.b.ptypes.items.len) p.b.ptypes.items[i] else .invalid;
    }
};

pub const Builder = struct {
    gpa: Allocator,
    policy: Policy = .lenient,
    nodes: std.ArrayList(Node) = .empty,
    /// Per node, its type (inferred when built).
    types: std.ArrayList(Type) = .empty,
    /// The operands of reductions.
    lists: std.ArrayList(NodeId) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    /// Per parameter, its declared type.
    ptypes: std.ArrayList(Type) = .empty,
    /// Per parameter, the expression assigned to it (null: an input).
    assigned: std.ArrayList(?NodeId) = .empty,
    /// The parameters whose assignment changed, in order (`Program.lower`
    /// reads on from where it was).
    edits: std.ArrayList(ParamId) = .empty,
    /// Formulas refused by `reassign` (their nodes are garbage).
    refused: std.ArrayList(NodeId) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    /// What gives references meaning (`ref`, `range`, formula text's
    /// addresses); none: a graph of named parameters only.
    provider: ?Provider = null,
    /// Per parameter, the reference it stands for (null: named).
    refs: std.ArrayList(?Ref) = .empty,
    /// The parameter standing for each reference.
    ref_params: std.AutoHashMapUnmanaged(Ref, ParamId) = .empty,
    /// How reference reads and ranges were written (nodes not here: no `$`).
    flags: std.AutoHashMapUnmanaged(NodeId, RefFlags) = .empty,
    /// Reference parameters retargeted (`retarget`), in order (`Program.
    /// lower` reads on from where it was).
    moves: std.ArrayList(ParamId) = .empty,
    /// The units literals were written in (`lenIn`), for `unitOf`; not
    /// saved (a host keeps a formula's text).
    lit_units: std.AutoHashMapUnmanaged(NodeId, LitUnit) = .empty,
    err: ?Error = null,

    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Builder) void {
        for (b.names.items) |n| b.gpa.free(n);
        for (b.texts.items) |t| b.gpa.free(t);
        inline for (.{ &b.names, &b.nodes, &b.types, &b.lists, &b.ptypes, &b.assigned, &b.edits, &b.refused, &b.texts, &b.refs, &b.moves }) |l| l.deinit(b.gpa);
        b.ref_params.deinit(b.gpa);
        b.flags.deinit(b.gpa);
        b.lit_units.deinit(b.gpa);
    }

    /// The first failure met while building, if any.
    pub fn failure(b: *const Builder) ?Error {
        return b.err;
    }

    fn fail(b: *Builder, e: Error) void {
        if (b.err == null) b.err = e;
    }

    /// The parameter named `name` (the same one each time it is named),
    /// untyped unless named with a type before.
    pub fn param(b: *Builder, name: []const u8) Param {
        return b.typed(name, .any);
    }

    /// The parameter named `name`, of type `t` (naming it again with
    /// another type is a failure).
    pub fn typed(b: *Builder, name: []const u8, t: Type) Param {
        if (name.len > 0) for (b.names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) {
            if (t != .any and b.ptypes.items[i] != t) {
                if (b.ptypes.items[i] == .any) b.ptypes.items[i] = t else b.fail(error.TypeMismatch);
            }
            return .{ .b = b, .id = @fromBackingInt(@intCast(i)) };
        };
        const id: ParamId = @fromBackingInt(@intCast(b.names.items.len));
        const copy = b.gpa.dupe(u8, name) catch |e| {
            b.fail(e);
            return .{ .b = b, .id = id };
        };
        b.names.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.ptypes.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.assigned.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.refs.ensureUnusedCapacity(b.gpa, 1) catch |e| return b.failParam(copy, id, e);
        b.names.appendAssumeCapacity(copy);
        b.ptypes.appendAssumeCapacity(t);
        b.assigned.appendAssumeCapacity(null);
        b.refs.appendAssumeCapacity(null);
        return .{ .b = b, .id = id };
    }

    /// The parameter standing for reference `r` (the same one each time):
    /// a provider's cell. Its type is the provider's for it; with no
    /// assignment, its value is read from the provider when lowered.
    pub fn ref(b: *Builder, r: Ref) Param {
        if (b.ref_params.get(r)) |id| return .{ .b = b, .id = id };
        const t: Type = if (b.provider) |pv| pv.typeOf(r) else .any;
        b.ref_params.ensureUnusedCapacity(b.gpa, 1) catch |e| {
            b.fail(e);
            return .{ .b = b, .id = @fromBackingInt(@intCast(b.names.items.len)) };
        };
        const p = b.typed("", t);
        if (b.err != null) return p;
        b.refs.items[@backingInt(p.id)] = r;
        b.ref_params.putAssumeCapacity(r, p.id);
        return p;
    }

    /// Content moved from `from` to `to` (cut and paste, drag): every
    /// reference to `from` now names `to` (Excel: `$` or not), with no
    /// formula rewritten. References already naming `to` stay on it and
    /// read the same value (that parameter becomes a copy of the moved
    /// one, replacing a formula it had: the destination's content was
    /// replaced). error.Cycle if the moved content's formula reads `to`.
    pub fn retarget(b: *Builder, from: Ref, to: Ref) Error!void {
        if (from == to) return;
        const pf = b.ref_params.get(from) orelse return;
        try b.moves.ensureUnusedCapacity(b.gpa, 2);
        try b.ref_params.ensureUnusedCapacity(b.gpa, 1);
        if (b.ref_params.get(to)) |pt| {
            try b.paramOf(pt).reassign(b.paramOf(pf).value());
            b.moves.appendAssumeCapacity(pt);
        }
        b.refs.items[@backingInt(pf)] = to;
        _ = b.ref_params.remove(from);
        b.ref_params.putAssumeCapacity(to, pf);
        b.moves.appendAssumeCapacity(pf);
    }

    /// The value of reference `r` (a cell), written with `flags`.
    pub fn refValue(b: *Builder, r: Ref, f: RefFlags) Expr {
        const e = b.ref(r).value();
        b.setFlags(e, f);
        return e;
    }

    /// Range `r` as an expression: an item of a reduction, or INDEX's
    /// first argument.
    pub fn range(b: *Builder, r: Ref, f: RefFlags) Expr {
        const e = b.node(.{ .range = r });
        b.setFlags(e, f);
        return e;
    }

    fn setFlags(b: *Builder, e: Expr, f: RefFlags) void {
        if (@as(u8, @bitCast(f)) == 0 or b.err != null) return;
        b.flags.put(b.gpa, e.id, f) catch |err| b.fail(err);
    }

    /// How a reference read or range node was written.
    pub fn flagsOf(b: *const Builder, n: NodeId) RefFlags {
        return b.flags.get(n) orelse .{};
    }

    /// The reference a parameter stands for (null: a named one).
    pub fn refOf(b: *const Builder, p: ParamId) ?Ref {
        const i = @backingInt(p);
        return if (i < b.refs.items.len) b.refs.items[i] else null;
    }

    /// `INDEX(rng, row[, col])`: the cell at that place in range `rng`,
    /// found at run time (1-based; a one-column or one-row range takes
    /// one number). Out of the range: `#REF!`.
    pub fn index(b: *Builder, rng: Expr, row: anytype, col: anytype) Expr {
        const base = switch (b.nodes.items[@backingInt(rng.id)]) {
            .range => |r| r,
            .param => |q| b.refOf(q),
            else => null,
        };
        const xa = b.expr(row);
        const two = @TypeOf(col) == @TypeOf(null);
        const xc = if (two) xa else b.expr(col);
        return b.lookupNode(.index, base, rng.id, xa, xc, if (two) 2 else 3);
    }

    /// `OFFSET(anchor, rows, cols)`: the cell that far from `anchor` (a
    /// reference read) by position when it runs.
    pub fn offset(b: *Builder, anchor: Expr, rows: anytype, cols: anytype) Expr {
        const base = switch (b.nodes.items[@backingInt(anchor.id)]) {
            .param => |q| b.refOf(q),
            else => null,
        };
        return b.lookupNode(.offset, base, anchor.id, b.expr(rows), b.expr(cols), 3);
    }

    /// `INDIRECT(text)`: the cell the text names when it runs.
    pub fn indirect(b: *Builder, t: anytype) Expr {
        const xa = b.expr(t);
        return b.lookupNode(.indirect, null, xa.id, xa, xa, 1);
    }

    fn lookupNode(b: *Builder, kind: Lookup, base: ?Ref, from: NodeId, a: Expr, c: Expr, n: u8) Expr {
        const e = b.node(.{ .lookup = .{ .kind = kind, .base = base, .a = a.id, .c = c.id, .n = n } });
        if (b.flags.get(from)) |f| b.setFlags(e, f);
        return e;
    }

    fn failParam(b: *Builder, copy: []u8, id: ParamId, e: Error) Param {
        b.gpa.free(copy);
        b.fail(e);
        return .{ .b = b, .id = id };
    }

    pub fn length(b: *Builder, name: []const u8) Param {
        return b.typed(name, .len);
    }
    pub fn angle(b: *Builder, name: []const u8) Param {
        return b.typed(name, .ang);
    }
    pub fn number(b: *Builder, name: []const u8) Param {
        return b.typed(name, .num);
    }

    /// The parameter `id` (as a saved program names it).
    pub fn paramOf(b: *Builder, id: ParamId) Param {
        return .{ .b = b, .id = id };
    }

    /// An expression's type.
    pub fn typeOf(b: *const Builder, e: Expr) Type {
        return b.typeAt(e.id);
    }

    fn typeAt(b: *const Builder, x: NodeId) Type {
        const i = @backingInt(x);
        return if (i < b.types.items.len) b.types.items[i] else .invalid;
    }

    fn node(b: *Builder, n: Node) Expr {
        const id: NodeId = @fromBackingInt(@intCast(b.nodes.items.len));
        b.types.ensureUnusedCapacity(b.gpa, 1) catch |e| {
            b.fail(e);
            return .{ .id = id };
        };
        b.nodes.append(b.gpa, n) catch |e| {
            b.fail(e);
            return .{ .id = id };
        };
        b.types.appendAssumeCapacity(b.infer(n));
        return .{ .id = id };
    }

    fn infer(b: *const Builder, n: Node) Type {
        return switch (n) {
            .num => .num,
            .len => .len,
            .ang => .ang,
            .bool => .bool,
            .text => .text,
            .param => |p| blk: {
                const i = @backingInt(p);
                const t = if (i < b.ptypes.items.len) b.ptypes.items[i] else .invalid;
                break :blk if (t == .any and b.policy == .strict) .invalid else t;
            },
            .unary => |u| staticRule(b.policy, .{ .unary = u.op }, b.typeAt(u.x), .num),
            .binary => |o| staticRule(b.policy, .{ .binary = o.op }, b.typeAt(o.x), b.typeAt(o.y)),
            .select => |s| staticSelect(b.policy, b.typeAt(s.c), b.typeAt(s.a), b.typeAt(s.b)),
            .reduce => |r| blk: {
                if (r.op == .spill) break :blk if (b.policy == .lenient) .any else .invalid;
                var acc: ReduceAcc = .{};
                for (b.lists.items[r.start..][0..r.len]) |x| acc.add(b.policy, r.op, b.typeAt(x));
                break :blk acc.result(r.op);
            },
            // Known only from the values (a sheet's: lenient only).
            .range, .lookup, .elem => if (b.policy == .lenient) .any else .invalid,
        };
    }

    /// An expression from an expression, a parameter, a number or a bool.
    pub fn expr(b: *Builder, x: anytype) Expr {
        const T = @TypeOf(x);
        if (T == Expr) return x;
        if (T == Param) return x.value();
        return switch (@typeInfo(T)) {
            .comptime_int, .int => b.node(.{ .num = @floatFromInt(x) }),
            .comptime_float, .float => b.node(.{ .num = @floatCast(x) }),
            .bool => b.node(.{ .bool = x }),
            else => @compileError("an expression, a parameter or a number, not " ++ @typeName(T)),
        };
    }

    pub fn num(b: *Builder, x: f64) Expr {
        return b.node(.{ .num = x });
    }
    /// A length (the caller's unit).
    pub fn len(b: *Builder, x: f64) Expr {
        return b.node(.{ .len = x });
    }
    /// An angle in degrees.
    pub fn deg(b: *Builder, x: f64) Expr {
        return b.node(.{ .ang = x });
    }
    /// `x` in unit `u`: a length or an angle in working units, `u` kept
    /// for display (`unitOf`).
    pub fn lenIn(b: *Builder, x: f64, u: LitUnit) Expr {
        const e = if (u.angle) b.deg(x * u.base) else b.len(x * u.base);
        if (b.err == null) b.lit_units.put(b.gpa, e.id, u) catch |err| {
            b.err = err;
        };
        return e;
    }

    /// The unit `e`'s value is shown in, where it keeps one (Mnemopyx,
    /// 2026-12-21): a literal's own; a sum's, difference's, min's or
    /// max's left operand's (else its right's); a product's or quotient's
    /// operand that is a length or an angle (by a plain number); an IF's
    /// first branch's; a reduction's first item's; a named parameter's
    /// assignment's. Null: working units (mm, degrees) or a plain value.
    pub fn unitOf(b: *const Builder, e: Expr) ?LitUnit {
        return b.unitAt(e.id, 0);
    }

    fn unitAt(b: *const Builder, x: NodeId, depth: u8) ?LitUnit {
        if (depth > 64) return null;
        const i = @backingInt(x);
        if (i >= b.nodes.items.len) return null;
        const d = depth + 1;
        const measured = struct {
            fn is(bb: *const Builder, y: NodeId) bool {
                const t = bb.typeAt(y);
                return t == .len or t == .ang;
            }
        }.is;
        const unaryUnit = struct {
            fn f(bb: *const Builder, op: Unary, y: NodeId, dd: u8) ?LitUnit {
                return switch (op) {
                    .neg, .abs, .floor, .ceil, .round => bb.unitAt(y, dd),
                    else => null,
                };
            }
        }.f;
        const binaryUnit = struct {
            fn f(bb: *const Builder, op: Binary, a: NodeId, c: NodeId, dd: u8) ?LitUnit {
                const ua = bb.unitAt(a, dd);
                const uc = bb.unitAt(c, dd);
                return switch (op) {
                    .add, .sub, .min, .max, .mod => ua orelse uc,
                    // By a plain number (a length times a length is no
                    // length: no unit kept).
                    .mul => if (ua != null and uc != null) null else if (ua != null and !measured(bb, c)) ua else if (uc != null and !measured(bb, a)) uc else null,
                    .div => if (uc == null and !measured(bb, c)) ua else null,
                    else => null,
                };
            }
        }.f;
        return switch (b.nodes.items[i]) {
            .len, .ang => b.lit_units.get(x),
            .unary => |u| unaryUnit(b, u.op, u.x, d),
            .binary => |o| binaryUnit(b, o.op, o.x, o.y, d),
            .select => |sl| b.unitAt(sl.a, d) orelse b.unitAt(sl.b, d),
            .reduce => |r| switch (r.op) {
                .sum, .min, .max, .average, .spill => for (b.lists.items[r.start..][0..r.len]) |y| {
                    if (b.unitAt(y, d)) |u| break u;
                } else null,
                else => null,
            },
            .elem => |el| switch (el.k) {
                .unary => unaryUnit(b, @enumFromInt(el.op), el.x, d),
                .binary => binaryUnit(b, @enumFromInt(el.op), el.x, el.y, d),
                .select => b.unitAt(el.y, d) orelse b.unitAt(el.z, d),
            },
            // A reference's unit from what it names (its program may be loaded
            // without units), else from its assignment.
            .param => |q| (if (b.refOf(q)) |r| (if (b.provider) |pv| pv.unitOf(r) else null) else null) orelse
                (if (b.assignmentOf(q)) |a| b.unitAt(a, d) else null),
            else => null,
        };
    }
    pub fn boolean(b: *Builder, x: bool) Expr {
        return b.node(.{ .bool = x });
    }
    pub fn text(b: *Builder, s: []const u8) Expr {
        const i: u32 = @intCast(b.texts.items.len);
        const copy = b.gpa.dupe(u8, s) catch |e| {
            b.fail(e);
            return .{ .id = @fromBackingInt(@intCast(b.nodes.items.len)) };
        };
        b.texts.append(b.gpa, copy) catch |e| {
            b.gpa.free(copy);
            b.fail(e);
            return .{ .id = @fromBackingInt(@intCast(b.nodes.items.len)) };
        };
        return b.node(.{ .text = i });
    }

    fn un(b: *Builder, op: Unary, x: anytype) Expr {
        const ex = b.expr(x);
        if (b.arrayish(ex.id)) return b.node(.{ .elem = .{ .k = .unary, .op = @backingInt(op), .x = ex.id, .y = ex.id, .z = ex.id } });
        return b.node(.{ .unary = .{ .op = op, .x = ex.id } });
    }
    fn bin(b: *Builder, op: Binary, x: anytype, y: anytype) Expr {
        const ex = b.expr(x);
        const ey = b.expr(y);
        if (b.arrayish(ex.id) or b.arrayish(ey.id))
            return b.node(.{ .elem = .{ .k = .binary, .op = @backingInt(op), .x = ex.id, .y = ey.id, .z = ey.id } });
        return b.node(.{ .binary = .{ .op = op, .x = ex.id, .y = ey.id } });
    }

    /// `e` as a formula's whole: an array by itself kept whole
    /// (`Reduce.spill`: its first element its value, the rest for the
    /// cells beside it), anything else as it is.
    pub fn spilled(b: *Builder, e: Expr) Expr {
        if (!b.arrayish(e.id)) return e;
        return b.reduce(.spill, &.{e});
    }

    /// Whether node `x` stands for an array (a range, or an operation
    /// element by element), so an operation on it works element by element.
    pub fn arrayish(b: *const Builder, x: NodeId) bool {
        const i = @backingInt(x);
        if (i >= b.nodes.items.len) return false;
        return switch (b.nodes.items[i]) {
            .range, .elem => true,
            else => false,
        };
    }

    pub fn add(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.add, x, y);
    }
    pub fn sub(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.sub, x, y);
    }
    pub fn mul(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.mul, x, y);
    }
    pub fn div(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.div, x, y);
    }
    pub fn pow(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.pow, x, y);
    }
    pub fn min(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.min, x, y);
    }
    pub fn max(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.max, x, y);
    }
    /// The remainder of x / y, with the sign of y.
    pub fn mod(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.mod, x, y);
    }
    /// The angle (degrees) of the direction (x, y).
    pub fn atan2(b: *Builder, y: anytype, x: anytype) Expr {
        return b.bin(.atan2, y, x);
    }
    pub fn neg(b: *Builder, x: anytype) Expr {
        return b.un(.neg, x);
    }
    pub fn sqrt(b: *Builder, x: anytype) Expr {
        return b.un(.sqrt, x);
    }
    pub fn abs(b: *Builder, x: anytype) Expr {
        return b.un(.abs, x);
    }
    pub fn sin(b: *Builder, a: anytype) Expr {
        return b.un(.sin, a);
    }
    pub fn cos(b: *Builder, a: anytype) Expr {
        return b.un(.cos, a);
    }
    pub fn tan(b: *Builder, a: anytype) Expr {
        return b.un(.tan, a);
    }
    pub fn asin(b: *Builder, x: anytype) Expr {
        return b.un(.asin, x);
    }
    pub fn acos(b: *Builder, x: anytype) Expr {
        return b.un(.acos, x);
    }
    pub fn atan(b: *Builder, x: anytype) Expr {
        return b.un(.atan, x);
    }
    pub fn exp(b: *Builder, x: anytype) Expr {
        return b.un(.exp, x);
    }
    pub fn ln(b: *Builder, x: anytype) Expr {
        return b.un(.ln, x);
    }
    pub fn floor(b: *Builder, x: anytype) Expr {
        return b.un(.floor, x);
    }
    pub fn ceil(b: *Builder, x: anytype) Expr {
        return b.un(.ceil, x);
    }
    pub fn round(b: *Builder, x: anytype) Expr {
        return b.un(.round, x);
    }

    // Comparisons and logic: booleans. Text compares with text (case
    // ignored); kinds that differ are unequal (and unordered: `#VALUE!`).
    pub fn eq(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.eq, x, y);
    }
    pub fn ne(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.ne, x, y);
    }
    pub fn lt(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.lt, x, y);
    }
    pub fn le(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.le, x, y);
    }
    pub fn gt(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.gt, x, y);
    }
    pub fn ge(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.ge, x, y);
    }
    pub fn and_(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.@"and", x, y);
    }
    pub fn or_(b: *Builder, x: anytype, y: anytype) Expr {
        return b.bin(.@"or", x, y);
    }
    pub fn not(b: *Builder, x: anytype) Expr {
        return b.un(.not, x);
    }

    /// `a` if `c` holds, else `b` (a spreadsheet's IF).
    pub fn cond(b: *Builder, c: anytype, a: anytype, e: anytype) Expr {
        const xc = b.expr(c);
        const xa = b.expr(a);
        const xb = b.expr(e);
        if (b.arrayish(xc.id) or b.arrayish(xa.id) or b.arrayish(xb.id))
            return b.node(.{ .elem = .{ .k = .select, .op = 0, .x = xc.id, .y = xa.id, .z = xb.id } });
        return b.node(.{ .select = .{ .c = xc.id, .a = xa.id, .b = xb.id } });
    }

    /// A reduction over `items` (a sheet's range, its cells' values).
    pub fn reduce(b: *Builder, op: Reduce, items: []const Expr) Expr {
        const start: u32 = @intCast(b.lists.items.len);
        b.lists.ensureUnusedCapacity(b.gpa, items.len) catch |e| {
            b.fail(e);
            return .{ .id = @fromBackingInt(@intCast(b.nodes.items.len)) };
        };
        for (items) |x| b.lists.appendAssumeCapacity(x.id);
        return b.node(.{ .reduce = .{ .op = op, .start = start, .len = @intCast(items.len) } });
    }
    pub fn sum(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.sum, items);
    }
    pub fn product(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.product, items);
    }
    pub fn minOf(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.min, items);
    }
    pub fn maxOf(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.max, items);
    }
    pub fn average(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.average, items);
    }
    pub fn count(b: *Builder, items: []const Expr) Expr {
        return b.reduce(.count, items);
    }

    /// The nodes a node reads (its operands).
    pub fn operandsOf(b: *const Builder, n: NodeId, buf: *[3]NodeId) []const NodeId {
        return switch (b.nodes.items[@backingInt(n)]) {
            .unary => |u| blk: {
                buf[0] = u.x;
                break :blk buf[0..1];
            },
            .binary => |o| blk: {
                buf.* = .{ o.x, o.y, o.y };
                break :blk buf[0..2];
            },
            .select => |s| blk: {
                buf.* = .{ s.c, s.a, s.b };
                break :blk buf[0..3];
            },
            .reduce => |r| b.lists.items[r.start..][0..r.len],
            .lookup => |l| blk: {
                buf.* = .{ l.a, l.c, l.c };
                break :blk buf[0..2];
            },
            .elem => |e| blk: {
                buf.* = .{ e.x, e.y, e.z };
                break :blk buf[0..switch (e.k) {
                    .unary => 1,
                    .binary => 2,
                    .select => 3,
                }];
            },
            else => buf[0..0],
        };
    }

    /// The assignment to `p`, if there is one.
    pub fn assignmentOf(b: *const Builder, p: ParamId) ?NodeId {
        const i = @backingInt(p);
        return if (i < b.assigned.items.len) b.assigned.items[i] else null;
    }

    /// Whether `p` is an input (no assignment gives it its value).
    pub fn isInput(b: *const Builder, p: Param) bool {
        return b.assignmentOf(p.id) == null;
    }

    fn assignTo(b: *Builder, p: ParamId, x: NodeId) Error!void {
        b.check(p, x) catch |e| {
            if (e != error.OutOfMemory) b.refused.append(b.gpa, x) catch {};
            return e;
        };
        try b.edits.append(b.gpa, p);
        b.assigned.items[@backingInt(p)] = x;
    }

    fn check(b: *Builder, p: ParamId, x: NodeId) Error!void {
        const want = b.ptypes.items[@backingInt(p)];
        const got = b.typeAt(x);
        if (got == .invalid) return error.TypeMismatch;
        if (want != .any and got != .any and got != want and
            !(b.policy == .lenient and got == .num and (want == .len or want == .ang))) return error.TypeMismatch;
        if (try b.reads(x, p)) return error.Cycle;
    }

    /// Whether node `x` reads parameter `p`, directly or through the
    /// assignments of the parameters it reads.
    fn reads(b: *Builder, x: NodeId, p: ParamId) Allocator.Error!bool {
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(b.gpa, b.nodes.items.len);
        defer seen.deinit(b.gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(b.gpa);
        try stack.append(b.gpa, x);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |n| {
            const i = @backingInt(n);
            if (seen.isSet(i)) continue;
            seen.set(i);
            switch (b.nodes.items[i]) {
                .param => |q| {
                    if (q == p) return true;
                    if (b.assignmentOf(q)) |y| try stack.append(b.gpa, y);
                },
                // A range reads the cells it covers now.
                .range => |r| if (b.provider) |pv| {
                    var cells: std.ArrayList(Ref) = .empty;
                    defer cells.deinit(b.gpa);
                    try pv.items(r, &cells, b.gpa);
                    for (cells.items) |c| if (b.ref_params.get(c)) |q| {
                        if (q == p) return true;
                        if (b.assignmentOf(q)) |y| try stack.append(b.gpa, y);
                    };
                },
                else => try stack.appendSlice(b.gpa, b.operandsOf(n, &buf)),
            }
        }
        return false;
    }

    /// Writes the graph as plain data (a saved program): every parameter
    /// (named ones by name, references by their `Ref`, with types), the
    /// nodes the assignments reach (renumbered, garbage left out) and the
    /// assignments. Formulas are kept as this, never as text (Mnemopyx,
    /// 2026-12-12); `load` makes the builder again. Little-endian.
    pub fn save(b: *const Builder, gpa: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (b.err) |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        const n = b.nodes.items.len;
        var keep = try std.DynamicBitSetUnmanaged.initEmpty(gpa, n);
        defer keep.deinit(gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(gpa);
        for (b.assigned.items) |a| if (a) |x| try stack.append(gpa, x);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |x| {
            const i = @backingInt(x);
            if (keep.isSet(i)) continue;
            keep.set(i);
            try stack.appendSlice(gpa, b.operandsOf(x, &buf));
        }
        const map = try gpa.alloc(u32, n);
        defer gpa.free(map);
        var kept: u32 = 0;
        for (0..n) |i| if (keep.isSet(i)) {
            map[i] = kept;
            kept += 1;
        };
        const w: Writer = .{ .o = out, .g = gpa };
        try out.appendSlice(gpa, &save_magic);
        try w.int(u8, @backingInt(b.policy));
        try w.int(u32, @intCast(b.names.items.len));
        for (b.names.items, b.ptypes.items, b.refs.items) |name, t, r| {
            if (r) |rr| {
                try w.int(u8, 1);
                try w.int(u64, @backingInt(rr));
            } else {
                try w.int(u8, 0);
                try w.str(name);
            }
            try w.int(u8, @backingInt(t));
        }
        try w.int(u32, kept);
        for (0..n) |i| if (keep.isSet(i)) {
            const nd = b.nodes.items[i];
            try b.writeNode(w, nd, map, null);
            try w.int(u8, @bitCast(b.flagsOf(@fromBackingInt(@intCast(i)))));
        };
        for (b.assigned.items) |a| try w.int(u32, if (a) |x| map[@backingInt(x)] + 1 else 0);
    }

    /// One node of a saved program or expression: its tag and operands
    /// (`map`: node index to its index in what is saved).
    fn writeNode(b: *const Builder, w: Writer, nd: Node, map: []const u32, pmap: ?[]const u32) Allocator.Error!void {
        try w.int(u8, @backingInt(std.meta.activeTag(nd)));
        switch (nd) {
            .num, .len, .ang => |x| try w.int(u64, @bitCast(x)),
            .bool => |x| try w.int(u8, @intFromBool(x)),
            .text => |ti| try w.str(b.texts.items[ti]),
            .param => |q| try w.int(u32, if (pmap) |m| m[@backingInt(q)] else @backingInt(q)),
            .unary => |u| {
                try w.int(u8, @backingInt(u.op));
                try w.int(u32, map[@backingInt(u.x)]);
            },
            .binary => |o| {
                try w.int(u8, @backingInt(o.op));
                try w.int(u32, map[@backingInt(o.x)]);
                try w.int(u32, map[@backingInt(o.y)]);
            },
            .select => |sl| for ([_]NodeId{ sl.c, sl.a, sl.b }) |x| try w.int(u32, map[@backingInt(x)]),
            .reduce => |r| {
                try w.int(u8, @backingInt(r.op));
                try w.int(u32, r.len);
                for (b.lists.items[r.start..][0..r.len]) |x| try w.int(u32, map[@backingInt(x)]);
            },
            .range => |r| try w.int(u64, @backingInt(r)),
            .lookup => |l| {
                try w.int(u8, @backingInt(l.kind));
                try w.int(u8, @intFromBool(l.base != null));
                try w.int(u64, if (l.base) |r| @backingInt(r) else 0);
                try w.int(u32, map[@backingInt(l.a)]);
                try w.int(u32, map[@backingInt(l.c)]);
                try w.int(u8, l.n);
            },
            .elem => |e| {
                try w.int(u8, @backingInt(e.k));
                try w.int(u8, e.op);
                for ([_]NodeId{ e.x, e.y, e.z }) |x| try w.int(u32, map[@backingInt(x)]);
            },
        }
    }

    pub const LoadError = Error || error{BadProgram};

    /// A builder made from a saved program (`save`): its parameters with
    /// the same IDs, its nodes, its assignments (logged as edits, so a
    /// program lowers them). The caller sets `provider` before parsing or
    /// printing references.
    pub fn load(gpa: Allocator, bytes: []const u8) LoadError!Builder {
        var b: Builder = .init(gpa);
        errdefer b.deinit();
        var r: Reader = .{ .s = bytes };
        if (!std.mem.eql(u8, try r.take(save_magic.len), &save_magic)) return error.BadProgram;
        b.policy = std.enums.fromInt(Policy, try r.int(u8)) orelse return error.BadProgram;
        const np = try r.int(u32);
        for (0..np) |_| {
            const kind = try r.int(u8);
            var rf: ?Ref = null;
            const name: []const u8 = switch (kind) {
                0 => try r.str(),
                1 => blk: {
                    rf = @fromBackingInt(@intCast(try r.int(u64)));
                    break :blk "";
                },
                else => return error.BadProgram,
            };
            const t = std.enums.fromInt(Type, try r.int(u8)) orelse return error.BadProgram;
            // Appended as it is (names are unique in a saved program).
            const copy = try gpa.dupe(u8, name);
            b.names.append(gpa, copy) catch |e| {
                gpa.free(copy);
                return e;
            };
            try b.ptypes.append(gpa, t);
            try b.assigned.append(gpa, null);
            try b.refs.append(gpa, rf);
            if (rf) |x| try b.ref_params.put(gpa, x, @fromBackingInt(@intCast(b.names.items.len - 1)));
        }
        const nn = try r.int(u32);
        for (0..nn) |i| {
            const nd = try b.readNode(gpa, &r, i, np, null);
            const e = b.node(nd);
            if (b.err) |err| return err;
            const f: RefFlags = @bitCast(try r.int(u8));
            b.setFlags(e, f);
        }
        for (0..np) |i| {
            const a = try r.int(u32);
            if (a == 0) continue;
            if (a > nn) return error.BadProgram;
            b.assigned.items[i] = @fromBackingInt(@intCast(a - 1));
            try b.edits.append(gpa, @fromBackingInt(@intCast(i)));
        }
        if (r.i != bytes.len) return error.BadProgram;
        if (b.err) |err| return err;
        return b;
    }

    /// One node of a saved program or expression (`writeNode`); `i` its
    /// index there (it reads only nodes before it), `np` how many
    /// parameters were saved, `pmap` their IDs here (null: the same).
    fn readNode(b: *Builder, gpa: Allocator, r: *Reader, i: usize, np: usize, pmap: ?[]const ParamId) LoadError!Node {
        const tag = std.enums.fromInt(std.meta.Tag(Node), try r.int(u8)) orelse return error.BadProgram;
        return switch (tag) {
            .num => .{ .num = @bitCast(try r.int(u64)) },
            .len => .{ .len = @bitCast(try r.int(u64)) },
            .ang => .{ .ang = @bitCast(try r.int(u64)) },
            .bool => .{ .bool = try r.int(u8) != 0 },
            .text => blk: {
                const t = try gpa.dupe(u8, try r.str());
                b.texts.append(gpa, t) catch |e| {
                    gpa.free(t);
                    return e;
                };
                break :blk .{ .text = @intCast(b.texts.items.len - 1) };
            },
            .param => .{ .param = if (pmap) |m| m[@backingInt(try r.below(ParamId, np))] else try r.below(ParamId, np) },
            .unary => .{ .unary = .{ .op = std.enums.fromInt(Unary, try r.int(u8)) orelse return error.BadProgram, .x = try r.below(NodeId, i) } },
            .binary => .{ .binary = .{ .op = std.enums.fromInt(Binary, try r.int(u8)) orelse return error.BadProgram, .x = try r.below(NodeId, i), .y = try r.below(NodeId, i) } },
            .select => .{ .select = .{ .c = try r.below(NodeId, i), .a = try r.below(NodeId, i), .b = try r.below(NodeId, i) } },
            .reduce => blk: {
                const op = std.enums.fromInt(Reduce, try r.int(u8)) orelse return error.BadProgram;
                const count_ = try r.int(u32);
                const start: u32 = @intCast(b.lists.items.len);
                for (0..count_) |_| try b.lists.append(gpa, try r.below(NodeId, i));
                break :blk .{ .reduce = .{ .op = op, .start = start, .len = count_ } };
            },
            .range => .{ .range = @fromBackingInt(@intCast(try r.int(u64))) },
            .lookup => blk: {
                const kind = std.enums.fromInt(Lookup, try r.int(u8)) orelse return error.BadProgram;
                const has = try r.int(u8) != 0;
                const base = try r.int(u64);
                break :blk .{ .lookup = .{ .kind = kind, .base = if (has) @fromBackingInt(@intCast(base)) else null, .a = try r.below(NodeId, i), .c = try r.below(NodeId, i), .n = try r.int(u8) } };
            },
            .elem => blk: {
                const k = std.enums.fromInt(ElemKind, try r.int(u8)) orelse return error.BadProgram;
                const op = try r.int(u8);
                switch (k) {
                    .unary => if (op >= n_unary) return error.BadProgram,
                    .binary => if (op >= n_binary) return error.BadProgram,
                    .select => {},
                }
                break :blk .{ .elem = .{ .k = k, .op = op, .x = try r.below(NodeId, i), .y = try r.below(NodeId, i), .z = try r.below(NodeId, i) } };
            },
        };
    }

    /// Expression `e` written to `out` as bytecode on its own (a sheet's
    /// formula, saved in its cell: Mnemopyx, 2026-12-12): the nodes it
    /// reaches, the parameters they read (references by their `Ref`,
    /// others by name) and how each reference was written. `loadExpr`
    /// reads it into any builder.
    pub fn saveExpr(b: *const Builder, gpa: Allocator, e: Expr, out: *std.ArrayList(u8)) Allocator.Error!void {
        const n = @backingInt(e.id) + 1;
        var keep = try std.DynamicBitSetUnmanaged.initEmpty(gpa, n);
        defer keep.deinit(gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, e.id);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |x| {
            const i = @backingInt(x);
            if (keep.isSet(i)) continue;
            keep.set(i);
            try stack.appendSlice(gpa, b.operandsOf(x, &buf));
        }
        const map = try gpa.alloc(u32, n);
        defer gpa.free(map);
        const pmap = try gpa.alloc(u32, b.names.items.len);
        defer gpa.free(pmap);
        @memset(pmap, std.math.maxInt(u32));
        var params: std.ArrayList(ParamId) = .empty;
        defer params.deinit(gpa);
        var kept: u32 = 0;
        for (0..n) |i| if (keep.isSet(i)) {
            map[i] = kept;
            kept += 1;
            switch (b.nodes.items[i]) {
                .param => |q| if (pmap[@backingInt(q)] == std.math.maxInt(u32)) {
                    pmap[@backingInt(q)] = @intCast(params.items.len);
                    try params.append(gpa, q);
                },
                else => {},
            }
        };
        const w: Writer = .{ .o = out, .g = gpa };
        try out.appendSlice(gpa, &expr_magic);
        try w.int(u32, @intCast(params.items.len));
        for (params.items) |q| {
            const qi = @backingInt(q);
            if (b.refs.items[qi]) |rr| {
                try w.int(u8, 1);
                try w.int(u64, @backingInt(rr));
            } else {
                try w.int(u8, 0);
                try w.str(b.names.items[qi]);
            }
        }
        try w.int(u32, kept);
        for (0..n) |i| if (keep.isSet(i)) {
            try b.writeNode(w, b.nodes.items[i], map, pmap);
            try w.int(u8, @bitCast(b.flagsOf(@fromBackingInt(@intCast(i)))));
        };
    }

    /// Rewrites, in place, the references an expression saved by
    /// `saveExpr` holds (its reference parameters, its ranges and its
    /// lookups' bases): `map` gives each its new reference, or null to keep
    /// it. Nothing else in the bytes changes, so the provider's moves
    /// (content carried to another sheet) need no builder. Returns how many
    /// were changed.
    pub fn mapExprRefs(bytes: []u8, ctx: anytype, comptime map: fn (@TypeOf(ctx), Ref) ?Ref) error{BadProgram}!usize {
        var r: Reader = .{ .s = bytes };
        if (!std.mem.eql(u8, try r.take(expr_magic.len), &expr_magic)) return error.BadProgram;
        var changed: usize = 0;
        const Patch = struct {
            fn at(bs: []u8, i: usize, c: @TypeOf(ctx), n: *usize) void {
                const old: Ref = @fromBackingInt(std.mem.readInt(u64, bs[i..][0..8], .little));
                if (map(c, old)) |new| if (new != old) {
                    std.mem.writeInt(u64, bs[i..][0..8], @backingInt(new), .little);
                    n.* += 1;
                };
            }
        };
        const np = try r.int(u32);
        for (0..np) |_| switch (try r.int(u8)) {
            0 => _ = try r.str(),
            1 => {
                const i = r.i;
                _ = try r.take(8);
                Patch.at(bytes, i, ctx, &changed);
            },
            else => return error.BadProgram,
        };
        const nn = try r.int(u32);
        for (0..nn) |_| {
            const tag = std.enums.fromInt(std.meta.Tag(Node), try r.int(u8)) orelse return error.BadProgram;
            switch (tag) {
                .num, .len, .ang => _ = try r.take(8),
                .bool => _ = try r.take(1),
                .text => _ = try r.str(),
                .param => _ = try r.take(4),
                .unary => _ = try r.take(5),
                .binary => _ = try r.take(9),
                .select => _ = try r.take(12),
                .reduce => {
                    _ = try r.take(1);
                    const items = try r.int(u32);
                    _ = try r.take(@as(usize, items) * 4);
                },
                .range => {
                    const i = r.i;
                    _ = try r.take(8);
                    Patch.at(bytes, i, ctx, &changed);
                },
                .lookup => {
                    _ = try r.take(1);
                    const has = try r.int(u8);
                    const i = r.i;
                    _ = try r.take(8);
                    if (has != 0) Patch.at(bytes, i, ctx, &changed);
                    _ = try r.take(9);
                },
                .elem => _ = try r.take(14),
            }
            _ = try r.take(1); // flags
        }
        if (r.i != bytes.len) return error.BadProgram;
        return changed;
    }

    /// Whether an expression saved by `saveExpr` works element by element
    /// somewhere (an array formula: `SUM(B2:B4*C2:C4)`); false for bytes
    /// that are not one.
    pub fn savedHasElem(bytes: []const u8) bool {
        var r: Reader = .{ .s = bytes };
        const magic = r.take(expr_magic.len) catch return false;
        if (!std.mem.eql(u8, magic, &expr_magic)) return false;
        const np = r.int(u32) catch return false;
        for (0..np) |_| switch (r.int(u8) catch return false) {
            0 => _ = r.str() catch return false,
            1 => _ = r.take(8) catch return false,
            else => return false,
        };
        const nn = r.int(u32) catch return false;
        for (0..nn) |_| {
            const tag = std.enums.fromInt(std.meta.Tag(Node), r.int(u8) catch return false) orelse return false;
            switch (tag) {
                .elem => return true,
                .num, .len, .ang => _ = r.take(8) catch return false,
                .bool => _ = r.take(1) catch return false,
                .text => _ = r.str() catch return false,
                .param => _ = r.take(4) catch return false,
                .unary => _ = r.take(5) catch return false,
                .binary => _ = r.take(9) catch return false,
                .select => _ = r.take(12) catch return false,
                .reduce => {
                    _ = r.take(1) catch return false;
                    const items = r.int(u32) catch return false;
                    _ = r.take(@as(usize, items) * 4) catch return false;
                },
                .range => _ = r.take(8) catch return false,
                .lookup => _ = r.take(1 + 1 + 8 + 9) catch return false,
            }
            _ = r.take(1) catch return false;
        }
        return false;
    }

    /// An expression saved by `saveExpr`, added to this builder (its
    /// references become this builder's reference parameters, its named
    /// parameters this builder's of the same names).
    pub fn loadExpr(b: *Builder, bytes: []const u8) LoadError!Expr {
        var r: Reader = .{ .s = bytes };
        if (!std.mem.eql(u8, try r.take(expr_magic.len), &expr_magic)) return error.BadProgram;
        const np = try r.int(u32);
        if (np > bytes.len) return error.BadProgram;
        const pmap = try b.gpa.alloc(ParamId, np);
        defer b.gpa.free(pmap);
        for (pmap) |*q| {
            const p = switch (try r.int(u8)) {
                0 => b.param(try r.str()),
                1 => b.ref(@fromBackingInt(@intCast(try r.int(u64)))),
                else => return error.BadProgram,
            };
            if (b.err) |err| return err;
            q.* = p.id;
        }
        const nn = try r.int(u32);
        if (nn == 0 or nn > bytes.len) return error.BadProgram;
        const ids = try b.gpa.alloc(NodeId, nn);
        defer b.gpa.free(ids);
        var last: Expr = undefined;
        for (0..nn) |i| {
            var nd = try b.readNode(b.gpa, &r, i, np, pmap);
            // Operands: saved indices to this builder's nodes.
            switch (nd) {
                .unary => |*u| u.x = ids[@backingInt(u.x)],
                .binary => |*o| {
                    o.x = ids[@backingInt(o.x)];
                    o.y = ids[@backingInt(o.y)];
                },
                .select => |*sl| {
                    sl.c = ids[@backingInt(sl.c)];
                    sl.a = ids[@backingInt(sl.a)];
                    sl.b = ids[@backingInt(sl.b)];
                },
                .reduce => |rd| for (b.lists.items[rd.start..][0..rd.len]) |*x| {
                    x.* = ids[@backingInt(x.*)];
                },
                .lookup => |*l| {
                    l.a = ids[@backingInt(l.a)];
                    l.c = ids[@backingInt(l.c)];
                },
                .elem => |*e| {
                    e.x = ids[@backingInt(e.x)];
                    e.y = ids[@backingInt(e.y)];
                    e.z = ids[@backingInt(e.z)];
                },
                else => {},
            }
            last = b.node(nd);
            if (b.err) |err| return err;
            b.setFlags(last, @bitCast(try r.int(u8)));
            ids[i] = last.id;
        }
        if (r.i != bytes.len) return error.BadProgram;
        if (b.err) |err| return err;
        return last;
    }

    /// Lowers the graph into a new program, gives it `inputs` and runs it
    /// once. The program keeps `a` (`Program.deinit`).
    pub fn evaluate(b: *const Builder, a: Allocator, inputs: []const struct { Param, f64 }) Error!Program {
        if (b.err) |e| return e;
        var p: Program = .init(a);
        errdefer p.deinit();
        for (inputs) |in| {
            if (b.assignmentOf(in[0].id) != null) return error.Reassigned;
            try p.set(in[0], in[1]);
        }
        try p.lower(b);
        try p.runAll();
        return p;
    }
};

// ---------------------------------------------------------------- typing

const OpKind = union(enum) { unary: Unary, binary: Binary };
const Class = enum { arith, compare, logic };

fn classOf(k: OpKind) Class {
    return switch (k) {
        .unary => |u| if (u == .not) .logic else .arith,
        .binary => |o| switch (o) {
            .eq, .ne, .lt, .le, .gt, .ge => .compare,
            .@"and", .@"or" => .logic,
            else => .arith,
        },
    };
}

fn numeric(t: Type) bool {
    return t == .num or t == .len or t == .ang;
}

/// The type of an operation on operands of types `a` and `b` (`b` unused
/// for a unary one), or `invalid`. Exact rules; `loose` (lenient) lets a
/// plain number take a unit where one is needed.
fn rule(op: OpKind, a: Type, b: Type, loose: bool) Type {
    switch (classOf(op)) {
        .logic => {
            const ok = struct {
                fn f(t: Type, l: bool) bool {
                    return t == .bool or (l and numeric(t));
                }
            }.f;
            return if (ok(a, loose) and (op == .unary or ok(b, loose))) .bool else .invalid;
        },
        .compare => {
            const o = op.binary;
            const unit_mix = numeric(a) and numeric(b) and (a == .num or b == .num);
            if (o == .eq or o == .ne) return if (a == b or loose) .bool else .invalid;
            if (a == b and (numeric(a) or a == .text)) return .bool;
            return if (loose and unit_mix) .bool else .invalid;
        },
        .arith => {},
    }
    if (!numeric(a) or (op == .binary and !numeric(b))) return .invalid;
    switch (op) {
        .unary => |u| return switch (u) {
            .neg, .abs, .floor, .ceil, .round => a,
            .sqrt, .exp, .ln => if (a == .num) .num else .invalid,
            .sin, .cos, .tan => if (a == .ang or (loose and a == .num)) .num else .invalid,
            .asin, .acos, .atan => if (a == .num) .ang else .invalid,
            .not => unreachable,
        },
        .binary => |o| switch (o) {
            .add, .sub, .min, .max, .mod => {
                if (a == b) return a;
                if (loose and a == .num) return b;
                if (loose and b == .num) return a;
                return .invalid;
            },
            .mul => {
                if (a == .num) return b;
                if (b == .num) return a;
                return .invalid;
            },
            .div => {
                if (b == .num) return a;
                if (a == b) return .num;
                return .invalid;
            },
            .pow => return if (a == .num and b == .num) .num else .invalid,
            .atan2 => {
                if (a == b and a != .ang) return .ang;
                if (loose and (a == .num or b == .num) and a != .ang and b != .ang) return .ang;
                return .invalid;
            },
            else => unreachable,
        },
    }
}

/// A node's type when built: `invalid` propagates; `any` makes the result
/// `any` (a generic opcode) when lenient, `invalid` when strict; text and
/// booleans in arithmetic are numbers only to a lenient front end, at run
/// time (`any`).
fn staticRule(policy: Policy, op: OpKind, a: Type, b_in: Type) Type {
    const b = if (op == .unary) Type.num else b_in;
    if (a == .invalid or b == .invalid) return .invalid;
    const loose = policy == .lenient;
    if (a == .any or b == .any) return if (loose) .any else .invalid;
    const t = rule(op, a, b, loose);
    if (t == .invalid and loose and classOf(op) == .arith and (!numeric(a) or !numeric(b))) return .any;
    return t;
}

fn staticSelect(policy: Policy, c: Type, a: Type, b: Type) Type {
    if (c == .invalid or a == .invalid or b == .invalid) return .invalid;
    const loose = policy == .lenient;
    if (c != .bool and !(loose and (c == .any or numeric(c)))) return .invalid;
    if (a == .any or b == .any) return if (loose) .any else .invalid;
    if (a == b) return a;
    if (loose and numeric(a) and numeric(b)) {
        if (a == .num) return b;
        if (b == .num) return a;
    }
    // Branches of different kinds: the value says (lenient only).
    return if (loose) .any else .invalid;
}

const ReduceAcc = struct {
    unit: ?Type = null,
    bad: bool = false,
    any: bool = false,

    fn add(r: *ReduceAcc, policy: Policy, op: Reduce, t: Type) void {
        const loose = policy == .lenient;
        switch (t) {
            .invalid => r.bad = true,
            .any => if (loose) {
                r.any = true;
            } else {
                r.bad = true;
            },
            // Skipped by the reduction, as a spreadsheet's range does.
            .text, .bool => if (!loose) {
                r.bad = true;
            },
            .num, .len, .ang => if (op != .count) {
                if (op == .product and t != .num) {
                    r.bad = true;
                } else if (t != .num or !loose) {
                    if (r.unit) |u| {
                        if (u != t) r.bad = true;
                    } else r.unit = t;
                }
            },
        }
    }

    fn result(r: ReduceAcc, op: Reduce) Type {
        if (r.bad) return .invalid;
        if (op == .count) return .num;
        if (r.any) return .any;
        return r.unit orelse .num;
    }
};

// ---------------------------------------------------------------- bytecode

const save_magic = [_]u8{ 'Z', 'L', 'V', 1 };
const expr_magic = [_]u8{ 'Z', 'L', 'E', 1 };

/// Writes saved programs and expressions (`Builder.save`, `saveExpr`).
const Writer = struct {
    o: *std.ArrayList(u8),
    g: Allocator,
    fn int(w: Writer, comptime T: type, v: T) Allocator.Error!void {
        var bytes: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &bytes, v, .little);
        try w.o.appendSlice(w.g, &bytes);
    }
    fn str(w: Writer, t: []const u8) Allocator.Error!void {
        try w.int(u32, @intCast(t.len));
        try w.o.appendSlice(w.g, t);
    }
};

/// Reads a saved program (`Builder.load`).
const Reader = struct {
    s: []const u8,
    i: usize = 0,

    fn take(r: *Reader, n: usize) error{BadProgram}![]const u8 {
        if (r.s.len - r.i < n) return error.BadProgram;
        defer r.i += n;
        return r.s[r.i..][0..n];
    }
    fn int(r: *Reader, comptime T: type) error{BadProgram}!T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    fn str(r: *Reader) error{BadProgram}![]const u8 {
        return r.take(try r.int(u32));
    }
    /// An index below `n` (a node reads only nodes before it).
    fn below(r: *Reader, comptime T: type, n: usize) error{BadProgram}!T {
        const v = try r.int(u32);
        if (v >= n) return error.BadProgram;
        return @fromBackingInt(@intCast(v));
    }
};

/// A lookup instruction's state (`Program.lookups`).
const LookupState = struct { kind: Lookup, base: ?Ref, n: u8, last: ?Ref = null, text: ?u32 = null };

/// One slot's value at run time: a tag, a number (a boolean as 0 or 1),
/// and for text its index in the program's texts, for an error its kind.
pub const Slot = struct { n: f64 = 0, tag: Tag = .num, aux: u32 = 0 };

const Ranged = struct { start: u32, len: u32, plain: u32, estart: u32 = 0, elen: u32 = 0, nleaf: u32 = 0 };
const Leaf = union(enum) { slot: u32, range: Ref, elem: u32 };
const PElem = struct { k: ElemKind, op: u8, x: Leaf, y: Leaf, z: Leaf };

/// An array standing alone, as last run: its values row by row (texts
/// its own).
pub const Spilled = struct {
    rows: u32,
    cols: u32,
    v: []Value,
    /// The program's text its first element's text goes in.
    text: u32 = 0,

    fn free(x: *Spilled, a: Allocator) void {
        for (x.v) |v| if (v == .text) a.free(v.text);
        a.free(x.v);
        x.v = &.{};
    }

    /// Element (r, c) (null: outside it).
    pub fn at(x: Spilled, r: usize, c: usize) ?Value {
        if (r >= x.rows or c >= x.cols) return null;
        return x.v[r * x.cols + c];
    }
};

/// An array of values, row by row (element-wise evaluation).
const Arr = struct {
    rows: u32,
    cols: u32,
    v: []Slot,

    fn one(a: Allocator, s: Slot) Allocator.Error!Arr {
        const v = try a.alloc(Slot, 1);
        v[0] = s;
        return .{ .rows = 1, .cols = 1, .v = v };
    }

    /// Element (r, c), a single row or column repeated; past the end:
    /// `#N/A`.
    fn at(x: Arr, r: usize, c: usize) Slot {
        const rr = if (x.rows == 1) 0 else r;
        const cc = if (x.cols == 1) 0 else c;
        if (rr >= x.rows or cc >= x.cols) return errSlot(.na);
        return x.v[rr * x.cols + cc];
    }
};

/// One instruction: `slots[dst] = op(slots[x], slots[y])`; a select reads
/// `x` (the condition), `y`, `z`; a reduction the slots `args[x..][0..y]`.
/// A typed op expects operands tagged `tx`, `ty` and writes `t`.
pub const Inst = struct { op: Op, t: Tag = .num, tx: Tag = .num, ty: Tag = .num, dst: u32, x: u32, y: u32, z: u32 = 0 };

const n_unary = std.meta.fieldNames(Unary).len;
const n_binary = std.meta.fieldNames(Binary).len;
const n_typed = n_unary + n_binary;
const op_copy = 2 * n_typed;
const op_select = op_copy + 1;
const op_reduce = op_select + 1;
const op_lookup = op_reduce + std.meta.fieldNames(Reduce).len;

/// The bytecode's operations: the typed ones (plain arithmetic: their
/// operands' types known), the generic ones (`g_…`: dispatch on the
/// values' tags), `copy` (an assignment), `select`, the reductions.
pub const Op = blk: {
    const u = std.meta.fieldNames(Unary);
    const bi = std.meta.fieldNames(Binary);
    const r = std.meta.fieldNames(Reduce);
    const total = op_reduce + r.len + 1;
    var names: [total][]const u8 = undefined;
    var values: [total]u8 = undefined;
    for (u, 0..) |f, i| names[i] = f;
    for (bi, 0..) |f, i| names[u.len + i] = f;
    for (u, 0..) |f, i| names[n_typed + i] = "g_" ++ f;
    for (bi, 0..) |f, i| names[n_typed + u.len + i] = "g_" ++ f;
    names[op_copy] = "copy";
    names[op_select] = "select";
    for (r, 0..) |f, i| names[op_reduce + i] = "r_" ++ f;
    names[op_lookup] = "lookup";
    for (&values, 0..) |*v, i| v.* = i;
    break :blk @Enum(u8, .exhaustive, &names, &values);
};

/// Whether an opcode is a typed one (no dispatch inside).
pub fn isTyped(op: Op) bool {
    return @backingInt(op) < n_typed;
}
/// Whether an opcode is a generic one (dispatch on tags).
pub fn isGeneric(op: Op) bool {
    const k = @backingInt(op);
    return k >= n_typed and k < op_copy;
}

fn opFor(k: OpKind, generic_op: bool) Op {
    const base: usize = switch (k) {
        .unary => |u| @backingInt(u),
        .binary => |o| n_unary + @as(usize, @backingInt(o)),
    };
    return @fromBackingInt(@intCast(base + if (generic_op) n_typed else 0));
}

fn kindOf(comptime k: usize) OpKind {
    const j = k % n_typed;
    return if (j < n_unary) .{ .unary = @fromBackingInt(@intCast(j)) } else .{ .binary = @fromBackingInt(@intCast(j - n_unary)) };
}

fn tagOf(t: Type) Tag {
    return switch (t) {
        .num => .num,
        .len => .len,
        .ang => .ang,
        .bool => .bool,
        .text => .text,
        .any, .invalid => .err,
    };
}

/// Tags a typed op works on (numbers; booleans as 0 and 1).
fn plain(t: Tag) bool {
    return t == .num or t == .len or t == .ang or t == .bool;
}

/// A builder's graph lowered to bytecode, all at run time (Mnemopyx,
/// 2026-12-11: users enter formulas and parameters while it runs).
///
/// Each node and each parameter has a slot; an operation node is an
/// instruction writing its slot, an assignment a `copy` into its
/// parameter's slot, a parameter read the parameter's slot itself. Every
/// slot keeps its value until an instruction that writes it runs again.
/// Per slot, the program keeps the instructions that read it: that is the
/// whole dependency structure, kept up to date as instructions are added,
/// edited or cleared, never recomputed as a whole.
///
/// `lower(b)` lowers what the builder gained or changed since the last
/// call (new nodes, new parameters, edited assignments) and clears what an
/// edit left stale; `set` gives an input a value. Both mark where a change
/// starts. `run` follows the readers from there, orders the instructions
/// it reaches by what they read (a cycle refused) and executes them in one
/// labeled-switch loop (`continue :dispatch`: each operation's handler
/// jumps straight to the next one's). Only those run.
///
/// Quickening: a generic op whose operands turn out plain (numbers,
/// lengths, angles, booleans) rewrites itself in place into the typed op
/// for those tags; a typed op that meets other tags (a cell that became
/// text) rewrites itself back.
///
/// Clearing: an edited or dropped formula's nodes, and a refused one's,
/// are cleared when nothing reads them any more (instructions taken out of
/// the reader lists, so they never run again), unless kept (`keep`); one
/// used again by a later formula is lowered again. When cleared
/// instructions are more than half the code, the code is compacted.
pub const Program = struct {
    gpa: Allocator,
    code: std.ArrayList(Inst) = .empty,
    /// Per instruction, whether it is in use.
    live: std.ArrayList(bool) = .empty,
    slots: std.ArrayList(Slot) = .empty,
    /// Per slot, the instructions reading it.
    readers: std.ArrayList(std.ArrayList(u32)) = .empty,
    /// The operand slots of reductions.
    args: std.ArrayList(u32) = .empty,
    /// Text values (literals copied from the builder, values set).
    texts: std.ArrayList([]const u8) = .empty,
    /// Per node lowered: its slot, its instruction, whether it was
    /// cleared, whether it is kept.
    node_slot: std.ArrayList(u32) = .empty,
    node_inst: std.ArrayList(?u32) = .empty,
    node_dead: std.ArrayList(bool) = .empty,
    pinned: std.ArrayList(bool) = .empty,
    /// Per parameter, its slot, whether it has a value, its copy and the
    /// node it copies.
    param_slot: std.ArrayList(?u32) = .empty,
    known: std.ArrayList(bool) = .empty,
    copy: std.ArrayList(?u32) = .empty,
    copy_src: std.ArrayList(?NodeId) = .empty,
    /// How much of the builder's edit and refusal logs has been lowered,
    /// how many of its parameters looked at for references.
    edits_seen: usize = 0,
    params_seen: usize = 0,
    moves_seen: usize = 0,
    refused_seen: usize = 0,
    /// Instructions not in use, waiting for compaction.
    dead: usize = 0,
    /// Instructions to run from at the next `run`.
    roots: std.ArrayList(u32) = .empty,
    /// Scratch for `run`: marks per instruction, the order, the walk.
    mark: std.ArrayList(u32) = .empty,
    epoch: u32 = 0,
    order: std.ArrayList(u32) = .empty,
    walk: std.ArrayList(struct { k: u32, i: u32, start: u32, end: u32 }) = .empty,
    /// The provider (the builder's, taken when lowered).
    provider: ?Provider = null,
    /// Reference parameters' slots, both ways.
    slot_ref: std.AutoHashMapUnmanaged(u32, Ref) = .empty,
    ref_slot: std.AutoHashMapUnmanaged(Ref, u32) = .empty,
    /// Ranges read by reductions: per reduction with ranges (`Inst.z` - 1),
    /// its ranges' place in `range_list`.
    /// `range_list[start..][0..len]`: the reduction's own ranges (the
    /// first `plain`), then the ranges inside its element-wise items;
    /// `elem_roots[estart..][0..elen]` those items (into `elems`); `nleaf`
    /// slots the items read, in `args` after the reduction's own.
    ranged: std.ArrayList(Ranged) = .empty,
    range_list: std.ArrayList(Ref) = .empty,
    elems: std.ArrayList(PElem) = .empty,
    elem_roots: std.ArrayList(u32) = .empty,
    /// Arrays standing alone (`Reduce.spill`), by their slot, as last run.
    spills: std.AutoHashMapUnmanaged(u32, Spilled) = .empty,
    /// Per range, the instructions reading it (one edge per range, not one
    /// per cell): reached through the provider's `covering`.
    range_readers: std.AutoHashMapUnmanaged(Ref, std.ArrayList(u32)) = .empty,
    /// Lookups (`Inst.z`): kind, base, the cell they reached last run (a
    /// dynamic dependency edge, replaced each run) and its text's index.
    lookups: std.ArrayList(LookupState) = .empty,
    /// Per cell, the lookups that reached it last run.
    dyn_readers: std.AutoHashMapUnmanaged(Ref, std.ArrayList(u32)) = .empty,
    /// Instructions whose result depends on positions (reductions over
    /// ranges, lookups): run again after a structural edit.
    positional: std.ArrayList(u32) = .empty,
    /// Lookups that reached another cell this run (run again, ordered by
    /// their new edges).
    retargeted: std.ArrayList(u32) = .empty,
    /// Scratch: a frame's readers, references.
    nbrs: std.ArrayList(u32) = .empty,
    scratch: std.ArrayList(Ref) = .empty,
    /// Counters (for measurement and tests): instructions the last run
    /// executed, ops quickened and fallen back, nodes cleared.
    last_ran: usize = 0,
    quickened: usize = 0,
    deopts: usize = 0,
    cleared: usize = 0,

    pub fn init(gpa: Allocator) Program {
        return .{ .gpa = gpa };
    }

    pub fn deinit(p: *Program) void {
        const a = p.gpa;
        for (p.readers.items) |*r| r.deinit(a);
        for (p.texts.items) |t| a.free(t);
        inline for (.{ &p.code, &p.live, &p.slots, &p.readers, &p.args, &p.texts, &p.node_slot, &p.node_inst, &p.node_dead, &p.pinned, &p.param_slot, &p.known, &p.copy, &p.copy_src, &p.roots, &p.mark, &p.order, &p.walk, &p.ranged, &p.range_list, &p.elems, &p.elem_roots, &p.lookups, &p.positional, &p.retargeted, &p.nbrs, &p.scratch }) |l| l.deinit(a);
        {
            var it = p.spills.valueIterator();
            while (it.next()) |x| x.free(a);
            p.spills.deinit(a);
        }
        inline for (.{ &p.range_readers, &p.dyn_readers }) |m| {
            var it = m.valueIterator();
            while (it.next()) |l| l.deinit(a);
            m.deinit(a);
        }
        p.slot_ref.deinit(a);
        p.ref_slot.deinit(a);
    }

    /// Instructions in use.
    pub fn size(p: *const Program) usize {
        return p.code.items.len - p.dead;
    }

    fn newSlot(p: *Program, v: Slot) Allocator.Error!u32 {
        const s: u32 = @intCast(p.slots.items.len);
        try p.readers.ensureUnusedCapacity(p.gpa, 1);
        try p.slots.append(p.gpa, v);
        p.readers.appendAssumeCapacity(.empty);
        return s;
    }

    /// Parameter `i`'s slot, made when first needed.
    fn paramSlot(p: *Program, i: usize) Allocator.Error!u32 {
        while (p.param_slot.items.len <= i) {
            try p.param_slot.append(p.gpa, null);
            try p.known.append(p.gpa, false);
            try p.copy.append(p.gpa, null);
            try p.copy_src.append(p.gpa, null);
        }
        if (p.param_slot.items[i]) |s| return s;
        const s = try p.newSlot(.{});
        p.param_slot.items[i] = s;
        return s;
    }

    /// The slots instruction `in` reads.
    fn operands(p: *const Program, in: Inst, buf: *[3]u32) []const u32 {
        const k = @backingInt(in.op);
        if (k == op_lookup) {
            buf.* = .{ in.x, in.y, in.y };
            return buf[0..2];
        }
        if (k >= op_reduce) {
            const extra = if (in.z != 0) p.ranged.items[in.z - 1].nleaf else 0;
            return p.args.items[in.x..][0 .. in.y + extra];
        }
        buf.* = .{ in.x, in.y, in.z };
        if (k == op_select) return buf[0..3];
        if (k == op_copy) return buf[0..1];
        return if ((k % n_typed) < n_unary) buf[0..1] else buf[0..2];
    }

    fn addInst(p: *Program, in: Inst) Allocator.Error!u32 {
        const k: u32 = @intCast(p.code.items.len);
        try p.code.append(p.gpa, in);
        try p.live.append(p.gpa, true);
        try p.mark.append(p.gpa, 0);
        var buf: [3]u32 = undefined;
        for (p.operands(in, &buf)) |s| try p.readers.items[s].append(p.gpa, k);
        try p.roots.append(p.gpa, k);
        return k;
    }

    /// Takes instruction `k` out of the reader lists of what it reads.
    fn unhook(p: *Program, k: u32) void {
        var buf: [3]u32 = undefined;
        for (p.operands(p.code.items[k], &buf)) |s| {
            const r = &p.readers.items[s];
            for (r.items, 0..) |x, i| if (x == k) {
                _ = r.swapRemove(i);
                break;
            };
        }
    }

    fn kill(p: *Program, k: u32) void {
        p.unhook(k);
        p.unhookRefs(k);
        p.live.items[k] = false;
        p.dead += 1;
    }

    /// Takes instruction `k` out of the range and dynamic readers.
    fn unhookRefs(p: *Program, k: u32) void {
        const in = p.code.items[k];
        const op = @backingInt(in.op);
        if (op >= op_reduce and op < op_lookup and in.z != 0) {
            const e = p.ranged.items[in.z - 1];
            for (p.range_list.items[e.start..][0..e.len]) |r| p.dropReader(&p.range_readers, r, k, true);
        } else if (op == op_lookup) {
            const l = &p.lookups.items[in.z];
            if (l.last) |r| p.dropReader(&p.dyn_readers, r, k, false);
            l.last = null;
        } else return;
        for (p.positional.items, 0..) |x, i| if (x == k) {
            _ = p.positional.swapRemove(i);
            break;
        };
    }

    fn dropReader(p: *Program, m: *std.AutoHashMapUnmanaged(Ref, std.ArrayList(u32)), r: Ref, k: u32, unwatch: bool) void {
        const l = m.getPtr(r) orelse return;
        for (l.items, 0..) |x, i| if (x == k) {
            _ = l.swapRemove(i);
            break;
        };
        if (l.items.len == 0) {
            l.deinit(p.gpa);
            _ = m.remove(r);
            if (unwatch) if (p.provider) |pv| pv.watch(r, false) catch {};
        }
    }

    fn addReader(p: *Program, m: *std.AutoHashMapUnmanaged(Ref, std.ArrayList(u32)), r: Ref, k: u32, watch: bool) Allocator.Error!void {
        const g = try m.getOrPut(p.gpa, r);
        if (!g.found_existing) {
            g.value_ptr.* = .empty;
            if (watch) if (p.provider) |pv| pv.watch(r, true) catch |e| {
                _ = m.remove(r);
                return e;
            };
        }
        try g.value_ptr.append(p.gpa, k);
    }

    /// Keeps expression `e` computed even if an edit leaves nothing else
    /// reading it (an expression the caller reads, shared with a formula
    /// that is edited).
    pub fn keep(p: *Program, e: Expr) Allocator.Error!void {
        const i = @backingInt(e.id);
        while (p.pinned.items.len <= i) try p.pinned.append(p.gpa, false);
        p.pinned.items[i] = true;
    }

    /// Lowers what `b` gained or changed since the last call: new nodes
    /// (each an instruction, typed or generic by its operands' types, or a
    /// slot), then edited assignments (each a copy made, re-pointed or
    /// dropped), then clears what the edits and refusals left stale. What it
    /// adds or edits runs at the next `run`. A node of invalid type lowers
    /// to a `#VALUE!` slot (no formula can be assigned it).
    /// error.Unassigned if a new node reads an input with no value.
    pub fn lower(p: *Program, b: *const Builder) Error!void {
        if (b.err) |e| return e;
        p.provider = b.provider;
        const first = p.node_slot.items.len;
        if (b.names.items.len > 0) _ = try p.paramSlot(b.names.items.len - 1);
        // Reference parameters: their slots known both ways.
        for (b.refs.items[p.params_seen..], p.params_seen..) |r, i| if (r) |rr| {
            const sl = try p.paramSlot(i);
            try p.slot_ref.put(p.gpa, sl, rr);
            try p.ref_slot.put(p.gpa, rr, sl);
            // An input: its value is the provider's.
            if (b.assigned.items[i] == null and !p.known.items[i]) if (b.provider) |pv| {
                try p.putAt(i, try p.slotFrom(pv.read(rr), null));
            };
        };
        p.params_seen = b.refs.items.len;
        // Retargeted references: their slots known by their new references.
        for (b.moves.items[p.moves_seen..]) |q| {
            const i = @backingInt(q);
            if (i >= p.param_slot.items.len) continue;
            const sl = p.param_slot.items[i] orelse continue;
            if (p.slot_ref.get(sl)) |old| {
                if (p.ref_slot.get(old) == sl) _ = p.ref_slot.remove(old);
            }
            const r = b.refs.items[i] orelse continue;
            try p.slot_ref.put(p.gpa, sl, r);
            if (b.ref_params.get(r) == q) try p.ref_slot.put(p.gpa, r, sl);
        }
        p.moves_seen = b.moves.items.len;
        while (p.pinned.items.len < b.nodes.items.len) try p.pinned.append(p.gpa, false);
        for (b.nodes.items[first..], b.types.items[first..], first..) |n, t, i| {
            const s: u32 = if (t == .invalid)
                try p.newSlot(errSlot(.value))
            else switch (n) {
                .num => |x| try p.newSlot(.{ .n = x, .tag = .num }),
                .len => |x| try p.newSlot(.{ .n = x, .tag = .len }),
                .ang => |x| try p.newSlot(.{ .n = x, .tag = .ang }),
                .bool => |x| try p.newSlot(.{ .n = if (x) 1 else 0, .tag = .bool }),
                .text => |ti| blk: {
                    const copy = try p.gpa.dupe(u8, b.texts.items[ti]);
                    p.texts.append(p.gpa, copy) catch |e| {
                        p.gpa.free(copy);
                        return e;
                    };
                    break :blk try p.newSlot(.{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) });
                },
                .param => |q| try p.paramSlot(@backingInt(q)),
                else => try p.newSlot(.{}),
            };
            try p.node_slot.append(p.gpa, s);
            try p.node_inst.append(p.gpa, null);
            try p.node_dead.append(p.gpa, false);
            if (t != .invalid) try p.emit(b, @intCast(i));
        }
        var stale: std.ArrayList(NodeId) = .empty;
        defer stale.deinit(p.gpa);
        for (b.edits.items[p.edits_seen..]) |q| {
            const i = @backingInt(q);
            const dst = try p.paramSlot(i);
            const src = b.assignmentOf(q);
            if (p.copy_src.items[i]) |old| try stale.append(p.gpa, old);
            if (p.copy.items[i]) |k| {
                if (p.live.items[k]) p.unhook(k);
                if (src) |x| {
                    try p.ensure(b, x);
                    const from = p.node_slot.items[@backingInt(x)];
                    p.code.items[k].x = from;
                    try p.readers.items[from].append(p.gpa, k);
                    if (!p.live.items[k]) {
                        p.live.items[k] = true;
                        p.dead -= 1;
                    }
                    try p.roots.append(p.gpa, k);
                } else if (p.live.items[k]) {
                    // Now an input: it keeps the value it last had.
                    p.live.items[k] = false;
                    p.dead += 1;
                    p.known.items[i] = true;
                }
            } else if (src) |x| {
                try p.ensure(b, x);
                const from = p.node_slot.items[@backingInt(x)];
                p.copy.items[i] = try p.addInst(.{ .op = .copy, .dst = dst, .x = from, .y = from });
            }
            p.copy_src.items[i] = src;
        }
        p.edits_seen = b.edits.items.len;
        try stale.appendSlice(p.gpa, b.refused.items[p.refused_seen..]);
        p.refused_seen = b.refused.items.len;
        try p.clear(b, stale.items);
        if (p.dead > 16 and 2 * p.dead > p.code.items.len) try p.compact();
        // Every input the new nodes read has a value (a reference's, from
        // its provider).
        for (b.nodes.items[first..]) |n| switch (n) {
            .param => |q| {
                const i = @backingInt(q);
                if (b.assignmentOf(q) != null or p.known.items[i]) continue;
                const r = b.refOf(q) orelse return error.Unassigned;
                const pv = p.provider orelse return error.Unassigned;
                try p.putAt(i, try p.slotFrom(pv.read(r), null));
            },
            else => {},
        };
    }

    /// A slot holding value `v` (text copied, into text `reuse` if given).
    fn slotFrom(p: *Program, v: Value, reuse: ?u32) Allocator.Error!Slot {
        return switch (v) {
            .num, .len, .ang => |x| .{ .n = x, .tag = std.meta.activeTag(v) },
            .bool => |x| .{ .n = if (x) 1 else 0, .tag = .bool },
            .err => |e| errSlot(e),
            .text => |t| blk: {
                const copy = try p.gpa.dupe(u8, t);
                if (reuse) |ti| {
                    p.gpa.free(p.texts.items[ti]);
                    p.texts.items[ti] = copy;
                    break :blk .{ .tag = .text, .aux = ti };
                }
                p.texts.append(p.gpa, copy) catch |e| {
                    p.gpa.free(copy);
                    return e;
                };
                break :blk .{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) };
            },
        };
    }

    /// The instruction for operation node `n` (its slot made, its
    /// operands lowered): typed when every operand's type is known and
    /// plain, else generic.
    fn emit(p: *Program, b: *const Builder, n: u32) Error!void {
        const t = b.types.items[n];
        const dst = p.node_slot.items[n];
        var buf: [3]NodeId = undefined;
        for (b.operandsOf(@fromBackingInt(@intCast(n)), &buf)) |x| try p.ensure(b, x);
        const k: ?u32 = switch (b.nodes.items[n]) {
            .unary => |u| try p.addInst(p.arith(b, .{ .unary = u.op }, t, dst, u.x, u.x)),
            .binary => |o| try p.addInst(p.arith(b, .{ .binary = o.op }, t, dst, o.x, o.y)),
            .select => |s| try p.addInst(.{ .op = .select, .dst = dst, .x = p.slotOf(s.c), .y = p.slotOf(s.a), .z = p.slotOf(s.b) }),
            .reduce => |r| blk: {
                const start: u32 = @intCast(p.args.items.len);
                const rstart: u32 = @intCast(p.range_list.items.len);
                const items = b.lists.items[r.start..][0..r.len];
                for (items) |x| switch (b.nodes.items[@backingInt(x)]) {
                    .range => |rr| try p.range_list.append(p.gpa, rr),
                    .elem => {},
                    else => try p.args.append(p.gpa, p.slotOf(x)),
                };
                const own: u32 = @intCast(p.args.items.len - start);
                const plain_n: u32 = @intCast(p.range_list.items.len - rstart);
                const estart: u32 = @intCast(p.elem_roots.items.len);
                for (items) |x| if (b.nodes.items[@backingInt(x)] == .elem) {
                    const root = try p.lowerElem(b, x);
                    try p.elem_roots.append(p.gpa, root);
                };
                const elen: u32 = @intCast(p.elem_roots.items.len - estart);
                const nr: u32 = @intCast(p.range_list.items.len - rstart);
                var z: u32 = 0;
                if (nr > 0 or elen > 0) {
                    try p.ranged.append(p.gpa, .{ .start = rstart, .len = nr, .plain = plain_n, .estart = estart, .elen = elen, .nleaf = @intCast(p.args.items.len - start - own) });
                    z = @intCast(p.ranged.items.len);
                }
                const k = try p.addInst(.{ .op = @fromBackingInt(@intCast(op_reduce + @as(usize, @backingInt(r.op)))), .dst = dst, .x = start, .y = own, .z = z });
                if (nr > 0) {
                    for (p.range_list.items[rstart..][0..nr]) |rr| try p.addReader(&p.range_readers, rr, k, true);
                    try p.positional.append(p.gpa, k);
                }
                break :blk k;
            },
            .lookup => |l| blk: {
                try p.lookups.append(p.gpa, .{ .kind = l.kind, .base = l.base, .n = l.n });
                const k = try p.addInst(.{ .op = .lookup, .dst = dst, .x = p.slotOf(l.a), .y = p.slotOf(l.c), .z = @intCast(p.lookups.items.len - 1) });
                try p.positional.append(p.gpa, k);
                break :blk k;
            },
            .range, .elem => blk: {
                // A range or an array read as a value by itself.
                p.slots.items[dst] = errSlot(.value);
                break :blk null;
            },
            else => null,
        };
        p.node_inst.items[n] = k;
        p.node_dead.items[n] = false;
    }

    /// An element-wise node's tree, into `elems` (its index): ranges in it
    /// added to `range_list`, the other operands' slots to `args`.
    fn lowerElem(p: *Program, b: *const Builder, x: NodeId) Error!u32 {
        const e = b.nodes.items[@backingInt(x)].elem;
        var leaves: [3]Leaf = undefined;
        const ops = [3]NodeId{ e.x, e.y, e.z };
        const n: usize = switch (e.k) {
            .unary => 1,
            .binary => 2,
            .select => 3,
        };
        for (ops[0..n], 0..) |o, i| leaves[i] = switch (b.nodes.items[@backingInt(o)]) {
            .range => |rr| rng: {
                try p.range_list.append(p.gpa, rr);
                break :rng .{ .range = rr };
            },
            .elem => .{ .elem = try p.lowerElem(b, o) },
            else => sl: {
                try p.args.append(p.gpa, p.slotOf(o));
                break :sl .{ .slot = p.slotOf(o) };
            },
        };
        for (n..3) |i| leaves[i] = leaves[0];
        try p.elems.append(p.gpa, .{ .k = e.k, .op = e.op, .x = leaves[0], .y = leaves[1], .z = leaves[2] });
        return @intCast(p.elems.items.len - 1);
    }

    fn slotOf(p: *const Program, x: NodeId) u32 {
        return p.node_slot.items[@backingInt(x)];
    }

    fn arith(p: *const Program, b: *const Builder, k: OpKind, t: Type, dst: u32, x: NodeId, y: NodeId) Inst {
        const tx = tagOf(b.typeAt(x));
        const ty = tagOf(b.typeAt(y));
        const typed_op = t != .any and plain(tx) and plain(ty);
        return .{ .op = opFor(k, !typed_op), .t = tagOf(t), .tx = tx, .ty = ty, .dst = dst, .x = p.slotOf(x), .y = p.slotOf(y) };
    }

    /// Lowers node `x` again if it was cleared (a formula uses it again).
    fn ensure(p: *Program, b: *const Builder, x: NodeId) Error!void {
        const i = @backingInt(x);
        if (!p.node_dead.items[i]) return;
        try p.emit(b, i);
    }

    /// Clears the operation nodes under `from` (formulas an edit replaced,
    /// dropped or refused) that nothing reads any more, highest first, so
    /// a node is cleared before the nodes it reads are looked at.
    fn clear(p: *Program, b: *const Builder, from: []const NodeId) Error!void {
        if (from.len == 0) return;
        var seen = try std.DynamicBitSetUnmanaged.initEmpty(p.gpa, b.nodes.items.len);
        defer seen.deinit(p.gpa);
        var stack: std.ArrayList(NodeId) = .empty;
        defer stack.deinit(p.gpa);
        var under: std.ArrayList(u32) = .empty;
        defer under.deinit(p.gpa);
        try stack.appendSlice(p.gpa, from);
        var buf: [3]NodeId = undefined;
        while (stack.pop()) |n| {
            const i = @backingInt(n);
            if (seen.isSet(i)) continue;
            seen.set(i);
            if (p.node_inst.items[i] == null or p.node_dead.items[i]) continue;
            try under.append(p.gpa, i);
            try stack.appendSlice(p.gpa, b.operandsOf(n, &buf));
        }
        std.mem.sort(u32, under.items, {}, std.sort.desc(u32));
        for (under.items) |i| {
            if (p.pinned.items[i]) continue;
            if (p.readers.items[p.node_slot.items[i]].items.len != 0) continue;
            p.kill(p.node_inst.items[i].?);
            p.node_dead.items[i] = true;
            p.cleared += 1;
        }
    }

    /// Drops the instructions not in use from the code, renumbering the
    /// rest.
    pub fn compact(p: *Program) Allocator.Error!void {
        const old = p.code.items.len;
        const map = try p.gpa.alloc(u32, old);
        defer p.gpa.free(map);
        var j: u32 = 0;
        for (0..old) |k| {
            if (!p.live.items[k]) {
                map[k] = std.math.maxInt(u32);
                continue;
            }
            map[k] = j;
            p.code.items[j] = p.code.items[k];
            j += 1;
        }
        p.code.shrinkRetainingCapacity(j);
        p.live.shrinkRetainingCapacity(j);
        @memset(p.live.items, true);
        p.mark.shrinkRetainingCapacity(j);
        @memset(p.mark.items, 0);
        p.epoch = 0;
        for (p.readers.items) |r| for (r.items) |*k| {
            k.* = map[k.*];
        };
        for (p.node_inst.items) |*k| if (k.*) |v| {
            k.* = if (map[v] == std.math.maxInt(u32)) null else map[v];
        };
        for (p.copy.items, p.copy_src.items) |*k, *src| if (k.*) |v| {
            if (map[v] == std.math.maxInt(u32)) {
                k.* = null;
                src.* = null;
            } else k.* = map[v];
        };
        inline for (.{ &p.roots, &p.positional, &p.retargeted }) |l| {
            var w: usize = 0;
            for (l.items) |k| if (map[k] != std.math.maxInt(u32)) {
                l.items[w] = map[k];
                w += 1;
            };
            l.shrinkRetainingCapacity(w);
        }
        inline for (.{ &p.range_readers, &p.dyn_readers }) |m| {
            var it = m.valueIterator();
            while (it.next()) |l| for (l.items) |*k| {
                k.* = map[k.*];
            };
        }
        p.dead = 0;
    }

    /// Gives input `param` the number `v`, of the parameter's type (a
    /// plain number if untyped); what reads it runs at the next `run`
    /// (nothing, if it is what it has). error.Reassigned if an assignment
    /// gives it its value.
    pub fn set(p: *Program, param: Param, v: f64) Error!void {
        const t: Tag = switch (param.typ()) {
            .len => .len,
            .ang => .ang,
            else => .num,
        };
        return p.put(param, .{ .n = v, .tag = t });
    }

    /// Gives input `param` value `v` (text copied). error.TypeMismatch if
    /// the parameter is typed and `v` is not of its type.
    pub fn setValue(p: *Program, param: Param, v: Value) Error!void {
        const want = param.typ();
        if (want != .any and want != .invalid and tagOf(want) != std.meta.activeTag(v)) return error.TypeMismatch;
        return switch (v) {
            .num, .len, .ang => |x| p.put(param, .{ .n = x, .tag = std.meta.activeTag(v) }),
            .bool => |x| p.put(param, .{ .n = if (x) 1 else 0, .tag = .bool }),
            .err => |e| p.put(param, errSlot(e)),
            .text => |s| {
                const copy = try p.gpa.dupe(u8, s);
                p.texts.append(p.gpa, copy) catch |e| {
                    p.gpa.free(copy);
                    return e;
                };
                return p.put(param, .{ .tag = .text, .aux = @intCast(p.texts.items.len - 1) });
            },
        };
    }

    fn put(p: *Program, param: Param, v: Slot) Error!void {
        return p.putAt(@backingInt(param.id), v);
    }

    fn putAt(p: *Program, i: usize, v: Slot) Error!void {
        const s = try p.paramSlot(i);
        if (p.copy.items[i]) |k| if (p.live.items[k]) return error.Reassigned;
        const old = p.slots.items[s];
        if (p.known.items[i] and old.tag == v.tag and old.n == v.n and old.aux == v.aux and v.tag != .text) return;
        p.slots.items[s] = v;
        p.known.items[i] = true;
        try p.readersOf(s, &p.roots);
    }

    /// Appends to `out` what reads slot `s`: its readers, and for a
    /// reference's slot the reductions over ranges holding it (the
    /// provider says which) and the lookups that reached it last run.
    fn readersOf(p: *Program, s: u32, out: *std.ArrayList(u32)) Error!void {
        try out.appendSlice(p.gpa, p.readers.items[s].items);
        const r = p.slot_ref.get(s) orelse return;
        try p.refReaders(r, out);
    }

    fn refReaders(p: *Program, r: Ref, out: *std.ArrayList(u32)) Error!void {
        if (p.dyn_readers.get(r)) |l| try out.appendSlice(p.gpa, l.items);
        if (p.range_readers.count() == 0) return;
        const pv = p.provider orelse return;
        p.scratch.clearRetainingCapacity();
        try pv.covering(r, &p.scratch, p.gpa);
        for (p.scratch.items) |rr| if (p.range_readers.get(rr)) |l| try out.appendSlice(p.gpa, l.items);
    }

    /// A cell the provider holds changed (a value typed, a cell cleared):
    /// what reads it runs at the next `run`. A cell that is a parameter
    /// takes the value; one with a formula is refused (error.Reassigned).
    pub fn setRef(p: *Program, b: *const Builder, r: Ref, v: Value) Error!void {
        if (b.ref_params.get(r)) |q| {
            if (@backingInt(q) < p.param_slot.items.len) return p.putAt(@backingInt(q), try p.slotFrom(v, null));
        }
        try p.refReaders(r, &p.roots);
    }

    /// The provider's positions changed (rows or columns inserted, deleted
    /// or moved, cells moved): everything that depends on position (sums
    /// over ranges, lookups) runs at the next `run`.
    pub fn structural(p: *Program) Allocator.Error!void {
        try p.roots.appendSlice(p.gpa, p.positional.items);
    }

    /// Whether anything waits to run.
    pub fn pending(p: *const Program) bool {
        return p.roots.items.len > 0;
    }

    /// Runs what the changes since the last run reach: the instructions
    /// following from the roots through their readers, ordered by what
    /// they read (depth first: a reader finishes before what it reads, so
    /// the order reversed puts every instruction after its operands). A
    /// value out of its domain is an error value, not a failure; only a
    /// cycle (or no memory) fails a run.
    pub fn run(p: *Program) Error!void {
        var rounds: usize = 0;
        p.last_ran = 0;
        while (true) {
            try p.runOnce();
            // Lookups that reached another cell: ordered again by their
            // new edges (a cell they now read may have run after them).
            if (p.retargeted.items.len == 0 or rounds == 8) break;
            rounds += 1;
            try p.roots.appendSlice(p.gpa, p.retargeted.items);
            p.retargeted.clearRetainingCapacity();
        }
        p.retargeted.clearRetainingCapacity();
    }

    fn runOnce(p: *Program) Error!void {
        defer p.roots.clearRetainingCapacity();
        p.order.clearRetainingCapacity();
        p.walk.clearRetainingCapacity();
        p.epoch +%= 1;
        if (p.epoch == 0 or p.epoch > std.math.maxInt(u32) / 2 - 1) {
            @memset(p.mark.items, 0);
            p.epoch = 1;
        }
        const gray = 2 * p.epoch;
        const black = gray + 1;
        const mark = p.mark.items;
        for (p.roots.items) |root| {
            if (!p.live.items[root] or mark[root] == black) continue;
            if (mark[root] == gray) return error.Cycle;
            mark[root] = gray;
            p.nbrs.clearRetainingCapacity();
            try p.pushFrame(root);
            while (p.walk.items.len > 0) {
                const top = &p.walk.items[p.walk.items.len - 1];
                if (top.i < top.end) {
                    const r = p.nbrs.items[top.i];
                    top.i += 1;
                    if (!p.live.items[r]) continue;
                    if (mark[r] == gray) return error.Cycle;
                    if (mark[r] != black) {
                        mark[r] = gray;
                        try p.pushFrame(r);
                    }
                } else {
                    mark[top.k] = black;
                    try p.order.append(p.gpa, top.k);
                    p.nbrs.shrinkRetainingCapacity(top.start);
                    _ = p.walk.pop();
                }
            }
        }
        std.mem.reverse(u32, p.order.items);
        p.last_ran += p.order.items.len;
        try p.exec(p.order.items);
        // Formulas' new values for the provider's cells.
        if (p.provider) |pv| if (pv.vt.write) |write| for (p.order.items) |k| {
            const in = p.code.items[k];
            if (in.op != .copy) continue;
            if (p.slot_ref.get(in.dst)) |r| write(pv.ctx, r, p.read(in.dst));
        };
    }

    /// A walk frame for instruction `k`: its readers put on `nbrs`.
    fn pushFrame(p: *Program, k: u32) Error!void {
        const start: u32 = @intCast(p.nbrs.items.len);
        try p.readersOf(p.code.items[k].dst, &p.nbrs);
        try p.walk.append(p.gpa, .{ .k = k, .i = start, .start = start, .end = @intCast(p.nbrs.items.len) });
    }

    /// Runs every instruction in use.
    pub fn runAll(p: *Program) Error!void {
        p.roots.clearRetainingCapacity();
        for (p.live.items, 0..) |l, k| if (l) try p.roots.append(p.gpa, @intCast(k));
        return p.run();
    }

    /// The dispatch loop: one handler per operation (`inline else`), each
    /// ending in a jump straight to the next instruction's handler. A typed
    /// handler is arithmetic on the numbers (an error value read is passed
    /// on; other tags than it expects: it falls back to generic, rewriting
    /// itself); a generic one dispatches on the tags (`generic`), and
    /// quickens itself when its operands were plain.
    fn exec(p: *Program, list: []const u32) Error!void {
        if (list.len == 0) return;
        const s = p.slots.items;
        const code = p.code.items;
        var texts = p.texts.items;
        const args = p.args.items;
        var pc: usize = 0;
        var in = code[list[0]];
        dispatch: switch (in.op) {
            inline else => |op| {
                const k = comptime @backingInt(op);
                const at = list[pc];
                s[in.dst] = if (comptime k == op_copy)
                    s[in.x]
                else if (comptime k == op_select)
                    select(s[in.x], s[in.y], s[in.z])
                else if (comptime k == op_lookup) look: {
                    const v = try p.lookupRun(at, in);
                    texts = p.texts.items;
                    break :look v;
                } else if (comptime k >= op_reduce) red: {
                    const r = comptime @as(Reduce, @fromBackingInt(@intCast(k - op_reduce)));
                    if (in.z == 0) break :red reduceOp(r, s, args[in.x..][0..in.y]);
                    break :red try p.reduceRanged(r, in);
                } else if (comptime k < n_typed) typed: {
                    const kind = comptime kindOf(k);
                    const x = s[in.x];
                    const y = s[in.y];
                    if (x.tag == in.tx and (kind == .unary or y.tag == in.ty))
                        break :typed finish(compute(kind, x.n, y.n), in.t);
                    if (x.tag == .err) break :typed x;
                    if (kind == .binary and y.tag == .err) break :typed y;
                    // Other tags than it was made for: back to generic.
                    code[at].op = @fromBackingInt(@intCast(k + n_typed));
                    p.deopts += 1;
                    break :typed generic(kind, x, y, texts);
                } else gen: {
                    const kind = comptime kindOf(k);
                    const x = s[in.x];
                    const y = s[in.y];
                    const r = generic(kind, x, y, texts);
                    if (quickable(kind, x.tag, y.tag, r.tag)) {
                        code[at].op = @fromBackingInt(@intCast(k - n_typed));
                        code[at].t = r.tag;
                        code[at].tx = x.tag;
                        code[at].ty = y.tag;
                        p.quickened += 1;
                    }
                    break :gen r;
                };
                pc += 1;
                if (pc == list.len) return;
                in = code[list[pc]];
                continue :dispatch in.op;
            },
        }
    }

    /// A reference's value now as a slot: its parameter's, or the
    /// provider's (text kept in text `reuse`, if given, else not kept).
    fn refSlot(p: *Program, r: Ref, reuse: ?u32) Allocator.Error!Slot {
        // A parameter's text is already the program's.
        if (p.ref_slot.get(r)) |sl| return p.slots.items[sl];
        const pv = p.provider orelse return errSlot(.ref);
        const v = pv.read(r);
        if (v == .text and reuse == null) return .{ .tag = .text, .aux = std.math.maxInt(u32) };
        return p.slotFrom(v, reuse);
    }

    /// A reduction over its own operands and its ranges' cells now.
    fn reduceRanged(p: *Program, comptime r: Reduce, in: Inst) Error!Slot {
        if (r == .spill) return p.spillRun(in);
        var vals: std.ArrayList(Slot) = .empty;
        defer vals.deinit(p.gpa);
        var idx: std.ArrayList(u32) = .empty;
        defer idx.deinit(p.gpa);
        for (p.args.items[in.x..][0..in.y]) |sl| try vals.append(p.gpa, p.slots.items[sl]);
        const e = p.ranged.items[in.z - 1];
        const pv = p.provider orelse return errSlot(.ref);
        var cells: std.ArrayList(Ref) = .empty;
        defer cells.deinit(p.gpa);
        for (p.range_list.items[e.start..][0..e.plain]) |rr| {
            if (pv.extent(rr) == null) return errSlot(.ref);
            cells.clearRetainingCapacity();
            try pv.items(rr, &cells, p.gpa);
            for (cells.items) |c| try vals.append(p.gpa, try p.refSlot(c, null));
        }
        if (e.elen > 0) {
            // Element-wise items: their cells' text kept only while this
            // reduction runs.
            const texts_before = p.texts.items.len;
            defer {
                for (p.texts.items[texts_before..]) |t| p.gpa.free(t);
                p.texts.shrinkRetainingCapacity(texts_before);
            }
            var arena: std.heap.ArenaAllocator = .init(p.gpa);
            defer arena.deinit();
            for (p.elem_roots.items[e.estart..][0..e.elen]) |root| {
                const a = try p.elemEval(arena.allocator(), root);
                try vals.appendSlice(p.gpa, a.v);
            }
        }
        for (0..vals.items.len) |i| try idx.append(p.gpa, @intCast(i));
        return reduceOp(r, vals.items, idx.items);
    }

    /// An array by itself now: kept whole (`spills`), its first element
    /// returned.
    fn spillRun(p: *Program, in: Inst) Error!Slot {
        const e = p.ranged.items[in.z - 1];
        const got = try p.spills.getOrPut(p.gpa, in.dst);
        if (!got.found_existing) {
            // A text of its own for its first element.
            got.value_ptr.* = .{ .rows = 0, .cols = 0, .v = &.{}, .text = @intCast(p.texts.items.len) };
            try p.texts.append(p.gpa, try p.gpa.dupe(u8, ""));
        }
        const sp = got.value_ptr;
        const texts_before = p.texts.items.len;
        defer {
            for (p.texts.items[texts_before..]) |t| p.gpa.free(t);
            p.texts.shrinkRetainingCapacity(texts_before);
        }
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena.deinit();
        const arr = if (e.elen > 0)
            try p.elemEval(arena.allocator(), p.elem_roots.items[e.estart])
        else if (e.plain > 0)
            try p.leafArr(arena.allocator(), .{ .range = p.range_list.items[e.start] })
        else
            return errSlot(.value);
        const vals = try p.gpa.alloc(Value, arr.v.len);
        var made: usize = 0;
        errdefer {
            for (vals[0..made]) |v| if (v == .text) p.gpa.free(v.text);
            p.gpa.free(vals);
        }
        for (arr.v, vals) |sl, *v| {
            v.* = p.slotValue(sl);
            if (v.* == .text) v.* = .{ .text = try p.gpa.dupe(u8, v.text) };
            made += 1;
        }
        sp.free(p.gpa);
        sp.rows = arr.rows;
        sp.cols = arr.cols;
        sp.v = vals;
        if (vals.len == 0) return errSlot(.value);
        return p.slotFrom(vals[0], sp.text);
    }

    /// The array parameter `param`'s formula stands for, as last run
    /// (null: its formula is not an array by itself).
    pub fn spillOf(p: *const Program, param: Param) ?Spilled {
        const i = @backingInt(param.id);
        if (i >= p.copy.items.len) return null;
        const k = p.copy.items[i] orelse return null;
        return p.spills.get(p.code.items[k].x);
    }

    fn slotValue(p: *const Program, v: Slot) Value {
        return switch (v.tag) {
            .num => .{ .num = v.n },
            .len => .{ .len = v.n },
            .ang => .{ .ang = v.n },
            .bool => .{ .bool = v.n != 0 },
            .text => .{ .text = if (v.aux < p.texts.items.len) p.texts.items[v.aux] else "" },
            .err => .{ .err = @fromBackingInt(@intCast(v.aux)) },
        };
    }

    /// An element-wise node's array now (row by row).
    fn elemEval(p: *Program, a: Allocator, i: u32) Error!Arr {
        const e = p.elems.items[i];
        const n: usize = switch (e.k) {
            .unary => 1,
            .binary => 2,
            .select => 3,
        };
        var ins: [3]Arr = undefined;
        const leaves = [3]Leaf{ e.x, e.y, e.z };
        var rows: u32 = 1;
        var cols: u32 = 1;
        for (leaves[0..n], 0..) |l, j| {
            ins[j] = try p.leafArr(a, l);
            rows = @max(rows, ins[j].rows);
            cols = @max(cols, ins[j].cols);
        }
        const out = try a.alloc(Slot, @as(usize, rows) * cols);
        const texts = p.texts.items;
        for (0..rows) |r| for (0..cols) |c| {
            const x = ins[0].at(r, c);
            const y = if (n > 1) ins[1].at(r, c) else x;
            out[r * cols + c] = switch (e.k) {
                .unary => switch (@as(Unary, @fromBackingInt(@intCast(e.op)))) {
                    inline else => |o| generic(.{ .unary = o }, x, x, texts),
                },
                .binary => switch (@as(Binary, @fromBackingInt(@intCast(e.op)))) {
                    inline else => |o| generic(.{ .binary = o }, x, y, texts),
                },
                .select => select(x, y, ins[2].at(r, c)),
            };
        };
        return .{ .rows = rows, .cols = cols, .v = out };
    }

    /// A leaf of an element-wise tree as an array: a value (1 by 1), a
    /// range's cells now, or another element-wise node's array.
    fn leafArr(p: *Program, a: Allocator, l: Leaf) Error!Arr {
        switch (l) {
            .slot => |s| {
                const v = try a.alloc(Slot, 1);
                v[0] = p.slots.items[s];
                return .{ .rows = 1, .cols = 1, .v = v };
            },
            .elem => |i| return p.elemEval(a, i),
            .range => |rr| {
                const pv = p.provider orelse return Arr.one(a, errSlot(.ref));
                const ext = pv.extent(rr) orelse return Arr.one(a, errSlot(.ref));
                // Every position, blank cells too (read as the provider
                // reads them: 0 in a sheet).
                const v = try a.alloc(Slot, @as(usize, ext.rows) * ext.cols);
                for (0..ext.rows) |r| for (0..ext.cols) |cc| {
                    const slot = &v[r * ext.cols + cc];
                    const c = pv.step(ext.origin, @intCast(r), @intCast(cc)) orelse {
                        slot.* = errSlot(.ref);
                        continue;
                    };
                    slot.* = if (p.ref_slot.get(c)) |sl| p.slots.items[sl] else try p.slotFrom(pv.read(c), null);
                };
                return .{ .rows = ext.rows, .cols = ext.cols, .v = v };
            },
        }
    }

    /// A lookup: finds its cell by position or text now, reads it, and
    /// keeps the cell as its dynamic dependency edge (replacing last
    /// run's; another cell than last time: it runs again, ordered anew).
    fn lookupRun(p: *Program, k: u32, in: Inst) Error!Slot {
        const l = &p.lookups.items[in.z];
        const pv = p.provider orelse return errSlot(.ref);
        const a = p.slots.items[in.x];
        const c = p.slots.items[in.y];
        if (a.tag == .err) return a;
        if (l.n == 3 and c.tag == .err) return c;
        const target: ?Ref = switch (l.kind) {
            .offset => blk: {
                const base = l.base orelse break :blk null;
                const dr = wholeOf(a) orelse return errSlot(.value);
                const dc = wholeOf(c) orelse return errSlot(.value);
                break :blk pv.step(base, dr, dc);
            },
            .index => blk: {
                const base = l.base orelse break :blk null;
                const ext = pv.extent(base) orelse break :blk null;
                var row = wholeOf(a) orelse return errSlot(.value);
                var col: i64 = 1;
                if (l.n == 3) {
                    col = wholeOf(c) orelse return errSlot(.value);
                } else if (ext.rows == 1 and ext.cols > 1) {
                    col = row;
                    row = 1;
                }
                if (row < 1 or col < 1 or row > ext.rows or col > ext.cols) break :blk null;
                break :blk pv.step(ext.origin, row - 1, col - 1);
            },
            .indirect => blk: {
                if (a.tag != .text) return errSlot(.ref);
                const t = std.mem.trim(u8, p.texts.items[a.aux], " ");
                const f = pv.resolve(t) orelse break :blk null;
                if (f.len != t.len or pv.isRange(f.ref)) break :blk null;
                break :blk f.ref;
            },
        };
        if (l.last != target) {
            if (l.last) |old| p.dropReader(&p.dyn_readers, old, k, false);
            if (target) |t| try p.addReader(&p.dyn_readers, t, k, false);
            const had = l.last != null;
            l.last = target;
            if (had or target != null) try p.retargeted.append(p.gpa, k);
        }
        const t = target orelse return errSlot(.ref);
        if (l.text == null) {
            // A text index of its own, reused each run.
            try p.texts.append(p.gpa, try p.gpa.dupe(u8, ""));
            l.text = @intCast(p.texts.items.len - 1);
        }
        return p.refSlot(t, l.text);
    }

    /// A parameter's value (null: none yet).
    pub fn of(p: *const Program, param: Param) ?Value {
        const i = @backingInt(param.id);
        if (i >= p.param_slot.items.len) return null;
        return p.read(p.param_slot.items[i] orelse return null);
    }

    /// An expression's value (null: not lowered yet).
    pub fn get(p: *const Program, e: Expr) ?Value {
        const i = @backingInt(e.id);
        return if (i < p.node_slot.items.len) p.read(p.node_slot.items[i]) else null;
    }

    /// The number a parameter or an expression holds now (null: none, or
    /// not a number: text, a boolean, an error value).
    pub fn num(p: *const Program, x: anytype) ?f64 {
        const v = switch (@TypeOf(x)) {
            Param => p.of(x),
            Expr => p.get(x),
            else => @compileError("a parameter or an expression"),
        } orelse return null;
        return v.number();
    }

    fn read(p: *const Program, s: u32) Value {
        const v = p.slots.items[s];
        return switch (v.tag) {
            .num => .{ .num = v.n },
            .len => .{ .len = v.n },
            .ang => .{ .ang = v.n },
            .bool => .{ .bool = v.n != 0 },
            .text => .{ .text = p.texts.items[v.aux] },
            .err => .{ .err = @fromBackingInt(@intCast(v.aux)) },
        };
    }
};

/// A number that is whole (a lookup's step), else null.
fn wholeOf(v: Slot) ?i64 {
    if (!plain(v.tag) or v.n != @trunc(v.n) or @abs(v.n) > 1e15) return null;
    return @intFromFloat(v.n);
}

fn errSlot(e: ErrorValue) Slot {
    return .{ .tag = .err, .aux = @backingInt(e) };
}

fn finish(r: Fault!f64, t: Tag) Slot {
    const x = r catch |e| return errSlot(switch (e) {
        error.DivZero => .div0,
        error.Num => .num,
    });
    if (!std.math.isFinite(x)) return errSlot(.num);
    return .{ .n = x, .tag = t };
}

/// Whether a generic op that just gave `r` from operands tagged `x`, `y`
/// can become the typed op for those tags: plain operands, a value (not an
/// error) as result, and for a comparison or logic both of one kind.
fn quickable(comptime k: OpKind, x: Tag, y: Tag, r: Tag) bool {
    if (r == .err or !plain(x)) return false;
    if (k == .unary) return true;
    if (!plain(y)) return false;
    return classOf(k) == .arith or x == y;
}

/// The truth of a value (null: text, not a truth).
fn truth(v: Slot) ?bool {
    return switch (v.tag) {
        .num, .len, .ang, .bool => v.n != 0,
        else => null,
    };
}

/// A generic operation: error values passed on; arithmetic coerces text
/// and booleans to numbers (text that is not one: `#VALUE!`) and takes the
/// result's type by the lenient rules on the values' own tags (no rule:
/// `#VALUE!`); comparisons compare text with text, numbers with numbers of
/// a unit, other kinds as unequal; logic takes numbers as truths.
fn generic(comptime k: OpKind, x: Slot, y_in: Slot, texts: []const []const u8) Slot {
    const y = if (k == .unary) x else y_in;
    if (x.tag == .err) return x;
    if (y.tag == .err) return y;
    switch (comptime classOf(k)) {
        .logic => {
            const a = truth(x) orelse return errSlot(.value);
            const b = truth(y) orelse return errSlot(.value);
            return finish(compute(k, @floatFromInt(@intFromBool(a)), @floatFromInt(@intFromBool(b))), .bool);
        },
        .compare => {
            const o = k.binary;
            const ord: std.math.Order = blk: {
                if (x.tag == .text and y.tag == .text) break :blk std.ascii.orderIgnoreCase(texts[x.aux], texts[y.aux]);
                const same = x.tag == y.tag or (x.tag == .num and plain(y.tag) and y.tag != .bool) or (y.tag == .num and plain(x.tag) and x.tag != .bool);
                if (!same) return switch (o) {
                    .eq => .{ .n = 0, .tag = .bool },
                    .ne => .{ .n = 1, .tag = .bool },
                    else => errSlot(.value),
                };
                break :blk std.math.order(x.n, y.n);
            };
            const r = switch (o) {
                .eq => ord == .eq,
                .ne => ord != .eq,
                .lt => ord == .lt,
                .le => ord != .gt,
                .gt => ord == .gt,
                .ge => ord != .lt,
                else => unreachable,
            };
            return .{ .n = @floatFromInt(@intFromBool(r)), .tag = .bool };
        },
        .arith => {
            const a = coerce(x, texts) orelse return errSlot(.value);
            const b = coerce(y, texts) orelse return errSlot(.value);
            const t = rule(k, @fromBackingInt(@intCast(@backingInt(a.tag))), @fromBackingInt(@intCast(@backingInt(b.tag))), true);
            if (t == .invalid) return errSlot(.value);
            return finish(compute(k, a.n, b.n), tagOf(t));
        },
    }
}

fn coerce(v: Slot, texts: []const []const u8) ?Slot {
    return switch (v.tag) {
        .num, .len, .ang, .err => v,
        .bool => .{ .n = v.n, .tag = .num },
        .text => .{ .n = std.fmt.parseFloat(f64, std.mem.trim(u8, texts[v.aux], " \t")) catch return null, .tag = .num },
    };
}

fn select(c: Slot, a: Slot, b: Slot) Slot {
    if (c.tag == .err) return c;
    const t = truth(c) orelse return errSlot(.value);
    return if (t) a else b;
}

/// A reduction: numbers, lengths or angles (one unit; a plain number goes
/// with any), text and booleans skipped, the first error value passed on.
fn reduceOp(comptime r: Reduce, s: []const Slot, items: []const u32) Slot {
    var acc: f64 = switch (r) {
        .product => 1,
        .min => std.math.inf(f64),
        .max => -std.math.inf(f64),
        else => 0,
    };
    var unit: ?Tag = null;
    var n: usize = 0;
    for (items) |i| {
        const v = s[i];
        switch (v.tag) {
            .err => return v,
            .text, .bool => continue,
            else => {},
        }
        if (v.tag != .num) {
            if (unit) |u| {
                if (u != v.tag) return errSlot(.value);
            } else unit = v.tag;
        }
        n += 1;
        switch (r) {
            .sum, .average => acc += v.n,
            .product => acc *= v.n,
            .min => acc = @min(acc, v.n),
            .max => acc = @max(acc, v.n),
            .count, .spill => {},
        }
    }
    const tag = unit orelse .num;
    return switch (r) {
        .count => .{ .n = @floatFromInt(n), .tag = .num },
        .product => if (unit != null) errSlot(.value) else if (n == 0) .{ .n = 0, .tag = .num } else finish(acc, .num),
        .average => if (n == 0) errSlot(.div0) else finish(acc / @as(f64, @floatFromInt(n)), tag),
        .min, .max => if (n == 0) .{ .n = 0, .tag = tag } else finish(acc, tag),
        .sum => finish(acc, tag),
        .spill => if (items.len > 0) s[items[0]] else errSlot(.value),
    };
}

const Fault = error{ DivZero, Num };

inline fn compute(comptime k: OpKind, x: f64, y: f64) Fault!f64 {
    return switch (k) {
        .unary => |u| unary(u, x),
        .binary => |o| binary(o, x, y),
    };
}

const rad_per_deg = std.math.pi / 180.0;

fn b2f(b: bool) f64 {
    return if (b) 1 else 0;
}

pub fn unary(op: Unary, x: f64) Fault!f64 {
    return switch (op) {
        .neg => -x,
        .sqrt => if (x < 0) error.Num else @sqrt(x),
        .abs => @abs(x),
        .sin => @sin(x * rad_per_deg),
        .cos => @cos(x * rad_per_deg),
        .tan => @tan(x * rad_per_deg),
        .asin => if (@abs(x) > 1) error.Num else std.math.asin(x) / rad_per_deg,
        .acos => if (@abs(x) > 1) error.Num else std.math.acos(x) / rad_per_deg,
        .atan => std.math.atan(x) / rad_per_deg,
        .exp => @exp(x),
        .ln => if (x <= 0) error.Num else @log(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .round => @round(x),
        .not => b2f(x == 0),
    };
}

pub fn binary(op: Binary, x: f64, y: f64) Fault!f64 {
    return switch (op) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => if (y == 0) error.DivZero else x / y,
        .pow => std.math.pow(f64, x, y),
        .min => @min(x, y),
        .max => @max(x, y),
        .atan2 => std.math.atan2(x, y) / rad_per_deg,
        .mod => if (y == 0) error.DivZero else @mod(x, y),
        .eq => b2f(x == y),
        .ne => b2f(x != y),
        .lt => b2f(x < y),
        .le => b2f(x <= y),
        .gt => b2f(x > y),
        .ge => b2f(x >= y),
        .@"and" => b2f(x != 0 and y != 0),
        .@"or" => b2f(x != 0 or y != 0),
    };
}

test "zliveval: parameters, assignments in any order, inputs" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const w = b.param("w");
    const h = b.param("h");
    const d = b.param("d");
    // Recorded before what it reads is assigned: evaluation orders them.
    d.assign(b.sqrt(b.add(b.mul(w.value(), w.value()), b.mul(h.value(), h.value()))));
    h.assign(b.div(w.value(), 2));
    try std.testing.expect(b.isInput(w));
    try std.testing.expect(!b.isInput(h));
    var v = try b.evaluate(ga, &.{.{ w, 60 }});
    defer v.deinit();
    try std.testing.expectEqual(@as(f64, 30), v.num(h).?);
    try std.testing.expectApproxEqAbs(@sqrt(60.0 * 60.0 + 30.0 * 30.0), v.num(d).?, 1e-12);
    // The same name is the same parameter.
    try std.testing.expectEqual(w.id, b.param("w").id);
    // Degrees.
    const a = b.param("a");
    a.assign(b.atan2(h.value(), w.value()));
    var v2 = try b.evaluate(ga, &.{.{ w, 1 }});
    defer v2.deinit();
    try std.testing.expectApproxEqAbs(std.math.atan2(@as(f64, 0.5), 1) / rad_per_deg, v2.num(a).?, 1e-12);
}

test "zliveval: what evaluation refuses, and error values" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const x = b.param("x");
    const y = b.param("y");
    x.assign(b.add(y.value(), 1));
    // An input never given.
    try std.testing.expectError(error.Unassigned, b.evaluate(ga, &.{}));
    // A cycle, refused where it is assigned.
    y.assign(b.mul(x.value(), 2));
    try std.testing.expectEqual(error.Cycle, b.failure().?);
    // Out of its domain: an error value, passed on, not a failure.
    var c: Builder = .init(ga);
    defer c.deinit();
    const r = c.param("r");
    const s = c.param("s");
    const t = c.param("t");
    s.assign(c.sqrt(r.value()));
    t.assign(c.add(s.value(), 1));
    var v = try c.evaluate(ga, &.{.{ r, -4 }});
    defer v.deinit();
    try std.testing.expectEqual(Value{ .err = .num }, v.of(t).?);
    try v.set(r, 16);
    try v.run();
    try std.testing.expectEqual(@as(f64, 5), v.num(t).?);
    // Assigned twice: kept, and returned by evaluate.
    s.assign(1);
    try std.testing.expectEqual(error.Reassigned, c.failure().?);
}

test "zliveval: a change recomputes only what depends on it" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    b.policy = .strict;
    const w = b.length("w");
    const a = b.angle("a");
    const h = b.length("h");
    const x = b.length("x");
    const y = b.length("y");
    h.assign(b.div(w.value(), 2)); // div, copy: on w
    x.assign(b.mul(h.value(), b.cos(a.value()))); // cos, mul, copy
    y.assign(b.mul(h.value(), b.sin(a.value()))); // sin, mul, copy
    const area = b.mul(w.value(), b.div(h.value(), b.len(1))); // div, mul: on w
    try std.testing.expect(b.failure() == null);
    try std.testing.expectEqual(Type.len, b.typeOf(area));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(w, 60);
    try p.set(a, 0);
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 10), p.code.items.len);
    // Every operand's type was known: typed opcodes only.
    for (p.code.items) |in| try std.testing.expect(isTyped(in.op) or in.op == .copy);
    try std.testing.expectEqual(Value{ .len = 30 }, p.of(x).?);
    try std.testing.expectEqual(@as(f64, 1800), p.num(area).?);
    // a changed: cos, sin, both muls and copies.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 6), p.last_ran);
    try std.testing.expectApproxEqAbs(@as(f64, 30), p.num(y).?, 1e-12);
    // Set to what it is: nothing runs.
    try p.set(a, 90);
    try p.run();
    try std.testing.expectEqual(@as(usize, 0), p.last_ran);
    // w changed: all but the cosine and sine of a.
    try p.set(w, 100);
    try p.run();
    try std.testing.expectEqual(@as(usize, 8), p.last_ran);
    try std.testing.expectEqual(@as(f64, 5000), p.num(area).?);
    try std.testing.expectError(error.Reassigned, p.set(h, 1));
}

test "zliveval: formulas and parameters added and edited at run time" {
    const ga = std.testing.allocator;
    var b: Builder = .init(ga);
    defer b.deinit();
    const w = b.param("w");
    const h = b.param("h");
    h.assign(b.div(w.value(), 2));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(w, 60);
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(f64, 30), p.num(h).?);
    // A new parameter and a formula over it, entered while running: only
    // the new instructions run.
    const d = b.param("d");
    try d.reassign(b.mul(h.value(), 3));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 2), p.last_ran);
    try std.testing.expectEqual(@as(f64, 90), p.num(d).?);
    // h's formula edited: h and what reads it, d, run again.
    try h.reassign(b.sub(w.value(), 10));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 50), p.num(h).?);
    try std.testing.expectEqual(@as(f64, 150), p.num(d).?);
    // Changing w runs the new formula, h, d: the old w / 2 was cleared.
    try p.set(w, 20);
    try p.run();
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);
    try std.testing.expectEqual(@as(f64, 30), p.num(d).?);
    // A formula reading itself is refused, nothing changed.
    try std.testing.expectError(error.Cycle, h.reassign(b.add(d.value(), 1)));
    try std.testing.expect(b.err == null);
    // h becomes an input, keeping its value; then given a new one.
    try h.unassign();
    try p.lower(&b);
    try std.testing.expectEqual(@as(f64, 10), p.num(h).?);
    try p.set(h, 7);
    try p.run();
    // d's mul and copy only: the refused formula's d + 1 was cleared.
    try std.testing.expectEqual(@as(usize, 2), p.last_ran);
    try std.testing.expectEqual(@as(f64, 21), p.num(d).?);
}

test "zliveval: types, structural mismatches and generic dispatch" {
    const ga = std.testing.allocator;
    // Strict (geometry): a length plus an angle is refused where it is
    // assigned, nothing changed; so is an untyped parameter.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const w = g.length("w");
    const a = g.angle("a");
    const l = g.length("l");
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.add(w.value(), a.value())));
    try std.testing.expectError(error.TypeMismatch, l.reassign(g.add(w.value(), a.value())));
    try std.testing.expectError(error.TypeMismatch, l.reassign(a.value()));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.param("free").value()));
    try std.testing.expectEqual(Type.ang, g.typeOf(g.atan2(w.value(), l.value())));
    try std.testing.expectEqual(Type.num, g.typeOf(g.div(w.value(), l.value())));
    try l.reassign(g.mul(w.value(), g.cos(a.value())));
    try std.testing.expect(g.failure() == null);

    // Lenient (sheets): untyped cells, generic opcodes, coercions, error
    // values carried on.
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    const c1 = s.param("C1");
    b1.assign(s.mul(a1.value(), 2));
    c1.assign(s.div(10, b1.value()));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.setValue(a1, .{ .text = " 3" });
    try p.lower(&s);
    for (p.code.items) |in| try std.testing.expect(!isTyped(in.op));
    try p.run();
    try std.testing.expectEqual(@as(f64, 6), p.num(b1).?);
    try p.setValue(a1, .{ .bool = true });
    try p.run();
    try std.testing.expectEqual(@as(f64, 5), p.num(c1).?);
    try p.setValue(a1, .{ .text = "three" });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .value }, p.of(c1).?);
    try p.setValue(a1, .{ .num = 0 });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .div0 }, p.of(c1).?);
    try std.testing.expectEqualStrings("#DIV/0!", p.of(c1).?.err.label());
    try p.set(a1, 2.5);
    try p.run();
    try std.testing.expectEqual(@as(f64, 2), p.num(c1).?);
    // A length meets an angle at run time: #VALUE!, not a failure.
    try p.setValue(a1, .{ .ang = 30 });
    const d1 = s.param("D1");
    try d1.reassign(s.add(a1.value(), s.len(1)));
    try p.lower(&s);
    try p.run();
    try std.testing.expectEqual(Value{ .err = .value }, p.of(d1).?);
    // A typed cell refuses a value of another type.
    const e1 = s.length("E1");
    try std.testing.expectError(error.TypeMismatch, p.setValue(e1, .{ .text = "x" }));
}

test "zliveval: comparisons, logic and IF" {
    const ga = std.testing.allocator;
    // Strict: a length compared with a length, the smaller chosen; typed.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const w = g.length("w");
    const c = g.length("c");
    c.assign(g.cond(g.lt(w.value(), g.len(50)), w.value(), g.len(50)));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.lt(w.value(), g.deg(5))));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.cond(g.boolean(true), w.value(), g.deg(5))));
    var p = try g.evaluate(ga, &.{.{ w, 30 }});
    defer p.deinit();
    try std.testing.expectEqual(Value{ .len = 30 }, p.of(c).?);
    try p.set(w, 80);
    try p.run();
    try std.testing.expectEqual(Value{ .len = 50 }, p.of(c).?);

    // Lenient: IF with text, text compared, logic.
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    const c1 = s.param("C1");
    const d1 = s.param("D1");
    b1.assign(s.cond(s.gt(a1.value(), 3), s.text("big"), s.text("small")));
    c1.assign(s.and_(s.ge(a1.value(), 1), s.not(s.eq(a1.value(), 2))));
    d1.assign(s.eq(s.text("Yes"), s.text("yes")));
    var q: Program = .init(ga);
    defer q.deinit();
    try q.set(a1, 5);
    try q.lower(&s);
    try q.run();
    try std.testing.expectEqualStrings("big", q.of(b1).?.text);
    try std.testing.expectEqual(Value{ .bool = true }, q.of(c1).?);
    try std.testing.expectEqual(Value{ .bool = true }, q.of(d1).?);
    try q.set(a1, 2);
    try q.run();
    try std.testing.expectEqualStrings("small", q.of(b1).?.text);
    try std.testing.expectEqual(Value{ .bool = false }, q.of(c1).?);
    // Text against a number: unequal; ordered: #VALUE!.
    try q.setValue(a1, .{ .text = "x" });
    try q.run();
    try std.testing.expectEqual(Value{ .err = .value }, q.of(b1).?);
    try std.testing.expectEqual(Value{ .bool = false }, q.get(s.eq(a1.value(), 1)) orelse Value{ .bool = false });
}

test "zliveval: ranges" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    var cells: [4]Param = undefined;
    var vals: [4]Expr = undefined;
    for (&cells, &vals, 0..) |*c, *v, i| {
        var name: [2]u8 = .{ 'A', '1' + @as(u8, @intCast(i)) };
        c.* = s.param(&name);
        v.* = c.value();
    }
    const total = s.param("B1");
    const avg = s.param("B2");
    const n = s.param("B3");
    total.assign(s.sum(&vals));
    avg.assign(s.average(&vals));
    n.assign(s.count(&vals));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(cells[0], 1);
    try p.set(cells[1], 2);
    try p.setValue(cells[2], .{ .text = "note" });
    try p.setValue(cells[3], .{ .bool = true });
    try p.lower(&s);
    try p.run();
    // Text and booleans in a range are skipped.
    try std.testing.expectEqual(@as(f64, 3), p.num(total).?);
    try std.testing.expectEqual(@as(f64, 1.5), p.num(avg).?);
    try std.testing.expectEqual(@as(f64, 2), p.num(n).?);
    // One cell changed: the three reductions only (and their copies).
    try p.set(cells[3], 4);
    try p.run();
    try std.testing.expectEqual(@as(usize, 6), p.last_ran);
    try std.testing.expectEqual(@as(f64, 7), p.num(total).?);
    // An error value in the range is passed on.
    try p.setValue(cells[2], .{ .err = .div0 });
    try p.run();
    try std.testing.expectEqual(Value{ .err = .div0 }, p.of(total).?);

    // Strict: lengths sum to a length; a length and an angle do not.
    var g: Builder = .init(ga);
    defer g.deinit();
    g.policy = .strict;
    const a = g.length("a");
    const b = g.length("b");
    try std.testing.expectEqual(Type.len, g.typeOf(g.sum(&.{ a.value(), b.value(), g.len(1) })));
    try std.testing.expectEqual(Type.invalid, g.typeOf(g.sum(&.{ a.value(), g.deg(1) })));
}

test "zliveval: quickening, and falling back" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    const a1 = s.param("A1");
    const b1 = s.param("B1");
    b1.assign(s.mul(a1.value(), 2));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(a1, 3);
    try p.lower(&s);
    const k = p.node_inst.items[@backingInt(s.assignmentOf(b1.id).?)].?;
    try std.testing.expect(isGeneric(p.code.items[k].op));
    try p.run();
    // Its operands were numbers: it rewrote itself into the typed op.
    try std.testing.expect(isTyped(p.code.items[k].op));
    try std.testing.expectEqual(@as(usize, 1), p.quickened);
    try p.set(a1, 4);
    try p.run();
    try std.testing.expectEqual(@as(f64, 8), p.num(b1).?);
    // The cell becomes text: back to generic, coerced.
    try p.setValue(a1, .{ .text = "5" });
    try p.run();
    try std.testing.expect(isGeneric(p.code.items[k].op));
    try std.testing.expectEqual(@as(usize, 1), p.deopts);
    try std.testing.expectEqual(@as(f64, 10), p.num(b1).?);
}

test "zliveval: stale instructions cleared, revived, compacted" {
    const ga = std.testing.allocator;
    var s: Builder = .init(ga);
    defer s.deinit();
    const a = s.param("a");
    const b = s.param("b");
    const first = s.add(s.mul(a.value(), 2), 1);
    b.assign(first);
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(a, 1);
    try p.lower(&s);
    try p.run();
    const start = p.size();
    // A formula edited many times: the code stays the size of one.
    for (0..40) |i| {
        try b.reassign(s.add(s.mul(a.value(), 3), @as(f64, @floatFromInt(i))));
        try p.lower(&s);
        try p.run();
    }
    try std.testing.expectEqual(start, p.size());
    try std.testing.expect(p.code.items.len < 40);
    try std.testing.expectEqual(@as(f64, 42), p.num(b).?);
    try p.set(a, 2);
    try p.run();
    try std.testing.expectEqual(@as(usize, 3), p.last_ran);
    try std.testing.expectEqual(@as(f64, 45), p.num(b).?);
    // The first formula used again: lowered again.
    try b.reassign(first);
    try p.lower(&s);
    try p.run();
    try std.testing.expectEqual(@as(f64, 5), p.num(b).?);
    try p.set(a, 10);
    try p.run();
    try std.testing.expectEqual(@as(f64, 21), p.num(b).?);
    // A kept expression is not cleared with the formula that used it.
    const shared = s.mul(a.value(), 7);
    try b.reassign(s.add(shared, 0));
    try p.lower(&s);
    try p.keep(shared);
    try b.reassign(a.value());
    try p.lower(&s);
    try p.set(a, 1);
    try p.run();
    try std.testing.expectEqual(@as(f64, 7), p.num(shared).?);
}

test "zliveval: references through a provider" {
    const ga = std.testing.allocator;
    var g = try test_grid.Grid.init(ga, 10, 4);
    defer g.deinit();
    for (0..5) |i| _ = try g.set(i, 0, @floatFromInt(i + 1));
    var b: Builder = .init(ga);
    defer b.deinit();
    b.provider = g.provider();
    const Ctx = struct {
        fn find(_: *anyopaque, _: *Builder, _: []const u8) text.Error!?Expr {
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: text.Names = .{ .ctx = &dummy, .find = Ctx.find };
    const formulas = [_][]const u8{ "=SUM(A1:A5)", "=A3*2", "=INDEX(A1:A5, 4)", "=OFFSET(A1, 2, 0)", "=INDIRECT(\"A2\")" };
    var cells: [formulas.len]Param = undefined;
    for (formulas, 0..) |f, i| {
        cells[i] = b.ref(g.cell(i, 2));
        try cells[i].reassign(try text.parse(&b, f, names, null));
    }
    var p: Program = .init(ga);
    defer p.deinit();
    try p.lower(&b);
    try p.runAll();
    const want = [_]f64{ 15, 6, 4, 3, 2 };
    for (cells, want) |c, w| try std.testing.expectEqual(w, p.num(c).?);
    // Formulas' values written back to the provider.
    try std.testing.expectEqual(@as(f64, 15), g.written.get(g.cell(0, 2)).?);

    // A2 changes: it is no parameter; the sum (its range holds A2) and
    // INDIRECT (it reached A2 last run) run, nothing else.
    const a2 = try g.set(1, 0, 20);
    try p.setRef(&b, a2, .{ .num = 20 });
    try p.run();
    try std.testing.expectEqual(@as(f64, 33), p.num(cells[0]).?);
    try std.testing.expectEqual(@as(f64, 20), p.num(cells[4]).?);
    try std.testing.expectEqual(@as(usize, 4), p.last_ran);

    // Printed with current addresses.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    try text.print(&b, .{ .id = b.assignmentOf(cells[1].id).? }, &out, ga);
    try std.testing.expectEqualStrings("A3*2", out.items);

    // A row inserted above A2: references follow their cells, the range
    // grows, positional functions run again.
    try g.insertRow(1);
    try p.structural();
    try p.run();
    out.clearRetainingCapacity();
    try text.print(&b, .{ .id = b.assignmentOf(cells[1].id).? }, &out, ga);
    try std.testing.expectEqualStrings("A4*2", out.items);
    out.clearRetainingCapacity();
    try text.print(&b, .{ .id = b.assignmentOf(cells[0].id).? }, &out, ga);
    try std.testing.expectEqualStrings("SUM(A1:A6)", out.items);
    try std.testing.expectEqual(@as(f64, 33), p.num(cells[0]).?);
    try std.testing.expectEqual(@as(f64, 6), p.num(cells[1]).?);
    // INDEX(A1:A6, 4): the old A3 (3); OFFSET(A1, 2, 0): the old A2 (20);
    // INDIRECT("A2"): the new, empty row.
    try std.testing.expectEqual(@as(f64, 3), p.num(cells[2]).?);
    try std.testing.expectEqual(@as(f64, 20), p.num(cells[3]).?);
    try std.testing.expectEqual(@as(f64, 0), p.num(cells[4]).?);

    // The row holding A3 deleted: the reference shows #REF!.
    const a3 = g.cell(3, 0);
    g.deleteRow(3);
    try p.setRef(&b, a3, .{ .err = .ref });
    try p.structural();
    try p.run();
    try std.testing.expectEqual(Value{ .err = .ref }, p.of(cells[1]).?);
    out.clearRetainingCapacity();
    try text.print(&b, .{ .id = b.assignmentOf(cells[1].id).? }, &out, ga);
    try std.testing.expectEqualStrings("#REF!*2", out.items);

    // A4 (the old A3's row is gone; A4 holds 4) moved to D9: the formula
    // reading it follows, printed with its new address.
    const a4 = g.cell(3, 0);
    const c7 = b.ref(g.cell(6, 2));
    try c7.reassign(try text.parse(&b, "=A4+1", names, null));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(f64, 5), p.num(c7).?);
    const d9 = g.cell(8, 3);
    try g.values.put(ga, d9, g.values.get(a4).?);
    _ = g.values.remove(a4);
    try b.retarget(a4, d9);
    try p.lower(&b);
    try p.setRef(&b, d9, .{ .num = 40 });
    try p.run();
    try std.testing.expectEqual(@as(f64, 41), p.num(c7).?);
    out.clearRetainingCapacity();
    try text.print(&b, .{ .id = b.assignmentOf(c7.id).? }, &out, ga);
    try std.testing.expectEqualStrings("D9+1", out.items);

    // A range holding its own formula's cell: a cycle, refused.
    const c6 = b.ref(g.cell(5, 2));
    try std.testing.expectError(error.Cycle, c6.reassign(try text.parse(&b, "=SUM(C1:C6)", names, null)));
}

test "zliveval: array formulas element by element" {
    const ga = std.testing.allocator;
    var g = try test_grid.Grid.init(ga, 10, 6);
    defer g.deinit();
    // A1:A3 = 1, 2, 3; B1:B3 = 10, 20, 30; B4 = 5.
    for (0..3) |i| {
        _ = try g.set(i, 0, @floatFromInt(i + 1));
        _ = try g.set(i, 1, @floatFromInt(10 * (i + 1)));
    }
    _ = try g.set(3, 1, 5);
    var b: Builder = .init(ga);
    defer b.deinit();
    b.provider = g.provider();
    const Ctx = struct {
        fn find(_: *anyopaque, _: *Builder, _: []const u8) text.Error!?Expr {
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: text.Names = .{ .ctx = &dummy, .find = Ctx.find };
    const formulas = [_][]const u8{
        "=SUM(A1:A3*B1:B3)",
        "=SUMPRODUCT(A1:A3, B1:B3)",
        "=SUM(A1:A3*2+1)",
        "=SUM(IF(A1:A3>1, B1:B3, 0))",
        "=MAX(B1:B3-A1:A3)",
        "=SUM(A1:A3*B1:B2)",
        "=AVERAGE(A1:A3*$B$4)",
        "=A1:A3*2",
        // Two arguments, one a range: one number, as with any more.
        "=MAX(2, B1:B3)",
        "=MIN(A1:A3, 5)",
    };
    var cells: [formulas.len]Param = undefined;
    for (formulas, 0..) |f, i| {
        cells[i] = b.ref(g.cell(i, 4));
        try cells[i].reassign(try text.parse(&b, f, names, null));
    }
    var p: Program = .init(ga);
    defer p.deinit();
    try p.lower(&b);
    try p.runAll();
    const want = [_]f64{ 140, 140, 15, 50, 27 };
    for (cells[0..want.len], want) |c, w| try std.testing.expectEqual(w, p.num(c).?);
    // B1:B2 is shorter: its third element is #N/A, and the sum passes it on.
    try std.testing.expectEqual(Value{ .err = .na }, p.of(cells[5]).?);
    try std.testing.expectEqual(@as(f64, 10), p.num(cells[6]).?);
    // An array by itself (no spilling yet).
    try std.testing.expectEqual(Value{ .err = .value }, p.of(cells[7]).?);
    try std.testing.expect(p.spillOf(cells[7]) == null);
    try std.testing.expectEqual(@as(f64, 30), p.num(cells[8]).?);
    try std.testing.expectEqual(@as(f64, 1), p.num(cells[9]).?);

    // A2 changes: the array formulas reading it run again.
    const a2 = try g.set(1, 0, 4);
    try p.setRef(&b, a2, .{ .num = 4 });
    try p.run();
    try std.testing.expectEqual(@as(f64, 180), p.num(cells[0]).?);
    // B4 (a single cell the array reads) changes.
    const b4 = try g.set(3, 1, 1);
    try p.setRef(&b, b4, .{ .num = 1 });
    try p.run();
    try std.testing.expectEqual(@as(f64, (1.0 + 4.0 + 3.0) / 3.0), p.num(cells[6]).?);

    // Printed back as written; saved and loaded.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    try text.print(&b, .{ .id = b.assignmentOf(cells[3].id).? }, &out, ga);
    try std.testing.expectEqualStrings("SUM(IF(A1:A3>1, B1:B3, 0))", out.items);
    out.clearRetainingCapacity();
    try b.saveExpr(ga, .{ .id = b.assignmentOf(cells[0].id).? }, &out);
    var b2: Builder = .init(ga);
    defer b2.deinit();
    b2.provider = g.provider();
    const e = try b2.loadExpr(out.items);
    const c = b2.ref(g.cell(5, 5));
    try c.reassign(e);
    var p2: Program = .init(ga);
    defer p2.deinit();
    try p2.lower(&b2);
    try p2.runAll();
    try std.testing.expectEqual(@as(f64, 1 * 10 + 4 * 20 + 3 * 30), p2.num(c).?);
    try std.testing.expect(Builder.savedHasElem(out.items));
    out.clearRetainingCapacity();
    try b.saveExpr(ga, .{ .id = b.assignmentOf(cells[1].id).? }, &out);
    try std.testing.expect(Builder.savedHasElem(out.items));
    out.clearRetainingCapacity();
    var b3: Builder = .init(ga);
    defer b3.deinit();
    b3.provider = g.provider();
    try b3.saveExpr(ga, try text.parse(&b3, "=SUM(A1:A3)*2", names, null), &out);
    try std.testing.expect(!Builder.savedHasElem(out.items));
}

test "zliveval: an array by itself spills" {
    const ga = std.testing.allocator;
    var g = try test_grid.Grid.init(ga, 10, 6);
    defer g.deinit();
    for (0..3) |i| _ = try g.set(i, 0, @floatFromInt(i + 1));
    var b: Builder = .init(ga);
    defer b.deinit();
    b.provider = g.provider();
    const Ctx = struct {
        fn find(_: *anyopaque, _: *Builder, _: []const u8) text.Error!?Expr {
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: text.Names = .{ .ctx = &dummy, .find = Ctx.find };
    const twice = b.ref(g.cell(0, 3));
    try twice.reassign(b.spilled(try text.parse(&b, "=A1:A3*2", names, null)));
    const copy = b.ref(g.cell(0, 4));
    try copy.reassign(b.spilled(try text.parse(&b, "=A1:A3", names, null)));
    const one = b.ref(g.cell(0, 5));
    try one.reassign(b.spilled(try text.parse(&b, "=A1*2", names, null)));
    var p: Program = .init(ga);
    defer p.deinit();
    try p.lower(&b);
    try p.runAll();
    try std.testing.expectEqual(@as(f64, 2), p.num(twice).?);
    const sp = p.spillOf(twice).?;
    try std.testing.expectEqual(@as(u32, 3), sp.rows);
    try std.testing.expectEqual(@as(u32, 1), sp.cols);
    try std.testing.expectEqual(@as(f64, 6), sp.at(2, 0).?.num);
    try std.testing.expectEqual(@as(f64, 3), p.spillOf(copy).?.at(2, 0).?.num);
    try std.testing.expect(p.spillOf(one) == null);
    // A blank cell in the range reads 0.
    const blank = b.ref(g.cell(0, 2));
    try blank.reassign(b.spilled(try text.parse(&b, "=A1:A4+1", names, null)));
    try p.lower(&b);
    try p.run();
    try std.testing.expectEqual(@as(f64, 1), p.spillOf(blank).?.at(3, 0).?.num);
    // A3 changes: the array runs again.
    const a3 = try g.set(2, 0, 10);
    try p.setRef(&b, a3, .{ .num = 10 });
    try p.run();
    try std.testing.expectEqual(@as(f64, 20), p.spillOf(twice).?.at(2, 0).?.num);
    // Printed as written.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    try text.print(&b, .{ .id = b.assignmentOf(twice.id).? }, &out, ga);
    try std.testing.expectEqualStrings("A1:A3*2", out.items);
}

test "zliveval: formula text printed back" {
    const ga = std.testing.allocator;
    var g = try test_grid.Grid.init(ga, 10, 4);
    defer g.deinit();
    var b: Builder = .init(ga);
    defer b.deinit();
    b.provider = g.provider();
    const Ctx = struct {
        fn find(_: *anyopaque, bb: *Builder, n: []const u8) text.Error!?Expr {
            if (std.mem.eql(u8, n, "w")) return bb.param("w").value();
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: text.Names = .{ .ctx = &dummy, .find = Ctx.find };
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "=(A1+2)*3", "(A1+2)*3" },
        .{ "A1-(A2-A3)", "A1-(A2-A3)" },
        .{ "A1-A2-A3", "A1-A2-A3" },
        .{ "2^3^2", "2^3^2" },
        .{ "(2^3)^2", "(2^3)^2" },
        .{ "$A$1*B$2+$C3", "$A$1*B$2+$C3" },
        .{ "sum($A$1:B2; 3)", "SUM($A$1:B2, 3)" },
        .{ "if(w > 1, \"a\"\"b\", false)", "IF(w>1, \"a\"\"b\", FALSE)" },
        .{ "-A1^2", "-A1^2" },
        .{ "index(A1:B4, 2, 1) + offset(B1, 1, 0)", "INDEX(A1:B4, 2, 1)+OFFSET(B1, 1, 0)" },
        .{ "atan2(1, 2) * not(TRUE)", "ATAN2(1, 2)*NOT(TRUE)" },
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    for (cases) |c| {
        out.clearRetainingCapacity();
        try text.print(&b, try text.parse(&b, c[0], names, null), &out, ga);
        try std.testing.expectEqualStrings(c[1], out.items);
    }
}

test "zliveval: a saved program, loaded again" {
    const ga = std.testing.allocator;
    var g = try test_grid.Grid.init(ga, 10, 4);
    defer g.deinit();
    for (0..5) |i| _ = try g.set(i, 0, @floatFromInt(i + 1));
    var b: Builder = .init(ga);
    defer b.deinit();
    b.provider = g.provider();
    const Ctx = struct {
        fn find(_: *anyopaque, bb: *Builder, n: []const u8) text.Error!?Expr {
            if (std.mem.eql(u8, n, "w")) return bb.param("w").value();
            return null;
        }
    };
    var dummy: u8 = 0;
    const names: text.Names = .{ .ctx = &dummy, .find = Ctx.find };
    const formulas = [_][]const u8{ "SUM($A$1:A5) * w", "IF(A2 > 1, \"big\", \"small\")", "INDEX(A1:A5, 3) + OFFSET(A1, 1, 0)", "INDIRECT(\"A4\")" };
    for (formulas, 0..) |f, i| try b.ref(g.cell(i, 2)).reassign(try text.parse(&b, f, names, null));
    // An edited formula leaves garbage the saved program leaves out.
    try b.ref(g.cell(0, 2)).reassign(try text.parse(&b, formulas[0], names, null));
    const w = b.param("w");
    var saved: std.ArrayList(u8) = .empty;
    defer saved.deinit(ga);
    try b.save(ga, &saved);

    var l = try Builder.load(ga, saved.items);
    defer l.deinit();
    l.provider = g.provider();
    try std.testing.expect(l.nodes.items.len < b.nodes.items.len);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ga);
    var p: Program = .init(ga);
    defer p.deinit();
    try p.set(l.paramOf(w.id), 2);
    try p.lower(&l);
    try p.runAll();
    const want = [_]Value{ .{ .num = 30 }, .{ .text = "big" }, .{ .num = 5 }, .{ .num = 4 } };
    for (formulas, want, 0..) |f, v, i| {
        const q = l.ref(g.cell(i, 2));
        out.clearRetainingCapacity();
        try text.print(&l, .{ .id = l.assignmentOf(q.id).? }, &out, ga);
        var want_text: std.ArrayList(u8) = .empty;
        defer want_text.deinit(ga);
        try text.print(&b, try text.parse(&b, f, names, null), &want_text, ga);
        try std.testing.expectEqualStrings(want_text.items, out.items);
        switch (v) {
            .text => |t| try std.testing.expectEqualStrings(t, p.of(q).?.text),
            else => try std.testing.expectEqual(v, p.of(q).?),
        }
    }
    // Not a program, or cut short.
    try std.testing.expectError(error.BadProgram, Builder.load(ga, "nope"));
    try std.testing.expectError(error.BadProgram, Builder.load(ga, saved.items[0 .. saved.items.len - 1]));
}

/// Formula text, a source format lowered into the graph (`text.parse`),
/// and printed back (`text.print`).
pub const text = @import("text.zig");
const test_grid = @import("test_grid.zig");

test {
    _ = text;
}

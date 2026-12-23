//! Units at zparades' edges, on gom4z's units (Mnemopyx, 2026-12-20: each
//! unit a type, not a value in an enum; zparades' own `Unit` enum retired).
//! Natively every length is in mm and every angle in degrees; a remote
//! caller may give a value in any unit of its kind (every unit a STEP file
//! may carry is built into gom4z), read here.

const std = @import("std");
pub const gu = @import("gom4z").units;

/// What a number measures: a length or an angle.
pub const Dimension = enum {
    length,
    angle,

    /// Its working unit: mm or degrees.
    pub fn base(d: Dimension) gu.Unit {
        return if (d == .length) gu.mm else gu.deg;
    }
};

/// `text` ("12", "0.5in", "-3 mm", "90°", "π/2") in working units (mm,
/// degrees); a bare number is in them already. Null when it does not
/// read as a value of `dim`.
pub fn toBase(text: []const u8, dim: Dimension) ?f64 {
    const q = gu.Quantity.parse(text, dim.base()) catch return null;
    const iface: gu.Iface = if (dim == .length) .length else .angle;
    if (!q.unit.implements(iface)) return null;
    return q.in(dim.base()) catch null;
}

test "values at the edges: any unit of their kind, in mm or degrees" {
    const t = std.testing;
    try t.expectApproxEqAbs(25.4, toBase("1in", .length).?, 1e-12);
    try t.expectApproxEqAbs(1000, toBase("1 m", .length).?, 1e-12);
    try t.expectApproxEqAbs(-3, toBase("-3mm", .length).?, 1e-12);
    try t.expectApproxEqAbs(12, toBase("12", .length).?, 1e-12);
    try t.expectApproxEqAbs(90, toBase("π/2", .angle).?, 1e-9);
    try t.expectApproxEqAbs(180, toBase("3.141592653589793 rad", .angle).?, 1e-9);
    try t.expect(toBase("1rad", .length) == null);
    try t.expect(toBase("50%", .length) == null);
    try t.expect(toBase("abc", .length) == null);
}

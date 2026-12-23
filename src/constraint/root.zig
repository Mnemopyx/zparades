//! Constraints, generic: unknowns, residual rows, a least-change solver
//! and its analysis, dimensions and their drafting geometry, typed units
//! and expressions. It knows nothing of what is constrained: sketches
//! (`zparades_sketch`) and the document's containers (`graven_layout`) both
//! build on it (decided 2026-11-24, the owner: "generic geometry library
//! code").

pub const dual = @import("dual.zig");
pub const solve = @import("solve.zig");
pub const expr = @import("expr.zig");
pub const exprs = @import("exprs.zig");
/// Reads expressions in zparades' own tests.
pub const test_reader = @import("test_reader.zig");
pub const units = @import("zparades_2d").units;
pub const dimension = @import("dimension.zig");
pub const geometry = @import("geometry.zig");
pub const group = @import("group.zig");

test {
    _ = dual;
    _ = solve;
    _ = expr;
    _ = exprs;
    _ = units;
    _ = dimension;
    _ = geometry;
    _ = group;
}

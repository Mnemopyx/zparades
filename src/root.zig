//! zparades: the builder of solids and everything under it. The plane's
//! geometry is a module of its own, `zparades_2d` (`2d/root.zig`; Mnemopyx,
//! 2026-12-23), named again here so a user of both needs one import; the
//! types are the same ones.
//!
//! What this module adds is `Block`, geometry built as a program of
//! operations in the plane and in 3D, and `rpc`, remote calls onto it. 3D
//! runs through an engine the caller passes (`block.Solids`): OCCT's is
//! `zparades_occt.Engine`, and nothing here links it.
//!
//! A user of 2D alone imports `zparades_2d` (with `zparades_constraint` and
//! `zparades_sketch` for constrained geometry), none of which know of this
//! module.

/// The plane's geometry: curves, wires, faces, booleans, planar operations,
/// paths built step by step, units.
pub const plane = @import("zparades_2d");

pub const curve = plane.curve;
pub const Point = plane.Point;
pub const Segment = plane.Segment;
pub const wire = plane.wire;
pub const builder = plane.builder;
pub const Builder = plane.Builder;
pub const fill = plane.fill;
pub const earcut = plane.earcut;
pub const grow = plane.grow;
pub const simplify = plane.simplify;
pub const flat = plane.flat;
pub const window = plane.window;
pub const dubins = plane.dubins;
pub const path = plane.path;
pub const stroke = plane.stroke;
pub const wrap = plane.wrap;
pub const trim = plane.trim;
pub const tessellate = plane.tessellate;
pub const exact = plane.exact;
pub const units = plane.units;
pub const Stop = plane.Stop;
pub const Name = plane.Name;
pub const Vertex = plane.Vertex;
pub const Edge = plane.Edge;
pub const Wire = plane.Wire;
pub const Measure = plane.Measure;
pub const join_tol = plane.join_tol;
pub const Error = plane.Error;
pub const Face = plane.Face;
pub const roundRect = plane.roundRect;
pub const regionOf = plane.regionOf;
pub const facesOf = plane.facesOf;
pub const Chained = plane.Chained;
pub const closedWires = plane.closedWires;
pub const facesEvenOdd = plane.facesEvenOdd;
pub const setEnds = plane.setEnds;
pub const paramOf = plane.paramOf;
pub const Op = plane.Op;
pub const Backend = plane.Backend;

/// Geometry built as a program of operations, run as a whole (the
/// library's builder: lazy typed references, one `try` at the end).
pub const block = @import("block.zig");
pub const Block = block.Block;
/// Remote calls (MCP, extensions): wrappers generated from `block.api`,
/// handles, domains checked per interface and client.
pub const rpc = @import("rpc.zig");

test {
    _ = block;
    _ = rpc;
}

test "everything zparades_2d has is named here too" {
    inline for (@typeInfo(plane).@"struct".decl_names) |name| {
        if (!@hasDecl(@This(), name)) @compileError("src/root.zig lacks zparades_2d's " ++ name);
    }
}

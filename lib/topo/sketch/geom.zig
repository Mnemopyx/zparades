//! The planar geometry sketches use, from the library itself (sketches
//! moved here from Graven's `lib/sketch`, 2026-12-10): the curves and the
//! planar operations, under the names Graven's `geom` gives them.

const topo = @import("graven_topo");
const curve = topo.curve;

pub const Affine = curve.Affine;
pub const Arc = curve.Arc;
pub const Box = curve.Box;
pub const Point = curve.Point;
pub const Region = curve.Region;
pub const Segment = curve.Segment;
pub const Transform = curve.Transform;
pub const Wire = curve.Wire;
pub const arc = curve.arc;
pub const ellipseArc = curve.ellipseArc;
pub const arclength = curve.arclength;
pub const cubicAt = curve.cubicAt;
pub const cubicDeriv = curve.cubicDeriv;
pub const cubicNearest = curve.cubicNearest;
pub const cubicPart = curve.cubicPart;
pub const dubins = topo.dubins;
pub const tessellate = topo.tessellate;
pub const trim = topo.trim;

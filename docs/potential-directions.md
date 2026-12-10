# Potential directions

Ideas recorded for zparades that are **potential, not planned**: nothing here is agreed for building yet. Each is kept with the reasoning behind it, so it can be taken up or dropped later. They concern zparades, not Graven.

## Mechanisms: end stops and force transfer (2026-12-10)

The owner's interest is some level of physics simulation to establish end stops and force transfer. OCCT supplies contact geometry but is not a physics engine, so the problem splits in two.

**End stops are mechanism analysis, not simulation.**

- Each moving part is a joint (slide, hinge) with one parameter. That fits zparades' constraint and propagation model directly: the joint's parameter is a parameter like any other, driving the placement of what it moves.
- To find a stop, sweep the parameter until the first contact, then bisect to the exact value with `BRepExtrema_DistShapeShape` (the distance between the moving part and the others reaching zero).
- The result is an exact travel limit, such as "the key bottoms out at 3.8 mm", which is itself a value other things can be driven by. It is deterministic and exact, and fits the block model of operations recorded and replayed.
- OCCT's tools for collision and contact: `BRepExtrema_ShapeProximity` (which faces of two shapes come near, a fast pre-check), `BRepExtrema_DistShapeShape` (exact minimum distance and the points where it occurs), `BRepAlgoAPI_Common` (the volume two shapes share: interference), and `BOPAlgo_CheckerSI` (self-interference within a shape, e.g. an assembly fused into one).

**Force transfer needs a solver.**

- *Static contact forces* (rigid-body statics: which contacts carry what load at equilibrium): contact points and normals from OCCT, and a small solver in zparades over them.
- *Dynamics* (impacts, springs, friction over time): an existing engine rather than one of our own. Jolt Physics is the strongest candidate and has a Zig binding (zphysics, MIT). Jolt wants convex shapes, so parts' meshes would be split into convex pieces by V-HACD or CoACD first.
- *Stress within parts* would be finite-element analysis (e.g. CalculiX): out of scope, a much larger step.

**Order, if taken up:** joints and exact end stops first (cheap and on-model), then static contact forces, and Jolt only if real dynamics are needed.

# Topology library (`lib/topo`)

A build123d-style topology layer in Zig over more than one geometry backend: exact 2D geometry and constraints of its own, a builder, and OCCT for 3D and import/export. The owner, 2026-12-10: it becomes a project of its own (a name starting with z, not yet chosen), used by Graven and perhaps other apps. It is gathered here as a library of its own inside Graven (the owner, 2026-12-07) so its boundary can be seen and kept before it moves to a repository of its own. Licence: LGPL-3.0-or-later, as all of `lib/`.

## What is in it

| File | What |
| --- | --- |
| `curve.zig` | The curves everything is made of: `Point`, `Segment` (line, quadratic and cubic Bézier, exact conic), `Wire` (from `wire.zig`), `Region` (wires and a fill rule; was `Outline`), `Box`, `Affine`, `Transform`, arcs and elliptical arcs as exact conics. Graven's `geom` re-exports them (moved from `lib/geom/root.zig`, 2026-12-07) |
| `builder.zig` | `Builder` and `Path`: paths built step by step (line, arc by centre, through three points, tangent, cubic), each number a constant or an expression reference resolved when evaluated; edges named after their steps (2026-12-08); the expression table (`constraint/exprs.zig`) serves its `Resolver`, Wasm extensions draw through it (`path_*` imports) |
| `wire.zig` | `Name`, `Edge`, `Vertex`, `Wire`, `Measure`: the one path type, segments with optional parallel names (Graven's contours and the topology's wires became one, 2026-12-07) |
| `boolean.zig` | Exact booleans of outlines (sub-curves exact, arcs kept as arcs, results traced to their sources), point-in-outline, clipping (moved from `lib/geom`) |
| `arclength.zig` | Lengths along curves and places at lengths along a path (moved from `lib/geom`) |
| `root.zig` | `Vertex`, `Edge` (line, quadratic or cubic Bézier, exact conic), `Wire`, `Face`; `Name` (the caller's key for a source curve and the part of it an edge covers, carried through every operation); `Backend` with `fuse`, `cut`, `common`; wires and faces from loose edges (`closedWires`, `facesOf`, `facesEvenOdd`), lengths and places along a wire |
| `fill.zig`, `earcut.zig`, `grow.zig`, `simplify.zig`, `dubins.zig`, `path.zig`, `stroke.zig`, `wrap.zig`, `trim.zig`, `tessellate.zig` | Planar operations (moved from Graven's `lib/geom`, 2026-12-10; `geom` re-exports them): overlap removal, triangulation with holes, outline growth, simplification to a tolerance, bounded-bend routes, polyline paths (nearest point, inside, area), strokes as outlines, wraps round points, open paths trimmed at their ends, tessellations |
| `exact.zig`, `exact_tests.zig` | The exact backend: `Backend` over `boolean.zig`, each result edge named after its input edge (was Graven's `lib/topo_exact`, 2026-12-10) |
| `constraint/` | Constraints (was Graven's `lib/constraint`, 2026-12-10; module `graven_constraint`, made by `constraintModule`): unknowns, the least-change solver and its analysis, dual numbers, expressions and the expression table, dimensions as drawn, the geometry and every constraint kind over it, groups |
| `sketch/` | Parametric sketches (was Graven's `lib/sketch`, 2026-12-10; module `graven_sketch`, made by `sketchModule`): geometry held by constraints and solved together, composite and library objects, fillets, pieces, wires and faces from a sketch, paths from the builder; `sketch/geom.zig` names the curves and planar operations it uses |
| `block.zig` | The library's builder (the owner, 2026-12-10: its interface is Zig, block-oriented): `Block` records operations (path, wire, face, fuse, cut, common in 2D; extrude, cut, sweep in 3D) and hands back lazy references typed by what they make (`Ref(.wire)`, `Ref(.faces)`, `Ref(.solid)`); `try b.end()` runs them, `b.eval(ref)` runs up to one, `b.failure()` names the operation, its source line (`b.at(@src())`) and the engine's reason. Operations are plain data with stable IDs, versions and input hashes: the saved action program for geometry. 3D runs through `Solids`, an engine the caller passes |
| `rpc.zig` | Remote calls (MCP, extensions): wrappers generated at compile time from `block.api` (each parameter filled from the session or from an argument by its type), values on the host behind handles (index + generation), domains checked here only: one shared set, each `Interface` exposing some, each `Session` granted some of those; `block.Binding` names each function and its parameters; `callJson` and `writeTools` serve MCP; Graven's Wasm imports (`bridge/occt/wasm_geom.zig`) are adapters onto it |
| `tests.zig` | Its tests, with no backend (`zig build test -Dtest-filter=topo`) |
| `occt/bind/spec.zig`, `occt/bind/gen.zig` | The direct-binding generator (2026-12-10): `zig build occt-bind -Dbind` reads, for Linux and Windows, clang's syntax tree of OCCT's headers (`zig c++ -Xclang -ast-dump=json`), its record and vtable layouts and every archive's symbol index, and writes `direct.zig` and `direct.cpp` for what `spec.zig` lists. OCCT 8 specific, not a general C++ binder |
| `occt/direct.zig`, `occt/direct.cpp` | Generated. Classes as their C++ layouts (value classes with fields, others as blocks of their size); methods called by mangled symbol (Itanium ABI: `this` first, hidden return pointer for non-trivial returns), virtual ones through their vtable slot, only inline/implicit ones through a C++ thunk; template members instantiated in direct.cpp and called by symbol. Every throwing call runs in one C++ catch frame that maps the whole Standard_Failure hierarchy (110 classes) to a Zig error set. direct.cpp static_asserts every size, offset, base and triviality; `graven_occt_check_slots` checks every vtable slot (occt-test) |
| `occt/rt.zig` | The runtime under direct.zig: `guard` (the catch frame's Zig side), `Handle(T)` (OCCT's intrusive count done in Zig, `Delete()` through the vtable), base casts |
| `occt/solid.zig` | The library's Zig 3D layer over the direct bindings (no C shim since 2026-12-10): wires and faces in a plane, `extrude`, `extrudeFace`, `cut`, `fuse`, `fuseAll`, `common`, `compound`, `translate`, `unify`, `pocket`, `cutFaces` (2D faces on a plane swept along its normal and cut), `sweep` (exact prisms and revolutions along lines and circular arcs, OCCT's pipe otherwise), `edges`, `round`, `roundIn`, `roundAt` (fillets and chamfers), `Shape.volume`/`valid`/`box`; `solid.reason(err)` says what a failure meant |
| `occt/read.zig` | Shapes read back as 2D: faces in z = 0 as wires of the library's segments (lines, arcs whole, Béziers), the 2D face booleans with each edge traced through OCCT's history, sections by a plane, `topoFaces` (named topology faces) |
| `occt/mesh.zig`, `occt/doc.zig`, `occt/project.zig` | Meshes (BRepMesh, triangles wound outward, crease edges), a shape's faces described for picking, STEP read; XDE documents of named, coloured parts written as STEP, glTF 2.0 (generator name passed in) and OBJ; projections of 2D faces into solids (first hit, through, single wall, follow the surface) |
| `occt/engine.zig` | OCCT as a block's 3D engine (`Engine.solids()`): every `Solids` entry (extrude of several faces as a compound, cut, fuse, common, translate, sweep, roundIn, roundAt, section, cutFaces, compound, valid, volume) |
| `occt/backend.zig` | The OCCT side's module root (`occt_topo`): the 2D `Backend`, sections, cuts, projections and sweeps on topology faces, re-exporting `solid`, `read`, `mesh`, `doc`, `projection`, `Engine` |
| `occt/test.zig` | `zig build occt-test`: all of the above checked against exact volumes and areas, and the OCCT 2D backend against the exact one |
| `build.zig` | The library's build, imported by Graven's: the module, the OCCT side (`occtBackend`), OCCT resolved (prebuilt archive `occt_<arch>_<os>_<abi>` from the including `build.zig.zon`, or `-Docct=<prefix>`; its MANIFEST's zig version must match), linking OCCT's toolkits and Windows's system libraries, the test |

## What it depends on

1. **Nothing of Graven's for its curves** (since 2026-12-07). The basic types, arc lengths and the exact booleans moved here from `lib/geom`, and `geom` now imports topo and re-exports them, so the rest of Graven is unchanged. The module needs only Zig's standard library. Fold step 2a (same day): `Contour` is now the named `Wire`, and every boolean carries names (`boolean.Source` and `combineTraced` are gone). Step 2b: `Outline` became `Region` (`wires`, `fill`). Step 2c: native arcs (`Segment.arc`, `curve.Arc`: an ellipse's arc kept whole, centre, conjugate semi-diameters, start angle and sweep, its ends exact); sketches and `Edge.arc` make one arc per arc drawn; the booleans cut arcs as arcs; SVG output still takes them as conics; the OCCT shim takes them whole (`OS_ARC`, built as OCCT circles and ellipses, read back so; 2026-12-08).
2. **OCCT 8.0.1, as prebuilt static archives.** Named in Graven's `build.zig.zon`, made by `scripts/build-occt.sh` and `scripts/package-occt.sh`, published by `.github/workflows/occt-prebuilt.yml`. These stay where they are while the OCCT rebuild for glibc 2.28 is in flight; they go with the library when it moves.
3. **Zig 0.17.0 and its libc++.** An archive is tied to the zig that built it (MANIFEST `zig=`).
4. ~~The OCCT test's second backend.~~ Since 2026-12-10 the exact backend is the library's own (`topo.exact`), so `occt/test.zig` needs nothing of Graven's.
5. ~~Two small Graven-isms in the shim.~~ The shim is gone (2026-12-10); glTF's generator name is the caller's.

Nothing else: no Graven document model, fonts, platform layer or GUI.

## What in Graven uses it

| User | Uses |
| --- | --- |
| `lib/geom` | re-exports the curves and the planar operations; keeps Graven's own: snap, spring, the stroke font, MSDF |
| everything using `graven_constraint` (`lib/sketch`, `lib/layout`, the GUI) | the constraint library |
| `lib/layout/fab.zig` | `outlineOf`: Part Design's pad and pocket take faces |
| `bridge/occt/fab.zig` (graven-fab, the GUI's 3D views) | a part recorded as a block (`layout.fab.program`) run on `occt_topo.Engine`; parts hold `solid.Shape`s |
| `bridge/occt/view3d.zig` | `solid.mesh`, `solid.doc` (STEP, glTF, OBJ), `mesh.readStep`/`faces` for 3D references |
| `bridge/occt/wasm_geom.zig` (geometry for Wasm extensions) | `topo.rpc` sessions on `occt_topo.Engine` |
| the GUI (`gen_objects.zig`, `view3d/`) | `occt_topo.section`, `occt_topo.project` |

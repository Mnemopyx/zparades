# Topology library (`lib/topo`)

A build123d-style topology layer in Zig over more than one geometry backend, and its OCCT backend with the C shim over OCCT. It is gathered here as a library of its own inside Graven (the owner, 2026-12-07) so its boundary can be seen and kept before it moves to a repository of its own. Licence: LGPL-3.0-or-later, as all of `lib/`.

## What is in it

| File | What |
| --- | --- |
| `curve.zig` | The curves everything is made of: `Point`, `Segment` (line, quadratic and cubic Bézier, exact conic), `Wire` (from `wire.zig`), `Region` (wires and a fill rule; was `Outline`), `Box`, `Affine`, `Transform`, arcs and elliptical arcs as exact conics. Graven's `geom` re-exports them (moved from `lib/geom/root.zig`, 2026-12-07) |
| `builder.zig` | `Builder` and `Path`: paths built step by step (line, arc by centre, through three points, tangent, cubic), each number a constant or an expression reference resolved when evaluated; edges named after their steps (2026-12-08); Graven's expression table (`lib/constraint/exprs.zig`) serves its `Resolver`, Wasm extensions draw through it (`path_*` imports) |
| `wire.zig` | `Name`, `Edge`, `Vertex`, `Wire`, `Measure`: the one path type, segments with optional parallel names (Graven's contours and the topology's wires became one, 2026-12-07) |
| `boolean.zig` | Exact booleans of outlines (sub-curves exact, arcs kept as arcs, results traced to their sources), point-in-outline, clipping (moved from `lib/geom`) |
| `arclength.zig` | Lengths along curves and places at lengths along a path (moved from `lib/geom`) |
| `root.zig` | `Vertex`, `Edge` (line, quadratic or cubic Bézier, exact conic), `Wire`, `Face`; `Name` (the caller's key for a source curve and the part of it an edge covers, carried through every operation); `Backend` with `fuse`, `cut`, `common`; wires and faces from loose edges (`closedWires`, `facesOf`, `facesEvenOdd`), lengths and places along a wire |
| `tests.zig` | Its tests, with no backend (`zig build test -Dtest-filter=topo`) |
| `occt/occt_shim.h`, `occt/occt_shim.cpp` | The C API over OCCT 8.0.1: 2D face booleans with edge history, solids (extrude, sweep along any spine, cut, fuse, common, translate, fillet, chamfer), meshes, STEP read and write with XDE names and colours, glTF and OBJ |
| `occt/bind/spec.zig`, `occt/bind/gen.zig` | The direct-binding generator (2026-12-10): `zig build occt-bind -Dbind` reads, for Linux and Windows, clang's syntax tree of OCCT's headers (`zig c++ -Xclang -ast-dump=json`), its record and vtable layouts and every archive's symbol index, and writes `direct.zig` and `direct.cpp` for what `spec.zig` lists. OCCT 8 specific, not a general C++ binder |
| `occt/direct.zig`, `occt/direct.cpp` | Generated. Classes as their C++ layouts (value classes with fields, others as blocks of their size); methods called by mangled symbol (Itanium ABI: `this` first, hidden return pointer for non-trivial returns), virtual ones through their vtable slot, only inline/implicit ones through a C++ thunk; template members instantiated in direct.cpp and called by symbol. Every throwing call runs in one C++ catch frame that maps the whole Standard_Failure hierarchy (110 classes) to a Zig error set. direct.cpp static_asserts every size, offset, base and triviality; `graven_occt_check_slots` checks every vtable slot (occt-test) |
| `occt/rt.zig` | The runtime under direct.zig: `guard` (the catch frame's Zig side), `Handle(T)` (OCCT's intrusive count done in Zig, `Delete()` through the vtable), base casts |
| `occt/solid.zig` | Solids from the library's own curves over the direct bindings, no shim: wires and faces in a plane, `extrude`, `extrudeFace`, `cut`, `pocket`, `sweep`, `Shape.volume`. The start of the library's Zig 3D layer; graven-fab and the GUI's 3D views sweep their faces through it (handed to the shim with `os_solid_from_shape` for the rest) |
| `occt/backend.zig` | The OCCT backend for `Backend`, each result edge traced to its source through OCCT's history; `sweep` |
| `occt/test.zig` | `zig build occt-test`: the shim's solids, files and meshes, and the OCCT backend checked against a second backend |
| `build.zig` | The library's build, imported by Graven's: the module, the shim, OCCT resolved (prebuilt archive `occt_<arch>_<os>_<abi>` from the including `build.zig.zon`, or `-Docct=<prefix>`; its MANIFEST's zig version must match), linking OCCT's toolkits and Windows's system libraries, the test |

## What it depends on

1. **Nothing of Graven's for its curves** (since 2026-12-07). The basic types, arc lengths and the exact booleans moved here from `lib/geom`, and `geom` now imports topo and re-exports them, so the rest of Graven is unchanged. The module needs only Zig's standard library. Fold step 2a (same day): `Contour` is now the named `Wire`, and every boolean carries names (`boolean.Source` and `combineTraced` are gone). Step 2b: `Outline` became `Region` (`wires`, `fill`). Step 2c: native arcs (`Segment.arc`, `curve.Arc`: an ellipse's arc kept whole, centre, conjugate semi-diameters, start angle and sweep, its ends exact); sketches and `Edge.arc` make one arc per arc drawn; the booleans cut arcs as arcs; SVG output still takes them as conics; the OCCT shim takes them whole (`OS_ARC`, built as OCCT circles and ellipses, read back so; 2026-12-08).
2. **OCCT 8.0.1, as prebuilt static archives.** Named in Graven's `build.zig.zon`, made by `scripts/build-occt.sh` and `scripts/package-occt.sh`, published by `.github/workflows/occt-prebuilt.yml`. These stay where they are while the OCCT rebuild for glibc 2.28 is in flight; they go with the library when it moves.
3. **Zig 0.17.0 and its libc++.** An archive is tied to the zig that built it (MANIFEST `zig=`).
4. **The OCCT test's second backend.** `occt/test.zig` compares OCCT's booleans with Graven's exact backend (`graven_topo_exact`, passed in by `build.zig`'s `occtTest`). Outside Graven the comparison needs a reference backend of the library's own, or moves to Graven's tests.
5. **Two small Graven-isms in the shim.** glTF output names its generator "Graven", and a comment speaks of Graven's units (mm, z up). A generator name passed in fixes both.

Nothing else: no Graven document model, fonts, platform layer or GUI.

## What in Graven uses it

| User | Uses |
| --- | --- |
| `lib/topo_exact` | Graven's backend (exact 2D booleans over `geom.boolean`): stays in Graven |
| `lib/sketch` | `Edge`, `closedWires`, `facesEvenOdd`: sketch profiles as named faces |
| `lib/layout/fab.zig` | `outlineOf`: Part Design's pad and pocket take faces |
| `bridge/occt/fab.zig`, `view3d.zig` (graven-fab, the GUI's 3D views) | the shim directly (`os_solid_*`, `os_doc_*`, meshes, STEP): no Zig layer for solids yet |
| `bridge/occt/wasm_geom.zig` (geometry for Wasm extensions) | the core, the OCCT backend's `sweep`, and the shim directly for solids |

The topology layer is 2D only so far. Solids, shells and compounds (build123d's `Solid`, `Shell`, `Compound`) exist only as the shim's opaque `os_solid`, called from Graven's own code; a Zig 3D layer in the library would be the next piece if the library is to stand on its own.

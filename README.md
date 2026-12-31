# zparades

zparades (Zig PARAmetric DESign) is a Zig library for parameterized models of 2D and 3D geometry: values propagate through functions and constraints are solved, in 2D on its own exact geometry, with 3D (solids, import and export) through OCCT. It is on its way to being useful as something like build123d, but in AssemblyScript rather than Python, and with parameters and constraints (Mnemopyx, 2026-12-25): [scripts](#scripts) are the start of that. It began inside [Graven](https://github.com/Mnemopyx/graven), whose geometric core it is, and became a repository of its own on 2026-12-10 (below), its history kept.

Licence: LGPL-3.0-or-later (`COPYING.LESSER`, with the GPL's text in `COPYING`).

## Building

Zig 0.17.0. OCCT 8.0.1 comes as a prebuilt static archive per target (`occt_<arch>_<os>_<abi>` in `build.zig.zon`: Linux x86-64 for glibc 2.28 and Windows x86-64), fetched the first time it is needed; a target without one takes an install made by `scripts/build-occt.sh` (`-Docct=<prefix>`).

```sh
zig build test                         # the library tests (-Dtest-filter=constraint: only those whose names hold it)
zig build test-2d                      # the plane's alone: zparades_2d, zparades_constraint, zparades_sketch
zig build occt-test                    # the OCCT side, checked against exact volumes and areas
zig build occt-test -Docct=<prefix>    # against an OCCT built with scripts/build-occt.sh
zig build install -Dtarget=x86_64-windows-gnu   # the OCCT test for Windows, in zig-out/bin (run it under Wine)
zig build occt-bind -Dbind             # regenerate src/occt/direct.zig and .cpp (fetches both targets' OCCT)
```

As a dependency (`zig fetch --save git+https://github.com/Mnemopyx/zparades#<commit>`):

```zig
const zp = b.dependency("zparades", .{ .target = target, .optimize = optimize });
mod.addImport("zparades", zp.module("zparades"));            // also zparades_2d, zparades_constraint, zparades_sketch
if (zp.builder.modules.get("zparades_occt")) |occt|           // links OCCT into whatever imports it
    mod.addImport("zparades_occt", occt)
else
    step.dependOn(zp.builder.top_level_steps.get("occt").?.step);   // fetching, or no OCCT for the target: says why
```

For 2D alone, pass `.solids = false` among the dependency's options and import `zparades_2d`, `zparades_constraint` and `zparades_sketch`: OCCT is then neither fetched nor linked.

Pass `.occt = "<prefix>"` among the dependency's options for an OCCT install. To work on zparades and a package using it at once, build that package with `zig build --fork=<path to zparades>`.

An example: `examples/sketch-sdl` is a parametric sketch written as a block (`zparades_sketch.Block`: steps recorded, lazy references, one `try b.end()`; a plate with a hole and a lever, held by constraints, its dimensions Zig functions of a width `w` and an angle `a`) drawn in an SDL3 window, where the arrow keys and a drag of the lever change the parameters; the example keeps its own thread and hands the display one of its own, which it can shut down. SDL3 is the example's dependency only (its own `build.zig.zon`): `cd examples/sketch-sdl && zig build run` (`-- w=80 a=45` to start elsewhere).

Ideas recorded but not planned: [docs/potential-directions.md](docs/potential-directions.md) (mechanisms: joints, exact end stops, contact forces).

The OCCT archives are made by `.github/workflows/occt-prebuilt.yml` (dispatch it on `main`: Actions › OCCT prebuilt, or `gh api -X POST repos/Mnemopyx/zparades/actions/workflows/occt-prebuilt.yml/dispatches -f ref=main`), which builds with `scripts/build-occt.sh`, checks zparades against the result, packages it with `scripts/package-occt.sh` and publishes a release; record each archive with `zig fetch --save=occt_<arch>_<os>_<abi> <its URL>`. The two archives named today were published by Graven's repository before the split (the same recipe, `440d5892`).


## Scripts

A part as a script in AssemblyScript, to a STEP file (since 2026-12-25; not an agreed API):

```ts
import { Box3, Wire, result } from "zparades";

const plate = Wire.roundRect(60, 40, 6).face().extrude(0, 5);
const boss = Wire.roundRect(20, 20, 10).face().extrude(0, 15);
const hole = Wire.roundRect(8, 8, 4).face().extrude(-1, 16);
result((plate + boss - hole).fillet(new Box3(-10, -10, 5, 10, 10, 5), 2));
```

```sh
zig build script -Doptimize=ReleaseSafe      # zig-out/bin/zparades
zparades part.ts -o part.step                # or .glb, .gltf, .obj; without -o it tells the size
zparades part.ts --parameters                # those a part has, with their limits
zparades part.ts outline.width=80mm thick=0.25in -o part.step
zig build script-test                        # runs the scripts of examples/script, and the tests of parts
```

Lengths are in mm: plain numbers, or numbers with that unit (2026-12-25; [Castle's README](https://github.com/Mnemopyx/castle#units) has units). A length in another unit is not compiled until it is converted:

```ts
import { mm, inch, convert } from "gom4z";
const depth = convert<mm>(2 * inch);
Wire.roundRect(90 * mm, depth, 5 * mm).face().extrude(0, 6 * mm)
```

`Plane` and `Box3` take plain numbers only.

There is nothing else to install: [Castle](https://github.com/Mnemopyx/castle) compiles the script and runs it (by Wasmtime). Shapes are values: `+` fuses, `-` cuts, `&` keeps what is common, and each operation gives a new one. `src/script/zparades.ts` has them all (`Path`, `Wire`, `Face`, `Solid`, `Plane`, `Box3`, and what follows). What a script imports with a dot before it is found from its folder; `console.log` and `log` write to the terminal; an operation that fails ends the script and says why.

### Parts, sketches and rules

A part with parameters is a class (2026-12-25; `examples/script`: `parametric-plate.ts`, `hinge.ts`, `gridfinity.ts`, `composites.ts`):

```ts
@reflect class Profile extends Sketch {
  width: Length = $prop(60 * mm, 20 * mm, 200 * mm);
  edge: Rect = this.rect(30, 20, 60, 40);
  mount: Point = this.point(20, 20);
  hold(): void {
    fix(this.edge.bottomLeft, 0, 0); size(this.edge, this.width, 40 * mm);
    distance(this.mount, this.edge.left, 20 * mm); distance(this.mount, this.edge.bottom, 20 * mm);
  }
}
@reflect export class Plate extends Part {
  outline: Profile = new Profile();
  thick: Length = $prop(5 * mm);
  solid: Solid = $derived(this.outline.edge.extrude(this.thick).edges(Axis.Z).fillet(4)
    .hole(this.outline.mount, Hole.through(8 * mm)));
}
```

- **A path is a value.** Each step gives a new one and fills in the empty `Line` or `Arc` it is passed, so two paths can go on from the same start. `Path.new(x, y)` starts a free one, `this.path(x, y)` one of a sketch.
- **A sketch's fields draw it once, roughly; `hold()` gives its rules:** `fix`, `join`, `on`, `level`, `upright`, `parallel`, `perpendicular`, `distance`, `distanceX`, `distanceY`, `length`, `radius`, `diameter`, `angle`, `direction`, `tangent`, `equal`, `symmetric`. `hold()` is asked again when a value it read has changed, and the sketch is solved from where it was, moving no more than the rules ask. What they leave free is told when the script is run.
- **Sketches give profiles and places; operations on solids make the shape** (Mnemopyx, 2026-12-26). A sketch is for what a precise profile is good for, and for where things go; a hole, a bar or a turn is made in space, not drawn as circles seen from one end.
- **A hole** is what it is (`Hole`) made where it goes (a `Ray`: a place in space and a direction, where the hole starts and which way it goes). `solid.hole(at.down(z), Hole.through(d))`; `at.up(z)` and `at.down(z)` are the rays from a sketch's point, `new Ray(x, y, z, dx, dy, dz)` any other, and an array of them makes the same hole at each. A point alone does for a plain hole all the way through. Its options are divided as FreeCAD's Part Design Hole has them: `Hole.through(d)` or `Hole.blind(d, depth)`, whose end is flat or `.point(118 * deg)` (beyond the depth); `.counterbore(d, depth)` or `.countersink(d, 90 * deg)` where it starts; `.loose(play)` wider all round. Each gives a new `Hole`. Threads, the sizes that clear a screw, tapers and counterdrills are not there.
- `Solid.rod(ray, d, length)` is a round bar, `solid.turned(ray, angle)` a copy turned about a line.
- **Composites are drawn whole** (Mnemopyx, 2026-12-26), and are the ones an editor draws (`constraint/objects.zig`, `sketch/library.zig`). Each is drawn about a middle, and its parts are lines, arcs and points for rules like any other:

  | In a sketch | Its parts | Its rules |
  | --- | --- | --- |
  | `rect(x, y, w, h)` | `bottom`, `right`, `top`, `left`, corners (`bottomLeft` …), `centre` | `size(it, w, h)` |
  | `roundRect(x, y, w, h, r)` | the same; the corners are arcs | `size`, `radius` (less than half the shorter side) |
  | `slot(x0, y0, x1, y1, r)` | `first`, `second` (arcs), `side`, `back`, `start`, `end` | `length`, `radius`, `direction` |
  | `polygon(x, y, r, sides)` | `side(i)`, `corner(i)`, `around`, `within` (circles), `centre` | `sides(it, n)`; `radius(it.within, …)` |
  | `rectArray(x, y, w, h, columns, rows)` | `cell(i, j)` (a place), `column(i)`, `row(j)`, corners | `cells(it, columns, rows)`, `size` |
  | `polarArray(x, y, r, columns, rings)` | `cell(i, ring)`, `ray(i)`, `centre` | `columns(it, n)`; `length(it.ray(0), …)` |

  Rectangles are level; `this.rect(…).turning()` is not, and takes a `direction` on a side. `it.face`, `it.wire` and `it.extrude(…)` are of it alone. A count may follow a parameter: the composite is made again, and what held its parts holds the new ones; give counts before the rules that name parts. A sketch has these methods already, so a field cannot be called `rect` or `slot`.
- **Any other composite** that says how it is drawn is there by its class's name: `this.object("ArcSlot", [cx, cy, r, from, to, width])` (mm and radians), then `line("start")`, `arc("outer")`, `size(it, "width", 3 * mm)`, `value("width")`. A new one in zparades needs a `draw` and a `called` in its class (`constraint/objects.zig`; for a library object, a line) and nothing in the scripts' library; only the shorter names above are written by hand there. Not reachable so: those made of other geometry (fillet, chamfer, symmetry, offset, tessellation, captions), which take more than numbers.
- **Which solids are written:** the field `solid`, else every `$derived` field that is a `Solid`, each by its name.
- **What cannot be worked out** (rules that cannot all hold, an outline that crosses itself, a fillet too large) ends the command with the reason. A program that shows a part (module `zparades_parts`: `Part.start`, `set`, `update`) keeps the new values and each solid as it last was, with why it is not up to date (Mnemopyx, 2026-12-25).

Not there yet: rules on cubics; edges chosen by the line they came from (now by direction, height or a box); colours; the line of the script where an operation failed; memory given back while a part is changed many times.

A program with scripts of its own (Graven's extensions) takes the module `zparades_script`, the host functions they call, and gives Castle the folder `src/script` (`castle --lib`), where the library is.

## The modules

Each knows only of those above it, so the plane's three can be used, and later moved to a repository of their own, without the rest (Mnemopyx, 2026-12-23).

| Module | What | Needs |
| --- | --- | --- |
| `zparades_2d` (`src/2d/`) | The plane's geometry: curves, wires, faces, exact booleans, planar operations, paths built step by step, units | gom4z (units) |
| `zparades_constraint` (`src/constraint/`), `zparades_sketch` (`src/sketch/`) | Constraints and the solver; parametric sketches. The two import each other, so they go together | `zparades_2d`, gom4z (classes, references, saved form) |
| `zparades` (`src/root.zig`, `block.zig`, `rpc.zig`) | The builder of solids and remote calls; names everything in `zparades_2d` again | `zparades_2d`; 3D through an engine passed in |
| `zparades_occt` (`src/occt/`) | OCCT: the builder's 3D engine, solids, meshes, STEP, glTF, OBJ | `zparades`, OCCT 8.0.1 |
| `zparades_script` (`src/script/`) | What scripts call, and their library | `zparades_occt`, Castle, which brings Wasmtime |
| `zparades_parts` (`src/script/parts.zig`) | A part of a script: made, its parameters set, its solids kept up to date | `zparades_script`, `zparades_sketch`, Castle |

The three 2D modules are kept apart rather than made one: they are separate roots, so a type keeps the name it has always had. A type or a function added to `zparades_2d`'s root is named in `src/root.zig` too (a test fails if one is missing).

## What is in it

The library's sources are under `src/` (the paths below are relative to it); `build.zig`, the scripts, the docs and the examples are beside it.

| File | What |
| --- | --- |
| `2d/curve.zig` | The curves everything is made of: `Point`, `Segment` (line, quadratic and cubic Bézier, exact conic), `Wire` (from `wire.zig`), `Region` (wires and a fill rule; was `Outline`), `Box`, `Affine`, `Transform`, arcs and elliptical arcs as exact conics. Graven's `geom` re-exports them (moved from `lib/geom/root.zig`, 2026-12-07) |
| `2d/builder.zig` | `Builder` and `Path`: paths built step by step (line, arc by centre, through three points, tangent, cubic), each number a constant or an expression reference resolved when evaluated; edges named after their steps (2026-12-08); the expression table (`constraint/exprs.zig`) serves its `Resolver`, Wasm extensions draw through it (`path_*` imports) |
| `2d/wire.zig` | `Name`, `Edge`, `Vertex`, `Wire`, `Measure`: the one path type, segments with optional parallel names (Graven's contours and the topology's wires became one, 2026-12-07) |
| `2d/boolean.zig` | Exact booleans of outlines (sub-curves exact, arcs kept as arcs, results traced to their sources), point-in-outline, clipping (moved from `lib/geom`) |
| `2d/arclength.zig` | Lengths along curves and places at lengths along a path (moved from `lib/geom`) |
| `2d/root.zig` | `Vertex`, `Edge` (line, quadratic or cubic Bézier, exact conic), `Wire`, `Face`; `Name` (the caller's key for a source curve and the part of it an edge covers, carried through every operation); `Backend` with `fuse`, `cut`, `common`; wires and faces from loose edges (`closedWires`, `facesOf`, `facesEvenOdd`), lengths and places along a wire |
| `2d/`: `fill.zig`, `earcut.zig`, `grow.zig`, `flat.zig`, `window.zig`, `simplify.zig`, `dubins.zig`, `path.zig`, `stroke.zig`, `wrap.zig`, `trim.zig`, `tessellate.zig` | Planar operations (moved from Graven's `lib/geom`, 2026-12-10; `geom` re-exports them): overlap removal, triangulation with holes, outline growth, curves as straight pieces for a screen, lines and areas clipped to what a window shows, simplification to a tolerance, bounded-bend routes, polyline paths (nearest point, inside, area), strokes as outlines, wraps round points, open paths trimmed at their ends, tessellations |
| `2d/exact.zig`, `2d/exact_tests.zig` | The exact backend: `Backend` over `boolean.zig`, each result edge named after its input edge (was Graven's `lib/topo_exact`, 2026-12-10) |
| `constraint/` | Constraints (was Graven's `lib/constraint`, 2026-12-10; module `zparades_constraint`, made by `constraintModule`): unknowns, the least-change solver and its analysis, dual numbers, expressions as text and their table (the program using zparades reads them: it sets `expr.reader`; Graven compiles them), dimensions as drawn, the geometry and every constraint kind over it, groups |
| `sketch/block.zig` | Sketch blocks (2026-12-10, the owner: block-based construction): `Block` records steps (`rectangle`, `line` by length and angle, `circle`), every number a `Length` or an `Angle`: a plain one, an input (`b.length("w")`, given with `set`), or one a Zig function works out from others (`b.lengthOf(.{w}, half)`; Mnemopyx, 2026-12-23), each step returning a typed reference whose points the next steps use (`plate.corner(.top_right)`, `lever.end()`); `try b.end()` evaluates, makes the sketch with each step's constraints and solves it, `failure()` names the step and the line (`b.at(@src())`). Changing inputs is a block too: after `end`, `set` only records; reading the sketch (`physical`, `where`, `value`, `sync`) works out what the changes reach, gives every dimension its value and solves once, a change it cannot take undone whole (`rejected`), `generation` counting the solves |
| `sketch/` | Parametric sketches (was Graven's `lib/sketch`, 2026-12-10; module `zparades_sketch`, made by `sketchModule`): geometry held by constraints and solved together, composite and library objects, fillets, pieces, wires and faces from a sketch, paths from the builder; `sketch/geom.zig` names the curves and planar operations it uses |
| `sketch/copying.zig`, `sketch/linked.zig`, `sketch/clips.zig` | Copying (2026-12-31): one library puts geometry, with the constraints among it, somewhere else in a sketch or in another, moved, turned or reflected; mirrors, radial copies and pasting all use it, and it finds where copies meet what is there (`copying.joins`, `symmetry.seams`), to be joined. `linked` is a copy of a group that follows it with a place and a turn of its own (three unknowns); explode gives it its own geometry. `clips` keeps what was copied until it is pasted |
| `root.zig` | The module `zparades`: `block`, `rpc`, and everything in `zparades_2d` named again |
| `block.zig` | The library's builder (the owner, 2026-12-10: its interface is Zig, block-oriented): `Block` records operations (path, wire, face, fuse, cut, common in 2D; extrude, cut, sweep in 3D) and hands back lazy references typed by what they make (`Ref(.wire)`, `Ref(.faces)`, `Ref(.solid)`); `try b.end()` runs them, `b.eval(ref)` runs up to one, `b.failure()` names the operation, its source line (`b.at(@src())`) and the engine's reason. Operations are plain data with stable IDs, versions and input hashes: the saved action program for geometry. 3D runs through `Solids`, an engine the caller passes |
| `rpc.zig` | Remote calls (MCP, extensions): wrappers generated at compile time from `block.api` (each parameter filled from the session or from an argument by its type), values on the host behind handles (index + generation), domains checked here only: one shared set, each `Interface` exposing some, each `Session` granted some of those; `block.Binding` names each function and its parameters; `callJson` and `writeTools` serve MCP; scripts' functions (`script/host.zig`) are adapters onto it |
| `2d/tests.zig` | Its tests, with no backend (`zig build test -Dtest-filter=topo`) |
| `occt/bind/spec.zig`, `occt/bind/gen.zig` | The direct-binding generator (2026-12-10): `zig build occt-bind -Dbind` reads, for Linux and Windows, clang's syntax tree of OCCT's headers (`zig c++ -Xclang -ast-dump=json`), its record and vtable layouts and every archive's symbol index, and writes `direct.zig` and `direct.cpp` for what `spec.zig` lists. OCCT 8 specific, not a general C++ binder |
| `occt/direct.zig`, `occt/direct.cpp` | Generated. Classes as their C++ layouts (value classes with fields, others as blocks of their size); methods called by mangled symbol (Itanium ABI: `this` first, hidden return pointer for non-trivial returns), virtual ones through their vtable slot, only inline/implicit ones through a C++ thunk; template members instantiated in direct.cpp and called by symbol. Every throwing call runs in one C++ catch frame that maps the whole Standard_Failure hierarchy (110 classes) to a Zig error set. direct.cpp static_asserts every size, offset, base and triviality; `zparades_occt_check_slots` checks every vtable slot (occt-test) |
| `occt/hooks.zig`, `occt/hooks.cpp` | By hand: what OCCT calls back. Its progress asks a `Stop` (`2d/stop.zig`) whether to go on, and a STEP file's bytes go to a Zig writer (2026-12-24) |
| `occt/rt.zig` | The runtime under direct.zig: `guard` (the catch frame's Zig side), `Handle(T)` (OCCT's intrusive count done in Zig, `Delete()` through the vtable), base casts |
| `occt/solid.zig` | The library's Zig 3D layer over the direct bindings (no C shim since 2026-12-10): wires and faces in a plane, `extrude`, `extrudeFace`, `cut`, `fuse`, `fuseAll`, `common`, `compound`, `translate`, `unify`, `pocket`, `cutFaces` (2D faces on a plane swept along its normal and cut), `sweep` (exact prisms and revolutions along lines and circular arcs, OCCT's pipe otherwise), `edges`, `round`, `roundIn`, `roundAt`, `roundFaces` (fillets and chamfers), `Shape.volume`/`valid`/`box`; `solid.reason(err)` says what a failure meant |
| `occt/read.zig` | Shapes read back as 2D: faces in z = 0 as wires of the library's segments (lines, arcs whole, Béziers), the 2D face booleans with each edge traced through OCCT's history, sections by a plane, `topoFaces` (named topology faces) |
| `occt/mesh.zig`, `occt/doc.zig`, `occt/project.zig` | Meshes (BRepMesh, triangles wound outward, crease edges), a shape's faces described for picking, STEP read; XDE documents of named, coloured parts written as STEP, glTF 2.0 (generator name passed in) and OBJ; projections of 2D faces into solids (first hit, through, single wall, follow the surface) |
| `occt/engine.zig` | OCCT as a block's 3D engine (`Engine.solids()`): every `Solids` entry (extrude of several faces as a compound, cut, fuse, common, translate, sweep, roundIn, roundAt, section, cutFaces, compound, valid, volume, readStep) and face names: `tag`, `faceNames`, `roundFaces` (each solid's faces held with the `FaceName` of the op and role that made them) |
| `occt/names.zig` | Face names through OCCT's history: extrudes and sweeps name their bottom, top and sides (each side by the 2D edge's name it came from, via `Generated`), every later op carries them through `Modified`/`IsDeleted` (unify's history too); faces a fillet makes stay unnamed |
| `occt/backend.zig` | The OCCT side's module root (`zparades_occt`): the 2D `Backend`, sections, cuts, projections and sweeps on topology faces, re-exporting `solid`, `read`, `mesh`, `doc`, `projection`, `Engine` |
| `occt/test.zig` | `zig build occt-test`: all of the above checked against exact volumes and areas, and the OCCT 2D backend against the exact one |
| `build.zig` | The build: the modules, the OCCT side (`zparades_occt`, OCCT linked into it), OCCT resolved (prebuilt archive `occt_<arch>_<os>_<abi>` from `build.zig.zon`, or `-Docct=<prefix>`; its MANIFEST's zig version must match), linking OCCT's toolkits and Windows's system libraries, the tests, the binding generator |
| `scripts/build-occt.sh`, `scripts/package-occt.sh`, `.github/workflows/occt-prebuilt.yml` | OCCT built with zig c++, packaged and published as release archives (above) |

## What it depends on

1. **Nothing of Graven's for its curves** (since 2026-12-07). The basic types, arc lengths and the exact booleans moved here from `lib/geom`, and `geom` now imports topo and re-exports them, so the rest of Graven is unchanged. The module needs only Zig's standard library and, for units, gom4z (2). Fold step 2a (same day): `Contour` is now the named `Wire`, and every boolean carries names (`boolean.Source` and `combineTraced` are gone). Step 2b: `Outline` became `Region` (`wires`, `fill`). Step 2c: native arcs (`Segment.arc`, `curve.Arc`: an ellipse's arc kept whole, centre, conjugate semi-diameters, start angle and sweep, its ends exact); sketches and `Edge.arc` make one arc per arc drawn; the booleans cut arcs as arcs; SVG output still takes them as conics; the OCCT shim takes them whole (`OS_ARC`, built as OCCT circles and ellipses, read back so; 2026-12-08).
2. **gom4z** (the Graven Object Model, MIT; since 2026-12-20), pinned by commit in `build.zig.zon`: constraints and sketches use its classes, typed references, method dispatch and saved form; `2d/units.zig` its units. It depends on nothing itself.
3. **OCCT 8.0.1, as prebuilt static archives** (only the `zparades_occt` module and its test). Named in `build.zig.zon`, made by `scripts/build-occt.sh` and `scripts/package-occt.sh`, published by `.github/workflows/occt-prebuilt.yml`.
4. **Zig 0.17.0 and its libc++.** An archive is tied to the zig that built it (MANIFEST `zig=`).
5. ~~The OCCT test's second backend.~~ Since 2026-12-10 the exact backend is the library's own (`topo.exact`), so `occt/test.zig` needs nothing of Graven's (its STEP-in-a-block check reads the STEP file it wrote, not one of Graven's examples).
6. ~~Two small Graven-isms in the shim.~~ The shim is gone (2026-12-10); glTF's generator name is the caller's.

Nothing else: no Graven document model, fonts, platform layer or GUI.

## History: the split from Graven (2026-12-10)

The owner, 2026-12-10: the library is **zparades** (Zig PARAmetric DESign): a Zig library for parameterized models of 2D and 3D geometry, driven by propagation and constraints (not the same thing as CadQuery or build123d, which build 3D geometry in Python). Done as planned below.

1. **In Graven first.** `lib/topo` became `lib/zparades`; its modules `zparades` (was `graven_topo`), `zparades_constraint`, `zparades_sketch` (were `graven_constraint`, `graven_sketch`), `zparades_occt` (was `graven_occt`). Graven's code keeps its local names (`const topo = @import("zparades")`).
2. **Graven-isms out.** Comments that speak of Graven; the generated bindings' symbol prefix `graven_occt_` becomes `zparades_occt_` (regenerated, `zig build occt-bind -Dbind`); the "What in Graven uses it" table moves to Graven's docs.
3. **Its own build.** `build.zig` stands alone: its own `build.zig.zon` (`.name = .zparades`, the OCCT archives `occt_<arch>_<os>_<abi>` move there from Graven's), the same steps (`test`, `occt-test`, `occt-bind`), the options it takes now (`-Docct=<prefix>`). The OCCT scripts (`scripts/build-occt.sh`, `package-occt.sh`) and the `occt-prebuilt` workflow move with it; its releases publish the archives.
4. **History kept.** The repository is made from Graven's history of the library's files, including where they lived before (`lib/zparades`, `lib/topo_exact`, `lib/constraint`, `lib/sketch`, the parts of `lib/geom` that moved), with `git filter-repo` (`--path` for each, `--path-rename` onto the new root). `git subtree split` would keep only the history under the final folder.
5. **Graven takes it as a dependency.** Graven's `build.zig.zon` names zparades by commit (`git+https://github.com/Mnemopyx/zparades#<commit>`, fetched in a cloud session by Graven's `scripts/zig-prefetch.py`, since Zig cannot fetch through the cloud proxy); `build.zig` gets the modules from `b.dependency("zparades", …)` and passes `-Docct` through; Graven's `build.zig.zon` names no OCCT. For work on both at once: `zig build --fork=../zparades` (Zig's own override of a dependency by a local folder), with both repositories in the session.
6. **Licence.** LGPL-3.0-or-later, as Graven's `lib/` is today.

What stays in Graven: `lib/geom` (snapping, spring chains, the stroke font, MSDF), `bridge/occt` (graven-fab, the 3D views, Wasm extensions' geometry), the document model and the apps.

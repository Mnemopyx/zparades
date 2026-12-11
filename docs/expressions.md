# Expressions: one graph, one bytecode, many source formats, all at run time

Decided by the owner on 2026-12-11. zparades' expressions have no formula strings at their core. Each source format lowers to one expression graph. The graph lowers to a flat bytecode, and a labeled-switch loop runs it.

Everything happens at run time. Users enter new formulas and new parameters, and edit existing ones, while the program runs. Each edit is lowered incrementally. A changed input recomputes only the instructions that depend on it, and every other slot keeps its value. Nothing is done with Zig's comptime except the evaluation machinery itself: one handler per operation in the dispatch loop.

## Who uses it

- **zparades users**, for parameterization. Sketch blocks (`sketch/block.zig`) take expressions for every dimension.
- **Graven, for geometric parameterization**, through zparades.
- **Graven, for sheet formulas.** Cells are parameters and formulas are assignments. Recalculation is dependent re-evaluation: an edit recomputes only the cells that read the edited cell, directly or through others.

**Its own library later (the owner, 2026-12-11).** Runtime expression evaluation for Zig will probably become a library of its own, used by zparades and by Graven. `src/expression.zig` therefore depends on `std` only, with nothing from zparades or geometry, so it can move out as it is.

## Layers

1. **Source formats.** Each one lowers to the same graph and nothing else:
   - the Zig builder: `e.param("w")`, `w.value()`, `h.assign(e.div(w.value(), 2))`, `e.sqrt(…)` (built);
   - Excel-style formula syntax for sheets (`=A1*2`, `SUM(B1:B4)`, `IF(…)`), to come;
   - other syntaxes, to come. Graven's sketch text expressions (`constraint/expr.zig`) would move here;
   - a saved program, where the graph is plain data (nodes by index, parameters by name), to come.
2. **Graph (`Builder`).** It is append-only.
   - Nodes are numbers, parameter reads and operations. A parameter is a named representation, never a live value.
   - Each parameter holds its current assignment, or none, which makes it an input.
   - Run-time edits: `p.reassign(e)` (a new or edited formula), `p.unassign()` (the parameter becomes an input and keeps its last value), and new parameters at any time.
   - An edit that would make a formula read itself is refused with `error.Cycle`, and nothing changes. The check walks the new expression and the assignments it reads.
   - Edits are logged, so the program knows what changed.
3. **Lowering (`Program.lower`).** It runs at run time and is incremental. Each call lowers only what the builder gained or changed since the last call:
   - each new operation node becomes an instruction writing its own slot;
   - a number gets a slot holding it;
   - a parameter read uses the parameter's slot;
   - each assignment becomes one `copy` instruction into the parameter's slot, and editing the assignment re-points that copy;
   - per slot, the program keeps the instructions that read it. This is the whole dependency structure. Edits patch it and nothing rebuilds it.
4. **Run.**
   - `set(param, v)` and every added or edited instruction mark where a change starts.
   - `run()` follows readers from there, depth first (a cycle refused), and reverses the finishing order. That puts every reached instruction after its operands.
   - It then executes only those instructions with `dispatch: switch (in.op) { inline else => … continue :dispatch next.op }`. There is one handler per operation, each with its own jump to the next.
   - The cost is proportional to what changed, not to the program's size.
   - A failure, such as an operation outside its domain, leaves everything reached marked to run again.

## Measured

Instructions run after each kind of edit:

| Edit | Instructions run |
|---|---|
| Adding a parameter and its formula | only the new instructions (2) |
| Editing a formula | the new formula's instructions plus everything downstream |
| `examples/sketch-sdl`: changing the angle | 0 of 6 (no formula reads `a`; its value goes straight to the angle dimension) |
| `examples/sketch-sdl`: changing the width | 6 of 6 |

## Next steps

- **Types beyond `f64` (the owner, 2026-12-11).** Sheets need text, booleans, errors as values (`#DIV/0!`, `#REF!`), ranges and arrays, and geometry wants units, points and vectors. Slots become typed: either a tagged `Value`, or typed slot arrays with operations chosen by type when lowered. Errors become values that flow on rather than stopping a run.
- **Functions with many arguments** (`SUM`, `IF`, lookups), and ranges as dependency edges to many cells, without one edge per cell.
- **Compaction.** An edited formula leaves its old nodes behind, still readers of their inputs. Reference counts drop unreachable instructions from the reader lists, and slots are reused.
- **Fused operations** made at comptime (a parameter read plus add, multiply by a constant), and `@Vector` lanes to evaluate many parameter sets at once (sweeps, end-stop searches).
- **Errors** should say which instruction, and so which node and which source span, went out of domain.
- **Moving it to its own repository** when the owner decides. Nothing in it depends on zparades.

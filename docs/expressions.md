# Expressions: one graph, one bytecode, many source formats

Decided by the owner on 2026-12-11. zparades' expressions have no formula strings at their core. Each source format lowers to one expression graph, the graph compiles to a flat bytecode, and a labeled-switch loop runs it. Dependency analysis means that changing one input recomputes only the instructions that depend on it.

## Who uses it

- **Parametric geometry in zparades.** Sketch blocks (`sketch/block.zig`) take expressions for every dimension. Graven uses this through zparades.
- **Formulas in Graven's sheets.** Cells are parameters and formulas are assignments. Recalculation is dependent re-evaluation: a cell edit recomputes only the cells that read it, directly or through others.

## Layers

1. **Source formats.** Each one lowers to the same graph and nothing else:
   - the Zig builder: `e.param("w")`, `w.value()`, `h.assign(e.div(w.value(), 2))`, `e.sqrt(…)` (built, in `expression.zig`);
   - Excel-style formula syntax for sheets (`=A1*2`, `SUM(B1:B4)`, `IF(…)`), to come;
   - other syntaxes as needed, to come. Graven's sketch text expressions (`constraint/expr.zig`) would move here;
   - a saved program, where the graph is plain data (nodes by index, parameters by name), to come.
2. **Graph (`Builder`).** Nodes are numbers, parameter reads and operations. Assignments are kept beside the nodes. A parameter is a named representation, never a live value. A parameter with no assignment is an input.
3. **Compile (`Program.compile`).**
   - The graph is walked depth first, so every instruction's operands come before it. Assignments are ordered by what they read, whatever order they were recorded in. A cycle is refused.
   - Numbers fill their slots when compiled.
   - A parameter read shares the slot of what gives the parameter its value, either its assignment's expression or the input's own slot. So an assignment costs nothing at run time.
   - The result is `[]Inst{op, dst, x, y}` over one `[]f64` of slots.
4. **Dependency analysis, done once at compile time.** For each input, the instructions it reaches through readers of slots, sorted into program order.
5. **Run.**
   - `set(param, v)` marks an input changed. Setting the value it already has marks nothing.
   - `run()` merges the dependents of the changed inputs (a bitset over the instructions) and executes only those, in program order.
   - `runAll()` executes everything.
   - The loop is `dispatch: switch (in.op) { inline else => … continue :dispatch next.op }`. There is one handler per operation, each with its own indirect jump to the next handler, and the operation is comptime-known inside each handler.

## Measured in the example

In `examples/sketch-sdl` the program has 5 instructions.

| Change | Instructions recomputed |
|---|---|
| The angle `a` | 0 of 5 (no expression reads `a`; its value goes straight to the angle dimension) |
| The width `w` | 5 of 5 |

## Next steps

- **Sheets need more than numbers.** Strings, booleans, errors as values (`#DIV/0!`, `#REF!`), ranges, and functions with many arguments (`SUM`, `IF`, lookups). Values become a tagged slot, or typed slot arrays, with ops by type. Ranges are dependency edges to many cells.
- **Units** (`units.zig`) carried through or checked at compile time.
- **Structural edits.** Today a new formula means compiling again. For sheets, editing one formula should recompile only its part and patch the dependency lists. One program per sheet, or per connected component, keeps this cheap.
- **Fused operations** stamped out at comptime (a parameter read plus add, multiply by a constant), and `@Vector` lanes to evaluate many parameter sets at once (sweeps, end-stop searches).
- **Errors** should say which instruction, and therefore which node and which source span, went out of domain.

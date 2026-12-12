# zliveval: live values, live evaluation

The name was chosen by Mnemopyx on 2026-12-11. It covers both live values and live evaluation. One graph and one bytecode take many source formats, all at run time.

Decided by Mnemopyx on 2026-12-11. zparades' expressions have no formula strings at their core. Each source format lowers to one expression graph. The graph lowers to a flat bytecode, and a labeled-switch loop runs it.

Everything happens at run time. Users enter new formulas and new parameters, and edit existing ones, while the program runs. Each edit is lowered incrementally. A changed input recomputes only the instructions that depend on it, and every other slot keeps its value. Nothing is done with Zig's comptime except the evaluation machinery itself: one handler per operation in the dispatch loop.

## Who uses it

- **zparades users**, for parameterization. Sketch blocks (`sketch/block.zig`) take expressions for every dimension.
- **Graven, for geometric parameterization**, through zparades.
- **Graven, for sheet formulas.** Cells are parameters and formulas are assignments. Recalculation is dependent re-evaluation: an edit recomputes only the cells that read the edited cell, directly or through others.

**Its own library later (Mnemopyx, 2026-12-11).** Runtime expression evaluation for Zig will probably become a library of its own, used by zparades and by Graven. `src/zliveval/` (module `zliveval`, re-exported by zparades as `zparades.zliveval`) therefore depends on `std` only, with nothing from zparades or geometry, so it can move out as it is.

## Layers

1. **Source formats.** Each one lowers to the same graph and nothing else:
   - the Zig builder: `e.param("w")`, `w.value()`, `h.assign(e.div(w.value(), 2))`, `e.sqrt(…)` (built);
   - formula text (`zliveval.text`, built 2026-12-11): spreadsheet-like, with an optional leading `=`, numbers, "text", names (dotted ones too), + - * / ^, comparisons, TRUE and FALSE, and functions including IF, AND, OR, NOT, SUM, AVERAGE, COUNT, PRODUCT, MIN, MAX, ATAN2, POW and MOD. zparades' sketch expressions and parameters (`constraint/expr.zig`, `Sketch.evalExpr`, `applyExpressions`) now parse with it and evaluate in zliveval, with one program per sketch for all its parameters and dimensions. Ranges written as `A1:B4` come with Graven's sheet formulas;
   - other syntaxes, to come;
   - a saved program (`Builder.save`, `Builder.load`, built 2026-12-12): the graph as plain data, parameters by name or by reference, only the nodes the assignments reach. Formulas are kept as this, never as text.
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

## Types (Mnemopyx, 2026-12-11)

Built, as approved:

- **Inferred while building.** Every node gets a type when it is built: number, length, angle, boolean, text, `any` (known only from the value, such as an untyped parameter or a sheet cell), or `invalid`. Parameters can be typed (`b.length("w")`, `b.angle("a")`, `b.number("n")`) or untyped (`b.param("A1")`). Literals are `b.len(5)`, `b.deg(30)`, `b.text("3")` and `b.boolean(true)`.
- **Structural mismatches are refused at the edit, like a cycle.** These are mismatches no value could fix: a length plus an angle, a length where an angle is needed, or a formula whose type is not its parameter's. The node's type is `invalid`, `reassign` returns `error.TypeMismatch`, and nothing changes (building code's `assign` keeps it as the builder's failure). A sketch block refuses a length where a line's angle is needed and names the step.
- **Problems that depend on the value become error values.** Division by zero, text that is not a number, the square root of a negative, and a length meeting an angle at run time all become `#DIV/0!`, `#VALUE!` or `#NUM!`. These are carried through the slots and passed on by whatever reads them. They never fail a run, and they recover when the input does. A sketch block treats an error value reaching a dimension as a rejected change.
- **Typed opcodes when the types are known at lowering, generic ones otherwise.**
  - A typed opcode is plain `f64` arithmetic with its result tag fixed. Its only check is passing on an error value read from an operand.
  - A generic opcode (`g_add` …) dispatches on the values' tags at run time: it passes errors on, coerces text and booleans to numbers, and applies the lenient type rules.
  - Quickening is to come: rewriting a generic opcode in place once its slots' types settle.
- **Each front end sets the policy.**
  - `strict` (geometry; sketch blocks use it): `any` is refused and units are exact.
  - `lenient` (sheets): `any` is allowed, a plain number takes a unit where one is needed, and text "3" coerces to 3 and true to 1.
- **Slots** are `{ n: f64, tag, aux }`. `aux` holds a text's index or an error's kind.

## Comparisons, IF, ranges, quickening, clearing (built 2026-12-11)

- **Comparisons and logic.**
  - `eq`, `ne`, `lt`, `le`, `gt`, `ge`, `and_`, `or_` and `not` give booleans.
  - Text compares with text, ignoring case.
  - Numbers compare with numbers of the same unit; a plain number goes with any unit when lenient.
  - Kinds that differ are unequal, and ordering them gives `#VALUE!`.
  - Strict refuses a length compared with an angle.
- **IF (`cond(c, a, b)`).** It is one `select` opcode that copies the chosen branch's slot, so text and booleans pass through.
  - Strict needs a boolean condition and branches of one type.
  - Lenient takes a number as a truth, and branches of different kinds give `any`.
  - Both branches are kept computed, which is eager; lazy branches are to come.
- **Ranges (`sum`, `product`, `minOf`, `maxOf`, `average`, `count`).**
  - These are n-ary reductions over a list of expressions. A sheet's `A1:A4` is the list of its cells' values.
  - Each is one opcode reading its operand slots from an argument list.
  - Text and booleans in a range are skipped, as a spreadsheet does, and the first error value is passed on.
  - Units must agree, or the result is `#VALUE!` at run time (refused at build time when strict). `average` of nothing is `#DIV/0!`.
  - A range still has one reader edge per cell; range-shaped dependency edges come with the sheet front end.
- **Quickening.**
  - A generic opcode whose operands turn out plain (numbers, lengths, angles, booleans) rewrites itself in place, during the run, into the typed opcode for those tags (`quickened` counts these).
  - Each typed opcode checks the tags it was made for. If a cell becomes text, the op rewrites itself back to generic and computes generically (`deopts`).
  - A comparison or logic op is quickened only when both operands are of one kind.
- **Clearing stale instructions.**
  - When an edit replaces or drops a formula, or a formula is refused, its nodes are looked at highest first. Each one nothing reads any more is cleared: taken out of the reader lists so it never runs again.
  - A cleared node used again by a later formula is lowered again.
  - `keep(e)` protects an expression the caller reads that an edited formula also used.
  - When cleared instructions are more than half the code, it is compacted (renumbered).
  - A formula edited 40 times keeps the program the size of one.

## References and providers (Mnemopyx, 2026-12-12)

Decided with Mnemopyx: a formula is kept as bytecode whose reads name cells by ID, never by address. Formula text is only a way to enter and show one. The client (Graven's `lib/core`, a grid of sheets) depends on zliveval and never the reverse: zliveval knows nothing of rows, columns or positions. Behaviour follows Excel's; the model only changes what it costs.

- **`Ref`** is an opaque 64-bit handle a provider gives meaning to: a cell, a range, a whole row or column. It names the thing, not its position, so it stays valid while the thing moves.
- **`Provider`** is a table of functions the client registers on a builder (`b.provider`), copied by each program when it lowers:
  - `resolve`: the reference at the start of some text (`A1`, `$B$2`, `A1:C9`, `B:D`, a sheet name before it …), the longest match, with its `$` flags;
  - `print`: a reference's text now (current address, `$` as written);
  - `typeOf`, `read`, `write`: a reference's type, its value now, and a formula's new value for it;
  - `isRange`, `extent`, `items`: a range's shape and the cells it covers now;
  - `covering`: the ranges zliveval watches (`watch`) that hold a changed cell;
  - `step`: the cell a number of rows and columns away by position now (OFFSET, INDEX).
- **A cell is a parameter keyed by its reference** (`b.ref(r)`), not by a name; `b.refValue(r, flags)` reads it, keeping how it was written (`RefFlags`: `$` on the column and the row, and on a range's second corner). A cell with no formula is an input whose value the provider gives when lowered, and `Program.setRef(b, r, v)` when it changes.
- **A range is one dependency edge, not one per cell** (`b.range(r, flags)`, an item of a reduction or INDEX's first argument). A reduction over ranges registers once per range; when a cell changes, the provider says which watched ranges hold it now (`covering`) and only their readers run. Inserting rows inside a range grows it with no edge changed.
- **Lookups** (`b.index`, `b.offset`, `b.indirect`; INDEX, OFFSET, INDIRECT in formula text) find their cell when they run, through `step` and `resolve`, and keep the cell they reached as a dynamic dependency edge, replaced each run. They are not volatile: an edit elsewhere does not run them. A lookup that reached another cell runs again, ordered by its new edge. Off the grid or out of its range: `#REF!` (a new error value, also what a reference to a deleted cell reads).
- **Moved content** (cut and paste, drag): `b.retarget(from, to)` makes every reference to `from` name `to`, `$` or not, with no formula rewritten. References already naming `to` stay on it and read the moved value. `RefFlags.named` keeps that a reference was written by row and column names, so it prints by the names it has now.
- **Structural edits** (rows or columns inserted, deleted or moved; cells moved): the client calls `Program.structural()`, and every reduction over ranges and every lookup runs again. Single references need nothing: they name cells, not positions.
- **Cycles** through ranges are refused at the edit, like any other (`reassign` asks the provider for a range's cells).
- **Printing** (`text.print`): the graph back as formula text, operators by precedence, functions in capitals, references as the provider prints them now. A row inserted above A3 makes `=A3*2` print as `A4*2`; a deleted one as `#REF!*2`.

`src/zliveval/test_grid.zig` is a small grid provider for the tests (tracks with IDs, A1 addresses, interned ranges): what `lib/core` does at scale, at its simplest. The tests check the Excel behaviour on it: a range growing when a row is inserted inside it, references following their cells, INDEX and OFFSET counting by current position, INDIRECT staying positional, `#REF!` after a delete, and only the sum over a range and the lookup that reached a cell running when that cell changes.

## Measured

Instructions run after each kind of edit:

| Edit | Instructions run |
|---|---|
| Adding a parameter and its formula | only the new instructions (2) |
| Editing a formula | the new formula's instructions plus everything downstream |
| `examples/sketch-sdl`: changing the angle | 0 of 6 (no formula reads `a`; its value goes straight to the angle dimension) |
| `examples/sketch-sdl`: changing the width | 6 of 6 |

## Next steps

- **Graven's provider** (`lib/core`, stage 2): a counted B+ tree per axis, cells keyed by ID, the range index `covering` answers in O(log n), step/edge/find; then sheets onto it (stage 3), formulas saved as programs.
- **Copying with `$` flags:** a copied formula's references re-resolved at the destination, shifted where relative (the clipboard carries text; the flags are kept for this).
- **Volatile functions** (NOW, TODAY, RAND): run on every `run`.

- **More types:** arrays (sheets), points and vectors (geometry), text-producing operations (concatenation), lazy IF branches, lookups, range-shaped dependency edges, and more units (`units.zig`: areas, compound units).
- **Fused operations** made at comptime (a parameter read plus add, multiply by a constant), and `@Vector` lanes to evaluate many parameter sets at once (sweeps, end-stop searches).
- **Errors** should say which instruction, and so which node and which source span, went out of domain.
- **Moving it to its own repository** when Mnemopyx decides. Nothing in it depends on zparades.

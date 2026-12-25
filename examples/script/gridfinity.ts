// A Gridfinity bin, its size in cells and units of height:
// zparades gridfinity.ts x=2 y=1 units=3 -o bin.step
import { $prop, $derived, mm, deg, Length } from "gom4z";
import { Line, Outline, Part, Sketch, Solid, Wire, direction, fix, length, level, upright } from "zparades";

const cell = 42 * mm;
const unit = 7 * mm;
const gap = 0.5 * mm;        // between two bins
const corner = 3.75 * mm;    // the bin's corner radius
const foot = 35.6 * mm;      // across the flat bottom of a cell's foot

/// The step round a foot, which sits in the grid: 45°, straight, 45°.
@gom class FootStep extends Sketch {
  low: Length = $prop(0.8 * mm);
  rise: Length = $prop(1.8 * mm);
  height: Length = $prop(4.75 * mm);

  first: Line = new Line();
  wall: Line = new Line();
  second: Line = new Line();
  top: Line = new Line();
  inner: Line = new Line();
  edge: Outline = this.path(0, 0).lineTo(1, 1, this.first).lineTo(1, 3, this.wall)
    .lineTo(3, 5, this.second).lineTo(0, 5, this.top).close(this.inner);

  hold(): void {
    fix(this.first.start, 0, 0);
    direction(this.first, 45 * deg);
    length(this.first, this.low * Math.SQRT2);
    upright(this.wall);
    length(this.wall, this.rise);
    direction(this.second, 45 * deg);
    level(this.top);
    upright(this.inner);
    length(this.inner, this.height);
  }
}

/// The lip another bin's feet stand in, from the bin's outside inwards.
@gom class LipStep extends Sketch {
  height: Length = $prop(4.4 * mm);
  bevel: Length = $prop(0.7 * mm);
  rise: Length = $prop(1.8 * mm);

  outside: Line = new Line();
  upper: Line = new Line();
  wall: Line = new Line();
  lower: Line = new Line();
  base: Line = new Line();
  edge: Outline = this.path(0, 0).lineTo(0, 4, this.outside).lineTo(-1, 3, this.upper)
    .lineTo(-1, 2, this.wall).lineTo(-3, 0, this.lower).close(this.base);

  hold(): void {
    fix(this.outside.start, 0, 0);
    upright(this.outside);
    length(this.outside, this.height);
    direction(this.upper, 225 * deg);
    length(this.upper, this.bevel * Math.SQRT2);
    upright(this.wall);
    length(this.wall, this.rise);
    direction(this.lower, 225 * deg);
    level(this.base);
  }
}

@gom export class Bin extends Part {
  x: i32 = $prop(2, 1, 8);
  y: i32 = $prop(1, 1, 8);
  units: i32 = $prop(3, 2, 20);
  wall: Length = $prop(1.2 * mm, 0.6 * mm, 3 * mm);
  floor: Length = $prop(1.2 * mm, 0.6 * mm);
  round: Length = $prop(2 * mm, 0 * mm);   // along the floor, inside
  lip: bool = $prop(true);

  step: FootStep = new FootStep();
  rim: LipStep = new LipStep();

  wide: Length = $derived(cell * this.x - gap);
  deep: Length = $derived(cell * this.y - gap);
  top: Length = $derived(unit * this.units);

  oneFoot: Solid = $derived(this.makeFoot());
  feet: Solid = $derived(this.makeFeet());
  solid: Solid = $derived(this.makeBin());

  private makeFoot(): Solid {
    const round = Wire.roundRect(foot, foot, 0.8 * mm);
    return this.step.face.sweep(round) + round.face().extrude(this.step.height);
  }
  private makeFeet(): Solid {
    let all: Solid | null = null;
    for (let i = 0; i < this.x; i++) for (let j = 0; j < this.y; j++) {
      const one = this.oneFoot.moved(cell * (i - (this.x - 1) / 2.0), cell * (j - (this.y - 1) / 2.0));
      all = all ? all + one : one;
    }
    return all!;
  }
  private makeBin(): Solid {
    const from = this.step.height, wall = this.wall;
    const outside = Wire.roundRect(this.wide, this.deep, corner);
    let inside = Wire.roundRect(this.wide - 2 * wall, this.deep - 2 * wall, corner - wall)
      .face().extrude(from + this.floor, this.top + 1 * mm);
    if (this.round > 0) inside = inside.edgesAt(from + this.floor).fillet(this.round);
    let bin = this.feet + outside.face().extrude(from, this.top) - inside;
    if (this.lip) bin = bin + this.rim.face.sweep(outside).moved(0, 0, this.top);
    return bin;
  }
}

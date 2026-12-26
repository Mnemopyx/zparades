// A mounting plate made of ready-made shapes: a nut's pocket, a ring of
// screws, a slot and a grid of vents.
// zparades composites.ts face.sides=8 face.screws=6 -o mount.step
import { $prop, $derived, mm, deg, Length, Angle } from "gom4z";
import {
  Part, Path, PolarArray, RectArray, RegularPolygon, RoundRect, Sketch, Slot, Solid,
  columns, direction, distance, fix, length, level, radius, sides, size,
} from "zparades";

@gom class MountFace extends Sketch {
  width: Length = $prop(90 * mm, 70 * mm);
  height: Length = $prop(60 * mm, 50 * mm);
  sides: i32 = $prop(6, 3, 12);
  screws: i32 = $prop(8, 3, 16);
  turn: Angle = $prop(30 * deg);

  edge: RoundRect = this.roundRect(0, 0, 90, 60, 5);
  nut: RegularPolygon = this.polygon(-15, 0, 9, 6);
  ring: PolarArray = this.polarArray(-15, 0, 18, 8);
  grip: Slot = this.slot(18, 22, 26, 22, 2);
  vents: RectArray = this.rectArray(24, -4, 24, 32, 3, 4);

  hold(): void {
    fix(this.edge.centre, 0, 0);
    size(this.edge, this.width, this.height);
    radius(this.edge, 5 * mm);

    sides(this.nut, this.sides);
    distance(this.nut.centre, this.edge.left, this.height / 2);
    level(this.nut.centre, this.edge.centre);
    radius(this.nut.within, 8 * mm); // half of what a spanner measures
    level(this.nut.side(0));

    columns(this.ring, this.screws);
    fix(this.ring.centre, this.height / 2 - this.width / 2, 0);
    length(this.ring.ray(0), this.height / 2 - 10 * mm);
    direction(this.ring.ray(0), 90 * deg);

    distance(this.grip.start, this.edge.right, 28 * mm);
    distance(this.grip.start, this.edge.top, 12 * mm);
    length(this.grip, 8 * mm);
    radius(this.grip, 2 * mm);
    direction(this.grip, this.turn);

    size(this.vents, 24 * mm, this.height - 28 * mm);
    distance(this.vents.topRight, this.edge.right, 8 * mm);
    distance(this.vents.bottomRight, this.edge.bottom, 8 * mm);
  }
}

@gom export class Mount extends Part {
  face: MountFace = new MountFace();
  thick: Length = $prop(5 * mm, 1 * mm);

  solid: Solid = $derived(this.make());

  private make(): Solid {
    const f = this.face, low = -1 * mm, high = this.thick + 1 * mm;
    let made = f.edge.extrude(this.thick) - f.nut.extrude(this.thick / 2, high) - f.grip.extrude(low, high);
    const screw = Path.new(-1.5, 0).arcAbout(0, 0, 1.5, 0).arcAbout(0, 0, -1.5, 0).close().extrude(low, high);
    for (let i = 0; i < f.screws; i++) {
      const at = f.ring.ray(i).end;
      made = made - screw.moved(at.x, at.y);
    }
    const vent = Path.new(-2.5, -2.5).lineTo(2.5, -2.5).lineTo(2.5, 2.5).lineTo(-2.5, 2.5).close().extrude(low, high);
    for (let i = 0; i < f.vents.columns; i++) for (let j = 0; j < f.vents.rows; j++) {
      const at = f.vents.cell(i, j);
      made = made - vent.moved(at.x, at.y);
    }
    return made;
  }
}

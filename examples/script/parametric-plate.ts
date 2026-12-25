// A plate with a hole, following its parameters:
// zparades parametric-plate.ts outline.width=80mm thick=0.25in -o plate.step
import { $prop, $derived, mm, Length } from "gom4z";
import { Axis, Circle, Line, Outline, Part, Sketch, Solid, distance, fix, length, level, radius, upright } from "zparades";

@gom class Profile extends Sketch {
  width: Length = $prop(60 * mm, 20 * mm, 200 * mm);
  height: Length = $prop(40 * mm, 20 * mm);
  bore: Length = $prop(8 * mm, 1 * mm);
  margin: Length = $derived(this.bore / 2 + 8 * mm);

  // Drawn roughly. Each line is filled in by its step.
  bottom: Line = new Line();
  right: Line = new Line();
  top: Line = new Line();
  left: Line = new Line();
  edge: Outline = this.path(0, 0)
    .lineTo(60, 0, this.bottom).lineTo(60, 40, this.right).lineTo(0, 40, this.top).close(this.left);
  hole: Circle = this.circle(15, 20, 4);

  // Then held.
  hold(): void {
    fix(this.bottom.start, 0, 0);
    level(this.bottom);
    level(this.top);
    upright(this.left);
    upright(this.right);
    length(this.bottom, this.width);
    length(this.right, this.height);
    radius(this.hole, this.bore / 2);
    distance(this.hole.centre, this.left, this.margin);
    distance(this.hole.centre, this.bottom, this.height / 2);
  }
}

@gom export class Plate extends Part {
  outline: Profile = new Profile();
  thick: Length = $prop(5 * mm, 0.5 * mm);
  round: Length = $prop(4 * mm);
  solid: Solid = $derived(this.outline.face.extrude(this.thick).edges(Axis.Z).fillet(this.round));
}

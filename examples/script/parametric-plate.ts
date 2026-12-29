// A plate with a hole, following its parameters:
// zparades parametric-plate.ts outline.width=80mm thick=0.25in -o plate.step
import { $prop, $derived, mm, Length } from "gom4z";
import { Axis, Hole, Part, Point, Rect, Sketch, Solid, distance, fix, size } from "zparades";

@reflect class Profile extends Sketch {
  width: Length = $prop(60 * mm, 20 * mm, 200 * mm);
  height: Length = $prop(40 * mm, 20 * mm);
  bore: Length = $prop(8 * mm, 1 * mm);
  margin: Length = $derived(this.bore / 2 + 8 * mm);

  // Drawn roughly, about a middle.
  edge: Rect = this.rect(30, 20, 60, 40);
  mount: Point = this.point(15, 20); // where the hole goes

  // Then held.
  hold(): void {
    fix(this.edge.bottomLeft, 0, 0);
    size(this.edge, this.width, this.height);
    distance(this.mount, this.edge.left, this.margin);
    distance(this.mount, this.edge.bottom, this.height / 2);
  }
}

@reflect export class Plate extends Part {
  outline: Profile = new Profile();
  thick: Length = $prop(5 * mm, 0.5 * mm);
  round: Length = $prop(4 * mm);
  solid: Solid = $derived(this.outline.edge.extrude(this.thick).edges(Axis.Z).fillet(this.round)
    .hole(this.outline.mount, Hole.through(this.outline.bore)));
}

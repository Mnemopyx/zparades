// A hinge that opens: two leaves that turn on one pin.
// zparades hinge.ts open=120deg -o hinge.step
import { $prop, $derived, mm, deg, Length, Angle } from "gom4z";
import { Hole, Part, Ray, Rect, Sketch, Solid, fix, size } from "zparades";

/// The section of a leaf, beside the pin, which is at (0, 0): its top is
/// level with the top of the barrel.
@reflect class LeafSection extends Sketch {
  wide: Length = $prop(30 * mm, 10 * mm);
  thick: Length = $prop(3 * mm, 1 * mm);
  barrel: Length = $prop(5 * mm, 2 * mm); // its radius

  plate: Rect = this.rect(15, 3.5, 30, 3);

  hold(): void {
    size(this.plate, this.wide, this.thick);
    fix(this.plate.topLeft, 0, this.barrel);
  }
}

@reflect export class Hinge extends Part {
  leaf: LeafSection = new LeafSection();
  open: Angle = $prop(180 * deg, 0 * deg, 180 * deg);
  long: Length = $prop(60 * mm, 10 * mm);
  knuckles: i32 = $prop(5, 3, 15);
  pin: Length = $prop(2 * mm, 0.5 * mm); // its radius
  play: Length = $prop(0.2 * mm, 0 * mm); // between what turns

  // The left leaf is made as the right one is, and turned over end for end;
  // the right one swings away from their tops.
  left: Solid = $derived(this.makeLeaf((this.knuckles + 1) % 2)
    .turned(new Ray(0, 0, this.long as f64 / 2, 0, 1, 0), 180 * deg));
  right: Solid = $derived(this.makeLeaf(1).turned(this.axis(), this.open - 180 * deg));
  rod: Solid = $derived(Solid.rod(this.axis(), 2 * this.pin, this.long));

  /// What it all turns on.
  private axis(): Ray { return new Ray(0, 0, 0, 0, 0, 1); }

  /// A leaf with every other knuckle, cut away round the other's.
  private makeLeaf(first: i32): Solid {
    const each = this.long / this.knuckles, half = this.play / 2;
    const round = 2 * this.leaf.barrel;
    let leaf = this.leaf.plate.extrude(this.long);
    for (let i = 0; i < this.knuckles; i++) {
      const at = this.axis().on(each * i);
      if (i % 2 == first) leaf = leaf + Solid.rod(at.on(half), round, each - this.play);
      else leaf = leaf - Solid.rod(at.on(-half), round + 2 * this.play, each + this.play);
    }
    return leaf.hole(this.axis(), Hole.through(2 * this.pin).loose(this.play));
  }
}

// A hinge that opens: two leaves that turn on one pin.
// zparades hinge.ts side.open=120deg -o hinge.step
import { $prop, $derived, mm, deg, Length, Angle } from "gom4z";
import { Circle, Part, Rect, Sketch, Solid, direction, fix, on, radius, size, tangent } from "zparades";

/// The hinge seen along its pin, which is at (0, 0). Each leaf lies against
/// the barrel; the left one stays, and the right one turns.
@gom class Side extends Sketch {
  open: Angle = $prop(180 * deg, 0 * deg, 180 * deg);
  wide: Length = $prop(30 * mm, 10 * mm);
  thick: Length = $prop(3 * mm, 1 * mm);
  barrel: Length = $prop(5 * mm, 2 * mm); // its radius
  pin: Length = $prop(2 * mm, 0.5 * mm);  // its radius
  play: Length = $prop(0.2 * mm, 0 * mm);

  round: Circle = this.circle(0, 0, 5);
  bore: Circle = this.circle(0, 0, 2.2);
  rod: Circle = this.circle(0, 0, 2);
  // What the other leaf must keep clear of.
  clear: Circle = this.circle(0, 0, 5.2);

  a: Rect = this.rect(-15, 3.5, 30, 3);
  b: Rect = this.rect(15, 3.5, 30, 3).turning();

  hold(): void {
    const middle = this.round.centre;
    fix(middle, 0, 0);
    fix(this.bore.centre, 0, 0);
    fix(this.rod.centre, 0, 0);
    fix(this.clear.centre, 0, 0);
    radius(this.round, this.barrel);
    radius(this.bore, this.pin + this.play);
    radius(this.rod, this.pin);
    radius(this.clear, this.barrel + this.play);

    // A leaf starts beside the pin, its top touching the barrel.
    size(this.a, this.wide, this.thick);
    tangent(this.a.top, this.round);
    on(middle, this.a.right);
    size(this.b, this.wide, this.thick);
    tangent(this.b.top, this.round);
    on(middle, this.b.left);
    direction(this.b.bottom, this.open - 180 * deg); // it swings away from their tops
  }
}

@gom export class Hinge extends Part {
  side: Side = new Side();
  long: Length = $prop(60 * mm, 10 * mm);
  knuckles: i32 = $prop(5, 3, 15);

  left: Solid = $derived(this.leaf(this.side.a, 0));
  right: Solid = $derived(this.leaf(this.side.b, 1));
  rod: Solid = $derived(this.side.rod.face.extrude(this.long));

  /// A leaf with every other knuckle, cut away round the other's.
  private leaf(plate: Rect, first: i32): Solid {
    const s = this.side, each = this.long / this.knuckles;
    let leaf = plate.extrude(this.long);
    for (let i = 0; i < this.knuckles; i++) {
      const z0 = each * i, z1 = each * (i + 1);
      if (i % 2 == first) leaf = leaf + s.round.face.extrude(z0 + s.play / 2, z1 - s.play / 2);
      else leaf = leaf - s.clear.face.extrude(z0 - s.play / 2, z1 + s.play / 2);
    }
    return leaf - s.bore.face.extrude(-1 * mm, this.long + 1 * mm);
  }
}

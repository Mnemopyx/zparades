// A shelf bracket: zparades bracket.ts -o bracket.step
import { Box3, Face, Path, Plane, Wire, result, log } from "zparades";

const width = 60.0;
const depth = 40.0;
const height = 50.0;
const thick = 5.0;
const hole = 2.75; // radius, for M5

// An L, drawn from the side and swept across the width.
const side = new Plane(-width / 2, 0, 0, 0, 1, 0, 1, 0, 0);
const block = Wire.roundRect(width, depth, 6, 0, depth / 2).face().extrude(0, height);
const inner = Path.from(thick, thick).lineTo(depth + 1, thick).lineTo(depth + 1, height + 1).lineTo(thick, height + 1).close().face();
let part = block.cutFace(side, inner, -1, width + 1);

// The inside corner rounded.
part = part.fillet(new Box3(-width, thick, thick, width, thick, thick), 6);

// Two holes in each leg.
const back = new Plane(0, 0, 0, 1, 0, 0, 0, 1, 0);
const floor = new Plane(0, 0, 0, 1, 0, 0, 0, 0, 1);
function circle(x: f64, y: f64): Face {
  return Wire.roundRect(2 * hole, 2 * hole, hole, x, y).face();
}
for (let i = -1; i <= 1; i += 2) {
  part = part.cutFace(floor, circle(i * 18.0, 28), -1, thick + 1);
  part = part.cutFace(back, circle(i * 18.0, -35), -1, thick + 1);
}

log("bracket: " + Math.round(part.volume).toString() + " mm3");
result(part);

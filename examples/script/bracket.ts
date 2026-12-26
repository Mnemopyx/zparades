// A shelf bracket: zparades bracket.ts -o bracket.step
import { Box3, Hole, Path, Plane, Ray, Wire, result, log } from "zparades";

const width = 60.0;
const depth = 40.0;
const height = 50.0;
const thick = 5.0;
const hole = Hole.through(5.5); // for M5

// An L, drawn from the side and swept across the width.
const side = new Plane(-width / 2, 0, 0, 0, 1, 0, 1, 0, 0);
const block = Wire.roundRect(width, depth, 6, 0, depth / 2).face().extrude(0, height);
const inner = Path.new(thick, thick).lineTo(depth + 1, thick).lineTo(depth + 1, height + 1).lineTo(thick, height + 1).close().face;
let part = block.cutFace(side, inner, -1, width + 1);

// The inside corner rounded.
part = part.fillet(new Box3(-width, thick, thick, width, thick, thick), 6);

// Two holes in each leg.
for (let i = -1; i <= 1; i += 2) {
  part = part.hole(new Ray(i * 18.0, 28, 0, 0, 0, 1), hole);
  part = part.hole(new Ray(i * 18.0, 0, 35, 0, 1, 0), hole);
}

log("bracket: " + Math.round(part.volume).toString() + " mm3");
result(part);

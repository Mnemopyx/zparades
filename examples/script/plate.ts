// A plate with a hole in each corner, its lengths with their units:
// zparades plate.ts -o plate.step
import { mm, inch, convert } from "gom4z";
import { Wire, result } from "zparades";

const width = 90 * mm;
const depth = convert<mm>(2 * inch);
const thick = 6 * mm;
const inset = 8 * mm;
const hole = 5.5 * mm; // across, for M5

let part = Wire.roundRect(width, depth, 5 * mm).face().extrude(0, thick);
const pin = Wire.roundRect(hole, hole, hole / 2).face().extrude(-1 * mm, thick + 1 * mm);
for (let x = -1; x <= 1; x += 2) {
  for (let y = -1; y <= 1; y += 2) {
    part = part - pin.moved(x * (width / 2 - inset), y * (depth / 2 - inset));
  }
}
result(part);

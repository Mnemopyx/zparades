// zparades for scripts in AssemblyScript (prototype; it began as Graven's
// extension SDK, 2026-12-09; not an agreed API). Thin classes over the
// host imports of module "zparades" (host.zig), in the manner of build123d's algebra mode: shapes are values, `+` fuses, `-`
// cuts, `&` keeps what is common, and every operation returns a new shape.
//
// Shapes live on the host; an object here holds a handle. When the
// collector frees the object, `__finalize` releases its handle, so a
// script never calls `release` (the host also frees what is left when
// a call ends). A failed host call aborts the run with the host's message
// (AssemblyScript has no exceptions to catch).
//
// Lengths are in mm: plain numbers, or numbers with that unit (`60 * mm`,
// mm from "gom4z"), for which most have a second version (2026-12-25). One
// in another unit is not compiled: `convert<mm>(2 * inch)`.

import { mm, deg, $derived } from "gom4z";

// ── host imports ────────────────────────────────────────────────────────

@external("zparades", "path_new") declare function g_path_new(out: usize): i32;
@external("zparades", "path_move") declare function g_path_move(p: u32, x: f64, y: f64): i32;
@external("zparades", "path_line") declare function g_path_line(p: u32, x: f64, y: f64): i32;
@external("zparades", "path_arc_centre") declare function g_path_arc_centre(p: u32, cx: f64, cy: f64, x: f64, y: f64, cw: u32): i32;
@external("zparades", "path_arc_through") declare function g_path_arc_through(p: u32, tx: f64, ty: f64, x: f64, y: f64): i32;
@external("zparades", "path_tangent_arc") declare function g_path_tangent_arc(p: u32, x: f64, y: f64): i32;
@external("zparades", "path_cubic") declare function g_path_cubic(p: u32, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64): i32;
@external("zparades", "path_close") declare function g_path_close(p: u32): i32;
@external("zparades", "path_wire") declare function g_path_wire(p: u32, out: usize): i32;
@external("zparades", "round_rect") declare function g_round_rect(cx: f64, cy: f64, w: f64, h: f64, r: f64, out: usize): i32;
@external("zparades", "polygon") declare function g_polygon(pts: usize, n: usize, out: usize): i32;
@external("zparades", "face") declare function g_face(wire: u32, out: usize): i32;
@external("zparades", "sweep") declare function g_sweep(face: u32, wire: u32, out: usize): i32;
@external("zparades", "extrude") declare function g_extrude(face: u32, z0: f64, z1: f64, out: usize): i32;
@external("zparades", "fuse") declare function g_fuse(a: u32, b: u32, out: usize): i32;
@external("zparades", "cut") declare function g_cut(a: u32, b: u32, out: usize): i32;
@external("zparades", "common") declare function g_common(a: u32, b: u32, out: usize): i32;
@external("zparades", "translate") declare function g_translate(s: u32, dx: f64, dy: f64, dz: f64, out: usize): i32;
@external("zparades", "fillet_in") declare function g_fillet_in(s: u32, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, r: f64, out: usize): i32;
@external("zparades", "chamfer_in") declare function g_chamfer_in(s: u32, x0: f64, y0: f64, z0: f64, x1: f64, y1: f64, z1: f64, d: f64, out: usize): i32;
@external("zparades", "fillet_along") declare function g_fillet_along(s: u32, dx: f64, dy: f64, dz: f64, r: f64, out: usize): i32;
@external("zparades", "chamfer_along") declare function g_chamfer_along(s: u32, dx: f64, dy: f64, dz: f64, d: f64, out: usize): i32;
@external("zparades", "round_at") declare function g_round_at(s: u32, z: f64, size: f64, chamfer: u32, out: usize): i32;
@external("zparades", "faces_boolean") declare function g_faces_boolean(a: u32, b: u32, op: u32, out: usize): i32;
@external("zparades", "cut_faces") declare function g_cut_faces(s: u32, plane: usize, n: usize, face: u32, d0: f64, d1: f64, out: usize): i32;
@external("zparades", "hole") declare function g_hole(s: u32, rays: usize, n: usize, sizes: usize, six: usize, cut: u32, both: u32, out: usize): i32;
@external("zparades", "rod") declare function g_rod(ray: usize, six: usize, d: f64, length: f64, out: usize): i32;
@external("zparades", "turn") declare function g_turn(s: u32, ray: usize, six: usize, angle: f64, out: usize): i32;
@external("zparades", "volume") declare function g_volume(s: u32, out: usize): i32;
@external("zparades", "release") declare function g_release(h: u32): i32;
@external("zparades", "result") declare function g_result(s: u32): i32;
@external("zparades", "error") declare function g_error(buf: usize, len: usize): i32;
@external("zparades", "log") declare function g_log(p: usize, len: usize): void;

@external("zparades", "sketch_new") declare function g_sketch_new(object: usize, out: usize): i32;
@external("zparades", "draw_line") declare function g_draw_line(s: u32, who: usize, x0: f64, y0: f64, x1: f64, y1: f64, out: usize): i32;
@external("zparades", "draw_arc") declare function g_draw_arc(s: u32, who: usize, cx: f64, cy: f64, x0: f64, y0: f64, x1: f64, y1: f64, out: usize): i32;
@external("zparades", "draw_circle") declare function g_draw_circle(s: u32, who: usize, cx: f64, cy: f64, r: f64, out: usize): i32;
@external("zparades", "draw_point") declare function g_draw_point(s: u32, who: usize, x: f64, y: f64, out: usize): i32;
@external("zparades", "sketch_join") declare function g_sketch_join(s: u32, a: u32, aRole: u32, b: u32, bRole: u32): i32;
@external("zparades", "sketch_guide") declare function g_sketch_guide(s: u32, id: u32): i32;
@external("zparades", "sketch_hold") declare function g_sketch_hold(s: u32): i32;
@external("zparades", "sketch_rule") declare function g_sketch_rule(s: u32, kind: u32, a: u32, aRole: u32, b: u32, bRole: u32, c: u32, v: f64, w: f64): i32;
@external("zparades", "sketch_solve") declare function g_sketch_solve(s: u32, out: usize): i32;
@external("zparades", "sketch_point") declare function g_sketch_point(s: u32, id: u32, role: u32, x: usize, y: usize): i32;
@external("zparades", "sketch_radius") declare function g_sketch_radius(s: u32, id: u32, out: usize): i32;
@external("zparades", "sketch_face") declare function g_sketch_face(s: u32, out: usize): i32;
@external("zparades", "sketch_face_of") declare function g_sketch_face_of(s: u32, ids: usize, n: usize, out: usize): i32;

@external("zparades", "draw_object") declare function g_draw_object(s: u32, who: usize, name: usize, len: usize, at: usize, n: usize, out: usize): i32;
@external("zparades", "object_part") declare function g_object_part(s: u32, o: u32, name: usize, len: usize, i: i32, out: usize): i32;
@external("zparades", "object_turning") declare function g_object_turning(s: u32, o: u32): i32;
@external("zparades", "object_size") declare function g_object_size(s: u32, o: u32, name: usize, len: usize, v: f64): i32;
@external("zparades", "object_value") declare function g_object_value(s: u32, o: u32, name: usize, len: usize, out: usize): i32;
@external("zparades", "object_cell") declare function g_object_cell(s: u32, o: u32, column: i32, row: i32, x: usize, y: usize): i32;
@external("zparades", "object_face") declare function g_object_face(s: u32, o: u32, out: usize): i32;
@external("zparades", "object_wire") declare function g_object_wire(s: u32, o: u32, out: usize): i32;

// ── plumbing ────────────────────────────────────────────────────────────

// Room for the host's out-parameters: a handle or an f64.
const OUT: usize = memory.data(16);

/// A line for whoever runs the script (UTF-16 here, UTF-8 there).
export function log(msg: string): void {
  const b = String.UTF8.encode(msg);
  g_log(changetype<usize>(b), <usize>b.byteLength);
}

function check(status: i32, what: string): void {
  if (status == 0) return;
  const buf = new ArrayBuffer(200);
  const n = g_error(changetype<usize>(buf), 200);
  const why = n > 0 ? String.UTF8.decodeUnsafe(changetype<usize>(buf), <usize>n) : "";
  abort(what + " failed" + (why.length > 0 ? ": " + why : " (" + status.toString() + ")"));
}

/// The same where the host's message says it all.
function say(status: i32): void {
  if (status == 0) return;
  const buf = new ArrayBuffer(256);
  const n = g_error(changetype<usize>(buf), 256);
  abort(n > 0 ? String.UTF8.decodeUnsafe(changetype<usize>(buf), <usize>n) : "refused");
}

function handle(status: i32, what: string): u32 {
  check(status, what);
  return load<u32>(OUT);
}

/// `abort` told by `log`, for a host without asc's "env" (`--use abort=~lib/zparades/stopped`).
export function stopped(msg: string | null = null, file: string | null = null, line: u32 = 0, col: u32 = 0): void {
  log("Stopped: " + (msg ? msg : "") + (file ? " at " + file + ":" + line.toString() : ""));
  unreachable();
}

// ── shapes ──────────────────────────────────────────────────────────────

/// Anything held on the host by a handle. Released when collected.
export abstract class Shape {
  constructor(public readonly h: u32) {}
}

/// The collector's hook: a shape's handle released when the shape goes.
// @ts-ignore: decorator
@global function __finalize(ptr: usize): void {
  // Every collected object comes here; only shapes hold handles.
  if (Shape_is(ptr)) g_release(load<u32>(ptr));
}

function Shape_is(ptr: usize): bool {
  const id = load<u32>(ptr - 8); // the object header's rtId (OBJECT.rtId)
  return id == idof<Wire>() || id == idof<Face>() || id == idof<Solid>();
}

/// Connected oriented edges in a plane, open or closed (OCCT's sense).
export class Wire extends Shape {
  /// A rounded rectangle centred on (cx, cy).
  @multi static roundRect(w: f64, h: f64, r: f64, cx: f64 = 0, cy: f64 = 0): Wire {
    return new Wire(handle(g_round_rect(cx, cy, w, h, r, OUT), "round_rect"));
  }
  @multi static roundRect(w: f64<mm>, h: f64<mm>, r: f64<mm>, cx: f64<mm> = 0, cy: f64<mm> = 0): Wire {
    return Wire.roundRect(w as f64, h as f64, r as f64, cx as f64, cy as f64);
  }
  /// The face this closed wire bounds.
  face(): Face {
    return new Face(handle(g_face(this.h, OUT), "face"));
  }
}

/// Something drawn: the start, end and centre of it are `Point`s, which
/// follow it. It is empty until a path's step, or a sketch, fills it in.
export abstract class Curve {
  sketch: u32 = 0;
  id: u32 = 0;
  /// Drawn, though in no sketch.
  drawn: bool = false;

  /// Only to measure from: no part of the outline.
  guide(): void { say(g_sketch_guide(this.sketch, this.id)); }
}
export class Line extends Curve {
  get start(): Point { return new Point(this, START); }
  get end(): Point { return new Point(this, END); }
}
export abstract class Round extends Curve {
  get centre(): Point { return new Point(this, CENTRE); }
  get radius(): f64<mm> {
    say(g_sketch_radius(this.sketch, this.id, OUT));
    return load<f64>(OUT) as f64<mm>;
  }
}
export class Arc extends Round {
  /// It was drawn clockwise: the host's arcs all run the other way.
  clockwise: bool = false;
  get start(): Point { return new Point(this, this.clockwise ? END : START); }
  get end(): Point { return new Point(this, this.clockwise ? START : END); }
}
export class Circle extends Round {
  /// The region in it.
  get face(): Face { return regionOf(this.sketch, [this.id]); }
}

const START: u32 = 1;
const END: u32 = 2;
const CENTRE: u32 = 3;
const ITSELF: u32 = 4;

/// A point of something in a sketch; `x` and `y` are where it is once the
/// sketch is solved.
export class Point {
  constructor(public curve: Curve, public role: u32) {}
  get x(): f64<mm> { this.find(); return load<f64>(OUT) as f64<mm>; }
  get y(): f64<mm> { this.find(); return load<f64>(OUT, 8) as f64<mm>; }
  /// The line up, or down, from it at height `z`.
  @multi up(z: f64 = 0): Ray { return new Ray(this.x as f64, this.y as f64, z, 0, 0, 1); }
  @multi up(z: f64<mm>): Ray { return this.up(z as f64); }
  @multi down(z: f64): Ray { return new Ray(this.x as f64, this.y as f64, z, 0, 0, -1); }
  @multi down(z: f64<mm>): Ray { return this.down(z as f64); }
  private find(): void { say(g_sketch_point(this.curve.sketch, this.curve.id, this.role, OUT, OUT + 8)); }
}

function regionOf(sketch: u32, ids: StaticArray<u32>): Face {
  say(g_sketch_face_of(sketch, changetype<usize>(ids), <usize>ids.length, OUT));
  return new Face(load<u32>(OUT));
}

/// What a path is drawn in, beside itself. Apart from `Path`, so that a
/// script with no sketch asks its host for nothing of theirs.
abstract class Paper {
  constructor(public sketch: u32) {}
  abstract line(into: Line | null, x0: f64, y0: f64, x1: f64, y1: f64): u32;
  /// Anticlockwise.
  abstract arc(into: Arc | null, cx: f64, cy: f64, x0: f64, y0: f64, x1: f64, y1: f64): u32;
  /// The end of `a` is the start of `b`, whatever the rules do.
  abstract join(a: Curve, b: Curve): void;
  abstract region(ids: StaticArray<u32>): Face;
}
class SketchPaper extends Paper {
  line(into: Line | null, x0: f64, y0: f64, x1: f64, y1: f64): u32 {
    say(g_draw_line(this.sketch, into ? changetype<usize>(into) : 0, x0, y0, x1, y1, OUT));
    return load<u32>(OUT);
  }
  arc(into: Arc | null, cx: f64, cy: f64, x0: f64, y0: f64, x1: f64, y1: f64): u32 {
    say(g_draw_arc(this.sketch, into ? changetype<usize>(into) : 0, cx, cy, x0, y0, x1, y1, OUT));
    return load<u32>(OUT);
  }
  join(a: Curve, b: Curve): void { say(g_sketch_join(this.sketch, a.id, endOf(a), b.id, startOf(b))); }
  region(ids: StaticArray<u32>): Face { return regionOf(this.sketch, ids); }
}

enum Step { Start, Line, Arc, Cubic }

/// Edges drawn one after another: `Path.new(0, 0).lineTo(60, 0)…`. Each step
/// gives a new path and leaves the one it goes on from as it was, so two can
/// go on from the same start. A step fills in the empty `Line` or `Arc` it is
/// passed: `.lineTo(60, 40, right)`. One that a sketch starts
/// (`this.path(0, 0)`) is drawn in that sketch, and its rules may move it.
export class Path {
  /// Where it ends, as drawn.
  readonly x: f64;
  readonly y: f64;
  /// An arc's centre and turn, or a cubic's two handles.
  protected p: f64 = 0;
  protected q: f64 = 0;
  protected u: f64 = 0;
  protected v: f64 = 0;
  protected cw: bool = false;
  protected curve: Curve | null = null;
  protected constructor(protected paper: Paper | null, protected before: Path | null, protected step: Step, x: f64, y: f64) {
    this.x = x;
    this.y = y;
  }

  @multi static new(x: f64, y: f64): Path { return new Path(null, null, Step.Start, x, y); }
  @multi static new(x: f64<mm>, y: f64<mm>): Path { return Path.new(x as f64, y as f64); }
  /// For `Sketch.path`.
  static in(sketch: u32, x: f64, y: f64): Path { return new Path(new SketchPaper(sketch), null, Step.Start, x, y); }

  @multi lineTo(x: f64, y: f64, into: Line | null = null): Path {
    return this.line(new Path(this.paper, this, Step.Line, x, y), into);
  }
  @multi lineTo(x: f64<mm>, y: f64<mm>, into: Line | null = null): Path { return this.lineTo(x as f64, y as f64, into); }

  /// An arc about (cx, cy) to (x, y), anticlockwise unless `cw`.
  @multi arcAbout(cx: f64, cy: f64, x: f64, y: f64, cw: bool = false, into: Arc | null = null): Path {
    const next = new Path(this.paper, this, Step.Arc, x, y);
    next.p = cx;
    next.q = cy;
    next.cw = cw;
    const arc = into ? into : new Arc();
    fresh(arc);
    arc.clockwise = cw;
    const paper = this.paper;
    if (paper) arc.id = cw ? paper.arc(into, cx, cy, x, y, this.x, this.y) : paper.arc(into, cx, cy, this.x, this.y, x, y);
    this.joined(next, arc);
    return next;
  }
  @multi arcAbout(cx: f64<mm>, cy: f64<mm>, x: f64<mm>, y: f64<mm>, cw: bool = false, into: Arc | null = null): Path {
    return this.arcAbout(cx as f64, cy as f64, x as f64, y as f64, cw, into);
  }
  /// An arc through (tx, ty) to (x, y).
  @multi arcThrough(tx: f64, ty: f64, x: f64, y: f64, into: Arc | null = null): Path {
    const ax = tx - this.x, ay = ty - this.y, bx = x - this.x, by = y - this.y;
    const d = 2 * (ax * by - ay * bx);
    if (Math.abs(d) < 1e-12) abort("arcThrough: its three points are on one line");
    const a = ax * ax + ay * ay, b = bx * bx + by * by;
    return this.arcAbout(this.x + (by * a - ay * b) / d, this.y + (ax * b - bx * a) / d, x, y, d < 0, into);
  }
  @multi arcThrough(tx: f64<mm>, ty: f64<mm>, x: f64<mm>, y: f64<mm>, into: Arc | null = null): Path {
    return this.arcThrough(tx as f64, ty as f64, x as f64, y as f64, into);
  }
  /// An arc on from the last edge, in the direction that ends in.
  @multi tangentArcTo(x: f64, y: f64, into: Arc | null = null): Path {
    let dx = 0.0, dy = 0.0;
    const from = this.before;
    if (this.step == Step.Line && from) {
      dx = this.x - from.x;
      dy = this.y - from.y;
    } else if (this.step == Step.Arc) {
      dx = this.cw ? this.y - this.q : this.q - this.y;
      dy = this.cw ? this.p - this.x : this.x - this.p;
    } else if (this.step == Step.Cubic) {
      dx = this.x - this.u;
      dy = this.y - this.v;
    } else abort("tangentArcTo: nothing to go on from");
    // The centre: beside the end, and as far from (x, y).
    const ex = x - this.x, ey = y - this.y;
    const side = dx * ey - dy * ex;
    if (Math.abs(side) < 1e-12) abort("tangentArcTo: straight ahead");
    const t = (ex * ex + ey * ey) / (2 * side);
    return this.arcAbout(this.x - dy * t, this.y + dx * t, x, y, side < 0, into);
  }
  @multi tangentArcTo(x: f64<mm>, y: f64<mm>, into: Arc | null = null): Path { return this.tangentArcTo(x as f64, y as f64, into); }
  @multi cubicTo(x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64): Path {
    if (this.paper) abort("cubicTo: not in a sketch yet");
    const next = new Path(null, this, Step.Cubic, x, y);
    next.p = x1;
    next.q = y1;
    next.u = x2;
    next.v = y2;
    return next;
  }
  @multi cubicTo(x1: f64<mm>, y1: f64<mm>, x2: f64<mm>, y2: f64<mm>, x: f64<mm>, y: f64<mm>): Path {
    return this.cubicTo(x1 as f64, y1 as f64, x2 as f64, y2 as f64, x as f64, y as f64);
  }

  /// Back to where it started, by a line if it is not there.
  close(into: Line | null = null): Outline {
    const steps = this.steps();
    const first = steps[0];
    if (steps.length < 2) abort("close: nothing is drawn");
    let last: Path = this;
    if (Math.hypot(first.x - this.x, first.y - this.y) > 1e-9) last = this.lineTo(first.x, first.y, into);
    else if (into) abort("close: it is back at its start already, and there is no line to fill in");
    const out = new Outline(last);
    const paper = this.paper;
    if (paper) paper.join(last.curve!, steps[1].curve!);
    return out;
  }
  /// The edges, for what is swept along them.
  wire(): Wire {
    if (this.paper) abort("wire: not of a sketch's path yet");
    const steps = this.steps();
    const p = handle(g_path_new(OUT), "path_new");
    for (let i = 0; i < steps.length; i++) {
      const s = steps[i];
      switch (s.step) {
        case Step.Start: check(g_path_move(p, s.x, s.y), "path_move"); break;
        case Step.Line: check(g_path_line(p, s.x, s.y), "line"); break;
        case Step.Arc: check(g_path_arc_centre(p, s.p, s.q, s.x, s.y, s.cw ? 1 : 0), "arc"); break;
        case Step.Cubic: check(g_path_cubic(p, s.p, s.q, s.u, s.v, s.x, s.y), "cubic"); break;
      }
    }
    const w = new Wire(handle(g_path_wire(p, OUT), "path"));
    g_release(p);
    return w;
  }

  protected steps(): Path[] {
    const all: Path[] = [];
    for (let s: Path | null = this; s; s = s.before) all.push(s);
    return all.reverse();
  }
  private line(next: Path, into: Line | null): Path {
    const l = into ? into : new Line();
    fresh(l);
    const paper = this.paper;
    if (paper) l.id = paper.line(into, this.x, this.y, next.x, next.y);
    this.joined(next, l);
    return next;
  }
  private joined(next: Path, c: Curve): void {
    const paper = this.paper, last = this.curve;
    if (paper) {
      c.sketch = paper.sketch;
      if (last) paper.join(last, c);
    }
    c.drawn = true;
    next.curve = c;
  }
}

function fresh(c: Curve): void {
  if (c.drawn) abort("a step was given a line or arc that is drawn already");
}
function startOf(c: Curve): u32 { return c instanceof Arc && (c as Arc).clockwise ? END : START; }
function endOf(c: Curve): u32 { return c instanceof Arc && (c as Arc).clockwise ? START : END; }

/// A path that is closed, and so has a region in it.
export class Outline extends Path {
  constructor(last: Path) {
    super(last.paper, last.before, last.step, last.x, last.y);
    this.p = last.p;
    this.q = last.q;
    this.u = last.u;
    this.v = last.v;
    this.cw = last.cw;
    this.curve = last.curve;
  }
  /// The region in it.
  get face(): Face {
    const paper = this.paper;
    if (!paper) return this.wire().face();
    const steps = this.steps();
    const ids = new StaticArray<u32>(steps.length - 1);
    for (let i = 1; i < steps.length; i++) ids[i - 1] = steps[i].curve!.id;
    return paper.region(ids);
  }
  @multi extrude(z0: f64, z1: f64): Solid { return this.face.extrude(z0, z1); }
  @multi extrude(z0: f64<mm>, z1: f64<mm>): Solid { return this.face.extrude(z0, z1); }
  @multi extrude(h: f64): Solid { return this.face.extrude(h); }
  @multi extrude(h: f64<mm>): Solid { return this.face.extrude(h); }
}

/// A planar region (outer boundary and holes).
export class Face extends Shape {
  /// A polygon from x, y pairs.
  static polygon(pts: StaticArray<f64>): Face {
    return new Face(handle(g_polygon(changetype<usize>(pts), <usize>pts.length, OUT), "polygon"));
  }
  @operator("+") fuse(o: Face): Face { return new Face(handle(g_faces_boolean(this.h, o.h, 0, OUT), "fuse")); }
  @operator("-") cut(o: Face): Face { return new Face(handle(g_faces_boolean(this.h, o.h, 1, OUT), "cut")); }
  @operator("&") common(o: Face): Face { return new Face(handle(g_faces_boolean(this.h, o.h, 2, OUT), "common")); }

  /// Swept straight up from 0 to h.
  @multi extrude(h: f64): Solid { return this.extrude(0, h); }
  @multi extrude(h: f64<mm>): Solid { return this.extrude(0, h as f64); }
  /// Swept straight up from z0 to z1.
  @multi extrude(z0: f64, z1: f64): Solid {
    return new Solid(handle(g_extrude(this.h, z0, z1, OUT), "extrude"));
  }
  @multi extrude(z0: f64<mm>, z1: f64<mm>): Solid { return this.extrude(z0 as f64, z1 as f64); }
  /// Swept along a wire (u to the spine's right, outward on an
  /// anticlockwise wire; v up).
  sweep(along: Wire): Solid {
    return new Solid(handle(g_sweep(this.h, along.h, OUT), "sweep"));
  }
}

/// A plane for drawing on a solid: origin, x direction, normal.
export class Plane {
  constructor(
    public ox: f64, public oy: f64, public oz: f64,
    public xx: f64, public xy: f64, public xz: f64,
    public nx: f64, public ny: f64, public nz: f64,
  ) {}
}

/// A box in space, for picking the edges an operation acts on.
export class Box3 {
  constructor(public x0: f64, public y0: f64, public z0: f64, public x1: f64, public y1: f64, public z1: f64) {}
}

export enum Axis { X, Y, Z }

/// A place in space and the way on from it: where a hole starts and which
/// way it goes, or a line to turn about.
export class Ray {
  constructor(
    public x: f64, public y: f64, public z: f64,
    public dx: f64, public dy: f64, public dz: f64,
  ) {}
  /// The same line, starting `d` further on.
  @multi on(d: f64): Ray {
    const k = d / Math.sqrt(this.dx * this.dx + this.dy * this.dy + this.dz * this.dz);
    return new Ray(this.x + k * this.dx, this.y + k * this.dy, this.z + k * this.dz, this.dx, this.dy, this.dz);
  }
  @multi on(d: f64<mm>): Ray { return this.on(d as f64); }
}

/// What a hole is, wherever it goes: how wide, how deep, and what is cut
/// where it starts. Each step gives a new one:
/// `Hole.through(5 * mm).counterbore(10 * mm, 4 * mm)`.
export class Hole {
  /// Diameter, depth (0: through), point; the wide part's diameter, depth, angle.
  protected sizes: StaticArray<f64> = [0, 0, 0, 0, 0, 0];
  protected cut: u32 = 0;
  protected constructor() {}

  @multi static through(diameter: f64): Hole { return new Hole().with(0, diameter); }
  @multi static through(diameter: f64<mm>): Hole { return Hole.through(diameter as f64); }
  /// `depth` is how far its full width goes. Its end is flat, or a `point()`.
  @multi static blind(diameter: f64, depth: f64): Hole {
    if (!(depth > 0)) abort("a blind hole needs a depth");
    return new Hole().with(0, diameter).with(1, depth);
  }
  @multi static blind(diameter: f64<mm>, depth: f64<mm>): Hole { return Hole.blind(diameter as f64, depth as f64); }

  /// Ends in the point a drill leaves, beyond its depth.
  @multi point(angle: f64 = 118): Hole { return this.with(2, angle * Math.PI / 180); }
  @multi point(angle: f64<deg>): Hole { return this.point(angle as f64); }
  /// Wider where it starts, for a screw's head.
  @multi counterbore(diameter: f64, depth: f64): Hole { return this.with(3, diameter, 1).with(4, depth, 1); }
  @multi counterbore(diameter: f64<mm>, depth: f64<mm>): Hole { return this.counterbore(diameter as f64, depth as f64); }
  /// The same for a flat head: a cone `diameter` wide where it starts.
  @multi countersink(diameter: f64, angle: f64 = 90): Hole { return this.with(3, diameter, 2).with(5, angle * Math.PI / 180, 2); }
  @multi countersink(diameter: f64<mm>, angle: f64<deg> = 90 * deg): Hole { return this.countersink(diameter as f64, angle as f64); }
  /// Wider by `play` all round, for something its size to turn or slide in.
  @multi loose(play: f64): Hole { return this.with(0, this.sizes[0] + 2 * play); }
  @multi loose(play: f64<mm>): Hole { return this.loose(play as f64); }

  /// Made in a solid along these; `both`: also behind where they start.
  in(solid: Solid, rays: StaticArray<f64>, both: bool = false): Solid {
    say(g_hole(solid.h, changetype<usize>(rays), <usize>rays.length, changetype<usize>(this.sizes), 6, this.cut, both ? 1 : 0, OUT));
    return new Solid(load<u32>(OUT));
  }
  private with(i: i32, v: f64, cut: u32 = this.cut): Hole {
    const h = new Hole();
    for (let k = 0; k < 6; k++) h.sizes[k] = this.sizes[k];
    h.sizes[i] = v;
    h.cut = cut;
    return h;
  }
}

/// A ray as the host takes it.
function numbers(rays: Ray[]): StaticArray<f64> {
  const n = new StaticArray<f64>(6 * rays.length);
  for (let i = 0; i < rays.length; i++) {
    const r = rays[i];
    n[6 * i] = r.x; n[6 * i + 1] = r.y; n[6 * i + 2] = r.z;
    n[6 * i + 3] = r.dx; n[6 * i + 4] = r.dy; n[6 * i + 5] = r.dz;
  }
  return n;
}

/// Edges of a solid chosen to be rounded or bevelled, which gives a new solid.
export class Edges {
  /// All those at height `z`, or where that is NaN those along an axis.
  constructor(private solid: Solid, private along: Axis, private z: f64 = NaN) {}
  @multi fillet(r: f64): Solid {
    if (this.z == this.z) return new Solid(handle(g_round_at(this.solid.h, this.z, r, 0, OUT), "fillet"));
    return new Solid(handle(g_fillet_along(this.solid.h, this.is(Axis.X), this.is(Axis.Y), this.is(Axis.Z), r, OUT), "fillet"));
  }
  @multi fillet(r: f64<mm>): Solid { return this.fillet(r as f64); }
  @multi chamfer(d: f64): Solid {
    if (this.z == this.z) return new Solid(handle(g_round_at(this.solid.h, this.z, d, 1, OUT), "chamfer"));
    return new Solid(handle(g_chamfer_along(this.solid.h, this.is(Axis.X), this.is(Axis.Y), this.is(Axis.Z), d, OUT), "chamfer"));
  }
  @multi chamfer(d: f64<mm>): Solid { return this.chamfer(d as f64); }
  private is(a: Axis): f64 { return this.along == a ? 1 : 0; }
}

export class Solid extends Shape {
  @operator("+") fuse(o: Solid): Solid { return new Solid(handle(g_fuse(this.h, o.h, OUT), "fuse")); }
  @operator("-") cut(o: Solid): Solid { return new Solid(handle(g_cut(this.h, o.h, OUT), "cut")); }
  @operator("&") common(o: Solid): Solid { return new Solid(handle(g_common(this.h, o.h, OUT), "common")); }

  @multi moved(dx: f64, dy: f64, dz: f64 = 0): Solid {
    return new Solid(handle(g_translate(this.h, dx, dy, dz, OUT), "translate"));
  }
  @multi moved(dx: f64<mm>, dy: f64<mm>, dz: f64<mm> = 0): Solid { return this.moved(dx as f64, dy as f64, dz as f64); }
  /// A round bar `length` long.
  @multi static rod(along: Ray, diameter: f64, length: f64): Solid {
    const n = numbers([along]);
    say(g_rod(changetype<usize>(n), 6, diameter, length, OUT));
    return new Solid(load<u32>(OUT));
  }
  @multi static rod(along: Ray, diameter: f64<mm>, length: f64<mm>): Solid { return Solid.rod(along, diameter as f64, length as f64); }
  /// With a hole that starts where the ray does and goes its way.
  @multi hole(along: Ray, h: Hole): Solid { return h.in(this, numbers([along])); }
  /// The same hole along each.
  @multi hole(along: Ray[], h: Hole): Solid { return h.in(this, numbers(along)); }
  /// Straight up and down through all of it, at a point of a sketch. Any
  /// other hole has to be told where it starts: `at.down(z)`.
  @multi hole(at: Point, h: Hole): Solid { return h.in(this, numbers([at.up()]), true); }
  @multi hole(at: Place, h: Hole): Solid { return h.in(this, numbers([at.up()]), true); }
  /// Turned about a line, anticlockwise seen from where it points.
  @multi turned(about: Ray, angle: f64): Solid {
    const n = numbers([about]);
    say(g_turn(this.h, changetype<usize>(n), 6, angle * Math.PI / 180, OUT));
    return new Solid(load<u32>(OUT));
  }
  @multi turned(about: Ray, angle: f64<deg>): Solid { return this.turned(about, angle as f64); }
  /// Its straight edges along an axis.
  edges(along: Axis): Edges { return new Edges(this, along); }
  /// Its edges that lie at height z.
  @multi edgesAt(z: f64): Edges { return new Edges(this, Axis.Z, z); }
  @multi edgesAt(z: f64<mm>): Edges { return new Edges(this, Axis.Z, z as f64); }
  /// Every edge lying wholly in `box` rounded to radius r.
  @multi fillet(box: Box3, r: f64): Solid {
    return new Solid(handle(g_fillet_in(this.h, box.x0, box.y0, box.z0, box.x1, box.y1, box.z1, r, OUT), "fillet"));
  }
  @multi fillet(box: Box3, r: f64<mm>): Solid { return this.fillet(box, r as f64); }
  @multi chamfer(box: Box3, d: f64): Solid {
    return new Solid(handle(g_chamfer_in(this.h, box.x0, box.y0, box.z0, box.x1, box.y1, box.z1, d, OUT), "chamfer"));
  }
  @multi chamfer(box: Box3, d: f64<mm>): Solid { return this.chamfer(box, d as f64); }
  /// A face drawn on `plane` swept along its normal from d0 to d1 and cut out.
  @multi cutFace(plane: Plane, f: Face, d0: f64, d1: f64): Solid {
    return new Solid(handle(g_cut_faces(this.h, changetype<usize>(plane), 9, f.h, d0, d1, OUT), "cut_faces"));
  }
  @multi cutFace(plane: Plane, f: Face, d0: f64<mm>, d1: f64<mm>): Solid { return this.cutFace(plane, f, d0 as f64, d1 as f64); }
  get volume(): f64 {
    check(g_volume(this.h, OUT), "volume");
    return load<f64>(OUT);
  }
}

/// Hands a solid over as what the script makes. Called again, the last counts.
export function result(s: Solid): void {
  check(g_result(s.h), "result");
  // The host owns it now: forget the handle so the finalizer leaves it.
  store<u32>(changetype<usize>(s), 0);
}

// ── sketches ────────────────────────────────────────────────────────────

function newSketch(object: usize): u32 {
  say(g_sketch_new(object, OUT));
  return load<u32>(OUT);
}

function place(s: Sketch): u32 {
  say(g_sketch_hold(s.sketch));
  s.hold();
  say(g_sketch_solve(s.sketch, OUT));
  return load<u32>(OUT);
}

/// A drawing held by rules. Its fields draw it once, roughly; `hold()` gives
/// the rules, and is asked again when a value it read has changed. What is
/// drawn moves no more than the rules ask.
@reflect export abstract class Sketch {
  /// Its number on the host.
  sketch: u32 = newSketch(changetype<usize>(this));
  /// How often it was solved; whatever reads a place or a face depends on it.
  placed: u32 = $derived(place(this));

  hold(): void {}
  /// `sketch`, for what draws in it. The fields of a class that has a
  /// constructor are given their values before those of the class it extends
  /// (as asc does), so what they draw may come before the sketch's number.
  protected get paper(): u32 {
    if (!this.sketch) this.sketch = newSketch(changetype<usize>(this));
    return this.sketch;
  }

  /// A path drawn in it, starting at (x, y).
  @multi path(x: f64, y: f64): Path { return Path.in(this.paper, x, y); }
  @multi path(x: f64<mm>, y: f64<mm>): Path { return Path.in(this.paper, x as f64, y as f64); }
  @multi circle(x: f64, y: f64, r: f64, into: Circle | null = null): Circle {
    const c = into ? into : new Circle();
    fresh(c);
    say(g_draw_circle(this.paper, changetype<usize>(c), x, y, r, OUT));
    c.sketch = this.paper;
    c.id = load<u32>(OUT);
    c.drawn = true;
    return c;
  }
  @multi circle(x: f64<mm>, y: f64<mm>, r: f64<mm>, into: Circle | null = null): Circle {
    return this.circle(x as f64, y as f64, r as f64, into);
  }
  /// A place for rules to hold: where a hole goes, say.
  @multi point(x: f64, y: f64): Point {
    const p = new Point(new Spot(), ITSELF);
    say(g_draw_point(this.paper, changetype<usize>(p), x, y, OUT));
    p.curve.sketch = this.paper;
    p.curve.id = load<u32>(OUT);
    p.curve.drawn = true;
    return p;
  }
  @multi point(x: f64<mm>, y: f64<mm>): Point { return this.point(x as f64, y as f64); }
  /// Composites, each about (x, y), drawn roughly as all else is.
  @multi rect(x: f64, y: f64, w: f64, h: f64): Rect { return new Rect(this.paper, x, y, w, h); }
  @multi rect(x: f64<mm>, y: f64<mm>, w: f64<mm>, h: f64<mm>): Rect { return this.rect(x as f64, y as f64, w as f64, h as f64); }
  @multi roundRect(x: f64, y: f64, w: f64, h: f64, r: f64): RoundRect { return new RoundRect(this.paper, x, y, w, h, r); }
  @multi roundRect(x: f64<mm>, y: f64<mm>, w: f64<mm>, h: f64<mm>, r: f64<mm>): RoundRect {
    return this.roundRect(x as f64, y as f64, w as f64, h as f64, r as f64);
  }
  /// A slot from one round end's middle to the other's.
  @multi slot(x0: f64, y0: f64, x1: f64, y1: f64, r: f64): Slot { return new Slot(this.paper, x0, y0, x1, y1, r); }
  @multi slot(x0: f64<mm>, y0: f64<mm>, x1: f64<mm>, y1: f64<mm>, r: f64<mm>): Slot {
    return this.slot(x0 as f64, y0 as f64, x1 as f64, y1 as f64, r as f64);
  }
  /// A regular polygon, its corners `r` from (x, y), the first of them at
  /// `first` degrees.
  @multi polygon(x: f64, y: f64, r: f64, sides: i32, first: f64 = 0): RegularPolygon {
    return new RegularPolygon(this.paper, x, y, r, sides, first * Math.PI / 180);
  }
  @multi polygon(x: f64<mm>, y: f64<mm>, r: f64<mm>, sides: i32, first: f64<deg> = 0): RegularPolygon {
    return this.polygon(x as f64, y as f64, r as f64, sides, first as f64);
  }
  @multi rectArray(x: f64, y: f64, w: f64, h: f64, columns: i32, rows: i32): RectArray {
    return new RectArray(this.paper, x, y, w, h, columns, rows);
  }
  @multi rectArray(x: f64<mm>, y: f64<mm>, w: f64<mm>, h: f64<mm>, columns: i32, rows: i32): RectArray {
    return this.rectArray(x as f64, y as f64, w as f64, h as f64, columns, rows);
  }
  /// Columns over `sweep` degrees, clockwise from the direction `first`.
  @multi polarArray(x: f64, y: f64, r: f64, columns: i32, rings: i32 = 1, sweep: f64 = 360, first: f64 = 0): PolarArray {
    return new PolarArray(this.paper, x, y, r, columns, rings, sweep * Math.PI / 180, first * Math.PI / 180);
  }
  @multi polarArray(x: f64<mm>, y: f64<mm>, r: f64<mm>, columns: i32, rings: i32 = 1, sweep: f64<deg> = 360 * deg, first: f64<deg> = 0): PolarArray {
    return this.polarArray(x as f64, y as f64, r as f64, columns, rings, sweep as f64, first as f64);
  }
  /// Any of zparades' composites that is drawn from numbers, by the name of
  /// its class there: the numbers are in mm and radians.
  object(name: string, at: StaticArray<f64>): Composite { return new Composite(this.paper, name, at); }

  /// The region within all that is drawn, what lies inside it cut out.
  get face(): Face {
    say(g_sketch_face(this.sketch, OUT));
    return new Face(load<u32>(OUT));
  }
}

// ── composites ──────────────────────────────────────────────────────────

/// Several lines, arcs and points that keep their shape, drawn in one go:
/// one of zparades' composite objects, by the name of its class there. What
/// it is made of and what sizes it has are asked by name, so any of them
/// that says how it is drawn from numbers can be used
/// (`this.object("ArcSlot", […])`); the classes below only say it shorter.
export class Composite {
  id: u32 = 0;
  constructor(public sketch: u32, kind: string, at: StaticArray<f64>) {
    const name = String.UTF8.encode(kind);
    say(g_draw_object(sketch, changetype<usize>(this), changetype<usize>(name), <usize>name.byteLength, changetype<usize>(at), <usize>at.length, OUT));
    this.id = load<u32>(OUT);
  }
  /// The line it calls `name`: the `i`th of them, from 0, where there are several.
  line(name: string, i: i32 = 0): Line { return this.part(new Line(), name, i) as Line; }
  arc(name: string, i: i32 = 0): Arc { return this.part(new Arc(), name, i) as Arc; }
  circle(name: string, i: i32 = 0): Circle { return this.part(new Circle(), name, i) as Circle; }
  point(name: string, i: i32 = 0): Point { return new Point(this.part(new Spot(), name, i), ITSELF); }
  /// A size, in mm or degrees, or a count.
  value(name: string): f64 {
    const b = String.UTF8.encode(name);
    say(g_object_value(this.sketch, this.id, changetype<usize>(b), <usize>b.byteLength, OUT));
    return load<f64>(OUT);
  }
  /// The region in it.
  get face(): Face {
    say(g_object_face(this.sketch, this.id, OUT));
    return new Face(load<u32>(OUT));
  }
  /// The edges round it, for what is swept along them.
  get wire(): Wire {
    say(g_object_wire(this.sketch, this.id, OUT));
    return new Wire(load<u32>(OUT));
  }
  @multi extrude(z0: f64, z1: f64): Solid { return this.face.extrude(z0, z1); }
  @multi extrude(z0: f64<mm>, z1: f64<mm>): Solid { return this.face.extrude(z0, z1); }
  @multi extrude(h: f64): Solid { return this.face.extrude(h); }
  @multi extrude(h: f64<mm>): Solid { return this.face.extrude(h); }

  private part(c: Curve, name: string, i: i32): Curve {
    const b = String.UTF8.encode(name);
    say(g_object_part(this.sketch, this.id, changetype<usize>(b), <usize>b.byteLength, i, OUT));
    c.sketch = this.sketch;
    c.id = load<u32>(OUT);
    c.drawn = true;
    return c;
  }
}
/// What a point that is on nothing is a point of.
class Spot extends Curve {}

/// A rectangle. It is level unless it is `turning()`.
export class Rect extends Composite {
  constructor(sketch: u32, x: f64, y: f64, w: f64, h: f64) { super(sketch, "Rect", [x, y, w, h]); }
  get bottom(): Line { return this.line("bottom"); }
  get right(): Line { return this.line("right"); }
  get top(): Line { return this.line("top"); }
  get left(): Line { return this.line("left"); }
  get bottomLeft(): Point { return this.bottom.start; }
  get bottomRight(): Point { return this.right.start; }
  get topRight(): Point { return this.top.start; }
  get topLeft(): Point { return this.left.start; }
  get centre(): Point { return this.point("centre"); }
  get width(): f64<mm> { return this.value("w") as f64<mm>; }
  get height(): f64<mm> { return this.value("h") as f64<mm>; }
  /// Its rules say which way it lies.
  turning(): Rect {
    say(g_object_turning(this.sketch, this.id));
    return this;
  }
}

/// A rectangle with rounded corners, which are arcs. It is level unless it
/// is `turning()`.
export class RoundRect extends Composite {
  constructor(sketch: u32, x: f64, y: f64, w: f64, h: f64, r: f64) { super(sketch, "RoundRect", [x, y, w, h, r]); }
  get bottom(): Line { return this.line("bottom"); }
  get right(): Line { return this.line("right"); }
  get top(): Line { return this.line("top"); }
  get left(): Line { return this.line("left"); }
  get bottomLeft(): Arc { return this.arc("bottomLeft"); }
  get bottomRight(): Arc { return this.arc("bottomRight"); }
  get topRight(): Arc { return this.arc("topRight"); }
  get topLeft(): Arc { return this.arc("topLeft"); }
  get centre(): Point { return this.point("centre"); }
  get width(): f64<mm> { return this.value("w") as f64<mm>; }
  get height(): f64<mm> { return this.value("h") as f64<mm>; }
  get radius(): f64<mm> { return this.value("r") as f64<mm>; }
  turning(): RoundRect {
    say(g_object_turning(this.sketch, this.id));
    return this;
  }
}

/// A slot: two half circles and the lines between them.
export class Slot extends Composite {
  constructor(sketch: u32, x0: f64, y0: f64, x1: f64, y1: f64, r: f64) { super(sketch, "Slot", [x0, y0, x1, y1, r]); }
  get first(): Arc { return this.arc("first"); }
  get second(): Arc { return this.arc("second"); }
  /// To the right, going from the first end to the second, and to the left.
  get side(): Line { return this.line("side"); }
  get back(): Line { return this.line("back"); }
  /// The middles of its round ends.
  get start(): Point { return this.first.centre; }
  get end(): Point { return this.second.centre; }
  /// Between those.
  get length(): f64<mm> { return this.value("length") as f64<mm>; }
  get radius(): f64<mm> { return this.value("r") as f64<mm>; }
}

/// A polygon with equal sides and angles, anticlockwise from the corner it
/// was drawn with.
export class RegularPolygon extends Composite {
  constructor(sketch: u32, x: f64, y: f64, r: f64, sides: i32, first: f64) {
    super(sketch, "RegularPolygon", [x, y, x + r * Math.cos(first), y + r * Math.sin(first), sides as f64]);
  }
  side(i: i32): Line { return this.line("side", i); }
  corner(i: i32): Point { return this.side(i).start; }
  /// The circle through its corners, and the one its sides touch.
  get around(): Circle { return this.circle("around"); }
  get within(): Circle { return this.circle("within"); }
  get centre(): Point { return this.around.centre; }
  get sides(): i32 { return this.value("sides") as i32; }
}

/// Where something is.
export class Place {
  constructor(public x: f64<mm>, public y: f64<mm>) {}
  @multi up(z: f64 = 0): Ray { return new Ray(this.x as f64, this.y as f64, z, 0, 0, 1); }
  @multi up(z: f64<mm>): Ray { return this.up(z as f64); }
  @multi down(z: f64): Ray { return new Ray(this.x as f64, this.y as f64, z, 0, 0, -1); }
  @multi down(z: f64<mm>): Ray { return this.down(z as f64); }
}

/// Equal cells to put things in. It is no part of what is drawn.
export abstract class Cells extends Composite {
  protected middle(column: i32, row: i32): Place {
    say(g_object_cell(this.sketch, this.id, column, row, OUT, OUT + 8));
    return new Place(load<f64>(OUT) as f64<mm>, load<f64>(OUT, 8) as f64<mm>);
  }
}

/// Rows and columns; both count from the top left, from 0.
export class RectArray extends Cells {
  constructor(sketch: u32, x: f64, y: f64, w: f64, h: f64, columns: i32, rows: i32) {
    super(sketch, "RectArray", [x, y, w, h, columns as f64, rows as f64]);
  }
  /// The middle of a cell.
  cell(column: i32, row: i32): Place { return this.middle(column, row); }
  /// The line to the left of a column (or, one past the last, to its
  /// right), and the line above a row.
  column(i: i32): Line { return this.line("column", i); }
  row(i: i32): Line { return this.line("row", i); }
  get left(): Line { return this.column(0); }
  get right(): Line { return this.column(this.columns); }
  get top(): Line { return this.row(0); }
  get bottom(): Line { return this.row(this.rows); }
  get topLeft(): Point { return this.top.start; }
  get topRight(): Point { return this.top.end; }
  get bottomLeft(): Point { return this.left.end; }
  get bottomRight(): Point { return this.right.end; }
  get columns(): i32 { return this.value("columns") as i32; }
  get rows(): i32 { return this.value("rows") as i32; }
}

/// Columns round a centre, clockwise from its first ray, and rings out from it.
export class PolarArray extends Cells {
  constructor(sketch: u32, x: f64, y: f64, r: f64, columns: i32, rings: i32, sweep: f64, first: f64) {
    super(sketch, "PolarArray", [x, y, r, first, sweep, columns as f64, rings as f64]);
  }
  /// The middle of a cell.
  cell(column: i32, ring: i32 = 0): Place { return this.middle(column, ring); }
  /// The line from the centre beside a column. It ends on the outer ring.
  ray(i: i32): Line { return this.line("ray", i); }
  get centre(): Point { return this.point("centre"); }
  get columns(): i32 { return this.value("columns") as i32; }
  get rings(): i32 { return this.value("rings") as i32; }
}

/// What a script exports to be made: its `$prop` fields are the parameters,
/// and its `$derived` fields that are a `Solid` what is made of them; only the
/// one called `solid` where there is one.
@reflect export abstract class Part {}

// Rules, for hold(). Sizes are in mm and angles in degrees where they are
// plain numbers.

enum Rule {
  fix, join, on, level, upright, parallel, perpendicular, distance, distanceX, distanceY, distanceTo,
  radius, angle, direction, tangent, equal, symmetric,
}

function rule(kind: Rule, a: Curve, aRole: u32, b: Curve | null = null, bRole: u32 = 0, v: f64 = 0, w: f64 = 0, c: Curve | null = null): void {
  if (a.id == 0 || (b && b.id == 0) || (c && c.id == 0)) abort("a rule for a line, arc or circle that nothing has drawn in a sketch");
  if ((b && b.sketch != a.sketch) || (c && c.sketch != a.sketch)) abort("a rule between two sketches");
  say(g_sketch_rule(a.sketch, kind, a.id, aRole, b ? b.id : 0, bRole, c ? c.id : 0, v, w));
}
function between(kind: Rule, p: Point, q: Point, v: f64 = 0, line: Line | null = null): void {
  rule(kind, p.curve, p.role, q.curve, q.role, v, 0, line);
}

/// A point held at (x, y).
@multi export function fix(p: Point, x: f64, y: f64): void { rule(Rule.fix, p.curve, p.role, null, 0, x, y); }
@multi export function fix(p: Point, x: f64<mm>, y: f64<mm>): void { fix(p, x as f64, y as f64); }
/// Two points in one place.
export function join(p: Point, q: Point): void { between(Rule.join, p, q); }
/// A point on a line (or straight on from it), an arc or a circle.
export function on(p: Point, c: Curve): void { rule(Rule.on, p.curve, p.role, c); }
/// Along x.
@multi export function level(l: Line): void { rule(Rule.level, l, 0); }
@multi export function level(p: Point, q: Point): void { between(Rule.level, p, q); }
/// Along y.
@multi export function upright(l: Line): void { rule(Rule.upright, l, 0); }
@multi export function upright(p: Point, q: Point): void { between(Rule.upright, p, q); }
export function parallel(a: Line, b: Line): void { rule(Rule.parallel, a, 0, b); }
export function perpendicular(a: Line, b: Line): void { rule(Rule.perpendicular, a, 0, b); }
/// How far apart, on the side they are drawn on.
@multi export function distance(p: Point, q: Point, d: f64): void { between(Rule.distance, p, q, d); }
@multi export function distance(p: Point, q: Point, d: f64<mm>): void { distance(p, q, d as f64); }
@multi export function distance(p: Point, l: Line, d: f64): void { rule(Rule.distanceTo, p.curve, p.role, l, 0, d); }
@multi export function distance(p: Point, l: Line, d: f64<mm>): void { distance(p, l, d as f64); }
@multi export function distanceX(p: Point, q: Point, d: f64): void { between(Rule.distanceX, p, q, d); }
@multi export function distanceX(p: Point, q: Point, d: f64<mm>): void { distanceX(p, q, d as f64); }
@multi export function distanceY(p: Point, q: Point, d: f64): void { between(Rule.distanceY, p, q, d); }
@multi export function distanceY(p: Point, q: Point, d: f64<mm>): void { distanceY(p, q, d as f64); }
@multi export function length(l: Line, d: f64): void { distance(l.start, l.end, d); }
@multi export function length(l: Line, d: f64<mm>): void { distance(l.start, l.end, d as f64); }
@multi export function radius(c: Round, r: f64): void { rule(Rule.radius, c, 0, null, 0, r); }
@multi export function radius(c: Round, r: f64<mm>): void { radius(c, r as f64); }
@multi export function diameter(c: Round, d: f64): void { radius(c, d / 2); }
@multi export function diameter(c: Round, d: f64<mm>): void { radius(c, d as f64 / 2); }
/// From a's direction to b's, anticlockwise; a line's is from start to end.
@multi export function angle(a: Line, b: Line, t: f64): void { rule(Rule.angle, a, 0, b, 0, t); }
@multi export function angle(a: Line, b: Line, t: f64<deg>): void { angle(a, b, t as f64); }
/// A line's direction, anticlockwise from x.
@multi export function direction(l: Line, t: f64): void { rule(Rule.direction, l, 0, null, 0, t); }
@multi export function direction(l: Line, t: f64<deg>): void { direction(l, t as f64); }
/// A line and a round one, or two round ones, touching.
@multi export function tangent(a: Curve, b: Round): void { rule(Rule.tangent, a, 0, b); }
/// As long, or as round.
@multi export function equal(a: Line, b: Line): void { rule(Rule.equal, a, 0, b); }
@multi export function equal(a: Round, b: Round): void { rule(Rule.equal, a, 0, b); }
/// Two points mirrored about a line.
export function symmetric(p: Point, q: Point, about: Line): void { between(Rule.symmetric, p, q, 0, about); }

/// A composite's size, or how many it has of something, by the name
/// zparades gives it: mm, degrees or a count.
@multi export function size(c: Composite, name: string, v: f64): void {
  const b = String.UTF8.encode(name);
  say(g_object_size(c.sketch, c.id, changetype<usize>(b), <usize>b.byteLength, v));
}
@multi export function size(c: Composite, name: string, v: f64<mm>): void { size(c, name, v as f64); }
@multi export function size(c: Composite, name: string, v: f64<deg>): void { size(c, name, v as f64); }
/// A width and a height.
@multi export function size(c: Rect, w: f64<mm>, h: f64<mm>): void { size(c, "w", w); size(c, "h", h); }
@multi export function size(c: Rect, w: f64, h: f64): void { size(c, "w", w); size(c, "h", h); }
@multi export function size(c: RoundRect, w: f64<mm>, h: f64<mm>): void { size(c, "w", w); size(c, "h", h); }
@multi export function size(c: RoundRect, w: f64, h: f64): void { size(c, "w", w); size(c, "h", h); }
@multi export function size(c: RectArray, w: f64<mm>, h: f64<mm>): void { length(c.top, w); length(c.left, h); }
@multi export function size(c: RectArray, w: f64, h: f64): void { length(c.top, w); length(c.left, h); }
/// Its corners' radius, or its ends'.
@multi export function radius(c: RoundRect, r: f64): void { size(c, "r", r); }
@multi export function radius(c: RoundRect, r: f64<mm>): void { size(c, "r", r); }
@multi export function radius(c: Slot, r: f64): void { size(c, "r", r); }
@multi export function radius(c: Slot, r: f64<mm>): void { size(c, "r", r); }
/// Between the middles of its ends, and the direction from the first to the second.
@multi export function length(c: Slot, d: f64): void { size(c, "length", d); }
@multi export function length(c: Slot, d: f64<mm>): void { size(c, "length", d); }
@multi export function direction(c: Slot, t: f64): void { size(c, "angle", t); }
@multi export function direction(c: Slot, t: f64<deg>): void { size(c, "angle", t); }
/// How many. It is made again, where it was, and what held its parts holds
/// the new ones; give it before the rules that name them.
export function sides(c: RegularPolygon, n: i32): void { size(c, "sides", n as f64); }
export function cells(c: RectArray, columns: i32, rows: i32): void {
  size(c, "columns", columns as f64);
  size(c, "rows", rows as f64);
}
export function columns(c: PolarArray, n: i32): void { size(c, "columns", n as f64); }

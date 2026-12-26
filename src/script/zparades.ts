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
@external("zparades", "volume") declare function g_volume(s: u32, out: usize): i32;
@external("zparades", "release") declare function g_release(h: u32): i32;
@external("zparades", "result") declare function g_result(s: u32): i32;
@external("zparades", "error") declare function g_error(buf: usize, len: usize): i32;
@external("zparades", "log") declare function g_log(p: usize, len: usize): void;

@external("zparades", "sketch_new") declare function g_sketch_new(object: usize, out: usize): i32;
@external("zparades", "draw_line") declare function g_draw_line(s: u32, who: usize, x0: f64, y0: f64, x1: f64, y1: f64, out: usize): i32;
@external("zparades", "draw_arc") declare function g_draw_arc(s: u32, who: usize, cx: f64, cy: f64, x0: f64, y0: f64, x1: f64, y1: f64, out: usize): i32;
@external("zparades", "draw_circle") declare function g_draw_circle(s: u32, who: usize, cx: f64, cy: f64, r: f64, out: usize): i32;
@external("zparades", "sketch_join") declare function g_sketch_join(s: u32, a: u32, aRole: u32, b: u32, bRole: u32): i32;
@external("zparades", "sketch_guide") declare function g_sketch_guide(s: u32, id: u32): i32;
@external("zparades", "sketch_hold") declare function g_sketch_hold(s: u32): i32;
@external("zparades", "sketch_rule") declare function g_sketch_rule(s: u32, kind: u32, a: u32, aRole: u32, b: u32, bRole: u32, c: u32, v: f64, w: f64): i32;
@external("zparades", "sketch_solve") declare function g_sketch_solve(s: u32, out: usize): i32;
@external("zparades", "sketch_point") declare function g_sketch_point(s: u32, id: u32, role: u32, x: usize, y: usize): i32;
@external("zparades", "sketch_radius") declare function g_sketch_radius(s: u32, id: u32, out: usize): i32;
@external("zparades", "sketch_face") declare function g_sketch_face(s: u32, out: usize): i32;
@external("zparades", "sketch_face_of") declare function g_sketch_face_of(s: u32, ids: usize, n: usize, out: usize): i32;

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

/// A point of something in a sketch; `x` and `y` are where it is once the
/// sketch is solved.
export class Point {
  constructor(public curve: Curve, public role: u32) {}
  get x(): f64<mm> { this.find(); return load<f64>(OUT) as f64<mm>; }
  get y(): f64<mm> { this.find(); return load<f64>(OUT, 8) as f64<mm>; }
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
@gom export abstract class Sketch {
  /// Its number on the host.
  sketch: u32 = newSketch(changetype<usize>(this));
  /// How often it was solved; whatever reads a place or a face depends on it.
  placed: u32 = $derived(place(this));

  hold(): void {}

  /// A path drawn in it, starting at (x, y).
  @multi path(x: f64, y: f64): Path { return Path.in(this.sketch, x, y); }
  @multi path(x: f64<mm>, y: f64<mm>): Path { return Path.in(this.sketch, x as f64, y as f64); }
  @multi circle(x: f64, y: f64, r: f64, into: Circle | null = null): Circle {
    const c = into ? into : new Circle();
    fresh(c);
    say(g_draw_circle(this.sketch, changetype<usize>(c), x, y, r, OUT));
    c.sketch = this.sketch;
    c.id = load<u32>(OUT);
    c.drawn = true;
    return c;
  }
  @multi circle(x: f64<mm>, y: f64<mm>, r: f64<mm>, into: Circle | null = null): Circle {
    return this.circle(x as f64, y as f64, r as f64, into);
  }
  /// The region within all that is drawn, what lies inside it cut out.
  get face(): Face {
    say(g_sketch_face(this.sketch, OUT));
    return new Face(load<u32>(OUT));
  }
}

/// What a script exports to be made: its `$prop` fields are the parameters,
/// and its `$derived` fields that are a `Solid` what is made of them; only the
/// one called `solid` where there is one.
@gom export abstract class Part {}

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

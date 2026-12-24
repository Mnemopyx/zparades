//! A document of named, coloured parts for other programs (OCCT's XDE):
//! written as STEP (exact), or meshed and written as glTF 2.0 or OBJ.

const std = @import("std");
const solid = @import("solid.zig");
const mesh = @import("mesh.zig");
const hooks = @import("hooks.zig");
const d = solid.d;

const Shape = solid.Shape;
const Segment = @import("zparades").curve.Segment;
pub const Stop = hooks.Stop;
pub const Error = solid.Error || error{
    /// Writing the file failed.
    WriteFailed,
};

pub const Doc = struct {
    h: d.Handle(d.TDocStd_Document) = .{},

    pub fn init(doc: *Doc) Error!void {
        mesh.silence();
        var app = try d.XCAFApp_Application.GetApplication();
        defer app.release();
        solid.setup.lock();
        defer solid.setup.unlock();
        var fmt: d.TCollection_ExtendedString = undefined;
        try fmt.init("MDTV-XCAF", false);
        defer fmt.deinit();
        doc.* = .{};
        try app.get().as(d.TDocStd_Application).NewDocument(&fmt, &doc.h);
    }

    pub fn deinit(doc: *Doc) void {
        if (d.XCAFApp_Application.GetApplication()) |app0| {
            var app = app0;
            defer app.release();
            solid.setup.lock();
            defer solid.setup.unlock();
            app.get().as(d.TDocStd_Application).Close(&doc.h) catch {};
        } else |_| {}
        doc.h.release();
    }

    /// Adds a shape as one named part, coloured (sRGB 0..1) on its surfaces,
    /// and as a whole too when `general` (a copy: the shape can go after).
    pub fn add(doc: *Doc, name: [:0]const u8, rgb: [3]f64, s: *const d.TopoDS_Shape, general: bool) Error!void {
        var main_ = try doc.h.get().Main();
        defer main_.deinit();
        var shapes = try d.XCAFDoc_DocumentTool.ShapeTool(&main_);
        defer shapes.release();
        var colors = try d.XCAFDoc_DocumentTool.ColorTool(&main_);
        defer colors.release();
        var label = try shapes.get().AddShape(s, false, true);
        defer label.deinit();
        var n: d.TCollection_ExtendedString = undefined;
        try n.init(name.ptr, true);
        defer n.deinit();
        var attr = try d.TDataStd_Name.Set(&label, &n);
        attr.release();
        var c: d.Quantity_Color = undefined;
        try c.init(rgb[0], rgb[1], rgb[2], .sRGB);
        defer c.deinit();
        if (general) try colors.get().SetColor(&label, &c, .ColorGen);
        try colors.get().SetColor(&label, &c, .ColorSurf);
    }

    pub fn addSolid(doc: *Doc, name: [:0]const u8, rgb: [3]f64, s: *const Shape) Error!void {
        return doc.add(name, rgb, &s.s, true);
    }

    /// Adds one planar face on z = 0: `wires[0]` its outer boundary, the rest
    /// its holes (their directions fixed from containment). Returns its area.
    pub fn addFace(doc: *Doc, name: [:0]const u8, rgb: [3]f64, wires: []const []const Segment) Error!f64 {
        var f = try solid.face(.{}, wires);
        defer f.deinit();
        var props: d.GProp_GProps = undefined;
        try props.init();
        defer props.deinit();
        try d.BRepGProp.SurfaceProperties(solid.shapeOf(&f), &props, false, false);
        try doc.add(name, rgb, solid.shapeOf(&f), false);
        return props.Mass();
    }

    /// Written as STEP into `out` (its flush the caller's), asking `stop` as
    /// it goes: nothing it has written by then is a whole file.
    pub fn writeStep(doc: *Doc, out: *std.Io.Writer, stop: ?Stop) (Error || error{Canceled})!void {
        var w: d.STEPCAFControl_Writer = undefined;
        {
            solid.setup.lock();
            defer solid.setup.unlock();
            try w.init();
        }
        defer w.deinit();
        try w.SetColorMode(true);
        try w.SetNameMode(true);
        // Parting vertices that wires share takes OCCT as long as all the
        // rest where a face has hundreds of holes, so it is only asked for
        // where there are any: the file is the same.
        try hooks.setHealing(&w, .{ .split_common_vertex = try doc.sharesVertices(stop) });
        var asking: hooks.Asking = undefined;
        try asking.init(stop);
        defer asking.deinit();
        const done = w.Transfer(&doc.h, .AsIs, null, &asking.range);
        if (asking.stopped) return error.Canceled;
        if (!try done) return error.WriteFailed;
        try hooks.writeStep(&w, out, stop);
    }

    /// As `writeStep`, into the file at `path`: it is there once it is
    /// whole, in place of what was. Its size.
    pub fn saveStep(doc: *Doc, io: std.Io, path: []const u8, stop: ?Stop) (Error || error{Canceled})!u64 {
        var file = std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true }) catch return error.WriteFailed;
        defer file.deinit(io);
        var buf: [1 << 16]u8 = undefined;
        var fw = file.file.writer(io, &buf);
        try doc.writeStep(&fw.interface, stop);
        fw.interface.flush() catch return error.WriteFailed;
        const size = fw.pos;
        file.replace(io) catch return error.WriteFailed;
        return size;
    }

    /// Whether two wires of one face share a vertex, anywhere in it.
    pub fn sharesVertices(doc: *Doc, stop: ?Stop) (Error || error{Canceled})!bool {
        var main_ = try doc.h.get().Main();
        defer main_.deinit();
        var shapes = try d.XCAFDoc_DocumentTool.ShapeTool(&main_);
        defer shapes.release();
        var labels: d.LabelSequence = undefined;
        try labels.init();
        defer labels.deinit();
        try shapes.get().GetFreeShapes(&labels);
        for (0..@intCast(labels.asConst(d.NCollection_BaseSequence).Length())) |i| {
            var sh = try d.XCAFDoc_ShapeTool.GetShape(try labels.Value(@intCast(i + 1)));
            defer sh.deinit();
            if (try sharesVerticesIn(&sh, stop)) return true;
        }
        return false;
    }

    /// Every part meshed within `deflection` mm, for the mesh writers.
    fn meshAll(doc: *Doc, deflection: f64) Error!void {
        var main_ = try doc.h.get().Main();
        defer main_.deinit();
        var shapes = try d.XCAFDoc_DocumentTool.ShapeTool(&main_);
        defer shapes.release();
        var labels: d.LabelSequence = undefined;
        try labels.init();
        defer labels.deinit();
        try shapes.get().GetFreeShapes(&labels);
        const n = labels.asConst(d.NCollection_BaseSequence).Length();
        var i: c_int = 1;
        while (i <= n) : (i += 1) {
            var sh = try d.XCAFDoc_ShapeTool.GetShape(try labels.Value(i));
            defer sh.deinit();
            var m: d.BRepMesh_IncrementalMesh = undefined;
            try m.init(&sh, deflection, false, 0.5, true);
            m.deinit();
        }
    }

    /// The parts meshed and written as glTF 2.0 (metres, y up; `binary`: one
    /// .glb, else .gltf with a .bin beside it), its asset's generator named.
    pub fn writeGltf(doc: *Doc, path: [:0]const u8, deflection: f64, binary: bool, generator: [:0]const u8) Error!void {
        try doc.meshAll(deflection);
        var p: d.TCollection_AsciiString = undefined;
        try p.init(path.ptr);
        defer p.deinit();
        var w = try d.RWGltf_CafWriter.new(&p, binary);
        defer w.release();
        // Ours: mm, z up; glTF: metres, y up.
        const conv = try w.get().ChangeCoordinateSystemConverter();
        try conv.SetInputLengthUnit(0.001);
        try conv.SetInputCoordinateSystem(.posYfwd_posZup);
        try w.get().SetTransformationFormat(.Compact);
        var meta: d.IndexedDataMapOfStringString = undefined;
        try meta.init();
        defer meta.deinit();
        var k: d.TCollection_AsciiString = undefined;
        try k.init("generator");
        defer k.deinit();
        var v: d.TCollection_AsciiString = undefined;
        try v.init(generator.ptr);
        defer v.deinit();
        _ = try meta.Add(&k, &v);
        var pr: solid.Progress = undefined;
        try pr.init();
        defer pr.deinit();
        if (!try w.get().Perform(&doc.h, &meta, &pr.r)) return error.WriteFailed;
    }

    /// The parts meshed and written as Wavefront OBJ (mm, z up, as slicers
    /// read it; a .mtl beside it for the colours).
    pub fn writeObj(doc: *Doc, path: [:0]const u8, deflection: f64) Error!void {
        try doc.meshAll(deflection);
        var p: d.TCollection_AsciiString = undefined;
        try p.init(path.ptr);
        defer p.deinit();
        var w = try d.RWObj_CafWriter.new(&p);
        defer w.release();
        const conv = try w.get().ChangeCoordinateSystemConverter();
        try conv.SetInputLengthUnit(0.001);
        try conv.SetOutputLengthUnit(0.001);
        var meta: d.IndexedDataMapOfStringString = undefined;
        try meta.init();
        defer meta.deinit();
        var pr: solid.Progress = undefined;
        try pr.init();
        defer pr.deinit();
        if (!try w.get().Perform(&doc.h, &meta, &pr.r)) return error.WriteFailed;
    }
};

/// Whether two wires of one face of `sh` share a vertex.
fn sharesVerticesIn(sh: *const d.TopoDS_Shape, stop: ?Stop) (Error || error{Canceled})!bool {
    var faces: solid.Explorer = undefined;
    try faces.init(sh, .FACE);
    defer faces.deinit();
    var faces_on = false;
    while (try faces.next(&faces_on)) |f| {
        var seen: solid.ShapeMap = undefined;
        try seen.init();
        defer seen.deinit();
        var wires: solid.Explorer = undefined;
        try wires.init(f, .WIRE);
        defer wires.deinit();
        var wires_on = false;
        // What the wires before this one have, by number in `seen`.
        var before: usize = 0;
        while (try wires.next(&wires_on)) |w| : (before = seen.count()) {
            try Stop.check(stop);
            var vertices: solid.Explorer = undefined;
            try vertices.init(w, .VERTEX);
            defer vertices.deinit();
            var vertices_on = false;
            while (try vertices.next(&vertices_on)) |v| if (try seen.add(v) <= before) return true;
        }
    }
    return false;
}

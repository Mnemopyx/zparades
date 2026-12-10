//! A document of named, coloured parts for other programs (OCCT's XDE):
//! written as STEP (exact), or meshed and written as glTF 2.0 or OBJ.

const std = @import("std");
const solid = @import("solid.zig");
const mesh = @import("mesh.zig");
const d = solid.d;

const Shape = solid.Shape;
const Segment = @import("graven_topo").curve.Segment;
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

    pub fn writeStep(doc: *Doc, path: [:0]const u8) Error!void {
        var w: d.STEPCAFControl_Writer = undefined;
        try w.init();
        defer w.deinit();
        try w.SetColorMode(true);
        try w.SetNameMode(true);
        var pr: solid.Progress = undefined;
        try pr.init();
        defer pr.deinit();
        if (!try w.Transfer(&doc.h, .AsIs, null, &pr.r)) return error.WriteFailed;
        if (try w.Write(path.ptr) != .RetDone) return error.WriteFailed;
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

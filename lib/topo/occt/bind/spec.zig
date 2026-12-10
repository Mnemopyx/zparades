//! What of OCCT 8.0.1 Graven binds directly (`zig build occt-bind`
//! regenerates `../direct.zig` and `../direct.cpp` from it). Only what
//! Graven needs: 2D curves into wires and faces, extrusions, cuts and
//! sweeps, and volumes to check them by.
//!
//! A class is named as C++ spells it (`NCollection_Array1<gp_Pnt>` for a
//! template specialisation, given a Zig name). A method is named with its
//! signature as clang prints it (`void (const gp_Pnt &, const gp_Pnt &)`,
//! sugared or not); its Zig name is its C++ name unless given (needed for
//! overloads). A constructor is named as its class (Zig `init`, or `new`
//! for a transient, which makes a `Handle`).

pub const Kind = enum {
    /// Fields mirrored in Zig, made and moved as Zig values.
    value,
    /// An opaque block of the class's size, made in place (`init` into
    /// memory the caller owns, `deinit` to destroy).
    object,
    /// A Standard_Transient: made on OCCT's heap and held by `Handle(T)`.
    transient,
    /// Static functions only.
    static,
};

pub const Method = struct {
    name: []const u8,
    sig: []const u8,
    zig: ?[]const u8 = null,
};

pub const Class = struct {
    cpp: []const u8,
    zig: ?[]const u8 = null,
    kind: Kind,
    /// The header to include; default the class's name (before any `<`)
    /// with `.hxx`.
    header: ?[]const u8 = null,
    methods: []const Method = &.{},
    /// An object that may be moved with memcpy (it holds no pointer into
    /// itself): methods return it by value and `clone` copies it.
    relocatable: bool = false,
};

const shape_methods = [_]Method{
    .{ .name = "IsNull", .sig = "bool () const" },
    .{ .name = "IsSame", .sig = "bool (const TopoDS_Shape &) const" },
    .{ .name = "Closed", .sig = "bool () const", .zig = "isClosed" },
};

pub const classes = [_]Class{
    // Values.
    .{ .cpp = "gp_XYZ", .kind = .value },
    .{ .cpp = "gp_Pnt", .kind = .value },
    .{ .cpp = "gp_Vec", .kind = .value },
    .{ .cpp = "gp_Dir", .kind = .value, .methods = &.{
        .{ .name = "gp_Dir", .sig = "void (const double, const double, const double)" },
    } },
    .{ .cpp = "gp_Ax1", .kind = .value },
    .{ .cpp = "gp_Ax2", .kind = .value, .methods = &.{
        .{ .name = "gp_Ax2", .sig = "void (const gp_Pnt &, const gp_Dir &, const gp_Dir &)" },
    } },
    .{ .cpp = "gp_Ax3", .kind = .value },
    .{ .cpp = "gp_Pln", .kind = .value, .methods = &.{
        .{ .name = "gp_Pln", .sig = "void (const gp_Pnt &, const gp_Dir &)" },
    } },

    // Shapes.
    .{ .cpp = "TopoDS_Shape", .kind = .object, .relocatable = true, .methods = &shape_methods },
    .{ .cpp = "TopoDS_Edge", .kind = .object, .relocatable = true },
    .{ .cpp = "TopoDS_Wire", .kind = .object, .relocatable = true },
    .{ .cpp = "TopoDS_Face", .kind = .object, .relocatable = true },
    .{ .cpp = "Message_ProgressRange", .kind = .object, .methods = &.{
        .{ .name = "Message_ProgressRange", .sig = "void ()" },
    } },

    // Curves.
    .{ .cpp = "Standard_Transient", .kind = .transient },
    .{ .cpp = "Geom_Geometry", .kind = .transient },
    .{ .cpp = "Geom_Curve", .kind = .transient },
    .{ .cpp = "Geom_Conic", .kind = .transient },
    .{ .cpp = "Geom_BoundedCurve", .kind = .transient },
    .{ .cpp = "Geom_Circle", .kind = .transient, .methods = &.{
        .{ .name = "Geom_Circle", .sig = "void (const gp_Ax2 &, const double)" },
    } },
    .{ .cpp = "Geom_Ellipse", .kind = .transient, .methods = &.{
        .{ .name = "Geom_Ellipse", .sig = "void (const gp_Ax2 &, const double, const double)" },
    } },
    .{ .cpp = "Geom_BezierCurve", .kind = .transient, .methods = &.{
        .{ .name = "Geom_BezierCurve", .sig = "void (const NCollection_Array1<gp_Pnt> &)" },
        .{ .name = "Geom_BezierCurve", .sig = "void (const NCollection_Array1<gp_Pnt> &, const NCollection_Array1<double> &)", .zig = "newRational" },
    } },
    .{ .cpp = "NCollection_Array1<gp_Pnt>", .zig = "Array1OfPnt", .kind = .object, .methods = &.{
        .{ .name = "NCollection_Array1", .sig = "void (const int, const int)" },
        .{ .name = "SetValue", .sig = "void (const int, const gp_Pnt &)" },
    } },
    .{ .cpp = "NCollection_Array1<double>", .zig = "Array1OfReal", .kind = .object, .methods = &.{
        .{ .name = "NCollection_Array1", .sig = "void (const int, const int)" },
        .{ .name = "SetValue", .sig = "void (const int, const double &)" },
    } },

    // Builders.
    .{ .cpp = "BRepBuilderAPI_Command", .kind = .object, .methods = &.{
        .{ .name = "IsDone", .sig = "bool () const" },
    } },
    .{ .cpp = "BRepBuilderAPI_MakeShape", .kind = .object, .methods = &.{
        .{ .name = "Shape", .sig = "const TopoDS_Shape &()" },
        .{ .name = "Build", .sig = "void (const Message_ProgressRange &)" },
    } },
    .{ .cpp = "BRepBuilderAPI_MakeEdge", .kind = .object, .methods = &.{
        .{ .name = "BRepBuilderAPI_MakeEdge", .sig = "void (const gp_Pnt &, const gp_Pnt &)" },
        .{ .name = "BRepBuilderAPI_MakeEdge", .sig = "void (const occ::handle<Geom_Curve> &)", .zig = "initCurve" },
        .{ .name = "BRepBuilderAPI_MakeEdge", .sig = "void (const occ::handle<Geom_Curve> &, const double, const double)", .zig = "initCurveRange" },
        .{ .name = "Edge", .sig = "const TopoDS_Edge &()" },
    } },
    .{ .cpp = "BRepBuilderAPI_MakeWire", .kind = .object, .methods = &.{
        .{ .name = "BRepBuilderAPI_MakeWire", .sig = "void ()" },
        .{ .name = "Add", .sig = "void (const TopoDS_Edge &)" },
        .{ .name = "Wire", .sig = "const TopoDS_Wire &()" },
    } },
    .{ .cpp = "BRepBuilderAPI_MakeFace", .kind = .object, .methods = &.{
        .{ .name = "BRepBuilderAPI_MakeFace", .sig = "void (const gp_Pln &, const TopoDS_Wire &, const bool)" },
        .{ .name = "Add", .sig = "void (const TopoDS_Wire &)" },
        .{ .name = "Face", .sig = "const TopoDS_Face &() const" },
    } },
    .{ .cpp = "ShapeFix_Root", .kind = .object },
    .{ .cpp = "ShapeFix_Face", .kind = .object, .methods = &.{
        .{ .name = "ShapeFix_Face", .sig = "void (const TopoDS_Face &)" },
        .{ .name = "FixOrientation", .sig = "bool ()" },
        .{ .name = "Perform", .sig = "bool (const Message_ProgressRange &)" },
        .{ .name = "Face", .sig = "TopoDS_Face () const" },
    } },
    .{ .cpp = "BRepPrimAPI_MakeSweep", .kind = .object },
    .{ .cpp = "BRepPrimAPI_MakePrism", .kind = .object, .methods = &.{
        .{ .name = "BRepPrimAPI_MakePrism", .sig = "void (const TopoDS_Shape &, const gp_Vec &, const bool, const bool)" },
    } },
    .{ .cpp = "BRepAlgoAPI_Algo", .kind = .object },
    .{ .cpp = "BRepAlgoAPI_BuilderAlgo", .kind = .object },
    .{ .cpp = "BRepAlgoAPI_BooleanOperation", .kind = .object },
    .{ .cpp = "BRepAlgoAPI_Cut", .kind = .object, .methods = &.{
        .{ .name = "BRepAlgoAPI_Cut", .sig = "void (const TopoDS_Shape &, const TopoDS_Shape &, const Message_ProgressRange &)" },
    } },
    .{ .cpp = "BRepOffsetAPI_MakePipeShell", .kind = .object, .methods = &.{
        .{ .name = "BRepOffsetAPI_MakePipeShell", .sig = "void (const TopoDS_Wire &)" },
        .{ .name = "SetMode", .sig = "void (const gp_Dir &)", .zig = "SetModeBinormal" },
        .{ .name = "Add", .sig = "void (const TopoDS_Shape &, const bool, const bool)" },
        .{ .name = "Build", .sig = "void (const Message_ProgressRange &)" },
        .{ .name = "MakeSolid", .sig = "bool ()" },
    } },

    // Measures.
    .{ .cpp = "GProp_GProps", .kind = .object, .methods = &.{
        .{ .name = "GProp_GProps", .sig = "void ()" },
        .{ .name = "Mass", .sig = "double () const" },
    } },
    .{ .cpp = "BRepGProp", .kind = .static, .methods = &.{
        .{ .name = "VolumeProperties", .sig = "void (const TopoDS_Shape &, GProp_GProps &, const bool, const bool, const bool)" },
        .{ .name = "SurfaceProperties", .sig = "void (const TopoDS_Shape &, GProp_GProps &, const bool, const bool)" },
    } },
};

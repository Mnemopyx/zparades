//! What of OCCT 8.0.1 zparades binds directly (`zig build occt-bind`
//! regenerates `../direct.zig` and `../direct.cpp` from it). Only what
//! zparades needs: 2D curves into wires and faces, extrusions, cuts and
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
    /// A C++ enum: a Zig enum of its values.
    enumeration,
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
    /// The headers to include, separated by commas; default the class's
    /// name (before any `<`) with `.hxx`.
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
    .{ .name = "ShapeType", .sig = "TopAbs_ShapeEnum () const" },
    .{ .name = "Orientation", .sig = "TopAbs_Orientation () const" },
    .{ .name = "Orientation", .sig = "void (const TopAbs_Orientation)", .zig = "setOrientation" },
    .{ .name = "Oriented", .sig = "TopoDS_Shape (const TopAbs_Orientation) const" },
    .{ .name = "Reverse", .sig = "void ()" },
};

const ext_map = "NCollection_IndexedDataMap<TCollection_AsciiString, TCollection_AsciiString>";

pub const classes = [_]Class{
    // Enums.
    .{ .cpp = "TopAbs_ShapeEnum", .kind = .enumeration },
    .{ .cpp = "TopAbs_Orientation", .kind = .enumeration },
    .{ .cpp = "TopAbs_State", .kind = .enumeration },
    .{ .cpp = "GeomAbs_SurfaceType", .kind = .enumeration },
    .{ .cpp = "GeomAbs_CurveType", .kind = .enumeration },
    .{ .cpp = "GeomAbs_Shape", .kind = .enumeration },
    .{ .cpp = "gp_TrsfForm", .kind = .enumeration },
    .{ .cpp = "IFSelect_ReturnStatus", .kind = .enumeration },
    .{ .cpp = "STEPControl_StepModelType", .kind = .enumeration },
    .{ .cpp = "XCAFDoc_ColorType", .kind = .enumeration },
    .{ .cpp = "Quantity_TypeOfColor", .kind = .enumeration },
    .{ .cpp = "RWMesh_CoordinateSystem", .kind = .enumeration },
    .{ .cpp = "RWGltf_WriterTrsfFormat", .kind = .enumeration },
    .{ .cpp = "ChFi3d_FilletShape", .kind = .enumeration },
    .{ .cpp = "Extrema_ExtFlag", .kind = .enumeration },
    .{ .cpp = "Extrema_ExtAlgo", .kind = .enumeration },
    .{ .cpp = "Convert_ParameterisationType", .kind = .enumeration },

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
    .{ .cpp = "gp_Ax3", .kind = .value, .methods = &.{
        .{ .name = "gp_Ax3", .sig = "void (const gp_Pnt &, const gp_Dir &, const gp_Dir &)" },
    } },
    .{ .cpp = "gp_Mat", .kind = .value },
    .{ .cpp = "gp_Trsf", .kind = .value, .methods = &.{
        .{ .name = "gp_Trsf", .sig = "void ()" },
        .{ .name = "SetTranslation", .sig = "void (const gp_Vec &)" },
        .{ .name = "SetMirror", .sig = "void (const gp_Ax2 &)", .zig = "SetMirrorPlane" },
        .{ .name = "SetTransformation", .sig = "void (const gp_Ax3 &, const gp_Ax3 &)", .zig = "SetTransformationFromTo" },
        .{ .name = "SetTransformation", .sig = "void (const gp_Ax3 &)" },
        .{ .name = "Invert", .sig = "void ()" },
        .{ .name = "Multiply", .sig = "void (const gp_Trsf &)" },
        .{ .name = "PreMultiply", .sig = "void (const gp_Trsf &)" },
        .{ .name = "Value", .sig = "double (const int, const int) const" },
    } },
    .{ .cpp = "Poly_Triangle", .kind = .value },
    .{ .cpp = "Bnd_Box", .kind = .value, .methods = &.{
        .{ .name = "Bnd_Box", .sig = "void ()" },
        .{ .name = "IsVoid", .sig = "bool () const" },
        .{ .name = "SquareExtent", .sig = "double () const" },
        .{ .name = "Get", .sig = "void (double &, double &, double &, double &, double &, double &) const" },
    } },
    .{ .cpp = "gp_Pln", .kind = .value, .methods = &.{
        .{ .name = "gp_Pln", .sig = "void (const gp_Pnt &, const gp_Dir &)" },
    } },

    // Shapes.
    .{ .cpp = "TopoDS_Shape", .kind = .object, .relocatable = true, .methods = &shape_methods },
    .{ .cpp = "TopoDS_Edge", .kind = .object, .relocatable = true },
    .{ .cpp = "TopoDS_Wire", .kind = .object, .relocatable = true },
    .{ .cpp = "TopoDS_Face", .kind = .object, .relocatable = true },
    .{ .cpp = "TopoDS_Compound", .kind = .object, .relocatable = true },
    .{ .cpp = "TopLoc_Location", .kind = .object, .relocatable = true, .methods = &.{
        .{ .name = "TopLoc_Location", .sig = "void ()" },
        .{ .name = "Transformation", .sig = "const gp_Trsf &() const" },
    } },
    .{ .cpp = "TopoDS_Builder", .kind = .object, .methods = &.{
        .{ .name = "MakeCompound", .sig = "void (TopoDS_Compound &) const" },
        .{ .name = "Add", .sig = "void (TopoDS_Shape &, const TopoDS_Shape &) const" },
    } },
    .{ .cpp = "BRep_Builder", .kind = .object, .methods = &.{
        .{ .name = "BRep_Builder", .sig = "void ()" },
    } },
    .{ .cpp = "TopExp_Explorer", .kind = .object, .methods = &.{
        .{ .name = "TopExp_Explorer", .sig = "void (const TopoDS_Shape &, const TopAbs_ShapeEnum, const TopAbs_ShapeEnum)" },
        .{ .name = "More", .sig = "bool () const" },
        .{ .name = "Next", .sig = "void ()" },
        .{ .name = "Current", .sig = "const TopoDS_Shape &() const" },
    } },
    .{ .cpp = "NCollection_BaseList", .kind = .object, .methods = &.{
        .{ .name = "Extent", .sig = "int () const" },
    } },
    .{ .cpp = "NCollection_List<TopoDS_Shape>", .zig = "ListOfShape", .kind = .object, .methods = &.{
        .{ .name = "NCollection_List", .sig = "void ()" },
        .{ .name = "Append", .sig = "TopoDS_Shape &(const TopoDS_Shape &)" },
        .{ .name = "First", .sig = "const TopoDS_Shape &() const" },
        .{ .name = "Last", .sig = "const TopoDS_Shape &() const" },
    } },
    .{ .cpp = "NCollection_TListIterator<TopoDS_Shape>", .zig = "ListOfShapeIterator", .header = "NCollection_TListIterator.hxx", .kind = .object, .methods = &.{
        .{ .name = "NCollection_TListIterator", .sig = "void (const NCollection_BaseList &)" },
        .{ .name = "More", .sig = "bool () const" },
        .{ .name = "Next", .sig = "void ()" },
        .{ .name = "Value", .sig = "const TopoDS_Shape &() const" },
    } },
    .{ .cpp = "NCollection_BaseMap", .kind = .object, .methods = &.{
        .{ .name = "Extent", .sig = "int () const" },
    } },
    .{ .cpp = "NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>", .zig = "IndexedMapOfShape", .header = "NCollection_IndexedMap.hxx,TopTools_ShapeMapHasher.hxx,TopoDS_Shape.hxx", .kind = .object, .methods = &.{
        .{ .name = "NCollection_IndexedMap", .sig = "void ()" },
        .{ .name = "Add", .sig = "int (const TopoDS_Shape &)" },
        .{ .name = "FindIndex", .sig = "int (const TopoDS_Shape &) const" },
        .{ .name = "FindKey", .sig = "const TopoDS_Shape &(const int) const" },
    } },
    .{ .cpp = "NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher>", .zig = "IndexedDataMapOfShapeListOfShape", .header = "NCollection_IndexedDataMap.hxx,NCollection_List.hxx,TopTools_ShapeMapHasher.hxx,TopoDS_Shape.hxx", .kind = .object, .methods = &.{
        .{ .name = "NCollection_IndexedDataMap", .sig = "void ()" },
        .{ .name = "FindIndex", .sig = "int (const TopoDS_Shape &) const" },
        .{ .name = "FindFromIndex", .sig = "const NCollection_List<TopoDS_Shape> &(const int) const" },
    } },
    .{ .cpp = "TopExp", .kind = .static, .methods = &.{
        .{ .name = "MapShapes", .sig = "void (const TopoDS_Shape &, const TopAbs_ShapeEnum, NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> &)" },
        .{ .name = "MapShapesAndAncestors", .sig = "void (const TopoDS_Shape &, const TopAbs_ShapeEnum, const TopAbs_ShapeEnum, NCollection_IndexedDataMap<TopoDS_Shape, NCollection_List<TopoDS_Shape>, TopTools_ShapeMapHasher> &)" },
    } },
    .{ .cpp = "TCollection_AsciiString", .kind = .object, .methods = &.{
        .{ .name = "TCollection_AsciiString", .sig = "void (const char *)" },
    } },
    .{ .cpp = "TCollection_ExtendedString", .kind = .object, .methods = &.{
        .{ .name = "TCollection_ExtendedString", .sig = "void (const char *, const bool)" },
    } },
    .{ .cpp = ext_map, .zig = "IndexedDataMapOfStringString", .header = "NCollection_IndexedDataMap.hxx,TCollection_AsciiString.hxx", .kind = .object, .methods = &.{
        .{ .name = "NCollection_IndexedDataMap", .sig = "void ()" },
        .{ .name = "Add", .sig = "int (const TCollection_AsciiString &, const TCollection_AsciiString &)" },
    } },
    .{ .cpp = "Message_ProgressRange", .kind = .object, .methods = &.{
        .{ .name = "Message_ProgressRange", .sig = "void ()" },
    } },

    // Curves.
    .{ .cpp = "Standard_Transient", .kind = .transient, .methods = &.{
        .{ .name = "IsKind", .sig = "bool (const char *const) const", .zig = "isKind" },
    } },
    .{ .cpp = "Geom_Geometry", .kind = .transient, .methods = &.{
        .{ .name = "Copy", .sig = "occ::handle<Geom_Geometry> () const" },
    } },
    .{ .cpp = "Geom_Curve", .kind = .transient, .methods = &.{
        .{ .name = "Value", .sig = "gp_Pnt (const double) const" },
    } },
    .{ .cpp = "Geom_Line", .kind = .transient },
    .{ .cpp = "Geom_Conic", .kind = .transient, .methods = &.{
        .{ .name = "Position", .sig = "const gp_Ax2 &() const" },
    } },
    .{ .cpp = "Geom_BoundedCurve", .kind = .transient },
    .{ .cpp = "Geom_TrimmedCurve", .kind = .transient, .methods = &.{
        .{ .name = "Geom_TrimmedCurve", .sig = "void (const occ::handle<Geom_Curve> &, const double, const double, const bool, const bool)" },
        .{ .name = "BasisCurve", .sig = "occ::handle<Geom_Curve> () const" },
    } },
    .{ .cpp = "Geom_Circle", .kind = .transient, .methods = &.{
        .{ .name = "Geom_Circle", .sig = "void (const gp_Ax2 &, const double)" },
        .{ .name = "Radius", .sig = "double () const" },
    } },
    .{ .cpp = "Geom_Ellipse", .kind = .transient, .methods = &.{
        .{ .name = "Geom_Ellipse", .sig = "void (const gp_Ax2 &, const double, const double)" },
        .{ .name = "MajorRadius", .sig = "double () const" },
        .{ .name = "MinorRadius", .sig = "double () const" },
    } },
    .{ .cpp = "Geom_BezierCurve", .kind = .transient, .methods = &.{
        .{ .name = "Geom_BezierCurve", .sig = "void (const NCollection_Array1<gp_Pnt> &)" },
        .{ .name = "Geom_BezierCurve", .sig = "void (const NCollection_Array1<gp_Pnt> &, const NCollection_Array1<double> &)", .zig = "newRational" },
        .{ .name = "Segment", .sig = "void (const double, const double)" },
        .{ .name = "NbPoles", .sig = "int () const" },
        .{ .name = "Pole", .sig = "const gp_Pnt &(const int) const" },
        .{ .name = "Weight", .sig = "double (const int) const" },
        .{ .name = "IsRational", .sig = "bool () const" },
    } },
    .{ .cpp = "Geom_BSplineCurve", .kind = .transient, .methods = &.{
        .{ .name = "Segment", .sig = "void (const double, const double, const double)" },
    } },
    .{ .cpp = "GeomConvert", .kind = .static, .methods = &.{
        .{ .name = "CurveToBSplineCurve", .sig = "occ::handle<Geom_BSplineCurve> (const occ::handle<Geom_Curve> &, const Convert_ParameterisationType)" },
    } },
    .{ .cpp = "GeomConvert_BSplineCurveToBezierCurve", .kind = .object, .methods = &.{
        .{ .name = "GeomConvert_BSplineCurveToBezierCurve", .sig = "void (const occ::handle<Geom_BSplineCurve> &)" },
        .{ .name = "NbArcs", .sig = "int () const" },
        .{ .name = "Arc", .sig = "occ::handle<Geom_BezierCurve> (const int)" },
    } },
    .{ .cpp = "GeomConvert_ApproxCurve", .kind = .object, .methods = &.{
        .{ .name = "GeomConvert_ApproxCurve", .sig = "void (const occ::handle<Geom_Curve> &, const double, const GeomAbs_Shape, const int, const int)" },
        .{ .name = "HasResult", .sig = "bool () const" },
        .{ .name = "Curve", .sig = "occ::handle<Geom_BSplineCurve> () const" },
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
        .{ .name = "Generated", .sig = "const NCollection_List<TopoDS_Shape> &(const TopoDS_Shape &)" },
        .{ .name = "Modified", .sig = "const NCollection_List<TopoDS_Shape> &(const TopoDS_Shape &)" },
        .{ .name = "IsDeleted", .sig = "bool (const TopoDS_Shape &)" },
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
        .{ .name = "Edge", .sig = "const TopoDS_Edge &() const" },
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
    .{ .cpp = "BRepPrimAPI_MakeSweep", .kind = .object, .methods = &.{
        .{ .name = "FirstShape", .sig = "TopoDS_Shape ()" },
        .{ .name = "LastShape", .sig = "TopoDS_Shape ()" },
    } },
    .{ .cpp = "BRepPrimAPI_MakePrism", .kind = .object, .methods = &.{
        .{ .name = "BRepPrimAPI_MakePrism", .sig = "void (const TopoDS_Shape &, const gp_Vec &, const bool, const bool)" },
    } },
    .{ .cpp = "BRepAlgoAPI_Algo", .kind = .object },
    .{ .cpp = "BRepAlgoAPI_BuilderAlgo", .kind = .object, .methods = &.{
        .{ .name = "SetArguments", .sig = "void (const NCollection_List<TopoDS_Shape> &)" },
        .{ .name = "History", .sig = "occ::handle<BRepTools_History> () const" },
    } },
    .{ .cpp = "BRepAlgoAPI_BooleanOperation", .kind = .object, .methods = &.{
        .{ .name = "SetTools", .sig = "void (const NCollection_List<TopoDS_Shape> &)" },
    } },
    .{ .cpp = "BRepAlgoAPI_Cut", .kind = .object, .methods = &.{
        .{ .name = "BRepAlgoAPI_Cut", .sig = "void (const TopoDS_Shape &, const TopoDS_Shape &, const Message_ProgressRange &)" },
    } },
    .{ .cpp = "BRepAlgoAPI_Fuse", .kind = .object, .methods = &.{
        .{ .name = "BRepAlgoAPI_Fuse", .sig = "void ()" },
        .{ .name = "BRepAlgoAPI_Fuse", .sig = "void (const TopoDS_Shape &, const TopoDS_Shape &, const Message_ProgressRange &)", .zig = "initPair" },
    } },
    .{ .cpp = "BRepAlgoAPI_Common", .kind = .object, .methods = &.{
        .{ .name = "BRepAlgoAPI_Common", .sig = "void (const TopoDS_Shape &, const TopoDS_Shape &, const Message_ProgressRange &)" },
    } },
    .{ .cpp = "BRepTools_History", .kind = .transient, .methods = &.{
        .{ .name = "IsRemoved", .sig = "bool (const TopoDS_Shape &) const" },
        .{ .name = "Modified", .sig = "const NCollection_List<TopoDS_Shape> &(const TopoDS_Shape &) const" },
        .{ .name = "Merge", .sig = "void (const occ::handle<BRepTools_History> &)" },
    } },
    .{ .cpp = "ShapeUpgrade_UnifySameDomain", .kind = .object, .methods = &.{
        .{ .name = "ShapeUpgrade_UnifySameDomain", .sig = "void (const TopoDS_Shape &, const bool, const bool, const bool)" },
        .{ .name = "Build", .sig = "void ()" },
        .{ .name = "Shape", .sig = "const TopoDS_Shape &() const" },
        .{ .name = "History", .sig = "occ::handle<BRepTools_History> &()" },
    } },
    .{ .cpp = "BRepOffsetAPI_MakePipeShell", .kind = .object, .methods = &.{
        .{ .name = "BRepOffsetAPI_MakePipeShell", .sig = "void (const TopoDS_Wire &)" },
        .{ .name = "SetMode", .sig = "void (const gp_Dir &)", .zig = "SetModeBinormal" },
        .{ .name = "Add", .sig = "void (const TopoDS_Shape &, const bool, const bool)" },
        .{ .name = "Build", .sig = "void (const Message_ProgressRange &)" },
        .{ .name = "MakeSolid", .sig = "bool ()" },
    } },
    .{ .cpp = "BRepPrimAPI_MakeOneAxis", .kind = .object },
    .{ .cpp = "BRepPrimAPI_MakeRevol", .kind = .object, .methods = &.{
        .{ .name = "BRepPrimAPI_MakeRevol", .sig = "void (const TopoDS_Shape &, const gp_Ax1 &, const double, const bool)" },
    } },
    .{ .cpp = "BRepBuilderAPI_ModifyShape", .kind = .object },
    .{ .cpp = "BRepBuilderAPI_Transform", .kind = .object, .methods = &.{
        .{ .name = "BRepBuilderAPI_Transform", .sig = "void (const TopoDS_Shape &, const gp_Trsf &, const bool, const bool)" },
    } },
    .{ .cpp = "BRepCheck_Analyzer", .kind = .object, .methods = &.{
        .{ .name = "BRepCheck_Analyzer", .sig = "void (const TopoDS_Shape &, const bool, const bool, const bool)" },
        .{ .name = "IsValid", .sig = "bool () const" },
    } },
    .{ .cpp = "BRepFilletAPI_LocalOperation", .kind = .object },
    .{ .cpp = "BRepFilletAPI_MakeFillet", .kind = .object, .methods = &.{
        .{ .name = "BRepFilletAPI_MakeFillet", .sig = "void (const TopoDS_Shape &, const ChFi3d_FilletShape)" },
        .{ .name = "Add", .sig = "void (const double, const TopoDS_Edge &)" },
    } },
    .{ .cpp = "BRepFilletAPI_MakeChamfer", .kind = .object, .methods = &.{
        .{ .name = "BRepFilletAPI_MakeChamfer", .sig = "void (const TopoDS_Shape &)" },
        .{ .name = "Add", .sig = "void (const double, const TopoDS_Edge &)" },
    } },
    .{ .cpp = "BRepOffsetAPI_MakeOffsetShape", .kind = .object },
    .{ .cpp = "BRepOffsetAPI_MakeThickSolid", .kind = .object, .methods = &.{
        .{ .name = "BRepOffsetAPI_MakeThickSolid", .sig = "void ()" },
        .{ .name = "MakeThickSolidBySimple", .sig = "void (const TopoDS_Shape &, const double)" },
    } },
    .{ .cpp = "BRepBuilderAPI_Sewing", .kind = .transient, .methods = &.{
        .{ .name = "BRepBuilderAPI_Sewing", .sig = "void (const double, const bool, const bool, const bool, const bool)" },
        .{ .name = "Add", .sig = "void (const TopoDS_Shape &)" },
        .{ .name = "Perform", .sig = "void (const Message_ProgressRange &)" },
        .{ .name = "SewedShape", .sig = "const TopoDS_Shape &() const" },
    } },
    .{ .cpp = "BRepExtrema_DistShapeShape", .kind = .object, .methods = &.{
        .{ .name = "BRepExtrema_DistShapeShape", .sig = "void (const TopoDS_Shape &, const TopoDS_Shape &, const Extrema_ExtFlag, const Extrema_ExtAlgo, const Message_ProgressRange &)" },
        .{ .name = "IsDone", .sig = "bool () const" },
        .{ .name = "Value", .sig = "double () const" },
    } },
    .{ .cpp = "BRepClass3d_SClassifier", .kind = .object, .methods = &.{
        .{ .name = "State", .sig = "TopAbs_State () const" },
    } },
    .{ .cpp = "BRepClass3d_SolidClassifier", .kind = .object, .methods = &.{
        .{ .name = "BRepClass3d_SolidClassifier", .sig = "void (const TopoDS_Shape &)" },
        .{ .name = "Perform", .sig = "void (const gp_Pnt &, const double)" },
    } },
    .{ .cpp = "BRepGProp_Face", .kind = .object, .methods = &.{
        .{ .name = "BRepGProp_Face", .sig = "void (const TopoDS_Face &, const bool)" },
        .{ .name = "Bounds", .sig = "void (double &, double &, double &, double &) const" },
        .{ .name = "Normal", .sig = "void (const double, const double, gp_Pnt &, gp_Vec &) const" },
    } },

    // Reading geometry back.
    .{ .cpp = "Adaptor3d_Curve", .kind = .object, .methods = &.{
        .{ .name = "FirstParameter", .sig = "double () const" },
        .{ .name = "LastParameter", .sig = "double () const" },
        .{ .name = "Value", .sig = "gp_Pnt (const double) const" },
        .{ .name = "GetType", .sig = "GeomAbs_CurveType () const" },
    } },
    .{ .cpp = "GeomAdaptor_TransformedCurve", .kind = .object },
    .{ .cpp = "BRepAdaptor_Curve", .kind = .object, .methods = &.{
        .{ .name = "BRepAdaptor_Curve", .sig = "void (const TopoDS_Edge &)" },
    } },
    .{ .cpp = "Adaptor3d_Surface", .kind = .object, .methods = &.{
        .{ .name = "GetType", .sig = "GeomAbs_SurfaceType () const" },
        .{ .name = "Plane", .sig = "gp_Pln () const" },
    } },
    .{ .cpp = "GeomAdaptor_TransformedSurface", .kind = .object },
    .{ .cpp = "BRepAdaptor_Surface", .kind = .object, .methods = &.{
        .{ .name = "BRepAdaptor_Surface", .sig = "void (const TopoDS_Face &, const bool)" },
    } },
    .{ .cpp = "GeomLProp_SLPropsBase<BRepAdaptor_Surface>", .zig = "BRepLProp_SLProps", .header = "BRepLProp_SLProps.hxx", .kind = .object, .methods = &.{
        .{ .name = "GeomLProp_SLPropsBase", .sig = "void (const BRepAdaptor_Surface &, const double, const double, const int, const double)" },
        .{ .name = "IsNormalDefined", .sig = "bool ()" },
        .{ .name = "Normal", .sig = "const gp_Dir &()" },
    } },
    .{ .cpp = "GCPnts_QuasiUniformDeflection", .kind = .object, .methods = &.{
        .{ .name = "GCPnts_QuasiUniformDeflection", .sig = "void (const Adaptor3d_Curve &, const double, const GeomAbs_Shape)" },
        .{ .name = "IsDone", .sig = "bool () const" },
        .{ .name = "NbPoints", .sig = "int () const" },
        .{ .name = "Value", .sig = "gp_Pnt (const int) const" },
    } },
    .{ .cpp = "BRepTools", .kind = .static, .methods = &.{
        .{ .name = "UVBounds", .sig = "void (const TopoDS_Face &, double &, double &, double &, double &)" },
        .{ .name = "OuterWire", .sig = "TopoDS_Wire (const TopoDS_Face &)" },
    } },
    .{ .cpp = "BRepTools_WireExplorer", .kind = .object, .methods = &.{
        .{ .name = "BRepTools_WireExplorer", .sig = "void (const TopoDS_Wire &, const TopoDS_Face &)" },
        .{ .name = "More", .sig = "bool () const" },
        .{ .name = "Next", .sig = "void ()" },
        .{ .name = "Current", .sig = "const TopoDS_Edge &() const" },
    } },
    .{ .cpp = "BRep_Tool", .kind = .static, .methods = &.{
        .{ .name = "Curve", .sig = "occ::handle<Geom_Curve> (const TopoDS_Edge &, double &, double &)" },
        .{ .name = "Triangulation", .sig = "const occ::handle<Poly_Triangulation> &(const TopoDS_Face &, TopLoc_Location &, const Poly_MeshPurpose)" },
        .{ .name = "PolygonOnTriangulation", .sig = "const occ::handle<Poly_PolygonOnTriangulation> &(const TopoDS_Edge &, const occ::handle<Poly_Triangulation> &, const TopLoc_Location &)" },
        .{ .name = "Degenerated", .sig = "bool (const TopoDS_Edge &)" },
        .{ .name = "IsClosed", .sig = "bool (const TopoDS_Edge &, const TopoDS_Face &)" },
        .{ .name = "HasContinuity", .sig = "bool (const TopoDS_Edge &, const TopoDS_Face &, const TopoDS_Face &)" },
        .{ .name = "Continuity", .sig = "GeomAbs_Shape (const TopoDS_Edge &, const TopoDS_Face &, const TopoDS_Face &)" },
    } },
    .{ .cpp = "BRepBndLib", .kind = .static, .methods = &.{
        .{ .name = "Add", .sig = "void (const TopoDS_Shape &, Bnd_Box &, const bool)" },
    } },

    // Meshes.
    .{ .cpp = "Poly_Triangulation", .kind = .transient, .methods = &.{
        .{ .name = "NbNodes", .sig = "int () const" },
        .{ .name = "NbTriangles", .sig = "int () const" },
        .{ .name = "Node", .sig = "gp_Pnt (const int) const" },
        .{ .name = "Triangle", .sig = "const Poly_Triangle &(const int) const" },
    } },
    .{ .cpp = "Poly_PolygonOnTriangulation", .kind = .transient, .methods = &.{
        .{ .name = "NbNodes", .sig = "int () const" },
        .{ .name = "Node", .sig = "int (const int) const" },
    } },
    .{ .cpp = "BRepMesh_DiscretRoot", .kind = .object, .methods = &.{
        .{ .name = "IsDone", .sig = "bool () const" },
    } },
    .{ .cpp = "BRepMesh_IncrementalMesh", .kind = .object, .methods = &.{
        .{ .name = "BRepMesh_IncrementalMesh", .sig = "void (const TopoDS_Shape &, const double, const bool, const double, const bool)" },
    } },
    .{ .cpp = "BRepLib", .kind = .static, .methods = &.{
        .{ .name = "EncodeRegularity", .sig = "void (const TopoDS_Shape &, const double)" },
    } },

    // Files.
    .{ .cpp = "Message_Printer", .kind = .transient },
    .{ .cpp = "Message_Messenger", .kind = .transient, .methods = &.{
        .{ .name = "RemovePrinters", .sig = "int (const occ::handle<Standard_Type> &)" },
    } },
    .{ .cpp = "Standard_Type", .kind = .transient },
    .{ .cpp = "Message_PrinterOStream", .kind = .static, .methods = &.{
        .{ .name = "get_type_descriptor", .sig = "const occ::handle<Standard_Type> &()" },
    } },
    .{ .cpp = "Message", .kind = .static, .methods = &.{
        .{ .name = "DefaultMessenger", .sig = "const occ::handle<Message_Messenger> &()" },
    } },
    .{ .cpp = "Interface_Static", .kind = .static, .methods = &.{
        .{ .name = "SetCVal", .sig = "bool (const char *, const char *)" },
    } },
    .{ .cpp = "XSControl_Reader", .kind = .object, .methods = &.{
        .{ .name = "ReadFile", .sig = "IFSelect_ReturnStatus (const char *)" },
        .{ .name = "TransferRoots", .sig = "int (const Message_ProgressRange &)" },
        .{ .name = "OneShape", .sig = "TopoDS_Shape () const" },
    } },
    .{ .cpp = "STEPControl_Reader", .kind = .object, .methods = &.{
        .{ .name = "STEPControl_Reader", .sig = "void ()" },
    } },
    .{ .cpp = "TDF_Label", .kind = .object, .relocatable = true },
    .{ .cpp = "NCollection_BaseSequence", .kind = .object, .methods = &.{
        .{ .name = "Length", .sig = "int () const" },
    } },
    .{ .cpp = "NCollection_Sequence<TDF_Label>", .zig = "LabelSequence", .header = "NCollection_Sequence.hxx,TDF_Label.hxx", .kind = .object, .methods = &.{
        .{ .name = "NCollection_Sequence", .sig = "void ()" },
        .{ .name = "Value", .sig = "const TDF_Label &(const int) const" },
    } },
    .{ .cpp = "CDM_Document", .kind = .transient },
    .{ .cpp = "TDocStd_Document", .kind = .transient, .methods = &.{
        .{ .name = "Main", .sig = "TDF_Label () const" },
    } },
    .{ .cpp = "CDM_Application", .kind = .transient },
    .{ .cpp = "CDF_Application", .kind = .transient },
    .{ .cpp = "TDocStd_Application", .kind = .transient, .methods = &.{
        .{ .name = "NewDocument", .sig = "void (const TCollection_ExtendedString &, occ::handle<TDocStd_Document> &)" },
        .{ .name = "Close", .sig = "void (const occ::handle<TDocStd_Document> &)" },
    } },
    .{ .cpp = "XCAFApp_Application", .kind = .transient, .methods = &.{
        .{ .name = "GetApplication", .sig = "occ::handle<XCAFApp_Application> ()" },
    } },
    .{ .cpp = "TDF_Attribute", .kind = .transient },
    .{ .cpp = "TDataStd_GenericEmpty", .kind = .transient },
    .{ .cpp = "XCAFDoc_DocumentTool", .kind = .static, .methods = &.{
        .{ .name = "ShapeTool", .sig = "occ::handle<XCAFDoc_ShapeTool> (const TDF_Label &)" },
        .{ .name = "ColorTool", .sig = "occ::handle<XCAFDoc_ColorTool> (const TDF_Label &)" },
    } },
    .{ .cpp = "XCAFDoc_ShapeTool", .kind = .transient, .methods = &.{
        .{ .name = "AddShape", .sig = "TDF_Label (const TopoDS_Shape &, const bool, const bool)" },
        .{ .name = "GetFreeShapes", .sig = "void (NCollection_Sequence<TDF_Label> &) const" },
        .{ .name = "GetShape", .sig = "TopoDS_Shape (const TDF_Label &)" },
    } },
    .{ .cpp = "Quantity_Color", .kind = .object, .methods = &.{
        .{ .name = "Quantity_Color", .sig = "void (const double, const double, const double, const Quantity_TypeOfColor)" },
    } },
    .{ .cpp = "XCAFDoc_ColorTool", .kind = .transient, .methods = &.{
        .{ .name = "SetColor", .sig = "void (const TDF_Label &, const Quantity_Color &, const XCAFDoc_ColorType) const" },
    } },
    .{ .cpp = "TDataStd_GenericExtString", .kind = .transient },
    .{ .cpp = "TDataStd_Name", .kind = .transient, .methods = &.{
        .{ .name = "Set", .sig = "occ::handle<TDataStd_Name> (const TDF_Label &, const TCollection_ExtendedString &)" },
    } },
    .{ .cpp = "STEPCAFControl_Writer", .kind = .object, .methods = &.{
        .{ .name = "STEPCAFControl_Writer", .sig = "void ()" },
        .{ .name = "SetColorMode", .sig = "void (const bool)" },
        .{ .name = "SetNameMode", .sig = "void (const bool)" },
        .{ .name = "Transfer", .sig = "bool (const occ::handle<TDocStd_Document> &, const STEPControl_StepModelType, const char *, const Message_ProgressRange &)" },
        .{ .name = "Write", .sig = "IFSelect_ReturnStatus (const char *)" },
    } },
    .{ .cpp = "RWMesh_CoordinateSystemConverter", .kind = .object, .methods = &.{
        .{ .name = "SetInputLengthUnit", .sig = "void (double)" },
        .{ .name = "SetOutputLengthUnit", .sig = "void (double)" },
        .{ .name = "SetInputCoordinateSystem", .sig = "void (RWMesh_CoordinateSystem)" },
    } },
    .{ .cpp = "RWGltf_CafWriter", .kind = .transient, .methods = &.{
        .{ .name = "RWGltf_CafWriter", .sig = "void (const TCollection_AsciiString &, bool)" },
        .{ .name = "ChangeCoordinateSystemConverter", .sig = "RWMesh_CoordinateSystemConverter &()" },
        .{ .name = "SetTransformationFormat", .sig = "void (RWGltf_WriterTrsfFormat)" },
        .{ .name = "Perform", .sig = "bool (const occ::handle<TDocStd_Document> &, const " ++ ext_map ++ " &, const Message_ProgressRange &)" },
    } },
    .{ .cpp = "RWObj_CafWriter", .kind = .transient, .methods = &.{
        .{ .name = "RWObj_CafWriter", .sig = "void (const TCollection_AsciiString &)" },
        .{ .name = "ChangeCoordinateSystemConverter", .sig = "RWMesh_CoordinateSystemConverter &()" },
        .{ .name = "Perform", .sig = "bool (const occ::handle<TDocStd_Document> &, const " ++ ext_map ++ " &, const Message_ProgressRange &)" },
    } },

    // Measures.
    .{ .cpp = "GProp_GProps", .kind = .object, .methods = &.{
        .{ .name = "GProp_GProps", .sig = "void ()" },
        .{ .name = "Mass", .sig = "double () const" },
        .{ .name = "CentreOfMass", .sig = "gp_Pnt () const" },
    } },
    .{ .cpp = "BRepGProp", .kind = .static, .methods = &.{
        .{ .name = "VolumeProperties", .sig = "void (const TopoDS_Shape &, GProp_GProps &, const bool, const bool, const bool)" },
        .{ .name = "SurfaceProperties", .sig = "void (const TopoDS_Shape &, GProp_GProps &, const bool, const bool)" },
    } },
};

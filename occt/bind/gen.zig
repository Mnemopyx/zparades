//! Generates Graven's direct bindings to OCCT 8 (`../direct.zig`, `../direct.cpp`)
//! from `spec.zig`, for every target with a prebuilt OCCT:
//!
//!   gen <zig> <out dir> <cache dir> <name>=<triple>=<occt prefix>...
//!
//! What it reads, for each target, all from the compiler and the archives
//! the target links (never by hand):
//! - clang's syntax tree as JSON (`zig c++ -Xclang -ast-dump=json`, one
//!   class at a time): constructors, methods, their mangled names, fields,
//!   bases, and whether a class is trivial for calls;
//! - clang's record and vtable layouts: sizes, alignments, field and base
//!   offsets, the slot of every virtual method;
//! - the symbol index of every OCCT archive: whether a method can be called
//!   by its mangled name.
//!
//! What it writes:
//! - `direct.zig`: the classes as Zig types (value classes with their fields,
//!   others as blocks of their exact size) and their methods. A method with a
//!   symbol is called by that symbol; a virtual one through its vtable slot;
//!   only one with no symbol (inline, implicit) goes through a C++ thunk.
//!   Every call that can throw runs inside one C++ catch frame, which turns
//!   OCCT's Standard_Failure hierarchy into a Zig error set.
//! - `direct.cpp`: that catch frame, the thunks, explicit instantiations of
//!   the template members called by symbol, and a static_assert for every
//!   size, alignment, offset, base and triviality the Zig side assumes, so a
//!   different OCCT or compiler fails the build rather than the program; and
//!   `zparades_occt_check_slots`, which checks every vtable slot used.

const std = @import("std");
const spec = @import("spec.zig");
const json = std.json;

const Allocator = std.mem.Allocator;

var arena_state: std.heap.ArenaAllocator = undefined;
var A: Allocator = undefined;
var io: std.Io = undefined;
var zig_exe: []const u8 = undefined;
var cache_dir: []const u8 = undefined;

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("occt-bind: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

fn fmtA(comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(A, fmt, args) catch fail("out of memory", .{});
}

// ---------------------------------------------------------------- targets

const Layout = struct {
    size: u64, // bytes
    alignment: u64,
    fields: []const u64, // bytes
    bases: []const u64,
};

const VEntry = struct { slot: u32, key: []const u8 };

const Target = struct {
    name: []const u8,
    triple: []const u8,
    prefix: []const u8,
    windows: bool,
    inc: []const u8 = "",
    layouts: std.StringHashMapUnmanaged(Layout) = .empty,
    vtables: std.StringHashMapUnmanaged([]const VEntry) = .empty,
    syms: std.StringHashMapUnmanaged(void) = .empty,
    records: std.StringHashMapUnmanaged(json.Value) = .empty,
};

// ---------------------------------------------------------------- classes

const Info = struct {
    s: *const spec.Class,
    zig: []const u8,
    base_name: []const u8, // before '<'
    template_args: ?[]const u8, // inside <...>, or null
    header: []const u8,
    base: ?*Info = null,
    polymorphic: bool = false,
    trivial_calls: bool = true,
    abstract: bool = false,
};

var infos: std.ArrayListUnmanaged(Info) = .empty;

fn infoByCpp(cpp: []const u8) ?*Info {
    const n = normType(cpp);
    for (infos.items) |*i| if (std.mem.eql(u8, normType(i.s.cpp), n)) return i;
    return null;
}

// ---------------------------------------------------------------- text helpers

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Spacing collapsed, `occ::` spelled out, `class `/`struct ` dropped,
/// `> >` closed up: one spelling for types from the AST, the layout dumps
/// and the spec.
fn normType(s: []const u8) []const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var t = trim(s);
    var i: usize = 0;
    var last_space = false;
    while (i < t.len) {
        if (std.mem.startsWith(u8, t[i..], "occ::") and (i == 0 or !isIdent(t[i - 1]))) {
            if (last_space and out.items.len > 0 and isIdent(out.items[out.items.len - 1])) out.append(A, ' ') catch unreachable;
            out.appendSlice(A, "opencascade::") catch unreachable;
            i += 5;
            last_space = false;
            continue;
        }
        var skipped = false;
        for ([_][]const u8{ "class ", "struct ", "enum " }) |kw| {
            if (std.mem.startsWith(u8, t[i..], kw) and (i == 0 or !isIdent(t[i - 1]))) {
                i += kw.len;
                skipped = true;
                break;
            }
        }
        if (skipped) continue;
        const c = t[i];
        if (c == ' ' or c == '\t') {
            last_space = true;
            i += 1;
            continue;
        }
        if (last_space and out.items.len > 0) {
            const p = out.items[out.items.len - 1];
            // Keep a space only between identifier characters and before & *.
            if ((isIdent(p) and isIdent(c)) or ((c == '&' or c == '*') and p != '<' and p != '(' and p != ',' and p != '&' and p != '*')) out.append(A, ' ') catch unreachable;
        }
        last_space = false;
        out.append(A, c) catch unreachable;
        i += 1;
    }
    return out.items;
}

fn isIdent(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == ':';
}

/// A function type `R (P, Q) const noexcept` split up.
const FnType = struct {
    ret: []const u8,
    params: []const []const u8,
    is_const: bool,
    noexcept: bool,
};

fn splitFnType(t0: []const u8) FnType {
    const t = trim(t0);
    var depth: i32 = 0;
    var open: ?usize = null;
    for (t, 0..) |c, k| {
        switch (c) {
            '<' => depth += 1,
            '>' => depth -= 1,
            '(' => if (depth == 0) {
                open = k;
                break;
            },
            else => {},
        }
    }
    const o = open orelse fail("not a function type: {s}", .{t});
    var close: usize = o;
    depth = 0;
    for (t[o..], o..) |c, k| {
        switch (c) {
            '(', '<' => depth += 1,
            ')', '>' => {
                depth -= 1;
                if (depth == 0 and c == ')') {
                    close = k;
                    break;
                }
            },
            else => {},
        }
    }
    var params: std.ArrayListUnmanaged([]const u8) = .empty;
    const inside = trim(t[o + 1 .. close]);
    if (inside.len > 0 and !std.mem.eql(u8, inside, "void")) {
        var start: usize = 0;
        depth = 0;
        for (inside, 0..) |c, k| {
            switch (c) {
                '<', '(' => depth += 1,
                '>', ')' => depth -= 1,
                ',' => if (depth == 0) {
                    params.append(A, trim(inside[start..k])) catch unreachable;
                    start = k + 1;
                },
                else => {},
            }
        }
        params.append(A, trim(inside[start..])) catch unreachable;
    }
    const quals = t[close + 1 ..];
    return .{
        .ret = trim(t[0..o]),
        .params = params.items,
        .is_const = std.mem.indexOf(u8, quals, "const") != null,
        .noexcept = std.mem.indexOf(u8, quals, "noexcept") != null,
    };
}

/// A parameter's type without a top-level const (it does not change the
/// function's type): `const bool` → `bool`, `const gp_Pnt &` kept.
fn dropTopConst(p: []const u8) []const u8 {
    var n = normType(p);
    if (std.mem.endsWith(u8, n, "*const")) n = n[0 .. n.len - 5];
    if (std.mem.endsWith(u8, n, "&") or std.mem.endsWith(u8, n, "*")) return n;
    if (std.mem.startsWith(u8, n, "const ")) return n[6..];
    return n;
}

fn sigKey(name: []const u8, f: FnType) []const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    out.appendSlice(A, name) catch unreachable;
    out.append(A, '(') catch unreachable;
    for (f.params, 0..) |p, k| {
        if (k > 0) out.appendSlice(A, ", ") catch unreachable;
        out.appendSlice(A, dropTopConst(p)) catch unreachable;
    }
    out.append(A, ')') catch unreachable;
    if (f.is_const) out.appendSlice(A, " const") catch unreachable;
    return out.items;
}

// ---------------------------------------------------------------- processes

var probe_text: []const u8 = "";

/// zig c++'s output, kept in the cache by its arguments and the probe's text
/// (rerunning the generator after a spec edit then takes seconds).
fn runZig(argv_tail: []const []const u8) []const u8 {
    var h = std.hash.Wyhash.init(0);
    for (argv_tail) |a| h.update(a);
    h.update(probe_text);
    const cached = fmtA("{s}/{x}.out", .{ cache_dir, h.final() });
    if (std.Io.Dir.cwd().readFileAlloc(io, cached, A, .limited(1 << 31))) |data| return data else |_| {}
    const out = runZigUncached(argv_tail);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cached, .data = out }) catch {};
    return out;
}

fn runZigUncached(argv_tail: []const []const u8) []const u8 {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    argv.append(A, zig_exe) catch unreachable;
    argv.appendSlice(A, argv_tail) catch unreachable;
    const r = std.process.run(A, io, .{ .argv = argv.items }) catch |e| fail("running zig c++: {s}", .{@errorName(e)});
    // zig c++ with -fsyntax-only reports a failed rename of an object it
    // never made; what we want is on stdout either way. Real errors still
    // show (no output).
    if (r.stdout.len == 0) fail("zig c++ {s} produced nothing:\n{s}", .{ argv_tail[argv_tail.len - 1], r.stderr });
    if (std.mem.indexOf(u8, r.stderr, " error: ") != null and std.mem.indexOf(u8, r.stderr, "failed to rename") == null) fail("zig c++ failed:\n{s}", .{r.stderr[0..@min(r.stderr.len, 4000)]});
    return r.stdout;
}

fn ccArgs(t: *const Target, extra: []const []const u8) []const []const u8 {
    var a: std.ArrayListUnmanaged([]const u8) = .empty;
    a.appendSlice(A, &.{ "c++", "-target", t.triple, "-std=c++17", "-I", t.inc, "-Xclang", "-fno-access-control", "-w", "-DOCCT_STATIC_BUILD", "-DOCC_CONVERT_SIGNALS", "-D_USE_MATH_DEFINES", "-DNOMINMAX" }) catch unreachable;
    a.appendSlice(A, extra) catch unreachable;
    return a.items;
}

// ---------------------------------------------------------------- probe

fn probeSource() []const u8 {
    var w: std.ArrayListUnmanaged(u8) = .empty;
    const p = struct {
        fn f(list: *std.ArrayListUnmanaged(u8), comptime fmt: []const u8, args: anytype) void {
            list.appendSlice(A, fmtA(fmt, args)) catch unreachable;
        }
    }.f;
    p(&w, "#include <cstddef>\n", .{});
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (infos.items) |i| {
        var hs = std.mem.splitScalar(u8, i.header, ',');
        while (hs.next()) |h| {
            if (seen.contains(h)) continue;
            seen.put(A, h, {}) catch unreachable;
            p(&w, "#include <{s}>\n", .{h});
        }
    }
    // Templates are instantiated implicitly (sizeof below): an explicit
    // instantiation of a whole class would instantiate members OCCT never
    // compiles (some do not).
    p(&w, "unsigned long zparades_occt_probe_sizes[] = {{\n", .{});
    for (infos.items) |i| p(&w, "  sizeof({s}),\n", .{i.s.cpp});
    p(&w, "}};\n", .{});
    for (infos.items, 0..) |i, k| {
        if (i.s.kind == .static or i.s.kind == .enumeration) continue;
        p(&w, "void zparades_occt_probe_{d}({s} *p) {{ p->~{s}(); }}\n", .{ k, i.s.cpp, i.base_name });
    }
    return w.items;
}

fn parseLayouts(t: *Target, out: []const u8) void {
    var lines = std.mem.splitScalar(u8, out, '\n');
    var current: ?[]const u8 = null;
    var lay: Layout = .{ .size = 0, .alignment = 0, .fields = &.{}, .bases = &.{} };
    var in_vtable: ?[]const u8 = null;
    var ventries: std.ArrayListUnmanaged(VEntry) = .empty;
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (std.mem.startsWith(u8, line, "Type: ")) {
            current = normType(line[6..]);
            continue;
        }
        if (current) |name| {
            const l = trim(line);
            if (std.mem.startsWith(u8, l, "Size:")) lay.size = (std.fmt.parseInt(u64, l[5..], 10) catch 0) / 8;
            if (std.mem.startsWith(u8, l, "Alignment:")) lay.alignment = (std.fmt.parseInt(u64, l[10..], 10) catch 0) / 8;
            if (std.mem.startsWith(u8, l, "BaseOffsets:")) lay.bases = parseList(l);
            if (std.mem.startsWith(u8, l, "FieldOffsets:")) {
                lay.fields = parseList(l);
                t.layouts.put(A, name, lay) catch unreachable;
                current = null;
            }
        }
        if (std.mem.startsWith(u8, line, "Vtable for '")) {
            if (in_vtable) |n| t.vtables.put(A, n, ventries.items) catch unreachable;
            const end = std.mem.indexOfScalarPos(u8, line, 12, '\'') orelse continue;
            in_vtable = normType(line[12..end]);
            ventries = .empty;
            continue;
        }
        if (in_vtable) |n| {
            const l = trim(line);
            if (l.len == 0) {
                t.vtables.put(A, n, ventries.items) catch unreachable;
                in_vtable = null;
                continue;
            }
            const bar = std.mem.indexOf(u8, l, " | ") orelse continue;
            const idx = std.fmt.parseInt(u32, trim(l[0..bar]), 10) catch continue;
            if (idx < 2) continue;
            var what = l[bar + 3 ..];
            if (std.mem.endsWith(u8, what, " [complete]")) what = fmtA("~[complete]", .{});
            if (std.mem.endsWith(u8, what, " [deleting]")) what = fmtA("~[deleting]", .{});
            if (std.mem.endsWith(u8, what, " [pure]")) what = what[0 .. what.len - 7];
            // `R Class::Name(params) const` → `Name(params) const`
            var key = what;
            if (key[0] != '~') {
                const paren = std.mem.indexOfScalar(u8, key, '(') orelse continue;
                const colons = std.mem.lastIndexOf(u8, key[0..paren], "::") orelse continue;
                const f = splitFnType(fmtA("void {s}", .{key[paren..]}));
                key = sigKey(key[colons + 2 .. paren], f);
            }
            ventries.append(A, .{ .slot = idx - 2, .key = key }) catch unreachable;
        }
    }
    if (in_vtable) |n| t.vtables.put(A, n, ventries.items) catch unreachable;
}

fn parseList(l: []const u8) []const u64 {
    const a = std.mem.indexOfScalar(u8, l, '[') orelse return &.{};
    const b = std.mem.indexOfScalar(u8, l, ']') orelse return &.{};
    var out: std.ArrayListUnmanaged(u64) = .empty;
    var it = std.mem.tokenizeAny(u8, l[a + 1 .. b], ", ");
    while (it.next()) |n| out.append(A, (std.fmt.parseInt(u64, n, 10) catch 0) / 8) catch unreachable;
    return out.items;
}

/// Top-level JSON objects one after another.
fn eachObject(text: []const u8, list: *std.ArrayListUnmanaged(json.Value)) void {
    var i: usize = 0;
    while (i < text.len) {
        while (i < text.len and text[i] != '{') i += 1;
        if (i >= text.len) break;
        var depth: usize = 0;
        var in_str = false;
        var esc = false;
        var j = i;
        while (j < text.len) : (j += 1) {
            const c = text[j];
            if (in_str) {
                if (esc) esc = false else if (c == '\\') esc = true else if (c == '"') in_str = false;
                continue;
            }
            switch (c) {
                '"' => in_str = true,
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if (depth == 0) break;
                },
                else => {},
            }
        }
        const v = json.parseFromSliceLeaky(json.Value, A, text[i .. j + 1], .{}) catch |e| fail("bad JSON from clang: {s}", .{@errorName(e)});
        list.append(A, v) catch unreachable;
        i = j + 1;
    }
}

fn str(v: json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

fn boolOf(v: json.Value, key: []const u8) bool {
    if (v != .object) return false;
    const x = v.object.get(key) orelse return false;
    return x == .bool and x.bool;
}

fn inner(v: json.Value) []json.Value {
    if (v != .object) return &.{};
    const x = v.object.get("inner") orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}

fn typeOf(v: json.Value) []const u8 {
    const t = v.object.get("type") orelse return "";
    return str(t, "desugaredQualType") orelse str(t, "qualType") orelse "";
}

fn sugaredTypeOf(v: json.Value) []const u8 {
    const t = v.object.get("type") orelse return "";
    return str(t, "qualType") orelse "";
}

fn findRecord(objs: []json.Value, i: *const Info) ?json.Value {
    for (objs) |o| {
        const kind = str(o, "kind") orelse continue;
        if (i.template_args) |args| {
            if (!std.mem.eql(u8, str(o, "name") orelse "", i.base_name)) continue;
            const cands: []json.Value = if (std.mem.eql(u8, kind, "ClassTemplateDecl")) inner(o) else if (std.mem.eql(u8, kind, "ClassTemplateSpecializationDecl")) objs[0..0].ptr[0..0] else continue;
            var one = [_]json.Value{o};
            const list = if (cands.len == 0) one[0..] else cands;
            for (list) |c| {
                if (!std.mem.eql(u8, str(c, "kind") orelse "", "ClassTemplateSpecializationDecl")) continue;
                if (!boolOf(c, "completeDefinition")) continue;
                var got: std.ArrayListUnmanaged(u8) = .empty;
                for (inner(c)) |a| {
                    if (!std.mem.eql(u8, str(a, "kind") orelse "", "TemplateArgument")) continue;
                    if (got.items.len > 0) got.appendSlice(A, ",") catch unreachable;
                    got.appendSlice(A, normType(typeOf(a))) catch unreachable;
                }
                // Defaulted arguments trail in the syntax tree but not in the
                // spec's (or the layout dump's) spelling.
                const want = normType(args);
                if (std.mem.eql(u8, got.items, want)) return c;
                if (got.items.len > want.len and std.mem.startsWith(u8, got.items, want) and got.items[want.len] == ',') return c;
            }
        } else if (i.s.kind == .enumeration) {
            if (!std.mem.eql(u8, kind, "EnumDecl")) continue;
            if (!std.mem.eql(u8, str(o, "name") orelse "", i.s.cpp)) continue;
            if (inner(o).len == 0) continue;
            return o;
        } else {
            if (!std.mem.eql(u8, kind, "CXXRecordDecl")) continue;
            if (!std.mem.eql(u8, str(o, "name") orelse "", i.s.cpp)) continue;
            if (!boolOf(o, "completeDefinition")) continue;
            return o;
        }
    }
    return null;
}

fn loadTarget(t: *Target) void {
    t.inc = fmtA("{s}/include/opencascade", .{t.prefix});
    const probe = fmtA("{s}/probe.cpp", .{cache_dir});
    probe_text = probeSource();
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = probe, .data = probe_text }) catch |e| fail("writing {s}: {s}", .{ probe, @errorName(e) });

    // Record and vtable layouts.
    const obj = fmtA("{s}/probe-{s}.o", .{ cache_dir, t.name });
    const lay = runZig(ccArgs(t, &.{ "-c", "-o", obj, "-Xclang", "-fdump-record-layouts-simple", "-Xclang", "-fdump-vtable-layouts", probe }));
    parseLayouts(t, lay);

    // The syntax tree, a class (or template) at a time.
    var by_name: std.StringHashMapUnmanaged([]json.Value) = .empty;
    for (infos.items) |*i| {
        const objs = by_name.get(i.base_name) orelse blk: {
            const out = runZig(ccArgs(t, &.{ "-fsyntax-only", "-Xclang", "-ast-dump=json", "-Xclang", fmtA("-ast-dump-filter={s}", .{i.base_name}), probe }));
            var list: std.ArrayListUnmanaged(json.Value) = .empty;
            eachObject(out, &list);
            by_name.put(A, i.base_name, list.items) catch unreachable;
            break :blk list.items;
        };
        const rec = findRecord(objs, i) orelse fail("{s}: no definition of {s} in OCCT's headers", .{ t.name, i.s.cpp });
        t.records.put(A, i.s.cpp, rec) catch unreachable;
    }

    // Every symbol the archives define.
    const libdir = fmtA("{s}/lib", .{t.prefix});
    var dir = std.Io.Dir.cwd().openDir(io, libdir, .{ .iterate = true }) catch |e| fail("{s}: {s}", .{ libdir, @errorName(e) });
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".a")) continue;
        const data = dir.readFileAlloc(io, e.name, A, .limited(1 << 31)) catch |err| fail("{s}: {s}", .{ e.name, @errorName(err) });
        readArchiveSymbols(data, &t.syms);
    }
    std.debug.print("occt-bind: {s}: {d} layouts, {d} vtables, {d} symbols\n", .{ t.name, t.layouts.count(), t.vtables.count(), t.syms.count() });
}

/// The GNU archive symbol index (`/` or `/SYM64/`, the first member).
fn readArchiveSymbols(data: []const u8, syms: *std.StringHashMapUnmanaged(void)) void {
    if (!std.mem.startsWith(u8, data, "!<arch>\n")) return;
    var off: usize = 8;
    while (off + 60 <= data.len) {
        const hdr = data[off .. off + 60];
        const name = trim(hdr[0..16]);
        const size = std.fmt.parseInt(usize, trim(hdr[48..58]), 10) catch return;
        const body = data[off + 60 .. @min(data.len, off + 60 + size)];
        const wide = std.mem.eql(u8, name, "/SYM64/");
        if (std.mem.eql(u8, name, "/") or wide) {
            const w: usize = if (wide) 8 else 4;
            const n: usize = if (wide) std.mem.readInt(u64, body[0..8], .big) else std.mem.readInt(u32, body[0..4], .big);
            var s = w + n * w;
            var k: usize = 0;
            while (k < n and s < body.len) : (k += 1) {
                const end = std.mem.indexOfScalarPos(u8, body, s, 0) orelse break;
                syms.put(A, body[s..end], {}) catch unreachable;
                s = end + 1;
            }
            return;
        }
        off += 60 + size + (size & 1);
    }
}

// ---------------------------------------------------------------- exceptions

const Exc = struct { name: []const u8, parent: []const u8, depth: u32 = 0 };

fn scanExceptions(inc: []const u8) []Exc {
    var list: std.ArrayListUnmanaged(Exc) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, inc, .{ .iterate = true }) catch |e| fail("{s}: {s}", .{ inc, @errorName(e) });
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".hxx")) continue;
        const data = dir.readFileAlloc(io, e.name, A, .limited(1 << 24)) catch continue;
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, data, at, "\nDEFINE_STANDARD_EXCEPTION(")) |k| {
            at = k + 1;
            const open = k + "\nDEFINE_STANDARD_EXCEPTION(".len;
            const close = std.mem.indexOfScalarPos(u8, data, open, ')') orelse break;
            var parts = std.mem.splitScalar(u8, data[open..close], ',');
            const a = trim(parts.next() orelse continue);
            const b = trim(parts.next() orelse continue);
            if (!std.mem.eql(u8, e.name, fmtA("{s}.hxx", .{a}))) continue;
            list.append(A, .{ .name = A.dupe(u8, a) catch unreachable, .parent = A.dupe(u8, b) catch unreachable }) catch unreachable;
        }
    }
    // Depth below Standard_Failure; only those that reach it.
    var out: std.ArrayListUnmanaged(Exc) = .empty;
    out.append(A, .{ .name = "Standard_Failure", .parent = "", .depth = 0 }) catch unreachable;
    for (list.items) |*x| {
        var d: u32 = 1;
        var p = x.parent;
        var ok = false;
        var guard: u32 = 0;
        while (guard < 32) : (guard += 1) {
            if (std.mem.eql(u8, p, "Standard_Failure")) {
                ok = true;
                break;
            }
            const next = for (list.items) |y| {
                if (std.mem.eql(u8, y.name, p)) break y.parent;
            } else break;
            p = next;
            d += 1;
        }
        if (!ok) continue;
        x.depth = d;
        out.append(A, x.*) catch unreachable;
    }
    std.mem.sort(Exc, out.items, {}, struct {
        fn lt(_: void, a: Exc, b: Exc) bool {
            if (a.depth != b.depth) return a.depth > b.depth;
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    return out.items;
}

// ---------------------------------------------------------------- binding

const Ty = union(enum) {
    void,
    scalar: []const u8, // Zig type
    class: *Info,
    handle: *Info,
};

const PT = struct {
    ty: Ty,
    ref: enum { value, ref, ptr } = .value,
    is_const: bool = false,
    cpp: []const u8, // desugared C++ spelling
};

fn mapType(t0: []const u8) ?PT {
    var t = normType(t0);
    var pt: PT = .{ .ty = .void, .cpp = t };
    if (std.mem.endsWith(u8, t, "&&")) return null;
    // A const pointer (`const char *const`): the top-level const changes nothing.
    if (std.mem.endsWith(u8, t, "*const")) t = trim(t[0 .. t.len - 5]);
    if (std.mem.eql(u8, t, "const char *")) {
        pt.ty = .{ .scalar = "?[*:0]const u8" };
        return pt;
    }
    if (std.mem.endsWith(u8, t, "&")) {
        pt.ref = .ref;
        t = trim(t[0 .. t.len - 1]);
    } else if (std.mem.endsWith(u8, t, "*")) {
        pt.ref = .ptr;
        t = trim(t[0 .. t.len - 1]);
    }
    if (std.mem.startsWith(u8, t, "const ")) {
        pt.is_const = true;
        t = trim(t[6..]);
    }
    const scalars = [_][2][]const u8{
        .{ "void", "void" },     .{ "double", "f64" },      .{ "float", "f32" },
        .{ "int", "c_int" },     .{ "unsigned int", "c_uint" }, .{ "bool", "bool" },
        .{ "size_t", "usize" },  .{ "unsigned long", "usize" }, .{ "unsigned long long", "usize" },
        .{ "long", "c_long" },   .{ "char", "u8" },
    };
    for (scalars) |s| if (std.mem.eql(u8, t, s[0])) {
        pt.ty = if (std.mem.eql(u8, s[1], "void")) .void else .{ .scalar = s[1] };
        return pt;
    };
    if (std.mem.startsWith(u8, t, "opencascade::handle<") and std.mem.endsWith(u8, t, ">")) {
        const in = t["opencascade::handle<".len .. t.len - 1];
        pt.ty = .{ .handle = infoByCpp(in) orelse return null };
        return pt;
    }
    const info = infoByCpp(t) orelse return null;
    pt.ty = if (info.s.kind == .enumeration) .{ .scalar = info.zig } else .{ .class = info };
    return pt;
}

/// A field's Zig type: `double[3][3]` → `[3][3]f64`.
fn fieldType(t0: []const u8) ?[]const u8 {
    var t = normType(t0);
    var dims: W = .empty;
    while (std.mem.endsWith(u8, t, "]")) {
        const o = std.mem.lastIndexOfScalar(u8, t, '[') orelse return null;
        // Innermost last in C, outermost first in Zig: prepend.
        const d = fmtA("[{s}]", .{t[o + 1 .. t.len - 1]});
        dims.insertSlice(A, 0, d) catch unreachable;
        t = trim(t[0..o]);
    }
    const pt = mapType(t) orelse return null;
    if (pt.ref != .value) return null;
    return fmtA("{s}{s}", .{ dims.items, zigOf(pt.ty) });
}

const How = union(enum) {
    symbol: [2][]const u8, // per target (linux, windows)
    virtual: u32,
    thunk: u32,
    instantiate: [2][]const u8, // a template member instantiated in direct.cpp, called by symbol
};

const Binding = struct {
    info: *Info,
    zig_name: []const u8,
    kind: enum { ctor, dtor, copy, method, static },
    params: []PT,
    ret: PT,
    is_const: bool,
    noexcept: bool,
    how: How,
    decl: ?json.Value, // linux's declaration
    fn_type: FnType, // desugared
};

var bindings: std.ArrayListUnmanaged(Binding) = .empty;
var thunk_count: u32 = 0;

fn declsNamed(rec: json.Value, name: []const u8) []json.Value {
    var out: std.ArrayListUnmanaged(json.Value) = .empty;
    for (inner(rec)) |c| {
        const k = str(c, "kind") orelse continue;
        if (!(std.mem.eql(u8, k, "CXXConstructorDecl") or std.mem.eql(u8, k, "CXXMethodDecl") or std.mem.eql(u8, k, "CXXDestructorDecl"))) continue;
        if (!std.mem.eql(u8, str(c, "name") orelse "", name)) continue;
        out.append(A, c) catch unreachable;
    }
    return out.items;
}

fn sigMatches(decl: json.Value, want: []const u8) bool {
    const w = normType(want);
    const fw = splitFnType(w);
    for ([_][]const u8{ sugaredTypeOf(decl), typeOf(decl) }) |have| {
        if (have.len == 0) continue;
        if (std.mem.eql(u8, normType(have), w)) return true;
        const fh = splitFnType(have);
        if (std.mem.eql(u8, sigKey("f", fh), sigKey("f", fw)) and std.mem.eql(u8, normType(fh.ret), normType(fw.ret))) return true;
    }
    return false;
}

/// A type with the class's own member typedefs (`value_type`, `pointer`)
/// spelled out, as a template specialisation's members print them.
fn desugar(rec: json.Value, text: []const u8) []const u8 {
    var out: W = .empty;
    var k: usize = 0;
    while (k < text.len) {
        if (std.ascii.isAlphabetic(text[k]) or text[k] == '_') {
            var e = k;
            while (e < text.len and (std.ascii.isAlphanumeric(text[e]) or text[e] == '_')) e += 1;
            const word = text[k..e];
            const before_colon = k >= 2 and text[k - 1] == ':' and text[k - 2] == ':';
            var rep: ?[]const u8 = null;
            if (!before_colon) for (inner(rec)) |c| {
                const kind = str(c, "kind") orelse continue;
                if (!(std.mem.eql(u8, kind, "TypedefDecl") or std.mem.eql(u8, kind, "TypeAliasDecl"))) continue;
                if (std.mem.eql(u8, str(c, "name") orelse "", word)) {
                    rep = typeOf(c);
                    break;
                }
            };
            out.appendSlice(A, rep orelse word) catch unreachable;
            k = e;
        } else {
            out.append(A, text[k]) catch unreachable;
            k += 1;
        }
    }
    return out.items;
}

fn declType(rec: json.Value, decl: json.Value) []const u8 {
    return desugar(rec, typeOf(decl));
}

fn sigMatchesText(have: []const u8, want: []const u8) bool {
    const fh = splitFnType(have);
    const fw = splitFnType(want);
    return std.mem.eql(u8, sigKey("f", fh), sigKey("f", fw)) and std.mem.eql(u8, normType(fh.ret), normType(fw.ret));
}

fn findDecl(t: *Target, i: *Info, name: []const u8, sig: []const u8) json.Value {
    const rec = t.records.get(i.s.cpp).?;
    const cands = declsNamed(rec, name);
    for (cands) |d| if (sigMatches(d, sig) or std.mem.eql(u8, normType(declType(rec, d)), normType(sig)) or sigMatchesText(declType(rec, d), sig)) return d;
    std.debug.print("occt-bind: {s}: no {s}::{s} with type `{s}`. There are:\n", .{ t.name, i.s.cpp, name, sig });
    for (cands) |d| std.debug.print("    {s}\n", .{sugaredTypeOf(d)});
    std.process.exit(1);
}

fn hasVirtualBases(t: *Target, i: *Info) bool {
    const rec = t.records.get(i.s.cpp).?;
    if (rec.object.get("bases")) |b| if (b == .array) for (b.array.items) |x| if (boolOf(x, "isVirtual")) return true;
    return false;
}

/// The mangled name to call, or null if no archive defines it. A complete
/// constructor or destructor (C1, D1) the compiler folded into the base one
/// (C2, D2, the same code without virtual bases) is called as that.
fn symbolFor(t: *Target, i: *Info, mangled: []const u8) ?[]const u8 {
    if (t.syms.contains(mangled)) return mangled;
    if (hasVirtualBases(t, i)) return null;
    for ([_][2][]const u8{ .{ "C1E", "C2E" }, .{ "D1E", "D2E" } }) |p| {
        if (std.mem.indexOf(u8, mangled, p[0])) |k| {
            const alt = fmtA("{s}{s}{s}", .{ mangled[0..k], p[1], mangled[k + 3 ..] });
            if (t.syms.contains(alt)) return alt;
        }
    }
    return null;
}

fn vslot(t: *Target, i: *Info, key: []const u8) ?u32 {
    const entries = t.vtables.get(normType(i.s.cpp)) orelse return null;
    for (entries) |e| if (std.mem.eql(u8, e.key, key)) return e.slot;
    return null;
}

fn bind(targets: []Target, i: *Info, m: spec.Method) void {
    const is_ctor = std.mem.eql(u8, m.name, i.base_name);
    // An implicit default constructor is not in the syntax tree unless
    // used: called through a thunk.
    if (is_ctor and std.mem.eql(u8, normType(m.sig), normType("void ()"))) {
        var any = false;
        for (declsNamed(targets[0].records.get(i.s.cpp).?, m.name)) |dd| if (sigMatches(dd, m.sig)) {
            any = true;
        };
        if (!any) {
            thunk_count += 1;
            bindings.append(A, .{ .info = i, .zig_name = m.zig orelse "init", .kind = .ctor, .params = &.{}, .ret = .{ .ty = .void, .cpp = "void" }, .is_const = false, .noexcept = false, .how = .{ .thunk = thunk_count - 1 }, .decl = null, .fn_type = .{ .ret = "void", .params = &.{}, .is_const = false, .noexcept = false } }) catch unreachable;
            return;
        }
    }
    var decls: [2]json.Value = undefined;
    for (targets, 0..) |*t, k| decls[k] = findDecl(t, i, m.name, m.sig);
    const d0 = decls[0];
    const ft = splitFnType(declType(targets[0].records.get(i.s.cpp).?, d0));
    var params: std.ArrayListUnmanaged(PT) = .empty;
    for (inner(d0)) |p| {
        if (!std.mem.eql(u8, str(p, "kind") orelse "", "ParmVarDecl")) continue;
        const ptext = desugar(targets[0].records.get(i.s.cpp).?, typeOf(p));
        const pt = mapType(ptext) orelse fail("{s}::{s}: parameter type `{s}` is not bound (add it to spec.zig)", .{ i.s.cpp, m.name, ptext });
        params.append(A, pt) catch unreachable;
    }
    const ret: PT = if (is_ctor) .{ .ty = .void, .cpp = "void" } else mapType(ft.ret) orelse fail("{s}::{s}: return type `{s}` is not bound", .{ i.s.cpp, m.name, ft.ret });
    const static = std.mem.eql(u8, str(d0, "storageClass") orelse "", "static");

    // How to call it: through its vtable slot when virtual, else by its
    // symbol, else (inline, implicit) through a thunk.
    var how: How = undefined;
    const key = sigKey(m.name, ft);
    if (!is_ctor and !static and vslot(&targets[0], i, key) != null) {
        const s0 = vslot(&targets[0], i, key).?;
        for (targets[1..]) |*t| if (vslot(t, i, key) != s0) fail("{s}::{s}: vtable slot differs between targets", .{ i.s.cpp, m.name });
        how = .{ .virtual = s0 };
    } else if (i.template_args != null) {
        var names: [2][]const u8 = .{ "", "" };
        for (targets, 0..) |_, k| names[k] = str(decls[k], "mangledName") orelse fail("{s}::{s}: no mangled name", .{ i.s.cpp, m.name });
        if (targets.len == 1) names[1] = names[0];
        how = .{ .instantiate = names };
    } else {
        var names: [2][]const u8 = .{ "", "" };
        var all = true;
        for (targets, 0..) |*t, k| {
            const mangled = str(decls[k], "mangledName") orelse fail("{s}::{s}: no mangled name", .{ i.s.cpp, m.name });
            names[k] = symbolFor(t, i, mangled) orelse blk: {
                all = false;
                break :blk "";
            };
        }
        if (targets.len == 1) names[1] = names[0];
        if (all) how = .{ .symbol = names } else {
            how = .{ .thunk = thunk_count };
            thunk_count += 1;
        }
    }
    const zig_name = m.zig orelse if (is_ctor) (if (i.s.kind == .transient) "new" else "init") else m.name;
    bindings.append(A, .{
        .info = i,
        .zig_name = zig_name,
        .kind = if (is_ctor) .ctor else if (static) .static else .method,
        .params = params.items,
        .ret = ret,
        .is_const = ft.is_const,
        .noexcept = ft.noexcept,
        .how = how,
        .decl = d0,
        .fn_type = ft,
    }) catch unreachable;
}

/// A destructor for an object made in place, and a copy for a relocatable one.
fn bindSpecial(targets: []Target, i: *Info) void {
    const wants_dtor = i.s.kind == .object and (i.s.relocatable or for (i.s.methods) |m| {
        if (std.mem.eql(u8, m.name, i.base_name)) break true;
    } else false);
    if (wants_dtor) {
        var how: How = undefined;
        if (i.template_args != null) {
            var names: [2][]const u8 = .{ "", "" };
            for (targets, 0..) |*t, k| {
                const ds = declsNamed(t.records.get(i.s.cpp).?, fmtA("~{s}", .{i.base_name}));
                names[k] = if (ds.len > 0 and !boolOf(ds[0], "isImplicit")) (str(ds[0], "mangledName") orelse "") else "";
            }
            if (targets.len == 1) names[1] = names[0];
            how = if (names[0].len > 0) .{ .instantiate = names } else blk: {
                thunk_count += 1;
                break :blk .{ .thunk = thunk_count - 1 };
            };
        } else {
            var names: [2][]const u8 = .{ "", "" };
            var all = true;
            for (targets, 0..) |*t, k| {
                const mangled = fmtA("_ZN{d}{s}D1Ev", .{ i.s.cpp.len, i.s.cpp });
                names[k] = symbolFor(t, i, mangled) orelse blk: {
                    all = false;
                    break :blk "";
                };
            }
            if (targets.len == 1) names[1] = names[0];
            how = if (all) .{ .symbol = names } else blk: {
                thunk_count += 1;
                break :blk .{ .thunk = thunk_count - 1 };
            };
        }
        bindings.append(A, .{ .info = i, .zig_name = "deinit", .kind = .dtor, .params = &.{}, .ret = .{ .ty = .void, .cpp = "void" }, .is_const = false, .noexcept = true, .how = how, .decl = null, .fn_type = .{ .ret = "void", .params = &.{}, .is_const = false, .noexcept = true } }) catch unreachable;
    }
    if (i.s.relocatable) {
        thunk_count += 1;
        bindings.append(A, .{ .info = i, .zig_name = "clone", .kind = .copy, .params = &.{}, .ret = .{ .ty = .{ .class = i }, .cpp = i.s.cpp }, .is_const = true, .noexcept = true, .how = .{ .thunk = thunk_count - 1 }, .decl = null, .fn_type = .{ .ret = i.s.cpp, .params = &.{}, .is_const = true, .noexcept = true } }) catch unreachable;
    }
}

// ---------------------------------------------------------------- emit helpers

fn zigOf(t: Ty) []const u8 {
    return switch (t) {
        .void => "void",
        .scalar => |s| s,
        .class => |c| c.zig,
        .handle => |c| fmtA("Handle({s})", .{c.zig}),
    };
}

/// Passed to a direct call as itself (C ABI), not by a pointer.
fn byValueOk(t: Ty) bool {
    return switch (t) {
        .void, .scalar => true,
        .class => |c| c.trivial_calls,
        .handle => false,
    };
}

/// The parameter type a raw (C ABI) function takes for p.
fn rawParam(p: PT, thunk: bool) []const u8 {
    const z = zigOf(p.ty);
    return switch (p.ref) {
        .ref => fmtA("*{s}{s}", .{ if (p.is_const) "const " else "", z }),
        .ptr => fmtA("?*{s}{s}", .{ if (p.is_const) "const " else "", z }),
        .value => if (p.ty == .scalar) z else if (!thunk and byValueOk(p.ty)) z else fmtA("*const {s}", .{z}),
    };
}

/// The parameter type the Zig wrapper offers.
fn wrapParam(p: PT) []const u8 {
    const z = zigOf(p.ty);
    return switch (p.ref) {
        .ref => fmtA("*{s}{s}", .{ if (p.is_const) "const " else "", z }),
        .ptr => fmtA("?*{s}{s}", .{ if (p.is_const) "const " else "", z }),
        .value => z,
    };
}

fn retByOut(b: *const Binding) bool {
    if (b.ret.ref != .value) return false;
    return switch (b.ret.ty) {
        .void, .scalar => false,
        .class => b.how == .thunk or !b.ret.ty.class.trivial_calls,
        .handle => true,
    };
}

fn wrapRet(b: *const Binding) []const u8 {
    const z = zigOf(b.ret.ty);
    return switch (b.ret.ref) {
        .ref => fmtA("*{s}{s}", .{ if (b.ret.is_const) "const " else "", z }),
        .ptr => fmtA("?*{s}{s}", .{ if (b.ret.is_const) "const " else "", z }),
        .value => z,
    };
}

fn selfType(b: *const Binding) []const u8 {
    return fmtA("*{s}{s}", .{ if (b.is_const) "const " else "", b.info.zig });
}

/// The raw function type: [out] [this] params.
fn rawFnType(b: *const Binding) []const u8 {
    var w: std.ArrayListUnmanaged(u8) = .empty;
    w.appendSlice(A, "*const fn (") catch unreachable;
    var first = true;
    const thunk = b.how == .thunk;
    const sep = struct {
        fn f(list: *std.ArrayListUnmanaged(u8), f0: *bool) void {
            if (!f0.*) list.appendSlice(A, ", ") catch unreachable;
            f0.* = false;
        }
    }.f;
    if (retByOut(b)) {
        sep(&w, &first);
        w.appendSlice(A, fmtA("*{s}", .{zigOf(b.ret.ty)})) catch unreachable;
    }
    if (b.kind != .static) {
        sep(&w, &first);
        w.appendSlice(A, if (b.kind == .ctor or b.kind == .dtor) fmtA("*{s}", .{b.info.zig}) else selfType(b)) catch unreachable;
    }
    for (b.params) |p| {
        sep(&w, &first);
        w.appendSlice(A, rawParam(p, thunk)) catch unreachable;
    }
    const r = if (retByOut(b)) "void" else wrapRet(b);
    w.appendSlice(A, fmtA(") callconv(.c) {s}", .{r})) catch unreachable;
    return w.items;
}

// C++ spelling for thunks.
fn cppParam(p: PT, k: usize) []const u8 {
    return switch (p.ref) {
        .ref => blk: {
            const base = trim(p.cpp[0 .. p.cpp.len - 1]);
            break :blk fmtA("{s} *a{d}", .{ base, k });
        },
        .ptr => fmtA("{s} a{d}", .{ p.cpp, k }),
        .value => if (p.ty == .scalar) fmtA("{s} a{d}", .{ p.cpp, k }) else fmtA("const {s} *a{d}", .{ stripConst(p.cpp), k }),
    };
}

fn stripConst(s: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, "const ")) s[6..] else s;
}

fn cppArg(p: PT, k: usize) []const u8 {
    return switch (p.ref) {
        .ref => fmtA("*a{d}", .{k}),
        .ptr => fmtA("a{d}", .{k}),
        .value => if (p.ty == .scalar) fmtA("a{d}", .{k}) else fmtA("*a{d}", .{k}),
    };
}

// ---------------------------------------------------------------- emit

const W = std.ArrayListUnmanaged(u8);

fn put(w: *W, comptime fmt: []const u8, args: anytype) void {
    w.appendSlice(A, fmtA(fmt, args)) catch unreachable;
}

fn raw(w: *W, s: []const u8) void {
    w.appendSlice(A, s) catch unreachable;
}

fn symExpr(names: [2][]const u8) []const u8 {
    if (std.mem.eql(u8, names[0], names[1])) return fmtA("\"{s}\"", .{names[0]});
    return fmtA("if (windows) \"{s}\" else \"{s}\"", .{ names[1], names[0] });
}

fn emitZig(targets: []Target, excs: []Exc) []const u8 {
    var w: W = .empty;
    raw(&w,
        \\//! Generated by `zig build occt-bind` (lib/zparades/occt/bind/gen.zig) from
        \\//! bind/spec.zig against OCCT's headers, layouts and archives: do not edit.
        \\//! Direct bindings to OCCT 8: each class as its C++ layout, each method
        \\//! called by its mangled symbol, through its vtable slot, or (inline
        \\//! only) a thunk in direct.cpp. Calls that can throw run in direct.cpp's
        \\//! catch frame and return `Error`. direct.cpp static_asserts every
        \\//! layout assumed here. Runtime pieces (Handle, the catch frame's use,
        \\//! casts) are in rt.zig.
        \\
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\pub const rt = @import("rt.zig");
        \\pub const Handle = rt.Handle;
        \\const windows = builtin.os.tag == .windows;
        \\
        \\
    );

    // Errors.
    put(&w, "/// OCCT's exceptions (Standard_Failure and every class derived from it),\n/// then any other std::exception, then anything else thrown.\npub const Error = error{{\n", .{});
    for (excs) |e| put(&w, "    {s},\n", .{e.name});
    put(&w, "    OutOfMemory,\n    StdException,\n    CppException,\n}};\n\n", .{});
    put(&w, "/// By the catch frame's code (1-based).\npub const errors = [_]Error{{\n", .{});
    for (excs) |e| put(&w, "    error.{s},\n", .{e.name});
    put(&w, "    error.OutOfMemory,\n    error.StdException,\n    error.CppException,\n}};\n\n", .{});

    // Runtime constants.
    const st = infoByCpp("Standard_Transient") orelse fail("spec.zig must bind Standard_Transient", .{});
    const st_lay = targets[0].layouts.get(normType(st.s.cpp)).?;
    const del = vslot(&targets[0], st, "Delete() const") orelse fail("no Standard_Transient::Delete slot", .{});
    put(&w, "/// Standard_Transient: its reference count's offset and the vtable slot of Delete().\npub const refcount_offset = {d};\npub const delete_slot = {d};\n\n", .{ st_lay.fields[0], del });

    const alloc_names = blk: {
        var n: [2][]const u8 = .{ "", "" };
        var f: [2][]const u8 = .{ "", "" };
        for (targets, 0..) |*t, k| {
            n[k] = if (t.windows) "_ZN8Standard8AllocateEy" else "_ZN8Standard8AllocateEm";
            f[k] = "_ZN8Standard4FreeEPv";
            if (!t.syms.contains(n[k])) fail("{s}: no {s}", .{ t.name, n[k] });
        }
        if (targets.len == 1) {
            n[1] = n[0];
            f[1] = f[0];
        }
        break :blk .{ n, f };
    };
    put(&w, "pub const allocate = @extern(*const fn (usize) callconv(.c) ?*anyopaque, .{{ .name = {s} }});\n", .{symExpr(alloc_names[0])});
    put(&w, "pub const free = @extern(*const fn (?*anyopaque) callconv(.c) void, .{{ .name = {s} }});\n\n", .{symExpr(alloc_names[1])});

    // Classes.
    for (infos.items) |*i| {
        if (i.s.kind == .enumeration) {
            emitEnum(&w, targets, i);
            continue;
        }
        const lay = targets[0].layouts.get(normType(i.s.cpp)) orelse fail("no layout for {s}", .{i.s.cpp});
        // Opaque classes may differ in size between targets (a mutex, a
        // standard library member); values may not.
        var win_size = lay.size;
        for (targets[1..]) |*t| {
            const l2 = t.layouts.get(normType(i.s.cpp)).?;
            if (l2.alignment != lay.alignment or (l2.size != lay.size and i.s.kind == .value)) fail("{s}: size differs between targets ({d} vs {d})", .{ i.s.cpp, lay.size, l2.size });
            win_size = l2.size;
        }
        put(&w, "/// `{s}` ({s}, {d} bytes)\npub const {s} = extern struct {{\n", .{ i.s.cpp, @tagName(i.s.kind), lay.size, i.zig });
        if (i.s.kind == .value) {
            const rec = targets[0].records.get(i.s.cpp).?;
            var fk: usize = 0;
            for (inner(rec)) |f| {
                if (!std.mem.eql(u8, str(f, "kind") orelse "", "FieldDecl")) continue;
                const ft = fieldType(typeOf(f)) orelse fail("{s}.{s}: field type `{s}` not bound", .{ i.s.cpp, str(f, "name").?, typeOf(f) });
                put(&w, "    {s}: {s},\n", .{ str(f, "name").?, ft });
                fk += 1;
            }
            if (fk != lay.fields.len) fail("{s}: {d} fields in the AST, {d} in the layout", .{ i.s.cpp, fk, lay.fields.len });
        } else if (i.s.kind != .static) {
            if (win_size != lay.size)
                put(&w, "    _: [if (windows) {d} else {d}]u8 align({d}),\n", .{ win_size, lay.size, lay.alignment })
            else
                put(&w, "    _: [{d}]u8 align({d}),\n", .{ lay.size, lay.alignment });
        }
        put(&w, "\n    pub const cpp_name = \"{s}\";\n", .{i.s.cpp});
        if (i.base) |b| put(&w, "    pub const Base = {s};\n", .{b.zig});
        if (i.s.kind == .transient) put(&w, "    pub const transient = true;\n", .{});
        if (i.base != null and i.s.kind != .static) {
            put(&w, "    pub fn as(self: *{s}, comptime B: type) *B {{\n        return rt.upcast(B, self);\n    }}\n", .{i.zig});
            put(&w, "    pub fn asConst(self: *const {s}, comptime B: type) *const B {{\n        return rt.upcastConst(B, self);\n    }}\n", .{i.zig});
        }
        for (bindings.items) |*b| if (b.info == i) emitWrapper(&w, b);
        put(&w, "}};\n", .{});
        if (i.s.kind == .value) {
            put(&w, "comptime {{\n    std.debug.assert(@sizeOf({s}) == {d} and @alignOf({s}) == {d});\n", .{ i.zig, lay.size, i.zig, lay.alignment });
            const rec = targets[0].records.get(i.s.cpp).?;
            var fk: usize = 0;
            for (inner(rec)) |f| {
                if (!std.mem.eql(u8, str(f, "kind") orelse "", "FieldDecl")) continue;
                put(&w, "    std.debug.assert(@offsetOf({s}, \"{s}\") == {d});\n", .{ i.zig, str(f, "name").?, lay.fields[fk] });
                fk += 1;
            }
            put(&w, "}}\n", .{});
        }
        put(&w, "\n", .{});
    }
    return w.items;
}

const EnumValue = struct { name: []const u8, value: i64 };

fn enumValues(t: *Target, i: *const Info) []EnumValue {
    const rec = t.records.get(i.s.cpp).?;
    var out: std.ArrayListUnmanaged(EnumValue) = .empty;
    var next: i64 = 0;
    for (inner(rec)) |c| {
        if (!std.mem.eql(u8, str(c, "kind") orelse "", "EnumConstantDecl")) continue;
        var v = next;
        for (inner(c)) |x| if (str(x, "value")) |vs| {
            v = std.fmt.parseInt(i64, vs, 10) catch fail("{s}: value {s}", .{ i.s.cpp, vs });
        };
        out.append(A, .{ .name = str(c, "name").?, .value = v }) catch unreachable;
        next = v + 1;
    }
    return out.items;
}

/// The enum's underlying C++ type.
fn enumCpp(t: *Target, i: *const Info) []const u8 {
    const rec = t.records.get(i.s.cpp).?;
    if (rec.object.get("fixedUnderlyingType")) |u| return str(u, "qualType") orelse "int";
    return "int";
}

fn emitEnum(w: *W, targets: []Target, i: *const Info) void {
    const ev = enumValues(&targets[0], i);
    for (targets[1..]) |*t| {
        const e2 = enumValues(t, i);
        if (e2.len != ev.len) fail("{s}: values differ between targets", .{i.s.cpp});
        for (ev, e2) |a, b| if (a.value != b.value) fail("{s}: values differ between targets", .{i.s.cpp});
    }
    const ut = mapType(enumCpp(&targets[0], i)) orelse fail("{s}: underlying type", .{i.s.cpp});
    // Names without their common prefix (`TopAbs_SHAPE` → `SHAPE`).
    var pre: usize = 0;
    if (ev.len > 1) {
        const first = ev[0].name;
        var k: usize = 0;
        outer: while (k < first.len) : (k += 1) {
            for (ev[1..]) |e| if (k >= e.name.len or e.name[k] != first[k]) break :outer;
            if (first[k] == '_') pre = k + 1;
        }
    }
    put(w, "/// `{s}` (enum)\npub const {s} = enum({s}) {{\n", .{ i.s.cpp, i.zig, zigOf(ut.ty) });
    var seen: std.AutoHashMapUnmanaged(i64, void) = .empty;
    for (ev) |e| {
        // Aliases (the same value twice) become declarations below.
        if (seen.contains(e.value)) continue;
        seen.put(A, e.value, {}) catch unreachable;
        const n = e.name[pre..];
        const id = if (n.len == 0 or std.ascii.isDigit(n[0])) fmtA("@\"{s}\"", .{n}) else zigName(n);
        put(w, "    {s} = {d},\n", .{ id, e.value });
    }
    put(w, "    _,\n}};\n\n", .{});
}

fn emitWrapper(w: *W, b: *const Binding) void {
    const i = b.info;
    // Signature.
    var params: W = .empty;
    var args: W = .empty; // raw call arguments
    var pre: W = .empty;
    const out_ret = retByOut(b);
    const ret_t = if (b.kind == .ctor) switch (i.s.kind) {
        .value => i.zig,
        .transient => fmtA("Handle({s})", .{i.zig}),
        else => "void",
    } else wrapRet(b);
    const guarded = !b.noexcept;
    const sig_ret = if (guarded) fmtA("Error!{s}", .{ret_t}) else ret_t;

    var first = true;
    const addParam = struct {
        fn f(list: *W, f0: *bool, s: []const u8) void {
            if (!f0.*) list.appendSlice(A, ", ") catch unreachable;
            f0.* = false;
            list.appendSlice(A, s) catch unreachable;
        }
    }.f;
    var afirst = true;
    if (out_ret) addParam(&args, &afirst, "&out");
    switch (b.kind) {
        .ctor => switch (i.s.kind) {
            .object => {
                addParam(&params, &first, fmtA("self: *{s}", .{i.zig}));
                addParam(&args, &afirst, "self");
            },
            .value => {
                put(&pre, "        var self: {s} = undefined;\n", .{i.zig});
                addParam(&args, &afirst, "&self");
            },
            .transient => {
                put(&pre, "        const self: *{s} = @ptrCast(@alignCast(allocate(@sizeOf({s})) orelse return error.OutOfMemory));\n", .{ i.zig, i.zig });
                addParam(&args, &afirst, "self");
            },
            .static, .enumeration => unreachable,
        },
        .dtor => {
            addParam(&params, &first, fmtA("self: *{s}", .{i.zig}));
            addParam(&args, &afirst, "self");
        },
        .copy, .method => {
            addParam(&params, &first, fmtA("self: {s}", .{selfType(b)}));
            addParam(&args, &afirst, "self");
        },
        .static => {},
    }
    for (b.params, 0..) |p, k| {
        addParam(&params, &first, fmtA("a{d}: {s}", .{ k, wrapParam(p) }));
        const thunk = b.how == .thunk;
        if (p.ref == .value and p.ty != .scalar and (thunk or !byValueOk(p.ty))) {
            put(&pre, "        var t{d} = a{d};\n", .{ k, k });
            addParam(&args, &afirst, fmtA("&t{d}", .{k}));
        } else addParam(&args, &afirst, fmtA("a{d}", .{k}));
    }
    put(w, "    pub fn {s}({s}) {s} {{\n", .{ zigName(b.zig_name), params.items, sig_ret });
    w.appendSlice(A, pre.items) catch unreachable;
    if (out_ret) put(w, "        var out: {s} = undefined;\n", .{zigOf(b.ret.ty)});
    const ft = rawFnType(b);
    const fexpr = switch (b.how) {
        .symbol, .instantiate => |n| fmtA("@extern({s}, .{{ .name = {s} }})", .{ ft, symExpr(n) }),
        .thunk => |n| fmtA("@extern({s}, .{{ .name = \"zparades_occt_t{d}\" }})", .{ ft, n }),
        .virtual => |s| fmtA("rt.virtualFn({s}, self, {d})", .{ ft, s }),
    };
    put(w, "        const f = {s};\n", .{fexpr});
    const raw_ret = if (out_ret) "void" else wrapRet(b);
    const call = if (guarded) fmtA("try rt.guard({s}, f, .{{ {s} }})", .{ raw_ret, args.items }) else fmtA("f({s})", .{args.items});
    if (b.kind == .ctor and i.s.kind == .transient) {
        put(w, "        rt.guard(void, f, .{{ {s} }}) catch |e| {{\n            free(self);\n            return e;\n        }};\n        return Handle({s}).adopt(self);\n", .{ args.items, i.zig });
    } else if (b.kind == .ctor and i.s.kind == .value) {
        put(w, "        {s}{s};\n        return self;\n", .{ if (std.mem.eql(u8, raw_ret, "void")) "" else "_ = ", call });
    } else if (out_ret) {
        put(w, "        {s};\n        return out;\n", .{call});
    } else if (std.mem.eql(u8, raw_ret, "void")) {
        put(w, "        {s};\n", .{call});
    } else {
        put(w, "        return {s};\n", .{call});
    }
    put(w, "    }}\n", .{});
}

fn zigName(n: []const u8) []const u8 {
    const kw = [_][]const u8{ "error", "type", "align", "and", "or", "fn", "const", "var" };
    for (kw) |k| if (std.mem.eql(u8, n, k)) return fmtA("@\"{s}\"", .{n});
    return n;
}

fn emitCpp(targets: []Target, excs: []Exc) []const u8 {
    var w: W = .empty;
    raw(&w,
        \\// Generated by `zig build occt-bind` (lib/zparades/occt/bind/gen.zig) from
        \\// bind/spec.zig: do not edit. The C++ half of direct.zig: one catch
        \\// frame, the thunks for what has no symbol, template members called by
        \\// symbol, and static_asserts on every layout direct.zig assumes.
        \\// Built with -fno-access-control (offsets of private fields).
        \\
        \\#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        \\#pragma clang diagnostic ignored "-Winvalid-offsetof"
        \\#include <cstddef>
        \\#include <cstdint>
        \\#include <cstring>
        \\#include <exception>
        \\#include <new>
        \\#include <string>
        \\#include <type_traits>
        \\
    );
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (infos.items) |i| {
        var hs = std.mem.splitScalar(u8, i.header, ',');
        while (hs.next()) |h| {
            if (seen.contains(h)) continue;
            seen.put(A, h, {}) catch unreachable;
            put(&w, "#include <{s}>\n", .{h});
        }
    }
    for (excs) |e| put(&w, "#include <{s}.hxx>\n", .{e.name});
    put(&w, "#pragma clang diagnostic ignored \"-Wdeprecated-declarations\"\n#pragma clang diagnostic ignored \"-Winvalid-offsetof\"\n", .{});

    put(&w, "\n// Template members direct.zig calls by symbol.\n", .{});
    for (bindings.items) |*b| if (b.how == .instantiate) {
        const i = b.info;
        switch (b.kind) {
            .ctor => put(&w, "template {s}::{s}({s});\n", .{ i.s.cpp, i.base_name, cppList(b.fn_type.params) }),
            .dtor => put(&w, "template {s}::~{s}();\n", .{ i.s.cpp, i.base_name }),
            else => put(&w, "template {s} {s}::{s}({s}){s};\n", .{ b.fn_type.ret, i.s.cpp, str(b.decl.?, "name").?, cppList(b.fn_type.params), if (b.is_const) " const" else "" }),
        }
    };

    put(&w, "\n// Thunks: what has no symbol (inline, implicit).\n", .{});
    for (bindings.items) |*b| if (b.how == .thunk) {
        const i = b.info;
        var ps: W = .empty;
        var first = true;
        const add = struct {
            fn f(list: *W, f0: *bool, s: []const u8) void {
                if (!f0.*) list.appendSlice(A, ", ") catch unreachable;
                f0.* = false;
                list.appendSlice(A, s) catch unreachable;
            }
        }.f;
        const out_ret = retByOut(b);
        if (out_ret) add(&ps, &first, fmtA("{s} *ret", .{stripConst(normType(b.fn_type.ret))}));
        if (b.kind != .static) add(&ps, &first, fmtA("{s}{s} *self", .{ if (b.is_const) "const " else "", i.s.cpp }));
        var as: W = .empty;
        var afirst = true;
        for (b.params, 0..) |p, k| {
            add(&ps, &first, cppParam(p, k));
            add(&as, &afirst, cppArg(p, k));
        }
        const r = if (out_ret) "void" else if (b.ret.ref == .ref) fmtA("{s} *", .{trim(normType(b.fn_type.ret)[0 .. normType(b.fn_type.ret).len - 1])}) else normType(b.fn_type.ret);
        put(&w, "extern \"C\" {s} zparades_occt_t{d}({s}) {{ ", .{ r, b.how.thunk, ps.items });
        switch (b.kind) {
            .ctor => put(&w, "new (self) {s}({s}); }}\n", .{ i.s.cpp, as.items }),
            .dtor => put(&w, "self->~{s}(); }}\n", .{i.base_name}),
            .copy => put(&w, "new (ret) {s}(*self); }}\n", .{i.s.cpp}),
            .static => if (out_ret)
                put(&w, "new (ret) {s}({s}::{s}({s})); }}\n", .{ stripConst(normType(b.fn_type.ret)), i.s.cpp, str(b.decl.?, "name").?, as.items })
            else
                put(&w, "return {s}::{s}({s}); }}\n", .{ i.s.cpp, str(b.decl.?, "name").?, as.items }),
            .method => if (out_ret)
                put(&w, "new (ret) {s}(self->{s}({s})); }}\n", .{ stripConst(normType(b.fn_type.ret)), str(b.decl.?, "name").?, as.items })
            else if (b.ret.ref == .ref)
                put(&w, "return &self->{s}({s}); }}\n", .{ str(b.decl.?, "name").?, as.items })
            else
                put(&w, "return self->{s}({s}); }}\n", .{ str(b.decl.?, "name").?, as.items }),
        }
    };

    raw(&w,
        \\
        \\// The catch frame: runs fn(ctx), which makes the direct calls, and
        \\// turns what it throws into a code (1-based index into direct.zig's
        \\// `errors`, most derived exception first). The message is kept for
        \\// zparades_occt_message.
        \\static thread_local std::string zparades_occt_msg;
        \\extern "C" const char *zparades_occt_message(void) { return zparades_occt_msg.c_str(); }
        \\extern "C" int zparades_occt_try(void (*fn)(void *), void *ctx) {
        \\    try {
        \\        fn(ctx);
        \\        return 0;
        \\    }
        \\
    );
    var by_depth: std.ArrayListUnmanaged(usize) = .empty;
    for (excs, 0..) |_, k| by_depth.append(A, k) catch unreachable;
    for (by_depth.items) |k| put(&w, "    catch (const {s} &e) {{ zparades_occt_msg = e.what(); return {d}; }}\n", .{ excs[k].name, k + 1 });
    put(&w, "    catch (const std::bad_alloc &e) {{ zparades_occt_msg = e.what(); return {d}; }}\n", .{excs.len + 1});
    put(&w, "    catch (const std::exception &e) {{ zparades_occt_msg = e.what(); return {d}; }}\n", .{excs.len + 2});
    put(&w, "    catch (...) {{ zparades_occt_msg = \"a C++ exception\"; return {d}; }}\n}}\n", .{excs.len + 3});

    // Layouts.
    put(&w, "\n// Layouts direct.zig assumes. If one fails, OCCT or the compiler changed:\n// run `zig build occt-bind`.\n", .{});
    var same = true;
    for (infos.items) |*i| if (i.s.kind != .enumeration) for (targets[1..]) |*t| {
        const a = targets[0].layouts.get(normType(i.s.cpp)).?;
        const b = t.layouts.get(normType(i.s.cpp)).?;
        if (!std.mem.eql(u64, a.fields, b.fields) or a.size != b.size) same = false;
    };
    for (targets, 0..) |*t, k| {
        if (same and k > 0) break;
        if (!same) put(&w, "{s} {s}\n", .{ if (k == 0) "#if" else "#elif", if (t.windows) "defined(_WIN32)" else "!defined(_WIN32)" });
        for (infos.items) |*i| {
            if (i.s.kind == .enumeration) {
                const ev = enumValues(t, i);
                put(&w, "static_assert(sizeof({s}) == sizeof({s}), \"{s}: size\");\n", .{ i.s.cpp, enumCpp(t, i), i.s.cpp });
                for (ev) |e| put(&w, "static_assert((long long){s}{s} == {d}, \"{s}: value\");\n", .{ if (boolOf(t.records.get(i.s.cpp).?, "scopedEnumTag") or str(t.records.get(i.s.cpp).?, "scopedEnumTag") != null) fmtA("{s}::", .{i.s.cpp}) else "", e.name, e.value, e.name });
                continue;
            }
            const lay = t.layouts.get(normType(i.s.cpp)).?;
            put(&w, "static_assert(sizeof({s}) == {d} && alignof({s}) == {d}, \"{s}: size; run zig build occt-bind\");\n", .{ i.s.cpp, lay.size, i.s.cpp, lay.alignment, i.s.cpp });
            if (i.s.kind == .value) {
                const rec = t.records.get(i.s.cpp).?;
                var fk: usize = 0;
                for (inner(rec)) |f| {
                    if (!std.mem.eql(u8, str(f, "kind") orelse "", "FieldDecl")) continue;
                    put(&w, "static_assert(offsetof({s}, {s}) == {d}, \"{s}::{s}: offset\");\n", .{ i.s.cpp, str(f, "name").?, lay.fields[fk], i.s.cpp, str(f, "name").? });
                    fk += 1;
                }
            }
            if (i.base) |b| {
                put(&w, "static_assert(std::is_base_of<{s}, {s}>::value, \"{s}: base\");\n", .{ b.s.cpp, i.s.cpp, i.s.cpp });
            }
            if (i.s.kind == .value or i.s.kind == .object) {
                put(&w, "static_assert((std::is_trivially_copy_constructible<{s}>::value && std::is_trivially_destructible<{s}>::value) == {s}, \"{s}: trivial for calls\");\n", .{ i.s.cpp, i.s.cpp, if (i.trivial_calls) "true" else "false", i.s.cpp });
            }
            if (i.s.kind == .transient) {
                put(&w, "static_assert(std::is_base_of<Standard_Transient, {s}>::value, \"{s}: transient\");\n", .{ i.s.cpp, i.s.cpp });
            }
        }
        const st = infoByCpp("Standard_Transient").?;
        put(&w, "static_assert(offsetof(Standard_Transient, myRefCount_) == {d}, \"Standard_Transient: reference count\");\n", .{t.layouts.get(normType(st.s.cpp)).?.fields[0]});
        put(&w, "static_assert(sizeof(opencascade::handle<Standard_Transient>) == sizeof(void *), \"Handle: one pointer\");\n", .{});
    }
    if (!same) put(&w, "#endif\n", .{});

    // Vtable slots.
    raw(&w,
        \\
        \\// The vtable slot of a virtual member (Itanium: a member pointer to a
        \\// virtual function holds 1 + its offset in the vtable).
        \\template <class M> static long zparades_occt_slot(M m) {
        \\    struct { std::uintptr_t ptr; std::ptrdiff_t adj; } r;
        \\    static_assert(sizeof(m) == sizeof(r), "Itanium member pointers");
        \\    std::memcpy(&r, &m, sizeof r);
        \\    return (r.ptr & 1) ? (long)((r.ptr - 1) / sizeof(void *)) : -1;
        \\}
        \\
        \\// How many of the vtable slots direct.zig calls through are wrong (0).
        \\extern "C" int zparades_occt_check_slots(void) {
        \\    int bad = 0;
        \\
    );
    const st = infoByCpp("Standard_Transient").?;
    _ = st;
    put(&w, "    if (zparades_occt_slot(&Standard_Transient::Delete) != {d}) bad++;\n", .{vslot(&targets[0], infoByCpp("Standard_Transient").?, "Delete() const").?});
    for (bindings.items) |*b| if (b.how == .virtual) {
        const name = str(b.decl.?, "name").?;
        put(&w, "    if (zparades_occt_slot(static_cast<{s} ({s}::*)({s}){s}>(&{s}::{s})) != {d}) bad++;\n", .{ normType(b.fn_type.ret), b.info.s.cpp, cppList(b.fn_type.params), if (b.is_const) " const" else "", b.info.s.cpp, name, b.how.virtual });
    };
    put(&w, "    return bad;\n}}\n", .{});
    return w.items;
}

fn cppList(ps: []const []const u8) []const u8 {
    var w: W = .empty;
    for (ps, 0..) |p, k| {
        if (k > 0) w.appendSlice(A, ", ") catch unreachable;
        w.appendSlice(A, normType(p)) catch unreachable;
    }
    return w.items;
}

// ---------------------------------------------------------------- main

pub fn main(init: std.process.Init) !void {
    arena_state = .init(std.heap.page_allocator);
    A = arena_state.allocator();
    io = init.io;
    const args = try init.minimal.args.toSlice(A);
    if (args.len < 5) fail("usage: gen <zig> <out dir> <cache dir> <name>=<triple>=<occt prefix>...", .{});
    zig_exe = args[1];
    const out_dir = args[2];
    cache_dir = args[3];
    std.Io.Dir.cwd().createDirPath(io, cache_dir) catch {};

    var targets: std.ArrayListUnmanaged(Target) = .empty;
    for (args[4..]) |a| {
        var it = std.mem.splitScalar(u8, a, '=');
        const name = it.next().?;
        const triple = it.next() orelse fail("bad target {s}", .{a});
        const prefix = it.next() orelse fail("bad target {s}", .{a});
        try targets.append(A, .{ .name = name, .triple = triple, .prefix = prefix, .windows = std.mem.indexOf(u8, triple, "windows") != null });
    }
    if (targets.items.len > 2) fail("at most two targets (Linux, Windows)", .{});
    if (targets.items.len == 2 and (targets.items[0].windows or !targets.items[1].windows)) fail("give Linux first, then Windows", .{});

    for (&spec.classes) |*c| {
        const lt = std.mem.indexOfScalar(u8, c.cpp, '<');
        const base_name = if (lt) |k| c.cpp[0..k] else c.cpp;
        try infos.append(A, .{
            .s = c,
            .zig = c.zig orelse c.cpp,
            .base_name = base_name,
            .template_args = if (lt) |k| c.cpp[k + 1 .. c.cpp.len - 1] else null,
            .header = c.header orelse fmtA("{s}.hxx", .{base_name}),
        });
    }

    for (targets.items) |*t| loadTarget(t);

    // Bases, triviality.
    for (infos.items) |*i| {
        if (i.s.kind == .enumeration) continue;
        const rec = targets.items[0].records.get(i.s.cpp).?;
        const dd = rec.object.get("definitionData") orelse json.Value{ .null = {} };
        i.polymorphic = boolOf(dd, "isPolymorphic");
        i.abstract = boolOf(dd, "isAbstract");
        var nontrivial = false;
        for ([_][]const u8{ "copyCtor", "moveCtor", "dtor" }) |k| {
            if (dd == .object) if (dd.object.get(k)) |x| {
                if (boolOf(x, "nonTrivial")) nontrivial = true;
            };
        }
        i.trivial_calls = !nontrivial;
        if (rec.object.get("bases")) |bs| if (bs == .array and bs.array.items.len > 0) {
            // The first (primary) base only: it is at offset 0, so a pointer to
            // the class is one to it. Other bases are not bound.
            for (bs.array.items) |x| if (boolOf(x, "isVirtual")) fail("{s}: a virtual base", .{i.s.cpp});
            const bt = normType(typeOf(bs.array.items[0]));
            if (infoByCpp(bt)) |b| {
                for (targets.items) |*t| {
                    const lay = t.layouts.get(normType(i.s.cpp)) orelse fail("{s}: no layout for {s} (its base)", .{ t.name, i.s.cpp });
                    if (lay.bases.len < 1 or lay.bases[0] != 0) fail("{s}: base {s} not at offset 0", .{ i.s.cpp, bt });
                }
                i.base = b;
            } else if (i.s.kind == .transient) fail("{s}: base {s} must be in spec.zig too (for Handle casts)", .{ i.s.cpp, bt });
        };
        if (i.s.kind == .value and !i.trivial_calls) {
            // Mirrored fields still hold; such a value is passed by pointer.
        }
    }

    for (infos.items) |*i| {
        for (i.s.methods) |m| bind(targets.items, i, m);
        bindSpecial(targets.items, i);
    }

    const excs = scanExceptions(targets.items[0].inc);

    var counts = [_]usize{ 0, 0, 0, 0 };
    for (bindings.items) |b| counts[@intFromEnum(std.meta.activeTag(b.how))] += 1;
    std.debug.print("occt-bind: {d} calls: {d} by symbol, {d} virtual, {d} thunks, {d} template members; {d} exception classes\n", .{ bindings.items.len, counts[0], counts[1], counts[2], counts[3], excs.len });

    const zig_src = emitZig(targets.items, excs);
    const cpp_src = emitCpp(targets.items, excs);
    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(io, .{ .sub_path = fmtA("{s}/direct.zig", .{out_dir}), .data = zig_src });
    try cwd.writeFile(io, .{ .sub_path = fmtA("{s}/direct.cpp", .{out_dir}), .data = cpp_src });
}

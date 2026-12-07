#!/bin/sh
# Build a minimal static OCCT 8.0.1 with zig c++ for the Graven OCCT bridge.
#
# Usage: scripts/build-occt.sh <install-prefix> [work-dir]
#   ZIG   zig executable (default: zig)
#   JOBS  parallel jobs (default: ninja's choice)
#   CPU   zig -mcpu value (default: baseline, so the libraries run on any
#         machine of this architecture; "native" tunes for this one only)
#   TARGET  zig target to build for (default: x86_64-linux-gnu.2.28 on 64-bit
#         Linux, else this machine's), e.g. x86_64-windows-gnu to cross-build
#         OCCT for Windows from Linux
#
# Needs git, cmake and ninja. Takes about 17 minutes on 4 cores (13 for
# Windows, cross-built from Linux).
# Then: zig build occt-test -Docct=<install-prefix>
#
# Writes <install-prefix>/MANIFEST: the OCCT tag, the zig version and target
# that built it, the CPU, and this script's SHA-256 (the recipe). A build is
# only usable with the zig version that made it (its libc++), which
# build.zig checks. scripts/package-occt.sh makes a release archive of it.
set -eu

prefix=${1:?usage: build-occt.sh <install-prefix> [work-dir]}
work=${2:-$PWD/occt-work}
zig=${ZIG:-zig}
cpu=${CPU:-baseline}
target=${TARGET:-}
# Linux x86-64 builds for glibc 2.28 (RHEL/Alma 8, Debian 10, Ubuntu 18.10 and
# later) unless told otherwise: the archive then links into programs for any
# glibc from 2.28 up. Zig supplies that glibc's headers and stubs.
if [ -z "$target" ] && [ "$(uname -s)-$(uname -m)" = Linux-x86_64 ]; then
    target=x86_64-linux-gnu.2.28
fi
tag=V8_0_1
# RapidJSON (MIT, header only) for the glTF writer (TKDEGLTF), pinned.
rapidjson_commit=297637bc0a0f00dc504dbc1a47ebdaa577f8ae19
recipe=$(sha256sum "$0" | cut -d' ' -f1)

mkdir -p "$work"
src="$work/occt"
build="$work/build"
wrap="$work/zig-wrappers"

if [ ! -d "$src/.git" ]; then
    git clone --depth 1 --branch "$tag" https://github.com/Open-Cascade-SAS/occt "$src"
fi

rapidjson="$work/rapidjson"
if [ ! -d "$rapidjson/.git" ]; then
    git init -q "$rapidjson"
    git -C "$rapidjson" fetch -q --depth 1 https://github.com/Tencent/rapidjson "$rapidjson_commit"
    git -C "$rapidjson" checkout -q FETCH_HEAD
fi

# OCCT adds GCC's libstdc++ to its Linux thread libraries. Zig links libc++,
# and mixing the two C++ runtimes breaks at link or run time, so drop it.
csf="$src/adm/cmake/occt_csf.cmake"
if grep -q 'set (CSF_ThreadLibs  "pthread rt stdc++")' "$csf"; then
    sed -i 's/set (CSF_ThreadLibs  "pthread rt stdc++")/set (CSF_ThreadLibs  "pthread rt")/' "$csf"
elif ! grep -q 'set (CSF_ThreadLibs  "pthread rt")' "$csf"; then
    echo "build-occt.sh: CSF_ThreadLibs line not found in $csf; check the patch for this OCCT version" >&2
    exit 1
fi

# CMake will not take a compiler command with arguments, so wrap each zig tool.
mkdir -p "$wrap"
for t in cc c++ ar ranlib; do
    case $t in
        cc | c++) flags="${target:+-target $target} -mcpu=$cpu" ;;
        *) flags= ;;
    esac
    printf '#!/bin/sh\nexec "%s" %s %s "$@"\n' "$zig" "$t" "$flags" > "$wrap/zig-$t"
    chmod +x "$wrap/zig-$t"
done

# Cross builds: tell CMake the system it builds for, and lay the install out
# as on Unix (lib/, include/opencascade/) whatever the system, so build.zig
# finds every target's libraries in the same places.
cross=
case $target in
    *-windows-*) cross="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=${target%%-*}" ;;
esac

# Every module that needs no third-party library beyond RapidJSON (header
# only): foundation, modelling data and algorithms, visualization (TKV3d,
# TKService, TKMeshVS: no OpenGL, so no TKOpenGl; no FreeType, X11 or Tk),
# the application framework (OCAF, its binary and XML formats, TObj) and data
# exchange (STEP, IGES, glTF, OBJ, VRML, STL, PLY, XCAF). Left out: Draw (the
# test shell, Tcl/Tk), TBB, FFmpeg, FreeImage, VTK, Draco, OpenVR.
# A static library unused by a program adds nothing to it.
cmake -S "$src" -B "$build" -G Ninja \
    -DCMAKE_C_COMPILER="$wrap/zig-cc" -DCMAKE_CXX_COMPILER="$wrap/zig-c++" \
    -DCMAKE_AR="$wrap/zig-ar" -DCMAKE_RANLIB="$wrap/zig-ranlib" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_LIBRARY_TYPE=Static \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DINSTALL_DIR_LAYOUT=Unix $cross \
    -DBUILD_MODULE_FoundationClasses=ON -DBUILD_MODULE_ModelingData=ON \
    -DBUILD_MODULE_ModelingAlgorithms=ON -DBUILD_MODULE_Visualization=ON \
    -DBUILD_MODULE_ApplicationFramework=ON -DBUILD_MODULE_DataExchange=ON \
    -DBUILD_MODULE_Draw=OFF \
    -DUSE_RAPIDJSON=ON -D3RDPARTY_RAPIDJSON_INCLUDE_DIR="$rapidjson/include" \
    -DUSE_FREETYPE=OFF -DUSE_TK=OFF -DUSE_XLIB=OFF -DUSE_OPENGL=OFF \
    -DUSE_GLES2=OFF -DUSE_D3D=OFF -DUSE_FREEIMAGE=OFF -DUSE_FFMPEG=OFF \
    -DUSE_OPENVR=OFF -DUSE_TBB=OFF -DUSE_VTK=OFF -DUSE_DRACO=OFF

if [ -n "${JOBS:-}" ]; then
    ninja -C "$build" -j "$JOBS" install
else
    ninja -C "$build" install
fi

# What built it, for build.zig's check and for the release archive's name.
zig_version=$("$zig" version)
[ -n "$target" ] || target=$("$zig" env | sed -n 's/^ *\.target = "\([^-.]*\)-\([^-.]*\)[^-]*-\([a-z]*\).*/\1-\2-\3/p')
cat > "$prefix/MANIFEST" <<EOF
occt=$tag
rapidjson=$rapidjson_commit
zig=$zig_version
target=$target
cpu=$cpu
recipe=$recipe
EOF

echo "OCCT $tag installed to $prefix ($target, cpu $cpu, zig $zig_version)"

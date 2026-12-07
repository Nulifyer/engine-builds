#!/bin/bash
# Builds one Linux x86-64 variant of a CMake engine and packages it as
# <name>-<tag>-linux-<variant>.tar.gz in the current directory, with every library the
# binaries need beside them (rpath $ORIGIN) and the upstream licenses under licenses/.
#
#   build-cmake.sh <cpu|vulkan|cuda|rocm> <tag> <source> [target]
#
# target is the CUDA architecture for cuda (sm_120), the gfx target for rocm (gfx1151, or a
# family such as gfx110X), and an optional name for a cpu or vulkan variant (avx512). The engine is described by environment variables:
#   NAME        asset prefix, such as llama
#   TARGETS     CMake targets to build, space separated
#   BINARIES    files under the build's bin directory to ship, space separated
#   ARCH        the CUDA architecture string, such as 120a-real (default the number in target)
#   COMMON_FLAGS and CPU_FLAGS, VULKAN_FLAGS, CUDA_FLAGS, ROCM_FLAGS
#               extra CMake arguments; {target} becomes the target, {arch} the CUDA
#               architecture number (120), {gpus} the gfx list (gfx1100;gfx1101;...) and
#               {number} the tag's trailing number (13046 for b13046)
#   VARIANT_FLAGS  extra CMake arguments for this variant alone
#   LICENSES    license files in the source tree to ship, space separated
# ROCm builds need ROCM_PATH (an extracted TheRock tarball); CUDA builds need CUDA_PATH.
set -euo pipefail

kind=$1
tag=$2
source=$(realpath "$3")
target=${4:-}
: "${NAME:?}" "${TARGETS:?}" "${BINARIES:?}"

case "$kind" in
    cpu | vulkan) variant="$kind-${target:-x86_64}" ;;
    cuda | rocm)
        [ -n "$target" ] || { echo "$kind needs a target" >&2; exit 2; }
        variant="$kind-$target"
        ;;
    *) echo "unknown variant $kind" >&2; exit 2 ;;
esac
name="$NAME-$tag-linux-$variant"

case "$target" in
    gfx103X) gpus="gfx1030;gfx1031;gfx1032;gfx1034" ;;
    gfx110X) gpus="gfx1100;gfx1101;gfx1102" ;;
    gfx120X) gpus="gfx1200;gfx1201" ;;
    *) gpus="$target" ;;
esac
arch=${ARCH:-${target#sm_}}
number=${tag##*[!0-9]}
expand() {
    local value=${1//\{target\}/$target}
    value=${value//\{arch\}/$arch}
    value=${value//\{number\}/$number}
    echo "${value//\{gpus\}/$gpus}"
}

flags=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON)
eval "flags+=($(expand "${COMMON_FLAGS:-}"))"
bundle_root=""
case "$kind" in
    cpu) eval "flags+=($(expand "${CPU_FLAGS:-}"))" ;;
    vulkan) eval "flags+=($(expand "${VULKAN_FLAGS:-}"))" ;;
    cuda)
        : "${CUDA_PATH:?set CUDA_PATH to the CUDA toolkit}"
        bundle_root="$CUDA_PATH"
        flags+=(-DCMAKE_CUDA_COMPILER="$CUDA_PATH/bin/nvcc")
        eval "flags+=($(expand "${CUDA_FLAGS:-}"))"
        ;;
    rocm)
        : "${ROCM_PATH:?set ROCM_PATH to the extracted TheRock tarball}"
        bundle_root="$ROCM_PATH"
        bitcode=$(find "$ROCM_PATH" -type d -name bitcode -print -quit)
        flags+=(
            -DCMAKE_C_COMPILER="$ROCM_PATH/llvm/bin/clang"
            -DCMAKE_CXX_COMPILER="$ROCM_PATH/llvm/bin/clang++"
            -DCMAKE_HIP_FLAGS="--rocm-path=$ROCM_PATH --rocm-device-lib-path=$bitcode"
            -DCMAKE_PREFIX_PATH="$ROCM_PATH"
        )
        eval "flags+=($(expand "${ROCM_FLAGS:-}"))"
        ;;
esac
eval "flags+=($(expand "${VARIANT_FLAGS:-}"))"

build=$(mktemp -d)
echo "cmake ${flags[*]}"
cmake -S "$source" -B "$build" "${flags[@]}"
# shellcheck disable=SC2086
cmake --build "$build" -j"$(nproc)" --target $TARGETS

stage="$PWD/$name"
rm -rf "$stage"
mkdir -p "$stage/licenses"
for binary in $BINARIES; do
    found=$(find "$build" -type f -name "$binary" -perm -u+x | head -1)
    [ -n "$found" ] || { echo "missing binary $binary" >&2; exit 1; }
    cp -L "$found" "$stage/"
done

soname() { objdump -p "$1" 2>/dev/null | awk '/SONAME/ { print $2 }'; }
# Every library of the build, as a real file under its SONAME; backend modules keep their
# file names, which is what ggml_backend_load_all looks for.
find "$build" -type f -name '*.so*' | while read -r library; do
    so=$(soname "$library")
    cp -L "$library" "$stage/${so:-${library##*/}}"
done

if [ -n "$bundle_root" ]; then
    # The toolkit's own libraries, from what the binaries and libraries link. The NVIDIA
    # driver (libcuda) comes from the host.
    lib_path="$stage:$bundle_root/lib:$bundle_root/lib64:$bundle_root/lib/llvm/lib:$bundle_root/lib/rocm_sysdeps/lib"
    for pass in 1 2 3; do
        for file in "$stage"/*; do
            [ -f "$file" ] && file -b "$file" | grep -q ELF || continue
            LD_LIBRARY_PATH="$lib_path" ldd "$file" | awk -v root="$bundle_root" 'index($3, root) == 1 { print $3 }' \
                | while read -r library; do
                    so=$(soname "$library")
                    [ -e "$stage/${so:-${library##*/}}" ] || cp -L "$library" "$stage/${so:-${library##*/}}"
                done
        done
    done
    if [ "$kind" = rocm ]; then
        # rocBLAS and hipBLASLt load their kernel databases by path next to their libraries.
        for database in rocblas hipblaslt; do
            if [ -d "$ROCM_PATH/lib/$database/library" ] && ls "$stage"/lib"$database".so* >/dev/null 2>&1; then
                mkdir -p "$stage/$database"
                cp -rL "$ROCM_PATH/lib/$database/library" "$stage/$database/"
            fi
        done
        # Libraries split by kpack (rocBLAS, rocSOLVER, hipBLASLt) find their device code in
        # .kpack/<name>_<gfx>.kpack beside them, the second path their .rocm_kpack_ref lists.
        for file in "$stage"/*.so*; do
            readelf -p .rocm_kpack_ref "$file" 2>/dev/null \
                | grep -ao '\.kpack/[A-Za-z0-9_]*@GFXARCH@\.kpack' || true
        done | sort -u | while read -r pattern; do
            found=0
            for gpu in ${gpus//;/ }; do
                archive="$ROCM_PATH/${pattern//@GFXARCH@/$gpu}"
                if [ -f "$archive" ]; then
                    mkdir -p "$stage/.kpack"
                    cp -L "$archive" "$stage/.kpack/"
                    found=1
                else
                    echo "no $archive" >&2
                fi
            done
            [ "$found" = 1 ] || { echo "no device code for $pattern" >&2; exit 1; }
        done
    fi
fi

for file in "$stage"/*; do
    [ -f "$file" ] && file -b "$file" | grep -q ELF || continue
    patchelf --set-rpath '$ORIGIN' "$file"
done
missing=$(cd "$stage" && for binary in $BINARIES; do ldd "$binary" | grep 'not found' | grep -v 'libcuda\.so' || true; done)
[ -z "$missing" ] || { echo "unresolved libraries:" >&2; echo "$missing" >&2; exit 1; }

for license in ${LICENSES:-LICENSE}; do
    [ -f "$source/$license" ] && cp "$source/$license" "$stage/licenses/$(echo "$license" | tr / _)"
done
if [ -n "$bundle_root" ]; then
    find "$bundle_root" -maxdepth 4 -iname 'LICENSE*' -path '*doc*' -exec cp {} "$stage/licenses/" \; 2>/dev/null || true
fi

tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='2000-01-01' -czf "$name.tar.gz" "$name"
ls -l "$name.tar.gz"

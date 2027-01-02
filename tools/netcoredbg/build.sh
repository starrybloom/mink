#!/bin/sh
# Builds Mink's patched netcoredbg for macOS arm64 from pinned sources and
# packages it as the zip checked in under prebuilt/ (#837). Every input is pinned
# here: after changing this script or a patch, bump MINK_PATCH, build with the
# netcoredbg workflow, and replace prebuilt/ and the lockfile pin (see PROVENANCE).
#
# Usage: tools/netcoredbg/build.sh [output-dir]   (default dist/netcoredbg)
# Needs git, cmake, clang and the .NET SDK version below.

set -eu

NETCOREDBG_VERSION=3.2.0-1092
NETCOREDBG_COMMIT=9744e1f051866215611b8440c638042aa2aa2f72
RUNTIME_VERSION=v10.0.13
RUNTIME_COMMIT=6aa72daa24f66c01c3d7b6a32519e9d21396deec
DOTNET_SDK_VERSION=10.0.402
# Matches the app (src/desktop/Package.swift).
DEPLOYMENT_TARGET=14.0
MINK_PATCH=3

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-$ROOT/dist/netcoredbg}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

if [ "$(uname -s)-$(uname -m)" != "Darwin-arm64" ]; then
    echo "error: this build supports macOS arm64 only" >&2
    exit 1
fi

DOTNET_DIR="${DOTNET_ROOT:-$(dirname "$(realpath "$(command -v dotnet)")")}"
if ! "$DOTNET_DIR/dotnet" --list-sdks | grep -q "^$DOTNET_SDK_VERSION "; then
    echo "error: .NET SDK $DOTNET_SDK_VERSION is required in $DOTNET_DIR" >&2
    exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mink-netcoredbg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

# fetch <repository> <commit> <directory> [sparse paths...]
fetch() {
    repository="$1" commit="$2" directory="$3"
    shift 3
    git init -q "$directory"
    git -C "$directory" remote add origin "https://github.com/$repository"
    if [ $# -gt 0 ]; then
        git -C "$directory" sparse-checkout set "$@"
    fi
    git -C "$directory" fetch -q --depth 1 --filter=blob:none origin "$commit"
    git -C "$directory" checkout -q --detach "$commit"
}

echo "==> Fetching netcoredbg $NETCOREDBG_VERSION and dotnet/runtime $RUNTIME_VERSION"
fetch Samsung/netcoredbg "$NETCOREDBG_COMMIT" "$WORK/src"
fetch dotnet/runtime "$RUNTIME_COMMIT" "$WORK/runtime" src/coreclr src/native eng

for patch in "$ROOT"/tools/netcoredbg/patches/*.patch; do
    echo "==> Applying $(basename "$patch")"
    git -C "$WORK/src" apply --whitespace=nowarn "$patch"
done

printf '{"sdk":{"version":"%s","rollForward":"disable"}}\n' "$DOTNET_SDK_VERSION" > "$WORK/src/global.json"

echo "==> Building"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
cmake -S "$WORK/src" -B "$WORK/build" \
    -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_INSTALL_PREFIX="$WORK/stage/netcoredbg" \
    -DDOTNET_DIR="$DOTNET_DIR" \
    -DCORECLR_DIR="$WORK/runtime/src/coreclr"
cmake --build "$WORK/build" --target install --parallel "${BUILD_JOBS:-4}"

cp "$WORK/src/LICENSE" "$WORK/stage/netcoredbg/LICENSE"
cp "$WORK/runtime/LICENSE.TXT" "$WORK/stage/netcoredbg/LICENSE-dotnet.txt"
cp "$WORK/runtime/THIRD-PARTY-NOTICES.TXT" "$WORK/stage/netcoredbg/THIRD-PARTY-NOTICES.txt"
# Libraries netcoredbg vendors and links into the macOS build.
for notice in linenoise-ng/LICENSE json/LICENSE.MIT; do
    printf '\n----- netcoredbg third_party/%s -----\n\n' "$notice"
    cat "$WORK/src/third_party/$notice"
done >> "$WORK/stage/netcoredbg/THIRD-PARTY-NOTICES.txt"

ARCHIVE=netcoredbg-osx-arm64.zip
rm -f "$OUT/$ARCHIVE"
ditto -c -k --norsrc --noextattr --keepParent "$WORK/stage/netcoredbg" "$OUT/$ARCHIVE"
(cd "$OUT" && shasum -a 256 "$ARCHIVE" > "$ARCHIVE.sha256")
cp "$WORK/stage/netcoredbg/LICENSE" "$WORK/stage/netcoredbg/LICENSE-dotnet.txt" \
    "$WORK/stage/netcoredbg/THIRD-PARTY-NOTICES.txt" "$OUT/"
echo "netcoredbg-$NETCOREDBG_VERSION-mink.$MINK_PATCH" > "$OUT/release-tag"

echo "==> $OUT/$ARCHIVE"
cat "$OUT/$ARCHIVE.sha256"

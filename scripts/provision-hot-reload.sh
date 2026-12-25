#!/bin/sh
# Builds the Hot Reload startup hook and delta helper completely offline into
# the app's resource directory.
#
# Both helpers have zero <PackageReference> items and tools/hot-reload/NuGet.config
# clears all package sources, so restore/build never downloads anything from the
# network. MinkHotReloadDelta compiles against the Roslyn assemblies already
# provisioned in the roslyn-language-server resource directory and resolves
# them at runtime from the sibling directory.

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROSLYN_DIR="${ROSLYN_TOOL_DIR:-$ROOT/src/desktop/features/Resources/roslyn-language-server}"
DEST="${HOT_RELOAD_DEST_DIR:-$ROOT/src/desktop/features/Resources/hot-reload}"
HOOK_PROJECT="$ROOT/tools/hot-reload/MinkHotReloadHook/MinkHotReloadHook.csproj"
DELTA_PROJECT="$ROOT/tools/hot-reload/MinkHotReloadDelta/MinkHotReloadDelta.csproj"

if ! command -v dotnet >/dev/null 2>&1; then
    echo "error: dotnet SDK not found on PATH" >&2
    exit 1
fi

for dll in Microsoft.CodeAnalysis.dll Microsoft.CodeAnalysis.CSharp.dll \
    Microsoft.CodeAnalysis.Workspaces.dll Microsoft.CodeAnalysis.CSharp.Workspaces.dll; do
    if [ ! -f "$ROSLYN_DIR/$dll" ]; then
        echo "error: bundled Roslyn assembly not found: $ROSLYN_DIR/$dll" >&2
        echo "       Run ./scripts/provision-roslyn.sh first (or set ROSLYN_TOOL_DIR)." >&2
        exit 1
    fi
done

if grep -R '<PackageReference' "$ROOT/tools/hot-reload" >/dev/null 2>&1; then
    echo "error: Hot Reload projects must not use NuGet PackageReference items" >&2
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/mink-hot-reload.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1

echo "==> Building MinkHotReloadHook (offline)"
dotnet build "$HOOK_PROJECT" -c Release --nologo -v:q \
    -p:RestoreIgnoreFailedSources=true \
    -o "$TMP/hook-out"

echo "==> Building MinkHotReloadDelta (offline)"
dotnet build "$DELTA_PROJECT" -c Release --nologo -v:q \
    -p:RestoreIgnoreFailedSources=true \
    -p:RoslynDir="$ROSLYN_DIR/" \
    -o "$TMP/delta-out"

mkdir -p "$DEST"
find "$DEST" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' -exec rm -rf {} +

cp -f "$TMP/hook-out/MinkHotReloadHook.dll" "$DEST/MinkHotReloadHook.dll"
cp -f "$TMP/delta-out/MinkHotReloadDelta.dll" "$DEST/MinkHotReloadDelta.dll"
cp -f "$TMP/delta-out/MinkHotReloadDelta.deps.json" "$DEST/MinkHotReloadDelta.deps.json"
cp -f "$TMP/delta-out/MinkHotReloadDelta.runtimeconfig.json" "$DEST/MinkHotReloadDelta.runtimeconfig.json"

for required in MinkHotReloadHook.dll MinkHotReloadDelta.dll \
    MinkHotReloadDelta.deps.json MinkHotReloadDelta.runtimeconfig.json; do
    if [ ! -s "$DEST/$required" ]; then
        echo "error: missing built Hot Reload artifact: $DEST/$required" >&2
        exit 1
    fi
done

echo "provisioned Hot Reload helpers -> $DEST"

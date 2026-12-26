#!/bin/sh
# Assembles a single self-contained macOS application bundle (dist/Mink.app)
# with every IDE language server bundled inside Contents/Resources and zero
# external user prerequisites.
#
# Usage:
#   ./scripts/bundle-app.sh [--skip-provision] [--out <path/to/Mink.app>]

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Mink.app"
SKIP_PROVISION=0
BUNDLE_NETCOREDBG=0
if [ "$(uname -m)" = "arm64" ]; then
    BUNDLE_NETCOREDBG=1
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-provision)
            SKIP_PROVISION=1
            ;;
        --out)
            shift
            APP="${1:-}"
            ;;
        --out=*)
            APP="${1#*=}"
            ;;
        -h|--help)
            echo "Usage: bundle-app.sh [--skip-provision] [--out <path/to/Mink.app>]"
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done

if [ "$SKIP_PROVISION" != "1" ]; then
    echo "==> Provisioning bundled language servers"
    "$ROOT/scripts/provision-roslyn.sh"
    "$ROOT/scripts/provision-companion-tools.sh" --fetch \
        --require tsgo \
        --require postgres-language-server \
        --require sqls
    "$ROOT/scripts/provision-netcoredbg.sh" --fetch
    "$ROOT/scripts/provision-hot-reload.sh"
fi

echo "==> Building Rust backend and UniFFI bindings"
"$ROOT/scripts/build-bindings.sh"

echo "==> Building Mink release binary"
cd "$ROOT/src/desktop"
swift build -c release --product Mink
BUILD_DIR="$(swift build -c release --show-bin-path)"
BIN="$BUILD_DIR/Mink"
if [ ! -x "$BIN" ]; then
    echo "error: release binary not found at $BIN" >&2
    exit 1
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp -f "$BIN" "$APP/Contents/MacOS/Mink"
chmod +x "$APP/Contents/MacOS/Mink"

# Embed and relocate libmink_backend.dylib so Mink.app never points at the
# build tree.
cp -f "$ROOT/target/release/libmink_backend.dylib" "$APP/Contents/Frameworks/libmink_backend.dylib"
chmod 755 "$APP/Contents/Frameworks/libmink_backend.dylib"
install_name_tool -id "@rpath/libmink_backend.dylib" "$APP/Contents/Frameworks/libmink_backend.dylib"
OLD_BACKEND_DYLIB="$(otool -L "$APP/Contents/MacOS/Mink" | awk '/libmink_backend\.dylib/ {print $1; exit}')"
if [ -n "$OLD_BACKEND_DYLIB" ]; then
    install_name_tool -change "$OLD_BACKEND_DYLIB" "@rpath/libmink_backend.dylib" "$APP/Contents/MacOS/Mink"
fi
if ! otool -l "$APP/Contents/MacOS/Mink" | grep -q '@executable_path/../Frameworks'; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Mink"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Mink</string>
    <key>CFBundleDisplayName</key>
    <string>Mink</string>
    <key>CFBundleIdentifier</key>
    <string>dev.mink.desktop</string>
    <key>CFBundleExecutable</key>
    <string>Mink</string>
    <key>CFBundleIconFile</key>
    <string>mink-app-icon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

cp -f "$ROOT/src/desktop/design-system/resources/mink-app-icon.icns" "$APP/Contents/Resources/mink-app-icon.icns"

# Copy SwiftPM resource bundles, removing the duplicate server copies from
# MinkFeatures.bundle so each language server ships exactly once inside
# Contents/Resources/.
for bundle in "$BUILD_DIR"/*.bundle; do
    [ -d "$bundle" ] || continue
    name="$(basename "$bundle")"
    rsync -a "$bundle/" "$APP/Contents/Resources/$name/"
done
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/Contents/Resources/roslyn-language-server"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/Contents/Resources/companion-tools"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/Contents/Resources/netcoredbg"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/Contents/Resources/hot-reload"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/roslyn-language-server"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/companion-tools"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/netcoredbg"
rm -rf "$APP/Contents/Resources/mink-native_MinkFeatures.bundle/hot-reload"

# Copy single authoritative copies of Roslyn, companion servers, netcoredbg,
# and the Hot Reload helpers.
rsync -a --delete --exclude '.gitkeep' \
    "$ROOT/src/desktop/features/Resources/roslyn-language-server/" \
    "$APP/Contents/Resources/roslyn-language-server/"
rsync -a --delete --exclude '.gitkeep' \
    "$ROOT/src/desktop/features/Resources/companion-tools/" \
    "$APP/Contents/Resources/companion-tools/"
if [ "$BUNDLE_NETCOREDBG" = "1" ]; then
    rsync -a --delete --exclude '.gitkeep' \
        "$ROOT/src/desktop/features/Resources/netcoredbg/" \
        "$APP/Contents/Resources/netcoredbg/"
fi
rsync -a --delete --exclude '.gitkeep' \
    "$ROOT/src/desktop/features/Resources/hot-reload/" \
    "$APP/Contents/Resources/hot-reload/"

echo "==> Verifying self-contained bundle"
for required in \
    "$APP/Contents/Resources/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer" \
    "$APP/Contents/Resources/companion-tools/tsgo/tsgo" \
    "$APP/Contents/Resources/companion-tools/tsgo/lib.es5.d.ts" \
    "$APP/Contents/Resources/companion-tools/postgres-language-server/postgres-language-server" \
    "$APP/Contents/Resources/companion-tools/sqls/sqls" \
    "$APP/Contents/Resources/netcoredbg/netcoredbg" \
    "$APP/Contents/Resources/netcoredbg/libdbgshim.dylib" \
    "$APP/Contents/Resources/netcoredbg/ManagedPart.dll" \
    "$APP/Contents/Resources/hot-reload/MinkHotReloadHook.dll" \
    "$APP/Contents/Resources/hot-reload/MinkHotReloadDelta.dll"
do
    case "$required" in
        */netcoredbg/*) [ "$BUNDLE_NETCOREDBG" = "1" ] || continue ;;
    esac
    if [ ! -e "$required" ]; then
        echo "error: missing bundled artifact: $required" >&2
        exit 1
    fi
done

for mach_o in \
    "$APP/Contents/MacOS/Mink" \
    "$APP/Contents/Frameworks/libmink_backend.dylib" \
    "$APP/Contents/Resources/companion-tools/tsgo/tsgo" \
    "$APP/Contents/Resources/companion-tools/postgres-language-server/postgres-language-server" \
    "$APP/Contents/Resources/companion-tools/sqls/sqls" \
    "$APP/Contents/Resources/netcoredbg/netcoredbg" \
    "$APP/Contents/Resources/netcoredbg/libdbgshim.dylib"
do
    case "$mach_o" in
        */netcoredbg/*)
            [ "$BUNDLE_NETCOREDBG" = "1" ] || continue
            lipo "$mach_o" -verify_arch arm64
            ;;
    esac
    BAD_DYLIBS="$(otool -L "$mach_o" | tail -n +2 | awk '{print $1}' | grep -vE '^(/System/Library/|/usr/lib/|@rpath/|@executable_path/|@loader_path/)' || true)"
    if [ -n "$BAD_DYLIBS" ]; then
        echo "error: $mach_o links against non-system dynamic libraries:" >&2
        echo "$BAD_DYLIBS" >&2
        exit 1
    fi
done

echo "==> Bundled server architectures"
file "$APP/Contents/MacOS/Mink" \
     "$APP/Contents/Frameworks/libmink_backend.dylib" \
     "$APP/Contents/Resources/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer" \
     "$APP/Contents/Resources/companion-tools/tsgo/tsgo" \
     "$APP/Contents/Resources/companion-tools/postgres-language-server/postgres-language-server" \
     "$APP/Contents/Resources/companion-tools/sqls/sqls"
if [ "$BUNDLE_NETCOREDBG" = "1" ]; then
    file "$APP/Contents/Resources/netcoredbg/netcoredbg" \
         "$APP/Contents/Resources/netcoredbg/libdbgshim.dylib"
fi

echo "==> Ad-hoc signing $APP"
codesign --force --sign - "$APP/Contents/Frameworks/libmink_backend.dylib"
if [ "$BUNDLE_NETCOREDBG" = "1" ]; then
    codesign --force --sign - "$APP/Contents/Resources/netcoredbg/libdbgshim.dylib"
    codesign --force --sign - "$APP/Contents/Resources/netcoredbg/netcoredbg"
fi
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
du -sh "$APP"
echo "==> Done: $APP"

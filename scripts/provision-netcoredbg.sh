#!/bin/sh
# Provisions the bundled netcoredbg debugger (and its sibling runtime/DLL
# files) into the app's resource directory so Mink.app ships a self-contained
# debugger on Apple Silicon, the supported Mac debugger target (#827).
#
# By default provisioning is offline/cache-only: the cached tool directory is
# copied from $NETCOREDBG_DIR (default $HOME/.mink/tools/netcoredbg). Pass
# --fetch (or NETCOREDBG_FETCH=1) to download a missing tool strictly verified
# against tools/bundled-tools.lock.json into $NETCOREDBG_DIR. An asset the
# lockfile names by "path" is checked into the repository: it is verified and
# unpacked into the default cache without --fetch or a download. A fetched copy
# records its asset's SHA-256 and is refused (or fetched again) once the lockfile
# pins a different one, so an old cache never replaces the pinned build (#837).
# A hand-made directory given with --source is trusted as it is. Pass --from-path
# (or NETCOREDBG_FROM_PATH=1) to fall back to a netcoredbg executable on PATH.

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOCKFILE="${NETCOREDBG_LOCKFILE:-$ROOT/tools/bundled-tools.lock.json}"
DEFAULT_ROOT="$HOME/.mink/tools/netcoredbg"
SRC_ROOT="${NETCOREDBG_DIR:-$DEFAULT_ROOT}"
MARKER=".mink-asset-sha256"
DST_ROOT="${NETCOREDBG_DEST_DIR:-$ROOT/src/desktop/features/Resources/netcoredbg}"

FROM_PATH=0
case "${NETCOREDBG_FROM_PATH:-0}" in
    1|true|yes|on) FROM_PATH=1 ;;
esac

FETCH=0
case "${NETCOREDBG_FETCH:-0}" in
    1|true|yes|on) FETCH=1 ;;
esac

usage() {
    cat <<'EOF'
Usage: provision-netcoredbg.sh [options]

Options:
  --fetch             Download netcoredbg from bundled-tools.lock.json (SHA256-verified).
  --from-path         Allow falling back to a netcoredbg executable on PATH.
  --source <dir>      Override NETCOREDBG_DIR (directory containing netcoredbg).
  --dest <dir>        Override the netcoredbg resource destination.
  --lockfile <path>   Override NETCOREDBG_LOCKFILE.
  -h, --help          Show this help.

Environment:
  NETCOREDBG_DIR        Source directory (default ~/.mink/tools/netcoredbg)
  NETCOREDBG_DEST_DIR   Destination directory (default app Resources/netcoredbg)
  NETCOREDBG_LOCKFILE   Lockfile path (default tools/bundled-tools.lock.json)
  NETCOREDBG_FETCH      Set to 1 to fetch missing netcoredbg using the lockfile
  NETCOREDBG_FROM_PATH  Set to 1 to allow PATH fallback
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --fetch)
            FETCH=1
            ;;
        --from-path)
            FROM_PATH=1
            ;;
        --source)
            shift
            SRC_ROOT="${1:-}"
            ;;
        --source=*)
            SRC_ROOT="${1#*=}"
            ;;
        --dest)
            shift
            DST_ROOT="${1:-}"
            ;;
        --dest=*)
            DST_ROOT="${1#*=}"
            ;;
        --lockfile)
            shift
            LOCKFILE="${1:-}"
            ;;
        --lockfile=*)
            LOCKFILE="${1#*=}"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

find_tool() {
    if [ -f "$SRC_ROOT/netcoredbg" ]; then
        printf 'dir:%s\n' "$SRC_ROOT"
        return 0
    fi
    if [ -f "$SRC_ROOT/netcoredbg/netcoredbg" ]; then
        printf 'dir:%s\n' "$SRC_ROOT/netcoredbg"
        return 0
    fi
    if [ "$FROM_PATH" = "1" ]; then
        path_bin="$(command -v netcoredbg 2>/dev/null || true)"
        if [ -n "$path_bin" ] && [ -f "$path_bin" ]; then
            printf 'file:%s\n' "$path_bin"
            return 0
        fi
    fi
    return 1
}

fetch_tool() {
    if [ ! -f "$LOCKFILE" ]; then
        echo "error: lockfile not found at $LOCKFILE" >&2
        return 1
    fi
    python3 - "$LOCKFILE" "$SRC_ROOT" "$ROOT" <<'PY'
import hashlib
import json
import os
import pathlib
import platform
import shutil
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

lock_path, src_root, root_dir = sys.argv[1], sys.argv[2], sys.argv[3]

with open(lock_path, "r", encoding="utf-8") as handle:
    lock = json.load(handle)

entry = next(
    (item for item in lock.get("tools", []) if item.get("name") == "netcoredbg"),
    None,
)
if not entry:
    print(f"error: tool 'netcoredbg' is not present in {lock_path}", file=sys.stderr)
    sys.exit(1)

system = platform.system().lower()
machine = platform.machine().lower()
if system == "darwin":
    plat = "macos-arm64" if machine in ("arm64", "aarch64") else "macos-x64"
elif system == "linux":
    plat = "linux-arm64" if machine in ("arm64", "aarch64") else "linux-x64"
elif system == "windows":
    plat = "windows-x64"
else:
    print(f"error: unsupported platform {system}/{machine}", file=sys.stderr)
    sys.exit(1)


def download_verified(url, expected_sha256, dest):
    digest = hashlib.sha256()
    with urllib.request.urlopen(url) as response, open(dest, "wb") as out:
        while True:
            chunk = response.read(65536)
            if not chunk:
                break
            digest.update(chunk)
            out.write(chunk)
    actual = digest.hexdigest()
    if actual != expected_sha256:
        raise RuntimeError(
            f"SHA256 mismatch for {url}: expected {expected_sha256}, got {actual}"
        )


def fetch_licenses(out_dir):
    for lic in entry.get("licenses", []):
        if lic.get("bundled"):
            continue
        url = lic.get("url")
        sha = lic.get("sha256")
        name = lic.get("name", "LICENSE")
        if url and sha:
            download_verified(url, sha, os.path.join(out_dir, name))


assets = entry.get("assets", {})
asset = assets.get(plat)
if not asset:
    print(f"error: no netcoredbg asset for {plat}", file=sys.stderr)
    sys.exit(1)

os.makedirs(os.path.dirname(src_root) or ".", exist_ok=True)
stage_dir = tempfile.mkdtemp(prefix="mink-fetch-netcoredbg-")
try:
    archive = os.path.join(stage_dir, "_download")
    if "path" in asset:
        print(f"unpacking netcoredbg {entry.get('version', '')} ({plat}) from {asset['path']}...")
        url = pathlib.Path(root_dir, asset["path"]).resolve().as_uri()
    else:
        print(f"downloading netcoredbg {entry.get('version', '')} ({plat})...")
        url = asset["url"]
    download_verified(url, asset["sha256"], archive)

    extract_dir = os.path.join(stage_dir, "_extract")
    os.makedirs(extract_dir, exist_ok=True)
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as zf:
            zf.extractall(extract_dir)
    else:
        with tarfile.open(archive, "r:*") as tf:
            tf.extractall(extract_dir)

    exe_name = "netcoredbg.exe" if plat.startswith("windows") else "netcoredbg"
    found = None
    for root, _, files in os.walk(extract_dir):
        if "__MACOSX" in root:
            continue
        if exe_name in files:
            found = root
            break
    if not found:
        raise RuntimeError(f"'{exe_name}' not found inside downloaded netcoredbg archive")

    bundle_dir = os.path.join(stage_dir, "_bundle")
    os.makedirs(bundle_dir, exist_ok=True)
    for item in os.listdir(found):
        shutil.move(os.path.join(found, item), os.path.join(bundle_dir, item))
    for item in os.listdir(bundle_dir):
        path = os.path.join(bundle_dir, item)
        if item == exe_name or item.endswith((".dylib", ".so")):
            os.chmod(path, 0o755)
    fetch_licenses(bundle_dir)
    with open(os.path.join(bundle_dir, ".mink-asset-sha256"), "w", encoding="utf-8") as marker:
        marker.write(asset["sha256"] + "\n")

    if os.path.isdir(src_root):
        shutil.rmtree(src_root)
    shutil.move(bundle_dir, src_root)
except Exception as exc:
    print(f"error: failed to fetch netcoredbg: {exc}", file=sys.stderr)
    sys.exit(1)
finally:
    shutil.rmtree(stage_dir, ignore_errors=True)
PY
}

# A field of the asset the lockfile pins for this platform; empty when unset.
pinned() {
    [ -f "$LOCKFILE" ] || return 0
    python3 - "$LOCKFILE" "$(uname -s)" "$(uname -m)" "$1" <<'PY'
import json
import sys

lock_path, system, machine, field = sys.argv[1:5]
system = {"darwin": "macos", "linux": "linux"}.get(system.lower(), "windows")
arch = "arm64" if machine.lower() in ("arm64", "aarch64") else "x64"
with open(lock_path, "r", encoding="utf-8") as handle:
    tools = json.load(handle).get("tools", [])
for tool in tools:
    if tool.get("name") == "netcoredbg":
        print(tool.get("assets", {}).get(f"{system}-{arch}", {}).get(field, ""))
PY
}

# True when a cached directory is not the build the lockfile pins.
is_stale() {
    sha="$(pinned sha256)"
    [ -n "$sha" ] || return 1
    if [ -f "$1/$MARKER" ]; then
        [ "$(cat "$1/$MARKER")" != "$sha" ]
    else
        case "$1" in
            "$DEFAULT_ROOT"|"$DEFAULT_ROOT"/*) return 0 ;;
            *) return 1 ;;
        esac
    fi
}

validate_macos_bundle() {
    dir="$1"
    [ "$(uname -s)" = "Darwin" ] || return 0
    host_arch="$(uname -m)"
    for bin in "$dir/netcoredbg" "$dir/libdbgshim.dylib"; do
        [ -f "$bin" ] || continue
        info="$(file "$bin")"
        echo "  $info"
        case "$host_arch" in
            arm64)
                printf '%s' "$info" | grep -q 'arm64' || {
                    echo "error: $bin is not arm64: $info" >&2
                    return 1
                }
                ;;
            x86_64)
                printf '%s' "$info" | grep -q 'x86_64' || {
                    echo "error: $bin is not x86_64: $info" >&2
                    return 1
                }
                ;;
        esac
        otool_out="$(otool -L "$bin")"
        echo "  otool -L $bin:"
        printf '%s\n' "$otool_out" | sed 's/^/    /'
        bad="$(printf '%s\n' "$otool_out" | tail -n +2 | awk '{print $1}' | grep -vE '^(/System/Library/|/usr/lib/|@rpath/|@executable_path/|@loader_path/)' || true)"
        if [ -n "$bad" ]; then
            echo "error: $bin links against non-system dynamic libraries:" >&2
            echo "$bad" >&2
            return 1
        fi
    done
    return 0
}

# A checked-in asset needs no download, so it fills the default cache without
# --fetch. A directory the caller chose is only replaced with --fetch.
if [ "$SRC_ROOT" = "$DEFAULT_ROOT" ] && [ -n "$(pinned path)" ]; then
    FETCH=1
fi

found="$(find_tool || true)"
case "$found" in
    dir:*)
        if is_stale "${found#dir:}"; then
            if [ "$FETCH" != "1" ]; then
                echo "error: cached netcoredbg in ${found#dir:} is not the build pinned in $LOCKFILE (rerun with --fetch)" >&2
                exit 1
            fi
            found=""
        fi
        ;;
esac
if [ -z "$found" ] && [ "$FETCH" = "1" ]; then
    if fetch_tool; then
        found="$(find_tool || true)"
    fi
fi

if [ -z "$found" ]; then
    echo "error: netcoredbg was not found in $SRC_ROOT or PATH (pass --fetch to download from the lockfile or --from-path to search PATH)" >&2
    exit 1
fi

kind="${found%%:*}"
source_path="${found#*:}"
mkdir -p "$DST_ROOT"
if [ "$kind" = "dir" ]; then
    rsync -a --delete --exclude '.gitkeep' --exclude "$MARKER" "$source_path/" "$DST_ROOT/"
else
    cp -f "$source_path" "$DST_ROOT/netcoredbg"
fi
chmod +x "$DST_ROOT/netcoredbg" 2>/dev/null || true
if [ -f "$DST_ROOT/libdbgshim.dylib" ]; then
    chmod +x "$DST_ROOT/libdbgshim.dylib" 2>/dev/null || true
fi
if [ -f "$DST_ROOT/libdbgshim.so" ]; then
    chmod +x "$DST_ROOT/libdbgshim.so" 2>/dev/null || true
fi

validate_macos_bundle "$DST_ROOT" || exit 1
echo "provisioned netcoredbg -> $DST_ROOT/netcoredbg"

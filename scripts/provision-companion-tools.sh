#!/bin/sh
# Copies (and optionally fetches from tools/bundled-tools.lock.json) native
# companion language-server binaries into the app's resource directory so they
# are bundled into Mink.app (Contents/Resources/companion-tools) with zero
# external user prerequisites.
#
# By default provisioning is offline/cache-only: missing tools are skipped with
# a message unless marked required with --require <tool> or
# COMPANION_REQUIRE_TOOLS="tsgo ...". Pass --fetch (or COMPANION_FETCH=1) to
# download missing tools strictly verified against tools/bundled-tools.lock.json
# into $COMPANION_TOOLS_DIR (default $HOME/.mink/tools).
#
# Sources are looked up in:
#   $COMPANION_TOOLS_DIR/<tool>/<tool>   (copies full sibling directory, e.g. tsgo lib.*.d.ts)
#   $COMPANION_TOOLS_DIR/<tool>
# and, when --from-path or COMPANION_TOOLS_FROM_PATH=1 is set, then on PATH.

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOCKFILE="${COMPANION_TOOLS_LOCKFILE:-$ROOT/tools/bundled-tools.lock.json}"
SRC_ROOT="${COMPANION_TOOLS_DIR:-$HOME/.mink/tools}"
DST_ROOT="${COMPANION_TOOLS_DEST_DIR:-$ROOT/src/desktop/features/Resources/companion-tools}"
ALL_TOOLS="tsgo postgres-language-server sqls"
TOOLS="${COMPANION_TOOLS:-$ALL_TOOLS}"
REQUIRED="${COMPANION_REQUIRE_TOOLS:-}"

FROM_PATH=0
case "${COMPANION_TOOLS_FROM_PATH:-0}" in
    1|true|yes|on) FROM_PATH=1 ;;
esac

FETCH=0
case "${COMPANION_FETCH:-0}" in
    1|true|yes|on) FETCH=1 ;;
esac

usage() {
    cat <<'EOF'
Usage: provision-companion-tools.sh [options]

Options:
  --tool <name>       Provision only this tool (repeatable via COMPANION_TOOLS).
  --require <name>    Fail when this tool cannot be found.
  --fetch             Download missing tools from tools/bundled-tools.lock.json (SHA256-verified).
  --from-path         Allow falling back to executables on PATH.
  --source <dir>      Override COMPANION_TOOLS_DIR.
  --dest <dir>        Override the companion-tools resource destination.
  --lockfile <path>   Override COMPANION_TOOLS_LOCKFILE.
  -h, --help          Show this help.

Environment:
  COMPANION_TOOLS_DIR        Source cache directory (default ~/.mink/tools)
  COMPANION_TOOLS_DEST_DIR   Destination directory (default app Resources)
  COMPANION_TOOLS_LOCKFILE   Lockfile path (default tools/bundled-tools.lock.json)
  COMPANION_TOOLS            Space-separated tool subset (default all three)
  COMPANION_REQUIRE_TOOLS    Space-separated tools that must be found
  COMPANION_FETCH            Set to 1 to fetch missing tools using the lockfile
  COMPANION_TOOLS_FROM_PATH  Set to 1 to allow PATH fallback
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
        --tool)
            shift
            TOOLS="${1:-}"
            ;;
        --tool=*)
            TOOLS="${1#*=}"
            ;;
        --require)
            shift
            REQUIRED="$REQUIRED ${1:-}"
            ;;
        --require=*)
            REQUIRED="$REQUIRED ${1#*=}"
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

is_required() {
    case " $REQUIRED " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

find_tool() {
    tool="$1"
    if [ -f "$SRC_ROOT/$tool/$tool" ]; then
        printf 'dir:%s\n' "$SRC_ROOT/$tool"
        return 0
    fi
    if [ -f "$SRC_ROOT/$tool" ]; then
        printf 'file:%s\n' "$SRC_ROOT/$tool"
        return 0
    fi
    if [ "$FROM_PATH" = "1" ]; then
        path_bin="$(command -v "$tool" 2>/dev/null || true)"
        if [ -n "$path_bin" ] && [ -f "$path_bin" ]; then
            printf 'file:%s\n' "$path_bin"
            return 0
        fi
    fi
    return 1
}

fetch_tool() {
    tool="$1"
    if [ ! -f "$LOCKFILE" ]; then
        echo "error: lockfile not found at $LOCKFILE" >&2
        return 1
    fi
    python3 - "$LOCKFILE" "$tool" "$SRC_ROOT" <<'PY'
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

lock_path, tool_name, src_root = sys.argv[1], sys.argv[2], sys.argv[3]

with open(lock_path, "r", encoding="utf-8") as handle:
    lock = json.load(handle)

entry = next((item for item in lock.get("tools", []) if item.get("name") == tool_name), None)
if not entry:
    print(f"error: tool '{tool_name}' is not present in {lock_path}", file=sys.stderr)
    sys.exit(1)

system = platform.system().lower()
machine = platform.machine().lower()
if system == "darwin":
    plat = "macos-arm64" if machine in ("arm64", "aarch64") else "macos-x64"
elif system == "linux":
    plat = "linux-x64"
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
        raise RuntimeError(f"SHA256 mismatch for {url}: expected {expected_sha256}, got {actual}")

def fetch_licenses(out_dir):
    for lic in entry.get("licenses", []):
        if lic.get("bundled"):
            continue
        url = lic.get("url")
        sha = lic.get("sha256")
        name = lic.get("name", "LICENSE")
        if url and sha:
            download_verified(url, sha, os.path.join(out_dir, name))

os.makedirs(src_root, exist_ok=True)
target_dir = os.path.join(src_root, tool_name)
stage_dir = tempfile.mkdtemp(prefix=f"mink-fetch-{tool_name}-")
try:
    layout = entry.get("archive_layout", "raw-binary")
    assets = entry.get("assets", {})
    go_source = entry.get("go_source")
    exe_suffix = ".exe" if plat.startswith("windows") else ""
    out_bin = os.path.join(stage_dir, f"{tool_name}{exe_suffix}")

    if tool_name == "sqls" and plat == "macos-arm64" and go_source and shutil.which("go"):
        print(f"building native arm64 {tool_name} ({go_source})...")
        env = os.environ.copy()
        env["CGO_ENABLED"] = "1"
        env["GOOS"] = "darwin"
        env["GOARCH"] = "arm64"
        subprocess.run(["go", "install", go_source], env=env, check=True)
        gopath = subprocess.check_output(["go", "env", "GOPATH"], env=env, text=True).strip()
        gobin = subprocess.check_output(["go", "env", "GOBIN"], env=env, text=True).strip() or os.path.join(gopath, "bin")
        candidates = [
            os.path.join(gobin, "darwin_arm64", tool_name),
            os.path.join(gobin, tool_name),
        ]
        built = next((p for p in candidates if os.path.isfile(p)), None)
        if not built:
            raise RuntimeError(f"built sqls binary not found in {candidates}")
        shutil.copy2(built, out_bin)
        os.chmod(out_bin, 0o755)
        fetch_licenses(stage_dir)
    else:
        asset = assets.get(plat)
        if not asset and plat == "macos-arm64" and "macos-x64" in assets:
            print(f"warning: no native macos-arm64 asset for {tool_name}; falling back to macos-x64", file=sys.stderr)
            asset = assets["macos-x64"]
        if not asset:
            raise RuntimeError(f"no asset for '{tool_name}' on {plat}")
        archive = os.path.join(stage_dir, "_download")
        print(f"downloading {tool_name} {entry.get('version', '')} ({plat})...")
        download_verified(asset["url"], asset["sha256"], archive)

        if layout == "npm-typescript-lib":
            extract_dir = os.path.join(stage_dir, "_extract")
            os.makedirs(extract_dir, exist_ok=True)
            with tarfile.open(archive, "r:gz") as tf:
                tf.extractall(extract_dir)
            lib_dir = os.path.join(extract_dir, "package", "lib")
            for item in os.listdir(lib_dir):
                shutil.move(os.path.join(lib_dir, item), os.path.join(stage_dir, item))
            rename = entry.get("binary_rename", {})
            src_name = f"{rename.get('from', 'tsc')}{exe_suffix}"
            dst_name = f"{rename.get('to', tool_name)}{exe_suffix}"
            shutil.move(os.path.join(stage_dir, src_name), os.path.join(stage_dir, dst_name))
            os.chmod(os.path.join(stage_dir, dst_name), 0o755)
            for lic in ("LICENSE", "NOTICE.txt"):
                lic_src = os.path.join(extract_dir, "package", lic)
                if os.path.isfile(lic_src):
                    shutil.copy2(lic_src, os.path.join(stage_dir, lic))
            shutil.rmtree(extract_dir)
            os.remove(archive)
        elif layout == "zip-binary":
            extract_dir = os.path.join(stage_dir, "_extract")
            os.makedirs(extract_dir, exist_ok=True)
            with zipfile.ZipFile(archive) as zf:
                zf.extractall(extract_dir)
            found = None
            target_file = f"{tool_name}{exe_suffix}"
            for root, _, files in os.walk(extract_dir):
                if target_file in files:
                    found = os.path.join(root, target_file)
                    break
            if not found:
                raise RuntimeError(f"executable '{target_file}' not found inside zip for {tool_name}")
            shutil.move(found, out_bin)
            os.chmod(out_bin, 0o755)
            shutil.rmtree(extract_dir)
            os.remove(archive)
            fetch_licenses(stage_dir)
        else:
            shutil.move(archive, out_bin)
            os.chmod(out_bin, 0o755)
            fetch_licenses(stage_dir)

    if os.path.isdir(target_dir):
        shutil.rmtree(target_dir)
    shutil.move(stage_dir, target_dir)
except Exception as exc:
    shutil.rmtree(stage_dir, ignore_errors=True)
    print(f"error: failed to fetch {tool_name}: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}

FAILED=0
for tool in $TOOLS; do
    found="$(find_tool "$tool" || true)"
    if [ -z "$found" ] && [ "$FETCH" = "1" ]; then
        if fetch_tool "$tool"; then
            found="$(find_tool "$tool" || true)"
        else
            FAILED=1
            continue
        fi
    fi
    if [ -z "$found" ]; then
        if is_required "$tool"; then
            echo "error: required companion tool '$tool' was not found in $SRC_ROOT or PATH" >&2
            FAILED=1
        else
            echo "skipping $tool: not found in $SRC_ROOT or PATH (pass --fetch to download from lockfile or --from-path to search PATH)"
        fi
        continue
    fi
    kind="${found%%:*}"
    source_path="${found#*:}"
    dst_dir="$DST_ROOT/$tool"
    dst="$dst_dir/$tool"
    mkdir -p "$dst_dir"
    if [ "$kind" = "dir" ]; then
        rsync -a --delete --exclude '.gitkeep' "$source_path/" "$dst_dir/"
        chmod +x "$dst" 2>/dev/null || true
    else
        cp -f "$source_path" "$dst"
        chmod +x "$dst"
    fi
    echo "provisioned $tool -> $dst"
done

if [ "$FAILED" -ne 0 ]; then
    echo "error: one or more required companion tools are missing" >&2
    exit 1
fi

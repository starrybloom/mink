#!/bin/sh
# Copies optional companion language-server binaries into the app's resource
# directory so they are bundled into the Mink .app (Contents/Resources) instead
# of being resolved from a user-local install path.
#
# Each tool is optional: missing tools are skipped with a message so the app
# still builds and falls back to PATH or user-local tools at runtime. Mark a
# tool as required with --require <tool> or COMPANION_REQUIRE_TOOLS="tsgo ..."
# to make a missing tool a hard failure.
#
# Sources are looked up in:
#   $COMPANION_TOOLS_DIR/<tool>/<tool>
#   $COMPANION_TOOLS_DIR/<tool>
#     (COMPANION_TOOLS_DIR defaults to $HOME/.mink/tools)
# and, when --from-path or COMPANION_TOOLS_FROM_PATH=1 is set, then on PATH.

set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_ROOT="${COMPANION_TOOLS_DIR:-$HOME/.mink/tools}"
DST_ROOT="${COMPANION_TOOLS_DEST_DIR:-$ROOT/src/desktop/features/Resources/companion-tools}"
ALL_TOOLS="tsgo postgres-language-server sqls"
TOOLS="${COMPANION_TOOLS:-$ALL_TOOLS}"
REQUIRED="${COMPANION_REQUIRE_TOOLS:-}"

FROM_PATH=0
case "${COMPANION_TOOLS_FROM_PATH:-0}" in
    1|true|yes|on) FROM_PATH=1 ;;
esac

usage() {
    cat <<'EOF'
Usage: provision-companion-tools.sh [options]

Options:
  --tool <name>       Provision only this tool (repeatable via COMPANION_TOOLS).
  --require <name>    Fail when this tool cannot be found.
  --from-path         Allow falling back to executables on PATH.
  --source <dir>      Override COMPANION_TOOLS_DIR.
  --dest <dir>        Override the companion-tools resource destination.
  -h, --help          Show this help.

Environment:
  COMPANION_TOOLS_DIR        Source directory (default ~/.mink/tools)
  COMPANION_TOOLS_DEST_DIR   Destination directory (default app Resources)
  COMPANION_TOOLS            Space-separated tool subset (default all three)
  COMPANION_REQUIRE_TOOLS    Space-separated tools that must be found
  COMPANION_TOOLS_FROM_PATH  Set to 1 to allow PATH fallback
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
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
    for candidate in "$SRC_ROOT/$tool/$tool" "$SRC_ROOT/$tool"; do
        if [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    if [ "$FROM_PATH" = "1" ]; then
        path_bin="$(command -v "$tool" 2>/dev/null || true)"
        if [ -n "$path_bin" ] && [ -f "$path_bin" ]; then
            printf '%s\n' "$path_bin"
            return 0
        fi
    fi
    return 1
}

FAILED=0
for tool in $TOOLS; do
    source_path="$(find_tool "$tool" || true)"
    if [ -z "$source_path" ]; then
        if is_required "$tool"; then
            echo "error: required companion tool '$tool' was not found in $SRC_ROOT or PATH" >&2
            FAILED=1
        else
            echo "skipping $tool: not found in $SRC_ROOT or PATH (set COMPANION_TOOLS_FROM_PATH=1 or --from-path to search PATH)"
        fi
        continue
    fi
    dst_dir="$DST_ROOT/$tool"
    dst="$dst_dir/$tool"
    mkdir -p "$dst_dir"
    if [ -d "$source_path" ]; then
        rsync -a --delete "$source_path/" "$dst_dir/"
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

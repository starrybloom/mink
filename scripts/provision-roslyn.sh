#!/bin/sh
# Copies the self-contained Roslyn language server into the app's resource
# directory so it is bundled into the Mink .app (Contents/Resources) instead of
# being resolved from a user-local install path.
#
# The source is Mink's provisioned tool directory. Override it with
# ROSLYN_TOOL_DIR if your copy lives elsewhere. The tool must be the
# self-contained layout: the `Microsoft.CodeAnalysis.LanguageServer` apphost
# (and its DLLs) plus an optional private `dotnet/` runtime directory.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${ROSLYN_TOOL_DIR:-$HOME/.mink/tools/roslyn-language-server}"
DST="$ROOT/src/desktop/features/Resources/roslyn-language-server"

if [ ! -x "$SRC/Microsoft.CodeAnalysis.LanguageServer" ]; then
    echo "error: Roslyn apphost not found at $SRC/Microsoft.CodeAnalysis.LanguageServer" >&2
    echo "       Set ROSLYN_TOOL_DIR, or install roslyn-language-server first." >&2
    exit 1
fi

mkdir -p "$DST"
rsync -a --delete --exclude '.gitkeep' "$SRC/" "$DST/"
echo "provisioned Roslyn language server -> $DST"

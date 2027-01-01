#!/usr/bin/env bash
# Run the desktop tests and fail unless Swift Testing reports that the run
# finished. A test that stops the main run loop ends the process with status 0
# and no summary (#935). Arguments are passed to `swift test`.
set -uo pipefail

cd "$(dirname "$0")/../src/desktop" || exit 1

log="$(mktemp)"
trap 'rm -f "$log"' EXIT

swift test "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

if [[ $status -ne 0 ]]; then
    exit "$status"
fi
if ! grep -qE 'Test run with [0-9]+ tests?' "$log"; then
    echo "error: swift test exited 0 without a 'Test run with' summary; the run did not finish." >&2
    exit 1
fi

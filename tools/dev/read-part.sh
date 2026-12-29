#!/usr/bin/env bash
# Read one partition in download mode without touching the phone.
# Usage: read-part.sh <partition> <outfile>
set -euo pipefail
. "$(dirname "$0")/../download-mode.sh"
[ $# = 2 ] || {
    echo "usage: read-part.sh <partition> <outfile>" >&2
    exit 2
}

out=$(realpath -m "$2")
tmp=$out.part
rm -f "$tmp"

if download_mode upload.log upload "${DA_OPTS[@]}" "$1" "$tmp" &&
    grep -q "Upload complete!" "$DL_WORK/upload.log" && [ -s "$tmp" ]; then
    mv "$tmp" "$out"
else
    rm -f "$tmp"
    echo "read failed, see $DL_WORK/upload.log" >&2
    exit 1
fi
restart_phone
echo "$1 saved to $out"

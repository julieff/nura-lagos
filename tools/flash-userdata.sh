#!/usr/bin/env bash
# Write a Nura image to userdata in download mode. THIS DESTROYS ALL DATA THERE.
# Usage: flash-userdata.sh <image>
set -euo pipefail
. "$(dirname "$0")/download-mode.sh"
img=$(realpath -e "$1")
"${CHECK_IMAGE:-$(dirname "$0")/check-image.sh}" "$img" ||
    { echo "not writing an image that fails its check" >&2; exit 1; }

download_mode download-userdata.log download "${DA_OPTS[@]}" userdata "$img" &&
    grep -q "Download complete" "$DL_WORK/download-userdata.log" ||
    { echo "write failed, see $DL_WORK/download-userdata.log" >&2; exit 1; }
restart_phone
echo "userdata written from $img"

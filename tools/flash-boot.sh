#!/usr/bin/env bash
# Write boot_b in download mode without touching the phone.
# Usage: flash-boot.sh <image>
set -euo pipefail
. "$(dirname "$0")/download-mode.sh"
img=$(realpath -e "$1")

download_mode download.log download "${DA_OPTS[@]}" boot_b "$img" &&
    grep -q "Download complete" "$DL_WORK/download.log" ||
    { echo "write failed, see $DL_WORK/download.log" >&2; exit 1; }
restart_phone
echo "boot_b written from $img"

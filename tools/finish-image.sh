#!/usr/bin/env bash
# Fully check the root filesystem of a Nura image, in place. Needs no root.
# Usage: finish-image.sh <image>
# On the first start resize2fs refuses to enlarge a filesystem that was mounted
# after its last full check. pmbootstrap mounts it right after creating it: if
# the clock ticks to the next second in between, the phone keeps a full 2 GB root.
set -euo pipefail

img=$(realpath -e "${1:?usage: finish-image.sh <image>}")
offset=$(sfdisk -J "$img" | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
print(t["partitions"][1]["start"] * t.get("sectorsize", 512))')
status=0
e2fsck -f -p "$img?offset=$offset" || status=$?

# 1: small errors were corrected.
[ $status -le 1 ] || {
    echo "the root filesystem in $img is damaged (e2fsck: $status)" >&2
    exit 1
}

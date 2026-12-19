#!/usr/bin/env bash
# Put our patches on a branch named lagos, or fail if that branch is not exactly them.
# Usage: apply-patches.sh <repository> <base commit> <patch directory>
set -euo pipefail
d=$1 base=$2 patches=$(realpath -e "$3")
git -C "$d" rev-parse -q --verify refs/heads/lagos >/dev/null || {
    git -C "$d" switch -qc lagos "$base"
    git -C "$d" am -q "$patches"/*.patch
}
ids() { git patch-id --stable | cut -d' ' -f1; }
if [ "$(git -C "$d" log --reverse -p "$base..lagos" | ids)" != "$(cat "$patches"/*.patch | ids)" ] ||
   [ "$(git -C "$d" symbolic-ref -q --short HEAD)" != lagos ]; then
    echo "$d: not on a branch lagos that matches $patches." >&2
    echo "Save any work of your own, then: git -C $d switch --detach $base && git -C $d branch -D lagos" >&2
    exit 1
fi

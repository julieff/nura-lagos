#!/usr/bin/env bash
# Put our patches on a branch named lagos, or fail if that branch is not exactly them.
# Usage: apply-patches.sh <repository> <base commit> <patch directory>
set -euo pipefail

repo=$1 base=$2 patches=$(realpath -e "$3")
git -C "$repo" rev-parse -q --verify refs/heads/lagos >/dev/null || {
    git -C "$repo" switch -qc lagos "$base"
    git -C "$repo" am -q "$patches"/*.patch
}

ids() { git patch-id --stable | cut -d' ' -f1; }
if [ "$(git -C "$repo" log --reverse -p "$base..lagos" | ids)" != "$(cat "$patches"/*.patch | ids)" ] ||
    [ "$(git -C "$repo" symbolic-ref -q --short HEAD)" != lagos ]; then
    echo "$repo: not on a branch lagos that matches $patches." >&2
    echo "Save any work of your own, then: git -C $repo switch --detach $base &&" \
        "git -C $repo branch -D lagos" >&2
    exit 1
fi

#!/usr/bin/env bash
# Fetch upstream sources at pinned commits into work/.
set -euo pipefail
work=$(cd "$(dirname "$0")/.." && pwd)/work
fetch() { # directory, url, commit
    local d=$work/$1
    [ -d "$d/.git" ] || { git init -q "$d"; git -C "$d" remote add origin "$2"; }
    git -C "$d" cat-file -e "$3^{commit}" 2>/dev/null || git -C "$d" fetch -q --depth 1 origin "$3"
    git -C "$d" rev-parse -q --verify HEAD >/dev/null || git -C "$d" checkout -q "$3"
    git -C "$d" merge-base --is-ancestor "$3" HEAD || { echo "$d is not based on $3" >&2; exit 1; }
}
fetch u-boot https://github.com/mt6768-mainline/u-boot.git 906bc22b59a1de4d53a83e6d5c88c2919aad8c06

# Apply our patches once, on a branch named lagos.
if ! git -C "$work/u-boot" rev-parse -q --verify refs/heads/lagos >/dev/null; then
    git -C "$work/u-boot" switch -qc lagos 906bc22b59a1de4d53a83e6d5c88c2919aad8c06
    git -C "$work/u-boot" am -q "$work"/../patches/u-boot/*.patch
fi

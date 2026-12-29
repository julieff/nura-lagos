#!/usr/bin/env bash
# Fetch upstream sources at pinned commits into work/.
set -euo pipefail

work=$(cd "$(dirname "$0")/.." && pwd)/work

# fetch: directory, url, commit
fetch() {
    local dir=$work/$1
    [ -d "$dir/.git" ] || {
        git init -q "$dir"
        git -C "$dir" remote add origin "$2"
    }
    git -C "$dir" cat-file -e "$3^{commit}" 2>/dev/null || git -C "$dir" fetch -q --depth 1 origin "$3"
    git -C "$dir" rev-parse -q --verify HEAD >/dev/null || git -C "$dir" checkout -q "$3"
    git -C "$dir" merge-base --is-ancestor "$3" HEAD || {
        echo "$dir is not based on $3" >&2
        exit 1
    }
}

fetch u-boot https://github.com/mt6768-mainline/u-boot.git 906bc22b59a1de4d53a83e6d5c88c2919aad8c06

# Our kernel repository, linux-lagos, is not fetched: it is Linus' release below
# plus the patches of mt6768-mainline, ours and a few from linux-next, on the
# branch named here (see tools/kernel-source.sh).
# v7.4
base=87b69755cfd30f028f8f8822a7f1ea88036f7d88
branch=lagos-7.4
[ -d "$work/../linux-lagos/.git" ] || {
    echo "no linux-lagos repository next to tools/" >&2
    exit 1
}

git -C "$work/../linux-lagos" merge-base --is-ancestor $base $branch || {
    echo "linux-lagos: branch $branch is not based on $base" >&2
    exit 1
}

# apply: directory, base commit, patch directory
apply() {
    "$work/../tools/apply-patches.sh" "$work/$1" "$2" "$3"
}

apply u-boot 906bc22b59a1de4d53a83e6d5c88c2919aad8c06 "$work/../patches/u-boot"

# Static busybox for the initramfs. Debian's has telnetd and udhcpd; Alpine's does not.
busybox_deb=$work/busybox.deb
[ -f "$busybox_deb" ] || curl -fsSL -o "$busybox_deb" \
    https://deb.debian.org/debian/pool/main/b/busybox/busybox-static_1.37.0-6%2bb9_arm64.deb
echo "c833be48abfa16bc19c4966ec93e289ff1ce5d2f1476cad3a57bd105378cd15c  $busybox_deb" | sha256sum -c --quiet
dpkg-deb -x "$busybox_deb" "$work/busybox"

# Upstream Nura packages: the build lays ours over a fresh clone of these.
[ -d "$work/pmaports/.git" ] ||
    git clone -q --depth 1 https://gitlab.nura.eco/nura/pmaports.git "$work/pmaports"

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

fetch linux https://github.com/mt6768-mainline/linux.git 57216bc21fc5ca27a1331335909f17218b1054a7

# Apply our patches once, on a branch named lagos.
apply() { # directory, commit
    git -C "$work/$1" rev-parse -q --verify refs/heads/lagos >/dev/null && return
    git -C "$work/$1" switch -qc lagos "$2"
    git -C "$work/$1" am -q "$work/../patches/$1"/*.patch
}
apply u-boot 906bc22b59a1de4d53a83e6d5c88c2919aad8c06
apply linux 57216bc21fc5ca27a1331335909f17218b1054a7

# Static busybox for the initramfs. Debian's has telnetd and udhcpd; Alpine's does not.
bb=$work/busybox.deb
[ -f "$bb" ] || curl -fsSL -o "$bb" https://deb.debian.org/debian/pool/main/b/busybox/busybox-static_1.37.0-6%2bb9_arm64.deb
echo "c833be48abfa16bc19c4966ec93e289ff1ce5d2f1476cad3a57bd105378cd15c  $bb" | sha256sum -c --quiet
dpkg-deb -x "$bb" "$work/busybox"

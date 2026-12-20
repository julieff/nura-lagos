#!/usr/bin/env bash
# Pack the linux-lagos commit named by the kernel package (_commit) as its source
# tarball: no download, and the commit id vouches for the content.
# linux-lagos is our kernel repository: mt6768-mainline plus our commits on the
# branch "lagos", with MediaTek's connectivity drivers in vendor/mediatek/connectivity.
set -euo pipefail
cd "$(dirname "$0")/.."
commit=$(sed -n 's/^_commit="\(.*\)"/\1/p' aports/linux-julieff-lagos/APKBUILD)
f=work/distfiles/linux-lagos-$commit.tar.gz
[ -f $f ] && exit 0
[ -d linux-lagos/.git ] || { echo "no linux-lagos repository: see tools/fetch-sources.sh" >&2; exit 1; }
git -C linux-lagos cat-file -e "$commit^{commit}" || { echo "linux-lagos has no commit $commit" >&2; exit 1; }
mkdir -p work/distfiles
git -C linux-lagos archive --format=tar --prefix=linux-lagos-$commit/ $commit | gzip -n -6 > $f.part
mv $f.part $f

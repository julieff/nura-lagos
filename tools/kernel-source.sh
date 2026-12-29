#!/usr/bin/env bash
# Pack the linux-lagos commit named by the kernel package (_commit) as its source
# tarball: no download, and the commit id vouches for the content.
# linux-lagos is our kernel repository: a release of Linus plus patches, on the
# branch named in tools/fetch-sources.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
commit=$(sed -n 's/^_commit="\(.*\)"/\1/p' aports/linux-julieff-lagos/APKBUILD)
tarball=work/distfiles/linux-lagos-$commit.tar.gz
[ -f $tarball ] && exit 0
[ -d linux-lagos/.git ] || {
    echo "no linux-lagos repository: see tools/fetch-sources.sh" >&2
    exit 1
}

git -C linux-lagos cat-file -e "$commit^{commit}" || {
    echo "linux-lagos has no commit $commit" >&2
    exit 1
}

mkdir -p work/distfiles
git -C linux-lagos archive --format=tar --prefix=linux-lagos-$commit/ $commit | gzip -n -6 >$tarball.part
mv $tarball.part $tarball

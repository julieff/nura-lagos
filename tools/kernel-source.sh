#!/usr/bin/env bash
# Pack the pinned kernel commit from work/linux as the source tarball of the
# kernel package: no download, and the commit id vouches for the content.
set -euo pipefail
cd "$(dirname "$0")/.."
pin=$(grep -oE '^fetch linux \S+ [0-9a-f]{40}' tools/fetch-sources.sh | awk '{print $4}')
f=work/distfiles/linux-$pin.tar.gz
[ -f $f ] && exit 0
mkdir -p work/distfiles
git -C work/linux archive --format=tar --prefix=linux-$pin/ $pin | gzip -n -6 > $f.part
mv $f.part $f
